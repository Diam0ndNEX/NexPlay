// NexPlay 9.7.x: helpers Claude pastes into the Claude browser pane on the owner's PC, at
// http://127.0.0.1:8686/api/v1/docs (MobAI's local API), to drive the NexPlay simulator that
// .github/workflows/ios-share.yml shares. Paste once per page load, then e.g.:
//   await nex.claim(); await nex.launch(); await nex.list();
//   await nex.tapText('Button "Play"'); await nex.shot();   // then screenshot the pane
// Keep every call under ~40 s (the pane's script timeout is 45 s).
window.nex = (() => {
  const wait = ms => new Promise(r => setTimeout(r, ms));
  let D = null, L = null, scale = 1;
  async function api(method, path, body) {
    const r = await fetch('/api/v1/devices/' + D + path, {
      method, headers: { 'Content-Type': 'application/json', 'X-Lease-Token': L || '' },
      body: body ? JSON.stringify(body) : undefined });
    const t = await r.text();
    try { return JSON.parse(t); } catch (e) { return t; }
  }
  async function claim(name = 'NexPlay') {
    const devs = await fetch('/api/v1/devices').then(r => r.json());
    const d = devs.find(x => (x.name || '').includes(name)) || devs[0];
    if (!d) return 'no device';
    D = d.id;
    const c = await fetch('/api/v1/devices/claim', { method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ device: D, holder: 'Claude (NexPlay test)', ttlSeconds: 1800 }) }).then(r => r.json());
    L = c.leaseToken;
    await api('POST', '/bridge/start');
    return d.name;
  }
  const launch = () => api('POST', '/launch-app', { bundleId: 'com.nexplay.app' });
  async function tree() { const t = await api('GET', '/ui-tree'); return t.tree || JSON.stringify(t); }
  async function list(re = /Button|StaticText|Alert|TextField|WebView/) {
    return (await tree()).split('\n').filter(l => re.test(l))
      .map(l => l.trim()).join('\n');
  }
  async function tapText(re) {
    const line = (await tree()).split('\n').find(l => new RegExp(re).test(l));
    if (!line) return 'NOTFOUND ' + re;
    return [await api('POST', '/tap', { index: +line.match(/\[(\d+)\]/)[1] }), line.trim()];
  }
  // Draws the screen into a 560 px wide canvas at the top left; the pane shows it at 800 px.
  async function shot() {
    const j = await fetch('/api/v1/devices/' + D + '/screenshot?format=base64&inline=true',
      { headers: { 'X-Lease-Token': L } }).then(r => r.json());
    const im = new Image(); im.src = 'data:image/png;base64,' + j.data;
    await new Promise(r => im.onload = r);
    scale = Math.min(560 / im.width, 420 / im.height);
    const c = document.createElement('canvas');
    c.width = Math.round(im.width * scale); c.height = Math.round(im.height * scale);
    c.getContext('2d').drawImage(im, 0, 0, c.width, c.height);
    document.body.innerHTML = ''; document.body.style.cssText = 'margin:0;background:#222';
    c.style.cssText = 'position:fixed;left:0;top:0;width:' + c.width + 'px;height:' + c.height + 'px';
    document.body.appendChild(c);
    return [c.width, c.height];
  }
  // Tap at a point of the pane screenshot (800 px frame). Lands ~20 px low: aim a little higher.
  function stap(x, y) {
    const k = (560 / 800) / scale / 3;
    return api('POST', '/tap', { x: Math.round(x * k), y: Math.round(y * k) });
  }
  async function importURL(url) {
    await tapText('Button "Add games"'); await wait(1200);
    await tapText('Download from Link'); await wait(1200);
    await api('POST', '/type', { text: url }); await wait(500);
    await tapText('Button "Download"');
    return 'started';
  }
  return { api, claim, launch, tree, list, tapText, shot, stap, importURL, wait,
           get device() { return D; } };
})();
'ready';
