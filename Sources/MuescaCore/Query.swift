import Foundation

public enum Source: Hashable, Sendable {
    case all, untagged
    case folder(String)
    case tag(String)
}

public enum Order: Int, CaseIterable, Sendable {
    case newest, name, duration
}

/// "metal -loud" finds sounds with "metal" and without "loud".
public struct Query: Equatable, Sendable {
    public var source: Source
    private let include: [String]
    private let exclude: [String]

    public init(source: Source = .all, text: String = "") {
        self.source = source
        let words = Sound.fold(text).split(separator: " ").map(String.init)
        include = words.filter { !$0.hasPrefix("-") }
        exclude = words.filter { $0.hasPrefix("-") && $0.count > 1 }.map { String($0.dropFirst()) }
    }

    public func matches(_ sound: Sound) -> Bool {
        switch source {
        case .all: break
        case .untagged: if !sound.name.tags.isEmpty { return false }
        case .folder(let path): if !Folders.contains(path, sound.path) { return false }
        case .tag(let tag): if !sound.name.tags.contains(tag) { return false }
        }
        return include.allSatisfy(sound.searchKey.contains) && !exclude.contains(where: sound.searchKey.contains)
    }

    public func run(_ sounds: some Sequence<Sound>, order: Order) -> [Sound] {
        let hits = sounds.filter(matches)
        switch order {
        // Ties fall back to the path so rows never swap places between two refreshes.
        case .newest: return hits.sorted { ($0.modified, $1.path) > ($1.modified, $0.path) }
        case .duration: return hits.sorted { ($0.info?.duration ?? 0, $0.path) < ($1.info?.duration ?? 0, $1.path) }
        case .name:
            return hits.sorted {
                let order = $0.name.base.localizedStandardCompare($1.name.base)
                return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
            }
        }
    }
}
