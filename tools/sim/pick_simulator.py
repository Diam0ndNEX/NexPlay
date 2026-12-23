#!/usr/bin/env python3
"""NexPlay 11.2.0: prints the id of an iPhone Pro simulator of the newest iOS on this Mac (quick-test.yml, screens.yml)."""
import json
import re
import subprocess

devices = json.loads(subprocess.run(["xcrun", "simctl", "list", "devices", "available", "-j"], capture_output=True, check=True).stdout)["devices"]


def version(runtime):
    return [int(n) for n in re.findall(r"\d+", runtime.split("iOS")[-1])]


found = [(version(r), "Pro Max" not in d["name"], d["name"], d["udid"]) for r in devices if "iOS" in r
         for d in devices[r] if d["name"].startswith("iPhone") and "Pro" in d["name"]]
print(sorted(found)[-1][3])
