@echo off
setlocal EnableExtensions EnableDelayedExpansion
rem Copyright (c) 2026 ZPlatform contributors
rem SPDX-License-Identifier: Apache-2.0
rem
rem Debug an existing ZPlatform build (never rebuilds).
rem Delegates to scripts\ps1\debug.ps1 (OpenOCD wait-for-port + GDB).
rem
rem Usage:
rem   scripts\cmd\debug.cmd [demo|sample NAME] [--board BOARD] [--config CFG] [--runner NAME] [--batch]

set "ZP_CMD=%~dp0"
call "%ZP_CMD%common.cmd" init

set "KIND="
set "NAME="
set "BOARD="
set "CONFIG="
set "RUNNER="
set "BATCH="

if /i "%~1"=="--help" goto help
if /i "%~1"=="-h" goto help
if /i "%~1"=="-Help" goto help

set "FIRST=%~1"
if "%FIRST%"=="" goto parse
if /i "%FIRST:~0,2%"=="--" goto parse
set "KIND=%FIRST%"
shift
if /i not "%KIND%"=="sample" goto parse
if "%~1"=="" goto sample_name_required
set "SAMPLE_ARG=%~1"
if /i "!SAMPLE_ARG:~0,2!"=="--" goto sample_name_required
set "NAME=%~1"
shift

:parse
if "%~1"=="" goto after_parse
if /i "%~1"=="--board" (
  set "BOARD=%~2"
  shift
  shift
  goto parse
)
if /i "%~1"=="--config" (
  set "CONFIG=%~2"
  shift
  shift
  goto parse
)
if /i "%~1"=="--runner" (
  set "RUNNER=%~2"
  shift
  shift
  goto parse
)
if /i "%~1"=="--batch" (
  set "BATCH=1"
  shift
  goto parse
)
if /i "%~1"=="--help" goto help
if /i "%~1"=="-h" goto help
if /i "%~1"=="-Help" goto help
echo ERROR: unknown option %~1 1>&2
goto usage_error

:after_parse
set "PS=%ZPLATFORM_ROOT%\scripts\ps1\debug.ps1"

rem Assemble argv for powershell -File (each token separate).
set "A="
if defined KIND set "A=!A! !KIND!"
if defined NAME set "A=!A! !NAME!"
if defined BOARD set "A=!A! -Board !BOARD!"
if defined CONFIG set "A=!A! -Config !CONFIG!"
if defined RUNNER set "A=!A! -Runner !RUNNER!"
if defined BATCH set "A=!A! -Batch"

powershell -NoProfile -ExecutionPolicy Bypass -File "%PS%"!A!
exit /b %ERRORLEVEL%

:help
echo Usage: scripts\cmd\debug.cmd [demo^|sample NAME] [--board BOARD] [--config CFG] [--runner NAME] [--batch]
echo.
echo Attach GDB to an existing ELF ^(never rebuilds^).
echo.
echo Options:
echo   --board BOARD    Target board ^(default: %ZPLATFORM_DEFAULT_BOARD%^)
echo   --config CFG     default^|debug^|release^|profile^|mcuboot ^(same config you built^)
echo   --runner NAME    Override runner ^(openocd^|jlink^|...^)
echo   --batch          Non-interactive smoke attach ^(print pc/bt and quit^)
echo   -h, --help       Show this help
echo.
echo   No app args: debug the last build from build\.zplatform-last-build.
echo   Default runner follows the board; nrf52840dk/nrf52840 uses J-Link.
echo.
echo Examples:
echo   scripts\cmd\debug.cmd demo --config default
echo   scripts\cmd\debug.cmd sample gpio --batch
echo   scripts\cmd\debug.cmd demo --board nrf52840dk/nrf52840
echo.
echo Prerequisites:
echo   Build the app first; connect the board/probe.
echo   Missing probe drivers: scripts\cmd\setup-zephyr.cmd --ensure-probes
echo.
echo Related:
echo   scripts\cmd\build.cmd --help
echo   scripts\cmd\flash.cmd --help
echo   docs\boards\
exit /b 0

:usage_error
echo Run: scripts\cmd\debug.cmd --help 1>&2
exit /b 2

:sample_name_required
echo ERROR: sample name required ^(e.g. sample gpio^) 1>&2
goto usage_error
