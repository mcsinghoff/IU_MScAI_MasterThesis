#Requires -Version 7.0
<#
.SYNOPSIS
Controlled helper for the n8n public API used by the thesis project.

.DESCRIPTION
Resolves the n8n base URL from the deployed Azure Container App when no explicit
URL is supplied. The n8n API key is read from the current process environment or,
by default, from Azure Key Vault at runtime. Secret values are never printed.

Most actions are read-only. Write access is intentionally limited to explicit,
repository-controlled workflow sync actions. This helper does not expose a generic
workflow creation/update primitive.

.PARAMETER Action
One of: TestConnection, ListWorkflows, GetWorkflow, ListExecutions,
ListCredentials, SyncHealthCheck, SyncImportWafEvents, SyncTriageOneEvent.

.PARAMETER ResourceGroupName
Azure resource group containing the Container App and Key Vault.

.PARAMETER ContainerAppName
Azure Container App hosting n8n.

.PARAMETER BaseUrl
Optional explicit n8n base URL. Defaults to N8N_BASE_URL, then Azure discovery.

.PARAMETER ApiKey
Optional explicit API key. Defaults to N8N_API_KEY, then Key Vault lookup.

.PARAMETER KeyVaultName
Optional explicit Key Vault name. If omitted, the first vault in the target
resource group is used.

.PARAMETER ApiKeySecretName
Key Vault secret containing the n8n API key. Defaults to N8N_API_KEY_SECRET_NAME
or 'n8n-api-key'.

.PARAMETER WorkflowId
Required for GetWorkflow.

.PARAMETER PostgresCredentialName
Existing n8n Postgres credential used by constrained workflow sync actions. Only
credential metadata (id/name/type) is read; secret values are never requested from
n8n.

.PARAMETER Limit
Maximum number of items requested per API page.

.EXAMPLE
./tools/n8n-api.ps1 -Action TestConnection

.EXAMPLE
./tools/n8n-api.ps1 -Action ListCredentials

.EXAMPLE
./tools/n8n-api.ps1 -Action SyncHealthCheck

.EXAMPLE
./tools/n8n-api.ps1 -Action SyncImportWafEvents

.EXAMPLE
./tools/n8n-api.ps1 -Action GetWorkflow -WorkflowId '<workflow-id>'
#>
[CmdletBinding()]
param(
    [Parameter()]
    [ValidateSet(
        'TestConnection',
        'ListWorkflows',
        'GetWorkflow',
        'ListExecutions',
        'ListCredentials',
        'SyncHealthCheck',
        'SyncImportWafEvents',
        'SyncTriageOneEvent'
    )]
    [string]$Action = 'TestConnection',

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
        if ([string]::IsNullOrWhiteSpace($env:N8N_API_KEY_SECRET_NAME)) {
            'n8n-api-key'
        }
        else {
            $env:N8N_API_KEY_SECRET_NAME
        }
    ),

    [Parameter()]
    [string]$WorkflowId,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$PostgresCredentialName = 'Postgres - WAF Triage',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$OpenAICredentialName = 'OpenAI - Thesis Runtime',

    [Parameter()]
    [ValidateRange(1, 250)]
    [int]$Limit = 100
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:HealthCheckWorkflowName = '00 - WAF Triage - Health Check'
$script:HealthCheckWorkflowPath = Join-Path $PSScriptRoot '../n8n/workflows/00-waf-triage-health-check.json'
$script:ImportWafEventsWorkflowName = '01 - WAF Triage - Import WAF Events'
$script:ImportWafEventsWorkflowPath = Join-Path $PSScriptRoot '../n8n/workflows/01-import-waf-events.json'
$script:TriageOneEventWorkflowName = '02 - WAF Triage - Triage One Event'
$script:TriageOneEventWorkflowPath = Join-Path $PSScriptRoot '../n8n/workflows/02-triage-one-event.json'

function Invoke-AzText {
    param(
        [Parameter(Mandatory)]
        [string[]]$Arguments
    )

    if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
        throw 'Azure CLI (az) was not found.'
    }

    $result = & az @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        $message = ($result | Out-String).Trim()
        throw "Azure CLI command failed. $message"
    }

    return (($result | Out-String).Trim())
}

function Resolve-N8nBaseUrl {
    if (-not [string]::IsNullOrWhiteSpace($BaseUrl)) {
        return $BaseUrl.TrimEnd('/')
    }

    $fqdn = Invoke-AzText -Arguments @(
        'containerapp', 'show',
        '--resource-group', $ResourceGroupName,
        '--name', $ContainerAppName,
        '--query', 'properties.configuration.ingress.fqdn',
        '--output', 'tsv',
        '--only-show-errors'
    )

    if ([string]::IsNullOrWhiteSpace($fqdn)) {
        throw "Could not resolve the n8n FQDN from Container App '$ContainerAppName'."
    }

    return "https://$fqdn"
}

function Resolve-N8nApiKey {
    if (-not [string]::IsNullOrWhiteSpace($ApiKey)) {
        return $ApiKey
    }

    $resolvedVaultName = $KeyVaultName
    if ([string]::IsNullOrWhiteSpace($resolvedVaultName)) {
        $resolvedVaultName = Invoke-AzText -Arguments @(
            'keyvault', 'list',
            '--resource-group', $ResourceGroupName,
            '--query', '[0].name',
            '--output', 'tsv',
            '--only-show-errors'
        )
    }

    if ([string]::IsNullOrWhiteSpace($resolvedVaultName)) {
        throw "No Key Vault was found in resource group '$ResourceGroupName'."
    }

    try {
        $secretValue = Invoke-AzText -Arguments @(
            'keyvault', 'secret', 'show',
            '--vault-name', $resolvedVaultName,
            '--name', $ApiKeySecretName,
            '--query', 'value',
            '--output', 'tsv',
            '--only-show-errors'
        )
    }
    catch {
        throw "Could not read n8n API key secret '$ApiKeySecretName' from Key Vault '$resolvedVaultName'. If your secret uses another name, pass -ApiKeySecretName '<name>'."
    }

    if ([string]::IsNullOrWhiteSpace($secretValue)) {
        throw "The n8n API key secret '$ApiKeySecretName' is empty."
    }

    return $secretValue
}

function Invoke-N8nRequest {
    param(
        [Parameter(Mandatory)]
        [ValidateSet('GET', 'POST', 'PUT')]
        [string]$Method,

        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter()]
        [AllowNull()]
        [object]$Body = $null
    )

    $uri = '{0}/api/v1/{1}' -f $script:N8nBaseUrl, $Path.TrimStart('/')
    $headers = @{
        'X-N8N-API-KEY' = $script:N8nApiKey
        'Accept' = 'application/json'
    }

    try {
        if ($null -eq $Body) {
            return Invoke-RestMethod -Uri $uri -Method $Method -Headers $headers
        }

        $jsonBody = $Body | ConvertTo-Json -Depth 100 -Compress
        return Invoke-RestMethod `
            -Uri $uri `
            -Method $Method `
            -Headers $headers `
            -ContentType 'application/json' `
            -Body $jsonBody
    }
    catch {
        $statusCode = $null
        $responseMessage = $null

        if ($null -ne $_.Exception.Response) {
            try {
                $statusCode = [int]$_.Exception.Response.StatusCode
            }
            catch {
                $statusCode = $null
            }
        }

        if (-not [string]::IsNullOrWhiteSpace($_.ErrorDetails.Message)) {
            $responseMessage = $_.ErrorDetails.Message.Trim()
        }
        elseif ($null -ne $_.Exception.Response -and $null -ne $_.Exception.Response.Content) {
            try {
                $responseMessage = $_.Exception.Response.Content.ReadAsStringAsync().GetAwaiter().GetResult().Trim()
            }
            catch {
                $responseMessage = $null
            }
        }

        if (-not [string]::IsNullOrWhiteSpace($responseMessage) -and
            -not [string]::IsNullOrWhiteSpace($script:N8nApiKey)) {
            $responseMessage = $responseMessage.Replace($script:N8nApiKey, '[REDACTED_API_KEY]')
        }

        if (-not [string]::IsNullOrWhiteSpace($responseMessage) -and $responseMessage.Length -gt 2000) {
            $responseMessage = $responseMessage.Substring(0, 2000) + '...[truncated]'
        }

        $detailSuffix = if ([string]::IsNullOrWhiteSpace($responseMessage)) {
            ''
        }
        else {
            " Response: $responseMessage"
        }

        if ($null -ne $statusCode) {
            if ($statusCode -in @(401, 403)) {
                throw "n8n API request failed with HTTP $statusCode for '$Method $Path'. Check API-key authentication and required scopes.$detailSuffix"
            }

            throw "n8n API request failed with HTTP $statusCode for '$Method $Path'.$detailSuffix"
        }

        throw "n8n API request failed for '$Method $Path': $($_.Exception.Message)$detailSuffix"
    }
}

function Invoke-N8nGet {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    return Invoke-N8nRequest -Method GET -Path $Path
}

function Get-N8nCredentialMetadata {
    $response = Invoke-N8nGet -Path 'credentials?limit=250'
    return @($response.data)
}

function Resolve-PostgresCredentialMetadata {
    $credentials = @(Get-N8nCredentialMetadata)
    $matches = @(
        $credentials | Where-Object {
            $_.name -eq $PostgresCredentialName -and $_.type -eq 'postgres'
        }
    )

    if ($matches.Count -eq 0) {
        $availablePostgres = @(
            $credentials |
                Where-Object { $_.type -eq 'postgres' } |
                ForEach-Object { $_.name }
        )

        $availableText = if ($availablePostgres.Count -gt 0) {
            $availablePostgres -join ', '
        }
        else {
            '<none>'
        }

        throw "No PostgreSQL credential named '$PostgresCredentialName' was found. Available PostgreSQL credential names: $availableText"
    }

    if ($matches.Count -gt 1) {
        throw "More than one PostgreSQL credential is named '$PostgresCredentialName'. Rename one credential so the binding is unambiguous."
    }

    return $matches[0]
}

function Resolve-OpenAICredentialMetadata {
    $credentials = @(Get-N8nCredentialMetadata)

    $matches = @(
        $credentials | Where-Object {
            $_.name -eq $OpenAICredentialName -and
            $_.type -eq 'openAiApi'
        }
    )

    if ($matches.Count -eq 0) {
        $availableOpenAI = @(
            $credentials |
                Where-Object { $_.type -eq 'openAiApi' } |
                ForEach-Object { $_.name }
        )

        $availableText = if ($availableOpenAI.Count -gt 0) {
            $availableOpenAI -join ', '
        }
        else {
            '<none>'
        }

        throw "No OpenAI credential named '$OpenAICredentialName' was found. Available OpenAI credential names: $availableText"
    }

    if ($matches.Count -gt 1) {
        throw "More than one OpenAI credential is named '$OpenAICredentialName'. Rename one credential so the binding is unambiguous."
    }

    return $matches[0]
}

function Sync-HealthCheckWorkflow {
    if (-not (Test-Path -LiteralPath $script:HealthCheckWorkflowPath -PathType Leaf)) {
        throw "Health-check definition was not found at '$script:HealthCheckWorkflowPath'."
    }

    $credential = Resolve-PostgresCredentialMetadata

    $workflow = Get-Content -LiteralPath $script:HealthCheckWorkflowPath -Raw |
        ConvertFrom-Json -Depth 100

    if ($workflow.name -ne $script:HealthCheckWorkflowName) {
        throw "Refusing to write workflow '$($workflow.name)'. SyncHealthCheck may only manage '$script:HealthCheckWorkflowName'."
    }

    $postgresNodes = @(
        $workflow.nodes | Where-Object { $_.type -eq 'n8n-nodes-base.postgres' }
    )

    if ($postgresNodes.Count -ne 1) {
        throw 'Health-check workflow must contain exactly one PostgreSQL node.'
    }

    $postgresNodes[0].credentials.postgres.id = $credential.id
    $postgresNodes[0].credentials.postgres.name = $credential.name

    $workflowList = Invoke-N8nGet -Path 'workflows?limit=250'
    $existing = @(
        $workflowList.data | Where-Object { $_.name -eq $script:HealthCheckWorkflowName }
    )

    if ($existing.Count -gt 1) {
        throw "More than one workflow is named '$script:HealthCheckWorkflowName'. Refusing to choose one automatically."
    }

    if ($existing.Count -eq 0) {
        $written = Invoke-N8nRequest -Method POST -Path 'workflows' -Body $workflow
        $operation = 'Created'
    }
    else {
        $workflowIdToUpdate = $existing[0].id
        $written = Invoke-N8nRequest `
            -Method PUT `
            -Path "workflows/$($workflowIdToUpdate)" `
            -Body $workflow
        $operation = 'Updated'
    }

    $readBack = Invoke-N8nGet -Path "workflows/$($written.id)"

    [pscustomobject]@{
        Operation = $operation
        WorkflowId = $readBack.id
        Name = $readBack.name
        Active = $readBack.active
        PostgresCredentialName = $credential.name
        PostgresCredentialId = $credential.id
        NodeCount = @($readBack.nodes).Count
        UpdatedAt = $readBack.updatedAt
    }
}

function Sync-ImportWafEventsWorkflow {
    if (-not (Test-Path -LiteralPath $script:ImportWafEventsWorkflowPath -PathType Leaf)) {
        throw "WF-01 definition was not found at '$script:ImportWafEventsWorkflowPath'."
    }

    $credential = Resolve-PostgresCredentialMetadata

    $workflow = Get-Content -LiteralPath $script:ImportWafEventsWorkflowPath -Raw |
        ConvertFrom-Json -Depth 100

    if ($workflow.name -ne $script:ImportWafEventsWorkflowName) {
        throw "Refusing to write workflow '$($workflow.name)'. SyncImportWafEvents may only manage '$script:ImportWafEventsWorkflowName'."
    }

    $topLevelProperties = @($workflow.PSObject.Properties.Name)
    foreach ($requiredProperty in @('name', 'nodes', 'connections', 'settings')) {
        if ($topLevelProperties -notcontains $requiredProperty) {
            throw "WF-01 definition is missing required top-level property '$requiredProperty'."
        }
    }

    if ($topLevelProperties -contains 'active') {
        throw 'WF-01 source definition must not contain an active field. Publishing/activation is intentionally out of scope.'
    }

    $expectedNodes = [ordered]@{
        'Upload WAF CSV Export' = 'n8n-nodes-base.formTrigger'
        'Parse WAF CSV' = 'n8n-nodes-base.extractFromFile'
        'Validate Batch' = 'n8n-nodes-base.code'
        'Normalize Events & Build Hash Input' = 'n8n-nodes-base.code'
        'Compute Content Hash' = 'n8n-nodes-base.crypto'
        'Upsert-Check WAF Event' = 'n8n-nodes-base.postgres'
        'Build Import Summary' = 'n8n-nodes-base.code'
    }

    if (@($workflow.nodes).Count -ne $expectedNodes.Count) {
        throw "WF-01 must contain exactly $($expectedNodes.Count) approved nodes. Found $(@($workflow.nodes).Count)."
    }

    foreach ($expectedNodeName in $expectedNodes.Keys) {
        $matches = @(
            $workflow.nodes | Where-Object { $_.name -eq $expectedNodeName }
        )

        if ($matches.Count -ne 1) {
            throw "WF-01 must contain exactly one node named '$expectedNodeName'. Found $($matches.Count)."
        }

        if ($matches[0].type -ne $expectedNodes[$expectedNodeName]) {
            throw "WF-01 node '$expectedNodeName' must have type '$($expectedNodes[$expectedNodeName])', found '$($matches[0].type)'."
        }
    }

    $postgresNodes = @(
        $workflow.nodes | Where-Object { $_.type -eq 'n8n-nodes-base.postgres' }
    )

    if ($postgresNodes.Count -ne 1) {
        throw 'WF-01 must contain exactly one PostgreSQL node.'
    }

    if ($postgresNodes[0].credentials.postgres.name -ne $PostgresCredentialName) {
        throw "WF-01 PostgreSQL credential name must be '$PostgresCredentialName'."
    }

    if ($postgresNodes[0].credentials.postgres.id -ne '__POSTGRES_CREDENTIAL_ID__') {
        throw 'WF-01 repository definition must use the __POSTGRES_CREDENTIAL_ID__ placeholder rather than a live credential ID.'
    }

    if ($postgresNodes[0].parameters.operation -ne 'executeQuery') {
        throw 'WF-01 PostgreSQL node must use the executeQuery operation.'
    }

    if ([string]::IsNullOrWhiteSpace($postgresNodes[0].parameters.query)) {
        throw 'WF-01 PostgreSQL query must not be empty.'
    }

    if ($postgresNodes[0].parameters.query -notmatch '\bwaf_event\b') {
        throw 'WF-01 PostgreSQL query must target the waf_event table.'
    }

    $postgresNodes[0].credentials.postgres.id = $credential.id
    $postgresNodes[0].credentials.postgres.name = $credential.name

    $workflowBody = [ordered]@{
        name = $workflow.name
        nodes = $workflow.nodes
        connections = $workflow.connections
        settings = $workflow.settings
    }

    $workflowList = Invoke-N8nGet -Path 'workflows?limit=250'
    $existing = @(
        $workflowList.data | Where-Object { $_.name -eq $script:ImportWafEventsWorkflowName }
    )

    if ($existing.Count -gt 1) {
        throw "More than one workflow is named '$script:ImportWafEventsWorkflowName'. Refusing to choose one automatically."
    }

    if ($existing.Count -eq 1 -and [bool]$existing[0].active) {
        throw "WF-01 '$script:ImportWafEventsWorkflowName' is active/published. Refusing to update an active workflow. Unpublish it first."
    }

    if ($existing.Count -eq 0) {
        $written = Invoke-N8nRequest -Method POST -Path 'workflows' -Body $workflowBody
        $operation = 'Created'
    }
    else {
        $workflowIdToUpdate = $existing[0].id
        $written = Invoke-N8nRequest `
            -Method PUT `
            -Path "workflows/$($workflowIdToUpdate)" `
            -Body $workflowBody
        $operation = 'Updated'
    }

    $readBack = Invoke-N8nGet -Path "workflows/$($written.id)"

    if ([bool]$readBack.active) {
        throw 'WF-01 unexpectedly became active/published after synchronization. No activation was requested.'
    }

    $readBackPostgresNodes = @(
        $readBack.nodes | Where-Object { $_.type -eq 'n8n-nodes-base.postgres' }
    )

    if ($readBackPostgresNodes.Count -ne 1 -or
        $readBackPostgresNodes[0].credentials.postgres.id -ne $credential.id) {
        throw 'WF-01 read-back verification failed: PostgreSQL credential binding does not match the resolved credential.'
    }

    [pscustomobject]@{
        Operation = $operation
        WorkflowId = $readBack.id
        Name = $readBack.name
        Active = $readBack.active
        PostgresCredentialName = $credential.name
        PostgresCredentialId = $credential.id
        NodeCount = @($readBack.nodes).Count
        UpdatedAt = $readBack.updatedAt
    }
}

function Sync-TriageOneEventWorkflow {
    if (-not (Test-Path -LiteralPath $script:TriageOneEventWorkflowPath -PathType Leaf)) {
        throw "WF-02 definition was not found at '$script:TriageOneEventWorkflowPath'."
    }

    $postgresCredential = Resolve-PostgresCredentialMetadata
    $openAICredential = Resolve-OpenAICredentialMetadata

    $workflow = Get-Content `
        -LiteralPath $script:TriageOneEventWorkflowPath `
        -Raw |
        ConvertFrom-Json -Depth 100

    if ($workflow.name -ne $script:TriageOneEventWorkflowName) {
        throw "Refusing to write workflow '$($workflow.name)'. SyncTriageOneEvent may only manage '$script:TriageOneEventWorkflowName'."
    }

    $topLevelProperties = @($workflow.PSObject.Properties.Name)

    foreach ($requiredProperty in @(
        'name',
        'nodes',
        'connections',
        'settings'
    )) {
        if ($topLevelProperties -notcontains $requiredProperty) {
            throw "WF-02 definition is missing required top-level property '$requiredProperty'."
        }
    }

    if ($topLevelProperties -contains 'active') {
        throw 'WF-02 source definition must not contain an active field. Publishing/activation is intentionally out of scope.'
    }

    $expectedNodes = [ordered]@{
        'Dev Form Trigger' = 'n8n-nodes-base.formTrigger'
        'Validate Form Input' = 'n8n-nodes-base.code'
        'Load Event + Run + Duplicate Check' = 'n8n-nodes-base.postgres'
        'Evaluate Preflight' = 'n8n-nodes-base.code'
        'Preflight Passed?' = 'n8n-nodes-base.if'
        'Stop: Preflight Failed' = 'n8n-nodes-base.stopAndError'
        'Load Static Context + CRS Metadata' = 'n8n-nodes-base.postgres'
        'Assemble Deterministic Context' = 'n8n-nodes-base.code'
        'Memory Enabled?' = 'n8n-nodes-base.if'
        'Retrieve Validated Memories' = 'n8n-nodes-base.postgres'
        'Fold Memories Into Context' = 'n8n-nodes-base.code'
        'Set Empty Memories' = 'n8n-nodes-base.code'
        'Build Context Packet' = 'n8n-nodes-base.code'
        'Build Prompt Messages' = 'n8n-nodes-base.code'
        'OpenAI - Triage Event' = '@n8n/n8n-nodes-langchain.openAi'
        'Capture Timing & Raw Response' = 'n8n-nodes-base.code'
        'Validate Model Output' = 'n8n-nodes-base.code'
        'Insert Triage Result + Context Usage + Memory Retrieval' = 'n8n-nodes-base.postgres'
        'Build Final Result' = 'n8n-nodes-base.code'
        'WF-06 Subworkflow Trigger' = 'n8n-nodes-base.executeWorkflowTrigger'
    }

    if (@($workflow.nodes).Count -ne $expectedNodes.Count) {
        throw "WF-02 must contain exactly $($expectedNodes.Count) approved nodes. Found $(@($workflow.nodes).Count)."
    }

    foreach ($expectedNodeName in $expectedNodes.Keys) {
        $matches = @(
            $workflow.nodes |
                Where-Object { $_.name -eq $expectedNodeName }
        )

        if ($matches.Count -ne 1) {
            throw "WF-02 must contain exactly one node named '$expectedNodeName'. Found $($matches.Count)."
        }

        if ($matches[0].type -ne $expectedNodes[$expectedNodeName]) {
            throw "WF-02 node '$expectedNodeName' must have type '$($expectedNodes[$expectedNodeName])', found '$($matches[0].type)'."
        }
    }

    $subworkflowTrigger = @(
        $workflow.nodes |
            Where-Object { $_.name -eq 'WF-06 Subworkflow Trigger' }
    )

    $triggerInputs = @($subworkflowTrigger[0].parameters.workflowInputs.values)
    if ($triggerInputs.Count -ne 2 -or
        $triggerInputs[0].name -ne 'event_id' -or $triggerInputs[0].type -ne 'number' -or
        $triggerInputs[1].name -ne 'experiment_run_id' -or $triggerInputs[1].type -ne 'number') {
        throw 'WF-02 subworkflow trigger must expose numeric event_id and experiment_run_id inputs.'
    }

    $postgresNodes = @(
        $workflow.nodes |
            Where-Object {
                $_.type -eq 'n8n-nodes-base.postgres'
            }
    )

    if ($postgresNodes.Count -ne 4) {
        throw "WF-02 must contain exactly four PostgreSQL nodes. Found $($postgresNodes.Count)."
    }

    foreach ($postgresNode in $postgresNodes) {
        if ($postgresNode.credentials.postgres.name -ne $PostgresCredentialName) {
            throw "WF-02 PostgreSQL node '$($postgresNode.name)' must use credential name '$PostgresCredentialName'."
        }

        if ($postgresNode.credentials.postgres.id -ne '__POSTGRES_CREDENTIAL_ID__') {
            throw "WF-02 PostgreSQL node '$($postgresNode.name)' must use the __POSTGRES_CREDENTIAL_ID__ placeholder."
        }

        if ($postgresNode.parameters.operation -ne 'executeQuery') {
            throw "WF-02 PostgreSQL node '$($postgresNode.name)' must use the executeQuery operation."
        }

        if ([string]::IsNullOrWhiteSpace($postgresNode.parameters.query)) {
            throw "WF-02 PostgreSQL node '$($postgresNode.name)' has an empty query."
        }
    }

    $openAINodes = @(
        $workflow.nodes |
            Where-Object {
                $_.type -eq '@n8n/n8n-nodes-langchain.openAi'
            }
    )

    if ($openAINodes.Count -ne 1) {
        throw "WF-02 must contain exactly one OpenAI inference node. Found $($openAINodes.Count)."
    }

    $openAINode = $openAINodes[0]

    if ($openAINode.name -ne 'OpenAI - Triage Event') {
        throw "The WF-02 OpenAI node must be named 'OpenAI - Triage Event'."
    }

    if ([decimal]$openAINode.typeVersion -ne [decimal]2.3) {
        throw "WF-02 OpenAI node must use typeVersion 2.3. Found '$($openAINode.typeVersion)'."
    }

    if ($openAINode.credentials.openAiApi.name -ne $OpenAICredentialName) {
        throw "WF-02 OpenAI credential name must be '$OpenAICredentialName'."
    }

    if ($openAINode.credentials.openAiApi.id -ne '__OPENAI_CREDENTIAL_ID__') {
        throw 'WF-02 repository definition must use the __OPENAI_CREDENTIAL_ID__ placeholder rather than a live credential ID.'
    }

    if ($openAINode.parameters.resource -ne 'text') {
        throw "WF-02 OpenAI node must use resource 'text'."
    }

    if ($openAINode.parameters.operation -ne 'response') {
        throw "WF-02 OpenAI node must use operation 'response'."
    }

    if ([bool]$openAINode.parameters.simplify) {
        throw 'WF-02 OpenAI node must have simplify=false so raw Responses API model/usage metadata is preserved.'
    }

    if ($openAINode.parameters.modelId.mode -ne 'id' -or
        $openAINode.parameters.modelId.value -ne '={{ $json.experimentRun.modelName }}') {
        throw 'WF-02 OpenAI model must be dynamically bound to experiment_run.model_name using modelId ID mode.'
    }

    if ([bool]$openAINode.parameters.options.store) {
        throw 'WF-02 OpenAI Responses API node must set store=false.'
    }

    if ([bool]$openAINode.parameters.options.parallelToolCalls) {
        throw 'WF-02 OpenAI Responses API node must set parallelToolCalls=false.'
    }

    if ([bool]$openAINode.parameters.options.truncation) {
        throw 'WF-02 OpenAI Responses API node must disable automatic truncation.'
    }

    if ($openAINode.parameters.options.reasoning.reasoningOptions.effort -ne '={{ $json.experimentRun.configuration.reasoningEffort }}') {
        throw 'WF-02 reasoning effort must come from experiment_run.configuration.reasoningEffort.'
    }

    if ($openAINode.parameters.options.textFormat.textOptions.verbosity -ne '={{ $json.experimentRun.configuration.textVerbosity }}') {
        throw 'WF-02 text verbosity must come from experiment_run.configuration.textVerbosity.'
    }

    if ($openAINode.parameters.options.textFormat.textOptions.type -ne 'json_schema') {
        throw 'WF-02 OpenAI Responses API node must request json_schema output.'
    }

    $forbiddenNodeTypes = @(
        'n8n-nodes-base.httpRequest',
        'n8n-nodes-base.executeCommand'
    )

    foreach ($forbiddenType in $forbiddenNodeTypes) {
        $forbiddenMatches = @(
            $workflow.nodes |
                Where-Object {
                    $_.type -eq $forbiddenType
                }
        )

        if ($forbiddenMatches.Count -gt 0) {
            throw "WF-02 contains forbidden node type '$forbiddenType'."
        }
    }

    #
    # Inject live credentials ONLY into the in-memory API payload.
    # The repository JSON retains placeholders.
    #
    foreach ($postgresNode in $postgresNodes) {
        $postgresNode.credentials.postgres.id = $postgresCredential.id
        $postgresNode.credentials.postgres.name = $postgresCredential.name
    }

    $openAINode.credentials.openAiApi.id = $openAICredential.id
    $openAINode.credentials.openAiApi.name = $openAICredential.name

    $workflowBody = [ordered]@{
        name = $workflow.name
        nodes = $workflow.nodes
        connections = $workflow.connections
        settings = $workflow.settings
    }

    $workflowList = Invoke-N8nGet -Path 'workflows?limit=250'

    $existing = @(
        $workflowList.data |
            Where-Object {
                $_.name -eq $script:TriageOneEventWorkflowName
            }
    )

    if ($existing.Count -gt 1) {
        throw "More than one workflow is named '$script:TriageOneEventWorkflowName'. Refusing to choose one automatically."
    }

    if ($existing.Count -eq 1 -and [bool]$existing[0].active) {
        throw "WF-02 '$script:TriageOneEventWorkflowName' is active/published. Refusing to update an active workflow. Unpublish it first."
    }

    if ($existing.Count -eq 0) {
        $written = Invoke-N8nRequest `
            -Method POST `
            -Path 'workflows' `
            -Body $workflowBody

        $operation = 'Created'
    }
    else {
        $workflowIdToUpdate = $existing[0].id

        $written = Invoke-N8nRequest `
            -Method PUT `
            -Path "workflows/$($workflowIdToUpdate)" `
            -Body $workflowBody

        $operation = 'Updated'
    }

    $readBack = Invoke-N8nGet `
        -Path "workflows/$($written.id)"

    if ([bool]$readBack.active) {
        throw 'WF-02 unexpectedly became active/published after synchronization. No activation was requested.'
    }

    if (@($readBack.nodes).Count -ne $expectedNodes.Count) {
        throw "WF-02 read-back verification failed: expected $($expectedNodes.Count) nodes, found $(@($readBack.nodes).Count)."
    }

    $readBackTrigger = @(
        $readBack.nodes |
            Where-Object { $_.name -eq 'WF-06 Subworkflow Trigger' }
    )
    if ($readBackTrigger.Count -ne 1 -or
        $readBackTrigger[0].type -ne 'n8n-nodes-base.executeWorkflowTrigger') {
        throw 'WF-02 read-back verification failed: WF-06 Subworkflow Trigger is missing or has the wrong type.'
    }

    $readBackPostgresNodes = @(
        $readBack.nodes |
            Where-Object {
                $_.type -eq 'n8n-nodes-base.postgres'
            }
    )

    if ($readBackPostgresNodes.Count -ne 4) {
        throw 'WF-02 read-back verification failed: expected exactly four PostgreSQL nodes.'
    }

    foreach ($postgresNode in $readBackPostgresNodes) {
        if ($postgresNode.credentials.postgres.id -ne $postgresCredential.id) {
            throw "WF-02 read-back verification failed: PostgreSQL credential mismatch on '$($postgresNode.name)'."
        }
    }

    $readBackOpenAINodes = @(
        $readBack.nodes |
            Where-Object {
                $_.type -eq '@n8n/n8n-nodes-langchain.openAi'
            }
    )

    if ($readBackOpenAINodes.Count -ne 1) {
        throw 'WF-02 read-back verification failed: expected exactly one OpenAI node.'
    }

    if ($readBackOpenAINodes[0].credentials.openAiApi.id -ne $openAICredential.id) {
        throw 'WF-02 read-back verification failed: OpenAI credential binding does not match the resolved credential.'
    }

    [pscustomobject]@{
        Operation = $operation
        WorkflowId = $readBack.id
        Name = $readBack.name
        Active = $readBack.active
        PostgresCredentialName = $postgresCredential.name
        PostgresCredentialId = $postgresCredential.id
        OpenAICredentialName = $openAICredential.name
        OpenAICredentialId = $openAICredential.id
        NodeCount = @($readBack.nodes).Count
        UpdatedAt = $readBack.updatedAt
    }
}

$script:N8nBaseUrl = Resolve-N8nBaseUrl
$script:N8nApiKey = Resolve-N8nApiKey

switch ($Action) {
    'TestConnection' {
        $response = Invoke-N8nGet -Path 'workflows?limit=1'
        $visibleWorkflows = 0
        if ($null -ne $response.data) {
            $visibleWorkflows = @($response.data).Count
        }

        [pscustomobject]@{
            Connected = $true
            BaseUrl = $script:N8nBaseUrl
            ApiEndpoint = "$($script:N8nBaseUrl)/api/v1"
            Authentication = 'X-N8N-API-KEY'
            WorkflowsReturned = $visibleWorkflows
        }
    }

    'ListWorkflows' {
        $response = Invoke-N8nGet -Path "workflows?limit=$Limit"
        @($response.data) | Select-Object id, name, active, createdAt, updatedAt
    }

    'GetWorkflow' {
        if ([string]::IsNullOrWhiteSpace($WorkflowId)) {
            throw '-WorkflowId is required for GetWorkflow.'
        }

        Invoke-N8nGet -Path "workflows/$WorkflowId"
    }

    'ListExecutions' {
        $response = Invoke-N8nGet -Path "executions?limit=$Limit"
        @($response.data) | Select-Object id, workflowId, status, mode, startedAt, stoppedAt, finished
    }

    'ListCredentials' {
        @(Get-N8nCredentialMetadata) |
            Select-Object id, name, type, createdAt, updatedAt
    }

    'SyncHealthCheck' {
        Sync-HealthCheckWorkflow
    }

    'SyncImportWafEvents' {
        Sync-ImportWafEventsWorkflow
    }

    'SyncTriageOneEvent' {
        Sync-TriageOneEventWorkflow
    }
}
