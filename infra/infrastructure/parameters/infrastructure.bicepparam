using '../main.bicep'

param n8nEncryptionKey = readEnvironmentVariable('N8N_ENCRYPTION_KEY')
param postgresAdminPassword = readEnvironmentVariable('N8N_POSTGRES_ADMIN_PASSWORD')
param wafTriageDatabasePassword = readEnvironmentVariable('WAF_TRIAGE_DB_PASSWORD')
param dockerHubUsername = readEnvironmentVariable('N8N_DOCKERHUB_USERNAME')
param dockerHubAccessToken = readEnvironmentVariable('N8N_DOCKERHUB_ACCESS_TOKEN')
param location = 'northeurope'
param environmentName = 'infrastructure'

param wafTriageDatabaseName = 'waf_triage'
param wafTriageDatabaseUsername = 'waf_triage_agent'

// Replace the version with the exact version reported by:
// sudo docker exec <container-name> n8n --version
param n8nImage = 'docker.io/n8nio/n8n:2.18.5'

// Scale-to-zero is suitable only for manual and HTTP/webhook-triggered workflows.
// Set to 1 if n8n must run Schedule Trigger, polling, or other background work.
param minReplicas = 0
param maxReplicas = 1

param containerCpu = '0.5'
param containerMemory = '1Gi'
param fileShareQuotaGiB = 5
param timeZone = 'Europe/Berlin'

// First deployment: keep false and use the generated azurecontainerapps.io URL.
// Second deployment: create the DNS records from the deployment outputs, then set true.
param customDomain = 'n8n.example.invalid'
param enableCustomDomain = false

param logAnalyticsDailyQuotaGiB = '0.1'

param tags = {
  Application: 'n8n'
  Environment: 'infrastructure'
  ManagedBy: 'Bicep'
  Repository: 'mcsinghoff/IU_MScAI_MasterThesis'
}
