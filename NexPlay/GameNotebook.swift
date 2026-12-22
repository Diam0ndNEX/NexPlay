import ReplayKit
import SwiftUI
import UIKit

// 11.0.0: tools every engine's in-game menu shares: the notebook (checklist and notes, the same ones the game page
// shows) and screen recording.

/// The rows of the shared section, for the Game Panel, the native panel and the Windows panel.
struct NexSharedTools: View {
    let game: Game
    /// Closes the menu, so a recording doesn't begin with it.
    let close: () -> Void
    @ObservedObject private var recorder = ClipRecorder.shared
    @State private var showNotebook = false

    var body: some View {
        NexMenuSection("Notebook and Video") {
            NexMenuRow(title: "Notebook", detail: summary, symbol: "checklist", accessory: .chevron) { showNotebook = true }
                .nexSheet(isPresented: $showNotebook, height: 620) { NotebookView(gameID: game.id) }
            NexMenuRow(title: recorder.isRecording ? "Stop Recording" : "Record Video",
                       detail: recorder.isRecording ? "Opens the share sheet with the video" : "Picture and sound of NexPlay, from when this menu closes",
                       symbol: recorder.isRecording ? "stop.circle.fill" : "record.circle", enabled: !recorder.isBusy) {
                close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { recorder.toggle() }
            }
        }
    }

    private var summary: String {
        let current = LibraryStore.current?.game(id: game.id)
        let todo = current?.todo ?? []
        if !todo.isEmpty { return "\(todo.filter(\.done).count) of \(todo.count) done" }
        return (current?.notes ?? "").isEmpty ? "A checklist and notes for this game" : "Notes"
    }
}

/// Checklist and notes of one game.
struct NotebookView: View {
    let gameID: UUID
    @State private var todo: [GameTodo] = []
    @State private var notes = ""
    @State private var text = ""
    @State private var loaded = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ChecklistEditor(items: $todo, text: $text)
                    VStack(alignment: .leading, spacing: 8) {
                        NexMenuEyebrow(text: "Notes")
                        TextEditor(text: $notes)
                            .font(NexType.body)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 160)
                            .padding(10)
                            .background(NexColor.surfaceRaised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .padding(18)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(NexColor.ground.ignoresSafeArea())
            .navigationTitle("Notebook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { SheetCloseButton { dismiss() } } }
        }
        .onAppear {
            guard !loaded, let game = LibraryStore.current?.game(id: gameID) else { return }
            todo = game.todo ?? []
            notes = game.notes ?? ""
            loaded = true
        }
        .onChange(of: todo) { _, list in save { $0.todo = list.isEmpty ? nil : list } }
        .onChange(of: notes) { _, value in save { $0.notes = value.isEmpty ? nil : value } }
    }

    private func save(_ change: (inout Game) -> Void) {
        guard loaded else { return }
        LibraryStore.current?.mutate(gameID, change)
    }
}

struct ChecklistEditor: View {
    @Binding var items: [GameTodo]
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("Add something to do", text: $text)
                    .font(NexType.body)
                    .submitLabel(.done)
                    .onSubmit(add)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(NexColor.surfaceRaised, in: Capsule())
                Button(action: add) { Image(systemName: "plus") }
                    .buttonStyle(NexGlassIconButtonStyle(size: 44))
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Add")
            }
            ForEach(items) { item in
                HStack(spacing: 12) {
                    Button { toggle(item) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(item.done ? NexColor.success : NexColor.textSoft)
                            Text(item.text)
                                .font(NexType.body)
                                .strikethrough(item.done)
                                .foregroundStyle(item.done ? NexColor.textSoft : NexColor.text)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(item.done ? "Done" : "Open")
                    Button { NexMotion.run(NexMotion.snappy) { items.removeAll { $0.id == item.id } } } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(NexColor.textSoft).frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(item.text)")
                }
            }
        }
    }

    private func add() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        NexMotion.run(NexMotion.snappy) { items.append(GameTodo(text: String(trimmed.prefix(200)))) }
        text = ""
    }

    private func toggle(_ item: GameTodo) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        NexHaptics.selection()
        NexMotion.run(NexMotion.snappy) { items[index].done.toggle() }
    }
}

/// Records NexPlay's own screen with ReplayKit (iOS asks for permission) and hands the video to the share sheet.
@MainActor
final class ClipRecorder: ObservableObject {
    static let shared = ClipRecorder()
    @Published private(set) var isRecording = false
    @Published private(set) var isBusy = false

    func toggle() { isRecording ? stop() : start() }

    private func start() {
        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable else {
            NexBanner.show("Screen recording isn't available right now", symbol: "exclamationmark.triangle.fill")
            return
        }
        isBusy = true
        recorder.isMicrophoneEnabled = false
        recorder.startRecording { error in
            Task { @MainActor in
                self.isBusy = false
                if let error {
                    AppLog.log("video: \(error.localizedDescription)")
                    NexBanner.show("The recording didn't start", symbol: "exclamationmark.triangle.fill")
                } else {
                    self.isRecording = true
                    NexBanner.show("Recording. Stop it in the in-game menu", symbol: "record.circle", seconds: 2)
                }
            }
        }
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        isBusy = true
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NexPlay \(Paths.timestamp()).mp4")
        RPScreenRecorder.shared().stopRecording(withOutput: url) { error in
            Task { @MainActor in
                self.isBusy = false
                if let error {
                    AppLog.log("video: \(error.localizedDescription)")
                    NexBanner.show("The video couldn't be saved", symbol: "exclamationmark.triangle.fill")
                    return
                }
                TopController.present(UIActivityViewController(activityItems: [url], applicationActivities: nil))
            }
        }
    }
}
