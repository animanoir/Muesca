import AppKit
import MuescaCore

extension Order {
    var title: String {
        switch self {
        case .created: "Date Created"
        case .modified: "Date Modified"
        case .name: "Name"
        case .duration: "Duration"
        }
    }

    /// The usual direction and the opposite one.
    var directions: (String, String) {
        switch self {
        case .created, .modified: ("Newest First", "Oldest First")
        case .name: ("A to Z", "Z to A")
        case .duration: ("Shortest First", "Longest First")
        }
    }

    /// What the button over the list says.
    func phrase(isReversed: Bool) -> String {
        switch self {
        case .created: isReversed ? "Oldest created" : "Newest created"
        case .modified: isReversed ? "Oldest modified" : "Newest modified"
        case .name: isReversed ? "Name, Z to A" : "Name, A to Z"
        case .duration: isReversed ? "Longest first" : "Shortest first"
        }
    }

    /// The same entries in the View menu and in the button. The window controller answers them and marks the current ones.
    @MainActor static func menuItems() -> [NSMenuItem] {
        let orders = allCases.map { order in
            let item = NSMenuItem(title: order.title, action: #selector(MainWindowController.changeOrder(_:)), keyEquivalent: "")
            item.tag = order.rawValue
            return item
        }
        let directions = [0, 1].map { tag in
            let item = NSMenuItem(title: "", action: #selector(MainWindowController.changeDirection(_:)), keyEquivalent: "")
            item.tag = tag
            return item
        }
        return orders + [.separator()] + directions
    }
}
