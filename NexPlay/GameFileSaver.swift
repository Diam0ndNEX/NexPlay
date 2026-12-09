import UIKit
import WebKit

// 10.5.16: files a web game saves for the player (Twine/SugarCube save exports, other "download" buttons).
// Degrees of Lewdity exports saves through FileSaver.js `saveAs`. In an iPad web view (Mac-like user agent)
// FileSaver takes its fallback: it reads the save into a `data:attachment/file` URL and navigates the page to
// it, which WebKit stops ("Frame load interrupted") and nothing is saved. NexPlay now takes the file inside
// the page instead: `saveAs`, download links (blob:/data:) and, as a last net in PlayerViewController, any
// data:/blob: navigation of the game page. The file goes to the share sheet with its own name.

enum GameFileSaverScripts {
    static let source = #"""
    (function () {
      if (window.__nexSaveFile) return;
      var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.nexSaveFile;
      if (!handler) return;
      function post(name, blob) {
        try {
          var reader = new FileReader();
          reader.onload = function () {
            var text = String(reader.result || '');
            var comma = text.indexOf(',');
            handler.postMessage({ name: String(name || ''), type: String(blob.type || ''), data: comma >= 0 ? text.slice(comma + 1) : '' });
          };
          reader.onerror = function () { handler.postMessage({ name: String(name || ''), error: 'the game file could not be read' }); };
          reader.readAsDataURL(blob);
        } catch (e) {
          handler.postMessage({ name: String(name || ''), error: String(e && e.message || e) });
        }
      }
      function fromURL(url, name) {
        fetch(url).then(function (r) { return r.blob(); }).then(function (b) { post(name, b); }, function (e) {
          handler.postMessage({ name: String(name || ''), error: String(e && e.message || e) });
        });
      }
      window.__nexSaveFile = post;

      // FileSaver.js and copies of it: `var saveAs = saveAs || function ...` assigns the global, so wrap it.
      function wrap(fn) {
        var wrapped = function (data, name) {
          if (typeof Blob !== 'undefined' && data instanceof Blob) { post(name || data.name, data); return; }
          if (typeof data === 'string' && /^(blob:|data:)/i.test(data)) { fromURL(data, name); return; }
          return fn.apply(this, arguments);
        };
        wrapped.__nex = true;
        return wrapped;
      }
      var current;
      try {
        Object.defineProperty(window, 'saveAs', {
          configurable: true,
          get: function () { return current; },
          set: function (v) { current = (typeof v === 'function' && !v.__nex) ? wrap(v) : v; }
        });
      } catch (e) {}

      // Download links, also ones that are never put on the page (FileSaver clicks a detached <a>).
      function grab(a) {
        if (!a || !a.hasAttribute || !a.hasAttribute('download')) return false;
        var href = String(a.href || '');
        if (!/^(blob:|data:)/i.test(href)) return false;
        fromURL(href, a.getAttribute('download') || '');
        return true;
      }
      var click = HTMLAnchorElement.prototype.click;
      HTMLAnchorElement.prototype.click = function () { if (grab(this)) return; return click.apply(this, arguments); };
      var dispatch = EventTarget.prototype.dispatchEvent;
      HTMLAnchorElement.prototype.dispatchEvent = function (event) {
        if (event && event.type === 'click' && grab(this)) return false;
        return dispatch.apply(this, arguments);
      };
      document.addEventListener('click', function (event) {
        var target = event.target;
        var a = target && target.closest ? target.closest('a[download]') : null;
        if (a && grab(a)) event.preventDefault();
      }, true);
    })();
    """#
}

final class GameFileSaverFeature: PlayerFeature {
    override func userScripts(for game: Game) -> [WKUserScript] {
        [WKUserScript(source: GameFileSaverScripts.source, injectionTime: .atDocumentStart, forMainFrameOnly: false)]
    }

    override var messageNames: [String] { ["nexSaveFile"] }

    override func receive(name: String, body: Any) {
        guard name == "nexSaveFile", let info = body as? [String: Any] else { return }
        Task { @MainActor [weak self] in self?.save(info) }
    }

    @MainActor
    private func save(_ info: [String: Any]) {
        let fileName = info["name"] as? String ?? ""
        if let error = info["error"] as? String {
            context.gameLog.add("the game's file couldn't be saved: \(error)")
            return
        }
        let text = info["data"] as? String ?? ""
        guard let data = Data(base64Encoded: text) else {
            context.gameLog.add("the game's file couldn't be saved: unreadable data")
            return
        }
        let type = info["type"] as? String ?? ""
        GameFileSaver.share(data, name: fileName, type: type, context: context)
    }
}

enum GameFileSaver {
    /// Writes the file to a temporary folder and opens the share sheet.
    @MainActor
    static func share(_ data: Data, name: String, type: String, context: PlayerContext) {
        let game = context.game()
        var fileName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if fileName.isEmpty {
            fileName = "\(game.name) file-\(Paths.timestamp()).\(fileExtension(for: type))"
        }
        let safe = Paths.safeName(fileName)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GameDownloads-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(safe)
            try data.write(to: url, options: .atomic)
            context.gameLog.add("the game saves a file: \(safe) (\(max(1, data.count / 1024)) KB)")
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if let webView = context.webView {
                sheet.popoverPresentationController?.sourceView = webView
                sheet.popoverPresentationController?.sourceRect = CGRect(x: webView.bounds.midX, y: webView.bounds.midY, width: 1, height: 1)
            }
            context.present(sheet)
        } catch {
            context.gameLog.add("the game's file couldn't be saved: \(error.localizedDescription)")
        }
    }

    /// A `data:` URL's bytes (base64 or percent-encoded) and media type.
    static func decodeDataURL(_ url: URL) -> (data: Data, type: String)? {
        let text = url.absoluteString
        guard text.lowercased().hasPrefix("data:"), let comma = text.firstIndex(of: ",") else { return nil }
        let header = String(text[text.index(text.startIndex, offsetBy: 5)..<comma])
        let payload = String(text[text.index(after: comma)...])
        let parts = header.split(separator: ";").map(String.init)
        let type = parts.first ?? ""
        if parts.contains(where: { $0.lowercased() == "base64" }) {
            let clean = (payload.removingPercentEncoding ?? payload).replacingOccurrences(of: " ", with: "+")
            guard let data = Data(base64Encoded: clean, options: .ignoreUnknownCharacters) else { return nil }
            return (data, type)
        }
        guard let plain = payload.removingPercentEncoding else { return nil }
        return (Data(plain.utf8), type)
    }

    static func fileExtension(for type: String) -> String {
        switch type.lowercased() {
        case "application/json": return "json"
        case "text/plain": return "txt"
        case "application/zip": return "zip"
        case "image/png": return "png"
        case "image/jpeg": return "jpg"
        default: return "save"
        }
    }
}
