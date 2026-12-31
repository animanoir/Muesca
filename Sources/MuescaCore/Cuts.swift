import Foundation

/// The parts removed from a sound. Only a list of times: the audio is not touched until it is saved.
public struct Cuts: Equatable, Sendable {
    public typealias Part = ClosedRange<Double>

    public let duration: Double
    /// Sorted and never touching each other.
    public private(set) var removed: [Part] = []
    private var history: [[Part]] = []

    /// Shorter leftovers than this are not a sound, only a click.
    public static let shortest = 0.002

    public init(duration: Double) { self.duration = max(0, duration) }

    public var isEmpty: Bool { removed.isEmpty }
    public var canUndo: Bool { !history.isEmpty }

    // MARK: What is left

    /// The parts that stay, in order.
    public var kept: [Part] {
        var out: [Part] = [], from = 0.0
        for part in removed {
            if part.lowerBound - from >= Cuts.shortest { out.append(from...part.lowerBound) }
            from = part.upperBound
        }
        if duration - from >= Cuts.shortest { out.append(from...duration) }
        return out
    }

    /// What is left to hear from a point of the original on.
    public func kept(from time: Double) -> [Part] {
        kept.compactMap { part in
            guard part.upperBound - time >= Cuts.shortest else { return nil }
            return max(part.lowerBound, time)...part.upperBound
        }
    }

    public var length: Double { Cuts.length(of: kept) }

    public static func length(of parts: [Part]) -> Double { parts.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

    /// After hearing `elapsed` seconds of these parts, the point of the original where we are.
    public static func position(after elapsed: Double, in parts: [Part]) -> Double {
        var left = elapsed
        for part in parts {
            let length = part.upperBound - part.lowerBound
            if left < length { return part.lowerBound + left }
            left -= length
        }
        return parts.last?.upperBound ?? 0
    }

    // MARK: Editing

    public mutating func remove(_ part: Part) { set(removed + [part]) }

    public mutating func keepOnly(_ part: Part) { set(removed + [0...max(0, part.lowerBound), min(duration, part.upperBound)...duration]) }

    /// Brings back the removed part under this point.
    @discardableResult
    public mutating func restore(at time: Double) -> Bool {
        guard let index = removed.firstIndex(where: { $0.contains(time) }) else { return false }
        var list = removed
        list.remove(at: index)
        set(list)
        return true
    }

    /// Replaces one removed part, after dragging one of its edges.
    public mutating func change(_ index: Int, to part: Part) {
        guard removed.indices.contains(index) else { return }
        var list = removed
        list[index] = part
        set(list)
    }

    public mutating func undo() { if let last = history.popLast() { removed = last } }

    private mutating func set(_ list: [Part]) {
        let new = Cuts.merge(list, within: duration)
        guard new != removed else { return }
        history.append(removed)
        removed = new
    }

    private static func merge(_ list: [Part], within duration: Double) -> [Part] {
        var out: [Part] = []
        for part in list.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            var low = max(0, min(duration, part.lowerBound)), high = max(0, min(duration, part.upperBound))
            // A sliver at either end goes with the cut next to it.
            if low < shortest { low = 0 }
            if duration - high < shortest { high = duration }
            guard high - low >= shortest else { continue }
            if let last = out.last, low - last.upperBound < shortest {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, high)
            } else {
                out.append(low...high)
            }
        }
        return out
    }
}
