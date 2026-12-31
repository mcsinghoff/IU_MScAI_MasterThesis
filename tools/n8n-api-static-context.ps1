#Requires -Version 7.0
<#
.SYNOPSIS
Validates or synchronizes the constrained WF-05 static-context ingestion workflow.

.DESCRIPTION
Compiles reviewed Git-maintained knowledge into the inactive WF-05 workflow payload,
may create/update only `05 - WAF Triage - Ingest Static Context`, resolves the existing
PostgreSQL credential by metadata only, and never publishes or activates the workflow.
#>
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
    [ValidateRange(1, 250)]
    [int]$Limit = 100,

    [Parameter()]
    [switch]$ValidateOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$workflowName = '05 - WAF Triage - Ingest Static Context'
$sourceWorkflowPath = Join-Path $PSScriptRoot '../n8n/workflows/05-ingest-static-context.json'
$prepareScript = Join-Path $PSScriptRoot 'prepare-static-context-workflow.ps1'

function Has-Property {
    param([AllowNull()][object]$Object, [Parameter(Mandatory)][string]$Name)
    return $null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]
}

function Get-OneNode {
    param([Parameter(Mandatory)][object]$Workflow, [Parameter(Mandatory)][string]$Name)
    $matches = @($Workflow.nodes | Where-Object { (Has-Property $_ 'name') -and $_.name -eq $Name })
    if ($matches.Count -ne 1) { throw "Expected exactly one WF-05 node '$Name'; found $($matches.Count)." }
    return $matches[0]
}

function Test-Wf05Contract {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][bool]$RepositorySource
    )

    foreach ($property in @('name', 'nodes', 'connections', 'settings')) {
        if (-not (Has-Property $Workflow $property)) { throw "WF-05 is missing top-level '$property'." }
    }
    if ($Workflow.name -ne $workflowName) { throw "Unexpected WF-05 name '$($Workflow.name)'." }
    if ($RepositorySource -and (Has-Property $Workflow 'active')) {
        throw 'Repository WF-05 definition must not contain active.'
    }

    $expected = [ordered]@{
        'When clicking Execute workflow'      = 'n8n-nodes-base.manualTrigger'
        'Load Compiled Static Context'        = 'n8n-nodes-base.code'
        'Validate Static Context Documents'   = 'n8n-nodes-base.code'
        'Create or Reuse Context Version'     = 'n8n-nodes-base.postgres'
        'Summarize Context Ingestion'         = 'n8n-nodes-base.code'
    }

    if (@($Workflow.nodes).Count -ne $expected.Count) {
        throw "WF-05 must contain exactly $($expected.Count) nodes; found $(@($Workflow.nodes).Count)."
    }
    foreach ($name in $expected.Keys) {
        $node = Get-OneNode -Workflow $Workflow -Name $name
        if (-not (Has-Property $node 'type') -or $node.type -ne $expected[$name]) {
            throw "WF-05 node '$name' has unexpected type."
        }
    }

    $loader = Get-OneNode -Workflow $Workflow -Name 'Load Compiled Static Context'
    $loaderCode = [string]$loader.parameters.jsCode
    if ($RepositorySource) {
        if ($loaderCode -notmatch [regex]::Escape('__WF05_CONTEXT_MANIFEST_JSON__')) {
            throw 'WF-05 repository loader must retain the compile-time manifest placeholder.'
        }
    }
    elseif ($loaderCode -match [regex]::Escape('__WF05_CONTEXT_MANIFEST_JSON__')) {
        throw 'WF-05 compiled/deployed loader still contains the manifest placeholder.'
    }

    $validator = [string](Get-OneNode -Workflow $Workflow -Name 'Validate Static Context Documents').parameters.jsCode
    foreach ($required in @('ORGANIZATION', 'APPLICATION', 'LISTENER', 'sourceCommit', 'contentHash', 'sha256:', 'documentsJson')) {
        if ($validator -notmatch [regex]::Escape($required)) {
            throw "WF-05 validation contract is missing '$required'."
        }
    }

    $postgresNodes = @($Workflow.nodes | Where-Object { $_.type -eq 'n8n-nodes-base.postgres' })
    if ($postgresNodes.Count -ne 1) { throw "WF-05 must contain exactly one PostgreSQL node; found $($postgresNodes.Count)." }
    $persist = $postgresNodes[0]
    if ($persist.parameters.operation -ne 'executeQuery') { throw 'WF-05 PostgreSQL node must use executeQuery.' }
    if ($RepositorySource -and $persist.credentials.postgres.id -ne '__POSTGRES_CREDENTIAL_ID__') {
        throw 'WF-05 source PostgreSQL node must use the credential placeholder.'
    }

    $query = [string]$persist.parameters.query
    foreach ($required in @(
        'pg_advisory_xact_lock',
        'jsonb_to_recordset',
        'SET is_active = false',
        'MAX(cv.version)',
        "'UNCHANGED' AS context_action",
        "'DEACTIVATED_MISSING' AS context_action"
    )) {
        if ($query -notmatch [regex]::Escape($required)) {
            throw "WF-05 persistence query is missing '$required'."
        }
    }

    $replacement = [string]$persist.parameters.options.queryReplacement
    if ($replacement -notmatch [regex]::Escape('documentsJson')) {
        throw 'WF-05 persistence node must submit the validated manifest as documentsJson.'
    }

    $summary = [string](Get-OneNode -Workflow $Workflow -Name 'Summarize Context Ingestion').parameters.jsCode
    if ($summary -notmatch [regex]::Escape('deactivatedMissingCount')) {
        throw 'WF-05 summary must report contexts deactivated because they disappeared from Git.'
    }

    $modelNodes = @($Workflow.nodes | Where-Object { [string]$_.type -match '(?i)openai|anthropic|langchain' })
    if ($modelNodes.Count -ne 0) { throw 'WF-05 must remain LLM-free.' }

    return [pscustomobject]@{
        PostgresNode = $persist
    }
}

foreach ($requiredPath in @($sourceWorkflowPath, $prepareScript)) {
    if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
        throw "WF-05 required file not found at '$requiredPath'."
    }
}

$sourceWorkflow = Get-Content -LiteralPath $sourceWorkflowPath -Raw | ConvertFrom-Json -Depth 100
$null = Test-Wf05Contract -Workflow $sourceWorkflow -RepositorySource $true

$tempPath = Join-Path ([System.IO.Path]::GetTempPath()) ("wf05-static-context-{0}.runtime.json" -f ([guid]::NewGuid().ToString('N')))
try {
    $compileOutput = @(& $prepareScript -OutputPath $tempPath -AllowEmpty)
    if ($compileOutput.Count -ne 1) {
        throw "WF-05 compiler returned $($compileOutput.Count) output objects; expected exactly one."
    }
    $compileResult = $compileOutput[0]

    $runtimeWorkflow = Get-Content -LiteralPath $tempPath -Raw | ConvertFrom-Json -Depth 100
    $runtimeContract = Test-Wf05Contract -Workflow $runtimeWorkflow -RepositorySource $false

    if ($ValidateOnly) {
        [pscustomobject]@{
            Validated = $true
            Name = $runtimeWorkflow.name
            NodeCount = @($runtimeWorkflow.nodes).Count
            SourceCommit = $compileResult.SourceCommit
            EligibleDocuments = [int]$compileResult.EligibleDocuments
            SkippedTemplates = [int]$compileResult.SkippedTemplates
            Scopes = [string]$compileResult.Scopes
            Inference = 'None - deterministic V1'
            Persistence = 'Transactional versioning, unchanged-hash reuse, and removed-scope deactivation'
            Published = $false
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
        $fqdn = Invoke-AzText -Arguments @(
            'containerapp', 'show',
            '--resource-group', $ResourceGroupName,
            '--name', $ContainerAppName,
            '--query', 'properties.configuration.ingress.fqdn',
            '--output', 'tsv',
            '--only-show-errors'
        )
        if ([string]::IsNullOrWhiteSpace($fqdn)) { throw "Could not resolve n8n FQDN from '$ContainerAppName'." }
        return "https://$fqdn"
    }

    function Resolve-N8nApiKey {
        if (-not [string]::IsNullOrWhiteSpace($ApiKey)) { return $ApiKey }
        $vault = $KeyVaultName
        if ([string]::IsNullOrWhiteSpace($vault)) {
            $vault = Invoke-AzText -Arguments @(
                'keyvault', 'list',
                '--resource-group', $ResourceGroupName,
                '--query', '[0].name',
                '--output', 'tsv',
                '--only-show-errors'
            )
        }
        if ([string]::IsNullOrWhiteSpace($vault)) { throw "No Key Vault found in '$ResourceGroupName'." }
        $secret = Invoke-AzText -Arguments @(
            'keyvault', 'secret', 'show',
            '--vault-name', $vault,
            '--name', $ApiKeySecretName,
            '--query', 'value',
            '--output', 'tsv',
            '--only-show-errors'
        )
        if ([string]::IsNullOrWhiteSpace($secret)) { throw "n8n API key secret '$ApiKeySecretName' is empty." }
        return $secret
    }

    function Invoke-N8nRequest {
        param(
            [Parameter(Mandatory)][ValidateSet('GET', 'POST', 'PUT')][string]$Method,
            [Parameter(Mandatory)][string]$Path,
            [AllowNull()][object]$Body = $null
        )
        $uri = '{0}/api/v1/{1}' -f $script:N8nBaseUrl, $Path.TrimStart('/')
        $headers = @{ 'X-N8N-API-KEY' = $script:N8nApiKey; 'Accept' = 'application/json' }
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

    function Invoke-N8nGet {
        param([Parameter(Mandatory)][string]$Path)
        return Invoke-N8nRequest -Method GET -Path $Path
    }

    function Resolve-PostgresCredentialMetadata {
        $response = Invoke-N8nGet -Path 'credentials?limit=250'
        $matches = @($response.data | Where-Object { $_.name -eq $PostgresCredentialName -and $_.type -eq 'postgres' })
        if ($matches.Count -ne 1) {
            throw "Expected exactly one PostgreSQL credential '$PostgresCredentialName'; found $($matches.Count)."
        }
        return $matches[0]
    }

    $script:N8nBaseUrl = Resolve-N8nBaseUrl
    $script:N8nApiKey = Resolve-N8nApiKey
    $credential = Resolve-PostgresCredentialMetadata

    $runtimeContract.PostgresNode.credentials.postgres.id = $credential.id
    $runtimeContract.PostgresNode.credentials.postgres.name = $credential.name

    $body = [ordered]@{
        name = $runtimeWorkflow.name
        nodes = $runtimeWorkflow.nodes
        connections = $runtimeWorkflow.connections
        settings = $runtimeWorkflow.settings
    }

    $list = Invoke-N8nGet -Path "workflows?limit=$Limit"
    $existing = @($list.data | Where-Object { $_.name -eq $workflowName })
    if ($existing.Count -gt 1) { throw "More than one workflow is named '$workflowName'." }
    if ($existing.Count -eq 1 -and [bool]$existing[0].active) {
        throw "WF-05 '$workflowName' is active. Deactivate it before SyncStaticContext."
    }

    if ($existing.Count -eq 0) {
        $written = Invoke-N8nRequest -Method POST -Path 'workflows' -Body $body
        $operation = 'Created'
    }
    else {
        $workflowIdToUpdate = $existing[0].id
        $written = Invoke-N8nRequest -Method PUT -Path "workflows/$($workflowIdToUpdate)" -Body $body
        $operation = 'Updated'
    }

    $readBack = Invoke-N8nGet -Path "workflows/$($written.id)"
    if ([bool]$readBack.active) { throw 'WF-05 unexpectedly became active after synchronization.' }
    $readContract = Test-Wf05Contract -Workflow $readBack -RepositorySource $false
    if ($readContract.PostgresNode.credentials.postgres.id -ne $credential.id) {
        throw 'WF-05 read-back PostgreSQL credential binding mismatch.'
    }

    [pscustomobject]@{
        Operation = $operation
        WorkflowId = $readBack.id
        Name = $readBack.name
        Active = $readBack.active
        PostgresCredentialName = $credential.name
        NodeCount = @($readBack.nodes).Count
        SourceCommit = $compileResult.SourceCommit
        EligibleDocuments = [int]$compileResult.EligibleDocuments
        SkippedTemplates = [int]$compileResult.SkippedTemplates
        Scopes = [string]$compileResult.Scopes
        Inference = 'None - deterministic V1'
        UpdatedAt = $readBack.updatedAt
    }
}
finally {
    Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
}
