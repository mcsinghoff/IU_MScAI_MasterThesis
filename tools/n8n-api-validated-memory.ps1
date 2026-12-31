#Requires -Version 7.0
<#
.SYNOPSIS
Validates or synchronizes the constrained WF-04 validated-memory workflow.

.DESCRIPTION
This helper may create/update only `04 - WAF Triage - Create Validated Memory`.
It resolves the existing PostgreSQL credential by metadata only, injects the live
credential ID only into the API payload, and never publishes or activates the workflow.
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

$workflowName = '04 - WAF Triage - Create Validated Memory'
$workflowPath = Join-Path $PSScriptRoot '../n8n/workflows/04-create-validated-memory.json'

function Has-Property {
    param([AllowNull()][object]$Object, [Parameter(Mandatory)][string]$Name)
    return $null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]
}

function Get-OneNode {
    param([Parameter(Mandatory)][object]$Workflow, [Parameter(Mandatory)][string]$Name)
    $matches = @($Workflow.nodes | Where-Object { (Has-Property $_ 'name') -and $_.name -eq $Name })
    if ($matches.Count -ne 1) { throw "Expected exactly one WF-04 node '$Name'; found $($matches.Count)." }
    return $matches[0]
}

function Test-Wf04Contract {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][bool]$RepositorySource
    )

    foreach ($property in @('name', 'nodes', 'connections', 'settings')) {
        if (-not (Has-Property $Workflow $property)) { throw "WF-04 is missing top-level '$property'." }
    }
    if ($Workflow.name -ne $workflowName) { throw "Unexpected WF-04 name '$($Workflow.name)'." }
    if ($RepositorySource -and (Has-Property $Workflow 'active')) {
        throw 'Repository WF-04 definition must not contain active.'
    }

    $expected = [ordered]@{
        'When Executed by Another Workflow'       = 'n8n-nodes-base.executeWorkflowTrigger'
        'Validate Memory Request'                 = 'n8n-nodes-base.code'
        'Load Memory Candidate'                   = 'n8n-nodes-base.postgres'
        'Normalize Validated Memory'              = 'n8n-nodes-base.code'
        'Create or Supersede Validated Memory'    = 'n8n-nodes-base.postgres'
        'Build Memory Result'                     = 'n8n-nodes-base.code'
    }

    if (@($Workflow.nodes).Count -ne $expected.Count) {
        throw "WF-04 must contain exactly $($expected.Count) nodes; found $(@($Workflow.nodes).Count)."
    }
    foreach ($name in $expected.Keys) {
        $node = Get-OneNode -Workflow $Workflow -Name $name
        if (-not (Has-Property $node 'type') -or $node.type -ne $expected[$name]) {
            throw "WF-04 node '$name' has unexpected type."
        }
    }

    $trigger = Get-OneNode -Workflow $Workflow -Name 'When Executed by Another Workflow'
    $inputs = @($trigger.parameters.workflowInputs.values)
    if ($inputs.Count -ne 1 -or $inputs[0].name -ne 'analystValidationId' -or $inputs[0].type -ne 'number') {
        throw 'WF-04 trigger must expose exactly one numeric analystValidationId input.'
    }

    $postgresNodes = @($Workflow.nodes | Where-Object { $_.type -eq 'n8n-nodes-base.postgres' })
    if ($postgresNodes.Count -ne 2) { throw "WF-04 must contain exactly two PostgreSQL nodes; found $($postgresNodes.Count)." }
    foreach ($node in $postgresNodes) {
        if ($node.parameters.operation -ne 'executeQuery') { throw "WF-04 PostgreSQL node '$($node.name)' must use executeQuery." }
        if ($RepositorySource -and $node.credentials.postgres.id -ne '__POSTGRES_CREDENTIAL_ID__') {
            throw "WF-04 source PostgreSQL node '$($node.name)' must use the credential placeholder."
        }
    }

    $modelNodes = @($Workflow.nodes | Where-Object { [string]$_.type -match '(?i)openai|anthropic|langchain' })
    if ($modelNodes.Count -ne 0) { throw 'WF-04 V1 must remain LLM-free.' }

    $normalize = [string](Get-OneNode -Workflow $Workflow -Name 'Normalize Validated Memory').parameters.jsCode
    foreach ($required in @(
        "validation_purpose ?? '') !== 'FEEDBACK'",
        'reusable_knowledge',
        'DETERMINISTIC_EXACT_V1',
        'request_uri',
        'match_variable'
    )) {
        if ($normalize -notmatch [regex]::Escape($required)) {
            throw "WF-04 normalization contract is missing '$required'."
        }
    }

    $persist = Get-OneNode -Workflow $Workflow -Name 'Create or Supersede Validated Memory'
    if ([string]$persist.parameters.query -notmatch [regex]::Escape('pg_advisory_xact_lock')) {
        throw 'WF-04 persistence query must serialize writes for a source validation.'
    }
    if ([string]$persist.parameters.query -notmatch [regex]::Escape("status = 'SUPERSEDED'")) {
        throw 'WF-04 persistence query must preserve superseded memory history.'
    }
    if ([string]$persist.parameters.query -notmatch [regex]::Escape("'EXISTING' AS memory_action")) {
        throw 'WF-04 persistence query must be idempotent for unchanged memory.'
    }

    return [pscustomobject]@{
        Expected = $expected
        Trigger = $trigger
        PostgresNodes = $postgresNodes
    }
}

if (-not (Test-Path -LiteralPath $workflowPath -PathType Leaf)) {
    throw "WF-04 definition was not found at '$workflowPath'."
}

$workflow = Get-Content -LiteralPath $workflowPath -Raw | ConvertFrom-Json -Depth 100
$contract = Test-Wf04Contract -Workflow $workflow -RepositorySource $true

if ($ValidateOnly) {
    [pscustomobject]@{
        Validated = $true
        Name = $workflow.name
        WorkflowPath = $workflowPath
        NodeCount = @($workflow.nodes).Count
        Input = 'analystValidationId:number'
        Inference = 'None - deterministic V1'
        Persistence = 'Idempotent create/supersede with source provenance'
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

foreach ($node in $contract.PostgresNodes) {
    $node.credentials.postgres.id = $credential.id
    $node.credentials.postgres.name = $credential.name
}

$body = [ordered]@{
    name = $workflow.name
    nodes = $workflow.nodes
    connections = $workflow.connections
    settings = $workflow.settings
}

$list = Invoke-N8nGet -Path "workflows?limit=$Limit"
$existing = @($list.data | Where-Object { $_.name -eq $workflowName })
if ($existing.Count -gt 1) { throw "More than one workflow is named '$workflowName'." }
if ($existing.Count -eq 1 -and [bool]$existing[0].active) {
    throw "WF-04 '$workflowName' is active. Deactivate it before SyncMemory."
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
if ([bool]$readBack.active) { throw 'WF-04 unexpectedly became active after synchronization.' }
$readContract = Test-Wf04Contract -Workflow $readBack -RepositorySource $false
foreach ($node in $readContract.PostgresNodes) {
    if ($node.credentials.postgres.id -ne $credential.id) {
        throw "WF-04 read-back PostgreSQL binding mismatch on '$($node.name)'."
    }
}

[pscustomobject]@{
    Operation = $operation
    WorkflowId = $readBack.id
    Name = $readBack.name
    Active = $readBack.active
    PostgresCredentialName = $credential.name
    NodeCount = @($readBack.nodes).Count
    Input = 'analystValidationId:number'
    Inference = 'None - deterministic V1'
    UpdatedAt = $readBack.updatedAt
}
