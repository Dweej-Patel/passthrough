# Passthrough Remote on the App Store

Passthrough Remote is the iPhone and iPad app built from the same sources as
Passthrough with `PT_REMOTE` (target `PassthroughRemote`). It is a remote for
your Mac or PC (shells, the screen, Keep awake, the VPN, lock) and leaves out
internet sharing entirely: no packet tunnel extension, no proxy host, no iPad
"Internet through iPhone". CI builds it and runs `scripts/check-remote-app.sh`,
which fails if any of that, or the Network Extension entitlement, gets in. The
shared PassthroughCore library still links its SOCKS5 server class; Remote never
starts it (`PassthroughService.Options.sharesInternet` is off), and its welcome
tells computers it doesn't share internet (`offers`, protocol/README.md).

The full Passthrough app is unchanged and stays a source build. The Mac app
stays the notarized download from GitHub Releases.

## Install from source

    ./passthrough iphone install --remote --device <name or UDID>

It has its own bundle ID (`$(PASSTHROUGH_ID).remote`), app groups, keychain
items and link scheme (`passthrough-remote://`), so it can sit beside
Passthrough on one device. Both answer the cable while open, though: close one
before pairing the other. Pair each one with a computer separately.

## What only the account holder can do

1. **Register the identifiers once.** Open the project in Xcode signed in to the
   Passthrough team, choose the PassthroughRemote scheme and build to a device
   (Xcode registers `…remote`, `…remote.widgets`, `…remote.notifications` and
   the three `group.…remote*` app groups). Command-line builds can't register
   new identifiers without an account in Xcode.
2. **App Store Connect:** create the app record ("Passthrough Remote", bundle ID
   `…remote`) and check the name is free.
3. **Privacy policy URL:** publish docs/PRIVACY.md (GitHub Pages, or the file's
   GitHub URL) and enter it.
4. **App Privacy:** "Data not collected".
5. **Export compliance:** the app uses encryption beyond Apple's (iroh's QUIC
   and TLS) for its own connections. That is standard encryption used for
   authentication and to protect the user's own data, which qualifies for the
   mass-market exemption; answer the questions accordingly and keep
   `ITSAppUsesNonExemptEncryption` as Apple then advises.
6. **Archive with the Remote Desktop engine built** (`scripts/build-freerdp.sh`),
   or Remote ships without a PC's screen.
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
> its own connections to the user's paired computers.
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
- Settings ▸ Acknowledgements lists the open-source licences (FreeRDP, OpenSSL
  and the rest); keep THIRD_PARTY_NOTICES.md current and regenerate
  iOS/App/Resources/Acknowledgements.txt from it.
