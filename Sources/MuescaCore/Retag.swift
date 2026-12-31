import Foundation

/// Tags written inside the file, as an extended attribute, for files that something else looks up by name.
/// They stay with the file when it is moved, and the audio is not touched.
public enum OwnTags {
    static func split(_ text: String) -> [String] { text.split(separator: ",").map(String.init) }

    #if canImport(Darwin)
    private static let key = "xyz.animanoir.muesca.tags"

    public static func read(_ path: String) -> [String]? {
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = getxattr(path, key, &bytes, bytes.count, 0, 0)
        return count < 0 ? nil : split(String(decoding: bytes[..<count], as: UTF8.self))
    }

    /// nil removes them, so that the ones in the name count again.
    public static func write(_ tags: [String]?, to path: String) throws {
        let result: Int32
        if let tags {
            let bytes = Array(tags.joined(separator: ",").utf8)
            result = setxattr(path, key, bytes, bytes.count, 0, 0)
        } else {
            guard read(path) != nil else { return }
            result = removexattr(path, key, 0)
        }
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    #else
    // Muesca is for macOS. This only lets the rest of the core be tested on other systems.
    public static func read(_ path: String) -> [String]? { nil }
    public static func write(_ tags: [String]?, to path: String) throws { if tags != nil { throw CocoaError(.featureUnsupported) } }
    #endif
}

/// One change of tags, already done, with what it takes to undo it.
public struct Retag: Equatable, Sendable {
    public let from: String
    public let to: String
    /// Tags inside the file.
    public let before: [String]?
    public let after: [String]?

    public init(from: String, to: String, before: [String]?, after: [String]?) {
        self.from = from
        self.to = to
        self.before = before
        self.after = after
    }

    public enum Failure: LocalizedError, Equatable {
        case taken(String), tooLong
        public var errorDescription: String? {
            switch self {
            case .taken(let name): "There is already a file called \(name)"
            case .tooLong: "Too many tags: the file name would be longer than macOS allows"
            }
        }
    }

    /// Writes the tags in the file name. With `keepsName` they go inside the file and the name stays as it is.
    public static func apply(_ tags: [String], to path: String, keepsName: Bool) throws -> Retag {
        let folder = (path as NSString).deletingLastPathComponent
        var name = SoundName(fileName: (path as NSString).lastPathComponent)
        let before = OwnTags.read(path)
        if keepsName {
            let after = tags == name.tags ? nil : tags
            try OwnTags.write(after, to: path)
            return Retag(from: path, to: path, before: before, after: after)
        }
        name.tags = tags
        guard name.fileName.utf8.count <= 255 else { throw Failure.tooLong }
        let target = (folder as NSString).appendingPathComponent(name.fileName)
        try move(path, to: target)
        try OwnTags.write(nil, to: target)
        return Retag(from: path, to: target, before: before, after: nil)
    }

    /// Puts everything back. The result undoes the undoing.
    public func undone() throws -> Retag {
        try Retag.move(to, to: from)
        try OwnTags.write(before, to: from)
        return Retag(from: to, to: from, before: after, after: before)
    }

    private static func move(_ path: String, to target: String) throws {
        guard path != target else { return }
        try rename(path, target)
        // Live finds its analysis of the sample by name.
        if FileManager.default.fileExists(atPath: path + ".asd") { try? rename(path + ".asd", target + ".asd") }
    }

    /// Never overwrites. Not `moveItem`, which writes accents in another form: the library would take it for another file.
    private static func rename(_ path: String, _ target: String) throws {
        let taken = Failure.taken((target as NSString).lastPathComponent)
        guard !FileManager.default.fileExists(atPath: target) else { throw taken }
        #if canImport(Darwin)
        if renamex_np(path, target, UInt32(RENAME_EXCL)) == 0 { return }
        if errno == EEXIST { throw taken }
        // Some external drives cannot check and rename in one step.
        guard errno == ENOTSUP || errno == EINVAL, Darwin.rename(path, target) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        #else
        try FileManager.default.moveItem(atPath: path, toPath: target)
        #endif
    }
}
