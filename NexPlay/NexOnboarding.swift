import SwiftUI

// 11.0.0: new slides and look.
// 7.6.0 (SPEC-7.0-review D4): one welcome flow for NexPlay 7: three slides, then Setup Center. Skippable, shown once,
// and re-openable from Settings > Advanced > Welcome Tour.

extension SettingsKey {
    /// True once the NexPlay 7 welcome tour was finished or skipped (not a user setting; Reset leaves it).
    static let onboarding7Seen = "onboarding7Seen"
}

struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var showSetup = false

    private struct Slide {
        let symbol: String
        let color: Color
        let title: String
        let lines: [(symbol: String, text: String)]
    }

    // 11.0.0: rewritten for the app as it is now.
    private let slides: [Slide] = [
        Slide(symbol: "gamecontroller.fill", color: .purple, title: "All Your Games, One Place",
              lines: [("plus.circle.fill", "Tap + and pick a ZIP, a folder, an .exe, or paste a download link."),
                      ("cpu", "RPG Maker, Ren'Py, Godot, Flash, Twine, HTML5 and Windows games. NexPlay works out how each one runs."),
                      ("magnifyingglass", "The magnifier on Home finds games, settings and commands.")]),
        Slide(symbol: "clock.arrow.circlepath", color: .teal, title: "Never Lose Your Place",
              lines: [("bolt.fill", "Quick Save and save states work outside the game's own menus."),
                      ("play.rectangle.fill", "A game's page shows its states. Tap one to start right there."),
                      ("externaldrive.fill", "Saves are backed up on their own when you stop playing.")]),
        Slide(symbol: "hand.draw.fill", color: .orange, title: "The Menu in Every Game",
              lines: [("circle.grid.2x2.fill", "Tap the bubble, then the gear: speed, sound, controls, screen effects, cheats and mods."),
                      ("dpad.fill", "Move and resize every button, or connect a controller or keyboard."),
                      ("checklist", "Keep notes and a checklist without leaving the game.")]),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $page) {
                    ForEach(slides.indices, id: \.self) { index in
                        slideView(slides[index]).tag(index)
                    }
                    finalSlide.tag(slides.count)
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                bottomButtons
            }
            .background(AppBackground().ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Skip") { finish() }
                }
            }
            .navigationDestination(isPresented: $showSetup) {
                SetupCenterView()
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) { SheetCloseButton { finish() } }
                    }
            }
        }
        .environment(\.colorScheme, .dark)
        .interactiveDismissDisabled()
    }

    private func slideView(_ slide: Slide) -> some View {
        layout(symbol: slide.symbol, color: slide.color, title: slide.title) {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(slide.lines, id: \.text) { line in
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: line.symbol)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(slide.color)
                            .frame(width: 28)
                        Text(line.text).font(NexType.body).foregroundStyle(NexColor.dark(.text)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var finalSlide: some View {
        layout(symbol: "pc", color: .blue, title: "Windows Games Need Setup") {
            Text("Setup Center has one checklist for the pairing file, LocalDevVPN and JIT. Every other kind of game plays without it.")
                .font(NexType.body)
                .foregroundStyle(NexColor.dark(.text))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func layout<Content: View>(symbol: String, color: Color, title: String, @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Image(systemName: symbol)
                    .font(.system(size: 64, weight: .bold))
                    .foregroundStyle(color.gradient)
                    .padding(.top, 50)
                Text(title)
                    .nexDisplay(32)
                    .foregroundStyle(NexColor.dark(.text))
                    .fixedSize(horizontal: false, vertical: true)
                content()
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 60)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var bottomButtons: some View {
        VStack(spacing: 10) {
            if page < slides.count {
                Button {
                    withAnimation { page += 1 }
                } label: {
                    Text("Next").frame(maxWidth: .infinity)
                }
                .buttonStyle(NexPrimaryButtonStyle())
            } else {
                Button {
                    showSetup = true
                } label: {
                    Text("Open Setup Center").frame(maxWidth: .infinity)
                }
                .buttonStyle(NexPrimaryButtonStyle())
                Button("Start Playing") { finish() }
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .frame(height: 120, alignment: .top)
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: SettingsKey.onboarding7Seen)
        UserDefaults.standard.set(WhatsNewView.version, forKey: SettingsKey.whatsNewSeen)
        dismiss()
    }
}
