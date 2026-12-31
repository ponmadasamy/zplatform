@echo off
setlocal EnableExtensions EnableDelayedExpansion
rem Copyright (c) 2026 ZPlatform contributors
rem SPDX-License-Identifier: Apache-2.0
rem
rem Flash an existing ZPlatform build (never rebuilds).
rem
rem Usage:
rem   scripts\cmd\flash.cmd [demo|sample NAME] [--board BOARD] [--config CFG] [--erase] [--runner NAME]

set "ZP_CMD=%~dp0"
call "%ZP_CMD%common.cmd" init

set "KIND="
set "NAME="
set "BOARD="
set "CONFIG="
set "ERASE="
set "RUNNER="
set "APP_DISP="
set "BUILD_DIR="
set "CFG="

if /i "%~1"=="--help" goto help
if /i "%~1"=="-h" goto help
if /i "%~1"=="-Help" goto help

set "FIRST=%~1"
if "%FIRST%"=="" goto parse
if /i "%FIRST:~0,2%"=="--" goto parse
set "KIND=%FIRST%"
shift
if /i not "%KIND%"=="sample" goto take_demo_name
if "%~1"=="" goto sample_name_required
set "SAMPLE_ARG=%~1"
if /i "!SAMPLE_ARG:~0,2!"=="--" goto sample_name_required
set "NAME=%~1"
shift
goto parse

:take_demo_name
if /i "%KIND%"=="demo" set "NAME=demo"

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
if /i "%~1"=="--erase" (
  set "ERASE=1"
  shift
  goto parse
)
if /i "%~1"=="--runner" (
  set "RUNNER=%~2"
  shift
  shift
  goto parse
)
if /i "%~1"=="--help" goto help
if /i "%~1"=="-h" goto help
if /i "%~1"=="-Help" goto help
echo ERROR: unknown option %~1 1>&2
goto usage_error

:after_parse
call "%ZP_CMD%common.cmd" setup_env
if errorlevel 1 exit /b 1

if defined KIND (
  if not defined BOARD set "BOARD=%ZPLATFORM_DEFAULT_BOARD%"
  call "%ZP_CMD%common.cmd" resolve_app "%KIND%" "%NAME%" "!BOARD!"
  if errorlevel 1 exit /b 1
  if not defined CONFIG set "CONFIG=default"
  call "%ZP_CMD%common.cmd" build_dir "!BOARD!" "!APP_KIND!" "!APP_NAME!" "!CONFIG!"
  if not exist "!BUILD_DIR!\zephyr" goto missing_build
  set "APP_DISP=!APP_NAME!"
  set "CFG=!CONFIG!"
) else (
  set "REQ_BOARD=!BOARD!"
  set "META=%ZPLATFORM_ROOT%\build\.zplatform-last-build"
  if not exist "!META!" goto missing_meta
  for /f "usebackq tokens=1,* delims==" %%A in ("!META!") do (
    if /i "%%A"=="board" set "BOARD=%%B"
    if /i "%%A"=="build_dir" set "BUILD_DIR=%%B"
    if /i "%%A"=="application" set "APP_DISP=%%B"
    if /i "%%A"=="configuration" set "CFG=%%B"
    if /i "%%A"=="kind" set "KIND=%%B"
  )
  if defined REQ_BOARD if /i not "!REQ_BOARD!"=="!BOARD!" goto board_mismatch
  if defined CONFIG if /i not "!CONFIG!"=="!CFG!" (
    call "%ZP_CMD%common.cmd" build_dir "!BOARD!" "!KIND!" "!APP_DISP!" "!CONFIG!"
    set "CFG=!CONFIG!"
  )
  if not exist "!BUILD_DIR!\zephyr" goto last_build_missing
)

if not defined RUNNER if /i "!BOARD!"=="nrf52840dk/nrf52840" set "RUNNER=jlink"

if defined RUNNER (
  "%ZPLATFORM_PY%" "%ZPLATFORM_ENV_PY%" --require-flash-tools --board !BOARD! --runner !RUNNER!
) else (
  "%ZPLATFORM_PY%" "%ZPLATFORM_ENV_PY%" --require-flash-tools --board !BOARD!
)
if errorlevel 1 exit /b 1

set "FLASH_ARGS=-d %BUILD_DIR%"
if defined ERASE set "FLASH_ARGS=!FLASH_ARGS! --erase"
if defined RUNNER set "FLASH_ARGS=!FLASH_ARGS! -r %RUNNER%"

echo Flashing board=%BOARD% app=%APP_DISP% config=%CFG% dir=%BUILD_DIR%
set "WEST_CMDLINE=flash !FLASH_ARGS!"
call "%ZP_CMD%common.cmd" west
if errorlevel 1 goto west_flash_failed
echo Flash complete.
exit /b 0

:help
echo Usage: scripts\cmd\flash.cmd [demo^|sample NAME] [--board BOARD] [--config CFG] [--erase] [--runner NAME]
echo.
echo Program an existing build ^(never rebuilds^).
echo.
echo Options:
echo   --board BOARD    Target board ^(default: %ZPLATFORM_DEFAULT_BOARD%^)
echo   --config CFG     default^|debug^|release^|profile^|mcuboot ^(matching build config^)
echo   --erase          Full chip erase before program
echo   --runner NAME    Override runner ^(stm32cubeprogrammer^|openocd^|jlink^|...^)
echo   -h, --help       Show this help
echo.
echo   No app args: flash the last build from build\.zplatform-last-build.
echo   --config mcuboot flashes slot0 only; use scripts\ps1\mcuboot_demo.ps1 -Flash for boot+app.
echo.
echo Examples:
echo   scripts\cmd\flash.cmd demo --config default
echo   scripts\cmd\flash.cmd demo --config mcuboot
echo   scripts\cmd\flash.cmd sample gpio --config default
echo   scripts\cmd\flash.cmd demo --board nrf52840dk/nrf52840
echo.
echo Prerequisites:
echo   Build the app first; connect the board/probe.
echo   Missing probe drivers: scripts\cmd\setup-zephyr.cmd --ensure-probes
echo.
echo Related:
echo   scripts\cmd\build.cmd --help
echo   scripts\cmd\debug.cmd --help
echo   docs\boards\
exit /b 0

:usage_error
echo Run: scripts\cmd\flash.cmd --help 1>&2
exit /b 2

:sample_name_required
echo ERROR: sample name required ^(e.g. sample gpio^) 1>&2
goto usage_error

:missing_build
echo ERROR: no build at !BUILD_DIR! 1>&2
echo Next: Build it first, then retry flash. 1>&2
if /i "!APP_KIND!"=="sample" (
  echo   scripts\cmd\build.cmd sample !APP_NAME! --board !BOARD! 1>&2
) else (
  echo   scripts\cmd\build.cmd demo --board !BOARD! 1>&2
)
exit /b 1

:missing_meta
echo ERROR: no previous build metadata 1>&2
echo Next: Build an app first, or pass demo^|sample: 1>&2
echo   scripts\cmd\build.cmd demo --board %ZPLATFORM_DEFAULT_BOARD% 1>&2
exit /b 1

:board_mismatch
echo ERROR: saved build targets !BOARD!; cannot use it for board !REQ_BOARD! 1>&2
echo Next: Select a !REQ_BOARD! build explicitly: 1>&2
echo   scripts\cmd\flash.cmd demo --board !REQ_BOARD! 1>&2
exit /b 1

:last_build_missing
echo ERROR: last build missing at !BUILD_DIR! 1>&2
echo Next: Rebuild the app, then retry flash. 1>&2
exit /b 1

:west_flash_failed
echo ERROR: west flash failed 1>&2
echo Next: Check the board/probe connection, then retry flash. 1>&2
echo   scripts\cmd\setup-zephyr.cmd --ensure-probes 1>&2
exit /b 1
