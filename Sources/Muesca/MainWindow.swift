import AppKit
import MuescaAudio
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

    private let editor = EditorView()
    private var editorHeight: NSLayoutConstraint!
    private var isEditing = false
    /// Cuts not saved yet, by path, so going to another sound does not lose them. `modified` tells whether the file is still the same.
    private var drafts: [String: (modified: Double, cuts: Cuts)] = [:]
    private let editQueue = DispatchQueue(label: "muesca.edit", qos: .userInitiated)
    /// The sound whose detailed waveform is worth decoding. Moving on makes the ones in the queue pointless.
    private let wanted = OSAllocatedUnfairLock(initialState: "")
    /// The user asked for the original, not for the result of the cuts.
    private var hearsOriginal = false
    /// Sounds to select as soon as they are in the list.
    private var arriving: [String] = []
    private var notice: String?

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
        floatButton.isToggle = true

        let title = NSTextField(labelWithString: "Add the folders where you keep your sounds")
        title.font = Theme.font(20, .semibold)
        title.textColor = Theme.ink
        let detail = NSTextField(labelWithString: "Max recordings, SuperCollider, field recordings. Nothing is moved or copied.")
        detail.font = Theme.font(14)
        detail.textColor = Theme.dim
        empty.orientation = .vertical
        empty.spacing = 12
        [title, detail, SlabButton("Add folder", target: self, action: #selector(addFolder(_:)))].forEach(empty.addArrangedSubview)

        for view in [picture, header, rule, sidebar, list, editor, transport, empty] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        for view in [findLabel, search, status, floatButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        editorHeight = editor.heightAnchor.constraint(equalToConstant: 0)
        editor.isHidden = true
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: root.topAnchor), picture.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            picture.leadingAnchor.constraint(equalTo: root.leadingAnchor), picture.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor), header.heightAnchor.constraint(equalToConstant: 52),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor), header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rule.topAnchor.constraint(equalTo: header.bottomAnchor), rule.heightAnchor.constraint(equalToConstant: 1),
            rule.leadingAnchor.constraint(equalTo: root.leadingAnchor), rule.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sidebar.topAnchor.constraint(equalTo: rule.bottomAnchor), sidebar.bottomAnchor.constraint(equalTo: transport.topAnchor),
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor), sidebar.widthAnchor.constraint(equalToConstant: 210),
            list.topAnchor.constraint(equalTo: rule.bottomAnchor), list.bottomAnchor.constraint(equalTo: editor.topAnchor),
            editor.leadingAnchor.constraint(equalTo: list.leadingAnchor), editor.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            editor.bottomAnchor.constraint(equalTo: transport.topAnchor), editorHeight,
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
            if self.isEditing, let path = self.list.openPath ?? self.player.path, paths.contains(path) { self.edit(path) }
            self.showStatus()
            // New durations only move rows when that is the order on screen, and then not many times per second.
            if self.order == .duration, self.library.reading == 0 || self.lastPrepared.timeIntervalSinceNow < -2 { self.prepare() }
        }
        sidebar.onPick = { [weak self] in self?.source = $0; self?.filter() }
        sidebar.onAdd = { [weak self] in self?.addFolder(nil) }
        sidebar.onRemove = { [weak self] in self?.library.remove($0) }
        sidebar.onRescan = { [weak self] in self?.library.refresh($0) }
        list.sound = { [weak self] in self?.library.sounds[$0] }
        list.peaks = { [weak self] in self?.library.peaks($0) ?? [] }
        list.onNeed = { [weak self] in self?.library.readFirst($0) }
        list.onOpen = { [weak self] path in
            // With none or several selected, what was playing goes on.
            guard let self, let path else { return }
            self.arriving = []
            if self.isEditing { self.edit(path) }
            if self.playOnSelect { self.play(path) } else { self.player.cue(path) }
        }
        list.table.onEdit = { [weak self] in self?.toggleEditor(nil) }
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
        transport.onEdit = { [weak self] in self?.toggleEditor(nil) }
        connectEditor()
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
        if let first = arriving.first, list.select(arriving) {
            arriving = []
            player.cue(first)
        }
        showStatus()
    }

    private func showStatus() {
        var text = "\(list.paths.count.formatted()) of \(library.sounds.count.formatted()) sounds"
        if !library.isLoaded { text = "Opening the library…" }
        if library.reading > 0 { text += ", \(library.reading.formatted()) waveforms to read" }
        status.stringValue = notice ?? text
        status.textColor = notice == nil ? Theme.dim : Theme.ink
    }

    private func say(_ text: String) {
        notice = text
        showStatus()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            if self.notice == text { self.notice = nil; self.showStatus() }
        }
    }

    // MARK: Playing

    private func play(_ path: String, from fraction: Double = 0) {
        let now = ProcessInfo.processInfo.systemUptime
        // Counted from the key press or click itself, when there is one behind this.
        asked = NSApp.currentEvent.map { now - $0.timestamp < 2 ? $0.timestamp : now } ?? now
        hearsOriginal = false
        // While a sound is being cut, playing it means hearing the result.
        if isEditing, editor.path == path, !editor.wave.cuts.isEmpty {
            let cuts = editor.wave.cuts, parts = cuts.kept(from: fraction * cuts.duration)
            if parts.isEmpty { return player.stop() }
            player.play(path, from: parts[0].lowerBound / cuts.duration, parts: parts)
        } else {
            player.play(path, from: fraction)
        }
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
        transport.show(sound, peaks: sound.map { library.peaks($0.path) } ?? [], place: sound.map { Folders.place(of: $0.path, in: library.folders) } ?? "", isPlaying: isPlaying, canStop: isPlaying || player.state == .paused, problem: problem)
        showProgress()
    }

    private func showProgress() {
        let fraction = player.progress
        let duration = player.duration > 0 ? player.duration : player.path.flatMap { library.sounds[$0]?.info?.duration } ?? 0
        transport.showProgress(fraction, duration: duration)
        list.showProgress(player.state == .stopped ? nil : fraction, of: player.path)
        if isEditing { editor.wave.showProgress(player.state == .stopped || editor.path != player.path ? nil : fraction * duration) }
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

    // MARK: Cutting

    /// Names of the sounds with cuts that have not been saved.
    var unsaved: [String] { drafts.keys.sorted().map { SoundName(fileName: ($0 as NSString).lastPathComponent).base } }

    private func connectEditor() {
        editor.onChange = { [weak self] cuts in
            guard let self, let path = self.editor.path, let sound = self.library.sounds[path] else { return }
            self.drafts[path] = cuts.isEmpty ? nil : (sound.modified, cuts)
            if self.player.path == path { self.player.stop() } // what was sounding is no longer the result
        }
        editor.onPlay = { [weak self] parts in
            guard let self, let path = self.editor.path else { return }
            self.hearsOriginal = parts == nil
            if let parts {
                guard let first = parts.first else { return }
                self.player.play(path, from: first.lowerBound / max(self.editor.wave.cuts.duration, 0.001), parts: parts)
            } else {
                self.player.play(path)
            }
        }
        editor.onSave = { [weak self] files in self?.save(files) }
        editor.onReplace = { [weak self] parts in self?.replace(parts) }
        editor.onDone = { [weak self] in self?.closeEditor() }
        let wave = editor.wave
        wave.onSeek = { [weak self] time in
            if let self, let path = self.editor.path { self.play(path, from: time / max(wave.cuts.duration, 0.001)) }
        }
        wave.onSpace = { [weak self] in
            guard let self else { return }
            if let part = wave.selection, self.player.state != .playing { self.editor.onPlay([part]) } else { self.togglePlay(nil) }
        }
        wave.onReturn = { [weak self] in self?.editor.onPlay(wave.cuts.kept) }
        wave.onEscape = { [weak self] in
            guard let self else { return }
            if self.player.state == .playing { self.player.stop() } else { self.closeEditor() }
        }
        wave.onMove = { [weak self] in self?.list.table.keyDown(with: $0) }
        wave.snap = { [weak self] time in
            self?.editor.path.map { AudioProbe.zeroCrossing(URL(fileURLWithPath: $0), near: time) } ?? time
        }
    }

    @objc func toggleEditor(_ sender: Any?) {
        if isEditing { return closeEditor() }
        guard let path = list.openPath ?? player.path else { return }
        isEditing = true
        editorHeight.constant = EditorView.height
        editor.isHidden = false
        transport.isEditing = true
        edit(path)
        window?.makeFirstResponder(editor.wave)
        window?.layoutIfNeeded()
        editor.wave.fit()
        list.revealOpen()
    }

    private func closeEditor() {
        guard isEditing else { return }
        isEditing = false
        editorHeight.constant = 0
        editor.isHidden = true
        editor.close()
        transport.isEditing = false
        wanted.withLock { $0 = "" }
        window?.makeFirstResponder(list.table)
        showPlayer()
    }

    /// Opens a sound in the editor, with the cuts it had.
    private func edit(_ path: String) {
        guard let sound = library.sounds[path], editor.path != path || editor.wave.cuts.duration == 0 else { return }
        guard let info = sound.info, info.isReadable else {
            // Its turn comes first; `onInfo` calls again when it is ready.
            library.readFirst([path])
            return editor.show(sound, cuts: Cuts(duration: 0), peaks: [])
        }
        let draft = drafts[path].flatMap { $0.modified == sound.modified ? $0.cuts : nil }
        editor.show(sound, cuts: draft ?? Cuts(duration: info.duration), peaks: library.peaks(path))
        // The stored waveform is enough to begin. The detailed one means decoding the file again.
        wanted.withLock { $0 = path }
        let wanted = wanted, url = sound.url
        editQueue.async {
            guard wanted.withLock({ $0 == path }) else { return }
            let canReplace = CutWriter.canReplace(url), peaks = AudioProbe.finePeaks(url)
            DispatchQueue.main.async {
                guard self.editor.path == path else { return }
                self.editor.canReplace = canReplace
                if !peaks.isEmpty { self.editor.sharpen(peaks) }
            }
        }
    }

    private func save(_ files: [[Cuts.Part]]) {
        guard let path = editor.path else { return }
        write(path) {
            try CutWriter.saveNew(URL(fileURLWithPath: path), files: files)
        } then: { made in
            made.count == 1 ? "Saved \(made[0].lastPathComponent)" : "Saved \(made.count) new sounds"
        }
    }

    private func replace(_ parts: [Cuts.Part]) {
        guard let path = editor.path, let window else { return }
        editor.isBusy = true
        editQueue.async {
            let sets = LiveSetFinder.sets(using: path).found
            DispatchQueue.main.async {
                self.editor.isBusy = false
                guard self.editor.path == path else { return }
                if sets.isEmpty { return self.reallyReplace(path, parts) }
                let alert = NSAlert()
                alert.messageText = "“\(SoundName(fileName: (path as NSString).lastPathComponent).base)” is used in \(sets.count == 1 ? "a Live Set" : "\(sets.count) Live Sets")"
                alert.informativeText = sets.prefix(6).joined(separator: ", ") + (sets.count > 6 ? " and \(sets.count - 6) more" : "") + ".\n\nTheir clips would play the shorter version and could lose their place. A new sound leaves them as they are."
                alert.addButton(withTitle: "Save as New")
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Replace Anyway")
                alert.beginSheetModal(for: window) { answer in
                    if answer == .alertFirstButtonReturn { self.save([parts]) }
                    if answer == .alertThirdButtonReturn { self.reallyReplace(path, parts) }
                }
            }
        }
    }

    private func reallyReplace(_ path: String, _ parts: [Cuts.Part]) {
        write(path) {
            let url = URL(fileURLWithPath: path)
            try CutWriter.replace(url, parts: parts)
            return [url]
        } then: { _ in "Replaced. The original is in the Trash" }
    }

    private func write(_ path: String, _ work: @escaping () throws -> [URL], then message: @escaping ([URL]) -> String) {
        player.stop()
        editor.isBusy = true
        editQueue.async {
            let result = Result(catching: work)
            DispatchQueue.main.async {
                self.editor.isBusy = false
                switch result {
                case .success(let made):
                    self.drafts[path] = nil
                    self.closeEditor()
                    self.arriving = made.map(\.path)
                    self.library.take(made)
                    self.say(message(made))
                case .failure(let error):
                    self.editor.showProblem(error.localizedDescription)
                }
            }
        }
    }

    @objc func saveCuts(_ sender: Any?) { if isEditing, editor.canSave { save([editor.wave.cuts.kept]) } }
    @objc func replaceWithCuts(_ sender: Any?) { if isEditing, editor.canSave, editor.canReplace { replace(editor.wave.cuts.kept) } }
    /// Reached when no text field wants ⌘Z.
    @objc func undo(_ sender: Any?) { if isEditing { editor.undo() } }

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
            if hearsOriginal { player.play(path, from: player.progress) } else { play(path, from: player.progress) }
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
        case #selector(toggleEditor(_:)):
            item.state = isEditing ? .on : .off
            return isEditing || list.openPath != nil || player.path != nil
        case #selector(saveCuts(_:)): return isEditing && editor.canSave
        case #selector(replaceWithCuts(_:)): return isEditing && editor.canSave && editor.canReplace
        case #selector(undo(_:)): return isEditing && editor.canUndo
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
