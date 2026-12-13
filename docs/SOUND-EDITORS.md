# Sound editor internals

For playing and editing, see the [Pigments controls](../README.md#build-sounds-in-pigments) and [native synth controls](../README.md#build-sounds-in-lives-synths). This reference covers identity, parameter mapping and what survives a save or rebuild.

## Shared control path

The active [SoundEditor](../mac/MK3LiveHost/SoundEditor.swift) handles the Device page, knob gestures, snapshots, modulation, button lights and display data. [EditorSupport](../mac/MK3LiveHost/EditorSupport.swift) serializes bulk reads. Each chunk has a unique token and a four-second deadline. When testing a device switch, include a delayed reply from the previous device.

The [Remote Script](../live/MK3Live/editor_control.py) resolves the focused device, tracks separate Device and Sound banks and binds eight knobs by parameter index. Index zero is Device On. The layout hash covers the ordered parameter names. Preserve their order when updating a fixture. A repeated display name can refer to several different controls.

## Live instruments

- [Instrument metadata](../live/MK3Live/instruments.json) lists the supported classes. [SynthControl](../live/MK3Live/native_synths.py) assigns session-local device IDs. Track names and chain positions can collide. The host watches up to 48 indices and reads up to 128 parameters per chunk.
- [The layout generator](../scripts/build-native-layouts.py) uses the parameter tables in `Tests/NativeSynthKitTests/live-params.json`. Wavetable and Drift have custom layouts. Meld resolves section prefixes at runtime. Other devices start with Live’s banks. [The binder](../mac/NativeSynthKit/NativeBinder.swift) puts unplaced parameters on More pages. Run `python3 -B scripts/build-native-layouts.py --check` after changing the tables.
- [NativePatch](../mac/NativeSynthKit/NativePatch.swift) stores raw Live values by name, properties and matrix routes under `~/Library/Application Support/MK3Live/Native/`, grouped by device class. Loading a patch sends at most 64 parameter writes per chunk. Each chunk has its own Undo step. Save writes MK3 patches only. An equivalent mapping between Live parameter names and the XML fields in a Live `.adv` preset remains unverified.
- Wavetable uses a modulation matrix. Drift uses parameter-specific slots before the general matrix slots. During audition, Back should restore the original choice and cancel any delayed preview. [Regression tests](../Tests/HostTests/NativeSynthEditorTests.swift) cover rapid exits and backing out after returning the cursor to the original value.

## Pigments

### Catalog and parameter window

The [catalog notes](PIGMENTS-CATALOG-NOTES.md) document how to regenerate the catalog from Pigments 7.0.1.6772 and verify archive keys against 1,819 factory presets. The catalog has 2,301 parameters, including 2,240 writable entries. The original offline archive test reported byte-identical round trips for all 1,819 presets.

[PigmentsCatalog](../mac/PigmentsKit/PigmentsCatalog.swift) decodes the following fields in `mac/PigmentsKit/Resources/catalog.json`.

| Field | Meaning |
| --- | --- |
| `pigmentsVersion`, `sections` | Installed version and ordered section IDs, titles and groups |
| `params` | AU/VST3 ID, name, archive key, writable flag, section, subpage, order and priority. Optional `requires` restricts the entry to a slot and its active types. |
| `enums`, `enumVersions` | Current engine, filter, FX and Random choices and historical lists for decoding earlier archives |
| `modSources`, `modDestinations` | Route tokens and labels. Destination IDs may depend on the active FX type. |

[WindowCompiler](../mac/PigmentsKit/WindowCompiler.swift) selects up to 128 parameters for the Rack. Requested sections come first, followed by globals, active engines, utility, filters, routing, the amp envelope, modulation and effects. Live index 1 corresponds to the first entry in `ParameterSettings`. A hidden control stays in the layout so **Add to window** can prioritize its section on the next rebuild.

### Patch identity and replacement

[PigmentsID](../mac/PigmentsKit/PigmentsID.swift) takes the first 12 lowercase hex digits of the archive’s SHA-256. The Rack chain name includes this ID. Two copies of the same patch can share it. [The state store](../mac/PigmentsKit/PigmentsStateStore.swift) looks up `~/Library/Application Support/MK3Live/Pigments/<id>.state` or resolves a factory archive through the NKS index. Retain older state files for reopened Sets and Undo.

Knob edits use Live’s parameter window. Structural edits such as engine type, wavetable and routing are staged. Apply reads the current window, updates the archive and loads a replacement Rack through alternating scratch files. The replacement must preserve the intended track and position, including when Live replaces the instrument in place. **Apply can discard edits made in the plug-in window and automation on the old device.** Save with pending edits warns before saving the audible state. User Racks and their metadata live in the User Library under `Presets/Instruments/MK3Live Pigments/User`.

## Checks in Live

Use a disposable Set, unique patch names and a copy of any automated track. Record the exact device, versions, expected and observed values, and results in [hardware verification](HARDWARE-VERIFICATION.md). Offline tests alone cannot establish these behaviors.

- [ ] **Save target.** Open Save on Wavetable, switch to Drift before submitting the name and confirm the host cancels without saving or renaming either device. The [native editor regression test](../Tests/HostTests/NativeSynthEditorTests.swift) covers the delayed naming callback in simulation. Repeat in Live with the MK3.
- [ ] **Playing and navigation.** Add a bass without replacing a chord track. Check the destination in the synth launcher and compare the selected and armed tracks. Assign modulation and return the pads to notes. Store A and B, listen for four bars, then check the K8 label before blending. Verify that a turn cannot change an underlying parameter unexpectedly.
- [ ] **Native patches.** For each supported device, load Init, edit every section, test available structure properties, save, reopen and load on a fresh track. Compare raw values, mapped controls and Undo behavior. Check Wavetable source order and add/remove routes, Drift slot selection, Simpler’s Slice visibility and sample actions, and Meld’s generated groups.
- [ ] **Pigments values.** Compare normalized Live values with archive values, including stepped parameters and duplicate names. Compare exposed parameter counts in a default plug-in configuration and a Rack with more than 128 entries. Verify that modulation depth 0.5 is neutral.
- [ ] **Pigments structure.** For each Init engine, change the filter, add two routes and an FX, then save, reopen and edit again. Compare the sound and parameter dump. Check the Sample engine’s first slot and wavetable selection. Confirm the archive version selects the correct type encoding.
- [ ] **Replacement.** Try two successive Apply requests, a track change during load, Hot-Swap and a locked device on another track. Verify the scratch file refreshes, the chain ID survives duplication and reopening, and effects stay in order. Measure the audio gap and check automation, clip envelopes, Undo and stale parameter listeners.
