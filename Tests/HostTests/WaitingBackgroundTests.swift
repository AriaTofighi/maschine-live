import CoreGraphics
import ImageIO
import MK3Kit
@testable import MK3LiveHost
import PanelKit
import UniformTypeIdentifiers
import XCTest

final class WaitingBackgroundTests: XCTestCase {
    override func tearDown() {
        WaitingAnimation.background = .animation
        super.tearDown()
    }

    private func writePNG(width: Int, height: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bg-\(UUID().uuidString).png")
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    func testNoneDrawsOnlyTheText() {
        XCTAssertNil(WaitingAnimation.decode(.none))
        WaitingAnimation.background = .none
        XCTAssertNil(WaitingAnimation.current)
        let expectation = expectation(description: "no decode for None")
        expectation.isInverted = true
        WaitingAnimation.preload { expectation.fulfill() }
        wait(for: [expectation], timeout: 0.3)
        XCTAssertNil(WaitingAnimation.current)
    }

    func testStillImageIsOneHeldFrameUnderTheText() throws {
        let url = try writePNG(width: 64, height: 36)
        defer { try? FileManager.default.removeItem(at: url) }
        let still = try XCTUnwrap(WaitingAnimation.decode(.file(url)))
        XCTAssertEqual(still.frames.count, 1)
        XCTAssertGreaterThanOrEqual(still.sample(at: 0).remaining, 3600 - 0.001)

        WaitingAnimation.current = still
        defer { WaitingAnimation.release() }
        let withImage = MK3DisplayProtocol.rgb565(from: PanelFace.waiting("Waiting for Live", frame: 0).render())
        let plain = MK3DisplayProtocol.rgb565(from: PanelFace.waiting("Waiting for Live").render())
        XCTAssertNotEqual(withImage, plain)
    }

    func testUnreadableFileGivesNothing() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("not-an-image-\(UUID().uuidString).gif")
        try Data("hello".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(WaitingAnimation.decode(.file(url)))
    }

    func testChangingBackgroundDropsDecodedFrames() throws {
        WaitingAnimation.current = try XCTUnwrap(WaitingAnimation.decode(.animation))
        WaitingAnimation.background = .none
        XCTAssertNil(WaitingAnimation.current)
    }

    func testSavedChoiceFallsBackToTheAnimation() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WaitingBackgroundTests-\(UUID().uuidString)"))
        XCTAssertEqual(Host.savedWaitingBackground(defaults), .animation)
        defaults.set("none", forKey: "WaitingBackground")
        XCTAssertEqual(Host.savedWaitingBackground(defaults), .none)
        defaults.set("file:/nowhere/missing.gif", forKey: "WaitingBackground")
        XCTAssertEqual(Host.savedWaitingBackground(defaults), .animation)
        let url = try writePNG(width: 8, height: 8)
        defer { try? FileManager.default.removeItem(at: url) }
        defaults.set("file:" + url.path, forKey: "WaitingBackground")
        XCTAssertEqual(Host.savedWaitingBackground(defaults), .file(url))
    }
}
