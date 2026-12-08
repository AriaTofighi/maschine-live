import CoreGraphics
import Foundation

// MARK: - Models

/// What the left display draws for the section the Pigments editor is on. Every model is plain normalised values (0...1 as
/// Live reports them) plus a few names, so the drawings are pure functions of the model and can be tested offscreen.
public enum PigmentsDrawing: Equatable {
    case none
    case envelope(PigmentsEnvelopeModel)
    case filter(PigmentsFilterModel)
    case lfo(PigmentsLFOModel)
    case engine(PigmentsEngineModel)
    case fxChain(PigmentsFXChainModel)
    case modulator(PigmentsModulatorModel)
    case arp(PigmentsArpModel)
}

/// Env Amp / Env 2 / Env 3. Times are normalised parameter values; `PigmentsDrawings.envelopeSeconds` converts them.
public struct PigmentsEnvelopeModel: Equatable {
    public var attack: Double
    public var decay: Double
    public var sustain: Double
    public var release: Double
    /// 0.5 is linear; below bends exponential, above logarithmic.
    public var attackCurve: Double
    public var decayCurve: Double
    /// ADR mode: the gate length is ignored, so the drawing has no sustain hold.
    public var adr: Bool
    /// Release follows the decay's duration and slope.
    public var releaseLinked: Bool
    public var color: String

    public init(attack: Double = 0.1, decay: Double = 0.3, sustain: Double = 1, release: Double = 0.2, attackCurve: Double = 0.5,
                decayCurve: Double = 0.5, adr: Bool = false, releaseLinked: Bool = false, color: String = "env") {
        self.attack = attack
        self.decay = decay
        self.sustain = sustain
        self.release = release
        self.attackCurve = attackCurve
        self.decayCurve = decayCurve
        self.adr = adr
        self.releaseLinked = releaseLinked
        self.color = color
    }
}

/// Filter 1 / Filter 2: a magnitude response approximated from cutoff, resonance and the filter type.
public struct PigmentsFilterModel: Equatable {
    public enum Shape: String, Equatable {
        case lowpass, highpass, bandpass, notch, comb, phaser, formant, cluster
        /// SEM: a continuous morph between band pass, low pass, notch and high pass (`morph`).
        case sem
    }

    public var typeName: String
    public var shape: Shape
    /// 1 (LPG), 2 (biquad), 4 (ladder) or 8 (Surgeon) poles; ignored by the shapes that aren't low or high pass.
    public var poles: Int
    public var cutoff: Double
    public var resonance: Double
    /// SEM mode, Formant vowel or Comb frequency, 0...1.
    public var morph: Double
    /// Comb gain, Phaser feedback, Cluster/Formant shift: 0...1.
    public var amount: Double
    /// Comb type: feedback inverted.
    public var negative: Bool
    /// The filter's drive knob where its type has one.
    public var drive: Double?
    public var bypassed: Bool
    /// Words for the drawing's caption, such as "Notch" for a SEM morph.
    public var modeName: String

    public init(typeName: String = "", shape: Shape = .lowpass, poles: Int = 2, cutoff: Double = 1, resonance: Double = 0,
                morph: Double = 0, amount: Double = 0.5, negative: Bool = false, drive: Double? = nil, bypassed: Bool = false,
                modeName: String = "") {
        self.typeName = typeName
        self.shape = shape
        self.poles = poles
        self.cutoff = cutoff
        self.resonance = resonance
        self.morph = morph
        self.amount = amount
        self.negative = negative
        self.drive = drive
        self.bypassed = bypassed
        self.modeName = modeName
    }
}

public struct PigmentsLFOModel: Equatable {
    /// Pigments' Waveform knob is a continuous morph (sine, triangle, then towards square), not a list.
    public var waveform: Double
    public var symmetry: Double
    public var smooth: Double
    public var unipolar: Bool
    public var phase: Double
    public var fade: Double
    public var rateText: String
    public var color: String

    public init(waveform: Double = 0, symmetry: Double = 0.5, smooth: Double = 0, unipolar: Bool = false, phase: Double = 0,
                fade: Double = 0, rateText: String = "", color: String = "lfo") {
        self.waveform = waveform
        self.symmetry = symmetry
        self.smooth = smooth
        self.unipolar = unipolar
        self.phase = phase
        self.fade = fade
        self.rateText = rateText
        self.color = color
    }
}

public struct PigmentsEngineModel: Equatable {
    public enum Kind: String, Equatable { case wavetable, analog, sample, harmonic, modal, unknown }

    public struct Bar: Equatable {
        public var label: String
        public var value: Double
        public init(label: String, value: Double) {
            self.label = label
            self.value = value
        }
    }

    public struct Unison: Equatable {
        public var on: Bool
        public var voices: Int
        /// Detune as a fraction of its range, 0...1.
        public var detune: Double
        public init(on: Bool = true, voices: Int = 1, detune: Double = 0) {
            self.on = on
            self.voices = voices
            self.detune = detune
        }
    }

    public var kind: Kind
    /// Wavetable position, or Sample start.
    public var position: Double?
    public var positionLabel: String
    public var bars: [Bar]
    /// Harmonic: relative partial levels.
    public var spectrum: [Double]
    public var unison: Unison?
    public var bypassed: Bool

    public init(kind: Kind = .unknown, position: Double? = nil, positionLabel: String = "", bars: [Bar] = [], spectrum: [Double] = [],
                unison: Unison? = nil, bypassed: Bool = false) {
        self.kind = kind
        self.position = position
        self.positionLabel = positionLabel
        self.bars = bars
        self.spectrum = spectrum
        self.unison = unison
        self.bypassed = bypassed
    }
}

public struct PigmentsFXChainModel: Equatable {
    public struct Slot: Equatable {
        public var label: String
        public var type: String
        public var bypassed: Bool
        public init(label: String, type: String, bypassed: Bool = false) {
            self.label = label
            self.type = type
            self.bypassed = bypassed
        }
    }

    /// A1 A2 A3 B1 B2 B3 Aux1 Aux2 Aux3.
    public var slots: [Slot]
    public var current: Int
    public var dryWet: Double?

    public init(slots: [Slot] = [], current: Int = 0, dryWet: Double? = nil) {
        self.slots = slots
        self.current = current
        self.dryWet = dryWet
    }
}

/// Function, Random and Combinate have no curve to draw yet: a count of routed destinations stands in for it.
public struct PigmentsModulatorModel: Equatable {
    public var name: String
    public var detail: String
    public var color: String
    public var routeCount: Int
    public var destinations: [String]

    public init(name: String = "", detail: String = "", color: String = "internal", routeCount: Int = 0, destinations: [String] = []) {
        self.name = name
        self.detail = detail
        self.color = color
        self.routeCount = routeCount
        self.destinations = destinations
    }
}

public struct PigmentsArpModel: Equatable {
    public var rateText: String
    public var playback: String
    /// 0 (straight) ... 1 (swing 75 %).
    public var swing: Double
    public var polyRhythm: Double

    public init(rateText: String = "", playback: String = "", swing: Double = 0, polyRhythm: Double = 0) {
        self.rateText = rateText
        self.playback = playback
        self.swing = swing
        self.polyRhythm = polyRhythm
    }
}

// MARK: - Drawings

/// The Pigments editor's drawings. Rects are in CoreGraphics' bottom-left space, like `PanelFace.box`. Drawing allocates
/// only small point arrays and reads nothing from disk, so it can run on every face update.
public enum PigmentsDrawings {
    typealias RGB = PanelFace.RGB

    // MARK: Mappings (from Pigments.xml)

    /// `Exp(k)` mapping: `(e^(k n) - 1) / (e^k - 1)` over `min...max`.
    public static func expMap(_ n: Double, k: Double, min lo: Double, max hi: Double) -> Double {
        let n = Swift.max(0, Swift.min(1, n))
        return lo + (hi - lo) * (exp(k * n) - 1) / (exp(k) - 1)
    }

    /// `X(p)` mapping: `n^p` over `min...max`.
    public static func powMap(_ n: Double, p: Double, min lo: Double, max hi: Double) -> Double {
        lo + (hi - lo) * pow(Swift.max(0, Swift.min(1, n)), p)
    }

    public enum EnvelopeSegment { case attack, decay, release }

    /// Seconds for an envelope time parameter: Attack 0...20 s, Decay and Release 1 ms...20 s, all `X(4)`.
    public static func envelopeSeconds(_ n: Double, _ segment: EnvelopeSegment) -> Double {
        switch segment {
        case .attack: return powMap(n, p: 4, min: 0, max: 20)
        case .decay, .release: return powMap(n, p: 4, min: 0.001, max: 20)
        }
    }

    public static func lfoHz(_ n: Double) -> Double { expMap(n, k: 8, min: 0.01, max: 200) }
    public static func filterCutoffHz(_ n: Double) -> Double { expMap(n, k: 7.1, min: 20, max: 20000) }
    /// Unison Voices 1...8.
    public static func unisonVoices(_ n: Double) -> Int { 1 + Int((Swift.max(0, Swift.min(1, n)) * 7).rounded()) }

    public static func formatSeconds(_ s: Double) -> String {
        if s < 0.01 { return String(format: "%.1f ms", s * 1000) }
        if s < 1 { return String(format: "%.0f ms", s * 1000) }
        if s < 10 { return String(format: "%.2f s", s) }
        return String(format: "%.1f s", s)
    }

    public static func formatHz(_ hz: Double) -> String {
        if hz >= 1000 { return String(format: "%.1f kHz", hz / 1000) }
        if hz >= 100 { return String(format: "%.0f Hz", hz) }
        return String(format: "%.1f Hz", hz)
    }

    // MARK: Colours

    private static func color(_ group: String) -> RGB { PanelFace.sourceColor(group) }

    private static func rgb(_ hex: UInt32) -> RGB { RGB(Int(hex)) }

    // MARK: Entry point

    /// Draws `drawing` into `rect`: a header with `title` and `detail`, then the picture. Returns false (and draws nothing)
    /// for `.none`, so the caller can fall back to text.
    @discardableResult
    public static func draw(_ drawing: PigmentsDrawing, title: String, detail: String, in rect: CGRect, accent: UInt32,
                            into c: CGContext) -> Bool {
        let accent = rgb(accent)
        switch drawing {
        case .none:
            return false
        case let .envelope(m):
            header(title, detail, in: rect, into: c)
            drawEnvelope(m, in: rect, into: c)
        case let .filter(m):
            header(title, detail, in: rect, into: c)
            drawFilter(m, in: rect, accent: accent, into: c)
        case let .lfo(m):
            header(title, detail, in: rect, into: c)
            drawLFO(m, in: rect, into: c)
        case let .engine(m):
            header(title, detail, in: rect, into: c)
            drawEngine(m, in: rect, accent: accent, into: c)
        case let .fxChain(m):
            header(title, detail, in: rect, into: c)
            drawFXChain(m, in: rect, accent: accent, into: c)
        case let .modulator(m):
            header(title, detail, in: rect, into: c)
            drawModulator(m, in: rect, into: c)
        case let .arp(m):
            header(title, detail, in: rect, into: c)
            drawArp(m, in: rect, accent: accent, into: c)
        }
        return true
    }

    /// Screen y of a point `down` points below the top of `rect`, for `PanelFace.text`'s baseline.
    private static func baseline(_ rect: CGRect, _ down: CGFloat) -> CGFloat { PanelFace.H - (rect.maxY - down) }

    private static func header(_ title: String, _ detail: String, in rect: CGRect, into c: CGContext) {
        let detailWidth = detail.isEmpty ? 0 : min(220, PanelFace.measure(detail, size: 12, weight: .medium))
        PanelFace.text(detail, rect.maxX - 12, baseline(rect, 17), size: 12, weight: .medium, color: .secondary, width: 220,
                       align: .right, into: c)
        PanelFace.text(title, rect.minX + 12, baseline(rect, 17), size: 13, weight: .semibold,
                       width: rect.width - 36 - detailWidth, into: c)
    }

    private static func line(_ points: [CGPoint], _ color: RGB, width: CGFloat, into c: CGContext) {
        guard let first = points.first else { return }
        c.saveGState()
        c.setStrokeColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
        c.setLineWidth(width)
        c.setLineJoin(.round)
        c.setLineCap(.round)
        c.move(to: first)
        for point in points.dropFirst() { c.addLine(to: point) }
        c.strokePath()
        c.restoreGState()
    }

    /// The area under a curve down to `baseY`, in a dimmed `color`.
    private static func area(_ points: [CGPoint], to baseY: CGFloat, _ color: RGB, into c: CGContext) {
        guard let first = points.first, let last = points.last else { return }
        c.saveGState()
        c.setFillColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
        c.move(to: CGPoint(x: first.x, y: baseY))
        for point in points { c.addLine(to: point) }
        c.addLine(to: CGPoint(x: last.x, y: baseY))
        c.closePath()
        c.fillPath()
        c.restoreGState()
    }

    private static func line(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ color: RGB,
                             dashed: Bool = false, into c: CGContext) {
        c.saveGState()
        c.setStrokeColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
        c.setLineWidth(1)
        if dashed { c.setLineDash(phase: 0, lengths: [3, 3]) }
        c.move(to: CGPoint(x: x0, y: y0))
        c.addLine(to: CGPoint(x: x1, y: y1))
        c.strokePath()
        c.restoreGState()
    }

    /// A horizontal bar: a track with `fraction` filled from the left.
    private static func bar(_ frame: CGRect, fraction: Double, _ color: RGB, track: RGB = .high, into c: CGContext) {
        PanelFace.fill(frame, track, radius: frame.height / 2, into: c)
        let width = Swift.max(frame.height, frame.width * CGFloat(Swift.max(0, Swift.min(1, fraction))))
        if fraction > 0.003 { PanelFace.fill(CGRect(x: frame.minX, y: frame.minY, width: width, height: frame.height), color,
                                             radius: frame.height / 2, into: c) }
    }

    // MARK: Envelope

    /// Positions of an envelope drawing, in the rect's coordinates. The tests use it to look for the curve.
    public struct EnvelopeLayout: Equatable {
        public var plot: CGRect
        public var attackStart: CGFloat
        public var attackEnd: CGFloat
        public var decayEnd: CGFloat
        public var sustainEnd: CGFloat
        public var releaseEnd: CGFloat
        /// y of the maximum level, of zero, and of the sustain level.
        public var peakY: CGFloat
        public var baseY: CGFloat
        public var sustainY: CGFloat
    }

    /// A segment's width on the shared time axis: logarithmic in its duration so a 2 ms attack and a 5 s release both show.
    static func timeWeight(_ seconds: Double) -> Double { 0.15 + log10(1 + 500 * seconds) / log10(10001) }

    public static func envelopeLayout(_ m: PigmentsEnvelopeModel, in rect: CGRect) -> EnvelopeLayout {
        let plot = CGRect(x: rect.minX + 14, y: rect.minY + 22, width: rect.width - 28, height: rect.height - 22 - 32)
        let a = timeWeight(envelopeSeconds(m.attack, .attack))
        let d = timeWeight(envelopeSeconds(m.decay, .decay))
        let r = timeWeight(envelopeSeconds(m.releaseLinked ? m.decay : m.release, .release))
        let hold = m.adr ? 0 : 0.45
        let total = a + d + hold + r
        let unit = plot.width / CGFloat(total)
        let x0 = plot.minX
        let x1 = x0 + CGFloat(a) * unit
        let x2 = x1 + CGFloat(d) * unit
        let x3 = x2 + CGFloat(hold) * unit
        let sustain = CGFloat(Swift.max(0, Swift.min(1, m.sustain)))
        return EnvelopeLayout(plot: plot, attackStart: x0, attackEnd: x1, decayEnd: x2, sustainEnd: x3, releaseEnd: plot.maxX,
                              peakY: plot.maxY, baseY: plot.minY, sustainY: plot.minY + sustain * plot.height)
    }

    /// 0...1 progress of a segment with a curve parameter; positive `bend` rises fast first, negative slowly first.
    static func bendShape(_ u: Double, bend: Double) -> Double {
        let k = (bend - 0.5) * 40 * 0.3
        if abs(k) < 0.01 { return u }
        return (1 - exp(-k * u)) / (1 - exp(-k))
    }

    private static func drawEnvelope(_ m: PigmentsEnvelopeModel, in rect: CGRect, into c: CGContext) {
        let g = envelopeLayout(m, in: rect)
        let color = color(m.color)
        let sustain = Swift.max(0, Swift.min(1, m.sustain))
        let span = g.peakY - g.baseY
        func yFor(_ level: Double) -> CGFloat { g.baseY + CGFloat(level) * span }

        line(g.plot.minX, g.baseY, g.plot.maxX, g.baseY, .high, into: c)
        for x in [g.attackEnd, g.decayEnd, g.sustainEnd] where x > g.plot.minX + 1 && x < g.plot.maxX - 1 {
            line(x, g.baseY, x, g.peakY, .high, dashed: true, into: c)
        }

        var points = [CGPoint]()
        points.reserveCapacity(80)
        let steps = 20
        for i in 0...steps {
            let u = Double(i) / Double(steps)
            points.append(CGPoint(x: g.attackStart + (g.attackEnd - g.attackStart) * CGFloat(u),
                                  y: yFor(bendShape(u, bend: m.attackCurve))))
        }
        for i in 1...steps {
            let u = Double(i) / Double(steps)
            points.append(CGPoint(x: g.attackEnd + (g.decayEnd - g.attackEnd) * CGFloat(u),
                                  y: yFor(1 - (1 - sustain) * bendShape(u, bend: m.decayCurve))))
        }
        if !m.adr { points.append(CGPoint(x: g.sustainEnd, y: yFor(sustain))) }
        let releaseBend = m.releaseLinked ? m.decayCurve : 0.375
        for i in 1...steps {
            let u = Double(i) / Double(steps)
            points.append(CGPoint(x: g.sustainEnd + (g.releaseEnd - g.sustainEnd) * CGFloat(u),
                                  y: yFor(sustain * (1 - bendShape(u, bend: releaseBend)))))
        }
        area(points, to: g.baseY, color.mixed(into: .surface, 0.22), into: c)
        line(points, color, width: 2, into: c)
        if !m.adr {
            line(g.decayEnd, g.sustainY, g.sustainEnd, g.sustainY, color.mixed(into: .surface, 0.55), dashed: true, into: c)
        }

        // Times under their segments, where there is room for them.
        func label(_ text: String, from x0: CGFloat, to x1: CGFloat) {
            guard x1 - x0 > 46 else { return }
            PanelFace.text(text, (x0 + x1) / 2, baseline(rect, rect.height - 8), size: 11, weight: .medium, color: .secondary,
                           width: x1 - x0, align: .center, into: c)
        }
        label("A " + formatSeconds(envelopeSeconds(m.attack, .attack)), from: g.attackStart, to: g.attackEnd)
        label("D " + formatSeconds(envelopeSeconds(m.decay, .decay)), from: g.attackEnd, to: g.decayEnd)
        label(m.adr ? "" : "S \(Int((sustain * 100).rounded()))%", from: g.decayEnd, to: g.sustainEnd)
        label("R " + formatSeconds(envelopeSeconds(m.releaseLinked ? m.decay : m.release, .release)), from: g.sustainEnd, to: g.releaseEnd)
    }

    // MARK: LFO

    /// The waveform at `phase` (0...1): sine, then triangle at morph 1, then a triangle driven harder and harder into
    /// clipping towards a square at morph 3.
    static func lfoWave(phase: Double, morph: Double) -> Double {
        let p = phase - floor(phase)
        let sine = sin(2 * .pi * p)
        let triangle = 2 / Double.pi * asin(sine)
        if morph <= 1 { return sine + (triangle - sine) * morph }
        if morph >= 3 { return sine >= 0 ? 1 : -1 }
        return Swift.max(-1, Swift.min(1, triangle * pow(40, (morph - 1) / 2)))
    }

    /// One sample of the drawn LFO: -1...1 (0...1 when unipolar).
    public static func lfoSample(_ m: PigmentsLFOModel, phase: Double) -> Double {
        let s = Swift.max(0.02, Swift.min(0.98, m.symmetry))
        var p = phase + m.phase
        p -= floor(p)
        // Symmetry stretches the rising half over `s` of the cycle.
        let warped = p < s ? 0.5 * p / s : 0.5 + 0.5 * (p - s) / (1 - s)
        let y = lfoWave(phase: warped, morph: m.waveform * 3)
        return m.unipolar ? (y + 1) / 2 : y
    }

    /// The points of two cycles, smoothed by a one-pole low-pass and faded in by the Fade time. `count` points.
    public static func lfoCurve(_ m: PigmentsLFOModel, count: Int = 200) -> [Double] {
        let cycles = 2.0
        let warmup = 2 * count
        let perCycle = Double(count) / cycles
        let tau = 0.4 * Swift.max(0, Swift.min(1, m.smooth))
        let alpha = tau < 0.002 ? 1 : 1 - exp(-1 / (perCycle * tau))
        var state = lfoSample(m, phase: -Double(warmup) / perCycle)
        var out = [Double]()
        out.reserveCapacity(count)
        for i in -warmup..<count {
            let value = lfoSample(m, phase: Double(i) / perCycle)
            state += alpha * (value - state)
            if i >= 0 {
                var y = state
                if m.fade > 0.03 {
                    let ramp = Swift.min(1, Double(i) / (perCycle * 2 * m.fade))
                    y *= ramp
                }
                out.append(y)
            }
        }
        return out
    }

    public static func lfoShapeName(_ m: PigmentsLFOModel) -> String {
        let w = m.waveform * 3
        let base: String
        switch w {
        case ..<0.15: base = "Sine"
        case ..<0.85: base = "Sine to Triangle"
        case ..<1.15: base = "Triangle"
        case ..<2.85: base = "Triangle to Square"
        default: base = "Square"
        }
        if abs(m.symmetry - 0.5) > 0.12 { return base + (m.symmetry < 0.5 ? " · skewed left" : " · skewed right") }
        return base
    }

    private static func drawLFO(_ m: PigmentsLFOModel, in rect: CGRect, into c: CGContext) {
        let color = color(m.color)
        let plot = CGRect(x: rect.minX + 14, y: rect.minY + 14, width: rect.width - 28, height: rect.height - 30 - 22)
        let samples = lfoCurve(m, count: 160)
        let mid = plot.midY
        line(plot.minX, m.unipolar ? plot.minY : mid, plot.maxX, m.unipolar ? plot.minY : mid, .high, dashed: !m.unipolar, into: c)
        var points = [CGPoint]()
        points.reserveCapacity(samples.count)
        for (i, y) in samples.enumerated() {
            let x = plot.minX + plot.width * CGFloat(i) / CGFloat(samples.count - 1)
            let screenY = m.unipolar ? plot.minY + CGFloat(y) * plot.height : mid + CGFloat(y) * plot.height / 2 * 0.92
            points.append(CGPoint(x: x, y: screenY))
        }
        area(points, to: m.unipolar ? plot.minY : mid, color.mixed(into: .surface, 0.18), into: c)
        line(points, color, width: 2, into: c)
        // Cycle boundaries.
        for k in 1..<2 { line(plot.minX + plot.width * CGFloat(k) / 2, plot.minY, plot.minX + plot.width * CGFloat(k) / 2, plot.maxY, .high, dashed: true, into: c) }
        var notes = [String]()
        notes.append(m.unipolar ? "Unipolar" : "Bipolar")
        if m.smooth > 0.02 { notes.append("Smooth \(Int((m.smooth * 100).rounded()))%") }
        if m.fade > 0.03 { notes.append("Fade in") }
        PanelFace.text(notes.joined(separator: " · "), rect.minX + 14, baseline(rect, rect.height - 6), size: 11, weight: .medium,
                       color: .secondary, width: rect.width - 130, into: c)
        PanelFace.text(m.rateText, rect.maxX - 14, baseline(rect, rect.height - 6), size: 12, weight: .semibold, width: 110,
                       align: .right, into: c)
    }

    // MARK: Filter

    private static let dbTop = 18.0
    private static let dbBottom = -42.0

    /// Position on the log frequency axis (20 Hz at 0, 20 kHz at 1) of a cutoff parameter value.
    public static func filterAxisPosition(cutoff: Double) -> Double {
        Swift.max(0, Swift.min(1, log10(filterCutoffHz(cutoff) / 20) / 3))
    }

    private static func lowpassMagnitude(r: Double, poles: Int, resonance: Double) -> Double {
        switch poles {
        case 4:
            // The ladder: 1 / ((1 + jr)^4 + k), k = 4 at self-oscillation.
            let k = 3.9 * resonance
            let re = (1 - r * r) * (1 - r * r) - 4 * r * r + k
            let im = 4 * r * (1 - r * r)
            return 1 / Swift.max(1e-6, (re * re + im * im).squareRoot())
        case 2:
            let q = 0.707 * pow(20, resonance)
            let a = 1 - r * r
            return 1 / Swift.max(1e-6, (a * a + (r / q) * (r / q)).squareRoot())
        default:
            let slope = 1 / (1 + pow(r, Double(2 * poles))).squareRoot()
            let bump = resonance * (poles >= 4 ? 3.0 : 0) * exp(-pow(log(Swift.max(r, 1e-6)), 2) / (2 * 0.12 * 0.12))
            return slope * (1 + bump)
        }
    }

    private static func biquadBandpass(r: Double, q: Double) -> Double {
        let a = 1 - r * r
        return (r / q) / Swift.max(1e-6, (a * a + (r / q) * (r / q)).squareRoot())
    }

    private static func biquadNotch(r: Double, q: Double) -> Double {
        let a = 1 - r * r
        return abs(a) / Swift.max(1e-6, (a * a + (r / q) * (r / q)).squareRoot())
    }

    private static func formantFrequencies(_ vowel: Double) -> [Double] {
        let table: [[Double]] = [[800, 1150, 2900], [400, 1600, 2700], [350, 1700, 2700], [450, 800, 2830], [325, 700, 2530]]
        let position = Swift.max(0, Swift.min(1, vowel)) * Double(table.count - 1)
        let low = Int(position.rounded(.down)), high = Swift.min(table.count - 1, low + 1)
        let t = position - Double(low)
        return (0..<3).map { table[low][$0] + (table[high][$0] - table[low][$0]) * t }
    }

    /// Magnitude in dB at `x` on the log frequency axis (0 = 20 Hz, 1 = 20 kHz). An approximation from cutoff, resonance and
    /// the type's family, not a model of Pigments' filters.
    public static func filterResponseDB(_ m: PigmentsFilterModel, x: Double) -> Double {
        let f = 20 * pow(1000, x)
        let fc = filterCutoffHz(m.cutoff)
        let r = f / fc
        let res = Swift.max(0, Swift.min(1, m.resonance))
        var mag: Double
        switch m.shape {
        case .lowpass:
            mag = lowpassMagnitude(r: r, poles: m.poles, resonance: res)
        case .highpass:
            mag = lowpassMagnitude(r: 1 / r, poles: m.poles, resonance: res)
        case .bandpass:
            mag = biquadBandpass(r: r, q: 0.7 + 12 * res)
        case .notch:
            mag = biquadNotch(r: r, q: 0.7 + 6 * res)
        case .sem:
            let q = 0.707 * pow(20, res)
            let anchors: [(Double, Double)] = [
                (0, biquadBandpass(r: r, q: q * 2)),
                (0.175, lowpassMagnitude(r: r, poles: 2, resonance: res)),
                (0.55, biquadNotch(r: r, q: q)),
                (1, lowpassMagnitude(r: 1 / r, poles: 2, resonance: res))
            ]
            let morph = Swift.max(0, Swift.min(1, m.morph))
            mag = anchors[3].1
            for i in 0..<3 where morph <= anchors[i + 1].0 {
                let t = (morph - anchors[i].0) / (anchors[i + 1].0 - anchors[i].0)
                mag = anchors[i].1 + (anchors[i + 1].1 - anchors[i].1) * t
                break
            }
        case .comb:
            let f0 = expMap(m.morph, k: 6, min: 20, max: 20000)
            let g = 0.05 + 0.9 * Swift.max(0, Swift.min(1, m.amount))
            let cosine = cos(2 * .pi * f / f0)
            let denominator = 1 + g * g - 2 * g * cosine * (m.negative ? -1 : 1)
            mag = (1 - g) / Swift.max(1e-6, denominator.squareRoot())
        case .phaser:
            let g = 0.6 + 0.35 * Swift.max(0, Swift.min(1, m.amount))
            let phase = 8 * atan(r)
            mag = (1 + g * g + 2 * g * cos(phase)).squareRoot() / (1 + g)
        case .formant:
            let shift = pow(2, (m.amount - 0.5) * 2)
            let q = 6 + 10 * res
            let levels = [1.0, 0.6, 0.35]
            var sum = 0.0
            for (i, fi) in formantFrequencies(m.morph).enumerated() {
                let ratio = f / (fi * shift)
                let detune = (ratio - 1 / ratio) * q
                sum += levels[i] / (1 + detune * detune).squareRoot()
            }
            mag = sum * 0.9 + 0.01
        case .cluster:
            let spread = 1.5 * Swift.max(0, Swift.min(1, m.amount))
            let q = 3 + 10 * res
            var sum = 0.0
            for i in -1...1 { sum += biquadBandpass(r: r / pow(2, spread * Double(i)), q: q) }
            mag = sum / 1.6 + 0.01
        }
        return Swift.max(dbBottom - 6, Swift.min(dbTop + 6, 20 * log10(Swift.max(mag, 1e-6))))
    }

    /// Where the response drawing puts `db` between its plot's bottom and top.
    static func filterY(db: Double, plot: CGRect) -> CGFloat {
        let t = (Swift.max(dbBottom, Swift.min(dbTop, db)) - dbBottom) / (dbTop - dbBottom)
        return plot.minY + CGFloat(t) * plot.height
    }

    /// The plot rect of a filter drawing.
    public static func filterPlot(in rect: CGRect) -> CGRect {
        CGRect(x: rect.minX + 14, y: rect.minY + 22, width: rect.width - 28, height: rect.height - 22 - 30)
    }

    private static func drawFilter(_ m: PigmentsFilterModel, in rect: CGRect, accent: RGB, into c: CGContext) {
        let plot = filterPlot(in: rect)
        // 100 Hz, 1 kHz and 10 kHz guides.
        for (hz, name) in [(100.0, "100"), (1000.0, "1k"), (10000.0, "10k")] {
            let x = plot.minX + plot.width * CGFloat(log10(hz / 20) / 3)
            line(x, plot.minY, x, plot.maxY, .high, into: c)
            PanelFace.text(name, x, baseline(rect, rect.height - 19), size: 10, weight: .medium, color: .tertiary, width: 40,
                           align: .center, into: c)
        }
        line(plot.minX, filterY(db: 0, plot: plot), plot.maxX, filterY(db: 0, plot: plot), .ring, dashed: true, into: c)

        if m.bypassed {
            line(plot.minX, filterY(db: 0, plot: plot), plot.maxX, filterY(db: 0, plot: plot), .tertiary, into: c)
            PanelFace.text("Bypassed", plot.midX, baseline(rect, 80), size: 15, weight: .semibold, color: .tertiary, width: 200,
                           align: .center, into: c)
            return
        }

        let count = Int(plot.width.rounded())
        var points = [CGPoint]()
        points.reserveCapacity(count + 1)
        for i in 0...count {
            let x = Double(i) / Double(count)
            points.append(CGPoint(x: plot.minX + plot.width * CGFloat(x),
                                  y: filterY(db: filterResponseDB(m, x: x), plot: plot)))
        }
        area(points, to: plot.minY, accent.mixed(into: .surface, 0.2), into: c)
        line(points, accent, width: 2, into: c)

        if m.shape != .comb && m.shape != .formant {
            let cx = plot.minX + plot.width * CGFloat(filterAxisPosition(cutoff: m.cutoff))
            line(cx, plot.minY, cx, plot.maxY, accent.mixed(into: .surface, 0.6), dashed: true, into: c)
        }
        PanelFace.text("Cutoff " + formatHz(filterCutoffHz(m.cutoff)) + " · Res \(Int((m.resonance * 100).rounded()))%",
                       rect.minX + 14, baseline(rect, rect.height - 14 + 10), size: 11, weight: .medium, color: .secondary,
                       width: rect.width - 140, into: c)
        if let drive = m.drive {
            let track = CGRect(x: rect.maxX - 74, y: rect.minY + 8, width: 60, height: 6)
            bar(track, fraction: drive, .mute, into: c)
            PanelFace.text("Drive", track.minX - 6, baseline(rect, rect.height - 6), size: 11, weight: .medium, color: .secondary,
                           width: 50, align: .right, into: c)
        }
    }

    // MARK: Engine

    public static func harmonicSpectrum(partials: Double, tilt: Double, parity: Double, count: Int = 16) -> [Double] {
        let active = Swift.max(1, Int((Swift.max(0, Swift.min(1, partials)) * Double(count)).rounded()))
        let slope = (Swift.max(0, Swift.min(1, tilt)) - 0.5) * 2
        // 0.5 keeps every partial; towards 1 the even ones fade (odd only), towards 0 the odd ones.
        let even = Swift.max(0, Swift.min(1, 1 - Swift.max(0, parity - 0.5) * 2))
        let odd = Swift.max(0, Swift.min(1, 1 - Swift.max(0, 0.5 - parity) * 2))
        return (0..<count).map { i in
            guard i < active else { return 0 }
            // Partial 1 is the fundamental; a positive tilt brightens, a negative one darkens.
            let level = pow(Double(i + 1), -1 + slope * 0.9)
            return Swift.min(1, level) * ((i + 1) % 2 == 1 ? odd : even)
        }
    }

    private static func drawEngine(_ m: PigmentsEngineModel, in rect: CGRect, accent: RGB, into c: CGContext) {
        // The picture starts 32 points below the top, under the header; `left` is its main column.
        let left = CGRect(x: rect.minX + 14, y: rect.minY + 12, width: (m.unison != nil ? rect.width * 0.58 : rect.width) - 24,
                          height: rect.height - 32 - 12)
        switch m.kind {
        case .wavetable, .sample:
            if let position = m.position {
                // The table (or sample) as a strip of 64 ticks with a marker at the current position.
                let strip = CGRect(x: left.minX, y: left.maxY - 18 - 28, width: left.width, height: 28)
                PanelFace.fill(strip, .high.mixed(into: .surface, 0.7), radius: 5, into: c)
                let ticks = 64
                for i in 0..<ticks {
                    let t = Double(i) / Double(ticks - 1)
                    let x = strip.minX + 4 + (strip.width - 8) * CGFloat(t)
                    let height: CGFloat = 8 + 14 * CGFloat(0.5 + 0.5 * sin(t * 9 + 1) * cos(t * 3))
                    let near = abs(t - position) < 0.02
                    PanelFace.fill(CGRect(x: x - 0.5, y: strip.midY - height / 2, width: 1.5, height: height),
                                   near ? accent : .ring, into: c)
                }
                let marker = strip.minX + 4 + (strip.width - 8) * CGFloat(Swift.max(0, Swift.min(1, position)))
                PanelFace.fill(CGRect(x: marker - 1.5, y: strip.minY - 3, width: 3, height: strip.height + 6), .text, radius: 1.5, into: c)
                PanelFace.text(m.positionLabel + " \(Int((position * 100).rounded()))%", left.minX, PanelFace.H - (left.maxY - 11),
                               size: 12, weight: .semibold, width: left.width, into: c)
            }
            drawBars(m.bars, in: CGRect(x: left.minX, y: left.minY, width: left.width, height: left.height - 18 - 28 - 8), rect: rect,
                     accent: accent, into: c)
        case .analog:
            // Three oscillator levels as vertical bars, then the noise level.
            let columns = Swift.min(4, m.bars.count)
            guard columns > 0 else { break }
            let gap: CGFloat = 12
            let width = (left.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            for (i, item) in m.bars.prefix(columns).enumerated() {
                let x = left.minX + CGFloat(i) * (width + gap)
                let track = CGRect(x: x, y: left.minY + 16, width: width, height: left.height - 16)
                PanelFace.fill(track, .high, radius: 5, into: c)
                let fill = track.height * CGFloat(Swift.max(0, Swift.min(1, item.value)))
                if fill > 0.5 {
                    PanelFace.fill(CGRect(x: x, y: track.minY, width: width, height: Swift.max(4, fill)), accent, radius: 5, into: c)
                }
                PanelFace.text(item.label, x + width / 2, baseline(rect, rect.height - 6), size: 11, weight: .medium,
                               color: .secondary, width: width + gap, align: .center, into: c)
            }
        case .harmonic:
            let count = Swift.max(1, m.spectrum.count)
            let gap: CGFloat = 3
            let width = (left.width - gap * CGFloat(count - 1)) / CGFloat(count)
            let track = CGRect(x: left.minX, y: left.minY + 40, width: left.width, height: left.height - 40)
            for (i, level) in m.spectrum.enumerated() {
                let x = track.minX + CGFloat(i) * (width + gap)
                PanelFace.fill(CGRect(x: x, y: track.minY, width: width, height: track.height), .high.mixed(into: .surface, 0.6),
                               radius: 2, into: c)
                let h = track.height * CGFloat(Swift.max(0, Swift.min(1, level)))
                if h > 0.5 { PanelFace.fill(CGRect(x: x, y: track.minY, width: width, height: Swift.max(2, h)), accent, radius: 2, into: c) }
            }
            drawBars(m.bars, in: CGRect(x: left.minX, y: left.minY, width: left.width, height: 36), rect: rect, accent: accent, into: c)
        case .modal, .unknown:
            drawBars(m.bars, in: left, rect: rect, accent: accent, into: c)
        }
        if let unison = m.unison { drawUnison(unison, in: CGRect(x: rect.minX + rect.width * 0.62, y: rect.minY + 12,
                                                                  width: rect.width * 0.38 - 14, height: rect.height - 32 - 12),
                                             rect: rect, accent: accent, into: c) }
        if m.bypassed {
            PanelFace.fill(CGRect(x: rect.minX + 12, y: rect.minY + rect.height / 2 - 12, width: rect.width - 24, height: 24), .bg,
                           radius: 6, into: c)
            PanelFace.text("Engine bypassed", rect.midX, baseline(rect, rect.height / 2 + 5), size: 14, weight: .semibold,
                           color: .mute, width: 300, align: .center, into: c)
        }
    }

    /// Labelled horizontal bars filling `area`: one per row with room, else two columns with each label over its bar.
    private static func drawBars(_ bars: [PigmentsEngineModel.Bar], in area: CGRect, rect: CGRect, accent: RGB, into c: CGContext) {
        guard !bars.isEmpty, area.height > 10 else { return }
        let compact = area.height < 28 * CGFloat(bars.count)
        let columns = compact ? 2 : 1
        let rows = (bars.count + columns - 1) / columns
        let rowHeight = Swift.min(30, area.height / CGFloat(rows))
        let columnWidth = area.width / CGFloat(columns)
        for (i, item) in bars.enumerated() {
            let col = i % columns, row = i / columns
            let x = area.minX + CGFloat(col) * columnWidth
            let top = area.maxY - CGFloat(row) * rowHeight
            let percent = "\(Int((item.value * 100).rounded()))"
            if compact {
                let inner = columnWidth - 12
                PanelFace.text(item.label, x, PanelFace.H - (top - 9), size: 10, weight: .medium, color: .secondary, width: inner - 30, into: c)
                PanelFace.text(percent, x + inner, PanelFace.H - (top - 9), size: 10, weight: .semibold, width: 30, align: .right, into: c)
                bar(CGRect(x: x, y: top - 18, width: inner, height: 5), fraction: item.value, accent, into: c)
            } else {
                let labelWidth = Swift.min(80, columnWidth * 0.3)
                PanelFace.text(item.label, x, PanelFace.H - (top - 12), size: 11, weight: .medium, color: .secondary, width: labelWidth - 4, into: c)
                bar(CGRect(x: x + labelWidth, y: top - 14, width: columnWidth - labelWidth - 14 - 34, height: 7), fraction: item.value,
                    accent, into: c)
                PanelFace.text(percent, x + columnWidth - 14, PanelFace.H - (top - 12), size: 11, weight: .semibold, width: 32,
                               align: .right, into: c)
            }
        }
    }

    /// Unison voices as dots spread by the detune amount.
    private static func drawUnison(_ u: PigmentsEngineModel.Unison, in area: CGRect, rect: CGRect, accent: RGB, into c: CGContext) {
        PanelFace.fill(area, .high.mixed(into: .surface, 0.55), radius: 8, into: c)
        let caption = u.on ? "Unison · \(u.voices) voice\(u.voices == 1 ? "" : "s")" : "Unison off"
        PanelFace.text(caption, area.midX, PanelFace.H - (area.maxY - 16), size: 12, weight: .semibold, color: u.on ? .text : .tertiary,
                       width: area.width - 8, align: .center, into: c)
        let centerY = area.midY - 4
        line(area.minX + 12, centerY, area.maxX - 12, centerY, .ring, into: c)
        let voices = u.on ? Swift.max(1, Swift.min(8, u.voices)) : 1
        let spread = (area.width / 2 - 20) * CGFloat(pow(Swift.max(0, Swift.min(1, u.detune)), 0.5))
        for i in 0..<voices {
            let t = voices == 1 ? 0 : CGFloat(i) / CGFloat(voices - 1) * 2 - 1
            let x = area.midX + t * spread
            let dot = CGRect(x: x - 4, y: centerY - 4, width: 8, height: 8)
            c.setFillColor(red: (u.on ? accent : .tertiary).r, green: (u.on ? accent : .tertiary).g,
                           blue: (u.on ? accent : .tertiary).b, alpha: 1)
            c.fillEllipse(in: dot)
        }
        PanelFace.text(u.on ? "Detune \(Int((u.detune * 100).rounded()))%" : "", area.midX, PanelFace.H - (area.minY + 8), size: 11, weight: .medium,
                       color: .secondary, width: area.width - 8, align: .center, into: c)
    }

    // MARK: FX chain

    /// Frame of slot `index` (0...8) in the chain drawing.
    public static func fxSlotFrame(_ index: Int, in rect: CGRect) -> CGRect {
        let row = index / 3, col = index % 3
        let width: CGFloat = 126, gap: CGFloat = 18
        let x = rect.minX + 46 + CGFloat(col) * (width + gap)
        return CGRect(x: x, y: rect.maxY - 28 - CGFloat(row) * 30 - 25, width: width, height: 25)
    }

    public static func fxDryWetFrame(in rect: CGRect) -> CGRect {
        CGRect(x: rect.minX + 80, y: rect.minY + 12, width: rect.width - 80 - 70, height: 8)
    }

    private static func drawFXChain(_ m: PigmentsFXChainModel, in rect: CGRect, accent: RGB, into c: CGContext) {
        let rows = ["A", "B", "Aux"]
        for (r, name) in rows.enumerated() {
            let first = fxSlotFrame(r * 3, in: rect)
            PanelFace.text(name, rect.minX + 14, PanelFace.H - (first.minY + 8), size: 12, weight: .semibold, color: .secondary,
                           width: 30, into: c)
        }
        for (i, slot) in m.slots.prefix(9).enumerated() {
            let frame = fxSlotFrame(i, in: rect)
            let isCurrent = i == m.current
            let empty = slot.type.isEmpty || slot.type == "None"
            PanelFace.fill(frame, isCurrent ? .high : (empty ? .surface.mixed(into: .bg, 0.5) : .raised), radius: 6, into: c)
            if isCurrent { PanelFace.stroke(frame, accent, radius: 6, width: 2, into: c) }
            let ink: RGB = slot.bypassed ? .tertiary : (empty ? .tertiary : .text)
            // With "OFF" on the right, the name centres in the space left of it.
            let off = slot.bypassed && !empty
            PanelFace.text(empty ? "—" : slot.type, off ? frame.midX - 16 : frame.midX, PanelFace.H - (frame.minY + 9), size: 12,
                           weight: .semibold, color: ink, width: frame.width - (off ? 44 : 12), align: .center, into: c)
            if slot.bypassed && !empty {
                PanelFace.text("OFF", frame.maxX - 6, PanelFace.H - (frame.minY + 9), size: 10, weight: .bold, color: .mute, width: 28,
                               align: .right, into: c)
            }
            if i % 3 != 2 {
                // The signal goes on to the next slot of the chain.
                PanelFace.text("›", frame.maxX + 9, PanelFace.H - (frame.minY + 9), size: 15, weight: .bold, color: .tertiary,
                               width: 14, align: .center, into: c)
            }
        }
        let track = fxDryWetFrame(in: rect)
        PanelFace.text("Dry/Wet", rect.minX + 14, PanelFace.H - (track.minY + 8), size: 11, weight: .medium, color: .secondary,
                       width: 62, into: c)
        if let dryWet = m.dryWet {
            bar(track, fraction: dryWet, accent, into: c)
            PanelFace.text("\(Int((dryWet * 100).rounded()))%", rect.maxX - 14, PanelFace.H - (track.minY + 8), size: 12,
                           weight: .semibold, width: 50, align: .right, into: c)
        } else {
            bar(track, fraction: 0, accent, into: c)
        }
    }

    // MARK: Modulator placeholder

    private static func drawModulator(_ m: PigmentsModulatorModel, in rect: CGRect, into c: CGContext) {
        let tint = color(m.color)
        let badge = CGRect(x: rect.minX + 14, y: rect.minY + 14, width: 118, height: rect.height - 22 - 28)
        PanelFace.fill(badge, tint.mixed(into: .surface, 0.18), radius: 10, into: c)
        PanelFace.stroke(badge, tint, radius: 10, width: 2, into: c)
        PanelFace.text("\(m.routeCount)", badge.midX, PanelFace.H - (badge.midY - 8), size: 40, weight: .bold, width: badge.width - 10,
                       align: .center, into: c)
        PanelFace.text(m.routeCount == 1 ? "destination" : "destinations", badge.midX, PanelFace.H - (badge.midY - 28), size: 12,
                       weight: .medium, color: .secondary, width: badge.width - 10, align: .center, into: c)
        if m.destinations.isEmpty {
            PanelFace.text("Not routed yet", badge.maxX + 20, baseline(rect, 62), size: 15, weight: .semibold, color: .tertiary,
                           width: rect.width - 170, into: c)
            PanelFace.text("Hold SAMPLING, touch a knob, tap a pad", badge.maxX + 20, baseline(rect, 84), size: 12,
                           weight: .medium, color: .tertiary, width: rect.width - 170, into: c)
            return
        }
        // Five rows fit; with more, four and a "+ N more" line.
        let shown = Array(m.destinations.prefix(m.destinations.count > 5 ? 4 : 5))
        for (i, name) in shown.enumerated() {
            let y = CGFloat(40 + i * 21)
            c.setFillColor(red: tint.r, green: tint.g, blue: tint.b, alpha: 1)
            c.fillEllipse(in: CGRect(x: badge.maxX + 20, y: rect.maxY - y - 3, width: 7, height: 7))
            PanelFace.text(name, badge.maxX + 34, baseline(rect, y + 4), size: 13, weight: .medium, width: rect.width - 190, into: c)
        }
        if m.destinations.count > shown.count {
            PanelFace.text("+ \(m.destinations.count - shown.count) more", badge.maxX + 34, baseline(rect, CGFloat(40 + shown.count * 21) + 4),
                           size: 12, weight: .medium, color: .secondary, width: rect.width - 190, into: c)
        }
    }

    // MARK: Arp / Seq

    private static func drawArp(_ m: PigmentsArpModel, in rect: CGRect, accent: RGB, into c: CGContext) {
        let plot = CGRect(x: rect.minX + 14, y: rect.minY + 40, width: rect.width - 28, height: rect.height - 22 - 44)
        let steps = 8
        let cell = plot.width / CGFloat(steps)
        // The off-beat steps arrive late by up to half a step at 75 % swing.
        let shift = cell * 0.5 * CGFloat(Swift.max(0, Swift.min(1, m.swing)))
        for i in 0..<steps {
            let x = plot.minX + CGFloat(i) * cell + (i % 2 == 1 ? shift : 0)
            let gate = CGRect(x: x + 3, y: plot.minY, width: cell * 0.4, height: plot.height * (i % 4 == 0 ? 1 : 0.62))
            PanelFace.fill(gate, i % 2 == 0 ? accent : accent.mixed(into: .surface, 0.6), radius: 4, into: c)
            line(plot.minX + CGFloat(i) * cell, plot.minY - 4, plot.minX + CGFloat(i) * cell + 1, plot.minY - 4, .ring, into: c)
        }
        PanelFace.text("Rate " + m.rateText, rect.minX + 14, baseline(rect, rect.height - 14), size: 12, weight: .semibold, width: 200, into: c)
        PanelFace.text(m.playback, rect.maxX - 14, baseline(rect, rect.height - 14), size: 12, weight: .medium, color: .secondary,
                       width: 200, align: .right, into: c)
        PanelFace.text("Swing \(50 + Int((m.swing * 25).rounded()))%", rect.midX, baseline(rect, rect.height - 14), size: 12, weight: .medium,
                       color: .secondary, width: 120, align: .center, into: c)
    }
}
