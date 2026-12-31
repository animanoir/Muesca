import AppKit
import MuescaCore

final class StripTable: NSTableView {
    var onSpace: () -> Void = {}
    var onCopy: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { onSpace() } else { super.keyDown(with: event) }
    }

    @objc func copy(_ sender: Any?) { onCopy() }
}

/// The strips. A row is a sound, its length is the duration, and dragging it out hands over the file itself.
final class SoundListView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var sound: (String) -> Sound? = { _ in nil }
    /// The user moved to this one sound, or to none or several.
    var onOpen: (String?) -> Void = { _ in }
    var onSpace: () -> Void = {} { didSet { table.onSpace = onSpace } }
    var onSeek: (Double) -> Void = { _ in }
    var onHelpAdd: () -> Void = {}

    private(set) var paths: [String] = []
    private(set) var openPath: String?
    private let table = StripTable()
    private let ruler = RulerView()
    private var isUpdating = false
    private var selectedByThisClick = false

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

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        for view in [ruler, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            ruler.topAnchor.constraint(equalTo: topAnchor), ruler.heightAnchor.constraint(equalToConstant: 30),
            ruler.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), ruler.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: ruler.bottomAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var selectedPaths: [String] { table.selectedRowIndexes.compactMap { paths.indices.contains($0) ? paths[$0] : nil } }

    func focus() {
        window?.makeFirstResponder(table)
        if table.selectedRow < 0, !paths.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    /// Replaces the rows and keeps the selection, without playing anything.
    func show(_ new: [String]) {
        guard new != paths else { return redrawVisible() }
        let keep = Set(selectedPaths)
        isUpdating = true
        paths = new
        let rows = IndexSet(new.indices.filter { keep.contains(new[$0]) })
        openPath = rows.count == 1 ? new[rows.first!] : nil
        table.reloadData()
        table.selectRowIndexes(rows, byExtendingSelection: false)
        isUpdating = false
    }

    func redraw(_ changed: Set<String>) {
        eachVisible { row, view in if changed.contains(paths[row]) { configure(view, row) } }
    }

    /// nil hides the playhead.
    func showProgress(_ fraction: Double?) {
        guard let openPath, let row = paths.firstIndex(of: openPath) else { return }
        (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? StripView)?.showProgress(fraction)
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
        view.show(sound(path), path == openPath ? .open : table.isRowSelected(row) ? .marked : .plain)
    }

    private func copySelection() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(selectedPaths.map { NSURL(fileURLWithPath: $0) })
    }

    @objc private func clicked() {
        defer { selectedByThisClick = false }
        let row = table.clickedRow
        guard !selectedByThisClick, paths.indices.contains(row), paths[row] == openPath, let event = NSApp.currentEvent,
              let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? StripView,
              let fraction = view.fraction(at: view.convert(event.locationInWindow, from: nil)) else { return }
        onSeek(fraction)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { paths.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { paths[row] == openPath ? 160 : 50 }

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

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating else { return }
        selectedByThisClick = NSApp.currentEvent?.type == .leftMouseDown
        let old = openPath
        openPath = table.numberOfSelectedRows == 1 ? paths[table.selectedRow] : nil
        if old != openPath {
            let resized = IndexSet([old, openPath].compactMap { $0 }.compactMap(paths.firstIndex(of:)))
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                table.noteHeightOfRows(withIndexesChanged: resized)
            }
        }
        redrawVisible()
        if openPath != nil { table.scrollRowToVisible(table.selectedRow) }
        if old != openPath { onOpen(openPath) }
    }
}

final class StripView: NSTableCellView {
    enum Look { case plain, marked, open }
    static let nameWidth: CGFloat = 200, tagWidth: CGFloat = 160

    private var sound: Sound?
    private var look = Look.plain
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

    func show(_ sound: Sound?, _ look: Look) {
        if look != .open || sound?.path != self.sound?.path { head.isHidden = true }
        self.sound = sound
        self.look = look
        needsDisplay = true
        setAccessibilityLabel(sound.map { ([$0.name.base] + $0.name.tags).joined(separator: ", ") })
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
        Theme.draw(sound.name.tags.joined(separator: ", "), in: NSRect(x: bounds.width - StripView.tagWidth + 12, y: 0, width: StripView.tagWidth - 16, height: bounds.height), font: Theme.font(14), color: Theme.ink)
        guard let info = sound.info else { return }
        guard info.isReadable else {
            return Theme.draw("Can't read this file", in: NSRect(x: StripView.nameWidth, y: 0, width: 240, height: bounds.height), font: Theme.font(14), color: Theme.dim)
        }
        Theme.strip.setFill()
        strip.fill()
        drawWave(info.peaks, in: strip)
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
        facts += sound.name.tags
        Theme.draw(facts.joined(separator: " · "), in: NSRect(x: 24 + width, y: 8, width: bounds.width - width - 36, height: 28), font: Theme.font(14), color: Theme.dim)
        NSColor.white.setFill()
        openWave.fill()
        drawWave(sound.info?.peaks ?? [], in: openWave)
    }

    /// One bar per point, each the loudest of the peaks it covers.
    private func drawWave(_ peaks: [UInt8], in rect: NSRect) {
        guard !peaks.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        let bars = max(1, Int(rect.width)), half = rect.height / 2 - 2
        var rects: [CGRect] = []
        rects.reserveCapacity(bars)
        for i in 0..<bars {
            let from = i * peaks.count / bars, to = max(from + 1, (i + 1) * peaks.count / bars)
            let reach = max(0.5, CGFloat(peaks[from..<to].max() ?? 0) / 255 * half)
            rects.append(CGRect(x: rect.minX + CGFloat(i), y: rect.midY - reach, width: 1, height: reach * 2))
        }
        context.setFillColor(Theme.ink.cgColor)
        context.fill(rects)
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
