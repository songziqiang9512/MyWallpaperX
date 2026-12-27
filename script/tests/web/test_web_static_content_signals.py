from __future__ import annotations

import os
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
    return ("import Foundation\n"
        "nonisolated struct SteamWorkshopWebPropertyDefinition { nonisolated enum Kind { case directory, file }; let kind: Kind; let directoryMode: String? }\n"
        "enum WebAuthorFileReader { struct Observation { let content: String; let isTruncated: Bool; let containsServiceWorker: Bool } }\n"
        + source_block(facts, "struct ResolvedWebStaticContentSummary")
        + "\nstruct SteamWorkshopService {\n" + source_block(graph, "nonisolated func resolvedWebStaticContentSummary(")
        + "\n" + source_block(helpers, "enum WebResourceReference")
        + "\n" + helpers[helpers.index("    private nonisolated static let localResourceReferencePattern"):]
        + "\n" + signals.replace("import Foundation\n", "", 1)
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
        let summary = service.resolvedWebStaticContentSummary(entryURL: page, rootURL: root,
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
            && !summary.hasFetchAllDirectoryProperty && !summary.hasOnDemandDirectoryProperty)
        let typed = summary.withDirectoryModes(definitions: [.init(kind: .directory, directoryMode: "FETCHALL"),
            .init(kind: .directory, directoryMode: "ondemand")])
        precondition(typed.hasFetchAllDirectoryProperty && typed.hasOnDemandDirectoryProperty
            && typed.externalDependencyHosts == summary.externalDependencyHosts,
            "project definitions add directory modes without changing author-file observations")
        let oneMode = typed.withDirectoryModes(definitions: [
            .init(kind: .file, directoryMode: "FETCHALL"), .init(kind: .directory, directoryMode: nil),
            .init(kind: .directory, directoryMode: "fetchall "), .init(kind: .directory, directoryMode: "OnDeMaNd"),
        ])
        precondition(!oneMode.hasFetchAllDirectoryProperty && oneMode.hasOnDemandDirectoryProperty
            && oneMode.remoteScriptDependencyHosts == summary.remoteScriptDependencyHosts
            && oneMode.referencesSchemeColorUserProperty && oneMode.hasTruncatedStaticAnalysis,
            "replace directory declaration facts without changing any file observations")
        precondition(oneMode.withDirectoryModes(definitions: []) == summary,
            "a new empty property table clears prior directory modes without replacing other metadata")
        let canonical = JSONEncoder()
        canonical.outputFormatting = [.sortedKeys]
        let encoded = try canonical.encode(typed)
        let decoded = try JSONDecoder().decode(ResolvedWebStaticContentSummary.self, from: encoded)
        let reencoded = try canonical.encode(decoded)
        precondition(reencoded == encoded, "preserve the analysis cache model")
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
                    var literals = SteamWorkshopService.WebSourceLiterals(lowered)
                    precondition(SteamWorkshopService.webContentReferencesSchemeColorUserProperty(lowered: &literals) == expectedColor, input)
                    _ = literals.contains("existing flag probe")
                    precondition(SteamWorkshopService.webContentReferencesSchemeColorUserProperty(lowered: &literals) == expectedColor, input)
                    precondition(SteamWorkshopService.webContentHasUncertainUserPropertyUsage(lowered: &literals) == expectedUncertain, input)
                }
            } }
        }
        // Check the actual author flags together: changing a literal match
        // must not change the WebGL OR/AND grouping or the Unicode fallback.
        let padding = String(repeating: "// nonmatching prefix with regular line breaks\r\n", count: 50)
        for (suffix, expectedGL, expectedFrame) in [
            ("getContext(\"webgl", false, false),
            ("texImage2D; createImageBitmap", false, false),
            ("getContext('webgl'); texImage2D", true, false),
            ("Texture.From(", true, false),
            ("<iframe>", false, false),
            ("contentWindow.document", false, false),
            ("contentWindow.document; createElement(`iframe", false, true)
        ] {
            for authoredPadding in [padding, padding + "\u{0301}", padding + "\u{0000}", "眼睛" + padding + "🌊"] {
                let source = authoredPadding + suffix
                let summary = service.resolvedWebStaticContentSummary(entryURL: page, rootURL: root,
                    read: { _, _ in .init(content: source, isTruncated: false, containsServiceWorker: false) },
                    exists: { _ in false }, observeReference: { _, _, _ in })
                precondition(summary.usesCustomSchemeSensitiveWebGL == expectedGL
                    && summary.usesIframeCrossFrameAccess == expectedFrame, authoredPadding.suffix(8) + suffix)
            }
        }
        // Compare both exact original regexes with the current same-file proof.
        // Foundation case-insensitivity matches a Unicode long "s"; the
        // byte-literal rejection is deliberately unavailable in that arm.
        let schemeColor = [#"\.\s*schemecolor\b"#, #"\[\s*['"]schemecolor['"]\s*\]"#]
            .map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
        for length in [503, 504, 510, 511, 512, 513, 1024, 4096] {
            for before in ["", "\r\n", "\u{0000}", "图", "\u{0301}"] {
                for tail in ["none", ".schemeColor", ".ſchemecolor", ".schemecolors", ".schemecoloré",
                    #"["schemecolor"]"#, "[\t'schemecolor'\r\n]", "\u{FEFF}.schemecoLor"] {
                    let text = (String(repeating: "#", count: length) + before + tail).lowercased()
                    let original = schemeColor.contains {
                        $0.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
                    }
                    var literals = SteamWorkshopService.WebSourceLiterals(text)
                    _ = literals.contains("existing flag probe")
                    precondition(SteamWorkshopService.webContentReferencesSchemeColorUserProperty(lowered: &literals)
                        == original, tail)
                }
            }
        }
        for target in ["applyuserproperties", "APPLYUSERPROPERTIES", "applyuserpropertie\u{017F}", "applyuserpropertie"] {
            for length in [504, 511, 512, 513, 1023, 1024, 1025, 4096] {
                let prefix = String(repeating: "#", count: length)
                let before = (prefix + target + " properties[active]").lowercased()
                var literals = SteamWorkshopService.WebSourceLiterals(before)
                let original = before.contains("applyuserproperties")
                precondition(SteamWorkshopService.webContentHasUncertainUserPropertyUsage(lowered: &literals) == original)
            }
        }
        print("author-graph-receipt-pass")
    }
}
'''


def actual_author_reader_sources() -> tuple[str, str, str]:
    author = (WEB / "SteamWorkshopService+WebAuthorInput.swift").read_text()
    metadata = (WEB / "SteamWorkshopService+WebRuntimeCacheMetadata.swift").read_text()
    revision = source_block(metadata, "nonisolated struct WebAuthorFileRevision")
    platform_import = "Darwin" if os.uname().sysname == "Darwin" else "Glibc"
    if platform_import == "Glibc":
        revision = (revision.replace("device = value.st_dev", "device = Int32(truncatingIfNeeded: value.st_dev)")
                    .replace("mode = value.st_mode", "mode = UInt16(truncatingIfNeeded: value.st_mode)")
                    .replace("inode = value.st_ino", "inode = UInt64(value.st_ino)")
                    .replace("size = value.st_size", "size = Int64(value.st_size)")
                    .replace("st_mtimespec", "st_mtim").replace("st_ctimespec", "st_ctim"))
    reader = (
        "nonisolated final class WebAuthorFileReader {\n" + source_block(author, "struct Observation")
        + "\nprivate var revisions: [URL: WebAuthorFileRevision] = [:]\nprivate(set) var unstable = false\n"
        + "\n".join(source_block(author, fragment) for fragment in (
            "private func key(", "private func observe(", "func summaryDependencyExists(",
            "private func openRegular(", "func summary("))
        + "\n}\n"
    )
    return platform_import, reader, revision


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
                "-default-isolation", "MainActor", "-parse-as-library",
                os.environ.get("MWX_WEB_COLD_SWIFT_OPT", "-Onone"), str(harness),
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

            for marker in markers {
                let raw = Array(marker.utf8)
                let separator = raw.firstIndex(of: 46)!
                for prefix in 0..<64 {
                    // Cover each packed boundary, final possible start, and a
                    // nonzero-index Data view of the same exact bytes.
                    for suffix in 0..<4 {
                        let sample = Data(repeating: 0x2E, count: prefix)
                            + Data(raw) + Data(repeating: 0xE2, count: suffix)
                        let slice = (Data([255, 0, 255]) + sample).dropFirst(3)
                        expect(WebStaticFileSignalScanner.containsServiceWorkerRegistration(data: sample)
                            && WebStaticFileSignalScanner.containsServiceWorkerRegistration(data: slice),
                            "exact marker at byte \(prefix) / suffix \(suffix)")
                    }
                    for index in raw.indices {
                        var changed = raw
                        changed[index] = index == separator ? 0x0E : 0xFF
                        let sample = Data(repeating: 46, count: prefix) + Data(changed)
                        expect(!WebStaticFileSignalScanner.containsServiceWorkerRegistration(data: sample),
                               "false candidate at byte \(prefix) / marker cell \(index)")
                    }
                }
            }
            let ordinaryPunctuation = Data(String(repeating: "render.reread;n.rerun;x.serviceWorkers;t.register;", count: 512).utf8)
            expect(!WebStaticFileSignalScanner.containsServiceWorkerRegistration(data: ordinaryPunctuation),
                   "candidate filtering never supplies a compatibility classification on its own")
            print("Web static content signal tests passed")
            '''
        )

        with tempfile.TemporaryDirectory(prefix="mwx-web-static-signals-") as directory:
            temporary = Path(directory)
            harness_path = temporary / "main.swift"
            binary_path = temporary / "WebStaticContentSignalTests"
            harness_path.write_text(harness, encoding="utf-8")
            subprocess.run(
                [swiftc, os.environ.get("MWX_WEB_COLD_SWIFT_OPT", "-Onone"),
                 str(SIGNAL_SOURCE), str(harness_path), "-o", str(binary_path)],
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


    def test_live_author_file_graph_samples_middle_and_missing_dependencies(self):
        compiler = shutil.which("swiftc")
        if compiler is None:
            self.skipTest("swiftc is unavailable")
        platform_import, reader, revision = actual_author_reader_sources()
        graph = graph_source()
        stub = source_block(graph, "enum WebAuthorFileReader")
        product = "import " + platform_import + "\n" + graph.replace(stub, reader + revision)
        harness = r"""
import Foundation
@main enum AuthorGraph {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let html = root.appendingPathComponent("index.html")
        let bundle = root.appendingPathComponent("bundle.js")
        let other = root.appendingPathComponent("late.js")
        let inaccessible = root.appendingPathComponent("missing.js")
        let page = "<script src='bundle.js'></script><script src='bundle.js?v=2'></script><script src='late.js'></script><script src='missing.js'></script>"
        try Data(page.utf8).write(to: html)
        var bytes = Data(repeating: 32, count: 180_000)
        let worker = Data("Navigator.ServiceWorker".utf8), center = bytes.count / 2
        bytes.replaceSubrange(center..<(center + worker.count), with: worker)
        try bytes.write(to: bundle)
        try Data("load('https://cdn.example/a.js');".utf8).write(to: other)

        let reader = WebAuthorFileReader()
        var visited: [String] = []
        var wholeDemand: [Bool] = []
        var references: [String] = []
        var availability: [String] = []
        let summary = SteamWorkshopService().resolvedWebStaticContentSummary(entryURL: html, rootURL: root,
            read: { url, needsWholeFile in
                visited.append(url.lastPathComponent)
                wholeDemand.append(needsWholeFile)
                return reader.summary(url, needsWholeFileServiceWorkerSignal: needsWholeFile)
            }, exists: { url in
                availability.append(url.lastPathComponent)
                return reader.summaryDependencyExists(url)
            }, observeReference: { path, _, resolved in
                references.append(path)
                precondition(resolved?.deletingLastPathComponent() == root)
            })
        precondition(!reader.unstable && !FileManager.default.fileExists(atPath: inaccessible.path))
        precondition(visited == ["index.html", "bundle.js", "late.js"] && wholeDemand == [true, true, false])
        precondition(references == ["bundle.js", "bundle.js?v=2", "late.js", "missing.js"])
        precondition(availability == ["bundle.js", "bundle.js", "late.js", "missing.js"])
        precondition(summary.usesServiceWorkerRegistration && summary.hasTruncatedStaticAnalysis
                     && summary.hasUncertainUserPropertyUsage && !summary.hasFetchAllDirectoryProperty
                     && summary.externalDependencyHosts == ["cdn.example"])
        let typed = summary.withDirectoryModes(definitions: [.init(kind: .directory, directoryMode: "fetchall")])
        precondition(typed.hasFetchAllDirectoryProperty && typed.externalDependencyHosts == summary.externalDependencyHosts)
        print("actual-author-capture-pass")
    }
}
"""
        with tempfile.TemporaryDirectory(prefix="mwx-web-author-graph-") as raw:
            directory = Path(raw)
            sources = directory / "Production.swift"
            entry = directory / "AuthorGraph.swift"
            sources.write_text(product)
            entry.write_text(harness)
            binary = directory / "check"
            result = subprocess.run([compiler, "-swift-version", "6", "-strict-concurrency=complete",
                "-default-isolation", "MainActor", "-parse-as-library",
                os.environ.get("MWX_WEB_COLD_SWIFT_OPT", "-Onone"), str(sources), str(entry),
                str(SIGNAL_SOURCE), "-o", str(binary)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(binary), str(directory)], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("actual-author-capture-pass", result.stdout)

    def test_author_reader_preserves_sample_and_only_looks_for_unresolved_middle_signal(self):
        compiler = shutil.which("swiftc")
        if compiler is None:
            self.skipTest("swiftc is unavailable")
        platform_import, reader, revision = actual_author_reader_sources()
        signals = (WEB / "SteamWorkshopService+WebValidationContentSignals.swift").read_text()
        samples = (
            "struct SteamWorkshopService {\n    nonisolated static let webStaticAnalysisMaximumFileBytes = 128 * 1024\n"
            + "\n".join(source_block(signals, fragment) for fragment in (
                "nonisolated static func webStaticAnalysisContent(data:",
                "nonisolated static func webTruncatedStaticAnalysisContent("))
            + "\n}\n"
        )
        harness = r"""
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let file = root.appendingPathComponent("authored.js")
let maximum = SteamWorkshopService.webStaticAnalysisMaximumFileBytes
let cap = 1024 * 1024
let sizes = [0, 1, 65535, maximum - 1, maximum, maximum + 1, 139810, 390041, cap - 1, cap, cap + 1, cap * 3]
for size in sizes {
    for style in 0..<4 {
        var data = Data(repeating: 0x61, count: size)
        if style == 1, size > 0 { data[data.startIndex] = 0xFF }
        if style == 2, size > 23 {
            let offset = size / 2 - 9
            data.replaceSubrange(offset..<(offset + 22), with: "ServiceWorker.Register".utf8)
        }
        if style == 3, size > 23 {
            data.replaceSubrange((size - 23)..<size, with: "navigator.serviceWorker".utf8)
        }
        try data.write(to: file, options: .atomic)
        let expected = SteamWorkshopService.webStaticAnalysisContent(data: data)
        for demand in [false, true] {
            let reader = WebAuthorFileReader()
            let actual = reader.summary(file, needsWholeFileServiceWorkerSignal: demand)
            precondition(actual.map { Data($0.content.utf8) } == expected.map { Data($0.content.utf8) })
            precondition(actual?.isTruncated == expected?.isTruncated && !reader.unstable)
            if let actual {
                precondition(actual.containsServiceWorker == (
                    demand && size > maximum && size <= cap &&
                    WebStaticFileSignalScanner.containsServiceWorkerRegistration(data: data)
                ), "whole-file signal demand \(demand) for \(size) bytes")
            }
        }
    }
}
try FileManager.default.removeItem(at: file)
precondition(WebAuthorFileReader().summary(file, needsWholeFileServiceWorkerSignal: false) == nil)
print("real-author-reader-pass")
"""
        with tempfile.TemporaryDirectory(prefix="mwx-web-author-sample-") as raw:
            folder = Path(raw)
            source = folder / "main.swift"
            source.write_text("import Foundation\nimport " + platform_import + "\n" + harness + "\n"
                              + revision + "\n" + reader + samples, encoding="utf-8")
            binary = folder / "probe"
            result = subprocess.run([compiler, "-swift-version", "6", "-strict-concurrency=complete",
                "-default-isolation", "MainActor", os.environ.get("MWX_WEB_COLD_SWIFT_OPT", "-Onone"),
                str(source), str(SIGNAL_SOURCE), "-o", str(binary)], capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(binary), str(folder)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("real-author-reader-pass", result.stdout)


if __name__ == "__main__":
    unittest.main()
