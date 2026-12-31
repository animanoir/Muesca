import AppKit
import MuescaCore

/// Accepts folders dropped anywhere on the window.
final class DropView: NSView {
    var onFolders: ([URL]) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func folders(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { folders(sender).isEmpty ? [] : .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let found = folders(sender)
        onFolders(found)
        return !found.isEmpty
    }
}

final class MainWindowController: NSWindowController, NSSearchFieldDelegate, NSMenuItemValidation {
    private let library: Library
    private let player = Player()
    private let sidebar = SidebarView()
    private let list = SoundListView()
    private let search = NSSearchField()
    private let status = NSTextField(labelWithString: "")
    private let empty = NSStackView()
    private var floatButton: SlabButton!
    private var source = Source.all
    private var order = Order(rawValue: UserDefaults.standard.integer(forKey: "order")) ?? .newest
    private var playOnSelect = UserDefaults.standard.object(forKey: "playOnSelect") as? Bool ?? true
    private var problem: String?
    private var clock: Timer?

    init(library: Library) {
        self.library = library
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Muesca"
        window.minSize = NSSize(width: 820, height: 420)
        window.appearance = NSAppearance(named: .aqua) // the theme is light by design
        window.backgroundColor = Theme.base
        window.collectionBehavior = [.fullScreenPrimary]
        super.init(window: window)
        build(window)
        window.center()
        window.setFrameAutosaveName("Main")
        connect()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Layout

    private func build(_ window: NSWindow) {
        let root = DropView()
        root.onFolders = { [weak self] in self?.add($0) }
        window.contentView = root

        let picture = NSView()
        picture.wantsLayer = true
        picture.layer?.contentsGravity = .resizeAspectFill
        picture.layer?.masksToBounds = true
        picture.layer?.contents = Bundle.main.image(forResource: "metal")

        let header = FillView(Theme.panel)
        let rule = FillView(Theme.line)
        let findLabel = NSTextField(labelWithString: "Find")
        findLabel.font = Theme.font(14)
        findLabel.textColor = Theme.dim
        search.font = Theme.font(14)
        search.placeholderString = "metal -loud"
        search.delegate = self
        search.setAccessibilityLabel("Find sounds")
        status.font = Theme.font(14)
        status.textColor = Theme.dim
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        floatButton = SlabButton("Float over Live", target: self, action: #selector(toggleFloat(_:)))
        floatButton.setButtonType(.pushOnPushOff)

        let title = NSTextField(labelWithString: "Add the folders where you keep your sounds")
        title.font = Theme.font(20, .semibold)
        title.textColor = Theme.ink
        let detail = NSTextField(labelWithString: "Max recordings, SuperCollider, field recordings. Nothing is moved or copied.")
        detail.font = Theme.font(14)
        detail.textColor = Theme.dim
        empty.orientation = .vertical
        empty.spacing = 12
        [title, detail, SlabButton("Add folder", target: self, action: #selector(addFolder(_:)))].forEach(empty.addArrangedSubview)

        for view in [picture, header, rule, sidebar, list, empty] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        for view in [findLabel, search, status, floatButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: root.topAnchor), picture.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            picture.leadingAnchor.constraint(equalTo: root.leadingAnchor), picture.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor), header.heightAnchor.constraint(equalToConstant: 52),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor), header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rule.topAnchor.constraint(equalTo: header.bottomAnchor), rule.heightAnchor.constraint(equalToConstant: 1),
            rule.leadingAnchor.constraint(equalTo: root.leadingAnchor), rule.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sidebar.topAnchor.constraint(equalTo: rule.bottomAnchor), sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor), sidebar.widthAnchor.constraint(equalToConstant: 210),
            list.topAnchor.constraint(equalTo: rule.bottomAnchor), list.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor), list.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            empty.centerXAnchor.constraint(equalTo: list.centerXAnchor), empty.centerYAnchor.constraint(equalTo: list.centerYAnchor),
            findLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 222), findLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            search.leadingAnchor.constraint(equalTo: findLabel.trailingAnchor, constant: 12), search.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            search.widthAnchor.constraint(equalToConstant: 280),
            status.leadingAnchor.constraint(equalTo: search.trailingAnchor, constant: 16), status.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            status.trailingAnchor.constraint(lessThanOrEqualTo: floatButton.leadingAnchor, constant: -16),
            floatButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16), floatButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])
    }

    private func connect() {
        library.onChange = { [weak self] in self?.reload() }
        library.onInfo = { [weak self] paths in
            guard let self else { return }
            // New durations only move rows when that is the order on screen.
            if self.order == .duration { self.reload() } else { self.list.redraw(paths); self.showStatus() }
        }
        sidebar.onPick = { [weak self] in self?.source = $0; self?.reload() }
        sidebar.onAdd = { [weak self] in self?.addFolder(nil) }
        sidebar.onRemove = { [weak self] in self?.library.remove($0) }
        sidebar.onRescan = { [weak self] in self?.library.refresh($0) }
        list.sound = { [weak self] in self?.library.sounds[$0] }
        list.onOpen = { [weak self] path in
            guard let self else { return }
            self.stop()
            if path != nil, self.playOnSelect { self.play() }
        }
        list.onSpace = { [weak self] in self?.togglePlay(nil) }
        list.onSeek = { [weak self] in self?.play(from: $0) }
        player.onStop = { [weak self] in self?.stop() }
    }

    // MARK: Showing the library

    private func reload() {
        var rows: [SidebarView.Row] = [
            .source(.all, name: "All sounds", count: library.sounds.count, offline: false),
            .source(.untagged, name: "Untagged", count: library.sounds.values.reduce(0) { $0 + ($1.name.tags.isEmpty ? 1 : 0) }, offline: false),
            .title("Folders"),
        ]
        for folder in library.folders {
            let count = library.sounds.keys.reduce(0) { $0 + (Folders.contains(folder, $1) ? 1 : 0) }
            rows.append(.source(.folder(folder), name: (folder as NSString).lastPathComponent, count: count, offline: library.offline.contains(folder)))
        }
        rows.append(.add)
        var tags: [String: Int] = [:]
        for sound in library.sounds.values { for tag in sound.name.tags { tags[tag, default: 0] += 1 } }
        if !tags.isEmpty {
            rows.append(.title("Tags"))
            rows += tags.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { .source(.tag($0.key), name: $0.key, count: $0.value, offline: false) }
        }
        source = sidebar.show(rows, picked: source)
        let hits = Query(source: source, text: search.stringValue).run(library.sounds.values, order: order)
        list.show(hits.map(\.path))
        list.isHidden = library.folders.isEmpty
        empty.isHidden = !library.folders.isEmpty
        if list.openPath == nil { stop() }
        showStatus()
    }

    private func showStatus() {
        var text = "\(list.paths.count.formatted()) of \(library.sounds.count.formatted()) sounds"
        if library.reading > 0 { text += ", reading \(library.reading.formatted())" }
        status.stringValue = problem ?? text
        status.textColor = problem == nil ? Theme.dim : Theme.accent
    }

    // MARK: Playing

    private func play(from fraction: Double = 0) {
        guard let path = list.openPath else { return }
        do {
            try player.play(URL(fileURLWithPath: path), from: fraction)
            problem = nil
            clock?.invalidate()
            let clock = Timer(timeInterval: 1.0 / 30, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
            RunLoop.main.add(clock, forMode: .common) // keeps moving while scrolling
            self.clock = clock
        } catch {
            stop()
            problem = FileManager.default.fileExists(atPath: path) ? "This file can't be played" : "The file is not there. Is its drive connected?"
        }
        showStatus()
    }

    private func stop() {
        clock?.invalidate()
        clock = nil
        if player.isPlaying { player.stop() }
        list.showProgress(nil)
    }

    @objc private func tick() { list.showProgress(player.progress) }

    // MARK: Actions

    func add(_ urls: [URL]) { library.add(urls) }

    @objc func addFolder(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders with sounds. Muesca reads them where they are."
        panel.beginSheetModal(for: window) { [weak self] answer in
            if answer == .OK { self?.add(panel.urls) }
        }
    }

    @objc func showInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting(list.selectedPaths.map { URL(fileURLWithPath: $0) })
    }

    @objc func focusSearch(_ sender: Any?) { window?.makeFirstResponder(search) }

    @objc func togglePlay(_ sender: Any?) { if player.isPlaying { stop() } else { play() } }

    @objc func togglePlayOnSelect(_ sender: Any?) {
        playOnSelect.toggle()
        UserDefaults.standard.set(playOnSelect, forKey: "playOnSelect")
    }

    @objc func changeOrder(_ sender: NSMenuItem) {
        order = Order(rawValue: sender.tag) ?? .newest
        UserDefaults.standard.set(order.rawValue, forKey: "order")
        reload()
    }

    @objc func toggleFloat(_ sender: Any?) {
        guard let window else { return }
        let floats = window.level == .normal
        window.level = floats ? .floating : .normal
        // Auxiliary lets it sit over Live even when Live is full screen.
        window.collectionBehavior = floats ? [.fullScreenAuxiliary, .canJoinAllSpaces] : [.fullScreenPrimary]
        floatButton.state = floats ? .on : .off
        floatButton.needsDisplay = true
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(changeOrder(_:)): item.state = item.tag == order.rawValue ? .on : .off
        case #selector(togglePlayOnSelect(_:)): item.state = playOnSelect ? .on : .off
        case #selector(toggleFloat(_:)): item.state = window?.level == .floating ? .on : .off
        case #selector(showInFinder(_:)): return !list.selectedPaths.isEmpty
        case #selector(togglePlay(_:)): return list.openPath != nil
        default: break
        }
        return true
    }

    // MARK: Search field

    func controlTextDidChange(_ notification: Notification) { reload() }

    /// Return or the down arrow goes from the search straight to the results.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.moveDown(_:)) || command == #selector(NSResponder.insertNewline(_:)) else { return false }
        list.focus()
        return true
    }
}
