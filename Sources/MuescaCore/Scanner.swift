import Foundation

public struct FileStamp: Equatable, Sendable {
    public let path: String
    public let size: Int64
    public let modified: Double
    public let created: Double
    /// Only filled in for new and changed files: reading it takes one more trip to the disk.
    public var ownTags: [String]?

    public init(path: String, size: Int64, modified: Double, created: Double = 0) {
        self.path = path
        self.size = size
        self.modified = modified
        self.created = created
    }

    init(_ url: URL, _ values: URLResourceValues) {
        self.init(path: url.path, size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0, created: values.creationDate?.timeIntervalSince1970 ?? 0)
    }
}

public struct ScanResult: Sendable {
    public var files: [FileStamp] = []
    /// Directories we could not list. Their sounds are kept: "no permission" is not "deleted".
    public var unreadable: [String] = []
    public init(files: [FileStamp] = [], unreadable: [String] = []) { self.files = files; self.unreadable = unreadable }
}

public struct Changes: Equatable, Sendable {
    public var changed: [FileStamp] = []
    public var removed: [String] = []
    /// The same audio with another creation date, or with one that was not known.
    public var dated: [String: Double] = [:]
    /// Directories where some file is still being written (a running recording). Scan them again shortly.
    public var unsettled: Set<String> = []
    public init() {}
    public var isEmpty: Bool { changed.isEmpty && removed.isEmpty && dated.isEmpty }
}

public enum Scanner {
    /// What Core Audio decodes without extra libraries.
    public static let extensions: Set<String> = ["wav", "wave", "aif", "aiff", "aifc", "caf", "flac", "mp3", "m4a", "aac", "w64", "rf64", "au", "snd"]

    /// Returns nil when the folder itself is unreachable, for example an unplugged drive.
    public static func scan(_ root: String) -> ScanResult? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }

        var keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        #if os(macOS)
        keys.insert(.ubiquitousItemDownloadingStatusKey)
        #endif
        var result = ScanResult()
        let failures = Failures()
        guard let walker = FileManager.default.enumerator(
            at: URL(fileURLWithPath: root, isDirectory: true),
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, _ in failures.paths.append(url.path); return true }
        ) else { return nil }

        for case let url as URL in walker where extensions.contains(url.pathExtension.lowercased()) {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            #if os(macOS)
            // Opening a file that lives only in iCloud would download it, and so would indexing a whole folder of them.
            if values.ubiquitousItemDownloadingStatus == .notDownloaded { continue }
            #endif
            result.files.append(FileStamp(url, values))
        }
        result.unreadable = failures.paths
        if failures.paths.contains(where: { $0 == root }) { return nil }
        return result
    }

    private final class Failures { var paths: [String] = [] }

    /// What changed in one directory of the folder `root`, so a new recording does not cost a scan of everything.
    /// Returns nil when `root` itself is unreachable.
    public static func update(known: [String: Sound], directory: String, root: String) -> Changes? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        // A scan of `root` skips hidden directories and packages, so a scan that starts inside one must not add its files.
        var parent = directory
        while parent != root {
            guard Folders.contains(root, parent) else { return Changes() }
            if (parent as NSString).lastPathComponent.hasPrefix(".") { return Changes() }
            #if os(macOS)
            if (try? URL(fileURLWithPath: parent).resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { return Changes() }
            #endif
            parent = (parent as NSString).deletingLastPathComponent
        }
        if let found = scan(directory) {
            var out = changes(known: known, root: directory, found: found)
            for i in out.changed.indices { out.changed[i].ownTags = OwnTags.read(out.changed[i].path) }
            return out
        }
        if directory == root { return nil }
        // Gone is not the same as not allowed to look.
        return FileManager.default.fileExists(atPath: directory) ? Changes() : changes(known: known, root: directory, found: ScanResult())
    }

    /// One file, described exactly as a scan would.
    public static func stamp(_ url: URL) -> FileStamp? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey]) else { return nil }
        var stamp = FileStamp(url, values)
        stamp.ownTags = OwnTags.read(stamp.path)
        return stamp
    }

    /// Compares a scan of `root` with what the library knows. Pure, so every case is testable.
    public static func changes(known: [String: Sound], root: String, found: ScanResult, now: Double = Date().timeIntervalSince1970) -> Changes {
        var out = Changes()
        var present = Set<String>(minimumCapacity: found.files.count)
        for file in found.files {
            present.insert(file.path)
            if let old = known[file.path], old.size == file.size, old.modified == file.modified {
                if old.created != file.created { out.dated[file.path] = file.created }
                continue
            }
            // abs: a clock that runs ahead (network drives) must not hide a file for good
            if abs(now - file.modified) < 2 { out.unsettled.insert((file.path as NSString).deletingLastPathComponent); continue }
            out.changed.append(file)
        }
        for path in known.keys where Folders.contains(root, path) && !present.contains(path) {
            if found.unreadable.contains(where: { Folders.contains($0, path) }) { continue }
            out.removed.append(path)
        }
        return out
    }
}

public enum Folders {
    /// The path without symbolic links, as the file system reports it when scanning and when something changes.
    /// Not `resolvingSymlinksInPath`: that one turns /private/tmp into /tmp, and no scanned path would match.
    public static func canonical(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    public static func contains(_ folder: String, _ path: String) -> Bool {
        let a = folder.utf8, b = path.utf8
        guard b.count > a.count, b.starts(with: a) else { return false }
        return folder == "/" || b[b.index(b.startIndex, offsetBy: a.count)] == UInt8(ascii: "/")
    }

    /// Where a sound lives, seen from the library: "sonidos / kits / 808".
    public static func place(of path: String, in folders: [String]) -> String {
        let directory = (path as NSString).deletingLastPathComponent
        // The shortest one that holds it, to show the whole way down.
        guard let root = folders.filter({ contains($0, path) }).min(by: { $0.utf8.count < $1.utf8.count }) else { return directory }
        let inside = directory.utf8.count > root.utf8.count ? directory.dropFirst(root.count).split(separator: "/").map(String.init) : []
        return ([(root as NSString).lastPathComponent] + inside).joined(separator: " / ")
    }
}
