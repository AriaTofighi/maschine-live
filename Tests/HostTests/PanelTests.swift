import MK3Kit
import PanelKit
import XCTest

final class PanelTests: XCTestCase {
    func testLiveChangesReachBothPreviewAndWireImages() throws {
        func pixels(_ face: PanelFace) throws -> [UInt8] {
            let canvas = face.render()
            let preview = try XCTUnwrap(canvas.makeImage())
            XCTAssertEqual(preview.width, 480)
            XCTAssertEqual(preview.height, 272)
            let wire = MK3DisplayProtocol.rgb565(from: canvas)
            XCTAssertEqual(MK3DisplayProtocol.rgb565(from: preview), wire)
            return wire
        }
        let left = try pixels(.track(name: "Drums", tempo: 120))
        XCTAssertTrue(try left == pixels(.track(name: "Drums", tempo: 120)))
        XCTAssertFalse(try left == pixels(.track(name: "Synth", tempo: 120)))
        XCTAssertFalse(try left == pixels(.track(name: "Drums", tempo: 128)))
        let right = try pixels(.transport(playing: true, volume: "-6 dB"))
        XCTAssertFalse(try right == pixels(.transport(playing: false, volume: "-6 dB")))
        XCTAssertFalse(try right == pixels(.transport(playing: true, volume: "-3 dB")))
    }
}
