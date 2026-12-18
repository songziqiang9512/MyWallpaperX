"""Exercise real Foundation reference enumeration without the App or author cache."""
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
OWNER = ROOT / "MyWallpaperX/Modules/SteamWorkshop/Web/Core/SteamWorkshopService+WebProjectSupport.swift"
HARNESS = r'''
import Foundation

@main enum WebReferenceTests {
    typealias Reference = PublicSource.WebResourceReference
    static func main() async {
        let fixtures: [(String, [Reference])] = [
            (#"<img HREF=' á📷.png '><script SRC=a.mjs></script>uRL( 嵌套/样式.css ) import 'w.js'"#,
                [.local("á📷.png"), .local("a.mjs"), .local("嵌套/样式.css"), .local("w.js")]),
            (#"href='#fragment' href=//cdn.test/x.css src='about:blank' src="data:image/svg+x""#,
                [.external("//cdn.test/x.css"), .external("about:blank"), .external("data:image/svg+x")]),
            (#"https://pre.test/end! <img src='doc.js?q=2#marker'> <a href='https://x.test/ref.css'>"#,
                [.local("doc.js?q=2#marker"), .external("https://x.test/ref.css"),
                 .external("https://pre.test/end"), .external("https://x.test/ref.css")]),
            (#"javascript:ignore(); import 'build.js'; url('#same') url(data:vector)"#,
                [.local("build.js"), .external("data:vector")]),
            ("无引用 🌏", [])
        ]
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    for (input, expected) in fixtures {
                        var actual: [Reference] = []
                        PublicSource.enumerateWebResourceReferences(in: input) { actual.append($0) }
                        precondition(actual == expected, "wrong dependency order for \(input): \(actual)")
                    }
                }
            }
        }
    }
}
'''


class WebAuthorReferenceOrderTests(unittest.TestCase):
    def test_real_patterns_preserve_duplicates_unicode_classification_and_parallel_order(self):
        compiler = shutil.which("swiftc")
        if compiler is None:
            self.skipTest("swiftc is unavailable")
        source = OWNER.read_text()
        first = source.index("    private nonisolated static let localResourceReferencePattern")
        end = source.index("    nonisolated static func resolveWebResourceURL(", first)
        wrapper = ("enum PublicSource {\n"
                   "enum WebResourceReference: Equatable, Sendable { case local(String), external(String) }\n"
                   + source[first:end] + "}\n")
        with tempfile.TemporaryDirectory(prefix="mwx-author-reference-order-") as raw:
            directory = Path(raw)
            swift = directory / "Harness.swift"
            swift.write_text(HARNESS + wrapper)
            binary = directory / "test"
            made = subprocess.run([compiler, "-swift-version", "6", "-strict-concurrency=complete",
                                   "-parse-as-library", str(swift), "-o", str(binary)],
                                  capture_output=True, text=True, timeout=90)
            self.assertEqual(made.returncode, 0, made.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
