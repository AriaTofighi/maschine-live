# MK3 Live display UI audit (LLM UI smells)

Audit of what MK3 Live draws on the MK3's two 480 × 272 displays, checked against the `llm-ui-smells` skill
(`~/.agents/skills/llm-ui-smells/SKILL.md`). It also briefly covers the desktop Guide copy.

**Method.** I read the whole renderer ([PanelFace.swift](../mac/PanelKit/PanelFace.swift)) and the Remote Script
code that supplies labels, footers and toasts. I then rendered 18 representative scenes through the real
`PanelFace.render()` path, with left and right displays side by side, into [docs/ui-audit/before/](ui-audit/before/). The page
data was hand-built from the Python page builders, so a few labels are approximate. The layout, colours and
truncation are the real output.

## Status: fixed

Everything below has been addressed. [docs/ui-audit/gallery.html](ui-audit/gallery.html) shows every changed scene
before and after, side by side: [before/](ui-audit/before/) is rendered from the code just before the fixes and
[after/](ui-audit/after/) from the fixed code, with the same scenes and each version's own script and host text.

| # | What changed |
|---|---|
| A1 | Status tokens claim room in priority order; the lowest-priority ones drop off. `Session!` is now `Back to Arrangement`, Live's own name for it. |
| A2 | Cue names win the ruler in Arrange and the loop editor; a bar number that would collide is skipped. |
| A3 | The Device page draws `footer` in amber on the right title line, in place of the chain. The script's text is now `Set up Pigments: right-click it › Save as Default Configuration`. |
| A4 | A long toast wraps onto a second line instead of losing its end. The Pigments rebuild/apply messages lead with the action (`D8 again to …`). |
| A5 | Keys and Chords show `Arp latched` on the right display, replacing the permanent `Hold notes to arpeggiate` hint. In Drum mode the pads never arpeggiate, and the Latch button already lights, so the original scenario doesn't occur there. |
| A6 | SHIFT legend rows wrap at their `·` clauses (12 pt, 13 rows per display); an entry never splits across displays. |
| B | Loop editor: pill row, `Knob 1–4` captions and the `Replace` title detail removed; Position shows the span (`5–8`); Replace/Layer/Punch left out of the status line there (D6/D7 show them); the length detail hides when its D1–D4 button is lit. Device: the status line drops `Locked` on the Device page, and the chain only draws when there's more than one device. No-rack screen: the status line drops the repeated track name, and `Knobs: Pad` no longer appears (D5 stays dark) on a track without a Drum Rack. Mixer: M/S/R are drawn only when on. Drum mode keeps the pad name on the right: it is the one big focus readout, and the script doesn't send the pad's device yet. |
| C | Permanent hints removed from the loop editor, the no-rack screen and the volume screen; the loop editor's controls moved into the Arrangement PATTERN legend entry. Browser hides `.adg` / `.adv` / `.amxd` / `.alc`. Arrange buttons read `Wide` (lit when on), `4 rows` / `6 rows`, `◀ Arrangement`. Guide copy rewritten. The Pigments filter-label mismatch was an artifact of my fixture: the host already sends `Any type` / `Any character` / `Any bank`, so nothing changed there. |
| D | Knob and loop-editor cards fill only while touched, and missing parameters draw nothing. The Pigments comment is plain wrapped text with no box unless a waveform is shown. Eyebrows removed (`Selected track`, `Pad ·`, `Drum Rack`, `Buttons on this page`). Drum pads show the note only on empty pads. |
| E | Kept as it was, by preference: both displays show `Maschine Live / Waiting for Live`. Its background is now a choice (View › Waiting Screen Background, or right-click either on-screen display): None, the default animation, or any image or GIF. |

## Verdict

The displays are mostly free of LLM-style slop. The palette is grounded: neutral greys, and colour used only for
Live's meaning (track and clip colours, green for play, red for record, amber for mute, blue for solo). There are
no gradients, emoji, purple accents or pulsing badges. Mixer, Session, Browser and Step read like hardware.

The real problems fall into three groups:

1. **Information loss.** Important state or instructions get dropped or truncated while less important text stays.
   This is the most serious group. See section A.
2. **Repeated state and permanent help text.** The same fact appears two or three times, and how-to sentences stay
   on screen all the time (smells 3 and 7).
3. **Cards and eyebrows.** Every value sits in a rounded card, and small grey labels sit above values that already
   explain themselves (smells 1 and 5).

---

## A. Functional UX defects (fix first)

| # | Problem | Where | Evidence |
|---|---|---|---|
| A1 | **The right status line drops its most important tokens first.** Tokens are appended in priority order (`Session!`, `Replace`, `Punch`, `Capture`, `Metronome`, `Auto-arm`, `Locked`, `Strip`) but laid out from the right in reverse. When space runs out, the loop `break`s on the high-priority ones. With several states on, the arranger override warning and Replace/Punch disappear while `Strip: Mod` stays. | [PanelFace.swift:376-395](../mac/PanelKit/PanelFace.swift:376) | `18-busy-status.png` |
| A2 | **Cue names overlap the bar numbers**, giving `1Intro`, `9Verse` and `25horus`. Both are drawn at the same baseline (49 / 92) with only 2–4 px offset. | Arrange [:1268-1278](../mac/PanelKit/PanelFace.swift:1268); Pattern HUD [:1366-1391](../mac/PanelKit/PanelFace.swift:1366) | `12-arrange.png`, `13-pattern-hud.png` |
| A3 | **The Device page footer is never drawn.** `pages.py` sends `"Unconfigured VST3 · Right-click Pigments -> Save as Default Config"`, but the `Device` branch draws only the title and chain. Only `Channel` panel 1 draws `footer`. The one message that explains why Pigments shows dead macros never reaches the user. | [PanelFace.swift:807-826](../mac/PanelKit/PanelFace.swift:807), [pages.py:409](../live/MK3Live/pages.py:409) | `05-device-pigments-unconfigured.png` |
| A4 | **Toasts truncate and lose the instruction**: `Rebuilds from Init · edits made in Pigments' window are lost · D8 a…`. The toast gets about 65 characters on one line. Several Pigments and Drift toasts are longer, and the action (`D8 again`) comes last. | [PanelFace.swift:364-368](../mac/PanelKit/PanelFace.swift:364); e.g. [PigmentsEditor.swift:956](../mac/MK3LiveHost/PigmentsEditor.swift:956), `:1375`, `:1437` | `15-toast.png` |
| A5 | **A latched arpeggiator is invisible in Drum mode.** In arp mode the right-hand buttons become `Triplet / Up / Down / Up & down`, which drops the `Latch` slot. The latch text (`Arp 1/16 latched`) lives in the left status line, and the `.drums` face never draws a status line. | [PanelFace.swift:400-410](../mac/PanelKit/PanelFace.swift:400), [:664-669](../mac/PanelKit/PanelFace.swift:664) | `17-note-repeat-arp.png` |
| A6 | **SHIFT legend rows truncate.** Most action strings hold two or three clauses joined by `·`. In a 334 px column they end mid-word: `Edit the sound the pads play. Tou…`, `VOLUME · SWIN…`. | [PanelFace.swift:721-730](../mac/PanelKit/PanelFace.swift:721), [ButtonGuide.swift:151](../mac/MK3LiveHost/ButtonGuide.swift:151) | `16-shift-legend.png` |

**Fixes**
- A1: lay tokens out by priority, so high-priority ones get space first and the low-priority ones get dropped.
  Alternatively, cap the line at the top 2–3 states.
- A2: put cue names on their own lane (e.g. a 10 px strip above the ruler), or skip the bar number whenever a cue
  lands on that bar.
- A3: draw `page.footer` on Device panel 0 (or 1) whenever it is non-empty, in amber, since it is a warning.
  Shorten it to something like `Pigments isn't set up · see Mac`, and put the full steps in the desktop window.
- A4: put the action first and keep each toast under about 55 characters, e.g. `D8 again to rebuild · Pigments-window
  edits are lost`. Alternatively, allow two lines when the toast is long.
- A5: when arp and latch are both on, show `Latched` as the title detail on the right display, or keep a `Latch`
  button and move `Up & down` behind a second press.
- A6: one clause per line. Show the SHIFT behaviour as its own row, or shorten actions to verbs (`Fine adjust`,
  `Bank ◀ ▶`).

---

## B. Repeated state and normal-state badges (smell 3)

The skill says to badge exceptional states only. Several screens show the same normal state two or three times.

- **Pattern HUD, right display** (`13-pattern-hud.png`):
  - `Replace` appears 3 times: title detail, the `REC: Replace` pill, and the status token.
  - `Loop: On` repeats the left title `Loop · Bars 5–8`.
  - `Punch: Off` is a pill for the default state.
  - The `Position` and `Start` cards both say `Bar 5`.
  - The `4 bars` title detail repeats the highlighted `4 bars` button.

  → Drop the pill row, show `Punch` only when it is on, and remove one of Position/Start. See
  [PanelFace.swift:1399-1431](../mac/PanelKit/PanelFace.swift:1399).
- **Device**: the device name appears both as the left title (`Operator`) and as the bold first item of the right
  chain. `Locked` appears both as the title detail and as the status token. → Keep the chain and drop the title, or
  vice versa. Show `Locked` in one place.
- **Drum mode**: the selected pad's name appears on the left grid (white pad) and again at 36 pt on the right.
  The right display could use that space for something the left doesn't show, such as the pad's device or chain
  and its sound knobs.
- **No-rack screen** (`03-norack.png`): `2-Bass` appears at 34 pt and again in the status bar directly below.
  `Knobs: Kit` showed on a track with no Drum Rack in my fixture, so check that `knobScope` is nil there.
- **Mixer**: the dim `M S R` letters are drawn on all 8 strips even when off. Consider drawing only the lit ones.
  This is lower priority: they also show where the flag will appear.

## C. Permanent help text and copy (smells 2 and 7)

How-to sentences stay on screen all the time. The SHIFT legend and the desktop Guide already exist for that job.

| Text | Where | Suggestion |
|---|---|---|
| `Encoder: slide loop · ◀ ▶: section · Push: fit clip` | [PanelFace.swift:1397](../mac/PanelKit/PanelFace.swift:1397) | Move to the SHIFT legend |
| `SHIFT + Knob: beats · ◀ ▶: section · Push: fit clip` | [:1430](../mac/PanelKit/PanelFace.swift:1430) | Same |
| `Knobs edit the instrument · VOLUME + encoder sets volume` | [:638](../mac/PanelKit/PanelFace.swift:638) | Remove, or show the instrument name |
| `No Drum Rack on this track. Pads play notes.` | [:631](../mac/PanelKit/PanelFace.swift:631) | `No Drum Rack` as the title detail is enough |
| `Knob 1` … `Knob 4` under each HUD card | [:1415](../mac/PanelKit/PanelFace.swift:1415) | Remove. The cards already sit under their knobs |
| `.adg` / `.adv` file extensions in the browser list and title | Browser rows from `browser.py` | Strip extensions. Live's own browser hides them |
| `Session!` | [:378](../mac/PanelKit/PanelFace.swift:378) | `Back to Arrangement` or `Session override`, without the exclamation mark |
| `6 Trk`, `Back to Arr`, `Wide` / `Split` (action or state?) | [arrange_page.py:190-192](../live/MK3Live/arrange_page.py:190) | `6 rows`, `◀ Arrangement` (`Back to Arrangement` is too wide for 100 px at 13 pt), and a consistent verb such as `Widen` / `Split` |
| Filter buttons `Type: All` vs `Character` vs `Bank` | Pigments browser [:1063](../mac/PanelKit/PanelFace.swift:1063) | Use one pattern: either all show the value (`Character: All`) or none do |

**Desktop Guide copy** ([Guide.swift:12-31](../mac/MK3LiveHost/Guide.swift:12)) has the clearest leakage and marketing tone:
- `Curated Ableton Push banks and 8-bank Pigments mapping` describes how it is built, not what the user does. →
  `Knobs follow Live's banks for each device. D1–D8 pick a bank; push the encoder to open a Rack.`
- `…all Arturia Pigments NKS presets… with instant audio previews and 1-press loading` → `Browse Live's Places or
  Pigments presets by Type, Character and Bank. Preview, then Load.`
- `Dedicated selected-track strip` → `The selected track's volume, pan, sends, cue and master on Knobs 1–8.`

## D. Containers and eyebrows (smells 1 and 5)

- **Card on every knob**: each of the 8 knob slots is a 112 × 176 filled rounded card, whether or not it is touched
  ([PanelFace.swift:426-427](../mac/PanelKit/PanelFace.swift:426)). The 120 px column spacing and the dial already
  separate the slots. Consider a flat background with the card fill **only when touched**. Touch then becomes the
  one thing that changes, which is the "motivated move" the skill describes.
- **Empty cards for missing parameters**: a 4-parameter device draws four blank cards on the right display
  (`05-…png`). Draw nothing there, or use the space for the chain.
- **Card around a single sentence**: the Pigments browser shows a preset comment as small grey text centred in a
  472 × 76 box ([:1081-1086](../mac/PanelKit/PanelFace.swift:1081)). Without a waveform, show the comment as body
  text with no box.
- **Eyebrows**: `Selected track` above the track name, `Pad · C♯1 (37)` above the pad name, `Maschine Live` above
  `Waiting for Live`, and `Buttons on this page · ⇧ = with SHIFT`. `Pad · C♯1 (37)` carries real data, so keep the
  note and drop `Pad ·`. The others can go.
- **Drum pad sub-line `13 · C2` on all 16 pads**: the pad number repeats the physical layout, and the note matters
  mostly when building a kit. Show the note only on the selected pad (it is already on the right display) or only
  on empty pads. The grid then reads as names.

## E. Waiting screen

Both displays show the same `Maschine Live / Waiting for Live`. The right display could carry the fix step instead,
for example `In Live: Settings › Link, Tempo & MIDI › Control Surface: MK3Live`. That repeats the first line of
the Guide's "Get started". The animation is motivated, because it marks an in-progress wait, so keep it.

## What already passes

- The palette and colour rules are written down at the top of `PanelFace` and followed: colour always carries Live
  meaning, and the one accent is the selected track's colour.
- There is no decoration for its own sake: no gradients, glows, emoji or pulsing indicators on the displays. The
  desktop faceplate's glow imitates the real key backlight, so it is motivated.
- Mixer, Session and Browser lists: tight, legible, with state shown by colour and glyph (▶ ● ▷) rather than badges.
- Status line principle "only states that are switched on are named" (`drawStatus` doc comment) is the right rule.
  B shows where other screens don't follow it yet.

## Suggested order of work

1. A1, A2, A3: small, contained changes in `PanelFace.swift` that restore missing information.
2. A4 and C: copy pass over toasts, Arrange labels and the Guide. This only edits strings.
3. B: remove duplicated state from the Pattern HUD and the Device header.
4. D: try "card only when touched" on the Device and Step knob rows. Compare on hardware before rolling it out to
   Mixer and the Pigments tiles.
5. A5, A6: arp latch visibility and the legend rewrite.
