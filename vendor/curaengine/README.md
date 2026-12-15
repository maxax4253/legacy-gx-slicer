# CuraEngine 5.14.1 (third-party)

Legacy GX Slicer slices with **CuraEngine** by UltiMaker, run as a separate program.

- Licence: GNU Affero General Public License v3.0 (AGPL-3.0)
- Source: https://github.com/Ultimaker/CuraEngine/tree/5.14.1
- These files are unmodified. They were copied on 2026-12-14 from the official
  `UltiMaker-Cura-5.14.1-macos-ARM64.dmg` (GitHub release 5.14.1, signed by Ultimaker B.V.,
  SHA-256 9c0e722f2ee3d77ceca984b39f341cc62c7284ea3ffd8836776ffdd6f034f3c5):
  - `CuraEngine` from `UltiMaker Cura.app/Contents/Frameworks/`
  - the libraries next to it: libArcus (LGPL-3.0), libpolyclipping (Boost Software License),
    libtbb / libtbbmalloc / libtbbmalloc_proxy (Apache-2.0), libcura-formulae-engine (LGPL-3.0)
  - `definitions/fdmprinter.def.json` and `fdmextruder.def.json` (Cura resources, LGPL-3.0)
  - `reference_cura_profiles/`: Cura's Flashforge Adventurer 3 definition and quality profiles,
    kept only as a reference for Legacy GX Slicer's own Voxel profile. Not shipped in the app.

Licence texts and notices for all of these, and for the libraries compiled into them, are in
`licenses/` and ship inside the app and the disk image. Keep the source links working, or attach
the exact source to each release.
