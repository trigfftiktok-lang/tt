#!/usr/bin/env python3
"""Portable supervisor tests using Python children, not iOS layout evidence."""
from __future__ import annotations

import contextlib
import errno
import io
import json
from pathlib import Path
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest import mock

from run_dock_fixture import EXPECTED_SCENARIOS, run_fixture


class DockFixtureSupervisorTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="5013-dock-supervisor-")
        self.root = Path(self.temporary.name)
        self.data = self.root / "data"
        self.documents = self.data / "Documents"
        self.documents.mkdir(parents=True)
        self.output = self.root / "output"
        self.result = self.documents / "dock-results.json"

    def tearDown(self):
        self.temporary.cleanup()

    def valid_payload(self):
        return [{"scenario": name, "passed": True} for name in sorted(EXPECTED_SCENARIOS)]

    def invoke(self, code, *arguments, timeout=3):
        with contextlib.redirect_stdout(io.StringIO()):
            result = run_fixture(
                device="fixture-device", data_container=self.data, output=self.output,
                timeout=timeout, poll_interval=0.02,
                command=[sys.executable, "-c", code, *map(str, arguments)],
            )
        metadata = json.loads((self.output / "dock-runner.json").read_text(encoding="utf-8"))
        self.assertEqual(metadata["exit_code"], result)
        return result, metadata

    def write_command(self, payload, *, raw=False, linger=False):
        content = payload if raw else json.dumps(payload)
        code = (
            "import pathlib,sys,time; "
            "print('launch-child-output',flush=True); "
            "target=pathlib.Path(sys.argv[1]); staging=target.with_name(target.name+'.tmp'); "
            "staging.write_text(sys.argv[2],encoding='utf-8'); staging.replace(target); "
            + ("time.sleep(60)" if linger else "raise SystemExit(0)")
        )
        return code, self.result, content

    def test_hung_acknowledgment_with_complete_results_stops_owned_child(self):
        started = time.monotonic()
        result, metadata = self.invoke(*self.write_command(self.valid_payload(), linger=True))
        self.assertEqual(result, 0)
        self.assertEqual(metadata["result_state"], "passed")
        self.assertIsNone(metadata["launch_returncode_before_cleanup"])
        self.assertIsNotNone(metadata["launch_returncode"], "The owned Python child must have terminated")
        self.assertTrue(metadata["owned_cli_cleanup"])
        self.assertLess(time.monotonic() - started, 6)
        self.assertTrue((self.output / "dock-results.json").is_file())
        self.assertIn("launch-child-output", (self.output / "launch.log").read_text(encoding="utf-8"))

    def test_false_assertion_fails_immediately_and_stops_child(self):
        payload = self.valid_payload()
        payload[0]["passed"] = False
        result, metadata = self.invoke(*self.write_command(payload, linger=True))
        self.assertEqual(result, 1)
        self.assertEqual(metadata["result_state"], "invalid")
        self.assertIsNotNone(metadata["launch_returncode"])
        self.assertIn("layout assertions failed", metadata["reason"])

    def test_group_permission_denied_after_results_still_stops_owned_child(self):
        with mock.patch("run_with_timeout.os", SimpleNamespace(name="posix")), mock.patch(
            "run_with_timeout.signal_group", side_effect=PermissionError(errno.EPERM, "Operation not permitted")
        ), contextlib.redirect_stderr(io.StringIO()):
            result, metadata = self.invoke(*self.write_command(self.valid_payload(), linger=True))
        self.assertEqual(result, 0)
        self.assertEqual(metadata["result_state"], "passed")
        self.assertIsNone(metadata["launch_returncode_before_cleanup"])
        self.assertIsNotNone(metadata["launch_returncode"], "Group EPERM must not leave the launch CLI running")
        self.assertTrue(metadata["owned_cli_cleanup"])

    def test_missing_scenario_is_not_a_complete_result(self):
        result, _ = self.invoke(*self.write_command(self.valid_payload()[:-1]))
        self.assertEqual(result, 1)

    def test_duplicate_scenario_does_not_replace_missing_one(self):
        payload = self.valid_payload()
        payload[-1] = payload[0]
        result, metadata = self.invoke(*self.write_command(payload))
        self.assertEqual(result, 1)
        self.assertIn("unique", metadata["reason"])

    def test_unexpected_scenario_name_is_rejected(self):
        payload = self.valid_payload()
        payload[0]["scenario"] = "unexpected"
        result, _ = self.invoke(*self.write_command(payload))
        self.assertEqual(result, 1)

    def test_numeric_true_does_not_count_as_boolean_true(self):
        payload = self.valid_payload()
        payload[0]["passed"] = 1
        result, _ = self.invoke(*self.write_command(payload))
        self.assertEqual(result, 1)

    def test_malformed_result_is_copied_and_fails(self):
        result, metadata = self.invoke(*self.write_command("{bad-json", raw=True))
        self.assertEqual(result, 1)
        self.assertEqual(metadata["result_state"], "invalid")
        self.assertEqual((self.output / "dock-results.json").read_text(encoding="utf-8"), "{bad-json")

    def test_early_nonzero_launch_exit_is_preserved_without_results(self):
        result, metadata = self.invoke("raise SystemExit(7)")
        self.assertEqual(result, 7)
        self.assertEqual(metadata["launch_returncode"], 7)
        self.assertEqual(metadata["result_state"], "missing")

    def test_zero_launch_exit_without_result_reaches_result_deadline(self):
        result, metadata = self.invoke("raise SystemExit(0)", timeout=1)
        self.assertEqual(result, 124)
        self.assertEqual(metadata["result_state"], "missing")
        self.assertEqual(metadata["launch_returncode"], 0)

    def test_preexisting_result_is_rejected_before_launch(self):
        self.result.write_text(json.dumps(self.valid_payload()), encoding="utf-8")
        started = self.root / "should-not-start"
        result, metadata = self.invoke(
            "import pathlib,sys; pathlib.Path(sys.argv[1]).write_text('started')", started
        )
        self.assertEqual(result, 1)
        self.assertEqual(metadata["result_state"], "stale")
        self.assertFalse(metadata["launch_started"])
        self.assertFalse(started.exists())

    def test_progress_is_preserved_when_no_result_arrives(self):
        progress = self.documents / "dock-progress.json"
        result, metadata = self.invoke(
            "import pathlib,sys; pathlib.Path(sys.argv[1]).write_text('{\"scenario\":\"pending\"}')",
            progress, timeout=1,
        )
        self.assertEqual(result, 124)
        self.assertTrue((self.output / progress.name).is_file())
        self.assertGreaterEqual(metadata["elapsed_seconds"], 1)

    def test_invalid_deadlines_are_rejected(self):
        for value in [0, -1, float("inf"), float("nan")]:
            with self.subTest(value=value), self.assertRaises(ValueError):
                run_fixture(device="fixture", data_container=self.data, output=self.output, timeout=value)


if __name__ == "__main__":
    unittest.main(verbosity=2)
