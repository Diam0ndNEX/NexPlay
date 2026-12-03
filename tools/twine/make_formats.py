#!/usr/bin/env python3
"""Turns Twine 2 story formats (format.js, as shipped by Twine and tweego) into the templates NexPlay bundles.

usage: make_formats.py <storyformats-folder> <out-folder>

Each format.js is `window.storyFormat({...})`; its "source" is the page with {{STORY_NAME}} and {{STORY_DATA}}.
Output: twine-format-<name>-<major>.html (the source) for every format folder found. NexPlay's TwineArchive
(TwineArchive.swift) fills them in for Twine archives, story files that have no story format of their own.
"""
import json, os, re, sys

def read_format(path):
    """name, version, proofing and source. Some formats (Harlowe 3) carry JavaScript beside the JSON, so each
    field is read on its own instead of parsing the whole object."""
    text = open(path, encoding='utf-8').read()
    decoder = json.JSONDecoder()
    data = {}
    for key in ('name', 'version', 'proofing', 'source'):
        m = re.search(r'"%s"\s*:\s*' % key, text)
        if m:
            data[key], _ = decoder.raw_decode(text[m.end():])
    return data

def main():
    src, out = sys.argv[1], sys.argv[2]
    os.makedirs(out, exist_ok=True)
    for name in sorted(os.listdir(src)):
        path = os.path.join(src, name, 'format.js')
        if not os.path.isfile(path):
            continue
        data = read_format(path)
        if data.get('proofing'):
            continue
        source = data.get('source') or ''
        if '{{STORY_DATA}}' not in source:
            print('skip %s: no {{STORY_DATA}}' % name)
            continue
        major = str(data.get('version', '1')).split('.')[0]
        fmt = re.sub(r'[^a-z0-9]', '', data['name'].lower())
        target = os.path.join(out, 'twine-format-%s-%s.html' % (fmt, major))
        with open(target, 'w', encoding='utf-8') as f:
            f.write('<!-- %s %s, story format for Twine 2 (licence: third_party/twine-formats) -->\n' % (data['name'], data['version']))
            f.write(source)
        print('%s %s -> %s (%d KB)' % (data['name'], data['version'], os.path.basename(target), os.path.getsize(target) // 1024))

if __name__ == '__main__':
    main()
