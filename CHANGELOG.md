# Changelog

## 0.2.0 (2026-12-23)

- Signal map: load a floor plan or draw the walls, place the router and nodes, then walk around and click where you stand. Each spot takes three seconds and records the signal in dBm and the pings to the router.
- The map colours the floor from strong to very weak and leaves unmeasured parts blank. Exports to PDF.

## 0.1.1 (2026-12-23)

- The first version delivered by MeshWatch's own updater. Nothing else has changed.

## 0.1.0 (2026-12-23)

- Menu bar app that finds a home router and its AiMesh nodes and pings them, and the internet, every 10 seconds.
- Records dropouts with their length and likely place.
- Speed test on request and once a day, with the packets lost while the line is busy.
- Report over 24 hours or 7 days: loss, dropouts, speed, this Mac's traffic and the apps behind it. Exports to PDF.
- Updates itself from this repository's releases; only versions signed with the release key are installed.
