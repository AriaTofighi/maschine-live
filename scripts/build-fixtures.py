#!/usr/bin/env python3
"""Generate local practice Sets from the installed Live 12 Core Library templates."""
import argparse
import array
from copy import deepcopy
import gzip
import itertools
import math
from pathlib import Path
import sys
import wave
import xml.etree.ElementTree as ET

CORE = Path("/Applications/Ableton Live 12 Suite.app/Contents/App-Resources/Core Library")
DEVICES = "DeviceChain/DeviceChain/Devices"
SLOTS = "DeviceChain/MainSequencer/ClipSlotList/ClipSlot/ClipSlot/Value"


def put(node, key, value):
    node.find(key).set("Value", str(value))


def read(path):
    with gzip.open(path) as stream:
        return ET.parse(stream).getroot()


def name(track, text):
    for key in ("EffectiveName", "UserName"):
        put(track, "Name/" + key, text)


def write(path, root):
    with gzip.GzipFile(str(path), "wb", mtime=0) as stream:
        ET.ElementTree(root).write(stream, encoding="utf-8", xml_declaration=True)


def write_notes(clip):
    put(clip, "Name", "Flams · 3/4")
    for key in ("CurrentStart", "Loop/LoopStart", "Loop/HiddenLoopStart"):
        put(clip, key, 1)
    for key in ("CurrentEnd", "Loop/LoopEnd", "Loop/HiddenLoopEnd", "Loop/OutMarker"):
        put(clip, key, 7)
    put(clip, "Loop/StartRelative", 0)
    put(clip, "TimeSignature/TimeSignatures/RemoteableTimeSignature/Numerator", 3)
    notes = clip.find("Notes")
    lanes = notes.find("KeyTracks")
    lanes.clear()
    counter = itertools.count(1)
    for i, pitch in enumerate((36, 38)):
        lane = ET.SubElement(lanes, "KeyTrack", Id=str(i))
        events = ET.SubElement(lane, "Notes")
        positions = (1, 1.055, 2.5, 3.03, 4, 5.5, 6.95) if i == 0 else (1.5, 2.5, 4.5, 5.5)
        for j, pos in enumerate(positions):
            ET.SubElement(events, "MidiNoteEvent", Time=str(pos), Duration="0.045",
                          Velocity=str(55 + 10 * j), OffVelocity="64", NoteId=str(next(counter)))
        ET.SubElement(lane, "MidiKey", Value=str(pitch))
    put(notes, "NoteIdGenerator/NextId", next(counter))
    notes.find("NoteProbabilityGroups").clear()
    lists = notes.find("PerNoteEventStore/EventLists")
    lists.clear()
    expression = ET.SubElement(lists, "PerNoteEventList", Id="0", NoteId="1", CC="-1")
    events = ET.SubElement(expression, "Events")
    for pos, level in (("0", "96"), ("0.035", "44")):
        ET.SubElement(events, "PerNoteEvent", TimeOffset=pos, Value=level)


def build_probe(core, destination):
    root = read(core / "Templates/8-Track Template.als")
    song = root.find("LiveSet")
    tracks = song.findall("Tracks/AudioTrack")
    if len(tracks) != 8 or song.findall(".//AudioClip") or song.findall(".//MidiClip"):
        raise ValueError("Expected the empty 8-track template")
    for i, track in enumerate(tracks):
        name(track, "MK3 Probe %d" % i)
        put(track, "DeviceChain/MainSequencer/Recorder/IsArmed", "false")
        put(track, "DeviceChain/MainSequencer/MonitoringEnum", 2)
    put(song, "HighlightedTrackIndex", 0)
    write(destination / "MK3 Probe.als", root)


def build_workload(core, destination):
    """Use installed racks and looping Arrangement clips. Never enable input or send audible output."""
    root = read(core / "Templates/Quick Start Beat.als")
    song = root.find("LiveSet")
    tracks = song.find("Tracks")
    midi = tracks.findall("MidiTrack")
    if len(midi) != 4 or len(tracks) != 6 or song.findall(".//PluginDevice"):
        raise ValueError("Expected four native instruments and two returns")
    ids = itertools.count(int(song.find("NextPointeeId").get("Value")))
    # Four empty destinations for disposable Browser loads. Keep device IDs unique.
    for i in range(4):
        track = deepcopy(midi[3])
        track.set("Id", str(max(int(t.get("Id")) for t in tracks) + 1))
        track.find(DEVICES).clear()
        for child in track.iter():
            if "Id" in child.attrib and (child.tag == "Pointee" or child.tag.endswith("Target") or child.tag.startswith("ControllerTargets.")):
                child.set("Id", str(next(ids)))
        tracks.insert(list(tracks).index(tracks.find("ReturnTrack")), track)
    put(song, "NextPointeeId", next(ids))
    for i, track in enumerate(tracks.findall("MidiTrack")):
        name(track, "MK3 Load %d" % i)
        put(track, "DeviceChain/MainSequencer/Recorder/IsArmed", "false")
        put(track, "DeviceChain/MainSequencer/MonitoringEnum", 2)
        put(track, "SavedPlayingSlot", -1)
        events = track.find("DeviceChain/MainSequencer/ClipTimeable/ArrangerAutomation/Events")
        events.clear()
        for slot in track.findall(SLOTS):
            clip = slot.find("MidiClip")
            if i < 3 and not len(events) and clip is not None:
                clip.set("Time", "0")
                put(clip, "CurrentEnd", 32)
                put(clip, "Loop/LoopOn", "true")
                events.append(clip)
            slot.clear()
    if len(song.findall(".//MidiClip")) != 3 or any(
            t.find("DeviceChain/AudioOutputRouting/Target").get("Value") != "AudioOut/Main" for t in tracks):
        raise ValueError("Unexpected routing or missing clips")
    for bus in ("MainTrack", "PreHearTrack"):
        volume = bus + "/DeviceChain/Mixer/Volume"
        target = song.find(volume + "/AutomationTarget").get("Id")
        if any(e.get("Value") == target for e in song.findall(bus + "//AutomationEnvelope/EnvelopeTarget/PointeeId")):
            raise ValueError("Output volume is automated")
        put(song, volume + "/Manual", 0)
    for key, value in dict(LoopStart=0, LoopLength=32, LoopOn="true", CurrentTime=0).items():
        put(song, "Transport/" + key, value)
    put(song, "HighlightedTrackIndex", 0)
    write(destination / "MK3 Load.als", root)


def build_sets(core, destination):
    templates = core / "Templates"
    root = read(templates / "Quick Start Beat.als")
    song = root.find("LiveSet")
    tracks = song.find("Tracks")
    drums, synth, *others = tracks.findall("MidiTrack")
    name(drums, "Drums")
    name(synth, "Synth")
    put(drums, "DeviceChain/MainSequencer/Recorder/IsArmed", "true")
    put(drums, "DeviceChain/MainSequencer/MonitoringEnum", 1)
    route = drums.find("DeviceChain/MidiInputRouting")
    put(route, "Target", "MidiIn/External.Dev:MK3 Performance/-1")
    put(route, "UpperDisplayString", "MK3 Performance")
    put(route, "LowerDisplayString", "All Channels")
    put(song, "HighlightedTrackIndex", 1)
    # Move one neighboring chain onto the kick to create both a layered and an empty pad.
    branches = drums.findall(DEVICES + "/DrumGroupDevice/Branches/DrumBranch/BranchInfo/ReceivingNote")
    neighbor = next(b for b in branches if b.get("Value") == "91")
    neighbor.set("Value", "92")
    clip = next(slot.find("MidiClip") for slot in drums.findall(SLOTS) if slot.find("MidiClip") is not None)
    for t in (drums, synth, *others):
        put(t, "SavedPlayingSlot", -1)
        for slot in t.findall(SLOTS):
            for old in list(slot):
                if old is not clip:
                    slot.remove(old)
    write_notes(clip)

    audio = read(templates / "8-Track Template.als").find("LiveSet/Tracks/AudioTrack")
    group = read(templates / "Podcast & Radio.als").find("LiveSet/Tracks/GroupTrack")
    track_ids = itertools.count(max(int(t.get("Id")) for t in tracks) + 1)
    pointees = itertools.count(int(song.find("NextPointeeId").get("Value")))
    def append(template, label):
        t = deepcopy(template)
        t.set("Id", str(next(track_ids)))
        name(t, label)
        t.find(DEVICES).clear()
        sends = t.find("DeviceChain/Mixer/Sends")
        sends[:] = deepcopy(list(drums.find("DeviceChain/Mixer/Sends")))
        for e in t.iter():
            if "Id" in e.attrib and (e.tag == "Pointee" or e.tag.endswith("Target")):
                e.set("Id", str(next(pointees)))
        tracks.insert(list(tracks).index(tracks.find("ReturnTrack")), t)
        return t

    for label in ("Sample destination", "Audio 2", "Audio 3", "Audio 4", "Audio 5"):
        append(audio, label)
    folded = append(group, "Folded group")
    put(folded, "TrackUnfolded", "false")
    member = append(audio, "Grouped audio")
    put(member, "TrackGroupId", folded.get("Id"))
    put(member, "DeviceChain/AudioOutputRouting/Target", "AudioOut/GroupTrack")
    put(member, "DeviceChain/AudioOutputRouting/UpperDisplayString", "Group")
    put(song, "NextPointeeId", next(pointees))
    for index, scene in enumerate(song.findall("Scenes/Scene")):
        put(scene, "Name", "Scene %d" % (index + 1))
    write(destination / "MK3 Studio.als", root)
    # All routing variants start from the same baseline.
    synth_route = synth.find("DeviceChain/MidiInputRouting")
    synth_route[:] = deepcopy(list(route))
    arm = "DeviceChain/MainSequencer/Recorder/IsArmed"
    monitor = "DeviceChain/MainSequencer/MonitoringEnum"
    put(synth, arm, "true")
    write(destination / "MK3 Two Armed.als", root)
    put(synth, arm, "false")
    put(synth, monitor, 0)
    write(destination / "MK3 Monitor In.als", root)
    put(synth, monitor, 1)
    cue = song.find("PreHearTrack/DeviceChain/AudioOutputRouting")
    put(cue, "Target", "AudioOut/External/S1")
    put(cue, "LowerDisplayString", "3/4")
    write(destination / "MK3 Separate Cue.als", root)


# Published by the installed Pigments VST3 edit controller. Values are its plain parameter ranges.
PIGMENTS = (("Macro 1", 1, 0, 1), ("Macro 2", 2, 0, 1), ("Macro 3", 3, 0, 1),
            ("Macro 4", 4, 0, 1), ("F1 Cutoff", 165, 20, 20000), ("F1 Resonance", 166, 0, 1),
            ("Env Amp Attack", 5, 0, 20000), ("Env Amp Release", 8, 0.001, 20))


def build_rack(core, source, destination):
    plugins = read(source).findall(".//PluginDevice/PluginDesc/Vst3PluginInfo")
    info = next((p for p in plugins if p.find("Name").get("Value") == "Pigments"), None)
    if info is None:
        raise ValueError("The source Set must contain a saved Pigments VST3 instance")
    preset = deepcopy(info.find("Preset/Vst3Preset"))
    preset.set("Id", "0")
    put(preset, "StoredAllParameters", "false")
    settings = preset.find("ParameterSettings")
    settings.clear()
    # Keep the local instance state and UID in the generated Rack.
    template = core / "Racks/Instrument Racks/Strings/Synthetic Strings.adg"
    root = read(template)
    group = root.find("GroupDevicePreset")
    rack = group.find("Device/InstrumentGroupDevice")
    group.find("PresetRef").clear()
    rack.find("LastPresetRef/Value").clear()
    rack.find("SourceContext/Value").clear()
    put(rack, "UserName", "MK3 Pigments")
    put(rack, "NumVisibleMacroControls", 8)
    branch = group.find("BranchPresets/InstrumentBranchPreset")
    put(branch, "Name", "Pigments")
    branch.find("DevicePresets")[:] = [preset]
    for index, (label, param_id, low, high) in enumerate(PIGMENTS):
        put(rack, "MacroDisplayNames." + str(index), label)
        # The initial control position is part of the fixture, independent of the saved patch.
        position = 96 if label == "F1 Cutoff" else 32 if label == "Env Amp Release" else 0
        put(rack, "MacroControls.%d/Manual" % index, position)
        put(rack, "MacroDefaults." + str(index), position)
        put(rack, "MacroAnnotations." + str(index), "")
        setting = ET.SubElement(settings, "PluginParameterSettings", Id=str(index))
        for tag, value in (("Index", index), ("VisualIndex", index), ("ParameterId", param_id),
                           ("Type", "PluginFloatParameter"), ("MacroControlIndex", index)):
            ET.SubElement(setting, tag, Value=str(value))
        target = ET.SubElement(ET.SubElement(setting, "MidiControllerRange"), "MidiControllerRange", Id="0")
        ET.SubElement(target, "Min", Value=str(low))
        ET.SubElement(target, "Max", Value=str(high))
        ET.SubElement(setting, "LomId", Value="0")
    write(destination / "MK3 Pigments.adg", root)


def tones(folder):
    folder.mkdir()
    for hz in (220, 330, 440):
        with wave.open(str(folder / ("%d Hz.wav" % hz)), "wb") as out:
            out.setparams((1, 2, 48000, 24000, "NONE", "PCM"))
            data = array.array("h", (round(4096 * math.sin(2*math.pi*hz*i/48000) * min(1, i/480, (23999-i)/480))
                                     for i in range(24000)))
            if sys.byteorder != "little":
                data.byteswap()
            out.writeframes(data.tobytes())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--core", type=Path, default=CORE)
    parser.add_argument("--output", type=Path, default=Path("dist/MK3 Studio Bench Project"))
    parser.add_argument("--pigments-set", type=Path, help="Optional local Set containing a Pigments VST3 patch")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    build_probe(args.core, args.output)
    build_workload(args.core, args.output)
    build_sets(args.core, args.output)
    tones(args.output / "MK3 Auditions")
    if args.pigments_set:
        build_rack(args.core, args.pigments_set, args.output)
    print(args.output.resolve())
