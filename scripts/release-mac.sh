#!/usr/bin/env bash
# Builds Passthrough for Mac as a download: a Release archive exported with Developer ID, notarized and stapled, in a
# .dmg with an Applications shortcut. What `./passthrough mac install` builds is for your own Mac (development-signed,
# with your push key); this is for other people's.
#
#   VERSION=1.2.3 PASSTHROUGH_TEAM_ID=ABCDE12345 PASSTHROUGH_ID=com.example.passthrough \
#   NOTARY_KEYCHAIN_PROFILE=passthrough-notary scripts/release-mac.sh
#
# Required:
#   VERSION                 the version people see (MARKETING_VERSION): digits and dots, such as 1.2.3
#   PASSTHROUGH_TEAM_ID     the paid Apple Developer team that holds the Developer ID Application certificate
#   PASSTHROUGH_ID          the bundle ID base registered to that team (Config/Identity.xcconfig explains it)
# Notarization, one of:
#   NOTARY_KEYCHAIN_PROFILE a profile saved with `xcrun notarytool store-credentials` (on your own Mac)
#   ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID
#                           an App Store Connect API key (.p8) (CI). It also lets Xcode fetch the Developer ID
#                           provisioning profile the app's keychain entitlement needs, and with the Admin role sign
#                           with a cloud-managed Developer ID certificate when none is in the keychain.
# Optional:
#   BUILD_NUMBER            CFBundleVersion (default 1)
#   OUT                     output folder (default build/release)
#   DEVELOPER_ID_PROFILE    a Developer ID provisioning profile (.provisionprofile) for <PASSTHROUGH_ID>.mac, made in
#                           Certificates, IDs & Profiles. With it, the archive and the export both sign manually with that
#                           profile and the Developer ID Application certificate in the keychain, and Xcode never asks
#                           Apple for a certificate; without it, Xcode fetches or creates the profile itself, which an
#                           API key may do only with the Admin role, and archives with a development certificate. On a
#                           fresh CI machine that is a new one every run, until the team reaches Apple's limit.
#
# The push key (PASSTHROUGH_PUSH_KEY_FILE) is never built in: anyone with the app could read it and send pushes as
# your team. Downloads send no phone notifications.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

step() { printf '\n==> %s\n' "$*"; }
ok() { printf '    ok  %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

VERSION="${VERSION:-}"
TEAM="${PASSTHROUGH_TEAM_ID:-}"
ID="${PASSTHROUGH_ID:-}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
OUT="${OUT:-$ROOT/build/release}"

printf '%s' "$VERSION" | grep -Eq '^[0-9]+(\.[0-9]+){0,2}$' || die "Set VERSION to digits and dots, such as 1.2.3 (got '$VERSION')."
printf '%s' "$BUILD_NUMBER" | grep -Eq '^[0-9]+(\.[0-9]+){0,2}$' || die "BUILD_NUMBER must be digits and dots (got '$BUILD_NUMBER')."
printf '%s' "$TEAM" | grep -Eq '^[A-Z0-9]{10}$' || die "Set PASSTHROUGH_TEAM_ID to your paid team's ten-character Team ID."
[ -n "$ID" ] || die "Set PASSTHROUGH_ID to the bundle ID base registered to team $TEAM."

auth=()
notary=()
if [ -n "${ASC_KEY_PATH:-}" ]; then
  [ -f "$ASC_KEY_PATH" ] || die "ASC_KEY_PATH names $ASC_KEY_PATH, which isn't there."
  [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] || die "An App Store Connect key needs ASC_KEY_ID and ASC_ISSUER_ID too."
  auth=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
  notary=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
elif [ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]; then
  notary=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
else
  die "Nothing to notarize with: set NOTARY_KEYCHAIN_PROFILE, or ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID."
fi

PROFILE="${DEVELOPER_ID_PROFILE:-}"
PROFILE_UUID=""
if [ -n "$PROFILE" ]; then
  [ -f "$PROFILE" ] || die "DEVELOPER_ID_PROFILE names $PROFILE, which isn't there."
  profile_plist="$(mktemp)"
  # security cms needs a default keychain; openssl reads the profile without one.
  security cms -D -i "$PROFILE" > "$profile_plist" 2>/dev/null \
    || openssl smime -inform der -verify -noverify -in "$PROFILE" > "$profile_plist" 2>/dev/null \
    || die "DEVELOPER_ID_PROFILE isn't a provisioning profile."
  PROFILE_UUID="$(/usr/libexec/PlistBuddy -c 'Print :UUID' "$profile_plist")"
  profile_app="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$profile_plist")"
  rm -f "$profile_plist"
  [ "$profile_app" = "$TEAM.$ID.mac" ] || die "DEVELOPER_ID_PROFILE is for $profile_app, not $TEAM.$ID.mac."
  # Both places: Xcode 16 and later read the first, older tools the second.
  for dir in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/Library/MobileDevice/Provisioning Profiles"; do
    mkdir -p "$dir"
    cp "$PROFILE" "$dir/$PROFILE_UUID.provisionprofile"
  done
fi

ARCHIVE="$OUT/Passthrough.xcarchive"
EXPORT="$OUT/export"
APP="$EXPORT/Passthrough.app"
DMG="$OUT/Passthrough-$VERSION.dmg"

if [ ! -d Vendor/FreeRDP/FreeRDP.xcframework ]; then
  printf 'warning: no Remote Desktop engine (Vendor/FreeRDP/FreeRDP.xcframework): this build shows no PC screens. bash scripts/build-freerdp.sh builds it.\n' >&2
fi

rm -rf "$OUT"
mkdir -p "$OUT"

step "Generating the Xcode project"
xcodegen generate --quiet

# Command-line settings win over Config/Signing.xcconfig, so a local push key is never picked up here.
settings=(
  DEVELOPMENT_TEAM="$TEAM"
  PASSTHROUGH_ID="$ID"
  PASSTHROUGH_PUSH_KEY_FILE=
  PASSTHROUGH_PUSH_KEY_ID=
  PASSTHROUGH_PUSH_TEAM_ID="$TEAM"
  MARKETING_VERSION="$VERSION"
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
)

if [ -n "$PROFILE_UUID" ]; then
  identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  grep -q "Developer ID Application: .*($TEAM)" <<< "$identities" \
    || die "DEVELOPER_ID_PROFILE needs team $TEAM's Developer ID Application certificate, with its private key, in the keychain."
  # No -allowProvisioningUpdates: with it, Xcode makes a development certificate on every machine that has none.
  # PASSTHROUGH_MAC_PROFILE reaches only the app (project.yml).
  settings+=(
    CODE_SIGN_STYLE=Manual
    CODE_SIGN_IDENTITY="Developer ID Application"
    PASSTHROUGH_MAC_PROFILE="$PROFILE_UUID"
  )
  archive_provisioning=()
else
  archive_provisioning=(-allowProvisioningUpdates ${auth[@]+"${auth[@]}"})
fi

step "Archiving PassthroughMac (Release) $VERSION ($BUILD_NUMBER)"
if ! xcodebuild archive \
  -project Passthrough.xcodeproj -scheme PassthroughMac -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
  -onlyUsePackageVersionsFromResolvedFile ${archive_provisioning[@]+"${archive_provisioning[@]}"} \
  "${settings[@]}" > "$OUT/archive.log" 2>&1; then
  grep -E 'error:' "$OUT/archive.log" | head -n 20 >&2 || true
  tail -n 20 "$OUT/archive.log" >&2
  die "The archive failed; see $OUT/archive.log."
fi
[ -d "$ARCHIVE/Products/Applications/Passthrough.app" ] || die "The archive has no Passthrough.app under Products/Applications (a target without SKIP_INSTALL?)."
ok "Archived."

step "Exporting with Developer ID"
if [ -n "$PROFILE_UUID" ]; then
  # Manual: the profile given, and the Developer ID Application certificate in the keychain. Only the app itself
  # needs a profile (its keychain entitlement); the parts inside it are signed with the certificate alone.
  signing="  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
  <key>provisioningProfiles</key>
  <dict>
    <key>$ID.mac</key><string>$PROFILE_UUID</string>
  </dict>"
  provisioning=()
else
  signing="  <key>signingStyle</key><string>automatic</string>"
  provisioning=(-allowProvisioningUpdates ${auth[@]+"${auth[@]}"})
fi
cat > "$OUT/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
$signing
  <key>teamID</key><string>$TEAM</string>
  <key>destination</key><string>export</string>
</dict>
</plist>
EOF
plutil -lint "$OUT/ExportOptions.plist" > /dev/null || die "ExportOptions.plist isn't valid."
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT" \
  -exportOptionsPlist "$OUT/ExportOptions.plist" ${provisioning[@]+"${provisioning[@]}"} \
  > "$OUT/export.log" 2>&1 || { tail -n 40 "$OUT/export.log" >&2; die "The export failed; see $OUT/export.log."; }
[ -d "$APP" ] || die "The export finished but $APP isn't there."
ok "Exported."

step "Checking the app"
codesign --verify --deep --strict "$APP" || die "The app's signature doesn't verify."
codesign -dvv "$APP" 2>&1 | grep -q "^Authority=Developer ID Application: .*($TEAM)" \
  || die "The app isn't signed with team $TEAM's Developer ID Application certificate."
ok "Signed with Developer ID ($TEAM)."
# The Release helper refuses a client that carries get-task-allow; a download must never carry it.
for code in "$APP" "$APP/Contents/MacOS/PassthroughHelper"; do
  [ -e "$code" ] || die "$code is missing from the app."
  if codesign -d --entitlements - --xml "$code" 2>/dev/null | grep -q 'com.apple.security.get-task-allow</key><true/>'; then
    die "${code#"$EXPORT"/} carries get-task-allow."
  fi
done
ok "No get-task-allow in the app or its helper."
if [ -n "$(find "$APP" -name 'AuthKey_*.p8' -print -quit)" ]; then die "A push key is inside the app."; fi
ok "No push key inside."
lipo -archs "$APP/Contents/MacOS/Passthrough" | grep -qw arm64 || die "The app has no arm64 slice."

step "Notarizing the app"
ditto -c -k --keepParent "$APP" "$OUT/Passthrough-notarize.zip"
notarize() {
  local file="$1" result id status
  result="$(xcrun notarytool submit "$file" "${notary[@]}" --wait --output-format json)" || die "notarytool couldn't submit $file."
  id="$(printf '%s' "$result" | plutil -extract id raw - 2>/dev/null || true)"
  status="$(printf '%s' "$result" | plutil -extract status raw - 2>/dev/null || true)"
  if [ "$status" != "Accepted" ]; then
    [ -n "$id" ] && xcrun notarytool log "$id" "${notary[@]}" >&2 || true
    die "Apple didn't accept $(basename "$file") (status: ${status:-unknown})."
  fi
  ok "Accepted ($id)."
}
notarize "$OUT/Passthrough-notarize.zip"
rm -f "$OUT/Passthrough-notarize.zip"
xcrun stapler staple -q "$APP" || die "Couldn't staple the ticket to the app."
spctl --assess --type execute "$APP" || die "Gatekeeper refuses the notarized app."
ok "Stapled; Gatekeeper accepts it."

step "Making the disk image"
stage="$OUT/dmg"
mkdir -p "$stage"
ditto "$APP" "$stage/Passthrough.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname "Passthrough" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$DMG"
rm -rf "$stage"
# The app inside carries its own ticket. The image is signed and notarized too when the Developer ID certificate is in
# this keychain (a cloud-managed one can't sign files outside Xcode), so it opens without a warning of its own.
identity="$(security find-identity -v -p codesigning 2>/dev/null | grep "Developer ID Application: .*($TEAM)" | head -1 | awk '{print $2}' || true)"
if [ -n "$identity" ]; then
  codesign --sign "$identity" --timestamp "$DMG"
  notarize "$DMG"
  xcrun stapler staple -q "$DMG"
  ok "Signed, notarized and stapled the disk image."
else
  ok "The disk image isn't signed (no Developer ID certificate in the keychain); the app inside is notarized."
fi

( cd "$OUT" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256" )
step "Done"
printf '    %s\n    %s\n' "$DMG" "$(cat "$DMG.sha256")"
