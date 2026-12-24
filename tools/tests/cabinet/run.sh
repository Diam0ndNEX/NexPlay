#!/bin/bash
# The cabinet reader (NexPlay/Cabinet) on Linux: self-extracting .exe files built from libarchive's test cabinets, with a decoy
# before the real one as in RPG Maker's stub. bash tools/tests/cabinet/run.sh <libarchive checkout>
set -euo pipefail
cd "$(dirname "$0")/../../.."; ARCHIVE="$1"; W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
for f in NexPlay/Cabinet/*.c; do clang -c -O1 -fsanitize=address -Wall -Wno-unused -o "$W/$(basename "$f" .c).o" "$f"; done
swiftc -swift-version 5 -parse-as-library -sanitize=address -import-objc-header NexPlay/Cabinet/NexCab.h -o "$W/t" tools/tests/cabinet/CabinetTest.swift NexPlay/Cabinet/CabinetExtractor.swift "$W"/*.o
python3 - "$ARCHIVE" "$W" <<'P'
import binascii, sys, glob, os, struct
src, w = sys.argv[1:]
def uu(name):
    out = b''
    for line in open(f'{src}/libarchive/test/{name}.uu', 'rb').read().split(b'\n')[1:]:
        if line.strip() in (b'end', b'`', b''): continue
        try: out += binascii.a2b_uu(line)
        except binascii.Error: out += binascii.a2b_uu(line[:1 + (((line[0]-32)&63)+2)//3*4])
    return out
stub = b'MZ' + b'\x90'*3000 + b'MSCF\0\0\0\0' + b'fake'*20
for n in ['cab_1', 'cab_2', 'cab_3', 'cab_filename_cp932', 'cab_lzx_e8']:
    data = uu('test_read_format_%s.cab' % n)
    size = struct.unpack('<I', data[8:12])[0]
    pad = stub if size > 2*len(stub) else b'MZ' + b'MSCF\0\0\0\0'
    open(f'{w}/{n}.exe', 'wb').write(pad + data)
data = uu('test_read_format_cab_2.cab')
open(f'{w}/cut.exe', 'wb').write(b'MZ' + data[:len(data)*2//3])
open(f'{w}/plain.exe', 'wb').write(b'MZ' + os.urandom(3 << 20))
open(f'{w}/small.exe', 'wb').write(b'MZ' + os.urandom(1 << 20) + data)
P
for f in "$W"/*.exe; do n="$(basename "$f" .exe)"; mkdir "$W/$n"; echo "$n: $("$W/t" "$f" "$W/$n" 2>&1 | head -4) ($(find "$W/$n" -type f | wc -l) files, $(find "$W/$n" -type f -exec cat {} + | md5sum | cut -c1-8))"; done
echo "stopped: $("$W/t" "$W/cab_2.exe" "$W/cab_2" stop)"
