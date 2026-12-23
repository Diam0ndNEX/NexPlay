#!/usr/bin/env python3
"""NexPlay 11.2.0: the results of a quick test as a short page (Markdown on stdout). Usage: quick_summary.py <results folder>"""
import glob
import os
import re
import sys

folder = sys.argv[1]
print("## Quick test")
for path in sorted(glob.glob(os.path.join(folder, "*.log"))):
    name = os.path.basename(path)[:-4]
    text = open(path, errors="replace").read()
    lines = [re.sub(r"^\[(checks|autotest|tour)\] ?", "", line) for line in text.splitlines()
             if re.search(r"check: (FAIL|skipped|finished|ok)|not finished|\[autotest\] (===|state|done)|CRASH|Test Case .*(passed|failed)|\.swift:\d+:\d+: error:|main thread stuck", line)]
    if name in ("compile", "prepare") and not any("error:" in line for line in lines):
        continue
    print("\n### %s\n```" % name)
    print("\n".join(line[:220] for line in lines[-70:]) or "(nothing)")
    print("```")
