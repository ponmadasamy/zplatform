#!/usr/bin/env python3
# Copyright (c) 2026 ZPlatform contributors
# SPDX-License-Identifier: Apache-2.0
"""Smoke tests for user-facing script help and usage-error contracts."""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

PS1_SCRIPTS = (
    "build",
    "clean",
    "debug",
    "demo",
    "flash",
    "mcuboot_demo",
    "profile",
    "setup-zephyr",
    "test",
)
SH_SCRIPTS = PS1_SCRIPTS
CMD_SCRIPTS = (
    "build",
    "clean",
    "debug",
    "flash",
    "profile",
    "setup-zephyr",
    "test",
)


def _powershell() -> str | None:
    if os.name == "nt":
        return shutil.which("powershell") or shutil.which("pwsh")
    return shutil.which("pwsh")


def _bash() -> str | None:
    if os.name == "nt":
        for candidate in (
            Path(r"C:\Program Files\Git\bin\bash.exe"),
            Path(r"C:\Program Files\Git\usr\bin\bash.exe"),
        ):
            if candidate.is_file():
                return str(candidate)
    return shutil.which("bash")


def _run(cmd: list[str], timeout: int = 30) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        cwd=str(ROOT),
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def _run_ps1(script: str, *args: str) -> subprocess.CompletedProcess[str]:
    ps = _powershell()
    assert ps
    path = ROOT / "scripts" / "ps1" / f"{script}.ps1"
    return _run(
        [
            ps,
            "-NoProfile",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
            str(path),
            *args,
        ]
    )


def _run_sh(script: str, *args: str) -> subprocess.CompletedProcess[str]:
    bash = _bash()
    assert bash
    path = (ROOT / "scripts" / "sh" / f"{script}.sh").as_posix()
    return _run([bash, path, *args])


def _run_cmd(script: str, *args: str) -> subprocess.CompletedProcess[str]:
    comspec = os.environ.get("COMSPEC", "cmd.exe")
    path = str(Path("scripts") / "cmd" / f"{script}.cmd")
    return _run([comspec, "/d", "/c", path, *args])


class ScriptHelpContractTests(unittest.TestCase):
    maxDiff = None

    def _assert_help(self, result: subprocess.CompletedProcess[str], label: str) -> None:
        self.assertEqual(
            result.returncode,
            0,
            f"{label} --help exited {result.returncode}\nSTDOUT:\n{result.stdout}\nSTDERR:\n{result.stderr}",
        )
        combined = (result.stdout + result.stderr).lower()
        self.assertIn("usage", combined, f"{label} --help did not print usage text")
        self.assertIn("examples", combined, f"{label} --help did not print examples")
        self.assertIn("related", combined, f"{label} --help did not print related scripts")

    def _assert_usage(self, result: subprocess.CompletedProcess[str], label: str) -> None:
        self.assertEqual(
            result.returncode,
            2,
            f"{label} usage error exited {result.returncode}\nSTDOUT:\n{result.stdout}\nSTDERR:\n{result.stderr}",
        )
        combined = (result.stdout + result.stderr).lower()
        self.assertIn("error", combined, f"{label} usage error did not print ERROR")
        self.assertIn("--help", combined, f"{label} usage error did not point at --help")

    def test_powershell_help_exits_zero(self) -> None:
        if not _powershell():
            self.skipTest("PowerShell/pwsh not available")
        for script in PS1_SCRIPTS:
            for flag in ("-Help", "--help", "-h"):
                with self.subTest(script=script, flag=flag):
                    self._assert_help(_run_ps1(script, flag), f"ps1/{script} {flag}")

    def test_shell_help_exits_zero(self) -> None:
        if not _bash():
            self.skipTest("bash not available")
        for script in SH_SCRIPTS:
            for flag in ("--help", "-h", "-Help"):
                with self.subTest(script=script, flag=flag):
                    self._assert_help(_run_sh(script, flag), f"sh/{script} {flag}")

    def test_cmd_help_exits_zero(self) -> None:
        if os.name != "nt":
            self.skipTest("cmd.exe tests only run on Windows")
        for script in CMD_SCRIPTS:
            for flag in ("--help", "-h", "-Help"):
                with self.subTest(script=script, flag=flag):
                    self._assert_help(_run_cmd(script, flag), f"cmd/{script} {flag}")

    def test_powershell_usage_errors_exit_two(self) -> None:
        if not _powershell():
            self.skipTest("PowerShell/pwsh not available")
        cases = (
            ("build", ()),
            ("build", ("bogus",)),
            ("build", ("sample",)),
            ("build", ("demo", "-DebugBuild", "-Release")),
            ("clean", ("-All", "-Board", "stm3210e_eval")),
            ("clean", ("sample",)),
            ("flash", ("sample",)),
            ("debug", ("sample",)),
            ("profile", ("bogus",)),
            ("demo", ("-Clean", "-CleanAll")),
            ("mcuboot_demo", ("-Clean", "-CleanAll")),
        )
        for script, args in cases:
            with self.subTest(script=script, args=args):
                self._assert_usage(_run_ps1(script, *args), f"ps1/{script} {' '.join(args)}")

    def test_shell_usage_errors_exit_two(self) -> None:
        if not _bash():
            self.skipTest("bash not available")
        cases = (
            ("build", ()),
            ("build", ("bogus",)),
            ("build", ("sample",)),
            ("build", ("demo", "--bogus")),
            ("clean", ()),
            ("clean", ("--all", "--board", "stm3210e_eval")),
            ("clean", ("sample",)),
            ("flash", ("sample",)),
            ("debug", ("sample",)),
            ("profile", ("bogus",)),
            ("demo", ("--clean", "--clean-all")),
            ("mcuboot_demo", ("--clean", "--clean-all")),
            ("test", ("--bogus",)),
            ("setup-zephyr", ("--bogus",)),
        )
        for script, args in cases:
            with self.subTest(script=script, args=args):
                self._assert_usage(_run_sh(script, *args), f"sh/{script} {' '.join(args)}")

    def test_cmd_usage_errors_exit_two(self) -> None:
        if os.name != "nt":
            self.skipTest("cmd.exe tests only run on Windows")
        cases = (
            ("build", ()),
            ("build", ("bogus",)),
            ("build", ("sample",)),
            ("build", ("demo", "--bogus")),
            ("clean", ()),
            ("clean", ("--all", "--board", "stm3210e_eval")),
            ("clean", ("sample",)),
            ("flash", ("sample",)),
            ("debug", ("sample",)),
            ("profile", ("bogus",)),
            ("test", ("--bogus",)),
            ("setup-zephyr", ("--bogus",)),
        )
        for script, args in cases:
            with self.subTest(script=script, args=args):
                self._assert_usage(_run_cmd(script, *args), f"cmd/{script} {' '.join(args)}")


if __name__ == "__main__":
    unittest.main()
