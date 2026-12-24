"""Generate a synthetic v9 wire-format fixture; contains no user patch data.

Requires Python cryptography. Fixed keys/nonces are exclusively test vectors.
The layout matches the authenticated application/replace v9 sample inspected
locally; schema 9 and schema 4 belong to different magic/AAD domains.
"""
from datetime import datetime
from pathlib import Path
import hashlib
import plistlib
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

package_id = "11111111-2222-4333-8444-555555555555"
rule_ids = ["AAAAAAAA-1111-4111-8111-111111111111", "BBBBBBBB-2222-4222-8222-222222222222"]
key = bytes(range(32))
salt = bytes(range(16))
password = b"test-password"
wrap = hashlib.pbkdf2_hmac("sha256", password, salt, 100000, 32)
rules = [
    {"id": rule_ids[i], "bundleID": "com.example.compatibility", "relativePath": path,
     "replacementFilename": path.split("/")[-1], "replacementData": data,
     "operation": "replace", "containerKind": "application"}
    for i, (path, data) in enumerate([("Documents/settings.bin", bytes([0, 1, 2, 255])), ("Documents/empty.bin", b"")])
]
project = {
    "id": package_id, "name": "Synthetic legacy v9", "author": "Compatibility tests",
    "isPrivate": True, "createdAt": datetime(2020, 1, 1), "updatedAt": datetime(2020, 1, 2),
    "bundleIdentifiers": ["com.example.compatibility"], "appGroupIdentifiers": [],
    "systemAppGroupIdentifiers": [], "settings": [],
    "directories": [{"id": "CCCCCCCC-3333-4333-8333-333333333333", "bundleID": "com.example.compatibility",
                     "relativePath": "Documents", "containerKind": "application"}],
    "rules": rules,
}
payload = {"project": project, "replacementDigests": {r["id"]: hashlib.sha256(r["replacementData"]).digest() for r in rules}}
def seal(data, secret, nonce, aad):
    return nonce + AESGCM(secret).encrypt(nonce, data, aad.encode())
envelope = {
    "schemaVersion": 9, "keyAADVersion": 9, "packageID": package_id, "isPasswordProtected": True,
    "kdfSalt": salt, "kdfIterations": 100000,
    "wrappedContentKey": seal(key, wrap, bytes(range(12)), f"3105PATCH/v9/key/{package_id}"),
    "keyFingerprint": hashlib.sha256(key).digest(),
    "encryptedPayload": seal(plistlib.dumps(payload, fmt=plistlib.FMT_BINARY, sort_keys=False), key,
                             bytes(range(12, 24)), f"3105PATCH/v9/payload/{package_id}"),
}
destination = Path(__file__).with_name("legacy-v9-replace.3105")
data = b"3105PATCH\0" + plistlib.dumps(envelope, fmt=plistlib.FMT_BINARY, sort_keys=False)
destination.write_bytes(data)
parsed = plistlib.loads(destination.read_bytes()[10:])
wrapped = parsed["wrappedContentKey"]
unwrapped = AESGCM(wrap).decrypt(wrapped[:12], wrapped[12:], f"3105PATCH/v9/key/{package_id}".encode())
assert hashlib.sha256(unwrapped).digest() == parsed["keyFingerprint"]
sealed = parsed["encryptedPayload"]
opened = AESGCM(unwrapped).decrypt(sealed[:12], sealed[12:], f"3105PATCH/v9/payload/{package_id}".encode())
assert plistlib.loads(opened) == payload
print(f"Generated {destination.name}: {len(data)} bytes, sha256={hashlib.sha256(data).hexdigest()}")
