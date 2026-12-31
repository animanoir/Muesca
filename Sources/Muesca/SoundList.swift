import AppKit
import MuescaCore

final class StripTable: NSTableView {
    var onSpace: () -> Void = {}
    var onReturn: () -> Void = {}
    var onEscape: () -> Void = {}
    var onEdit: () -> Void = {}
    var onTag: () -> Void = {}
    var onDelete: () -> Void = {}
    var onCopy: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49: onSpace()
        case 36, 76: onReturn()
        case 53: onEscape()
        // Holding it down must not empty the library.
        case 51 where event.modifierFlags.contains(.command): if !event.isARepeat { onDelete() }
        case _ where event.charactersIgnoringModifiers == "e" && !event.modifierFlags.contains(.command): onEdit()
        case _ where event.charactersIgnoringModifiers == "t" && !event.modifierFlags.contains(.command): onTag()
        default: super.keyDown(with: event)
        }
    }

    /// With the window floating over Live, one click plays and one drag carries the sound.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc func copy(_ sender: Any?) { onCopy() }
}

/// The strips. A row is a sound, its length is the duration, and dragging it out hands over the file itself.
final class SoundListView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    var sound: (String) -> Sound? = { _ in nil }
    var peaks: (String) -> [UInt8] = { _ in [] }
    /// The user moved to this one sound, or to none or several.
    var onOpen: (String?) -> Void = { _ in }
    /// Any change in what is selected, one or many.
    var onSelect: () -> Void = {}
    var onSeek: (Double) -> Void = { _ in }
    var onReveal: ([String]) -> Void = { _ in }
    var onDelete: ([String]) -> Void = { _ in }
    /// Dropped on another application.
    var onCarry: ([String]) -> Void = { _ in }
    /// These sounds are on screen and their waveform has not been read, most wanted first.
    var onNeed: ([String]) -> Void = { _ in }

    private(set) var paths: [String] = []
    var openPath: String? { openRow.map { paths[$0] } }
    /// Kept as a number: looking a path up among tens of thousands on every frame is not free.
    private var openRow: Int?
    let table = StripTable()
    private var willAsk = false
    private let ruler = RulerView()
    private var sort: SlabButton!
    private var order = Order.modified
    private var isUpdating = false
    private var selectedByThisClick = false
    private var carried: [String] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("strip"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.allowsMultipleSelection = true
        table.allowsTypeSelect = false
        table.verticalMotionCanBeginDrag = true
        // `forLocal: false` is what lets Live, Max and Finder accept the drop.
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.onCopy = { [weak self] in self?.copySelection() }
        table.onDelete = { [weak self] in if let self { self.onDelete(self.selectedPaths) } }
        table.menu = NSMenu()
        table.menu?.delegate = self

        let scroll = ClearScrollView(table)
        sort = SlabButton("", target: self, action: #selector(sortPressed))
        sort.opensMenu = true
        sort.toolTip = "Sort the list"
        for view in [ruler, sort, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            ruler.topAnchor.constraint(equalTo: topAnchor), ruler.heightAnchor.constraint(equalToConstant: 30),
            ruler.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), ruler.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            sort.leadingAnchor.constraint(equalTo: ruler.leadingAnchor), sort.topAnchor.constraint(equalTo: ruler.topAnchor, constant: 2), sort.heightAnchor.constraint(equalToConstant: 25),
            scroll.topAnchor.constraint(equalTo: ruler.bottomAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(askForWaves), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var selectedPaths: [String] { table.selectedRowIndexes.compactMap { paths.indices.contains($0) ? paths[$0] : nil } }

    func focus() {
        window?.makeFirstResponder(table)
        if table.selectedRow < 0, !paths.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    func show(order: Order, isReversed: Bool) {
        self.order = order
        sort.title = order.phrase(isReversed: isReversed)
        sort.setAccessibilityLabel("Sort: " + sort.title)
        sort.invalidateIntrinsicContentSize()
        sort.needsDisplay = true
        redrawVisible()
    }

    @objc private func sortPressed() {
        let menu = NSMenu()
        Order.menuItems().forEach(menu.addItem)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sort.bounds.maxY + 4), in: sort)
    }

    /// Replaces the rows and keeps the selection, without playing anything.
    func show(_ new: [String]) {
        guard new != paths else { redrawVisible(); return askForWaves() }
        let selected = selectedPaths
        var rows = IndexSet()
        if selected.count == 1 {
            if let row = new.firstIndex(of: selected[0]) { rows.insert(row) }
        } else if !selected.isEmpty {
            let keep = Set(selected)
            for row in new.indices where keep.contains(new[row]) { rows.insert(row) }
        }
        isUpdating = true
        paths = new
        openRow = rows.count == 1 ? rows.first : nil
        table.reloadData()
        table.selectRowIndexes(rows, byExtendingSelection: false)
        isUpdating = false
        askForWaves()
    }

    /// These rows go away. When nothing selected is left, the next sound takes its place, as if the down arrow had been pressed.
    func remove(_ gone: Set<String>) {
        let selected = selectedPaths, first = table.selectedRowIndexes.first
        let place = first.map { paths[..<$0].reduce(0) { $0 + (gone.contains($1) ? 0 : 1) } }
        show(paths.filter { !gone.contains($0) })
        if let place, !paths.isEmpty, selected.allSatisfy(gone.contains) {
            table.selectRowIndexes([min(place, paths.count - 1)], byExtendingSelection: false)
        } else {
            onSelect()
        }
    }

    func revealOpen() { if let openRow { table.scrollRowToVisible(openRow) } }

    /// Selects these sounds and shows the first, without playing them. False when none is in the list.
    func select(_ wanted: [String]) -> Bool {
        let keep = Set(wanted), rows = IndexSet(paths.indices.filter { keep.contains(paths[$0]) })
        guard let first = rows.first else { return false }
        isUpdating = true
        openRow = rows.count == 1 ? first : nil
        table.selectRowIndexes(rows, byExtendingSelection: false)
        isUpdating = false
        table.noteHeightOfRows(withIndexesChanged: IndexSet(paths.indices))
        table.scrollRowToVisible(first)
        redrawVisible()
        askForWaves()
        return true
    }

    /// The same sounds with other names: rows, selection and waveforms stay.
    func follow(_ names: [String: String]) {
        for (i, path) in paths.enumerated() { if let new = names[path] { paths[i] = new } }
        redrawVisible()
    }

    /// To the next or previous sound, as the arrow keys do.
    func step(_ delta: Int) {
        guard !paths.isEmpty else { return }
        let from = (delta > 0 ? table.selectedRowIndexes.last : table.selectedRowIndexes.first) ?? -1
        table.selectRowIndexes([max(0, min(paths.count - 1, from + delta))], byExtendingSelection: false)
    }

    func redraw(_ changed: Set<String>) {
        eachVisible { row, view in if changed.contains(paths[row]) { configure(view, row) } }
    }

    /// Moves the playhead of the open strip, if that is the sound playing. nil hides it.
    func showProgress(_ fraction: Double?, of path: String?) {
        guard let openRow else { return }
        (table.view(atColumn: 0, row: openRow, makeIfNecessary: false) as? StripView)?.showProgress(paths[openRow] == path ? fraction : nil)
    }

    /// Asks once for a burst of scrolling.
    @objc private func askForWaves() {
        guard !willAsk else { return }
        willAsk = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            self.willAsk = false
            let range = self.table.rows(in: self.table.visibleRect)
            var rows = Array(range.location..<(range.location + range.length)).filter(self.paths.indices.contains)
            if let open = self.openRow { rows.removeAll { $0 == open }; rows.insert(open, at: 0) }
            let missing = rows.map { self.paths[$0] }.filter { self.sound($0).map { $0.info == nil } ?? false }
            if !missing.isEmpty { self.onNeed(missing) }
        }
    }

    private func redrawVisible() { eachVisible { row, view in configure(view, row) } }

    private func eachVisible(_ body: (Int, StripView) -> Void) {
        let range = table.rows(in: table.visibleRect)
        for row in range.location..<(range.location + range.length) where paths.indices.contains(row) {
            if let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? StripView { body(row, view) }
        }
    }

    private func configure(_ view: StripView, _ row: Int) {
        let path = paths[row]
        let sound = sound(path), isOpen = row == openRow
        view.show(sound, peaks(path), isOpen ? .open : table.isRowSelected(row) ? .marked : .plain, date: isOpen ? sound.flatMap(date) : nil)
    }

    /// Only when that is what the list is sorted by.
    private func date(_ sound: Sound) -> String? {
        let (word, seconds) = order == .created ? ("created", sound.created) : ("modified", sound.modified)
        guard order == .created || order == .modified, seconds > 0 else { return nil }
        return word + " " + Date(timeIntervalSince1970: seconds).formatted(date: .abbreviated, time: .shortened)
    }

    private func copySelection() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(selectedPaths.map { NSURL(fileURLWithPath: $0) })
    }

    @objc private func clicked() {
        defer { selectedByThisClick = false }
        let row = table.clickedRow
        guard !selectedByThisClick, row >= 0, row == openRow, let event = NSApp.currentEvent,
              let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? StripView,
              let fraction = view.fraction(at: view.convert(event.locationInWindow, from: nil)) else { return }
        onSeek(fraction)
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard paths.indices.contains(row) else { return }
        // As in Finder: on the selection it is about all of it, anywhere else only about that row.
        let targets = table.isRowSelected(row) ? selectedPaths : [paths[row]]
        let delete = NSMenuItem(title: targets.count == 1 ? "Delete File" : "Delete \(targets.count.formatted()) Files", action: #selector(deletePressed(_:)), keyEquivalent: "\u{8}")
        for item in [NSMenuItem(title: "Show in Finder", action: #selector(revealPressed(_:)), keyEquivalent: ""), .separator(), delete] {
            item.target = self
            item.representedObject = targets
            menu.addItem(item)
        }
    }

    @objc private func revealPressed(_ item: NSMenuItem) { onReveal(item.representedObject as? [String] ?? []) }
    @objc private func deletePressed(_ item: NSMenuItem) { onDelete(item.representedObject as? [String] ?? []) }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { paths.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { row == openRow ? 160 : 50 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("StripView")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? StripView ?? StripView()
        view.identifier = id
        configure(view, row)
        return view
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        NSURL(fileURLWithPath: paths[row])
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        carried = rowIndexes.map { paths[$0] }
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if !operation.isEmpty { onCarry(carried) }
        carried = []
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating else { return }
        selectedByThisClick = NSApp.currentEvent?.type == .leftMouseDown
        let old = openRow
        openRow = table.numberOfSelectedRows == 1 ? table.selectedRow : nil
        if old != openRow {
            let resized = IndexSet([old, openRow].compactMap { $0 })
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                table.noteHeightOfRows(withIndexesChanged: resized)
            }
        }
        redrawVisible()
        if let openRow { table.scrollRowToVisible(openRow) }
        if old != openRow { onOpen(openPath) }
        onSelect()
        askForWaves()
    }
}

final class StripView: NSTableCellView {
    enum Look { case plain, marked, open }
    static let nameWidth: CGFloat = 200, tagWidth: CGFloat = 160

    private var sound: Sound?
    private var peaks: [UInt8] = []
    private var look = Look.plain
    private var date: String?
    private let head = FillView(Theme.accent)

    override init(frame: NSRect) {
        super.init(frame: frame)
        layerContentsRedrawPolicy = .duringViewResize
        head.translatesAutoresizingMaskIntoConstraints = true
        head.isHidden = true
        addSubview(head)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    func show(_ sound: Sound?, _ peaks: [UInt8], _ look: Look, date: String?) {
        if look != .open || sound?.path != self.sound?.path { head.isHidden = true }
        self.sound = sound
        self.peaks = peaks
        self.look = look
        self.date = date
        needsDisplay = true
        setAccessibilityLabel(sound.map { ([$0.name.base] + $0.tags).joined(separator: ", ") })
    }

    private var openWave: NSRect { NSRect(x: 12, y: 44, width: max(1, bounds.width - 24), height: bounds.height - 54) }

    private var strip: NSRect {
        let room = max(40, bounds.width - StripView.nameWidth - StripView.tagWidth)
        return NSRect(x: StripView.nameWidth, y: 5, width: max(24, room * StripScale.fraction(sound?.info?.duration ?? 0)), height: bounds.height - 10)
    }

    func fraction(at point: NSPoint) -> Double? {
        look == .open && openWave.contains(point) ? (point.x - openWave.minX) / openWave.width : nil
    }

    func showProgress(_ fraction: Double?) {
        guard look == .open, let fraction else { head.isHidden = true; return }
        head.frame = NSRect(x: openWave.minX + openWave.width * fraction - 1, y: openWave.minY, width: 2, height: openWave.height)
        head.isHidden = false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let sound else { return }
        if look == .open { drawOpen(sound) } else { drawClosed(sound) }
        Theme.line.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    private func drawClosed(_ sound: Sound) {
        if look == .marked { Theme.marked.setFill(); bounds.fill() }
        Theme.draw(sound.name.base, in: NSRect(x: 6, y: 0, width: StripView.nameWidth - 16, height: bounds.height), font: Theme.font(14, .medium), color: Theme.ink)
        Theme.draw(sound.tags.joined(separator: ", "), in: NSRect(x: bounds.width - StripView.tagWidth + 12, y: 0, width: StripView.tagWidth - 16, height: bounds.height), font: Theme.font(14), color: Theme.ink)
        guard let info = sound.info, info.isReadable else {
            return Theme.draw(sound.info == nil ? "Reading…" : "Can't read this file", in: NSRect(x: StripView.nameWidth, y: 0, width: 240, height: bounds.height), font: Theme.font(14), color: Theme.dim)
        }
        Theme.strip.setFill()
        strip.fill()
        Theme.drawWave(peaks, in: strip, color: Theme.ink)
    }

    private func drawOpen(_ sound: Sound) {
        Theme.field.setFill()
        bounds.fill()
        Theme.ink.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        let title = Theme.font(16, .semibold)
        let width = min(bounds.width * 0.5, ceil((sound.name.base as NSString).size(withAttributes: [.font: title]).width) + 4)
        Theme.draw(sound.name.base, in: NSRect(x: 12, y: 8, width: width, height: 28), font: title, color: Theme.ink)
        var facts = [sound.name.ext.uppercased()]
        if let info = sound.info, info.isReadable {
            facts = [formatDuration(info.duration), sound.name.ext.uppercased() + String(format: " %g kHz", info.sampleRate / 1000), info.channels == 1 ? "mono" : info.channels == 2 ? "stereo" : "\(info.channels) channels"]
        } else if sound.info != nil {
            facts.append("can't read this file")
        }
        facts += sound.tags + [date].compactMap { $0 }
        Theme.draw(facts.joined(separator: " · "), in: NSRect(x: 24 + width, y: 8, width: bounds.width - width - 36, height: 28), font: Theme.font(14), color: Theme.dim)
        Theme.paper.setFill()
        openWave.fill()
        guard sound.info != nil else { return Theme.draw("Reading…", in: openWave, font: Theme.font(14), color: Theme.dim, align: .center) }
        Theme.drawWave(peaks, in: openWave, color: Theme.ink)
    }

    /// While dragging, show the strip that is being carried instead of nothing.
    override var draggingImageComponents: [NSDraggingImageComponent] {
        let area = look == .open ? openWave : strip
        guard area.width >= 1, let image = bitmapImageRepForCachingDisplay(in: area) else { return super.draggingImageComponents }
        cacheDisplay(in: area, to: image)
        let picture = NSImage(size: area.size)
        picture.addRepresentation(image)
        let part = NSDraggingImageComponent(key: .icon)
        part.contents = picture
        part.frame = area
        return [part]
    }
}

/// The scale of the closed strips.
final class RulerView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let room = max(40, bounds.width - StripView.nameWidth - StripView.tagWidth)
        for tick in StripScale.ticks {
            let x = StripView.nameWidth + room * StripScale.fraction(tick.seconds)
            Theme.line.setFill()
            NSRect(x: x, y: 22, width: 1, height: 8).fill()
            Theme.draw(tick.label, in: NSRect(x: x + 4, y: 6, width: 60, height: 20), font: Theme.font(12), color: Theme.dim)
        }
    }
    override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); needsDisplay = true }
}
