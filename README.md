# MeshWatch

A macOS menu bar app that watches a home WiFi network with an ASUS AiMesh (a main router and its nodes) and shows whether the connection is steady, where it drops, and what this Mac is using.

- **Green, orange or red** in the menu bar; the symbol changes shape as well. If the menu bar is full and macOS hides the symbol, open MeshWatch again from Applications to get the Mesh window.
- **Dropouts** with time, length and likely place: this Mac's WiFi, the router link, the internet line or one node.
- **Speed test** on request and once a day. It also measures the pings lost while the line is full, which an idle test cannot show.
- **Signal map**: draw your houses and rooms (or load a floor plan), walk around with the Mac and click where you stand. It shows the signal of your connection or of any one unit.
- **Mesh layout**: which unit connects through which, with dBm per link, read from an ASUS router after signing in, or estimated from measurements beside each unit.
- **Router settings, devices and log**: the WiFi settings that decide whether devices stay connected, every device's signal, which devices the router keeps sending away, and what is worth changing. Read when you ask; nothing on the router is changed.
- **Speed per unit**: each test records the unit the Mac was on, so carrying the Mac round compares them side by side.
- **Report** over 24 hours or 7 days, with PDF export.

Watching needs no router password, and the app changes nothing on the router.

## What it cannot see

- What other phones, televisions or computers use: only the router knows that.
- Anything while the Mac is asleep or on another network.

## Privacy

Names, addresses and history stay on the Mac, in its preferences and `~/Library/Application Support/MeshWatch`: history for 30 days, and the signal map with its floor plan. It sends pings to `1.1.1.1`, runs macOS's `networkQuality` for the speed test, and asks GitHub once a day for updates. On **Watch This Network** it tries each address on the local network once, and looks again when a node goes missing.

## Build

Needs macOS 14 or later, Apple's Command Line Tools and access to the UpdateKit package.

```bash
scripts/make-app.sh 0.1.0
```

`swift run meshcheck` runs the checks. `MeshWatch --check` finds and pings the units once in a terminal; `MeshWatch --snapshot <folder>` draws the windows from made-up readings; `MeshWatch --measure` takes one signal reading.

## Permissions and sign-in

Location: macOS hides which WiFi unit is which without it. The app never asks for the position itself. Router sign-in: optional; the password goes only to the router's own address, over HTTPS (port 8443), and is kept in the login keychain if you choose. Routers sign their own certificate, so the app cannot prove it is talking to the router beyond its address. It reads the layout, WiFi settings, device list and log, signs out, and changes nothing. What it read stays on the Mac, except the log itself, of which only the counts are kept.

## Updates

Once a day the app reads a small feed file from this repository's newest release. It installs a newer version only if the zip carries a valid signature from the release key, whose public half is `Updates.releaseKey`; the private half is in the release Mac's keychain. The version before is kept beside the app as `MeshWatch (previous).app`. **Install updates by itself** in the settings turns this off.

`scripts/release.sh <version>` checks, builds, signs and publishes. `scripts/set-release-key.sh` puts a new public key into the app.

## Licence

MIT
