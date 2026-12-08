import Foundation
import PanelKit
import PigmentsKit

struct PigmentsDrawingBuilder {
    let section: WindowSection
    let page: String
    let archive: PigmentsArchive?
    let structure: PigmentsStructure?
    let staged: PigmentsStagedEdits
    let keyIDs: [String: Int]
    let valueCache: [Int: Double]
    let routes: [PigmentsEditor.EffectiveRoute]
    let catalog: PigmentsCatalog?
    let currentWavetable: (Int) -> String
    let currentWave: (Int, Int) -> String?

    /// The normalised value behind an archive key: the latest one Live reported, else the value saved in the state, else
    /// `fallback`.
    private func level(_ key: String, _ fallback: Double = 0) -> Double {
        if let id = keyIDs[key], let value = valueCache[id] { return value }
        return archive?.double(key) ?? fallback
    }

    private func inferredType(_ section: WindowSection) -> String? {
        for page in section.subpages {
            for slot in page.slots {
                if let type = slot?.param.requires?.types?.first { return type }
            }
        }
        return nil
    }

    private func engineType(_ n: Int, section: WindowSection) -> String? {
        staged.types["Engine\(n)_ModuleType"] ?? structure?.engineType(n) ?? inferredType(section)
    }

    private func filterType(_ n: Int, section: WindowSection) -> String? {
        staged.types["Filter\(n)_ModuleType"] ?? structure?.filterType(n) ?? inferredType(section)
    }

    /// Bypass as the drawings show it: a staged Structure change first, else the latest value Live reported.
    private func drawnBypass(_ key: String) -> Bool {
        if let staged = staged.bypass[key] { return staged }
        return level(key, 0) >= 0.5
    }

    private func fxType(slot k: Int) -> String? {
        staged.types["FX\(k)_ModuleType"] ?? structure?.fxType(slot: k)
    }

    private func envelopeDrawing(_ n: Int) -> (PigmentsDrawing, title: String) {
        let adr = level("Env\(n)_ADRMode") >= 0.5
        let model = PigmentsEnvelopeModel(
            attack: level("Env\(n)_Attack"), decay: level("Env\(n)_Decay", 0.3), sustain: level("Env\(n)_Sustain", 1),
            release: level("Env\(n)_Release", 0.2), attackCurve: level("Env\(n)_AttackCurve", 0.5),
            decayCurve: level("Env\(n)_DecayCurve", 0.5), adr: adr, releaseLinked: level("Env\(n)_ReleaseLink") >= 0.5, color: "env")
        return (.envelope(model), adr ? "ADR" : "ADSR")
    }

    private func lfoDrawing(_ n: Int) -> (PigmentsDrawing, title: String) {
        let hertz = (archive?.double("LFO\(n)_RateType") ?? 0) < 0.125
        let rate = hertz ? PigmentsDrawings.formatHz(PigmentsDrawings.lfoHz(level("LFO\(n)_RateUnSynced", 0.4))) : "Tempo synced"
        let model = PigmentsLFOModel(
            waveform: level("LFO\(n)_Waveform"), symmetry: level("LFO\(n)_Symmetry", 0.5), smooth: level("LFO\(n)_Smooth"),
            unipolar: level("LFO\(n)_Unipolar") >= 0.5, phase: level("LFO\(n)_PhaseInit"), fade: level("LFO\(n)_Fade"),
            rateText: rate, color: "lfo")
        return (.lfo(model), PigmentsDrawings.lfoShapeName(model))
    }

    private func filterDrawing(_ n: Int, section: WindowSection) -> (PigmentsDrawing, title: String) {
        let type = filterType(n, section: section)
        let prefix = "Filter\(n)_"
        var model = PigmentsFilterModel(typeName: type ?? "Filter", cutoff: level(prefix + "Cutoff", 1),
                                        resonance: level(prefix + "Resonance"), bypassed: drawnBypass(prefix + "Bypass"))
        switch type {
        case "SEM":
            model.shape = .sem
            model.morph = level(prefix + "SEM_MultiModeGUI", 0.175)
            model.modeName = model.morph < 0.09 ? "Band pass" : model.morph < 0.36 ? "Low pass" : model.morph < 0.78 ? "Notch" : "High pass"
        case "Matrix 12", "Mini", "Jup-8":
            model.poles = 4
            if type == "Mini" { model.drive = level(prefix + "MiniFilter_InGain") }
        case "MultiMode":
            model.drive = level(prefix + "MultiModeBiquad_Waveshaper_Drive")
        case "Surgeon":
            model.poles = 8
        case "Comb":
            model.shape = .comb
            model.morph = level(prefix + "CombFilter_Freq", 0.5)
            model.amount = level(prefix + "CombFilter_Gain", 0.5)
            model.negative = level(prefix + "CombFilter_FilterType") >= 0.5
            model.modeName = model.negative ? "Negative" : "Positive"
        case "Phaser":
            model.shape = .phaser
            model.amount = level(prefix + "PhaserFilter_Feedback", 0.5)
        case "Formant":
            model.shape = .formant
            model.morph = level(prefix + "FormantFilter_Vowel")
            model.amount = level(prefix + "FormantFilter_FreqShift", 0.5)
        case "Cluster":
            model.shape = .cluster
            model.amount = level(prefix + "MultiPeakFilter_Spread", 0.3)
        case "LowPassGate":
            model.poles = 1
        case "Rage":
            model.drive = level(prefix + "Rage_Distortion_Disto_Drive")
        case "Reverb":
            model.drive = level(prefix + "ReverbFilter_Waveshaper_Drive")
        case "Ripple":
            model.drive = level(prefix + "Ripple_DriveInternal")
        default:
            break
        }
        let name = model.typeName + (model.modeName.isEmpty ? "" : " · " + model.modeName)
        return (.filter(model), name)
    }

    private func engineDrawing(_ n: Int, section: WindowSection) -> (PigmentsDrawing, title: String) {
        let type = engineType(n, section: section) ?? "Engine"
        let prefix = "Engine\(n)_"
        typealias Bar = PigmentsEngineModel.Bar
        var model = PigmentsEngineModel(bypassed: drawnBypass(prefix + "Bypass"))
        switch type {
        case "Wavetable":
            let p = prefix + "WTOsc_"
            let name = currentWavetable(n)
            model.kind = .wavetable
            model.position = level(p + "FrameIndex")
            model.positionLabel = name.isEmpty ? "Position" : name + " · Position"
            model.bars = [Bar(label: "Volume", value: level(p + "MainVolume", 0.8)), Bar(label: "FM", value: level(p + "FMAmount")),
                          Bar(label: "Phase mod", value: level(p + "PMAmount")), Bar(label: "Fold", value: level(p + "FoldAmount"))]
            model.unison = PigmentsEngineModel.Unison(on: level(p + "UnisonOn", 1) >= 0.5,
                                                      voices: PigmentsDrawings.unisonVoices(level(p + "UnisonVoices")),
                                                      detune: level(p + "UnisonDetune"))
        case "Analog":
            let p = prefix + "VA3Osc_"
            model.kind = .analog
            model.bars = [Bar(label: "Osc 1", value: level(p + "Osc1Volume", 0.8)), Bar(label: "Osc 2", value: level(p + "Osc2Volume")),
                          Bar(label: "Osc 3", value: level(p + "Osc3Volume")), Bar(label: "Noise", value: level(p + "NoiseGain"))]
            model.unison = PigmentsEngineModel.Unison(on: level(p + "UnisonOn", 1) >= 0.5,
                                                      voices: PigmentsDrawings.unisonVoices(level(p + "UnisonVoices")),
                                                      detune: level(p + "Unison_Detune"))
        case "Sample":
            let p = prefix + "SampleGranularOsc_"
            model.kind = .sample
            model.position = level(p + "Start")
            model.positionLabel = "Start"
            model.bars = [Bar(label: "Volume", value: level(p + "MainVolume", 0.8)), Bar(label: "Scan", value: level(p + "Speed", 0.5))]
            let voices = PigmentsDrawings.unisonVoices(level(p + "UnisonVoices"))
            model.unison = PigmentsEngineModel.Unison(on: voices > 1, voices: voices, detune: level(p + "UnisonDetune"))
        case "Harmonic":
            let p = prefix + "HarmonicOsc_"
            model.kind = .harmonic
            let partials = level(p + "HarmNb", 0.5), tilt = level(p + "Tilt", 0.5), parity = level(p + "OddEven", 0.5)
            model.spectrum = PigmentsDrawings.harmonicSpectrum(partials: partials, tilt: tilt, parity: parity)
            model.bars = [Bar(label: "Volume", value: level(p + "Volume", 0.8)), Bar(label: "Partials", value: partials),
                          Bar(label: "Tilt", value: tilt), Bar(label: "Parity", value: parity)]
        case "Modal":
            let p = prefix + "ModalEngine_"
            model.kind = .modal
            model.bars = [Bar(label: "Volume", value: level(p + "ResoOutGain", 0.8)), Bar(label: "Decay", value: level(p + "Decay")),
                          Bar(label: "Brilliance", value: level(p + "Brilliance")), Bar(label: "Partials", value: level(p + "PartialsNb"))]
        default:
            model.kind = .unknown
        }
        return (.engine(model), type)
    }

    private func fxDrawing(_ k: Int) -> PigmentsDrawing {
        let labels = ["A1", "A2", "A3", "B1", "B2", "B3", "Aux1", "Aux2", "Aux3"]
        let slots = (1...9).map { slot in
            PigmentsFXChainModel.Slot(label: labels[slot - 1], type: fxType(slot: slot) ?? "", bypassed: drawnBypass("FX\(slot)_Bypass"))
        }
        return .fxChain(PigmentsFXChainModel(slots: slots, current: k, dryWet: level("FX\(k + 1)_Dry_Wet", 1)))
    }

    private func modulatorDrawing(_ id: String) -> (PigmentsDrawing, title: String)? {
        guard let n = Int(id.suffix(1)) else { return nil }
        let kind = String(id.dropLast())
        let token: String, name: String, color: String
        var detail = ""
        switch kind {
        case "func": (token, name, color) = ("Func \(n)", "Function \(n)", "func")
        case "comb": (token, name, color) = ("Comb \(n)", "Combinate \(n)", "comb")
        case "rand":
            (token, name, color) = (["Turing", "S&H", "Binary"][n - 1], "Random \(n)", "rand")
            detail = structure?.randomType(n) ?? ""
        default: return nil
        }
        let routed = routes.filter { $0.id.source == token }
        var seen = Set<String>()
        let labels = routed.compactMap { route -> String? in
            guard seen.insert(route.id.destination).inserted else { return nil }
            return catalog?.destinationByToken[route.id.destination]?.label ?? route.id.destination
        }
        let model = PigmentsModulatorModel(name: name, detail: detail, color: color, routeCount: routed.count, destinations: labels)
        return (.modulator(model), detail.isEmpty ? name : "\(name) · \(detail)")
    }

    private func arpDrawing() -> PigmentsDrawing {
        let rateType = Int((level("ArpSeq_RateType", 0.5) * 4).rounded())
        let rate = rateType == 0
            ? String(format: "%.0f BPM", PigmentsDrawings.expMap(level("ArpSeq_RateUnSynced", 0.5), k: 2, min: 7, max: 600))
            : "Synced"
        let playback = ["Forward", "Backward", "Forward Backward", "Random"][max(0, min(3, Int((level("ArpSeq_PlaybackMode") * 3).rounded())))]
        return .arp(PigmentsArpModel(rateText: rate, playback: playback, swing: level("ArpSeq_Swing"),
                                     polyRhythm: level("ArpSeq_PolyRhythm")))
    }

    func visualization() -> PigmentsEditorView.Visualization {
        var title = section.title
        var detail = page
        var drawing = PigmentsDrawing.none
        switch section.id {
        case "engine1", "engine2":
            let n = section.id == "engine1" ? 1 : 2
            let built = engineDrawing(n, section: section)
            (drawing, title) = (built.0, built.title)
            let wavetable = currentWavetable(n)
            detail = title == "Wavetable" && !wavetable.isEmpty ? "\(wavetable) · \(page)" : page
            if title == "Analog" {
                let waves = (1...3).compactMap { currentWave(n, $0) }
                if !waves.isEmpty { detail = waves.joined(separator: " / ") + " · " + page }
            }
        case "filter1", "filter2":
            let built = filterDrawing(section.id == "filter1" ? 1 : 2, section: section)
            (drawing, title) = (built.0, built.title)
        case "envAmp", "env2", "env3":
            let built = envelopeDrawing(section.id == "envAmp" ? 1 : section.id == "env2" ? 2 : 3)
            (drawing, title) = (built.0, built.title)
        case "lfo1", "lfo2", "lfo3":
            let built = lfoDrawing(Int(section.id.suffix(1)) ?? 1)
            (drawing, title) = (built.0, built.title)
        case "arp":
            drawing = arpDrawing()
            title = "Arp / Seq"
        case "func1", "func2", "func3", "rand1", "rand2", "rand3", "comb1", "comb2", "comb3":
            if let built = modulatorDrawing(section.id) { (drawing, title) = (built.0, built.title) }
        default:
            if let k = WindowCompiler.fxSections.firstIndex(of: section.id) {
                title = fxType(slot: k + 1) ?? (structure == nil ? section.title : "None")
                drawing = fxDrawing(k)
                if drawnBypass("FX\(k + 1)_Bypass") { detail = "Bypassed · " + page }
            }
        }
        return PigmentsEditorView.Visualization(kind: section.id, title: title, detail: detail, drawing: drawing)
    }

}
