#Requires -Version 7.0
<#
.SYNOPSIS
Validates or synchronizes WF-07 paired evaluation and export.

.DESCRIPTION
This constrained helper may create or update only
`07 - WAF Triage - Evaluation and Export`. It resolves the existing PostgreSQL
credential by metadata, injects the credential ID only into the API payload,
reads the workflow back for verification, and never activates or publishes it.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [ValidateSet('ValidateEvaluation', 'InspectEvaluation', 'SyncEvaluation')]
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
        if ([string]::IsNullOrWhiteSpace($env:N8N_API_KEY_SECRET_NAME)) { 'n8n-api-key' }
        else { $env:N8N_API_KEY_SECRET_NAME }
    ),

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$PostgresCredentialName = 'Postgres - WAF Triage',

    [Parameter()]
    [ValidateRange(1, 250)]
    [int]$Limit = 100
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$validateOnly = $Action -eq 'ValidateEvaluation'
$workflowName = '07 - WAF Triage - Evaluation and Export'
$workflowPath = Join-Path $PSScriptRoot '../n8n/workflows/07-evaluation-and-export.json'
$loadSqlPath = Join-Path $PSScriptRoot '../infra/database/queries/wf07/load-paired-evaluation-dataset.sql'
$persistSqlPath = Join-Path $PSScriptRoot '../infra/database/queries/wf07/persist-paired-evaluation.sql'
$migrationPath = Join-Path $PSScriptRoot '../infra/database/migrations/006_paired_evaluation.sql'
$releaseMigrationPath = Join-Path $PSScriptRoot '../infra/database/migrations/010_wf07_release_integrity.sql'
$protocolMigrationPath = Join-Path $PSScriptRoot '../infra/database/migrations/009_wf07_protocol_provenance.sql'
$postHocMigrationPath = Join-Path $PSScriptRoot '../infra/database/migrations/014_wf07_post_hoc_feedback_source.sql'

function Has-Property {
    param([AllowNull()][object]$Object, [Parameter(Mandatory)][string]$Name)
    return $null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]
}

function Normalize-Text {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    return (($Text -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd("`n")
}

function Get-OneNode {
    param([Parameter(Mandatory)][object]$Workflow, [Parameter(Mandatory)][string]$Name)
    $matches = @($Workflow.nodes | Where-Object {
        (Has-Property -Object $_ -Name 'name') -and $_.name -eq $Name
    })
    if ($matches.Count -ne 1) {
        throw "Expected exactly one WF-07 node '$Name'; found $($matches.Count)."
    }
    return $matches[0]
}

function Test-Wf07Contract {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][bool]$RepositorySource
    )

    foreach ($property in @('name', 'nodes', 'connections', 'settings')) {
        if (-not (Has-Property -Object $Workflow -Name $property)) {
            throw "WF-07 is missing top-level '$property'."
        }
    }
    if ($Workflow.name -ne $workflowName) {
        throw "Unexpected WF-07 workflow name '$($Workflow.name)'."
    }
    if ($RepositorySource -and (Has-Property -Object $Workflow -Name 'active')) {
        throw 'Repository WF-07 definition must not contain active.'
    }

    $expectedNodes = [ordered]@{
        'Evaluation Form'                       = 'n8n-nodes-base.formTrigger'
        'When Executed by Another Workflow'     = 'n8n-nodes-base.executeWorkflowTrigger'
        'Normalize Evaluation Request'          = 'n8n-nodes-base.code'
        'Load Paired Evaluation Dataset'        = 'n8n-nodes-base.postgres'
        'Compute Paired Evaluation'             = 'n8n-nodes-base.code'
        'Ready for Final Evaluation?'            = 'n8n-nodes-base.if'
        'Persist Immutable Evaluation Snapshot' = 'n8n-nodes-base.postgres'
        'Build Persisted Evaluation Result'      = 'n8n-nodes-base.code'
        'Build Evaluation Readiness Report'      = 'n8n-nodes-base.code'
    }

    if (@($Workflow.nodes).Count -ne $expectedNodes.Count) {
        throw "WF-07 must contain exactly $($expectedNodes.Count) nodes; found $(@($Workflow.nodes).Count)."
    }
    foreach ($entry in $expectedNodes.GetEnumerator()) {
        $node = Get-OneNode -Workflow $Workflow -Name $entry.Key
        if ($node.type -ne $entry.Value) {
            throw "WF-07 node '$($entry.Key)' has unexpected type '$($node.type)'."
        }
    }

    $form = Get-OneNode -Workflow $Workflow -Name 'Evaluation Form'
    if ($form.parameters.options.path -ne 'waf-triage-paired-evaluation') {
        throw 'WF-07 form path is not the expected stable path.'
    }

    $trigger = Get-OneNode -Workflow $Workflow -Name 'When Executed by Another Workflow'
    $inputNames = @($trigger.parameters.workflowInputs.values | ForEach-Object { $_.name })
    foreach ($requiredInput in @(
        'baselineExperimentRunId',
        'treatmentExperimentRunId',
        'protocol',
        'minimumGroundTruthVotes',
        'bootstrapIterations',
        'bootstrapSeed',
        'minimumGroupSize'
    )) {
        if ($inputNames -notcontains $requiredInput) {
            throw "WF-07 subworkflow trigger is missing '$requiredInput'."
        }
    }

    $normalizeCode = [string](Get-OneNode -Workflow $Workflow -Name 'Normalize Evaluation Request').parameters.jsCode
    foreach ($required in @(
        'TEMPORAL_HOLDOUT_FROZEN_MEMORY',
        'baseline and treatment run IDs must differ',
        'provide both token prices or neither'
    )) {
        if ($normalizeCode -notmatch [regex]::Escape($required)) {
            throw "WF-07 input contract is missing '$required'."
        }
    }

    $postgresNodes = @($Workflow.nodes | Where-Object { $_.type -eq 'n8n-nodes-base.postgres' })
    if ($postgresNodes.Count -ne 2) {
        throw "WF-07 must contain exactly two PostgreSQL nodes; found $($postgresNodes.Count)."
    }
    foreach ($node in $postgresNodes) {
        if ($node.parameters.operation -ne 'executeQuery') {
            throw "WF-07 PostgreSQL node '$($node.name)' must use executeQuery."
        }
        if ($RepositorySource -and $node.credentials.postgres.id -ne '__POSTGRES_CREDENTIAL_ID__') {
            throw "WF-07 source PostgreSQL node '$($node.name)' must use the credential placeholder."
        }
    }

    $loadNode = Get-OneNode -Workflow $Workflow -Name 'Load Paired Evaluation Dataset'
    $persistNode = Get-OneNode -Workflow $Workflow -Name 'Persist Immutable Evaluation Snapshot'
    $loadSql = Get-Content -LiteralPath $loadSqlPath -Raw
    $persistSql = Get-Content -LiteralPath $persistSqlPath -Raw
    if ((Normalize-Text ([string]$loadNode.parameters.query)) -ne (Normalize-Text $loadSql)) {
        throw 'WF-07 load-dataset query differs from its standalone SQL source.'
    }
    if ((Normalize-Text ([string]$persistNode.parameters.query)) -ne (Normalize-Text $persistSql)) {
        throw 'WF-07 persistence query differs from its standalone SQL source.'
    }
    if ([string]$loadNode.parameters.options.queryReplacement -notmatch 'minimumGroundTruthVotes') {
        throw 'WF-07 dataset loader must pass minimumGroundTruthVotes.'
    }
    if ([string]$loadNode.parameters.options.queryReplacement -notmatch '\$json\.protocol') {
        throw 'WF-07 dataset loader must pass the selected evaluation protocol.'
    }
    if ([string]$loadNode.parameters.query -notmatch 'build_paired_evaluation_dataset_v3') {
        throw 'WF-07 must use the protocol-aware V3 dataset builder.'
    }
    foreach ($required in @('payloadJson', 'eventRowsJson')) {
        if ([string]$persistNode.parameters.options.queryReplacement -notmatch [regex]::Escape($required)) {
            throw "WF-07 persistence node is missing '$required'."
        }
    }

    $computeCode = [string](Get-OneNode -Workflow $Workflow -Name 'Compute Paired Evaluation').parameters.jsCode
    foreach ($required in @(
        'WF07_PAIRED_STRICT_ABSTENTION_V2',
        'mcnemarExactTwoSidedPValue',
        'PAIRED_NONPARAMETRIC_CLUSTER_BOOTSTRAP_PERCENTILE_V1',
        'treatmentMemorySourceNotBeforeTestCount',
        'treatmentMemorySourceTimeMissingEventCount',
        'treatmentMemorySourceFromEvaluatedRunEventCount',
        'treatmentMemoryGeneralization',
        'pairwiseCohenKappa',
        'strictMacroF1',
        'maliciousUnsafeFalseNegativeRate',
        'benignFalsePositiveRate',
        'exactDuplicateSensitivity'
        'WF07_PROTOCOL_PROVENANCE_V2'
        'outsideSnapshotCount'
        'sameOrFutureSourceCount'
        'protocolEvidence'
    )) {
        if ($computeCode -notmatch [regex]::Escape($required)) {
            throw "WF-07 metric contract is missing '$required'."
        }
    }

    $exportCode = [string](Get-OneNode -Workflow $Workflow -Name 'Build Persisted Evaluation Result').parameters.jsCode
    foreach ($required in @('prepareBinaryData', 'WF07_EXPORT_V1', 'formulaProtectedCellCount', 'persisted.snapshot')) {
        if (-not $exportCode.Contains($required)) { throw "WF-07 export contract is missing '$required'." }
    }
    if (-not ([string]$persistNode.parameters.query).Contains('persist_paired_evaluation_v2')) {
        throw 'WF-07 must use migration-010 checked persistence.'
    }
    $edges = @{
        'Evaluation Form' = @('Normalize Evaluation Request')
        'When Executed by Another Workflow' = @('Normalize Evaluation Request')
        'Normalize Evaluation Request' = @('Load Paired Evaluation Dataset')
        'Load Paired Evaluation Dataset' = @('Compute Paired Evaluation')
        'Compute Paired Evaluation' = @('Ready for Final Evaluation?')
        'Ready for Final Evaluation?' = @('Persist Immutable Evaluation Snapshot', 'Build Evaluation Readiness Report')
        'Persist Immutable Evaluation Snapshot' = @('Build Persisted Evaluation Result')
    }
    if (@($Workflow.connections.PSObject.Properties).Count -ne $edges.Count) {
        throw 'Unexpected WF-07 connection source count.'
    }
    foreach ($source in $edges.Keys) {
        if (-not (Has-Property $Workflow.connections $source)) { throw "Missing WF-07 edge source '$source'." }
        $outputs = $Workflow.connections.$source.main
        if (@($outputs).Count -ne $edges[$source].Count) { throw "Invalid WF-07 output count on '$source'." }
        for ($index = 0; $index -lt $edges[$source].Count; $index++) {
            $targets = @($outputs[$index])
            if ($targets.Count -ne 1 -or $targets[0].node -ne $edges[$source][$index] -or
                $targets[0].type -ne 'main' -or $targets[0].index -ne 0) {
                throw "Invalid WF-07 edge from '$source' output $index."
            }
        }
    }
    foreach ($node in $Workflow.nodes) {
        foreach ($flag in @('disabled', 'continueOnFail', 'alwaysOutputData')) {
            if ((Has-Property $node $flag) -and $node.$flag -eq $true) {
                throw "WF-07 node '$($node.name)' must not enable '$flag'."
            }
        }
        if ((Has-Property $node 'onError') -and $node.onError -notin @('stopWorkflow', $null, '')) {
            throw "WF-07 node '$($node.name)' must stop on failure."
        }
    }

    $modelNodes = @($Workflow.nodes | Where-Object {
        [string]$_.type -match '(?i)openai|anthropic|langchain'
    })
    if ($modelNodes.Count -ne 0) {
        throw 'WF-07 must remain deterministic and LLM-free.'
    }

    return [pscustomobject]@{
        PostgresNodes = $postgresNodes
        LoadNode = $loadNode
        PersistNode = $persistNode
    }
}

foreach ($path in @($workflowPath, $loadSqlPath, $persistSqlPath, $migrationPath, $protocolMigrationPath, $releaseMigrationPath, $postHocMigrationPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required WF-07 source file was not found: '$path'."
    }
}

$workflow = Get-Content -LiteralPath $workflowPath -Raw | ConvertFrom-Json -Depth 100
$contract = Test-Wf07Contract -Workflow $workflow -RepositorySource $true

$hashInput = [System.Text.StringBuilder]::new()
$hashPaths = @($workflowPath, $loadSqlPath, $persistSqlPath) + @(
    Get-ChildItem (Join-Path $PSScriptRoot '../infra/database/migrations') -Filter '*.sql' -File |
        Where-Object { [int]$_.Name.Substring(0, 3) -le 14 } | Sort-Object Name | ForEach-Object FullName
)
foreach ($path in $hashPaths) {
    $null = $hashInput.Append((Split-Path $path -Leaf)).Append("`n").Append((Normalize-Text (Get-Content $path -Raw))).Append("`n")
}
$sha = [System.Security.Cryptography.SHA256]::Create()
try {
    $artifactHash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($hashInput.ToString()))).Replace('-', '').ToLowerInvariant()
} finally { $sha.Dispose() }

if ($validateOnly) {
    [pscustomobject]@{
        Validated = $true
        Name = $workflow.name
        WorkflowPath = $workflowPath
        NodeCount = @($workflow.nodes).Count
        EvaluationUnit = 'One WAF event, paired across identical WF-06 cohorts'
        GroundTruth = 'Adjudication, otherwise unanimous latest independent expert votes; reliability reported'
        PrimaryMetrics = 'Strict macro-F1, malicious precision/recall/FNR, benign FPR, confusion matrices'
        PairedInference = 'Exact McNemar plus deterministic paired cluster bootstrap'
        Abstention = 'NEEDS_MANUAL_REVIEW reported separately and penalized in strict metrics'
        Persistence = 'Immutable summary and event-level evaluation snapshots'
        ProtocolEvidence = 'Independent WF-06 memory-definition, snapshot-membership, and causal retrieval provenance'
        Inference = 'None - deterministic WF-07 metric V2'
        ValidationScope = 'Local source only - no live database or n8n check'
        RequiredSchemaVersion = 14
        ArtifactSha256 = $artifactHash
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
        throw 'Azure CLI command failed. Verify the selected tenant/subscription and required read permissions.'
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
        throw "Could not resolve n8n FQDN from '$ContainerAppName'."
    }
    return "https://$fqdn"
}

function Resolve-N8nApiKey {
    if (-not [string]::IsNullOrWhiteSpace($ApiKey)) { return $ApiKey }
    $vault = $KeyVaultName
    if ([string]::IsNullOrWhiteSpace($vault)) {
        $vault = Invoke-AzText -Arguments @(
            'keyvault', 'list',
            '--resource-group', $ResourceGroupName,
            '--query', '[].name',
            '--output', 'tsv',
            '--only-show-errors'
        )
    }
    if ([string]::IsNullOrWhiteSpace($vault) -or $vault -match '[\r\n]') {
        throw "Expected exactly one Key Vault in '$ResourceGroupName'; supply -KeyVaultName explicitly when ambiguous."
    }
    $secret = Invoke-AzText -Arguments @(
        'keyvault', 'secret', 'show',
        '--vault-name', $vault,
        '--name', $ApiKeySecretName,
        '--query', 'value',
        '--output', 'tsv',
        '--only-show-errors'
    )
    if ([string]::IsNullOrWhiteSpace($secret)) {
        throw "n8n API key secret '$ApiKeySecretName' is empty."
    }
    return $secret
}

function ConvertTo-CanonicalJson {
    param([AllowNull()][object]$Value)
    function Order-Value([AllowNull()][object]$Item) {
        if ($null -eq $Item) { return $null }
        if ($Item -is [System.Collections.IDictionary]) {
            $sorted = [ordered]@{}
            foreach ($key in @($Item.Keys | Sort-Object -CaseSensitive)) { $sorted[$key] = Order-Value $Item[$key] }
            return $sorted
        }
        if ($Item -is [pscustomobject]) {
            $sorted = [ordered]@{}
            foreach ($property in @($Item.PSObject.Properties | Sort-Object Name -CaseSensitive)) {
                $sorted[$property.Name] = Order-Value $property.Value
            }
            return $sorted
        }
        if ($Item -is [System.Collections.IEnumerable] -and $Item -isnot [string]) {
            $list = [System.Collections.Generic.List[object]]::new()
            foreach ($entry in $Item) { $list.Add((Order-Value $entry)) }
            return ,($list.ToArray())
        }
        return $Item
    }
    $orderedValue = Order-Value $Value
    return ConvertTo-Json -InputObject $orderedValue -Depth 100 -Compress
}

function Test-ExactDeployment {
    param([object]$Actual, [object]$Expected)
    if ($Actual.name -cne $Expected.name -or @($Actual.nodes).Count -ne @($Expected.nodes).Count) { return $false }
    foreach ($wanted in $Expected.nodes) {
        $matches = @($Actual.nodes | Where-Object { $_.id -ceq $wanted.id })
        if ($matches.Count -ne 1) { return $false }
        $got = $matches[0]
        foreach ($property in @('id', 'name', 'type', 'typeVersion', 'parameters', 'position', 'credentials')) {
            $left = if (Has-Property $got $property) { $got.$property } else { $null }
            $right = if (Has-Property $wanted $property) { $wanted.$property } else { $null }
            if ((ConvertTo-CanonicalJson $left) -cne (ConvertTo-CanonicalJson $right)) { return $false }
        }
        foreach ($flag in @('disabled', 'continueOnFail', 'alwaysOutputData')) {
            if ((Has-Property $got $flag) -and $got.$flag -eq $true) { return $false }
        }
        if ((Has-Property $got 'onError') -and $got.onError -notin @('stopWorkflow', $null, '')) { return $false }
    }
    if ((ConvertTo-CanonicalJson $Actual.connections) -cne (ConvertTo-CanonicalJson $Expected.connections)) { return $false }
    # The server may add default settings. Every setting explicitly requested by
    # this artifact must round-trip; arbitrary code/edges are never ignored.
    foreach ($property in $Expected.settings.PSObject.Properties) {
        if (-not (Has-Property $Actual.settings $property.Name) -or
            (ConvertTo-CanonicalJson $Actual.settings.($property.Name)) -cne (ConvertTo-CanonicalJson $property.Value)) { return $false }
    }
    return $true
}

function Invoke-N8nRequest {
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'POST', 'PUT')][string]$Method,
        [Parameter(Mandatory)][string]$Path,
        [AllowNull()][object]$Body = $null
    )
    $arguments = @{
        Uri = '{0}/api/v1/{1}' -f $script:N8nBaseUrl, $Path.TrimStart('/')
        Method = $Method
        Headers = @{ 'X-N8N-API-KEY' = $script:N8nApiKey; Accept = 'application/json' }
        TimeoutSec = 180
        MaximumRedirection = 0
        ErrorAction = 'Stop'
    }
    if ($null -ne $Body) {
        $arguments.ContentType = 'application/json; charset=utf-8'
        $arguments.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 100 -Compress))
    }
    try { return Invoke-RestMethod @arguments }
    catch {
        $status = 'network/timeout'
        $response = if ($_.Exception.PSObject.Properties['Response']) { $_.Exception.Response } else { $null }
        try {
            if ($null -ne $response -and $response.PSObject.Properties['StatusCode']) {
                $status = [string][int]$response.StatusCode
            }
        }
        catch { }

        $detail = $null
        if ($_.ErrorDetails -and -not [string]::IsNullOrWhiteSpace([string]$_.ErrorDetails.Message)) {
            $detail = [string]$_.ErrorDetails.Message
        }
        elseif ($null -ne $response -and $response.PSObject.Properties['Content'] -and $null -ne $response.Content) {
            try {
                $detail = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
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

        # POST/PUT are deliberately NOT retried after an ambiguous network error.
        throw "n8n $Method failed (HTTP $status). InspectEvaluation before retrying a write; verify URL, connectivity and API permissions."
    }
}

function Get-AllN8nItems {
    param([Parameter(Mandatory)][ValidateSet('workflows', 'credentials')][string]$Resource)
    $items = [System.Collections.Generic.List[object]]::new()
    $seenCursors = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $cursor = $null
    for ($page = 0; $page -lt 100; $page++) {
        $path = "${Resource}?limit=$Limit"
        if ($cursor) { $path += '&cursor=' + [uri]::EscapeDataString($cursor) }
        $response = Invoke-N8nRequest -Method GET -Path $path
        if (-not (Has-Property $response 'data') -or $response.data -isnot [array]) {
            throw "Unexpected n8n $Resource collection response."
        }
        foreach ($item in $response.data) { $items.Add($item) }
        $cursor = if (Has-Property $response 'nextCursor') { $response.nextCursor } else { $null }
        if ($null -eq $cursor -or $cursor -ceq '') { return ,($items.ToArray()) }
        if ($cursor -isnot [string] -or -not $seenCursors.Add($cursor)) {
            throw "Invalid or repeated cursor while listing n8n $Resource."
        }
    }
    throw "n8n $Resource pagination exceeded 100 pages; refusing an incomplete match."
}

$script:N8nBaseUrl = Resolve-N8nBaseUrl
$parsedUrl = $null
if (-not [uri]::TryCreate($script:N8nBaseUrl, [UriKind]::Absolute, [ref]$parsedUrl) -or
    $parsedUrl.Scheme -ne 'https' -or $parsedUrl.UserInfo -or $parsedUrl.Query -or $parsedUrl.Fragment) {
    throw 'n8n BaseUrl must be HTTPS without embedded credentials, query or fragment.'
}
$script:N8nApiKey = Resolve-N8nApiKey
$existing = @(Get-AllN8nItems -Resource workflows | ForEach-Object { $_ } | Where-Object { $_.name -ceq $workflowName })
if ($existing.Count -gt 1) { throw "Multiple workflows named '$workflowName'; refusing an ambiguous write." }

$credentials = Get-AllN8nItems -Resource credentials
$credentialMatches = @($credentials | Where-Object { $_.name -ceq $PostgresCredentialName -and $_.type -ceq 'postgres' })
if ($credentialMatches.Count -ne 1) { throw "Expected one PostgreSQL credential '$PostgresCredentialName'; found $($credentialMatches.Count)." }
$credential = $credentialMatches[0]
foreach ($node in $contract.PostgresNodes) {
    $node.credentials.postgres.id = $credential.id
    $node.credentials.postgres.name = $credential.name
}
$normalizeNode = Get-OneNode -Workflow $workflow -Name 'Normalize Evaluation Request'
if (-not ([string]$normalizeNode.parameters.jsCode).Contains('__WF07_ARTIFACT_REVISION__')) {
    throw 'Source workflow is missing its artifact-revision placeholder.'
}
$normalizeNode.parameters.jsCode = $normalizeNode.parameters.jsCode.Replace('__WF07_ARTIFACT_REVISION__', "sha256:$artifactHash")
$body = [pscustomobject]@{ name = $workflow.name; nodes = $workflow.nodes; connections = $workflow.connections; settings = $workflow.settings }
$live = $null
if ($existing.Count -eq 1) {
    $live = Invoke-N8nRequest -Method GET -Path ('workflows/' + [uri]::EscapeDataString([string]$existing[0].id))
    if ($live.name -cne $workflowName -or -not (Has-Property $live 'active') -or $live.active -isnot [bool]) {
        throw 'Live workflow identity/activation state is not trustworthy; refusing write.'
    }
}
if ($Action -eq 'InspectEvaluation') {
    [pscustomobject]@{
        Exists = $null -ne $live
        Name = $workflowName
        WorkflowId = if ($live) { $live.id } else { $null }
        Active = if ($live) { $live.active } else { $null }
        MatchesRepository = if ($live) { Test-ExactDeployment $live $body } else { $false }
        ArtifactSha256 = $artifactHash
        RequiredSchemaVersion = 14
        DatabaseChecked = $false
        WritePerformed = $false
    }
    return
}
if ($live -and $live.active) { throw 'WF-07 is active. Explicitly unpublish it in n8n before synchronization.' }
# n8n 2.18.5 (the IaC-pinned runtime) does not declare publishIfActive on the
# public PUT endpoint. Safety is provided by the explicit inactive-workflow
# guard above; do not append unsupported query parameters to this request.
if ($live -and (Test-ExactDeployment $live $body)) {
    $operation = 'Unchanged'
    $readBack = $live
} else {
    if (-not $PSCmdlet.ShouldProcess($script:N8nBaseUrl, "Create/update only '$workflowName' without activation")) { return }
    if ($null -eq $live) {
        $written = Invoke-N8nRequest -Method POST -Path 'workflows' -Body $body
        $operation = 'Created'
    } else {
        # A concurrent publish must never be republished by this PUT.
        $written = Invoke-N8nRequest -Method PUT -Path ('workflows/' + [uri]::EscapeDataString([string]$live.id)) -Body $body
        $operation = 'Updated'
    }
    if (-not (Has-Property $written 'id') -or [string]::IsNullOrWhiteSpace([string]$written.id)) { throw 'n8n write response has no workflow ID.' }
    if ($live -and $written.id -cne $live.id) { throw 'n8n returned an unexpected workflow ID.' }
    $readBack = Invoke-N8nRequest -Method GET -Path ('workflows/' + [uri]::EscapeDataString([string]$written.id))
}
if (-not (Has-Property $readBack 'active') -or $readBack.active -isnot [bool] -or $readBack.active) { throw 'WF-07 is not confirmed inactive after synchronization.' }
$null = Test-Wf07Contract -Workflow $readBack -RepositorySource $false
if (-not (Test-ExactDeployment $readBack $body)) { throw 'WF-07 read-back differs from the requested code, graph, credentials or settings.' }
[pscustomobject]@{
    Operation = $operation
    WorkflowId = $readBack.id
    Name = $readBack.name
    Active = $readBack.active
    MatchesRepository = $true
    PostgresCredentialName = $credential.name
    NodeCount = @($readBack.nodes).Count
    ArtifactSha256 = $artifactHash
    RequiredSchemaVersion = 14
    DatabaseChecked = $false
    Inference = 'None - deterministic WF-07 metric V2'
}

