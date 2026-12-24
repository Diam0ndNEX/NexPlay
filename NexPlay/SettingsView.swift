import SwiftUI

// Settings pages, grouped like RPGPlayer (ideas only): a searchable list of pages with coloured icon tiles.

/// One page of Settings.
enum NexSettingsPage: String, CaseIterable, Identifiable, Hashable {
    case setupCenter, appearance, controls, gameplay, jit, windows, translation, privacy, backup, advanced, diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .setupCenter: return "Setup Center"
        case .appearance: return "Appearance"
        case .controls: return "Controls"
        case .gameplay: return "Gameplay & Performance"
        case .jit: return "JIT & Performance"
        case .windows: return "Windows Games"
        case .translation: return "Translation"
        case .privacy: return "Privacy"
        case .backup: return "Import & Backup"
        case .advanced: return "Advanced"
        case .diagnostics: return "Diagnostics"
        }
    }

    var subtitle: String {
        switch self {
        case .setupCenter: return "A checklist of what Windows games need, with a fix for each"
        case .appearance: return "Colour profile, theme, background, library layout"
        case .controls: return "Virtual gamepad, control bar, haptics and physical controllers"
        case .gameplay: return "Power profiles, idle pause, orientation, sound and RPG Maker modes"
        case .jit: return "Built-in JIT: pairing file, connection, status and test"
        case .windows: return "Windows engine: memory, graphics, .NET and Visual C++, every engine option"
        case .translation: return "In-game text translation"
        case .privacy: return "Hide games and collections behind Face ID, Touch ID or a passcode"
        case .backup: return "Automatic save backups and exports"
        case .advanced: return "Engines and runtimes, storage, what's new, app log"
        case .diagnostics: return "Device, signing, entitlements, JIT state and a report for bug reports"
        }
    }

    var symbol: String {
        switch self {
        case .setupCenter: return "checklist"
        case .appearance: return "paintpalette.fill"
        case .controls: return "gamecontroller.fill"
        case .gameplay: return "bolt.fill"
        case .jit: return "cpu"
        case .windows: return "pc"
        case .translation: return "character.bubble.fill"
        case .privacy: return "lock.fill"
        case .backup: return "externaldrive.fill"
        case .advanced: return "wrench.and.screwdriver.fill"
        case .diagnostics: return "stethoscope"
        }
    }

    var color: Color {
        switch self {
        case .setupCenter: return .pink
        case .appearance: return .indigo
        case .controls: return .blue
        case .gameplay: return .orange
        case .jit: return .yellow
        case .windows: return .cyan
        case .translation: return .teal
        case .privacy: return .green
        case .backup: return .purple
        case .advanced: return .gray
        case .diagnostics: return .mint
        }
    }

    /// The settings home, in groups.
    static let groups: [(title: String, pages: [NexSettingsPage])] = [
        ("Look and Play", [.appearance, .controls, .gameplay, .translation]),
        ("Library", [.backup, .privacy]),
        ("Windows Games", [.setupCenter, .jit, .windows]),
        ("App", [.advanced, .diagnostics]),
    ]

    /// Setting names on the page, for search.
    var rows: [String] {
        switch self {
        case .setupCenter:
            return ["Checklist", "Pairing File", "Connection", "VPN", "JIT Test", "Entitlements", "Windows Runtime", "Free Storage"]
        case .appearance:
            return ["Colour Profile", "Custom Colour", "Dark Mode", "Theme", "Animated Background", "Background Theme",
                    "Library View", "Card Size", "Title Under the Cover", "Edit Home", "Pixel Font", "App Icon"]
        case .controls:
            return ["Button Look", "Slide Between Buttons", "Virtual Gamepad Size", "Virtual Gamepad Opacity", "Control Type", "Joystick", "D-Pad",
                    "Reset Default Touch Layout", "Control Bar Opacity", "Control Bar Size", "Drawer Direction",
                    "Glass Effect", "Auto-Hide Controls", "Show Fast Forward Button", "Show Screenshot Button",
                    "Show Keyboard Button", "Reset Control Bar Position", "Haptic Feedback", "Haptic Strength",
                    "Enable Physical Controller", "Auto-hide Virtual Gamepad", "Show Control Bar With Controller",
                    "Controller Mode", "Controller Mapping", "Button Mapping", "Hardware Keyboard",
                    "Hide Touch Controls With a Keyboard", "Keyboard Shortcuts"]
        case .gameplay:
            return ["Auto-rotate In Games", "Game Orientation", "Auto-rotate Outside Games", "Portrait Game Position",
                    "Play Sound in Silent Mode", "Keep Screen Awake", "Desktop Mode", "Sharp Pixels", "NW.js Mode",
                    "Power Profile", "Battery Saver", "Idle Pause", "Thermal Guard"]
        case .jit:
            return ["JIT", "Enable JIT Now", "Pairing File", "Import Pairing File", "Connection", "VPN", "LocalDevVPN", "Check Connection",
                    "Developer Disk Image", "StikDebug", "TXM", "Enable JIT at App Launch", "Enable JIT When a Game Needs It"]
        case .windows:
            return ["Memory", "JIT Pool", "Video Memory", "Swap File", "Thread Sync", "Eco Mode", "Background",
                    "Resolution", "Frame Cap", "MetalFX", "Direct3D 9", "Screen Orientation", "Performance HUD",
                    "Wine Mono", ".NET", "Visual C++", "MFC", "Wine Gecko", "All Engine Options", "bcd.cfg"]
        case .translation:
            return ["Translate MV/MZ Games", "English", "Machine Translation", "MTool", "TranslateFile.json", "Cheat Engine"]
        case .privacy:
            return ["Privacy Lock", "Hidden Games", "Face ID", "Unhide All Games", "Games in iOS Search", "Spotlight"]
        case .backup:
            return ["Automatic Save Backups", "Keep Backups", "Back Up All Now", "Export All Saves", "Full Backup", "Restore Backup", "Sync Folder"]
        case .advanced:
            return ["Engines & Runtimes", "Ren'Py", "Godot", "Flash", "Clear Runtime Cache", "Storage", "Rescued Saves", "Free Space", "What's New", "App Log", "Credits"]
        case .diagnostics:
            return ["Device", "iOS Version", "TXM", "Memory", "Entitlements", "get-task-allow", "Increased Memory Limit",
                    "Extended Virtual Addressing", "JIT", "Build Flags", "Copy Report", "Copy Log"]
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    /// 7.4.0: true when shown as the Settings tab (no Done button).
    var embedded = false

    @State private var search = ""
    /// 11.0.0: pages opened from the command palette.
    @EnvironmentObject private var appState: AppState
    @State private var path: [NexSettingsPage] = []
    @State private var confirmReset = false
    @State private var message: String?
    /// 9.0.0 iPad: regular width shows the pages in a sidebar with the open page beside it.
    @Environment(\.horizontalSizeClass) private var horizontal
    @State private var splitSelection: SettingsSelection? = .page(.setupCenter)

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "v\(short) (\(build))"
    }

    private var platform: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }

    private var hits: [(page: NexSettingsPage, row: String)] {
        var list: [(page: NexSettingsPage, row: String)] = []
        for page in NexSettingsPage.allCases {
            for row in [page.title] + page.rows where row.localizedCaseInsensitiveContains(search) {
                list.append((page: page, row: row))
            }
        }
        return list
    }

    var body: some View {
        Group {
            if horizontal == .regular {
                splitBody
            } else {
                stackBody
            }
        }
        .onAppear(perform: openAskedPage)
        .onChange(of: appState.settingsPage) { _, _ in openAskedPage() }
        .confirmationDialog("Reset all settings?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset Settings", role: .destructive) { resetDefaults() }
        } message: {
            Text("Games, saves, layouts and collections stay.")
        }
        .alert("NexPlay", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private func openAskedPage() {
        guard let page = appState.settingsPage else { return }
        appState.settingsPage = nil
        splitSelection = .page(page)
        path = [page]
    }

    private var stackBody: some View {
        NavigationStack(path: $path) {
            // 8.1.1: custom glass rows instead of the stock List look.
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if search.isEmpty {
                        mainSections
                    } else {
                        searchResults
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 20)
            }
            .nexClearsTabBar()
            .background(AppBackground().ignoresSafeArea())
            .navigationTitle("Settings")
            // 8.7.10: under the title (the iOS 26 default is a bottom bar, which sat behind the tab bar).
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search settings")
            .navigationDestination(for: NexSettingsPage.self) { page in
                SettingsPageView(page: page)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !embedded { SheetCloseButton { dismiss() } }
                }
            }
        }
    }

    // MARK: - iPad split view (9.0.0)

    private var splitBody: some View {
        // 12.4.0: two plain columns. In a NavigationSplitView a page opened inside a page stayed on top when another row was
        // tapped on the left: the row lit up and nothing changed.
        HStack(spacing: 0) {
            NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if search.isEmpty {
                        splitSections
                    } else if hits.isEmpty {
                        Text("No settings match \u{201C}\(search)\u{201D}.")
                            .font(NexType.body)
                            .foregroundStyle(NexColor.textSoft)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 30)
                    } else {
                        NexRowGroup {
                            ForEach(Array(hits.enumerated()), id: \.offset) { index, hit in
                                if index > 0 { NexRowDivider() }
                                splitButton(.page(hit.page)) {
                                    NexNavRow(title: hit.row, subtitle: hit.page.title, symbol: hit.page.symbol, tint: hit.page.color,
                                              showsChevron: false)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 20)
            }
            .nexClearsTabBar()
            .background(AppBackground().ignoresSafeArea())
            .navigationTitle("Settings")
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search settings")
            .nexHardTopEdge()
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !embedded { SheetCloseButton { dismiss() } }
                }
            }
            }
            .frame(width: 350)
            NexColor.stroke.frame(width: 1).ignoresSafeArea()
            NavigationStack {
                splitDetail
            }
            // A new page starts at its top (pages pushed inside the old one are closed).
            .id(splitSelection)
        }
        .background(AppBackground().ignoresSafeArea())
    }

    @ViewBuilder private var splitDetail: some View {
        switch splitSelection {
        case .page(let page)?:
            SettingsPageView(page: page)
        case .credits?:
            CreditsView()
                .scrollContentBackground(.hidden)
                .nexClearsTabBar()
                .background(AppBackground().ignoresSafeArea())
                .navigationTitle("Credits")
                .navigationBarTitleDisplayMode(.inline)
        case nil:
            VStack(spacing: 12) {
                Image(systemName: "gearshape.2.fill").font(.system(size: 44)).foregroundStyle(NexColor.accentSoft)
                Text("Pick a page on the left").font(NexType.heading).foregroundStyle(NexColor.textSoft)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppBackground().ignoresSafeArea())
        }
    }

    @ViewBuilder private var splitSections: some View {
        ForEach(NexSettingsPage.groups, id: \.title) { group in
            NexSectionHeader(title: group.title).padding(.top, 6)
            NexRowGroup {
                ForEach(Array(group.pages.enumerated()), id: \.element) { index, page in
                    if index > 0 { NexRowDivider() }
                    splitButton(.page(page)) {
                        NexNavRow(title: page.title, subtitle: page.subtitle, symbol: page.symbol, tint: page.color, showsChevron: false)
                    }
                }
            }
        }
        NexSectionHeader(title: "About", symbol: "info.circle.fill", tint: .teal)
            .padding(.top, 10)
        NexRowGroup {
            HStack(spacing: 14) {
                Group {
                    if let icon = AppIconImage.image {
                        Image(uiImage: icon).resizable()
                    } else {
                        Image(systemName: "gamecontroller.fill").font(.title2).foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(NexColor.accentGradient)
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("NexPlay").nexDisplay(20).foregroundStyle(NexColor.text)
                    Text("\(version) · \(platform)").font(NexType.caption).foregroundStyle(NexColor.textSoft)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            NexRowDivider()
            splitButton(.credits) {
                NexNavRow(title: "Credits", symbol: "heart.text.square.fill", tint: .pink, showsChevron: false)
            }
        }
        NexRowGroup {
            Button { confirmReset = true } label: {
                NexNavRow(title: "Reset to Defaults", symbol: "arrow.counterclockwise", tint: NexColor.danger, showsChevron: false)
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
        }
        .padding(.top, 10)
    }

    /// A sidebar row: tapping it opens the page beside the list; the open page's row is highlighted.
    private func splitButton<Label: View>(_ target: SettingsSelection, @ViewBuilder label: () -> Label) -> some View {
        let active = splitSelection == target
        return Button {
            if !active { NexHaptics.selection() }
            splitSelection = target
        } label: {
            label()
                .background {
                    if active { NexColor.accent.opacity(0.2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    @ViewBuilder private var mainSections: some View {
        aboutHeader
        ForEach(NexSettingsPage.groups, id: \.title) { group in
            NexSectionHeader(title: group.title).padding(.top, 10)
            NexRowGroup {
                ForEach(Array(group.pages.enumerated()), id: \.element) { index, page in
                    if index > 0 { NexRowDivider() }
                    NavigationLink(value: page) { SettingsTile(page: page) }
                        .buttonStyle(.plain)
                }
            }
        }

        NexSectionHeader(title: "About")
            .padding(.top, 10)
        NexRowGroup {
            NavigationLink { WhatsNewView(standalone: false).nexSettingsPage() } label: {
                NexNavRow(title: "What's New", symbol: "sparkles", tint: .indigo)
            }
            .buttonStyle(.plain)
            NexRowDivider()
            NavigationLink { CreditsView().nexSettingsPage() } label: {
                NexNavRow(title: "Credits", symbol: "heart.text.square.fill", tint: .pink)
            }
            .buttonStyle(.plain)
        }

        NexRowGroup {
            Button { confirmReset = true } label: {
                NexNavRow(title: "Reset to Defaults", symbol: "arrow.counterclockwise", tint: NexColor.danger, showsChevron: false)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 10)
        Text("Resets settings only. Games, saves, layouts and collections stay.")
            .font(NexType.caption)
            .foregroundStyle(NexColor.textSoft)
            .padding(.horizontal, 6)
    }

    /// The app and its version.
    private var aboutHeader: some View {
        HStack(spacing: 16) {
            Group {
                if let icon = AppIconImage.image {
                    Image(uiImage: icon).resizable()
                } else {
                    Image(systemName: "gamecontroller.fill").font(.title2).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(NexColor.accentGradient)
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("NexPlay").nexDisplay(24).foregroundStyle(NexColor.text)
                Text("\(version) · \(platform)").font(NexType.caption).foregroundStyle(NexColor.textSoft)
            }
            Spacer(minLength: 0)
        }
        .nexCard(padding: 16)
    }

    @ViewBuilder private var searchResults: some View {
        if hits.isEmpty {
            Text("No settings match \u{201C}\(search)\u{201D}.")
                .font(NexType.body)
                .foregroundStyle(NexColor.textSoft)
                .frame(maxWidth: .infinity)
                .padding(.top, 30)
        } else {
            NexRowGroup {
                ForEach(Array(hits.enumerated()), id: \.offset) { index, hit in
                    if index > 0 { NexRowDivider() }
                    NavigationLink(value: hit.page) {
                        NexNavRow(title: hit.row, subtitle: hit.page.title, symbol: hit.page.symbol, tint: hit.page.color)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func resetDefaults() {
        let defaults = UserDefaults.standard
        var keys: [String] = SettingsKey.all + SettingsKey.playerKeys + SettingsKey.padLookKeys + SettingsKey.backgroundKeys + SettingsKey.jitKeys
        keys += [SettingsKey.testLink]
        keys += SettingsKey.audioKeys + SettingsKey.journalKeys + SettingsKey.homeKeys + SettingsKey.libraryViewKeys + [SettingsKey.spotlightGames]
        keys += SettingsKey.powerKeys + SettingsKey.hudKeys + SettingsKey.controllerKeys + SettingsKey.keyboardKeys
        keys += [SettingsKey.translationEnabled, SettingsKey.machineTranslation, SettingsKey.cheatEnglish, SettingsKey.colorProfile, SettingsKey.colorProfileSeed]
        for key in keys { defaults.removeObject(forKey: key) }
        OrientationManager.unlock()
        NexTheme.shared.reload()
        TestLink.shared.forgetBrowsers()
        TestLink.shared.apply()
        AppLog.log("settings reset to defaults")
        // 8.19.0: shown once the confirmation has closed (an alert asked for while it closes can be dropped).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { message = "Settings are back to their defaults." }
    }
}

/// 9.0.0: what the iPad settings sidebar has open.
enum SettingsSelection: Hashable {
    case page(NexSettingsPage)
    case credits
}

/// A row on the main settings list: coloured tile, title and a short description.
struct SettingsTile: View {
    let page: NexSettingsPage

    var body: some View {
        // 8.1.1: a glass-group row (NexNavRow).
        NexNavRow(title: page.title, subtitle: page.subtitle, symbol: page.symbol, tint: page.color)
    }
}

struct SettingsHeader: View {
    let title: String
    let symbol: String
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            // 8.6.3: the design system's section title (rounded small capitals, soft text).
            Text(title.uppercased())
                .font(.system(.caption, design: .rounded).weight(.bold))
                .tracking(0.6)
                .foregroundStyle(NexColor.textSoft)
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
    }
}

/// A setting name with a one-line explanation under it.
struct SettingLabel: View {
    let title: String
    let detail: String

    init(_ title: String, _ detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(NexType.body).foregroundStyle(NexColor.text)
            Text(detail).font(NexType.caption).foregroundStyle(NexColor.textSoft)
        }
    }
}

/// A slider with its title and current value on one line.
struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).font(NexType.number).foregroundStyle(NexColor.accentSoft)
            }
            Slider(value: $value, in: range)
        }
    }
}

private func percent(_ value: Double) -> String {
    "\(Int((value * 100).rounded()))%"
}

/// Shows one settings page with the app background.
struct SettingsPageView: View {
    let page: NexSettingsPage

    var body: some View {
        Group {
            switch page {
            case .setupCenter: SetupCenterView()
            case .appearance: AppearanceSettings()
            case .controls: ControlsSettings()
            case .gameplay: GameplaySettings()
            case .jit: JITSettingsView()
            case .windows: WindowsSettingsPage()
            case .translation: TranslationGlobalSettings()
            case .privacy: PrivacySettings()
            case .backup: BackupSettings()
            case .advanced: AdvancedSettings()
            case .diagnostics: DiagnosticsView()
            }
        }
        .scrollContentBackground(.hidden)
        // 8.1.1: last rows and footers stay clear of the tab bar; Setup Center draws its own backdrop.
        .nexClearsTabBar()
        .background {
            if page != .setupCenter { AppBackground().ignoresSafeArea() }
        }
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Appearance

struct AppearanceSettings: View {
    @State private var themeStore = NexTheme.shared
    @State private var customColor = Color(red: 0.62, green: 0.48, blue: 1)
    @AppStorage(SettingsKey.theme) private var theme = "dark"
    @AppStorage(SettingsKey.animatedBackground) private var animated = true
    @AppStorage(SettingsKey.backgroundTheme) private var backgroundTheme = "nebula"
    @AppStorage(SettingsKey.libraryLayout) private var layout = "grid"
    @AppStorage(SettingsKey.titleUnderCard) private var titleUnder = true
    @AppStorage(SettingsKey.libraryCardSize) private var cardSize = LibraryCardSize.medium.rawValue
    @State private var editingHome = false
    @AppStorage(SettingsKey.pixelFont) private var pixelFont = true
    @AppStorage(SettingsKey.tapOpensGamePage) private var tapOpensPage = true

    var body: some View {
        NexForm {
            // 8.1.1: colour profiles (the design system's semantic colours).
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(themeStore.profiles) { profile in
                            profileButton(profile)
                        }
                    }
                    .padding(.vertical, 6)
                }
                ColorPicker("Custom Colour", selection: $customColor, supportsOpacity: false)
                    .onChange(of: customColor) { _, color in themeStore.setMainColor(color) }
            } header: {
                SettingsHeader(title: "Colour Profile", symbol: "swatchpalette.fill", color: .pink)
            } footer: {
                Text("Every screen follows the chosen colours. A custom colour tints the surfaces too.")
            }

            Section {
                Toggle(isOn: $pixelFont) {
                    SettingLabel("Pixel Font", "Retro pixel lettering (Departure Mono) for big titles and the touch controls. Fully applies after reopening the app.")
                }
                Toggle(isOn: $tapOpensPage) {
                    SettingLabel("Tap Opens Game Page", "Tapping a game shows its page with saves, gallery and mods. Turn off to start games right away.")
                }
                Picker("Appearance", selection: $theme) {
                    Text("Dark").tag("dark")
                    Text("Light").tag("light")
                    Text("System").tag("system")
                }
                Toggle(isOn: $animated) {
                    SettingLabel("Animated Background", "Turn off to use a still background and save battery.")
                }
            } header: {
                SettingsHeader(title: "Appearance", symbol: "paintpalette.fill", color: .indigo)
            }

            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(BackgroundTheme.allCases) { item in
                            themeButton(item)
                        }
                    }
                    .padding(.vertical, 6)
                }
            } header: {
                SettingsHeader(title: "Background Theme", symbol: "sparkles", color: .purple)
            } footer: {
                Text("Shown behind the library and settings in dark mode. Light mode always uses the colour profile.")
            }

            Section {
                Picker("Library View", selection: $layout) {
                    Label("Grid View", systemImage: "square.grid.2x2").tag("grid")
                    Label("List View", systemImage: "list.bullet").tag("list")
                }
                Toggle("Title Under the Cover", isOn: $titleUnder)
                Picker("Card Size", selection: $cardSize) {
                    ForEach(LibraryCardSize.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Button { editingHome = true } label: { Label("Edit Home", systemImage: "slider.horizontal.3") }
            } header: {
                SettingsHeader(title: "Home and Library", symbol: "house.fill", color: .blue)
            }
            AppIconSection()
        }
        .sheet(isPresented: $editingHome) { HomeEditor() }
    }

    private func profileButton(_ profile: NexThemeProfile) -> some View {
        let selected = themeStore.current.id == profile.id
        return Button {
            NexHaptics.selection()
            NexMotion.run(NexMotion.snappy) { themeStore.select(profile.id) }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    LinearGradient(colors: [Color(uiColor: profile.dark(.groundTop).uiColor), Color(uiColor: profile.dark(.ground).uiColor)],
                                   startPoint: .top, endPoint: .bottom)
                    HStack(spacing: -6) {
                        Circle().fill(Color(uiColor: profile.dark(.accent).uiColor)).frame(width: 22, height: 22)
                        Circle().fill(Color(uiColor: profile.dark(.accentSecondary).uiColor)).frame(width: 22, height: 22)
                        Circle().fill(Color(uiColor: profile.dark(.accentSoft).uiColor)).frame(width: 22, height: 22)
                    }
                }
                .frame(width: 84, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(selected ? NexColor.accentSoft : Color.white.opacity(0.15), lineWidth: selected ? 3 : 1)
                )
                Text(profile.name)
                    .font(.caption)
                    .foregroundStyle(selected ? NexColor.accentSoft : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(profile.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func themeButton(_ item: BackgroundTheme) -> some View {
        let selected = backgroundTheme == item.rawValue
        return Button {
            backgroundTheme = item.rawValue
        } label: {
            VStack(spacing: 6) {
                Group {
                    if item == .plain {
                        ProfileBackdrop()
                    } else {
                        BackgroundCanvas(theme: item, time: 0)
                    }
                }
                    .frame(width: 84, height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(selected ? Color.accentColor : Color.white.opacity(0.15), lineWidth: selected ? 3 : 1)
                    )
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.white, Color.accentColor)
                                .padding(6)
                        }
                    }
                Label(item.title, systemImage: item.symbol)
                    .font(.caption)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Controls

struct ControlsSettings: View {
    @AppStorage(SettingsKey.touchPadScale) private var padScale = 1.0
    @AppStorage(SettingsKey.touchPadOpacity) private var padOpacity = 1.0
    @AppStorage(SettingsKey.touchDirectionalType) private var directional = "layout"
    @AppStorage(SettingsKey.barOpacity) private var barOpacity = 0.85
    @AppStorage(SettingsKey.barScale) private var barScale = 1.0
    @AppStorage(SettingsKey.barDrawer) private var drawer = "horizontal"
    @AppStorage(SettingsKey.barGlass) private var glass = true
    @AppStorage(SettingsKey.barAutoHide) private var autoHide = true
    @AppStorage(SettingsKey.barShowFastForward) private var showFastForward = true
    @AppStorage(SettingsKey.barShowScreenshot) private var showScreenshot = true
    @AppStorage(SettingsKey.barShowKeyboard) private var showKeyboard = true
    @AppStorage(SettingsKey.barShowCheats) private var showCheats = true
    @AppStorage(SettingsKey.screenshotsToPhotos) private var screenshotsToPhotos = true
    @AppStorage(SettingsKey.hapticsEnabled) private var haptics = true
    @AppStorage(SettingsKey.hapticStrength) private var hapticStrength = 1
    @AppStorage(SettingsKey.physicalControllerEnabled) private var physical = true
    @AppStorage(SettingsKey.hidePadWithController) private var hidePad = true
    @AppStorage(SettingsKey.barWithController) private var barWithController = false
    @AppStorage(SettingsKey.controllerMode) private var controllerMode = "keys"
    @AppStorage(SettingsKey.hidePadWithKeyboard) private var hidePadWithKeyboard = true
    @AppStorage(SettingsKey.keyboardShortcutsInGames) private var keyboardShortcuts = true

    @State private var showControllerMap = false
    @State private var message: String?
    @AppStorage(SettingsKey.padSlide) private var padSlide = false

    var body: some View {
        NexForm {
            Section {
                PadSkinPicker()
                Toggle(isOn: $padSlide) {
                    SettingLabel("Slide Between Buttons", "Roll your thumb from one button to the next without lifting it.")
                }
            } header: {
                SettingsHeader(title: "Button Look", symbol: "paintbrush.fill", color: .purple)
            }

            Section {
                ValueSlider(title: "Size", value: $padScale, range: 0.6...1.6) { String(format: "%.1f×", $0) }
                ValueSlider(title: "Opacity", value: $padOpacity, range: 0.2...1, format: percent)
                Picker("Control Type", selection: $directional) {
                    Text("As in Layout").tag("layout")
                    Label("Joystick", systemImage: "circle.circle").tag("joystick")
                    Label("D-Pad", systemImage: "dpad").tag("dpad")
                }
                Button("Reset Default Touch Layout") {
                    LayoutStore.resetDefault()
                    message = "The default touch layout is back to the built-in one. Games with their own layout keep it."
                }
            } header: {
                SettingsHeader(title: "Virtual Gamepad", symbol: "gamecontroller", color: .blue)
            } footer: {
                Text("Applies the next time a game starts. To move or add buttons, open a game, tap the control bar and then the pencil.")
            }

            Section {
                ValueSlider(title: "Opacity", value: $barOpacity, range: 0.3...1, format: percent)
                ValueSlider(title: "Size", value: $barScale, range: 0.7...1.4, format: percent)
                VStack(alignment: .leading, spacing: 6) {
                    SettingLabel("Drawer Direction", "Opens to the right when the bar sits on the left half of the screen, and to the left on the right half. A vertical drawer that doesn't fit opens sideways.")
                    Picker("Drawer Direction", selection: $drawer) {
                        Text("Horizontal").tag("horizontal")
                        Text("Vertical").tag("vertical")
                    }
                    .pickerStyle(.segmented)
                }
                Toggle(isOn: $glass) { SettingLabel("Glass Effect", "Frosted-glass look for the control bar.") }
                Toggle(isOn: $autoHide) {
                    SettingLabel("Auto-Hide Controls", "Hide the control bar after 5 seconds without use; tap the screen to bring it back. Off while a controller is connected.")
                }
                Toggle(isOn: $showFastForward) { SettingLabel("Show Fast Forward Button", "RPG Maker games only.") }
                Toggle("Show Screenshot Button", isOn: $showScreenshot)
                Toggle(isOn: $screenshotsToPhotos) {
                    SettingLabel("Also Save Screenshots to Photos", "Screenshots always go to the game's Gallery.")
                }
                Toggle(isOn: $showCheats) { SettingLabel("Show Cheat Engine Button", "On the control bar of every game with a cheat engine.") }
                Toggle(isOn: $showKeyboard) { SettingLabel("Show Keyboard Button", "Type letters and numbers into the game, for name entry and the like.") }
                Button("Reset Control Bar Position") {
                    UserDefaults.standard.removeObject(forKey: SettingsKey.barPosition)
                    message = "The control bar goes back to the top right corner the next time a game starts."
                }
            } header: {
                SettingsHeader(title: "Control Bar", symbol: "square.grid.2x2.fill", color: .purple)
            } footer: {
                Text("In a game, drag the NexPlay bubble anywhere and tap it to open the bar: exit, keyboard, on-screen controls, game menu, screenshot, edit controls, fast forward and the cheat engine.")
            }

            Section {
                Toggle(isOn: $haptics) { SettingLabel("Haptic Feedback", "Vibrate when pressing the D-pad or buttons.") }
                Picker("Strength", selection: $hapticStrength) {
                    Text("Light").tag(0)
                    Text("Medium").tag(1)
                    Text("Heavy").tag(2)
                }
                .disabled(!haptics)
            } header: {
                SettingsHeader(title: "Haptics", symbol: "hand.tap.fill", color: .pink)
            }

            Section {
                Toggle(isOn: $physical) { SettingLabel("Enable Physical Controller", "MFi, PlayStation and Xbox controllers.") }
                Toggle(isOn: $hidePad) { SettingLabel("Auto-hide Virtual Gamepad", "Hide on-screen controls while a controller is connected.") }
                    .disabled(!physical)
                Toggle(isOn: $barWithController) {
                    SettingLabel("Show Control Bar With Controller", "Keep the control bar visible while a controller is connected.")
                }
                .disabled(!physical)
                Picker("Controller Mode", selection: $controllerMode) {
                    Text("Send keys (remappable)").tag("keys")
                    Text("Game reads them (Gamepad API)").tag("gamepadAPI")
                }
                .disabled(!physical)
                Button {
                    showControllerMap = true
                } label: {
                    Label("Controller Mapping", systemImage: "pencil")
                }
                .disabled(!physical)
                NavigationLink {
                    ControllersView().nexSettingsPage()
                } label: {
                    SettingLabel("Controllers", "Players, rumble, battery and a live tester, for every engine.")
                }
            } header: {
                SettingsHeader(title: "Physical Controller", symbol: "gamecontroller.fill", color: .green)
            }

            // 9.0.0: hardware keyboards (iPad keyboard cases, Bluetooth keyboards).
            Section {
                Toggle(isOn: $hidePadWithKeyboard) {
                    SettingLabel("Hide Touch Controls With a Keyboard", "While a hardware keyboard is connected. The control bar's gamepad button shows them again.")
                }
                Toggle(isOn: $keyboardShortcuts) {
                    SettingLabel("Keyboard Shortcuts in Games", "Hold ⌘: G Game Panel, S Quick Save, L Quick Load, F Fast Forward, I Performance HUD, P Screenshot, E Edit Controls, W Exit.")
                }
            } header: {
                SettingsHeader(title: "Hardware Keyboard", symbol: "keyboard.fill", color: .gray)
            } footer: {
                Text("Arrow keys, Z/X, Enter, Esc, Shift and every other key go to web games (RPG Maker MV/MZ, HTML5, Godot, Ren'Py...). In the library: ⌘1–3 switch tabs, ⌘F searches, ⌘O adds a game file, ⇧⌘O a game folder.")
            }
        }
        .sheet(isPresented: $showControllerMap) { ControllerMapView(gameID: nil, gameName: nil) }
        .alert("Controls", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }
}

// MARK: - Gameplay & Performance

struct GameplaySettings: View {
    @EnvironmentObject private var store: LibraryStore
    @AppStorage(SettingsKey.autoRotateInGames) private var autoRotateGames = false
    @AppStorage(SettingsKey.newGameOrientation) private var orientation = "landscape"
    @AppStorage(SettingsKey.autoRotateOutside) private var autoRotateOutside = false
    @AppStorage(SettingsKey.portraitGameOffset) private var offset = 0.0
    @AppStorage(SettingsKey.silentModeAudio) private var silentModeAudio = true
    @AppStorage(SettingsKey.keepScreenAwake) private var keepScreenAwake = true
    @AppStorage(SettingsKey.desktopMode) private var desktopMode = true
    @AppStorage(SettingsKey.pixelatedScaling) private var pixelatedScaling = false
    @AppStorage(SettingsKey.nwMode) private var nwMode = true
    @AppStorage(SettingsKey.screenScaling) private var screenScaling = "fit"

    @State private var message: String?

    var body: some View {
        NexForm {
            PowerSettingsSection()
            HUDSettingsSection()
            Section {
                Toggle(isOn: $autoRotateGames) {
                    SettingLabel("Auto-rotate In Games", "Let games rotate freely with your device. Turn this off to lock games to one orientation.")
                }
                VStack(alignment: .leading, spacing: 6) {
                    SettingLabel("Game Orientation", "New RPG Maker games open locked in this orientation. Landscape allows both sides.")
                    Picker("Game Orientation", selection: $orientation) {
                        Text("Landscape").tag("landscape")
                        Text("Portrait").tag("portrait")
                        Text("Auto").tag("auto")
                    }
                    .pickerStyle(.segmented)
                }
                Button("Apply to All RPG Maker Games") { applyOrientationToAll() }
                Toggle(isOn: $autoRotateOutside) {
                    SettingLabel("Auto-rotate Outside Games", UIDevice.current.userInterfaceIdiom == .pad
                                 ? "Always on for iPad: the library and settings turn with the iPad."
                                 : "Let the library and settings follow how you hold your phone.")
                }
                .disabled(UIDevice.current.userInterfaceIdiom == .pad)
                .onChange(of: autoRotateOutside) { _, _ in OrientationManager.unlock() }
                VStack(alignment: .leading, spacing: 6) {
                    SettingLabel("Screen Scaling", (ScreenScaling(rawValue: screenScaling) ?? .fit).detail + " Each game can change it live in the Game Panel (Display > Screen Size).")
                    Picker("Screen Scaling", selection: $screenScaling) {
                        ForEach(ScreenScaling.allCases) { mode in Label(mode.title, systemImage: mode.symbol).tag(mode.rawValue) }
                    }
                    .pickerStyle(.menu)
                }
                ValueSlider(title: "Portrait Game Position", value: $offset, range: 0...0.3) { value in
                    value < 0.005 ? "Centered" : "−\(Int((value * 100).rounded()))%"
                }
            } header: {
                SettingsHeader(title: "Gameplay", symbol: "bolt.fill", color: .orange)
            } footer: {
                Text("Portrait Game Position moves the game up by this much of the screen in portrait, so the on-screen controls cover less of it. Changes apply the next time a game starts.")
            }

            AudioSettingsSection()

            Section {
                Toggle("Keep Screen Awake While Playing", isOn: $keepScreenAwake)
                Toggle("Desktop Mode (RPG Maker)", isOn: $desktopMode)
                Toggle("Sharp Pixels (RPG Maker)", isOn: $pixelatedScaling)
                Toggle("NW.js Mode: Saves as Files", isOn: $nwMode)
            } header: {
                SettingsHeader(title: "Performance", symbol: "speedometer", color: .red)
            } footer: {
                Text("Desktop mode lets MV and MZ run as on a PC (normal audio, full update rate, full height). NW.js mode keeps saves as files in the game's save folder, so they can be backed up, exported and rescued. Each game can override these in its Options.")
            }
        }
        .alert("Orientation", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private func applyOrientationToAll() {
        let mode = OrientationMode(rawValue: orientation) ?? .landscape
        var count = 0
        for game in store.games where game.engine.isRPGMaker || game.engine.isRuby {
            store.mutate(game.id) { $0.orientation = mode }
            count += 1
        }
        message = count == 0 ? "No RPG Maker games yet." : "\(count) game(s) now open in \(mode.title.lowercased())."
    }
}

// MARK: - Translation

struct TranslationGlobalSettings: View {
    @AppStorage(SettingsKey.translationEnabled) private var translation = false
    @AppStorage(SettingsKey.machineTranslation) private var machine = false
    @AppStorage(SettingsKey.cheatEnglish) private var cheatEnglish = false

    var body: some View {
        NexForm {
            Section {
                Toggle(isOn: $machine) {
                    SettingLabel("English on This \(UIDevice.current.model)", "RPG Maker MV and MZ games in Japanese, Chinese, Korean or Russian are shown in English, with Apple's on-device translation. Each game can turn it on or off in Options > Translation.")
                }
                Toggle(isOn: $cheatEnglish) {
                    SettingLabel("English Names in the Cheat Engine", "Item, switch, variable, skill and map names are shown in English.")
                }
                Toggle(isOn: $translation) {
                    SettingLabel("MTool Dictionaries", "Use a TranslateFile.json from the game folder or imported in the game's Translation page.")
                }
            } header: {
                SettingsHeader(title: "Translation", symbol: "character.bubble.fill", color: .teal)
            } footer: {
                Text("iOS downloads a language once (it asks first); after that translation works offline and nothing is sent anywhere. A dictionary wins over machine translation. Each game can override these. Changes apply the next time a game starts.")
            }
        }
    }
}

// MARK: - Privacy

struct PrivacySettings: View {
    @EnvironmentObject private var privacy: PrivacyLock
    @EnvironmentObject private var collections: CollectionStore
    @AppStorage(SettingsKey.spotlightGames) private var spotlight = false

    var body: some View {
        NexForm {
            Section {
                LabeledContent("Hidden Games", value: "\(privacy.hiddenGames.count)")
                Button {
                    if privacy.isUnlocked {
                        privacy.lock()
                    } else {
                        Task { await privacy.unlock() }
                    }
                } label: {
                    Label(privacy.isUnlocked ? "Lock Hidden Games Now" : "Show Hidden Games…",
                          systemImage: privacy.isUnlocked ? "lock.fill" : "faceid")
                }
                Button("Unhide All Games", role: .destructive) {
                    let ids = privacy.hiddenGames
                    for id in ids { privacy.setHidden(id, false) }
                }
                .disabled(privacy.hiddenGames.isEmpty || !privacy.isUnlocked)
            } header: {
                SettingsHeader(title: "Privacy Lock", symbol: "lock.fill", color: .green)
            } footer: {
                Text("Hide a game from its long-press menu in the library, and a collection from Collections. Hidden games and collections stay completely hidden in your library until you unlock with Face ID, Touch ID or your passcode. They lock again when NexPlay goes to the background.")
            }
            Section {
                Toggle(isOn: $spotlight) {
                    SettingLabel("Games in iOS Search", "Find and open games from the Home Screen's search. Hidden games are never included.")
                }
                .onChange(of: spotlight) { _, _ in
                    SpotlightIndex.update(LibraryStore.current?.games ?? [], hidden: privacy.hiddenGames.union(collections.hiddenGameIDs))
                }
            } header: {
                SettingsHeader(title: "Search", symbol: "magnifyingglass", color: .blue)
            }
        }
    }
}

// MARK: - Import & Backup

struct BackupSettings: View {
    @EnvironmentObject private var store: LibraryStore
    @AppStorage(SettingsKey.autoBackup) private var autoBackup = true
    @AppStorage(SettingsKey.backupRetention) private var retention = 10

    @State private var shareURL: URL?
    @State private var message: String?

    var body: some View {
        NexForm {
            Section {
                Toggle(isOn: $autoBackup) {
                    SettingLabel("Auto Backup Saves", "Back up save files when you stop playing and when NexPlay goes to the background.")
                }
                Picker("Keep", selection: $retention) {
                    Text("Less (last 5)").tag(5)
                    Text("Standard (last 10)").tag(10)
                    Text("More (last 20)").tag(20)
                }
                Button("Back Up All Now") { backUpNow() }
                Button("Export All Saves (ZIP)…") { exportAll() }
            } header: {
                SettingsHeader(title: "Import & Backup", symbol: "externaldrive.fill", color: .purple)
            } footer: {
                Text("Backups cover save files (NW.js mode) and are only made when saves changed. Restore one on the game's page under Saves. NexPlay imports ZIP, 7z and RAR archives, game folders and HTML files; opening a saves ZIP from the Files app offers to restore it.")
            }
            TransferSection()
            SyncSettingsSection()
        }
        .sheet(item: Binding(
            get: { shareURL.map { ShareItem(url: $0) } },
            set: { if $0 == nil { shareURL = nil } }
        )) { item in ActivityView(items: [item.url]) }
        .alert("Backups", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private func backUpNow() {
        let games = store.games
        Task {
            let count = await Task.detached { AutoBackup.runAll(games, force: true) }.value
            message = count == 0 ? "No save files to back up." : "Backed up \(count) game(s)."
        }
    }

    private func exportAll() {
        let games = store.games
        Task {
            do {
                shareURL = try await Task.detached { try AutoBackup.exportAll(games) }.value
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

// MARK: - Advanced

struct AdvancedSettings: View {
    @State private var showTour = false

    var body: some View {
        NexForm {
            Section {
                NavigationLink { EnginesSettingsView().nexSettingsPage() } label: { Label("Engines & Runtimes", systemImage: "cpu") }
                NavigationLink { StorageView().nexSettingsPage() } label: { Label("Storage", systemImage: "internaldrive") }
                NavigationLink { WhatsNewView(standalone: false).nexSettingsPage() } label: { Label("What's New", systemImage: "sparkles") }
                Button { showTour = true } label: { Label("Welcome Tour", systemImage: "hand.wave.fill") }
                NavigationLink { AppLogView().nexSettingsPage() } label: { Label("App Log", systemImage: "doc.text") }
                NavigationLink { CreditsView().nexSettingsPage() } label: { Label("Credits", systemImage: "heart") }
            } header: {
                SettingsHeader(title: "Advanced", symbol: "wrench.and.screwdriver.fill", color: .gray)
            } footer: {
                Text("The app log lists imports, backups and crash notes. Each game also has its own Game Log in the game menu.")
            }
        }
        .fullScreenCover(isPresented: $showTour) { OnboardingView() }
    }
}

struct CreditsView: View {
    var body: some View {
        NexList {
            Section("Adapted code") {
                Text("Empo, Copyright (C) 2026 Mateo M., https://github.com/mateo-m/empo-app, and mvmz-apple-mobile, https://github.com/mateo-m/mvmz-apple-mobile (GPL-3.0-only with additional terms): RPG Maker runtime (speed, pause, focus), NW.js shim, game file server, archive extraction with the system libarchive, save rescue and displaced-copy handling, controls model and touch handling ideas, controller bindings, backup retention and import pipeline invariants.")
                Text("Includes work from BCD by thebcd69 (https://github.com/thebcd69/bcd-games)")
                Text("NexPlay 8 (BCD merged into NexPlay): BCD's in-game menu, game page, HUD, touch layer and editor, settings sections, readiness check and design system ideas, drawn with NexPlay's own views. Helper memory: BCD's MadeiraMemoryHost extension, from Madeira's swap tier by Will Faust (https://github.com/willfaust/Madeira, GPL-3.0-or-later), built as NexPlayMemoryHost.")
                Text("BCD (GPL-3.0 with the BCD additional terms and the Madeira Converter Exception) is a fork of Madeira by Will Faust, https://github.com/willfaust/Madeira (GPL-3.0-or-later): entitlement, signing and device checks (Diagnostics), entitlements set; built-in JIT: the helper extension and how it is started, the pairing-file store, the JIT script (madeira-jit.js), the BRK #0xf00d calls and the JIT test page (portions copyright 2026 SirDank, from Madeira).")
                Text("Windows games: BCD's app code (sessions, Wine/FEX/DXMT glue, JIT memory pool, input, game settings and the rest; its store code is compiled but not shown), from https://github.com/thebcd69/bcd-games at v0.1.721, compiled into NexPlay (NexPlay/Windows/BCD, GPL headers kept, NexPlay's changes listed in NEXPLAY-CHANGES.md there). Wine (LGPL-2.1+), FEX-Emu (MIT), DXMT (zlib), MoltenVK (Apache-2.0) and the other engine parts are built by NexPlay's tools/windows from BCD's sources; their licence files ship inside the app with the engine. Since v0.1.721 BCD includes parts of Porthole by the Porthole authors (https://github.com/tylerkaska112/Porthole, GPL-3.0-or-later with the Madeira Converter Exception: floating sticks, automatic pad layouts, drive speed test, scheduler hints, Lossless Scaling glue), the lsfg-vk 1.0.0 shader list (MIT) and the Japanese locale from Madeira pull request #567 by nekodesusan-prog, with the Noto Sans JP font (SIL OFL 1.1).")
                Text("Screen rate for 40 fps games and the zip name code page rule: after Empo's ScreenRate.m (#316) and ArchiveExtractor (#311).")
            }
            Section("Libraries") {
                Text("StikJIT, https://github.com/StikDebug/StikJIT (MPL-2.0), based on StikDebug: built-in JIT (debugger attach over LocalDevVPN, Developer Disk Image). It bundles idevice, Copyright (c) Jackson Coxson, https://github.com/jkcoxson/idevice (MIT).")
                Text("EasyRPG Player, https://easyrpg.org (GPL-3.0), with liblcf (MIT): runs RPG Maker 2000/2003 games natively. Its libretro core comes from the libretro buildbot (https://buildbot.libretro.com); NexPlay's frontend follows the libretro API (libretro.h, MIT, The RetroArch team).")
                Text("ZIPFoundation, Copyright (c) 2017-2026 Thomas Zoechling, https://github.com/weichsel/ZIPFoundation (MIT).")
                Text("libarchive (part of iOS), https://www.libarchive.org (BSD-2-Clause): 7z, RAR and TAR import.")
                Text("libmspack, Copyright (C) 2003-2023 Stuart Caie, https://www.cabextract.org.uk/libmspack (LGPL-2.1): games packed into one .exe by RPG Maker.")
                Text("Godot Engine web runtimes (official export templates), Copyright (c) 2014-present Godot Engine contributors, https://godotengine.org/license (MIT): run desktop Godot games.")
                Text("Ren'Py and RenPyWeb, Copyright 2004-present Tom Rothamel and contributors, https://www.renpy.org (MIT; RenPyWeb by Sylvain Beucler and Teyut): the web runtimes and engine files that run Ren'Py games. The .rpa reader follows renpy/loader.py.")
                Text("Ruffle, Copyright (c) the Ruffle LLC contributors, https://ruffle.rs (MIT or Apache-2.0): runs Flash games.")
                Text("Twine story formats for Twine archives: SugarCube, Copyright (c) Thomas Michael Edwards (BSD-2-Clause); Harlowe, Copyright (c) Leon Arnott (zlib); Snowman and Chapbook, Copyright (c) Chris Klimas (MIT).")
                Text("Departure Mono, Copyright 2022–2024 Helena Zhang, https://departuremono.com (SIL Open Font License 1.1): the pixel font.")
            }
            Section("RPG Maker XP/VX/Ace core (only in builds with the mkxp core)") {
                Text("mkxp-z, https://github.com/mkxp-z/mkxp-z (GPLv2 or later), built for iOS by mkxp-z-apple-mobile, https://github.com/mateo-m/mkxp-z-apple-mobile (GPL), with Ruby (Ruby license / BSD-2-Clause), SDL (zlib), ANGLE (BSD-3-Clause), FluidSynth (LGPL-2.1) and the other libraries its licenses.json lists. Core contract and build scripts from Empo (GPL-3.0-only with additional terms).")
            }
            Section("Ideas only (no code)") {
                Text("RPGPlayer, ArkRPG, JoiPlay, Runa, QuestPlay, RPGEmu: feature ideas such as the control bar, settings layout, background themes, collections, plugin manager, cheats, storage manager, MTool translation files and encoding repair; the game page, save profiles, media browser, mods page and the touch-control edit mode follow RPGPlayer's screenshots.")
            }
        }
        .font(.footnote)
        .navigationTitle("Credits")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Shows the app log (imports, backups, crash notes) with a share button.
struct AppLogView: View {
    @State private var text = ""

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "Nothing logged yet." : text)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("App Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                ShareLink(item: text) { Image(systemName: "square.and.arrow.up") }
                    .accessibilityLabel("Share log")
            }
        }
        .onAppear { text = AppLog.shared.text }
    }
}
