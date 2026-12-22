#!/usr/bin/env python3
"""11.0.0: the newest changelog entry as Markdown for the GitHub release (build_app.sh writes build/release-notes.md)."""
import os, re, sys

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
text = open(os.path.join(root, "docs", "CHANGELOG.md"), encoding="utf-8").read()
match = re.search(r"^\*\*(\d+\.\d+\.\d+): (.*?)\*\*\s*$", text, re.M | re.S)
out = "NexPlay\n" if not match else f"## NexPlay {match.group(1)}\n\n{match.group(2).strip()}\n"
out += "\nUnsigned IPA: sign it with your own certificate, or update through the FlareStore source.\n"
os.makedirs(os.path.dirname(sys.argv[1]) or ".", exist_ok=True)
open(sys.argv[1], "w", encoding="utf-8").write(out)
