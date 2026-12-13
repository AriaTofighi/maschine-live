"""Deferred browser loads and device replacement."""
import time

from .interop import LIVE_ERRORS, owner_track, same, undo_step
from .pigments import pick_replacement

UNCONFIRMED_POLL = 0.12   # Seconds between device checks while a load is unconfirmed (Live's main thread).

# A freshly written preset that Live's browser hasn't picked up yet. The host retries the load.
NOT_INDEXED = "Waiting for Live to index the preset"


class PresetLoading:
    """Load and verify devices, including deferred swaps and rollback."""

    def reset_loads(self):
        self.pending_load = self.unconfirmed_load = self.load_notice = None
        self._notice_seq = 0

    def _log(self, msg):
        if callable(self.log):
            try:
                self.log("MK3Live browser: " + msg)
            except Exception:
                pass

    def _emit_notice(self, text):
        self.status = text
        self._notice_seq += 1
        self.load_notice = dict(id=self._notice_seq, text=text)

    def _is_hotswap_active(self, browser):
        try:
            if getattr(browser, "hotswap_target", None) is not None:
                return True
        except LIVE_ERRORS:
            return True  # Cannot confirm it is safe to load.
        if self.application is not None:
            try:
                app_view = getattr(self.application(), "view", None)
                if getattr(app_view, "browse_mode", False):
                    return True
            except (AttributeError, RuntimeError, TypeError):
                pass
        return False

    def _exit_hotswap(self, browser, song, track):
        """Clear Live's read-only hotswap_target / browse_mode without leaving selection on another track."""
        if not self._is_hotswap_active(browser):
            return True
        if self.application is None:
            return False
        try:
            app_view = getattr(self.application(), "view", None)
            toggle = getattr(app_view, "toggle_browse", None)
            target = getattr(browser, "hotswap_target", None)
        except LIVE_ERRORS:
            return False
        if not callable(toggle):
            return False
        try:
            toggle()
        except (AttributeError, RuntimeError, TypeError):
            pass
        if not self._is_hotswap_active(browser):
            return True
        # Hot-Swap can belong to a device on another track (e.g. Track A while empty Track B is selected).
        # Temporarily focus the hot-swap target to exit Hot-Swap, then restore `track`.
        owner = owner_track(target, song) if target is not None else None
        if owner is not None:
            try:
                song.view.selected_track = owner
                select_dev = getattr(song.view, "select_device", None)
                if callable(select_dev):
                    try:
                        select_dev(target)
                    except (AttributeError, RuntimeError, TypeError):
                        pass
                toggle()
            except (AttributeError, RuntimeError, TypeError):
                pass
            finally:
                try:
                    song.view.selected_track = track
                except (AttributeError, RuntimeError, TypeError):
                    pass
        return not self._is_hotswap_active(browser)

    def _focus_track_for_load(self, song, track):
        """Re-assert track, slot, and Device Chain focus so Live's load_item lands on `track`."""
        try:
            song.view.selected_track = track
        except (AttributeError, RuntimeError, TypeError):
            pass
        try:
            scenes = list(getattr(song, "scenes", ()) or ())
            scene = getattr(song.view, "selected_scene", None)
            slots = getattr(track, "clip_slots", ()) or ()
            if scene in scenes:
                scene_idx = scenes.index(scene)
                if scene_idx < len(slots):
                    song.view.highlighted_clip_slot = slots[scene_idx]
        except LIVE_ERRORS:
            pass
        if self.application is not None:
            app_view = getattr(self.application(), "view", None)
            for method in ("show_view", "focus_view"):
                fn = getattr(app_view, method, None)
                if callable(fn):
                    try:
                        fn("Detail/DeviceChain")
                    except (AttributeError, RuntimeError, TypeError):
                        pass

    @staticmethod
    def _other_track_devices(song, track):
        out = []
        for other in getattr(song, "tracks", ()) or ():
            if other == track:
                continue
            try:
                out.append((other, tuple(getattr(other, "devices", ()) or ())))
            except (AttributeError, RuntimeError, TypeError):
                continue
        return out

    @staticmethod
    def _misdirected_track(snapshots):
        for other, before in snapshots:
            try:
                if tuple(getattr(other, "devices", ()) or ()) != before:
                    return other
            except (AttributeError, RuntimeError, TypeError):
                continue
        return None

    def _view_diag(self, browser, song):
        app_view = getattr(self.application(), "view", None) if self.application is not None else None
        is_vis = getattr(app_view, "is_view_visible", None)
        dc = is_vis("Detail/DeviceChain") if callable(is_vis) else "?"
        cl = is_vis("Detail/Clip") if callable(is_vis) else "?"
        bm = getattr(app_view, "browse_mode", "?") if app_view is not None else "?"
        hs = getattr(browser, "hotswap_target", None)
        hs_name = getattr(hs, "name", type(hs).__name__) if hs is not None else None
        sel = getattr(getattr(song, "view", None), "selected_track", None)
        return "sel=%r hs=%r bm=%r devChain=%r clipView=%r" % (getattr(sel, "name", None), hs_name, bm, dc, cl)

    def complete(self, replace, ok, message, new=None):
        """Report a replacing load's outcome to its owner exactly once."""
        if not replace or replace.get("done"):
            return
        replace["done"] = True
        callback = replace.get("on_done")
        if callable(callback):
            try:
                callback(ok, message, new)
            except Exception as err:
                self._log("on_done error: %r" % err)

    def _abort(self, text, replace=None):
        self._emit_notice(text)
        self.complete(replace, False, text)
        return False

    def _restore_selection(self, song, replace, track):
        """Give the user back the track a LOCKed rebuild borrowed, unless they moved away meanwhile."""
        previous = replace.get("restore_track") if replace else None
        if previous is None or replace.get("restored"):
            return
        replace["restored"] = True
        try:
            if same(getattr(song.view, "selected_track", None), track) and not same(previous, track):
                song.view.selected_track = previous
                slot = replace.get("restore_slot")
                if slot is not None:
                    song.view.highlighted_clip_slot = slot
        except LIVE_ERRORS:
            pass

    @staticmethod
    def _fingerprint(device):
        """What a device looks like (class, name, chain names, Live's object pointer): Live can replace an instrument in
        place behind a wrapper that still compares equal to the old one, so identity alone can't tell the new device from
        the old. Name and chains alone can't either when a fresh `Wavetable` replaces a `Wavetable`; `_live_ptr` can."""
        try:
            chains = tuple(str(getattr(c, "name", "") or "") for c in (getattr(device, "chains", None) or ()))
            return (str(getattr(device, "class_name", "") or ""), str(getattr(device, "name", "") or ""), chains,
                    getattr(device, "_live_ptr", None))
        except LIVE_ERRORS:
            return None

    @classmethod
    def _new_device(cls, before, after, before_prints=None):
        added = [d for d in after if not any(same(d, b) for b in before)]
        if added:
            return added[-1]
        if before_prints is not None and len(after) == len(before_prints):
            changed = [d for d, was in zip(after, before_prints) if cls._fingerprint(d) != was]
            if len(changed) == 1:
                return changed[0]    # Replaced in place: same slot, a different device.
        return None

    @staticmethod
    def _undo(song):
        try:
            if getattr(song, "can_undo", True) is not False and callable(getattr(song, "undo", None)):
                song.undo()
                return True
        except LIVE_ERRORS:
            pass
        return False

    def _prepare_swap(self, track, old):
        """Before `load_item`: note whether `old` was selected and let go of it (gestures, LOCK), since Live may
        replace it in place during the load and leave nothing to ask afterwards."""
        try:
            was_selected = same(getattr(getattr(track, "view", None), "selected_device", None), old)
        except LIVE_ERRORS:
            was_selected = False
        state = self.swapper.swap_prepare(old) if self.swapper is not None else None
        return was_selected, state

    @staticmethod
    def _rename(device, replace):
        name = replace.get("rack_name") if replace else None
        if name and device is not None:
            try:
                device.name = name
            except LIVE_ERRORS:
                pass    # Best effort: the Rack keeps the name Live gave it (the .adg's file name).

    def _swap_in(self, song, track, new, old, old_index, replace, prepared, old_print=None):
        """Put `new` in `old`'s slot, name it and remove `old`. Returns a note when the position wasn't kept.

        A MIDI track holds one instrument, so Live may already have replaced `old` in place during the load;
        then there is nothing to delete. Raises RuntimeError only when `old` is still there and can't be
        removed, so the caller undoes the step.
        """
        was_selected, state = prepared
        note = ""

        def is_old(d):
            # `new` can compare equal to `old` when Live replaced it in place, so `new` is never the old device.
            return same(d, old) and not same(d, new) and (old_print is None or self._fingerprint(d) == old_print)

        try:
            replaced_in_place = not any(is_old(d) for d in track.devices)
        except LIVE_ERRORS:
            replaced_in_place = False
        move = getattr(song, "move_device", None)
        if callable(move):
            try:
                current = next(i for i, d in enumerate(track.devices) if same(d, new))
                if current != old_index:
                    move(new, track, old_index)
            except (StopIteration,) + LIVE_ERRORS as err:
                self._log("move_device failed: %r" % err)
        self._rename(new, replace)
        if not replaced_in_place:
            try:
                devices = list(track.devices)
                position = next(i for i, d in enumerate(devices) if is_old(d))
                track.delete_device(position)
            except (StopIteration,) + LIVE_ERRORS as err:
                raise RuntimeError("Couldn't remove the old device") from err
        if self.swapper is not None:
            self.swapper.swap_done(old, new, state)
        try:
            final = next(i for i, d in enumerate(track.devices) if same(d, new))
            if final != old_index:
                note = " · position not kept"
        except (StopIteration,) + LIVE_ERRORS:
            pass
        if was_selected:
            try:
                song.view.select_device(new)
            except LIVE_ERRORS:
                pass
        return note

    def _finish_preset_load(self, song, item, track, *, source="browser", replace=None):
        try:
            return self._load_now(song, item, track, source, replace)
        finally:
            self._restore_selection(song, replace, track)

    def _load_now(self, song, item, track, source, replace):
        browser = self.provider()
        track_name = str(getattr(track, "name", "") or "")
        short_track = track_name[:20]
        if not same(getattr(song.view, "selected_track", None), track):
            self._log("cancel %s: selected_track moved away from %r (%s)" % (source, track_name, self._view_diag(browser, song)))
            return self._abort("Track changed · load cancelled", replace)
        if not self._exit_hotswap(browser, song, track):
            self._log("abort %s: hotswap still active (%s)" % (source, self._view_diag(browser, song)))
            return self._abort("Exit Hot-Swap in Live (Esc) before loading", replace)
        self._focus_track_for_load(song, track)
        track_devices = list(getattr(track, "devices", ()) or ())
        before = tuple(track_devices)
        before_prints = [self._fingerprint(d) for d in before]
        other_before = self._other_track_devices(song, track)
        old = old_index = None
        if replace is not None:
            old = replace.get("device")
        if old is not None:
            try:
                old_index = next(i for i, d in enumerate(track_devices) if same(d, old))
            except StopIteration:
                old = None
            if old is None and replace is not None:
                return self._abort("The device changed · load cancelled", replace)
        misdirected = new = None
        note = failure = ""
        prepared = self._prepare_swap(track, old) if old is not None else None
        with undo_step(song, enabled=old is not None) as undo_started:
            browser.load_item(item)
            after = tuple(getattr(track, "devices", ()) or ())
            misdirected = self._misdirected_track(other_before)
            if old is None and misdirected is None:
                new = self._new_device(before, after, before_prints)
                self._rename(new, replace)
            if old is not None and misdirected is None:
                new = self._new_device(before, after, before_prints)
                if new is None:
                    failure = "Live didn't add the new device · kept the old one"
                else:
                    try:
                        note = self._swap_in(song, track, new, old, old_index, replace, prepared, before_prints[old_index])
                    except RuntimeError as err:
                        failure = str(err)
        after = tuple(getattr(track, "devices", ()) or ())
        self._log("exec %s item=%r target=%r devLen=%d->%d misdirected=%r (%s)" % (
            source, getattr(item, "name", ""), track_name, len(before), len(after),
            getattr(misdirected, "name", None), self._view_diag(browser, song)))
        if misdirected is not None:
            other_name = str(getattr(misdirected, "name", "") or "another track")[:16]
            text = "Live loaded onto %s instead of %s" % (other_name, short_track or "selected track")
            if old is not None and undo_started and self._undo(song):
                text += " · undone"
            self._emit_notice(text)
            self.complete(replace, False, text)
            return False
        if failure:
            if new is not None and undo_started and self._undo(song):
                failure += " · undone"
            self._emit_notice(failure)
            self.complete(replace, False, failure)
            return False
        current_name = str(getattr(track, "name", "") or "")
        short_track = current_name[:20]
        unchanged = (len(after) == len(before) and all(same(a, b) for a, b in zip(after, before))
                     and before_prints == [self._fingerprint(d) for d in after])
        if old is None and unchanged and current_name == track_name:
            if self.defer_loads and replace is None:
                now = time.monotonic()
                self.unconfirmed_load = dict(track=track, label=str(item.name), name=track_name, count=len(before),
                                             prints=before_prints, deadline=now + 2, next_check=now + UNCONFIRMED_POLL)
                self._emit_notice("Loading %s…" % str(item.name)[:24])
            else:
                text = "Load sent. Check %s in Live." % (short_track or "the track")
                self._emit_notice(text)
                self.complete(replace, False, text)
            return True
        label = (replace or {}).get("rack_name") or str(item.name)
        verb = (replace or {}).get("verb") or "Loaded"
        preset_name = label[:24]
        text = ("%s %s → %s" % (verb, preset_name, short_track)) if short_track else ("%s %s" % (verb, preset_name))
        self._emit_notice(text + note)
        self.complete(replace, True, text + note, new)
        return True

    def begin_replacement(self, song, item, track, replace):
        """Start loading `item` onto `track` in place of `replace["device"]` (see _begin_preset_load)."""
        return self._begin_preset_load(song, item, track, source="rebuild", replace=replace)

    def _begin_preset_load(self, song, item, track, *, source="browser", replace=None):
        browser = self.provider()
        self.unconfirmed_load = None
        superseded, self.pending_load = self.pending_load, None
        if superseded is not None and superseded.get("replace"):
            # A rebuild waiting for Live to settle is replaced by this load: tell its owner and give back its track.
            old_replace = superseded["replace"]
            self.complete(old_replace, False, "Another load replaced the rebuild")
            if not same(track, superseded.get("track")):
                self._restore_selection(song, old_replace, superseded.get("track"))
        self._log("begin %s item=%r target=%r (%s)" % (
            source, getattr(item, "name", ""), getattr(track, "name", ""), self._view_diag(browser, song)))
        if not self._exit_hotswap(browser, song, track):
            self.status = "Exit Hot-Swap in Live (Esc) before loading"
            self._restore_selection(song, replace, track)
            return False
        self._focus_track_for_load(song, track)
        if self.defer_loads and self.application is not None:
            self.pending_load = dict(
                ready_at=time.monotonic() + self.LOAD_SETTLE_SECONDS,
                item=item,
                track=track,
                replace=replace,
                source=source,
            )
            short_track = str(getattr(track, "name", "") or "")[:20]
            preset_name = str(item.name)[:24]
            self.status = ("Loading %s → %s…" % (preset_name, short_track)) if short_track else ("Loading " + preset_name + "…")
            return True
        return self._finish_preset_load(song, item, track, source=source, replace=replace)

    def tick_pending_load(self, song):
        """Complete a deferred focus->load once Live's GUI loop has settled focus onto the target track."""
        if self.pad_swap_due is not None and time.monotonic() >= self.pad_swap_due:
            self.pad_swap_due = None
            owner,pad,inst = self.pad_swap
            try:
                if not same(owner,song.view.selected_track):
                    return True
                view = self.application().view
                browser = self.provider()
                try:
                    browser.hotswap_target = pad
                except LIVE_ERRORS:
                    if not view.browse_mode:
                        view.toggle_browse()
                current = browser.hotswap_target
                self._log("pad swap target=%s pad=%s instrument=%s" % (
                    type(current).__name__,same(current,pad),same(current,inst)))
            except LIVE_ERRORS as error:
                self._log("pad swap unavailable: %r" % error)
            return True
        if self.unconfirmed_load is not None:
            load = self.unconfirmed_load
            now = time.monotonic()
            if now < load["next_check"]:
                return False
            load["next_check"] = now + UNCONFIRMED_POLL
            label = load["label"][:24]
            try:
                # Fingerprints only: an old Device wrapper Live replaced in place raises when compared.
                current = tuple(load["track"].devices)
                name = str(load["track"].name)
                if (len(current) != load["count"] or name != load["name"]
                        or [self._fingerprint(d) for d in current] != load["prints"]):
                    self._emit_notice("Loaded %s → %s" % (label, name[:20]))
                elif now < load["deadline"]:
                    return False
                else:
                    self._emit_notice("Load unconfirmed · " + label)
            except LIVE_ERRORS:
                self._emit_notice("Load unconfirmed · " + label)
            self.unconfirmed_load = None
            return True
        pending = self.pending_load
        if pending is None or time.monotonic() < pending["ready_at"]:
            return False
        self.pending_load = None
        try:
            self._finish_preset_load(song, pending["item"], pending["track"],
                                     source=pending["source"], replace=pending.get("replace"))
        except LIVE_ERRORS as err:
            self._log("deferred load error: %r" % err)
            self._emit_notice("Couldn't load the preset")
            self.complete(pending.get("replace"), False, "Couldn't load the preset")
        return True

    def user_library_item(self, rel_parts):
        """Walk browser.user_library by relative path segments to a loadable item, or None with a status."""
        self.status = ""
        if self.provider is None or not rel_parts:
            return None
        node = getattr(self.provider(), "user_library", None)
        if node is None:
            return None
        for part in rel_parts:
            found = None
            target_lower = str(part).lower()
            for child in getattr(node, "iter_children", ()) or ():
                if str(child.name).lower() == target_lower:
                    found = child
                    break
            if found is None:
                self.status = NOT_INDEXED
                return None
            node = found
        return node if getattr(node, "is_loadable", False) else None

    def load_user_library_path(self, rel_parts, song, target_track=None, replace_id=None, prefer=None, rack_name=None):
        """Load a User Library preset onto the selected track, replacing the Pigments there (by id, else the focused one)."""
        self.status = ""
        if self.provider is None or not rel_parts:
            return False
        track = song.view.selected_track
        track_name = str(getattr(track, "name", "") or "")
        if target_track and track_name != target_track:
            self.status = "Track changed · load cancelled"
            return False
        if not getattr(track, "has_midi_input", False) or getattr(track, "is_frozen", False):
            self.status = "Select an unfrozen MIDI track"
            return False
        node = self.user_library_item(rel_parts)
        if node is None:
            return False
        self.stop()
        old = pick_replacement(track, replace_id, prefer)
        name = rack_name.strip()[:64] if isinstance(rack_name, str) and rack_name.strip() else None
        replace = dict(device=old, rack_name=name) if old is not None or name else None
        return self._begin_preset_load(song, node, track, source="pigments", replace=replace)
