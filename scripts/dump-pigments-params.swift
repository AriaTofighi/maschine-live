// Dumps the Pigments AudioUnit parameter tree (address = VST3 ParamID, display name, flags) as JSON.
//
//   swiftc -O scripts/dump-pigments-params.swift -o /tmp/dump-pigments-params
//   /tmp/dump-pigments-params /path/to/pigments-params.json
//
// The output is the input of scripts/build-pigments-catalog.py (--au-dump). Writable flag = 0x80000000.
// Pigments (aumu/Kat1/Artu) must be installed; the AU is instantiated out of process.
import AVFoundation
import AudioToolbox
import Foundation

let desc = AudioComponentDescription(componentType: kAudioUnitType_MusicDevice,
                                     componentSubType: 0x4B617431, // Kat1
                                     componentManufacturer: 0x41727475, // Artu
                                     componentFlags: 0, componentFlagsMask: 0)
guard CommandLine.arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: dump-pigments-params <output.json>\n".utf8))
    exit(64)
}
var done = false
AVAudioUnit.instantiate(with: desc, options: [.loadOutOfProcess]) { unit, error in
    guard let unit else { print("ERR", error as Any); exit(1) }
    let params = unit.auAudioUnit.parameterTree?.allParameters ?? []
    var out = [[String: Any]]()
    for p in params {
        var d: [String: Any] = ["address": p.address, "name": p.displayName, "id": p.identifier,
                                "min": p.minValue, "max": p.maxValue, "unit": p.unit.rawValue,
                                "flags": p.flags.rawValue]
        if let v = p.valueStrings { d["values"] = v }
        out.append(d)
    }
    let data = try! JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted])
    FileManager.default.createFile(atPath: CommandLine.arguments[1], contents: data)
    print("count", params.count)
    exit(0)
}
RunLoop.main.run(until: Date(timeIntervalSinceNow: 60))
print("timeout")
exit(2)
