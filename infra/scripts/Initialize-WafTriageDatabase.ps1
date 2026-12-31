#Requires -Version 7.0
<#
.SYNOPSIS
Initializes the dedicated PostgreSQL login and applies ordered thesis database migrations.

.DESCRIPTION
Azure Resource Manager creates the PostgreSQL database, but PostgreSQL roles are
SQL-level objects. Run this script from a host that has network and DNS access
to the PostgreSQL Flexible Server endpoint.

The PostgreSQL administrator password and WAF triage database password are read
from process environment variables and are never written to source control.
After creating/updating the dedicated login, the script applies every .sql file
in infra/database/migrations in filename order as the dedicated database user.
Migration files are designed to be safe to rerun and record their version in
schema_migration.

Required environment variables:
- N8N_POSTGRES_ADMIN_PASSWORD
- WAF_TRIAGE_DB_PASSWORD

The script requires the PostgreSQL psql client.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ServerFqdn,

    [Parameter()]
    [ValidatePattern('^[A-Za-z_][A-Za-z0-9_]*$')]
    [string]$DatabaseName = 'waf_triage',

    [Parameter()]
    [ValidatePattern('^[A-Za-z_][A-Za-z0-9_]*$')]
    [string]$DatabaseUsername = 'waf_triage_agent',

    [Parameter()]
    [ValidatePattern('^[A-Za-z_][A-Za-z0-9_]*$')]
    [string]$AdminUsername = 'n8nadmin',

    [Parameter()]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })]
    [string]$MigrationsDirectory = (
        Join-Path $PSScriptRoot '../database/migrations'
    )
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Get-Command psql -ErrorAction SilentlyContinue)) {
    throw 'PostgreSQL client psql was not found.'
}

$adminPassword = $env:N8N_POSTGRES_ADMIN_PASSWORD
$databasePassword = $env:WAF_TRIAGE_DB_PASSWORD

if ([string]::IsNullOrWhiteSpace($adminPassword)) {
    throw 'N8N_POSTGRES_ADMIN_PASSWORD is not set.'
}

if ([string]::IsNullOrWhiteSpace($databasePassword)) {
    throw 'WAF_TRIAGE_DB_PASSWORD is not set.'
}

if ($databasePassword.Length -lt 16) {
    throw 'WAF_TRIAGE_DB_PASSWORD must contain at least 16 characters.'
}

$resolvedMigrationsDirectory = (Resolve-Path -LiteralPath $MigrationsDirectory).Path
$migrationFiles = @(
    Get-ChildItem -LiteralPath $resolvedMigrationsDirectory -Filter '*.sql' -File |
        Sort-Object -Property Name
)

if ($migrationFiles.Count -eq 0) {
    throw "No SQL migration files were found in '$resolvedMigrationsDirectory'."
}

$invalidMigrationNames = @(
    $migrationFiles | Where-Object { $_.Name -notmatch '^\d{3}_[A-Za-z0-9_-]+\.sql$' }
)
if ($invalidMigrationNames.Count -gt 0) {
    throw "Migration filenames must match NNN_description.sql. Invalid: $($invalidMigrationNames.Name -join ', ')."
}

$escapedPassword = $databasePassword.Replace("'", "''")
$quotedUser = '"{0}"' -f $DatabaseUsername
$quotedDatabase = '"{0}"' -f $DatabaseName

$roleSql = @"
DO `$waftriage`$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = '$DatabaseUsername'
    ) THEN
        CREATE ROLE $quotedUser LOGIN PASSWORD '$escapedPassword';
    ELSE
        ALTER ROLE $quotedUser WITH LOGIN PASSWORD '$escapedPassword';
    END IF;
END
`$waftriage`$;
ALTER DATABASE $quotedDatabase OWNER TO $quotedUser;
"@

$schemaOwnershipSql = @"
GRANT ALL ON SCHEMA public TO $quotedUser;
ALTER SCHEMA public OWNER TO $quotedUser;
"@

$previousPgPassword = $env:PGPASSWORD

try {
    if ($PSCmdlet.ShouldProcess(
        "$DatabaseUsername@$ServerFqdn/$DatabaseName",
        "Create or update dedicated WAF triage PostgreSQL login and apply $($migrationFiles.Count) ordered migration(s)"
    )) {
        $env:PGPASSWORD = $adminPassword

        $roleSql | & psql `
            --host $ServerFqdn `
            --username $AdminUsername `
            --dbname postgres `
            --set ON_ERROR_STOP=1

        if ($LASTEXITCODE -ne 0) {
            throw "Failed to initialize PostgreSQL role '$DatabaseUsername'."
        }

        $schemaOwnershipSql | & psql `
            --host $ServerFqdn `
            --username $AdminUsername `
            --dbname $DatabaseName `
            --set ON_ERROR_STOP=1

        if ($LASTEXITCODE -ne 0) {
            throw "Failed to initialize schema ownership in database '$DatabaseName'."
        }

        $env:PGPASSWORD = $databasePassword

        foreach ($migrationFile in $migrationFiles) {
            Write-Host "Applying migration '$($migrationFile.Name)'..."

            & psql `
                --host $ServerFqdn `
                --username $DatabaseUsername `
                --dbname $DatabaseName `
                --set ON_ERROR_STOP=1 `
                --file $migrationFile.FullName

            if ($LASTEXITCODE -ne 0) {
                throw "Failed to apply database migration '$($migrationFile.FullName)'."
            }
        }

        Write-Host "Database user '$DatabaseUsername' and $($migrationFiles.Count) migration(s) are initialized for '$DatabaseName'."
    }
}
finally {
    if ($null -eq $previousPgPassword) {
        Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
    }
    else {
        $env:PGPASSWORD = $previousPgPassword
    }

    Remove-Variable adminPassword, databasePassword, escapedPassword -ErrorAction SilentlyContinue
}
