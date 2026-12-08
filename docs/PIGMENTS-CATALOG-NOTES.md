# Pigments catalog notes

Findings behind `mac/PigmentsKit/Resources/catalog.json`, for Pigments 7.0.1.6772 (`/Library/Arturia/Pigments`). Regenerate the catalog with:

```sh
swift scripts/dump-pigments-params.swift /path/to/pigments-params.json   # AU dump, needs Pigments installed
python3 -I scripts/build-pigments-catalog.py --au-dump /path/to/pigments-params.json
```

`python3 -I scripts/build-pigments-catalog.py --verify-nks <preset dir>` re-runs the archive scans below against the factory `.nksf` presets (1,819 files) and prints a JSON report instead of writing the catalog. `Tests/test_pigments_catalog.py` checks the checked-in JSON offline.

Numbers in the catalog: 2,301 parameters (2,240 writable, 61 read-only), 32 sections; 2,192 writable parameters sit in a section, and 48 writable ones are deliberately left out (the per-slot Transpose, Fine, Pan and LoopInRelease of the six multi-sample slots of each Sample engine). 614 modulation destinations (428 mapped to a writable parameter, 81 more per effect type) and 32 modulation sources.

## 1. ParamID to archive key

The AU parameter address equals the VST3 ParamID. The AU dump has 2,301 parameters at addresses 0..2316 (with gaps). The flag `0x80000000` marks a writable (automatable) parameter. The other 61 are Arturia hardware-controller parameters (ids 2288 and up, flag `0x41200000`), meters and `(REMOVED)` or unused entries.

| ParamIDs | Source of the archive key | Notes |
|---|---|---|
| 0..1981 | `Reference_ParamNames.xml`, `<vst>` section, entry index == ParamID | 1,982 entries, each with key and VST3 display name |
| 1982..2271 | `Pigments.xml`, `<vst>` blocks expanded in document order | The Reference list is stale after 1981 (it has 2,022 entries, but its later ones no longer line up with the ids). The expansion yields 2,272 entries and matches the AU names exactly. |
| 2272..2316 | none | Hardware-controller parameters (Pitch Bend, Hold, Mod Wheel, Select Preset, HardwareDisplayControl...), read-only, `key` is null |

Where the two sources disagree for ids below 1982 (Env index, `Macro1` without underscore, Multiband Low/Mid/High naming) the Reference key is the one that appears in preset archives, so it wins.

**Coverage.** All 2,240 writable parameters' keys occur in the 1,819 factory archives (100.0 %). Of the 61 read-only parameters none has an archive key (they are not stored in presets), so the catalog gives them `key: null` or the Reference key where one exists.

Display names repeat (`Coarse`, `Fine`, `Unsync Rate`, `Sync Rate` and others occur once per engine, filter or slot), so the catalog always identifies a parameter by `id`, never by name.

## 2. ModuleType value encoding

`Engine1_ModuleType`, `Engine2_ModuleType`, `Filter1_ModuleType`, `Filter2_ModuleType`, `FX1..9_ModuleType` and the Random slots' type are floats holding `index / (n - 1)`, where `n` is the length of the type list that was current when the preset was saved. Pigments.xml keeps every historical list as a separate `item_list` tagged with the first version that had it, and the archive header's version string selects the list. Decoding every archive this way leaves 0 undecodable values. Reading a value with today's list fails for old presets: an old archive with `Engine1_ModuleType 1` is Wavetable (a 2-item list), whereas the current list reads 1.0 as Modal.

The current lists (what to write for a new value; the catalog's `enums`):

**Engine types (5):** Analog `0`, Wavetable `0.25`, Sample `0.5`, Harmonic `0.75`, Modal `1`

**Filter types (16):** SEM `0`, Matrix 12 `0.066667`, Mini `0.133333`, MultiMode `0.2`, Surgeon `0.266667`, Comb `0.333333`, Phaser `0.4`, Formant `0.466667`, LowPassGate `0.533333`, Jup-8 `0.6`, MS-20 `0.666667`, Cluster `0.733333`, Lofi `0.8`, Ripple `0.866667`, Reverb `0.933333`, Rage `1`

**FX types (24):** None `0`, Reverb `0.043478`, ParamEq `0.086957`, Distortion Deprecated `0.130435`, Wavefolder Deprecated `0.173913`, Overdrive Deprecated `0.217391`, Chorus `0.26087`, Phaser `0.304348`, Delay `0.347826`, Multi Filter `0.391304`, StereoPan `0.434783`, Flanger `0.478261`, Bitcrusher `0.521739`, Compressor `0.565217`, Tape Echo `0.608696`, PS Delay `0.652174`, Multiband `0.695652`, Chorus JUN-6 `0.73913`, BL-20 Flanger `0.782609`, Distortion `0.826087`, Shimmer `0.869565`, Super Unison `0.913043`, Vocoder `0.956522`, Corroder `1`

**Random types (5):** Turing `0`, Sample & Hold `0.25`, Binary `0.5`, Random `0.75`, Voice Modulator `1`

`enumVersions` in the catalog carries every earlier list with its `since` version so a reader can decode old archives. Engine lists grow 2, 3, 4, 5 items; the filter list has 10 steps up to today's 16. The 0.5.1 filter list repeats `SEM` (an upstream quirk, dropped again in 0.8.6).

Check against the factory archives: a non-empty `Engine<k>_WavetablePresetName` is present for 507 of the 1,720 Wavetable engines and for no Modal engine. The only non-Wavetable engines that carry a name are Analog (67), Harmonic (2) and Sample (10); these are stale names left behind after the engine type was switched, so the name only matters when the engine is Wavetable. Decoded counts over all archives: engines Wavetable 1720, Sample 889, Analog 719, Harmonic 208, Modal 102; all 16 filter types occur; FX type None in 7,065 of the 16,371 slots.

Random type and the Random sources: the three Random slots each hold one type from `randomTypes` (Turing, Sample & Hold, Binary, Random, Voice Modulator). In route keys the source tokens `Turing`, `S&H` and `Binary` mean the **slot** (1, 2, 3), not the type of the generator in it.

## 3. Modulation route keys

Routes are ordinary archive entries:

```
Modulations_<Dest>_<Src>_Amount           float, the route's depth (observed 34,206 times)
Modulations_<Dest>_<Src>_SideChain        string/float, the modulating source of the amount (5,236)
Modulations_<Dest>_<Src>_SideChainAmount  float (3,531)
Modulations_<Dest>_<Src>_Activated        float 0/1 (245)
```

`<Dest>` and `<Src>` are the tokens below, verbatim (they contain spaces, `&` and `/`). Observed in the factory archives: 24 sources and 477 destinations; the resources list 32 sources and 595 destinations (the catalog adds the 19 legacy tokens).

### Sources (`modSources` in the catalog)

- macro: `Macro 1`, `Macro 2`, `Macro 3`, `Macro 4`
- key: `Velo`, `AT`, `MW`, `KBD`, `EXP`
- env: `Env VCA`, `Env 2`, `Env 3`
- lfo: `LFO 1`, `LFO 2`, `LFO 3`
- func: `Func 1`, `Func 2`, `Func 3`
- rand: `Turing`, `S&H`, `Binary`
- comb: `Comb 1`, `Comb 2`, `Comb 3`
- internal: `Internal_Engine1ModOsc`, `Internal_Engine2ModOsc`, `Internal_Noise1Out`, `Internal_Noise2Out`, `Internal_Engine1Out`, `Internal_Engine2Out`, `Internal_Engine1`, `Internal_Engine2`

The `internal` tokens appear only in the resource lists (routing inside an engine), never in the 1,819 factory presets.

### Destinations (`modDestinations`)

614 tokens: the 595 of Pigments.xml's `ModDestNameList` in list order, then 19 legacy tokens that factory presets still use but the list no longer carries. `paramId` is the writable parameter the token modulates, or null. 428 tokens have a `paramId`, 81 FX tokens carry `paramIdByType` instead, and 105 have neither.

**Legacy tokens.** Pigments.xml renamed the old per-engine tune destinations to `... REMOVED` (their list position is fixed, so existing presets keep working) and added engine-independent `Engine1 Coarse`, `Engine1 Fine`, `Engine2 Coarse`, `Engine2 Fine`. Presets still contain the old spellings `WT<k> Coarse/Fine`, `VA<k> Coarse Tune/Fine Tune` and `SG<k> Coarse/Fine`, which the catalog lists and maps to `Engine<k>_Coarse` / `Engine<k>_Fine` (1180, 1181, 1232, 1233). `SG<k> Size` is in the XML but has no parameter named that; it is mapped to `Engine<k>_SampleGranularOsc_GrainSizeAbsolute`, the grain size in ms, which is a best guess because Sample engines also have a synced, a ratio and a continuous grain size. `WT1 FreqCoeff`, `VA1 Tune` and `F1 Wavefolder Drive` (8, 6 and 2 uses in the factory presets) have no known counterpart and map to null. Every destination token that occurs in the 1,819 factory presets (477 distinct) is in the catalog; `Tests/data/pigments-observed-destinations.json` records them.

**FX `Mod<N>` destinations depend on the effect type.** `FX<k> Mod1` is not one parameter but "the Nth highlightable knob of the effect that is loaded in slot k". The binding is in the effect panels, `resources/gui_xml/fx/*.xml`: `<... param="FX${FX_IDX}_Dattorro_Decay" highlight-param="Highlight_FX${FX_IDX} Mod3"/>` makes `FX<k> Mod3` the Reverb's Decay. The generator reads these bindings (and, for pairs the panels leave open, the Play view's mod knob in `gui_xml/view_play.xml`) and stores them as `paramIdByType`, for example `{"Reverb": 207, "Phaser": 242, ...}` for `FX1 Mod3`. The indices run to `Mod16` in the token list but only `Mod1..Mod9` have bindings. Of the 2,453 factory routes into an FX Mod destination, 1,587 (65 %) resolve to a parameter for the type that is loaded; the rest are `Mod1` of time- or rate-based effects (Delay, Tape Echo, PS Delay, Flanger, Phaser, Distortion variants), whose highlight covers a tempo-synced/unsynced pair of parameters, `Multi Filter Mod1` (Freq or Comb Freq depending on mode), and a few Super Unison/Bitcrusher slots. Those have no `paramIdByType` entry for the type.

Destinations per group (token spelling is exactly what goes into the route key):

**Other (utility, routing, random, combinate, arp)** (87): `VCA Amp`, `Filter 1 FM`, `Filter 2 FM`, `Engine1 Coarse`, `Engine1 Fine`, `Engine2 Coarse`, `Engine2 Fine`, `Engine1 Output`, `Engine2 Output`, `Filter Routing`, `Glide`, `Combinate 1 Source`, `Combinate 1 Mod`, `Combinate 1 Amount`, `Combinate 2 Source`, `Combinate 2 Mod`, `Combinate 2 Amount`, `Amp Mod Source`, `Amp Mod Amount`, `Voice Pan`, `S&H Rise`, `S&H Fall`, `S&H Rate`, `S&H Source`, `Turing Rate`, `Turing Flip`, `Turing Length`, `Binary Proba`, `Binary Correl`, `Binary Rate`, `Func 1 Rate`, `Func 2 Rate`, `Func 3 Rate`, `Send Level`, `Arp/Seq Rate`, `Engine1 Volume`, `Engine2 Volume`, `FX Bus A Volume`, `FX Bus B Volume`, `FX Bus Send Volume`, `Combinate 3 Source`, `Combinate 3 Mod`, `Combinate 3 Amount`, `Arp/Seq PitchTranspose`, `S&H1 Rise`, `S&H1 Fall`, `S&H1 Source`, `Binary1 Proba`, `Binary1 Correl`, `Turing2 Flip`, `Turing2 Length`, `Binary2 Proba`, `Binary2 Correl`, `S&H3 Rise`, `S&H3 Fall`, `S&H3 Source`, `Turing3 Flip`, `Turing3 Length`, `UT Osc Volume`, `UT Osc Output`, `UT Osc Coarse`, `UT Osc Fine`, `UT Osc Width`, `UT Noise1 Volume`, `UT Noise1 Output`, `UT Noise1 Coarse`, `UT Noise1 Filter`, `UT Noise2 Volume`, `UT Noise2 Output`, `UT Noise2 Coarse`, `UT Noise2 Filter`, `Func 1 Scale`, `Func 2 Scale`, `Func 3 Scale`, `RnH1 Smooth`, `RnH1 Jitter`, `RnH1 Distance`, `RnH2 Smooth`, `RnH2 Jitter`, `RnH2 Distance`, `RnH3 Smooth`, `RnH3 Jitter`, `RnH3 Distance`, `Env Follower 1 Gain`, `Env Follower 2 Gain`, `Env Follower 3 Gain`, `Fine`

**LFO1** (7): `LFO1 Rate`, `LFO1 Waveform`, `LFO1 Symmetry`, `LFO1 Phase`, `LFO1 Smooth`, `LFO1 KeyTrack`, `LFO1 Fade`

**LFO2** (7): `LFO2 Rate`, `LFO2 Waveform`, `LFO2 Symmetry`, `LFO2 Phase`, `LFO2 Smooth`, `LFO2 KeyTrack`, `LFO2 Fade`

**LFO3** (7): `LFO3 Rate`, `LFO3 Waveform`, `LFO3 Symmetry`, `LFO3 Phase`, `LFO3 Smooth`, `LFO3 KeyTrack`, `LFO3 Fade`

**Env1** (6): `Env1 Attack`, `Env1 Attack Curve`, `Env1 Decay`, `Env1 Decay Curve`, `Env1 Sustain`, `Env1 Release`

**Env2** (6): `Env2 Attack`, `Env2 Attack Curve`, `Env2 Decay`, `Env2 Decay Curve`, `Env2 Sustain`, `Env2 Release`

**Env3** (6): `Env3 Attack`, `Env3 Attack Curve`, `Env3 Decay`, `Env3 Decay Curve`, `Env3 Sustain`, `Env3 Release`

**Analog engine 1** (27): `VA1 PW1`, `VA1 PW2`, `VA1 PW3`, `VA1 Volume1`, `VA1 Volume2`, `VA1 Volume3`, `VA1 Fine Tune REMOVED`, `VA1 ModSource`, `VA1 ModAmount`, `VA1 NoiseSource`, `VA1 NoiseVolume`, `VA1 Octave1`, `VA1 Octave2`, `VA1 Octave3`, `VA1 Detune2`, `VA1 Detune3`, `VA1 Coarse Tune REMOVED`, `VA1 UnisonVoices`, `VA1 UnisonDetune`, `VA1 UnisonStereo`, `VA1 UnisonChord`, `VA1 UnisonMix`, `VA1 Coarse`, `VA1 Coarse Tune`, `VA1 Fine`, `VA1 Fine Tune`, `VA1 Tune`

**Wavetable engine 1** (21): `WT1 ModCoarse`, `WT1 ModFine`, `WT1 FreqCoeff REMOVED`, `WT1 FMAmount`, `WT1 Phase REMOVED`, `WT1 PMAmount`, `WT1 PhaseDist`, `WT1 PDAmount`, `WT1 Fold`, `WT1 FoldAmount`, `WT1 FrameIndex`, `WT1 MainVolume`, `WT1 ModVolume`, `WT1 UnisonVoices`, `WT1 UnisonDetune`, `WT1 UnisonStereo`, `WT1 UnisonChord`, `WT1 UnisonMix`, `WT1 Coarse`, `WT1 Fine`, `WT1 FreqCoeff`

**Analog engine 2** (26): `VA2 PW1`, `VA2 PW2`, `VA2 PW3`, `VA2 Volume1`, `VA2 Volume2`, `VA2 Volume3`, `VA2 Fine Tune REMOVED`, `VA2 ModSource`, `VA2 ModAmount`, `VA2 NoiseSource`, `VA2 NoiseVolume`, `VA2 Octave1`, `VA2 Octave2`, `VA2 Octave3`, `VA2 Detune2`, `VA2 Detune3`, `VA2 Coarse Tune REMOVED`, `VA2 UnisonVoices`, `VA2 UnisonDetune`, `VA2 UnisonStereo`, `VA2 UnisonChord`, `VA2 UnisonMix`, `VA2 Coarse`, `VA2 Coarse Tune`, `VA2 Fine`, `VA2 Fine Tune`

**Wavetable engine 2** (20): `WT2 ModCoarse`, `WT2 ModFine`, `WT2 FreqCoeff REMOVED`, `WT2 FMAmount`, `WT2 Phase REMOVED`, `WT2 PMAmount`, `WT2 PhaseDist`, `WT2 PDAmount`, `WT2 Fold`, `WT2 FoldAmount`, `WT2 FrameIndex`, `WT2 MainVolume`, `WT2 ModVolume`, `WT2 UnisonVoices`, `WT2 UnisonDetune`, `WT2 UnisonStereo`, `WT2 UnisonChord`, `WT2 UnisonMix`, `WT2 Coarse`, `WT2 Fine`

**Filter 1** (33): `F1 Volume`, `F1 Cutoff`, `F1 Resonance`, `F1 MultiMode`, `F1 Drive`, `F1 Surgeon Spread`, `F1 Comb Freq`, `F1 Comb Gain`, `F1 Phaser Feedback`, `F1 FM Amount`, `F1 Pan`, `F1 Formant Freq Shift`, `F1 Formant Vowel`, `F1 Formant Q`, `F1 Formant Blend`, `F1 Comb KBD`, `F1 Comb KBD Buffer`, `F1 LowPassGate Level Offset`, `F1 DampingFreq`, `F1 AllPassFreq`, `F1 MultiMode Drive`, `F1 Cluster Spread`, `F1 Lofi Downsample Freq`, `F1 Lofi Jitter`, `F1 Lofi PreFilter`, `F1 Lofi PostFilter`, `F1 Ripple Dry Level`, `F1 Ripple Feedback`, `F1 Ripple Drive`, `F1 ReverbFilter Damping`, `F1 ReverbFilter Drive`, `F1 Rage Drive`, `F1 Wavefolder Drive`

**Filter 2** (32): `F2 Volume`, `F2 Cutoff`, `F2 Resonance`, `F2 MultiMode`, `F2 Drive`, `F2 Surgeon Spread`, `F2 Comb Freq`, `F2 Comb Gain`, `F2 Phaser Feedback`, `F2 FM Amount`, `F2 Pan`, `F2 Formant Freq Shift`, `F2 Formant Vowel`, `F2 Formant Q`, `F2 Formant Blend`, `F2 Comb KBD`, `F2 Comb KBD Buffer`, `F2 LowPassGate Level Offset`, `F2 DampingFreq`, `F2 AllPassFreq`, `F2 MultiMode Drive`, `F2 Cluster Spread`, `F2 Lofi Downsample Freq`, `F2 Lofi Jitter`, `F2 Lofi PreFilter`, `F2 Lofi PostFilter`, `F2 Ripple Dry Level`, `F2 Ripple Feedback`, `F2 Ripple Drive`, `F2 ReverbFilter Damping`, `F2 ReverbFilter Drive`, `F2 Rage Drive`

**FX slot 1** (17): `FX1 Dry/Wet`, `FX1 Mod1`, `FX1 Mod2`, `FX1 Mod3`, `FX1 Mod4`, `FX1 Mod5`, `FX1 Mod6`, `FX1 Mod7`, `FX1 Mod8`, `FX1 Mod9`, `FX1 Mod10`, `FX1 Mod11`, `FX1 Mod12`, `FX1 Mod13`, `FX1 Mod14`, `FX1 Mod15`, `FX1 Mod16`

**FX slot 2** (17): `FX2 Dry/Wet`, `FX2 Mod1`, `FX2 Mod2`, `FX2 Mod3`, `FX2 Mod4`, `FX2 Mod5`, `FX2 Mod6`, `FX2 Mod7`, `FX2 Mod8`, `FX2 Mod9`, `FX2 Mod10`, `FX2 Mod11`, `FX2 Mod12`, `FX2 Mod13`, `FX2 Mod14`, `FX2 Mod15`, `FX2 Mod16`

**FX slot 3** (17): `FX3 Dry/Wet`, `FX3 Mod1`, `FX3 Mod2`, `FX3 Mod3`, `FX3 Mod4`, `FX3 Mod5`, `FX3 Mod6`, `FX3 Mod7`, `FX3 Mod8`, `FX3 Mod9`, `FX3 Mod10`, `FX3 Mod11`, `FX3 Mod12`, `FX3 Mod13`, `FX3 Mod14`, `FX3 Mod15`, `FX3 Mod16`

**FX slot 4** (17): `FX4 Dry/Wet`, `FX4 Mod1`, `FX4 Mod2`, `FX4 Mod3`, `FX4 Mod4`, `FX4 Mod5`, `FX4 Mod6`, `FX4 Mod7`, `FX4 Mod8`, `FX4 Mod9`, `FX4 Mod10`, `FX4 Mod11`, `FX4 Mod12`, `FX4 Mod13`, `FX4 Mod14`, `FX4 Mod15`, `FX4 Mod16`

**FX slot 5** (17): `FX5 Dry/Wet`, `FX5 Mod1`, `FX5 Mod2`, `FX5 Mod3`, `FX5 Mod4`, `FX5 Mod5`, `FX5 Mod6`, `FX5 Mod7`, `FX5 Mod8`, `FX5 Mod9`, `FX5 Mod10`, `FX5 Mod11`, `FX5 Mod12`, `FX5 Mod13`, `FX5 Mod14`, `FX5 Mod15`, `FX5 Mod16`

**FX slot 6** (17): `FX6 Dry/Wet`, `FX6 Mod1`, `FX6 Mod2`, `FX6 Mod3`, `FX6 Mod4`, `FX6 Mod5`, `FX6 Mod6`, `FX6 Mod7`, `FX6 Mod8`, `FX6 Mod9`, `FX6 Mod10`, `FX6 Mod11`, `FX6 Mod12`, `FX6 Mod13`, `FX6 Mod14`, `FX6 Mod15`, `FX6 Mod16`

**FX slot 7** (17): `FX7 Dry/Wet`, `FX7 Mod1`, `FX7 Mod2`, `FX7 Mod3`, `FX7 Mod4`, `FX7 Mod5`, `FX7 Mod6`, `FX7 Mod7`, `FX7 Mod8`, `FX7 Mod9`, `FX7 Mod10`, `FX7 Mod11`, `FX7 Mod12`, `FX7 Mod13`, `FX7 Mod14`, `FX7 Mod15`, `FX7 Mod16`

**FX slot 8** (17): `FX8 Dry/Wet`, `FX8 Mod1`, `FX8 Mod2`, `FX8 Mod3`, `FX8 Mod4`, `FX8 Mod5`, `FX8 Mod6`, `FX8 Mod7`, `FX8 Mod8`, `FX8 Mod9`, `FX8 Mod10`, `FX8 Mod11`, `FX8 Mod12`, `FX8 Mod13`, `FX8 Mod14`, `FX8 Mod15`, `FX8 Mod16`

**FX slot 9** (17): `FX9 Dry/Wet`, `FX9 Mod1`, `FX9 Mod2`, `FX9 Mod3`, `FX9 Mod4`, `FX9 Mod5`, `FX9 Mod6`, `FX9 Mod7`, `FX9 Mod8`, `FX9 Mod9`, `FX9 Mod10`, `FX9 Mod11`, `FX9 Mod12`, `FX9 Mod13`, `FX9 Mod14`, `FX9 Mod15`, `FX9 Mod16`

**Sample engine 1** (35): `SG1 Coarse REMOVED`, `SG1 Fine REMOVED`, `SG1 Start`, `SG1 SamplePick`, `SG1 Filter`, `SG1 RandomStart`, `SG1 RandomPitch`, `SG1 RandomDirection`, `SG1 Density`, `SG1 Size`, `SG1 RandomSize`, `SG1 RandomDensity`, `SG1 RandomVolume`, `SG1 RandomPan`, `SG1 EnvelopeParam`, `SG1 ModCoarse`, `SG1 ModFine`, `SG1 MainVolume`, `SG1 ModVolume`, `SG1 UnisonVoices`, `SG1 UnisonDetune`, `SG1 UnisonStereo`, `SG1 UnisonChord`, `SG1 UnisonMix`, `SG1 RingMod`, `SG1 FMAmount`, `SG1 ResonatorDryWet`, `SG1 ResonatorCoarse`, `SG1 ResonatorQ`, `SG1 ResonatorInharmonicity`, `SG1 BitCrushDecimate`, `SG1 BitCrushBitDepth`, `SG1 Scan`, `SG1 Coarse`, `SG1 Fine`

**Sample engine 2** (35): `SG2 Coarse REMOVED`, `SG2 Fine REMOVED`, `SG2 Start`, `SG2 SamplePick`, `SG2 Filter`, `SG2 RandomStart`, `SG2 RandomPitch`, `SG2 RandomDirection`, `SG2 Density`, `SG2 Size`, `SG2 RandomSize`, `SG2 RandomDensity`, `SG2 RandomVolume`, `SG2 RandomPan`, `SG2 EnvelopeParam`, `SG2 ModCoarse`, `SG2 ModFine`, `SG2 MainVolume`, `SG2 ModVolume`, `SG2 UnisonVoices`, `SG2 UnisonDetune`, `SG2 UnisonStereo`, `SG2 UnisonChord`, `SG2 UnisonMix`, `SG2 RingMod`, `SG2 FMAmount`, `SG2 ResonatorDryWet`, `SG2 ResonatorCoarse`, `SG2 ResonatorQ`, `SG2 ResonatorInharmonicity`, `SG2 BitCrushDecimate`, `SG2 BitCrushBitDepth`, `SG2 Scan`, `SG2 Coarse`, `SG2 Fine`

**Harmonic engine 1** (29): `HO1 HarmNb`, `HO1 Tilt`, `HO1 TiltOffset`, `HO1 OddEven`, `HO1 FormSection`, `HO1 FormDepth`, `HO1 FormAB`, `HO1 Ratio`, `HO1 FM`, `HO1 ClusterSize`, `HO1 ClusterDW`, `HO1 PartialSelect`, `HO1 PartialWindow`, `HO1 ParSeFM`, `HO1 ParSeGain`, `HO1 ShepSelect`, `HO1 ShepWindow`, `HO1 ShepPhi`, `HO1 ShepGain`, `HO1 StereoOdd`, `HO1 StereoEven`, `HO1 StereoRndDepth`, `HO1 StereoRndRate`, `HO1 StereoPerDepth`, `HO1 StereoPeriods`, `HO1 ModCoarse`, `HO1 ModFine`, `HO1 MainVolume`, `HO1 ModVolume`

**Harmonic engine 2** (29): `HO2 HarmNb`, `HO2 Tilt`, `HO2 TiltOffset`, `HO2 OddEven`, `HO2 FormSection`, `HO2 FormDepth`, `HO2 FormAB`, `HO2 Ratio`, `HO2 FM`, `HO2 ClusterSize`, `HO2 ClusterDW`, `HO2 PartialSelect`, `HO2 PartialWindow`, `HO2 ParSeFM`, `HO2 ParSeGain`, `HO2 ShepSelect`, `HO2 ShepWindow`, `HO2 ShepPhi`, `HO2 ShepGain`, `HO2 StereoOdd`, `HO2 StereoEven`, `HO2 StereoRndDepth`, `HO2 StereoRndRate`, `HO2 StereoPerDepth`, `HO2 StereoPeriods`, `HO2 ModCoarse`, `HO2 ModFine`, `HO2 MainVolume`, `HO2 ModVolume`

**Modal engine 1** (24): `MO1 Collision Volume`, `MO1 Collision LP`, `MO1 Collision HP`, `MO1 Mallet Stiffness`, `MO1 Mallet Tone`, `MO1 Mallet Attack`, `MO1 Transient Tune`, `MO1 Noise Volume`, `MO1 Noise LP`, `MO1 Noise HP`, `MO1 Noise Density`, `MO1 Grain Density`, `MO1 Grain Tune`, `MO1 Reso Out Gain`, `MO1 Bend Amount`, `MO1 Bend Periods`, `MO1 Bend HighPass`, `MO1 Decay`, `MO1 Damping`, `MO1 Mix AB`, `MO1 Volume F0`, `MO1 Duo Saw Detune`, `MO1 Partials Number`, `MO1 Stereo Width`

**Modal engine 2** (24): `MO2 Collision Volume`, `MO2 Collision LP`, `MO2 Collision HP`, `MO2 Mallet Stiffness`, `MO2 Mallet Tone`, `MO2 Mallet Attack`, `MO2 Transient Tune`, `MO2 Noise Volume`, `MO2 Noise LP`, `MO2 Noise HP`, `MO2 Noise Density`, `MO2 Grain Density`, `MO2 Grain Tune`, `MO2 Reso Out Gain`, `MO2 Bend Amount`, `MO2 Bend Periods`, `MO2 Bend HighPass`, `MO2 Decay`, `MO2 Damping`, `MO2 Mix AB`, `MO2 Volume F0`, `MO2 Duo Saw Detune`, `MO2 Partials Number`, `MO2 Stereo Width`

Tokens without any parameter: `VCA Amp`, `Filter 1 FM`, `Filter 2 FM`, `VA1 Fine Tune REMOVED`, `WT1 FreqCoeff REMOVED`, `WT1 Phase REMOVED`, `VA2 Fine Tune REMOVED`, `WT2 FreqCoeff REMOVED`, `WT2 Phase REMOVED`, `Combinate 1 Source`, `Combinate 1 Mod`, `Combinate 2 Source`, `Combinate 2 Mod`, `Amp Mod Source`, `S&H Source`, `VA1 Coarse Tune REMOVED`, `VA2 Coarse Tune REMOVED`, `F1 Comb KBD Buffer`, `F2 Comb KBD Buffer`, `Combinate 3 Source`, `Combinate 3 Mod`, `SG1 Coarse REMOVED`, `SG1 Fine REMOVED`, `SG2 Coarse REMOVED`, `SG2 Fine REMOVED`, `S&H1 Source`, `S&H3 Source`, `Env Follower 1 Gain`, `Env Follower 2 Gain`, `Env Follower 3 Gain`, `MO1 Bend Amount`, `MO1 Bend Periods`, `MO1 Bend HighPass`, `MO1 Mix AB`, `MO2 Bend Amount`, `MO2 Bend Periods`, `MO2 Bend HighPass`, `MO2 Mix AB`, `Fine`, `F1 Wavefolder Drive`, `VA1 Tune`, `WT1 FreqCoeff`, and `FX<k> Mod10..Mod16` for every slot. Adding a route to one of them is valid; there is just no parameter to display or write.

## 4. FX slot numbering

Archive keys and destination tokens count the nine slots `FX1..FX9`. The Pigments window and VST3 display names call them by position in the three chains:

| FX key | FX1 | FX2 | FX3 | FX4 | FX5 | FX6 | FX7 | FX8 | FX9 |
|---|---|---|---|---|---|---|---|---|---|
| Display | A1 | A2 | A3 | B1 | B2 | B3 | AUX1 | AUX2 | AUX3 |
| Catalog section | fxA1 | fxA2 | fxA3 | fxB1 | fxB2 | fxB3 | fxAux1 | fxAux2 | fxAux3 |

The 9 slots hold about 1,600 of the 2,301 parameters (the plan counts 9 x 177); the slot's `FX<k>_ModuleType` picks the type and the catalog's `requires` hides the others. `FX<k>_Dry_Wet` is the parameter every type shares; its VST3 display name is `FX A1 Dry/Wet` for slot 1.

## 5. Wavetables and samples (Spike F)

**Roots.** Both live under `/Library/Arturia`:

- Sample and wavetable audio: `/Library/Arturia/Samples/Pigments/{Factory,Misc,User}/...` (1,323 WAV files, 26 top-level Factory folders such as `Building Waves`, `Classic Samples`, `Filter`). `Misc` holds a handful of extra wavetables (Lanark, Minor Bass, Objeckt...). `User` is empty here; its only content is `Internal Presets/Sequences`.
- Wavetable presets: `/Library/Arturia/Pigments/resources/internal_presets/wt/Factory/<name>.wt` (119 files). Each `.wt` is a small XML file whose single `<param id="0" value="...">` is the base64 of the same serialized sample object the archives store (see below).
- Browser lists: `resources/wavetable_browser_paths.csv` (390 rows), `sample_browser_paths.csv` (259 rows) and `noise_sample_browser_paths.csv` (44 rows), all `file.wav;Pack;Category`; category lists in `authorized_wavetable_categories.csv` and `authorized_sample_categories.csv`.
- No user wavetable or sample folder exists on this machine (nothing under `~/Music/Arturia`, `~/Library/Application Support/Arturia`). Where Pigments puts imported user files was not verifiable here.

**`Engine<k>_WavetablePresetName`** is a 64-byte NUL-padded blob holding the name of a `.wt` preset without extension, for example `Sin to Square` (file `wt/Factory/Sin to Square.wt`, audio `Samples/Pigments/Factory/Building Waves/Sin to Square.wav`). 74 distinct names occur in the factory presets (20 of them for `Sin to Square`, the most common). 65 of the 74 exist in `wt/Factory`; the rest are `Misc` wavetables (Lanark, Minor Bass, Minor Bass 2, Objeckt, MDN Hard FM) or names not found anywhere on disk, probably user-made wavetables (`Pizzicato `, `3-Audio 6 [...]`, `FM2 00.50`, `Add BinAdd Int_1`).

**Sample objects** (`Engine<k>_AudioSampleObject`, `Engine<k>_GranularAudioSampleObject1..6`, and the noise sample objects) are 289 or 290-byte blobs, each a nested Boost binary archive: the bytes `01 16 "serialization::archive" 01 0a 00 00 00`, a NUL-padded path buffer of about 256 bytes, and a 4-byte trailer. For a filled slot the trailer is `01 <path length> 00 00` (the length byte equals the path's length in every case checked, for example 0x1d for `Factory/Filter/Nasty Asym.wav`); an empty slot has an all-NUL buffer and the trailer `ff 01 ff 01` (8,880 of the objects in the first 600 presets were empty). This layout matches 38,714 of the 40,380 objects in the 1,819 presets; the other 1,666 have another trailer or buffer length that was not examined. The path is relative to `/Library/Arturia/Samples/Pigments`, uses `/` separators and includes the extension: `Factory/Filter/Nasty Asym.wav`, `Factory/Classic Samples/Piano & Keys/E-Piano C3.wav`. The top-level folders seen in the factory presets are `Factory` (4,263 references) and `Misc` (7). The `.wt` files wrap the same structure but with a shorter path (`Factory/Sin to Square.wav`, no pack folder), so the `.wt` form and the archive form are not resolved the same way.

**Uncertain.** Writing a sample object (rebuilding the 288-byte blob around a new path and keeping the trailer bytes of an existing one) is untested against the plugin; so is a user-folder path. Until verified, the sample picker should only offer paths copied verbatim from existing factory sample objects (the plan's gate F fallback) and pickers for wavetables should offer names from `wt/Factory`.

## 6. Other open points

- The Random slots have type-dependent parameters; the catalog adds `rand1..rand3` sections with `requires.types` from `randomTypes`. Swift must resolve `requires.slot` for these like it does for engines and filters.
- The host reads historical module and analog waveform lists from enumVersions. Omitted writable flags default to true.
- Sync-rate parameters (`Sync Rate`, tempo-synced LFO/Function/Random rates) use whichever of the legacy and current rate lists the archive version selects; their value semantics were not verified.
- PigmentsCatalog.swift numbers a section's sub-pages by first appearance in the `params` array, so the generator orders `params` by (section, sub-page creation order, order, id). Reordering the array changes the sub-page order in the UI.

## 7. What the Phase 5 drawings assume

`mac/PanelKit/PigmentsDrawings.swift` draws on the left display from normalised values (the editor keeps the latest value per parameter id from the visible knob rows, bulk reads and the values it sends). Facts taken from `Pigments.xml`, and guesses to check against Pigments' own window:

- **Mappings (from the XML):** envelope Attack `X(4)` 0-20 s, Decay and Release `X(4)` 1 ms-20 s, curves -20..+20 (0.5 = linear); LFO frequency `Exp(8)` 0.01-200 Hz; filter cutoff `Exp(7.1)` 20 Hz-20 kHz; Unison Voices 1-8; arp Swing 50-75 %, arp unsynced rate `Exp(2)` 7-600 BPM. `Exp(k)` is read as `(e^(kn) - 1) / (e^k - 1)` over the range, which is a guess.
- **LFO Waveform is a continuous morph** ("sine to tri to square", mapped 0-3), not a list of shapes. The drawing morphs sine, triangle, then clips a triangle harder towards a square. Symmetry warps the phase; Smooth is a one-pole low-pass; Fade ramps the first cycles. LFO rate type is not a parameter in the catalog, so the rate text comes from the saved state's `LFOn_RateType` (0 = Hertz).
- **SEM Mode** is a continuous morph "between Band Pass, Low Pass, Notch and High Pass" with a default of 0.175; the anchors (BP 0, LP 0.175, notch 0.55, HP 1) are a guess. Matrix 12, Mini and Jup-8 are drawn as 24 dB ladders, MultiMode, MS-20, Lofi, Ripple, Reverb and Rage as 12 dB low-passes, Surgeon as a steep low-pass, Low Pass Gate as 6 dB. None of these types has a sub-mode parameter in the catalog. Comb, Phaser, Formant and Cluster have their own shapes.
- **Envelope curve direction** (which sign is exponential), the release curve when Release Link is off (drawn at the 0.375 default) and ADR mode (no sustain hold) are assumptions.
- **Arp:** the catalog has no Arp/Seq on/off parameter (only Swing, Rate Type, Unsync/Sync Rate, PolyRhythm, Playback, Pitch Scale Offset), so the section shows the rate, swing and playback on a step strip.

## Names in Live differ for a few parameters (measured 2026-12-08)

Pigments 7.0.1's VST3, in Live 12.4.5, names some parameters differently from `Reference_ParamNames.xml`. Found in a 128-parameter window (12 of 128 differed; the order and count matched):

| Catalog (resource files) | Live |
| --- | --- |
| `Env VCA Attack` … `Env VCA Mode` (8 parameters) | `Env Amp Attack` … `Env Amp Mode` |
| `Voice Send Level` | `Aux Send Volume` |
| `Bus Send Volume` | `Aux Return Volume` |
| `FX Bus Send Bypass` | `Aux Bus Bypass` |
| `Wavetable 1 Sync Source` | `Wavetable 1 Retrig Source` |

Others may differ the same way. `PigmentsEditor.layoutMatches` therefore requires the exact count and nine in ten names (with these aliases), not every name. When a state still doesn't bind, the host writes `~/Library/Application Support/MK3Live/pigments-layout-mismatch.json` with both lists.
