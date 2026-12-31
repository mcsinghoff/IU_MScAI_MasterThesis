#Requires -Version 7.0
<#
.SYNOPSIS
Validates, inspects, or synchronizes WF-08 through the n8n public API.

.DESCRIPTION
This constrained helper may create or update only
`08 - WAF Triage - Exclusion Recommendation and Review`. It materializes the
source-controlled compressed workflow, validates its graph and safety boundary,
resolves existing PostgreSQL, OpenAI, and HTTP Basic Auth credentials by metadata,
injects credential IDs only into the API payload, reads the workflow back after a
write, and never activates or publishes it.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [ValidateSet(
        'ValidateExclusionRecommendation',
        'InspectExclusionRecommendation',
        'SyncExclusionRecommendation',
        'RecreateExclusionRecommendation'
    )]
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
    [string]$OpenAICredentialName = 'OpenAI - Thesis Runtime',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$HttpBasicAuthCredentialName = 'HTTP Basic Auth - waf_triage_agent',

    [Parameter()]
    [ValidateRange(1, 250)]
    [int]$Limit = 100
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$validateOnly = $Action -eq 'ValidateExclusionRecommendation'
$workflowName = '08 - WAF Triage - Exclusion Recommendation and Review'
$workflowSourcePath = Join-Path $PSScriptRoot '../n8n/workflows/08-exclusion-recommendation-and-review.json.gz.b64'
$schemaPath = Join-Path $PSScriptRoot '../n8n/schemas/waf-exclusion-recommendation.schema.json'
$migrationPath = Join-Path $PSScriptRoot '../infra/database/migrations/015_wf08_exclusion_recommendation.sql'
$migrationUpgradePath = Join-Path $PSScriptRoot '../infra/database/migrations/016_wf08_evaluation_revision_cohort.sql'
$queryMap = [ordered]@{
    'Load Confirmed False Positive and Context' = Join-Path $PSScriptRoot '../infra/database/queries/wf08/load-generation-context.sql'
    'Persist Immutable Recommendation'          = Join-Path $PSScriptRoot '../infra/database/queries/wf08/persist-recommendation.sql'
    'Load Review Queue'                         = Join-Path $PSScriptRoot '../infra/database/queries/wf08/load-review-queue.sql'
    'Persist Immutable Review'                  = Join-Path $PSScriptRoot '../infra/database/queries/wf08/persist-review.sql'
    'Persist RQ2 Evaluation'                    = Join-Path $PSScriptRoot '../infra/database/queries/wf08/persist-evaluation.sql'
}

function Has-Property {
    param(
        [AllowNull()][object]$Object,
        [Parameter(Mandatory)][string]$Name
    )
    return $null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]
}

function Normalize-Text {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    return (($Text -replace "`r`n", "`n") -replace "`r", "`n").TrimEnd("`n")
}

function Get-OneNode {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][string]$Name
    )
    $matches = @($Workflow.nodes | Where-Object {
        (Has-Property -Object $_ -Name 'name') -and $_.name -ceq $Name
    })
    if ($matches.Count -ne 1) {
        throw "Expected exactly one WF-08 node '$Name'; found $($matches.Count)."
    }
    return $matches[0]
}

function Read-Wf08Workflow {
    if (-not (Test-Path -LiteralPath $workflowSourcePath -PathType Leaf)) {
        throw "WF-08 compressed workflow source was not found at '$workflowSourcePath'."
    }

    $encoded = (Get-Content -LiteralPath $workflowSourcePath -Raw) -replace '\s', ''
    try {
        $compressed = [Convert]::FromBase64String($encoded)
    }
    catch {
        throw "WF-08 workflow source is not valid base64: $($_.Exception.Message)"
    }

    $inputStream = [IO.MemoryStream]::new($compressed, $false)
    try {
        $gzip = [IO.Compression.GzipStream]::new(
            $inputStream,
            [IO.Compression.CompressionMode]::Decompress
        )
        try {
            $reader = [IO.StreamReader]::new($gzip, [Text.UTF8Encoding]::new($false))
            try {
                $json = $reader.ReadToEnd()
            }
            finally {
                $reader.Dispose()
            }
        }
        finally {
            $gzip.Dispose()
        }
    }
    finally {
        $inputStream.Dispose()
    }

    try {
        return $json | ConvertFrom-Json -Depth 100
    }
    catch {
        throw "WF-08 materialized workflow is not valid JSON: $($_.Exception.Message)"
    }
}

function ConvertTo-CanonicalJson {
    param([AllowNull()][object]$Value)

    function Order-Value([AllowNull()][object]$Item) {
        if ($null -eq $Item) { return $null }
        if ($Item -is [System.Collections.IDictionary]) {
            $sorted = [ordered]@{}
            foreach ($key in @($Item.Keys | Sort-Object -CaseSensitive)) {
                $sorted[$key] = Order-Value $Item[$key]
            }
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
            foreach ($entry in $Item) {
                $list.Add((Order-Value $entry))
            }
            return ,($list.ToArray())
        }
        return $Item
    }

    return ConvertTo-Json -InputObject (Order-Value $Value) -Depth 100 -Compress
}

function Test-Wf08Contract {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][bool]$RepositorySource
    )

    foreach ($property in @('name', 'nodes', 'connections', 'settings')) {
        if (-not (Has-Property -Object $Workflow -Name $property)) {
            throw "WF-08 is missing top-level '$property'."
        }
    }
    if ($Workflow.name -cne $workflowName) {
        throw "Unexpected WF-08 workflow name '$($Workflow.name)'."
    }
    if ($RepositorySource -and (Has-Property -Object $Workflow -Name 'active')) {
        throw 'Repository WF-08 definition must not contain active.'
    }
    if (@($Workflow.nodes).Count -ne 26) {
        throw "WF-08 must contain exactly 26 nodes; found $(@($Workflow.nodes).Count)."
    }

    $generationIf = Get-OneNode -Workflow $Workflow -Name 'Generation Needed?'
    $ifConditions = $generationIf.parameters.conditions
    if ($generationIf.type -cne 'n8n-nodes-base.if' -or
        [double]$generationIf.typeVersion -ne 2.3 -or
        $ifConditions.options.version -ne 3 -or
        $ifConditions.options.typeValidation -cne 'strict' -or
        $ifConditions.options.leftValue -cne '' -or
        $ifConditions.conditions -isnot [array] -or
        @($ifConditions.conditions).Count -ne 1 -or
        [string]::IsNullOrWhiteSpace([string]$ifConditions.conditions[0].id) -or
        $ifConditions.conditions[0].rightValue -cne '') {
        throw 'WF-08 Generation Needed? node does not use the editor-compatible IF v2.3 condition schema.'
    }

    $ids = @($Workflow.nodes | ForEach-Object { [string]$_.id })
    $names = @($Workflow.nodes | ForEach-Object { [string]$_.name })
    if (@($ids | Sort-Object -Unique).Count -ne $ids.Count) {
        throw 'WF-08 contains duplicate node IDs.'
    }
    if (@($names | Sort-Object -Unique).Count -ne $names.Count) {
        throw 'WF-08 contains duplicate node names.'
    }

    foreach ($sourceProperty in $Workflow.connections.PSObject.Properties) {
        if ($names -cnotcontains $sourceProperty.Name) {
            throw "WF-08 connection source '$($sourceProperty.Name)' does not name a workflow node."
        }
        foreach ($outputType in $sourceProperty.Value.PSObject.Properties) {
            if ($outputType.Value -isnot [array]) {
                throw "WF-08 connection '$($sourceProperty.Name).$($outputType.Name)' must be an array of output branches."
            }
            foreach ($branch in $outputType.Value) {
                if ($branch -isnot [array]) {
                    throw "WF-08 connection '$($sourceProperty.Name).$($outputType.Name)' contains a non-array branch."
                }
                foreach ($edge in $branch) {
                    if ($edge -is [array] -or $null -eq $edge -or
                        $names -cnotcontains [string]$edge.node) {
                        throw "WF-08 connection target '$($edge.node)' does not name a workflow node."
                    }
                }
            }
        }
    }

    foreach ($node in $Workflow.nodes) {
        foreach ($flag in @('disabled', 'continueOnFail', 'alwaysOutputData')) {
            if ((Has-Property -Object $node -Name $flag) -and $node.$flag -eq $true) {
                throw "WF-08 node '$($node.name)' must not enable '$flag'."
            }
        }
        if ((Has-Property -Object $node -Name 'onError') -and
            $node.onError -notin @('stopWorkflow', $null, '')) {
            throw "WF-08 node '$($node.name)' must stop on failure."
        }
    }

    $postgresNodes = @($Workflow.nodes | Where-Object {
        (Has-Property -Object $_ -Name 'credentials') -and
        (Has-Property -Object $_.credentials -Name 'postgres')
    })
    if ($postgresNodes.Count -ne 5) {
        throw "WF-08 must contain exactly five PostgreSQL nodes; found $($postgresNodes.Count)."
    }
    foreach ($node in $postgresNodes) {
        if ($node.type -cne 'n8n-nodes-base.postgres' -or
            $node.parameters.operation -cne 'executeQuery') {
            throw "WF-08 PostgreSQL node '$($node.name)' has an unexpected type or operation."
        }
        if ($RepositorySource -and $node.credentials.postgres.id -cne '__POSTGRES_CREDENTIAL_ID__') {
            throw "WF-08 source PostgreSQL node '$($node.name)' must retain its credential placeholder."
        }
    }

    foreach ($entry in $queryMap.GetEnumerator()) {
        $node = Get-OneNode -Workflow $Workflow -Name $entry.Key
        $sql = Get-Content -LiteralPath $entry.Value -Raw
        if ((Normalize-Text ([string]$node.parameters.query)) -cne (Normalize-Text $sql)) {
            throw "WF-08 node '$($entry.Key)' differs from its standalone SQL source."
        }
    }

    $openAiNodes = @($Workflow.nodes | Where-Object {
        (Has-Property -Object $_ -Name 'credentials') -and
        (Has-Property -Object $_.credentials -Name 'openAiApi')
    })
    if ($openAiNodes.Count -ne 1) {
        throw "WF-08 must contain exactly one OpenAI node; found $($openAiNodes.Count)."
    }
    $openAiNode = $openAiNodes[0]
    if ($openAiNode.type -cne '@n8n/n8n-nodes-langchain.openAi') {
        throw 'WF-08 OpenAI credential is attached to an unexpected node type.'
    }
    if ($RepositorySource -and $openAiNode.credentials.openAiApi.id -cne '__OPENAI_CREDENTIAL_ID__') {
        throw 'WF-08 source OpenAI node must retain its credential placeholder.'
    }
    if ($openAiNode.parameters.options.store -ne $false -or
        $openAiNode.parameters.hideTools -cne 'hide' -or
        @($openAiNode.parameters.builtInTools.PSObject.Properties).Count -ne 0) {
        throw 'WF-08 OpenAI storage/tools safety settings are not frozen as required.'
    }

    $expectedSchema = Get-Content -LiteralPath $schemaPath -Raw | ConvertFrom-Json -Depth 100
    $actualSchema = [string]$openAiNode.parameters.options.textFormat.textOptions.schema |
        ConvertFrom-Json -Depth 100
    if ((ConvertTo-CanonicalJson $actualSchema) -cne (ConvertTo-CanonicalJson $expectedSchema)) {
        throw 'WF-08 OpenAI structured-output schema differs from its source-controlled schema.'
    }

    $basicAuthNodes = @($Workflow.nodes | Where-Object {
        (Has-Property -Object $_ -Name 'credentials') -and
        (Has-Property -Object $_.credentials -Name 'httpBasicAuth')
    })
    if ($basicAuthNodes.Count -ne 2) {
        throw "WF-08 must contain exactly two HTTP Basic Auth nodes; found $($basicAuthNodes.Count)."
    }
    foreach ($node in $basicAuthNodes) {
        if ($RepositorySource -and $node.credentials.httpBasicAuth.id -cne '__HTTP_BASIC_AUTH_CREDENTIAL_ID__') {
            throw "WF-08 source node '$($node.name)' must retain its HTTP Basic Auth placeholder."
        }
    }

    foreach ($responseNodeName in @('Respond Review Queue', 'Respond Review JSON')) {
        $responseNode = Get-OneNode -Workflow $Workflow -Name $responseNodeName
        $entries = $responseNode.parameters.options.responseHeaders.entries
        if ($entries -isnot [array] -or @($entries).Count -ne 1) {
            throw "WF-08 node '$responseNodeName' must preserve responseHeaders.entries as a one-item array."
        }
    }

    $deployCapableNodes = @($Workflow.nodes | Where-Object {
        [string]$_.type -match '(?i)httpRequest|azure|microsoft'
    })
    if ($deployCapableNodes.Count -ne 0) {
        throw 'WF-08 contains an unexpected HTTP/Azure deployment-capable node.'
    }

    $serialized = $Workflow | ConvertTo-Json -Depth 100 -Compress
    if ($RepositorySource -and -not $serialized.Contains('__WF08_ARTIFACT_REVISION__')) {
        throw 'WF-08 source workflow is missing its artifact-revision placeholder.'
    }

    return [pscustomobject]@{
        PostgresNodes = $postgresNodes
        OpenAiNode = $openAiNode
        BasicAuthNodes = $basicAuthNodes
    }
}

function Get-ArtifactHash {
    $hashInput = [System.Text.StringBuilder]::new()
    $paths = @($workflowSourcePath, $schemaPath, $migrationPath, $migrationUpgradePath) + @($queryMap.Values)
    foreach ($path in $paths) {
        $relativeName = [IO.Path]::GetRelativePath($PSScriptRoot, $path).Replace('\', '/')
        $null = $hashInput.Append($relativeName).Append("`n")
        $null = $hashInput.Append((Normalize-Text (Get-Content -LiteralPath $path -Raw))).Append("`n")
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return [BitConverter]::ToString(
            $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($hashInput.ToString()))
        ).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $sha.Dispose()
    }
}

function Test-ExactDeployment {
    param(
        [Parameter(Mandatory)][object]$Actual,
        [Parameter(Mandatory)][object]$Expected
    )

    if ($Actual.name -cne $Expected.name -or
        @($Actual.nodes).Count -ne @($Expected.nodes).Count) {
        return $false
    }

    foreach ($wanted in $Expected.nodes) {
        $matches = @($Actual.nodes | Where-Object { $_.id -ceq $wanted.id })
        if ($matches.Count -ne 1) { return $false }
        $got = $matches[0]
        foreach ($property in @('id', 'name', 'type', 'typeVersion', 'parameters', 'position', 'credentials')) {
            $left = if (Has-Property -Object $got -Name $property) { $got.$property } else { $null }
            $right = if (Has-Property -Object $wanted -Name $property) { $wanted.$property } else { $null }
            if ((ConvertTo-CanonicalJson $left) -cne (ConvertTo-CanonicalJson $right)) {
                return $false
            }
        }
        foreach ($flag in @('disabled', 'continueOnFail', 'alwaysOutputData')) {
            if ((Has-Property -Object $got -Name $flag) -and $got.$flag -eq $true) {
                return $false
            }
        }
        if ((Has-Property -Object $got -Name 'onError') -and
            $got.onError -notin @('stopWorkflow', $null, '')) {
            return $false
        }
    }

    if ((ConvertTo-CanonicalJson $Actual.connections) -cne
        (ConvertTo-CanonicalJson $Expected.connections)) {
        return $false
    }
    foreach ($property in $Expected.settings.PSObject.Properties) {
        if (-not (Has-Property -Object $Actual.settings -Name $property.Name) -or
            (ConvertTo-CanonicalJson $Actual.settings.($property.Name)) -cne
            (ConvertTo-CanonicalJson $property.Value)) {
            return $false
        }
    }
    return $true
}

foreach ($path in @($workflowSourcePath, $schemaPath, $migrationPath, $migrationUpgradePath) + @($queryMap.Values)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required WF-08 source file was not found: '$path'."
    }
}

$workflow = Read-Wf08Workflow
$contract = Test-Wf08Contract -Workflow $workflow -RepositorySource $true
$artifactHash = Get-ArtifactHash

if ($validateOnly) {
    [pscustomobject]@{
        Validated = $true
        Name = $workflow.name
        NodeCount = @($workflow.nodes).Count
        PostgresNodeCount = @($contract.PostgresNodes).Count
        OpenAiNodeCount = 1
        BasicAuthNodeCount = @($contract.BasicAuthNodes).Count
        RequiredSchemaVersion = 16
        ArtifactSha256 = $artifactHash
        DeploymentCapability = 'None - recommendations and Bicep remain advisory'
        ValidationScope = 'Local source only - no live database or n8n check'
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
        throw 'Azure CLI command failed. Verify tenant/subscription selection and required read permissions.'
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

function Invoke-N8nRequest {
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'POST', 'PUT', 'DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Path,
        [AllowNull()][object]$Body = $null
    )

    $arguments = @{
        Uri = '{0}/api/v1/{1}' -f $script:N8nBaseUrl, $Path.TrimStart('/')
        Method = $Method
        Headers = @{
            'X-N8N-API-KEY' = $script:N8nApiKey
            Accept = 'application/json'
        }
        TimeoutSec = 180
        MaximumRedirection = 0
        ErrorAction = 'Stop'
    }
    if ($null -ne $Body) {
        $arguments.ContentType = 'application/json; charset=utf-8'
        $arguments.Body = [Text.Encoding]::UTF8.GetBytes(
            ($Body | ConvertTo-Json -Depth 100 -Compress)
        )
    }

    try {
        return Invoke-RestMethod @arguments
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
            $detail = $detail.Replace($script:N8nApiKey, '[REDACTED_API_KEY]')
            if ($detail.Length -gt 2000) {
                $detail = $detail.Substring(0, 2000) + '...[truncated]'
            }
            throw "n8n $Method failed (HTTP $status). Response: $detail"
        }

        throw "n8n $Method failed (HTTP $status). Inspect before retrying a write; verify URL, connectivity and API permissions."
    }
}

function Get-AllN8nItems {
    param([Parameter(Mandatory)][ValidateSet('workflows', 'credentials')][string]$Resource)

    $items = [System.Collections.Generic.List[object]]::new()
    $seenCursors = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $cursor = $null
    for ($page = 0; $page -lt 100; $page++) {
        $path = "$($Resource)?limit=$Limit"
        if ($cursor) {
            $path += '&cursor=' + [uri]::EscapeDataString($cursor)
        }
        $response = Invoke-N8nRequest -Method GET -Path $path
        if (-not (Has-Property -Object $response -Name 'data') -or
            $response.data -isnot [array]) {
            throw "Unexpected n8n $Resource collection response."
        }
        foreach ($item in $response.data) { $items.Add($item) }
        $cursor = if (Has-Property -Object $response -Name 'nextCursor') {
            $response.nextCursor
        }
        else {
            $null
        }
        if ($null -eq $cursor -or $cursor -ceq '') {
            # Emit collection members individually. Callers wrap the result in @(...)
            # when they require an array. A unary comma here would create a nested
            # array and make PowerShell property enumeration return every credential
            # name/id instead of one exact credential object.
            return $items.ToArray()
        }
        if ($cursor -isnot [string] -or -not $seenCursors.Add($cursor)) {
            throw "Invalid or repeated cursor while listing n8n $Resource."
        }
    }
    throw "n8n $Resource pagination exceeded 100 pages; refusing an incomplete match."
}

function Resolve-OneCredential {
    param(
        [Parameter(Mandatory)][object[]]$Credentials,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Type,
        [Parameter(Mandatory)][string]$Label
    )
    $matches = @($Credentials | Where-Object {
        $_.name -ceq $Name -and $_.type -ceq $Type
    })
    if ($matches.Count -ne 1) {
        throw "Expected one $Label credential '$Name' of type '$Type'; found $($matches.Count)."
    }

    $credential = $matches[0]
    foreach ($property in @('id', 'name', 'type')) {
        if (-not (Has-Property -Object $credential -Name $property) -or
            $credential.$property -isnot [string] -or
            [string]::IsNullOrWhiteSpace([string]$credential.$property)) {
            throw "$Label credential metadata property '$property' must be a non-empty scalar string."
        }
    }
    if ($credential.name -cne $Name -or $credential.type -cne $Type) {
        throw "$Label credential metadata changed during resolution; refusing synchronization."
    }
    return $credential
}

$script:N8nBaseUrl = Resolve-N8nBaseUrl
$parsedUrl = $null
if (-not [uri]::TryCreate($script:N8nBaseUrl, [UriKind]::Absolute, [ref]$parsedUrl) -or
    $parsedUrl.Scheme -ne 'https' -or
    $parsedUrl.UserInfo -or
    $parsedUrl.Query -or
    $parsedUrl.Fragment) {
    throw 'n8n BaseUrl must be HTTPS without embedded credentials, query or fragment.'
}
$script:N8nApiKey = Resolve-N8nApiKey

$existing = @(Get-AllN8nItems -Resource workflows | Where-Object {
    $_.name -ceq $workflowName
})
if ($existing.Count -gt 1) {
    throw "Multiple workflows named '$workflowName'; refusing an ambiguous write."
}

$credentials = @(Get-AllN8nItems -Resource credentials)
$postgresCredential = Resolve-OneCredential -Credentials $credentials -Name $PostgresCredentialName -Type 'postgres' -Label 'PostgreSQL'
$openAiCredential = Resolve-OneCredential -Credentials $credentials -Name $OpenAICredentialName -Type 'openAiApi' -Label 'OpenAI'
$basicAuthCredential = Resolve-OneCredential -Credentials $credentials -Name $HttpBasicAuthCredentialName -Type 'httpBasicAuth' -Label 'HTTP Basic Auth'

foreach ($node in $contract.PostgresNodes) {
    $node.credentials.postgres.id = $postgresCredential.id
    $node.credentials.postgres.name = $postgresCredential.name
}
$contract.OpenAiNode.credentials.openAiApi.id = $openAiCredential.id
$contract.OpenAiNode.credentials.openAiApi.name = $openAiCredential.name
foreach ($node in $contract.BasicAuthNodes) {
    $node.credentials.httpBasicAuth.id = $basicAuthCredential.id
    $node.credentials.httpBasicAuth.name = $basicAuthCredential.name
}

$workflowJson = $workflow | ConvertTo-Json -Depth 100 -Compress
if (-not $workflowJson.Contains('__WF08_ARTIFACT_REVISION__')) {
    throw 'WF-08 artifact-revision placeholder is missing before deployment payload construction.'
}
$workflowJson = $workflowJson.Replace('__WF08_ARTIFACT_REVISION__', "sha256:$artifactHash")
$workflow = $workflowJson | ConvertFrom-Json -Depth 100
$null = Test-Wf08Contract -Workflow $workflow -RepositorySource $false

$body = [pscustomobject]@{
    name = $workflow.name
    nodes = $workflow.nodes
    connections = $workflow.connections
    settings = $workflow.settings
}

$live = $null
if ($existing.Count -eq 1) {
    $live = Invoke-N8nRequest -Method GET -Path ('workflows/' + [uri]::EscapeDataString([string]$existing[0].id))
    if ($live.name -cne $workflowName -or
        -not (Has-Property -Object $live -Name 'active') -or
        $live.active -isnot [bool]) {
        throw 'Live WF-08 identity or activation state is not trustworthy; refusing write.'
    }
}

if ($Action -eq 'InspectExclusionRecommendation') {
    [pscustomobject]@{
        Exists = $null -ne $live
        Name = $workflowName
        WorkflowId = if ($live) { $live.id } else { $null }
        Active = if ($live) { $live.active } else { $null }
        MatchesRepository = if ($live) { Test-ExactDeployment -Actual $live -Expected $body } else { $false }
        ArtifactSha256 = $artifactHash
        RequiredSchemaVersion = 16
        DatabaseChecked = $false
        WritePerformed = $false
    }
    return
}

if ($live -and $live.active) {
    throw 'WF-08 is active. Explicitly unpublish it in n8n before synchronization.'
}

if ($Action -eq 'RecreateExclusionRecommendation') {
    if (-not $PSCmdlet.ShouldProcess(
        $script:N8nBaseUrl,
        "Delete and recreate only '$workflowName' without activation"
    )) {
        return
    }

    $deletedWorkflowId = $null
    if ($null -ne $live) {
        $deletedWorkflowId = [string]$live.id
        $deleted = Invoke-N8nRequest -Method DELETE -Path (
            'workflows/' + [uri]::EscapeDataString($deletedWorkflowId)
        )

        if ($null -ne $deleted -and
            (Has-Property -Object $deleted -Name 'id') -and
            -not [string]::IsNullOrWhiteSpace([string]$deleted.id) -and
            [string]$deleted.id -cne $deletedWorkflowId) {
            throw "n8n delete response returned an unexpected workflow ID '$($deleted.id)'."
        }

        $remaining = @(Get-AllN8nItems -Resource workflows | Where-Object {
            $_.name -ceq $workflowName
        })
        if ($remaining.Count -ne 0) {
            throw "WF-08 deletion was not confirmed; $($remaining.Count) matching workflow(s) remain."
        }
    }

    $written = Invoke-N8nRequest -Method POST -Path 'workflows' -Body $body
    if (-not (Has-Property -Object $written -Name 'id') -or
        [string]::IsNullOrWhiteSpace([string]$written.id)) {
        throw 'n8n recreate response has no workflow ID.'
    }
    if ($deletedWorkflowId -and [string]$written.id -ceq $deletedWorkflowId) {
        throw 'n8n recreated WF-08 with the deleted workflow ID; expected a fresh workflow identity.'
    }

    $readBack = Invoke-N8nRequest -Method GET -Path (
        'workflows/' + [uri]::EscapeDataString([string]$written.id)
    )

    if (-not (Has-Property -Object $readBack -Name 'active') -or
        $readBack.active -isnot [bool] -or
        $readBack.active) {
        throw 'Recreated WF-08 is not confirmed inactive.'
    }
    $null = Test-Wf08Contract -Workflow $readBack -RepositorySource $false
    if (-not (Test-ExactDeployment -Actual $readBack -Expected $body)) {
        throw 'Recreated WF-08 read-back differs from the requested graph, code, credentials, or settings.'
    }

    [pscustomobject]@{
        Operation                   = if ($deletedWorkflowId) { 'Recreated' } else { 'CreatedFresh' }
        DeletedWorkflowId           = $deletedWorkflowId
        WorkflowId                  = $readBack.id
        Name                        = $readBack.name
        Active                      = $readBack.active
        MatchesRepository           = $true
        PostgresCredentialName      = $postgresCredential.name
        OpenAICredentialName        = $openAiCredential.name
        HttpBasicAuthCredentialName = $basicAuthCredential.name
        NodeCount                   = @($readBack.nodes).Count
        ArtifactSha256              = $artifactHash
        RequiredSchemaVersion       = 16
        DatabaseChecked             = $false
        DeploymentCapability        = 'None - WF-08 remains advisory and inactive'
    }
    return
}

if ($live -and (Test-ExactDeployment -Actual $live -Expected $body)) {
    $operation = 'Unchanged'
    $readBack = $live
}
else {
    if (-not $PSCmdlet.ShouldProcess(
        $script:N8nBaseUrl,
        "Create/update only '$workflowName' without activation"
    )) {
        return
    }

    if ($null -eq $live) {
        $written = Invoke-N8nRequest -Method POST -Path 'workflows' -Body $body
        $operation = 'Created'
    }
    else {
        $written = Invoke-N8nRequest -Method PUT -Path ('workflows/' + [uri]::EscapeDataString([string]$live.id)) -Body $body
        $operation = 'Updated'
    }

    if (-not (Has-Property -Object $written -Name 'id') -or
        [string]::IsNullOrWhiteSpace([string]$written.id)) {
        throw 'n8n write response has no workflow ID.'
    }
    if ($live -and $written.id -cne $live.id) {
        throw 'n8n returned an unexpected workflow ID.'
    }
    $readBack = Invoke-N8nRequest -Method GET -Path ('workflows/' + [uri]::EscapeDataString([string]$written.id))
}

if (-not (Has-Property -Object $readBack -Name 'active') -or
    $readBack.active -isnot [bool] -or
    $readBack.active) {
    throw 'WF-08 is not confirmed inactive after synchronization.'
}
$null = Test-Wf08Contract -Workflow $readBack -RepositorySource $false
if (-not (Test-ExactDeployment -Actual $readBack -Expected $body)) {
    throw 'WF-08 read-back differs from the requested graph, code, credentials, or settings.'
}

[pscustomobject]@{
    Operation = $operation
    WorkflowId = $readBack.id
    Name = $readBack.name
    Active = $readBack.active
    MatchesRepository = $true
    PostgresCredentialName = $postgresCredential.name
    OpenAICredentialName = $openAiCredential.name
    HttpBasicAuthCredentialName = $basicAuthCredential.name
    NodeCount = @($readBack.nodes).Count
    ArtifactSha256 = $artifactHash
    RequiredSchemaVersion = 16
    DatabaseChecked = $false
    DeploymentCapability = 'None - WF-08 remains advisory and inactive'
}
