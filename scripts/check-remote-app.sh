#!/bin/bash
# Checks a built Passthrough Remote app (the App Store app) for what it must
# not carry: the packet tunnel extension, the app's internet-sharing code and
# its words, and the network extension entitlement. Run by CI after building
# the PassthroughRemote scheme. Usage: scripts/check-remote-app.sh <PassthroughRemote.app>
set -euo pipefail
APP="${1:?usage: $0 <PassthroughRemote.app>}"
[ -d "$APP" ] || { echo "No app at $APP" >&2; exit 1; }
fail=0
bad() { echo "::error::Passthrough Remote: $*"; fail=1; }

# Only the widgets and the notification service: no packet tunnel.
for ext in "$APP"/PlugIns/*.appex; do
  [ -e "$ext" ] || continue
  case "$(basename "$ext")" in
    PassthroughRemoteWidgets.appex|PassthroughRemoteNotifications.appex) ;;
    *) bad "unexpected extension $(basename "$ext")" ;;
  esac
done

# The main binary (and a Debug build's dylib): none of the app-level
# internet-sharing types or words. The shared PassthroughCore library still
# links its SOCKS5 server, which Remote never starts (sharesInternet is off).
bins=("$APP/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Info.plist")")
[ -f "$APP/PassthroughRemote.debug.dylib" ] && bins+=("$APP/PassthroughRemote.debug.dylib")
# Read once into a file: `strings | grep -q` under pipefail reads a match as a
# failure (grep stops early, strings dies of SIGPIPE).
found="$(mktemp)"; trap 'rm -f "$found"' EXIT
for b in "${bins[@]}"; do strings -a "$b" >> "$found"; done
for needle in TunnelController ExtensionHost HotspotModel IPadScannerSheet PairWithPhoneSheet NETunnelProviderManager \
              "Internet through this" "Turn on the cable link" "Scan an iPad"; do
  if grep -qF "$needle" "$found"; then bad "the binary contains \"$needle\""; fi
done

# Its own identity, and no Network Extension capability.
[ "$(/usr/libexec/PlistBuddy -c 'Print :PassthroughID' "$APP/Info.plist")" = "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")" ] \
  || bad "PassthroughID isn't the bundle identifier (it must have its own app groups and keychain items)"
if /usr/libexec/PlistBuddy -c 'Print :NSCameraUsageDescription' "$APP/Info.plist" >/dev/null 2>&1; then bad "asks for the camera"; fi
ent="$(dirname "$0")/../iOS/Remote/App/PassthroughRemote.entitlements"
if grep -q networkextension "$ent"; then bad "the entitlements ask for Network Extension"; fi

[ "$fail" = 0 ] && echo "Passthrough Remote leaves internet sharing out."
exit "$fail"
