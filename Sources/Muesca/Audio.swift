import AVFoundation
import MuescaCore
import os

enum AudioProbe {
    /// Decodes the file once, in small pieces.
    static func read(_ url: URL) -> AudioInfo {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 16)
        else { return .unreadable }
        let format = file.processingFormat
        var peaks = PeakBuilder(totalFrames: Int(file.length))
        while file.framePosition < file.length {
            guard (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            peaks.add(channels: (0..<Int(format.channelCount)).map { UnsafePointer(data[$0]) }, frames: Int(buffer.frameLength))
        }
        return AudioInfo(duration: Double(file.length) / format.sampleRate, sampleRate: format.sampleRate, channels: Int(format.channelCount), peaks: peaks.finish())
    }
}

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

    init() {
        deck.onDeviceChange = { [weak self] in
            // Headphones pulled out: stay here instead of jumping to the speakers.
            if let self, self.state == .playing { self.pause() }
        }
    }

    /// Shows the sound without playing it.
    func cue(_ path: String) {
        deck.stop()
        prepare(path, at: 0)
        state = .stopped
    }

    func play(_ path: String, from fraction: Double = 0) {
        prepare(path, at: fraction)
        state = .loading
        deck.play(URL(fileURLWithPath: path), from: fraction) { [weak self] result in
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
        if state == .playing, duration > 0, let elapsed = deck.elapsed { place = min(1, origin + elapsed / duration) }
        return place
    }

    /// True once samples are really coming out.
    var isSounding: Bool { state == .playing && (deck.elapsed ?? 0) > 0 }

    private func prepare(_ path: String, at fraction: Double) {
        if path != self.path { duration = 0 }
        self.path = path
        hasFailed = false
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
    func play(_ url: URL, from fraction: Double, started: @escaping @MainActor (Result<Double, Error>) -> Void, ended: @escaping @MainActor () -> Void) {
        let mine = next()
        queue.async {
            // Holding an arrow key asks for dozens of sounds: open only the last one.
            guard self.isCurrent(mine) else { return }
            self.node.stop()
            let result = Result { try self.start(url, from: fraction, turn: mine, ended: ended) }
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

    private func start(_ url: URL, from fraction: Double, turn mine: Int, ended: @escaping @MainActor () -> Void) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        let first = AVAudioFramePosition(Double(file.length) * max(0, min(0.999, fraction)))
        let frames = AVAudioFrameCount(clamping: file.length - first)
        guard frames > 0 else { throw Empty() }
        if format != file.processingFormat {
            engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
            format = file.processingFormat
        }
        node.scheduleSegment(file, startingFrame: first, frameCount: frames, at: nil, completionCallbackType: .dataPlayedBack) { _ in
            DispatchQueue.main.async { if self.isCurrent(mine) { ended() } }
        }
        if !engine.isRunning { try engine.start() }
        node.play()
        return Double(file.length) / file.processingFormat.sampleRate
    }

    private func next() -> Int { turn.withLock { $0 += 1; return $0 } }
    private func isCurrent(_ mine: Int) -> Bool { turn.withLock { $0 == mine } }
}
