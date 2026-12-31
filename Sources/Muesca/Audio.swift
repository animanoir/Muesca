import AVFoundation
import MuescaCore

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

/// Plays one file at a time, straight from disk.
@MainActor
final class Player: NSObject {
    /// The sound reached its end, or the output device changed.
    var onStop: () -> Void = {}
    private(set) var isPlaying = false

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private var start = 0.0
    private var length = 0.0
    private var turn = 0

    override init() {
        super.init()
        engine.attach(node)
        NotificationCenter.default.addObserver(self, selector: #selector(deviceChanged), name: .AVAudioEngineConfigurationChange, object: engine)
    }

    func play(_ url: URL, from fraction: Double = 0) throws {
        turn += 1 // from here on, the end of the previous sound is not our end
        node.stop()
        isPlaying = false
        let file = try AVAudioFile(forReading: url)
        let first = AVAudioFramePosition(Double(file.length) * max(0, min(0.999, fraction)))
        let frames = AVAudioFrameCount(clamping: file.length - first)
        guard frames > 0 else { return }

        if format != file.processingFormat {
            engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
            format = file.processingFormat
        }
        let mine = turn
        node.scheduleSegment(file, startingFrame: first, frameCount: frames, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.turn == mine else { return }
                self.stop()
                self.onStop()
            }
        }
        if !engine.isRunning { try engine.start() }
        node.play()
        start = Double(first) / file.processingFormat.sampleRate
        length = Double(file.length) / file.processingFormat.sampleRate
        isPlaying = true
    }

    func stop() {
        turn += 1
        node.stop()
        engine.pause() // no audio thread, no CPU, while nothing sounds
        isPlaying = false
    }

    /// From 0 to 1.
    var progress: Double {
        guard isPlaying, length > 0, let now = node.lastRenderTime, let time = node.playerTime(forNodeTime: now) else { return start / max(length, 0.001) }
        return min(1, (start + Double(max(0, time.sampleTime)) / time.sampleRate) / length)
    }

    /// Headphones or interface plugged in or out: the engine has already stopped itself.
    @objc private func deviceChanged() {
        DispatchQueue.main.async {
            self.format = nil
            guard self.isPlaying else { return }
            self.stop()
            self.onStop()
        }
    }
}
