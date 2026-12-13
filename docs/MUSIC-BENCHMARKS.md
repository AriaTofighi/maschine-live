# Pad timing, loaded playback and instrument loads

Run these commands from the repository root. Each produces a JSON report with raw timings in nanoseconds. Console times are microseconds. Add `--compare old.json` to the corresponding command and save to a different file. Use the same count, engine, device, buffer, Live version, plug-in versions and Set. Keep the machine awake and close other benchmarks. Use multiple runs before drawing conclusions about small differences.

## Silent pad test

```sh
python3 -B scripts/benchmark.py --music pads --save dist/pads.json
```

The test runs the release build of PerformancePads and PerformancePort with a private CoreMIDI endpoint. It checks that the source is private before sending the first note. The reference click renders in memory at 48 kHz in 64-frame blocks. No physical controller, microphone, output routing or open Live Set is needed. Ten warmup strikes precede 1,000 measurements per velocity mode.

- `midi` starts when the test injects a pressure sample and ends in the private MIDI receiver.
- `offlineAudio` ends after the first non-silent block has been rendered and checked. Offline rendering can run faster than real time. Do not add the buffer duration to this number and call it pad-to-speaker latency.
- `release` covers an explicit note-off through receipt. Unexpected notes, missing edges, leakage between notes or silent renders fail the trial.

The same pressure is used for each note, rotating across 16 pads. A single strong sample deliberately exercises the whole peak window. Real pressure curves can end that window early. The test excludes physical contact, HID transport, Ableton instruments and audio hardware.

## Comparing pad response with Maschine

Use the same MK3 for both passes. Save the project and record the firmware, software version, sensitivity and scaling settings. Let only one application own the controller at a time. Use Maschine in its native controller mode and MK3Live with a Live MIDI track. Disable fixed velocity, groove, note repeat, velocity effects and input quantization on both sides.

1. Record a dry MIDI pattern in Maschine. Play ten soft, ten medium and ten strong hits on each pad, leaving a gap between groups. Repeat with a roll and an adjacent loud/quiet pair in both orders. Export the pattern as MIDI.
2. Close Maschine. Repeat in Live with MK3Live's default settings. Capture the raw input through Window → Diagnostics at the same time and export the recorded MIDI clip.
3. Compare the note counts against the intended hits before comparing velocities. For each pad and strength, compare median velocity, spread and how often velocity reaches 1 or 127. Check for missing quiet hits after accents and for extra neighboring notes. Alternate which application goes first on subsequent passes.
4. Keep a separate pass for the 16 Velocities pads and fixed values. Check the note numbers and velocity on each pad. Two performances by hand can show a practical difference in feel. Establishing identical response curves would require repeatable, instrumented strikes.

Raw pressure logs alone cannot establish the intended number of strikes. A hardware edge can be missing from a quiet pressure excursion, and the same movement can generate multiple sensor reports.

## Real Live under load

Save your work first. Generate the Set from the installed Live 12 Suite template into a **new** folder. Keep the generated file local.

```sh
python3 -B scripts/build-fixtures.py --output "dist/Music Bench Project"
open -a "Ableton Live 12 Suite" "dist/Music Bench Project/MK3 Load.als"
```

Use a clean copy, track 1 selected, transport stopped, metronome off and all tracks unarmed. Keep the generated main and cue levels at zero. Do not change routing or interact while the trial runs. The runner checks the last loaded path in Live's log and compares the file with a freshly generated copy. It checks track names, type and transport flags in Live. On-disk checks cannot detect manual mixer changes made after opening.

```sh
profile="CoreAudio Maschine MK3 48000 Hz 64 samples"
caffeinate -di python3 -B scripts/benchmark.py --music workload --count 1000 --audio-profile "$profile" --save dist/loaded.json
python3 -B scripts/benchmark.py --music instruments --count 6 --audio-profile "$profile" --save dist/instruments.json
python3 -B scripts/benchmark.py --music pigments --count 4 --audio-profile "$profile" --save dist/pigments.json
```

Replace the label with the verified audio settings. The label does not change settings. Each Live test temporarily quits MK3Live, connects the release test process to the installed script through the production bridge and relaunches the app on exit if it was running. These tests exclude physical LED and LCD output. Keep ordinary hardware tests short and separate.

1. **workload** plays the 32-beat Arrangement loop using the installed drum rack, bass, Wavetable and effects. Changing meter levels confirm that Live is processing signal. It alternates tracks 1 and 2, triggers an independent private pad test once per selection, cycles through ten screen modes and moves between Browser categories. Every operation waits for acknowledgement and matching state. The pad click goes through the private renderer alongside Live, never into the playing Set. The default is 200 selections. Use a multiple of ten. A 1,000-selection run gives 100 samples per mode. Input is sent back-to-back, so this is a busy control test. It stops transport at the end.
2. **instruments** loads Drift and Wavetable alternately onto the empty seventh track. It checks the load token, new device identifier, synth class, track and available parameters. The first insertion and later replacements are included. Use an even count between 2 and 12.
3. **pigments** requires the Arturia plug-in and the app's two indexed scratch racks in User Library, under `Presets/Instruments/MK3Live Pigments/_Scratch/MK3 Pigments A.adg` and `MK3 Pigments B.adg`. It loads A on the empty eighth track, then alternates B and A. It measures the first load separately. It checks the new load notice, destination track, rack name and parameter count. Use 2 to 12 loads.

Both load trials run stopped. Live may automatically arm the destination on first insertion. The test allows that track only and disarms it on success. Loads modify the disposable Set. Reopen a fresh copy before repeating the same load trial. If interrupted, check the transport and arm state before resuming. Discard only changes in the disposable Set. A load ends at confirmed controls in the bridge, before any physical screen write. It does not establish when a first played note would be audible.

## Physical strike to sound

Use an existing synchronized stereo PCM WAV. The analyzer never opens any audio device. Left should contain a contact sensor's strike transient and right the resulting line output, captured by the same recorder. A microphone at the speaker adds acoustic travel and room noise. Document the sensor, geometry and routing. Do not connect amplified speaker outputs to recorder inputs or enable an input monitoring loop.

Use a short, immediate sound, no backing track, no effects tails and no quantization. Leave at least 250 ms of silence at the start, play a counted sequence of separate taps at least 500 ms apart, and leave silence after the last hit. Export without independently shifting, aligning or normalizing channels. Use 16-, 24- or 32-bit integer PCM at 44.1 kHz or higher.

```sh
python3 -B scripts/benchmark.py --pad-audio trial.wav --hits 30 --velocity-mode peak4ms \
  --audio-profile "MK3 48k 64, short click, contact sensor and line output" \
  --thresholds -30 -40 --save dist/physical.json
```

Set each threshold in dBFS above its channel's noise and below its weakest intended onset. Inspect the waveform and keep thresholds fixed between runs. The onset is the first crossing after 100 ms of quiet. A response must arrive within 200 ms and before the next tap. The JSON records both channels' frame indices and each matched pair. Clipped samples, simultaneous crossings, taps under 250 ms apart, a count mismatch and unmatched responses invalidate the comparison. Inspect for bleed and systematic sensor delay even on successful runs. Percentiles below 1,000 samples omit p99. Never play extra physical strikes solely to fill a percentile.
