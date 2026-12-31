import AppKit
import MuescaCore

/// Where tags are written: a field for them, separated by commas, what the file will be called, and the tags in use one click away.
final class TagBar: NSView, NSTextFieldDelegate {
    static let height: CGFloat = 84

    /// `renamesUsed`: also the files that a Live Set or a patch uses.
    var onSave: ([TagEdit.Item], _ renamesUsed: Bool) -> Void = { _, _ in }
    /// Up or down to another sound, with the keyboard still here.
    var onStep: (Int) -> Void = { _ in }
    var onDone: () -> Void = {}

    private var edit = TagEdit([])
    /// The files that keep their name, and the documents that use them.
    private var users: [String: [String]] = [:]
    private var pool: [String] = []
    private var counts: [String: Int] = [:]
    private var problem: String?
    private var isTyping = false
    private var isCancelled = false

    private let label = NSTextField(labelWithString: "Tags")
    private let box = TagBox()
    private let field = TagField()
    private let preview = NSTextField(labelWithString: "")
    private let renameButton = SlabButton("Rename file", target: nil, action: #selector(renamePressed))
    /// The button takes room only when it is there.
    private var beforeButton: NSLayoutConstraint!
    private let chips = ChipRow()
    private let hint = NSTextField(labelWithString: "The tags you use will show up here, one click away.")

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        label.font = Theme.font(14, .semibold)
        label.textColor = Theme.ink
        field.font = Theme.font(15)
        field.textColor = Theme.ink
        field.placeholderString = "metal, dry, field"
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        // ⌘Z here means undoing the last tags written. For the text itself there is esc.
        field.cell?.allowsUndo = false
        field.delegate = self
        field.onFocus = { [weak self] in self?.began() }
        field.setAccessibilityLabel("Tags, separated by commas")
        renameButton.target = self
        for text in [preview, hint] {
            text.font = Theme.font(14)
            text.textColor = Theme.dim
            text.lineBreakMode = .byTruncatingMiddle
            text.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        }
        chips.onPick = { [weak self] in self?.toggle($0) }

        for view in [label, box, preview, renameButton, chips, hint] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        field.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(field)
        let share = box.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.38)
        share.priority = .init(490)
        beforeButton = preview.trailingAnchor.constraint(lessThanOrEqualTo: renameButton.leadingAnchor, constant: -12)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18), label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 62), box.topAnchor.constraint(equalTo: topAnchor, constant: 10), box.heightAnchor.constraint(equalToConstant: 32),
            share, box.widthAnchor.constraint(lessThanOrEqualToConstant: 520), box.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            field.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8), field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8), field.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            preview.leadingAnchor.constraint(equalTo: box.trailingAnchor, constant: 14), preview.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            preview.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            renameButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16), renameButton.centerYAnchor.constraint(equalTo: box.centerYAnchor), renameButton.heightAnchor.constraint(equalToConstant: 30),
            chips.leadingAnchor.constraint(equalTo: box.leadingAnchor), chips.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            chips.topAnchor.constraint(equalTo: box.bottomAnchor, constant: 8), chips.heightAnchor.constraint(equalToConstant: 26),
            hint.leadingAnchor.constraint(equalTo: box.leadingAnchor), hint.centerYAnchor.constraint(equalTo: chips.centerYAnchor), hint.trailingAnchor.constraint(lessThanOrEqualTo: chips.trailingAnchor),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.field.setFill()
        bounds.fill()
        Theme.ink.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    // MARK: What is being tagged

    var paths: [String] { edit.items.map(\.path) }

    func show(_ new: TagEdit) {
        let isSame = new.items.count == edit.items.count && new.items.first?.path == edit.items.first?.path && new.items.last?.path == edit.items.last?.path
        guard new != edit else { return }
        edit = new
        if !isSame { problem = nil; users = [:] }
        // While typing, a refresh of the same sounds must not take the text away.
        if !isSame || !isTyping { write(edit.shared) }
        refresh()
    }

    func show(tags: [(name: String, count: Int)]) {
        pool = tags.map(\.name)
        counts = Dictionary(tags.map { ($0.name, $0.count) }, uniquingKeysWith: { first, _ in first })
        refresh()
    }

    func show(users new: [String: [String]]) {
        guard new != users else { return }
        users = new
        refresh()
    }

    /// The files have a new name; they are the same sounds.
    func follow(_ names: [String: String]) {
        for i in edit.items.indices { if let new = names[edit.items[i].path] { edit.items[i].path = new } }
        problem = nil
        refresh()
    }

    func showProblem(_ text: String) {
        problem = text
        refresh()
    }

    func focus() { if !edit.items.isEmpty { window?.makeFirstResponder(field) } }

    // MARK: Text

    private var text: String { field.currentEditor()?.string ?? field.stringValue }
    private var typed: [String] { SoundName.tags(fromInput: text) }

    /// While typing it ends in a comma, ready for the next one.
    private func write(_ tags: [String]) {
        let text = tags.joined(separator: ", ")
        if let editor = field.currentEditor() {
            editor.string = tags.isEmpty ? "" : text + ", "
            editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
        } else {
            field.stringValue = text
        }
    }

    private func began() {
        guard !isTyping else { return }
        isTyping = true
        isCancelled = false
        box.isActive = true
        write(edit.shared)
        refresh()
    }

    private func save() {
        let result = edit.result(typed)
        if !result.isEmpty { onSave(result, false) }
    }

    private func toggle(_ tag: String) {
        // The word being typed was only a way to find this one.
        var tags = SoundName.tags(fromInput: isTyping && !typed.contains(tag) ? TagEdit.withoutPartial(text) : text)
        if let i = tags.firstIndex(of: tag) { tags.remove(at: i) } else { tags.append(tag) }
        write(tags)
        save()
        refresh()
    }

    @objc private func renamePressed() {
        let tags = typed, changed = Dictionary(edit.result(tags).map { ($0.path, $0.tags) }, uniquingKeysWith: { first, _ in first })
        onSave(edit.items.filter { isInside || users[$0.path] != nil || changed[$0.path] != nil }.map { TagEdit.Item(path: $0.path, tags: changed[$0.path] ?? $0.tags) }, true)
    }

    func controlTextDidChange(_ notification: Notification) {
        problem = nil
        refresh()
    }

    /// Like renaming in Finder: clicking anywhere else keeps what was typed. Esc does not.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard isTyping else { return }
        isTyping = false
        box.isActive = false
        let tags = typed
        if !isCancelled { save() }
        field.stringValue = (isCancelled ? edit.shared : tags).joined(separator: ", ")
        refresh()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            onDone() // leaving the field saves
        case #selector(NSResponder.cancelOperation(_:)):
            isCancelled = true
            onDone()
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            save()
            onStep(command == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
        case #selector(NSResponder.insertTab(_:)):
            let partial = TagEdit.partial(text)
            guard !partial.isEmpty else { return false }
            write(SoundName.tags(fromInput: TagEdit.withoutPartial(text) + (TagEdit.suggestions(partial, from: pool).first ?? partial)))
            refresh()
        default: return false
        }
        return true
    }

    // MARK: Drawing

    private func refresh() {
        let tags = typed, partial = isTyping ? TagEdit.partial(text) : ""
        field.isEnabled = !edit.items.isEmpty
        chips.isEnabled = !edit.items.isEmpty
        chips.show(TagEdit.suggestions(partial, from: pool), picked: Set(tags), counts: counts, keepsOrder: !partial.isEmpty)
        hint.isHidden = !pool.isEmpty
        renameButton.isHidden = users.isEmpty && !isInside
        beforeButton.isActive = !renameButton.isHidden
        if renameButton.title != (users.isEmpty ? "Rename file" : "Rename anyway") {
            renameButton.title = users.isEmpty ? "Rename file" : "Rename anyway"
            renameButton.toolTip = users.isEmpty ? "Writes the tags in the file name" : "Those Sets and patches will ask where the file is"
            renameButton.invalidateIntrinsicContentSize()
            renameButton.needsDisplay = true
        }
        preview.attributedStringValue = describe(tags)
        preview.toolTip = preview.stringValue
    }

    /// One sound whose tags are not in its name, because something used it when they were written.
    private var isInside: Bool {
        edit.items.count == 1 && SoundName(fileName: (edit.items[0].path as NSString).lastPathComponent).tags != edit.shared
    }

    private func describe(_ tags: [String]) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        // The end of a file name matters: the new tags are there. The end of a sentence can wait for the tooltip.
        let isName = problem == nil && edit.items.count == 1 && users.isEmpty && !(isInside && tags == edit.shared)
        style.lineBreakMode = isName ? .byTruncatingMiddle : .byTruncatingTail
        func piece(_ text: String, _ color: NSColor, _ weight: Theme.Weight = .regular) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: Theme.font(14, weight), .foregroundColor: color, .paragraphStyle: style])
        }
        if let problem { return piece(problem, Theme.accent) }
        guard let first = edit.items.first else { return piece("Pick a sound to tag it", Theme.dim) }
        let documents = Set(users.values.joined()).sorted()
        let place = documents.prefix(2).joined(separator: ", ") + (documents.count > 2 ? " and \(documents.count - 2) more" : "")
        let out = NSMutableAttributedString()
        if edit.items.count == 1 {
            if !users.isEmpty { return piece("Used in \(place), so its name stays and the tags go inside the file", Theme.dim) }
            if isInside, tags == edit.shared { return piece("Its tags are inside the file, not in the name", Theme.dim) }
            var name = SoundName(fileName: (first.path as NSString).lastPathComponent)
            let isNew = name.tags != tags
            name.tags = tags
            if isNew { out.append(piece("Renames to ", Theme.dim)) }
            out.append(piece(name.base, isNew ? Theme.ink : Theme.dim))
            if !tags.isEmpty { out.append(piece("+" + tags.joined(separator: "+"), isNew ? Theme.accent : Theme.dim, isNew ? .medium : .regular)) }
            out.append(piece(name.ext.isEmpty ? "" : "." + name.ext, Theme.dim))
            return out
        }
        let added = edit.added(tags), removed = edit.removed(tags), count = "\(edit.items.count.formatted()) sounds"
        if added.isEmpty && removed.isEmpty {
            out.append(piece(edit.shared.isEmpty ? "\(count) with no tags in common" : "The tags that \(count) share", Theme.dim))
        } else {
            if !added.isEmpty { out.append(piece("Adds ", Theme.dim)); out.append(piece(added.joined(separator: ", "), Theme.accent, .medium)) }
            if !removed.isEmpty {
                out.append(piece(added.isEmpty ? "Removes " : ", removes ", Theme.dim))
                out.append(piece(removed.joined(separator: ", "), Theme.accent, .medium))
            }
            out.append(piece(" on \(count)", Theme.dim))
        }
        if !users.isEmpty { out.append(piece(". \(users.count.formatted()) keep their name, used in \(place)", Theme.dim)) }
        return out
    }
}

/// At rest, this font is drawn a little higher than while it is being edited. Without this the text jumps.
private final class TagFieldCell: NSTextFieldCell {
    override func drawInterior(withFrame frame: NSRect, in view: NSView) { super.drawInterior(withFrame: frame.offsetBy(dx: 0, dy: 2), in: view) }
}

private final class TagField: NSTextField {
    override class var cellClass: AnyClass? { get { TagFieldCell.self } set {} }
    var onFocus: () -> Void = {}

    override func becomeFirstResponder() -> Bool {
        let isReady = super.becomeFirstResponder()
        if isReady { onFocus() }
        return isReady
    }

    /// With the window floating over Live, one click is enough to start typing.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class TagBox: NSView {
    var isActive = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        Theme.paper.setFill()
        bounds.fill()
        (isActive ? Theme.ink : Theme.line).setFill()
        bounds.frame(withWidth: isActive ? 2 : 1)
    }

    /// The whole box is the field, not only the line of text in it.
    override func mouseDown(with event: NSEvent) { if let field = subviews.first { window?.makeFirstResponder(field) } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
}

/// One row of tags. As many as fit.
private final class ChipRow: NSView {
    var onPick: (String) -> Void = { _ in }
    var isEnabled = true { didSet { buttons.forEach { $0.isEnabled = isEnabled } } }

    private var tags: [String] = []
    private var picked: Set<String> = []
    private var counts: [String: Int] = [:]
    /// The most used ones are shown in alphabetical order, so that they do not trade places while tagging.
    private var keepsOrder = false
    private var buttons: [SlabButton] = []

    override var isFlipped: Bool { true }

    func show(_ tags: [String], picked: Set<String>, counts: [String: Int], keepsOrder: Bool) {
        guard tags != self.tags || picked != self.picked || keepsOrder != self.keepsOrder || counts != self.counts else { return }
        (self.tags, self.picked, self.counts, self.keepsOrder) = (tags, picked, counts, keepsOrder)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var room = bounds.width, fitting: [(tag: String, width: CGFloat)] = []
        for tag in tags {
            let width = ceil((tag as NSString).size(withAttributes: [.font: Theme.font(14)]).width) + 22
            guard width <= room else { break }
            fitting.append((tag, width))
            room -= width + 6
        }
        if !keepsOrder { fitting.sort { $0.tag < $1.tag } }
        while buttons.count < fitting.count {
            let button = SlabButton("", target: self, action: #selector(pressed(_:)))
            button.isToggle = true
            button.refusesFirstResponder = true // the keyboard stays in the field
            button.translatesAutoresizingMaskIntoConstraints = true
            button.isEnabled = isEnabled
            addSubview(button)
            buttons.append(button)
        }
        var x: CGFloat = 0
        for (i, button) in buttons.enumerated() {
            button.isHidden = i >= fitting.count
            guard i < fitting.count else { continue }
            let (tag, width) = fitting[i]
            button.title = tag
            button.state = picked.contains(tag) ? .on : .off
            let count = counts[tag] ?? 0
            button.toolTip = "\(count.formatted()) \(count == 1 ? "sound" : "sounds")"
            button.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            button.needsDisplay = true
            x += width + 6
        }
    }

    @objc private func pressed(_ button: SlabButton) { onPick(button.title) }
}
