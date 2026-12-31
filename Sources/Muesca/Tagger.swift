import Foundation
import MuescaAudio
import MuescaCore

/// Writes tags to disk, one order after another, and remembers how to undo them.
/// Files that a Live Set or a Max patch uses keep their name, and their tags go inside the file.
final class Tagger: @unchecked Sendable {
    struct Outcome {
        var changes: [Retag] = []
        /// The files that kept their name.
        var kept = 0
        var failed = 0
        var problem: String?
        var canUndo = false
    }

    private let queue = DispatchQueue(label: "muesca.tags", qos: .userInitiated)
    private let usage: UsageIndex
    // Only touched on the queue.
    private var history: [[Retag]] = []
    /// Where files went. An order can have been given with the name that a sound had before the previous one was carried out.
    private var moved: [String: String] = [:]

    init(usage: UsageIndex) { self.usage = usage }

    /// `used` are files known to be in use for other reasons. With `renamesUsed` everything is renamed.
    func apply(_ items: [TagEdit.Item], used: Set<String>, renamesUsed: Bool, then finish: @escaping @MainActor (Outcome) -> Void) {
        run(finish) { outcome in
            let found = items.map { (path: self.current($0.path), item: $0) }
            let users = renamesUsed ? [:] : self.usage.users(of: found.map(\.path))
            for (path, item) in found {
                let keepsName = !renamesUsed && (users[path] != nil || used.contains(item.path))
                do {
                    let change = try Retag.apply(item.tags, to: path, keepsName: keepsName)
                    guard change.from != change.to || change.before != change.after else { continue }
                    outcome.changes.append(change)
                    if keepsName { outcome.kept += 1 }
                } catch {
                    outcome.failed += 1
                    outcome.problem = outcome.problem ?? error.localizedDescription
                }
            }
            if !outcome.changes.isEmpty { self.history = self.history.suffix(99) + [outcome.changes] }
        }
    }

    func undo(then finish: @escaping @MainActor (Outcome) -> Void) {
        run(finish) { outcome in
            for change in (self.history.popLast() ?? []).reversed() {
                do { outcome.changes.append(try change.undone()) } catch {
                    outcome.failed += 1
                    outcome.problem = outcome.problem ?? error.localizedDescription
                }
            }
        }
    }

    private func run(_ finish: @escaping @MainActor (Outcome) -> Void, _ work: @escaping (inout Outcome) -> Void) {
        queue.async {
            var outcome = Outcome()
            work(&outcome)
            for change in outcome.changes where change.from != change.to { self.moved[change.from] = change.to }
            outcome.canUndo = !self.history.isEmpty
            let result = outcome
            DispatchQueue.main.async { finish(result) }
        }
    }

    private func current(_ path: String) -> String {
        var path = path, steps = 0
        while steps < 100, !FileManager.default.fileExists(atPath: path), let next = moved[path] { path = next; steps += 1 }
        return path
    }
}
