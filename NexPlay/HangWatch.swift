import UIKit

/// 10.5.18: notes in the app log when the main thread stops answering, so Export Logs shows a freeze that iOS (or
/// the owner) ends. Counts its own 1-second ticks instead of clock time: while iOS suspends the app the ticks stop
/// too, so a pause in the background is not reported as a freeze.
final class HangWatch {
    static let shared = HangWatch()
    private let lock = NSLock()
    private var answered = true
    private var started = false

    @MainActor
    func start() {
        guard !started else { return }
        started = true
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "NexPlay hang watch"
        thread.qualityOfService = .utility
        thread.start()
    }

    private func loop() {
        var missed = 0
        while true {
            if takeAnswer() {
                if missed >= 4 { AppLog.log("freeze: the main thread answers again after about \(missed) s") }
                missed = 0
                DispatchQueue.main.async { [weak self] in self?.answer() }
            } else {
                missed += 1
                if missed == 4 || missed == 9 {
                    AppLog.shared.writeNow("freeze: the main thread has not answered for \(missed) s")
                }
            }
            Thread.sleep(forTimeInterval: 1)
        }
    }

    private func takeAnswer() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let value = answered
        if value { answered = false }
        return value
    }

    private func answer() {
        lock.lock()
        answered = true
        lock.unlock()
    }
}
