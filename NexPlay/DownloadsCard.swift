import SwiftUI

// 11.1.0: the downloads over Home and Library: one card for all of them, each with its own progress, Stop and Try Again.

struct DownloadsCard: View {
    @ObservedObject var center: DownloadCenter
    @State private var open = true

    var body: some View {
        if !center.items.isEmpty {
            VStack(spacing: 0) {
                Button { withAnimation(NexMotion.pick(NexMotion.snappy)) { open.toggle() } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(NexColor.accentSoft)
                        Text(center.items.count == 1 ? "1 Download" : "\(center.items.count) Downloads").font(NexType.label)
                        Spacer()
                        Image(systemName: "chevron.down").font(.caption.weight(.bold))
                            .rotationEffect(.degrees(open ? 0 : 180)).foregroundStyle(NexColor.textSoft)
                    }
                    .foregroundStyle(NexColor.text)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(open ? "Folds the list" : "Shows the list")
                if open {
                    let list = VStack(spacing: 0) {
                        ForEach(center.items) { item in
                            Rectangle().fill(NexColor.stroke).frame(height: 1)
                            DownloadRow(item: item, stop: { center.remove(item) }, retry: { center.retry(item) })
                        }
                    }
                    if center.items.count > 4 { ScrollView { list }.frame(height: 260) } else { list }
                }
            }
            .nexGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: false)
            .frame(maxWidth: 460)
            .padding(.horizontal, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

private struct DownloadRow: View {
    @ObservedObject var item: DownloadItem
    let stop: () -> Void
    let retry: () -> Void

    private var failed: Bool { if case .failed = item.state { return true } else { return false } }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.name).font(NexType.captionStrong).foregroundStyle(NexColor.text).lineLimit(1).truncationMode(.middle)
                if item.state == .running {
                    // Without a size from the server the bar stays empty instead of pretending.
                    ProgressView(value: item.fraction ?? 0).tint(NexColor.accent)
                }
                Text(item.detail).font(NexType.caption.monospacedDigit())
                    .foregroundStyle(failed ? NexColor.warning : NexColor.textSoft).lineLimit(failed ? 3 : 1)
            }
            Spacer(minLength: 0)
            if failed {
                Button { retry() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(NexGlassIconButtonStyle(size: 38))
                    .accessibilityLabel("Try \(item.name) again")
            }
            Button {
                NexHaptics.tap()
                stop()
            } label: { Image(systemName: "xmark") }
                .buttonStyle(NexGlassIconButtonStyle(size: 38))
                .accessibilityLabel(failed ? "Remove \(item.name)" : "Stop \(item.name)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
