"""macOS: exercise the real inbox, URL queue, classifier and filesystem readers."""
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parents[1]
    compiler = shutil.which('swiftc')
    if not compiler:
        raise SystemExit('Swift/Xcode on macOS is required for these runtime tests.')
    source = (root / 'ThreeOneOSSix/helpers/ContainerStore.swift').read_text(encoding='utf-8')
    reader = source.split('// MARK: File browsing', 1)[1]
    stable_reader_start = source.index('    private static func readStableRegularFile(')
    stable_reader_end = source.index('    private static func launchServicesStoreCandidate(', stable_reader_start)
    stable_reader = source[stable_reader_start:stable_reader_end].replace(
        'private static func readStableRegularFile(', 'static func readStableRegularFile(', 1)
    # The production section contains its closing enum brace. Models and the
    # app-global logger are the only UI dependencies replaced by fixture types.
    # Only the stable reader's access level changes; its filesystem code is
    # extracted verbatim so the harness exercises the production implementation.
    with tempfile.TemporaryDirectory(prefix='5013-external-tests-') as temporary:
        temporary = Path(temporary)
        extracted = temporary / 'DirectoryReader.swift'
        extracted.write_text('import Foundation\nimport Darwin\nenum TestDirectoryReader {\n' + stable_reader + reader, encoding='utf-8')
        fixture = temporary / 'Fixture.swift'
        fixture.write_text((root / 'Tests/verify_external_documents.swift.txt').read_text(encoding='utf-8'), encoding='utf-8')
        executable = temporary / 'external-tests'
        files = ['AirLiftPolicy.swift', 'ExternalDocumentInbox.swift', 'PatchDraftCoordinator.swift', 'ContainerBrowserLogic.swift']
        subprocess.run([compiler, '-parse-as-library', '-swift-version', '5', '-target',
                        f'{platform.machine()}-apple-macosx12.0',
                        *[str(root / 'ThreeOneOSSix/helpers' / file) for file in files],
                        str(extracted), str(fixture), '-o', str(executable)], check=True, timeout=120)
        subprocess.run([str(executable)], check=True, timeout=45)


if __name__ == '__main__':
    main()
