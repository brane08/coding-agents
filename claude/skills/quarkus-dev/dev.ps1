#Requires -Version 5.1
# Starts `mvn quarkus:dev` in the background and waits up to 60s for startup.
# Usage: dev.ps1 [port] [module-dir]. Env: CLAUDE_PROJECT_DIR (project root, default cwd), QUARKUS_PORT (wins over the argument; default 8080).
# Logs: <project>/.claude/logs/quarkus-dev.log (stdout), quarkus-dev.err.log (stderr).
Import-Module AgentCommon -Force -ErrorAction SilentlyContinue
if (-not (Get-Module AgentCommon)) { Import-Module (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'lib/Common.psm1') -Force }

$log = Get-SkillLog 'quarkus-dev'
$errLog = $log -replace '\.log$', '.err.log'
$proj = Get-ProjectDir
Set-Location -LiteralPath $proj -ErrorAction Stop
# optional 2nd arg: module directory inside the project to run from
if ($args.Count -gt 1 -and [string]$args[1] -ne '') {
    $sub = [string]$args[1]
    if ([System.IO.Path]::IsPathRooted($sub) -or $sub -match '(^|[\\/])\.\.([\\/]|$)') { Write-Host "ERROR: module dir must be a relative path inside the project: $sub"; exit 2 }
    Set-Location -LiteralPath $sub -ErrorAction Stop
    $log = Get-SkillLog 'quarkus-dev'
}

$port = if ($env:QUARKUS_PORT) { $env:QUARKUS_PORT } elseif ($args.Count -gt 0) { [string]$args[0] } else { '8080' }
if ($port -cnotmatch '^[0-9]{2,5}$') { Write-Host "ERROR: invalid port: $port"; exit 2 }

function Get-PortOwner {
    if (Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue) {
        return , @(Get-NetTCPConnection -LocalPort ([int]$port) -State Listen -ErrorAction SilentlyContinue | ForEach-Object { $_.OwningProcess } | Sort-Object -Unique)
    }
    if (Get-Command lsof -ErrorAction SilentlyContinue) {
        return , @((& lsof -ti "tcp:$port" '-sTCP:LISTEN' 2>$null) | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
    }
    return , @()
}

function Get-CommandLineOf {
    param([int]$Id)
    if (Test-WindowsHost) {
        $c = Get-CimInstance Win32_Process -Filter "ProcessId=$Id" -ErrorAction SilentlyContinue
        if ($c) { return [string]$c.CommandLine }
        return ''
    }
    return [string](& ps -o 'args=' -p $Id 2>$null)
}

# Stop a previous quarkus:dev on that port; refuse to kill anything else
$existing = Get-PortOwner
foreach ($p in $existing) {
    $line = Get-CommandLineOf $p
    if ($line -cnotmatch 'quarkus|maven|mvn|plexus-classworlds') {
        Write-Host "ERROR: port $port is used by PID $p ($line), not a quarkus/maven process; not killing it."
        exit 1
    }
}
if ($existing.Count -gt 0) {
    Write-Host ("Stopping existing quarkus process on port $port (PID " + ($existing -join ' ') + ')')
    foreach ($p in $existing) { Stop-Process -Id $p -Force -ErrorAction SilentlyContinue }
    for ($i = 0; $i -lt 10 -and (Get-PortOwner).Count -gt 0; $i++) { Start-Sleep -Seconds 1 }
}

$mvn = Get-Command mvn -ErrorAction SilentlyContinue
if ($null -eq $mvn) { Write-Host 'ERROR: mvn not found on PATH'; exit 1 }

$sp = @{
    FilePath               = $mvn.Source
    ArgumentList           = @('quarkus:dev', "-Dquarkus.http.port=$port", '-Dquarkus.live-reload.enabled=true')
    RedirectStandardOutput = $log
    RedirectStandardError  = $errLog
    PassThru               = $true
}
if (Test-WindowsHost) { $sp.WindowStyle = 'Hidden' }
$proc = Start-Process @sp
Write-Host "PID: $($proc.Id)"

function Read-Logs {
    $all = @()
    foreach ($f in @($log, $errLog)) {
        if (Test-Path -LiteralPath $f) {
            try {
                $fs = New-Object System.IO.FileStream($f, 'Open', 'Read', 'ReadWrite')
                $sr = New-Object System.IO.StreamReader($fs)
                $all += @(($sr.ReadToEnd()) -split '\r?\n')
                $sr.Dispose()
            } catch { }
        }
    }
    return , $all
}

for ($i = 0; $i -lt 60; $i++) {
    $lines = Read-Logs
    if (@($lines | Where-Object { $_ -match 'Listening on:' }).Count -gt 0) { break }
    if ($proc.HasExited) {
        Write-Host 'Process exited unexpectedly. Last log lines:'
        $lines | Select-Object -Last 20 | ForEach-Object { Write-Host $_ }
        exit 1
    }
    Start-Sleep -Seconds 1
}

Write-Host ''
$hits = @((Read-Logs) | Where-Object { $_ -match 'Listening on:|Dev UI available at|started in|Quarkus .* started' })
if ($hits.Count -gt 0) { $hits | ForEach-Object { Write-Host $_ } }
else {
    Write-Host "Not listening after 60s (PID $($proc.Id) still running). Errors so far:"
    @((Read-Logs) | Where-Object { $_ -cmatch 'ERROR|Exception|FAILURE' } | Select-Object -Last 10) | ForEach-Object { Write-Host $_ }
    Write-Host "Full log: $log"
}
exit 0
