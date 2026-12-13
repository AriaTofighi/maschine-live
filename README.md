# Maschine Live

Play and control Ableton Live 12 from a full-size Maschine MK3.

- **MK3Live.app** reads the pads, knobs and buttons, sends notes to Live and drives both MK3 displays.
- **MK3Live Remote Script** runs inside Live and handles transport, mixer, devices, clips and the browser.

Requires macOS 14 or later, Xcode, Python 3 and Ableton Live 12.

The [printable MK3Live handbook](docs/mk3live-handbook.pdf) covers the controller workflow. One recording shortcut has changed since publication. In Arrangement, if playback is stopped, press **REC** to arm recording and **PLAY** to start the take.

## Install

```sh
./scripts/build-app.sh
python3 scripts/install.py install --library "$HOME/Music/Ableton/User Library"
```

This installs the app to `~/Applications` and the Remote Script to your User Library. Use your own User Library path if it is somewhere else, then restart Live.

The first build creates a personal **MK3Live Local Build** signing identity in your default macOS keychain. Keep that identity so macOS can recognize later builds and retain your Input Monitoring approval. When upgrading from an older ad-hoc build, allow the installed app once and reopen it.

## Set up Live

1. In **Settings › Link, Tempo & MIDI**, choose **MK3Live** as a Control Surface. Set its Input and Output to **None**.
2. Under MIDI Ports, turn on **Track** for **MK3 Performance**.
3. Make a MIDI track with a Drum Rack and select it. Click **Make Playable** in MK3Live, or press **Make playable** on the MK3: the rightmost button above the right display. Drum shows it whenever the selected track isn't the one the pads play. Keys and Chords show it while no track receives the pads. This sets its input to **MK3 Performance**, sets Monitor to **Auto**, arms it and disarms other tracks receiving the MK3. You can also do this by hand in Live.

If notes play twice, turn off **Track** for the Maschine's own MIDI port.

## Play

1. Open **MK3Live**. The **Live** light turns green once Live is connected.
2. Connect the MK3. The app starts input and claims the displays when it finds the controller, including after a reconnect. If macOS requests **Input Monitoring**, allow MK3Live and reopen it.
3. To use the controller with another app, turn off **MK3 input** and **Displays**. The switches stay off until you turn them on, reconnect the controller, or relaunch MK3Live.

### Pad response

Start with **Peak · 4 ms**, sensitivity **50**, **Linear** scaling and polyphonic aftertouch. MK3Live saves changes automatically. Open **Pads › Pad Settings…** or press **SHIFT + SETTINGS** to adjust them or use **Reset Pad Settings**. These are MK3Live's own curves and timing settings.

- Hold **SETTINGS** and turn **Knob 1** for touch sensitivity. Raise it for lighter taps. **Knob 2** changes velocity scaling from Soft 3 through Linear to Hard 3. Softer curves make quiet strikes louder.
- Tap **FIXED VEL** for a constant velocity. Hold it and turn the **4-way encoder** to set the value from 1 to 127 (initially 100). Tap again to restore the previous dynamic mode.
- In **PAD MODE**, select a drum, then press **SHIFT + FIXED VEL** for **16 Velocities**. Release SHIFT to play. Pad 1 plays softly at 8 and pad 16 plays at 127. The right display shows every value. Press the combination again to return. Switching pages or banks also ends this mode.
- **KEYBOARD** starts on MIDI note 60 (C3) in a new C chromatic Set. The root and scale follow Live when Sync Live is on.

## Pages

Switch pages with the buttons on the MK3 or the page bar at the top of the window (⌘1–⌘9). **Hold SHIFT** on the MK3 for a moment and the displays list what every button does on the current page. Hover a control in the window's MK3 picture for the same text.

| Page | MK3 button | What it does |
| --- | --- | --- |
| Drum | PAD MODE | Pads play the Drum Rack. Arrows change the Rack bank. Buttons 1–4 undo, redo, capture MIDI and quantize. Button 5 switches the knobs between the whole kit and the last pad you hit. Turn the encoder to pick a pad without hitting it. Button 6 switches between the MIDI clip and pad details. Button 8 shows **Make playable** when the selected track isn't the one the pads play. |
| Mixer | MIXER | Buttons 1–4 show Volume, Pan, Sends (press again for the next send) and Returns. Button 7 creates a new audio track; Button 8 creates a new playable MIDI track. Knobs adjust. Arrows move 8 tracks. |
| Device | PLUG-IN | Knobs edit the selected device. Hold SHIFT for fine moves. The 4-way knob picks a device and a bank, push it to enter a Rack. PLUG-IN again turns the device on or off. ERASE + PLUG-IN deletes it. |
| Channel | CHANNEL | Knobs edit the selected track's volume, pan, sends and cue. Arrows pick the track. SHIFT + CHANNEL creates a new playable MIDI track from any page. |
| Arrange | ARRANGER | View four, six, or eight timeline tracks beside the active MIDI or audio clip. D1 fits loop to clip, D2–D4 jump/set locators, D5 spans both displays, D6 cycles track rows, D7 toggles Loop, D8 moves loop to playhead or exits Session override. Touch Knobs 1–8 for loop, zoom, scroll, track volume and sound/pan. SHIFT + ARRANGER switches Live’s desktop view. |
| Session | SCENE | Pads launch a 4 × 4 block of clips. Top buttons launch scenes and stop tracks. Hold REC and press an empty slot to record. |
| Keys | KEYBOARD | Pads play notes. Arrows change octave. The 4-way knob changes root and scale. Button 6 switches between the MIDI clip and pad details. Button 8 shows **Make playable** when needed. |
| Chords | CHORDS | Pads play chords in Live's scale. Arrows change octave. NOTES strip mode strums. |
| Step | STEP | Pads add or select steps in the active MIDI clip (Session or Arrangement). Knobs 1–4 set velocity, length, chance and swing. SELECT + pad sets pitch. ERASE + pad deletes. |
| Browser | BROWSER | Browse Live's Sounds, Drums, Instruments, Audio Effects and MIDI Effects, your Places and your User Library with the 4-way knob. Button 8 loads the selection onto the selected track. Button 7 stops the preview. Press BROWSER again for Pigments presets: SHIFT + 5 stars a preset, SHIFT + 6 shows favorites, recent or all. After you load one, the knobs show its macro names. |

On Drum, Keys and Chords the knobs edit the sound the pads play: the hit drum, the kit, or the instrument. Touch a knob to see the parameters. SHIFT + arrows changes the knob bank.

PLAY resumes from the playhead. RESTART plays from the loop start when looping is on, or bar 1 when it’s off. SHIFT + RESTART toggles the loop.

TAP sets tempo, SHIFT + TAP toggles the metronome. MACRO recalls the next Rack macro variation, SHIFT + MACRO stores one. VARIATION randomizes the Rack's macros.

## Build sounds in Pigments

On the Device page, a selected Pigments opens the Pigments editor. Its pages follow Pigments' own window. The pads keep playing the sound, and the 4-way knob still picks devices and enters Racks.

| Control | What it does |
| --- | --- |
| ◀ ▶ | Previous or next section: engines, Utility, filters, routing, envelopes, LFOs, Functions, Random, Combinate, each FX slot, Arp and Global |
| SHIFT + ◀ ▶ | Jump between Synth, Modulators, FX and Global |
| D1–D7 | Pages of the section |
| D8 | Opens the section's structure menu, where you choose the engine, filter, FX or Random type, a wavetable, a sample (Sample engine, slot 1), or bypass. Turn or push the 4-way knob to pick. You can keep staging changes in any section; once changes are waiting, the menu's first row is **Apply**. In a section without structure choices, D8 applies directly. SHIFT + D8 discards everything staged. |
| Knobs | Edit the parameters. SHIFT for fine moves. ERASE + touch resets a knob to its value at load. |
| Hold SAMPLING | Touch a knob, then tap a pad to modulate it from that source. Turn the knob for the amount. ERASE + pad removes the source. SHIFT shows the second page of sources. Pads don't play while SAMPLING is held. |
| MACRO / SHIFT + MACRO | Recall or store snapshots A and B. With both stored, knob 8 blends from A to B. |
| VARIATION | Randomizes the current section |
| SHIFT + FILE | Saves the sound to `MK3Live Pigments/User`. The Mac asks for a name (the Rack's name is filled in). Saved sounds appear in the Pigments browser under the User bank, tagged with the types of the preset they started from. With changes staged, the first press warns; press again within 8 seconds to save the sound as it plays, without them. |

Live shows at most 128 of Pigments' parameters at once, so MK3Live picks the 128 that matter for the loaded sound. Anything left out shows as **Not in window**. Touch it and press D8, then **Add to window**, to rebuild with that section included (SHIFT + D8 forgets the request).

Applying a change rebuilds the Pigments device in place, keeping its position on the track. It works on any Pigments MK3Live has loaded or rebuilt. For any other Pigments, D8 offers **Make editable** first, which rebuilds it from the matching factory preset, or from an Init sound if there's no match. To start from scratch, browse to the **Init** bank: Init Analog, Wavetable, Sample, Harmonic and Modal are plain patches that can switch to every engine, filter and FX type. Changes you make in Pigments' own window, and Live automation on the device, are lost when it rebuilds. The display warns you before it applies.

**Controller › Regenerate Pigments Racks…** rewrites the exported Racks in your User Library in the new format.

## Build sounds in Live's synths

Live's own synths get the same editor on the Device page: Wavetable, Drift, Meld, Operator, Analog, Collision, Tension, Electric, Simpler and Drum Sampler, also when one sits alone in a one-chain Instrument Rack whose Macros don't drive it. Every edit goes straight to the device, so nothing is rebuilt and Live's Undo takes back any of it.

| Control | What it does |
| --- | --- |
| ◀ ▶ | Previous or next section (Wavetable: Main, both oscillators, Sub, the filters, the three envelopes, both LFOs, the matrix, Global) |
| SHIFT + ◀ ▶ | Jump between groups: oscillators, filters, envelopes, modulation, global |
| D1–D7 | Pages of the section |
| D8 or 4-way push | Opens the section's Structure menu: wave, wavetable category and table, oscillator effect, filter type and circuit, filter routing, LFO shape, voicing (Simpler: playback, warp, crop, reverse). Turning through wavetables plays each one; push keeps it, tilting left puts the original back. SHIFT + push still enters and leaves Racks. |
| Knobs | Edit the parameters. SHIFT for fine moves. ERASE + touch resets a knob to its value when the editor first saw the device. A knob a Rack Macro drives shows **Mapped**. |
| Hold SAMPLING | Wavetable and Drift: touch a knob, then tap a source pad (Wavetable's matrix columns, Drift's modulation sources). Turn the knob for the amount. ERASE + pad removes it. Drift uses the knob's own modulation slots first (filter, pitch, shape, LFO amount), then the three matrix slots. |
| MACRO / SHIFT + MACRO | Recall or store snapshots A and B. With both stored, knob 8 blends from A to B; choices switch half way. |
| VARIATION | Varies the current section's continuous knobs. Waves, switches, pitch and levels stay. |
| SHIFT + FILE | Saves an MK3 patch (`~/Library/Application Support/MK3Live/Native/`) and names the device |
| SHIFT + PLUG-IN | From any page: **New synth**. Pick a synth, then **Init**, one of your MK3 patches, or **Browse presets…**. The new synth takes the place of the selected track's instrument and the Device page opens on it. |

Any parameter the layout doesn't place is on the **More** pages, so every knob of every synth is in reach. MK3 patches store Live's own values by parameter name; Live's `.adv` presets are not written yet.

## Record

MK3Live follows the view already open in Live. **ARRANGER** opens the timeline on both screens and in Live. **SCENE** opens Session on both. Press either button again for Sections or Patterns respectively. The active button stays half-lit on shared pages like Keyboard, Mixer and Step. The right status bar shows **ARR** or **SES**. The recording label shows the recording destination separately, so you can see **ARR REC** while launching Session clips.

**SHIFT + ARRANGER** or **Tab** in Live switches workspace. Shared pages stay open. The timeline and Sections switch to the launcher, while the launcher and Patterns switch to the timeline. **SHIFT + SCENE** stamps a scene without changing workspace.

In Session, REC works the same on every page except the launcher. It records on the track the pads play, in the scene selected in Live. On an empty slot, REC records a 2-bar loop, then keeps looping and overdubs so you can layer more. Press REC again to stop overdubbing. While recording, the right display shows the bar, for example "REC · bar 2 / 2". SHIFT + REC captures MIDI you just played except in the launcher and Patterns, where it toggles Arrangement Record. If no MIDI track receives the MK3, REC records on the selected track.

### PATTERN and EVENTS on the MK3

| Gesture | PATTERN | EVENTS |
| --- | --- | --- |
| Press | Create an empty MIDI clip | Open the selected clip in the [clip editor](#edit-a-clip) |
| SHIFT + press | Pin record length in Session View or loop and playhead controls in Arrangement View | Pin grid and strength above the current page |

Both buttons act immediately. Press SHIFT first to pin a menu, then release both buttons in either order. Repeating the same SHIFT combination leaves the menu open. **Press the same button without SHIFT to close it.**

Use SHIFT with the other button to switch menus directly. A plain press of the other button does its usual action, so **pressing PATTERN from the EVENTS grid creates a clip**.

**Live’s desktop view** determines which PATTERN controls you see and which clips EVENTS edits. For the Session **Patterns** bank, press SCENE twice from a performance page.

In Session View, pin PATTERN and use D1–D4 to pick 1, 2, 4 or 8 bars, D5 to record until you press REC, or D8 to toggle overdub after a take. DUPLICATE doubles the clip.

In either view, pin EVENTS and use D1–D4 to pick the grid, D5 for triplets, D6 for strength and D8 to quantize notes while recording.

Hold **SHIFT** and use the printed pad numbers on any page.

| Pads | Shortcuts in printed order |
| --- | --- |
| 1–4 | Undo, Redo, Step Undo, Step Redo (all use Live’s undo history) |
| 5–8 | Quantize, Quantize 50%, Nudge Left, Nudge Right |
| 9–12 | Clear Notes, Clear Automation, Copy, Paste |
| 13–16 | Semitone Down, Semitone Up, Octave Down, Octave Up |

Keys and Chords show all sixteen pads on the left and the active MIDI clip on the right. In Step, nudge, copy and transpose target the selected note, and clear targets its pitch lane. On Drum, nudge targets the focused drum lane when it contains notes. Clear preserves the clip and loop. Pasting adds notes to the destination clip.

Nudge and Copy use notes that start inside the active loop. Nudging across a loop boundary preserves the note’s duration. Clear Automation works on both audio and MIDI clips.

### In Arrangement View

While Live shows Arrangement View, the same buttons build loops on the timeline. The loop brace is the pattern:

| Button | Arrangement View |
| --- | --- |
| REC | Turns Live's Arrangement Record on or off, like Live's own button. It never moves the playhead or starts playback: while playing it records from the playhead, and while stopped **PLAY** starts the take (with Live's count-in, if set). MIDI Arrangement Overdub follows Layer / Replace. Hold **ERASE + REC** while recording to scrap the take and retry immediately. |
| SHIFT + ERASE | Deletes the selected track (pick it with GROUP A–H first). Live's Undo brings it back. Hold **ERASE + GROUP A–H** does the same for that group button's track. |
| SHIFT + PATTERN | Keeps the timeline visible on the left and opens the Loop & Playhead HUD on the right. D1–D4: 1, 2, 4 or 8 bars · D5: jump loop & playhead to bar 1 · D6: Punch in/out on/off · D7: Layer / Replace · D8: move loop to playhead · **Knobs 1–4:** slide Position, move Start edge, move End edge, scrub Playhead (hold SHIFT for beats) · **◀ ▶:** shift previous/next section · **4D encoder:** slide brace · **4D push:** fit loop to clip. |
| PATTERN | Creates an empty MIDI clip spanning the loop brace (or chosen bar length at the playhead). |
| PLAY | Resumes from the current playhead. Pressing PLAY during playback leaves it running. |
| STOP | Stops playback. Press STOP again while stopped to rewind to the loop start (or bar 1). |
| RESTART | Jumps to the loop start if looping is on, or bar 1 if it’s off, and plays from there. |
| EVENTS | Opens the MIDI or audio clip editor. |
| DUPLICATE | Copies that clip right after itself. **SHIFT + DUPLICATE** copies every track's clips inside the loop brace to the next section and advances the brace. Hold **DUPLICATE + GROUP A–H** to duplicate that track. |
| ERASE + REC / DUPLICATE | Deletes the active Arrangement clip (while recording, **ERASE + REC** scraps and retries the take). **ERASE + Drum Pad** clears that drum lane from the active Arrangement clip. |
| SHIFT + SCENE | Stamps the selected (or playing) Session scene onto the Arrangement timeline and advances the loop brace. Also **SHIFT + D1–D4** on Session stamps that scene. |
| SHIFT + CHANNEL | Creates a new playable MIDI track at the end of the Set (also Mixer D8; Mixer D7 creates an audio track). |
| AUTO | Re-enables overridden Arrangement automation when active, otherwise toggles automation arm. |
| SHIFT + PLUG-IN | New synth: one of Live's synths, or a saved MK3 patch, onto the selected track. |

Session View keeps the clip-slot behaviour above. Press ARRANGER to open the timeline on the MK3 and in Live. Use SHIFT + ARRANGER to switch back to Session.

On **ARRANGER**, hold **SHIFT and tilt the 4D encoder up/down** to move the selected track one position in Live. Stop playback, bring Live to the front and select a single regular track in a Set without groups. Focus the track title if the timeline does not respond. This shortcut needs MK3Live access under macOS System Settings → Privacy & Security → Accessibility. Live performs the move and MK3Live checks the order. If a move is unconfirmed, check Live before trying again.

To copy a song section to a different bar, turn Loop on around the source, stop playback, set the destination with K4 and press **SHIFT + D8** on ARRANGER. All clips must fit entirely inside the source and the destination must be empty across all tracks. The brace follows the copy. This copies whole clips without inserting time or shifting later material.

Scrolling the Arrange timeline horizontally turns Follow off. Push the encoder or press FOLLOW to resume following the playhead.

When an action runs or can't run, the bottom line of the right display says so for a moment, for example "Quantized Bass · 1/16 · 100%" or "Select a MIDI clip to quantize".

### Song sections and pattern banks

From the timeline, press **ARRANGER again** to latch Sections. Press it once more to return. In either grid, the pads follow the two displays from top left. Arrows change banks of 16.

- Tap a section to jump. **SELECT + pad** focuses it without jumping. D1 adds a locator at the playhead. D2 loops the selection to the next locator or song end, D3 jumps and D4 turns Loop off.
- D5 and D7 choose a name. D6 or D8 applies it. While stopped, **ERASE + pad** moves to and removes just the locator. Audio and MIDI stay in place.
- **SHIFT + DUPLICATE** copies whole clips inside the brace to the next empty section. A clip crossing either boundary or occupying the destination blocks the copy. This does not insert time or move later material.

Press **SCENE** for the launcher. **SELECT + pad** selects without firing. **SHIFT + REC** toggles Arrangement Record from the launcher or Patterns, including any armed tracks. Press PLAY if stopped. Launch clips and scenes to record a performance. Regular REC + empty pad still records a Session clip in the launcher.

Press **SCENE again** for Patterns on the selected track. Tap to select a Session clip. REC uses the usual Session recording target. D1 auditions, D2 stops the track, D3 duplicates the slot, D4 duplicates the scene and D5 captures playing clips into a new scene. Press SCENE to return to the launcher.

- D6 cycles 1, 2, 4, 8, 16 and 32 bars. D7 places just the pattern and keeps the brace there for layering. D8 places its entire scene, including folded tracks, then advances the brace.
- Placement starts at the brace when Loop is on, otherwise at the playhead's bar. Loops repeat in whole copies and must fit evenly. One-shots are placed once. Warp audio first. Placements are independent copies. Later Session edits do not update them.
- Occupied destinations on affected tracks block placement. If Live refuses a write after some clips have landed, use Undo to revert the grouped copy.

Standard Device, Channel, Mixer and performance knob labels show **●** for automated parameters and **○** for overridden automation.

## Edit a clip

Press **EVENTS** on a selected clip. In Arrangement the editor follows the selected track and its selected clip, falling back to the playhead or loop start. For Session clip editing switch Live itself to Session View with SHIFT + ARRANGER, then select the slot with SELECT + pad. D8 switches the right display to the clip view. Turning an editor knob brings the controls back.

- **MIDI** · K1 chooses a note in time and pitch order. K2 extends the selection. D5 switches to that pitch across the loop, D6 selects all, D7 toggles looping. K3–8 set velocity, length, probability, timing, velocity ramp and transpose. SHIFT + K8 transposes by Live scale degrees. SHIFT + D7 opens start, end and loop markers on K1–4. D7 returns to notes. These markers change playback within a clip. D1 quantizes the entire clip using the grid and strength from the EVENTS menu. D2 humanizes velocity and timing, D3 divides selected notes in two, D4 toggles mute. The grid shows up to 256 notes. Ratchets create new notes and do not copy per-note expression.
- **Audio** · K1–4 adjust the start/end markers and loop points within the clip. Hold SHIFT for smaller increments. K5–8 change gain, coarse pitch, cents and Warp mode. D1–3 toggle Loop, Warp and mute. D4 converts to Simpler and D5 to a Drum Rack. Warp changes can open a dialog in Live.
- **STEP** · Hold several steps while turning K1–3 for velocity, length and chance. K5 ramps velocities across the selection, K6 nudges timing and K7 humanizes. K4 still changes swing. While holding steps, D5 ratchets them, D6 fills empty cells between them, D7 humanizes and D8 toggles mute. Release the pads to choose the grid again.

## Automation and snapshots

Touch a Device, Mixer or Channel knob, then press **SHIFT + AUTO**. Check the parameter name. On a Session clip K1 sets the starting sixteenth, K2 the number of sixteenths, K3 and K4 the endpoint percentages and K5 the resolution. The left graph previews the ramp. The right shows the current Session envelope when Live supplies it. D1 writes the ramp as steps, D2 writes a flat step, D3 exchanges endpoints, SHIFT + D4 clears this parameter's envelope. D5 re-enables the parameter, D6 toggles automation arm, D7 sets the range to the loop. In STEP on a Session clip hold steps and turn K8 to write the touched parameter. During Arrangement or Session recording, hold **AUTO** while turning a Device, Mixer, Channel or performance knob to arm automation temporarily. Release AUTO to restore the previous arm state. This affects Live’s global automation arm, so other controls you move can also write automation.

**Arrangement passes** use Live’s real-time automation recording. Touch a continuous parameter on the selected track and open **SHIFT + AUTO** with Arrangement visible. Set duration in sixteenths with K2, start and end levels with K3 and K4, and step count with K5. D3 swaps the endpoints. Enable Automation Arm with D6 and start Arrangement recording. After count-in, press **SHIFT + D1** for a ramp or **SHIFT + D2** for a flat value starting now. D4 ends the gesture early. Changing track or leaving the editor also ends it. Stop recording separately. Record can capture other armed tracks and controls. Short passes may skip intermediate steps at high tempos. Passes must fit before loop end and within enabled punch boundaries.

**SHIFT + LOCK** opens mixer snapshots. Choose the selected track or all regular tracks with D7 before storing. Changing scope clears A and B. D1/D3 store, D2/D4 recall volume, pan, sends, mute and solo. K8 blends them. D5/D6 start a transition toward A/B over K2 bars of playback. D8 cancels. Snapshots are temporary and reference the original tracks.

## Sampling and mixing

**SAMPLING** outside the sound editors opens the recording controls. D1 creates an audio track. D2 selects Resampling, D3 external input. Both set monitoring Off. D4 arms the track. Disarm other tracks first. D5 records in Arrangement or fires the highlighted empty Session slot. Use STOP to finish. Select the recording and press D6 to convert it to Simpler. D7 opens Slices.

In **Slices**, D1 selects Slice mode. K1–3 adjust sample boundaries and cursor (the encoder moves the cursor too). K5–6 edit sensitivity and style. D2 inserts at the cursor and D3 removes the nearest removable marker. D4 crops, D5 reverses and D6 converts a sliced Simpler into a Drum Rack. D7 opens pad controls. Play the armed instrument from PAD MODE.

Press **CHANNEL twice** for Routing. K1–4 cycle available input/output types and channels, K5 monitoring, K6 a name preset applied with D3, K7 track color and K8 volume. D1 folds an existing group and D2 selects its parent. D7 opens Chain, D8 opens Pads.

- **Chain** · D1/D2 select devices, D3 bypasses, D4/D5 move within the track, K1 or the encoder chooses a native effect to insert with D6. PLUG-IN opens device banks. EQ Eight, Auto Filter, Compressor, Delay, Echo, Reverb and Roar offer shortcut banks when Live exposes at least four matching parameters. The graphs show normalized parameter levels. The original banks remain available.
- **Pads** · D1/D2 mute and solo the selected drum pad. D3 enters the sample browser for a loaded pad. Check the destination before loading. D4 opens Slices. D5/D6 or the encoder navigate pads. K1 changes choke group on supported chains, remaining knobs control its mixer.

## Note Repeat

Hold **NOTE REPEAT** and play pads. On Drum, held pads repeat together. On Keys and Chords, held notes play one at a time as an arpeggio. While Live is playing, repeats land on Live's beat grid.

While Note Repeat is on, buttons 1–4 pick 1/4, 1/8, 1/16 or 1/32, and button 5 switches to triplets. On Keys and Chords, buttons 6–8 choose Up, Down or Up & down. On Drum, button 8 latches. SHIFT + NOTE REPEAT also latches. Press NOTE REPEAT again to stop.

FOLLOW toggles Live's Follow.

## Shortcuts

Group A–H select tracks 1–8. Group buttons can also run your own shortcuts. Edit `~/Library/Application Support/MK3Live/mappings.json`, then choose **Controller › Reload Shortcuts** (⇧⌘R).

```json
{
  "version": 1,
  "bindings": [
    {"control": "g1", "mode": "*", "modifier": "none", "action": "edit.drums", "track": "Drums"},
    {"control": "g2", "mode": "Mixer", "modifier": "shift", "action": "page.Device"}
  ]
}
```

| Field | Values |
| --- | --- |
| `control` | `g1`–`g8`, `notes`, `restart`, `fileSave` |
| `mode` | a page name, or `*` for every page |
| `modifier` | `none` or `shift` |
| `action` | `transport.play`, `transport.stop`, `transport.tap`, `edit.undo`, `edit.redo`, `edit.drums`, `page.<page name>` |

## Without the MK3

The app works without the hardware. Click or drag the pads, knobs and buttons in the main window to play it. **Test Pad** plays the bottom-left pad.

### On-screen performance controls

Press **SETTINGS** to bring the controller window forward or restore it from the Dock.

On the Mac faceplate, click **SHIFT**, then **PATTERN** or **EVENTS**, then **SHIFT** again to release it. The menu stays pinned. Click the menu’s button without SHIFT to close it.

## Measure pad response

**View › Check Controls** (⌘K) opens an inspector beside the controller. On **Input**, click **Start Capture** once. Press and release the highlighted button on the MK3, or follow the displayed gesture for a pad, knob, encoder or strip. The highlight advances to the next unchecked control. You can also use controls in any order. Capture stops and saves when all inputs are verified. To take a break, click **Stop Capture** and the next session will skip your completed checks.

Switch between **Hardware input** (a complete gesture), **MIDI output** (a pad’s note-on and note-off at the host), and **Live confirmed** (a successful Remote Script command reply or an observation you logged in Live). Knob rotation and touch have separate checks. For MIDI, record a note in Live and use **Log an observation in Live…** on that pad to document receipt. The app keeps dated, page-specific Live checks in `~/Library/Application Support/MK3Live/verified-live.json`. [Native Instruments’ MK3 panel layout](https://docs.native-instruments.com/online-guides/maschine-accessibility/en/maschine-hardware-layout.html)

With **MK3 input** on, open **Window › Diagnostics** (⌥⌘D) and choose **Start Capture**. Tap a pad a known number of times, releasing fully each time, then choose **Stop Capture**. The app saves a new TSV in `~/Library/Application Support/MK3Live/Captures/`. It also saves when the buffer fills or you quit during a capture.

Run the analyzer with no filename to read the newest capture. You can also pass the path to an older TSV.

```sh
python3 scripts/analyze-pad-trace.py
python3 scripts/analyze-pad-trace.py --press 300 --release 160
```

Compare each pad’s replayed presses and releases with your strike count. The first run uses the default press and release thresholds of 120 and 75. This pressure-only replay omits hardware flags and the host’s bounce and crosstalk filters. **Trial P/R** gives per-pad starting values from completed strikes. **Fast** counts short release-to-press gaps. The neighbor table includes weak signals below the press threshold and shows how many could cross it. Use `--help` to adjust the timing windows, neighbor pressure floor and peak ratio.

## Troubleshooting

- **Silence in headphones:** With Maschine MK3 selected as Live’s audio output device, enable stereo **3/4** in **Settings › Audio › Output Config**. On the Main track choose **Main Out › 3/4** for instruments and clips, and **Cue Out › 3/4** for preview audio and the metronome. [NI headphone output assignments](https://support.native-instruments.com/support/solutions/articles/69000879976-using-a-native-instruments-audio-interface-as-system-audio-output)

- **Displays say "In use by…"**: Native Instruments' background agents own the screens. Quit them and turn **Displays** on again:
  ```sh
  pkill -f NIHostIntegrationAgent; pkill -f NIHardwareAgent
  ```
- **Something else went wrong**: choose **File › Export Diagnostics…** (⇧⌘E) and keep the file with your report.

## Update, roll back or remove

```sh
python3 scripts/install.py rollback --library "$HOME/Music/Ableton/User Library"
python3 scripts/install.py remove --library "$HOME/Music/Ableton/User Library"
```

The installer keeps one rollback after each successful action. Deselect MK3Live in Live before removing it.

## Development

```sh
swift test
swift test --package-path vendor/MK3Kit
python3 -B -m unittest discover -s Tests -p 'test_*.py'
```

- `python3 scripts/build-fixtures.py` builds test Live Sets from the Core Library.
- To bundle a local Pigments template, run `python3 scripts/build-fixtures.py --pigments-set "/path/to/set.als"` with a Set containing a Pigments VST3 patch. The output directory must be new. Use `--output` to choose another directory if needed. Copy the generated `MK3 Pigments.adg` to `.local/MK3PigmentsTemplate.adg` before building the app. The build checks this file first, then falls back to `dist/MK3 Studio Bench Project/MK3 Pigments.adg`.
- Set `MK3_LIVE_VERBOSE=1` in Ableton Live’s environment before launching Live to enable recurring Pigments and timer logs.
- Set `MK3_SIGN_IDENTITY` to sign builds with your own identity.
- Window › Diagnostics (⌥⌘D) has display timing and input capture tools. To check partial USB writes, select **Both** and use **Send Frame** twice with **Use region writes** off, then repeat with it on. Compare both moving markers with their desktop previews, including the cleared pixels behind each marker. The left marker sits lower than the right. Toggling the option sends a full frame first. Region writes are enabled at launch.
- See [hardware verification](docs/HARDWARE-VERIFICATION.md) for measurements and open checks, [sound editors](docs/SOUND-EDITORS.md) for parameter mapping and patch storage, and the [MK3Kit audit](docs/MK3KIT-AUDIT.md) for the vendored revision and local fixes.

## Repeatable performance checks

Run `python3 -B scripts/benchmark.py --save dist/software.json` to exercise the Swift release build, loopback bridge and simulated Live Sets. Add `--compare dist/software.json --save dist/candidate.json` on a later run. Use `--python-only` to isolate Live script changes. See [benchmarking](docs/BENCHMARKS.md) for the real Live fixture, physical MK3 checks and how to interpret the timings.
