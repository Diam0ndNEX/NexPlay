import SwiftUI

// 11.0.0: find anything by typing a few letters: games, settings and commands (Home's magnifier, ⌘K).

enum PaletteCommand: String, CaseIterable, Identifiable {
    case addFile, addFolder, download, surprise, activity, editHome, collections, setup

    var id: String { rawValue }

    var title: String {
        switch self {
        case .addFile: return "Add a Game File"
        case .addFolder: return "Add a Game Folder"
        case .download: return "Download from Link"
        case .surprise: return "Surprise Me"
        case .activity: return "Open Activity"
        case .editHome: return "Edit Home"
        case .collections: return "Manage Collections"
        case .setup: return "Open Setup Center"
        }
    }

    var symbol: String {
        switch self {
        case .addFile: return "doc.zipper"
        case .addFolder: return "folder"
        case .download: return "link.badge.plus"
        case .surprise: return "dice.fill"
        case .activity: return "chart.bar.fill"
        case .editHome: return "slider.horizontal.3"
        case .collections: return "folder.badge.gearshape"
        case .setup: return "checklist"
        }
    }
}

enum PaletteChoice {
    case open(UUID), play(UUID), settings(NexSettingsPage), search(String), command(PaletteCommand)
}

struct CommandPalette: View {
    let games: [Game]
    let choose: (PaletteChoice) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private struct Hit: Identifiable {
        let id: String
        let title: String
        let detail: String
        let symbol: String
        let game: Game?
        let score: Int
        let choice: PaletteChoice
    }

    private var hits: [Hit] {
        let query = text.trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
            let recent = games.filter { $0.lastPlayed != nil }.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }.prefix(5)
            return recent.map { gameHit($0, 0) } + PaletteCommand.allCases.map { commandHit($0, 0) }
        }
        var list: [Hit] = []
        for game in games {
            let scores = [FuzzyMatch.score(query, in: game.name)] + (game.tags ?? []).map { FuzzyMatch.score(query, in: $0).map { $0 / 2 } }
            // A game played before comes ahead of one that wasn't.
            if let best = scores.compactMap({ $0 }).max() { list.append(gameHit(game, best + (game.lastPlayed == nil ? 20 : 40))) }
        }
        for command in PaletteCommand.allCases {
            if let score = FuzzyMatch.score(query, in: command.title) { list.append(commandHit(command, score)) }
        }
        for page in NexSettingsPage.allCases {
            for row in [page.title] + page.rows {
                guard let score = FuzzyMatch.score(query, in: row), score >= 60 else { continue }
                list.append(Hit(id: "s-\(page.rawValue)-\(row)", title: row, detail: "Settings › \(page.title)", symbol: page.symbol, game: nil,
                                score: score - 10, choice: .settings(page)))
            }
        }
        return Array(list.sorted { $0.score == $1.score ? $0.title < $1.title : $0.score > $1.score }.prefix(24))
    }

    private func gameHit(_ game: Game, _ score: Int) -> Hit {
        Hit(id: "g-\(game.id)", title: game.name, detail: "\(game.engine.badge) · \(formatDuration(game.playSeconds))",
            symbol: game.engine.symbol, game: game, score: score, choice: .open(game.id))
    }

    private func commandHit(_ command: PaletteCommand, _ score: Int) -> Hit {
        Hit(id: "c-\(command.rawValue)", title: command.title, detail: "Command", symbol: command.symbol, game: nil, score: score, choice: .command(command))
    }

    var body: some View {
        let hits = self.hits
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(NexColor.textSoft)
                TextField("Games, settings, commands", text: $text)
                    .font(NexType.title(20))
                    .foregroundStyle(NexColor.text)
                    .focused($focused)
                    .submitLabel(.go)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { if let first = hits.first { choose(first.choice) } }
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(NexColor.textSoft) }
                        .accessibilityLabel("Clear")
                }
                SheetCloseButton { dismiss() }
            }
            .padding(18)
            Rectangle().fill(NexColor.stroke).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 2) {
                    if text.isEmpty { eyebrow("Jump To") }
                    ForEach(hits) { hit in row(hit) }
                    if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                        Button { choose(.search(text)) } label: {
                            line(title: "Search the library for \u{201C}\(text)\u{201D}", detail: "Titles, developers, tags, notes, engine:mz, status:playing", symbol: "text.magnifyingglass", game: nil)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
            }
        }
        .background(NexColor.ground.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .onAppear { focused = true }
    }

    private func eyebrow(_ text: String) -> some View {
        NexMenuEyebrow(text: text).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.top, 6)
    }

    private func row(_ hit: Hit) -> some View {
        HStack(spacing: 4) {
            Button { choose(hit.choice) } label: { line(title: hit.title, detail: hit.detail, symbol: hit.symbol, game: hit.game) }
                .buttonStyle(.plain)
            if let game = hit.game {
                Button { choose(.play(game.id)) } label: { Image(systemName: "play.fill") }
                    .buttonStyle(NexGlassIconButtonStyle(size: 40))
                    .accessibilityLabel("Play \(game.name)")
                    .padding(.trailing, 6)
            }
        }
    }

    private func line(title: String, detail: String, symbol: String, game: Game?) -> some View {
        HStack(spacing: 14) {
            if let game {
                CoverView(game: game, compact: true).frame(width: 42, height: 42)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(NexColor.accentSoft)
                    .frame(width: 42, height: 42)
                    .background(NexColor.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(NexType.label).foregroundStyle(NexColor.text).lineLimit(1)
                Text(detail).font(NexType.caption).foregroundStyle(NexColor.textSoft).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 58)
        .contentShape(Rectangle())
        .hoverEffect(.highlight)
    }
}
