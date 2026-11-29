// NexPlay's code (not BCD's), 9.0.3. Compiled only with the Windows engine.
//
// A Bluetooth keyboard on iPad reached UIKit (Space pressed NexPlay's ⋯ button through the focus system) but BCD's
// GCKeyboard handler reported no key at all (`[hwinput] minute: ... keys=0`), so Windows games got no keyboard.
// WindowsLaunchController is first responder during a session and hands its UIPress events here. Keys are posted
// to Wine only while GCKeyboard has stayed silent this run (HardwareInput.wantsUIKitKeys), so nothing is typed twice
// on a system where GCKeyboard works. UIKeyboardHIDUsage is the same USB HID usage BCD's HardwareKeyMap reads.

import UIKit

@MainActor
final class NexWindowsKeyFallback {
    static let shared = NexWindowsKeyFallback()

    /// HID usage → virtual key posted down, so every down gets its up.
    private var held: [Int: Int32] = [:]
    private var logged = 0

    /// Posts the presses it can; returns the ones UIKit should still handle.
    func began(_ presses: Set<UIPress>) -> Set<UIPress> {
        var rest = Set<UIPress>()
        for press in presses {
            guard let key = press.key else { rest.insert(press); continue }
            let usage = key.keyCode.rawValue
            // ⌘ shortcuts stay with iPadOS (app switcher, screenshots...).
            if key.modifierFlags.contains(.command) && usage != 0xE3 && usage != 0xE7 { rest.insert(press); continue }
            guard HardwareInput.shared.wantsUIKitKeys, let vk = HardwareKeyMap.vk(forHIDUsage: usage) else {
                rest.insert(press)
                continue
            }
            if held[usage] != nil { continue }
            held[usage] = vk
            winios_post_key(vk, 1)
            if logged < 5 {
                logged += 1
                AppLog.log("windows: keyboard key 0x\(String(usage, radix: 16)) sent through UIKit (GCKeyboard silent)")
            }
        }
        return rest
    }

    /// Releases what this posted; returns the presses it did not own.
    func ended(_ presses: Set<UIPress>) -> Set<UIPress> {
        var rest = Set<UIPress>()
        for press in presses {
            guard let usage = press.key?.keyCode.rawValue, let vk = held.removeValue(forKey: usage) else {
                rest.insert(press)
                continue
            }
            winios_post_key(vk, 0)
        }
        return rest
    }

    func releaseAll() {
        for vk in held.values { winios_post_key(vk, 0) }
        held.removeAll()
    }
}
