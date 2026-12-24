#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Keep the app languages offered in system settings aligned with Flutter."""

import plistlib
from pathlib import Path
from xml.etree import ElementTree

root = Path(__file__).resolve().parents[1]
expected = sorted(
    path.stem.removeprefix("app_").replace("_", "-")
    for path in (root / "lib/l10n").glob("app_*.arb")
)
with (root / "ios/Runner/Info.plist").open("rb") as file:
    ios = plistlib.load(file)["CFBundleLocalizations"]

android = root / "android/app/src/main"
ns = "{http://schemas.android.com/apk/res/android}"
app = ElementTree.parse(android / "AndroidManifest.xml").find("application")
if app.get(ns + "localeConfig") != "@xml/locales_config":
    raise SystemExit("AndroidManifest.xml must declare @xml/locales_config")
config = ElementTree.parse(android / "res/xml/locales_config.xml")
locales = [entry.attrib[ns + "name"] for entry in config.findall("locale")]
for platform, declared in [("iOS", ios), ("Android", locales)]:
    if sorted(declared) != expected:
        raise SystemExit(f"{platform} languages {declared} differ from Flutter {expected}")
