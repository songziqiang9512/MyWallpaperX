"""Compile production validator logic against real file metadata (no WebKit)."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from script.tests.steam.test_steam_library_interactions import method

ROOT = Path(__file__).resolve().parents[3]
RESOLVE = ROOT / "MyWallpaperX/Core/SteamWorkshopWeb/Support/WebWallpaperLocalSchemeHandler+Resolve.swift"

HARNESS = r"""
typealias Handler = WebWallpaperLocalSchemeHandler
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let url = root.appendingPathComponent("sample.js")
let next = root.appendingPathComponent("next.js")
let base = 1_760_000_000.0
func write(_ contents: String, to path: URL, offset: Double) throws {
    try Data(contents.utf8).write(to: path)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: base + offset)],
                                          ofItemAtPath: path.path)
}
func read(_ path: URL) -> Handler.ResponseValidators {
    Handler.responseValidators(for: Handler.fileStat(for: path)!)
}
func matches(_ tag: String?, _ validators: Handler.ResponseValidators, since: String? = nil) -> Bool {
    Handler.isNotModified(ifNoneMatch: tag, ifModifiedSince: since, validators: validators)
}
try write("before", to: url, offset: 0.125)
let before = read(url)
try write("AFTER!", to: url, offset: 0.875)
let after = read(url)
precondition(before.lastModified == after.lastModified)
precondition(!matches(before.entityTag, after), "same-size in-place rewrite must not return 304")
precondition(matches(after.entityTag, after))
precondition(matches("\"another\", W/\(after.entityTag)", after))
precondition(matches("*", after))
precondition(matches(nil, after, since: after.lastModified))
precondition(!matches(before.entityTag, after, since: after.lastModified), "If-None-Match takes priority")
try write("newest", to: next, offset: 0.875)
precondition(!matches(after.entityTag, read(next)), "distinct files may share length and exact mtime")
try FileManager.default.removeItem(at: url)
try FileManager.default.moveItem(at: next, to: url)
let replacement = read(url)
precondition(!matches(after.entityTag, replacement), "path now denotes a different file")
let file = try FileHandle(forReadingFrom: url)
defer { try? file.close() }
var facts = stat()
precondition(fstat(file.fileDescriptor, &facts) == 0)
let descriptor = Handler.responseValidators(for: Handler.FileStat(facts))
precondition(replacement.entityTag == descriptor.entityTag, "path and descriptor must agree")
precondition(replacement.lastModified == descriptor.lastModified)
precondition(Handler.fileStat(for: next) == nil)
precondition(Handler.fileStat(for: root) == nil)
"""


class WebResponseValidatorsTests(unittest.TestCase):
    def test_precise_revision_from_real_file_and_open_descriptor(self):
        source = RESOLVE.read_text()
        signatures = ["struct FileStat {", "static func fileStat(", "struct ResponseValidators {",
                      "static func responseValidators(", "static func isNotModified(\n        ifNoneMatch:",
                      "static func httpDateString(", "static func parseHTTPDate("]
        code = "\n".join(method(source, signature) for signature in signatures)
        platform = "Darwin" if sys.platform == "darwin" else "Glibc"
        if platform == "Glibc":
            code = code.replace("st_mtimespec", "st_mtim").replace("st_ctimespec", "st_ctim")
        header = """enum WebWallpaperLocalSchemeHandler {
            static let httpDateLock = NSLock()
            static let httpDateFormatter: DateFormatter = {
                let value = DateFormatter()
                value.locale = Locale(identifier: "en_US_POSIX")
                value.timeZone = TimeZone(secondsFromGMT: 0)
                value.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
                return value
            }()
        """
        compiler = ["xcrun", "swiftc"] if platform == "Darwin" else ["swiftc"]
        with tempfile.TemporaryDirectory(prefix="mwx-web-validators-") as raw:
            directory = Path(raw)
            swift, binary = directory / "main.swift", directory / "validator-checks"
            swift.write_text(f"import Foundation\nimport {platform}\n" + header + code + "\n}\n" + HARNESS)
            for mode in ("-Onone", "-O"):
                with self.subTest(mode=mode):
                    case = directory / mode
                    case.mkdir()
                    compiled = subprocess.run([*compiler, mode, str(swift), "-o", str(binary)],
                                              capture_output=True, text=True, timeout=90)
                    self.assertEqual(compiled.returncode, 0, compiled.stderr)
                    run = subprocess.run([str(binary), str(case)], capture_output=True, text=True, timeout=20)
                    self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
