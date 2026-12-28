"""Display vocabulary, migrated language selection, and loss-preserving import."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from script.tests.scene.test_scene_property_live_routing import method_body

ROOT = Path(__file__).resolve().parents[3]
RESOLVER = ROOT / 'MyWallpaperX/Core/WorkshopProperties/WorkshopPropertyDisplayResolver.swift'
RESOURCE = ROOT / 'MyWallpaperX/Resources/WorkshopPropertyDisplayStrings.json'
SCENE = ROOT / 'MyWallpaperX/Core/SteamWorkshopScene'
NORMALIZATION = ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Web/Core/SteamWorkshopService+WebPropertyNormalizationSupport.swift'

PROBE = r'''
import CoreFoundation
import Foundation
struct SteamWorkshopService { __WEB_METHODS__ }
@main enum Probe {
    static func main() throws {
        let vocabulary = try JSONDecoder().decode(WorkshopPropertyDisplayResolver.Vocabulary.self,
            from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
        let token = "ui_browse_properties_scheme_color"
        let unknown = "ui_editor_author_private_name"
        var facts: [String: Bool] = [:]
        func resolver(_ keys: [String], _ author: WorkshopPropertyLocalization = .empty) -> WorkshopPropertyDisplayResolver {
            .init(localization: author, languageKeys: keys, vocabulary: vocabulary)
        }
        facts["english"] = resolver(["en-us"]).string(token) == "Scheme color"
        facts["simplified-alias"] = resolver(["zh-hans-cn"]).string(token) == "主题色"
        facts["traditional-alias"] = resolver(["zh-tw"]).string(token) == "主題色"
        facts["english-fallback"] = resolver(["ja-jp"]).string(token) == "Scheme color"
        facts["unknown-keeps-exact-author-text"] = resolver(["zh-cn"]).string(unknown) == unknown
        let root: [String: Any] = ["localization": [token: "Author theme"],
            "general": ["localization": [token: "ignored"]]]
        facts["root-flat-keeps-old-precedence"] = resolver(["zh-cn"], .init(projectRoot: root)).string(token) == "Author theme"
        let flat = WorkshopPropertyLocalization(projectRoot: ["general": ["localization": [token: "", unknown: "作者原文"]]])
        facts["explicit-empty-author-is-not-overwritten"] = resolver(["en-us"], flat).string(token).isEmpty
        facts["author-unknown-token-can-be-explicitly-localized"] = resolver(["en-us"], flat).string(unknown) == "作者原文"
        let languageTables: [String: Any] = ["zh-cht": [token: "作者繁體"], "zh-chs": [token: "作者简体"],
            "en-us": [token: "Author English"], "not-a-language": [token: "wrong"], "bad": [token: 1]]
        let author = WorkshopPropertyLocalization(projectRoot: ["general": ["localization": languageTables]])
        facts["author-simplified-is-deterministic"] = resolver(["zh-hans-cn", "zh"], author).string(token) == "作者简体"
        facts["author-traditional-is-deterministic"] = resolver(["zh-hant-hk", "zh"], author).string(token) == "作者繁體"
        facts["unknown-language-does-not-steal-english"] = resolver(["en-us"], author).string(token) == "Author English"
        let selection = WorkshopPropertyLocalization(flat: nil, tables: [
            "zh-hk": [token: "Later regional table"],
            "zh-cht": [token: "Traditional alias"],
            "en": [token: "English author's default"],
            "en-x": [token: "Explicit English variant"],
            "en-us": [token: "US author"],
            "zz": [token: "Exact but otherwise unknown"]
        ])
        facts["property-table-keeps-per-candidate-exact-then-alias-order"] =
            selection.strings(languageKeys: ["zh-hk", "zh-cht"])[token] == "Later regional table"
            && selection.strings(languageKeys: ["zh-hant-hk", "zh-hk"])[token] == "Traditional alias"
            && selection.strings(languageKeys: ["bad-lang", "zz", "en-us"])[token] == "Exact but otherwise unknown"
            && selection.strings(languageKeys: ["en-x", "en-us"])[token] == "Explicit English variant"
            && selection.strings(languageKeys: ["en-zz", "en-x"])[token] == "English author's default"
            && selection.strings(languageKeys: ["not-english"])[token] == "English author's default"
        let partial = WorkshopPropertyDisplayResolver.Vocabulary(schemaVersion: 1, languages: [
            "en-us": [token: "English fallback", "extra": "English only"],
            "en": [token: "Short English"],
            "fr-fr": [token: "", "different": "French only"]
        ])
        facts["standard-vocabulary-uses-selected-table-and-english-per-token-fallback"] =
            resolver(["en-us"], .init(flat: [token: ""])).string(token).isEmpty
            && WorkshopPropertyDisplayResolver(languageKeys: ["fr-fr"], vocabulary: partial).string(token).isEmpty
            && WorkshopPropertyDisplayResolver(languageKeys: ["fr-fr"], vocabulary: partial).string("extra") == "English only"
            && WorkshopPropertyDisplayResolver(languageKeys: ["en"], vocabulary: partial).string(token) == "Short English"
            && WorkshopPropertyDisplayResolver(languageKeys: ["en-us"], vocabulary: partial).string("different") == "different"
            && WorkshopPropertyDisplayResolver(languageKeys: ["bad-lang"], vocabulary: partial).string("extra") == "English only"
        let equivalentTokens = WorkshopPropertyDisplayResolver.Vocabulary(schemaVersion: 1, languages: [
            "en-us": ["Caf\u{00e9}": "English", "english-only": "Untouched", "empty": ""],
            "fr-fr": ["Cafe\u{0301}": "Fran\u{00e7}ais", "selected-only": "Choisi"]
        ])
        let regional = WorkshopPropertyDisplayResolver(languageKeys: ["fr-ca", "fr", "en-us"], vocabulary: equivalentTokens)
        let authorEmpty = WorkshopPropertyDisplayResolver(localization: .init(flat: ["Cafe\u{0301}": ""]),
            languageKeys: ["fr-ca", "fr", "en-us"], vocabulary: equivalentTokens)
        facts["standard-tables-keep-selected-values-for-canonical-matches-and-fallback-only-for-missing"] =
            regional.string("Caf\u{00e9}").utf8.elementsEqual("Fran\u{00e7}ais".utf8)
            && regional.string("english-only") == "Untouched" && regional.string("empty").isEmpty
            && regional.string("selected-only") == "Choisi" && regional.string("missing") == "missing"
            && authorEmpty.string("Caf\u{00e9}").isEmpty
        let sparse = WorkshopPropertyDisplayResolver.Vocabulary(schemaVersion: 1, languages: [
            "fr-fr": [token: "French"], "en": [:]
        ])
        facts["an-explicit-empty-selected-table-is-not-a-missing-table"] =
            WorkshopPropertyDisplayResolver(languageKeys: ["en", "fr-fr"], vocabulary: sparse).string(token) == token
            && WorkshopPropertyDisplayResolver(languageKeys: ["en-zz", "fr-fr"], vocabulary: sparse).string(token) == token
            && WorkshopPropertyDisplayResolver(languageKeys: ["fr-fr"], vocabulary: sparse).string(token) == "French"
        facts["old-first-table-fallback-is-stable"] = WorkshopPropertyLocalization(flat: nil,
            tables: ["fr-fr": [token: "Français"], "de-de": [token: "Deutsch"]])
                .strings(languageKeys: ["en-us"])[token] == "Deutsch"
        let keys = WorkshopPropertyDisplayResolver.preferredLanguageKeys(preferredLanguages: ["zh_Hant_TW", "en-US"],
            currentIdentifier: "zh_Hant_TW", autoupdatingIdentifier: "en_US")
        facts["ordered-language-candidates-preserved"] = keys == ["zh-hant-tw", "zh", "en-us", "en"]
        facts["static-language-codes-preserve-region-and-locale-fallback"] =
            ["pt-PT", "pt-AO", "nb-NO", "no_NO", "ZH_mo", "  EU-ES ", "vi", "xx", "ja"].map {
                WorkshopPropertyDisplayResolver.languageCode(for: $0)
            } == ["pt-pt", "pt-pt", "nb-no", "nb-no", "zh-cht", "eu-es", "vi-vn", "en-us", "ja-jp"]
        facts["web-language-interface-delegates"] = SteamWorkshopService.wallpaperEngineLanguageCode(for: "zh-Hant-TW") == "zh-cht"
            && SteamWorkshopService.wallpaperEngineLanguageCode(for: "zh-Hans-CN") == "zh-chs"
            && SteamWorkshopService.wallpaperEngineLanguageCode(for: "pt_BR") == "pt-br"
        facts["web-author-table-interface-keeps-input-behavior"] = SteamWorkshopService.webProjectLocalization(from: root)[token] == "Author theme"
        facts["fixture-loads-real-standard-vocabulary"] = WorkshopPropertyDisplayResolver().string("ui_close") != "ui_close"
        func webInputs(_ localization: [String: String]) -> SteamWorkshopService.WebDisplayConditionInputs {
            let localization = WorkshopPropertyLocalization(flat: localization)
            let options = SteamWorkshopService.webPropertyOptions(
                from: [["label": "ui_close", "value": 0]],
                authoredResolver: .init(localization: localization, vocabulary: .empty),
                displayResolver: .init(localization: localization))
            let definition = SteamWorkshopWebPropertyDefinition(key: "mode", title: "Own mode", kind: .combo,
                runtimeType: "combo", order: 0, minimumValue: nil, maximumValue: nil,
                allowsFractionalValues: false, fractionalPrecision: nil, displayCondition: nil,
                directoryMode: nil, fileType: nil, defaultValue: .number(0), options: options)
            return .init(values: ["mode": .number(0)], definitions: [definition])
        }
        let rawWeb = webInputs([:])
        facts["web-standard-token-without-author-map-keeps-old-text-condition"] = rawWeb.comboTextValues["mode"] == "ui_close"
            && SteamWorkshopService.WebDisplayConditionProgram("mode.text == 'ui_close'").evaluate(inputs: rawWeb)
            && !SteamWorkshopService.WebDisplayConditionProgram("mode.text == 'Close'").evaluate(inputs: rawWeb)
        let authoredWeb = webInputs(["ui_close": "Author off"])
        facts["web-explicit-author-label-keeps-old-translated-text-condition"] = authoredWeb.comboTextValues["mode"] == "Author off"
            && SteamWorkshopService.WebDisplayConditionProgram("mode.text == 'Author off'").evaluate(inputs: authoredWeb)
            && !SteamWorkshopService.WebDisplayConditionProgram("mode.text == 'ui_close'").evaluate(inputs: authoredWeb)
        facts["web-hidden-value-condition-remains-numeric"] = rawWeb.values["mode"] == .number(0)
            && authoredWeb.values["mode"] == .number(0)
            && SteamWorkshopService.WebDisplayConditionProgram("mode.value == 0").evaluate(inputs: rawWeb)
            && SteamWorkshopService.WebDisplayConditionProgram("mode.value == 0").evaluate(inputs: authoredWeb)
        let fullTitle = "English title<br/>English help<br/>作者中文标题<br/>中文说明"
        let parsed = SteamWorkshopService.webPropertyDefinitions(projectRoot: ["general": [
            "localization": ["own_title": fullTitle], "properties": [
                "renamed": ["type": "combo", "text": "own_title", "value": "raw-value", "options": [
                    ["label": "ui_close", "value": "raw-value"]]],
                "empty_decoration": ["type": "text", "text": "<img src='https://invalid.example/image.png'>"],
                "pure_rule": ["type": "text", "text": "<hr data-style='author'/>"]
            ]]])
        let full = parsed.first { $0.key == "renamed" }!
        facts["web-display-markup-preserved-separately"] = full.displayTitleMarkup == fullTitle
        facts["web-full-author-title-survives-parser"] = full.displayTitle == "English title\nEnglish help\n作者中文标题\n中文说明"
        facts["web-display-option-keeps-condition-label"] = full.options.first?.label == "ui_close"
            && full.options.first?.displayLabel == WorkshopPropertyDisplayResolver().string("ui_close")
            && full.options.first?.value == .string("raw-value")
        facts["web-decoration-does-not-become-key-title"] = parsed.first { $0.key == "empty_decoration" }?.displayTitle == ""
        let rule = parsed.first { $0.key == "pure_rule" }!
        facts["web-parser-retains-rule-only-markup"] = WorkshopPropertyTextContent(markup: rule.displayTitleMarkup!).segments == [.separator]
        let localized = SteamWorkshopService.webPropertyDefinitions(projectRoot: ["general": [
            "localization": ["zh-cht": ["ui_close": "作者<br>關閉", "suppressed": ""],
                             "zh-chs": ["ui_close": "作者关闭"]],
            "properties": ["localized": ["type": "combo", "text": "ui_close", "value": "", "options": [
                ["label": "ui_close", "value": "matched"],
                ["label": "suppressed", "value": "empty"], ["label": unknown, "value": "raw"]]]]
        ]], languageKeys: ["zh-hant-tw", "zh", "en-us"]).first!
        facts["web-authored-lookup-keeps-legacy-value-and-visible-text"] =
            localized.title == "作者 / 關閉" && localized.displayTitle == "作者\n關閉" &&
            localized.displayTitleMarkup == "作者<br>關閉" &&
            localized.options[0].label == "作者 / 關閉" && localized.options[0].displayLabel == "作者\n關閉" &&
            localized.options[1].label.isEmpty && localized.options[1].displayLabel == "" &&
            localized.options[2].label == unknown && localized.options[2].value == .string("raw")
        let titleInputs: [(String, String?, String, String)] = [
            ("plain_caption", "trimmed", "Café e\u{0301}  🦢", "Café e\u{0301} 🦢"),
            ("cleared_caption", "cleared", "Cleared Caption", ""),
            ("blank_after_entities", "entities", "", "&nbsp;"),
            ("curated_caption", "ui_close", "ui_close", WorkshopPropertyDisplayResolver().string("ui_close")),
            ("fallback_caption", nil, "Fallback Caption", "Fallback Caption")
        ]
        let titleRows: [String: [String: Any]] = Dictionary(uniqueKeysWithValues:
            titleInputs.enumerated().map { index, input in
                var row: [String: Any] = ["type": "bool", "order": index, "value": true]
                if let title = input.1 { row["text"] = title }
                return (input.0, row)
            })
        let titles = SteamWorkshopService.webPropertyDefinitions(projectRoot: ["general": [
            "localization": ["trimmed": " \u{00a0}Café e\u{0301}  🦢 \u{00a0} ", "cleared": "", "entities": "&amp;nbsp;"],
            "properties": titleRows
        ]])
        facts["web-plain-title-and-markup-remain-independent"] = titles.count == titleInputs.count
            && zip(titles, titleInputs).allSatisfy { definition, inputs in
                definition.key == inputs.0 && definition.title.utf8.elementsEqual(inputs.2.utf8)
                    && definition.displayTitle?.utf8.elementsEqual(inputs.3.utf8) == true
            }
        facts["web-title-that-becomes-empty-on-the-second-pass-does-not-use-the-key"] =
            titles.first { $0.key == "blank_after_entities" }?.displayTitleMarkup == "&amp;nbsp;"
        let bridged = NSString(string: "A long literal label still follows the original option protocol.")
        let exactSpellings = SteamWorkshopService.webPropertyOptions(
            from: [
                ["label": "  An ordinary authored option  ", "value": "literal", "condition": "previous.value == 1"],
                ["label": "A  double  space", "value": "spaces"],
                ["label": "Café e\u{0301} 🦢", "value": "unicode"],
                ["label": "<b>Raw</b><br>Words", "value": "markup"],
                ["label": "token", "value": "translated"],
                ["label": "invisible", "value": "empty"],
                ["label": "", "value": "authored-empty"],
                ["label": " ", "value": "one-space"],
                ["label": "A\tB", "value": "tab"],
                ["label": "A\rB", "value": "return"],
                ["label": bridged, "value": "bridged"]
            ],
            authoredResolver: .init(localization: .init(flat: ["token": "Cafe\u{0301}", "invisible": ""]),
                                    vocabulary: .empty),
            displayResolver: .init(localization: .init(flat: ["token": "Café", "invisible": ""]),
                                    vocabulary: .empty))
        let optionSpellings = [
            ("An ordinary authored option", "An ordinary authored option"),
            ("A  double  space", "A double space"),
            ("Café e\u{0301} 🦢", "Café e\u{0301} 🦢"),
            ("Raw / Words", "Raw\nWords"),
            ("Cafe\u{0301}", "Café"),
            ("", ""),
            ("", ""),
            ("", ""),
            ("A\tB", "A B"),
            ("A / B", "A\nB"),
            (bridged as String, bridged as String)
        ]
        facts["web-option-spellings-preserve-author-and-native-text"] =
            exactSpellings.count == optionSpellings.count
            && zip(exactSpellings, optionSpellings).allSatisfy { option, expected in
                option.label.utf8.elementsEqual(expected.0.utf8)
                    && option.displayLabel?.utf8.elementsEqual(expected.1.utf8) == true
            }
            && exactSpellings.first?.displayCondition == "previous.value == 1"
            && exactSpellings.map(\.value) == [
                "literal", "spaces", "unicode", "markup", "translated", "empty",
                "authored-empty", "one-space", "tab", "return", "bridged"
            ].map(SteamWorkshopWebPropertyValue.string)
        let encoded = try JSONEncoder().encode(full)
        let decoded = try JSONDecoder().decode(SteamWorkshopWebPropertyDefinition.self, from: encoded)
        facts["web-cache-roundtrip-preserves-display-and-original-inputs"] = decoded == full
            && decoded.displayTitle == full.displayTitle && decoded.options.first?.label == "ui_close"
        var legacy = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        legacy.removeValue(forKey: "displayTitle")
        legacy.removeValue(forKey: "displayTitleMarkup")
        legacy["options"] = (legacy["options"] as! [[String: Any]]).map { raw in
            var option = raw; option.removeValue(forKey: "displayLabel"); return option
        }
        let old = try JSONDecoder().decode(SteamWorkshopWebPropertyDefinition.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        facts["web-legacy-display-fields-are-optional"] = old.displayTitle == nil && old.displayTitleMarkup == nil
            && old.options.first?.displayLabel == nil && old.options.first?.value == .string("raw-value")
        facts["authored-rules-preserve-order"] = WorkshopPropertyTextContent(markup: "Before<HR data-style='a'/>中文<hr>After").segments
            == [.text("Before"), .separator, .text("中文"), .separator, .text("After")]
        facts["script-style-and-encoded-rules-are-not-rendered-as-rules"] = WorkshopPropertyTextContent(
            markup: "<script>bad<hr></script><style>bad<hr></style><!-- hidden<hr> -->&lt;hr&gt;").segments == [.text("<hr>")]
        facts["plain-multilingual-and-combining-content-unchanged"] =
            WorkshopPropertyDisplayResolver.plainText("  作者 e\u{301} 🦢  ")?.utf8.elementsEqual("作者 e\u{301} 🦢".utf8) == true
            && SteamWorkshopService.normalizedWebDisplayText("作者 e\u{301} 🦢").utf8.elementsEqual("作者 e\u{301} 🦢".utf8)
            && WorkshopPropertyTextContent(markup: "作者 e\u{301} 🦢").segments == [.text("作者 e\u{301} 🦢")]
        facts["plain-layout-and-author-combo-normalization-are-different"] =
            WorkshopPropertyDisplayResolver.plainText("A  B\tC\u{2028}中文") == "A B C\n中文"
            && SteamWorkshopService.normalizedWebDisplayText("A  B\tC\u{2028}中文") == "A  B\tC / 中文"
        let label = "A&#9;&#32;B<br>Mixed&nbsp; é &#9;&#32;w"
        facts["rendered-spacing-keeps-entities-and-non-ascii-lines"] =
            WorkshopPropertyDisplayResolver.plainText(label) == "A B\nMixed é w"
            && WorkshopPropertyTextContent(markup: " <b>A  B</b><hr>\tC\u{2028}Done ").segments
                == [.text("A B"), .separator, .text("C\nDone")]
        let authorBreaks: [(String, String)] = [
            ("A&lt;BR /&gt;中文", "A / 中文"),
            ("First<br&NBSP;/>Cafe\u{0301}<i>! </i>", "First / Cafe\u{0301} !"),
            ("é\u{2028}e\u{0301} &amp;lt;br&amp;gt;", "é"),
            ("Cafe\u{0301}<br>Café<br>End", "Cafe\u{0301} / End"),
            ("<br>", "<br>"),
            ("A<Br title='x'>B", "A B")
        ]
        facts["author-markup-retains-break-entity-and-empty-fallback-semantics"] = authorBreaks.allSatisfy {
            SteamWorkshopService.normalizedWebDisplayText($0.0).utf8.elementsEqual($0.1.utf8)
        }
        let skippedStages: [(String, String)] = [
            ("  Before\t after\u{2028}作者  ", "Before after\n作者"),
            ("<b>Keep</b><br/>中文<style>none</style>", "Keep\n中文"),
            ("&lt;hr&gt;&#33; / &amp;lt; / &amp;#x1f642;", "<hr>! / &lt; / 🙂"),
            ("<div>Cafe&#x301;&nbsp; &#0;</div>", "Cafe\u{301} \u{0}"),
            ("\u{226e}br>\t title", "\u{226e}br> title"),
            ("&#xD800; &#x110000; &amp;amp;#65;", "&#xD800; &#x110000; &amp;#65;")
        ]
        facts["markup-and-entity-passes-keep-the-original-order-and-raw-unicode"] = skippedStages.allSatisfy { raw, expected in
            WorkshopPropertyDisplayResolver.plainText(raw)?.utf8.elementsEqual(expected.utf8) == true
        } && WorkshopPropertyDisplayResolver.plainText("<script>&amp;</script>") == nil
        let firstSpelling = "Cafe\u{0301}"
        let composedSpelling = "Caf\u{00e9}"
        let wide = ["First", firstSpelling] + (0..<64).map { "L\($0)" } + [composedSpelling, "First", "Last"]
        let compact = (["First", firstSpelling] + (0..<64).map { "L\($0)" } + ["Last"]).joined(separator: " / ")
        let repeated = ["First", firstSpelling] + (0..<18).map { "Block \($0)" }
        let duplicate = ["First", composedSpelling] + (0..<18).map { "Block \($0)" }
        facts["wide-author-caption-keeps-ordered-first-byte-spelling"] =
            SteamWorkshopService.normalizedWebDisplayText(wide.joined(separator: "<br />")).utf8.elementsEqual(compact.utf8)
            && SteamWorkshopService.normalizedWebDisplayText((repeated + duplicate).joined(separator: "<br />"))
                .utf8.elementsEqual(repeated.joined(separator: " / ").utf8)
        facts["entity-without-literal-markup-remains-text"] =
            WorkshopPropertyTextContent(markup: "&lt;hr&gt;&#33;").segments == [.text("<hr>!")]
            && SteamWorkshopService.normalizedWebPropertyTitleText("A&amp;B") == "A&B"
        facts["small-label-condenses-but-block-heading-keeps-two-lines"] =
            SteamWorkshopService.normalizedWebPropertyTitleText("<small>First</small><br>Second") == "First"
            && SteamWorkshopService.normalizedWebPropertyTitleText("<h2>First</h2><br>Second<br>Third") == "First / Second"
        facts["rule-only-text-survives"] = WorkshopPropertyTextContent(markup: "<hr />").segments == [.separator]
        facts["rule-attributes-can-contain-quoted-greater-than"] = WorkshopPropertyTextContent(markup: "<HR title='x > y' />").segments == [.separator]
        let work = URL(fileURLWithPath: CommandLine.arguments[2])
        let raw: [String: Any] = ["type": "scene", "general": ["localization": languageTables, "properties": [
            "renamed_key": ["type": "combo", "text": token, "value": "ui_hidden_original", "condition": "gate.value == true",
                "options": [["label": "ui_close", "value": "ui_hidden_original"]]],
            "gate": ["type": "bool", "text": token, "value": true]]]]
        try JSONSerialization.data(withJSONObject: raw).write(to: work.appendingPathComponent("project.json"))
        let project = try SceneProjectLoader().load(from: work)
        let definition = project.userProperties.definitions.first { $0.key == "renamed_key" }!
        let imported = resolver(["zh-hans-cn"], project.propertyDisplayLocalization)
        facts["project-captures-author-table-without-translating-catalog"] = imported.string(definition.title) == "作者简体"
            && definition.title == token && definition.key == "renamed_key"
        facts["condition-default-and-hidden-value-stay-raw"] = definition.displayCondition == "gate.value == true"
            && definition.defaultValue == .string("ui_hidden_original") && definition.options.first?.value == .string("ui_hidden_original")
            && definition.options.first?.label == "ui_close"
        facts["same-token-cross-type-is-display-only"] = project.userProperties.definitions.allSatisfy { imported.string($0.title) == "作者简体" }
            && Set(project.userProperties.definitions.map(\.kind)) == [.combo, .bool]
        facts["missing-vocabulary-is-local-raw-fallback"] = WorkshopPropertyDisplayResolver(languageKeys: ["en-us"], vocabulary: .empty).string(token) == token
        print(String(decoding: try JSONSerialization.data(withJSONObject: facts), as: UTF8.self))
    }
}
'''


class WorkshopPropertyDisplayLocalizationTests(unittest.TestCase):
    def test_curated_resource_contract(self):
        def unique_object(pairs):
            result = {}
            for key, value in pairs:
                self.assertNotIn(key, result, f'duplicate resource key: {key}')
                result[key] = value
            return result
        resource = json.loads(RESOURCE.read_text(), object_pairs_hook=unique_object)
        self.assertEqual(resource['schemaVersion'], 1)
        self.assertEqual(set(resource['languages']), {'en-us', 'zh-chs', 'zh-cht', 'de-de', 'fr-fr', 'ru-ru'})
        english = resource['languages']['en-us']
        self.assertGreaterEqual(len(english), 15)
        self.assertEqual(resource['languages']['zh-chs']['ui_editor_properties_pivot_offset_x'], '水平轴心偏移')
        self.assertEqual(resource['languages']['zh-chs']['ui_editor_properties_proportional_size'], '保持宽高比')
        for language, entries in resource['languages'].items():
            self.assertEqual(set(entries), set(english), language)
            for token, text in entries.items():
                self.assertTrue(token.startswith('ui_'))
                self.assertIsInstance(text, str)
                self.assertTrue(text.strip())
                self.assertNotIn('<', text)
        # Resource keys name display tokens; never wallpaper/property identity.
        self.assertEqual(set(resource), {'schemaVersion', 'languages'})

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler required')
    def test_resolver_web_interfaces_and_real_project_import(self):
        normalization = NORMALIZATION.read_text()
        signatures = ['    nonisolated static func webProjectLocalization(',
            '    nonisolated static func wallpaperEngineLanguageCode(',
            '    nonisolated static func normalizedWebDisplayText(', '    private nonisolated static func normalizedWebDisplaySegments(',
            '    private nonisolated static func collapseRepeatedWebDisplaySegments(',
            '    nonisolated static func normalizedWebPropertyTitleText(']
        methods = [method_body(normalization, s) for s in signatures]
        methods.extend(method_body(normalization, s) for s in [
            '    nonisolated static func normalizedWebDirectoryMode(',
            '    nonisolated static func normalizedWebPropertyFileType('])
        definitions = NORMALIZATION.with_name('SteamWorkshopService+WebPropertyDefinitions.swift').read_text()
        methods.extend(method_body(definitions, s) for s in [
            '    nonisolated static func webPropertyDefinitions(', '    nonisolated static func trimmedNonEmptyString(',
            '    private nonisolated static func authoredWebSliderStep('])
        source = PROBE.replace('__WEB_METHODS__', '\n'.join(methods))
        with tempfile.TemporaryDirectory(prefix='mwx-property-display-') as directory:
            work = Path(directory)
            (work / RESOURCE.name).write_bytes(RESOURCE.read_bytes())
            probe = work / 'Probe.swift'
            probe.write_text(source)
            binary = work / 'probe'
            inputs = [RESOLVER, SCENE / 'Format/SceneProject.swift', SCENE / 'Format/SceneCompatibilityContext.swift',
                SCENE / 'Systems/Properties/SceneUserProperty.swift', SCENE / 'Systems/Properties/SceneUserPropertyDefinitionParser.swift',
                NORMALIZATION.with_name('SteamWorkshopService+WebPropertyParsing.swift'),
                NORMALIZATION.with_name('SteamWorkshopWebPropertyModels.swift'),
                NORMALIZATION.with_name('SteamWorkshopService+WebDisplayConditionSupport.swift'),
                NORMALIZATION.with_name('SteamWorkshopService+WebDisplayConditionParsing.swift')]
            build = subprocess.run(['swiftc', '-parse-as-library', *map(str, inputs), str(probe),
                '-module-cache-path', str(work / 'cache'), '-o', str(binary)], capture_output=True, text=True, timeout=90)
            self.assertEqual(build.returncode, 0, build.stderr)
            run = subprocess.run([str(binary), str(RESOURCE), str(work)], capture_output=True, text=True, timeout=30)
            self.assertEqual(run.returncode, 0, run.stderr)
            for name, passed in json.loads(run.stdout).items():
                with self.subTest(name=name):
                    self.assertTrue(passed)
