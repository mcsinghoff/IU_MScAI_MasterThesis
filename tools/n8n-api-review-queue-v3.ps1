#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ResourceGroupName = 'N8N_INFRASTRUCTURE',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ContainerAppName = 'ca-n8n-infrastructure',

    [Parameter()]
    [string]$BaseUrl = $env:N8N_BASE_URL,

    [Parameter()]
    [string]$ApiKey = $env:N8N_API_KEY,

    [Parameter()]
    [string]$KeyVaultName,

    [Parameter()]
    [string]$ApiKeySecretName = $(
        if ([string]::IsNullOrWhiteSpace($env:N8N_API_KEY_SECRET_NAME)) { 'n8n-api-key' }
        else { $env:N8N_API_KEY_SECRET_NAME }
    ),

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$PostgresCredentialName = 'Postgres - WAF Triage',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$HttpBasicAuthCredentialName = 'HTTP Basic Auth - waf_triage_agent',

    [Parameter()]
    [ValidateRange(1,250)]
    [int]$Limit = 100,

    [Parameter()]
    [switch]$ValidateOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$workflowName = '03 - WAF Triage - Review Queue'
$legacyNames = @(
    '03Q - WAF Triage - Review Queue Route v2',
    '03Q - WAF Triage - Review Queue'
)
$generatorPath = Join-Path $PSScriptRoot 'prepare-review-queue-route-v2-final.ps1'
$runtimePath = Join-Path $PSScriptRoot '../n8n/workflows/03-review-queue-v2.runtime.json'

function Has-Property {
    param([AllowNull()][object]$Object,[Parameter(Mandatory)][string]$Name)
    return $null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]
}

function Get-OneNode {
    param([Parameter(Mandatory)][object]$Workflow,[Parameter(Mandatory)][string]$Name)
    $matches = @($Workflow.nodes | Where-Object { (Has-Property $_ 'name') -and $_.name -eq $Name })
    if ($matches.Count -ne 1) { throw "Expected exactly one WF-03 node '$Name'; found $($matches.Count)." }
    return $matches[0]
}

function Test-Wf03Contract {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][bool]$RepositorySource
    )

    foreach ($property in @('name','nodes','connections','settings')) {
        if (-not (Has-Property $Workflow $property)) { throw "WF-03 is missing top-level '$property'." }
    }
    if ($Workflow.name -ne $workflowName) { throw "Unexpected WF-03 name '$($Workflow.name)'." }
    if ($RepositorySource -and (Has-Property $Workflow 'active')) { throw 'Repository WF-03 runtime definition must not contain active.' }

    $expected = [ordered]@{
        'Review Queue GET'='n8n-nodes-base.webhook'
        'Validate Queue Request'='n8n-nodes-base.code'
        'Load Review Queue'='n8n-nodes-base.postgres'
        'Build Review Queue HTML'='n8n-nodes-base.code'
        'Respond Review Queue HTML'='n8n-nodes-base.respondToWebhook'
        'Review Action POST'='n8n-nodes-base.webhook'
        'Validate Queue Review Action'='n8n-nodes-base.code'
        'Insert Queue Analyst Validation'='n8n-nodes-base.postgres'
        'Build Queue Action Response'='n8n-nodes-base.code'
        'Respond Queue Action JSON'='n8n-nodes-base.respondToWebhook'
    }
    if (@($Workflow.nodes).Count -ne $expected.Count) { throw "WF-03 must contain $($expected.Count) nodes; found $(@($Workflow.nodes).Count)." }
    foreach ($name in $expected.Keys) {
        $node = Get-OneNode $Workflow $name
        if ($node.type -ne $expected[$name]) { throw "WF-03 node '$name' has unexpected type '$($node.type)'." }
    }

    $get = Get-OneNode $Workflow 'Review Queue GET'
    $post = Get-OneNode $Workflow 'Review Action POST'
    if ($get.parameters.path -ne 'waf-triage-review-queue-v2' -or $get.parameters.authentication -ne 'basicAuth') {
        throw 'WF-03 GET webhook contract is invalid.'
    }
    if ($post.parameters.path -ne 'waf-triage-review-action-v2' -or $post.parameters.authentication -ne 'none') {
        throw 'WF-03 POST webhook contract is invalid.'
    }

    $pgNodes = @($Workflow.nodes | Where-Object { $_.type -eq 'n8n-nodes-base.postgres' })
    if ($pgNodes.Count -ne 2) { throw "WF-03 must contain exactly two PostgreSQL nodes; found $($pgNodes.Count)." }
    foreach ($node in $pgNodes) {
        if ($node.parameters.operation -ne 'executeQuery') { throw "WF-03 PostgreSQL node '$($node.name)' must use executeQuery." }
        if ($RepositorySource -and $node.credentials.postgres.id -ne '__POSTGRES_CREDENTIAL_ID__') {
            throw "WF-03 source PostgreSQL node '$($node.name)' must use the credential placeholder."
        }
    }
    if ($RepositorySource -and $get.credentials.httpBasicAuth.id -ne '__HTTP_BASIC_AUTH_CREDENTIAL_ID__') {
        throw 'WF-03 source GET webhook must use the Basic-Auth placeholder.'
    }

    $loadSql = [string](Get-OneNode $Workflow 'Load Review Queue').parameters.query
    $writeSql = [string](Get-OneNode $Workflow 'Insert Queue Analyst Validation').parameters.query
    $html = [string](Get-OneNode $Workflow 'Build Review Queue HTML').parameters.jsCode
    $actionCode = [string](Get-OneNode $Workflow 'Validate Queue Review Action').parameters.jsCode
    foreach ($pattern in @('experiment_run_id','run_name')) {
        if ($loadSql -notmatch [regex]::Escape($pattern)) { throw "WF-03 run-aware load SQL is missing '$pattern'." }
    }
    foreach ($pattern in @('DO UPDATE SET','CLEAR_VALIDATION','triage_result_id = NULL')) {
        if ($writeSql -notmatch [regex]::Escape($pattern)) { throw "WF-03 editable write SQL is missing '$pattern'." }
    }
    foreach ($pattern in @('Experiment run ID','validationResultSink','CLEAR_VALIDATION')) {
        if ($html -notmatch [regex]::Escape($pattern) -and $actionCode -notmatch [regex]::Escape($pattern)) {
            throw "WF-03 post-smoke UX is missing '$pattern'."
        }
    }

    return [pscustomobject]@{ Get=$get; Post=$post; PostgresNodes=$pgNodes }
}

if (-not (Test-Path -LiteralPath $generatorPath -PathType Leaf)) { throw "WF-03 generator missing at '$generatorPath'." }
& $generatorPath -OutputPath $runtimePath
$workflow = Get-Content -LiteralPath $runtimePath -Raw | ConvertFrom-Json -Depth 100
$contract = Test-Wf03Contract -Workflow $workflow -RepositorySource $true

if ($ValidateOnly) {
    [pscustomobject]@{
        Validated=$true
        Name=$workflow.name
        RuntimePath=$runtimePath
        NodeCount=@($workflow.nodes).Count
        GetPath=$contract.Get.parameters.path
        PostPath=$contract.Post.parameters.path
        DecisionsEditable=$true
        QuickDecisionToggle=$true
        SavedValuesReloaded=$true
        ExperimentRunFilter=$true
        Published=$false
    }
    return
}

function Invoke-AzText {
    param([Parameter(Mandatory)][string[]]$Arguments)
    if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI (az) was not found.' }
    $result = & az @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Azure CLI command failed. $(($result | Out-String).Trim())" }
    return (($result | Out-String).Trim())
}

function Resolve-N8nBaseUrl {
    if (-not [string]::IsNullOrWhiteSpace($BaseUrl)) { return $BaseUrl.TrimEnd('/') }
    $fqdn = Invoke-AzText -Arguments @('containerapp','show','--resource-group',$ResourceGroupName,'--name',$ContainerAppName,'--query','properties.configuration.ingress.fqdn','--output','tsv','--only-show-errors')
    if ([string]::IsNullOrWhiteSpace($fqdn)) { throw "Could not resolve n8n FQDN from '$ContainerAppName'." }
    return "https://$fqdn"
}

function Resolve-N8nApiKey {
    if (-not [string]::IsNullOrWhiteSpace($ApiKey)) { return $ApiKey }
    $vault = $KeyVaultName
    if ([string]::IsNullOrWhiteSpace($vault)) {
        $vault = Invoke-AzText -Arguments @('keyvault','list','--resource-group',$ResourceGroupName,'--query','[0].name','--output','tsv','--only-show-errors')
    }
    if ([string]::IsNullOrWhiteSpace($vault)) { throw "No Key Vault found in '$ResourceGroupName'." }
    $secret = Invoke-AzText -Arguments @('keyvault','secret','show','--vault-name',$vault,'--name',$ApiKeySecretName,'--query','value','--output','tsv','--only-show-errors')
    if ([string]::IsNullOrWhiteSpace($secret)) { throw "n8n API key secret '$ApiKeySecretName' is empty." }
    return $secret
}

function Invoke-N8nRequest {
    param(
        [Parameter(Mandatory)][ValidateSet('GET','POST','PUT')][string]$Method,
        [Parameter(Mandatory)][string]$Path,
        [AllowNull()][object]$Body=$null
    )
    $uri = '{0}/api/v1/{1}' -f $script:N8nBaseUrl,$Path.TrimStart('/')
    $headers = @{ 'X-N8N-API-KEY'=$script:N8nApiKey; 'Accept'='application/json' }
    try {
        if ($null -eq $Body) { return Invoke-RestMethod -Uri $uri -Method $Method -Headers $headers }
        return Invoke-RestMethod -Uri $uri -Method $Method -Headers $headers -ContentType 'application/json' -Body ($Body | ConvertTo-Json -Depth 100 -Compress)
    }
    catch {
        $status = 'network/timeout'
        try { $status = [string][int]$_.Exception.Response.StatusCode } catch { }

        $detail = $null
        if ($_.ErrorDetails -and -not [string]::IsNullOrWhiteSpace([string]$_.ErrorDetails.Message)) {
            $detail = [string]$_.ErrorDetails.Message
        }
        elseif ($_.Exception.Response -and $_.Exception.Response.Content) {
            try {
                $detail = $_.Exception.Response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            }
            catch { }
        }

        if (-not [string]::IsNullOrWhiteSpace($detail)) {
            if (-not [string]::IsNullOrWhiteSpace($script:N8nApiKey)) {
                $detail = $detail.Replace($script:N8nApiKey, '[REDACTED_API_KEY]')
            }
            if ($detail.Length -gt 2000) {
                $detail = $detail.Substring(0, 2000) + '...[truncated]'
            }
            throw "n8n $Method failed (HTTP $status). Response: $detail"
        }

        throw "n8n $Method failed (HTTP $status)."
    }
}

function Resolve-CredentialMetadata {
    param([Parameter(Mandatory)][object[]]$Credentials,[Parameter(Mandatory)][string]$Name,[Parameter(Mandatory)][string]$Type)
    $matches=@($Credentials | Where-Object { $_.name -eq $Name -and $_.type -eq $Type })
    if ($matches.Count -ne 1) { throw "Expected exactly one n8n credential '$Name' of type '$Type'; found $($matches.Count)." }
    return $matches[0]
}

$script:N8nBaseUrl = Resolve-N8nBaseUrl
$script:N8nApiKey = Resolve-N8nApiKey
$credentials = @((Invoke-N8nRequest -Method GET -Path 'credentials?limit=250').data)
$postgresCredential = Resolve-CredentialMetadata -Credentials $credentials -Name $PostgresCredentialName -Type 'postgres'
$basicCredential = Resolve-CredentialMetadata -Credentials $credentials -Name $HttpBasicAuthCredentialName -Type 'httpBasicAuth'

foreach ($node in $contract.PostgresNodes) {
    $node.credentials.postgres.id = $postgresCredential.id
    $node.credentials.postgres.name = $postgresCredential.name
}
$contract.Get.credentials.httpBasicAuth.id = $basicCredential.id
$contract.Get.credentials.httpBasicAuth.name = $basicCredential.name

$body=[ordered]@{ name=$workflow.name; nodes=$workflow.nodes; connections=$workflow.connections; settings=$workflow.settings }
$remote = @((Invoke-N8nRequest -Method GET -Path "workflows?limit=$Limit").data)
$newMatches = @($remote | Where-Object { $_.name -eq $workflowName })
$legacyMatches = @($remote | Where-Object { $legacyNames -contains $_.name })
if ($newMatches.Count -gt 1 -or $legacyMatches.Count -gt 1) { throw 'WF-03 synchronization found duplicate review-queue workflows.' }
if ($newMatches.Count -eq 1 -and $legacyMatches.Count -gt 0) { throw 'Both the new and a legacy WF-03 workflow exist. Remove the duplicate before synchronization.' }

$existing = if ($newMatches.Count -eq 1) { $newMatches[0] } elseif ($legacyMatches.Count -eq 1) { $legacyMatches[0] } else { $null }
if ($null -eq $existing) {
    $written=Invoke-N8nRequest -Method POST -Path 'workflows' -Body $body
    $operation='Created'
} else {
    $written=Invoke-N8nRequest -Method PUT -Path "workflows/$($existing.id)" -Body $body
    $operation = if ($legacyNames -contains $existing.name) { 'RenamedAndUpdated' } else { 'Updated' }
}

$readBack=Invoke-N8nRequest -Method GET -Path "workflows/$($written.id)"
$readContract=Test-Wf03Contract -Workflow $readBack -RepositorySource $false
if ($readContract.Get.credentials.httpBasicAuth.id -ne $basicCredential.id) { throw 'WF-03 read-back Basic-Auth binding mismatch.' }
foreach ($node in $readContract.PostgresNodes) {
    if ($node.credentials.postgres.id -ne $postgresCredential.id) { throw "WF-03 read-back PostgreSQL binding mismatch on '$($node.name)'." }
}

[pscustomobject]@{
    Operation=$operation
    WorkflowId=$readBack.id
    Name=$readBack.name
    Active=$(if (Has-Property $readBack 'active') { [bool]$readBack.active } else { $null })
    PostgresCredentialName=$postgresCredential.name
    HttpBasicAuthCredentialName=$basicCredential.name
    NodeCount=@($readBack.nodes).Count
    DecisionsEditable=$true
    QuickDecisionToggle=$true
    SavedValuesReloaded=$true
    ExperimentRunFilter=$true
    Published=$false
    UpdatedAt=$readBack.updatedAt
}
