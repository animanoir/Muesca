import AppKit
import MuescaCore
import os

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
    private let transport = TransportBar()
    private let search = NSSearchField()
    private let status = NSTextField(labelWithString: "")
    private let empty = NSStackView()
    private var floatButton: SlabButton!
    private var source = Source.all
    private var order = Order(rawValue: UserDefaults.standard.integer(forKey: "order")) ?? .newest
    private var playOnSelect = UserDefaults.standard.object(forKey: "playOnSelect") as? Bool ?? true
    private var clock: Timer?

    private var snapshot = Snapshot()
    private let snapshotQueue = DispatchQueue(label: "muesca.snapshot", qos: .userInitiated)
    private var isPreparing = false
    private var prepareAgain = false
    private var lastPrepared = Date.distantPast

    private let log = Logger(subsystem: "xyz.animanoir.muesca", category: "player")
    private var asked: TimeInterval?

    init(library: Library) {
        self.library = library
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Muesca"
        window.minSize = NSSize(width: 820, height: 480)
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

        for view in [picture, header, rule, sidebar, list, transport, empty] as [NSView] {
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
            sidebar.topAnchor.constraint(equalTo: rule.bottomAnchor), sidebar.bottomAnchor.constraint(equalTo: transport.topAnchor),
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor), sidebar.widthAnchor.constraint(equalToConstant: 210),
            list.topAnchor.constraint(equalTo: rule.bottomAnchor), list.bottomAnchor.constraint(equalTo: transport.topAnchor),
            list.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor), list.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            transport.leadingAnchor.constraint(equalTo: root.leadingAnchor), transport.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            transport.bottomAnchor.constraint(equalTo: root.bottomAnchor), transport.heightAnchor.constraint(equalToConstant: 86),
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
        library.onChange = { [weak self] in self?.prepare() }
        library.onInfo = { [weak self] paths in
            guard let self else { return }
            self.list.redraw(paths)
            if let path = self.player.path, paths.contains(path) { self.showPlayer() }
            self.showStatus()
            // New durations only move rows when that is the order on screen, and then not many times per second.
            if self.order == .duration, self.library.reading == 0 || self.lastPrepared.timeIntervalSinceNow < -2 { self.prepare() }
        }
        sidebar.onPick = { [weak self] in self?.source = $0; self?.filter() }
        sidebar.onAdd = { [weak self] in self?.addFolder(nil) }
        sidebar.onRemove = { [weak self] in self?.library.remove($0) }
        sidebar.onRescan = { [weak self] in self?.library.refresh($0) }
        list.sound = { [weak self] in self?.library.sounds[$0] }
        list.onNeed = { [weak self] in self?.library.readFirst($0) }
        list.onOpen = { [weak self] path in
            // With none or several selected, what was playing goes on.
            guard let self, let path else { return }
            if self.playOnSelect { self.play(path) } else { self.player.cue(path) }
        }
        list.onSeek = { [weak self] in if let self, let path = self.list.openPath { self.play(path, from: $0) } }
        list.table.onReturn = { [weak self] in if let self, let path = self.list.openPath { self.play(path) } }
        for table in [list.table, sidebar.table] {
            table.onSpace = { [weak self] in self?.togglePlay(nil) }
            table.onEscape = { [weak self] in self?.stopPlaying(nil) }
        }
        transport.onPlay = { [weak self] in self?.togglePlay(nil) }
        transport.onStop = { [weak self] in self?.stopPlaying(nil) }
        transport.onSeek = { [weak self] in if let self, let path = self.player.path { self.play(path, from: $0) } }
        transport.onReveal = { [weak self] in
            if let path = self?.player.path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        }
        transport.onVolume = { [weak self] in self?.setVolume($0) }
        player.onChange = { [weak self] in self?.playerChanged() }
        setVolume(UserDefaults.standard.object(forKey: "volume") as? Double ?? 0.8)
        showPlayer()
        showStatus()
        empty.isHidden = !library.folders.isEmpty
    }

    // MARK: Showing the library

    /// The library changed: count and sort again, away from the main thread.
    private func prepare() {
        guard !isPreparing else { prepareAgain = true; return }
        isPreparing = true
        lastPrepared = Date()
        let sounds = Array(library.sounds.values), folders = library.folders, order = order
        snapshotQueue.async {
            let snapshot = Snapshot(sounds, folders: folders, order: order)
            DispatchQueue.main.async {
                self.snapshot = snapshot
                self.isPreparing = false
                self.showSidebar()
                self.filter()
                if self.prepareAgain { self.prepareAgain = false; self.prepare() }
            }
        }
    }

    private func showSidebar() {
        var rows: [SidebarView.Row] = [
            .source(.all, name: "All sounds", count: snapshot.sounds.count, offline: false),
            .source(.untagged, name: "Untagged", count: snapshot.untagged, offline: false),
            .title("Folders"),
        ]
        for folder in library.folders {
            rows.append(.source(.folder(folder), name: (folder as NSString).lastPathComponent, count: snapshot.folders[folder] ?? 0, offline: library.offline.contains(folder)))
        }
        rows.append(.add)
        if !snapshot.tags.isEmpty {
            rows.append(.title("Tags"))
            rows += snapshot.tags.map { .source(.tag($0.name), name: $0.name, count: $0.count, offline: false) }
        }
        source = sidebar.show(rows, picked: source)
        list.isHidden = library.folders.isEmpty
        empty.isHidden = !library.folders.isEmpty
    }

    private func filter() {
        list.show(Query(source: source, text: search.stringValue).filter(snapshot.sounds))
        showStatus()
    }

    private func showStatus() {
        var text = "\(list.paths.count.formatted()) of \(library.sounds.count.formatted()) sounds"
        if !library.isLoaded { text = "Opening the library…" }
        if library.reading > 0 { text += ", \(library.reading.formatted()) waveforms to read" }
        status.stringValue = text
    }

    // MARK: Playing

    private func play(_ path: String, from fraction: Double = 0) {
        let now = ProcessInfo.processInfo.systemUptime
        // Counted from the key press or click itself, when there is one behind this.
        asked = NSApp.currentEvent.map { now - $0.timestamp < 2 ? $0.timestamp : now } ?? now
        player.play(path, from: fraction)
    }

    private func playerChanged() {
        library.isYielding = player.state == .loading
        if player.state == .playing {
            if clock == nil {
                let clock = Timer(timeInterval: 1.0 / 30, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
                RunLoop.main.add(clock, forMode: .common) // keeps moving while scrolling
                self.clock = clock
            }
        } else if player.state != .loading {
            clock?.invalidate()
            clock = nil
        }
        showPlayer()
    }

    private func showPlayer() {
        let sound = player.path.flatMap { library.sounds[$0] ?? Sound(path: $0, size: 0, modified: 0) }
        var problem: String?
        if player.hasFailed, let path = player.path {
            problem = FileManager.default.fileExists(atPath: path) ? "this file can't be played" : "the file is not there, is its drive connected?"
        }
        let isPlaying = player.state == .playing || player.state == .loading
        transport.show(sound, place: sound.map { Folders.place(of: $0.path, in: library.folders) } ?? "", isPlaying: isPlaying, canStop: isPlaying || player.state == .paused, problem: problem)
        showProgress()
    }

    private func showProgress() {
        let fraction = player.progress
        let duration = player.duration > 0 ? player.duration : player.path.flatMap { library.sounds[$0]?.info?.duration } ?? 0
        transport.showProgress(fraction, duration: duration)
        list.showProgress(player.state == .stopped ? nil : fraction, of: player.path)
    }

    @objc private func tick() {
        showProgress()
        if let asked, player.isSounding {
            self.asked = nil
            let wait = Int((ProcessInfo.processInfo.systemUptime - asked) * 1000), left = library.reading
            log.info("sounding after \(wait) ms, \(left) waveforms to read")
        }
    }

    private func setVolume(_ value: Double) {
        player.volume = max(0, min(1, value))
        transport.showVolume(player.volume)
        UserDefaults.standard.set(player.volume, forKey: "volume")
    }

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

    @objc func togglePlay(_ sender: Any?) {
        if player.state == .playing || player.state == .loading {
            player.pause()
        } else if let open = list.openPath, open != player.path {
            play(open)
        } else if let path = player.path {
            play(path, from: player.progress)
        }
    }

    @objc func stopPlaying(_ sender: Any?) { if player.path != nil { player.stop() } }
    @objc func volumeUp(_ sender: Any?) { setVolume(player.volume + 0.1) }
    @objc func volumeDown(_ sender: Any?) { setVolume(player.volume - 0.1) }

    @objc func togglePlayOnSelect(_ sender: Any?) {
        playOnSelect.toggle()
        UserDefaults.standard.set(playOnSelect, forKey: "playOnSelect")
    }

    @objc func changeOrder(_ sender: NSMenuItem) {
        order = Order(rawValue: sender.tag) ?? .newest
        UserDefaults.standard.set(order.rawValue, forKey: "order")
        prepare()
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
        case #selector(togglePlay(_:)): return list.openPath != nil || player.path != nil
        case #selector(stopPlaying(_:)): return player.state != .stopped
        default: break
        }
        return true
    }

    // MARK: Search field

    func controlTextDidChange(_ notification: Notification) { filter() }

    /// Return or the down arrow goes from the search straight to the results.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.moveDown(_:)) || command == #selector(NSResponder.insertNewline(_:)) else { return false }
        list.focus()
        return true
    }
}
