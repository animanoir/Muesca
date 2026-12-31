import AVFoundation
import MuescaCore

public enum AudioProbe {
    /// Decodes the file once, in small pieces. The peaks are empty when it cannot be read.
    public static func read(_ url: URL) -> (info: AudioInfo, peaks: [UInt8]) {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0, let peaks = peaks(of: file, columns: PeakBuilder.columns) else { return (.unreadable, []) }
        let format = file.processingFormat
        return (AudioInfo(duration: Double(file.length) / format.sampleRate, sampleRate: format.sampleRate, channels: Int(format.channelCount)), peaks)
    }

    /// Peaks fine enough to zoom in: one for every 8 frames, or fewer in very long files so they never take more than 4 MB.
    public static func finePeaks(_ url: URL) -> [UInt8] {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return [] }
        return peaks(of: file, columns: Int(min(4_000_000, max(Int64(PeakBuilder.columns), file.length / 8)))) ?? []
    }

    private static func peaks(of file: AVAudioFile, columns: Int) -> [UInt8]? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 16) else { return nil }
        var builder = PeakBuilder(totalFrames: Int(file.length), columns: columns)
        while file.framePosition < file.length {
            guard (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            builder.add(channels: (0..<Int(file.processingFormat.channelCount)).map { UnsafePointer(data[$0]) }, frames: Int(buffer.frameLength))
        }
        return builder.finish()
    }

    /// The moment closest to `time`, within 5 ms, where the first channel crosses zero. A cut there does not click.
    public static func zeroCrossing(_ url: URL, near time: Double) -> Double {
        guard let file = try? AVAudioFile(forReading: url) else { return time }
        let rate = file.processingFormat.sampleRate
        let target = AVAudioFramePosition((time * rate).rounded()), reach = AVAudioFramePosition(rate * 0.005)
        guard target > 0, target < file.length else { return time }
        let first = max(0, target - reach), count = AVAudioFrameCount(min(file.length, target + reach) - first)
        guard count > 1, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { return time }
        file.framePosition = first
        guard (try? file.read(into: buffer, frameCount: count)) != nil, let samples = buffer.floatChannelData?[0] else { return time }
        let middle = Int(target - first), last = Int(buffer.frameLength)
        for distance in 0..<max(middle, last - middle) {
            for i in [middle - distance, middle + distance] where i > 0 && i < last {
                if (samples[i - 1] <= 0) != (samples[i] <= 0) { return Double(first + AVAudioFramePosition(i)) / rate }
            }
        }
        return time
    }
}
