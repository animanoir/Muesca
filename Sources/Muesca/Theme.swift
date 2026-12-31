import AppKit

/// Metalheart, in light steel and in dark chrome. Views read these tokens and never name a colour.
@MainActor
enum Theme {
    enum Look: Int, CaseIterable { case light, dark, system }

    static var look: Look {
        get { Look(rawValue: UserDefaults.standard.integer(forKey: "theme")) ?? .light }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "theme"); apply() }
    }

    static func apply() {
        NSApp.appearance = switch look {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }

    static var isDark: Bool { looksDark(NSApp.effectiveAppearance) }
    private nonisolated static func looksDark(_ appearance: NSAppearance) -> Bool { appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    static let base = color(0xE6EAEA, 0x14181A)
    static let panel = color(0xF7F9F9, 0x1B2023, 0.88)
    static let field = color(0xF7F9F9, 0x20262A)
    static let strip = color(0xF7F9F9, 0x2A3236, 0.75)
    /// Behind a waveform, and where text is typed.
    static let paper = color(0xFFFFFF, 0x0F1315)
    static let line = color(0xB4BCBE, 0x46535A)
    static let ink = color(0x1F2629, 0xE4EAEB)
    static let dim = color(0x4D585C, 0x9AA7AB)
    static let onInk = color(0xF3F5F5, 0x14181A)
    static let accent = color(0xC2410C, 0xF0703A)
    static let marked = color(0xF3D5C6, 0x4A2C1E)
    static let gone = color(0xD9DFE0, 0x2B3337)
    /// Waveforms that have not sounded yet, and the ones that were cut out.
    static let rest = color(0x1F2629, 0xE4EAEB, 0.35)
    static let faded = color(0x4D585C, 0x9AA7AB, 0.45)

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

    /// A colour for each look. AppKit asks for the right one whenever something is drawn.
    private static func color(_ light: Int, _ dark: Int, _ alpha: CGFloat = 1) -> NSColor {
        func solid(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
        }
        let day = solid(light), night = solid(dark)
        return NSColor(name: nil) { looksDark($0) ? night : day }
    }
}

final class SlabButton: NSButton {
    /// An SF Symbol to draw instead of the title, which is still what VoiceOver reads.
    var symbol: String? { didSet { if symbol != oldValue { needsDisplay = true } } }
    var isPrimary = false
    /// Draws the mark of a button that opens a menu.
    var opensMenu = false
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
        NSSize(width: ceil((title as NSString).size(withAttributes: [.font: Theme.font(14)]).width) + (opensMenu ? 36 : 28), height: 30)
    }

    override func draw(_ dirtyRect: NSRect) {
        let on = isPrimary != (isToggle && state == .on || isHighlighted)
        let shape = Theme.slab(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 10)
        (on ? Theme.ink : Theme.field).setFill()
        shape.fill()
        (on ? Theme.ink : Theme.line).setStroke()
        shape.stroke()
        let color = (on ? Theme.onInk : Theme.ink).withAlphaComponent(isEnabled ? 1 : 0.4)
        if opensMenu {
            Theme.draw(title, in: NSRect(x: 10, y: 0, width: bounds.width - 32, height: bounds.height), font: Theme.font(14), color: color)
            let x = bounds.maxX - 15, y = bounds.midY, mark = NSBezierPath()
            mark.move(to: NSPoint(x: x - 4, y: y - 2))
            mark.line(to: NSPoint(x: x, y: y + 2))
            mark.line(to: NSPoint(x: x + 4, y: y - 2))
            mark.lineWidth = 1.5
            color.setStroke()
            return mark.stroke()
        }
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
