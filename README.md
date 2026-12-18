<img src="docs/icon.png" width="128" alt="Reef app icon">

# Reef

**[Download Reef for Mac (0.9.1 beta)](https://github.com/ppithan/reef-k86-mac/releases/download/v0.9.1/Reef-0.9.1.dmg)**

The green Code button downloads the source code, not the app.

A native Mac app for the Attack Shark K86: lighting, key remapping, macros, the
screen, and settings. No account, no network access, no Windows.

## Install

1. Download `Reef-0.9.1.dmg` with the link above, open it, and drag Reef onto
   Applications.
2. Open it. Reef isn't signed by Apple, so macOS stops it the first time. Go to
   System Settings > Privacy & Security, scroll down, and choose Open Anyway.
3. Over Bluetooth, allow Reef under Input Monitoring when it asks, then relaunch
   it.

Needs macOS 15 or later, on Apple silicon or Intel. This is a beta: see
Connecting for what has been tried on a real keyboard.

## Build and run

Needs macOS 15 or later and Apple's Command Line Tools.

    scripts/build-app.sh      # makes dist/Reef.app
    scripts/build-app.sh package   # both chips, packed to share
    swift run reefcheck       # protocol checks against a simulated K86
    swift run reefcheck device-save backup.json   # read everything off the keyboard
    swift run reefcheck device-test backup.json   # change, read back and restore each setting
    swift run reefcheck device   # asks a connected K86 who it is; writes nothing

## Connecting

| Connection | Status on a real K86 | Notes |
|---|---|---|
| Bluetooth | Tested on model 1168, firmware 114 | Needs Input Monitoring, because macOS treats the whole keyboard as one device. Can't send pictures. |
| USB cable | Not tested yet | Should need no permission. Set the back switch to USB. The only way to send pictures. |
| 2.4 GHz receiver | Not tested yet | Can't send pictures. |

Also not tested on a real keyboard: pictures and GIFs, saving per-key colours,
factory reset, and model 2730. These run against the simulator only.

The build script signs with a certificate named "Reef Local Signing" if your
keychain has one, so macOS keeps the Input Monitoring permission across
rebuilds. Without it the permission is lost each time Reef is rebuilt.

## Live lighting

Music and Screen colour are streamed by Reef, so it has to stay open; quitting
puts the previous effect back. Music needs macOS's System Audio Recording
permission, Screen colour needs Screen Recording. Nothing is stored.

- Music: confirmed by eye on model 1168 over Bluetooth. The USB cable uses a
  different packet layout that has not been tried.
- Screen colour: the keyboard accepts the mode and test colours; live capture
  has not been confirmed.

    swift run reefcheck device-live   # runs both for a few seconds, then restores

## Safety

- The K86 has two hardware versions (ids 1168 and 2730) whose commands clash.
  Reef asks the board which it is and refuses to write to anything else.
- Commands that erase flash or enter the bootloader are blocked in
  `Keyboard.write`. Firmware updating is left out on purpose: the wrong image
  can brick the board.
- Writes are spaced out, because bursts can hang the firmware.
- The first time a board connects, its keys are saved to
  `~/Library/Application Support/Reef`. Settings can restore them.

## Layout

- `Sources/ReefCore`: packets, USB/receiver/Bluetooth transports, simulator
- `Sources/Reef`: the app
- `Sources/reefcheck`: checks

## Credits

Written from public protocol research; no code was copied:
[sharkfin](https://github.com/dniminenn/sharkfin),
[shark-k86-mac](https://github.com/RaphaelCaputo2/shark-k86-mac),
[keyboard-studio](https://github.com/mehmetnadir/keyboard-studio),
[monsgeek-akko-linux](https://github.com/echtzeit-solutions/monsgeek-akko-linux).
Not affiliated with Attack Shark.

## Licence

[MIT](LICENSE)
