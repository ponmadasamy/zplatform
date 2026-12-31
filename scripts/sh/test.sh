#!/usr/bin/env bash
# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0
#
# Run Ztest / Twister tests for ZPlatform.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

usage() {
	cat <<EOF
Usage:
  $0                     # run all ZPlatform tests via twister
  $0 platform/smoke      # focused test path under tests/
  $0 --native            # prefer native_sim / unit-style platforms

Run Ztest / Twister tests for ZPlatform.

Options:
  --board BOARD   Target board for build-only runs (default: ${ZPLATFORM_DEFAULT_BOARD})
  --native        Build/run for native_sim instead of hardware board
  -h, --help, -Help Show this help

Examples:
  ./scripts/sh/test.sh
  ./scripts/sh/test.sh platform/smoke
  ./scripts/sh/test.sh --native

Prerequisites:
  Run ./scripts/sh/setup-zephyr.sh --ensure once per machine/checkout.
  Repo and west workspace must be on the same Windows drive for Twister.

Hardware tests are only marked passed when executed on real hardware.

Related:
  ./scripts/sh/setup-zephyr.sh --help
  tests/
EOF
}

ROOT="$(zplatform_root)"
FOCUS=""
NATIVE=0
BOARD="${ZPLATFORM_DEFAULT_BOARD}"

while [[ $# -gt 0 ]]; do
	case "$1" in
	--native)
		NATIVE=1
		shift
		;;
	--board)
		[[ $# -ge 2 ]] || zplatform_usage_error "--board requires a board name" "$0"
		BOARD="$2"
		shift 2
		;;
	-h|--help|-Help)
		usage
		exit 0
		;;
	-*)
		zplatform_usage_error "unknown option: $1" "$0"
		;;
	*)
		if [[ -n "${FOCUS}" ]]; then
			zplatform_usage_error "only one focus path is supported (got '${FOCUS}' and '$1')" "$0"
		fi
		FOCUS="$1"
		shift
		;;
	esac
done

zplatform_setup_env

# Twister uses os.path.relpath against ZEPHYR_BASE; fails across Windows drives.
if [[ -n "${ZPLATFORM_WEST_WORKSPACE:-}" ]]; then
	_repo_drv="$(printf '%s' "${ROOT}" | tr '[:upper:]' '[:lower:]' | cut -c1-2)"
	_ws_drv="$(printf '%s' "${ZPLATFORM_WEST_WORKSPACE}" | tr '[:upper:]' '[:lower:]' | cut -c1-2)"
	if [[ "${_repo_drv}" != "${_ws_drv}" && "${_repo_drv}" =~ ^[a-z]:$ ]]; then
		zplatform_fail "twister cannot load tests across Windows drives."$'\n'"  repo      : ${ROOT}"$'\n'"  workspace : ${ZPLATFORM_WEST_WORKSPACE}" "Put zplatform on the same drive as the west workspace, or set ZPLATFORM_WEST_WORKSPACE to a workspace on ${_repo_drv}."
	fi
fi

OUTDIR="${ROOT}/build/twister"
mkdir -p "${OUTDIR}"

TEST_ROOT="${ROOT}/tests"
if [[ -n "${FOCUS}" ]]; then
	TEST_ROOT="${ROOT}/tests/${FOCUS}"
fi

if [[ ! -d "${TEST_ROOT}" ]]; then
	available="$(cd "${ROOT}/tests" 2>/dev/null && find . -name testcase.yaml -printf '%h\n' 2>/dev/null | sed 's|^\./||' | sort | tr '\n' ' ' || true)"
	hint="See tests/ for available test paths."
	if [[ -n "${available}" ]]; then
		hint="Available tests: ${available% }"
	fi
	zplatform_fail "test path not found: ${TEST_ROOT}" "${hint}"$'\n'"  ./scripts/sh/test.sh"
fi

echo "========================================"
echo "ZPlatform Twister"
echo "========================================"
echo "ZEPHYR_BASE : ${ZEPHYR_BASE}"
echo "Workspace   : ${ZPLATFORM_WEST_WORKSPACE}"
echo "west        : ${ZPLATFORM_WEST}"
echo "========================================"

ARGS=(
	-T "${TEST_ROOT}"
	-O "${OUTDIR}"
	-v
	--board-root "${ROOT}"
	-x="$(zplatform_extra_modules_arg)"
	-x="$(zplatform_board_root_arg)"
)

if [[ "${NATIVE}" -eq 1 ]]; then
	ARGS+=(-p native_sim)
else
	ARGS+=(-p "${BOARD}" --build-only)
	echo "Note: default mode is --build-only (no hardware execution)."
	echo "      Connect hardware and remove --build-only / use twister device testing for HARDWARE VERIFIED."
fi

echo "Executing: west twister ${ARGS[*]}"
zplatform_west twister "${ARGS[@]}"
