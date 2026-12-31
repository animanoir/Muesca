import AVFoundation
import MuescaCore

/// Writes the parts that stay of a sound to a new file.
///
/// WAV, AIFF and CAF keep their format and every sample outside the joins is the original one.
/// Compressed files become WAV: compressing them a second time would make them worse.
public enum CutWriter {
    public enum Failure: LocalizedError {
        case nothingLeft, cannotReplace
        public var errorDescription: String? {
            switch self {
            case .nothingLeft: "There is nothing left to save."
            case .cannotReplace: "This format can only be saved as a new sound."
            }
        }
    }

    /// A fade this short is not heard. It only takes the click out of a join.
    static let fade = 0.001

    private struct Output {
        var ext: String
        var settings: [String: Any]
        var isSameFormat: Bool
    }

    private static func output(for file: AVAudioFile, ext: String) -> Output {
        var settings = file.fileFormat.settings
        let format = file.fileFormat.streamDescription.pointee
        let isPCM = format.mFormatID == kAudioFormatLinearPCM, isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        settings[AVLinearPCMIsNonInterleaved] = false
        switch ext.lowercased() {
        case "wav", "wave":
            guard isPCM else { break }
            settings[AVLinearPCMIsBigEndianKey] = false
            settings[AVAudioFileTypeKey] = kAudioFileWAVEType
            return Output(ext: ext, settings: settings, isSameFormat: true)
        case "aif", "aiff":
            guard isPCM, !isFloat else { break } // AIFF has no float
            settings[AVLinearPCMIsBigEndianKey] = true
            settings[AVAudioFileTypeKey] = kAudioFileAIFFType
            return Output(ext: ext, settings: settings, isSameFormat: true)
        case "caf" where isPCM:
            settings[AVAudioFileTypeKey] = kAudioFileCAFType
            return Output(ext: ext, settings: settings, isSameFormat: true)
        default: break
        }
        var wav: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: file.processingFormat.sampleRate, AVNumberOfChannelsKey: file.processingFormat.channelCount,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            AVAudioFileTypeKey: kAudioFileWAVEType,
        ]
        if let layout = settings[AVChannelLayoutKey] { wav[AVChannelLayoutKey] = layout }
        return Output(ext: "wav", settings: wav, isSameFormat: false)
    }

    public static func canReplace(_ url: URL) -> Bool {
        guard let file = try? AVAudioFile(forReading: url) else { return false }
        return output(for: file, ext: url.pathExtension).isSameFormat
    }

    /// Next to the original, with its tags and the next free number. Returns the new files, in order.
    public static func saveNew(_ source: URL, files: [[Cuts.Part]]) throws -> [URL] {
        let folder = source.deletingLastPathComponent()
        var taken = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path).map { SoundName(fileName: $0).base })
        var made: [URL] = []
        do {
            for parts in files {
                let (temporary, ext) = try write(parts, of: source)
                defer { try? FileManager.default.removeItem(at: temporary.deletingLastPathComponent()) }
                var name = SoundName(fileName: source.lastPathComponent).nextVersion(taken: taken)
                name.ext = ext
                taken.insert(name.base)
                let target = folder.appendingPathComponent(name.fileName)
                try FileManager.default.moveItem(at: temporary, to: target) // fails rather than overwrite
                made.append(target)
            }
        } catch {
            made.forEach { try? FileManager.default.removeItem(at: $0) } // all the pieces or none
            throw error
        }
        // The list shows the newest first: a hair of difference keeps the pieces in their order, also when dragged together.
        let now = Date()
        for (i, file) in made.enumerated() {
            try? FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-0.01 * Double(i))], ofItemAtPath: file.path)
        }
        return made
    }

    /// Puts the result in the place of the original, which goes to the Trash.
    public static func replace(_ source: URL, parts: [Cuts.Part]) throws {
        guard canReplace(source) else { throw Failure.cannotReplace }
        let (temporary, _) = try write(parts, of: source)
        defer { try? FileManager.default.removeItem(at: temporary.deletingLastPathComponent()) }
        var trashed: NSURL?
        try FileManager.default.trashItem(at: source, resultingItemURL: &trashed)
        do {
            try FileManager.default.moveItem(at: temporary, to: source)
        } catch {
            if let trashed { try? FileManager.default.moveItem(at: trashed as URL, to: source) }
            throw error
        }
        // Live's analysis describes the old audio. It makes a new one by itself.
        let analysis = URL(fileURLWithPath: source.path + ".asd")
        if FileManager.default.fileExists(atPath: analysis.path) { try? FileManager.default.trashItem(at: analysis, resultingItemURL: nil) }
    }

    /// Writes to a temporary folder on the same disk, so that a half written file never appears among the sounds.
    private static func write(_ parts: [Cuts.Part], of source: URL) throws -> (URL, ext: String) {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat, rate = format.sampleRate
        let ranges = parts.map { (from: AVAudioFramePosition(($0.lowerBound * rate).rounded()), to: min(input.length, AVAudioFramePosition(($0.upperBound * rate).rounded()))) }
            .filter { $0.to > $0.from }
        guard !ranges.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 16) else { throw Failure.nothingLeft }

        let plan = output(for: input, ext: source.pathExtension)
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: source, create: true)
        let target = folder.appendingPathComponent("cut." + plan.ext)
        do {
            // The header is only complete when this object goes away, at the end of the scope.
            let file = try AVAudioFile(forWriting: target, settings: plan.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let fade = max(1, Int(rate * CutWriter.fade))
            for (from, to) in ranges {
                input.framePosition = from
                while input.framePosition < to {
                    let position = input.framePosition
                    try input.read(into: buffer, frameCount: AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), to - position)))
                    guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
                    let count = Int(buffer.frameLength), done = Int(position - from), left = Int(to - position)
                    for channel in 0..<Int(format.channelCount) {
                        let samples = channels[channel]
                        // The real start and end of the recording are left alone.
                        if from > 0, done < fade {
                            for i in 0..<min(count, fade - done) { samples[i] *= Float(done + i) / Float(fade) }
                        }
                        if to < input.length, left - count < fade {
                            for i in max(0, left - fade)..<count { samples[i] *= Float(left - 1 - i) / Float(fade) }
                        }
                    }
                    try file.write(from: buffer)
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return (target, plan.ext)
    }
}

/// Which Ableton Live Sets on this Mac use a file. Spotlight knows where the Sets are.
public enum LiveSetFinder {
    /// Names of the Sets, and how many were looked at.
    public static func sets(using path: String) -> (found: [String], checked: Int) {
        let search = Process(), pipe = Pipe()
        search.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        search.arguments = ["-0", "kMDItemFSName == '*.als'"]
        search.standardOutput = pipe
        search.standardError = FileHandle.nullDevice
        guard (try? search.run()) != nil else { return ([], 0) }
        let list = pipe.fileHandleForReading.readDataToEndOfFile()
        search.waitUntilExit()
        // Live keeps old copies of every Set in Backup. They are not the ones anybody opens.
        let sets = list.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }.filter { !$0.contains("/Backup/") }
        let lock = NSLock()
        var found: [String] = []
        DispatchQueue.concurrentPerform(iterations: sets.count) { i in
            autoreleasepool {
                guard let data = FileManager.default.contents(atPath: sets[i]), let xml = unzip(data), LiveSet.uses(path, xml: xml) else { return }
                lock.withLock { found.append(((sets[i] as NSString).lastPathComponent as NSString).deletingPathExtension) }
            }
        }
        return (found.sorted(), sets.count)
    }

    /// An `.als` is gzip: a header, raw deflate and 8 bytes of checksum. Foundation only undoes the middle part.
    static func unzip(_ data: Data) -> Data? {
        let bytes = [UInt8](data.prefix(1024))
        guard data.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B else { return nil }
        let flags = bytes[3]
        var start = 10
        if flags & 4 != 0 { start += 2 + Int(bytes[10]) + Int(bytes[11]) << 8 }
        for flag in [8, 16] as [UInt8] where flags & flag != 0 { // name and comment, both end in zero
            guard start < bytes.count, let end = bytes[start...].firstIndex(of: 0) else { return nil }
            start = end + 1
        }
        if flags & 2 != 0 { start += 2 }
        guard start < data.count - 8 else { return nil }
        return try? (data.subdata(in: data.startIndex + start..<data.endIndex - 8) as NSData).decompressed(using: .zlib) as Data
    }
}
