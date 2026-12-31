#Requires -Version 7.0
<#
.SYNOPSIS
Generates the user-facing WF-06 Run Manager runtime definition with convenience UX fields.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$SourcePath = $(Join-Path $PSScriptRoot '../n8n/workflows/06-experiment-run-manager.json'),

    [Parameter()]
    [string]$OutputPath = $(Join-Path $PSScriptRoot '../n8n/workflows/06-experiment-run-manager.runtime.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-OneNode {
    param([Parameter(Mandatory)][object]$Workflow,[Parameter(Mandatory)][string]$Name)
    $matches = @($Workflow.nodes | Where-Object { $_.name -eq $Name })
    if ($matches.Count -ne 1) { throw "Expected exactly one Run Manager node '$Name'; found $($matches.Count)." }
    return $matches[0]
}

function Replace-ExactlyOnce {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$OldValue,
        [Parameter(Mandatory)][string]$NewValue,
        [Parameter(Mandatory)][string]$Label
    )
    $count = ([regex]::Matches($Text, [regex]::Escape($OldValue))).Count
    if ($count -ne 1) { throw "Expected exactly one '$Label' occurrence, found $count." }
    return $Text.Replace($OldValue, $NewValue)
}

if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) {
    throw "Run Manager source workflow was not found at '$SourcePath'."
}

$workflow = Get-Content -LiteralPath $SourcePath -Raw | ConvertFrom-Json -Depth 100
$form = Get-OneNode -Workflow $workflow -Name 'Experiment Run Form'
$normalize = Get-OneNode -Workflow $workflow -Name 'Normalize Run Request'

$fields = @($form.parameters.formFields.values)
$modelIndex = -1
for ($i = 0; $i -lt $fields.Count; $i++) {
    if ($fields[$i].fieldName -eq 'modelName') { $modelIndex = $i; break }
}
if ($modelIndex -lt 0) { throw 'Run Manager form has no modelName field to replace.' }

$modelPreset = [pscustomobject]@{
    fieldLabel = 'Model preset (new baseline or standalone online-adaptive run)'
    fieldName = 'modelPreset'
    fieldType = 'dropdown'
    fieldOptions = [pscustomobject]@{
        values = @(
            [pscustomobject]@{ option = 'gpt-5.4' },
            [pscustomobject]@{ option = 'gpt-5.5' },
            [pscustomobject]@{ option = 'gpt-5.6-terra' },
            [pscustomobject]@{ option = 'CUSTOM' }
        )
    }
    defaultValue = 'gpt-5.6-terra'
    requiredField = $false
}
$customModel = [pscustomobject]@{
    fieldLabel = 'Custom model name (only when Model preset = CUSTOM)'
    fieldName = 'customModelName'
    fieldType = 'text'
    requiredField = $false
    placeholder = 'e.g. gpt-5.x-custom'
}

$newFields = @()
if ($modelIndex -gt 0) { $newFields += $fields[0..($modelIndex - 1)] }
$newFields += $modelPreset
$newFields += $customModel
if ($modelIndex -lt ($fields.Count - 1)) { $newFields += $fields[($modelIndex + 1)..($fields.Count - 1)] }

foreach ($field in $newFields) {
    if ($field.fieldName -eq 'eventFrom') {
        if ($null -eq $field.PSObject.Properties['placeholder']) { $field | Add-Member -NotePropertyName placeholder -NotePropertyValue 'e.g. 2026-06-01T00:00:00Z' }
        else { $field.placeholder = 'e.g. 2026-06-01T00:00:00Z' }
    }
    elseif ($field.fieldName -eq 'eventUntil') {
        if ($null -eq $field.PSObject.Properties['placeholder']) { $field | Add-Member -NotePropertyName placeholder -NotePropertyValue 'e.g. 2026-07-01T00:00:00Z' }
        else { $field.placeholder = 'e.g. 2026-07-01T00:00:00Z' }
    }
}
$form.parameters.formFields.values = $newFields

$oldModelLine = 'const modelName = text(input.modelName);'
$newModelBlock = @'
const directModelName = text(input.modelName);
const modelPreset = text(input.modelPreset || 'gpt-5.6-terra');
const customModelName = text(input.customModelName);
const allowedModelPresets = ['gpt-5.4', 'gpt-5.5', 'gpt-5.6-terra', 'CUSTOM'];
if (modelPreset && !allowedModelPresets.includes(modelPreset)) {
  throw new Error(`WF-06 run management input validation failed: modelPreset must be one of ${allowedModelPresets.join(', ')}.`);
}
const selectedModelName = directModelName || (modelPreset === 'CUSTOM' ? customModelName : modelPreset);
const needsDirectModel = action === 'CREATE_BASELINE' || (action === 'CREATE_ONLINE_ADAPTIVE' && sourceExperimentRunId === null);
const modelName = needsDirectModel ? selectedModelName : '';
if (needsDirectModel && !modelName) {
  throw new Error('WF-06 run management input validation failed: select a model preset or enter a custom model name.');
}
'@
$normalize.parameters.jsCode = Replace-ExactlyOnce -Text ([string]$normalize.parameters.jsCode) -OldValue $oldModelLine -NewValue $newModelBlock.TrimEnd() -Label 'model-name normalization'

$workflow | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $OutputPath -Encoding utf8NoBOM

Write-Host 'Run Manager UX runtime generated:' -ForegroundColor Green
Write-Host "  $OutputPath"
Write-Host 'Model presets: gpt-5.4, gpt-5.5, gpt-5.6-terra, CUSTOM'
Write-Host 'ISO placeholders: Event from/until examples restored'
