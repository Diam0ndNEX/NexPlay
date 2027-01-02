import SwiftUI
import Charts

// 11.0.0: the Activity tab: what was played and when (PlayJournal), a year at a glance, trophies and a recap picture to
// share. Totals from before 11.0.0 come from each game's own play time; days, sessions and streaks exist from the day
// the journal began. Games behind the privacy lock are left out while it is locked.

struct ActivityScreen: View {
    @EnvironmentObject private var store: LibraryStore
    @ObservedObject private var journal = PlayJournal.shared
    /// Games that must not show (privacy lock).
    let locked: Set<UUID>
    let open: (Game) -> Void

    @State private var range: PlayRange = .week
    @State private var showGoals = false
    @State private var recap: ShareItem?
    @State private var showAllTrophies = false
    @Environment(\.horizontalSizeClass) private var horizontal

    private var games: [Game] { store.games.filter { !locked.contains($0.id) } }

    var body: some View {
        let summary = PlaySummary(journal.sessions, hidden: locked)
        let games = self.games
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    WeekCard(summary: summary)
                    totals(games, summary)
                    if horizontal == .regular {
                        HStack(alignment: .top, spacing: 22) {
                            rangeCard(summary, games).frame(maxWidth: .infinity)
                            hoursCard(summary).frame(maxWidth: .infinity)
                        }
                    } else {
                        rangeCard(summary, games)
                        hoursCard(summary)
                    }
                    heatCard(summary)
                    trophies(games)
                    timeline(summary)
                    library(games)
                }
                .padding(.horizontal, horizontal == .regular ? 28 : 18)
                .padding(.vertical, 10)
                // 12.4.0: starts under the title on wide screens too (it was centred, away from the title).
                .frame(maxWidth: 1400, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .nexClearsTabBar()
            .background(AppBackground().ignoresSafeArea())
            .navigationTitle("Activity")
            .nexHardTopEdge()
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { shareRecap(games, summary) } label: { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share a recap picture")
                    Button { showGoals = true } label: { Image(systemName: "target") }
                        .accessibilityLabel("Goals and reminders")
                }
            }
        }
        .sheet(isPresented: $showGoals) { GoalsView() }
        .sheet(item: $recap) { item in ActivityView(items: [item.url]) }
    }

    // MARK: Totals

    private func totals(_ games: [Game], _ summary: PlaySummary) -> some View {
        let seconds = games.reduce(0) { $0 + $1.playSeconds }
        let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]
        return LazyVGrid(columns: columns, spacing: 12) {
            total(formatHours(seconds), "played in all", "clock.fill")
            total("\(games.filter { $0.playCount > 0 }.count) of \(games.count)", "games started", "square.stack.fill")
            total("\(games.filter { $0.playStatus == .completed }.count)", "completed", "checkmark.seal.fill")
            total("\(summary.bestStreak) day\(summary.bestStreak == 1 ? "" : "s")", "longest streak", "flame.fill")
        }
    }

    private func total(_ value: String, _ label: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(NexColor.accentSoft).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(value).font(NexType.title(19)).monospacedDigit().foregroundStyle(NexColor.text).lineLimit(1).minimumScaleFactor(0.7)
                Text(label).font(NexType.caption).foregroundStyle(NexColor.textSoft)
            }
        }
        .nexCard(padding: 14)
        .accessibilityElement(children: .combine)
    }

    // MARK: Range

    private func rangeCard(_ summary: PlaySummary, _ games: [Game]) -> some View {
        let calendar = Calendar.current
        let sessions = JournalMath.within(summary.sessions, range: range, now: Date(), calendar: calendar)
        let shares = JournalMath.shares(sessions)
        let total = shares.reduce(0) { $0 + $1.seconds }
        return VStack(alignment: .leading, spacing: 16) {
            heading("Play Time", detail: total > 0 ? formatHours(total) : nil)
            Picker("Range", selection: $range) {
                ForEach(PlayRange.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if shares.isEmpty {
                empty("Nothing played in this time yet.")
            } else {
                chart(summary)
                VStack(spacing: 14) {
                    ForEach(shares.prefix(6)) { share in
                        shareRow(share, of: shares.first?.seconds ?? 1, game: games.first { $0.id == share.id })
                    }
                }
            }
        }
        .nexCard(padding: 18)
    }

    /// Bars per day (week, month) or per month (year, all).
    @ViewBuilder private func chart(_ summary: PlaySummary) -> some View {
        let calendar = Calendar.current
        let monthly = range == .year || range == .all
        let bars: [PlayDay] = monthly ? months(summary, calendar) : JournalMath.lastDays(range == .week ? 7 : 30, perDay: summary.perDay, now: Date(), calendar: calendar)
        Chart(bars) { bar in
            BarMark(x: .value("Date", bar.date, unit: monthly ? .month : .day), y: .value("Hours", bar.seconds / 3600))
                .foregroundStyle(NexColor.accentGradient)
                .cornerRadius(4)
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(NexColor.stroke)
                AxisValueLabel {
                    if let hours = value.as(Double.self) {
                        Text(hours == hours.rounded() ? "\(Int(hours))h" : String(format: "%.1fh", hours)).font(NexType.caption)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: range == .week ? 7 : 5)) { _ in
                if monthly {
                    AxisValueLabel(format: .dateTime.month(.abbreviated))
                } else if range == .week {
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true)
                } else {
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
        }
        .frame(height: 170)
        .accessibilityLabel("Play time chart")
    }

    private func months(_ summary: PlaySummary, _ calendar: Calendar) -> [PlayDay] {
        let first = summary.perDay.keys.min() ?? Date()
        let span = (calendar.dateComponents([.month], from: first, to: Date()).month ?? 0) + 2
        let count = range == .year ? 12 : min(36, max(6, span))
        var totals: [Date: Double] = [:]
        for (day, seconds) in summary.perDay {
            if let month = calendar.dateInterval(of: .month, for: day)?.start { totals[month, default: 0] += seconds }
        }
        guard let this = calendar.dateInterval(of: .month, for: Date())?.start else { return [] }
        return (0..<count).reversed().compactMap { back in
            calendar.date(byAdding: .month, value: -back, to: this).map { PlayDay(date: $0, seconds: totals[$0] ?? 0) }
        }
    }

    private func shareRow(_ share: PlayShare, of top: Double, game: Game?) -> some View {
        Button { if let game { open(game) } } label: {
            HStack(spacing: 12) {
                Group {
                    if let game {
                        CoverView(game: game, compact: true)
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(NexColor.surfaceRaised)
                            .overlay { Image(systemName: "trash").font(.caption).foregroundStyle(NexColor.textSoft) }
                    }
                }
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(game?.name ?? share.name).font(NexType.label).foregroundStyle(NexColor.text).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(formatHours(share.seconds)).font(NexType.caption.monospacedDigit()).foregroundStyle(NexColor.textSoft)
                    }
                    bar(share.seconds / max(top, 1), color: game?.tagColor ?? NexColor.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(game == nil)
    }

    private func bar(_ fraction: Double, color: Color) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(NexColor.surfaceRaised)
                Capsule().fill(color).frame(width: max(6, proxy.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 6)
    }

    // MARK: Hours, year

    private func hoursCard(_ summary: PlaySummary) -> some View {
        let hours = JournalMath.perHour(summary.sessions, calendar: .current)
        let top = hours.max() ?? 0
        let best = hours.firstIndex(of: top) ?? 0
        return VStack(alignment: .leading, spacing: 14) {
            heading("Time of Day", detail: top > 0 ? "mostly around \(String(format: "%02d:00", best))" : nil)
            if top > 0 {
                Chart(Array(hours.enumerated()), id: \.offset) { hour, seconds in
                    // 12.0.0: a BarMark has no width on a number axis with .ratio, so no bar was ever drawn.
                    RectangleMark(xStart: .value("From", Double(hour) - 0.35), xEnd: .value("To", Double(hour) + 0.35),
                                  yStart: .value("Zero", 0.0), yEnd: .value("Minutes", seconds / 60))
                        .foregroundStyle(hour == best ? NexColor.accentSoft : NexColor.accent.opacity(0.55))
                        .cornerRadius(3)
                }
                .chartYAxis(.hidden)
                .chartXScale(domain: -0.5...23.5)
                .chartXAxis {
                    AxisMarks(values: [0, 6, 12, 18]) { value in
                        AxisValueLabel { if let hour = value.as(Int.self) { Text(String(format: "%02d", hour)).font(NexType.caption) } }
                    }
                }
                .frame(height: 120)
                .accessibilityLabel("Play time by hour of the day")
            } else {
                empty("Play something and this shows when you usually do.")
            }
        }
        .nexCard(padding: 18)
    }

    private func heatCard(_ summary: PlaySummary) -> some View {
        let weeks = JournalMath.heatWeeks(26, perDay: summary.perDay, now: Date(), calendar: .current)
        let days = summary.perDay.filter { $0.value >= 60 }.count
        return VStack(alignment: .leading, spacing: 14) {
            heading("Last Six Months", detail: days == 1 ? "1 day played" : "\(days) days played")
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 4) {
                    ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                        VStack(spacing: 4) {
                            ForEach(0..<7, id: \.self) { index in
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(heatColor(week[index]))
                                    .frame(width: 15, height: 15)
                            }
                        }
                    }
                }
            }
            .defaultScrollAnchor(.trailing)
            .scrollIndicators(.hidden)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Activity calendar of the last six months")
            HStack(spacing: 5) {
                Text("Less")
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(heatColor(level)).frame(width: 11, height: 11)
                }
                Text("More")
            }
            .font(NexType.caption)
            .foregroundStyle(NexColor.textSoft)
            .accessibilityHidden(true)
        }
        .nexCard(padding: 18)
    }

    private func heatColor(_ day: PlayDay?) -> Color {
        guard let day else { return .clear }
        return heatColor(JournalMath.heat(day.seconds))
    }

    private func heatColor(_ level: Int) -> Color {
        level == 0 ? NexColor.surfaceRaised : NexColor.accent.opacity([0, 0.35, 0.55, 0.78, 1][min(level, 4)])
    }

    // MARK: Trophies

    private func trophies(_ games: [Game]) -> some View {
        let all = TrophyRules.all(TrophyCase.facts(games: store.games, sessions: journal.sessions))
        let have = all.filter(\.isUnlocked)
        // Unlocked first, then the ones closest to done.
        let sorted = have.sorted { $0.tier > $1.tier } + all.filter { !$0.isUnlocked }.sorted { $0.fraction > $1.fraction }
        return VStack(alignment: .leading, spacing: 14) {
            heading("Trophies", detail: "\(have.count) of \(all.count)")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 12)], spacing: 12) {
                ForEach(showAllTrophies ? sorted : Array(sorted.prefix(6))) { trophy in TrophyTile(trophy: trophy) }
            }
            Button(showAllTrophies ? "Show Fewer" : "Show All Trophies") {
                NexMotion.run { showAllTrophies.toggle() }
            }
            .buttonStyle(NexGlassButtonStyle())
        }
    }

    // MARK: Timeline

    private func timeline(_ summary: PlaySummary) -> some View {
        let recent = Array(summary.sessions.suffix(40).reversed())
        let calendar = Calendar.current
        let days = Dictionary(grouping: recent) { calendar.startOfDay(for: $0.start) }
        let keys = days.keys.sorted(by: >).prefix(7)
        return VStack(alignment: .leading, spacing: 14) {
            heading("Journal", detail: nil)
            if recent.isEmpty {
                empty("Every session from now on is listed here, for every engine.")
            }
            ForEach(Array(keys), id: \.self) { day in
                VStack(alignment: .leading, spacing: 10) {
                    Text(day.formatted(.dateTime.weekday(.wide).day().month())).font(NexType.captionStrong).foregroundStyle(NexColor.textSoft)
                    ForEach(days[day] ?? []) { session in
                        HStack(spacing: 12) {
                            Capsule().fill(GameEngine(rawValue: session.engine)?.accent ?? NexColor.accent).frame(width: 4, height: 34)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(session.name).font(NexType.label).foregroundStyle(NexColor.text).lineLimit(1)
                                Text(session.start.formatted(date: .omitted, time: .shortened)).font(NexType.caption).foregroundStyle(NexColor.textSoft)
                            }
                            Spacer(minLength: 6)
                            Text(formatDuration(session.seconds)).font(NexType.caption.monospacedDigit()).foregroundStyle(NexColor.textSoft)
                        }
                    }
                }
            }
        }
        .nexCard(padding: 18)
    }

    // MARK: Library

    private func library(_ games: [Game]) -> some View {
        var seconds: [GameEngine: Double] = [:]
        var counts: [GameEngine: Int] = [:]
        for game in games {
            seconds[game.engine, default: 0] += game.playSeconds
            counts[game.engine, default: 0] += 1
        }
        let engines = counts.keys.sorted { (seconds[$0] ?? 0, counts[$0] ?? 0, $1.rawValue) > (seconds[$1] ?? 0, counts[$1] ?? 0, $0.rawValue) }
        let top = max(seconds.values.max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 16) {
            heading("By Engine", detail: "all time")
            ForEach(engines, id: \.self) { engine in
                HStack(spacing: 12) {
                    Image(systemName: engine.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(engine.accent.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(engine.title).font(NexType.label).foregroundStyle(NexColor.text).lineLimit(1)
                            Spacer(minLength: 6)
                            Text("\(counts[engine] ?? 0) · \(formatHours(seconds[engine] ?? 0))")
                                .font(NexType.caption.monospacedDigit()).foregroundStyle(NexColor.textSoft)
                        }
                        bar((seconds[engine] ?? 0) / top, color: engine.accent)
                    }
                }
            }
        }
        .nexCard(padding: 18)
    }

    // MARK: Small parts

    private func heading(_ title: String, detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(NexType.title(20)).foregroundStyle(NexColor.text)
            Spacer(minLength: 8)
            if let detail { Text(detail).font(NexType.caption).foregroundStyle(NexColor.textSoft) }
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(NexType.body).foregroundStyle(NexColor.textSoft).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
    }

    // MARK: Recap

    @MainActor private func shareRecap(_ games: [Game], _ summary: PlaySummary) {
        let shares = JournalMath.shares(summary.sessions)
        Task { @MainActor in
            var top: [(Game, Double)] = shares.compactMap { share in games.first { $0.id == share.id }.map { ($0, share.seconds) } }
            // Before the journal has anything, the games' own totals.
            if top.isEmpty { top = games.filter { $0.playSeconds >= 60 }.sorted { $0.playSeconds > $1.playSeconds }.map { ($0, $0.playSeconds) } }
            top = Array(top.prefix(3))
            var art: [UUID: UIImage] = [:]
            for (game, _) in top { art[game.id] = await CoverCache.load(for: game) }
            let card = RecapCard(top: top, art: art, seconds: games.reduce(0) { $0 + $1.playSeconds },
                                 started: games.filter { $0.playCount > 0 }.count, streak: summary.bestStreak)
            let renderer = ImageRenderer(content: card.environment(\.colorScheme, .dark))
            renderer.scale = 3
            guard let data = renderer.uiImage?.pngData() else { return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("NexPlay recap \(Paths.timestamp()).png")
            guard (try? data.write(to: url, options: .atomic)) != nil else { return }
            recap = ShareItem(url: url)
        }
    }
}

struct TrophyTile: View {
    let trophy: Trophy

    private var metal: Color {
        switch trophy.tier {
        case .bronze: return Color(red: 0.80, green: 0.52, blue: 0.32)
        case .silver: return Color(red: 0.72, green: 0.77, blue: 0.86)
        case .gold: return Color(red: 0.98, green: 0.78, blue: 0.28)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: trophy.symbol)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(trophy.isUnlocked ? Color.black.opacity(0.75) : NexColor.textSoft)
                .frame(width: 44, height: 44)
                .background(trophy.isUnlocked ? AnyShapeStyle(metal.gradient) : AnyShapeStyle(NexColor.surfaceRaised), in: Circle())
            Text(trophy.title).font(NexType.label).foregroundStyle(NexColor.text).lineLimit(1).minimumScaleFactor(0.8)
            Text(trophy.detail).font(NexType.caption).foregroundStyle(NexColor.textSoft).lineLimit(2, reservesSpace: true)
            if trophy.isUnlocked {
                Text(trophy.tier.title).font(NexType.captionStrong).foregroundStyle(metal)
            } else {
                ProgressView(value: trophy.fraction).tint(NexColor.accent)
                    .overlay(alignment: .topTrailing) {
                        Text(trophy.progressText).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(NexColor.textSoft).offset(y: 6)
                    }
                    .padding(.bottom, 10)
            }
        }
        .nexCard(padding: 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(trophy.title). \(trophy.detail). \(trophy.isUnlocked ? "Unlocked" : trophy.progressText)")
    }
}

/// The picture Share makes: 360 × 560 points, three covers and the numbers.
private struct RecapCard: View {
    let top: [(Game, Double)]
    let art: [UUID: UIImage]
    let seconds: Double
    let started: Int
    let streak: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("NexPlay").nexDisplay(24).foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text(formatHours(seconds)).font(.system(size: 52, weight: .heavy, design: .rounded)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                Text("in \(started) game\(started == 1 ? "" : "s")" + (streak > 1 ? ", \(streak) days in a row at best" : ""))
                    .font(NexType.body).foregroundStyle(.white.opacity(0.75))
            }
            Spacer(minLength: 0)
            ForEach(Array(top.enumerated()), id: \.offset) { index, item in
                HStack(spacing: 14) {
                    Group {
                        if let image = art[item.0.id] {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else {
                            NexPlaceholderCover(title: "", engine: item.0.engine, compact: true)
                        }
                    }
                    .frame(width: index == 0 ? 96 : 64, height: index == 0 ? 96 : 64)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.0.name).font(index == 0 ? NexType.title(20) : NexType.label).foregroundStyle(.white).lineLimit(2)
                        Text(formatHours(item.1)).font(NexType.caption).foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
        }
        .padding(28)
        .frame(width: 360, height: 560, alignment: .topLeading)
        .background {
            LinearGradient(colors: [NexColor.dark(.accent), NexColor.dark(.groundTop), NexColor.dark(.ground)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

/// Daily goal, break reminder, and the journal itself.
struct GoalsView: View {
    @AppStorage(SettingsKey.dailyGoalMinutes) private var goal = 0
    @AppStorage(SettingsKey.breakReminderMinutes) private var breaks = 0
    @AppStorage(SettingsKey.journalEnabled) private var enabled = true
    @State private var confirmClear = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            NexForm {
                Section {
                    Picker("Daily Goal", selection: $goal) {
                        Text("Off").tag(0)
                        ForEach([15, 30, 45, 60, 90, 120], id: \.self) { Text(formatHours(Double($0) * 60)).tag($0) }
                    }
                    Picker("Break Reminder", selection: $breaks) {
                        Text("Off").tag(0)
                        ForEach([30, 45, 60, 90, 120], id: \.self) { Text("Every \(formatHours(Double($0) * 60))").tag($0) }
                    }
                } footer: {
                    Text("Both show a short note over the game, in every engine.")
                }
                Section {
                    Toggle("Keep a Play Journal", isOn: $enabled)
                    Button("Clear Journal", role: .destructive) { confirmClear = true }
                } footer: {
                    Text("The journal stays on this device. Each game's total play time is kept when it is cleared.")
                }
            }
            .background(AppBackground().ignoresSafeArea())
            .navigationTitle("Goals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { SheetCloseButton { dismiss() } } }
            .confirmationDialog("Clear the play journal?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear Journal", role: .destructive) { PlayJournal.shared.clear() }
            } message: {
                Text("Days, sessions and streaks are removed. This can't be undone.")
            }
        }
    }
}
