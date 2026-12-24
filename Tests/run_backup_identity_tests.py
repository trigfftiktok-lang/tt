#!/usr/bin/env python3
"""macOS: compile the actual backup center and test metadata/path identities."""
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parents[1]
    compiler = shutil.which("swiftc")
    if not compiler or platform.system() != "Darwin":
        raise SystemExit("Swift/Xcode on macOS is required for backup-identity tests; no tests were run.")
    with tempfile.TemporaryDirectory(prefix="5013-backup-identity-") as temporary:
        temporary = Path(temporary)
        fixture = temporary / "Fixture.swift"
        fixture.write_bytes((root / "Tests/verify_backup_identity_main.swift.txt").read_bytes())
        executable = temporary / "backup-identity-tests"
        sources = ["SQLiteSidecarPolicy.swift", "BackupCenter.swift"]
        subprocess.run(
            [compiler, "-parse-as-library", "-swift-version", "5", "-target",
             f"{platform.machine()}-apple-macosx12.0",
             *[str(root / "ThreeOneOSSix/helpers" / source) for source in sources],
             str(fixture), "-o", str(executable)],
            check=True, timeout=150,
        )
        subprocess.run([str(executable)], check=True, timeout=90)


if __name__ == "__main__":
    main()
