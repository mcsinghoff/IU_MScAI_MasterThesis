#Requires -Version 7.0
<#
.SYNOPSIS
Projects an already-anonymized Azure Application Gateway WAF CSV to the minimal WF-01 field contract.

.DESCRIPTION
Keeps one row per CRS rule event while removing tenant, subscription, resource, instance,
provider, source-system, and other columns that are not used by deterministic normalization
or model inference. This script does not anonymize data.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$InputPath,

    [Parameter()]
    [string]$OutputPath,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ContractPath = (Join-Path $PSScriptRoot '../n8n/schemas/waf-log-analytics-minimal-fields.json'),

    [Parameter()]
    [char]$Delimiter = ';',

    [Parameter()]
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Test-LooksLikeRawIp {
    param([AllowNull()][string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $false
    }

    if ($Value -match '^(?:\d{1,3}\.){3}\d{1,3}$') {
        return $true
    }

    if ($Value.Contains(':') -and $Value -match '^[0-9A-Fa-f:]+$') {
        return $true
    }

    return $false
}

$resolvedInput = (Resolve-Path -LiteralPath $InputPath).Path
$resolvedContract = (Resolve-Path -LiteralPath $ContractPath).Path
$contract = Get-Content -LiteralPath $resolvedContract -Raw | ConvertFrom-Json -Depth 20
$retainedFields = @($contract.fields | ForEach-Object { [string]$_.name })

if ($retainedFields.Count -eq 0) {
    throw "The field contract '$resolvedContract' contains no retained fields."
}

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $inputItem = Get-Item -LiteralPath $resolvedInput
    $OutputPath = Join-Path $inputItem.DirectoryName "$($inputItem.BaseName)_waf_triage_minimal.csv"
}

$outputFullPath = [System.IO.Path]::GetFullPath($OutputPath)
if ((Test-Path -LiteralPath $outputFullPath) -and -not $Force) {
    throw "Output file already exists: '$outputFullPath'. Use -Force to overwrite it."
}

$rows = @(Import-Csv -LiteralPath $resolvedInput -Delimiter $Delimiter -Encoding utf8)
if ($rows.Count -eq 0) {
    throw "Input CSV '$resolvedInput' contains no data rows."
}

$inputHeaders = @($rows[0].PSObject.Properties.Name)

foreach ($requiredField in @($contract.requiredFields)) {
    if ($inputHeaders -notcontains [string]$requiredField) {
        throw "Input CSV is missing required field '$requiredField'."
    }
}

foreach ($anyOfGroup in @($contract.requiredAnyOf)) {
    $alternatives = @($anyOfGroup)
    $found = @($alternatives | Where-Object { $inputHeaders -contains [string]$_ })
    if ($found.Count -eq 0) {
        throw "Input CSV must contain at least one of: $($alternatives -join ', ')."
    }
}

$projectedRows = [System.Collections.Generic.List[object]]::new()
$filteredOut = 0

foreach ($row in $rows) {
    if (($inputHeaders -contains 'Category') -and
        -not [string]::IsNullOrWhiteSpace([string]$row.Category) -and
        [string]$row.Category -ne [string]$contract.filters.Category) {
        $filteredOut++
        continue
    }

    if (($inputHeaders -contains 'ruleSetType_s') -and
        -not [string]::IsNullOrWhiteSpace([string]$row.ruleSetType_s) -and
        [string]$row.ruleSetType_s -ne [string]$contract.filters.ruleSetType_s) {
        $filteredOut++
        continue
    }

    if (($inputHeaders -contains 'ruleSetVersion_s') -and
        -not [string]::IsNullOrWhiteSpace([string]$row.ruleSetVersion_s) -and
        [string]$row.ruleSetVersion_s -ne [string]$contract.filters.ruleSetVersion_s) {
        $filteredOut++
        continue
    }

    $ruleId = [string]$row.ruleId_s
    if ($ruleId -notmatch ('^' + [regex]::Escape([string]$contract.filters.ruleIdPrefix) + '\d+$')) {
        $filteredOut++
        continue
    }

    if (Test-LooksLikeRawIp -Value ([string]$row.clientIp_s)) {
        throw 'Input contains a value in clientIp_s that looks like a raw IP address. Anonymize the export before using this script.'
    }

    $projected = [ordered]@{}
    foreach ($field in $retainedFields) {
        $property = $row.PSObject.Properties[$field]
        $projected[$field] = if ($null -eq $property -or $null -eq $property.Value) { '' } else { [string]$property.Value }
    }

    $projectedRows.Add([pscustomobject]$projected)
}

if ($projectedRows.Count -eq 0) {
    throw 'No OWASP CRS 3.2 rows with rule IDs beginning with 9 remained after filtering.'
}

$outputDirectory = Split-Path -Parent $outputFullPath
if (-not [string]::IsNullOrWhiteSpace($outputDirectory)) {
    New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
}

$projectedRows |
    Export-Csv -LiteralPath $outputFullPath -Delimiter $Delimiter -NoTypeInformation -UseQuotes AsNeeded -Encoding utf8BOM

$inputBytes = (Get-Item -LiteralPath $resolvedInput).Length
$outputBytes = (Get-Item -LiteralPath $outputFullPath).Length
$reductionPercent = if ($inputBytes -gt 0) {
    [math]::Round((1 - ($outputBytes / $inputBytes)) * 100, 1)
} else {
    0
}

[pscustomobject]@{
    InputPath = $resolvedInput
    OutputPath = $outputFullPath
    InputRows = $rows.Count
    OutputRows = $projectedRows.Count
    FilteredOutRows = $filteredOut
    InputColumns = $inputHeaders.Count
    OutputColumns = $retainedFields.Count
    InputBytes = $inputBytes
    OutputBytes = $outputBytes
    ReductionPercent = $reductionPercent
    RetainedFields = $retainedFields -join ', '
}
