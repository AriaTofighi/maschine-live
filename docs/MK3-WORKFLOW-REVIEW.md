# MK3Live · From a synth patch to a finished song

I walked through the default controller mappings, display code and Live commands in this checkout. I used simulated Live tracks to check song placement. The reach and attention issues below are predictions to test on a physical MK3.

**Fix the save target and cancelled previews first.** Both failed in the host's simulated editor. Then correct the SHIFT guide while keeping familiar shortcuts intact. A player should always know which instrument will change and where the next take will land.

| Priority | Change | Why it matters |
| --- | --- | --- |
| First | Pin the save target and cancel delayed previews on Back | Protect a patch during quick navigation |
| Next | Show the actual REC action and destination on every grid | Avoid starting a take when trying to rescue an idea |
| Next | Name the instrument being replaced and offer a new track | Keep existing parts intact |
| Then | Add independent section advance and playback review | Hear the copy just made and place the next part |

## The first rehearsal

### 1. I want to add a bass under my chords

**SHIFT + PLUG-IN** says “New synth.” The first list warns about replacement. On the next screen, **Init** is already selected and the warning becomes “onto the selected track.” Two encoder pushes can replace the instrument playing my chords. The sound I hear from the pads can also belong to a different track from the selected one.

Keep the destination visible through the last push. On an occupied track offer **New MIDI track** first and **Replace Chords / Drift** second. Keep the existing fast path on an empty track. Today, use **SHIFT + CHANNEL** first and check the track name.

[Launcher choices](../mac/MK3LiveHost/NativeSynthEditor.swift#L691) · [Destination](../live/MK3Live/native_synths.py#L662)

### 2. I spin through waves and immediately tilt left to cancel

**Reproduced in the editor simulator.** In Wavetable, start on Glass, turn one click to Voices, then go Back after 80 ms. The editor sends Glass, then sends Voices after the menu is gone. The delayed 150 ms preview survives cancellation. The existing test waits 200 ms *before* going Back, so it passes.

Cancel pending previews on Back, Close and device changes. Scope callbacks to the original picker and device. Verify the final command is Glass for both quick and slow exits. Today, pause briefly after the last turn before tilting left.

[Delayed preview and Back](../mac/MK3LiveHost/NativeSynthEditor.swift#L581) · [Existing test](../Tests/HostTests/NativeSynthEditorTests.swift#L154)

### 3. I want to hear a moving filter while I adjust it

I have to hold **SAMPLING** with one hand while the other moves from cutoff to a source pad and back. The pads become sources, so I lose the keyboard precisely when I need to play a phrase. On Wavetable and Drift the edit is live. Some Pigments routes still need Apply.

Keep the hold gesture for quick edits. Allow a tap to latch source selection, then return the pads to notes as soon as I choose a source. Leave one explicit amount control on screen, such as **LFO 1 → Cutoff · +24% · Live** or **Pending**. Let me play the first note and hear the change before leaving the page.

[Pad routing](../mac/MK3LiveHost/PageControls.swift#L980) · [Pigments routes](../mac/MK3LiveHost/PigmentsEditor.swift#L807)

### 4. I pause to listen between A and B

After storing two snapshots, **MACRO** recalls one and **K8** blends them. Four seconds of inactivity return K8 to its underlying parameter. At 120 BPM in 4/4, listening to just two bars uses that entire window. A turn meant to compare sounds can edit the patch. While the blend is open, K8 turns also take precedence over modulation depth.

Keep the K8 label **A ↔ B** until I explicitly exit or change page. Give modulation priority while SAMPLING is down. Show both stored slots and which one the next store will overwrite.

[Native timer](../mac/MK3LiveHost/NativeSynthEditor.swift#L1022) · [Pigments timer](../mac/MK3LiveHost/PigmentsEditor.swift#L1620) · [Knob priority](../mac/MK3LiveHost/NativeSynthEditor.swift#L496)

### 5. I save a version before trying another sound

**SHIFT + FILE** opens a Mac naming sheet. In Pigments, pressing save again during the warning saves the audible state and leaves pending edits out. Applying can cost automation and changes made in the plug-in window.

**Reproduced in the editor simulator.** I opened Save on Wavetable on Keys, switched the active device to Drift on Bass, then submitted “Glass Keys.” The patch landed in Drift's folder and the editor sent the rename to device 2. No Wavetable patch was written. The native editor reads the target after naming. Until this is fixed, finish naming and wait for the saved message before changing tracks.

Pin the original device at the first press. Offer an automatically numbered **Save copy** from the MK3, with optional naming later. If edits are pending, show **Save audible**, **Review changes** and **Cancel**. List any automation at risk before rebuilding. Keep overwrite separate.

[Native save](../mac/MK3LiveHost/NativeSynthEditor.swift#L1107) · [Pigments save](../mac/MK3LiveHost/PigmentsEditor.swift#L1526) · [Rebuild warning](../mac/MK3LiveHost/PigmentsEditor.swift#L1373)

## Turning the loop into a song

### 6. I just played the right phrase and reach for Capture

| Where I am | Pad tap | SHIFT + REC |
| --- | --- | --- |
| KEYBOARD | Play note | Capture MIDI |
| SCENE · Launcher | Launch clip | Toggle Arrangement recording |
| SCENE again · Patterns | Select clip | Toggle Arrangement recording |
| ARRANGER again · Sections | Jump to locator | Capture MIDI |

The SHIFT guide uses “Session” for all three grids. In the generated guide I got “⇧ Capture MIDI · Hold + empty pad: record clip · ⇧ record Arrangement” for a single REC button. The generic pad hint says “Launch clips” in Sections. Also, **SCENE** opens the launcher without switching Live's desktop view. Returning to Keys and pressing REC can still record on the timeline.

Generate the legend from the same page and workspace decisions as the controls. While SHIFT is down, put the exact REC action first. Reserve a persistent line for **REC → Bass / Scene 3** or **REC → Arrangement / bars 9–16**. Show **Select**, **Launch** or **Jump** over the grid. Keep **SELECT + pad** safe everywhere.

[Guide lookup](../mac/MK3LiveHost/main.swift#L1263) · [Legend](../mac/MK3LiveHost/ButtonGuide.swift) · [REC dispatch](../mac/MK3LiveHost/PageControls.swift#L598) · [Live view](../live/MK3Live/controller.py#L399)

### 7. I want drums for eight bars, then the whole band

I tried two-bar drums and eight-bar bass with the test Set in 4/4, including bass on a hidden track. I made the simulated tracks retain each copy, so the second write encountered the first one.

| Starting at bar 1, Patterns set to 8 bars | Result |
| --- | --- |
| D7 on drums | Four drum copies. Destination stays at bar 1. |
| Then D8 on the same row | “Destination occupied · Drums.” Bass stays out. |
| D8 alone on an empty timeline | Four drum copies and one bass copy. Destination moves to bar 9. |

The overlap check protects the intro. The missing action is **advance without copying**. Today, after D7, use **ARRANGER**, hold **PATTERN + right arrow**, then press **SCENE** for Launcher and **SCENE** again for Patterns. Reselect the row. Leaving the grid resets pad selection and bank. D8 advances the loop to the next section, so playback there can be silent even after a successful copy.

Add **Next 8 bars** on the Patterns page. Show **D7 Clip · stay**, **D8 Scene · advance**, the destination range and affected track count, including hidden tracks. After placement offer **Hear last**. Preserve the selected slot per track. Label copies as independent so later Session edits are predictable.

[Pattern controls](../live/MK3Live/song_pads.py) · [Overlap and advance](../live/MK3Live/arrangement.py#L360) · [Test Set](../Tests/test_song_pads.py)

### 8. I need one more chorus before the outro

Sections is a locator grid. **SHIFT + DUPLICATE** needs whole clips inside the loop and free space immediately after it. A synth clip crossing the boundary or an existing outro blocks the copy. Renaming the locator doesn't move the music.

Show the offending track and bar before copying. Offer **Copy to free bars** and a separately confirmed **Insert before Outro** with a preview of what moves. Preserve the current no-overwrite shortcut. For playback, show the selected section's duration and where the next jump lands.

[Section copy](../live/MK3Live/arrangement.py#L392) · [Locators](../live/MK3Live/song_pads.py#L130)

### 9. I release a shortcut in time with the beat

**SHIFT + DUPLICATE** decides whether to copy the section on release. Lift SHIFT a fraction earlier and the host asks to duplicate one clip instead. **SHIFT + EVENTS** has the same timing issue. A quick press can open the editor when I intended 50% quantize. In contrast, **SHIFT + REC** reads SHIFT at the initial press.

Remember which modifier was down at the start of each gesture. Keep release for distinguishing a tap from a hold. Test both release orders and preserve **DUPLICATE + GROUP**. Today, release SHIFT last.

[EVENTS release](../mac/MK3LiveHost/PageControls.swift#L355) · [DUPLICATE release](../mac/MK3LiveHost/PageControls.swift#L536)

## Three checks for the next hardware session

- **Sound** · Add bass without changing the chords. Assign an LFO, listen for four bars, blend A/B and save a copy. Check that the original patch and K8 parameter survive.
- **Recording** · Start in Arrangement, visit each grid and return to Keys. Predict the next REC and SHIFT + REC action from the displays alone, then verify the destination.
- **Song** · Build an eight-bar intro and full-band entry, listen back from bar 1, then extend the chorus. Count trips to the Mac, wrong launches and presses spent restoring the previous selection.

<details>
<summary>Reproduction tests for the two synth bugs</summary>

These two checks failed against the reviewed checkout. They use the existing NativeRig fixture and a temporary patch store. To rerun, place the snippet in `Tests/HostTests/MK3WorkflowProbeTests.swift` and run `swift test --filter MK3WorkflowProbeTests`. They should pass after the fixes.

```swift
import NativeSynthKit
import XCTest
@testable import ControlLink
@testable import MK3LiveHost
final class MK3WorkflowProbeTests: XCTestCase {
    func testRapidBack() {
        let rig = NativeRig()
        rig.editor.stepSection(1)
        let table = rig.index("Osc 1 Table")
        rig.options["p\(table)"] = ["Basic", "Glass", "Voices", "Noise"]
        rig.watch("Osc 1 Table", norm: 1.0 / 3, text: "Glass")
        rig.push()
        rig.editor.d8(shift: false)
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        rig.sent.removeAll()
        rig.editor.menuMove(1)
        rig.advance(0.08)
        rig.editor.menuBack()
        rig.advance(0.20)
        XCTAssertEqual(rig.pairs(rig.last("synth.set")), [[Double(table), 1.0 / 3]])
    }
    func testChangeDuringName() throws {
        let rig = NativeRig()
        var callback: ((String?) -> Void)?
        rig.editor.askName = { _, answer in callback = answer }
        rig.editor.save()
        let other = NativeRig(cls:"Drift",id:2,track:"Bass")
        rig.device = other.device
        rig.names = other.names
        rig.values = other.values
        rig.push()
        callback?("Glass Keys")
        rig.settleReads()
        XCTAssertFalse(rig.editor.store.exists("Drift",name:"Glass Keys"))
    }
}
```
</details>
