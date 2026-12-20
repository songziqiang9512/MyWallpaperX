"""Actual Pixabay source scan/metadata, shared query and deletion receipts.

Filesystem enumeration, dates, AV metadata loader, source workers and generation
checks are production. Hooks count/hold worker reads, release one stale worker
with an IO error, and inject unlink permission/synchronization acknowledgement failures; transport and thumbnail cache are recording leaves.
Generic selection receipts live in the actual Commands/Presentation gate. No network, user media or full App process runs.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / "MyWallpaperX/Modules/Pixabay"
SERVICE = MODULE / "Core/PixabayService.swift"
CONTENT = MODULE / "Core/PixabayDownloadedContent.swift"
INSPECTOR = MODULE / "UI/PixabayDownloadsInspectorSupport.swift"
FIXTURE = ROOT / "script/tests/fixtures/library/PixabayDownloadedContentHarness.swift"


class PixabayDownloadedContentTests(unittest.TestCase):
    def test_single_source_scan_reuse_failures_and_real_deletion_results(self):
        service = SERVICE.read_text()
        start = service.index("    private var downloadedContentTask:")
        end = service.index("    // MARK: - 公开接口", start)
        source_owner = service[start:end].replace("private init()", "init()")
        for signature in ("    func download(item:", "    func downloadAndSet(", "    private func postReadyToPlay(",
                          "    private func startDownload(id:",
                          "    private func downloadFailure(", "    private func replacementSourceChanged(",
                          "    private struct DownloadSlot {", "    private enum DownloadReplacement {",
                          "    func deleteLocalFiles(", "    func setLocalFileAsWallpaper("):
            source_owner += "\n" + declaration(service, signature)
        source_owner += "\n" + next(line for line in service.splitlines() if line.startswith("    private var downloadSlots:"))
        removal = "let outcome = WallpaperSourceFileDeletion.remove(prepared)"
        self.assertEqual(source_owner.count(removal), 1)
        source_owner = source_owner.replace(removal, "let outcome = DownloadedDeletionLeaf.remove(prepared)")
        source_owner = re.sub(r"\bprivate\s+", "", source_owner)
        field_signatures = (
            "    @Published var downloadingIDs:", "    @Published var downloadProgressByID:",
            "    @Published private(set) var downloadedIDs:", "    @Published var downloadError:",
            "    @Published var downloadSuccessMessage:", "    @Published var lastDownloadedItemID:",
            "    let downloadTasksDidChange =", "    let downloadTerminals =")
        fields = "\n".join(next(line for line in service.splitlines() if line.startswith(signature))
                           for signature in field_signatures)
        fields = re.sub(r"\bprivate\(set\)\s+", "", fields)
        content = CONTENT.read_text()
        enumeration = "FileManager.default.contentsOfDirectory(at: directory,"
        self.assertEqual(content.count(enumeration), 1)
        content = content.replace(enumeration, "observedDownloadedDirectoryContents(at: directory,", 1)
        content += r"""
nonisolated private func observedDownloadedDirectoryContents(at directory: URL,
    includingPropertiesForKeys keys: [URLResourceKey]?, options: FileManager.DirectoryEnumerationOptions) throws -> [URL] {
    let requested: Any
    if let keys { requested = keys.map(\.rawValue) }
    else { requested = NSNull() }
    let event = try JSONSerialization.data(withJSONObject: ["keys": requested, "options": options.rawValue], options: [.sortedKeys])
    FileHandle.standardError.write(Data("PIXABAY ENUMERATION ".utf8) + event + Data([10]))
    return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: options)
}
"""
        metadata = "    static func load(from asset: AVURLAsset) async -> Self {"
        self.assertEqual(content.count(metadata), 1)
        content = content.replace(metadata, metadata + "\n        await DownloadedSourceProbe.shared.metadataRead()")
        ending = "        return entries\n"
        self.assertEqual(content.count(ending), 1)
        content = content.replace(ending, "        await DownloadedSourceProbe.shared.finishedScan()\n" + ending)
        beginning = "    static func scan(in directory: URL, reusing previous: [PixabayDownloadedEntry]) async throws -> [PixabayDownloadedEntry] {"
        self.assertEqual(content.count(beginning), 1)
        content = content.replace(beginning, beginning + "\n        try await DownloadedSourceProbe.shared.startedScan()")
        fixture = FIXTURE.read_text().replace("// SOURCE_FIELDS", fields).replace("// SOURCE_OWNER", source_owner)
        fixture = fixture.replace("// INSPECTOR_SNAPSHOT", declaration(INSPECTOR.read_text(), "struct PixabayDownloadsInspectorSnapshot"))
        shared_values = [ROOT / "MyWallpaperX/Models/WallpaperReference.swift", ROOT / "MyWallpaperX/Models/WallpaperContent.swift",
                         ROOT / "MyWallpaperX/Models/DownloadTask.swift",
                         ROOT / "MyWallpaperX/Core/System/WallpaperSourceFileDeletion.swift",
                         ROOT / "MyWallpaperX/Models/WallpaperSourceImportResult.swift",
                         ROOT / "MyWallpaperX/Shared/WallpaperVideoTrackDetails.swift",
                         ROOT / "MyWallpaperX/Models/WallpaperLibraryPage.swift",
                         ROOT / "MyWallpaperX/Core/LibraryCollections/WallpaperLibraryQuery.swift",
                         MODULE / "Core/PixabayModels.swift", MODULE / "Core/PixabayLibraryContentProjection.swift"]
        originals = [SERVICE, CONTENT, INSPECTOR, FIXTURE, Path(__file__).resolve(), *shared_values]
        inputs = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in originals}
        with tempfile.TemporaryDirectory(prefix="mwx-online-content-", dir="/private/tmp") as temporary:
            work = Path(temporary)
            (work / "Content.swift").write_text(content)
            (work / "Checks.swift").write_text(fixture)
            build = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5",
                "-default-isolation", "MainActor", *map(str, shared_values), str(work / "Content.swift"), str(work / "Checks.swift"),
                "-module-cache-path", str(work / "modules"), "-o", str(work / "checks")],
                capture_output=True, text=True, timeout=120)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            home = work / "home"; home.mkdir()
            run = subprocess.run([str(work / "checks"), str(work / "media")], capture_output=True, text=True, timeout=45,
                env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)))
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            checks = json.loads(run.stdout)
            self.assertTrue(checks)
            for name, passed in checks.items():
                with self.subTest(name=name): self.assertIs(passed, True)
            self.assertEqual(inputs, {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in originals})
            print(json.dumps(checks, sort_keys=True))
            prefix = "PIXABAY ENUMERATION "
            enumerations = [json.loads(line[len(prefix):]) for line in run.stderr.splitlines() if line.startswith(prefix)]
            print(json.dumps({"enumerationRequests": enumerations}, sort_keys=True))
            self.assertTrue(enumerations, "the real scan must call filesystem enumeration")
            for index, event in enumerate(enumerations):
                with self.subTest(enumeration=index):
                    self.assertEqual(event["keys"], [], event)


if __name__ == "__main__":
    unittest.main()
