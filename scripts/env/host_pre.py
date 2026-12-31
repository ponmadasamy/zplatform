#!/usr/bin/env python3
# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0
"""Host prerequisite helpers for ZPlatform setup scripts.

Installs missing Zephyr host tools (CMake, Ninja, DTC, gperf, Git, 7-Zip)
and repairs a broken project venv. Python itself is bootstrapped by the
shell wrappers before this module can run.
"""

from __future__ import annotations

import os
import platform
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Iterable, Optional


WINGET_PACKAGES = (
    ("cmake", "Kitware.CMake"),
    ("ninja", "Ninja-build.Ninja"),
    ("gperf", "oss-winget.gperf"),
    ("dtc", "oss-winget.dtc"),
    ("git", "Git.Git"),
    ("7z", "7zip.7zip"),
)

APT_PACKAGES = (
    "git",
    "cmake",
    "ninja-build",
    "gperf",
    "device-tree-compiler",
    "python3-venv",
    "python3-pip",
    "wget",
    "xz-utils",
    "file",
)

BREW_PACKAGES = (
    "cmake",
    "ninja",
    "gperf",
    "python3",
    "dtc",
    "wget",
    "git",
)

WINDOWS_TOOL_DIRS = (
    Path(r"C:\Program Files\CMake\bin"),
    Path(r"C:\Program Files\Git\cmd"),
    Path(r"C:\Program Files\7-Zip"),
    Path(os.path.expandvars(r"%LOCALAPPDATA%\Microsoft\WinGet\Links")),
    Path(os.path.expandvars(r"%LOCALAPPDATA%\Programs\Python\Python312")),
    Path(os.path.expandvars(r"%LOCALAPPDATA%\Programs\Python\Python312\Scripts")),
    Path(os.path.expandvars(r"%LOCALAPPDATA%\Programs\Python\Launcher")),
)


def windows_winget_package_dirs() -> list[Path]:
    root = Path(os.path.expandvars(r"%LOCALAPPDATA%\Microsoft\WinGet\Packages"))
    if not root.is_dir():
        return []
    found: list[Path] = []
    for child in root.iterdir():
        if not child.is_dir():
            continue
        for candidate in (child, child / "bin", child / "usr" / "bin"):
            if candidate.is_dir():
                found.append(candidate)
    return found


def info(msg: str) -> None:
    print(msg, file=sys.stderr)


def warn(msg: str) -> None:
    print(f"WARNING: {msg}", file=sys.stderr)


def die(msg: str, code: int = 1, hint: str = "") -> None:
    print(f"ERROR: {msg}", file=sys.stderr)
    if hint:
        print(f"Next: {hint}", file=sys.stderr)
    raise SystemExit(code)


def refresh_windows_path() -> None:
    """Reload Machine+User PATH and known tool dirs into this process."""
    if os.name != "nt":
        return
    parts: list[str] = []
    try:
        import winreg

        for hive, sub in (
            (winreg.HKEY_LOCAL_MACHINE, r"SYSTEM\CurrentControlSet\Control\Session Manager\Environment"),
            (winreg.HKEY_CURRENT_USER, r"Environment"),
        ):
            try:
                with winreg.OpenKey(hive, sub) as key:
                    value, _ = winreg.QueryValueEx(key, "Path")
                    if value:
                        parts.extend(p for p in str(value).split(";") if p)
            except OSError:
                continue
    except ImportError:
        pass

    for extra in list(WINDOWS_TOOL_DIRS) + windows_winget_package_dirs():
        if extra.is_dir():
            parts.append(str(extra))

    current = os.environ.get("PATH", "")
    # Keep the process PATH first so an already-selected tool is not replaced
    # by an older registry or fallback directory.
    ordered_src = [p for p in current.split(os.pathsep) if p]
    ordered_src.extend(parts)

    seen: set[str] = set()
    ordered: list[str] = []
    for part in ordered_src:
        key = part.rstrip("\\/").lower()
        if key in seen:
            continue
        seen.add(key)
        ordered.append(part)
    os.environ["PATH"] = os.pathsep.join(ordered)


def which(name: str) -> Optional[str]:
    refresh_windows_path()
    found = shutil.which(name)
    if found:
        return found
    if os.name == "nt" and not name.lower().endswith(".exe"):
        return shutil.which(name + ".exe")
    return None


def python_usable(exe: Path | str, min_version: tuple[int, int] = (3, 12)) -> bool:
    path = Path(exe)
    if not path.is_file():
        return False
    try:
        out = subprocess.run(
            [str(path), "-c", "import sys; print('%d.%d' % sys.version_info[:2])"],
            check=False,
            capture_output=True,
            text=True,
            timeout=20,
        )
    except (OSError, subprocess.TimeoutExpired):
        return False
    if out.returncode != 0:
        return False
    text = (out.stdout or "").strip()
    try:
        major_s, minor_s = text.split(".", 1)
        return (int(major_s), int(minor_s)) >= min_version
    except ValueError:
        return False


def find_host_python(min_version: str = "3.12") -> Optional[str]:
    parts = min_version.split(".")
    need = (int(parts[0]), int(parts[1]) if len(parts) > 1 else 0)
    refresh_windows_path()

    # Wrappers may already be running under a suitable interpreter whose
    # install location is outside the PATH / launcher search below.
    running = sys.executable
    if running and python_usable(running, need):
        return str(Path(running).resolve())

    candidates: list[list[str]] = []
    if os.name == "nt":
        py_launcher = which("py")
        if py_launcher:
            candidates.extend(
                [
                    [py_launcher, "-3.12"],
                    [py_launcher, "-3.13"],
                    [py_launcher, "-3"],
                ]
            )
        for name in ("python", "python3"):
            found = which(name)
            if found and "WindowsApps" not in found:
                candidates.append([found])
        local = Path(os.path.expandvars(r"%LOCALAPPDATA%\Programs\Python\Python312\python.exe"))
        if local.is_file():
            candidates.append([str(local)])
    else:
        for name in ("python3.12", "python3.13", "python3.14", "python3", "python"):
            found = which(name)
            if found:
                candidates.append([found])

    for cmd in candidates:
        try:
            out = subprocess.run(
                cmd + ["-c", "import sys; print('%d.%d' % sys.version_info[:2])"],
                check=False,
                capture_output=True,
                text=True,
                timeout=20,
            )
        except (OSError, subprocess.TimeoutExpired):
            continue
        if out.returncode != 0:
            continue
        text = (out.stdout or "").strip()
        try:
            major_s, minor_s = text.split(".", 1)
            if (int(major_s), int(minor_s)) >= need:
                # Resolve to the real interpreter when using the py launcher.
                resolved = subprocess.run(
                    cmd + ["-c", "import sys; print(sys.executable)"],
                    check=False,
                    capture_output=True,
                    text=True,
                    timeout=20,
                )
                exe = (resolved.stdout or "").strip() or cmd[0]
                if python_usable(exe, need):
                    return exe
        except ValueError:
            continue
    return None


def run_visible(cmd: list[str], *, check: bool = True) -> subprocess.CompletedProcess[str]:
    info("+ " + " ".join(cmd))
    return subprocess.run(cmd, check=check, text=True)


def winget_available() -> bool:
    return which("winget") is not None


def install_winget(package_id: str) -> None:
    winget = which("winget")
    if not winget:
        die(
            "winget not found - cannot install host packages automatically",
            hint="Install App Installer (winget) or install the missing tools manually, then re-run setup-zephyr --ensure.",
        )
    cmd = [
        winget,
        "install",
        "-e",
        "--id",
        package_id,
        "--accept-package-agreements",
        "--accept-source-agreements",
        "--disable-interactivity",
    ]
    if package_id == "Python.Python.3.12":
        cmd.extend(["--scope", "user"])
    proc = run_visible(cmd, check=False)
    refresh_windows_path()
    # 1618 = another installer is running; wait and retry once.
    if proc.returncode == 1618 or proc.returncode == 2316632322:
        wait_for_msiexec(timeout_s=300)
        proc = run_visible(cmd, check=False)
        refresh_windows_path()
    # 0 = installed, -1978335189 / 0x8A15002B often means already installed.
    if proc.returncode not in (0, -1978335189, 2316632107):
        warn(f"winget install {package_id} exited {proc.returncode}")


def wait_for_msiexec(timeout_s: int = 180) -> None:
    if os.name != "nt":
        return
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        try:
            out = subprocess.run(
                ["tasklist", "/FI", "IMAGENAME eq msiexec.exe"],
                capture_output=True,
                text=True,
                check=False,
            )
        except OSError:
            return
        text = out.stdout or ""
        # One system msiexec is normal; extra instances usually mean an installer UI.
        count = text.lower().count("msiexec.exe")
        if count <= 1:
            return
        info("Waiting for an in-progress Windows installer to finish...")
        time.sleep(3)


def tool_present(name: str) -> bool:
    aliases = {
        "ninja": ("ninja", "ninja.exe"),
        "dtc": ("dtc", "dtc.exe"),
        "gperf": ("gperf", "gperf.exe"),
        "7z": ("7z", "7z.exe"),
        "cmake": ("cmake", "cmake.exe"),
        "git": ("git", "git.exe"),
    }
    for candidate in aliases.get(name, (name,)):
        if which(candidate):
            return True
    if name == "7z":
        seven = Path(r"C:\Program Files\7-Zip\7z.exe")
        return seven.is_file()
    return False


def ensure_windows_packages(required: Iterable[str]) -> None:
    wait_for_msiexec()
    refresh_windows_path()
    missing = [name for name in required if not tool_present(name)]
    if not missing:
        return
    if not winget_available():
        die(
            "Missing host tools: " + ", ".join(missing),
            hint="Install winget or the Zephyr Windows dependencies manually, then re-run setup-zephyr --ensure.",
        )
    info("Installing missing host tools via winget: " + ", ".join(missing))
    id_by_name = dict(WINGET_PACKAGES)
    for name in missing:
        pkg = id_by_name.get(name)
        if not pkg:
            continue
        install_winget(pkg)
        wait_for_msiexec()
        refresh_windows_path()
        if not tool_present(name):
            warn(f"{name} still not on PATH after installing {pkg}")


def ensure_linux_packages() -> None:
    missing_bins = []
    mapping = {
        "git": "git",
        "cmake": "cmake",
        "ninja": "ninja",
        "gperf": "gperf",
        "dtc": "dtc",
    }
    for tool in mapping:
        if not which(tool) and not (tool == "ninja" and which("ninja-build")):
            missing_bins.append(tool)
    py = find_host_python()
    if not missing_bins and py:
        return
    apt = which("apt-get")
    if not apt:
        die(
            "Missing host tools (" + ", ".join(missing_bins or ["python3"]) + ")",
            hint="Install Zephyr Linux dependencies (git cmake ninja-build gperf device-tree-compiler python3), then re-run setup-zephyr --ensure.",
        )
    info("Installing missing host tools via apt-get")
    run_visible(["sudo", apt, "update"], check=False)
    run_visible(["sudo", apt, "install", "-y", "--no-install-recommends", *APT_PACKAGES])


def ensure_macos_packages() -> None:
    missing = [name for name in ("cmake", "ninja", "gperf", "dtc", "git") if not tool_present(name)]
    if not missing and find_host_python():
        return
    brew = which("brew")
    if not brew:
        die(
            "Missing host tools (" + ", ".join(missing or ["python3"]) + ")",
            hint="Install Homebrew and Zephyr macOS dependencies, then re-run setup-zephyr --ensure.",
        )
    info("Installing missing host tools via brew")
    run_visible([brew, "install", *BREW_PACKAGES], check=False)


def ensure_host_python_installed(min_version: str = "3.12") -> str:
    refresh_windows_path()
    found = find_host_python(min_version)
    if found:
        return found
    system = platform.system()
    info(f"Host Python >= {min_version} not found — installing")
    if system == "Windows":
        wait_for_msiexec()
        install_winget("Python.Python.3.12")
        refresh_windows_path()
    elif system == "Darwin":
        ensure_macos_packages()
    else:
        ensure_linux_packages()
    found = find_host_python(min_version)
    if not found:
        die(
            f"Python >= {min_version} is still missing after host setup.",
            hint="Open a new terminal so PATH updates apply, then re-run setup-zephyr --ensure.",
        )
    return found


def ensure_host_tools(*, install: bool = True) -> None:
    """Ensure CMake/Ninja/DTC/gperf/Git/(7-Zip on Windows) are available."""
    refresh_windows_path()
    system = platform.system()
    required = ["cmake", "ninja", "git", "dtc", "gperf"]
    if system == "Windows":
        required.append("7z")
        missing = [name for name in required if not tool_present(name)]
        if not missing:
            return
        if not install:
            die(
                "Missing host tools: " + ", ".join(missing),
                hint="Install the missing tools or re-run setup-zephyr --ensure.",
            )
        ensure_windows_packages(required)
    elif system == "Darwin":
        missing = [name for name in required if not tool_present(name)]
        if not missing:
            return
        if not install:
            die(
                "Missing host tools: " + ", ".join(missing),
                hint="Install the missing tools or re-run setup-zephyr --ensure.",
            )
        ensure_macos_packages()
    else:
        missing = [name for name in required if not tool_present(name)]
        if not missing:
            return
        if not install:
            die(
                "Missing host tools: " + ", ".join(missing),
                hint="Install the missing tools or re-run setup-zephyr --ensure.",
            )
        ensure_linux_packages()

    refresh_windows_path()
    still = [name for name in required if not tool_present(name)]
    if still:
        die(
            "Host tools still missing after install: " + ", ".join(still),
            hint="Open a new terminal so PATH updates apply, then re-run setup-zephyr --ensure.",
        )


def recreate_venv_if_broken(venv_dir: Path, min_version: str = "3.12") -> None:
    if os.name == "nt":
        py = venv_dir / "Scripts" / "python.exe"
    else:
        py = venv_dir / "bin" / "python"
    parts = min_version.split(".")
    need = (int(parts[0]), int(parts[1]) if len(parts) > 1 else 0)
    if not venv_dir.exists():
        return
    if python_usable(py, need):
        return
    warn(f"Project venv is broken or incomplete ({py}); recreating")
    shutil.rmtree(venv_dir, ignore_errors=True)
