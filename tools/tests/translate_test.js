// NexPlay/Core/TranslationScript.swift in Node with a small stand-in for RPG Maker.
// node tools/tests/translate_test.js NexPlay/Core/TranslationScript.swift [pieces.json of tools/tests/logic, to compare both sides]
const fs = require('fs'), vm = require('vm');
const source = fs.readFileSync(process.argv[2], 'utf8').split('#"""')[1].split('"""#')[0];
let failed = 0; const check = (ok, what) => { if (!ok) { failed++; console.log('FAIL', what); } };
function game(dict) {
  const sent = []; let clock = 0; const jobs = [];
  const box = vm.createContext({ console, sent, dict: JSON.stringify(dict), Date: { now: () => clock },
    setTimeout: (f, ms) => { jobs.push([clock + ms, f]); return jobs.length; } });
  vm.runInContext(`var window = this;
    function XMLHttpRequest() { this.open = () => {}; this.send = () => { this.status = 200; this.responseText = dict; }; }
    window.webkit = { messageHandlers: { nexTranslate: { postMessage: a => sent.push(...a) } } };
    var drawn = [];
    function Bitmap() {} Bitmap.prototype.drawText = function (t) { drawn.push(t); };
    function Window_Base() { this.contents = new Bitmap(); this.children = []; }
    Window_Base.prototype.convertEscapeCharacters = function (t) { return t; };
    Window_Base.prototype.drawText = function (t) { this.contents.drawText(t); };
    Window_Base.prototype.textWidth = t => t.length * 10; Window_Base.prototype.contentsWidth = () => 404;
    Window_Base.prototype.contentsHeight = () => 72; Window_Base.prototype.lineHeight = () => 36;
    const sub = extra => { const f = function () { Window_Base.call(this); }; f.prototype = Object.assign(Object.create(Window_Base.prototype), extra); return f; };
    var Window_Help = sub({}), Window_Menu = sub({ refresh() { this.drawText('攻撃'); } }), Window_ScrollText = sub({ startMessage() { this.started = true; } });
    var Window_Message = sub({ updateWait() { return false; }, update() { if (this.updateWait()) return; if (!this._textState) this._textState = this.convertEscapeCharacters($gameMessage.allText()); } });
    var $gameMessage = { t: '', c: [], allText() { return this.t; }, choices() { return this.c; }, isBusy() { return !!this.t || this.c.length > 0; }, scrollMode: () => false, faceName: () => '' };
    var $gameActors = { actor: n => ({ name: () => ({ 1: 'アリス' })[n] || '' }) }, $gameParty = { members: () => [] }, $gameVariables = { value: n => n * 100 };
    var TextManager = { currencyUnit: 'G' }, ImageManager = {}, SceneManager = { _scene: { children: [] } };`, box);
  vm.runInContext(source, box);
  return { box, sent, run: code => vm.runInContext(code, box), tick(ms) { const end = clock + ms;
    for (;;) { jobs.sort((a, b) => a[0] - b[0]); if (!jobs.length || jobs[0][0] > end) break; const [t, f] = jobs.shift(); clock = t; f(); } clock = end; } };
}
// Off: nothing is touched.
{ const g = game(null); check(g.run('typeof __nexTranslate') === 'undefined', 'off'); }
// A message waits for its English, then is shown wrapped, with its codes and the speaker on a line of their own.
{ const g = game({ __nexLive: '1' }); g.tick(100);
  g.run(`var m = new Window_Message(); $gameMessage.t = '\\\\C[2]アリス\\\\C[0]\\n「今日は\\\\C[1]剣\\\\C[0]を\\n買いに行こう。\\\\!」'; m.update();`);
  check(g.run('!m._textState'), 'waits'); g.tick(50);
  check(JSON.stringify(g.sent) === JSON.stringify(['アリス', '「今日は剣を買いに行こう。」']), 'asks for the sentence as one: ' + JSON.stringify(g.sent));
  g.run(`__nexAddTranslations({ 'アリス': 'Alice', '「今日は剣を買いに行こう。」': '"Let us go and buy a sword together today."' }); m.update();`);
  check(g.run('m._textState') === '\\C[2]Alice\n"Let us go and buy a sword together\ntoday."', JSON.stringify(g.run('m._textState'))); }
// No answer: shown after five seconds; the app says there is none: at once.
{ const g = game({ __nexLive: '1' }); g.tick(100);
  g.run(`var m = new Window_Message(); $gameMessage.t = '遅い'; m.update()`); g.tick(4900); g.run('m.update()'); check(g.run('!m._textState'), 'still waits');
  g.tick(200); g.run('m.update()'); check(g.run('m._textState') === '遅い', 'gives up');
  g.run(`m._textState = null; $gameMessage.t = '無理'; m.update()`); g.tick(50); g.run(`__nexNoTranslation(['無理']); m.update()`); check(g.run('m._textState') === '無理', 'no translation'); }
// Choices without a message wait too.
{ const g = game({ __nexLive: '1' }); g.tick(100); g.run(`var m = new Window_Message(); $gameMessage.c = ['はい', 'いいえ']`);
  check(g.run('m.updateWait()') === true, 'choices wait'); g.run(`__nexAddTranslations({ 'はい': 'Yes', 'いいえ': 'No' })`); check(g.run('m.updateWait()') === false, 'choices go on'); }
// Open windows are drawn again.
{ const g = game({ __nexLive: '1' }); g.tick(100); g.run(`var w = new Window_Menu(); SceneManager._scene.children.push(w); w.refresh();`); g.tick(50);
  g.run(`__nexAddTranslations({ '攻撃': 'Attack' })`); g.tick(300); check(g.run('drawn.join()') === '攻撃,Attack', g.run('drawn.join()')); }
// Descriptions wrap; one that is too long gets smaller letters. Values and names are filled in.
{ const g = game({ __nexLive: '1', '短い': 'one two three four five six seven eight nine ten', '長い': Array(24).fill('word').join(' '), 'アリスは300G持っている': 'Alice has 300 G' }); g.tick(100);
  check(g.run(`new Window_Help().convertEscapeCharacters('短い').split('\\n').length`) === 2, 'wraps'); check(g.run(`new Window_Help().convertEscapeCharacters('長い')`).startsWith('\\}'), 'smaller');
  check(g.run(`__nexTranslate('\\\\N[1]は\\\\V[3]\\\\G持っている', true)`) === 'Alice has 300 G', 'values'); check(g.run(`__nexTranslate('Hello', true)`) === 'Hello', 'English is left alone'); }
// MTool dictionaries still work line by line.
{ const g = game({ '一行目': 'First', '二行目': 'Second' }); g.tick(100); check(g.run(`__nexTranslate('\\\\C[1]一行目\\n二行目', true)`) === '\\C[1]First\nSecond', 'MTool'); }
if (process.argv[3]) { const g = game({ __nexLive: '1' });
  for (const [text, message, want] of JSON.parse(fs.readFileSync(process.argv[3], 'utf8'))) { g.box.arg = text; g.box.flag = message;
    const got = JSON.stringify(g.run('__nexPieces(arg, flag)')); check(got === JSON.stringify(want), 'both sides cut alike: ' + JSON.stringify([text, want]) + ' page: ' + got); } }
console.log(failed ? failed + ' failed' : 'ok'); process.exit(failed ? 1 : 0);
