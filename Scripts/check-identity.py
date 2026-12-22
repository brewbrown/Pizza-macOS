# SPDX-License-Identifier: MPL-2.0
"""Check both signed bundles and the public naming boundary without opening either app."""
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import unicodedata

root = Path(__file__).resolve().parents[1]
if len(sys.argv) != 3:
    sys.exit("usage: check-identity.py native-directory shortcuts-directory")


def require(condition, reason):
    if not condition:
        sys.exit(str(reason))


prior = (root / "Scripts/Migration/previous-session.txt").read_text().strip()
migration = (root / "Sources/PizzaCore/Migration/Legacy036.swift").read_text()
require(prior != "local.pizza.session" and f'"/private/var/db/{prior}"' in migration,
        "App and installer disagree on the previous session directory")
old_name = prior.split(".")[1].casefold()
for folder in ("Sources", "Native", "Scripts", "Tests", "Lab", "Resources", "Package.swift", "README.md"):
    base = root / folder
    for path in base.rglob("*") if base.is_dir() else [base]:
        if "Migration" in path.parts or "__pycache__" in path.parts or not path.is_file():
            continue
        require(old_name not in path.name.casefold(), path)
        if path.suffix == ".png" or path.name == ".DS_Store":
            continue
        text = unicodedata.normalize("NFC", path.read_text()).casefold()
        require(old_name not in text, path)

policy = (root / "Sources/PizzaCore/RecoveryPolicy.swift").read_text()
revision = int(re.search(r"static let revision = (\d+)", policy).group(1))
for folder, variant in zip(sys.argv[1:], ("native", "preview")):
    app = Path(folder) / "Pizza.app"
    contents = app / "Contents"
    for name in ("LICENSE", "BRAND.md"):
        notice = contents / "Resources" / name
        require(notice.is_file() and notice.read_bytes() == (root / name).read_bytes(),
                f"Missing or outdated notice: {notice}")
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    for key, expected in {
        "CFBundleName": "Pizza", "CFBundleDisplayName": "Pizza",
        "CFBundleIdentifier": f"local.pizza.battery.{variant}", "CFBundleExecutable": "PizzaMenu",
        "CFBundleShortVersionString": "0.9.38", "CFBundleVersion": "50",
        "CFBundleDevelopmentRegion": "en", "CFBundleLocalizations": ["en", "ko"],
        "PizzaControlProtocol": revision,
    }.items():
        require(info.get(key) == expected, f"{app}: {key} != {expected}")
    require(os.access(contents / "MacOS/PizzaMenu", os.X_OK), "Missing PizzaMenu")
    if variant == "native":
        for name in ("PizzaPower", "PizzaSession", "PizzaReturn"):
            require(os.access(contents / "Helpers" / name, os.X_OK), name)
        scripts = list((contents / "Resources/Session").glob("*.command"))
        require(scripts and all("PizzaSession" in p.read_text() for p in scripts), "Session launcher mismatch")
    require(all(old_name not in p.name.casefold() for p in contents.rglob("*")), app)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    print("PASS", variant, info["CFBundleIdentifier"], "protocol", revision)
