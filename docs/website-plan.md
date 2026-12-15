# Legacy GX Slicer download website: plan

A small, fast, one-page site where Voxel owners can understand Legacy GX Slicer in 20 seconds and
download it. No accounts, no tracking, no server code.

## Decisions you need to make first

| Decision | Options | Recommendation |
|---|---|---|
| **Notarization** | (a) Join the Apple Developer Program ($99/year), get a *Developer ID Application* certificate, notarize. (b) Ship unnotarized. | **(a).** Your Mac only has an *Apple Development* certificate, which can't sign apps for others. Without notarization, every user has to go to System Settings › Privacy & Security › Open Anyway on first launch, and many will stop there. `scripts/package.sh` does the signing and notarization once the certificate exists. |
| **Legacy GX Slicer's own licence** | Open source (GPL-3.0 or MIT) or closed source. | **Open source, GPL-3.0**, code on GitHub. CuraEngine runs as a separate program, so a closed Legacy GX Slicer would be allowed, but publishing the code makes the AGPL source duty trivial, earns trust from makers, and lets other Voxel owners fix protocol quirks. |
| **Name and domain** | Check that "Legacy GX Slicer" is free (App Store, trademarks, domains). | Do this before printing anything with the name on it. If taken, pick the name before buying a domain. |
| **Price** | Free, free + donations, or paid. | Free, with an optional donation link (GitHub Sponsors or Ko-fi). |

## Hosting

**GitHub Pages + GitHub Releases** (free):
- The site: a static page in the repository (`/website`), served by GitHub Pages at a custom domain
  such as `legacygxslicer.app` (about $15/year) or free at `<user>.github.io/legacy-gx-slicer`.
- The downloads: each version's `.dmg` and `.sha256` attached to a GitHub Release. The site's
  Download button points at `https://github.com/<user>/legacy-gx-slicer/releases/latest/download/LegacyGXSlicer.dmg`,
  so it never needs editing for a new version (upload the file under that fixed name too).
- Bandwidth: GitHub Releases has no practical limit at this size (13 MB per download).
- Alternative if you stay closed source: Cloudflare Pages for the site and Cloudflare R2 for the
  `.dmg` (free tier covers thousands of downloads a month).

## The page

One page, light and dark mode, using the app's teal and the app icon. Sections, top to bottom:

1. **Hero:** icon, "Legacy GX Slicer", one line ("Slicing and printing for the Monoprice Voxel. Nothing
   else."), a big **Download for Mac** button with "Version 0.1.0 · macOS 15+ · Apple silicon ·
   13 MB" under it, and a screenshot of the main window with a model on the bed.
2. **Why:** three short points with screenshots: one window from model to print; prints over
   Wi-Fi with live temperatures and progress; asks before it heats or moves your printer.
3. **Features:** loading, transform tools, supports with the red overhang view, layer preview,
   time and filament estimate.
4. **Safety:** what Legacy GX Slicer checks before sending (temperature limits, positions within the bed),
   and that it never starts a print without your confirmation.
5. **Install:** drag to Applications; first-launch steps (only while unnotarized); how to find the
   printer's IP address on its screen.
6. **FAQ:** Which printers? (Voxel only.) Is it safe for my printer? Does it need an account or
   internet? (No; only your Wi-Fi.) Intel Macs? (Not yet.) How do I report a problem?
7. **Footer:** version history link, source code links (Legacy GX Slicer, and CuraEngine 5.14.1 with its
   AGPL notice), licences, "not affiliated with Monoprice, Flashforge or UltiMaker", contact.

Use your own screenshots of Legacy GX Slicer only. No Monoprice, Flashforge or Cura logos or product photos.
Saying "for the Monoprice Voxel" to describe compatibility is fine; the disclaimer covers it.

## Licence duties on the site

- Link to CuraEngine's source at the exact tag shipped (5.14.1), and to libArcus and
  CuraFormulaeEngine. Safer still: attach the source archives of those exact versions to each
  GitHub Release, so the source stays available even if UltiMaker's links change.
- Put the AGPL/LGPL notices and `THIRD-PARTY-NOTICES.txt` on a "Licences" page (they're already in
  the app and the disk image).

## Releasing a version (once set up)

1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`.
2. `SIGN_IDENTITY="Developer ID Application: … (TEAMID)" NOTARY_PROFILE=legacygx ./scripts/package.sh`
3. Install the `.dmg` on a second Mac or a fresh user account and run a test print.
4. Create a GitHub Release, upload `Legacy GX Slicer-x.y.z.dmg`, `Legacy GX Slicer.dmg` (same file) and the
   `.sha256`, with short release notes.
5. Update the version line on the site.

Later: built-in update checks (Sparkle, MIT licence) once more than a handful of people use it.

## Before the first public release

- Finish the real-printer checklist (`docs/real-printer-checklist.md`) and fix what it finds;
  pause, resume and cancel are still unverified on a real Voxel.
- Ask two or three other Voxel owners to try a test build.
- Optionally build CuraEngine from source yourself (reproducible, and adds Intel Mac support).
- Put the project under git and on GitHub.

## Rough effort

| Task | Time |
|---|---|
| Apple Developer enrolment and certificate | 1–2 days of waiting, 30 min of work |
| Page design and build (static HTML/CSS) | 1 day |
| Screenshots | 1 hour |
| Domain, GitHub Pages and first release | 1–2 hours |
