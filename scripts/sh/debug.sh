#!/usr/bin/env bash
# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0
#
# Debug an existing build. Never rebuilds.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

usage() {
	cat <<EOF
Usage:
  $0 [demo|sample <name>] [--board BOARD] [--config CFG] [--runner NAME]

Attach GDB to an existing ELF. Never rebuilds.

Options:
  --board BOARD    Target board (default: ${ZPLATFORM_DEFAULT_BOARD})
  --config CFG     default|debug|release|profile|mcuboot (same config you built)
  --runner NAME    Override runner (openocd|jlink|...)
  -h, --help, -Help Show this help

  No app args: debug the last successful build (build/.zplatform-last-build).
  Default runner follows the board; nrf52840dk/nrf52840 uses J-Link.

Examples:
  ./scripts/sh/debug.sh demo --config default
  ./scripts/sh/debug.sh sample gpio
  ./scripts/sh/debug.sh demo --board nrf52840dk/nrf52840

Prerequisites:
  Build the app first (debug never builds); connect the board/probe.
  Missing probe drivers: ./scripts/sh/setup-zephyr.sh --ensure-probes

Related:
  ./scripts/sh/build.sh --help
  ./scripts/sh/flash.sh --help
  docs/boards/
EOF
}

KIND=""
NAME=""
BOARD=""
CONFIG=""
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

if [[ -n "${KIND}" ]]; then
	BOARD="${BOARD:-${ZPLATFORM_DEFAULT_BOARD}}"
	zplatform_resolve_app "${KIND}" "${NAME}" "${BOARD}"
	zplatform_resolve_build_dir "${BOARD}" "${APP_KIND}" "${APP_NAME}" "${CONFIG}"
else
	zplatform_read_last_build
	if [[ -n "${BOARD}" && "${BOARD}" != "${board}" ]]; then
		zplatform_fail "saved build targets ${board}; cannot use it for board ${BOARD}" "Select a ${BOARD} build explicitly:"$'\n'"  ./scripts/sh/debug.sh demo --board ${BOARD}"
	fi
	BOARD="${board}"
	if [[ -n "${CONFIG}" && "${CONFIG}" != "${configuration}" ]]; then
		zplatform_resolve_build_dir "${BOARD}" "${kind}" "${application}" "${CONFIG}"
	else
		BUILD_DIR="${build_dir}"
		if [[ ! -d "${BUILD_DIR}/zephyr" ]]; then
			hint="$(zplatform_build_hint "${BOARD}" "${kind}" "${application}" "${configuration}")"
			zplatform_fail "last build missing at ${BUILD_DIR}" "Rebuild it first:"$'\n'"  ${hint}"
		fi
	fi
fi

if [[ -z "${RUNNER}" && "${BOARD}" == "nrf52840dk/nrf52840" ]]; then
	RUNNER="jlink"
fi

ROOT_PY="$(zplatform_venv_python)"
ROOT="$(zplatform_root)"
PROBE_ARGS=(--require-flash-tools --board "${BOARD}")
if [[ -n "${RUNNER}" ]]; then
	PROBE_ARGS+=(--runner "${RUNNER}")
fi
"${ROOT_PY}" "${ROOT}/scripts/env/zplatform_env.py" "${PROBE_ARGS[@]}"

ELF="${BUILD_DIR}/zephyr/zephyr.elf"
if [[ ! -f "${ELF}" ]]; then
	zplatform_fail "ELF not found: ${ELF}" "Rebuild the app first:"$'\n'"  ./scripts/sh/build.sh demo --board ${BOARD}"
fi

ARGS=(-d "${BUILD_DIR}")
if [[ -n "${RUNNER}" ]]; then
	ARGS+=(-r "${RUNNER}")
fi

echo "Debugging ${ELF}"
zplatform_west debug "${ARGS[@]}"
