# Translation in the real MV and MZ engines (WebKit, free demos in /tmp/bench): waits, wraps, redraws. python3 tools/tests/translate_bench.py
import sys,json,threading,functools,http.server,time
from playwright.sync_api import sync_playwright
src=open('/home/claude/nexplay/NexPlay/Core/TranslationScript.swift',encoding='utf-8').read().split('#"""')[1].split('"""#')[0]
class H(http.server.SimpleHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_GET(self):
        if self.path.startswith('/__nex/'):
            b=b'{"__nexLive":"1"}'; self.send_response(200); self.send_header('Content-Length',str(len(b))); self.end_headers(); self.wfile.write(b); return
        super().do_GET()
def serve(d,port):
    s=http.server.ThreadingHTTPServer(('127.0.0.1',port),functools.partial(H,directory=d)); threading.Thread(target=s.serve_forever,daemon=True).start()
stub="""window.webkit=window.webkit||{};window.__sent=[];window.__delay=400;
Object.defineProperty(window,'webkit',{value:{messageHandlers:{nexTranslate:{postMessage:a=>{__sent.push(...a);setTimeout(()=>{const o={};a.forEach(k=>{if(/[\\u3041-\\u9fff]/.test(k))o[k]=window.__say?__say(k):'English for '+k.length+' letters of a text that is a good deal longer than the Japanese one was'});__nexAddTranslations(o)},__delay)}}}}});
document.addEventListener('DOMContentLoaded',()=>{"""+src+"""});"""
with sync_playwright() as p:
    b=p.webkit.launch()
    for i,(name,d) in enumerate([('MV','/tmp/bench/rmdemo/www'),('MZ','/tmp/bench/lights/CommunityLightingMZDemo')]):
        serve(d,8931+i); pg=b.new_page(viewport={'width':1000,'height':720}); errs=[]
        pg.on('pageerror',lambda e:errs.append(str(e)[:200])); 
        pg.add_init_script(stub); pg.goto(f'http://127.0.0.1:{8931+i}/index.html')
        pg.wait_for_function("typeof SceneManager!=='undefined'&&SceneManager._scene&&SceneManager._scene.constructor===Scene_Title&&SceneManager._scene.isActive()",timeout=60000)
        pg.evaluate("DataManager.setupNewGame();SceneManager.goto(Scene_Map)")
        pg.wait_for_function("SceneManager._scene.constructor===Scene_Map&&SceneManager._scene.isActive()&&SceneManager._scene._messageWindow",timeout=60000); pg.wait_for_timeout(1500)
        r=pg.evaluate("""async()=>{const o={};const m=SceneManager._scene._messageWindow;const w=ms=>new Promise(r=>setTimeout(r,ms));
          $gameMap._interpreter.clear();$gameMessage.clear();
          $gameMessage.add('\\\\C[2]\\\\N[1]\\\\C[0]');$gameMessage.add('「今日はとても\\\\C[1]良い\\\\C[0]天気なので');$gameMessage.add('一緒に町へ行こう。」');$gameMessage.setChoices&&$gameMessage.setChoices(['はい','いいえ'],0,1);
          await w(150);o.before=[m._textState&&m._textState.text,m.openness];await w(1800);o.after=m._textState?m._textState.text:'finished';o.open=m.openness;o.sent=__sent.slice();return o}""")
        print(name,json.dumps(r,ensure_ascii=False)); pg.screenshot(path=f'/tmp/trt/{name}1.png')
        r=pg.evaluate("""async()=>{const w=ms=>new Promise(r=>setTimeout(r,ms));const o={};$gameMessage.clear();__sent.length=0;
          $dataItems.length=1;for(let i=1;i<6;i++){const it=JSON.parse(JSON.stringify($dataWeapons[1]));it.id=i;it.name='薬草'+'あいうえお'[i-1];it.description='体力を少し回復する草。\\n森でよく見つかる。';it.itypeId=1;it.occasion=0;it.scope=7;it.effects=[];it.consumable=true;$dataItems.push(it);$gameParty._items[i]=3}
          SceneManager.push(Scene_Item);await w(1500);const s=SceneManager._scene;s._categoryWindow&&s._categoryWindow.active&&s.onCategoryOk&&s.onCategoryOk();s._itemWindow.select(0);await w(1800);o.sent=__sent.slice(0,12);return o}""")
        print(name,json.dumps(r,ensure_ascii=False),errs[:4]); pg.screenshot(path=f'/tmp/trt/{name}2.png'); pg.close()
    b.close()
