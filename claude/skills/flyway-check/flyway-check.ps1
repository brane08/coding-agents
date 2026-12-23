#Requires -Version 5.1
# Usage: flyway-check.ps1 [database] [module]
# Database precedence: argument > $env:DB_NAME > "prore". User: $env:DB_USER > "postgres".
# $env:DB_URL is used only when no database argument is given. Local hosts only. Local DBs use trust auth: no password handling.
# Maven runs from the project root ($env:CLAUDE_PROJECT_DIR, else the current directory);
# set FLYWAY_MODULE to a module path to pass -pl <module> -am; otherwise -N (root only).
Import-Module AgentCommon -Force -ErrorAction SilentlyContinue
if (-not (Get-Module AgentCommon)) { Import-Module (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'lib/Common.psm1') -Force }

$log = Get-SkillLog 'flyway-check'
$proj = Get-ProjectDir
Set-Location -LiteralPath $proj -ErrorAction Stop

$arg = if ($args.Count -gt 0) { [string]$args[0] } else { '' }
$dbName = if ($arg -ne '') { $arg } elseif ($env:DB_NAME) { $env:DB_NAME } else { 'prore' }
$dbHost = if ($env:DB_HOST) { $env:DB_HOST } else { 'localhost' }
$dbPort = if ($env:DB_PORT) { $env:DB_PORT } else { '5432' }
$default = "jdbc:postgresql://${dbHost}:${dbPort}/${dbName}"
$dbUrl = if ($arg -eq '' -and $env:DB_URL) { $env:DB_URL } else { $default }
$dbUser = if ($env:DB_USER) { $env:DB_USER } else { 'postgres' }

if ($dbUrl -notmatch '^jdbc:postgresql://(localhost|127\.0\.0\.1|\[::1\])(:\d+)?/[A-Za-z0-9_.-]*(\?\S*)?$' -or $dbUrl -match 'host=') {
    Write-Host 'ERROR: flyway-check only reads a local database (localhost, 127.0.0.1, ::1); check DB_URL / DB_HOST'
    exit 2
}

if ($args.Count -gt 1 -and [string]$args[1] -ne '') { $env:FLYWAY_MODULE = [string]$args[1] }
$mvnArgs = @('flyway:info')
if ($env:FLYWAY_MODULE) {
    if ($env:FLYWAY_MODULE -cnotmatch '^[A-Za-z0-9._,:/-]+$') { Write-Host "ERROR: invalid FLYWAY_MODULE: $($env:FLYWAY_MODULE)"; exit 2 }
    $mvnArgs += @('-pl', $env:FLYWAY_MODULE, '-am')
}
else { $mvnArgs += '-N' }
$mvnArgs += @("-Dflyway.url=$dbUrl", "-Dflyway.user=$dbUser")

$r = Invoke-Logged 'mvn' $mvnArgs -Quiet
Write-Utf8File $log (($r.Lines -join "`n") + "`n")
$out = @($r.Lines | Where-Object { $_ -match 'Version|State|Pending|current|Failed|Checksum|Migrations|Validate' } | Where-Object { $_ -cnotmatch '^\[INFO\] ---' })
$out | ForEach-Object { Write-Host $_ }
if ($r.Code -ne 0) {
    Write-Host "flyway-check: mvn exited $($r.Code); errors:"
    @($r.Lines | Where-Object { $_ -cmatch '^\[ERROR\]' } | Select-Object -First 20) | ForEach-Object { Write-Host $_ }
    Write-Host "(full log: $log)"
    exit $r.Code
}
if ($out.Count -eq 0) { Write-Host "flyway-check: no migration info in output (full log: $log)"; exit 1 }
exit 0
