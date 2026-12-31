#!/usr/bin/env python3
# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0
"""Probe and flash-host helpers for ZPlatform boards.

Compile bootstrap stays in host_pre.py / setup-zephyr --ensure.
This module detects ST-LINK / XDS110 / SEGGER J-Link health, puts available
programming tools on the scoped PATH, and installs supported probe drivers.
"""

from __future__ import annotations

import ctypes
import hashlib
import json
import os
import platform
import shutil
import subprocess
import sys
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Optional


SUPPORTED_BOARDS = ("stm3210e_eval", "lp_cc2652rb", "nrf52840dk/nrf52840")

BOARD_PROBES = {
    "stm3210e_eval": "stlink",
    "lp_cc2652rb": "xds110",
    "nrf52840dk/nrf52840": "jlink",
}

JLINK_VID = "1366"
# J-Link device product IDs from SEGGER, plus nRF52840 DK's J-Link on-board (SEGGER USB)
JLINK_PIDS = {"0105", "1015", "1061"}  # Standard J-Link devices (nRF52840 DK uses one of these)

STLINK_PIDS = {
    "3744",
    "3748",
    "374B",
    "374D",
    "374E",
    "374F",
    "3752",
    "3753",
    "3754",
}

EMUPACK_WIN_URL = (
    "https://software-dl.ti.com/dsps/dsps_public_sw/sdo_ccstudio/emulation/"
    "exports/ti_emupack_setup_9.2.0.00002_win_64.exe"
)
EMUPACK_WIN_NAME = "ti_emupack_setup_9.2.0.00002_win_64.exe"
EMUPACK_WIN_SHA256 = "7259a3d1a1a8647b0b74e49601b84ea99d42f0cc295384bb836f93df7ec99936"
EMUPACK_WIN_SIZE = 69712488
EMUPACK_PREFIX = Path(r"C:\ti\zplatform-emupack")

CUBE_BIN_CANDIDATES = (
    Path(r"C:\Program Files\STMicroelectronics\STM32Cube\STM32CubeProgrammer\bin"),
    Path(r"C:\Program Files (x86)\STMicroelectronics\STM32Cube\STM32CubeProgrammer\bin"),
)

def linux_udev_rules(probes: Iterable[str]) -> str:
    wanted = {p for p in probes}
    lines = ["# ZPlatform debug probes"]
    if "xds110" in wanted:
        lines.append(
            'SUBSYSTEM=="usb", ATTRS{idVendor}=="0451", ATTRS{idProduct}=="bef3", '
            'MODE="0660", GROUP="plugdev", TAG+="uaccess"'
        )
    if "stlink" in wanted:
        for pid in sorted(STLINK_PIDS):
            lines.append(
                f'SUBSYSTEM=="usb", ATTRS{{idVendor}}=="0483", ATTRS{{idProduct}}=="{pid.lower()}", '
                'MODE="0660", GROUP="plugdev", TAG+="uaccess"'
            )
    if "jlink" in wanted:
        for pid in sorted(JLINK_PIDS):
            lines.append(
                f'SUBSYSTEM=="usb", ATTRS{{idVendor}}=="{JLINK_VID.lower()}", ATTRS{{idProduct}}=="{pid.lower()}", '
                'MODE="0660", GROUP="plugdev", TAG+="uaccess"'
            )
    return "\n".join(lines) + "\n"


def info(msg: str) -> None:
    print(msg, file=sys.stderr)


def warn(msg: str) -> None:
    print(f"WARNING: {msg}", file=sys.stderr)


def die(msg: str, code: int = 1, hint: str = "") -> None:
    print(f"ERROR: {msg}", file=sys.stderr)
    if hint:
        print(f"Next: {hint}", file=sys.stderr)
    raise SystemExit(code)


def cache_dir() -> Path:
    if os.name == "nt":
        base = Path(os.environ.get("LOCALAPPDATA", str(Path.home() / "AppData" / "Local")))
    else:
        base = Path(os.environ.get("XDG_CACHE_HOME", str(Path.home() / ".cache")))
    path = base / "zplatform" / "host-probes"
    path.mkdir(parents=True, exist_ok=True)
    return path


def windows_is_admin() -> bool:
    if os.name != "nt":
        return os.geteuid() == 0  # type: ignore[attr-defined]
    try:
        return bool(ctypes.windll.shell32.IsUserAnAdmin())
    except Exception:
        return False


def cubeprogrammer_bin() -> Optional[Path]:
    found = shutil.which("STM32_Programmer_CLI") or shutil.which("STM32_Programmer_CLI.exe")
    if found:
        return Path(found).resolve().parent
    if os.name == "nt":
        for folder in CUBE_BIN_CANDIDATES:
            exe = folder / "STM32_Programmer_CLI.exe"
            if exe.is_file():
                return folder
    return None


def probe_bin_dirs() -> list[str]:
    dirs: list[str] = []
    cube = cubeprogrammer_bin()
    if cube:
        dirs.append(str(cube))
    jlink = jlink_bin()
    if jlink and shutil.which(Path(jlink).name) is None:
        dirs.append(str(Path(jlink).parent))
    return dirs


def jlink_bin() -> Optional[str]:
    found = shutil.which("JLinkExe") or shutil.which("JLink.exe") or shutil.which("JLink")
    if found:
        return found

    if os.name == "nt":
        roots = [
            Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / "SEGGER",
            Path(os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")) / "SEGGER",
        ]
        for root in roots:
            candidates = [
                root / "JLink" / "JLink.exe",
                *root.glob("JLink_V*/JLink.exe"),
                *root.glob("JLink/JLink_V*/JLink.exe"),
            ]
            for candidate in candidates:
                if candidate.is_file():
                    return str(candidate)
    return None


def runner_available(runner: str, *, sdk_path: Optional[str] = None) -> bool:
    name = (runner or "").strip().lower()
    if name in ("", "default"):
        return True
    if name in ("openocd",):
        return sdk_openocd_bin(sdk_path) is not None
    if name in ("stm32cubeprogrammer", "cubeprogrammer"):
        return cubeprogrammer_bin() is not None
    if name in ("jlink", "jlinkexe"):
        return jlink_bin() is not None
    return True


def sdk_openocd_bin(sdk_path: Optional[str] = None) -> Optional[Path]:
    found = shutil.which("openocd") or shutil.which("openocd.exe")
    if found:
        return Path(found)
    sdk = sdk_path or os.environ.get("ZEPHYR_SDK_INSTALL_DIR")
    if not sdk:
        return None
    name = "openocd.exe" if os.name == "nt" else "openocd"
    candidate = Path(sdk) / "hosttools" / "openocd" / "bin" / name
    return candidate if candidate.is_file() else None


@dataclass
class UsbDevice:
    instance_id: str
    name: str
    status: str
    problem: str
    klass: str = ""

    @property
    def ok(self) -> bool:
        status = (self.status or "").lower()
        problem = (self.problem or "").upper()
        if status in ("ok", "unknown", ""):
            return problem in ("", "0", "CM_PROB_NONE", "NONE")
        return False

    @property
    def driver_missing(self) -> bool:
        problem = (self.problem or "").upper()
        status = (self.status or "").lower()
        return (
            "FAILED_INSTALL" in problem
            or problem in ("28", "CM_PROB_FAILED_INSTALL")
            or status == "error"
        )


@dataclass
class ProbeReport:
    board: str
    probe: str
    connected: bool
    driver_ok: bool
    pack_present: bool
    runner_ok: bool
    detail: str
    devices: list[UsbDevice] = field(default_factory=list)

    @property
    def ready_to_flash(self) -> bool:
        if not self.runner_ok:
            return False
        if self.connected and not self.driver_ok:
            return False
        return True


def _run(cmd: list[str], *, timeout: int = 60) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        check=False,
        capture_output=True,
        text=True,
        timeout=timeout,
    )


def _windows_pnp_devices() -> list[UsbDevice]:
    script = (
        "Get-PnpDevice -PresentOnly | "
        "Where-Object { $_.InstanceId -match 'VID_0451|VID_0483|VID_1366' } | "
        "Select-Object Status,Class,FriendlyName,InstanceId,Problem | "
        "ConvertTo-Json -Compress"
    )
    proc = _run(
        ["powershell", "-NoProfile", "-NonInteractive", "-Command", script],
        timeout=40,
    )
    text = (proc.stdout or "").strip()
    if not text:
        return []
    try:
        data = json.loads(text)
    except json.JSONDecodeError:
        return []
    if isinstance(data, dict):
        data = [data]
    devices: list[UsbDevice] = []
    for item in data:
        devices.append(
            UsbDevice(
                instance_id=str(item.get("InstanceId") or ""),
                name=str(item.get("FriendlyName") or ""),
                status=str(item.get("Status") or ""),
                problem=str(item.get("Problem") or ""),
                klass=str(item.get("Class") or ""),
            )
        )
    return devices


def _linux_usb_devices() -> list[UsbDevice]:
    if not shutil.which("lsusb"):
        return []
    try:
        proc = _run(["lsusb"], timeout=15)
    except FileNotFoundError:
        return []
    devices: list[UsbDevice] = []
    for line in (proc.stdout or "").splitlines():
        lower = line.lower()
        if (
            "0451:bef3" in lower
            or "0483:" in lower
            or any(f"{JLINK_VID.lower()}:{pid.lower()}" in lower for pid in JLINK_PIDS)
        ):
            devices.append(
                UsbDevice(
                    instance_id=line.strip(),
                    name=line.strip(),
                    status="ok",
                    problem="CM_PROB_NONE",
                )
            )
    return devices


def present_usb_devices() -> list[UsbDevice]:
    if os.name == "nt":
        return _windows_pnp_devices()
    if platform.system() == "Linux":
        return _linux_usb_devices()
    return []


def _match_xds110(devices: Iterable[UsbDevice]) -> list[UsbDevice]:
    out = []
    for dev in devices:
        ident = dev.instance_id.upper()
        if "VID_0451" in ident and "PID_BEF3" in ident:
            out.append(dev)
        elif "0451:BEF3" in ident:
            out.append(dev)
    return out


def _stlink_pid(dev: UsbDevice) -> Optional[str]:
    ident = dev.instance_id.upper()
    for pid in STLINK_PIDS:
        if f"PID_{pid}" in ident or f"0483:{pid}" in ident:
            return pid
    return None


def _match_stlink(devices: Iterable[UsbDevice]) -> list[UsbDevice]:
    out = []
    for dev in devices:
        name = dev.name.upper()
        if _stlink_pid(dev) or "ST-LINK" in name or "STLINK" in name:
            out.append(dev)
    return out


def _match_jlink(devices: Iterable[UsbDevice]) -> list[UsbDevice]:
    out = []
    for dev in devices:
        ident = dev.instance_id.upper()
        name = dev.name.upper()
        if any(f"VID_{JLINK_VID}&PID_{pid}" in ident for pid in JLINK_PIDS):
            out.append(dev)
        elif any(f"{JLINK_VID}:{pid}" in ident for pid in JLINK_PIDS):
            out.append(dev)
        elif "J-LINK" in name or "JLINK" in name:
            out.append(dev)
    return out


def _jlink_pid(dev: UsbDevice) -> Optional[str]:
    ident = dev.instance_id.upper()
    for pid in JLINK_PIDS:
        if f"VID_{JLINK_VID}&PID_{pid}" in ident or f"{JLINK_VID}:{pid}" in ident:
            return pid
    return None


def _xds110_debug_ifaces(devices: list[UsbDevice]) -> list[UsbDevice]:
    debug = []
    for dev in devices:
        ident = dev.instance_id.upper()
        name = dev.name.upper()
        if "MI_02" in ident or "MI_06" in ident or "CMSIS-DAP" in name or "XDS110" in name:
            debug.append(dev)
    return debug


def _inf_supports_xds110(path: Path) -> bool:
    try:
        text = path.read_text(encoding="utf-8", errors="ignore").upper()
    except OSError:
        return False
    return "VID_0451" in text and "PID_BEF3" in text


def find_xds110_infs() -> list[Path]:
    roots = [
        EMUPACK_PREFIX,
        Path(r"C:\Program Files\Texas Instruments"),
        Path(r"C:\Program Files (x86)\Texas Instruments"),
        Path(r"C:\ti"),
    ]
    found: list[Path] = []
    seen: set[str] = set()
    for root in roots:
        if not root.exists():
            continue
        try:
            matches = list(root.rglob("*xds110*.inf"))
        except OSError:
            continue
        for inf in matches:
            key = str(inf).lower()
            if key in seen:
                continue
            if not _inf_supports_xds110(inf):
                continue
            seen.add(key)
            found.append(inf)
    return found


def find_stlink_infs() -> list[Path]:
    roots = [
        Path(r"C:\Program Files\STMicroelectronics\STM32Cube\STM32CubeProgrammer\Drivers"),
        Path(r"C:\Program Files (x86)\STMicroelectronics\STM32Cube\STM32CubeProgrammer\Drivers"),
    ]
    found: list[Path] = []
    for root in roots:
        if not root.is_dir():
            continue
        found.extend(root.rglob("stlink*.inf"))
        found.extend(root.rglob("STM32Bootloader.inf"))
    return found


def _udev_rule_grants(text: str, vendor: str, pid: str) -> bool:
    vendor = vendor.lower()
    pid = pid.lower()
    vendor_token = f'idvendor}}=="{vendor}"'
    pid_token = f'idproduct}}=="{pid}"'
    for raw in text.splitlines():
        line = raw.split("#", 1)[0].strip().lower()
        if not line:
            continue
        compact = "".join(line.split())
        # Vendor-wide uaccess grants apply only when the rule has no product
        # constraint. A product-specific uaccess rule must match this PID.
        if vendor_token in compact and 'tag+="uaccess"' in compact:
            if "idproduct}" not in compact and "idproduct==" not in compact:
                return True
            if pid_token in compact:
                return True
            continue
        if vendor_token not in compact or pid_token not in compact:
            continue
        if 'tag+="uaccess"' in compact or 'tag="uaccess"' in compact:
            return True
        mode = None
        if 'mode="' in compact:
            mode = compact.split('mode="', 1)[1].split('"', 1)[0]
        elif "mode=" in compact:
            mode = compact.split("mode=", 1)[1][:4]
        if mode:
            digits = "".join(ch for ch in mode if ch in "01234567")
            if len(digits) >= 3:
                group = digits[-2]
                other = digits[-1]
                if group in "4567" or other in "4567":
                    return True
            continue
        if 'group="plugdev"' in compact or "group=plugdev" in compact:
            return True
    return False


def _linux_udev_rules_path() -> Path:
    return Path("/etc/udev/rules.d/60-zplatform-probes.rules")


def _linux_udev_pending_path() -> Path:
    return Path("/etc/udev/rules.d/60-zplatform-probes.pending")


def _linux_udev_ready(probe: str, pid: Optional[str] = None) -> tuple[bool, str]:
    if _linux_udev_pending_path().is_file():
        return False, "udev rules installed but activation is pending"
    if probe == "xds110":
        wanted = [("0451", "bef3")]
    elif probe == "jlink" and pid:
        wanted = [(JLINK_VID.lower(), pid.lower())]
    elif probe == "jlink":
        wanted = [(JLINK_VID.lower(), p.lower()) for p in sorted(JLINK_PIDS)]
    elif pid:
        wanted = [("0483", pid.lower())]
    else:
        wanted = [("0483", p.lower()) for p in sorted(STLINK_PIDS)]

    covered: set[tuple[str, str]] = set()
    matched_file = ""
    for folder in (
        Path("/etc/udev/rules.d"),
        Path("/lib/udev/rules.d"),
        Path("/usr/lib/udev/rules.d"),
    ):
        if not folder.is_dir():
            continue
        for rule in folder.glob("*.rules"):
            try:
                text = rule.read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue
            for vendor, product in wanted:
                if (vendor, product) in covered:
                    continue
                if _udev_rule_grants(text, vendor, product):
                    covered.add((vendor, product))
                    matched_file = str(rule)
    if len(covered) == len(wanted):
        return True, f"udev rules in {matched_file}"
    missing = pid.lower() if pid else probe
    return False, f"udev rules missing for {missing}"


def inspect_board(board: str, *, sdk_path: Optional[str] = None) -> ProbeReport:
    probe = BOARD_PROBES.get(board)
    if not probe:
        return ProbeReport(
            board=board,
            probe="unknown",
            connected=False,
            driver_ok=True,
            pack_present=True,
            runner_ok=True,
            detail=f"no probe catalog entry for {board}",
        )

    devices = present_usb_devices()
    openocd = sdk_openocd_bin(sdk_path)
    cube = cubeprogrammer_bin()

    if probe == "jlink":
        matched = _match_jlink(devices)
        connected = bool(matched)
        if os.name == "nt":
            driver_ok = all(d.ok for d in matched) if connected else True
            pack = True
        elif platform.system() == "Linux":
            detected_pid = next((_jlink_pid(d) for d in matched if _jlink_pid(d)), None)
            udev_ok, udev_detail = (
                _linux_udev_ready("jlink", detected_pid)
                if connected
                else (True, "J-Link not connected")
            )
            if not shutil.which("lsusb"):
                udev_detail = (udev_detail + "; lsusb not found").strip("; ")
            driver_ok = udev_ok
            pack = udev_ok
        else:
            driver_ok = True
            pack = True
            udev_detail = ""
        runner_ok = jlink_bin() is not None or openocd is not None
        bits = ["SEGGER J-Link connected" if connected else "SEGGER J-Link not connected"]
        if os.name == "nt" and connected and not driver_ok:
            bits.append("J-Link driver not healthy")
        elif platform.system() == "Linux" and connected:
            bits.append(udev_detail)
        if jlink_bin():
            bits.append("J-Link software found")
        elif openocd:
            bits.append("OpenOCD found (J-Link software not on PATH)")
        else:
            bits.append("J-Link software/OpenOCD missing")
        return ProbeReport(
            board=board,
            probe=probe,
            connected=connected,
            driver_ok=driver_ok,
            pack_present=pack,
            runner_ok=runner_ok,
            detail="; ".join(bits),
            devices=matched,
        )

    if probe == "xds110":
        matched = _match_xds110(devices)
        debug = _xds110_debug_ifaces(matched) if os.name == "nt" else matched
        connected = bool(matched)
        if os.name == "nt":
            driver_ok = bool(debug) and all(d.ok for d in debug) if connected else True
            if connected and not debug:
                # Composite enumerated but debug interfaces not listed as OK.
                driver_ok = all(not d.driver_missing for d in matched) and any(
                    "MI_02" in d.instance_id.upper() or "MI_06" in d.instance_id.upper()
                    for d in matched
                )
            pack = bool(find_xds110_infs())
        elif platform.system() == "Linux":
            udev_ok, udev_detail = _linux_udev_ready("xds110")
            if not shutil.which("lsusb"):
                udev_detail = (udev_detail + "; lsusb not found").strip("; ")
            driver_ok = udev_ok
            pack = udev_ok
        else:
            driver_ok = True
            pack = True
        runner_ok = openocd is not None
        bits = []
        if connected:
            bits.append("XDS110 connected")
        else:
            bits.append("XDS110 not connected")
        if os.name == "nt" and connected:
            bad = [d for d in (debug or matched) if not d.ok]
            if bad:
                bits.append(
                    "driver missing on "
                    + ", ".join(d.instance_id.split("\\")[-2] if "\\" in d.instance_id else d.name for d in bad)
                )
            else:
                bits.append("debug interfaces OK")
        elif platform.system() == "Linux":
            bits.append(udev_detail if platform.system() == "Linux" else "")
        bits.append("OpenOCD found" if runner_ok else "OpenOCD missing")
        return ProbeReport(
            board=board,
            probe=probe,
            connected=connected,
            driver_ok=driver_ok if connected or os.name != "nt" else pack,
            pack_present=pack if os.name == "nt" else driver_ok,
            runner_ok=runner_ok,
            detail="; ".join(b for b in bits if b),
            devices=matched,
        )

    matched = _match_stlink(devices)
    connected = bool(matched)
    if os.name == "nt":
        debug_devs = [
            d
            for d in matched
            if "ST-LINK" in d.name.upper()
            or "STLINK" in d.name.upper()
            or "MI_00" in d.instance_id.upper()
        ]
        driver_ok = (not connected) or all(d.ok for d in (debug_devs or matched))
        pack = bool(find_stlink_infs()) or cube is not None
    elif platform.system() == "Linux":
        detected_pid = next((_stlink_pid(d) for d in matched if _stlink_pid(d)), None)
        driver_ok, udev_detail = _linux_udev_ready("stlink", detected_pid)
        if not shutil.which("lsusb"):
            udev_detail = (udev_detail + "; lsusb not found").strip("; ")
        pack = driver_ok
    else:
        driver_ok = True
        pack = True
        udev_detail = ""
    runner_ok = cube is not None or openocd is not None or jlink_bin() is not None
    bits = ["ST-LINK connected" if connected else "ST-LINK not connected"]
    if os.name == "nt" and connected and not driver_ok:
        bits.append("ST-LINK driver not healthy")
    elif os.name == "nt" and connected:
        bits.append("ST-LINK driver OK")
    elif platform.system() == "Linux":
        bits.append(udev_detail)
    if cube:
        bits.append(f"CubeProgrammer {cube}")
    elif openocd:
        bits.append("OpenOCD found (CubeProgrammer not on PATH)")
    elif jlink_bin():
        bits.append("J-Link found")
    else:
        bits.append("no CubeProgrammer/OpenOCD/J-Link")
    return ProbeReport(
        board=board,
        probe=probe,
        connected=connected,
        driver_ok=driver_ok,
        pack_present=pack,
        runner_ok=runner_ok,
        detail="; ".join(bits),
        devices=matched,
    )


def inspect_all(*, sdk_path: Optional[str] = None) -> list[ProbeReport]:
    return [inspect_board(board, sdk_path=sdk_path) for board in SUPPORTED_BOARDS]


def print_probe_status(*, sdk_path: Optional[str] = None) -> None:
    print("Probe/flash host (optional for build):")
    cube = cubeprogrammer_bin()
    print(f"  CubeProgrammer        : {cube or 'not found'}")
    openocd = sdk_openocd_bin(sdk_path)
    print(f"  OpenOCD               : {openocd or 'not found'}")
    for report in inspect_all(sdk_path=sdk_path):
        flag = "PASS" if report.ready_to_flash and (report.driver_ok or not report.connected) else "FAIL"
        if report.connected and not report.driver_ok:
            flag = "FAIL"
        elif not report.runner_ok:
            flag = "FAIL"
        elif not report.connected:
            flag = "IDLE"
        print(f"  {report.board:20}: {flag}  {report.detail}")
    print()


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _emupack_cache_ok(path: Path) -> bool:
    return (
        path.is_file()
        and path.stat().st_size == EMUPACK_WIN_SIZE
        and _sha256(path) == EMUPACK_WIN_SHA256
    )


def _download(url: str, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".partial")
    if tmp.exists():
        tmp.unlink()
    info(f"Downloading {url}")
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 ZPlatform-host-probes"})
    try:
        with urllib.request.urlopen(req, timeout=120) as resp, tmp.open("wb") as out:
            shutil.copyfileobj(resp, out)
        if tmp.stat().st_size != EMUPACK_WIN_SIZE or _sha256(tmp) != EMUPACK_WIN_SHA256:
            tmp.unlink(missing_ok=True)
            die(
                f"downloaded EMUPack failed integrity check: {url}",
                hint="Check network/proxy filtering, then re-run setup-zephyr --ensure-probes.",
            )
        tmp.replace(dest)
    except Exception:
        tmp.unlink(missing_ok=True)
        dest.unlink(missing_ok=True)
        raise


def _pnputil_add(infs: Iterable[Path]) -> None:
    pnputil = shutil.which("pnputil") or r"C:\Windows\System32\pnputil.exe"
    staged = False
    attempted = False
    for inf in infs:
        attempted = True
        info(f"+ pnputil /add-driver {inf} /install")
        proc = subprocess.run(
            [pnputil, "/add-driver", str(inf), "/install"],
            check=False,
            text=True,
            capture_output=True,
        )
        if proc.returncode in (0, 259, 3010):
            staged = True
        else:
            warn((proc.stdout or "") + (proc.stderr or "") or f"pnputil exited {proc.returncode}")
    subprocess.run([pnputil, "/scan-devices"], check=False, capture_output=True, text=True)
    if attempted and not staged:
        die(
            "pnputil did not stage any matching probe driver package",
            hint="Run setup-zephyr --ensure-probes from an Administrator terminal and check the pnputil output above.",
        )


def _install_emupack_windows() -> None:
    installer = cache_dir() / EMUPACK_WIN_NAME
    if not _emupack_cache_ok(installer):
        installer.unlink(missing_ok=True)
        _download(EMUPACK_WIN_URL, installer)
    if not _emupack_cache_ok(installer):
        die(
            "EMUPack installer failed integrity check before elevation",
            hint="Delete the cached host-probes download, then re-run setup-zephyr --ensure-probes.",
        )
    EMUPACK_PREFIX.mkdir(parents=True, exist_ok=True)
    cmd = [
        str(installer),
        "--mode",
        "unattended",
        "--prefix",
        str(EMUPACK_PREFIX),
    ]
    info("+ " + " ".join(cmd))
    proc = subprocess.run(cmd, check=False)
    if proc.returncode != 0:
        die(
            f"TI EMUPack installer exited {proc.returncode}",
            hint="Check the installer output above, then re-run setup-zephyr --ensure-probes.",
        )
    infs = []
    prefix = EMUPACK_PREFIX.resolve()
    for inf in find_xds110_infs():
        try:
            inf.resolve().relative_to(prefix)
        except ValueError:
            continue
        infs.append(inf)
    if not infs:
        die(
            f"EMUPack installed but no XDS110 INF found under {EMUPACK_PREFIX}",
            hint="Reinstall TI EMUPack via setup-zephyr --ensure-probes or from TI's installer.",
        )
    _pnputil_add(infs)


def _run_checked(cmd: list[str], *, input_text: Optional[str] = None) -> None:
    proc = subprocess.run(
        cmd,
        check=False,
        text=True,
        input=input_text,
        capture_output=True,
    )
    if proc.returncode != 0:
        detail = ((proc.stdout or "") + (proc.stderr or "")).strip()
        die(
            f"{' '.join(cmd)} failed ({proc.returncode}){': ' + detail if detail else ''}",
            hint="Check the command output above, then re-run setup-zephyr --ensure-probes.",
        )


def _install_linux_udev(probes: Iterable[str]) -> None:
    dest = _linux_udev_rules_path()
    pending = _linux_udev_pending_path()
    existing = ""
    if dest.is_file():
        try:
            existing = dest.read_text(encoding="utf-8")
        except OSError:
            existing = ""
    # The rules file is machine-wide. Always publish all supported probe
    # families so overlapping board-scoped updates cannot drop another grant.
    wanted = {"xds110", "stlink", "jlink"}
    wanted.update(probes)
    rules = linux_udev_rules(wanted)
    privileged = os.geteuid() == 0  # type: ignore[attr-defined]
    prefix = [] if privileged else ["sudo"]
    if not privileged and not shutil.which("sudo"):
        die(
            "Linux probe udev rules need root.",
            hint="Install sudo or run the probe setup as root: sudo ./scripts/sh/setup-zephyr.sh --ensure-probes",
        )
    if existing != rules:
        # Write the intended policy from this process, not from a user cache file.
        _run_checked([*prefix, "tee", str(dest)], input_text=rules)
        try:
            written = dest.read_text(encoding="utf-8")
        except OSError:
            written = ""
        if written != rules:
            die(
                "Installed udev rules do not match the intended ZPlatform policy",
                hint="Re-run setup-zephyr --ensure-probes as root and inspect /etc/udev/rules.d.",
            )
    _run_checked([*prefix, "tee", str(pending)], input_text="pending\n")
    _run_checked([*prefix, "udevadm", "control", "--reload-rules"])
    _run_checked([*prefix, "udevadm", "trigger"])
    _run_checked([*prefix, "rm", "-f", str(pending)])


def _bind_existing_windows_drivers(probe: str) -> None:
    infs = find_xds110_infs() if probe == "xds110" else find_stlink_infs()
    if infs:
        _pnputil_add(infs)


def ensure_admin_or_relaunch(argv: list[str]) -> None:
    """If a Windows driver install needs elevation, run only that work via UAC."""
    if os.name != "nt" or windows_is_admin():
        return
    script = Path(__file__).resolve().parent / "zplatform_env.py"

    def ps_single(value: str) -> str:
        return "'" + value.replace("'", "''") + "'"

    cmdline = subprocess.list2cmdline([str(script), *argv])
    ps = (
        "$p = Start-Process -FilePath {py} -ArgumentList {args} "
        "-Verb RunAs -Wait -PassThru -WorkingDirectory {cwd}; "
        "if ($null -eq $p) {{ exit 1223 }}; exit $p.ExitCode"
    ).format(
        py=ps_single(str(sys.executable)),
        args=ps_single(cmdline),
        cwd=ps_single(str(Path.cwd())),
    )
    info("Probe driver install needs Administrator — requesting elevation")
    proc = subprocess.run(
        ["powershell", "-NoProfile", "-Command", ps],
        check=False,
    )
    if proc.returncode != 0:
        raise SystemExit(proc.returncode)


def elevate_windows_probe_install(
    boards: Iterable[str],
    *,
    runner: str = "",
) -> None:
    selected = (runner or "").strip().lower()
    if selected in ("jlink", "jlinkexe"):
        return
    wanted = list(boards)
    if not needs_windows_driver_install(wanted):
        return
    argv = ["--install-probe-drivers"]
    if len(wanted) == 1:
        argv.extend(["--board", wanted[0]])
    if selected:
        argv.extend(["--runner", selected])
    ensure_admin_or_relaunch(argv)


def install_windows_probe_drivers(
    boards: Optional[Iterable[str]] = None,
    *,
    runner: str = "",
) -> None:
    selected = (runner or "").strip().lower()
    if selected in ("jlink", "jlinkexe"):
        return
    if os.name != "nt":
        return
    if not windows_is_admin():
        die(
            "internal: Windows driver install requires elevation",
            hint="Re-run setup-zephyr --ensure-probes from an Administrator terminal.",
        )
    wanted = list(boards) if boards else list(SUPPORTED_BOARDS)
    reports = [inspect_board(board) for board in wanted]
    for report in reports:
        if report.probe == "xds110":
            need_pack = not find_xds110_infs()
            need_bind = report.connected and not report.driver_ok
            if not need_pack and not need_bind:
                continue
            if need_pack:
                info("Installing TI XDS110 drivers (EMUPack, unattended)")
                _install_emupack_windows()
            else:
                info("Binding existing XDS110 driver package")
                _bind_existing_windows_drivers("xds110")
        elif report.probe == "stlink" and report.connected and not report.driver_ok:
            info("Binding ST-LINK drivers from STM32CubeProgrammer")
            _bind_existing_windows_drivers("stlink")


def needs_windows_driver_install(boards: Iterable[str]) -> bool:
    if os.name != "nt":
        return False
    for board in boards:
        report = inspect_board(board)
        if report.probe == "xds110" and (not report.pack_present or (report.connected and not report.driver_ok)):
            return True
        if report.probe == "stlink" and report.connected and not report.driver_ok:
            return True
    return False


def _install_linux_usbutils() -> None:
    if shutil.which("lsusb"):
        return
    apt = shutil.which("apt-get")
    if not apt:
        warn("lsusb not found and apt-get is unavailable; USB discovery stays limited")
        return
    info("Installing usbutils for probe discovery")
    try:
        if os.geteuid() == 0:  # type: ignore[attr-defined]
            _run_checked([apt, "install", "-y", "--no-install-recommends", "usbutils"])
        elif shutil.which("sudo"):
            _run_checked(["sudo", apt, "install", "-y", "--no-install-recommends", "usbutils"])
        else:
            warn("lsusb not found and sudo is unavailable; USB discovery stays limited")
    except SystemExit:
        warn("usbutils install failed; USB discovery stays limited")


def ensure_probes(
    *,
    boards: Optional[Iterable[str]] = None,
    sdk_path: Optional[str] = None,
    install: bool = True,
    runner: str = "",
) -> list[ProbeReport]:
    wanted = list(boards) if boards else list(SUPPORTED_BOARDS)
    selected = (runner or "").strip().lower()
    reports = [inspect_board(board, sdk_path=sdk_path) for board in wanted]

    if not install:
        return reports

    # J-Link talks to its own USB stack and does not need ST-LINK/XDS110 drivers.
    if selected in ("jlink", "jlinkexe"):
        if not runner_available(selected, sdk_path=sdk_path):
            die(
                "requested runner 'jlink' is not available",
                hint="Install SEGGER J-Link (JLinkGDBServerCL) or add it to PATH, then retry with --runner jlink.",
            )
        if platform.system() != "Linux":
            return reports

    if os.name == "nt":
        if needs_windows_driver_install(wanted) and selected not in ("jlink", "jlinkexe"):
            if not windows_is_admin():
                die(
                    "Windows debug driver is not usable yet.",
                    hint="Unplug and replug the USB cable, then retry. If it persists, run setup-zephyr --ensure-probes from an Administrator terminal.",
                )
            install_windows_probe_drivers(wanted, runner=selected)
    elif platform.system() == "Linux":
        if not shutil.which("lsusb"):
            _install_linux_usbutils()
            reports = [inspect_board(board, sdk_path=sdk_path) for board in wanted]
        need_udev = any(
            (r.probe in ("xds110", "stlink", "jlink") and not r.driver_ok)
            for r in reports
        )
        if need_udev:
            info("Installing Linux udev rules for ZPlatform probes")
            _install_linux_udev(r.probe for r in reports)

    refreshed = [inspect_board(board, sdk_path=sdk_path) for board in wanted]
    for report in refreshed:
        if not report.runner_ok:
            die(
                f"{report.board}: no flash runner found "
                f"({'OpenOCD' if report.probe == 'xds110' else 'CubeProgrammer, OpenOCD, or J-Link'})",
                hint="Install STM32CubeProgrammer / OpenOCD / SEGGER J-Link or re-run setup-zephyr --ensure, then retry.",
            )
        if report.connected and not report.driver_ok:
            die(
                f"{report.board}: {report.probe} is connected but the debug driver is not usable. "
                f"{report.detail}.",
                hint="Unplug and replug the USB cable, then retry. If it persists, run setup-zephyr --ensure-probes.",
            )
        if not report.connected:
            warn(f"{report.board}: {report.probe} not connected ({report.detail})")
        else:
            info(f"{report.board}: probe ready ({report.detail})")
    return refreshed


def require_board_flash_tools(
    board: str,
    *,
    sdk_path: Optional[str] = None,
    runner: str = "",
) -> None:
    selected = (runner or "").strip()
    reports = ensure_probes(
        boards=[board],
        sdk_path=sdk_path,
        install=True,
        runner=selected,
    )
    report = reports[0]
    if selected:
        if not runner_available(selected, sdk_path=sdk_path):
            die(
                f"{board}: requested runner '{selected}' is not available",
                hint=f"Install the {selected} runner or retry without --runner so the board default is used.",
            )
        if selected.lower() in ("jlink", "jlinkexe"):
            return
    elif not report.runner_ok:
        die(
            f"{board}: flash/debug runner missing",
            hint="Run setup-zephyr --ensure and --ensure-probes, then retry.",
        )
    if report.connected and not report.driver_ok:
        die(
            f"{board}: probe driver not ready ({report.detail})",
            hint="Run setup-zephyr --ensure-probes (Administrator/root may be required), then retry.",
        )
