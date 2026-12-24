import SwiftUI
import Charts

// 11.0.0: the game page's new parts: rating and tags, Jump Back In (start straight from a save state), the checklist and
// the game's own play journal.

struct GameRatingRow: View {
    @EnvironmentObject private var store: LibraryStore
    let game: Game
    @State private var editingTags = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StarRating(rating: game.rating ?? 0, size: 21) { stars in store.mutate(game.id) { $0.rating = stars } }
            NexChipFlow(spacing: 7) {
                ForEach(game.tags ?? [], id: \.self) { tag in TagChip(text: tag) { editingTags = true } }
                TagChip(text: (game.tags ?? []).isEmpty ? "Add Tags" : "Edit", symbol: (game.tags ?? []).isEmpty ? "tag" : "pencil") { editingTags = true }
            }
        }
        .sheet(isPresented: $editingTags) {
            TagEditor(title: "Tags", suggestions: GameTags.all(store.games), tags: game.tags ?? []) { tags in
                store.mutate(game.id) { $0.tags = GameTags.clean(tags) }
            }
        }
    }
}

/// The newest save states with their pictures; a tap starts the game and loads the state.
struct JumpBackIn: View {
    let game: Game
    let play: () -> Void
    @State private var states: [SaveStateInfo] = []

    /// Web engines with NexPlay states: their player loads the state once the game has started.
    static func supports(_ game: Game) -> Bool {
        PlayAssist.supports(game) && GameRuntimes.kind(for: game) == .web
    }

    var body: some View {
        Group {
            if !states.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    NexMenuEyebrow(text: "Jump Back In", tint: NexColor.dark(.textSoft)).padding(.leading, 4)
                    ScrollView(.horizontal) {
                        HStack(spacing: 12) {
                            ForEach(states) { state in card(state) }
                        }
                        .padding(.horizontal, 2)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .task(id: game.lastPlayed) {
            let id = game.id
            states = await Task.detached(priority: .utility) { Array(SaveStateStore.list(for: id).prefix(8)) }.value
        }
    }

    private func card(_ state: SaveStateInfo) -> some View {
        let place = state.map.isEmpty ? state.kind.title.capitalized : state.map
        return Button {
            NexHaptics.press()
            StateResume.ask(state.id, for: game.id)
            play()
        } label: {
            StateThumbnail(url: SaveStateStore.imageURL(state, gameID: game.id))
                .frame(width: 176, height: 108)
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(place).font(NexType.captionStrong).foregroundStyle(.white).lineLimit(1)
                        Text(state.date.formatted(.relative(presentation: .named))).font(.system(.caption2, design: .rounded)).foregroundStyle(.white.opacity(0.75))
                    }
                    .padding(10)
                }
                .overlay {
                    Image(systemName: "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.45), in: Circle())
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.14)))
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Play from \(place), \(state.date.formatted(.relative(presentation: .named)))")
        .nexMenuFocusable("page.state.\(state.id.uuidString)") {
            StateResume.ask(state.id, for: game.id)
            play()
        }
    }
}

private struct StateThumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        NexColor.dark(.surfaceRaised)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .clipped()
            .task(id: url) {
                let path = url.path
                image = await Task.detached(priority: .utility) { UIImage(contentsOfFile: path)?.preparingForDisplay() }.value
            }
    }
}

struct GameChecklistCard: View {
    @EnvironmentObject private var store: LibraryStore
    let game: Game
    @State private var text = ""

    var body: some View {
        let todo = game.todo ?? []
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                NexMenuEyebrow(text: "Checklist", tint: NexColor.dark(.textSoft))
                Spacer()
                if !todo.isEmpty {
                    Text("\(todo.filter(\.done).count) of \(todo.count)").font(NexType.caption.monospacedDigit()).foregroundStyle(NexColor.dark(.textSoft))
                }
            }
            .padding(.horizontal, 4)
            ChecklistEditor(items: Binding(get: { game.todo ?? [] }, set: { list in store.mutate(game.id) { $0.todo = list.isEmpty ? nil : list } }), text: $text)
        }
    }
}

/// Two weeks of play and the last sessions of one game.
struct GameJournalCard: View {
    let game: Game
    @ObservedObject private var journal = PlayJournal.shared

    var body: some View {
        let sessions = journal.sessions(of: game.id)
        if !sessions.isEmpty {
            let days = JournalMath.lastDays(14, perDay: JournalMath.perDay(sessions, calendar: .current), now: Date(), calendar: .current)
            let average = sessions.reduce(0) { $0 + $1.seconds } / Double(sessions.count)
            NexMenuSection("Play Journal") {
                NexMenuCustomRow {
                    Chart(days) { day in
                        BarMark(x: .value("Day", day.date, unit: .day), y: .value("Minutes", day.seconds / 60))
                            .foregroundStyle(NexColor.accentGradient)
                            .cornerRadius(3)
                    }
                    .chartYAxis(.hidden)
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: 4)) { _ in AxisValueLabel(format: .dateTime.day().month(.abbreviated)) }
                    }
                    // 12.4.0: room at the end, so the last date is not cut off.
                    .chartXScale(range: .plotDimension(startPadding: 0, endPadding: 26))
                    .frame(height: 84)
                    .accessibilityLabel("Play time of the last two weeks")
                }
                fact("Average session", formatDuration(average))
                fact("Longest session", formatDuration(sessions.map(\.seconds).max() ?? 0))
                ForEach(sessions.suffix(3).reversed()) { session in
                    fact(session.start.formatted(date: .abbreviated, time: .shortened), formatDuration(session.seconds))
                }
            }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        NexMenuCustomRow {
            HStack {
                Text(label).font(NexType.caption).foregroundStyle(NexColor.dark(.textSoft))
                Spacer(minLength: 8)
                Text(value).font(NexType.captionStrong.monospacedDigit())
            }
        }
    }
}
