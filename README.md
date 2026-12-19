<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Legacy GX Slicer icon">
</p>

<h1 align="center">Legacy GX Slicer</h1>

<p align="center">
  <b>A modern Mac slicer for printers that still speak <code>.gx</code>.</b><br>
  Built for the Monoprice Voxel. Slice, send and watch your print, all from one native app.
</p>

<p align="center">
  <img alt="macOS 15+" src="https://img.shields.io/badge/macOS-15%2B-black?logo=apple">
  <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-M1%20and%20later-2ec4b6">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white">
  <img alt="Engine" src="https://img.shields.io/badge/engine-CuraEngine%205.14.1-1f6feb">
  <img alt="Status" src="https://img.shields.io/badge/status-early%20days-orange">
  <img alt="Licence: MIT" src="https://img.shields.io/badge/licence-MIT-blue">
</p>

<p align="center">
  <a href="https://github.com/maxax4253/legacy-gx-slicer/releases/latest"><img alt="Download for Mac" src="https://img.shields.io/badge/Download%20for%20Mac-.dmg-1f6feb?style=for-the-badge&logo=apple&logoColor=white" height="44"></a>
</p>

<p align="center">
  <img src="docs/images/app-preview.jpg" width="820" alt="Legacy GX Slicer showing a layer preview of three models on the Voxel's bed">
</p>

---

## The backstory

This is my printer.

<p align="center">
  <img src="docs/images/my-voxel.jpg" width="420" alt="My Monoprice Voxel on the workbench, mid-print">
</p>

It's a Monoprice Voxel: a small, enclosed, Wi-Fi printer with a 150 mm cube of build space. It's
a good little machine. The software that comes with it is another story. The Voxel only takes
`.gx` files, a format from the older generation of Flashforge-family printers, and the slicers that
write it feel like they've been stuck in the past.

I got fed up. So I started from scratch and built the slicer I actually wanted to use: a real Mac
app with a big 3D bed, a few clean tools and no clutter. It talks to the printer over Wi-Fi, and it
never heats or moves anything until you say so.

Before writing a single line of the `.gx` writer, I took a file made by the stock software apart
byte by byte, and checked mine against it. The Wi-Fi side grew out of a small Python script I
already had that could upload and start prints on my own Voxel.

It's called **Legacy GX Slicer** because that's exactly what it is: modern software for a
"legacy" file format, so good printers don't end up in the bin just because their software aged badly.

## What it does

<p align="center">
  <img src="docs/images/app-models.jpg" width="820" alt="Three models arranged on the bed, with the model list and tool strip">
</p>

**Models**
- Open **STL, OBJ and 3MF** with the button, by dragging, or from Finder
- Put several models on the bed: duplicate, **auto-arrange**, and get a warning if they overlap or
  stick out of the build volume
- Move, rotate and scale with typed values or by dragging, with full undo
- **Lay flat**: drop a model onto its biggest flat face, or click any face to put it down
- **Cut** a model level at any height into two solid parts
- **Repair** holes, flipped faces and other common STL faults

**Slicing**
- Quality presets, PLA or PETG, infill pattern and density, walls, **print speed**, skirt, brim or raft
- **Filament profiles**: save your own temperatures, fan and speed for each brand
- **Settings per model**: its own infill, pattern, walls and supports
- **Supports**, normal or tree. Overhangs show up in red, and the app suggests supports when they need it
- Writes real `.gx` files, preview picture included, matched against FlashPrint's output
- **Layer-by-layer preview**, coloured by line type, with print time, filament use and finish time

**Printing**
- **Finds your printer on Wi-Fi automatically**, no need to type an IP (though you still can)
- Send, start, pause, resume and cancel, with live temperatures and progress
- **Change the speed mid-print** (50–150 %) from the status bar
- Reconnects by itself, finds the printer again if the router gives it a new address, and
  shows a running print's progress when you reopen the app
- **Camera view** (found automatically), snapshots, and an optional **timelapse** video of each print
- **Print history**: every print with its settings, and **Print Again** for the latest 30
- **Files on the printer**: list them and reprint one without sending it again
- Mac notifications when a print finishes, and a menu-bar icon showing progress and the camera
- A printer log (Help › Show Printer Log) for when something goes wrong

## Safety first

A slicer for a hot machine should be careful. Legacy GX Slicer:

- **Asks before** it starts, resumes or cancels a print. Pause is the only thing that acts at once.
- **Checks every file** before saving or sending: only known commands, positions inside the bed,
  nozzle at most 240 °C and bed at most 100 °C. A file that fails is never sent.
- **Only reads** when it connects or looks for printers. Nothing heats or moves until you confirm.

## Status

Early days. Slicing, the preview and the whole printer workflow are tested against the built-in
simulated printer, and there are 120 automated tests. I print with it on my own Voxel every day;
the remaining real-printer checks are in [`docs/real-printer-checklist.md`](docs/real-printer-checklist.md).
Pause, resume, cancel and the mid-print speed change haven't run on real hardware yet.

Other Flashforge-family printers that take `.gx` files might work, but right now only the Voxel's
settings are built in.

## Getting it

**[Download the latest release](https://github.com/maxax4253/legacy-gx-slicer/releases/latest)**: open the `.dmg` and drag
Legacy GX Slicer onto Applications. It needs a Mac with Apple silicon and macOS 15 or later.

It's Mac-only: there's no Windows or Linux version. On those, use Flashforge's own FlashPrint.

The app isn't notarized by Apple yet, so macOS refuses to open it the first time. Go to
**System Settings › Privacy & Security**, scroll down and click **Open Anyway**. You only do this once.

### Building it yourself

You need the Xcode Command Line Tools (`xcode-select --install`). Full Xcode isn't needed.

```bash
git clone https://github.com/maxax4253/legacy-gx-slicer.git
cd legacy-gx-slicer
./scripts/build_app.sh
open "build/Legacy GX Slicer.app"
```

## Under the hood

- **SwiftUI + RealityKit**, written in Swift 6 with no third-party Swift packages.
- **[CuraEngine](https://github.com/Ultimaker/CuraEngine) 5.14.1** by UltiMaker does the slicing.
  It runs, unmodified, as a separate helper program. Its command line only reads plain values,
  so the app works out all 762 Cura settings itself from Cura's own formulas.
- **`.gx` writer**: header, preview picture and start and end G-code, matched against FlashPrint.
  See [`docs/gx-comparison.md`](docs/gx-comparison.md).
- **Printer protocol**: Flashforge-style `~M…` commands over TCP port 8899. Discovery uses a
  multicast message, and the camera is an MJPEG stream.

<details>
<summary><b>Developer notes</b></summary>

### Build and test

```bash
./scripts/build_app.sh                    # makes "build/Legacy GX Slicer.app"
./scripts/test.sh                         # unit tests
python3 scripts/make_samples.py samples   # test STL, OBJ and 3MF files
./scripts/package.sh                      # signed .dmg (see the script for notarization)
```

No Xcode needed: the scripts use the Command Line Tools and the macOS 26.5 SDK, because the
27.x SDK needs SwiftUI's macro plugin, which only ships with Xcode. See `scripts/env.sh`.

Command-line tool:

```bash
swift build --product gxtool
.build/debug/gxtool slice samples/torus.stl /tmp/torus.gx    # full pipeline
.build/debug/gxtool inspect reference/rod_cover.gx           # header + safety check
.build/debug/gxtool mock 8899 samples/cube_20mm.gx           # simulated Voxel on 127.0.0.1
```

The app has a simulated printer too, for development: open it with
`open "build/Legacy GX Slicer.app" --args -developerMode YES` and tick **Simulated printer** in Connect.

### Layout

- `Sources/GXSlicerCore`: everything without a window. Model files, mesh maths, placement and
  layout, slicing, `.gx`, the printer protocol, discovery and the camera.
- `Sources/LegacyGXSlicer`: the app. Window chrome is in `Views/`, the 3D bed and preview in `Scene/`.
- `Sources/gxtool`: the developer tool above.
- `reference/`: `voxel_app.py` (the original working protocol script) and `rod_cover.gx` (a
  FlashPrint file), kept to check against.
- `vendor/curaengine/`: the CuraEngine binary and its libraries. See its README.

### 3D view controls

| Input | Action |
|---|---|
| Drag / two-finger swipe | Orbit |
| Pinch / mouse wheel | Zoom |
| Right-drag, Option-drag, Shift-drag | Pan |
| Double-click | Home view |
| ⌘0 ⌘1 ⌘2 ⌘3 | Home, front, top, right side |
| ⌘D / ⇧⌘A / ⇧⌘F | Duplicate / arrange all / lay flat |
| ⌘Z / ⇧⌘Z | Undo / redo |
| ⌘⌫ | Remove the selected model |

Coordinates: the printer's origin is the centre of the bed (X and Y from −75 to +75, Z from 0 to
150), the same as FlashPrint's `.gx` files.

</details>

## Licences and credits

- Legacy GX Slicer's own code is under the [MIT licence](LICENSE).
- Slicing by **CuraEngine** © UltiMaker, AGPL-3.0, shipped unmodified. Source:
  [Ultimaker/CuraEngine@5.14.1](https://github.com/Ultimaker/CuraEngine/tree/5.14.1).
  The full licence texts for it and its libraries are in [`licenses/`](licenses/).
- The icon, colours and interface are original. No FlashPrint or Flashforge assets are used.
- Legacy GX Slicer isn't made by or affiliated with Monoprice, Flashforge or UltiMaker.
  "Voxel" is Monoprice's product name.
- Built with a lot of help from [Claude Code](https://claude.com/claude-code).
