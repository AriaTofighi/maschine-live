import ControlLink
import MK3Kit
import PanelKit

/// What the Device page's sound editors (Pigments, Live's native synths) offer the controls, faces and LEDs. The host
/// routes to whichever is active, so PageControls and the faces never name a synth.
protocol SoundEditor: AnyObject {
    var isActive: Bool { get }
    var modAssignActive: Bool { get }
    var menuOpen: Bool { get }
    /// MACRO and VARIATION act on the synth (snapshots, randomize) rather than on a Rack's macros.
    var hasMK3State: Bool { get }
    var d8Highlighted: Bool { get }
    /// The page name ButtonGuide uses.
    var guideName: String { get }

    func setModAssign(_ down: Bool)
    func menuPush()
    func menuMove(_ delta: Int)
    func menuBack()
    func closeMenu()
    func encoderPush()
    func stepSection(_ delta: Int)
    func stepGroup(_ delta: Int)
    func selectSubpage(_ index: Int)
    func d8(shift: Bool)
    func save()
    func storeSnapshot()
    func recallSnapshot()
    func randomizeSection()
    func knobTouched(_ knob: Int, erase: Bool) -> PigmentsEditor.KnobTouch
    func knobTurned(_ knob: Int, delta: Int, span: Int, fine: Bool) -> Bool
    @discardableResult func modPad(printed: Int, erase: Bool, page: Int) -> Bool
    func buttonLabels() -> [String]
    func view(rows: [ControlPage.Row], touched: Set<Int>, shift: Bool) -> PigmentsEditorView
    func padLight(printed: Int, page: Int) -> (MK3ColorGroup, MK3Brightness)
    func softLights() -> (enabled: Set<Int>, active: Int?)
}

extension PigmentsEditor: SoundEditor {
    var guideName: String { "Pigments" }
}
