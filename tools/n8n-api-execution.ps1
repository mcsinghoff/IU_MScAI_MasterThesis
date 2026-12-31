#Requires -Version 7.0
<#
.SYNOPSIS
Read-only diagnostic helper for one n8n execution.

.DESCRIPTION
Retrieves one execution with includeData=true and returns only compact failure
metadata. It does not print the API key and deliberately avoids dumping complete
execution input/output payloads.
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

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ExecutionId
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-OptionalProperty {
    param(
        [AllowNull()][object]$Object,
        [Parameter(Mandatory)][string]$Name
    )

    if ($null -eq $Object) {
        return $null
    }

    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) {
        return $null
    }

    return $property.Value
}

function Invoke-AzText {
    param([Parameter(Mandatory)][string[]]$Arguments)
    if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
        throw 'Azure CLI (az) was not found.'
    }
    $result = & az @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Azure CLI command failed. $(($result | Out-String).Trim())"
    }
    return (($result | Out-String).Trim())
}

function Resolve-N8nBaseUrl {
    if (-not [string]::IsNullOrWhiteSpace($BaseUrl)) {
        return $BaseUrl.TrimEnd('/')
    }
    $fqdn = Invoke-AzText -Arguments @(
        'containerapp','show',
        '--resource-group',$ResourceGroupName,
        '--name',$ContainerAppName,
        '--query','properties.configuration.ingress.fqdn',
        '--output','tsv',
        '--only-show-errors'
    )
    if ([string]::IsNullOrWhiteSpace($fqdn)) {
        throw "Could not resolve the n8n FQDN from Container App '$ContainerAppName'."
    }
    return "https://$fqdn"
}

function Resolve-N8nApiKey {
    if (-not [string]::IsNullOrWhiteSpace($ApiKey)) {
        return $ApiKey
    }

    $vault = $KeyVaultName
    if ([string]::IsNullOrWhiteSpace($vault)) {
        $vault = Invoke-AzText -Arguments @(
            'keyvault','list',
            '--resource-group',$ResourceGroupName,
            '--query','[0].name',
            '--output','tsv',
            '--only-show-errors'
        )
    }
    if ([string]::IsNullOrWhiteSpace($vault)) {
        throw "No Key Vault was found in resource group '$ResourceGroupName'."
    }

    $secret = Invoke-AzText -Arguments @(
        'keyvault','secret','show',
        '--vault-name',$vault,
        '--name',$ApiKeySecretName,
        '--query','value',
        '--output','tsv',
        '--only-show-errors'
    )
    if ([string]::IsNullOrWhiteSpace($secret)) {
        throw "The n8n API key secret '$ApiKeySecretName' is empty."
    }
    return $secret
}

$resolvedBaseUrl = Resolve-N8nBaseUrl
$resolvedApiKey = Resolve-N8nApiKey
$uri = '{0}/api/v1/executions/{1}?includeData=true' -f $resolvedBaseUrl, [uri]::EscapeDataString($ExecutionId)
$headers = @{
    'X-N8N-API-KEY' = $resolvedApiKey
    'Accept' = 'application/json'
}

try {
    $execution = Invoke-RestMethod -Uri $uri -Method GET -Headers $headers
}
catch {
    $statusCode = $null
    if ($null -ne $_.Exception.Response) {
        try { $statusCode = [int]$_.Exception.Response.StatusCode } catch {}
    }

    $detail = $null
    if ($_.ErrorDetails -and -not [string]::IsNullOrWhiteSpace([string]$_.ErrorDetails.Message)) {
        $detail = [string]$_.ErrorDetails.Message
    }
    elseif ($_.Exception.Response -and $_.Exception.Response.Content) {
        try {
            $detail = $_.Exception.Response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        }
        catch { }
    }

    if (-not [string]::IsNullOrWhiteSpace($detail)) {
        if (-not [string]::IsNullOrWhiteSpace($resolvedApiKey)) {
            $detail = $detail.Replace($resolvedApiKey, '[REDACTED_API_KEY]')
        }
        if ($detail.Length -gt 2000) {
            $detail = $detail.Substring(0, 2000) + '...[truncated]'
        }
        $statusLabel = if ($null -ne $statusCode) { [string]$statusCode } else { 'network/timeout' }
        throw "n8n API request failed with HTTP $statusLabel for execution '$ExecutionId'. Response: $detail"
    }

    if ($null -ne $statusCode) {
        throw "n8n API request failed with HTTP $statusCode for execution '$ExecutionId'."
    }
    throw "n8n API request failed for execution '$ExecutionId': $($_.Exception.Message)"
}

$data = Get-OptionalProperty -Object $execution -Name 'data'
$resultData = Get-OptionalProperty -Object $data -Name 'resultData'
$errorObject = Get-OptionalProperty -Object $resultData -Name 'error'
$lastNodeExecuted = Get-OptionalProperty -Object $resultData -Name 'lastNodeExecuted'
$errorNodeObject = Get-OptionalProperty -Object $errorObject -Name 'node'

$errorNode = Get-OptionalProperty -Object $errorNodeObject -Name 'name'
$errorMessage = Get-OptionalProperty -Object $errorObject -Name 'message'
$errorDescription = Get-OptionalProperty -Object $errorObject -Name 'description'
$errorName = Get-OptionalProperty -Object $errorObject -Name 'name'
$errorCause = Get-OptionalProperty -Object $errorObject -Name 'cause'

if ($null -ne $errorCause -and $null -eq $errorDescription) {
    if ($errorCause -is [string]) {
        $errorDescription = $errorCause
    }
    else {
        $causeMessage = Get-OptionalProperty -Object $errorCause -Name 'message'
        if ($null -ne $causeMessage) {
            $errorDescription = $causeMessage
        }
    }
}

[pscustomobject]@{
    ExecutionId = $(
        $value = Get-OptionalProperty -Object $execution -Name 'id'
        if ($null -ne $value) { $value } else { $ExecutionId }
    )
    WorkflowId = Get-OptionalProperty -Object $execution -Name 'workflowId'
    Status = Get-OptionalProperty -Object $execution -Name 'status'
    Mode = Get-OptionalProperty -Object $execution -Name 'mode'
    StartedAt = Get-OptionalProperty -Object $execution -Name 'startedAt'
    StoppedAt = Get-OptionalProperty -Object $execution -Name 'stoppedAt'
    Finished = Get-OptionalProperty -Object $execution -Name 'finished'
    LastNodeExecuted = $lastNodeExecuted
    ErrorNode = $errorNode
    ErrorName = $errorName
    ErrorMessage = $errorMessage
    ErrorDescription = $errorDescription
}
