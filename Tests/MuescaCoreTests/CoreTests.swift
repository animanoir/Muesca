import XCTest
@testable import MuescaCore

final class CoreTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dir = URL(fileURLWithPath: Folders.canonical(dir.path), isDirectory: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    func file(_ name: String, bytes: Int = 4, age: Double = 60) throws -> String {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
        return url.path
    }

    func known(_ stamps: [FileStamp]) -> [String: Sound] { Dictionary(uniqueKeysWithValues: stamps.map { ($0.path, Sound($0)) }) }

    // MARK: Names

    func testNames() {
        XCTAssertEqual(SoundName(fileName: "balero_seco+mechanical+dry.wav"), SoundName(base: "balero_seco", tags: ["mechanical", "dry"], ext: "wav"))
        XCTAssertEqual(SoundName(fileName: "C+E chord.wav").tags, [])
        XCTAssertEqual(SoundName(fileName: "+field.wav").base, "+field")
        XCTAssertEqual(SoundName(fileName: "a++b.wav").tags, [])
        XCTAssertEqual(SoundName(fileName: "take 1.2.aif").base, "take 1.2")
        for name in ["x+a+b.wav", "C+E chord.wav", "sin_ext", "a++b.wav"] { XCTAssertEqual(SoundName(fileName: name).fileName, name) }
    }

    func testTagInput() {
        XCTAssertEqual(SoundName.tags(fromInput: "Metálico, muy seco,, metálico , 60 Hz"), ["metalico", "muy-seco", "60-hz"])
        XCTAssertEqual(SoundName.tags(fromInput: " , +"), [])
        let tags = SoundName.tags(fromInput: "Ñandú, a/b")
        XCTAssertEqual(SoundName(fileName: SoundName(base: "x", tags: tags, ext: "wav").fileName).tags, tags)
    }

    // MARK: Folders

    func testScanFindsAudioInSubfolders() throws {
        try file("a.wav"); try file("SuperCollider/b.AIFF"); try file("notes.txt"); try file(".hidden/c.wav"); try file("._d.wav")
        let names = Scanner.scan(dir.path)!.files.map { ($0.path as NSString).lastPathComponent }.sorted()
        XCTAssertEqual(names, ["a.wav", "b.AIFF"])
        XCTAssertNil(Scanner.scan(dir.path + "/missing"))
    }

    func testChanges() throws {
        let a = try file("a.wav"), b = try file("sub/b.wav"), c = try file("c.wav")
        let before = known(Scanner.scan(dir.path)!.files)
        XCTAssertTrue(Scanner.changes(known: before, root: dir.path, found: Scanner.scan(dir.path)!).isEmpty)

        try FileManager.default.removeItem(atPath: b)
        try file("c.wav", bytes: 9, age: 30)
        let d = try file("d.wav")
        let after = Scanner.changes(known: before, root: dir.path, found: Scanner.scan(dir.path)!)
        XCTAssertEqual(Set(after.changed.map(\.path)), [c, d])
        XCTAssertEqual(after.removed, [b])
        XCTAssertFalse(after.changed.map(\.path).contains(a))
    }

    func testFolderBehindALink() throws {
        try file("real/a.wav")
        let link = dir.path + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: dir.path + "/real")
        let root = Folders.canonical(link)
        XCTAssertEqual(root, dir.path + "/real")
        XCTAssertTrue(Scanner.scan(root)!.files.allSatisfy { Folders.contains(root, $0.path) })
        XCTAssertEqual(Folders.canonical("/no/such/folder"), "/no/such/folder")
    }

    func testRunningRecordingWaits() throws {
        try file("take.wav", age: 0)
        let found = Scanner.scan(dir.path)!
        let now = Scanner.changes(known: [:], root: dir.path, found: found)
        XCTAssertTrue(now.isEmpty && now.unsettled)
        let later = Scanner.changes(known: [:], root: dir.path, found: found, now: Date().timeIntervalSince1970 + 5)
        XCTAssertEqual(later.changed.count, 1)
        XCTAssertFalse(later.unsettled)
    }

    func testUnreadableAndForeignSoundsAreKept() {
        let sounds = known([FileStamp(path: "/r/locked/a.wav", size: 1, modified: 1), FileStamp(path: "/r/b.wav", size: 1, modified: 1), FileStamp(path: "/r2/c.wav", size: 1, modified: 1)])
        let result = Scanner.changes(known: sounds, root: "/r", found: ScanResult(files: [], unreadable: ["/r/locked"]))
        XCTAssertEqual(result.removed, ["/r/b.wav"])
        XCTAssertFalse(Folders.contains("/r", "/r2/c.wav"))
        XCTAssertFalse(Folders.contains("/r", "/r"))
    }

    // MARK: Search

    func testQuery() {
        let all = ["/m/Max/Lámina+metal+loud.wav", "/m/Max/tubo+metal.wav", "/m/Field/lluvia.wav"].enumerated().map { Sound(path: $1, size: 1, modified: Double($0)) }
        func names(_ source: Source, _ text: String, _ order: Order = .name) -> [String] { Query(source: source, text: text).run(all, order: order).map(\.name.base) }
        XCTAssertEqual(names(.all, "metal -loud"), ["tubo"])
        XCTAssertEqual(names(.all, "LAMINA"), ["Lámina"])
        XCTAssertEqual(names(.all, "field"), ["lluvia"])
        XCTAssertEqual(names(.untagged, ""), ["lluvia"])
        XCTAssertEqual(names(.tag("metal"), ""), ["Lámina", "tubo"])
        XCTAssertEqual(names(.folder("/m/Max"), "", .newest), ["tubo", "Lámina"])
        XCTAssertEqual(names(.all, "-"), ["Lámina", "lluvia", "tubo"])
    }

    // MARK: Store

    func testStoreRoundTrip() throws {
        let url = dir.appendingPathComponent("library.sqlite")
        var a = Sound(path: "/m/ñandú's.wav", size: 7, modified: 1234.56789)
        let b = Sound(path: "/m/b.wav", size: 1, modified: 2)
        a.info = AudioInfo(duration: 1.5, sampleRate: 48000, channels: 2, peaks: (0..<1024).map { UInt8($0 % 256) })
        var c = Sound(path: "/m/c.wav", size: 1, modified: 2); c.info = .unreadable
        do {
            let store = try Store(url: url)
            try store.setFolders(["/z", "/a"])
            try store.save([a, b, c])
            try store.remove([b.path])
        }
        let store = try Store(url: url)
        XCTAssertEqual(try store.folders(), ["/z", "/a"])
        XCTAssertEqual(try store.sounds().sorted { $0.path < $1.path }, [a, c].sorted { $0.path < $1.path })
    }

    // MARK: Peaks

    func peaks(_ samples: [Float], total: Int? = nil, chunk: Int) -> [UInt8] {
        var builder = PeakBuilder(totalFrames: total ?? samples.count)
        samples.withUnsafeBufferPointer { all in
            var i = 0
            while i < all.count { let n = min(chunk, all.count - i); builder.add(channels: [all.baseAddress! + i], frames: n); i += n }
        }
        return builder.finish()
    }

    func testPeaks() {
        var samples = [Float](repeating: 0, count: 102_400)
        samples[50_050] = -1
        let whole = peaks(samples, chunk: 102_400)
        XCTAssertEqual(whole.firstIndex(of: 255), 500)
        XCTAssertEqual(whole.filter { $0 > 0 }.count, 1)
        let odd = (0..<99_991).map { Float($0 % 977) / 977 }
        XCTAssertEqual(peaks(odd, chunk: 99_991), peaks(odd, chunk: 333))
        // matches a direct calculation of each column
        let direct = (0..<1024).map { c -> UInt8 in
            let top = odd.indices.lazy.filter { $0 * 1024 / 99_991 == c }.map { odd[$0] }.max() ?? 0
            return UInt8((pow(top, 0.6) * 255).rounded())
        }
        XCTAssertEqual(peaks(odd, chunk: 4096), direct)
    }

    func testPeaksOfOddFiles() {
        XCTAssertEqual(peaks([1, 1, 1], chunk: 3), [UInt8](repeating: 255, count: 1024))
        XCTAssertEqual(peaks([Float](repeating: 0.5, count: 5000), total: 100, chunk: 512).count, 1024)
        XCTAssertEqual(peaks([], chunk: 1).count, 1024)
        XCTAssertEqual(peaks([.nan, .infinity], chunk: 2).count, 1024)
    }

    func testScale() {
        XCTAssertEqual(StripScale.fraction(0.1), 0, accuracy: 1e-9)
        XCTAssertEqual(StripScale.fraction(1000), 1, accuracy: 1e-9)
        XCTAssertEqual(StripScale.fraction(0), 0)
        XCTAssertEqual([0.42, 16.2, 59.96, 104, 3725].map(formatDuration), ["0.42 s", "16.2 s", "60.0 s", "1:44", "1:02:05"])
    }

    func testTwentyThousandSounds() {
        let all = (0..<20_000).map { Sound(path: "/m/f\($0 % 40)/sound_\($0)+metal+t\($0 % 9).wav", size: 1, modified: Double($0)) }
        let start = Date()
        let hits = Query(source: .tag("t3"), text: "sound -f7").run(all, order: .name)
        print("filter + sort of 20,000:", Int(Date().timeIntervalSince(start) * 1000), "ms,", hits.count, "hits")
        XCTAssertFalse(hits.isEmpty)
    }
}
