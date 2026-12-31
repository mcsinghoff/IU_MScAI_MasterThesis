#Requires -Version 7.0
<#
.SYNOPSIS
Generates WF-02 and WF-04 runtime definitions for deterministic normalized-path memory retrieval.

.DESCRIPTION
Keeps the repository workflow sources unchanged and derives deployable runtime definitions
with the thesis retrieval policy `DETERMINISTIC_PATH_V2`:
- WF-04 stores the normalized request path (query string and fragment removed) as endpoint_pattern;
- the original request URI remains in structured_memory.sourceRequestUri for provenance;
- WF-02 uses the standalone PATH_V2 retrieval SQL as its exact deployable query;
- application/listener/rule/match-variable scoping remains narrow;
- retrieval stays deterministic and capped at five memories.

No LLM is used for normalization or retrieval and no database schema change is required.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$TriageSourcePath = $(Join-Path $PSScriptRoot '../n8n/workflows/02-triage-one-event.json'),

    [Parameter()]
    [string]$MemorySourcePath = $(Join-Path $PSScriptRoot '../n8n/workflows/04-create-validated-memory.json'),

    [Parameter()]
    [string]$TriageOutputPath = $(Join-Path $PSScriptRoot '../n8n/workflows/02-triage-one-event-path-v2.runtime.json'),

    [Parameter()]
    [string]$MemoryOutputPath = $(Join-Path $PSScriptRoot '../n8n/workflows/04-create-validated-memory-path-v2.runtime.json'),

    [Parameter()]
    [string]$RetrievalSqlPath = $(Join-Path $PSScriptRoot '../infra/database/queries/wf02/retrieve-validated-memories-path-v2.sql')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-OneNode {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][scriptblock]$Predicate,
        [Parameter(Mandatory)][string]$Label
    )

    $matches = @($Workflow.nodes | Where-Object $Predicate)
    if ($matches.Count -ne 1) {
        throw "Expected exactly one $Label node; found $($matches.Count)."
    }
    return $matches[0]
}

function Replace-Exactly {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$OldValue,
        [Parameter(Mandatory)][string]$NewValue,
        [Parameter(Mandatory)][int]$ExpectedCount,
        [Parameter(Mandatory)][string]$Label
    )

    $count = ([regex]::Matches($Text, [regex]::Escape($OldValue))).Count
    if ($count -ne $ExpectedCount) {
        throw "Expected $ExpectedCount occurrence(s) of '$Label'; found $count."
    }
    return $Text.Replace($OldValue, $NewValue)
}

foreach ($path in @($TriageSourcePath, $MemorySourcePath, $RetrievalSqlPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required PATH_V2 source was not found at '$path'."
    }
}

$triage = Get-Content -LiteralPath $TriageSourcePath -Raw | ConvertFrom-Json -Depth 100
$memory = Get-Content -LiteralPath $MemorySourcePath -Raw | ConvertFrom-Json -Depth 100
$retrievalSql = (Get-Content -LiteralPath $RetrievalSqlPath -Raw).Replace("`r`n", "`n").TrimEnd("`n")

if ($triage.name -ne '02 - WAF Triage - Triage One Event') {
    throw "Unexpected WF-02 name '$($triage.name)'."
}
if ($memory.name -ne '04 - WAF Triage - Create Validated Memory') {
    throw "Unexpected WF-04 name '$($memory.name)'."
}

# -----------------------------------------------------------------------------
# WF-04: normalize the persisted endpoint scope while preserving source URI.
# -----------------------------------------------------------------------------
$normalizeMemory = Get-OneNode -Workflow $memory -Label 'WF-04 Normalize Validated Memory' -Predicate {
    $_.name -eq 'Normalize Validated Memory' -and $_.type -eq 'n8n-nodes-base.code'
}
$memoryCode = [string]$normalizeMemory.parameters.jsCode

$oldEndpoint = "const endpointPattern = nullableText(row.request_uri, 4096, 'endpointPattern');"
$newEndpoint = @'
const sourceRequestUri = nullableText(row.request_uri, 4096, 'sourceRequestUri');

function normalizeEndpointPath(value) {
  if (!value) return null;
  let path = String(value).trim();
  // Remove an optional absolute URI origin without decoding or otherwise changing the path.
  path = path.replace(/^[A-Za-z][A-Za-z0-9+.-]*:\/\/[^/]+/, '');
  const hashIndex = path.indexOf('#');
  if (hashIndex >= 0) path = path.slice(0, hashIndex);
  const queryIndex = path.indexOf('?');
  if (queryIndex >= 0) path = path.slice(0, queryIndex);
  path = path.trim();
  return path || '/';
}

const endpointPattern = normalizeEndpointPath(sourceRequestUri);
'@.TrimEnd("`r", "`n")
$memoryCode = Replace-Exactly -Text $memoryCode -OldValue $oldEndpoint -NewValue $newEndpoint -ExpectedCount 1 -Label 'WF-04 endpoint normalization anchor'
$memoryCode = Replace-Exactly -Text $memoryCode -OldValue "normalization: 'DETERMINISTIC_EXACT_V1'," -NewValue "normalization: 'DETERMINISTIC_PATH_V2'," -ExpectedCount 1 -Label 'WF-04 normalization version'

$structuredMemoryAnchor = 'const structuredMemory = {'
$structuredMemoryReplacement = "const structuredMemory = {`n  sourceRequestUri,"
$memoryCode = Replace-Exactly `
    -Text $memoryCode `
    -OldValue $structuredMemoryAnchor `
    -NewValue $structuredMemoryReplacement `
    -ExpectedCount 1 `
    -Label 'WF-04 structured memory provenance anchor'
$normalizeMemory.parameters.jsCode = $memoryCode

# -----------------------------------------------------------------------------
# WF-02: use the standalone PATH_V2 SQL verbatim. This avoids fragile string
# transformations and keeps the deployable Postgres query independently reviewable.
# -----------------------------------------------------------------------------
$memoryQueryNode = Get-OneNode -Workflow $triage -Label 'WF-02 memory retrieval' -Predicate {
    $_.type -eq 'n8n-nodes-base.postgres' -and
    [string]$_.parameters.query -match 'online_eligible AS' -and
    [string]$_.parameters.query -match 'ranked AS'
}
$memoryQueryNode.parameters.query = $retrievalSql

# Runtime contract checks.
if ($normalizeMemory.parameters.jsCode -notmatch [regex]::Escape('DETERMINISTIC_PATH_V2')) {
    throw 'WF-04 PATH_V2 normalization marker is missing.'
}
if ($normalizeMemory.parameters.jsCode -notmatch [regex]::Escape('sourceRequestUri')) {
    throw 'WF-04 source request URI provenance is missing.'
}
if ($normalizeMemory.parameters.jsCode -notmatch [regex]::Escape("path.indexOf('?')")) {
    throw 'WF-04 query-string removal is missing.'
}
if ($normalizeMemory.parameters.jsCode -notmatch [regex]::Escape("const structuredMemory = {`n  sourceRequestUri,")) {
    throw 'WF-04 structured memory does not preserve sourceRequestUri.'
}
if ($memoryQueryNode.parameters.query -ne $retrievalSql) {
    throw 'WF-02 runtime retrieval SQL is not identical to the standalone PATH_V2 SQL.'
}
foreach ($required in @(
    'AS request_path',
    'memory.endpoint_pattern = i.request_path',
    'memory.listener_key IS NULL OR memory.listener_key = i.listener_key',
    'NORMALIZED_PATH_V2',
    'STRUCTURED_PATH_V2',
    'LIMIT 5'
)) {
    if ($memoryQueryNode.parameters.query -notmatch [regex]::Escape($required)) {
        throw "WF-02 PATH_V2 retrieval SQL is missing '$required'."
    }
}
if ($memoryQueryNode.parameters.query -match [regex]::Escape('memory.endpoint_pattern = i.request_uri')) {
    throw 'WF-02 still contains raw request-URI endpoint matching.'
}

$triage | ConvertTo-Json -Depth 100 -Compress | Set-Content -LiteralPath $TriageOutputPath -Encoding utf8NoBOM
$memory | ConvertTo-Json -Depth 100 -Compress | Set-Content -LiteralPath $MemoryOutputPath -Encoding utf8NoBOM

Write-Host 'Deterministic PATH_V2 memory runtime definitions generated:' -ForegroundColor Green
Write-Host "  WF-02: $TriageOutputPath"
Write-Host "  WF-04: $MemoryOutputPath"
Write-Host "  SQL:   $RetrievalSqlPath"
Write-Host 'Normalization: query string + fragment removed; original URI preserved in memory provenance'
Write-Host 'Retrieval:     application/listener/rule/path scoped; deterministic; top 5'
