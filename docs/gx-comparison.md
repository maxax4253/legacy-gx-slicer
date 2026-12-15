# Legacy GX Slicer .gx output compared with FlashPrint's rod_cover.gx

Checked with `gxtool inspect` and the tests in `Tests/GXSlicerCoreTests/SlicingTests.swift`.

## Header (58 bytes)

| Offset | Field | rod_cover.gx | How it was confirmed | Legacy GX Slicer writes |
|---|---|---|---|---|
| 0x00 | magic | `xgcode 1.0\n` + 5 × 0 | — | same |
| 0x10 | preview offset | 58 | preview starts there | 58 |
| 0x14, 0x18 | G-code offset (twice) | 14512 | G-code text starts there | 58 + preview size |
| 0x1C | print time, s | 8659 | — | CuraEngine's estimate |
| 0x20 | filament, mm | 5897 | **net extrusion of the G-code adds up to 5897.1 mm** | CuraEngine's figure |
| 0x24 | left extruder filament | 0 | single extruder | 0 |
| 0x28 | infill % | 15 | equals `fill_density: 15%` — **one sample only** | infill % |
| 0x2A | layer height, µm | 180 | `layer_height: 0.18` | layer height |
| 0x2C | ? | 0 | unknown | 0 (copied) |
| 0x2E | shells | 2 | `perimeter_shells: 2` | walls |
| 0x30 | print speed, mm/s | 60 | `base_print_speed: 60` | print speed |
| 0x32 | bed °C | 50 | `platform_temperature: 50` | bed temperature |
| 0x34 / 0x36 | nozzle °C (right, left) | 210 / 210 | `right_extruder_temperature: 210` | nozzle temperature twice |
| 0x38, 0x39 | ? | `01 FF` | unknown | copied |

Reading rod_cover.gx and writing it back gives the identical 7,651,724 bytes (test).

## Preview

80 × 60, 24-bit, bottom-up BMP, 14,454 bytes. Legacy GX Slicer's 54-byte BMP header is byte-for-byte
the same as FlashPrint's (test). The picture is Legacy GX Slicer's own: the model in teal on black.

## G-code

| | FlashPrint | Legacy GX Slicer |
|---|---|---|
| Start block | M118 extents, M140/M104 heat, M104 S0 T1, M107, M900, G90, G28, M132, G1 Z50, G161, M7, M6, M651 S255, M108 | **same commands, same order** |
| End block | M104 S0 T0 … M18 | **identical lines** |
| Commands used | 20 kinds | a subset of FlashPrint's (no new commands) |
| First layer / later nozzle | 215 then 210 °C | 215 then 210 °C |
| Travel | G1 | G1 (engine's G0 rewritten) |
| Numbers | `X-0.30` style | fixed decimals, always a leading 0 |
| Extruder counter | `G92 E0` each time E passes ~1000 mm | the same |
| Priming | pre-extrude loop around the model | 2-line skirt, 4 mm out |
| Fan | `M106` at start | `M106 S255` from layer 2 |
| Comments | FlashPrint keys (`;machine_type: Adventurer 3 Series` …) | the same keys, plus Cura's `;LAYER:` / `;TYPE:` |

Every Legacy GX Slicer file is checked before it can be saved: allowed commands only, X/Y within
±75.5 mm, Z within 0–150 mm, nozzle ≤ 240 °C, bed ≤ 100 °C (header and G-code).

## Still to confirm on the real printer

1. The Voxel accepts and starts `samples/cube_20mm.gx` (header, preview on screen, temperatures).
2. `M106 S255` (fan with a speed value) works; FlashPrint only ever sends plain `M106`.
3. Header 0x28 really is infill: slice the same model in FlashPrint at a different infill and compare.
4. The first layer sticks with a 0.27 mm first layer and a skirt (FlashPrint used 0.2 mm plus a priming loop).
