import Foundation

public enum Source: Hashable, Sendable {
    case all, untagged
    case folder(String)
    case tag(String)
}

public enum Order: Int, CaseIterable, Sendable {
    // In the order of the menu. The numbers are saved in the preferences.
    case created = 3, modified = 0, name = 1, duration = 2
}

/// "metal -loud" finds sounds with "metal" and without "loud".
public struct Query: Equatable, Sendable {
    public var source: Source
    private let include: [[UInt8]]
    private let exclude: [[UInt8]]

    public init(source: Source = .all, text: String = "") {
        self.source = source
        let words = Sound.fold(text).split(separator: " ").map(String.init)
        include = words.filter { !$0.hasPrefix("-") }.map { Array($0.utf8) }
        exclude = words.filter { $0.hasPrefix("-") && $0.count > 1 }.map { Array($0.utf8.dropFirst()) }
    }

    public func matches(_ sound: Sound) -> Bool {
        switch source {
        case .all: break
        case .untagged: if !sound.tags.isEmpty { return false }
        case .folder(let path): if !Folders.contains(path, sound.path) { return false }
        case .tag(let tag): if !sound.tags.contains(tag) { return false }
        }
        if include.isEmpty && exclude.isEmpty { return true }
        // Bytes instead of `String.contains`: this runs for every sound on every key press.
        var key = sound.searchKey
        return key.withUTF8 { key in
            guard let start = key.baseAddress else { return include.isEmpty }
            func has(_ word: [UInt8]) -> Bool { memmem(start, key.count, word, word.count) != nil }
            return include.allSatisfy(has) && !exclude.contains(where: has)
        }
    }

    /// The paths that match, in the order they come. `also` are kept in any case.
    public func filter(_ sounds: [Sound], also: Set<String> = []) -> [String] {
        var out: [String] = []
        for sound in sounds where matches(sound) || !also.isEmpty && also.contains(sound.path) { out.append(sound.path) }
        return out
    }
}

/// Everything the window shows about the library, worked out away from the main thread.
/// Sorting tens of thousands of names is slow; filtering an already sorted list is not.
public struct Snapshot: Sendable {
    public private(set) var sounds: [Sound] = []
    public private(set) var untagged = 0
    public private(set) var folders: [String: Int] = [:]
    /// Most used first.
    public private(set) var tags: [(name: String, count: Int)] = []

    public init() {}

    public init(_ all: [Sound], folders roots: [String], order: Order, isReversed: Bool = false) {
        var counts: [String: Int] = [:]
        for root in roots { folders[root] = 0 }
        for sound in all {
            if sound.tags.isEmpty { untagged += 1 }
            for tag in sound.tags.count > 1 ? Array(Set(sound.tags)) : sound.tags { counts[tag, default: 0] += 1 }
            for root in roots where Folders.contains(root, sound.path) { folders[root]! += 1 }
        }
        tags = counts.map { (name: $0.key, count: $0.value) }.sorted { ($1.count, $0.name) < ($0.count, $1.name) }
        // Ties fall back to the path so rows never swap places between two refreshes.
        switch order {
        case .created: sounds = all.sorted { $0.created != $1.created ? $0.created > $1.created : $0.path < $1.path }
        case .modified: sounds = all.sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.path < $1.path }
        case .duration:
            sounds = all.sorted {
                let a = $0.info?.duration ?? 0, b = $1.info?.duration ?? 0
                return a != b ? a < b : $0.path < $1.path
            }
        case .name:
            sounds = all.sorted {
                let order = $0.name.base.localizedStandardCompare($1.name.base)
                return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
            }
        }
        if isReversed { sounds.reverse() }
    }
}
