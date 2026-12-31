#Requires -Version 7.0
<#
.SYNOPSIS
Inspects WF-07 database prerequisites or applies ONLY missing release migrations.
.DESCRIPTION
Default is read-only Inspect. Migrate requires the existing waf_triage database,
owner waf_triage_agent, and migrations 001-005. It never resets a database,
changes a password, replays an applied migration, or loads synthetic test rows.
Each migration is transactional; after failure, rerun to resume missing versions.
The password comes from WAF_TRIAGE_DB_PASSWORD, existing PGPASSWORD, or a secure
interactive prompt. Temporary libpq environment settings are restored in finally.
.PARAMETER Action
Inspect (default) or Migrate. Migrate supports -WhatIf.
.PARAMETER PsqlPath
Optional explicit psql executable. Otherwise PATH and standard Windows
PostgreSQL installation folders are searched.
.EXAMPLE
.\tools\wf07-database.ps1 -Action Inspect
.EXAMPLE
.\tools\wf07-database.ps1 -Action Migrate -WhatIf
.EXAMPLE
.\tools\wf07-database.ps1 -Action Migrate
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [ValidateSet('Inspect', 'Migrate')][string]$Action = 'Inspect',
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9.-]*$')]
    [string]$ServerFqdn = 'db.example.invalid',
    [ValidateRange(1, 65535)][int]$Port = 5432,
    [ValidateSet('waf_triage')][string]$DatabaseName = 'waf_triage',
    [ValidateSet('waf_triage_agent')][string]$DatabaseUsername = 'waf_triage_agent',
    [ValidateSet('require', 'verify-ca', 'verify-full')][string]$SslMode = 'require',
    [string]$PsqlPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$manifest = [ordered]@{
    6 = '006_paired_evaluation.sql'
    7 = '007_frozen_memory_snapshot.sql'
    8 = '008_idempotent_experiment_batch_finalization.sql'
    9 = '009_wf07_protocol_provenance.sql'
    10 = '010_wf07_release_integrity.sql'
}
$migrations = Join-Path $PSScriptRoot '../infra/database/migrations'
foreach ($file in $manifest.Values) {
    if (-not (Test-Path (Join-Path $migrations $file) -PathType Leaf)) { throw "Missing release source: $file" }
}
$preflight = Get-Content (Join-Path $PSScriptRoot 'sql/wf07-preflight.sql') -Raw
if (-not $PsqlPath) {
    $command = Get-Command psql -CommandType Application -ErrorAction SilentlyContinue
    if ($command) { $PsqlPath = $command.Source }
    elseif ($IsWindows -and $env:ProgramFiles) {
        $installations = @(Get-ChildItem (Join-Path $env:ProgramFiles 'PostgreSQL') -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^\d+(\.\d+)*$' } | Sort-Object { [version]($_.Name + '.0') } -Descending)
        foreach ($installation in $installations) {
            $candidate = Join-Path $installation.FullName 'bin/psql.exe'
            if (Test-Path $candidate -PathType Leaf) { $PsqlPath = $candidate; break }
        }
    }
}
if (-not $PsqlPath -or -not (Test-Path -LiteralPath $PsqlPath -PathType Leaf)) {
    throw 'psql was not found. Install PostgreSQL command-line tools or pass -PsqlPath to the installed psql.exe. No migration was attempted.'
}

function Invoke-Psql {
    param([Parameter(Mandatory)][ValidateSet('Query', 'File')][string]$Mode,
          [Parameter(Mandatory)][string]$Value)
    $arguments = @('-X', '-w', '-q', '-t', '-A', '-v', 'ON_ERROR_STOP=1',
        '--host', $ServerFqdn, '--port', [string]$Port,
        '--username', $DatabaseUsername, '--dbname', $DatabaseName)
    if ($Mode -eq 'Query') { $arguments += @('--command', $Value) }
    else { $arguments += @('--file', $Value) }
    # Every native exit code is checked. Do not use PowerShell's ErrorAction
    # preference as a substitute for checking native programs.
    $PSNativeCommandUseErrorActionPreference = $false
    $output = & $PsqlPath @arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        $detail = ($output | Out-String).Trim()
        if ($env:PGPASSWORD) { $detail = $detail.Replace($env:PGPASSWORD, '[REDACTED]') }
        throw "psql failed (exit $LASTEXITCODE). $detail"
    }
    return (($output | Where-Object { $_ -is [string] } | Out-String).Trim())
}
function Get-Readiness {
    $text = Invoke-Psql -Mode Query -Value ("BEGIN READ ONLY;`n" + $preflight + "`nCOMMIT;")
    try { $state = $text | ConvertFrom-Json -Depth 30 }
    catch { throw 'Database preflight did not return valid JSON.' }
    if ($state.database -cne $DatabaseName -or $state.databaseUser -cne $DatabaseUsername -or
        $state.transactionReadOnly -ne $true -or $state.requiredSchemaVersion -ne 10) {
        throw 'Unexpected database identity or read-only preflight contract.'
    }
    return $state
}

$names = @('PGPASSWORD', 'PGSSLMODE', 'PGCONNECT_TIMEOUT', 'PGOPTIONS', 'PGCLIENTENCODING', 'PGAPPNAME')
$previous = @{}
foreach ($name in $names) { $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
try {
    if (-not [string]::IsNullOrWhiteSpace($env:WAF_TRIAGE_DB_PASSWORD)) { $env:PGPASSWORD = $env:WAF_TRIAGE_DB_PASSWORD }
    if ([string]::IsNullOrWhiteSpace($env:PGPASSWORD)) {
        $secure = Read-Host 'Password for waf_triage_agent (not stored)' -AsSecureString
        $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        try { $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr); $secure.Dispose() }
    }
    $env:PGSSLMODE = $SslMode
    $env:PGCONNECT_TIMEOUT = '20'
    $env:PGCLIENTENCODING = 'UTF8'
    $env:PGAPPNAME = 'WF07-release-deployment'
    $env:PGOPTIONS = '-c statement_timeout=120000 -c lock_timeout=10000'
    $state = Get-Readiness
    $appliedNow = [System.Collections.Generic.List[int]]::new()
    if ($Action -eq 'Migrate') {
        if (@($state.missingVersions | Where-Object { $_ -le 5 }).Count -gt 0) {
            throw 'Base migrations 001-005 are incomplete. Initialize the thesis database before this release; no release migration was attempted.'
        }
        $broken = @($state.objects | Where-Object {
            $_.version -in $state.appliedVersions -and (-not $_.present -or -not $_.executable)
        })
        if ($broken.Count -gt 0) { throw "An already-recorded migration has missing/inaccessible objects: $($broken.name -join ', '). Investigate schema drift instead of blindly replaying migrations." }
        foreach ($entry in $manifest.GetEnumerator()) {
            $version = [int]$entry.Key
            $migrationFile = [string]$entry.Value
            if ($version -in $state.appliedVersions) { continue }
            if (-not $PSCmdlet.ShouldProcess("$DatabaseUsername@$ServerFqdn/$DatabaseName", "Apply missing $migrationFile")) { continue }
            $null = Invoke-Psql -Mode File -Value (Join-Path $migrations $migrationFile)
            $state = Get-Readiness
            if ($version -notin $state.appliedVersions) { throw "Migration $version exited without recording its version." }
            $appliedNow.Add($version)
        }
    }
    [pscustomobject]@{
        Database = $state.database
        DatabaseUser = $state.databaseUser
        RequiredSchemaVersion = 10
        AppliedVersions = @($state.appliedVersions)
        MissingVersions = @($state.missingVersions)
        AppliedThisInvocation = $appliedNow.ToArray()
        Ready = $state.ready
        ObjectChecks = $state.objects
        ReadOnlyInspection = $true
    }
    if ($Action -eq 'Migrate' -and -not $WhatIfPreference -and -not $state.ready) {
        throw 'WF-07 database is not ready. Review ObjectChecks/MissingVersions before synchronizing n8n.'
    }
} finally {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $previous[$name], 'Process') }
}
