#if canImport(Darwin)
import Foundation

/// A sound that went to the Trash, with what it takes to bring it back.
/// Where there is no Trash (some network drives) it fails: Muesca never deletes for good.
///
/// macOS can let an app put files in the Trash and then not let it touch them there. So a second name for the same data
/// is kept aside, which takes no space, until this object goes away.
public final class Trashed: @unchecked Sendable {
    public let path: String
    /// The sound, and Live's analysis of it when there is one, which means nothing without the sound.
    private var pieces: [(path: String, place: String, spare: String?)] = []
    private let folder: URL?

    public enum Failure: LocalizedError, Equatable {
        case locked(String), gone(String)
        public var errorDescription: String? {
            switch self {
            case .locked(let name): "macOS does not let Muesca take \(name) out of the Trash. Drag it back from there in Finder"
            case .gone(let name): "\(name) is no longer in the Trash"
            }
        }
    }

    public init(_ path: String) throws {
        self.path = path
        // On the same disk as the sound: the only place where a second name is possible.
        folder = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: URL(fileURLWithPath: path), create: true)
        try trash(path)
        if FileManager.default.fileExists(atPath: path + ".asd") { try? trash(path + ".asd") }
    }

    deinit { if let folder { try? FileManager.default.removeItem(at: folder) } }

    private func trash(_ path: String) throws {
        var spare = folder?.appendingPathComponent("\(pieces.count)").path
        // A clone is independent of the original. Older disk formats only have links, and FAT has neither.
        if let copy = spare, clonefile(path, copy, 0) != 0, link(path, copy) != 0 { spare = nil }
        var place: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &place)
        pieces.append((path, place?.path ?? "", spare))
    }

    public func restore() throws {
        try restore(pieces[0])
        for piece in pieces.dropFirst() { try? restore(piece) }
    }

    private func restore(_ piece: (path: String, place: String, spare: String?)) throws {
        do { try Retag.rename(piece.place, piece.path) } catch let error as POSIXError {
            // Not there any more, or out of reach.
            if let spare = piece.spare, (try? Retag.rename(spare, piece.path)) != nil { return }
            let name = (piece.path as NSString).lastPathComponent
            switch error.code {
            case .EPERM, .EACCES: throw Failure.locked(name)
            case .ENOENT: throw Failure.gone(name)
            default: throw error
            }
        }
    }
}
#endif
