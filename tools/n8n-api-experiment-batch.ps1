#Requires -Version 7.0
<#
.SYNOPSIS
Validates or synchronizes WF-06 and the canonical WF-02 child contract.

.DESCRIPTION
This helper may update only `02 - WAF Triage - Triage One Event` and create or
update only `06 - WAF Triage - Experiment Batch`. Canonical WF-02 permanently contains the WF-06 subworkflow trigger and protocol-aware
context/memory retrieval. The helper injects existing n8n credential/workflow IDs only
into API payloads. It never
publishes or activates a workflow.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('ValidateExperimentBatch', 'SyncExperimentBatch')]
    [string]$Action,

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
    [ValidateNotNullOrEmpty()]
    [string]$PostgresCredentialName = 'Postgres - WAF Triage',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$OpenAiCredentialName = 'OpenAI - Thesis Runtime',

    [Parameter()]
    [ValidateRange(1, 250)]
    [int]$Limit = 100
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$validateOnly = $Action -eq 'ValidateExperimentBatch'
$wf02Name = '02 - WAF Triage - Triage One Event'
$wf04Name = '04 - WAF Triage - Create Validated Memory'
$wf06Name = '06 - WAF Triage - Experiment Batch'
$wf06Path = Join-Path $PSScriptRoot '../n8n/workflows/06-experiment-batch.json'
$canonicalWf02Path = Join-Path $PSScriptRoot '../n8n/workflows/02-triage-one-event.json'
$migrationV5Path = Join-Path $PSScriptRoot '../infra/database/migrations/005_experiment_batch_runner.sql'
$migrationV7Path = Join-Path $PSScriptRoot '../infra/database/migrations/007_frozen_memory_snapshot.sql'

function Has-Property {
    param(
        [AllowNull()][object]$Object,
        [Parameter(Mandatory)][string]$Name
    )
    return $null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]
}

function Get-OneNode {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][string]$Name
    )
    $matches = @($Workflow.nodes | Where-Object {
        (Has-Property -Object $_ -Name 'name') -and $_.name -eq $Name
    })
    if ($matches.Count -ne 1) {
        throw "Expected exactly one node '$Name'; found $($matches.Count)."
    }
    return $matches[0]
}

function Test-Wf02CanonicalContract {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][bool]$RepositorySource
    )

    if ($Workflow.name -ne $wf02Name) {
        throw "Unexpected WF-02 canonical workflow name '$($Workflow.name)'."
    }
    if ($RepositorySource -and (Has-Property -Object $Workflow -Name 'active')) {
        throw 'Repository WF-02 canonical workflow must not contain active.'
    }

    $trigger = Get-OneNode -Workflow $Workflow -Name 'WF-06 Subworkflow Trigger'
    if ($trigger.type -ne 'n8n-nodes-base.executeWorkflowTrigger') {
        throw 'WF-02 canonical workflow trigger has an unexpected node type.'
    }
    $inputs = @($trigger.parameters.workflowInputs.values)
    if ($inputs.Count -ne 2 -or
        $inputs[0].name -ne 'event_id' -or $inputs[0].type -ne 'number' -or
        $inputs[1].name -ne 'experiment_run_id' -or $inputs[1].type -ne 'number') {
        throw 'WF-02 canonical workflow trigger must expose numeric event_id and experiment_run_id inputs.'
    }

    $context = Get-OneNode -Workflow $Workflow -Name 'Load Static Context + CRS Metadata'
    if ([string]$context.parameters.query -notmatch 'experiment_run_context') {
        throw 'WF-02 canonical workflow static context must use the frozen run snapshot.'
    }
    if ([string]$context.parameters.options.queryReplacement -notmatch 'experimentRunId') {
        throw 'WF-02 canonical workflow static context must receive experiment_run_id.'
    }

    $retrieve = Get-OneNode -Workflow $Workflow -Name 'Retrieve Validated Memories'
    if ([string]$retrieve.parameters.query -notmatch 'experiment_run_event' -or
        [string]$retrieve.parameters.query -notmatch 'experiment_run_memory_snapshot') {
        throw 'WF-02 canonical workflow memory retrieval must support online cohort causality and frozen snapshots.'
    }
    if ([string]$retrieve.parameters.options.queryReplacement -notmatch 'event\.eventId') {
        throw 'WF-02 canonical workflow memory retrieval must receive current event_id.'
    }

    $postgresNodes = @($Workflow.nodes | Where-Object {
        $_.type -eq 'n8n-nodes-base.postgres'
    })
    $openAiNodes = @($Workflow.nodes | Where-Object {
        [string]$_.type -match '(?i)openai'
    })
    if ($postgresNodes.Count -lt 1) {
        throw 'WF-02 canonical workflow contains no PostgreSQL nodes.'
    }
    if ($openAiNodes.Count -ne 1) {
        throw "WF-02 canonical workflow must contain exactly one OpenAI node; found $($openAiNodes.Count)."
    }

    return [pscustomobject]@{
        Trigger = $trigger
        ContextNode = $context
        MemoryNode = $retrieve
        PostgresNodes = $postgresNodes
        OpenAiNodes = $openAiNodes
    }
}

function Test-Wf06Contract {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][bool]$RepositorySource
    )

    foreach ($property in @('name', 'nodes', 'connections', 'settings')) {
        if (-not (Has-Property -Object $Workflow -Name $property)) {
            throw "WF-06 is missing top-level '$property'."
        }
    }
    if ($Workflow.name -ne $wf06Name) {
        throw "Unexpected WF-06 workflow name '$($Workflow.name)'."
    }
    if ($RepositorySource -and (Has-Property -Object $Workflow -Name 'active')) {
        throw 'Repository WF-06 definition must not contain active.'
    }

    $expectedNodes = [ordered]@{
        'Manual Batch Form' = 'n8n-nodes-base.formTrigger'
        'When Executed by Another Workflow' = 'n8n-nodes-base.executeWorkflowTrigger'
        'Normalize Batch Request' = 'n8n-nodes-base.code'
        'Prepare Experiment Batch' = 'n8n-nodes-base.postgres'
        'Evaluate Batch Preparation' = 'n8n-nodes-base.code'
        'Lease Acquired?' = 'n8n-nodes-base.if'
        'Build Busy or Terminal Result' = 'n8n-nodes-base.code'
        'Memory Synchronization Needed?' = 'n8n-nodes-base.if'
        'Execute WF-04 Memory Synchronization' = 'n8n-nodes-base.executeWorkflow'
        'Reload Experiment Batch State' = 'n8n-nodes-base.postgres'
        'Evaluate Reloaded State' = 'n8n-nodes-base.code'
        'Ready to Dispatch?' = 'n8n-nodes-base.if'
        'Claim Deterministic Cohort Events' = 'n8n-nodes-base.postgres'
        'Loop Over Cohort Events' = 'n8n-nodes-base.splitInBatches'
        'Execute WF-02 Triage' = 'n8n-nodes-base.executeWorkflow'
        'Finalize Experiment Batch' = 'n8n-nodes-base.postgres'
        'Build Experiment Batch Result' = 'n8n-nodes-base.code'
    }

    if (@($Workflow.nodes).Count -ne $expectedNodes.Count) {
        throw "WF-06 must contain exactly $($expectedNodes.Count) nodes; found $(@($Workflow.nodes).Count)."
    }
    foreach ($entry in $expectedNodes.GetEnumerator()) {
        $node = Get-OneNode -Workflow $Workflow -Name $entry.Key
        if ($node.type -ne $entry.Value) {
            throw "WF-06 node '$($entry.Key)' has unexpected type '$($node.type)'."
        }
    }

    $postgresNodes = @($Workflow.nodes | Where-Object {
        $_.type -eq 'n8n-nodes-base.postgres'
    })
    if ($postgresNodes.Count -ne 4) {
        throw "WF-06 must contain exactly four PostgreSQL nodes; found $($postgresNodes.Count)."
    }
    foreach ($node in $postgresNodes) {
        if ($node.parameters.operation -ne 'executeQuery') {
            throw "WF-06 PostgreSQL node '$($node.name)' must use executeQuery."
        }
        if ($RepositorySource -and
            $node.credentials.postgres.id -ne '__POSTGRES_CREDENTIAL_ID__') {
            throw "WF-06 source PostgreSQL node '$($node.name)' must use the credential placeholder."
        }
    }

    $loop = Get-OneNode -Workflow $Workflow -Name 'Loop Over Cohort Events'
    if ([int]$loop.parameters.batchSize -ne 1) {
        throw 'WF-06 must invoke WF-02 sequentially with loop batchSize=1.'
    }

    $wf02Call = Get-OneNode -Workflow $Workflow -Name 'Execute WF-02 Triage'
    $wf04Call = Get-OneNode -Workflow $Workflow -Name 'Execute WF-04 Memory Synchronization'
    if ($RepositorySource -and
        $wf02Call.parameters.workflowId.value -ne '__WF02_WORKFLOW_ID__') {
        throw 'WF-06 WF-02 call must use the workflow-ID placeholder in Git.'
    }
    if ($RepositorySource -and
        $wf04Call.parameters.workflowId.value -ne '__WF04_WORKFLOW_ID__') {
        throw 'WF-06 WF-04 call must use the workflow-ID placeholder in Git.'
    }

    foreach ($call in @($wf02Call, $wf04Call)) {
        if (-not (Has-Property -Object $call.parameters.options -Name 'waitForSubWorkflow') -or
            -not [bool]$call.parameters.options.waitForSubWorkflow) {
            throw "WF-06 subworkflow node '$($call.name)' must wait for completion."
        }
    }

    $normalizeCode = [string](
        Get-OneNode -Workflow $Workflow -Name 'Normalize Batch Request'
    ).parameters.jsCode
    foreach ($required in @(
        'eventIds',
        'sourceExperimentRunId',
        'memorySourceExperimentRunId',
        'FROZEN_PRIOR_PERIOD',
        'eventFrom',
        'maximum: 100'
    )) {
        if ($normalizeCode -notmatch [regex]::Escape($required)) {
            throw "WF-06 input validation is missing '$required'."
        }
    }

    $preparationCode = [string](
        Get-OneNode -Workflow $Workflow -Name 'Evaluate Batch Preparation'
    ).parameters.jsCode
    foreach ($required in @(
        'contextCount',
        'conditionFingerprint',
        'memoryProtocol',
        'memorySnapshotCount',
        'leaseAcquired'
    )) {
        if ($preparationCode -notmatch [regex]::Escape($required)) {
            throw "WF-06 preparation validation is missing '$required'."
        }
    }

    $modelNodes = @($Workflow.nodes | Where-Object {
        [string]$_.type -match '(?i)openai|anthropic|langchain'
    })
    if ($modelNodes.Count -ne 0) {
        throw 'WF-06 must remain an LLM-free orchestration workflow.'
    }

    return [pscustomobject]@{
        PostgresNodes = $postgresNodes
        Wf02Call = $wf02Call
        Wf04Call = $wf04Call
    }
}

foreach ($path in @($wf06Path, $canonicalWf02Path, $migrationV5Path, $migrationV7Path)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required WF-06 source file was not found: '$path'."
    }
}

$wf02Canonical = Get-Content -LiteralPath $canonicalWf02Path -Raw |
    ConvertFrom-Json -Depth 100
$wf06 = Get-Content -LiteralPath $wf06Path -Raw |
    ConvertFrom-Json -Depth 100

$wf02Contract = Test-Wf02CanonicalContract -Workflow $wf02Canonical -RepositorySource $true
$wf06Contract = Test-Wf06Contract -Workflow $wf06 -RepositorySource $true

if ($validateOnly) {
    [pscustomobject]@{
        Validated = $true
        Name = $wf06.name
        WorkflowPath = $wf06Path
        NodeCount = @($wf06.nodes).Count
        Wf02WorkflowPath = $canonicalWf02Path
        SequentialDispatch = $true
        OnlineAdaptiveBatchSize = 1
        FrozenPriorPeriodBatchSize = '1-100; memory is immutable during held-out inference'
        MemoryProtocols = 'NONE; ONLINE_ADAPTIVE; FROZEN_PRIOR_PERIOD'
        FrozenMemory = 'Exact prior-period memory IDs + versions + deterministic fingerprint'
        FrozenContext = 'Exact organization/application/listener context-version snapshot'
        ConditionControl = 'Non-memory model/prompt/configuration fingerprint'
        MemorySynchronization = 'WF-04 only for ONLINE_ADAPTIVE'
        Cohort = 'Immutable, ordered, cloneable, fingerprinted; date-range materialization supported'
        Concurrency = 'Two-hour resumable database lease'
        Published = $false
    }
    return
}

function Invoke-AzText {
    param([Parameter(Mandatory)][string[]]$Arguments)
    if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
        throw 'Azure CLI (az) was not found.'
    }
    $result = & az @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Azure CLI command failed. $(($result | Out-String).Trim())"
    }
    return (($result | Out-String).Trim())
}

function Resolve-N8nBaseUrl {
    if (-not [string]::IsNullOrWhiteSpace($BaseUrl)) {
        return $BaseUrl.TrimEnd('/')
    }
    $arguments = @(
        'containerapp', 'show',
        '--resource-group', $ResourceGroupName,
        '--name', $ContainerAppName,
        '--query', 'properties.configuration.ingress.fqdn',
        '--output', 'tsv',
        '--only-show-errors'
    )
    $fqdn = Invoke-AzText -Arguments $arguments
    if ([string]::IsNullOrWhiteSpace($fqdn)) {
        throw "Could not resolve n8n FQDN from '$ContainerAppName'."
    }
    return "https://$fqdn"
}

function Resolve-N8nApiKey {
    if (-not [string]::IsNullOrWhiteSpace($ApiKey)) {
        return $ApiKey
    }
    $vault = $KeyVaultName
    if ([string]::IsNullOrWhiteSpace($vault)) {
        $arguments = @(
            'keyvault', 'list',
            '--resource-group', $ResourceGroupName,
            '--query', '[0].name',
            '--output', 'tsv',
            '--only-show-errors'
        )
        $vault = Invoke-AzText -Arguments $arguments
    }
    if ([string]::IsNullOrWhiteSpace($vault)) {
        throw "No Key Vault found in '$ResourceGroupName'."
    }
    $arguments = @(
        'keyvault', 'secret', 'show',
        '--vault-name', $vault,
        '--name', $ApiKeySecretName,
        '--query', 'value',
        '--output', 'tsv',
        '--only-show-errors'
    )
    $secret = Invoke-AzText -Arguments $arguments
    if ([string]::IsNullOrWhiteSpace($secret)) {
        throw "n8n API key secret '$ApiKeySecretName' is empty."
    }
    return $secret
}

function Invoke-N8nRequest {
    param(
        [Parameter(Mandatory)]
        [ValidateSet('GET', 'POST', 'PUT')]
        [string]$Method,

        [Parameter(Mandatory)]
        [string]$Path,

        [AllowNull()][object]$Body = $null
    )

    $request = @{
        Uri = '{0}/api/v1/{1}' -f $script:N8nBaseUrl, $Path.TrimStart('/')
        Method = $Method
        Headers = @{
            'X-N8N-API-KEY' = $script:N8nApiKey
            'Accept' = 'application/json'
        }
    }
    if ($null -ne $Body) {
        $request.ContentType = 'application/json'
        $request.Body = $Body | ConvertTo-Json -Depth 100 -Compress
    }
    try {
        return Invoke-RestMethod @request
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

function Get-N8nWorkflowList {
    $response = Invoke-N8nRequest -Method GET -Path "workflows?limit=$Limit"
    return @($response.data)
}

function Get-OneRemoteWorkflow {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Workflows,

        [Parameter(Mandatory)][string]$Name,

        [Parameter()][switch]$AllowMissing
    )
    $matches = @($Workflows | Where-Object { $_.name -eq $Name })
    if ($AllowMissing -and $matches.Count -eq 0) {
        return $null
    }
    if ($matches.Count -ne 1) {
        throw "Expected exactly one n8n workflow '$Name'; found $($matches.Count)."
    }
    return $matches[0]
}

function Get-OneCredential {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Credentials,

        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Type
    )
    $matches = @($Credentials | Where-Object {
        $_.name -eq $Name -and $_.type -eq $Type
    })
    if ($matches.Count -ne 1) {
        throw "Expected exactly one n8n credential '$Name' of type '$Type'; found $($matches.Count)."
    }
    return $matches[0]
}

function New-WorkflowApiBody {
    param([Parameter(Mandatory)][object]$Workflow)
    return [ordered]@{
        name = $Workflow.name
        nodes = $Workflow.nodes
        connections = $Workflow.connections
        settings = $Workflow.settings
    }
}

$script:N8nBaseUrl = Resolve-N8nBaseUrl
$script:N8nApiKey = Resolve-N8nApiKey

$credentialResponse = Invoke-N8nRequest -Method GET -Path 'credentials?limit=250'
$credentials = @($credentialResponse.data)
$postgresCredential = Get-OneCredential -Credentials $credentials -Name $PostgresCredentialName -Type 'postgres'
$openAiCredential = Get-OneCredential -Credentials $credentials -Name $OpenAiCredentialName -Type 'openAiApi'

$remoteWorkflows = Get-N8nWorkflowList
$remoteWf02 = Get-OneRemoteWorkflow -Workflows $remoteWorkflows -Name $wf02Name
$remoteWf04 = Get-OneRemoteWorkflow -Workflows $remoteWorkflows -Name $wf04Name
$remoteWf06 = Get-OneRemoteWorkflow -Workflows $remoteWorkflows -Name $wf06Name -AllowMissing

foreach ($node in $wf02Contract.PostgresNodes) {
    $node.credentials.postgres.id = $postgresCredential.id
    $node.credentials.postgres.name = $postgresCredential.name
}
foreach ($node in $wf02Contract.OpenAiNodes) {
    $node.credentials.openAiApi.id = $openAiCredential.id
    $node.credentials.openAiApi.name = $openAiCredential.name
}

$wf02Body = New-WorkflowApiBody -Workflow $wf02Canonical
$null = Invoke-N8nRequest -Method PUT -Path "workflows/$($remoteWf02.id)" -Body $wf02Body
$verifiedWf02 = Invoke-N8nRequest -Method GET -Path "workflows/$($remoteWf02.id)"
$null = Test-Wf02CanonicalContract -Workflow $verifiedWf02 -RepositorySource $false

foreach ($node in $wf06Contract.PostgresNodes) {
    $node.credentials.postgres.id = $postgresCredential.id
    $node.credentials.postgres.name = $postgresCredential.name
}
$wf06Contract.Wf02Call.parameters.workflowId.value = [string]$remoteWf02.id
$wf06Contract.Wf04Call.parameters.workflowId.value = [string]$remoteWf04.id

$wf06Body = New-WorkflowApiBody -Workflow $wf06
if ($null -eq $remoteWf06) {
    $syncResponse = Invoke-N8nRequest -Method POST -Path 'workflows' -Body $wf06Body
    $wf06Id = [string]$syncResponse.id
    $operation = 'Created'
}
else {
    $null = Invoke-N8nRequest -Method PUT -Path "workflows/$($remoteWf06.id)" -Body $wf06Body
    $wf06Id = [string]$remoteWf06.id
    $operation = 'Updated'
}

if ([string]::IsNullOrWhiteSpace($wf06Id)) {
    throw 'WF-06 synchronization did not return a workflow ID.'
}

$verifiedWf06 = Invoke-N8nRequest -Method GET -Path "workflows/$wf06Id"
$null = Test-Wf06Contract -Workflow $verifiedWf06 -RepositorySource $false

$verifiedWf02Trigger = Get-OneNode -Workflow $verifiedWf02 -Name 'WF-06 Subworkflow Trigger'
$verifiedWf02Call = Get-OneNode -Workflow $verifiedWf06 -Name 'Execute WF-02 Triage'
$verifiedWf04Call = Get-OneNode -Workflow $verifiedWf06 -Name 'Execute WF-04 Memory Synchronization'

if ([string]$verifiedWf02Call.parameters.workflowId.value -ne [string]$remoteWf02.id) {
    throw 'WF-06 read-back verification failed for the WF-02 workflow ID.'
}
if ([string]$verifiedWf04Call.parameters.workflowId.value -ne [string]$remoteWf04.id) {
    throw 'WF-06 read-back verification failed for the WF-04 workflow ID.'
}

$active = $null
if (Has-Property -Object $verifiedWf06 -Name 'active') {
    $active = [bool]$verifiedWf06.active
}

[pscustomobject]@{
    Operation = $operation
    WorkflowId = $wf06Id
    Name = $verifiedWf06.name
    Active = $active
    NodeCount = @($verifiedWf06.nodes).Count
    Wf02WorkflowId = $remoteWf02.id
    Wf02RuntimeTrigger = $verifiedWf02Trigger.name
    Wf02FrozenContext = $true
    Wf04WorkflowId = $remoteWf04.id
    PostgresCredentialName = $postgresCredential.name
    OpenAiCredentialName = $openAiCredential.name
    SequentialDispatch = $true
    Published = $false
}
