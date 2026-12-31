import AppKit
import MuescaAudio
import MuescaCore

@main
enum Main {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate // unowned by NSApplication; `run` never returns, so this local keeps it alive
        app.setActivationPolicy(.regular)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: MainWindowController?
    private var early: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        Theme.registerFonts()
        Theme.apply()
        NSApp.mainMenu = MainMenu.make()
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("Muesca", isDirectory: true)
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let library = try Library(at: support.appendingPathComponent("library.sqlite"))
            let usage = UsageIndex(cache: support.appendingPathComponent("usage.plist"))
            let controller = MainWindowController(library: library, usage: usage)
            self.controller = controller
            controller.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            library.start()
            controller.add(early)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Muesca could not open its library"
            alert.informativeText = "\(error)"
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let names = controller?.unsaved, !names.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = names.count == 1 ? "Quit without saving the cuts to “\(names[0])”?" : "Quit without saving the cuts to \(names.count) sounds?"
        alert.informativeText = "The original files are untouched. Only the cuts would be lost."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Folders dropped on the Dock icon. They can arrive before the window exists.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let controller { controller.add(urls) } else { early += urls }
    }
}

@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let bar = NSMenu()
        add(to: bar, "Muesca", [
            item("About Muesca", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .separator(),
            item("Hide Muesca", #selector(NSApplication.hide(_:)), "h"), .separator(),
            item("Quit Muesca", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add(to: bar, "File", [
            item("Add Folder…", #selector(MainWindowController.addFolder(_:)), "o"),
            item("Show in Finder", #selector(MainWindowController.showInFinder(_:)), "r"), .separator(),
            item("Save Cuts as New Sound", #selector(MainWindowController.saveCuts(_:)), "s"),
            item("Replace Original with Cuts", #selector(MainWindowController.replaceWithCuts(_:)), "S"), .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        // The text field needs these to answer ⌘C, ⌘V and ⌘A.
        add(to: bar, "Edit", [
            item("Undo", #selector(MainWindowController.undoLast(_:)), "z"), item("Redo", Selector(("redo:")), "Z"), .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"), .separator(),
            item("Find", #selector(MainWindowController.focusSearch(_:)), "f"),
            item("Edit Tags", #selector(MainWindowController.editTags(_:)), "l"),
            item("Cut Parts of This Sound", #selector(MainWindowController.toggleEditor(_:)), "e"),
        ])
        let orders = zip(Order.allCases, ["Newest First", "Name", "Duration"]).map { order, title in
            let entry = item(title, #selector(MainWindowController.changeOrder(_:)))
            entry.tag = order.rawValue
            return entry
        }
        let looks = zip(Theme.Look.allCases, ["Light", "Dark", "Match System"]).map { look, title in
            let entry = item(title, #selector(MainWindowController.changeLook(_:)))
            entry.tag = look.rawValue
            return entry
        }
        add(to: bar, "View", orders + [.separator()] + looks + [.separator(), item("Float over Other Apps", #selector(MainWindowController.toggleFloat(_:)), "t")])
        add(to: bar, "Playback", [
            item("Play or Pause", #selector(MainWindowController.togglePlay(_:)), "p"),
            item("Stop", #selector(MainWindowController.stopPlaying(_:)), "."), .separator(),
            item("Volume Up", #selector(MainWindowController.volumeUp(_:)), "\u{F700}"),
            item("Volume Down", #selector(MainWindowController.volumeDown(_:)), "\u{F701}"), .separator(),
            item("Play on Select", #selector(MainWindowController.togglePlayOnSelect(_:))),
        ])
        return bar
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
        NSMenuItem(title: title, action: action, keyEquivalent: key)
    }

    private static func add(to bar: NSMenu, _ title: String, _ items: [NSMenuItem]) {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        bar.addItem(holder)
    }
}
