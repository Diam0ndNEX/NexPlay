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

    static let version = "12.0"

    private struct Item: Identifiable {
        let symbol: String
        let color: Color
        let title: String
        let text: String
        var id: String { title }
    }

    // 12.0.0: this version only; older ones are in docs/CHANGELOG.md.
    private let items: [Item] = [
        Item(symbol: "pc", color: .purple, title: "A New Windows Engine",
             text: "Windows games now run on Wine 12 with a newer DirectX and processor translation. NexPlay builds it from its own copy of the source."),
        Item(symbol: "externaldrive.fill.badge.timemachine", color: .orange, title: "Your Windows Drive Moves Over",
             text: "The first Windows game you start updates the drive to Wine 12, so it takes longer once. Games, saves and settings stay, and the old settings are copied first."),
        Item(symbol: "bolt.horizontal.circle.fill", color: .yellow, title: "JIT Without LocalDevVPN",
             text: "NexPlay makes the connection itself. iOS asks once to add a VPN configuration; it only connects your device to itself."),
        Item(symbol: "computermouse.fill", color: .blue, title: "Scroll Wheel in PC Controls",
             text: "Add a scroll wheel to the PC touch controls, for Windows games and games in the web player."),
        Item(symbol: "hand.raised.fill", color: .green, title: "Nothing Is Sent",
             text: "The Windows engine no longer sends logs or feedback anywhere. You can still share a log yourself."),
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
