# MeshWatch

A macOS menu bar app that watches a home WiFi network with an ASUS AiMesh (a main router and its nodes) and shows whether the connection is steady, where it drops, and what this Mac is using.

- **Green, orange or red** in the menu bar; the symbol changes shape as well.
- **Dropouts** with time, length and likely place: this Mac's WiFi, the router link, the internet line or one node.
- **Speed test** on request and once a day. It also measures the pings lost while the line is full, which an idle test cannot show.
- **Report** over 24 hours or 7 days, with PDF export.

It needs no router password and changes nothing on the router.

## What it cannot see

- What other phones, televisions or computers use: only the router knows that.
- Anything while the Mac is asleep or on another network.

## Privacy

Names, addresses and history stay on the Mac, in its preferences and `~/Library/Application Support/MeshWatch/history` (30 days). It sends pings to `1.1.1.1`, runs macOS's `networkQuality` for the speed test, and will ask GitHub for updates once those are switched on. On **Watch This Network** it tries each address on the local network once, and looks again when a node goes missing.

## Build

Needs macOS 14 or later, Apple's Command Line Tools and access to the UpdateKit package.

```bash
scripts/make-app.sh 0.1.0
```

`swift run meshcheck` runs the checks. `MeshWatch --check` finds and pings the units once in a terminal; `MeshWatch --snapshot <folder>` draws the windows from made-up readings.

## Updates

Updates use UpdateKit: the app reads a small feed file from this repository's newest release and installs a version only if the zip carries a valid signature from the release key. Two things switch them on:

1. Run UpdateKit's `update-keygen` once on the Mac that makes releases, and put the **public** key it prints in `Updates.releaseKey`.
2. Make this repository public, since installed copies download without an account.

Then `scripts/release.sh <version>` checks, builds, signs and publishes.

## Licence

MIT
