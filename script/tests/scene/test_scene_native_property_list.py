#!/usr/bin/env python3
"""Execute the native Scene list with production context/conditions and service leaves."""
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

from script.tests.support.native_app_harness import prepare_native_app, run_native_app
from script.tests.scene.test_scene_property_live_routing import method_body
from script.tests.ui.test_video_thumbnail_prefetch import SWIFT_ISOLATION_FLAGS

ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / 'MyWallpaperX/Modules/SteamWorkshop'
SERVICE = MODULE / 'Scene/SteamWorkshopService+SceneProperties.swift'
EDITOR = MODULE / 'Properties/SteamWorkshopScenePropertyEditorView.swift'
NORMALIZATION = MODULE / 'Web/Core/SteamWorkshopService+WebPropertyNormalizationSupport.swift'


STUBS = r'''
import AppKit
import Combine
@discardableResult @MainActor func presentAppAlert(_ alert: NSAlert, in window: NSWindow?,
    completion: ((NSApplication.ModalResponse) -> Void)? = nil) -> NSWindow {
    // Dialog recording leaf only; the real centered presenter has its own gate.
    alert.beginSheetModal(for: window!, completionHandler: completion)
    return alert.window
}
struct SteamWorkshopDownloadRecord {
    let id: String; let title: String
    var folderURL = URL(fileURLWithPath: "/fixture")
    var updatedAt = Date(timeIntervalSince1970: 0)
}
struct ResolvedWebStaticContentSummary {
    let referencesSchemeColorUserProperty = false
    let hasUncertainUserPropertyUsage = true
}
@MainActor final class SceneDaemonClient {
    static let shared = SceneDaemonClient()
    func preparedCallbackPropertyKeys(for recordID: String, source: ScenePreparedCallbackPropertyReachability.Source?) -> Set<String> { [] }
    func updatePresentation(_ value: ScenePlaybackPresentation, recordID: String) {}
}
struct NativeWebDescriptor {
    let propertyDefinitions: [SteamWorkshopWebPropertyDefinition]
    let staticContentSummary = ResolvedWebStaticContentSummary()
}
@MainActor final class PickerProbe: NSOpenPanel {
    static var opened: [PickerProbe] = []
    private var reply: ((NSApplication.ModalResponse) -> Void)?
    var cancellations = 0
    override var url: URL? { URL(fileURLWithPath: "/own/selected.png") }
    override func runModal() -> NSApplication.ModalResponse { .OK }
    override func beginSheetModal(for window: NSWindow, completionHandler handler: @escaping (NSApplication.ModalResponse) -> Void) {
        reply = handler
        Self.opened.append(self)
    }
    override func cancel(_ sender: Any?) { cancellations += 1 }
    func finish(_ response: NSApplication.ModalResponse) { reply?(response) }
}
@MainActor final class ColorDropInfo: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggedImageLocation: NSPoint { draggingLocation }
    nonisolated var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    init(well: NSColorWell, color: NSColor) {
        draggingDestinationWindow = well.window
        draggingLocation = well.convert(NSPoint(x: well.bounds.midX, y: well.bounds.midY), to: nil)
        draggingPasteboard = NSPasteboard(name: .init("com.songziqiang.MyWallpaperX.Debug.ColorDrop." + UUID().uuidString))
        super.init()
        precondition(draggingPasteboard.writeObjects([color]))
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override nonisolated func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        for (offset, object) in (draggingPasteboard.readObjects(forClasses: classes, options: searchOptions) ?? []).enumerated() {
            guard let writer = object as? NSPasteboardWriting else { continue }
            let item = NSDraggingItem(pasteboardWriter: writer)
            item.setDraggingFrame(NSRect(x: draggingLocation.x, y: draggingLocation.y, width: 10, height: 10), contents: nil)
            var stop = ObjCBool(false)
            block(item, offset, &stop)
            if stop.boolValue { break }
        }
    }
}
@MainActor final class SteamWorkshopService {
    static let shared = SteamWorkshopService()
    let objectWillChange = ObservableObjectPublisher()
    let defaults = UserDefaults(suiteName: "com.songziqiang.MyWallpaperX.Debug.NativeProperties." + UUID().uuidString)!
    var overrides: [String: SceneUserPropertyValue] = [:]
    var events: [(String, SceneUserPropertyValue)] = []
    var textureURL: URL?
    var shortcutConfiguration: ScenePlaybackShortcutConfiguration = .empty
    var shortcutEvents: [(String, URL?)] = []
    var shortcutReplies: [@MainActor (ScenePlaybackShortcutUpdateOutcome) -> Void] = []
    var textureReplies: [@MainActor (ScenePlaybackTextureUpdateOutcome) -> Void] = []
    var resetReplies: [@MainActor (ScenePlaybackTextureUpdateOutcome) -> Void] = []
    var downloadError: String?
    var resetDefaults: [String: SceneUserPropertyValue] = [:]
    var webDescriptor: NativeWebDescriptor?
    var webValues: [String: SteamWorkshopWebPropertyValue] = [:]
    var webEvents: [(String, SteamWorkshopWebPropertyValue)] = []
    var webPreviews: [(String, SteamWorkshopWebPropertyValue)] = []
    var webResetCount = 0
    func updateWebAudioListening(_ enabled: Bool, recordID: String) {}
    func resolvedWebProjectDescriptor(for record: SteamWorkshopDownloadRecord) -> NativeWebDescriptor? { webDescriptor }
    func effectiveWebPropertyValues(for record: SteamWorkshopDownloadRecord, descriptor: NativeWebDescriptor) -> [String: SteamWorkshopWebPropertyValue] { webValues }
    func resetWebPropertyValues(for record: SteamWorkshopDownloadRecord) {
        webResetCount += 1
        setWebPropertyAudioListening(true, for: record.id)
        webValues = Dictionary(uniqueKeysWithValues: (webDescriptor?.propertyDefinitions ?? []).map { ($0.key, $0.defaultValue) })
    }
    func previewWebPropertyValue(_ value: SteamWorkshopWebPropertyValue, for definition: SteamWorkshopWebPropertyDefinition,
                                 record: SteamWorkshopDownloadRecord) { webPreviews.append((definition.key, value)) }
    func updateWebPropertyValue(_ value: SteamWorkshopWebPropertyValue, for definition: SteamWorkshopWebPropertyDefinition,
                                record: SteamWorkshopDownloadRecord) {
        webEvents.append((definition.key, value)); webValues[definition.key] = value
    }
    static func effectiveWebSliderPrecision(for definition: SteamWorkshopWebPropertyDefinition) -> Int? { definition.fractionalPrecision }
    func scenePropertyOverrides(for record: SteamWorkshopDownloadRecord) -> [String: SceneUserPropertyValue] { overrides }
    func storedSceneShortcutConfiguration(for record: SteamWorkshopDownloadRecord) -> ScenePlaybackShortcutConfiguration { shortcutConfiguration }
    func sceneShortcutReference(forKey key: String, record: SteamWorkshopDownloadRecord) -> ScenePlaybackShortcutReference? { shortcutConfiguration.references[key] }
    func updateSceneShortcutPropertyURL(_ url: URL?, definition: SceneUserPropertyDefinition,
                                      record: SteamWorkshopDownloadRecord, completion: @escaping @MainActor (ScenePlaybackShortcutUpdateOutcome) -> Void) {
        shortcutEvents.append((definition.key, url)); shortcutReplies.append(completion)
    }
    func updateScenePropertyValue(_ value: SceneUserPropertyValue, definition: SceneUserPropertyDefinition,
                                  record: SteamWorkshopDownloadRecord) {
        events.append((definition.key, value))
        overrides[definition.key] = value
        objectWillChange.send()
    }
    func resetScenePropertyValues(for record: SteamWorkshopDownloadRecord,
                                  defaultValues: [String: SceneUserPropertyValue], completion: @escaping @MainActor (ScenePlaybackTextureUpdateOutcome) -> Void) {
        _ = updateScenePresentation(for: record) { $0 = .init() }
        resetDefaults = defaultValues
        resetReplies.append(completion)
    }
    func finishReset(_ outcome: ScenePlaybackTextureUpdateOutcome) {
        if outcome == .applied { overrides = [:]; objectWillChange.send() }
        resetReplies.removeFirst()(outcome)
    }
    func resolvedSceneTexturePropertyURL(forKey key: String, record: SteamWorkshopDownloadRecord) -> URL? { textureURL }
    func updateSceneTexturePropertyURL(_ url: URL?, definition: SceneUserPropertyDefinition,
                                      record: SteamWorkshopDownloadRecord, completion: @escaping @MainActor (ScenePlaybackTextureUpdateOutcome) -> Void) {
        textureReplies.append(completion)
    }
}
'''

HARNESS = r'''
extension NSCollectionView {
    var itemCount: Int { numberOfItems(inSection: 0) }
    func scrollToRow(_ row: Int) {
        scrollToItems(at: [IndexPath(item: row, section: 0)], scrollPosition: .nearestHorizontalEdge)
    }
    func realizedCell(_ row: Int) -> NSView {
        scrollToRow(row)
        layoutSubtreeIfNeeded()
        window?.contentView?.layoutSubtreeIfNeeded()
        window?.displayIfNeeded()
        guard let cell = item(at: IndexPath(item: row, section: 0))?.view else { fatalError("item not realized \(row)") }
        return cell
    }
    func frameForItem(_ row: Int) -> NSRect {
        collectionViewLayout!.layoutAttributesForItem(at: IndexPath(item: row, section: 0))!.frame
    }
}
@main enum NativeListProbe {
    @MainActor static func main() {
        _ = NSApplication.shared
        let service = SteamWorkshopService.shared
        let record = SteamWorkshopDownloadRecord(id: "own", title: "own")
        func definition(_ key: String, _ kind: SceneUserPropertyKind, _ value: SceneUserPropertyValue?,
                        title: String? = nil, condition: String? = nil,
                        options: [SceneUserPropertyOption] = []) -> SceneUserPropertyDefinition {
            .init(key: key, title: title ?? key, kind: kind, runtimeType: kind.rawValue,
                order: 0, index: nil, minimumValue: kind == .slider ? -1 : nil,
                maximumValue: kind == .slider ? 1 : nil, stepValue: kind == .slider ? 0.25 : nil,
                allowsFractionalValues: kind == .slider, fractionalPrecision: 2,
                displayCondition: condition, defaultValue: value, options: options)
        }
        let definitions = [
            definition("master", .bool, .bool(false)),
            definition("rate", .slider, .number(0.5)),
            definition("format", .textInput, .string("HH:mm")),
            definition("extra", .textInput, .string("hidden"), condition: "master.value == true"),
            definition("choice", .combo, .string("A"), options: [
                .init(label: "same", value: .string("A"), displayCondition: nil),
                .init(label: "same", value: .string("B"), displayCondition: nil),
                .init(label: "conditional", value: .string("C"), displayCondition: "master.value")]),
            definition("tint", .color, .string("#f60")),
            definition("cover", .sceneTexture, .string("")),
            definition("note", .text, nil, title: String(repeating: "长说明 ", count: 60)),
            definition("section", .group, nil, title: "<b>Group</b>"),
            definition("neighbor", .textInput, .string("untouched")),
        ]
        let catalog = SceneUserPropertyCatalog(definitions: definitions)
        let context = SteamWorkshopScenePropertyContext(catalog: catalog,
            actionableKeys: Set(definitions.map(\.key)), effectiveValues: catalog.defaultValues)
        let editor = SteamWorkshopScenePropertyEditorView(record: record, context: context)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 520),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = editor
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        func descendants<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, type) }
        }
        let table = descendants(editor, NSCollectionView.self).first!
        let scroll = descendants(editor, NSScrollView.self).first!
        func row(_ key: String) -> Int {
            for row in 0..<table.itemCount {
                let cell = table.realizedCell(row)
                if descendants(cell, NSTextField.self).contains(where: { $0.stringValue == key }) { return row }
            }
            fatalError("missing row \(key)")
        }
        func control<T: NSView>(_ key: String, _ type: T.Type) -> T {
            let index = row(key); table.scrollToRow(index); table.layoutSubtreeIfNeeded()
            return descendants(table.realizedCell(index), type).first!
        }
        let collapsedCount = table.itemCount
        let group = control("Group", NSButton.self)
        let beforeDisclosure = service.events.count
        let groupY = group.convert(.zero, to: scroll).y
        precondition(group.state == .off, "an authored group is closed on entry")
        group.performClick(nil)
        precondition(group.state == .on && table.itemCount == collapsedCount + 1,
            "the group exposes its own member on click")
        precondition(abs(group.convert(.zero, to: scroll).y - groupY) < 1,
            "opening a group keeps its heading at the same scroll position")
        group.performClick(nil)
        precondition(table.itemCount == collapsedCount && service.events.count == beforeDisclosure,
            "closing the group changes only presentation")
        group.performClick(nil)
        precondition(control("neighbor", NSTextField.self).stringValue == "neighbor",
            "the author member is realizable on reopening")
        let initialCount = table.itemCount
        let valueCell = table.realizedCell(row("rate"))
        let numeric = descendants(valueCell, NSTextField.self).first { $0.isEditable }!
        let rateSlider = descendants(valueCell, WorkshopPropertySlider.self).first!
        func enterRate(_ input: String) {
            let notification = Notification(name: NSControl.textDidBeginEditingNotification, object: numeric)
            numeric.delegate?.controlTextDidBeginEditing?(notification)
            numeric.stringValue = input
            let eventsBeforeTyping = service.events.count
            numeric.delegate?.controlTextDidChange?(notification)
            precondition(service.events.count == eventsBeforeTyping, "partial number input does not submit")
            numeric.delegate?.controlTextDidEndEditing?(
                Notification(name: NSControl.textDidEndEditingNotification, object: numeric))
        }
        let beforeNumber = service.events.count
        enterRate("0.64")
        precondition(rateSlider.doubleValue == 0.75 && service.events.count == beforeNumber + 1
            && service.events.last?.1 == .number(0.75), "hand entry uses the authored fractional step and commits once")
        enterRate("-3")
        precondition(rateSlider.doubleValue == -1 && service.events.last?.1 == .number(-1),
            "hand entry clamps to the slider range")
        let beforeInvalid = service.events.count
        enterRate("NaN")
        precondition(service.events.count == beforeInvalid && rateSlider.doubleValue == -1
            && numeric.stringValue == String(format: "%.2f", locale: Locale.current, -1.0),
            "invalid input restores the accepted number without writing a property")
        enterRate("0.5")
        let toggle = control("master", NSButton.self)
        let formatField = descendants(table.realizedCell(row("format")), NSTextField.self).first { $0.isEditable }!
        precondition(formatField.superview is WallpaperFormFieldSurface && !formatField.isBezeled && !formatField.drawsBackground,
            "ordinary Scene string input keeps its native editor in the shared translucent surface")
        precondition(window.makeFirstResponder(formatField))
        let textEditor = formatField.currentEditor() as! NSTextView
        textEditor.setSelectedRange(NSRange(location: 2, length: 0))
        let textDelegate = formatField.delegate!
        textDelegate.controlTextDidBeginEditing?(Notification(name: NSControl.textDidBeginEditingNotification, object: formatField))
        let beforeComposition = service.events.count
        textEditor.setMarkedText("中", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        textEditor.didChangeText()
        precondition(textEditor.hasMarkedText() && service.events.count == beforeComposition, "marked text is not a committed value")
        textEditor.unmarkText()
        textEditor.didChangeText()
        precondition(service.events.last?.1 == .string(formatField.stringValue) && formatField.stringValue.contains("中"),
            "committed composition must reach the original field")
        textEditor.setSelectedRange(NSRange(location: 2, length: 0))
        toggle.state = .on
        toggle.sendAction(toggle.action, to: toggle.target)
        precondition(table.itemCount == initialCount + 1, "conditional insert")
        precondition(formatField.currentEditor() === textEditor && textEditor.selectedRange().location == 2,
            "unrelated insert must preserve field editor/caret")
        precondition(service.events.last?.0 == "master" && service.events.last?.1 == .bool(true))
        textEditor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        precondition((window.firstResponder as? NSTextView)?.string == "hidden",
            "actual text-editor Tab command must focus the next property")
        (window.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        precondition(formatField.currentEditor() != nil,
            "actual text-editor Shift-Tab must return to the previous property")
        precondition(editor.focusNextPropertyControl(from: window.firstResponder, reverse: false), "forward virtual key traversal")
        for _ in 0..<12 {
            let responder = window.firstResponder as? NSTextView
            if responder?.string == "untouched" { break }
            precondition(editor.focusNextPropertyControl(from: window.firstResponder, reverse: false))
        }
        precondition((window.firstResponder as? NSTextView)?.string == "untouched", "offscreen input must receive focus")
        let shiftedEditor = window.firstResponder as! NSTextView
        let shiftedField = shiftedEditor.delegate as! NSTextField
        shiftedEditor.setSelectedRange(NSRange(location: 2, length: 0))
        for enabled in [false, true, false, true] {
            service.overrides["master"] = .bool(enabled)
            service.objectWillChange.send()
            for _ in 0..<5 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001)) }
            precondition(table.itemCount == initialCount + (enabled ? 1 : 0))
            precondition(shiftedField.currentEditor() === shiftedEditor && window.firstResponder === shiftedEditor,
                "inserting/removing before focused definition must preserve its field editor")
            precondition(shiftedEditor.selectedRange().location == 2 && shiftedEditor.string == "untouched",
                "index-path shifts must preserve caret and logical value")
        }
        shiftedEditor.insertText("Z", replacementRange: NSRange(location: 2, length: 0))
        shiftedEditor.didChangeText()
        precondition(service.events.last?.0 == "neighbor" && service.events.last?.1 == .string("unZtouched"),
            "after index-path shifts an edit must target the original definition")
        precondition(editor.focusNextPropertyControl(from: window.firstResponder, reverse: true), "reverse virtual key traversal")
        let first = table.realizedCell(0)
        let firstSwitch = descendants(first, NSButton.self).first!
        precondition(!editor.focusNextPropertyControl(from: firstSwitch, reverse: true), "first row must return keyboard ownership to chrome")
        let last = table.realizedCell(table.itemCount - 1)
        let lastField = descendants(last, NSTextField.self).first { $0.isEditable }!
        precondition(!editor.focusNextPropertyControl(from: lastField, reverse: false), "last row must return keyboard ownership to chrome")
        let popup = control("choice", NSPopUpButton.self)
        precondition(popup.numberOfItems == 3, "duplicate labels must not collapse values")
        popup.selectItem(at: 1); popup.sendAction(popup.action, to: popup.target)
        precondition(service.events.last?.0 == "choice" && service.events.last?.1 == .string("B"))
        let slider = control("rate", WorkshopPropertySlider.self)
        let beforeQuantizedEcho = service.events.count
        slider.doubleValue = 0.62; slider.sendAction(slider.action, to: slider.target)
        precondition(service.events.count == beforeQuantizedEcho && slider.doubleValue == 0.5,
            "raw movement quantized to the accepted value must snap without another Scene submission")
        slider.doubleValue = 0.26; slider.sendAction(slider.action, to: slider.target)
        slider.doubleValue = 0.62; slider.sendAction(slider.action, to: slider.target)
        slider.doubleValue = 0.74; slider.sendAction(slider.action, to: slider.target)
        precondition(service.events.suffix(2).map(\.1) == [.number(0.5), .number(0.75)], "continuous Scene step")
        let afterQuantizedChange = service.events.count
        slider.doubleValue = 0.76; slider.sendAction(slider.action, to: slider.target)
        precondition(service.events.count == afterQuantizedChange && slider.doubleValue == 0.75,
            "a new raw value in the same step must not repeat the accepted Scene edit")
        let bounds = slider.convert(slider.bounds, to: scroll.contentView)
        precondition(bounds.minX >= 0 && bounds.maxX <= scroll.contentView.bounds.width + 0.5, "control clipping")
        let note = row(String(repeating: "长说明 ", count: 60).trimmingCharacters(in: .whitespaces))
        precondition(table.frameForItem(note).height > 40, "wrapped explanation height")
        let before = service.events.count
        let delegate = formatField.delegate!
        delegate.controlTextDidBeginEditing?(Notification(name: NSControl.textDidBeginEditingNotification, object: formatField))
        formatField.stringValue = "HH:mm:ss"
        delegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: formatField))
        precondition(service.events.count == before + 1 && service.events.last?.1 == .string("HH:mm:ss"))
        let reset = descendants(editor, NSButton.self).first { $0.title == String(localized: "Restore Defaults") }!
        let well = control("tint", NSColorWell.self)
        let beforeDrop = service.events.count
        let drop = ColorDropInfo(well: well, color: NSColor(deviceRed: 0.4, green: 0.5, blue: 0.6, alpha: 1))
        let enteredDrop = well.draggingEntered(drop)
        let preparedDrop = well.prepareForDragOperation(drop)
        print("native drag preparation", enteredDrop.rawValue, preparedDrop)
        fflush(stdout)
        precondition(preparedDrop && NSColor(from: drop.draggingPasteboard) != nil)
        let acceptedDrop = well.performDragOperation(drop)
        well.concludeDragOperation(drop)
        print("inactive color drop", acceptedDrop, "event delta", service.events.count - beforeDrop)
        fflush(stdout)
        precondition(acceptedDrop && service.events.count == beforeDrop + 1 && service.events.last?.1 == .string("0.400000 0.500000 0.600000"),
            "native inactive drop must publish exactly one color")
        well.activate(true)
        well.color = NSColor(deviceRed: 0.1, green: 0.2, blue: 0.3, alpha: 1)
        well.sendAction(well.action, to: well.target)
        precondition(service.events.last?.0 == "tint" && service.events.last?.1 == .string("0.100000 0.200000 0.300000"))
        reset.performClick(nil)
        service.finishReset(.applied)
        precondition(service.resetDefaults == catalog.defaultValues)
        let afterReset = service.events.count
        delegate.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: formatField))
        precondition(service.events.count == afterReset && service.overrides.isEmpty, "late end edit cannot undo reset")
        well.sendAction(well.action, to: well.target)
        precondition(service.events.count == afterReset, "inactive color reply cannot undo reset")
        precondition(table.itemCount == initialCount, "conditional removal after reset")
        service.overrides["cover"] = .string("same-path")
        service.objectWillChange.send()
        for _ in 0..<5 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001)) }
        let textureCell = table.realizedCell(row("cover"))
        let clear = descendants(textureCell, NSButton.self).first { $0.toolTip == String(localized: "Restore Author’s Default Textures") }!
        clear.performClick(nil)
        service.textureURL = URL(fileURLWithPath: "/own/restored.png")
        service.textureReplies.removeFirst()(.applied)
        precondition(descendants(textureCell, NSTextField.self).contains { $0.stringValue == "restored.png" },
            "same override resource receipt must refresh readiness")
        let preserved = service.events.count
        window.contentView = nil
        delegate.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: formatField))
        precondition(service.events.count == preserved, "closed editor late event")
        window.close()
        service.overrides = [:]
        service.events = []
        for (unknownKey, runtimeType, gateKey, condition) in [
            ("unknownAction", "own-private-shortcut-like", "gate", "gate.value"),
            ("renamedResource", "futureResourceChooser", "renamedGate", "!(!renamedGate.value)")
        ] {
            let note = String(repeating: "作者只读说明 ", count: 40).trimmingCharacters(in: .whitespaces)
            let machineKey = "https://example.invalid/" + String(repeating: "technical_resource_identifier_", count: 20)
            let catalog = SceneUserPropertyDefinitionParser().parse(properties: [
                "before": ["type": "textinput", "text": "before", "value": "before", "order": 0],
                unknownKey: ["type": runtimeType, "text": "<b>作者动作</b>", "value": "original", "order": 1],
                "missingType": ["type": "", "text": "<p>\(note)</p>", "value": "", "order": 2],
                "conditionalUnknown": ["type": "futuretype", "text": "条件未知项", "value": true,
                    "condition": condition, "order": 3],
                "after": ["type": "textinput", "text": "after", "value": "after", "order": 4],
                gateKey: ["type": "bool", "text": gateKey, "value": true, "order": 5],
                machineKey: ["type": "", "text": "<a href='https://example.invalid/'><img src='https://example.invalid/image.png'></a>",
                    "value": "", "order": 6]
            ])
            service.overrides = [unknownKey: .string("persisted-unknown")]
            let saved = service.overrides
            let context = SteamWorkshopScenePropertyContext(catalog: catalog,
                actionableKeys: ["before", "after", gateKey, unknownKey],
                effectiveValues: catalog.effectiveValues(overrides: saved))
            precondition(context.definitions.count == 7 && context.actionableDefinitions.count == 3,
                "unknown definitions must remain read-only even when a binding names their key")
            let view = SteamWorkshopScenePropertyEditorView(record: record, context: context)
            let owner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 240),
                styleMask: [.titled], backing: .buffered, defer: false)
            owner.contentView = view; owner.makeKeyAndOrderFront(nil); view.layoutSubtreeIfNeeded()
            let list = descendants(view, NSCollectionView.self).first!
            precondition(list.itemCount == 7)
            for (row, expected) in [
                (1, "作者动作\n" + String(localized: "Unsupported type: \(runtimeType.lowercased())")),
                (2, note + "\n" + String(localized: "Missing Type")), (3, "条件未知项\n" + String(localized: "Unsupported type: \("futuretype")")),
                (6, String(localized: "Unnamed Property") + "\n" + String(localized: "Missing Type"))
            ] {
                let cell = list.realizedCell(row)
                let labels = descendants(cell, NSTextField.self)
                precondition(labels.count == 1 && labels[0].stringValue == expected && !labels[0].isEditable,
                    "unknown row \(row) must preserve the author title and explain its actual type: \(labels.map(\.stringValue)) expected \(expected)")
                precondition(descendants(cell, NSButton.self).isEmpty && descendants(cell, NSSlider.self).isEmpty
                    && descendants(cell, NSColorWell.self).isEmpty && descendants(cell, NSPopUpButton.self).isEmpty,
                    "unknown type names must not infer an editing or resource control")
            }
            precondition(list.frameForItem(2).height > 40, "long author text and status must wrap")
            let beforeField = descendants(list.realizedCell(0), NSTextField.self).first { $0.isEditable }!
            precondition(owner.makeFirstResponder(beforeField))
            (beforeField.currentEditor() as! NSTextView).doCommand(by: #selector(NSResponder.insertTab(_:)))
            precondition((owner.firstResponder as? NSTextView)?.string == "after", "Tab must skip read-only unknown rows")
            precondition(service.events.isEmpty && service.overrides == saved && service.textureReplies.isEmpty,
                "projecting, scrolling and focusing unknown rows must not save or submit values")
            let gate = descendants(list.realizedCell(5), NSButton.self).first!
            gate.state = .off; gate.sendAction(gate.action, to: gate.target)
            precondition(list.itemCount == 6 && service.events.count == 1 && service.events[0].0 == gateKey,
                "unknown visibility must use the original condition program without dispatching its value")
            owner.contentView = nil; owner.close()
            let onlyCatalog = SceneUserPropertyCatalog(definitions: catalog.definitions.filter {
                $0.key == unknownKey || $0.key == "missingType" || $0.key == machineKey
            })
            let onlyContext = SteamWorkshopScenePropertyContext(catalog: onlyCatalog,
                actionableKeys: [], effectiveValues: onlyCatalog.effectiveValues(overrides: service.overrides))
            for _ in 0..<2 {
                let only = SteamWorkshopScenePropertyEditorView(record: record, context: onlyContext)
                let onlyOwner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 240),
                    styleMask: [.titled], backing: .buffered, defer: false)
                onlyOwner.contentView = only; onlyOwner.makeKeyAndOrderFront(nil); only.layoutSubtreeIfNeeded()
                let onlyList = descendants(only, NSCollectionView.self).first!
                precondition(onlyList.itemCount == 3 && descendants(only, NSButton.self).first { $0.title == String(localized: "Restore Defaults") }?.isEnabled == false,
                    "unknown-only presentations must show their rows with the reset action disabled")
                precondition(descendants(only, NSTextField.self).allSatisfy { !$0.isEditable })
                onlyOwner.contentView = nil; onlyOwner.close()
            }
            precondition(service.events.count == 1 && service.overrides[unknownKey] == saved[unknownKey]
                && service.resetReplies.isEmpty && service.textureReplies.isEmpty,
                "closing and reopening read-only rows must preserve unknown values without submission")
            service.overrides = [:]; service.events = []
            let dependentCatalog = SceneUserPropertyDefinitionParser().parse(properties: [
                unknownKey: ["type": runtimeType, "text": "只读条件项", "value": "original",
                    "condition": condition, "order": 0],
                gateKey: ["type": "bool", "text": gateKey, "value": true, "condition": condition, "order": 1]
            ])
            func dependentContext() -> SteamWorkshopScenePropertyContext {
                SteamWorkshopScenePropertyContext(catalog: dependentCatalog, actionableKeys: [],
                    effectiveValues: dependentCatalog.effectiveValues(overrides: service.overrides))
            }
            let dependent = SteamWorkshopScenePropertyEditorView(record: record, context: dependentContext())
            let dependentOwner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 240),
                styleMask: [.titled], backing: .buffered, defer: false)
            dependentOwner.contentView = dependent; dependentOwner.makeKeyAndOrderFront(nil); dependent.layoutSubtreeIfNeeded()
            let dependentList = descendants(dependent, NSCollectionView.self).first!
            precondition(dependentContext().actionableDefinitions.isEmpty && dependentList.itemCount == 2,
                "condition-only controllers remain actual editor controls")
            let dependentGate = descendants(dependentList.realizedCell(1), NSButton.self).first!
            dependentGate.state = .off; dependentGate.sendAction(dependentGate.action, to: dependentGate.target)
            precondition(dependentList.itemCount == 0 && service.overrides[gateKey] == .bool(false),
                "a controller may hide itself and its unknown dependent")
            dependentOwner.contentView = nil; dependentOwner.close()
            let reopened = SteamWorkshopScenePropertyEditorView(record: record, context: dependentContext())
            let reopenedOwner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 240),
                styleMask: [.titled], backing: .buffered, defer: false)
            reopenedOwner.contentView = reopened; reopenedOwner.makeKeyAndOrderFront(nil); reopened.layoutSubtreeIfNeeded()
            let reopenedList = descendants(reopened, NSCollectionView.self).first!
            let recover = descendants(reopened, NSButton.self).first { $0.title == String(localized: "Restore Defaults") }!
            precondition(reopenedList.itemCount == 0 && !recover.isHidden,
                "reset must remain available after all condition-only rows hide and the panel reopens")
            recover.performClick(nil); service.finishReset(.applied)
            precondition(reopenedList.itemCount == 2 && service.overrides.isEmpty && service.events.count == 1
                && service.events[0].0 == gateKey && service.textureReplies.isEmpty,
                "the original reset must restore hidden controllers without editing an unknown value")
            reopenedOwner.contentView = nil; reopenedOwner.close()
            service.events = []
        }
        print("unknown and missing types preserve author labels, conditions, read-only identity and reopen PASS")
        let many = (0..<200).map { definition("renamed_\($0)", .bool, .bool(false)) }
        let manyCatalog = SceneUserPropertyCatalog(definitions: many)
        let manyContext = SteamWorkshopScenePropertyContext(catalog: manyCatalog,
            actionableKeys: Set(many.map(\.key)), effectiveValues: manyCatalog.defaultValues)
        let virtual = SteamWorkshopScenePropertyEditorView(record: record, context: manyContext)
        let virtualWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 240),
            styleMask: [.titled], backing: .buffered, defer: false)
        virtualWindow.contentView = virtual
        virtualWindow.makeKeyAndOrderFront(nil)
        virtual.layoutSubtreeIfNeeded()
        let virtualTable = descendants(virtual, NSCollectionView.self).first!
        func liveCells() -> [NSView] {
            (0..<virtualTable.itemCount).compactMap { virtualTable.item(at: IndexPath(item: $0, section: 0))?.view }
        }
        precondition(virtualTable.itemCount == 200 && liveCells().count < 200, "list must not eagerly construct all controls")
        let firstCells = Set(liveCells().map(ObjectIdentifier.init))
        var reused = false
        for position in [70, 140, 190, 0] {
            virtualTable.scrollToRow(position)
            virtualTable.layoutSubtreeIfNeeded()
            virtualWindow.displayIfNeeded()
            reused = reused || !firstCells.isDisjoint(with: Set(liveCells().map(ObjectIdentifier.init)))
            let view = virtualTable.realizedCell(position)
            let button = descendants(view, NSButton.self).first!
            button.state = .on; button.sendAction(button.action, to: button.target)
            precondition(service.events.last?.0 == "renamed_\(position)", "reused control must bind to the current property")
            precondition(liveCells().count < 200, "scroll must retain virtualization")
        }
        precondition(reused, "native row identities should be reused")
        virtualWindow.contentView = nil; virtualWindow.close()
        service.overrides = [:]
        let mixed = [definition("retiredTint", .color, .string("0 0 0"))]
            + (0..<120).map { definition("otherKind_\($0)", .bool, .bool(false)) }
        let mixedCatalog = SceneUserPropertyCatalog(definitions: mixed)
        let mixedContext = SteamWorkshopScenePropertyContext(catalog: mixedCatalog,
            actionableKeys: Set(mixed.map(\.key)), effectiveValues: mixedCatalog.defaultValues)
        let mixedEditor = SteamWorkshopScenePropertyEditorView(record: record, context: mixedContext)
        let mixedWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 240),
            styleMask: [.titled], backing: .buffered, defer: false)
        mixedWindow.contentView = mixedEditor; mixedWindow.makeKeyAndOrderFront(nil); mixedEditor.layoutSubtreeIfNeeded()
        let mixedTable = descendants(mixedEditor, NSCollectionView.self).first!
        let retired = descendants(mixedTable.realizedCell(0), NSColorWell.self).first!
        retired.activate(true)
        mixedTable.scrollToRow(100); mixedTable.layoutSubtreeIfNeeded(); mixedWindow.displayIfNeeded()
        let resetMixed = descendants(mixedEditor, NSButton.self).first { $0.title == String(localized: "Restore Defaults") }!
        resetMixed.performClick(nil)
        service.finishReset(.applied)
        precondition(!retired.isActive, "offscreen well must retire or be reached by reset")
        let retiredEvents = service.events.count
        retired.color = .green; retired.sendAction(retired.action, to: retired.target)
        precondition(service.events.count == retiredEvents, "offscreen late color must not undo reset")
        mixedWindow.contentView = nil; mixedWindow.close()
        retired.sendAction(retired.action, to: retired.target)
        precondition(service.events.count == retiredEvents, "offscreen late color must not write after close")
        let detachedDrop = ColorDropInfo(well: retired, color: .red)
        precondition(!retired.performDragOperation(detachedDrop) && service.events.count == retiredEvents,
            "detached view cannot accept a stale drop")
        for (key, condition) in [("firstGate", "firstGate.value == true"), ("otherGate", "!(!otherGate.value)"),
                                 ("thirdGate", "thirdGate.value != false")] {
            service.overrides = [:]
            let defs = [definition(key, .bool, .bool(false)),
                definition("dependent_" + key, .textInput, .string("hidden"), condition: condition),
                definition("neighbor_" + key, .textInput, .string("keep"))]
            let catalog = SceneUserPropertyCatalog(definitions: defs)
            let context = SteamWorkshopScenePropertyContext(catalog: catalog, actionableKeys: Set(defs.map(\.key)),
                effectiveValues: catalog.defaultValues)
            let view = SteamWorkshopScenePropertyEditorView(record: record, context: context)
            let owner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 240),
                styleMask: [.titled], backing: .buffered, defer: false)
            owner.contentView = view; owner.makeKeyAndOrderFront(nil); view.layoutSubtreeIfNeeded()
            let table = descendants(view, NSCollectionView.self).first!
            precondition(table.itemCount == 2)
            let button = descendants(table.realizedCell(0), NSButton.self).first!
            button.state = .on; button.sendAction(button.action, to: button.target)
            precondition(table.itemCount == 3, "renamed/equivalent condition must insert only its dependent")
            button.state = .off; button.sendAction(button.action, to: button.target)
            precondition(table.itemCount == 2, "adjacent unrelated definition must stay visible")
            owner.contentView = nil; owner.close()
        }
        do {
            let composed = "\u{e9}", decomposed = "e\u{301}"
            let defs = [definition("unicodeInput", .textInput, .string("baseline")),
                definition("unicodeDependent", .textInput, .string("detail"),
                    condition: "unicodeInput.value === 'e\u{301}'"),
                definition("unicodeNeighbor", .textInput, .string("keep"))]
            let catalog = SceneUserPropertyCatalog(definitions: defs)
            service.overrides = ["unicodeInput": .string(composed)]
            let context = SteamWorkshopScenePropertyContext(catalog: catalog, actionableKeys: Set(defs.map(\.key)),
                effectiveValues: catalog.effectiveValues(overrides: service.overrides))
            let view = SteamWorkshopScenePropertyEditorView(record: record, context: context)
            let owner = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 240),
                styleMask: [.titled], backing: .buffered, defer: false)
            owner.contentView = view; owner.makeKeyAndOrderFront(nil); view.layoutSubtreeIfNeeded()
            let table = descendants(view, NSCollectionView.self).first!
            precondition(table.itemCount == 2)
            let field = descendants(table.realizedCell(0), NSTextField.self).first { $0.isEditable }!
            let delegate = field.delegate!
            delegate.controlTextDidBeginEditing?(Notification(name: NSControl.textDidBeginEditingNotification, object: field))
            let before = service.events.count
            field.stringValue = decomposed
            delegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            precondition(service.events.count == before + 1
                && service.events.last?.0 == "unicodeInput"
                && service.events.last?.1.stringValue?.utf8.elementsEqual(decomposed.utf8) == true
                && table.itemCount == 3, "exact authored text edit must reach the strict conditional row")
            delegate.controlTextDidBeginEditing?(Notification(name: NSControl.textDidBeginEditingNotification, object: field))
            delegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            precondition(service.events.count == before + 1, "exact resend must remain a no-op")
            service.overrides["unicodeInput"] = .string(composed)
            service.objectWillChange.send()
            for _ in 0..<5 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001)) }
            precondition(table.itemCount == 2, "accepted external Unicode content must refresh the dependent row")
            let refreshed = descendants(table.realizedCell(0), NSTextField.self).first { $0.isEditable }!
            precondition(refreshed.stringValue.utf8.elementsEqual(composed.utf8)
                && service.events.count == before + 1, "accepted refresh must not resend")
            owner.contentView = nil; owner.close()
        }
        service.overrides = [:]; service.textureReplies = []
        let pickerDefs = [definition("pickerGate", .bool, .bool(true)),
            definition("pickerCover", .sceneTexture, .string(""), condition: "pickerGate.value"),
            definition("otherPickerCover", .sceneTexture, .string(""))]
        let pickerCatalog = SceneUserPropertyCatalog(definitions: pickerDefs)
        let pickerContext = SteamWorkshopScenePropertyContext(catalog: pickerCatalog,
            actionableKeys: Set(pickerDefs.map(\.key)), effectiveValues: pickerCatalog.defaultValues)
        let pickerEditor = SteamWorkshopScenePropertyEditorView(record: record, context: pickerContext)
        let pickerWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 240),
            styleMask: [.titled], backing: .buffered, defer: false)
        pickerWindow.contentView = pickerEditor; pickerWindow.makeKeyAndOrderFront(nil); pickerEditor.layoutSubtreeIfNeeded()
        let pickerTable = descendants(pickerEditor, NSCollectionView.self).first!
        func chooseImage(_ index: Int = 1) {
            let row = pickerTable.realizedCell(index)
            descendants(row, NSButton.self).first { $0.action == NSSelectorFromString("chooseTexture:") }!.performClick(nil)
        }
        func textureStatus(_ view: NSView) -> NSTextField? {
            descendants(view, NSTextField.self).first { $0.accessibilityIdentifier() == "scene-texture-update-status" }
        }
        precondition(textureStatus(pickerEditor)?.isHidden != false)
        chooseImage()
        let hiddenReply = PickerProbe.opened.last!
        let gate = descendants(pickerTable.realizedCell(0), NSButton.self).first!
        gate.state = .off; gate.sendAction(gate.action, to: gate.target)
        precondition(hiddenReply.cancellations == 1 && pickerTable.itemCount == 2)
        hiddenReply.finish(.OK)
        precondition(service.textureReplies.isEmpty, "hidden chooser must not submit its late URL")
        gate.state = .on; gate.sendAction(gate.action, to: gate.target)
        chooseImage()
        let resetReply = PickerProbe.opened.last!
        descendants(pickerEditor, NSButton.self).first { $0.title == String(localized: "Restore Defaults") }!.performClick(nil)
        service.finishReset(.applied)
        resetReply.finish(.OK)
        precondition(resetReply.cancellations == 1 && service.textureReplies.isEmpty,
            "reset must cancel unsubmitted picker and refuse its late URL")
        chooseImage(); PickerProbe.opened.last!.finish(.cancel)
        precondition(service.textureReplies.isEmpty && textureStatus(pickerEditor)?.isHidden != false,
            "picker cancel is silent and submits nothing")
        chooseImage(); PickerProbe.opened.last!.finish(.OK)
        chooseImage(2); PickerProbe.opened.last!.finish(.OK)
        let firstKeyReply = service.textureReplies.removeFirst()
        service.textureReplies.removeFirst()(.failed("other key failed"))
        let status = textureStatus(pickerEditor)!
        precondition(!status.isHidden && status.stringValue.contains("otherPickerCover"),
            "failure must be visible inline on the initiating editor")
        let otherKeyMessage = status.stringValue
        firstKeyReply(.applied)
        precondition(!status.isHidden && status.stringValue == otherKeyMessage,
            "a different key success must not erase this key failure")
        chooseImage(); PickerProbe.opened.last!.finish(.OK)
        precondition(!status.isHidden && status.stringValue == otherKeyMessage,
            "a later different key submission must preserve an already displayed failure")
        service.textureReplies.removeFirst()(.applied)
        precondition(!status.isHidden && status.stringValue == otherKeyMessage,
            "that different key success must still preserve the earlier failure")
        chooseImage(2); PickerProbe.opened.last!.finish(.OK)
        precondition(status.isHidden, "retrying the failed key clears its own previous failure")
        service.textureReplies.removeFirst()(.superseded)
        chooseImage(); PickerProbe.opened.last!.finish(.OK)
        chooseImage(2); PickerProbe.opened.last!.finish(.OK)
        service.textureReplies.removeFirst()(.failed("first key failed"))
        precondition(!status.isHidden && status.stringValue.contains("pickerCover"),
            "submitting another key must not invalidate a pending visible key failure")
        let firstKeyMessage = status.stringValue
        service.textureReplies.removeFirst()(.superseded)
        precondition(status.stringValue == firstKeyMessage && !status.isHidden)
        chooseImage(); PickerProbe.opened.last!.finish(.OK)
        chooseImage(); PickerProbe.opened.last!.finish(.OK)
        service.textureReplies.removeFirst()(.failed("obsolete same key"))
        precondition(status.isHidden, "same key replacement must reject stale failure feedback")
        service.textureReplies.removeFirst()(.superseded)
        precondition(status.isHidden, "superseded is silent")
        chooseImage(); PickerProbe.opened.last!.finish(.OK)
        gate.state = .off; gate.sendAction(gate.action, to: gate.target)
        service.textureReplies.removeFirst()(.failed("hidden property"))
        precondition(status.isHidden, "a hidden property must ignore its late submitted result")
        gate.state = .on; gate.sendAction(gate.action, to: gate.target)
        chooseImage(); PickerProbe.opened.last!.finish(.OK)
        pickerEditor.isHidden = true
        service.textureReplies.removeFirst()(.failed("hidden editor"))
        pickerEditor.isHidden = false
        precondition(status.isHidden, "a hidden editor must ignore its late result")
        descendants(pickerEditor, NSButton.self).first { $0.title == String(localized: "Restore Defaults") }!.performClick(nil)
        precondition(service.resetReplies.count == 1 && status.isHidden, "reset must await its real outcome")
        service.finishReset(.failed("partial reset"))
        precondition(!status.isHidden && status.stringValue == String(localized: "Some properties couldn’t be reset to defaults, so your original choices were kept."), "partial reset failure must be visible")
        descendants(pickerEditor, NSButton.self).first { $0.title == String(localized: "Restore Defaults") }!.performClick(nil)
        service.finishReset(.superseded)
        precondition(status.isHidden, "superseded reset is silent")
        for staleReset in [ScenePlaybackTextureUpdateOutcome.failed("obsolete reset"), .applied] {
            descendants(pickerEditor, NSButton.self).first { $0.title == String(localized: "Restore Defaults") }!.performClick(nil)
            chooseImage(); PickerProbe.opened.last!.finish(.OK)
            service.textureReplies.removeFirst()(.failed("new image selection"))
            let newSelectionMessage = status.stringValue
            precondition(!status.isHidden && newSelectionMessage.contains("pickerCover"))
            service.finishReset(staleReset)
            precondition(!status.isHidden && status.stringValue == newSelectionMessage,
                "an older reset result must not replace or erase the newer selection feedback")
        }
        chooseImage(); PickerProbe.opened.last!.finish(.OK)
        let beforeWindowMove = service.textureReplies.removeFirst()
        let movedWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 324, height: 240),
            styleMask: [.titled], backing: .buffered, defer: false)
        pickerWindow.contentView = nil
        movedWindow.contentView = pickerEditor; movedWindow.makeKeyAndOrderFront(nil)
        movedWindow.contentView = nil
        pickerWindow.contentView = pickerEditor; pickerWindow.makeKeyAndOrderFront(nil)
        pickerEditor.layoutSubtreeIfNeeded()
        beforeWindowMove(.failed("returned to original window"))
        precondition(status.isHidden, "moving away and back must invalidate the original window callback")
        movedWindow.close()
        chooseImage()
        let acceptedReply = PickerProbe.opened.last!
        acceptedReply.finish(.OK); acceptedReply.finish(.OK)
        precondition(service.textureReplies.count == 1, "current selection must submit exactly once")
        chooseImage()
        let closedReply = PickerProbe.opened.last!
        pickerWindow.contentView = nil; pickerWindow.close()
        closedReply.finish(.OK)
        precondition(closedReply.cancellations == 1 && service.textureReplies.count == 1,
            "closed chooser must not submit while the earlier service transaction remains owned by the service")
        let submittedCompletion = service.textureReplies.removeFirst()
        submittedCompletion(.failed("closed editor"))
        precondition(service.textureReplies.isEmpty && service.resetReplies.isEmpty && status.isHidden && service.downloadError == nil && NSApp.modalWindow == nil,
            "closed UI must permit service completion without late inline or global error")
        let webDefinition = SteamWorkshopWebPropertyDefinition(key: "renamedWebChoice", title: "choice", kind: .combo,
            runtimeType: "combo", order: 0, minimumValue: nil, maximumValue: nil, allowsFractionalValues: false,
            fractionalPrecision: nil, displayCondition: nil, directoryMode: nil, fileType: nil, defaultValue: .string("B"),
            options: [.init(label: "same", value: .string("A"), displayCondition: nil),
                      .init(label: "same", value: .string("B"), displayCondition: nil)])
        service.webDescriptor = NativeWebDescriptor(propertyDefinitions: [webDefinition])
        service.webValues = [webDefinition.key: .string("B")]
        let webEditor = SteamWorkshopWebPropertyEditorView(record: record)
        let webPopup = descendants(webEditor, NSPopUpButton.self).first!
        print("neighbor Web duplicate-title item count", webPopup.numberOfItems)
        fflush(stdout)
        precondition(webPopup.numberOfItems == 2, "neighbor Web control must preserve distinct values with duplicate labels")
        precondition(webPopup.selectedItem?.representedObject as? String == webDefinition.options[1].id)
        webPopup.selectItem(at: 0); webPopup.sendAction(webPopup.action, to: webPopup.target)
        precondition(service.webEvents.last?.0 == webDefinition.key && service.webEvents.last?.1 == .string("A"))
        print("native controls, identities, conditions, caret, continuous edits, reset and resource receipt PASS")
    }
}
'''


KEYBOARD_HARNESS = r'''
// The full-keyboard-access flag is a process-local environment leaf. No user
// preference is changed; the window, glass host, list and responders are real.
final class ProcessKeyboardApplication: NSApplication {
    override var isFullKeyboardAccessEnabled: Bool { true }
}
enum Module { case steamWorkshop }
struct InspectorCardToken { let module: Module; let cardID: String }
struct InspectorHostRequest {
    static let defaultPreferredWidth: CGFloat = 360
    enum Chrome { case infoPanel }
    let token: InspectorCardToken
    let title: String
    let subtitle: String?
    let chromeStyle: Chrome
}
enum InspectorHostActions {
    static func postClose(module: Module, cardID: String) {}
}
@main enum KeyboardProbe {
    @MainActor static func main() {
        let application = ProcessKeyboardApplication.shared
        precondition(NSApp === application && NSApp.isFullKeyboardAccessEnabled)
        func definition(_ key: String, _ kind: SceneUserPropertyKind) -> SceneUserPropertyDefinition {
            .init(key: key, title: key, kind: kind, runtimeType: kind.rawValue, order: 0, index: nil,
                  minimumValue: 0, maximumValue: 1, stepValue: 0.3, allowsFractionalValues: true,
                  fractionalPrecision: 1, displayCondition: nil,
                  defaultValue: kind == .bool ? .bool(false) : kind == .slider ? .number(0.6) : .string(""), options: [])
        }
        let definitions = [definition("first", .bool), definition("slider", .slider)]
            + (0..<24).map { definition("readOnlyGap_\($0)", .text) }
            + [definition("input", .textInput), definition("readonlyUnknown", .unsupported), definition("color", .color)]
            + (0..<30).map { definition("middle_\($0)", .bool) }
            + [definition("last", .textInput)]
        let catalog = SceneUserPropertyCatalog(definitions: definitions)
        let context = SteamWorkshopScenePropertyContext(catalog: catalog,
            actionableKeys: Set(definitions.map(\.key)), effectiveValues: catalog.defaultValues)
        let editor = SteamWorkshopScenePropertyEditorView(record: .init(id: "own", title: "own"), context: context)
        let owner = SteamWorkshopPropertyPanelController.shared
        owner.show(title: "Scene 属性调节", subtitle: "own", content: editor)
        let window = owner.window!
        window.contentView!.layoutSubtreeIfNeeded()
        print("hosted Scene geometry", window.contentView!.bounds, editor.bounds)
        precondition(editor.bounds.height > window.contentView!.bounds.height - 140,
            "hosted Scene editor must use the available window height, not stop at its 400pt intrinsic height")
        window.recalculateKeyViewLoop()
        func descendants<T: NSView>(_ view: NSView, _ kind: T.Type) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, kind) }
        }
        let list = descendants(editor, NSCollectionView.self).first!
        let headerSeparator = descendants(window.contentView!, NSBox.self).first {
            $0.accessibilityIdentifier() == "property-header-separator"
        }!
        precondition(!headerSeparator.isHiddenOrHasHiddenAncestor)
        let viewport = descendants(editor, NSScrollView.self).first!
        let viewportRect = viewport.convert(viewport.bounds, to: window.contentView!)
        precondition(viewportRect.minY < 30 && viewport.frame.height == editor.bounds.height,
            "Scene scroll viewport must reach the bottom inset of the actual panel")
        func control<T: NSView>(_ row: Int, _ kind: T.Type) -> T {
            list.scrollToItems(at: [IndexPath(item: row, section: 0)], scrollPosition: .nearestHorizontalEdge)
            list.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            return descendants(list.item(at: IndexPath(item: row, section: 0))!.view, kind).first!
        }
        let first = control(0, NSButton.self)
        precondition(window.makeFirstResponder(first))
        window.selectNextKeyView(nil)
        precondition(window.firstResponder is WorkshopPropertySlider, "full keyboard access must include the slider")
        window.selectNextKeyView(nil)
        let numeric = window.firstResponder as! NSTextView
        let numericField = numeric.delegate as! NSTextField
        precondition(numericField.accessibilityLabel() == "slider", "the slider's number input follows the slider")
        let beforeEditing = SteamWorkshopService.shared.events.count
        numeric.insertText("2", replacementRange: NSRange(location: 0, length: numeric.string.utf16.count))
        numeric.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        precondition(SteamWorkshopService.shared.events.count == beforeEditing, "Escape cancels number input")
        precondition(window.makeFirstResponder(control(1, WorkshopPropertySlider.self)))
        precondition(window.makeFirstResponder(numericField))
        let numberEditor = numericField.currentEditor() as! NSTextView
        numberEditor.insertText("2", replacementRange: NSRange(location: 0, length: numberEditor.string.utf16.count))
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\t",
            charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!)
        precondition(SteamWorkshopService.shared.events.count == beforeEditing + 1
            && SteamWorkshopService.shared.events.last?.1 == .number(1),
            "Tab applies the range limit once even when the endpoint is off step: \(SteamWorkshopService.shared.events)")
        precondition(window.firstResponder is NSTextView, "Tab moves from number input to authored text")
        (window.firstResponder as! NSTextView).doCommand(by: #selector(NSResponder.insertTab(_:)))
        precondition(window.firstResponder is NSColorWell, "actual text command must skip the read-only unknown row")
        window.selectPreviousKeyView(nil)
        precondition(window.firstResponder is NSTextView)
        let last = control(definitions.count - 1, NSTextField.self)
        var lastCell = last.superview!
        while !(lastCell is WorkshopPropertyRowView) { lastCell = lastCell.superview! }
        let lastInput = descendants(lastCell, NSTextField.self).first { $0.isEditable }!
        precondition(list.visibleRect.contains(lastCell.convert(lastCell.bounds, to: list)),
            "last Scene row must fully enter the scroll viewport")
        precondition(window.makeFirstResponder(lastInput))
        precondition(!editor.focusNextPropertyControl(from: window.firstResponder, reverse: false),
            "last row must return ownership to the original window key loop")
        let firstAgain = control(0, NSButton.self)
        precondition(window.makeFirstResponder(firstAgain))
        precondition(editor.focusNextPropertyControl(from: window.firstResponder, reverse: true))
        precondition((window.firstResponder as? NSButton)?.accessibilityLabel() == String(localized: "Common Adjustments"),
            "the first author row must return to the common disclosure when it is collapsed")
        let chrome = descendants(window.contentView!, NSButton.self).filter { !$0.isDescendant(of: list) }
        precondition(chrome.count == 1, "reset belongs to the scrollable list, only close remains in chrome")
        // AppKit's native canBecomeKeyView still uses the real system preference,
        // independently of the public getter above. This fixture proves projection
        // and delegation, not system-setting full-access chrome traversal.
        print("native chrome eligibility under unchanged system preference", chrome.map { $0.canBecomeKeyView })
        var sparseCases = 0
        let sparseKinds: [[SceneUserPropertyKind]] = [[.text, .text], [.text, .text, .text],
                                                    [.bool, .slider], [.bool, .slider, .textInput]]
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for kinds in sparseKinds {
                let sparseDefinitions = kinds.enumerated().map { definition("第\($0.offset + 1)项", $0.element) }
                let sparseCatalog = SceneUserPropertyCatalog(definitions: sparseDefinitions)
                let sparseContext = SteamWorkshopScenePropertyContext(catalog: sparseCatalog,
                    actionableKeys: Set(sparseDefinitions.map(\.key)), effectiveValues: sparseCatalog.defaultValues)
                let sparseEditor = SteamWorkshopScenePropertyEditorView(record: .init(id: "sparse", title: "稀疏样本"),
                    context: sparseContext)
                // Exercise message -> editor replacement as well as a sparse editor.
                owner.showMessage(title: "Scene 属性调节", subtitle: "稀疏样本", message: "正在准备 Scene 属性…")
                owner.show(title: "Scene 属性调节", subtitle: "稀疏样本", content: sparseEditor)
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                window.contentView!.layoutSubtreeIfNeeded()
                let sparseList = descendants(sparseEditor, NSCollectionView.self).first!
                sparseList.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                precondition(sparseList.numberOfItems(inSection: 0) == kinds.count)
                let frames = kinds.indices.map { index -> NSRect in
                    precondition(sparseList.item(at: IndexPath(item: index, section: 0)) != nil,
                                 "all sparse rows must be visible")
                    return sparseList.collectionViewLayout!.layoutAttributesForItem(at: IndexPath(item: index, section: 0))!.frame
                }
                let expectedTop = (sparseList.collectionViewLayout as! NSCollectionViewFlowLayout).headerReferenceSize.height
                precondition(expectedTop > 40, "the common controls also have a header above author notes")
                precondition(abs(frames[0].minY - expectedTop) < 1 && zip(frames, frames.dropFirst()).allSatisfy { first, second in first.maxY <= second.minY + 0.5 },
                             "two/three authored rows must start at the top and follow their natural order")
                let firstRect = window.contentView!.convert(frames[0], from: sparseList)
                precondition(firstRect.maxY > window.frame.height - 180,
                             "normal editor rows must stay near the top, never at panel center")
                let workTitle = descendants(window.contentView!, NSTextField.self).first { $0.stringValue == "稀疏样本" }!
                precondition(window.contentView!.convert(workTitle.bounds, from: workTitle).maxY > window.frame.height - 100)
                if !dark, kinds.count == 3,
                   let directory = ProcessInfo.processInfo.environment["MWX_PROPERTY_WINDOW_PROOF_DIR"] {
                    let card = window.contentView as! InspectorHostCardView
                    card.refreshAppearance()
                    card.displayIfNeeded()
                    let bitmap = card.bitmapImageRepForCachingDisplay(in: card.bounds)!
                    card.cacheDisplay(in: card.bounds, to: bitmap)
                    let name = kinds[0] == .text ? "sparse-text.png" : "sparse-controls.png"
                    try! bitmap.representation(using: .png, properties: [:])!.write(
                        to: URL(fileURLWithPath: directory).appendingPathComponent(name))
                }
                sparseCases += 1
            }
        }
        print("native sparse top-aligned text/control panels PASS", sparseCases)

        let refreshRecord = SteamWorkshopDownloadRecord(id: "refresh", title: "Refresh")
        let refreshDefinitions = [definition("Options", .group)]
            + (0..<28).map { definition("refresh_\($0)", .bool) }
            + [definition("refreshText", .textInput), definition("callbackText", .textInput)]
        let refreshCatalog = SceneUserPropertyCatalog(definitions: refreshDefinitions)
        let refreshKeys = Set(refreshDefinitions.dropLast().map(\.key))
        let source = ScenePreparedCallbackPropertyReachability.Source(rootPath: "/fixture",
            projectWitness: "project", sceneWitness: "scene")
        let service = SteamWorkshopService.shared
        let savedOverrides = service.overrides
        func refreshContext(source: ScenePreparedCallbackPropertyReachability.Source,
                            callbacks: Set<String> = []) -> SteamWorkshopScenePropertyContext {
            SteamWorkshopScenePropertyContext(catalog: refreshCatalog, actionableKeys: refreshKeys,
                effectiveValues: refreshCatalog.effectiveValues(overrides: service.overrides),
                callbackPropertyKeys: callbacks, sourceIdentity: source, supportsAudioProcessing: true)
        }
        let sceneWindow = ScenePropertyWindowController.shared
        sceneWindow.show(record: refreshRecord, context: refreshContext(source: source))
        let refreshToken = owner.presentationID
        let refreshEditor = descendants(window.contentView!, SteamWorkshopScenePropertyEditorView.self).first!
        let refreshList = descendants(refreshEditor, NSCollectionView.self).first!
        let refreshScroll = descendants(refreshEditor, NSScrollView.self).first!
        func refreshCell(_ row: Int) -> NSView {
            let path = IndexPath(item: row, section: 0)
            refreshList.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
            window.contentView!.layoutSubtreeIfNeeded()
            refreshList.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            return refreshList.item(at: path)!.view
        }
        window.contentView!.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        let refreshLayout = refreshList.collectionViewLayout as! NSCollectionViewFlowLayout
        let closedHeaderHeight = refreshLayout.headerReferenceSize.height
        descendants(refreshEditor, NSButton.self).first {
            $0.accessibilityLabel() == String(localized: "Common Adjustments")
        }!.performClick(nil)
        descendants(refreshCell(0), NSButton.self).first!.performClick(nil)
        let refreshToggle = descendants(refreshCell(28), NSButton.self).first!
        refreshToggle.performClick(nil)
        precondition(service.overrides["refresh_27"] == .bool(true))
        let refreshField = descendants(refreshCell(29), NSTextField.self).first { $0.isEditable }!
        precondition(window.makeFirstResponder(refreshField))
        let refreshY = refreshScroll.contentView.bounds.origin.y
        let openHeaderHeight = refreshLayout.headerReferenceSize.height
        let refreshed = refreshContext(source: source, callbacks: ["refresh_27"])
        precondition(refreshY > 0 && openHeaderHeight > closedHeaderHeight && refreshList.numberOfItems(inSection: 0) == 30)
        sceneWindow.show(record: refreshRecord, context: refreshed)
        precondition(owner.presentationID == refreshToken && refreshEditor.window === window
            && refreshScroll.contentView.bounds.origin.y == refreshY
            && refreshLayout.headerReferenceSize.height == openHeaderHeight
            && refreshList.numberOfItems(inSection: 0) == 30
            && (window.firstResponder as? NSTextView)?.delegate === refreshField && refreshToggle.state == .on,
            "equivalent same-source refresh must keep the token, scroll, disclosures, focus and edited value")
        service.overrides["refresh_27"] = .bool(false)
        service.objectWillChange.send()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        precondition(owner.presentationID == refreshToken
            && descendants(refreshCell(28), NSButton.self).first!.state == .off,
            "accepted values from outside the retained editor must still refresh its controls")
        sceneWindow.show(record: refreshRecord, context: refreshContext(source: source, callbacks: ["callbackText"]))
        precondition(owner.presentationID != refreshToken && refreshEditor.window == nil,
            "an actually new callback control replaces the editor")
        let projectionToken = owner.presentationID
        let changedSource = ScenePreparedCallbackPropertyReachability.Source(rootPath: source.rootPath,
            projectWitness: source.projectWitness, sceneWitness: "changed scene")
        sceneWindow.show(record: refreshRecord, context: refreshContext(source: changedSource, callbacks: ["callbackText"]))
        precondition(owner.presentationID != projectionToken, "a different source replaces the editor")
        let sourceToken = owner.presentationID
        sceneWindow.show(record: .init(id: "another", title: "Refresh"),
            context: refreshContext(source: changedSource, callbacks: ["callbackText"]))
        precondition(owner.presentationID != sourceToken, "a different work replaces the editor")
        let reopenedRecord = SteamWorkshopDownloadRecord(id: "another", title: "Refresh")
        let beforeClose = owner.presentationID
        window.close()
        precondition(owner.presentationID == nil)
        sceneWindow.show(record: reopenedRecord,
            context: refreshContext(source: changedSource, callbacks: ["callbackText"]))
        precondition(owner.presentationID != nil && owner.presentationID != beforeClose && window.isVisible,
            "reopening the same projection after close must present a fresh editor")
        service.overrides = savedOverrides
        print("native same-source Scene property refresh preserves editor state PASS")

        let transitionDefinitions = [definition("author text", .textInput)] + definitions
        let transitionCatalog = SceneUserPropertyCatalog(definitions: transitionDefinitions)
        let transitionContext = SteamWorkshopScenePropertyContext(catalog: transitionCatalog,
            actionableKeys: Set(transitionDefinitions.map(\.key)), effectiveValues: transitionCatalog.defaultValues,
            canvasAspect: 1, supportsAudioProcessing: true, hasSound: true, supportsMouseParallax: true)
        let transition = SteamWorkshopScenePropertyEditorView(record: .init(id: "tab-boundary", title: "Tab boundary"),
            context: transitionContext)
        owner.show(title: "Scene properties", subtitle: "Tab boundary", content: transition)
        let transitionList = descendants(transition, NSCollectionView.self).first!
        window.contentView!.layoutSubtreeIfNeeded()
        transitionList.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let disclosure = descendants(transition, NSButton.self).first {
            $0.accessibilityLabel() == String(localized: "Common Adjustments")
        }!
        disclosure.performClick(nil)
        let compactSize = NSSize(width: window.frame.width, height: 356)
        let card = window.contentView!
        card.constraints.first {
            $0.firstItem === card && $0.firstAttribute == .height && $0.secondItem == nil && $0.constant == 620
        }!.constant = compactSize.height
        window.minSize = compactSize
        window.maxSize = compactSize
        window.setContentSize(compactSize)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        window.contentView!.layoutSubtreeIfNeeded()
        transitionList.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let volume = descendants(transition, NSSlider.self).first {
            $0.accessibilityLabel() == String(localized: "Volume")
        }!
        func sendTab(reverse: Bool) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: reverse ? [.shift] : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: reverse ? "\u{19}" : "\t", charactersIgnoringModifiers: "\t", isARepeat: false,
                keyCode: 48)!
            window.sendEvent(event)
        }
        let authorPath = IndexPath(item: 0, section: 0)
        let authorFrame = transitionList.collectionViewLayout!.layoutAttributesForItem(at: authorPath)!.frame
        precondition(!transitionList.visibleRect.intersects(authorFrame),
            "the compact test must start with the author input outside the viewport: \(transitionList.visibleRect), \(authorFrame)")
        volume.scrollToVisible(volume.bounds)
        precondition(window.makeFirstResponder(volume))
        sendTab(reverse: false)
        guard let authorItem = transitionList.item(at: authorPath) else {
            preconditionFailure("Tab did not scroll the author input into the viewport")
        }
        let authorInput = descendants(authorItem.view, NSTextField.self)
            .first { $0.isEditable }!
        precondition((window.firstResponder as? NSTextView)?.delegate === authorInput,
            "Tab from the last common control must focus the first author input: \(String(describing: window.firstResponder))")
        precondition(transitionList.visibleRect.contains(authorInput.convert(authorInput.bounds, to: transitionList)),
            "the focused author input must enter the viewport")
        sendTab(reverse: true)
        precondition(window.firstResponder === volume,
            "Shift-Tab from the first author input must focus the last common control: \(String(describing: window.firstResponder))")
        precondition(transitionList.visibleRect.contains(volume.convert(volume.bounds, to: transitionList)),
            "the focused common control must enter the viewport")
        print("native Tab/Shift-Tab common-to-author boundary PASS")
        owner.close()
        precondition(owner.presentationID == nil)
        print("process-local full-access projection and first/last delegation PASS; system full-access chrome not verified")
    }
}
'''


LOCALIZATION_HARNESS = r'''
@main enum DisplayProbe {
    @MainActor static func main() {
        _ = NSApplication.shared
        let record = SteamWorkshopDownloadRecord(id: "renamed-wallpaper", title: "own")
        func definition(_ key: String, _ kind: SceneUserPropertyKind, _ title: String,
                        _ value: SceneUserPropertyValue = .bool(false), options: [SceneUserPropertyOption] = [],
                        condition: String? = nil) -> SceneUserPropertyDefinition {
            .init(key: key, title: title, kind: kind, runtimeType: kind.rawValue, order: 0, index: nil,
                minimumValue: nil, maximumValue: nil, stepValue: nil, allowsFractionalValues: false,
                fractionalPrecision: nil, displayCondition: condition, defaultValue: value, options: options)
        }
        let unknown = "ui_editor_author_private_name"
        let definitions = [definition("heading", .group, "ui_editor_preset_clock_title"),
            definition("note", .text, "ui_editor_properties_text"),
            definition("renamed_boolean", .bool, "ui_browse_properties_scheme_color"),
            definition("unresolved", .bool, unknown),
            definition("renamed_mode", .combo, "Author choice", .string("hidden0"), options: [
                .init(label: "ui_close", value: .string("hidden0"), displayCondition: nil),
                .init(label: "ui_editor_properties_color", value: .string("hidden1"), displayCondition: nil)]),
            definition("unknown_text", .text, unknown),
            definition("unknown_group", .group, unknown, condition: "renamed_boolean.value == false"),
            definition("tail", .bool, "Author tail")]
        let catalog = SceneUserPropertyCatalog(definitions: definitions)
        let context = SteamWorkshopScenePropertyContext(catalog: catalog,
            actionableKeys: Set(definitions.map(\.key)), effectiveValues: catalog.defaultValues)
        let editor = SteamWorkshopScenePropertyEditorView(record: record, context: context)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 700),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = editor
        window.makeKeyAndOrderFront(nil); editor.layoutSubtreeIfNeeded()
        func descendants<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, type) }
        }
        let list = descendants(editor, NSCollectionView.self).first!
        precondition(list.numberOfItems(inSection: 0) == 2, "known and unknown group titles remain while both are closed")
        func expand(_ row: Int) {
            let path = IndexPath(item: row, section: 0)
            list.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
            editor.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let disclosure = descendants(list.item(at: path)!.view, NSButton.self).first!
            disclosure.performClick(nil)
        }
        expand(0)
        expand(6)
        precondition(list.numberOfItems(inSection: 0) == 8, "opening both groups shows the author order and values")
        var labels: [String] = []
        for row in 0..<8 {
            list.scrollToItems(at: [IndexPath(item: row, section: 0)], scrollPosition: .nearestHorizontalEdge)
            editor.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            guard let cell = list.item(at: IndexPath(item: row, section: 0))?.view else { fatalError("missing row") }
            labels += descendants(cell, NSTextField.self).map(\.stringValue)
            if row == 4 {
                let popup = descendants(cell, NSPopUpButton.self).first!
                precondition(["Close", "关闭", "關閉"].contains(popup.itemTitle(at: 0)), "option label must resolve")
                popup.selectItem(at: 1)
                _ = NSApp.sendAction(popup.action!, to: popup.target, from: popup)
            }
        }
        precondition(labels.contains(where: { ["Clock", "时钟", "時鐘"].contains($0) }), "known Group must display its translation")
        precondition(labels.contains(where: { ["Text", "文本", "文字"].contains($0) }), "known Text must display its translation")
        precondition(labels.filter { $0 == unknown }.count == 3, "unknown title/Text/Group must retain exact token")
        precondition(SteamWorkshopService.shared.events.count == 1
            && SteamWorkshopService.shared.events[0].0 == "renamed_mode"
            && SteamWorkshopService.shared.events[0].1 == .string("hidden1"), "localized labels must not alter submitted key or hidden value")
        precondition(context.catalog.definitions[4].options[0].label == "ui_close", "raw catalog must remain authored")
        let gatePath = IndexPath(item: 2, section: 0)
        list.scrollToItems(at: [gatePath], scrollPosition: .nearestHorizontalEdge)
        editor.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let gate = descendants(list.item(at: gatePath)!.view, NSButton.self).first!
        gate.performClick(nil)
        precondition(list.numberOfItems(inSection: 0) == 6, "a hidden group heading also hides its members")
        gate.performClick(nil)
        precondition(list.numberOfItems(inSection: 0) == 8, "restored heading and members keep their disclosure state")
        window.close()
        print("native known/unknown Text Group option display and original payload PASS")
    }
}
'''


class NativeScenePropertyListTests(unittest.TestCase):
    def test_web_scene_shared_property_presentation(self):
        self.run_probe((ROOT / "script/tests/fixtures/web/WebPropertyPresentationChecks.swift").read_text(), active_app=True)

    def test_authored_paragraphs_types_and_narrow_layout(self):
        self.run_probe((ROOT / "script/tests/fixtures/scene/script/ScenePropertyPresentationChecks.swift").read_text())

    def test_localized_display_and_unchanged_hidden_values(self):
        self.run_probe(LOCALIZATION_HARNESS)

    def test_native_owner_controls_and_events(self):
        self.run_probe(HARNESS)

    def test_common_adjustments_preserve_independent_work_values(self):
        self.run_probe("@main enum Probe { @MainActor static func main() { SceneCommonPropertyPresentationChecks.run() } }")
    def test_full_access_projection_in_property_window(self):
        panel = (ROOT / 'MyWallpaperX/App/ScenePropertyWindowController.swift').read_text()
        panel = panel[panel.index('@MainActor\nfinal class ScenePropertyWindowController'):]
        card = (ROOT / 'MyWallpaperX/Shared/UI/Inspector/InspectorHostViewController.swift').read_text()
        card = card[card.index('final class InspectorHostCardView:'):]
        self.run_probe(KEYBOARD_HARNESS + panel + card)

    def run_probe(self, harness, active_app=False):
        context = SERVICE.read_text().split('\nextension SteamWorkshopService {', 1)[0]
        service = SERVICE.read_text()
        normalization = NORMALIZATION.read_text()
        web = (MODULE / 'Web/Core/SteamWorkshopService+WebProperties.swift').read_text()
        controls = (MODULE / 'Web/Core/SteamWorkshopService+WebPropertyControlSupport.swift').read_text()
        methods = [
            *[method_body(controls, f"    func {name}(") for name in (
                "isMeaningfulWebPropertyStaticText", "shouldSuppressNoisyWebPropertyControl", "isMeaningfulWebPropertyGroupTitle")],
            method_body(service, "    private enum ScenePropertyOverrideStore {"),
            *[method_body(service, f"    func {name}(") for name in ("scenePresentation", "updateScenePresentation")],
            method_body(service, '    func shouldDisplaySceneProperty('),
            method_body(service, '    func visibleScenePropertyOptions('),
            method_body(service, '    func projectedScenePropertyContext('),
            method_body(web, '    func shouldRenderWebPropertyControl('),
            method_body(web, '    nonisolated func shouldDisplayWebProperty('),
            method_body(web, '    nonisolated func visibleWebPropertyOptions('),
            '    private static let webPropertyAudioDisabledPrefix = "SteamWorkshop.webPropertyAudioDisabled."',
            method_body(web, '    func webPropertyListensToAudio('),
            method_body(web, '    func setWebPropertyAudioListening(').replace('WallpaperEngine.shared.', 'self.'),
        ]
        names = ['normalizedWebPropertyTitleText', 'normalizedWebDisplayText', 'normalizedWebDisplaySegments',
                 'collapseRepeatedWebDisplaySegments']
        for name in names:
            prefix = '    private nonisolated static func ' if name in {'normalizedWebDisplaySegments', 'collapseRepeatedWebDisplaySegments'} else '    nonisolated static func '
            methods.append(method_body(normalization, prefix + name + '('))
        with tempfile.TemporaryDirectory(prefix='mwx-native-property-', dir='/private/tmp') as folder:
            runtime_home = Path(folder) / 'home'
            runtime_home.mkdir()
            runtime_environment = dict(os.environ, HOME=str(runtime_home), CFFIXED_USER_HOME=str(runtime_home))
            path = Path(folder) / 'Probe.swift'
            command = (ROOT / 'MyWallpaperX/Core/PlaybackControl/WallpaperEngineCommand.swift').read_text()
            types = '\n'.join(method_body(command, name) for name in ['nonisolated enum ScenePlaybackTextureUpdateOutcome:', 'nonisolated struct ScenePlaybackPresentation:'])
            path.write_text(STUBS + types + '\n' + context + '\nextension SteamWorkshopService {\n' + '\n'.join(methods) + '\n}\n' + harness)
            editor = Path(folder) / 'Editor.swift'
            # Substitute only the system dialog leaf so its asynchronous reply
            # can be delivered after hidden/closed; nonce/window/row owner stays production.
            editor.write_text(EDITOR.read_text().replace('NSOpenPanel()', 'PickerProbe()'))
            web_editor = Path(folder) / 'WebEditor.swift'
            web_editor.write_text((MODULE / 'Properties/SteamWorkshopWebPropertyEditorView.swift').read_text().replace('NSOpenPanel()', 'PickerProbe()'))
            (Path(folder) / 'WorkshopPropertyDisplayStrings.json').write_bytes((ROOT / 'MyWallpaperX/Resources/WorkshopPropertyDisplayStrings.json').read_bytes())
            sources = [ROOT / 'MyWallpaperX/Core/WorkshopProperties/WorkshopPropertyDisplayResolver.swift',
                       ROOT / 'MyWallpaperX/Core/WorkshopProperties/WorkshopPropertyColor.swift',
                       ROOT / 'MyWallpaperX/Shared/Components/WallpaperLibraryControlStyle.swift',
                       ROOT / 'MyWallpaperX/Shared/Components/WallpaperFormFieldStyle.swift',
                       ROOT / 'MyWallpaperX/Core/PlaybackControl/ScenePlaybackShortcut.swift',
                       ROOT / 'MyWallpaperX/Core/SteamWorkshopScene/Runtime/Session/SceneDesktopWallpaperLaunchModels.swift',
                       ROOT / 'MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneUserProperty.swift',
                       ROOT / 'MyWallpaperX/Core/SteamWorkshopScene/Systems/Properties/SceneUserPropertyDefinitionParser.swift',
                       MODULE / 'Web/Core/SteamWorkshopWebPropertyModels.swift',
                       MODULE / 'Web/Core/SteamWorkshopService+WebDisplayConditionSupport.swift',
                       MODULE / 'Web/Core/SteamWorkshopService+WebDisplayConditionParsing.swift',
                       ROOT / 'MyWallpaperX/Shared/UI/Inspector/InspectorFadingScrollView.swift',
                       ROOT / 'MyWallpaperX/Shared/UI/WallpaperLibrarySheetPresentation.swift',
                       ROOT / 'MyWallpaperX/Modules/SteamWorkshop/Properties/WorkshopPropertyPanelViews.swift',
                       web_editor, ROOT / 'script/tests/fixtures/scene/SceneCommonPropertyPresentationChecks.swift',
                       MODULE / 'Properties/SteamWorkshopSceneCommonPropertyRows.swift',
                       MODULE / 'Properties/WorkshopPropertySlider.swift', editor, path]
            if active_app:
                sources.append(ROOT / 'script/tests/fixtures/shared/NativeAppHarness.swift')
            binary = prepare_native_app(Path(folder), 'Probe') if active_app else Path(folder) / 'Probe'
            compiled = subprocess.run(['xcrun', 'swiftc', *SWIFT_ISOLATION_FLAGS, '-Onone', '-parse-as-library', *map(str, sources), '-o', str(binary)],
                                      capture_output=True, text=True, timeout=90, env=runtime_environment)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            if active_app:
                result = run_native_app(binary, timeout=30)
                self.assertEqual(result.launch_returncode, 0, result.stderr)
                self.assertIn('Web/Scene presentation PASS:', result.stdout, result.stdout + result.stderr)
            else:
                result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30, env=runtime_environment)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertNotIn('Unable to simultaneously satisfy constraints', result.stderr)
            print(result.stdout.strip())


if __name__ == '__main__':
    unittest.main()
