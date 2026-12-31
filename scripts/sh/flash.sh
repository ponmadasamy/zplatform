#!/usr/bin/env bash
# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0
#
# Flash an existing build. Never rebuilds.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

usage() {
	cat <<EOF
Usage:
  $0 [demo|sample <name>] [--board BOARD] [--config CFG] [--erase] [--runner NAME]

Program an existing build/<board>/... tree. Never rebuilds.

Options:
  --board BOARD    Target board (default: ${ZPLATFORM_DEFAULT_BOARD})
  --config CFG     default|debug|release|profile|mcuboot (matching build config)
  --erase          Full chip erase before program
  --runner NAME    Override runner (stm32cubeprogrammer|openocd|jlink|...)
  -h, --help, -Help Show this help

  No app args: flash the last successful build (build/.zplatform-last-build).
  --config mcuboot flashes slot0 only; use mcuboot_demo.ps1 -Flash for boot+app.

Examples:
  ./scripts/sh/flash.sh demo --config default
  ./scripts/sh/flash.sh demo --config mcuboot
  ./scripts/sh/flash.sh sample gpio --config default
  ./scripts/sh/flash.sh demo --board nrf52840dk/nrf52840

Prerequisites:
  Build the app first (flash never builds); connect the board/probe.
  Missing probe drivers: ./scripts/sh/setup-zephyr.sh --ensure-probes

Related:
  ./scripts/sh/build.sh --help
  ./scripts/sh/debug.sh --help
  ./scripts/sh/mcuboot_demo.sh --help
  docs/boards/
EOF
}

KIND=""
NAME=""
BOARD=""
CONFIG=""
ERASE=0
RUNNER=""

while [[ $# -gt 0 ]]; do
	case "$1" in
	demo)
		KIND="demo"
		NAME="demo"
		shift
		;;
	sample)
		KIND="sample"
		NAME="${2:-}"
		if [[ -z "${NAME}" || "${NAME}" == --* ]]; then
			zplatform_usage_error "sample name required (e.g. sample gpio)" "$0"
		fi
		shift 2
		;;
	--board)
		[[ $# -ge 2 ]] || zplatform_usage_error "--board requires a board name" "$0"
		BOARD="$2"
		shift 2
		;;
	--config)
		[[ $# -ge 2 ]] || zplatform_usage_error "--config requires a config name" "$0"
		CONFIG="$2"
		shift 2
		;;
	--erase)
		ERASE=1
		shift
		;;
	--runner)
		[[ $# -ge 2 ]] || zplatform_usage_error "--runner requires a runner name" "$0"
		RUNNER="$2"
		shift 2
		;;
	-h|--help|-Help)
		usage
		exit 0
		;;
	*)
		zplatform_usage_error "unknown argument: $1" "$0"
		;;
	esac
done

zplatform_setup_env
ROOT_PY="$(zplatform_venv_python)"
ROOT="$(zplatform_root)"

CFG=""
if [[ -n "${KIND}" ]]; then
	BOARD="${BOARD:-${ZPLATFORM_DEFAULT_BOARD}}"
	zplatform_resolve_app "${KIND}" "${NAME}" "${BOARD}"
	zplatform_resolve_build_dir "${BOARD}" "${APP_KIND}" "${APP_NAME}" "${CONFIG}"
	APP_DISP="${APP_NAME}"
else
	zplatform_read_last_build
	if [[ -n "${BOARD}" && "${BOARD}" != "${board}" ]]; then
		zplatform_fail "saved build targets ${board}; cannot use it for board ${BOARD}" "Select a ${BOARD} build explicitly:"$'\n'"  ./scripts/sh/flash.sh demo --board ${BOARD}"
	fi
	BOARD="${board}"
	if [[ -n "${CONFIG}" && "${CONFIG}" != "${configuration}" ]]; then
		zplatform_resolve_build_dir "${BOARD}" "${kind}" "${application}" "${CONFIG}"
		APP_DISP="${application}"
	else
		BUILD_DIR="${build_dir}"
		CFG="${configuration}"
		APP_DISP="${application}"
		if [[ ! -d "${BUILD_DIR}/zephyr" ]]; then
			hint="$(zplatform_build_hint "${BOARD}" "${kind}" "${application}" "${configuration}")"
			zplatform_fail "last build missing at ${BUILD_DIR}" "Rebuild it first:"$'\n'"  ${hint}"
		fi
	fi
fi

if [[ -z "${RUNNER}" && "${BOARD}" == "nrf52840dk/nrf52840" ]]; then
	RUNNER="jlink"
fi

PROBE_ARGS=(--require-flash-tools --board "${BOARD}")
if [[ -n "${RUNNER}" ]]; then
	PROBE_ARGS+=(--runner "${RUNNER}")
fi
"${ROOT_PY}" "${ROOT}/scripts/env/zplatform_env.py" "${PROBE_ARGS[@]}"

echo "Flashing board=${BOARD} app=${APP_DISP} config=${CFG} dir=${BUILD_DIR}"

FLASH_ARGS=(-d "${BUILD_DIR}")
if [[ "${ERASE}" -eq 1 ]]; then
	FLASH_ARGS+=(--erase)
fi
if [[ -n "${RUNNER}" ]]; then
	FLASH_ARGS+=(-r "${RUNNER}")
fi

echo "Executing: west flash ${FLASH_ARGS[*]}"
zplatform_west flash "${FLASH_ARGS[@]}"
echo "Flash complete."
