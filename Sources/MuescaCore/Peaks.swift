import Foundation

/// Turns a stream of samples into a fixed number of peaks, so the whole file never sits in memory.
public struct PeakBuilder {
    /// Enough for a strip as wide as the window. The editor asks for many more.
    public static let columns = 1024
    private let columns: Int
    private var peaks: [Float]
    private var position = 0
    private let total: Int

    public init(totalFrames: Int, columns: Int = PeakBuilder.columns) {
        total = max(1, totalFrames)
        self.columns = columns
        peaks = [Float](repeating: 0, count: columns)
    }

    public mutating func add(channels: [UnsafePointer<Float>], frames: Int) {
        var done = 0
        while done < frames {
            // A compressed file can report fewer frames than it has: the excess lands in the last column.
            let column = min(columns - 1, (position * columns) / total)
            let next = column == columns - 1 ? Int.max : ((column + 1) * total + columns - 1) / columns
            let end = next == Int.max ? frames : min(frames, done + max(1, next - position))
            var top = peaks[column]
            for channel in channels {
                for i in done..<end {
                    let value = abs(channel[i])
                    if value > top { top = value }
                }
            }
            peaks[column] = top
            position += end - done
            done = end
        }
    }

    /// The 0.6 power lifts quiet detail; it is only for drawing.
    public func finish() -> [UInt8] {
        peaks.indices.map { i in
            // With fewer frames than columns, each frame fills all the columns it covers.
            let source = total < columns ? (i * total / columns) * columns / total : i
            return UInt8(max(0, min(255, (pow(min(1, peaks[source]), 0.6) * 255).rounded())))
        }
    }
}

/// Strip length grows with the logarithm of the duration, so a click and a ten minute take share a screen.
public enum StripScale {
    public static let ticks: [(label: String, seconds: Double)] = [("0.1 s", 0.1), ("1 s", 1), ("10 s", 10), ("1 min", 60), ("16 min", 1000)]

    /// 0 at 0.1 s, 1 at 1000 s.
    public static func fraction(_ seconds: Double) -> Double {
        guard seconds > 0 else { return 0 }
        return max(0, min(1, (log10(seconds) + 1) / 4))
    }
}

public func formatDuration(_ seconds: Double) -> String {
    if seconds < 10 { return String(format: "%.2f s", seconds) }
    if seconds < 60 { return String(format: "%.1f s", seconds) }
    let whole = Int(seconds.rounded())
    if whole < 3600 { return String(format: "%d:%02d", whole / 60, whole % 60) }
    return String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
}

/// "3.2 / 16.2 s" for samples, "1:02 / 3:45" for longer sounds.
public func formatProgress(_ elapsed: Double, of total: Double) -> String {
    if total < 10 { return String(format: "%.2f / %.2f s", elapsed, total) }
    if total < 60 { return String(format: "%.1f / %.1f s", elapsed, total) }
    func clock(_ seconds: Double) -> String {
        let whole = Int(seconds)
        return whole < 3600 ? String(format: "%d:%02d", whole / 60, whole % 60) : String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
    }
    return clock(elapsed) + " / " + clock(total)
}
