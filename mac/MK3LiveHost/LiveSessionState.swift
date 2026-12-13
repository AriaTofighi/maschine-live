import ControlLink
import PadKit
import PanelKit

/// A fresh value on reconnect also clears cached tempo, volume, pad focus and pending echoes.
struct LiveSessionState {
    var livePlaying = false
    var generation = 0
    var residual = StepAccumulator()
    var nextLayout: DrumLayout?
    var lastPad: Int?
    var pendingHardwareEchoes = [(note: UInt8, timeNS: UInt64)]()
    var selectedTrack = ""
    var selectedColor = 0
    var tempo = 0.0
    var volume = ""
    var timing = ""
    var tracks = [TrackStrip]()
    var activePadMode = "Drum"
    var metronome = false
    var autoArm = false
    var sessionRecordOn = false
    var arrangementRecordOn = false
    var looping = false
    var deviceLocked = false
    var follow = false
    var clipSmoother = PlayheadSmoother()
    var arrangeSmoother = PlayheadSmoother()
    var loopSmoother = PlayheadSmoother()
    var eventsSmoother = PlayheadSmoother()
    var lastDevicePadLabels: [String]?
    var lastTooltipKey: (page: String, soft: [String], arranger: Bool)?
    var clipView: ClipViewData?
    var arranger = false
    var backToArranger = false
    var punchIn = false
    var punchOut = false
    var canCaptureMidi = false
    var reEnableAuto = false
    var lastArrangeCues = [ArrangeData.Cue]()
    var lastLoadNoticeID = 0
    var canMakePlayable = false
    var looper = LoopSettings()
    var sound: ControlPage?
    var recordCueUntil = 0.0
    var recordCuePosition = ""
    /// Keys or Chords pad names while another page is shown.
    var decoupledPadLabels: [String]?
    var take: Take?
    var decoupledPadNotes: [Int]?
    var decoupledPadChords: [[Int]]?
}
