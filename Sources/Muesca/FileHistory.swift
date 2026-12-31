import Foundation
import MuescaAudio
import MuescaCore

/// Tags and deletes files, one order after another, and remembers how to undo both.
/// Files that a Live Set or a Max patch uses keep their name, and their tags go inside the file.
final class FileHistory: @unchecked Sendable {
    struct Outcome {
        /// Sounds that went to the Trash, or that came back from it.
        var trashed: [String] = []
        var restored: [String] = []
        var isAboutTrash = false
        var changes: [Retag] = []
        /// The files that kept their name.
        var kept = 0
        var failed = 0
        var problem: String?
        var canUndo = false
    }

    private enum Step { case tags([Retag]), trash([Trashed]) }

    private let queue = DispatchQueue(label: "muesca.files", qos: .userInitiated)
    private let usage: UsageIndex
    // Only touched on the queue.
    private var history: [Step] = []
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
            if !outcome.changes.isEmpty { self.remember(.tags(outcome.changes)) }
        }
    }

    /// Who uses these sounds, so as to ask before deleting them.
    func users(of paths: [String], then finish: @escaping @MainActor ([String: [String]]) -> Void) {
        queue.async {
            let now = paths.map { (asked: $0, path: self.current($0)) }, users = self.usage.users(of: now.map(\.path))
            let found = Dictionary(now.compactMap { one in users[one.path].map { (one.asked, $0) } }, uniquingKeysWith: { first, _ in first })
            DispatchQueue.main.async { finish(found) }
        }
    }

    func trash(_ paths: [String], then finish: @escaping @MainActor (Outcome) -> Void) {
        run(finish) { outcome in
            outcome.isAboutTrash = true
            var done: [Trashed] = []
            for path in paths {
                do { done.append(try Trashed(self.current(path))) } catch {
                    outcome.failed += 1
                    outcome.problem = outcome.problem ?? error.localizedDescription
                }
            }
            outcome.trashed = done.map(\.path)
            if !done.isEmpty { self.remember(.trash(done)) }
        }
    }

    /// Lets go of what was kept aside to undo. For when the app quits.
    func close() { queue.sync { history = [] } }

    private func remember(_ step: Step) { history = history.suffix(99) + [step] }

    func undo(then finish: @escaping @MainActor (Outcome) -> Void) {
        run(finish) { outcome in
            func attempt(_ work: () throws -> Void) {
                do { try work() } catch {
                    outcome.failed += 1
                    outcome.problem = outcome.problem ?? error.localizedDescription
                }
            }
            switch self.history.popLast() {
            case .tags(let changes): for change in changes.reversed() { attempt { outcome.changes.append(try change.undone()) } }
            case .trash(let files):
                outcome.isAboutTrash = true
                for file in files { attempt { try file.restore(); outcome.restored.append(file.path) } }
            case nil: break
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
