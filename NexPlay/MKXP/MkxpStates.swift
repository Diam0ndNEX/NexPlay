// 9.9.0: NexPlay save states for RPG Maker XP / VX / VX Ace. The Ruby side is tools/mkxp_compat/states.rb
// (preloaded as mkxp-states.rb): NexPlay writes "save <path>" / "load <path>" to cmd.txt in the game's
// MkxpStates folder, the game does it with its own save code from Graphics.update and answers in result.txt.
// The game must be running (not paused) to answer.

#if NEXPLAY_MKXP
import Foundation
import UIKit

enum MkxpStates {
    static func folder(for gameID: UUID) -> URL {
        Paths.support.appendingPathComponent("MkxpStates", isDirectory: true)
            .appendingPathComponent(gameID.uuidString, isDirectory: true)
    }

    /// Sends one command and waits for the game's answer ("ok ..." or "error ...").
    @MainActor
    static func run(_ command: String, gameID: UUID, timeout: TimeInterval = 6) async -> String {
        let dir = folder(for: gameID)
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("result.txt")
        let cmd = dir.appendingPathComponent("cmd.txt")
        try? fm.removeItem(at: out)
        do {
            try Data(command.utf8).write(to: cmd, options: .atomic)
        } catch {
            return "error " + error.localizedDescription
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if let text = try? String(contentsOf: out, encoding: .utf8) {
                try? fm.removeItem(at: out)
                return text
            }
        }
        try? fm.removeItem(at: cmd)
        return "error The game didn't answer. Go to the map and try again."
    }

    /// The text to show for an answer.
    static func message(_ answer: String) -> String {
        if answer.hasPrefix("error ") { return String(answer.dropFirst(6)) }
        return answer
    }

    /// A small JPEG for the state's card.
    static func thumbnail(_ image: UIImage?) -> Data? {
        guard let image, image.size.width > 0 else { return nil }
        let width: CGFloat = 320
        let size = CGSize(width: width, height: (image.size.height * width / image.size.width).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return small.jpegData(compressionQuality: 0.75)
    }
}
#endif
