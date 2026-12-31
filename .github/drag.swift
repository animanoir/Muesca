// Drags with the mouse from one screen point to another: drag.swift x1 y1 x2 y2
import CoreGraphics
import Foundation

let n = CommandLine.arguments.dropFirst().compactMap(Double.init)
let from = CGPoint(x: n[0], y: n[1]), to = CGPoint(x: n[2], y: n[3])
func post(_ type: CGEventType, _ point: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(30_000)
}
post(.mouseMoved, from)
post(.leftMouseDown, from)
for step in 1...40 {
    let t = Double(step) / 40
    post(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
}
usleep(500_000)
post(.leftMouseUp, to)
