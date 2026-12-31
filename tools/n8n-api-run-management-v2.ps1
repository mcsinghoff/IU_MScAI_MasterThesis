#Requires -Version 7.0
<#
.SYNOPSIS
Validates or synchronizes the WF-06 Experiment Run Manager with the post-smoke UX layer.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('ValidateRunManager', 'SyncRunManager')]
    [string]$Action,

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
    [ValidateRange(1, 250)]
    [int]$Limit = 100
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$validateOnly = $Action -eq 'ValidateRunManager'
$managerName = '06 - WAF Triage - Experiment Run Manager'
$wf06Name = '06 - WAF Triage - Experiment Batch'
$generatorPath = Join-Path $PSScriptRoot 'prepare-run-manager-ux.ps1'
$managerPath = Join-Path $PSScriptRoot '../n8n/workflows/06-experiment-run-manager.runtime.json'
$migrationPath = Join-Path $PSScriptRoot '../infra/database/migrations/011_wf06_run_management.sql'

function Has-Property {
    param([AllowNull()][object]$Object,[Parameter(Mandatory)][string]$Name)
    return $null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]
}
function Get-OneNode {
    param([Parameter(Mandatory)][object]$Workflow,[Parameter(Mandatory)][string]$Name)
    $matches = @($Workflow.nodes | Where-Object { (Has-Property $_ 'name') -and $_.name -eq $Name })
    if ($matches.Count -ne 1) { throw "Expected exactly one node '$Name'; found $($matches.Count)." }
    return $matches[0]
}
function Get-FormField {
    param([Parameter(Mandatory)][object]$Form,[Parameter(Mandatory)][string]$Name)
    $matches = @($Form.parameters.formFields.values | Where-Object { (Has-Property $_ 'fieldName') -and $_.fieldName -eq $Name })
    if ($matches.Count -ne 1) { throw "Expected exactly one Run Manager field '$Name'; found $($matches.Count)." }
    return $matches[0]
}

function Test-RunManagerContract {
    param([Parameter(Mandatory)][object]$Workflow,[Parameter(Mandatory)][bool]$RepositorySource)
    foreach ($property in @('name','nodes','connections','settings')) {
        if (-not (Has-Property $Workflow $property)) { throw "Run manager is missing top-level '$property'." }
    }
    if ($Workflow.name -ne $managerName) { throw "Unexpected run-manager workflow name '$($Workflow.name)'." }
    if ($RepositorySource -and (Has-Property $Workflow 'active')) { throw 'Repository run-manager workflow must not contain active.' }

    $expected = [ordered]@{
        'Experiment Run Form'='n8n-nodes-base.formTrigger'
        'When Executed by Another Workflow'='n8n-nodes-base.executeWorkflowTrigger'
        'Normalize Run Request'='n8n-nodes-base.code'
        'Resolve or Create Experiment Run'='n8n-nodes-base.postgres'
        'Build WF-06 Request'='n8n-nodes-base.code'
        'Execute WF-06 Experiment Batch'='n8n-nodes-base.executeWorkflow'
        'Build Run Management Result'='n8n-nodes-base.code'
    }
    if (@($Workflow.nodes).Count -ne $expected.Count) { throw "Run manager must contain exactly $($expected.Count) nodes; found $(@($Workflow.nodes).Count)." }
    foreach ($name in $expected.Keys) {
        $node = Get-OneNode $Workflow $name
        if ($node.type -ne $expected[$name]) { throw "Run-manager node '$name' has unexpected type '$($node.type)'." }
    }

    $form = Get-OneNode $Workflow 'Experiment Run Form'
    $preset = Get-FormField $form 'modelPreset'
    $custom = Get-FormField $form 'customModelName'
    $from = Get-FormField $form 'eventFrom'
    $until = Get-FormField $form 'eventUntil'
    $options = @($preset.fieldOptions.values | ForEach-Object { $_.option })
    foreach ($requiredModel in @('gpt-5.4','gpt-5.5','gpt-5.6-terra','CUSTOM')) {
        if ($options -notcontains $requiredModel) { throw "Run Manager model preset '$requiredModel' is missing." }
    }
    if ($preset.defaultValue -ne 'gpt-5.6-terra') { throw 'Run Manager default model preset must be gpt-5.6-terra.' }
    if ($custom.fieldType -ne 'text') { throw 'Run Manager custom model field must be text.' }
    if ([string]$from.placeholder -notmatch '2026-06-01T00:00:00Z') { throw 'Run Manager Event from placeholder is missing.' }
    if ([string]$until.placeholder -notmatch '2026-07-01T00:00:00Z') { throw 'Run Manager Event until placeholder is missing.' }

    $normalizeCode = [string](Get-OneNode $Workflow 'Normalize Run Request').parameters.jsCode
    foreach ($required in @('modelPreset','customModelName','gpt-5.6-terra','CUSTOM','CREATE_BASELINE','CREATE_ONLINE_ADAPTIVE')) {
        if ($normalizeCode -notmatch [regex]::Escape($required)) { throw "Run-manager normalization is missing '$required'." }
    }

    $postgres = Get-OneNode $Workflow 'Resolve or Create Experiment Run'
    if ($postgres.parameters.operation -ne 'executeQuery' -or [string]$postgres.parameters.query -notmatch 'resolve_experiment_run_v1') {
        throw 'Run manager must resolve/create experiment runs through resolve_experiment_run_v1().'
    }
    if ($RepositorySource -and $postgres.credentials.postgres.id -ne '__POSTGRES_CREDENTIAL_ID__') {
        throw 'Run-manager PostgreSQL node must use the credential placeholder in Git.'
    }

    $wf06Call = Get-OneNode $Workflow 'Execute WF-06 Experiment Batch'
    if ($RepositorySource -and $wf06Call.parameters.workflowId.value -ne '__WF06_WORKFLOW_ID__') {
        throw 'Run-manager WF-06 call must use the workflow-ID placeholder in Git.'
    }
    if (-not [bool]$wf06Call.parameters.options.waitForSubWorkflow) { throw 'Run manager must wait for WF-06 completion.' }

    return [pscustomobject]@{ PostgresNode=$postgres; Wf06Call=$wf06Call }
}

foreach ($path in @($generatorPath,$migrationPath)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required run-management file was not found: '$path'." }
}
& $generatorPath -OutputPath $managerPath
$manager = Get-Content -LiteralPath $managerPath -Raw | ConvertFrom-Json -Depth 100
$contract = Test-RunManagerContract -Workflow $manager -RepositorySource $true
$migrationText = Get-Content -LiteralPath $migrationPath -Raw
if ($migrationText -notmatch 'resolve_experiment_run_v1') { throw 'Migration 011 does not contain resolve_experiment_run_v1().' }

if ($validateOnly) {
    [pscustomobject]@{
        Validated=$true
        Name=$manager.name
        WorkflowPath=$managerPath
        NodeCount=@($manager.nodes).Count
        RequiredSchemaVersion=11
        ModelPresets='gpt-5.4; gpt-5.5; gpt-5.6-terra; CUSTOM'
        IsoPlaceholders=$true
        DelegatesTo=$wf06Name
        Published=$false
    }
    return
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
    param([Parameter(Mandatory)][ValidateSet('GET','POST','PUT')][string]$Method,[Parameter(Mandatory)][string]$Path,[AllowNull()][object]$Body=$null)
    $uri = '{0}/api/v1/{1}' -f $script:N8nBaseUrl,$Path.TrimStart('/')
    $headers = @{ 'X-N8N-API-KEY'=$script:N8nApiKey; 'Accept'='application/json' }
    if ($null -eq $Body) { return Invoke-RestMethod -Uri $uri -Method $Method -Headers $headers }
    return Invoke-RestMethod -Uri $uri -Method $Method -Headers $headers -ContentType 'application/json' -Body ($Body | ConvertTo-Json -Depth 100 -Compress)
}
function Get-OneRemoteWorkflow {
    param([Parameter(Mandatory)][object[]]$Workflows,[Parameter(Mandatory)][string]$Name,[switch]$AllowMissing)
    $matches=@($Workflows | Where-Object { $_.name -eq $Name })
    if ($AllowMissing -and $matches.Count -eq 0) { return $null }
    if ($matches.Count -ne 1) { throw "Expected exactly one n8n workflow '$Name'; found $($matches.Count)." }
    return $matches[0]
}
function Get-OneCredential {
    param([Parameter(Mandatory)][object[]]$Credentials,[Parameter(Mandatory)][string]$Name,[Parameter(Mandatory)][string]$Type)
    $matches=@($Credentials | Where-Object { $_.name -eq $Name -and $_.type -eq $Type })
    if ($matches.Count -ne 1) { throw "Expected exactly one n8n credential '$Name' of type '$Type'; found $($matches.Count)." }
    return $matches[0]
}

$script:N8nBaseUrl = Resolve-N8nBaseUrl
$script:N8nApiKey = Resolve-N8nApiKey
$credentials = @((Invoke-N8nRequest -Method GET -Path 'credentials?limit=250').data)
$postgresCredential = Get-OneCredential -Credentials $credentials -Name $PostgresCredentialName -Type 'postgres'
$remoteWorkflows = @((Invoke-N8nRequest -Method GET -Path "workflows?limit=$Limit").data)
$remoteWf06 = Get-OneRemoteWorkflow -Workflows $remoteWorkflows -Name $wf06Name
$remoteManager = Get-OneRemoteWorkflow -Workflows $remoteWorkflows -Name $managerName -AllowMissing

$contract.PostgresNode.credentials.postgres.id = $postgresCredential.id
$contract.PostgresNode.credentials.postgres.name = $postgresCredential.name
$contract.Wf06Call.parameters.workflowId.value = [string]$remoteWf06.id
$body=[ordered]@{ name=$manager.name; nodes=$manager.nodes; connections=$manager.connections; settings=$manager.settings }
if ($null -eq $remoteManager) {
    $written=Invoke-N8nRequest -Method POST -Path 'workflows' -Body $body
    $operation='Created'
} else {
    $written=Invoke-N8nRequest -Method PUT -Path "workflows/$($remoteManager.id)" -Body $body
    $operation='Updated'
}
$verified=Invoke-N8nRequest -Method GET -Path "workflows/$($written.id)"
$verifiedContract=Test-RunManagerContract -Workflow $verified -RepositorySource $false
if ([string]$verifiedContract.PostgresNode.credentials.postgres.id -ne [string]$postgresCredential.id) { throw 'Run-manager PostgreSQL binding mismatch.' }
if ([string]$verifiedContract.Wf06Call.parameters.workflowId.value -ne [string]$remoteWf06.id) { throw 'Run-manager WF-06 binding mismatch.' }

[pscustomobject]@{
    Operation=$operation
    WorkflowId=$verified.id
    Name=$verified.name
    Active=$(if (Has-Property $verified 'active') { [bool]$verified.active } else { $null })
    NodeCount=@($verified.nodes).Count
    Wf06WorkflowId=$remoteWf06.id
    PostgresCredentialName=$postgresCredential.name
    RequiredSchemaVersion=11
    ModelPresets='gpt-5.4; gpt-5.5; gpt-5.6-terra; CUSTOM'
    IsoPlaceholders=$true
    Published=$false
}
