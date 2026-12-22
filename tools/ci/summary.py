#!/usr/bin/env python3
"""11.0.0: writes the result of a build to the run's summary page, short enough to read and copy on a phone.

    summary.py <xcodebuild.log> <ok|failed> <seconds>
On a failure: the first errors with their lines of code. On success: version, time and the slowest steps.
"""
import os, re, sys

log_path, result, seconds = sys.argv[1], sys.argv[2], int(sys.argv[3])
log = open(log_path, encoding="utf-8", errors="replace").read() if os.path.exists(log_path) else ""
root = os.getcwd() + "/"
project = open("project.yml", encoding="utf-8").read()
version = re.search(r'MARKETING_VERSION: *"([^"]+)"', project)
build = re.search(r'CURRENT_PROJECT_VERSION: *"([^"]+)"', project)
name = f"NexPlay {version.group(1) if version else '?'} ({build.group(1) if build else '?'})"
lines = []
if result == "ok":
    lines.append(f"## {name} built in {seconds // 60} min {seconds % 60} s\n")
    timing = re.findall(r"^(\w[\w ]+) \(\d+ tasks?\) \| ([\d.]+) seconds", log, re.M)
    if timing:
        lines += ["| Step | Seconds (all cores) |", "|---|---|"]
        lines += [f"| {step} | {float(time):.0f} |" for step, time in sorted(timing, key=lambda t: -float(t[1]))[:6]]
else:
    seen, errors = set(), []
    for match in re.finditer(r"^(/\S+?):(\d+):\d+: error: (.*)$|^((?:error|ld|clang|Undefined symbols).*)$", log, re.M):
        text = f"{match.group(1).replace(root, '')}:{match.group(2)}: {match.group(3)}" if match.group(1) else match.group(4)
        if text not in seen:
            seen.add(text)
            errors.append(text)
    lines.append(f"## {name} did not build\n")
    lines.append(f"{len(errors)} error{'' if len(errors) == 1 else 's'}. Copy this to Claude:\n" if errors else "No compiler error found; the end of the log:\n")
    lines += ["```", *(errors[:15] or log.splitlines()[-25:]), "```"]
text = "\n".join(lines) + "\n"
print(text)
target = os.environ.get("GITHUB_STEP_SUMMARY")
if target:
    with open(target, "a", encoding="utf-8") as f:
        f.write(text)
