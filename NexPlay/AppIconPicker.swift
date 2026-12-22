import SwiftUI
import UIKit

// 11.0.0: Settings › Appearance › App Icon. The icons are in Assets.xcassets (tools/make_alt_icons.py draws them).

struct AppIconSection: View {
    private static let names = ["", "Aurora", "Ember", "Sunset", "Midnight", "Paper", "Retro"]
    @State private var current = UIApplication.shared.alternateIconName ?? ""
    @State private var problem: String?

    var body: some View {
        if UIApplication.shared.supportsAlternateIcons {
            Section {
                ScrollView(.horizontal) {
                    HStack(spacing: 16) {
                        ForEach(Self.names, id: \.self) { name in button(name) }
                    }
                    .padding(.vertical, 8)
                }
                .scrollIndicators(.hidden)
                if let problem { Text(problem).font(NexType.caption).foregroundStyle(NexColor.warning) }
            } header: {
                Text("App Icon")
            }
        }
    }

    private func button(_ name: String) -> some View {
        let file = name.isEmpty ? "" : "AppIcon-" + name
        let selected = current == file
        return Button { choose(file) } label: {
            VStack(spacing: 7) {
                Group {
                    if let image = name.isEmpty ? AppIconImage.image : UIImage(named: "IconPreview-" + name) {
                        Image(uiImage: image).resizable()
                    } else {
                        NexColor.surfaceRaised
                    }
                }
                .frame(width: 66, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(selected ? NexColor.accentSoft : Color.white.opacity(0.12), lineWidth: selected ? 3 : 1))
                Text(name.isEmpty ? "Nebula" : name)
                    .font(NexType.caption)
                    .foregroundStyle(selected ? NexColor.accentSoft : NexColor.textSoft)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func choose(_ file: String) {
        guard file != current else { return }
        NexHaptics.selection()
        UIApplication.shared.setAlternateIconName(file.isEmpty ? nil : file) { error in
            Task { @MainActor in
                if let error {
                    problem = "iOS didn't change the icon: \(error.localizedDescription)"
                    AppLog.log("app icon: \(error.localizedDescription)")
                } else {
                    problem = nil
                    current = file
                }
            }
        }
    }
}
