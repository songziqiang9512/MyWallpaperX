"""Exercise exact dependency-receipt compaction and real resolver invalidation."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
WEB = ROOT / "MyWallpaperX/Modules/SteamWorkshop/Web/Core"

HARNESS = r'''
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let page = root.appendingPathComponent("index.html")
let alternate = root.appendingPathComponent("second.html")
let a = root.appendingPathComponent("a.js"), b = root.appendingPathComponent("b.js")
let missing = root.appendingPathComponent("optional.js"), current = root.appendingPathComponent("script.js")
let fm = FileManager.default
for path in [a, b, page, alternate] { try Data("test".utf8).write(to: path) }
try fm.createSymbolicLink(at: current, withDestinationURL: a)
let input = Reader()
let other = "script.js?variant=2"
for _ in 0..<8000 {
    input.recordDependency("script.js", source: page, root: root, resolved: a)
    input.recordDependency("optional.js", source: page, root: root, resolved: missing)
}
input.recordDependency("script.js", source: alternate, root: root, resolved: a)
input.recordDependency(other, source: page, root: root, resolved: a)
let warm = input.receiptSnapshot()
precondition(warm.count == 4 && warm.allSatisfy(\.isCurrent), "duplicate receipt compact without alias merging")
let encoded = try JSONEncoder().encode(warm)
precondition(try! JSONDecoder().decode([WebAuthorDependencyReference].self, from: encoded) == warm)
try fm.removeItem(at: current)
try fm.createSymbolicLink(at: current, withDestinationURL: b)
precondition(!warm.allSatisfy(\.isCurrent), "warm receipt catches retargeted symlink")
input.recordDependency("script.js", source: page, root: root, resolved: b)
let changedDuringCapture = input.receiptSnapshot()
precondition(changedDuringCapture.count == 5 && !changedDuringCapture.allSatisfy(\.isCurrent),
             "same spelling with two outcomes must not become a reusable snapshot")
try Data("appeared".utf8).write(to: missing)
precondition(warm.contains(where: { $0.path == "optional.js" && $0.resolvedURL == missing }))
// The resolver can produce an authorized candidate even for a missing file.
// Keep this exact receipt distinct from .none; existence has its own file fact.
let observed = SteamWorkshopService.resolveWebResourceURL("optional.js", relativeTo: page, rootURL: root)
precondition(observed == missing)
let accents = Reader()
accents.recordDependency("caf\u{00e9}.js", source: page, root: root, resolved: a)
accents.recordDependency("cafe\u{0301}.js", source: page, root: root, resolved: a)
precondition(accents.receiptSnapshot().count == 2, "do not fold distinct path bytes")
let escaping = Reader()
for _ in 0..<100 {
    escaping.recordDependency("../outside.js", source: page, root: root, resolved: nil)
}
let refused = escaping.receiptSnapshot()
precondition(refused.count == 1 && refused[0].isCurrent, "identical unresolved receipts still recheck")
print("warm receipts tested", warm.count, changedDuringCapture.count)
'''


class WebAuthorDependencyReceiptTests(unittest.TestCase):
    def test_identical_observations_compact_without_hiding_unstable_targets(self):
        compiler = shutil.which("swiftc")
        if compiler is None:
            self.skipTest("swiftc is unavailable")
        author = (WEB / "SteamWorkshopService+WebAuthorInput.swift").read_text()
        metadata = (WEB / "SteamWorkshopService+WebRuntimeCacheMetadata.swift").read_text()
        helper = (WEB / "SteamWorkshopService+WebProjectSupport.swift").read_text()
        declarations = "\n".join(line for line in author.splitlines()
                                 if "private var references:" in line or "private var referenceKeys" in line)
        record = author[author.index("    private struct DependencyReceiptKey"):author.index("    private func openRegular(")]
        proj = helper[helper.index("    nonisolated static func resolveWebResourceURL("):]
        fast = ("struct SteamWorkshopService {\n" + proj
                + metadata[metadata.index("nonisolated struct WebAuthorDependencyReference"):].replace("nonisolated struct", "struct", 1)
                + "final class Reader {\n" + declarations + "\n" + record
                + "func receiptSnapshot() -> [WebAuthorDependencyReference] { Array(references) }\n}\n")
        with tempfile.TemporaryDirectory(prefix="mwx-author-receipts-") as raw:
            directory = Path(raw).resolve()
            swift = directory / "main.swift"
            swift.write_text(HARNESS + fast)
            binary = directory / "probe"
            result = subprocess.run([compiler, "-swift-version", "6", "-strict-concurrency=complete",
                                     str(swift), "-o", str(binary)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(binary), str(directory)], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
