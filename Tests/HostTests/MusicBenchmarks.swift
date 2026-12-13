import Foundation
import XCTest
import PadKit

final class MusicBenchmarks: XCTestCase {
    func testMusic() throws {
        let env = ProcessInfo.processInfo.environment
        guard let file = env["MK3_MUSIC_OUTPUT"], let mode = env["MK3_MUSIC"],
              let count = Int(env["MK3_MUSIC_COUNT"] ?? ""), (1...10000).contains(count) else {
            throw XCTSkip("Run with scripts/benchmark.py --music")
        }
        let results: MusicSamples
        if mode == "pads" {
            results = try OfflinePadBench().run(count: count, modes: VelocityMode.allCases)
        } else {
            results = try LiveMusicProbe().run(mode: mode, count: count)
        }
        try JSONEncoder().encode(results).write(to: URL(fileURLWithPath: file), options: .atomic)
    }
}
