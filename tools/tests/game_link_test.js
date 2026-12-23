// The script NexPlay puts into NW.js games while Test Link is on (NexPlay/Core/GameLinkScript.swift), run in Node.
const fs = require('fs'), os = require('os'), path = require('path'), vm = require('vm');
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'nexlink-'));
const source = fs.readFileSync(process.argv[2], 'utf8').replace(/folder = '[^']*'/, "folder = '" + dir + "'");
const window = {}; const box = vm.createContext({ require, window, setTimeout, console, Promise, JSON, String, answer: 41 });
fs.writeFileSync(dir + '/ask.json', JSON.stringify({ id: 'old', code: 'answer = 0' }));
vm.runInContext(source, box);
const wait = ms => new Promise(r => setTimeout(r, ms));
let bad = 0;
async function ask(id, code, want) {
    await wait(400);
    fs.writeFileSync(dir + '/ask.json', JSON.stringify({ id, code }));
    await wait(900);
    let got = null; try { got = JSON.parse(fs.readFileSync(dir + '/answer.json', 'utf8')); } catch (e) {}
    const ok = got && got.id === id && (want instanceof RegExp ? want.test(got.result) : got.result === want);
    console.log((ok ? 'ok   ' : 'FAIL ') + code + (ok ? '' : ' -> ' + JSON.stringify(got))); if (!ok) bad++;
}
(async () => {
    await ask('1', 'answer + 1', '42');
    await ask('2', '(async () => ({ a: [1, 2] }))()', '{"a":[1,2]}');
    await ask('3', 'nothere.x', /^error: ReferenceError/);
    process.exit(bad ? 1 : 0);
})();
