import Foundation

/// A layout bound to one synth's parameter list: every knob is a parameter index.
public struct BoundSynth: Equatable {
    public var cls: String
    public var title: String
    public var sections: [Section]
    public var mod: String?
    /// Index -> Live's parameter name.
    public var names: [String]
    /// Indices VARIATION may move.
    public var randomizable: Set<Int>

    public struct Section: Equatable {
        public var id: String
        public var title: String
        public var group: String
        public var pages: [Page]
        public var menu: [Menu]
        public var drawing: Drawing?
        public var showWhen: (index: Int, values: [String])?
        /// Added by the binder for parameters no section places.
        public var isMore: Bool

        public static func == (a: Section, b: Section) -> Bool {
            a.id == b.id && a.title == b.title && a.group == b.group && a.pages == b.pages && a.menu == b.menu
                && a.drawing == b.drawing && a.showWhen?.index == b.showWhen?.index && a.showWhen?.values == b.showWhen?.values
                && a.isMore == b.isMore
        }

        /// Every index the section's pages drive.
        public var indices: [Int] { pages.flatMap { $0.indices.compactMap { $0 } } }

        /// The parameter indices the section's Structure menu switches.
        public var menuIndices: [Int] {
            menu.compactMap { if case .param(_, let index, _) = $0 { return index } else { return nil } }
        }
    }

    public struct Page: Equatable {
        public var title: String
        public var indices: [Int?]
    }

    public enum Menu: Equatable {
        case param(title: String, index: Int, audition: Bool)
        case prop(title: String, name: String)
        case action(title: String, name: String)

        public var title: String {
            switch self {
            case .param(let title, _, _), .prop(let title, _), .action(let title, _): return title
            }
        }
    }

    public struct Drawing: Equatable {
        public var kind: String
        public var params: [String: Int]
        public var bars: [Int]
    }

    /// The section ids in order, grouped for the arrows (◀ ▶ walk groups, D1–D7 sections within one).
    public var groups: [String] {
        var seen: [String] = []
        for section in sections where !seen.contains(section.group) { seen.append(section.group) }
        return seen
    }

    public func index(named name: String) -> Int? { names.firstIndex(of: name) }
}

public enum NativeLayoutBinder {
    public static let pageSize = 8
    public static let maxPages = 7

    /// Binds `layout` to `names` (Live's parameter list, index 0 = Device On). Names the layout uses that this synth
    /// lacks are left empty; every parameter no section places lands on "More" pages, so nothing is out of reach.
    public static func bind(cls: String, layout: NativeLayout?, names: [String]) -> BoundSynth {
        var lookup: [String: Int] = [:]
        for (i, name) in names.enumerated() where i > 0 && lookup[name] == nil { lookup[name] = i }
        let ignored = Set((layout?.ignore ?? []).compactMap { lookup[$0] })
        var placed = Set<Int>([0]).union(ignored)
        var sections: [BoundSynth.Section] = []

        for spec in layout?.sections ?? [] {
            var pages = spec.pages.map { page -> BoundSynth.Page in
                let indices = page.params.prefix(pageSize).map { $0.flatMap { lookup[$0] } }
                return BoundSynth.Page(title: page.title, indices: indices + Array(repeating: nil, count: max(0, pageSize - indices.count)))
            }
            pages.forEach { placed.formUnion($0.indices.compactMap { $0 }) }
            if let pattern = spec.match, let regex = try? NSRegularExpression(pattern: pattern) {
                let matched = names.indices.filter { i in
                    !placed.contains(i) && regex.firstMatch(in: names[i], range: NSRange(names[i].startIndex..., in: names[i])) != nil
                }
                placed.formUnion(matched)
                pages += paged(matched, title: spec.title, startingAt: pages.count)
            }
            pages = Array(pages.filter { $0.indices.contains { $0 != nil } }.prefix(maxPages))
            let menu = spec.menu.compactMap { item -> BoundSynth.Menu? in
                if let param = item.param {
                    return lookup[param].map { .param(title: item.title, index: $0, audition: item.audition ?? false) }
                }
                if let prop = item.prop { return .prop(title: item.title, name: prop) }
                if let action = item.action { return .action(title: item.title, name: action) }
                return nil
            }
            // A choice on the Structure menu is in reach there: it doesn't also need a knob on a More page.
            for case .param(_, let index, _) in menu { placed.insert(index) }
            guard !pages.isEmpty || !menu.isEmpty || spec.drawing?.kind == "matrix" else { continue }
            let drawing = spec.drawing.map { d in
                BoundSynth.Drawing(kind: d.kind, params: d.params.compactMapValues { lookup[$0] },
                                   bars: (d.bars ?? []).compactMap { lookup[$0] })
            }
            let show = spec.showWhen.flatMap { c in lookup[c.param].map { (index: $0, values: c.values) } }
            sections.append(.init(id: spec.id, title: spec.title, group: spec.group, pages: pages, menu: menu, drawing: drawing,
                                  showWhen: show, isMore: false))
        }

        let rest = names.indices.filter { !placed.contains($0) }
        let morePages = paged(rest, title: "More", startingAt: 0)
        for (n, chunk) in stride(from: 0, to: morePages.count, by: maxPages).enumerated() {
            let slice = Array(morePages[chunk..<min(chunk + maxPages, morePages.count)])
            let title = morePages.count > maxPages ? "More \(n + 1)" : "More"
            sections.append(.init(id: "more\(n + 1)", title: title, group: "More", pages: slice, menu: [], drawing: nil,
                                  showWhen: nil, isMore: true))
        }

        let keep = (layout?.keep ?? []).compactMap { try? NSRegularExpression(pattern: $0) }
        let random = Set(names.indices.filter { i in
            i > 0 && !ignored.contains(i) && !keep.contains { $0.firstMatch(in: names[i], range: NSRange(names[i].startIndex..., in: names[i])) != nil }
        })
        return BoundSynth(cls: cls, title: layout?.title ?? cls, sections: sections, mod: layout?.mod, names: names,
                          randomizable: random)
    }

    static func paged(_ indices: [Int], title: String, startingAt first: Int) -> [BoundSynth.Page] {
        stride(from: 0, to: indices.count, by: pageSize).enumerated().map { n, start in
            let chunk = Array(indices[start..<min(start + pageSize, indices.count)]).map { Optional($0) }
            let number = first + n + 1
            return BoundSynth.Page(title: number == 1 ? title : "\(title) \(number)",
                                   indices: chunk + Array(repeating: nil, count: pageSize - chunk.count))
        }
    }
}
