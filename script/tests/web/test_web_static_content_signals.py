from __future__ import annotations

import shutil
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

from script.tests.web.test_web_compat_parity import source_block


ROOT = Path(__file__).resolve().parents[3]
SIGNAL_SOURCE = ROOT / "MyWallpaperX/Modules/SteamWorkshop/Web/Core/WebStaticFileSignalScanner.swift"


WEB = SIGNAL_SOURCE.parent


def graph_source() -> str:
    def read(name: str) -> str:
        return (WEB / name).read_text()

    facts = read("SteamWorkshopWebResolvedRuntimeModelTypes.swift")
    signals = read("SteamWorkshopService+WebValidationContentSignals.swift")
    graph = read("SteamWorkshopWebResolvedRuntimeDiagnostics.swift")
    helpers = read("SteamWorkshopService+WebProjectSupport.swift")
    # Reuse real summary, resolver and regex helpers; stub only the unrelated
    # record and authored definition carriers.
    return ("import Foundation\nstruct SteamWorkshopDownloadRecord {}\n"
        "nonisolated struct SteamWorkshopWebPropertyDefinition { nonisolated enum Kind { case directory }; let kind: Kind; let directoryMode: String? }\n"
        "enum WebAuthorFileReader { struct Observation { let content: String; let isTruncated: Bool; let containsServiceWorker: Bool } }\n"
        + source_block(facts, "struct ResolvedWebStaticContentSummary")
        + "\nstruct SteamWorkshopService {\n" + source_block(graph, "nonisolated func resolvedWebStaticContentSummary(")
        + "\n" + source_block(helpers, "enum WebResourceReference")
        + "\n" + helpers[helpers.index("    private nonisolated static let localResourceReferencePattern"):]
        + "\n" + signals.replace("import Foundation\n", "", 1)
             .replace(source_block(signals, "nonisolated static func webDisplayConditionRequiresFallback("), "")
    )

GRAPH_HARNESS = r'''
import Foundation

@main struct GraphCheck {
    static func main() async throws {
        let service = SteamWorkshopService()
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
        let page = root.appendingPathComponent("index.html"), script = root.appendingPathComponent("a.js")
        let style = root.appendingPathComponent("b.css"), missed = root.appendingPathComponent("miss.js")
        let contents = """
        😀<SCRIPT src='a.js'></script><link href='b.css'>
        <script src='miss.js?q=1'></script>
        fetch('https://CDN.example.test/a.MJS'); fetch('http://127.0.0.1/data.json');
        navigator.serviceWorker.register('worker'); WebAssembly.instantiateStreaming(fetch('shader.wasm'));
        wallpaperPropertyListener.applyUserProperties = function(properties) { if (properties [active]) {} };
        """
        let data: [URL: String] = [page: contents + String(repeating: "<script src='a.js?dup=1'></script>", count: 300),
                                  script: "let x = values.SchemeColor; /* src='index.html' */",
                                  style: "body:hover{ background:url('textures/clip.webm'); }"]
        let before = Set([page, script, style])
        var seen: [String] = [], checked: [String] = [], observed: [String] = []
        var wholeFileSignalDemand: [Bool] = []
        let summary = service.resolvedWebStaticContentSummary(for: .init(), entryURL: page, rootURL: root,
            propertyDefinitions: [.init(kind: .directory, directoryMode: "FETCHALL"), .init(kind:.directory, directoryMode:"ondemand")],
            read: { url, needsWholeFileServiceWorkerSignal in
                wholeFileSignalDemand.append(needsWholeFileServiceWorkerSignal)
                seen.append(url.lastPathComponent)
                return data[url].map { .init(content: $0, isTruncated: url == script, containsServiceWorker: false) }
            },
            exists: { url in checked.append(url.lastPathComponent); return before.contains(url) },
            observeReference: { path, source, url in
                observed.append("\(source.lastPathComponent):\(path):\(url?.lastPathComponent ?? "nil")")
            })
        precondition(seen == ["index.html", "a.js", "b.css"] && checked.count == 304)
        precondition(wholeFileSignalDemand == [true, false, false], "service-worker signal is resolved once without pruning any reads")
        precondition(checked.filter { $0 == "a.js" }.count == 301 && checked.contains(missed.lastPathComponent))
        precondition(observed.count == checked.count && observed.first == "index.html:a.js:a.js")
        precondition(summary.referencesSchemeColorUserProperty && summary.hasUncertainUserPropertyUsage
            && summary.usesWebMResource && summary.usesHoverOnlyInteraction && summary.usesServiceWorkerRegistration
            && summary.usesWASMStreaming && summary.hasTruncatedStaticAnalysis
            && summary.hasFetchAllDirectoryProperty && summary.hasOnDemandDirectoryProperty)
        precondition(summary.externalDependencyHosts == ["127.0.0.1", "cdn.example.test"]
            && summary.localhostDependencyHosts == ["127.0.0.1"]
            && summary.remoteScriptDependencyHosts == ["cdn.example.test"])
        let names = ["bundle.js", "assets/upper-case/Module.JS", "assets/other.webp",
                     ".js", "..js", "nested/.JS", "assets/file.js/", "preview.png",
                     "assets/场景图.BIN", "assets/设计 脚本.Css", "song%20name.js",
                     "notes-before#tag.htM", "source.jsx", "含有符号/样式.scss", "../nested/index.HTML"]
        for name in names {
            let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
            precondition(SteamWorkshopService.shouldScanWebDependencyFile(named: name) ==
                ["html", "htm", "css", "js", "json"].contains(ext), "dependency extension: \(name)")
        }
        let supplied: [(String,Bool,Bool)] = [
            ("emoji📷.schemecolor",true,false),
            ("['schemecolor']",true,false),
            ("applyuserproperties = p => properties[I]",false,true),
            ("applyuserproperties = p => {...object.keys(properties)}",false,true),
            ("x [\"schemecolor\"] rest applyuserproperties for (let x in properties) {}",true,true),
            ("other.schemecolored",false,false),
            ("p.schemecoloré",false,false),
            ("\u{FEFF}applyuserproperties = () => 0\r\n x.\tSCHEMECOLOR",true,false)
        ]
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask {
                for (input,expectedColor,expectedUncertain) in supplied {
                    let lowered = input.lowercased()
                    precondition(SteamWorkshopService.webContentReferencesSchemeColorUserProperty(lowered: lowered) == expectedColor, input)
                    precondition(SteamWorkshopService.webContentHasUncertainUserPropertyUsage(lowered: lowered) == expectedUncertain, input)
                }
            } }
        }
        print("author-graph-receipt-pass")
    }
}
'''


class WebStaticContentSignalTests(unittest.TestCase):
    def test_author_summary_keeps_each_reference_but_reads_each_dependency_once(self):
        compiler = shutil.which("swiftc")
        if compiler is None:
            self.skipTest("swiftc is unavailable")
        with tempfile.TemporaryDirectory(prefix="mwx-web-graph-") as raw:
            folder = Path(raw)
            harness = folder / "Graph.swift"
            sources = folder / "Production.swift"
            harness.write_text(GRAPH_HARNESS, encoding="utf-8")
            sources.write_text(graph_source(), encoding="utf-8")
            executable = folder / "graph"
            built = subprocess.run([compiler, "-swift-version", "6", "-strict-concurrency=complete",
                "-default-isolation", "MainActor", "-parse-as-library", str(harness),
                str(sources), str(SIGNAL_SOURCE), "-o", str(executable)],
                capture_output=True, text=True, timeout=90)
            self.assertEqual(built.returncode, 0, built.stderr)
            result = subprocess.run([str(executable)], cwd=folder, capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("author-graph-receipt-pass", result.stdout)

    def test_truncated_files_receive_bounded_service_worker_scan(self) -> None:
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            self.skipTest("swiftc is unavailable")

        harness = textwrap.dedent(
            r'''
            import Foundation

            func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
                guard condition() else {
                    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
                    exit(1)
                }
            }

            let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            let middle = root.appendingPathComponent("middle.js")
            let boundary = root.appendingPathComponent("boundary.js")
            let negative = root.appendingPathComponent("negative.js")
            let oversized = root.appendingPathComponent("oversized.js")

            var middleData = Data(repeating: 97, count: 300_000)
            middleData.replaceSubrange(218_000..<(218_000 + 23), with: Data("navigator.serviceWorker".utf8))
            try middleData.write(to: middle)

            var boundaryData = Data(repeating: 98, count: 300_000)
            let boundaryOffset = 65_530
            boundaryData.replaceSubrange(
                boundaryOffset..<(boundaryOffset + 22),
                with: Data("ServiceWorker.Register".utf8)
            )
            try boundaryData.write(to: boundary)
            try Data(repeating: 99, count: 300_000).write(to: negative)
            var oversizedData = Data(repeating: 100, count: 1024 * 1024 + 1)
            oversizedData.replaceSubrange(218_000..<(218_000 + 23), with: Data("navigator.serviceWorker".utf8))
            try oversizedData.write(to: oversized)

            expect(
                WebStaticFileSignalScanner.containsServiceWorkerRegistration(in: middle),
                "streaming scan should find a middle-of-file navigator signal"
            )
            expect(
                WebStaticFileSignalScanner.containsServiceWorkerRegistration(in: boundary),
                "streaming scan should match case-insensitively across chunk boundaries"
            )
            expect(
                WebStaticFileSignalScanner.containsServiceWorkerRegistration(in: negative) == false,
                "unrelated large files must remain negative"
            )
            expect(
                WebStaticFileSignalScanner.containsServiceWorkerRegistration(in: oversized) == false,
                "generated files above the scan budget must not delay cold startup"
            )
            let markers = ["serviceWORKER.Register", "NAVIgator.ServiceWORKER"]
            for marker in markers {
                for delta in -marker.utf8.count...2 {
                    let start = 65_536 + delta
                    var input = Data(repeating: 0xFF, count: 65_536 * 2)
                    input.replaceSubrange(start..<(start + marker.utf8.count), with: marker.utf8)
                    try input.write(to: boundary)
                    expect(WebStaticFileSignalScanner.containsServiceWorkerRegistration(in: boundary),
                           "file marker across boundary: \(marker) @ \(delta)")
                    expect(WebStaticFileSignalScanner.containsServiceWorkerRegistration(data: input),
                           "buffer marker across boundary: \(marker) @ \(delta)")
                }
                expect(WebStaticFileSignalScanner.containsServiceWorkerRegistration(data: Data(marker.utf8)),
                       "last legal start stays visible")
                expect(!WebStaticFileSignalScanner.containsServiceWorkerRegistration(data: Data(marker.utf8.dropLast())),
                       "partial marker is not affirmative")
            }
            let ending = markers[0].utf8
            var fixture = Data(repeating: 0xFF, count: 1024 * 1024)
            fixture.replaceSubrange((fixture.count - ending.count)..<fixture.count, with: ending)
            expect(WebStaticFileSignalScanner.containsServiceWorkerRegistration(data: fixture), "inclusive cap")
            fixture.append(0)
            expect(!WebStaticFileSignalScanner.containsServiceWorkerRegistration(data: fixture), "hard scan cap")
            expect(!WebStaticFileSignalScanner.containsServiceWorkerRegistration(
                       data: Data("serviceworker,register navigator-serviceworker".utf8)),
                   "ASCII fold must not normalize punctuation")
            print("Web static content signal tests passed")
            '''
        )

        with tempfile.TemporaryDirectory(prefix="mwx-web-static-signals-") as directory:
            temporary = Path(directory)
            harness_path = temporary / "main.swift"
            binary_path = temporary / "WebStaticContentSignalTests"
            harness_path.write_text(harness, encoding="utf-8")
            subprocess.run(
                [swiftc, str(SIGNAL_SOURCE), str(harness_path), "-o", str(binary_path)],
                cwd=ROOT,
                check=True,
            )
            completed = subprocess.run(
                [str(binary_path), str(temporary)],
                cwd=ROOT,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertIn("tests passed", completed.stdout)


if __name__ == "__main__":
    unittest.main()
