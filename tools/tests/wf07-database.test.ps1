#Requires -Version 7.0
# Exercises native invocation control flow with a psql-compatible stub; actual
# PostgreSQL DDL/persistence behavior is tested separately in isolated CI.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$scriptPath = Join-Path $PSScriptRoot '../wf07-database.ps1'
$temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null = New-Item $temp -ItemType Directory
$psql = Join-Path $temp 'psql-stub.ps1'
@'
$arguments = @($args)
$global:LASTEXITCODE = 0
if ($global:Wf07DbMock.Fail) {
    $global:LASTEXITCODE = 23
    Write-Output "simulated native failure $env:PGPASSWORD"
    return
}
if ($arguments -notcontains 'ON_ERROR_STOP=1' -or $arguments -notcontains '-X' -or $env:PGSSLMODE -ne 'require') {
    throw 'Unsafe psql invocation.'
}
$index = [array]::IndexOf($arguments, '--file')
if ($index -ge 0) {
    $file = Split-Path $arguments[$index + 1] -Leaf
    $version = [int]$file.Substring(0, 3)
    if ($version -ne $global:Wf07DbMock.Version + 1) { throw 'Applied migration was replayed or order is wrong.' }
    $global:Wf07DbMock.Version = $version
    $global:Wf07DbMock.Writes.Add($version)
    return
}
$index = [array]::IndexOf($arguments, '--command')
if ($index -lt 0 -or $arguments[$index + 1] -notmatch 'BEGIN READ ONLY') { throw 'Inspection is not read-only.' }
$v = $global:Wf07DbMock.Version
[ordered]@{
    database='waf_triage'; databaseUser='waf_triage_agent'; transactionReadOnly=$true
    requiredSchemaVersion=10; appliedVersions=@(1..$v); missingVersions=@(1..10 | Where-Object { $_ -gt $v })
    objects=@([ordered]@{version=5;name='required';present=(-not $global:Wf07DbMock.Drift);executable=$true})
    ready=($v -eq 10 -and -not $global:Wf07DbMock.Drift)
} | ConvertTo-Json -Depth 10 -Compress
'@ | Set-Content $psql -Encoding utf8
function Assert-True([bool]$Value, [string]$Message) { if (-not $Value) { throw $Message } }
function Reset-Mock([int]$Version) {
    $global:Wf07DbMock = @{Version=$Version;Fail=$false;Drift=$false;Writes=[System.Collections.Generic.List[int]]::new()}
}
function Expect-Failure([scriptblock]$Code, [string]$Pattern) {
    try { & $Code | Out-Null; throw 'Expected failure did not occur.' }
    catch {
        Assert-True ($_.Exception.Message -match $Pattern) $_.Exception.Message
        Assert-True (-not $_.Exception.Message.Contains('never-print-db-secret')) 'Database password leaked.'
    }
}
$before = @{}
foreach ($name in @('PGPASSWORD','PGSSLMODE','PGCONNECT_TIMEOUT','PGOPTIONS','PGCLIENTENCODING','PGAPPNAME','WAF_TRIAGE_DB_PASSWORD')) {
    $before[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}
try {
    $env:WAF_TRIAGE_DB_PASSWORD = 'never-print-db-secret'
    $env:PGSSLMODE = 'verify-full'
    $env:PGOPTIONS = 'previous-option'
    Reset-Mock 5
    $state = & $scriptPath -Action Inspect -PsqlPath $psql
    Assert-True (-not $state.Ready -and $global:Wf07DbMock.Writes.Count -eq 0) 'Inspect wrote or incorrectly reported readiness.'
    $null = & $scriptPath -Action Migrate -WhatIf -PsqlPath $psql
    Assert-True ($global:Wf07DbMock.Writes.Count -eq 0) 'WhatIf wrote migrations.'
    $state = & $scriptPath -Action Migrate -PsqlPath $psql
    Assert-True ($state.Ready -and ($global:Wf07DbMock.Writes -join ',') -eq '6,7,8,9,10') 'Missing migrations not applied in order.'
    $null = & $scriptPath -Action Migrate -PsqlPath $psql
    Assert-True ($global:Wf07DbMock.Writes.Count -eq 5) 'Already applied migration was replayed.'
    Assert-True ($env:PGSSLMODE -eq 'verify-full' -and $env:PGOPTIONS -eq 'previous-option') 'Environment was not restored.'
    Reset-Mock 3
    Expect-Failure { & $scriptPath -Action Migrate -PsqlPath $psql } '001-005 are incomplete'
    Reset-Mock 9; $global:Wf07DbMock.Drift = $true
    Expect-Failure { & $scriptPath -Action Migrate -PsqlPath $psql } 'schema drift'
    Assert-True ($global:Wf07DbMock.Writes.Count -eq 0) 'Schema drift should block before migration.'
    Reset-Mock 9; $global:Wf07DbMock.Fail = $true
    Expect-Failure { & $scriptPath -Action Inspect -PsqlPath $psql } 'exit 23'
    Assert-True ($env:PGSSLMODE -eq 'verify-full' -and $env:PGOPTIONS -eq 'previous-option') 'Failure did not restore environment.'
    Write-Host 'WF-07 database read-only, migration-order, resumability, exit-code and environment checks passed.'
} finally {
    foreach ($name in $before.Keys) { [Environment]::SetEnvironmentVariable($name, $before[$name], 'Process') }
    Remove-Variable Wf07DbMock -Scope Global -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $temp -Recurse -Force
}
