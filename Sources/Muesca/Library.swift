import AppKit
import MuescaCore

/// The folders and every sound in them. Lives on the main thread; scanning, reading audio and SQLite do not.
@MainActor
final class Library {
    private(set) var folders: [String]
    private(set) var sounds: [String: Sound]
    /// Folders that cannot be reached now (unplugged drive, no permission). Their sounds stay listed.
    private(set) var offline: Set<String> = []

    /// Sounds or folders appeared, changed or went away.
    var onChange: () -> Void = {}
    /// The audio of these paths was just read: only their drawing changed.
    var onInfo: (Set<String>) -> Void = { _ in }

    var reading: Int { queued.count }

    private let store: Store
    private let storeQueue = DispatchQueue(label: "muesca.store", qos: .utility)
    private let scanQueue = DispatchQueue(label: "muesca.scan", qos: .userInitiated)
    private let readers = OperationQueue()
    private var watcher: FolderWatcher?
    private var scanning: Set<String> = []
    private var scanAgain: Set<String> = []
    private var queued: Set<String> = []
    private var finished: Set<String> = []

    init(store: Store) throws {
        self.store = store
        folders = try store.folders()
        sounds = Dictionary(try store.sounds().map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        readers.qualityOfService = .utility
        readers.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
    }

    func start() {
        watcher = FolderWatcher { [weak self] paths in self?.filesChanged(near: paths) }
        watcher?.watch(folders)
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(drivesChanged), name: name, object: nil)
        }
        folders.forEach(refresh)
        onChange()
    }

    // MARK: Folders

    func add(_ urls: [URL]) {
        var added: [String] = []
        for url in urls {
            let path = url.resolvingSymlinksInPath().path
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
        folders.removeAll { $0 == folder }
        offline.remove(folder)
        // A sound can still belong to another folder that contains this one.
        let gone = sounds.keys.filter { path in !folders.contains { Folders.contains($0, path) } }
        gone.forEach { sounds[$0] = nil }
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

    private func filesChanged(near paths: [String]) {
        for folder in folders where paths.contains(where: { $0 == folder || $0 == folder + "/" || Folders.contains(folder, $0) || Folders.contains($0, folder) }) {
            refresh(folder)
        }
    }

    func refresh(_ folder: String) {
        guard scanning.insert(folder).inserted else { scanAgain.insert(folder); return }
        let known = sounds
        scanQueue.async {
            let changes = Scanner.scan(folder).map { Scanner.changes(known: known, root: folder, found: $0) }
            DispatchQueue.main.async { self.apply(changes, to: folder) }
        }
    }

    private func apply(_ changes: Changes?, to folder: String) {
        scanning.remove(folder)
        guard folders.contains(folder) else { return }
        if let changes {
            let returned = offline.remove(folder) != nil
            let fresh = changes.changed.map(Sound.init)
            for sound in fresh { sounds[sound.path] = sound }
            for path in changes.removed { sounds[path] = nil }
            if !changes.isEmpty {
                write { try $0.save(fresh); try $0.remove(changes.removed) }
            }
            read(sounds.values.filter { $0.info == nil && Folders.contains(folder, $0.path) })
            if changes.unsettled {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.refresh(folder) }
            }
            if returned || !changes.isEmpty { onChange() }
        } else if offline.insert(folder).inserted {
            onChange()
        }
        if scanAgain.remove(folder) != nil { refresh(folder) }
    }

    // MARK: Reading audio

    private func read(_ list: [Sound]) {
        for sound in list where queued.insert(sound.path).inserted {
            readers.addOperation {
                let info = autoreleasepool { AudioProbe.read(sound.url) }
                // A drive pulled out half way is not a broken file: leave it for the next scan.
                let reachable = info.isReadable || FileManager.default.isReadableFile(atPath: sound.path)
                DispatchQueue.main.async { self.finish(sound, reachable ? info : nil) }
            }
        }
    }

    private func finish(_ sound: Sound, _ info: AudioInfo?) {
        queued.remove(sound.path)
        if let info, var current = sounds[sound.path] {
            if current.size == sound.size, current.modified == sound.modified {
                current.info = info
                sounds[sound.path] = current
                finished.insert(sound.path)
            } else {
                read([current]) // it changed while we were reading it
            }
        }
        if finished.count == 1 || queued.isEmpty {
            // One screen update and one transaction for everything that ends within this window.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.flush() }
        }
    }

    private func flush() {
        let paths = finished
        finished = []
        let done = paths.compactMap { sounds[$0] }
        if !done.isEmpty { write { try $0.save(done) } }
        onInfo(paths)
    }

    private func write(_ work: @escaping (Store) throws -> Void) {
        let store = store
        storeQueue.async {
            do { try work(store) } catch { NSLog("Muesca library: \(error)") }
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
