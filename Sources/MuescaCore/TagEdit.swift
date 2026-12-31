import Foundation

/// Tagging one sound or many at once. With many, the list to edit is what they have in common:
/// adding to it adds to all of them, removing from it removes from all, and the rest of their tags stay.
public struct TagEdit: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var path: String
        public var tags: [String]
        public init(path: String, tags: [String]) { self.path = path; self.tags = tags }
    }

    public var items: [Item]
    /// The tags that all of them have, in the order of the first.
    public let shared: [String]

    public init(_ items: [Item]) {
        self.items = items
        var shared = items.first?.tags ?? []
        for item in items.dropFirst() where !shared.isEmpty { shared.removeAll { !item.tags.contains($0) } }
        self.shared = shared
    }

    public func added(_ typed: [String]) -> [String] { typed.filter { !shared.contains($0) } }
    public func removed(_ typed: [String]) -> [String] { shared.filter { !typed.contains($0) } }

    /// The new tags of each sound, only for the ones that change.
    public func result(_ typed: [String]) -> [Item] {
        let added = added(typed), removed = removed(typed)
        return items.compactMap { item in
            // One sound also takes the order in which the tags were typed.
            let tags = items.count == 1 ? typed : item.tags.filter { !removed.contains($0) } + added.filter { !item.tags.contains($0) }
            return tags == item.tags ? nil : Item(path: item.path, tags: tags)
        }
    }

    // MARK: Text

    /// The word being typed, after the last comma.
    public static func partial(_ text: String) -> String {
        let last = text.lastIndex(of: ",").map { text[text.index(after: $0)...] } ?? text[...]
        return SoundName.tags(fromInput: String(last)).first ?? Sound.fold(last.trimmingCharacters(in: .whitespaces))
    }

    /// The text without that word.
    public static func withoutPartial(_ text: String) -> String { text.lastIndex(of: ",").map { String(text[...$0]) } ?? "" }

    /// Tags to offer: the ones that begin like the word being typed, then the ones that contain it. Without a word, all.
    /// `pool` comes with the most used first, and that order stays within each group.
    public static func suggestions(_ partial: String, from pool: [String]) -> [String] {
        guard !partial.isEmpty else { return pool }
        return pool.filter { $0.hasPrefix(partial) } + pool.filter { !$0.hasPrefix(partial) && $0.contains(partial) }
    }
}
