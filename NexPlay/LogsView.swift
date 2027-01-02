import SwiftUI

/// 12.6.0: Settings > Logs. The app log and the logs of the last games, with the problems named on top,
/// a filter, search, and one tap to send them.
struct LogsView: View {
    private struct Source: Identifiable, Hashable {
        let id: Int
        let title: String
        let url: URL
    }

    @State private var sources: [Source] = []
    @State private var selected = 0
    @State private var level = LogDigest.Level.info
    @State private var search = ""
    @State private var digest = LogDigest(text: "")
    @State private var text = ""
    @State private var loading = true
    @State private var zip: ShareItem?
    @State private var message = ""

    private var entries: [LogDigest.Entry] { digest.filtered(level: level, search: search, limit: 1500) }

    var body: some View {
        NexList {
            Section {
                Picker("Log", selection: $selected) {
                    ForEach(sources) { Text($0.title).tag($0.id) }
                }
                Picker("Show", selection: $level) {
                    Text("Everything").tag(LogDigest.Level.info)
                    Text("Warnings (\(digest.warningCount))").tag(LogDigest.Level.warning)
                    Text("Errors (\(digest.errorCount))").tag(LogDigest.Level.error)
                }
                .pickerStyle(.segmented)
            }

            if !digest.problems.isEmpty {
                Section("What Went Wrong") {
                    ForEach(digest.problems, id: \.kind) { problem in
                        Button {
                            search = ""
                            level = problem.level
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: problem.level == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(color(problem.level))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(problem.title).font(NexType.label)
                                    Text(problem.advice).font(NexType.caption).foregroundStyle(NexColor.textSoft)
                                }
                                Spacer(minLength: 8)
                                Text("\(problem.count)×").font(NexType.captionStrong).foregroundStyle(NexColor.textSoft)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }

            Section {
                if loading {
                    HStack { ProgressView(); Text("Reading…").foregroundStyle(NexColor.textSoft) }
                } else if entries.isEmpty {
                    Text(digest.entries.isEmpty ? "Nothing logged yet." : "No lines match.")
                        .foregroundStyle(NexColor.textSoft)
                }
                // Newest first: what just happened is what is looked for.
                ForEach(entries.reversed(), id: \.id) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        if !entry.time.isEmpty {
                            Text(entry.time).font(.system(size: 10, design: .monospaced)).foregroundStyle(NexColor.textSoft)
                        }
                        Text(entry.text)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(entry.level == .info ? NexColor.text : color(entry.level))
                            .lineLimit(8)
                    }
                    .contextMenu {
                        Button { UIPasteboard.general.string = "\(entry.time)  \(entry.text)" } label: {
                            Label("Copy Line", systemImage: "doc.on.doc")
                        }
                    }
                }
            } header: {
                Text("Lines, Newest First")
            }
        }
        .searchable(text: $search, prompt: "Search the log")
        .navigationTitle("Logs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { exportZIP() } label: { Label("Send All Logs (ZIP)", systemImage: "doc.zipper") }
                    ShareLink(item: text) { Label("Share This Log", systemImage: "square.and.arrow.up") }
                    Button { UIPasteboard.general.string = text } label: { Label("Copy This Log", systemImage: "doc.on.doc") }
                    Button { Task { await load() } } label: { Label("Reload", systemImage: "arrow.clockwise") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Log actions")
            }
        }
        .sheet(item: $zip) { ActivityView(items: [$0.url]) }
        .alert("Logs", isPresented: Binding(get: { !message.isEmpty }, set: { if !$0 { message = "" } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message)
        }
        .task { await load() }
        .onChange(of: selected) { Task { await load() } }
    }

    private func color(_ level: LogDigest.Level) -> Color {
        level == .error ? NexColor.danger : NexColor.warning
    }

    private func exportZIP() {
        do {
            zip = ShareItem(url: try SelfTest.exportLogsZIP(selfTest: []))
        } catch {
            message = "Couldn't make the ZIP: \(error.localizedDescription)"
        }
    }

    private func load() async {
        var list = [Source(id: 0, title: "App", url: AppLog.shared.fileURL)]
        let games = [GameLog.fileURL] + (1...GameLog.keptPrevious).map { GameLog.olderFileURL($0) }
        for (index, url) in games.enumerated() where FileManager.default.fileExists(atPath: url.path) {
            list.append(Source(id: index + 1, title: index == 0 ? "Last Game" : "Game \(index + 1) Back", url: url))
        }
        sources = list
        guard let source = list.first(where: { $0.id == selected }) else { return }
        _ = AppLog.shared.text
        let url = source.url
        let read = await Task.detached(priority: .userInitiated) { () -> (String, LogDigest) in
            let data = SelfTest.tail(of: url, bytes: 400_000) ?? Data()
            // A cut through a character must not lose the whole log.
            let text = String(decoding: data, as: UTF8.self)
            return (text, LogDigest(text: text))
        }.value
        guard source.id == selected else { return }
        text = read.0
        digest = read.1
        loading = false
    }
}
