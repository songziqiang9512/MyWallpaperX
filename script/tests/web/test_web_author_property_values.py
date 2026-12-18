"""Run the real author color and fallback resource rules without AppKit."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
WEB = ROOT / "MyWallpaperX/Modules/SteamWorkshop/Web/Core"

CHECKS = r'''
@main struct Probe {
    static func main() {
        typealias Rules = SteamWorkshopService
        func color(_ text: String) -> [Double] {
            guard let (r, g, b) = Rules.parseWebColorComponents(from: text) else { return [] }
            return [r, g, b]
        }
        precondition(color(" RGB(garbage, 1, 2, 3, 255) ") == [1.0/255, 2.0/255, 3.0/255])
        precondition(color("rgba(0.25, 0.5, 0.75, 255)") == [0.25, 0.5, 0.75],
                     "fourth component cannot change byte-range selection")
        precondition(color("unused, 0.25,,0.5 0.75 extra") == [0.25, 0.5, 0.75])
        precondition(color("1,-4,255 ignored") == [1.0/255, 0, 1])
        precondition(color("#ff88005f") == [1, 136.0/255, 0])
        precondition(color("rgb(1,2, and nothing else)").isEmpty)
        precondition(color("rgb(1 2 3)").isEmpty)
        precondition(color("cover.ogg").isEmpty)
        precondition(color("rgb(1,2,3," + String(repeating: "255,ignored,", count: 600) + " )")
                       == [1.0/255, 2.0/255, 3.0/255])

        func kind(_ key: String, _ value: String) -> String? {
            switch Rules.fallbackResourceSemantic(forKey: key, rawPath: value) {
            case .directory: return "directory"
            case let .file(fileType): return fileType ?? "file"
            case nil: return nil
            }
        }
        precondition(kind("themeColor", "files/author.png") == nil, "color key keeps precedence")
        precondition(kind("wallpaper", "255 35 95") == nil, "legacy triplet stays a color, not a path")
        precondition(kind("unspecified", "a.png") == nil, "file suffix alone does not invent a fallback property")
        precondition(kind("folder", "somefolder") == "directory")
        precondition(kind("folder", "0.1 0.2 0.3") == nil, "legacy triplet still wins over folder key")
        precondition(kind("unspecified", " files\\hero.PNG ") == "image")
        precondition(kind("customAudio", "sound.ogg") == "audio")
        precondition(kind("background", "sound.ogg") == "video")
        precondition(kind("video", "art.jpeg") == "image", "explicit suffix still wins over key hints")
        precondition(kind("background", "imageless") == nil)
        precondition(kind("background", "art/imageless") == "image")
        precondition(kind("unspecified", "audio/unknown.bin") == "file")
        print("web author property values passed")
    }
}
'''


class WebAuthorPropertyValueTests(unittest.TestCase):
    def test_legacy_color_fields_and_resource_precedence(self):
        compiler = shutil.which("swiftc")
        if compiler is None:
            self.skipTest("swiftc is unavailable")
        normalization = (WEB / "SteamWorkshopService+WebPropertyNormalizationSupport.swift").read_text()
        project = (WEB / "SteamWorkshopService+WebProjectSupport.swift").read_text()
        def span(source, first, after):
            start = source.index(first)
            return source[start:source.index(after, start)]
        controls = span(project, "    enum WebFallbackResourceSemantic", "\n}\n\nextension")
        colors = span(normalization, "    nonisolated static func parseWebColorComponents(",
                      "    private nonisolated static func normalizedWebDisplaySegments(")
        parser = normalization[normalization.index("    private nonisolated static func firstWebColorTriplet("):]
        with tempfile.TemporaryDirectory(prefix="mwx-web-author-values-") as directory:
            source = Path(directory) / "Probe.swift"
            executable = Path(directory) / "probe"
            source.write_text("import Foundation\nstruct SteamWorkshopService {\n" + controls + "\n" + colors + parser + CHECKS)
            result = subprocess.run([compiler, "-swift-version", "6", "-parse-as-library", str(source), "-o",
                                     str(executable)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([str(executable)], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("web author property values passed", result.stdout)
