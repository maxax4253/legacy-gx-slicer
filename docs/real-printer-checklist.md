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

12. Untick "Use a simulated printer", close and reopen the Connect panel. Does the Voxel appear
    under **Printers on your network**, and with what name? (If it shows only an address and no
    name, the discovery message didn't get an answer and the backup subnet check found it.)
13. Click the video button in the status bar. Does the camera show a picture? If not, try camera
    port 80 in the Connect panel, and tell me what you see at `http://<printer IP>:8080/?action=stream`
    in Safari.
14. During a print with Timelapse ticked: after it ends, is there a video in Movies › Legacy GX Slicer?
15. Close the Legacy GX Slicer window during a print: the printer icon with the percentage should stay
    in the menu bar, and a notification should appear when the print finishes.

## D. Things I couldn't know without the printer

- Exact status wording (MachineStatus / MoveMode values while heating, paused and finished).
- Whether M27 reports bytes or percent, and whether it reports layers.
- Whether pause (M25), resume (M24) and cancel (M26) do what FlashPrint's do.
- What the printer does with a half-sent file if you press × during an upload.
- Whether the Voxel accepts the `.gx` header Legacy GX Slicer writes (field 0x28 still unconfirmed).
- Whether the Voxel answers the discovery message on 225.0.0.9:19000, and its camera's port.

## Developer note

`swift build --product gxtool && .build/debug/gxtool mock 8899 samples/cube_20mm.gx` runs a
simulated Voxel on 127.0.0.1:8899, already printing that file, and prints every command it
receives. Point Legacy GX Slicer at IP 127.0.0.1 to watch a full session.
