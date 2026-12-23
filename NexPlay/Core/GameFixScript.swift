import Foundation

/// 12.3.0: repairs for mistakes many RPG Maker MV games share, the same in NexPlay's own player (PlayerViewController) and
/// in NW.js games on the Windows engine (GameScriptLink.swift). tools/tests/game_fix_test.js runs it in Node.
enum GameFixScript {
    /// Measuring a text (textWidthEx) draws it once out of sight. Plugins that draw icons as sprites leave those sprites
    /// behind; a window that measures every frame (a tooltip under a resting finger) collected 84,370 of them in Karryn's
    /// Prison and fights fell from 60 to 5 pictures a second. Whatever a measurement adds is taken out again.
    /// 12.3.1: taken out only, never destroyed: an icon whose picture is still loading gets a call from the game when it
    /// is there, and a destroyed sprite ended the game then ("null is not an object (evaluating 'this.transform.pivot')").
    static let source = """
    (function () {
        if (window.__nexGameFixes) return;
        window.__nexGameFixes = true;
        function measured(original) {
            if (original.__nexMeasure) return original;
            var fixed = function () {
                var sprite = this._windowContentsSprite, before = sprite && sprite.children ? sprite.children.length : -1;
                try {
                    return original.apply(this, arguments);
                } finally {
                    if (before >= 0) {
                        while (sprite.children.length > before) sprite.removeChildAt(sprite.children.length - 1);
                    }
                }
            };
            fixed.__nexMeasure = true;
            return fixed;
        }
        function look() {
            Object.getOwnPropertyNames(window).forEach(function (name) {
                if (name.indexOf('Window_') !== 0) return;
                var type = window[name], proto = type && type.prototype;
                if (!proto || !Object.prototype.hasOwnProperty.call(proto, 'textWidthEx')) return;
                if (typeof proto.textWidthEx === 'function') proto.textWidthEx = measured(proto.textWidthEx);
            });
        }
        // Plugins load after this script and may replace the function again.
        var rounds = 0;
        function again() {
            try { look(); } catch (e) {}
            if (++rounds < 120) setTimeout(again, 1000);
        }
        window.addEventListener('load', again);
    })();
    """
}
