import Foundation

// 11.0.0: recorded button presses (Game Panel › Tools › Macros). Foundation only (tools/tests/logic).

struct MacroStep: Codable, Hashable {
    /// Seconds from the start of the macro.
    var at: Double
    var keyCode: Int
    var down: Bool
}

struct GameMacro: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var steps: [MacroStep]
    /// Runs again and again until stopped.
    var loops = false
    /// 0.5, 1, 2 or 4 times as fast as recorded.
    var speed: Double = 1

    var duration: Double { steps.last?.at ?? 0 }
    var presses: Int { steps.filter(\.down).count }
}

/// Collects presses while recording.
struct MacroRecorder {
    static let maxSteps = 4000
    private(set) var steps: [MacroStep] = []
    private var held: Set<Int> = []
    private var first: Double?

    var isFull: Bool { steps.count >= MacroRecorder.maxSteps }

    /// `time` is any steadily rising clock in seconds.
    mutating func add(keyCode: Int, down: Bool, time: Double) {
        guard !isFull else { return }
        if down {
            guard !held.contains(keyCode) else { return }
            held.insert(keyCode)
        } else {
            // A key that was already held when the recording began has no press to match.
            guard held.remove(keyCode) != nil else { return }
        }
        let start = first ?? time
        first = start
        steps.append(MacroStep(at: max(0, time - start), keyCode: keyCode, down: down))
    }

    /// The finished macro's steps: keys still held are let go at the end.
    mutating func finish(time: Double) -> [MacroStep] {
        guard let first else { return [] }
        let end = max(steps.last?.at ?? 0, time - first)
        for keyCode in held.sorted() { steps.append(MacroStep(at: end, keyCode: keyCode, down: false)) }
        held = []
        return steps
    }
}
