import AppKit
import MuescaCore

/// The bar at the bottom: what is playing, where it lives, and the controls.
final class TransportBar: NSView {
    var onPlay: () -> Void = {}
    var onStop: () -> Void = {}
    var onReveal: () -> Void = {}
    var onEdit: () -> Void = {}
    var isEditing = false { didSet { edit.state = isEditing ? .on : .off; edit.needsDisplay = true } }
    var onVolume: (Double) -> Void = { _ in }
    var onSeek: (Double) -> Void = { _ in } { didSet { scrub.onSeek = onSeek } }

    private let play = SlabButton("Play", target: nil, action: #selector(playPressed))
    private let stop = SlabButton("Stop", target: nil, action: #selector(stopPressed))
    private let mute = SlabButton("Mute", target: nil, action: #selector(mutePressed))
    private let edit = SlabButton("Edit", target: nil, action: #selector(editPressed))
    private let name = NSTextField(labelWithString: "")
    private let tags = NSTextField(labelWithString: "")
    private let place = PlaceButton()
    private let scrub = ScrubBar()
    private let time = NSTextField(labelWithString: "")
    private let volume = ThinSlider()
    private var loudness = 1.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        play.symbol = "play.fill"
        play.isPrimary = true
        play.toolTip = "Play or pause (space)"
        stop.symbol = "stop.fill"
        stop.toolTip = "Stop (esc)"
        edit.isToggle = true
        edit.toolTip = "Cut parts of this sound (E)"
        for button in [play, stop, mute, edit] { button.target = self }
        place.target = self
        place.action = #selector(placePressed)
        volume.target = self
        volume.action = #selector(volumeMoved)
        volume.toolTip = "Volume (⌘↑ ⌘↓)"
        volume.setAccessibilityLabel("Volume")

        name.font = Theme.font(16, .semibold)
        name.textColor = Theme.ink
        tags.font = Theme.font(14, .medium)
        time.font = Theme.font(14)
        time.textColor = Theme.ink
        time.alignment = .right
        for label in [name, tags] { label.lineBreakMode = .byTruncatingMiddle }
        // When space runs out the place shrinks first, then the tags, and the name last.
        for (view, strength) in [(name, 700), (tags, 500), (place, 300)] as [(NSView, Float)] {
            view.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(strength), for: .horizontal)
            view.setContentHuggingPriority(.required, for: .horizontal)
        }
        let facts = NSStackView(views: [name, tags, place])
        facts.spacing = 14
        facts.alignment = .firstBaseline

        for view in [play, stop, facts, edit, scrub, time, mute, volume] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            play.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), play.centerYAnchor.constraint(equalTo: centerYAnchor),
            play.widthAnchor.constraint(equalToConstant: 48), play.heightAnchor.constraint(equalToConstant: 48),
            stop.leadingAnchor.constraint(equalTo: play.trailingAnchor, constant: 8), stop.centerYAnchor.constraint(equalTo: centerYAnchor),
            stop.widthAnchor.constraint(equalToConstant: 48), stop.heightAnchor.constraint(equalToConstant: 48),

            facts.leadingAnchor.constraint(equalTo: stop.trailingAnchor, constant: 20), facts.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            facts.trailingAnchor.constraint(lessThanOrEqualTo: edit.leadingAnchor, constant: -16),
            edit.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16), edit.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            edit.widthAnchor.constraint(equalToConstant: 110), edit.heightAnchor.constraint(equalToConstant: 28),
            scrub.leadingAnchor.constraint(equalTo: facts.leadingAnchor), scrub.topAnchor.constraint(equalTo: topAnchor, constant: 40),
            scrub.heightAnchor.constraint(equalToConstant: 34),
            time.leadingAnchor.constraint(equalTo: scrub.trailingAnchor, constant: 8), time.centerYAnchor.constraint(equalTo: scrub.centerYAnchor),
            time.widthAnchor.constraint(equalToConstant: 112),

            mute.leadingAnchor.constraint(equalTo: time.trailingAnchor, constant: 20), mute.centerYAnchor.constraint(equalTo: scrub.centerYAnchor),
            mute.widthAnchor.constraint(equalToConstant: 34), mute.heightAnchor.constraint(equalToConstant: 30),
            volume.leadingAnchor.constraint(equalTo: mute.trailingAnchor, constant: 8), volume.centerYAnchor.constraint(equalTo: scrub.centerYAnchor),
            volume.widthAnchor.constraint(equalToConstant: 110), volume.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        Theme.field.setFill()
        bounds.fill()
        Theme.ink.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    /// `sound` is nil until something has been picked. `problem` takes the place of the tags.
    func show(_ sound: Sound?, peaks: [UInt8], place location: String, isPlaying: Bool, canStop: Bool, problem: String?) {
        name.stringValue = sound?.name.base ?? "Pick a sound to hear it"
        name.toolTip = sound?.path
        let list = sound?.name.tags ?? []
        tags.stringValue = problem ?? (sound == nil ? "" : list.isEmpty ? "untagged" : list.joined(separator: ", "))
        tags.textColor = problem != nil || !list.isEmpty ? Theme.accent : Theme.dim
        tags.isHidden = tags.stringValue.isEmpty
        place.show(location, path: sound?.path)
        play.isEnabled = sound != nil
        play.symbol = isPlaying ? "pause.fill" : "play.fill"
        play.title = isPlaying ? "Pause" : "Play"
        stop.isEnabled = canStop
        scrub.isEnabled = sound != nil && problem == nil
        scrub.peaks = peaks
        edit.isEnabled = isEditing || sound != nil && problem == nil
    }

    func showProgress(_ fraction: Double, duration: Double) {
        scrub.fraction = fraction
        let text = duration > 0 ? formatProgress(fraction * duration, of: duration) : ""
        if time.stringValue != text { time.stringValue = text }
    }

    func showVolume(_ value: Double) {
        if value > 0 { loudness = value }
        volume.doubleValue = value
        mute.symbol = value == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill"
        mute.title = value == 0 ? "Unmute" : "Mute"
        mute.toolTip = mute.title
    }

    @objc private func playPressed() { onPlay() }
    @objc private func stopPressed() { onStop() }
    @objc private func editPressed() { onEdit() }
    @objc private func placePressed() { onReveal() }
    @objc private func volumeMoved() { onVolume(volume.doubleValue) }
    @objc private func mutePressed() { onVolume(volume.doubleValue == 0 ? loudness : 0) }
}

/// The folder of the sound. Clicking it opens Finder there.
final class PlaceButton: NSButton {
    convenience init() {
        self.init(frame: .zero)
        isBordered = false
        lineBreakMode = .byTruncatingMiddle
        (cell as? NSButtonCell)?.highlightsBy = .contentsCellMask
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ text: String, path: String?) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        attributedTitle = NSAttributedString(string: text, attributes: [.font: Theme.font(14), .foregroundColor: Theme.dim, .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: Theme.line, .paragraphStyle: style])
        toolTip = path.map { "Show in Finder\n" + $0 }
        isHidden = text.isEmpty
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// The progress bar. It shows the waveform once it is known and a plain line before that.
/// Playing only changes the width of a view that is already drawn, so it costs next to nothing.
final class ScrubBar: NSView {
    var onSeek: (Double) -> Void = { _ in }
    var isEnabled = false { didSet { head.isHidden = !isEnabled } }
    var peaks: [UInt8] = [] {
        didSet {
            guard peaks != oldValue else { return }
            rest.peaks = peaks
            done.peaks = peaks
        }
    }
    var fraction = 0.0 { didSet { if !isDragging, fraction != oldValue { place(fraction) } } }

    private let rest = WaveView(Theme.ink.withAlphaComponent(0.35))
    private let done = WaveView(Theme.ink)
    private let played = NSView()
    private let head = FillView(Theme.accent)
    private var isDragging = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        played.clipsToBounds = true
        played.addSubview(done)
        for view in [rest, played, head] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        head.isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Position")
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// The views inside only draw.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        Theme.line.setFill()
        bounds.frame()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        rest.frame = bounds
        done.frame = bounds
        place(fraction)
    }

    private func place(_ fraction: Double) {
        let x = bounds.width * max(0, min(1, fraction))
        played.frame = NSRect(x: 0, y: 0, width: x, height: bounds.height)
        head.frame = NSRect(x: max(0, min(bounds.width - 2, x - 1)), y: 0, width: 2, height: bounds.height)
        setAccessibilityValue("\(Int(fraction * 100))%")
    }

    private func spot(_ event: NSEvent) -> Double { max(0, min(1, convert(event.locationInWindow, from: nil).x / max(1, bounds.width))) }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isDragging = true
        place(spot(event))
    }

    override func mouseDragged(with event: NSEvent) { if isDragging { place(spot(event)) } }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        onSeek(spot(event))
    }
}

final class WaveView: NSView {
    var peaks: [UInt8] = [] { didSet { needsDisplay = true } }
    private let color: NSColor

    init(_ color: NSColor) {
        self.color = color
        super.init(frame: .zero)
        layerContentsRedrawPolicy = .duringViewResize
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        guard peaks.isEmpty else { return Theme.drawWave(peaks, in: bounds, color: color) }
        color.setFill()
        NSRect(x: 0, y: bounds.midY - 1, width: bounds.width, height: 2).fill()
    }
}

/// A thin rail with a narrow, square thumb, like the sliders in Ether.
final class ThinSlider: NSSlider {
    override class var cellClass: AnyClass? { get { ThinSliderCell.self } set {} }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class ThinSliderCell: NSSliderCell {
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let knob = knobRect(flipped: flipped)
        Theme.line.setFill()
        NSRect(x: rect.minX, y: rect.midY - 1, width: rect.width, height: 2).fill()
        Theme.ink.setFill()
        NSRect(x: rect.minX, y: rect.midY - 1, width: max(0, knob.midX - rect.minX), height: 2).fill()
    }

    override func drawKnob(_ rect: NSRect) {
        Theme.ink.setFill()
        NSRect(x: (rect.midX - 3).rounded(), y: (rect.midY - 9).rounded(), width: 6, height: 18).fill()
    }
}
