import AppKit

/// Metalheart, with the same values as Ether. Views read these tokens and never name a colour.
enum Theme {
    static let base = color(0xE6EAEA)
    static let panel = color(0xF7F9F9, 0.88)
    static let field = color(0xF7F9F9)
    static let strip = color(0xF7F9F9, 0.75)
    static let line = color(0xB4BCBE)
    static let ink = color(0x1F2629)
    static let dim = color(0x4D585C)
    static let onInk = color(0xF3F5F5)
    static let accent = color(0xC2410C)
    static let marked = color(0xF3D5C6)
    static let gone = color(0xD9DFE0)

    enum Weight: String { case regular = "Regular", medium = "Medium", semibold = "SemiBold" }

    static func font(_ size: CGFloat, _ weight: Weight = .regular) -> NSFont {
        NSFont(name: "ChakraPetch-\(weight.rawValue)", size: size) ?? .systemFont(ofSize: size, weight: weight == .regular ? .regular : weight == .medium ? .medium : .semibold)
    }

    static func registerFonts() {
        for url in Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? [] {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// The control shape: top right and bottom left rounded, the other two square. For flipped views.
    static func slab(_ rect: NSRect, radius: CGFloat) -> NSBezierPath {
        let r = min(radius, rect.height / 2, rect.width / 2)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX, y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX - r, y: rect.minY))
        path.appendArc(from: NSPoint(x: rect.maxX, y: rect.minY), to: NSPoint(x: rect.maxX, y: rect.minY + r), radius: r)
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
        path.line(to: NSPoint(x: rect.minX + r, y: rect.maxY))
        path.appendArc(from: NSPoint(x: rect.minX, y: rect.maxY), to: NSPoint(x: rect.minX, y: rect.maxY - r), radius: r)
        path.close()
        return path
    }

    /// Draws one truncated line, vertically centred in `rect`.
    static func draw(_ text: String, in rect: NSRect, font: NSFont, color: NSColor, align: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = .byTruncatingMiddle
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        let height = ceil(line.size().height)
        line.draw(with: NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// One bar per point, each the loudest of the peaks it covers.
    static func drawWave(_ peaks: [UInt8], in rect: NSRect, color: NSColor) {
        guard !peaks.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        let bars = max(1, Int(rect.width)), half = rect.height / 2 - 2
        var rects: [CGRect] = []
        rects.reserveCapacity(bars)
        for i in 0..<bars {
            let from = i * peaks.count / bars, to = max(from + 1, (i + 1) * peaks.count / bars)
            let reach = max(0.5, CGFloat(peaks[from..<to].max() ?? 0) / 255 * half)
            rects.append(CGRect(x: rect.minX + CGFloat(i), y: rect.midY - reach, width: 1, height: reach * 2))
        }
        context.setFillColor(color.cgColor)
        context.fill(rects)
    }

    private static func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
}

final class SlabButton: NSButton {
    /// An SF Symbol to draw instead of the title, which is still what VoiceOver reads.
    var symbol: String? { didSet { if symbol != oldValue { needsDisplay = true } } }
    var isPrimary = false
    /// Only these stay dark after a click.
    var isToggle = false { didSet { setButtonType(isToggle ? .pushOnPushOff : .momentaryChange) } }

    convenience init(_ title: String, target: AnyObject?, action: Selector) {
        self.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        font = Theme.font(14)
        isBordered = false
        isToggle = false
        translatesAutoresizingMaskIntoConstraints = false
    }

    override var isFlipped: Bool { true }
    /// With the window floating over Live, the first click already counts.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil((title as NSString).size(withAttributes: [.font: Theme.font(14)]).width) + 28, height: 30)
    }

    override func draw(_ dirtyRect: NSRect) {
        let on = isPrimary != (isToggle && state == .on || isHighlighted)
        let shape = Theme.slab(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 10)
        (on ? Theme.ink : Theme.field).setFill()
        shape.fill()
        (on ? Theme.ink : Theme.line).setStroke()
        shape.stroke()
        let color = (on ? Theme.onInk : Theme.ink).withAlphaComponent(isEnabled ? 1 : 0.4)
        guard let symbol else {
            return Theme.draw(title, in: bounds.insetBy(dx: 6, dy: 0), font: Theme.font(14), color: color, align: .center)
        }
        let style = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold).applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(style) else { return }
        let size = image.size
        image.draw(in: NSRect(x: (bounds.midX - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded(), width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// A flat rectangle of one colour.
final class FillView: NSView {
    private let fill: NSColor
    init(_ fill: NSColor) { self.fill = fill; super.init(frame: .zero); translatesAutoresizingMaskIntoConstraints = false }
    required init?(coder: NSCoder) { fatalError("not used") }
    /// Never fill `dirtyRect` itself: since macOS 14 views do not clip, and it can reach far outside `bounds`.
    override func draw(_ dirtyRect: NSRect) { fill.setFill(); bounds.fill() }
}

/// Scroll bars that float over the content. With a mouse plugged in, macOS would otherwise add a white channel for them.
final class ClearScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style { get { .overlay } set {} }

    convenience init(_ document: NSView) {
        self.init(frame: .zero)
        documentView = document
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        super.scrollerStyle = .overlay
        translatesAutoresizingMaskIntoConstraints = false
    }
}
