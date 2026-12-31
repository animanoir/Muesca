import AppKit
import MuescaAudio
import MuescaCore
import os

/// Accepts folders dropped anywhere on the window.
final class DropView: NSView {
    var onFolders: ([URL]) -> Void = { _ in }
    var onLook: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); onLook() }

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
    private var lookButton: SlabButton!
    private let picture = NSView()
    private var source = Source.all
    private var order = Order(rawValue: UserDefaults.standard.integer(forKey: "order")) ?? .modified
    private var isReversed = UserDefaults.standard.bool(forKey: "orderReversed")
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

    private let tagBar = TagBar()
    private var tagHeight: NSLayoutConstraint!
    private let usage: UsageIndex
    private let files: FileHistory
    /// Tags on their way to the disk.
    private var pending: [String: [String]] = [:]
    private var canUndoFiles = false
    /// On their way to the Trash.
    private var deleting: Set<String> = []
    /// Cuts not saved of the sounds in the Trash, in case they come back.
    private var shelved: [String: (modified: Double, cuts: Cuts)] = [:]
    /// Sounds just tagged stay in the list, even if they no longer match, until the user looks for something else.
    private var sticky: Set<String> = []
    /// Dropped on another application, and when.
    private var carried: [String: Date] = [:]
    private let peekQueue = DispatchQueue(label: "muesca.peek", qos: .userInitiated)
    private let peeking = OSAllocatedUnfairLock(initialState: 0)

    init(library: Library, usage: UsageIndex) {
        self.library = library
        self.usage = usage
        files = FileHistory(usage: usage)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Muesca"
        window.minSize = NSSize(width: 820, height: 580)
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

        picture.wantsLayer = true
        picture.layer?.contentsGravity = .resizeAspectFill
        picture.layer?.masksToBounds = true
        root.onLook = { [weak self] in self?.lookChanged() }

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
        lookButton = SlabButton("Light or dark", target: self, action: #selector(toggleLook(_:)))
        lookButton.symbol = "circle.lefthalf.filled"
        lookButton.toolTip = "Light or dark"

        let title = NSTextField(labelWithString: "Add the folders where you keep your sounds")
        title.font = Theme.font(20, .semibold)
        title.textColor = Theme.ink
        let detail = NSTextField(labelWithString: "Max recordings, SuperCollider, field recordings. Nothing is moved or copied.")
        detail.font = Theme.font(14)
        detail.textColor = Theme.dim
        empty.orientation = .vertical
        empty.spacing = 12
        [title, detail, SlabButton("Add folder", target: self, action: #selector(addFolder(_:)))].forEach(empty.addArrangedSubview)

        for view in [picture, header, rule, sidebar, list, editor, tagBar, transport, empty] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        for view in [findLabel, search, status, lookButton, floatButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        editorHeight = editor.heightAnchor.constraint(equalToConstant: 0)
        editor.isHidden = true
        tagHeight = tagBar.heightAnchor.constraint(equalToConstant: TagBar.height)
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
            editor.bottomAnchor.constraint(equalTo: tagBar.topAnchor), editorHeight,
            tagBar.leadingAnchor.constraint(equalTo: list.leadingAnchor), tagBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            tagBar.bottomAnchor.constraint(equalTo: transport.topAnchor), tagHeight,
            list.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor), list.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            transport.leadingAnchor.constraint(equalTo: root.leadingAnchor), transport.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            transport.bottomAnchor.constraint(equalTo: root.bottomAnchor), transport.heightAnchor.constraint(equalToConstant: 86),
            empty.centerXAnchor.constraint(equalTo: list.centerXAnchor), empty.centerYAnchor.constraint(equalTo: list.centerYAnchor),
            findLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 222), findLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            search.leadingAnchor.constraint(equalTo: findLabel.trailingAnchor, constant: 12), search.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            search.widthAnchor.constraint(equalToConstant: 280),
            status.leadingAnchor.constraint(equalTo: search.trailingAnchor, constant: 16), status.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            status.trailingAnchor.constraint(lessThanOrEqualTo: lookButton.leadingAnchor, constant: -16),
            lookButton.trailingAnchor.constraint(equalTo: floatButton.leadingAnchor, constant: -8), lookButton.centerYAnchor.constraint(equalTo: header.centerYAnchor), lookButton.widthAnchor.constraint(equalToConstant: 34),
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
        sidebar.onPick = { [weak self] in self?.source = $0; self?.sticky = []; self?.filter() }
        sidebar.onAdd = { [weak self] in self?.addFolder(nil) }
        sidebar.onRemove = { [weak self] in self?.library.remove($0) }
        sidebar.onRescan = { [weak self] in self?.library.refresh($0) }
        sidebar.onRenameTag = { [weak self] in self?.renameTag($0) }
        sidebar.onRemoveTag = { [weak self] in self?.removeTag($0) }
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
        list.onSelect = { [weak self] in self?.showTags() }
        list.onDelete = { [weak self] in self?.delete($0) }
        list.onReveal = { NSWorkspace.shared.activateFileViewerSelecting($0.map { URL(fileURLWithPath: $0) }) }
        list.onCarry = { [weak self] in for path in $0 { self?.carried[path] = Date() } }
        list.table.onTag = { [weak self] in self?.editTags(nil) }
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
        tagBar.onSave = { [weak self] in self?.tag($0, renamesUsed: $1) }
        tagBar.onStep = { [weak self] in self?.list.step($0) }
        tagBar.onDone = { [weak self] in if let self { self.window?.makeFirstResponder(self.list.table) } }
        connectEditor()
        player.onChange = { [weak self] in self?.playerChanged() }
        setVolume(UserDefaults.standard.object(forKey: "volume") as? Double ?? 0.8)
        list.show(order: order, isReversed: isReversed)
        showPlayer()
        showStatus()
        showTags()
        lookChanged()
        empty.isHidden = !library.folders.isEmpty
        // Opening every Live Set and patch for the first time takes a while: have it done before the first tag.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.usage.prepare() }
    }

    // MARK: Showing the library

    /// The library changed: count and sort again, away from the main thread.
    private func prepare() {
        guard !isPreparing else { prepareAgain = true; return }
        isPreparing = true
        lastPrepared = Date()
        let sounds = Array(library.sounds.values), folders = library.folders, order = order, isReversed = isReversed
        snapshotQueue.async {
            let snapshot = Snapshot(sounds, folders: folders, order: order, isReversed: isReversed)
            DispatchQueue.main.async {
                self.snapshot = snapshot
                self.isPreparing = false
                self.showSidebar()
                self.tagBar.show(tags: snapshot.tags)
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
        list.show(Query(source: source, text: search.stringValue).filter(snapshot.sounds, also: sticky))
        if let first = arriving.first, list.select(arriving) {
            arriving = []
            player.cue(first)
        }
        showStatus()
        showTags()
    }

    private func showStatus() {
        var text = "\(list.paths.count.formatted()) of \(library.sounds.count.formatted()) sounds"
        if !library.isLoaded { text = "Opening the library…" }
        if library.reading > 0 { text += ", \(library.reading.formatted()) waveforms to read" }
        status.stringValue = notice ?? text
        status.textColor = notice == nil ? Theme.dim : Theme.ink
        status.toolTip = status.stringValue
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
        window?.makeFirstResponder(nil) // tags half written are saved before the bar goes
        editorHeight.constant = EditorView.height
        tagHeight.constant = 0
        tagBar.isHidden = true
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
        tagHeight.constant = TagBar.height
        tagBar.isHidden = false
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
        sharpen(path)
    }

    /// The stored waveform is enough to begin. The detailed one means decoding the file again.
    private func sharpen(_ path: String) {
        wanted.withLock { $0 = path }
        let wanted = wanted, url = URL(fileURLWithPath: path)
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
        let tags = library.sounds[path]?.tags ?? []
        write(path) {
            try CutWriter.saveNew(URL(fileURLWithPath: path), files: files, tags: tags)
        } then: { made in
            made.count == 1 ? "Saved \(made[0].lastPathComponent)" : "Saved \(made.count) new sounds"
        }
    }

    private func replace(_ parts: [Cuts.Part]) {
        guard let path = editor.path, let window else { return }
        editor.isBusy = true
        editQueue.async {
            let sets = self.usage.users(of: [path])[path] ?? []
            DispatchQueue.main.async {
                self.editor.isBusy = false
                guard self.editor.path == path else { return }
                if sets.isEmpty { return self.reallyReplace(path, parts) }
                let alert = NSAlert()
                alert.messageText = "“\(SoundName(fileName: (path as NSString).lastPathComponent).base)” is used in \(sets.count == 1 ? sets[0] : "\(sets.count) Live Sets and Max patches")"
                alert.informativeText = (sets.count == 1 ? "" : sets.prefix(6).joined(separator: ", ") + (sets.count > 6 ? " and \(sets.count - 6) more" : "") + ".\n\n") + "Its clips would play the shorter version and could lose their place. A new sound leaves everything as it is."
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

    /// What was typed in the search field, when that is where the keyboard is.
    private var textToUndo: UndoManager? {
        guard let text = window?.firstResponder as? NSTextView, text.allowsUndo, let manager = text.undoManager, manager.canUndo else { return nil }
        return manager
    }

    /// Not called `undo:`: NSWindow has one of its own, which only knows about text and would answer first.
    @objc func undoLast(_ sender: Any?) {
        if let textToUndo { return textToUndo.undo() }
        if isEditing { return editor.undo() }
        files.undo { [weak self] in $0.isAboutTrash ? self?.restored($0) : self?.tagged($0, message: "Tags undone") }
    }

    /// Called when the app quits. (`NSWindowController.close` is about the window, which is going away too.)
    override func close() { files.close(); super.close() }

    // MARK: Deleting

    private func delete(_ paths: [String]) {
        let paths = paths.filter { !deleting.contains($0) }
        guard !paths.isEmpty, let window, window.attachedSheet == nil else { return }
        // Saves tags half written, and from here ⌘Z is about files and not about the search field.
        window.makeFirstResponder(list.table)
        deleting.formUnion(paths)
        sayIfSlow { !self.deleting.isDisjoint(with: paths) && window.attachedSheet == nil }
        let atHand = paths.filter(isInOtherHands)
        files.users(of: paths) { [weak self] found in
            guard let self else { return }
            var users = found
            for path in atHand where users[path] == nil { users[path] = ["an open project"] }
            if paths.count == 1, users.isEmpty { return self.reallyDelete(paths) }
            let documents = Set(users.values.joined()).sorted()
            let place = documents.count == 1 ? documents[0] : "\(documents.count) Live Sets and Max patches"
            let alert = NSAlert()
            if paths.count == 1 {
                alert.messageText = "“\(self.base(paths[0]))” is used in \(place)"
                alert.informativeText = "It would stop sounding there. The file goes to the Trash, and ⌘Z brings it back."
            } else {
                alert.messageText = "Delete \(paths.count.formatted()) files?"
                alert.informativeText = (users.isEmpty ? "" : "\(users.count.formatted()) of them would stop sounding in \(place). ") + "They go to the Trash, and ⌘Z brings them back."
            }
            alert.addButton(withTitle: paths.count == 1 ? "Delete Anyway" : "Delete \(paths.count.formatted()) Files")
            alert.addButton(withTitle: "Cancel")
            // Return only confirms when no project is at stake.
            if !users.isEmpty { alert.buttons[0].hasDestructiveAction = true; alert.buttons[0].keyEquivalent = "" }
            alert.beginSheetModal(for: window) { answer in
                if answer == .alertFirstButtonReturn { self.reallyDelete(paths) } else { self.deleting.subtract(paths) }
            }
        }
    }

    private func reallyDelete(_ paths: [String]) {
        files.trash(paths) { [weak self] outcome in
            guard let self else { return }
            self.deleting.subtract(paths)
            self.canUndoFiles = outcome.canUndo
            let gone = Set(outcome.trashed)
            if !gone.isEmpty {
                for path in gone { self.shelved[path] = self.drafts.removeValue(forKey: path) }
                self.sticky.subtract(gone)
                if let path = self.editor.path, gone.contains(path) { self.closeEditor() }
                if let path = self.player.path, gone.contains(path) { self.player.forget() }
                self.library.forget(outcome.trashed)
                self.list.remove(gone)
            }
            self.report(outcome, "Deleted \(self.count(outcome.trashed)). ⌘Z brings \(gone.count == 1 ? "it" : "them") back", failure: "could not be deleted")
        }
    }

    private func restored(_ outcome: FileHistory.Outcome) {
        canUndoFiles = outcome.canUndo
        if !outcome.restored.isEmpty {
            for path in outcome.restored { if let draft = shelved.removeValue(forKey: path) { drafts[path] = draft } }
            sticky.formUnion(outcome.restored)
            arriving = outcome.restored
            library.take(outcome.restored.map { URL(fileURLWithPath: $0) })
        }
        report(outcome, "Brought back \(count(outcome.restored))", failure: "could not be brought back")
    }

    private func base(_ path: String) -> String { SoundName(fileName: (path as NSString).lastPathComponent).base }
    private func count(_ paths: [String]) -> String { paths.count == 1 ? base(paths[0]) : "\(paths.count.formatted()) sounds" }

    private func report(_ outcome: FileHistory.Outcome, _ success: String, failure: String) {
        guard let problem = outcome.problem else { return say(success) }
        say(outcome.failed > 1 ? "\(outcome.failed.formatted()) sounds \(failure). \(problem)" : problem)
    }

    /// The files themselves take milliseconds. Opening every Set for the first time does not.
    private func sayIfSlow(_ isWaiting: @escaping () -> Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if isWaiting() { self.say("Looking through your Live Sets and patches first. Only this once") }
        }
    }

    // MARK: Tags

    /// What the bar edits: the selection, or what is playing when nothing is selected.
    private func showTags() {
        let selected = list.selectedPaths, paths = selected.isEmpty ? [player.path].compactMap { $0 } : selected
        let items = paths.compactMap { path in library.sounds[path].map { TagEdit.Item(path: path, tags: pending[path] ?? $0.tags) } }
        let isNew = items.map(\.path) != tagBar.paths
        tagBar.show(TagEdit(items))
        if isNew { peek() }
    }

    /// Finds out who uses these files, to say it before anything is written.
    private func peek() {
        let paths = tagBar.paths, usage = usage, peeking = peeking
        let turn = peeking.withLock { $0 += 1; return $0 }
        let atHand = paths.filter(isInOtherHands)
        peekQueue.async {
            guard peeking.withLock({ $0 }) == turn else { return }
            var users = usage.users(of: paths, isPeek: true)
            for path in atHand where users[path] == nil { users[path] = ["an open project"] }
            let found = users
            DispatchQueue.main.async { if self.tagBar.paths == paths { self.tagBar.show(users: found) } }
        }
    }

    /// Dropped on Live or Max, which are still open: perhaps in a project that has not been saved, and that no search can find.
    private func isInOtherHands(_ path: String) -> Bool {
        guard let date = carried[path] else { return false }
        return NSWorkspace.shared.runningApplications.contains { app in
            let id = app.bundleIdentifier?.lowercased() ?? ""
            return (id.hasPrefix("com.ableton.live") || id.hasPrefix("com.cycling74.max")) && app.launchDate ?? .distantPast < date
        }
    }

    private func tag(_ items: [TagEdit.Item], renamesUsed: Bool) {
        guard !items.isEmpty else { return }
        guard items.count > 200, let window else { return write(items, renamesUsed: renamesUsed) }
        let alert = NSAlert()
        alert.messageText = "Change the tags of \(items.count.formatted()) sounds?"
        alert.informativeText = "Their files are renamed. ⌘Z brings the names back."
        alert.addButton(withTitle: "Change Tags")
        alert.addButton(withTitle: "Cancel")
        // Not now: the field may be in the middle of giving up the keyboard.
        DispatchQueue.main.async {
            alert.beginSheetModal(for: window) { answer in
                if answer == .alertFirstButtonReturn { return self.write(items, renamesUsed: renamesUsed) }
                self.tagBar.show(TagEdit([])) // forget what was typed
                self.showTags()
            }
        }
    }

    private func write(_ items: [TagEdit.Item], renamesUsed: Bool = false, then finish: (() -> Void)? = nil) {
        for item in items { pending[item.path] = item.tags }
        showTags()
        sayIfSlow { items.contains { self.pending[$0.path] == $0.tags } }
        let used = Set(items.map(\.path).filter(isInOtherHands))
        files.apply(items, used: used, renamesUsed: renamesUsed) { [weak self] outcome in
            guard let self else { return }
            for item in items where self.pending[item.path] == item.tags { self.pending[item.path] = nil }
            finish?()
            let count = outcome.changes.count
            self.tagged(outcome, message: count > 1 ? "Tagged \(count.formatted()) sounds" + (outcome.kept > 0 ? ", \(outcome.kept) kept their name" : "") : nil)
        }
    }

    /// Everything that knew these sounds by their path learns the new one.
    private func tagged(_ outcome: FileHistory.Outcome, message: String?) {
        canUndoFiles = outcome.canUndo
        let names = Dictionary(outcome.changes.filter { $0.from != $0.to }.map { ($0.from, $0.to) }, uniquingKeysWith: { _, last in last })
        if let path = player.path, let new = names[path] { player.moved(to: new) }
        if let path = editor.path, let new = names[path] { editor.moved(to: new); sharpen(new) }
        for (old, new) in names {
            if let draft = drafts.removeValue(forKey: old) { drafts[new] = draft }
            if let date = carried.removeValue(forKey: old) { carried[new] = date }
            sticky.remove(old)
        }
        sticky.formUnion(outcome.changes.map(\.to))
        library.follow(outcome.changes)
        list.follow(names)
        tagBar.follow(names)
        if let problem = outcome.problem {
            tagBar.showProblem(outcome.failed > 1 ? "\(outcome.failed.formatted()) sounds could not be tagged. \(problem)" : problem)
        }
        showTags()
        peek()
        showPlayer()
        if let message { say(message) }
    }

    @objc func editTags(_ sender: Any?) {
        closeEditor()
        tagBar.focus()
    }

    private func renameTag(_ tag: String) {
        guard let window else { return }
        let sounds = library.sounds.values.filter { $0.tags.contains(tag) }
        let field = NSTextField(string: tag)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        let alert = NSAlert()
        alert.messageText = "Rename the tag “\(tag)”"
        alert.informativeText = "On \(sounds.count == 1 ? "1 sound" : "\(sounds.count.formatted()) sounds"), whose files are renamed too. With the name of another tag, the two become one."
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard let self, answer == .alertFirstButtonReturn, let new = SoundName.tags(fromInput: field.stringValue).first, new != tag else { return }
            self.write(sounds.map { sound in
                let others = Set(sound.tags).contains(new)
                return TagEdit.Item(path: sound.path, tags: others ? sound.tags.filter { $0 != tag } : sound.tags.map { $0 == tag ? new : $0 })
            }, then: { if self.source == .tag(tag) { self.source = .tag(new) } })
        }
    }

    private func removeTag(_ tag: String) {
        guard let window else { return }
        let sounds = library.sounds.values.filter { $0.tags.contains(tag) }
        let alert = NSAlert()
        alert.messageText = "Remove the tag “\(tag)” from \(sounds.count == 1 ? "1 sound" : "\(sounds.count.formatted()) sounds")?"
        alert.informativeText = "The sounds stay. Only their file names change, and ⌘Z brings the tag back."
        alert.addButton(withTitle: "Remove Tag")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] answer in
            if answer == .alertFirstButtonReturn { self?.write(sounds.map { TagEdit.Item(path: $0.path, tags: $0.tags.filter { $0 != tag }) }) }
        }
    }

    // MARK: Light and dark

    private func lookChanged() {
        picture.layer?.contents = Bundle.main.image(forResource: Theme.isDark ? "metal-dark" : "metal")
        func redraw(_ view: NSView) { view.needsDisplay = true; view.subviews.forEach(redraw) }
        if let root = window?.contentView { redraw(root) }
    }

    @objc func toggleLook(_ sender: Any?) { Theme.look = Theme.isDark ? .light : .dark }
    @objc func changeLook(_ sender: NSMenuItem) { Theme.look = Theme.Look(rawValue: sender.tag) ?? .light }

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

    /// A new order starts in its usual direction.
    @objc func changeOrder(_ sender: NSMenuItem) { sort(by: Order(rawValue: sender.tag) ?? .modified, isReversed: false) }
    @objc func changeDirection(_ sender: NSMenuItem) { sort(by: order, isReversed: sender.tag == 1) }

    private func sort(by order: Order, isReversed: Bool) {
        self.order = order
        self.isReversed = isReversed
        UserDefaults.standard.set(order.rawValue, forKey: "order")
        UserDefaults.standard.set(isReversed, forKey: "orderReversed")
        list.show(order: order, isReversed: isReversed)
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
        case #selector(changeDirection(_:)):
            item.title = item.tag == 0 ? order.directions.0 : order.directions.1
            item.state = (item.tag == 1) == isReversed ? .on : .off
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
        case #selector(changeLook(_:)): item.state = item.tag == Theme.look.rawValue ? .on : .off
        case #selector(editTags(_:)): return !tagBar.paths.isEmpty
        case #selector(undoLast(_:)): return window?.attachedSheet == nil && (textToUndo != nil || (isEditing ? editor.canUndo : canUndoFiles))
        default: break
        }
        return true
    }

    // MARK: Search field

    func controlTextDidChange(_ notification: Notification) { sticky = []; filter() }

    /// Return or the down arrow goes from the search straight to the results.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.moveDown(_:)) || command == #selector(NSResponder.insertNewline(_:)) else { return false }
        list.focus()
        return true
    }
}
