import SwiftUI

extension SettingsKey {
    /// The app version whose What's New was shown last (not a user setting; Reset leaves it).
    static let whatsNewSeen = "whatsNewSeen"
}

/// What changed in this version. Shown once after an update, and from Settings > Advanced.
struct WhatsNewView: View {
    /// True when shown as a sheet over the library (with a Continue button).
    let standalone: Bool
    @Environment(\.dismiss) private var dismiss

    static let version = "11.0"

    private struct Item: Identifiable {
        let symbol: String
        let color: Color
        let title: String
        let text: String
        var id: String { title }
    }

    // 11.0.0: this version only; older ones are in docs/CHANGELOG.md.
    private let items: [Item] = [
        Item(symbol: "house.fill", color: .purple, title: "A New Home",
             text: "Your games lead with their own art and colours. Swipe through what to continue, see your week, and pick which shelves show with Edit Home."),
        Item(symbol: "chart.bar.fill", color: .blue, title: "Activity",
             text: "A play journal for every engine: days, sessions, streaks, time of day, 24 trophies, and a recap picture to share. Set a daily goal or a break reminder there."),
        Item(symbol: "clock.arrow.circlepath", color: .teal, title: "Jump Back In",
             text: "The game page shows your save states. Tap one and the game starts right there."),
        Item(symbol: "magnifyingglass", color: .indigo, title: "Find Anything",
             text: "The magnifier on Home (\u{2318}K) finds games, settings and commands from a few letters. The library search understands engine:mz, status:playing, tag:, rating:4 and is:unplayed."),
        Item(symbol: "wand.and.stars", color: .pink, title: "Smart Collections, Tags and Ratings",
             text: "Save a search as a collection that fills itself. Rate and tag games, group the library, choose small covers or banners, and edit many games at once."),
        Item(symbol: "rectangle.portrait.on.rectangle.portrait.fill", color: .purple, title: "In-Game Menu and Loading",
             text: "Every engine's menu wears the game's art and colour, and games load behind their own picture."),
        Item(symbol: "square.and.arrow.down.on.square.fill", color: .teal, title: "Saves and Media",
             text: "RPG Maker saves show their play time and party. Swipe through a game's pictures, or start a slideshow."),
        Item(symbol: "arrow.down.circle.fill", color: .blue, title: "Downloads Queue Up",
             text: "Paste several links at once. A lost connection goes on where it stopped."),
        Item(symbol: "record.circle", color: .red, title: "Macros and Video",
             text: "Record button presses in web games and play them back, once or in a loop. Record a video of any game from its menu."),
        Item(symbol: "tv", color: .orange, title: "Screen Effects",
             text: "Scanlines, an old TV, a handheld's grid, a vignette, warmer colours for the night and extra dimming. In the Game Panel under Display."),
        Item(symbol: "checklist", color: .green, title: "Notebook",
             text: "A checklist and notes for each game, on its page and in the in-game menu."),
        Item(symbol: "archivebox.fill", color: .brown, title: "Full Backup",
             text: "Everything except the games in one ZIP: saves, states, play time, layouts, covers, collections and settings. In Settings under Import & Backup."),
        Item(symbol: "mic.fill", color: .cyan, title: "Shortcuts and Siri",
             text: "Play a game, resume the last one, or ask how long you played today. Hidden games never show up there."),
        Item(symbol: "app.badge.fill", color: .mint, title: "Six More App Icons",
             text: "And three new backgrounds. Both are in Settings under Appearance."),
        Item(symbol: "bolt.fill", color: .yellow, title: "Less Work Behind the Games",
             text: "Backgrounds stop while you play, covers are kept ready between starts, importing no longer redraws the whole library, and games find their files faster."),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("What's New").nexDisplay(30).foregroundStyle(NexColor.text)
                    Text("NexPlay \(WhatsNewView.version)").font(NexType.heading).foregroundStyle(NexColor.accentSoft)
                }
                .padding(.top, standalone ? 30 : 8)
                ForEach(items) { item in
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: item.symbol)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 46, height: 46)
                            .background(item.color.gradient, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(NexType.heading).foregroundStyle(NexColor.text)
                            Text(item.text).font(NexType.body).foregroundStyle(NexColor.textSoft)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if standalone {
                    Button {
                        dismiss()
                    } label: {
                        Text("Continue").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(NexPrimaryButtonStyle())
                    .padding(.top, 10)
                }
            }
            .padding(24)
        }
        .background(AppBackground().ignoresSafeArea())
        .navigationTitle(standalone ? "" : "What's New")
        .navigationBarTitleDisplayMode(.inline)
    }
}
