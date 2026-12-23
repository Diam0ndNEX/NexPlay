import SwiftUI
import UIKit

// 11.1.0: how the on-screen controls look. Everything is layers with a fixed picture (no live blur: it would be drawn
// again for every frame of the game), so a control costs the same as before.

extension SettingsKey {
    static let padSkin = "padSkin"      // PadSkin raw value
    static let padSlide = "padSlide"    // a thumb may slide from one button to the next
    static let padLookKeys: [String] = [padSkin, padSlide]
}

enum PadSkin: String, CaseIterable, Identifiable {
    case glass, classic, neon, outline, retro

    var id: String { rawValue }
    static let changed = Notification.Name("NexPlay.padSkinChanged")
    static var current: PadSkin { PadSkin(rawValue: UserDefaults.standard.string(forKey: SettingsKey.padSkin) ?? "") ?? .glass }

    static func set(_ skin: PadSkin) {
        UserDefaults.standard.set(skin.rawValue, forKey: SettingsKey.padSkin)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    var title: String {
        switch self {
        case .glass: return "Glass"
        case .classic: return "Classic"
        case .neon: return "Neon"
        case .outline: return "Outline"
        case .retro: return "Retro"
        }
    }
}

extension ControlItem {
    /// Buttons that do something in NexPlay show a symbol; a name typed by the player wins.
    var symbolName: String? {
        guard label?.isEmpty ?? true else { return nil }
        switch action {
        case .fastForward: return "forward.fill"
        case .quickSave: return "bolt.fill"
        case .quickLoad: return "arrow.counterclockwise"
        case .gamePanel: return "square.grid.2x2.fill"
        case .showKeyboard: return "keyboard.fill"
        case .scrollUp: return "chevron.up"
        case .scrollDown: return "chevron.down"
        default: return nil
        }
    }
}

final class PadArtView: UIView {
    enum Kind { case button, dpad, stick }

    private let glow = CAShapeLayer()
    private let plate = CAGradientLayer()
    private let plateMask = CAShapeLayer()
    private let shine = CAGradientLayer()
    private let shineMask = CAShapeLayer()
    private let rim = CAShapeLayer()
    private let marks = CAShapeLayer()
    private let knob = CAGradientLayer()
    private var arms: [Int: CAShapeLayer] = [:]

    private var kind = Kind.button
    private var skin = PadSkin.glass
    private var tint: UIColor?
    private var knobPoint: CGPoint?
    private var pressed = false
    private var directions: Set<Int> = []
    private(set) var ink = UIColor.white

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for item in [glow, plate, shine, rim, marks] { layer.addSublayer(item) }
        for code in [37, 38, 39, 40] {
            let arm = CAShapeLayer()
            arms[code] = arm
            layer.addSublayer(arm)
        }
        layer.addSublayer(knob)
        plate.mask = plateMask
        shine.mask = shineMask
        shine.colors = [UIColor(white: 1, alpha: 0.34).cgColor, UIColor(white: 1, alpha: 0).cgColor]
        shine.locations = [0, 0.55]
        for item in [rim, marks] { item.fillColor = nil }
        marks.lineCap = .round
        marks.lineWidth = 2
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(kind: Kind, skin: PadSkin, tint: UIColor?) {
        self.kind = kind
        self.skin = skin
        self.tint = tint
        paint()
        setNeedsLayout()
    }

    func setPressed(_ value: Bool) {
        guard value != pressed else { return }
        pressed = value
        paint()
    }

    func setSelected(_ value: Bool) {
        rim.lineWidth = value ? 3 : lineWidth
        if value { rim.strokeColor = UIColor.white.cgColor } else { paint() }
    }

    func setDirections(_ value: Set<Int>) {
        guard value != directions else { return }
        directions = value
        paint()
    }

    /// nil = the middle.
    func moveKnob(to point: CGPoint?) {
        knobPoint = point
        CATransaction.begin()
        CATransaction.setDisableActions(point != nil)
        knob.position = point ?? CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    // MARK: Shapes

    private var lineWidth: CGFloat { skin == .neon || skin == .outline ? 2.5 : (skin == .retro ? 3 : 1.5) }

    private func outline() -> UIBezierPath {
        let box = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        guard kind == .dpad else {
            return UIBezierPath(roundedRect: box, cornerRadius: skin == .retro && kind == .button ? box.width * 0.28 : box.width / 2)
        }
        // A cross with round corners outside and small ones inside.
        let arm = box.width * 0.35, r = arm * 0.3
        let x0 = box.minX, x3 = box.maxX, y0 = box.minY, y3 = box.maxY
        let x1 = box.midX - arm / 2, x2 = box.midX + arm / 2, y1 = box.midY - arm / 2, y2 = box.midY + arm / 2
        let corners = [CGPoint(x: x1, y: y0), CGPoint(x: x2, y: y0), CGPoint(x: x2, y: y1), CGPoint(x: x3, y: y1),
                       CGPoint(x: x3, y: y2), CGPoint(x: x2, y: y2), CGPoint(x: x2, y: y3), CGPoint(x: x1, y: y3),
                       CGPoint(x: x1, y: y2), CGPoint(x: x0, y: y2), CGPoint(x: x0, y: y1), CGPoint(x: x1, y: y1)]
        let path = CGMutablePath()
        path.move(to: CGPoint(x: box.midX, y: y0))
        for index in corners.indices.dropFirst() {
            let inner = index % 3 == 2
            path.addArc(tangent1End: corners[index], tangent2End: corners[(index + 1) % corners.count], radius: inner ? r * 0.4 : r)
        }
        path.addArc(tangent1End: corners[0], tangent2End: corners[1], radius: r)
        path.closeSubpath()
        return UIBezierPath(cgPath: path)
    }

    /// The arrow head on one arm of the D-pad, pointing outwards.
    private func arrow(_ code: Int) -> CGPath {
        let side = bounds.width, size = side * 0.075
        let middle = CGPoint(x: bounds.midX, y: bounds.midY), far = side * 0.345
        let way: CGPoint = code == 38 ? CGPoint(x: 0, y: -1) : code == 40 ? CGPoint(x: 0, y: 1) : code == 37 ? CGPoint(x: -1, y: 0) : CGPoint(x: 1, y: 0)
        let across = CGPoint(x: -way.y, y: way.x)
        let base = CGPoint(x: middle.x + way.x * far, y: middle.y + way.y * far)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: base.x + way.x * size, y: base.y + way.y * size))
        path.addLine(to: CGPoint(x: base.x + across.x * size - way.x * size * 0.6, y: base.y + across.y * size - way.y * size * 0.6))
        path.addLine(to: CGPoint(x: base.x - across.x * size - way.x * size * 0.6, y: base.y - across.y * size - way.y * size * 0.6))
        path.closeSubpath()
        return path
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = outline().cgPath
        for item in [glow, plate, plateMask, shine, shineMask, rim, marks] { item.frame = bounds }
        plateMask.path = path
        shineMask.path = path
        rim.path = path
        glow.path = path
        glow.shadowPath = path
        for (code, arm) in arms {
            arm.frame = bounds
            arm.path = kind == .dpad ? arrow(code) : nil
        }
        if kind == .stick {
            let ticks = UIBezierPath(), outer = bounds.width / 2 - 9, inner = outer - bounds.width * 0.07
            for angle in stride(from: 0.0, to: Double.pi * 2, by: Double.pi / 2) {
                let dx = CGFloat(cos(angle)), dy = CGFloat(sin(angle))
                ticks.move(to: CGPoint(x: bounds.midX + dx * inner, y: bounds.midY + dy * inner))
                ticks.addLine(to: CGPoint(x: bounds.midX + dx * outer, y: bounds.midY + dy * outer))
            }
            marks.path = ticks.cgPath
        } else {
            marks.path = nil
        }
        let k = bounds.width * 0.46
        knob.isHidden = kind != .stick
        knob.bounds = CGRect(x: 0, y: 0, width: k, height: k)
        knob.cornerRadius = k / 2
        knob.position = knobPoint ?? CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    // MARK: Colours

    private func paint() {
        let accent = UIColor(NexColor.accent).resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        let base = tint ?? UIColor(white: 0.1, alpha: 1)
        let light = tint ?? accent
        let on = pressed
        var top = base, bottom = base, edge = UIColor(white: 1, alpha: 0.22), knobTop = accent, knobBottom = accent.mixed(with: .black, 0.4)
        ink = .white
        shine.isHidden = true
        switch skin {
        case .glass:
            top = tint == nil ? UIColor(white: 0.3, alpha: 0.62) : base.withAlphaComponent(0.72)
            bottom = tint == nil ? UIColor(white: 0.06, alpha: 0.72) : base.mixed(with: .black, 0.45).withAlphaComponent(0.8)
            edge = UIColor(white: 1, alpha: 0.38)
            shine.isHidden = false
        case .classic:
            top = tint == nil ? UIColor(white: 0.1, alpha: 0.78) : base.withAlphaComponent(0.82)
            bottom = top
            knobTop = UIColor(red: 0.36, green: 0.25, blue: 0.6, alpha: 1)
            knobBottom = knobTop
        case .neon:
            top = light.withAlphaComponent(0.14)
            bottom = light.withAlphaComponent(0.04)
            edge = light
            ink = light.mixed(with: .white, 0.55)
        case .outline:
            top = UIColor(white: 0, alpha: 0.12)
            bottom = top
            edge = (tint ?? .white).withAlphaComponent(0.8)
            ink = tint?.mixed(with: .white, 0.4) ?? .white
            knobTop = UIColor(white: 1, alpha: 0.55)
            knobBottom = knobTop
        case .retro:
            top = tint ?? UIColor(red: 0.29, green: 0.28, blue: 0.33, alpha: 1)
            bottom = top.mixed(with: .black, 0.3)
            edge = top.mixed(with: .black, 0.6)
            knobTop = UIColor(red: 0.66, green: 0.16, blue: 0.3, alpha: 1)
            knobBottom = knobTop.mixed(with: .black, 0.3)
        }
        if on {
            top = (tint ?? accent).mixed(with: .white, 0.25).withAlphaComponent(0.92)
            bottom = (tint ?? accent).withAlphaComponent(0.88)
            edge = UIColor(white: 1, alpha: 0.85)
        }
        CATransaction.begin()
        // Down at once, a short fade on the way up.
        CATransaction.setDisableActions(on || !directions.isEmpty)
        CATransaction.setAnimationDuration(0.16)
        plate.colors = [top.cgColor, bottom.cgColor]
        rim.strokeColor = edge.cgColor
        rim.lineWidth = lineWidth
        let lit = on || !directions.isEmpty || skin == .neon
        glow.fillColor = UIColor.clear.cgColor
        glow.shadowColor = light.cgColor
        glow.shadowOffset = .zero
        glow.shadowRadius = on || !directions.isEmpty ? 14 : 8
        glow.shadowOpacity = lit ? (on || !directions.isEmpty ? 0.8 : 0.45) : 0
        marks.strokeColor = UIColor(white: 1, alpha: 0.35).cgColor
        for (code, arm) in arms {
            arm.fillColor = (directions.contains(code) ? (skin == .neon ? UIColor.white : light.mixed(with: .white, 0.35)) : ink.withAlphaComponent(0.55)).cgColor
        }
        knob.colors = [knobTop.mixed(with: .white, directions.isEmpty ? 0.12 : 0.3).cgColor, knobBottom.cgColor]
        knob.borderColor = UIColor(white: 1, alpha: 0.4).cgColor
        knob.borderWidth = 2
        CATransaction.commit()
    }
}

extension UIColor {
    func mixed(with other: UIColor, _ amount: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * amount, green: g1 + (g2 - g1) * amount, blue: b1 + (b2 - b1) * amount, alpha: a1)
    }
}

// MARK: - Picking a look

/// The control as it looks in a skin (Settings and the in-game menu).
struct PadSkinPreview: UIViewRepresentable {
    let skin: PadSkin
    let kind: PadArtView.Kind

    func makeUIView(context: Context) -> PadArtView { PadArtView() }
    func updateUIView(_ view: PadArtView, context: Context) { view.set(kind: kind, skin: skin, tint: nil) }
}

/// The looks side by side, to tap.
struct PadSkinPicker: View {
    @AppStorage(SettingsKey.padSkin) private var raw = PadSkin.glass.rawValue

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(PadSkin.allCases) { skin in
                    let on = (PadSkin(rawValue: raw) ?? .glass) == skin
                    Button {
                        NexHaptics.selection()
                        PadSkin.set(skin)
                        raw = skin.rawValue
                    } label: {
                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                PadSkinPreview(skin: skin, kind: .dpad).frame(width: 52, height: 52)
                                PadSkinPreview(skin: skin, kind: .button).frame(width: 34, height: 34)
                            }
                            .padding(12)
                            .background(LinearGradient(colors: [Color(white: 0.34), Color(white: 0.14)], startPoint: .top, endPoint: .bottom),
                                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(on ? NexColor.accentSoft : NexColor.stroke, lineWidth: on ? 3 : 1))
                            Text(skin.title).font(NexType.captionStrong).foregroundStyle(on ? NexColor.accentSoft : NexColor.textSoft)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(skin.title)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
    }
}
