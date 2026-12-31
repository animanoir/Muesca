import AVFoundation
import MuescaCore
import XCTest
@testable import MuescaAudio

final class AudioTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// Noise that never crosses zero twice in the same place, so any displaced sample shows.
    func make(_ name: String, seconds: Double = 1, channels: AVAudioChannelCount = 2, rate: Double = 48000, bits: Int = 24, float: Bool = false, id: AudioFormatID = kAudioFormatLinearPCM) throws -> URL {
        let url = dir.appendingPathComponent(name)
        var settings: [String: Any] = [AVFormatIDKey: id, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels]
        if id == kAudioFormatLinearPCM {
            settings[AVLinearPCMBitDepthKey] = bits
            settings[AVLinearPCMIsFloatKey] = float
            settings[AVLinearPCMIsBigEndianKey] = url.pathExtension.hasPrefix("aif")
        }
        var layout: AVAudioChannelLayout?
        if channels > 2 {
            layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels)
        }
        let format = layout.map { AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: $0) } ?? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false)!
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = Int(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        var seed: UInt64 = 7
        for i in 0..<frames {
            for c in 0..<Int(channels) {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                buffer.floatChannelData![c][i] = (Float(seed >> 40) / Float(1 << 23) - 1) * 0.9
            }
        }
        try file.write(from: buffer)
        return url
    }

    /// The description points inside the file object, so it is copied while the file is alive.
    func description(_ url: URL) throws -> AudioStreamBasicDescription {
        let file = try AVAudioFile(forReading: url)
        return withExtendedLifetime(file) { file.fileFormat.streamDescription.pointee }
    }

    func samples(_ url: URL) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return (0..<Int(file.processingFormat.channelCount)).map { Array(UnsafeBufferPointer(start: buffer.floatChannelData![$0], count: Int(buffer.frameLength))) }
    }

    /// Cuts 0.25…0.5 s out, and checks every sample that is not in a fade.
    func check(_ source: URL, _ result: URL, rate: Int = 48000, file: StaticString = #filePath, line: UInt = #line) throws {
        let before = try samples(source), after = try samples(result)
        let cut = rate / 4, fade = rate / 1000
        XCTAssertEqual(after.count, before.count, file: file, line: line)
        for (a, b) in zip(before, after) {
            XCTAssertEqual(b.count, a.count - cut, file: file, line: line)
            XCTAssertEqual(Array(b[0..<cut - fade]), Array(a[0..<cut - fade]), "start", file: file, line: line)
            XCTAssertEqual(Array(b[(cut + fade)...]), Array(a[(2 * cut + fade)...]), "rest", file: file, line: line)
            XCTAssertEqual(b[cut], 0, "the join is silent", file: file, line: line)
            XCTAssertEqual(b[cut - 1], 0, "the join is silent", file: file, line: line)
        }
    }

    let half: [Cuts.Part] = [0...0.25, 0.5...1]

    func testWhatStaysIsIdentical() throws {
        for (name, bits, float, channels) in [("a.wav", 16, false, 1), ("b.wav", 24, false, 2), ("c.wav", 32, true, 2), ("d.aif", 16, false, 2), ("e.aiff", 24, false, 1), ("f.caf", 24, false, 2), ("g.wav", 24, false, 4)] as [(String, Int, Bool, AVAudioChannelCount)] {
            let source = try make(name, channels: channels, bits: bits, float: float)
            let made = try CutWriter.saveNew(source, files: [half], tags: [])
            XCTAssertEqual(made.map(\.lastPathComponent), [name.replacingOccurrences(of: ".", with: "-2.")])
            try check(source, made[0])
            let old = try description(source), new = try description(made[0])
            XCTAssertEqual(new.mBitsPerChannel, old.mBitsPerChannel, name)
            XCTAssertEqual(new.mFormatFlags & kAudioFormatFlagIsFloat, old.mFormatFlags & kAudioFormatFlagIsFloat, name)
        }
    }

    func testLongPartsAcrossBuffers() throws {
        let source = try make("long.wav", seconds: 6, channels: 1, bits: 16)
        let made = try CutWriter.saveNew(source, files: [[0.5...5.5]], tags: [])[0]
        let a = try samples(source)[0], b = try samples(made)[0]
        XCTAssertEqual(b.count, 240_000)
        XCTAssertEqual(Array(b[48..<239_952]), Array(a[24_048..<263_952]))
        XCTAssertEqual([b.first, b.last], [0, 0])
    }

    func testCompressedBecomesWav() throws {
        let source = try make("song+field.m4a", id: kAudioFormatMPEG4AAC)
        XCTAssertFalse(CutWriter.canReplace(source))
        XCTAssertThrowsError(try CutWriter.replace(source, parts: half))
        let made = try CutWriter.saveNew(source, files: [half], tags: ["field"])
        XCTAssertEqual(made.map(\.lastPathComponent), ["song-2+field.wav"])
        XCTAssertEqual(try description(made[0]).mBitsPerChannel, 24)
        XCTAssertEqual(try description(made[0]).mFormatID, kAudioFormatLinearPCM)
    }

    func testPieces() throws {
        let source = try make("pasos+field.wav")
        FileManager.default.createFile(atPath: dir.appendingPathComponent("pasos-3+other.wav").path, contents: nil)
        let made = try CutWriter.saveNew(source, files: half.map { [$0] }, tags: ["field"])
        XCTAssertEqual(made.map(\.lastPathComponent), ["pasos-2+field.wav", "pasos-4+field.wav"])
        XCTAssertEqual(try made.map { try samples($0)[0].count }, [12_000, 24_000])
        let dates = try made.map { try XCTUnwrap(FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date) }
        XCTAssertGreaterThan(dates[0], dates[1], "newest first is also first piece first")
        XCTAssertThrowsError(try CutWriter.saveNew(source, files: [[]], tags: []))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 4, "a failure leaves nothing behind")
    }

    func testReplace() throws {
        let source = try make("golpe.wav")
        let copy = dir.appendingPathComponent("copy.wav")
        try FileManager.default.copyItem(at: source, to: copy)
        try OwnTags.write(["dry"], to: source.path)
        let day = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.creationDate: day], ofItemAtPath: source.path)
        try CutWriter.replace(source, parts: half)
        try check(copy, source)
        XCTAssertEqual(OwnTags.read(source.path), ["dry"])
        XCTAssertEqual(Scanner.stamp(source)?.created, day.timeIntervalSince1970)
    }

    func testZeroCrossing() throws {
        let source = try make("z.wav", channels: 1)
        let wave = try samples(source)[0]
        let frame = Int((AudioProbe.zeroCrossing(source, near: 0.5) * 48000).rounded())
        XCTAssertLessThan(abs(frame - 24_000), 240)
        XCTAssertNotEqual(wave[frame - 1] <= 0, wave[frame] <= 0)
        XCTAssertEqual(AudioProbe.zeroCrossing(source, near: 0), 0)
        XCTAssertEqual(AudioProbe.zeroCrossing(source, near: 99), 99)
    }

    func testPeaks() throws {
        let source = try make("p.wav", seconds: 2)
        XCTAssertEqual(AudioProbe.read(source).info, AudioInfo(duration: 2, sampleRate: 48000, channels: 2))
        XCTAssertEqual(AudioProbe.read(source).peaks.count, 1024)
        XCTAssertEqual(AudioProbe.finePeaks(source).count, 12_000)
        XCTAssertEqual(AudioProbe.read(dir.appendingPathComponent("none.wav")).info, .unreadable)
    }

    func testUnzip() throws {
        let xml = dir.appendingPathComponent("set.xml")
        try Data(String(repeating: "<Path Value=\"/m/kick.wav\" />", count: 500).utf8).write(to: xml)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        zip.arguments = ["-k", xml.path] // keeps the name in the header
        try zip.run(); zip.waitUntilExit()
        let data = try Data(contentsOf: URL(fileURLWithPath: xml.path + ".gz"))
        XCTAssertEqual(UsageIndex.unzip(data), try Data(contentsOf: xml))
        XCTAssertNil(UsageIndex.unzip(Data(count: 40)))
    }

    func testUsageIndex() throws {
        let als = dir.appendingPathComponent("tema.als"), patch = dir.appendingPathComponent("granos.maxpat"), cache = dir.appendingPathComponent("usage.plist")
        func write(set path: String) throws {
            let xml = dir.appendingPathComponent("x")
            try Data(String(repeating: "<Path Value=\"\(path)\" />", count: 90).utf8).write(to: xml)
            let zip = Process()
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
            zip.arguments = ["-f", xml.path]
            try zip.run(); zip.waitUntilExit()
            try? FileManager.default.removeItem(at: als)
            try FileManager.default.moveItem(atPath: xml.path + ".gz", toPath: als.path)
        }
        try write(set: "/m/kick.wav")
        try Data(#"{"text": "buffer~ a snare.aif"}"#.utf8).write(to: patch)
        let list = [als.path, patch.path, dir.path + "/gone.als"]
        let asked = ["/m/kick.wav", "/other/kick.wav", "/m/snare.aif", "/m/none.wav"]
        XCTAssertEqual(UsageIndex(cache: cache) { list }.users(of: asked), ["/m/kick.wav": ["tema.als"], "/m/snare.aif": ["granos.maxpat"]])
        XCTAssertEqual(UsageIndex(cache: cache) { [] }.users(of: asked).count, 2, "from what it wrote down, even without Spotlight")
        try write(set: "/other/kick.wav")
        XCTAssertEqual(UsageIndex(cache: cache) { list }.users(of: asked)["/other/kick.wav"], ["tema.als"])
    }
}
