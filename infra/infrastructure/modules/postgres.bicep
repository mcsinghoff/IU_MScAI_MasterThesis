targetScope = 'resourceGroup'

param administratorLogin string
@secure()
@minLength(16)
param administratorLoginPassword string
param databaseName string
param wafTriageDatabaseName string
param location string
param name string
param tags object

resource postgresServer 'Microsoft.DBforPostgreSQL/flexibleServers@2025-08-01' = {
  name: name
  location: location
  tags: tags
  sku: {
    name: 'Standard_B1ms'
    tier: 'Burstable'
  }
  properties: {
    administratorLogin: administratorLogin
    administratorLoginPassword: administratorLoginPassword
    authConfig: {
      activeDirectoryAuth: 'Disabled'
      passwordAuth: 'Enabled'
      tenantId: tenant().tenantId
    }
    backup: {
      backupRetentionDays: 7
      geoRedundantBackup: 'Disabled'
    }
    createMode: 'Default'
    highAvailability: {
      mode: 'Disabled'
    }
    // Cost-optimized thesis setup: use the PostgreSQL public endpoint instead
    // of private VNet integration. Access is still controlled by PostgreSQL
    // authentication, TLS, and firewall rules below.
    network: {
      publicNetworkAccess: 'Enabled'
    }
    storage: {
      autoGrow: 'Enabled'
      storageSizeGB: 32
      tier: 'P4'
      type: 'Premium_LRS'
    }
    version: '16'
  }
}

// Container Apps using the Microsoft-managed default network don't provide a
// stable customer-controlled egress IP. This rule allows Azure-hosted services
// to reach PostgreSQL, while database authentication remains mandatory.
// Important: 0.0.0.0 in Azure PostgreSQL means "allow Azure services", not
// unrestricted internet access. It can include Azure resources in other tenants.
resource allowAzureServices 'Microsoft.DBforPostgreSQL/flexibleServers/firewallRules@2025-08-01' = {
  parent: postgresServer
  name: 'AllowAzureServices'
  properties: {
    startIpAddress: '0.0.0.0'
    endIpAddress: '0.0.0.0'
  }
}

resource n8nDatabase 'Microsoft.DBforPostgreSQL/flexibleServers/databases@2025-08-01' = {
  parent: postgresServer
  name: databaseName
  properties: {
    charset: 'UTF8'
    collation: 'en_US.utf8'
  }
}

resource wafTriageDatabase 'Microsoft.DBforPostgreSQL/flexibleServers/databases@2025-08-01' = {
  parent: postgresServer
  name: wafTriageDatabaseName
  properties: {
    charset: 'UTF8'
    collation: 'en_US.utf8'
  }
}

output databaseName string = n8nDatabase.name
output wafTriageDatabaseName string = wafTriageDatabase.name
output fqdn string = postgresServer.properties.fullyQualifiedDomainName
output name string = postgresServer.name
output resourceId string = postgresServer.id
