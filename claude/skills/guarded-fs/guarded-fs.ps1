#Requires -Version 5.1
# Guarded rm/mv/cp -- hard-confined to the current working directory tree.
# Refuses any source/destination that resolves (links included) outside the working dir,
# refuses the working dir root itself, refuses .git.
#
# Usage:
#   guarded-fs.ps1 rm <path>...
#   guarded-fs.ps1 mv <src> <dst>
#   guarded-fs.ps1 cp [-r] <src>... <dst>
Import-Module AgentCommon -Force -ErrorAction SilentlyContinue
if (-not (Get-Module AgentCommon)) { Import-Module (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'lib/Common.psm1') -Force }

function Stop-Blocked {
    param([string]$Message)
    [Console]::Error.WriteLine("guarded-fs: blocked -- $Message")
    exit 1
}

$cmp = if (Test-WindowsHost) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
$root = ConvertTo-PosixPath (Resolve-RealPath (Get-Location).Path)

# follow=$false: the final component is judged by its own location; $true: by its target
# (destinations: writing through a link lands at the target).
function Resolve-Guarded {
    param([string]$Path, [bool]$Follow = $false)
    if ($Follow) {
        $p = Resolve-RealPath $Path
        $parent = Split-Path -Parent $p
        if ((Test-Path -LiteralPath $p) -or (Test-Path -LiteralPath $parent -PathType Container)) { return (ConvertTo-PosixPath $p) }
        return '__NOPARENT__'
    }
    $full = [System.IO.Path]::GetFullPath($(if ([System.IO.Path]::IsPathRooted($Path)) { $Path } else { Join-Path (Get-Location).Path $Path }))
    $parent = Split-Path -Parent $full
    if ([string]::IsNullOrEmpty($parent)) { return (ConvertTo-PosixPath $full) }
    if (Test-Path -LiteralPath $parent -PathType Container) {
        return (ConvertTo-PosixPath (Join-Path (Resolve-RealPath $parent) (Split-Path -Leaf $full)))
    }
    return '__NOPARENT__'
}

function Test-Inside {
    param([string]$Resolved, [string]$Label, [bool]$AllowRoot = $false)
    if (-not $AllowRoot -and $Label -match '(^|[\\/])\.{1,2}$') { Stop-Blocked "'$Label' ends in . or .., name the path explicitly" }
    if ($Label -match '(^|[\\/])\.\.([\\/]|$)') { Stop-Blocked "'$Label' contains '..', name the path without it" }
    if ($Resolved -eq '__NOPARENT__') { Stop-Blocked "parent directory of '$Label' does not exist" }
    $isRoot = $Resolved.Equals($root, $cmp)
    if (-not ($isRoot -or $Resolved.StartsWith($root.TrimEnd('/') + '/', $cmp))) {
        Stop-Blocked "'$Label' resolves to '$Resolved', outside working dir '$root'"
    }
    if ($isRoot -and -not $AllowRoot) { Stop-Blocked 'refusing to operate on the working dir root itself' }
    if ($Resolved -match '(^|/)\.git(/|$)') { Stop-Blocked "refusing to touch .git ('$Resolved')" }
    if ($Resolved -match '(?i)(^|/)git~\d+(/|$)') { Stop-Blocked "refusing to touch what may be the 8.3 short name of .git ('$Resolved')" }
}

# Copy-Item -Recurse writes and reads through links nested in a tree: every one must stay inside.
function Test-TreeLinks {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item -or -not $item.PSIsContainer -or -not [string]::IsNullOrEmpty($item.LinkType)) { return }
    foreach ($child in @(Get-ChildItem -LiteralPath $item.FullName -Force)) {
        if (-not [string]::IsNullOrEmpty($child.LinkType) -and $child.LinkType -ne 'HardLink') {
            Test-Inside (Resolve-Guarded $child.FullName $true) $child.FullName $true
        } elseif ($child.PSIsContainer) { Test-TreeLinks $child.FullName }
    }
}

# Copying or moving a secret file gives it a name the Read/cat deny rules do not cover.
function Test-NotSecret {
    param([string]$Path)
    $items = @(Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue)
    if ($items.Count -gt 0 -and $items[0].PSIsContainer) { $items += @(Get-ChildItem -LiteralPath $Path -Force -Recurse) }
    foreach ($n in @(Split-Path -Leaf $Path) + @($items | ForEach-Object { $_.Name })) {
        if ($n -match '^\.env\.(example|sample|template)$') { continue }
        if ($n -match '^(\.env(\..*)?|.*\.(env|pem|key|p12)|application-prod\..*|\.netrc|\.npmrc)$') {
            Stop-Blocked "'$Path' is or contains a secret file ('$n')"
        }
    }
}

# rm -rf semantics: a link (symlink/junction) is unlinked, never descended into. Windows
# PowerShell 5.1 Remove-Item -Recurse follows junctions and deletes the target's contents.
function Remove-Safe {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return }
    $isLink = (-not [string]::IsNullOrEmpty($item.LinkType)) -and ($item.LinkType -ne 'HardLink')
    if ($item.PSIsContainer) {
        if (-not $isLink) {
            foreach ($child in @(Get-ChildItem -LiteralPath $item.FullName -Force)) { Remove-Safe $child.FullName }
        }
        [System.IO.Directory]::Delete($item.FullName)
    } else {
        [System.IO.File]::Delete($item.FullName)
    }
}

$cmd = if ($args.Count -gt 0) { [string]$args[0] } else { '' }
$rest = if ($args.Count -gt 1) { @($args[1..($args.Count - 1)] | ForEach-Object { [string]$_ }) } else { @() }

# PowerShell does not expand wildcards for -File arguments, so expand them here (the shell does it
# for the bash twin). A name that exists literally (e.g. a[1].txt) is taken as is.
function Expand-Wildcard {
    param([string[]]$Paths)
    $out = @()
    foreach ($p in $Paths) {
        if ($p -notmatch '[*?]' -or (Test-Path -LiteralPath $p)) { $out += $p; continue }
        $hits = @(Resolve-Path -Path $p -Relative -ErrorAction SilentlyContinue)
        if ($hits.Count -eq 0) { $out += $p } else { $out += $hits }
    }
    return , $out
}

switch ($cmd) {
    'rm' {
        if ($rest.Count -lt 1) { [Console]::Error.WriteLine('usage: guarded-fs.ps1 rm <path>...'); exit 1 }
        $rest = Expand-Wildcard $rest
        foreach ($p in $rest) { Test-Inside (Resolve-Guarded $p) $p }
        foreach ($p in $rest) {
            Remove-Safe $p
        }
        exit 0
    }
    'mv' {
        if ($rest.Count -ne 2) { [Console]::Error.WriteLine('usage: guarded-fs.ps1 mv <src> <dst>'); exit 1 }
        Test-Inside (Resolve-Guarded $rest[0]) $rest[0]
        Test-NotSecret $rest[0]
        if (Test-Path -LiteralPath $rest[1] -PathType Container) {
            Test-Inside (Resolve-Guarded $rest[1] $true) $rest[1] $true
            $t = Join-Path $rest[1] (Split-Path -Leaf $rest[0])
            Test-Inside (Resolve-Guarded $t $true) $t
        } else {
            Test-Inside (Resolve-Guarded $rest[1] $true) $rest[1]
        }
        try { Move-Item -LiteralPath $rest[0] -Destination $rest[1] -Force -ErrorAction Stop }
        catch { [Console]::Error.WriteLine("mv: $($_.Exception.Message)"); exit 1 }
        exit 0
    }
    'cp' {
        $recursive = $false
        $noClobber = $false
        $paths = @()
        foreach ($a in $rest) {
            if ($a -cmatch '^-[rRpPfnav]{1,3}$' -or $a -ceq '--recursive') {
                if ($a -ceq '--recursive' -or $a -cmatch '^-[^-]*[rRa]') { $recursive = $true }
                if ($a -cmatch '^-[^-]*n') { $noClobber = $true }
            } elseif ($a.StartsWith('-')) {
                Stop-Blocked "unsupported cp flag '$a'"
            } else { $paths += $a }
        }
        if ($paths.Count -lt 2) { [Console]::Error.WriteLine('usage: guarded-fs.ps1 cp [-r] <src>... <dst>'); exit 1 }
        if ($noClobber -and $recursive) { Stop-Blocked 'cp -n with -r is not supported here' }
        $dst = $paths[$paths.Count - 1]
        $srcs = Expand-Wildcard @($paths[0..($paths.Count - 2)])
        if ($srcs.Count -gt 1 -and -not (Test-Path -LiteralPath $dst -PathType Container)) {
            [Console]::Error.WriteLine("cp: target '$dst' is not a directory")
            exit 1
        }
        foreach ($p in $srcs) {
            Test-Inside (Resolve-Guarded $p $true) $p
            Test-TreeLinks $p
            Test-NotSecret $p
            if (Test-Path -LiteralPath $dst -PathType Container) {
                $t = Join-Path $dst (Split-Path -Leaf $p)
                Test-TreeLinks $t
                Test-Inside (Resolve-Guarded $t $true) $t
            }
        }
        Test-Inside (Resolve-Guarded $dst $true) $dst (Test-Path -LiteralPath $dst -PathType Container)
        foreach ($p in $srcs) {
            if ((Test-Path -LiteralPath $p -PathType Container) -and -not $recursive) {
                [Console]::Error.WriteLine("cp: -r not specified; omitting directory '$p'")
                exit 1
            }
            if ($noClobber) {
                $t = if (Test-Path -LiteralPath $dst -PathType Container) { Join-Path $dst (Split-Path -Leaf $p) } else { $dst }
                if (Test-Path -LiteralPath $t) { continue }
            }
            try { Copy-Item -LiteralPath $p -Destination $dst -Recurse:$recursive -Force -ErrorAction Stop }
            catch { [Console]::Error.WriteLine("cp: $($_.Exception.Message)"); exit 1 }
        }
        exit 0
    }
    default {
        [Console]::Error.WriteLine('usage: guarded-fs.ps1 <rm|mv|cp> ...')
        exit 1
    }
}
