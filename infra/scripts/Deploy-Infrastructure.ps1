#Requires -Version 7.0
<#
.SYNOPSIS
Deploys or validates the n8n Azure infrastructure.

.DESCRIPTION
Runs a resource-group-scoped Bicep deployment. The target resource group must
already exist because Azure Resource Manager cannot run a resource-group-scoped
What-If against a resource group that does not exist.

The n8n encryption key, PostgreSQL administrator password, and dedicated WAF
triage database password are read from process environment variables and passed
to Azure as secure Bicep parameters.

Use -WhatIf to execute Azure Resource Manager What-If without changing Azure.

.PARAMETER ResourceGroupName
Target Azure resource group.

.PARAMETER ResourceGroupLocation
Location to use in the prerequisite command shown when the target resource group
has not been created yet. Resource group location stores deployment metadata and
does not restrict individual resource locations.

.PARAMETER ParameterFile
Path to the Bicep parameter file.

.PARAMETER ValidateOnly
Runs ARM validation and does not deploy resources.

.EXAMPLE
az group create --name N8N_INFRASTRUCTURE --location northeurope
$env:N8N_ENCRYPTION_KEY = '<existing-key>'
$env:N8N_POSTGRES_ADMIN_PASSWORD = '<new-strong-password>'
$env:WAF_TRIAGE_DB_PASSWORD = '<new-strong-password>'
./scripts/Deploy-Infrastructure.ps1 -WhatIf

.EXAMPLE
./scripts/Deploy-Infrastructure.ps1
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ResourceGroupName = 'N8N_INFRASTRUCTURE',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ResourceGroupLocation = 'northeurope',

    [Parameter()]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$ParameterFile = (
        Join-Path $PSScriptRoot '../infrastructure/parameters/infrastructure.bicepparam'
    ),

    [Parameter()]
    [switch]$ValidateOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw 'Azure CLI (az) was not found. Install it before running this script.'
}

& az account show --only-show-errors --output none
if ($LASTEXITCODE -ne 0) {
    throw 'Azure CLI is not signed in. Run az login and select the intended subscription.'
}

$resourceGroupExists = (& az group exists `
    --name $ResourceGroupName `
    --only-show-errors `
    --output tsv).Trim()

if ($LASTEXITCODE -ne 0) {
    throw "Could not determine whether resource group '$ResourceGroupName' exists."
}

if ($resourceGroupExists -ne 'true') {
    throw @"
Resource group '$ResourceGroupName' does not exist.

This deployment is resource-group-scoped, so Azure What-If and validation require
the resource group to exist first. Creating an empty resource group does not incur
an Azure resource charge.

Create it once with:

az group create --name '$ResourceGroupName' --location '$ResourceGroupLocation'

Then rerun this script.
"@
}

$encryptionKey = $env:N8N_ENCRYPTION_KEY
$postgresPassword = $env:N8N_POSTGRES_ADMIN_PASSWORD
$wafTriagePassword = $env:WAF_TRIAGE_DB_PASSWORD

if ([string]::IsNullOrWhiteSpace($encryptionKey)) {
    throw @'
N8N_ENCRYPTION_KEY is not set in the current process.
Set it to the existing n8n encryption key before validation or deployment.
'@
}

if ($encryptionKey.Length -lt 32) {
    throw 'N8N_ENCRYPTION_KEY must contain at least 32 characters.'
}

if ([string]::IsNullOrWhiteSpace($postgresPassword)) {
    throw @'
N8N_POSTGRES_ADMIN_PASSWORD is not set in the current process.
Set it to a strong password containing at least 16 characters.
'@
}

if ($postgresPassword.Length -lt 16) {
    throw 'N8N_POSTGRES_ADMIN_PASSWORD must contain at least 16 characters.'
}

if ([string]::IsNullOrWhiteSpace($wafTriagePassword)) {
    throw @'
WAF_TRIAGE_DB_PASSWORD is not set in the current process.
Set it to a strong password containing at least 16 characters.
'@
}

if ($wafTriagePassword.Length -lt 16) {
    throw 'WAF_TRIAGE_DB_PASSWORD must contain at least 16 characters.'
}

$templateFile = Join-Path $PSScriptRoot '../infrastructure/main.bicep'
$resolvedTemplateFile = (Resolve-Path -LiteralPath $templateFile).Path
$resolvedParameterFile = (Resolve-Path -LiteralPath $ParameterFile).Path
$deploymentName = 'n8n-{0}' -f (Get-Date -Format 'yyyyMMdd-HHmmss')

$commonArguments = @(
    '--resource-group', $ResourceGroupName
    '--name', $deploymentName
    '--template-file', $resolvedTemplateFile
    '--parameters', $resolvedParameterFile
    '--parameters', "n8nEncryptionKey=$encryptionKey"
    '--parameters', "postgresAdminPassword=$postgresPassword"
    '--parameters', "wafTriageDatabasePassword=$wafTriagePassword"
)

if ($ValidateOnly) {
    Write-Host "Validating deployment in resource group '$ResourceGroupName'..."
    & az deployment group validate @commonArguments --output table
    if ($LASTEXITCODE -ne 0) {
        throw "Azure validation failed with exit code $LASTEXITCODE."
    }
    return
}

if ($WhatIfPreference) {
    Write-Host "Running Azure What-If for resource group '$ResourceGroupName'..."
    & az deployment group what-if @commonArguments --result-format FullResourcePayloads
    if ($LASTEXITCODE -ne 0) {
        throw "Azure What-If failed with exit code $LASTEXITCODE."
    }
    return
}

if ($PSCmdlet.ShouldProcess($ResourceGroupName, 'Deploy n8n Azure infrastructure')) {
    & az deployment group create @commonArguments --output json
    if ($LASTEXITCODE -ne 0) {
        throw "Azure deployment failed with exit code $LASTEXITCODE."
    }
}
