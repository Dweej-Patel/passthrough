# Changelog

What changed between builds, with anything you must do when you rebuild and
reinstall. Each version is also a GitHub release with a Mac and a Windows
download (docs/RELEASING.md); if you build from source, read the **Before you
rebuild** notes first. The Mac and phone apps update together.

## Unreleased

### Added

* **Mac: a phone's microphone is heard without choosing it in each app.**
  While a phone viewing the screen has its microphone on, "Passthrough
  Microphone" is the Mac's input, so dictation and apps that use the Mac's
  input hear the phone; the input the Mac had comes back when the microphone
  goes off (or at the next launch, if Passthrough quit meanwhile). An input
  you chose yourself in between is left alone, and an app set to one
  particular microphone still needs "Passthrough Microphone" chosen in it.
* **Mac: a terminal tab and its session end together.** A session ended from
  a phone or from the Mac app closes its tab in Terminal, instead of leaving
  it on "[Process completed]" (a shell that exits by itself still follows
  Terminal's own setting). And closing a window that **Open in Terminal App**
  opened now ends the session it shows, as closing a terminal the session
  started in always has; ctrl-\ twice or **Stop Showing in Terminal Windows**
  still leave it running.
* **Mac: View All Shells on the panel's This Mac tab** opens the Shells
  window, with how many are running.

### Changed

* **iPhone and iPad: the screen view's menus are one Controls panel.** Which
  display to see, desktops, touch, picture and sound are together in it, each
  with a name and its options in view. Copy, Paste, *Trackpad* / *Direct*, the
  microphone and the keyboard stay in the bar, now one tap each. The Mac's
  displays and *Fit to iPhone* are now one choice, *Show*; with only a monitor
  connected, it says that opening the lid adds the built-in screen.
* **iPhone and iPad: Paste pastes, without iOS asking first.** In the screen
  view's bar and above the keyboard there and in a shell, Paste is now the
  system's own paste button, whose tap is the permission.

### Fixed

* **Viewing a Mac's screen no longer drops when its monitor wakes up.** Some
  monitors lose their connection for a few seconds as they come on, and with
  the Mac's lid closed that ended the view, once or several times over. The
  view now stays on its last frame and goes on when the monitor is back.
* **The monitor stays on while you view a locked Mac.** The lock screen turned
  it off after about 30 seconds, which ended the view too.
* **Mac: Return ends the shell when Passthrough asks *End this shell?*.**
  macOS took the key away from the red button, so only a click worked.
* **iPhone: the Mac's name above its screen can be read in light mode.** It
  was black on black.
* **iPhone and iPad: tapping a notification opens its shell.** The app crashed
  on every tap: it told iOS the tap was handled from a background thread, and
  iOS requires the main one.

## 1.6.0

### Added

* **iPhone and iPad: the Mac widget can show any paired Mac, and its shells.**
  Touch and hold the widget, choose *Edit Widget*, and pick a Mac; left as it
  is, it follows the Mac selected in the app. New medium and large sizes list
  the Mac's running shells, those that need you first, and tapping one opens
  it. Shell names are hidden while the phone is locked.
* **`./passthrough iphone install` asks before starting from scratch.** If the
  app was removed from the device since this Mac installed it, its pairings and
  settings are gone, so the script says so and asks first (`--yes` agrees).

### Fixed

* **iPhone and iPad: the widgets and Control Center buttons are back.** The
  widget extension crashed whenever iOS loaded it, so they were missing from
  the widget gallery.
* **iPhone and iPad: in Trackpad mode, dragging on a zoomed-in screen moves
  the pointer again.** A scroll view turns its own one-finger pan back on when
  it joins a window, and a screen view made after the screen's size was known
  never turned it off again. One-finger drags on a zoomed-in screen then moved
  the view and never the pointer. The view now sets its touch mode again
  whenever it joins a window.
* **iPhone and iPad: End session closes the tab at once.** Ending a shell from
  its tab left "Session ended — read-only" on screen until you closed it too,
  and the shell stayed in the list as exited. Now the next tab shows (or the
  terminal closes, with none left), and the shell leaves the list once the
  computer says it has ended. A shell that exits by itself still shows its log.

### Changed

* **iPhone and iPad: in Trackpad mode a zoomed-in screen stays still while
  you move the pointer.** The view used to follow the pointer at its edges,
  which moved the screen when the pointer was what you meant. Now the pointer
  stops at the edge of what's in view, and the view moves when you press and
  hold (a quarter of a second, a haptic tap), then drag. Dragging on the Mac
  in Trackpad mode is now tap, then touch again and drag, as on a laptop's
  trackpad: a tap holds the button for 0.2 s, and a finger back down within
  that keeps it down until it lifts. It was press and hold, then drag, which
  is still how Direct mode does it. While something is being dragged, a
  zoomed-in view still follows the pointer past its edge. A pause before
  moving the pointer no longer presses the button.

## 1.5.1

### Fixed

* **Mac: Keep awake holds a closed lid as soon as the helper is allowed.**
  When the helper was waiting for its switch in System Settings ▸ General ▸
  Login Items & Extensions, Keep awake held only idle sleep, and turning the
  switch on didn't change that: closing the lid still slept the Mac until Keep
  awake was turned off and on again. The app now notices the switch within a
  second and asks the helper at once. It also checks every 10 s that macOS
  really has lid-close sleep off while Keep awake is on, and asks again if not
  (the helper restarted, or lost the app's connection), so a Mac a phone keeps
  awake doesn't fall asleep in a bag and go offline.

### Changed

* **Mac: allowing the helper, step by step.** On first run, when a pick needs
  the helper, the welcome window opens System Settings on Login Items, says
  which switch to turn on, and moves on by itself once it's on. And whenever
  Keep awake is on (from the Mac or a phone) while the helper isn't allowed, a
  notice at the top of the screen says a closed lid will still sleep the Mac,
  with **Open System Settings**.

## 1.5.0

### Added

* **Mac: system shortcuts go to the Mac you're viewing.** While another Mac's
  screen window is in front with the picture taking the keyboard, ⌃← and ⌃→
  switch that Mac's desktops instead of this one's, and ⌃↑, ⌘Space and ⌘Tab go
  there too, as Windows App and virtual machines do. Before, this Mac took them
  for itself and only a macro could send them. To use them here, click outside
  the window. To keep them on this Mac, turn off **System Shortcuts** in the
  window's toolbar (in full screen, move the pointer to the top of the screen
  to show it) or *Send system shortcuts to the other Mac* in Settings ▸ Macros:
  it's one switch, and it takes effect at once. If the app quits or crashes,
  macOS turns the shortcuts back on by itself. A PC's screen window is
  unchanged: ⌘Tab still switches apps on this Mac.

### Fixed

* **Mac: another Mac's screen window goes full screen.** The app has no Dock
  icon or menu bar of its own, and macOS offers full screen only to an app
  with one, so the green button only zoomed and the menu bar was another app's.
  The window now takes both while it's open, as a PC's screen window does.
* **Mac: the ⌃ ⌥ ⇧ ⌘ buttons in Settings ▸ Macros are readable.** The step
  row squeezed them into slivers, which made it easy to press the wrong one.

## 1.4.1

### Fixed

* **Mac: the top apps list no longer keeps a processor core busy.** While
  connected, the list kept one `nettop` running, and a running nettop uses
  more than a whole core whatever its sample interval (about 1.3 cores,
  measured on macOS 27.2 with ~1,000 sockets open), so the Mac ran hot and
  its fans spun for as long as the phone was connected. Now it runs `nettop`
  for a single sample every two seconds, about 40–50 ms of processor time
  each. The list updates as often as before and counts the same way.
* **Windows: the .NET runtime's December security fixes.** The Windows
  build carries its own .NET runtime; it now has 10.0.16 (December 8, 2026,
  23 CVEs fixed) instead of 10.0.15. The build needs the .NET 10 SDK 10.0.405
  or later (`global.json`).

### Before you rebuild

* **Windows:** install the .NET 10 SDK 10.0.405 or later (`winget upgrade
  Microsoft.DotNet.SDK.10`, or `scripts/windows.ps1 deps` on a PC without
  one).

## 1.4.0

### Added

* **iPhone: shells listed by project.** The Shells tab puts a computer's
  shells under the project each is in, worktrees of one repository together,
  most recently active first, with the branch beside each and a picture of
  what it runs. Shells with no output for over a day are listed apart, with
  one button that ends them all. The Mac tells the phone where each shell is
  (`place` in the session list, `protocol/README.md`). It reads each shell
  on its own, away from everything else, and again only after the shell has
  printed something, so a shell in a folder on a sleeping disk or a lost
  network share holds up nothing but its own place, and a shell left alone
  isn't read at all. With an older Mac, or a PC, the list is as before.
* **Passthrough Remote 1.1** (App Store, in review) has the shell list by
  project, with shell names shown everywhere from 1.3.0. The list by project
  needs Passthrough 1.4.0 or later on the Mac.

### Fixed

* **Mac Shells window: a shell the phone has left is drawn at the window's
  size.** A phone stays attached to the last shell it opened, and the shell
  kept the phone's size after the phone went back to its list: the Shells
  window showed it at iPhone width until typed into, and went back to it on
  switching shells. Now a phone that isn't showing a shell no longer sets
  its size: the shell keeps its size, and the Shells window draws it at its
  own. Opening the shell on the phone again takes the phone's size back.

## 1.3.0

### Added

* **Mac: a Shells window.** Every shell running on the Mac in one window,
  opened from the menu-bar panel's shells line or a shell's *Open*: the list
  down the side and the selected shell live beside it, typed into right there
  with no Terminal window, next to whoever else has it open.
  - Shells sit under the project they are in, a checkout and its worktrees
    together, with the branch beside each and a picture for what it runs;
    ones idle for over a day are listed apart. Search finds a shell by name,
    project or branch.
  - Point at a shell for a button that ends it, select several (⌘A for all)
    and end them together, or use *Clean Up* to end the ones untouched for a
    day, 3 days or a week, or all of them. The question is answered with
    Return (Esc cancels, Tab moves between the two buttons).
  - A shell is drawn at the size it has (a wider terminal window's, a
    phone's), in smaller text when it has to be, so its lines wrap where the
    program put them; typed into here, it takes this window's size. Looking
    at a shell changes nothing in it, so one left alone stays in the idle
    list.
  - While the window is open Passthrough is in the Dock and the app switcher,
    its Dock icon counts the shells that need you, and a *Shell* menu has
    ⌘1–9 to jump to a shell, ⇧⌘[ and ⇧⌘] for the previous and next, Rename,
    Copy Folder Path, Show Folder in Finder and ⌘⌫ to end.
* **A shell's name shows everywhere.** Renaming a shell on an iPhone or
  iPad now names it on the Mac too: the Mac's list, its other phones and
  computers and the shell's entry in Shell History all show the name, and
  clearing it brings back the title. The rename prompt opens with the name
  selected, and offers the last command typed in the shell as a name
  (*Use "yarn dev"*). With an older Mac or a PC the name stays on the
  phone, as before, and the prompt says which it will be. A line typed at a
  password prompt is never a shell's title or its last command, even when
  the output after it happens to hold the same text. Protocol: a `rename`
  message, `rename` in `host` for a host that takes it, and `lastLine` in a
  session's entry (`protocol/README.md`).

## 1.2.0

### Before you rebuild

* **Downloads for the Mac and Windows.** Pushing a `v<version>` tag (or running
  *Actions ▸ Release*) builds `Passthrough-<version>.dmg` (Developer ID,
  notarized; `scripts/release-mac.sh`) and `Passthrough-<version>-Setup.exe`
  (`windows/installer/Passthrough.iss`) onto a draft GitHub release. The Mac
  download needs a paid team's Developer ID set up first, and never carries a
  push key; the Windows installer can be signed with an optional certificate.
  Setup and what each does: [docs/RELEASING.md](docs/RELEASING.md). Building
  from source is unchanged, except that the Mac app's version now comes from
  `MARKETING_VERSION` (1.0.0) instead of a fixed 1.0.
* **Windows: Remote access now runs as a background service, and needs a
  self-contained build.** Build with `scripts/build-windows.ps1` and run
  `Passthrough.exe` from `windows/artifacts/Passthrough`. Turning Remote
  access on (or *Finish setup*, if you used it before) asks Windows for an
  administrator once: it installs the service into `C:\Program
  Files\Passthrough`, and from then on Start at login and the Start menu run
  the installed copy. The service has an identity of its own, so **plug each
  phone in once** afterwards; until then phones can't reach the PC's shell.
  Your phones' access, your relay and its token move into the service; this
  account's copies are deleted.
* **Windows: phones on the same network or Tailscale reach the PC directly**
  (Windows 11 and Server 2022; Windows 10 has no TLS 1.3 server, so phones use
  the built-in connection there). The service listens on TCP 7893, TLS 1.3
  only, with a key that can't leave the PC, and names itself on the network as
  the PC's host name. The firewall rule lets in the local subnet and the
  private and Tailscale ranges only.
* **Windows: the PC's screen, through Remote Desktop.** The Mac shows it in
  a window once a phone shares the PC with it, and the iPhone and iPad show it
  in their screen view (docs/GUIDE.md, *A PC's screen*). Settings ▸ Remote access ▸ *Screen* sets it up
  behind one administrator prompt. If Remote Desktop was off, Passthrough turns
  it on blocked from the network (its own firewall rules, which a block makes
  win over any allow rule), with Network Level Authentication required. If you
  already use Remote Desktop open on your network, it is left exactly as it is,
  and Settings offers to close it to the network. Each phone gets a *Screen*
  box, off at first. The service relays only to Windows' own Remote Desktop
  (it checks who answers on the port), tells the phone which certificate to
  expect, refuses any connection that doesn't use Network Level
  Authentication, and caps quick sign-in attempts below Windows' own lockout.
  Removing Passthrough puts back every Remote Desktop setting it changed and
  nothing else.
* **Windows: Stay awake on mains power**, and phones are told when the PC
  goes to sleep, shuts down or has Remote access turned off. A connected phone
  keeps the idle timer off for as long as it is connected and a minute after.
* **Windows: after `--update`, restart the tray app.** Quit Passthrough from
  the tray and open it from the Start menu. The service updates at once; the
  tray app runs the new build only once it is started again. Several fixes run
  inside the tray app: the taskbar, the hand-off after Turn on, quitting.
* **Windows: build from a folder only you can write to, on a PC with other
  accounts.** Setup copies the build folder into Program Files behind your
  administrator prompt, and it doesn't yet check who else can change that
  folder. `D:\` and other second drives let every account change files by
  default (windows/README.md, SECURITY.md).

* **Update the Mac, the phones and the PC together.** Sharing a computer
  (`computerGrant`, `computerPass`, `listComputers`) and the PC's screen need
  this build on every side; there are no compatibility shims. Install the Mac
  app as a Release build (docs/GUIDE.md › Setup): the Release helper refuses a
  Debug app.
* **Saved Windows logins: type the PC's password once more**, on the iPhone
  and on the Mac. A saved login is now kept with the PC's keys (the certificate
  and iroh id its shell connection proves) and used only while they are the same;
  logins saved before this aren't used.
* **A PC's screen needs the Remote Desktop engine, built by hand.** It isn't
  committed yet. Run `brew install cmake ninja`, then
  `bash scripts/build-freerdp.sh`, before you open the project in Xcode; it
  writes `Vendor/FreeRDP/FreeRDP.xcframework`. Without it the Mac and iPhone
  apps build and work as before, and the PC's screen is left out (the Mac's PC
  Screen window says it isn't in this build).

* **Phone notifications now take their push key from the build, not from
  Settings.** The *Team ID*, *Key ID* and *Choose .p8* fields in
  *Settings › Remote Shell › Notifications* are gone. To keep notifications:
  put your APNs key in `Config/` (`*.p8` is gitignored), add
  `PASSTHROUGH_PUSH_KEY_FILE = Config/AuthKey_<Key ID>.p8` to
  `Config/Signing.xcconfig` (plus `PASSTHROUGH_PUSH_KEY_ID` if the file isn't
  named `AuthKey_<Key ID>.p8`), run `xcodegen generate`, and rebuild the Mac
  app. The team is `DEVELOPMENT_TEAM`, or `PASSTHROUGH_PUSH_TEAM_ID` if the
  key belongs to another team (the iPhone app's, when the Mac uses a free
  team). The build stops with an error if the file named is missing or isn't
  a key.
* Without that line the Mac app builds and runs as before but sends no
  notifications, and the Notifications section is hidden. The iPhone's widget
  and Live Activity still show a shell that needs you.
* The key is now inside `Passthrough.app`: don't give a built app to anyone
  else; let them build their own with their own key.
* **iPad support: update the iPhone, the iPad and the Mac together.** The
  iPhone now links an iPad over its Personal Hotspot only, and the iPad learns
  which network is the hotspot from those links, so an older build on either
  side gets this wrong (an older iPhone also links over a Wi-Fi network both
  share). There are no compatibility shims. The Mac needs the new build too,
  for an iPad on the cable, for `internetFrom` (which iPhone the iPad uses) and
  for `goodbye`. Both iOS targets now build for iPad (`TARGETED_DEVICE_FAMILY`
  1,2); run `xcodegen generate` before building. The iPad's tunnel extension
  links `Vendor/HevSocks5Tunnel/HevSocks5Tunnel.xcframework`, which is checked
  in (`scripts/build-hev.sh` rebuilds it with the macOS library).
* **Screen view: update the Mac and the phone together.** The screen
  stream's `hello` changed (it now says what to show) and the Mac no longer
  draws the pointer into the picture: an older phone on a new Mac would show
  no pointer, and an older Mac doesn't understand the new `hello`. No
  compatibility shims.

#### Setting up the push key, step by step (for a person or for Claude)

If Claude (or another coding agent) is doing the rebuild, it should follow
these steps as written and check each one before building.

1. **Find the key.** Look for an `AuthKey_<Key ID>.p8` file: first in `Config/`,
   then with `mdfind -name AuthKey_ | grep '\.p8$'`. Use only the file name to
   decide; never print the file's contents.
2. **No key anywhere?** Only the account owner can make one: at
   developer.apple.com › *Certificates, IDs & Profiles* › *Keys*, add a key with
   *Apple Push Notifications service (APNs)* and download it. Apple lets you
   download it only once, so keep a copy somewhere safe (a password manager).
   An agent should ask the person for the file, not make the key itself. If
   they don't want notifications, skip to step 5: the build works without them.
3. **Put it in place:** move it into `Config/` (for example
   `mv ~/Downloads/AuthKey_ABC123DEFG.p8 Config/`) and run
   `git check-ignore Config/AuthKey_ABC123DEFG.p8`, which must print the path
   (it is ignored, so it can't be committed).
4. **Name it in the config:** add
   `PASSTHROUGH_PUSH_KEY_FILE = Config/AuthKey_ABC123DEFG.p8` to
   `Config/Signing.xcconfig` (add `PASSTHROUGH_PUSH_KEY_ID = ABC123DEFG` too if
   the file isn't named `AuthKey_<Key ID>.p8`). `DEVELOPMENT_TEAM` there must be
   the team the key belongs to, or set `PASSTHROUGH_PUSH_TEAM_ID` to the
   key's team (it must be the team that signs the iPhone app).
5. **Regenerate and build:** `xcodegen generate`, then build the Mac app
   (Release for /Applications, as in docs/GUIDE.md › Setup). The build log
   says either `Bundled push key <Key ID> for team <Team ID>.` or
   `No PASSTHROUGH_PUSH_KEY_FILE: building without phone notifications.`
6. **Check the built app:**
   `ls build/Build/Products/Release/Passthrough.app/Contents/Resources | grep AuthKey_`
   shows the key when notifications are on.
7. **After installing:** open *Settings › Remote Shell › Notifications* on the
   Mac (it reads *Ready*), turn on *Settings › Notifications › Tell me when a
   shell needs me* on the iPhone, and click *Send Test Notification*.

### Fixed (Mac: the pairing code was slow to show)

* **A phone's pairing code shows within seconds.** When the phone on the
  cable wasn't answering yet (its app not open, the cable just plugged in, or
  the phone had removed this Mac), the Mac waited 10 s, doubling to 2
  minutes, and on an idle Mac only looked every 10 s, so a code could take a
  minute to appear. Plugging in still tries at once; after that the Mac tries
  again after 1, 2 and 3 s, every 5 s for about a minute, then every 30 s.
  Errors only the user can fix (a pairing that can't be proved, a version
  mismatch) still back off to 2 minutes, a phone with its app closed adds
  one log line rather than one every few seconds, and a pairing that lost
  its channel says why when the code comes back.

### Added

* **Mac: Sharp Text for a PC's screen.** The PC Screen window asked Windows
  for a desktop the size of the window in points, so on a Retina display each
  Windows pixel was stretched over four and text looked soft next to Windows
  App. **Sharp Text** (toolbar, or the Windows menu) asks instead for the
  display's own pixels and raises Windows' scale to match (200 % on a Retina
  Mac, the largest step that fits within 4096 pixels a side and 8.3 million in all), so things stay
  the same size and are drawn crisply. Off by default: it changes Windows'
  scale for the session, which the window otherwise never does, and some
  older apps on the PC handle that badly. Remembered on this Mac for every PC.
  On a display at 1x it changes nothing.
* **Mac: the clipboard and files, with a PC you're viewing.** The Mac's PC
  Screen window now shares the clipboard with the PC as a Mac's window does
  with another Mac: copy on either and paste on the other (text, images and
  files), and drag files from Finder onto the window to drop them on the PC.
  Before, it had only *Send Clipboard* and *Copy from PC*, text only; those
  stay for when sync isn't running. **Sync Clipboard** in the toolbar turns
  it off. Only the Mac changed: the PC already synced with computers viewing
  it, and needs Passthrough running in the Windows account that shared it.

* **Passthrough Remote, the App Store app.** A new iPhone and iPad target
  (`PassthroughRemote`, built with `PT_REMOTE`): shells, the screen and the
  Mac's switches, without internet sharing. It runs the control channel only
  while open (`PassthroughService.Options.sharesInternet` off: no SOCKS5
  server, no wireless link), has no packet tunnel extension, and leaves out the
  iPad's "Internet through iPhone". Its own bundle ID, app groups, keychain
  items, link scheme and icon keep its data apart from Passthrough's. A
  computer keeps one pairing per device, though: use one of the two apps on a
  given device with a given computer (docs/APP_STORE.md).
  It has no notifications (store users have no Mac that could send them).
  `./passthrough iphone install --remote` installs it; CI builds it and checks
  the binary with `scripts/check-remote-app.sh`. Settings ▸ Acknowledgements
  (both apps) lists the open-source licences. docs/APP_STORE.md has the steps
  left for the account holder and the review notes; docs/PRIVACY.md is its
  privacy policy.

* **Passthrough and Passthrough Remote on one iPad no longer block each other
  on the cable.** Both answer a computer on the same port, and on an iPad both
  answer from the app itself. The one opened second never got the port (and
  said it was listening), so a computer plugged in reached nothing: no pairing
  prompt. Now an app that answers only while open gives up the port in the
  background and takes it back in front, and the control service retries a
  port it could not get (or lost while suspended) until it has it, saying so
  in the log. A phone sharing internet from the app or the VPN extension keeps
  its port as before. Remote's lock screen, unlock prompt and widgets also
  name Passthrough Remote, not Passthrough.

* **A pairing a computer no longer accepts says so on the phone.** A Mac
  that holds a different pairing for an iPhone or iPad than the one the app
  proves (as when Passthrough and Passthrough Remote on one device pair with
  the same Mac) now tells the app before hanging up (`error`
  `pairing_replaced`), and the app shows why under that computer, with a
  Forget button and how to pair again. A dropped or failed connection never
  shows it. The Mac's "could not prove it is paired" message names the same
  cause. Pairing itself is unchanged; Windows doesn't send the reason yet.

* **Phones say what they offer, and versions only need to be new enough.** A
  phone's `welcome` now lists `offers` (`internet`, `remote`). The Mac never
  routes through a phone that leaves out `internet` (Passthrough Remote, the
  planned App Store app): it stops a connect as soon as the phone says so, doesn't
  link it for the wireless link, hides the Internet switch while Remote shell
  is on, and names it as a remote in the panel. A phone that sends no list (every phone
  until now, and Android) offers everything, as before. Each side also has an
  oldest version it still talks to, instead of needing an exact match, so a
  newer phone or computer is let in and the newer side decides
  (protocol/README.md). The full app keeps updating in step with the Mac;
  Remote won't once it's public. Nothing changes for the apps you have today.

* **iPhone and iPad: a PC's screen, in normal builds.** It's no longer behind
  the developer switch (`-PTWindowsScreen`, `./passthrough iphone install
  --pc-screen`): a Release build with the Remote Desktop engine shows it, as
  the Mac's PC Screen window does. A build without the engine says the PC's
  screen isn't in this build; the shell works. `--pc-screen` is still
  accepted and does nothing.

* **Mac: macros for another Mac's screen.** A Mac screen window has a
  *Macros* menu at the top, with any macro you pin as its own button: keys this
  Mac would keep for itself (⌃← and ⌃→ for the other Mac's desktops, ⌃↑ for
  Mission Control, ⌘Space), text, the 🌐 key (two presses start dictation
  there) and pauses, in any order. Make and change them in Settings ▸ Macros.
  *Hold 🌐* holds the other Mac's 🌐 key down until you click again
  (push-to-talk dictation with its microphone). *Type* opens a box on this
  Mac, so this Mac's dictation (Wispr Flow too, whose text didn't reach the
  other Mac) and input methods work; Send types it on the other Mac.
* **Mac: this Mac's microphone for another Mac.** A Mac screen window's
  *Microphone* button sends this Mac's microphone to the other Mac's
  *Passthrough Microphone* input, as an iPhone's screen view can, so
  dictation there (the Mac's own, or Wispr Flow set to that input) hears you
  here. A screen pass could not be the microphone before; it still can't
  hear the other Mac's sound or hide its display. Both Macs need this build,
  and the other Mac needs *Phone as microphone* installed (Settings ▸ Remote
  Shell). macOS asks this Mac for the microphone the first time.
* **iPhone and iPad: see any of the Mac's displays.** A Mac with more than
  one display lists each by name at the top of the *Desktops* menu; choose one
  to see and control it instead of the main display. The choice lasts for the
  view, and if that display is unplugged the view goes back to the main one.
  Needs this build on the Mac and the phone; with an older build on either
  side the main display is shown, as before. The Mac's and the PC's own
  screen windows still show the main display.
* **Two Macs share a clipboard while one views the other's screen.** Copy on
  either and paste on the other: text, images and files (up to 500 MB a copy;
  a copy of more than 50 MB of files asks first). Only what you copy after
  the window opens goes across. Drag files onto the window and the other Mac
  drops them right where you let go: a folder, the desktop, an app (its
  pointer moves by itself for a moment; drops have no size limit). Files that
  come across are marked as downloaded. **Sync Clipboard** in the window's
  toolbar turns it off; on the shared Mac the panel says who is syncing, a
  notice says when files are dropped, and Settings ▸ Remote Shell ▸
  *Computers with access* has a switch. What an app marks as secret, as most
  password managers do, never goes across, and phones keep their Copy and
  Paste buttons. Both Macs need this build (an older one answers that it
  can't sync).

* **A PC shares a clipboard with a Mac too (Windows).** While a Mac's screen
  is open in a window on the PC, copy on either and paste on the other, and
  drag files from Explorer onto the picture to drop them on the Mac.
  **Sync clipboard** in the window's toolbar turns it off. A PC being viewed
  syncs its clipboard with the computer viewing it and takes the files it
  drops, once that computer's build asks for it; the switch is under
  Settings ▸ *Computers with access*. What a password manager marks as secret
  never goes across.

* **The Mac's menu-bar panel, in two tabs.**
  - Above the tabs, always: the header, shells waiting on a question, and anyone viewing this Mac's screen (with **Stop**).
  - *This Mac*: pairing, the three switches and Details (the flow map, speeds, top apps), as before.
  - *Remote · N*:
    - *Who can reach this Mac*, one row that opens Settings ▸ Remote Shell;
    - *On this Mac now*, which was *From your phone*: each session says who opened it (*From \<phone or computer\>*), with **Open here** or **Stop Showing Here**, and **End Session…** in the row's menu;
    - *Your computers*: other Macs' screen passes and PCs in one list, each with its state.
  - The panel remembers the last tab. A phone waiting for its pairing code brings *This Mac* forward.
* **The Mac lists the computers it let in, and the ones it can reach.** Settings ▸ Remote Shell:
  - *Computers with access* (new): each computer a phone gave access to this Mac, which phone shared it and when, and what it may do and has open. **Stop** ends what it has open now; **Revoke…** takes its access away, whichever phone shared it. The notice for a new computer points here. Other Macs' screen passes are listed here too (*Mac · screen pass*, with **Remove…**), in place of *Macs that can see this screen*.
  - *Computers this Mac can reach* replaces *Other Macs' screens*. It lists PCs and other Macs' screen passes, with **View**, **Forget Saved Sign-In** and **Remove…**. **Remove…** also clears an older copy of a computer that blocks sharing it again.
* **iPhone and iPad: one Share row, and a computer switcher on Shells and Activity.**
  - **Share with another computer…** replaces *Share screen with a Mac* and *Share with another computer*. Where the host doesn't let this phone share, the row stays, greyed out, with the switch to turn on. A Mac with sharing off still offers its screen to your other Macs, as the screen pass did before.
  - The sheet offers each computer only what it can open: a PC the shell, and the screen only from a Mac; a Mac another Mac's screen as a screen pass, or a PC's screen. A Mac isn't offered shells.
  - With two or more computers, the *Shells* and *Activity* titles are a computer switcher.
  - A PC is called a PC everywhere, and its Activity tab says it doesn't record activity yet.
* **One command for each job on the Mac, iPhone and Android.** `./passthrough mac|iphone|android doctor | deps | build | install | update | remove` (and `rollback` on the Mac).
  - `doctor` changes nothing; `--dry-run` shows what any command would do.
  - Before it replaces the Mac app, `install` and `update` refuse (unless `--force`) a Debug build, a lost push key, a Mac online through the phone right now, or phones' shells still running. The app it replaced is kept for `rollback`.
  - `remove` takes the helper, the microphone driver and the login item with it; `--purge` also deletes settings and history.
* **Windows: one command for each job.** `scripts/windows.ps1 doctor | deps | build | install | update | reinstall | off | remove`.
  - `update` restarts the tray app by itself.
  - `doctor` changes nothing.
  - `-WhatIf` shows what a command would do.
  - It refuses to build or install from a folder another account on the PC can change, unless `-Force`. It builds into `%LOCALAPPDATA%\PassthroughBuild` (windows/README.md).
* **Windows: the tray and Settings, reorganised around what you use.**
  - The flyout's header follows Remote access, not the cable: off, reachable, needs a look (and why), or who is on the PC now.
  - Notices and anyone viewing the screen (with **Stop**) sit above two tabs, which the flyout remembers:
    - *This PC*: the phones on the cable and Stay awake;
    - *Remote · N*: who can reach the PC, who is on it now (each with **Stop**) and Your computers.
  - Settings has four pages: General, Remote access, Computers with access and Advanced.
    - Each phone has one row: Screen, Share, Stop, Revoke… and Forget…. Before, a phone was listed once for its pairing and again for its access.
    - Computers with access get **Allow screen** and **Revoke…**.
  - The first Turn on can set up the screen in the same administrator prompt.
  - Quit asks first when phones have shells open or Remote access is on.
  - Notices:
    - a granted phone's notice offers **Not now** in place of **OK**;
    - Revoke from a notice asks first;
    - the Remote Desktop notice opens Settings;
    - Windows notifications say what happened.
  - Esc closes the flyout, and buttons name their phone or computer for Narrator.

* **A host tells a phone which computers it gave access to there**
  (`listComputers` / `computerList`, protocol/README.md *Computers*), and tells
  it again whenever that changes: what each may do now, what waits for the
  host's owner, and whether it is connected. A phone can take any of them back
  at any time. The PC and the Mac answer it (each lists only the computers the
  asking phone shared), and the iPhone's Share sheet shows the list with
  **Remove Access**. An older host doesn't answer, and the sheet goes by what the
  phone remembers sharing.
* **Share with another computer** (iPhone and iPad). Open a computer, tap
  *Share with another computer…*, pick *Screen only* or *Shell and screen*,
  pick the computer that should use it and confirm with Face ID. That computer
  then uses it from anywhere, without the phone. Shown only where the host
  allows this phone to share: on a Mac, *Settings › Remote Shell › Phones with
  access › May share access with other computers* (new, off at first); on a
  PC, its *Share* tick. A Mac grants at once and leaves a notice with
  *Revoke*. A PC gives the shell at once and holds the screen until its owner
  clicks *Allow screen* on the PC's notice or in *Computers with access*. The
  access lasts while the sharing phone keeps its own. Take it back from the
  phone's Share sheet, or on the host in *Computers with access*. Not on
  Android.
* **A PC's screen on the Mac.** A Mac given a PC's screen lists it under
  *Your computers* in the menu-bar panel; *View …'s screen* opens a *PC
  Screen* window after Touch ID, then asks for the Windows account's password
  (not the PIN), which *Remember on this Mac* keeps behind Touch ID. It asks
  first when someone is using the PC, sizes the PC's desktop to the window,
  reconnects by itself up to three times after a drop, and has a *Windows* menu
  in the menu bar (Ctrl+Alt+Del, Start, Task View, Alt+Tab, Show Desktop,
  Close Window, *Send Clipboard*, *Copy from PC*, *Forget Saved Sign-In*).
  The Remote Desktop engine runs in a sandboxed helper inside the app
  (`macOS/ScreenEngine`), never in the app; it needs Remote shell on on the
  Mac.
* **A PC's screen on the iPhone and iPad.** First behind a developer switch,
  now in normal builds (see *iPhone and iPad: a PC's screen, in normal
  builds* above). It signs in with the Windows password (remembered
  behind Face ID if you choose), with a Windows menu, the Windows key and
  Windows' three-finger swipes, and the desktop takes the device's shape.
* **The iPhone and iPad app knows a PC from a Mac.** A paired PC shows as a
  PC: its own words, only the rows a PC has (no Internet, Keep awake or VPN),
  its Lock when it allows it, its own setup steps, why its
  shell can't start (nobody signed in, someone else signed in, Passthrough
  not open there, Shell off for this phone), and why it can't be reached
  when it said so (asleep, Remote access turned off, shut down). New shell
  becomes a split control when the computer lists several shells, and
  remembers the last one per computer. A PC's Screen row is dimmed: its
  screen comes in a later version, and the app never offers it the Mac's
  Screen Sharing login. The switcher is *Your computers*; "New session" is
  "New shell" everywhere. A Mac reads as before. Nothing to do when you
  rebuild.
* **Android knows a PC.** A paired Windows PC shows as a PC: its own words, only
  the rows a PC has (no Internet, Keep awake or VPN; Lock, and a dimmed Screen
  row saying Android can't show it), why a shell can't start (nobody signed in,
  Passthrough closed there, Shell off for this phone), why it went away (asleep,
  Remote access turned off, shut down), its own setup steps, and a split New
  shell that picks among its shells and remembers the last one. The switcher is
  *Your computers*. A Mac reads as before. Nothing to do when you rebuild.
* **A Windows tray app (first stage).** `windows/` holds a C# port of the host
  side: a tray flyout that lists the phones on the cable, pairs an iPhone or an
  Android phone with the six-digit code and shows its live status. An iPad is
  listed and marked as not supported yet. Each phone gets its own pairing,
  named after the phone; Settings lists them all,
  attached or not, and can forget any of them. When a phone can't be reached
  the row says why (for example that Passthrough isn't running on it) and the
  PC retries with the Mac's back-off. Failures go to a log in
  `%LOCALAPPDATA%\Passthrough`, and when starting fails with an error the app
  shows it and exits instead of staying invisible. It does not carry internet yet, and has no shell, screen, wireless
  link, VPN layer or keep-awake. The phones and the wire protocol are
  unchanged. iPhone needs Apple Devices from the Microsoft Store; Android needs
  platform-tools; the PC needs the .NET 10 Desktop Runtime. On Windows the
  iPhone link goes over loopback TCP, which the
  [guide](docs/GUIDE.md#windows) explains. The app has not been run on a real
  PC yet. Nothing to do for existing Mac or phone builds. See
  [windows/README.md](windows/README.md).

* **One Mac can see and control another's screen.** On the iPhone, open a
  Mac and tap *Share with another computer…*, pick your other Mac and confirm
  with Face ID. That Mac gets a screen-only pass and opens the screen from
  Passthrough's menu (*Remote* ▸ *Your computers*), on the local network or from anywhere
  over iroh, without the phone, after Touch ID or the password on that Mac.
  Controlling the screen means typing into any app on it, Terminal included,
  but the pass can't open Passthrough's shells, hide the shared Mac's
  display or end your phone's view of it, and the shared Mac shows a notice
  when a pass is made. Remove it in *Settings › Remote Shell* on the shared Mac (on
  the other Mac, removing it only forgets that Mac's copy). It stops working
  when the phone that shared it loses access or its Screen permission there.
  The other Mac also holds the shared Mac's relay token, if it has one. Both
  Macs and the iPhone need this build. Not on Android yet.

* Screen view, far away: the Mac now keeps as many frames in flight as fit in
  the round trip (it was two, so a phone 100 ms away got about 20 frames a
  second) and lowers its bitrate when frames start arriving late, then raises
  it again.
* Screen view: *Picture* in the desktops menu: *Sharp* (crisp text, 60 fps,
  as before), *Smooth* (crisp text at 120 fps on ProMotion iPhones and
  iPads) or *Fast* (120 fps, slightly softer text, keeps moving on a slow
  link). And with *Fit to this iPhone/iPad*, *Text size*: *Larger text*,
  *Default* or *More space*.
* Screen view: *Use Here*. When the Mac's screen is open on another device
  too, a banner says so; *Use Here* ends the view there (it shows "open on
  …" with its own *Use Here* to take it back) and gives this device the
  display made for it.
* Screen view: pinch and rotate reach the Mac app under your fingers (Maps,
  Photos, Preview, Safari's zoom), as from a Mac trackpad. With *Fit to this
  iPhone/iPad* they always do, and a three-finger double-tap zooms the view;
  on the Mac's own display pinch still zooms the view unless *Pinch and
  rotate go to …* is on. It uses an undocumented macOS event (as Mac Mouse
  Fix does), checked on macOS 27.
* Screen view: momentum scrolling. A two-finger scroll that ends moving
  carries on and slows like a Mac trackpad's; touching the screen stops it.
* Screen view: a spinner or streaming text alone, with no one touching the
  phone, goes at 15 frames a second, back to full speed at the first touch.
* Screen view: HEVC instead of H.264 where the phone decodes it (every
  supported iPhone and iPad): a little sharper for the same bits.
* Screen view, slow links: when the bitrate gets too low for the picture's
  size, the Mac sends a smaller picture (¾, then ½ each side) rather than a
  blurry full-size one, and the full size again once the link allows it.
  Keyframes, which are big whatever the bitrate, shrink with it.
* Screen view: the desktops menu says how you're connected (your network,
  directly, or through a relay), and the view says so once if it stays on a
  relay, the likeliest reason for lag.
* Screen view: the phone draws the Mac's pointer itself, so it moves the
  moment your finger does instead of a round trip later.
* Screen view: *Screen shape › Fit to this iPhone/iPad* (in the desktops
  menu). The Mac makes a display in the device's shape and resolution, turns
  with it, and mirrors its own displays onto it while you view, so the
  desktop fills the screen at a readable size, clear of the Dynamic Island
  and the view's controls. The default is still the
  Mac's own display, as before. It uses macOS's private virtual-display API
  (as Sidecar and DeskPad do); if that fails the view says so and shows the
  Mac's own display.

* Shell status: sessions say what Claude Code is doing (working, needs you,
  done); the widget and Live Activity show a shell that needs you.
* Notifications: a Mac tells the iPhone when a shell needs it or finishes a
  long task, through Apple's push service, sealed end to end.
* A long session's replay restores its terminal modes, so full-screen programs
  reattach on their own screen.
* iPad: **Internet through iPhone**. On the iPhone's Personal Hotspot, the
  iPad's traffic leaves from the iPhone's own network stack through
  Passthrough, not as hotspot data. Its tunnel holds every route and runs
  tun2socks to the link the iPhone dials in on; with the link down the iPad is
  offline on purpose, with **Use hotspot data instead**. It runs only on the
  iPhone's hotspot (known by its DNS server, or learned from a first working
  link), and steps aside within seconds anywhere else.
* iPad: pairs with its iPhone by a QR code (one-time, five minutes). On the
  iPhone: *iPhone* tab › *Paired devices* › **Pair › Scan an iPad's code**,
  then Face ID.
* iPad as the Mac's remote: it pairs over the cable and gets the shell and
  screen like a phone, but the Mac never routes through it. With an iPhone
  attached too, the Mac's panel offers **Pair iPad** (the Mac talks to one
  device at a time and the iPhone comes first). The Mac's panel says which
  iPhone the iPad gets its internet from, and *Phones with access* shows it
  as an iPad, under the name it goes by now. On iPad, Apple Pencil clicks and
  drags where it touches on the Mac's screen, and double-tap (or squeeze)
  right-clicks. On iPad the screen view
  fills the display under a floating bar, and a trackpad, mouse or hardware
  keyboard goes straight to the Mac.
* iPhone: *Sharing with* lists the Macs and iPads using it right now, and
  *Paired devices* lists both.
* Screen view: the iPhone or iPad as the Mac's microphone. A microphone
  button in the screen view sends your voice to the Mac, where it is a
  "Passthrough Microphone" input device that dictation and call apps can
  listen to. The device is an audio driver the Mac app carries: install it
  under Settings › Remote Shell › *Phone as microphone* (the root helper
  copies it into `/Library/Audio/Plug-Ins/HAL` after checking its signature,
  and the Mac's sound stops for a moment while its audio restarts). The
  microphone is on only while its button is, and goes off when the view
  closes or the app leaves the screen. While it is on, any app on the Mac
  that may use a microphone can hear it.

### Fixed (Windows, from the security and code review)

* Opening a shell on another computer from the tray put that computer's name
  on Windows Terminal's command line, where a `;` starts another command: a
  computer named that way could run a program on the PC. The name now reaches
  only the terminal's title, set from inside it.
* Removing Passthrough could leave Remote Desktop on and open to the network
  when Windows' own Remote Desktop rule was already on before setup.
* A view of the screen that was just starting could outlive Screen being
  turned off or Stop. A computer a phone revoked kept its shells running.
* A refused Remote Desktop attempt could write the end of the Windows account
  name to the service's log.
* An account removed from Remote access kept its tray app's link to the
  service until it restarted.
* The service and its libraries look up Windows' system libraries in System32
  only.
* After Turn on, the copy you started didn't hand over to the installed one.
* A shell that failed to start left its console process and handles behind.
  Closing a shell could, in rare timing, hang every shell.
* Quitting could skip ending phones' shells. Stopping the service could crash
  it.
* The taskbar is kept on top after a Remote Desktop resize, but no longer over
  a full-screen video or game.
* The notice for a computer given only the screen no longer says it was given
  the shell.

### Fixed (iPhone and Mac, from the security and code review)

* **The Mac app no longer quits at start with Remote shell on.** #80 watched
  the endpoint's home relay with iroh-ffi's `watchHomeRelay` and
  `watchNetworkChange`, which panic when called from Swift ("there is no
  reactor running"), so the app exited as its iroh endpoint started. The
  status refresh reads and logs the home relay instead, every 5 s.
* **A Mac that stops answering through its relay recovers by itself.** After
  the Mac's way online changes (the tunnel through a phone going away), its
  iroh endpoint could stay deaf to its relay for hours while the app showed it
  online. The Mac now checks once a minute that it answers through its own
  relay, as a phone would, and starts a new endpoint after two misses (not
  while a phone is connected over it; at most every five minutes, waiting
  longer after each restart that didn't help, up to an hour). Phones (iPhone,
  iPad and Android) also try n0's other public relays when the one the Mac last named doesn't answer, and
  take the first that does at once. Logs name relays privately.
* **Connections from anywhere can go direct again instead of staying on the
  relay.** The phone (and a Mac opening a PC's screen) dialled with the
  computer's relay but without its QUIC port, which turned off iroh's address
  discovery: on cellular, with no port mapping, the phone never learned its
  public address, so hole punching had nothing to aim at. Measured: before,
  the phone on cellular offered only 192.0.0.x and its IPv6 addresses and
  stayed on the relay with both the Mac and the PC.
  Android had the same gap and has the same fix.

* **Sharing a computer with a PC says what to do on the PC.** When the PC
  can't take the access because no one is signed in or Passthrough isn't open
  there, the iPhone and iPad say so (*Sign in to … and open Passthrough there*,
  *Open Passthrough on …*). Before, they said the PC "needs the latest
  Passthrough". While the PC keeps the access, the sheet says *Confirm on …
  when it asks (Windows Hello or the account's password)*, because the PC
  waits only about half a minute for that.

* **Saved Windows logins follow the PC, not just its id.** A login saved on
  the iPhone or the Mac is used only while the PC's credential has the same
  certificate and iroh id, so a host that later claimed the same id with its
  own keys is never signed in to with it. Forgetting a computer on the
  iPhone deletes its saved logins; on the Mac, the logins for computers a
  revoked phone handed over go with them.
* **The Mac's clipboard is written only when you ask.** After Copy from PC,
  the PC's answer is taken within 3 seconds and only while the copy waits; a
  PC that held its answer back could otherwise replace the Mac's clipboard
  later. A paste offer is no longer withdrawn once you've copied something
  on the PC itself (that emptied the PC's clipboard).
* **The Mac's PC Screen window ends a session for the right reason.** Someone
  signing in at the PC now says so instead of reconnecting and taking the
  console back from them; a wrong password goes back to the sign-in form at
  once and isn't sent again. Locked, disabled or expired accounts aren't
  re-sent, reconnecting makes three tries (1, 4 and 10 seconds) that a
  network still coming back doesn't cut short, and moving the window to a
  display with another scale asks Windows for the right size.
* Hardening: a host's `retryAfter` is capped (a huge one crashed the app), a
  PC desktop past 16384 pixels a side or 50 million pixels isn't drawn on the
  iPhone, a Remote Desktop request answered with a screen hand-over is
  refused, and a shared computer's name loses control and format characters.
* **Sharing a computer again never breaks the access it has.** On a Mac or a
  PC, the earlier grant keeps working until the computer first uses the new
  one, so a hand-over that fails leaves it what it had; revoking takes both.
  A PC Screen window that is open takes up the new access when its PC is
  shared again (only with the same certificate and iroh id). On the iPhone,
  a computer that drops after the access was sent keeps it, and the phone
  says to share again if the host isn't under *Your computers* there.
* **Who is viewing the Mac's screen is plain.** A computer reads
  *(a computer)* and a Mac with a pass *(a Mac with a pass)*, each with its
  own icon, so neither can pass for one of your phones. Computers' names are
  stored without control, bidi or zero-width characters, and the phone's
  *connected now* counts a computer on either path (local and Tailscale, or
  the built-in connection).
* **The Mac's Stop, End and Quit say what they do.**
  - The panel's session **Stop** is **Stop Showing Here**; **End Session…**
    (it asks first) is in the row's **⋯** menu.
  - The power button and ⌘Q ask first while phones' or computers' shells run
    or someone is viewing the screen. Logging out, shutting down and the
    install script don't ask.
  - *Who can reach this Mac* says *Remote shell is on* (it said Remote
    access), and the *Remote* tab has an amber dot while Remote shell isn't
    running. *Your computers* says how to add one when it has none.
  - Settings ▸ Remote Shell: screen passes are listed under *Computers with
    access* (*Mac · screen pass*); *Macs that can see this screen* is gone.
    Each phone in *Phones with access* has **Stop…**, which ends what it has
    open and keeps its access.
  - The PC Screen window says *Turn on Remote Shell on this Mac first*
    before asking for Touch ID, and *Screen is off for this Mac* also names
    the PC's Settings (*Computers with access*).
* **iPhone: copy that names real controls.**
  - The Share sheet's button is **Remove Access**: it takes the access away
    on the host, unlike **Remove…** on a Mac or PC, which only forgets a copy
    there.
  - Sharing a PC with your PCs starts on *Shell and screen*, the only choice
    they can take.
  - A host that doesn't let this phone open shells no longer says to turn on
    a switch that doesn't exist: it says to plug the phone in with Remote
    shell (Mac) or Remote access (PC) on. Setup steps name the switch you see
    on each host.
  - An unreachable computer's card says each thing once, and the Lock button
    is at least 44 pt tall.

### Fixed (Windows, from the second review)

* One Windows account's phones could use up the 16 computers a PC lets in, for
  every account; the limit now counts one account's own. A phone already kept
  by an account an administrator turned off can't be taken by another, and a
  phone's id now reaches only its own account's tray app.
* Stop in the tray keeps that device's screen closed for 30 seconds, as Stop on
  a view already did.
* Settings showed a computer's screen as allowed while the phone that shared it
  had Screen off; it now says the screen is held back, and why.
* A phone waiting for its pairing code was hidden behind the Remote tab: the
  flyout now brings This PC forward, and the tab reads *This PC · Pair*.
* Quit and turn off Remote access quit anyway when the administrator prompt
  was declined; it now says so and asks again. After a restart the tab bar
  could show This PC over the Remote panel.
* *Use this phone* is hidden: it promised internet through the phone, which
  the PC doesn't do yet.
* `scripts/windows.ps1`: the build-folder check also counts permissions
  inherited into what the build creates and the owner of each folder, and runs
  again just before the administrator prompt. It needs PowerShell 7 (`pwsh`),
  refuses an `-Output` folder that holds other files (the build deletes it),
  builds before a clean reinstall removes anything, keeps your own changes to
  the lock files, and refuses `install` and `update` from a standard account
  (turn Remote access on from the tray app's Settings instead).
* `scripts/windows.ps1` run from a PowerShell that is itself elevated restarted
  the tray app as administrator, where it hosts no shells: phones connected but
  couldn't open one. It now starts the tray app as you, through Explorer, and
  `doctor` says when the tray app runs as administrator; the app logs why it
  doesn't link to the service then.

### Added (Windows: a Mac's screen fitted to the PC's window)

* **Fit to window** in a Mac's screen window on a PC: the Mac makes a display in the window's shape (as it does for a phone), so the picture fills the window and follows it when resized, half a second after the resizing stops. The Mac's display gets as many points as the window has, so text is the size the PC's is. Remembered per computer. If the Mac can't make the display (another view has one), the window says so and shows the Mac's own.

### Fixed (Windows: Your computers on a PC without Windows Hello)

* **Sharing a Mac with a PC no longer needs Windows Hello set up.** A PC whose account had no Hello PIN didn't tell phones it could keep access to other computers, so *Share with another computer…* failed on the iPhone with "needs the latest Passthrough", and setting up a PIN only helped after Passthrough was restarted. Now every PC can keep it: behind Windows Hello when the PC has it, and otherwise behind the account's Windows password, which Windows' own prompt asks for before *Your computers* opens and before a screen window, at most once in five minutes. Nothing of the password is kept. The flyout now stays open while Windows asks. Without Hello, a program already running as you could read the stored access; with Hello it can't.

* **A Mac's screen on a PC: the app closed as soon as the picture started.** The viewer listed the PC's monitors in a way Windows' projection can't enumerate, which threw on the window's thread and ended the whole app with nothing in the log. The monitors are now read by index, and anything thrown while the picture is being shown is logged and closes only that window, with a sentence.

### Fixed (Windows: reaching a computer whose address changed, or from another network)

* **A Mac whose address changed could not be reached from a PC, at home or away.** The window said "Couldn't reach … Check that it's awake and Remote Shell is on there" while the Mac was awake and listening. Two things were wrong:
  * On the same network, the PC dialled only the addresses saved when the Mac was shared with it. A Mac that got another address from its router was never looked for. The PC now also looks the computer up by the name it advertises on the network, beside the other attempts, and dials the address it has now. Only the computer with the saved certificate is let in, as before.
  * From anywhere else, the path through the relay never worked for a computer saved with addresses: they were handed to iroh, which refuses a dial that names an address without a port, so the attempt ended at once. They are now left out, as on the iPhone. And, as the iPhone and Android do, the PC tries n0's other public relays beside the one the computer last named (1.5 s later; the first that answers carries on), so a Mac that moved to another region is found. A custom relay is still the only one tried.
* A connection that failed on every path with a network error was logged as "no connection (clean)", as if the computer had hung up. The log now says the kind of error and its number, the reason when the computer refuses the screen, and when a computer was found at an address it wasn't saved with or on another relay (never the address or the relay).

### Fixed (Windows: a PC's screen through a relay)

* A PC's screen seen through a relay could fall many seconds behind (23 s
  measured) after a drag or a scroll: a relay queues what it can't deliver
  instead of dropping it, so nothing told the PC to slow down. The service now
  holds back what it sends to the viewer while the relay's round trip is above
  0.6 s (never more than 1.5 s at a time, and never the viewer's input). Each
  view's log lines say its path, and every 5 s the round trip, loss, how long
  writes waited and how long they were held back.
* For finding out why a phone stays on a relay: with a file named
  `iroh-diagnostics` in `%ProgramData%\Passthrough` (only an administrator can
  put it there) the service, from its next start, logs each iroh connection's
  paths with their addresses, its own addresses and its hole-punching counters,
  and writes iroh's own events to `logs\iroh-trace.log`. Without the file the
  log names no addresses, as before. Delete the file after the test.

### Changed (Windows, from the second review)

* The flyout's header has **Turn on…** or **Fix…** when Remote access needs it,
  and says *This PC's screen is in use* while someone views it. Settings' page
  for the computers let in here is *Computers with access*; *Your computers*
  is what this PC reaches. *Stay awake on mains power*. **Open the log folder**
  in Settings' error box and on Advanced.

### Changed

* **CI builds and tests the Windows app.** A Windows job runs the Windows Core
  tests and builds the tray app, and the macOS job runs the same Core tests
  beside `swift test`, so they stay free of Windows APIs. The .NET SDK is
  pinned by `global.json` at the repo root (10.0.100 or a later 10.0 feature
  band), every package comes from nuget.org only (`windows/nuget.config`), and
  each Windows project's package versions and content hashes are pinned in its
  `packages.lock.json`, restored in locked mode. To change a package, see
  [windows/README.md](windows/README.md#build). Nothing changes in the apps.
* **The Windows Core reads the remote shell protocol.** A C# port of the shell
  envelope, its constants, the key proof and the iroh checks, tested against
  `protocol/fixtures.json`'s `shell` section like the Swift and Kotlin suites.
  The fixtures gain the list of error reasons and the `replaying`, `lock` and
  `viewing` lines. Nothing on the wire changes and the PC hosts no shell yet.
* **A host says what it is.** After `ready` the Mac now sends `host`: that
  it is a Mac, its macOS version, its one shell (your login shell), how its
  screen can be seen and what this phone may do. The protocol also gains what
  a Windows PC will need: a choice of shell in `open` (and each session says
  its shell), `signed_out`, `goingAway`, a Remote Desktop relay (`rdp`,
  `rdpReady` with the certificate to accept, `rdp_unavailable`, `try_later`,
  `screenEnded`), and `hostKind` on the grant over the cable, which the
  phones keep. Phones and the Mac read all of it; nothing you can see changes
  yet, and older phones and Macs ignore it (see
  [protocol/README.md](protocol/README.md#the-host)). Update phones and the
  Mac in any order.
* Windows: the PC can now send a shell grant over the cable and hear the
  phone's answer, but only on a channel whose pairing the phone has proved and
  whose far end a check has found to be Apple's or adb's own service. No check
  exists yet, so no grant goes out. The PC's `hello` now says it is a PC. The
  log filter also removes shell keys (as JSON escapes them too), secret JSON
  fields (the pairing code among them), `Bearer` headers, and any secret registered with it (the relay token, from the stage that loads one).
* Windows: the rules for when a phone is granted a shell key, granted again or
  left alone (one grant in flight per phone, re-granted only when what grants
  carry changes, a growing wait for a phone that doesn't answer, nothing for a
  revoked phone until it reconnects) are ported from the Mac with its tests.
  Nothing uses them yet.
* **Windows: every phone on the cable has its own channel, and an iPad pairs.**
  The PC now keeps a control channel open to each attached device, not only
  the phone in use, so two phones on two cables both pair and both show live
  status, and an iPad pairs with its code like a phone. *Use this phone* only
  marks which phone the PC will go online through; it no longer closes the
  other phone's channel, and it is never offered for an iPad (for now it is
  hidden, until the PC can go online through a phone). *Try again* works on
  any row that failed.
* Windows: each paired phone whose cable connection checks out is offered a
  shell key while Remote access has something to hand out, and the key is kept
  once the phone confirms it; an unanswered grant is tried again with the Mac's
  waits. Forgetting a pairing takes its shell access with it. Remote access
  doesn't exist yet, so nothing is granted.
* Windows: which peers may reach the shell (private, Tailscale and the PC's own
  IPv6 networks; Tailscale's range only through a tunnel) and how many
  connections may wait to prove a key (16 in all, 2 per address or network, 4
  kept for addresses that proved one lately) are ported from the Mac with its
  tests. Nothing listens yet.
* Windows: the terminal logic a session needs is ported from the Mac with its
  tests: the scrollback a late attach is replayed (with the modes a full-screen
  program turned on before it), the "needs you" question heuristic, program
  status (OSC 7501, which Claude Code speaks), and telling a terminal's own
  answers from typing. Nothing runs a shell yet.
* Windows: session recording is ported from the Mac with its tests: asciicast
  transcripts with resize events, read from the end within 8 MiB, capped at
  64 MiB with a marker, pruned by age and by a 2 GiB folder cap, never touching
  a session still recording. Session ids that Windows would read as a device
  name or a path are refused.
* Windows: the session manager is ported from the Mac with its tests, over a
  pseudo-terminal seam ConPTY will fill: sessions that outlive their phone, a
  replay on attach with takeover by generation, the eight-session cap, titles
  from the first echoed command, "needs you" questions, Claude Code status, and
  revoking a phone ending what it opened. Shells come only from the PC's own
  catalog. Still nothing starts a real shell.
* Windows: real shells. Passthrough.Windows runs a session's shell in Microsoft's
  bundled ConPTY (never the inbox one, which breaks Claude Code's status), in a
  kill-on-close job so ending it ends everything it started, with the account's
  own environment. The shell catalog lists PowerShell 7, Windows PowerShell,
  Command Prompt, each WSL distribution and Git Bash from fixed paths and the
  registry, never PATH. The pseudoconsole's own start-up modes never reach a
  phone. New Windows-only tests run real sessions, in CI too.
* Windows: Passthrough's own iroh endpoint, a small Rust library over iroh 1.0.2
  (the version the phones and the Mac use) with a C ABI the app calls: a stable
  id from a stored key, accepting and dialling shell connections, address
  validation with retries, direct or relayed paths, and clean closes. Handles
  can't be forged into memory, a panic never crosses into the app, and every
  wait ends when its object is closed. Not yet listening for phones.
* Windows: the remote shell protocol, ported from the Mac with its tests: the
  phones allowed a shell (kept in the secret store; taking access away holds
  even when the store can't be written), the key proof with its handshake
  limits, and each phone's connection: open (with the chosen shell), attach and
  take over, typing, resizes, history and transcripts, lock, and what a PC
  answers to what only a Mac does. A phone that stops reading is dropped at
  8 MiB.
* Windows: Remote access. Turn it on in Settings ▸ Remote access, plug a paired
  phone in once, and it can open PowerShell, Command Prompt, WSL or Git Bash on
  this PC from anywhere (over iroh, directly or through a relay) while
  Passthrough is open. Settings lists the phones with access, with Stop (end
  their shells) and Revoke. Grants go only over a cable whose far end is Apple's
  device service or your own adb; Passthrough refuses to host shells when it
  runs as administrator. Not yet: the phones' PC wording (they still say Mac),
  the PC's own listener on the network, and the screen.
* Windows: Settings ▸ Remote access also has Keep shell history (1 week, 30
  days, 1 year or Forever; 30 days at first, 2 GB at most), Delete shell
  history, your own relay with its token, and Reset this PC's identity (a new
  address; every phone loses its access until plugged in again). The history
  folder opens only for your Windows account, and a relay token never reaches
  the log.
* Remote shell: coming back to a session no longer plays it back from the
  top. The phone holds the Mac's replay until it is complete and draws it in
  one go, keeping what was on screen meanwhile, and says "Loading session…"
  when that takes more than a moment. A replay cut short (the connection
  dropped, another device took the session) draws what arrived. The Mac says
  where a replay begins (`replaying`), so output of a session still printing
  isn't drawn twice and a second replay replaces the first. Rebuild the Mac
  app too for that last part; a new phone on an older Mac works as before it.
  iPhone, iPad and Android. Not yet tried on devices.
* Screen view: the on-screen keyboard works as it does elsewhere on the iPhone
  and iPad. Holding delete goes on deleting (it deleted one character), and
  the keyboard's own dictation key is there. The view is a text input now:
  the keyboard edits a short record of what you typed, and each change is
  typed on the Mac. So a double space makes a period, a long hold on delete
  takes a word at a time, and Chinese, Japanese and similar keyboards send
  text once a candidate is chosen. A click, an arrow key, a shortcut or a
  paste makes it forget what you typed, so nothing the keyboard does later
  reaches back and changes other text on the Mac.
* Screen view on iPad: the floating bar can be slid aside when it covers the
  Mac's menu bar. The arrow at its right end (or a swipe to the right along
  it) slides the whole bar off the right edge and down below the menu bar,
  until only its first button shows, as an arrow pointing back; that arrow
  (or a swipe to the left) slides it back. The arrow is a red microphone
  while the Mac hears the iPad.
* Screen view: the Mac's sound on the iPhone or iPad. *Play …'s sound here*
  in the screen view's Display menu sends what the Mac's apps play (whatever
  the Mac's volume is set to; the Mac's own speakers aren't muted by it). It
  is compressed, about 128 kb/s, sent only while something plays, and left
  out when the picture is behind. Off until chosen, then remembered.
* Screen view: *Hide …'s display* is in the Display menu now, with the other
  display settings (it was under Desktops).
* Screen view: an **fn** key in the row above the keyboard, held on the Mac
  for as long as you hold it (for push-to-talk dictation apps on the Mac).
* Screen view: typing and pasting work in Windows App (RDP) and other apps
  that read keys rather than characters, such as virtual machines. Typing
  goes as the keys of the Mac's keyboard layout (it came out as `a` for every
  key in RDP), shortcuts press ⌘, ⇧, ⌥ and ⌃ as keys of their own (⌘V did
  nothing there), and text longer than 64 characters typed or dictated on the
  phone is pasted through the Mac's clipboard. Shortcuts take the keys of the
  Mac's layout too: on AZERTY the phone's ⌘A was ⌘Q, and on Dvorak ⌘V was ⌘K.
  A paste sent while earlier typing is still going in now pastes its own text,
  not the one after it. Emoji, and other characters no key on the Mac's
  layout types, still come out as `a` in RDP and virtual machines; with a
  Japanese, Chinese or other input method selected on the Mac, typing goes as
  characters as before, so the input method doesn't compose it again.

* *This iPhone* (*This iPad* on an iPad) is its own tab, *iPhone* (*iPad*),
  replacing the row on the Mac tab.
* Turning Passthrough off on the iPhone tells its Macs and iPads first
  (`goodbye`), so an iPad says so at once; a link that only drops is still held
  two minutes for a resume.
* iPhone: opening the app no longer resizes a shell in use in a terminal window
  on the Mac.
* The pairing code's countdown ticks (it could stay at 5:00), and the power
  button's ring and the status dots no longer slide left and right; they
  hold still under Reduce Motion (the spinner still turns).
