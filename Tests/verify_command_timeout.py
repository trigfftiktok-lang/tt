#!/usr/bin/env python3
"""Regression checks for the CI command watchdog (Python standard library only)."""
from __future__ import annotations

import os
import contextlib
import errno
import io
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest import mock

from run_with_timeout import stop_owned_process

WATCHDOG = Path(__file__).with_name("run_with_timeout.py")


class CommandTimeoutTests(unittest.TestCase):
    def run_watchdog(self, seconds: str, code: str, *arguments: str, **kwargs) -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, str(WATCHDOG), seconds, sys.executable, "-c", code, *arguments],
            text=True, capture_output=True, timeout=10, **kwargs
        )

    def test_success_inherits_stdio_and_literal_arguments(self) -> None:
        literal = "spaces ; $(not-a-command) `literal` & quoted"
        result = self.run_watchdog(
            "3", "import sys; print(sys.stdin.readline().strip()); print(sys.argv[1]); print('diagnostic', file=sys.stderr)",
            literal, input="stdin reached child\n"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, f"stdin reached child\n{literal}\n")
        self.assertEqual(result.stderr, "diagnostic\n")

    def test_child_exit_code_is_preserved(self) -> None:
        result = self.run_watchdog("3", "raise SystemExit(7)")
        self.assertEqual(result.returncode, 7, result.stderr)

    def test_invalid_arguments(self) -> None:
        for arguments in [[], ["1"], ["0"], ["-1"], ["nan"], ["inf"], ["invalid"], ["1", "--"]]:
            with self.subTest(arguments=arguments):
                result = subprocess.run(
                    [sys.executable, str(WATCHDOG), *arguments],
                    text=True, capture_output=True, timeout=5
                )
                self.assertEqual(result.returncode, 2)
                self.assertIn("usage:", result.stderr)

    def test_missing_command_returns_127(self) -> None:
        with tempfile.TemporaryDirectory(prefix="5013-watchdog-") as directory:
            missing = str(Path(directory) / "command-does-not-exist")
            result = subprocess.run(
                [sys.executable, str(WATCHDOG), "1", missing],
                text=True, capture_output=True, timeout=5
            )
        self.assertEqual(result.returncode, 127)
        self.assertIn("unable to start command", result.stderr)

    def test_timeout_stops_child_and_returns_124(self) -> None:
        started = time.monotonic()
        # Hosted macOS runners can take longer to spawn the nested Python
        # process under load. Keep the watchdog timeout short, but leave
        # enough startup headroom for the child to flush its sentinel line.
        result = self.run_watchdog("1.5", "import time; print('started', flush=True); time.sleep(60)")
        self.assertEqual(result.returncode, 124, result.stderr)
        self.assertEqual(result.stdout, "started\n")
        self.assertIn("timed out", result.stderr)
        self.assertLess(time.monotonic() - started, 6.0)

    def test_group_permission_denied_still_stops_and_reaps_owned_child(self) -> None:
        process = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
        diagnostics = io.StringIO()
        try:
            with mock.patch("run_with_timeout.os", SimpleNamespace(name="posix")), mock.patch(
                "run_with_timeout.signal_group", side_effect=PermissionError(errno.EPERM, "Operation not permitted")
            ) as signal_group, contextlib.redirect_stderr(diagnostics):
                stop_owned_process(process)
            signal_group.assert_called_once_with(process.pid, signal.SIGTERM)
            self.assertIsNotNone(process.poll(), "Group EPERM must not leave the owned child running")
            self.assertIn("stopping owned child", diagnostics.getvalue())
        finally:
            if process.poll() is None:
                process.kill()
            process.wait(timeout=3)

    @unittest.skipUnless(os.name == "posix", "POSIX process-group semantics")
    def test_timeout_kills_descendants_after_leader_exits(self) -> None:
        with tempfile.TemporaryDirectory(prefix="5013-watchdog-") as directory:
            leader_file = Path(directory) / "leader.pid"
            child_file = Path(directory) / "child.pid"
            child_code = (
                "import os,signal,sys,time; from pathlib import Path; "
                "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
                "Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(60)"
            )
            leader_code = (
                "import os,subprocess,sys,time; from pathlib import Path; "
                "Path(sys.argv[1]).write_text(str(os.getpid())); "
                "subprocess.Popen([sys.executable, '-c', sys.argv[3], sys.argv[2]]); "
                "time.sleep(60)"
            )
            sentinel = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"], start_new_session=True)
            try:
                result = self.run_watchdog("1", leader_code, str(leader_file), str(child_file), child_code)
                self.assertEqual(result.returncode, 124, result.stderr)
                self.assertTrue(child_file.exists(), "Descendant fixture did not start")
                self.assertIsNone(sentinel.poll(), "Watchdog killed an unrelated process")
                self.assert_process_stopped(int(child_file.read_text()))
            finally:
                self.kill_fixture_group(leader_file)
                sentinel.terminate()
                sentinel.wait(timeout=3)

    @unittest.skipUnless(os.name == "posix", "POSIX signal delivery")
    def test_keyboard_interrupt_cleans_up_and_returns_130(self) -> None:
        with tempfile.TemporaryDirectory(prefix="5013-watchdog-") as directory:
            leader_file = Path(directory) / "leader.pid"
            code = (
                "import os,sys,time; from pathlib import Path; "
                "Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(60)"
            )
            process = subprocess.Popen(
                [sys.executable, str(WATCHDOG), "60", sys.executable, "-c", code, str(leader_file)],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
            )
            try:
                deadline = time.monotonic() + 3
                while not leader_file.exists() and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertTrue(leader_file.exists(), "Child fixture did not start")
                process.send_signal(signal.SIGINT)
                _, stderr = process.communicate(timeout=6)
                self.assertEqual(process.returncode, 130, stderr)
                self.assertIn("interrupted", stderr)
                self.assert_process_stopped(int(leader_file.read_text()))
            finally:
                self.kill_fixture_group(leader_file)
                if process.poll() is None:
                    process.kill()
                process.communicate(timeout=3)

    def assert_process_stopped(self, process_id: int) -> None:
        # Orphan descendants can briefly remain zombies awaiting init's reap.
        state = subprocess.run(
            ["ps", "-p", str(process_id), "-o", "stat="],
            capture_output=True, text=True, timeout=3
        )
        self.assertIn(state.returncode, (0, 1), state.stderr)
        self.assertTrue(not state.stdout.strip() or state.stdout.strip().startswith("Z"),
                        f"Owned process {process_id} is still running: {state.stdout}")

    @staticmethod
    def kill_fixture_group(leader_file: Path) -> None:
        if leader_file.exists():
            try:
                os.killpg(int(leader_file.read_text()), signal.SIGKILL)
            except ProcessLookupError:
                pass


if __name__ == "__main__":
    unittest.main(verbosity=2)
