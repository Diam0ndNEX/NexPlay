#!/usr/bin/env python3
"""NexPlay game bench (9.4.0).

Starts real games in headless WebKit (Safari's engine, via Playwright) the way NexPlay's player does:
- a local server with NexSchemeHandler's rules (case- and Unicode-insensitive names, "\\" between folders,
  HEAD/GET/PUT/MKCOL/DELETE/MOVE, X-Nex-List folder listings, byte ranges, nothing outside the game folder);
- the page scripts PlayerViewController adds, taken word for word from the Swift files (same order);
- window.webkit.messageHandlers collected like the app's game log.
Then it presses keys/taps to get past the title screen and reports, per game: errors, missing files, the scene
reached (RPG Maker), whether the picture is drawn.

    pip install playwright && python3 -m playwright install webkit
    python3 tools/tests/game_bench.py /path/to/games.json [--browser webkit|chromium] [--only NAME]

games.json: [{"name": "...", "root": "/abs/game/folder", "entry": "www/index.html", "engine": "mv|mz|web|twine|tyrano|construct"}]
Exit code 0 when every game boots without NexPlay-caused errors.
"""
import argparse
import asyncio
import json
import mimetypes
import os
import re
import sys
import threading
import unicodedata
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
SRC = os.path.join(REPO, 'NexPlay')


# ------------------------------------------------------------------ page scripts from the Swift sources
def swift_raw(file, name):
    text = open(os.path.join(SRC, file), encoding='utf-8').read()
    m = re.search(r'static let ' + re.escape(name) + r' = #"""\n(.*?)\n    """#', text, re.S)
    if not m:
        m = re.search(r'let ' + re.escape(name) + r' = #"""\n(.*?)\n        """#', text, re.S)
    if not m:
        raise SystemExit('script %s not found in %s' % (name, file))
    body = m.group(1)
    # Swift strips the closing delimiter's indentation from every line.
    indent = 4 if '\n    """#' in m.group(0)[-9:] else 8
    return '\n'.join(line[indent:] if line.startswith(' ' * indent) else line.lstrip() for line in body.split('\n'))


def viewport(force):
    text = open(os.path.join(SRC, 'PageBridge.swift'), encoding='utf-8').read()
    m = re.search(r'static func viewport\(force: Bool\) -> String \{\n        let body = #"""\n(.*?)\n        """#', text, re.S)
    body = '\n'.join(l[8:] for l in m.group(1).split('\n'))
    return 'var FORCE = %s;\n' % ('true' if force else 'false') + body


def nw_shim(entry_folder, app_folder, page_name):
    app = app_folder if app_folder is not None else entry_folder
    if not (entry_folder == app or app == '' or entry_folder.startswith(app + '/')):
        app = entry_folder
    base = '' if app == '' else '/' + app
    inside = '' if entry_folder == app else entry_folder[(0 if app == '' else len(app) + 1):]
    main = '/' + (inside + '/' if inside else '') + page_name
    return 'window.__nexBase = %s;\nwindow.__nexMain = %s;\n' % (json.dumps(base), json.dumps(main)) + swift_raw('PageBridge.swift', 'nwShimBody')


def main_page(directory):
    try:
        main = json.load(open(os.path.join(directory, 'package.json'), encoding='utf-8-sig'))['main']
    except Exception:
        return None
    for prefix in ('app://./', 'app://', 'chrome-extension://', 'file://', './'):
        if main.startswith(prefix):
            main = main[len(prefix):]
    main = re.split(r'[?#]', main)[0].lstrip('/')
    if not main.lower().endswith(('.html', '.htm')) or '..' in main:
        return None
    page = os.path.join(directory, main)
    return page if os.path.exists(page) else None


def app_folder(root, entry_folder, page_name):
    """Python twin of NWJSApp.appFolder (FileUtils.swift)."""
    page = os.path.normpath(os.path.join(root, entry_folder, page_name)).lower()
    parts = [p for p in entry_folder.split('/') if p]
    nearest = starting = None
    while True:
        d = os.path.join(root, *parts) if parts else root
        if os.path.exists(os.path.join(d, 'package.json')):
            here = '/'.join(parts)
            if nearest is None:
                nearest = here
            m = main_page(d)
            if m and os.path.normpath(m).lower() == page:
                starting = here
        if not parts:
            break
        parts.pop()
    return starting if starting is not None else nearest if nearest is not None else entry_folder


WEBKIT_STUB = r"""
(function () {
    window.__nexMessages = [];
    var handlers = new Proxy({}, { get: function (t, name) {
        if (!t[name]) t[name] = { postMessage: function (m) { window.__nexMessages.push([String(name), typeof m === 'string' ? m : JSON.stringify(m)]); } };
        return t[name];
    } });
    window.webkit = { messageHandlers: handlers };
})();
"""


def page_scripts(game, root):
    """The scripts PlayerViewController (+ PlayerFeatures) adds, in the same order."""
    engine = game['engine']
    rpg = engine in ('mv', 'mz')
    web = engine in ('web', 'twine', 'tyrano', 'construct', 'godot', 'flash', 'renpy')
    entry = game['entry']
    folder = os.path.dirname(entry)
    page = os.path.basename(entry)
    start = [WEBKIT_STUB,
             swift_raw('PageBridge.swift', 'diagnostics'),
             "window.nexplay = Object.freeze({ version: 'bench', platform: 'ios' });",
             swift_raw('PageBridge.swift', 'keyBridge'),
             swift_raw('MouseInput.swift', 'bridge')]
    if engine == 'renpy':
        start.append(swift_raw('PageBridge.swift', 'noServiceWorker'))
    uses_nw = rpg or (engine in ('web', 'construct', 'twine', 'tyrano') and nw_page(root, entry))
    if uses_nw:
        start.append(nw_shim(folder, app_folder(root, folder, page), page))
    if rpg or web:
        start.append(viewport(rpg))
    if rpg:
        start.append("window.__nexSettings = { pixelated: false, scaling: 'fit' };\n" + swift_raw('PageBridge.swift', 'rpgRuntimeBody'))
        start.append(swift_raw('PageBridge.swift', 'rpgSpeedups'))
    end = [swift_raw('PageBridge.swift', 'noSelect')]
    if engine == 'twine':
        start.append(swift_raw('PageBridge.swift', 'tapFallback'))
    end.append(swift_raw('PageBridge.swift', 'stats'))
    # PlayerFeatures: GamePanel (power, web tools, play assist), rumble, hardware keyboard.
    start.append(swift_raw('Power.swift', 'script'))
    if engine == 'renpy':
        start.append(swift_raw('WebTools.swift', 'audioProbe'))
    else:
        start.append('window.__nexStartVolume = 1;\n' + swift_raw('WebTools.swift', 'audioBody'))
    if web:
        start.append(swift_raw('WebTools.swift', 'timeScript'))
    if rpg:
        end.append(swift_raw('PlayAssist.swift', 'script'))
    elif engine == 'twine':
        end.append(swift_raw('PlayAssist.swift', 'twineScript'))
    if engine in ('twine', 'tyrano', 'web', 'construct', 'godot', 'flash'):
        # 9.13.0: the web cheat engine (WebCheats.swift), at document start like the app.
        start.append(swift_raw('WebCheatsScript.swift', 'source'))
    start.append(swift_raw('Controllers.swift', 'rumble'))
    start.append(swift_raw('HardwareKeyboard.swift', 'dedupe'))
    return start, end


def nw_page(root, entry):
    """Game.usesNWMode for plain HTML engines: a package.json beside or above the page."""
    d = os.path.dirname(os.path.join(root, entry))
    root = os.path.abspath(root)
    for _ in range(6):
        if os.path.exists(os.path.join(d, 'package.json')):
            return True
        if os.path.abspath(d) == root:
            break
        d = os.path.dirname(d)
    return False


# ------------------------------------------------------------------ server with NexSchemeHandler's rules
def make_handler(root, virtual=None, pages=None, extra_headers=None):
    virtual = virtual or {}
    pages = pages or {}
    extra_headers = extra_headers or {}
    def norm(s):
        return unicodedata.normalize('NFC', s).lower()

    def resolve(url_path):
        cur = root
        for part in [p for p in re.split(r'[/\\]+', url_path) if p]:
            if part in ('.', '..'):
                return None
            nxt = os.path.join(cur, part)
            if not os.path.exists(nxt) and os.path.isdir(cur):
                names = os.listdir(cur)
                match = next((n for n in names if n.lower() == part.lower()), None) or \
                    next((n for n in names if norm(n) == norm(part)), None)
                if match:
                    nxt = os.path.join(cur, match)
            if os.path.exists(nxt):
                real = os.path.realpath(nxt)
                if not (real == os.path.realpath(root) or real.startswith(os.path.realpath(root) + os.sep)):
                    return None
            cur = nxt
        return cur

    class H(BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'

        def log_message(self, *a):
            pass

        def _send(self, status, headers=None, body=b''):
            self.send_response(status)
            headers = dict(headers or {})
            headers.setdefault('Content-Length', str(len(body)))
            headers.setdefault('Cache-Control', 'no-store')
            for k, v in extra_headers.items():
                headers.setdefault(k, v)
            for k, v in headers.items():
                self.send_header(k, v)
            self.end_headers()
            if self.command != 'HEAD' and body:
                self.wfile.write(body)

        def _path(self):
            url_path = urllib.parse.unquote(urllib.parse.urlsplit(self.path).path)
            for prefix, folder in virtual.items():
                if url_path == prefix and os.path.isfile(folder):
                    return folder
                if url_path.startswith(prefix) and prefix.endswith('/'):
                    return os.path.join(folder, url_path[len(prefix):])
            return resolve(url_path)

        def _body(self):
            n = int(self.headers.get('Content-Length') or 0)
            return self.rfile.read(n) if n else b''

        def do_GET(self):
            url_path = urllib.parse.unquote(urllib.parse.urlsplit(self.path).path)
            if url_path in pages:
                return self._send(200, {'Content-Type': 'text/html; charset=utf-8'}, pages[url_path])
            p = self._path()
            if p is None:
                return self._send(403)
            if not os.path.exists(p):
                return self._send(404)
            mtime = str(int(os.path.getmtime(p) * 1000))
            if os.path.isdir(p):
                if self.command == 'HEAD' or self.headers.get('X-Nex-List'):
                    names = os.listdir(p)
                    if self.headers.get('X-Nex-List') == '2':
                        def entry(n):
                            q = os.path.join(p, n)
                            d = os.path.isdir(q)
                            return [n, 'd' if d else 'f', 0 if d else os.path.getsize(q), int(os.path.getmtime(q) * 1000)]
                        names = [entry(n) for n in names]
                    body = json.dumps(names).encode()
                    return self._send(200, {'X-Nex-Kind': 'directory', 'X-Nex-Mtime': mtime,
                                            'Content-Type': 'application/json; charset=utf-8'}, body)
                p = os.path.join(p, 'index.html')
                if not os.path.exists(p):
                    return self._send(404)
            data = open(p, 'rb').read()
            ctype = mimetypes.guess_type(p)[0] or 'application/octet-stream'
            if p.endswith('.js'):
                ctype = 'text/javascript'
            if p.endswith('.wasm'):
                ctype = 'application/wasm'
            headers = {'Content-Type': ctype, 'Accept-Ranges': 'bytes', 'X-Nex-Kind': 'file', 'X-Nex-Mtime': mtime}
            status = 200
            rng = self.headers.get('Range')
            m = re.match(r'bytes=(\d*)-(\d*)', rng or '')
            if m and data:
                a = int(m.group(1)) if m.group(1) else max(0, len(data) - int(m.group(2) or 0))
                b = int(m.group(2)) if m.group(1) and m.group(2) else len(data) - 1
                b = min(b, len(data) - 1)
                if a <= b:
                    headers['Content-Range'] = 'bytes %d-%d/%d' % (a, b, len(data))
                    data = data[a:b + 1]
                    status = 206
            self._send(status, headers, data)

        do_HEAD = do_GET

        def do_PUT(self):
            p = self._path()
            body = self._body()
            if p is None:
                return self._send(403)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            open(p, 'wb').write(body)
            self._send(201)

        def do_MKCOL(self):
            p = self._path()
            if p is None:
                return self._send(403)
            os.makedirs(p, exist_ok=True)
            self._send(201)

        def do_DELETE(self):
            p = self._path()
            if p is None or os.path.realpath(p) == os.path.realpath(root):
                return self._send(403)
            if not os.path.exists(p):
                return self._send(404)
            if os.path.isdir(p):
                import shutil
                shutil.rmtree(p)
            else:
                os.remove(p)
            self._send(204)

        def do_MOVE(self):
            p = self._path()
            dest = resolve(urllib.parse.unquote(urllib.parse.urlsplit(self.headers.get('Destination', '')).path))
            if p is None or dest is None:
                return self._send(403)
            if not os.path.exists(p):
                return self._send(404)
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            os.replace(p, dest)
            self._send(201)

    return H


def serve(root, virtual=None, pages=None, extra_headers=None):
    server = ThreadingHTTPServer(('127.0.0.1', 0), make_handler(root, virtual, pages, extra_headers))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


# ------------------------------------------------------------------ run one game
def godot_launcher(pack_path, title, threads):
    """Python twin of GodotRuntime.launcherPage (GodotRuntime.swift), taken from the Swift source."""
    text = open(os.path.join(SRC, 'GodotRuntime.swift'), encoding='utf-8').read()
    m = re.search(r'let html = """\n(.*?)\n        """\n', text, re.S)
    html = '\n'.join(l[8:] for l in m.group(1).split('\n'))
    html = html.replace('\\(name)', title).replace('\\(pack)', json.dumps('/' + pack_path))
    html = html.replace('\\(argList)', '[]').replace('\\(preloadList)', '[]')
    html = html.replace('\\(threads ? "true" : "false")', 'true' if threads else 'false')
    return html.replace('\\\\n', '\\n')


def flash_launcher(movie_path, title):
    """Python twin of FlashRuntime.launcherPage (FlashRuntime.swift), taken from the Swift source."""
    text = open(os.path.join(SRC, 'FlashRuntime.swift'), encoding='utf-8').read()
    m = re.search(r'let html = """\n(.*?)\n        """\n', text, re.S)
    html = '\n'.join(l[8:] for l in m.group(1).split('\n'))
    d = os.path.dirname(movie_path)
    html = html.replace('\\(name)', title).replace('\\(movie)', json.dumps('/' + movie_path))
    html = html.replace('\\(base)', json.dumps('/' + d + '/' if d else '/'))
    return html.replace('\\\\n', '\\n')


IMAGE_EXT = {'png', 'jpg', 'jpeg', 'webp', 'avif', 'bmp', 'gif'}
AUDIO_EXT = {'wav', 'mp2', 'mp3', 'ogg', 'opus', 'flac', 'm4a', 'oga'}
VIDEO_EXT = {'webm', 'ogv', 'mp4', 'mkv', 'avi', 'm4v', 'mov', 'mpg', 'mpeg'}
PLACEHOLDER = __import__('base64').b64decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==')


def twine_playable(data):
    """Twin of TwineArchive.playablePage: (page bytes, note) or None."""
    html = data.decode('utf-8', errors='replace')
    low = html.lower()
    i = low.find('<tw-storydata')
    j = low.find('</tw-storydata>', i + 1) if i >= 0 else -1
    if i < 0 or j < 0:
        return None
    j += len('</tw-storydata>')
    if '<script' in (low[:i] + low[j:]):
        return None
    tag = html[i:html.index('>', i) + 1]
    def attr(name):
        m = re.search(r'\s' + re.escape(name) + r'\s*=\s*"([^"]*)"', tag, re.I)
        return m.group(1) if m else None
    fmt, ver = attr('format') or '', attr('format-version') or ''
    folder = os.path.join(SRC, 'TwineFormats')
    have = [n[:-5] for n in os.listdir(folder) if n.startswith('twine-format-') and n.endswith('.html')]
    want = re.sub(r'[^a-z0-9]', '', fmt.lower()) or 'harlowe'
    major = ver.split('.')[0]
    name = 'twine-format-%s-%s' % (want, major)
    if name not in have:
        same = [n for n in have if n.startswith('twine-format-%s-' % want)]
        if not same:
            return None
        name = max(same, key=lambda n: int(n.rsplit('-', 1)[1] or 0))
    source = open(os.path.join(folder, name + '.html'), encoding='utf-8').read()
    data = html[i:j]
    if not (attr('startnode') or '').strip():
        # Twin of TwineArchive.withStartPassage.
        special = {'storyinit', 'storymenu', 'storycaption', 'storybanner', 'storysubtitle', 'storyauthor',
                   'storytitle', 'storyshare', 'storysettings', 'storyinterface', 'storydata', 'storyincludes',
                   'passageready', 'passagedone', 'passageheader', 'passagefooter', 'storyreadme', 'startup',
                   'header', 'footer'}
        skip = {'script', 'stylesheet', 'widget', 'startup', 'header', 'footer', 'debug-startup'}
        named = None
        ordinary, linked = [], set()
        def unesc(t):
            return (t.replace('&lt;', '<').replace('&gt;', '>').replace('&quot;', '"').replace('&#39;', "'")
                    .replace('&apos;', "'").replace('&amp;', '&'))
        def target(inner):
            inner = inner.split('][')[0]
            if '|' in inner: return inner.rsplit('|', 1)[1].strip()
            if '->' in inner: return inner.rsplit('->', 1)[1].strip()
            if '<-' in inner: return inner.split('<-', 1)[0].strip()
            return inner.strip()
        for head, body in re.findall(r'<tw-passagedata\b([^>]*)>(.*?)</tw-passagedata>', data, re.I | re.S):
            g = lambda n: (re.search(r'\s' + n + r'\s*=\s*"([^"]*)"', ' ' + head, re.I) or [None, None])[1]
            pid, pname, tags = g('pid'), unesc(g('name') or ''), set((g('tags') or '').lower().split())
            if pid is None:
                continue
            if pname.lower() == 'start' and named is None:
                named = pid
            if pname.lower() not in special and not (tags & skip):
                ordinary.append((pid, pname))
            for inner in re.findall(r'\[\[(.*?)\]\]', unesc(body), re.S):
                linked.add(target(inner).lower())
        first = next((p for p, n in ordinary if n.lower() not in linked), ordinary[0][0] if ordinary else None)
        pick = named or first
        if pick and re.search(r'\sstartnode\s*=\s*"[^"]*"', tag, re.I):
            data = re.sub(r'\sstartnode\s*=\s*"[^"]*"', ' startnode="%s"' % pick, tag, count=1, flags=re.I) + data[len(tag):]
    page = source.replace('{{STORY_NAME}}', attr('name') or 'Story').replace('{{STORY_DATA}}', data)
    return page.encode(), 'Twine archive (%s %s): played with %s' % (fmt, ver, name)


RENPY_BUNDLED = ['7.8.7', '8.3.7', '8.5.3', '8.6.2']  # tools/renpy/runtimes.txt


def renpy_game_version(base):
    """Twin of RenPyRuntime.gameVersion: (major, minor) or None."""
    pats = [r"version\s*=\s*u?[\"'](\d+)\.(\d+)\.(\d+)", r"version_tuple\s*=\s*\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)"]
    for f in ('vc_version.py', '__init__.py'):
        try:
            text = open(os.path.join(base, 'renpy', f), encoding='utf-8', errors='replace').read()
        except OSError:
            continue
        for pat in pats:
            m = re.search(pat, text)
            if m and 5 <= int(m.group(1)) <= 9:
                return int(m.group(1)), int(m.group(2))
    lib = os.listdir(os.path.join(base, 'lib')) if os.path.isdir(os.path.join(base, 'lib')) else []
    if any(n.startswith(('py3-', 'python3')) for n in lib):
        return 8, 0
    if any(n.startswith(('py2-', 'python2', 'windows-', 'linux-', 'darwin-')) for n in lib):
        return 7, 0
    cache = os.path.join(base, 'game', 'cache')
    for n in (os.listdir(cache) if os.path.isdir(cache) else []):
        if n.startswith('bytecode'):
            digits = ''.join(c for c in n[len('bytecode'):] if c.isdigit())
            if not digits:
                return 7, 0
            py = int(digits)
            return (8, 4) if py >= 312 else (8, 0) if py >= 30 else (7, 0)
    return None


def renpy_runtime(base):
    """Twin of RenPyRuntime.runtime(for:override:)."""
    have = [tuple(int(x) for x in v.split('.')) for v in RENPY_BUNDLED]
    sevens = [v for v in have if v[0] <= 7]
    eights = [v for v in have if v[0] >= 8]
    gv = renpy_game_version(base)
    if gv is None:
        pick = max([v for v in eights if v[1] <= 3] or eights or sevens)
    elif gv[0] <= 7:
        pick = max(sevens) if sevens else min(eights)
    elif gv[1] <= 3:
        pick = max([v for v in eights if v[1] <= 3] or [min(eights)])
    else:
        # 11.1.0: the game's own minor version, else the next newer one; the newest only for games newer than all.
        near = [v for v in eights if v[1] >= max(gv[1], 4)]
        lowest = min(v[1] for v in near) if near else None
        pick = max(v for v in near if v[1] == lowest) if near else max(eights)
    return '.'.join(str(x) for x in pick)


def renpy_python(body):
    """Twin of WebTools.renpyPython."""
    indented = '\n'.join('    ' + line for line in body.split('\n'))
    return "try:\n" + indented + "\n    renpy.restart_interaction()\n    result = 'ok'\nexcept Exception as e:\n    result = \"Ren'Py: \" + str(e)\n"


def renpy_package(game_dir, engine_zip, out_zip):
    """Python twin of RenPyRuntime.package/placement (RenPyRuntime.swift): builds game.zip like the app."""
    import zipfile
    files = []
    for dirpath, dirnames, filenames in os.walk(game_dir):
        dirnames[:] = [d for d in dirnames if not d.startswith('.')]
        for f in filenames:
            if f.startswith('.'):
                continue
            full = os.path.join(dirpath, f)
            files.append((os.path.relpath(full, game_dir).replace(os.sep, '/'), full, os.path.getsize(full)))
    files.sort()
    remote = ''
    z = zipfile.ZipFile(out_zip, 'w', zipfile.ZIP_STORED)
    for rel, full, size in files:
        lower = rel.lower()
        parts = lower.split('/')
        ext = lower.rsplit('.', 1)[-1] if '.' in parts[-1] else ''
        if parts[0] in ('saves', 'tmp') or (parts[0] == 'cache' and not parts[-1].startswith('bytecode')) \
                or lower in ('log.txt', 'traceback.txt', 'errors.txt', 'files.txt'):
            continue
        if ext in VIDEO_EXT:
            remote += rel + '\nvideo -\n'
        elif ext in AUDIO_EXT and size > 256 * 1024:
            remote += rel + '\n' + ('voice -' if any('voice' in p for p in parts) else 'music -') + '\n'
        elif ext in IMAGE_EXT and parts[0] != 'gui' and size > 48 * 1024:
            from PIL import Image
            w, h = Image.open(full).size
            remote += rel + '\nimage %d,%d\n' % (w, h)
            z.writestr('_placeholders/' + rel, PLACEHOLDER)
        else:
            z.write(full, 'game/' + rel)
    folders = set()
    for rel, _, _ in files:
        parts = rel.split('/')[:-1]
        while parts:
            folders.add('/'.join(parts))
            parts.pop()
    for f in sorted(folders):
        if not f.lower().startswith('saves'):
            z.writestr(zipfile.ZipInfo('game/' + f + '/'), b'')
    z.writestr('game/renpyweb_remote_files.txt', remote)
    z.writestr('game/00nexplay_web.rpy', swift_raw('RenPyRuntime.swift', 'webCompat'))
    engine = zipfile.ZipFile(engine_zip)
    for info in engine.infolist():
        if not info.is_dir():
            z.writestr(info.filename, engine.read(info))
    z.close()


PROBE = r"""() => {
    var out = { scene: null, title: document.title, canvases: document.querySelectorAll('canvas').length };
    try { if (window.SceneManager && SceneManager._scene) out.scene = SceneManager._scene.constructor.name; } catch (e) {}
    try { if (window.TYRANO && TYRANO.kag) out.scene = 'tyrano:' + (TYRANO.kag.stat && TYRANO.kag.stat.current_scenario); } catch (e) {}
    try { if (window.SugarCube && SugarCube.State) out.scene = 'twine:' + SugarCube.State.passage; } catch (e) {}
    try { if (window.c3_runtimeInterface || window.cr_getC2Runtime) out.scene = 'construct'; } catch (e) {}
    out.messages = window.__nexMessages || [];
    return out;
}"""


def picture_drawn(png):
    """True when the screenshot has more than a handful of colours (not a black or blank screen)."""
    try:
        from PIL import Image
    except ImportError:
        return True
    img = Image.open(png).convert('RGB').resize((96, 64))
    return len(set(img.get_flattened_data() if hasattr(img, "get_flattened_data") else img.getdata())) > 12


async def run_game(pw, browser_name, game, seconds):
    root = os.path.abspath(game['root'])
    virtual, pages, extra = {}, {}, {}
    if game['engine'] == 'godot':
        # Desktop Godot game: NexPlay's launcher page + the bundled web runtime, like GodotRuntime.launch.
        import zipfile
        runtime_dir = '/tmp/bench/godot/unpacked-' + game['runtime']
        if not os.path.isdir(runtime_dir):
            zipfile.ZipFile('/tmp/bench/godot/godot-%s.zip' % game['runtime']).extractall(runtime_dir)
        virtual['/__godot/'] = runtime_dir
        pages['/__nexplay/godot.html'] = godot_launcher(game['pck'], game['name'], False).encode()
        extra = {'Cross-Origin-Opener-Policy': 'same-origin', 'Cross-Origin-Embedder-Policy': 'require-corp',
                 'Cross-Origin-Resource-Policy': 'same-origin'}
        game = dict(game, entry='__nexplay/godot.html')
    if game['engine'] == 'twine':
        # Twin of TwineArchive.fileOverride: an archive page is served inside its bundled story format.
        raw = open(os.path.join(root, game['entry']), 'rb').read()
        made = twine_playable(raw)
        # Twin of WebCheats.hookHarlowe: Harlowe's module loader reachable for the cheat engine.
        hook = lambda b: re.sub(rb'requirejs=require=([A-Za-z_$][A-Za-z0-9_$]*)=function',
                                rb'requirejs=require=\1=window.__nexHarloweRequire=function', b, count=1)
        if made:
            print('      ' + made[1])
            pages['/' + urllib.parse.quote(game['entry'])] = hook(made[0])
            pages['/' + game['entry']] = hook(made[0])
        elif b'requirejs=require=' in raw:
            pages['/' + urllib.parse.quote(game['entry'])] = hook(raw)
            pages['/' + game['entry']] = hook(raw)
    if game['engine'] == 'renpy':
        # Ren'Py: RenPyWeb from the local server, like PlayerViewController (__renpy/, __renpy/game/, game.zip).
        import zipfile
        v = game.get('runtime') or renpy_runtime(root)
        print('      ren\'py runtime: ' + v)
        web_dir = '/tmp/bench/renpy/web-' + v
        if not os.path.isdir(web_dir):
            zipfile.ZipFile('/tmp/bench/renpy/renpy-%s-web.zip' % v).extractall(web_dir)
        web = web_dir
        for d, _, names in os.walk(web_dir):
            if 'index.html' in names:
                web = d
                break
        out_zip = '/tmp/bench/renpy/game-%s.zip' % re.sub(r'[^A-Za-z0-9]', '_', game['name'])
        renpy_package(os.path.join(root, 'game'), '/tmp/bench/renpy/renpy-%s-engine.zip' % v, out_zip)
        virtual['/__renpy/game.zip'] = out_zip
        virtual['/__renpy/game/'] = os.path.join(root, 'game') + '/'
        virtual['/__renpy/'] = web + '/'
        game = dict(game, entry='__renpy/index.html')
    if game['engine'] == 'flash':
        # Flash: NexPlay's Ruffle launcher page (FlashRuntime.launcherPage) + Ruffle under __ruffle/.
        virtual['/__ruffle/'] = '/tmp/bench/ruffle/package/'
        pages['/__nexplay/flash.html'] = flash_launcher(game['swf'], game['name']).encode()
        game = dict(game, entry='__nexplay/flash.html')
    server = serve(root, virtual, pages, extra)
    port = server.server_address[1]
    browser = await getattr(pw, browser_name).launch(args=['--autoplay-policy=no-user-gesture-required'] if browser_name == 'chromium' else [])
    context = await browser.new_context(viewport={'width': 1194, 'height': 834}, device_scale_factor=2, has_touch=True)
    start, end = page_scripts(game, root)
    for s in start:
        await context.add_init_script(s)
    # 10.1.3: document-end scripts run at DOMContentLoaded like WKWebView's .atDocumentEnd, before the game's own
    # scripts have loaded (MV/MZ add theirs later). Running them after 'load' hid 10.0.3's Scene_Base-at-start bug.
    for s in end:
        await context.add_init_script("document.addEventListener('DOMContentLoaded', function () { try { (0, eval)(%s); } "
                                      "catch (e) { console.error('NexPlay end script failed: ' + e); } });" % json.dumps(s))
    page = await context.new_page()
    errors, missing, console_lines = [], [], []
    page.on('pageerror', lambda e: errors.append(str(e).split('\n')[0][:300]))
    # alert()/confirm() in a game is how SugarCube and others report a failed start.
    async def on_dialog(d):
        errors.append('dialog: ' + d.message[:300])
        await d.dismiss()
    page.on('dialog', on_dialog)
    page.on('console', lambda m: console_lines.append((m.type, m.text[:300])))
    page.on('response', lambda r: missing.append('%d %s' % (r.status, urllib.parse.unquote(r.url.split(str(port), 1)[-1])))
            if r.status >= 400 else None)
    url = 'http://127.0.0.1:%d/%s' % (port, urllib.parse.quote(game['entry']))
    try:
        await page.goto(url, wait_until='load', timeout=60000)
    except Exception as e:
        errors.append('load: ' + str(e)[:200])
    for line in [t for k, t in console_lines if 'NexPlay end script failed' in t]:
        errors.append(line)
    # Get past splash/title screens like a player: wait, tap, press Enter a few times.
    steps = max(1, int(seconds / 3))
    for i in range(steps):
        await page.wait_for_timeout(3000)
        try:
            if i in (1, 3, 5):
                await page.mouse.click(597, 417)
            if i >= 2:
                await page.keyboard.press('Enter')
        except Exception:
            pass
    # RPG Maker: start a new game, reach the map and save in slot 1 (MV: DataManager.saveGame, MZ: saveGame promise).
    if game['engine'] in ('mv', 'mz'):
        try:
            await page.evaluate("""() => { DataManager.setupNewGame(); SceneManager.goto(Scene_Map); }""")
            await page.wait_for_timeout(6000)
            saved = await page.evaluate("""async () => {
                try {
                    $gameSystem.onBeforeSave();
                    var r = DataManager.saveGame(1);
                    if (r && typeof r.then === 'function') await r;
                    return 'saved';
                } catch (e) { return 'save failed: ' + e; }
            }""")
            await page.wait_for_timeout(1500)
            save_dir = os.path.join(root, os.path.dirname(game['entry']), 'save')
            files = sorted(os.listdir(save_dir)) if os.path.isdir(save_dir) else []
            if saved != 'saved' or not any(f.startswith('file1') for f in files):
                errors.append('save: %s, save folder: %s' % (saved, files))
        except Exception as e:
            errors.append('new game: ' + str(e)[:200])
    # Steps: what the Game Panel does, run in the page like the app does (games.json "steps").
    for step in game.get('steps', []):
        try:
            if 'renpy' in step or 'renpy_value' in step:
                body = step.get('renpy')
                code = renpy_python(body) if body is not None else step['renpy_value']
                value = await page.evaluate('''async (code) => {
                    if (typeof renpy_exec !== 'function') return "Ren'Py is not running yet.";
                    return String(await renpy_exec(code));
                }''', code)
            else:
                value = await page.evaluate(step['js'])
        except Exception as error:
            value = 'exception: %s' % error
        value = str(value)
        label = step.get('name', step.get('js', step.get('renpy', step.get('renpy_value', ''))))[:60]
        print('      step %s -> %s' % (label, value[:120]))
        if 'expect' in step and step['expect'] not in value:
            errors.append('step %r gave %r, expected %r' % (label, value[:200], step['expect']))
        await page.wait_for_timeout(step.get('wait', 1000))
    probe = {}
    try:
        probe = await page.evaluate(PROBE)
    except Exception as e:
        errors.append('probe: ' + str(e)[:200])
    shot = os.path.join('/tmp/bench/shots', re.sub(r'[^A-Za-z0-9_-]', '_', game['name']) + '-' + browser_name + '.png')
    os.makedirs(os.path.dirname(shot), exist_ok=True)
    drawn = False
    try:
        await page.screenshot(path=shot)
        drawn = picture_drawn(shot)
    except Exception:
        pass
    await browser.close()
    server.shutdown()
    # Every Godot game must show it ran: the bench packs log "bench: ready",
    # real games set "ready" in games.json to a line they always print.
    # Engines that catch their own errors and show them on screen: count those as failures too.
    for marker in ('Full traceback', 'The game exited unexpectedly', 'An exception has occurred',
                   'Error loading the game', 'Godot could not start'):
        hit = next((t for _, t in console_lines if marker in t), None)
        if hit:
            errors.append('engine error: ' + hit[:200])
            break
    ready = game.get('ready', 'bench: ready' if game['engine'] == 'godot' else None)
    if ready and not any(ready in t for _, t in console_lines):
        errors.append('the game did not log %r' % ready)
    nex_log = [m for k, m in probe.get('messages', []) if k in ('nexLog',)]
    return {'name': game['name'], 'engine': game['engine'], 'errors': errors, 'missing': missing,
            'scene': probe.get('scene'), 'canvases': probe.get('canvases'), 'drawn': drawn,
            'console_errors': [t for k, t in console_lines if k == 'error'][:20],
            'nexlog': nex_log[:40], 'shot': shot}


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('games')
    ap.add_argument('--browser', default='webkit')
    ap.add_argument('--only')
    ap.add_argument('--seconds', type=int, default=21)
    ap.add_argument('--json')
    a = ap.parse_args()
    from playwright.async_api import async_playwright
    games = json.load(open(a.games))
    if a.only:
        games = [g for g in games if a.only.lower() in g['name'].lower()]
    results = []
    async with async_playwright() as pw:
        for g in games:
            r = await run_game(pw, a.browser, g, a.seconds)
            results.append(r)
            bad = r['errors'] or not r['drawn']
            print('%s %-34s %-9s scene=%s drawn=%s errors=%d missing=%d' % (
                'FAIL' if bad else 'ok  ', r['name'][:34], r['engine'], r['scene'], r['drawn'], len(r['errors']), len(r['missing'])))
            for e in r['errors'][:8]:
                print('      error: ' + e)
            for m in r['missing'][:6]:
                print('      missing: ' + m)
            for l in r['nexlog'][:12]:
                print('      log: ' + l[:200])
    if a.json:
        json.dump(results, open(a.json, 'w'), indent=1, ensure_ascii=False)
    sys.exit(0 if all(not r['errors'] and r['drawn'] for r in results) else 1)


if __name__ == '__main__':
    asyncio.run(main())
