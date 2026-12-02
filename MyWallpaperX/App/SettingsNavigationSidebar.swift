import AppKit

final class SettingsNavigationSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onCategory: ((AppSettingsSection) -> Void)?
    private let categories = AppSettingsSection.allCases
    private let table = NSTableView()

    override func loadView() {
        view = NSView()

        table.style = .sourceList
        table.headerView = nil
        table.rowHeight = 32
        table.intercellSpacing.height = 0
        table.allowsEmptySelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: .init("SettingsCategory"))
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self

        let scroll = NSScrollView()
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    func select(_ category: AppSettingsSection) {
        loadViewIfNeeded()
        if let row = categories.firstIndex(of: category), row != table.selectedRow {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { categories.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let index = table.selectedRow
        if categories.indices.contains(index) { onCategory?(categories[index]) }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let category = categories[row]
        let cell = NSTableCellView()
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: category.symbolName, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 15, weight: .medium)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        let title = NSTextField(labelWithString: category.sidebarTitle)
        title.lineBreakMode = .byTruncatingTail
        cell.toolTip = category.title
        cell.imageView = icon
        cell.textField = title
        let content = NSStackView(views: [icon, title])
        content.alignment = .centerY
        content.spacing = 4
        content.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(content)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            content.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
}
