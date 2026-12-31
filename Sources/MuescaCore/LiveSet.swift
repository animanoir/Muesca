import Foundation

/// Reads just enough of an Ableton Live Set to know whether it uses a file.
public enum LiveSet {
    /// `xml` is the content of the `.als`, already unzipped.
    public static func uses(_ path: String, xml: Data) -> Bool {
        // Since Live 11 every sample has its full path. Older Sets only have the name in plain text.
        let hasPaths = contains(xml, "<Path Value=\"/")
        return [path.precomposedStringWithCanonicalMapping, path.decomposedStringWithCanonicalMapping].contains { path in
            contains(xml, "Value=\"\(escape(hasPaths ? path : (path as NSString).lastPathComponent))\"")
        }
    }

    private static func contains(_ data: Data, _ text: String) -> Bool { data.range(of: Data(text.utf8)) != nil }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
