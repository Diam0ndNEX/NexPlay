import Foundation
import WebKit

// The RPG Maker runtime script and the NW.js shim are adapted from mvmz-apple-mobile's runtime.js (speed, pause and
// resume, focus handling, require/process/nw, fs over synchronous requests).
// Copyright (C) 2026 Mateo M., https://github.com/mateo-m/mvmz-apple-mobile
// and https://github.com/mateo-m/empo-app (GPL-3.0-only with additional terms).
// NexPlay keeps the Gamepad API untouched (Empo disables it): physical controllers reach games through it.

/// JavaScript NexPlay injects into game pages.
enum PageScripts {
    /// A desktop Safari user agent. With a phone user agent RPG Maker MV asks for .m4a audio many games don't ship,
    /// MV drops its fixed update rate, and MZ uses only 90% of the screen height.
    static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)"

    /// A JavaScript string literal for `text` (quotes and backslashes escaped).
    static func jsString(_ text: String) -> String {
        if let data = try? JSONEncoder().encode([text]),
           let array = String(data: data, encoding: .utf8),
           array.count >= 2 {
            return String(array.dropFirst().dropLast())
        }
        return "\"\""
    }

    /// Lets games know they run in NexPlay: window.nexplay.version.
    static func identity(version: String) -> String {
        "window.nexplay = Object.freeze({ version: \(jsString(version)), platform: 'ios' });"
    }

    /// Replaces service workers with an inert stub for RenPyWeb, which registers one to cache its files: a worker
    /// would keep serving old files after the game or the runtime changes. A stub, not undefined: code that checks
    /// `'serviceWorker' in navigator` (Godot's web runtime) would then call methods on undefined and fail.
    static let noServiceWorker = #"""
    (function () {
        var stub = {
            controller: null,
            ready: new Promise(function () {}),
            register: function () { return Promise.resolve(undefined); },
            getRegistration: function () { return Promise.resolve(undefined); },
            getRegistrations: function () { return Promise.resolve([]); },
            addEventListener: function () {},
            removeEventListener: function () {},
            startMessages: function () {}
        };
        try { Object.defineProperty(navigator, 'serviceWorker', { value: stub, configurable: true }); } catch (e) {}
    })();
    """#

    /// 8.18.0: the page is laid out at the web view's real size (1 CSS pixel = 1 point) and can't be zoomed.
    /// RPG Maker MV's index.html only has `user-scalable=no`, so WebKit laid it out 980 px wide and zoomed it, and
    /// kept a zoom from before a rotation: the game came up zoomed in or cut off until the screen size changed.
    /// `force` (RPG Maker) replaces the page's viewport; otherwise only a viewport without a width is fixed.
    static func viewport(force: Bool) -> String {
        let body = #"""
        (function () {
            var WANT = 'width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover';
            function fix() {
                var head = document.head || document.documentElement;
                if (!head) return;
                var metas = document.querySelectorAll('meta[name="viewport"]');
                if (!metas.length) {
                    var m = document.createElement('meta');
                    m.name = 'viewport';
                    m.content = WANT;
                    head.insertBefore(m, head.firstChild);
                    return;
                }
                for (var i = 0; i < metas.length; i++) {
                    var c = String(metas[i].getAttribute('content') || '');
                    if (FORCE || !/width\s*=/.test(c)) {
                        if (metas[i].getAttribute('content') !== WANT) metas[i].setAttribute('content', WANT);
                    }
                }
            }
            fix();
            document.addEventListener('DOMContentLoaded', fix);
            window.addEventListener('load', fix);
        })();
        """#
        return "var FORCE = \(force ? "true" : "false");\n" + body
    }

    /// Stops the long-press magnifier, text selection and tap flash that make games feel like web pages.
    static let noSelect = #"""
    (function () {
        var s = document.createElement('style');
        s.textContent = '*{-webkit-touch-callout:none;-webkit-user-select:none;user-select:none;-webkit-tap-highlight-color:transparent}' +
            'input,textarea,[contenteditable]{-webkit-user-select:text;user-select:text}' +
            'html,body{overscroll-behavior:none}';
        (document.head || document.documentElement).appendChild(s);
    })();
    """#

    /// 8.12.2: a tap that never turned into a click (iOS skips the click when the page changes on hover, or a
    /// touch handler cancels it) is sent as a click to the element under the finger, once, after 350 ms.
    static let tapFallback = #"""
    (function () {
        var sx = 0, sy = 0, moved = false, lastClick = 0, t0 = 0;
        document.addEventListener('click', function () { lastClick = Date.now(); }, true);
        document.addEventListener('touchstart', function (e) {
            if (e.touches.length !== 1) { moved = true; return; }
            moved = false; t0 = Date.now();
            sx = e.touches[0].clientX; sy = e.touches[0].clientY;
        }, { capture: true, passive: true });
        document.addEventListener('touchmove', function (e) {
            var t = e.touches[0];
            if (t && (Math.abs(t.clientX - sx) > 10 || Math.abs(t.clientY - sy) > 10)) moved = true;
        }, { capture: true, passive: true });
        document.addEventListener('touchend', function (e) {
            if (moved || Date.now() - t0 > 500) return;
            var t = e.changedTouches[0];
            if (!t) return;
            var x = t.clientX, y = t.clientY, stamp = Date.now();
            setTimeout(function () {
                if (lastClick >= stamp - 20) return;
                var el = document.elementFromPoint(x, y);
                if (!el) return;
                var tag = (el.tagName || '').toLowerCase();
                if (tag === 'canvas' || tag === 'video' || tag === 'html' || tag === 'body') return;
                try {
                    el.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window, clientX: x, clientY: y }));
                } catch (err) {}
            }, 350);
        }, { capture: true, passive: true });
    })();
    """#

    /// window.__nexKey(keyCode, key, code, down) lets the on-screen controls press keyboard keys.
    static let keyBridge = #"""
    (function () {
        // Keys go to the focused element when there is one (text fields, Godot's focused canvas), else to the
        // first canvas, and bubble up to document and window, so RPG Maker (document), Godot and Construct (canvas
        // or window) and plain pages all see them.
        function target() {
            var a = document.activeElement;
            if (a && a !== document.body && a !== document.documentElement) return a;
            return document.querySelector('canvas') || document;
        }
        window.__nexKey = function (kc, key, code, down) {
            var type = down ? 'keydown' : 'keyup';
            var e;
            try {
                e = new KeyboardEvent(type, { key: key, code: code, bubbles: true, cancelable: true, composed: true });
            } catch (err) {
                e = new Event(type, { bubbles: true, cancelable: true });
            }
            try {
                Object.defineProperty(e, 'keyCode', { get: function () { return kc; } });
                Object.defineProperty(e, 'which', { get: function () { return kc; } });
                Object.defineProperty(e, 'charCode', { get: function () { return 0; } });
                Object.defineProperty(e, 'key', { get: function () { return key; } });
                Object.defineProperty(e, 'code', { get: function () { return code; } });
            } catch (err) {}
            target().dispatchEvent(e);
            if (down && key && key.length === 1) {
                try {
                    var p = new KeyboardEvent('keypress', { key: key, code: code, bubbles: true, cancelable: true });
                    Object.defineProperty(p, 'keyCode', { get: function () { return key.charCodeAt(0); } });
                    Object.defineProperty(p, 'charCode', { get: function () { return key.charCodeAt(0); } });
                    Object.defineProperty(p, 'which', { get: function () { return key.charCodeAt(0); } });
                    target().dispatchEvent(p);
                } catch (err) {}
            }
        };
        // A mouse-wheel notch at the middle of the game (scroll buttons on the touch controls).
        window.__nexWheel = function (dy) {
            var el = document.querySelector('canvas') || document.body || document;
            var r = el.getBoundingClientRect ? el.getBoundingClientRect() : { left: 0, top: 0, width: innerWidth, height: innerHeight };
            var x = r.left + r.width / 2, y = r.top + r.height / 2;
            var e;
            try {
                e = new WheelEvent('wheel', { deltaY: dy, deltaMode: 0, clientX: x, clientY: y, bubbles: true, cancelable: true });
            } catch (err) {
                e = new Event('wheel', { bubbles: true, cancelable: true });
                try { Object.defineProperty(e, 'deltaY', { get: function () { return dy; } }); } catch (err2) {}
            }
            el.dispatchEvent(e);
        };
    })();
    """#

    /// window.__nexStats(true/false) starts or stops frame-rate reporting to the app.
    static let stats = #"""
    (function () {
        // 10.3.0: every frame time of the second is kept, so the app gets the average, the 99th percentile (1 % low),
        // the worst frame, hitches (frames over 1.5 budgets) and the spread, plus what the game holds in memory.
        var on = false, last = 0, prev = 0, times = [];
        try {
            var origGet = HTMLCanvasElement.prototype.getContext;
            HTMLCanvasElement.prototype.getContext = function (type) {
                var ctx = origGet.apply(this, arguments);
                if (ctx && !this.__nexCtx) {
                    try {
                        this.__nexCtx = String(type);
                        if (type === '2d') canvases.push(typeof WeakRef === 'function' ? new WeakRef(this) : this);
                    } catch (e) {}
                }
                return ctx;
            };
        } catch (e) {}
        // 10.3.2: real memory counters. MV's picture cache is capped (~10 M pixels), so it can't show what a game
        // holds; most of it is GPU textures, 2D canvases and decoded sounds, counted here as they are made and freed.
        var mem = { tex: 0, texCount: 0, audio: 0 };
        var canvases = [];
        try {
            var sizes = new WeakMap();
            function hookGL(proto) {
                if (!proto || proto.__nexMem) return;
                proto.__nexMem = true;
                var bind = proto.bindTexture, active = proto.activeTexture, img = proto.texImage2D,
                    storage = proto.texStorage2D, del = proto.deleteTexture, mip = proto.generateMipmap;
                function key(gl, target) {
                    return (gl.__nexUnit || 0) + ':' + target;
                }
                function setSize(gl, target, bytes, replaceLevel0) {
                    var bound = gl.__nexBound && gl.__nexBound[key(gl, target)];
                    if (!bound) return;
                    var old = sizes.get(bound) || 0;
                    if (!old) mem.texCount++;
                    var next = replaceLevel0 ? bytes : old + bytes;
                    sizes.set(bound, next);
                    mem.tex += next - old;
                }
                proto.activeTexture = function (unit) { this.__nexUnit = unit; return active.apply(this, arguments); };
                proto.bindTexture = function (target, tex) {
                    (this.__nexBound || (this.__nexBound = {}))[key(this, target)] = tex;
                    return bind.apply(this, arguments);
                };
                proto.texImage2D = function () {
                    var r = img.apply(this, arguments);
                    try {
                        var a = arguments, w = 0, h = 0;
                        if (a.length >= 8) { w = a[3]; h = a[4]; }
                        else { var src = a[5]; if (src) { w = src.videoWidth || src.naturalWidth || src.width || 0; h = src.videoHeight || src.naturalHeight || src.height || 0; } }
                        if (a[1] === 0) setSize(this, a[0], w * h * 4, true);
                    } catch (e) {}
                    return r;
                };
                if (storage) proto.texStorage2D = function (target, levels, fmt, w, h) {
                    var r = storage.apply(this, arguments);
                    try { setSize(this, target, w * h * 4 * (levels > 1 ? 1.33 : 1), true); } catch (e) {}
                    return r;
                };
                if (mip) proto.generateMipmap = function (target) {
                    var r = mip.apply(this, arguments);
                    try {
                        var bound = this.__nexBound && this.__nexBound[key(this, target)], old = bound && sizes.get(bound);
                        if (old && !bound.__nexMip) { bound.__nexMip = true; sizes.set(bound, old * 1.33); mem.tex += old * 0.33; }
                    } catch (e) {}
                    return r;
                };
                proto.deleteTexture = function (tex) {
                    try { var old = tex && sizes.get(tex); if (old) { mem.tex -= old; mem.texCount--; sizes.delete(tex); } } catch (e) {}
                    return del.apply(this, arguments);
                };
            }
            hookGL(window.WebGLRenderingContext && WebGLRenderingContext.prototype);
            hookGL(window.WebGL2RenderingContext && WebGL2RenderingContext.prototype);
        } catch (e) {}
        try {
            var AC = window.BaseAudioContext || window.AudioContext || window.webkitAudioContext;
            var gone = typeof FinalizationRegistry === 'function' ? new FinalizationRegistry(function (b) { mem.audio -= b; }) : null;
            var noteBuffer = function (buf) {
                try {
                    if (!buf || buf.__nexMem) return buf;
                    buf.__nexMem = true;
                    var b = buf.length * buf.numberOfChannels * 4;
                    mem.audio += b;
                    if (gone) gone.register(buf, b);
                } catch (e) {}
                return buf;
            };
            if (AC && AC.prototype.decodeAudioData) {
                var decode = AC.prototype.decodeAudioData;
                AC.prototype.decodeAudioData = function (data, ok, fail) {
                    var wrapped = typeof ok === 'function' ? function (buf) { noteBuffer(buf); return ok.apply(this, arguments); } : ok;
                    var p = decode.call(this, data, wrapped, fail);
                    if (p && typeof p.then === 'function') return p.then(noteBuffer);
                    return p;
                };
            }
        } catch (e) {}
        function canvasBytes() {
            var total = 0, keep = [];
            for (var i = 0; i < canvases.length; i++) {
                var c = canvases[i].deref ? canvases[i].deref() : canvases[i];
                if (!c) continue;
                keep.push(canvases[i]);
                if (c.__nexCtx === '2d') total += (c.width || 0) * (c.height || 0) * 4;
            }
            canvases = keep;
            return total;
        }
        function target() {
            try { var iv = window.__nexPower && window.__nexPower.interval; if (iv > 0) return Math.round(1000 / iv); } catch (e) {}
            return 60;
        }
        function mainCanvas() {
            var list = document.getElementsByTagName('canvas'), best = null, area = 0;
            for (var i = 0; i < list.length; i++) {
                var c = list[i], a = c.width * c.height;
                if (a > area) { area = a; best = c; }
            }
            return best;
        }
        function rendererName(c) {
            try {
                if (window.Graphics && Graphics._app && Graphics._app.renderer) return Graphics._app.renderer.type === 1 ? 'WebGL' : 'Canvas';
                if (window.Graphics && typeof Graphics.isWebGL === 'function') return Graphics.isWebGL() ? 'WebGL' : 'Canvas';
            } catch (e) {}
            var t = c && c.__nexCtx;
            if (!t) return null;
            if (t === 'webgl2') return 'WebGL 2';
            if (t.indexOf('webgl') >= 0) return 'WebGL';
            if (t === '2d') return 'Canvas 2D';
            if (t === 'webgpu') return 'WebGPU';
            return t;
        }
        function bitmapBytes(b) {
            if (!b) return 0;
            var w = b.width || (b._canvas && b._canvas.width) || (b._image && b._image.width) || 0;
            var h = b.height || (b._canvas && b._canvas.height) || (b._image && b._image.height) || 0;
            return w * h * 4;
        }
        function memory(out) {
            var seen = typeof Set === 'function' ? new Set() : null;
            try {
                var count = 0, bytes = 0, store = null;
                if (window.ImageManager) {
                    if (ImageManager._imageCache && ImageManager._imageCache._items) store = ImageManager._imageCache._items;   // MV
                    else if (ImageManager._cache) store = ImageManager._cache;                                                  // MZ
                }
                if (store) {
                    for (var k in store) {
                        var item = store[k], b = item && item.bitmap ? item.bitmap : item;
                        if (!b) continue;
                        count++; bytes += bitmapBytes(b);
                        var bt = b._baseTexture || b.baseTexture;
                        if (bt && seen) seen.add(bt);
                    }
                    out.img = count; out.imgMB = Math.round(bytes / 1048576);
                }
            } catch (e) {}
            try {
                var cache = window.PIXI && PIXI.utils && PIXI.utils.BaseTextureCache;
                if (cache) {
                    var n = 0, tb = 0, done = typeof Set === 'function' ? new Set() : null;
                    for (var key in cache) {
                        var t = cache[key];
                        if (!t || (seen && seen.has(t)) || (done && done.has(t))) continue;
                        if (done) done.add(t);
                        var w = t.realWidth || t.width || 0, h = t.realHeight || t.height || 0;
                        n++; tb += w * h * 4;
                    }
                    out.tex = n; out.texMB = Math.round(tb / 1048576);
                }
            } catch (e) {}
            try { out.canvases = canvases.length; } catch (e) {}
            out.gpuMB = Math.round(mem.tex / 1048576);
            out.gpuTex = mem.texCount;
            out.c2dMB = Math.round(canvasBytes() / 1048576);
            out.audioMB = Math.round(mem.audio / 1048576);
        }
        function report(span) {
            var n = times.length, out = { fps: Math.round(n * 1000 / span), target: target() };
            if (n > 0) {
                var sorted = times.slice().sort(function (a, b) { return a - b; }), sum = 0, jank = 0;
                var budget = 1000 / out.target;
                for (var i = 0; i < n; i++) { sum += times[i]; if (times[i] > budget * 1.5) jank++; }
                var avg = sum / n, sq = 0;
                for (var j = 0; j < n; j++) sq += (times[j] - avg) * (times[j] - avg);
                out.avg = Math.round(avg * 10) / 10;
                out.p99 = Math.round(sorted[Math.min(n - 1, Math.floor(n * 0.99))] * 10) / 10;
                out.worst = Math.round(sorted[n - 1]);
                out.jank = jank;
                out.sd = Math.round(Math.sqrt(sq / n) * 10) / 10;
            }
            try {
                if (window.SceneManager && SceneManager._scene) out.scene = SceneManager._scene.constructor.name;
            } catch (e) {}
            var c = mainCanvas();
            try {
                if (window.Graphics && Graphics.width && Graphics.height && window.SceneManager) { out.w = Graphics.width; out.h = Graphics.height; }
                else if (c) { out.w = c.width; out.h = c.height; }
            } catch (e) {}
            var r = rendererName(c);
            if (r) out.gl = r;
            memory(out);
            try { window.webkit.messageHandlers.nexStats.postMessage(out); } catch (e) {}
        }
        function loop(t) {
            if (!on) return;
            if (prev > 0) times.push(t - prev);
            prev = t;
            if (t - last >= 1000) { report(t - last); times = []; last = t; }
            requestAnimationFrame(loop);
        }
        window.__nexMemNow = function () { var o = {}; memory(o); return o; };
        window.__nexStats = function (v) {
            if (v && !on) { on = true; times = []; prev = 0; last = performance.now(); requestAnimationFrame(loop); }
            else if (!v) { on = false; }
        };
    })();
    """#

    /// 10.5.2: diagnostics only. 10.4.1 kept ImageBitmap textures on the GPU (memory grew until iOS took the WebGL
    /// context away) and 10.4.2 made PIXI.Assets load pictures as <img> (Karryn's Prison then ran out of memory in
    /// Scene_Boot every time); both are gone, PIXI loads and cleans up as the game intends. This logs what is needed
    /// to find why CGs vanish: PIXI's texture cleanup (how many textures and MB it freed, at most once a minute),
    /// PIXI.Assets.unload, and WebGL context loss/restore.
    static let pixiKeep = #"""
    (function () {
        if (window.__nexPixiKeep) return;
        window.__nexPixiKeep = true;
        var tries = 0, gcDone = false, unloadDone = false, cachedDone = false, lastLog = 0;
        function bytes(t) { return (t && (t.realWidth || t.width || 0) * (t.realHeight || t.height || 0) * 4) || 0; }
        // 10.5.13: a texture PIXI.Assets made from an ImageBitmap comes back blank when WebKit uploads that bitmap a
        // second time (after texture cleanup or a lost WebGL context): Karryn's Prison's CGs vanished minutes in.
        // Such a texture is switched to PIXI's own URL form of ImageBitmapResource: the old bitmap is closed (memory
        // back) and the next draw fetches the picture again into a fresh bitmap, whose first upload works.
        var refetched = 0, refetchTold = 0;
        function refetchable(bt) {
            try {
                var res = bt && bt.resource;
                if (!res || typeof ImageBitmap === 'undefined' || !(res.source instanceof ImageBitmap)) return false;
                if (!('ownsImageBitmap' in res) || typeof res.load !== 'function') return false;
                var url = res.url || res.src || bt.cacheId;
                if (typeof url !== 'string' || !url || /^blob:/i.test(url)) return false;
                var old = res.source;
                res.url = url;
                res.ownsImageBitmap = true;
                res._load = null;
                var empty = document.createElement('canvas');
                empty.width = 0; empty.height = 0;
                res.source = empty;
                bt.__nexGone = true;
                // PIXI's upload() calls load() while source isn't a bitmap; load() puts the fresh bitmap in and calls
                // update(), so the next bind uploads it.
                try { old.close(); } catch (e) {}
                refetched++;
                return true;
            } catch (e) { return false; }
        }
        // 12.2.3: true while a picture under `o` is on its way back; starts loading all of them at once. A failed load
        // is tried again a second later (PIXI would keep the failed promise for good).
        function onItsWay(o, depth) {
            var waiting = false, t = o && o._texture, bt = t && t.baseTexture;
            if (bt && bt.__nexGone) {
                var res = bt.resource;
                if (!res || res.destroyed || res.source instanceof ImageBitmap) bt.__nexGone = false;
                else {
                    waiting = true;
                    if (!res._load) {
                        var load = res.load();
                        if (load && load.catch) load.catch(function () { setTimeout(function () { if (!res.destroyed && !(res.source instanceof ImageBitmap)) res._load = null; }, 1000); });
                    }
                }
            }
            var kids = o && o.children;
            if (kids && depth < 6) for (var i = 0; i < kids.length; i++) if (kids[i].visible !== false && onItsWay(kids[i], depth + 1)) waiting = true;
            return waiting;
        }
        // 12.2.3: cacheAsBitmap keeps ONE finished picture of a figure made of many (Karryn's Prison: 15 layers from 9
        // sheets). Made while a layer was still on its way back, that layer was missing for good ("pieces go missing
        // after a couple of minutes and don't come back"). Until every layer is here the figure is drawn live.
        function watchCached(P) {
            var proto = P.DisplayObject && P.DisplayObject.prototype;
            if (!proto || typeof proto._renderCached !== 'function') return false;
            if (proto.__nexWait) return true;
            proto.__nexWait = true;
            var renderCached = proto._renderCached, told = 0;
            proto._renderCached = function (renderer) {
                var data = this._cacheData;
                if (data && !data.sprite && typeof data.originalRender === 'function' && onItsWay(this, 0)) {
                    if (!told++) console.log('pixi: a finished picture waits for its layers');
                    return data.originalRender.call(this, renderer);
                }
                return renderCached.apply(this, arguments);
            };
            return true;
        }
        // 12.2.3: the ImageBitmap pictures drawn last stay on the GPU, up to this much; the rest is let go as the game
        // wants (Karryn's Prison lets go of everything not drawn in the last frame, every 600 frames).
        var keepBytes = 256 * 1048576;
        function keepRecent(gc, list) {
            var all = [];
            for (var i = 0; i < list.length; i++) {
                var bt = list[i], res = bt && bt.resource;
                if (!res || typeof ImageBitmap === 'undefined' || !(res.source instanceof ImageBitmap) || !('ownsImageBitmap' in res)) continue;
                if (bt.touched !== bt.__nexHeld) bt.__nexUsed = bt.touched;
                all.push(bt);
            }
            all.sort(function (a, b) { return (b.__nexUsed || 0) - (a.__nexUsed || 0); });
            var sum = 0, most = typeof window.__nexKeepBytes === 'number' ? window.__nexKeepBytes : keepBytes;
            for (var k = 0; k < all.length; k++) {
                sum += bytes(all[k]);
                if (sum > most) break;
                all[k].touched = all[k].__nexHeld = gc.count;
            }
        }
        function refetchAll(why, extra) {
            var seen = [], n = 0;
            function one(bt) { if (!bt || seen.indexOf(bt) >= 0) return; seen.push(bt); if (refetchable(bt)) n++; }
            try { var P = window.PIXI, cache = P && P.utils && P.utils.BaseTextureCache; if (cache) Object.keys(cache).forEach(function (k) { one(cache[k]); }); } catch (e) {}
            try { (extra || []).forEach(one); } catch (e) {}
            if (n) console.log('pixi: ' + n + ' pictures (' + why + ') are fetched again when drawn, so they don\'t come back blank');
        }
        window.__nexPixiRefetchAll = refetchAll;
        function watchGC(GC) {
            if (!GC || !GC.prototype || !GC.prototype.run || GC.prototype.__nexWatch) return false;
            var run = GC.prototype.run;
            GC.prototype.__nexWatch = true;
            GC.prototype.run = function () {
                var list = null, before = 0, beforeBytes = 0;
                try {
                    list = this.renderer && this.renderer.texture && this.renderer.texture.managedTextures;
                    if (list) { before = list.length; for (var i = 0; i < list.length; i++) beforeBytes += bytes(list[i]); }
                } catch (e) {}
                var copy = null;
                try { if (list) keepRecent(this, list); } catch (e) {}
                try { copy = list ? list.slice() : null; } catch (e) {}
                var r = run.apply(this, arguments);
                try {
                    if (copy && list.length < before) {
                        for (var k = 0; k < copy.length; k++) if (list.indexOf(copy[k]) < 0) refetchable(copy[k]);
                        if (refetched - refetchTold >= 20) { refetchTold = refetched; console.log('pixi: ' + refetched + ' cleaned-up pictures will be fetched again when drawn'); }
                    }
                    if (list && list.length < before) {
                        var after = 0;
                        for (var j = 0; j < list.length; j++) after += bytes(list[j]);
                        var now = Date.now();
                        if (now - lastLog > 60000) {
                            lastLog = now;
                            console.log('pixi: texture cleanup took ' + (before - list.length) + ' unused textures off the GPU (' + Math.round((beforeBytes - after) / 1048576) + ' MB); they are uploaded again when drawn');
                        }
                    }
                } catch (e) {}
                return r;
            };
            return true;
        }
        function watchUnload(P) {
            try {
                if (!P.Assets || typeof P.Assets.unload !== 'function' || P.Assets.__nexWatch) return !!(P.Assets && P.Assets.__nexWatch);
                var unload = P.Assets.unload;
                P.Assets.__nexWatch = true;
                P.Assets.unload = function (urls) {
                    try {
                        var n = Array.isArray(urls) ? urls.length : 1;
                        var first = Array.isArray(urls) ? urls[0] : urls;
                        console.log('pixi: Assets.unload ' + n + ' (' + String(first && (first.src || first)).slice(-80) + ')');
                    } catch (e) {}
                    return unload.apply(this, arguments);
                };
                return true;
            } catch (e) { return false; }
        }
        // 10.5.4: RPG Maker picture requests per 5 s (more than 200 are logged with the busiest folders): Karryn's
        // Prison asked for 15 383 pictures at once before running out of memory.
        var imgTally = { n: 0, dirs: {}, since: Date.now() }, imgDone = false;
        function watchImages() {
            if (!window.ImageManager || typeof ImageManager.loadBitmap !== 'function' || ImageManager.__nexWatch) return !!(window.ImageManager && ImageManager.__nexWatch);
            var load = ImageManager.loadBitmap;
            ImageManager.__nexWatch = true;
            ImageManager.loadBitmap = function (folder) {
                try {
                    imgTally.n++;
                    var d = String(folder || '').split('/').slice(0, 3).join('/');
                    imgTally.dirs[d] = (imgTally.dirs[d] || 0) + 1;
                    if (imgTally.n === 1000 || imgTally.n === 5000) {
                        var stack = String(new Error().stack || '').split('\n').slice(1, 7).join(' <- ');
                        window.webkit.messageHandlers.nexLog.postMessage('images: ' + imgTally.n + ' pictures asked for in a burst (last ' + folder + '); from: ' + stack);
                    }
                    var now = Date.now();
                    if (now - imgTally.since >= 5000) {
                        if (imgTally.n > 200) {
                            var top = Object.keys(imgTally.dirs).sort(function (a, b) { return imgTally.dirs[b] - imgTally.dirs[a]; }).slice(0, 4)
                                .map(function (k) { return k + ' ×' + imgTally.dirs[k]; }).join(', ');
                            var scene = window.SceneManager && SceneManager._scene ? SceneManager._scene.constructor.name : '?';
                            window.webkit.messageHandlers.nexLog.postMessage('images: ' + imgTally.n + ' pictures asked for in ' + Math.round((now - imgTally.since) / 1000) + ' s (' + scene + '); busiest: ' + top);
                        }
                        imgTally = { n: 0, dirs: {}, since: now };
                    }
                } catch (e) {}
                return load.apply(this, arguments);
            };
            return true;
        }
        function look() {
            if (!imgDone) imgDone = watchImages();
            var P = window.PIXI;
            if (P) {
                if (!gcDone) gcDone = !!(watchGC(P.TextureGCSystem) | watchGC(P.systems && P.systems.TextureGCSystem));
                if (!unloadDone) unloadDone = watchUnload(P);
                if (!cachedDone) cachedDone = watchCached(P);
                if (gcDone && unloadDone && imgDone && cachedDone) return;
            }
            if (++tries < 240) setTimeout(look, 500);
        }
        look();
        // 10.5.8: what the page is doing while it may run out of memory at boot. Every 2 s for 4 minutes, straight
        // to the game log (console lines are capped at 20 a second and get dropped in a busy boot): pictures
        // started (<img> src, createImageBitmap, fetch by folder) and the counted memory.
        (function () {
            var act = { img: 0, bmp: 0, fetch: 0, dirs: {} }, started = Date.now();
            function dir(u) { try { return decodeURIComponent(String(u).replace(/^[a-z]+:\/\/[^/]*/i, '')).split('/').slice(0, 5).join('/'); } catch (e) { return '?'; } }
            function note(kind, u) { act[kind]++; if (u) { var d = dir(u); act.dirs[d] = (act.dirs[d] || 0) + 1; } }
            try {
                var desc = Object.getOwnPropertyDescriptor(HTMLImageElement.prototype, 'src');
                if (desc && desc.set) Object.defineProperty(HTMLImageElement.prototype, 'src', {
                    configurable: true, enumerable: desc.enumerable, get: desc.get,
                    set: function (v) { try { note('img', v); } catch (e) {} return desc.set.call(this, v); }
                });
            } catch (e) {}
            try {
                var cib = window.createImageBitmap;
                if (cib) window.createImageBitmap = function () { try { note('bmp'); } catch (e) {} return cib.apply(window, arguments); };
            } catch (e) {}
            try {
                var f = window.fetch;
                if (f) window.fetch = function (input) { try { note('fetch', input && input.url ? input.url : input); } catch (e) {} return f.apply(window, arguments); };
            } catch (e) {}
            function tick() {
                var secs = Math.round((Date.now() - started) / 1000);
                try {
                    var m = window.__nexMemNow ? window.__nexMemNow() : {};
                    var top = Object.keys(act.dirs).sort(function (a, b) { return act.dirs[b] - act.dirs[a]; }).slice(0, 3)
                        .map(function (k) { return k + ' ×' + act.dirs[k]; }).join(', ');
                    var scene = window.SceneManager && SceneManager._scene ? SceneManager._scene.constructor.name : '-';
                    window.webkit.messageHandlers.nexLog.postMessage('boot ' + secs + ' s (' + scene + '): pictures +' + act.img + ' img +' + act.bmp + ' bitmaps, fetch +' + act.fetch +
                        ', memory GPU ' + (m.gpuMB || 0) + ' MB/' + (m.gpuTex || 0) + ' tex, canvases ' + (m.c2dMB || 0) + ' MB/' + (m.canvases || 0) +
                        ', sounds ' + (m.audioMB || 0) + ' MB, picture cache ' + (m.imgMB || 0) + ' MB/' + (m.img || 0) + (top ? '; busiest: ' + top : ''));
                } catch (e) {}
                act.img = 0; act.bmp = 0; act.fetch = 0; act.dirs = {};
                if (secs < 240) setTimeout(tick, 2000);
            }
            setTimeout(tick, 2000);
        })();
        document.addEventListener('webglcontextlost', function (e) {
            var main = gameScreen(e.target);
            if (main) { try { window.webkit.messageHandlers.nexGraphics.postMessage('lost'); } catch (err) {} }
            console.log('webgl: context lost on ' + (main ? 'the game screen' : 'a ' + (e.target && e.target.tagName) + ' ' + (e.target && e.target.width) + '×' + (e.target && e.target.height)) + ' (iOS took the GPU back, usually when memory runs high)');
            var managed = null;
            try { managed = Graphics._renderer.texture.managedTextures.slice(); } catch (err) {}
            try { window.__nexPixiRefetchAll && window.__nexPixiRefetchAll('lost with the WebGL context', managed); } catch (err) {}
        }, true);
        // 12.5.4: the game screen can stay black after this (the game goes on), so NexPlay offers to restart it.
        document.addEventListener('webglcontextrestored', function (e) {
            console.log('webgl: context restored');
            if (!gameScreen(e.target)) return;
            // 12.5.6: after PIXI has made its textures again. MZ's map renderer makes new, empty ones and never
            // copies the tiles back, so the map stayed black; the map layers are told to upload again.
            setTimeout(function () {
                var redrawn = redrawMap();
                if (redrawn) console.log('webgl: picture rebuilt');
                try { window.webkit.messageHandlers.nexGraphics.postMessage(redrawn ? 'redrawn' : 'restored'); } catch (err) {}
            }, 100);
        }, true);
        // 12.6.0: MV (PIXI 4) keeps buffers, shaders and framebuffers of the lost context, so the whole screen stayed
        // black. A new renderer on the same canvas makes them all again; textures are uploaded again by themselves.
        function newRenderer() {
            try {
                var P = window.PIXI, G = window.Graphics;
                if (!P || String(P.VERSION).charAt(0) !== '4' || !G || !G._createRenderer || !G._renderer || !G._renderer.gl) return false;
                var old = G._renderer, view = old.view;
                try { view.removeEventListener('webglcontextlost', old.handleContextLost, false); } catch (e) {}
                try { view.removeEventListener('webglcontextrestored', old.handleContextRestored, false); } catch (e) {}
                try { old.plugins.interaction.destroy(); } catch (e) {}
                G._createRenderer();
                if (!G._renderer || G._renderer === old) { G._renderer = old; return false; }
                G._renderer.resize(old.width, old.height);
                return true;
            } catch (err) { console.log('webgl: the picture could not be rebuilt: ' + err); return false; }
        }
        function redrawMap() {
            if (newRenderer()) return true;
            try {
                var T = window.Tilemap;
                if (!T || !T.Layer) return false;
                var walk = function (o) {
                    if (!o) return;
                    if (o instanceof T.Layer) { o._needsTexturesUpdate = true; o._needsVertexUpdate = true; }
                    var c = o.children;
                    if (c) for (var i = 0; i < c.length; i++) walk(c[i]);
                };
                walk(window.SceneManager && window.SceneManager._scene);
                return true;
            } catch (e) { return false; }
        }
        function gameScreen(canvas) {
            try {
                var G = window.Graphics;
                var renderer = G && (G._renderer || (G._app && G._app.renderer));
                return !!renderer && renderer.view === canvas;
            } catch (e) { return false; }
        }
    })();
    """#

    /// Sends console output, script errors and files that failed to load to the app's game log.
    /// Limited to 20 lines a second so a game that logs every frame can't slow itself down.
    static let diagnostics = #"""
    (function () {
        var count = 0, windowStart = Date.now(), dropped = 0;
        function allowed() {
            var now = Date.now();
            if (now - windowStart > 1000) {
                if (dropped > 0) { try { window.webkit.messageHandlers.nexLog.postMessage('(' + dropped + ' console lines skipped: over 20 a second)'); } catch (e) {} }
                windowStart = now; count = 0; dropped = 0;
            }
            if (++count <= 20) return true;
            dropped++;
            return false;
        }
        function send(text) {
            try { window.webkit.messageHandlers.nexLog.postMessage(String(text).slice(0, 2000)); } catch (e) {}
        }
        // 8.18.0: objects are written with a budget (depth 3, ~1500 characters). JSON.stringify of a whole game
        // object (a game that logs $gameParty in every battle) cost a frame each time.
        function brief(v, depth, budget) {
            if (budget.left <= 0) return '…';
            if (v === null || v === undefined) return String(v);
            var t = typeof v;
            if (t === 'string') { budget.left -= v.length + 2; return JSON.stringify(v.length > 300 ? v.slice(0, 300) + '…' : v); }
            if (t === 'number' || t === 'boolean') { budget.left -= 6; return String(v); }
            if (t === 'function') { budget.left -= 10; return 'function'; }
            if (t !== 'object') return String(v);
            if (v instanceof Error) return String(v.stack || v);
            if (depth <= 0) { budget.left -= 6; return Array.isArray(v) ? '[…]' : '{…}'; }
            var out = [], n = 0;
            if (Array.isArray(v)) {
                for (var i = 0; i < v.length && budget.left > 0; i++) { if (++n > 40) { out.push('…'); break; } out.push(brief(v[i], depth - 1, budget)); }
                return '[' + out.join(',') + ']';
            }
            for (var k in v) {
                if (!Object.prototype.hasOwnProperty.call(v, k)) continue;
                if (budget.left <= 0 || ++n > 40) { out.push('…'); break; }
                budget.left -= k.length + 3;
                var item;
                try { item = brief(v[k], depth - 1, budget); } catch (e) { item = '?'; }
                out.push(JSON.stringify(k) + ':' + item);
            }
            return '{' + out.join(',') + '}';
        }
        function show(a) {
            try { return typeof a === 'object' && a !== null ? brief(a, 3, { left: 1500 }) : String(a); } catch (e) { return String(a); }
        }
        ['log', 'info', 'warn', 'error'].forEach(function (level) {
            var original = console[level] ? console[level].bind(console) : function () {};
            console[level] = function () {
                original.apply(null, arguments);
                if (allowed()) send('console.' + level + ': ' + Array.prototype.map.call(arguments, show).join(' '));
            };
        });
        window.addEventListener('error', function (e) {
            if (!allowed()) return;
            var t = e.target;
            if (t && t !== window && (t.src || t.href)) {
                // 9.8.1: an empty src (Construct's audio/video probes) resolves to the page itself; not a missing file.
                var url = String(t.src || t.href).split('#')[0];
                if (url === String(location.href).split('#')[0]) return;
                send('failed to load: ' + url); return;
            }
            send('error: ' + e.message + ' at ' + e.filename + ':' + e.lineno);
        }, true);
        window.addEventListener('unhandledrejection', function (e) {
            if (allowed()) send('unhandled rejection: ' + e.reason);
        });
        // 10.1.1: RPG Maker MV/MZ catch errors in the game loop themselves and only draw them on their error screen
        // (MZ writes nothing to the console), so the game log stayed empty while the game showed an error. Every
        // error screen is logged with its message and the first lines of the call stack.
        var hooked = false, tries = 0;
        function hookErrorScreen() {
            if (hooked || ++tries > 240) return;
            var G = window.Graphics;
            if (!G || typeof G.printError !== 'function') { setTimeout(hookErrorScreen, 250); return; }
            hooked = true;
            var original = G.printError;
            G.printError = function (name, message, error) {
                try {
                    var line = 'game error screen: ' + name + ': ' + message;
                    var stack = error && error.stack ? String(error.stack).split('\n').slice(0, 8).join(' | ') : '';
                    if (stack) line += ' | ' + stack;
                    try { if (window.SceneManager && SceneManager._scene) line += ' | scene: ' + SceneManager._scene.constructor.name; } catch (e2) {}
                    send(line.slice(0, 2000));
                } catch (e) {}
                return original.apply(this, arguments);
            };
        }
        hookErrorScreen();
    })();
    """#

    /// 8.18.0 RPG Maker MV/MZ speed-ups for iOS (menus opened with a delay and dropped frames):
    /// - Sound effects are kept after their first load: MV and MZ load (and MV decodes) the file again every time a
    ///   sound plays, so every cursor move in a menu was a file request plus a decode. MV keeps the decoded sound
    ///   (up to ~16 MB), MZ the file bytes.
    /// - A cheaper blur for the menu background (MV blurs the map picture with 26 full-screen canvas draws).
    /// - Videos: the .mp4 is used when the game has one (iOS decodes WebM in software), the other file is tried
    ///   when one fails, and a video that can't play is skipped instead of stopping the game with a load error.
    static let rpgSpeedups = #"""
    (function () {
        if (window.__nexSpeedups) return;
        window.__nexSpeedups = true;
        function note(text) { try { window.webkit.messageHandlers.nexLog.postMessage('speed-ups: ' + text); } catch (e) {} }
        function cacheable(url) { return /\/se\//i.test(String(url || '')); }

        // MARK: MZ: sound effect bytes (fetch)
        var bytes = {}, bytesTotal = 0;
        if (window.fetch) {
            var nativeFetch = window.fetch.bind(window);
            window.fetch = function (input, init) {
                var url = typeof input === 'string' ? input : (input && input.url) || '';
                if (!cacheable(url) || (init && init.method && String(init.method).toUpperCase() !== 'GET')) return nativeFetch.apply(null, arguments);
                var hit = bytes[url];
                if (hit) return Promise.resolve(new Response(hit.slice(0), { status: 200, headers: { 'Content-Type': 'application/octet-stream' } }));
                return nativeFetch.apply(null, arguments).then(function (response) {
                    if (!response.ok || bytesTotal > 12e6) return response;
                    return response.arrayBuffer().then(function (buf) {
                        if (!bytes[url]) { bytes[url] = buf; bytesTotal += buf.byteLength; }
                        return new Response(buf.slice(0), { status: response.status, headers: { 'Content-Type': 'application/octet-stream' } });
                    });
                });
            };
        }

        // MARK: MV: decoded sound effects (XHR + decodeAudioData)
        var decoded = {}, order = [], decodedBytes = 0, decodeKey = null;
        function keep(key, raw, buffer) {
            if (decoded[key]) return;
            var size = (buffer.length || 0) * (buffer.numberOfChannels || 1) * 4 + (raw ? raw.byteLength : 0);
            decoded[key] = { raw: raw, buffer: buffer, size: size };
            order.push(key);
            decodedBytes += size;
            while (decodedBytes > 16e6 && order.length > 1) {
                var old = order.shift();
                if (decoded[old]) { decodedBytes -= decoded[old].size; delete decoded[old]; }
            }
        }
        function wrapContext(ctx) {
            if (!ctx || ctx.__nexDecode || !ctx.decodeAudioData) return;
            ctx.__nexDecode = true;
            var nativeDecode = ctx.decodeAudioData.bind(ctx);
            ctx.decodeAudioData = function (data, ok, fail) {
                var job = decodeKey;
                decodeKey = null;
                if (job && decoded[job.key]) {
                    var b = decoded[job.key].buffer;
                    if (ok) setTimeout(function () { ok(b); }, 0);
                    return Promise.resolve(b);
                }
                var p = nativeDecode(data, function (buffer) {
                    if (job) keep(job.key, job.raw, buffer);
                    if (ok) ok(buffer);
                }, function (e) { if (fail) fail(e); });
                if (p && p.catch) p.catch(function () {});
                return p;
            };
        }
        (function hookMV(tries) {
            if (typeof WebAudio === 'undefined') { if ((tries || 0) < 400) setTimeout(function () { hookMV((tries || 0) + 1); }, 50); return; }
            var proto = WebAudio.prototype;
            // MZ's WebAudio has no _onXhrLoad: it fetches (handled above).
            if (!proto._load || !proto._onXhrLoad || proto.__nexSE) return;
            proto.__nexSE = true;
            var load = proto._load;
            proto._load = function (url) {
                var ctx = WebAudio._context;
                if (!ctx || !cacheable(url)) return load.apply(this, arguments);
                wrapContext(ctx);
                var self = this;
                var real = url;
                try { if (typeof Decrypter !== 'undefined' && Decrypter.hasEncryptedAudio) real = Decrypter.extToEncryptExt(url); } catch (e) {}
                var hit = decoded[real];
                if (hit) {
                    setTimeout(function () {
                        decodeKey = { key: real, raw: null };
                        try { self._onXhrLoad({ status: 200, response: hit.raw.slice(0) }); } catch (e) {}
                        decodeKey = null;
                    }, 0);
                    return;
                }
                var xhr = new XMLHttpRequest();
                xhr.open('GET', real);
                xhr.responseType = 'arraybuffer';
                xhr.onload = function () {
                    if (xhr.status < 400) {
                        var raw = null;
                        try { raw = xhr.response.slice(0); } catch (e) {}
                        decodeKey = raw ? { key: real, raw: raw } : null;
                        try { self._onXhrLoad(xhr); } finally { decodeKey = null; }
                    }
                };
                xhr.onerror = this._loader || function () { self._hasError = true; };
                xhr.send();
            };
        })();

        // MARK: cheaper menu background blur
        // 9.7.7 MZ: Ogg sounds the browser can't decode. MZ hands .ogg to decodeAudioData whenever
        // canPlayType('audio/ogg') says yes, and uses its own Vorbis decoder (js/libs/vorbisdecoder.js) only otherwise.
        // Some WebKits (the iOS Simulator) say yes and then fail to decode, and the game stops with
        // "Failed to load audio/...". The first failed .ogg decode switches that sound, and every later one, to MZ's
        // decoder.
        (function hookMZOgg(tries) {
            if (typeof WebAudio === 'undefined' || typeof Utils === 'undefined' || !WebAudio.prototype._decodeAudioData ||
                !WebAudio.prototype._createDecoder) {
                if ((tries || 0) < 400) setTimeout(function () { hookMZOgg((tries || 0) + 1); }, 50);
                return;
            }
            var nativeOgg = null;
            var canPlayOgg = Utils.canPlayOgg;
            Utils.canPlayOgg = function () { return nativeOgg === false ? false : canPlayOgg.apply(this, arguments); };
            var decode = WebAudio.prototype._decodeAudioData;
            WebAudio.prototype._decodeAudioData = function (arrayBuffer) {
                var self = this;
                if (typeof VorbisDecoder !== 'function' || this._shouldUseDecoder() || nativeOgg === true ||
                    !/\.ogg_?(\?|$)/i.test(String(this._url || ''))) {
                    return decode.call(this, arrayBuffer);
                }
                WebAudio._context.decodeAudioData(arrayBuffer.slice()).then(function (buffer) {
                    nativeOgg = true;
                    self._onDecode(buffer);
                }, function () {
                    if (nativeOgg === true) {
                        // 10.1.1: WebKit decodes this game's other .ogg files but not this one: MZ's own decoder
                        // gets a try at this file before the game shows "Failed to load".
                        note('WebKit can\'t decode ' + String(self._url || '') + ': trying RPG Maker MZ\'s own decoder');
                        try {
                            self._destroyDecoder();
                            self._createDecoder();
                            if (self._data) self._decoder.send(self._readableBuffer(), self._isLoaded);
                        } catch (e) { self._onError(); }
                        return;
                    }
                    if (nativeOgg !== false) note('this browser can\'t decode Ogg Vorbis: using RPG Maker MZ\'s own decoder');
                    nativeOgg = false;
                    try {
                        self._destroyDecoder();
                        self._createDecoder();
                        if (self._data) self._decoder.send(self._readableBuffer(), self._isLoaded);
                    } catch (e) { self._onError(); }
                });
            };
        })();

        // 10.5.9: when a game asks MV for hundreds of pictures within seconds (Karryn's Prison with FastCutIns
        // rebuilding: 15 383 pose pictures at boot, 1.5 GB of decoded canvases, the web process ran out of memory),
        // the pictures past the first 300 of a burst are only *requested* (MV's own Bitmap.request: pending,
        // nothing decoded, weak in ImageCache, not waited for by ImageManager.isReady). Each one decodes the first
        // time the game shows it: loadBitmap again (MV calls decode() on a cached bitmap that isn't ready) or a
        // sprite/addLoadListener on it. A PC has the memory to hold them all; iOS's web process doesn't.
        // 10.5.12: game options that load every picture at start. Karryn's Prison's "Smoother CG Loading"
        // (ConfigManager.remSmootherCGLoading) preloads all ~15 000 pose pictures through DKTools and, with
        // FastCutIns, every converted sprite sheet (~5 GB decoded). A PC has the RAM; iOS's web process
        // doesn't, so the game was stopped at boot every time. Pictures still load when they are shown.
        (function hookHeavyOptions(tries) {
            if (typeof ConfigManager === 'undefined') { if ((tries || 0) < 400) setTimeout(function () { hookHeavyOptions((tries || 0) + 1); }, 50); return; }
            if (ConfigManager.__nexHeavy) return;
            ConfigManager.__nexHeavy = true;
            var heavy = { remSmootherCGLoading: 'Smoother CG Loading' };
            Object.keys(heavy).forEach(function (key) {
                var told = false;
                try {
                    Object.defineProperty(ConfigManager, key, {
                        configurable: true, enumerable: true,
                        get: function () { return false; },
                        set: function (v) {
                            if (v && !told) { told = true; note('turned off the game option "' + heavy[key] + '": it loads every picture at start, more than iOS lets a game hold'); }
                        }
                    });
                } catch (e) {}
            });
        })();
        (function hookLazyPictures(tries) {
            if (typeof Bitmap === 'undefined' || typeof Bitmap.load !== 'function') { if ((tries || 0) < 400) setTimeout(function () { hookLazyPictures((tries || 0) + 1); }, 50); return; }
            if (typeof Bitmap.request !== 'function' || typeof Bitmap.prototype.decode !== 'function' || Bitmap.__nexLazy) return;
            Bitmap.__nexLazy = true;
            var load = Bitmap.load, burst = 0, lastAt = 0, lazyCount = 0, told = 0, fresh = [];
            function settleFresh() { for (var i = 0; i < fresh.length; i++) fresh[i]._nexFresh = false; fresh = []; }
            Bitmap.load = function (url) {
                var now = Date.now();
                if (now - lastAt > 2000) burst = 0;
                lastAt = now;
                burst++;
                if (burst <= 300) return load.apply(this, arguments);
                var bitmap = Bitmap.request(url);
                bitmap._nexLazy = true;
                bitmap._nexFresh = true;
                if (fresh.length === 0) Promise.resolve().then(settleFresh);
                fresh.push(bitmap);
                lazyCount++;
                if (lazyCount === 1 || lazyCount - told >= 2000) {
                    told = lazyCount;
                    note(lazyCount + ' pictures asked for in one burst are loaded when first shown (memory; last ' + url + ')');
                }
                return bitmap;
            };
            var add = Bitmap.prototype.addLoadListener;
            Bitmap.prototype.addLoadListener = function (listener) {
                try {
                    if (this._nexLazy && !this._nexFresh && !this.isReady() && (this._loadingState === 'pending' || this._loadingState === 'purged')) {
                        this._nexLazy = false;
                        this.decode();
                    }
                } catch (e) {}
                return add.apply(this, arguments);
            };
        })();
        (function hookBlur(tries) {
            if (typeof Bitmap === 'undefined') { if ((tries || 0) < 400) setTimeout(function () { hookBlur((tries || 0) + 1); }, 50); return; }
            if (Bitmap.prototype.__nexBlur || !Bitmap.prototype.blur) return;
            Bitmap.prototype.__nexBlur = true;
            var tmp = null;
            var slowBlur = Bitmap.prototype.blur;
            Bitmap.prototype.blur = function () {
                try {
                    var w = this.width, h = this.height;
                    var canvas = this.canvas || this._canvas, ctx = this.context || this._context;
                    if (!w || !h || !canvas || !ctx) return slowBlur.apply(this, arguments);
                    var sw = Math.max(1, Math.round(w / 3)), sh = Math.max(1, Math.round(h / 3));
                    if (!tmp) tmp = document.createElement('canvas');
                    if (tmp.width !== sw) tmp.width = sw;
                    if (tmp.height !== sh) tmp.height = sh;
                    var t = tmp.getContext('2d');
                    t.imageSmoothingEnabled = true;
                    t.clearRect(0, 0, sw, sh);
                    t.drawImage(canvas, 0, 0, w, h, 0, 0, sw, sh);
                    ctx.save();
                    ctx.imageSmoothingEnabled = true;
                    ctx.globalCompositeOperation = 'copy';
                    ctx.drawImage(tmp, 0, 0, sw, sh, 0, 0, w, h);
                    ctx.restore();
                    if (this._setDirty) this._setDirty();
                } catch (e) {
                    return slowBlur.apply(this, arguments);
                }
            };
        })();

        // MARK: 8.18.3 media play() promises
        // Pausing a game (Game Panel, cheat engine, going to the background) pauses its <audio>/<video>; a play()
        // the game started then rejects with AbortError, and MZ stops the game on an unhandled rejection. The
        // promise is returned unchanged; only an empty catch is added so the rejection counts as handled.
        try {
            var nativePlay = HTMLMediaElement.prototype.play;
            HTMLMediaElement.prototype.play = function () {
                var p = nativePlay.apply(this, arguments);
                if (p && p.catch) p.catch(function () {});
                return p;
            };
        } catch (e) {}

        // MARK: 8.18.3 Script commands with a line break inside a string
        // Event Script commands (355 + 655 lines) are joined with "\n"; a quoted text written over two lines then
        // is not valid JavaScript ("SCRIPT CALL ERROR", the command does nothing, also on PC). When the joined
        // script does not compile, but does with the line breaks inside quotes written as \n, the fixed script
        // is used. The command count stays the same (655 lines become empty), so saved event positions still match.
        function quoteBreaks(code) {
            var out = '', quote = null;
            for (var i = 0; i < code.length; i++) {
                var c = code.charAt(i);
                if (quote) {
                    if (c === '\\') { out += c + code.charAt(i + 1); i++; continue; }
                    if (c === quote) quote = null;
                    else if (c === '\n' && quote !== '`') { out += '\\n'; continue; }
                    else if (c === '\r') continue;
                } else if (c === '"' || c === "'" || c === '`') {
                    quote = c;
                }
                out += c;
            }
            return out;
        }
        function compiles(code) { try { new Function(code); return true; } catch (e) { return false; } }
        var scriptFixes = 0;
        function fixList(list) {
            if (!list || !list.length) return;
            for (var i = 0; i < list.length; i++) {
                var cmd = list[i];
                if (!cmd || cmd.code !== 355) continue;
                var j = i + 1, lines = [String(cmd.parameters[0])];
                while (list[j] && list[j].code === 655) { lines.push(String(list[j].parameters[0])); j++; }
                if (lines.length < 2) continue;
                var code = lines.join('\n');
                if (compiles(code)) continue;
                var fixed = quoteBreaks(code);
                if (fixed === code || !compiles(fixed)) continue;
                cmd.parameters[0] = fixed;
                for (var k = i + 1; k < j; k++) list[k].parameters[0] = '';
                if (++scriptFixes <= 10) note('fixed a Script command with a line break inside quotes: ' + fixed.slice(0, 80));
            }
        }
        function fixPages(pages) { (pages || []).forEach(function (page) { if (page) fixList(page.list); }); }
        (function hookData(tries) {
            if (typeof DataManager === 'undefined' || !DataManager.onLoad) { if ((tries || 0) < 400) setTimeout(function () { hookData((tries || 0) + 1); }, 50); return; }
            if (DataManager.__nexScripts) return;
            DataManager.__nexScripts = true;
            var onLoad = DataManager.onLoad;
            DataManager.onLoad = function (object) {
                try {
                    if (object === window.$dataMap && object && object.events) {
                        object.events.forEach(function (ev) { if (ev) fixPages(ev.pages); });
                    } else if (object === window.$dataCommonEvents) {
                        object.forEach(function (ce) { if (ce) fixList(ce.list); });
                    } else if (object === window.$dataTroops) {
                        object.forEach(function (troop) { if (troop) fixPages(troop.pages); });
                    }
                } catch (e) {}
                return onLoad.apply(this, arguments);
            };
        })();

        // MARK: videos
        var exists = {};
        function fileExists(url) {
            if (url in exists) return exists[url];
            var found = false;
            try {
                var xhr = new XMLHttpRequest();
                xhr.open('HEAD', url, false);
                xhr.send(null);
                found = xhr.status >= 200 && xhr.status < 300;
            } catch (e) {}
            exists[url] = found;
            return found;
        }
        function other(src) {
            if (/\.webm(\?|#|$)/i.test(src)) return src.replace(/\.webm(?=(\?|#|$))/i, '.mp4');
            if (/\.mp4(\?|#|$)/i.test(src)) return src.replace(/\.mp4(?=(\?|#|$))/i, '.webm');
            return null;
        }
        function preferMp4(src) {
            if (!/\.webm(\?|#|$)/i.test(src)) return src;
            var mp4 = other(src);
            return mp4 && fileExists(mp4) ? mp4 : src;
        }
        function guard(element, src, retry, giveUp) {
            var alt = other(src), tried = false;
            var original = element.onerror;
            element.onerror = function () {
                if (!tried && alt && fileExists(alt)) {
                    tried = true;
                    note('video ' + src.split('/').pop() + ' could not play, trying ' + alt.split('/').pop());
                    retry(alt);
                    return;
                }
                note('video ' + src.split('/').pop() + ' could not play; skipped');
                giveUp(original);
            };
        }
        (function hookVideo(tries) {
            if (typeof Graphics === 'undefined') { if ((tries || 0) < 400) setTimeout(function () { hookVideo((tries || 0) + 1); }, 50); return; }
            if (Graphics._playVideo && !Graphics.__nexVideo) {
                // MV
                Graphics.__nexVideo = true;
                var playMV = Graphics._playVideo;
                Graphics._playVideo = function (src) {
                    var first = preferMp4(String(src));
                    playMV.call(this, first);
                    var self = this;
                    if (this._video) guard(this._video, first, function (alt) {
                        playMV.call(self, alt);
                        if (self._video) self._video.onerror = function () { note('video skipped'); try { self._onVideoError(); } catch (e) {} };
                    }, function () { try { self._onVideoError(); } catch (e) {} });
                };
            }
            if (typeof Video !== 'undefined' && Video.play && !Video.__nexVideo) {
                // MZ
                Video.__nexVideo = true;
                var playMZ = Video.play;
                Video.play = function (src) {
                    var first = preferMp4(String(src));
                    playMZ.call(this, first);
                    var self = this;
                    if (this._element) guard(this._element, first, function (alt) {
                        playMZ.call(self, alt);
                        if (self._element) self._element.onerror = function () { note('video skipped'); try { self._loading = false; self._onEnd(); } catch (e) {} };
                    }, function () { try { self._loading = false; self._onEnd(); } catch (e) {} });
                };
            }
        })();
        // 10.1.1: a sound that won't load (missing, cut short or in a format iOS can't decode) stopped the whole game on
        // RPG Maker's "Failed to load ... .ogg" screen. It is tried once more; if it fails again it is skipped (the game
        // goes on without it) and its name goes to the game log.
        (function hookAudioErrors(tries) {
            if (typeof AudioManager === 'undefined' || typeof WebAudio === 'undefined') {
                if ((tries || 0) < 400) setTimeout(function () { hookAudioErrors((tries || 0) + 1); }, 50);
                return;
            }
            // 10.1.2: tries are counted per sound object, so the next time the game plays that music it gets new tries.
            function skip(webAudio, url) {
                var real = '';
                try { real = webAudio._realUrl ? webAudio._realUrl() : url; } catch (e) { real = url; }
                note('sound skipped for now, it can\'t be loaded: ' + url + (real && real !== url ? ' (file ' + real + ')' : ''));
                // Why: is the file there at all? (A missing file can't play; a file that is there didn't decode.)
                try {
                    fetch(real || url, { method: 'HEAD' }).then(function (r) {
                        note('sound file ' + (real || url) + ': ' + (r.ok ? 'present (' + (r.headers.get('content-length') || '?') + ' bytes), it did not decode' : 'missing (' + r.status + ')'));
                    }, function () {});
                } catch (e) {}
                try { webAudio.stop(); } catch (e) {}
                webAudio._isError = false;
                webAudio._hasError = false;
                webAudio._nexSkipped = true;
            }
            if (typeof AudioManager.throwLoadError === 'function') {
                // MZ: checkErrors -> throwLoadError(webAudio) -> the Retry screen.
                AudioManager.throwLoadError = function (webAudio) {
                    var url = String((webAudio && webAudio.url) || (webAudio && webAudio._url) || '');
                    webAudio._nexTries = (webAudio._nexTries || 0) + 1;
                    if (webAudio._nexTries <= 2 && typeof webAudio.retry === 'function') {
                        note('a sound didn\'t load, trying again: ' + url);
                        webAudio._isError = false;
                        try { webAudio.retry(); } catch (e) { skip(webAudio, url); }
                        return;
                    }
                    skip(webAudio, url);
                };
            }
            if (typeof AudioManager.checkWebAudioError === 'function') {
                // MV: checkWebAudioError throws "Failed to load: <url>".
                AudioManager.checkWebAudioError = function (webAudio) {
                    if (!webAudio || webAudio._nexSkipped || !webAudio.isError || !webAudio.isError()) return;
                    skip(webAudio, String(webAudio._url || webAudio.url || ''));
                };
            }
        })();
    })();
    """#

    /// RPG Maker runtime. Owns the frame loop so the game can be paused, sped up and kept focused.
    /// window.__nex.setSpeed(n), window.__nex.pause(), window.__nex.resume().
    private static let rpgRuntimeBody = #"""
    (function () {
        var cfg = window.__nexSettings || {};

        // MZ updates the game only while the page has focus, and the app window always has it.
        try { Document.prototype.hasFocus = function () { return true; }; } catch (e) {}

        var nativeRAF = window.requestAnimationFrame.bind(window);
        var waiting = new Map();
        var nextId = 1, scheduled = false, paused = false;
        var speed = 1, speedApplied = false;
        var size = '';

        function rethrow(e) { setTimeout(function () { throw e; }, 0); }

        function applySpeed() {
            if (typeof SceneManager === 'undefined') return;
            if (SceneManager.determineRepeatNumber) {
                // MZ runs as many updates as this says for each frame.
                if (!SceneManager.__nexWrapped) {
                    SceneManager.__nexWrapped = true;
                    var repeat = SceneManager.determineRepeatNumber;
                    SceneManager.determineRepeatNumber = function (deltaTime) {
                        return repeat.call(this, deltaTime) * speed;
                    };
                }
            } else {
                // MV runs one update for each _deltaTime seconds of real time.
                SceneManager._deltaTime = 1 / 60 / speed;
            }
            speedApplied = true;
        }

        function reportSize() {
            // A game or a plugin can change the resolution from any script, and no event reports it.
            if (typeof Graphics === 'undefined' || !Graphics.width) return;
            var next = Graphics.width + 'x' + Graphics.height;
            if (next === size) return;
            size = next;
            try { window.webkit.messageHandlers.nexSize.postMessage({ width: Graphics.width, height: Graphics.height }); } catch (e) {}
        }

        function runFrame(time) {
            scheduled = false;
            if (paused) return;
            var callbacks = Array.from(waiting.values());
            waiting.clear();
            if (!speedApplied) applySpeed();
            for (var i = 0; i < callbacks.length; i++) {
                try { callbacks[i](time); } catch (e) { rethrow(e); }
            }
            reportSize();
        }

        function schedule() {
            if (!scheduled && !paused && waiting.size) {
                scheduled = true;
                nativeRAF(runFrame);
            }
        }

        window.requestAnimationFrame = function (callback) {
            var id = nextId++;
            waiting.set(id, callback);
            schedule();
            return id;
        };
        window.cancelAnimationFrame = function (id) { waiting.delete(id); };

        var playingMedia = [];
        // 9.6.0: the Game Panel's Pause Game. A user pause stays while the app goes to the background and back,
        // or a sheet opens and closes (those pause and resume too); only userPause(false) ends it.
        var userPaused = false;
        function audioContext() { return typeof WebAudio !== 'undefined' ? WebAudio._context : null; }

        window.__nex = {
            pause: function () {
                var wasPaused = paused;
                paused = true;
                var context = audioContext();
                // MZ stops the game on any unhandled rejection, and WebKit rejects a pending suspend() or play()
                // with AbortError when resume() or pause() follows too soon.
                if (context && context.state === 'running') context.suspend().catch(function () {});
                // A second pause must not forget what the first one stopped.
                if (wasPaused) return;
                playingMedia = Array.from(document.querySelectorAll('video, audio')).filter(function (m) { return !m.paused; });
                playingMedia.forEach(function (m) { m.pause(); });
            },
            userPause: function (on) {
                userPaused = !!on;
                if (userPaused) window.__nex.pause(); else window.__nex.resume();
            },
            resume: function () {
                if (userPaused) return;
                paused = false;
                var context = audioContext();
                if (context && context.state === 'suspended') context.resume().catch(function () {});
                playingMedia.forEach(function (m) { var p = m.play(); if (p && p.catch) p.catch(function () {}); });
                playingMedia = [];
                // MV counts the time since its last update and would run up to 15 updates at once to catch up.
                if (typeof SceneManager !== 'undefined' && '_currentTime' in SceneManager) {
                    SceneManager._currentTime = performance.now();
                }
                schedule();
            },
            setSpeed: function (multiplier) {
                speed = multiplier;
                applySpeed();
            }
        };

        // 8.18.0 Screen size. One place decides how big the picture is, for every mode, and it can change while
        // the game runs (window.__nexScale). The old way (RPG Maker's own letterbox, plus a UIKit transform on top)
        // depended on _stretchEnabled (off with the desktop user agent in browser mode = the game at 1:1, zoomed in
        // and cut off), on a 980 px layout viewport, and on the canvas size measured at the wrong moment.
        //   fit     whole picture, as big as possible (letterbox)
        //   fill    covers the screen, edges cut
        //   stretch fills the screen, shape not kept
        //   pixel   like fit, but a whole number of screen pixels per game pixel (sharp pixel art)
        //   game    the game's own code (Graphics._centerElement as shipped)
        var scaleMode = cfg.scaling || 'fit';
        var nativeCenter = null, nativeToX = null, nativeToY = null;
        function viewSize() {
            var de = document.documentElement;
            var vw = window.innerWidth || (de && de.clientWidth) || 0;
            var vh = window.innerHeight || (de && de.clientHeight) || 0;
            return [vw, vh];
        }
        function scaleFor(w, h) {
            var v = viewSize(), vw = v[0], vh = v[1];
            if (!w || !h || !vw || !vh) return null;
            var sx = vw / w, sy = vh / h, fit = Math.min(sx, sy);
            switch (scaleMode) {
            case 'fill': sx = sy = Math.max(sx, sy); break;
            case 'stretch': break;
            case 'pixel':
                var dpr = window.devicePixelRatio || 1;
                var whole = Math.floor(fit * dpr + 0.001) / dpr;
                sx = sy = whole >= 1 / dpr ? whole : fit;
                break;
            default: sx = sy = fit;
            }
            return [sx, sy, vw, vh];
        }
        function relayout() {
            try { if (typeof Graphics !== 'undefined' && Graphics._updateAllElements && Graphics._canvas) Graphics._updateAllElements(); } catch (e) {}
        }
        var relayoutTimer = 0;
        function relayoutSoon() {
            clearTimeout(relayoutTimer);
            relayoutTimer = setTimeout(relayout, 60);
        }
        window.__nexRelayout = function () { relayout(); relayoutSoon(); return scaleMode; };
        window.__nexScale = function (mode) {
            scaleMode = ['fit', 'fill', 'stretch', 'pixel', 'game'].indexOf(mode) >= 0 ? mode : 'fit';
            relayout();
            return scaleMode;
        };
        window.addEventListener('resize', relayoutSoon);
        window.addEventListener('orientationchange', relayoutSoon);
        (function patchScaling() {
            if (typeof Graphics === 'undefined' || !Graphics._centerElement) { setTimeout(patchScaling, 30); return; }
            if (Graphics.__nexScaled) return;
            Graphics.__nexScaled = true;
            nativeCenter = Graphics._centerElement;
            nativeToX = Graphics.pageToCanvasX;
            nativeToY = Graphics.pageToCanvasY;
            Graphics._centerElement = function (element) {
                if (!element) return;
                if (scaleMode === 'game') return nativeCenter.apply(this, arguments);
                // The game's size decides the scale; each element (canvas, video, error box) keeps its own size.
                var gw = this._width || element.width, gh = this._height || element.height;
                var s = scaleFor(gw, gh);
                if (!s) return nativeCenter.apply(this, arguments);
                var w = element.width || gw, h = element.height || gh;
                var cw = w * s[0], ch = h * s[1];
                var style = element.style;
                style.position = 'absolute';
                style.margin = '0';
                style.right = 'auto';
                style.bottom = 'auto';
                function px(v) { return (Math.round(v * 100) / 100) + 'px'; }
                style.left = px((s[2] - cw) / 2);
                style.top = px((s[3] - ch) / 2);
                style.width = px(cw);
                style.height = px(ch);
                if (element === this._canvas) this._realScale = s[0];
            };
            Graphics.pageToCanvasX = function (x) {
                if (scaleMode === 'game' && nativeToX) return nativeToX.apply(this, arguments);
                var c = this._canvas;
                if (!c) return 0;
                var r = c.getBoundingClientRect();
                return Math.round((x - r.left) * c.width / (r.width || 1));
            };
            Graphics.pageToCanvasY = function (y) {
                if (scaleMode === 'game' && nativeToY) return nativeToY.apply(this, arguments);
                var c = this._canvas;
                if (!c) return 0;
                var r = c.getBoundingClientRect();
                return Math.round((y - r.top) * c.height / (r.height || 1));
            };
            relayout();
            // The web view often gets its final size a moment after the game sized itself.
            [250, 1000, 3000].forEach(function (ms) { setTimeout(relayout, ms); });
        })();

        if (cfg.pixelated) {
            document.addEventListener('DOMContentLoaded', function () {
                var s = document.createElement('style');
                s.textContent = 'canvas, video { image-rendering: pixelated; }';
                document.head.appendChild(s);
            });
        }
    })();
    """#

    static func rpgRuntime(pixelated: Bool, scaling: ScreenScaling = .fit) -> String {
        "window.__nexSettings = { pixelated: \(pixelated ? "true" : "false"), scaling: '\(scaling.rawValue)' };\n"
            + rpgRuntimeBody
    }

    /// NW.js shim for RPG Maker games: window.require (fs, path, os, nw.gui), window.nw, window.process.
    /// With it Utils.isNwjs() is true and MV/MZ keep saves as files in save/ next to index.html.
    /// fs calls become synchronous requests to NexSchemeHandler. "/" is the folder of the entry page.
    private static let nwShimBody = #"""
    (function () {
        'use strict';
        // 9.2.0: a fuller NW.js + Node.js environment, so games that start on a PC under NW.js start here without a
        // per-game fix. "/" is the NW.js app folder (where package.json is). Everything is checked by
        // tools/tests/nwjs_shim_test.js (run it after every change to this script).
        var base = String(window.__nexBase || '').split('/').map(encodeURIComponent).join('/');
        var origin = location.protocol + '//' + location.host;
        function exit() {
            try { window.webkit.messageHandlers.nexLog.postMessage('nw: the game asked to quit'); } catch (e) {}
            try { window.webkit.messageHandlers.nexExit.postMessage('exit'); } catch (e) {}
        }
        function noop() {}
        var startedAt = Date.now();

        // MARK: stand-ins and logging
        // 8.18.1/8.18.2: anything NexPlay doesn't know is a quiet stand-in that can be called, constructed and read
        // without throwing; every first use is written to the game log ("nw: ..."), so a later problem points at
        // the part to build properly.
        var told = {}, toldCount = 0;
        function tell(text) {
            if (told[text] || toldCount >= 60) return;
            told[text] = true;
            toldCount++;
            try { window.webkit.messageHandlers.nexLog.postMessage('nw: ' + text + ' (no iPhone version, did nothing)'); } catch (e) {}
        }
        function quiet(name) {
            var target = function () {};
            return new Proxy(target, {
                get: function (t, key) {
                    if (typeof key === 'symbol' || key === 'then') return undefined;
                    if (key === 'prototype') return t.prototype;
                    if (key in t) return t[key];
                    t[key] = quiet(name + '.' + String(key));
                    return t[key];
                },
                set: function (t, key, value) { t[key] = value; return true; },
                apply: function () { tell('game called ' + name + '()'); return quiet(name + '()'); },
                construct: function () { tell('game made new ' + name); return quiet('new ' + name); }
            });
        }
        function withQuiet(object, name, onSet) {
            return new Proxy(object, {
                get: function (t, key) {
                    if (key in t || typeof key === 'symbol' || key === 'then') return t[key];
                    t[key] = quiet(name + '.' + String(key));
                    return t[key];
                },
                set: function (t, key, value) {
                    t[key] = value;
                    if (onSet) onSet(key, value);
                    return true;
                }
            });
        }

        // MARK: events (EventEmitter, also the base of process, streams and nw.Window)
        function EventEmitter() { this._events = {}; this._max = 10; }
        EventEmitter.prototype._list = function (name) {
            if (!this._events) this._events = {};
            return this._events[name] || (this._events[name] = []);
        };
        EventEmitter.prototype.on = EventEmitter.prototype.addListener = function (name, fn) {
            this._list(name).push(fn);
            return this;
        };
        EventEmitter.prototype.prependListener = function (name, fn) { this._list(name).unshift(fn); return this; };
        EventEmitter.prototype.once = function (name, fn) {
            var self = this;
            function wrapper() { self.removeListener(name, wrapper); return fn.apply(this, arguments); }
            wrapper.listener = fn;
            return this.on(name, wrapper);
        };
        EventEmitter.prototype.prependOnceListener = EventEmitter.prototype.once;
        EventEmitter.prototype.off = EventEmitter.prototype.removeListener = function (name, fn) {
            var list = this._list(name);
            for (var i = list.length - 1; i >= 0; i--) {
                if (list[i] === fn || list[i].listener === fn) { list.splice(i, 1); break; }
            }
            return this;
        };
        EventEmitter.prototype.removeAllListeners = function (name) {
            if (!this._events) this._events = {};
            if (name === undefined) this._events = {}; else delete this._events[name];
            return this;
        };
        EventEmitter.prototype.emit = function (name) {
            var list = this._list(name).slice();
            var args = Array.prototype.slice.call(arguments, 1);
            if (name === 'error' && !list.length) {
                var error = args[0] instanceof Error ? args[0] : new Error('Unhandled error: ' + args[0]);
                throw error;
            }
            for (var i = 0; i < list.length; i++) list[i].apply(this, args);
            return list.length > 0;
        };
        EventEmitter.prototype.listeners = function (name) { return this._list(name).map(function (f) { return f.listener || f; }); };
        EventEmitter.prototype.rawListeners = function (name) { return this._list(name).slice(); };
        EventEmitter.prototype.listenerCount = function (name) { return this._list(name).length; };
        EventEmitter.prototype.eventNames = function () { return Object.keys(this._events || {}); };
        EventEmitter.prototype.setMaxListeners = function (n) { this._max = n; return this; };
        EventEmitter.prototype.getMaxListeners = function () { return this._max; };
        EventEmitter.EventEmitter = EventEmitter;
        EventEmitter.defaultMaxListeners = 10;
        EventEmitter.once = function (emitter, name) {
            return new Promise(function (resolve) { emitter.once(name, function () { resolve(Array.prototype.slice.call(arguments)); }); });
        };

        // MARK: Buffer (Node's Buffer over Uint8Array: utf8, base64, hex, latin1/binary/ascii, utf16le)
        var utf8Decoder = new TextDecoder('utf-8');
        var utf8Encoder = new TextEncoder();
        function encodingOf(e) {
            var n = String(e || 'utf8').toLowerCase().replace('-', '');
            if (n === 'binary' || n === 'ascii') return 'latin1';
            if (n === 'ucs2' || n === 'utf16le') return 'utf16le';
            return n;
        }
        function bytesFromString(text, encoding) {
            text = String(text);
            switch (encodingOf(encoding)) {
            case 'base64': case 'base64url': {
                var clean = text.replace(/-/g, '+').replace(/_/g, '/').replace(/[^A-Za-z0-9+/]/g, '');
                while (clean.length % 4) clean += '=';
                var raw = atob(clean);
                var b64 = new Uint8Array(raw.length);
                for (var i = 0; i < raw.length; i++) b64[i] = raw.charCodeAt(i);
                return b64;
            }
            case 'hex': {
                var hex = new Uint8Array(Math.floor(text.length / 2));
                for (var h = 0; h < hex.length; h++) hex[h] = parseInt(text.substr(h * 2, 2), 16) || 0;
                return hex;
            }
            case 'latin1': {
                var l = new Uint8Array(text.length);
                for (var k = 0; k < text.length; k++) l[k] = text.charCodeAt(k) & 0xff;
                return l;
            }
            case 'utf16le': {
                var u = new Uint8Array(text.length * 2);
                for (var j = 0; j < text.length; j++) { var c = text.charCodeAt(j); u[j * 2] = c & 0xff; u[j * 2 + 1] = c >> 8; }
                return u;
            }
            default:
                return utf8Encoder.encode(text);
            }
        }
        function stringFromBytes(bytes, encoding) {
            switch (encodingOf(encoding)) {
            case 'base64': case 'base64url': {
                var s = '';
                for (var i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
                var out = btoa(s);
                return encodingOf(encoding) === 'base64url' ? out.replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '') : out;
            }
            case 'hex': {
                var hex = '';
                for (var h = 0; h < bytes.length; h++) hex += (bytes[h] < 16 ? '0' : '') + bytes[h].toString(16);
                return hex;
            }
            case 'latin1': {
                var l = '';
                for (var k = 0; k < bytes.length; k += 0x8000) l += String.fromCharCode.apply(null, bytes.subarray(k, k + 0x8000));
                return l;
            }
            case 'utf16le': {
                var u = '';
                for (var j = 0; j + 1 < bytes.length; j += 2) u += String.fromCharCode(bytes[j] | (bytes[j + 1] << 8));
                return u;
            }
            default:
                return utf8Decoder.decode(bytes);
            }
        }
        class Buffer extends Uint8Array {
            static from(value, encodingOrOffset, length) {
                if (typeof value === 'string') return Buffer._wrap(bytesFromString(value, encodingOrOffset));
                if (value instanceof ArrayBuffer) {
                    var offset = encodingOrOffset || 0;
                    return new Buffer(value, offset, length === undefined ? value.byteLength - offset : length);
                }
                if (ArrayBuffer.isView(value)) return Buffer._wrap(new Uint8Array(value.buffer, value.byteOffset, value.byteLength).slice());
                if (value && value.type === 'Buffer' && Array.isArray(value.data)) return Buffer._wrap(Uint8Array.from(value.data));
                if (Array.isArray(value) || (value && typeof value.length === 'number')) return Buffer._wrap(Uint8Array.from(value));
                throw new TypeError('The first argument must be a string, Buffer, ArrayBuffer or array');
            }
            static _wrap(bytes) { return new Buffer(bytes.buffer, bytes.byteOffset, bytes.byteLength); }
            static alloc(size, fill, encoding) {
                var b = new Buffer(size);
                if (fill !== undefined) b.fill(fill, 0, size, encoding);
                return b;
            }
            static allocUnsafe(size) { return new Buffer(size); }
            static allocUnsafeSlow(size) { return new Buffer(size); }
            static isBuffer(value) { return value instanceof Buffer; }
            static isEncoding(e) { return ['utf8', 'base64', 'base64url', 'hex', 'latin1', 'utf16le'].indexOf(encodingOf(e)) >= 0; }
            static byteLength(value, encoding) {
                if (typeof value !== 'string') return value.byteLength;
                return bytesFromString(value, encoding).length;
            }
            static concat(list, total) {
                if (total === undefined) total = list.reduce(function (n, b) { return n + b.length; }, 0);
                var out = Buffer.alloc(total), at = 0;
                for (var i = 0; i < list.length && at < total; i++) {
                    var part = list[i].subarray(0, Math.min(list[i].length, total - at));
                    out.set(part, at);
                    at += part.length;
                }
                return out;
            }
            static compare(a, b) { return a.compare(b); }
            toString(encoding, start, end) {
                return stringFromBytes(this.subarray(start || 0, end === undefined ? this.length : end), encoding);
            }
            toJSON() { return { type: 'Buffer', data: Array.from(this) }; }
            equals(other) { return this.compare(other) === 0; }
            compare(other) {
                var n = Math.min(this.length, other.length);
                for (var i = 0; i < n; i++) if (this[i] !== other[i]) return this[i] < other[i] ? -1 : 1;
                return this.length === other.length ? 0 : this.length < other.length ? -1 : 1;
            }
            slice(start, end) { return this.subarray(start, end); }
            subarray(start, end) {
                var view = Uint8Array.prototype.subarray.call(this, start, end);
                return new Buffer(view.buffer, view.byteOffset, view.byteLength);
            }
            copy(target, targetStart, sourceStart, sourceEnd) {
                var part = this.subarray(sourceStart || 0, sourceEnd === undefined ? this.length : sourceEnd);
                var room = target.length - (targetStart || 0);
                if (part.length > room) part = part.subarray(0, room);
                target.set(part, targetStart || 0);
                return part.length;
            }
            write(text, offset, length, encoding) {
                if (typeof offset === 'string') { encoding = offset; offset = 0; length = undefined; }
                if (typeof length === 'string') { encoding = length; length = undefined; }
                var bytes = bytesFromString(text, encoding);
                offset = offset || 0;
                var n = Math.min(bytes.length, length === undefined ? this.length - offset : length, this.length - offset);
                this.set(bytes.subarray(0, n), offset);
                return n;
            }
            fill(value, start, end, encoding) {
                if (typeof start === 'string') { encoding = start; start = 0; end = this.length; }
                start = start || 0;
                end = end === undefined ? this.length : end;
                if (typeof value === 'string') {
                    var bytes = bytesFromString(value, encoding);
                    if (!bytes.length) return Uint8Array.prototype.fill.call(this, 0, start, end);
                    for (var i = start; i < end; i++) this[i] = bytes[(i - start) % bytes.length];
                    return this;
                }
                return Uint8Array.prototype.fill.call(this, value, start, end);
            }
            includes(value, offset, encoding) { return this.indexOf(value, offset, encoding) !== -1; }
            indexOf(value, offset, encoding) {
                if (typeof value === 'number') return Uint8Array.prototype.indexOf.call(this, value, offset);
                var needle = typeof value === 'string' ? bytesFromString(value, encoding) : value;
                outer: for (var i = offset || 0; i <= this.length - needle.length; i++) {
                    for (var j = 0; j < needle.length; j++) if (this[i + j] !== needle[j]) continue outer;
                    return i;
                }
                return -1;
            }
            readUInt8(o) { return this[o || 0]; }
            readUInt16LE(o) { o = o || 0; return this[o] | (this[o + 1] << 8); }
            readUInt32LE(o) { o = o || 0; return (this[o] | (this[o + 1] << 8) | (this[o + 2] << 16)) + this[o + 3] * 0x1000000; }
            readInt32LE(o) { o = o || 0; return this[o] | (this[o + 1] << 8) | (this[o + 2] << 16) | (this[o + 3] << 24); }
            readUInt16BE(o) { o = o || 0; return (this[o] << 8) | this[o + 1]; }
            readUInt32BE(o) { o = o || 0; return this[o] * 0x1000000 + ((this[o + 1] << 16) | (this[o + 2] << 8) | this[o + 3]); }
            writeUInt8(v, o) { this[o || 0] = v; return (o || 0) + 1; }
            writeUInt16LE(v, o) { o = o || 0; this[o] = v & 0xff; this[o + 1] = (v >> 8) & 0xff; return o + 2; }
            writeUInt32LE(v, o) { o = o || 0; this[o] = v & 0xff; this[o + 1] = (v >> 8) & 0xff; this[o + 2] = (v >> 16) & 0xff; this[o + 3] = (v >>> 24) & 0xff; return o + 4; }
        }
        Buffer.poolSize = 8192;
        function toBuffer(data, encoding) {
            if (data instanceof Buffer) return data;
            if (typeof data === 'string') return Buffer.from(data, encoding);
            if (data instanceof ArrayBuffer || ArrayBuffer.isView(data)) return Buffer.from(data);
            return Buffer.from(String(data), encoding);
        }

        // MARK: path (POSIX "/" inside the game; Windows "\" and "C:" are understood everywhere, as on a PC)
        function toVirtual(p) {
            p = String(p === undefined || p === null ? '' : p).replace(/\\/g, '/');
            var drive = /^[A-Za-z]:(\/|$)/.exec(p);
            if (drive) p = '/' + p.slice(drive[0].length);
            return p;
        }
        function normalize(p) {
            p = toVirtual(p);
            var parts = [];
            var absolute = p.charAt(0) === '/';
            p.split('/').forEach(function (part) {
                if (part === '..') { if (parts.length && parts[parts.length - 1] !== '..') parts.pop(); else if (!absolute) parts.push('..'); }
                else if (part && part !== '.') parts.push(part);
            });
            var tail = p.slice(-1) === '/' && parts.length ? '/' : '';
            return ((absolute ? '/' : '') + parts.join('/') + tail) || (absolute ? '/' : '.');
        }
        var path = {
            sep: '/',
            delimiter: ':',
            normalize: normalize,
            join: function () {
                var parts = Array.prototype.map.call(arguments, toVirtual).filter(function (s) { return s !== ''; });
                return parts.length ? normalize(parts.join('/')) : '.';
            },
            resolve: function () {
                var out = proc.cwd();
                Array.prototype.forEach.call(arguments, function (part) {
                    part = toVirtual(part);
                    if (!part) return;
                    out = part.charAt(0) === '/' ? part : out + '/' + part;
                });
                return normalize(out).replace(/(.)\/$/, '$1');
            },
            isAbsolute: function (p) { p = String(p); return p.charAt(0) === '/' || p.charAt(0) === '\\' || /^[A-Za-z]:[\\/]/.test(p); },
            dirname: function (p) {
                var trimmed = toVirtual(p).replace(/\/+$/, '');
                var i = trimmed.lastIndexOf('/');
                return i < 0 ? '.' : i === 0 ? '/' : trimmed.slice(0, i);
            },
            basename: function (p, ext) {
                var b = toVirtual(p).replace(/\/+$/, '').split('/').pop();
                return ext && b.slice(-ext.length) === ext && b !== ext ? b.slice(0, -ext.length) : b;
            },
            extname: function (p) {
                var b = path.basename(p);
                var i = b.lastIndexOf('.');
                return i > 0 ? b.slice(i) : '';
            },
            relative: function (from, to) {
                var a = path.resolve(from).split('/').filter(Boolean);
                var b = path.resolve(to).split('/').filter(Boolean);
                while (a.length && b.length && a[0] === b[0]) { a.shift(); b.shift(); }
                return a.map(function () { return '..'; }).concat(b).join('/');
            },
            parse: function (p) {
                var v = toVirtual(p);
                var b = path.basename(v), e = path.extname(v);
                var d = v.indexOf('/') < 0 ? '' : path.dirname(v);
                return { root: v.charAt(0) === '/' ? '/' : '', dir: d, base: b, ext: e, name: e ? b.slice(0, -e.length) : b };
            },
            format: function (o) {
                var b = o.base || ((o.name || '') + (o.ext || ''));
                var d = o.dir || o.root || '';
                return d ? (d.slice(-1) === '/' ? d + b : d + '/' + b) : b;
            },
            toNamespacedPath: function (p) { return p; }
        };
        path.posix = path;
        path.win32 = path;

        // MARK: process (Node's process; Windows folders point into the game's own folder)
        var cwd = '/';
        var proc = new EventEmitter();
        var procFields = {
            title: 'nw',
            platform: 'linux',
            arch: 'x64',
            pid: 1,
            ppid: 0,
            // A version string but no versions.node: Emscripten code (MZ's Effekseer, some plugins) would otherwise
            // think it runs in Node.js, look for __dirname and stop the game before it draws anything.
            version: 'v18.0.0',
            versions: {},
            features: {},
            config: { variables: {} },
            argv: ['nw', '/'],
            execArgv: [],
            execPath: '/',
            exitCode: undefined,
            env: {
                HOME: '/', USERPROFILE: '/', HOMEPATH: '/', HOMEDRIVE: 'C:', SystemDrive: 'C:', SystemRoot: '/Windows',
                APPDATA: '/AppData/Roaming', LOCALAPPDATA: '/AppData/Local', ProgramData: '/ProgramData',
                TEMP: '/', TMP: '/', TMPDIR: '/', USERNAME: 'Player', USER: 'Player', OS: 'Windows_NT',
                LANG: (navigator.language || 'en').replace('-', '_') + '.UTF-8', PATH: '/'
            },
            // MZ's main.js stops when this starts with /private/var, so it stays relative to the game folder.
            // 9.1.3: "/" is the NW.js app folder (package.json), so the page may sit lower (/www/index.html):
            // dirname(mainModule.filename) + save/ stays the page's save/ folder, as in NW.js.
            mainModule: { filename: String(window.__nexMain || '/index.html'), exports: {}, loaded: true, children: [] },
            cwd: function () { return cwd; },
            chdir: function (dir) { cwd = path.resolve(dir); },
            exit: exit,
            abort: exit,
            kill: noop,
            umask: function () { return 18; },
            emitWarning: function (w) { try { console.warn(w); } catch (e) {} },
            binding: function (name) { tell('game called process.binding(' + name + ')'); return quiet('process.binding'); },
            nextTick: function (fn) {
                var args = Array.prototype.slice.call(arguments, 1);
                queueMicrotask(function () { fn.apply(null, args); });
            },
            uptime: function () { return (Date.now() - startedAt) / 1000; },
            hrtime: (function () {
                function hrtime(previous) {
                    var now = performance.now();
                    var s = Math.floor(now / 1000), ns = Math.floor((now % 1000) * 1e6);
                    if (previous) {
                        s -= previous[0]; ns -= previous[1];
                        if (ns < 0) { s--; ns += 1e9; }
                    }
                    return [s, ns];
                }
                hrtime.bigint = function () { return BigInt(Math.floor(performance.now() * 1e6)); };
                return hrtime;
            })(),
            memoryUsage: function () {
                var m = (window.performance && performance.memory) || {};
                var used = m.usedJSHeapSize || 0;
                return { rss: used, heapTotal: m.totalJSHeapSize || used, heapUsed: used, external: 0, arrayBuffers: 0 };
            },
            cpuUsage: function () { return { user: 0, system: 0 }; },
            stdout: { write: function (t) { try { console.log(String(t)); } catch (e) {} return true; }, isTTY: false, on: noop, once: noop, end: noop },
            stderr: { write: function (t) { try { console.warn(String(t)); } catch (e) {} return true; }, isTTY: false, on: noop, once: noop, end: noop },
            stdin: { on: noop, once: noop, resume: noop, pause: noop, setRawMode: noop, isTTY: false }
        };
        Object.keys(procFields).forEach(function (k) { proc[k] = procFields[k]; });

        // MARK: fs over NexSchemeHandler (every call is a synchronous request to the app)
        function urlFor(p) {
            return origin + base + path.resolve(String(p)).split('/').map(encodeURIComponent).join('/');
        }
        // 8.20.4: RPG Maker MV's title and load screens ask the same few questions hundreds of times in one frame
        // (loadGlobalInfo checks every save slot with exists()): HEAD and GET answers are kept for 1.5 s; any write,
        // delete, mkdir or rename forgets them all.
        var answers = {}, answersAt = 0;
        // 10.5.5: what folder listings said about each entry (kind, size, date), so stat() and
        // readdir({withFileTypes}) don't send one request per file. Games that walk big image folders
        // (FastCutIns: tens of thousands of stats at boot) spent minutes blocked on sync requests.
        // 10.5.6: also whole folders (names lower-cased, as the file server ignores case): after 3 single
        // lookups in one folder it is listed once and later stat()/existsSync() there need no request
        // (Karryn's Prison checks ~50 000 pose pictures one by one at boot: 2 minutes blocked).
        var known = {}, knownAt = 0, folders = {}, lookups = {};
        function forget() { answers = {}; answersAt = 0; known = {}; knownAt = 0; folders = {}; lookups = {}; }
        function knownFresh() {
            if (Date.now() - knownAt > 20000) { known = {}; folders = {}; lookups = {}; knownAt = Date.now(); }
        }
        function knownStat(p) {
            knownFresh();
            var full = path.resolve(String(p));
            if (known[full]) return known[full];
            var parent = path.dirname(full);
            if (parent === full) return null;
            var folder = folders[parent];
            if (!folder) {
                lookups[parent] = (lookups[parent] || 0) + 1;
                if (lookups[parent] < 3) return null;
                try { listDetailed(parent); } catch (e) { lookups[parent] = -1000000; return null; }
                folder = folders[parent];
                if (!folder) return null;
            }
            var hit = folder[path.basename(full).toLowerCase()];
            return hit || false;
        }
        function listDetailed(p) {
            var xhr = ok(send('GET', p, null, false, 2), 'scandir', p);
            var items = JSON.parse(xhr.responseText), out = [], base = path.resolve(String(p)), folder = {}, complete = true;
            knownFresh();
            for (var i = 0; i < items.length; i++) {
                var item = items[i];
                if (typeof item === 'string') { out.push({ name: item, kind: null }); complete = false; continue; }
                var entry = { name: item[0], kind: item[1] === 'd' ? 'directory' : 'file', size: item[2] || 0, mtime: item[3] || 0 };
                known[path.join(base, entry.name)] = entry;
                folder[String(entry.name).toLowerCase()] = entry;
                out.push(entry);
            }
            if (complete) folders[base] = folder;
            return out;
        }
        function remembered(method, p, binary, list) {
            var now = Date.now();
            if (now - answersAt > 1500) { answers = {}; answersAt = now; }
            var key = method + (binary ? 'b' : '') + (list ? 'l' + list : '') + ' ' + path.resolve(String(p));
            var hit = answers[key];
            if (hit) return hit;
            var xhr = request(method, p, null, binary, list);
            var headers = {};
            ['X-Nex-Kind', 'X-Nex-Mtime', 'Content-Length'].forEach(function (name) { headers[name] = xhr.getResponseHeader(name); });
            hit = {
                status: xhr.status,
                responseText: method === 'HEAD' ? '' : xhr.responseText,
                getResponseHeader: function (name) { return headers[name] === undefined ? null : headers[name]; }
            };
            answers[key] = hit;
            return hit;
        }
        function send(method, p, body, binary, list) {
            if (method === 'HEAD' || method === 'GET') return remembered(method, p, binary, list);
            forget();
            var xhr = request(method, p, body, binary, list);
            forget();
            return xhr;
        }
        window.__nexFsForget = forget;
        // 10.5.4: every file call is synchronous and blocks the game's thread, so calls are counted: one taking over
        // 0.3 s is logged, and every 5 s with more than 300 calls (or 1 s spent) a summary names the busiest folders
        // and the slowest call. Finds what a long "Scene_Boot" is reading.
        var fsTally = { n: 0, ms: 0, bytes: 0, slow: null, dirs: {}, since: Date.now() };
        function fsNote(method, p, ms, size, list) {
            fsTally.n++; fsTally.ms += ms; fsTally.bytes += size;
            var dir = String(p).replace(/\\/g, '/').split('/').slice(0, 5).join('/');
            fsTally.dirs[dir] = (fsTally.dirs[dir] || 0) + 1;
            if (!fsTally.slow || ms > fsTally.slow.ms) fsTally.slow = { ms: ms, what: method + (list ? ' list ' : ' ') + p };
            if (ms > 300) { try { console.log('fs: slow ' + method + (list ? ' list ' : ' ') + p + ' ' + Math.round(ms) + ' ms, ' + Math.round(size / 1024) + ' KB'); } catch (e) {} }
            var now = Date.now();
            if (now - fsTally.since >= 5000) {
                if (fsTally.n > 300 || fsTally.ms > 1000) {
                    var top = Object.keys(fsTally.dirs).sort(function (a, b) { return fsTally.dirs[b] - fsTally.dirs[a]; }).slice(0, 4)
                        .map(function (d) { return d + ' ×' + fsTally.dirs[d]; }).join(', ');
                    try { console.log('fs: ' + fsTally.n + ' calls in ' + Math.round((now - fsTally.since) / 1000) + ' s, ' + Math.round(fsTally.ms) + ' ms blocked, ' + Math.round(fsTally.bytes / 1048576) + ' MB read; busiest: ' + top + '; slowest: ' + fsTally.slow.what + ' ' + Math.round(fsTally.slow.ms) + ' ms'); } catch (e) {}
                }
                fsTally = { n: 0, ms: 0, bytes: 0, slow: null, dirs: {}, since: now };
            }
        }
        function request(method, p, body, binary, list) {
            var started = (window.performance && performance.now) ? performance.now() : Date.now();
            var xhr = new XMLHttpRequest();
            xhr.open(method, urlFor(p), false);
            if (binary) xhr.overrideMimeType('text/plain; charset=x-user-defined');
            if (list) xhr.setRequestHeader('X-Nex-List', list === 2 ? '2' : '1');
            xhr.send(body === undefined ? null : body);
            try {
                var ended = (window.performance && performance.now) ? performance.now() : Date.now();
                var text = method === 'GET' ? xhr.responseText : '';
                fsNote(method, p, ended - started, text ? text.length : 0, list);
            } catch (e) {}
            return xhr;
        }
        function fsError(code, op, p, status) {
            var error = new Error(code + ': ' + (code === 'ENOENT' ? 'no such file or directory, ' : '') + op + " '" + p + "'" + (status ? ' (' + status + ')' : ''));
            error.code = code;
            error.errno = code === 'ENOENT' ? -2 : code === 'EPERM' ? -1 : -5;
            error.syscall = op;
            error.path = String(p);
            return error;
        }
        function fail(xhr, op, p) {
            var code = xhr.status === 404 ? 'ENOENT' : xhr.status === 403 ? 'EPERM' : 'EIO';
            throw fsError(code, op, p, xhr.status);
        }
        function ok(xhr, op, p) {
            if (xhr.status === 0 || xhr.status >= 300) fail(xhr, op, p);
            return xhr;
        }
        function optionsOf(options) {
            if (typeof options === 'string') return { encoding: options };
            return options || {};
        }
        function readBytes(p) {
            var text = ok(send('GET', p, null, true), 'open', p).responseText;
            var bytes = new Buffer(text.length);
            for (var i = 0; i < text.length; i++) bytes[i] = text.charCodeAt(i) & 0xff;
            return bytes;
        }
        function makeStats(p, kind, size, mtimeMs) {
            var directory = kind === 'directory';
            var mtime = new Date(mtimeMs || 0);
            return {
                dev: 1, ino: 0, mode: directory ? 16877 : 33188, nlink: 1, uid: 0, gid: 0, rdev: 0, blksize: 4096,
                size: size, blocks: Math.ceil(size / 512),
                atime: mtime, mtime: mtime, ctime: mtime, birthtime: mtime,
                atimeMs: mtime.getTime(), mtimeMs: mtime.getTime(), ctimeMs: mtime.getTime(), birthtimeMs: mtime.getTime(),
                isFile: function () { return !directory; },
                isDirectory: function () { return directory; },
                isSymbolicLink: function () { return false; },
                isFIFO: function () { return false; }, isSocket: function () { return false; },
                isBlockDevice: function () { return false; }, isCharacterDevice: function () { return false; }
            };
        }
        function stat(p, options) {
            var seen = knownStat(p);
            if (seen) return makeStats(p, seen.kind, seen.size, seen.mtime);
            if (seen === false) {
                if (options && options.throwIfNoEntry === false) return undefined;
                throw fsError('ENOENT', 'stat', p, 404);
            }
            var xhr = send('HEAD', p);
            if (xhr.status === 0 || xhr.status >= 300) {
                if (options && options.throwIfNoEntry === false && xhr.status === 404) return undefined;
                fail(xhr, 'stat', p);
            }
            return makeStats(p, xhr.getResponseHeader('X-Nex-Kind'), Number(xhr.getResponseHeader('Content-Length')) || 0,
                Number(xhr.getResponseHeader('X-Nex-Mtime')) || 0);
        }
        function bodyFor(data, encoding) {
            if (data === undefined || data === null) return '';
            if (typeof data === 'string') {
                var e = encodingOf(encoding);
                return e === 'utf8' ? data : bytesFromString(data, e);
            }
            if (data instanceof ArrayBuffer || ArrayBuffer.isView(data)) return data;
            // 10.2.4: a Blob (canvas.convertToBlob, fetch().blob()) goes out as its bytes; String(blob) would
            // write the 13 characters "[object Blob]" instead of the picture.
            if (typeof Blob !== 'undefined' && data instanceof Blob) return data;
            if (data && typeof data === 'object' && data.buffer instanceof ArrayBuffer) return new Uint8Array(data.buffer);
            try { window.webkit.messageHandlers.nexLog.postMessage('nw: fs write got ' + Object.prototype.toString.call(data) + ', written as text'); } catch (e) {}
            return String(data);
        }
        function Dirent(name, directory) { this.name = name; this._dir = directory; }
        Dirent.prototype.isFile = function () { return !this._dir; };
        Dirent.prototype.isDirectory = function () { return this._dir; };
        Dirent.prototype.isSymbolicLink = function () { return false; };

        // Open files: the whole file is read on open and written back on close (games use this for save files).
        var handles = {}, nextHandle = 10;
        function handleFor(fd) {
            var h = handles[fd];
            if (!h) throw fsError('EBADF', 'read', String(fd));
            return h;
        }
        function flushHandle(h) {
            if (h.dirty) { ok(send('PUT', h.path, h.data.subarray(0, h.size)), 'write', h.path); h.dirty = false; }
        }
        function grow(h, need) {
            if (need <= h.data.length) return;
            var bigger = new Buffer(Math.max(need, h.data.length * 2, 64));
            bigger.set(h.data.subarray(0, h.size));
            h.data = bigger;
        }

        var fs = {
            constants: { F_OK: 0, R_OK: 4, W_OK: 2, X_OK: 1, O_RDONLY: 0, O_WRONLY: 1, O_RDWR: 2, O_CREAT: 64, O_EXCL: 128,
                O_TRUNC: 512, O_APPEND: 1024, S_IFMT: 61440, S_IFREG: 32768, S_IFDIR: 16384, COPYFILE_EXCL: 1 },
            existsSync: function (p) {
                try {
                    var seen = knownStat(p);
                    if (seen !== null) return !!seen;
                    return send('HEAD', p).status === 200;
                } catch (e) { return false; }
            },
            statSync: stat,
            lstatSync: stat,
            accessSync: function (p) { stat(p); },
            realpathSync: function (p) { stat(p); return path.resolve(String(p)); },
            readFileSync: function (p, options) {
                if (typeof p === 'number') { var h = handleFor(p); return toEncoding(h.data.slice(0, h.size), optionsOf(options).encoding); }
                return toEncoding(readBytes(p), optionsOf(options).encoding);
            },
            writeFileSync: function (p, data, options) {
                if (typeof p === 'number') { var h = handleFor(p); var b = toBuffer(data, optionsOf(options).encoding); grow(h, b.length); h.data.set(b); h.size = b.length; h.dirty = true; return; }
                var o = optionsOf(options);
                if (o.flag === 'a' || o.flag === 'a+') { fs.appendFileSync(p, data, o); return; }
                ok(send('PUT', p, bodyFor(data, o.encoding)), 'open', p);
            },
            appendFileSync: function (p, data, options) {
                var old = fs.existsSync(p) ? readBytes(p) : new Buffer(0);
                ok(send('PUT', p, Buffer.concat([old, toBuffer(data, optionsOf(options).encoding)])), 'open', p);
            },
            copyFileSync: function (from, to) { ok(send('PUT', to, readBytes(from)), 'copyfile', to); },
            cpSync: function (from, to) { fs.copyFileSync(from, to); },
            unlinkSync: function (p) { ok(send('DELETE', p), 'unlink', p); },
            rmdirSync: function (p, options) {
                if (options && options.recursive && !fs.existsSync(p)) return;
                ok(send('DELETE', p), 'rmdir', p);
            },
            rmSync: function (p, options) {
                if (!fs.existsSync(p)) { if (options && options.force) return; throw fsError('ENOENT', 'rm', p); }
                ok(send('DELETE', p), 'rm', p);
            },
            mkdirSync: function (p, options) {
                // MKCOL makes missing parent folders and is fine when the folder exists (as recursive: true).
                ok(send('MKCOL', p), 'mkdir', p);
                return options && options.recursive ? path.resolve(String(p)) : undefined;
            },
            mkdtempSync: function (prefix) {
                var dir = String(prefix) + Math.random().toString(36).slice(2, 8);
                fs.mkdirSync(dir);
                return dir;
            },
            readdirSync: function (p, options) {
                var entries = listDetailed(p);
                if (options && options.withFileTypes) {
                    return entries.map(function (e) {
                        if (e.kind) return new Dirent(e.name, e.kind === 'directory');
                        var s = stat(path.join(String(p), e.name), { throwIfNoEntry: false });
                        return new Dirent(e.name, !!(s && s.isDirectory()));
                    });
                }
                return entries.map(function (e) { return e.name; });
            },
            renameSync: function (from, to) {
                var xhr = new XMLHttpRequest();
                forget();
                xhr.open('MOVE', urlFor(from), false);
                xhr.setRequestHeader('Destination', urlFor(to));
                xhr.send(null);
                forget();
                ok(xhr, 'rename', from);
            },
            truncateSync: function (p, len) {
                var b = fs.existsSync(p) ? readBytes(p) : new Buffer(0);
                var out = Buffer.alloc(len || 0);
                out.set(b.subarray(0, Math.min(b.length, len || 0)));
                ok(send('PUT', p, out), 'truncate', p);
            },
            openSync: function (p, flags) {
                flags = String(flags === undefined ? 'r' : flags);
                var reading = flags.indexOf('r') >= 0;
                var exists = fs.existsSync(p);
                if (reading && !exists && flags.indexOf('+') < 0) throw fsError('ENOENT', 'open', p);
                if (flags.indexOf('x') >= 0 && exists) throw fsError('EEXIST', 'open', p);
                var data = (exists && flags.charAt(0) !== 'w') ? readBytes(p) : new Buffer(0);
                var fd = nextHandle++;
                handles[fd] = { path: path.resolve(String(p)), data: data, size: data.length, position: flags.charAt(0) === 'a' ? data.length : 0,
                    append: flags.charAt(0) === 'a', dirty: flags.charAt(0) === 'w' || (flags.charAt(0) === 'a' && !exists) };
                return fd;
            },
            closeSync: function (fd) { var h = handleFor(fd); flushHandle(h); delete handles[fd]; },
            fsyncSync: function (fd) { flushHandle(handleFor(fd)); },
            fdatasyncSync: function (fd) { flushHandle(handleFor(fd)); },
            fstatSync: function (fd) { var h = handleFor(fd); return makeStats(h.path, 'file', h.size, Date.now()); },
            ftruncateSync: function (fd, len) { var h = handleFor(fd); grow(h, len || 0); h.size = len || 0; h.dirty = true; },
            readSync: function (fd, buffer, offset, length, position) {
                var h = handleFor(fd);
                if (offset && typeof offset === 'object') { position = offset.position; length = offset.length; offset = offset.offset; }
                offset = offset || 0;
                if (length === undefined) length = buffer.length - offset;
                var at = (position === null || position === undefined) ? h.position : position;
                var n = Math.max(0, Math.min(length, h.size - at));
                buffer.set(h.data.subarray(at, at + n), offset);
                if (position === null || position === undefined) h.position = at + n;
                return n;
            },
            writeSync: function (fd, data, offsetOrPosition, lengthOrEncoding, position) {
                var h = handleFor(fd);
                var bytes, pos;
                if (typeof data === 'string') {
                    bytes = bytesFromString(data, typeof lengthOrEncoding === 'string' ? lengthOrEncoding : 'utf8');
                    pos = typeof offsetOrPosition === 'number' ? offsetOrPosition : null;
                } else {
                    var off = offsetOrPosition || 0;
                    var len = typeof lengthOrEncoding === 'number' ? lengthOrEncoding : data.length - off;
                    bytes = new Uint8Array(data.buffer, data.byteOffset + off, len);
                    pos = typeof position === 'number' ? position : null;
                }
                var at = h.append ? h.size : (pos === null ? h.position : pos);
                grow(h, at + bytes.length);
                h.data.set(bytes, at);
                h.size = Math.max(h.size, at + bytes.length);
                if (pos === null) h.position = at + bytes.length;
                h.dirty = true;
                return bytes.length;
            },
            utimesSync: noop, futimesSync: noop, chmodSync: noop, fchmodSync: noop, chownSync: noop, lchownSync: noop,
            symlinkSync: function (target, p) { fs.copyFileSync(target, p); },
            linkSync: function (target, p) { fs.copyFileSync(target, p); },
            readlinkSync: function (p) { return path.resolve(String(p)); },
            watch: function () { var w = new EventEmitter(); w.close = noop; w.ref = function () { return w; }; w.unref = w.ref; return w; },
            watchFile: noop,
            unwatchFile: noop,
            Dirent: Dirent,
            Stats: function () {}
        };
        function toEncoding(bytes, encoding) {
            if (!encoding) return bytes;
            return stringFromBytes(bytes, encoding);
        }
        // Callback forms run the same requests one tick later (Node calls back asynchronously too).
        ['readFile', 'writeFile', 'appendFile', 'copyFile', 'cp', 'unlink', 'mkdir', 'mkdtemp', 'readdir', 'stat', 'lstat',
            'rename', 'rmdir', 'rm', 'access', 'realpath', 'open', 'close', 'fsync', 'fstat', 'ftruncate', 'truncate',
            'utimes', 'chmod', 'chown', 'symlink', 'readlink'].forEach(function (name) {
            fs[name] = function () {
                var args = Array.prototype.slice.call(arguments);
                var callback = typeof args[args.length - 1] === 'function' ? args.pop() : noop;
                setTimeout(function () {
                    var result;
                    try { result = fs[name + 'Sync'].apply(null, args); } catch (error) { callback(error); return; }
                    callback(null, result);
                }, 0);
            };
        });
        fs.realpath.native = fs.realpath;
        fs.realpathSync.native = fs.realpathSync;
        fs.exists = function (p, callback) { setTimeout(function () { callback(fs.existsSync(p)); }, 0); };
        fs.read = function (fd, buffer, offset, length, position, callback) {
            setTimeout(function () {
                try { var n = fs.readSync(fd, buffer, offset, length, position); callback(null, n, buffer); } catch (e) { callback(e); }
            }, 0);
        };
        fs.write = function () {
            var args = Array.prototype.slice.call(arguments);
            var callback = typeof args[args.length - 1] === 'function' ? args.pop() : noop;
            setTimeout(function () {
                try { var n = fs.writeSync.apply(null, args); callback(null, n, args[1]); } catch (e) { callback(e); }
            }, 0);
        };
        fs.createReadStream = function (p, options) {
            var s = new EventEmitter();
            s.pipe = function (dest) { s.on('data', function (c) { dest.write(c); }); s.on('end', function () { if (dest.end) dest.end(); }); return dest; };
            s.close = s.destroy = noop;
            s.setEncoding = function (e) { s._enc = e; return s; };
            setTimeout(function () {
                try {
                    var data = readBytes(p);
                    var enc = s._enc || (options && optionsOf(options).encoding);
                    s.emit('open'); s.emit('ready');
                    s.emit('data', enc ? stringFromBytes(data, enc) : data);
                    s.emit('end'); s.emit('close');
                } catch (e) { s.emit('error', e); }
            }, 0);
            return s;
        };
        fs.createWriteStream = function (p, options) {
            var s = new EventEmitter(), parts = [], o = optionsOf(options);
            var appendMode = o.flags === 'a' || o.flags === 'a+';
            s.write = function (chunk, enc, cb) { parts.push(toBuffer(chunk, typeof enc === 'string' ? enc : o.encoding)); if (typeof enc === 'function') enc(); else if (cb) cb(); return true; };
            s.end = function (chunk, enc, cb) {
                if (typeof chunk === 'function') { cb = chunk; chunk = null; }
                if (chunk) s.write(chunk, enc);
                try {
                    var all = Buffer.concat(parts);
                    if (appendMode) fs.appendFileSync(p, all); else fs.writeFileSync(p, all);
                    setTimeout(function () { s.emit('finish'); s.emit('close'); if (typeof cb === 'function') cb(); }, 0);
                } catch (e) { setTimeout(function () { s.emit('error', e); }, 0); }
                return s;
            };
            // 10.2.6: Node's WriteStream.close() finishes the stream (writes what was written so far); FastCutIns writes
            // each sprite sheet picture chunk by chunk and then calls close(), not end(), so its pictures never reached
            // the disk. destroy() still throws the pending data away, as in Node.
            var ended = false, endOriginal = s.end;
            s.end = function (chunk, enc, cb) { if (ended) { if (typeof chunk === 'function') chunk(); else if (typeof cb === 'function') cb(); return s; } ended = true; return endOriginal(chunk, enc, cb); };
            s.close = function (cb) { if (!ended) s.end(typeof cb === 'function' ? cb : undefined); else if (typeof cb === 'function') setTimeout(cb, 0); return s; };
            s.destroy = function () { ended = true; return s; };
            s.writable = true;
            setTimeout(function () { s.emit('open'); s.emit('ready'); }, 0);
            return s;
        };
        function promised(name) {
            return function () {
                var args = arguments;
                return new Promise(function (resolve, reject) {
                    setTimeout(function () {
                        try { resolve(fs[name + 'Sync'].apply(null, args)); } catch (e) { reject(e); }
                    }, 0);
                });
            };
        }
        fs.promises = {};
        ['readFile', 'writeFile', 'appendFile', 'copyFile', 'cp', 'unlink', 'mkdir', 'mkdtemp', 'readdir', 'stat', 'lstat',
            'rename', 'rmdir', 'rm', 'access', 'realpath', 'truncate', 'utimes', 'chmod', 'chown', 'symlink', 'readlink'].forEach(function (name) {
            fs.promises[name] = promised(name);
        });
        fs.promises.constants = fs.constants;
        fs.promises.open = function (p, flags) {
            return promised('open')(p, flags).then(function (fd) {
                return {
                    fd: fd,
                    readFile: function (o) { return Promise.resolve(fs.readFileSync(fd, o)); },
                    writeFile: function (d, o) { fs.writeFileSync(fd, d, o); return Promise.resolve(); },
                    read: function (b, off, len, pos) { var n = fs.readSync(fd, b, off, len, pos); return Promise.resolve({ bytesRead: n, buffer: b }); },
                    write: function (b, off, len, pos) { var n = fs.writeSync(fd, b, off, len, pos); return Promise.resolve({ bytesWritten: n, buffer: b }); },
                    stat: function () { return Promise.resolve(fs.fstatSync(fd)); },
                    truncate: function (len) { fs.ftruncateSync(fd, len); return Promise.resolve(); },
                    sync: function () { fs.fsyncSync(fd); return Promise.resolve(); },
                    close: function () { fs.closeSync(fd); return Promise.resolve(); }
                };
            });
        };

        // MARK: small built-in modules
        var util = {
            format: function (f) {
                var args = Array.prototype.slice.call(arguments, 1);
                if (typeof f !== 'string') return [f].concat(args).map(function (a) { return util.inspect(a); }).join(' ');
                var out = f.replace(/%[sdifjoO%]/g, function (m) {
                    if (m === '%%') return '%';
                    if (!args.length) return m;
                    var a = args.shift();
                    if (m === '%d' || m === '%i') return String(m === '%i' ? parseInt(a, 10) : Number(a));
                    if (m === '%f') return String(parseFloat(a));
                    if (m === '%j') { try { return JSON.stringify(a); } catch (e) { return '[Circular]'; } }
                    if (m === '%o' || m === '%O') return util.inspect(a);
                    return String(a);
                });
                return args.length ? out + ' ' + args.map(function (a) { return typeof a === 'string' ? a : util.inspect(a); }).join(' ') : out;
            },
            inspect: function (v) {
                if (typeof v === 'string') return "'" + v + "'";
                if (typeof v === 'function') return '[Function: ' + (v.name || 'anonymous') + ']';
                try { return JSON.stringify(v); } catch (e) { return String(v); }
            },
            inherits: function (ctor, superCtor) {
                ctor.super_ = superCtor;
                Object.setPrototypeOf(ctor.prototype, superCtor.prototype);
            },
            promisify: function (fn) {
                return function () {
                    var args = Array.prototype.slice.call(arguments), self = this;
                    return new Promise(function (resolve, reject) {
                        args.push(function (error, value) { if (error) reject(error); else resolve(value); });
                        fn.apply(self, args);
                    });
                };
            },
            callbackify: function (fn) {
                return function () {
                    var args = Array.prototype.slice.call(arguments), cb = args.pop();
                    fn.apply(this, args).then(function (v) { cb(null, v); }, function (e) { cb(e); });
                };
            },
            deprecate: function (fn) { return fn; },
            debuglog: function () { return noop; },
            isDeepStrictEqual: function (a, b) { return JSON.stringify(a) === JSON.stringify(b); },
            isArray: Array.isArray,
            isBuffer: Buffer.isBuffer,
            isString: function (v) { return typeof v === 'string'; },
            isNumber: function (v) { return typeof v === 'number'; },
            isFunction: function (v) { return typeof v === 'function'; },
            isObject: function (v) { return v !== null && typeof v === 'object'; },
            isUndefined: function (v) { return v === undefined; },
            isNullOrUndefined: function (v) { return v === null || v === undefined; },
            TextEncoder: TextEncoder,
            TextDecoder: TextDecoder,
            types: {
                isPromise: function (v) { return v instanceof Promise; },
                isDate: function (v) { return v instanceof Date; },
                isRegExp: function (v) { return v instanceof RegExp; },
                isUint8Array: function (v) { return v instanceof Uint8Array; }
            }
        };
        util.promisify.custom = Symbol.for('nodejs.util.promisify.custom');
        util.inspect.custom = Symbol.for('nodejs.util.inspect.custom');

        // crypto: random bytes and the hashes save code uses (md5, sha1, sha256); ciphers are stand-ins.
        function md5(bytes) {
            var K = [], S = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21];
            for (var i = 0; i < 64; i++) K[i] = Math.floor(Math.abs(Math.sin(i + 1)) * 4294967296) >>> 0;
            var n = bytes.length, words = new Uint32Array(((n + 8) >>> 6 << 4) + 16);
            for (i = 0; i < n; i++) words[i >> 2] |= bytes[i] << ((i % 4) * 8);
            words[n >> 2] |= 0x80 << ((n % 4) * 8);
            words[words.length - 2] = (n * 8) >>> 0;
            words[words.length - 1] = Math.floor(n / 536870912) >>> 0;
            var a0 = 0x67452301, b0 = 0xefcdab89, c0 = 0x98badcfe, d0 = 0x10325476;
            for (var off = 0; off < words.length; off += 16) {
                var A = a0, B = b0, C = c0, D = d0;
                for (var j = 0; j < 64; j++) {
                    var F, g;
                    if (j < 16) { F = (B & C) | (~B & D); g = j; }
                    else if (j < 32) { F = (D & B) | (~D & C); g = (5 * j + 1) % 16; }
                    else if (j < 48) { F = B ^ C ^ D; g = (3 * j + 5) % 16; }
                    else { F = C ^ (B | ~D); g = (7 * j) % 16; }
                    var tmp = D; D = C; C = B;
                    var sum = (A + F + K[j] + words[off + g]) >>> 0;
                    var s = S[(j >> 4) * 4 + (j % 4)];
                    B = (B + ((sum << s) | (sum >>> (32 - s)))) >>> 0;
                    A = tmp;
                }
                a0 = (a0 + A) >>> 0; b0 = (b0 + B) >>> 0; c0 = (c0 + C) >>> 0; d0 = (d0 + D) >>> 0;
            }
            var out = new Buffer(16);
            [a0, b0, c0, d0].forEach(function (w, k) { for (var b = 0; b < 4; b++) out[k * 4 + b] = (w >>> (8 * b)) & 0xff; });
            return out;
        }
        function shaBlocks(bytes) {
            var n = bytes.length, total = ((n + 9 + 63) >> 6) << 6;
            var padded = new Uint8Array(total);
            padded.set(bytes);
            padded[n] = 0x80;
            var bits = n * 8;
            for (var i = 0; i < 4; i++) padded[total - 1 - i] = (bits >>> (8 * i)) & 0xff;
            padded[total - 5] = Math.floor(n / 536870912) & 0xff;
            return padded;
        }
        function sha1(bytes) {
            var p = shaBlocks(bytes), h = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0], w = new Uint32Array(80);
            for (var off = 0; off < p.length; off += 64) {
                for (var i = 0; i < 16; i++) w[i] = (p[off + i * 4] << 24) | (p[off + i * 4 + 1] << 16) | (p[off + i * 4 + 2] << 8) | p[off + i * 4 + 3];
                for (i = 16; i < 80; i++) { var x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]; w[i] = (x << 1) | (x >>> 31); }
                var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
                for (i = 0; i < 80; i++) {
                    var f, k;
                    if (i < 20) { f = (b & c) | (~b & d); k = 0x5a827999; }
                    else if (i < 40) { f = b ^ c ^ d; k = 0x6ed9eba1; }
                    else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8f1bbcdc; }
                    else { f = b ^ c ^ d; k = 0xca62c1d6; }
                    var t = (((a << 5) | (a >>> 27)) + f + e + k + w[i]) >>> 0;
                    e = d; d = c; c = (b << 30) | (b >>> 2); b = a; a = t;
                }
                h[0] = (h[0] + a) >>> 0; h[1] = (h[1] + b) >>> 0; h[2] = (h[2] + c) >>> 0; h[3] = (h[3] + d) >>> 0; h[4] = (h[4] + e) >>> 0;
            }
            var out = new Buffer(20);
            h.forEach(function (v, j) { for (var q = 0; q < 4; q++) out[j * 4 + q] = (v >>> (24 - 8 * q)) & 0xff; });
            return out;
        }
        var SHA256_K = [0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
            0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
            0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb,
            0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f,
            0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2];
        function sha256(bytes) {
            var p = shaBlocks(bytes), w = new Uint32Array(64);
            var h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
            function rotr(x, n) { return (x >>> n) | (x << (32 - n)); }
            for (var off = 0; off < p.length; off += 64) {
                for (var i = 0; i < 16; i++) w[i] = (p[off + i * 4] << 24) | (p[off + i * 4 + 1] << 16) | (p[off + i * 4 + 2] << 8) | p[off + i * 4 + 3];
                for (i = 16; i < 64; i++) {
                    var s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
                    var s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
                    w[i] = (w[i - 16] + s0 + w[i - 7] + s1) >>> 0;
                }
                var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
                for (i = 0; i < 64; i++) {
                    var S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
                    var t1 = (hh + S1 + ((e & f) ^ (~e & g)) + SHA256_K[i] + w[i]) >>> 0;
                    var S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
                    var t2 = (S0 + ((a & b) ^ (a & c) ^ (b & c))) >>> 0;
                    hh = g; g = f; f = e; e = (d + t1) >>> 0; d = c; c = b; b = a; a = (t1 + t2) >>> 0;
                }
                h = [h[0] + a, h[1] + b, h[2] + c, h[3] + d, h[4] + e, h[5] + f, h[6] + g, h[7] + hh].map(function (v) { return v >>> 0; });
            }
            var out = new Buffer(32);
            h.forEach(function (v, j) { for (var q = 0; q < 4; q++) out[j * 4 + q] = (v >>> (24 - 8 * q)) & 0xff; });
            return out;
        }
        var hashes = { md5: md5, sha1: sha1, sha256: sha256 };
        var crypto = withQuiet({
            randomBytes: function (n, cb) {
                var b = new Buffer(n);
                for (var i = 0; i < n; i += 65536) window.crypto.getRandomValues(b.subarray(i, Math.min(n, i + 65536)));
                if (typeof cb === 'function') { setTimeout(function () { cb(null, b); }, 0); return undefined; }
                return b;
            },
            randomUUID: function () {
                var b = crypto.randomBytes(16);
                b[6] = (b[6] & 0x0f) | 0x40; b[8] = (b[8] & 0x3f) | 0x80;
                var h = b.toString('hex');
                return h.slice(0, 8) + '-' + h.slice(8, 12) + '-' + h.slice(12, 16) + '-' + h.slice(16, 20) + '-' + h.slice(20);
            },
            randomInt: function (min, max) { if (max === undefined) { max = min; min = 0; } return min + Math.floor(Math.random() * (max - min)); },
            getHashes: function () { return Object.keys(hashes); },
            createHash: function (name) {
                var fn = hashes[String(name).toLowerCase().replace('-', '')];
                if (!fn) { tell('game asked crypto for a ' + name + ' hash'); fn = sha256; }
                var parts = [];
                var h = {
                    update: function (data, encoding) { parts.push(toBuffer(data, encoding)); return h; },
                    digest: function (encoding) { var d = fn(Buffer.concat(parts)); return encoding ? d.toString(encoding) : d; },
                    copy: function () { var c = crypto.createHash(name); parts.forEach(function (p) { c.update(p); }); return c; }
                };
                return h;
            },
            webcrypto: window.crypto,
            getRandomValues: function (a) { return window.crypto.getRandomValues(a); }
        }, 'crypto');

        function StringDecoder(encoding) { this.encoding = encodingOf(encoding); this._rest = new Uint8Array(0); }
        StringDecoder.prototype.write = function (bytes) {
            if (typeof bytes === 'string') return bytes;
            if (this.encoding !== 'utf8') return stringFromBytes(bytes, this.encoding);
            var all = new Uint8Array(this._rest.length + bytes.length);
            all.set(this._rest); all.set(bytes, this._rest.length);
            var cut = all.length;
            for (var i = Math.max(0, all.length - 3); i < all.length; i++) {
                var c = all[i];
                var need = c >= 0xf0 ? 4 : c >= 0xe0 ? 3 : c >= 0xc0 ? 2 : 0;
                if (need && i + need > all.length) { cut = i; break; }
            }
            this._rest = all.slice(cut);
            return utf8Decoder.decode(all.subarray(0, cut));
        };
        StringDecoder.prototype.end = function (bytes) { var s = bytes ? this.write(bytes) : ''; var r = this._rest; this._rest = new Uint8Array(0); return s + (r.length ? utf8Decoder.decode(r) : ''); };

        function AssertionError(message) { var e = new Error(message || 'Assertion failed'); e.name = 'AssertionError'; e.code = 'ERR_ASSERTION'; return e; }
        function assert(value, message) { if (!value) throw AssertionError(message); }
        assert.ok = assert;
        assert.equal = function (a, b, m) { if (a != b) throw AssertionError(m || a + ' == ' + b); }; // eslint-disable-line eqeqeq
        assert.notEqual = function (a, b, m) { if (a == b) throw AssertionError(m || a + ' != ' + b); }; // eslint-disable-line eqeqeq
        assert.strictEqual = function (a, b, m) { if (a !== b) throw AssertionError(m || a + ' === ' + b); };
        assert.notStrictEqual = function (a, b, m) { if (a === b) throw AssertionError(m || a + ' !== ' + b); };
        assert.deepEqual = assert.deepStrictEqual = function (a, b, m) { if (JSON.stringify(a) !== JSON.stringify(b)) throw AssertionError(m || 'not deep equal'); };
        assert.throws = function (fn, m) { try { fn(); } catch (e) { return; } throw AssertionError(typeof m === 'string' ? m : 'did not throw'); };
        assert.doesNotThrow = function (fn) { fn(); };
        assert.fail = function (m) { throw AssertionError(m); };
        assert.AssertionError = AssertionError;
        assert.strict = assert;

        var urlModule = {
            URL: URL,
            URLSearchParams: URLSearchParams,
            parse: function (s, parseQuery) {
                var u;
                try { u = new URL(s); } catch (e) { u = new URL(s, 'file:///'); }
                var query = u.search ? u.search.slice(1) : null;
                return { protocol: u.protocol, slashes: true, auth: null, host: u.host, port: u.port || null, hostname: u.hostname,
                    hash: u.hash || null, search: u.search || null, query: parseQuery ? querystring.parse(query || '') : query,
                    pathname: u.pathname, path: u.pathname + u.search, href: u.href };
            },
            format: function (o) { return typeof o === 'string' ? o : o.href || ((o.protocol ? o.protocol + '//' : '') + (o.host || o.hostname || '') + (o.pathname || '') + (o.search || '')); },
            resolve: function (from, to) { return new URL(to, new URL(from, 'file:///')).href; },
            fileURLToPath: function (u) { return decodeURIComponent(new URL(String(u)).pathname); },
            pathToFileURL: function (p) { return new URL('file://' + encodeURI(path.resolve(p))); }
        };
        var querystring = {
            parse: function (s, sep, eq) {
                var out = {};
                String(s || '').split(sep || '&').forEach(function (pair) {
                    if (!pair) return;
                    var i = pair.indexOf(eq || '='), k = i < 0 ? pair : pair.slice(0, i), v = i < 0 ? '' : pair.slice(i + 1);
                    k = decodeURIComponent(k.replace(/\+/g, ' ')); v = decodeURIComponent(v.replace(/\+/g, ' '));
                    if (k in out) out[k] = [].concat(out[k], v); else out[k] = v;
                });
                return out;
            },
            stringify: function (o, sep, eq) {
                return Object.keys(o || {}).map(function (k) {
                    return [].concat(o[k]).map(function (v) { return encodeURIComponent(k) + (eq || '=') + encodeURIComponent(v); }).join(sep || '&');
                }).join(sep || '&');
            },
            escape: encodeURIComponent,
            unescape: decodeURIComponent
        };
        querystring.decode = querystring.parse;
        querystring.encode = querystring.stringify;

        var os = withQuiet({
            platform: function () { return 'linux'; },
            type: function () { return 'Linux'; },
            release: function () { return '6.0.0'; },
            version: function () { return 'NexPlay'; },
            arch: function () { return 'x64'; },
            machine: function () { return 'x86_64'; },
            endianness: function () { return 'LE'; },
            hostname: function () { return 'nexplay'; },
            homedir: function () { return '/'; },
            tmpdir: function () { return '/'; },
            userInfo: function () { return { username: 'Player', uid: 0, gid: 0, shell: null, homedir: '/' }; },
            cpus: function () {
                var n = navigator.hardwareConcurrency || 4, out = [];
                for (var i = 0; i < n; i++) out.push({ model: 'Apple', speed: 3000, times: { user: 0, nice: 0, sys: 0, idle: 0, irq: 0 } });
                return out;
            },
            availableParallelism: function () { return navigator.hardwareConcurrency || 4; },
            totalmem: function () { return 8 * 1024 * 1024 * 1024; },
            freemem: function () { return 4 * 1024 * 1024 * 1024; },
            uptime: function () { return proc.uptime(); },
            loadavg: function () { return [0, 0, 0]; },
            networkInterfaces: function () { return {}; },
            EOL: '\n',
            devNull: '/dev/null',
            constants: { signals: {}, errno: {} }
        }, 'os');

        var timers = { setTimeout: setTimeout, clearTimeout: clearTimeout, setInterval: setInterval, clearInterval: clearInterval,
            setImmediate: function (fn) { var a = Array.prototype.slice.call(arguments, 1); return setTimeout(function () { fn.apply(null, a); }, 0); },
            clearImmediate: clearTimeout };
        timers.promises = { setTimeout: function (ms, v) { return new Promise(function (r) { setTimeout(function () { r(v); }, ms); }); } };

        // MARK: NW.js API (kept from 8.18: menu bar into the Game Panel, quiet stand-ins for the rest)
        var menuItems = {}, nextItem = 1, menuBar = null;
        function NwMenuItem(options) {
            options = options || {};
            for (var k in options) this[k] = options[k];
            this.type = options.type || 'normal';
            this.label = options.label || '';
            this.enabled = options.enabled !== false;
            this.checked = !!options.checked;
            this.__id = nextItem++;
            menuItems[this.__id] = this;
        }
        NwMenuItem.prototype.on = function (name, fn) { if (name === 'click' && typeof fn === 'function') this.click = fn; return this; };
        NwMenuItem.prototype.removeAllListeners = noop;
        function NwMenu(options) { this.type = (options && options.type) || 'contextmenu'; this.items = []; }
        NwMenu.prototype.append = function (item) { this.items.push(item); };
        NwMenu.prototype.insert = function (item, i) { this.items.splice(i, 0, item); };
        NwMenu.prototype.remove = function (item) { var i = this.items.indexOf(item); if (i >= 0) this.items.splice(i, 1); };
        NwMenu.prototype.removeAt = function (i) { this.items.splice(i, 1); };
        NwMenu.prototype.popup = noop;
        NwMenu.prototype.createMacBuiltin = noop;
        function describe(menu, depth) {
            if (!menu || !menu.items || depth > 4) return [];
            return menu.items.map(function (item) {
                return { id: item.__id || 0, label: String(item.label || ''), type: String(item.type || 'normal'),
                    enabled: item.enabled !== false, checked: !!item.checked, key: String(item.key || ''),
                    children: item.submenu ? describe(item.submenu, depth + 1) : [] };
            });
        }
        window.__nexMenuJSON = function () { return JSON.stringify(menuBar ? describe(menuBar, 0) : []); };
        window.__nexMenuClick = function (id) {
            var item = menuItems[id];
            if (!item) return 'That menu item is gone.';
            if (item.enabled === false) return 'That menu item is turned off.';
            if (item.type === 'checkbox') item.checked = !item.checked;
            try { if (typeof item.click === 'function') item.click.call(item); } catch (e) { return String((e && e.message) || e); }
            return 'ok';
        };
        var windowEvents = new EventEmitter();
        var nwWindow = withQuiet({
            x: 0, y: 0, width: window.innerWidth, height: window.innerHeight, title: document.title, menu: null,
            isFullscreen: true, isKioskMode: false, isTransparent: false, isAlwaysOnTop: false, zoomLevel: 0, window: window,
            cWindow: { id: 1, tabs: [] }, appWindow: {},
            on: function (name, fn) { windowEvents.on(name, fn); return nwWindow; },
            once: function (name, fn) { windowEvents.once(name, fn); return nwWindow; },
            emit: function () { windowEvents.emit.apply(windowEvents, arguments); return nwWindow; },
            removeListener: function (name, fn) { windowEvents.removeListener(name, fn); return nwWindow; },
            removeAllListeners: function (name) { windowEvents.removeAllListeners(name); return nwWindow; },
            show: noop, hide: noop, focus: noop, blur: noop,
            maximize: noop, minimize: noop, restore: noop, resizeTo: noop, resizeBy: noop, moveTo: noop, moveBy: noop, setPosition: noop,
            enterFullscreen: noop, leaveFullscreen: noop, toggleFullscreen: noop, enterKioskMode: noop,
            leaveKioskMode: noop, toggleKioskMode: noop, setAlwaysOnTop: noop, setResizable: noop, setShowInTaskbar: noop,
            setMinimumSize: noop, setMaximumSize: noop, requestAttention: noop, setProgressBar: noop, setBadgeLabel: noop,
            setVisibleOnAllWorkspaces: noop, setShadow: noop, capturePage: noop,
            showDevTools: noop, closeDevTools: noop, isDevToolsOpen: function () { return false; },
            reload: function () { location.reload(); }, reloadIgnoringCache: function () { location.reload(); }, reloadDev: function () { location.reload(); },
            close: function (force) {
                // NW.js: close() without force fires the window's 'close' event and the game decides; with force it quits.
                if (!force && windowEvents.listenerCount('close')) { windowEvents.emit('close'); return; }
                exit();
            }
        }, 'nw.Window', function (key, value) {
            if (key === 'menu') {
                menuBar = value && value.items ? value : null;
                if (menuBar) {
                    try { window.webkit.messageHandlers.nexLog.postMessage('nw: the game made a menu bar (' + menuBar.items.length + ' menus); it is in the Game Panel > Tools > Game Menu Bar'); } catch (e) {}
                }
            }
        });
        // nw.App.manifest is the game's own package.json (games read their name and window size from it).
        var manifest = {};
        // Only on the game's own page (not on a blank page a frame starts with).
        if (/^(nexplay|https?):$/.test(location.protocol)) {
            try { manifest = JSON.parse(stringFromBytes(readBytes('/package.json'), 'utf8')) || {}; } catch (e) { manifest = {}; }
        }
        var nwApp = withQuiet({ argv: [], fullArgv: [], filteredArgv: [], manifest: manifest, dataPath: '/', startPath: '/',
            quit: exit, closeAllWindows: exit, crashBrowser: noop, crashRenderer: noop,
            clearCache: noop, clearAppCache: noop, registerGlobalHotKey: noop, unregisterGlobalHotKey: noop,
            getProxyForURL: function () { return 'DIRECT'; }, setProxyConfig: noop, on: noop, once: noop, removeListener: noop }, 'nw.App');
        var clipboardText = '';
        var nwClipboard = { get: function () { return clipboardText; }, set: function (t) { clipboardText = String(t || ''); }, clear: function () { clipboardText = ''; },
            readAvailableTypes: function () { return ['text']; } };
        var nwGui = withQuiet({
            App: nwApp,
            Window: withQuiet({ get: function () { return nwWindow; }, open: function (u, o, cb) { if (typeof cb === 'function') setTimeout(function () { cb(nwWindow); }, 0); return nwWindow; },
                getAll: function (cb) { if (typeof cb === 'function') cb([nwWindow]); } }, 'nw.Window'),
            Menu: NwMenu,
            MenuItem: NwMenuItem,
            Shell: { openExternal: function (u) { tell('game opened a link ' + String(u).slice(0, 60)); }, openItem: noop, showItemInFolder: noop },
            Clipboard: { get: function () { return nwClipboard; } },
            Screen: withQuiet({ Init: noop, screens: [{ id: 1, bounds: { x: 0, y: 0, width: screen.width, height: screen.height },
                work_area: { x: 0, y: 0, width: screen.width, height: screen.height }, scaleFactor: window.devicePixelRatio || 1 }],
                on: noop, chooseDesktopMedia: noop }, 'nw.Screen'),
            Shortcut: function (options) { this.key = options && options.key; this.active = noop; this.failed = noop; this.on = noop; },
            Tray: function () { this.remove = noop; this.on = noop; },
            process: proc,
            require: null
        }, 'nw');

        // 8.17.3: Greenworks (Steamworks for NW.js). Games that check it at startup show "please restart Steam" and
        // stop when it is missing. This stub says Steam is running, takes achievement calls and answers every other
        // function with a no-op. Nothing is sent to Steam.
        function gwDone(a) {
            var cb = a[a.length - 1];
            if (typeof cb === 'function') setTimeout(function () { cb(false); }, 0);
        }
        var greenworksBase = {
            init: function () { return true; },
            initAPI: function () { return true; },
            isSteamRunning: function () { return true; },
            isSteamInitialized: function () { return true; },
            getAppId: function () { return 480; },
            getCurrentGameLanguage: function () { return 'english'; },
            getCurrentUILanguage: function () { return 'english'; },
            getSteamId: function () {
                return { flags: {}, type: 1, accountId: 1, steamId: '76561197960265729', staticAccountId: '1', isValid: 1, level: 1, screenName: 'NexPlay' };
            },
            isDLCInstalled: function () { return true; },
            isGameOverlayEnabled: function () { return false; },
            getAchievementNames: function () { return []; },
            getNumberOfAchievements: function () { return 0; },
            activateAchievement: function (name, ok) { if (typeof ok === 'function') setTimeout(ok, 0); },
            clearAchievement: function (name, ok) { if (typeof ok === 'function') setTimeout(ok, 0); },
            getAchievement: function (name, ok) { if (typeof ok === 'function') setTimeout(function () { ok(false); }, 0); },
            getNumberOfPlayers: function (ok) { if (typeof ok === 'function') setTimeout(function () { ok(1); }, 0); },
            on: noop,
            removeListener: noop
        };
        var greenworks = new Proxy(greenworksBase, {
            get: function (target, key) {
                if (key in target) return target[key];
                if (typeof key === 'symbol' || key === 'then') return undefined;
                return function () { gwDone(arguments); };
            }
        });

        // MARK: require (Node's CommonJS loader over the game folder)
        // Built-in modules NexPlay has a real version of; the rest of Node's core modules are quiet stand-ins (a
        // game that only touches them at start keeps running; first use is in the game log).
        var core = {
            fs: fs, 'fs/promises': fs.promises, path: path, 'path/posix': path, 'path/win32': path, os: os,
            events: EventEmitter, util: util, buffer: { Buffer: Buffer, constants: { MAX_LENGTH: 2147483647 }, kMaxLength: 2147483647 },
            crypto: crypto, url: urlModule, querystring: querystring, string_decoder: { StringDecoder: StringDecoder },
            assert: assert, 'assert/strict': assert, timers: timers, 'timers/promises': timers.promises,
            process: proc, perf_hooks: { performance: window.performance }, 'nw.gui': nwGui
        };
        var standIns = ['child_process', 'zlib', 'http', 'https', 'http2', 'net', 'dgram', 'dns', 'tls', 'cluster', 'worker_threads',
            'stream', 'stream/promises', 'readline', 'vm', 'v8', 'module', 'repl', 'tty', 'constants', 'punycode', 'domain',
            'async_hooks', 'inspector', 'trace_events', 'wasi', 'diagnostics_channel', 'electron', 'original-fs'];
        function standIn(name) {
            tell("game loaded Node's " + name + ' module');
            if (name === 'stream') {
                // Stream classes are extended by game code: give real classes that do nothing.
                var stream = function Stream() { EventEmitter.call(this); };
                util.inherits(stream, EventEmitter);
                ['Readable', 'Writable', 'Duplex', 'Transform', 'PassThrough'].forEach(function (k) {
                    var C = function () { EventEmitter.call(this); };
                    util.inherits(C, EventEmitter);
                    C.prototype.pipe = function (d) { return d; };
                    C.prototype.write = function () { return true; };
                    C.prototype.end = noop; C.prototype.push = function () { return true; }; C.prototype.read = function () { return null; };
                    C.prototype.destroy = noop; C.prototype.resume = function () { return this; }; C.prototype.pause = function () { return this; };
                    stream[k] = C;
                });
                stream.Stream = stream;
                stream.pipeline = function () { var cb = arguments[arguments.length - 1]; if (typeof cb === 'function') setTimeout(cb, 0); };
                stream.finished = stream.pipeline;
                return stream;
            }
            return quiet(name);
        }
        var moduleCache = {};
        function moduleNotFound(name) {
            var error = new Error("Cannot find module '" + name + "'");
            error.code = 'MODULE_NOT_FOUND';
            return error;
        }
        function isFile(p) { var s = stat(p, { throwIfNoEntry: false }); return !!(s && s.isFile()); }
        function isDirectory(p) { var s = stat(p, { throwIfNoEntry: false }); return !!(s && s.isDirectory()); }
        function asFileOrFolder(p) {
            if (isFile(p)) return p;
            var exts = ['.js', '.json', '.node', '.mjs', '.cjs'];
            for (var i = 0; i < exts.length; i++) if (isFile(p + exts[i])) return p + exts[i];
            if (isDirectory(p)) {
                var pkg = p + '/package.json';
                if (isFile(pkg)) {
                    try {
                        var main = JSON.parse(stringFromBytes(readBytes(pkg), 'utf8')).main;
                        if (main) { var m = asFileOrFolder(path.join(p, main)); if (m) return m; }
                    } catch (e) {}
                }
                for (i = 0; i < 3; i++) if (isFile(p + '/index' + exts[i])) return p + '/index' + exts[i];
            }
            return null;
        }
        function resolveModule(name, fromDir) {
            var id = String(name).replace(/^node:/, '');
            if (core[id] || standIns.indexOf(id) >= 0) return id;
            var v = toVirtual(id);
            if (v.charAt(0) === '/' || v.slice(0, 2) === './' || v.slice(0, 3) === '../' || v === '.' || v === '..') {
                var found = asFileOrFolder(path.resolve(fromDir, v));
                // NW.js pages also find modules next to package.json (the app folder).
                if (!found && fromDir !== '/') found = asFileOrFolder(path.resolve('/', v));
                return found;
            }
            // A package: node_modules folders from here up to the game folder.
            var dir = fromDir;
            for (var i = 0; i < 32; i++) {
                var hit = asFileOrFolder(path.join(dir, 'node_modules', v));
                if (hit) return hit;
                if (dir === '/') break;
                dir = path.dirname(dir);
            }
            return null;
        }
        function loadModule(file, parent) {
            if (core[file]) return core[file];
            if (standIns.indexOf(file) >= 0) { core[file] = standIn(file); return core[file]; }
            var cached = moduleCache[file];
            if (cached) return cached.exports;
            var module = { id: file, filename: file, path: path.dirname(file), loaded: false, children: [], parent: parent || null, exports: {},
                paths: [], require: null };
            moduleCache[file] = module;
            if (parent && parent.children) parent.children.push(module);
            var ext = path.extname(file).toLowerCase();
            try {
                if (ext === '.json') {
                    module.exports = JSON.parse(stringFromBytes(readBytes(file), 'utf8'));
                } else if (ext === '.node') {
                    // Native add-ons can't run in a web page; Steam ones get the Greenworks stand-in.
                    tell('game loaded the native add-on ' + path.basename(file));
                    module.exports = /greenworks|steam/i.test(file) ? greenworks : quiet(path.basename(file));
                } else {
                    var source = stringFromBytes(readBytes(file), 'utf8').replace(/^#!.*/, '');
                    var localRequire = makeRequire(path.dirname(file), module);
                    module.require = localRequire;
                    var wrapper = new Function('exports', 'require', 'module', '__filename', '__dirname',
                        source + '\n//# sourceURL=' + origin + base + file.split('/').map(encodeURIComponent).join('/'));
                    wrapper.call(module.exports, module.exports, localRequire, module, file, path.dirname(file));
                }
            } catch (error) {
                delete moduleCache[file];
                throw error;
            }
            module.loaded = true;
            return module.exports;
        }
        function makeRequire(fromDir, parent) {
            var req = function (name) {
                var id = String(name).replace(/^node:/, '');
                // Steam for NW.js: always the stand-in (its .js loads a native add-on).
                if (/(^|\/)greenworks(\.js|\.node)?$/i.test(id) || /(^|\/)steamworks(\.js)?$/i.test(id)) return greenworks;
                if (id === 'nw.gui') return nwGui;
                var file = resolveModule(id, fromDir);
                if (!file && /\.node$/i.test(id)) {
                    // A native add-on that isn't there (or can't run anyway): a stand-in, as for ones that are.
                    tell('game asked for the native add-on ' + path.basename(id));
                    return /steam/i.test(id) ? greenworks : quiet(path.basename(id));
                }
                if (!file) throw moduleNotFound(name);
                return loadModule(file, parent);
            };
            req.resolve = function (name) {
                var file = resolveModule(name, fromDir);
                if (!file) throw moduleNotFound(name);
                return file;
            };
            req.resolve.paths = function () { return [path.join(fromDir, 'node_modules')]; };
            req.cache = moduleCache;
            req.main = proc.mainModule;
            req.extensions = { '.js': noop, '.json': noop, '.node': noop };
            return req;
        }
        // The page's require resolves relative paths from the page's folder first, then the app folder.
        var pageRequire = makeRequire(path.dirname(proc.mainModule.filename), proc.mainModule);
        nwGui.require = pageRequire;
        proc.mainModule.require = pageRequire;
        // 10.1.9: in NW.js the page's own require has no main module (only modules loaded through it do). Plugins
        // such as Text2Frame end with "typeof require.main !== 'undefined' && require.main === module", which then
        // read the missing global `module`, threw, and MZ's main.js refused to start the game (black screen).
        pageRequire.main = undefined;

        // 9.4.0: TyranoScript v6 (TyranoStudio's PC export) takes "require exists" as "running on a PC" and then
        // reads and writes files through TyranoStudio's desktop bridge, window.studio_api. Without it the game
        // stopped on a black screen at "window.studio_api.ipcRenderer". This bridge answers with NexPlay's own fs.
        if (!window.studio_api) {
            var studioIpc = new EventEmitter();
            studioIpc.sendSync = function (name) {
                if (name === 'getAppPath' || name === 'getPath' || name === 'getUserDataPath') return '/';
                if (name === 'getProcess') return proc;
                if (name === 'getVersion') return String(manifest.version || '1.0.0');
                tell('game asked TyranoStudio for ' + name);
                return null;
            };
            studioIpc.send = function (name) { if (name === 'quit' || name === 'close') exit(); };
            studioIpc.invoke = function (name) { return Promise.resolve(studioIpc.sendSync(name)); };
            window.studio_api = withQuiet({ fs: fs, path: path, ipcRenderer: studioIpc, process: proc, os: os }, 'studio_api');
        }
        window.nw = nwGui;
        window.require = pageRequire;
        window.process = proc;
        window.Buffer = Buffer;
        window.global = window;
        if (typeof window.setImmediate !== 'function') { window.setImmediate = timers.setImmediate; window.clearImmediate = timers.clearImmediate; }
        window.chrome = Object.assign(window.chrome || {}, { runtime: { reload: function () { location.reload(); } } });
        window.close = exit;
    })();
    """#

    /// `entryFolder` is the folder of the entry page relative to the game folder ("" or "www").
    /// 9.1.3: `appFolder` is the NW.js app folder (where package.json is; NW.js's working folder), "/" in the shim.
    /// It is the entry folder or one above it; relative fs paths ("lng.txt") resolve there, as in NW.js.
    static func nwShim(entryFolder: String, appFolder: String? = nil, pageName: String = "index.html") -> String {
        var app = appFolder ?? entryFolder
        if !(entryFolder == app || app.isEmpty || entryFolder.hasPrefix(app + "/")) { app = entryFolder }
        let base = app.isEmpty ? "" : "/" + app
        let inside = entryFolder == app ? "" : String(entryFolder.dropFirst(app.isEmpty ? 0 : app.count + 1))
        let main = "/" + (inside.isEmpty ? "" : inside + "/") + pageName
        return "window.__nexBase = \(jsString(base));\nwindow.__nexMain = \(jsString(main));\n" + nwShimBody
    }
}

/// Receives the frame rate the stats script reports.
final class StatsReceiver: NSObject, WKScriptMessageHandler {
    var onFPS: ((Int) -> Void)?
    /// 8.3.2: the longest frame of the last second, in ms.
    var onWorstFrame: ((Double) -> Void)?
    /// 10.3.0: everything the page measured in the last second.
    var onStats: ((HUDPageStats) -> Void)?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let dictionary = message.body as? [String: Any] {
            let stats = HUDPageStats(dictionary: dictionary)
            if let fps = stats.fps { onFPS?(fps) }
            if let worst = stats.worstMs { onWorstFrame?(worst) }
            onStats?(stats)
        } else if let number = message.body as? NSNumber {
            onFPS?(number.intValue)
        } else if let list = message.body as? [NSNumber], let first = list.first {
            onFPS?(first.intValue)
            if list.count > 1 { onWorstFrame?(list[1].doubleValue) }
        }
    }
}

/// Receives simple messages from a game page (exit requests, size reports).
final class MessageReceiver: NSObject, WKScriptMessageHandler {
    var onMessage: ((Any) -> Void)?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        onMessage?(message.body)
    }
}
