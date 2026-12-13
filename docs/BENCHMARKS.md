# MK3Live performance checks

For silent pad timing, physical strike-to-sound recordings, playing a real Set while switching modes and loading instruments, see [Music benchmarks](MUSIC-BENCHMARKS.md).

Report the computer, macOS, Live version, audio device and buffer, transport state, MK3 connection and host window state with each run. Keep those conditions fixed for comparisons. Save reports outside the checkout or under the ignored `dist/` directory. They contain timing samples and process metrics. Run from the repository root.

## 1. Software regressions

```sh
mkdir -p dist
python3 -B scripts/benchmark.py --save dist/before.json
# After a change
python3 -B scripts/benchmark.py --compare dist/before.json --save dist/after.json
```

Use `--python-only` for a fast subset. The full suite uses a release build, a random loopback port and a disposable key. No connected controller or open Set is needed. The test process checks replies, note counts, gesture release and rendered pixels. The `bridge.feedback` fixture intentionally sleeps 10 ms after each tick. Sending the next command on receipt of the previous result includes nearly a full sleep. `loopback.feedback` waits for socket readability instead. Both include Swift dispatch, TCP, Python processing and JSON. The `decodeToApply` intervals start after Python decoded the command. Neither fixture reproduces Live scheduling.

Version 3 adds workloads and changes timing boundaries. Generate fresh baselines. Old version 2 host trials can still be reprocessed and compared to each other. The runner checks known settings before starting the host or resource sampler and checks observed conditions afterward. Add `--fail-above 15` with `--compare` to exit unsuccessfully for p50 or p95 increases above 15% on a nonzero baseline. This is a user-selected tolerance, not a statistical significance test. Repeat noisy runs on a quiet machine.

* A separate 512-parameter device case exercises a large plug-in bank. The 8, 32, 64, 128 and 256-track fixtures time one production script tick after volume notification or a sound knob command. The selected clip contains 256 or 2,048 notes. Only the visible subset reaches the displays.
* Steady-state ticks disable periodic reconciliation. Keys, Chords, Step, Arrange, Pigments and Wavetable trials force it on each tick. Separate cases cover idle ticks, Mixer levels and switching between tracks in 64, 128 and 256-track Sets with a 2,048-note clip. `wire.snapshot` and `wire.delta` time production JSON encoding and Python decoding of real messages from the 256-track fixture. Only the bank and notes exposed by the protocol cross the wire.
* The other script cases cover play/stop, mute, solo, switching between Drum and Device, Session launch/release and a touched encoder reversing direction. One gesture sample covers begin, four nudges and end.
* PadBank samples include velocity calculation, three-note chords, release and two back-to-back bursts across all 16 pads. They exclude the hardware peak timer and CoreMIDI. The normal test suite also verifies 1,000 note pairs on an isolated CoreMIDI endpoint.
* Drawing compares a retained playhead update with a fresh frame every iteration. Both full and merged dirty-row RGB565 conversion are timed and checked against fresh pixels. LED timing includes the changed-pad comparison on a populated Session page with eight tracks.

## 2. Installed host and real Ableton Live

Use the installed release app and matching Remote Script. Restart Live after script changes. Generate the local fixture once per Live template version, using a new output directory.

Record the verified engine settings with e.g. `--audio-profile "CoreAudio Maschine MK3 48000 Hz 64 samples"` or `--audio-profile off`. This optional label also works for resource samples. It does not change Live's settings. Comparisons require matching labels, and `--trial` preserves a saved label. Unlabelled legacy reports can still be compared with each other.

```sh
python3 -B scripts/build-fixtures.py --output "dist/Performance Bench Project"
open -a "Ableton Live 12 Suite" "dist/Performance Bench Project/MK3 Probe.als"
```

Save any existing work first. Select the first track in the generated eight-track Set and wait for Live to finish loading. The Set contains no clips. Leave the host running. Each command below restarts **MK3Live only**. The host temporarily suspends automatic hardware attachment during software runs. It restores normal operation afterward. Avoid interacting with the apps while measuring.

```sh
caffeinate -di python3 -B scripts/benchmark.py --live hidden --save dist/hidden.json
caffeinate -di python3 -B scripts/benchmark.py --live minimized --save dist/minimized.json
caffeinate -di python3 -B scripts/benchmark.py --live visible --save dist/visible.json
```

The host and Remote Script both check fixture track names. A run alternates tracks 1 and 2 without arming, waits for the expected selection and command acknowledgement, and returns to the initial track after an even number of changes. The minimum interval follows a reproducible permutation of 50 through 70 ms to vary the timer phase. Pending output drains before the next command. Ten warm-up selections precede the measured trials. A missed reply ends the trial and partial reports carry the failure. Compare reports from identical scenarios with `--compare`. A changed connection or actual preview count invalidates the comparison. For a longer run, use an even `--count` above 1,000. Run stopped and during playback separately. Record any sleep, device change or interruption and rerun that trial.

Add `--listener` to a Live trial for the opposite direction. The script changes only the selected track in the fixture. It leaves notification and state generation to Live and the normal listeners, without the usual command-triggered refresh. Use the `selection.*` measurements for this direction. The time from input to state in this test includes a synthetic setup command.

`selection.state.est` estimates notification to host receipt. A periodic refresh can publish a selection before its listener fires. Check missing `selectionNs` separately from missing `state`. The command saves partial results and exits unsuccessfully when timestamps are missing. Try `--count 1100` for a margin above the p99 threshold. Report the number timed and the total attempts together.

For a passive resource profile, keep both applications running and run the following during idle, playback, or a longer playing session. This mode samples both processes once a second and does not send commands or restart anything. Use equal durations and consistent conditions.

```sh
python3 -B scripts/benchmark.py --resources 60 --save dist/idle.json
python3 -B scripts/benchmark.py --resources 60 --save dist/idle-next.json --compare dist/idle.json
```

## 3. Physical MK3

```sh
python3 -B scripts/benchmark.py --live visible --hardware --save dist/hardware.json
python3 -B scripts/benchmark.py --trace "$HOME/Library/Application Support/MK3Live/Captures/"*.tsv --save dist/pads.json
```

Hardware mode uses 40 measured selections by default. The fixture changes the left display and group LEDs. The right panel can legitimately stay unchanged. To check both panels, open Window → Diagnostics, select Both and 30 fps, then use Measure 5 s. This counts successful frame writes. It does not read the physical LCD.

To time real controls, move the knobs and press buttons, then use File → Export Diagnostics. Analyze that file with `python3 -B scripts/benchmark.py --diagnostics "/path/to/MK3 Live diagnostics.json"`. The host retains the last 256 command results. Dispatch starts at the HID callback. Reply ends at acknowledgement of the command, before the updated state is necessarily drawn.

For physical pad samples, start capture in Diagnostics, play a counted sequence of single taps, accents, flams and chords, then stop capture. Supply the resulting TSV alone to isolate that run. New captures record the velocity mode at capture start and on changes. Comparison requires one known, matching mode for matched strikes. Mixed and older captures can still be inspected. The analyzer pairs each explicit hardware edge with the first attributed send of the same type on the same pad. Remaining edges can reflect pressure-based releases, suppression, controls or incomplete traces. They are not proof of dropped notes. Count actual performed strikes separately.

## Reading the report

All raw durations are in nanoseconds. Tables use microseconds, nearest-rank percentiles and population standard deviation for jitter. IQR is p75 minus p25. p99 is suppressed below 1,000 samples. A negative comparison percentage means lower latency.

* `input.state` measures synthetic control dispatch through the returned selection on the Swift main queue. `live.queue` starts when Python decodes the command. The wait before the socket read belongs to `send.read.est`. `bridge.outAndBack` subtracts Python processing from the host interval and includes scheduling on both sides.
* `finish.publish` includes state generation. `state.rendered` ends after drawing and submission. `state.usb0` ends at the successful left-panel write. `state.ledWritten` requires a changed LED report and a successful synchronous HID return. Only work submitted after state receipt for the same input can count. Coalesced transfers use the newest frame. Keep hardware quiet because other changes after receipt can still affect timings.
* `.est` combines clocks. The report intersects send/receive bounds across the trial and uses the midpoint. Half the interval width gives the offset uncertainty assuming stable clocks. Inconsistent bounds suppress estimates. Selection-listener timings appear only when the notification falls between command start and publication. A normal command can publish before Live delivers its listener notification.
* Resource samples come from macOS top. CPU is per process and overlaps other activity in Live. MEM is a footprint estimate. POWER is an OS score, not watts. IDLEW is cumulative. Reports include the delta and an approximate rate using nominal one-second sample intervals. Abbreviated counters have limited precision. Passive profiles discard the first sample, and long host launches discard four samples total. Minute-scale growth is insufficient to diagnose a leak.
* USB completion and MIDI submission are software endpoints. Validating physical strike-to-sound or light emission requires an independent time reference such as a contact sensor and audio loopback or a photodiode.
