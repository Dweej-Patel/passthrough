#!/bin/bash
# Checks a built Passthrough Remote app (the App Store app) for what it must
# not carry: the packet tunnel extension, the app's internet-sharing code and
# its words, and the network extension entitlement. Run by CI after building
# the PassthroughRemote scheme. It is a tripwire for the app's own code, not
# proof: the shared PassthroughCore library still links code and words Remote
# never uses (docs/APP_STORE.md lists them). Usage: scripts/check-remote-app.sh <PassthroughRemote.app>
set -euo pipefail
APP="${1:?usage: $0 <PassthroughRemote.app>}"
[ -d "$APP" ] || { echo "No app at $APP" >&2; exit 1; }
fail=0
bad() { echo "::error::Passthrough Remote: $*"; fail=1; }

# Only the widgets: no packet tunnel, and no notification service (Remote has no notifications).
for ext in "$APP"/PlugIns/*.appex "$APP"/Extensions/*.appex; do
  [ -e "$ext" ] || continue
  case "$(basename "$ext")" in
    PassthroughRemoteWidgets.appex) ;;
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
for ext in "$APP"/PlugIns/*.appex; do
  [ -e "$ext" ] && bins+=("$ext/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$ext/Info.plist")")
done
for b in "${bins[@]}"; do
  strings -a "$b" >> "$found"
  linked="$(otool -L "$b")"
  case "$linked" in *NetworkExtension*) bad "$(basename "$b") links NetworkExtension" ;; esac
  # A signed build (an archive): what it was really signed with. CI's is unsigned, and prints nothing.
  signed="$(codesign -d --entitlements - --xml "$b" 2>/dev/null || true)"
  if printf '%s' "$signed" | grep -qiE 'networkextension|networking\.vpn|HotspotConfiguration|wifi-info|multipath|aps-environment|usernotifications'; then
    bad "$(basename "$b") is signed with a network or notification capability"
  fi
done
for needle in TunnelController ExtensionHost HotspotModel IPadScannerSheet PairWithPhoneSheet NETunnelProviderManager NEVPNErrorDomain PushRegistrar registerForRemoteNotifications \
              "Internet through this" "Turn on the cable link" "Scan an iPad" "Online through this" "VPN extension" \
              "Start the proxy" "stays online while" "never stops sharing" "over its hotspot" "over its Personal Hotspot" "Stop sharing to change"; do
  if grep -qF "$needle" "$found"; then bad "a binary contains \"$needle\""; fi
done

# Its own identity, and no Network Extension capability.
[ "$(/usr/libexec/PlistBuddy -c 'Print :PassthroughID' "$APP/Info.plist")" = "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")" ] \
  || bad "PassthroughID isn't the bundle identifier (it must have its own app groups and keychain items)"
if /usr/libexec/PlistBuddy -c 'Print :NSCameraUsageDescription' "$APP/Info.plist" >/dev/null 2>&1; then bad "asks for the camera"; fi
if /usr/libexec/PlistBuddy -c 'Print :UIBackgroundModes' "$APP/Info.plist" >/dev/null 2>&1; then bad "declares background modes"; fi
if /usr/libexec/PlistBuddy -c 'Print :NSBonjourServices' "$APP/Info.plist" 2>/dev/null | grep -q '_passthrough\._tcp'; then
  bad "browses for the wireless link (_passthrough._tcp)"
fi
# The reasons for the system APIs it uses, which App Store Connect asks for.
[ -f "$APP/PrivacyInfo.xcprivacy" ] || bad "no privacy manifest (PrivacyInfo.xcprivacy)"
# The entitlements as written (CI builds unsigned, so the built app carries none).
for ent in "$(dirname "$0")"/../iOS/Remote/*/*.entitlements; do
  [ -f "$ent" ] || { bad "no entitlements files under iOS/Remote to check"; break; }
  if grep -qiE 'networkextension|networking\.vpn|HotspotConfiguration|wifi-info|multipath' "$ent"; then
    bad "$(basename "$ent") asks for a network capability"
  fi
  if grep -qE 'aps-environment|usernotifications' "$ent"; then bad "$(basename "$ent") asks for notifications"; fi
done

[ "$fail" = 0 ] && echo "Passthrough Remote leaves internet sharing out."
exit "$fail"
