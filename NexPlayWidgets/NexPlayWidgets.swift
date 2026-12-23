import SwiftUI
import WidgetKit

// 11.1.0: Home Screen and Lock Screen widgets. They are shortcuts, not live tiles: showing the game's name or play time
// needs an App Group, which the owner's signing profile doesn't grant (docs/OWNER-ANSWERS-7.0.md), and asking for an
// entitlement the profile lacks would stop NexPlay from installing. So nothing here reads NexPlay's data; the links
// (NexLink in LibraryModels.swift) let the app decide.

private enum Link11 {
    static let resume = URL(string: "nexplayapp://continue")!
    static let surprise = URL(string: "nexplayapp://surprise")!
    static let search = URL(string: "nexplayapp://search")!
    static let library = URL(string: "nexplayapp://library")!
}

private struct Moment: TimelineEntry { let date: Date }

private struct OnePicture: TimelineProvider {
    func placeholder(in context: Context) -> Moment { Moment(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (Moment) -> Void) { completion(Moment(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Moment>) -> Void) {
        completion(Timeline(entries: [Moment(date: .now)], policy: .never))
    }
}

private struct Backdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.32, green: 0.16, blue: 0.62), Color(red: 0.10, green: 0.05, blue: 0.24)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color(red: 0.86, green: 0.36, blue: 0.80).opacity(0.5), .clear], center: .bottomTrailing,
                           startRadius: 0, endRadius: 190)
        }
    }
}

private struct ContinueView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "play.fill").font(.title2)
            }
        case .accessoryRectangular:
            HStack(spacing: 8) {
                Image(systemName: "play.circle.fill").font(.title)
                VStack(alignment: .leading) {
                    Text("NexPlay").font(.headline)
                    Text("Continue playing").font(.caption)
                }
                Spacer(minLength: 0)
            }
        case .accessoryInline:
            Label("Continue playing", systemImage: "play.fill")
        default:
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "play.fill")
                    .font(.system(size: 22, weight: .bold))
                    .frame(width: 52, height: 52)
                    .background(.white.opacity(0.18), in: Circle())
                Spacer(minLength: 0)
                Text("Continue").font(.system(.title3, design: .rounded).weight(.bold))
                Text("Your last game").font(.system(.caption, design: .rounded)).opacity(0.75)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

private struct LauncherView: View {
    var body: some View {
        HStack(spacing: 10) {
            tile("Continue", "play.fill", Link11.resume, strong: true)
            tile("Surprise", "dice.fill", Link11.surprise)
            tile("Search", "magnifyingglass", Link11.search)
            tile("Library", "square.grid.2x2.fill", Link11.library)
        }
    }

    private func tile(_ title: String, _ symbol: String, _ url: URL, strong: Bool = false) -> some View {
        Link(destination: url) {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 22, weight: .semibold))
                Text(title).font(.system(.caption, design: .rounded).weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.white.opacity(strong ? 0.26 : 0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

struct ContinueWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NexPlayContinue", provider: OnePicture()) { _ in
            ContinueView()
                .widgetURL(Link11.resume)
                .containerBackground(for: .widget) { Backdrop() }
        }
        .configurationDisplayName("Continue")
        .description("Starts the game you played last.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct LauncherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NexPlayLauncher", provider: OnePicture()) { _ in
            LauncherView()
                .containerBackground(for: .widget) { Backdrop() }
        }
        .configurationDisplayName("NexPlay Shortcuts")
        .description("Continue, a random game, search and the library.")
        .supportedFamilies([.systemMedium])
    }
}

@main
struct NexPlayWidgetBundle: WidgetBundle {
    var body: some Widget {
        ContinueWidget()
        LauncherWidget()
    }
}
