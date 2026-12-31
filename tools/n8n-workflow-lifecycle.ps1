#Requires -Version 7.0
<#
.SYNOPSIS
Publishes/activates or unpublishes/deactivates the publishable thesis n8n workflows in dependency-safe order.

.DESCRIPTION
n8n 2.x calls the production state Publish/Unpublish. The public API historically exposed
the same operation as Activate/Deactivate. This helper supports both vocabularies and
falls back to the compatible alias when an instance does not expose the preferred route.

Manual-only maintenance workflows are intentionally excluded from lifecycle operations:
- 00 - WAF Triage - Health Check
- 05 - WAF Triage - Ingest Static Context

Those workflows use Manual Trigger nodes only and are executed explicitly when needed;
they are not production-trigger workflows and therefore must remain unpublished.

Examples:
  .\tools\n8n-workflow-lifecycle.ps1 -PublishAll -KeyVaultName '<your-key-vault>'
  .\tools\n8n-workflow-lifecycle.ps1 -ActivateAll -KeyVaultName '<your-key-vault>'
  .\tools\n8n-workflow-lifecycle.ps1 -UnpublishAll -KeyVaultName '<your-key-vault>'
  .\tools\n8n-workflow-lifecycle.ps1 -DeactivateAll -KeyVaultName '<your-key-vault>'
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(ParameterSetName='Publish', Mandatory)]
    [switch]$PublishAll,

    [Parameter(ParameterSetName='Activate', Mandatory)]
    [switch]$ActivateAll,

    [Parameter(ParameterSetName='Unpublish', Mandatory)]
    [switch]$UnpublishAll,

    [Parameter(ParameterSetName='Deactivate', Mandatory)]
    [switch]$DeactivateAll,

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
    [ValidateRange(10,250)]
    [int]$Limit = 100
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# These are explicit maintenance workflows. They deliberately contain only Manual Trigger
# nodes and therefore cannot be published/activated as production workflows.
$manualOnlyWorkflows = @(
    '00 - WAF Triage - Health Check',
    '05 - WAF Triage - Ingest Static Context'
)

# Callees must become live before their callers. The reverse order is used when taking
# the stack offline so callers stop before the sub-workflows they depend on.
$publishOrder = @(
    '01 - WAF Triage - Import WAF Events',
    '02 - WAF Triage - Triage One Event',
    '04 - WAF Triage - Create Validated Memory',
    '03 - WAF Triage - Review Queue',
    '06 - WAF Triage - Experiment Batch',
    '06 - WAF Triage - Experiment Run Manager',
    '07 - WAF Triage - Evaluation and Export'
)
$legacyAliases = @{
    '03 - WAF Triage - Review Queue' = @(
        '03Q - WAF Triage - Review Queue Route v2',
        '03Q - WAF Triage - Review Queue'
    )
}

function Invoke-AzText {
    param([Parameter(Mandatory)][string[]]$Arguments)
    if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw 'Azure CLI (az) was not found.' }
    $result = & az @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Azure CLI command failed. $(($result | Out-String).Trim())" }
    return (($result | Out-String).Trim())
}
function Resolve-N8nBaseUrl {
    if (-not [string]::IsNullOrWhiteSpace($BaseUrl)) { return $BaseUrl.TrimEnd('/') }
    $fqdn = Invoke-AzText -Arguments @('containerapp','show','--resource-group',$ResourceGroupName,'--name',$ContainerAppName,'--query','properties.configuration.ingress.fqdn','--output','tsv','--only-show-errors')
    if ([string]::IsNullOrWhiteSpace($fqdn)) { throw "Could not resolve n8n FQDN from '$ContainerAppName'." }
    return "https://$fqdn"
}
function Resolve-N8nApiKey {
    if (-not [string]::IsNullOrWhiteSpace($ApiKey)) { return $ApiKey }
    $vault = $KeyVaultName
    if ([string]::IsNullOrWhiteSpace($vault)) {
        $vault = Invoke-AzText -Arguments @('keyvault','list','--resource-group',$ResourceGroupName,'--query','[0].name','--output','tsv','--only-show-errors')
    }
    if ([string]::IsNullOrWhiteSpace($vault)) { throw "No Key Vault found in '$ResourceGroupName'." }
    $secret = Invoke-AzText -Arguments @('keyvault','secret','show','--vault-name',$vault,'--name',$ApiKeySecretName,'--query','value','--output','tsv','--only-show-errors')
    if ([string]::IsNullOrWhiteSpace($secret)) { throw "n8n API key secret '$ApiKeySecretName' is empty." }
    return $secret
}
function Invoke-N8nRequest {
    param(
        [Parameter(Mandatory)][ValidateSet('GET','POST')][string]$Method,
        [Parameter(Mandatory)][string]$Path,
        [AllowNull()][object]$Body=$null
    )
    $uri = '{0}/api/v1/{1}' -f $script:N8nBaseUrl,$Path.TrimStart('/')
    $headers = @{ 'X-N8N-API-KEY'=$script:N8nApiKey; 'Accept'='application/json' }
    try {
        if ($null -eq $Body) { return Invoke-RestMethod -Uri $uri -Method $Method -Headers $headers }
        return Invoke-RestMethod -Uri $uri -Method $Method -Headers $headers -ContentType 'application/json' -Body ($Body | ConvertTo-Json -Depth 20 -Compress)
    }
    catch {
        $statusCode = $null
        if ($null -ne $_.Exception.Response) { $statusCode = [int]$_.Exception.Response.StatusCode }
        $wrapped = [System.Exception]::new("n8n API request failed for $Method $Path (HTTP $statusCode): $($_.Exception.Message)", $_.Exception)
        $wrapped.Data['StatusCode'] = $statusCode
        throw $wrapped
    }
}
function Resolve-OneWorkflow {
    param([Parameter(Mandatory)][object[]]$Workflows,[Parameter(Mandatory)][string]$CanonicalName)
    $names = @($CanonicalName)
    if ($legacyAliases.ContainsKey($CanonicalName)) { $names += @($legacyAliases[$CanonicalName]) }
    $matches = @($Workflows | Where-Object { $names -contains $_.name })
    if ($matches.Count -ne 1) {
        throw "Expected exactly one n8n workflow for '$CanonicalName'; found $($matches.Count). Matches: $(@($matches.name) -join ', ')"
    }
    return $matches[0]
}
function Invoke-LifecycleAction {
    param(
        [Parameter(Mandatory)][object]$Workflow,
        [Parameter(Mandatory)][string]$PrimaryRoute,
        [Parameter(Mandatory)][string]$FallbackRoute
    )
    $routes = @($PrimaryRoute,$FallbackRoute)
    $lastError = $null
    foreach ($route in $routes) {
        try {
            $body = if ($route -in @('publish','activate')) { @{} } else { $null }
            $result = Invoke-N8nRequest -Method POST -Path "workflows/$($Workflow.id)/$route" -Body $body
            return [pscustomobject]@{
                Name = $Workflow.name
                WorkflowId = $Workflow.id
                Route = $route
                Active = $(if ($null -ne $result -and $null -ne $result.PSObject.Properties['active']) { [bool]$result.active } else { $null })
                Success = $true
            }
        }
        catch {
            $lastError = $_
            $status = $_.Exception.Data['StatusCode']
            if ($route -eq $PrimaryRoute -and $status -in @(404,405)) { continue }
            throw
        }
    }
    throw $lastError
}

$script:N8nBaseUrl = Resolve-N8nBaseUrl
$script:N8nApiKey = Resolve-N8nApiKey
$remoteWorkflows = @((Invoke-N8nRequest -Method GET -Path "workflows?limit=$Limit").data)

$goingLive = $PublishAll -or $ActivateAll
if ($goingLive) {
    $order = @($publishOrder)
}
else {
    $order = @($publishOrder)
    [array]::Reverse($order)
}
$primaryRoute = if ($PublishAll) { 'publish' } elseif ($ActivateAll) { 'activate' } elseif ($UnpublishAll) { 'unpublish' } else { 'deactivate' }
$fallbackRoute = switch ($primaryRoute) {
    'publish' { 'activate' }
    'activate' { 'publish' }
    'unpublish' { 'deactivate' }
    'deactivate' { 'unpublish' }
}

$resolved = foreach ($name in $order) { Resolve-OneWorkflow -Workflows $remoteWorkflows -CanonicalName $name }

foreach ($manualName in $manualOnlyWorkflows) {
    $manualMatches = @($remoteWorkflows | Where-Object { $_.name -eq $manualName })
    if ($manualMatches.Count -eq 1) {
        Write-Host ("MANUAL-ONLY {0} (left unpublished)" -f $manualName) -ForegroundColor DarkGray
    }
}

$results = @()
foreach ($workflow in $resolved) {
    $target = "$($workflow.name) [$($workflow.id)]"
    if ($PSCmdlet.ShouldProcess($target, $primaryRoute)) {
        $result = Invoke-LifecycleAction -Workflow $workflow -PrimaryRoute $primaryRoute -FallbackRoute $fallbackRoute
        $results += $result
        Write-Host ("{0,-11} {1}" -f $result.Route.ToUpperInvariant(), $workflow.name) -ForegroundColor Green
    }
}

$results
