# Passthrough Remote on the App Store

Passthrough Remote is the iPhone and iPad app built from the same sources as
Passthrough with `PT_REMOTE` (target `PassthroughRemote`). It is a remote for
your Mac or PC (shells, the screen, Keep awake, the VPN, lock) and leaves out
internet sharing entirely: no packet tunnel extension, no proxy host, no iPad
"Internet through iPhone". CI builds it and runs `scripts/check-remote-app.sh`,
which fails if any of that, or the Network Extension entitlement, gets in. Its
welcome tells computers it doesn't share internet (`offers`,
protocol/README.md), and it refuses a computer's wireless-link key.

**No notifications.** Remote has no push entitlement, no notification
extension and no Settings switch for them, and tells each Mac to send none.
Only a Mac holding the signing team's APNs key could send to it, and the Mac
download carries none. The widget and Live Activity still show when a shell
needs you.

**Still linked, never used.** Remote links the same PassthroughCore library as
Passthrough, so its binary still contains code and words it can't reach: the
SOCKS5 server, the wireless link (`WirelessDialer`, `WirelessLink`), iPad
enrolment (`IPadEnrollment`, `UpstreamPhone`), and `HostCopy`'s setup wording
for the full app (it mentions sharing, the cable link and a VPN configuration).
Remote never starts any of it (`PassthroughService.Options.sharesInternet` is
off). `AppModel` also keeps the unused sharing settings. The check script is a
tripwire for the app's own sources, not proof that none of this is present;
taking it out for real means splitting the package.

The full Passthrough app is unchanged and stays a source build. The Mac app
stays the notarized download from GitHub Releases.

## Install from source

    ./passthrough iphone install --remote --device <name or UDID>

It has its own bundle ID (`$(PASSTHROUGH_ID).remote`), app groups, keychain
items and link scheme (`passthrough-remote://`), so installing it leaves
Passthrough's data alone.

**One app per device, per computer.** A computer keeps one pairing for each
iPhone or iPad, not one for each app on it. Pairing Remote with a computer
replaces that device's Passthrough pairing there: Passthrough then fails to
prove its pairing ("could not prove it is paired") until you forget the device
on the computer and pair again, which un-pairs Remote. Both apps also answer the
cable on the same port. Where the app itself answers (Remote, and Passthrough
on an iPad) the one in front has the port: an app gives it up in the
background and takes it back in front, retrying if the other still holds it.
On an iPhone, Passthrough's VPN extension keeps answering with the app closed,
so while the VPN is on a computer reaches Passthrough, not Remote (the same
if it shares from the app in "Foreground only" and is still running behind
Remote). With both side by side on an iPad, the one opened first has the port. Use one of
the two on a given device, or pair them with different computers.

When it happens the app whose pairing was replaced says so, under the computer
on its Mac tab and in Paired computers: the computer no longer accepts this
app's pairing, with a Forget button and the steps to pair again (forget the
device on the computer, forget the computer in the app, pair over the cable).
The Mac can't prove that message (it holds a different key), so it is only
ever a notice, taken once per connection, and Forget asks before it removes
anything. It shows only when the Mac says so: on a failed proof the Mac sends `error`
`pairing_replaced` before it hangs up (protocol/README.md), and the phone notes
it (`PairingTrouble`). A connection that drops or fails never shows it, and
pairing itself is unchanged. Windows doesn't send it yet, so a PC only shows
its own "could not prove it is paired" message.

## What only the account holder can do

1. **Register the identifiers once.** Open the project in Xcode signed in to the
   Passthrough team, choose the PassthroughRemote scheme and build to a device
   (Xcode registers `…remote`, `…remote.widgets` and the two
   `group.…remote*` app groups). Command-line builds can't register
   new identifiers without an account in Xcode.
2. **App Store Connect:** create the app record ("Passthrough Remote", bundle ID
   `…remote`) and check the name is free.
3. **Privacy policy URL:** publish docs/PRIVACY.md (GitHub Pages, or the file's
   GitHub URL) and enter it.
4. **App Privacy:** "Data not collected". The app and its widgets carry a privacy
   manifest (`iOS/Remote/*/PrivacyInfo.xcprivacy`) with the reasons for the
   system APIs they use (defaults, a file's date, uptime). If the upload is
   flagged for a bundled library (OpenSSL inside FreeRDP is on Apple's list of
   SDKs that need their own manifest and signature), that library needs one.
5. **Export compliance:** the app ships encryption of its own (rustls through
   iroh; OpenSSL through FreeRDP) for its connections. The project sets
   `ITSAppUsesNonExemptEncryption` to false, as Passthrough does, on the view
   that this is standard encryption that qualifies for the exemption. With that
   key set, App Store Connect doesn't ask: confirm that answer is right for you
   (it is the account holder's declaration) before the first upload, and change
   the key in project.yml if it isn't.
6. **Archive with the Remote Desktop engine built** (`scripts/build-freerdp.sh`),
   or Remote ships without a PC's screen. Check the archive's log lists
   `FreeRDP` under "Resolved source packages": a folder first built without
   the engine can keep resolving without it from SwiftPM's manifest cache
   (`~/Library/Caches/org.swift.swiftpm/manifests`; delete it and archive
   again). The upload refuses App Intent descriptions that contain "Mac". Each upload
   needs its own build number: add `CURRENT_PROJECT_VERSION=<n>` to the
   `xcodebuild archive` command (Remote's Info.plists take it). The last
   upload was 1.1 (4), so the next is 5. A new version
   for review needs a higher version too: raise `CFBundleShortVersionString`
   in project.yml for both PassthroughRemote and PassthroughRemoteWidgets.
7. **TestFlight** internal first, then external for a Beta App Review read,
   then submit.

## Review notes (paste into App Review Information)

> Passthrough Remote is a remote control for the user's own Mac or Windows PC:
> it opens the computer's shells (Terminal), shows and controls its screen, and
> flips switches such as Keep awake. It needs the free, open-source Passthrough
> app on the computer (https://github.com/Dweej-Patel/passthrough), like other
> remote-access apps need their desktop host.
>
> Pairing: with this app open, plug the iPhone into the computer with a USB
> cable; the computer shows a prompt and the user enters the code this app
> shows. After that everything works over the internet, end-to-end encrypted
> (iroh, with public relays when the devices can't reach each other directly).
> Nothing goes through a server of ours; there are no accounts.
>
> The app does not provide VPN, proxy or tethering services: it carries only
> its own connections to the user's paired computers. Its "VPN" switch is a
> remote control for a VPN the user already set up on their Mac; nothing on the
> iPhone changes.
>
> A demo video showing pairing, a shell, the screen and Keep awake is attached.
> (The reviewer can't pair without a computer running Passthrough.)

## Before submitting

- Demo video: pairing over the cable, a shell (with Claude asking for input), a
  Mac's screen and a PC's screen, Keep awake with the Live Activity.
- App Store screenshots from Remote itself; no "tethering", "hotspot" or VPN
  brand names in the metadata.
- Hand-check a PC's screen in its failure states (locked PC, someone signing in
  at the PC, Stop from the tray, Screen turned off mid-view, wrong password, a
  dropped connection, cellular, iPad).
- Settings ▸ Acknowledgements (iOS/App/Resources/Acknowledgements.txt) lists
  what ships in the iPhone and iPad apps, with the MIT and Apache-2.0 texts.
  Keep it in step with THIRD_PARTY_NOTICES.md. Still to add: the individual
  notices of the Rust crates inside iroh's library.
