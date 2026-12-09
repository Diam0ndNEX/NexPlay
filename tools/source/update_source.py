#!/usr/bin/env python3
"""10.5.7 (10.5.10: served from releases/latest): writes the AltStore-format source (FlareStore, ESign, Feather, SideStore, ...) for NexPlay.

usage: update_source.py <source.json> <version> <build> <tag> <ipa file name> <ipa size> <date ISO>
Reads docs/CHANGELOG.md for the newest entry. Keeps the 15 newest versions, newest first, so the store
shows the update as soon as the build's release is out.
"""
import json, os, re, sys

REPO = "Diam0ndNEX/NexPlay"
SOURCE_BRANCH = "source"
RAW = f"https://raw.githubusercontent.com/{REPO}/{SOURCE_BRANCH}"


def newest_changelog(limit=600):
    try:
        root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        text = open(os.path.join(root, "docs", "CHANGELOG.md"), encoding="utf-8").read()
    except OSError:
        return ""
    m = re.search(r"^\*\*(\d+\.\d+\.\d+:.*?)\*\*\s*$", text, re.M | re.S)
    if not m:
        return ""
    entry = re.sub(r"`", "", m.group(1)).strip()
    return entry if len(entry) <= limit else entry[: limit - 1].rsplit(" ", 1)[0] + "…"


def main():
    path, version, build, tag, ipa, size, date = sys.argv[1:8]
    try:
        source = json.load(open(path, encoding="utf-8"))
    except (OSError, ValueError):
        source = {}
    old_app = (source.get("apps") or [{}])[0]
    versions = [v for v in old_app.get("versions", []) if v.get("buildVersion") != build]
    entry = {
        "version": version,
        "buildVersion": build,
        "date": date,
        "localizedDescription": newest_changelog() or f"NexPlay {version} ({build})",
        "downloadURL": f"https://github.com/{REPO}/releases/download/{tag}/{ipa}",
        "size": int(size),
        "minOSVersion": "18.0",
    }
    versions = [entry] + versions
    versions = versions[:15]
    app = {
        "name": "NexPlay",
        "bundleIdentifier": "com.nexplay.app",
        "developerName": "Diam0ndNEX",
        "subtitle": "RPG Maker and HTML5 game player",
        "localizedDescription": "Personal game player for RPG Maker MV/MZ, XP/VX/Ace, 2000/2003, HTML5, Godot, "
                                "Ren'Py, Flash, Construct, Twine, TyranoScript and Windows games.",
        "iconURL": f"{RAW}/icon.png",
        "tintColor": "#8B5CF6",
        "category": "games",
        # Old AltStore readers look at these top-level fields.
        "version": entry["version"],
        "versionDate": entry["date"],
        "versionDescription": entry["localizedDescription"],
        "downloadURL": entry["downloadURL"],
        "size": entry["size"],
        "versions": versions,
        "appPermissions": {"entitlements": [], "privacy": {}},
    }
    source = {
        "name": "NexPlay",
        "identifier": "com.nexplay.source",
        "subtitle": "Builds of NexPlay",
        # 10.5.11: back on the raw branch file. A github.com link makes FlareStore switch to its own
        # "GitHub releases" view (every release a separate app, no icon, tag as version).
        "sourceURL": f"{RAW}/source.json",
        "iconURL": f"{RAW}/icon.png",
        "website": f"https://github.com/{REPO}",
        "tintColor": "#8B5CF6",
        "apps": [app],
        "news": [],
    }
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        json.dump(source, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.replace(path + ".tmp", path)
    print(f"source: NexPlay {version} ({build}) -> {entry['downloadURL']}")


if __name__ == "__main__":
    main()
