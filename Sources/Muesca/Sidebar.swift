import AppKit
import MuescaCore

final class SidebarView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    enum Row: Equatable {
        case title(String)
        case source(Source, name: String, count: Int, offline: Bool)
        case add
    }

    var onPick: (Source) -> Void = { _ in }
    var onAdd: () -> Void = {}
    var onRemove: (String) -> Void = { _ in }
    var onRescan: (String) -> Void = { _ in }
    var onRenameTag: (String) -> Void = { _ in }
    var onRemoveTag: (String) -> Void = { _ in }

    private var rows: [Row] = []
    private var picked = Source.all
    private var isUpdating = false
    let table = StripTable()

    override init(frame: NSRect) {
        super.init(frame: frame)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row")))
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.allowsTypeSelect = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu

        let scroll = ClearScrollView(table)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 12), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        Theme.panel.setFill()
        bounds.fill()
        Theme.line.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }

    /// Returns the source that ends up picked: a tag or folder can disappear while it is selected.
    func show(_ new: [Row], picked wanted: Source) -> Source {
        picked = new.contains { if case .source(wanted, _, _, _) = $0 { return true } else { return false } } ? wanted : .all
        guard new != rows else { return picked }
        isUpdating = true
        rows = new
        table.reloadData()
        if let row = rows.firstIndex(where: { source($0) == picked }) { table.selectRowIndexes([row], byExtendingSelection: false) }
        isUpdating = false
        return picked
    }

    private func source(_ row: Row) -> Source? {
        if case .source(let source, _, _, _) = row { return source } else { return nil }
    }

    @objc private func clicked() {
        guard rows.indices.contains(table.clickedRow) else { return }
        if rows[table.clickedRow] == .add { onAdd() }
        // Clicking again on the one already picked refreshes it: sounds tagged meanwhile may no longer belong there.
        if let source = source(rows[table.clickedRow]), source == picked { onPick(source) }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard rows.indices.contains(table.clickedRow) else { return }
        let entries: [(String, Selector)], value: String
        switch source(rows[table.clickedRow]) {
        case .folder(let path):
            entries = [("Show in Finder", #selector(reveal(_:))), ("Scan Again", #selector(rescan(_:))), ("Remove from Muesca", #selector(removeFolder(_:)))]
            value = path
        case .tag(let tag):
            entries = [("Rename Tag…", #selector(renameTag(_:))), ("Remove Tag from All Sounds…", #selector(removeTag(_:)))]
            value = tag
        default: return
        }
        for (title, action) in entries {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = value
            menu.addItem(item)
        }
    }

    @objc private func reveal(_ item: NSMenuItem) {
        if let path = item.representedObject as? String { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    }

    @objc private func rescan(_ item: NSMenuItem) { if let path = item.representedObject as? String { onRescan(path) } }
    @objc private func removeFolder(_ item: NSMenuItem) { if let path = item.representedObject as? String { onRemove(path) } }
    @objc private func renameTag(_ item: NSMenuItem) { if let tag = item.representedObject as? String { onRenameTag(tag) } }
    @objc private func removeTag(_ item: NSMenuItem) { if let tag = item.representedObject as? String { onRemoveTag(tag) } }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] { case .title: 38; case .source: 28; case .add: 38 }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { source(rows[row]) != nil }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("SidebarRow")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? SidebarRowView ?? SidebarRowView()
        view.identifier = id
        view.show(rows[row], isPicked: source(rows[row]) == picked)
        return view
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating, rows.indices.contains(table.selectedRow), let source = source(rows[table.selectedRow]) else { return }
        picked = source
        table.enumerateAvailableRowViews { _, row in
            (self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarRowView)?.show(self.rows[row], isPicked: self.source(self.rows[row]) == source)
        }
        onPick(source)
    }
}

final class SidebarRowView: NSTableCellView {
    private var row = SidebarView.Row.add
    private var isPicked = false

    override var isFlipped: Bool { true }

    func show(_ row: SidebarView.Row, isPicked: Bool) {
        self.row = row
        self.isPicked = isPicked
        needsDisplay = true
        switch row {
        case .title(let text): toolTip = nil; setAccessibilityLabel(text)
        case .add: toolTip = "Or drop folders anywhere on the window"; setAccessibilityLabel("Add folder")
        case .source(let source, let name, let count, let offline):
            if case .folder(let path) = source { toolTip = offline ? path + "\nNot connected" : path } else { toolTip = nil }
            setAccessibilityLabel("\(name), \(count) sounds" + (offline ? ", not connected" : ""))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        switch row {
        case .title(let text):
            Theme.draw(text, in: NSRect(x: 8, y: 12, width: bounds.width - 16, height: 24), font: Theme.font(14, .semibold), color: Theme.ink)
        case .add:
            let shape = Theme.slab(NSRect(x: 8.5, y: 4.5, width: bounds.width - 17, height: 29), radius: 8)
            shape.setLineDash([4, 3], count: 2, phase: 0)
            Theme.dim.setStroke()
            shape.stroke()
            Theme.draw("Add folder", in: NSRect(x: 8, y: 4, width: bounds.width - 16, height: 30), font: Theme.font(14), color: Theme.ink, align: .center)
        case .source(_, let name, let count, let offline):
            if isPicked { Theme.ink.setFill(); Theme.slab(bounds, radius: 8).fill() }
            let color = isPicked ? Theme.onInk : offline ? Theme.dim : Theme.ink
            let number = offline ? "offline" : count.formatted()
            let width = ceil((number as NSString).size(withAttributes: [.font: Theme.font(14)]).width) + 2
            Theme.draw(name, in: NSRect(x: 8, y: 0, width: bounds.width - width - 24, height: bounds.height), font: Theme.font(14), color: color)
            Theme.draw(number, in: NSRect(x: bounds.width - width - 8, y: 0, width: width, height: bounds.height), font: Theme.font(14), color: color, align: .right)
        }
    }
}
