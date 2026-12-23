import Foundation

/// 12.2.2: the JavaScript side of GameScriptLink.swift. No iPad needed: tools/tests/game_link_test.js runs it in Node.
enum GameLinkScript {
    /// Runs `code` (an expression or statements, `await` allowed inside a function) and gives its value as text.
    static let runner = """
    try {
        let value = await (0, eval)(code);
        const text = typeof value === 'string' ? value : JSON.stringify(value);
        return String(text).slice(0, 200000);
    } catch (e) {
        return 'error: ' + (e && e.stack || e);
    }
    """

    /// The game's page with NexPlay's script as its first one; nil when the page has no script.
    static func page(_ html: String, script: String) -> String? {
        guard !html.contains(script), let first = html.range(of: "<script", options: .caseInsensitive) else { return nil }
        return html.replacingCharacters(in: first, with: "<script src=\"\(script)\"></script>\n<script")
    }

    /// NW.js: looks three times a second for a question in `folder`.
    static func source(folder: String) -> String {
        """
        // Written by NexPlay while Test Link is on; removed again when it is off.
        (function () {
            if (typeof require !== 'function' || window.__nexGameLink) return;
            window.__nexGameLink = true;
            var fs = require('fs'), folder = '\(folder)', last = '';
            async function run(code) {
        \(runner)
            }
            function look() {
                fs.readFile(folder + '/ask.json', 'utf8', function (error, text) {
                    var ask = null;
                    try { ask = error ? null : JSON.parse(text); } catch (e) {}
                    if (!ask || !ask.id || ask.id === last) { setTimeout(look, 330); return; }
                    last = ask.id;
                    run(ask.code).then(function (result) {
                        fs.writeFile(folder + '/answer.json', JSON.stringify({ id: ask.id, result: result }), function () { setTimeout(look, 50); });
                    });
                });
            }
            fs.readFile(folder + '/ask.json', 'utf8', function (error, text) {
                // A question from before this start is old.
                try { if (!error) last = JSON.parse(text).id; } catch (e) {}
                look();
            });
        })();
        """
    }
}
