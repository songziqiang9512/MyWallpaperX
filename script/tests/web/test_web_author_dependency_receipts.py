"""Exercise exact dependency-receipt compaction and real resolver invalidation."""
import os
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

// Compare with the previous byte-key representation rather than Swift
// String equality. A successful nil resolution is different from any URL.
struct ByteReceipt: Hashable {
    let path: Data
    let source: Data
    let root: Data
    let resolved: Data?
    init(_ receipt: WebAuthorDependencyReference) {
        path = Data(receipt.path.utf8)
        source = Data(receipt.sourceURL.absoluteString.utf8)
        root = Data(receipt.rootURL.absoluteString.utf8)
        resolved = receipt.resolvedURL.map { Data($0.absoluteString.utf8) }
    }
}
let matrix = Reader()
let spellings = ["", "café", "cafe\u{0301}", "a\0z", "a z", "a%20z", "ASSET", "asset", "😀🌊"]
let endpoints = [root, page, alternate, a]
var inputs: [WebAuthorDependencyReference] = []
for path in spellings {
    for source in endpoints {
        for owner in endpoints {
            for result in [a, b, page, alternate, missing, nil] as [URL?] {
                inputs.append(.init(path: path, sourceURL: source, rootURL: owner, resolvedURL: result))
            }
        }
    }
}
var slots = Set<ByteReceipt>()
var expected: [ByteReceipt] = []
for input in inputs + Array(inputs.reversed()) {
    let key = ByteReceipt(input)
    if slots.insert(key).inserted { expected.append(key) }
    matrix.recordDependency(input.path, source: input.sourceURL, root: input.rootURL, resolved: input.resolvedURL)
}
precondition(expected.count == 864 && matrix.receiptSnapshot().map(ByteReceipt.init) == expected,
             "full four-field byte identity, optional resolution, order and duplicate behavior")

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
                + "nonisolated final class Reader {\n" + declarations + "\n" + record
                + "func receiptSnapshot() -> [WebAuthorDependencyReference] { Array(references) }\n}\n")
        with tempfile.TemporaryDirectory(prefix="mwx-author-receipts-") as raw:
            directory = Path(raw)
            swift = directory / "main.swift"
            swift.write_text("import " + ("Darwin" if os.uname().sysname == "Darwin" else "Glibc") + "\n" + HARNESS + fast)
            binary = directory / "probe"
            result = subprocess.run([compiler, "-swift-version", "6", "-strict-concurrency=complete",
                                     "-default-isolation", "MainActor", os.environ.get("MWX_WEB_COLD_SWIFT_OPT", "-Onone"),
                                     str(swift), "-o", str(binary)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(binary), str(directory)], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
