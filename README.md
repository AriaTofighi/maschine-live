# Maschine Live

A native macOS host and an Ableton Live 12 Remote Script for the full-size Maschine MK3. This is the first hardware-bench build. Pads publish fixed-velocity notes 36–51 on a dedicated CoreMIDI source. Play/Stop control Live, encoder 1 adjusts the selected track’s volume, and the panels show its name, tempo, volume and transport state. The physical PLAY LED follows Live. The input path uses a vendored, reviewed version of MK3Kit. [Source audit](docs/MK3KIT-AUDIT.md)

For the current phase, test evidence and next task, start with the [implementation plan and progress tracker](docs/IMPLEMENTATION-PLAN.md#current-phase-and-handoff).

## Run

1. On macOS 14 or later with Xcode, run `./scripts/build-app.sh` from the repository. Launch `dist/MK3Live.app` from Finder. The script signs locally by default. Set `MK3_SIGN_IDENTITY` to a signing identity you control for repeat builds. macOS may ask for permission again after an ad-hoc rebuild.
2. Connect the full-size MK3. Click **Start / stop MK3 input**. Grant Input Monitoring to **MK3 Live** if prompted, reopen the app and start input again. Launching the app alone leaves HID monitoring off.
3. In Live’s MIDI settings enable **Track** for **MK3 Performance**. Select it as input on a MIDI track containing a Drum Rack, choose **Monitor Auto**, and arm the track. Put a sound on MIDI note 36. Strike and release the bottom-left physical pad. Notes are on channel 1 with velocity 100. Set the physical NI Track input off if it duplicates notes when using All Ins.
4. For transport and feedback, copy the `live/MK3Live` folder into your configured **User Library/Remote Scripts** directory. Relaunch Live and select **MK3Live** as a Control Surface with Input and Output set to **None**. The host listens on 127.0.0.1 port 17913. Its key lives under the current user’s Application Support/MK3Live directory. Either launch order is supported by the reconnecting worker. Removing the control-surface entry and this script folder uninstalls the script.
5. Click **Claim displays**. If NI owns them, the bench reports the error. **Release displays** hands back the interface. Play and stop from the MK3, change tempo in Live and select a different track. Turn encoder 1 while moving the fader in Live. Confirm the next turn starts from the current fader value. Disconnecting or changing track closes a touch gesture.

## Hardware bench

- Choose **Start / stop input capture**, play the pads and turn the knobs, then stop and export the TSV. It records monotonic nanoseconds, sample kind, input index, value, and estimated knob span. The first 32,768 entries are retained. Starting a fresh capture clears the previous buffer.
- Select **Left**, **Right** or **Both** and run the five-second panel test. It requests up to 30 frames/s and reports completed USB writes per second per panel. Film both displays to verify the visible cadence. **Send next panel test frame** advances the two markers at different rates.
- With the MK3 driving Live’s audio, record a continuous tone through physical loopback while claiming and releasing the display interface ten times. Check the recording for gaps and check CoreAudio identity and handle counts across cycles. Repeat separately for actual cable removal.
- The Remote Script samples a requested 12 ms timer, checks its thread against initialization, and writes measured median, p95 and maximum intervals to Live’s Log.txt. Compare idle and playback. Hardware-independent defaults for pad thresholds are provisional until pad recordings establish calibration.

## Verification

Run from the repository root on macOS with Xcode and Python 3.

```sh
swift test
swift test --package-path vendor/MK3Kit
python3 -B -m unittest discover -s Tests -p 'test_*.py'
./scripts/build-app.sh
```

The Swift host suite checks raw pressure and wraparound, hysteresis, stuck-note cleanup, delivery of 1,000 note-on/off pairs to a separate CoreMIDI receiver, stable ID reuse and collision handling. It also starts the actual Swift listener and Python worker against a simulated Live Song and verifies a full play/stop exchange. The Python regression checks relative volume after a mouse edit, replay, target changes, timeout and disconnect. MK3Kit’s suite covers parsers, image encoding, LED reports and documented API examples.

## Current boundary

Validated on Apple Silicon with macOS 27.2.1, Xcode 27.2 and Swift 6.4.2. Live 12.4.5 Suite is installed on the development Mac. Physical strikes, USB/audio handoff, runtime timer behavior inside Live and Live Set recording need a bench session. Armed-track layout discovery, calibrated velocity curves, mixer banks, Session launch, sequencing and browsing are later milestones. The current fixed Drum Rack bank keeps its routing while device selection changes.
