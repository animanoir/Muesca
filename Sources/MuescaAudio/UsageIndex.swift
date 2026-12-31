import Foundation
import MuescaCore

/// Which Ableton Live Sets and Max patches on this Mac use a sound. Renaming it would break them.
///
/// Every document is opened once and what it mentions is remembered on disk, so asking again only looks at the ones that changed.
public final class UsageIndex: @unchecked Sendable {
    private struct Document: Codable {
        var modified: Double
        var mentions: Mentions
    }

    private let queue = DispatchQueue(label: "muesca.usage", qos: .utility)
    private let cache: URL?
    private let find: () -> [String]
    private var documents: [String: Document] = [:]
    private var byPath: [String: [String]] = [:]
    private var byName: [String: [String]] = [:]
    private var lastLook = Date.distantPast

    public init(cache: URL?, find: @escaping () -> [String] = UsageIndex.spotlight) {
        self.cache = cache
        self.find = find
        queue.async {
            guard let data = cache.flatMap({ try? Data(contentsOf: $0) }) else { return }
            self.documents = (try? PropertyListDecoder().decode([String: Document].self, from: data)) ?? [:]
        }
    }

    /// Gets ready in the background, so that the first question is answered at once.
    public func prepare() { queue.async { self.look() } }

    /// For each path that is used, the names of the documents that use it. Waits for the answer: not for the main thread.
    /// `isPeek`: good enough to show, without looking again for documents saved a moment ago.
    public func users(of paths: [String], isPeek: Bool = false) -> [String: [String]] {
        queue.sync {
            if !isPeek || lastLook == .distantPast { look() }
            var out: [String: [String]] = [:]
            for path in paths {
                let key = path.precomposedStringWithCanonicalMapping
                let found = Set(byPath[key] ?? []).union(byName[(key as NSString).lastPathComponent] ?? [])
                if !found.isEmpty { out[path] = found.sorted() }
            }
            return out
        }
    }

    private func look() {
        guard lastLook.timeIntervalSinceNow < -10 else { return }
        defer { lastLook = Date() }
        var list = find()
        if list.isEmpty { list = Array(documents.keys) } // Spotlight is off or rebuilding: what we knew is better than nothing
        var current: [String: Document] = [:], pending: [(path: String, modified: Double)] = []
        for path in list {
            guard let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { continue }
            let modified = date.timeIntervalSinceReferenceDate
            if let old = documents[path], old.modified == modified { current[path] = old } else { pending.append((path, modified)) }
        }
        let isNew = !pending.isEmpty || current.count != documents.count
        // A big Set takes a hundred megabytes unzipped: a few at a time.
        let workers = 3, lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: min(workers, pending.count)) { worker in
            for i in stride(from: worker, to: pending.count, by: workers) {
                autoreleasepool {
                    // Not readable now (macOS asks the user before opening some folders): try again next time.
                    guard let mentions = UsageIndex.read(pending[i].path) else { return }
                    lock.withLock { current[pending[i].path] = Document(modified: pending[i].modified, mentions: mentions) }
                }
            }
        }
        documents = current
        if isNew || byPath.isEmpty && byName.isEmpty {
            byPath = [:]
            byName = [:]
            for (path, document) in documents {
                let name = (path as NSString).lastPathComponent
                for path in document.mentions.paths { byPath[path, default: []].append(name) }
                for file in document.mentions.names { byName[file, default: []].append(name) }
            }
        }
        if isNew, let cache {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try? encoder.encode(documents).write(to: cache, options: .atomic)
        }
    }

    private static func read(_ path: String) -> Mentions? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return path.hasSuffix(".maxpat") ? Mentions.max(data) : unzip(data).map(Mentions.live) ?? Mentions()
    }

    /// Spotlight knows where they all are.
    public static func spotlight() -> [String] {
        let search = Process(), pipe = Pipe()
        search.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        search.arguments = ["-0", "kMDItemFSName == '*.als' || kMDItemFSName == '*.maxpat'"]
        search.standardOutput = pipe
        search.standardError = FileHandle.nullDevice
        guard (try? search.run()) != nil else { return [] }
        let list = pipe.fileHandleForReading.readDataToEndOfFile()
        search.waitUntilExit()
        // Live keeps old copies of every Set in Backup, and Max comes with thousands of examples. Nobody works on those.
        let skipped = ["/Backup/", "/Applications/", "/Library/", "/Packages/", "/Factory Packs/", "/.Trash/"]
        return list.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }.filter { path in !skipped.contains(where: path.contains) }
    }

    /// An `.als` is gzip: a header, raw deflate and 8 bytes of checksum. Foundation only undoes the middle part.
    static func unzip(_ data: Data) -> Data? {
        let bytes = [UInt8](data.prefix(1024))
        guard data.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B else { return nil }
        let flags = bytes[3]
        var start = 10
        if flags & 4 != 0 { start += 2 + Int(bytes[10]) + Int(bytes[11]) << 8 }
        for flag in [8, 16] as [UInt8] where flags & flag != 0 { // name and comment, both end in zero
            guard start < bytes.count, let end = bytes[start...].firstIndex(of: 0) else { return nil }
            start = end + 1
        }
        if flags & 2 != 0 { start += 2 }
        guard start < data.count - 8 else { return nil }
        return try? (data.subdata(in: data.startIndex + start..<data.endIndex - 8) as NSData).decompressed(using: .zlib) as Data
    }
}
