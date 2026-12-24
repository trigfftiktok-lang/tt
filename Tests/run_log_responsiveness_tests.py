"""Compile the production logger without UIKit and stress it on macOS.

Run: python3 Tests/run_log_responsiveness_tests.py
The subprocess deadlines also detect regressions that block a log writer.
"""
from pathlib import Path
import shutil
import subprocess
import tempfile
import platform


def main():
    root = Path(__file__).resolve().parents[1]
    compiler = shutil.which("swiftc")
    if not compiler:
        raise SystemExit("Swift compiler required; run this test on macOS with Xcode.")
    source = (root / "ThreeOneOSSix/helpers/Utils.swift").read_text(encoding="utf-8")
    logger = source.split("// MARK: - App Info", 1)[0].replace("import UIKit\n", "")
    checks = (root / "Tests/verify_log_responsiveness.swift.txt").read_text(encoding="utf-8")
    with tempfile.TemporaryDirectory(prefix="5013-log-tests-") as directory:
        directory = Path(directory)
        fixture = directory / "main.swift"
        fixture.write_text(logger + "\n" + checks, encoding="utf-8")
        executable = directory / "log-tests"
        subprocess.run([compiler, "-swift-version", "5", "-target",
                        f"{platform.machine()}-apple-macosx12.0",
                        str(root / "ThreeOneOSSix/helpers/GrantRetry.swift"),
                        str(root / "ThreeOneOSSix/helpers/SandboxDiagnostics.swift"),
                        str(fixture), "-o", str(executable)],
                       check=True, timeout=120)
        subprocess.run([str(executable)], check=True, timeout=30)


if __name__ == "__main__":
    main()
