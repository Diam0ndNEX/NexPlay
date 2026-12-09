import SwiftUI
import UIKit

// 7.11.0 (SPEC-7.0 8.4): Performance HUD for web-view games. Turned on per game (Game Settings > Show Stats, the game
// menu, the Game Panel's Display tab). 8.3.2: BCD's HUD structure (BCDHUDCore: layouts Pulse, Strip, Tune, Report on a
// small plate in one of six places; nothing animates, never takes touches) with NexPlay's readings. Windows games show
// BCD's own HUD in the same layout (NexBCDHUD), which reads the engine's real frame times and GPU.

extension SettingsKey {
    static let hudCorner = "hudCorner"
    /// 8.3.2: the HUD's layout (`HUDLayout`), replaces hudDetail.
    static let hudLayout = "hudLayout"
    static let hudKeys: [String] = [hudCorner, hudLayout]
}

/// BCD's four finished layouts (BCDHUDLayout 1-4), same names and meaning.
enum HUDLayout: String, CaseIterable, Identifiable {
    case pulse, strip, tune, report, detail

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pulse: return "Pulse"
        case .strip: return "Strip"
        case .tune: return "Tune"
        case .report: return "Report"
        case .detail: return "Detail"
        }
    }

    var summary: String {
        switch self {
        case .pulse: return "One small number: the frame rate. A dot appears only if something is wrong."
        case .strip: return "One line: frame rate, frame time, the game's memory and heat."
        case .tune: return "Three short lines and a 15 second graph: frame rate against its cap and its 1% low, hitches, memory, heat, processor."
        case .report: return "The whole picture for a bug report: engine and size, frame rate against its cap with the 1% low, worst frame, hitches and pacing, a 30 second graph, load, memory, heat, battery and time."
        case .detail: return "Everything Report has plus the game side: scene, renderer, pictures and textures in memory and how close the game is to iOS's memory limit, with a 60 second graph of the frame rate and its 1% low."
        }
    }

    /// BCD's raw value for the same layout (BCDHUDLayout).
    var bcdValue: String {
        switch self {
        case .pulse: return "1"
        case .strip: return "2"
        case .tune: return "3"
        case .report, .detail: return "4"
        }
    }

    static var current: HUDLayout {
        HUDLayout(rawValue: UserDefaults.standard.string(forKey: SettingsKey.hudLayout) ?? "") ?? .tune
    }
}

/// The six places of BCD's HUD (BCDHUDSlot), stored in hudCorner (older values topLeft... still work).
enum HUDPlace: String, CaseIterable, Identifiable {
    case topLeft, top, topRight, bottomLeft, bottom, bottomRight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .topLeft: return "Top Left"
        case .top: return "Top"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottom: return "Bottom"
        case .bottomRight: return "Bottom Right"
        }
    }

    static var current: HUDPlace {
        HUDPlace(rawValue: UserDefaults.standard.string(forKey: SettingsKey.hudCorner) ?? "") ?? .topLeft
    }
}

/// CPU and memory of NexPlay's own process (web content runs in a separate WebKit process, not counted here).
enum PerfSampler {
    static func cpuPercent() -> Double {
        var threads: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let list = threads else { return 0 }
        let threadCount = Int(count)
        var total: Double = 0
        for index in 0..<threadCount {
            var info = thread_basic_info()
            var infoCount = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
            let capacity = Int(infoCount)
            let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
                pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) { raw in
                    thread_info(list[index], thread_flavor_t(THREAD_BASIC_INFO), raw, &infoCount)
                }
            }
            if result == KERN_SUCCESS && (info.flags & TH_FLAGS_IDLE) == 0 {
                total += Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100
            }
        }
        // 8.20.1: task_threads hands over a send right per thread; without giving them back, the once-a-second HUD
        // leaked one port per thread per second until the app's port space ran out on long sessions.
        for index in 0..<threadCount { mach_port_deallocate(mach_task_self_, list[index]) }
        let bytes = vm_size_t(threadCount * MemoryLayout<thread_t>.stride)
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), bytes)
        return total.isFinite ? total : 0
    }

    /// 10.5.13: memory the whole device can still hand out (free + inactive + purgeable pages, as iOS counts it
    /// before it starts closing apps and web processes), read every second. This is the number that moves when a
    /// web game grows, unlike NexPlay's own allowance (os_proc_available_memory) or the fixed RAM size.
    private static let host = mach_host_self()
    static func deviceFreeMB() -> Int? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &stats) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) { raw in
                host_statistics64(host, HOST_VM_INFO64, raw, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pages = UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.purgeable_count)
        return Int(pages * UInt64(vm_kernel_page_size) / 1_048_576)
    }

    static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) { raw in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), raw, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Int(info.phys_footprint / 1_048_576)
    }

    static var thermalText: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Cool"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Too hot"
        @unknown default: return "?"
        }
    }

    static var thermalColor: UIColor {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .systemGreen
        case .fair: return .systemYellow
        case .serious: return .systemOrange
        case .critical: return .systemRed
        @unknown default: return .white
        }
    }
}

/// 10.3.0: what a web game's page reports once a second (PageScripts.stats). Every field is optional: native cores
/// only give a frame rate, pages without PIXI or RPG Maker give no game memory.
struct HUDPageStats {
    var fps: Int?
    /// Average frame time of the second, ms.
    var averageMs: Double?
    /// The 99th percentile frame time (the "1 % low" as a frame rate is 1000 / this).
    var p99Ms: Double?
    var worstMs: Double?
    /// Frames longer than 1.5 frame budgets in the second (visible hitches).
    var janks: Int?
    /// Standard deviation of the frame times: how even the pacing is.
    var spreadMs: Double?
    /// The frame rate the game can reach now: the Power cap, else 60.
    var target: Int?
    var scene: String?
    var width: Int?
    var height: Int?
    var renderer: String?
    /// RPG Maker's picture cache (decoded pictures kept in memory).
    var images: Int?
    var imagesMB: Int?
    /// PIXI textures created from files (BaseTextureCache).
    var textures: Int?
    var texturesMB: Int?
    var canvases: Int?
    var speed: Double?
    /// 10.3.2: counted as the game makes and frees them: GPU textures, 2D canvases, decoded sounds.
    var gpuMB: Int?
    var gpuTextures: Int?
    var canvasMB: Int?
    var audioMB: Int?
    /// 10.3.1: native cores that draw in software (EasyRPG): how long the core took per frame, logic and drawing.
    var workMs: Double?
    var worstWorkMs: Double?

    init(fps: Int? = nil, worstMs: Double? = nil) {
        self.fps = fps
        self.worstMs = worstMs
    }

    init(dictionary d: [String: Any]) {
        func int(_ k: String) -> Int? { (d[k] as? NSNumber)?.intValue }
        func dbl(_ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue }
        fps = int("fps"); averageMs = dbl("avg"); p99Ms = dbl("p99"); worstMs = dbl("worst"); janks = int("jank")
        spreadMs = dbl("sd"); target = int("target"); scene = d["scene"] as? String; width = int("w"); height = int("h")
        renderer = d["gl"] as? String; images = int("img"); imagesMB = int("imgMB"); textures = int("tex")
        texturesMB = int("texMB"); canvases = int("canvases"); speed = dbl("speed")
        gpuMB = int("gpuMB"); gpuTextures = int("gpuTex"); canvasMB = int("c2dMB"); audioMB = int("audioMB")
    }

    /// Pictures the game holds in memory (cache + textures), the part of the web process NexPlay can see.
    var gameMemoryMB: Int? {
        if gpuMB != nil || canvasMB != nil || audioMB != nil {
            return (gpuMB ?? 0) + (canvasMB ?? 0) + (audioMB ?? 0)
        }
        if imagesMB == nil && texturesMB == nil { return nil }
        return (imagesMB ?? 0) + (texturesMB ?? 0)
    }

    var lowFPS: Int? { p99Ms.flatMap { $0 > 0 ? Int((1000 / $0).rounded()) : nil } }

    /// One line for the game log (when the page stops, and on request).
    var logLine: String {
        var parts: [String] = []
        if let fps { parts.append("\(fps) FPS" + (target.map { "/\($0)" } ?? "")) }
        if let low = lowFPS { parts.append("1% low \(low)") }
        if let worstMs { parts.append(String(format: "worst %.0f ms", worstMs)) }
        if let scene { parts.append(scene) }
        if let gpuMB { parts.append("GPU textures \(gpuTextures ?? 0) \(gpuMB) MB") }
        if let canvasMB { parts.append("canvases \(canvasMB) MB") }
        if let audioMB { parts.append("sounds \(audioMB) MB") }
        if let images { parts.append("\(images) pictures \(imagesMB ?? 0) MB") }
        if let textures { parts.append("\(textures) textures \(texturesMB ?? 0) MB") }
        if let width, let height { parts.append("\(width)×\(height)") }
        return parts.joined(separator: " · ")
    }
}

/// The HUD's plate (UIKit, over the game; takes no touches). Call `update` about once a second.
/// 10.3.0: rebuilt. Values are coloured against what they should be (frame rate against the frame cap, frame times
/// against the frame budget, memory against what iOS lets the web process use), Tune and Report show the 1 % low,
/// hitches and pacing, and the new Detail layout adds the game side: scene, pictures and textures in memory, render
/// size and renderer, with a frame-time graph that marks every hitch.
final class PerformanceHUDView: UIView {
    private var labels: [UILabel] = []
    private let dot = UIView()
    private let graph = CAShapeLayer()
    private let graphLow = CAShapeLayer()
    private let graphBase = CAShapeLayer()
    private let graphBase2 = CAShapeLayer()
    private var fpsSamples: [Int] = []
    private var lowSamples: [Int] = []
    private var layoutNow = HUDLayout.tune
    private var showsGraph = false
    private var lineCount = 1
    /// Heights of the shown lines, and after which line the graph sits (nil = at the bottom).
    private var lineHeights: [CGFloat] = []
    private var graphAfter: Int?
    private var plate = CGSize(width: 60, height: 22)
    private var lastTarget = 60
    /// The engine and the game's size, for Report and Detail ("MV · 816×624").
    var context: String?

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static func font(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let base = UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        if let rounded = base.fontDescriptor.withDesign(.rounded) { return UIFont(descriptor: rounded, size: size) }
        return base
    }

    static let good = UIColor(red: 0.45, green: 0.92, blue: 0.55, alpha: 1)
    static let fair = UIColor(red: 1.0, green: 0.84, blue: 0.35, alpha: 1)
    static let bad = UIColor(red: 1.0, green: 0.45, blue: 0.42, alpha: 1)
    static let dim = UIColor(white: 1, alpha: 0.6)
    static let headerColor = UIColor(red: 0.72, green: 0.62, blue: 1.0, alpha: 0.9)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.02, alpha: 0.62)
        layer.cornerRadius = 9
        layer.borderWidth = 1
        layer.borderColor = UIColor(white: 1, alpha: 0.12).cgColor
        clipsToBounds = true
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        dot.layer.cornerRadius = 3
        dot.isHidden = true
        addSubview(dot)
        for line in [graphBase, graphBase2] {
            line.strokeColor = UIColor(white: 1, alpha: 0.16).cgColor
            line.lineWidth = 1
            line.lineDashPattern = [2, 3]
            layer.addSublayer(line)
        }
        graphLow.strokeColor = Self.fair.withAlphaComponent(0.55).cgColor
        graphLow.fillColor = UIColor.clear.cgColor
        graphLow.lineWidth = 1
        layer.addSublayer(graphLow)
        graph.strokeColor = Self.good.cgColor
        graph.fillColor = UIColor.clear.cgColor
        graph.lineWidth = 1.5
        graph.lineJoin = .round
        layer.addSublayer(graph)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func label(_ index: Int) -> UILabel {
        while labels.count <= index {
            let label = UILabel()
            label.numberOfLines = 1
            addSubview(label)
            labels.append(label)
        }
        return labels[index]
    }

    /// Older callers (XP/VX/Ace, 2000/2003, Windows panel): a frame rate and the longest frame.
    func update(fps: Int?, worstMs: Double? = nil) {
        update(page: fps == nil && worstMs == nil ? nil : HUDPageStats(fps: fps, worstMs: worstMs))
    }

    // MARK: Text helpers

    private static func rateColor(_ fps: Int, target: Int) -> UIColor {
        let ratio = Double(fps) / Double(max(1, target))
        if ratio >= 0.92 { return good }
        if ratio >= 0.7 { return fair }
        return bad
    }

    private static func msColor(_ ms: Double, target: Int) -> UIColor {
        let budget = 1000 / Double(max(1, target))
        if ms <= budget * 1.25 { return good }
        if ms <= budget * 2.2 { return fair }
        return bad
    }

    private static func memoryColor(gameMB: Int) -> UIColor {
        if gameMB < 900 { return .white }
        if gameMB < 1500 { return fair }
        return bad
    }

    /// 10.5.14: the whole iPad's RAM: "RAM used X of Y · free Z" (used = RAM size minus what iOS can still hand out).
    private static func deviceLine(free: Int) -> Line {
        let usedMB = max(0, deviceMB - free)
        return Line().add("RAM used", mb(usedMB)).add("of", mb(deviceMB), dim)
            .add("free", mb(free), deviceFreeColor(free))
    }

    private static func deviceFreeColor(_ mb: Int) -> UIColor {
        if mb < 700 { return bad }
        if mb < 1500 { return fair }
        return good
    }

    private static func freeColor(_ mb: Int) -> UIColor {
        if mb < 250 { return bad }
        if mb < 600 { return fair }
        return .white
    }

    /// Key in grey, value in its colour, pieces joined with " · ".
    private final class Line {
        let text = NSMutableAttributedString()
        let size: CGFloat
        init(size: CGFloat = 11) { self.size = size }
        @discardableResult
        func add(_ key: String?, _ value: String, _ color: UIColor = .white, bold: Bool = false) -> Line {
            if text.length > 0 {
                text.append(NSAttributedString(string: "  ", attributes: [.font: PerformanceHUDView.font(size, .regular)]))
            }
            if let key {
                text.append(NSAttributedString(string: key + " ", attributes: [.font: PerformanceHUDView.font(size - 1, .medium),
                                                                               .foregroundColor: PerformanceHUDView.dim]))
            }
            text.append(NSAttributedString(string: value, attributes: [.font: PerformanceHUDView.font(size, bold ? .bold : .semibold),
                                                                       .foregroundColor: color]))
            return self
        }
        var isEmpty: Bool { text.length == 0 }
        var isHeader = false

        /// A small section title (FRAMES, GAME...).
        static func header(_ title: String) -> Line {
            let line = Line(size: 8.5)
            line.isHeader = true
            line.text.append(NSAttributedString(string: title, attributes: [
                .font: PerformanceHUDView.font(8.5, .bold), .kern: 1.2,
                .foregroundColor: PerformanceHUDView.headerColor]))
            return line
        }
    }

    private static func mb(_ value: Int) -> String {
        value >= 1024 ? String(format: "%.1f GB", Double(value) / 1024) : "\(value) MB"
    }

    static let cores = ProcessInfo.processInfo.activeProcessorCount
    static let deviceMB = Int(ProcessInfo.processInfo.physicalMemory >> 20)

    private static func played() -> String? {
        guard let started = NexPlaySession.started else { return nil }
        let minutes = Int(Date().timeIntervalSince(started) / 60)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    // MARK: Update

    /// Called once a second. `page` is nil when nothing measures the frame rate (the HUD then shows the device side).
    func update(page: HUDPageStats?) {
        layoutNow = HUDLayout.current
        let fps = page?.fps
        let target = page?.target ?? lastTarget
        lastTarget = target
        if let fps {
            fpsSamples.append(fps)
            lowSamples.append(page?.lowFPS ?? fps)
            if fpsSamples.count > 60 { fpsSamples.removeFirst(fpsSamples.count - 60) }
            if lowSamples.count > 60 { lowSamples.removeFirst(lowSamples.count - 60) }
        }
        let cpu = Int(PerfSampler.cpuPercent().rounded())
        let used = PerfSampler.footprintMB()
        let free = DeviceInfo.availableMemoryMB
        let deviceFree = PerfSampler.deviceFreeMB()
        let thermal = ProcessInfo.processInfo.thermalState
        let window = layoutNow == .report || layoutNow == .detail ? 30 : 15
        let low = page?.lowFPS ?? (fps == nil ? nil : fpsSamples.suffix(window).min())
        let frameMs = page?.averageMs ?? fps.flatMap { $0 > 0 ? 1000 / Double($0) : nil }
        let level = UIDevice.current.batteryLevel
        let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        let battery = level < 0 ? nil : "\(Int(level * 100))%" + (charging ? "⚡︎" : "")
        let gameMB = page?.gameMemoryMB
        let warn = thermal == .serious || thermal == .critical || (fps.map { $0 > 0 && Double($0) < Double(target) * 0.7 } ?? false)
            || (gameMB == nil && free < 300) || (gameMB ?? 0) >= 1500 || (deviceFree ?? 9999) < 700

        var lines: [Line] = []
        graphAfter = nil
        switch layoutNow {
        case .pulse:
            let line = Line(size: 13)
            if let fps { line.add(nil, "\(fps)", Self.rateColor(fps, target: target), bold: true) } else { line.add("CPU", "\(cpu)%") }
            lines = [line]
        case .strip:
            let line = Line()
            if let fps { line.add(nil, "\(fps) FPS", Self.rateColor(fps, target: target)) }
            if let frameMs { line.add(nil, String(format: "%.1f ms", frameMs), Self.msColor(frameMs, target: target)) }
            if let gameMB { line.add("game", Self.mb(gameMB), Self.memoryColor(gameMB: gameMB)) } else { line.add(nil, Self.mb(used)) }
            line.add(nil, PerfSampler.thermalText, PerfSampler.thermalColor)
            lines = [line]
        case .tune:
            let first = Line()
            if let fps {
                first.add(nil, "\(fps)/\(target) FPS", Self.rateColor(fps, target: target))
                if let low { first.add("low", "\(low)", Self.rateColor(low, target: target)) }
                if let frameMs { first.add(nil, String(format: "%.1f ms", frameMs), Self.msColor(frameMs, target: target)) }
            } else {
                first.add("CPU", "\(cpu)%")
            }
            let second = Line()
            if let janks = page?.janks { second.add("hitches", "\(janks)", janks == 0 ? Self.good : janks < 4 ? Self.fair : Self.bad) }
            // 10.5.12: web games run in WebKit's own process: "game" is what it holds; NexPlay's free memory
            // ("free" before) is the app's own allowance and said nothing about the game, so it only shows
            // for games that run inside NexPlay (XP/VX/Ace, 2000/2003, Windows).
            // 10.5.13: + what the device has free (moves as the game grows; replaces the fixed RAM size).
            if let gameMB {
                second.add("game", Self.mb(gameMB), Self.memoryColor(gameMB: gameMB))
            } else {
                second.add("used", Self.mb(used)).add("of", Self.mb(used + free), Self.dim)
            }
            let third = Line().add(nil, PerfSampler.thermalText, PerfSampler.thermalColor).add("CPU", "\(cpu)%")
            if ProcessInfo.processInfo.isLowPowerModeEnabled { third.add(nil, "Low Power", Self.fair) }
            lines = [first, second]
            if let deviceFree { lines.append(Self.deviceLine(free: deviceFree)) }
            lines.append(third)
        case .report, .detail:
            // 10.5.0: grouped under small headers (FRAMES, GAME, MEMORY, DEVICE); grey = name, white = plain value,
            // green / yellow / red = good / watch / problem, dim = information only.
            let detail = layoutNow == .detail
            lines.append(Line.header("FRAMES"))
            if let fps {
                let rate = Line()
                rate.add(nil, "\(fps)", Self.rateColor(fps, target: target), bold: true).add(nil, "/ \(target) FPS", Self.dim)
                if let low { rate.add("1% low", "\(low)", Self.rateColor(low, target: target)) }
                if let frameMs { rate.add("avg", String(format: "%.1f ms", frameMs), Self.msColor(frameMs, target: target)) }
                lines.append(rate)
                let pacing = Line()
                if let worst = page?.worstMs { pacing.add("worst", String(format: "%.0f ms", worst), Self.msColor(worst, target: target)) }
                if let janks = page?.janks { pacing.add("hitches", "\(janks)", janks == 0 ? Self.good : janks < 4 ? Self.fair : Self.bad) }
                if let spread = page?.spreadMs { pacing.add("pacing", String(format: "±%.1f ms", spread), spread < 2 ? Self.good : spread < 6 ? Self.fair : Self.bad) }
                if let speed = page?.speed, abs(speed - 1) > 0.01 { pacing.add("speed", String(format: "%g×", speed), Self.fair) }
                if !pacing.isEmpty { lines.append(pacing) }
            } else {
                lines.append(Line().add(nil, "not measured by this engine", Self.dim))
            }
            if let work = page?.workMs {
                let line = Line().add("frame work", String(format: "%.1f ms", work), Self.msColor(work, target: target))
                if let worst = page?.worstWorkMs { line.add("worst", String(format: "%.1f ms", worst), Self.msColor(worst, target: target)) }
                lines.append(line)
            }
            graphAfter = lines.count
            lines.append(Line.header("GAME"))
            let game = Line().add(nil, context ?? "NexPlay")
            if let w = page?.width, let h = page?.height { game.add(nil, "\(w)×\(h)", Self.dim) }
            if detail, let renderer = page?.renderer { game.add(nil, renderer, Self.dim) }
            lines.append(game)
            if detail, let scene = page?.scene { lines.append(Line().add("scene", scene)) }
            lines.append(Line.header("MEMORY"))
            if let gameMB {
                // 10.5.12: the game runs in WebKit's web process, which iOS closes at a few GB whatever the
                // device's RAM; NexPlay can count what the game holds there (pictures, textures, sounds), not
                // the process's limit, so the line names what it is and the app's own memory follows apart.
                let total = Line().add("game holds ≈", Self.mb(gameMB), Self.memoryColor(gameMB: gameMB))
                if gameMB >= 1500 { total.add(nil, "may run out", Self.bad) } else if gameMB >= 900 { total.add(nil, "high", Self.fair) }
                lines.append(total)
                if detail {
                    let parts = Line()
                    if let gpu = page?.gpuMB { parts.add("GPU", "\(Self.mb(gpu)) · \(page?.gpuTextures ?? 0) tex") }
                    if let canvas = page?.canvasMB { parts.add("canvas", Self.mb(canvas)) }
                    if let audio = page?.audioMB { parts.add("sound", Self.mb(audio)) }
                    if !parts.isEmpty { lines.append(parts) }
                }
            }
            if let deviceFree { lines.append(Self.deviceLine(free: deviceFree)) }
            if gameMB != nil {
                lines.append(Line().add("NexPlay app", Self.mb(used), Self.dim))
            } else {
                // Games that run inside NexPlay (XP/VX/Ace, 2000/2003, Windows): its limit is theirs.
                lines.append(Line().add("used", Self.mb(used)).add("of", Self.mb(used + free), Self.dim)
                    .add("free", Self.mb(free), Self.freeColor(free)))
            }
            lines.append(Line.header("DEVICE"))
            let busy = Double(cpu) / Double(max(1, Self.cores * 100))
            lines.append(Line().add("NexPlay CPU", "\(cpu)%", busy > 0.9 ? Self.bad : busy > 0.7 ? Self.fair : .white)
                .add("of", "\(Self.cores * 100)%", Self.dim))
            let last = Line().add(nil, PerfSampler.thermalText, PerfSampler.thermalColor)
            if let battery { last.add(nil, battery, level < 0.15 && !charging ? Self.bad : .white) }
            if ProcessInfo.processInfo.isLowPowerModeEnabled { last.add(nil, "Low Power", Self.fair) }
            last.add(nil, Self.clock.string(from: Date()), Self.dim)
            if let played = Self.played() { last.add("played", played, Self.dim) }
            lines.append(last)
        }

        lineCount = lines.count
        lineHeights = lines.map { lineHeight(for: $0) }
        for (index, line) in lines.enumerated() {
            let label = label(index)
            label.attributedText = line.text
            label.isHidden = false
        }
        for index in lines.count..<labels.count { labels[index].isHidden = true }
        dot.isHidden = !(layoutNow == .pulse && warn)
        dot.backgroundColor = (gameMB ?? 0) >= 1500 || (gameMB == nil && free < 300) ? Self.bad : (PerfSampler.thermalColor == .systemGreen ? Self.fair : PerfSampler.thermalColor)
        showsGraph = (layoutNow == .tune || layoutNow == .report || layoutNow == .detail) && fpsSamples.count > 1 && fps != nil
        for shape in [graph, graphLow, graphBase, graphBase2] { shape.isHidden = !showsGraph }
        graphLow.isHidden = !showsGraph || layoutNow == .tune

        let widest = labels.prefix(lines.count).map { $0.sizeThatFits(CGSize(width: 600, height: 20)).width }.max() ?? 40
        var width = ceil(widest) + 16 + (dot.isHidden ? 0 : 10)
        if showsGraph { width = max(width, layoutNow == .detail ? 240 : 200) }
        let height = lines.reduce(CGFloat(6)) { $0 + lineHeight(for: $1) } + (showsGraph ? (layoutNow == .detail ? 40 : 30) : 0)
        plate = CGSize(width: width, height: height)
        setNeedsLayout()
    }

    private func lineHeight(for line: Line) -> CGFloat {
        if line.isHeader { return 13 }
        return line.size >= 13 ? 18 : (line.size <= 10 ? 13 : 15)
    }

    var preferredSize: CGSize { plate }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width - 16
        var y: CGFloat = 3
        var graphTop: CGFloat?
        let graphHeight: CGFloat = layoutNow == .detail ? 40 : 30
        for index in 0..<min(lineCount, labels.count) {
            if showsGraph, let after = graphAfter, index == after {
                graphTop = y
                y += graphHeight
            }
            let label = labels[index]
            let height = index < lineHeights.count ? lineHeights[index] : 15
            label.frame = CGRect(x: 8, y: y, width: width - (dot.isHidden ? 0 : 10), height: height)
            y += height
        }
        if let graphTop { y = graphTop }
        dot.frame = CGRect(x: bounds.width - 13, y: (bounds.height - 6) / 2, width: 6, height: 6)
        guard showsGraph else {
            for shape in [graph, graphLow, graphBase, graphBase2] { shape.path = nil }
            return
        }
        let window = layoutNow == .tune ? 15 : (layoutNow == .detail ? 60 : 30)
        let shown = Array(fpsSamples.suffix(window))
        let lows = Array(lowSamples.suffix(window))
        let rect = CGRect(x: 8, y: y + 4, width: width, height: layoutNow == .detail ? 30 : 22)
        let top = CGFloat(max(lastTarget, shown.max() ?? lastTarget, 30)) * 1.05
        func line(at value: CGFloat) -> UIBezierPath {
            let yy = rect.maxY - rect.height * value / top
            let path = UIBezierPath()
            path.move(to: CGPoint(x: rect.minX, y: yy))
            path.addLine(to: CGPoint(x: rect.maxX, y: yy))
            return path
        }
        graphBase.path = line(at: CGFloat(lastTarget)).cgPath
        graphBase2.path = line(at: CGFloat(lastTarget) / 2).cgPath
        func path(_ values: [Int]) -> UIBezierPath {
            let path = UIBezierPath()
            for (index, value) in values.enumerated() {
                let x = rect.minX + rect.width * CGFloat(index) / CGFloat(max(1, window - 1))
                let yy = rect.maxY - rect.height * CGFloat(value) / top
                if index == 0 { path.move(to: CGPoint(x: x, y: yy)) } else { path.addLine(to: CGPoint(x: x, y: yy)) }
            }
            return path
        }
        graph.path = path(shown).cgPath
        graphLow.path = path(lows).cgPath
        let current = shown.last ?? lastTarget
        graph.strokeColor = Self.rateColor(current, target: lastTarget).cgColor
    }

    /// Puts the HUD in its place (one of six) in the safe area.
    func place(in bounds: CGRect, insets: UIEdgeInsets) {
        let size = preferredSize
        let place = HUDPlace.current
        let left = insets.left + 10
        let right = bounds.width - insets.right - 10 - size.width
        let center = (bounds.width - size.width) / 2
        let top = insets.top + 8
        let bottom = bounds.height - insets.bottom - 8 - size.height
        let x: CGFloat
        switch place {
        case .topLeft, .bottomLeft: x = left
        case .top, .bottom: x = center
        case .topRight, .bottomRight: x = right
        }
        let y = (place == .bottomLeft || place == .bottom || place == .bottomRight) ? bottom : top
        frame = CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}

/// Settings > Gameplay & Performance > Performance HUD (8.3.2: BCD's layouts and places, for every engine).
struct HUDSettingsSection: View {
    @AppStorage(SettingsKey.hudCorner) private var corner = "topLeft"
    @AppStorage(SettingsKey.hudLayout) private var layout = "tune"

    var body: some View {
        Section {
            Picker("Layout", selection: $layout) {
                ForEach(HUDLayout.allCases) { item in Text(item.title).tag(item.rawValue) }
            }
            .pickerStyle(.segmented)
            Text((HUDLayout(rawValue: layout) ?? .tune).summary)
                .font(NexType.caption)
                .foregroundStyle(.secondary)
            Picker("Place", selection: $corner) {
                ForEach(HUDPlace.allCases) { item in Text(item.title).tag(item.rawValue) }
            }
        } header: {
            SettingsHeader(title: "Performance HUD", symbol: "speedometer", color: .green)
        } footer: {
            Text("Turn it on in a game with Show Stats (Game Panel › Display). Layout and place apply to every game. Colours: green is as it should be, yellow is worth watching, red is a problem. The frame rate is measured against the game's cap (Power). \"Game memory\" is what the game's pictures take in the web process, which iOS closes at about 2-3 GB; \"NexPlay\" CPU and memory are the app itself.")
        }
    }
}
