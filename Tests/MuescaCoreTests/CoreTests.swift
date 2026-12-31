import SQLite3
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
        XCTAssertEqual(SoundName(fileName: "a++b.wav"), SoundName(base: "a+", tags: ["b"], ext: "wav"))
        XCTAssertEqual(SoundName(fileName: "take 1.2.aif").base, "take 1.2")
        // leftovers of a name, seen in real sample packs
        XCTAssertEqual(SoundName(fileName: "snare+2.wav"), SoundName(base: "snare+2", tags: [], ext: "wav"))
        XCTAssertEqual(SoundName(fileName: "kick+-.wav").tags, [])
        XCTAssertEqual(SoundName(fileName: "kick+808.wav").tags, ["808"])
        for name in ["snare+2+metal.wav", "+field+x.wav", "++.wav", "x+a+b.wav", "C+E chord.wav", "sin_ext", "a++b.wav"] { XCTAssertEqual(SoundName(fileName: name).fileName, name) }
    }

    func testTagInput() {
        XCTAssertEqual(SoundName.tags(fromInput: "Metálico, muy seco,, metálico , 60 Hz"), ["metalico", "muy-seco", "60-hz"])
        XCTAssertEqual(SoundName.tags(fromInput: " , +, 2, -"), [])
        let tags = SoundName.tags(fromInput: "Ñandú, a/b")
        XCTAssertEqual(SoundName(fileName: SoundName(base: "x", tags: tags, ext: "wav").fileName).tags, tags)
    }

    func testNextVersion() {
        func next(_ name: String, _ taken: Set<String> = []) -> String { SoundName(fileName: name).nextVersion(taken: taken).fileName }
        XCTAssertEqual(next("pasos+field+steps.wav"), "pasos-2+field+steps.wav")
        XCTAssertEqual(next("pasos.wav", ["pasos", "pasos-2", "pasos-3"]), "pasos-4.wav")
        XCTAssertEqual(next("pasos-2.wav", ["pasos-2"]), "pasos-3.wav")
        XCTAssertEqual(next("take-0042.wav"), "take-0042-2.wav")
        XCTAssertEqual(next("lo-fi.wav"), "lo-fi-2.wav")
        XCTAssertEqual(next("-5.wav"), "-5-2.wav")
    }

    // MARK: Cuts

    func testCuts() {
        var cuts = Cuts(duration: 10)
        XCTAssertEqual(cuts.kept, [0...10])
        cuts.remove(2...3)
        cuts.remove(5...6)
        XCTAssertEqual(cuts.kept, [0...2, 3...5, 6...10])
        XCTAssertEqual(cuts.length, 8, accuracy: 1e-9)
        cuts.remove(2.5...5.5) // joins the two
        XCTAssertEqual(cuts.removed, [2...6])
        cuts.undo()
        XCTAssertEqual(cuts.removed, [2...3, 5...6])
        XCTAssertTrue(cuts.restore(at: 2.5))
        XCTAssertFalse(cuts.restore(at: 4))
        XCTAssertEqual(cuts.removed, [5...6])
        cuts.change(0, to: 5...7)
        XCTAssertEqual(cuts.kept, [0...5, 7...10])
        cuts.keepOnly(1...8)
        XCTAssertEqual(cuts.kept, [1...5, 7...8])
        while cuts.canUndo { cuts.undo() }
        XCTAssertTrue(cuts.isEmpty)
    }

    func testCutsAtTheEdges() {
        var cuts = Cuts(duration: 4)
        cuts.remove(-1...1)
        cuts.remove(3.9995...9)
        XCTAssertEqual(cuts.removed, [0...1], "a cut shorter than a click is not a cut")
        cuts.remove(0.0005...0.9)
        XCTAssertEqual(cuts.removed, [0...1])
        cuts.remove(0...4)
        XCTAssertEqual(cuts.kept, [])
        XCTAssertEqual(cuts.length, 0)
        XCTAssertEqual(Cuts(duration: 0).kept, [])
        let before = cuts; cuts.remove(1...2)
        XCTAssertEqual(cuts, before, "nothing new to undo")
    }

    func testPositionInsideCuts() {
        var cuts = Cuts(duration: 10)
        cuts.remove(2...3); cuts.remove(5...6)
        XCTAssertEqual(cuts.kept(from: 2.5), [3...5, 6...10])
        XCTAssertEqual(cuts.kept(from: 4), [4...5, 6...10])
        XCTAssertEqual(Cuts.position(after: 1, in: cuts.kept), 1)
        XCTAssertEqual(Cuts.position(after: 2.5, in: cuts.kept), 3.5)
        XCTAssertEqual(Cuts.position(after: 4.5, in: cuts.kept), 6.5)
        XCTAssertEqual(Cuts.position(after: 99, in: cuts.kept), 10)
    }

    // MARK: Tags

    func testAnyNameTakesTagsAndGivesThemBack() {
        for original in ["kick.wav", "snare+2.wav", "C+E chord.wav", "+field.wav", "a++.wav", "take 1.2.aif", "x+-.wav", "kick+808.wav"] {
            var name = SoundName(fileName: original)
            let old = name.tags
            name.tags = old + ["metal", "dry"]
            var again = SoundName(fileName: name.fileName)
            XCTAssertEqual(again, name, original)
            again.tags = old
            XCTAssertEqual(again.fileName, original)
        }
    }

    func testRetagRenames() throws {
        let path = try file("kick+metal.wav", age: 500); try file("kick+metal.wav.asd")
        let before = Scanner.stamp(URL(fileURLWithPath: path))!
        let change = try Retag.apply(["dry", "wood"], to: path, keepsName: false)
        XCTAssertEqual(change, Retag(from: path, to: dir.path + "/kick+dry+wood.wav", before: nil, after: nil))
        let names = { try FileManager.default.contentsOfDirectory(atPath: self.dir.path).sorted() }
        XCTAssertEqual(try names(), ["kick+dry+wood.wav", "kick+dry+wood.wav.asd"])
        XCTAssertEqual(Scanner.stamp(URL(fileURLWithPath: change.to))!.modified, before.modified, "still the same audio for the library")
        XCTAssertEqual(try change.undone(), Retag(from: change.to, to: path, before: nil, after: nil))
        XCTAssertEqual(try names(), ["kick+metal.wav", "kick+metal.wav.asd"])
        XCTAssertEqual(try Retag.apply(["metal"], to: path, keepsName: false).to, path, "nothing to do")
        XCTAssertEqual(try Retag.apply([], to: path, keepsName: false).to, dir.path + "/kick.wav")
    }

    func testRetagNeverOverwrites() throws {
        let a = try file("kick.wav", bytes: 4), b = try file("kick+metal.wav", bytes: 9)
        XCTAssertThrowsError(try Retag.apply(["metal"], to: a, keepsName: false)) { XCTAssertEqual($0 as? Retag.Failure, .taken("kick+metal.wav")) }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: b)).count, 9)
        XCTAssertTrue(FileManager.default.fileExists(atPath: a))
        XCTAssertThrowsError(try Retag.apply((0..<60).map { "tag\($0)" }, to: a, keepsName: false)) { XCTAssertEqual($0 as? Retag.Failure, .tooLong) }
        XCTAssertThrowsError(try Retag.apply(["x"], to: dir.path + "/none.wav", keepsName: false))
    }

    func testTagsInsideTheFile() throws {
        let path = try file("kick+metal.wav")
        guard (try? OwnTags.write(["probe"], to: path)) != nil else { throw XCTSkip("this disk has no extended attributes") }
        try OwnTags.write(nil, to: path)
        let change = try Retag.apply(["dry"], to: path, keepsName: true)
        XCTAssertEqual(change, Retag(from: path, to: path, before: nil, after: ["dry"]))
        XCTAssertEqual(Scanner.update(known: [:], directory: dir.path, root: dir.path)!.changed.map(\.ownTags), [["dry"]])
        let sound = Sound(Scanner.stamp(URL(fileURLWithPath: path))!)
        XCTAssertEqual(sound.tags, ["dry"], "the name still says metal, but it cannot be changed")
        XCTAssertTrue(Query(source: .tag("dry"), text: "dry").matches(sound))
        // no tags at all is not the same as the ones in the name
        XCTAssertEqual(Sound(Scanner.stamp(URL(fileURLWithPath: try Retag.apply([], to: path, keepsName: true).to))!).tags, [])
        // renaming after all: everything goes to the name
        let renamed = try Retag.apply(["dry", "wood"], to: path, keepsName: false)
        XCTAssertNil(OwnTags.read(renamed.to))
        XCTAssertEqual(try renamed.undone().after, [])
        XCTAssertEqual(OwnTags.read(path), [])
    }

    func testTaggingManyAtOnce() {
        let a = TagEdit.Item(path: "/a", tags: ["metal", "dry"]), b = TagEdit.Item(path: "/b", tags: ["field", "dry", "metal"]), c = TagEdit.Item(path: "/c", tags: ["dry"])
        let two = TagEdit([a, b])
        XCTAssertEqual(two.shared, ["metal", "dry"])
        XCTAssertEqual(two.result(["dry", "metal"]), [], "another order is not a change when there are many")
        XCTAssertEqual(two.result(["dry", "field"]), [.init(path: "/a", tags: ["dry", "field"]), .init(path: "/b", tags: ["field", "dry"])])
        XCTAssertEqual(TagEdit([a, b, c]).result(["dry", "x"]).map(\.tags), [["metal", "dry", "x"], ["field", "dry", "metal", "x"], ["dry", "x"]])
        XCTAssertEqual(TagEdit([a]).result(["dry", "metal"]).map(\.tags), [["dry", "metal"]])
        XCTAssertEqual(TagEdit([]).result(["dry"]), [])
        XCTAssertEqual(TagEdit([a, .init(path: "/d", tags: [])]).shared, [])

        XCTAssertEqual(["metal, Dr", "metal, ", "dr", "metal,muy se", ""].map(TagEdit.partial), ["dr", "", "dr", "muy-se", ""])
        XCTAssertEqual(TagEdit.withoutPartial("metal, dr"), "metal,")
        XCTAssertEqual(TagEdit.suggestions("dr", from: ["laundry", "dry", "metal", "drones"]), ["dry", "drones", "laundry"])
    }

    func testOrders() {
        let sounds = [Sound(path: "/m/b.wav", size: 0, modified: 30, created: 1, info: AudioInfo(duration: 5, sampleRate: 1, channels: 1)),
                      Sound(path: "/m/a.wav", size: 0, modified: 10, created: 3, info: AudioInfo(duration: 9, sampleRate: 1, channels: 1)),
                      Sound(path: "/m/c.wav", size: 0, modified: 20, created: 2, info: AudioInfo(duration: 1, sampleRate: 1, channels: 1))]
        func names(_ order: Order, _ isReversed: Bool = false) -> String { Snapshot(sounds, folders: [], order: order, isReversed: isReversed).sounds.map(\.name.base).joined() }
        XCTAssertEqual(Order.allCases.map { names($0) }, ["acb", "bca", "abc", "cba"])
        XCTAssertEqual(Order.allCases.map { names($0, true) }, ["bca", "acb", "cba", "abc"])
        XCTAssertEqual(Order(rawValue: 0), .modified, "what people already have saved")
    }

    func testCreationDatesArriveWithoutReadingAgain() {
        let old = Sound(path: "/m/a.wav", size: 1, modified: 5, info: .unreadable)
        let found = ScanResult(files: [FileStamp(path: "/m/a.wav", size: 1, modified: 5, created: 4)])
        let changes = Scanner.changes(known: ["/m/a.wav": old], root: "/m", found: found)
        XCTAssertEqual(changes.changed, [])
        XCTAssertEqual(changes.dated, ["/m/a.wav": 4])
        var dated = old
        dated.created = 4
        XCTAssertTrue(Scanner.changes(known: ["/m/a.wav": dated], root: "/m", found: found).isEmpty)
    }

    func testStickySounds() {
        let sounds = ["/m/a.wav", "/m/b+x.wav", "/m/c+x.wav"].map { Sound(path: $0, size: 0, modified: 0) }
        XCTAssertEqual(Query(source: .untagged).filter(sounds, also: ["/m/b+x.wav"]), ["/m/a.wav", "/m/b+x.wav"])
    }

    #if canImport(Darwin)
    func testTrashAndBack() throws {
        let path = try file("lámina+metal.wav", bytes: 9, age: 500); try file("lámina+metal.wav.asd")
        try OwnTags.write(["dry"], to: path)
        let before = Scanner.stamp(URL(fileURLWithPath: path))!
        let trash = try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: dir, create: false)
        for isReachable in [true, false] {
            let trashed = try Trashed(path)
            XCTAssertEqual(trashed.path, path)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
            // never over another file that took its name meanwhile
            try file("lámina+metal.wav", bytes: 1)
            XCTAssertThrowsError(try trashed.restore()) { XCTAssertEqual($0 as? Retag.Failure, .taken("lámina+metal.wav")) }
            try FileManager.default.removeItem(atPath: path)
            // what the app sees when macOS does not let it into the Trash, or when it has been emptied
            if !isReachable {
                for name in try FileManager.default.contentsOfDirectory(atPath: trash.path) where name.precomposedStringWithCanonicalMapping.hasPrefix("lámina+metal") {
                    try FileManager.default.removeItem(at: trash.appendingPathComponent(name))
                }
            }
            try trashed.restore()
            let after = Scanner.stamp(URL(fileURLWithPath: path))!
            XCTAssertEqual([after.modified, after.created, Double(after.size)], [before.modified, before.created, 9], "reachable: \(isReachable)")
            XCTAssertEqual(after.ownTags, ["dry"])
            XCTAssertTrue(FileManager.default.fileExists(atPath: path + ".asd"))
        }
        XCTAssertThrowsError(try Trashed(dir.path + "/none.wav"))
    }
    #endif

    func testMentions() {
        func set(_ body: String) -> Mentions { Mentions.live(Data("<Ableton><SampleRef><FileRef>\(body)</FileRef></SampleRef></Ableton>".utf8)) }
        let new = set("<RelativePath Value=\"../kick.wav\" /><Path Value=\"/m/R&amp;B/lámina.wav\" /><Path Value=\"/Library/x.vst3\" /><Name Value=\"kick.wav\" />")
        XCTAssertEqual(new.paths, ["/m/R&B/lámina.wav"])
        XCTAssertEqual(new.names, [])
        XCTAssertEqual(set("<Name Value=\"kick.wav\" /><Name Value=\"Track 1\" />").names, ["kick.wav"])
        XCTAssertEqual(set("<Path Value=\"unfinished"), Mentions())

        let patch = Mentions.max(Data("""
            { "boxes" : [ { "text" : "buffer~ a kick.wav 1000" }, { "text" : "prepend \\"my snare.aif\\", bang" }, { "text" : "comment 3.5 wav" },
              { "filename" : "long name here.wav" }, { "absolutepath" : "Macintosh HD:/Users/o/Music/hat 1.wav" }, { "clip" : "/Users/o/b.flac" }, { "p" : "samples/tom.wav" } ] }
            """.utf8))
        XCTAssertEqual(patch.paths, ["/Users/o/Music/hat 1.wav", "/Users/o/b.flac"])
        XCTAssertTrue(patch.names.isSuperset(of: ["kick.wav", "my snare.aif", "long name here.wav", "tom.wav"]))
        XCTAssertFalse(patch.names.contains("wav"))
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
        XCTAssertEqual(names(.folder("/m/Max"), "", .modified), ["tubo", "Lámina"])
        XCTAssertEqual(names(.all, "-"), ["Lámina", "lluvia", "tubo"])
    }

    func testSnapshot() {
        let all = ["/m/a+x+y.wav", "/m/b+x.wav", "/m/in/c.wav"].enumerated().map { Sound(path: $1, size: 1, modified: Double($0)) }
        let snapshot = Snapshot(all, folders: ["/m", "/m/in", "/empty"], order: .modified)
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
        a.info = AudioInfo(duration: 1.5, sampleRate: 48000, channels: 2)
        let wave = (0..<1024).map { UInt8($0 % 256) }
        var c = Sound(path: "/m/c.wav", size: 1, modified: 2); c.info = .unreadable
        do {
            let store = try Store(url: url)
            try store.setFolders(["/z", "/a"])
            try store.save([a, b, c], peaks: [a.path: wave])
            try store.remove([b.path])
        }
        let store = try Store(url: url)
        XCTAssertEqual(try store.folders(), ["/z", "/a"])
        XCTAssertEqual(try store.sounds().sorted { $0.path < $1.path }, [a, c].sorted { $0.path < $1.path })
        let reader = try Store(url: url, readOnly: true)
        XCTAssertEqual(try reader.peaks(a.path), wave)
        XCTAssertEqual(try reader.peaks(c.path), [])
        XCTAssertEqual(try reader.peaks("/not/here.wav"), [])
        // the reader sees what the writer saves later
        try store.save([c], peaks: [c.path: [1, 2, 3]])
        XCTAssertEqual(try reader.peaks(c.path), [1, 2, 3])
        XCTAssertThrowsError(try reader.save([b]))
    }

    func testMovingInTheStore() throws {
        let store = try Store(url: dir.appendingPathComponent("library.sqlite"))
        let old = Sound(path: "/m/kick.wav", size: 1, modified: 2, info: AudioInfo(duration: 1, sampleRate: 48000, channels: 1))
        try store.save([old], peaks: [old.path: [7, 8]])
        let change = Retag(from: old.path, to: "/m/kick+metal.wav", before: nil, after: nil)
        try store.move([change])
        XCTAssertEqual(try store.sounds(), [old.retagged(change)])
        XCTAssertEqual(try store.peaks("/m/kick+metal.wav"), [7, 8])
        try store.move([Retag(from: change.to, to: change.to, before: nil, after: ["a", "b"])])
        XCTAssertEqual(try store.sounds()[0].tags, ["a", "b"])
        try store.move([Retag(from: change.to, to: change.to, before: nil, after: [])])
        XCTAssertEqual(try store.sounds()[0].ownTags, [])
    }

    /// The library of the version before tags could be written.
    func testOldLibraryKeepsItsWaveforms() throws {
        let url = dir.appendingPathComponent("library.sqlite")
        var db: OpaquePointer?
        sqlite3_open(url.path, &db)
        sqlite3_exec(db, """
            CREATE TABLE folders (path TEXT PRIMARY KEY, position INTEGER NOT NULL);
            CREATE TABLE sounds (path TEXT PRIMARY KEY, size INTEGER NOT NULL, modified REAL NOT NULL, duration REAL, rate REAL, channels INTEGER, peaks BLOB) WITHOUT ROWID;
            INSERT INTO folders VALUES ('/m', 0); INSERT INTO sounds VALUES ('/m/a+x.wav', 3, 4.5, 2, 48000, 2, x'0102'); PRAGMA user_version = 1;
            """, nil, nil, nil)
        sqlite3_close(db)
        defer { XCTAssertEqual(try Store(url: url).sounds().map(\.created), [77]) }
        for _ in 0..<2 { // the second time there is nothing to convert
            let store = try Store(url: url)
            XCTAssertEqual(try store.folders(), ["/m"])
            XCTAssertEqual(try store.sounds(), [Sound(path: "/m/a+x.wav", size: 3, modified: 4.5, info: AudioInfo(duration: 2, sampleRate: 48000, channels: 2))])
            XCTAssertEqual(try store.peaks("/m/a+x.wav"), [1, 2])
        }
        let store = try Store(url: url)
        try store.date(["/m/a+x.wav": 77])
        XCTAssertEqual(try store.peaks("/m/a+x.wav"), [1, 2], "a date does not touch the rest")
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

    func testPeaksWithMoreColumns() {
        var builder = PeakBuilder(totalFrames: 1000, columns: 250)
        var samples = [Float](repeating: 0, count: 1000); samples[501] = 1
        samples.withUnsafeBufferPointer { builder.add(channels: [$0.baseAddress!], frames: 1000) }
        let peaks = builder.finish()
        XCTAssertEqual(peaks.count, 250)
        XCTAssertEqual(peaks.firstIndex(of: 255), 125)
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
        let info = AudioInfo(duration: 1, sampleRate: 48000, channels: 2)
        let wave = [UInt8](repeating: 9, count: 1024)
        let all = (0..<50_000).map { Sound(path: "/Users/oscar/Music/sonidos/pack \($0 % 400)/Kicks/BD Kick \($0)+metal+t\($0 % 9).wav", size: 1, modified: Double($0 % 7000), info: info) }
        let store = try Store(url: dir.appendingPathComponent("big.sqlite"))
        try time("save") { try store.save(all, peaks: Dictionary(uniqueKeysWithValues: all.map { ($0.path, wave) })) }
        try time("40 waveforms") { for sound in all.prefix(40) { XCTAssertEqual(try store.peaks(sound.path).count, 1024) } }
        XCTAssertEqual(try time("load") { try store.sounds() }.count, all.count)
        for order in Order.allCases { _ = time("snapshot by \(order)") { Snapshot(all, folders: ["/Users/oscar/Music/sonidos", "/x"], order: order) } }
        let snapshot = Snapshot(all, folders: [], order: .modified)
        XCTAssertFalse(time("filter by text") { Query(text: "kick metal -400").filter(snapshot.sounds) }.isEmpty)
        XCTAssertEqual(time("filter by folder") { Query(source: .folder("/Users/oscar/Music/sonidos")).filter(snapshot.sounds) }.count, all.count)
    }
}
