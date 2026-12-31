targetScope = 'resourceGroup'

param containerAppsEnvironmentDefaultDomain string
param containerAppsEnvironmentName string
param containerCpu string
param containerMemory string
param customDomain string
param enableCustomDomain bool
param encryptionKeySecretUri string
param identityResourceId string
param location string
param maxReplicas int
param minReplicas int
param name string
param n8nImage string
param postgresAdminUsername string
param postgresDatabaseName string
param postgresFqdn string
param postgresPasswordSecretUri string
param storageLinkName string
param tags object
param timeZone string

param dockerHubUsername string

@secure()
param dockerHubAccessToken string

var defaultFqdn = '${name}.${containerAppsEnvironmentDefaultDomain}'
var effectiveFqdn = enableCustomDomain ? customDomain : defaultFqdn
var effectiveBaseUrl = 'https://${effectiveFqdn}/'

resource environment 'Microsoft.App/managedEnvironments@2026-01-01' existing = {
  name: containerAppsEnvironmentName
}

resource managedCertificate 'Microsoft.App/managedEnvironments/managedCertificates@2026-01-01' = if (enableCustomDomain) {
  parent: environment
  name: 'n8n-managed-certificate'
  location: location
  properties: {
    domainControlValidation: 'TXT'
    subjectName: customDomain
  }
}

resource containerApp 'Microsoft.App/containerApps@2026-01-01' = {
  name: name
  location: location
  tags: tags
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${identityResourceId}': {}
    }
  }
  properties: {
    environmentId: environment.id
    configuration: {
      activeRevisionsMode: 'Single'
      registries: [
        {
          server: 'docker.io'
          username: dockerHubUsername
          passwordSecretRef: 'dockerhub-access-token'
        }
      ]
      secrets: [
        {
          identity: identityResourceId
          keyVaultUrl: encryptionKeySecretUri
          name: 'n8n-encryption-key'
        }
        {
          identity: identityResourceId
          keyVaultUrl: postgresPasswordSecretUri
          name: 'postgres-password'
        }
        {
          name: 'dockerhub-access-token'
          value: dockerHubAccessToken
        }
      ]
      ingress: {
        allowInsecure: false
        clientCertificateMode: 'Ignore'
        customDomains: enableCustomDomain
          ? [
              {
                bindingType: 'SniEnabled'
                certificateId: managedCertificate.id
                name: customDomain
              }
            ]
          : []
        external: true
        targetPort: 5678
        traffic: [
          {
            latestRevision: true
            weight: 100
          }
        ]
        transport: 'auto'
      }
    }
    template: {
      containers: [
        {
          name: 'n8n'
          image: n8nImage
          env: [
            {
              name: 'DB_POSTGRESDB_DATABASE'
              value: postgresDatabaseName
            }
            {
              name: 'DB_POSTGRESDB_HOST'
              value: postgresFqdn
            }
            {
              name: 'DB_POSTGRESDB_PASSWORD'
              secretRef: 'postgres-password'
            }
            {
              name: 'DB_POSTGRESDB_PORT'
              value: '5432'
            }
            {
              name: 'DB_POSTGRESDB_SCHEMA'
              value: 'public'
            }
            {
              name: 'DB_POSTGRESDB_SSL_ENABLED'
              value: 'true'
            }
            {
              name: 'DB_POSTGRESDB_SSL_REJECT_UNAUTHORIZED'
              value: 'true'
            }
            {
              name: 'DB_POSTGRESDB_USER'
              value: postgresAdminUsername
            }
            {
              name: 'DB_TYPE'
              value: 'postgresdb'
            }
            {
              name: 'GENERIC_TIMEZONE'
              value: timeZone
            }
            {
              name: 'N8N_DEFAULT_BINARY_DATA_MODE'
              value: 'database'
            }
            {
              name: 'N8N_DIAGNOSTICS_ENABLED'
              value: 'false'
            }
            {
              name: 'N8N_EDITOR_BASE_URL'
              value: effectiveBaseUrl
            }
            {
              name: 'N8N_ENCRYPTION_KEY'
              secretRef: 'n8n-encryption-key'
            }
            {
              name: 'N8N_ENFORCE_SETTINGS_FILE_PERMISSIONS'
              value: 'false'
            }
            {
              name: 'N8N_HOST'
              value: effectiveFqdn
            }
            {
              name: 'N8N_LISTEN_ADDRESS'
              value: '0.0.0.0'
            }
            {
              name: 'N8N_PERSONALIZATION_ENABLED'
              value: 'false'
            }
            {
              name: 'N8N_PORT'
              value: '5678'
            }
            {
              name: 'N8N_PROTOCOL'
              value: 'https'
            }
            {
              name: 'N8N_PROXY_HOPS'
              value: '1'
            }
            {
              name: 'N8N_SECURE_COOKIE'
              value: 'true'
            }
            {
              name: 'N8N_VERSION_NOTIFICATIONS_ENABLED'
              value: 'true'
            }
            {
              name: 'EXECUTIONS_DATA_PRUNE'
              value: 'true'
            }
            {
              name: 'EXECUTIONS_DATA_MAX_AGE'
              value: '336'
            }
            {
              name: 'TZ'
              value: timeZone
            }
            {
              name: 'WEBHOOK_URL'
              value: effectiveBaseUrl
            }
          ]
          probes: [
            {
              type: 'Startup'
              failureThreshold: 30
              httpGet: {
                path: '/healthz'
                port: 5678
                scheme: 'HTTP'
              }
              initialDelaySeconds: 5
              periodSeconds: 10
              timeoutSeconds: 5
            }
            {
              type: 'Liveness'
              failureThreshold: 3
              httpGet: {
                path: '/healthz'
                port: 5678
                scheme: 'HTTP'
              }
              initialDelaySeconds: 30
              periodSeconds: 30
              timeoutSeconds: 5
            }
            {
              type: 'Readiness'
              failureThreshold: 6
              httpGet: {
                path: '/healthz/readiness'
                port: 5678
                scheme: 'HTTP'
              }
              initialDelaySeconds: 10
              periodSeconds: 10
              timeoutSeconds: 5
            }
          ]
          resources: {
            cpu: json(containerCpu)
            memory: containerMemory
          }
          volumeMounts: [
            {
              mountPath: '/home/node/.n8n'
              volumeName: 'n8n-data'
            }
          ]
        }
      ]
      scale: {
        cooldownPeriod: 300
        maxReplicas: maxReplicas
        minReplicas: minReplicas
        pollingInterval: 30
        rules: [
          {
            name: 'http-scaling'
            http: {
              metadata: {
                concurrentRequests: '10'
              }
            }
          }
        ]
      }
      terminationGracePeriodSeconds: 120
      volumes: [
        {
          name: 'n8n-data'
          storageName: storageLinkName
          storageType: 'AzureFile'
        }
      ]
    }
  }
}

output defaultFqdn string = defaultFqdn
output fqdn string = containerApp.properties.configuration.ingress.fqdn
output name string = containerApp.name
output resourceId string = containerApp.id
