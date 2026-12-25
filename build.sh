#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="build/${APP_NAME:-Shift Switcher}.app"
# Replacing a running ad-hoc bundle invalidates the identity trusted by macOS.
if /bin/ps -axo comm= | /usr/bin/grep -Fx -- "$PWD/$app/Contents/MacOS/Shift Switcher" >/dev/null; then
  echo "Stop the app or choose a different APP_NAME before rebuilding: $app" >&2
  exit 1
fi
mkdir -p build
cp Assets/typing-words.txt build/typing-words.txt
swiftc Sources/Core.swift Sources/AutomaticCorrection.swift Sources/CorrectionPreferences.swift Sources/Shortcuts.swift Sources/LicenseCore.swift Sources/Licensing.swift Tests/main.swift -o build/core-tests
build/core-tests
mkdir -p "$app/Contents/MacOS"
swiftc -O -target arm64-apple-macos13.0 Sources/Core.swift Sources/AutomaticCorrection.swift Sources/CorrectionPreferences.swift Sources/Shortcuts.swift Sources/GlobalShortcuts.swift Sources/LicenseCore.swift Sources/Licensing.swift Sources/Acceptance.swift Sources/Updater.swift Sources/Settings.swift Sources/main.swift -framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement -framework Security -framework CryptoKit -o "$app/Contents/MacOS/Shift Switcher"
cp Info.plist "$app/Contents/Info.plist"
if [ "${CANDIDATE_BUILD:-0}" = "1" ]; then
  /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier local.viktor.ShiftSwitcher.Candidate' "$app/Contents/Info.plist"
fi
mkdir -p "$app/Contents/Resources" "$app/Contents/Helpers"
clang -Wall -Wextra -Werror -O2 -target arm64-apple-macos13.0 Sources/Recovery.c -o "$app/Contents/Helpers/ShiftRecovery"
codesign --force --sign - "$app/Contents/Helpers/ShiftRecovery"
cp Assets/license-public-keys.json "$app/Contents/Resources/license-public-keys.json"
cp Assets/typing-words.txt "$app/Contents/Resources/typing-words.txt"
cp Assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
if [[ -n "${SHIFT_MAC_CODE_IDENTITY_SHA:-}" || -n "${SHIFT_MAC_CODE_KEYCHAIN:-}" ]]; then
  if [[ ! "${SHIFT_MAC_CODE_IDENTITY_SHA:-}" =~ ^[[:xdigit:]]{40}$ || ! -f "${SHIFT_MAC_CODE_KEYCHAIN:-}" ]]; then
    echo "Set a dedicated Shift Switcher signing certificate SHA-1 and keychain" >&2
    exit 1
  fi
  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
  codesign --force --sign "$SHIFT_MAC_CODE_IDENTITY_SHA" --keychain "$SHIFT_MAC_CODE_KEYCHAIN" \
    --timestamp=none --identifier "$bundle_id.Recovery" "$app/Contents/Helpers/ShiftRecovery"
  codesign --force --sign "$SHIFT_MAC_CODE_IDENTITY_SHA" --keychain "$SHIFT_MAC_CODE_KEYCHAIN" \
    --timestamp=none --requirements "=designated => identifier \"$bundle_id\" and certificate leaf = H\"$SHIFT_MAC_CODE_IDENTITY_SHA\"" "$app"
else
  codesign --force --sign - "$app"
fi
codesign --verify --deep --strict "$app"
echo "Built: $PWD/$app"
