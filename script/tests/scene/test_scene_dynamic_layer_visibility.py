#!/usr/bin/env python3

"""Frame visibility consumes committed Boolean values and parent propagation."""

from __future__ import annotations

import json
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
SOURCES = [
    ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneDynamicSnapshot.swift",
    ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Rendering/Geometry/SceneLayerVisibility.swift",
]

HARNESS = r'''
import Foundation

struct SceneLayerDisplayScriptOwnership {
    let visible: Bool
    let alpha: Bool
    var isEmpty: Bool { !visible && !alpha }
    var fields: [String] { [] }
}

struct SceneRenderDescriptor {
    struct Layer {
        let id: Int
        let visible: Bool?
        let parentID: Int?
        let displayScriptOwnership: SceneLayerDisplayScriptOwnership?
    }
    let layers: [Layer]
}

private let root = SceneDynamicTarget.layer(layerID: 1, field: .visibility)
private let child = SceneDynamicTarget.layer(layerID: 2, field: .visibility)
private let owned = SceneDynamicTarget.layer(layerID: 4, field: .visibility)
private let alphaOwned = SceneDynamicTarget.layer(layerID: 6, field: .visibility)
private let sideEffect = SceneDynamicTarget.layer(layerID: 3, field: .visibility)
private let authoredHidden = SceneDynamicTarget.layer(layerID: 5, field: .visibility)
private let definitions = [
    SceneDynamicTargetDefinition(target: root, valueType: .bool, authoredValue: .bool(false)),
    SceneDynamicTargetDefinition(target: child, valueType: .bool, authoredValue: .bool(true)),
    SceneDynamicTargetDefinition(target: owned, valueType: .bool, authoredValue: .bool(true)),
    SceneDynamicTargetDefinition(
        target: alphaOwned, valueType: .bool, authoredValue: .bool(true)
    ),
    SceneDynamicTargetDefinition(
        target: sideEffect, valueType: .bool, authoredValue: .bool(true)
    ),
    SceneDynamicTargetDefinition(
        target: authoredHidden, valueType: .bool, authoredValue: .bool(false)
    ),
]
private let descriptor = SceneRenderDescriptor(layers: [
    .init(
        id: 1,
        visible: false,
        parentID: nil,
        displayScriptOwnership: .init(visible: true, alpha: false)
    ),
    .init(
        id: 2,
        visible: true,
        parentID: 1,
        displayScriptOwnership: .init(visible: true, alpha: false)
    ),
    .init(id: 3, visible: true, parentID: nil, displayScriptOwnership: nil),
    .init(
        id: 4,
        visible: true,
        parentID: nil,
        displayScriptOwnership: .init(visible: true, alpha: false)
    ),
    .init(id: 5, visible: false, parentID: nil, displayScriptOwnership: nil),
    .init(
        id: 6,
        visible: true,
        parentID: nil,
        displayScriptOwnership: .init(visible: true, alpha: true)
    ),
])

private func visible(
    _ values: [SceneDynamicTarget: SceneDynamicValue],
    userValues: [SceneDynamicTarget: SceneDynamicValue] = [:]
) -> [Int] {
    let snapshot = SceneDynamicSnapshotResolver().resolve(
        frameIndex: 1,
        generation: 1,
        definitions: definitions,
        userValues: userValues,
        sceneScriptValues: values
    ).snapshot
    return SceneLayerVisibility.visibleLayerIDs(
        in: descriptor,
        snapshot: snapshot
    ).sorted()
}

private func visibleWithPreparedIndex(
    _ values: [SceneDynamicTarget: SceneDynamicValue],
    userValues: [SceneDynamicTarget: SceneDynamicValue] = [:]
) -> [Int] {
    let snapshot = SceneDynamicSnapshotResolver().resolve(
        frameIndex: 1,
        generation: 1,
        definitions: definitions,
        userValues: userValues,
        sceneScriptValues: values
    ).snapshot
    let layersByID = Dictionary(uniqueKeysWithValues: descriptor.layers.map {
        ($0.id, $0)
    })
    return SceneLayerVisibility.visibleLayerIDs(
        in: descriptor,
        layersByID: layersByID,
        snapshot: snapshot
    ).sorted()
}

private func sourceAuthority(
    layerID: Int,
    _ values: [SceneDynamicTarget: SceneDynamicValue],
    userValues: [SceneDynamicTarget: SceneDynamicValue] = [:]
) -> Bool {
    let snapshot = SceneDynamicSnapshotResolver().resolve(
        frameIndex: 1,
        generation: 1,
        definitions: definitions,
        userValues: userValues,
        sceneScriptValues: values
    ).snapshot
    let layer = descriptor.layers.first { $0.id == layerID }!
    return SceneLayerVisibility.hasCurrentSourceDisplayAuthority(
        for: layer,
        snapshot: snapshot
    )
}

private func candidateVisibility(
    _ layerID: Int,
    _ values: [SceneDynamicTarget: SceneDynamicValue]
) -> Bool {
    let snapshot = SceneDynamicSnapshotResolver().resolve(
        frameIndex: 1,
        generation: 1,
        definitions: definitions,
        userValues: [:],
        sceneScriptValues: values
    ).snapshot
    let layersByID = Dictionary(uniqueKeysWithValues: descriptor.layers.map { ($0.id, $0) })
    return SceneLayerVisibility.isEffectivelyVisible(
        layerID: layerID,
        in: descriptor,
        layersByID: layersByID,
        snapshot: snapshot
    )
}

private func hierarchyVisibility() -> [String: [Int]] {
    typealias Layer = SceneRenderDescriptor.Layer
    let authoredRoot = Layer(id: 1, visible: false, parentID: nil,
        displayScriptOwnership: .init(visible: true, alpha: false))
    let child = Layer(id: 2, visible: true, parentID: 1, displayScriptOwnership: nil)
    let deep = Layer(id: 3, visible: nil, parentID: 2, displayScriptOwnership: nil)
    let missing = Layer(id: 4, visible: true, parentID: 999, displayScriptOwnership: nil)
    let cycle = [
        Layer(id: 10, visible: true, parentID: 11, displayScriptOwnership: nil),
        Layer(id: 11, visible: true, parentID: 10, displayScriptOwnership: nil),
        Layer(id: 12, visible: true, parentID: 10, displayScriptOwnership: nil),
        Layer(id: 13, visible: true, parentID: 13, displayScriptOwnership: nil)
    ]
    let firstScreen = SceneRenderDescriptor(layers: [deep] + cycle + [missing, child, authoredRoot])
    // A second prepared Surface index shares the frame snapshot and numeric
    // IDs, but its descriptor has a different display-authority boundary.
    let alphaRoot = Layer(id: 1, visible: true, parentID: nil,
        displayScriptOwnership: .init(visible: true, alpha: true))
    let peer = Layer(id: 9, visible: true, parentID: nil, displayScriptOwnership: nil)
    let secondScreen = SceneRenderDescriptor(layers: [child, alphaRoot, peer])
    let firstIndex = Dictionary(uniqueKeysWithValues: firstScreen.layers.map { ($0.id, $0) })
    let secondIndex = Dictionary(uniqueKeysWithValues: secondScreen.layers.map { ($0.id, $0) })
    func snapshot(_ i: UInt64, _ shown: Bool) -> SceneDynamicSnapshot {
        SceneDynamicSnapshotResolver().resolve(
            frameIndex: i, generation: i, definitions: definitions,
            sceneScriptValues: [root: .bool(shown)]
        ).snapshot
    }
    let shown = snapshot(7, true), hidden = snapshot(8, false)
    return [
        "launch": SceneLayerVisibility.visibleLayerIDs(in: firstScreen).sorted(),
        "firstShown": SceneLayerVisibility.visibleLayerIDs(
            in: firstScreen, layersByID: firstIndex, snapshot: shown).sorted(),
        "secondShown": SceneLayerVisibility.visibleLayerIDs(
            in: secondScreen, layersByID: secondIndex, snapshot: shown).sorted(),
        "firstHidden": SceneLayerVisibility.visibleLayerIDs(
            in: firstScreen, layersByID: firstIndex, snapshot: hidden).sorted(),
        "secondHidden": SceneLayerVisibility.visibleLayerIDs(
            in: secondScreen, layersByID: secondIndex, snapshot: hidden).sorted(),
        "firstShownAgain": SceneLayerVisibility.visibleLayerIDs(
            in: firstScreen, layersByID: firstIndex, snapshot: shown).sorted()
    ]
}

private func singleLayerChains() -> [String: [Bool]] {
    typealias Layer = SceneRenderDescriptor.Layer
    func make(parent: (_ id: Int) -> Int?, hidden: Int? = nil) -> [Int: Layer] {
        Dictionary(uniqueKeysWithValues: (1...73).map { id in
            (id, Layer(id: id, visible: id != hidden, parentID: parent(id), displayScriptOwnership: nil))
        })
    }
    let full = make { $0 > 1 ? $0 - 1 : nil }
    let missing = make { $0 > 1 ? $0 - 1 : 999 }
    let cycle = make { $0 > 1 ? $0 - 1 : 28 }
    let loop = make { $0 == 1 ? 1 : nil }
    let hidden = make(parent: { $0 > 1 ? $0 - 1 : nil }, hidden: 16)
    let sharedSnapshot = SceneDynamicSnapshot.empty(frameIndex: 42, generation: 20)
    // Physically constructed production indices map each layer's actual id;
    // if a caller passes a mismatched key, retain the public row rule exactly.
    var mismatch = full
    mismatch[100] = .init(id: 1, visible: true, parentID: 20, displayScriptOwnership: nil)
    mismatch[101] = .init(id: 76, visible: true, parentID: 100, displayScriptOwnership: nil)
    mismatch[102] = .init(id: 73, visible: true, parentID: nil, displayScriptOwnership: nil)
    var lateMismatch = full
    lateMismatch[1] = .init(id: 33, visible: true, parentID: 102, displayScriptOwnership: nil)
    lateMismatch[102] = mismatch[102]
    let dynamicFalse = SceneDynamicSnapshotResolver().resolve(
        frameIndex: 43, generation: 21, definitions: definitions,
        sceneScriptValues: [root: .bool(false)]).snapshot
    let nonBooleanRoot = SceneDynamicSnapshotResolver().resolve(
        frameIndex: 44, generation: 22,
        definitions: [.init(target: root, valueType: .scalar, authoredValue: .scalar(0))],
        sceneScriptValues: [root: .scalar(0)]).snapshot
    func query(_ table: [Int: Layer], _ ids: [Int],
               _ snapshot: SceneDynamicSnapshot = sharedSnapshot) -> [Bool] {
        let descriptor = SceneRenderDescriptor(layers: Array(table.values))
        return ids.map { id in
            SceneLayerVisibility.isEffectivelyVisible(layerID: id, in: descriptor,
                layersByID: table, snapshot: snapshot)
        }
    }
    return [
        "normal": query(full, [1, 2, 20, 73, 74]),
        "missingParent": query(missing, [1, 20, 73]),
        "cycle": query(cycle, [1, 2, 20, 73]),
        "self": query(loop, [1, 2, 73]),
        "hiddenAncestor": query(hidden, [15, 16, 20, 73]),
        "keyMismatch": query(mismatch, [100, 101, 102, 73]),
        "lateKeyMismatch": query(lateMismatch, [2, 20, 73]),
        "committedFalse": query(full, [1, 73], dynamicFalse),
        "nonBooleanFallsBackToAuthored": query(full, [1, 73], nonBooleanRoot),
        "earlierSurfaceRetained": query(full, [1, 73])
    ]
}

@main
enum Harness {
    static func main() throws {
        let payload: [String: Any] = [
            "hierarchy": hierarchyVisibility(),
            "singleLayerChains": singleLayerChains(),
            "rootRestored": visible([root: .bool(true), child: .bool(true)]),
            "rootRestoredPrepared": visibleWithPreparedIndex(
                [root: .bool(true), child: .bool(true)]
            ),
            "rootHidden": visible([root: .bool(false), child: .bool(true)]),
            "rootHiddenPrepared": visibleWithPreparedIndex(
                [root: .bool(false), child: .bool(true)]
            ),
            "childHidden": visible([root: .bool(true), child: .bool(false)]),
            "ownedStillSuppressed": visible([root: .bool(true), child: .bool(true)]),
            "userSourceStillSuppressed": visible(
                [root: .bool(true), child: .bool(true)],
                userValues: [owned: .bool(true)]
            ),
            "scriptTrueHasSourceAuthority": sourceAuthority(
                layerID: 1,
                [root: .bool(true)]
            ),
            "scriptFalseHasSourceAuthority": sourceAuthority(
                layerID: 1,
                [root: .bool(false)]
            ),
            "missingScriptHasSourceAuthority": sourceAuthority(
                layerID: 4,
                [:]
            ),
            "userSourceHasSourceAuthority": sourceAuthority(
                layerID: 4,
                [:],
                userValues: [owned: .bool(true)]
            ),
            "candidateVisible": candidateVisibility(2, [root: .bool(true), child: .bool(true)]),
            "candidateParentHidden": candidateVisibility(2, [root: .bool(false), child: .bool(true)]),
            "unownedHasSourceAuthority": sourceAuthority(
                layerID: 3,
                [:]
            ),
            "authoredHiddenHasSourceAuthority": sourceAuthority(
                layerID: 5,
                [:]
            ),
            "alphaOwnerHasSourceAuthority": sourceAuthority(
                layerID: 6,
                [alphaOwned: .bool(true)]
            ),
            "sideEffectHidden": visible([sideEffect: .bool(false)]),
            "sideEffectShown": visible([sideEffect: .bool(true)]),
            "userPropertyHidesUnowned": visible(
                [:],
                userValues: [sideEffect: .bool(false)]
            ),
            "userPropertyRestoresAuthoredHidden": visible(
                [:],
                userValues: [authoredHidden: .bool(true)]
            ),
            "sideEffectHasSourceAuthority": sourceAuthority(
                layerID: 3,
                [sideEffect: .bool(true)]
            ),
        ]
        let data = try JSONSerialization.data(
            withJSONObject: payload,
            options: [.sortedKeys]
        )
        print(String(decoding: data, as: UTF8.self))
    }
}
'''


class SceneDynamicLayerVisibilityTests(unittest.TestCase):
    def test_dynamic_visibility_and_parent_propagation(self) -> None:
        with tempfile.TemporaryDirectory(prefix="mwx-layer-visible-") as raw:
            directory = Path(raw)
            harness = directory / "Harness.swift"
            binary = directory / "layer-visible"
            harness.write_text(HARNESS, encoding="utf-8")
            result = subprocess.run(
                ["swiftc", *map(str, SOURCES), str(harness), "-o", str(binary)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            run = subprocess.run(
                [str(binary)], check=True, capture_output=True, text=True
            )
            value = json.loads(run.stdout)

        self.assertEqual(value["hierarchy"], {
            "launch": [1, 2, 3, 4],
            "firstShown": [1, 2, 3, 4],
            "secondShown": [9],
            "firstHidden": [4],
            "secondHidden": [9],
            "firstShownAgain": [1, 2, 3, 4],
        })
        self.assertEqual(value["singleLayerChains"], {
            "normal": [True, True, True, True, False],
            "missingParent": [True, True, True],
            "cycle": [False, False, False, False],
            "self": [False, True, True],
            "hiddenAncestor": [True, False, False, False],
            "keyMismatch": [False, False, True, True],
            "lateKeyMismatch": [True, True, False],
            "committedFalse": [False, False],
            "nonBooleanFallsBackToAuthored": [True, True],
            "earlierSurfaceRetained": [True, True],
        })
        self.assertEqual(value["rootRestored"], [1, 2, 3, 4])
        self.assertEqual(value["rootRestoredPrepared"], value["rootRestored"])
        self.assertEqual(value["rootHidden"], [3, 4])
        self.assertEqual(value["rootHiddenPrepared"], value["rootHidden"])
        self.assertEqual(value["childHidden"], [1, 3, 4])
        self.assertEqual(value["ownedStillSuppressed"], [1, 2, 3, 4])
        self.assertEqual(value["userSourceStillSuppressed"], [1, 2, 3, 4])
        self.assertTrue(value["scriptTrueHasSourceAuthority"])
        self.assertFalse(value["scriptFalseHasSourceAuthority"])
        self.assertTrue(value["missingScriptHasSourceAuthority"])
        self.assertTrue(value["userSourceHasSourceAuthority"])
        self.assertTrue(value["unownedHasSourceAuthority"])
        self.assertFalse(value["authoredHiddenHasSourceAuthority"])
        self.assertFalse(value["alphaOwnerHasSourceAuthority"])
        self.assertEqual(value["sideEffectHidden"], [4])
        self.assertEqual(value["sideEffectShown"], [3, 4])
        self.assertEqual(value["userPropertyHidesUnowned"], [4])
        self.assertEqual(value["userPropertyRestoresAuthoredHidden"], [3, 4, 5])
        self.assertTrue(value["sideEffectHasSourceAuthority"])


if __name__ == "__main__":
    unittest.main()
