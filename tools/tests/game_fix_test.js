// NexPlay/Core/GameFixScript.swift in Node: measuring a text leaves no sprites behind (and destroys none: 12.3.1), drawing it keeps them.
// node tools/tests/game_fix_test.js NexPlay/Core/GameFixScript.swift
const fs = require('fs'), vm = require('vm');
const source = fs.readFileSync(process.argv[2], 'utf8').split('"""')[1];
let loaded; let destroyed = 0;
const box = vm.createContext({ setTimeout: () => 0, Object });
vm.runInContext('var window = this; window.addEventListener = (n, f) => { window.onready = f };', box);
vm.runInContext(source, box);
box.gone = () => destroyed++;
vm.runInContext(`
function Window_Base() { this._windowContentsSprite = { children: [], removeChildAt(i) { return this.children.splice(i, 1)[0]; } }; }
Window_Base.prototype.drawTextEx = function (t) { this._windowContentsSprite.children.push({ destroy: gone }); return t.length; };
Window_Base.prototype.textWidthEx = function (t) { return this.drawTextEx(t); };
function Window_Tip() { Window_Base.call(this); }
Window_Tip.prototype = Object.create(Window_Base.prototype);
Window_Tip.prototype.textWidthEx = function (t) { return Window_Base.prototype.textWidthEx.call(this, t) + 1; };
window.onready();
var w = new Window_Tip(); w.drawTextEx('kept');
var width = 0; for (var i = 0; i < 100; i++) width = w.textWidthEx('abc');
var left = w._windowContentsSprite.children.length;
var bare = Object.create(Window_Base.prototype); bare.drawTextEx = function () { return 7; }; var plain = bare.textWidthEx('x');`, box);
const ok = box.width === 4 && box.left === 1 && destroyed === 0 && box.plain === 7;
console.log(ok ? 'ok' : 'FAIL ' + JSON.stringify([box.width, box.left, destroyed, box.plain])); process.exit(ok ? 0 : 1);
