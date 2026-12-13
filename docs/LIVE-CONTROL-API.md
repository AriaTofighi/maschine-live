# Extending MK3Live control on macOS

Investigation on Live 12 Suite 12.4.5 (2026-08-19_225ce5e356). The general client API remains a proposal. The MK3 controls in the [guide](../README.md) use the existing bridge directly.

## Implementation and test results

The Remote Script writes `~/Library/Application Support/MK3Live/live-api-<version>.json` at startup. Live 12.4.5 reported 134 class paths with no collection errors. The file describes public class dictionary entries, inherited members, nested classes, property setters and available documentation. It omits module functions and dynamic instance attributes. It contains no Set contents. A class member does not guarantee that an operation is supported for a particular object.

- **Track order.** The inventory exposes Track.is_part_of_selection, is_foldable and is_grouped. It contains no Song.move_track. With a track title focused in Arrangement, Cmd + Down moved the second MIDI track to position three and Cmd + Up restored it. Escape switched between the timeline and the selected header. A second trial paired the Remote Script preflight with a keyboard move of the first instrument track. Python verified the exact object order and one Undo restored the original order. The host sends at most one move, requires macOS Accessibility permission and checks foreground PID and the indexed header. Verification compares the whole Python track order with the proposed permutation. The user confirmed that reordering tracks from the MK3 works in Live. Moves deliberately stop at playback, multiple selection, groups and uncertain focus.
- **Arrangement editing.** SHIFT + D8 on Arrange copies the entire loop section to the stopped playhead. A real trial retained a clip at beats 0–5.133 and created the second at beats 16–21.133. This does not insert time. The binding metadata marks start_time and end_time read-only on Clip.
- **Automation.** Clip.automation_envelope explicitly excludes Arrangement clips. The new real-time pass drives one continuous parameter in a gesture during an existing armed recording. A silent test on Track Volume replayed a rising curve from about −24 dB to −8 dB after recording stopped. Timer sampling, resolution, tempo and Live’s own recorded-envelope behavior affect the result. Arbitrary offline breakpoint placement on Arrangement tracks remains unresolved.
- **Next research.** Envelope exposes events_in_range, create_event and delete_events_in_range. Test these on disposable Session envelopes before adapting the existing step editor. For Arrangement, test selecting the brace contents (Cmd + Shift + L) and verifying the exact range and tracks before enabling structural edits. Full Browser integration is deferred.

## What works and what needs testing

| Operation | Evidence | Implementation choice |
| --- | --- | --- |
| Delete an ordinary track | [Song](https://docs.cycling74.com/apiref/lom/song/) documents delete_track. [PageControls](../mac/MK3LiveHost/PageControls.swift) sends track.delete for ERASE + GROUP A–H. [Transport](../live/MK3Live/controller.py) resolves a banked visible track to its index in song.tracks and protects the last track. | Keep this Python path. Give external clients a stable target independent of the hardware bank. Treat return tracks separately via delete_return_track. |
| Move a track | No documented Song.move_track or matching name in the controller sample. [Live's Session shortcuts](https://www.ableton.com/en/live-manual/12/live-keyboard-shortcuts/) include Cmd + Left/Right on a selected track. | The implemented path uses Arrangement headers. See test results above. |
| Show, hide, focus, scroll the Browser | [Application.View](https://docs.cycling74.com/apiref/lom/application_view/) documents these operations for Browser. This reference describes the Max interface. | Probe the corresponding Python application.view methods and argument types. Check visibility after execution. toggle_browse can activate hot-swap and is unsuitable as a visibility toggle. |
| Find, audition and load library items | [Places](../live/MK3Live/browser.py) already traverses categories and folders, previews and loads items and checks device changes. | Keep library operations independent of the desktop selection. Never infer a load target from a result name alone. |
| Search the visible left panel | Verified on the running app through macOS Accessibility (AX). | Expose a separate desktop Browser API. Search is scoped to the active sidebar and filters. |
| Split a clip or duplicate time | MK3Live startup log recorded Clip.split=0 and Song.duplicate_time=0. Live documents Cmd + E and Cmd + Shift + D in the relevant editing contexts. | Require exact temporal selection and focus readback before any shortcut. [duplicate_section](../live/MK3Live/arrangement.py) copies into free space, which has different semantics from inserting time. |

## Browser experiment

The running app exposed a ContentBrowser container, Browser Sidebar outline, Filters with individual Filter Selector values, history buttons, and a Browser Content Pane outline with named rows. The search field had identifier `ContentBrowser.KeywordEditorSplitter.BrowserToolbar.SearchField`. Setting its value directly to `808 Core Kit` changed Drums from 1,001 items to 5. Clearing it restored 1,001. Escape focused a result. Option + 2 returned to the original Arrangement timeline and track. No item was loaded. Search may leave a result selected or change Browser history.

For Swift, resolve the field inside the Live window on each request, check that its value is writable, set it and verify both query and results. Wait for results to settle with a deadline. Expire row handles on query, filter or sidebar changes. Read only requested rows. Keep the query visible on an explicit search. Treat sidebar selection, filter edits and history traversal as separate capabilities pending write tests. MK3Live needs its own Accessibility access for this path. The successful test used the computer-use client.

## Proposed client contract

Expose a local, user-only socket in the host. Keep the authenticated [LiveBridge](../mac/ControlLink/LiveBridge.swift) connection under host ownership. Translate named operations into allowlisted commands. Keep Live object accesses on the Remote Script owner thread and AX waits off the controller and audio paths.

```python
# Proposed Python client
snapshot = live.tracks.list()
live.tracks.move_before(snapshot[3].id, snapshot[1].id, revision=snapshot.revision, allow_ui=True)
results = live.browser.panel.search("808 Core Kit", scope="Drums", allow_ui=True)
```

- Issue opaque IDs scoped to the current Set and bridge session. Retain the corresponding Live object references in Python while valid. Invalidate on disappearance or reconnect. Names can repeat and AX IDs such as ArrangementView.Track[0].TitleBar.TitleBarEditField identify positions.
- Report availability, backend, UI requirements and last verified build via capabilities(). Default to background-safe operations. Require explicit UI opt-in for focus changes and visible searches. Recheck foreground app, window, modal state and target before sending keys.
- Serialize structural edits. Include request ID, expected track order revision and timeout. Reject stale targets. Cache results by request ID within a session. If a reply is lost, re-read state before retrying. Report partial changes and the observed order. Never blindly undo another edit.
- Keep ordinary track deletion, group deletion and return deletion separate. Revalidate the last ordinary track, group descendants, recording state and expected identity before deleting. Check membership afterwards.

## Proposed multi-position integration test for move_before

1. In a disposable Set create four top-level tracks A B C D. Record track handles, routing, devices, clips, selection and group parents. Use a duplicate name in a second run.
2. Probe Song and Track for move or reorder operations using class metadata and instance member names. If no validated direct route exists, require Live foreground, Session View, exactly one selected track and verified title focus. Reject groups, returns, multi-selection and recording in the first version.
3. Move D before B. Send one Cmd + Left, then expect A B D C from song.tracks. Only then send the second and expect A D B C. Abort on timeout, lost focus, unexpected selection or an unrelated edit. Report the last confirmed order. Test moving right and adjacent no-ops as well.
4. Check original object identity, routing and contents. Measure Undo granularity and restore the fixture. Avoid duplicate/delete emulation because replacing a track risks breaking references.

## Repeatable discovery

Run from the repository root on a trusted local installation.

```sh
python3 -B scripts/audit-live-api.py delete_track move_track reorder_track move_device
python3 -B -m unittest discover -s Tests -p test_track_delete_and_rows.py
```

The audit reads CPython 3.11 name tables with the existing offline reader. It does not import Ableton code. Across 478 files in ableton, _Framework, Push, Push2 and pushbase, two code objects referenced delete_track, nine referenced move_device and none referenced move_track or reorder_track. Even scroll_view had zero hits despite its Max documentation. These are discovery leads only.

Compare the [startup inventory](../live/MK3Live/api_inventory.py) against the previous version after updates. Separate presence, successful invocation and verified effect. Existing logs already show Track.take_lanes, Track.create_audio_clip, Clip.automation_envelope and Sample.move_slice present.

For harder gaps, record an idle baseline and one manual action at a time on a fixture. Timestamp Python listener events, AX focus and value changes, and before/after snapshots on a common monotonic clock. Compare saved Set copies for persistent changes, using the bundled App-Resources/Schema/12.0_12402.txt as a vocabulary guide. Repeat after Undo and after reopening. Browser focus and queries need UI observation because Set data alone cannot establish those transitions.

If timing remains unclear, correlate macOS Instruments Time Profiler and Allocations samples with the action intervals, where profiling is available. Sampled execution and allocation differences can locate work but cannot establish a callable interface, thread ownership or undo semantics. No native tracing was performed. Keep private memory offsets and internal function calls out of the production control path. Mark operations without a verifiable route unsupported on that build.
