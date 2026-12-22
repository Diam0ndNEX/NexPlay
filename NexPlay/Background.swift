import SwiftUI

// Animated library and settings backgrounds are an idea from RPGPlayer's background themes; the drawing is NexPlay's own.
//
// 11.0.0: redrawn for speed. The old version blurred three full-screen circles in a Canvas 24 times a second, on every
// screen, also behind a running game. Now the colours are a MeshGradient (drawn by the GPU, no blur) that moves 12 times
// a second, stars are drawn once, and only snow and sparks redraw. Everything stops in Low Power Mode, with Reduce
// Motion, when NexPlay isn't in front, and while a game is on screen.

extension SettingsKey {
    static let animatedBackground = "animatedBackground"
    static let backgroundTheme = "backgroundTheme"   // BackgroundTheme raw value
    static let backgroundKeys: [String] = [animatedBackground, backgroundTheme]
}

enum BackgroundTheme: String, CaseIterable, Identifiable {
    case nebula, frost, ember, aurora, sunset, ocean, midnight, plain

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nebula: return "Cosmic Nebula"
        case .frost: return "Frost"
        case .ember: return "Ember"
        case .aurora: return "Aurora"
        case .sunset: return "Sunset"
        case .ocean: return "Deep Sea"
        case .midnight: return "True Black"
        case .plain: return "Colour Profile"
        }
    }

    var symbol: String {
        switch self {
        case .nebula: return "sparkles"
        case .frost: return "snowflake"
        case .ember: return "flame"
        case .aurora: return "moon.stars"
        case .sunset: return "sun.horizon"
        case .ocean: return "water.waves"
        case .midnight: return "moon.fill"
        case .plain: return "circle.lefthalf.filled"
        }
    }

    /// Nine colours, top left to bottom right.
    fileprivate var mesh: [Color] {
        func c(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }
        switch self {
        case .nebula:
            return [c(0.13, 0.06, 0.30), c(0.20, 0.09, 0.42), c(0.09, 0.04, 0.22),
                    c(0.10, 0.05, 0.26), c(0.24, 0.10, 0.38), c(0.30, 0.13, 0.26),
                    c(0.05, 0.03, 0.13), c(0.13, 0.06, 0.24), c(0.09, 0.04, 0.15)]
        case .frost:
            return [c(0.13, 0.20, 0.32), c(0.20, 0.30, 0.45), c(0.10, 0.16, 0.27),
                    c(0.08, 0.14, 0.24), c(0.15, 0.24, 0.37), c(0.18, 0.26, 0.38),
                    c(0.04, 0.07, 0.13), c(0.08, 0.13, 0.21), c(0.05, 0.08, 0.15)]
        case .ember:
            return [c(0.16, 0.06, 0.02), c(0.10, 0.04, 0.02), c(0.20, 0.08, 0.02),
                    c(0.22, 0.09, 0.03), c(0.32, 0.14, 0.04), c(0.18, 0.06, 0.03),
                    c(0.10, 0.03, 0.01), c(0.26, 0.09, 0.02), c(0.08, 0.02, 0.01)]
        case .aurora:
            return [c(0.03, 0.15, 0.20), c(0.05, 0.32, 0.30), c(0.05, 0.14, 0.28),
                    c(0.03, 0.20, 0.24), c(0.08, 0.22, 0.38), c(0.17, 0.11, 0.34),
                    c(0.01, 0.05, 0.09), c(0.03, 0.10, 0.17), c(0.05, 0.05, 0.14)]
        case .sunset:
            return [c(0.20, 0.08, 0.28), c(0.36, 0.12, 0.30), c(0.24, 0.08, 0.30),
                    c(0.42, 0.16, 0.24), c(0.46, 0.22, 0.18), c(0.36, 0.13, 0.26),
                    c(0.10, 0.04, 0.12), c(0.20, 0.08, 0.13), c(0.09, 0.03, 0.11)]
        case .ocean:
            return [c(0.02, 0.16, 0.26), c(0.03, 0.24, 0.36), c(0.02, 0.13, 0.26),
                    c(0.02, 0.11, 0.22), c(0.03, 0.18, 0.32), c(0.04, 0.14, 0.30),
                    c(0.01, 0.03, 0.08), c(0.01, 0.07, 0.14), c(0.01, 0.04, 0.10)]
        case .midnight:
            return [Color](repeating: .black, count: 9)
        case .plain:
            return [Color](repeating: NexColor.dark(.ground), count: 9)
        }
    }

    fileprivate var stars: Int {
        switch self {
        case .nebula, .aurora: return 90
        case .sunset: return 40
        case .frost, .ember, .ocean, .midnight, .plain: return 0
        }
    }

    /// Screen heights a particle moves per second: positive falls (snow), negative rises (sparks, bubbles).
    fileprivate var drift: Double {
        switch self {
        case .frost: return 0.025
        case .ember: return -0.02
        case .ocean: return -0.012
        case .nebula, .aurora, .sunset, .midnight, .plain: return 0
        }
    }

    fileprivate var particles: Int {
        switch self {
        case .frost: return 60
        case .ember: return 40
        case .ocean: return 24
        case .nebula, .aurora, .sunset, .midnight, .plain: return 0
        }
    }

    fileprivate var particle: Color {
        self == .ember ? Color(red: 1, green: 0.65, blue: 0.3) : .white
    }
}

/// Whether backgrounds may move right now.
@MainActor
final class BackgroundMotion: ObservableObject {
    static let shared = BackgroundMotion()
    @Published private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    /// Set by GameScreen: a game covers the library.
    @Published var covered = false
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            Task { @MainActor in BackgroundMotion.shared.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
    }
}

/// The app background: the chosen theme, moving unless turned off. Light mode uses the colour profile.
struct AppBackground: View {
    @AppStorage(SettingsKey.backgroundTheme) private var themeRaw = "nebula"
    @AppStorage(SettingsKey.animatedBackground) private var animated = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var motion = BackgroundMotion.shared

    var body: some View {
        let theme = BackgroundTheme(rawValue: themeRaw) ?? .nebula
        if colorScheme == .light || theme == .plain {
            // 8.1.1: light mode and Plain use the colour profile's ground with a soft accent glow.
            ProfileBackdrop()
        } else if theme == .midnight {
            Color.black
        } else {
            let still = !animated || reduceMotion || motion.lowPower || motion.covered || scenePhase == .background
            ZStack {
                if still {
                    BackgroundMesh(theme: theme, time: 0)
                    BackgroundParticles(theme: theme, time: 0)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 12.0)) { context in
                        BackgroundMesh(theme: theme, time: context.date.timeIntervalSinceReferenceDate)
                    }
                    if theme.particles > 0 {
                        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { context in
                            BackgroundParticles(theme: theme, time: context.date.timeIntervalSinceReferenceDate)
                        }
                    }
                }
                if theme.stars > 0 { BackgroundStars(count: theme.stars).equatable() }
            }
        }
    }
}

/// 8.1.1: the colour profile's ground (light or dark) with the accent's glow at the top.
struct ProfileBackdrop: View {
    var body: some View {
        NexColor.backdrop
            .overlay(alignment: .top) {
                RadialGradient(colors: [NexColor.accent.opacity(0.28), .clear], center: .top, startRadius: 0, endRadius: 420)
                    .frame(height: 420)
            }
            .clipped()
    }
}

/// One still frame of a theme (the theme picker's thumbnails).
struct BackgroundCanvas: View {
    let theme: BackgroundTheme
    let time: Double

    var body: some View {
        ZStack {
            // A plain gradient of the theme's colours: eight little meshes in a row cost far more than they show.
            LinearGradient(colors: [theme.mesh[1], theme.mesh[4], theme.mesh[7]], startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [theme.mesh[3].opacity(0.7), .clear, theme.mesh[5].opacity(0.7)], startPoint: .leading, endPoint: .trailing)
            if theme.stars > 0 { BackgroundStars(count: theme.stars / 3).equatable() }
            if theme.particles > 0 { BackgroundParticles(theme: theme, time: time) }
        }
    }
}

private struct BackgroundMesh: View {
    let theme: BackgroundTheme
    let time: Double

    var body: some View {
        // The corners stay put; the middle points wander slowly.
        let a = Float(sin(time * 0.11)), b = Float(cos(time * 0.09)), c = Float(sin(time * 0.07 + 1.4)), d = Float(cos(time * 0.13 + 0.6))
        MeshGradient(width: 3, height: 3, points: [
            SIMD2<Float>(0, 0), SIMD2<Float>(0.5 + 0.14 * a, 0), SIMD2<Float>(1, 0),
            SIMD2<Float>(0, 0.5 + 0.12 * b), SIMD2<Float>(0.5 + 0.18 * c, 0.5 + 0.14 * d), SIMD2<Float>(1, 0.5 + 0.12 * a),
            SIMD2<Float>(0, 1), SIMD2<Float>(0.5 + 0.14 * d, 1), SIMD2<Float>(1, 1),
        ], colors: theme.mesh)
    }
}

private enum BackgroundNoise {
    static func fract(_ x: Double) -> Double { x - floor(x) }
}

private struct BackgroundStars: View, Equatable {
    let count: Int

    var body: some View {
        Canvas { context, size in
            for index in 0..<count {
                let seed = Double(index) + 1
                let x = BackgroundNoise.fract(sin(seed * 12.9898) * 43758.5453)
                let y = BackgroundNoise.fract(sin(seed * 78.233) * 12543.1234)
                let dot = 0.7 + BackgroundNoise.fract(seed * 0.37) * 1.6
                let light = 0.2 + 0.6 * BackgroundNoise.fract(seed * 0.618)
                context.fill(Path(ellipseIn: CGRect(x: x * size.width, y: y * size.height, width: dot, height: dot)),
                             with: .color(.white.opacity(light)))
            }
        }
        .allowsHitTesting(false)
    }
}

private struct BackgroundParticles: View {
    let theme: BackgroundTheme
    let time: Double

    var body: some View {
        Canvas { context, size in
            for index in 0..<theme.particles {
                let seed = Double(index) + 1
                let speed = 0.5 + BackgroundNoise.fract(seed * 0.618)
                let x = BackgroundNoise.fract(sin(seed * 12.9898) * 43758.5453) + 0.01 * sin(time * speed + seed)
                let y = BackgroundNoise.fract(BackgroundNoise.fract(sin(seed * 78.233) * 12543.1234) + time * theme.drift * speed)
                let dot = 0.9 + BackgroundNoise.fract(seed * 0.37) * 2
                context.fill(Path(ellipseIn: CGRect(x: x * size.width, y: y * size.height, width: dot, height: dot)),
                             with: .color(theme.particle.opacity(0.25 + 0.5 * BackgroundNoise.fract(seed * 0.77))))
            }
        }
        .allowsHitTesting(false)
    }
}
