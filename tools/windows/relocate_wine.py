#!/usr/bin/env python3
# NexPlay: Wine's Windows side is built on Linux (/home/runner/...) and used on a Mac (/Users/runner/...). Its Makefiles hold the
# full path of the folder, and BCD's staging scripts run the commands they read there. Writes this machine's path into them;
# the files keep their dates, so make doesn't think they changed.
# Usage: relocate_wine.py <bcd root>
import os, re, sys
root = os.path.abspath(sys.argv[1])
total = 0
for arch in ("arm64ec", "aarch64", "i386"):
    folder = os.path.join(root, "wine", "build-" + arch)
    if not os.path.isfile(os.path.join(folder, "Makefile")):
        continue
    with open(os.path.join(folder, "Makefile"), encoding="utf-8", errors="surrogateescape") as f:
        found = re.search(r"(/[^\s'\"=]*)/wine/build-native\b", f.read())
    old = found.group(1) if found else root
    if old == root:
        continue
    for name in sorted(os.listdir(folder)):
        path = os.path.join(folder, name)
        if not os.path.isfile(path) or os.path.islink(path) or not (name.startswith("Makefile") or name.startswith("config.")):
            continue
        with open(path, encoding="utf-8", errors="surrogateescape") as f:
            text = f.read()
        if old not in text:
            continue
        info = os.stat(path)
        with open(path, "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(text.replace(old, root))
        os.utime(path, ns=(info.st_atime_ns, info.st_mtime_ns))
        total += 1
    print("wine/build-%s: %s -> %s" % (arch, old, root))
print("relocate_wine: %d file(s) changed" % total)
