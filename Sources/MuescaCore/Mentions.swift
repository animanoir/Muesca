import Foundation

/// The sound files that a document of another program refers to.
public struct Mentions: Codable, Equatable, Sendable {
    /// Whole paths.
    public private(set) var paths: Set<String> = []
    /// Only a file name: the program looks for it by itself, so any file called like that could be the one.
    public private(set) var names: Set<String> = []

    public init() {}

    private static func isSound(_ text: String) -> Bool { Scanner.extensions.contains((text as NSString).pathExtension.lowercased()) }

    private mutating func add(_ text: String) {
        guard Mentions.isSound(text) else { return }
        // The file system and the document can write "á" in different ways.
        let text = text.precomposedStringWithCanonicalMapping
        // Max writes "Macintosh HD:/Users/…"
        if text.hasPrefix("/") { paths.insert(text) } else if let volume = text.range(of: ":/") { paths.insert("/" + text[volume.upperBound...]) } else { names.insert((text as NSString).lastPathComponent) }
    }

    /// An Ableton Live Set, already unzipped.
    public static func live(_ xml: Data) -> Mentions {
        var out = Mentions()
        for path in values(of: "<Path Value=\"", in: xml) { out.add(path) }
        // Since Live 11 every sample has its path. Older Sets only have the name in plain text.
        if out.paths.isEmpty { for name in values(of: "<Name Value=\"", in: xml) { out.add(name) } }
        return out
    }

    private static func values(of tag: String, in xml: Data) -> Set<String> {
        let tag = Array(tag.utf8)
        var out: Set<String> = []
        xml.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let start = bytes.baseAddress else { return }
            var position = 0
            while let found = memmem(start + position, bytes.count - position, tag, tag.count) {
                let first = UnsafeRawPointer(found) - start + tag.count
                guard let end = bytes[first...].firstIndex(of: UInt8(ascii: "\"")) else { return }
                out.insert(String(decoding: bytes[first..<end], as: UTF8.self))
                position = end
            }
        }
        return Set(out.map {
            !$0.contains("&") ? $0 : $0.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
        })
    }

    /// A Max patch: names can be anywhere in its texts, as in `buffer~ kick "my kick.wav" 1000`.
    public static func max(_ json: Data) -> Mentions {
        var out = Mentions(), text: [UInt8] = []
        var isInside = false, isEscaped = false
        for byte in json {
            if !isInside {
                if byte == UInt8(ascii: "\"") { isInside = true; text.removeAll(keepingCapacity: true) }
            } else if isEscaped {
                isEscaped = false
                text.append(byte)
            } else if byte == UInt8(ascii: "\\") {
                isEscaped = true
            } else if byte == UInt8(ascii: "\"") {
                isInside = false
                // Longer texts are embedded data, not something a person wrote.
                if text.contains(UInt8(ascii: ".")), text.count < 10_000 { out.addWords(String(decoding: text, as: UTF8.self)) }
            } else {
                text.append(byte)
            }
        }
        return out
    }

    private mutating func addWords(_ text: String) {
        if text.hasPrefix("/") || text.contains(":/") || !text.contains(" ") { return add(text) }
        add(text) // a file name with spaces in a field of its own
        for (i, part) in text.split(separator: "\"", omittingEmptySubsequences: false).enumerated() {
            if i % 2 == 1 { add(String(part)) } else { part.split(whereSeparator: { " ,;".contains($0) }).forEach { add(String($0)) } }
        }
    }
}
