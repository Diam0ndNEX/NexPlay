import UIKit
import SwiftUI

// 8.3.0: NexPlay's in-game menu, in BCD's layout (BCDInGameMenu: a still panel over the dimmed game, docked to the
// leading edge in landscape and the bottom in portrait; eyebrow + title + close, page tabs, sections of rows in
// cards, pages that push in, questions asked inside the panel). NexPlay's own code on the 8.1 design system; the
// content (which sections, which rows) comes from the caller, so every engine can fill it (Game Panel for web-view
// games now, the Windows panel in 8.3.1). No BCD type is named here.

/// A page tab of the menu.
struct NexMenuTab: Identifiable, Hashable {
    let id: String
    let title: String

    /// 11.0.0: the tab's picture, from its id (every engine's menu uses the same four).
    var symbol: String? {
        switch id {
        case "game": return "gamecontroller.fill"
        case "display": return "sparkles.tv.fill"
        case "controls": return "dpad.fill"
        case "tools": return "wand.and.stars"
        default: return nil
        }
    }
}

/// One answer of a question.
struct NexMenuAnswer: Identifiable {
    let id = UUID()
    let title: String
    var destructive = false
    let action: () -> Void
}

/// A question asked inside the panel (instead of an alert over the game).
struct NexMenuQuestion: Identifiable {
    let id = UUID()
    let title: String
    var message: String = ""
    var answers: [NexMenuAnswer]

    init(title: String, message: String = "", answers: [NexMenuAnswer]) {
        self.title = title
        self.message = message
        self.answers = answers
    }

    init(title: String, message: String = "", answer: String, destructive: Bool = false, action: @escaping () -> Void) {
        self.init(title: title, message: message, answers: [NexMenuAnswer(title: answer, destructive: destructive, action: action)])
    }
}

/// Presents a menu over the game: full screen, transparent, the game's own orientation.
final class NexMenuHostingController<Content: View>: UIHostingController<Content> {
    override init(rootView: Content) {
        super.init(rootView: rootView)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
        modalPresentationCapturesStatusBarAppearance = true
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        presentingViewController?.supportedInterfaceOrientations ?? .all
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
}

// MARK: - The panel

struct NexInGameMenu<Content: View>: View {
    let eyebrow: String
    let title: String
    let symbol: String
    let tint: Color
    let tabs: [NexMenuTab]
    @Binding var tab: String
    let pageTitle: String?
    let back: (() -> Void)?
    @Binding var question: NexMenuQuestion?
    let status: String?
    let working: Bool
    let close: () -> Void
    let content: () -> Content

    @State private var shown = false
    /// 11.0.0: the colour of the game's own art; the engine's until it is known.
    @State private var artTint: Color?
    private var light: Color { artTint ?? tint }
    /// 10.0.0: where the finger dragged the panel (to close it) and which way the content moves on a tab change.
    @State private var drag: CGSize = .zero
    @State private var forward = true
    @FocusState private var keyFocus: Bool
    /// 8.7.1: the controller ring (NexMenuNavigation.swift).
    @StateObject private var navigator = NexMenuNavigator()
    @Namespace private var tabSpace
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(eyebrow: String, title: String, symbol: String, tint: Color, tabs: [NexMenuTab], tab: Binding<String>,
         pageTitle: String? = nil, back: (() -> Void)? = nil, question: Binding<NexMenuQuestion?>,
         status: String? = nil, working: Bool = false, close: @escaping () -> Void,
         @ViewBuilder content: @escaping () -> Content) {
        self.eyebrow = eyebrow
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.tabs = tabs
        self._tab = tab
        self.pageTitle = pageTitle
        self.back = back
        self._question = question
        self.status = status
        self.working = working
        self.close = close
        self.content = content
    }

    private var pad: Bool { horizontal == .regular && vertical == .regular }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 24, style: .continuous) }

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { close() }
                .accessibilityLabel("Back to the game")
                .accessibilityAddTraits(.isButton)
            GeometryReader { geo in
                let wide = geo.size.width > geo.size.height
                let width = panelWidth(geo.size, wide: wide)
                let height = panelHeight(geo.size, wide: wide)
                panel(wide: wide)
                    .frame(width: width, height: height)
                    .padding(.leading, wide ? 12 : 0)
                    .padding(.bottom, wide ? 0 : 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: wide ? .leading : .bottom)
                    .offset(x: (shown || !wide || reduceMotion ? 0 : -(width + 40)) + (wide ? min(0, drag.width) : 0),
                            y: (shown || wide || reduceMotion ? 0 : height + 40) + (wide ? 0 : max(0, drag.height)))
                    .opacity(shown || !reduceMotion ? 1 : 0)
            }
        }
        // 10.0.0: a hardware keyboard drives the menu too: Esc closes (or goes back), ← → change tabs.
        .focusable()
        .focusEffectDisabled()
        .focused($keyFocus)
        .onKeyPress(.escape) {
            navigator.onBack?()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            navigator.onTab?(-1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            navigator.onTab?(1)
            return .handled
        }
        .foregroundStyle(NexColor.text)
        .environment(\.colorScheme, .dark)
        .environment(\.nexMenuNavigator, navigator)
        .onAppear {
            // 10.0.0: the menu opens on the tab it was left on for this game (this app run).
            if tab == tabs.first?.id, let saved = NexMenuMemory.tabs[title], saved != tab, tabs.contains(where: { $0.id == saved }) {
                tab = saved
            }
            withAnimation(NexMotion.pick(NexMotion.smooth)) { shown = true }
            wireNavigator()
            navigator.capture()
            keyFocus = true
        }
        .onDisappear { navigator.release() }
        // The closures read this menu's current page and question, so they are set again when those change.
        .onChange(of: tab) { old, new in
            let from = tabs.firstIndex(where: { $0.id == old }) ?? 0
            let to = tabs.firstIndex(where: { $0.id == new }) ?? 0
            forward = to >= from
            NexMenuMemory.tabs[title] = new
            wireNavigator()
            navigator.reset()
        }
        .onChange(of: pageTitle) { old, new in
            forward = old == nil || new != nil
            wireNavigator()
            navigator.reset()
        }
        .onChange(of: question?.id) { _, _ in
            wireNavigator()
            navigator.reset()
        }
        .onChange(of: back == nil) { _, _ in wireNavigator() }
    }

    /// B: the question, then the page, then the menu; L1/R1: the tabs; Menu: close.
    private func wireNavigator() {
        navigator.onBack = {
            if question != nil {
                question = nil
            } else if let back {
                back()
            } else {
                close()
            }
        }
        navigator.onClose = { close() }
        navigator.onTab = { delta in
            guard question == nil, back == nil, tabs.count > 1,
                  let index = tabs.firstIndex(where: { $0.id == tab }) else { return }
            let next = (index + delta + tabs.count) % tabs.count
            NexHaptics.selection()
            NexMotion.run(NexMotion.snappy) { tab = tabs[next].id }
        }
    }

    private func panelWidth(_ size: CGSize, wide: Bool) -> CGFloat {
        if wide { return min(pad ? 470 : 410, max(320, size.width * 0.5)) }
        return min(pad ? 600 : size.width - 16, size.width - 16)
    }

    private func panelHeight(_ size: CGSize, wide: Bool) -> CGFloat {
        if wide { return max(240, size.height - 16) }
        return min(size.height * (pad ? 0.7 : 0.9), size.height - 16)
    }

    private func panel(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if !wide { NexMenuGrabber() }
                header
                    .padding(.horizontal, 18).padding(.top, wide ? 16 : 6).padding(.bottom, 10)
            }
            .contentShape(Rectangle())
            .gesture(closeDrag(wide: wide))
            if question == nil && back == nil && tabs.count > 1 {
                tabBar.padding(.horizontal, 14).padding(.bottom, 12)
                    .gesture(tabSwipe)
            }
            ZStack {
                scroller
                    .id(contentKey)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
            }
            .clipped()
            .nexAnimation(NexMotion.snappy, value: contentKey)
        }
        // 11.0.0: the game's art behind the header, fading into the panel.
        .background(alignment: .top) {
            if let game = NexPlaySession.game {
                GameArtFill(game: game)
                    .frame(height: 210)
                    .blur(radius: 14, opaque: true)
                    // 12.4.0: the blur reached past the gradient and showed as a bright stripe across the menu.
                    .clipped()
                    .overlay {
                        LinearGradient(stops: [.init(color: NexColor.panel.opacity(0.45), location: 0), .init(color: NexColor.panel.opacity(0.82), location: 0.55),
                                               .init(color: NexColor.panel, location: 1)], startPoint: .top, endPoint: .bottom)
                    }
            } else {
                LinearGradient(colors: [light.opacity(0.24), .clear], startPoint: .top, endPoint: .bottom).frame(height: 96)
            }
        }
        .background(NexColor.panel.opacity(0.97), in: shape)
        .modifier(ArtTintReader(game: NexPlaySession.game, tint: $artTint))
        .clipShape(shape)
        .overlay(shape.strokeBorder(NexColor.stroke, lineWidth: 1))
        .overlay(alignment: .bottom) { statusCapsule }
        .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
        .nexAnimation(NexMotion.snappy, value: status)
        .nexAnimation(NexMotion.snappy, value: pageTitle)
        .nexAnimation(NexMotion.snappy, value: question?.id)
    }

    /// The menu's content (re-made per tab and page so it slides in from the side it came from).
    private var contentKey: String { "\(tab)|\(pageTitle ?? "")|\(question == nil ? "" : "q")" }

    private var scroller: some View {
        ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let question {
                            confirmCard(question)
                        } else {
                            content()
                        }
                    }
                    .padding(14)
                    .padding(.bottom, 44)
                    .onPreferenceChange(NexMenuOrderKey.self) { ids in navigator.order = ids }
                }
                .scrollIndicators(.hidden)
                .onChange(of: navigator.focused) { _, id in
                    guard let id, navigator.controllerActive else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
                }
        }
    }

    /// Drag the header to put the menu away: down in portrait, toward the edge in landscape.
    private func closeDrag(wide: Bool) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in drag = value.translation }
            .onEnded { value in
                let distance = wide ? -value.translation.width : value.translation.height
                let flung = wide ? -value.predictedEndTranslation.width : value.predictedEndTranslation.height
                if distance > 90 || flung > 260 {
                    NexHaptics.tap()
                    close()
                } else {
                    withAnimation(NexMotion.pick(NexMotion.snappy)) { drag = .zero }
                }
            }
    }

    /// Swipe across the tab bar to change tabs.
    private var tabSwipe: some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                let dx = value.translation.width
                guard abs(dx) > 40, abs(dx) > abs(value.translation.height) * 1.5 else { return }
                navigator.onTab?(dx < 0 ? 1 : -1)
            }
    }

    // MARK: Header and tabs

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            if let back, question == nil {
                Button {
                    NexHaptics.tap()
                    back()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(NexGlassIconButtonStyle(size: 36))
                .accessibilityLabel("Back")
            } else {
                Group {
                    if let game = NexPlaySession.game {
                        GameArtFill(game: game)
                    } else {
                        Image(systemName: symbol)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(tint.gradient)
                    }
                }
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                NexMenuEyebrow(text: back == nil || question != nil ? eyebrow : title, tint: NexColor.textSoft)
                Text(question != nil ? title : (pageTitle ?? title))
                    .font(NexType.title(pad ? 22 : 19))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
                if question == nil && back == nil {
                    NexMenuLiveStrip()
                }
            }
            Spacer(minLength: 8)
            if working { ProgressView().tint(NexColor.text) }
            Button {
                NexHaptics.tap()
                close()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(NexGlassIconButtonStyle(size: 36))
            .accessibilityLabel("Back to the game")
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(tabs) { item in
                let selected = item.id == tab
                Button {
                    guard !selected else { return }
                    NexHaptics.selection()
                    NexMotion.run(NexMotion.snappy) { tab = item.id }
                } label: {
                    VStack(spacing: 3) {
                        if let icon = item.symbol { Image(systemName: icon).font(.system(size: 15, weight: .semibold)) }
                        Text(item.title)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                        .foregroundStyle(selected ? NexColor.onAccent : NexColor.textSoft)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            if selected {
                                Capsule().fill(NexColor.accent).matchedGeometryEffect(id: "tab", in: tabSpace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .nexGlassCapsule()
    }

    @ViewBuilder private var statusCapsule: some View {
        if let status {
            // 10.0.0: a mark that says whether it worked.
            let failed = Self.looksFailed(status)
            Label(status, systemImage: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .labelStyle(NexStatusLabelStyle(tint: failed ? NexColor.danger : NexColor.accentSoft))
                .font(NexType.label)
                .foregroundStyle(NexColor.text)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .nexGlassCapsule()
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(false)
        }
    }

    /// Status lines are plain text; these words mean something didn't work.
    static func looksFailed(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["couldn't", "could not", "can't", "cannot", "failed", "error", "not found", "no quick", "nothing to", "didn't"]
            .contains { lower.contains($0) }
    }

    // MARK: A question

    private func confirmCard(_ ask: NexMenuQuestion) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(ask.title).font(NexType.title(19)).fixedSize(horizontal: false, vertical: true)
            if !ask.message.isEmpty {
                Text(ask.message).font(NexType.body).foregroundStyle(NexColor.textSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(ask.answers) { answer in
                if answer.destructive {
                    Button {
                        NexHaptics.warning()
                        question = nil
                        answer.action()
                    } label: {
                        Text(answer.title)
                            .font(NexType.label)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(NexColor.danger.opacity(0.9), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .nexMenuFocusable("question.\(answer.title)") {
                        NexHaptics.warning()
                        question = nil
                        answer.action()
                    }
                } else {
                    Button {
                        NexHaptics.press()
                        question = nil
                        answer.action()
                    } label: {
                        Text(answer.title)
                    }
                    .buttonStyle(NexPrimaryButtonStyle())
                    .nexMenuFocusable("question.\(answer.title)") {
                        NexHaptics.press()
                        question = nil
                        answer.action()
                    }
                }
            }
            Button("Cancel") { question = nil }
                .buttonStyle(NexGlassButtonStyle())
                .nexMenuFocusable("question.cancel") { question = nil }
        }
        .padding(16)
        .background(NexColor.surface.opacity(0.9), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(NexColor.stroke, lineWidth: 1))
        .transition(.opacity)
    }
}

/// 10.0.0: icon + text for the menu's status capsule.
struct NexStatusLabelStyle: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

/// 10.0.0: the tab each game's menu was left on (this app run), so it opens there again.
@MainActor
enum NexMenuMemory {
    static var tabs: [String: String] = [:]
}

/// 10.0.0: the little bar at the top of the menu in portrait: drag it (or the header) down to put the menu away.
struct NexMenuGrabber: View {
    var body: some View {
        Capsule()
            .fill(NexColor.textSoft.opacity(0.45))
            .frame(width: 38, height: 5)
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
            .accessibilityHidden(true)
    }
}

/// 10.0.0: when the current game started (every runtime; set by GameScreen), for the menu's "playing for" line.
@MainActor
enum NexPlaySession {
    static var started: Date?
    /// 11.0.0: the running game, so every engine's menu can wear its art and colour.
    static var game: Game?

    static func begin(_ running: Game) {
        started = Date()
        game = running
    }
}

/// 10.0.0: the status bar is hidden in games, so the menu shows the time, the battery and how long this session has run.
struct NexMenuLiveStrip: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            HStack(spacing: 8) {
                Text(context.date, style: .time)
                if let played = Self.played(at: context.date) {
                    Text("·")
                    Label(played, systemImage: "hourglass").labelStyle(.titleAndIcon)
                }
                if let battery = Self.battery() {
                    Text("·")
                    Label(battery.text, systemImage: battery.symbol)
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(battery.low ? NexColor.danger : NexColor.textSoft)
                }
            }
            .font(.system(.caption2, design: .rounded).weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(NexColor.textSoft)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }

    @MainActor
    private static func played(at now: Date) -> String? {
        guard let start = NexPlaySession.started else { return nil }
        let minutes = max(0, Int(now.timeIntervalSince(start) / 60))
        if minutes < 1 { return "just started" }
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60) h \(minutes % 60) min"
    }

    @MainActor
    private static func battery() -> (text: String, symbol: String, low: Bool)? {
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled { device.isBatteryMonitoringEnabled = true }
        let level = device.batteryLevel
        guard level >= 0 else { return nil }
        let percent = Int((level * 100).rounded())
        let charging = device.batteryState == .charging || device.batteryState == .full
        let symbol: String
        if charging {
            symbol = "battery.100percent.bolt"
        } else if percent > 75 {
            symbol = "battery.100percent"
        } else if percent > 50 {
            symbol = "battery.75percent"
        } else if percent > 25 {
            symbol = "battery.50percent"
        } else if percent > 10 {
            symbol = "battery.25percent"
        } else {
            symbol = "battery.0percent"
        }
        return ("\(percent)%", symbol, percent <= 15 && !charging)
    }
}

// MARK: - Sections and rows

/// A small caps label over a section or a title.
struct NexMenuEyebrow: View {
    let text: String
    var tint: Color = NexColor.textSoft

    var body: some View {
        Text(text.uppercased())
            .font(.system(.caption2, design: .rounded).weight(.bold))
            .tracking(0.7)
            .foregroundStyle(tint)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A titled card of rows with hairlines between them (BCD's section).
struct NexMenuSection<Content: View>: View {
    let title: String?
    let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title { NexMenuEyebrow(text: title).padding(.leading, 4) }
            Group(subviews: content) { rows in
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            Rectangle().fill(NexColor.stroke.opacity(0.7)).frame(height: 1).padding(.leading, 14)
                        }
                        row
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NexColor.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: NexMetrics.cornerM, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: NexMetrics.cornerM, style: .continuous).strokeBorder(NexColor.stroke, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: NexMetrics.cornerM, style: .continuous))
            }
        }
    }
}

/// Symbol, title and detail on the left of a row.
private struct NexMenuTitles: View {
    let title: String
    let detail: String?
    let symbol: String?
    var tint: Color = NexColor.text

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint == NexColor.text ? NexColor.accentSoft : tint)
                    .frame(width: 30, height: 30)
                    .background((tint == NexColor.text ? NexColor.accent : tint).opacity(0.2), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(NexType.label).foregroundStyle(tint).fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).font(NexType.caption).foregroundStyle(NexColor.textSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// A row that is one button.
struct NexMenuRow: View {
    enum Accessory { case none, chevron, value(String), check(Bool) }

    let title: String
    var detail: String? = nil
    var symbol: String? = nil
    var accessory: Accessory = .none
    var destructive = false
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button {
            NexHaptics.tap()
            action()
        } label: {
            HStack(spacing: 12) {
                NexMenuTitles(title: title, detail: detail, symbol: symbol, tint: destructive ? NexColor.danger : NexColor.text)
                Spacer(minLength: 8)
                switch accessory {
                case .none:
                    EmptyView()
                case .chevron:
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(NexColor.textSoft)
                case .value(let text):
                    HStack(spacing: 6) {
                        Text(text).font(NexType.caption).foregroundStyle(NexColor.textSoft).lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(NexColor.textSoft)
                    }
                case .check(let on):
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(on ? NexColor.accent : NexColor.textSoft.opacity(0.6))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(NexMenuRowPressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .nexMenuFocusable("row.\(title).\(detail ?? "")", enabled: enabled) {
            NexHaptics.tap()
            action()
        }
    }
}

/// A row with an on/off switch; the whole row is the button.
struct NexMenuToggleRow: View {
    let title: String
    var detail: String? = nil
    var symbol: String? = nil
    let isOn: Bool
    var enabled = true
    let set: (Bool) -> Void

    var body: some View {
        Button {
            NexHaptics.selection()
            NexMotion.run(NexMotion.snappy) { set(!isOn) }
        } label: {
            HStack(spacing: 12) {
                NexMenuTitles(title: title, detail: detail, symbol: symbol)
                Spacer(minLength: 8)
                NexMenuSwitch(on: isOn)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(NexMenuRowPressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityValue(isOn ? "On" : "Off")
        .nexMenuFocusable("toggle.\(title)", token: isOn ? "1" : "0", enabled: enabled) {
            NexHaptics.selection()
            NexMotion.run(NexMotion.snappy) { set(!isOn) }
        }
    }
}

/// One choice of a chips row.
struct NexMenuChoice<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var id: Value { value }
}

/// A title over wrapping chips; `selected` nil = buttons with no selection (actions); `isOn` for several at once.
struct NexMenuChipsRow<Value: Hashable>: View {
    let title: String
    var detail: String? = nil
    var symbol: String? = nil
    let choices: [NexMenuChoice<Value>]
    let isOn: (Value) -> Bool
    var enabled = true
    let choose: (Value) -> Void

    init(title: String, detail: String? = nil, symbol: String? = nil, choices: [NexMenuChoice<Value>], selected: Value?,
         enabled: Bool = true, choose: @escaping (Value) -> Void) {
        self.init(title: title, detail: detail, symbol: symbol, choices: choices, isOn: { $0 == selected },
                  enabled: enabled, choose: choose)
    }

    init(title: String, detail: String? = nil, symbol: String? = nil, choices: [NexMenuChoice<Value>],
         isOn: @escaping (Value) -> Bool, enabled: Bool = true, choose: @escaping (Value) -> Void) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.choices = choices
        self.isOn = isOn
        self.enabled = enabled
        self.choose = choose
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            NexMenuTitles(title: title, detail: detail, symbol: symbol)
            NexChipFlow(spacing: 7) {
                ForEach(choices) { choice in
                    let on = isOn(choice.value)
                    Button {
                        NexHaptics.selection()
                        NexMotion.run(NexMotion.snappy) { choose(choice.value) }
                    } label: {
                        Text(choice.title)
                            .font(NexType.label)
                            .lineLimit(1)
                            .foregroundStyle(on ? NexColor.onAccent : NexColor.text)
                            .padding(.horizontal, 13)
                            .frame(minHeight: 34)
                            .background {
                                if on { Capsule().fill(NexColor.accent) } else { Capsule().fill(NexColor.surfaceRaised) }
                            }
                            .overlay(Capsule().strokeBorder(NexColor.stroke, lineWidth: on ? 0 : 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(NexMenuRowPressStyle())
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .nexMenuFocusable("chip.\(title).\(choice.title)", token: on ? "1" : "0", enabled: enabled) {
                        NexHaptics.selection()
                        NexMotion.run(NexMotion.snappy) { choose(choice.value) }
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }
}

/// A title, a value and a bar to drag.
struct NexMenuSliderRow: View {
    let title: String
    var symbol: String? = nil
    let value: Double
    let range: ClosedRange<Double>
    var step: Double = 0
    let text: String
    let change: (Double) -> Void
    var commit: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                NexMenuTitles(title: title, detail: nil, symbol: symbol)
                Spacer(minLength: 8)
                Text(verbatim: text).font(NexType.number).foregroundStyle(NexColor.accentSoft)
            }
            NexValueBar(value: value, range: range, step: step, set: change, done: commit)
                .frame(height: 28)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(text)
        .accessibilityAdjustableAction { direction in
            let size = step > 0 ? step : (range.upperBound - range.lowerBound) / 10
            let next = min(range.upperBound, max(range.lowerBound, value + (direction == .increment ? size : -size)))
            change(next)
            commit()
        }
        .nexMenuFocusable("slider.\(title)", token: text, step: { delta in
            let size = step > 0 ? step : (range.upperBound - range.lowerBound) / 10
            let next = min(range.upperBound, max(range.lowerBound, value + Double(delta) * size))
            change(next)
            commit()
        }) {}
    }
}

/// A line of help text inside a section.
struct NexMenuNote: View {
    let text: String
    var symbol: String? = nil
    var tint: Color = NexColor.textSoft

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)) }
            Text(text).font(NexType.caption).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

/// Any view as a padded row.
struct NexMenuCustomRow<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Small controls

private struct NexMenuRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.white.opacity(configuration.isPressed ? 0.06 : 0))
            .animation(NexMotion.press, value: configuration.isPressed)
    }
}

/// An on/off switch in the accent colour.
struct NexMenuSwitch: View {
    let on: Bool

    var body: some View {
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule()
                .fill(on ? NexColor.accent : NexColor.surfaceRaised)
                .overlay(Capsule().strokeBorder(NexColor.stroke, lineWidth: on ? 0 : 1))
            Circle().fill(Color.white).frame(width: 22, height: 22).padding(3)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        }
        .frame(width: 50, height: 28)
        .nexAnimation(NexMotion.snappy, value: on)
        .accessibilityHidden(true)
    }
}

/// A value along a bar: drag or tap to set it; snaps to `step` (0 = no snapping).
struct NexValueBar: View {
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let set: (Double) -> Void
    var done: () -> Void = {}

    var body: some View {
        GeometryReader { proxy in
            let span = max(0.0001, range.upperBound - range.lowerBound)
            let fraction = min(1, max(0, (value - range.lowerBound) / span))
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(NexColor.surfaceRaised).frame(height: 6)
                Capsule().fill(NexColor.accentGradient).frame(width: max(6, width * fraction), height: 6)
                Circle().fill(Color.white).frame(width: 22, height: 22)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .offset(x: max(0, min(width - 22, width * fraction - 11)))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    let share = min(1, max(0, drag.location.x / max(1, width)))
                    var next = range.lowerBound + share * span
                    if step > 0 { next = (next / step).rounded() * step }
                    next = min(range.upperBound, max(range.lowerBound, next))
                    if abs(next - value) > max(step / 4, 0.001) { set(next) }
                }
                .onEnded { _ in done() })
        }
    }
}

/// Chips in rows, wrapping when a row is full.
struct NexChipFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { y += line + spacing; x = 0; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { y += line + spacing; x = bounds.minX; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}
