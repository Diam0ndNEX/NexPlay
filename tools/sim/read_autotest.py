#!/usr/bin/env python3
"""Reads an autotest run log (gh run view <id> --log > run.log): prints the [autotest] lines and writes each
NEXSHOT screenshot to <out dir>/<name>.jpg.

    python3 tools/sim/read_autotest.py run.log /tmp/shots
"""
import base64
import os
import re
import sys

log_path, out_dir = sys.argv[1], sys.argv[2]
os.makedirs(out_dir, exist_ok=True)
name, chunks = None, []
for raw in open(log_path, encoding='utf-8', errors='replace'):
    # gh prefixes every line with "<job>\t<step>\t<timestamp> ".
    line = raw.rstrip('\n').split('\t')[-1]
    line = re.sub(r'^\S+Z ', '', line, count=1)
    if line.startswith('NEXSHOT END'):
        if name is not None:
            path = os.path.join(out_dir, re.sub(r'[^A-Za-z0-9]+', '_', name).strip('_') + '.jpg')
            with open(path, 'wb') as f:
                f.write(base64.b64decode(''.join(chunks)))
            print('shot:', path)
        name, chunks = None, []
    elif line.startswith('NEXSHOT '):
        name, chunks = line[len('NEXSHOT '):].strip(), []
    elif name is not None:
        chunks.append(line.strip())
    elif '[autotest]' in line or line.startswith('    '):
        print(line)
