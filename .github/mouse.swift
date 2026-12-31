// mouse.swift x y            clicks
// mouse.swift x1 y1 x2 y2    drags
// mouse.swift right x y      right-clicks
import CoreGraphics
import Foundation

let n = CommandLine.arguments.dropFirst().compactMap(Double.init)
let from = CGPoint(x: n[0], y: n[1])
let isRight = CommandLine.arguments.contains("right")
func post(_ type: CGEventType, _ point: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: isRight ? .right : .left)?.post(tap: .cghidEventTap)
    usleep(30_000)
}
post(.mouseMoved, from)
post(isRight ? .rightMouseDown : .leftMouseDown, from)
if n.count == 4 {
    let to = CGPoint(x: n[2], y: n[3])
    for step in 1...40 {
        let t = Double(step) / 40
        post(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
    }
    usleep(500_000)
    post(.leftMouseUp, to)
} else {
    post(isRight ? .rightMouseUp : .leftMouseUp, from)
}
