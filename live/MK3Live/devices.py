"""Device on/off and delete, and Rack macro variations, with a message for each."""

LIVE_ERRORS = (AttributeError, RuntimeError, TypeError, ValueError, IndexError)


def name_of(obj, fallback="device"):
    try:
        return str(obj.name)[:32] or fallback
    except LIVE_ERRORS:
        return fallback


def toggle(device):
    """Flip the device's Device On switch (its first parameter)."""
    if device is None:
        return False, "Select a device"
    try:
        switch = list(device.parameters)[0]
    except LIVE_ERRORS:
        return False, "This device has no on switch"
    if getattr(switch, "is_enabled", True) is False:
        return False, name_of(device) + "'s on switch is automated or mapped"
    on = not bool(switch.value)
    switch.value = float(switch.max if on else switch.min)
    return True, name_of(device) + (" on" if on else " off")


def delete(song, device):
    """Delete the device from its track or Rack chain, as one undo step."""
    if device is None:
        return False, "Select a device to delete"
    parent = getattr(device, "canonical_parent", None)
    try:
        devices = list(parent.devices)
        index = devices.index(device)
    except LIVE_ERRORS:
        return False, "Can't find where " + name_of(device) + " is"
    name = name_of(device)
    song.begin_undo_step()
    try:
        parent.delete_device(index)
    except LIVE_ERRORS:
        return False, "Live can't delete " + name
    finally:
        song.end_undo_step()
    return True, "Deleted " + name


def is_rack(device):
    return bool(getattr(device, "can_have_chains", False))


def rack_for(song, device):
    """The Rack the knobs are in: the device itself, the Rack around it, or the track's first Rack."""
    node = device
    for _ in range(8):
        if node is None:
            break
        if is_rack(node):
            return node
        node = getattr(node, "canonical_parent", None)
    track = getattr(song.view, "selected_track", None)
    return next((d for d in getattr(track, "devices", ()) if is_rack(d)), None)


def variation(rack, store=False):
    """Recall the Rack's next macro variation, or store the macros as a new one."""
    if rack is None:
        return False, "Select a Rack for macro variations"
    name = name_of(rack, "Rack")
    try:
        if store:
            rack.store_variation()
            return True, "Stored variation %d · %s" % (int(rack.variation_count), name)
        count = int(rack.variation_count)
        if count == 0:
            return False, "%s has no variations · SHIFT + MACRO stores one" % name
        index = (int(rack.selected_variation_index) + 1) % count
        rack.selected_variation_index = index
        rack.recall_selected_variation()
    except LIVE_ERRORS:
        return False, "This Rack has no macro variations"
    return True, "Variation %d / %d · %s" % (index + 1, count, name)


def randomize(rack):
    if rack is None:
        return False, "Select a Rack to randomize"
    try:
        rack.randomize_macros()
    except LIVE_ERRORS:
        return False, "This Rack can't randomize its macros"
    return True, "Randomized " + name_of(rack, "Rack") + "'s macros"
