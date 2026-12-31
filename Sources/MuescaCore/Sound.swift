import Foundation

/// What reading the audio itself tells us. Computed once per file version, then kept in the database.
public struct AudioInfo: Equatable, Sendable {
    public var duration: Double
    public var sampleRate: Double
    public var channels: Int
    /// `PeakBuilder.columns` values from 0 to 255, or empty when the file could not be decoded.
    public var peaks: [UInt8]

    public init(duration: Double, sampleRate: Double, channels: Int, peaks: [UInt8]) {
        self.duration = duration
        self.sampleRate = sampleRate
        self.channels = channels
        self.peaks = peaks
    }

    /// Stored like any other result, so a broken file is not retried on every launch.
    public static let unreadable = AudioInfo(duration: 0, sampleRate: 0, channels: 0, peaks: [])
    public var isReadable: Bool { !peaks.isEmpty }
}

public struct Sound: Equatable, Sendable {
    public let path: String
    public let size: Int64
    public let modified: Double
    public let name: SoundName
    /// Name, tags and parent folder, without case or accents.
    public let searchKey: String
    public var info: AudioInfo?

    public init(path: String, size: Int64, modified: Double, info: AudioInfo? = nil) {
        self.path = path
        self.size = size
        self.modified = modified
        self.info = info
        let ns = path as NSString
        name = SoundName(fileName: ns.lastPathComponent)
        let parent = (ns.deletingLastPathComponent as NSString).lastPathComponent
        searchKey = Sound.fold(ns.lastPathComponent + " " + parent)
    }

    public init(_ stamp: FileStamp) {
        self.init(path: stamp.path, size: stamp.size, modified: stamp.modified)
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: false) }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
