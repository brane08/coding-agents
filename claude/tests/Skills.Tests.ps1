#Requires -Version 5.1
. (Join-Path $PSScriptRoot 'TestLib.ps1')
$skills = Join-Path (Split-Path -Parent $PSScriptRoot) 'skills'
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'lib/Common.psm1') -Force

$win = Test-WindowsHost
$root = New-TempDir
$stubDir = Join-Path $root 'stubs'
New-Item -ItemType Directory -Path $stubDir | Out-Null
$argsFile = Join-Path $root 'argv.txt'

# Stub executables record "args joined by space" (plus PGOPTIONS) to $env:STUB_OUT and print canned lines.
function New-Stub {
    param([string]$Name, [string[]]$Output)
    if ($win) {
        $body = "@echo off`r`necho %* > `"%STUB_OUT%`"`r`necho PGOPTIONS=%PGOPTIONS% >> `"%STUB_OUT%`"`r`n"
        foreach ($l in $Output) { $body += "echo $l`r`n" }
        $body += "exit /b %STUB_EXIT%`r`n"
        [System.IO.File]::WriteAllText((Join-Path $stubDir "$Name.cmd"), $body)
    } else {
        $f = Join-Path $stubDir $Name
        $body = "#!/bin/sh`necho `"`$*`" > `"`$STUB_OUT`"`necho `"PGOPTIONS=`$PGOPTIONS`" >> `"`$STUB_OUT`"`n"
        foreach ($l in $Output) { $body += "echo '$l'`n" }
        $body += "exit `${STUB_EXIT:-0}`n"
        [System.IO.File]::WriteAllText($f, $body)
        & chmod +x $f
    }
}
New-Stub 'mvn' @('[INFO] Tests run: 3, Failures: 0', '[INFO] Version  State  current', '[INFO] --- plugin', '[ERROR] boom')
New-Stub 'psql' @('1')

$pathSep = [System.IO.Path]::PathSeparator
$baseEnv = @{ PATH = ($stubDir + $pathSep + $env:PATH); STUB_OUT = $argsFile; STUB_EXIT = '0' }
function Env-With { param([hashtable]$Extra) $e = $baseEnv.Clone(); foreach ($k in $Extra.Keys) { $e[$k] = $Extra[$k] }; return $e }
# A .cmd stub's %* keeps the quotes Windows puts around an argument with spaces; the program never sees them.
function Last-Argv {
    $line = ([System.IO.File]::ReadAllLines($argsFile))[0].Trim()
    if ($win) { $line = $line -replace '(?<=^| )"([^"]*)"(?= |$)', '$1' }
    return $line
}

$proj = Join-Path $root 'proj'
New-Item -ItemType Directory -Path $proj | Out-Null

Write-Host 'psql-select'
$sel = Join-Path $skills 'psql-select/select.ps1'
$r = Invoke-Script $sel '' (Env-With @{}) @('select 1') $proj
Assert-Equal 0 $r.Code 'select short form exits 0'
Assert-Equal '-X -h localhost -U postgres -d prore -A -t -c select 1' (Last-Argv) 'short form builds psql args'
Assert-Match 'PGOPTIONS=.*default_transaction_read_only=on' ([System.IO.File]::ReadAllText($argsFile)) 'read-only forced via PGOPTIONS'
$r = Invoke-Script $sel '' (Env-With @{}) @('pagila', 'show server_version') $proj
Assert-Equal '-X -h localhost -U postgres -d pagila -A -t -c show server_version' (Last-Argv) 'db + sql form'
foreach ($bad in @('drop table x', 'select 1; select 2', 'delete from t')) {
    $r = Invoke-Script $sel '' (Env-With @{}) @($bad) $proj
    Assert-True ($r.Code -eq 1 -and $r.Err -match 'blocked') "blocked: $bad"
}
$conn = 'dbname=prore options=-cdefault_transaction_read_only=off'
foreach ($case in @(@('-h', 'localhost', '-Atc', 'select 1'), @('-d', 'x', '-f', 'a.sql'), @('-d', 'x', '-c', 'select 1', '-c', 'select 2'),
        @('-c', 'select 1', $conn), @('-AcDROP TABLE t', '-c', 'select 1'), @('-Af', 'evil.sql', '-c', 'select 1'), @('--hos=remote', '-c', 'select 1'),
        @($conn, 'select 1'), @('host=remote', 'select 1'), @('db', '-Af'))) {
    if (Test-Path $argsFile) { Remove-Item $argsFile }
    $r = Invoke-Script $sel '' (Env-With @{}) $case $proj
    Assert-True ($r.Code -eq 1 -and -not (Test-Path $argsFile)) ("never reaches psql: " + ($case -join ' '))
}
$r = Invoke-Script $sel '' (Env-With @{ PSQL_SELECT_USER = 'claude_ro' }) @('select 1') $proj
Assert-Match '-U claude_ro ' (Last-Argv) 'PSQL_SELECT_USER picks the role'

Write-Host 'mvn-test'
$tst = Join-Path $skills 'mvn-test/test.ps1'
$e = Env-With @{ CLAUDE_PROJECT_DIR = $proj }
$r = Invoke-Script $tst '' $e @('mod-a', 'FooTest') $proj
Assert-Equal 0 $r.Code 'test.ps1 exits 0'
Assert-Equal 'verify -pl mod-a -am -Dtest=FooTest -Dit.test=FooTest -DfailIfNoTests=false -Dsurefire.failIfNoSpecifiedTests=false -Dfailsafe.failIfNoSpecifiedTests=false' (Last-Argv) 'module+class args'
Assert-Match '--- TESTS PASSED in \d+s ---' $r.Out 'passed banner'
Assert-True (Test-Path (Join-Path $proj '.claude/logs/mvn-test.log')) 'log written under project .claude/logs'
Assert-Equal '*' (([System.IO.File]::ReadAllText((Join-Path $proj '.claude/logs/.gitignore'))).Trim()) 'log dir self-ignoring'
$r = Invoke-Script $tst '' $e @('--summary') $proj
Assert-Equal 2 $r.Code 'flags rejected'
$r = Invoke-Script $tst '' $e @('bad module!') $proj
Assert-Equal 2 $r.Code 'invalid module rejected'
$r = Invoke-Script $tst '' (Env-With @{ CLAUDE_PROJECT_DIR = $proj; STUB_EXIT = '1' }) @('mod-a') $proj
Assert-True ($r.Code -eq 1 -and $r.Out -match '--- TESTS FAILED') 'failure propagates exit code'
$reactor = Join-Path $root 'reactor'
New-Item -ItemType Directory -Path $reactor | Out-Null
[System.IO.File]::WriteAllText((Join-Path $reactor 'pom.xml'), '<project><modules><module>a</module></modules></project>')
$r = Invoke-Script $tst '' (Env-With @{ CLAUDE_PROJECT_DIR = $reactor }) @() $reactor
Assert-True ($r.Code -eq 1 -and $r.Out -match 'At reactor root') 'reactor root requires module'

Write-Host 'mvn-build'
$bld = Join-Path $skills 'mvn-build/build.ps1'
$eb = Env-With @{ CLAUDE_PROJECT_DIR = $proj; PULL_SOURCES = '0' }
$r = Invoke-Script $bld '' $eb @('-pl', 'mod-a', '-Dfoo.bar=1') $proj
Assert-Equal 'clean package -pl mod-a -am -DskipTests -Dfoo.bar=1' (Last-Argv) 'dotted -D arg passes intact'
$r = Invoke-Script $bld '' $eb @('--reactor') $proj
Assert-Equal 'clean package -DskipTests -T1C' (Last-Argv) 'reactor build args'
$r = Invoke-Script $bld '' (Env-With @{ CLAUDE_PROJECT_DIR = $proj; STUB_EXIT = '1' }) @('mod-a') $proj
Assert-True ($r.Code -eq 1 -and $r.Out -match '--- BUILD FAILED' -and $r.Out -match '\[ERROR\] boom') 'build failure lists [ERROR] lines'

$bp = Join-Path $root 'buildproj'
New-Item -ItemType Directory -Path $bp | Out-Null
$ebp = Env-With @{ CLAUDE_PROJECT_DIR = $bp }
$r = Invoke-Script $bld '' $ebp @('-pl', 'mod-a') $bp
Assert-Equal '-B -q dependency:sources -Dmdep.failOnMissingClassifierArtifact=false -pl mod-a -am' (Last-Argv) 'build pulls dependency sources after success'
Assert-True (Test-Path (Join-Path $bp '.claude/logs/.sources-stamp')) 'sources stamp written'
$r = Invoke-Script $bld '' $ebp @('-pl', 'mod-a') $bp
Assert-Equal 'clean package -pl mod-a -am -DskipTests' (Last-Argv) 'sources not re-pulled while poms unchanged'

Write-Host 'pull-sources'
$pull = Join-Path $skills 'pull-sources/pull.ps1'
$fakeHome = Join-Path $root 'home'
New-Item -ItemType Directory -Path $fakeHome | Out-Null
$pp = Join-Path $root 'pullproj'
New-Item -ItemType Directory -Path $pp | Out-Null
$pe = Env-With @{ CLAUDE_PROJECT_DIR = $pp; HOME = $fakeHome; USERPROFILE = $fakeHome }
$r = Invoke-Script $pull '' $pe @('bad gav') $pp
Assert-Equal 2 $r.Code 'invalid GAV rejected'
$r = Invoke-Script $pull '' $pe @('g.a:b:1.0') $pp
Assert-Equal '-B -q dependency:get -Dartifact=g.a:b:1.0:jar:sources -Dtransitive=false' (Last-Argv) 'dependency:get args'
Assert-True ($r.Code -eq 1 -and $r.Out -match 'attempt 1/2 failed') 'no jar after mvn -> attempt 1 failed'
$r = Invoke-Script $pull '' $pe @('g.a:b:1.0') $pp
Assert-True ($r.Code -eq 1 -and $r.Out -match 'attempt 2/2 failed') 'attempt 2 failed'
$r = Invoke-Script $pull '' $pe @('g.a:b:1.0') $pp
Assert-True ($r.Code -eq 3 -and $r.Out -match 'limit 2') 'third attempt refused'
Assert-Equal 2 (@(Get-Content -LiteralPath (Join-Path $pp '.claude/logs/pull-sources.log') | Where-Object { $_ -match ' g\.a:b:1\.0 FAIL$' }).Count) 'two FAIL lines logged'
$jarDir = Join-Path $fakeHome '.m2/repository/g/a/c/2.0'
New-Item -ItemType Directory -Path $jarDir -Force | Out-Null
[System.IO.File]::WriteAllText((Join-Path $jarDir 'c-2.0-sources.jar'), 'x')
$r = Invoke-Script $pull '' $pe @('g.a:c:2.0') $pp
Assert-True ($r.Code -eq 0 -and $r.Out -match 'already present') 'existing sources jar short-circuits'

Write-Host 'flyway-check'
$fw = Join-Path $skills 'flyway-check/flyway-check.ps1'
$r = Invoke-Script $fw '' $e @() $proj
Assert-Equal 'flyway:info -N -Dflyway.url=jdbc:postgresql://localhost:5432/prore -Dflyway.user=postgres' (Last-Argv) 'default flyway args'
Assert-True ($r.Out -match 'Version' -and $r.Out -notmatch '---' -and $r.Out -notmatch 'boom') 'output filtered'
$r = Invoke-Script $fw '' (Env-With @{ CLAUDE_PROJECT_DIR = $proj; FLYWAY_MODULE = 'm/x' }) @('other') $proj
Assert-Equal 'flyway:info -pl m/x -am -Dflyway.url=jdbc:postgresql://localhost:5432/other -Dflyway.user=postgres' (Last-Argv) 'module + db argument'

Write-Host 'ng-verify'
$ng = Join-Path $skills 'ng-verify/verify.ps1'
$r = Invoke-Script $ng '' $e @($proj) $proj
Assert-True ($r.Code -eq 1 -and $r.Out -match 'not an Angular app root') 'non-angular dir rejected'

Write-Host 'guarded-fs'
$gf = Join-Path $skills 'guarded-fs/guarded-fs.ps1'
$w = Join-Path $root 'work'
New-Item -ItemType Directory -Path (Join-Path $w 'sub'), (Join-Path $w '.git') -Force | Out-Null
[System.IO.File]::WriteAllText((Join-Path $w 'a.txt'), 'a')
[System.IO.File]::WriteAllText((Join-Path $w 'sub/b.txt'), 'b')
[System.IO.File]::WriteAllText((Join-Path $root 'outside.txt'), 'o')
$r = Invoke-Script $gf '' @{} @('cp', 'a.txt', 'c.txt') $w
Assert-True ($r.Code -eq 0 -and (Test-Path (Join-Path $w 'c.txt'))) 'cp inside ok'
$r = Invoke-Script $gf '' @{} @('cp', '-r', 'sub', 'sub2') $w
Assert-True ($r.Code -eq 0 -and (Test-Path (Join-Path $w 'sub2/b.txt'))) 'cp -r dir ok'
$r = Invoke-Script $gf '' @{} @('mv', 'c.txt', 'd.txt') $w
Assert-True ($r.Code -eq 0 -and (Test-Path (Join-Path $w 'd.txt')) -and -not (Test-Path (Join-Path $w 'c.txt'))) 'mv inside ok'
$r = Invoke-Script $gf '' @{} @('rm', 'd.txt', 'sub2') $w
Assert-True ($r.Code -eq 0 -and -not (Test-Path (Join-Path $w 'd.txt')) -and -not (Test-Path (Join-Path $w 'sub2'))) 'rm file + dir ok'
foreach ($case in @(@('rm', '../outside.txt'), @('rm', '.'), @('rm', '.git'), @('rm', '.git/config'), @('mv', 'a.txt', '../moved.txt'), @('mv', '../outside.txt', 'in.txt'), @('cp', '../outside.txt', 'in.txt'), @('cp', 'a.txt', '../x.txt'), @('cp', '-X', 'a.txt', 'z.txt'), @('mv', 'a.txt', 'nodir/a.txt'))) {
    $r = Invoke-Script $gf '' @{} $case $w
    Assert-True ($r.Code -eq 1 -and $r.Err -match 'guarded-fs|usage|blocked') ("blocked: " + ($case -join ' '))
}
Assert-True ((Test-Path (Join-Path $root 'outside.txt')) -and (Test-Path (Join-Path $w 'a.txt')) -and (Test-Path (Join-Path $w '.git'))) 'blocked ops left files untouched'
$r = Invoke-Script $gf '' @{} @('cp', 'sub', 'copy') $w
Assert-Equal 1 $r.Code 'cp dir without -r fails'

$r = Invoke-Script $gf '' @{} @('rm', 'GIT~1') $w
Assert-Equal 1 $r.Code 'rm of 8.3 short name of .git blocked'

$linkType = if ($win) { 'Junction' } else { 'SymbolicLink' }
$outDir = Join-Path $root 'outdir'
New-Item -ItemType Directory -Path $outDir | Out-Null
[System.IO.File]::WriteAllText((Join-Path $outDir 'keep.txt'), 'k')
New-Item -ItemType $linkType -Path (Join-Path $w 'dirlink') -Target $outDir | Out-Null
$r = Invoke-Script $gf '' @{} @('rm', 'dirlink') $w
Assert-True ($r.Code -eq 0 -and -not (Test-Path (Join-Path $w 'dirlink')) -and (Test-Path (Join-Path $outDir 'keep.txt'))) 'rm of dir link removes only the link'
New-Item -ItemType Directory -Path (Join-Path $w 'tree') | Out-Null
New-Item -ItemType $linkType -Path (Join-Path $w 'tree/nested') -Target $outDir | Out-Null
$r = Invoke-Script $gf '' @{} @('rm', 'tree') $w
Assert-True ($r.Code -eq 0 -and -not (Test-Path (Join-Path $w 'tree')) -and (Test-Path (Join-Path $outDir 'keep.txt'))) 'rm of tree containing a link never descends into the link target'

if (-not $win) {
    & ln -s (Join-Path $root 'outside.txt') (Join-Path $w 'link.txt')
    $r = Invoke-Script $gf '' @{} @('cp', 'a.txt', 'link.txt') $w
    Assert-True ($r.Code -eq 1 -and $r.Err -match 'outside working dir') 'destination symlink judged by target'
}

$r = Invoke-Script $gf '' @{} @('cp', 'a.txt', 'sub/b.txt', 'a.txt') $w
Assert-True ($r.Code -eq 1 -and $r.Err -match 'not a directory') 'cp of several sources onto a file is refused'
$r = Invoke-Script $gf '' @{} @('cp', '-a', 'sub', 'suba') $w
Assert-True ($r.Code -eq 0 -and (Test-Path (Join-Path $w 'suba/b.txt'))) 'cp -a copies a directory'
foreach ($n in 'w1.tmp', 'w2.tmp') { [System.IO.File]::WriteAllText((Join-Path $w $n), 'x') }
$r = Invoke-Script $gf '' @{} @('rm', '*.tmp') $w
Assert-True ($r.Code -eq 0 -and @(Get-ChildItem -LiteralPath $w -Filter '*.tmp').Count -eq 0) 'rm expands wildcards'

$r = Invoke-Script (Join-Path $skills 'mvn-build/build.ps1') '' @{ CLAUDE_PROJECT_DIR = $w } @('-pl') $w
Assert-True ($r.Code -eq 2 -and $r.Out -match 'needs a module name') 'build -pl without a module is a usage error'
$dev = Join-Path $skills 'quarkus-dev/dev.ps1'
foreach ($case in @(@('1', ''), @('abc', ''), @('8099', 'x'))) {
    $r = Invoke-Script $dev '' @{ CLAUDE_PROJECT_DIR = $w; QUARKUS_PORT = $case[1] } @($case[0]) $w
    Assert-True ($r.Code -eq 2 -and $r.Out -match 'invalid port') ("dev rejects port arg=" + $case[0] + " env=" + $case[1])
}
$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
$listener.Start()
$busy = [string]$listener.LocalEndpoint.Port
if ((Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue) -or (Get-Command lsof -ErrorAction SilentlyContinue)) {
    $r = Invoke-Script $dev '' @{ CLAUDE_PROJECT_DIR = $w; QUARKUS_PORT = $busy } @() $w
    Assert-True ($r.Code -eq 1 -and $r.Out -match 'not killing it') 'dev does not kill a non-maven process on the port'
} else { Write-Host '  skip dev port-owner check (no Get-NetTCPConnection/lsof)' }
$listener.Stop()

$esc = Join-Path $root 'esc'
New-Item -ItemType Directory -Path (Join-Path $esc 'w/src'), (Join-Path $esc 'w/dst/src'), (Join-Path $esc 'out/sub') -Force | Out-Null
$ew = Join-Path $esc 'w'
[System.IO.File]::WriteAllText((Join-Path $esc 'out/victim'), 'keep')
[System.IO.File]::WriteAllText((Join-Path $ew 'src/f'), 'new')
New-Item -ItemType $linkType -Path (Join-Path $ew 'link') -Target (Join-Path $esc 'out/sub') | Out-Null
$r = Invoke-Script $gf '' @{} @('rm', 'link/../victim') $ew
Assert-True ($r.Code -eq 1 -and (Test-Path (Join-Path $esc 'out/victim'))) 'rm through link/.. is refused'
New-Item -ItemType $linkType -Path (Join-Path $ew 'dst/src/nested') -Target (Join-Path $esc 'out') | Out-Null
$r = Invoke-Script $gf '' @{} @('cp', '-r', 'src', 'dst') $ew
Assert-True ($r.Code -eq 1 -and $r.Err -match 'outside working dir') 'cp -r into a tree with an outward link is refused'
$r = Invoke-Script $gf '' @{} @('cp', '-r', 'dst', 'copy') $ew
Assert-True ($r.Code -eq 1) 'cp -r from a tree with an outward link is refused'
$r = Invoke-Script $gf '' @{} @('cp', '-rL', 'src', 'copy2') $ew
Assert-True ($r.Code -eq 1) 'cp -L is not supported'

if ($win) {
    $r = Invoke-Script (Join-Path $skills 'mvn-build/build.ps1') '' (Env-With @{ CLAUDE_PROJECT_DIR = $proj }) @('mod', '-Dx=a&calc') $proj
    Assert-True ($r.Code -eq 2 -and $r.Out -match 'refusing to pass') 'cmd metacharacters never reach mvn.cmd'
}

Write-Host 'guarded-fs secrets and failures'
$sf = Join-Path $root 'sf'
New-Item -ItemType Directory -Path (Join-Path $sf 'cfg') -Force | Out-Null
foreach ($n in '.env', 'cfg/server.key', '.env.example', 'a', 'b') { [System.IO.File]::WriteAllText((Join-Path $sf $n), $n) }
foreach ($case in @(@('cp', '.env', 'notes.txt'), @('mv', '.env', 'notes.txt'), @('cp', '-r', 'cfg', 'copy'))) {
    $r = Invoke-Script $gf '' @{} $case $sf
    Assert-True ($r.Code -eq 1 -and $r.Err -match 'secret') ("secret refused: " + ($case -join ' '))
}
$r = Invoke-Script $gf '' @{} @('cp', '.env.example', 'sample') $sf
Assert-Equal 0 $r.Code '.env.example may be copied'
$r = Invoke-Script $gf '' @{} @('cp', 'missing', 'x') $sf
Assert-True ($r.Code -ne 0) 'failed cp exits non-zero'
$r = Invoke-Script $gf '' @{} @('cp', '-n', 'a', 'b') $sf
Assert-Equal 'b' ([System.IO.File]::ReadAllText((Join-Path $sf 'b'))) 'cp -n keeps the target'

Write-Host 'runner guards'
$bld = Join-Path $skills 'mvn-build/build.ps1'
foreach ($case in @(@('mod', '-P', 'native'), @('mod', 'other'))) {
    if (Test-Path $argsFile) { Remove-Item $argsFile }
    $r = Invoke-Script $bld '' (Env-With @{ CLAUDE_PROJECT_DIR = $proj }) $case $proj
    Assert-True ($r.Code -eq 2 -and -not (Test-Path $argsFile)) ("build rejects " + ($case -join ' '))
}
$fly = Join-Path $skills 'flyway-check/flyway-check.ps1'
foreach ($extra in @(@{ DB_HOST = 'prod-db.example.com' }, @{ DB_URL = 'jdbc:postgresql://prod/db' }, @{ DB_URL = 'jdbc:postgresql://localhost/db?PGHOST=prod' })) {
    if (Test-Path $argsFile) { Remove-Item $argsFile }
    $e = Env-With $extra; $e['CLAUDE_PROJECT_DIR'] = $proj
    $r = Invoke-Script $fly '' $e @() $proj
    Assert-True ($r.Code -eq 2 -and -not (Test-Path $argsFile)) ("flyway refuses " + @($extra.Values)[0])
}
foreach ($script in 'mvn-build/build.ps1', 'mvn-test/test.ps1', 'ng-verify/verify.ps1') {
    if (Test-Path $argsFile) { Remove-Item $argsFile }
    $a = if ($script -like 'ng-*') { @('no-such-dir') } else { @('mod') }
    $e = Env-With @{ CLAUDE_PROJECT_DIR = $(if ($script -like 'ng-*') { $proj } else { Join-Path $root 'no-such-dir' }) }
    $r = Invoke-Script (Join-Path $skills $script) '' $e $a $proj
    Assert-True ($r.Code -ne 0 -and -not (Test-Path $argsFile)) "$script stops when the directory is missing"
}
$tcfg = Join-Path $root 'tcfg'
New-Item -ItemType Directory -Path (Join-Path $tcfg 'projects/p') -Force | Out-Null
$line = '{"type":"assistant","message":{"id":"ID","model":"m","usage":{"input_tokens":1,"output_tokens":1}}}'
[System.IO.File]::WriteAllText((Join-Path $tcfg 'projects/p/a.jsonl'), '{"type":"assistant","message":{"usage"' + "`n")
[System.IO.File]::WriteAllText((Join-Path $tcfg 'projects/p/b.jsonl'), $line.Replace('ID', '1') + "`n" + $line.Replace('ID', '2') + "`n")
$r = Invoke-Script (Join-Path $skills 'token-report/report.ps1') '' @{ CLAUDE_CONFIG_DIR = $tcfg } @() $proj
Assert-Match 'TOTAL\s+1\s+2\s' $r.Out 'token-report skips a truncated line'
if (-not $win) {
    $o = & env "CLAUDE_CONFIG_DIR=$tcfg" bash (Join-Path $skills 'token-report/report.sh')
    Assert-Match 'TOTAL\s+1\s+2\s' ($o -join "`n") 'bash token-report skips a truncated line'
    New-Item -ItemType Directory -Path (Join-Path $tcfg 'state') -Force | Out-Null
    $rec = '{"ts":"2026-01-01","tool":"Bash","cwd":"/p","input":{"command":"DB_HOSTNAME=hunter2 mytool run"}}' + "`n"
    [System.IO.File]::WriteAllText((Join-Path $tcfg 'state/permission-log.jsonl'), $rec * 3)
    $py = & python3 -I (Join-Path $skills 'delegation-audit/permissions.py') --config-dir $tcfg --out (Join-Path $tcfg 'out') --no-transcripts
    $report = [System.IO.File]::ReadAllText((Join-Path $tcfg 'out/permission-report.md'))
    Assert-True ($report -match 'set DB_HOSTNAME in your shell' -and $report -notmatch 'env \+') 'permissions.py never proposes env values'
}

New-Stub 'mvn' @('[INFO] DB_PASSWORD=hunter2 url postgresql://u:hunter2@h/db')
$runners = @(@('mvn-build/build.ps1', 'mvn-build', @('mod')), @('mvn-test/test.ps1', 'mvn-test', @('mod')))
foreach ($c in $runners) {
    $null = Invoke-Script (Join-Path $skills $c[0]) '' (Env-With @{ CLAUDE_PROJECT_DIR = $proj; PULL_SOURCES = '0' }) $c[2] $proj
    $text = [System.IO.File]::ReadAllText((Join-Path $proj ".claude/logs/$($c[1]).log"))
    Assert-True ($text -match 'redacted' -and $text -notmatch 'hunter2') "$($c[0]) log is redacted"
}
if (-not $win) {
    foreach ($c in $runners) {
        $o = & env "PATH=$($baseEnv.PATH)" "STUB_OUT=$argsFile" "CLAUDE_PROJECT_DIR=$proj" PULL_SOURCES=0 bash (Join-Path $skills ($c[0] -replace 'ps1$', 'sh')) mod
        $text = [System.IO.File]::ReadAllText((Join-Path $proj ".claude/logs/$($c[1]).log"))
        Assert-True ($text -match 'redacted' -and $text -notmatch 'hunter2') "bash $($c[1]) log is redacted"
    }
}

$s = Get-TestSummary
Write-Host ("Skills: {0} passed, {1} failed" -f $s.Pass, $s.Fail)
if ($s.Fail -gt 0) { exit 1 }
