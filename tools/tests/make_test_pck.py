#!/usr/bin/env python3
"""Builds a tiny Godot game pack (.pck) for the game bench, without the Godot editor.

    python3 tools/tests/make_test_pck.py <out.pck> <3.5.3|4.3|...>

The pack holds project.binary (main scene + name), a ColorRect scene and a GDScript that prints
"bench: ready" when the game runs, so the bench sees the engine really started the game.
Pack format 1 for Godot 3, format 2 for Godot 4 (same layout GodotRuntime.swift reads).
"""
import hashlib
import struct
import sys


def pascal(s):
    b = s.encode('utf-8')
    return struct.pack('<I', len(b)) + b


def variant_string(s):
    b = s.encode('utf-8')
    pad = (4 - len(b) % 4) % 4
    return struct.pack('<II', 4, len(b)) + b + b'\0' * pad


def variant_int(n):
    return struct.pack('<Ii', 2, n)


def project_binary(major):
    settings = [
        ('config_version', variant_int(5 if major >= 4 else 4)),
        ('application/config/name', variant_string('Bench Godot %d' % major)),
        ('application/run/main_scene', variant_string('res://main.tscn')),
    ]
    out = b'ECFG' + struct.pack('<I', len(settings))
    for key, value in settings:
        out += pascal(key) + struct.pack('<I', len(value)) + value
    return out


def scene(major):
    if major >= 4:
        return ('[gd_scene load_steps=2 format=3]\n\n'
                '[ext_resource type="Script" path="res://main.gd" id="1"]\n\n'
                '[node name="Root" type="ColorRect"]\n'
                'offset_right = 1152.0\noffset_bottom = 648.0\n'
                'color = Color(0.15, 0.55, 0.9, 1)\n'
                'script = ExtResource("1")\n\n'
                '[node name="Label" type="Label" parent="."]\n'
                'offset_left = 40.0\noffset_top = 40.0\noffset_right = 600.0\noffset_bottom = 120.0\n'
                'text = "NexPlay bench: Godot 4"\n').encode()
    return ('[gd_scene load_steps=2 format=2]\n\n'
            '[ext_resource path="res://main.gd" type="Script" id=1]\n\n'
            '[node name="Root" type="ColorRect"]\n'
            'margin_right = 1024.0\nmargin_bottom = 600.0\n'
            'color = Color( 0.9, 0.45, 0.15, 1 )\n'
            'script = ExtResource( 1 )\n\n'
            '[node name="Label" type="Label" parent="."]\n'
            'margin_left = 40.0\nmargin_top = 40.0\nmargin_right = 600.0\nmargin_bottom = 120.0\n'
            'text = "NexPlay bench: Godot 3"\n').encode()


# 9.13.0: `gold` is for the memory scanner test: the game copies it to window.__benchGold every half second.
SCRIPT = (b'extends ColorRect\n\n'
          b'var gold = 4242\n'
          b'var t = 0.0\n'
          b'var js = null\n\n'
          b'func _ready():\n'
          b'\tprint("bench: ready")\n'
          b'\tif Engine.has_singleton("JavaScriptBridge"):\n'
          b'\t\tjs = Engine.get_singleton("JavaScriptBridge")\n'
          b'\telif Engine.has_singleton("JavaScript"):\n'
          b'\t\tjs = Engine.get_singleton("JavaScript")\n\n'
          b'func _process(delta):\n'
          b'\tt += delta\n'
          b'\tif t > 0.5:\n'
          b'\t\tt = 0.0\n'
          b'\t\tif js:\n'
          b'\t\t\tjs.eval("window.__benchGold = %d" % gold)\n')


def build(out, version):
    parts = [int(x) for x in version.split('.')]
    while len(parts) < 3:
        parts.append(0)
    major, minor, patch = parts[:3]
    files = [('res://project.binary', project_binary(major)),
             ('res://main.tscn', scene(major)),
             ('res://main.gd', SCRIPT)]
    fmt = 2 if major >= 4 else 1

    def entry_size(path):
        b = path.encode()
        padded = len(b) + (4 - len(b) % 4) % 4
        return 4 + padded + 8 + 8 + 16 + (4 if fmt >= 2 else 0)

    header = b'GDPC' + struct.pack('<IIII', fmt, major, minor, patch)
    if fmt >= 2:
        header_len = len(header) + 4 + 8 + 16 * 4 + 4
    else:
        header_len = len(header) + 16 * 4 + 4
    directory_len = sum(entry_size(p) for p, _ in files)
    file_base = header_len + directory_len
    file_base += (16 - file_base % 16) % 16
    if fmt >= 2:
        header += struct.pack('<IQ', 0, file_base)
    header += b'\0' * 64 + struct.pack('<I', len(files))
    directory = b''
    data = b''
    for path, content in files:
        b = path.encode()
        b += b'\0' * ((4 - len(b) % 4) % 4)
        offset = len(data) if fmt >= 2 else file_base + len(data)
        directory += struct.pack('<I', len(b)) + b + struct.pack('<QQ', offset, len(content)) + hashlib.md5(content).digest()
        if fmt >= 2:
            directory += struct.pack('<I', 0)
        data += content
        data += b'\0' * ((16 - len(data) % 16) % 16)
    blob = header + directory
    blob += b'\0' * (file_base - len(blob))
    open(out, 'wb').write(blob + data)


if __name__ == '__main__':
    build(sys.argv[1], sys.argv[2])
    print('wrote', sys.argv[1])
