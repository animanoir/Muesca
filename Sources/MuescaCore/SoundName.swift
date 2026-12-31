import Foundation

/// The tag convention: `base+tag+tag.ext`. The file name is the source of truth.
///
/// "+" instead of commas or spaces, because both of those split a file name inside a Max message.
public struct SoundName: Equatable, Sendable {
    public var base: String
    public var tags: [String]
    public var ext: String

    public init(base: String, tags: [String], ext: String) {
        self.base = base
        self.tags = tags
        self.ext = ext
    }

    public init(fileName: String) {
        let ns = fileName as NSString
        ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        let parts = stem.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        // Strict on purpose: "C+E chord.wav" is a name, not a sound tagged "E chord".
        if parts.count > 1, !parts[0].isEmpty, parts.dropFirst().allSatisfy(SoundName.isTag) {
            base = parts[0]
            tags = Array(parts.dropFirst())
        } else {
            base = stem
            tags = []
        }
    }

    public var fileName: String {
        let stem = ([base] + tags).joined(separator: "+")
        return ext.isEmpty ? stem : stem + "." + ext
    }

    static func isTag(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 }
    }

    /// "Metálico, muy seco,, metálico" becomes ["metalico", "muy-seco"].
    public static func tags(fromInput text: String) -> [String] {
        var seen = Set<String>()
        return text.split(separator: ",").compactMap { piece in
            let plain = piece.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
            let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
            let tag = words.joined(separator: "-")
            return tag.isEmpty || !seen.insert(tag).inserted ? nil : tag
        }
    }
}
