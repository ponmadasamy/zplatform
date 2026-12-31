# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0

[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Kind = "demo",
    [Parameter(Position = 1)][string]$Name,
    [string]$Board,
    [switch]$Help
)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\common.ps1"

$HelpCmd = ".\scripts\ps1\profile.ps1"

if ($Help) {
    Write-Host @"
Usage:
  .\scripts\ps1\profile.ps1 [demo|sample <name>] [-Board BOARD]

Build with profiling configuration (config=profile) and thread/runtime stats.

Options:
  -Board BOARD      Target board (default: $($script:ZPlatformDefaultBoard))
  -Help             Show this help

Examples:
  .\scripts\ps1\profile.ps1 demo -Board stm3210e_eval
  .\scripts\ps1\profile.ps1 sample gpio -Board nrf52840dk/nrf52840

Prerequisites:
  Run .\scripts\ps1\setup-zephyr.ps1 -Ensure once per machine/checkout.

Related:
  .\scripts\ps1\build.ps1 -Help
  .\scripts\ps1\flash.ps1 -Help
  .\scripts\ps1\debug.ps1 -Help
"@
    exit 0
}

if ($Kind -notin @("demo", "sample")) {
    Fail-ZPlatformUsage "unknown kind '$Kind' (expected demo or sample)" $HelpCmd
}
if ($Kind -eq "sample" -and -not $Name) {
    Fail-ZPlatformUsage "sample name required (e.g. sample gpio)" $HelpCmd
}

if (-not $Board) { $Board = $script:ZPlatformDefaultBoard }
Initialize-ZPlatformEnv
$app = Resolve-ZPlatformApp -Kind $Kind -Name $Name -Board $Board
$buildDir = Get-ZPlatformBuildDir -Board $Board -Kind $app.Kind -Name $app.Name -Config "profile"
New-Item -ItemType Directory -Force -Path $buildDir | Out-Null

$rootFwd = ($script:ZPlatformRoot -replace '\\', '/')
$buildFwd = ($buildDir -replace '\\', '/')
$appFwd = ($app.Path -replace '\\', '/')
$cmakeArgs = @(
    "-b", $Board, "-d", $buildFwd, $appFwd, "--",
    "-DBOARD_ROOT=$rootFwd",
    "-DZEPHYR_EXTRA_MODULES=$rootFwd",
    "-DCONFIG_ZPLATFORM_PROFILING=y",
    "-DCONFIG_THREAD_RUNTIME_STATS=y",
    "-DCONFIG_INIT_STACKS=y",
    "-DCONFIG_THREAD_STACK_INFO=y",
    "-DCONFIG_THREAD_MONITOR=y"
)
Invoke-ZPlatformWest build @cmakeArgs
Write-ZPlatformLastBuild -Board $Board -Application $app.Name -BuildDir $buildDir -Configuration "profile" -Kind $app.Kind
Write-Host "Profiling build ready: $buildDir"
