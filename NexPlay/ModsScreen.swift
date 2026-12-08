import SwiftUI
import UniformTypeIdentifiers

// 10.2.0: the Mods screen (game page › Mods, Game Panel › Tools › Mods, Global Mods): load order with drag to
// reorder, what each mod does (replaces, adds, merges, converts, plugins, scripts, saves), which mod wins where two
// change the same file, readme, rename, update by adding a newer copy, Use Saves. The work is done by ModPlan.

struct ModsView: View {
    @Environment(\.dismiss) private var dismiss
    /// nil shows the global mods.
    let game: Game?
    /// 7.9.0: shown as a tab of the game page (no Close button).
    var embedded = false
    /// 10.2.0: opened from inside the game: the button that restarts it with the changes.
    var applyNow: (() -> Void)? = nil

    @State private var mods: [ModEntry] = []
    @State private var reports: [String: ModReport] = [:]
    @State private var useGlobal = true
    @State private var showGlobal = false
    @State private var message: String?
    @State private var pendingDelete: ModEntry?
    @State private var pendingSaves: ModEntry?
    @State private var reordering = false
    @State private var changed = false
    @State private var busy = false

    private var title: String { game == nil ? "Global Mods" : "Mods" }

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground().ignoresSafeArea()
                NexList {
                    if game != nil, applyNow != nil, changed {
                        Section {
                            Button {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { applyNow?() }
                            } label: {
                                Label("Restart Game to Apply", systemImage: "arrow.clockwise")
                                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                            }
                        } footer: {
                            Text("Mods are read when the game starts. Save first if you are in the middle of something.")
                        }
                    }
                    if let game { settingsSection(game) }
                    if mods.isEmpty {
                        Section { emptyState }
                    } else {
                        orderSection
                        conflictSection
                    }
                    Section {
                        Text(helpText).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(NexColor.textSoft)
                    }
                }
                .environment(\.editMode, .constant(reordering ? .active : .inactive))
                if busy {
                    ProgressView("Adding…").padding(22).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .topBarLeading) {
                        SheetCloseButton { dismiss() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { addMenu }
            }
        }
        .onAppear { reload() }
        .fullScreenCover(isPresented: $showGlobal, onDismiss: reload) { ModsView(game: nil) }
        .confirmationDialog("Delete \(pendingDelete?.name ?? "")?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Mod", role: .destructive) {
                if let mod = pendingDelete { ModStore.delete(mod) }
                pendingDelete = nil
                changed = true
                reload()
            }
        } message: { Text("Only the mod is removed. Files it put into the game are put back the next time the game starts.") }
        .confirmationDialog("Use the saves from \(pendingSaves?.name ?? "")?",
                            isPresented: Binding(get: { pendingSaves != nil }, set: { if !$0 { pendingSaves = nil } }),
                            titleVisibility: .visible) {
            Button("Copy Saves Into the Game") {
                if let mod = pendingSaves { useSaves(of: mod) }
                pendingSaves = nil
            }
        } message: {
            Text("The mod's save files go into the game's save folder, so they show up in the game's Load menu. Your own saves are backed up first (Manage Saves › Backups) and slots the mod doesn't have stay as they are.")
        }
        .alert("Mods", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private var addMenu: some View {
        Menu {
            Button { pickModFiles() } label: { Label("Add Archive or File…", systemImage: "doc.zipper") }
            Button { pickModFolder() } label: { Label("Add Mod Folder…", systemImage: "folder") }
        } label: {
            Image(systemName: "plus").font(.system(size: 17, weight: .bold))
        }
        .accessibilityLabel("Add Mod")
    }

    private var helpText: String {
        var text = "Add a mod as it was downloaded (ZIP, 7z, RAR, a folder, a plugin .js"
        if game?.engine.isRuby == true { text += ", a script .rb" }
        if game?.engine == .renpy { text += ", .rpy/.rpa files" }
        text += "): NexPlay finds where its files belong. The game's own files are never lost. Mods higher in the list win where two change the same file; RPG Maker data files changed by several mods are merged entry by entry, and their plugin lists are combined. Adding a mod with the same name again updates it. Changes apply the next time the game starts."
        return text
    }

    // MARK: Sections

    private func settingsSection(_ game: Game) -> some View {
        Section {
            Toggle(isOn: Binding(get: { useGlobal }, set: { value in
                useGlobal = value
                var config = ModStore.config(game)
                config.useGlobal = value
                ModStore.setConfig(config, for: game)
                changed = true
                reload()
            })) {
                Label("Use Global Mods", systemImage: "globe")
            }
            Button { showGlobal = true } label: {
                Label("Manage Global Mods", systemImage: "puzzlepiece.extension")
            }
        } footer: {
            Text("Global mods apply to every game that uses them. You can turn one off for this game only.")
        }
    }

    private var orderSection: some View {
        Section {
            ForEach(mods) { mod in
                NavigationLink {
                    ModDetailView(game: game, mod: mod, report: reports[mod.id], position: position(of: mod),
                                  onChange: { changed = true; reload() },
                                  onUseSaves: { pendingSaves = mod },
                                  onDelete: { pendingDelete = mod },
                                  onMove: { place in move(mod, to: place) })
                } label: {
                    modRow(mod)
                }
                .contextMenu { contextMenu(for: mod) }
            }
            .onMove(perform: game == nil ? nil : { from, to in
                var list = mods
                list.move(fromOffsets: from, toOffset: to)
                saveOrder(list)
            })
        } header: {
            HStack {
                Text(game == nil ? "Mods" : "Load Order")
                Spacer()
                if game != nil && mods.count > 1 {
                    Button(reordering ? "Done" : "Reorder") { withAnimation { reordering.toggle() } }
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .textCase(nil)
                }
            }
        } footer: {
            if game != nil && mods.count > 1 { Text("Top wins: where two mods change the same file, the higher one is used.") }
        }
    }

    @ViewBuilder private var conflictSection: some View {
        let lines = conflictLines()
        if !lines.isEmpty {
            Section("Shared Files") {
                ForEach(lines, id: \.self) { line in
                    Label(line, systemImage: "arrow.triangle.merge")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                }
            }
        }
    }

    private func conflictLines() -> [String] {
        var lines: [String] = []
        for mod in mods where mod.enabled {
            guard let report = reports[mod.id] else { continue }
            for (other, count) in report.overrides.sorted(by: { $0.key < $1.key }) {
                lines.append("\(mod.name) wins over \(other) in \(count) file\(count == 1 ? "" : "s")")
            }
            if !report.merged.isEmpty, mods.filter({ $0.enabled }).count > 1 {
                lines.append("\(mod.name): \(report.merged.count) data file\(report.merged.count == 1 ? "" : "s") merged with the game and the other mods")
            }
        }
        return lines
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "puzzlepiece.extension").font(.system(size: 44)).foregroundStyle(NexColor.textSoft)
            Text("No mods yet").font(.system(size: 19, weight: .semibold, design: .rounded))
            Text(game == nil ? "Global mods apply to every game that uses them." : "Add a mod as you downloaded it: NexPlay sorts out where its files go.")
                .font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(NexColor.textSoft).multilineTextAlignment(.center)
            Button { pickModFiles() } label: {
                Label("Add Mod", systemImage: "plus")
            }
            .buttonStyle(NexPrimaryButtonStyle())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }

    private func modRow(_ mod: ModEntry) -> some View {
        let report = reports[mod.id]
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous).fill(NexColor.accent.opacity(mod.enabled ? 0.18 : 0.06))
                Image(systemName: ModDetailView.symbol(for: report, mod: mod))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(mod.enabled ? NexColor.accent : NexColor.textSoft)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if game != nil, let place = position(of: mod) {
                        Text("#\(place)").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(NexColor.textSoft)
                    }
                    Text(mod.name).font(.system(size: 16, weight: .semibold, design: .rounded)).lineLimit(1)
                    if mod.isGlobal && game != nil {
                        Text("Global").font(.system(size: 10, weight: .bold, design: .rounded))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(NexColor.accent.opacity(0.18), in: Capsule())
                    }
                }
                Text(ModDetailView.line(for: report, mod: mod))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(report?.overriddenBy.isEmpty == false ? NexColor.warning : NexColor.textSoft)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            if !reordering {
                Toggle("", isOn: Binding(get: { mod.enabled }, set: { value in setEnabled(mod, value) }))
                    .labelsHidden()
            }
        }
        .opacity(mod.enabled ? 1 : 0.6)
    }

    @ViewBuilder private func contextMenu(for mod: ModEntry) -> some View {
        if game != nil {
            Button { move(mod, to: 0) } label: { Label("Move to Top", systemImage: "arrow.up.to.line") }
            Button { move(mod, to: mods.count - 1) } label: { Label("Move to Bottom", systemImage: "arrow.down.to.line") }
        }
        if hasSaves(mod) {
            Button { pendingSaves = mod } label: { Label("Use This Mod's Saves", systemImage: "square.and.arrow.down.on.square") }
        }
        Button(role: .destructive) { pendingDelete = mod } label: { Label("Delete Mod", systemImage: "trash") }
    }

    // MARK: Actions

    private func position(of mod: ModEntry) -> Int? {
        mods.firstIndex(where: { $0.id == mod.id }).map { $0 + 1 }
    }

    private func setEnabled(_ mod: ModEntry, _ value: Bool) {
        if let game {
            ModStore.setEnabled(mod, value, inGame: game)
        } else {
            ModStore.setEnabled(mod, value, game: nil)
        }
        changed = true
        reload()
    }

    private func move(_ mod: ModEntry, to place: Int) {
        guard let from = mods.firstIndex(where: { $0.id == mod.id }) else { return }
        var list = mods
        let item = list.remove(at: from)
        list.insert(item, at: max(0, min(place, list.count)))
        saveOrder(list)
    }

    private func saveOrder(_ list: [ModEntry]) {
        guard let game else { return }
        mods = list
        ModStore.setOrder(list.map(\.id), for: game)
        changed = true
        reload()
    }

    private func hasSaves(_ mod: ModEntry) -> Bool {
        game != nil && !mod.isPlugin && ModStore.saveFolder(of: mod) != nil
    }

    private func useSaves(of mod: ModEntry) {
        guard let game, let folder = ModStore.saveFolder(of: mod) else { return }
        Task {
            do {
                let count = try await Task.detached { try SaveArchive.importSaves(from: [folder], into: game) }.value
                NexHaptics.success()
                message = "Copied \(count) save file(s) from \(mod.name). They're in the game's Load menu now; your earlier saves are in Manage Saves › Backups."
            } catch {
                message = "Couldn't copy the saves: \(error.localizedDescription)"
            }
        }
    }

    private func reload() {
        let list = game.map { ModStore.ordered(for: $0) } ?? ModStore.mods(nil)
        mods = list
        useGlobal = game.map { ModStore.config($0).useGlobal } ?? true
        guard let game else {
            reports = [:]
            return
        }
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> [String: ModReport] in
                // Every mod in the list gets a report: the ones that are off as if they were on, at their place.
                ModPlan(game: game, mods: list.map { var m = $0; m.enabled = true; return m }).reports()
            }.value
            reports = result
        }
    }

    private func pickModFolder() {
        ImportPicker.pickFolders { urls in add(urls) }
    }

    private func pickModFiles() {
        var types: [UTType] = [.zip, .archive, .data, .item]
        if let js = UTType(filenameExtension: "js") { types.append(js) }
        ImportPicker.pickCopy(types: types, multiple: true) { urls in add(urls) }
    }

    private func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let target = game
        busy = true
        Task {
            var added: [String] = []
            var failed: [String] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                do {
                    let name = try await Task.detached { try ModStore.add(url, game: target) }.value
                    added.append(name)
                } catch {
                    failed.append(url.lastPathComponent)
                }
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            busy = false
            if !added.isEmpty { changed = true }
            reload()
            if !failed.isEmpty {
                message = "Couldn't add: \(failed.joined(separator: ", ")). Mods are folders, ZIP/7z/RAR archives or single files."
            } else if !added.isEmpty {
                NexHaptics.success()
                // Wait for the reports, then say what the new mods do.
                try? await Task.sleep(nanoseconds: 700_000_000)
                var notes: [String] = []
                for name in added {
                    guard let mod = mods.first(where: { $0.name == name && !$0.isGlobal || (target == nil && $0.name == name) }) else { continue }
                    if let report = reports[mod.id] {
                        if report.replaces == 0 && report.converted == 0 && report.plugins.isEmpty && report.scripts == 0 && report.merged.isEmpty
                            && report.adds > 0 {
                            notes.append("\(name): none of its files is in the game. Check that it is made for this game and this version.")
                        }
                        if report.saves > 0 {
                            notes.append("\(name) comes with save files: open it and tap Use Saves to copy them into the game.")
                        }
                    }
                }
                if !notes.isEmpty { message = notes.joined(separator: "\n\n") }
            }
        }
    }
}

/// One mod: what it does, which files it shares with other mods, its readme and files, and its actions.
struct ModDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let game: Game?
    let mod: ModEntry
    let report: ModReport?
    let position: Int?
    var onChange: () -> Void
    var onUseSaves: () -> Void
    var onDelete: () -> Void
    var onMove: (Int) -> Void

    @State private var enabled = true
    @State private var readme: String?
    @State private var showReadme = false
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        ZStack {
            AppBackground().ignoresSafeArea()
            NexList {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: ModDetailView.symbol(for: report, mod: mod))
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(NexColor.accent)
                            .frame(width: 52, height: 52)
                            .background(NexColor.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(mod.name).font(.system(size: 19, weight: .bold, design: .rounded))
                            Text([report?.kind ?? "Mod", mod.isGlobal ? "Global" : nil, position.map { "#\($0) in the load order" }]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(NexColor.textSoft)
                        }
                    }
                    Toggle(isOn: Binding(get: { enabled }, set: { value in
                        enabled = value
                        if let game { ModStore.setEnabled(mod, value, inGame: game) } else { ModStore.setEnabled(mod, value, game: nil) }
                        onChange()
                    })) { Label("On", systemImage: "power") }
                }
                if let report {
                    Section("What It Does") {
                        info("Replaces game files", report.replaces, "arrow.triangle.2.circlepath")
                        info("Adds new files", report.adds, "plus.square.on.square")
                        if !report.merged.isEmpty {
                            info("Data files merged entry by entry", report.merged.count, "arrow.triangle.merge")
                        }
                        if report.converted > 0 {
                            info("Pictures/sounds matched to the game's encryption", report.converted, "lock.rotation")
                        }
                        if !report.plugins.isEmpty {
                            Label("Plugins: \(report.plugins.joined(separator: ", "))", systemImage: "curlybraces")
                        }
                        if report.changesPluginList {
                            Label("Its plugin list is combined with the game's", systemImage: "list.bullet.indent")
                        }
                        if report.scripts > 0 {
                            info("Scripts loaded after the game's", report.scripts, "chevron.left.forwardslash.chevron.right")
                        }
                        if report.saves > 0 {
                            info("Save files (not laid over the game)", report.saves, "tray.full")
                        }
                    }
                    if !report.overriddenBy.isEmpty || !report.overrides.isEmpty {
                        Section {
                            ForEach(report.overriddenBy.sorted(by: { $0.key < $1.key }), id: \.key) { name, count in
                                Label("\(name) wins in \(count) file\(count == 1 ? "" : "s")", systemImage: "arrow.down.circle")
                                    .foregroundStyle(NexColor.warning)
                            }
                            ForEach(report.overrides.sorted(by: { $0.key < $1.key }), id: \.key) { name, count in
                                Label("Wins over \(name) in \(count) file\(count == 1 ? "" : "s")", systemImage: "arrow.up.circle")
                            }
                            if game != nil {
                                Button { onMove(0); dismiss() } label: { Label("Move to Top", systemImage: "arrow.up.to.line") }
                            }
                        } header: {
                            Text("Shared With Other Mods")
                        } footer: {
                            Text("Move a mod higher in the load order to make its files win.")
                        }
                    }
                    if report.replaces + report.adds > 0 {
                        Section {
                            DisclosureGroup("Files (\(report.replaces + report.adds))") {
                                ForEach(report.firstFiles.sorted(), id: \.self) { file in
                                    Text(file).font(.system(size: 12, weight: .regular, design: .monospaced)).lineLimit(1)
                                }
                                if report.replaces + report.adds > report.firstFiles.count {
                                    Text("…and \(report.replaces + report.adds - report.firstFiles.count) more")
                                        .font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(NexColor.textSoft)
                                }
                            }
                        }
                    }
                }
                if let readme {
                    Section("Readme") {
                        Text(showReadme ? readme : String(readme.prefix(600)))
                            .font(.system(size: 13, weight: .regular, design: .rounded))
                            .textSelection(.enabled)
                        if readme.count > 600 {
                            Button(showReadme ? "Show Less" : "Show All") { showReadme.toggle() }
                        }
                    }
                }
                Section {
                    if game != nil && !mod.isPlugin && ModStore.saveFolder(of: mod) != nil {
                        Button { onUseSaves() } label: { Label("Use This Mod's Saves", systemImage: "square.and.arrow.down.on.square") }
                    }
                    if game != nil {
                        Button { onMove(0); dismiss() } label: { Label("Move to Top", systemImage: "arrow.up.to.line") }
                        Button { onMove(Int.max); dismiss() } label: { Label("Move to Bottom", systemImage: "arrow.down.to.line") }
                    }
                    Button {
                        newName = mod.name
                        renaming = true
                    } label: { Label("Rename", systemImage: "pencil") }
                    Button(role: .destructive) { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { onDelete() } } label: {
                        Label("Delete Mod", systemImage: "trash")
                    }
                } footer: {
                    Text("To update a mod, add the new version with the same name: it replaces this one and keeps its place and switch.")
                }
            }
        }
        .navigationTitle(mod.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            enabled = mod.enabled
            readme = ModStore.readme(of: mod)
        }
        .alert("Rename Mod", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if ModStore.rename(mod, to: newName, game: game) {
                    onChange()
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func info(_ title: String, _ count: Int, _ symbol: String) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            Text("\(count)").foregroundStyle(NexColor.textSoft).monospacedDigit()
        }
    }

    static func symbol(for report: ModReport?, mod: ModEntry) -> String {
        if mod.isPlugin { return "curlybraces" }
        switch report?.kind {
        case "Plugin": return "curlybraces"
        case "Script": return "chevron.left.forwardslash.chevron.right"
        case "Save Pack": return "tray.full"
        case "Data Patch": return "arrow.triangle.merge"
        case "Add-on": return "plus.square.on.square"
        default: return "puzzlepiece.extension.fill"
        }
    }

    static func line(for report: ModReport?, mod: ModEntry) -> String {
        guard let report else { return mod.isPlugin ? "Plugin" : "\(mod.fileCount) file\(mod.fileCount == 1 ? "" : "s")" }
        var parts = [report.kind]
        if report.replaces > 0 { parts.append("\(report.replaces) replaced") }
        if report.adds > 0 { parts.append("\(report.adds) new") }
        if !report.merged.isEmpty { parts.append("\(report.merged.count) merged") }
        if report.converted > 0 { parts.append("\(report.converted) converted") }
        if report.saves > 0 { parts.append("has saves") }
        if !report.overriddenBy.isEmpty {
            parts.append("loses \(report.overriddenBy.values.reduce(0, +)) to " + report.overriddenBy.keys.sorted().joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }
}

/// One line for the Game Panel's Mods row.
enum ModsSummary {
    static func line(for game: Game) -> String {
        let all = ModStore.ordered(for: game)
        let on = all.filter { $0.enabled }.count
        if all.isEmpty { return "Add, order and switch mods; they apply on restart" }
        return "\(on) of \(all.count) on · order, switch, add; they apply on restart"
    }
}
