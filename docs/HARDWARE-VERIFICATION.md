# Verification in Live and on the MK3

Use a disposable copy of the test Set. Record the date, commit, macOS and Live versions, MK3 firmware, USB connection, audio interface, sample rate, buffer size and Set. Include the host window state and whether Live was playing or recording. Save raw captures locally and add a short result here with sample count, median, p95, worst case and failures.

Follow [Measure pad response](../README.md#measure-pad-response) for captures and per-control checks. The [performance checks](BENCHMARKS.md) cover repeatable software and bridge trials. The [music benchmarks](MUSIC-BENCHMARKS.md) cover physical strike-to-sound timing and instrument loads.

## Recorded evidence

These measurements describe earlier builds. Keep host MIDI output, Live receipt, audible output and visible feedback separate when comparing runs.

| Date | Setup | Observation |
| --- | --- | --- |
| 2026-12-03 | Live 12.4.5 Suite, armed 808 Core Kit, MK3 Performance, Monitor Auto, 120 BPM | Ten desktop hits recorded ten Session notes at pitch 36 and velocity 100, lasting 0.201–0.203 beats. The track peaked at −12.7 dB. Play, Stop, relative volume and track selection worked. The MIDI endpoint ID stayed 1296773968 across host restart. |
| 2026-12-03 | Live at 48 kHz, 64 samples, requested 12 ms timer | Median and p95 callback intervals were 20.00 and 21.08 ms stopped (256 intervals), 20.07 and 20.62 ms playing (258 intervals). The playing maximum was 60.83 ms. |
| 2026-12-03 | Live at 48 kHz after restart, requested 4 ms timer | Median and p95 callback intervals were 9.80 and 11.16 ms stopped (264 intervals), 9.86 and 11.15 ms playing (260 intervals). These measure callback cadence only. |
| 2026-12-05 | Physical MK3, three pressure and control captures | A 1–16 pad sweep and overlapping pads 13 and 14 produced 18 matching host MIDI note pairs. The first SHIFT chord missed the down edge in the capture. Three isolated SHIFT taps were complete. Live receipt of the physical strikes remains open. |

## Open checks

### Pads, controls and displays

- [ ] Capture counted soft and hard strikes and full releases on every pad, rolls, flams, adjacent chords and idle neighbors. Replay 1,000 labeled strikes to an independent MIDI receiver. Check for missing, extra, neighboring or stuck notes. Record a physical take in Live and compare note counts and velocities.
- [ ] Measure HID report spacing and p95 from the first HID callback to CoreMIDI receipt, with screens active and with the host behind Live. Original targets were ≤5 ms for immediate velocity and ≤12 ms with a 2–4 ms peak window. Measure physical strike to audio separately.
- [ ] Turn each encoder across several wraps in both directions, reverse direction while touching and release during a page change. Compare hardware input, applied Live value and returned state. Target p95 below 50 ms for movement to Live under playback. Check transport separately.
- [ ] Compare asymmetric region writes against the previews using [Diagnostics](../README.md#development). Measure USB completions on each display alone and both together during mixer activity, knob turns and playback. Check for stale pixels, repeated static frames and a growing queue. Report actual throughput at each requested rate.
- [ ] Film hardware input to LED and confirmed Live change to LED or label separately. Target p95 below 50 ms for each path. Check all 16 playhead steps at 128 BPM and distinguish a queued launch from its quantized start.

### Routing, recording and recovery

- [ ] Exercise an armed Drum Rack with a different selected synth, two armed tracks, a Monitor In listener and separate Cue output. Verify which track receives notes and whether browser previews reach Cue. Check a folded group and returns when banking.
- [ ] Start in Arrangement, visit Launcher, Patterns and Sections, then return to Keys. Before pressing REC or SHIFT + REC, predict the action and destination from the displays. Compare with [the recording guide](../README.md#record). While stopped in Arrangement, REC arms recording and PLAY starts the take.
- [ ] Place a two-bar drum clip across eight bars with Patterns D7, then try D8 on the same row. Verify that occupied bars stay intact, including tracks hidden by a group. Check placement at the next free section and listen back from bar 1. Try a section copy across a clip boundary. Test both release orders of SHIFT + DUPLICATE and preserve DUPLICATE + group.
- [ ] Run ten display claim/release cycles while recording continuous MK3 audio. Check for gaps, resets, engine restarts and successful return to NI software. Separately try ten cable reconnects, three sleep/wake cycles and both app launch orders. Check note releases, endpoint identity and full state within ten seconds of interface availability.
- [ ] Compare a 45-minute recording with a baseline without the host. Inspect dropouts, memory and queue growth. In a disposable session interrupt a touch, reconnect and verify that gestures close, highlights clear and automation and Undo/Redo still work. Check off-grid notes, expression and a looping 3/4 clip after editing.

For device changes, A/B comparisons, saved patches and plug-in rebuilds, use the [sound editor checks](SOUND-EDITORS.md#checks-in-live).
