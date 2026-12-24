"""Run Foundation-only validation against the production AirLift policy."""
from pathlib import Path
import shutil
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parents[1]
    compiler = shutil.which("swiftc")
    if not compiler:
        raise SystemExit("Swift compiler required; use macOS/Xcode or Swift on Windows.")
    with tempfile.TemporaryDirectory(prefix="5013-airlift-tests-") as directory:
        directory = Path(directory)
        fixture = directory / "main.swift"
        fixture.write_text((root / "Tests/verify_airlift_main.swift.txt").read_text(encoding="utf-8"), encoding="utf-8")
        executable = directory / "airlift-tests"
        subprocess.run([compiler, "-swift-version", "5", str(root / "ThreeOneOSSix/helpers/AirLiftPolicy.swift"),
                        str(fixture), "-o", str(executable)], check=True, timeout=90)
        subprocess.run([str(executable)], check=True, timeout=20)


if __name__ == "__main__":
    main()
