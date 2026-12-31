#Requires -Version 7.0
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$n8nKeySecure = Read-Host `
    'Enter the EXISTING n8n encryption key' `
    -AsSecureString

$postgresPasswordSecure = Read-Host `
    'Enter a NEW PostgreSQL administrator password' `
    -AsSecureString

$wafTriagePasswordSecure = Read-Host `
    'Enter a NEW password for the dedicated waf_triage database user' `
    -AsSecureString

$dockerTokenSecure = Read-Host `
    'Enter Docker Hub access token' `
    -AsSecureString

$env:N8N_DOCKERHUB_USERNAME = Read-Host 'Docker Hub username'

$env:N8N_DOCKERHUB_ACCESS_TOKEN = [System.Net.NetworkCredential]::new(
    '',
    $dockerTokenSecure
).Password

$env:N8N_ENCRYPTION_KEY = [System.Net.NetworkCredential]::new(
    '',
    $n8nKeySecure
).Password

$env:N8N_POSTGRES_ADMIN_PASSWORD = [System.Net.NetworkCredential]::new(
    '',
    $postgresPasswordSecure
).Password

$env:WAF_TRIAGE_DB_PASSWORD = [System.Net.NetworkCredential]::new(
    '',
    $wafTriagePasswordSecure
).Password

if ($env:N8N_ENCRYPTION_KEY.Length -lt 32) {
    throw 'The n8n encryption key must contain at least 32 characters.'
}

if ($env:N8N_POSTGRES_ADMIN_PASSWORD.Length -lt 16) {
    throw 'The PostgreSQL administrator password must contain at least 16 characters.'
}

if ($env:WAF_TRIAGE_DB_PASSWORD.Length -lt 16) {
    throw 'The WAF triage database password must contain at least 16 characters.'
}

[PSCustomObject]@{
    N8nEncryptionKeySet = $true
    EncryptionKeyLength = $env:N8N_ENCRYPTION_KEY.Length
    PostgresPasswordSet = $true
    PostgresPasswordLength = $env:N8N_POSTGRES_ADMIN_PASSWORD.Length
    WafTriagePasswordSet = $true
    WafTriagePasswordLength = $env:WAF_TRIAGE_DB_PASSWORD.Length
    DockerHubUsernameSet = $true
    DockerHubAccessTokenSet = $true
}

Remove-Variable n8nKeySecure, postgresPasswordSecure, wafTriagePasswordSecure, dockerTokenSecure
