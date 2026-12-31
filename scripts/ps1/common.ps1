# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0
#
# Shared PowerShell helpers - mirrors scripts/common.sh semantics.

$ErrorActionPreference = "Stop"

# scripts/ps1 -> repository root
$script:ZPlatformRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$script:ZPlatformDefaultBoard = "stm3210e_eval"
$script:ZPlatformEnvPy = Join-Path $script:ZPlatformRoot "scripts\env\zplatform_env.py"

function Get-ZPlatformRoot { return $script:ZPlatformRoot }

function Write-ZPlatformMessage {
    param([string]$Prefix, [string]$Message)
    $lines = @($Message -split "`r?`n")
    [Console]::Error.WriteLine("${Prefix}: $($lines[0])")
    for ($i = 1; $i -lt $lines.Count; $i++) {
        [Console]::Error.WriteLine($lines[$i])
    }
}

# Shared failure output: ERROR + optional actionable Next step.
function Fail-ZPlatform {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$Next,
        [int]$Code = 1
    )
    Write-ZPlatformMessage -Prefix "ERROR" -Message $Message
    if ($Next) { Write-ZPlatformMessage -Prefix "Next" -Message $Next }
    exit $Code
}

# Usage errors exit 2 and point at the script's own help.
function Fail-ZPlatformUsage {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [Parameter(Mandatory = $true)][string]$HelpCommand
    )
    Fail-ZPlatform -Message $Message -Next "Run: $HelpCommand --help" -Code 2
}

function Get-ZPlatformBuildHint {
    param([string]$Board, [string]$Kind, [string]$Name, [string]$Config = "default")
    if ($Config -eq "profile") {
        if ($Kind -eq "sample") { return ".\scripts\ps1\profile.ps1 sample $Name -Board $Board" }
        return ".\scripts\ps1\profile.ps1 demo -Board $Board"
    }
    $parts = @(".\scripts\ps1\build.ps1", $Kind)
    if ($Kind -eq "sample" -and $Name) { $parts += $Name }
    $parts += @("-Board", $Board)
    switch ($Config) {
        "debug" { $parts += "-DebugBuild" }
        "release" { $parts += "-Release" }
        "mcuboot" { $parts += "-Mcuboot" }
    }
    return ($parts -join " ")
}

function Get-ZPlatformBoardDir {
    param([Parameter(Mandatory = $true)][string]$Board)
    $boardsRoot = Join-Path $script:ZPlatformRoot "boards"
    if (-not (Test-Path -LiteralPath $boardsRoot)) { return $null }
    $match = Get-ChildItem -LiteralPath $boardsRoot -Directory -ErrorAction SilentlyContinue |
        ForEach-Object { Join-Path $_.FullName $Board } |
        Where-Object { Test-Path -LiteralPath $_ } |
        Select-Object -First 1
    return $match
}

function Get-ZPlatformVenvPython {
    $p = Join-Path $script:ZPlatformRoot ".venv\Scripts\python.exe"
    if (-not (Test-Path $p)) {
        Fail-ZPlatform "Missing $p" -Next "Create the environment first:`n  .\scripts\ps1\setup-zephyr.ps1 -Ensure"
    }
    return $p
}

function Get-ZPlatformVenvWest {
    $p = Join-Path $script:ZPlatformRoot ".venv\Scripts\west.exe"
    if (-not (Test-Path $p)) {
        Fail-ZPlatform "Missing $p" -Next "Create the environment first:`n  .\scripts\ps1\setup-zephyr.ps1 -Ensure"
    }
    return $p
}

function Initialize-ZPlatformEnv {
    # Nested scripts (e.g. mcuboot_demo → build) inherit this and skip a
    # second full --ensure / requirements check.
    if ($env:ZPLATFORM_ENV_READY -eq "1" -and $env:ZEPHYR_BASE -and (Test-Path $env:ZEPHYR_BASE)) {
        return
    }
    $setup = Join-Path $PSScriptRoot "setup-zephyr.ps1"
    $vpy = Join-Path $script:ZPlatformRoot ".venv\Scripts\python.exe"
    if (-not (Test-Path $vpy)) {
        & $setup -Ensure
    }
    $py = Get-ZPlatformVenvPython
    # stdout is JSON only; ensure chatter goes to stderr
    $json = & $py $script:ZPlatformEnvPy --ensure --print-env
    if ($LASTEXITCODE -ne 0) {
        Fail-ZPlatform "environment ensure failed ($LASTEXITCODE)" -Next "Inspect the environment, then retry:`n  .\scripts\ps1\setup-zephyr.ps1 -Status`n  .\scripts\ps1\setup-zephyr.ps1 -Ensure"
    }
    $data = ($json | Out-String).Trim() | ConvertFrom-Json

    $env:ZEPHYR_BASE = $data.ZEPHYR_BASE
    $env:ZEPHYR_SDK_INSTALL_DIR = $data.ZEPHYR_SDK_INSTALL_DIR
    $env:ZEPHYR_TOOLCHAIN_VARIANT = $data.ZEPHYR_TOOLCHAIN_VARIANT
    $env:ZPLATFORM_ROOT = $data.ZPLATFORM_ROOT
    $env:ZPLATFORM_WEST_WORKSPACE = $data.ZPLATFORM_WEST_WORKSPACE
    $env:ZPLATFORM_PYTHON = $data.ZPLATFORM_PYTHON
    $env:ZPLATFORM_WEST = $data.ZPLATFORM_WEST
    $env:VIRTUAL_ENV = $data.VIRTUAL_ENV
    $env:PATH = "$($data.PATH_PREFIX);$($env:PATH)"
    $env:ZPLATFORM_ENV_READY = "1"

    if (-not (Test-Path $env:ZEPHYR_BASE)) {
        Fail-ZPlatform "ZEPHYR_BASE not established by environment manager" -Next "Repair the workspace first:`n  .\scripts\ps1\setup-zephyr.ps1 -Ensure`n  .\scripts\ps1\setup-zephyr.ps1 -Status"
    }
}

function Resolve-ZPlatformApp {
    param(
        [string]$Kind,
        [string]$Name,
        [string]$Board
    )
    $root = Get-ZPlatformRoot
    switch ($Kind) {
        "demo" {
            if (-not $Board) { $Board = $script:ZPlatformDefaultBoard }
            $path = Join-Path $root "demo\$Board"
            if (-not (Test-Path -LiteralPath $path)) {
                $boards = @(Get-ChildItem -LiteralPath (Join-Path $root "demo") -Recurse -Filter CMakeLists.txt -File -ErrorAction SilentlyContinue |
                    ForEach-Object { $_.Directory.FullName.Substring((Join-Path $root "demo").Length + 1).Replace('\', '/') } |
                    Sort-Object)
                if ($boards.Count) {
                    $next = "Available boards: $($boards -join ', ')`n  .\scripts\ps1\build.ps1 demo -Board $($boards[0])"
                } else {
                    $next = "See docs/boards/ for supported boards."
                }
                Fail-ZPlatform "no demo for board '$Board' (expected $path)" -Next $next
            }
            return @{ Kind = "demo"; Name = "demo"; Path = $path; Board = $Board }
        }
        "sample" {
            if (-not $Name) {
                Fail-ZPlatform "sample name required" -Next "Pass a sample name, e.g. sample gpio`n  Run this script with -Help for usage."
            }
            $path = Join-Path $root "samples\$Name"
            if (-not (Test-Path -LiteralPath $path)) {
                $samples = @(Get-ChildItem -LiteralPath (Join-Path $root "samples") -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name } | Sort-Object)
                $list = if ($samples.Count) { "Available samples: $($samples -join ', ')" } else { "See samples/ for available samples." }
                Fail-ZPlatform "sample '$Name' not found (expected $path)" -Next "$list`n  Run this script with -Help for usage."
            }
            return @{ Kind = "sample"; Name = $Name; Path = $path }
        }
        "boot" {
            if (-not $Name) { $Name = "mcuboot" }
            return @{ Kind = "boot"; Name = $Name; Path = $null; Board = $Board }
        }
        default {
            Fail-ZPlatform "unknown kind '$Kind' (expected demo or sample)" -Next "Run this script with -Help for usage."
        }
    }
}

# Layout: build/<board>/demo/<config>/
#         build/<board>/sample/<name>/<config>/
#         build/<board>/boot/<name>/<config>/
function Get-ZPlatformBuildDir {
    param(
        [string]$Board,
        [string]$Kind,
        [string]$Name,
        [string]$Config = "default"
    )
    if (-not $Config) { $Config = "default" }
    $root = Get-ZPlatformRoot
    switch ($Kind) {
        "demo" {
            return Join-Path $root "build\$Board\demo\$Config"
        }
        "sample" {
            if (-not $Name) {
                Fail-ZPlatform "sample name required for build dir" -Next "Pass a sample name, e.g. sample gpio`n  Run this script with -Help for usage."
            }
            return Join-Path $root "build\$Board\sample\$Name\$Config"
        }
        "boot" {
            if (-not $Name) { $Name = "mcuboot" }
            return Join-Path $root "build\$Board\boot\$Name\$Config"
        }
        default {
            Fail-ZPlatform "unknown kind '$Kind' for build dir (expected demo, sample, or boot)" -Next "Run this script with -Help for usage."
        }
    }
}

function Get-ZPlatformAppParentDir {
    param([string]$Board, [string]$Kind, [string]$Name)
    $root = Get-ZPlatformRoot
    switch ($Kind) {
        "demo" { return Join-Path $root "build\$Board\demo" }
        "sample" { return Join-Path $root "build\$Board\sample\$Name" }
        "boot" {
            if (-not $Name) { $Name = "mcuboot" }
            return Join-Path $root "build\$Board\boot\$Name"
        }
        default {
            Fail-ZPlatform "unknown kind '$Kind' (expected demo, sample, or boot)" -Next "Run this script with -Help for usage."
        }
    }
}

function Get-ZPlatformAvailableConfigs {
    param([string]$Board, [string]$Kind, [string]$Name)
    $parent = Get-ZPlatformAppParentDir -Board $Board -Kind $Kind -Name $Name
    if (-not (Test-Path -LiteralPath $parent)) { return @() }
    return @(Get-ChildItem -LiteralPath $parent -Directory |
        Where-Object { Test-Path (Join-Path $_.FullName "zephyr") } |
        ForEach-Object { $_.Name })
}

# Remove build artifacts. Returns list of removed paths.
# -All: entire build/
# -Board only: build/<board>/
# -Board -Kind [-Name] [-Config]: one tree or all configs under that app
function Remove-ZPlatformBuild {
    param(
        [switch]$All,
        [string]$Board,
        [string]$Kind,
        [string]$Name,
        [string]$Config
    )
    $root = Get-ZPlatformRoot
    $buildRoot = Join-Path $root "build"
    $removed = @()

    function Remove-One([string]$path) {
        if (Test-Path -LiteralPath $path) {
            Write-Host "Cleaning $path"
            Remove-Item -LiteralPath $path -Recurse -Force
            $script:__zp_removed += $path
        }
    }

    $script:__zp_removed = @()

    if ($All) {
        if (Test-Path -LiteralPath $buildRoot) {
            Write-Host "Cleaning all under $buildRoot"
            Get-ChildItem -LiteralPath $buildRoot -Force | ForEach-Object {
                Remove-Item -LiteralPath $_.FullName -Recurse -Force
                $script:__zp_removed += $_.FullName
            }
            # Keep build/ itself; drop last-build pointer if present
            $meta = Join-Path $buildRoot ".zplatform-last-build"
            if (Test-Path -LiteralPath $meta) {
                Remove-Item -LiteralPath $meta -Force
                $script:__zp_removed += $meta
            }
        } else {
            Write-Host "Nothing to clean ($buildRoot missing)"
        }
        return $script:__zp_removed
    }

    if (-not $Board) {
        Fail-ZPlatform "Board required unless -All" -Next "Pass -Board BOARD or -All`n  Run this script with -Help for usage."
    }

    if (-not $Kind) {
        Remove-One (Join-Path $buildRoot $Board)
        return $script:__zp_removed
    }

    if ($Config) {
        $dir = Get-ZPlatformBuildDir -Board $Board -Kind $Kind -Name $Name -Config $Config
        Remove-One $dir
        return $script:__zp_removed
    }

    # All configs for this app
    $parent = Get-ZPlatformAppParentDir -Board $Board -Kind $Kind -Name $Name
    Remove-One $parent
    return $script:__zp_removed
}

# Resolve an existing build tree for flash/debug. Never rebuilds.
# Priority: explicit Config > matching last-build > sole config > default if present.
function Resolve-ZPlatformBuildDir {
    param(
        [string]$Board,
        [string]$Kind,
        [string]$Name,
        [string]$Config
    )
    if (-not $Board) { $Board = $script:ZPlatformDefaultBoard }

    if ($Config) {
        $dir = Get-ZPlatformBuildDir -Board $Board -Kind $Kind -Name $Name -Config $Config
        if (-not (Test-Path (Join-Path $dir "zephyr"))) {
            $avail = @(Get-ZPlatformAvailableConfigs -Board $Board -Kind $Kind -Name $Name)
            $hint = if ($avail.Count) { "available: $($avail -join ', ')" } else { "none built yet" }
            $buildCmd = Get-ZPlatformBuildHint -Board $Board -Kind $Kind -Name $Name -Config $Config
            Fail-ZPlatform "no build at $dir ($hint)" -Next "Build it first:`n  $buildCmd"
        }
        return @{ Board = $Board; Kind = $Kind; Name = $Name; Config = $Config; BuildDir = $dir }
    }

    $meta = Read-ZPlatformLastBuild
    if ($meta -and $meta.board -eq $Board -and $meta.kind -eq $Kind -and $meta.application -eq $Name) {
        if (Test-Path (Join-Path $meta.build_dir "zephyr")) {
            return @{
                Board = $Board; Kind = $Kind; Name = $Name
                Config = $meta.configuration; BuildDir = $meta.build_dir
            }
        }
    }

    $avail = @(Get-ZPlatformAvailableConfigs -Board $Board -Kind $Kind -Name $Name)
    if ($avail.Count -eq 0) {
        $buildCmd = Get-ZPlatformBuildHint -Board $Board -Kind $Kind -Name $Name -Config "default"
        Fail-ZPlatform "no builds for $Kind/$Name on $Board" -Next "Build it first:`n  $buildCmd"
    }
    if ($avail.Count -eq 1) {
        $c = [string]$avail[0]
        return @{
            Board = $Board; Kind = $Kind; Name = $Name; Config = $c
            BuildDir = (Get-ZPlatformBuildDir -Board $Board -Kind $Kind -Name $Name -Config $c)
        }
    }
    if ($avail -contains "default") {
        return @{
            Board = $Board; Kind = $Kind; Name = $Name; Config = "default"
            BuildDir = (Get-ZPlatformBuildDir -Board $Board -Kind $Kind -Name $Name -Config "default")
        }
    }
    Fail-ZPlatform "multiple configs for $Kind/$Name on $Board ($($avail -join ', '))" -Next "Pass -Config CONFIG (available: $($avail -join ', '))"
}

function Read-ZPlatformLastBuild {
    $meta = Join-Path (Get-ZPlatformRoot) "build\.zplatform-last-build"
    if (-not (Test-Path -LiteralPath $meta)) { return $null }
    $map = @{}
    Get-Content -LiteralPath $meta | ForEach-Object {
        if ($_ -match "^(.*?)=(.*)$") { $map[$Matches[1]] = $Matches[2] }
    }
    return [pscustomobject]@{
        board         = $map["board"]
        kind          = $map["kind"]
        application   = $map["application"]
        configuration = $map["configuration"]
        build_dir     = $map["build_dir"]
    }
}

function Write-ZPlatformLastBuild {
    param($Board, $Application, $BuildDir, $Configuration, $Kind)
    $metaDir = Join-Path (Get-ZPlatformRoot) "build"
    New-Item -ItemType Directory -Force -Path $metaDir | Out-Null
    @"
board=$Board
kind=$Kind
application=$Application
configuration=$Configuration
build_dir=$BuildDir
"@ | Set-Content -Path (Join-Path $metaDir ".zplatform-last-build") -Encoding utf8
}

function Invoke-ZPlatformWest {
    param([Parameter(ValueFromRemainingArguments = $true)]$WestArgs)
    # Run from the repo (same drive as app/build paths). Do NOT cd into the west
    # workspace: on Windows, west's os.path.relpath() fails when cwd is on C:
    # (e.g. ~/zephyrproject) and the source tree is on another drive (E:).
    # ZEPHYR_BASE (set by Initialize-ZPlatformEnv) lets west find the workspace.
    Push-Location $script:ZPlatformRoot
    try {
        & (Get-ZPlatformVenvWest) @WestArgs
        if ($LASTEXITCODE -ne 0) {
            $verb = if ($WestArgs.Count -gt 0) { [string]$WestArgs[0] } else { "command" }
            $hint = switch ($verb) {
                "build" { "Fix the compiler/CMake error shown above, then re-run the build.`n  .\scripts\ps1\setup-zephyr.ps1 -Status" }
                "flash" { "Check the board/probe connection, then retry flash.`n  .\scripts\ps1\setup-zephyr.ps1 -EnsureProbes" }
                "debug" { "Check the board/probe connection and runner, then retry debug (e.g. -Runner jlink).`n  .\scripts\ps1\setup-zephyr.ps1 -EnsureProbes" }
                "twister" { "Check the test path/board and that the repo and west workspace are on the same drive." }
                default { "Inspect the west output above, then retry.`n  .\scripts\ps1\setup-zephyr.ps1 -Status" }
            }
            Fail-ZPlatform "west $verb failed with exit $LASTEXITCODE" -Next $hint
        }
    } finally {
        Pop-Location
    }
}

# Load default board from toolchain.yml if present
$tc = Join-Path $script:ZPlatformRoot "config\toolchain.yml"
if (Test-Path $tc) {
    $m = Select-String -Path $tc -Pattern 'default_board:\s*"?([^"\s]+)"?' | Select-Object -First 1
    if ($m) { $script:ZPlatformDefaultBoard = $m.Matches[0].Groups[1].Value }
}
