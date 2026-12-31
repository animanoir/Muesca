#if canImport(Darwin)
import Foundation

/// A sound that went to the Trash, with what it takes to bring it back.
/// Where there is no Trash (some network drives) it fails: Muesca never deletes for good.
public struct Trashed: Sendable {
    public let path: String
    private let place: String
    /// Live's analysis of the sample, which means nothing without it.
    private let analysis: String?

    public enum Failure: LocalizedError, Equatable {
        case locked(String), gone(String)
        public var errorDescription: String? {
            switch self {
            case .locked(let name): "macOS does not let Muesca take \(name) out of the Trash. Drag it back from there in Finder"
            case .gone(let name): "\(name) is no longer in the Trash"
            }
        }
    }

    public static func apply(_ path: String) throws -> Trashed {
        let place = try trash(path), analysis = path + ".asd"
        return Trashed(path: path, place: place, analysis: FileManager.default.fileExists(atPath: analysis) ? try? trash(analysis) : nil)
    }

    public func restore() throws {
        let name = (path as NSString).lastPathComponent
        do { try Retag.rename(place, path) } catch let error as POSIXError {
            switch error.code {
            case .EPERM, .EACCES: throw Failure.locked(name)
            case .ENOENT: throw Failure.gone(name)
            default: throw error
            }
        }
        if let analysis { try? Retag.rename(analysis, path + ".asd") }
    }

    private static func trash(_ path: String) throws -> String {
        var place: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &place)
        return place?.path ?? ""
    }
}
#endif
