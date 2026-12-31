@echo off
setlocal EnableExtensions EnableDelayedExpansion
rem Copyright (c) 2026 ZPlatform contributors
rem SPDX-License-Identifier: Apache-2.0
rem
rem Run Twister / Ztest (Windows cmd.exe).
rem
rem Usage:
rem   scripts\cmd\test.cmd [platform/smoke] [--board BOARD] [--native]

set "ZP_CMD=%~dp0"
call "%ZP_CMD%common.cmd" init

set "FOCUS="
set "BOARD=%ZPLATFORM_DEFAULT_BOARD%"
set "NATIVE="

if /i "%~1"=="--help" goto help
if /i "%~1"=="-h" goto help
if /i "%~1"=="-Help" goto help

set "FIRST=%~1"
if not "%FIRST%"=="" if /i not "%FIRST:~0,2%"=="--" (
  set "FOCUS=%~1"
  shift
)

:parse
if "%~1"=="" goto after_parse
if /i "%~1"=="--board" (
  if "%~2"=="" (
    echo ERROR: --board requires a board name 1>&2
    goto usage_error
  )
  set "BOARD=%~2"
  shift
  shift
  goto parse
)
if /i "%~1"=="--native" (
  set "NATIVE=1"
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

rem Twister fails across Windows drives (repo vs west workspace).
for %%I in ("%ZPLATFORM_ROOT%") do set "ZP_REPO_DRV=%%~dI"
for %%I in ("%ZPLATFORM_WEST_WORKSPACE%") do set "ZP_WS_DRV=%%~dI"
if /i not "%ZP_REPO_DRV%"=="%ZP_WS_DRV%" (
  echo ERROR: twister cannot load tests across Windows drives. 1>&2
  echo   repo      : %ZPLATFORM_ROOT% 1>&2
  echo   workspace : %ZPLATFORM_WEST_WORKSPACE% 1>&2
  echo Next: Put zplatform on the same drive as the west workspace, or set ZPLATFORM_WEST_WORKSPACE to a workspace on %ZP_REPO_DRV%. 1>&2
  exit /b 1
)

set "TEST_ROOT=%ZPLATFORM_ROOT%\tests"
if defined FOCUS set "TEST_ROOT=%TEST_ROOT%\%FOCUS%"
if not exist "%TEST_ROOT%" (
  echo ERROR: test path not found: %TEST_ROOT% 1>&2
  echo Next: Check tests\ for available test paths, then retry. 1>&2
  exit /b 1
)

set "OUTDIR=%ZPLATFORM_ROOT%\build\twister"
if not exist "%OUTDIR%" mkdir "%OUTDIR%"

echo ========================================
echo ZPlatform Twister
echo ========================================
echo ZEPHYR_BASE : %ZEPHYR_BASE%
echo Workspace   : %ZPLATFORM_WEST_WORKSPACE%
echo west        : %ZPLATFORM_WEST%
echo ========================================

set "TW_ARGS=-T %TEST_ROOT% -O %OUTDIR% -v --board-root %ZPLATFORM_ROOT% -x=-DZEPHYR_EXTRA_MODULES=%ZPLATFORM_ROOT% -x=-DBOARD_ROOT=%ZPLATFORM_ROOT%"
if defined NATIVE (
  set "TW_ARGS=!TW_ARGS! -p native_sim"
) else (
  set "TW_ARGS=!TW_ARGS! -p %BOARD% --build-only"
  echo Note: default mode is --build-only ^(no hardware execution^).
)

set "WEST_CMDLINE=twister !TW_ARGS!"
call "%ZP_CMD%common.cmd" west
rem Capture west's status immediately. ZP_FAIL_RC is only set by the fail helper.
set "WEST_RC=!ERRORLEVEL!"
if !WEST_RC! NEQ 0 (
  echo ERROR: west twister failed 1>&2
  echo Next: Check the test path/board and the Twister output above, then retry. 1>&2
  exit /b !WEST_RC!
)
exit /b 0

:help
echo Usage: scripts\cmd\test.cmd [focus] [--board BOARD] [--native]
echo.
echo Run Ztest / Twister tests for ZPlatform.
echo.
echo Options:
echo   focus           Optional test path under tests\ ^(e.g. platform/smoke^)
echo   --board BOARD   Target board for build-only runs ^(default: %ZPLATFORM_DEFAULT_BOARD%^)
echo   --native        Build/run for native_sim instead of hardware board
echo   -h, --help      Show this help
echo.
echo Examples:
echo   scripts\cmd\test.cmd
echo   scripts\cmd\test.cmd platform/smoke
echo   scripts\cmd\test.cmd platform/smoke --native
echo.
echo Prerequisites:
echo   Run scripts\cmd\setup-zephyr.cmd --ensure once per machine/checkout.
echo   Repo and west workspace must be on the same Windows drive for Twister.
echo.
echo Related:
echo   scripts\cmd\setup-zephyr.cmd --help
echo   tests\
exit /b 0

:usage_error
echo Run: scripts\cmd\test.cmd --help 1>&2
exit /b 2
