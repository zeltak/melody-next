#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
xcodegen generate
xcodebuild -project Melody.xcodeproj -scheme Melody -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath build -jobs 8 ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES build
printf '\nBuilt: %s/build/Build/Products/Debug-iphonesimulator/Melody.app\n' "$PWD"
