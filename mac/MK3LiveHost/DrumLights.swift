import MK3Kit

extension MK3ColorGroup {
    /// Approximate Live's RGB colors with the available MK3 hue groups.
    static func drumColor(_ rgb: Int) -> MK3ColorGroup {
        let r = Double((rgb >> 16) & 255), g = Double((rgb >> 8) & 255), b = Double(rgb & 255)
        let high = max(r, g, b), chroma = high - min(r, g, b)
        guard chroma > high * 0.18 else { return .white }
        let hue: Double
        if high == r { hue = (g - b) / chroma }
        else if high == g { hue = 2 + (b - r) / chroma }
        else { hue = 4 + (r - g) / chroma }
        let wheel: [MK3ColorGroup] = [.red, .orange, .lightOrange, .warmYellow, .yellow, .lime,
                                       .green, .mint, .cyan, .turquoise, .blue, .plum,
                                       .violet, .purple, .magenta, .fuchsia]
        let index = Int(((hue + 6) * Double(wheel.count) / 6).rounded()) % wheel.count
        return wheel[index]
    }
}
