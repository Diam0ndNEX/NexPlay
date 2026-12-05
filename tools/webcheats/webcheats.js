// NexPlay cheat engine for web games that are not RPG Maker or Ren'Py (9.13.0).
// Injected at document start (so it sees every WebAssembly memory the engine creates). Swift calls
// window.__nexWC.call(op, argsJSON) and gets a JSON string back.
//
// Two ways in:
// 1. Named values: the engine's own variables where it keeps them in JavaScript (SugarCube State.variables,
//    Harlowe's state module, TyranoScript f/sf/tf, Construct globals) plus every value a game keeps in its own
//    global objects and in localStorage. Browse, edit, +/-, lock, and a value scan over all of them.
// 2. Memory: a Cheat Engine style scanner over the game's WebAssembly memory (Godot, Ruffle/Flash, Emscripten
//    games): first scan for a value, change it in the game, next scan, then edit or lock the addresses left.
(function () {
    if (window.__nexWC) return;
    var W = { mems: [], locks: {}, lockTimer: 0, js: null, mem: null, baseline: null };

    // ---- WebAssembly memories ---------------------------------------------------------------------------
    function keepMemory(m) {
        try {
            if (m && m.buffer && W.mems.indexOf(m) < 0) W.mems.push(m);
        } catch (e) {}
    }
    function keepExports(inst) {
        try {
            var ex = inst && inst.exports;
            if (!ex) return;
            for (var k in ex) {
                if (ex[k] && ex[k] instanceof OrigMemory) keepMemory(ex[k]);
            }
        } catch (e) {}
    }
    var OrigMemory = null;
    try {
        if (typeof WebAssembly === 'object' && WebAssembly.Memory) {
            OrigMemory = WebAssembly.Memory;
            var Hooked = function Memory(desc) {
                var m = new OrigMemory(desc);
                keepMemory(m);
                return m;
            };
            Hooked.prototype = OrigMemory.prototype;
            WebAssembly.Memory = Hooked;
            ['instantiate', 'instantiateStreaming'].forEach(function (name) {
                var orig = WebAssembly[name];
                if (typeof orig !== 'function') return;
                WebAssembly[name] = function () {
                    var p = orig.apply(this, arguments);
                    try {
                        // Memories passed in as imports (threaded builds) count too.
                        var imports = arguments[1];
                        if (imports) {
                            for (var mod in imports) {
                                for (var key in imports[mod]) {
                                    if (imports[mod][key] instanceof OrigMemory) keepMemory(imports[mod][key]);
                                }
                            }
                        }
                    } catch (e) {}
                    return p.then(function (r) {
                        keepExports(r && r.instance ? r.instance : r);
                        return r;
                    });
                };
            });
            var OrigInstance = WebAssembly.Instance;
            if (typeof OrigInstance === 'function') {
                var HookedInstance = function Instance(module, imports) {
                    var inst = new OrigInstance(module, imports);
                    keepExports(inst);
                    return inst;
                };
                HookedInstance.prototype = OrigInstance.prototype;
                WebAssembly.Instance = HookedInstance;
            }
        }
    } catch (e) {}

    // Globals that exist before any game script runs: browser built-ins, not game data.
    try { W.baseline = new Set(Object.getOwnPropertyNames(window)); } catch (e) { W.baseline = new Set(); }

    // ---- helpers ------------------------------------------------------------------------------------------
    function kindOf(v) {
        if (v === null || v === undefined) return 'null';
        var t = typeof v;
        if (t === 'number') return 'number';
        if (t === 'boolean') return 'bool';
        if (t === 'string') return 'string';
        if (t === 'bigint') return 'number';
        if (Array.isArray(v)) return 'array';
        if (typeof Map !== 'undefined' && v instanceof Map) return 'map';
        if (typeof Set !== 'undefined' && v instanceof Set) return 'set';
        if (t === 'object') return 'object';
        return 'other';
    }
    function isScalarKind(k) { return k === 'number' || k === 'bool' || k === 'string'; }
    function skipObject(v) {
        if (!v || typeof v !== 'object') return false;
        try {
            if (typeof Node !== 'undefined' && v instanceof Node) return true;
            if (typeof Window !== 'undefined' && v instanceof Window) return true;
            if (ArrayBuffer.isView(v) || v instanceof ArrayBuffer) return true;
            if (typeof SharedArrayBuffer !== 'undefined' && v instanceof SharedArrayBuffer) return true;
            if (typeof Promise !== 'undefined' && v instanceof Promise) return true;
            if (typeof Event !== 'undefined' && v instanceof Event) return true;
            if (typeof CanvasRenderingContext2D !== 'undefined' && v instanceof CanvasRenderingContext2D) return true;
            if (typeof WebGLRenderingContext !== 'undefined' && v instanceof WebGLRenderingContext) return true;
            if (typeof WebGL2RenderingContext !== 'undefined' && v instanceof WebGL2RenderingContext) return true;
            if (typeof AudioNode !== 'undefined' && v instanceof AudioNode) return true;
            if (typeof AudioContext !== 'undefined' && v instanceof AudioContext) return true;
            if (typeof Image !== 'undefined' && v instanceof Image) return true;
            if (OrigMemory && v instanceof OrigMemory) return true;
        } catch (e) { return true; }
        return false;
    }
    function keysOf(v) {
        var k = kindOf(v);
        if (k === 'array') {
            var out = [];
            for (var i = 0; i < v.length && i < 3000; i++) out.push(String(i));
            return out;
        }
        if (k === 'map') {
            var mk = [];
            v.forEach(function (_, key) { if (mk.length < 3000) mk.push(String(key)); });
            return mk;
        }
        if (k === 'set') return [];
        if (k === 'object') {
            var names = [];
            try {
                for (var name in v) {
                    if (names.length >= 3000) break;
                    names.push(name);
                }
            } catch (e) {}
            return names;
        }
        return [];
    }
    function child(v, key) {
        var k = kindOf(v);
        if (k === 'map') {
            if (v.has(key)) return v.get(key);
            var n = Number(key);
            if (!isNaN(n) && v.has(n)) return v.get(n);
            return undefined;
        }
        try { return v[key]; } catch (e) { return undefined; }
    }
    function putChild(v, key, value) {
        if (kindOf(v) === 'map') {
            if (!v.has(key) && v.has(Number(key))) key = Number(key);
            v.set(key, value);
            return;
        }
        v[key] = value;
    }
    function show(v) {
        var k = kindOf(v);
        if (k === 'number') {
            if (typeof v === 'bigint') return v.toString();
            if (!isFinite(v)) return String(v);
            return Math.abs(v) >= 1e15 || v === Math.floor(v) ? String(v) : String(Math.round(v * 10000) / 10000);
        }
        if (k === 'bool') return v ? 'true' : 'false';
        if (k === 'string') return v.length > 120 ? v.slice(0, 117) + '…' : v;
        if (k === 'null') return v === null ? 'null' : 'undefined';
        if (k === 'array') return v.length + ' item' + (v.length === 1 ? '' : 's');
        if (k === 'map') return v.size + ' entr' + (v.size === 1 ? 'y' : 'ies');
        if (k === 'set') return v.size + ' item' + (v.size === 1 ? '' : 's');
        if (k === 'object') {
            var n = 0;
            try { for (var x in v) { n++; if (n > 999) break; } } catch (e) {}
            return n + ' field' + (n === 1 ? '' : 's');
        }
        return k;
    }
    function hasKids(v) {
        var k = kindOf(v);
        if (k === 'array') return v.length > 0;
        if (k === 'map') return v.size > 0;
        if (k === 'object') {
            if (skipObject(v)) return false;
            try { for (var x in v) return true; } catch (e) {}
        }
        return false;
    }
    function parseValue(text, current) {
        var k = kindOf(current);
        var t = String(text);
        if (k === 'number') {
            if (typeof current === 'bigint') return BigInt(t.trim());
            var n = Number(t.trim());
            if (t.trim() === '' || isNaN(n)) throw new Error('That is not a number.');
            return n;
        }
        if (k === 'bool') {
            var low = t.trim().toLowerCase();
            if (low === 'true' || low === '1' || low === 'yes' || low === 'on') return true;
            if (low === 'false' || low === '0' || low === 'no' || low === 'off') return false;
            throw new Error('Use true or false.');
        }
        if (k === 'string') return t;
        // Anything else: JSON, else a number, else the text.
        try { return JSON.parse(t); } catch (e) {}
        var num = Number(t.trim());
        if (t.trim() !== '' && !isNaN(num)) return num;
        return t;
    }

    // ---- sources: where named values live ------------------------------------------------------------------
    function sugarcube() {
        var S = window.SugarCube;
        return S && S.State && S.State.variables ? S : null;
    }
    // Harlowe keeps its modules private; NexPlay's page loader exposes its module loader as __nexHarloweRequire
    // (WebCheats.hookHarlowe, TwineArchive.fileOverride).
    function harlowe(name) {
        try {
            var req = window.__nexHarloweRequire || (typeof window.requirejs === 'function' ? window.requirejs : null);
            if (req && document.querySelector('tw-story')) return req(name);
        } catch (e) {}
        return null;
    }
    function tyrano() {
        var T = window.TYRANO;
        return T && T.kag && T.kag.stat ? T.kag : null;
    }
    function c2runtime() {
        try { if (typeof window.cr_getC2Runtime === 'function') return window.cr_getC2Runtime(); } catch (e) {}
        return null;
    }
    function c3runtime() {
        try {
            var ri = window.c3_runtimeInterface;
            if (!ri) return null;
            if (ri._useWorker) return { worker: true };
            var rt = ri._GetLocalRuntime ? ri._GetLocalRuntime() : ri._localRuntime;
            if (!rt) return null;
            var irt = rt.GetIRuntime ? rt.GetIRuntime() : (rt._iRuntime || null);
            return { rt: rt, irt: irt };
        } catch (e) { return null; }
    }
    // Construct 2 global variables as a plain object view: { name: value }.
    function c2Globals() {
        var rt = c2runtime();
        if (!rt || !rt.all_global_vars) return null;
        var view = {};
        rt.all_global_vars.forEach(function (g) {
            Object.defineProperty(view, g.name, {
                enumerable: true,
                get: function () { return g.data; },
                set: function (v) { g.data = v; }
            });
        });
        return view;
    }
    function c3Globals() {
        var c = c3runtime();
        if (!c || c.worker || !c.irt) return null;
        try { return c.irt.globalVars || null; } catch (e) { return null; }
    }
    // Values a game keeps in its own globals: every global the browser didn't have before the game ran.
    function gameGlobals() {
        var view = {};
        var skip = /^(__nex|webkit|on[a-z]|SugarCube|TYRANO|jQuery|\$|requirejs|require|define|Harlowe|Module|Godot|Engine|RufflePlayer|c3_|cr_getC2Runtime|C3|C2|PIXI|THREE|Phaser|createjs|howler|Howler|Howl|Babel|regeneratorRuntime|_$)/;
        var names = [];
        try { names = Object.getOwnPropertyNames(window); } catch (e) {}
        names.forEach(function (name) {
            if (W.baseline.has(name) || skip.test(name)) return;
            var v;
            try { v = window[name]; } catch (e) { return; }
            var k = kindOf(v);
            if (k === 'other' || k === 'null') return;
            if (k === 'object' && (skipObject(v) || !hasKids(v))) return;
            if (typeof v === 'function') return;
            view[name] = null;
            Object.defineProperty(view, name, {
                enumerable: true,
                get: function () { return window[name]; },
                set: function (nv) { window[name] = nv; }
            });
        });
        return view;
    }
    // localStorage as { key: parsed value }, written back as JSON (or text) when changed.
    function storageView() {
        var store;
        try { store = window.localStorage; if (!store) return null; } catch (e) { return null; }
        var view = {};
        for (var i = 0; i < store.length && i < 500; i++) {
            (function (key) {
                if (/^__nex/.test(key)) return;
                var raw = store.getItem(key);
                var parsed, json = false;
                try { parsed = JSON.parse(raw); json = true; } catch (e) { parsed = raw; }
                Object.defineProperty(view, key, {
                    enumerable: true,
                    get: function () { return parsed; },
                    set: function (nv) {
                        parsed = nv;
                        store.setItem(key, json ? JSON.stringify(nv) : String(nv));
                    }
                });
                // Nested edits change `parsed` in place; the source's `after` writes it back.
                view.__writeBack = view.__writeBack || {};
                Object.defineProperty(view.__writeBack, key, {
                    enumerable: false,
                    value: function () { store.setItem(key, json ? JSON.stringify(parsed) : String(parsed)); }
                });
            })(store.key(i));
        }
        return view;
    }

    function sources() {
        var out = [];
        var S = sugarcube();
        if (S) {
            out.push({ id: 'sc', title: 'Story Variables', note: 'SugarCube $variables', root: function () { return S.State.variables; },
                       after: function () {} });
            out.push({ id: 'sct', title: 'Temporary Variables', note: 'SugarCube _variables (this passage)', root: function () { return S.State.temporary; } });
        }
        var hs = harlowe('state');
        if (hs && hs.variables) {
            out.push({ id: 'hv', title: 'Story Variables', note: 'Harlowe $variables', root: function () { return hs.variables; } });
        }
        var K = tyrano();
        if (K) {
            out.push({ id: 'tf', title: 'Game Variables', note: 'TyranoScript f (saved with the game)', root: function () { return K.stat.f; } });
            if (K.variable) {
                out.push({ id: 'tsf', title: 'System Variables', note: 'TyranoScript sf (kept across saves: unlocks, endings)', root: function () { return K.variable.sf; },
                           after: function () { try { K.saveSystemVariable(); } catch (e) {} } });
                out.push({ id: 'ttf', title: 'Temporary Variables', note: 'TyranoScript tf', root: function () { return K.variable.tf; } });
            }
        }
        var c2 = c2Globals();
        if (c2 && Object.keys(c2).length) out.push({ id: 'c2', title: 'Global Variables', note: 'Construct 2', root: function () { return c2Globals(); } });
        var c3 = c3Globals();
        if (c3) out.push({ id: 'c3', title: 'Global Variables', note: 'Construct 3', root: function () { return c3Globals(); } });
        var g = gameGlobals();
        if (Object.keys(g).length) out.push({ id: 'g', title: 'Game Data', note: 'Values in the game\'s own scripts', root: function () { return gameGlobals(); } });
        var st = storageView();
        if (st && Object.keys(st).length) {
            out.push({ id: 'ls', title: 'Saved Data', note: 'localStorage (saves and settings; reload to apply)', root: function () { return storageView(); },
                       writeBack: true });
        }
        return out;
    }
    function source(id) {
        var list = sources();
        for (var i = 0; i < list.length; i++) if (list[i].id === id) return list[i];
        return null;
    }
    function resolve(src, path) {
        var v = src.root();
        for (var i = 0; i < path.length; i++) {
            if (v === null || v === undefined) return { ok: false };
            v = child(v, path[i]);
        }
        return { ok: true, value: v };
    }
    function parentOf(src, path) {
        var v = src.root();
        for (var i = 0; i < path.length - 1; i++) {
            if (v === null || v === undefined) return null;
            v = child(v, path[i]);
        }
        return v;
    }
    function afterWrite(src, path, rootObject) {
        try {
            if (src.writeBack && path.length > 1 && rootObject && rootObject.__writeBack && rootObject.__writeBack[path[0]]) {
                rootObject.__writeBack[path[0]]();
            }
            if (src.after) src.after();
        } catch (e) {}
    }
    function writePath(src, path, value) {
        if (!path.length) throw new Error('Pick a value.');
        var rootObject = src.root();
        var parent = rootObject;
        for (var i = 0; i < path.length - 1; i++) parent = child(parent, path[i]);
        if (parent === null || parent === undefined) throw new Error('That value is gone.');
        putChild(parent, path[path.length - 1], value);
        afterWrite(src, path, rootObject);
    }
    function rowFor(src, path, name, v) {
        var k = kindOf(v);
        var lockKey = 'js|' + src.id + '|' + path.join('\u0001');
        return { s: src.id, p: path, n: name, t: k, v: show(v), k: hasKids(v), e: isScalarKind(k) || k === 'null',
                 l: !!W.locks[lockKey] };
    }

    // ---- named value scan ----------------------------------------------------------------------------------
    // Walks every source (depth 6, 60 000 values) and keeps the numbers that match.
    function walkNumbers(visit) {
        var budget = 60000;
        var seen = typeof WeakSet !== 'undefined' ? new WeakSet() : null;
        sources().forEach(function (src) {
            var root;
            try { root = src.root(); } catch (e) { return; }
            (function walk(v, path, depth) {
                if (budget <= 0) return;
                var k = kindOf(v);
                if (k === 'number' || k === 'bool') {
                    budget--;
                    visit(src, path, typeof v === 'bigint' ? Number(v) : (k === 'bool' ? (v ? 1 : 0) : v), k);
                    return;
                }
                if (depth > 6 || !(k === 'object' || k === 'array' || k === 'map')) return;
                if (skipObject(v)) return;
                if (seen) {
                    if (seen.has(v)) return;
                    seen.add(v);
                }
                var keys = keysOf(v);
                for (var i = 0; i < keys.length && budget > 0; i++) {
                    var c;
                    try { c = child(v, keys[i]); } catch (e) { continue; }
                    if (typeof c === 'function') continue;
                    budget--;
                    walk(c, path.concat([keys[i]]), depth + 1);
                }
            })(root, [], 0);
        });
    }
    function near(a, b) { return a === b || Math.abs(a - b) < 1e-6 || (b === Math.floor(b) && Math.floor(a) === b && a - b < 1); }
    function jsFirst(args) {
        var hits = [];
        var unknown = args.type === 'unknown';
        var target = Number(args.value);
        if (!unknown && (String(args.value).trim() === '' || isNaN(target))) throw new Error('Type the number you see in the game.');
        walkNumbers(function (src, path, v) {
            if (unknown || near(v, target)) hits.push({ s: src.id, p: path, prev: v });
        });
        W.js = { hits: hits };
        return jsReport();
    }
    function jsNext(args) {
        if (!W.js) throw new Error('Start with a first scan.');
        var target = Number(args.value);
        var mode = args.mode || 'exact';
        if ((mode === 'exact' || mode === 'up_by' || mode === 'down_by') && (String(args.value).trim() === '' || isNaN(target))) {
            throw new Error('Type a number.');
        }
        var keep = [];
        W.js.hits.forEach(function (h) {
            var src = source(h.s);
            if (!src) return;
            var r = resolve(src, h.p);
            if (!r.ok) return;
            var v = r.value;
            if (typeof v === 'boolean') v = v ? 1 : 0;
            if (typeof v === 'bigint') v = Number(v);
            if (typeof v !== 'number') return;
            var ok = mode === 'exact' ? near(v, target)
                : mode === 'up' ? v > h.prev
                : mode === 'down' ? v < h.prev
                : mode === 'changed' ? v !== h.prev
                : mode === 'same' ? v === h.prev
                : mode === 'up_by' ? near(v - h.prev, target)
                : mode === 'down_by' ? near(h.prev - v, target)
                : false;
            if (ok) keep.push({ s: h.s, p: h.p, prev: v });
        });
        W.js.hits = keep;
        return jsReport();
    }
    function jsReport() {
        var rows = [];
        var hits = W.js ? W.js.hits : [];
        for (var i = 0; i < hits.length && rows.length < 300; i++) {
            var src = source(hits[i].s);
            if (!src) continue;
            var r = resolve(src, hits[i].p);
            if (!r.ok) continue;
            var row = rowFor(src, hits[i].p, (src.title + ' › ' + hits[i].p.join('.')), r.value);
            rows.push(row);
        }
        return { count: hits.length, rows: rows };
    }

    // ---- memory scan ---------------------------------------------------------------------------------------
    var CAP = 2000000;
    var TYPES = { i32: 4, i64: 8, f32: 4, f64: 8, i16: 2, u8: 1 };
    function memoryInfo() {
        return W.mems.map(function (m, i) {
            var bytes = 0;
            try { bytes = m.buffer.byteLength; } catch (e) {}
            return { i: i, bytes: bytes };
        });
    }
    function views(mi) {
        var buf = W.mems[mi].buffer;
        return { buf: buf, dv: new DataView(buf) };
    }
    function readAt(dv, addr, type) {
        switch (type) {
            case 'i32': return dv.getInt32(addr, true);
            case 'f32': return dv.getFloat32(addr, true);
            case 'f64': return dv.getFloat64(addr, true);
            case 'i16': return dv.getInt16(addr, true);
            case 'u8': return dv.getUint8(addr);
            case 'i64': return Number(dv.getBigInt64(addr, true));
        }
        return NaN;
    }
    function writeAt(dv, addr, type, value) {
        switch (type) {
            case 'i32': dv.setInt32(addr, Math.round(value) | 0, true); return;
            case 'f32': dv.setFloat32(addr, value, true); return;
            case 'f64': dv.setFloat64(addr, value, true); return;
            case 'i16': dv.setInt16(addr, Math.round(value), true); return;
            case 'u8': dv.setUint8(addr, Math.round(value) & 255); return;
            case 'i64': dv.setBigInt64(addr, BigInt(Math.round(value)), true); return;
        }
    }
    function floatMatch(x, v) { return x === v || (isFinite(x) && Math.abs(x - v) <= (v === Math.floor(v) ? 0.5 : 1e-4)); }
    function memFirst(args) {
        if (!W.mems.length) throw new Error('This game has no WebAssembly memory to scan (it runs as JavaScript: use Variables).');
        var target = Number(args.value);
        if (String(args.value).trim() === '' || isNaN(target)) throw new Error('Type the number you see in the game.');
        var types = args.type === 'auto' ? (target === Math.floor(target) ? ['i32', 'i64', 'f64', 'f32'] : ['f32', 'f64']) : [args.type];
        var addrs = new Uint32Array(1 << 16), kinds = new Uint8Array(1 << 16), mems = new Uint8Array(1 << 16), prev = new Float64Array(1 << 16);
        var n = 0, overflow = false;
        function push(mi, addr, ti, val) {
            if (n >= CAP) { overflow = true; return; }
            if (n >= addrs.length) {
                var size = Math.min(CAP, addrs.length * 2);
                var a2 = new Uint32Array(size); a2.set(addrs); addrs = a2;
                var k2 = new Uint8Array(size); k2.set(kinds); kinds = k2;
                var m2 = new Uint8Array(size); m2.set(mems); mems = m2;
                var p2 = new Float64Array(size); p2.set(prev); prev = p2;
            }
            addrs[n] = addr; kinds[n] = ti; mems[n] = mi; prev[n] = val; n++;
        }
        var typeList = Object.keys(TYPES);
        for (var mi = 0; mi < W.mems.length && !overflow; mi++) {
            var buf = W.mems[mi].buffer;
            var len = buf.byteLength;
            types.forEach(function (type) {
                if (overflow) return;
                var ti = typeList.indexOf(type);
                var i, arr;
                if (type === 'i32') {
                    if (target !== Math.floor(target) || target > 2147483647 || target < -2147483648) return;
                    arr = new Int32Array(buf, 0, len >> 2);
                    for (i = 0; i < arr.length; i++) if (arr[i] === target) { push(mi, i << 2, ti, target); if (overflow) return; }
                } else if (type === 'i64') {
                    if (target !== Math.floor(target) || Math.abs(target) > 9007199254740991) return;
                    arr = new Int32Array(buf, 0, (len >> 3) << 1);
                    var big = BigInt.asUintN(64, BigInt(target));
                    var lo = Number(big & 0xffffffffn) | 0, hi = Number(big >> 32n) | 0;
                    for (i = 0; i < arr.length; i += 2) if (arr[i] === lo && arr[i + 1] === hi) { push(mi, i << 2, ti, target); if (overflow) return; }
                } else if (type === 'f32') {
                    arr = new Float32Array(buf, 0, len >> 2);
                    for (i = 0; i < arr.length; i++) { var f = arr[i]; if (f === target || (f > target - 0.51 && f < target + 0.51 && floatMatch(f, target))) { push(mi, i << 2, ti, f); if (overflow) return; } }
                } else if (type === 'f64') {
                    arr = new Float64Array(buf, 0, len >> 3);
                    for (i = 0; i < arr.length; i++) { var d = arr[i]; if (d === target || (d > target - 0.51 && d < target + 0.51 && floatMatch(d, target))) { push(mi, i << 3, ti, d); if (overflow) return; } }
                } else if (type === 'i16') {
                    if (target !== Math.floor(target) || target > 32767 || target < -32768) return;
                    arr = new Int16Array(buf, 0, len >> 1);
                    for (i = 0; i < arr.length; i++) if (arr[i] === target) { push(mi, i << 1, ti, target); if (overflow) return; }
                } else if (type === 'u8') {
                    if (target !== Math.floor(target) || target > 255 || target < 0) return;
                    arr = new Uint8Array(buf);
                    for (i = 0; i < arr.length; i++) if (arr[i] === target) { push(mi, i, ti, target); if (overflow) return; }
                }
            });
        }
        W.mem = { addrs: addrs, kinds: kinds, mems: mems, prev: prev, n: n, overflow: overflow, types: types, value: target };
        return memReport();
    }
    function memNext(args) {
        if (!W.mem) throw new Error('Start with a first scan.');
        var mode = args.mode || 'exact';
        var target = Number(args.value);
        if ((mode === 'exact' || mode === 'up_by' || mode === 'down_by') && (String(args.value).trim() === '' || isNaN(target))) {
            throw new Error('Type a number.');
        }
        // Too many matches the first time: an exact next scan searches the whole memory again.
        if (W.mem.overflow && mode === 'exact') {
            return memFirst({ value: target, type: W.mem.types.length > 1 ? 'auto' : W.mem.types[0] });
        }
        var typeList = Object.keys(TYPES);
        var M = W.mem, keep = 0;
        var dvs = W.mems.map(function (m) { return new DataView(m.buffer); });
        for (var i = 0; i < M.n; i++) {
            var type = typeList[M.kinds[i]];
            var dv = dvs[M.mems[i]];
            var addr = M.addrs[i];
            if (addr + TYPES[type] > dv.byteLength) continue;
            var v = readAt(dv, addr, type);
            var p = M.prev[i];
            var isFloat = type === 'f32' || type === 'f64';
            var same = isFloat ? Math.abs(v - p) < 1e-6 : v === p;
            var ok = mode === 'exact' ? (isFloat ? floatMatch(v, target) : v === target)
                : mode === 'up' ? v > p
                : mode === 'down' ? v < p
                : mode === 'changed' ? !same
                : mode === 'same' ? same
                : mode === 'up_by' ? (isFloat ? floatMatch(v - p, target) : v - p === target)
                : mode === 'down_by' ? (isFloat ? floatMatch(p - v, target) : p - v === target)
                : false;
            if (ok) {
                M.addrs[keep] = addr; M.kinds[keep] = M.kinds[i]; M.mems[keep] = M.mems[i]; M.prev[keep] = v; keep++;
            }
        }
        M.n = keep;
        M.overflow = false;
        return memReport();
    }
    function hex(n) { return '0x' + n.toString(16).toUpperCase(); }
    function memRow(mi, addr, type) {
        var dv = new DataView(W.mems[mi].buffer);
        var v = addr + TYPES[type] <= dv.byteLength ? readAt(dv, addr, type) : NaN;
        var key = 'mem|' + mi + '|' + addr + '|' + type;
        return { s: 'mem', p: [String(mi), String(addr), type], n: hex(addr) + (W.mems.length > 1 ? ' (memory ' + (mi + 1) + ')' : ''),
                 t: type, v: show(v), k: false, e: true, l: !!W.locks[key] };
    }
    function memReport() {
        var M = W.mem;
        var typeList = Object.keys(TYPES);
        var rows = [];
        for (var i = 0; M && i < M.n && rows.length < 300; i++) rows.push(memRow(M.mems[i], M.addrs[i], typeList[M.kinds[i]]));
        return { count: M ? M.n : 0, overflow: M ? M.overflow : false, rows: rows };
    }

    // ---- locks (frozen values), written 4 times a second ---------------------------------------------------------
    function applyLocks() {
        var keys = Object.keys(W.locks);
        if (!keys.length) {
            clearInterval(W.lockTimer);
            W.lockTimer = 0;
            return;
        }
        keys.forEach(function (key) {
            var L = W.locks[key];
            try {
                if (L.mem) {
                    var dv = new DataView(W.mems[L.mi].buffer);
                    if (readAt(dv, L.addr, L.type) !== L.value) writeAt(dv, L.addr, L.type, L.value);
                } else {
                    var src = source(L.s);
                    if (!src) return;
                    var r = resolve(src, L.p);
                    if (r.ok && r.value !== L.value) writePath(src, L.p, L.value);
                }
            } catch (e) {}
        });
    }
    function startLocks() {
        if (!W.lockTimer) W.lockTimer = setInterval(applyLocks, 250);
    }
    function lockList() {
        return Object.keys(W.locks).map(function (key) {
            var L = W.locks[key];
            if (L.mem) {
                var row = memRow(L.mi, L.addr, L.type);
                if (L.name) row.n = L.name;
                return row;
            }
            var src = source(L.s);
            if (!src) return null;
            var r = resolve(src, L.p);
            return rowFor(src, L.p, L.name || (src.title + ' › ' + L.p.join('.')), r.ok ? r.value : undefined);
        }).filter(Boolean);
    }

    // ---- engine tools ---------------------------------------------------------------------------------------
    function passages() {
        var S = sugarcube();
        if (S && S.Story) {
            var names = [];
            try {
                var list = S.Story.lookupWith ? S.Story.lookupWith(function () { return true; }) : [];
                list.forEach(function (p) {
                    var tags = p.tags || [];
                    if (/^(StoryInit|StoryCaption|StoryMenu|StoryBanner|StorySubtitle|StoryAuthor|StoryTitle|StoryInterface|StoryShare|PassageReady|PassageDone|PassageHeader|PassageFooter)$/.test(p.title)) return;
                    if (tags.indexOf('widget') >= 0 || tags.indexOf('script') >= 0 || tags.indexOf('stylesheet') >= 0) return;
                    names.push(p.title);
                });
            } catch (e) {}
            return names.sort();
        }
        var hp = harlowe('passages');
        if (hp) {
            var hn = [];
            try { hp.forEach(function (p, name) { hn.push(name); }); } catch (e) {}
            return hn.sort();
        }
        return [];
    }
    function tools() {
        var list = [];
        if (sugarcube()) {
            list.push({ id: 'sc_refresh', title: 'Show Changes Now', detail: 'Redraws the current passage with the new values (its code runs again)' });
            list.push({ id: 'sc_saves', title: 'Allow Saving Anywhere', detail: 'Turns off the story\'s save limits' });
            list.push({ id: 'sc_history', title: 'Unlock Undo', detail: 'Back and forward through the story history' });
            list.push({ id: 'sc_debug', title: 'SugarCube Debug View', detail: 'Shows passage names and macros in the text' });
        }
        if (harlowe('engine')) {
            list.push({ id: 'h_refresh', title: 'Show Changes Now', detail: 'Shows the current passage again with the new values (its code runs again)' });
            list.push({ id: 'h_undo', title: 'Undo Last Turn', detail: 'Harlowe\'s own undo' });
        }
        if (tyrano()) {
            list.push({ id: 'ty_skip', title: 'Skip Mode', detail: 'Fast-forwards text until the next choice' });
            list.push({ id: 'ty_auto', title: 'Auto Mode', detail: 'Reads on by itself' });
            list.push({ id: 'ty_save_sf', title: 'Keep System Variables', detail: 'Writes sf (unlocks, endings) to storage now' });
        }
        if (W.mems.length) {
            list.push({ id: 'mem_info', title: 'Memory', detail: W.mems.length + ' WebAssembly memor' + (W.mems.length === 1 ? 'y' : 'ies') + ', ' +
                       Math.round(memoryInfo().reduce(function (a, m) { return a + m.bytes; }, 0) / 1048576) + ' MB' });
        }
        return list;
    }
    function runTool(args) {
        var S = sugarcube(), K = tyrano();
        switch (args.id) {
            case 'sc_refresh': S.Engine.show(); return 'Passage shown again.';
            case 'sc_saves':
                try { S.Config.saves.isAllowed = function () { return true; }; } catch (e) {}
                try { if (S.Config.saves.slots < 8) S.Config.saves.slots = 8; } catch (e) {}
                return 'Saving is allowed everywhere.';
            case 'sc_history':
                try { S.Config.history.controls = true; } catch (e) {}
                try { if (S.Config.history.maxStates < 40) S.Config.history.maxStates = 40; } catch (e) {}
                try { if (S.UIBar && S.UIBar.update) S.UIBar.update(); } catch (e) {}
                return 'Undo is unlocked (the arrows in the sidebar).';
            case 'sc_debug':
                S.Config.debug = !S.Config.debug;
                try { S.Engine.show(); } catch (e) {}
                return S.Config.debug ? 'Debug view on.' : 'Debug view off.';
            case 'goto': {
                var name = String(args.arg || '');
                if (S) { S.Engine.play(name); return 'Went to ' + name + '.'; }
                var he = harlowe('engine');
                if (he) { he.goToPassage(name); return 'Went to ' + name + '.'; }
                throw new Error('No story here.');
            }
            case 'h_refresh': {
                var hs = harlowe('state'), eng = harlowe('engine');
                if (eng.showPassage) eng.showPassage(hs.passage); else eng.goToPassage(hs.passage);
                return 'Passage shown again.';
            }
            case 'h_undo': {
                var e2 = harlowe('engine');
                if (e2.goBack) { e2.goBack(); return 'Went back one turn.'; }
                throw new Error('This Harlowe version has no undo.');
            }
            case 'ty_skip': K.stat.is_skip = !K.stat.is_skip; if (K.stat.is_skip && K.ftag && K.ftag.nextOrder) K.ftag.nextOrder(); return K.stat.is_skip ? 'Skip mode on.' : 'Skip mode off.';
            case 'ty_auto': K.stat.is_auto = !K.stat.is_auto; if (K.stat.is_auto && K.ftag && K.ftag.nextOrder) K.ftag.nextOrder(); return K.stat.is_auto ? 'Auto mode on.' : 'Auto mode off.';
            case 'ty_save_sf': K.saveSystemVariable(); return 'System variables written.';
            case 'mem_info': return W.mems.map(function (m, i) { return 'Memory ' + (i + 1) + ': ' + Math.round(m.buffer.byteLength / 1048576) + ' MB'; }).join(', ');
        }
        throw new Error('Unknown tool.');
    }

    // ---- operations -----------------------------------------------------------------------------------------
    function engineName() {
        if (sugarcube()) return 'SugarCube';
        if (harlowe('state')) return 'Harlowe';
        if (document.querySelector('tw-storydata')) return 'Twine';
        if (tyrano()) return 'TyranoScript';
        if (c2runtime()) return 'Construct 2';
        if (window.c3_runtimeInterface) return 'Construct 3';
        if (window.RufflePlayer) return 'Flash (Ruffle)';
        if (window.Engine && window.Engine.prototype && window.Engine.prototype.startGame) return 'Godot';
        if (W.mems.length) return 'WebAssembly';
        return 'HTML';
    }
    var ops = {
        info: function () {
            var c3 = c3runtime();
            return { engine: engineName(), sources: sources().map(function (s) { return { id: s.id, title: s.title, note: s.note }; }),
                     memories: memoryInfo(), worker: !!(c3 && c3.worker), tools: tools(), passages: passages().length };
        },
        list: function (a) {
            var src = source(a.s);
            if (!src) throw new Error('Those values are gone. Pull to refresh.');
            var r = resolve(src, a.p || []);
            if (!r.ok) throw new Error('That value is gone.');
            var v = r.value, rows = [];
            keysOf(v).forEach(function (key) {
                if (rows.length >= 2500 || key === '__writeBack') return;
                var c;
                try { c = child(v, key); } catch (e) { return; }
                if (typeof c === 'function') return;
                if (c && typeof c === 'object' && skipObject(c)) return;
                rows.push(rowFor(src, (a.p || []).concat([key]), key, c));
            });
            return { rows: rows };
        },
        set: function (a) {
            if (a.s === 'mem') {
                var mi = Number(a.p[0]), addr = Number(a.p[1]), type = a.p[2];
                var n = Number(a.value);
                if (String(a.value).trim() === '' || isNaN(n)) throw new Error('That is not a number.');
                writeAt(new DataView(W.mems[mi].buffer), addr, type, n);
                var lk = 'mem|' + mi + '|' + addr + '|' + type;
                if (W.locks[lk]) W.locks[lk].value = readAt(new DataView(W.mems[mi].buffer), addr, type);
                return { msg: 'Set to ' + show(n) + '.' };
            }
            var src = source(a.s);
            if (!src) throw new Error('Those values are gone.');
            var r = resolve(src, a.p);
            var value = parseValue(a.value, r.ok ? r.value : undefined);
            writePath(src, a.p, value);
            var key = 'js|' + src.id + '|' + a.p.join('\u0001');
            if (W.locks[key]) W.locks[key].value = value;
            return { msg: 'Set to ' + show(value) + '.' };
        },
        add: function (a) {
            if (a.s === 'mem') {
                var mi = Number(a.p[0]), addr = Number(a.p[1]), type = a.p[2];
                var dv = new DataView(W.mems[mi].buffer);
                var nv = readAt(dv, addr, type) + Number(a.delta);
                writeAt(dv, addr, type, nv);
                var lk = 'mem|' + mi + '|' + addr + '|' + type;
                if (W.locks[lk]) W.locks[lk].value = readAt(dv, addr, type);
                return { msg: 'Now ' + show(readAt(dv, addr, type)) + '.' };
            }
            var src = source(a.s);
            var r = resolve(src, a.p);
            if (!r.ok || (typeof r.value !== 'number' && typeof r.value !== 'bigint')) throw new Error('That is not a number.');
            var value = typeof r.value === 'bigint' ? r.value + BigInt(Math.round(Number(a.delta))) : r.value + Number(a.delta);
            writePath(src, a.p, value);
            var key = 'js|' + src.id + '|' + a.p.join('\u0001');
            if (W.locks[key]) W.locks[key].value = value;
            return { msg: 'Now ' + show(value) + '.' };
        },
        setMany: function (a) {
            var count = 0;
            (a.rows || []).forEach(function (row) {
                try { ops.set({ s: row.s, p: row.p, value: a.value }); count++; } catch (e) {}
            });
            return { msg: 'Set ' + count + ' value' + (count === 1 ? '' : 's') + '.' };
        },
        lock: function (a) {
            if (a.s === 'mem') {
                var mi = Number(a.p[0]), addr = Number(a.p[1]), type = a.p[2];
                var key = 'mem|' + mi + '|' + addr + '|' + type;
                if (!a.on) { delete W.locks[key]; return { msg: 'Unlocked.' }; }
                W.locks[key] = { mem: true, mi: mi, addr: addr, type: type, value: readAt(new DataView(W.mems[mi].buffer), addr, type), name: a.name || '' };
                startLocks();
                return { msg: 'Locked at ' + show(W.locks[key].value) + '.' };
            }
            var src = source(a.s);
            if (!src) throw new Error('Those values are gone.');
            var jkey = 'js|' + src.id + '|' + a.p.join('\u0001');
            if (!a.on) { delete W.locks[jkey]; return { msg: 'Unlocked.' }; }
            var r = resolve(src, a.p);
            if (!r.ok || !isScalarKind(kindOf(r.value))) throw new Error('Only numbers, switches and text can be locked.');
            W.locks[jkey] = { s: src.id, p: a.p.slice(), value: r.value, name: a.name || '' };
            startLocks();
            return { msg: 'Locked at ' + show(r.value) + '.' };
        },
        locks: function () { return { rows: lockList() }; },
        unlockAll: function () { W.locks = {}; return { msg: 'Every value is free again.' }; },
        jsFirst: jsFirst,
        jsNext: jsNext,
        jsReset: function () { W.js = null; return { count: 0, rows: [] }; },
        memFirst: memFirst,
        memNext: memNext,
        memReset: function () { W.mem = null; return { count: 0, rows: [] }; },
        memResults: function () { return W.mem ? memReport() : { count: 0, rows: [] }; },
        jsResults: function () { return W.js ? jsReport() : { count: 0, rows: [] }; },
        passages: function () { return { names: passages() }; },
        tool: function (a) { return { msg: runTool(a) }; }
    };
    window.__nexWC = {
        call: function (op, argsJSON) {
            try {
                var f = ops[op];
                if (!f) throw new Error('Unknown request.');
                var out = f(argsJSON ? JSON.parse(argsJSON) : {});
                return JSON.stringify(out, function (k, v) { return typeof v === 'bigint' ? v.toString() : v; });
            } catch (e) {
                return JSON.stringify({ error: String((e && e.message) || e) });
            }
        },
        memories: function () { return W.mems.length; }
    };
})();
