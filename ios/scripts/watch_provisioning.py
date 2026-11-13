#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Check the actual Watch UDID before deploying an embedded companion bundle."""
import datetime
import pathlib
import plistlib
import subprocess
import sys


def validate_profile(profile, watch_udid, now=None):
    now = now or datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    if watch_udid not in profile.get("ProvisionedDevices", []):
        raise ValueError("Signing profile does not include this Watch. Register it in Xcode and rebuild for the Watch destination.")
    expiry = profile.get("ExpirationDate")
    if not isinstance(expiry, datetime.datetime) or expiry <= now:
        raise ValueError("The Watch signing profile is expired or has no expiration date. Renew it in Xcode.")


def validate_bundle(phone_app, watch_udid):
    phone_info = plistlib.loads((phone_app / "Info.plist").read_bytes())
    watches = list((phone_app / "Watch").glob("*.app"))
    if len(watches) != 1:
        raise ValueError("Expected one embedded Watch app in the iPhone bundle.")
    watch = watches[0]
    info = plistlib.loads((watch / "Info.plist").read_bytes())
    if "WatchOS" not in info.get("CFBundleSupportedPlatforms", []):
        raise ValueError("The embedded app is not a watchOS build.")
    if info.get("WKCompanionAppBundleIdentifier") != phone_info.get("CFBundleIdentifier"):
        raise ValueError("Watch app and iPhone companion identifiers do not match.")
    for bundle in [watch, *list((watch / "PlugIns").glob("*.appex"))]:
        decoded = subprocess.check_output(["security", "cms", "-D", "-i", str(bundle / "embedded.mobileprovision")])
        validate_profile(plistlib.loads(decoded), watch_udid)
    return watch


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("Usage: watch_provisioning.py IPHONE_APP_BUNDLE WATCH_UDID")
    try:
        print(validate_bundle(pathlib.Path(sys.argv[1]), sys.argv[2]))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
