"""macOS: compile the production plist and SQLite restore paths and exercise real files."""
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parents[1]
    compiler = shutil.which("swiftc")
    if not compiler or platform.system() != "Darwin":
        raise SystemExit("Swift/Xcode on macOS is required for file-layer runtime tests.")
    with tempfile.TemporaryDirectory(prefix="5013-file-layer-") as temporary:
        temporary = Path(temporary)
        fixture = temporary / "Fixture.swift"
        fixture.write_bytes((root / "Tests/verify_file_layer_main.swift.txt").read_bytes())
        executable = temporary / "file-layer-tests"
        sources = ["PlistDatePolicy.swift", "SQLiteSidecarPolicy.swift", "BackupCenter.swift", "FileReplaceService.swift"]
        subprocess.run([
            compiler, "-O", "-parse-as-library", "-swift-version", "5", "-target",
            f"{platform.machine()}-apple-macosx12.0",
            *[str(root / "ThreeOneOSSix/helpers" / source) for source in sources],
            str(fixture), "-lsqlite3", "-o", str(executable)
        ], check=True, timeout=180)
        subprocess.run([str(executable)], check=True, timeout=120)


if __name__ == "__main__":
    main()
