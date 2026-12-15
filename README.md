# JustPrint

A Mac app for slicing and printing on a Monoprice Voxel. SwiftUI + RealityKit, macOS 15+.

## Build and run

```
./scripts/build_app.sh      # makes build/JustPrint.app
open build/JustPrint.app
./scripts/test.sh           # unit tests
python3 scripts/make_samples.py samples   # test STL, OBJ and 3MF files
```

No Xcode needed: the scripts use the Command Line Tools and the macOS 26.5 SDK
(the 27.x SDK needs SwiftUI's macro plugin, which only ships with Xcode). See `scripts/env.sh`.

## Slicing

JustPrint runs CuraEngine 5.14.1 (AGPL-3.0, unmodified, see `vendor/curaengine/README.md`) as a
separate program. CuraEngine's command line only reads plain defaults, so JustPrint works out all
762 settings itself from Cura's formulas (`PyExpr.swift`, `CuraSettings.swift`), checked against
real Python by `scripts/cura_settings_reference.py` and the tests. The Voxel profile is in
`PrintSettings.swift`. Output is post-processed to FlashPrint's layout and safety-checked before
it can be saved: see `docs/gx-comparison.md`.

Developer tool:

```
swift build --product jptool
.build/debug/jptool slice samples/torus.stl /tmp/torus.gx     # full pipeline
.build/debug/jptool inspect reference/rod_cover.gx            # header + safety check
```

## Models

Opens STL, OBJ and 3MF (`ModelFiles.swift`, with a small zip reader; 3MF build items, transforms,
components and Bambu/Prusa-style multi-file models are read). Several models can share the bed:
click one to select it, **Model › Duplicate** (⌘D), **Arrange All** (⇧⌘A, `Layout.swift`), and
**Lay Flat** (⇧⌘F, biggest flat face) or Rotate › **Pick a Face** (click the face to put down).
All models are sliced together into one file.

## Layer preview and supports

**Preview** (⌘L) reads the sliced G-code back (`Toolpath.swift`, which also reads FlashPrint files)
and draws every layer as beads coloured by line type (`ToolpathMesh.swift`, `PreviewScene.swift`).
Drag the slider or use ↑/↓ (⇧ for 10 layers) after clicking the bed. The Supports tool shows
faces steeper than 50° from vertical in red, see-through (`Overhangs.swift`), and the model card
suggests supports when they add up to more than 25 mm².

## Printer

`Sources/JustPrintCore/Printer/` holds the Voxel protocol (ported from `reference/voxel_app.py`),
a simulated Voxel (`MockVoxel`) and `PrinterController`, the only way the app can start, resume or
cancel a print, each after a confirmation. Pause acts at once. Every file is safety-checked again
just before upload. The Connect panel has "Use a simulated printer" for trying everything without
a printer. Checklist for the real printer: `docs/real-printer-checklist.md`.

- **Finding printers** (`Discovery.swift`): FlashPrint's discovery message to 225.0.0.9:19000,
  plus a check of the local subnet for port 8899 (connect and close, nothing sent).
- **Camera** (`Camera.swift`): mjpg-streamer style stream and snapshot on port 8080, a camera card
  (video button in the status bar) that also opens by itself for the first layers, snapshots to
  Pictures › JustPrint, and an optional timelapse (one picture per layer, MP4 in Movies › JustPrint).
- **Notifications** when a print finishes, pauses, is cancelled or the printer stops answering;
  a **menu-bar item** with progress while connected (closing the window during a print keeps
  JustPrint running there); a **finish time** in the status bar and slice summary.

## Layout

- `Sources/JustPrintCore` – no UI: model files, mesh maths, placement and layout, slicing, .gx, printer protocol, discovery, camera.
- `Sources/JustPrint` – the app: window chrome (`Views/`), 3D bed and camera (`Scene/`).
- `reference/` – `voxel_app.py` (working protocol) and `rod_cover.gx` (FlashPrint output) to check against.

## 3D view controls

| Input | Action |
|---|---|
| Drag / two-finger swipe | Orbit |
| Pinch / mouse wheel | Zoom |
| Right-drag, Option-drag, Shift-drag, Shift + two-finger swipe | Pan |
| Double-click | Home view |
| ⌘0 ⌘1 ⌘2 ⌘3 | Home, front, top, right side |
| Move tool: drag the model | Slide it across the bed |
| ⌘Z / ⇧⌘Z | Undo / redo moves, turns and scaling |
| ⇧⌘E / ⇧⌘D | Centre on bed / drop to bed |
| ⌘⌫ | Remove the model |

Placement rules (`Sources/JustPrintCore/Placement.swift`): rotating and scaling keep the model's
footprint centre and put it back on the bed. A model that sticks out, is too tall or dips below
the bed turns orange and can't be sliced; one floating above the bed gets a warning only.

Coordinates: printer origin is the bed centre (X/Y −75…+75, Z 0…150), like FlashPrint's .gx files.

## Packaging

`./scripts/package.sh` builds `build/JustPrint-<version>.dmg` with the app, an Applications
shortcut, a read-me and the licence texts (`licenses/`). Without a Developer ID it is ad-hoc signed
and macOS asks other users to approve it in Privacy & Security. With one:

```
SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=justprint ./scripts/package.sh
```

CuraEngine keeps UltiMaker's own signature. Apple silicon and macOS 15+ only. The website plan
is in `docs/website-plan.md`.
