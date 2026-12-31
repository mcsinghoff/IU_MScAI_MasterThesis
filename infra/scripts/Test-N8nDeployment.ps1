#Requires -Version 7.0
<#
.SYNOPSIS
Tests the deployed n8n Azure Container App.

.DESCRIPTION
Checks the Container App configuration and sends an HTTPS request to the n8n
health endpoint. When minimum replicas is zero, the request can trigger a cold
start and may take longer than a request to an already running replica.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ResourceGroupName = 'N8N_INFRASTRUCTURE',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ContainerAppName = 'ca-n8n-infrastructure',

    [Parameter()]
    [ValidateRange(30, 600)]
    [int]$TimeoutSeconds = 60
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw 'Azure CLI (az) was not found.'
}

$containerAppJson = & az containerapp show `
    --resource-group $ResourceGroupName `
    --name $ContainerAppName `
    --output json

if ($LASTEXITCODE -ne 0) {
    throw "Could not read Container App '$ContainerAppName'."
}

$containerApp = $containerAppJson | ConvertFrom-Json -Depth 100
$fqdn = $containerApp.properties.configuration.ingress.fqdn
$healthUrl = "https://$fqdn/healthz"

$summary = [pscustomobject]@{
    Name         = $containerApp.name
    Fqdn         = $fqdn
    MinReplicas  = $containerApp.properties.template.scale.minReplicas
    MaxReplicas  = $containerApp.properties.template.scale.maxReplicas
    ActiveMode   = $containerApp.properties.configuration.activeRevisionsMode
    LatestReady  = $containerApp.properties.latestReadyRevisionName
}

$summary | Format-List
Write-Host "Calling $healthUrl (timeout: $TimeoutSeconds seconds)..."

$response = Invoke-WebRequest `
    -Uri $healthUrl `
    -Method Get `
    -TimeoutSec $TimeoutSeconds `
    -MaximumRetryCount 2 `
    -RetryIntervalSec 10

if ($response.StatusCode -ne 200) {
    throw "Health endpoint returned HTTP $($response.StatusCode)."
}

Write-Host 'n8n health endpoint returned HTTP 200.'
