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

    static let version = "11.1"

    private struct Item: Identifiable {
        let symbol: String
        let color: Color
        let title: String
        let text: String
        var id: String { title }
    }

    // 11.1.0: this version only; older ones are in docs/CHANGELOG.md.
    private let items: [Item] = [
        Item(symbol: "shippingbox.fill", color: .purple, title: "Newer Engines",
             text: "RPG Maker XP, VX and VX Ace run on a much newer core: settings files, very large pictures, script order and sound after a phone call. Godot 4.8 and Ren'Py 8.6 join the versions that were there, and Flash games get a new Ruffle."),
        Item(symbol: "gamecontroller.fill", color: .blue, title: "New Touch Controls",
             text: "Five looks, a real D-pad, controls that light up, and easier small buttons. The editor has undo, duplicate and guide lines. Slide Between Buttons lets your thumb roll from one to the next."),
        Item(symbol: "record.circle", color: .red, title: "Macros and Screen Effects Everywhere",
             text: "Now also in RPG Maker XP to 2003 and Windows games, from the in-game menu."),
        Item(symbol: "arrow.down.circle.fill", color: .teal, title: "Downloads Side by Side",
             text: "Three at the same time, also while a game imports. Stop or try again each one by itself."),
        Item(symbol: "hand.draw.fill", color: .orange, title: "Your Own Order",
             text: "Library, sort menu, Arrange by Hand: drag the games where you want them."),
        Item(symbol: "square.grid.2x2.fill", color: .indigo, title: "Widgets",
             text: "Continue your last game from the Home Screen or Lock Screen, or open a random game, search and the library."),
        Item(symbol: "wand.and.stars", color: .pink, title: "Cheat Engine for Web Games",
             text: "The one for Twine, HTML5, Godot and Flash has the new design too."),
        Item(symbol: "memorychip", color: .green, title: "More Room for Games",
             text: "NexPlay lets go of its own pictures while you play."),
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
