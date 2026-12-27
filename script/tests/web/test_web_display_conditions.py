#!/usr/bin/env python3

from __future__ import annotations

import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


REPOSITORY_ROOT = Path(__file__).resolve().parents[3]
WEB_ROOT = REPOSITORY_ROOT / "MyWallpaperX/Modules/SteamWorkshop/Web/Core"
SWIFT_SOURCES = [
    WEB_ROOT / "SteamWorkshopWebPropertyModels.swift",
    WEB_ROOT / "SteamWorkshopService+WebDisplayConditionParsing.swift",
    WEB_ROOT / "SteamWorkshopService+WebDisplayConditionSupport.swift",
]

# Only unused project and launch labels need Apple's String(localized:) in these probes.
LABELS = """#if os(Linux)
extension String { init(localized value: String) { self = value } }
#endif
"""

HARNESS_SOURCE = r'''
import Foundation

final class SteamWorkshopService {}

@main
enum Harness {
    static func main() throws {
        let definitions = [
            SteamWorkshopWebPropertyDefinition(
                key: "mode",
                title: "Mode",
                kind: .combo,
                runtimeType: "combo",
                order: 0,
                minimumValue: nil,
                maximumValue: nil,
                allowsFractionalValues: false,
                fractionalPrecision: nil,
                displayCondition: nil,
                directoryMode: nil,
                fileType: nil,
                defaultValue: .string("1"),
                options: [
                    .init(label: "Automatic", value: .string("1"), displayCondition: "enabled.value == false"),
                    .init(label: "Custom", value: .string("2"), displayCondition: nil),
                ]
            )
        ]
        let values: [String: SteamWorkshopWebPropertyValue] = [
            "mode": .string("1"),
            "enabled": .bool(true),
            "amount": .number(10),
        ]
        let conditions = [
            "singleDigitFalse": "mode.value ==2",
            "singleDigitTrue": "mode.value ==1",
            "multiDigitTrue": "amount.value ==10",
            "negativeTrue": "amount.value > -0.5",
            "logicalTrue": "enabled.value && mode.value !=2",
            "comboTextTrue": "mode.text == 'Automatic'",
        ]
        var result = conditions.mapValues {
            SteamWorkshopService.evaluateWebDisplayCondition(
                $0,
                values: values,
                definitions: definitions
            )
        }
        let prepared = SteamWorkshopService.WebDisplayConditionInputs(
            values: values, definitions: definitions
        )
        result["preparedMatchesLegacy"] = conditions.mapValues {
            SteamWorkshopService.evaluateWebDisplayCondition($0, inputs: prepared)
        } == result
        result["hiddenSelectedOptionKeepsText"] = prepared.comboTextValues["mode"] == "Automatic"

        var edited = values
        edited["mode"] = .string("2")
        let updated = SteamWorkshopService.WebDisplayConditionInputs(
            values: edited, definitions: definitions
        )
        result["currentValueUpdatesText"] = SteamWorkshopService.evaluateWebDisplayCondition(
            "mode.text == 'Custom'", inputs: updated
        ) && !SteamWorkshopService.evaluateWebDisplayCondition("mode.text == 'Automatic'", inputs: updated)
        result["previousInputRemainsImmutable"] = SteamWorkshopService.evaluateWebDisplayCondition(
            "mode.text == 'Automatic'", inputs: prepared
        )
        let restored = SteamWorkshopService.WebDisplayConditionInputs(
            values: values, definitions: definitions
        )
        result["restoredDefaultUpdatesText"] = SteamWorkshopService.evaluateWebDisplayCondition(
            "mode.text == 'Automatic'", inputs: restored
        )

        edited.removeValue(forKey: "mode")
        let absent = SteamWorkshopService.WebDisplayConditionInputs(values: edited, definitions: definitions)
        result["absentCurrentKeepsUndefined"] = absent.comboTextValues["mode"] == "Automatic"
            && !SteamWorkshopService.evaluateWebDisplayCondition("mode.text == 'Automatic'", inputs: absent)
            && !SteamWorkshopService.evaluateWebDisplayCondition(
                "mode.text == 'Automatic'", values: edited, definitions: definitions
            )
        edited["mode"] = .string("unmatched")
        let unmatched = SteamWorkshopService.WebDisplayConditionInputs(values: edited, definitions: definitions)
        result["unmatchedOptionUsesCurrentText"] = unmatched.comboTextValues["mode"] == nil
            && SteamWorkshopService.evaluateWebDisplayCondition("mode.text == 'unmatched'", inputs: unmatched)
            && !SteamWorkshopService.evaluateWebDisplayCondition("mode.text == 'Automatic'", inputs: unmatched)

        let fallbacks = ["", "  ", "enabled.value ? true : false", "amount.value * 2", "(enabled.value", "amount.value >"]
        result["unsupportedAndMalformedFallbackParity"] = fallbacks.allSatisfy {
            SteamWorkshopService.evaluateWebDisplayCondition($0, inputs: prepared)
                && SteamWorkshopService.evaluateWebDisplayCondition($0, values: values, definitions: definitions)
        }
        func combo(_ key: String) -> SteamWorkshopWebPropertyDefinition {
            .init(key: key, title: "Show HUD & Diagnostics", kind: .combo, runtimeType: "combo", order: 0,
                  minimumValue: nil, maximumValue: nil, allowsFractionalValues: false, fractionalPrecision: nil,
                  displayCondition: "mode.text == 'Automatic'", directoryMode: nil, fileType: nil, defaultValue: .string("automatic"),
                  options: [.init(label: "Renamed Automatic", value: .string("automatic"), displayCondition: nil)])
        }
        let renamedDefinition = combo("configuration")
        let service = SteamWorkshopService()
        func textConditions(_ url: String, _ path: String) -> SteamWorkshopService.WebDisplayConditionInputs {
            var values = values
            values["customurl"] = .string(url)
            values["path"] = .string(path)
            return .init(values: values, comboTextValues: [:])
        }
        let legal = textConditions("https://author.test", "Cafe\u{301}😀")
        let plain = textConditions("not a URL", "Café😀")
        func textDefinition(_ condition: String?, _ options: [SteamWorkshopWebPropertyOption] = [])
            -> SteamWorkshopWebPropertyDefinition {
            .init(key: "dependent", title: "Test", kind: .combo, runtimeType: "combo", order: 0,
                minimumValue: nil, maximumValue: nil, allowsFractionalValues: false, fractionalPrecision: nil,
                displayCondition: condition, directoryMode: nil, fileType: nil, defaultValue: .string("basic"), options: options)
        }
        func shown(_ condition: String, _ input: SteamWorkshopService.WebDisplayConditionInputs) -> Bool {
            service.shouldDisplayWebProperty(textDefinition(condition), inputs: input)
        }
        let official = #"customurl.value.startsWith("https://")"#
        result["webStandaloneTextPredicateControls"] = shown(official, legal) && !shown(official, plain)
            && !shown(#"!customurl.value.startsWith("https://")"#, legal)
            && shown(#"!customurl.value.startsWith("https://")"#, plain)
            && !shown(#"path.value.includes("Café")"#, legal) && shown(#"path.value.includes("Café")"#, plain)
            && shown(#"path.value.endsWith("😀")"#, legal) && !shown(#"path.value.endsWith("☀")"#, legal)
            && shown(#"path.value.includes("")"#, plain)
            && !shown(#"path.value.includes("fé")"#, legal)
            && !shown(#"path.value.startsWith("Café")"#, legal)
            && shown(#"path.value.endsWith("")"#, legal)
        let length = "path.value.length"
        let blank = textConditions("", "")
        let colon = textConditions("", "a\u{0000}")
        let zero = "\(length) === 0"
        let nonempty = "\(length) > 0"
        result["webTextLengthTracksCommittedText"] = !shown(zero, plain) && shown(zero, blank)
            && shown(nonempty, plain) && !shown(nonempty, blank)
        result["webTextLengthUsesExactUTF16"] = shown("\(length) === 6", plain)
            && shown("\(length) === 7", legal) && shown("\(length) === 2", colon)
            && shown("\(length) != 7", plain) && shown("\(length) !== 6", legal)
            && shown("\(length) >= 6", plain) && shown("\(length) < 7", plain)
            && shown("\(length) <= 7", legal) && shown("\(length) == 6", plain)
            && shown("\(length) > -0.5", blank) && !shown("\(length) === 0.5", blank)

        var legacyValues = plain.values
        legacyValues[length] = .number(17)
        let explicit = SteamWorkshopService.WebDisplayConditionInputs(values: legacyValues, comboTextValues: [:])
        let unhandledLength = [
            "missing.value.length > 0", "amount.value.length === 1",
            "\(length) === '6'", "false && \(length) > 0", "\(length) > 0 && enabled.value",
            "(\(length)) > 0", "\(length) + 1 > 0", "1 < \(length)",
            "\(length) > 0 ? true : false", "PATH.value.Length > 0"
        ]
        result["webTextLengthKeepsOtherGrammarAndLiteralKeys"] = unhandledLength.allSatisfy {
            shown($0, plain) == SteamWorkshopService.evaluateWebDisplayCondition($0, inputs: plain)
        } && shown("\(length) === 17", explicit) && !shown("\(length) === 6", explicit)
        let option = textDefinition(nil, [.init(label: "Base", value: .string("base"), displayCondition: nil),
            .init(label: "Has text", value: .string("other"), displayCondition: nonempty)])
        result["webTextLengthDoesNotChangeOptionsOrPlaybackRefresh"] =
            service.visibleWebPropertyOptions(for: option, inputs: plain).map(\.label) == ["Base"]
            && !SteamWorkshopService.WebDisplayConditionProgram(nonempty).evaluate(inputs: plain)
            && !service.shouldRefreshFullWebPropertyPayload(afterUpdating: "path",
                projectRoot: ["general": ["properties": ["dependent": ["condition": nonempty]]]])
        let textMethods = [
            #"customurl.value.startsWith("x", 1)"#, #"customurl.value.indexOf("x")"#,
            #"window.value.constructor("x")"#, #"missing.value.startsWith("x")"#,
            #"amount.value.startsWith("10")"#, #"false && customurl.value.startsWith("https://")"#,
            #"path.value.includes("Caf\u00e9")"#, #"path.value.text.includes("x")"#,
            #"path.value.includes("not?")"#, #"path.value.includes("letter=1")"#,
        ]
        result["webStandaloneUnsupportedRemainsVisible"] = textMethods.allSatisfy { shown($0, plain) }
            && !shown("false && enabled.value == true", plain)
            && SteamWorkshopService.evaluateWebDisplayCondition(official, inputs: plain)
            && SteamWorkshopService.WebDisplayConditionProgram(official).referencedPropertyKeys.isEmpty
        let item = textDefinition(nil, [.init(label: "Basic", value: .string("basic"), displayCondition: nil),
                                        .init(label: "URL", value: .string("url"), displayCondition: official)])
        result["webStandalonePreservesOptionsAndRefresh"] =
            service.visibleWebPropertyOptions(for: item, inputs: plain).map(\.label) == ["Basic", "URL"]
            && service.visibleWebPropertyOptions(for: item, inputs: legal).map(\.label) == ["Basic", "URL"]
            && !service.shouldRefreshFullWebPropertyPayload(afterUpdating: "customurl",
                projectRoot: ["general": ["properties": ["dependent": ["condition": official]]]])
            && !service.shouldRefreshFullWebPropertyPayload(afterUpdating: "customurl",
                projectRoot: ["general": ["properties": ["dependent": ["options": [["value": "url", "condition": official]]]]]])
        result["suppressionUsesNormalizedKeysOnly"] = [" FPS ", "userID", "supportsAudioProcessing", "internal", "showDebugStats"]
            .allSatisfy { service.shouldSuppressNoisyWebPropertyControl(combo($0)) }
            && ["fpsCounter", "userID2", "internal2", "showHUD", "帧率"].allSatisfy { !service.shouldSuppressNoisyWebPropertyControl(combo($0)) }
        let disabled = SteamWorkshopService.WebDisplayConditionInputs(
            values: ["enabled": .bool(false)], definitions: definitions
        )
        result["currentOptionsAndHiddenText"] = service.visibleWebPropertyOptions(for: definitions[0], inputs: prepared)
            .map(\.label) == ["Custom"] && service.shouldDisplayWebProperty(renamedDefinition, inputs: prepared)
            && !service.shouldDisplayWebProperty(renamedDefinition, inputs: updated)
            && service.visibleWebPropertyOptions(for: definitions[0], inputs: disabled).map(\.label) == ["Automatic", "Custom"]
        func unexpectedInputs() -> SteamWorkshopService.WebDisplayConditionInputs {
            fatalError("Unconditional or unsupported expressions do not need an input snapshot.")
        }
        result["lazyInputs"] = service.shouldDisplayWebProperty(definitions[0], inputs: unexpectedInputs())
            && service.visibleWebPropertyOptions(for: renamedDefinition, inputs: unexpectedInputs()) == renamedDefinition.options
            && SteamWorkshopService.evaluateWebDisplayCondition("x ? y : z", inputs: unexpectedInputs())
        let renamed = SteamWorkshopService.WebDisplayConditionInputs(
            values: ["configuration": .string("automatic")], definitions: [renamedDefinition]
        )
        result["renamedKeyAndOptionKeepsSemantics"] = SteamWorkshopService.evaluateWebDisplayCondition(
            "configuration.value == 'automatic' && configuration.text == 'Renamed Automatic'", inputs: renamed
        ) && !SteamWorkshopService.evaluateWebDisplayCondition("mode.text == 'Automatic'", inputs: renamed)
        result["programMatchesCurrentAndDefault"] = conditions.values.allSatisfy {
            let program = SteamWorkshopService.WebDisplayConditionProgram($0)
            return program.evaluate(inputs: prepared) == SteamWorkshopService.evaluateWebDisplayCondition($0, inputs: prepared)
                && program.evaluate(inputs: updated) == SteamWorkshopService.evaluateWebDisplayCondition($0, inputs: updated)
        }
        result["invalidProgramDoesNotInventDependencies"] = fallbacks.allSatisfy {
            let program = SteamWorkshopService.WebDisplayConditionProgram($0)
            return program.referencedPropertyKeys.isEmpty && program.evaluate(inputs: prepared)
        }
        result["identifierReferencesKeepCaseAndIgnoreLiterals"] = SteamWorkshopService.WebDisplayConditionProgram(
            "Mode.value && (mode.text == 'enabled.value') && amount"
        ).referencedPropertyKeys == ["Mode", "mode", "amount"]
        let large = SteamWorkshopService.WebDisplayConditionInputs(
            values: ["large": .number(1e100)], definitions: []
        )
        func refresh(_ key: String, _ authored: String?) -> Bool {
            var option: [String: Any] = ["value": "value"]
            option["condition"] = authored
            return service.shouldRefreshFullWebPropertyPayload(afterUpdating: key, projectRoot: [
                "general": ["properties": ["controlled": ["type": "combo", "options": [option]]]]
            ])
        }
        result["refreshKeyRetainsIndependentLegacyRules"] =
            refresh(" Mode ", "MODE.TEXT == 'Automatic'")
            && refresh("mode.text", "Mode.Text.Value")
            && refresh("mode", "mode.value &&")
            && !refresh("mode", "'mode.value' == unrelated")
            && !refresh("mode", "mode.value ??")
            && !refresh(" \u{00a0}", "mode.value")
            && !refresh("mode", "model.text")
            && refresh(" É ", "e\u{0301}.Text")
        // Compare against the original lexical contract, not evaluation.
        // An ASCII miss may skip token materialization, but a quote, partial
        // identifier, Unicode equivalence, or invalid suffix is still decided
        // by the same lexer when the spelling could occur.
        let focusSpellings = [" Focus ", "focus.value", "key", " É ", "ascii", "foo.bar", "  "]
        let focusAtoms = ["", "focus", "FOCUS.VALUE", "Focus.Text", "Focus.Values", "focus.other",
                          "FOCUSING", "'focus'", "broken??", "focus &&", "foo.bar.text",
                          "e\u{0301}.value", "KEY.VALUE", "\u{212a}EY.value", "ascii.\u{200d}value",
                          "asciİ.text", "word\u{000b}focus", "word\r\nFOCUS", "😀", "3"]
        for changedKey in focusSpellings {
            let normalized = changedKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let key = SteamWorkshopService.WebDisplayConditionRefreshKey(changedKey)
            for left in focusAtoms { for right in focusAtoms {
                for joiner in ["", " == ", " && ", " ' ", "??", "."] {
                    let expression = left + joiner + right
                    let tokens = SteamWorkshopService.tokenizeWebDisplayCondition(expression)
                    let expected = !normalized.isEmpty && tokens?.contains { token in
                        guard case let .identifier(identifier) = token else { return false }
                        let lower = identifier.lowercased()
                        return lower == normalized || lower == normalized + ".value" || lower == normalized + ".text"
                    } == true
                    precondition((key?.occurs(in: expression) == true) == expected,
                                 "negative lexical proof must match original refresh admission")
                }
            }}
        }
        let keyTailMiss = String(repeating: "a", count: 63) + "b"
        let oversizedKey = String(repeating: "a", count: 64) + "b"
        let ordinaryNearMiss = String(repeating: "a", count: 512)
        for key in ["a", keyTailMiss, oversizedKey] {
            let match = SteamWorkshopService.WebDisplayConditionRefreshKey(key)!
            precondition(!match.occurs(in: ordinaryNearMiss))
            precondition(match.occurs(in: ordinaryNearMiss + " || " + key.uppercased() + ".TEXT"))
            precondition(!match.occurs(in: ordinaryNearMiss + " || " + key.uppercased() + ".TEXT??"))
        }
        typealias Token = SteamWorkshopService.WebDisplayConditionToken
        func tokenize(_ expression: String) -> [Token]? {
            SteamWorkshopService.tokenizeWebDisplayCondition(expression)
        }
        result["operatorsUseLongestSpelling"] =
            tokenize("颜色.text === '绿 = 蓝' && !帧率.value") == [
                .identifier("颜色.text"), .strictEqual, .string("绿 = 蓝"), .and, .not, .identifier("帧率.value")
            ]
            && tokenize("enabled !==false || amount>= - 0.5 && amount <= 10") == [
                .identifier("enabled"), .strictNotEqual, .boolean(false), .or, .identifier("amount"),
                .greaterThanOrEqual, .number(-0.5), .and, .identifier("amount"), .lessThanOrEqual, .number(10)
            ]
        result["malformedAndJoinedOperatorsStayUnsupported"] =
            ["a = b", "a ==== b", "a & b", "a | b", "a =\u{0301}= b",
             "a==\u{FE0F}b", "a &\u{FE0F}& b", "a |\u{200D}| b"].allSatisfy {
                tokenize($0) == nil && SteamWorkshopService.evaluateWebDisplayCondition($0, inputs: prepared)
            }
        let strict = SteamWorkshopService.WebDisplayConditionInputs(
            values: ["mode": .string("01"), "count": .number(1), "on": .bool(true),
                     "composed": .string("é"), "decomposed": .string("e\u{301}")],
            definitions: []
        )
        let strictCases = [
            "mode.value == count.value": true,
            "mode.value === count.value": false,
            "count.value !== on.value": true,
            "mode.value === '01'": true,
            "mode.value !== '1'": true,
            "composed.value === decomposed.value": false,
            "unknown_a === unknown_b": true,
            "unknown_a !== mode.value": true,
            "false && mode.value ==== 1": true, // Unchanged malformed-expression fallback.
        ]
        result["strictEqualityKeepsTypeAndOriginalString"] = strictCases.allSatisfy { expression, expected in
            SteamWorkshopService.evaluateWebDisplayCondition(expression, inputs: strict) == expected
                && SteamWorkshopService.WebDisplayConditionProgram(expression).evaluate(inputs: strict) == expected
        }
        let equalText = SteamWorkshopService.WebDisplayConditionInputs(
            values: ["mode": .string("old=new")], definitions: []
        )
        result["operatorFilterStillChecksQuotedText"] =
            !SteamWorkshopService.webDisplayConditionUsesOnlySupportedOperators("mode.value == 'old=new'")
            && SteamWorkshopService.evaluateWebDisplayCondition("mode.value == 'old=new'", inputs: unexpectedInputs())
            && SteamWorkshopService.webDisplayConditionUsesOnlySupportedOperators("mode.value == 'old==new'")
            && !SteamWorkshopService.evaluateWebDisplayCondition("mode.value == 'old==new'", inputs: equalText)
            && SteamWorkshopService.webDisplayConditionUsesOnlySupportedOperators("mode.text && !帧率.value")
        let supports = SteamWorkshopService.webDisplayConditionUsesOnlySupportedOperators
        let isolated = ["mode.value == 1", "mode.value ===1", "mode.value!=2", "mode.value!==2",
            "amount.value>=10 && amount.value<= 10", "mode.text == 'x===y'", "mode.value\r\n==1"]
        let fallbackAccepted = ["mode.value == 'x&==&y'", "mode.value == 'x!===y'"].filter(supports)
        result["operatorAdmissionPreservesASCIIAndFallbackBoundaries"] = isolated.allSatisfy(supports)
            && fallbackAccepted == ["mode.value == 'x&==&y'"]
            && !supports("mode.value == 'x&=&y'")
            && !supports("mode.value == 'x=\u{0301}=y'")
            && supports("mode.value == 'x=\u{0301}y'")
            && supports("mode.value === '雪' && amount.value <= 10")
            && SteamWorkshopService.evaluateWebDisplayCondition("false && enabled.value === true", inputs: prepared) == false
            && SteamWorkshopService.evaluateWebDisplayCondition("false && mode.value ==== 1", inputs: prepared)
            && tokenize("false && mode.value ==== 1") == nil
        let unicodeToken = "\u{0D4E}"
        let unicodeSupplementaryToken = "\u{111C2}"
        let unicodeInputs = SteamWorkshopService.WebDisplayConditionInputs(values: [
            unicodeToken: .bool(true), unicodeSupplementaryToken: .bool(true), "showclock": .bool(true),
            "clockstyle": .string("digital"), "clockopacity": .number(0.6),
        ], comboTextValues: [:])
        result["ordinaryAndUnicodeIdentifierLookup"] = shown(
            "showclock.value && clockstyle.value != 'analog' && clockopacity.value > 0", unicodeInputs
        ) && [unicodeToken, unicodeSupplementaryToken].allSatisfy { key in
            [" ", "\u{00A0}", "\u{202F}"].allSatisfy { space in
                // These are accepted as a single Swift Character with apparent
                // whitespace. Keep original trimming and dependency identity.
                let condition = key + space + "== true"
                let program = SteamWorkshopService.WebDisplayConditionProgram(condition)
                return shown(condition, unicodeInputs) && program.evaluate(inputs: unicodeInputs)
                    && program.referencedPropertyKeys == [key]
            }
        }
        result["largeNumberComparisonDoesNotTrap"] = SteamWorkshopService.WebDisplayConditionProgram(
            "large.value != 'ordinary'"
        ).evaluate(inputs: large) && SteamWorkshopService.WebDisplayConditionProgram(
            "large.text == '1e+100'"
        ).evaluate(inputs: large)
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
'''

SCENE_PROJECTION_HARNESS = r'''
import Foundation

@MainActor final class SteamWorkshopService {}

@main enum SceneProjectionProbe {
    @MainActor static func main() throws {
        let service = SteamWorkshopService()
        var facts: [String: Bool] = [:]
        for (ordinal, modeKey) in ["mode", "renamed_selection"].enumerated() {
            let advancedValue = ordinal == 0 ? "advanced" : "alternate"
            let textCondition = ordinal == 0
                ? "\(modeKey).text == 'Advanced' && policy.value"
                : "policy.value && ('Advanced' == \(modeKey).text)"
            let catalog = SceneUserPropertyDefinitionParser().parse(properties: [
                "group": ["type": "group", "text": "Controls", "order": 0],
                "enabled": ["type": "bool", "value": true, "order": 1],
                modeKey: ["type": "combo", "value": "basic", "order": 2,
                    "condition": "enabled.value == false", "options": [
                        ["value": "basic", "label": "Basic"],
                        ["value": advancedValue, "label": "Advanced", "condition": "enabled.value == false"]
                    ]],
                "empty_mode": ["type": "combo", "order": 3,
                    "options": [["value": "", "label": "Empty"]]],
                // Keep an unknown type: usershortcut now has a real editor and runtime.
                "policy": ["type": "fixture-unknown-property", "value": true, "order": 4],
                "amount": ["type": "slider", "value": 1.0, "condition": textCondition, "order": 5],
                "choices": ["type": "combo", "value": "main", "order": 6, "options": [
                    ["value": "main", "label": "Main"],
                    ["value": "detail", "label": "Detail", "condition": "\(modeKey).text == 'Advanced'"]
                ]],
                "unsupported": ["type": "slider", "value": 1.0,
                    "condition": "enabled.value ? true : false", "order": 7],
                "malformed": ["type": "slider", "value": 1.0, "condition": "(enabled.value", "order": 8],
                "unknown": ["type": "slider", "value": 1.0, "condition": "missing.value", "order": 9]
            ])
            let actionable: Set<String> = ["amount", "choices", "unsupported", "malformed", "unknown"]
            let context = SteamWorkshopScenePropertyContext(
                catalog: catalog, actionableKeys: actionable, effectiveValues: catalog.defaultValues
            )
            let byKey = Dictionary(uniqueKeysWithValues: catalog.definitions.map { ($0.key, $0) })
            let initial = context.conditionInputs(values: catalog.defaultValues)
            var values = catalog.defaultValues
            values[modeKey] = .string(advancedValue)
            let edited = context.conditionInputs(values: values)
            let prefix = "variant\(ordinal)-"
            facts[prefix + "rowsPreserved"] = context.definitions.map(\.key)
                == ["group", "enabled", modeKey, "policy", "amount", "choices", "unsupported", "malformed", "unknown"]
            var builds = 0
            func buildInputs() -> SteamWorkshopService.WebDisplayConditionInputs {
                builds += 1
                return context.conditionInputs(values: values)
            }
            lazy var shared = buildInputs()
            facts[prefix + "unconditionalRowsNeedNoInputs"] = service.shouldDisplaySceneProperty(
                byKey["enabled"]!, inputs: shared, programs: context.conditionPrograms
            ) && service.visibleScenePropertyOptions(
                for: byKey["empty_mode"]!, inputs: shared, programs: context.conditionPrograms
            ).map(\.label) == ["Empty"] && builds == 0
            facts[prefix + "conditionalRowsShareInputs"] = service.shouldDisplaySceneProperty(
                byKey["amount"]!, inputs: shared, programs: context.conditionPrograms
            ) && service.visibleScenePropertyOptions(
                for: byKey["choices"]!, inputs: shared, programs: context.conditionPrograms
            ).count == 2 && builds == 1
            facts[prefix + "fullCatalogValues"] = initial.values["enabled"] == .bool(true)
                && initial.values["policy"] == .bool(true)
                && context.definitions.contains { $0.key == modeKey }
                && context.definitions.contains { $0.key == "policy" && $0.kind == .unsupported }
                && !context.actionableDefinitions.contains { $0.key == "policy" }
            facts[prefix + "hiddenComboText"] = edited.comboTextValues[modeKey] == "Advanced"
                && service.shouldDisplaySceneProperty(byKey["amount"]!, inputs: edited, programs: context.conditionPrograms)
            facts[prefix + "initialAndCurrentValues"] = !service.shouldDisplaySceneProperty(
                byKey["amount"]!, inputs: initial, programs: context.conditionPrograms
            ) && initial.comboTextValues[modeKey] == "Basic"
                && service.shouldDisplaySceneProperty(byKey["amount"]!, inputs: edited, programs: context.conditionPrograms)
            facts[prefix + "optionConditionsShareCurrentInput"] = service.visibleScenePropertyOptions(
                for: byKey["choices"]!, inputs: edited, programs: context.conditionPrograms
            ).map(\.value) == [.string("main"), .string("detail")]
                && service.visibleScenePropertyOptions(for: byKey["choices"]!, inputs: initial, programs: context.conditionPrograms)
                    .map(\.value) == [.string("main")]
            let restored = context.conditionInputs(values: catalog.defaultValues)
            facts[prefix + "resetDefaultInput"] = !service.shouldDisplaySceneProperty(
                byKey["amount"]!, inputs: restored, programs: context.conditionPrograms
            ) && service.visibleScenePropertyOptions(for: byKey["choices"]!, inputs: restored, programs: context.conditionPrograms)
                .map(\.value) == [.string("main")]
            values.removeValue(forKey: modeKey)
            let absent = context.conditionInputs(values: values)
            facts[prefix + "missingCurrentStaysUndefined"] = absent.comboTextValues[modeKey] == "Basic"
                && !service.shouldDisplaySceneProperty(byKey["amount"]!, inputs: absent, programs: context.conditionPrograms)
            facts[prefix + "missingDefaultKeepsEmptyProjection"] = initial.comboTextValues["empty_mode"] == "Empty"
                && initial.values["empty_mode"] == nil
            facts[prefix + "fallbackAndAdjacentNegative"] = service.shouldDisplaySceneProperty(
                byKey["unsupported"]!, inputs: initial, programs: context.conditionPrograms
            ) && service.shouldDisplaySceneProperty(byKey["malformed"]!, inputs: initial, programs: context.conditionPrograms)
                && !service.shouldDisplaySceneProperty(byKey["unknown"]!, inputs: initial, programs: context.conditionPrograms)
        }
        let strictCatalog = SceneUserPropertyDefinitionParser().parse(properties: [
            "gate": ["type": "textinput", "value": "01", "order": 0],
            "row": ["type": "slider", "value": 2, "condition": "gate.value === 1", "order": 1],
            "pick": ["type": "combo", "value": "text", "order": 2, "options": [
                ["value": "num", "label": "Number", "condition": "gate.value === 1"],
                ["value": "text", "label": "Text", "condition": "gate.value !== 1"],
                ["value": "loose", "label": "Loose", "condition": "gate.value == 1"]
            ]]
        ])
        let strictContext = SteamWorkshopScenePropertyContext(
            catalog: strictCatalog, actionableKeys: ["row", "pick"], effectiveValues: strictCatalog.defaultValues
        )
        let row = strictCatalog.definitions.first { $0.key == "row" }!
        let pick = strictCatalog.definitions.first { $0.key == "pick" }!
        let textInputs = strictContext.conditionInputs(values: strictCatalog.defaultValues)
        var strictValues = strictCatalog.defaultValues
        strictValues["gate"] = .number(1)
        let numberInputs = strictContext.conditionInputs(values: strictValues)
        facts["strict-authored-row-and-options-use-current-typed-input"] =
            !service.shouldDisplaySceneProperty(row, inputs: textInputs, programs: strictContext.conditionPrograms)
            && service.visibleScenePropertyOptions(for: pick, inputs: textInputs, programs: strictContext.conditionPrograms)
                .map(\.label) == ["Text", "Loose"]
            && service.shouldDisplaySceneProperty(row, inputs: numberInputs, programs: strictContext.conditionPrograms)
            && service.visibleScenePropertyOptions(for: pick, inputs: numberInputs, programs: strictContext.conditionPrograms)
                .map(\.label) == ["Number", "Loose"]
            && textInputs.comboTextValues["pick"] == "Text" && numberInputs.comboTextValues["pick"] == "Text"
        // Hidden options still supply the author's first matching label. A later
        // unmatched duplicate key must not erase an earlier match.
        func hidden(_ options: [[String: Any]]) -> SceneUserPropertyDefinition {
            SceneUserPropertyDefinitionParser().parse(properties: [
                "hidden": ["type": "combo", "options": options]
            ]).definitions[0]
        }
        let hiddenCatalog = SceneUserPropertyCatalog(definitions: [
            hidden([["value": 1, "label": "Earlier"], ["value": true, "label": "Toggle"]]),
            hidden([["value": 1, "label": "First", "condition": "false"], ["value": 1, "label": "Second"]]),
            hidden([["value": "1", "label": "Text"]])
        ])
        let hiddenContext = SteamWorkshopScenePropertyContext(catalog: hiddenCatalog, actionableKeys: [], effectiveValues: [:])
        let numeric = hiddenContext.conditionInputs(values: ["hidden": .number(1)])
        let boolean = hiddenContext.conditionInputs(values: ["hidden": .bool(true)])
        let string = hiddenContext.conditionInputs(values: ["hidden": .string("1")])
        facts["unselected-combos-preserve-match-order-and-types"] = hiddenContext.definitions.isEmpty
            && numeric.comboTextValues["hidden"] == "First" && boolean.comboTextValues["hidden"] == "Toggle"
            && string.comboTextValues["hidden"] == "Text"
        facts["unmatched-current-value-does-not-reuse-a-label"] =
            hiddenContext.conditionInputs(values: ["hidden": .number(2)]).comboTextValues["hidden"] == nil
        for controller in ["details", "renamed_details"] {
            let catalog = SceneUserPropertyDefinitionParser().parse(properties: [
                "unused_group": ["type": "group", "text": "Unrelated", "order": 0],
                "unused": ["type": "bool", "value": false, "order": 1],
                "root_group": ["type": "group", "text": "Root", "order": 2, "condition": "group_gate.value"],
                "root_help": ["type": "text", "text": "Help", "order": 3, "condition": "help_gate"],
                "root": ["type": "slider", "value": 1.0, "order": 4, "condition": "\(controller).value"],
                "dependency_group": ["type": "group", "text": "Details", "order": 5],
                controller: ["type": "bool", "value": true, "order": 6, "condition": "cycle.value"],
                "cycle": ["type": "bool", "value": true, "order": 7, "condition": "\(controller)"],
                "group_gate": ["type": "bool", "value": true, "order": 8],
                "help_gate": ["type": "bool", "value": true, "order": 9],
                "option_root": ["type": "combo", "value": "a", "order": 10, "options": [
                    ["value": "a", "label": "A", "condition": "option_gate.value && !(false)"],
                    ["value": "b", "label": "B", "condition": "literal.value == 'unused.value'"],
                    ["value": "c", "label": "C", "condition": "invalid_only.value ? true : false"],
                    ["value": "d", "label": "D", "condition": "media.value && unsupported.value && UNRELATED.value"]
                ]],
                "option_gate": ["type": "bool", "value": true, "order": 11],
                "literal": ["type": "textinput", "value": "unused.value", "order": 12],
                "invalid_only": ["type": "bool", "value": false, "order": 13],
                "media": ["type": "scenetexture", "value": "fallback.png", "order": 14],
                "unsupported": ["type": "fixture-unknown-property", "value": true, "order": 15],
                "unrelated": ["type": "bool", "value": true, "order": 16]
            ])
            let roots: Set<String> = ["root", "option_root"]
            let context = SteamWorkshopScenePropertyContext(
                catalog: catalog, actionableKeys: roots, effectiveValues: catalog.defaultValues
            )
            facts[controller + "-closureOrderAndCycles"] = context.definitions.map(\.key) == [
                "unused_group", "unused", "root_group", "root_help", "root", "dependency_group", controller, "cycle",
                "group_gate", "help_gate", "option_root", "option_gate", "literal", "invalid_only", "unsupported", "unrelated"
            ] && context.actionableKeys == roots
            let inputs = context.conditionInputs(values: catalog.defaultValues)
            let definition = catalog.definitions.first { $0.key == "option_root" }!
            facts[controller + "-optionAndFailureParity"] = service.visibleScenePropertyOptions(
                for: definition, inputs: inputs, programs: context.conditionPrograms
            ).map(\.value) == [.string("a"), .string("b"), .string("c")]
            facts[controller + "-emptyRootsKeepAuthorCheckboxesAndReadOnlyRows"] = SteamWorkshopScenePropertyContext(
                catalog: catalog, actionableKeys: [], effectiveValues: catalog.defaultValues
            ).definitions.map(\.key) == [
                "unused_group", "unused", "dependency_group", controller, "cycle", "group_gate",
                "help_gate", "option_gate", "invalid_only", "unsupported", "unrelated"
            ]
        }
        print(String(data: try JSONSerialization.data(withJSONObject: facts, options: [.sortedKeys]), encoding: .utf8)!)
    }
}
'''


class WebDisplayConditionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            raise unittest.SkipTest("swiftc is unavailable")
        cls.temporary_directory = tempfile.TemporaryDirectory(prefix="mwx-web-condition-")
        directory = Path(cls.temporary_directory.name)
        harness = directory / "Harness.swift"
        from script.tests.scene.test_scene_property_live_routing import method_body
        web = (WEB_ROOT / "SteamWorkshopService+WebProperties.swift").read_text()
        methods = [method_body(web, "    nonisolated func " + name + "(")
                   for name in ("visibleWebPropertyOptions", "shouldDisplayWebProperty")]
        definitions = (WEB_ROOT / "SteamWorkshopService+WebPropertyDefinitions.swift").read_text()
        methods.append(method_body(definitions, "    nonisolated static func trimmedNonEmptyString("))
        normalization = (WEB_ROOT / "SteamWorkshopService+WebPropertyNormalizationSupport.swift").read_text()
        for signature in (
            "    nonisolated static func normalizedWebDisplayText(",
            "    private nonisolated static func normalizedWebDisplaySegments(",
            "    private nonisolated static func collapseRepeatedWebDisplaySegments(",
            "    nonisolated static func normalizedWebPropertyTitleText(",
        ):
            methods.append(method_body(normalization, signature))
        harness.write_text(LABELS + HARNESS_SOURCE + "\nextension SteamWorkshopService {\n"
                           + "\n".join(methods) + "\n}\n", encoding="utf-8")
        cls.binary = directory / "web-condition"
        subprocess.run(
            [swiftc, *(str(path) for path in SWIFT_SOURCES),
             str(WEB_ROOT / "SteamWorkshopService+WebPropertyControlSupport.swift"),
             str(WEB_ROOT / "SteamWorkshopService+WebPropertyParsing.swift"),
             str(REPOSITORY_ROOT / "MyWallpaperX/Core/WorkshopProperties/WorkshopPropertyDisplayResolver.swift"),
             str(harness), "-o", str(cls.binary)],
            check=True,
            capture_output=True,
            text=True,
        )

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary_directory.cleanup()

    def test_numeric_boolean_and_combo_conditions(self) -> None:
        completed = subprocess.run(
            [str(self.binary)],
            check=True,
            capture_output=True,
            text=True,
        )
        result = json.loads(completed.stdout)
        self.assertFalse(result["singleDigitFalse"])
        self.assertTrue(result["singleDigitTrue"])
        self.assertTrue(result["multiDigitTrue"])
        self.assertTrue(result["negativeTrue"])
        self.assertTrue(result["logicalTrue"])
        self.assertTrue(result["comboTextTrue"])

    def test_prepared_inputs_preserve_current_default_option_and_failure_semantics(self) -> None:
        completed = subprocess.run(
            [str(self.binary)], check=True, capture_output=True, text=True,
        )
        result = json.loads(completed.stdout)
        for name in [
            "preparedMatchesLegacy", "hiddenSelectedOptionKeepsText", "currentValueUpdatesText",
            "previousInputRemainsImmutable", "restoredDefaultUpdatesText", "absentCurrentKeepsUndefined",
            "unmatchedOptionUsesCurrentText", "unsupportedAndMalformedFallbackParity",
            "renamedKeyAndOptionKeepsSemantics", "currentOptionsAndHiddenText", "lazyInputs",
            "suppressionUsesNormalizedKeysOnly", "programMatchesCurrentAndDefault", "invalidProgramDoesNotInventDependencies",
            "identifierReferencesKeepCaseAndIgnoreLiterals", "largeNumberComparisonDoesNotTrap",
            "refreshKeyRetainsIndependentLegacyRules", "operatorsUseLongestSpelling",
            "strictEqualityKeepsTypeAndOriginalString",
            "malformedAndJoinedOperatorsStayUnsupported", "operatorFilterStillChecksQuotedText",
            "operatorAdmissionPreservesASCIIAndFallbackBoundaries",
            "ordinaryAndUnicodeIdentifierLookup",
        ]:
            with self.subTest(name=name):
                self.assertTrue(result[name])

    def test_web_standalone_text_predicates_hide_panel_rows_only(self) -> None:
        completed = subprocess.run(
            [str(self.binary)], check=True, capture_output=True, text=True,
        )
        result = json.loads(completed.stdout)
        self.assertTrue(result["webStandaloneUnsupportedRemainsVisible"])
        self.assertTrue(result["webStandaloneTextPredicateControls"])
        self.assertTrue(result["webStandalonePreservesOptionsAndRefresh"])
        for key in [
            "webTextLengthTracksCommittedText", "webTextLengthUsesExactUTF16",
            "webTextLengthKeepsOtherGrammarAndLiteralKeys", "webTextLengthDoesNotChangeOptionsOrPlaybackRefresh",
        ]:
            with self.subTest(key=key):
                self.assertTrue(result[key], key)


class SceneDisplayConditionProjectionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        swiftc = shutil.which("swiftc")
        if swiftc is None:
            raise unittest.SkipTest("swiftc is unavailable")
        from script.tests.scene.test_scene_property_live_routing import method_body

        cls.temporary_directory = tempfile.TemporaryDirectory(prefix="mwx-scene-condition-")
        directory = Path(cls.temporary_directory.name)
        scene = REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties"
        source = (REPOSITORY_ROOT / "MyWallpaperX/Modules/SteamWorkshop/Scene/SteamWorkshopService+SceneProperties.swift").read_text()
        bridge = directory / "SceneConditions.swift"
        bridge.write_text(
            "import Foundation\n" + method_body(source, "struct SteamWorkshopScenePropertyContext {")
            + "\nextension SteamWorkshopService {\n"
            + "\n".join(method_body(source, signature) for signature in [
                "func shouldDisplaySceneProperty(", "func visibleScenePropertyOptions(",
            ]) + "\n}\n"
        )
        harness = directory / "Harness.swift"
        harness.write_text(LABELS + SCENE_PROJECTION_HARNESS)
        cls.binary = directory / "scene-condition"
        subprocess.run(
            [swiftc, *map(str, SWIFT_SOURCES), str(scene / "SceneUserProperty.swift"),
             str(scene / "SceneUserPropertyDefinitionParser.swift"),
             str(REPOSITORY_ROOT / "MyWallpaperX/Core/WorkshopProperties/WorkshopPropertyDisplayResolver.swift"),
             str(REPOSITORY_ROOT / "MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperLaunchModels.swift"),
             str(bridge), str(harness),
             "-module-cache-path", str(directory / "cache"), "-o", str(cls.binary)],
            check=True, capture_output=True, text=True,
        )

    @classmethod
    def tearDownClass(cls) -> None:
        cls.temporary_directory.cleanup()

    def test_scene_context_preserves_full_catalog_current_reset_and_option_semantics(self) -> None:
        result = subprocess.run([str(self.binary)], check=True, capture_output=True, text=True)
        facts = json.loads(result.stdout)
        self.assertEqual(len(facts), 31)
        self.assertTrue(all(facts.values()), {key: value for key, value in facts.items() if not value})


if __name__ == "__main__":
    unittest.main()
