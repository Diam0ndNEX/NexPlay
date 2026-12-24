import SwiftUI
import UIKit
import ImageIO

// 11.0.0: game art. Three sizes: small covers for cards (memory + a file cache, so the library doesn't unpack and
// decrypt every title screen again at each start), one large picture for heroes, and the colour a cover is known by.

/// Small covers on disk: Caches/NexCovers/<game id>.jpg|png. iOS may empty Caches; they are made again.
enum CoverDisk {
    static let side: CGFloat = 600
    private static let folder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("NexCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static func url(_ id: UUID, _ ext: String) -> URL { folder.appendingPathComponent("\(id.uuidString).\(ext)") }

    static func read(_ id: UUID) -> UIImage? {
        for ext in ["png", "jpg"] {
            if let image = UIImage(contentsOfFile: url(id, ext).path) { return image.preparingForDisplay() ?? image }
        }
        return nil
    }

    static func write(_ image: UIImage, for id: UUID) {
        // Pixel art and pictures with see-through parts stay PNG; photos and title screens are far smaller as JPEG.
        let alpha = image.cgImage?.alphaInfo
        let opaque = alpha == CGImageAlphaInfo.none || alpha == .noneSkipLast || alpha == .noneSkipFirst
        let large = max(image.size.width, image.size.height) >= 300
        if opaque, large, let data = image.jpegData(compressionQuality: 0.86) {
            try? data.write(to: url(id, "jpg"), options: .atomic)
        } else if let data = image.pngData() {
            try? data.write(to: url(id, "png"), options: .atomic)
        }
    }

    static func forget(_ id: UUID) {
        for ext in ["png", "jpg"] { try? FileManager.default.removeItem(at: url(id, ext)) }
    }
}

/// The large picture of a game (Home's hero, the Activity recap). A handful are kept.
enum HeroCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 6
        return cache
    }()

    static func cached(_ id: UUID) -> UIImage? { cache.object(forKey: id.uuidString as NSString) }

    static func load(_ game: Game) async -> UIImage? {
        if let image = cached(game.id) { return image }
        let target = game
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let image = GameArt.hero(for: target) else { return nil }
            let side = max(image.size.width, image.size.height) * image.scale
            guard side > 1600 else { return image.preparingForDisplay() ?? image }
            let factor = 1600 / side
            return image.preparingThumbnail(of: CGSize(width: image.size.width * factor, height: image.size.height * factor)) ?? image
        }.value
        if let image { cache.setObject(image, forKey: game.id.uuidString as NSString) }
        return image
    }

    static func letGo() { cache.removeAllObjects() }
    static func forget(_ id: UUID) { cache.removeObject(forKey: id.uuidString as NSString) }
}

/// A game's art filling whatever frame it gets, or the engine's placeholder.
struct GameArtFill: View {
    let game: Game
    var large = false
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image = image ?? HeroCache.cached(game.id) ?? CoverCache.cached(for: game), large, max(image.size.width, image.size.height) < 500 {
                    SmallArtBackdrop(image: image).transition(.opacity)
                } else if let image = image ?? HeroCache.cached(game.id) ?? CoverCache.cached(for: game) {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(image.size.width < 240 ? .none : .high)
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    NexPlaceholderCover(title: "", engine: game.engine, compact: true, bare: true)
                }
            }
            .clipped()
            .task(id: game.id) { await load() }
            .onReceive(NotificationCenter.default.publisher(for: CoverCache.changed)) { note in
                guard (note.object as? UUID) == game.id else { return }
                Task { @MainActor in await load() }
            }
            .accessibilityHidden(true)
    }

    private func load() async {
        image = large ? await HeroCache.load(game) : await CoverCache.load(for: game)
    }
}

/// 12.4.0: an icon as a large picture: its colours as a soft ground and the icon itself, sharp, on the right.
/// Blown up over a whole iPad it was a wall of squares.
struct SmallArtBackdrop: View {
    let image: UIImage
    /// false: only the colours (the game page, whose cards cover the right side).
    var showsIcon = true

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.height * 0.56, geo.size.width * 0.34, 320)
            ZStack(alignment: .trailing) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    // 12.4.1: not opaque: see-through icons left blocks of colour at their edges.
                    .blur(radius: 50)
                    .background(NexColor.dark(.ground))
                    .overlay(Color.black.opacity(0.18))
                    .clipped()
                if showsIcon, geo.size.width > 560 {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(image.size.width * 3 < side ? .none : .high)
                        .scaledToFit()
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: side * 0.16, style: .continuous))
                        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
                        .padding(.trailing, geo.size.width * 0.09)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

// MARK: - Colour

/// The colour a picture is known by: the strongest saturated hue, lifted enough to read on a dark ground.
enum ArtColor {
    private static let lock = NSLock()
    private static var known: [UUID: NexRGB] = [:]

    static func cached(_ id: UUID) -> NexRGB? {
        lock.lock(); defer { lock.unlock() }
        return known[id]
    }

    static func forget(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        known[id] = nil
    }

    static func of(_ game: Game) async -> NexRGB? {
        if let color = cached(game.id) { return color }
        guard let image = await CoverCache.load(for: game) else { return nil }
        let color = await Task.detached(priority: .utility) { dominant(image) }.value
        if let color { store(color, game.id) }
        return color
    }

    private static func store(_ color: NexRGB, _ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        known[id] = color
    }

    static func dominant(_ image: UIImage) -> NexRGB? {
        guard let source = image.cgImage else { return nil }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        // 24 hue buckets weighted by saturation and brightness; greys only count when nothing else is there.
        var weight = [Double](repeating: 0, count: 24)
        var sum = [(Double, Double, Double)](repeating: (0, 0, 0), count: 24)
        for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] > 128 {
            let r = Double(pixels[index]) / 255, g = Double(pixels[index + 1]) / 255, b = Double(pixels[index + 2]) / 255
            let high = max(r, g, b), low = min(r, g, b), span = high - low
            guard high > 0.15, span > 0.08 else { continue }
            var hue: Double
            if high == r { hue = (g - b) / span } else if high == g { hue = 2 + (b - r) / span } else { hue = 4 + (r - g) / span }
            hue = (hue / 6).truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
            let bucket = min(23, Int(hue * 24))
            let amount = (span / high) * high
            weight[bucket] += amount
            sum[bucket].0 += r * amount
            sum[bucket].1 += g * amount
            sum[bucket].2 += b * amount
        }
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[best] > 1 else { return nil }
        let w = weight[best]
        var color = NexRGB(red: sum[best].0 / w, green: sum[best].1 / w, blue: sum[best].2 / w)
        let peak = max(color.red, color.green, color.blue)
        if peak < 0.62, peak > 0 {
            let lift = 0.62 / peak
            color = NexRGB(red: color.red * lift, green: color.green * lift, blue: color.blue * lift)
        }
        return color
    }
}

/// Reads a game's art colour into a binding; the engine's accent until it is known.
struct ArtTintReader: ViewModifier {
    let game: Game?
    @Binding var tint: Color?

    func body(content: Content) -> some View {
        content.task(id: game?.id) {
            guard let game else { tint = nil; return }
            if let known = ArtColor.cached(game.id) {
                tint = Color(uiColor: known.uiColor)
                return
            }
            let color = await ArtColor.of(game)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.6)) { tint = color.map { Color(uiColor: $0.uiColor) } ?? game.engine.accent }
        }
    }
}
