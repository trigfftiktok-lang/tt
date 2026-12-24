"""Exercise production AppState readiness transitions with injected backends.

The actual AppState and KernelExploit.hasSandboxAccess bodies are compiled;
only platform services and the expensive query operation are replaced.
"""
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile


def declaration(source: str, marker: str) -> str:
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 0
    for index in range(opening, len(source)):
        if source[index] == "{":
            depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0:
                return source[start:index + 1]
    raise RuntimeError(f"Unterminated production declaration: {marker}")


def main():
    root = Path(__file__).resolve().parents[1]
    compiler = shutil.which("swiftc")
    if not compiler:
        raise SystemExit("Swift compiler required; run on macOS with Xcode.")
    app = (root / "ThreeOneOSSix/App.swift").read_text(encoding="utf-8")
    kernel = (root / "ThreeOneOSSix/helpers/KernelExploit.swift").read_text(encoding="utf-8")
    fixture = (root / "Tests/verify_access_readiness_main.swift.txt").read_text(encoding="utf-8")
    fixture = fixture.replace("// INSERT_PRODUCTION_APP_STATE", declaration(app, "class AppState: ObservableObject"))
    fixture = fixture.replace("// INSERT_PRODUCTION_KERNEL_ACCESS_CHECK", declaration(kernel, "static func hasSandboxAccess() -> Bool"))
    with tempfile.TemporaryDirectory(prefix="5013-readiness-tests-") as directory:
        directory = Path(directory)
        main_file = directory / "main.swift"
        main_file.write_text(fixture, encoding="utf-8")
        executable = directory / "readiness-tests"
        subprocess.run([
            compiler, "-swift-version", "5", "-target",
            f"{platform.machine()}-apple-macosx12.0", str(main_file), "-o", str(executable)
        ], check=True, timeout=120)
        subprocess.run([str(executable)], check=True, timeout=30)


if __name__ == "__main__":
    main()
