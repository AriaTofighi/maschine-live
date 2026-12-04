# Maschine Live

A native macOS host and an Ableton Live 12 Remote Script for the full-size Maschine MK3. The host sends pad notes through MK3 Performance and mirrors both hardware panels on the Mac. The Remote Script provides Drum, Mixer, Device, Session, Keys, Step and Browser pages. Fixed velocity is the default until physical pad calibration. [Source audit](docs/MK3KIT-AUDIT.md)

For the current phase, test evidence and next task, start with the [implementation plan and progress tracker](docs/IMPLEMENTATION-PLAN.md#current-phase-and-handoff).

## Run

1. On macOS 14 or later with Xcode, run `./scripts/build-app.sh` from the repository. Launch `dist/MK3Live.app` from Finder. The script signs locally by default. Set `MK3_SIGN_IDENTITY` to a signing identity you control for repeat builds. macOS may ask for permission again after an ad-hoc rebuild.
2. Connect the full-size MK3. Click **Start / stop MK3 input**. Grant Input Monitoring to **MK3 Live** if prompted, reopen the app and start input again. Launching the app alone leaves HID monitoring off.
3. In Live’s MIDI settings enable **Track** for **MK3 Performance**. Select it as input on a MIDI track containing a Drum Rack, choose **Monitor Auto**, and arm the track. Put a sound on MIDI note 36. Strike and release the bottom-left physical pad. Notes are on channel 1 with velocity 100. Set the physical NI Track input off if it duplicates notes when using All Ins.
4. For transport and feedback, copy the `live/MK3Live` folder into your configured **User Library/Remote Scripts** directory. Relaunch Live and select **MK3Live** as a Control Surface with Input and Output set to **None**. The host listens on 127.0.0.1 port 17913. Its key lives under the current user’s Application Support/MK3Live directory. Either launch order is supported by the reconnecting worker. Removing the control-surface entry and this script folder uninstalls the script.
5. Click **Claim displays**. If NI owns them, the bench reports the error. **Release displays** hands back the interface. Play and stop from the MK3, change tempo in Live and select a different track. Turn encoder 1 while moving the fader in Live. Confirm the next turn starts from the current fader value. Disconnecting or changing track closes a touch gesture.

## Test with Live before connecting the MK3

1. Launch the host and leave MK3 input off. Install and select the Remote Script as described in step 4 above. The transport and volume buttons become available when the host receives a track snapshot.
2. In a disposable Live Set, arm a MIDI track with a Drum Rack and a sound on note 36. Use the input and monitoring settings in step 3 above. Start recording an empty clip in Live, then click **Hit pad 1** ten times. Each click sends note 36 at velocity 100 with a release scheduled 100 ms later. Stop recording and count ten notes in the clip. This MIDI check also works before the Remote Script connects.
3. Click **Play** and **Stop** in the host and watch Live’s transport. Move the selected track’s fader in Live, then click **Volume +** and **Volume −** in the host. The fader should move one step from its current position and return. Select another track and change the tempo in Live to check the left preview.

## Hardware bench

- The host previews both 480 × 272 panels as soon as it opens. With the Remote Script connected, select a track and change the tempo in Live to check the left panel. Start playback and move the selected track’s volume fader to check the right panel. This works with MK3 input off and the physical displays released.

- Choose **Start / stop input capture**, play the pads and turn the knobs, then stop and export the TSV. It records monotonic nanoseconds, sample kind, input index, value, and estimated knob span. The first 32,768 entries are retained. Starting a fresh capture clears the previous buffer.
- Select **Left**, **Right** or **Both** and run the five-second panel test. Choose 20, 25 or 30 requested frames/s. The test runs and reports completed USB writes per second per panel. Film both displays to verify the visible cadence. **Send next panel test frame** also works on the desktop previews. In **Both** mode the markers move at different rates. The timed USB test requires a display claim and restores the latest Live state when it finishes.
- With the MK3 driving Live’s audio, record a continuous tone through physical loopback while claiming and releasing the display interface ten times. Check the recording for gaps and check CoreAudio identity and handle counts across cycles. Repeat separately for actual cable removal.
- The Remote Script samples a requested 12 ms timer, checks its thread against initialization, and writes measured median, p95 and maximum intervals to Live’s Log.txt. The same log entry reports callback duration and the time commands spent waiting between the socket worker and the Live thread. Each metric summarizes up to 512 recent samples per reporting window. Compare idle and playback. Hardware-independent defaults for pad thresholds are provisional until pad recordings establish calibration.

## Verification

Run from the repository root on macOS with Xcode and Python 3.

```sh
swift test
swift test --package-path vendor/MK3Kit
python3 -B -m unittest discover -s Tests -p 'test_*.py'
./scripts/build-app.sh
```

The Swift host suite checks raw pressure and wraparound, hysteresis, stuck-note cleanup, delivery of 1,000 note-on/off pairs to a separate CoreMIDI receiver, stable ID reuse and collision handling. It also starts the actual Swift listener and Python worker against a simulated Live Song and verifies desktop Play, relative volume up and down, and Stop. A separate receiver checks the ten note-on/off pairs produced by clicking the desktop pad button. The Python regression checks relative volume after a mouse edit, replay, target changes, timeout and disconnect. MK3Kit’s suite covers parsers, image encoding, LED reports and documented API examples.

## Current boundary

Validated on Apple Silicon with macOS 27.2.1, Xcode 27.2 and Swift 6.4.2. In Live 12.4.5 Suite, ten desktop pad presses recorded ten notes with the stock 808 Core Kit. Transport, relative volume, tempo and track feedback, and host reconnection passed. Live’s timer ran at about 20 ms median while idle and playing. Physical strikes, visible panel feedback, and USB/audio handoff still need the MK3. The Drum page follows a single explicitly armed MK3 input on channel 1 or All Channels. The grid reflects the Rack’s visible notes. With ambiguous arming, **Use selected Rack layout** chooses a reference for the pads. The host labels the routing warning and keeps Session Record unavailable until the destination is unique. The arrows change bank, REC targets the displayed scene, TAP sets tempo, and SHIFT + printed pads 1/2 undo and redo. The default velocity is 100. The desktop selector also offers first-contact and 2/4 ms peak capture for the hardware bench. Panic releases owned pitches.

## Mixer and device pages

Choose a page in the host or press MIXER or PLUG-IN. The eight top buttons select mixer strips or toggle the active Mute, Solo or Arm layer. Turn the four-way encoder to change layer, use up/down to select a send, and push to switch between ordinary tracks and returns/Main. The arrows bank eight strips or parameters. In Device, use the four-way encoder to select a device. Turn the eight screen encoders to make relative edits and hold SHIFT for fine movement. The host’s **Controller controls** window exposes the corresponding buttons and encoder steps. Instrument Rack macros use their names and ranges from Live, including a user-mapped Pigments Rack.

**Session and Keys.** SCENE opens a 4 × 4 launcher. The four-way control moves the highlighted rectangle. The top four buttons launch its scenes and the next four stop its tracks. Pads send launch and release to the original slot. Hold REC and press an empty slot to record on an armed track. KEYBOARD places the root at bottom left. Page arrows change octave, horizontal navigation changes root, and vertical navigation cycles Live scale, chromatic, major and minor.

**Step.** Select a looping MIDI Session clip and press STEP. Button 1 creates a one-bar clip in a selected empty MIDI slot. SELECT + pad sets the pitch. A pad adds a note in an empty step, selects an existing note, or cycles through stacked notes. ERASE + the selected step removes that note ID. Encoders 1–3 edit velocity, length and probability. The four-way encoder changes page, up/down changes subdivision, and SWING + a turn changes the swing applied to new offbeat sixteenths. The LEDs interpolate Live’s clock between snapshots and expire after 650 ms without a fresh anchor.

## Personal install and rollback

Run `./scripts/build-app.sh` to build the signed app with the matching Python package and mapping guide inside. Install both into your user profile by pointing the installer at your actual User Library.

```sh
python3 scripts/install.py install --library "$HOME/Music/Ableton/User Library"
```

The default app location is `~/Applications/MK3Live.app`. Relaunch the host and Live to use the installed pair. The bench shows both versions and the protocol version. **Export diagnostics** saves routing, input/display status, the last completed write time for each panel and the last 256 command timings. Each command records its host send and return timestamps and, when available, Live worker arrival, apply start/end and queue depth. Use the exported clock offset to align nanosecond timestamps across processes. The TSV capture also marks MIDI sends and panel queue/completion events. To restore the previous pair, use `rollback` in place of `install`. For removal, deselect MK3Live in Live and run `remove` with the same library and app directory. Prior install files are kept under the app directory’s hidden `.mk3live-install` folder. Choose a separate destination with `--app-dir` when testing a clean profile.

## Browser and personal shortcuts

Press BROWSER or select Browser in the host. The left panel lists Live’s Places and User Library. Turn the four-way encoder to select, push to open a folder or audition again, and use the left arrow to go back. Selection settles for 180 ms before Live receives an audition request. D7 cancels. The right panel shows duration and peaks for readable local WAV and AIFF files. D8 displays its destination before loading a sample into an empty audio slot or requesting a Rack/device preset on a MIDI track. An occupied or frozen audio destination disables sample loading. Preview uses Live’s Cue Out.

The host creates `~/Library/Application Support/MK3Live/mappings.json` on first launch. The default Group A shortcut selects the uniquely named **Drums** track and opens Drum. Its performance target continues to follow arming and routing. The controller window has **Reload mappings** and **Restore factory mappings**. An invalid reload keeps the last working bindings.

```json
{
  "version": 1,
  "bindings": [
    {"control": "g1", "mode": "*", "modifier": "none", "action": "edit.drums", "track": "Drums"},
    {"control": "g2", "mode": "Mixer", "modifier": "shift", "action": "page.Device"}
  ]
}
```

Use group buttons `g1`–`g8`, `notes`, `restart` or `fileSave`. Choose a page name or `*`, and `none` or `shift`. Supported actions are `transport.play`, `transport.stop`, `transport.tap`, `edit.undo`, `edit.redo`, `edit.drums` and `page.<page name>`. Wildcard and page-specific bindings must use distinct chords. TAP, the Undo/Redo pads, SWING + encoder and NOTE REPEAT are reserved.

## Studio bench fixtures

Run `python3 scripts/build-fixtures.py` to build four Sets and three half-second audition tones from the locally installed Live Suite Core Library. The output goes into a new directory under `dist/MK3 Studio Bench Project`. Choose a fresh directory with `--output` for a second build. To include the eight-Macro Pigments Rack, add `--pigments-set "/path/to/a/set.als"` pointing to a Set containing a saved Pigments VST3 instance. Its patch state stays in the local generated Rack.

Open **MK3 Studio.als** for Drums armed with Synth selected. Scene 1 on Drums contains the six-beat 3/4 loop starting at beat one, a stacked flam and per-note expression. Scene 2 is empty for recording. Bank across the mixer, unfold the group, and switch to returns. Use **MK3 Two Armed.als** and **MK3 Monitor In.als** for the routing warnings. **MK3 Separate Cue.als** requests outputs 3/4 for Cue while Main uses 1/2. Listen with an interface on which both pairs are enabled.

Add the generated project folder to Live’s Places. Browse the **MK3 Auditions** folder during playback, cancel a preview, then select an empty slot on **Sample destination** to test D8 and Undo. With Pigments available, load **MK3 Pigments.adg** on an empty MIDI track and check its four synth macros, filter cutoff and resonance, and amp attack and release. Save and reopen the Rack in Live to verify the plug-in bindings on the installed version.
