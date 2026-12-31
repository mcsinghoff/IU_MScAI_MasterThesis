#Requires -Version 7.0
<#
.SYNOPSIS
Validates, inspects, or synchronizes WF-09 through the n8n public API.

.DESCRIPTION
This constrained helper may create or update only
`09 - WAF Triage - RQ2 Exclusion Evaluation Batch`. It resolves the existing
PostgreSQL credential and the deployed WF-08 workflow by exact metadata, stamps
repository provenance into the API payload, verifies the read-back graph, and
never activates or publishes the workflow.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [ValidateSet('ValidateRq2Batch', 'InspectRq2Batch', 'SyncRq2Batch')]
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
    [ValidateRange(1, 250)]
    [int]$Limit = 100
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$workflowName = '09 - WAF Triage - RQ2 Exclusion Evaluation Batch'
$wf08Name = '08 - WAF Triage - Exclusion Recommendation and Review'
$workflowPath = Join-Path $PSScriptRoot '../n8n/workflows/09-rq2-exclusion-evaluation-batch.json.gz.b64'
$migrationPath = Join-Path $PSScriptRoot '../infra/database/migrations/017_wf09_rq2_exclusion_batch.sql'
$queryMap = [ordered]@{
    'Prepare Frozen RQ2 Batch' = Join-Path $PSScriptRoot '../infra/database/queries/wf09/prepare-batch.sql'
    'Claim Frozen RQ2 Items' = Join-Path $PSScriptRoot '../infra/database/queries/wf09/claim-items.sql'
    'Complete Frozen RQ2 Item' = Join-Path $PSScriptRoot '../infra/database/queries/wf09/complete-item.sql'
    'Finalize Frozen RQ2 Batch' = Join-Path $PSScriptRoot '../infra/database/queries/wf09/finalize-batch.sql'
}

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
    $matches = @($Workflow.nodes | Where-Object { $_.name -ceq $Name })
    if ($matches.Count -ne 1) {
        throw "Expected exactly one WF-09 node '$Name'; found $($matches.Count)."
    }
    return $matches[0]
}

function ConvertTo-CanonicalJson {
    param([AllowNull()][object]$Value)

    function Order-Value([AllowNull()][object]$Item) {
        if ($null -eq $Item) { return $null }
        if ($Item -is [System.Collections.IDictionary]) {
            $ordered = [ordered]@{}
            foreach ($key in @($Item.Keys | Sort-Object -CaseSensitive)) {
                $ordered[$key] = Order-Value $Item[$key]
            }
            return $ordered
        }
        if ($Item -is [pscustomobject]) {
            $ordered = [ordered]@{}
            foreach ($property in @($Item.PSObject.Properties | Sort-Object Name -CaseSensitive)) {
                $ordered[$property.Name] = Order-Value $property.Value
            }
            return $ordered
        }
        if ($Item -is [System.Collections.IEnumerable] -and $Item -isnot [string]) {
            $values = [System.Collections.Generic.List[object]]::new()
            foreach ($entry in $Item) { $values.Add((Order-Value $entry)) }
            return ,($values.ToArray())
        }
        return $Item
    }

    return ConvertTo-Json -InputObject (Order-Value $Value) -Depth 100 -Compress
}

function Test-Wf09Contract {
    param([Parameter(Mandatory)][object]$Workflow, [Parameter(Mandatory)][bool]$RepositorySource)

    foreach ($property in @('name', 'nodes', 'connections', 'settings')) {
        if (-not (Has-Property $Workflow $property)) { throw "WF-09 is missing '$property'." }
    }
    if ($Workflow.name -cne $workflowName) { throw "Unexpected WF-09 name '$($Workflow.name)'." }
    if ($RepositorySource -and (Has-Property $Workflow 'active')) {
        throw 'Repository WF-09 must not contain active.'
    }
    if (@($Workflow.nodes).Count -ne 17) {
        throw "WF-09 must contain exactly 17 nodes; found $(@($Workflow.nodes).Count)."
    }

    $names = @($Workflow.nodes | ForEach-Object { [string]$_.name })
    $ids = @($Workflow.nodes | ForEach-Object { [string]$_.id })
    if (@($names | Sort-Object -Unique).Count -ne $names.Count) { throw 'WF-09 contains duplicate node names.' }
    if (@($ids | Sort-Object -Unique).Count -ne $ids.Count) { throw 'WF-09 contains duplicate node IDs.' }

    foreach ($source in $Workflow.connections.PSObject.Properties) {
        if ($names -cnotcontains $source.Name) { throw "WF-09 connection source '$($source.Name)' is missing." }
        foreach ($output in $source.Value.PSObject.Properties) {
            if ($output.Value -isnot [array]) { throw "WF-09 connection '$($source.Name).$($output.Name)' must be an array." }
            foreach ($branch in $output.Value) {
                if ($branch -isnot [array]) { throw "WF-09 connection branch '$($source.Name).$($output.Name)' must be an array." }
                foreach ($edge in $branch) {
                    if ($names -cnotcontains [string]$edge.node) { throw "WF-09 connection target '$($edge.node)' is missing." }
                }
            }
        }
    }

    $postgresNodes = @($Workflow.nodes | Where-Object {
        (Has-Property $_ 'credentials') -and (Has-Property $_.credentials 'postgres')
    })
    if ($postgresNodes.Count -ne 4) { throw "WF-09 must contain exactly four PostgreSQL nodes; found $($postgresNodes.Count)." }
    foreach ($node in $postgresNodes) {
        if ($node.type -cne 'n8n-nodes-base.postgres' -or $node.parameters.operation -cne 'executeQuery') {
            throw "WF-09 PostgreSQL node '$($node.name)' has an unexpected type or operation."
        }
        if ($RepositorySource -and $node.credentials.postgres.id -cne '__POSTGRES_CREDENTIAL_ID__') {
            throw "WF-09 PostgreSQL node '$($node.name)' must retain its credential placeholder."
        }
    }

    foreach ($entry in $queryMap.GetEnumerator()) {
        $node = Get-OneNode $Workflow $entry.Key
        $sql = Get-Content -LiteralPath $entry.Value -Raw
        if ((Normalize-Text ([string]$node.parameters.query)) -cne (Normalize-Text $sql)) {
            throw "WF-09 node '$($entry.Key)' differs from its standalone SQL source."
        }
    }

    $executeNodes = @($Workflow.nodes | Where-Object { $_.type -ceq 'n8n-nodes-base.executeWorkflow' })
    if ($executeNodes.Count -ne 1) { throw "WF-09 must contain exactly one Execute Workflow node; found $($executeNodes.Count)." }
    $executeNode = $executeNodes[0]
    if ($RepositorySource -and $executeNode.parameters.workflowId.value -cne '__WF08_WORKFLOW_ID__') {
        throw 'WF-09 source must retain the WF-08 workflow ID placeholder.'
    }
    if ($executeNode.parameters.workflowId.cachedResultName -cne $wf08Name -or
        $executeNode.parameters.options.waitForSubWorkflow -ne $true) {
        throw 'WF-09 must call the exact WF-08 workflow and wait for completion.'
    }

    $forbiddenNodes = @($Workflow.nodes | Where-Object {
        [string]$_.type -match '(?i)openAi|httpRequest|azure|microsoft'
    })
    if ($forbiddenNodes.Count -ne 0) {
        throw 'WF-09 must not contain OpenAI, HTTP, or Azure deployment-capable nodes.'
    }

    $serialized = $Workflow | ConvertTo-Json -Depth 100 -Compress
    foreach ($required in @('RQ2-FINAL-JULY-AUGUST-2026', '210,265,298,316,343,357')) {
        if (-not $serialized.Contains($required)) { throw "WF-09 is missing required frozen-cohort marker '$required'." }
    }
    if ($RepositorySource -and -not $serialized.Contains('__WF09_ARTIFACT_REVISION__')) {
        throw 'WF-09 source is missing the artifact revision placeholder.'
    }
    if ($serialized -notmatch 'expectedItemCount.{0,200}486') {
        throw 'WF-09 must retain the verified 486-event expected cohort size.'
    }

    return [pscustomobject]@{ PostgresNodes = $postgresNodes; ExecuteNode = $executeNode }
}

foreach ($path in @($workflowPath, $migrationPath) + @($queryMap.Values)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required WF-09 file not found: '$path'." }
}

$encoded = (Get-Content -LiteralPath $workflowPath -Raw) -replace '\s', ''
try { $compressed = [Convert]::FromBase64String($encoded) }
catch { throw "WF-09 workflow source is not valid base64: $($_.Exception.Message)" }
$inputStream = [IO.MemoryStream]::new($compressed, $false)
try {
    $gzip = [IO.Compression.GzipStream]::new($inputStream, [IO.Compression.CompressionMode]::Decompress)
    try {
        $reader = [IO.StreamReader]::new($gzip, [Text.UTF8Encoding]::new($false))
        try { $workflowJsonSource = $reader.ReadToEnd() }
        finally { $reader.Dispose() }
    }
    finally { $gzip.Dispose() }
}
finally { $inputStream.Dispose() }
try { $workflow = $workflowJsonSource | ConvertFrom-Json -Depth 100 }
catch { throw "WF-09 materialized workflow is not valid JSON: $($_.Exception.Message)" }
$contract = Test-Wf09Contract $workflow $true

$hashInput = [Text.StringBuilder]::new()
foreach ($path in @($workflowPath, $migrationPath) + @($queryMap.Values)) {
    $relative = [IO.Path]::GetRelativePath($PSScriptRoot, $path).Replace('\', '/')
    $null = $hashInput.Append($relative).Append("`n")
    $null = $hashInput.Append((Normalize-Text (Get-Content -LiteralPath $path -Raw))).Append("`n")
}
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $artifactHash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($hashInput.ToString()))).Replace('-', '').ToLowerInvariant()
}
finally { $sha.Dispose() }

if ($Action -eq 'ValidateRq2Batch') {
    [pscustomobject]@{
        Validated = $true
        Name = $workflow.name
        NodeCount = @($workflow.nodes).Count
        PostgresNodeCount = @($contract.PostgresNodes).Count
        ExecuteWorkflowNodeCount = 1
        ExpectedCohortSize = 486
        RequiredSchemaVersion = 17
        ArtifactSha256 = $artifactHash
        SemanticDeduplication = 'Disabled - every eligible event remains an independent RQ2 observation'
        ExactRetryProtection = 'WF-09 item state plus immutable WF-08 attempt 1'
    }
    return
}

function Invoke-AzText {
    param([Parameter(Mandatory)][string[]]$Arguments)
    if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI (az) was not found.' }
    $result = & az @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'Azure CLI command failed. Verify tenant/subscription selection and read permissions.' }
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
        $vault = Invoke-AzText -Arguments @('keyvault','list','--resource-group',$ResourceGroupName,'--query','[].name','--output','tsv','--only-show-errors')
    }
    if ([string]::IsNullOrWhiteSpace($vault) -or $vault -match '[\r\n]') {
        throw "Expected exactly one Key Vault in '$ResourceGroupName'; supply -KeyVaultName explicitly when ambiguous."
    }
    $secret = Invoke-AzText -Arguments @('keyvault','secret','show','--vault-name',$vault,'--name',$ApiKeySecretName,'--query','value','--output','tsv','--only-show-errors')
    if ([string]::IsNullOrWhiteSpace($secret)) { throw "n8n API key secret '$ApiKeySecretName' is empty." }
    return $secret
}

function Invoke-N8nRequest {
    param([Parameter(Mandatory)][ValidateSet('GET','POST','PUT')][string]$Method, [Parameter(Mandatory)][string]$Path, [AllowNull()][object]$Body = $null)
    $request = @{
        Uri = '{0}/api/v1/{1}' -f $script:N8nBaseUrl, $Path.TrimStart('/')
        Method = $Method
        Headers = @{ 'X-N8N-API-KEY' = $script:N8nApiKey; Accept = 'application/json' }
        TimeoutSec = 180
        MaximumRedirection = 0
        ErrorAction = 'Stop'
    }
    if ($null -ne $Body) {
        $request.ContentType = 'application/json; charset=utf-8'
        $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 100 -Compress))
    }
    try { return Invoke-RestMethod @request }
    catch {
        $status = 'network/timeout'
        try { $status = [string][int]$_.Exception.Response.StatusCode } catch { }
        $detail = $null
        if ($_.ErrorDetails -and -not [string]::IsNullOrWhiteSpace([string]$_.ErrorDetails.Message)) { $detail = [string]$_.ErrorDetails.Message }
        elseif ($_.Exception.Response -and $_.Exception.Response.Content) {
            try { $detail = $_.Exception.Response.Content.ReadAsStringAsync().GetAwaiter().GetResult() } catch { }
        }
        if (-not [string]::IsNullOrWhiteSpace($detail)) {
            $detail = $detail.Replace($script:N8nApiKey, '[REDACTED_API_KEY]')
            if ($detail.Length -gt 2000) { $detail = $detail.Substring(0,2000) + '...[truncated]' }
            throw "n8n $Method failed (HTTP $status). Response: $detail"
        }
        throw "n8n $Method failed (HTTP $status)."
    }
}

function Get-AllN8nItems {
    param([Parameter(Mandatory)][ValidateSet('workflows','credentials')][string]$Resource)
    $items = [Collections.Generic.List[object]]::new()
    $cursor = $null
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for ($page = 0; $page -lt 100; $page++) {
        $path = "${Resource}?limit=$Limit"
        if ($cursor) { $path += '&cursor=' + [uri]::EscapeDataString($cursor) }
        $response = Invoke-N8nRequest GET $path
        foreach ($item in @($response.data)) { $items.Add($item) }
        $cursor = if (Has-Property $response 'nextCursor') { $response.nextCursor } else { $null }
        if ($null -eq $cursor -or $cursor -ceq '') { return $items.ToArray() }
        if ($cursor -isnot [string] -or -not $seen.Add($cursor)) { throw "Invalid cursor while listing n8n $Resource." }
    }
    throw "n8n $Resource pagination exceeded 100 pages."
}

function Resolve-OneCredential {
    param([object[]]$Credentials, [string]$Name, [string]$Type)
    $matches = @($Credentials | Where-Object { $_.name -ceq $Name -and $_.type -ceq $Type })
    if ($matches.Count -ne 1) { throw "Expected one credential '$Name' of type '$Type'; found $($matches.Count)." }
    return $matches[0]
}

function Test-ExactDeployment {
    param(
        [Parameter(Mandatory)]
        [object]$Actual,

        [Parameter(Mandatory)]
        [object]$Expected
    )

    if (
        $Actual.name -cne $Expected.name -or
        @($Actual.nodes).Count -ne @($Expected.nodes).Count
    ) {
        return $false
    }

    # n8n may add server-managed properties to nodes. Match every expected
    # node by its immutable ID and compare only repository-controlled fields.
    foreach ($wanted in @($Expected.nodes)) {
        $matches = @(
            $Actual.nodes |
                Where-Object {
                    (Has-Property -Object $_ -Name 'id') -and
                    [string]$_.id -ceq [string]$wanted.id
                }
        )

        if ($matches.Count -ne 1) {
            return $false
        }

        $got = $matches[0]

        foreach ($property in @(
            'id'
            'name'
            'type'
            'typeVersion'
            'parameters'
            'position'
            'credentials'
        )) {
            $actualValue = if (
                Has-Property -Object $got -Name $property
            ) {
                $got.$property
            }
            else {
                $null
            }

            $expectedValue = if (
                Has-Property -Object $wanted -Name $property
            ) {
                $wanted.$property
            }
            else {
                $null
            }

            if (
                (ConvertTo-CanonicalJson $actualValue) -cne
                (ConvertTo-CanonicalJson $expectedValue)
            ) {
                return $false
            }
        }

        # Additional server-managed values are acceptable, but these flags
        # must never silently weaken the workflow's failure behaviour.
        foreach ($flag in @(
            'disabled'
            'continueOnFail'
            'alwaysOutputData'
        )) {
            if (
                (Has-Property -Object $got -Name $flag) -and
                $got.$flag -eq $true
            ) {
                return $false
            }
        }

        if (
            (Has-Property -Object $got -Name 'onError') -and
            $got.onError -notin @('stopWorkflow', $null, '')
        ) {
            return $false
        }
    }

    if (
        (ConvertTo-CanonicalJson $Actual.connections) -cne
        (ConvertTo-CanonicalJson $Expected.connections)
    ) {
        return $false
    }

    # All repository-defined settings must match. Additional settings that
    # n8n adds during persistence/read-back are allowed.
    foreach ($property in $Expected.settings.PSObject.Properties) {
        if (
            -not (
                Has-Property `
                    -Object $Actual.settings `
                    -Name $property.Name
            ) -or
            (
                ConvertTo-CanonicalJson `
                    $Actual.settings.($property.Name)
            ) -cne (
                ConvertTo-CanonicalJson `
                    $property.Value
            )
        ) {
            return $false
        }
    }

    return $true
}

$script:N8nBaseUrl = Resolve-N8nBaseUrl
$script:N8nApiKey = Resolve-N8nApiKey
$workflows = @(Get-AllN8nItems workflows)
$existing = @($workflows | Where-Object { $_.name -ceq $workflowName })
if ($existing.Count -gt 1) { throw "Multiple workflows named '$workflowName'; refusing an ambiguous write." }
$wf08Matches = @($workflows | Where-Object { $_.name -ceq $wf08Name })
if ($wf08Matches.Count -ne 1) { throw "Expected exactly one deployed WF-08 workflow; found $($wf08Matches.Count)." }

$credentials = @(Get-AllN8nItems credentials)
$postgresCredential = Resolve-OneCredential $credentials $PostgresCredentialName 'postgres'
foreach ($node in $contract.PostgresNodes) {
    $node.credentials.postgres.id = [string]$postgresCredential.id
    $node.credentials.postgres.name = [string]$postgresCredential.name
}
$contract.ExecuteNode.parameters.workflowId.value = [string]$wf08Matches[0].id
$contract.ExecuteNode.parameters.workflowId.cachedResultName = $wf08Name

$workflowJson = $workflow | ConvertTo-Json -Depth 100 -Compress
if (-not $workflowJson.Contains('__WF09_ARTIFACT_REVISION__')) { throw 'WF-09 artifact revision placeholder is missing.' }
$workflowJson = $workflowJson.Replace('__WF09_ARTIFACT_REVISION__', "sha256:$artifactHash")
$workflow = $workflowJson | ConvertFrom-Json -Depth 100
$null = Test-Wf09Contract $workflow $false

$body = [pscustomobject]@{ name=$workflow.name; nodes=$workflow.nodes; connections=$workflow.connections; settings=$workflow.settings }
$live = $null
if ($existing.Count -eq 1) {
    $live = Invoke-N8nRequest GET ('workflows/' + [uri]::EscapeDataString([string]$existing[0].id))
    if ($live.name -cne $workflowName -or $live.active -isnot [bool]) { throw 'Live WF-09 identity/state is not trustworthy.' }
}

if ($Action -eq 'InspectRq2Batch') {
    [pscustomobject]@{
        Exists = $null -ne $live
        WorkflowId = if ($live) { $live.id } else { $null }
        Name = $workflowName
        Active = if ($live) { $live.active } else { $null }
        MatchesRepository = if ($live) { Test-ExactDeployment $live $body } else { $false }
        ExpectedCohortSize = 486
        ArtifactSha256 = $artifactHash
        RequiredSchemaVersion = 17
        DatabaseChecked = $false
        WritePerformed = $false
    }
    return
}

if ($live -and $live.active) { throw 'WF-09 is active. Unpublish it before synchronization.' }
if ($live -and (Test-ExactDeployment $live $body)) {
    $operation = 'Unchanged'
    $readBack = $live
}
else {
    if (-not $PSCmdlet.ShouldProcess($script:N8nBaseUrl, "Create/update only '$workflowName' without activation")) { return }
    if ($live) {
        $written = Invoke-N8nRequest PUT ('workflows/' + [uri]::EscapeDataString([string]$live.id)) $body
        $operation = 'Updated'
    }
    else {
        $written = Invoke-N8nRequest POST 'workflows' $body
        $operation = 'Created'
    }
    $readBack = Invoke-N8nRequest GET ('workflows/' + [uri]::EscapeDataString([string]$written.id))
}

if ($readBack.active) { throw 'WF-09 is not confirmed inactive after synchronization.' }
$null = Test-Wf09Contract $readBack $false
if (-not (Test-ExactDeployment $readBack $body)) { throw 'WF-09 read-back differs from the requested deployment.' }

[pscustomobject]@{
    Operation = $operation
    WorkflowId = $readBack.id
    Name = $readBack.name
    Active = $readBack.active
    MatchesRepository = $true
    PostgresCredentialName = $postgresCredential.name
    ChildWorkflowName = $wf08Name
    ChildWorkflowId = $wf08Matches[0].id
    NodeCount = @($readBack.nodes).Count
    ExpectedCohortSize = 486
    ArtifactSha256 = $artifactHash
    RequiredSchemaVersion = 17
    DatabaseChecked = $false
    SemanticDeduplication = 'Disabled'
    ExactRetryProtection = 'Enabled'
}
