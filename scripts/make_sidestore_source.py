#!/usr/bin/env python3
"""Writes the SideStore / AltStore source (source.json) from the repository's GitHub releases.

Only the newest release with a Crystall.ipa is listed: with several, SideStore could pick an old
one (it installed 1.0b1 instead of 1.0b10). Each version carries its beta number as buildVersion,
the same number the app has as CFBundleVersion, so updates compare a plain number.
Usage: make_sidestore_source.py <owner/repo> <output file>   (GITHUB_TOKEN in the environment)
"""
import json
import os
import re
import sys
import urllib.request

repo, out = sys.argv[1], sys.argv[2]
raw = f"https://raw.githubusercontent.com/{repo}/main"


def api(path):
    request = urllib.request.Request(f"https://api.github.com/repos/{repo}/{path}",
                                     headers={"Accept": "application/vnd.github+json", "User-Agent": "crystall-source"})
    token = os.environ.get("GITHUB_TOKEN")
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(request) as response:
        return json.load(response)


versions = []
for release in api("releases?per_page=100"):
    if release.get("draft"):
        continue
    ipa = next((a for a in release.get("assets", []) if a["name"] == "Crystall.ipa"), None)
    if not ipa:
        continue
    version = release["tag_name"].lstrip("v")
    beta = re.search(r"b(\d+)$", version)
    versions.append({
        "version": version,
        "buildVersion": beta.group(1) if beta else "1",
        "date": release["published_at"],
        "localizedDescription": (release.get("body") or "").strip() or release["name"],
        "downloadURL": ipa["browser_download_url"],
        "size": ipa["size"],
        "minOSVersion": "14.0",
    })
versions.sort(key=lambda v: v["date"], reverse=True)
if not versions:
    sys.exit("No release with a Crystall.ipa yet")
versions = versions[:1]

latest = versions[0]
description = ("Play Minecraft: Java Edition on iPhone and iPad. Crystall is a launcher built on Amethyst-iOS "
               "with a new Home screen, controller support everywhere, one-tap mods (Fabric API, Sodium, Iris and more) "
               "and Java that downloads by itself the first time a version needs it.\n\n"
               "Beta: things can still break. A Minecraft: Java Edition account is needed, and JIT "
               "(for example with StikDebug) for the game to run.")

app = {
    "name": "Crystall",
    "bundleIdentifier": "com.crystall.ios",
    "developerName": "Nichtpino1",
    "subtitle": "Minecraft: Java Edition launcher (beta)",
    "localizedDescription": description,
    "iconURL": f"{raw}/branding/crystall-icon.png",
    "tintColor": "#7d35bd",
    "category": "games",
    "beta": True,
    "screenshotURLs": [],
    "versions": versions,
    # The same newest version in the older single-version form, for older SideStore releases
    "version": latest["version"],
    "versionDate": latest["date"],
    "versionDescription": latest["localizedDescription"],
    "downloadURL": latest["downloadURL"],
    "size": latest["size"],
    # What the app asks for; must cover everything it is signed with (entitlements.sideload.xml)
    "appPermissions": {
        "entitlements": [
            "application-identifier",
            "get-task-allow",
            "com.apple.developer.kernel.extended-virtual-addressing",
            "com.apple.developer.kernel.increased-memory-limit",
            "com.apple.private.security.container-required",
            "com.apple.private.memorystatus",
            "jb.pmap_cs.custom_trust",
        ],
        "privacy": {
            "NSMicrophoneUsageDescription": "Crystall uses the microphone to enable support for voice chat mods.",
            "NSPhotoLibraryAddUsageDescription": "Saves the picture for a Home Screen shortcut.",
            "NSLocalNetworkUsageDescription": "Crystall uses the local network to find and communicate with AltServer and LAN servers.",
        },
    },
}

source = {
    "name": "Crystall",
    "identifier": "com.crystall.ios.source",
    "subtitle": "Minecraft: Java Edition launcher for iOS",
    "description": description,
    "iconURL": f"{raw}/branding/crystall-icon.png",
    "website": f"https://github.com/{repo}",
    "tintColor": "#7d35bd",
    "apps": [app],
    "news": [],
}

with open(out, "w", encoding="utf-8") as f:
    json.dump(source, f, indent=2, ensure_ascii=False)
    f.write("\n")
print(f"{out}: {len(versions)} version(s), newest {latest['version']}")
