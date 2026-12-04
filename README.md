# Maschine Live

Play and control Ableton Live 12 from a full-size Maschine MK3.

- **MK3Live.app** reads the pads, knobs and buttons, sends notes to Live and drives both MK3 displays.
- **MK3Live Remote Script** runs inside Live and handles transport, mixer, devices, clips and the browser.

Requires macOS 14 or later, Xcode, Python 3 and Ableton Live 12.

## Install

```sh
./scripts/build-app.sh
python3 scripts/install.py install --library "$HOME/Music/Ableton/User Library"
```

This installs the app to `~/Applications` and the Remote Script to your User Library. Use your own User Library path if it is somewhere else, then restart Live.

## Set up Live

1. In **Settings › Link, Tempo & MIDI**, choose **MK3Live** as a Control Surface. Set its Input and Output to **None**.
2. Under MIDI Ports, turn on **Track** for **MK3 Performance**.
3. Make a MIDI track with a Drum Rack. Set its input to **MK3 Performance**, set Monitor to **Auto** and arm it.

If notes play twice, turn off **Track** for the Maschine's own MIDI port.

## Play

1. Open **MK3Live**. The **Live** light turns green once Live is connected.
2. Turn on **MK3 input**. The first time, macOS asks for Input Monitoring. Allow it, then reopen the app.
3. Turn on **Displays** to show Live on the MK3 screens.

Pads play at a fixed velocity of 100. Choose another velocity mode in the **Pads** section.

## Pages

Switch pages with the buttons on the MK3 or the page bar at the top of the window (⌘1–⌘7).

| Page | MK3 button | What it does |
| --- | --- | --- |
| Drum | PAD MODE | Pads play the armed Drum Rack. Arrows change bank. REC records into the scene shown on the display. TAP sets tempo. SHIFT + pad 1 / 2 undo and redo. |
| Mixer | MIXER | Top buttons select a track or toggle Mute, Solo or Arm. Knobs adjust. The 4-way knob changes layer and send. Push it for returns. |
| Device | PLUG-IN | Knobs edit the selected device. Hold SHIFT for fine moves. The 4-way knob picks a device. |
| Session | SCENE | Pads launch a 4 × 4 block of clips. Top buttons launch scenes and stop tracks. Hold REC and press an empty slot to record. |
| Keys | KEYBOARD | Pads play notes. Arrows change octave. The 4-way knob changes root and scale. |
| Step | STEP | Pads add or select steps in the selected MIDI clip. Knobs 1–3 set velocity, length and probability. SELECT + pad sets pitch. ERASE + pad deletes. |
| Browser | BROWSER | Browse Places and your User Library with the 4-way knob. Button 8 loads the selection. Button 7 stops the preview. |

## Shortcuts

Group buttons can run your own shortcuts. Edit `~/Library/Application Support/MK3Live/mappings.json`, then choose **Reload** in the Controller window (⌘K).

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

The app works without the hardware. Open **Window › On-Screen Controller** (⌘K) for virtual pads, knobs and buttons. **Test Pad** plays the bottom-left pad.

## Troubleshooting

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

Deselect MK3Live in Live before removing it.

## Development

```sh
swift test
swift test --package-path vendor/MK3Kit
python3 -B -m unittest discover -s Tests -p 'test_*.py'
```

- `python3 scripts/build-fixtures.py` builds test Live Sets from the Core Library.
- Set `MK3_SIGN_IDENTITY` to sign builds with your own identity.
- Window › Diagnostics (⌥⌘D) has display timing and input capture tools. To check partial USB writes, select **Both** and use **Send Frame** twice with **Use region writes** off, then repeat with it on. Compare both moving markers with their desktop previews, including the cleared pixels behind each marker. The left marker sits lower than the right. Toggling the option sends a full frame first. Full-frame writes are the default at launch.
- See the [implementation plan](docs/IMPLEMENTATION-PLAN.md) and the [MK3Kit audit](docs/MK3KIT-AUDIT.md) for project history.
