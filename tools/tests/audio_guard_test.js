// The audio guard (NexAudio.swift) must not restart a healthy context, nor restart in a loop.
const fs = require('fs'), path = require('path'), vm = require('vm'), assert = require('assert');
const swift = fs.readFileSync(path.join(__dirname, '../../NexPlay/NexAudio.swift'), 'utf8');
const start = swift.indexOf('"""', swift.indexOf('guardBody = #')) + 3;
const script = swift.slice(start, swift.indexOf('"""#', start));

let now = 0, timers = [];
function later(fn, ms, every) { timers.push({ at: now + ms, fn, every }); }
function run(ms) {
    const end = now + ms;
    for (;;) {
        timers.sort((a, b) => a.at - b.at);
        if (!timers.length || timers[0].at > end) break;
        const t = timers.shift();
        now = t.at;
        t.fn();
        if (t.every) later(t.fn, t.every, t.every);
    }
    now = end;
}
let restarts = 0, stuck = false;
class Context {
    constructor() { this.sampleRate = 48000; this.state = 'running'; this.listeners = []; this.time = 0; this.from = now; }
    get currentTime() { return stuck ? 1 : this.time + (this.state === 'running' ? (now - this.from) / 1000 : 0); }
    addEventListener(name, fn) { this.listeners.push(fn); }
    set(state) { this.time = this.currentTime; this.from = now; this.state = state; later(() => this.listeners.forEach(f => f()), 5); }
    suspend() { restarts++; later(() => this.set('suspended'), 10); return { then: (a) => later(a, 20) }; }
    resume() { later(() => this.set('running'), 30); return { catch() {} }; }
    close() {}
}
const window = { AudioContext: Context, addEventListener() {} };
vm.runInNewContext(script, {
    window, Date: { now: () => now }, console: { log() {} },
    document: { hidden: false, addEventListener() {}, querySelectorAll: () => [] },
    setInterval: (fn, ms) => later(fn, ms, ms), setTimeout: (fn, ms) => later(fn, ms),
});
new window.AudioContext();
now = 10000;

run(60000);
assert.strictEqual(restarts, 0, 'healthy sound was restarted');
for (let i = 0; i < 10; i++) { window.__nexAudioGuard.recover('Repair Sound', true); run(100); }
run(30000);
assert.strictEqual(restarts, 1, 'quick repeated repairs: ' + restarts);
restarts = 0; stuck = true;
run(50000);
assert.ok(restarts >= 1 && restarts <= 3, 'a stuck clock: ' + restarts + ' restarts');
console.log('audio guard: ok');
