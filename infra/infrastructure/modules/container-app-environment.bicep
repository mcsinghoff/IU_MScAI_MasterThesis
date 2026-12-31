targetScope = 'resourceGroup'

param location string
param logAnalyticsWorkspaceName string
param name string
param tags object

resource logAnalyticsWorkspace 'Microsoft.OperationalInsights/workspaces@2025-07-01' existing = {
  name: logAnalyticsWorkspaceName
}

resource environment 'Microsoft.App/managedEnvironments@2026-01-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: logAnalyticsWorkspace.properties.customerId
        sharedKey: logAnalyticsWorkspace.listKeys().primarySharedKey
      }
    }
    peerAuthentication: {
      mtls: {
        enabled: false
      }
    }
    // Use the Microsoft-managed default network. Supplying no infrastructure
    // subnet avoids customer-VNet infrastructure such as the billable managed
    // load balancer/public IP resources created for VNet-injected environments.
    publicNetworkAccess: 'Enabled'
    zoneRedundant: false
  }
}

output customDomainVerificationId string = environment.properties.customDomainConfiguration.customDomainVerificationId
output defaultDomain string = environment.properties.defaultDomain
output name string = environment.name
output resourceId string = environment.id
