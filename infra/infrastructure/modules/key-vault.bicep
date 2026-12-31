targetScope = 'resourceGroup'

@secure()
@minLength(32)
param encryptionKey string
param identityPrincipalId string
param location string
param name string
@secure()
@minLength(16)
param postgresAdminPassword string
@secure()
@minLength(16)
param wafTriageDatabasePassword string
param tags object

var keyVaultSecretsUserRoleDefinitionId = subscriptionResourceId(
  'Microsoft.Authorization/roleDefinitions',
  '4633458b-17de-408a-b874-0445c86b69e6'
)

resource keyVault 'Microsoft.KeyVault/vaults@2025-05-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    accessPolicies: []
    enableRbacAuthorization: true
    enableSoftDelete: true
    publicNetworkAccess: 'Enabled'
    sku: {
      family: 'A'
      name: 'standard'
    }
    softDeleteRetentionInDays: 7
    tenantId: tenant().tenantId
  }
}

resource encryptionKeySecret 'Microsoft.KeyVault/vaults/secrets@2025-05-01' = {
  parent: keyVault
  name: 'n8n-encryption-key'
  properties: {
    attributes: {
      enabled: true
    }
    value: encryptionKey
  }
}

resource postgresPasswordSecret 'Microsoft.KeyVault/vaults/secrets@2025-05-01' = {
  parent: keyVault
  name: 'n8n-postgres-password'
  properties: {
    attributes: {
      enabled: true
    }
    value: postgresAdminPassword
  }
}

resource wafTriageDatabasePasswordSecret 'Microsoft.KeyVault/vaults/secrets@2025-05-01' = {
  parent: keyVault
  name: 'waf-triage-db-password'
  properties: {
    attributes: {
      enabled: true
    }
    value: wafTriageDatabasePassword
  }
}

resource secretsUserRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(keyVault.id, identityPrincipalId, keyVaultSecretsUserRoleDefinitionId)
  scope: keyVault
  properties: {
    principalId: identityPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: keyVaultSecretsUserRoleDefinitionId
  }
}

output encryptionKeySecretUri string = '${keyVault.properties.vaultUri}secrets/${encryptionKeySecret.name}'
output name string = keyVault.name
#disable-next-line outputs-should-not-contain-secrets // Outputs only the Key Vault secret URI, never the secret value.
output postgresPasswordSecretUri string = '${keyVault.properties.vaultUri}secrets/${postgresPasswordSecret.name}'
#disable-next-line outputs-should-not-contain-secrets // Outputs only the Key Vault secret URI, never the secret value.
output wafTriageDatabasePasswordSecretUri string = '${keyVault.properties.vaultUri}secrets/${wafTriageDatabasePasswordSecret.name}'
output resourceId string = keyVault.id
