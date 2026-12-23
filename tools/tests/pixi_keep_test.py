#!/usr/bin/env python3
"""12.2.3: a figure stored with cacheAsBitmap keeps all its layers after PIXI let their pictures go (pixiKeep, PageBridge.swift).
Usage: pixi_keep_test.py <pixi.js 7.4.2 build> [--old <other pixiKeep.js>]   (Playwright, WebKit and Chromium)"""
import sys, re, pathlib, io, http.server, threading, functools, tempfile, os
from playwright.sync_api import sync_playwright
root = pathlib.Path(__file__).resolve().parents[2]
s = (root/'NexPlay/PageBridge.swift').read_text()
i = s.index('static let pixiKeep = #"""') + len('static let pixiKeep = #"""')
keep = s[i:s.index('"""#', i)]
if '--old' in sys.argv: keep = open(sys.argv[sys.argv.index('--old')+1]).read()
d = tempfile.mkdtemp()
from PIL import Image
for n in range(9): Image.new('RGBA', (2048, 1024), (25*n+30, 200-20*n, 90, 255)).save(f'{d}/s{n}.png')
open(d+'/pixi.js','w').write(open(sys.argv[1]).read())
open(d+'/i.html','w').write('<!doctype html><body><script src=pixi.js></script><script>window.webkit=window.webkit||{messageHandlers:{nexLog:{postMessage(){}}}};</script><script>'+keep+'</script></body>')
class H(http.server.SimpleHTTPRequestHandler):
    def log_message(self,*a): pass
srv = http.server.ThreadingHTTPServer(('127.0.0.1',0), functools.partial(H, directory=d)); threading.Thread(target=srv.serve_forever,daemon=True).start()
JS = '''async () => {
 const wait=ms=>new Promise(r=>setTimeout(r,ms)); const app=new PIXI.Application({width:900,height:300,autoStart:false}); document.body.appendChild(app.view); const r=app.renderer; await wait(700);
 const tex=[]; for(let n=0;n<9;n++) tex.push(await PIXI.Assets.load('s'+n+'.png'));
 const out={}; let box;
 // As FastCutIns does: one missing sheet a frame is bound, then the figure is rebuilt and stored.
 async function rebuild(){ for(;;){ const t=tex.find(t=>!t.baseTexture._glTextures[r.CONTEXT_UID]); if(!t)break; r.texture.bind(t.baseTexture); r.render(app.stage); }
  if(box){box.destroy({children:true})} box=new PIXI.Container(); tex.forEach((t,n)=>{const s=new PIXI.Sprite(t);s.width=90;s.height=280;s.x=n*100;box.addChild(s)}); app.stage.addChild(box); box.cacheAsBitmap=true; r.render(app.stage); }
 function count(){ r.render(app.stage); const rt=PIXI.RenderTexture.create({width:900,height:300}); r.render(app.stage,{renderTexture:rt}); const px=r.extract.pixels(rt); let ok=0; window.seen=[]; for(let n=0;n<9;n++){const i=(150*900+n*100+45)*4; const p=[px[i],px[i+1],px[i+2],px[i+3]]; seen.push(p.join(',')); if(Math.abs(p[0]-(25*n+30))<30&&p[1]>20) ok++;} rt.destroy(true); return ok; }
 await rebuild(); out.first=count();
 for (const keep of [true,false]) { const res=[]; for(let k=0;k<6;k++){ r.textureGC.maxIdle=1; for(let f=0;f<5;f++) r.render(app.stage);
   window.__nexKeepBytes=keep?undefined:0;
   r.textureGC.count+=10; r.textureGC.run(); const gone=tex.filter(t=>!t.baseTexture._glTextures[r.CONTEXT_UID]).length; await rebuild(); for(let f=0;f<40;f++){ r.render(app.stage); await wait(16); } res.push(gone+':'+count()+(box._cacheData&&box._cacheData.sprite?'c':'live')); } out[keep?'kept':'let go']=res.join(' '); }
 return out; }'''
bad = 0
with sync_playwright() as p:
    import glob
    for name in ['webkit','chromium']:
        exe = None if os.path.exists(getattr(p,name).executable_path) else next(iter(glob.glob('/opt/pw-browsers/chromium-*/chrome-linux*/chrome')), None)
        if name=='webkit' and not os.path.exists(p.webkit.executable_path): print('webkit: not installed here'); continue
        b = getattr(p,name).launch(executable_path=exe, args=['--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader'] if name=='chromium' else []); g = b.new_page(); g.on('pageerror', lambda e: print('  page error', e))
        g.goto(f'http://127.0.0.1:{srv.server_port}/i.html'); o = g.evaluate(JS); print(name, o); print('   last colours', g.evaluate('seen.join(" | ")')); b.close()
        for v in (o['kept']+' '+o['let go']).split():
            if not v.endswith(':9c'): bad = 1
print('FAILED' if bad else 'all layers there every time'); sys.exit(bad)
