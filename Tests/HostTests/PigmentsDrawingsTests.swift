import AppKit
import MK3Kit
import PadKit
import PigmentsKit
import XCTest
@testable import ControlLink
@testable import MK3LiveHost
@testable import PanelKit

// MARK: - Offscreen canvas

/// A 480 x 272 bitmap the drawings render into, with pixel readers in screen coordinates (y from the top).
private final class Bitmap {
    let context = MK3DisplayProtocol.makeCanvas(antialias: false)
    static let surface = UInt32(0x19191C)
    static let H = 272

    init() {
        context.setFillColor(red: 0x19 / 255.0, green: 0x19 / 255.0, blue: 0x1C / 255.0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 480, height: 272))
    }

    /// RGB at (x, y from the top).
    func pixel(_ x: Int, _ top: Int) -> (r: Int, g: Int, b: Int) {
        guard let data = context.data, x >= 0, x < 480, top >= 0, top < Self.H else { return (0, 0, 0) }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let i = (top * 480 + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }

    func isSurface(_ x: Int, _ top: Int) -> Bool {
        let p = pixel(x, top)
        return p.r == 0x19 && p.g == 0x19 && p.b == 0x1C
    }

    func matches(_ x: Int, _ top: Int, hex: UInt32, tolerance: Int = 40) -> Bool {
        let p = pixel(x, top)
        return abs(p.r - Int(hex >> 16 & 255)) <= tolerance && abs(p.g - Int(hex >> 8 & 255)) <= tolerance
            && abs(p.b - Int(hex & 255)) <= tolerance
    }

    /// Rows from the top, in column `x`, whose pixel matches `hex`.
    func rows(inColumn x: Int, hex: UInt32, tolerance: Int = 40) -> [Int] {
        (0..<Self.H).filter { matches(x, $0, hex: hex, tolerance: tolerance) }
    }

    func count(hex: UInt32, in region: CGRect? = nil, tolerance: Int = 40) -> Int {
        var n = 0
        let xs = region.map { Int($0.minX)..<Int($0.maxX) } ?? 0..<480
        let ys = region.map { Int($0.minY)..<Int($0.maxY) } ?? 0..<Self.H
        for y in ys { for x in xs where matches(x, y, hex: hex, tolerance: tolerance) { n += 1 } }
        return n
    }

    func nonSurface(in region: CGRect) -> Int {
        var n = 0
        for y in Int(region.minY)..<Int(region.maxY) { for x in Int(region.minX)..<Int(region.maxX) where !isSurface(x, y) { n += 1 } }
        return n
    }

    var bytes: Data { Data(bytes: context.data!, count: 480 * 272 * 4) }

    func save(_ name: String) { savePNG(context, name) }
}

/// With PIGMENTS_DRAWINGS_DUMP=<directory> the tests leave their pictures there for a look.
private func savePNG(_ context: CGContext, _ name: String) {
    guard let dir = ProcessInfo.processInfo.environment["PIGMENTS_DRAWINGS_DUMP"], let image = context.makeImage() else { return }
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let rep = NSBitmapImageRep(cgImage: image)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
}

private let envColor: UInt32 = 0xFF9A3C
private let lfoColor: UInt32 = 0xF2D338
private let accent: UInt32 = 0x4EA1FF
private let area = PanelFace.pigmentsVisualizationRect

/// Draws `drawing` into the editor's visualization rect and returns the bitmap.
@discardableResult
private func render(_ drawing: PigmentsDrawing, title: String = "Title", detail: String = "Detail", name: String? = nil) -> Bitmap {
    let bitmap = Bitmap()
    PanelFace.fill(area, .surface, radius: 8, into: bitmap.context)
    XCTAssertTrue(PigmentsDrawings.draw(drawing, title: title, detail: detail, in: area, accent: accent, into: bitmap.context))
    if let name { bitmap.save(name) }
    return bitmap
}

private func top(_ cgY: CGFloat) -> Int { 272 - Int(cgY.rounded()) }

// MARK: - Tests

final class PigmentsDrawingsTests: XCTestCase {
    // MARK: Envelope

    func testEnvelopePeaksAtTheEndOfTheAttackAndHoldsTheSustainLevel() {
        for sustain in [0.2, 0.45, 0.8] {
            let model = PigmentsEnvelopeModel(attack: 0.45, decay: 0.5, sustain: sustain, release: 0.5)
            let layout = PigmentsDrawings.envelopeLayout(model, in: area)
            let bitmap = render(.envelope(model), name: "envelope-s\(Int(sustain * 100))")

            // The curve is at the top of the plot where the attack ends.
            let peakRows = bitmap.rows(inColumn: Int(layout.attackEnd.rounded()), hex: envColor)
            XCTAssertFalse(peakRows.isEmpty, "sustain \(sustain): no curve at the end of the attack")
            XCTAssertEqual(Double(peakRows.min() ?? 0), Double(top(layout.peakY)), accuracy: 2)

            // The sustain line sits at `sustain` of the plot's height, ±2 px.
            let middle = Int(((layout.decayEnd + layout.sustainEnd) / 2).rounded())
            let rows = bitmap.rows(inColumn: middle, hex: envColor)
            XCTAssertFalse(rows.isEmpty, "sustain \(sustain): no sustain line")
            let expected = 272 - (layout.plot.minY + CGFloat(sustain) * layout.plot.height)
            XCTAssertEqual(Double(rows.reduce(0, +)) / Double(rows.count), Double(expected), accuracy: 2)
            XCTAssertEqual(layout.sustainY, layout.plot.minY + CGFloat(sustain) * layout.plot.height, accuracy: 0.001)
        }
    }

    func testEnvelopeTimeAxisIsLogarithmicAndAdrDropsTheHold() {
        func widths(_ attack: Double) -> CGFloat {
            let layout = PigmentsDrawings.envelopeLayout(PigmentsEnvelopeModel(attack: attack), in: area)
            return layout.attackEnd - layout.attackStart
        }
        XCTAssertLessThan(widths(0), widths(0.3))
        XCTAssertLessThan(widths(0.3), widths(0.9))
        XCTAssertGreaterThan(widths(0), 8, "an instant attack still shows")
        XCTAssertLessThan(widths(1), area.width * 0.6, "a 20 s attack leaves room for the rest")

        let adsr = PigmentsDrawings.envelopeLayout(PigmentsEnvelopeModel(), in: area)
        let adr = PigmentsDrawings.envelopeLayout(PigmentsEnvelopeModel(adr: true), in: area)
        XCTAssertGreaterThan(adsr.sustainEnd, adsr.decayEnd)
        XCTAssertEqual(adr.sustainEnd, adr.decayEnd)
        XCTAssertEqual(adr.releaseEnd, adsr.releaseEnd, "both fill the plot")
    }

    func testEnvelopeCurvesBendTheSegments() {
        // A positive attack curve is above the straight line halfway through the attack, a negative one below it.
        func middleRow(_ curve: Double) -> Double {
            let model = PigmentsEnvelopeModel(attack: 0.6, attackCurve: curve)
            let layout = PigmentsDrawings.envelopeLayout(model, in: area)
            let bitmap = render(.envelope(model))
            let rows = bitmap.rows(inColumn: Int(((layout.attackStart + layout.attackEnd) / 2).rounded()), hex: envColor)
            return Double(rows.min() ?? 0)
        }
        XCTAssertLessThan(middleRow(0.9), middleRow(0.5) - 6)
        XCTAssertGreaterThan(middleRow(0.1), middleRow(0.5) + 6)
    }

    func testEnvelopeTimesUseThePigmentsMappings() {
        XCTAssertEqual(PigmentsDrawings.envelopeSeconds(1, .attack), 20, accuracy: 1e-9)
        XCTAssertEqual(PigmentsDrawings.envelopeSeconds(0, .attack), 0, accuracy: 1e-9)
        XCTAssertEqual(PigmentsDrawings.envelopeSeconds(0.5, .decay), 0.001 + 19.999 * 0.0625, accuracy: 1e-6)
        XCTAssertEqual(PigmentsDrawings.formatSeconds(0.12), "120 ms")
        XCTAssertEqual(PigmentsDrawings.formatSeconds(2.5), "2.50 s")
    }

    // MARK: Filter

    private func db(_ model: PigmentsFilterModel, atHz hz: Double) -> Double {
        PigmentsDrawings.filterResponseDB(model, x: log10(hz / 20) / 3)
    }

    func testLowPassPassesBelowAndCutsAboveTheCutoffAndResonanceAddsAPeak() {
        // Cutoff 0.5 is about 577 Hz on Pigments' Exp(7.1) mapping.
        var model = PigmentsFilterModel(typeName: "MultiMode", shape: .lowpass, poles: 2, cutoff: 0.5, resonance: 0)
        let cutoff = PigmentsDrawings.filterCutoffHz(0.5)
        XCTAssertEqual(cutoff, 577, accuracy: 15)
        XCTAssertEqual(db(model, atHz: cutoff / 8), 0, accuracy: 1)
        XCTAssertLessThan(db(model, atHz: cutoff * 8), -30)
        XCTAssertLessThan(db(model, atHz: cutoff * 8), db(model, atHz: cutoff * 2))
        model.resonance = 0.9
        XCTAssertGreaterThan(db(model, atHz: cutoff), 10)
        // The ladder loses passband level as it resonates and rolls off at 24 dB per octave.
        let ladder = PigmentsFilterModel(typeName: "Mini", shape: .lowpass, poles: 4, cutoff: 0.5, resonance: 0)
        XCTAssertLessThan(db(ladder, atHz: cutoff * 4), db(model.with(resonance: 0), atHz: cutoff * 4))
        // High pass mirrors the low pass.
        let high = PigmentsFilterModel(typeName: "SEM", shape: .highpass, poles: 2, cutoff: 0.5)
        XCTAssertLessThan(db(high, atHz: cutoff / 8), -30)
        XCTAssertEqual(db(high, atHz: cutoff * 8), 0, accuracy: 1)
    }

    func testSemMorphsBetweenBandPassLowPassNotchAndHighPass() {
        let cutoff = PigmentsDrawings.filterCutoffHz(0.5)
        func sem(_ morph: Double) -> PigmentsFilterModel { PigmentsFilterModel(typeName: "SEM", shape: .sem, poles: 2, cutoff: 0.5, morph: morph) }
        XCTAssertLessThan(db(sem(0), atHz: cutoff / 16), -15, "band pass cuts the lows")
        XCTAssertLessThan(db(sem(0), atHz: cutoff * 16), -15, "and the highs")
        XCTAssertEqual(db(sem(0.175), atHz: cutoff / 8), 0, accuracy: 1.5, "low pass")
        XCTAssertLessThan(db(sem(0.175), atHz: cutoff * 8), -20)
        XCTAssertLessThan(db(sem(0.55), atHz: cutoff), -8, "notch dips at the cutoff")
        XCTAssertEqual(db(sem(0.55), atHz: cutoff / 8), 0, accuracy: 1.5)
        XCTAssertLessThan(db(sem(1), atHz: cutoff / 8), -20, "high pass")
        XCTAssertEqual(db(sem(1), atHz: cutoff * 8), 0, accuracy: 1.5)
    }

    func testCombPhaserFormantAndClusterShapes() {
        let comb = PigmentsFilterModel(typeName: "Comb", shape: .comb, cutoff: 0.5, morph: 0.5, amount: 0.8)
        let f0 = PigmentsDrawings.expMap(0.5, k: 6, min: 20, max: 20000)
        XCTAssertEqual(db(comb, atHz: f0), 0, accuracy: 0.5, "a tooth at the comb frequency")
        XCTAssertEqual(db(comb, atHz: f0 * 2), 0, accuracy: 0.5)
        XCTAssertLessThan(db(comb, atHz: f0 * 1.5), -10, "and a notch between teeth")
        let negative = PigmentsFilterModel(typeName: "Comb", shape: .comb, cutoff: 0.5, morph: 0.5, amount: 0.8, negative: true)
        XCTAssertLessThan(db(negative, atHz: f0), -10, "negative feedback flips the teeth")

        let phaser = PigmentsFilterModel(typeName: "Phaser", shape: .phaser, cutoff: 0.5, amount: 0.9)
        let samples = stride(from: 0.0, through: 1.0, by: 0.01).map { PigmentsDrawings.filterResponseDB(phaser, x: $0) }
        XCTAssertGreaterThan(samples.max() ?? 0, -1)
        XCTAssertLessThan(samples.min() ?? 0, -10)

        let formant = PigmentsFilterModel(typeName: "Formant", shape: .formant, cutoff: 0.5, morph: 0, amount: 0.5)
        XCTAssertGreaterThan(db(formant, atHz: 800), db(formant, atHz: 3000) + 6, "the first formant of an A")
        XCTAssertGreaterThan(db(formant, atHz: 800), db(formant, atHz: 100) + 10)

        let cluster = PigmentsFilterModel(typeName: "Cluster", shape: .cluster, cutoff: 0.5, resonance: 0.4, amount: 0.8)
        let cutoff = PigmentsDrawings.filterCutoffHz(0.5)
        XCTAssertGreaterThan(db(cluster, atHz: cutoff * 2.3), db(cluster, atHz: cutoff * 1.4) - 0.001 + 0)
        XCTAssertGreaterThan(db(cluster, atHz: cutoff), db(cluster, atHz: cutoff * 30) + 10)
    }

    func testFilterDrawingPutsTheCurveWhereTheResponseIs() {
        let model = PigmentsFilterModel(typeName: "MultiMode", shape: .lowpass, poles: 2, cutoff: 0.55, resonance: 0.2, drive: 0.6)
        let bitmap = render(.filter(model), title: "MultiMode", detail: "Main", name: "filter-lp")
        let plot = PigmentsDrawings.filterPlot(in: area)
        // Curve colour is the accent. At the far left it's at 0 dB, far right it's near the floor.
        let left = bitmap.rows(inColumn: Int(plot.minX) + 6, hex: accent, tolerance: 24)
        let right = bitmap.rows(inColumn: Int(plot.maxX) - 6, hex: accent, tolerance: 24)
        XCTAssertFalse(left.isEmpty)
        XCTAssertFalse(right.isEmpty)
        XCTAssertLessThan(left.min() ?? 999, right.min() ?? 0, "the highs are cut")
        let zeroDB = 272 - (plot.minY + CGFloat((0 - -42.0) / 60.0) * plot.height)
        XCTAssertEqual(Double(left.min() ?? 0), Double(zeroDB), accuracy: 3)
        // The drive hint's bar is drawn, in the amber of the editor's warnings.
        XCTAssertGreaterThan(bitmap.count(hex: 0xE8B13B, tolerance: 20), 30)
        // Cutoff marker: a dashed line in a dimmer accent crosses the plot at the cutoff.
        let x = Int(plot.minX + plot.width * CGFloat(PigmentsDrawings.filterAxisPosition(cutoff: 0.55)))
        XCTAssertGreaterThan(bitmap.nonSurface(in: CGRect(x: x - 1, y: top(plot.maxY), width: 3, height: Int(plot.height))), 20)

        let bypassed = render(.filter(model.with(bypassed: true)))
        XCTAssertLessThan(bypassed.count(hex: accent, tolerance: 24), bitmap.count(hex: accent, tolerance: 24) / 4)
    }

    // MARK: LFO

    func testLfoWaveformMorphsFromSineToTriangleToSquare() {
        func sample(_ waveform: Double, _ phase: Double) -> Double {
            PigmentsDrawings.lfoSample(PigmentsLFOModel(waveform: waveform), phase: phase)
        }
        XCTAssertEqual(sample(0, 0.125), sin(2 * .pi * 0.125), accuracy: 1e-9)
        XCTAssertEqual(sample(0, 0), 0, accuracy: 1e-9, "a zero crossing at the start")
        XCTAssertEqual(sample(1.0 / 3, 0.125), 0.5, accuracy: 1e-9, "a triangle rises linearly")
        XCTAssertEqual(sample(1.0 / 3, 0.25), 1, accuracy: 1e-9)
        XCTAssertEqual(sample(1, 0.1), 1, accuracy: 1e-9)
        XCTAssertEqual(sample(1, 0.9), -1, accuracy: 1e-9)
        XCTAssertGreaterThan(sample(2.0 / 3, 0.05), sample(1.0 / 3, 0.05), "towards square the edges steepen")
        XCTAssertEqual(PigmentsDrawings.lfoShapeName(PigmentsLFOModel(waveform: 0)), "Sine")
        XCTAssertEqual(PigmentsDrawings.lfoShapeName(PigmentsLFOModel(waveform: 1.0 / 3)), "Triangle")
        XCTAssertEqual(PigmentsDrawings.lfoShapeName(PigmentsLFOModel(waveform: 1)), "Square")
    }

    func testLfoSymmetrySmoothAndPolarity() {
        // Symmetry moves the peak: a triangle with symmetry 0.2 peaks at a fifth of the cycle... half of it, to be exact.
        let skewed = PigmentsLFOModel(waveform: 1.0 / 3, symmetry: 0.2)
        XCTAssertEqual(PigmentsDrawings.lfoSample(skewed, phase: 0.2 / 2), 1, accuracy: 1e-9)
        XCTAssertEqual(PigmentsDrawings.lfoSample(PigmentsLFOModel(waveform: 1.0 / 3, symmetry: 0.5), phase: 0.25), 1, accuracy: 1e-9)

        let sharp = PigmentsDrawings.lfoCurve(PigmentsLFOModel(waveform: 1, smooth: 0), count: 200)
        let smooth = PigmentsDrawings.lfoCurve(PigmentsLFOModel(waveform: 1, smooth: 0.8), count: 200)
        XCTAssertEqual(sharp.count, 200)
        let jump = { (a: [Double]) in zip(a, a.dropFirst()).map { abs($0 - $1) }.max() ?? 0 }
        XCTAssertGreaterThan(jump(sharp), 1.5)
        XCTAssertLessThan(jump(smooth), 0.5, "smoothing rounds the edges of a square")

        let unipolar = PigmentsDrawings.lfoCurve(PigmentsLFOModel(waveform: 0, unipolar: true), count: 200)
        XCTAssertGreaterThanOrEqual(unipolar.min() ?? -1, -0.0001)
        XCTAssertLessThanOrEqual(unipolar.max() ?? 2, 1.0001)
        XCTAssertGreaterThan(unipolar.max() ?? 0, 0.95)
        let faded = PigmentsDrawings.lfoCurve(PigmentsLFOModel(waveform: 0, fade: 0.8), count: 200)
        XCTAssertLessThan(abs(faded[10]), 0.2)
        XCTAssertGreaterThan(faded.map(abs).max() ?? 0, 0.8)
    }

    func testLfoDrawingDrawsTheWave() {
        let model = PigmentsLFOModel(waveform: 1.0 / 3, rateText: "2.0 Hz")
        let bitmap = render(.lfo(model), title: "Triangle", name: "lfo-triangle")
        let plot = CGRect(x: area.minX + 14, y: area.minY + 14, width: area.width - 28, height: area.height - 30 - 22)
        // A quarter into the first cycle the triangle is at its peak, three quarters in at its trough.
        let peakX = Int(plot.minX + plot.width * 0.25 / 2 * 1.0)
        let quarter = bitmap.rows(inColumn: peakX, hex: lfoColor)
        let trough = bitmap.rows(inColumn: Int(plot.minX + plot.width * 0.75 / 2), hex: lfoColor)
        XCTAssertFalse(quarter.isEmpty)
        XCTAssertFalse(trough.isEmpty)
        XCTAssertLessThan(quarter.min() ?? 999, trough.min() ?? 0)
        XCTAssertGreaterThan(Double(trough.max() ?? 0) - Double(quarter.min() ?? 0), Double(plot.height) * 0.6)
    }

    // MARK: Engine

    func testWavetableDrawsAMarkerAtThePositionAndTheUnisonVoices() {
        func render(_ position: Double) -> Bitmap {
            let model = PigmentsEngineModel(kind: .wavetable, position: position, positionLabel: "Basic · Position",
                                            bars: [.init(label: "Volume", value: 0.8)],
                                            unison: .init(on: true, voices: 5, detune: 0.4))
            return PanelTestsRender.draw(.engine(model), name: "engine-wavetable-\(Int(position * 100))")
        }
        func markerColumn(_ bitmap: Bitmap) -> Int? {
            // The marker is the only near-white column in the strip's rows, which sit 24 + 14 points below the top.
            let stripTop = Int(area.maxY) - 92 + 0
            _ = stripTop
            var best: (x: Int, count: Int)?
            for x in 18..<300 {
                let count = (0..<272).filter { bitmap.matches(x, $0, hex: 0xF2F2F3, tolerance: 6) }.count
                if count >= 6, count > (best?.count ?? 0) { best = (x, count) }
            }
            return best?.x
        }
        let low = markerColumn(render(0.2)), high = markerColumn(render(0.8))
        XCTAssertNotNil(low)
        XCTAssertNotNil(high)
        XCTAssertLessThan(low ?? 999, high ?? 0)
        // The marker moves in proportion to the position: 60 % of the strip's width.
        XCTAssertEqual(Double((high ?? 0) - (low ?? 0)), 0.6 * (area.width * 0.58 - 24 - 8), accuracy: 6)
        // Five unison voices are five accent dots.
        let bitmap = render(0.5)
        let panel = CGRect(x: area.minX + area.width * 0.62, y: 92 + 30, width: area.width * 0.38 - 14, height: 80)
        let dots = (Int(panel.minX)..<Int(panel.maxX)).filter { x in
            (Int(panel.minY)..<Int(panel.maxY)).contains { bitmap.matches(x, $0, hex: accent, tolerance: 12) }
        }
        XCTAssertGreaterThan(dots.count, 5 * 5, "five 8-point dots")
    }

    func testAnalogDrawsOneBarPerOscillatorProportionalToItsLevel() {
        let model = PigmentsEngineModel(kind: .analog, bars: [.init(label: "Osc 1", value: 1), .init(label: "Osc 2", value: 0.5),
                                                               .init(label: "Osc 3", value: 0), .init(label: "Noise", value: 0.25)],
                                        unison: .init(on: false, voices: 1, detune: 0))
        let bitmap = PanelTestsRender.draw(.engine(model), name: "engine-analog")
        func barHeight(column index: Int) -> Int {
            let left = area.minX + 14, width = (area.width * 0.58 - 24 - 12 * 3) / 4
            let x = Int(left + CGFloat(index) * (width + 12) + width / 2)
            return bitmap.rows(inColumn: x, hex: accent, tolerance: 12).count
        }
        XCTAssertGreaterThan(barHeight(column: 0), barHeight(column: 1))
        XCTAssertEqual(Double(barHeight(column: 1)) / Double(barHeight(column: 0)), 0.5, accuracy: 0.08)
        XCTAssertEqual(barHeight(column: 2), 0)
        XCTAssertEqual(Double(barHeight(column: 3)) / Double(barHeight(column: 0)), 0.25, accuracy: 0.1)
    }

    func testSampleHarmonicAndModalSummariesDraw() {
        let sample = PigmentsEngineModel(kind: .sample, position: 0.4, positionLabel: "Start",
                                         bars: [.init(label: "Volume", value: 0.7), .init(label: "Scan", value: 0.5)],
                                         unison: .init(on: true, voices: 3, detune: 0.2))
        let spectrum = PigmentsDrawings.harmonicSpectrum(partials: 0.5, tilt: 0.5, parity: 0.5)
        let harmonic = PigmentsEngineModel(kind: .harmonic, bars: [.init(label: "Volume", value: 0.8), .init(label: "Partials", value: 0.5)],
                                           spectrum: spectrum)
        let modal = PigmentsEngineModel(kind: .modal, bars: [.init(label: "Volume", value: 0.8), .init(label: "Decay", value: 0.3),
                                                              .init(label: "Brilliance", value: 0.6), .init(label: "Partials", value: 0.9)])
        for (name, model) in [("sample", sample), ("harmonic", harmonic), ("modal", modal)] {
            let bitmap = PanelTestsRender.draw(.engine(model), name: "engine-" + name)
            XCTAssertGreaterThan(bitmap.nonSurface(in: CGRect(x: 20, y: 92 + 30, width: 300, height: 100)), 300, name)
            XCTAssertGreaterThan(bitmap.count(hex: accent, tolerance: 12), 100, name)
        }
        // 8 of 16 partials are on; a brighter tilt keeps the highs up and a darker one drops them; parity mutes half.
        XCTAssertEqual(spectrum.filter { $0 > 0 }.count, 8)
        XCTAssertGreaterThan(spectrum[0], spectrum[7])
        let bright = PigmentsDrawings.harmonicSpectrum(partials: 1, tilt: 1, parity: 0.5)
        let dark = PigmentsDrawings.harmonicSpectrum(partials: 1, tilt: 0, parity: 0.5)
        XCTAssertGreaterThan(bright[10], dark[10])
        let odd = PigmentsDrawings.harmonicSpectrum(partials: 1, tilt: 0.5, parity: 1)
        XCTAssertEqual(odd[1], 0, accuracy: 1e-9)
        XCTAssertGreaterThan(odd[2], 0)
    }

    func testBypassedEngineIsLabelled() {
        let bitmap = PanelTestsRender.draw(.engine(PigmentsEngineModel(kind: .analog, bars: [.init(label: "Osc 1", value: 1)], bypassed: true)))
        XCTAssertGreaterThan(bitmap.count(hex: 0xE8B13B, tolerance: 30), 40)
    }

    // MARK: FX chain

    func testFXChainDrawsNineSlotsHighlightsTheCurrentOneAndFillsDryWet() {
        let types = ["Reverb", "Delay", "None", "Chorus", "Phaser", "Flanger", "Distortion", "None", "Shimmer"]
        let slots = types.enumerated().map { i, type in
            PigmentsFXChainModel.Slot(label: "S\(i)", type: type, bypassed: i == 4)
        }
        let model = PigmentsFXChainModel(slots: slots, current: 1, dryWet: 0.25)
        let bitmap = PanelTestsRender.draw(.fxChain(model), title: "Delay", name: "fx-chain")
        func edge(_ index: Int) -> Int {
            let frame = PigmentsDrawings.fxSlotFrame(index, in: area)
            return bitmap.count(hex: accent, in: CGRect(x: frame.minX - 1, y: CGFloat(top(frame.maxY)) - 1, width: frame.width + 2,
                                                         height: frame.height + 2), tolerance: 12)
        }
        XCTAssertGreaterThan(edge(1), 100, "the current slot has an accent outline")
        for index in [0, 2, 3, 4, 5, 6, 7, 8] { XCTAssertEqual(edge(index), 0, "slot \(index)") }
        // The bypassed slot is marked OFF in amber.
        let off = PigmentsDrawings.fxSlotFrame(4, in: area)
        XCTAssertGreaterThan(bitmap.count(hex: 0xE8B13B, in: CGRect(x: off.maxX - 40, y: CGFloat(top(off.maxY)), width: 40, height: off.height),
                                          tolerance: 30), 8)
        // Dry/wet: a quarter of the bar is filled.
        let track = PigmentsDrawings.fxDryWetFrame(in: area)
        let y = top(track.midY)
        XCTAssertTrue(bitmap.matches(Int(track.minX + track.width * 0.1), y, hex: accent, tolerance: 12))
        XCTAssertTrue(bitmap.matches(Int(track.minX + track.width * 0.22), y, hex: accent, tolerance: 12))
        XCTAssertFalse(bitmap.matches(Int(track.minX + track.width * 0.4), y, hex: accent, tolerance: 12))
        XCTAssertFalse(bitmap.matches(Int(track.minX + track.width * 0.9), y, hex: accent, tolerance: 12))
    }

    // MARK: Modulator placeholder and arp

    func testModulatorPlaceholderDrawsTheCountAndDestinations() {
        let model = PigmentsModulatorModel(name: "Function 1", color: "func", routeCount: 3,
                                           destinations: ["Engine 1 Volume", "F1 Cutoff", "LFO 1 Rate"])
        let bitmap = PanelTestsRender.draw(.modulator(model), title: "Function 1", name: "modulator-routed")
        XCTAssertGreaterThan(bitmap.count(hex: 0x4FD47A, tolerance: 20), 200, "the Function colour frames the count")
        let empty = PanelTestsRender.draw(.modulator(PigmentsModulatorModel(name: "Random 1", color: "rand")), name: "modulator-empty")
        XCTAssertGreaterThan(empty.count(hex: 0xA77BFF, tolerance: 20), 200)
        XCTAssertNotEqual(bitmap.bytes, empty.bytes)
    }

    func testArpDrawsEightSteps() {
        let straight = PanelTestsRender.draw(.arp(PigmentsArpModel(rateText: "120 BPM", playback: "Forward", swing: 0)), name: "arp-straight")
        let swung = PanelTestsRender.draw(.arp(PigmentsArpModel(rateText: "120 BPM", playback: "Forward", swing: 1)), name: "arp-swing")
        XCTAssertGreaterThan(straight.count(hex: accent, tolerance: 12), 400)
        XCTAssertNotEqual(straight.bytes, swung.bytes, "swing moves the off-beat steps")
    }

    func testNoDrawingFallsBackToText() {
        let bitmap = Bitmap()
        XCTAssertFalse(PigmentsDrawings.draw(.none, title: "x", detail: "y", in: area, accent: accent, into: bitmap.context))
    }

    // MARK: Mod rings

    func testModRingsArcFromTheKnobByTheRouteDepth() {
        let center = CGPoint(x: 240, y: 136)
        func angle(_ n: Double) -> CGFloat { 5 * .pi / 4 - CGFloat(n) * 3 * .pi / 2 }
        func hit(_ bitmap: Bitmap, norm n: Double, ring: Int = 0) -> Bool {
            let r = 22 + CGFloat(ring) * 3, a = angle(n)
            let x = center.x + r * cos(a), y = 272 - (center.y + r * sin(a))
            let pink = 0xFF6FB5 as UInt32
            for dx in -1...1 { for dy in -1...1 where bitmap.matches(Int(x.rounded()) + dx, Int(y.rounded()) + dy, hex: pink, tolerance: 30) { return true } }
            return false
        }
        func draw(_ rings: [SoundEditorView.Ring], norm: Double) -> Bitmap {
            let bitmap = Bitmap()
            PanelFace.drawModRings(rings, center: center, norm: norm, into: bitmap.context)
            return bitmap
        }
        // +50 % depth from a quarter reaches three quarters, and not past it or backwards.
        let forward = draw([.init(color: "key", amount: 0.75)], norm: 0.25)
        XCTAssertTrue(hit(forward, norm: 0.4))
        XCTAssertTrue(hit(forward, norm: 0.7))
        XCTAssertFalse(hit(forward, norm: 0.9))
        XCTAssertFalse(hit(forward, norm: 0.1))
        // -50 % reaches back.
        let backward = draw([.init(color: "key", amount: 0.25)], norm: 0.75)
        XCTAssertTrue(hit(backward, norm: 0.6))
        XCTAssertTrue(hit(backward, norm: 0.3))
        XCTAssertFalse(hit(backward, norm: 0.9))
        XCTAssertFalse(hit(backward, norm: 0.1))
        // The arc is clipped at the end of the range.
        let clipped = draw([.init(color: "key", amount: 1)], norm: 0.8)
        XCTAssertTrue(hit(clipped, norm: 0.95))
        XCTAssertFalse(hit(clipped, norm: 0.5))
        // A route with no depth yet is a dot at the knob's value; each route gets its own ring.
        let none = draw([.init(color: "key", amount: 0.5)], norm: 0.5)
        XCTAssertTrue(hit(none, norm: 0.5))
        XCTAssertFalse(hit(none, norm: 0.7))
        let two = draw([.init(color: "key", amount: 0.75), .init(color: "key", amount: 0.25)], norm: 0.5)
        XCTAssertTrue(hit(two, norm: 0.7, ring: 0))
        XCTAssertTrue(hit(two, norm: 0.3, ring: 1))
        XCTAssertFalse(hit(two, norm: 0.7, ring: 1))
        // Staged routes are dashed: fewer pixels than the same solid arc.
        let solid = draw([.init(color: "key", amount: 1)], norm: 0).count(hex: 0xFF6FB5, tolerance: 30)
        let dashed = draw([.init(color: "key", staged: true, amount: 1)], norm: 0).count(hex: 0xFF6FB5, tolerance: 30)
        XCTAssertLessThan(dashed, solid)
        XCTAssertGreaterThan(dashed, solid / 4)
    }

    // MARK: The editor feeds the drawings

    private func catalogPresent() throws {
        let path = Fixture.root.appendingPathComponent("mac/PigmentsKit/Resources/catalog.json").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "catalog.json missing")
    }

    private func face(_ view: SoundEditorView, _ panel: Int = 0) -> [UInt8] {
        MK3DisplayProtocol.rgb565(from: PanelFace.pigmentsEditor(view, panel: panel).render())
    }

    func testEverySectionKindRendersItsDrawingWithTheRealCatalog() throws {
        try catalogPresent()
        let rig = try Rig()
        rig.bind()
        let expected: [String: String] = [
            "envAmp": "envelope", "env2": "envelope", "env3": "envelope", "filter1": "filter", "filter2": "filter",
            "lfo1": "lfo", "lfo2": "lfo", "lfo3": "lfo", "engine1": "engine", "engine2": "engine", "arp": "arp",
            "func1": "modulator", "func2": "modulator", "func3": "modulator", "rand1": "modulator", "rand2": "modulator",
            "rand3": "modulator", "comb1": "modulator", "comb2": "modulator", "comb3": "modulator"
        ]
        var drawn = Set<String>()
        for section in rig.editor.sections {
            rig.go(to: section.id)
            let view = rig.view
            let kind: String
            switch view.visualization.drawing {
            case .none: kind = "none"
            case .envelope: kind = "envelope"
            case .filter: kind = "filter"
            case .lfo: kind = "lfo"
            case .engine: kind = "engine"
            case .fxChain: kind = "fx"
            case .modulator: kind = "modulator"
            case .arp: kind = "arp"
            }
            let want = expected[section.id] ?? (WindowCompiler.fxSections.contains(section.id) ? "fx" : "none")
            XCTAssertEqual(kind, want, section.id)
            let left = face(view, 0)
            savePNG(PanelFace.pigmentsEditor(view, panel: 0).render(), "face-" + section.id)
            savePNG(PanelFace.pigmentsEditor(view, panel: 1).render(), "tiles-" + section.id)
            XCTAssertGreaterThan(Set(left).count, 8, "\(section.id) isn't blank")
            XCTAssertGreaterThan(Set(face(view, 1)).count, 8)
            if kind != "none" {
                var bare = view
                bare.visualization.drawing = .none
                XCTAssertNotEqual(left, face(bare, 0), "\(section.id) draws something beyond the text fallback")
            }
            drawn.insert(kind)
        }
        XCTAssertTrue(drawn.isSuperset(of: ["envelope", "filter", "lfo", "engine", "fx", "modulator", "arp"]), "\(drawn)")
    }

    /// Stages `type` for the section's first menu row (its engine, filter or FX type) the way the hardware does.
    private func stageType(_ rig: Rig, section: String, type: String) throws {
        rig.editor.discard()
        rig.go(to: section)
        rig.editor.closeMenu()
        rig.editor.d8(shift: false)
        XCTAssertTrue(rig.editor.menuOpen)
        rig.editor.menuPush()
        let rows = rig.view.menuRows
        let at = try XCTUnwrap(rows.firstIndex { $0.title == type }, "\(type) in \(rows.map(\.title))")
        let current = try XCTUnwrap(rows.firstIndex { $0.selected })
        rig.editor.menuMove(at - current)
        rig.editor.menuPush()
        rig.editor.closeMenu()
    }

    func testEveryEngineFilterAndFXTypeDrawsFromTheRealCatalog() throws {
        try catalogPresent()
        let rig = try Rig()
        rig.bind()
        for engine in rig.catalog.enums.engineTypes.map(\.name) {
            try stageType(rig, section: "engine1", type: engine)
            let view = rig.view
            guard case let .engine(model) = view.visualization.drawing else { XCTFail("\(engine): no engine drawing"); continue }
            XCTAssertEqual(view.visualization.title, engine)
            XCTAssertEqual(model.kind.rawValue, engine.lowercased(), engine)
            XCTAssertGreaterThan(Set(face(view)).count, 8)
        }
        for filter in rig.catalog.enums.filterTypes.map(\.name) {
            try stageType(rig, section: "filter1", type: filter)
            let view = rig.view
            guard case let .filter(model) = view.visualization.drawing else { XCTFail("\(filter): no filter drawing"); continue }
            XCTAssertTrue(view.visualization.title.hasPrefix(filter), "\(filter): \(view.visualization.title)")
            XCTAssertEqual(model.typeName, filter)
            let samples = stride(from: 0.0, through: 1.0, by: 0.05).map { PigmentsDrawings.filterResponseDB(model, x: $0) }
            XCTAssertTrue(samples.allSatisfy { $0.isFinite }, filter)
            XCTAssertGreaterThan(Set(face(view)).count, 8)
        }
        // Deprecated FX aren't offered in the Structure menu.
        for fx in rig.catalog.enums.fxTypes.map(\.name) where !fx.hasSuffix(" Deprecated") {
            try stageType(rig, section: "fxA1", type: fx)
            guard case let .fxChain(chain) = rig.view.visualization.drawing else { XCTFail("\(fx): no chain"); continue }
            XCTAssertEqual(chain.slots[0].type, fx)
            XCTAssertEqual(rig.view.visualization.title, fx)
            XCTAssertGreaterThan(Set(face(rig.view)).count, 8)
        }
    }

    func testDrawingsFollowTheLiveValuesOfParametersOnOtherSubpages() throws {
        try catalogPresent()
        let rig = try Rig()
        rig.bind()
        // Envelope: Attack is on the ADSR sub-page, the curves on Shape. Change a value in Live and look again after the
        // section is re-entered and the next read has answered.
        rig.go(to: "envAmp")
        guard case let .envelope(before) = rig.view.visualization.drawing else { return XCTFail("no envelope") }
        let attack = try XCTUnwrap(rig.index(ofParamNamed: "Env VCA Attack", in: "envAmp"))
        let curve = try XCTUnwrap(rig.index(ofParamNamed: "Env VCA AttackCurve", in: "envAmp"))
        rig.live[attack] = 0.9
        rig.live[curve] = 0.1
        rig.editor.selectSubpage(1)
        rig.forget()
        rig.clock.addTimeInterval(10)
        rig.editor.selectSubpage(0)
        rig.editor.selectSubpage(1)
        XCTAssertFalse(rig.commands("pigments.read").isEmpty, "stale values are read again when a drawing's section opens")
        rig.pump()
        guard case let .envelope(after) = rig.view.visualization.drawing else { return XCTFail("no envelope") }
        XCTAssertEqual(after.attack, 0.9, accuracy: 1e-9)
        XCTAssertEqual(after.attackCurve, 0.1, accuracy: 1e-9)
        XCTAssertNotEqual(before.attack, after.attack)
        // A fresh cache is not read again.
        rig.forget()
        rig.editor.selectSubpage(0)
        XCTAssertTrue(rig.commands("pigments.read").isEmpty)
    }

    func testVisibleKnobRowsUpdateTheDrawingAndRowsOfAnotherPageAreIgnored() throws {
        try catalogPresent()
        let rig = try Rig()
        rig.bind()
        rig.go(to: "envAmp")
        let page = try XCTUnwrap(rig.editor.currentSubpage)
        func makePage(_ labelOf: (CatalogParam) -> String, norm: Double) throws -> ControlPage {
            let json = "[" + page.slots.map { slot in
                #"{"label":"\#(slot.map { labelOf($0.param) } ?? "")","value":"x","norm":\#(norm)}"#
            }.joined(separator: ",") + "]"
            return try decodePage(#"{"mode":"Device","generation":1,"rows":"# + json + "}")
        }
        let matching = try makePage({ $0.name }, norm: 0.77)
        rig.editor.receive(page: matching)
        guard case let .envelope(a) = rig.editor.view(rows: matching.rows ?? []).visualization.drawing else { return XCTFail() }
        XCTAssertEqual(a.attack, 0.77, accuracy: 1e-9)
        XCTAssertEqual(a.sustain, 0.77, accuracy: 1e-9)
        // Rows that still belong to the previous page (other labels) change nothing.
        let stale = try makePage({ _ in "LFO 1 Frequency" }, norm: 0.1)
        rig.editor.receive(page: stale)
        guard case let .envelope(b) = rig.editor.view(rows: stale.rows ?? []).visualization.drawing else { return XCTFail() }
        XCTAssertEqual(b.attack, 0.77, accuracy: 1e-9)
    }

    func testModRingAmountsComeFromTheRoutes() throws {
        try catalogPresent()
        let rig = try Rig()
        rig.bind()
        let route = try XCTUnwrap(rig.structure.routes.first { $0.destination == "Engine1 Volume" && $0.source == "Macro 2" })
        let volume = try XCTUnwrap(rig.window.params.firstIndex { param in
            rig.catalog.modDestinations.first { $0.token == route.destination }?.paramId == param.id
        }.map { $0 + 1 })
        let spot = try XCTUnwrap(rig.locate(index: volume))
        rig.go(to: spot.section)
        rig.editor.selectSubpage(spot.subpage)
        let ring = try XCTUnwrap(rig.view.tiles[spot.knob].rings.first { $0.color == "macro" })
        XCTAssertEqual(ring.amount, route.amount, accuracy: 1e-9)
        XCTAssertFalse(ring.staged)
        // The strongest route comes first.
        let rings = rig.view.tiles[spot.knob].rings
        XCTAssertEqual(rings, rings.sorted { abs($0.amount - 0.5) > abs($1.amount - 0.5) })
        XCTAssertGreaterThan(Set(face(rig.view, 1)).count, 8)
    }

    func testArpSectionRendersFromItsRateParameters() throws {
        try catalogPresent()
        let rig = try Rig()
        rig.bind()
        rig.go(to: "arp")
        guard case let .arp(model) = rig.view.visualization.drawing else { return XCTFail("no arp drawing") }
        XCTAssertFalse(model.rateText.isEmpty)
        XCTAssertFalse(model.playback.isEmpty)
        XCTAssertGreaterThan(Set(face(rig.view)).count, 8)
    }
}

/// Renders into the editor's visualization rect.
private enum PanelTestsRender {
    static func draw(_ drawing: PigmentsDrawing, title: String = "Title", detail: String = "Detail", name: String? = nil) -> Bitmap {
        render(drawing, title: title, detail: detail, name: name)
    }
}

private extension PigmentsFilterModel {
    func with(resonance: Double? = nil, bypassed: Bool? = nil) -> PigmentsFilterModel {
        var copy = self
        if let resonance { copy.resonance = resonance }
        if let bypassed { copy.bypassed = bypassed }
        return copy
    }
}
