import CryptoKit
import Network
import QuartzCore
import SwiftUI
import UIKit

// 11.2.0: Test Link (Settings › Diagnostics): lets Claude test NexPlay from a browser in the same Wi-Fi. A small page on
// port 8300 can see NexPlay's screen, start and quit games, press keys, read the logs, add a game from a link and turn on
// JIT. Off until the player turns it on. Every browser is allowed once, on this device; without its key nothing answers.
// It can't delete games or saves, change settings or see hidden games, and it reaches only NexPlay, not the device.

extension SettingsKey {
    static let testLink = "testLink"
    /// SHA-256 of the keys of allowed browsers: [hash: name].
    static let testLinkKeys = "testLinkKeys"
}

/// What the running game gives the link; every engine sets it when it starts.
@MainActor
enum TestLinkGame {
    static var press: ((PadKey, Bool) -> Void)?
    static var quit: (() -> Void)?
    /// 12.1.0: a tap at a place of the game's picture, 0...1 from the left and from the top.
    static var tap: ((CGPoint) -> Void)?
    /// 12.2.2: runs JavaScript in the game and gives its value as text (web games, NW.js games on the Windows engine).
    static var script: ((String) async -> String)?

    static func clear() {
        press = nil
        quit = nil
        tap = nil
        script = nil
    }
}

@MainActor
final class TestLink: ObservableObject {
    static let shared = TestLink()
    static let port: UInt16 = 8300

    @Published private(set) var running = false
    @Published private(set) var problem: String?
    @Published private(set) var lastUse: Date?
    @Published private(set) var browsers: [String: String] = UserDefaults.standard.dictionary(forKey: SettingsKey.testLinkKeys) as? [String: String] ?? [:]

    private var listener: NWListener?
    private var asking = false
    private var keys: Task<Void, Never>?
    private var watching = false

    private init() {}

    /// At launch and whenever the switch changes.
    func apply() {
        let on = UserDefaults.standard.bool(forKey: SettingsKey.testLink)
        if !watching {
            watching = true
            // iOS closes the port while NexPlay is in the background. Closed there, opened when it comes back: closing and
            // opening in one go (11.2.0) found the port still taken at every launch.
            NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in TestLink.shared.stop() }
            }
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in TestLink.shared.apply() }
            }
        }
        if on { start() } else { stop() }
    }

    func forgetBrowsers() {
        browsers = [:]
        UserDefaults.standard.removeObject(forKey: SettingsKey.testLinkKeys)
        AppLog.log("test link: all browsers removed")
    }

    private func start() {
        guard listener == nil, let port = NWEndpoint.Port(rawValue: TestLink.port) else { return }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.prohibitedInterfaceTypes = [.cellular]
        do {
            let made = try NWListener(using: parameters, on: port)
            made.stateUpdateHandler = { [weak made] state in
                Task { @MainActor in
                    let link = TestLink.shared
                    guard let made, link.listener === made else { return }
                    switch state {
                    case .ready:
                        link.running = true
                        link.problem = nil
                    case .failed(let error):
                        link.running = false
                        link.problem = error.localizedDescription
                        link.listener = nil
                        AppLog.log("test link: \(error.localizedDescription), trying again")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            if UIApplication.shared.applicationState != .background { TestLink.shared.apply() }
                        }
                    default: break
                    }
                }
            }
            made.newConnectionHandler = { connection in LinkConnection(connection).start() }
            listener = made
            made.start(queue: DispatchQueue(label: "nexplay.testlink"))
            AppLog.log("test link: on, port \(TestLink.port)")
        } catch {
            problem = error.localizedDescription
        }
    }

    /// The screen stays on while the link is used, and for ten minutes after.
    private func noteUse() {
        let now = Date()
        lastUse = now
        UIApplication.shared.isIdleTimerDisabled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 600) {
            if TestLink.shared.lastUse == now && NexPlaySession.game == nil { UIApplication.shared.isIdleTimerDisabled = false }
        }
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        running = false
    }

    // MARK: Requests

    struct Answer {
        var status = 200
        var type = "application/json"
        var body = Data()

        static func json(_ value: [String: Any], status: Int = 200) -> Answer {
            Answer(status: status, body: (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data())
        }

        static func problem(_ text: String, status: Int = 400) -> Answer { json(["error": text], status: status) }
    }

    func answer(_ request: LinkRequest) async -> Answer {
        guard request.hostIsDevice else { return .problem("Open the page under this device's address.", status: 403) }
        if request.method == "GET" && request.path == "/" { return Answer(type: "text/html; charset=utf-8", body: Data(TestLinkPage.html.utf8)) }
        // Browsers don't let other websites send this header without asking, and nothing here says yes.
        guard request.headers["x-nex-link"] == "1" else { return .problem("Not from NexPlay's page.", status: 403) }
        let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        if request.method == "POST" && request.path == "/pair" { return await pair(name: body["name"] as? String ?? "") }
        guard let key = request.headers["x-nex-key"], allowed(key) else { return .problem("This browser isn't allowed yet.", status: 401) }
        noteUse()
        switch (request.method, request.path) {
        case ("GET", "/api/status"): return .json(status())
        case ("GET", "/api/games"):
            let games = LibraryFile.visibleGames().map { ["id": $0.id.uuidString, "name": $0.name, "engine": $0.engine.title] as [String: Any] }
            return .json(["games": games])
        case ("GET", "/api/screen"):
            guard let picture = TestLink.screen(request.query["way"] ?? "") else { return .problem("No picture") }
            return Answer(type: "image/jpeg", body: picture)
        case ("GET", "/api/log"): return log(request.query)
        case ("POST", "/api/play"): return play(body["id"] as? String ?? "")
        case ("POST", "/api/quit"):
            guard let quit = TestLinkGame.quit else { return .problem("No game is running, or this engine can only end with NexPlay (closeapp).") }
            AppLog.log("test link: quit the game")
            quit()
            return .json(["ok": true])
        case ("POST", "/api/keys"): return press(body["keys"] as? [String] ?? [])
        case ("POST", "/api/tap"):
            guard let x = body["x"] as? Double, let y = body["y"] as? Double, (0...1).contains(x), (0...1).contains(y) else { return .problem("x and y from 0 to 1.") }
            guard let tap = TestLinkGame.tap else { return .problem("No game is taking taps.") }
            tap(CGPoint(x: x, y: y))
            return .json(["ok": true])
        case ("POST", "/api/script"):
            guard let code = body["code"] as? String, !code.isEmpty else { return .problem("code: JavaScript.") }
            guard let script = TestLinkGame.script else { return .problem("This game has no page to ask.") }
            return .json(["result": await script(code)])
        case ("POST", "/api/answer"): return answer(body["button"] as? String ?? "")
        case ("POST", "/api/jit"):
            AppLog.log("test link: turn on JIT")
            let manager = JITManager.shared
            let ok = await withCheckedContinuation { continuation in manager.enable { continuation.resume(returning: $0) } }
            return .json(["ok": ok, "status": manager.status ?? "", "error": manager.error ?? ""])
        case ("POST", "/api/download"):
            guard let text = body["url"] as? String, let url = URL(string: text), url.scheme == "https" else { return .problem("An https link, please.") }
            guard let store = LibraryStore.current else { return .problem("The library isn't ready.") }
            AppLog.log("test link: download from \(url.host ?? "?")")
            store.importFromLink(url.absoluteString)
            return .json(["ok": true])
        case ("POST", "/api/environment"): return environment(body)
        case ("POST", "/api/closeapp"):
            AppLog.log("test link: close NexPlay")
            AppLog.noteClosing()
            LaunchGuard.forgetStart()
            _ = AppLog.shared.text
            LibraryStore.current?.flushSave()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
            return .json(["ok": true])
        default: return .problem("Unknown request.", status: 404)
        }
    }

    private static func hash(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func allowed(_ key: String) -> Bool {
        let hashed = TestLink.hash(key)
        return browsers.keys.contains { LinkRequest.same($0, hashed) }
    }

    /// The player decides on this device; one question at a time, gone after a minute.
    private func pair(name: String) async -> Answer {
        guard !asking else { return .problem("NexPlay is asking already. Look at the device.", status: 429) }
        asking = true
        defer { asking = false }
        let shown = String(name.filter { $0.isLetter || $0.isNumber || " .-_".contains($0) }.prefix(40))
        let label = shown.isEmpty ? "A browser" : shown
        let yes = await TestLinkQuestion.ask(label)
        AppLog.log("test link: \(label) \(yes ? "allowed" : "refused")")
        guard yes else { return .problem("Not allowed on the device.", status: 403) }
        var random = SystemRandomNumberGenerator()
        let letters = Array("abcdefghijkmnpqrstuvwxyz23456789")
        let key = String((0..<32).map { _ in letters[Int.random(in: 0..<letters.count, using: &random)] })
        browsers[TestLink.hash(key)] = label
        UserDefaults.standard.set(browsers, forKey: SettingsKey.testLinkKeys)
        return .json(["key": key])
    }

    private func status() -> [String: Any] {
        let info = Bundle.main.infoDictionary ?? [:]
        let jit = JITManager.shared
        var result: [String: Any] = [
            "version": info["CFBundleShortVersionString"] as? String ?? "?", "build": info["CFBundleVersion"] as? String ?? "?",
            "ios": DeviceInfo.systemVersion, "model": DeviceInfo.machine, "jit": jit.isActive, "jitTestPassed": jit.testPassed ?? false, "jitError": jit.error ?? "",
            "windows": TestLink.windowList(),
            "windowsEngine": WindowsEngine.summary, "windowsRanThisLaunch": WindowsEngine.ranThisLaunch,
            "freeGB": DeviceInfo.freeDiskGB ?? 0, "keys": TestLinkGame.press != nil,
            "message": LibraryStore.current?.importMessage ?? "",
        ]
        if let alert = TestLink.question() {
            result["question"] = ["title": alert.title ?? "", "text": alert.message ?? "", "buttons": alert.actions.compactMap(\.title)] as [String: Any]
        }
        if let game = NexPlaySession.game, TestLinkGame.quit != nil || TestLinkGame.press != nil {
            result["game"] = ["id": game.id.uuidString, "name": game.name, "seconds": Int(Date().timeIntervalSince(NexPlaySession.started ?? Date()))] as [String: Any]
        }
        return result
    }

    private func play(_ text: String) -> Answer {
        guard let id = UUID(uuidString: text), let game = LibraryFile.visibleGames().first(where: { $0.id == id }) else { return .problem("No such game.") }
        guard TestLinkGame.press == nil && TestLinkGame.quit == nil else { return .problem("A game is running. Quit it first.") }
        guard let state = AppState.current else { return .problem("NexPlay is still starting.") }
        AppLog.log("test link: play \(game.name)")
        state.pendingPlay = id
        return .json(["ok": true])
    }

    /// The question NexPlay shows right now. The link's own question (TestLinkQuestion) is only for the player.
    private static func question() -> UIAlertController? {
        var top = TopController.find()
        while let presenter = top, !(presenter is UIAlertController) { top = presenter.presentingViewController }
        guard let alert = top as? UIAlertController, !(alert is TestLinkAlert) else { return nil }
        return alert
    }

    /// Presses a button of that question. Never one that deletes something.
    private func answer(_ button: String) -> Answer {
        guard let alert = TestLink.question() else { return .problem("NexPlay isn't asking anything.") }
        guard let action = alert.actions.first(where: { $0.title == button }) else { return .problem("Buttons: " + alert.actions.compactMap(\.title).joined(separator: ", ")) }
        guard action.style != .destructive, action.isEnabled else { return .problem("Only the player can choose that, on the device.") }
        AppLog.log("test link: answered \"\(button)\"")
        let dismiss = NSSelectorFromString("_dismissWithAction:")
        guard alert.responds(to: dismiss) else { return .problem("This iOS version doesn't let the link answer.") }
        alert.perform(dismiss, with: action)
        return .json(["ok": true])
    }

    private func press(_ list: [String]) -> Answer {
        guard let steps = LinkRequest.steps(list) else { return .problem("Keys like z, enter, left:500 (milliseconds) or wait:1000.") }
        guard let press = TestLinkGame.press else { return .problem("No game is taking keys.") }
        keys?.cancel()
        keys = Task { @MainActor in
            for step in steps {
                if Task.isCancelled { return }
                let time = UInt64(step.milliseconds) * 1_000_000
                if step.code == 0 {
                    try? await Task.sleep(nanoseconds: time)
                    continue
                }
                let key = PadKey.fromKeyCode(step.code)
                press(key, true)
                try? await Task.sleep(nanoseconds: time)
                press(key, false)
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
        }
        return .json(["ok": true])
    }

    /// Run Options › Environment of one game (Windows games): sets or removes one line.
    private func environment(_ body: [String: Any]) -> Answer {
        guard let store = LibraryStore.current, let id = UUID(uuidString: body["id"] as? String ?? ""),
              LibraryFile.visibleGames().contains(where: { $0.id == id }) else { return .problem("No such game.") }
        let name = body["name"] as? String ?? ""
        let value = body["value"] as? String ?? ""
        guard LinkRequest.isEnvironmentName(name), value.count <= 200, !value.contains(where: { $0.isNewline }) else { return .problem("NAME and a one-line value.") }
        store.mutate(id) { game in
            var options = game.runOptions ?? RunOptions()
            var lines = options.environmentPairs.filter { $0.0 != name }.map { "\($0.0)=\($0.1)" }
            if !value.isEmpty { lines.append("\(name)=\(value)") }
            options.environment = lines.isEmpty ? nil : lines.joined(separator: "\n")
            game.runOptions = options.isEmpty ? nil : options
        }
        AppLog.log("test link: environment \(name) \(value.isEmpty ? "removed" : "set")")
        return .json(["ok": true])
    }

    // MARK: Logs and picture

    private func log(_ query: [String: String]) -> Answer {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let file: URL?
        switch query["name"] ?? "app" {
        case "app":
            _ = AppLog.shared.text   // waits until the lines written so far are in the file
            file = AppLog.shared.fileURL
        case "game": file = GameLog.fileURL
        case "previousgame": file = GameLog.previousFileURL
        case "engine": file = documents.appendingPathComponent("bcd-log.txt")
        case "session": file = TestLink.newest(in: documents.appendingPathComponent("logs"))
        case "unity": file = TestLink.unityLog(documents.appendingPathComponent("wine/drive_c/users"))
        case "own": file = TestLink.ownLog([documents.appendingPathComponent("wine/drive_c/users"), NexPlaySession.game.map { Paths.folder(for: $0) }].compactMap { $0 })
        case "report": return Answer(type: "text/plain; charset=utf-8", body: Data(DeviceInfo.report().utf8))
        default: return .problem("app, game, previousgame, engine, session, unity, own or report")
        }
        guard let file, let text = TestLink.tail(file, bytes: 4_000_000) else { return .problem("That log is empty.", status: 404) }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if let find = query["find"], !find.isEmpty {
            let words = find.lowercased().split(separator: "|").map(String.init)
            lines = lines.filter { line in
                let lower = line.lowercased()
                return words.contains { lower.contains($0) }
            }
        }
        let count = min(max(Int(query["lines"] ?? "") ?? 200, 1), 5000)
        return Answer(type: "text/plain; charset=utf-8", body: Data(lines.suffix(count).joined(separator: "\n").utf8))
    }

    /// 12.1.0: the newest log a game wrote in the last hour, on the Windows drive or in its own folder.
    private static func ownLog(_ roots: [URL]) -> URL? {
        var best: (file: URL, date: Date)?
        for root in roots {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                                                              options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walker {
                if walker.level > 8 { walker.skipDescendants() }
                let name = url.lastPathComponent.lowercased()
                guard name.hasSuffix(".log") || (name.hasSuffix(".txt") && (name.contains("log") || name.contains("error") || name.contains("crash"))),
                      let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let date = values.contentModificationDate, (values.fileSize ?? 0) > 0,
                      Date().timeIntervalSince(date) < 3600, date > (best?.date ?? .distantPast) else { continue }
                best = (url, date)
            }
        }
        return best?.file
    }

    /// The newest Player.log a Unity game wrote on the Windows drive (users/<name>/AppData/LocalLow/<maker>/<game>).
    private static func unityLog(_ users: URL) -> URL? {
        let fm = FileManager.default
        func kids(_ folder: URL) -> [URL] { (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] }
        func date(_ url: URL) -> Date { (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast }
        return kids(users).flatMap { kids($0.appendingPathComponent("AppData/LocalLow")) }.flatMap { kids($0) }
            .map { $0.appendingPathComponent("Player.log") }.filter { fm.fileExists(atPath: $0.path) }.max { date($0) < date($1) }
    }

    private static func newest(in folder: URL) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        return files.max { date($0) < date($1) }
    }

    private static func tail(_ url: URL, bytes: UInt64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        guard size > 0 else { return nil }
        try? handle.seek(toOffset: size > bytes ? size - bytes : 0)
        return (try? handle.readToEnd()).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Everything NexPlay shows, the game's own windows included, at one pixel per point.
    /// `way`: "" picks by itself; "layers", "hierarchy", "game" and "system" are the single ways, to compare them on a device.
    private static func screen(_ way: String) -> Data? {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) else { return nil }
        let windows = shownWindows(scene)
        guard let bounds = windows.first?.screen.bounds else { return nil }
        let picture: UIImage?
        switch way {
        case "system": picture = systemPicture()
        case "game": picture = drawn(bounds) { for window in windows { for view in gameViews(window) { draw(view, window) } } }
        case "hierarchy": picture = drawn(bounds) { for window in windows { window.drawHierarchy(in: window.frame, afterScreenUpdates: false) } }
        default:
            let layers = drawn(bounds) { drawLayers(windows) }
            let system = way.isEmpty && isBlack(layers) ? systemPicture() : nil
            // 12.0.1: a dialog on an empty screen is nearly black too; the system's picture only wins when it shows more.
            picture = system.map { isBlack($0) ? layers : $0 } ?? layers
        }
        return picture?.jpegData(compressionQuality: 0.7)
    }

    private static func shownWindows(_ scene: UIWindowScene) -> [UIWindow] {
        scene.windows.filter { !$0.isHidden && $0.alpha > 0 }.sorted { $0.windowLevel < $1.windowLevel }
    }

    /// The windows from back to front, for the status.
    private static func windowList() -> [String] {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) else { return [] }
        return shownWindows(scene).map { window in
            "\(type(of: window)) level \(Int(window.windowLevel.rawValue)) game pictures \(gameViews(window).count)"
        }
    }

    private static func drawn(_ bounds: CGRect, _ body: () -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in body() }
    }

    /// 11.2.1: drawHierarchy paints a see-through window (touch controls over a game) with a black ground, which hid the game below it.
    /// The back window and windows with a game's picture are drawn that way, windows over them by their layers.
    private static func drawLayers(_ windows: [UIWindow]) {
        for (index, window) in windows.enumerated() {
            let views = gameViews(window)
            if index == 0 || !views.isEmpty {
                window.drawHierarchy(in: window.frame, afterScreenUpdates: false)
            } else if let context = UIGraphicsGetCurrentContext() {
                context.saveGState()
                context.translateBy(x: window.frame.minX, y: window.frame.minY)
                window.layer.render(in: context)
                context.restoreGState()
            }
        }
    }

    private static func draw(_ view: UIView, _ window: UIWindow) {
        view.drawHierarchy(in: view.convert(view.bounds, to: nil).offsetBy(dx: window.frame.minX, dy: window.frame.minY), afterScreenUpdates: false)
    }

    /// Views a game draws into with Metal or OpenGL.
    private static func gameViews(_ view: UIView) -> [UIView] {
        if view.isHidden || view.alpha == 0 { return [] }
        let kind = NSStringFromClass(type(of: view.layer))
        if view.layer is CAMetalLayer || kind.contains("EAGLLayer") { return [view] }
        return view.subviews.flatMap { gameViews($0) }
    }

    /// The whole screen of this app as iOS shows it (UIKit's own function, not public).
    private static func systemPicture() -> UIImage? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_UICreateScreenUIImage") else { return nil }
        typealias Create = @convention(c) () -> Unmanaged<UIImage>?
        guard let full = unsafeBitCast(symbol, to: Create.self)()?.takeRetainedValue() else { return nil }
        let size = full.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in full.draw(in: CGRect(origin: .zero, size: size)) }
    }

    /// Black apart from a few buttons.
    private static func isBlack(_ image: UIImage) -> Bool {
        guard let picture = image.cgImage else { return true }
        let width = 32, height = 24
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let made: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard made else { return false }
        var dark = 0
        for pixel in stride(from: 0, to: pixels.count, by: 4) where Int(pixels[pixel]) + Int(pixels[pixel + 1]) + Int(pixels[pixel + 2]) < 12 { dark += 1 }
        return dark > width * height * 9 / 10
    }

    /// This device's address in the Wi-Fi.
    static var address: String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var next = list
        while let entry = next {
            next = entry.pointee.ifa_next
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.pointee.ifa_name) == "en0" else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let size = socklen_t(text.count)
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &text, size, nil, 0, NI_NUMERICHOST) == 0 { return String(cString: text) }
        }
        return nil
    }
}

/// The link never answers this one (TestLink.question).
final class TestLinkAlert: UIAlertController {}

/// "Allow Chrome on Windows to test NexPlay?" on the device.
@MainActor
enum TestLinkQuestion {
    static func ask(_ name: String) async -> Bool {
        await withCheckedContinuation { continuation in
            var answered = false
            let alert = TestLinkAlert(title: "Allow “\(name)” to test NexPlay?",
                                          message: "It can see NexPlay's screen, start games, press keys, tap in games, answer NexPlay's questions, add games from links and read logs until you remove it in Settings › Diagnostics. Allow it only if you just opened the test page yourself or asked Claude to.",
                                          preferredStyle: .alert)
            func finish(_ yes: Bool) {
                guard !answered else { return }
                answered = true
                continuation.resume(returning: yes)
            }
            alert.addAction(UIAlertAction(title: "Don't Allow", style: .cancel) { _ in finish(false) })
            alert.addAction(UIAlertAction(title: "Allow", style: .default) { _ in finish(true) })
            TopController.present(alert)
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                guard !answered else { return }
                finish(false)
                alert.dismiss(animated: true)
            }
        }
    }
}

/// One request, one answer.
private final class LinkConnection: @unchecked Sendable {
    private let connection: NWConnection
    private var buffer = Data()

    init(_ connection: NWConnection) { self.connection = connection }

    func start() {
        guard case .hostPort(let host, _) = connection.endpoint, LinkRequest.isLocalAddress("\(host)") else {
            connection.cancel()
            return
        }
        connection.start(queue: DispatchQueue(label: "nexplay.testlink.request"))
        connection.queue?.asyncAfter(deadline: .now() + 150) { [connection] in connection.cancel() }
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, complete, error in
            if let data { self.buffer.append(data) }
            switch LinkRequest.parse(self.buffer) {
            case .done(let request):
                Task {
                    let answer = await TestLink.shared.answer(request)
                    self.send(answer)
                }
            case .bad: self.send(.problem("Bad request."))
            case .more:
                if complete || error != nil { self.connection.cancel() } else { self.receive() }
            }
        }
    }

    private func send(_ answer: TestLink.Answer) {
        var head = "HTTP/1.1 \(answer.status) \(answer.status == 200 ? "OK" : "Error")\r\n"
        head += "Content-Type: \(answer.type)\r\nContent-Length: \(answer.body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        head += "X-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\n"
        head += "Content-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src blob:\r\n\r\n"
        connection.send(content: Data(head.utf8) + answer.body, isComplete: true, completion: .contentProcessed { _ in self.connection.cancel() })
    }
}

/// Settings › Diagnostics.
struct TestLinkSection: View {
    @AppStorage(SettingsKey.testLink) private var on = false
    @ObservedObject private var link = TestLink.shared

    var body: some View {
        Section {
            Toggle(isOn: $on) { Label("Test Link", systemImage: "link.badge.plus") }
                .onChange(of: on) { _, _ in link.apply() }
            if on {
                if let address = TestLink.address {
                    LabeledContent("Address") { Text("http://\(address):\(String(TestLink.port))").textSelection(.enabled) }
                } else {
                    Text("Connect this device to Wi-Fi.").foregroundStyle(.secondary)
                }
                if let problem = link.problem { Text(problem).foregroundStyle(.red) }
                ForEach(link.browsers.values.sorted(), id: \.self) { name in Label(name, systemImage: "checkmark.shield") }
                if !link.browsers.isEmpty {
                    Button("Remove All Browsers", role: .destructive) { link.forgetBrowsers() }
                }
            }
        } header: {
            SettingsHeader(title: "Test Link", symbol: "link", color: .teal)
        } footer: {
            Text("Lets Claude test NexPlay from a browser in your Wi-Fi: see NexPlay's screen, start games, press keys, add games from links and read the logs. You allow each browser once, on this device. It can't delete anything or see hidden games. Works while NexPlay is open; turn it off when you don't need it, and in Wi-Fi you don't trust.")
        }
    }
}

enum TestLinkPage {
    static let html = """
    <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>NexPlay Test Link</title>
    <style>body{margin:0;font:15px system-ui;background:#0e0b1a;color:#eee;display:grid;grid-template-columns:minmax(0,1fr) 340px;gap:16px;padding:16px;box-sizing:border-box;height:100vh}
    #screen{max-width:100%;max-height:calc(100vh - 32px);border-radius:12px;background:#000;justify-self:center}aside{overflow:auto;display:flex;flex-direction:column;gap:10px}
    button,input,select{font:inherit;color:inherit;background:#2a2346;border:1px solid #4a3f78;border-radius:9px;padding:8px 11px}button{cursor:pointer}.row{display:flex;gap:8px;flex-wrap:wrap}.row>input,.row>select{flex:1;min-width:0}
    pre{white-space:pre-wrap;word-break:break-word;font:12px ui-monospace,monospace;background:#070510;border-radius:9px;padding:10px;margin:0}</style>
    <img id="screen" alt="NexPlay's screen"><aside><b>NexPlay Test Link</b><div class="row"><button id="connect">Connect</button><button id="live">Live picture</button></div><pre id="status">Not connected</pre>
    <div class="row"><select id="games" aria-label="Game"></select><button id="play">Play</button><button id="quit">Quit</button></div>
    <div class="row"><input id="keys" aria-label="Keys" placeholder="z  left:500  wait:1000  enter"><button id="send">Press</button></div>
    <div class="row"><select id="log" aria-label="Log"><option>app<option>game<option>engine<option>session<option>unity<option>previousgame<option>report</select><input id="find" aria-label="Find" placeholder="find"><button id="read">Read</button></div><pre id="out"></pre></aside>
    <script>
    const $=id=>document.getElementById(id);let key='';try{key=localStorage.getItem('nexKey')||''}catch(e){}
    async function ask(path,body){const r=await fetch(path,{method:body?'POST':'GET',headers:{'X-Nex-Link':'1','X-Nex-Key':key},body:body?JSON.stringify(body):undefined});
      const t=r.headers.get('content-type')||'';if(t.startsWith('image/'))return r.blob();const v=t.startsWith('application/json')?await r.json():await r.text();if(!r.ok)throw new Error(v.error||v);return v}
    const show=v=>{$('out').textContent=typeof v==='string'?v:JSON.stringify(v,null,1);$('out').scrollIntoView({block:'end'})};const run=f=>async()=>{try{show(await f())}catch(e){show('Error: '+e.message)}};
    async function pair(){$('status').textContent='Allow this browser on the device…';const name=(/Edg/.test(navigator.userAgent)?'Edge':/Chrome/.test(navigator.userAgent)?'Chrome':'Browser')+' on '+(navigator.platform||'a computer');
      key=(await ask('/pair',{name})).key;try{localStorage.setItem('nexKey',key)}catch(e){}return refresh()}
    async function refresh(){const s=await ask('/api/status');$('status').textContent=JSON.stringify(s,null,1);const g=(await ask('/api/games')).games;$('games').replaceChildren(...g.map(x=>new Option(x.name+' ('+x.engine+')',x.id)));return s}
    async function shot(way){const b=await ask('/api/screen'+(typeof way==='string'?'?way='+way:''));const old=$('screen').src;$('screen').src=URL.createObjectURL(b);if(old)URL.revokeObjectURL(old);await $('screen').decode();return 'ok'}
    let timer=0;$('live').onclick=()=>{if(timer){clearInterval(timer);timer=0}else timer=setInterval(()=>shot().catch(()=>{}),1000)};
    $('connect').onclick=async()=>{try{key?await refresh().catch(pair):await pair();await shot()}catch(e){$('status').textContent='Error: '+e.message}};
    $('play').onclick=run(()=>ask('/api/play',{id:$('games').value}));$('quit').onclick=run(()=>ask('/api/quit',{}));
    $('send').onclick=run(()=>ask('/api/keys',{keys:$('keys').value.trim().split(/\\s+/)}));
    $('read').onclick=run(()=>ask('/api/log?name='+$('log').value+'&lines=300&find='+encodeURIComponent($('find').value)));
    $('screen').onclick=e=>{const b=$('screen').getBoundingClientRect();run(()=>ask('/api/tap',{x:(e.clientX-b.left)/b.width,y:(e.clientY-b.top)/b.height}))()};
    window.nex={ask,shot,refresh};if(key)refresh().then(shot).catch(()=>{});
    </script></html>
    """
}
