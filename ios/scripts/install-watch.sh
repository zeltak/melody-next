#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
if [[ $# != 3 ]]; then
  echo "Usage: $0 APPLE_TEAM_ID IPHONE_DEVICE_ID WATCH_UDID" >&2
  echo "A successful iPhone install does not verify a Watch install. Connect/register the Watch in Xcode first." >&2
  exit 2
fi
team_id=$1
device_id=$2
watch_id=$3
if [[ "$device_id" == "$watch_id" ]]; then
  echo "The Watch UDID must be different from the iPhone device ID." >&2
  exit 2
fi
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
xcodegen generate --spec project-watch.yml
xcodebuild -project MelodyWatch.xcodeproj -scheme 'Melody Watch' \
  -configuration Personal -destination "platform=watchOS,id=$watch_id" \
  -destination-timeout 120 -derivedDataPath build-watch -jobs 8 \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="$team_id" build
xcodebuild -project MelodyWatch.xcodeproj -scheme 'Melody Watch Companion' \
  -configuration Personal -destination 'generic/platform=iOS' \
  -derivedDataPath build-watch -jobs 8 -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$team_id" build
python3 scripts/watch_provisioning.py \
  build-watch/Build/Products/Personal-iphoneos/Melody.app "$watch_id"
xcrun devicectl device install app --device "$device_id" \
  build-watch/Build/Products/Personal-iphoneos/Melody.app --timeout 45
xcrun devicectl device install app --device "$watch_id" \
  build-watch/Build/Products/Personal-iphoneos/Melody.app/Watch/MelodyWatch.app --timeout 45
installed_apps=$(mktemp -t melody-watch-installed)
trap 'rm -f "$installed_apps"' EXIT
xcrun devicectl device info apps --device "$watch_id" \
  --filter "bundleIdentifier == 'org.zeltak.melody.ios.watchkitapp'" --json-output "$installed_apps"
python3 - "$installed_apps" <<'PY'
import json, sys
apps = json.load(open(sys.argv[1])).get("result", {}).get("apps", [])
if not any(app.get("bundleIdentifier") == "org.zeltak.melody.ios.watchkitapp" for app in apps):
    sys.exit("The Watch app is not reported as installed. Deployment is not verified.")
print("Verified Melody installed on the Watch. Open it before adding the Melody controls complication.")
PY
