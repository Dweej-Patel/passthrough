# Releasing the computer apps

A release puts two downloads on a GitHub release, so people can install Passthrough on a computer without building it:

| | File | What it is |
|---|---|---|
| **Mac** | `Passthrough-<version>.dmg` | The Release app, signed with Developer ID and notarized by Apple. Open it and drag Passthrough to Applications. Apple silicon, macOS 14.5 or later. |
| **Windows** | `Passthrough-<version>-Setup.exe` | An installer (Inno Setup) for Windows 10 1809 or later, x64. |

Each comes with a `.sha256` file, and the release notes list the checksums.

The phones aren't part of a release yet. The iPhone app needs TestFlight or the App Store to reach other people, and the Android app needs a signed release build. Until then, people build the phone apps from the same tag (README ▸ Install). The Mac and the phones update together, so a phone built from an older commit may not work with a newer computer app.

## Making a release

1. Make sure `main` is green in CI. The Windows job also builds the installer and installs, updates and uninstalls it on a fresh runner. The Apple job archives the Mac app the way a release does.
2. Tag the commit and push the tag:

   ```sh
   git tag v1.2.3
   git push origin v1.2.3
   ```

   Or run **Actions ▸ Release ▸ Run workflow** with the version (`1.2.3`): the tag `v1.2.3` is created on that commit.
3. The **Release** workflow builds both downloads and creates a **draft** release. Nothing is public yet.
4. Open the draft under **Releases**, read the notes, try the downloads on a Mac and a PC, then choose **Publish release**.

Versions are digits and dots (`1.2.3`). The Mac shows it as its version, with the workflow's run number as its build number. Windows shows it in *Installed apps*. Running the workflow again for the same tag replaces that draft's files and checksums in its notes; it must run on the tag's own commit (a tag that already names another commit is refused), and a published release is never changed.

**The Windows job fails at "Restore (locked to packages.lock.json)" with NU1004 for `Microsoft.NET.ILLink.Tasks`:** a new .NET SDK came out, usually with the runtime's monthly security fixes, and the Windows build (which carries its own runtime) asks for that runtime's ILLink. Don't pin the old SDK, which would ship the old runtime: raise `global.json` to the new SDK and update that package's version and `contentHash` in `windows/src/Passthrough.Service` and `windows/src/Passthrough.Term`'s `packages.lock.json` (a restore on the PC with the new SDK rewrites them).

## One-time setup

The Windows installer builds with nothing set up. The Mac download needs Developer ID signing. Without it, the workflow leaves the Mac out, adds a warning, and still makes the Windows draft.

### Mac: Developer ID and notarization

macOS refuses to open an app from the internet unless it is signed with a **Developer ID Application** certificate and notarized by Apple. That needs a **paid** Apple Developer Program team; a free (Personal Team) account can't make one.

1. **The certificate.** The team's Account Holder creates a *Developer ID Application* certificate (developer.apple.com ▸ Certificates, IDs & Profiles ▸ Certificates ▸ **+**, or Xcode ▸ Settings ▸ Accounts ▸ Manage Certificates).
2. **An App Store Connect API key** (App Store Connect ▸ Users and Access ▸ Integrations ▸ Team Keys ▸ **+**). The workflow uses it to notarize the app.
   - Give it the **Developer** role and do steps 3 and 5. A Developer key can't create the Developer ID provisioning profile the app's keychain entitlement needs, so step 5 makes it by hand.
   - Avoid **Admin**. It would let Xcode sign with a cloud-managed certificate (making step 3 optional), but an Admin key can manage the whole App Store Connect account, and it sits in CI.
   - Download the `.p8` (Apple lets you download it only once). Note its Key ID and the Issuer ID shown above the list.
3. **The certificate as a .p12** (needed unless the key is Admin). Export it from Keychain Access (the certificate with its private key) with a password. With it in the workflow, the disk image itself is signed and notarized too, not only the app inside.
4. **A bundle ID base for downloads**, such as `com.example.passthrough`, registered to (or available to) the team. See `Config/Identity.xcconfig`. It names things on the Mac only (keychain items, the helper's launchd label), so a phone built with another ID still pairs. Register the App ID `<base>.mac` (Certificates, IDs & Profiles ▸ Identifiers ▸ **+**, no capabilities).
5. **The Developer ID provisioning profile** (needed unless the key is Admin). Certificates, IDs & Profiles ▸ Profiles ▸ **+** ▸ *Developer ID*, the App ID `<base>.mac`, the certificate from step 1. Download the `.provisionprofile`. It lasts as long as the certificate; make a new one when you renew it.
   With it, the build uses only this profile and the certificate from step 3. Without it, Xcode also makes a *development* certificate on every run (listed as *Created via API*), until the team reaches Apple's limit and the build fails with "Your account has reached the maximum number of certificates". Revoking those is safe: their private keys went with the CI machines.

#### Where the secrets go: the `release` environment

The signing secrets are an environment's, not the repository's, so they reach only a release run you approve. Anyone who can push a `v*` tag runs that commit's own copy of the workflow, so the secrets must not be handed to every run.

1. **Settings ▸ Environments ▸ New environment**, named `release`:
   - **Required reviewers:** yourself (leave *Prevent self-review* off if you are the only reviewer). Each release then waits for your approval before the Mac and Windows jobs start.
   - **Deployment branches and tags:** *Selected branches and tags*, with the branch `main` and the tag pattern `v*`.
2. **Settings ▸ Rules ▸ Rulesets ▸ New tag ruleset** targeting `v*`: restrict creations, updates and deletions, with only the repository admin role allowed to bypass. Then only you can make or move a release tag.

Add the secrets and the variable below under **Settings ▸ Environments ▸ release** (not the repository-wide *Secrets and variables ▸ Actions*):

| Name | Kind | Value |
|---|---|---|
| `APPLE_TEAM_ID` | secret | The paid team's ten-character Team ID |
| `ASC_KEY_P8` | secret | The whole `.p8` file's text |
| `ASC_KEY_ID` | secret | The key's Key ID |
| `ASC_ISSUER_ID` | secret | The Issuer ID |
| `DEVELOPER_ID_P12_BASE64` | secret (unless the key is Admin) | `base64 -i DeveloperID.p12 \| pbcopy` |
| `DEVELOPER_ID_P12_PASSWORD` | secret (with the .p12) | The `.p12`'s password |
| `DEVELOPER_ID_PROFILE_BASE64` | secret (unless the key is Admin) | `base64 -i Passthrough.provisionprofile \| pbcopy` (step 5) |
| `PASSTHROUGH_ID` | **variable** | The bundle ID base from step 4 |

**On your own Mac instead of CI:** with the Developer ID certificate in your keychain, store notarization credentials once, then run the script:

```sh
xcrun notarytool store-credentials passthrough-notary   # asks for an Apple ID and an app-specific password, or a key
VERSION=1.2.3 PASSTHROUGH_TEAM_ID=ABCDE12345 PASSTHROUGH_ID=com.example.passthrough \
  NOTARY_KEYCHAIN_PROFILE=passthrough-notary scripts/release-mac.sh
```

The disk image is in `build/release`. The script builds the PC-screen engine in only if `Vendor/FreeRDP/FreeRDP.xcframework` is there (`bash scripts/build-freerdp.sh`). The workflow builds it and caches it by its sources, so the first release takes up to 90 minutes longer.

### Windows: code signing (optional)

Unsigned, the installer works, but Windows SmartScreen shows *Windows protected your PC* and people must choose **More info ▸ Run anyway**. A code-signing certificate removes the "unknown publisher" warning. SmartScreen still warns about a new certificate until its downloads build up reputation.

To sign, add a `.pfx` code-signing certificate to the `release` environment, like the Mac's secrets:

| Name | Kind | Value |
|---|---|---|
| `WINDOWS_SIGN_PFX_BASE64` | secret | `base64 -i codesign.pfx` |
| `WINDOWS_SIGN_PASSWORD` | secret | The `.pfx`'s password |

`scripts/build-windows.ps1` then signs every program file it built before `files.json` records their hashes, and the installer and its uninstaller are signed too. A certificate kept in a hardware token or a cloud HSM (most new certificates since 2023) can't be exported as a `.pfx`. Signing with one needs a different signing step in `scripts/build-windows.ps1`.

## What the downloads do

**Mac.** It is the same app `./passthrough mac install` builds, with three differences:
- it is signed with Developer ID instead of your development certificate;
- **no push key** is built in, so a download sends no phone notifications (anyone with the app could read the key and send pushes as your team);
- it is checked before release: the archive has no `get-task-allow` (the Release helper refuses a client that has it) and no `AuthKey_*.p8`, and Gatekeeper accepts it.

On first connect, macOS asks to allow its helper in *System Settings ▸ General ▸ Login Items & Extensions*, as for a build from source. There are no automatic updates yet: a new version is a new download, dragged over the old one (quit Passthrough first).

**Windows.** The installer does what `scripts/windows.ps1 install`, `update` and `remove` do, through the same elevated steps of `Passthrough.Service.exe`:
- **Where it installs.** It installs for the account that runs it, with no administrator prompt, into `%LOCALAPPDATA%\Programs\Passthrough`. Only that account can change that folder, and that matters because setup copies from it into Program Files as administrator. It refuses any other folder, even one given with `/DIR=`. It adds a Start menu entry and, if ticked, *Start Passthrough when I sign in*.
- **Remote access.** *Use this PC's shell from your phones* is offered to administrator accounts. It sets up the background service behind one administrator prompt (`--install`). On a standard account the administrator who approved the prompt would be the account set up. So the installer leaves Remote access to the tray app there (Settings ▸ Remote access), which tells setup who asked. The screen is set up afterwards in Settings ▸ Remote access ▸ Screen.
- **Updating.** Running a newer installer over an install that has Remote access also updates the service (`--update`), behind one administrator prompt. Phones keep their access.
- **Uninstalling.** *Installed apps ▸ Passthrough ▸ Uninstall* quits the tray app and asks whether to remove Remote access too (`--remove`: every account's phones lose access, and Remote Desktop goes back to how it was). Settings and cable pairings in `%LOCALAPPDATA%\Passthrough` stay.
