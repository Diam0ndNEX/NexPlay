import SwiftUI
import UIKit

// 9.1.0: "From Game Folder" rebuilt. iOS's Files picker can't see NexPlay's game folders (they live in the app's
// private Application Support), so this sheet is the way to pick a cover from inside a game. It has three views:
// Suggested (title screens, icons, pictures, the biggest images), All Images (search by name) and Folders (browse the
// game's own folder tree). RPG Maker MV/MZ encrypted images (.rpgmvp / .png_) are decrypted with the game's key.
// Tapping an image opens a preview with "Use as Cover".

/// One image file inside a game folder.
struct GameImageFile: Identifiable, Hashable, Sendable {
    let url: URL
    /// Path from the game folder, with "/" separators.
    let relative: String
    let bytes: Int
    let encrypted: Bool
    var id: String { relative }
    var name: String { url.lastPathComponent }
    var folder: String { (relative as NSString).deletingLastPathComponent }
}

/// Every image in a game folder, found once off the main thread.
struct GameImageIndex: Sendable {
    let images: [GameImageFile]
    let suggested: [GameImageFile]
    /// Image count per folder path ("" = the game folder), counting images in that folder only.
    let countByFolder: [String: Int]
    let truncated: Bool

    static let plainExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "bmp", "heic"]
    static let encryptedExtensions: Set<String> = ["rpgmvp", "png_"]
    /// Files looked at at most (a big Windows game has tens of thousands).
    static let maxFiles = 40_000
    static let maxImages = 6_000

    static func build(root: URL, canDecrypt: Bool) -> GameImageIndex {
        let fm = FileManager.default
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return GameImageIndex(images: [], suggested: [], countByFolder: [:], truncated: false)
        }
        var images: [GameImageFile] = []
        var counts: [String: Int] = [:]
        var seen = 0
        var truncated = false
        for case let url as URL in walker {
            seen += 1
            if seen > maxFiles || images.count >= maxImages { truncated = true; break }
            let ext = url.pathExtension.lowercased()
            let encrypted = encryptedExtensions.contains(ext)
            guard plainExtensions.contains(ext) || (encrypted && canDecrypt) else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            let size = values?.fileSize ?? 0
            if size < 64 { continue }
            let full = url.resolvingSymlinksInPath().standardizedFileURL.path
            var relative = full.hasPrefix(base) ? String(full.dropFirst(base.count)) : url.lastPathComponent
            while relative.hasPrefix("/") { relative.removeFirst() }
            let file = GameImageFile(url: url, relative: relative, bytes: size, encrypted: encrypted)
            images.append(file)
            counts[file.folder, default: 0] += 1
        }
        images.sort { $0.relative.localizedStandardCompare($1.relative) == .orderedAscending }
        return GameImageIndex(images: images, suggested: suggest(images), countByFolder: counts, truncated: truncated)
    }

    /// Title screens, icons, key art and pictures first, then the biggest remaining images (likely backgrounds).
    private static func suggest(_ images: [GameImageFile]) -> [GameImageFile] {
        let strong = ["titles1/", "title", "cover", "icon", "logo", "keyart", "key_art", "banner", "header",
                      "main_menu", "mainmenu", "splash", "thumbnail", "capsule", "poster"]
        let medium = ["pictures/", "parallaxes/", "cg/", "ev/", "event", "gallery", "bg/", "backgrounds/", "gui/"]
        func score(_ file: GameImageFile) -> Int {
            let path = file.relative.lowercased()
            if strong.contains(where: { path.contains($0) }) { return 2 }
            if medium.contains(where: { path.contains($0) }) { return 1 }
            return 0
        }
        // Tiny files are sprites, tiles and buttons.
        let usable = images.filter { $0.bytes >= 6_000 }
        let ranked = usable.sorted { lhs, rhs in
            let a = score(lhs)
            let b = score(rhs)
            if a != b { return a > b }
            return lhs.bytes > rhs.bytes
        }
        return Array(ranked.prefix(60))
    }

    /// The folders directly inside `folder` that hold images somewhere below them, with their image counts.
    func subfolders(of folder: String) -> [(name: String, path: String, count: Int)] {
        let prefix = folder.isEmpty ? "" : folder + "/"
        var totals: [String: Int] = [:]
        for (path, count) in countByFolder where !path.isEmpty {
            guard path.hasPrefix(prefix) else { continue }
            let rest = path.dropFirst(prefix.count)
            guard let first = rest.split(separator: "/").first else { continue }
            totals[String(first), default: 0] += count
        }
        return totals
            .map { (name: $0.key, path: prefix + $0.key, count: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func images(in folder: String) -> [GameImageFile] {
        images.filter { $0.folder == folder }
    }
}

/// Loads images from a game folder (plain or RPG Maker encrypted) and keeps small thumbnails.
final class GameImageLoader: @unchecked Sendable {
    let key: [UInt8]?
    private let cache = NSCache<NSString, UIImage>()

    init(key: [UInt8]?) {
        self.key = key
        cache.countLimit = 400
    }

    func full(_ file: GameImageFile) -> UIImage? {
        RPGMakerCrypto.image(at: file.url, key: key)
    }

    func thumbnail(_ file: GameImageFile) -> UIImage? {
        let cacheKey = file.relative as NSString
        if let hit = cache.object(forKey: cacheKey) { return hit }
        guard let image = full(file) else { return nil }
        let small = image.preparingThumbnail(of: CGSize(width: 260, height: 260)) ?? image
        cache.setObject(small, forKey: cacheKey)
        return small
    }
}

enum GameFolderTab: String, CaseIterable, Identifiable {
    case suggested = "Suggested"
    case all = "All Images"
    case folders = "Folders"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .suggested: return "sparkles"
        case .all: return "photo.stack"
        case .folders: return "folder"
        }
    }
}

/// The sheet behind Game Settings › Cover › From Game Folder.
struct GameFolderCoverPicker: View {
    @Environment(\.dismiss) private var dismiss
    let game: Game
    let onPicked: () -> Void

    @State private var index: GameImageIndex?
    @State private var loader: GameImageLoader?
    @State private var tab: GameFolderTab = .suggested
    @State private var search = ""
    @State private var previewing: GameImageFile?

    var body: some View {
        NavigationStack {
            Group {
                if let index, let loader {
                    content(index, loader)
                } else {
                    VStack(spacing: 14) {
                        ProgressView()
                        Text("Looking through the game folder…")
                            .font(NexType.label)
                            .foregroundStyle(NexColor.textSoft)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(AppBackground().ignoresSafeArea())
            .navigationTitle("Cover From Game")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { SheetCloseButton { dismiss() } }
            }
            .navigationDestination(for: String.self) { folder in
                if let index, let loader {
                    GameFolderPage(index: index, loader: loader, folder: folder, gameName: game.name) { previewing = $0 }
                }
            }
        }
        .sheet(item: $previewing) { file in
            if let loader {
                GameImagePreview(file: file, loader: loader) { image in
                    CoverStore.setCover(image, for: game)
                    NexHaptics.success()
                    onPicked()
                    previewing = nil
                    dismiss()
                }
            }
        }
        .task {
            let target = game
            let root = Paths.folder(for: target)
            let key = RPGMakerCrypto.key(for: target)
            let built = await Task.detached(priority: .userInitiated) {
                GameImageIndex.build(root: root, canDecrypt: key != nil)
            }.value
            loader = GameImageLoader(key: key)
            index = built
            AppLog.log("cover: game folder has \(built.images.count) image(s)\(built.truncated ? " (stopped early)" : "")")
        }
    }

    @ViewBuilder
    private func content(_ index: GameImageIndex, _ loader: GameImageLoader) -> some View {
        if index.images.isEmpty {
            emptyState
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: NexMetrics.spacingL) {
                    summary(index)
                    tabPicker
                    switch tab {
                    case .suggested:
                        if index.suggested.isEmpty {
                            note("No big images here. Try All Images or Folders.")
                        } else {
                            GameImageGrid(files: index.suggested, loader: loader, large: true) { previewing = $0 }
                        }
                    case .all:
                        searchField
                        let found = filtered(index.images)
                        if found.isEmpty {
                            note("No image name contains “\(search)”.")
                        } else {
                            GameImageGrid(files: Array(found.prefix(600)), loader: loader, large: false) { previewing = $0 }
                            if found.count > 600 {
                                note("Showing 600 of \(found.count). Search by name to narrow it down.")
                            }
                        }
                    case .folders:
                        GameFolderList(index: index, folder: "")
                        let here = index.images(in: "")
                        if !here.isEmpty {
                            NexSectionHeader(title: "In the Game Folder", symbol: "photo")
                            GameImageGrid(files: here, loader: loader, large: false) { previewing = $0 }
                        }
                    }
                }
                .padding(NexMetrics.spacingL)
            }
            .scrollDismissesKeyboard(.immediately)
        }
    }

    private func summary(_ index: GameImageIndex) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox.fill")
                .font(.title2)
                .foregroundStyle(NexColor.accent)
                .frame(width: 44, height: 44)
                .background(NexColor.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(game.name).font(NexType.heading).foregroundStyle(NexColor.text).lineLimit(1)
                Text(summaryLine(index)).font(NexType.caption).foregroundStyle(NexColor.textSoft)
            }
            Spacer(minLength: 0)
        }
        .nexCard(padding: NexMetrics.spacingM)
    }

    private func summaryLine(_ index: GameImageIndex) -> String {
        let folders = Set(index.images.map(\.folder)).count
        var line = "\(index.images.count) image\(index.images.count == 1 ? "" : "s") in \(folders) folder\(folders == 1 ? "" : "s")"
        if index.images.contains(where: \.encrypted) { line += " · encrypted images unlocked" }
        if index.truncated { line += " · very big game, list shortened" }
        return line
    }

    private var tabPicker: some View {
        Picker("View", selection: $tab) {
            ForEach(GameFolderTab.allCases) { item in
                Label(item.rawValue, systemImage: item.symbol).tag(item)
            }
        }
        .pickerStyle(.segmented)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(NexColor.textSoft)
            TextField("Search image names", text: $search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(NexColor.textSoft)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(NexColor.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func filtered(_ images: [GameImageFile]) -> [GameImageFile] {
        let query = search.trimmingCharacters(in: .whitespaces)
        if query.isEmpty { return images }
        return images.filter { $0.relative.localizedCaseInsensitiveContains(query) }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(NexType.caption)
            .foregroundStyle(NexColor.textSoft)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, NexMetrics.spacingM)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.badge.exclamationmark")
                .font(.system(size: 44))
                .foregroundStyle(NexColor.textSoft)
            Text("No pictures found")
                .font(NexType.heading)
                .foregroundStyle(NexColor.text)
            Text("This game keeps its images packed inside its own files (common for Unity and other PC games), so there is nothing to pick here. Use From Photos or From Files instead.")
                .font(NexType.body)
                .foregroundStyle(NexColor.textSoft)
                .multilineTextAlignment(.center)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One folder of the game: its subfolders, then its images.
struct GameFolderPage: View {
    let index: GameImageIndex
    let loader: GameImageLoader
    let folder: String
    let gameName: String
    let onPick: (GameImageFile) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NexMetrics.spacingL) {
                Text(folder)
                    .font(NexType.caption)
                    .foregroundStyle(NexColor.textSoft)
                    .lineLimit(2)
                    .truncationMode(.head)
                GameFolderList(index: index, folder: folder)
                let here = index.images(in: folder)
                if !here.isEmpty {
                    NexSectionHeader(title: "\(here.count) Image\(here.count == 1 ? "" : "s")", symbol: "photo")
                    GameImageGrid(files: here, loader: loader, large: false, onPick: onPick)
                }
            }
            .padding(NexMetrics.spacingL)
        }
        .background(AppBackground().ignoresSafeArea())
        .navigationTitle((folder as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The subfolders of a folder as rows that push the folder's page.
struct GameFolderList: View {
    let index: GameImageIndex
    let folder: String

    var body: some View {
        let folders = index.subfolders(of: folder)
        if !folders.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(folders.enumerated()), id: \.element.path) { position, item in
                    NavigationLink(value: item.path) {
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(NexColor.accent)
                                .frame(width: 26)
                            Text(item.name)
                                .font(NexType.body)
                                .foregroundStyle(NexColor.text)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text("\(item.count)")
                                .font(NexType.number)
                                .foregroundStyle(NexColor.textSoft)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NexColor.textSoft)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if position < folders.count - 1 {
                        Rectangle().fill(NexColor.stroke).frame(height: 0.5).padding(.leading, 52)
                    }
                }
            }
            .background(NexColor.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

/// A grid of image tiles with their file names.
struct GameImageGrid: View {
    let files: [GameImageFile]
    let loader: GameImageLoader
    let large: Bool
    let onPick: (GameImageFile) -> Void

    var body: some View {
        let minimum: CGFloat = large ? 150 : 104
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 12)], spacing: 14) {
            ForEach(files) { file in
                Button { onPick(file) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        GameImageTile(file: file, loader: loader)
                        Text(file.name)
                            .font(NexType.caption)
                            .foregroundStyle(NexColor.textSoft)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .buttonStyle(PressScaleStyle())
                .hoverEffect(.lift)
            }
        }
    }
}

/// A square thumbnail decoded off the main thread (plain or RPG Maker encrypted).
struct GameImageTile: View {
    let file: GameImageFile
    let loader: GameImageLoader
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        NexColor.surface
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().interpolation(.medium).scaledToFill()
                } else if failed {
                    Image(systemName: "photo").foregroundStyle(NexColor.textSoft)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .overlay(alignment: .topTrailing) {
                if file.encrypted {
                    Image(systemName: "lock.open.fill")
                        .font(.caption2)
                        .padding(5)
                        .background(.ultraThinMaterial, in: Circle())
                        .padding(5)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(NexColor.stroke, lineWidth: 0.5))
            .task(id: file.relative) {
                let target = file
                let source = loader
                let result = await Task.detached(priority: .utility) { source.thumbnail(target) }.value
                image = result
                failed = result == nil
            }
    }
}

/// A big preview of one image with "Use as Cover".
struct GameImagePreview: View {
    @Environment(\.dismiss) private var dismiss
    let file: GameImageFile
    let loader: GameImageLoader
    let onUse: (UIImage) -> Void
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: NexMetrics.spacingL) {
                Group {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .interpolation(.medium)
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    } else if failed {
                        VStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                            Text("This image can't be opened.").font(NexType.body)
                        }
                        .foregroundStyle(NexColor.textSoft)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(alignment: .leading, spacing: 4) {
                    Text(file.name).font(NexType.heading).foregroundStyle(NexColor.text).lineLimit(1)
                    Text(details).font(NexType.caption).foregroundStyle(NexColor.textSoft).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    if let image { onUse(image) }
                } label: {
                    Label("Use as Cover", systemImage: "checkmark.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(NexPrimaryButtonStyle())
                .disabled(image == nil)
            }
            .padding(NexMetrics.spacingL)
            .background(AppBackground().ignoresSafeArea())
            .navigationTitle("Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { SheetCloseButton { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .task {
            let target = file
            let source = loader
            let result = await Task.detached(priority: .userInitiated) { source.full(target) }.value
            image = result
            failed = result == nil
        }
    }

    private var details: String {
        var parts: [String] = []
        if let image {
            parts.append("\(Int(image.size.width * image.scale)) × \(Int(image.size.height * image.scale))")
        }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(file.bytes), countStyle: .file))
        let folder = file.folder
        parts.append(folder.isEmpty ? "game folder" : folder)
        return parts.joined(separator: " · ")
    }
}
