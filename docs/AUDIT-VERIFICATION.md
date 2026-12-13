# Host and Remote Script audit

## What the original report got right

| Area | Finding and change |
| --- | --- |
| Sound editors | The native editor could wait indefinitely for a lost read. Both editors now use a serialized queue with a four-second deadline per chunk. They share flash messages, A/B storage, 60 ms blend scheduling, navigation with 16 saved places, signed modulation display and fractional steps. Device-specific patch formats and modulation models stay separate. |
| Editor boundaries | Both editors use the same touch result and view types. The host gets guide names and command routing from the editor. The native launcher owns its own selection and navigation. Pigments tracks indexing explicitly. Page reception updates persistent row values, so rendering a view no longer commits a different page's rows. |
| Hardware and controls | Page and performance pads shared the same HID onset and release rules. They now use separate instances of one debounce implementation, preserving the performance lock and the main-queue page path. Knob accumulation, calibration lookup, waveform loading and default paths have shared implementations. |
| Host lifecycle | Connection state now resets as one value. Setup, button priorities, face selection, LED composition and display submission have separate handlers. Page routing uses typed modes and compares feedback state. The host no longer renders invisible previews or stores menu availability in an unused button. |
| Panel rendering | Screen renderers, drawing primitives, comparisons and playhead updates now live in separate files. Dials and screen-button labels share drawing code. Panel comparisons use equality on the data visible to each display and handle moving playheads separately. |
| Bridge | An explicit null pad mode left the previous value in place. Deltas now distinguish a missing field from a cleared field. The host falls back to Drum when cleared. A single exhaustive field switch applies changes. Legacy dictionary callbacks were removed. |
| Live objects | Shared helpers handle stale references, undo groups, parameter reads, touch expiration, MIDI routing, clip targeting, bounds and Arrangement clip creation. The two Live-side editor controllers share focus, parameter banks, bulk operations and replacement callbacks. |
| Command dispatch | Transport routes commands by domain and returns a result with feedback. Session cleanup belongs to the components that hold the state. Studio separates workspace edits and validation. Browser commands resolve the current selection without rendering a snapshot. Deferred loading and rollback live in a separate module. Pages and Transport share one looper. |
| Resources | The two parameter fixtures were identical. The extractor and generator now use the test fixture. The app ships generated layouts. The ordered synth catalog and Pigments mapping live in one JSON file shared by the script and build tools. The layout check also detects stale generated output. |

## Qualifications and behavior choices

- The bridge's second JSON parse ran only when legacy observers were registered. Production already used typed callbacks.
- The browser deliberately reserves its screen buttons while Note Repeat is latched. Its labels, LEDs and input routing continue to agree.
- The 61 Pigments export entries and 60 bank keys are compatible. Voice Pan occupies slot 12 and has no bank shortcut. Keeping that slot prevents all later assignments from shifting.
- Choosing a track with auto-arm and explicitly running Make Playable have different routing effects. The shared helper preserves those differences. Auto-arm keeps an existing input route and arms exclusively across eligible MIDI tracks. Make Playable sets the MK3 input and disarms competing receivers.
- Both editors use a fine modulation increment of 0.0025 and show zero as +0%. Previously the editors disagreed.
- The original import cycles linked Events with Step, Pages with ArrangePage, and Studio with ClipView. Shared note helpers, parameter handling and clip targeting break those cycles.

## Additional findings covered by regression tests

- Losing device focus cancels queued reads and unfinished Pigments preparation. A replacement already sent to Live can itself change focus, so the editor still listens for its matching status. Retry dispatch checks the original target. Tests cover cancelling the next rebuild after success, failure, rejection and timeout.
- Backing out of a native audition restores the last committed choice even when the cursor has already returned to it and the delayed preview is still pending. Temporarily leaving the device page preserves stored native snapshots.
- A saved patch named Init could trigger the launcher's default action. Selection now carries a distinct action and patch name.
- The native ID cache could grow to 65 entries and evict a recently revisited device. It keeps the 64 most recently resolved devices.
- A stale replacement callback could finish a newer request that reused the same token. Completion checks the request's identity.
- Duplicate command IDs lost feedback and retry information. Replays return the cached outcome without repeating the edit.
- Step and Pattern can show the first four knobs on the right display. Narrow Arrangement can show the second four on the left. The comparisons now account for these layouts.
- A resize could stall without display ticks. The window test checks the final geometry. A separate test replaces an animated transition with an immediate jump and checks that the earlier deadline leaves the new state intact.
- Reconnecting clears stale pad mode, volume, gesture and track state. The Session scene shortcut also has a test that exercises the shared looper during scene placement.

## Follow-up review

- The left display now ignores right-side transport text and tempo changes during playhead movement. Playing and recording still affect playhead color. Tests check partial updates and compare retained frames with fully rendered frames. They do not measure a sustained hardware frame rate.
- An unchanged SHIFT legend hides incoming meter and drum changes. Opening New synth dismisses held or pinned modifier menus, and the launcher owns its displayed buttons and encoder until closed. Editor callbacks during button handling share the final refresh.
- Expired pad timers remove their own pending entry. The performance gate is initialized before the input path can run. Reconnect resets the note repeater's clock, tempo and arp state, along with the script's section selection and pending notice.
- A refused auto-arm routing adjustment leaves the requested track armed. Explicit setup reports routing failure. Stale scene and parent references stop contributing invalid targets. A failed command clears previous feedback. Studio distinguishes validation prompts from unexpected Live exceptions.

## Verification scope

The Python tests use simulated Live objects. Swift tests exercise the local bridge, AppKit, panel drawing, editor scheduling and offline pad processing. The MK3Kit tests run separately. These checks do not establish behavior on a physical controller or inside a running Ableton Set.
