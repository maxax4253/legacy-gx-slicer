# Real-printer checklist (stage 4)

Everything below was tested only against Legacy GX Slicer's simulated Voxel. Please run it on the real
printer, in this order, and note what happens. Stop at the first surprise.

Before you start: printer on, bed clear, PLA loaded, and you're next to it.

## A. Connecting (reads only, nothing moves)

1. Open Legacy GX Slicer, click the printer button (bottom left).
2. Make sure **Use a simulated printer** is unticked, type the printer's IP, press **Connect**.
   - Expect: green dot, "Connected"; the bottom bar shows "Ready · <IP>" and room-temperature
     readings for nozzle and bed.
3. Open **Printer replies** and copy all of it into a note for me. This is the most useful thing
   you can send: it tells me the Voxel's exact wording for status, temperatures and progress.
4. Quit and reopen Legacy GX Slicer: the IP should still be filled in.
5. Disconnect, type a wrong IP (e.g. 10.10.100.1), Connect: expect "Can't reach the printer" within
   about 8 seconds, not a hang.

## B. Upload without starting (nothing heats)

6. Open `samples/cube_20mm.stl`, **Slice**, **Print**. Read the question, then choose
   **Send Without Starting**.
   - Expect: the bottom bar shows "Sending cube_20mm.gx" with a progress bar, then a message that
     the file is on the printer.
   - Check the file appears in the printer's own file list, with its preview picture.

## C. A real print (heats and moves; you confirm in the app)

7. **Print** again, and this time choose **Print**.
   - Expect: "Heating", then "Printing · cube_20mm.gx", temperatures climbing to 215 °C / 50 °C,
     progress and layer numbers moving.
   - Watch the first layer stick (first layer is 0.27 mm with a skirt).
   - Check the fan comes on from the second layer (`M106 S255`).
8. **Pause** (bottom bar). It acts at once, without asking.
   - Expect: the head parks, the bar shows "Paused". If the printer's screen says paused but
     Legacy GX Slicer doesn't, copy the **Printer replies** for me.
9. **Resume** (same button, now a play symbol). It asks first.
   - Expect: reheats if needed, carries on printing where it left off.
10. **Cancel** (×). It asks first.
    - Expect: the print stops, the head moves away, the bar returns to "Ready".
11. If you have time, print the cube to the end and tell me what the bar shows when it finishes.

## E. Finding the printer and the camera (reads only, nothing moves)

12. Open the printer panel (printer button, bottom left). Does the Voxel appear under **Printers**
    by itself, and with what name? Click its row to connect. Next time the app opens it should
    reconnect without asking.
13. Click the video button in the status bar. With the camera port on Automatic the app tries
    ports 8080, 80, 8081 and 8000 (never 8899, the control port). If it says no camera answered,
    check whether FlashPrint shows a camera picture for this printer at all.
14. During a print with Timelapse ticked: after it ends, is there a video in Movies › Legacy GX Slicer?
15. Close the Legacy GX Slicer window during a print: the app quits. Reopen it: it should reconnect
    within a few seconds and show the print's progress (not "busy with another program").

## Found on the real Voxel (2026-12-15)

- Status, temperatures and progress read correctly while printing; M115 gives the name "Voxel".
- No network camera: nothing answers on ports 8080, 80, 8081 or 8000.
- Control is one program at a time. A connection cut off after `M601 S1` without `M602` leaves
  the printer answering "Control failed" to everyone, and `M602` from a new connection doesn't
  free it: only switching the printer off and on does. The app now always finishes its
  conversation before quitting (also on SIGTERM).

## F. Added 2026-12-16: files on the printer, history, menu-bar camera

1. Connect panel › **Files on the printer** › **Show**. It only reads (M661). Does the list
   match what the printer's own screen shows under its files? If it's empty or wrong, open
   **Printer replies** and send me the text after "CMD M661".
2. Click **Print** next to a file. It must ask first; say Cancel the first time. Then try it for
   real with a small file: it should start straight from the printer's storage.
3. After any print started from the app, **File › Print History** (⌘Y) lists it, and says
   Finished or Cancelled when it ends.
4. Click the printer icon in the menu bar during a print: the camera picture should show there.

## D. Things I couldn't know without the printer

- Exact status wording (MachineStatus / MoveMode values while heating, paused and finished).
- Whether M27 reports bytes or percent, and whether it reports layers.
- Whether pause (M25), resume (M24) and cancel (M26) do what FlashPrint's do.
- What the printer does with a half-sent file if you press × during an upload.
- Whether the Voxel accepts the `.gx` header Legacy GX Slicer writes (field 0x28 still unconfirmed).
- Whether the Voxel answers the discovery message on 225.0.0.9:19000, and its camera's port.
- The exact layout of the Voxel's M661 file list (the app reads the usual Flashforge layout and
  falls back to finding names ending in .gx, .g or .gcode).

## Developer note

`swift build --product gxtool && .build/debug/gxtool mock 8899 samples/cube_20mm.gx` runs a
simulated Voxel on 127.0.0.1:8899, already printing that file, and prints every command it
receives. Point Legacy GX Slicer at IP 127.0.0.1 to watch a full session.

## G. Print speed during a print

- [ ] During a print, click the gauge button in the bottom bar and set 120 %. The head should visibly move faster, and the printer log (Help › Show Printer Log) should say "Speed set to 120 %".
- [ ] If the app says the printer didn't accept it, copy the "Speed change refused" line from the printer log: the Voxel's firmware may not support M220.
- [ ] Set it back to Normal (100 %).
