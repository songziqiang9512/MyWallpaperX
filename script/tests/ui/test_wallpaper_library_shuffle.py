"""Portable exact Shuffle command, actual query projection and controlled playback output."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration
from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS

ROOT = Path(__file__).resolve().parents[3]


class WallpaperLibraryShuffleTests(unittest.TestCase):
    def test_keeps_original_eligibility_and_uniform_position_weights(self):
        compiler = os.environ.get("SWIFTC") or shutil.which("swiftc")
        if not compiler:
            self.skipTest("Requires Swift 6.2 or later")
        source = ROOT / "MyWallpaperX/App/Library/WallpaperLibraryCommands.swift"
        fixture = ROOT / "script/tests/fixtures/ui/WallpaperLibraryShuffleChecks.swift"
        product = [ROOT / "MyWallpaperX" / file for file in (
            "Models/WallpaperReference.swift", "Models/WallpaperContent.swift", "Models/WallpaperLibraryPage.swift",
            "Core/LibraryCollections/WallpaperLibraryQuery.swift")]
        identities = {path: hashlib.sha256(path.read_bytes()).hexdigest() for path in [source, fixture, *product]}
        # The verifier's parent-shaped comparator deliberately retains the
        # previous two-phase *business* pool and one uniform index choice.
        predecessor = """
    func playDisplayed(random: Bool = false) {
        let items = workspace.presentation.queryResult.items
        func firstPlayable() -> Int? { items.indices.first { items[$0].capabilities.contains(.play) } }
        let chosen: Int?
        if random {
            let currentID = manager.libraryPlaybackSequence.committed?.reference
            let pendingID = manager.libraryPlaybackSequence.pending?.proposal.entry.reference
            let aliases = try? WallpaperLibraryQuery.canonicalReferences(Set([currentID, pendingID].compactMap { $0 }),
                relationships: workspace.relationships)
            let current = currentID.map { aliases?[$0] ?? $0 }
            let pending = pendingID.map { aliases?[$0] ?? $0 }
            let alternatives = items.indices.filter {
                items[$0].capabilities.contains(.play) && items[$0].reference != current
            }
            let fresh = pending == nil ? alternatives : alternatives.filter { items[$0].reference != pending }
            chosen = (fresh.isEmpty ? alternatives : fresh).randomElement() ?? firstPlayable()
        } else { chosen = firstPlayable() }
        guard let chosen else { return }
        if random { manager.setRandomPlaybackEnabled(true) }
        workspace.play(items[chosen].reference)
    }
"""
        code = source.read_text()
        operations = "\n".join(declaration(code, sig) for sig in (
            "    func playDisplayed(", "    nonisolated static func randomDisplayedIndex("))
        with tempfile.TemporaryDirectory(prefix="mwx-header-shuffle-") as folder:
            work = Path(folder)
            main = work / "Checks.swift"
            main.write_text(fixture.read_text().replace("// CURRENT", operations).replace("// PARENT", predecessor))
            files = [main]
            for path in product:
                copy = work / path.name
                shutil.copyfile(path, copy)
                files.append(copy)
            for mode in ("-Onone", "-O"):
                with self.subTest(mode=mode):
                    binary = work / "checks"
                    build = subprocess.run([compiler, mode, "-j1", *SWIFT_ISOLATION_FLAGS, "-warnings-as-errors",
                        "-parse-as-library", *map(str, files), "-module-cache-path", str(work / "modules"),
                        "-o", str(binary)], capture_output=True, text=True, timeout=150)
                    self.assertEqual(build.returncode, 0, build.stderr)
                    result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    observed = json.loads(result.stdout)
                    self.assertEqual(len(observed), 10)
                    self.assertTrue(all(observed.values()), observed)
                    print(mode, observed)
        self.assertEqual(identities, {path: hashlib.sha256(path.read_bytes()).hexdigest() for path in identities})


if __name__ == "__main__":
    unittest.main()
