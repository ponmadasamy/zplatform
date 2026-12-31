# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0

[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Focus,
    [string]$Board,
    [switch]$Native,
    [switch]$Help
)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\common.ps1"

$HelpCmd = ".\scripts\ps1\test.ps1"

if ($Help) {
    Write-Host @"
Usage:
  .\scripts\test.ps1 [focus] [-Board BOARD] [-Native]

Run Ztest / Twister tests for ZPlatform.

Options:
  focus             Optional test path under tests/ (e.g. platform/smoke)
  -Board BOARD      Target board for build-only runs (default: $($script:ZPlatformDefaultBoard))
  -Native           Build/run for native_sim instead of hardware board
  -Help             Show this help

Examples:
  .\scripts\ps1\test.ps1
  .\scripts\ps1\test.ps1 platform/smoke
  .\scripts\ps1\test.ps1 -Native

Prerequisites:
  Run .\scripts\ps1\setup-zephyr.ps1 -Ensure once per machine/checkout.
  Repo and west workspace must be on the same Windows drive for Twister.

Related:
  .\scripts\ps1\setup-zephyr.ps1 -Help
  tests/
"@
    exit 0
}

if (-not $Board) { $Board = $script:ZPlatformDefaultBoard }
Initialize-ZPlatformEnv

$root = Get-ZPlatformRoot
$testRoot = Join-Path $root "tests"
if ($Focus) { $testRoot = Join-Path $testRoot $Focus }
if (-not (Test-Path $testRoot)) {
    $available = @(Get-ChildItem -LiteralPath (Join-Path $root "tests") -Recurse -Filter testcase.yaml -File -ErrorAction SilentlyContinue |
        ForEach-Object { $_.Directory.FullName.Substring((Join-Path $root "tests").Length + 1).Replace('\', '/') } | Sort-Object)
    $hint = if ($available.Count) { "Available tests: $($available -join ', ')" } else { "See tests/ for available test paths." }
    Fail-ZPlatform "test path not found: $testRoot" -Next "$hint`n  .\scripts\ps1\test.ps1"
}

# Twister uses os.path.relpath against ZEPHYR_BASE; that fails when the
# repo and west workspace are on different Windows drives (E: vs C:).
$ws = $env:ZPLATFORM_WEST_WORKSPACE
if ($ws -and (Split-Path -Qualifier $root) -ne (Split-Path -Qualifier $ws)) {
    Fail-ZPlatform "twister cannot load tests across Windows drives.`n  repo      : $root`n  workspace : $ws" -Next "Clone/link zplatform onto the same drive as the west workspace, or set ZPLATFORM_WEST_WORKSPACE to a workspace on $((Split-Path -Qualifier $root))."
}

$outdir = Join-Path $root "build\twister"
New-Item -ItemType Directory -Force -Path $outdir | Out-Null

Write-Host "========================================"
Write-Host "ZPlatform Twister"
Write-Host "========================================"
Write-Host "ZEPHYR_BASE : $($env:ZEPHYR_BASE)"
Write-Host "Workspace   : $($env:ZPLATFORM_WEST_WORKSPACE)"
Write-Host "west        : $($env:ZPLATFORM_WEST)"
Write-Host "========================================"

$argsList = @(
    "-T", $testRoot, "-O", $outdir, "-v",
    "--board-root", $root,
    "-x=-DZEPHYR_EXTRA_MODULES=$root",
    "-x=-DBOARD_ROOT=$root"
)
if ($Native) {
    $argsList += @("-p", "native_sim")
} else {
    $argsList += @("-p", $Board, "--build-only")
    Write-Host "Note: default mode is --build-only (no hardware execution)."
}

Invoke-ZPlatformWest twister @argsList
