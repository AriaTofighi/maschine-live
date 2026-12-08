# Plan: building Pigments sounds from the MK3

Today the MK3 can browse 1,821 Pigments NKS presets, audition them, load them as `.adg` Racks and turn 61 fixed parameters (the NKS set in `scripts/export-pigments-racks.py` and `live/MK3Live/banks.py`). This plan extends that to building a sound from a starting point: every engine, filter, modulator and effect section, engine/filter/FX type changes, wavetable and sample choice, the modulation matrix, and saving the result. Pads keep playing the sound the whole time.

*Revised 2026-12-07 after two reviews. First review: device identity and a saved copy of each device's state, a rebuild that keeps the device's position in the chain, controls that leave device navigation alone, value text and step counts read from Live, and drawings moved to Phase 5. Second review, from earlier Pigments bug fixes (`c2bbcd9`, `d932801`, `418d0ee`, `7be2fa1`, `bdab01f`):*
- *IDs are hashes of the state, kept in the Rack's chain name.*
- *Rebuilds go through the existing deferred load pipeline and handle LOCK.*
- *Stale Live objects are cleared after every Apply.*
- *One `.adg` writer replaces the cached 61-parameter exports.*
- *The browser indexes saved `.adg` files.*

## Status (2026-12-08)

**Software for Phases 1–5 is implemented. Phase 0's spikes that need Live (A, C's load step, D, E) and every hardware check are still open.** Nothing has been tested in Live or on the MK3 yet.

| Piece | Where | Tests |
| --- | --- | --- |
| Catalog of all 2,301 parameters, generated from Pigments' own resource files | `scripts/build-pigments-catalog.py`, `mac/PigmentsKit/Resources/catalog.json`, [notes](PIGMENTS-CATALOG-NOTES.md) | `Tests/test_pigments_catalog.py` |
| State reader/writer: byte-identical round trip over all 1,819 factory presets; structure; window compiler; `.adg` writer; IDs; state store; `pigments-tool` | `mac/PigmentsKit`, `mac/MK3LiveHost/PigmentsCLI.swift` | `Tests/PigmentsKitTests` |
| Remote Script protocol: `pigments`, `pigmentsRead`, `pigmentsRebuild`; bank, read, set, rebuild with load → move → delete | `live/MK3Live/pigments.py`, `browser.py` | `Tests/test_pigments_protocol.py` |
| Library: compiled loads into two scratch slots, User patches with sidecars, Init states, wavetables, Regenerate menu, packaging | `PigmentsLibrary.swift`, `PigmentsPatches.swift`, `build-app.sh` | `PigmentsLibraryTests` |
| Editor: sections, pages, structure menu, Apply, Make editable, mod assign, snapshots, Save, faces | `PigmentsEditor.swift`, `PanelKit/PigmentsEditorView.swift`, `PageControls.swift`, `main.swift` | `PigmentsEditorTests` |

**Assumptions to confirm first in Live:**
- Archive values equal the normalised values Live reports for Pigments parameters. Apply, Save and snapshots depend on this.
- Mod amounts are bipolar, with 0.5 meaning no modulation. Factory amounts cluster around 0.6–0.7, which fits.
- Live loads a single-archive `ProcessorState` and honours byte-level edits to types and routes.
- Live keeps the chain-name ID, and `Song.move_device` restores the device's position.
- Init states are `Default` (1.90) and `Granular Pad` (2.0) re-stamped as saved by 7.0.1, with every type re-encoded into the 7.0 scales (`PigmentsArchive.restamped`), so any engine, filter or FX type can be set on them. Keys those presets lack stay missing; Pigments is assumed to default them as it does for old presets. They haven't been listened to.
- The Sample picker writes slot 1 (`Engine<n>_GranularAudioSampleObject1`, and the legacy `AudioSampleObject` when it holds a sample). The object layout matches all 3,588 sample objects in the factory presets byte for byte; that Pigments 7 reads slot 1 for a plain Sample engine is inferred from the presets saved by 5.x+.

**Review fixes (2026-12-08, second review):** Live replacing the instrument in place no longer fails a rebuild or browser load; browser loads name the Rack after the preset; D8 always reaches the Structure menu (Apply / Add to window are its first rows) and SHIFT + D8 clears a pending Add to window; Init templates are a browsable `Init` bank; Save asks for a name, tags types and warns about staged edits; the host exposes the CLI commands through `MK3LiveHost --pigments-tool`.

## What Pigments actually exposes (measured 2026-12-07)

Measured against Pigments 7.0.1.6772 (AU `aumu/Kat1/Artu`) with a throwaway dump tool that instantiates the AU and reads its parameter tree, then by reading the state archive inside a factory NKSF and in `MK3 Pigments.adg`.

| Finding | Consequence |
| --- | --- |
| **2,301 automatable parameters.** 1,596 are FX (9 slots × 177, one block per effect type per slot). 705 cover engines, filters, envelopes, LFOs, Functions, Random, Combinate, Utility, arp/seq timing, globals. AU and VST3 use the same IDs. | Every continuous knob in the Pigments window is reachable, including Wavetable Position, Unison, Phase Mod, Wavefolding, all three envelopes and LFOs, and Sample/Harmonic/Modal engine internals. |
| Each engine slot carries the parameters of **every** engine type (`Wavetable 1 …`, `Analog 1 …`, `Sample 1 …`, `Harmonic 1 …`, `Modal 1 …`). The same holds for filter modes and FX slots. | The useful set for one preset is about 150–200 parameters, not 2,301. Which ones depends on the preset's structure. |
| **Not exposed as parameters:** engine type, filter type, FX type per slot, wavetable/sample file, mod-matrix routes and amounts, arp/seq steps. | These are "structural" edits. They can only change through the plugin state. |
| The AU reports every parameter as 0–1, with no value strings and no step counts. Its units are only Generic (2,064) or Boolean (237). | Value text and step counts have to come from Live's VST3 host (`str_for_value`, `is_quantized`, `value_items`), not from the catalog. |
| The 29 Arturia controller parameters (Save 2305, Select/Next/Previous Preset, Undo/Redo, HardwareDisplayControl1–8) have flags `0x41200000`: **readable, not writable**. Pitch Bend, Hold, the `VST3_Ctrl*` parameters and 13 `OutGainReduction` meters are also not for editing. | Neither Live nor the MK3 can make Pigments save, reload or capture its own state. The host only knows the state of devices it wrote itself. |
| The state (the `ProcessorState` blob) is a Boost text archive. It holds ~3,150 length-prefixed key/values (`18 Filter1_ModuleType 1`, `16 Engine1_ModuleType 0.25`, `Engine1_WavetablePresetName …`, and routes as `Modulations_<Dest>_<Source>_Amount`, `_SideChain`, `_SideChainAmount`). Mixed in are raw binary blobs with NUL bytes and IEEE-754 floats (Function curves, `MicroTuning`) and a trailing XML MIDI-assignment block. Keys appear twice only because an NKSF stores the state twice (processor and controller copy, identical in all 1,819 factory presets); the archive itself is one sorted float map (1,200–3,200 keys) plus one sorted blob map (54–307), each with a count in front and no other length headers. Type values (engine, filter, FX) are `index / (items − 1)` over the item list of the Pigments version that saved the preset, so a 2.x preset and a 7.0 preset spell the same type differently. | Structural edits are feasible by rewriting the archive and reloading it through the existing `.adg` path. The parser must work on raw bytes, keep the order, and update the collection count when it adds or removes a route. Type edits must be written in the archive's own scale (`PigmentsKit` does this; a type newer than the preset's version cannot be set). |
| Duplicate display names: `Coarse`/`Fine` ×2 (engine 1/2), `Unsync Rate`/`Sync Rate` ×3–4 (Random 1–3, arp). Pigments also renames `Macro 1–4` per preset (`Timbre`, `Time`, `FX` …) on `device.parameters[1…4]`. | Map by parameter ID and slot index, never by display name. |
| Live ignores `Default.appc` when it loads an `.adg`. It uses the Rack's `Vst3Preset/ParameterSettings` with `StoredAllParameters="true"` instead (found in `d932801`). | The window has to be written into every `.adg`. `Default.appc` only covers a Pigments inserted from Live's Plug-Ins browser. |

**Live constraint to confirm first:** Live shows at most 128 configured parameters per plug-in, and the Remote Script can only see configured parameters. If that cap holds, the MK3 shows a **window** of up to 128 parameters chosen from the device's structure. The window is recompiled whenever the structure changes, and anything left out is shown as such (see [Hidden parameters](#hidden-parameters)).

## Architecture

```mermaid
flowchart LR
    C[Catalog JSON<br/>ID · archive key · section · sub-page] --> P
    ST[(State store<br/>ID → archive)] --> S
    A[NKSF preset or Init template] --> S[Structure reader<br/>engine/filter/FX types, mod routes]
    S --> P[Window compiler<br/>≤128 params + section layout]
    P --> G[.adg writer<br/>ProcessorState + ParameterSettings + Rack name with ID]
    G -->|load + move_device| L[Live: Pigments in MK3 Rack]
    G --> ST
    P -->|parameter indices only| RS[Remote Script]
    RS <-->|values, str_for_value, steps| H[Host: Pigments editor]
    H -->|staged structural edits| E[Archive editor] --> G
```

1. **Catalog** (`mac/PigmentsKit/Catalog.json`, generated and checked in per Pigments version). For each parameter it holds the ID, archive key, section and sub-page, plus whether it can be edited at all. The generator runs against the AU, because the IDs match and the AU can return its full state in-process. It sets each writable parameter, reads back `fullState`, unwraps the plist, and diffs the archive to find the parameter's key. It skips the read-only controller parameters, the gain-reduction meters and the MIDI control parameters. Display names, value text and step counts aren't stored. The Remote Script reads them from Live for the parameters currently in the window.
2. **Archive reader/writer** (Swift, new `PigmentsKit` module beside `PanelKit`). It works on raw `Data`, keeps the order and every byte it doesn't understand, updates the collection count, and writes byte-identical output when nothing changed.
3. **Device identity and state store.**
   - **The ID is a hash of the state:** the first 12 hex digits of the archive's SHA-256. The archive is saved to `~/Library/Application Support/MK3Live/Pigments/<id>.state`. Every rebuild produces a new ID and leaves older files in place.
   - **Where the ID lives:** the `.adg` writer puts it in the name of the Rack chain that holds Pigments, e.g. `Pigments · 3fa2c19e0b4d`. It doesn't go in the Rack's name, because Live names a loaded Rack after its `.adg` file, and rebuilds reuse two scratch files. The Rack is renamed to the preset name after loading, if Spike D shows the Remote Script can do that. The Remote Script reports the chain name, and the host finds the state by ID.
   - **Factory presets are covered too:** a preset's ID is the hash of its NKSF archive, so the host can rebuild the state from its NKS index even if the state file is gone. That includes the Racks the regenerated export writes for Live's own browser.
   - **What this survives:**
     - reopening the set
     - renaming the track
     - several Pigments in one set
     - duplicating a track (the copy has the same state, so the same ID)
     - undoing a rebuild (Live restores the old device and its old chain name)

   It replaces `pigmentsMacros[trackName]` in `main.swift`, which breaks on renamed and duplicate tracks. Edits made in Pigments' own window, including browsing presets there, can't be detected. The editor says "Edits made in Pigments' window aren't kept by Apply" before every Apply.
4. **Window compiler.** From the structure it chooses up to 128 parameters in priority order:
   1. macros and globals
   2. the active engines' type-specific sets
   3. Utility, if it's on
   4. filters, for their active modes
   5. the amp envelope
   6. modulators that are actually routed
   7. non-bypassed FX slots, for their active type

   It emits the `ParameterSettings` for the `.adg` and a layout (sections → sub-pages → 8 slot indices) that stays in the host. It replaces the hand-maintained `PIGMENTS_BANKS`, `PIGMENTS_ALIASES` and `PIGMENTS_NKS_SLOT_INDEX`.
5. **Host owns the layout; the Remote Script gets indices.** `connection.py` closes the session on any line over 8,192 bytes. So the host sends only the eight parameter indices for the current sub-page, and once per device a list of up to 128 indices for bulk reads. Labels, sections and sub-pages never cross the bridge. The ID picks the layout. As a sanity check, the host also compares the parameter count and the names of slots 5 and up with that layout. It skips Macros 1–4, because Pigments renames them per preset. A mismatch falls back to the default layout instead of driving the wrong parameters. A Pigments without an ID also gets the default layout, mapped onto whatever parameters Live exposes for it: the `Default.appc` set, or an old export's 61.
6. **Rebuild = structural commit.** Staged edits, plus the current values of every windowed parameter (bulk-read in one request of up to 128 values), are written into the archive. The archive is saved under its new ID and written to one of two scratch `.adg` paths in the User Library, alternating so Live has already indexed both.
   - **The load uses the existing deferred pipeline in `browser.py`.** It leaves Hot-Swap first, because `hotswap_target` is read-only, and focuses the target track's device chain. It waits `LOAD_SETTLE_SECONDS` (80 ms), loads, and runs the `_misdirected_track` check. A rebuild that lands on the wrong track is undone and reported. It never retries silently.
   - **Order of steps:**
     1. load the new `.adg`
     2. find the new device
     3. move it back to the old device's track position with `Song.move_device`
     4. delete the old device

     All four are one undo step. This replaces delete-then-`load_item`, which can put the new device after the track's effects and picks the first Pigments it finds. The rebuild targets the device by ID, so it can't pick the wrong one when a track has two.
   - **One rebuild at a time.** Apply is ignored while a rebuild is running, and the footer reads "Applying…". The host's load token, which `main.swift` already uses for browser loads, cancels the rebuild if the track changes underneath it.
   - **LOCK.** If the editor is locked to a Pigments on a track that isn't selected, the rebuild finds that device's track (`_owner_track`) and selects it only for the load. It then restores the user's selection and points `pages.locked_device` at the new Rack.
   - **Stale Live objects.** Every Apply destroys the old Pigments' Live objects, the same kind of stale reference that crashed in `c2bbcd9`. After the swap the Remote Script resets `pages.locked_device`, `pages.rack_stack`, `pages.gestures`, `pages.last_param` and `sound.bank_cache` before re-reading anything. `listeners.py` also has to watch the `parameters` of the inner Pigments (`find_pigments_in_rack`), not only the outer Rack it watches today.
   - A Pigments nested in the user's own Rack isn't rebuilt in v1; the editor says so.
7. **One `.adg` writer.** `PigmentsKit` writes every Pigments `.adg`: browser loads, rebuilds, Make editable, saves, and exports. It starts from the **unmodified** `MK3 Pigments.adg` template and writes:
   - `ProcessorState` / `ControllerState`
   - the compiled `ParameterSettings`, keeping `StoredAllParameters="true"` and `MacroControlIndex="-1"`
   - unity-gain chain Mixer Volume and hidden Rack Macros (today in `build_template_xml`)
   - the chain name carrying the ID

   This replaces the build-time step in `build-app.sh` that bakes the 61-parameter list into `MK3PigmentsTemplate.adg`. `PigmentsLibrary.writeADG` and `scripts/export-pigments-racks.py` become thin callers of a `PigmentsKit` command-line tool, so there's a single writer.
   - **No more cache for browser loads.** `ensureExportedADG` returns any existing `MK3Live Pigments/<Type>/<Name>.adg`, so anyone who already loaded presets would keep getting 61-parameter Racks with no ID. Loading from the MK3 Pigments browser now always writes a freshly compiled `.adg` to a scratch path, the same way a rebuild does.
   - **`MK3Live Pigments/User`** holds only patches you save.
   - **Old exports.** The existing `MK3Live Pigments/<Type>` exports can be regenerated in one go with a **Regenerate exported Racks** menu command. Until then they have no ID. Make editable matches them to their NKS preset by the Rack name, which Live takes from the file name.

### Which devices can be edited how

| Device | Parameter editing | Structural edits, mod rings |
| --- | --- | --- |
| Has an ID with known state: built or loaded by the MK3, or a regenerated export | Full compiled window | Yes |
| No ID: inserted from Live's Plug-Ins browser, an old 61-parameter export, or an older set | `Default.appc` window, or the `.adg`'s own 61 parameters | **Make editable** rebuilds it from the matching NKS preset by Rack name, or from Init, plus its current windowed values. The display says which, and that anything set only in Pigments' window will be lost. |

## The MK3 surface

The Device page switches to a **Pigments editor** layout whenever the focused device is Pigments. Device and Rack navigation stay exactly as they are today.

| Control | Pigments editor |
| --- | --- |
| 4-D encoder | **Unchanged:** device selection, push to enter/exit a Rack. It only drives the structure menu while that menu is open. |
| ◀ ▶ | Next/previous **section**: Engine 1 · Engine 2 · Utility · Filter 1 · Filter 2 · Routing & Amp · Env Amp · Env 2 · Env 3 · LFO 1–3 · Function 1–3 · Random 1–3 · Combinate 1–3 · FX A1–A3 · B1–B3 · Aux 1–3 · Arp/Seq · Macros & Global. This is Maschine's own convention for plug-in pages. |
| SHIFT + ◀ ▶ | Jump **group**: Synth · Modulators · FX · Global |
| D1–D7 | **Sub-pages** of the section, e.g. Wavetable: Main · Unison · Freq/Ring Mod · Phase Mod · Phase Transform · Wavefolding. No section has more than seven. |
| D8 | **Structure** when nothing is staged: opens the section's menu (engine type, wavetable, sample, filter type, FX type, bypass), driven by the 4-D encoder. **Apply** when edits are staged, with the footer reading "2 changes · D8 Apply · SHIFT+D8 Discard". |
| Knobs 1–8 | Parameters. SHIFT = fine. Discrete parameters step one value per detent, using `is_quantized` / `value_items` from Live. Touching a knob makes it the **target**, shows the value large and lists the sources modulating it. |
| ERASE + touch knob | Reset to the value at load or last rebuild (host snapshot). |
| Hold SAMPLING (currently unbound) | **Mod assign for the target knob.** While SAMPLING is held, the pads become mod sources in Pigments' colours and play no notes: keyboard sources pink, envelopes orange, LFOs yellow, Functions green, Random purple, Combinate red, macros cyan. SHIFT gives the second page of sources. Tap a pad to add a route, and turn the target knob to set its staged amount. ERASE + pad removes a route. |
| Pads, otherwise | Keep playing the sound using the last Keys/Chords layout and scale. In Drum pad mode, SELECT + pad keeps meaning `drum.select`. |
| VARIATION / MACRO | When the focused device is an MK3-built Pigments: VARIATION randomizes the current section within musical ranges (parameters only, no rebuild). MACRO / SHIFT + MACRO recall/store host-side **snapshots** of the window, and knob 8 on the snapshot overlay blends A→B (`a + (b − a)·t`). For any other device they keep `rack.variation` / `rack.randomize`. |
| Sound Knobs on Keys/Chords/Drum | Show the Macros & Global section's first sub-page of the compiled window. Without one, they show today's Main bank. |

`ButtonGuide.swift` and the SHIFT help overlay get a Pigments-editor entry for every change above.

### Hidden parameters

If the cap holds, some parameters the preset uses won't fit in the window. Every section and sub-page is built from the full catalog, not from the window. A parameter left out shows as a dimmed tile reading "Not in window". Touching it puts "D8 adds it · rebuild" in the footer, and the compiler then raises that section's priority and drops the least important routed modulator or FX slot. A section with hidden parameters shows a count in its header ("Sample 1 · 6 hidden").

## Phases

| Phase | Deliverable | Depends on | Days |
| --- | --- | --- | --- |
| 0 | Spikes and decision gates (below) | — | 4–5 |
| 1 | Catalog generator, `PigmentsKit` raw-byte archive reader/writer, structure reader, window compiler, device IDs and state store, the single `.adg` writer and its command-line tool (retiring the build-time template step and the export cache), index-only banks in the Remote Script, rebuild through the deferred load pipeline with `move_device`, LOCK and stale-object cleanup | 0 | 9–11 |
| 2 | Pigments editor on the MK3 for every windowed parameter: sections, sub-pages, discrete stepping from Live, reset, hidden-parameter tiles, Pigments-aware MACRO/VARIATION and Sound Knobs, plain parameter pages (no drawings) | 1 | 5–7 |
| 3 | Structural edits: engine/filter/FX type, wavetable and sample pickers, mod matrix view/add/remove/amount, staged Apply/Discard, Make editable | 1, gates C–F | 8–12 |
| 4 | Start and finish: Init templates per engine type, and **Save**, which writes an `.adg` to `MK3Live Pigments/User` named in the host window. Both show in the Pigments browser as a second source merged into `allPresets`. Their metadata (name, types, characters, macro names, the ID) lives in a sidecar JSON next to each `.adg`, since an `.adg` has no NKSF metadata or `.ogg` preview. The index cache is checked by file modification dates, not just the file count `loadOrScan` uses today. | 3 | 4–6 |
| 5 | Drawings and polish: filter response, ADSR, LFO shape, wavetable position, FX chain, mod rings; section randomize; snapshot blend; arp/seq on/off and rate | 2, enum meanings from Phase 3 | 6–8 |

**Total 36–49 days.** Phase 2 is still useful on its own: it alone takes the MK3 from 61 knobs to every continuous control of the loaded preset's structure.

### Phase 0 spikes and gates

- **A · Window size, names and steps in Live.** Write 200 entries two ways and count `device.parameters` in Live 12.4.5 for each: a `Default.appc` (Pigments inserted from the Plug-Ins browser), and the `ParameterSettings` of an `.adg` (the path the MK3 actually uses). The cap or truncation may differ between them. Check:
  - whether the appc `name` field renames duplicates ("Rand 1 Rate")
  - that Pigments' choice parameters (LFO waveform, unison mode, filter sub-mode) report `is_quantized` with usable `value_items` and `str_for_value`

  *Gate:* if the cap exceeds ~400, drop the window compiler and configure everything relevant once. If choice parameters aren't stepped in Live, measure step counts by probing `str_for_value` and store them in the catalog.
- **B · ID ↔ archive key map.** Run the AU set/diff loop over the writable IDs. Confirm that normalised parameter values equal archive values, and that the AU's plist-wrapped state contains the same archive as VST3 `ProcessorState`. *Gate:* below ~95% automatic coverage, hand-map the remainder per section.
- **C · Archive round-trip.** Run parse → write unchanged over all 1,821 factory presets and require byte-identical output, binary blobs included. Then load three edits in Live: `Engine1_ModuleType`, `Filter1_ModuleType`, and one added `Modulations_…_Amount` with the collection count updated. Find out why keys appear twice and which copy Pigments reads. *Gate:* if writes don't load reliably, Phase 3 narrows to "start from an Init template of the chosen engine type".
- **D · Device identity.**
  - Confirm that loading an `.adg` names the Rack after the file, and that the chain name written in the `.adg` is kept.
  - Confirm the chain-name ID survives saving and reopening the set, track duplication, undo of a rebuild, and freezing/flattening.
  - Check that the Remote Script can read the chain name with nested Racks, and whether it can set the Rack's `name` to the preset name.

  *Gate:* if Live rewrites chain names on load, write each rebuild to a unique file named after the ID instead of reusing scratch files. Accept Live's indexing delay (up to 3.2 s in today's poll) and clean old files up.
- **E · Rebuild mechanics.** Measure:
  - the audio gap
  - undo as one step
  - whether automation and clip envelopes on the old device survive (*gate:* if they don't, check `automation_state` across the window and ask before Apply)
  - whether Live reloads the new contents of an already-indexed scratch path or serves a cached copy (*gate:* if cached, fall back to unique filenames and clean old ones up)
  - whether `Song.move_device` restores the position when effects follow Pigments on the track
  - Apply with Hot-Swap active in Live, Apply on a LOCKed Pigments while another track is selected, two quick Apply presses, and changing the track mid-rebuild. Each must land on the right device or stop with a message.

- **F · Wavetables and samples.** Find where Pigments keeps factory and user wavetables and samples. Find the exact strings `Engine1_WavetablePresetName` and the `Engine1_*AudioSampleObject` / `GranularAudioSampleObject1–6` entries expect, and how a sample's path is embedded. *Gate:* without a reliable path format, Phase 3 limits the sample picker to samples already used by factory presets.

## Testing

- **Swift:**
  - Archive round-trip over every factory preset. CI uses a small checked-in sample that includes binary blobs.
  - Window compiler: at most 128 parameters, deterministic order, every routed destination and active module included, layout and `ParameterSettings` in agreement.
  - State store lookups by ID, and hash IDs that match between an NKSF and the `.adg` written from it.
  - The `.adg` writer: compiled `ParameterSettings`, `StoredAllParameters`, `MacroControlIndex = -1`, unity gain, hidden macros and the chain-name ID in every output. No code path returns a cached 61-parameter export.
  - The Pigments browser merging `User` `.adg` files from sidecar JSON, and rescanning when a file changes without the count changing.
  - Display snapshot tests in the existing PanelFace style.
- **Python:** add fake Pigments devices to `Tests/virtual_live.py` and cover:
  - index-only banks, with every bridge line under 8,192 bytes
  - bulk value reads of up to 128 parameters
  - duplicate names, and discrete stepping from `value_items`
  - the rebuild keeping chain position with effects after Pigments
  - two Pigments on one track, targeted by ID
  - undo of a rebuild restoring the old ID
  - after a swap: no stale `locked_device`, `rack_stack`, `gestures`, `last_param` or `bank_cache`, and listeners on the inner Pigments' parameters
  - Apply during Hot-Swap, on a LOCKed device on another track, twice in a row, and with a misdirected load
  - the layout check accepting renamed Macros 1–4 and rejecting a shifted parameter list
- **Bench in Live:** for each engine type:
  1. Load an Init template.
  2. Using only the MK3, choose the engine type, a wavetable or sample and a filter type, add two routes and one FX.
  3. Save, close the set and reopen it.
  4. Make one more structural edit.
  5. Compare the reloaded `.adg` by ear and by parameter dump.

  Record results in `docs/IMPLEMENTATION-PLAN.md`.

## Risks

- **Undocumented state format.** Arturia can change keys in any update. Pin the catalog to the Pigments version and disable structural edits, but not parameter editing, when the installed version has no catalog.
- **Pigments' own window is invisible to the host.** Edits made there, or presets browsed there, aren't seen by the state store, and Apply drops them. The editor warns before every Apply. Make editable warns before converting a device it didn't build.
- **Rebuild replaces the device.** Gate E decides how much is lost. The UI always shows what Apply costs before it runs. The load reuses the path that already had to handle Hot-Swap, misdirected loads and stale objects (`7be2fa1`, `bdab01f`, `c2bbcd9`). Any new code that touches the device during a rebuild has to go through that path too.
- **Leftover 61-parameter Racks.** The User Library may already hold exported Racks without IDs, and today's cache would keep serving them. Phase 1 removes that cache. The regenerate command and Make editable cover what's already on disk.
- **Still GUI-only:** drawing Function curves, sample start/loop handles, importing wavetables and editing arp/seq steps. Each is reachable through the archive, but continuous editing that needs a rebuild per change isn't usable. Leave them out of v1.
