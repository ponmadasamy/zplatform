# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0

[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Kind,
    [Parameter(Position = 1)][string]$Name,
    [string]$Board,
    [string]$Config,
    [string]$Runner,
    [switch]$Batch,
    [switch]$Help
)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\common.ps1"

if ($Help) {
    Write-Host @"
Usage:
  .\scripts\ps1\debug.ps1 [demo|sample <name>] [-Board BOARD] [-Config CFG] [-Runner NAME]

  Never rebuilds - attaches GDB to an existing ELF.
  Pick the same -Config you built (default vs mcuboot use different load addresses).

  Default runner follows the board; nrf52840dk/nrf52840 uses J-Link.
  For OpenOCD, Windows starts the server, waits until the GDB port is listening,
  then launches GDB (avoids a west race that drops the remote link).

  STM3210E-EVAL + STLINK-V3MINI:
  - If Tamper put the MCU in STANDBY, press Wakeup (or flash again) before debug.
  - GDB attaches halted; type 'c' to continue, 'monitor reset halt' to reset.
  - Quit with 'quit'.

  -Batch   Non-interactive smoke: print pc/bt and quit (for CI / script checks).

Examples:
  .\scripts\ps1\debug.ps1 demo -Config default
  .\scripts\ps1\debug.ps1 sample gpio
  .\scripts\ps1\debug.ps1 sample gpio -Batch
"@
    exit 0
}

function Wait-TcpPort {
    param([string]$HostName = "127.0.0.1", [int]$Port = 3333, [int]$TimeoutSec = 20)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        try {
            $client = [System.Net.Sockets.TcpClient]::new()
            $iar = $client.BeginConnect($HostName, $Port, $null, $null)
            if ($iar.AsyncWaitHandle.WaitOne(500)) {
                $client.EndConnect($iar)
                $client.Close()
                return $true
            }
            $client.Close()
        } catch {
            # retry
        }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Get-RunnerTools {
    param([string]$BuildDir)
    $yaml = Join-Path $BuildDir "zephyr\runners.yaml"
    if (-not (Test-Path $yaml)) {
        throw "runners.yaml missing at $yaml - build the app first"
    }
    $text = Get-Content $yaml -Raw
    $gdb = [regex]::Match($text, '(?m)^\s*gdb:\s*(.+)\s*$').Groups[1].Value.Trim()
    $openocd = [regex]::Match($text, '(?m)^\s*openocd:\s*(.+)\s*$').Groups[1].Value.Trim()
    $cfg = [regex]::Match($text, '--config=([^\s]+)').Groups[1].Value.Trim()
    $search = @()
    foreach ($m in [regex]::Matches($text, '(?m)^\s*-\s*(C:/[^\r\n]+openocd/scripts)\s*$')) {
        $search += $m.Groups[1].Value.Trim()
    }
    if (-not $gdb -or -not (Test-Path $gdb)) { throw "gdb path not found in runners.yaml: $gdb" }
    if (-not $openocd -or -not (Test-Path $openocd)) { throw "openocd path not found in runners.yaml: $openocd" }
    if (-not $cfg -or -not (Test-Path $cfg)) { throw "openocd --config not found: $cfg" }
    return [pscustomobject]@{
        Gdb     = $gdb
        OpenOcd = $openocd
        Config  = $cfg
        Search  = $search
        Elf     = (Join-Path $BuildDir "zephyr\zephyr.elf")
    }
}

function Get-JLinkDebugTools {
    param([string]$BuildDir)
    $yaml = Join-Path $BuildDir "zephyr\runners.yaml"
    if (-not (Test-Path $yaml)) {
        throw "runners.yaml missing at $yaml - build the app first"
    }
    $text = Get-Content $yaml -Raw
    $gdb = [regex]::Match($text, '(?m)^\s*gdb:\s*(.+?)\s*$').Groups[1].Value.Trim()
    if (-not $gdb -or -not (Test-Path $gdb)) { throw "gdb path not found in runners.yaml: $gdb" }

    $block = [regex]::Match($text, '(?ms)^  jlink:\s*\r?\n((?:    .*(?:\r?\n|$))*)').Groups[1].Value
    $device = [regex]::Match($block, '--device=([^\s"]+)').Groups[1].Value.Trim()
    $speed = [regex]::Match($block, '--speed=([^\s"]+)').Groups[1].Value.Trim()
    if (-not $device) { throw "runners.yaml missing jlink --device" }
    if (-not $speed) { $speed = "auto" }

    $server = $null
    foreach ($name in @("JLinkGDBServerCL.exe", "JLinkGDBServer.exe", "JLinkGDBServerCL", "JLinkGDBServer")) {
        $cmd = Get-Command $name -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd -and $cmd.Source) { $server = $cmd.Source; break }
    }
    if (-not $server -and $env:OS -eq "Windows_NT") {
        $roots = @()
        if ($env:ProgramFiles) { $roots += (Join-Path $env:ProgramFiles "SEGGER") }
        if (${env:ProgramFiles(x86)}) { $roots += (Join-Path ${env:ProgramFiles(x86)} "SEGGER") }
        foreach ($root in $roots) {
            foreach ($pattern in @(
                    (Join-Path $root "JLink\JLinkGDBServerCL.exe"),
                    (Join-Path $root "JLink\JLinkGDBServer.exe"),
                    (Join-Path $root "JLink_V*\JLinkGDBServerCL.exe"),
                    (Join-Path $root "JLink_V*\JLinkGDBServer.exe"),
                    (Join-Path $root "JLink\JLink_V*\JLinkGDBServerCL.exe"),
                    (Join-Path $root "JLink\JLink_V*\JLinkGDBServer.exe"))) {
                $match = Get-ChildItem -Path $pattern -File -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($match) { $server = $match.FullName; break }
            }
            if ($server) { break }
        }
    }
    if (-not $server) { throw "J-Link GDB server not found - install SEGGER J-Link or add it to PATH" }

    return [pscustomobject]@{
        Gdb       = $gdb
        GdbServer = $server
        Device    = $device
        Speed     = $speed
        Elf       = (Join-Path $BuildDir "zephyr\zephyr.elf")
    }
}

function Start-JLinkDebugServer {
    param($Tools, [int]$Port = 2331)
    Get-Process -Name "JLinkGDBServer*" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 300

    function Escape-WinArg([string]$s) {
        if ($s -notmatch '[ \t"]') { return $s }
        return '"' + ($s -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
    }

    $tokens = [System.Collections.Generic.List[string]]::new()
    foreach ($t in @("-select", "usb", "-port", "$Port", "-if", "swd", "-speed", $Tools.Speed,
            "-device", $Tools.Device, "-silent", "-endian", "little")) {
        $tokens.Add($t)
    }
    if ((Split-Path $Tools.GdbServer -Leaf) -notmatch 'CL(\.exe)?$') {
        $tokens.Add("-nogui")
    }
    $argLine = ($tokens | ForEach-Object { Escape-WinArg $_ }) -join " "

    $errLog = Join-Path $env:TEMP "zplatform-jlink-debug.err.log"
    $outLog = Join-Path $env:TEMP "zplatform-jlink-debug.out.log"
    Remove-Item $errLog, $outLog -ErrorAction SilentlyContinue

    $proc = Start-Process -FilePath $Tools.GdbServer -ArgumentList $argLine -PassThru `
        -RedirectStandardError $errLog -RedirectStandardOutput $outLog -WindowStyle Hidden

    if (-not (Wait-TcpPort -Port $Port -TimeoutSec 25)) {
        if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
        $tail = @()
        if (Test-Path $errLog) { $tail += Get-Content $errLog -Raw }
        if (Test-Path $outLog) { $tail += Get-Content $outLog -Raw }
        if (-not $tail) { $tail = @("(no log)") }
        throw "J-Link GDB server did not open port $Port.`n$($tail -join "`n")"
    }

    Write-Host "J-Link GDB server ready on port $Port"
    return $proc
}

function Start-OpenOcdDebugServer {
    param($Tools)
    Get-Process -Name openocd -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Milliseconds 300

    function Escape-WinArg([string]$s) {
        if ($s -notmatch '[ \t"]') { return $s }
        return '"' + ($s -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
    }

    $tokens = [System.Collections.Generic.List[string]]::new()
    $tokens.Add("-f"); $tokens.Add($Tools.Config)
    foreach ($s in $Tools.Search) {
        $tokens.Add("-s"); $tokens.Add($s)
    }
    foreach ($c in @(
            "tcl_port 6666",
            "telnet_port 4444",
            "gdb_port 3333",
            "init",
            "targets",
            "reset halt"
        )) {
        $tokens.Add("-c"); $tokens.Add($c)
    }
    $argLine = ($tokens | ForEach-Object { Escape-WinArg $_ }) -join " "

    $errLog = Join-Path $env:TEMP "zplatform-openocd-debug.err.log"
    $outLog = Join-Path $env:TEMP "zplatform-openocd-debug.out.log"
    Remove-Item $errLog, $outLog -ErrorAction SilentlyContinue

    $proc = Start-Process -FilePath $Tools.OpenOcd -ArgumentList $argLine -PassThru `
        -RedirectStandardError $errLog -RedirectStandardOutput $outLog -WindowStyle Hidden

    if (-not (Wait-TcpPort -Port 3333 -TimeoutSec 25)) {
        if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
        $tail = @()
        if (Test-Path $errLog) { $tail += Get-Content $errLog -Raw }
        if (Test-Path $outLog) { $tail += Get-Content $outLog -Raw }
        if (-not $tail) { $tail = @("(no log)") }
        throw "OpenOCD did not open GDB port 3333.`n$($tail -join "`n")"
    }

    Write-Host "OpenOCD GDB server ready on port 3333"
    return $proc
}

Initialize-ZPlatformEnv

if ($Kind) {
    if (-not $Board) { $Board = $script:ZPlatformDefaultBoard }
    $app = Resolve-ZPlatformApp -Kind $Kind -Name $Name -Board $Board
    $resolved = Resolve-ZPlatformBuildDir -Board $Board -Kind $app.Kind -Name $app.Name -Config $Config
    $buildDir = $resolved.BuildDir
} else {
    $meta = Read-ZPlatformLastBuild
    if (-not $meta) { throw "no previous build - build first" }
    if ($Board -and $Board -ne $meta.board) {
        throw "saved build targets $($meta.board); select a $Board build with demo|sample"
    }
    if ($Config -and $Config -ne $meta.configuration) {
        if (-not $Board) { $Board = $meta.board }
        $resolved = Resolve-ZPlatformBuildDir -Board $Board -Kind $meta.kind -Name $meta.application -Config $Config
        $buildDir = $resolved.BuildDir
        $Board = $resolved.Board
    } else {
        $Board = $meta.board
        $buildDir = $meta.build_dir
        if (-not (Test-Path (Join-Path $buildDir "zephyr"))) {
            throw "last build missing at $buildDir - rebuild or pass demo|sample -Config"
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

$elf = Join-Path $buildDir "zephyr\zephyr.elf"
if (-not (Test-Path $elf)) { throw "ELF missing: $elf - build first" }

# J-Link batch mode starts its GDB server directly so the diagnostic
# commands match the OpenOCD -Batch path.
if ($Runner -and $Runner -in @("jlink", "jlinkexe") -and $Batch) {
    $jlinkTools = Get-JLinkDebugTools -BuildDir $buildDir
    Write-Host "Debugging $elf (J-Link -Batch)"
    Write-Host "J-Link device: $($jlinkTools.Device) speed: $($jlinkTools.Speed)"
    $jlinkProc = $null
    try {
        $jlinkProc = Start-JLinkDebugServer -Tools $jlinkTools -Port 2331
        $gdbArgs = @(
            "-q",
            "-ex", "set confirm off",
            "-ex", "set pagination off",
            "-ex", "target extended-remote 127.0.0.1:2331",
            "-ex", "monitor halt",
            "-ex", "monitor reset",
            "-ex", "monitor halt",
            "-batch",
            "-ex", "echo === DEBUG ATTACH OK ===",
            "-ex", "info registers pc",
            "-ex", "bt 4",
            "-ex", "monitor go",
            "-ex", "disconnect",
            "-ex", "quit"
        )
        $gdbArgs += $jlinkTools.Elf

        & $jlinkTools.Gdb @gdbArgs
        if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) {
            throw "gdb exited with $LASTEXITCODE"
        }
    } finally {
        if ($jlinkProc -and -not $jlinkProc.HasExited) {
            Stop-Process -Id $jlinkProc.Id -Force -ErrorAction SilentlyContinue
        }
        Get-Process -Name "JLinkGDBServer*" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    }
    exit 0
}

# Non-openocd runners still go through west.
if ($Runner -and $Runner -ne "openocd") {
    Write-Host "Debugging $elf (west -r $Runner)"
    $argsList = @("-d", $buildDir, "-r", $Runner)
    if ($Batch) { $argsList += @("--", "--batch") }
    Invoke-ZPlatformWest debug @argsList
    exit 0
}

$tools = Get-RunnerTools -BuildDir $buildDir
Write-Host "Debugging $elf"
Write-Host "OpenOCD config: $($tools.Config)"

$ocdProc = $null
try {
    $ocdProc = Start-OpenOcdDebugServer -Tools $tools

    $gdbArgs = @(
        "-q",
        "-ex", "set confirm off",
        "-ex", "set pagination off",
        "-ex", "target extended-remote :3333",
        "-ex", "monitor reset halt"
    )
    if ($Batch) {
        $gdbArgs += @(
            "-batch",
            "-ex", "echo === DEBUG ATTACH OK ===",
            "-ex", "info registers pc",
            "-ex", "bt 4",
            "-ex", "disconnect",
            "-ex", "quit"
        )
    } else {
        Write-Host "GDB ready. Useful: c | Ctrl+C | bt | monitor reset halt | quit"
    }
    $gdbArgs += $tools.Elf

    & $tools.Gdb @gdbArgs
    if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) {
        throw "gdb exited with $LASTEXITCODE"
    }
} finally {
    if ($ocdProc -and -not $ocdProc.HasExited) {
        Stop-Process -Id $ocdProc.Id -Force -ErrorAction SilentlyContinue
    }
    Get-Process -Name openocd -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}
