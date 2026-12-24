#!/usr/bin/env python3
"""Exercise production individual-file SQLite-family guards with real files.

The runner creates a real SQLite database and keeps a committed WAL alive
while the native fixture uses FileManagerService unchanged. Backup/archive
adapters isolate this policy test from the separate backup engine suites.
"""
from pathlib import Path
import platform
import shutil
import sqlite3
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parents[1]
    compiler = shutil.which("swiftc")
    if not compiler or platform.system() != "Darwin":
        raise SystemExit("Swift/Xcode on macOS is required for SQLite-family tests; no tests were run.")
    with tempfile.TemporaryDirectory(prefix="5013-sqlite-family-") as temporary:
        temporary = Path(temporary)
        fixture = temporary / "Fixture.swift"
        fixture.write_text(
            (root / "Tests/verify_sqlite_family_main.swift.txt").read_text(encoding="utf-8"),
            encoding="utf-8",
        )
        executable = temporary / "sqlite-family-tests"
        subprocess.run(
            [compiler, "-parse-as-library", "-swift-version", "5",
             str(root / "ThreeOneOSSix/helpers/FileManagerService.swift"),
             str(fixture), "-o", str(executable)],
            check=True, timeout=120,
        )
        seed = temporary / "seed.sqlite"
        work = temporary / "work"
        connection = sqlite3.connect(seed)
        try:
            assert connection.execute("PRAGMA journal_mode=WAL").fetchone()[0] == "wal"
            connection.execute("CREATE TABLE proof (value TEXT NOT NULL)")
            connection.execute("INSERT INTO proof VALUES (?)", ("preserved family",))
            connection.commit()
            assert Path(str(seed) + "-wal").stat().st_size > 0
            assert Path(str(seed) + "-shm").stat().st_size > 0
            subprocess.run([str(executable), str(seed), str(work)], check=True, timeout=60)
            copied = work / "whole-destination" / "whole-source" / "data.sqlite"
            with sqlite3.connect(copied) as verified:
                assert verified.execute("SELECT value FROM proof").fetchall() == [("preserved family",)]
            print("PASS: whole-folder SQLite/WAL copy opens and retains its committed row")
        finally:
            connection.close()


if __name__ == "__main__":
    main()
