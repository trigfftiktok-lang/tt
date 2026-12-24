"""macOS: execute production grant selection and filesystem verification helpers.

No private container query or sandbox-token success is simulated here. Device
permissions still require hardware testing; these tests cover the real bounded
selection, non-destructive verification and production token-lease lifecycle
code used by that chain. Native token release is counted by a test stub; no
private entitlement or token issuance is simulated as device success.
"""
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile


def main():
    if platform.system() != "Darwin" or not shutil.which("clang"):
        raise SystemExit("macOS clang/Foundation is required for native grant tests.")
    root = Path(__file__).resolve().parents[1]
    source = (root / "ThreeOneOSSix/exploit/worse_query.m").read_text(encoding="utf-8")
    flags = source[source.index("static const uint64_t kWQFlagCandidates[]"):
                   source.index("// Learned preference is keyed per OS major")]
    preferences = source[source.index("// Learned preference is keyed per OS major"):
                         source.index("static int64_t WQQueryToken(")]
    verification = source[source.index("static BOOL WQPathOpens("):
                          source.index("// Cache and lease helpers run under gWQLock.")]
    cache_state = source[source.index("static const NSUInteger WQCacheLimit"):
                         source.index("static void WQReleaseToken(")]
    path_grammar = source[source.index("static NSString *WQCanonicalVarPath("):
                          source.index("static int WQOpenDirectoryNoLinksFlags(")]
    cache_helpers = source[source.index("static void WQReleaseUnusedLease("):
                           source.index("static int64_t WQGrantUnchecked(")]
    cache_api = source[source.index("void worse_query_release(int64_t handle)"):
                      source.index("BOOL worse_query_recover(void)")]
    grant_wrapper = source[source.index("int64_t worse_query_grant_ex("):
                           source.index("int64_t worse_query_grant(const char *path)")]
    grant_stub = """
static int64_t testGrantResult;
static int testGrantWrite;
static int64_t WQGrantUnchecked(const char *path, int require_write)
{
    testGrantWrite = require_write;
    errno = EIO;
    return testGrantResult;
}
"""
    release_stub = """
static NSMutableDictionary<NSNumber *, NSNumber *> *testNativeReleaseCounts;
static void WQReleaseToken(int64_t handle)
{
    if (handle < 0) return;
    if (!testNativeReleaseCounts) testNativeReleaseCounts = [NSMutableDictionary new];
    NSNumber *key = @(handle);
    testNativeReleaseCounts[key] = @([testNativeReleaseCounts[key] unsignedIntegerValue] + 1);
}
"""
    fixture = (root / "Tests/verify_native_grant_main.m.txt").read_text(encoding="utf-8")
    imports = """#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>
"""
    with tempfile.TemporaryDirectory(prefix="5013-native-grant-") as temporary:
        temporary = Path(temporary)
        main_file = temporary / "main.m"
        main_file.write_text(imports + flags + preferences + verification + cache_state
                             + release_stub + path_grammar + cache_helpers + cache_api
                             + grant_stub + grant_wrapper + fixture,
                             encoding="utf-8")
        executable = temporary / "native-grant-tests"
        subprocess.run(["clang", "-fobjc-arc", "-fblocks", "-std=gnu17", "-framework", "Foundation",
                        str(main_file), "-o", str(executable)], check=True, timeout=120)
        subprocess.run([str(executable)], check=True, timeout=30)


if __name__ == "__main__":
    main()
