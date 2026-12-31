targetScope = 'resourceGroup'

param dailyQuotaGiB string
param location string
param name string
param tags object

resource workspace 'Microsoft.OperationalInsights/workspaces@2025-07-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    features: {
      enableLogAccessUsingOnlyResourcePermissions: true
    }
    publicNetworkAccessForIngestion: 'Enabled'
    publicNetworkAccessForQuery: 'Enabled'
    retentionInDays: 30
    sku: {
      name: 'PerGB2018'
    }
    workspaceCapping: {
      dailyQuotaGb: json(dailyQuotaGiB)
    }
  }
}

output name string = workspace.name
output resourceId string = workspace.id
output workspaceId string = workspace.properties.customerId
