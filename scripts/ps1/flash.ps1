# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0

[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Kind,
    [Parameter(Position = 1)][string]$Name,
    [string]$Board,
    [string]$Config,
    [switch]$Erase,
    [string]$Runner,
    [switch]$Help
)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\common.ps1"

$HelpCmd = ".\scripts\ps1\flash.ps1"

if ($Help) {
    Write-Host @"
Usage:
  .\scripts\ps1\flash.ps1 [demo|sample <name>] [-Board BOARD] [-Config CFG] [-Erase] [-Runner NAME]

Program an existing build/<board>/... tree. Never rebuilds.

Options:
  -Board BOARD      Target board (default: $($script:ZPlatformDefaultBoard))
  -Config CFG       default|debug|release|profile|mcuboot (matching build config)
  -Config default   Bare image (whole-flash link). Use after a plain build.ps1 demo.
  -Config mcuboot   Slot0 image only. Requires MCUboot already in boot_partition
                    (use mcuboot_demo.ps1 -Flash). Do not flash this at 0x08000000 alone.
  -Config profile|debug|release
                    Matching build.ps1 / profile.ps1 config name.
  -Erase            Full chip erase before program
  -Runner NAME      Override (stm32cubeprogrammer|openocd|jlink|...)
  -Help             Show this help

  No app args: flash the last build from build/.zplatform-last-build.

Examples:
  .\scripts\ps1\flash.ps1 demo -Config default
  .\scripts\ps1\flash.ps1 demo -Config mcuboot
  .\scripts\ps1\flash.ps1 sample gpio -Config default
  .\scripts\ps1\flash.ps1 demo -Board nrf52840dk/nrf52840

Prerequisites:
  Build the app first (flash never builds); connect the board/probe.
  Missing probe drivers: .\scripts\ps1\setup-zephyr.ps1 -EnsureProbes

Related:
  .\scripts\ps1\build.ps1 -Help
  .\scripts\ps1\debug.ps1 -Help
  .\scripts\ps1\mcuboot_demo.ps1 -Help
  docs/boards/
"@
    exit 0
}

if ($Kind) {
    if ($Kind -notin @("demo", "sample")) {
        Fail-ZPlatformUsage "unknown kind '$Kind' (expected demo or sample)" $HelpCmd
    }
    if ($Kind -eq "sample" -and -not $Name) {
        Fail-ZPlatformUsage "sample name required (e.g. sample gpio)" $HelpCmd
    }
}

Initialize-ZPlatformEnv

if ($Kind) {
    if (-not $Board) { $Board = $script:ZPlatformDefaultBoard }
    $app = Resolve-ZPlatformApp -Kind $Kind -Name $Name -Board $Board
    $resolved = Resolve-ZPlatformBuildDir -Board $Board -Kind $app.Kind -Name $app.Name -Config $Config
    $buildDir = $resolved.BuildDir
    $appName = $app.Name
    $cfg = $resolved.Config
} else {
    $meta = Read-ZPlatformLastBuild
    if (-not $meta) {
        Fail-ZPlatform "no previous build metadata" -Next "Build an app first, or pass demo|sample:`n  .\scripts\ps1\build.ps1 demo -Board $($script:ZPlatformDefaultBoard)`n  .\scripts\ps1\flash.ps1 demo -Board $($script:ZPlatformDefaultBoard)"
    }
    if ($Board -and $Board -ne $meta.board) {
        Fail-ZPlatform "saved build targets $($meta.board); cannot use it for board $Board" -Next "Select a $Board build explicitly:`n  .\scripts\ps1\flash.ps1 demo -Board $Board"
    }
    if ($Config -and $Config -ne $meta.configuration) {
        if (-not $Board) { $Board = $meta.board }
        $resolved = Resolve-ZPlatformBuildDir -Board $Board -Kind $meta.kind -Name $meta.application -Config $Config
        $buildDir = $resolved.BuildDir
        $appName = $meta.application
        $cfg = $resolved.Config
        $Board = $resolved.Board
    } else {
        $Board = $meta.board
        $buildDir = $meta.build_dir
        $appName = $meta.application
        $cfg = $meta.configuration
        if (-not (Test-Path (Join-Path $buildDir "zephyr"))) {
            $buildCmd = Get-ZPlatformBuildHint -Board $Board -Kind $meta.kind -Name $meta.application -Config $cfg
            Fail-ZPlatform "last build missing at $buildDir" -Next "Rebuild it first:`n  $buildCmd"
        }
    }
}

if (-not $Runner -and $Board -eq "nrf52840dk/nrf52840") {
    $Runner = "jlink"
}

$probeArgs = @("--require-flash-tools", "--board", $Board)
if ($Runner) { $probeArgs += @("--runner", $Runner) }
& (Get-ZPlatformVenvPython) $script:ZPlatformEnvPy @probeArgs
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$flashArgs = @("-d", $buildDir)
if ($Erase) { $flashArgs += "--erase" }
if ($Runner) { $flashArgs += @("-r", $Runner) }

Write-Host "Flashing board=$Board app=$appName config=$cfg dir=$buildDir"
Invoke-ZPlatformWest flash @flashArgs
Write-Host "Flash complete."
