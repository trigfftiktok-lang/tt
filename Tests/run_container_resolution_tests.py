"""macOS: run the production container resolver against real directories.

Only daemon lookups and sandbox-token acquisition are replaced. Directory
identity, open/fstat validation, cache invalidation and grant release execute
production code; a chmod-denied directory models a revoked sandbox grant.
"""
from pathlib import Path
import argparse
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


def fixture_source(root: Path) -> str:
    store = (root / "ThreeOneOSSix/helpers/ContainerStore.swift").read_text(encoding="utf-8")
    logic = (root / "ThreeOneOSSix/helpers/ContainerBrowserLogic.swift").read_text(encoding="utf-8")
    fixture = (root / "Tests/verify_container_resolution_main.swift.txt").read_text(encoding="utf-8")
    sources = {
        "// INSERT_PRODUCTION_LOOKUP": declaration(logic, "enum ContainerPathLookup"),
        "// INSERT_PRODUCTION_CANONICAL_PATH": declaration(logic, "static func canonicalPath("),
        "// INSERT_PRODUCTION_IDENTITY": declaration(store, "private static func containerPathIdentity("),
        "// INSERT_PRODUCTION_CURRENT_PATH": declaration(store, "static func currentAppContainerPath("),
        "// INSERT_PRODUCTION_MISSING_CHECK": declaration(store, "static func isMissingContainer("),
        "// INSERT_PRODUCTION_RESOLVER": declaration(store, "static func resolveAppContainerPath("),
        "// INSERT_PRODUCTION_PATH_VALIDATOR": declaration(store, "static func isApplicationContainerPath("),
    }
    for marker, production in sources.items():
        if fixture.count(marker) != 1:
            raise RuntimeError(f"Expected exactly one fixture marker: {marker}")
        fixture = fixture.replace(marker, production)
    if "// INSERT_PRODUCTION_" in fixture:
        raise RuntimeError("An unresolved production fixture marker remains")
    return fixture


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check-extraction", action="store_true")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    fixture = fixture_source(root)
    if args.check_extraction:
        print("PASS: resolver fixture contains current production declarations")
        return
    compiler = shutil.which("swiftc")
    if platform.system() != "Darwin" or not compiler:
        raise SystemExit("macOS with Swift/Xcode is required for container resolver runtime tests.")
    with tempfile.TemporaryDirectory(prefix="5013-container-resolution-") as temporary:
        temporary = Path(temporary)
        main_file = temporary / "Fixture.swift"
        main_file.write_text(fixture, encoding="utf-8")
        executable = temporary / "container-resolution-tests"
        subprocess.run([
            compiler, "-parse-as-library", "-g", "-Onone", "-swift-version", "5", "-target",
            f"{platform.machine()}-apple-macosx12.0",
            str(root / "ThreeOneOSSix/helpers/ContainerIdentityResolver.swift"),
            str(main_file), "-o", str(executable),
        ], check=True, timeout=120)
        subprocess.run([str(executable)], check=True, timeout=45)


if __name__ == "__main__":
    main()
