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
        // leftovers of a name, seen in real sample packs
        XCTAssertEqual(SoundName(fileName: "snare+2.wav"), SoundName(base: "snare+2", tags: [], ext: "wav"))
        XCTAssertEqual(SoundName(fileName: "kick+-+a.wav").tags, [])
        XCTAssertEqual(SoundName(fileName: "kick+808.wav").tags, ["808"])
        for name in ["x+a+b.wav", "C+E chord.wav", "sin_ext", "a++b.wav"] { XCTAssertEqual(SoundName(fileName: name).fileName, name) }
    }

    func testTagInput() {
        XCTAssertEqual(SoundName.tags(fromInput: "Metálico, muy seco,, metálico , 60 Hz"), ["metalico", "muy-seco", "60-hz"])
        XCTAssertEqual(SoundName.tags(fromInput: " , +, 2, -"), [])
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
        XCTAssertTrue(now.isEmpty)
        XCTAssertEqual(now.unsettled, [dir.path])
        let later = Scanner.changes(known: [:], root: dir.path, found: found, now: Date().timeIntervalSince1970 + 5)
        XCTAssertEqual(later.changed.count, 1)
        XCTAssertTrue(later.unsettled.isEmpty)
    }

    func testUpdateOfOneDirectory() throws {
        let a = try file("kits/a.wav"), b = try file("kits/deep/b.wav"), c = try file("field/c.wav")
        let before = known(Scanner.scan(dir.path)!.files)
        let root = dir.path, kits = dir.path + "/kits"
        let d = try file("kits/d.wav"); try file("field/e.wav")
        let new = Scanner.update(known: before, directory: kits, root: root)!
        XCTAssertEqual(new.changed.map(\.path), [d], "only looks where it was told to")
        XCTAssertEqual(new.removed, [])

        try FileManager.default.removeItem(atPath: kits)
        XCTAssertEqual(Set(Scanner.update(known: before, directory: kits, root: root)!.removed), [a, b])
        XCTAssertFalse(Scanner.update(known: before, directory: kits, root: root)!.removed.contains(c))
        // hidden directories stay out even when the change comes from inside them
        try file(".cache/x/hidden.wav")
        XCTAssertTrue(Scanner.update(known: before, directory: root + "/.cache/x", root: root)!.isEmpty)
        XCTAssertTrue(Scanner.update(known: before, directory: "/elsewhere", root: root)!.isEmpty)
        XCTAssertNil(Scanner.update(known: before, directory: root + "/no/kits", root: root + "/no"))
    }

    func testPlace() {
        let folders = ["/m/sonidos/kits", "/m/sonidos", "/m/rec"]
        XCTAssertEqual(Folders.place(of: "/m/sonidos/kits/808/kick.wav", in: folders), "sonidos / kits / 808")
        XCTAssertEqual(Folders.place(of: "/m/rec/a.wav", in: folders), "rec")
        XCTAssertEqual(Folders.place(of: "/m/ñandú/día/a.wav", in: ["/m/ñandú"]), "ñandú / día")
        XCTAssertEqual(Folders.place(of: "/x/y/a.wav", in: folders), "/x/y")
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
        func names(_ source: Source, _ text: String, _ order: Order = .name) -> [String] { Query(source: source, text: text).filter(Snapshot(all, folders: [], order: order).sounds).map { SoundName(fileName: ($0 as NSString).lastPathComponent).base } }
        XCTAssertEqual(names(.all, "metal -loud"), ["tubo"])
        XCTAssertEqual(names(.all, "LAMINA"), ["Lámina"])
        XCTAssertEqual(names(.all, "field"), ["lluvia"])
        XCTAssertEqual(names(.untagged, ""), ["lluvia"])
        XCTAssertEqual(names(.tag("metal"), ""), ["Lámina", "tubo"])
        XCTAssertEqual(names(.folder("/m/Max"), "", .newest), ["tubo", "Lámina"])
        XCTAssertEqual(names(.all, "-"), ["Lámina", "lluvia", "tubo"])
    }

    func testSnapshot() {
        let all = ["/m/a+x+y.wav", "/m/b+x.wav", "/m/in/c.wav"].enumerated().map { Sound(path: $1, size: 1, modified: Double($0)) }
        let snapshot = Snapshot(all, folders: ["/m", "/m/in", "/empty"], order: .newest)
        XCTAssertEqual(snapshot.sounds.map(\.name.base), ["c", "b", "a"])
        XCTAssertEqual(snapshot.folders, ["/m": 3, "/m/in": 1, "/empty": 0])
        XCTAssertEqual(snapshot.tags.map(\.name), ["x", "y"])
        XCTAssertEqual(snapshot.tags.map(\.count), [2, 1])
        XCTAssertEqual(snapshot.untagged, 1)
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

    func testProgressText() {
        XCTAssertEqual(formatProgress(0.1, of: 0.9), "0.10 / 0.90 s")
        XCTAssertEqual(formatProgress(3.21, of: 16.2), "3.2 / 16.2 s")
        XCTAssertEqual(formatProgress(62, of: 225.9), "1:02 / 3:45")
        XCTAssertEqual(formatProgress(62, of: 3725), "1:02 / 1:02:05")
    }

    func testFiftyThousandSounds() throws {
        func time<T>(_ what: String, _ work: () throws -> T) rethrows -> T {
            let start = Date(); let result = try work()
            print("50,000 sounds, \(what): \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            return result
        }
        let info = AudioInfo(duration: 1, sampleRate: 48000, channels: 2, peaks: [UInt8](repeating: 9, count: 1024))
        let all = (0..<50_000).map { Sound(path: "/Users/oscar/Music/sonidos/pack \($0 % 400)/Kicks/BD Kick \($0)+metal+t\($0 % 9).wav", size: 1, modified: Double($0 % 7000), info: info) }
        let store = try Store(url: dir.appendingPathComponent("big.sqlite"))
        try time("save") { try store.save(all) }
        XCTAssertEqual(try time("load") { try store.sounds() }.count, all.count)
        for order in Order.allCases { _ = time("snapshot by \(order)") { Snapshot(all, folders: ["/Users/oscar/Music/sonidos", "/x"], order: order) } }
        let snapshot = Snapshot(all, folders: [], order: .newest)
        XCTAssertFalse(time("filter by text") { Query(text: "kick metal -400").filter(snapshot.sounds) }.isEmpty)
        XCTAssertEqual(time("filter by folder") { Query(source: .folder("/Users/oscar/Music/sonidos")).filter(snapshot.sounds) }.count, all.count)
    }
}
