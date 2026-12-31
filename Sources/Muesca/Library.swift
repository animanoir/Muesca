import AppKit
import MuescaAudio
import MuescaCore

/// The folders and every sound in them. Lives on the main thread; scanning, reading audio and SQLite do not.
@MainActor
final class Library {
    private(set) var folders: [String]
    private(set) var sounds: [String: Sound] = [:]
    /// Folders that cannot be reached now (unplugged drive, no permission). Their sounds stay listed.
    private(set) var offline: Set<String> = []
    private(set) var isLoaded = false

    /// Sounds or folders appeared, changed or went away.
    var onChange: () -> Void = {}
    /// The audio of these paths was just read: only their drawing changed.
    var onInfo: (Set<String>) -> Void = { _ in }

    /// Sounds whose waveform is still to be read.
    var reading: Int { waiting.count + active.count }
    /// While true no new file is read, so that opening a sound to play it has the disk and the decoders for itself.
    var isYielding = false { didSet { if !isYielding { readNext() } } }

    private let store: Store
    /// Only for waveforms, from the main thread: one takes some microseconds.
    private let reader: Store
    private let storeQueue = DispatchQueue(label: "muesca.store", qos: .utility)
    private let scanQueue = DispatchQueue(label: "muesca.scan", qos: .userInitiated)
    private let readQueue = DispatchQueue(label: "muesca.read", qos: .utility, attributes: .concurrent)
    private let readers = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount / 2))
    private var watcher: FolderWatcher?
    private var scanning: Set<String> = []
    private var scanAgain: Set<String> = []

    private var waiting: Set<String> = []
    private var active: Set<String> = []
    /// Both are taken from the end. A path can be in the two lists: `waiting` says whether it still counts.
    private var backlog: [String] = []
    private var urgent: [String] = []
    private var finished: Set<String> = []
    /// Waveforms on their way to the database, and the ones seen lately.
    private var unsaved: [String: [UInt8]] = [:]
    private var recent: [String: [UInt8]] = [:]

    init(at url: URL) throws {
        store = try Store(url: url)
        reader = try Store(url: url, readOnly: true)
        folders = try store.folders()
    }

    func start() {
        watcher = FolderWatcher { [weak self] paths in self?.filesChanged(at: paths) }
        watcher?.watch(folders)
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(drivesChanged), name: name, object: nil)
        }
        let store = store
        storeQueue.async(qos: .userInitiated) {
            var saved: [Sound] = []
            do { saved = try store.sounds() } catch { NSLog("Muesca library: \(error)") } // the scan finds them again
            let sounds = Dictionary(saved.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            DispatchQueue.main.async {
                self.sounds = sounds
                self.isLoaded = true
                self.onChange()
                self.folders.forEach(self.refresh)
            }
        }
    }

    /// Empty while it has not been read, and when it cannot be.
    func peaks(_ path: String) -> [UInt8] {
        if let peaks = unsaved[path] ?? recent[path] { return peaks }
        let peaks = (try? reader.peaks(path)) ?? []
        if recent.count > 300 { recent = [:] }
        if !peaks.isEmpty { recent[path] = peaks }
        return peaks
    }

    /// Files that the app itself has just written: no need to wait for a scan to find them.
    func take(_ urls: [URL]) {
        let new = urls.compactMap(Scanner.stamp).map(Sound.init)
        put(new)
        write { try $0.save(new) }
        read(new)
        onChange()
    }

    /// Files that the app has just renamed or tagged. Everything known about them comes along, so nothing is read again.
    func follow(_ changes: [Retag]) {
        var unread: [Sound] = []
        for change in changes {
            let (from, to) = (change.from, change.to)
            guard let sound = sounds.removeValue(forKey: from)?.retagged(change) else { continue }
            sounds[to] = sound
            if from != to {
                if let peaks = unsaved.removeValue(forKey: from) { unsaved[to] = peaks }
                if let peaks = recent.removeValue(forKey: from) { recent[to] = peaks }
                if finished.remove(from) != nil { finished.insert(to) }
                waiting.remove(from)
            }
            if sound.info == nil { unread.append(sound) } // also when it was half read: that result belongs to a name that is gone
        }
        write({ try $0.move(changes) }, then: {
            for change in changes where !self.finished.contains(change.to) { self.unsaved[change.to] = nil }
        })
        read(unread)
        onChange()
    }

    /// Files that the app has just sent to the Trash.
    func forget(_ paths: [String]) {
        for path in paths {
            sounds[path] = nil
            recent[path] = nil
            unsaved[path] = nil
            finished.remove(path)
        }
        waiting.subtract(paths)
        write { try $0.remove(paths) }
        onChange()
    }

    private func put(_ list: [Sound]) {
        for sound in list {
            sounds[sound.path] = sound
            recent[sound.path] = nil
            unsaved[sound.path] = nil
        }
    }

    // MARK: Folders

    func add(_ urls: [URL]) {
        var added: [String] = []
        for url in urls {
            let path = Folders.canonical(url.path)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue, !folders.contains(path) else { continue }
            folders.append(path)
            added.append(path)
        }
        guard !added.isEmpty else { return }
        foldersChanged()
        added.forEach(refresh)
    }

    /// Forgets the folder. Never touches the files.
    func remove(_ folder: String) {
        guard isLoaded else { return }
        folders.removeAll { $0 == folder }
        offline.remove(folder)
        // A sound can still belong to another folder that contains this one.
        let gone = sounds.keys.filter { path in !folders.contains { Folders.contains($0, path) } }
        gone.forEach { sounds[$0] = nil }
        waiting.subtract(gone)
        write { try $0.remove(gone) }
        foldersChanged()
    }

    private func foldersChanged() {
        let list = folders
        write { try $0.setFolders(list) }
        watcher?.watch(list)
        onChange()
    }

    // MARK: Scanning

    @objc private func drivesChanged() {
        watcher?.watch(folders)
        folders.forEach(refresh)
    }

    /// Only the directories that changed are scanned again, not the whole library.
    private func filesChanged(at paths: [String]) {
        let changed = Set(paths.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 })
        for folder in folders {
            if changed.contains(where: { $0 == folder || Folders.contains($0, folder) }) { refresh(folder); continue }
            let inside = changed.filter { Folders.contains(folder, $0) }
            if inside.count > 40 { refresh(folder); continue }
            for directory in inside where !inside.contains(where: { Folders.contains($0, directory) }) { scan(directory, in: folder) }
        }
    }

    func refresh(_ folder: String) { scan(folder, in: folder) }

    private func scan(_ directory: String, in folder: String) {
        guard isLoaded else { return } // everything is scanned after loading
        guard scanning.insert(directory).inserted else { scanAgain.insert(directory); return }
        let known = sounds
        scanQueue.async {
            let changes = Scanner.update(known: known, directory: directory, root: folder)
            DispatchQueue.main.async { self.apply(changes, to: directory, in: folder) }
        }
    }

    private func apply(_ changes: Changes?, to directory: String, in folder: String) {
        scanning.remove(directory)
        guard folders.contains(folder) else { return }
        if let changes {
            let returned = offline.remove(folder) != nil
            // What the app itself renamed while this scan was running is already here, with its waveform.
            let fresh = changes.changed.map(Sound.init).filter { new in
                sounds[new.path].map { $0.size != new.size || $0.modified != new.modified || $0.ownTags != new.ownTags } ?? true
            }
            put(fresh)
            for path in changes.removed { sounds[path] = nil }
            for (path, created) in changes.dated { sounds[path]?.created = created }
            waiting.subtract(changes.removed)
            if !changes.isEmpty {
                write { try $0.save(fresh); try $0.remove(changes.removed); try $0.date(changes.dated) }
            }
            // A full scan also picks up what an earlier session left unread.
            read(directory == folder ? sounds.values.filter { $0.info == nil && Folders.contains(folder, $0.path) } : fresh)
            for place in changes.unsettled {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.scan(place, in: folder) }
            }
            if returned || !changes.isEmpty { onChange() }
        } else if offline.insert(folder).inserted {
            onChange()
        }
        if scanAgain.remove(directory) != nil { scan(directory, in: folder) }
    }

    // MARK: Reading audio

    /// What is on screen goes before everything else, in this order.
    func readFirst(_ paths: [String]) {
        urgent = paths.reversed().filter(waiting.contains)
        readNext()
    }

    private func read(_ list: [Sound]) {
        let new = list.filter { !active.contains($0.path) && waiting.insert($0.path).inserted }
        backlog += new.sorted { $0.modified < $1.modified }.map(\.path) // newest first, like the list
        readNext()
    }

    private func readNext() {
        while !isYielding {
            // Two places are kept for what is on screen, in case the rest are busy with hour long takes.
            let isUrgent = !urgent.isEmpty
            guard active.count < readers + (isUrgent ? 2 : 0), let path = urgent.popLast() ?? backlog.popLast() else { return }
            guard waiting.remove(path) != nil, let sound = sounds[path] else { continue }
            active.insert(path)
            readQueue.async(qos: isUrgent ? .userInitiated : .utility) {
                let (info, peaks) = autoreleasepool { AudioProbe.read(sound.url) }
                // A drive pulled out half way is not a broken file: leave it for the next scan.
                let reachable = info.isReadable || FileManager.default.isReadableFile(atPath: path)
                DispatchQueue.main.async { self.finish(sound, reachable ? info : nil, peaks) }
            }
        }
    }

    private func finish(_ sound: Sound, _ info: AudioInfo?, _ peaks: [UInt8]) {
        active.remove(sound.path)
        if let info, let current = sounds[sound.path] {
            if current.size == sound.size, current.modified == sound.modified {
                sounds[sound.path]?.info = info
                unsaved[sound.path] = peaks
                if finished.isEmpty {
                    // One screen update and one transaction for everything that ends within this window.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.flush() }
                }
                finished.insert(sound.path)
            } else {
                read([current]) // it changed while we were reading it
            }
        }
        readNext()
    }

    private func flush() {
        let paths = finished
        finished = []
        let done = paths.compactMap { sounds[$0] }
        let peaks = unsaved.filter { paths.contains($0.key) }
        write({ try $0.save(done, peaks: peaks) }, then: {
            for (path, saved) in peaks where self.unsaved[path] == saved { self.unsaved[path] = nil }
        })
        onInfo(paths)
    }

    private func write(_ work: @escaping (Store) throws -> Void, then finish: (@MainActor () -> Void)? = nil) {
        let store = store
        storeQueue.async {
            do { try work(store) } catch { NSLog("Muesca library: \(error)") }
            if let finish { DispatchQueue.main.async { finish() } }
        }
    }
}

/// Tells when something changes inside the folders, without polling.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: @MainActor ([String]) -> Void

    init(onChange: @escaping @MainActor ([String]) -> Void) { self.onChange = onChange }
    deinit { stop() }

    func watch(_ paths: [String]) {
        stop()
        guard !paths.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, eventPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<NSArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
            MainActor.assumeIsolated { watcher.onChange(paths) } // the stream runs on the main queue
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1, flags) else { return }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    private func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}
