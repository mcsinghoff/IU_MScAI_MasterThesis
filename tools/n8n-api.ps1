#Requires -Version 7.0
<#
.SYNOPSIS
Controlled n8n API facade for the thesis project.

.DESCRIPTION
Dispatches established WF-00/WF-01/WF-02 API actions to the preserved core
implementation, handles WF-03 review queue, WF-04 validated memory, WF-05
static context, WF-06 experiment batching, WF-07 paired evaluation, WF-08
exclusion-recommendation evaluation, and WF-09 frozen RQ2 batching through
dedicated constrained implementations. No generic workflow-write action exists.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter()]
    [ValidateSet(
        'TestConnection',                    # General - verify connectivity/authentication to the configured n8n instance.
        'ListWorkflows',                    # General - list workflows visible through the n8n Public API.
        'GetWorkflow',                      # General - retrieve one workflow by ID for inspection/diagnostics.
        'ListExecutions',                   # General - list n8n executions for operational troubleshooting.
        'GetExecution',                     # General - retrieve one execution by ID, including diagnostic details.
        'ListCredentials',                  # General - list credential metadata (never credential secrets) for name/type resolution.
        'SyncHealthCheck',                  # WF-00 - create/update the basic n8n/PostgreSQL health-check workflow.
        'SyncImportWafEvents',              # WF-01 - create/update WAF-event ingestion and normalization.
        'SyncTriageOneEvent',               # WF-02 - create/update single-event LLM triage/classification.
        'ValidateReviewQueue',              # WF-03 - validate the analyst review-queue workflow locally without writing to n8n.
        'SyncReviewQueue',                  # WF-03 - create/update the analyst review and correction workflow.
        'ValidateMemory',                   # WF-04 - validate the analyst-validated persistent-memory workflow locally.
        'SyncMemory',                       # WF-04 - create/update validated-memory persistence and retrieval.
        'ValidateStaticContext',            # WF-05 - validate static application/organizational context workflow locally.
        'SyncStaticContext',                # WF-05 - create/update static-context ingestion/retrieval.
        'ValidateExperimentBatch',          # WF-06 - validate paired baseline/treatment batch orchestration locally.
        'SyncExperimentBatch',              # WF-06 - create/update experiment-batch execution for memory-disabled/enabled conditions.
        'ValidateEvaluation',               # WF-07 - validate paired classification evaluation/export workflow locally.
        'InspectEvaluation',                # WF-07 - compare the deployed evaluation workflow with the repository definition.
        'SyncEvaluation',                   # WF-07 - create/update paired evaluation, metrics, statistics, and export workflow.
        'ValidateExclusionRecommendation',  # WF-08 - validate exclusion generation/review/RQ2 workflow and safety constraints locally.
        'InspectExclusionRecommendation',   # WF-08 - compare deployed WF-08 with the repository definition without writing.
        'SyncExclusionRecommendation',      # WF-08 - create/update only the inactive exclusion-recommendation workflow.
        'RecreateExclusionRecommendation',  # WF-08 - safely delete/recreate only inactive WF-08 with a fresh n8n workflow identity.
        'ValidateRq2Batch',                 # WF-09 - validate frozen 486-event RQ2 batch orchestration locally.
        'InspectRq2Batch',                  # WF-09 - compare deployed WF-09 with the repository definition without writing.
        'SyncRq2Batch'                      # WF-09 - create/update only the inactive resumable RQ2 batch workflow.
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
    [string]$ExecutionId,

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

if ($Action -eq 'GetExecution') {
    if ([string]::IsNullOrWhiteSpace($ExecutionId)) {
        throw '-ExecutionId is required for GetExecution.'
    }

    $executionScript = Join-Path $PSScriptRoot 'n8n-api-execution.ps1'
    if (-not (Test-Path -LiteralPath $executionScript -PathType Leaf)) {
        throw "n8n execution diagnostic helper was not found at '$executionScript'."
    }

    $executionParameters = @{ ExecutionId = $ExecutionId }
    foreach ($name in @(
        'ResourceGroupName',
        'ContainerAppName',
        'BaseUrl',
        'ApiKey',
        'KeyVaultName',
        'ApiKeySecretName'
    )) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $executionParameters[$name] = $PSBoundParameters[$name]
        }
    }

    & $executionScript @executionParameters
    return
}

if ($Action -in @('ValidateReviewQueue', 'SyncReviewQueue')) {
    $reviewScript = Join-Path $PSScriptRoot 'n8n-api-review-queue.ps1'
    if (-not (Test-Path -LiteralPath $reviewScript -PathType Leaf)) {
        throw "WF-03 API helper was not found at '$reviewScript'."
    }

    $reviewParameters = @{}
    foreach ($name in @(
        'ResourceGroupName',
        'ContainerAppName',
        'BaseUrl',
        'ApiKey',
        'KeyVaultName',
        'ApiKeySecretName',
        'PostgresCredentialName',
        'HttpBasicAuthCredentialName',
        'Limit'
    )) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $reviewParameters[$name] = $PSBoundParameters[$name]
        }
    }

    if ($Action -eq 'ValidateReviewQueue') {
        $reviewParameters['ValidateOnly'] = $true
    }

    & $reviewScript @reviewParameters
    return
}

if ($Action -in @('ValidateMemory', 'SyncMemory')) {
    $memoryScript = Join-Path $PSScriptRoot 'n8n-api-validated-memory.ps1'
    if (-not (Test-Path -LiteralPath $memoryScript -PathType Leaf)) {
        throw "WF-04 API helper was not found at '$memoryScript'."
    }

    $memoryParameters = @{}
    foreach ($name in @(
        'ResourceGroupName',
        'ContainerAppName',
        'BaseUrl',
        'ApiKey',
        'KeyVaultName',
        'ApiKeySecretName',
        'PostgresCredentialName',
        'Limit'
    )) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $memoryParameters[$name] = $PSBoundParameters[$name]
        }
    }

    if ($Action -eq 'ValidateMemory') {
        $memoryParameters['ValidateOnly'] = $true
    }

    & $memoryScript @memoryParameters
    return
}

if ($Action -in @('ValidateStaticContext', 'SyncStaticContext')) {
    $contextScript = Join-Path $PSScriptRoot 'n8n-api-static-context.ps1'
    if (-not (Test-Path -LiteralPath $contextScript -PathType Leaf)) {
        throw "WF-05 API helper was not found at '$contextScript'."
    }

    $contextParameters = @{}
    foreach ($name in @(
        'ResourceGroupName',
        'ContainerAppName',
        'BaseUrl',
        'ApiKey',
        'KeyVaultName',
        'ApiKeySecretName',
        'PostgresCredentialName',
        'Limit'
    )) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $contextParameters[$name] = $PSBoundParameters[$name]
        }
    }

    if ($Action -eq 'ValidateStaticContext') {
        $contextParameters['ValidateOnly'] = $true
    }

    & $contextScript @contextParameters
    return
}

if ($Action -in @('ValidateExperimentBatch', 'SyncExperimentBatch')) {
    $batchScript = Join-Path $PSScriptRoot 'n8n-api-experiment-batch.ps1'
    if (-not (Test-Path -LiteralPath $batchScript -PathType Leaf)) {
        throw "WF-06 API helper was not found at '$batchScript'."
    }

    $batchParameters = @{ Action = $Action }
    foreach ($name in @(
        'ResourceGroupName',
        'ContainerAppName',
        'BaseUrl',
        'ApiKey',
        'KeyVaultName',
        'ApiKeySecretName',
        'PostgresCredentialName',
        'Limit'
    )) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $batchParameters[$name] = $PSBoundParameters[$name]
        }
    }
    if ($PSBoundParameters.ContainsKey('OpenAICredentialName')) {
        $batchParameters['OpenAiCredentialName'] = $OpenAICredentialName
    }

    & $batchScript @batchParameters
    return
}

if ($Action -in @('ValidateEvaluation', 'InspectEvaluation', 'SyncEvaluation')) {
    $evaluationScript = Join-Path $PSScriptRoot 'n8n-api-evaluation.ps1'
    if (-not (Test-Path -LiteralPath $evaluationScript -PathType Leaf)) {
        throw "WF-07 API helper was not found at '$evaluationScript'."
    }

    $evaluationParameters = @{ Action = $Action }
    foreach ($name in @(
        'ResourceGroupName',
        'ContainerAppName',
        'BaseUrl',
        'ApiKey',
        'KeyVaultName',
        'ApiKeySecretName',
        'PostgresCredentialName',
        'Limit'
    )) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $evaluationParameters[$name] = $PSBoundParameters[$name]
        }
    }

    & $evaluationScript @evaluationParameters
    return
}

if ($Action -in @(
    'ValidateExclusionRecommendation',
    'InspectExclusionRecommendation',
    'SyncExclusionRecommendation',
    'RecreateExclusionRecommendation'
)) {
    $exclusionScript = Join-Path $PSScriptRoot 'n8n-api-exclusion-recommendation.ps1'
    if (-not (Test-Path -LiteralPath $exclusionScript -PathType Leaf)) {
        throw "WF-08 API helper was not found at '$exclusionScript'."
    }

    $exclusionParameters = @{ Action = $Action }
    foreach ($name in @(
        'ResourceGroupName',
        'ContainerAppName',
        'BaseUrl',
        'ApiKey',
        'KeyVaultName',
        'ApiKeySecretName',
        'PostgresCredentialName',
        'OpenAICredentialName',
        'HttpBasicAuthCredentialName',
        'Limit'
    )) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $exclusionParameters[$name] = $PSBoundParameters[$name]
        }
    }
    if ($WhatIfPreference) {
        $exclusionParameters['WhatIf'] = $true
    }

    & $exclusionScript @exclusionParameters
    return
}

if ($Action -in @('ValidateRq2Batch', 'InspectRq2Batch', 'SyncRq2Batch')) {
    $rq2BatchScript = Join-Path $PSScriptRoot 'n8n-api-rq2-batch.ps1'
    if (-not (Test-Path -LiteralPath $rq2BatchScript -PathType Leaf)) {
        throw "WF-09 API helper was not found at '$rq2BatchScript'."
    }

    $rq2BatchParameters = @{ Action = $Action }
    foreach ($name in @(
        'ResourceGroupName',
        'ContainerAppName',
        'BaseUrl',
        'ApiKey',
        'KeyVaultName',
        'ApiKeySecretName',
        'PostgresCredentialName',
        'Limit'
    )) {
        if ($PSBoundParameters.ContainsKey($name)) {
            $rq2BatchParameters[$name] = $PSBoundParameters[$name]
        }
    }
    if ($WhatIfPreference) {
        $rq2BatchParameters['WhatIf'] = $true
    }

    & $rq2BatchScript @rq2BatchParameters
    return
}

$coreScript = Join-Path $PSScriptRoot 'n8n-api-core.ps1'
if (-not (Test-Path -LiteralPath $coreScript -PathType Leaf)) {
    throw "Core n8n API helper was not found at '$coreScript'."
}

$coreParameters = @{ Action = $Action }
foreach ($name in @(
    'ResourceGroupName',
    'ContainerAppName',
    'BaseUrl',
    'ApiKey',
    'KeyVaultName',
    'ApiKeySecretName',
    'WorkflowId',
    'PostgresCredentialName',
    'OpenAICredentialName',
    'Limit'
)) {
    if ($PSBoundParameters.ContainsKey($name)) {
        $coreParameters[$name] = $PSBoundParameters[$name]
    }
}

& $coreScript @coreParameters
