import Foundation

/// 12.2.0: when NexPlay presses a Windows game's own key for full screen by itself (NexPlayFullScreen.swift looks at the
/// windows once a second and asks here). The key switches back and forth, so it is only pressed while the game's window
/// has a title bar, and not again until the game had time to answer.
struct FullScreenRules {
    /// A window of the game: its title bar and its share of the screen.
    struct Window: Equatable {
        var hasTitleBar: Bool
        var width: Int
        var height: Int
        var visible: Bool
        /// The program's path in lower case ("c:\nexplay\<id>\game.exe").
        var program: String
    }

    enum Step: Equatable { case wait, press, done }

    /// F4 does nothing before the game has started, so it may take several tries. Alt+Enter also is Enter, so few.
    var maxPresses: Int
    /// Seconds the window has to be there before the first try, and between two tries.
    var pause = 5.0
    /// Seconds after the start of the game at which NexPlay stops looking.
    var patience = 120.0

    private(set) var presses = 0
    private var windowedSince: Double?
    private var lastPress: Double?
    private var full = false
    /// How often the game went back to a window (a page of a game that reloads); the second time is the player's wish.
    private var returns = 0
    private var finished = false

    init(maxPresses: Int) { self.maxPresses = maxPresses }

    /// The game's main window: the biggest visible one of its own programs that takes at least a quarter of the screen.
    static func main(of windows: [Window], screenWidth: Int, screenHeight: Int) -> Window? {
        let own = windows.filter { $0.visible && $0.program.contains("\\nexplay\\") }
        guard let biggest = own.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        guard biggest.width * biggest.height * 4 >= screenWidth * screenHeight, biggest.width > 0 else { return nil }
        return biggest
    }

    /// `windowed`: nil while the game has no window yet.
    mutating func step(windowed: Bool?, now: Double) -> Step {
        if finished { return .done }
        let step = next(windowed: windowed, now: now)
        finished = step == .done
        return step
    }

    private mutating func next(windowed: Bool?, now: Double) -> Step {
        if now > patience { return .done }
        guard let windowed else { windowedSince = nil; return .wait }
        if !windowed {
            full = true
            windowedSince = nil
            return .wait
        }
        if full {
            full = false
            returns += 1
            if returns > 1 { return .done }
        }
        let since = windowedSince ?? now
        windowedSince = since
        if presses >= maxPresses { return .done }
        if now - since < pause { return .wait }
        if let lastPress, now - lastPress < pause { return .wait }
        lastPress = now
        presses += 1
        return .press
    }
}
