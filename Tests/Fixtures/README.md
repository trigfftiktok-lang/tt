# Legacy v9 fixture

`legacy-v9-replace.3105` is a synthetic encrypted test package. Its password is `test-password`. It contains two harmless replacement byte arrays (including an empty file), one directory, and no user data.

The envelope uses `3105PATCH\0`, schema/key-AAD version 9, PBKDF2-HMAC-SHA256 and AES-256-GCM. The payload has explicit `operation: replace` and `containerKind: application`, plus empty app-group, system-app-group and settings arrays. This matches the supported subset observed in a local v9 package; it does not imply support for all upstream v9 operations.

Regenerate with `python3 Tests/Fixtures/generate_legacy_v9_fixture.py` (requires `cryptography`). Fixed keys/nonces are test vectors only. The generator uses a separate implementation and verifies the encrypted output. No fixture generation is needed in CI.

Run the production Swift codec checks with `bash Tests/run_patch_tests.sh` on macOS.
