#Requires -Version 7.0
<#
.SYNOPSIS
Checks candidate Azure regions for the PostgreSQL SKU used by this project.

.DESCRIPTION
Queries the active Azure subscription for Azure Database for PostgreSQL
Flexible Server offerings. A listed SKU is a useful preflight check, but ARM
validation remains the definitive check for subscription-specific restrictions.

.EXAMPLE
./scripts/Test-AzureRegion.ps1

.EXAMPLE
./scripts/Test-AzureRegion.ps1 -Locations northeurope,swedencentral
#>
[CmdletBinding()]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string[]]$Locations = @(
        'northeurope'
        'germanywestcentral'
        'francecentral'
        'swedencentral'
    ),

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$SkuName = 'Standard_B1ms'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw 'Azure CLI (az) was not found. Install it before running this script.'
}

& az account show --only-show-errors --output none
if ($LASTEXITCODE -ne 0) {
    throw 'Azure CLI is not signed in. Run az login and select the subscription.'
}

$results = foreach ($location in $Locations) {
    $json = & az postgres flexible-server list-skus `
        --location $location `
        --only-show-errors `
        --output json
    $exitCode = $LASTEXITCODE

    if ($exitCode -ne 0) {
        [pscustomobject]@{
            Location        = $location
            Sku             = $SkuName
            Listed          = $false
            MatchingRecords = 0
            QuerySucceeded  = $false
        }
        continue
    }

    $skus = @(($json -join [Environment]::NewLine) | ConvertFrom-Json)
    $matches = @($skus | Where-Object { $_.name -eq $SkuName })

    [pscustomobject]@{
        Location        = $location
        Sku             = $SkuName
        Listed          = $matches.Count -gt 0
        MatchingRecords = $matches.Count
        QuerySucceeded  = $true
    }
}

$results | Format-Table -AutoSize

Write-Host ''
Write-Host 'Choose a region where Listed is True, update infrastructure.bicepparam,'
Write-Host 'then run Deploy-Infrastructure.ps1 -ValidateOnly before deployment.'
