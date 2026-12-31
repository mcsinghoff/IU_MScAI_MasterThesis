targetScope = 'resourceGroup'

param location string
param name string
param containerAppsEnvironmentResourceId string
param identityResourceId string
param postgresFqdn string
param postgresAdminUsername string
param postgresAdminPasswordSecretUri string
param wafTriageDatabaseName string
param wafTriageDatabaseUsername string
param wafTriageDatabasePasswordSecretUri string
param tags object

var migration001Sql = loadTextContent('../../database/migrations/001_initial_schema.sql')
var migration002Sql = loadTextContent('../../database/migrations/002_analyst_validation_review_metadata.sql')
var migration003Sql = loadTextContent('../../database/migrations/003_review_queue_session.sql')
var schemaSql = '${migration001Sql}\n${migration002Sql}\n${migration003Sql}'

resource bootstrapJob 'Microsoft.App/jobs@2026-01-01' = {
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
    environmentId: containerAppsEnvironmentResourceId
    configuration: {
      triggerType: 'Manual'
      replicaTimeout: 600
      replicaRetryLimit: 0
      manualTriggerConfig: {
        parallelism: 1
        replicaCompletionCount: 1
      }
      secrets: [
        {
          name: 'pg-admin-password'
          keyVaultUrl: postgresAdminPasswordSecretUri
          identity: identityResourceId
        }
        {
          name: 'waf-db-password'
          keyVaultUrl: wafTriageDatabasePasswordSecretUri
          identity: identityResourceId
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'database-bootstrap'
          image: 'postgres:16-alpine'
          command: [
            '/bin/sh'
          ]
          args: [
            '-c'
            '''
printf 'Starting WAF triage database bootstrap.\n';
printf 'PostgreSQL host: %s\n' "$PGHOST";
printf 'Target database: %s\n' "$WAF_TRIAGE_DATABASE_NAME";
printf 'Target role: %s\n' "$WAF_TRIAGE_DATABASE_USERNAME";
export PGPASSWORD="$POSTGRES_ADMIN_PASSWORD";
printf 'Step 1/3: creating or updating dedicated PostgreSQL role.\n';
ROLE_EXISTS="$(printf '%s\n' "SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = :'db_user';" | psql --username "$POSTGRES_ADMIN_USERNAME" --dbname postgres --set ON_ERROR_STOP=1 --tuples-only --no-align --set=db_user="$WAF_TRIAGE_DATABASE_USERNAME")" || { printf 'ERROR: failed to query existing PostgreSQL roles.\n' >&2; exit 1; };
if [ "$ROLE_EXISTS" != "1" ]; then printf '%s\n' "CREATE ROLE :\"db_user\" LOGIN PASSWORD :'db_password';" | psql --username "$POSTGRES_ADMIN_USERNAME" --dbname postgres --set ON_ERROR_STOP=1 --set=db_user="$WAF_TRIAGE_DATABASE_USERNAME" --set=db_password="$WAF_TRIAGE_DATABASE_PASSWORD" || { printf 'ERROR: failed to create the WAF triage role.\n' >&2; exit 1; }; fi;
printf '%s\n' "ALTER ROLE :\"db_user\" WITH LOGIN PASSWORD :'db_password';" | psql --username "$POSTGRES_ADMIN_USERNAME" --dbname postgres --set ON_ERROR_STOP=1 --set=db_user="$WAF_TRIAGE_DATABASE_USERNAME" --set=db_password="$WAF_TRIAGE_DATABASE_PASSWORD" || { printf 'ERROR: failed to update the WAF triage role password.\n' >&2; exit 1; };
printf '%s\n' "ALTER DATABASE :\"db_name\" OWNER TO :\"db_user\";" | psql --username "$POSTGRES_ADMIN_USERNAME" --dbname postgres --set ON_ERROR_STOP=1 --set=db_name="$WAF_TRIAGE_DATABASE_NAME" --set=db_user="$WAF_TRIAGE_DATABASE_USERNAME" || { printf 'ERROR: failed to assign database ownership.\n' >&2; exit 1; };
printf 'Step 2/3: assigning schema ownership.\n';
printf '%s\n' "GRANT ALL ON SCHEMA public TO :\"db_user\";" | psql --username "$POSTGRES_ADMIN_USERNAME" --dbname "$WAF_TRIAGE_DATABASE_NAME" --set ON_ERROR_STOP=1 --set=db_user="$WAF_TRIAGE_DATABASE_USERNAME" || { printf 'ERROR: failed to grant schema permissions.\n' >&2; exit 1; };
printf '%s\n' "ALTER SCHEMA public OWNER TO :\"db_user\";" | psql --username "$POSTGRES_ADMIN_USERNAME" --dbname "$WAF_TRIAGE_DATABASE_NAME" --set ON_ERROR_STOP=1 --set=db_user="$WAF_TRIAGE_DATABASE_USERNAME" || { printf 'ERROR: failed to assign schema ownership.\n' >&2; exit 1; };
printf 'Step 3/3: applying ordered WAF triage schema migrations.\n';
export PGPASSWORD="$WAF_TRIAGE_DATABASE_PASSWORD";
printf '%s' "$SCHEMA_SQL" | psql --username "$WAF_TRIAGE_DATABASE_USERNAME" --dbname "$WAF_TRIAGE_DATABASE_NAME" --set ON_ERROR_STOP=1 || { printf 'ERROR: failed to apply WAF triage schema migrations.\n' >&2; exit 1; };
printf 'WAF triage database bootstrap completed successfully.\n';
'''
          ]
          env: [
            {
              name: 'PGHOST'
              value: postgresFqdn
            }
            {
              name: 'PGPORT'
              value: '5432'
            }
            {
              name: 'PGSSLMODE'
              value: 'require'
            }
            {
              name: 'POSTGRES_ADMIN_USERNAME'
              value: postgresAdminUsername
            }
            {
              name: 'POSTGRES_ADMIN_PASSWORD'
              secretRef: 'pg-admin-password'
            }
            {
              name: 'WAF_TRIAGE_DATABASE_NAME'
              value: wafTriageDatabaseName
            }
            {
              name: 'WAF_TRIAGE_DATABASE_USERNAME'
              value: wafTriageDatabaseUsername
            }
            {
              name: 'WAF_TRIAGE_DATABASE_PASSWORD'
              secretRef: 'waf-db-password'
            }
            {
              name: 'SCHEMA_SQL'
              value: schemaSql
            }
          ]
          resources: {
            // Bicep numeric literals are integers; use any() for the fractional CPU value expected by Container Apps.
            cpu: any('0.25')
            memory: '0.5Gi'
          }
        }
      ]
    }
  }
}

output name string = bootstrapJob.name
output resourceId string = bootstrapJob.id
