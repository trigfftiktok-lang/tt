#!/usr/bin/env python3
"""Run one command with inherited stdio and a bounded lifetime.

Usage: python3 Tests/run_with_timeout.py SECONDS COMMAND [ARG ...]
On POSIX the command owns a new session/process group, so cleanup includes its
children without touching the caller's shell or unrelated simulator processes.
"""
from __future__ import annotations

import argparse
import math
import os
import signal
import subprocess
import sys
import time

TERMINATION_GRACE_SECONDS = 2.0


def positive_seconds(value: str) -> float:
    try:
        seconds = float(value)
    except ValueError as error:
        raise argparse.ArgumentTypeError("seconds must be a positive finite number") from error
    if not math.isfinite(seconds) or seconds <= 0:
        raise argparse.ArgumentTypeError("seconds must be a positive finite number")
    return seconds


def signal_group(group_id: int, signum: int) -> bool:
    try:
        os.killpg(group_id, signum)
        return True
    except ProcessLookupError:
        return False


def stop_owned_process(process: subprocess.Popen) -> None:
    """Terminate only the process/group created by this invocation."""
    def stop_child() -> None:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=TERMINATION_GRACE_SECONDS)
            except subprocess.TimeoutExpired:
                process.kill()

    previous_interrupt_handler = signal.signal(signal.SIGINT, signal.SIG_IGN)
    try:
        if os.name == "posix":
            # start_new_session=True makes the child's PID its process-group ID.
            # Do not derive a group from the caller or signal by executable name.
            group_id = process.pid
            try:
                if signal_group(group_id, signal.SIGTERM):
                    deadline = time.monotonic() + TERMINATION_GRACE_SECONDS
                    while time.monotonic() < deadline:
                        process.poll()  # Reap the group leader if TERM already stopped it.
                        if not signal_group(group_id, 0):
                            return
                        time.sleep(min(0.05, max(0.0, deadline - time.monotonic())))
                    # The leader may have exited while descendants ignored TERM.
                    # They still need KILL, even when process.poll() is non-None.
                    signal_group(group_id, signal.SIGKILL)
            except OSError as error:
                # macOS can deny a group signal even for an owned launch CLI.
                # Still stop and reap the exact Popen child; never widen cleanup
                # to other processes or silently leave this child running.
                print(f"watchdog: group cleanup failed; stopping owned child: {error}", file=sys.stderr)
                stop_child()
        else:
            # Windows has no POSIX process group. Do not use taskkill by name or
            # inspect unrelated PIDs; terminate only our Popen child.
            stop_child()
        try:
            process.wait(timeout=1.0)
        except subprocess.TimeoutExpired:
            print("watchdog: child did not reap after forced termination", file=sys.stderr)
    except OSError as error:
        print(f"watchdog: child cleanup failed: {error}", file=sys.stderr)
    finally:
        signal.signal(signal.SIGINT, previous_interrupt_handler)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("seconds", type=positive_seconds)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    arguments = parser.parse_args(argv)
    command = arguments.command
    if command[:1] == ["--"]:
        command = command[1:]
    if not command:
        parser.error("a command is required after seconds")

    try:
        # No shell interpolation; default stdin/stdout/stderr are inherited.
        process = subprocess.Popen(command, start_new_session=(os.name == "posix"))
    except OSError as error:
        print(f"watchdog: unable to start command: {error}", file=sys.stderr)
        return 127

    try:
        return_code = process.wait(timeout=arguments.seconds)
    except subprocess.TimeoutExpired:
        print(f"watchdog: command timed out after {arguments.seconds:g} seconds", file=sys.stderr)
        stop_owned_process(process)
        return 124
    except KeyboardInterrupt:
        print("watchdog: interrupted; stopping owned command", file=sys.stderr)
        stop_owned_process(process)
        return 130

    # Preserve ordinary exit codes and the shell convention for signal exits.
    return return_code if return_code >= 0 else 128 - return_code


if __name__ == "__main__":
    raise SystemExit(main())
