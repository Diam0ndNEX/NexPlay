// NexPlay 10.4.0: the audio system around every game.
// - NexAudioSession: one place that sets the app's audio session. "Play Along With Other Apps" (default on) uses
//   .playback + .mixWithOthers, so YouTube or music in the background keeps playing and never stops the game's
//   sound (and the game never stops theirs). Without it the session is .playback alone (other apps stop).
//   "Play Sound in Silent Mode" off = .ambient (follows the silent switch, always mixes).
// - AudioGuardFeature: watches the session (interruptions, route changes such as AirPods, media services reset,
//   coming back to the app) and tells the page's guard script to repair the sound.
// - NexAudioScripts.guardScript: tracks every AudioContext and <audio>/<video>; a context that stops without
//   the game asking (iOS "interrupted"/"suspended") is resumed, a running context whose clock stopped is
//   restarted (suspend + resume, which also clears the crackling a starved audio thread leaves behind),
//   media that was playing before an interruption plays again. Repair Sound in the Game Panel does all of it.

import AVFoundation
import SwiftUI
import UIKit
import WebKit

extension SettingsKey {
    static let audioMixWithOthers = "audioMixWithOthers"
    static let audioAutoRepair = "audioAutoRepair"
    static let audioKeys: [String] = [audioMixWithOthers, audioAutoRepair]
}

@MainActor
enum NexAudioSession {
    private(set) static var lastDescription = ""

    /// Sets the category and activates the session. Safe to call often.
    @discardableResult
    static func configure(reason: String) -> String {
        let defaults = UserDefaults.standard
        let session = AVAudioSession.sharedInstance()
        let silentMode = defaults.bool(forKey: SettingsKey.silentModeAudio)
        let mix = defaults.object(forKey: SettingsKey.audioMixWithOthers) as? Bool ?? true
        let category: AVAudioSession.Category = silentMode ? .playback : .ambient
        var options: AVAudioSession.CategoryOptions = []
        if mix && category == .playback { options.insert(.mixWithOthers) }
        var text = "\(category == .playback ? "playback" : "ambient")\(options.contains(.mixWithOthers) ? " + mix" : "")"
        do {
            if session.category != category || session.categoryOptions != options {
                try session.setCategory(category, mode: .default, options: options)
            }
            try session.setActive(true)
        } catch {
            text += " (failed: \(error.localizedDescription))"
        }
        let route = session.currentRoute.outputs.map { $0.portName }.joined(separator: ", ")
        text += ", \(Int(session.sampleRate)) Hz, \(route.isEmpty ? "no output" : route)"
        if text != lastDescription {
            lastDescription = text
            AppLog.log("audio session (\(reason)): \(text)")
        }
        return text
    }

    static var otherAudioPlaying: Bool { AVAudioSession.sharedInstance().isOtherAudioPlaying }
}

enum NexAudioScripts {
    static func guardScript(autoRepair: Bool) -> String {
        "window.__nexAudioAuto = \(autoRepair);\n" + guardBody
    }

    private static let guardBody = #"""
    (function () {
        if (window.__nexAudioGuard) return;
        var G = window.__nexAudioGuard = { contexts: [], repairs: 0, held: false, auto: window.__nexAudioAuto !== false };
        function log(t) { try { console.log('audio: ' + t); } catch (e) {} }
        var Native = window.AudioContext || window.webkitAudioContext;
        var nSuspend = null, nResume = null;
        if (Native) {
            var proto = Native.prototype;
            nSuspend = proto.suspend; nResume = proto.resume;
            var nClose = proto.close;
            // What the game (or NexPlay's pause) asked for: the guard never resumes a context someone suspended.
            if (nSuspend) proto.suspend = function () { this.__nexWanted = 'suspended'; return nSuspend.apply(this, arguments); };
            if (nResume) proto.resume = function () { this.__nexWanted = 'running'; return nResume.apply(this, arguments); };
            if (nClose) proto.close = function () { this.__nexWanted = 'closed'; return nClose.apply(this, arguments); };
            var Wrapped = function () {
                var ctx = new (Function.prototype.bind.apply(Native, [null].concat(Array.prototype.slice.call(arguments))))();
                track(ctx);
                return ctx;
            };
            Wrapped.prototype = proto;
            try { Object.setPrototypeOf(Wrapped, Native); } catch (e) {}
            window.AudioContext = Wrapped;
            if (window.webkitAudioContext) window.webkitAudioContext = Wrapped;
        }
        function track(ctx) {
            G.contexts.push(ctx);
            ctx.__nexLast = -1; ctx.__nexStill = 0; ctx.__nexAt = 0; ctx.__nexKicked = 0; ctx.__nexKicks = [];
            log('context ' + G.contexts.length + ': ' + ctx.sampleRate + ' Hz, ' + ctx.state);
            try {
                ctx.addEventListener('statechange', function () {
                    if (ctx.state === 'closed') return;
                    // 12.5.5: a restart suspends and resumes the context itself; that is not iOS stopping it.
                    if (ctx.state !== 'running' && ctx.__nexWanted !== 'suspended' && !restarting(ctx)) {
                        log('context went ' + ctx.state + ' without the game asking');
                        setTimeout(check, 400);
                    }
                });
            } catch (e) {}
        }
        function restarting(ctx) { return Date.now() - ctx.__nexKicked < 2000; }
        function quiet(p) { if (p && p.catch) p.catch(function () {}); return p; }
        function wake(ctx) {
            if (!nResume) return;
            try { quiet(nResume.call(ctx)); } catch (e) {}
        }
        function kick(ctx, why) {
            if (!nSuspend || !nResume || restarting(ctx)) return;
            ctx.__nexKicked = Date.now();
            ctx.__nexStill = 0; ctx.__nexLast = -1;
            G.repairs++;
            log('restarting a context (' + why + ')');
            try {
                var p = nSuspend.call(ctx);
                var again = function () { try { quiet(nResume.call(ctx)); } catch (e) {} };
                if (p && p.then) p.then(again, again); else setTimeout(again, 50);
            } catch (e) {}
            try {
                var W = window.__nexWeb;
                if (ctx.__nexGain && W && typeof W.volume === 'number') {
                    ctx.__nexGain.gain.cancelScheduledValues(0);
                    ctx.__nexGain.gain.value = W.volume;
                }
            } catch (e) {}
        }
        function wanted(ctx) { return ctx.__nexWanted !== 'suspended' && ctx.__nexWanted !== 'closed' && ctx.state !== 'closed'; }
        function check() {
            if (!G.auto || G.held || document.hidden) return;
            for (var i = 0; i < G.contexts.length; i++) {
                var ctx = G.contexts[i];
                if (!wanted(ctx)) { ctx.__nexStill = 0; continue; }
                if (restarting(ctx)) continue;
                if (ctx.state !== 'running') {
                    G.repairs++;
                    wake(ctx);
                    continue;
                }
                // 12.5.5: check() also runs right after events; a clock compared a few milliseconds later looked
                // stopped and the sound was restarted over and over. Only samples a second apart count.
                var now = Date.now();
                if (now - ctx.__nexAt < 1000) continue;
                ctx.__nexAt = now;
                var t = ctx.currentTime;
                if (t === ctx.__nexLast) {
                    if (++ctx.__nexStill >= 2) {
                        ctx.__nexStill = 0;
                        // Three restarts in a minute didn't help: leave it alone instead of breaking the sound up.
                        ctx.__nexKicks = ctx.__nexKicks.filter(function (at) { return now - at < 60000; });
                        if (ctx.__nexKicks.length < 3) { ctx.__nexKicks.push(now); kick(ctx, 'its clock stopped'); }
                    }
                } else {
                    ctx.__nexStill = 0;
                }
                ctx.__nexLast = t;
            }
        }
        setInterval(check, 1500);
        var playing = [];
        G.interrupted = function (on) {
            if (on) {
                G.held = true;
                playing = [];
                var list = document.querySelectorAll('audio, video');
                for (var i = 0; i < list.length; i++) if (!list[i].paused) playing.push(list[i]);
                log('interrupted by the system');
            } else {
                G.recover('interruption ended', false);
            }
        };
        // hard = restart every running context too (Repair Sound, new headphones, media services reset).
        G.recover = function (why, hard) {
            G.held = false;
            var n = 0;
            for (var i = 0; i < G.contexts.length; i++) {
                var ctx = G.contexts[i];
                if (!wanted(ctx)) continue;
                n++;
                if (hard && ctx.state === 'running') kick(ctx, why); else wake(ctx);
            }
            for (var j = 0; j < playing.length; j++) {
                try { if (playing[j].paused) quiet(playing[j].play()); } catch (e) {}
            }
            playing = [];
            if (n || hard) log('repaired after ' + why + ' (' + n + ' context' + (n === 1 ? '' : 's') + ')');
            return n;
        };
        G.status = function () {
            var states = G.contexts.map(function (c) { return c.state + (c.__nexWanted === 'suspended' ? ' (by game)' : '') + ' ' + c.sampleRate + ' Hz'; });
            return JSON.stringify({ contexts: states, repairs: G.repairs, media: document.querySelectorAll('audio, video').length });
        };
        // A touch or key also wakes a context iOS left suspended (first sound needs a gesture on some pages).
        ['touchend', 'pointerup', 'keydown', 'click'].forEach(function (name) {
            window.addEventListener(name, function () { if (!G.held) for (var i = 0; i < G.contexts.length; i++) if (wanted(G.contexts[i]) && G.contexts[i].state !== 'running') wake(G.contexts[i]); }, true);
        });
        document.addEventListener('visibilitychange', function () { if (!document.hidden) setTimeout(check, 600); });
    })();
    """#
}

/// Watches the app's audio session for the player and repairs the page's sound (see the file header).
final class AudioGuardFeature: PlayerFeature {
    private var observers: [NSObjectProtocol] = []

    override init(context: PlayerContext) {
        super.init(context: context)
        NexAudioSession.configure(reason: "game start")
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            let raw = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue ?? 0
            let began = AVAudioSession.InterruptionType(rawValue: raw) == .began
            Task { @MainActor in self?.interruption(began: began) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
            let raw = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue ?? 0
            let reason = AVAudioSession.RouteChangeReason(rawValue: raw) ?? .unknown
            Task { @MainActor in self?.routeChanged(reason) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.servicesReset() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.becameActive() }
        })
    }

    override func userScripts(for game: Game) -> [WKUserScript] {
        let auto = UserDefaults.standard.object(forKey: SettingsKey.audioAutoRepair) as? Bool ?? true
        return [WKUserScript(source: NexAudioScripts.guardScript(autoRepair: auto), injectionTime: .atDocumentStart, forMainFrameOnly: true)]
    }

    override func shutdown() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    private func run(_ js: String, after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.context.evaluate("window.__nexAudioGuard && " + js)
        }
    }

    private func interruption(began: Bool) {
        if began {
            context.gameLog.add("audio: the system interrupted the sound")
            run("__nexAudioGuard.interrupted(true)", after: 0)
        } else {
            NexAudioSession.configure(reason: "interruption ended")
            context.gameLog.add("audio: interruption ended, repairing")
            run("__nexAudioGuard.interrupted(false)", after: 0.3)
        }
    }

    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason) {
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .override, .wakeFromSleep, .routeConfigurationChange:
            let text = NexAudioSession.configure(reason: "route change")
            context.gameLog.add("audio: output changed (\(text)), restarting the sound")
            run("__nexAudioGuard.recover('output change', true)", after: 0.5)
        default:
            break
        }
    }

    private func servicesReset() {
        NexAudioSession.configure(reason: "media services reset")
        context.gameLog.add("audio: iOS restarted its audio services, restarting the sound")
        run("__nexAudioGuard.recover('audio services reset', true)", after: 0.8)
    }

    private func becameActive() {
        NexAudioSession.configure(reason: "back in the app")
        run("__nexAudioGuard.recover('back in the app', false)", after: 0.6)
    }

    /// Game Panel › Sound › Repair Sound.
    func repairNow() async -> String {
        NexAudioSession.configure(reason: "Repair Sound")
        let script = "(function(){var G=window.__nexAudioGuard;if(!G)return 'none';var n=G.recover('Repair Sound',true);return String(n);})()"
        let answer = await context.evaluateString(script)
        guard let answer, answer != "none" else { return "This game's sound isn't handled by NexPlay" }
        let count = Int(answer) ?? 0
        return count == 0 ? "No sound running to repair" : "Sound restarted"
    }
}

/// Settings › Gameplay & Performance › Sound.
struct AudioSettingsSection: View {
    @AppStorage(SettingsKey.silentModeAudio) private var silentModeAudio = true
    @AppStorage(SettingsKey.audioMixWithOthers) private var mix = true
    @AppStorage(SettingsKey.audioAutoRepair) private var autoRepair = true

    var body: some View {
        Section {
            Toggle("Play Sound in Silent Mode", isOn: $silentModeAudio)
            Toggle("Play Along With Other Apps", isOn: $mix)
                .disabled(!silentModeAudio)
            Toggle("Repair Sound Automatically", isOn: $autoRepair)
        } header: {
            SettingsHeader(title: "Sound", symbol: "speaker.wave.2.fill", color: .pink)
        } footer: {
            Text("Play Along With Other Apps keeps YouTube, music or podcasts playing under the game, and the game never stops them. With Silent Mode off, games follow the silent switch and always play along. Repair Sound Automatically brings the sound back when iOS stops it (calls, Siri, other apps, headphones connecting) and restarts it when it stalls or crackles; the Game Panel's Sound card has Repair Sound for doing it by hand.")
        }
        .onChange(of: silentModeAudio) { _, _ in NexAudioSession.configure(reason: "settings") }
        .onChange(of: mix) { _, _ in NexAudioSession.configure(reason: "settings") }
    }
}
