#Requires -Version 7.0
# No external HTTP request is allowed in this test. The real deployment script
# is exercised against a strict in-memory n8n API, including pagination.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$scriptPath = Join-Path $root 'tools/n8n-api-evaluation.ps1'
function Assert-True([bool]$Value, [string]$Message) { if (-not $Value) { throw $Message } }
function Clone($Value) { return $Value | ConvertTo-Json -Depth 100 | ConvertFrom-Json -Depth 100 }
$source = Get-Content (Join-Path $root 'n8n/workflows/07-evaluation-and-export.json') -Raw | ConvertFrom-Json -Depth 100
$validation = & $scriptPath -Action ValidateEvaluation
Assert-True ($validation.ValidationScope -match 'Local source only') 'Validation must not claim live verification.'
$deployed = Clone $source
$deployed | Add-Member id 'wf07-test'
$deployed | Add-Member active $false
foreach ($node in $deployed.nodes) {
    if ($node.type -eq 'n8n-nodes-base.postgres') { $node.credentials.postgres.id = 'pg-test' }
    if ($node.name -eq 'Normalize Evaluation Request') {
        $node.parameters.jsCode = $node.parameters.jsCode.Replace('__WF07_ARTIFACT_REVISION__', "sha256:$($validation.ArtifactSha256)")
    }
}
$global:Wf07Mock = $null
function Reset-Mock([string]$Scenario) {
    $global:Wf07Mock = @{
        Scenario = $Scenario; Calls = [System.Collections.Generic.List[object]]::new()
        Live = if ($Scenario -eq 'create') { $null } else { Clone $deployed }
    }
}
function global:Invoke-RestMethod {
    [CmdletBinding()]
    param([uri]$Uri, [string]$Method, [hashtable]$Headers, [int]$TimeoutSec,
          [int]$MaximumRedirection, [string]$ContentType, [byte[]]$Body)
    $m = $global:Wf07Mock
    if ($Uri.Host -ne 'n8n.example.invalid' -or $MaximumRedirection -ne 0) { throw 'Unexpected real HTTP destination or redirect setting.' }
    $m.Calls.Add(@{ Method = $Method; Uri = $Uri.AbsoluteUri })
    if ($m.Scenario -eq 'http-error') { throw 'simulated failure containing never-print-secret' }
    $path = $Uri.AbsolutePath
    if ($Method -eq 'GET' -and $path -eq '/api/v1/workflows') {
        if (-not $Uri.Query.Contains('cursor=')) {
            return [pscustomobject]@{ data = @([pscustomobject]@{id='other'; name='00 - Other'}); nextCursor = 'page+2' }
        }
        if ($m.Scenario -eq 'cursor-loop') {
            return [pscustomobject]@{ data = @(); nextCursor = 'page+2' }
        }
        $items = @(if ($m.Live) { $m.Live })
        if ($m.Scenario -eq 'duplicate') { $items = @($m.Live, $m.Live) }
        return [pscustomobject]@{ data = $items; nextCursor = $null }
    }
    if ($Method -eq 'GET' -and $path -eq '/api/v1/credentials') {
        if (-not $Uri.Query.Contains('cursor=')) { return [pscustomobject]@{ data=@(); nextCursor='credentials+2' } }
        return [pscustomobject]@{ data=@([pscustomobject]@{id='pg-test';name='Postgres - WAF Triage';type='postgres'}); nextCursor=$null }
    }
    if ($Method -eq 'GET' -and $path -eq '/api/v1/workflows/wf07-test') { return Clone $m.Live }
    if ($Method -in @('POST', 'PUT')) {
        if ($Method -eq 'PUT' -and -not [string]::IsNullOrEmpty($Uri.Query)) {
            throw 'WF-07 PUT must not append unsupported publish query parameters.'
        }
        if ($path -notin @('/api/v1/workflows', '/api/v1/workflows/wf07-test')) { throw 'Unexpected write target.' }
        $new = [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json -Depth 100
        if ($null -ne $new.PSObject.Properties['active']) { throw 'Write payload must not set active.' }
        $new | Add-Member id 'wf07-test'; $new | Add-Member active $false
        if ($m.Scenario -eq 'readback-drift') {
            $new.nodes[2].parameters.jsCode += "`n// deliberate drift"
        }
        $m.Live = $new
        return Clone $m.Live
    }
    throw "Unexpected mocked endpoint: $Method $path"
}
function Invoke-TestAction([string]$Action, [switch]$WhatIfMode) {
    & $scriptPath -Action $Action -BaseUrl 'https://n8n.example.invalid' -ApiKey 'never-print-secret' -WhatIf:$WhatIfMode
}
function Expect-Failure([scriptblock]$Code, [string]$Pattern) {
    $failed = $false
    try { & $Code | Out-Null }
    catch {
        $failed = $true
        Assert-True ($_.Exception.Message -match $Pattern) "Unexpected failure: $($_.Exception.Message)"
        Assert-True (-not $_.Exception.Message.Contains('never-print-secret')) 'Secret leaked in diagnostic.'
    }
    Assert-True $failed 'Expected failure did not occur.'
}
try {
    Reset-Mock 'normal'
    $inspection = Invoke-TestAction 'InspectEvaluation'
    Assert-True ($inspection.Exists -and $inspection.MatchesRepository -and -not $inspection.WritePerformed) 'Read-only inspection failed.'
    Assert-True (@($global:Wf07Mock.Calls | Where-Object Method -ne 'GET').Count -eq 0) 'Inspect performed a write.'
    Assert-True (@($global:Wf07Mock.Calls | Where-Object { $_.Uri -match 'cursor=page%2B2' }).Count -eq 1) 'Workflow cursor was not encoded.'
    $unchanged = Invoke-TestAction 'SyncEvaluation'
    Assert-True ($unchanged.Operation -eq 'Unchanged') 'Identical deployment should be a no-op.'

    Reset-Mock 'create'
    $created = Invoke-TestAction 'SyncEvaluation'
    Assert-True ($created.Operation -eq 'Created' -and -not $created.Active -and $created.MatchesRepository) 'Creation/read-back failed.'
    Assert-True (@($global:Wf07Mock.Calls | Where-Object Method -eq 'POST').Count -eq 1) 'POST must not be retried.'

    Reset-Mock 'normal'
    $global:Wf07Mock.Live.nodes[2].parameters.jsCode += '// old'
    $updated = Invoke-TestAction 'SyncEvaluation'
    Assert-True ($updated.Operation -eq 'Updated') 'Update case failed.'

    Reset-Mock 'normal'
    $global:Wf07Mock.Live.nodes[2].parameters.jsCode += '// old'
    Invoke-TestAction 'SyncEvaluation' -WhatIfMode | Out-Null
    Assert-True (@($global:Wf07Mock.Calls | Where-Object Method -ne 'GET').Count -eq 0) 'WhatIf performed a write.'

    Reset-Mock 'normal'; $global:Wf07Mock.Live.active = $true
    Expect-Failure { Invoke-TestAction 'SyncEvaluation' } 'active'
    Reset-Mock 'duplicate'; Expect-Failure { Invoke-TestAction 'SyncEvaluation' } 'Multiple workflows'
    Reset-Mock 'cursor-loop'; Expect-Failure { Invoke-TestAction 'InspectEvaluation' } 'repeated cursor'
    Reset-Mock 'readback-drift'; $global:Wf07Mock.Live.nodes[2].parameters.jsCode += '// old'
    Expect-Failure { Invoke-TestAction 'SyncEvaluation' } 'read-back differs'
    Reset-Mock 'http-error'; Expect-Failure { Invoke-TestAction 'InspectEvaluation' } 'n8n GET failed'
    Reset-Mock 'normal'
    Expect-Failure { & $scriptPath -Action InspectEvaluation -BaseUrl 'http://n8n.example.invalid' -ApiKey 'never-print-secret' } 'must be HTTPS'
    Assert-True ($global:Wf07Mock.Calls.Count -eq 0) 'Insecure URL must fail before sending a credential.'
    Write-Host 'WF-07 deployment pagination, no-op, read-only, safety and exact read-back checks passed.'
} finally {
    # The mock is intentionally global so the separately-invoked deployment script
    # resolves it. Function: provider paths do not use the "global:" qualifier for
    # removal; remove the visible function itself so an interactive caller is never
    # left with a poisoned Invoke-RestMethod command after this test exits.
    Remove-Item Function:\Invoke-RestMethod -Force -ErrorAction SilentlyContinue
    Remove-Variable Wf07Mock -Scope Global -ErrorAction SilentlyContinue
}

$resolvedInvokeRestMethod = Get-Command Invoke-RestMethod -ErrorAction Stop
Assert-True (
    $resolvedInvokeRestMethod.CommandType -eq 'Cmdlet' -and
    $resolvedInvokeRestMethod.Source -eq 'Microsoft.PowerShell.Utility'
) 'WF-07 deployment test cleanup left an Invoke-RestMethod function override in the caller session.'
