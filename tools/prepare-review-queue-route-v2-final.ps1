#Requires -Version 7.0
<#
.SYNOPSIS
Generates and finalizes the WF-03 review-queue runtime workflow.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string]$SourcePath = $(Join-Path $PSScriptRoot '../n8n/workflows/03-review-queue.json'),

    [Parameter()]
    [string]$OutputPath = $(Join-Path $PSScriptRoot '../n8n/workflows/03-review-queue-v2.runtime.json')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$generatorPath = Join-Path $PSScriptRoot 'prepare-review-queue-route-v2.ps1'
$interactionFinalizerPath = Join-Path $PSScriptRoot 'finalize-review-queue-css-feedback.ps1'
$postSmokeFinalizerPath = Join-Path $PSScriptRoot 'finalize-review-queue-post-smoke.ps1'
$multilineCommentFinalizerPath = Join-Path $PSScriptRoot 'finalize-review-queue-multiline-comments.ps1'
$fullCommentPreviewFinalizerPath = Join-Path $PSScriptRoot 'finalize-review-queue-full-comment-preview.ps1'
$bottomApplyFinalizerPath = Join-Path $PSScriptRoot 'finalize-review-queue-bottom-apply.ps1'
$uriWrappingFinalizerPath = Join-Path $PSScriptRoot 'finalize-review-queue-uri-wrapping.ps1'

foreach ($requiredPath in @(
    $generatorPath,
    $interactionFinalizerPath,
    $postSmokeFinalizerPath,
    $multilineCommentFinalizerPath,
    $fullCommentPreviewFinalizerPath,
    $bottomApplyFinalizerPath,
    $uriWrappingFinalizerPath
)) {
    if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
        throw "Required WF-03 preparation script was not found at '$requiredPath'."
    }
}

& $generatorPath -SourcePath $SourcePath -OutputPath $OutputPath
& $interactionFinalizerPath -RuntimePath $OutputPath
& $postSmokeFinalizerPath -RuntimePath $OutputPath
& $multilineCommentFinalizerPath -RuntimePath $OutputPath
& $fullCommentPreviewFinalizerPath -RuntimePath $OutputPath
& $bottomApplyFinalizerPath -RuntimePath $OutputPath
& $uriWrappingFinalizerPath -RuntimePath $OutputPath
