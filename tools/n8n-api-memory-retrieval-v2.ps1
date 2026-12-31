#Requires -Version 7.0
<#
.SYNOPSIS
Validates or synchronizes WF-02/WF-04 with deterministic PATH_V2 memory retrieval.

.DESCRIPTION
Generates runtime definitions through prepare-memory-retrieval-path-v2.ps1, injects
only existing n8n credential metadata, and updates the existing WF-02/WF-04 workflow
IDs in place. The helper deliberately refuses to update an active workflow so an
experiment cannot silently change retrieval semantics mid-run.

The helper never publishes/activates workflows.
#>
[CmdletBinding()]
param(
    [Parameter()][ValidateNotNullOrEmpty()][string]$ResourceGroupName = 'N8N_INFRASTRUCTURE',
    [Parameter()][ValidateNotNullOrEmpty()][string]$ContainerAppName = 'ca-n8n-infrastructure',
    [Parameter()][string]$BaseUrl = $env:N8N_BASE_URL,
    [Parameter()][string]$ApiKey = $env:N8N_API_KEY,
    [Parameter()][string]$KeyVaultName,
    [Parameter()][string]$ApiKeySecretName = $(
        if ([string]::IsNullOrWhiteSpace($env:N8N_API_KEY_SECRET_NAME)) { 'n8n-api-key' }
        else { $env:N8N_API_KEY_SECRET_NAME }
    ),
    [Parameter()][ValidateNotNullOrEmpty()][string]$PostgresCredentialName = 'Postgres - WAF Triage',
    [Parameter()][ValidateNotNullOrEmpty()][string]$OpenAICredentialName = 'OpenAI - Thesis Runtime',
    [Parameter()][ValidateRange(1, 250)][int]$Limit = 100,
    [Parameter()][switch]$ValidateOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$preparePath = Join-Path $PSScriptRoot 'prepare-memory-retrieval-path-v2.ps1'
$triageRuntimePath = Join-Path $PSScriptRoot '../n8n/workflows/02-triage-one-event-path-v2.runtime.json'
$memoryRuntimePath = Join-Path $PSScriptRoot '../n8n/workflows/04-create-validated-memory-path-v2.runtime.json'

function Has-Property {
    param([AllowNull()][object]$Object, [Parameter(Mandatory)][string]$Name)
    return $null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]
}

function Get-OneNode {
    param([Parameter(Mandatory)][object]$Workflow, [Parameter(Mandatory)][string]$Name)
    $matches = @($Workflow.nodes | Where-Object { (Has-Property $_ 'name') -and $_.name -eq $Name })
    if ($matches.Count -ne 1) { throw "Expected exactly one node '$Name'; found $($matches.Count)." }
    return $matches[0]
}

function Test-PathV2Contract {
    param([Parameter(Mandatory)][object]$Triage, [Parameter(Mandatory)][object]$Memory)

    if ($Triage.name -ne '02 - WAF Triage - Triage One Event') { throw "Unexpected WF-02 name '$($Triage.name)'." }
    if ($Memory.name -ne '04 - WAF Triage - Create Validated Memory') { throw "Unexpected WF-04 name '$($Memory.name)'." }
    foreach ($workflow in @($Triage, $Memory)) {
        if (Has-Property $workflow 'active') { throw "Runtime definition '$($workflow.name)' must not contain active." }
    }

    $normalize = [string](Get-OneNode -Workflow $Memory -Name 'Normalize Validated Memory').parameters.jsCode
    foreach ($required in @('DETERMINISTIC_PATH_V2', 'sourceRequestUri', "path.indexOf('?')", 'normalizeEndpointPath')) {
        if ($normalize -notmatch [regex]::Escape($required)) { throw "WF-04 PATH_V2 contract is missing '$required'." }
    }
    if ($normalize -match [regex]::Escape('DETERMINISTIC_EXACT_V1')) { throw 'WF-04 runtime still declares DETERMINISTIC_EXACT_V1.' }

    $retrievalNodes = @($Triage.nodes | Where-Object {
        $_.type -eq 'n8n-nodes-base.postgres' -and
        [string]$_.parameters.query -match 'online_eligible AS' -and
        [string]$_.parameters.query -match 'ranked AS'
    })
    if ($retrievalNodes.Count -ne 1) { throw "Expected exactly one WF-02 memory retrieval node; found $($retrievalNodes.Count)." }
    $query = [string]$retrievalNodes[0].parameters.query
    foreach ($required in @(
        'AS request_path',
        'memory.endpoint_pattern = i.request_path',
        'NORMALIZED_PATH_V2',
        'LIMIT 5',
        'memory.listener_key IS NULL OR memory.listener_key = i.listener_key'
    )) {
        if ($query -notmatch [regex]::Escape($required)) { throw "WF-02 PATH_V2 contract is missing '$required'." }
    }
    if ($query -match [regex]::Escape('memory.endpoint_pattern = i.request_uri')) {
        throw 'WF-02 runtime still performs raw request-URI endpoint matching.'
    }
}

if (-not (Test-Path -LiteralPath $preparePath -PathType Leaf)) { throw "PATH_V2 preparation script was not found at '$preparePath'." }
& $preparePath -TriageOutputPath $triageRuntimePath -MemoryOutputPath $memoryRuntimePath
$triage = Get-Content -LiteralPath $triageRuntimePath -Raw | ConvertFrom-Json -Depth 100
$memory = Get-Content -LiteralPath $memoryRuntimePath -Raw | ConvertFrom-Json -Depth 100
Test-PathV2Contract -Triage $triage -Memory $memory

if ($ValidateOnly) {
    [pscustomobject]@{
        Validated = $true
        TriageWorkflow = $triage.name
        MemoryWorkflow = $memory.name
        RetrievalPolicy = 'DETERMINISTIC_PATH_V2'
        MaxRetrievedMemories = 5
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
        'containerapp', 'show', '--resource-group', $ResourceGroupName, '--name', $ContainerAppName,
        '--query', 'properties.configuration.ingress.fqdn', '--output', 'tsv', '--only-show-errors'
    )
    if ([string]::IsNullOrWhiteSpace($fqdn)) { throw "Could not resolve n8n FQDN from '$ContainerAppName'." }
    return "https://$fqdn"
}

function Resolve-N8nApiKey {
    if (-not [string]::IsNullOrWhiteSpace($ApiKey)) { return $ApiKey }
    $vault = $KeyVaultName
    if ([string]::IsNullOrWhiteSpace($vault)) {
        $vault = Invoke-AzText -Arguments @(
            'keyvault', 'list', '--resource-group', $ResourceGroupName,
            '--query', '[0].name', '--output', 'tsv', '--only-show-errors'
        )
    }
    if ([string]::IsNullOrWhiteSpace($vault)) { throw "No Key Vault found in '$ResourceGroupName'." }
    $secret = Invoke-AzText -Arguments @(
        'keyvault', 'secret', 'show', '--vault-name', $vault, '--name', $ApiKeySecretName,
        '--query', 'value', '--output', 'tsv', '--only-show-errors'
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
        $statusCode = $null
        if ($null -ne $_.Exception.Response) { try { $statusCode = [int]$_.Exception.Response.StatusCode } catch { $statusCode = $null } }
        $detail = if (-not [string]::IsNullOrWhiteSpace($_.ErrorDetails.Message)) { ' Response: ' + $_.ErrorDetails.Message.Trim() } else { '' }
        if ($null -ne $statusCode) { throw "n8n API request failed for $Method $Path (HTTP $statusCode).$detail" }
        throw "n8n API request failed for $Method ${Path}: $($_.Exception.Message)$detail"
    }
}

function Get-Credential {
    param([Parameter(Mandatory)][object[]]$Credentials, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Type)
    $matches = @($Credentials | Where-Object { $_.name -eq $Name -and $_.type -eq $Type })
    if ($matches.Count -ne 1) { throw "Expected exactly one n8n credential '$Name' of type '$Type'; found $($matches.Count)." }
    return $matches[0]
}

function Set-WorkflowCredentials {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][object]$PostgresCredential,
        [AllowNull()][object]$OpenAICredential
    )
    foreach ($node in $Workflow.nodes) {
        if (-not (Has-Property $node 'credentials')) { continue }
        if ($null -ne $node.credentials.PSObject.Properties['postgres']) {
            $node.credentials.postgres.id = $PostgresCredential.id
            $node.credentials.postgres.name = $PostgresCredential.name
        }
        if ($null -ne $node.credentials.PSObject.Properties['openAiApi']) {
            if ($null -eq $OpenAICredential) { throw "Workflow '$($Workflow.name)' requires an OpenAI credential but none was supplied." }
            $node.credentials.openAiApi.id = $OpenAICredential.id
            $node.credentials.openAiApi.name = $OpenAICredential.name
        }
    }
}

function Sync-OneWorkflow {
    param([Parameter(Mandatory)][object]$Workflow, [Parameter(Mandatory)][object[]]$WorkflowList)
    $matches = @($WorkflowList | Where-Object { $_.name -eq $Workflow.name })
    if ($matches.Count -gt 1) { throw "More than one live n8n workflow is named '$($Workflow.name)'." }
    if ($matches.Count -eq 1 -and [bool]$matches[0].active) {
        throw "Workflow '$($Workflow.name)' is active. Finish the current experiment and unpublish/deactivate it before PATH_V2 synchronization."
    }

    $body = [ordered]@{ name = $Workflow.name; nodes = $Workflow.nodes; connections = $Workflow.connections; settings = $Workflow.settings }
    if ($matches.Count -eq 0) {
        $written = Invoke-N8nRequest -Method POST -Path 'workflows' -Body $body
        $operation = 'Created'
    }
    else {
        $written = Invoke-N8nRequest -Method PUT -Path "workflows/$($matches[0].id)" -Body $body
        $operation = 'Updated'
    }
    $readBack = Invoke-N8nRequest -Method GET -Path "workflows/$($written.id)"
    if ([bool]$readBack.active) { throw "Workflow '$($Workflow.name)' unexpectedly became active during synchronization." }
    return [pscustomobject]@{ Operation = $operation; WorkflowId = $readBack.id; Name = $readBack.name; Active = $readBack.active; UpdatedAt = $readBack.updatedAt }
}

$script:N8nBaseUrl = Resolve-N8nBaseUrl
$script:N8nApiKey = Resolve-N8nApiKey
$credentialResponse = Invoke-N8nRequest -Method GET -Path 'credentials?limit=250'
$credentials = @($credentialResponse.data)
$postgresCredential = Get-Credential -Credentials $credentials -Name $PostgresCredentialName -Type 'postgres'
$openAICredential = Get-Credential -Credentials $credentials -Name $OpenAICredentialName -Type 'openAiApi'
Set-WorkflowCredentials -Workflow $memory -PostgresCredential $postgresCredential -OpenAICredential $null
Set-WorkflowCredentials -Workflow $triage -PostgresCredential $postgresCredential -OpenAICredential $openAICredential

$listResponse = Invoke-N8nRequest -Method GET -Path "workflows?limit=$Limit"
$workflowList = @($listResponse.data)
$memoryResult = Sync-OneWorkflow -Workflow $memory -WorkflowList $workflowList
$triageResult = Sync-OneWorkflow -Workflow $triage -WorkflowList $workflowList

[pscustomobject]@{
    RetrievalPolicy = 'DETERMINISTIC_PATH_V2'
    MaxRetrievedMemories = 5
    MemoryWorkflow = $memoryResult
    TriageWorkflow = $triageResult
    Published = $false
}
