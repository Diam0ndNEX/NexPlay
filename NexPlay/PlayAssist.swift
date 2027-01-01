import UIKit
import SwiftUI
import WebKit

// Play Assist (5.0.0), RPG Maker MV/MZ, and save states for Twine SugarCube stories (6.0.0). Shown in the Game Panel
// (6.1.0); this feature adds no menu entries itself.
// - Save states (manual, quick, auto): RPG Maker = the game's own save contents (DataManager.makeSaveContents through
//   JsonEx); SugarCube = Save.base64.save()/Save.serialize(). Kept by NexPlay in SaveStates/<game-uuid>/, outside the
//   game's save slots, so they never touch the game's save files. RPG Maker loading does what Scene_Load does.
// - Rewind (RPG Maker): in-memory snapshots every 15 s on the map (last 5 minutes). Every load first keeps where
//   you were, so a load or rewind can be undone.
// - Message log (backlog), instant text, auto-advance (RPG Maker).
// Options are per game in SaveStates/<game-uuid>/options.json (also the Game Tools volume).

enum PlayAssist {
    /// Engines with save states.
    static func supports(_ game: Game) -> Bool {
        game.engine.isRPGMaker || game.engine == .twine || game.engine == .tyrano || game.engine == .renpy
    }

    /// 9.9.0: TyranoScript save states: Tyrano's own snapshot (kag.menu.snapSave without a thumbnail, the data its
    /// save slots hold) as JSON, loaded back with kag.menu.loadGameData like its Load screen. The game's own pending
    /// snapshot is put back so its next save isn't ours.
    static let tyranoScript = #"""
    (function () {
        if (window.__nexAssist) return;
        var A = window.__nexAssist = {};
        function kag() {
            var T = window.TYRANO;
            return T && T.kag && T.kag.menu && T.kag.stat && typeof T.kag.menu.snapSave === 'function' ? T.kag : null;
        }
        function fail(text) { return JSON.stringify({ ok: false, error: text }); }
        A.setOptions = function () { return 'ok'; };
        A.capture = function () {
            var K = kag();
            if (!K) return fail('TyranoScript is still starting.');
            try {
                var old = K.menu.snap;
                var title = K.stat.current_save_str || '';
                K.menu.snapSave(title, function () {}, 'false');
                var snap = K.menu.snap;
                K.menu.snap = old;
                if (!snap || !snap.stat) return fail('The game could not be captured here.');
                var where = '';
                try { where = String(snap.title || K.stat.current_scenario || ''); } catch (e) {}
                return JSON.stringify({ ok: true, data: JSON.stringify(snap), map: where, playtime: '', leader: '', level: 0, shot: '' });
            } catch (e) { return fail('TyranoScript: ' + String((e && e.message) || e)); }
        };
        A.restore = function (data) {
            var K = kag();
            if (!K || typeof K.menu.loadGameData !== 'function') return 'TyranoScript is still starting.';
            try {
                var snap = JSON.parse(data);
                var next = 'no';
                if (snap.stat && snap.stat.load_auto_next === true) { snap.stat.load_auto_next = false; next = 'yes'; }
                K.menu.loadGameData(snap, { auto_next: next });
                return 'ok';
            } catch (e) { return 'TyranoScript: ' + String((e && e.message) || e); }
        };
        A.rewindList = function () { return '[]'; };
        A.rewindTo = function () { return 'Rewind is not available in TyranoScript games.'; };
        A.logJSON = function () { return '[]'; };
    })();
    """#

    /// 9.9.0: Ren'Py save states: Ren'Py saves itself (renpy.save into a hidden slot, the same file its Save screen
    /// writes), NexPlay keeps the file's bytes, and loading writes them back and runs renpy.load through the
    /// _nexplay_run screen like a button press (RenPyRuntime.webCompat). Works on Ren'Py 7 and 8.
    static let renpyScript = #"""
    (function () {
        if (window.__nexAssist) return;
        var A = window.__nexAssist = {};
        var CAPTURE = [
            'try:',
            '    import os, base64',
            '    if renpy.store.main_menu:',
            '        raise Exception("Start or load a game first.")',
            '    for _n in os.listdir(renpy.config.savedir):',
            '        if _n.startswith("_nexstate"):',
            '            os.remove(os.path.join(renpy.config.savedir, _n))',
            '    try:',
            '        renpy.take_screenshot()',
            '    except Exception:',
            '        pass',
            '    renpy.save("_nexstate", extra_info="NexPlay state")',
            '    _nex_files = [n for n in os.listdir(renpy.config.savedir) if n.startswith("_nexstate") and n.endswith(".save")]',
            '    if not _nex_files:',
            '        raise Exception("Ren\'Py did not write the state.")',
            '    with open(os.path.join(renpy.config.savedir, _nex_files[0]), "rb") as _f:',
            '        _nex_data = base64.b64encode(_f.read())',
            '    if not isinstance(_nex_data, str):',
            '        _nex_data = _nex_data.decode("ascii")',
            '    _nex_where = ""',
            '    try:',
            '        _nex_where = str(renpy.store.save_name or "")',
            '    except Exception:',
            '        pass',
            '    try:',
            '        renpy.unlink_save("_nexstate")',
            '    except Exception:',
            '        pass',
            '    result = "ok:" + _nex_where.replace("|", "/") + "|" + _nex_files[0] + "|" + _nex_data',
            'except Exception as e:',
            '    result = "error:" + str(e)'
        ].join('\n');
        function restoreCode(name, b64) {
            return [
                'try:',
                '    import os, base64',
                '    with open(os.path.join(renpy.config.savedir, ' + JSON.stringify(name) + '), "wb") as _f:',
                '        _f.write(base64.b64decode(' + JSON.stringify(b64) + '))',
                '    try:',
                '        renpy.loadsave.location.scan()',
                '    except Exception:',
                '        pass',
                '    renpy.show_screen("_nexplay_run", renpy.store.Function(renpy.load, "_nexstate"))',
                '    renpy.restart_interaction()',
                '    result = "ok"',
                'except Exception as e:',
                '    result = "Ren\'Py: " + str(e)'
            ].join('\n');
        }
        A.setOptions = function () { return 'ok'; };
        A.capture = async function () {
            if (typeof renpy_exec !== 'function') return JSON.stringify({ ok: false, error: "Ren'Py is still starting. Wait for the main menu." });
            var out = String(await renpy_exec(CAPTURE));
            if (out.indexOf('ok:') !== 0) return JSON.stringify({ ok: false, error: out.replace(/^error:/, '') || "Ren'Py didn't answer." });
            var rest = out.slice(3);
            var a = rest.indexOf('|'), b = rest.indexOf('|', a + 1);
            var where = rest.slice(0, a), name = rest.slice(a + 1, b), data = rest.slice(b + 1);
            return JSON.stringify({ ok: true, data: name + '|' + data, map: where, playtime: '', leader: '', level: 0, shot: '' });
        };
        A.restore = async function (payload) {
            if (typeof renpy_exec !== 'function') return "Ren'Py is still starting.";
            var cut = payload.indexOf('|');
            if (cut < 0) return 'This state is damaged.';
            var out = String(await renpy_exec(restoreCode(payload.slice(0, cut), payload.slice(cut + 1))));
            return out;
        };
        A.rewindList = function () { return '[]'; };
        A.rewindTo = function () { return "Rewind is not available in Ren'Py games. Use Step Back."; };
        A.logJSON = function () { return '[]'; };
    })();
    """#

    /// Ren'Py and TyranoScript keep their own quick slot for Quick Save / Quick Load (shown in the game's Load
    /// screen); NexPlay's states are the extra Save States there.
    static func statesForQuick(_ game: Game) -> Bool {
        supports(game) && game.engine != .tyrano && game.engine != .renpy
    }

    /// SugarCube save states and history. Harlowe/Snowman stories have no save API, so they get a clear message.
    static let twineScript = #"""
    (function () {
        if (window.__nexAssist) return;
        var A = window.__nexAssist = {};
        function sc() {
            var S = window.SugarCube;
            return S && S.Save && S.State ? S : null;
        }
        function missing() {
            if (document.querySelector('tw-story')) return 'Save states work in SugarCube stories. This story uses another Twine format (Harlowe).';
            return 'The story is still starting, or it is not a SugarCube story.';
        }
        A.setOptions = function () { return 'ok'; };
        A.capture = function () {
            try {
                var S = sc();
                if (!S) return JSON.stringify({ ok: false, error: missing() });
                var data = null;
                if (S.Save.base64 && typeof S.Save.base64.save === 'function') data = S.Save.base64.save();
                else if (typeof S.Save.serialize === 'function') data = S.Save.serialize();
                if (typeof data !== 'string' || !data) return JSON.stringify({ ok: false, error: 'The story does not allow saving here.' });
                return JSON.stringify({ ok: true, data: data, map: String(S.State.passage || ''), playtime: '', leader: '', level: 0, shot: '' });
            } catch (e) { return JSON.stringify({ ok: false, error: String((e && e.message) || e) }); }
        };
        A.restore = function (data) {
            try {
                var S = sc();
                if (!S) return missing();
                var result;
                if (S.Save.base64 && typeof S.Save.base64.load === 'function') result = S.Save.base64.load(data);
                else if (typeof S.Save.deserialize === 'function') result = S.Save.deserialize(data);
                else return 'This SugarCube version cannot load states.';
                if (result && typeof result.then === 'function') {
                    return result.then(function () { return 'ok'; }, function (e) { return String((e && e.message) || e); });
                }
                if (result === null) return 'The story could not read this state.';
                return 'ok';
            } catch (e) { return String((e && e.message) || e); }
        };
        A.rewindList = function () { return '[]'; };
        A.rewindTo = function () { return 'Rewind is not available in Twine stories. Use Story: Back.'; };
        A.logJSON = function () { return '[]'; };
        A.back = function () {
            var S = sc();
            if (!S || !S.Engine || !S.Engine.backward) return missing();
            return S.Engine.backward() ? 'ok' : 'Nothing to go back to.';
        };
        A.forward = function () {
            var S = sc();
            if (!S || !S.Engine || !S.Engine.forward) return missing();
            return S.Engine.forward() ? 'ok' : 'Nothing to go forward to.';
        };
    })();
    """#

    static let script = #"""
    (function () {
        if (window.__nexAssist) return;
        var A = window.__nexAssist = { instant: false, auto: 0, rewind: true, every: 20000, max: 15, ring: [], last: 0, frame: -1, log: [], seq: 0, cost: 0, sideEffect: '' };
        function ready() {
            return typeof SceneManager !== 'undefined' && typeof DataManager !== 'undefined' && typeof Scene_Map !== 'undefined'
                && typeof JsonEx !== 'undefined' && typeof $dataSystem !== 'undefined' && !!$dataSystem
                && (!DataManager.isDatabaseLoaded || DataManager.isDatabaseLoaded());
        }
        function started() {
            return typeof $gameSystem !== 'undefined' && !!$gameSystem && typeof $gamePlayer !== 'undefined' && !!$gamePlayer
                && typeof $gameMap !== 'undefined' && !!$gameMap;
        }
        function booting() {
            return typeof Scene_Boot !== 'undefined' && SceneManager._scene instanceof Scene_Boot;
        }
        function problem() {
            if (!ready() || booting()) return 'The game is still starting.';
            if (!started()) return 'Start or load a game first.';
            if (!(SceneManager._scene instanceof Scene_Map)) return 'Go back to the map first (close menus, finish the battle).';
            if (SceneManager.isSceneChanging && SceneManager.isSceneChanging()) return 'Wait a moment and try again.';
            if ($gamePlayer.isTransferring && $gamePlayer.isTransferring()) return 'Wait until the map has loaded.';
            if (typeof $gameMessage !== 'undefined' && $gameMessage && $gameMessage.isBusy()) return 'Close the message first.';
            if ($gameMap.isEventRunning && $gameMap.isEventRunning()) return 'Wait until the event ends.';
            return '';
        }
        // 8.18.0: taking a state must not change the game. Some games run their own code when they are saved
        // (plugins on onBeforeSave/makeSaveContents: a message, a common event, a sound). The rewind snapshot every
        // 15 s on the map then showed that message again and again whenever the player stood still. Now:
        // rewind never calls onBeforeSave, the game's message/event state is checked before and after, anything
        // a save hook started is undone, and rewind turns itself off for this session (logged).
        function busyState() {
            var out = { msg: false, ev: false, ce: 0, q: 0 };
            try { out.msg = !!($gameMessage && $gameMessage.isBusy && $gameMessage.isBusy()); } catch (e) {}
            try { out.ev = !!($gameMap && $gameMap.isEventRunning && $gameMap.isEventRunning()); } catch (e) {}
            try { out.ce = ($gameTemp && $gameTemp._commonEventId) || 0; } catch (e) {}
            try { out.q = ($gameTemp && $gameTemp._commonEventQueue && $gameTemp._commonEventQueue.length) || 0; } catch (e) {}
            return out;
        }
        function undoSideEffects(before) {
            var after = busyState(), what = [];
            if (after.msg && !before.msg) { what.push('a message'); try { $gameMessage.clear(); } catch (e) {} }
            if (after.ce && !before.ce) { what.push('common event ' + after.ce); try { $gameTemp.clearCommonEvent ? $gameTemp.clearCommonEvent() : ($gameTemp._commonEventId = 0); } catch (e) {} }
            if (after.q > before.q) { what.push('a common event'); try { $gameTemp._commonEventQueue.length = before.q; } catch (e) {} }
            if (after.ev && !before.ev) what.push('an event');
            return what;
        }
        function contents(forRewind) {
            var before = busyState();
            var count = $gameSystem._saveCount;
            if (!forRewind && $gameSystem.onBeforeSave) $gameSystem.onBeforeSave();
            $gameSystem._saveCount = count;
            var t0 = Date.now();
            var data = JsonEx.stringify(DataManager.makeSaveContents());
            A.cost = Date.now() - t0;
            var what = undoSideEffects(before);
            if (what.length) {
                A.sideEffect = what.join(', ');
                if (A.rewind) {
                    A.rewind = false;
                    A.ring = [];
                    note('rewind turned off for this session: saving the game started ' + A.sideEffect + ' (the game runs code when it saves)');
                }
            }
            return data;
        }
        function note(text) {
            try { window.webkit.messageHandlers.nexLog.postMessage('play assist: ' + text); } catch (e) {}
        }
        function meta() {
            var out = { map: '', playtime: '', leader: '', level: 0 };
            try { out.map = String($gameMap.displayName() || ''); } catch (e) {}
            try {
                if (!out.map && typeof $dataMapInfos !== 'undefined' && $dataMapInfos && $dataMapInfos[$gameMap.mapId()]) {
                    out.map = String($dataMapInfos[$gameMap.mapId()].name || '');
                }
            } catch (e) {}
            try { out.playtime = String($gameSystem.playtimeText()); } catch (e) {}
            try { var l = $gameParty.leader(); if (l) { out.leader = String(l.name()); out.level = Number(l.level) || 0; } } catch (e) {}
            return out;
        }
        function shot() {
            try {
                var bmp = SceneManager.snap();
                var src = bmp.canvas || bmp._canvas;
                if (!src || !src.width) return '';
                var w = 320, h = Math.max(1, Math.round(src.height * w / src.width));
                var c = document.createElement('canvas');
                c.width = w; c.height = h;
                c.getContext('2d').drawImage(src, 0, 0, w, h);
                var url = c.toDataURL('image/jpeg', 0.75);
                try { if (bmp.destroy) bmp.destroy(); } catch (e) {}
                return url;
            } catch (e) { return ''; }
        }
        function remember(label) {
            var data = contents(true);
            if (!A.rewind) return;
            A.ring.push({ t: Date.now(), data: data, map: label || '' });
            // 8.18.0: at most ~12 MB of snapshots (8.18.3: was 24) (big saves times 20 snapshots ran the page out of memory).
            var total = 0;
            for (var i = 0; i < A.ring.length; i++) total += A.ring[i].data.length;
            while (A.ring.length > A.max || (A.ring.length > 2 && total > 12e6)) total -= A.ring.shift().data.length;
            // A slow save (big game) makes the frame stutter; take snapshots less often then.
            if (A.cost > 120) {
                A.rewind = false;
                A.ring = [];
                note('rewind turned off for this session: one snapshot took ' + A.cost + ' ms (the game stuttered)');
            } else if (A.cost > 40) {
                A.every = Math.min(120000, Math.max(A.every, A.cost * 1000));
            }
        }
        A.setOptions = function (o) {
            A.instant = !!o.instant;
            A.auto = Number(o.auto) || 0;
            // A session where saving had side effects keeps rewind off.
            A.rewind = !!o.rewind && !A.sideEffect;
            if (!A.rewind) A.ring = [];
            return 'ok';
        };
        A.capture = function (withShot) {
            try {
                var why = problem();
                if (why) return JSON.stringify({ ok: false, error: why });
                var m = meta();
                return JSON.stringify({ ok: true, data: contents(false), map: m.map, playtime: m.playtime, leader: m.leader,
                    level: m.level, shot: withShot ? shot() : '', cost: A.cost || 0, sideEffect: A.sideEffect || '' });
            } catch (e) { return JSON.stringify({ ok: false, error: String((e && e.message) || e) }); }
        };
        // 10.0.3: a state loads the way the game's own Load screen does: the current scene (map, battle, menu) ends
        // first, then a small scene of NexPlay's swaps in the saved data, then the map starts. Before, the data was
        // swapped under the running scene: a battle stayed on screen with the loaded party, and a busy map kept
        // updating the loaded events against the old map's data until it let go (errors in some games).
        function applySaved(saved) {
            DataManager.createGameObjects();
            DataManager.extractSaveContents(saved);
            if (DataManager.correctDataErrors) DataManager.correctDataErrors();
            if ($gameSystem.onAfterLoad) $gameSystem.onAfterLoad();
            if (typeof Scene_Load !== 'undefined' && Scene_Load.prototype.reloadMapIfUpdated) {
                Scene_Load.prototype.reloadMapIfUpdated.call(SceneManager._scene);
            }
        }
        // 10.1.3: made on first use. This script runs when the page starts, before the game's scripts define
        // Scene_Base; building the class here (10.0.3-10.1.2) threw and took every save-state function with it.
        var NexLoadScene = null;
        function loadScene() {
            if (NexLoadScene) return NexLoadScene;
            NexLoadScene = function () { this.initialize.apply(this, arguments); };
            NexLoadScene.prototype = Object.create(Scene_Base.prototype);
            NexLoadScene.prototype.constructor = NexLoadScene;
            defineLoadScene(NexLoadScene);
            return NexLoadScene;
        }
        function defineLoadScene(NexLoadScene) {
        NexLoadScene.prototype.create = function () {
            Scene_Base.prototype.create.call(this);
            var job = A.pending;
            A.pending = null;
            if (!job) return;
            try { if (typeof BattleManager !== 'undefined' && BattleManager.initMembers) BattleManager.initMembers(); } catch (e) {}
            try {
                applySaved(job.saved);
                note('loaded the state');
            } catch (e) {
                note('loading the state failed (' + String((e && e.message) || e) + '); back to where you were');
                try { if (job.backup) applySaved(JsonEx.parse(job.backup)); } catch (e2) {}
            }
            if (SceneManager._stack) SceneManager._stack = [];
        };
        NexLoadScene.prototype.start = function () {
            Scene_Base.prototype.start.call(this);
            SceneManager.goto(Scene_Map);
        };
        }
        A.restore = function (data) {
            try {
                if (!ready() || booting()) return 'The game is still starting.';
                if (SceneManager.isSceneChanging && SceneManager.isSceneChanging()) return 'Wait a moment and try again.';
                var saved = JsonEx.parse(data);
                // Keep where we are, so the load can be undone with Rewind.
                try { if (!problem()) remember((meta().map || 'Map') + ' (before load)'); } catch (e) {}
                var backup = '';
                try { backup = JsonEx.stringify(DataManager.makeSaveContents()); } catch (e) {}
                try { if (AudioManager.stopMe) AudioManager.stopMe(); } catch (e) {}
                A.pending = { saved: saved, backup: backup };
                SceneManager.goto(loadScene());
                // The scene on screen may say it is busy (a window closing, a battle running): it ends now anyway.
                var current = SceneManager._scene;
                if (current) current.isBusy = function () { return false; };
                A.last = Date.now();
                return 'ok';
            } catch (e) { return String((e && e.message) || e); }
        };
        A.rewindList = function () {
            var now = Date.now(), out = [];
            for (var i = A.ring.length - 1; i >= 0; i--) {
                out.push({ index: i, ago: Math.max(0, Math.round((now - A.ring[i].t) / 1000)), map: String(A.ring[i].map || '') });
            }
            return JSON.stringify(out);
        };
        A.rewindTo = function (index) {
            var item = A.ring[index];
            if (!item) return 'That rewind point is gone.';
            A.ring = A.ring.slice(0, index + 1);
            return A.restore(item.data);
        };
        var failures = 0;
        setInterval(function () {
            try {
                if (!A.rewind || document.hidden || Date.now() - A.last < A.every) return;
                if (problem()) return;
                var frame = (typeof Graphics !== 'undefined' && Graphics.frameCount) || 0;
                if (frame === A.frame) return; // paused: nothing changed
                // Snapshots are taken while the player walks or stands, not in the middle of a scene change.
                if ($gamePlayer.isMoving && $gamePlayer.isMoving() && Date.now() - A.last < A.every * 2) return;
                A.frame = frame;
                A.last = Date.now();
                remember(meta().map);
                failures = 0;
            } catch (e) {
                failures += 1;
                if (failures === 1) note('rewind snapshot failed: ' + String((e && e.message) || e));
                if (failures >= 3) { A.rewind = false; A.ring = []; note('rewind turned off for this session after 3 failed snapshots'); }
            }
        }, 1000);

        function strip(text) {
            var s = String(text == null ? '' : text);
            try { s = Window_Base.prototype.convertEscapeCharacters.call(Window_Base.prototype, s); } catch (e) {}
            s = s.replace(/\x1b[A-Za-z]+\[[^\]]*\]/g, '').replace(/\x1b[A-Za-z]+/g, '').replace(/\x1b./g, '');
            return s.replace(/[ \t]+\n/g, '\n').trim();
        }
        function addLog(name, text, choice) {
            var t = strip(text);
            if (!t) return;
            A.seq += 1;
            A.log.push({ i: A.seq, n: strip(name), t: t, c: !!choice });
            while (A.log.length > 400) A.log.shift();
        }
        A.logJSON = function () { return JSON.stringify(A.log); };
        (function hook() {
            if (typeof Window_Message === 'undefined' || typeof Game_Message === 'undefined' || typeof Window_Base === 'undefined') {
                setTimeout(hook, 500);
                return;
            }
            if (Window_Message.prototype.__nexAssist) return;
            Window_Message.prototype.__nexAssist = true;
            var start = Window_Message.prototype.startMessage;
            Window_Message.prototype.startMessage = function () {
                try {
                    var name = $gameMessage.speakerName ? $gameMessage.speakerName() : '';
                    addLog(name, $gameMessage.allText(), false);
                } catch (e) {}
                this.__nexPauseAt = 0;
                return start.apply(this, arguments);
            };
            var showFast = Window_Message.prototype.updateShowFast;
            Window_Message.prototype.updateShowFast = function () {
                var result = showFast.apply(this, arguments);
                if (A.instant) { this._showFast = true; this._lineShowFast = true; }
                return result;
            };
            var startPause = Window_Message.prototype.startPause;
            Window_Message.prototype.startPause = function () {
                this.__nexPauseAt = Date.now();
                return startPause.apply(this, arguments);
            };
            var triggered = Window_Message.prototype.isTriggered;
            Window_Message.prototype.isTriggered = function () {
                if (triggered.apply(this, arguments)) return true;
                if (A.auto > 0 && this.pause && this.__nexPauseAt && Date.now() - this.__nexPauseAt >= A.auto * 1000) {
                    this.__nexPauseAt = 0;
                    return true;
                }
                return false;
            };
            var onChoice = Game_Message.prototype.onChoice;
            Game_Message.prototype.onChoice = function (n) {
                try {
                    var list = this.choices ? this.choices() : [];
                    if (n >= 0 && list[n] != null) addLog('', '\u25B8 ' + list[n], true);
                } catch (e) {}
                return onChoice.apply(this, arguments);
            };
        })();
    })();
    """#
}

/// 11.0.0: the state the next start of a game should load.
@MainActor
enum StateResume {
    private static var asked: (game: UUID, state: UUID, date: Date)?

    static func ask(_ state: UUID, for game: UUID) { asked = (game, state, Date()) }
    static func cancel() { asked = nil }

    /// Used once, and only by a start that follows soon.
    static func take(for game: UUID) -> UUID? {
        guard let request = asked, request.game == game else { return nil }
        asked = nil
        return Date().timeIntervalSince(request.date) < 180 ? request.state : nil
    }
}

// MARK: - Options

/// Per-game Play Assist and Game Tools options (SaveStates/<game-uuid>/options.json).
struct AssistOptions: Codable, Equatable {
    var instantText = false
    /// Seconds before a finished message goes on by itself; 0 is off.
    var autoAdvance: Double = 0
    /// Minutes between auto states; 0 is off.
    var autoStateMinutes = 10
    var rewind = true
    /// Game Tools volume, 0...1.
    var volume: Double = 1
    /// 7.2.0: PowerProfile raw value; "" follows the app default.
    var power: String = ""
    /// 8.11.0: Picture (Game Panel > Display). "" = the game's own sizing, else "fit", "fill" or "stretch" (scaled to the
    /// screen); the whole screen instead of the safe area; zoom and the view's offset (-1...1); sharp pixels.
    var pictureFit: String = ""
    var pictureFull = false
    var pictureZoom: Double = 1
    var pictureX: Double = 0
    var pictureY: Double = 0
    var pictureSharp = false
    /// 11.0.0 Screen Effects (ScreenEffects.swift): ScreenEffect raw value, its strength, night warmth, extra dimming (0...1).
    var effect: String = ""
    var effectStrength: Double = 0.6
    var warmth: Double = 0
    var dimming: Double = 0

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        instantText = try container.decodeIfPresent(Bool.self, forKey: .instantText) ?? false
        autoAdvance = try container.decodeIfPresent(Double.self, forKey: .autoAdvance) ?? 0
        autoStateMinutes = try container.decodeIfPresent(Int.self, forKey: .autoStateMinutes) ?? 10
        rewind = try container.decodeIfPresent(Bool.self, forKey: .rewind) ?? true
        volume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        power = try container.decodeIfPresent(String.self, forKey: .power) ?? ""
        pictureFit = try container.decodeIfPresent(String.self, forKey: .pictureFit) ?? ""
        pictureFull = try container.decodeIfPresent(Bool.self, forKey: .pictureFull) ?? false
        pictureZoom = try container.decodeIfPresent(Double.self, forKey: .pictureZoom) ?? 1
        pictureX = try container.decodeIfPresent(Double.self, forKey: .pictureX) ?? 0
        pictureY = try container.decodeIfPresent(Double.self, forKey: .pictureY) ?? 0
        pictureSharp = try container.decodeIfPresent(Bool.self, forKey: .pictureSharp) ?? false
        effect = try container.decodeIfPresent(String.self, forKey: .effect) ?? ""
        effectStrength = try container.decodeIfPresent(Double.self, forKey: .effectStrength) ?? 0.6
        warmth = try container.decodeIfPresent(Double.self, forKey: .warmth) ?? 0
        dimming = try container.decodeIfPresent(Double.self, forKey: .dimming) ?? 0
    }

    private static func url(_ gameID: UUID) -> URL {
        SaveStateStore.folder(for: gameID).appendingPathComponent("options.json")
    }

    static func load(for gameID: UUID) -> AssistOptions {
        guard let data = try? Data(contentsOf: url(gameID)),
              let options = try? JSONDecoder().decode(AssistOptions.self, from: data) else { return AssistOptions() }
        return options
    }

    func save(for gameID: UUID) {
        try? FileManager.default.createDirectory(at: SaveStateStore.folder(for: gameID), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(self) {
            try? data.write(to: AssistOptions.url(gameID), options: .atomic)
        }
    }
}

// MARK: - Stored states

struct SaveStateInfo: Codable, Identifiable, Hashable {
    enum Kind: String, Codable, Hashable {
        case manual, quick, auto

        var title: String {
            switch self {
            case .manual: return "STATE"
            case .quick: return "QUICK"
            case .auto: return "AUTO"
            }
        }

        var color: Color {
            switch self {
            case .manual: return .purple
            case .quick: return .orange
            case .auto: return .teal
            }
        }
    }

    var id: UUID = UUID()
    var kind: Kind
    var date: Date = Date()
    var map: String = ""
    var playtime: String = ""
    var leader: String = ""
    var level: Int = 0
    var bytes: Int = 0
}

/// Save states on disk: SaveStates/<game-uuid>/states.json (the list), <state-uuid>.json (save contents),
/// <state-uuid>.jpg (thumbnail). LibraryStore.delete removes the folder with the game.
enum SaveStateStore {
    /// Auto states kept per game.
    static let autoKeep = 3

    static var root: URL { Paths.support.appendingPathComponent("SaveStates", isDirectory: true) }

    static func folder(for gameID: UUID) -> URL {
        root.appendingPathComponent(gameID.uuidString, isDirectory: true)
    }

    static func dataURL(_ info: SaveStateInfo, gameID: UUID) -> URL {
        folder(for: gameID).appendingPathComponent(info.id.uuidString + ".json")
    }

    static func imageURL(_ info: SaveStateInfo, gameID: UUID) -> URL {
        folder(for: gameID).appendingPathComponent(info.id.uuidString + ".jpg")
    }

    private static func indexURL(_ gameID: UUID) -> URL {
        folder(for: gameID).appendingPathComponent("states.json")
    }

    /// The game's states, newest first.
    static func list(for gameID: UUID) -> [SaveStateInfo] {
        guard let data = try? Data(contentsOf: indexURL(gameID)),
              let items = try? JSONDecoder().decode([SaveStateInfo].self, from: data) else { return [] }
        return items.sorted { $0.date > $1.date }
    }

    private static func write(_ items: [SaveStateInfo], gameID: UUID) throws {
        let data = try JSONEncoder().encode(items)
        try data.write(to: indexURL(gameID), options: .atomic)
    }

    /// 9.11.0: replaces the list (SyncFolder after merging the states of another device).
    static func replaceList(_ items: [SaveStateInfo], gameID: UUID) {
        try? FileManager.default.createDirectory(at: folder(for: gameID), withIntermediateDirectories: true)
        try? write(items, gameID: gameID)
    }

    /// Stores a state. A quick state replaces the previous quick state; only the newest auto states are kept.
    static func add(_ info: SaveStateInfo, payload: String, image: Data?, gameID: UUID) throws {
        try FileManager.default.createDirectory(at: folder(for: gameID), withIntermediateDirectories: true)
        try Data(payload.utf8).write(to: dataURL(info, gameID: gameID), options: .atomic)
        if let image {
            try? image.write(to: imageURL(info, gameID: gameID), options: .atomic)
        }
        var items = list(for: gameID)
        items.insert(info, at: 0)
        var removed: [SaveStateInfo] = []
        if info.kind == .quick {
            removed += items.filter { $0.kind == .quick && $0.id != info.id }
        }
        if info.kind == .auto {
            let autos = items.filter { $0.kind == .auto }
            if autos.count > autoKeep {
                removed += Array(autos[autoKeep...])
            }
        }
        let gone = Set(removed.map { $0.id })
        items.removeAll { gone.contains($0.id) }
        try write(items, gameID: gameID)
        for item in removed { removeFiles(item, gameID: gameID) }
    }

    static func delete(_ info: SaveStateInfo, gameID: UUID) {
        var items = list(for: gameID)
        items.removeAll { $0.id == info.id }
        try? write(items, gameID: gameID)
        removeFiles(info, gameID: gameID)
    }

    static func payload(_ info: SaveStateInfo, gameID: UUID) -> String? {
        try? String(contentsOf: dataURL(info, gameID: gameID), encoding: .utf8)
    }

    /// Every state and the options of a game (the game was deleted).
    static func removeAll(for gameID: UUID) {
        try? FileManager.default.removeItem(at: folder(for: gameID))
    }

    private static func removeFiles(_ info: SaveStateInfo, gameID: UUID) {
        try? FileManager.default.removeItem(at: dataURL(info, gameID: gameID))
        try? FileManager.default.removeItem(at: imageURL(info, gameID: gameID))
    }
}

struct RewindPoint: Decodable, Identifiable {
    let index: Int
    let ago: Int
    let map: String
    var id: Int { index }
}

struct AssistLogLine: Decodable, Identifiable {
    let i: Int
    let n: String
    let t: String
    let c: Bool
    var id: Int { i }
}

// MARK: - Player feature

final class PlayAssistFeature: PlayerFeature {
    private var autoTimer: Timer?
    private var lastAuto = Date()
    private var observers: [NSObjectProtocol] = []
    private var capturing = false
    private var lastAutoError: String?

    override init(context: PlayerContext) {
        super.init(context: context)
        let token = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.appWillResign() }
        }
        observers.append(token)
    }

    private var options: AssistOptions {
        AssistOptions.load(for: context.game().id)
    }

    private var supported: Bool {
        PlayAssist.supports(context.game())
    }

    override func userScripts(for game: Game) -> [WKUserScript] {
        if game.engine.isRPGMaker {
            return [WKUserScript(source: PlayAssist.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true)]
        }
        if game.engine == .twine {
            return [WKUserScript(source: PlayAssist.twineScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)]
        }
        if game.engine == .tyrano {
            return [WKUserScript(source: PlayAssist.tyranoScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)]
        }
        if game.engine == .renpy {
            return [WKUserScript(source: PlayAssist.renpyScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)]
        }
        return []
    }

    override func didFinishLoad() {
        applyOptions()
        restartTimer()
        resumeAsked()
    }

    // MARK: Graphics taken away (12.5.4)

    private var askingAboutGraphics = false

    /// iOS took the game's WebGL context and gave it back. MV/MZ can stay black after that while the game goes on, so
    /// NexPlay keeps where the player is (an auto state) and offers to restart the game there.
    func graphicsRestored(redrawn: Bool) {
        guard context.game().engine.isRPGMaker, !askingAboutGraphics else { return }
        // 12.5.6: the map was uploaded again in place; no restart and no question.
        if redrawn {
            Task { @MainActor [weak self] in
                _ = await self?.capture(kind: .auto)
                self?.context.toast("iOS reset the graphics. Picture repaired.")
            }
            return
        }
        askingAboutGraphics = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let gameID = self.context.game().id
            var stateID: UUID?
            if await self.capture(kind: .auto) == nil {
                stateID = SaveStateStore.list(for: gameID).first(where: { $0.kind == .auto })?.id
            }
            let message = stateID != nil
                ? "If the picture is black, restart it. NexPlay puts you back where you are now."
                : "If the picture is black, restart it. Where you are now couldn't be kept (battle or message), so save in the game first if you can."
            let alert = UIAlertController(title: "iOS reset the graphics", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Restart Picture", style: .default) { [weak self] _ in
                guard let self else { return }
                self.askingAboutGraphics = false
                if let stateID { StateResume.ask(stateID, for: gameID) }
                self.context.reload()
            })
            alert.addAction(UIAlertAction(title: "Picture Is Fine", style: .cancel) { [weak self] _ in
                self?.askingAboutGraphics = false
            })
            self.context.present(alert)
        }
    }

    // MARK: Start from a state (11.0.0)

    /// The game page's Jump Back In: loads the chosen state as soon as the game can take it (RPG Maker: past its boot
    /// scene), for up to 60 seconds.
    private func resumeAsked() {
        guard supported, let id = StateResume.take(for: context.game().id),
              let state = SaveStateStore.list(for: context.game().id).first(where: { $0.id == id }) else { return }
        context.gameLog.add("jump back in: waiting to load the state from \(state.date)")
        Task { @MainActor [weak self] in
            var last = ""
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self, self.context.webView != nil else { return }
                guard let error = await self.load(state) else {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    self.context.toast("Back where you were")
                    return
                }
                last = error
            }
            self?.context.gameLog.add("jump back in failed: \(last)")
            self?.context.toast("The state couldn't be loaded: \(last)")
        }
    }

    override func shutdown() {
        autoTimer?.invalidate()
        autoTimer = nil
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers = []
    }

    static func seconds(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value)) s" : String(format: "%.1f s", value)
    }

    /// Changes the game's options and applies them to the running game.
    func change(_ edit: (inout AssistOptions) -> Void) {
        let id = context.game().id
        var updated = AssistOptions.load(for: id)
        edit(&updated)
        updated.save(for: id)
        applyOptions()
        restartTimer()
    }

    private func applyOptions() {
        guard supported else { return }
        let current = options
        let script = "try { window.__nexAssist && window.__nexAssist.setOptions && window.__nexAssist.setOptions({instant: \(current.instantText), auto: \(current.autoAdvance), rewind: \(current.rewind)}) } catch (e) {}"
        context.evaluate(script)
    }

    // MARK: Auto states

    private func restartTimer() {
        autoTimer?.invalidate()
        autoTimer = nil
        guard supported, options.autoStateMinutes > 0 else { return }
        autoTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.autoTick() }
        }
    }

    private func autoTick() async {
        let minutes = options.autoStateMinutes
        guard minutes > 0 else { return }
        await keepPlace()
        guard Date().timeIntervalSince(lastAuto) >= Double(minutes) * 60 else { return }
        // 8.18.0: a failed auto state is logged (once per reason), so a log shows why none was kept.
        if let error = await capture(kind: .auto), error != lastAutoError {
            lastAutoError = error
            context.gameLog.add("auto state skipped: \(error)")
        }
    }

    // MARK: Place kept in memory (12.5.6)

    /// Where the player was at the last tick (RPG Maker, on the map). It lives in the app, so it survives iOS stopping
    /// the game's web process; nothing is written until that happens.
    private var lastPlace: String?

    private func keepPlace() async {
        guard context.game().engine.isRPGMaker, !capturing, let webView = context.webView else { return }
        let answer = try? await webView.callAsyncJavaScript(
            "try { return window.__nexAssist && window.__nexAssist.capture ? String(await window.__nexAssist.capture(false)) : ''; } catch (e) { return ''; }",
            arguments: [:], in: nil, contentWorld: .page)
        guard let text = answer as? String,
              let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              (object["ok"] as? Bool) == true, let payload = object["data"] as? String, !payload.isEmpty else { return }
        lastPlace = payload
    }

    /// The web process died: store the kept place as an auto state and load it once the game is up again.
    override func pageProcessDied() {
        guard supported, let payload = lastPlace else { return }
        lastPlace = nil
        var info = SaveStateInfo(kind: .auto)
        info.bytes = payload.utf8.count
        let gameID = context.game().id
        do {
            try SaveStateStore.add(info, payload: payload, image: nil, gameID: gameID)
            StateResume.ask(info.id, for: gameID)
        } catch {
            context.gameLog.add("the place from before couldn't be kept: \(error.localizedDescription)")
        }
    }

    /// Leaving the app (or iOS closing it later) shouldn't lose progress: an auto state when going to the background.
    private func appWillResign() {
        guard supported, context.webView != nil, options.autoStateMinutes > 0,
              Date().timeIntervalSince(lastAuto) >= 60 else { return }
        let task = UIApplication.shared.beginBackgroundTask(withName: "NexPlay auto state", expirationHandler: nil)
        Task { @MainActor in
            _ = await self.capture(kind: .auto)
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
    }

    /// 8.15.0: leaving the game (Back / Exit) keeps an auto state first, so "Continue Where You Left Off" in the
    /// Game Panel picks the game up again. Gives up after 3 seconds.
    func saveOnExit() async {
        guard supported, context.webView != nil, options.autoStateMinutes > 0,
              Date().timeIntervalSince(lastAuto) >= 15 else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in _ = await self.capture(kind: .auto) }
            group.addTask { try? await Task.sleep(nanoseconds: 3_000_000_000) }
            _ = await group.next()
            group.cancelAll()
        }
    }

    // MARK: States

    /// Captures the running game into a stored state. Returns an error text, or nil when it worked.
    @discardableResult
    func capture(kind: SaveStateInfo.Kind) async -> String? {
        guard !capturing else { return "Still saving the last state." }
        guard context.webView != nil else { return "The game isn't running." }
        capturing = true
        defer { capturing = false }
        // 9.9.0: awaited, so engines whose capture is asynchronous (Ren'Py) work too.
        let answer = try? await context.webView?.callAsyncJavaScript(
            "try { return window.__nexAssist && window.__nexAssist.capture ? String(await window.__nexAssist.capture(true)) : ''; } catch (e) { return ''; }",
            arguments: [:], in: nil, contentWorld: .page)
        guard let text = answer as? String, !text.isEmpty,
              let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            return "Save states aren't ready yet. Wait for the game's title screen."
        }
        guard (object["ok"] as? Bool) == true, let payload = object["data"] as? String, !payload.isEmpty else {
            return (object["error"] as? String) ?? "The game couldn't be captured."
        }
        var picture: Data?
        if let shot = object["shot"] as? String, let comma = shot.firstIndex(of: ",") {
            picture = Data(base64Encoded: String(shot[shot.index(after: comma)...]))
        }
        if picture == nil {
            picture = await context.snapshotJPEG()
        }
        var info = SaveStateInfo(kind: kind)
        info.map = object["map"] as? String ?? ""
        info.playtime = object["playtime"] as? String ?? ""
        info.leader = object["leader"] as? String ?? ""
        info.level = (object["level"] as? NSNumber)?.intValue ?? 0
        info.bytes = payload.utf8.count
        let stored = info
        let image = picture
        let gameID = context.game().id
        do {
            try await Task.detached(priority: .utility) {
                try SaveStateStore.add(stored, payload: payload, image: image, gameID: gameID)
            }.value
        } catch {
            context.gameLog.add("save state failed: \(error.localizedDescription)")
            return error.localizedDescription
        }
        if kind == .auto { lastAuto = Date() }
        context.gameLog.add("save state (\(kind.rawValue)) at \(stored.map.isEmpty ? "the current spot" : stored.map), \(stored.bytes / 1024) KB")
        return nil
    }

    /// Loads a stored state into the running game. Returns an error text, or nil when it worked.
    func load(_ info: SaveStateInfo) async -> String? {
        guard let webView = context.webView else { return "The game isn't running." }
        let gameID = context.game().id
        let payload = await Task.detached(priority: .userInitiated) { () -> String? in
            SaveStateStore.payload(info, gameID: gameID)
        }.value
        guard let payload, !payload.isEmpty else { return "This state's file is missing." }
        do {
            let value = try await webView.callAsyncJavaScript(
                "try { return window.__nexAssist && window.__nexAssist.restore ? await window.__nexAssist.restore(data) : 'Save states are not ready yet.'; } catch (e) { return String((e && e.message) || e); }",
                arguments: ["data": payload], in: nil, contentWorld: .page)
            let text = value as? String ?? "The game didn't answer."
            guard text == "ok" else { return text }
            context.gameLog.add("loaded save state (\(info.kind.rawValue)) from \(info.date)")
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func rewindPoints() async -> [RewindPoint] {
        guard let text = await context.evaluateString("(function () { try { return window.__nexAssist && window.__nexAssist.rewindList ? window.__nexAssist.rewindList() : '[]'; } catch (e) { return '[]'; } })()") else { return [] }
        return (try? JSONDecoder().decode([RewindPoint].self, from: Data(text.utf8))) ?? []
    }

    func rewind(to point: RewindPoint) async -> String? {
        guard let text = await context.evaluateString("(function () { try { return window.__nexAssist && window.__nexAssist.rewindTo ? window.__nexAssist.rewindTo(\(point.index)) : 'Rewind is not ready.'; } catch (e) { return String(e); } })()") else {
            return "The game didn't answer."
        }
        guard text == "ok" else { return text }
        context.gameLog.add("rewound \(point.ago) s")
        return nil
    }

    /// Quick Save from the game menu (a note on the game screen says how it went).
    func quickSave() {
        Task { @MainActor in
            if let error = await capture(kind: .quick) {
                context.toast(error)
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                context.toast("Quick saved")
            }
        }
    }

    /// Quick Load from the game menu.
    func quickLoad() {
        let gameID = context.game().id
        guard let quick = SaveStateStore.list(for: gameID).first(where: { $0.kind == .quick }) else {
            context.toast("No quick save yet")
            return
        }
        let rpg = context.game().engine.isRPGMaker
        Task { @MainActor in
            if let error = await load(quick) {
                context.toast(error)
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                context.toast(rpg ? "Quick loaded. Rewind can undo it." : "Quick loaded")
            }
        }
    }

    // MARK: Sheets

    /// The Save States sheet. The game pauses while it is open.
    func openStates() {
        let game = context.game()
        guard PlayAssist.supports(game) else { return }
        let model = SaveStatesModel(feature: self, gameID: game.id)
        let host = NexCard.controller(SaveStatesView(model: model))
        context.evaluate("window.__nex && window.__nex.pause()")
        model.onClose = { [weak self] in self?.context.evaluate("window.__nex && window.__nex.resume()") }
        context.present(host)
    }

    func openLog() {
        Task { @MainActor in
            var lines: [AssistLogLine] = []
            if let text = await context.evaluateString("(function () { try { return window.__nexAssist && window.__nexAssist.logJSON ? window.__nexAssist.logJSON() : '[]'; } catch (e) { return '[]'; } })()") {
                lines = (try? JSONDecoder().decode([AssistLogLine].self, from: Data(text.utf8))) ?? []
            }
            let host = NexCard.controller(MessageLogView(lines: lines))
            context.present(host)
        }
    }
}

// MARK: - Save States sheet

@MainActor
final class SaveStatesModel: ObservableObject {
    @Published var states: [SaveStateInfo] = []
    @Published var rewind: [RewindPoint] = []
    @Published var working = false
    @Published var message: String?
    var onClose: () -> Void = {}
    let gameID: UUID
    private weak var feature: PlayAssistFeature?

    init(feature: PlayAssistFeature, gameID: UUID) {
        self.feature = feature
        self.gameID = gameID
    }

    func reload() async {
        states = SaveStateStore.list(for: gameID)
        if let feature {
            rewind = await feature.rewindPoints()
        } else {
            rewind = []
        }
    }

    func saveNow() async {
        guard let feature else { return }
        working = true
        let error = await feature.capture(kind: .manual)
        working = false
        if let error {
            message = error
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        await reload()
    }

    /// True when the state loaded (the sheet then closes).
    func load(_ info: SaveStateInfo) async -> Bool {
        guard let feature else { return false }
        working = true
        let error = await feature.load(info)
        working = false
        if let error {
            message = error
            return false
        }
        return true
    }

    func rewind(to point: RewindPoint) async -> Bool {
        guard let feature else { return false }
        working = true
        let error = await feature.rewind(to: point)
        working = false
        if let error {
            message = error
            return false
        }
        return true
    }

    func delete(_ info: SaveStateInfo) {
        SaveStateStore.delete(info, gameID: gameID)
        states.removeAll { $0.id == info.id }
    }
}

struct SaveStatesView: View {
    @ObservedObject var model: SaveStatesModel
    @Environment(\.dismiss) private var dismiss
    @State private var pending: SaveStateInfo?
    @State private var pendingRewind: RewindPoint?

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]

    static func ago(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) s ago" }
        let minutes = seconds / 60
        let rest = seconds % 60
        return rest == 0 ? "\(minutes) min ago" : "\(minutes) min \(rest) s ago"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Button {
                        Task { @MainActor in await model.saveNow() }
                    } label: {
                        HStack(spacing: 10) {
                            if model.working {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "plus.square.on.square.fill")
                            }
                            Text("Save State Now")
                        }
                    }
                    .buttonStyle(PlayButtonStyle())
                    .disabled(model.working)

                    Text("Load any time, even where the game doesn't let you save. The game's own saves are never touched. RPG Maker states are made on the map; Twine states work in SugarCube stories.")
                        .font(.caption).foregroundStyle(.secondary)

                    if !model.rewind.isEmpty {
                        sectionTitle("Rewind", symbol: "backward.fill", count: nil)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(model.rewind) { point in
                                    Button {
                                        pendingRewind = point
                                    } label: {
                                        RewindChip(point: point)
                                    }
                                    .buttonStyle(PressScaleStyle())
                                }
                            }
                        }
                    }

                    sectionTitle("States", symbol: "square.stack.3d.down.right.fill", count: model.states.count)
                    if model.states.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "square.stack.3d.down.right")
                                .font(.system(size: 34)).foregroundStyle(NexStyle.accent)
                            Text("No states yet").font(.headline)
                            Text("Tap Save State Now, or use Quick Save.").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    } else {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(model.states) { state in
                                Button {
                                    pending = state
                                } label: {
                                    SaveStateCard(state: state, gameID: model.gameID)
                                }
                                .buttonStyle(PressScaleStyle())
                                .contextMenu {
                                    Button {
                                        pending = state
                                    } label: {
                                        Label("Load State", systemImage: "arrow.down.circle")
                                    }
                                    Button(role: .destructive) {
                                        model.delete(state)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        Text("Touch and hold a state to delete it.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(16)
            }
            .background(AppBackground().ignoresSafeArea())
            .confirmationDialog("Rewind?", isPresented: Binding(get: { pendingRewind != nil }, set: { if !$0 { pendingRewind = nil } }),
                                titleVisibility: .visible, presenting: pendingRewind) { point in
                Button("Rewind \(SaveStatesView.ago(point.ago))") {
                    Task { @MainActor in
                        if await model.rewind(to: point) { dismiss() }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The game goes back to this moment.")
            }
            .navigationTitle("Save States")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        Task { @MainActor in await model.reload() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Resume") { dismiss() }
                }
            }
        }
        .confirmationDialog("Load this state?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { state in
            Button("Load State") {
                Task { @MainActor in
                    if await model.load(state) { dismiss() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The game jumps to this moment. Progress since then is lost unless it is saved.")
        }
        .environment(\.colorScheme, .dark)
        .task { await model.reload() }
        .onDisappear { model.onClose() }
        .alert("Save States", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
    }

    private func sectionTitle(_ title: String, symbol: String, count: Int?) -> some View {
        HStack {
            Label(title, systemImage: symbol)
                .font(.pixel(14, relativeTo: .subheadline, weight: .semibold))
                .foregroundStyle(NexStyle.accent)
            Spacer()
            if let count, count > 0 {
                Text("\(count)").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}

/// A state as a card: the picture with its kind, then where, when and who.
struct SaveStateCard: View {
    let state: SaveStateInfo
    let gameID: UUID
    @State private var image: UIImage?

    private var details: String {
        var parts: [String] = []
        if !state.playtime.isEmpty { parts.append(state.playtime) }
        if !state.leader.isEmpty { parts.append(state.level > 0 ? "\(state.leader) Lv \(state.level)" : state.leader) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 92)
                .overlay {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
                    }
                }
                .clipped()
                .overlay(alignment: .topLeading) {
                    Text(state.kind.title)
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(state.kind.color.opacity(0.9), in: Capsule())
                        .padding(8)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(state.map.isEmpty ? "State" : state.map)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(state.date.formatted(.relative(presentation: .named)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !details.isEmpty {
                    Text(details).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(NexStyle.cardStroke))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear {
            if image == nil {
                image = UIImage(contentsOfFile: SaveStateStore.imageURL(state, gameID: gameID).path)
            }
        }
    }
}

// MARK: - Message log

/// What was said, as chat bubbles: speakers on the left, the player's choices on the right.
struct MessageLogView: View {
    let lines: [AssistLogLine]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if lines.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "text.bubble").font(.system(size: 36)).foregroundStyle(NexStyle.accent)
                                Text("No messages yet").font(.headline)
                                Text("Lines the game shows from now on appear here.")
                                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                        }
                        ForEach(lines) { line in
                            bubble(line).id(line.id)
                        }
                    }
                    .padding(16)
                }
                .onAppear {
                    if let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .background(AppBackground().ignoresSafeArea())
            .navigationTitle("Message Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { SheetCloseButton { dismiss() } }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func bubble(_ line: AssistLogLine) -> some View {
        if line.c {
            HStack {
                Spacer(minLength: 48)
                Text(line.t)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(NexStyle.accentGradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .textSelection(.enabled)
            }
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    if !line.n.isEmpty {
                        Text(line.n)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(NexStyle.accent)
                            .padding(.leading, 6)
                    }
                    Text(line.t)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .padding(12)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(NexStyle.cardStroke))
                        .textSelection(.enabled)
                }
                Spacer(minLength: 48)
            }
        }
    }
}
