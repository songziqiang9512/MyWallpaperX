@main enum WebPropertyPresentationChecks {
    @MainActor static func main() {
        initializeNativeAppHarness()
        let service = SteamWorkshopService.shared
        textLengthControlsPanel(service)
        authoredLayoutControlsPanel(service)
        var sliderDispatchChecks: [String: Bool] = [:]
        let raw = "<b>First line</b><br/>Second line<br/>作者中文标题<br/>完整的中文说明"
        let text = WorkshopPropertyDisplayResolver.plainText(raw)!
        let labels = ["toggle", "rate", "color", "mode", "input", "note"]
        let kinds: [SteamWorkshopWebPropertyKind] = [.toggle, .slider, .color, .combo, .text, .label]
        let values: [SteamWorkshopWebPropertyValue] = [.bool(true), .number(0.5), .string("0.1 0.2 0.3"), .string("A"), .string("raw text"), .string("")]
        let sceneTypes = ["bool", "slider", "color", "combo", "textinput", "text"]
        let sceneValues: [Any] = [true, 0.5, "0.1 0.2 0.3", "A", "raw text", ""]
        let optionText = String(repeating: "长选项 Long option ", count: 4)
        let options = ["A", "B"].map { value in
            var option = SteamWorkshopWebPropertyOption(label: "ui_close", value: .string(value), displayCondition: nil)
            option.displayLabel = optionText
            return option
        }
        let definitions = labels.indices.map { index in
            var definition = SteamWorkshopWebPropertyDefinition(key: labels[index], title: "Legacy / summary",
                kind: kinds[index], runtimeType: sceneTypes[index], order: index, minimumValue: 0, maximumValue: 1,
                allowsFractionalValues: true, fractionalPrecision: 2, displayCondition: nil,
                directoryMode: nil, fileType: nil, defaultValue: values[index], options: index == 3 ? options : [])
            definition.displayTitle = text
            return definition
        }
        let catalog = SceneUserPropertyDefinitionParser().parse(properties: Dictionary(uniqueKeysWithValues: labels.indices.map {
            (labels[$0], ["type": sceneTypes[$0], "text": raw, "value": sceneValues[$0],
                "order": $0, "min": 0, "max": 1, "precision": 2,
                "options": [["label": optionText, "value": "A"], ["label": optionText, "value": "B"]]] as [String: Any])
        }))
        func descendants<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, type) }
        }
        func settle(_ view: NSView) {
            for _ in 0..<5 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.008))
                while let event = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
                view.layoutSubtreeIfNeeded()
            }
        }
        for width: CGFloat in [324, 356, 480] {
            service.webDescriptor = .init(propertyDefinitions: definitions)
            service.webValues = Dictionary(uniqueKeysWithValues: zip(labels, values))
            service.webEvents = []; service.webPreviews = []
            let web = SteamWorkshopWebPropertyEditorView(record: .init(id: "web", title: "web"))
            let scene = SteamWorkshopScenePropertyEditorView(record: .init(id: "scene", title: "scene"),
                context: .init(catalog: catalog, actionableKeys: Set(labels), effectiveValues: catalog.defaultValues))
            let windows = [web, scene].map { view in
                let window = NSWindow(contentRect: NSRect(x: 14000, y: 14000, width: width, height: 560),
                    styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = view
                view.widthAnchor.constraint(equalToConstant: width).isActive = true
                window.orderFront(nil); settle(view)
                return window
            }
            let webScroll = descendants(web, NSScrollView.self).first!
            let sceneScroll = descendants(scene, NSScrollView.self).first!
            precondition(webScroll.frame == sceneScroll.frame && webScroll.frame == web.bounds,
                "both content viewports must fill the editor without fixed reset chrome")
            let sceneList = descendants(scene, NSCollectionView.self).first!
            let webRows = descendants(web, WorkshopPropertyRowView.self).filter { $0.style != .groupDisclosure }
            precondition(webRows.count == labels.count)
            for row in labels.indices {
                sceneList.scrollToItems(at: [IndexPath(item: row, section: 0)], scrollPosition: .top)
                scene.layoutSubtreeIfNeeded(); settle(scene)
                let sceneRow = descendants(sceneList.item(at: IndexPath(item: row, section: 0))!.view, WorkshopPropertyRowView.self).first!
                precondition(webRows[row].title.stringValue == text && sceneRow.title.stringValue == text)
                precondition(webRows[row].style == sceneRow.style && webRows[row].title.font == sceneRow.title.font)
                precondition(abs(webRows[row].bounds.height - sceneRow.bounds.height) < 1, "same title/type must have the same row height")
                if row == 4 {
                    for textRow in [webRows[row], sceneRow] {
                        let field = descendants(textRow, NSTextField.self).first { $0.isEditable }!
                        precondition(field.superview is WallpaperFormFieldSurface && !field.isBordered && !field.drawsBackground)
                        precondition(field.stringValue == "raw text" && field.delegate != nil && field.focusRingType == .exterior)
                    }
                }
                if row == 3 {
                    for choiceRow in [webRows[row], sceneRow] {
                        let popup = descendants(choiceRow, NSPopUpButton.self).first!
                        precondition(choiceRow.style == .choice)
                        precondition(abs(choiceRow.content.frame.maxX - (choiceRow.bounds.width - 4)) < 1,
                            "choice must share the trailing control edge")
                        precondition(choiceRow.content.bounds.width <= min(144, (width - 8) / 2) + 1)
                        let titleRect = choiceRow.title.alignmentRect(forFrame: choiceRow.title.frame)
                        precondition(titleRect.maxX + 11 <= choiceRow.content.frame.minX,
                            "long choice titles must wrap beside the menu, never overlap: \(choiceRow.title.frame) \(choiceRow.content.frame)")
                        let popupFrame = popup.convert(popup.bounds, to: choiceRow)
                        precondition(abs(popupFrame.midY - choiceRow.title.frame.midY) < 1,
                            "choice and title must remain on the same row")
                        precondition(popup.lineBreakMode == .byTruncatingTail)
                    }
                }
                let webControls = descendants(webRows[row], NSControl.self)
                let sceneControls = descendants(sceneRow, NSControl.self)
                precondition(webControls.count == sceneControls.count, "same property kind must expose the same native controls")
                let isSlider = webControls.contains { $0 is NSSlider }
                if isSlider {
                    for controls in [webControls, sceneControls] {
                        let field = controls.compactMap { $0 as? NSTextField }.first { $0.isEditable }!
                        precondition(field.superview is WallpaperFormFieldSurface && field.alignment == .right
                            && abs(field.superview!.bounds.width - 64) < 1)
                    }
                }
                for (webControl, sceneControl) in zip(webControls, sceneControls) {
                    let a = webControl.convert(webControl.bounds, to: webRows[row])
                    let b = sceneControl.convert(sceneControl.bounds, to: sceneRow)
                    if isSlider {
                        precondition(b.minX >= -1 && b.maxX <= width + 1
                            && b.minY >= -1 && b.maxY <= sceneRow.bounds.height + 1, "Scene slider number and track must fit")
                    } else {
                        precondition(abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1
                            && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1,
                            "native control geometry must match for \(labels[row]) at \(width). Web \(a), Scene \(b)")
                    }
                }
                for control in descendants(webRows[row], NSControl.self) {
                    let frame = control.convert(control.bounds, to: webRows[row])
                    precondition(frame.minX >= -1 && frame.maxX <= width + 1 && frame.minY >= -1
                        && frame.maxY <= webRows[row].bounds.height + 1, "Web property control clipped")
                }
            }
            let reset = descendants(web, NSButton.self).first { $0.title == String(localized: "Restore Defaults") }!
            precondition(reset.isDescendant(of: webScroll.documentView!))
            precondition(reset.bezelStyle == .glass && reset.borderShape == .capsule
                && abs(reset.convert(reset.bounds, to: web).midX - web.bounds.midX) < 1)
            for style: NSScroller.Style in [.overlay, .legacy] {
                webScroll.scrollerStyle = style; settle(web)
                webScroll.contentView.scroll(to: .zero); webScroll.flashScrollers(); settle(web)
                precondition(webScroll.verticalScroller?.isHidden == true, "Web scrollbar must stay hidden after style, layout and flash")
                let resetFrame = reset.convert(reset.bounds, to: web)
                let toggle = descendants(webRows[0], NSButton.self).first!
                let point = toggle.convert(NSPoint(x: toggle.bounds.maxX - 2, y: toggle.bounds.midY), to: web)
                precondition(web.hitTest(point) === toggle, "Web checkbox must not hit the scrollbar")
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -80, wheel2: 0, wheel3: 0)!
                webScroll.scrollWheel(with: NSEvent(cgEvent: event)!)
                precondition(webScroll.contentView.bounds.origin.y > 0)
                precondition(webScroll.verticalScroller?.isHidden == true, "Web wheel must not reveal a scrollbar")
                precondition(reset.convert(reset.bounds, to: web) != resetFrame, "reset must scroll with its content")
                sceneScroll.scrollerStyle = style
                sceneScroll.contentView.scroll(to: .zero); settle(scene)
                sceneScroll.flashScrollers(); settle(scene)
                precondition(sceneScroll.verticalScroller?.isHidden == true, "Scene shared-panel scrollbar must stay hidden after style, layout and flash")
                let sceneReset = descendants(scene, NSButton.self).first { $0.title == String(localized: "Restore Defaults") }!
                precondition(sceneReset.isDescendant(of: sceneScroll.documentView!))
                let sceneResetFrame = sceneReset.convert(sceneReset.bounds, to: scene)
                let sceneEvent = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -100, wheel2: 0, wheel3: 0)!
                sceneScroll.scrollWheel(with: NSEvent(cgEvent: sceneEvent)!); settle(scene)
                precondition(!sceneReset.isDescendant(of: scene)
                    || sceneReset.convert(sceneReset.bounds, to: scene) != sceneResetFrame,
                    "Scene reset must also leave its original viewport position")
                sceneScroll.contentView.scroll(to: .zero); settle(scene)
                sceneScroll.flashScrollers(); settle(scene)
                precondition(sceneScroll.verticalScroller?.isHidden == true, "Scene shared-panel scrollbar must stay hidden after style, layout and flash")
                precondition(descendants(scene, NSButton.self).filter { $0.title == String(localized: "Restore Defaults") }.count == 1)
            }
            let input = descendants(web, NSTextField.self).first { $0.placeholderString == text }!
            precondition(input.placeholderString == text && input.accessibilityLabel() == text,
                "Web plain display title must label the string field and its placeholder")
            let inputDelegate = input.delegate!
            let beforeUnchangedText = service.webEvents.count
            input.sendAction(input.action, to: input.target)
            inputDelegate.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: input))
            precondition(service.webEvents.count == beforeUnchangedText,
                "unchanged Return and end editing must not persist or rebuild Web text")
            input.stringValue = "temporary live preview"
            inputDelegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: input))
            let previewsBeforeCancel = service.webPreviews.count
            input.stringValue = "raw text"
            inputDelegate.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: input))
            precondition(service.webEvents.count == beforeUnchangedText && service.webPreviews.count == previewsBeforeCancel + 1
                && service.webPreviews.last?.1 == .string("raw text"),
                "canceling text after a live preview must restore runtime once without a persistent edit")
            input.sendAction(input.action, to: input.target)
            inputDelegate.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: input))
            precondition(service.webEvents.count == beforeUnchangedText && service.webPreviews.count == previewsBeforeCancel + 1,
                "a repeated end event after cancellation must not reproject the same runtime value")
            input.scrollToVisible(input.bounds)
            precondition(windows[0].makeFirstResponder(input))
            let inputEditor = input.currentEditor() as! NSTextView
            inputEditor.setMarkedText("候选", selectedRange: NSRange(location: 2, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0))
            precondition(inputEditor.hasMarkedText())
            let previewsBeforeMarkedText = service.webPreviews.count
            let markedText = input.stringValue
            inputDelegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: input))
            precondition(service.webEvents.count == beforeUnchangedText && service.webPreviews.count == previewsBeforeMarkedText + 1
                && service.webPreviews.last?.1 == .string(markedText),
                "marked text must keep the original live preview payload without a persistent edit")
            inputEditor.unmarkText()
            let editedText = "  中文完成 \n"
            input.stringValue = editedText
            input.sendAction(input.action, to: input.target)
            inputDelegate.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: input))
            precondition(service.webEvents.count == beforeUnchangedText + 1
                && service.webEvents.last?.0 == "input" && service.webEvents.last?.1 == .string(editedText),
                "changed text must preserve whitespace and persist once for Return plus end editing")
            settle(web)
            service.webValues["input"] = .string("external accepted text")
            let rebuildTrigger = descendants(web, NSPopUpButton.self).first!
            rebuildTrigger.selectItem(at: 0); rebuildTrigger.sendAction(rebuildTrigger.action, to: rebuildTrigger.target)
            settle(web)
            let projectedInput = descendants(web, NSTextField.self).first { $0.placeholderString == text }!
            precondition(projectedInput !== input && projectedInput.stringValue == "external accepted text")
            let beforeProjectedEcho = service.webEvents.count
            projectedInput.sendAction(projectedInput.action, to: projectedInput.target)
            projectedInput.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: projectedInput))
            precondition(service.webEvents.count == beforeProjectedEcho,
                "rebuilding from an external accepted value must retire the old text baseline")
            let popup = descendants(web, NSPopUpButton.self).first!
            precondition(popup.itemArray.map(\.title) == Array(repeating: optionText, count: 2))
            popup.selectItem(at: 1); popup.sendAction(popup.action, to: popup.target)
            precondition(service.webEvents.last?.0 == "mode" && service.webEvents.last?.1 == .string("B"), "translated duplicate labels must keep distinct original values")
            settle(web)
            let well = descendants(web, NSColorWell.self).first!
            well.color = NSColor(deviceRed: 0.4, green: 0.5, blue: 0.6, alpha: 1)
            well.sendAction(well.action, to: well.target)
            precondition(service.webPreviews.last?.0 == "color")
            reset.performClick(nil)
            let committed = service.webEvents.count
            RunLoop.main.run(until: Date().addingTimeInterval(0.7))
            precondition(service.webEvents.count == committed && service.webValues["color"] == .string("0.1 0.2 0.3"), "late color commit must not undo reset")
            for window in windows { window.contentView = nil; window.close() }
        }
        let collisionKey = "web-common-adjustments"
        let collisionSlider = SteamWorkshopWebPropertyDefinition(key: collisionKey, title: "Rate", kind: .slider,
            runtimeType: "slider", order: 0, minimumValue: 0, maximumValue: 1, allowsFractionalValues: true,
            fractionalPrecision: 2, displayCondition: nil, directoryMode: nil, fileType: nil,
            defaultValue: .number(0.5), options: [])
        service.webDescriptor = .init(propertyDefinitions: [collisionSlider])
        service.webValues = [collisionKey: .number(0.5)]
        let sliderEditor = SteamWorkshopWebPropertyEditorView(record: .init(id: "slider-events", title: "slider-events"))
        let sliderWindow = NSWindow(contentRect: NSRect(x: 14000, y: 14000, width: 356, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        sliderWindow.center()
        sliderWindow.isReleasedWhenClosed = false; sliderWindow.contentView = sliderEditor
        sliderWindow.makeKeyAndOrderFront(nil); NSApp.activate()
        settle(sliderEditor)
        precondition(NSApp.isActive && sliderWindow.isKeyWindow, "native slider keyboard checks require an active key window")
        let keyboardSlider = descendants(sliderEditor, WorkshopPropertySlider.self).first!
        precondition(sliderWindow.makeFirstResponder(keyboardSlider))
        let beforeKeyCommit = service.webEvents.count, beforeKeyPreview = service.webPreviews.count
        let right = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: sliderWindow.windowNumber, context: nil, characters: "\u{f703}",
            charactersIgnoringModifiers: "\u{f703}", isARepeat: false, keyCode: 124)!
        NSApp.sendEvent(right)
        precondition(service.webEvents.count == beforeKeyCommit + 1 && keyboardSlider.doubleValue > 0.5
            && service.webEvents.last?.0 == collisionKey && service.webEvents.last?.1 == .number(keyboardSlider.doubleValue),
            "native slider arrow input must commit its normalized value once")
        sliderDispatchChecks["native-keyboard-action-does-not-preview-before-commit"] = service.webPreviews.count == beforeKeyPreview
        settle(sliderEditor)
        let accessibleSlider = descendants(sliderEditor, WorkshopPropertySlider.self).first!
        precondition(accessibleSlider !== keyboardSlider && sliderWindow.firstResponder === accessibleSlider
            && accessibleSlider.doubleValue == keyboardSlider.doubleValue,
            "the asynchronous Web rebuild must restore slider value and keyboard focus")
        let beforeAXCommit = service.webEvents.count, beforeAXPreview = service.webPreviews.count
        let beforeAXValue = accessibleSlider.doubleValue
        // AppKit can report false after dispatching the increment; verify its actual value and action below.
        _ = accessibleSlider.accessibilityPerformIncrement()
        precondition(service.webEvents.count == beforeAXCommit + 1 && accessibleSlider.doubleValue > beforeAXValue
            && service.webEvents.last?.1 == .number(accessibleSlider.doubleValue),
            "the native accessibility increment must commit once")
        sliderDispatchChecks["native-accessibility-action-does-not-preview-before-commit"] = service.webPreviews.count == beforeAXPreview
        settle(sliderEditor)
        for (raw, expected, summary) in [(0.626, 0.63, "0.63"), (-2.0, 0.0, "0.00"), (3.0, 1.0, "1.00")] {
            let slider = descendants(sliderEditor, WorkshopPropertySlider.self).first!
            let beforeCommit = service.webEvents.count, beforePreview = service.webPreviews.count
            slider.doubleValue = raw; slider.sendAction(slider.action, to: slider.target)
            precondition(service.webEvents.count == beforeCommit + 1 && service.webEvents.last?.0 == collisionKey
                && service.webEvents.last?.1 == .number(expected) && slider.doubleValue == expected,
                "nontracking Web slider actions must retain precision and native bounds")
            precondition(descendants(sliderEditor, NSTextField.self).contains { $0.stringValue == summary },
                "slider summary must use the normalized value before rebuilding")
            sliderDispatchChecks["nontracking-\(raw)-does-not-preview-before-commit"] = service.webPreviews.count == beforePreview
            settle(sliderEditor)
            precondition(descendants(sliderEditor, WorkshopPropertySlider.self).first!.doubleValue == expected)
        }
        let senderOwner = descendants(sliderEditor, WorkshopPropertySlider.self).first!
        let plain = NSSlider(value: 0.346, minValue: 0, maxValue: 1, target: senderOwner.target, action: senderOwner.action)
        let beforePlainCommit = service.webEvents.count, beforePlainPreview = service.webPreviews.count
        plain.isHighlighted = true; plain.sendAction(plain.action, to: plain.target)
        precondition(service.webEvents.count == beforePlainCommit && service.webPreviews.count == beforePlainPreview + 1
            && service.webPreviews.last?.1 == .number(0.35) && plain.doubleValue == 0.35,
            "a highlighted plain NSSlider sender must preserve its preview fallback")
        plain.isHighlighted = false; plain.doubleValue = 0.474
        let beforePlainReleasePreview = service.webPreviews.count
        plain.sendAction(plain.action, to: plain.target)
        precondition(service.webEvents.count == beforePlainCommit + 1 && service.webEvents.last?.1 == .number(0.47)
            && plain.doubleValue == 0.47, "an unhighlighted plain NSSlider sender must commit once")
        sliderDispatchChecks["plain-unhighlighted-action-does-not-preview-before-commit"] = service.webPreviews.count == beforePlainReleasePreview
        withExtendedLifetime(senderOwner) {}
        settle(sliderEditor)
        let trackingSlider = descendants(sliderEditor, WorkshopPropertySlider.self).first!
        let beforeTrackingCommit = service.webEvents.count, beforeTrackingPreview = service.webPreviews.count
        // The tracking state is controlled; the action target and end callback remain production.
        trackingSlider.isTrackingMouse = true
        for raw in [0.234, 0.678] {
            trackingSlider.doubleValue = raw; trackingSlider.sendAction(trackingSlider.action, to: trackingSlider.target)
        }
        precondition(service.webEvents.count == beforeTrackingCommit && service.webPreviews.count == beforeTrackingPreview + 2
            && service.webPreviews.suffix(2).map(\.1) == [.number(0.23), .number(0.68)]
            && trackingSlider.doubleValue == 0.68,
            "tracking slider actions must preview each normalized value without committing")
        precondition(descendants(sliderEditor, NSTextField.self).contains { $0.stringValue == "0.68" })
        trackingSlider.isTrackingMouse = false
        trackingSlider.onTrackingEnded!(trackingSlider)
        precondition(service.webEvents.count == beforeTrackingCommit + 1 && service.webPreviews.count == beforeTrackingPreview + 2
            && service.webEvents.last?.0 == collisionKey && service.webEvents.last?.1 == .number(0.68),
            "the original tracking-ended callback must commit the final value once without another preview")
        settle(sliderEditor)
        let integer = SteamWorkshopWebPropertyDefinition(key: "integer-rate", title: "Integer slider", kind: .slider,
            runtimeType: "slider", order: 0, minimumValue: -2, maximumValue: 3, allowsFractionalValues: false,
            fractionalPrecision: nil, displayCondition: nil, directoryMode: nil, fileType: nil, defaultValue: .number(0), options: [])
        service.webDescriptor = .init(propertyDefinitions: [integer]); service.webValues = [integer.key: .number(0)]
        let integerEditor = SteamWorkshopWebPropertyEditorView(record: .init(id: "integer-slider", title: "integer-slider"))
        sliderWindow.contentView = integerEditor; settle(integerEditor)
        for (raw, expected) in [(-1.6, -2.0), (1.6, 2.0)] {
            let slider = descendants(integerEditor, WorkshopPropertySlider.self).first!
            let beforeCommit = service.webEvents.count, beforePreview = service.webPreviews.count
            slider.doubleValue = raw; slider.sendAction(slider.action, to: slider.target)
            precondition(service.webEvents.count == beforeCommit + 1 && service.webEvents.last?.0 == integer.key
                && service.webEvents.last?.1 == .number(expected) && slider.doubleValue == expected)
            precondition(descendants(integerEditor, NSTextField.self).contains { $0.stringValue == String(Int(expected)) },
                "integer slider normalization must retain its integer summary")
            sliderDispatchChecks["integer-\(raw)-does-not-preview-before-commit"] = service.webPreviews.count == beforePreview
            settle(integerEditor)
        }
        let stepped = SteamWorkshopWebPropertyDefinition(key: "quality-scale", title: "Render scale", kind: .slider,
            runtimeType: "slider", order: 0, minimumValue: 0.13, maximumValue: 1.1, allowsFractionalValues: true,
            fractionalPrecision: nil, displayCondition: nil, directoryMode: nil, fileType: nil,
            defaultValue: .number(0.55), options: [], stepValue: 0.25)
        let originalValue = 0.51
        service.webDescriptor = .init(propertyDefinitions: [stepped])
        service.webValues = [stepped.key: .number(originalValue)]
        let steppedEditor = SteamWorkshopWebPropertyEditorView(record: .init(id: "step-slider", title: "step-slider"))
        sliderWindow.contentView = steppedEditor
        settle(steppedEditor)
        func steppedSlider() -> WorkshopPropertySlider {
            descendants(steppedEditor, WorkshopPropertySlider.self).first!
        }
        func track(_ slider: WorkshopPropertySlider, from location: NSPoint, to points: [NSPoint],
                   release: NSPoint? = nil) {
            func mouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: slider.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sliderWindow.windowNumber,
                    context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!
            }
            NSApp.postEvent(mouse(.leftMouseDown, location), atStart: false)
            for point in points {
                NSApp.postEvent(mouse(.leftMouseDragged, point), atStart: false)
            }
            NSApp.postEvent(mouse(.leftMouseUp, release ?? points.last ?? location), atStart: false)
            let down = NSApp.nextEvent(matching: .leftMouseDown, until: Date().addingTimeInterval(0.5),
                                      inMode: .default, dequeue: true)!
            NSApp.sendEvent(down)
        }
        func knobCenter(_ slider: WorkshopPropertySlider) -> NSPoint {
            let knob = (slider.cell as! NSSliderCell).knobRect(flipped: slider.isFlipped)
            return NSPoint(x: knob.midX, y: knob.midY)
        }
        let stepStartCommit = service.webEvents.count, stepStartPreview = service.webPreviews.count
        let initialSlider = steppedSlider()
        let initialKnob = knobCenter(initialSlider)
        track(initialSlider, from: initialKnob, to: [])
        precondition(steppedSlider().doubleValue == originalValue
            && service.webEvents.count == stepStartCommit && service.webPreviews.count == stepStartPreview,
            "press and release on a saved off-grid value must preserve it")
        precondition(sliderWindow.makeFirstResponder(initialSlider))
        NSApp.sendEvent(right)
        precondition(steppedSlider().doubleValue == 0.63 && service.webEvents.last?.1 == .number(0.63))
        settle(steppedEditor)
        precondition(steppedSlider().accessibilityPerformIncrement() && steppedSlider().doubleValue == 0.88)
        settle(steppedEditor)
        precondition(steppedSlider().accessibilityPerformIncrement() && steppedSlider().doubleValue == 1.1)
        settle(steppedEditor)
        precondition(steppedSlider().accessibilityPerformDecrement() && steppedSlider().doubleValue == 0.88)
        settle(steppedEditor)
        precondition(service.webEvents.count == stepStartCommit + 4 && service.webPreviews.count == stepStartPreview,
            "keyboard and accessibility must take adjacent authored steps and include a short last interval")
        let stepTracker = steppedSlider()
        let trackedKnob = knobCenter(stepTracker)
        let points = [0.63, 0.605, 0.58, 0.34, 0.31, 0.28].map {
            NSPoint(x: stepTracker.bounds.minX + stepTracker.bounds.width * $0,
                    y: trackedKnob.y)
        }
        track(stepTracker, from: trackedKnob, to: points,
              release: NSPoint(x: stepTracker.bounds.minX, y: trackedKnob.y))
        let commits = service.webEvents.suffix(from: stepStartCommit + 4).map(\.1)
        let previews = service.webPreviews.suffix(from: stepStartPreview).map(\.1)
        let authored: Set<SteamWorkshopWebPropertyValue> = [.number(0.13), .number(0.38), .number(0.63)]
        // AppKit can coalesce queued drag events. Require the final native control value and one commit.
        precondition(!previews.isEmpty && Set(previews).isSubset(of: authored)
            && Set(previews).count == previews.count && commits == [.number(stepTracker.doubleValue)],
            "drag must preview only crossed authored steps and commit the actual knob value once: \(previews), \(commits)")
        sliderDispatchChecks["explicit-web-step-real-drag-keys-accessibility-history-and-endpoints"] = true
        let decimalStep = SteamWorkshopWebPropertyDefinition(key: "decimal-scale", title: "Render scale", kind: .slider,
            runtimeType: "slider", order: 0, minimumValue: 0, maximumValue: 1, allowsFractionalValues: true,
            fractionalPrecision: 2, displayCondition: nil, directoryMode: nil, fileType: nil,
            defaultValue: .number(0.6), options: [], stepValue: 0.3)
        service.webDescriptor = .init(propertyDefinitions: [decimalStep])
        service.webValues = [decimalStep.key: .number(0.6)]
        let decimalEditor = SteamWorkshopWebPropertyEditorView(record: .init(id: "decimal-slider", title: "decimal-slider"))
        sliderWindow.contentView = decimalEditor; settle(decimalEditor)
        let decimalSlider = descendants(decimalEditor, WorkshopPropertySlider.self).first!
        precondition(decimalSlider.accessibilityPerformIncrement() && service.webEvents.last?.1 == .number(0.9),
            "an authored decimal step must land on the exact numeric boundary consumed by the page")

        var tooFine = decimalStep
        tooFine.stepValue = 1e-320
        service.webDescriptor = .init(propertyDefinitions: [tooFine])
        service.webValues = [tooFine.key: .number(0.3)]
        let tinyEditor = SteamWorkshopWebPropertyEditorView(record: .init(id: "tiny-slider", title: "tiny-slider"))
        sliderWindow.contentView = tinyEditor; settle(tinyEditor)
        let tinySlider = descendants(tinyEditor, WorkshopPropertySlider.self).first!
        tinySlider.doubleValue = 0.404
        tinySlider.sendAction(tinySlider.action, to: tinySlider.target)
        precondition(service.webEvents.last?.1 == .number(0.4), "a step below representable range must retain ordinary precision")
        sliderWindow.contentView = nil; sliderWindow.close()
        let resourceKinds: [SteamWorkshopWebPropertyKind] = [.file, .directory]
        service.webDescriptor = .init(propertyDefinitions: resourceKinds.enumerated().map { index, kind in
            var definition = SteamWorkshopWebPropertyDefinition(key: "resource\(index)", title: "resource",
                kind: kind, runtimeType: kind.rawValue, order: index, minimumValue: nil, maximumValue: nil,
                allowsFractionalValues: false, fractionalPrecision: nil, displayCondition: nil,
                directoryMode: nil, fileType: "image", defaultValue: .string(""), options: [])
            definition.displayTitle = text
            return definition
        })
        service.webValues = ["resource0": .string("/own/image.png"), "resource1": .string("/own/folder")]
        let resources = SteamWorkshopWebPropertyEditorView(record: .init(id: "resources", title: "resources"))
        let resourceWindow = NSWindow(contentRect: NSRect(x: 14000, y: 14000, width: 324, height: 560),
            styleMask: [.titled], backing: .buffered, defer: false)
        resourceWindow.isReleasedWhenClosed = false; resourceWindow.contentView = resources; resourceWindow.orderFront(nil); settle(resources)
        let resourceRows = descendants(resources, WorkshopPropertyRowView.self).filter { $0.style == .resource }
        precondition(resourceRows.count == 2 && resourceRows.allSatisfy { $0.style == .resource })
        let chooseFile = descendants(resourceRows[0], NSButton.self).first { $0.title == String(localized: "Choose File") }!
        let beforeRepeatedFile = service.webEvents.count
        chooseFile.performClick(nil); chooseFile.performClick(nil)
        precondition(service.webEvents.count == beforeRepeatedFile + 2
            && service.webEvents.suffix(2).allSatisfy { $0.0 == "resource0" && $0.1 == .string("/own/selected.png") },
            "reselecting the same file must still reach its grant and explicit reapply service entry")
        let clear = descendants(resourceRows[0], NSButton.self).first { $0.toolTip == String(localized: "Clear Selection") }!
        clear.performClick(nil)
        precondition(service.webEvents.last?.0 == "resource0" && service.webEvents.last?.1 == .string(""))
        settle(resources)
        precondition(service.webValues["resource1"] == .string("/own/folder"), "file clear must not change directory values")
        let chooseDirectory = descendants(resources, NSButton.self).first { $0.title == String(localized: "Choose Folder") }!
        let beforeRepeatedDirectory = service.webEvents.count
        chooseDirectory.performClick(nil); chooseDirectory.performClick(nil)
        precondition(service.webEvents.count == beforeRepeatedDirectory + 2
            && service.webEvents.suffix(2).allSatisfy { $0.0 == "resource1" && $0.1 == .string("/own/selected.png") },
            "same-directory reauthorization must not use the text commit deduplication")
        resourceWindow.contentView = nil; resourceWindow.close()
        let numericText = SteamWorkshopWebPropertyDefinition(key: "numeric-text", title: "Legacy text input", kind: .text,
            runtimeType: "textinput", order: 0, minimumValue: nil, maximumValue: nil, allowsFractionalValues: true,
            fractionalPrecision: 2, displayCondition: nil, directoryMode: nil, fileType: nil, defaultValue: .number(0.5), options: [])
        service.webDescriptor = .init(propertyDefinitions: [numericText])
        service.webValues = [numericText.key: .number(0.5)]
        let formattedTextEditor = SteamWorkshopWebPropertyEditorView(record: .init(id: "numeric-text", title: "numeric-text"))
        let numericInput = descendants(formattedTextEditor, NSTextField.self).first { $0.isEditable }!
        precondition(numericInput.stringValue == "0.50")
        let beforeNumericText = service.webEvents.count
        numericInput.sendAction(numericInput.action, to: numericInput.target)
        numericInput.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: numericInput))
        precondition(service.webEvents.count == beforeNumericText,
            "unchanged formatted numeric text must not manufacture a number-to-string property edit")
        numericInput.stringValue = "0.6"
        numericInput.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: numericInput))
        precondition(service.webPreviews.last?.1 == .string("0.6"), "real text edits keep their original string preview semantics")
        numericInput.stringValue = "0.50"
        numericInput.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: numericInput))
        precondition(service.webPreviews.last?.1 == .number(0.5),
            "returning to the accepted display text must restore its original typed runtime value")
        let previewsAfterTypedRevert = service.webPreviews.count
        numericInput.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: numericInput))
        precondition(service.webEvents.count == beforeNumericText && service.webPreviews.count == previewsAfterTypedRevert)
        numericInput.stringValue = "0.7"
        numericInput.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: numericInput))
        numericInput.stringValue = "0.50"
        numericInput.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: numericInput))
        precondition(service.webEvents.count == beforeNumericText && service.webPreviews.count == previewsAfterTypedRevert + 2
            && service.webPreviews.last?.1 == .number(0.5), "canceling without a final change notification must also restore the typed baseline")
        numericInput.stringValue = "0.5"
        numericInput.sendAction(numericInput.action, to: numericInput.target)
        numericInput.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: numericInput))
        precondition(service.webEvents.count == beforeNumericText + 1 && service.webEvents.last?.1 == .string("0.5"),
            "a real text edit retains the existing raw string submission semantics")
        let composedText = "\u{00e9}", decomposedText = "e\u{0301}"
        precondition(composedText == decomposedText && !composedText.utf8.elementsEqual(decomposedText.utf8))
        service.webDescriptor = .init(propertyDefinitions: [definitions[4]])
        service.webValues = ["input": .string(composedText)]
        let unicodeEditor = SteamWorkshopWebPropertyEditorView(record: .init(id: "unicode-text", title: "unicode-text"))
        let unicodeInput = descendants(unicodeEditor, NSTextField.self).first { $0.isEditable }!
        precondition(unicodeInput.stringValue.utf8.elementsEqual(composedText.utf8))
        let beforeUnicodeText = service.webEvents.count
        unicodeInput.sendAction(unicodeInput.action, to: unicodeInput.target)
        unicodeInput.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: unicodeInput))
        precondition(service.webEvents.count == beforeUnicodeText, "identical raw UTF8 text remains an unchanged submission")
        unicodeInput.stringValue = decomposedText
        unicodeInput.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: unicodeInput))
        precondition(service.webPreviews.last?.1.stringValue.map { $0.utf8.elementsEqual(decomposedText.utf8) } == true,
            "a canonically equivalent but byte-different edit must retain its new preview payload")
        let beforeUnicodeCancel = service.webPreviews.count
        unicodeInput.stringValue = composedText
        unicodeInput.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: unicodeInput))
        precondition(service.webEvents.count == beforeUnicodeText && service.webPreviews.count == beforeUnicodeCancel + 1
            && service.webPreviews.last?.1.stringValue.map { $0.utf8.elementsEqual(composedText.utf8) } == true,
            "canceling the different Unicode spelling must restore the original raw bytes once")
        unicodeInput.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: unicodeInput))
        precondition(service.webEvents.count == beforeUnicodeText && service.webPreviews.count == beforeUnicodeCancel + 1,
            "an identical raw end event after Unicode cancellation must not project again")
        unicodeInput.stringValue = decomposedText
        unicodeInput.sendAction(unicodeInput.action, to: unicodeInput.target)
        unicodeInput.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: unicodeInput))
        precondition(service.webEvents.count == beforeUnicodeText + 1 && service.webEvents.last?.0 == "input"
            && service.webEvents.last?.1.stringValue.map { $0.utf8.elementsEqual(decomposedText.utf8) } == true,
            "Return and end editing must persist the different Unicode raw string exactly once")
        let ruleMarkup = ["Before<hr data-style='section'><b>中文标题</b><HR />After<hr>", "<hr class='only-rule'/>", "文字 &lt;hr&gt;"]
        let ruleCatalog = SceneUserPropertyDefinitionParser().parse(properties: Dictionary(uniqueKeysWithValues: ruleMarkup.indices.map {
            ("rule\($0)", ["type": "text", "text": ruleMarkup[$0], "order": $0] as [String: Any])
        }))
        let localizedRuleCatalog = SceneUserPropertyDefinitionParser().parse(properties: ["renamed": ["type": "text", "text": "author_rule"]])
        let localizedRuleContext = SteamWorkshopScenePropertyContext(catalog: localizedRuleCatalog, actionableKeys: [],
            effectiveValues: [:], propertyDisplayLocalization: .init(flat: ["author_rule": "<hr>"]))
        precondition(localizedRuleContext.definitions.count == 1 && localizedRuleContext.actionableDefinitions.isEmpty,
            "localized authored separators are display declarations, never runtime capability")
        let projectionRecord = SteamWorkshopDownloadRecord(id: "only-notes", title: "only-notes")
        precondition(service.projectedScenePropertyContext(localizedRuleContext, for: projectionRecord).definitions.count == 1,
            "real Scene admission must retain localized rule-only declarations")
        for markup in ["", "<img src='invalid'>"] {
            let decoration = SceneUserPropertyDefinitionParser().parse(properties: ["note": ["type": "text", "text": markup]])
            let context = SteamWorkshopScenePropertyContext(catalog: decoration, actionableKeys: [], effectiveValues: [:])
            precondition(service.projectedScenePropertyContext(context, for: projectionRecord).actionableDefinitions.isEmpty,
                "decorations still supply zero authored controls in the available Scene panel")
        }
        for width: CGFloat in [324, 480] {
            service.webDescriptor = .init(propertyDefinitions: ruleMarkup.indices.map { index in
                var definition = SteamWorkshopWebPropertyDefinition(key: "rule\(index)", title: ruleMarkup[index], kind: .label,
                    runtimeType: "text", order: index, minimumValue: nil, maximumValue: nil, allowsFractionalValues: false,
                    fractionalPrecision: nil, displayCondition: nil, directoryMode: nil, fileType: nil, defaultValue: .string(""), options: [])
                definition.displayTitleMarkup = ruleMarkup[index]
                return definition
            })
            let web = SteamWorkshopWebPropertyEditorView(record: .init(id: "rules", title: "rules"))
            let scene = SteamWorkshopScenePropertyEditorView(record: .init(id: "rules", title: "rules"),
                context: .init(catalog: ruleCatalog, actionableKeys: Set(ruleCatalog.definitions.map(\.key)), effectiveValues: [:]))
            for editor in [web as NSView, scene] {
                let window = NSWindow(contentRect: NSRect(x: 14000, y: 14000, width: width, height: 560),
                    styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = editor
                // The production inspector fixes its hosted editor width too.
                editor.widthAnchor.constraint(equalToConstant: width).isActive = true
                window.orderFront(nil); settle(editor)
                let list = descendants(editor, NSCollectionView.self).first
                let rows = list.map { list in
                    (0..<3).map { descendants(list.item(at: IndexPath(item: $0, section: 0))!.view, WorkshopPropertyRowView.self).first! }
                } ?? descendants(editor, WorkshopPropertyRowView.self).filter { $0.style == .note }
                precondition(rows.count == 3)
                for (index, row) in rows.enumerated() {
                    precondition(descendants(row, NSBox.self).count == [3, 1, 0][index],
                        "all authored rules must render, escaped markup stays literal")
                    precondition(row.title.presentation == WorkshopPropertyTextContent(markup: ruleMarkup[index]))
                    for child in descendants(row, NSBox.self) {
                        let frame = child.convert(child.bounds, to: row)
                        precondition(frame.width > width - 12 && frame.minY >= -1 && frame.maxY <= row.bounds.height + 1,
                            "rule must fill the title width without clipping: \(frame), row \(row.bounds), width \(width), \(type(of: editor)) \(editor.bounds)")
                    }
                }
                let offersReset = descendants(editor, NSButton.self).contains {
                    $0.title == String(localized: "Restore Defaults") && !$0.isHidden
                }
                precondition(offersReset, "both editors reset common values independently of author notes")
                window.contentView = nil; window.close()
            }
        }
        let gate = SteamWorkshopWebPropertyDefinition(key: "enabled", title: "Own enabled", kind: .toggle,
            runtimeType: "bool", order: 0, minimumValue: nil, maximumValue: nil, allowsFractionalValues: false,
            fractionalPrecision: nil, displayCondition: "enabled.value == true", directoryMode: nil, fileType: nil,
            defaultValue: .bool(true), options: [])
        service.webDescriptor = .init(propertyDefinitions: [gate]); service.webValues = ["enabled": .bool(true)]
        let hidden = SteamWorkshopWebPropertyEditorView(record: .init(id: "hidden", title: "hidden"))
        let toggle = descendants(descendants(hidden, WorkshopPropertyRowView.self).first { $0.style == .inline }!, NSButton.self).first!
        toggle.state = .off; toggle.sendAction(toggle.action, to: toggle.target); settle(hidden)
        precondition(service.webValues["enabled"] == .bool(false))
        for editor in [hidden, SteamWorkshopWebPropertyEditorView(record: .init(id: "hidden", title: "hidden"))] {
            precondition(descendants(editor, WorkshopPropertyRowView.self).allSatisfy { $0.style == .groupDisclosure })
            let scroll = descendants(editor, NSScrollView.self).first!
            let reset = descendants(editor, NSButton.self).first { $0.title == String(localized: "Restore Defaults") }!
            precondition(!editor.presentsOnlyMessage && !scroll.isHidden && !reset.isHidden,
                "all conditionally hidden controls must retain recovery, including after reopening")
        }
        descendants(hidden, NSButton.self).first { $0.title == String(localized: "Restore Defaults") }!.performClick(nil)
        precondition(service.webValues["enabled"] == .bool(true)
            && descendants(hidden, WorkshopPropertyRowView.self).contains { $0.style == .inline },
            "reset must restore the self-hidden control")
        let numeric = SteamWorkshopWebPropertyDefinition(key: "numericText", title: "Numeric text", kind: .text,
            runtimeType: "text", order: 0, minimumValue: nil, maximumValue: nil, allowsFractionalValues: true,
            fractionalPrecision: nil, displayCondition: nil, directoryMode: nil, fileType: nil,
            defaultValue: .number(12.5), options: [])
        service.webDescriptor = .init(propertyDefinitions: [numeric]); service.webValues = [numeric.key: .number(12.5)]
        service.webEvents = []
        let numericEditor = SteamWorkshopWebPropertyEditorView(record: .init(id: "numeric", title: "numeric"))
        let numericField = descendants(numericEditor, NSTextField.self).first { $0.isEditable }!
        precondition(numericField.superview is WallpaperFormFieldSurface && numericField.formatter == nil,
            "legacy text uses the same native surface without changing its payload")
        numericField.stringValue = "42.5"; numericField.sendAction(numericField.action, to: numericField.target)
        precondition(service.webEvents.last?.0 == numeric.key && service.webEvents.last?.1 == .string("42.5"),
            "authored text input with a numeric default keeps its original string submission")
        let titleCases: [(kind: SteamWorkshopWebPropertyKind, raw: String, markup: String?, plain: String?, expected: String?)] = [
            (.text, "Raw title", "<b>First</b><hr/>Second &amp; &#20013;", "ignored plain", "First\nSecond & 中"),
            (.text, "Legacy &amp; &#20013;", nil, nil, "Legacy & 中"),
            (.text, "Raw title", "", "must not fall back", String(localized: "Unnamed Property")),
            (.text, "Raw title", nil, "", String(localized: "Unnamed Property")),
            (.label, "Original note", "", "must not fall back", nil),
            (.group, "Original group", nil, "", nil),
        ]
        for (index, item) in titleCases.enumerated() {
            var definition = SteamWorkshopWebPropertyDefinition(key: "title\(index)", title: item.raw, kind: item.kind,
                runtimeType: "text", order: 0, minimumValue: nil, maximumValue: nil, allowsFractionalValues: false,
                fractionalPrecision: nil, displayCondition: nil, directoryMode: nil, fileType: nil,
                defaultValue: .string("kept value"), options: [])
            definition.displayTitleMarkup = item.markup; definition.displayTitle = item.plain
            service.webDescriptor = .init(propertyDefinitions: [definition]); service.webValues = [definition.key: .string("kept value")]
            let editor = SteamWorkshopWebPropertyEditorView(record: .init(id: "title-case", title: "title-case"))
            let rows = descendants(editor, WorkshopPropertyRowView.self).filter { $0.style != .groupDisclosure }
            if let expected = item.expected {
                precondition(rows.count == 1)
                let field = descendants(rows[0], NSTextField.self).first { $0.isEditable }!
                precondition(rows[0].title.stringValue == expected && field.placeholderString == expected
                    && field.accessibilityLabel() == expected && field.stringValue == "kept value",
                    "Web title, placeholder and AX must preserve markup/plain/fallback and explicit-empty precedence")
                if index == 0 {
                    precondition(rows[0].title.presentation.segments == [.text("First"), .separator, .text("Second & 中")],
                        "string control titles must retain their full authored separator presentation")
                }
            } else {
                precondition(rows.isEmpty && !editor.presentsOnlyMessage,
                    "explicit empty localized labels and groups stay hidden while common controls remain available")
            }
        }
        let group = SteamWorkshopWebPropertyDefinition(key: "author-group", title: "Author group", kind: .group,
            runtimeType: "group", order: 2, minimumValue: nil, maximumValue: nil, allowsFractionalValues: false,
            fractionalPrecision: nil, displayCondition: "enabled.value == true", directoryMode: nil, fileType: nil,
            defaultValue: .string(""), options: [])
        let groupGate = SteamWorkshopWebPropertyDefinition(key: "enabled", title: "Section gate", kind: .toggle,
            runtimeType: "bool", order: 1, minimumValue: nil, maximumValue: nil, allowsFractionalValues: false,
            fractionalPrecision: nil, displayCondition: nil, directoryMode: nil, fileType: nil,
            defaultValue: .bool(true), options: [])
        let theme = SteamWorkshopWebPropertyDefinition(key: "schemecolor", title: "Scheme", kind: .color,
            runtimeType: "color", order: 0, minimumValue: nil, maximumValue: nil, allowsFractionalValues: false,
            fractionalPrecision: nil, displayCondition: nil, directoryMode: nil, fileType: nil,
            defaultValue: .string("0.2 0.3 0.4"), options: [])
        service.webDescriptor = .init(propertyDefinitions: [theme, groupGate, group, stepped])
        service.webValues = ["enabled": .bool(true), "schemecolor": theme.defaultValue, stepped.key: .number(0.51)]
        let grouped = SteamWorkshopWebPropertyEditorView(record: .init(id: "grouped", title: "grouped"))
        func button(_ id: String) -> NSButton? {
            descendants(grouped, NSButton.self).first { $0.identifier?.rawValue == id }
        }
        let groupID = "web-author-group:author-group"
        precondition(button(groupID)?.state == .off && descendants(grouped, WorkshopPropertySlider.self).isEmpty)
        precondition(button("web-common-adjustments")?.state == .off && descendants(grouped, NSColorWell.self).isEmpty)
        button("web-common-adjustments")?.performClick(nil)
        precondition(descendants(grouped, NSColorWell.self).first?.accessibilityLabel() == String(localized: "Theme Color"))
        precondition(button("web-audio-listening")?.state == .on)
        button("web-audio-listening")?.performClick(nil)
        precondition(!service.webPropertyListensToAudio(for: "grouped") && service.webPropertyListensToAudio(for: "other-work"))
        let reopenedGroup = SteamWorkshopWebPropertyEditorView(record: .init(id: "grouped", title: "grouped"))
        descendants(reopenedGroup, NSButton.self).first { $0.identifier?.rawValue == "web-common-adjustments" }?.performClick(nil)
        precondition(descendants(reopenedGroup, NSButton.self).first { $0.identifier?.rawValue == "web-audio-listening" }?.state == .off)
        button(groupID)?.performClick(nil)
        let number = descendants(grouped, NSTextField.self).first { $0.identifier?.rawValue == "web-number:" + stepped.key }!
        let beforeNumber = service.webEvents.count
        number.stringValue = "0.61"
        number.sendAction(number.action, to: number.target)
        number.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: number))
        precondition(service.webEvents.count == beforeNumber + 1 && service.webValues[stepped.key] == .number(0.63))
        settle(grouped)
        let refreshedNumber = descendants(grouped, NSTextField.self).first { $0.identifier?.rawValue == "web-number:" + stepped.key }!
        let acceptedNumberText = refreshedNumber.stringValue
        refreshedNumber.stringValue = "NaN"
        refreshedNumber.sendAction(refreshedNumber.action, to: refreshedNumber.target)
        precondition(refreshedNumber.stringValue == acceptedNumberText && service.webEvents.count == beforeNumber + 1)
        button("web-value:enabled")?.performClick(nil)
        settle(grouped)
        precondition(button(groupID) == nil && descendants(grouped, WorkshopPropertySlider.self).isEmpty
            && service.webValues[stepped.key] == .number(0.63))
        button("web-value:enabled")?.performClick(nil)
        settle(grouped)
        precondition(button(groupID)?.state == .on && descendants(grouped, WorkshopPropertySlider.self).first?.doubleValue == 0.63)
        button("web-restore-defaults")?.performClick(nil)
        precondition(service.webPropertyListensToAudio(for: "grouped")
            && service.webValues[stepped.key] == stepped.defaultValue && button(groupID)?.state == .on)
        let visibleChoice = SteamWorkshopWebPropertyOption(label: "Visible choice", value: .string("visible"),
            displayCondition: "enabled.value == true")
        let hiddenChoice = SteamWorkshopWebPropertyOption(label: "Hidden choice", value: .string("hidden"),
            displayCondition: "enabled.value == false")
        let authoredChoice = SteamWorkshopWebPropertyDefinition(key: "author-choice", title: "Author choice",
            kind: .combo, runtimeType: "combo", order: 3, minimumValue: nil, maximumValue: nil,
            allowsFractionalValues: false, fractionalPrecision: nil, displayCondition: nil, directoryMode: nil,
            fileType: nil, defaultValue: .string("hidden"), options: [hiddenChoice, visibleChoice])
        let foldedNote = SteamWorkshopWebPropertyDefinition(key: "folded-note", title: "Author note", kind: .label,
            runtimeType: "text", order: 4, minimumValue: nil, maximumValue: nil, allowsFractionalValues: false,
            fractionalPrecision: nil, displayCondition: nil, directoryMode: nil, fileType: nil,
            defaultValue: .string(""), options: [visibleChoice])
        var note = foldedNote
        note.displayTitleMarkup = "<b>Note &amp; details</b><hr><span>Second line</span>"
        service.webDescriptor = .init(propertyDefinitions: [groupGate, group, authoredChoice, note])
        service.webValues = ["enabled": .bool(true), authoredChoice.key: .string("hidden")]
        service.webEvents = []; service.webPreviews = []
        let choiceEditor = SteamWorkshopWebPropertyEditorView(record: .init(id: "folded-options", title: "folded-options"))
        func choiceButton(_ id: String) -> NSButton? {
            descendants(choiceEditor, NSButton.self).first { $0.identifier?.rawValue == id }
        }
        precondition(descendants(choiceEditor, NSPopUpButton.self).isEmpty
            && descendants(choiceEditor, WorkshopPropertyRowView.self).allSatisfy { $0.style != .note },
            "collapsed author members do not display stale options or rich labels")
        choiceButton(groupID)?.performClick(nil)
        let popup = descendants(choiceEditor, NSPopUpButton.self).first!
        precondition(popup.itemArray.map { $0.representedObject as? String } == [nil, visibleChoice.id]
            && popup.selectedItem?.isEnabled == false
            && descendants(choiceEditor, WorkshopPropertyRowView.self).first { $0.style == .note }?.title
                .presentation.segments == [.text("Note & details"), .separator, .text("Second line")],
            "opening preserves a hidden current choice and restores full rich author label in order")
        popup.selectItem(at: 1); popup.sendAction(popup.action, to: popup.target)
        settle(choiceEditor)
        precondition(service.webEvents.last?.0 == authoredChoice.key && service.webValues[authoredChoice.key] == .string("visible"))
        choiceButton("web-value:enabled")?.performClick(nil); settle(choiceEditor)
        precondition(descendants(choiceEditor, NSPopUpButton.self).isEmpty)
        choiceButton("web-value:enabled")?.performClick(nil); settle(choiceEditor)
        let restoredPopup = descendants(choiceEditor, NSPopUpButton.self).first!
        precondition(restoredPopup.itemArray.map { $0.representedObject as? String } == [visibleChoice.id]
            && restoredPopup.selectedItem?.representedObject as? String == visibleChoice.id,
            "the same open group resolves current choices again after its author condition recovers")
        service.webDescriptor = .init(propertyDefinitions: [])
        service.webValues = [:]
        let empty = SteamWorkshopWebPropertyEditorView(record: .init(id: "empty", title: "empty"))
        precondition(!empty.presentsOnlyMessage && empty.emptyStateMessage == nil)
        service.webDescriptor = nil
        let unavailable = SteamWorkshopWebPropertyEditorView(record: .init(id: "empty", title: "empty"))
        precondition(unavailable.presentsOnlyMessage && unavailable.emptyStateMessage!.contains("\n"))
        print("Web slider dispatch checks", String(decoding: try! JSONSerialization.data(withJSONObject: sliderDispatchChecks, options: [.sortedKeys]), as: UTF8.self))
        fflush(stdout)
        precondition(sliderDispatchChecks.values.allSatisfy { $0 }, "nontracking Web slider actions must use only the commit service entry")
        print("Web/Scene presentation PASS: scrolling first-row reset, authored rules and bilingual rows, hidden scroller hit/wheel, original option payload and color/reset")
    }
    @MainActor private static func textLengthControlsPanel(_ service: SteamWorkshopService) {
        func definition(_ key: String, _ kind: SteamWorkshopWebPropertyKind, _ order: Int,
                        _ gate: String?, _ value: SteamWorkshopWebPropertyValue) -> SteamWorkshopWebPropertyDefinition {
            .init(key: key, title: key, kind: kind, runtimeType: kind == .text ? "textinput" : kind.rawValue,
                  order: order, minimumValue: nil, maximumValue: nil, allowsFractionalValues: false,
                  fractionalPrecision: nil, displayCondition: gate, directoryMode: nil, fileType: nil,
                  defaultValue: value, options: [])
        }
        let text = definition("caption", .text, 0, nil, .string(""))
        let note = definition("empty hint", .label, 1, "caption.value.length === 0", .string(""))
        let group = definition("details", .group, 2, "caption.value.length > 1", .string(""))
        let member = definition("choice", .toggle, 3, nil, .bool(true))
        service.webDescriptor = .init(propertyDefinitions: [text, note, group, member])
        service.webValues = ["caption": .string(""), "choice": .bool(true)]
        let editor = SteamWorkshopWebPropertyEditorView(record: .init(id: "text-length-panel", title: "Text length"))
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func control(_ id: String) -> NSControl? {
            descendants(editor).first { ($0 as? NSControl)?.identifier?.rawValue == id } as? NSControl
        }
        func showsHint() -> Bool {
            descendants(editor).contains { ($0 as? WorkshopPropertyRowView)?.title.stringValue == "empty hint" }
        }
        func commit(_ value: String) {
            let input = control("web-value:caption") as! NSTextField
            input.stringValue = value
            input.sendAction(input.action, to: input.target)
            input.delegate?.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: input))
            for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.008)); editor.layoutSubtreeIfNeeded() }
        }
        let groupID = "web-author-group:details"
        let memberID = "web-value:choice"
        precondition(showsHint() && control(groupID) == nil)
        commit("a")
        precondition(!showsHint() && control(groupID) == nil)
        commit("😀")
        precondition((control(groupID) as? NSButton)?.state == .off && control(memberID) == nil)
        (control(groupID) as? NSButton)?.performClick(nil)
        precondition((control(memberID) as? NSButton)?.state == .on)
        commit("")
        precondition(showsHint() && control(groupID) == nil && control(memberID) == nil)
        commit("😀")
        precondition((control(groupID) as? NSButton)?.state == .on && (control(memberID) as? NSButton)?.state == .on
                     && service.webValues["choice"] == .bool(true), "only panel visibility changes")
        service.webEvents = []; service.webPreviews = []
    }

    @MainActor private static func authoredLayoutControlsPanel(_ service: SteamWorkshopService) {
        func definition(_ key: String, _ kind: SteamWorkshopWebPropertyKind, _ type: String,
                        _ order: Int, _ value: SteamWorkshopWebPropertyValue, _ condition: String? = nil)
            -> SteamWorkshopWebPropertyDefinition {
            .init(key: key, title: key, kind: kind, runtimeType: type, order: order, minimumValue: nil,
                  maximumValue: nil, allowsFractionalValues: false, fractionalPrecision: nil,
                  displayCondition: condition, directoryMode: nil, fileType: nil, defaultValue: value, options: [])
        }
        var rows = [
            definition("enabled", .toggle, "bool", 0, .bool(true)),
            definition("clock", .group, "group", 1, .string(""), "enabled.value"),
            definition("inside-title", .text, "title", 2, .string("never an input")),
            definition("24h", .toggle, "bool", 3, .bool(false)),
            definition("groupend", .text, "textinput", 4, .string("still an ordinary input")),
            definition("almost-end", .text, "groupending", 5, .string("still grouped")),
            definition("hidden-end", .text, "groupend", 6, .string(""), "false"),
            definition("volume", .slider, "slider", 7, .number(0.5)),
            definition("notes", .group, "group", 8, .string("")),
            definition("caption", .text, "textinput", 9, .string("member")),
            definition("schemecolor", .color, "groupend", 10, .string("")),
            definition("after-scheme", .toggle, "bool", 11, .bool(true)),
            definition("last-end", .text, "groupend", 12, .string("")),
            definition("after-notes", .color, "color", 13, .string("0 1 0")),
            definition("outside-title", .text, "title", 14, .string(""), "!enabled.value"),
            definition("literal-title", .text, "textinput", 15, .string("ordinary text")),
            definition("always-title", .text, "title", 16, .string("")),
            definition("title-follower", .toggle, "bool", 17, .bool(true)),
        ]
        var blank = definition("blank-title", .text, "title", 18, .string(""))
        blank.displayTitleMarkup = ""
        rows.append(blank)
        // An already serialized descriptor keeps the original kind; layout is from runtimeType.
        let cached = try! JSONDecoder().decode([SteamWorkshopWebPropertyDefinition].self,
            from: JSONEncoder().encode(rows))
        service.webDescriptor = .init(propertyDefinitions: cached)
        service.webValues = Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0.defaultValue) })
        service.webEvents = []; service.webPreviews = []
        let editor = SteamWorkshopWebPropertyEditorView(record: .init(id: "web-layout-panel", title: "Author Layout"))
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func control(_ id: String) -> NSControl? {
            descendants(editor).first { ($0 as? NSControl)?.identifier?.rawValue == id } as? NSControl
        }
        func showsTitle(_ name: String) -> Bool {
            descendants(editor).contains { ($0 as? WorkshopPropertyRowView)?.style == .group
                && ($0 as? WorkshopPropertyRowView)?.title.stringValue == name }
        }
        func verifyIndependentControls() {
            precondition(control("web-value:volume") is WorkshopPropertySlider && control("web-value:after-scheme") is NSButton
                && control("web-value:after-notes") is NSColorWell,
                "an authored Group End makes subsequent controls independent of the preceding group")
            precondition(!showsTitle("blank-title") && showsTitle("always-title") && control("web-value:literal-title") is NSTextField
                && control("web-value:title-follower") is NSButton, "a static heading is not a group boundary")
            for key in ["hidden-end", "schemecolor", "last-end", "inside-title", "outside-title", "always-title", "blank-title"] {
                precondition(control("web-value:" + key) == nil, "a layout element is not a setting")
            }
        }
        let clock = "web-author-group:clock"
        verifyIndependentControls()
        precondition((control(clock) as? NSButton)?.state == .off
            && control("web-value:24h") == nil && control("web-value:caption") == nil && !showsTitle("inside-title")
            && !showsTitle("outside-title"))
        (control("web-common-adjustments") as? NSButton)?.performClick(nil)
        verifyIndependentControls()
        (control(clock) as? NSButton)?.performClick(nil)
        verifyIndependentControls()
        precondition(control("web-value:24h") is NSButton && control("web-value:groupend") is NSTextField
            && control("web-value:almost-end") is NSTextField && control("web-value:caption") == nil
            && showsTitle("inside-title") && !showsTitle("outside-title"))
        precondition(service.webEvents.isEmpty && service.webPreviews.isEmpty, "disclosure alone writes no author values")
        for show in [false, true] {
            (control("web-value:enabled") as? NSButton)?.performClick(nil)
            for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.008)); editor.layoutSubtreeIfNeeded() }
            verifyIndependentControls()
            precondition((control(clock) as? NSButton)?.state == (show ? .on : nil)
                && (control("web-value:24h") != nil) == show && showsTitle("inside-title") == show
                && showsTitle("outside-title") == !show)
        }
        precondition(service.webEvents.map { $0.0 } == ["enabled", "enabled"]
            && service.webValues["volume"] == .number(0.5) && service.webValues["caption"] == .string("member"))
        service.webEvents = []; service.webPreviews = []
    }

}
