#Requires -Version 5.1
. (Join-Path $PSScriptRoot 'TestLib.ps1')
$hooks = Join-Path (Split-Path -Parent $PSScriptRoot) 'hooks'

function J { param($o) ConvertTo-Json -InputObject $o -Compress -Depth 10 }
function Bash { param([string]$c, [string]$sid = 's1', $agent = $null)
    $o = @{ tool_name = 'Bash'; session_id = $sid; tool_input = @{ command = $c } }
    if ($agent) { $o.agent_id = $agent }
    J $o
}

$root = New-TempDir
$proj = Join-Path $root 'my proj'
$cfg = Join-Path $root 'cfg'
$tmpRoot = Join-Path $root 'tmp'
New-Item -ItemType Directory -Path $proj, $cfg, $tmpRoot | Out-Null
$env1 = @{ CLAUDE_PROJECT_DIR = $proj; CLAUDE_CONFIG_DIR = $cfg; CLAUDE_CODE_TMPDIR = $tmpRoot }

Write-Host 'guard-writes'
$gw = Join-Path $hooks 'guard-writes.ps1'
function W { param([string]$p) J @{ tool_name = 'Write'; tool_input = @{ file_path = $p } } }
$r = Invoke-Script $gw (W (Join-Path $proj 'a.txt')) $env1 -WorkDir $proj
Assert-Equal '' $r.Out 'inside project passes (path with space)'
$r = Invoke-Script $gw (W (Join-Path $cfg 'x.md')) $env1 -WorkDir $proj
Assert-Equal '' $r.Out 'config dir passes'
$r = Invoke-Script $gw (W (Join-Path $tmpRoot 'claude-1000/s/out.txt')) $env1 -WorkDir $proj
Assert-Equal '' $r.Out 'scratchpad claude-* passes'
$r = Invoke-Script $gw (W (Join-Path $tmpRoot 'other/out.txt')) $env1 -WorkDir $proj
Assert-Match '"permissionDecision":"deny"' $r.Out 'non-claude tmp subdir denied'
$outside = Join-Path $root 'elsewhere/x.txt'
$r = Invoke-Script $gw (W $outside) $env1 -WorkDir $proj
Assert-Match 'Writes outside the project are not allowed' $r.Out 'outside project denied'
$r = Invoke-Script $gw (W ((Join-Path $proj 'new') + '/../../elsewhere/x.txt')) $env1 -WorkDir $proj
Assert-Match '"permissionDecision":"deny"' $r.Out 'dotdot escape denied'
$r = Invoke-Script $gw (W 'rel/file.txt') $env1 -WorkDir $proj
Assert-Equal '' $r.Out 'relative path resolves against cwd'
$r = Invoke-Script $gw '' $env1 -WorkDir $proj
Assert-Equal '' $r.Out 'empty stdin passes'
$r = Invoke-Script $gw (J @{ tool_name = 'Write'; tool_input = @{} }) $env1 -WorkDir $proj
Assert-Equal '' $r.Out 'no file_path passes'
$r = Invoke-Script $gw (J @{ tool_name = 'NotebookEdit'; tool_input = @{ notebook_path = $outside } }) $env1 -WorkDir $proj
Assert-Match 'deny' $r.Out 'notebook_path checked'

$isWin = [System.IO.Path]::DirectorySeparatorChar -eq '\'
$linkTarget = Join-Path $root 'linktarget'
New-Item -ItemType Directory -Path $linkTarget | Out-Null
# junctions need no admin rights on Windows
$linkType = if ($isWin) { 'Junction' } else { 'SymbolicLink' }
New-Item -ItemType $linkType -Path (Join-Path $proj 'linkdir') -Target $linkTarget | Out-Null
$r = Invoke-Script $gw (W (Join-Path $proj 'linkdir/x.txt')) $env1 -WorkDir $proj
Assert-Match '"permissionDecision":"deny"' $r.Out 'write through parent link to outside is denied'
$r = Invoke-Script $gw '{"tool_name":"Write","tool_input":{"file_path":"a\u0000b"}}' $env1 -WorkDir $proj
Assert-Match '"permissionDecision":"(deny|ask)"' $r.Out 'unnormalisable path fails closed'

Write-Host 'nudge-delegate'
$nd = Join-Path $hooks 'nudge-delegate.ps1'
$r = Invoke-Script $nd (Bash 'cd foo && ls') $env1
Assert-Match 'drop the \\?"cd' $r.Out 'cd prefix denied'
$r = Invoke-Script $nd (Bash 'ls | head') $env1
Assert-Match 'one command per call' $r.Out 'piped lookup denied'
$r = Invoke-Script $nd (Bash 'grep "a|b" file') $env1
Assert-Equal '' $r.Out 'pipe inside quotes allowed'
$r = Invoke-Script $nd (Bash 'psql -h x -c "select 1"') $env1
Assert-Match 'additionalContext.*psql-select' $r.Out 'psql read-only nudged'
$r = Invoke-Script $nd (Bash 'git -C /x status') $env1
Assert-Match 'additionalContext.*approvals' $r.Out 'git -C nudged'
$r = Invoke-Script $nd (Bash 'git status') $env1
Assert-Equal '' $r.Out 'plain git quiet'
$r = Invoke-Script $nd (Bash 'curl -H "Bearer abcdefghijklmnopqrstuvwxyz" x') $env1
Assert-Match 'hygiene' $r.Out 'bearer literal nudged'
$r = Invoke-Script $nd (Bash 'cd foo && ls' 's1' 'agent-1') $env1
Assert-Equal '' $r.Out 'subagent calls ignored'
Assert-True ((Get-Content -Raw (Join-Path $cfg 'state/delegation-nudges.tsv')) -match "cd-prefix-deny") 'nudge logged to tsv'

Write-Host 'chain-guard'
$cg = Join-Path $hooks 'chain-guard.ps1'
$last = $null
for ($i = 1; $i -le 7; $i++) { $last = Invoke-Script $cg (Bash "grep x f$i" 'sc') $env1 }
Assert-Match '7th consecutive lookup' $last.Out '7th lookup denied'
$null = Invoke-Script $cg (J @{ tool_name = 'Edit'; session_id = 'sc'; tool_input = @{} }) $env1
$r = Invoke-Script $cg (Bash 'grep x f' 'sc') $env1
Assert-Equal '' $r.Out 'edit resets counter'
$null = 1..6 | ForEach-Object { Invoke-Script $cg (Bash 'bash ~/x.sh' 'sd') $env1 }
$r = Invoke-Script $cg (Bash 'bash ~/x.sh' 'sd') $env1
Assert-Equal '' $r.Out 'script runs neutral'

Write-Host 'log-ask'
$la = Join-Path $hooks 'log-ask.ps1'
$r = Invoke-Script $la (J @{ session_id = 's9'; cwd = '/p'; tool_name = 'Bash'; permission_mode = 'default'; tool_input = @{ command = 'curl API_KEY=abcdef123456 -H "Bearer tok123"' } }) $env1
Assert-Equal '' $r.Out 'log-ask prints nothing'
$log = Get-Content -Raw (Join-Path $cfg 'state/permission-log.jsonl')
Assert-True (($log -match 'API_KEY=') -and ($log -notmatch 'abcdef123456') -and ($log -notmatch 'tok123')) 'secrets redacted'
$rec = $log.Trim() | ConvertFrom-Json
Assert-Equal 'Bash' $rec.tool 'log record parses'
Assert-True ($log -notmatch '^\xEF\xBB\xBF') 'no BOM'

Write-Host 'guard-git-push'
$gp = Join-Path $hooks 'guard-git-push.ps1'
foreach ($c in @('git push --force origin main', 'git push origin +main', 'git push origin :main', 'git push -fu origin master', 'git push --mirror', 'git push --delete origin main', 'echo hi; git push origin main --force-with-lease', 'git push origin main')) {
    $r = Invoke-Script $gp (Bash $c) $env1
    Assert-Match '"permissionDecision":"deny"' $r.Out "deny: $c"
}
foreach ($c in @('git.exe push -f origin main', 'GIT push -f origin main', '"git" push -f origin main', '& git push --force origin main', '/usr/bin/git push -f origin main', '"C:\Program Files\Git\cmd\git.exe" push -f origin main')) {
    $r = Invoke-Script $gp (Bash $c) $env1
    Assert-Match '"permissionDecision":"deny"' $r.Out "deny (spelling variant): $c"
}
foreach ($c in @('git push --force-with-lease origin release/1.0', 'git push origin release-2 --force-with-lease', 'git push --force-with-lease origin HEAD:release/3')) {
    $r = Invoke-Script $gp (Bash $c) $env1
    Assert-Match '"permissionDecision":"deny"' $r.Out "deny (release*): $c"
}
foreach ($c in @('git push origin feature --force', 'git status', 'git push -u origin feat/x', 'git push --force-with-lease origin feat/x', 'git push --force-with-lease origin prerelease-x', 'git push -u origin feat/release-notes')) {
    $r = Invoke-Script $gp (Bash $c) $env1
    Assert-Equal '' $r.Out "pass: $c"
}

Write-Host 'guard-merged-pr'
$mp = Join-Path $hooks 'guard-merged-pr.ps1'
$r = Invoke-Script $mp (Bash 'git status') $env1
Assert-Equal '' $r.Out 'non-push passes'
$r = Invoke-Script $mp (Bash 'git push origin main') $env1
Assert-Equal '' $r.Out 'protected branch passes'
$stubs = Join-Path $root 'hookstubs'
New-Item -ItemType Directory -Path $stubs | Out-Null
if ($isWin) {
    # .cmd shims (scoop, npm) are a real way gh gets installed, so the stubs double as that case
    [System.IO.File]::WriteAllText((Join-Path $stubs 'gh.cmd'), "@echo MERGED`r`n")
    [System.IO.File]::WriteAllText((Join-Path $stubs 'git.cmd'), "@echo feat/stale`r`n")
} else {
    [System.IO.File]::WriteAllText((Join-Path $stubs 'gh'), "#!/bin/sh`necho MERGED`n")
    [System.IO.File]::WriteAllText((Join-Path $stubs 'git'), "#!/bin/sh`necho feat/stale`n")
    & chmod +x (Join-Path $stubs 'gh') (Join-Path $stubs 'git')
}
$env4 = $env1.Clone(); $env4['PATH'] = $stubs + [System.IO.Path]::PathSeparator + $env:PATH
foreach ($c in @('git push origin feat/stale', 'gh pr create --fill', 'gh --repo o/r pr create', 'git.exe push', 'GH pr create')) {
    $r = Invoke-Script $mp (Bash $c) $env4
    Assert-Match 'already has a merged PR' $r.Out "merged-PR branch denied: $c"
}
$r = Invoke-Script $mp (Bash 'gh pr list') $env4
Assert-Equal '' $r.Out 'gh pr list unaffected'

Write-Host 'PowerShell-specific forms'
$gp = Join-Path $hooks 'guard-git-push.ps1'
foreach ($c in 'pwsh -c "git push origin main"', 'powershell -NoProfile -Command "git push origin main"', 'cmd /c git push origin main', 'if ($?) { git push origin main }', 'if($?){git push origin main}', '& git push origin main', 'git -C ${dir} push origin main') {
    $r = Invoke-Script $gp (Bash $c) $env1 -WorkDir $proj
    Assert-Match '"permissionDecision":"deny"' $r.Out "push denied: $c"
}
$nd = Join-Path $hooks 'nudge-delegate.ps1'
foreach ($c in 'Set-Location x; git status', 'Get-Content a | Select-String b', 'gci -r | select -first 1') {
    $r = Invoke-Script $nd (Bash $c) $env1 -WorkDir $proj
    Assert-Match '"permissionDecision":"deny"' $r.Out "denied: $c"
}
$cg = Join-Path $hooks 'chain-guard.ps1'
foreach ($i in 1..7) { $r = Invoke-Script $cg (J @{ tool_name = 'PowerShell'; session_id = 'psl'; tool_input = @{ command = 'gci' } }) $env1 -WorkDir $proj }
Assert-Match '"permissionDecision":"deny"' $r.Out 'PowerShell tool lookups count toward the chain limit'

Write-Host 'push bypasses'
$bypass = 'git push origin --all', 'git push --branches origin', 'git push origin :', 'git push origin refs/heads/*:refs/heads/*', 'git push origin heads/main', 'git push origin feat:heads/main',
    'git --git-dir .git push origin main', 'git --work-tree . push origin main', 'timeout 60 git push origin main', 'bash -lc "git push origin main"', 'if true; then git push origin main; fi', 'eval "git push origin main"',
    '! git push origin main', "git push origin \`nmain", '{ git push origin main; }', 'sudo -n git push origin main'
$gpsh = Join-Path $hooks 'guard-git-push.sh'
foreach ($c in $bypass) {
    $r = Invoke-Script $gp (Bash $c) $env1 -WorkDir $proj
    Assert-Match '"permissionDecision":"deny"' $r.Out "push denied: $c"
    if (-not $isWin) {
        $o = (Bash $c) | & (Get-Command bash -CommandType Application | Select-Object -First 1).Source $gpsh
        Assert-Match '"permissionDecision":"deny"' ([string]$o) "bash push denied: $c"
    }
}

Write-Host 'secret redaction and merged-PR parity'
Import-Module (Join-Path (Split-Path -Parent $hooks) 'lib/Common.psm1') -Force
$leaky = 'DB_PASS=hunter2a x postgresql://u:hunter2b@h/db -H "X-Api-Key: hunter2c" -u admin:hunter2d {"api_key":"hunter2e"}'
Assert-True ((Protect-Secrets $leaky) -notmatch 'hunter2') 'Protect-Secrets masks every form'
$bashExe = if (-not $isWin) { (Get-Command bash -CommandType Application | Select-Object -First 1).Source }
foreach ($hookFile in @($la) + @(if ($bashExe) { Join-Path $hooks 'log-ask.sh' })) {
    Remove-Item (Join-Path $cfg 'state/permission-log.jsonl') -ErrorAction SilentlyContinue
    $payload = J @{ session_id = 's'; cwd = '/p'; tool_name = 'Bash'; tool_input = @{ command = $leaky } }
    $payload2 = J @{ session_id = 's'; cwd = '/p'; tool_name = 'mcp__x'; tool_input = @{ api_key = 'hunter2f'; password = 'hunter2g' } }
    foreach ($pl in $payload, $payload2) {
        if ($hookFile.EndsWith('.sh')) { $pl | & env "CLAUDE_CONFIG_DIR=$cfg" $bashExe $hookFile }
        else { $null = Invoke-Script $hookFile $pl $env1 }
    }
    $log = Get-Content -Raw (Join-Path $cfg 'state/permission-log.jsonl')
    Assert-True ($log -match 'redacted' -and $log -notmatch 'hunter2') ("no secret stored by " + (Split-Path -Leaf $hookFile))
}
if ($bashExe) {
    $oldPath = $env:PATH
    $env:PATH = $env4['PATH']
    foreach ($c in 'git push origin "feat/stale"', 'env X=1 git push origin feat/stale', '(git push origin feat/stale)', 'bash -c "git push"', 'git --git-dir .git push') {
        $o = (Bash $c) | & $bashExe (Join-Path $hooks 'guard-merged-pr.sh')
        Assert-Match 'already has a merged PR' ([string]$o) "bash merged-PR denied: $c"
    }
    $env:PATH = $oldPath
}

$s = Get-TestSummary
Write-Host ("Hooks: {0} passed, {1} failed" -f $s.Pass, $s.Fail)
if ($s.Fail -gt 0) { exit 1 }
