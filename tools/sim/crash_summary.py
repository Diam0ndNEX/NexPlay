#!/usr/bin/env python3
"""Prints the useful part of an Apple .ips crash report: exception, termination reason and the crashed thread's
frames (with image names and symbols when present). Used by tools/sim/autotest.sh."""
import json
import sys

text = open(sys.argv[1], encoding='utf-8', errors='replace').read()
head, _, body = text.partition('\n')
try:
    report = json.loads(body)
except ValueError:
    print(text[:3000])
    sys.exit(0)
images = report.get('usedImages', [])
exc = report.get('exception', {})
print('exception:', exc.get('type'), exc.get('signal'), exc.get('subtype', ''))
term = report.get('termination', {})
if term:
    print('termination:', term.get('namespace'), term.get('indicator'), (term.get('reasons') or [''])[0][:300])
asi = report.get('asi')
if asi:
    print('asi:', json.dumps(asi)[:600])
threads = report.get('threads', [])
crashed = next((t for t in threads if t.get('triggered')), threads[0] if threads else None)
if crashed:
    print('crashed thread:', crashed.get('name') or crashed.get('queue') or '?')
    for i, f in enumerate(crashed.get('frames', [])[:25]):
        img = images[f['imageIndex']]['name'] if f.get('imageIndex') is not None and f['imageIndex'] < len(images) else '?'
        print('  %2d %-28s %s' % (i, img, f.get('symbol', hex(f.get('imageOffset', 0)))))
