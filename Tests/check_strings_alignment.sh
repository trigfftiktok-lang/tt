#!/bin/bash
# Verifies all four Localizable.strings files define the same key sets.
# A key present in one language but missing in another renders the source
# key string (e.g. "cleaner.history_total") in the UI, so alignment is a
# release gate, not a nicety.
# Written for macOS's stock bash 3.2: no associative arrays, no mkshisms.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FAILED=0

extract_keys() {
  # Strip comments and pull the leading quoted key from each definition.
  grep -oE '^"[^"]+"' "$1" | tr -d '"' | sort -u
}

KEYS_ZH="$(extract_keys "$ROOT/ThreeOneOSSix/zh-Hans.lproj/Localizable.strings")"
echo "zh-Hans: $(echo "$KEYS_ZH" | grep -c . || true) keys"

# Pairwise comparison against zh-Hans (the authoring language).
for LANG_NAME in en vi ko; do
  OTHER="$(extract_keys "$ROOT/ThreeOneOSSix/$LANG_NAME.lproj/Localizable.strings")"
  echo "$LANG_NAME: $(echo "$OTHER" | grep -c . || true) keys"
  MISSING=$(comm -23 <(echo "$KEYS_ZH") <(echo "$OTHER") || true)
  EXTRA=$(comm -13 <(echo "$KEYS_ZH") <(echo "$OTHER") || true)
  if [[ -n "$MISSING" ]]; then
    echo "FAIL: $LANG_NAME missing keys:" >&2
    echo "$MISSING" | sed 's/^/  /' >&2
    FAILED=1
  fi
  if [[ -n "$EXTRA" ]]; then
    echo "FAIL: $LANG_NAME has extra keys:" >&2
    echo "$EXTRA" | sed 's/^/  /' >&2
    FAILED=1
  fi
done

# A translation with a different printf argument type can crash even when
# every key exists. Check the actual argument sequence and reject duplicate
# definitions, whose effective translation otherwise depends on the loader.
if ! "${LOCALIZATION_PYTHON:-python3}" - "$ROOT" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1]) / "ThreeOneOSSix"
entry = re.compile(r'^"([^"\\]+)"\s*=\s*"((?:\\.|[^"\\])*)"\s*;', re.M)
argument = re.compile(r'%(?:[1-9]\d*\$)?[-+#0]*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|ll|[hlLqjzt])?[@diuoxXfFeEgGaAcCsSpn]')
catalogs = {}
failed = False
for language in ("en", "vi", "zh-Hans", "ko"):
    definitions = entry.findall((root / (language + ".lproj") / "Localizable.strings").read_text(encoding="utf-8"))
    catalog = {}
    for key, value in definitions:
        if key in catalog:
            print(f"FAIL: {language} duplicate key {key}", file=sys.stderr)
            failed = True
        catalog[key] = value
    catalogs[language] = catalog
for language in ("vi", "zh-Hans", "ko"):
    for key, value in catalogs["en"].items():
        if key not in catalogs[language]:
            continue  # The key-set comparison above reports missing entries.
        expected = argument.findall(value.replace("%%", ""))
        actual = argument.findall(catalogs[language][key].replace("%%", ""))
        if expected != actual:
            print(f"FAIL: {language} argument mismatch for {key}: {actual} != {expected}", file=sys.stderr)
            failed = True
sys.exit(1 if failed else 0)
PY
then
  FAILED=1
fi

if [[ "$FAILED" -eq 0 ]]; then
  echo "PASS: localization keys and format arguments aligned across zh-Hans / en / vi / ko"
fi
exit "$FAILED"
