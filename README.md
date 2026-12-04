<h1 align="center">Passthrough</h1>

<p align="center"><b>Your phone, working for your computers.</b><br>
Internet over the cable, a Mac that stays awake while you're gone, its shell and screen from anywhere, and a VPN with a kill switch.<br>
For iPhone, iPad and Android, with Macs and Windows PCs as hosts that can also reach each other. No accounts, no Passthrough server.</p>

<p align="center">Free and open source. If it saved your day (or your data plan), <a href="https://buymeacoffee.com/dwepat">buy me a coffee</a> ☕</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/images/iphone-mac-light.png">
    <img src="docs/images/iphone-mac-dark.png" width="250" alt="The iPhone app's Mac tab: the Mac staying awake with 3 hours 10 minutes left, Claude asking a question in a shell, and the switches for Internet through this iPhone, Keep Mac awake and VPN, then Screen and Share with another computer">
  </picture>
  &nbsp;
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/images/mac-panel-light.png">
    <img src="docs/images/mac-panel-dark.png" width="290" alt="The Mac's menu-bar panel on its This Mac tab: online through the iPhone with the VPN on, the three switches, and the route, live speeds and top apps below">
  </picture>
  &nbsp;
  <img src="docs/images/iphone-screen.png" width="250" alt="The Mac's screen on the iPhone, with Done, the display and gesture menus at the top and a row of keys (esc, tab, Control, Option, Command, fn, arrows) at the bottom">
</p>

## What it does

| | |
|---|---|
| **Internet through your phone** | Plug in and the Mac goes online through the phone's own connection: no hotspot, nothing to configure. An optional wireless link carries the same traffic when you unplug. [More](docs/GUIDE.md#how-it-works) |
| **A Mac that stays awake** | Lid closed is fine. It still sleeps at your battery limit or when it runs hot, and the phone shows how long it has left. [More](docs/GUIDE.md#keep-mac-awake) |
| **Its shell, from anywhere** | A real terminal on your Mac or PC from the phone: on the same Wi-Fi, over Tailscale, or from anywhere through a built-in end-to-end encrypted connection. Sessions survive disconnects and are recorded, can be open on the Mac and the phone at once, and say when Claude is working, done or needs you. On the iPhone, touch and hold a shell to peek at it, rename it, and paste a picture into one. [More](docs/GUIDE.md#remote-shell) |
| **Its screen, too** | See and control the Mac from an iPhone or iPad: a smooth H.264/HEVC stream, any of its displays, Mission Control and desktop gestures, and the phone as the Mac's microphone and speaker. A PC's screen comes over Windows' own Remote Desktop, in a window on your Mac (on iPhone and iPad it's still behind a developer setting). [More](docs/GUIDE.md#screen) |
| **An iPad online through your iPhone** | On the iPhone's Personal Hotspot, the iPad's traffic leaves from the iPhone's own connection through Passthrough, not as hotspot data. Pair them by scanning a code the iPad shows. On the Mac's cable the iPad is a remote for the shell and the screen. [More](docs/GUIDE.md#ipad) |
| **A VPN on top** | WireGuard or OpenVPN (NordVPN built in) with a kill switch, over the phone's connection or any other network. [More](docs/GUIDE.md#vpn-layer) |
| **A Windows PC as a host** | Pair a PC with a code typed into its tray flyout, turn on Remote access, and the phone opens PowerShell, Command Prompt, WSL or Git Bash on it from anywhere; a Mac you share it with can see its screen too. Internet through the phone, the VPN layer and keep-awake are Mac only for now. [More](docs/GUIDE.md#windows) |
| **Your computers, together** | From the phone, let one of your computers use another without the phone: a Mac sees another Mac's screen or a PC's in a window, and a PC opens a Mac's shell or screen. Between two of them the clipboard is shared (text, pictures, files) and files dropped on the window land on the other one; a Mac's screen window also has macros for the keys your own Mac keeps for itself, and can send your microphone to the other Mac. You choose what each may do, confirm with Face ID, and can take it back later. [More](docs/GUIDE.md#sharing-a-computer-with-another-computer) |

## Your Mac from the phone

The phone apps open on your computer: three switches, **Internet through this phone**, **Keep Mac awake** and **VPN**, its battery and how long it stays awake, and any shell waiting on you. A switch that can't turn on right now says why, with the fix. With more than one Mac or PC paired, switch between them at the top.

<p align="center">
  <img src="docs/images/iphone-shells.png" width="250" alt="The Shells tab: the Mac connected through the relay, Claude needing an answer, a running zsh and a finished build, with See and control the screen and Session history below">
  &nbsp;
  <img src="docs/images/iphone-activity.png" width="250" alt="The Activity tab: shells finished, questions answered and connection drops, the Mac's battery as a line, and a timeline of what happened">
  &nbsp;
  <img src="docs/images/android-mac.png" width="250" alt="The Mac tab on Android: Claude asking, the Mac connected from anywhere, the three switches and its shells">
</p>

* **Needs you**: when a shell goes quiet on a question, like Claude asking to make an edit, the phone shows it and opens the terminal right there. With your own push key in the build, the iPhone gets a notification too.
* **Shells**: every session on the Mac, with what each is doing. Open one, start a new one, or look back at the recorded history.
* **Screen**: pick any of the Mac's displays, scroll, pinch, swipe between desktops, type with a real keyboard bar, and lock the Mac or hide its display while you're in.
* **Activity**: a timeline of what happened on the Mac, from the VPN reconnecting to a long-running shell finishing, with its battery as a line.
* **Without opening the app** (iPhone): turning Keep awake on starts a Live Activity that counts down the Mac's awake time in the Dynamic Island and on the Lock Screen; a widget, Control Center buttons and Shortcuts cover the rest.

<p align="center"><img src="docs/images/iphone-vpn-off.png" width="250" alt="Turning the VPN off from the phone asks first and names what changes"></p>

## On the Mac

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset="docs/images/mac-panel-remote-light.png">
    <img src="docs/images/mac-panel-remote-dark.png" width="290" alt="The menu-bar panel's Remote tab: the iPhone viewing this screen with Stop, who can reach this Mac, one shell running, and Your computers: a PC and another Mac whose screens this Mac can open">
  </picture>
</p>
<p align="center">
  <img src="docs/images/mac-notice-notch.png" width="380" alt="A notice growing out of the notch: VPN turned off by iPhone, kill switch off too, with Turn back on">
  &nbsp;
  <img src="docs/images/mac-notice-capsule.png" width="380" alt="The same kind of notice as a capsule under the menu bar on a screen without a notch">
</p>
<p align="center">
  <img src="docs/images/mac-menubar.png" width="560" alt="The menu-bar icon's states: the phone alone, online, with a cup while awake and a lock while the VPN is on, a red display while someone views the screen, an amber dot when a shell needs you, and an amber phone when something is wrong">
</p>

A menu-bar app in two tabs. **This Mac** has the same three switches (one that can't turn on says why and offers the fix) and the details: the route, speeds and top apps. **Remote** shows who can reach the Mac, what phones and computers have open on it right now, and **Your computers**: the other Macs and PCs whose screens this one can open in a window, with a shared clipboard. Anyone viewing the screen always shows above the tabs, with **Stop**.

When the phone changes something, a notice grows out of the notch (or drops in under the menu bar on screens without one), and anything that lowers protection stays until someone at the Mac sees it. The icon says it all at a glance: online, awake, VPN on, someone viewing the screen, a shell waiting on you, or something wrong. On first launch it asks what you want the phone to do and only asks for permissions when each one is first needed.

<p align="center"><img src="docs/images/mac-welcome.png" width="680" alt="First run: What should your phone do for this Mac? Four choices and what each one needs, now or later"></p>

## On Windows

<p align="center">
  <img src="docs/images/windows-flyout-this-pc.png" width="346" alt="Passthrough's tray flyout on Windows, This PC tab: the PC is reachable by two phones, with the Stay awake on mains power switch">
  &nbsp;
  <img src="docs/images/windows-flyout-remote.png" width="346" alt="Passthrough's tray flyout on Windows, Remote tab: two phones and one computer can reach this PC, nobody is on it now, and under Your computers a MacBook Pro with Screen and New shell buttons">
</p>
<p align="center">
  <img src="docs/images/windows-settings-remote-access.png" width="420" alt="Passthrough settings on Windows, Remote access page: the switch to use this PC's shell from your phones, the shells offered, the screen through Remote Desktop, and each paired phone with its Screen and Share boxes">
  &nbsp;
  <img src="docs/images/windows-settings-computers.png" width="420" alt="Passthrough settings on Windows, Computers with access page: a MacBook Pro that a phone gave access, with Turn off screen and Revoke, and the switch to share the clipboard with computers viewing this screen">
</p>

A tray app and a background service. Plug a phone in to pair it (an Android phone through adb), then turn on **Remote access**: paired phones open the PC's shells from anywhere, running as you and never elevated, and a Mac you share the PC with can see its screen. The flyout's **Remote** tab lists your computers: the PC opens a Mac's shell in Windows Terminal and a Mac's screen in its own window, with real full screen, a shared clipboard and file drops. Settings lists each phone and each computer with access, with **Stop** and **Revoke…**. [More](docs/GUIDE.md#windows)

## Safe by design

* **Pairing happens over the cable**, with a six-digit code shown on the phone. Keys never travel any other way, except that an iPad pairs with its iPhone by a one-time QR code the iPhone scans (the camera stands in for the cable).
* **The phone's shell keys need Face ID** (or the passcode / screen lock) every time the app opens.
* **Turning protection down asks first.** Turning things on from the phone is one tap; turning the VPN off needs Face ID, works only inside the app, and leaves a notice on the Mac. Each phone's permission to change Keep awake and the VPN can be turned off on the Mac.
* **The Mac's limits always win**: Keep awake still stops at the battery limit or when it runs hot, whoever asked.
* **Sharing a computer is the host's call.** A phone can let another computer in only where the host allows that phone to share, it takes Face ID, and the shared Mac shows a notice. A shared PC keeps its screen closed until its owner allows it there.
* **No accounts, no Passthrough server.** "From anywhere" is end-to-end encrypted (iroh), through public relays or [your own](docs/GUIDE.md#self-hosting-a-relay).

Details in the [security model](docs/GUIDE.md#security-model) and [SECURITY.md](SECURITY.md).

## How it works

```
┌──────────── Mac ─────────────┐  USB or wireless   ┌──────────── Phone ─────────────┐
│ apps → utunN → tun2socks ────┼───────────────────▶│ SOCKS5 (loopback) → cellular   │
│          (root helper)       │ usbmuxd (iPhone)   │ iPhone: VPN extension          │
│ shell · keep awake · VPN     │ adb (Android)      │ Android: foreground service    │
│                              │ TLS / iroh (shell) │                                │
└──────────────────────────────┘                    └────────────────────────────────┘
```

The Mac routes its traffic into a tunnel that ends on the phone, and the phone opens each connection with its own network stack. The same pairing then carries everything else: the remote shell, the Mac's state, and your requests to change it. Both phone apps speak the [same protocol](protocol/README.md), so the Mac treats them alike, and the Windows host speaks it too.

## Requirements

| | Needs | To build it |
|---|---|---|
| **Mac** | macOS 14.5 or later, Apple Silicon | Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen), an Apple Developer account |
| **iPhone, iPad** | iOS 17.5 or later | The same Mac and account. The iPhone's VPN extension needs a paid team. |
| **Android** | Android 8.0 or later (Remote shell: Android 10) | JDK 25 and the Android SDK; adb on the Mac (`brew install android-platform-tools`) |
| **Windows PC** | Windows 10 1809 or later, x64. Screen: Windows Pro or higher. A direct connection on your network: Windows 11. | The .NET 10 SDK and Rust, on the PC ([windows/README.md](windows/README.md)) |

The Mac and the phones update together: rebuild both from the same commit. There is no compatibility with older builds for now.

## Install

**Download, for the computers.** Each published version on the [Releases](../../releases) page has `Passthrough-<version>.dmg` for a Mac (Apple silicon; open it and drag Passthrough to Applications) and `Passthrough-<version>-Setup.exe` for a Windows PC, with their SHA-256 checksums. A downloaded Mac app sends no phone notifications, because the push key is never built into a download. The phone apps aren't downloads yet: build them from the same version's tag, as below. How releases are made: [docs/RELEASING.md](docs/RELEASING.md).

**Or build it yourself.** One command per platform does it, from the repository's folder:

```sh
./passthrough mac doctor            # what's there, what's missing, and the fix for each
./passthrough mac deps              # once: xcodegen, the Metal toolchain, Config/Signing.xcconfig, the PC-screen engine
./passthrough mac install           # build Release, check, swap into /Applications, open
./passthrough iphone install        # build and install on the plugged-in iPhone or iPad
./passthrough android install       # build and install on the plugged-in Android phone
```

`deps` copies `Config/Signing.xcconfig` and stops if it can't tell your Team ID; it lists the teams it finds, and `./passthrough mac deps --team <ID>` sets one. Then pair (step 4 below).

To update, rebuild the Mac and the phones from the same commit:

```sh
./passthrough mac update --pull     # git pull --ff-only, rebuild the engine if its sources changed, reinstall
./passthrough iphone update         # and/or: ./passthrough android update
```

To uninstall: `./passthrough mac remove` (add `--purge` to delete its settings and data too), `./passthrough iphone remove --device <name>`, `./passthrough android remove`. Each verb takes `--help` and `--dry-run`, which prints every step without doing it. `./passthrough mac rollback` puts the previous Mac app back.

Before it quits or replaces the Mac app, `install` refuses (unless `--force`) when the new build isn't Release, when it would drop the push key, when the Mac is online through the phone, or while a phone's shell is running on the Mac. `remove` asks for your password once, for the helper and the microphone driver. On a Windows PC, in PowerShell 7 (`pwsh`) in the repository: `scripts/windows.ps1 install` the first time, `scripts/windows.ps1 update -Pull` after that, and `scripts/windows.ps1 doctor` when something's off. It refuses to build from a folder other Windows accounts can change (clone under your user folder, or add `-Force`). `install` and `update` need an administrator account; on a standard account, `scripts/windows.ps1 build`, then open the built `Passthrough.exe` and turn on *Use this PC's shell from your phones* in Settings ▸ Remote access. More in [windows/README.md](windows/README.md).

### What the scripts do

These are the same steps by hand.

**1. Set up the project (once, on the Mac).**

```sh
brew install xcodegen
cp Config/Signing.xcconfig.example Config/Signing.xcconfig   # set DEVELOPMENT_TEAM to your Team ID
xcodegen generate && open Passthrough.xcodeproj
```

`Config/Signing.xcconfig` holds your Team ID and stays out of git. If your Mac's team is a free one, sign the iPhone app with a paid team there; see [Setup](docs/GUIDE.md#setup).

**2. iPhone (and iPad).** In Xcode, run the `Passthrough` scheme on the phone (or `xcrun devicectl device install app` a Debug build) and tap the power button. iOS asks once to add the VPN configuration.

**3. Mac.** Build Release and put it in `/Applications`:

```sh
xcodebuild -project Passthrough.xcodeproj -scheme PassthroughMac -configuration Release \
  -derivedDataPath build/dd-rel -allowProvisioningUpdates build
ditto build/dd-rel/Build/Products/Release/Passthrough.app /Applications/Passthrough.app
```

Quit Passthrough first if it's running (menu bar ▸ power button), then copy it in and open `/Applications/Passthrough.app`. (The script keeps the old one as `build/Passthrough.app.previous`.) On first connect macOS asks you to allow its helper under *System Settings ▸ General ▸ Login Items & Extensions*. Use a Release build: the Release helper refuses a Debug app, so running `PassthroughMac` from Xcode is for development only.

**4. Pair.** Plug the phone in, flip the switch in the menu bar, and type the code the phone shows. For the shell and the screen, turn on Remote shell in the Mac's *Settings ▸ Remote Shell* and plug the phone in once more.

**Android.** Run `./gradlew installDebug` in `android/` (with JDK 25 as `JAVA_HOME`), turn on USB debugging on the phone, and pair the same way.

**Windows PC.** On the PC, build with `scripts/build-windows.ps1` and run `Passthrough.exe` from `windows\artifacts\Passthrough`. Click its tray icon, plug the phone in, and type the code the phone shows into the flyout. Then turn on Remote access in its *Settings ▸ Remote access* (Windows asks for an administrator once) and plug each phone in once more. Build details and what to install first: [windows/README.md](windows/README.md).

**A PC's screen (optional).** The Remote Desktop engine that shows a PC's screen isn't in the repository yet. To build it: `brew install cmake ninja`, then `bash scripts/build-freerdp.sh` before you open the project in Xcode. Without it everything else builds and works, and the PC's screen is left out. More in [Setup](docs/GUIDE.md#a-pcs-screen-the-remote-desktop-engine).

**Phone notifications are optional and come from the build.** To have the Mac tell your iPhone when a shell needs you, put your APNs key (`AuthKey_<Key ID>.p8`, from *Certificates, IDs & Profiles › Keys*) in `Config/` and set `PASSTHROUGH_PUSH_KEY_FILE = Config/AuthKey_<Key ID>.p8` in `Config/Signing.xcconfig` before building the Mac app. Without it the build still works and sends no notifications; the widget and Live Activity still work. When reinstalling, keep that line and the `.p8` in place or notifications stop. Step-by-step setup (which Claude can follow too) is in the [changelog](CHANGELOG.md); more in [Notifications](docs/GUIDE.md#notifications).

The [full setup](docs/GUIDE.md#setup) covers bundle IDs, signing, the wireless link and recovery.

## More

* [**The full guide**](docs/GUIDE.md): every feature in depth, setup, failure recovery, troubleshooting and known limits
* [Wire protocol](protocol/README.md) · [Android notes](android/README.md) · [Windows](windows/README.md) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)

Released under the [MIT License](LICENSE).
