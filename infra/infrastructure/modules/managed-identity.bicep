targetScope = 'resourceGroup'

param location string
param name string
param tags object

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: name
  location: location
  tags: tags
}

output clientId string = identity.properties.clientId
output name string = identity.name
output principalId string = identity.properties.principalId
output resourceId string = identity.id

