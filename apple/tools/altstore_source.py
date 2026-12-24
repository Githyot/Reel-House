#!/usr/bin/env python3
"""Write the iPhone app's repository (an AltStore-format "source", apps.json) from a built .ipa.

HP 2026-12-19: a repository to paste in FlareStore (Repos > Add Repository) so the iPhone finds and updates ReelHouse
by itself. FlareStore, AltStore, SideStore, Feather and ESign all read this format. apple.yml runs this after every
green main build and puts apps.json next to ReelHouse.ipa on the ios-latest pre-release and on the "flarestore" branch.
The address to paste is the raw one (FlareStore treats any github.com address as a GitHub repository, not a source):
https://raw.githubusercontent.com/Githyot/Reel-House/flarestore/apps.json

Usage: altstore_source.py <app.ipa> <download URL> <icon URL> <commit> > apps.json
Version, bundle id and minimum iOS come from the app's own Info.plist, so the store compares the same numbers the
installed app carries (apple.yml stamps 1.0.<run number> on every build).
"""
import datetime
import json
import os
import plistlib
import re
import sys
import zipfile

TINT = "E8A33D"  # the popcorn yellow of the app icon


def app_info(ipa):
    with zipfile.ZipFile(ipa) as z:
        names = [n for n in z.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
        if not names:
            sys.exit(f"{ipa}: no Payload/*.app/Info.plist")
        return plistlib.loads(z.read(names[0]))


def main():
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    ipa, download, icon, commit = sys.argv[1:]
    info = app_info(ipa)
    version = info["CFBundleShortVersionString"]
    build = str(info.get("CFBundleVersion", version))
    now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")
    privacy = {k: v for k, v in sorted(info.items()) if k.startswith("NS") and k.endswith("UsageDescription")}
    notes = f"Build automática da main (commit {commit[:7]})."
    description = (
        "Veja séries, filmes, anime, mangá e novels enquanto estuda o idioma que você escolher, com a Arara "
        "acompanhando. Sem fontes pré-instaladas: você adiciona as suas extensões."
    )
    entry = {
        "version": version,
        "buildVersion": build,
        "date": now,
        "localizedDescription": notes,
        "downloadURL": download,
        "size": os.path.getsize(ipa),
    }
    if info.get("MinimumOSVersion"):
        entry["minOSVersion"] = info["MinimumOSVersion"]
    app = {
        "name": info.get("CFBundleDisplayName") or info.get("CFBundleName") or "ReelHouse",
        "bundleIdentifier": info["CFBundleIdentifier"],
        "developerName": "Githyot",
        "subtitle": "Assistir e ler estudando",
        "localizedDescription": description,
        "iconURL": icon,
        "tintColor": TINT,
        "category": "entertainment",
        "screenshots": [],
        "versions": [entry],
        "appPermissions": {"entitlements": [], "privacy": privacy},
        # older readers (AltStore 1.x format) look only at these
        "version": version,
        "versionDate": now,
        "versionDescription": notes,
        "downloadURL": download,
        "size": entry["size"],
    }
    source = {
        "name": "ReelHouse",
        "identifier": "org.reelhouse.source",
        "subtitle": "O app do iPhone do ReelHouse",
        "description": description,
        "iconURL": icon,
        "website": "https://github.com/Githyot/Reel-House",
        "tintColor": TINT,
        "featuredApps": [app["bundleIdentifier"]],
        "apps": [app],
        "news": [],
    }
    json.dump(source, sys.stdout, ensure_ascii=False, indent=2)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
