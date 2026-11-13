#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
if [[ $# != 2 ]]; then
  echo "Usage: $0 APPLE_TEAM_ID IPHONE_DEVICE_ID" >&2
  exit 2
fi
team_id=$1
device_id=$2
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
xcodegen generate
xcodebuild -project Melody.xcodeproj -scheme 'Melody Personal' \
  -configuration Personal -destination 'generic/platform=iOS' \
  -derivedDataPath build -jobs 8 -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$team_id" build
xcrun devicectl device install app --device "$device_id" \
  build/Build/Products/Personal-iphoneos/Melody.app --timeout 45
echo "Installed Melody. Open it on the unlocked iPhone."
