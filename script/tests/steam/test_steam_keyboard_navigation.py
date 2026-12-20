"""Exercise the shared Steam grid keyboard owner and its AppKit wiring."""
import pathlib
import subprocess
import tempfile
import unittest

from script.tests.ui.test_ui_library_algorithms import declaration


ROOT = pathlib.Path(__file__).resolve().parents[3]
UI = ROOT / "MyWallpaperX/Modules/SteamWorkshop/UI"
KEYBOARD = UI / "SteamWorkshopGridKeyboardNavigation.swift"


class SteamKeyboardNavigationTests(unittest.TestCase):
    def test_actual_mouse_policy_keeps_focus_double_click_and_explicit_details(self):
        browser = (UI / "AppKitSteamWorkshopBrowserGridView.swift").read_text()
        support = (UI / "SteamWorkshopGridLayoutSupport.swift").read_text()
        fragments = {
            "// GRID_ROWS": declaration(support, "struct SteamWorkshopGridItems {"),
            "// GRID_LOOKUP": declaration(browser, "    private func itemIndex(for"),
            "// GRID_PATH": declaration(browser, "    private func indexPathForItemID(").replace("private func", "func", 1),
            "// GRID_ARROWS": declaration(browser, "    private func handleArrowKey(").replace("private func", "func", 1),
            "// GRID_FOCUS": declaration(browser, "    private func focusItem("),
            "// ACTUAL_CLICK_WIRING": declaration(browser, "        collectionView.primaryClickHandler = "),
            "// ACTUAL_REFERENCE_WIRING": declaration(browser, "        collectionView.referenceAt ="),
            "// ACTUAL_REFERENCE": declaration(browser, "    private nonisolated static func reference("),
            "// ACTUAL_OPEN_ITEM": declaration(browser, "    private func openItem(").replace("private func", "func", 1),
            "// ACTUAL_SELECTED_ITEM": declaration(browser, "    var selectedItem:"),
            "// ACTUAL_PRIMARY_CAPABILITY": declaration(browser, "    var selectedPrimaryAction:"),
            "// ACTUAL_PRIMARY_ACTION": declaration(browser, "    private func primaryAction("),
            "// ACTUAL_PERFORM_PRIMARY": declaration(browser, "    private func performPrimaryAction("),
            "// ACTUAL_SELECTED_PRIMARY": declaration(browser, "    func performSelectedPrimaryAction("),
            "// ACTUAL_SELECTED_DETAILS": declaration(browser, "    func inspectSelectedItem("),
            "// ACTUAL_CARD_DOWNLOAD_ACTION": declaration(browser, "{ [weak self] in\n                guard let self, let current = self.itemsByID[id] else { return }\n                self.onDownload(current)"),
            "// ACTUAL_EXPLICIT_DETAIL_ACTION": declaration(browser, "{ [weak self] in _ = self?.openItem(withID: id) }"),
            "// ACTUAL_CLICK_PREFERENCE": next(line for line in browser.splitlines() if "var opensDetailsOnSingleClick:" in line),
        }
        harness = r'''
import AppKit

struct SteamWorkshopBrowserItem { let id: String }
// GRID_ROWS
struct SteamWorkshopDownloadRecord { let id: String; var requiredDependencyID: String? = nil }
enum TestProgressPhase { case transferring, saving, failed }
struct TestProgress { let phase: TestProgressPhase }
@MainActor final class TestProgressStore {
    var values: [String: TestProgress] = [:]
    func snapshot(for id: String) -> TestProgress? { values[id] }
}
@MainActor final class TestService {
    var downloading = Set<String>(), queued = Set<String>(), pending = Set<String>()
    var records: [String: SteamWorkshopDownloadRecord] = [:]
    var detail: String?
    var presentations: [String] = []
    let downloadProgressStore = TestProgressStore()
    func isDownloading(itemID: String) -> Bool { downloading.contains(itemID) }
    func isQueuedForDownload(itemID: String) -> Bool { queued.contains(itemID) }
    func isLaunchPending(_ id: String) -> Bool { pending.contains(id) }
    func downloadRecord(for id: String) -> SteamWorkshopDownloadRecord? { records[id] }
    func presentItemDetail(_ item: SteamWorkshopBrowserItem) { detail = item.id; presentations.append(item.id) }
}
enum AppKitSteamWorkshopBrowserItem {
    struct OrganizationPresentation {
        var isPlaying = false, isSwitching = false, canPlay = true, canDownload = true
        var onPrimary: (() -> Void)?
    }
}
@MainActor enum WallpaperLibrarySheetPresentation {
    static var permits = true
    static func permitsInput(in window: NSWindow?) -> Bool { permits && window != nil }
}
@MainActor final class ClickItem: NSCollectionViewItem {
    override func loadView() { view = NSView() }
}
@MainActor final class ClickGridProbe {
    let collectionView: SteamWorkshopKeyboardCollectionView
    let dataSource: NSCollectionViewDiffableDataSource<Int, String>
    var window: NSWindow? { collectionView.window }
    var itemsByID = SteamWorkshopGridItems([.init(id: "first"), .init(id: "second")])
    let selection: WallpaperLibrarySelectionBinding
    var orderedIDs: [String] { itemsByID.orderedIDs }
    let currentColumnCount = 2
    var scrolled: IndexPath?
    func scrollToItem(_ id: String) { scrolled = indexPathForItemID(id) }
    var keyboardFocusedID: String? { selection.current().focusedReference?.sourceID }
    let service = TestService()
    var makeOrganization: ((SteamWorkshopBrowserItem) -> AppKitSteamWorkshopBrowserItem.OrganizationPresentation?)?
    var thumbnailDemandIsVisible = true
    var opened: [String] = []
    var downloaded: [String] = [], applied: [String] = [], stopped: [String] = []
    var onOpen: (SteamWorkshopBrowserItem) -> Void = { _ in }
    var onDownload: (SteamWorkshopBrowserItem) -> Void = { _ in }
    var onSetAsWallpaper: (SteamWorkshopDownloadRecord) -> Void = { _ in }
    // ACTUAL_SELECTED_ITEM
    // ACTUAL_PRIMARY_CAPABILITY
    // ACTUAL_CLICK_PREFERENCE
    // ACTUAL_REFERENCE
    init(_ collection: SteamWorkshopKeyboardCollectionView, _ source: NSCollectionViewDiffableDataSource<Int, String>,
         selection: WallpaperLibrarySelectionBinding) {
        collectionView = collection; dataSource = source
        self.selection = selection
        onOpen = { [weak self] item in
            guard let self else { return }
            opened.append(item.id)
            service.detail = service.detail == item.id ? nil : item.id
        }
        onDownload = { [weak self] item in self?.downloaded.append(item.id) }
        onSetAsWallpaper = { [weak self] record in self?.applied.append(record.id) }
    }
    func bind() {
        // ACTUAL_REFERENCE_WIRING
        // ACTUAL_CLICK_WIRING
    }
    // GRID_LOOKUP
    // GRID_PATH
    // GRID_ARROWS
    // GRID_FOCUS
    // ACTUAL_OPEN_ITEM
    // ACTUAL_PRIMARY_ACTION
    // ACTUAL_PERFORM_PRIMARY
    // ACTUAL_SELECTED_PRIMARY
    // ACTUAL_SELECTED_DETAILS
    func explicitDetailAction(_ id: String) -> () -> Void {
        return // ACTUAL_EXPLICIT_DETAIL_ACTION
    }
    func cardDownloadAction(_ id: String) -> () -> Void {
        return // ACTUAL_CARD_DOWNLOAD_ACTION
    }
}
@main struct Harness {
    @MainActor static func main() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.close() }
        let selection = WallpaperLibrarySelectionProbe()
        let collection = SteamWorkshopKeyboardCollectionView(selection: selection.binding)
        collection.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        collection.isSelectable = false
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 150, height: 150)
        collection.collectionViewLayout = layout
        collection.register(ClickItem.self, forItemWithIdentifier: .init("item"))
        window.contentView = collection
        let source = NSCollectionViewDiffableDataSource<Int, String>(collectionView: collection) { collection, path, _ in
            collection.makeItem(withIdentifier: .init("item"), for: path)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0]); snapshot.appendItems(["first", "second"])
        source.apply(snapshot, animatingDifferences: false)
        collection.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        let grid = ClickGridProbe(collection, source, selection: selection.binding)
        grid.bind()
        func mouse(_ index: Int, count: Int, modifiers: NSEvent.ModifierFlags = []) {
            let path = IndexPath(item: index, section: 0)
            let rect = layout.layoutAttributesForItem(at: path)!.frame
            let point = collection.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1)!
            }
            collection.mouseDown(with: event(.leftMouseDown))
            collection.mouseUp(with: event(.leftMouseUp))
        }
        mouse(0, count: 1)
        precondition(grid.opened.isEmpty && grid.keyboardFocusedID == "first" && window.firstResponder === collection,
            "default single click must update focus without opening details")
        mouse(1, count: 1)
        precondition(grid.opened.isEmpty && grid.keyboardFocusedID == "second",
            "selection-only clicks must move focus")
        mouse(0, count: 1, modifiers: .shift)
        precondition(selection.state.isSelecting && selection.state.references.count == 2 && grid.opened.isEmpty
            && grid.selectedPrimaryAction == nil && !grid.inspectSelectedItem(),
            "Shift must publish the inclusive range without opening a single card")
        collection.clearSelection()
        grid.opensDetailsOnSingleClick = { true }
        mouse(0, count: 1)
        precondition(grid.opened == ["first"] && grid.keyboardFocusedID == "first",
            "the live preference must allow exactly one single-click detail delivery")
        grid.opensDetailsOnSingleClick = { false }
        mouse(1, count: 2)
        precondition(grid.opened == ["first", "second"] && grid.keyboardFocusedID == "second",
            "double click must retain its explicit original open semantics")
        precondition(grid.selectedItem?.id == "second" && grid.selectedPrimaryAction != nil
            && grid.performSelectedPrimaryAction() && grid.downloaded == ["second"] && grid.opened == ["first", "second"],
            "Return downloads the fixed selected remote item without opening details")
        grid.service.records["second"] = .init(id: "second")
        precondition(grid.performSelectedPrimaryAction() && grid.applied == ["second"],
            "the same selected primary applies its published local record")
        grid.service.records["second"]?.requiredDependencyID = "host"
        precondition(grid.selectedPrimaryAction?.title == String(localized: "Open Details"),
            "the native menu should offer details for the item requiring a Web host")
        precondition(grid.performSelectedPrimaryAction() && grid.performSelectedPrimaryAction()
            && grid.service.presentations == ["second", "second"] && grid.service.detail == "second" && grid.applied == ["second"],
            "repeated Web dependency commands keep the requested details open")
        grid.service.records["second"]?.requiredDependencyID = nil
        grid.makeOrganization = { [weak grid] item in
            .init(isPlaying: true, onPrimary: { grid?.stopped.append(item.id) })
        }
        precondition(grid.performSelectedPrimaryAction() && grid.stopped == ["second"],
            "a playing item delegates Stop to its original fixed organization action")
        let heldStop = grid.selectedPrimaryAction!.action
        grid.makeOrganization = nil
        heldStop()
        precondition(grid.stopped == ["second", "second"] && grid.applied == ["second"],
            "a selected action factory retains the original Stop callback instead of reclassifying it as Apply")
        grid.service.downloading.insert("second")
        precondition(grid.selectedPrimaryAction == nil && !grid.performSelectedPrimaryAction(),
            "Return cannot reenter a running transfer")
        grid.service.downloading.removeAll()
        grid.service.downloadProgressStore.values["second"] = .init(phase: .saving)
        precondition(!grid.performSelectedPrimaryAction(), "Return cannot reenter saving")
        grid.service.downloadProgressStore.values["second"] = .init(phase: .failed)
        precondition(grid.performSelectedPrimaryAction() && grid.downloaded == ["second", "second"] && grid.applied == ["second"],
            "an update failure retries its original download while the ready old version remains published")
        grid.cardDownloadAction("second")()
        precondition(grid.downloaded == ["second", "second", "second"] && grid.applied == ["second"],
            "the original card Retry callback must never reclassify a ready old version as Apply")
        grid.service.downloadProgressStore.values.removeAll()
        grid.service.pending.insert("second")
        precondition(!grid.performSelectedPrimaryAction(), "Return cannot reenter a pending launch")
        grid.service.pending.removeAll()
        grid.thumbnailDemandIsVisible = false
        precondition(!grid.performSelectedPrimaryAction() && !grid.inspectSelectedItem(), "hidden consumer cannot run commands")
        grid.thumbnailDemandIsVisible = true
        WallpaperLibrarySheetPresentation.permits = false
        precondition(!grid.performSelectedPrimaryAction() && !grid.inspectSelectedItem(), "a sheet owns the input domain")
        WallpaperLibrarySheetPresentation.permits = true
        precondition(grid.inspectSelectedItem() && grid.service.presentations == ["second", "second", "second"]
            && grid.service.detail == "second" && grid.opened == ["first", "second"],
            "the explicit info command keeps the selected detail open")
        let explicit = grid.explicitDetailAction("first")
        explicit()
        precondition(grid.opened == ["first", "second", "first"] && grid.service.detail == "first" && grid.keyboardFocusedID == "first",
            "the original onOpen producer used by detail controls and AX must bypass the mouse-only preference")
        explicit()
        precondition(grid.service.detail == nil, "the card detail button toggles its own open detail")
        let prefixRows = (0..<40).map { SteamWorkshopBrowserItem(id: String($0)) }
        grid.itemsByID = SteamWorkshopGridItems(prefixRows + [.init(id: "second"), .init(id: "first")], replacing: grid.itemsByID)
        precondition(grid.handleArrowKey(123, extending: false) && grid.keyboardFocusedID == "second"
            && grid.scrolled == IndexPath(item: prefixRows.count, section: 0), "arrow navigation must follow the reordered rows")
        precondition(grid.openItem(withID: "first", opensDetails: false) && grid.keyboardFocusedID == "first",
            "selection must resolve against the new order without opening details")
        grid.itemsByID = SteamWorkshopGridItems([.init(id: "second")], replacing: grid.itemsByID)
        precondition(grid.indexPathForItemID("first") == nil && grid.indexPathForItemID("second") == IndexPath(item: 0, section: 0),
            "positions must drop removed items and keep surviving rows")
        explicit()
        precondition(grid.opened.count == 4, "a retained explicit action cannot open a removed source item")
        withExtendedLifetime(source) {}
        print("Steam actual mouse policy: fixed primary, busy rejection, double click and explicit details PASS")
    }
}
'''
        for marker, fragment in fragments.items():
            self.assertEqual(harness.count(marker), 1)
            harness = harness.replace(marker, fragment)
        with tempfile.TemporaryDirectory(prefix="mwx-steam-click-policy-", dir="/private/tmp") as directory:
            root = pathlib.Path(directory)
            source = root / "Harness.swift"
            source.write_text(harness)
            collection = root / "SteamWorkshopKeyboardCollectionView.swift"
            collection.write_bytes((UI / collection.name).read_bytes())
            binary = root / "checks"
            build = subprocess.run(
                ["xcrun", "swiftc", "-parse-as-library", "-warnings-as-errors", str(collection), str(KEYBOARD),
                 *[str(ROOT / "MyWallpaperX/Models" / name) for name in
                   ("WallpaperReference.swift", "WallpaperContent.swift", "WallpaperLibraryPage.swift")],
                 str(ROOT / "script/tests/fixtures/ui/WallpaperLibrarySelectionProbe.swift"),
                 str(ROOT / "MyWallpaperX/Shared/UI/WallpaperGridScrollView.swift"),
                 str(ROOT / "MyWallpaperX/Core/Thumbnails/ThumbnailRequest.swift"), str(source), "-o", str(binary)],
                capture_output=True, text=True, timeout=120,
            )
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=25)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn("Steam actual mouse policy:", run.stdout)

    def test_navigation_clamps_rows_and_rejects_non_navigation_keys(self):
        harness = r'''
import Foundation

@main struct Harness {
    static func main() {
        func destination(_ key: UInt16, _ current: Int?, count: Int = 10, columns: Int = 3) -> Int? {
            SteamWorkshopGridKeyboardNavigation.destinationIndex(
                keyCode: key,
                currentIndex: current,
                itemCount: count,
                columnCount: columns
            )
        }

        precondition(destination(124, nil) == 1)
        precondition(destination(123, 0) == nil)
        precondition(destination(124, 0) == 1)
        precondition(destination(126, 5) == 2)
        precondition(destination(125, 5) == 8)
        precondition(destination(125, 8) == 9)
        precondition(destination(125, 9) == nil)
        precondition(destination(12, 5) == nil)
        precondition(destination(124, 0, count: 0) == nil)
        print("Steam grid keyboard navigation: arrows and bounds PASS")
    }
}
'''
        with tempfile.TemporaryDirectory(prefix="mwx-steam-keyboard-") as directory:
            root = pathlib.Path(directory)
            source = root / "Harness.swift"
            source.write_text(harness)
            binary = root / "keyboard"
            subprocess.run(
                ["xcrun", "swiftc", "-parse-as-library", str(KEYBOARD), str(source), "-o", str(binary)],
                check=True,
                timeout=120,
            )
            subprocess.run([str(binary)], check=True, timeout=15)

if __name__ == "__main__":
    unittest.main()
