import SwiftUI
import UIKit

// 11.0.0: Game Panel › Display › Screen Effects: an old TV's scanlines, a handheld's pixel grid, a soft vignette, warmer
// colours for the night and extra dimming. A see-through layer over the picture, so it works in every engine and costs
// the game's own thread nothing. It never takes touches.

enum ScreenEffect: String, CaseIterable, Identifiable {
    case none = "", scanlines, crt, handheld, vignette

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "Off"
        case .scanlines: return "Scanlines"
        case .crt: return "Old TV"
        case .handheld: return "Handheld"
        case .vignette: return "Vignette"
        }
    }
}

final class ScreenEffectView: UIView {
    private let warm = CALayer()
    private let lines = CALayer()
    private let edge = CAGradientLayer()
    private let dim = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        edge.type = .radial
        edge.startPoint = CGPoint(x: 0.5, y: 0.5)
        edge.endPoint = CGPoint(x: 1.15, y: 1.15)
        edge.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.75).cgColor]
        edge.locations = [0, 0.55, 1]
        warm.backgroundColor = UIColor(red: 1, green: 0.52, blue: 0.1, alpha: 1).cgColor
        dim.backgroundColor = UIColor.black.cgColor
        for item in [warm, lines, edge, dim] { layer.addSublayer(item) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for item in [warm, lines, edge, dim] { item.frame = bounds }
        CATransaction.commit()
    }

    func apply(effect: ScreenEffect, strength: Double, warmth: Double, dimming: Double) {
        let s = Float(min(1, max(0, strength)))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        warm.opacity = Float(min(1, max(0, warmth))) * 0.32
        dim.opacity = Float(min(1, max(0, dimming))) * 0.7
        switch effect {
        case .none:
            lines.isHidden = true
            edge.isHidden = true
        case .scanlines, .crt, .handheld:
            lines.isHidden = false
            lines.backgroundColor = UIColor(patternImage: ScreenEffectView.pattern(effect)).cgColor
            lines.opacity = s * (effect == .handheld ? 0.42 : 0.55)
            edge.isHidden = effect != .crt
            edge.opacity = s
        case .vignette:
            lines.isHidden = true
            edge.isHidden = false
            edge.opacity = s
        }
        CATransaction.commit()
        isHidden = effect == .none && warmth <= 0.001 && dimming <= 0.001
    }

    /// The repeating tile: dark lines (TV) or a fine grid (handheld).
    private static func pattern(_ effect: ScreenEffect) -> UIImage {
        let size = effect == .handheld ? CGSize(width: 3, height: 3) : CGSize(width: 4, height: 3)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: 1))
            if effect == .handheld { context.fill(CGRect(x: 0, y: 0, width: 1, height: size.height)) }
        }
    }
}

/// Keeps the layer over the page in step with the game's options.
final class ScreenEffectFeature: PlayerFeature {
    private weak var layer: ScreenEffectView?

    override func didFinishLoad() { apply(AssistOptions.load(for: context.game().id)) }

    override func shutdown() { layer?.removeFromSuperview() }

    func apply(_ options: AssistOptions) {
        let effect = ScreenEffect(rawValue: options.effect) ?? .none
        guard let webView = context.webView, let host = webView.superview else { return }
        if layer == nil {
            guard effect != .none || options.warmth > 0 || options.dimming > 0 else { return }
            let view = ScreenEffectView(frame: host.bounds)
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.insertSubview(view, aboveSubview: webView)
            layer = view
        }
        layer?.apply(effect: effect, strength: options.effectStrength, warmth: options.warmth, dimming: options.dimming)
    }
}

/// The rows of the in-game menu (every engine). `preview` shows a change at once, `commit` saves it.
struct ScreenEffectsSection: View {
    let options: AssistOptions
    let preview: ((inout AssistOptions) -> Void) -> Void
    let commit: () -> Void

    var body: some View {
        NexMenuSection("Screen Effects") {
            NexMenuChipsRow(title: "Effect", detail: "Drawn over the game; it costs the game no speed", symbol: "tv",
                            choices: ScreenEffect.allCases.map { NexMenuChoice(value: $0.rawValue, title: $0.title) },
                            selected: options.effect) { value in
                preview { $0.effect = value }
                commit()
            }
            if !options.effect.isEmpty {
                slider("Strength", symbol: "circle.lefthalf.filled", value: options.effectStrength) { value in preview { $0.effectStrength = value } }
            }
            slider("Warm Colours", symbol: "sunset.fill", value: options.warmth) { value in preview { $0.warmth = value } }
            slider("Dim", symbol: "moon.fill", value: options.dimming) { value in preview { $0.dimming = value } }
        }
    }

    private func slider(_ title: String, symbol: String, value: Double, change: @escaping (Double) -> Void) -> some View {
        NexMenuSliderRow(title: title, symbol: symbol, value: value, range: 0...1, step: 0.05,
                         text: value <= 0.001 ? "Off" : "\(Int((value * 100).rounded()))%", change: change, commit: { commit() })
    }
}
