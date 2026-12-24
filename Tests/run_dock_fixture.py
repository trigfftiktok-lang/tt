#!/usr/bin/env python3
"""Supervise a simulator launch while waiting for the fixture's actual result.

simctl may fail to acknowledge an app that has already started. Its exit is
therefore not the layout verdict: a fresh, complete result file is required.
"""
from __future__ import annotations

import argparse
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time
from typing import Sequence

from run_with_timeout import positive_seconds, stop_owned_process

EXPECTED_SCENARIOS = frozenset({
    "scroll-small", "list-small", "nested-file-actions", "scan-banner",
    "large-text", "short-viewport", "keyboard-dock-hidden", "dark-transparent",
})
BUNDLE_IDENTIFIER = "bannei.id.vn.dock-layout-tests"


def validate_results(payload: object) -> tuple[bool, str]:
    if not isinstance(payload, list) or len(payload) != len(EXPECTED_SCENARIOS):
        return False, "expected exactly eight scenario results"
    names: list[str] = []
    for row in payload:
        if not isinstance(row, dict) or not isinstance(row.get("scenario"), str):
            return False, "each scenario result must contain a scenario name"
        names.append(row["scenario"])
    if len(set(names)) != len(names) or set(names) != EXPECTED_SCENARIOS:
        return False, "scenario names must be the exact eight unique fixture scenarios"
    failures = [row["scenario"] for row in payload if row.get("passed") is not True]
    if failures:
        return False, "layout assertions failed: " + ", ".join(failures)
    return True, "all eight layout scenarios passed"


def run_fixture(
    *,
    device: str,
    data_container: str | Path,
    output: str | Path,
    timeout: float = 120,
    command: Sequence[str] | None = None,
    poll_interval: float = 0.1,
) -> int:
    """Run the supervisor; command injection is for portable lifecycle tests.

    No simulator diagnostics or global process cleanup happen here. Only the
    CLI process group created by this call is stopped when supervision ends.
    """
    if not math.isfinite(timeout) or timeout <= 0:
        raise ValueError("timeout must be positive and finite")
    if not math.isfinite(poll_interval) or poll_interval <= 0:
        raise ValueError("poll_interval must be positive and finite")
    data_container, output = Path(data_container), Path(output)
    output.mkdir(parents=True, exist_ok=True)
    result_path = data_container / "Documents" / "dock-results.json"
    progress_path = data_container / "Documents" / "dock-progress.json"
    launch_command = list(command) if command is not None else [
        "xcrun", "simctl", "launch", device, BUNDLE_IDENTIFIER
    ]
    started = time.monotonic()
    process: subprocess.Popen | None = None
    exit_code = 1
    metadata: dict = {
        "launch_started": False, "launch_returncode_before_cleanup": None,
        "launch_returncode": None, "launch_exit_elapsed_seconds": None,
        "result_state": "missing", "result_elapsed_seconds": None,
        "timeout_seconds": timeout, "owned_cli_cleanup": False,
    }

    def copy_evidence(path: Path) -> None:
        if path.is_file() and not path.is_symlink():
            destination = output / path.name
            if path.resolve() != destination.resolve():
                shutil.copyfile(path, destination)

    def finish(code: int, reason: str, state: str | None = None) -> int:
        nonlocal exit_code
        exit_code = code
        metadata["reason"] = reason
        if state is not None:
            metadata["result_state"] = state
        print(("PASS" if code == 0 else "FAIL") + ": dock fixture supervisor: " + reason, flush=True)
        return code

    try:
        if os.path.lexists(result_path):
            copy_evidence(result_path)
            copy_evidence(progress_path)
            return finish(1, "preexisting result rejected; a fresh fixture run is required", "stale")
        if not data_container.is_dir():
            return finish(1, "app data container does not exist")
        try:
            with (output / "launch.log").open("wb") as launch_log:
                process = subprocess.Popen(
                    launch_command, stdin=subprocess.DEVNULL,
                    stdout=launch_log, stderr=subprocess.STDOUT,
                    start_new_session=(os.name == "posix"),
                )
                metadata["launch_started"] = True
                deadline = started + timeout
                while True:
                    copy_evidence(progress_path)
                    # Read results before inspecting the CLI: fresh fixture
                    # evidence is authoritative even if acknowledgment hangs.
                    if os.path.lexists(result_path):
                        metadata["result_elapsed_seconds"] = round(time.monotonic() - started, 3)
                        copy_evidence(result_path)
                        if result_path.is_symlink() or not result_path.is_file():
                            return finish(1, "result is not a regular file", "invalid")
                        try:
                            payload = json.loads(result_path.read_text(encoding="utf-8"))
                        except (OSError, ValueError) as error:
                            return finish(1, "result JSON is unreadable or malformed: " + str(error), "invalid")
                        passed, reason = validate_results(payload)
                        if passed:
                            for row in payload:
                                print("PASS: " + row["scenario"] + " " + json.dumps(row, sort_keys=True), flush=True)
                        return finish(0 if passed else 1, reason, "passed" if passed else "invalid")

                    launch_code = process.poll()
                    if launch_code is not None:
                        if metadata["launch_exit_elapsed_seconds"] is None:
                            metadata["launch_exit_elapsed_seconds"] = round(time.monotonic() - started, 3)
                        if launch_code != 0:
                            code = launch_code if launch_code > 0 else 128 - launch_code
                            return finish(code, "launch CLI exited before producing fixture results")
                    remaining = deadline - time.monotonic()
                    if remaining <= 0:
                        return finish(124, "timed out waiting for fixture results")
                    time.sleep(min(poll_interval, remaining))
        except OSError as error:
            return finish(127 if process is None else 1, "launch or evidence I/O failed: " + str(error))
    except KeyboardInterrupt:
        return finish(130, "interrupted while waiting for fixture results")
    finally:
        if process is not None:
            metadata["launch_returncode_before_cleanup"] = process.poll()
            # This helper only signals the Popen-owned group, never CoreSimulator
            # services or other apps. It also handles a still-running CLI after
            # the app has already produced all required layout evidence.
            stop_owned_process(process)
            metadata["owned_cli_cleanup"] = True
            metadata["launch_returncode"] = process.poll()
        try:
            copy_evidence(progress_path)
        except OSError as error:
            metadata["progress_copy_error"] = str(error)
        metadata["exit_code"] = exit_code
        metadata["elapsed_seconds"] = round(time.monotonic() - started, 3)
        (output / "dock-runner.json").write_text(
            json.dumps(metadata, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--data-container", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--timeout", type=positive_seconds, default=120)
    arguments = parser.parse_args(argv)
    return run_fixture(
        device=arguments.device, data_container=arguments.data_container,
        output=arguments.output, timeout=arguments.timeout,
    )


if __name__ == "__main__":
    raise SystemExit(main())
