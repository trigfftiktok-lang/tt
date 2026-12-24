"""Restore and verify AirLift's pinned native dependency (no moving tags)."""
import argparse
import hashlib
from pathlib import Path
import urllib.request

COMMIT = "40640c4d827aeab8d798285b57d24fcf6be070d0"
BASE = f"https://raw.githubusercontent.com/Mak5er/AirCard-iOS/{COMMIT}/AirliftFFI.xcframework"
ROOT = Path(__file__).resolve().parents[1] / "ThirdParty/AirLift/AirliftFFI.xcframework"
HASHES = {
    "Info.plist": "2959ca6c51710590633da6288a865e60e736cf3c15a16612cdf59295c43622b2",
    "ios-arm64/libairlift_ffi.a": "a239572c8018c3965fc4b23e008f0874dd35e34dd5b9f70149f4a154abf72a0f",
    "ios-arm64-simulator/libairlift_ffi.a": "601dd08b1ed9482a1a7c6bd69f422664cb61578a23a5308c1f8a08d9fbc12816",
}
for SLICE in ("ios-arm64", "ios-arm64-simulator"):
    HASHES[f"{SLICE}/Headers/airlift.h"] = "cf33a9e07185273590e025f3e99b8d9ea0d200a9ab44a5e56b70db0118a34c52"
    HASHES[f"{SLICE}/Headers/module.modulemap"] = "23e880105c98ff364ace1c3f8b446530b2da5697ec02a699cdeb6a475434e2a9"


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--verify-only", action="store_true")
    args = parser.parse_args()
    for name, expected in HASHES.items():
        path = ROOT / name
        if path.is_file() and digest(path) == expected:
            continue
        if args.verify_only:
            raise SystemExit(f"Missing or modified pinned AirLift artifact: {name}")
        path.parent.mkdir(parents=True, exist_ok=True)
        temporary = path.with_name(path.name + ".download")
        try:
            request = urllib.request.Request(f"{BASE}/{name}", headers={"User-Agent": "5013-dependency-fetch"})
            with urllib.request.urlopen(request, timeout=60) as response, temporary.open("wb") as output:
                while chunk := response.read(1024 * 1024):
                    output.write(chunk)
            if digest(temporary) != expected:
                raise SystemExit(f"AirLift SHA-256 mismatch: {name}")
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)
    print(f"PASS: all 7 AirLift artifacts match {COMMIT}")


if __name__ == "__main__":
    main()
