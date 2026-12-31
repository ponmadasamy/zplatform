@echo off
setlocal EnableExtensions EnableDelayedExpansion
rem Copyright (c) 2026 ZPlatform contributors
rem SPDX-License-Identifier: Apache-2.0
rem
rem Clean ZPlatform build outputs.
rem
rem   scripts\cmd\clean.cmd --all
rem   scripts\cmd\clean.cmd --board stm3210e_eval
rem   scripts\cmd\clean.cmd demo --board stm3210e_eval --config default
rem   scripts\cmd\clean.cmd sample gpio --board stm3210e_eval

set "ZP_CMD=%~dp0"
call "%ZP_CMD%common.cmd" init

if "%~1"=="" goto missing_arg
if /i "%~1"=="--help" goto help
if /i "%~1"=="-h" goto help
if /i "%~1"=="-Help" goto help

set "ALL="
set "BOARD="
set "KIND="
set "NAME="
set "CFG="

if /i "%~1"=="--all" goto take_all
if /i "%~1"=="--board" goto take_board_only
if /i "%~1"=="demo" goto take_demo
if /i "%~1"=="sample" goto take_sample
if /i "%~1"=="boot" goto take_boot
echo ERROR: unknown argument %~1 1>&2
goto usage_error

:take_all
set "ALL=1"
shift
rem After SHIFT, check the remaining argument outside the --all block so %1
rem reflects the post-shift value (CMD does not update %1 inside parentheses).
if not "%~1"=="" (
  echo ERROR: --all cannot be combined with --board / kind / --config 1>&2
  goto usage_error
)
goto do_all

:take_board_only
set "BOARD=%~2"
if not defined BOARD (
  echo ERROR: --board requires a board name 1>&2
  goto usage_error
)
if /i "!BOARD:~0,2!"=="--" (
  echo ERROR: --board requires a board name 1>&2
  goto usage_error
)
shift
shift
goto parse

:take_demo
set "KIND=demo"
set "NAME=demo"
shift
goto parse

:take_sample
set "KIND=sample"
shift
if "%~1"=="" goto sample_name_required
set "SAMPLE_ARG=%~1"
if /i "!SAMPLE_ARG:~0,2!"=="--" goto sample_name_required
set "NAME=%~1"
shift
goto parse

:take_boot
set "KIND=boot"
set "NAME=mcuboot"
shift
if "%~1"=="" goto parse
echo %~1| findstr /b /c:"--" >nul
if errorlevel 1 (
  set "NAME=%~1"
  shift
)
goto parse

:parse
if "%~1"=="" goto after_kind
rem Check %~2 BEFORE shifting to avoid --all regression
if /i "%~1"=="--board" (
  rem Validate %2 before assigning; BOARD is still empty on first --board.
  if "%~2"=="" (
    echo ERROR: --board requires a board name 1>&2
    goto usage_error
  )
  set "NEXTARG=%~2"
  if /i "!NEXTARG:~0,2!"=="--" (
    echo ERROR: --board requires a board name 1>&2
    goto usage_error
  )
  set "BOARD=%~2"
  shift
  shift
  goto parse
)
if /i "%~1"=="--config" (
  if "%~2"=="" (
    echo ERROR: --config requires a config name 1>&2
    goto usage_error
  )
  set "NEXTARG=%~2"
  if /i "!NEXTARG:~0,2!"=="--" (
    echo ERROR: --config requires a config name 1>&2
    goto usage_error
  )
  set "CFG=%~2"
  shift
  shift
  goto parse
)
if /i "%~1"=="--help" goto help
if /i "%~1"=="-h" goto help
if /i "%~1"=="-Help" goto help
echo ERROR: unknown option %~1 1>&2
goto usage_error

:after_kind
if defined ALL goto do_all
if not defined BOARD set "BOARD=%ZPLATFORM_DEFAULT_BOARD%"
if not defined KIND goto do_board

set "ZP_CLEAN_BOARD=%BOARD%"
set "ZP_CLEAN_KIND=%KIND%"
set "ZP_CLEAN_NAME=%NAME%"
if defined CFG set "ZP_CLEAN_CFG=%CFG%"
call "%ZP_CMD%common.cmd" remove_build
if defined CFG (
  echo Cleaned board=%BOARD% %KIND%/%NAME%/%CFG%
) else (
  echo Cleaned board=%BOARD% %KIND%/%NAME% all-configs
)
exit /b 0

:do_all
if defined KIND (
  echo ERROR: --all cannot be combined with --board / kind / --config 1>&2
  goto usage_error
)
if defined BOARD (
  echo ERROR: --all cannot be combined with --board / kind / --config 1>&2
  goto usage_error
)
if defined CFG (
  echo ERROR: --all cannot be combined with --board / kind / --config 1>&2
  goto usage_error
)
set "ZP_CLEAN_ALL=1"
call "%ZP_CMD%common.cmd" remove_build
echo Cleaned all.
exit /b 0

:do_board
set "ZP_CLEAN_BOARD=%BOARD%"
call "%ZP_CMD%common.cmd" remove_build
echo Cleaned board=%BOARD%
exit /b 0

:missing_arg
echo ERROR: specify --all, --board BOARD, or a kind ^(demo^|sample^|boot^) 1>&2
goto usage_error

:sample_name_required
echo ERROR: sample name required ^(e.g. sample gpio^) 1>&2
goto usage_error

:usage_error
echo Run: scripts\cmd\clean.cmd --help 1>&2
exit /b 2

:help
echo Usage:
echo   scripts\cmd\clean.cmd --all
echo   scripts\cmd\clean.cmd --board BOARD
echo   scripts\cmd\clean.cmd demo [--board BOARD] [--config CFG]
echo   scripts\cmd\clean.cmd sample NAME [--board BOARD] [--config CFG]
echo   scripts\cmd\clean.cmd boot [mcuboot] [--board BOARD] [--config CFG]
echo.
echo Remove ZPlatform build outputs.
echo.
echo Options:
echo   --all                 Delete everything under build\ ^(all boards, twister, last-build^)
echo   --board BOARD         Delete build\^<board^>\ only ^(default board: %ZPLATFORM_DEFAULT_BOARD%^)
echo   kind [--config CFG]   Targeted: one config, or all configs for that app
echo   -h, --help            Show this help
echo.
echo Examples:
echo   scripts\cmd\clean.cmd --all
echo   scripts\cmd\clean.cmd --board stm3210e_eval
echo   scripts\cmd\clean.cmd demo --board nrf52840dk/nrf52840 --config default
echo   scripts\cmd\clean.cmd sample gpio --board stm3210e_eval
echo.
echo Before-build: scripts\cmd\build.cmd demo --board BOARD --clean
echo.
echo Prerequisites:
echo   None. Clean only removes files under build\.
echo.
echo Related:
echo   scripts\cmd\build.cmd --help
echo   scripts\cmd\flash.cmd --help
echo   scripts\cmd\debug.cmd --help
exit /b 0
