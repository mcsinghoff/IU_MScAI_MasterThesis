targetScope = 'resourceGroup'

@description('Azure region for all regional resources.')
param location string = resourceGroup().location

@description('Short environment name used in resource names.')
@allowed([
  'infrastructure'
  'dev'
  'test'
  'prod'
])
param environmentName string = 'infrastructure'

@description('Fully qualified n8n container image. Pin this to the version currently running on the VM before migration.')
param n8nImage string

@description('Existing n8n encryption key. Keep the value unchanged during migration.')
@secure()
@minLength(32)
param n8nEncryptionKey string

@description('Password for the dedicated n8n PostgreSQL administrator. Store this separately from the n8n encryption key.')
@secure()
@minLength(16)
param postgresAdminPassword string

@description('Password for the dedicated WAF triage database user. Stored in Key Vault and never committed to source control.')
@secure()
@minLength(16)
param wafTriageDatabasePassword string

@description('Database used by the thesis WAF triage application data.')
param wafTriageDatabaseName string = 'waf_triage'

@description('Dedicated PostgreSQL login for the WAF triage database.')
param wafTriageDatabaseUsername string = 'waf_triage_agent'

@description('Minimum number of n8n replicas. Use 0 only for manual or HTTP-triggered workloads. Scheduled and polling triggers require 1.')
@minValue(0)
@maxValue(1)
param minReplicas int = 0

@description('Maximum replicas. Keep this at 1 unless n8n queue mode and its required backing services are implemented.')
@allowed([
  1
])
param maxReplicas int = 1

@description('CPU cores assigned to n8n.')
@allowed([
  '0.25'
  '0.5'
  '0.75'
  '1'
])
param containerCpu string = '0.5'

@description('Memory assigned to n8n.')
@allowed([
  '0.5Gi'
  '1Gi'
  '1.5Gi'
  '2Gi'
])
param containerMemory string = '1Gi'

@description('Quota of the persistent Azure Files share in GiB.')
@minValue(1)
param fileShareQuotaGiB int = 5

@description('IANA timezone used by n8n workflows.')
param timeZone string = 'Europe/Berlin'

@description('Custom hostname to bind after DNS records are in place.')
param customDomain string = 'n8n.example.invalid'

@description('Enable only on the second deployment, after the required CNAME and TXT DNS records have been created.')
param enableCustomDomain bool = false

@description('Maximum Log Analytics ingestion per day in GiB. Set to -1 to disable the daily cap.')
param logAnalyticsDailyQuotaGiB string = '0.1'

param dockerHubUsername string

@secure()
param dockerHubAccessToken string

@description('Common tags applied to resources that support tags.')
param tags object = {
  Application: 'n8n'
  Environment: environmentName
  ManagedBy: 'Bicep'
  Repository: 'mcsinghoff/IU_MScAI_MasterThesis'
}

var locationShortNames = {
  westeurope: 'weu'
  northeurope: 'neu'
  francecentral: 'frc'
  germanywestcentral: 'gwc'
  swedencentral: 'swc'
}
var normalizedLocation = replace(toLower(location), ' ', '')

var locationShortName = locationShortNames[?normalizedLocation] ?? take(normalizedLocation, 5)

var uniqueSuffix = take(uniqueString(subscription().id, resourceGroup().id), 8)

var resourceNames = {
  containerApp: 'ca-n8n-${environmentName}'
  // Use a fresh environment name after moving from VNet-injected to Microsoft-managed networking.
  // The previous environment name can remain reserved while Azure finishes asynchronous deletion.
  containerAppsEnvironment: 'cae-n8n-thesis-${locationShortName}'
  // Container Apps Job names are limited to 32 characters.
  databaseBootstrapJob: 'job-waf-db-init-${environmentName}'
  fileShare: 'n8ndata'
  keyVault: 'kv-n8n-${uniqueSuffix}'
  logAnalyticsWorkspace: 'log-n8n-${environmentName}-${locationShortName}'
  managedIdentity: 'id-n8n-${environmentName}-${locationShortName}'
  postgresDatabase: 'n8n'
  postgresServer: 'psql-n8n-${environmentName}-${uniqueSuffix}'
  storageAccount: 'stn8n${uniqueSuffix}'
  storageLink: 'n8nfiles'
}

var postgresAdminUsername = 'n8nadmin'

module managedIdentity './modules/managed-identity.bicep' = {
  name: 'managed-identity'
  params: {
    location: location
    name: resourceNames.managedIdentity
    tags: tags
  }
}

module monitoring './modules/monitoring.bicep' = {
  name: 'monitoring'
  params: {
    dailyQuotaGiB: logAnalyticsDailyQuotaGiB
    location: location
    name: resourceNames.logAnalyticsWorkspace
    tags: tags
  }
}

module storage './modules/storage.bicep' = {
  name: 'storage'
  params: {
    fileShareName: resourceNames.fileShare
    fileShareQuotaGiB: fileShareQuotaGiB
    location: location
    name: resourceNames.storageAccount
    tags: tags
  }
}

module postgres './modules/postgres.bicep' = {
  name: 'postgres'
  params: {
    administratorLogin: postgresAdminUsername
    administratorLoginPassword: postgresAdminPassword
    databaseName: resourceNames.postgresDatabase
    wafTriageDatabaseName: wafTriageDatabaseName
    location: location
    name: resourceNames.postgresServer
    tags: tags
  }
}

module keyVault './modules/key-vault.bicep' = {
  name: 'key-vault'
  params: {
    encryptionKey: n8nEncryptionKey
    identityPrincipalId: managedIdentity.outputs.principalId
    location: location
    name: resourceNames.keyVault
    postgresAdminPassword: postgresAdminPassword
    wafTriageDatabasePassword: wafTriageDatabasePassword
    tags: tags
  }
}

module containerAppsEnvironment './modules/container-app-environment.bicep' = {
  name: 'container-app-environment'
  params: {
    location: location
    logAnalyticsWorkspaceName: monitoring.outputs.name
    name: resourceNames.containerAppsEnvironment
    tags: tags
  }
}

module databaseBootstrapJob './modules/database-bootstrap-job.bicep' = {
  name: 'database-bootstrap-job'
  params: {
    location: location
    name: resourceNames.databaseBootstrapJob
    containerAppsEnvironmentResourceId: containerAppsEnvironment.outputs.resourceId
    identityResourceId: managedIdentity.outputs.resourceId
    postgresFqdn: postgres.outputs.fqdn
    postgresAdminUsername: postgresAdminUsername
    postgresAdminPasswordSecretUri: keyVault.outputs.postgresPasswordSecretUri
    wafTriageDatabaseName: wafTriageDatabaseName
    wafTriageDatabaseUsername: wafTriageDatabaseUsername
    wafTriageDatabasePasswordSecretUri: keyVault.outputs.wafTriageDatabasePasswordSecretUri
    tags: tags
  }
}

module environmentStorage './modules/environment-storage.bicep' = {
  name: 'environment-storage'
  params: {
    containerAppsEnvironmentName: containerAppsEnvironment.outputs.name
    fileShareName: storage.outputs.fileShareName
    storageAccountName: storage.outputs.name
    storageLinkName: resourceNames.storageLink
  }
}

module containerApp './modules/container-app.bicep' = {
  name: 'container-app'
  params: {
    containerAppsEnvironmentDefaultDomain: containerAppsEnvironment.outputs.defaultDomain
    containerAppsEnvironmentName: containerAppsEnvironment.outputs.name
    containerCpu: containerCpu
    containerMemory: containerMemory
    customDomain: customDomain
    enableCustomDomain: enableCustomDomain
    encryptionKeySecretUri: keyVault.outputs.encryptionKeySecretUri
    identityResourceId: managedIdentity.outputs.resourceId
    location: location
    maxReplicas: maxReplicas
    minReplicas: minReplicas
    name: resourceNames.containerApp
    n8nImage: n8nImage
    postgresAdminUsername: postgresAdminUsername
    postgresDatabaseName: postgres.outputs.databaseName
    postgresFqdn: postgres.outputs.fqdn
    postgresPasswordSecretUri: keyVault.outputs.postgresPasswordSecretUri
    storageLinkName: resourceNames.storageLink
    dockerHubUsername: dockerHubUsername
    dockerHubAccessToken: dockerHubAccessToken
    tags: tags
    timeZone: timeZone
  }
  dependsOn: [
    environmentStorage
  ]
}

output containerAppName string = containerApp.outputs.name
output containerAppUrl string = 'https://${containerApp.outputs.fqdn}'
output customDomainCnameTarget string = containerApp.outputs.defaultFqdn
output customDomainTxtName string = 'asuid.${first(split(customDomain, '.'))}'
output customDomainTxtValue string = containerAppsEnvironment.outputs.customDomainVerificationId
output databaseBootstrapJobName string = databaseBootstrapJob.outputs.name
output keyVaultName string = keyVault.outputs.name
output storageAccountName string = storage.outputs.name
output storageFileShareName string = storage.outputs.fileShareName
output minimumReplicas int = minReplicas
output postgresServerName string = postgres.outputs.name
output wafTriageDatabaseName string = postgres.outputs.wafTriageDatabaseName
output wafTriageDatabaseUsername string = wafTriageDatabaseUsername
#disable-next-line outputs-should-not-contain-secrets // Outputs only the Key Vault secret URI, never the secret value.
output wafTriageDatabasePasswordSecretUri string = keyVault.outputs.wafTriageDatabasePasswordSecretUri
