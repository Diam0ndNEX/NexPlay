// Node test with a fake window.
const fs = require('fs');
global.window = global;
global.document = { querySelector: () => null };
const store = {}; 
global.localStorage = { get length() { return Object.keys(store).length; }, key: i => Object.keys(store)[i], getItem: k => store[k], setItem: (k, v) => { store[k] = String(v); } };
global.setInterval = setInterval;
eval(fs.readFileSync(require('path').join(__dirname, 'webcheats.js'), 'utf8'));
// game defines globals after the cheat script
global.game = { gold: 120, hp: 30, party: [{ name: 'A', lvl: 3 }], flags: { boss: false } };
global.SugarCube = { State: { variables: { money: 500, love: 3, met: true, inv: { apples: 4 } }, temporary: {} } };
store.save1 = JSON.stringify({ coins: 77, name: 'x' });
const C = (op, a) => JSON.parse(window.__nexWC.call(op, a ? JSON.stringify(a) : ''));
const info = C('info'); console.log('engine', info.engine, info.sources.map(s => s.id + ':' + s.title));
console.log(C('list', { s: 'sc', p: [] }).rows.map(r => r.n + '=' + r.v + '/' + r.t));
console.log(C('set', { s: 'sc', p: ['money'], value: '9999' }), SugarCube.State.variables.money);
console.log(C('add', { s: 'sc', p: ['inv', 'apples'], delta: 10 }), SugarCube.State.variables.inv.apples);
console.log(C('set', { s: 'sc', p: ['met'], value: 'false' }), SugarCube.State.variables.met);
console.log('g rows', C('list', { s: 'g', p: [] }).rows.map(r => r.n));
console.log(C('set', { s: 'g', p: ['game', 'gold'], value: '5000' }), game.gold);
console.log(C('set', { s: 'ls', p: ['save1', 'coins'], value: '12345' }), store.save1);
// js scan
let r = C('jsFirst', { value: 30 }); console.log('scan 30', r.count, r.rows.map(x => x.n));
game.hp = 25; r = C('jsNext', { mode: 'exact', value: 25 }); console.log('next 25', r.count, r.rows.map(x => x.n));
console.log(C('lock', { s: r.rows[0].s, p: r.rows[0].p, on: true }));
game.hp = 1;
setTimeout(() => {
  console.log('locked hp', game.hp, C('locks').rows.map(x => x.n + '=' + x.v));
  // memory scan
  const mem = new WebAssembly.Memory({ initial: 2 });
  const dv = new DataView(mem.buffer);
  dv.setInt32(1000, 4242, true); dv.setBigInt64(2000, 4242n, true); dv.setFloat64(3000, 4242, true); dv.setFloat32(4000, 4242.3, true);
  console.log('mems', window.__nexWC.memories());
  let m = C('memFirst', { value: 4242, type: 'auto' }); console.log('mem first', m.count, m.rows.map(x => x.n + ' ' + x.t + '=' + x.v));
  dv.setInt32(1000, 4300, true);
  m = C('memNext', { mode: 'up' }); console.log('mem up', m.count, m.rows.map(x => x.n + ' ' + x.t + '=' + x.v));
  console.log(C('set', { s: 'mem', p: m.rows[0].p, value: '99999' }), dv.getInt32(1000, true));
  console.log(C('lock', { s: 'mem', p: m.rows[0].p, on: true })); dv.setInt32(1000, 5, true);
  setTimeout(() => { console.log('mem locked', dv.getInt32(1000, true)); C('unlockAll'); process.exit(0); }, 400);
}, 400);
