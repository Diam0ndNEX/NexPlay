#!/usr/bin/env node
// NexPlay NW.js shim test (9.2.0).
// Runs the real NW.js/Node stand-in from NexPlay/PageBridge.swift in Node, inside a fake browser window whose
// synchronous XMLHttpRequest talks to a fake game folder with the same rules as NexSchemeHandler.swift
// (case-insensitive and Unicode-normalisation-insensitive names, backslashes, HEAD/GET/PUT/MKCOL/DELETE/MOVE,
// X-Nex-List listings, nothing outside the game folder). Then it makes the calls real NW.js games make at boot.
//
//   node tools/tests/nwjs_shim_test.js            (from the repo root)
//
// Exit code 0 = every check passed.
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const vm = require('vm');

const repo = path.resolve(__dirname, '..', '..');
const swift = fs.readFileSync(path.join(repo, 'NexPlay', 'PageBridge.swift'), 'utf8');
const startMark = 'private static let nwShimBody = #"""\n';
const start = swift.indexOf(startMark) + startMark.length;
const end = swift.indexOf('    """#\n', start);
if (start < startMark.length || end < 0) throw new Error('nwShimBody not found in PageBridge.swift');
const shimBody = swift.slice(start, end);

// ---------------------------------------------------------------- fake game folder + NexSchemeHandler rules
function makeGame() {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'nexshim-'));
    const files = {
        'Game/data/package.json': JSON.stringify({ name: 'yarisute', main: 'www/index.html', window: { title: 'Test Game', width: 816 } }),
        'Game/data/lng.txt': 'en',
        'Game/data/www/index.html': '<html></html>',
        'Game/data/www/js/plugins.js': 'var $plugins = [];',
        'Game/data/www/js/libs/helper.js': 'module.exports = { add: function (a, b) { return a + b; }, dir: __dirname, file: __filename };',
        'Game/data/www/js/libs/cycle_a.js': "exports.name = 'a'; var b = require('./cycle_b.js'); exports.fromB = b.name;",
        'Game/data/www/js/libs/cycle_b.js': "var a = require('./cycle_a.js'); exports.name = 'b'; exports.sawA = a.name;",
        'Game/data/www/js/libs/data.json': '{"answer": 42}',
        'Game/data/www/js/libs/folder/index.js': 'module.exports = "index";',
        'Game/data/node_modules/leftpad/package.json': '{"main": "lib/main.js"}',
        'Game/data/node_modules/leftpad/lib/main.js': "module.exports = function (s, n) { s = String(s); while (s.length < n) s = ' ' + s; return s; };",
        'Game/data/www/img/pictures/Title.png': Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 255, 128]),
        'Game/data/www/data/System.json': '\ufeff{"gameTitle":"BOM"}',
        'Game/data/www/data/日本語.json': '{"jp": true}',
        'Game/data/www/save/global.rpgsave': 'SAVEDATA',
        'Game/data/credits.html': '<html>credits</html>',
    };
    for (const [rel, body] of Object.entries(files)) {
        const full = path.join(root, rel);
        fs.mkdirSync(path.dirname(full), { recursive: true });
        fs.writeFileSync(full, body);
    }
    // A name stored decomposed (NFD), asked for composed (NFC): ZIPs made on a Mac do this.
    const nfd = 'ギャラリー'.normalize('NFD');
    fs.mkdirSync(path.join(root, 'Game/data/www/img', nfd), { recursive: true });
    fs.writeFileSync(path.join(root, 'Game/data/www/img', nfd, 'a.png'), 'png');
    return root;
}

function makeServer(root) {
    const norm = (s) => s.normalize('NFC').toLowerCase();
    function resolve(urlPath) {
        let cur = root;
        const parts = urlPath.split(/[\/\\]+/).filter(Boolean);
        for (const part of parts) {
            if (part === '.' || part === '..') return null;
            let next = path.join(cur, part);
            if (!fs.existsSync(next) && fs.existsSync(cur) && fs.statSync(cur).isDirectory()) {
                const match = fs.readdirSync(cur).find((n) => norm(n) === norm(part));
                if (match) next = path.join(cur, match);
            }
            cur = next;
        }
        return cur;
    }
    return function handle(method, url, headers, body) {
        const u = new URL(url);
        const p = resolve(decodeURIComponent(u.pathname));
        if (!p) return { status: 403, headers: {}, body: Buffer.alloc(0) };
        const exists = fs.existsSync(p);
        const stat = exists ? fs.statSync(p) : null;
        const head = (kind, size, mtime) => ({ 'X-Nex-Kind': kind, 'X-Nex-Mtime': String(Math.round(mtime)), 'Content-Length': String(size) });
        switch (method) {
        case 'GET': case 'HEAD':
            if (!exists) return { status: 404, headers: {}, body: Buffer.alloc(0) };
            if (stat.isDirectory()) {
                if (method === 'HEAD' || headers['X-Nex-List']) {
                    const names = fs.readdirSync(p);
                    const listing = headers['X-Nex-List'] === '2'
                        ? names.map((n) => { const st = fs.statSync(path.join(p, n)); return [n, st.isDirectory() ? 'd' : 'f', st.isDirectory() ? 0 : st.size, Math.round(st.mtimeMs)]; })
                        : names;
                    const b = Buffer.from(JSON.stringify(listing));
                    return { status: 200, headers: head('directory', b.length, stat.mtimeMs), body: method === 'HEAD' ? Buffer.alloc(0) : b };
                }
                const index = path.join(p, 'index.html');
                if (!fs.existsSync(index)) return { status: 404, headers: {}, body: Buffer.alloc(0) };
                const b = fs.readFileSync(index);
                return { status: 200, headers: head('file', b.length, stat.mtimeMs), body: b };
            }
            {
                const b = fs.readFileSync(p);
                return { status: 200, headers: head('file', b.length, stat.mtimeMs), body: method === 'HEAD' ? Buffer.alloc(0) : b };
            }
        case 'PUT':
            fs.mkdirSync(path.dirname(p), { recursive: true });
            fs.writeFileSync(p, body || Buffer.alloc(0));
            return { status: 201, headers: {}, body: Buffer.alloc(0) };
        case 'MKCOL':
            fs.mkdirSync(p, { recursive: true });
            return { status: 201, headers: {}, body: Buffer.alloc(0) };
        case 'DELETE':
            if (!exists) return { status: 404, headers: {}, body: Buffer.alloc(0) };
            fs.rmSync(p, { recursive: true, force: true });
            return { status: 204, headers: {}, body: Buffer.alloc(0) };
        case 'MOVE': {
            if (!exists) return { status: 404, headers: {}, body: Buffer.alloc(0) };
            const target = resolve(decodeURIComponent(new URL(headers.Destination).pathname));
            if (!target) return { status: 403, headers: {}, body: Buffer.alloc(0) };
            fs.mkdirSync(path.dirname(target), { recursive: true });
            fs.renameSync(p, target);
            return { status: 201, headers: {}, body: Buffer.alloc(0) };
        }
        default:
            return { status: 405, headers: {}, body: Buffer.alloc(0) };
        }
    };
}

// ---------------------------------------------------------------- fake window
function makeWindow(root, nexBase, nexMain) {
    const handle = makeServer(root);
    const logs = [];
    function Navigator() {}
    Object.defineProperty(Navigator.prototype, 'hardwareConcurrency', { configurable: true, get() { return 9; } });
    Navigator.prototype.userAgent = 'test';
    const win = {
        Navigator,
        __nexBase: nexBase,
        __nexMain: nexMain,
        location: { protocol: 'nexplay:', host: 'game-1', reload() {} },
        document: { title: 'Test' },
        screen: { width: 1024, height: 768 },
        innerWidth: 1024, innerHeight: 768, devicePixelRatio: 2,
        navigator: new Navigator(),
        webkit: { messageHandlers: { nexLog: { postMessage: (m) => logs.push(m) }, nexExit: { postMessage() {} } } },
        console, setTimeout, clearTimeout, setInterval, clearInterval, setImmediate, queueMicrotask,
        TextDecoder, TextEncoder, URL, URLSearchParams, Proxy, Promise, Uint8Array, ArrayBuffer, DataView,
        crypto: { getRandomValues: (a) => require('crypto').webcrypto.getRandomValues(a) },
        performance: { now: () => Number(process.hrtime.bigint() / 1000n) / 1000 },
        btoa: (s) => Buffer.from(s, 'latin1').toString('base64'),
        atob: (s) => Buffer.from(s, 'base64').toString('latin1'),
    };
    class XHR {
        constructor() { this.headers = {}; this.status = 0; this.responseText = ''; this._binary = false; this._resp = {}; }
        open(method, url, async) { if (async !== false) throw new Error('test XHR is sync only'); this.method = method; this.url = url; }
        overrideMimeType(t) { this._binary = /x-user-defined/.test(t); }
        setRequestHeader(k, v) { this.headers[k] = v; }
        send(body) {
            let b = null;
            if (typeof body === 'string') b = Buffer.from(body, 'utf8');
            else if (body && ArrayBuffer.isView(body)) b = Buffer.from(body.buffer, body.byteOffset, body.byteLength);
            else if (body instanceof ArrayBuffer) b = Buffer.from(body);
            const r = handle(this.method, this.url, this.headers, b);
            this.status = r.status;
            this._resp = r.headers;
            // x-user-defined: bytes 0x80-0xFF become U+F780-U+F7FF, as in WebKit.
            this.responseText = this._binary
                ? Array.from(r.body, (c) => String.fromCharCode(c < 0x80 ? c : 0xf700 + c)).join('')
                : r.body.toString('utf8');
        }
        getResponseHeader(k) { return this._resp[k] === undefined ? null : this._resp[k]; }
    }
    win.XMLHttpRequest = XHR;
    win.window = win;
    win.self = win;
    win.globalThis = win;
    return { win, logs };
}

// ---------------------------------------------------------------- checks
let failures = 0, passes = 0;
function check(name, fn) {
    try {
        const r = fn();
        if (r === false) throw new Error('returned false');
        passes++;
    } catch (e) {
        failures++;
        console.log('FAIL ' + name + ': ' + (e && e.stack ? e.stack.split('\n').slice(0, 3).join(' | ') : e));
    }
}
function eq(a, b) { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error('expected ' + JSON.stringify(b) + ' got ' + JSON.stringify(a)); return true; }
function throwsCode(fn, code) { try { fn(); } catch (e) { if (code && e.code !== code) throw new Error('code ' + e.code + ' != ' + code); return true; } throw new Error('did not throw'); }

const root = makeGame();
const { win, logs } = makeWindow(root, '/Game/data', '/www/index.html');
const context = vm.createContext(win);
vm.runInContext(shimBody, context, { filename: 'nwshim.js' });
const run = (code) => vm.runInContext(code, context);

// Basics MV/MZ rely on (must keep working).
check('Utils.isNwjs condition', () => run("typeof require === 'function' && typeof process === 'object'"));
check('process.versions has no node', () => run('process.versions.node') === undefined);
check('page require has no main (Text2Frame CLI check)', () => eq(run("typeof require !== 'undefined' && typeof require.main !== 'undefined' && require.main === module"), false));
check('mainModule is the page', () => eq(run('process.mainModule.filename'), '/www/index.html'));
check('MV save dir = www/save', () => eq(run("require('path').join(require('path').dirname(process.mainModule.filename), 'save/')"), '/www/save/'));
check('read MV save', () => eq(run("require('fs').readFileSync('/www/save/global.rpgsave', { encoding: 'utf8' })"), 'SAVEDATA'));
check('write + read save', () => eq(run("var f=require('fs'); f.writeFileSync('/www/save/file1.rpgsave','abc'); f.readFileSync('/www/save/file1.rpgsave','utf8')"), 'abc'));
check('write stream closed with close() reaches the disk (FastCutIns)', () => { run("var w=require('fs').createWriteStream('/www/img/sheet.png'); w.write(new Uint8Array([137,80,78,71])); w.write(new Uint8Array([13,10])); w.close();"); return eq(fs.readFileSync(path.join(root, 'Game/data/www/img/sheet.png')).length, 6); });
check('save written on disk', () => fs.readFileSync(path.join(root, 'Game/data/www/save/file1.rpgsave'), 'utf8') === 'abc');
check('existsSync', () => run("require('fs').existsSync('/www/save/global.rpgsave') && !require('fs').existsSync('/www/save/nope')"));
check('unlinkSync', () => run("var f=require('fs'); f.unlinkSync('/www/save/file1.rpgsave'); !f.existsSync('/www/save/file1.rpgsave')"));
check('mkdirSync + readdirSync', () => eq(run("var f=require('fs'); f.mkdirSync('/www/save/sub'); f.writeFileSync('/www/save/sub/x','1'); f.readdirSync('/www/save/sub')"), ['x']));
check('renameSync', () => run("var f=require('fs'); f.renameSync('/www/save/sub/x','/www/save/sub/y'); f.existsSync('/www/save/sub/y') && !f.existsSync('/www/save/sub/x')"));
check('statSync dir/file', () => run("var f=require('fs'); f.statSync('/www/save').isDirectory() && f.statSync('/www/save/global.rpgsave').isFile()"));

// 9.1.3: working folder is the package.json folder.
check('relative read lng.txt', () => eq(run("require('fs').readFileSync('lng.txt','utf8')"), 'en'));

// 9.2.0: things NW.js games do that failed before.
check('Windows backslash path', () => eq(run("require('fs').readFileSync('www\\\\js\\\\plugins.js','utf8')"), 'var $plugins = [];'));
check('Windows drive path', () => run("require('fs').existsSync('C:\\\\www\\\\save\\\\global.rpgsave')"));
check('case-insensitive name', () => run("require('fs').existsSync('/WWW/IMG/pictures/title.PNG')"));
check('NFC name for NFD folder', () => run("require('fs').existsSync('/www/img/ギャラリー/a.png')"));
check('Japanese file name', () => eq(run("JSON.parse(require('fs').readFileSync('/www/data/日本語.json','utf8')).jp"), true));
check('BOM stripped for utf8 text', () => eq(run("JSON.parse(require('fs').readFileSync('/www/data/System.json','utf8')).gameTitle"), 'BOM'));
check('binary read exact bytes', () => eq(run("Array.from(require('fs').readFileSync('/www/img/pictures/Title.png'))"), [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 255, 128]));
check('Buffer global', () => run("typeof Buffer === 'function' && Buffer.isBuffer(require('fs').readFileSync('lng.txt'))"));
check('Buffer base64 round trip', () => eq(run("Buffer.from(Buffer.from('héllo').toString('base64'), 'base64').toString()"), 'héllo'));
check('Buffer hex', () => eq(run("Buffer.from('ff00', 'hex').toString('hex')"), 'ff00'));
check('Buffer concat/alloc', () => eq(run("Buffer.concat([Buffer.from('ab'), Buffer.alloc(2, 'c')]).toString()"), 'abcc'));
check('Buffer byteLength', () => eq(run("Buffer.byteLength('日本')"), 6));
check('Buffer slice is Buffer', () => eq(run("Buffer.from('abcdef').slice(1,3).toString()"), 'bc'));
check('readFileSync().toString() utf8', () => eq(run("require('fs').readFileSync('lng.txt').toString()"), 'en'));
check('readFileSync base64', () => eq(run("require('fs').readFileSync('lng.txt','base64')"), Buffer.from('en').toString('base64')));
check('writeFileSync Buffer', () => eq(run("var f=require('fs'); f.writeFileSync('/www/save/bin', Buffer.from([1,2,255])); Array.from(f.readFileSync('/www/save/bin'))"), [1, 2, 255]));
check('writeFileSync base64 encoding', () => eq(run("var f=require('fs'); f.writeFileSync('/www/save/b64', Buffer.from('hi').toString('base64'), 'base64'); f.readFileSync('/www/save/b64','utf8')"), 'hi'));
check('appendFileSync', () => eq(run("var f=require('fs'); f.writeFileSync('/www/save/log','a'); f.appendFileSync('/www/save/log','b'); f.readFileSync('/www/save/log','utf8')"), 'ab'));
check('accessSync throws ENOENT', () => run("try { require('fs').accessSync('/nope'); false } catch (e) { e.code === 'ENOENT' }"));
check('statSync throwIfNoEntry false', () => run("require('fs').statSync('/nope', { throwIfNoEntry: false }) === undefined"));
check('stat after readdir uses the listing', () => run("var f=require('fs'); f.readdirSync('/www'); var s=f.statSync('/www/index.html'); s.isFile() && s.size > 0"));
check('write after readdir is seen by stat', () => run("var f=require('fs'); f.mkdirSync('/www/save/l2'); f.writeFileSync('/www/save/l2/a','12'); f.readdirSync('/www/save/l2'); f.writeFileSync('/www/save/l2/a','12345'); f.statSync('/www/save/l2/a').size === 5"));
check('existsSync answers from a folder listing', () => run("var f=require('fs'); f.mkdirSync('/www/save/l3'); ['a','b','c','d'].forEach(function(n){f.writeFileSync('/www/save/l3/'+n,'x');}); var r=[f.existsSync('/www/save/l3/a'),f.existsSync('/www/save/l3/b'),f.existsSync('/www/save/l3/c'),f.existsSync('/www/save/l3/D'),f.existsSync('/www/save/l3/zz'),f.existsSync('/www/save/l3')]; JSON.stringify(r)==='[true,true,true,true,false,true]'"));
check('missing file in a listed folder throws ENOENT', () => run("var f=require('fs'); f.existsSync('/www/save/l3/q1'); f.existsSync('/www/save/l3/q2'); f.existsSync('/www/save/l3/q3'); try { f.statSync('/www/save/l3/q4'); false } catch (e) { e.code==='ENOENT' }"));
check('file written after a listing is found', () => run("var f=require('fs'); f.existsSync('/www/save/l3/a'); f.existsSync('/www/save/l3/b'); f.existsSync('/www/save/l3/c'); f.writeFileSync('/www/save/l3/new','1'); f.existsSync('/www/save/l3/new')"));
check('page sees every core (10.5.8: no cap)', () => run("navigator.hardwareConcurrency === 9 && require('os').cpus().length === 9"));
check('readdir withFileTypes', () => run("var d=require('fs').readdirSync('/www', { withFileTypes: true }); d.some(function(e){return e.name==='js' && e.isDirectory();}) && d.some(function(e){return e.name==='index.html' && e.isFile();})"));
check('mkdirSync recursive', () => run("var f=require('fs'); f.mkdirSync('/www/save/a/b/c', { recursive: true }); f.statSync('/www/save/a/b/c').isDirectory()"));
check('rmSync recursive force', () => run("var f=require('fs'); f.rmSync('/www/save/a', { recursive: true, force: true }); f.rmSync('/www/save/missing', { force: true }); !f.existsSync('/www/save/a')"));
check('realpathSync', () => eq(run("require('fs').realpathSync('www/../www/js')"), '/www/js'));
check('fs.constants', () => run("require('fs').constants.F_OK === 0"));
check('open/write/read/close handles', () => eq(run("var f=require('fs'); var fd=f.openSync('/www/save/h','w'); f.writeSync(fd,'hello'); f.closeSync(fd); var fd2=f.openSync('/www/save/h','r'); var b=Buffer.alloc(5); var n=f.readSync(fd2,b,0,5,0); f.closeSync(fd2); n + ':' + b.toString()"), '5:hello'));
check('fs.promises', () => run("typeof require('fs').promises.readFile === 'function' && typeof require('fs/promises').writeFile === 'function'"));
check('watch is harmless', () => run("var w=require('fs').watch('/www', function(){}); typeof w.close === 'function'"));
check('path.win32 / parse / format', () => eq(run("var p=require('path'); [p.win32.join('a','b'), p.parse('/x/y.txt').name, p.format({dir:'/x', base:'y.txt'})]"), ['a/b', 'y', '/x/y.txt']));
check('path.join backslashes', () => eq(run("require('path').join('www\\\\img', 'pictures\\\\x.png')"), 'www/img/pictures/x.png'));
check('path.resolve relative to cwd', () => eq(run("require('path').resolve('save')"), '/save'));
check('process.chdir/cwd', () => eq(run("process.chdir('www'); var c=process.cwd(); process.chdir('/'); c"), '/www'));
check('process.env Windows folders', () => run("typeof process.env.APPDATA === 'string' && typeof process.env.LOCALAPPDATA === 'string' && process.env.USERPROFILE === '/'"));
check('APPDATA save path works', () => eq(run("var f=require('fs'),p=require('path'); var d=p.join(process.env.APPDATA,'MyGame'); f.mkdirSync(d,{recursive:true}); f.writeFileSync(p.join(d,'s.dat'),'x'); f.readFileSync(p.join(d,'s.dat'),'utf8')"), 'x'));
check('process.hrtime/memoryUsage/uptime', () => run("Array.isArray(process.hrtime()) && typeof process.hrtime.bigint() === 'bigint' && process.memoryUsage().heapUsed >= 0 && process.uptime() >= 0"));
check('process.stdout.write', () => run("process.stdout.write('x'); true"));
check('process.version string', () => run("typeof process.version === 'string'"));
check('process.nextTick args', () => run("var got; process.nextTick(function(a){ got=a; }, 7); true"));
check('global', () => run('global === window'));
check('os module', () => run("var o=require('os'); o.platform() && o.EOL && o.cpus().length > 0 && o.totalmem() > 0 && typeof o.hostname() === 'string'"));

// require: the game's own modules.
check('require relative js', () => eq(run("require('./www/js/libs/helper.js').add(2,3)"), 5));
check('require without extension', () => eq(run("require('./www/js/libs/helper').add(1,1)"), 2));
check('module __dirname', () => eq(run("require('./www/js/libs/helper').dir"), '/www/js/libs'));
check('require json', () => eq(run("require('./www/js/libs/data.json').answer"), 42));
check('require folder index', () => eq(run("require('./www/js/libs/folder')"), 'index'));
check('require node_modules main', () => eq(run("require('leftpad')('x', 3)"), '  x'));
check('require cache', () => run("require('./www/js/libs/helper.js') === require('./www/js/libs/helper')"));
check('circular require', () => eq(run("var a=require('./www/js/libs/cycle_a.js'); [a.name, a.fromB]"), ['a', 'b']));
check('require.resolve', () => eq(run("require.resolve('./www/js/libs/helper')"), '/www/js/libs/helper.js'));
check('missing module throws MODULE_NOT_FOUND', () => run("try { require('not-a-real-module'); false } catch (e) { e.code === 'MODULE_NOT_FOUND' }"));
check('node: prefix', () => run("require('node:fs') === require('fs')"));

// Built-in modules.
check('events', () => eq(run("var E=require('events'); var e=new E(); var n=0; e.on('a',function(x){n+=x;}); e.once('a',function(x){n+=10*x;}); e.emit('a',1); e.emit('a',1); n"), 12));
check('events class extends', () => run("var E=require('events').EventEmitter; class X extends E {}; var x=new X(); var ok=false; x.on('y',function(){ok=true;}); x.emit('y'); ok"));
check('util.format/inherits/promisify', () => eq(run("var u=require('util'); function A(){}; u.inherits(A, require('events')); [u.format('%s=%d','a',2), typeof new A().on, typeof u.promisify(function(cb){cb(null,1)})]"), ['a=2', 'function', 'function']));
check('crypto md5/sha1/sha256', () => eq(run("var c=require('crypto'); [c.createHash('md5').update('abc').digest('hex'), c.createHash('sha1').update('abc').digest('hex'), c.createHash('sha256').update('abc').digest('hex')]"),
    ['900150983cd24fb0d6963f7d28e17f72', 'a9993e364706816aba3e25717850c26c9cd0d89d', 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad']));
check('crypto randomBytes', () => eq(run("require('crypto').randomBytes(8).length"), 8));
check('url / querystring', () => eq(run("[require('url').parse('http://a/b?c=1').pathname, require('querystring').parse('a=1&b=2').b]"), ['/b', '2']));
check('string_decoder', () => eq(run("new (require('string_decoder').StringDecoder)('utf8').write(Buffer.from('ok'))"), 'ok'));
check('assert', () => run("var a=require('assert'); a(true); a.equal(1,1); try { a.strictEqual(1,2); false } catch (e) { true }"));
check('stand-in modules never throw', () => run("var cp=require('child_process'); cp.exec('x', function(){}); var z=require('zlib'); require('http').createServer(); var S=require('stream').Transform; class T extends S {}; new T(); true"));
check('stand-in logged', () => logs.some((l) => /child_process/.test(l)));
check('greenworks still stubbed', () => run("require('./greenworks').initAPI() === true && require('greenworks.js').isSteamRunning()"));
check('native Steam add-on gets the Steam stand-in', () => run("var m=require('./lib/steam_api.node'); m.initAPI() === true"));
check('other native add-on is a stand-in', () => run("var m=require('./lib/discord.node'); m.connect(); true"));

// NW.js API.
check('nw.App.manifest from package.json', () => eq(run('nw.App.manifest.name'), 'yarisute'));
check('nw.Window.get().on', () => run("nw.Window.get().on('close', function(){}); true"));
check('nw.gui', () => run("require('nw.gui').Window.get() && true"));
check('unknown nw API is quiet', () => run("nw.Window.get().setShadow(true); new nw.Tray({}); true"));

// Shim in the entry folder itself (standard MV game without www/) keeps old paths.
{
    const r2 = makeGame();
    const w2 = makeWindow(r2, '/Game/data/www', '/index.html').win;
    const c2 = vm.createContext(w2);
    vm.runInContext(shimBody, c2, { filename: 'nwshim2.js' });
    check('plain MV: save dir = save/', () => eq(vm.runInContext("require('path').join(require('path').dirname(process.mainModule.filename), 'save/')", c2), '/save/'));
    check('plain MV: reads js/plugins.js', () => eq(vm.runInContext("require('fs').readFileSync('js/plugins.js','utf8')", c2), 'var $plugins = [];'));
    check('plain MV: manifest missing is empty object', () => vm.runInContext("typeof nw.App.manifest === 'object'", c2));
}

// Real engine code: RPG Maker MV's StorageManager (MIT corescript, github.com/rpgtkoolmv/corescript) saving through
// the shim. Point MV_CORESCRIPT at a clone of that repo to run these; they are skipped otherwise.
const corescript = process.env.MV_CORESCRIPT;
if (corescript && fs.existsSync(path.join(corescript, 'js/rpg_managers/StorageManager.js'))) {
    const load = (rel) => vm.runInContext(fs.readFileSync(path.join(corescript, rel), 'utf8'), context, { filename: rel });
    win.localStorage = { getItem() { return null; }, setItem() {}, removeItem() {} };
    load('js/libs/lz-string.js');
    load('js/rpg_core/JsExtensions.js');
    load('js/rpg_core/Utils.js');
    load('js/rpg_managers/StorageManager.js');
    check('MV: Utils.isNwjs()', () => run('Utils.isNwjs()'));
    check('MV: local mode', () => run('StorageManager.isLocalMode()'));
    check('MV: save dir is www/save', () => eq(run('StorageManager.localFileDirectoryPath()'), '/www/save/'));
    check('MV: save + load', () => eq(run("StorageManager.save(3, '{\"x\":1}'); StorageManager.load(3)"), '{"x":1}'));
    check('MV: save file on disk', () => fs.existsSync(path.join(root, 'Game/data/www/save/file3.rpgsave')));
    check('MV: exists', () => run('StorageManager.exists(3) && !StorageManager.exists(9)'));
    check('MV: backup + restore', () => eq(run("StorageManager.backup(3); StorageManager.save(3, 'broken'); StorageManager.restoreBackup(3); StorageManager.load(3)"), '{"x":1}'));
    check('MV: remove', () => run('StorageManager.remove(3); !StorageManager.exists(3)'));
} else {
    console.log('(MV corescript checks skipped: set MV_CORESCRIPT to a clone of github.com/rpgtkoolmv/corescript)');
}

fs.rmSync(root, { recursive: true, force: true });
console.log((failures ? 'FAILED' : 'OK') + ': ' + passes + ' passed, ' + failures + ' failed');
process.exit(failures ? 1 : 0);
