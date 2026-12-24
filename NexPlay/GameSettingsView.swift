import SwiftUI
import UniformTypeIdentifiers

// Game settings, saves and gallery pages opened from the game page. Section ideas from RPGPlayer screenshots
// (touch controls, gamepad, controller mapping, screen scaling, collection, colour, status, notes, cover);
// NexPlay's own code.

// MARK: - Game settings

struct GameSettingsView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var collections: CollectionStore
    @EnvironmentObject private var privacy: PrivacyLock
    @Environment(\.dismiss) private var dismiss

    let gameID: UUID
    /// Called after the game was deleted, so the game page closes too.
    let onDeleted: () -> Void
    /// 7.9.0: shown as a tab of the game page (no Done button).
    var embedded = false

    @State private var cover: UIImage?
    @State private var pickingPhoto = false
    @State private var pickingFromGame = false
    @State private var showControllerMap = false
    @State private var showExtras = false
    @State private var showPlugins = false
    @State private var showTranslation = false
    @State private var confirmDelete = false
    @State private var confirmWipe = false
    @State private var message: String?
    /// 8.19.0: the game folder's programs, read once (the Form redraws on every keystroke in the name field).
    @State private var windowsPrograms: [String]?
    /// 9.1.0: Starts With sheet.
    @State private var choosingStartFile = false

    private var game: Game? { store.game(id: gameID) }

    private func binding<T>(_ keyPath: WritableKeyPath<Game, T>, default fallback: T) -> Binding<T> {
        Binding(
            get: { game?[keyPath: keyPath] ?? fallback },
            set: { value in store.mutate(gameID) { $0[keyPath: keyPath] = value } }
        )
    }

    private func textBinding(_ keyPath: WritableKeyPath<Game, String?>) -> Binding<String> {
        Binding(
            get: { game?[keyPath: keyPath] ?? "" },
            set: { value in store.mutate(gameID) { $0[keyPath: keyPath] = value.isEmpty ? nil : value } }
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if let game { form(game) } else { Color.clear }
            }
            .scrollContentBackground(.hidden)
            .background(AppBackground().ignoresSafeArea())
            .navigationTitle("Game Settings")
            .navigationBarTitleDisplayMode(.inline)
            // 8.10.4: inside the full-screen game page the page's own header shows the title and the close button.
            .toolbar(embedded ? .hidden : .automatic, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if !embedded { SheetCloseButton { dismiss() } }
                }
            }
        }
        .task { await loadCover() }
        .sheet(isPresented: $pickingPhoto) {
            PhotoPicker { image in
                pickingPhoto = false
                if let image, let game { CoverStore.setCover(image, for: game); Task { await loadCover() } }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $pickingFromGame) {
            if let game {
                GameFolderCoverPicker(game: game) { Task { await loadCover() } }
            }
        }
        .sheet(isPresented: $choosingStartFile) {
            if let game {
                StartFilePicker(game: game) { choice in
                    let folder = Paths.folder(for: game)
                    store.mutate(gameID) { StartFile.apply(choice, to: &$0, folder: folder) }
                    WindowsGameFiles.forget(game)
                    AppLog.log("start file: \(game.name) now starts with \(choice.path)")
                }
            }
        }
        .sheet(isPresented: $showPlugins) {
            if let game { PluginListView(game: game) }
        }
        .sheet(isPresented: $showTranslation) {
            if let game { TranslationSettingsView(game: game) }
        }
        .sheet(isPresented: $showExtras) {
            ExtrasView(gameName: game?.name ?? "", extras: ExtrasStore.load(gameID)) { extras in
                ExtrasStore.save(extras, for: gameID)
            }
        }
        .sheet(isPresented: $showControllerMap) {
            if let game { ControllerMapView(gameID: game.id, gameName: game.name) }
        }
        .alert("Game Settings", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private func form(_ game: Game) -> some View {
        // 8.4.0: sections by what the game's runtime can do (RuntimeCapabilities), not by engine checks here.
        let caps = GameRuntimes.capabilities(for: game)
        return NexForm {
            detailsSection(game)
            startsWithSection(game)
            coverSection(game)
            progressSection(game)
            organizationSection(game)
            controlsSection(game, caps)
            RunOptionsSection(game: game)
            screenSection(game, caps)
            if caps.rpgMakerOptions { engineSection(game) }
            if caps.engineRuntimes { runtimeSection(game) }
            if GameRuntimes.choices(for: game).count > 1 { runsOnSection(game) }
            if caps.pcSetup { windowsSection(game) }
            notesSection
            dangerSection(game)
        }
        .confirmationDialog("Delete \(game.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Game", role: .destructive) { delete(game) }
        } message: {
            Text("The game, its layout, cover, gallery and backups are removed. Its save files are kept in Rescued Saves.")
        }
        .confirmationDialog("Delete browser data for \(game.name)?", isPresented: $confirmWipe, titleVisibility: .visible) {
            Button("Delete Browser Data", role: .destructive) {
                Task { await DataStores.wipe(for: game) }
            }
        } message: {
            Text("This removes the game's web storage (browser-mode saves). Save files are not touched. This can't be undone.")
        }
    }

    // MARK: Sections

    private func detailsSection(_ game: Game) -> some View {
        Section {
            TextField("Name", text: binding(\.name, default: ""))
                .font(.headline)
            TextField("Developer", text: textBinding(\.developer))
            TextField("Version", text: textBinding(\.version))
            LabeledContent("Game Type", value: game.engine.title)
        } header: {
            SettingsHeader(title: "Game Details", symbol: "info.circle.fill", color: .blue)
        }
    }

    /// 9.1.0: which file the game starts with (.exe, page, .swf, .pck), for every game.
    private func startsWithSection(_ game: Game) -> some View {
        let current = StartFile.current(for: game)
        let kind = StartFileKind.of(current)
        return Section {
            Button { choosingStartFile = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: kind?.symbol ?? "doc")
                        .foregroundStyle(NexColor.accent)
                        .frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text((current as NSString).lastPathComponent)
                            .font(.headline)
                            .foregroundStyle(NexColor.text)
                            .lineLimit(1)
                        Text(kind?.runsOn ?? game.engine.badge)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text("Change").font(.subheadline.weight(.semibold)).foregroundStyle(NexColor.accent)
                }
            }
        } header: {
            SettingsHeader(title: "Starts With", symbol: "play.rectangle.fill", color: .green)
        } footer: {
            Text("The file NexPlay opens for this game: a Windows .exe, a web page, a Flash .swf or a Godot .pck. Change it if import guessed wrong.")
        }
    }

    private func coverSection(_ game: Game) -> some View {
        Section {
            HStack(spacing: 14) {
                Group {
                    if let cover {
                        Image(uiImage: cover).resizable().interpolation(.none).scaledToFill()
                    } else {
                        CoverView(game: game)
                    }
                }
                .frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Cover Image").font(.headline)
                    Text(CoverStore.hasCustomCover(game) ? "Custom" : "Default")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Button {
                ImportPicker.pickCopy(types: [.image]) { urls in if let url = urls.first { setCover(fromFile: url) } }
            } label: { Label("From Files", systemImage: "folder.fill.badge.plus") }
            Button { pickingPhoto = true } label: { Label("From Photos", systemImage: "photo.on.rectangle") }
            Button { pickingFromGame = true } label: { Label("Browse Game Folder", systemImage: "shippingbox.fill") }
            if CoverStore.hasCustomCover(game) {
                Button(role: .destructive) {
                    CoverStore.resetCover(for: game)
                    Task { await loadCover() }
                } label: { Label("Use Default Cover", systemImage: "arrow.uturn.backward") }
            }
        } header: {
            SettingsHeader(title: "Cover", symbol: "photo.fill", color: .pink)
        } footer: {
            Text("Browse Game Folder shows the pictures inside this game (the Files app can't see NexPlay's game folders). From Files and From Photos pick an image from elsewhere.")
        }
    }

    private func progressSection(_ game: Game) -> some View {
        Section {
            Picker(selection: Binding(
                get: { game.playStatus },
                set: { value in store.mutate(gameID) { $0.setStatus(value) } }
            )) {
                ForEach(GameStatus.allCases) { status in
                    Label(status.title, systemImage: status.symbol).tag(status)
                }
            } label: {
                Label("Status", systemImage: "flag.fill")
            }
            Toggle(isOn: binding(\.isFavorite, default: false)) { Label("Favorite", systemImage: "heart.fill") }
            LabeledContent("Play Time", value: formatDuration(game.playSeconds))
            LabeledContent("Times Played", value: "\(game.playCount)")
            LabeledContent("Added", value: game.addedAt.formatted(date: .abbreviated, time: .omitted))
        } header: {
            SettingsHeader(title: "Progress", symbol: "chart.bar.fill", color: .green)
        }
    }

    private func organizationSection(_ game: Game) -> some View {
        Section {
            ForEach(collections.collections.filter { !$0.isSmart }) { collection in
                Toggle(collection.name, isOn: Binding(
                    get: { collection.gameIDs.contains(gameID) },
                    set: { _ in collections.toggle(gameID, in: collection.id) }
                ))
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Custom Color")
                colorRow(game)
            }
            .padding(.vertical, 4)
            Toggle(isOn: Binding(get: { privacy.isHidden(gameID) }, set: { privacy.setHidden(gameID, $0) })) {
                Label("Hidden (Face ID)", systemImage: "eye.slash.fill")
            }
        } header: {
            SettingsHeader(title: "Organization", symbol: "folder.fill", color: .indigo)
        } footer: {
            if collections.collections.isEmpty {
                Text("Make collections from the library's menu to sort games into folders.")
            }
        }
    }

    private func colorRow(_ game: Game) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                colorDot(nil, selected: game.colorTag == nil)
                ForEach(GameColor.allCases) { tag in
                    colorDot(tag, selected: game.colorTag == tag.rawValue)
                }
            }
            .padding(4)
        }
    }

    private func colorDot(_ tag: GameColor?, selected: Bool) -> some View {
        Button {
            store.mutate(gameID) { $0.colorTag = tag?.rawValue }
        } label: {
            ZStack {
                if let tag {
                    Circle().fill(tag.color)
                } else {
                    Circle().strokeBorder(Color.secondary, lineWidth: 2)
                    Image(systemName: "slash.circle").foregroundStyle(.secondary)
                }
                if selected {
                    Circle().strokeBorder(Color.white, lineWidth: 3).padding(-4)
                }
            }
            .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tag?.rawValue.capitalized ?? "No color")
    }

    /// 7.3.0: Direct Touch is stored as nil.
    private var mouseBinding: Binding<MouseMode> {
        let stored = binding(\.mouseMode, default: nil)
        return Binding(
            get: { stored.wrappedValue ?? .direct },
            set: { stored.wrappedValue = $0 == .direct ? nil : $0 }
        )
    }

    /// 8.2.0: Automatic is stored as nil.
    private var controlsStyleBinding: Binding<String> {
        Binding(
            get: { game?.controlsStyle?.rawValue ?? "auto" },
            set: { value in store.mutate(gameID) { $0.controlsStyle = ControlsStyle(rawValue: value) } }
        )
    }

    private func controlsSection(_ game: Game, _ caps: RuntimeCapabilities) -> some View {
        Section {
            Picker(selection: controlsStyleBinding) {
                Text("Automatic (\(ControlsStyle.automatic(for: game).title))").tag("auto")
                ForEach(ControlsStyle.allCases) { style in
                    Text(style.title).tag(style.rawValue)
                }
            } label: { Label("Controls Style", systemImage: "hand.tap.fill") }
            Toggle(isOn: binding(\.gamepad, default: true)) { Label("On-Screen Controls", systemImage: "gamecontroller.fill") }
            Button { showControllerMap = true } label: { Label("Controller Mapping", systemImage: "gamecontroller") }
            if !ControlsStyle.isWindows(game) {
                Button { showExtras = true } label: { Label("Extras", systemImage: "sparkles") }
            }
            if caps.webOptions {
                Picker(selection: mouseBinding) {
                    ForEach(MouseMode.allCases) { mode in Text(mode.title).tag(mode) }
                } label: { Label("Mouse", systemImage: "computermouse.fill") }
            }
            Button {
                LayoutStore.reset(gameID)
                message = "This game uses the default touch layout again."
            } label: { Label("Use Default Touch Layout", systemImage: "arrow.counterclockwise") }
            .disabled(!LayoutStore.hasGameLayout(gameID))
        } header: {
            SettingsHeader(title: "Controls", symbol: "dpad.fill", color: .purple)
        } footer: {
            Text("\((game.controlsStyle ?? ControlsStyle.automatic(for: game)).detail) \(ControlsStyle.automaticNote(for: game)) To move, resize or add buttons, open the game, tap your game's bubble and then the pencil, or use Edit Touch Controls in the Game Panel.")
        }
    }

    private func screenSection(_ game: Game, _ caps: RuntimeCapabilities) -> some View {
        Section {
            Picker(selection: binding(\.orientation, default: OrientationMode.auto)) {
                ForEach(OrientationMode.allCases) { mode in Text(mode.title).tag(mode) }
            } label: { Label("Orientation", systemImage: "rotate.right.fill") }
            if caps.rpgMakerOptions {
                Picker(selection: Binding(
                    get: { game.screenScaling ?? "global" },
                    set: { value in store.mutate(gameID) { $0.screenScaling = value == "global" ? nil : value } }
                )) {
                    Text("Use Global (\(ScreenScaling.global.title))").tag("global")
                    ForEach(ScreenScaling.allCases) { mode in
                        Label(mode.title, systemImage: mode.symbol).tag(mode.rawValue)
                    }
                } label: { Label("Screen Scaling", systemImage: "aspectratio.fill") }
                Stepper(value: Binding(
                    get: { game.fastForwardSpeed ?? 2 },
                    set: { value in store.mutate(gameID) { $0.fastForwardSpeed = value } }
                ), in: 2...9) {
                    Label("Fast Forward: \(game.fastForwardSpeed ?? 2)×", systemImage: "forward.fill")
                }
            }
            Toggle(isOn: Binding(
                get: { game.statsOverlay ?? false },
                set: { value in store.mutate(gameID) { $0.statsOverlay = value } }
            )) { Label(caps.webOptions ? "FPS Overlay" : "Performance HUD", systemImage: "speedometer") }
            if caps.webOptions {
                Toggle(isOn: binding(\.blockNetwork, default: false)) { Label("Block Internet", systemImage: "wifi.slash") }
            }
        } header: {
            SettingsHeader(title: "Screen & Play", symbol: "display", color: .orange)
        } footer: {
            Text("Screen Scaling: Fit keeps black bars, Fill crops the edges to cover the screen, Stretch fills it and changes the shape. Applies on next launch.")
        }
    }

    private func engineSection(_ game: Game) -> some View {
        Section {
            Toggle(isOn: Binding(
                get: { game.usesNWMode },
                set: { value in store.mutate(gameID) { $0.nwMode = value } }
            )) { Label("NW.js Mode (Saves as Files)", systemImage: "doc.fill") }
            if game.nwMode != nil {
                Button("Use the App Setting") { store.mutate(gameID) { $0.nwMode = nil } }
            }
            Button { showPlugins = true } label: { Label("Plugin Manager", systemImage: "puzzlepiece.fill") }
            Button { showTranslation = true } label: { Label("Translation", systemImage: "character.bubble") }
        } header: {
            SettingsHeader(title: "Engine", symbol: "cpu.fill", color: .teal)
        } footer: {
            Text("In NW.js mode the game runs as on a PC and keeps its saves as files in save/. The first start in this mode copies old browser saves into files; the old data is kept.")
        }
    }

    private func runtimeSection(_ game: Game) -> some View {
        let auto = EngineRuntimes.automatic(for: game)
        let choices = EngineRuntimes.choices(for: game)
        let engine = EngineRuntimes.engineName(game.engine)
        return Section {
            if let made = auto.made {
                LabeledContent("Made With", value: "\(engine) \(made)")
            }
            Picker(selection: Binding(
                get: { game.runtimeVersion ?? "auto" },
                set: { value in store.mutate(gameID) { $0.runtimeVersion = value == "auto" ? nil : value } }
            )) {
                Text("Automatic" + (auto.runtime.map { " (\($0))" } ?? "")).tag("auto")
                ForEach(choices, id: \.self) { version in
                    Text("\(engine) \(version)").tag(version)
                }
            } label: { Label("Runtime", systemImage: "cpu") }
            .disabled(choices.isEmpty)
        } header: {
            SettingsHeader(title: "Engine", symbol: "cpu.fill", color: .teal)
        } footer: {
            Text(choices.isEmpty
                 ? "This build has no \(engine) runtime for this game."
                 : "If the game doesn't start, try another runtime. Automatic picks the closest one to the version the game was made with. Applies on the next start.")
        }
    }

    /// 7.1.0: Automatic, the engine's native runtime, or Windows.
    private func runsOnSection(_ game: Game) -> some View {
        let choices = GameRuntimes.choices(for: game)
        let remembered = game.lastGoodRuntime.map { " (last: \($0.title))" } ?? ""
        return Section {
            Picker(selection: Binding(
                get: { game.runtime?.rawValue ?? "auto" },
                set: { value in store.mutate(gameID) { $0.runtime = RuntimeKind(rawValue: value) } }
            )) {
                Text("Automatic" + remembered).tag("auto")
                ForEach(choices) { kind in
                    Text(kind.title).tag(kind.rawValue)
                }
            } label: { Label("Runs On", systemImage: "arrow.triangle.branch") }
        } header: {
            SettingsHeader(title: "Runtime", symbol: "arrow.triangle.branch", color: .indigo)
        } footer: {
            Text("Automatic uses the runtime the game last ran well on, else its native one, and Windows when the native one isn't in this build. Pick Windows if the game doesn't work natively.")
        }
    }

    /// 7.0.0: which program a Windows game starts.
    private func windowsSection(_ game: Game) -> some View {
        let programs = windowsPrograms ?? []
        let current = WindowsGameFiles.program(for: game) ?? ""
        let folder = Paths.folder(for: game)
        return Section {
            Picker(selection: Binding(
                get: { current },
                set: { value in
                    store.mutate(gameID) { game in
                        game.exePath = value.isEmpty ? nil : value
                        // The outlook belongs to the program: read it again for the new one.
                        if !value.isEmpty { game.windowsInfo = WindowsPE.inspect(program: value, in: folder) }
                    }
                }
            )) {
                if !programs.contains(current) { Text(current.isEmpty ? "None" : current).tag(current) }
                ForEach(programs, id: \.self) { program in
                    Text(program).tag(program)
                }
            } label: { Label("Program", systemImage: "app.badge") }
            if let info = game.windowsInfo {
                LabeledContent("Outlook", value: info.summary(played: game.playSeconds))
            }
            // 12.2.0: the same choice as the Full Screen button in the game's ⋯ menu.
            Picker(selection: Binding(
                get: { game.windowsFullScreen.map { $0 ? "full" : "window" } ?? "auto" },
                set: { value in store.mutate(gameID) { $0.windowsFullScreen = value == "auto" ? nil : value == "full" } }
            )) {
                Text("Automatic").tag("auto")
                Text("Full Screen").tag("full")
                Text("Window").tag("window")
            } label: { Label("Starts In", systemImage: "arrow.up.left.and.arrow.down.right") }
        } header: {
            SettingsHeader(title: "Windows", symbol: "pc", color: .blue)
                .task {
                    guard windowsPrograms == nil else { return }
                    windowsPrograms = await Task.detached(priority: .userInitiated) {
                        WindowsGameFiles.allExecutables(in: folder)
                    }.value
                }
        } footer: {
            Text("The .exe the game starts with. Runs on the Windows engine with JIT on. Its engine settings (resolution, controls, FPS) are in the in-game menu while it runs.")
        }
    }

    private var notesSection: some View {
        Section {
            TextEditor(text: textBinding(\.notes))
                .frame(minHeight: 110)
        } header: {
            SettingsHeader(title: "Notes", symbol: "note.text", color: .yellow)
        }
    }

    private func dangerSection(_ game: Game) -> some View {
        Section {
            Button(role: .destructive) { confirmWipe = true } label: { Label("Delete Browser Data", systemImage: "globe") }
            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Game", systemImage: "trash.fill") }
        } footer: {
            Text("Deleting a game moves its save files to Rescued Saves; importing the same game again offers to put them back. Browser data (saves of games not in NW.js mode) is deleted with the game.")
        }
    }

    // MARK: Actions

    private func loadCover() async {
        guard let game else { return }
        CoverCache.forget(game)
        cover = await CoverCache.load(for: game)
    }

    private func setCover(fromFile url: URL) {
        guard let game else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else {
            message = "That file isn't an image NexPlay can read."
            return
        }
        CoverStore.setCover(image, for: game)
        Task { await loadCover() }
    }

    /// 8.14.0: the game page closes first and the game is removed once it is gone, so no screen is still showing
    /// (or saving into) a game whose files are being deleted.
    private func delete(_ game: Game) {
        let target = game
        let store = self.store
        let collections = self.collections
        let privacy = self.privacy
        onDeleted()
        if !embedded { dismiss() }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            // A hidden game leaves nothing in the play journal.
            if privacy.isHidden(target.id) || collections.hiddenGameIDs.contains(target.id) { PlayJournal.shared.forget(target.id) }
            await store.delete(target)
            MacroStore.delete(target.id)
            collections.forget(target.id)
            privacy.setHidden(target.id, false)
            LayoutStore.delete(for: target.id)
            ExtrasStore.delete(target.id)
        }
    }
}

/// A square thumbnail of an image file, decoded off the main thread.
struct Thumbnail: View {
    let url: URL
    var aspect: CGFloat = 1
    @State private var image: UIImage?

    var body: some View {
        Color.white.opacity(0.06)
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().interpolation(.none).scaledToFill()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .task(id: url) {
                let path = url.path
                image = await Task.detached(priority: .utility) { () -> UIImage? in
                    guard let full = UIImage(contentsOfFile: path) else { return nil }
                    return full.preparingThumbnail(of: CGSize(width: 240, height: 240)) ?? full
                }.value
            }
    }
}

