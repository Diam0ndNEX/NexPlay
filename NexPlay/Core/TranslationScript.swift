import Foundation

/// 12.5.0: the page side of translation in RPG Maker MV/MZ games (TranslationFeature, Translation.swift). It asks the app for
/// /__nex/translate.json when the page loads (null = off; "__nexLive" = machine translation is on). With machine translation a
/// message waits, closed, until its English is there (at most a few seconds), and windows already open are drawn again when
/// their words arrive. Before, a line was shown in Japanese and only then translated: in a story nobody saw the English.
/// Cuts texts exactly like GameText.swift. Test: tools/tests/translate_test.js.
enum TranslationScript {
    static let source = #"""
    (function () {
        var dict = null;
        try {
            var xhr = new XMLHttpRequest();
            xhr.open('GET', '/__nex/translate.json', false);
            xhr.send(null);
            if (xhr.status === 200) dict = JSON.parse(xhr.responseText);
        } catch (e) { dict = null; }
        if (!dict || typeof dict !== 'object') return;
        var has = Object.prototype.hasOwnProperty;
        var live = has.call(dict, '__nexLive');
        delete dict.__nexLive;

        var FOREIGN = /[\u3041-\u3096\u30a1-\u30fa\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\uff66-\uff9d\uac00-\ud7af\u1100-\u11ff\u0400-\u04ff]/;
        var CODES = /\\[A-Za-z]+\[[^\]]*\]|\\[A-Za-z]+<[^>]*>|\\[A-Za-z]+|\\[{}\\$.|!<>^]/g;
        function hasLetters(text) { return /[^\s\d\p{P}]/u.test(text); }
        function trim(text) { return text.replace(/^[ \t\r\n\u3000\u00a0]+|[ \t\r\n\u3000\u00a0]+$/g, ''); }
        function strip(text) { return trim(text.replace(CODES, '')); }

        // MARK: asking the app
        var pending = [], asked = {}, waiting = {}, gaveUp = {}, timer = 0;
        function send() {
            timer = 0;
            if (!pending.length) return;
            try { window.webkit.messageHandlers.nexTranslate.postMessage(pending.splice(0, 200)); } catch (e) { pending = []; }
            if (pending.length) timer = setTimeout(send, 50);
        }
        function report(text) {
            if (!text || has.call(asked, text) || text.length > 2000) return;
            if (live && !FOREIGN.test(text)) return;
            asked[text] = true;
            if (live) waiting[text] = true;
            pending.push(text);
            if (!timer) timer = setTimeout(send, live ? 20 : 1500);
        }
        window.__nexAddTranslations = function (more) {
            var added = 0;
            for (var k in more) if (has.call(more, k) && more[k]) {
                if (!has.call(dict, k)) added++;
                dict[k] = String(more[k]);
                delete waiting[k];
            }
            if (added) { late = 0; redrawSoon(); }
            return added;
        };
        /// The app has no English for these: don't wait for them. They may be asked again later.
        window.__nexNoTranslation = function (keys) {
            keys.forEach(function (k) { delete waiting[k]; delete asked[k]; gaveUp[k] = true; });
        };

        // MARK: looking up
        function lookup(text) {
            if (typeof text !== 'string' || !text) return null;
            if (has.call(dict, text)) return String(dict[text]);
            var bare = trim(text);
            if (bare && bare !== text && has.call(dict, bare)) return text.replace(bare, function () { return String(dict[bare]); });
            return null;
        }
        function gameValue(name, inside) {
            try {
                var n = Number(inside);
                if (name === 'n') { var a = n >= 1 ? $gameActors.actor(n) : null; return a ? a.name() : ''; }
                if (name === 'p') { var m = n >= 1 ? $gameParty.members()[n - 1] : null; return m ? m.name() : ''; }
                if (name === 'v') {
                    var value = String($gameVariables.value(n));
                    return value.replace(/\\V\[(\d+)\]/gi, function (_, i) { return String($gameVariables.value(Number(i))); });
                }
                if (name === 'g') return TextManager.currencyUnit;
            } catch (e) {}
            return '';
        }
        function joined(text) {
            var out = '';
            text.split('\n').forEach(function (part) {
                var line = trim(part);
                if (!line) return;
                if (out && (out.charCodeAt(out.length - 1) < 0x2000 || line.charCodeAt(0) < 0x2000)) out += ' ';
                out += line;
            });
            return out;
        }
        function piece(text) {
            var p = { before: '', key: '', after: '', source: text }, body = '', cursor = 0, m;
            CODES.lastIndex = 0;
            while ((m = CODES.exec(text))) {
                body += text.slice(cursor, m.index);
                cursor = m.index + m[0].length;
                var code = m[0], name = (/^\\([A-Za-z]+)/.exec(code) || ['', ''])[1].toLowerCase();
                if (code.slice(-1) === ']' && name) {
                    var inside = code.slice(name.length + 2, -1);
                    if (name === 'n' || name === 'p' || name === 'v') { body += gameValue(name, inside); continue; }
                    if (/^(r|rb|ruby|f)$/.test(name) && FOREIGN.test(inside)) { body += inside.split(/[,|、]/)[0]; continue; }
                } else if (name === 'g' && code.length === 2) { body += gameValue('g', ''); continue; }
                if (!trim(body)) { p.before += code; continue; }
                if (code === '\\^') { p.after += code; continue; }
                if (name === 'c' || (!name && code !== '\\$' && code !== '\\\\')) continue;
                p.before += code;
            }
            body += text.slice(cursor);
            p.key = joined(body);
            return p;
        }
        function isSpeaker(line, bare, next) {
            if (/^【[^】]*】.?$/.test(bare)) return true;
            if (!bare || bare.length > 14 || !next || /^[「『（(“"]/.test(bare) || /[。、！？…!?.,]$/.test(bare)) return false;
            return /^[「『（(“"]/.test(next) || /^\\[Cc]\[[1-9][0-9]*\].*\\[Cc]\[0\]\s*$/.test(line);
        }
        function pieces(text, message) {
            var lines = String(text).split('\n'), out = [], block = [];
            function flush() { if (block.length) out.push(piece(block.join('\n'))); block = []; }
            lines.forEach(function (line, i) {
                var bare = strip(line);
                if (!message || !bare) { flush(); block = [line]; flush(); return; }
                if (/^[・●■◆◇○※★☆→▼▶＊*\-]/.test(bare)) flush();
                block.push(line);
                if (i === 0 && lines.length > 1 && isSpeaker(line, bare, strip(lines[1]))) flush();
            });
            flush();
            return out;
        }
        /// Names in \N<...> of message plugins.
        function inCodes(codes) {
            return codes.replace(/<([^>]*)>/g, function (all, inside) {
                if (!FOREIGN.test(inside)) return all;
                var hit = lookup(inside);
                if (hit === null) { report(trim(inside)); return all; }
                return '<' + hit + '>';
            });
        }
        /// An MTool dictionary may know the text line by line, or between its codes.
        function byParts(text) {
            var parts = text.split(/(\\[A-Za-z]+\[[^\]]*\]|\\[A-Za-z]+<[^>]*>|\\[A-Za-z]+|\\[{}\\$.|!<>^]|\n)/), changed = false;
            for (var i = 0; i < parts.length; i += 2) {
                if (!parts[i] || !hasLetters(parts[i])) continue;
                var hit = lookup(parts[i]);
                if (hit !== null) { parts[i] = hit; changed = true; } else if (!live) report(trim(parts[i]));
            }
            return changed ? parts.join('') : null;
        }
        function translate(text, message) {
            var source = String(text), found = lookup(source);
            if (found !== null) return found;
            if (live && !FOREIGN.test(source)) return source;
            if (!live) { found = byParts(source); return found === null ? source : found; }
            var changed = false;
            var out = pieces(source, message).map(function (p) {
                if (!FOREIGN.test(p.key)) {
                    if (FOREIGN.test(p.before)) { changed = true; return inCodes(p.source); }
                    return p.source;
                }
                var english = lookup(p.key);
                if (english === null) {
                    var parts = byParts(p.source);
                    report(p.key);
                    if (parts === null) return p.source;
                    changed = true;
                    return parts;
                }
                changed = true;
                return inCodes(p.before) + english + p.after;
            });
            return changed ? out.join('\n') : source;
        }
        window.__nexTranslate = translate;
        window.__nexPieces = function (text, message) { return pieces(text, message).map(function (p) { return [p.before, p.key, p.after]; }); };

        /// true while the English of any of these texts is on its way.
        function missing(texts, message) {
            var wait = false;
            texts.forEach(function (text) {
                if (typeof text !== 'string' || !FOREIGN.test(text)) return;
                translate(text, message);
                if (lookup(text) !== null) return;
                pieces(text, message).forEach(function (p) {
                    if (has.call(waiting, p.key) && !has.call(gaveUp, p.key)) wait = true;
                });
            });
            return wait;
        }

        // MARK: fitting English into the window (RPG Maker does not wrap)
        function plain(line) { return String(line).replace(CODES, ''); }
        function wrapTo(win, text, width) {
            var out = [];
            String(text).split('\n').forEach(function (line) {
                if (line.indexOf(' ') < 0 || win.textWidth(plain(line)) <= width) { out.push(line); return; }
                var words = line.split(' '), cur = '';
                for (var i = 0; i < words.length; i++) {
                    var next = cur ? cur + ' ' + words[i] : words[i];
                    if (cur && win.textWidth(plain(next)) > width) { out.push(cur); cur = words[i]; } else cur = next;
                }
                if (cur) out.push(cur);
            });
            return out;
        }
        function innerWidth(win) {
            if (typeof win.innerWidth === 'number') return win.innerWidth;
            return win.contentsWidth ? win.contentsWidth() : win.width - 36;
        }
        function wrap(win, text, help) {
            if (!win.textWidth) return text;
            var width = innerWidth(win) - (help ? 8 : 4);
            try {
                if (!help && $gameMessage.faceName && $gameMessage.faceName()) width -= (ImageManager.faceWidth || 144) + 24;
            } catch (e) {}
            if (!(width > 40)) return text;
            var lines = wrapTo(win, text, width);
            if (!help) return lines.join('\n');
            var rows = 2;
            try { rows = Math.max(1, Math.floor((win.innerHeight || win.contentsHeight()) / win.lineHeight())); } catch (e) {}
            if (lines.length <= rows) return lines.join('\n');
            // A description that doesn't fit gets the next smaller letters.
            var size = 28;
            try { size = win.contents.fontSize || 28; } catch (e) {}
            return size > 20 ? '\\}' + wrapTo(win, text, width * size / (size - 12)).join('\n') : lines.join('\n');
        }

        // MARK: drawing open windows again
        var redraw = 0;
        function redrawSoon() { if (!redraw) redraw = setTimeout(redrawNow, 250); }
        function redrawNow() {
            redraw = 0;
            terms();
            try {
                (function walk(node, depth) {
                    if (!node || depth > 6) return;
                    if (node instanceof Window_Base && node.__nexForeign && node.visible !== false && typeof node.refresh === 'function') {
                        node.__nexForeign = false;
                        if (!isMessage(node) && !(typeof Window_ChoiceList !== 'undefined' && node instanceof Window_ChoiceList)) {
                            try { node.refresh(); } catch (e) {}
                        }
                    }
                    (node.children || []).slice().forEach(function (c) { walk(c, depth + 1); });
                })(SceneManager._scene, 0);
            } catch (e) {}
        }
        /// "%1 takes %2 damage!": the sentence with its places is translated once, not again for every number.
        function terms() {
            try {
                var all = $dataSystem.terms.messages;
                for (var k in all) {
                    if (!FOREIGN.test(all[k])) continue;
                    var english = lookup(all[k]);
                    if (english === null) { report(all[k]); continue; }
                    var places = function (t) { return (t.match(/%\d/g) || []).sort().join(); };
                    if (places(english) === places(all[k])) all[k] = english;
                }
            } catch (e) {}
        }
        function isMessage(win) {
            return (typeof Window_Message !== 'undefined' && win instanceof Window_Message)
                || (typeof Window_ScrollText !== 'undefined' && win instanceof Window_ScrollText);
        }
        function isHelp(win) { return typeof Window_Help !== 'undefined' && win instanceof Window_Help; }

        // MARK: waiting for a message's English
        var LIMIT = 5000, late = 0, since = 0, heldText = null;
        function hold() {
            if (!live || late >= 3 || typeof $gameMessage === 'undefined' || !$gameMessage) return false;
            var text = '', others = [];
            try {
                text = $gameMessage.allText ? $gameMessage.allText() : '';
                others = ($gameMessage.choices && $gameMessage.choices()) || [];
                if ($gameMessage.speakerName) others = others.concat([$gameMessage.speakerName()]);
            } catch (e) { return false; }
            var id = text + '\u0000' + others.join('\u0000');
            if (!missing([text], true) & !missing(others, false)) { if (heldText === id) late = 0; heldText = null; return false; }
            var now = Date.now();
            if (heldText !== id) { heldText = id; since = now; }
            if (now - since < LIMIT) return true;
            // It took too long: this one is shown as it is. After three in a row nothing waits any more.
            Object.keys(waiting).forEach(function (k) { gaveUp[k] = true; delete waiting[k]; });
            late++;
            heldText = null;
            return false;
        }

        (function hook(tries) {
            // The first scene exists once every plugin is loaded: wrapped last, translated first.
            if (typeof Window_Base === 'undefined' || typeof Bitmap === 'undefined' || typeof SceneManager === 'undefined' || !SceneManager._scene) {
                if (tries < 3000) setTimeout(function () { hook(tries + 1); }, 40);
                return;
            }
            if (Window_Base.prototype.__nexTranslated) return;
            Window_Base.prototype.__nexTranslated = true;
            var convert = Window_Base.prototype.convertEscapeCharacters;
            Window_Base.prototype.convertEscapeCharacters = function (text) {
                var source = String(text), message = isMessage(this), help = isHelp(this), out = source;
                try {
                    out = translate(source, message || help);
                    if (out !== source && (message || help)) out = wrap(this, out, help);
                    if (FOREIGN.test(out)) this.__nexForeign = true;
                } catch (e) { out = source; }
                return convert.call(this, out);
            };
            var windowText = Window_Base.prototype.drawText;
            Window_Base.prototype.drawText = function (text) {
                if (typeof text === 'string' && FOREIGN.test(text) && lookup(text) === null) this.__nexForeign = true;
                return windowText.apply(this, arguments);
            };
            var drawText = Bitmap.prototype.drawText;
            Bitmap.prototype.drawText = function (text) {
                if (typeof text === 'string' && text && hasLetters(text)) {
                    var found = lookup(text);
                    // Plugins draw messages letter by letter: single letters are not words.
                    if (found === null && trim(text).length > 1) report(trim(text));
                    if (found !== null) {
                        var args = Array.prototype.slice.call(arguments);
                        args[0] = found;
                        return drawText.apply(this, args);
                    }
                }
                return drawText.apply(this, arguments);
            };
            if (!live) return;
            terms();
            if (typeof Window_Message !== 'undefined') {
                var wait = Window_Message.prototype.updateWait;
                Window_Message.prototype.updateWait = function () {
                    if (!this._textState && $gameMessage && $gameMessage.isBusy && $gameMessage.isBusy()
                        && !($gameMessage.scrollMode && $gameMessage.scrollMode())
                        && !(this.isAnySubWindowActive && this.isAnySubWindowActive()) && hold()) return true;
                    return wait.apply(this, arguments);
                };
            }
            if (typeof Window_ScrollText !== 'undefined') {
                var scroll = Window_ScrollText.prototype.startMessage;
                Window_ScrollText.prototype.startMessage = function () {
                    if (hold()) return;
                    return scroll.apply(this, arguments);
                };
            }
        })(0);
    })();
    """#
}
