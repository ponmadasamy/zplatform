@echo off
setlocal EnableExtensions EnableDelayedExpansion
rem Copyright (c) 2026 ZPlatform contributors
rem SPDX-License-Identifier: Apache-2.0
rem
rem ZPlatform Zephyr environment manager (Windows cmd.exe).
rem Use when PowerShell script execution is blocked.
rem
rem Usage:
rem   scripts\cmd\setup-zephyr.cmd [--status] [--ensure] [--sync] ...

set "ZP_CMD=%~dp0"
call "%ZP_CMD%common.cmd" init

set "DO_STATUS="
set "DO_ENSURE="
set "DO_SYNC="
set "DO_SYNC_MANIFEST="
set "DO_CHECK_LATEST="
set "DO_UPDATE="
set "DO_ENSURE_PROBES="
set "PROBE_BOARD="
set "DO_HELP="

:parse
if "%~1"=="" goto after_parse
if /i "%~1"=="--status" (
  set "DO_STATUS=1"
  shift
  goto parse
)
if /i "%~1"=="--ensure" (
  set "DO_ENSURE=1"
  shift
  goto parse
)
if /i "%~1"=="--sync" (
  set "DO_SYNC=1"
  shift
  goto parse
)
if /i "%~1"=="--sync-manifest" (
  set "DO_SYNC_MANIFEST=1"
  shift
  goto parse
)
if /i "%~1"=="--check-latest" (
  set "DO_CHECK_LATEST=1"
  shift
  goto parse
)
if /i "%~1"=="--update" (
  set "DO_UPDATE=1"
  shift
  goto parse
)
if /i "%~1"=="--ensure-probes" (
  set "DO_ENSURE_PROBES=1"
  shift
  goto parse
)
if /i "%~1"=="--board" (
  if "%~2"=="" (
    echo ERROR: --board requires a board name 1>&2
    goto usage_error
  )
  if /i "%~2"=="--help" goto usage_error
  set "PROBE_BOARD=%~2"
  shift
  shift
  goto parse
)
if /i "%~1"=="--help" (
  set "DO_HELP=1"
  shift
  goto parse
)
if /i "%~1"=="-h" (
  set "DO_HELP=1"
  shift
  goto parse
)
if /i "%~1"=="-Help" (
  set "DO_HELP=1"
  shift
  goto parse
)
echo ERROR: unknown option %~1 1>&2
goto usage_error

:usage_error
echo Run: scripts\cmd\setup-zephyr.cmd --help 1>&2
exit /b 2

:after_parse
if defined DO_HELP (
  echo Usage: scripts\cmd\setup-zephyr.cmd [options]
  echo.
  echo Create and validate the ZPlatform Zephyr environment.
  echo.
  echo Options:
  echo   --status           Show environment status
  echo   --ensure           Install host tools if needed, create/validate environment
  echo   --sync             west update to pinned Zephyr revision
  echo   --sync-manifest    Copy toolchain.yml revision into west.yml
  echo   --check-latest     Query official Zephyr releases ^(no pin change^)
  echo   --update           Same as --check-latest
  echo   --ensure-probes    Detect/install debug-probe drivers for supported boards
  echo   --board BOARD      Limit --ensure-probes to one board
  echo   -h, --help         Show this help
  echo.
  echo Examples:
  echo   scripts\cmd\setup-zephyr.cmd --ensure
  echo   scripts\cmd\setup-zephyr.cmd --status
  echo   scripts\cmd\setup-zephyr.cmd --sync
  echo   scripts\cmd\setup-zephyr.cmd --ensure-probes --board nrf52840dk/nrf52840
  echo.
  echo No options runs --ensure --status.
  echo.
  echo Prerequisites:
  echo   Python ^>= 3.12 and network access for first-time setup.
  echo   Default west workspace: ~/zephyrproject ^(override ZPLATFORM_WEST_WORKSPACE^).
  echo.
  echo Related:
  echo   docs\environment.md
  echo   scripts\README.md
  exit /b 0
)

set "NEED_INSTALL="
if defined DO_ENSURE set "NEED_INSTALL=1"
if defined DO_SYNC set "NEED_INSTALL=1"
if defined DO_ENSURE_PROBES set "NEED_INSTALL=1"
if not defined DO_STATUS if not defined DO_ENSURE if not defined DO_SYNC if not defined DO_SYNC_MANIFEST if not defined DO_CHECK_LATEST if not defined DO_UPDATE if not defined DO_ENSURE_PROBES (
  set "NEED_INSTALL=1"
)

set "BOOT_PY="
if exist "%ZPLATFORM_PY%" (
  "%ZPLATFORM_PY%" -c "import sys; raise SystemExit(0 if sys.version_info >= (3,12) else 1)" >nul 2>&1
  if not errorlevel 1 set "BOOT_PY=%ZPLATFORM_PY%"
)
if not defined BOOT_PY (
  where py >nul 2>&1 && (
    py -3.12 -c "import sys; raise SystemExit(0 if sys.version_info >= (3,12) else 1)" >nul 2>&1
    if not errorlevel 1 set "BOOT_PY=py -3.12"
  )
)
if not defined BOOT_PY (
  where python >nul 2>&1 && (
    python -c "import sys; raise SystemExit(0 if sys.version_info >= (3,12) else 1)" >nul 2>&1
    if not errorlevel 1 set "BOOT_PY=python"
  )
)
if not defined BOOT_PY if defined NEED_INSTALL (
  echo Host Python ^>= 3.12 not found - installing Python.Python.3.12 via winget
  winget install -e --id Python.Python.3.12 --scope user --accept-package-agreements --accept-source-agreements --disable-interactivity
  if exist "%LOCALAPPDATA%\Programs\Python\Python312\python.exe" (
    set "PATH=%LOCALAPPDATA%\Programs\Python\Python312;%LOCALAPPDATA%\Programs\Python\Launcher;%PATH%"
  )
  where py >nul 2>&1 && set "BOOT_PY=py -3.12"
  if not defined BOOT_PY if exist "%LOCALAPPDATA%\Programs\Python\Python312\python.exe" (
    set "BOOT_PY=%LOCALAPPDATA%\Programs\Python\Python312\python.exe"
  )
)
if not defined BOOT_PY (
  echo ERROR: Python ^>= 3.12 required. 1>&2
  echo Next: Install host prerequisites and create the environment: 1>&2
  echo   scripts\cmd\setup-zephyr.cmd --ensure 1>&2
  exit /b 1
)

set "PY_ARGS="
if defined DO_STATUS set "PY_ARGS=!PY_ARGS! --status"
if defined DO_ENSURE set "PY_ARGS=!PY_ARGS! --ensure"
if defined DO_SYNC set "PY_ARGS=!PY_ARGS! --sync"
if defined DO_SYNC_MANIFEST set "PY_ARGS=!PY_ARGS! --sync-manifest"
if defined DO_CHECK_LATEST set "PY_ARGS=!PY_ARGS! --check-latest"
if defined DO_UPDATE set "PY_ARGS=!PY_ARGS! --update"
if defined DO_ENSURE_PROBES set "PY_ARGS=!PY_ARGS! --ensure-probes"
if defined PROBE_BOARD set "PY_ARGS=!PY_ARGS! --board "!PROBE_BOARD!""

if not defined DO_STATUS if not defined DO_ENSURE if not defined DO_SYNC if not defined DO_SYNC_MANIFEST if not defined DO_CHECK_LATEST if not defined DO_UPDATE if not defined DO_ENSURE_PROBES (
  set "PY_ARGS=!PY_ARGS! --ensure --status"
)

if /i "!BOOT_PY!"=="py -3.12" (
  py -3.12 "!ZPLATFORM_ENV_PY!" !PY_ARGS!
) else (
  "!BOOT_PY!" "!ZPLATFORM_ENV_PY!" !PY_ARGS!
)
exit /b %ERRORLEVEL%
