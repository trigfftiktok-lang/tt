#!/usr/bin/env python3
"""Exercise the production text codec/file service with backup/grant adapters.

Requires Swift on macOS or Linux. The adapters deliberately replace only the
app-global grant/backup services; all byte decoding, formatting, conflict,
regular-file, size, and container-boundary checks are production code.
"""
from pathlib import Path
import shutil
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parents[1]
    compiler = shutil.which("swiftc")
    if not compiler:
        raise SystemExit("Swift is required for the native text-file service tests; no tests were run.")
    with tempfile.TemporaryDirectory(prefix="5013-text-tests-") as temporary:
        temporary = Path(temporary)
        fixture = temporary / "Fixture.swift"
        fixture.write_text(
            (root / "Tests/verify_text_file_main.swift.txt").read_text(encoding="utf-8"),
            encoding="utf-8",
        )
        executable = temporary / "text-file-tests"
        subprocess.run(
            [compiler, "-parse-as-library", "-swift-version", "5",
             str(root / "ThreeOneOSSix/helpers/TextFileService.swift"),
             str(fixture), "-o", str(executable)],
            check=True, timeout=120,
        )
        subprocess.run([str(executable)], check=True, timeout=45)


if __name__ == "__main__":
    main()
