import AppKit
import MuescaCore

/// The panel to cut parts out of a sound with the mouse. Nothing is written until one of the save buttons.
final class EditorView: NSView {
    static let height: CGFloat = 306

    var onChange: (Cuts) -> Void = { _ in }
    var onPlay: ([Cuts.Part]?) -> Void = { _ in } // nil: the original
    var onSave: ([[Cuts.Part]]) -> Void = { _ in }
    var onReplace: ([Cuts.Part]) -> Void = { _ in }
    var onDone: () -> Void = {}

    private(set) var path: String?
    let wave = CutWave()
    private let result = ResultWave()
    private let name = NSTextField(labelWithString: "")
    private let length = NSTextField(labelWithString: "")
    private let note = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "Drag to select. Drag an edge to adjust it. Click a grey part to bring it back.")
    private let playOriginal = SlabButton("Play original", target: nil, action: #selector(originalPressed))
    private let playResult = SlabButton("Play result", target: nil, action: #selector(resultPressed))
    private let undoButton = SlabButton("Undo", target: nil, action: #selector(undoPressed))
    private let done = SlabButton("Done", target: nil, action: #selector(donePressed))
    private let remove = SlabButton("Remove ⌫", target: nil, action: #selector(removePressed))
    private let keep = SlabButton("Keep only this", target: nil, action: #selector(keepPressed))
    private let listen = SlabButton("Listen", target: nil, action: #selector(listenPressed))
    private let selected = NSTextField(labelWithString: "")
    private let choice = NSStackView()
    private var choiceLeft: NSLayoutConstraint!
    private let zoomOut = SlabButton("Zoom out", target: nil, action: #selector(zoomOutPressed))
    private let zoomIn = SlabButton("Zoom in", target: nil, action: #selector(zoomInPressed))
    private let fit = SlabButton("Fit", target: nil, action: #selector(fitPressed))
    private let pieces = SlabButton("Save pieces", target: nil, action: #selector(piecesPressed))
    private let replace = SlabButton("Replace original", target: nil, action: #selector(replacePressed))
    private let save = SlabButton("Save as new", target: nil, action: #selector(savePressed))

    /// Unknown until the file has been looked at.
    var canReplace = false { didSet { showCuts() } }
    var isBusy = false { didSet { showCuts() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        for button in [playOriginal, playResult, undoButton, done, remove, keep, listen, zoomOut, zoomIn, fit, pieces, replace, save] { button.target = self }
        playResult.isPrimary = true
        remove.isPrimary = true
        save.isPrimary = true
        zoomOut.symbol = "minus"
        zoomIn.symbol = "plus"
        keep.toolTip = "Remove everything else (C)"
        listen.toolTip = "Listen to the selection (space)"
        pieces.toolTip = "Each part that is left becomes its own sound"
        name.font = Theme.font(16, .semibold)
        for label in [name, length, note, hint, selected] {
            if label !== name { label.font = Theme.font(14) }
            label.textColor = label === name || label === selected ? Theme.ink : Theme.dim
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        name.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
        selected.setContentCompressionResistancePriority(.required, for: .horizontal)

        wave.onSelect = { [weak self] in self?.showChoice() }
        wave.onCuts = { [weak self] in
            guard let self else { return }
            self.showCuts()
            self.showChoice()
            self.onChange(self.wave.cuts)
        }

        func row(_ views: [NSView]) -> NSStackView {
            let row = NSStackView(views: views)
            row.spacing = 8
            row.distribution = .fill
            return row
        }
        func gap() -> NSView {
            let view = NSView()
            view.setContentHuggingPriority(.init(1), for: .horizontal)
            return view
        }
        let top = row([name, length, gap(), playOriginal, playResult, undoButton, done])
        let bottom = row([zoomOut, zoomIn, fit, note, gap(), pieces, replace, save])
        [remove, keep, listen, selected].forEach(choice.addArrangedSubview)
        choice.spacing = 8
        for view in [top, wave, choice, hint, result, bottom] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        choiceLeft = choice.leadingAnchor.constraint(equalTo: wave.leadingAnchor)
        choiceLeft.priority = .init(400) // under 500, or the buttons would push the window wider instead of stopping at the edge
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor, constant: 12), top.heightAnchor.constraint(equalToConstant: 30),
            wave.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8), wave.heightAnchor.constraint(equalToConstant: 128),
            choice.topAnchor.constraint(equalTo: wave.bottomAnchor, constant: 6), choice.heightAnchor.constraint(equalToConstant: 30),
            choiceLeft, choice.leadingAnchor.constraint(greaterThanOrEqualTo: wave.leadingAnchor), choice.trailingAnchor.constraint(lessThanOrEqualTo: wave.trailingAnchor),
            hint.leadingAnchor.constraint(equalTo: wave.leadingAnchor), hint.centerYAnchor.constraint(equalTo: choice.centerYAnchor), hint.trailingAnchor.constraint(lessThanOrEqualTo: wave.trailingAnchor),
            result.topAnchor.constraint(equalTo: choice.bottomAnchor, constant: 6), result.heightAnchor.constraint(equalToConstant: 36),
            bottom.topAnchor.constraint(equalTo: result.bottomAnchor, constant: 8), bottom.heightAnchor.constraint(equalToConstant: 30),
            zoomOut.widthAnchor.constraint(equalToConstant: 34), zoomIn.widthAnchor.constraint(equalToConstant: 34),
        ])
        for view in [top, wave, result, bottom] as [NSView] {
            NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)])
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        Theme.field.setFill()
        bounds.fill()
        Theme.ink.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    func show(_ sound: Sound, cuts: Cuts, peaks: [UInt8]) {
        path = sound.path
        name.stringValue = sound.name.base
        note.textColor = Theme.dim
        note.stringValue = ""
        canReplace = false
        wave.show(cuts, peaks: peaks)
        showCuts()
        showChoice()
    }

    /// The same waveform with enough detail to zoom in.
    func sharpen(_ peaks: [UInt8]) {
        wave.peaks = peaks
        result.show(wave.cuts, peaks: peaks)
    }

    func close() { path = nil }
    func moved(to new: String) { path = new }

    func showProblem(_ text: String) {
        note.stringValue = text
        note.textColor = Theme.accent
    }

    func undo() { wave.undo() }
    var canUndo: Bool { wave.cuts.canUndo }
    var canSave: Bool { !isBusy && !wave.cuts.isEmpty && !wave.cuts.kept.isEmpty }

    private func showCuts() {
        let cuts = wave.cuts, count = cuts.kept.count
        length.stringValue = cuts.isEmpty ? formatDuration(cuts.duration) : "\(formatDuration(cuts.duration)) to \(formatDuration(cuts.length))"
        result.show(cuts, peaks: wave.peaks)
        undoButton.isEnabled = cuts.canUndo
        playResult.isEnabled = count > 0
        save.isEnabled = canSave
        replace.isEnabled = canSave && canReplace
        replace.toolTip = canReplace ? "The original goes to the Trash" : "This format can only be saved as a new sound"
        pieces.isEnabled = canSave && count > 1
        pieces.title = count > 1 ? "Save \(count) pieces" : "Save pieces"
        pieces.invalidateIntrinsicContentSize()
        pieces.needsDisplay = true
    }

    private func showChoice() {
        let part = wave.selection
        choice.isHidden = part == nil
        hint.isHidden = part != nil
        if let part {
            selected.stringValue = formatDuration(part.upperBound - part.lowerBound)
            choiceLeft.constant = max(0, wave.x(part.lowerBound))
        }
    }

    @objc private func originalPressed() { onPlay(nil) }
    @objc private func resultPressed() { onPlay(wave.cuts.kept) }
    @objc private func listenPressed() { if let part = wave.selection { onPlay([part]) } }
    @objc private func undoPressed() { undo() }
    @objc private func donePressed() { onDone() }
    @objc private func removePressed() { wave.removeSelection() }
    @objc private func keepPressed() { wave.keepSelection() }
    @objc private func zoomOutPressed() { wave.zoom(by: 2) }
    @objc private func zoomInPressed() { wave.zoom(by: 0.5) }
    @objc private func fitPressed() { wave.fit() }
    @objc private func savePressed() { if canSave { onSave([wave.cuts.kept]) } }
    @objc private func piecesPressed() { if canSave { onSave(wave.cuts.kept.map { [$0] }) } }
    @objc private func replacePressed() { if canSave, canReplace { onReplace(wave.cuts.kept) } }
}

/// The original sound. Removed parts stay visible, in grey.
final class CutWave: NSView {
    var onSelect: () -> Void = {}
    var onCuts: () -> Void = {}
    var onSeek: (Double) -> Void = { _ in }
    var onSpace: () -> Void = {}
    var onReturn: () -> Void = {}
    var onEscape: () -> Void = {}
    /// Up and down keep walking through the list.
    var onMove: (NSEvent) -> Void = { _ in }
    /// Moves an edge to the nearest place where a cut does not click.
    var snap: (Double) -> Double = { $0 }

    private(set) var cuts = Cuts(duration: 0)
    private(set) var selection: Cuts.Part? { didSet { if selection != oldValue { needsDisplay = true } } }
    var peaks: [UInt8] = [] { didSet { needsDisplay = true } }

    /// What is on screen, in seconds.
    private var from = 0.0
    private var to = 1.0
    private var drag: Drag?
    private let head = FillView(Theme.accent)

    private struct Drag {
        enum Target { case selection(anchor: Double), removed(Int, isStart: Bool) }
        var target: Target
        var start: NSPoint
        var isMoving = false
        /// A removed part while one of its edges is being dragged.
        var preview: Cuts.Part?
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        head.translatesAutoresizingMaskIntoConstraints = true
        head.isHidden = true
        addSubview(head)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Sound. Drag to select a part, then press Delete to remove it.")
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

    func show(_ cuts: Cuts, peaks: [UInt8]) {
        self.cuts = cuts
        self.peaks = peaks
        selection = nil
        drag = nil
        head.isHidden = true
        fit()
    }

    func x(_ time: Double) -> CGFloat { (time - from) / max(to - from, 0.000_001) * bounds.width }
    private func time(_ event: NSEvent) -> Double { max(0, min(cuts.duration, from + convert(event.locationInWindow, from: nil).x / max(1, bounds.width) * (to - from))) }

    /// nil hides the playhead.
    func showProgress(_ time: Double?) {
        guard let time, time >= from, time <= to else { head.isHidden = true; return }
        head.frame = NSRect(x: x(time) - 1, y: 0, width: 2, height: bounds.height)
        head.isHidden = false
    }

    // MARK: Editing

    func removeSelection() { if let selection { change { $0.remove(selection) } } }
    func keepSelection() { if let selection { change { $0.keepOnly(selection) } } }
    func undo() { change { $0.undo() } }

    private func change(_ edit: (inout Cuts) -> Void) {
        let before = cuts
        edit(&cuts)
        selection = nil
        needsDisplay = true
        if cuts != before { onCuts() } else { onSelect() }
    }

    // MARK: Zoom

    func fit() { look(at: 0, cuts.duration) }

    func zoom(by factor: Double, around point: Double? = nil) {
        let center = point ?? selection.map { ($0.lowerBound + $0.upperBound) / 2 } ?? (from + to) / 2
        let length = min(cuts.duration, max(0.02, (to - from) * factor))
        let share = to > from ? (center - from) / (to - from) : 0.5
        let start = point == nil ? center - length / 2 : center - length * share
        look(at: start, start + length)
    }

    private func look(at start: Double, _ end: Double) {
        let length = min(cuts.duration, end - start)
        from = max(0, min(cuts.duration - length, start))
        to = from + length
        head.isHidden = true
        needsDisplay = true
        onSelect() // the buttons follow the selection
    }

    override func magnify(with event: NSEvent) { zoom(by: 1 / max(0.2, 1 + event.magnification), around: time(event)) }

    /// Sideways moves along the sound. Up and down zoom, for those with a mouse.
    override func scrollWheel(with event: NSEvent) {
        let step = event.hasPreciseScrollingDeltas ? 1.0 : 12
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) || event.modifierFlags.contains(.shift) {
            let delta = event.scrollingDeltaX != 0 ? event.scrollingDeltaX : event.scrollingDeltaY
            let shift = -delta * step / max(1, bounds.width) * (to - from)
            look(at: from + shift, to + shift)
        } else if event.scrollingDeltaY != 0 {
            zoom(by: exp(-event.scrollingDeltaY * step * 0.006), around: time(event))
        }
    }

    // MARK: Mouse

    /// The edge under the pointer: first the selection's, then those of the removed parts.
    private func edge(at time: Double) -> Drag.Target? {
        let near = (to - from) / max(1, bounds.width) * 7
        if let selection {
            if abs(selection.lowerBound - time) < near { return .selection(anchor: selection.upperBound) }
            if abs(selection.upperBound - time) < near { return .selection(anchor: selection.lowerBound) }
        }
        for (i, part) in cuts.removed.enumerated() {
            if part.lowerBound > 0, abs(part.lowerBound - time) < near { return .removed(i, isStart: true) }
            if part.upperBound < cuts.duration, abs(part.upperBound - time) < near { return .removed(i, isStart: false) }
        }
        return nil
    }

    override func mouseMoved(with event: NSEvent) { (edge(at: time(event)) == nil ? NSCursor.iBeam : .resizeLeftRight).set() }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard cuts.duration > 0 else { return }
        let time = time(event)
        drag = Drag(target: edge(at: time) ?? .selection(anchor: time), start: event.locationInWindow)
    }

    override func mouseDragged(with event: NSEvent) {
        guard var drag else { return }
        if !drag.isMoving, abs(event.locationInWindow.x - drag.start.x) < 3 { return }
        drag.isMoving = true
        let time = time(event)
        switch drag.target {
        case .selection(let anchor):
            selection = min(anchor, time)...max(anchor, time)
            onSelect()
        case .removed(let i, let isStart):
            let part = cuts.removed[i]
            selection = nil
            drag.preview = isStart ? min(time, part.upperBound)...part.upperBound : part.lowerBound...max(time, part.lowerBound)
            needsDisplay = true
        }
        self.drag = drag
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        self.drag = nil
        switch drag.target {
        case .removed(let i, _):
            guard let part = drag.preview else { return }
            let low = part.lowerBound > 0 ? snap(part.lowerBound) : 0, high = part.upperBound < cuts.duration ? snap(part.upperBound) : cuts.duration
            // Dragged until it closes: the part is back.
            let isClosed = high - low < Cuts.shortest, old = cuts.removed[i].lowerBound
            change { cuts in
                if isClosed { cuts.restore(at: old) } else { cuts.change(i, to: low...high) }
            }
        case .selection where drag.isMoving:
            guard let part = selection else { return }
            let low = snap(part.lowerBound), high = snap(part.upperBound)
            selection = high - low >= Cuts.shortest ? low...high : nil
            onSelect()
        case .selection:
            let time = time(event)
            if cuts.removed.contains(where: { $0.contains(time) }) {
                change { $0.restore(at: time) }
            } else {
                selection = nil
                onSelect()
                onSeek(time)
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: removeSelection()
        case 49: onSpace()
        case 36, 76: onReturn()
        case 53: if selection != nil { selection = nil; onSelect() } else { onEscape() }
        case 125, 126: onMove(event)
        case _ where event.charactersIgnoringModifiers == "c": keepSelection()
        default: super.keyDown(with: event)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        Theme.paper.setFill()
        bounds.fill()
        var removed = cuts.removed
        if case .removed(let i, _)? = drag?.target, let preview = drag?.preview { removed[i] = preview }
        for part in removed {
            Theme.gone.setFill()
            NSRect(x: x(part.lowerBound), y: 0, width: x(part.upperBound) - x(part.lowerBound), height: bounds.height).fill()
        }
        if let selection {
            Theme.marked.setFill()
            NSRect(x: x(selection.lowerBound), y: 0, width: x(selection.upperBound) - x(selection.lowerBound), height: bounds.height).fill()
        }
        drawWave(removed)
        Theme.dim.setFill()
        for part in removed { for edge in [part.lowerBound, part.upperBound] where edge > 0 && edge < cuts.duration { NSRect(x: x(edge) - 0.5, y: 0, width: 1, height: bounds.height).fill() } }
        if let selection {
            Theme.accent.setFill()
            for edge in [selection.lowerBound, selection.upperBound] {
                NSRect(x: x(edge) - 1, y: 0, width: 2, height: bounds.height).fill()
                NSRect(x: x(edge) - 4, y: 0, width: 8, height: 10).fill() // something to grab
            }
        }
        (window?.firstResponder === self ? Theme.ink : Theme.line).setFill()
        bounds.frame()
    }

    private func drawWave(_ removed: [Cuts.Part]) {
        guard !peaks.isEmpty, cuts.duration > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        let bars = max(1, Int(bounds.width)), half = bounds.height / 2 - 3
        let first = from / cuts.duration * Double(peaks.count), step = (to - from) / cuts.duration * Double(peaks.count) / Double(bars)
        var kept: [CGRect] = [], gone: [CGRect] = []
        kept.reserveCapacity(bars)
        var next = 0
        for i in 0..<bars {
            let low = max(0, min(peaks.count - 1, Int(first + Double(i) * step))), high = max(low + 1, min(peaks.count, Int(first + Double(i + 1) * step)))
            let reach = max(0.5, CGFloat(peaks[low..<high].max() ?? 0) / 255 * half)
            let bar = CGRect(x: CGFloat(i), y: bounds.midY - reach, width: 1, height: reach * 2)
            let time = from + (Double(i) + 0.5) / Double(bars) * (to - from)
            while next < removed.count, removed[next].upperBound < time { next += 1 }
            if next < removed.count, removed[next].contains(time) { gone.append(bar) } else { kept.append(bar) }
        }
        context.setFillColor(Theme.faded.cgColor)
        context.fill(gone)
        context.setFillColor(Theme.ink.cgColor)
        context.fill(kept)
    }
}

/// What will be saved, at the scale of the original, so what has gone is plain to see.
final class ResultWave: NSView {
    private var cuts = Cuts(duration: 0)
    private var peaks: [UInt8] = []

    override var isFlipped: Bool { true }

    func show(_ cuts: Cuts, peaks: [UInt8]) {
        self.cuts = cuts
        self.peaks = peaks
        needsDisplay = true
        setAccessibilityLabel("Result, \(formatDuration(cuts.length))")
    }

    override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        guard cuts.duration > 0 else { return }
        let scale = bounds.width / cuts.duration
        Theme.ink.setFill()
        NSRect(x: 0, y: 0, width: cuts.length * scale, height: bounds.height).fill()
        var x = 0.0
        for (i, part) in cuts.kept.enumerated() {
            let width = (part.upperBound - part.lowerBound) * scale
            let low = max(0, Int(part.lowerBound / cuts.duration * Double(peaks.count))), high = min(peaks.count, Int(part.upperBound / cuts.duration * Double(peaks.count)))
            if high > low { Theme.drawWave(Array(peaks[low..<high]), in: NSRect(x: x, y: 0, width: width, height: bounds.height), color: Theme.onInk) }
            if i > 0 { Theme.accent.setFill(); NSRect(x: x - 1, y: 0, width: 2, height: bounds.height).fill() }
            x += width
        }
    }
}
