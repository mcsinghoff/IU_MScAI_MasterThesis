<#
.SYNOPSIS
  Verifies every n8n Postgres node query against its standalone .sql source.

.DESCRIPTION
  Checks SQL embedded in committed workflow JSON and SQL loaded by a
  source-controlled runtime-workflow generator. Generator-managed SQL applies to
  WF-03 Route v2, its post-smoke finalization layer, and the WF-02 PATH_V2
  memory-retrieval runtime generator. WF-07 is included in the committed-workflow
  mapping. WF-08 and WF-09 are validated by their constrained API helpers, which
  bind standalone SQL through their source-controlled query maps.

  Normalization is limited to line endings and one trailing newline. Any other
  difference is reported. The script exits non-zero on a mismatch, missing source,
  missing node, broken generator reference, or genuinely orphaned SQL file.
#>

$ErrorActionPreference = 'Stop'

$queriesDir = $PSScriptRoot
$repoRoot = Resolve-Path (Join-Path $queriesDir '..\..\..')
$workflowsDir = Join-Path $repoRoot 'n8n\workflows'

# Committed workflow JSON file -> { node name -> standalone .sql file }.
$expectedMap = [ordered]@{
  '07-evaluation-and-export.json' = [ordered]@{
    'Load Paired Evaluation Dataset' = 'wf07/load-paired-evaluation-dataset.sql'
    'Persist Immutable Evaluation Snapshot' = 'wf07/persist-paired-evaluation.sql'
  }
  '00-waf-triage-health-check.json' = [ordered]@{
    'Check WAF Triage Database' = 'wf00/health-check.sql'
  }
  '01-import-waf-events.json' = [ordered]@{
    'Upsert-Check WAF Event' = 'wf01/upsert-check-waf-event.sql'
  }
  '02-triage-one-event.json' = [ordered]@{
    'Load Event + Run + Duplicate Check'                      = 'wf02/load-event-run-duplicate.sql'
    'Load Static Context + CRS Metadata'                      = 'wf02/load-static-context-crs.sql'
    'Retrieve Validated Memories'                             = 'wf02/retrieve-validated-memories.sql'
    'Insert Triage Result + Context Usage + Memory Retrieval' = 'wf02/insert-triage-result-provenance.sql'
  }
  '03-analyst-review.json' = [ordered]@{
    'Load Review Context'       = 'wf03/load-review-context.sql'
    'Insert Analyst Validation' = 'wf03/insert-analyst-validation.sql'
  }
  '03-review-queue.json' = [ordered]@{
    'Load Review Queue'               = 'wf03/load-review-queue.sql'
    'Insert Queue Analyst Validation' = 'wf03/insert-queue-review.sql'
  }
  '04-create-validated-memory.json' = [ordered]@{
    'Load Memory Candidate'                = 'wf04/load-memory-candidate.sql'
    'Create or Supersede Validated Memory' = 'wf04/upsert-validated-memory.sql'
  }
  '05-ingest-static-context.json' = [ordered]@{
    'Create or Reuse Context Version' = 'wf05/upsert-context-version.sql'
  }
}

# SQL whose runtime node is produced by a generator/finalizer rather than committed
# with embedded SQL. ReaderFunction is optional; when present, the verifier confirms
# that the named helper reads its Path parameter directly through Get-Content.
$generatorManagedQueries = @(
  [pscustomobject]@{
    Generator = 'tools/prepare-review-queue-route-v2.ps1'
    PathVariable = 'loadQueueSqlPath'
    NodeVariable = 'loadQueue'
    SqlPath = 'wf03/load-review-queue-v2.sql'
    ReaderFunction = $null
  }
  [pscustomobject]@{
    Generator = 'tools/prepare-review-queue-route-v2.ps1'
    PathVariable = 'insertReviewSqlPath'
    NodeVariable = 'insertReview'
    SqlPath = 'wf03/insert-queue-review-v2.sql'
    ReaderFunction = $null
  }
  [pscustomobject]@{
    Generator = 'tools/finalize-review-queue-post-smoke.ps1'
    PathVariable = 'loadSqlPath'
    NodeVariable = 'loadQueue'
    SqlPath = 'wf03/load-review-queue-v3.sql'
    ReaderFunction = $null
  }
  [pscustomobject]@{
    Generator = 'tools/finalize-review-queue-post-smoke.ps1'
    PathVariable = 'writeSqlPath'
    NodeVariable = 'insertReview'
    SqlPath = 'wf03/insert-queue-review-v3.sql'
    ReaderFunction = $null
  }
  [pscustomobject]@{
    Generator = 'tools/prepare-memory-retrieval-path-v2.ps1'
    PathVariable = 'RetrievalSqlPath'
    NodeVariable = 'memoryQueryNode'
    SqlPath = 'wf02/retrieve-validated-memories-path-v2.sql'
    ReaderFunction = $null
  }
)

# WF-08/WF-09 use compressed workflow sources. Their constrained API helpers
# materialize/validate those workflows and compare each PostgreSQL node against
# the standalone SQL referenced by a source-controlled $queryMap.
$helperManagedQuerySets = @(
  [pscustomobject]@{
    Helper = 'tools/n8n-api-exclusion-recommendation.ps1'
    SqlPaths = @(
      'wf08/load-generation-context.sql'
      'wf08/persist-recommendation.sql'
      'wf08/load-review-queue.sql'
      'wf08/persist-review.sql'
      'wf08/persist-evaluation.sql'
    )
  }
  [pscustomobject]@{
    Helper = 'tools/n8n-api-rq2-batch.ps1'
    SqlPaths = @(
      'wf09/prepare-batch.sql'
      'wf09/claim-items.sql'
      'wf09/complete-item.sql'
      'wf09/finalize-batch.sql'
    )
  }
)

function Normalize-SqlText {
  param([AllowNull()][string]$Text)

  if ($null -eq $Text) { return '' }
  $normalized = $Text -replace "`r`n", "`n"
  $normalized = $normalized -replace "`r", "`n"
  return $normalized.TrimEnd("`n")
}

function Add-ExpectedSqlFile {
  param(
    [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$ExpectedFiles,
    [Parameter(Mandatory)][string]$RelativePath
  )

  if (-not $ExpectedFiles.Contains($RelativePath)) {
    $ExpectedFiles.Add($RelativePath)
  }
}

function Test-WorkflowNodeQueries {
  param(
    [Parameter(Mandatory)][object]$Workflow,
    [Parameter(Mandatory)][System.Collections.IDictionary]$NodeMap,
    [Parameter(Mandatory)][string]$SourceLabel,
    [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Failures,
    [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$ExpectedFiles
  )

  $verified = 0

  foreach ($nodeName in $NodeMap.Keys) {
    $relativeSqlPath = [string]$NodeMap[$nodeName]
    Add-ExpectedSqlFile -ExpectedFiles $ExpectedFiles -RelativePath $relativeSqlPath
    $sqlPath = Join-Path $queriesDir $relativeSqlPath

    $matches = @($Workflow.nodes | Where-Object { $_.name -eq $nodeName })
    if ($matches.Count -eq 0) {
      $Failures.Add("$SourceLabel -> node '$nodeName' not found.")
      continue
    }
    if ($matches.Count -gt 1) {
      $Failures.Add("$SourceLabel -> multiple nodes named '$nodeName'.")
      continue
    }

    $embeddedQuery = $matches[0].parameters.query
    if ([string]::IsNullOrEmpty($embeddedQuery)) {
      $Failures.Add("$SourceLabel -> node '$nodeName' has no parameters.query.")
      continue
    }

    if (-not (Test-Path -LiteralPath $sqlPath -PathType Leaf)) {
      $Failures.Add("Missing standalone SQL file for $SourceLabel -> '$nodeName': $sqlPath")
      continue
    }

    $fileContent = Get-Content -Raw -LiteralPath $sqlPath
    $verified++

    if ((Normalize-SqlText $embeddedQuery) -ne (Normalize-SqlText $fileContent)) {
      $Failures.Add("MISMATCH: $SourceLabel -> node '$nodeName' differs from '$relativeSqlPath'.")
    }
  }

  return $verified
}

$failures = New-Object System.Collections.Generic.List[string]
$expectedFiles = New-Object System.Collections.Generic.List[string]
$checked = 0

foreach ($workflowFile in $expectedMap.Keys) {
  $workflowPath = Join-Path $workflowsDir $workflowFile
  $nodeMap = $expectedMap[$workflowFile]

  foreach ($relativeSqlPath in $nodeMap.Values) {
    Add-ExpectedSqlFile -ExpectedFiles $expectedFiles -RelativePath ([string]$relativeSqlPath)
  }

  if (-not (Test-Path -LiteralPath $workflowPath -PathType Leaf)) {
    $failures.Add("Workflow file not found: $workflowPath")
    continue
  }

  try {
    $workflow = Get-Content -Raw -LiteralPath $workflowPath | ConvertFrom-Json
    $checked += Test-WorkflowNodeQueries `
      -Workflow $workflow `
      -NodeMap $nodeMap `
      -SourceLabel $workflowFile `
      -Failures $failures `
      -ExpectedFiles $expectedFiles
  }
  catch {
    $failures.Add("Could not verify '$workflowFile': $($_.Exception.Message)")
  }
}

$generatorContentCache = @{}
foreach ($managedQuery in $generatorManagedQueries) {
  $relativeSqlPath = [string]$managedQuery.SqlPath
  Add-ExpectedSqlFile -ExpectedFiles $expectedFiles -RelativePath $relativeSqlPath

  $sqlPath = Join-Path $queriesDir $relativeSqlPath
  if (-not (Test-Path -LiteralPath $sqlPath -PathType Leaf)) {
    $failures.Add("Missing generator-managed SQL file: $sqlPath")
    continue
  }

  $generatorRelativePath = [string]$managedQuery.Generator
  $generatorPath = Join-Path $repoRoot $generatorRelativePath
  if (-not (Test-Path -LiteralPath $generatorPath -PathType Leaf)) {
    $failures.Add("SQL generator file not found: $generatorPath")
    continue
  }

  if (-not $generatorContentCache.ContainsKey($generatorRelativePath)) {
    $generatorContentCache[$generatorRelativePath] = Get-Content -Raw -LiteralPath $generatorPath
  }
  $generatorContent = [string]$generatorContentCache[$generatorRelativePath]

  $expectedPathFragment = "../infra/database/queries/$relativeSqlPath"
  $pathVariableRegex = '\$' + [regex]::Escape([string]$managedQuery.PathVariable) +
    '\s*=\s*(?:\$\()?Join-Path[^\r\n]*' + [regex]::Escape($expectedPathFragment)
  $nodeAssignmentRegex = '\$' + [regex]::Escape([string]$managedQuery.NodeVariable) +
    '\.parameters\.query\s*='

  $readerFunction = if ($null -eq $managedQuery.ReaderFunction) { '' } else { [string]$managedQuery.ReaderFunction }

  if ([string]::IsNullOrWhiteSpace($readerFunction)) {
    $readRegex = 'Get-Content\s+-LiteralPath\s+\$' +
      [regex]::Escape([string]$managedQuery.PathVariable) + '\s+-Raw|Get-Content\s+-Raw\s+-LiteralPath\s+\$' +
      [regex]::Escape([string]$managedQuery.PathVariable)
  }
  else {
    $readRegex = [regex]::Escape($readerFunction) + '\s+-Path\s+\$' +
      [regex]::Escape([string]$managedQuery.PathVariable) + '\b'
  }

  $entryValid = $true
  if ($generatorContent -notmatch $pathVariableRegex) {
    $failures.Add("$generatorRelativePath does not bind '$($managedQuery.PathVariable)' to '$relativeSqlPath'.")
    $entryValid = $false
  }
  if ($generatorContent -notmatch $readRegex) {
    $failures.Add("$generatorRelativePath does not read '$relativeSqlPath' through '$($managedQuery.PathVariable)'.")
    $entryValid = $false
  }
  if (-not [string]::IsNullOrWhiteSpace($readerFunction)) {
    $readerDefinitionRegex = '(?s)function\s+' + [regex]::Escape($readerFunction) +
      '\s*\{.*?Get-Content\s+-LiteralPath\s+\$Path\s+-Raw.*?\n\}'
    if ($generatorContent -notmatch $readerDefinitionRegex) {
      $failures.Add("$generatorRelativePath helper '$readerFunction' does not read its Path directly with Get-Content -LiteralPath -Raw.")
      $entryValid = $false
    }
  }
  if ($generatorContent -notmatch $nodeAssignmentRegex) {
    $failures.Add("$generatorRelativePath does not assign generator-managed SQL to node variable '$($managedQuery.NodeVariable)'.")
    $entryValid = $false
  }

  if ($entryValid) { $checked++ }
}

foreach ($managedSet in $helperManagedQuerySets) {
  $helperRelativePath = [string]$managedSet.Helper
  $helperPath = Join-Path $repoRoot $helperRelativePath
  if (-not (Test-Path -LiteralPath $helperPath -PathType Leaf)) {
    $failures.Add("SQL helper file not found: $helperPath")
    continue
  }

  $helperContent = Get-Content -Raw -LiteralPath $helperPath
  $queryMapReadRegex = '(?s)foreach\s*\(\$entry\s+in\s+\$queryMap\.GetEnumerator\(\)\).*?Get-Content\s+-LiteralPath\s+\$entry\.Value\s+-Raw'
  if ($helperContent -notmatch $queryMapReadRegex) {
    $failures.Add("$helperRelativePath does not validate standalone SQL through its queryMap.")
    continue
  }

  foreach ($relativeSqlPath in @($managedSet.SqlPaths)) {
    Add-ExpectedSqlFile -ExpectedFiles $expectedFiles -RelativePath $relativeSqlPath
    $sqlPath = Join-Path $queriesDir $relativeSqlPath
    if (-not (Test-Path -LiteralPath $sqlPath -PathType Leaf)) {
      $failures.Add("Missing helper-managed SQL file: $sqlPath")
      continue
    }

    $expectedPathFragment = "../infra/database/queries/$relativeSqlPath"
    if ($helperContent -notmatch [regex]::Escape($expectedPathFragment)) {
      $failures.Add("$helperRelativePath does not bind helper-managed SQL '$relativeSqlPath'.")
      continue
    }

    $checked++
  }
}

$actualSqlFiles = Get-ChildItem -Path $queriesDir -Recurse -Filter '*.sql' | ForEach-Object {
  [System.IO.Path]::GetRelativePath($queriesDir, $_.FullName).Replace('\', '/')
}

foreach ($sqlFile in $actualSqlFiles) {
  if (-not $expectedFiles.Contains($sqlFile)) {
    $failures.Add("Orphan SQL file with no workflow or generator mapping: $sqlFile")
  }
}

if ($failures.Count -gt 0) {
  Write-Host "SQL sync check FAILED ($($failures.Count) issue(s)):" -ForegroundColor Red
  foreach ($failure in $failures) {
    Write-Host " - $failure" -ForegroundColor Red
  }
  exit 1
}

Write-Host "SQL sync check passed. $checked quer$(if ($checked -eq 1) { 'y' } else { 'ies' }) verified." -ForegroundColor Green
exit 0
