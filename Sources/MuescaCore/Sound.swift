import Foundation

/// What reading the audio itself tells us. Computed once per file version, then kept in the database.
/// The waveform is not here on purpose: with tens of thousands of sounds it is most of the memory, and only a few are on screen.
public struct AudioInfo: Equatable, Sendable {
    public var duration: Double
    public var sampleRate: Double
    public var channels: Int

    public init(duration: Double, sampleRate: Double, channels: Int) {
        self.duration = duration
        self.sampleRate = sampleRate
        self.channels = channels
    }

    /// Stored like any other result, so a broken file is not retried on every launch.
    public static let unreadable = AudioInfo(duration: 0, sampleRate: 0, channels: 0)
    public var isReadable: Bool { duration > 0 }
}

public struct Sound: Equatable, Sendable {
    public let path: String
    public let size: Int64
    public let modified: Double
    /// 0 when it is not known.
    public var created: Double
    public let name: SoundName
    /// Tags kept inside the file instead of in its name. When there are any they count, and those of the name do not.
    public let ownTags: [String]?
    public var tags: [String] { ownTags ?? name.tags }
    /// Name, tags and parent folder, without case or accents.
    public let searchKey: String
    public var info: AudioInfo?

    public init(path: String, size: Int64, modified: Double, created: Double = 0, ownTags: [String]? = nil, info: AudioInfo? = nil) {
        self.path = path
        self.size = size
        self.modified = modified
        self.created = created
        self.ownTags = ownTags
        self.info = info
        let ns = path as NSString
        name = SoundName(fileName: ns.lastPathComponent)
        let parent = (ns.deletingLastPathComponent as NSString).lastPathComponent
        searchKey = Sound.fold(([ns.lastPathComponent, parent] + (ownTags ?? [])).joined(separator: " "))
    }

    public init(_ stamp: FileStamp) {
        self.init(path: stamp.path, size: stamp.size, modified: stamp.modified, created: stamp.created, ownTags: stamp.ownTags)
    }

    /// The same audio after changing its tags.
    public func retagged(_ change: Retag) -> Sound {
        Sound(path: change.to, size: size, modified: modified, created: created, ownTags: change.after, info: info)
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: false) }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
