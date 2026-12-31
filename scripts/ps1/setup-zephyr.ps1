# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0
#
# ZPlatform Zephyr environment manager (Windows PowerShell).

[CmdletBinding()]
param(
    [switch]$Status,
    [switch]$Ensure,
    [switch]$Sync,
    [switch]$SyncManifest,
    [switch]$CheckLatest,
    [switch]$Update,
    [switch]$EnsureProbes,
    [string]$Board,
    [switch]$Help
)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\common.ps1"
$Root = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$EnvPy = Join-Path $Root "scripts\env\zplatform_env.py"
$VenvPy = Join-Path $Root ".venv\Scripts\python.exe"

function Refresh-HostPath {
    $machine = [System.Environment]::GetEnvironmentVariable("Path", "Machine")
    $user = [System.Environment]::GetEnvironmentVariable("Path", "User")
    $extras = @(
        "C:\Program Files\CMake\bin",
        "C:\Program Files\Git\cmd",
        "C:\Program Files\7-Zip",
        (Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links"),
        (Join-Path $env:LOCALAPPDATA "Programs\Python\Python312"),
        (Join-Path $env:LOCALAPPDATA "Programs\Python\Python312\Scripts"),
        (Join-Path $env:LOCALAPPDATA "Programs\Python\Launcher")
    )
    $wingetPkgs = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
    if (Test-Path $wingetPkgs) {
        Get-ChildItem $wingetPkgs -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $extras += $_.FullName
            $extras += (Join-Path $_.FullName "bin")
            $extras += (Join-Path $_.FullName "usr\bin")
        }
    }
    $parts = @()
    foreach ($chunk in @($env:Path, $machine, $user, ($extras -join ";"))) {
        if ($chunk) { $parts += ($chunk -split ";" | Where-Object { $_ }) }
    }
    $seen = @{}
    $ordered = @()
    foreach ($p in $parts) {
        $key = $p.TrimEnd("\").ToLowerInvariant()
        if (-not $seen.ContainsKey($key)) {
            $seen[$key] = $true
            $ordered += $p
        }
    }
    $env:Path = ($ordered -join ";")
}

function Test-PythonCmd {
    param([string]$Cmd, [string[]]$CmdArgs)
    try {
        $ver = & $Cmd @CmdArgs -c "import sys; print('%d.%d'%sys.version_info[:2])" 2>$null
        if ($ver -match '^(\d+)\.(\d+)$') {
            $major = [int]$Matches[1]; $minor = [int]$Matches[2]
            return ($major -gt 3 -or ($major -eq 3 -and $minor -ge 12))
        }
    } catch { }
    return $false
}

function Find-Python312 {
    Refresh-HostPath
    $candidates = @(
        @{ Cmd = "py"; Args = @("-3.12") },
        @{ Cmd = "py"; Args = @("-3.13") },
        @{ Cmd = "py"; Args = @("-3") },
        @{ Cmd = "python"; Args = @() },
        @{ Cmd = "python3"; Args = @() }
    )
    foreach ($c in $candidates) {
        $cmd = Get-Command $c.Cmd -ErrorAction SilentlyContinue
        if (-not $cmd) { continue }
        if ($cmd.Source -and ($cmd.Source -like "*\WindowsApps\*")) { continue }
        if (Test-PythonCmd -Cmd $c.Cmd -CmdArgs $c.Args) {
            return @{ Exe = $c.Cmd; Args = $c.Args }
        }
    }
    $localPy = Join-Path $env:LOCALAPPDATA "Programs\Python\Python312\python.exe"
    if ((Test-Path $localPy) -and (Test-PythonCmd -Cmd $localPy -CmdArgs @())) {
        return @{ Exe = $localPy; Args = @() }
    }
    return $null
}

function Install-HostPython {
    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if (-not $winget) {
        Fail-ZPlatform "Python >= 3.12 required and winget was not found." -Next "Install Python 3.12 manually, open a new terminal, then re-run:`n  .\scripts\ps1\setup-zephyr.ps1 -Ensure"
    }
    Write-Host "Host Python >= 3.12 not found - installing Python.Python.3.12 via winget"
    & winget install -e --id Python.Python.3.12 --scope user --accept-package-agreements --accept-source-agreements --disable-interactivity
    Refresh-HostPath
}

function Get-BootstrapPython {
    param([switch]$InstallIfMissing)
    $py = Find-Python312
    if ($py) { return $py }
    if (-not $InstallIfMissing) {
        Fail-ZPlatform "Python >= 3.12 required." -Next "Install host prerequisites and create the environment:`n  .\scripts\ps1\setup-zephyr.ps1 -Ensure"
    }
    Install-HostPython
    $py = Find-Python312
    if (-not $py) {
        Fail-ZPlatform "Python >= 3.12 is still missing after install." -Next "Open a new terminal so PATH updates apply, then re-run:`n  .\scripts\ps1\setup-zephyr.ps1 -Ensure"
    }
    return $py
}

function Test-VenvPython {
    if (-not (Test-Path $VenvPy)) { return $false }
    return (Test-PythonCmd -Cmd $VenvPy -CmdArgs @())
}

if ($Help) {
    Write-Host @"
Usage:
  .\scripts\ps1\setup-zephyr.ps1 [options]

Create and validate the ZPlatform Zephyr environment.

  -Status           Show environment status
  -Ensure           Install host tools if needed, create/validate environment
  -Sync             west update to pinned Zephyr revision
  -SyncManifest     Copy toolchain.yml revision into west.yml
  -CheckLatest      Query official Zephyr releases (no pin change)
  -Update           Same as -CheckLatest
  -EnsureProbes     Detect/install debug-probe drivers for supported boards
  -Board BOARD      Limit -EnsureProbes to one board
  -Help             Show this help

Examples:
  .\scripts\ps1\setup-zephyr.ps1 -Ensure
  .\scripts\ps1\setup-zephyr.ps1 -Status
  .\scripts\ps1\setup-zephyr.ps1 -Sync
  .\scripts\ps1\setup-zephyr.ps1 -EnsureProbes -Board nrf52840dk/nrf52840

No options runs -Ensure -Status.

Prerequisites:
  Python >= 3.12 and network access for first-time setup.
  Default west workspace: ~/zephyrproject (override ZPLATFORM_WEST_WORKSPACE).

Related:
  docs/environment.md
  scripts/README.md
"@
    exit 0
}

$needInstall = $Ensure -or $Sync -or $EnsureProbes -or (-not ($Status -or $SyncManifest -or $CheckLatest -or $Update -or $EnsureProbes))

# Prefer a working venv interpreter when it already exists.
if (Test-VenvPython) {
    $runner = @{ Exe = $VenvPy; Args = @() }
} else {
    $boot = Get-BootstrapPython -InstallIfMissing:$needInstall
    $runner = $boot
}

$pyArgs = @($EnvPy)
if ($Status) { $pyArgs += "--status" }
if ($Ensure) { $pyArgs += "--ensure" }
if ($Sync) { $pyArgs += "--sync" }
if ($SyncManifest) { $pyArgs += "--sync-manifest" }
if ($CheckLatest) { $pyArgs += "--check-latest" }
if ($Update) { $pyArgs += "--update" }
if ($EnsureProbes) { $pyArgs += "--ensure-probes" }
if ($Board) { $pyArgs += @("--board", $Board) }
if (-not ($Status -or $Ensure -or $Sync -or $SyncManifest -or $CheckLatest -or $Update -or $EnsureProbes)) {
    $pyArgs += @("--ensure", "--status")
}

& $runner.Exe @($runner.Args) @pyArgs
exit $LASTEXITCODE
