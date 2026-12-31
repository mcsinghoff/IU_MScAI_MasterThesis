#Requires -Version 7.0
[CmdletBinding()]
param(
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
        if ([string]::IsNullOrWhiteSpace($env:N8N_API_KEY_SECRET_NAME)) { 'n8n-api-key' }
        else { $env:N8N_API_KEY_SECRET_NAME }
    ),

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$PostgresCredentialName = 'Postgres - WAF Triage',

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$HttpBasicAuthCredentialName = 'HTTP Basic Auth - waf_triage_agent',

    [Parameter()]
    [ValidateRange(1,250)]
    [int]$Limit = 100,

    [Parameter()]
    [switch]$ValidateOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$implementation = Join-Path $PSScriptRoot 'n8n-api-review-queue-v3.ps1'
if (-not (Test-Path -LiteralPath $implementation -PathType Leaf)) {
    throw "WF-03 implementation script was not found at '$implementation'."
}

$arguments = @{
    ResourceGroupName = $ResourceGroupName
    ContainerAppName = $ContainerAppName
    BaseUrl = $BaseUrl
    ApiKey = $ApiKey
    KeyVaultName = $KeyVaultName
    ApiKeySecretName = $ApiKeySecretName
    PostgresCredentialName = $PostgresCredentialName
    HttpBasicAuthCredentialName = $HttpBasicAuthCredentialName
    Limit = $Limit
}
if ($ValidateOnly) { $arguments.ValidateOnly = $true }

& $implementation @arguments
