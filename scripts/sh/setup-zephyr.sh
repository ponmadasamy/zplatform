#!/usr/bin/env bash
# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0
#
# ZPlatform Zephyr environment manager (Linux / macOS / Git Bash).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
ENV_PY="${SCRIPT_DIR}/../env/zplatform_env.py"
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"

refresh_windows_path() {
	case "$(uname -s 2>/dev/null || true)" in
	MINGW*|MSYS*|CYGWIN*)
		local extra=(
			"/c/Program Files/CMake/bin"
			"/c/Program Files/Git/cmd"
			"/c/Program Files/7-Zip"
			"${LOCALAPPDATA:-}/Microsoft/WinGet/Links"
			"${LOCALAPPDATA:-}/Programs/Python/Python312"
			"${LOCALAPPDATA:-}/Programs/Python/Python312/Scripts"
			"${LOCALAPPDATA:-}/Programs/Python/Launcher"
		)
		local d
		for d in "${extra[@]}"; do
			if [[ -d "${d}" ]]; then
				PATH="${PATH}:${d}"
			fi
		done
		export PATH
		;;
	esac
}

python_ok() {
	local exe="$1"
	shift
	"${exe}" "$@" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 12) else 1)' >/dev/null 2>&1
}

find_python() {
	local candidates=("python3.12" "python3.13" "python3.14" "python3" "python")
	local c
	if command -v py >/dev/null 2>&1 && python_ok py -3.12; then
		echo "py -3.12"
		return 0
	fi
	for c in "${candidates[@]}"; do
		if command -v "${c}" >/dev/null 2>&1; then
			local resolved
			resolved="$(command -v "${c}")"
			case "${resolved}" in
			*WindowsApps*) continue ;;
			esac
			if python_ok "${c}"; then
				echo "${resolved}"
				return 0
			fi
		fi
	done
	local local_py="${LOCALAPPDATA:-}/Programs/Python/Python312/python.exe"
	if [[ -f "${local_py}" ]] && python_ok "${local_py}"; then
		echo "${local_py}"
		return 0
	fi
	return 1
}

install_host_python() {
	local os
	os="$(uname -s 2>/dev/null || true)"
	echo "Host Python >= 3.12 not found — installing" >&2
	case "${os}" in
	MINGW*|MSYS*|CYGWIN*)
		if ! command -v winget >/dev/null 2>&1 && ! command -v winget.exe >/dev/null 2>&1; then
			zplatform_fail "Python >= 3.12 required and winget was not found." "Install Python 3.12 manually, open a new terminal, then re-run:"$'\n'"  ./scripts/sh/setup-zephyr.sh --ensure"
		fi
		if ! winget.exe install -e --id Python.Python.3.12 --scope user \
			--accept-package-agreements --accept-source-agreements --disable-interactivity; then
			zplatform_fail "winget failed to install Python 3.12." "Install Python 3.12 manually, open a new terminal, then re-run:"$'\n'"  ./scripts/sh/setup-zephyr.sh --ensure"
		fi
		refresh_windows_path
		;;
	Darwin)
		if ! command -v brew >/dev/null 2>&1; then
			zplatform_fail "Python >= 3.12 required and Homebrew was not found." "Install Homebrew + python3, then re-run:"$'\n'"  ./scripts/sh/setup-zephyr.sh --ensure"
		fi
		if ! brew install python3; then
			zplatform_fail "Homebrew failed to install python3." "Install python3 manually, then re-run:"$'\n'"  ./scripts/sh/setup-zephyr.sh --ensure"
		fi
		;;
	*)
		if ! command -v apt-get >/dev/null 2>&1; then
			zplatform_fail "Python >= 3.12 required and apt-get was not found." "Install python3.12+ (and python3-venv), then re-run:"$'\n'"  ./scripts/sh/setup-zephyr.sh --ensure"
		fi
		if ! sudo apt-get update; then
			zplatform_fail "apt-get update failed." "Fix apt, then re-run:"$'\n'"  ./scripts/sh/setup-zephyr.sh --ensure"
		fi
		if ! sudo apt-get install -y --no-install-recommends python3 python3-venv python3-pip; then
			zplatform_fail "apt-get failed to install Python." "Install python3.12+ (and python3-venv), then re-run:"$'\n'"  ./scripts/sh/setup-zephyr.sh --ensure"
		fi
		;;
	esac
}

venv_python() {
	if [[ -x "${ROOT}/.venv/bin/python" ]] && python_ok "${ROOT}/.venv/bin/python"; then
		echo "${ROOT}/.venv/bin/python"
		return 0
	fi
	if [[ -f "${ROOT}/.venv/Scripts/python.exe" ]] && python_ok "${ROOT}/.venv/Scripts/python.exe"; then
		echo "${ROOT}/.venv/Scripts/python.exe"
		return 0
	fi
	return 1
}

usage() {
	cat <<EOF
Usage:
  $0 [options]

Create and validate the ZPlatform Zephyr environment.

Options:
  --status           Show environment status
  --ensure           Install host tools if needed, create/validate environment
  --sync             west update to pinned Zephyr revision
  --sync-manifest    Copy toolchain.yml revision into west.yml
  --check-latest     Query official Zephyr releases (no pin change)
  --update           Same as --check-latest (explicit, non-mutating)
  --ensure-probes    Detect/install debug-probe drivers for supported boards
  --board BOARD      Limit --ensure-probes to one board
  --runner NAME      Flash/debug runner to validate
  --no-install-sdk   Do not install a Zephyr SDK automatically
  --no-install-host  Skip host tool installation during --ensure
  -h, --help, -Help  Show this help

Examples:
  ./scripts/sh/setup-zephyr.sh --ensure
  ./scripts/sh/setup-zephyr.sh --status
  ./scripts/sh/setup-zephyr.sh --sync
  ./scripts/sh/setup-zephyr.sh --ensure-probes --board nrf52840dk/nrf52840

No options runs --ensure --status.

Prerequisites:
  Python >= 3.12 and network access for first-time setup.
  Default west workspace: ~/zephyrproject (override ZPLATFORM_WEST_WORKSPACE).

Related:
  docs/environment.md
  scripts/README.md
EOF
}

ARGS=("$@")
if [[ $# -eq 0 ]]; then
	ARGS=(--ensure --status)
fi

need_install=0
i=0
while [[ $i -lt ${#ARGS[@]} ]]; do
	a="${ARGS[$i]}"
	case "${a}" in
	-h|--help|-Help)
		usage
		exit 0
		;;
	--ensure|--sync|--ensure-probes)
		need_install=1
		;;
	--status|--sync-manifest|--check-latest|--update|--no-install-sdk|--no-install-host|--install-sdk|--print-env|--print-env-cmd|--banner|--require-flash-tools|--install-probe-drivers)
		;;
	--board|--runner|--application|--config-name|--write-fingerprint|--print-layout)
		if [[ $((i + 1)) -ge ${#ARGS[@]} || "${ARGS[$((i + 1))]}" == -* ]]; then
			zplatform_usage_error "${a} requires a value" "$0"
		fi
		i=$((i + 2))
		continue
		;;
	*)
		zplatform_usage_error "unknown option: ${a}" "$0"
		;;
	esac
	i=$((i + 1))
done

refresh_windows_path

PY=""
if PY="$(venv_python)"; then
	:
elif PY="$(find_python)"; then
	:
elif [[ "${need_install}" -eq 1 ]]; then
	install_host_python
	if ! PY="$(find_python)"; then
		zplatform_fail "Python >= 3.12 is still missing after install." "Open a new terminal so PATH updates apply, then re-run:"$'\n'"  ./scripts/sh/setup-zephyr.sh --ensure"
	fi
else
	zplatform_fail "Python >= 3.12 required to bootstrap ZPlatform environment." "Install host prerequisites:"$'\n'"  ./scripts/sh/setup-zephyr.sh --ensure"
fi

if [[ "${PY}" == "py -3.12" ]]; then
	exec py -3.12 "${ENV_PY}" "${ARGS[@]}"
fi
exec "${PY}" "${ENV_PY}" "${ARGS[@]}"
