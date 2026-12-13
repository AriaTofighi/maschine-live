"""Live MIDI note primitives shared by Step, Events and clip operations."""
NOTE_NAMES = ("C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B")


def make_note(**fields):
    import Live
    return Live.Clip.MidiNoteSpecification(**fields)
