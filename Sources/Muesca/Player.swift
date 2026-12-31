import AVFoundation
import MuescaCore
import os

/// What is playing and where it is. The audio itself is the deck's job.
@MainActor
final class Player {
    enum State { case stopped, loading, playing, paused }

    private(set) var state = State.stopped { didSet { onChange() } }
    /// Stays after stopping, so Play repeats the last sound.
    private(set) var path: String?
    private(set) var duration = 0.0
    private(set) var hasFailed = false
    var onChange: () -> Void = {}

    /// From 0 to 1. Squared on its way out, because loudness is not linear.
    var volume = 1.0 { didSet { deck.setVolume(Float(volume * volume)) } }

    private let deck = Deck()
    /// Where playback started, and where it rests while it is not moving. From 0 to 1.
    private var origin = 0.0
    private var place = 0.0
    /// When some parts are skipped, the ones that sound. In seconds of the original.
    private var parts: [Cuts.Part]?

    init() {
        deck.onDeviceChange = { [weak self] in
            // Headphones pulled out: stay here instead of jumping to the speakers.
            if let self, self.state == .playing { self.pause() }
        }
    }

    /// The file has a new name. What is sounding goes on: it is already open.
    func moved(to new: String) { path = new }

    /// The file is gone.
    func forget() {
        deck.stop()
        path = nil
        duration = 0
        place = 0
        hasFailed = false
        state = .stopped
    }

    /// Shows the sound without playing it.
    func cue(_ path: String) {
        deck.stop()
        prepare(path, at: 0)
        duration = 0 // the file may be a new version of the same sound
        state = .stopped
    }

    /// With `parts`, only those sound, one after another, and `fraction` is where the first one begins.
    func play(_ path: String, from fraction: Double = 0, parts: [Cuts.Part]? = nil) {
        prepare(path, at: fraction)
        self.parts = parts
        state = .loading
        deck.play(URL(fileURLWithPath: path), from: fraction, parts: parts) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let duration):
                self.duration = duration
                self.state = .playing
            case .failure:
                self.hasFailed = true
                self.state = .stopped
            }
        } ended: { [weak self] in
            self?.stop()
        }
    }

    func pause() {
        _ = progress
        deck.stop()
        state = .paused
    }

    func stop() {
        deck.stop()
        place = 0
        state = .stopped
    }

    /// From 0 to 1.
    var progress: Double {
        if state == .playing, duration > 0, let elapsed = deck.elapsed {
            place = min(1, parts.map { Cuts.position(after: elapsed, in: $0) / duration } ?? origin + elapsed / duration)
        }
        return place
    }

    /// True once samples are really coming out.
    var isSounding: Bool { state == .playing && (deck.elapsed ?? 0) > 0 }

    private func prepare(_ path: String, at fraction: Double) {
        if path != self.path { duration = 0 }
        self.path = path
        hasFailed = false
        parts = nil
        origin = fraction
        place = fraction
    }
}

/// The audio engine. It works on its own queue: opening a file can be slow (a long MP3, a sleeping drive)
/// and the window must not wait for it.
final class Deck: @unchecked Sendable {
    /// The output changed. The engine has already stopped itself. Called on the main thread.
    var onDeviceChange: @MainActor () -> Void = {}

    private struct Empty: Error {}
    private let queue = DispatchQueue(label: "muesca.deck", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    /// Grows with every order. Whatever belongs to an older one is ignored.
    private let turn = OSAllocatedUnfairLock(initialState: 0)

    init() {
        engine.attach(node)
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.format = nil } // connect again before the next sound
            DispatchQueue.main.async { self.onDeviceChange() }
        }
    }

    func setVolume(_ volume: Float) { queue.async { self.engine.mainMixerNode.outputVolume = volume } }

    /// `started` gets the duration. Both closures are called on the main thread, and only if nothing else was asked meanwhile.
    func play(_ url: URL, from fraction: Double, parts: [Cuts.Part]?, started: @escaping @MainActor (Result<Double, Error>) -> Void, ended: @escaping @MainActor () -> Void) {
        let mine = next()
        queue.async {
            // Holding an arrow key asks for dozens of sounds: open only the last one.
            guard self.isCurrent(mine) else { return }
            self.node.stop()
            let result = Result { try self.start(url, from: fraction, parts: parts, turn: mine, ended: ended) }
            DispatchQueue.main.async { if self.isCurrent(mine) { started(result) } }
        }
    }

    func stop() {
        let mine = next()
        queue.async { if self.isCurrent(mine) { self.node.stop() } }
        // Starting the hardware is slow, so the engine stays on between sounds. After a while of silence it rests and uses no CPU.
        queue.asyncAfter(deadline: .now() + 5) { if self.isCurrent(mine) { self.engine.pause() } }
    }

    /// Seconds heard since the last `play`.
    var elapsed: Double? {
        guard let now = node.lastRenderTime, now.isSampleTimeValid, let time = node.playerTime(forNodeTime: now) else { return nil }
        return Double(max(0, time.sampleTime)) / time.sampleRate
    }

    private func start(_ url: URL, from fraction: Double, parts: [Cuts.Part]?, turn mine: Int, ended: @escaping @MainActor () -> Void) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat, rate = format.sampleRate
        let ranges: [(first: AVAudioFramePosition, frames: AVAudioFrameCount)]
        if let parts {
            ranges = parts.map { part in
                let first = AVAudioFramePosition((part.lowerBound * rate).rounded())
                return (first, AVAudioFrameCount(clamping: min(file.length, AVAudioFramePosition((part.upperBound * rate).rounded())) - first))
            }.filter { $0.frames > 0 }
        } else {
            let first = AVAudioFramePosition(Double(file.length) * max(0, min(0.999, fraction)))
            ranges = [(first, AVAudioFrameCount(clamping: file.length - first))]
        }
        guard let last = ranges.last, last.frames > 0 else { throw Empty() }
        if self.format != format {
            engine.connect(node, to: engine.mainMixerNode, format: format)
            self.format = format
        }
        for range in ranges.dropLast() { node.scheduleSegment(file, startingFrame: range.first, frameCount: range.frames, at: nil) }
        node.scheduleSegment(file, startingFrame: last.first, frameCount: last.frames, at: nil, completionCallbackType: .dataPlayedBack) { _ in
            DispatchQueue.main.async { if self.isCurrent(mine) { ended() } }
        }
        if !engine.isRunning { try engine.start() }
        node.play()
        return Double(file.length) / rate
    }

    private func next() -> Int { turn.withLock { $0 += 1; return $0 } }
    private func isCurrent(_ mine: Int) -> Bool { turn.withLock { $0 == mine } }
}
