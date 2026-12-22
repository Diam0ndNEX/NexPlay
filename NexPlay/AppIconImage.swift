import UIKit

/// NexPlay's own app icon as an image, for the control bar bubble (the same in every game).
/// Xcode copies the icon out of the asset catalog into the app as AppIcon60x60@2x.png and friends and lists the
/// names in Info.plist under CFBundleIcons; UIImage(named:) finds them there.
enum AppIconImage {
    static let image: UIImage? = {
        let info = Bundle.main.infoDictionary
        // An iPad lists its icons under its own key.
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            guard let icons = info?[key] as? [String: Any] else { continue }
            guard let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] else { continue }
            for name in (primary["CFBundleIconFiles"] as? [String] ?? []).reversed() {
                if let found = UIImage(named: name) { return found }
            }
            if let name = primary["CFBundleIconName"] as? String, let found = UIImage(named: name) { return found }
        }
        return UIImage(named: "AppIcon")
    }()
}
