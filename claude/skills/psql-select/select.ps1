#Requires -Version 5.1
# Auto-approved wrapper for read-only psql queries.
# Allows a single SELECT, EXPLAIN, SHOW or WITH statement via one -c.
# Exits 1 (blocked) for anything else; the server also enforces read-only.
#
# Usage: select.ps1 "<sql>" | select.ps1 <db> "<sql>". Nothing else is accepted: psql options and
# conninfo strings can lift the read-only setting, run shell commands or reach other hosts.
# Always localhost, unaligned tuples-only. User: $env:PSQL_SELECT_USER (default postgres). The
# checks below cannot stop every server function a superuser can call: use a read-only role
# (readonly-role.sql) and set PSQL_SELECT_USER to it.
$a = @($args | ForEach-Object { [string]$_ })

function Stop-Usage {
    [Console]::Error.WriteLine('psql-select: usage: select.ps1 "<sql>" | select.ps1 <db> "<sql>" (no psql options; use plain psql)')
    exit 1
}
function Stop-Blocked([string]$Why) {
    [Console]::Error.WriteLine("psql-select: blocked -- $Why")
    exit 1
}

$db = 'prore'
if ($a.Count -eq 1) { $sql = $a[0] } elseif ($a.Count -eq 2) { $db = $a[0]; $sql = $a[1] } else { Stop-Usage }
if ($db -cnotmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]*$') { Stop-Usage }
if ([string]::IsNullOrEmpty($sql) -or $sql.StartsWith('-')) { Stop-Usage }
$user = if ($env:PSQL_SELECT_USER) { $env:PSQL_SELECT_USER } else { 'postgres' }
if ($user -cnotmatch '^[A-Za-z0-9_]+$') { Stop-Usage }
foreach ($n in 'PGHOSTADDR', 'PGSERVICE', 'PGSERVICEFILE') { Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
$a = @('-h', 'localhost', '-U', $user, '-d', $db, '-A', '-t', '-c', $sql)

$body = $sql.Trim()
if ($body.EndsWith(';')) { $body = $body.Substring(0, $body.Length - 1) }
if ($body.Contains(';')) {
    [Console]::Error.WriteLine("psql-select: blocked -- multiple statements (';') not allowed. Use plain psql.")
    exit 1
}

$first = ($body.ToUpperInvariant() -split '[\s(]', 2)[0]
if ($first -cnotmatch '^(SELECT|EXPLAIN|SHOW|WITH)$') {
    [Console]::Error.WriteLine("psql-select: blocked -- SQL starts with '$first', not a read-only statement. Use plain psql.")
    exit 1
}

$upper = $body.ToUpperInvariant()
foreach ($bad in 'SET_CONFIG', 'PG_READ_', 'PG_LS_', 'PG_STAT_FILE', 'PG_TERMINATE_BACKEND', 'PG_CANCEL_BACKEND', 'PG_RELOAD_CONF',
                 'PG_ROTATE_LOGFILE', 'PG_SWITCH_WAL', 'PG_PROMOTE', 'LO_IMPORT', 'LO_EXPORT', 'DBLINK') {
    if ($upper.Contains($bad)) {
        Stop-Blocked "function that can change settings, read server files, reach other servers or end sessions ($bad). Use plain psql."
    }
}

$ro = '-c default_transaction_read_only=on'
$env:PGOPTIONS = if ($env:PGOPTIONS) { $env:PGOPTIONS + ' ' + $ro } else { $ro }
Import-Module AgentCommon -Force -ErrorAction SilentlyContinue
if (-not (Get-Module AgentCommon)) { Import-Module (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'lib/Common.psm1') -Force }
$native = Format-NativeArgs (@('-X') + $a)
& psql @native
exit $LASTEXITCODE
