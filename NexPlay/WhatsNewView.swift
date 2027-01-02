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

    static let version = "12.6"

    private struct Item: Identifiable {
        let symbol: String
        let color: Color
        let title: String
        let text: String
        var id: String { title }
    }

    // 12.6.0: this version only; older ones are in docs/CHANGELOG.md.
    private let items: [Item] = [
        Item(symbol: "text.magnifyingglass", color: .blue, title: "Logs That Explain Themselves",
             text: "Settings > Advanced > Logs names what went wrong on top, with filters, search and the last five games."),
        Item(symbol: "ladybug.fill", color: .red, title: "Better Problem Reports",
             text: "Report a Problem now includes a picture of the game and a list of what went wrong. Crash reports from iOS are added when they arrive."),
        Item(symbol: "display", color: .purple, title: "Picture Repair for MV Games",
             text: "When iOS resets the graphics, RPG Maker MV games are redrawn instead of staying black."),
        Item(symbol: "speaker.wave.2.fill", color: .orange, title: "Steadier Sound and Graphics",
             text: "Sound no longer restarts over and over, and your place is kept when iOS stops a game."),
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
