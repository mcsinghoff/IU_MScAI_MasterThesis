# IU Master Thesis IaC - n8n on Azure Container Apps

This folder deploys the master's-thesis n8n environment to Azure Container Apps using Bicep. The design is intentionally cost-conscious while retaining TLS, Key Vault, strong PostgreSQL credentials, and reproducible infrastructure as code.

## Architecture

The deployment creates:

- Azure Container Apps environment using the Microsoft-managed default network
- n8n Container App with external HTTPS ingress and scale-to-zero
- Azure Database for PostgreSQL Flexible Server (`Standard_B1ms`, 32 GiB)
- PostgreSQL public endpoint protected by TLS, authentication, and an Azure-services firewall rule
- PostgreSQL databases `n8n` and `waf_triage`
- Manual Container Apps Job for initializing `waf_triage_agent` and applying the thesis database migrations
- Azure Files share mounted at `/home/node/.n8n`
- Key Vault containing the n8n encryption key and PostgreSQL passwords
- User-assigned managed identity for Key Vault access
- Log Analytics workspace with a small daily ingestion cap
- Optional managed certificate and custom-domain binding

## Cost-optimized networking decision

The Container Apps environment does not use a customer-provided VNet. Azure therefore uses its automatically generated Microsoft-managed network.

This avoids the customer-VNet infrastructure that previously created a managed `ME_...` resource group containing billable load-balancer/public-IP resources.

Because the Container Apps environment is no longer attached to the thesis VNet, PostgreSQL is deployed with public networking. Access still requires:

- TLS
- a valid PostgreSQL login/password
- firewall acceptance

The firewall rule `AllowAzureServices` uses start/end IP `0.0.0.0`. In Azure Database for PostgreSQL Flexible Server this has the special meaning "allow Azure services". It does not mean unrestricted internet access, but it can admit connection attempts from Azure resources owned by other customers. Strong database authentication therefore remains mandatory.

This is a deliberate cost/security trade-off for the temporary thesis environment. A production enterprise deployment would normally use private networking or controlled fixed egress.

## PostgreSQL separation

The same PostgreSQL Flexible Server hosts two separate databases:

- `n8n` - n8n application state and n8n execution binary data
- `waf_triage` - thesis events, triage results, analyst validation, context, memory, and experiment data

The thesis database uses a dedicated PostgreSQL login:

```text
waf_triage_agent
```

Its password is stored in Key Vault as `waf-triage-db-password`.

## n8n binary-data storage

n8n is configured with:

```text
N8N_DEFAULT_BINARY_DATA_MODE=database
```

Uploaded files and other execution binary data are therefore stored in the `n8n` PostgreSQL database rather than below `/home/node/.n8n/storage` on the Azure Files SMB mount.

This avoids Linux/SMB filesystem-copy and permission issues for Form Trigger uploads while preserving execution binary data across Container App replica restarts. Execution pruning is enabled, so old execution binary data is removed with the associated execution data according to the configured retention period.

Azure Files remains mounted at `/home/node/.n8n` for n8n's persistent filesystem state; it is not the execution binary-data backend.

## Repository layout

```text
infra/
├── database/
│   └── migrations/
│       ├── 001_initial_schema.sql
│       └── 002_analyst_validation_review_metadata.sql
├── infrastructure/
│   ├── main.bicep
│   ├── modules/
│   └── parameters/
│       └── infrastructure.bicepparam
└── scripts/
    ├── Deploy-Infrastructure.ps1
    ├── Initialize-WafTriageDatabase.ps1
    └── Test-N8nDeployment.ps1
```

Database migrations use the `NNN_description.sql` naming convention and are applied in filename order. Migration files must remain safe to rerun because both the local initializer and the manual Azure bootstrap workflow can be executed again against an existing thesis database.

## Prerequisites

```powershell
az extension add --name containerapp --upgrade
az bicep upgrade
az provider register --namespace Microsoft.App
az provider register --namespace Microsoft.OperationalInsights
az provider register --namespace Microsoft.KeyVault
az provider register --namespace Microsoft.ManagedIdentity
az provider register --namespace Microsoft.DBforPostgreSQL
```

The target resource group must exist before a resource-group-scoped deployment:

```powershell
az group create `
  --name N8N_INFRASTRUCTURE `
  --location northeurope
```

## Local deployment

Set secrets only in the current PowerShell process, or use `Set-EnvVariablesforFirstDeployment.ps1`.

```powershell
$env:N8N_ENCRYPTION_KEY = '<existing-n8n-encryption-key>'
$env:N8N_POSTGRES_ADMIN_PASSWORD = '<strong-postgres-admin-password>'
$env:WAF_TRIAGE_DB_PASSWORD = '<strong-waf-triage-password>'
```

Then deploy:

```powershell
./infra/scripts/Deploy-Infrastructure.ps1 -WhatIf
./infra/scripts/Deploy-Infrastructure.ps1 -ValidateOnly
./infra/scripts/Deploy-Infrastructure.ps1
```

All secret Bicep parameters are marked secure and must never be committed.

## Initialize the WAF triage database

After a successful infrastructure deployment, start the manual database job once:

```powershell
az containerapp job start `
  --name job-waf-db-init-infrastructure `
  --resource-group N8N_INFRASTRUCTURE
```

The job reads PostgreSQL secrets from Key Vault using the managed identity, creates or updates `waf_triage_agent`, assigns ownership of `waf_triage`, applies the ordered database migrations embedded by the current IaC version, and exits.

For a local `psql`-based initialization, `Initialize-WafTriageDatabase.ps1` discovers all `infra/database/migrations/*.sql` files and applies them in filename order.

## Test n8n

The first request may take longer because the Container App can scale to zero:

```powershell
./infra/scripts/Test-N8nDeployment.ps1 -TimeoutSeconds 180
```

## Scale-to-zero limitation

`minReplicas = 0` is suitable when workflows start manually or through HTTP/webhooks. Schedule triggers, polling triggers, and other background workloads that must wake independently require `minReplicas = 1`.

## Custom domain

For the first deployment keep:

```bicep
param enableCustomDomain = false
```

After the generated `azurecontainerapps.io` endpoint works, use the deployment outputs to create the TXT validation record, enable the custom domain, redeploy, and only then switch the production CNAME.

## Security and cost notes

- PostgreSQL uses the lowest burstable `Standard_B1ms` SKU currently configured by the project.
- PostgreSQL has 32 GiB storage, seven-day backup retention, no HA, and TLS-enabled clients.
- Container Apps uses the Microsoft-managed default network rather than a customer VNet.
- n8n defaults to 0.5 vCPU / 1 GiB and can scale to zero.
- The database bootstrap job is manual and consumes resources only while it runs.
- Log Analytics has a small daily ingestion cap.
- Key Vault uses Azure RBAC and the Container Apps managed identity reads the required secrets.
- Azure Files persists n8n's filesystem state; execution binary data is stored in the `n8n` PostgreSQL database.
