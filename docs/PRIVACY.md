# Passthrough Remote: privacy policy

*Last updated 4 December 2026.*

Passthrough Remote is a remote for your own Mac or PC: its shells, its screen,
and switches such as Keep awake. It works only with computers you pair it with
yourself, over a USB cable, running Passthrough (free and open source,
https://github.com/Dweej-Patel/passthrough).

**We collect nothing.** The app has no accounts, analytics, advertising or crash
reporting of ours, and sends nothing to any server we run. We don't run one.

**What stays on your device.** Pairings, the keys your computers gave it, and
saved Windows sign-ins (if you choose to save one) are kept in this device's
keychain, protected by its passcode and, if you turn it on, Face ID. Shell
history you open is kept on your computer, not on this device.

**What goes over the network, and to whom.** Your device talks directly to your
own computers. When they aren't on the same network, the connection is helped
along by iroh's public relay servers (operated by n0, the makers of iroh). Everything that passes through
them is end-to-end encrypted between your device and your computer: the relays
see that two devices are connected, and their network addresses, but not what
they say. Notices from your Mac (for example "a shell needs you") come through
Apple's push notification service, sealed with a key only your device holds.

**Microphone and local network.** The microphone is used only while you turn it
on in a Mac's screen view, to send your voice to that Mac. The local network is
used to reach your computer directly when it's on the same Wi-Fi.

**Children.** The app isn't directed at children and collects no data from anyone.

**Contact.** Questions: open an issue at
https://github.com/Dweej-Patel/passthrough/issues.
