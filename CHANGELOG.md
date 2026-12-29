# Changelog

## 0.5.5 (2026-12-29)

- Fixed: a node that was silent for hours was logged as a router dropout for its whole length when the router dropped for a moment in between. Each now gets its own line, with its own times.
- Fixed: a dropout still open when the Mac went to sleep, changed network or quit MeshWatch was never logged. It is now kept up to the last time it was seen. This Mac's own WiFi is left out there, since that is mostly somebody carrying it away.
- The report counts dropouts that overlap once in their total time.

## 0.5.4 (2026-12-29)

- The menu bar symbol is now three linked units, as on the app's own icon, so it is no longer mistaken for the Mac's WiFi symbol. An exclamation mark shows losses, a cross a dropped connection, and hollow units that nothing is being watched.

## 0.5.3 (2026-12-29)

- Fixed: after an update, the Mesh window could wait behind a macOS question about the saved router sign-in. The window now opens without reading the sign-in; macOS may still ask when you click Read Again.

## 0.5.2 (2026-12-29)

- Fixed: opening MeshWatch while it was already running did nothing, so it seemed dead when macOS had hidden its icon in a full menu bar. It now opens the Mesh window, or brings back the window that is open.

## 0.5.1 (2026-12-26)

- Fixed: carrying the Mac to another unit logged dropouts of the unit left behind. For a few minutes macOS still sends its pings the old way, so for five minutes after a move a silent node no longer counts. Faults of the router, the internet line and this Mac's WiFi still count at once.

## 0.5.0 (2026-12-26)

- Each speed test records which unit the Mac was on and its signal. The new Speed page in the Mesh window shows the units side by side, says which one the Mac is on now, and tests it with one click.
- A test during which the Mac moved to another unit is not counted for either.

## 0.4.1 (2026-12-26)

- Read Again also takes the list of units from the router: a new node is watched at once, under the name it has in the ASUS app, and every address is brought up to date.
- Fixed: a node that connects through another node could be taken for that node, and readings recorded under the wrong name.

## 0.4.0 (2026-12-23)

- The Mesh window now has four pages: Layout, Settings, Devices and Sent Away. One Read Again fills them all.
- Settings: roaming limit, channels, width, radar channels, Smart Connect and power, each with what it does, and what is worth changing with where to find it on the router's page.
- Devices: every device on WiFi with its signal, band and unit, weakest first.
- Sent Away: which devices the router disconnected for a weak signal, how often, and which units had to join the mesh again.
- MeshWatch still only reads. It changes nothing on the router.

## 0.3.1 (2026-12-23)

- Draw rooms: thinner boxes with their name inside. Click any box to rename it or switch it between house and room. Map > Turn All Houses Into Rooms changes a whole drawing at once.
- Fixed: after erasing a house, the next one could get a number already in use.

## 0.3.0 (2026-12-23)

- Mesh layout: which unit connects through which, with dBm for each link. Read from the router after signing in once (over HTTPS, kept in the keychain), or estimated from measurements taken right beside each unit.
- The signal map hears every unit at each spot, not only the one the Mac is using, and can show one unit at a time. macOS asks for Location for this; MeshWatch uses it only to tell units apart.
- A much larger map: up to 200 m wide, with zoom. Drag out whole houses and name them; corners land on half metres and lengths show while drawing. Erase single walls or houses.
- Links between units are drawn on the map.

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
