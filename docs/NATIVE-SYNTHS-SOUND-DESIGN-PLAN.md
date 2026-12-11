# Plan: building Live's own synths from the MK3

*Revised 2026-12-10 after review. The software is implemented (see [Status](#status-2026-12-10)); nothing has been tested in Live or on the MK3 yet.*

## Review decisions (2026-12-10)

From the review and from the Pigments history (`bdab01f` two-phase focus–settle–load, `c2bbcd9` stale-object tolerance, `7be2fa1` gesture invalidation, `930747b` navigation kept by place):

- **Bridge limits.** Host → Live lines are capped at 8,192 bytes (`connection.py`), Live → Host at 65,536 (`LiveBridge.swift`). Every host command carries parameter **indices**, never names; recalls and snapshot writes are chunked at 64 values a command. Reads are chunked at 128, so Operator (≈130) and the others need several. Names go Live → Host untruncated (no `MAX_NAME_CHARS`), once per layout hash.
- **Raw values.** `synth.read` returns Live's own `value` next to the normalised one. Patches, snapshots and Save keep raw values, so nothing is lost to rounding over wide ranges.
- **Live's own parameter tables.** Live ships every native device's parameter names (`_Generic/device_parameters`) and Ableton's banks (`ableton/v3/.../default_bank_definitions`) as Python 3.11 bytecode. `scripts/extract-live-device-params.py` reads them without Live running and checks them in as `mac/NativeSynthKit/Resources/live-params.json`. This answers most of Spike A: Drift's modulation slots, for example, are plain quantized parameters (`Mod Source 1–3`, `Mod Dest 1–3`, `LP Mod Src 1/2`, `Pitch Mod Src 1/2`, `Shape Mod Src`, `LFO Mod Src`), so Drift needs no LOM properties. Meld's list there is partial, so Meld's layout groups its parameters by name at run time (`A …`, `B …`).
- **Device identity.** A session-local instance id per synth (resolved with `same()`), not `(track, position)`, which collides for two chains of one Rack or two tracks with one name. Navigation is still kept per place, as `930747b` does for Pigments.
- **Racks.** A Rack is edited as its synth only with exactly one chain holding exactly one device, and only when none of the synth's parameters is mapped to a Rack Macro (`is_enabled` false). Otherwise the Rack keeps its macro banks. A synth focused inside a Rack is always edited; mapped parameters show as **Mapped**.
- **4-D push** opens the Structure menu where the section has one, as in the Pigments editor. SHIFT + push still drills into a Rack.
- **Loads.** `Places._fingerprint` now includes the device's `_live_ptr` and class, so replacing `Wavetable` with a fresh `Wavetable` (same name) is seen as a change. Load messages no longer name Pigments. An Init load reports back through a token (`synthLoad`), and a patch recall waits for it and is dropped if the track or token changed.
- **New synth menu** belongs to the host, not to the editor, so SHIFT + PLUG-IN works from any page and on empty MIDI tracks.
- **Writes.** Knob turns keep their gestures (`page.knob`). Bulk `synth.set` uses no gestures. Recall, randomize and patch loads are one undo step each. Snapshot blend writes without an undo group. During a blend only continuous parameters move; quantized parameters switch at the halfway point; structure properties and matrix routes change only on recall (MACRO), never while blending.
- **Wavetable picker.** Scrolling auditions the table; push keeps it; tilt left or D8 puts the original back. Each audition is a Live undo step, which can't be avoided from a script; the audition is debounced (150 ms) to keep that down.
- **Wavetable matrix.** `visible_modulation_target_names` only fires when a row is added or removed, so amounts are re-read on the 1 s reconcile tick and after every matrix command. Amounts are −1…1 in the LOM and are drawn as rings centred on 0.5.
- **Drift mod assign.** Touch a knob, tap a source pad. LP Freq uses LP Mod Src 1, then 2; pitch uses Pitch Mod Src 1, then 2; Osc 1 Shape uses Shape Mod Src; LFO Amt uses LFO Mod Src; anything else uses the first custom slot (Mod Source/Dest 1–3) that already routes to it, else the first free one. When all three are in use the footer says so. ERASE + pad sets that slot's source to its first item (off) and its amount to 0.
- **Simpler.** `sample` can be missing and changes identity on crop or load, so its properties (`warping`, `warp_mode`, `slicing_style`, `slicing_sensitivity`, `slicing_beat_division`) are read through `sample.*` and re-watched when it changes. The LOM can't swap a sample, so the menu shows the sample's name and sends you to the Browser to load another. Crop, Reverse and the warp actions are offered where Live has them.
- **Visibility.** No section is ever hidden, so an off oscillator can always be switched back on: each section's on switch is on its first page. Only mutually exclusive pages (Simpler's Slice page outside Slicing mode) are hidden. The host asks Live to publish the values of the few parameters these rules read (`watch` in `synth.bind`).
- **Labels.** Tiles use Live's row label, so Meld's renamed engine macros read correctly. Rows count as current only once Live confirms the bank title, never by comparing names.
- **Sound Knobs** use each layout's **Main** section (Ableton's own Main bank), not its first section.
- **Drawings** have their own native type: envelope, filter, LFO, Operator algorithm and level bars, with captions taken from Live's value text, not from Pigments' curves.
- **Scope.** Wavetable and Drift first, then Operator, Analog, Collision, Tension and Electric, then Meld, Simpler and Drum Sampler. **Sampler is dropped** (no zones or matrix in the LOM).
- **Save** writes MK3 patches now. The `.adv` route stays behind Spike D, which needs Live. **SHIFT + D8** stays unused.


Today a native instrument on the Device page shows Live's Push banks (`banks.py`, path 3 of `_resolve_banks`): a few curated pages of eight knobs, with no structure menu, no modulation assign, no snapshots and no save. This plan gives Live's native synths the same editor the Pigments work built (sections, sub-pages, a D8 structure menu, mod assign on SAMPLING, snapshots and blend, section randomize, drawings, Init and Save) while keeping the pads playing the whole time.

## How this differs from Pigments

Most of the Pigments design exists to work around a plug-in Live can't see into. The native synths don't have those problems, so most of that machinery isn't needed here.

| Pigments problem | Native synths | Consequence |
| --- | --- | --- |
| At most 128 configured parameters, chosen per preset (window compiler, "Not in window") | Every parameter is in `device.parameters` (Wavetable ≈ 95, Operator ≈ 200, Drift ≈ 65) | No window and no hidden tiles. A layout only arranges parameters; it never has to choose between them. |
| Engine/filter/FX type, wavetable, sample and mod routes only in the state blob, changed by rebuilding the device | Filter types, oscillator waves, Operator's algorithm and similar choices are plain quantized parameters. The rest are device properties in the LOM: Wavetable's `oscillator_1_wavetable_category` / `oscillator_1_wavetables` / `oscillator_1_effect_mode` / `filter_routing` / `mono_poly` / `poly_voices` / `unison_mode` / `unison_voice_count` and its modulation matrix (`add_parameter_to_modulation_matrix`, `get/set_modulation_value`, `visible_modulation_target_names`); Drift's `voice_mode_index`, `voice_count_index` and `mod_matrix_*_index/_list`; Meld's `selected_engine`, `mono_poly`, `poly_voices`, `unison_voices`; Simpler's `playback_mode`, `slicing_*`, `voices`, `retrigger` and its `sample` (markers, warp, `crop`, `reverse`, slices). Push 2's own device scripts in Live 12.4.5 use all of these. | **No rebuild, no staging and no Apply.** Structure edits take effect at once, appear in Live's undo history, and keep automation, position and everything else. The archive reader, state store, device IDs, `.adg` writer, scratch files, `move_device` swap and stale-object cleanup all stay Pigments-only. |
| AU reports 0–1 with no text or steps | `str_for_value`, `is_quantized`, `value_items` and real min/max for every parameter | Value text and stepping come straight from Live, as they already do for the Device page. |
| Duplicate display names, macros renamed per preset | `original_name` is stable per device class (Meld renames its engine macros, but `original_name` keeps them apart) | Layouts address parameters by `original_name`, resolved to indices when the device is bound. |
| Pigments can't save its own state | The LOM can't save a device preset either | **Save is the one hard part** (see [Save](#create-and-save)). |

## Devices in scope

Class names marked † need confirming by the Phase 0 dump.

| Tier | Device (class) | Structure (LOM properties, beyond quantized parameters) | Mod assign on SAMPLING |
| --- | --- | --- | --- |
| 1 | Wavetable (`InstrumentVector`) | Wavetable category and table per oscillator, oscillator effect mode, filter routing, mono/poly, voices, unison mode and voice count | Yes: Live's matrix. Sources are Amp Env, Env 2, Env 3, LFO 1, LFO 2, Velocity, Note, Pitch Bend, Pressure, Mod Wheel and Random. |
| 1 | Drift (`Drift`) | Voice mode, voice count, filter/pitch/shape/LFO mod source slots, the three custom matrix slots | Yes, by slots: the fixed slots for the knob's target, else the first free custom slot. |
| 1 | Meld (`InstrumentMeld`) | Selected engine A/B, mono/poly, voices, unison voices. Oscillator and filter types are parameters. | Only if Spike C finds its matrix in the LOM. Otherwise no, and the editor says so. |
| 1 | Operator (`Operator`), Analog (`UltraAnalog`) | None. Algorithm, waveforms, filter types and LFO targets are parameters. | No. Their modulation is fixed parameter pages, shown as sections. |
| 2 | Collision (`Collision`), Tension (`StringStudio`†), Electric (`LoungeLizard`†) | None | No |
| 3 | Simpler (`OriginalSimpler`) | Playback mode, slicing style, sensitivity and division, voices, retrigger, warp mode and on/off, crop, reverse, sample replacement | No (fixed routes as parameters) |
| 3 | Sampler (`MultiSampler`†), Drum Sampler (`DrumCell`) | Parameters only. Sampler's zones and matrix aren't in the LOM. | No |

Impulse, External Instrument and Max instruments are out of scope. A supported synth inside an Instrument Rack gets the editor when it's the focused device, or when the Rack has one chain holding one supported synth (the same rule as `find_pigments_in_rack`).

## Architecture

```mermaid
flowchart LR
    D[Phase 0 dump<br/>per device class] --> B[build-native-layouts.py<br/>+ Push 2 bank definitions]
    B --> L[Layouts JSON per class<br/>sections · sub-pages · structure · mod · drawings]
    L --> H[Host: NativeSynthEditor]
    RS[Remote Script: native_synths.py] <-->|indices, values, props, matrix| H
    H -->|Save| W[.adv writer or MK3 patch JSON]
    W -->|load via browser pipeline| RS
```

1. **Layouts (`mac/NativeSynthKit`, a new SwiftPM target beside `PigmentsKit`).** One JSON per device class, pinned to the Live version it was dumped from. Each has:
   - sections with group (Synth · Modulators · FX · Global), sub-pages (at most 7) and up to eight slots each, given as `original_name`
   - visibility rules, for example Osc 2 pages only while Osc 2 is on, Simpler's Slice pages only in Slicing mode, Meld engine pages by the engine's oscillator type
   - structure menu items per section, each a LOM property with its list property (for example `oscillator_1_wavetables`)
   - mod sources and colours, and which parameters are modulation targets
   - randomize ranges per parameter, for VARIATION
   - drawing bindings (which parameters feed the ADSR, filter or LFO drawing)

   `scripts/build-native-layouts.py` drafts each file from the Phase 0 dump and Live's own Push 2 / v3 bank definitions, which already group parameters the way Ableton does. The drafts are then edited by hand and checked in. A test checks that every name in a layout resolves in the dump, and that every editable parameter in the dump appears on some page, so nothing is unreachable.
2. **Remote Script (`live/MK3Live/native_synths.py`).** Publishes a `synth` state field for the focused device and for the pads' sound: `class`, track, position, parameter count, a layout hash of the `original_name` list (names themselves only when the host doesn't know the hash, chunked under the 8,192-byte line limit), current structure property values, their option lists on change, and a matrix summary. Commands:
   - `synth.bind`: up to eight indices per scope, like `pigments` banks
   - `synth.read`: bulk normalised values, at most 128 per request
   - `synth.set`: values by index, with gestures
   - `synth.prop`: set one structure property, validated against its list
   - `synth.matrix`: add a target, set or clear an amount (Wavetable), or set a slot's source, target and amount (Drift)
   - `synth.insert`: put a fresh device on the track (see [Create](#create-and-save))
   - `synth.recall`: apply a patch (values, properties, matrix) as one undo step

   The index-only `Bank`, bulk read/write and the stale-object-tolerant `same()` / `name_of()` helpers move from `pigments.py` into a shared `param_io.py` that both modules use. `listeners.py` watches the device's `parameters`, each structure property, and the matrix listener (`visible_modulation_target_names` on Wavetable).
3. **Host (`mac/MK3LiveHost/NativeSynthEditor.swift`).** Binds a layout to the device by `original_name`. If the layout hash is unknown or a name is missing (a different Live version), it falls back to the current Push banks with a footer note, rather than driving the wrong parameters.
4. **A shared editor surface.** `PigmentsEditorView` becomes `SynthEditorView` (with a typealias so tests keep compiling), and `PanelFace.pigmentsEditor` becomes `.synthEditor`. A small `SoundEditor` protocol covers what `PageControls` and `main.swift` call today on `pigmentsEditor` (`isActive`, `buttonLabels`, `view`, `knobTurned`, `knobTouched`, `stepSection`, `stepGroup`, `selectSubpage`, `d8`, menu moves, `padLight`, `softLights`, snapshots, randomize, save). `PigmentsEditor` conforms without changing its behaviour, and the host routes to whichever editor has a device. I'm deliberately **not** merging the two editors' logic: the Pigments one is built around staging and rebuilds, and it hasn't been tested in Live yet.

## The MK3 surface

The same controls as the Pigments editor, so moving between the two isn't confusing. The differences are in **bold**.

| Control | Native synth editor |
| --- | --- |
| 4-D encoder | Unchanged: device selection and Racks. Drives the structure menu while it's open. |
| ◀ ▶ / SHIFT + ◀ ▶ | Section / group |
| D1–D7 | Sub-pages of the section |
| D8 | Structure menu for the section. **A choice applies as soon as you push**, and turning through wavetables auditions them live. No Apply, and **SHIFT + D8 is Live's Undo** for the last structure change. In a section without structure, D8 does nothing. |
| Knobs 1–8 | Parameters. SHIFT = fine. Quantized parameters step one item per detent. Touching a knob makes it the target and lists its mod sources. |
| ERASE + touch knob | Reset to the value when the device was bound or last saved |
| Hold SAMPLING | Wavetable and Drift: pads become sources in the device's colours. Tap to route to the target knob, turn the knob for the amount, ERASE + pad removes the route. **Other synths: the footer says modulation is on the section's own pages and ◀ ▶ jumps there.** |
| MACRO / SHIFT + MACRO | Recall / store snapshots A and B (all parameters, structure properties and matrix). With both stored, knob 8 blends the continuous parameters A→B; quantized parameters and properties switch at the halfway point. |
| VARIATION | Randomize the current section within its layout ranges, as one undo step |
| SHIFT + FILE | Save (below) |
| **SHIFT + PLUG-IN** | **New synth menu** (below) |
| Sound Knobs on Keys/Chords/Drum | The layout's first section ("Main") |

Section lists, drafted from Live's own device layouts (final lists come from the dumps):

- **Wavetable:** Osc 1 · Osc 2 · Sub · Filter 1 · Filter 2 · Amp Env · Env 2 · Env 3 · LFO 1 · LFO 2 · Matrix · Voice/Unison · Global
- **Drift:** Oscillators · Mixer · Filter · Env 1 · Env 2 / Cycling · LFO · Mod Slots · Voice · Global
- **Meld:** Engine A (Osc · Filter · Amp Env · Mod Env · LFOs) · Engine B (same) · Mixer · Voice · Global
- **Operator:** Osc A–D (Level · Env · Wave · Freq) · LFO · Filter · Pitch Env · Algorithm/Global
- **Analog:** Osc 1 · Osc 2 · Noise · Filter 1 · Filter 2 · Amp 1 · Amp 2 · LFO 1 · LFO 2 · Global
- **Collision:** Mallet · Noise · Res 1 · Res 2 · LFO 1 · LFO 2 · MPE/Global
- **Tension:** Exciter · String · Damper · Termination · Pickup · Body · Filter · LFO · Global
- **Electric:** Mallet · Fork · Damper · Pickup · Global
- **Simpler:** Sample · Controls · Filter · Amp/Envelope · LFO · Pitch · Slice (Slicing mode only) · Global

## Create and save

**New synth.** SHIFT + PLUG-IN opens a menu of the synths in scope. Each has **Init** (the device as Live inserts it) and **Browse presets…**, which opens the Browser page at that device's folder in Live's Instruments. Init loads through the existing deferred pipeline in `browser.py` (Hot-Swap exit, track focus, settle, misdirect check). If the track already has an instrument, the first push says "Replaces <name> · push again" and the new device takes the old one's position, reusing `_swap_in`. On a track with no instrument, it's simply added.

**Save.** The LOM can't save a preset, so there are two routes, used per device according to Spike D:

1. **`.adv` presets (preferred).** `NativeSynthKit/ADVWriter.swift` writes `User Library/Presets/Instruments/<Device>/MK3Live/<name>.adv`, so the sound appears in Live's own browser and in the MK3's, and loads anywhere. It starts from a per-device template (the device's default state, captured once in Phase 0 and checked in). It writes each parameter's `<Manual Value>` by its mapped XML element (`Filter_Frequency` and so on, from Spike D), plus the structure that lives elsewhere in the XML: wavetable references, the Wavetable/Drift matrix, voices and unison, and Simpler's `SampleRef`. The host gets every value with one `synth.read` of everything, plus the properties and matrix it already holds.
2. **MK3 patches (fallback, and for any device that fails Spike D).** `~/Library/Application Support/MK3Live/Native/<Class>/<name>.json` holds values by `original_name`, the properties and the matrix. Loading one is Init followed by `synth.recall`. They show in the MK3 browser under an **MK3 patches** source, but not in Live's browser.

Both routes ask for a name in the host window, with the device's name filled in, as Pigments Save does. A `--native-verify` CLI command (like `PigmentsVerification.swift`) writes a preset, loads it onto a scratch track, dumps it, diffs the dump against the source and deletes the track, for the bench checks.

## Phases

| Phase | Deliverable | Depends on | Days |
| --- | --- | --- | --- |
| 0 | Spikes in Live (below) and the per-device dumps | — | 3–4 |
| 1 | `param_io.py` extracted from `pigments.py`; `native_synths.py` (`synth` state, bind, read, set, prop, matrix); listeners; `NativeSynthKit` layout model and loader; `build-native-layouts.py`; layouts for **Wavetable and Drift**; `SoundEditor` protocol and the `SynthEditorView` rename | 0 | 6–8 |
| 2 | `NativeSynthEditor`: sections, sub-pages, visibility rules, knobs, reset, snapshots and blend, section randomize, Sound Knobs, button guide, README | 1 | 4–5 |
| 3 | Structure menus and mod assign: Wavetable tables, matrix and voice settings; Drift slots and voices; live audition while scrolling | 2, gates B and C | 4–6 |
| 4 | Tier 1 and 2 layouts: Meld, Operator, Analog, Collision, Tension, Electric (layouts and tests only, plus Meld's structure menu) | 2 | 4–5 |
| 5 | Create and Save: New synth menu, `.adv` writer for devices that pass gate D, MK3 patches for the rest, browser source, `--native-verify` | 3, gates D and E | 5–7 |
| 6 | Simpler (structure, sample replace, crop, reverse, warp, slicing), Sampler and Drum Sampler parameter layouts | 2, gate B | 3–4 |
| 7 | Drawings: reuse ADSR, filter response and LFO; add the Wavetable frame at the current position (read from the wavetable file, if Spike F finds it), Operator's algorithm, the Simpler waveform with markers (reusing the browser waveform), Drift's cycling envelope | 2 | 4–6 |

**Total 33–45 days.** Phases 1–3 alone (Wavetable and Drift, fully editable, about 15–19 days) are a useful first release. Phase 4 then mostly needs layout work.

### Phase 0 spikes and gates

- **A · Dump.** A `synth.dump` debug command writes, for each device in scope as Live 12.4.5 inserts it: index, `name`, `original_name`, min/max, `is_quantized`, `value_items`, `str_for_value` at five points, and the default value, plus every non-parameter LOM property with its type and value (from `dir()`). Results go to `Tests/data/native-dumps/<Class>.json`. They feed the layouts, `virtual_live.py` and the tests. It also confirms the † class names.
- **B · Structure properties.** For each property in the scope table: readable, writable from the Remote Script, has a listener, and creates one undo step. Also check Simpler's sample methods and marker writes. *Gate:* a property that can't be written becomes read-only text in its section, not a menu item.
- **C · Modulation.** Wavetable: matrix order and source indices, the amount range, adding a target that isn't visible yet, and removing one (amount 0 versus disappearing from the list). Drift: slot list semantics. Meld: does the LOM expose its matrix at all? *Gate:* without a usable matrix, that device has no mod assign.
- **D · `.adv` round trip, per device.** Check that the XML parameter elements line up with `device.parameters` (order and count, `On` included), that LOM `value` equals `<Manual Value>` (Drift's filter is stored in Hz, for example), and that a host-written `.adv` in the User Library loads through the browser pipeline with every value, property and matrix route intact. *Gate:* a device that fails uses MK3 patches for Save.
- **E · Insert and replace.** Loading a bare device from `browser.instruments` onto a track; replacing the current instrument at its position; Hot-Swap active; a LOCKed device on another track; empty MIDI track; audio track (refused with a message).
- **F · Wavetable files.** Where the factory and user wavetables live, and how `oscillator_1_wavetables` names map to files, for the drawing and for the `.adv` references.

## Testing

- **Python** (`Tests/test_native_synths.py`, with dump-backed fake devices in `virtual_live.py`): `synth` state and layout hash, every bridge line under 8,192 bytes, bind/read/set by index, quantized stepping, property set and validation, the Wavetable matrix add/set/clear, Drift slot assign, recall as one undo step, listeners on properties and matrix, Rack-wrapped synth detection, insert and replace keeping position, and stale devices after delete or undo.
- **Swift:** layout loading and the coverage test against the dumps; binding by `original_name` and falling back on a mismatch; editor navigation and visibility rules; snapshot blend (continuous parameters interpolated, steps switched at 0.5); randomize ranges; the `.adv` writer against a fixture template (values placed in the right elements, gzip valid, unchanged output for an unchanged device); MK3 patch round trip; `SynthEditorView` faces in the existing `PanelTests` style; Pigments editor tests unchanged after the protocol extraction.
- **Bench in Live**, per device: Init from the MK3, edit one parameter in every section, change every structure property, add and remove two mod routes (Wavetable/Drift), store/recall/blend snapshots, Save, reopen the set, load the saved preset on a new track, and run `--native-verify`. Results go in `docs/IMPLEMENTATION-PLAN.md`.

## Risks

- **Parameter names change between Live versions.** Layouts are pinned to a Live version and checked by hash. A mismatch falls back to Push banks, so nothing breaks. A new dump plus `build-native-layouts.py` updates them.
- **The `.adv` format isn't documented.** Gate D is per device, and the MK3-patch fallback means Save always works somehow. The writer only changes values in a template that Live itself wrote.
- **Shared editor surface.** Renaming the view and adding the protocol touches code from the untested Pigments editor. Keep the rename mechanical, land it as its own commit, and keep `PigmentsEditorTests` green before building on it.
- **Live audition while scrolling wavetables** pushes many undo steps. Group them with a short debounce, so only the wavetable you land on creates an undo step.

## Questions for review

1. **Scope and order.** Is the proposed order (Wavetable and Drift first, then the other synths, then Simpler/Sampler/Drum Sampler) right? Are Sampler and Drum Sampler wanted at all, given they're parameters only?
2. **Save.** Are you happy with `.adv` presets where Spike D passes, and MK3 patches otherwise? Or would you prefer MK3 patches only (faster, but they don't show in Live's browser)?
3. **New synth entry point.** SHIFT + PLUG-IN, or a **Synths** bank in the MK3 browser next to Pigments?
4. **SHIFT + D8 as Live's Undo** in the native editor, or keep it unused?

## Status (2026-12-10)

Implemented in one pass after the review. Unit tests pass (Python 272, Swift: NativeSynthKit 6, editor 13). **Nothing has run against Live or the MK3 yet**: every Phase 0 spike is still open, and the items below marked *unverified* rest on Live's shipped tables rather than a running Live.

**Live side** (`live/MK3Live/`)
- `param_io.py`: shared index reads and writes, `same()`, undo grouping. `pigments.py` now uses it; behaviour unchanged.
- `native_synths.py`: `SynthControl` with session instance ids, the Rack rule, index banks per scope with up to 48 watched indices, chunked reads (≤128, normalised and raw, with a quantized flag), writes (raw or normalised, one Undo step unless `undo: false`), LOM properties with their choices, Wavetable's matrix (`add` / `set`, re-read on the reconcile tick), Simpler actions, rename, fresh synths through the deferred browser load (`synthLoad` token handshake) and `synth.dump` (Spike A) to `~/Library/Application Support/MK3Live/NativeDumps/`. No host control sends `synth.dump` yet.
- `browser.py`: device fingerprints include class and `_live_ptr`; the load messages no longer say "Pigments".
- State fields: `synth`, `synthValues`, `synthOptions`, `synthMatrix`, `synthRead`, `synthLoad`.

**Host**
- `NativeSynthKit`: layout model, binder (names to indices, menu choices count as placed, everything else on More pages), patch store. `scripts/extract-live-device-params.py` writes `live-params.json` from Live 12.4.5's own tables; `scripts/build-native-layouts.py` writes `layouts.json` (`--check` confirms every name is Live's).
- `NativeSynthEditor` and the `SoundEditor` protocol both editors satisfy; PageControls, the faces and the LEDs route through the active editor. The face case is still named `.pigmentsEditor` and the view `PigmentsEditorView`: a rename only.
- New synth menu on SHIFT + PLUG-IN from any page; ButtonGuide "Synth" page; README section.

**Decided differently from the plan**
- A patch recall is one Undo step per 64-parameter chunk (Operator: 2), not one for the whole patch: Live can't hold an Undo step open across the bridge's ticks.
- Save writes MK3 patches only. The `.adv` writer waits for Spike D: the XML element names in Live's presets (`Filter_Frequency`) aren't the LOM names, and the mapping needs Live.
- Meld's sections are filled by name prefix at runtime. Its Sound Knobs use its first section, because Ableton's Main bank for Meld is built at runtime too.
- Layouts beyond Wavetable, Drift and Meld are Ableton's banks plus hand-written menus and drawings, not fully hand-laid sections.

**Unverified until it runs in Live**
- Wavetable's matrix source order (`WAVETABLE_SOURCES`, Spike C), and whether `oscillator_1_effect_mode` and friends exist (missing properties are left out, not errors).
- Drift's and Simpler's choice texts used by drawings and the Slice visibility rule (`Mode` containing "Slic").
- That loading `Instruments › <Synth>` from Live's browser replaces the selected track's instrument as the fake browser does.
- Drawings use normalised values; time and frequency shapes are approximate, captions are Live's own text.

**Known unrelated failure**: `VerificationTests.testCollapseAndCheckModeResizeTheWindow` fails the same way on the last commit (930747b).
