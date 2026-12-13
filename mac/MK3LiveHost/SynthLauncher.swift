import Foundation
import NativeSynthKit
import PanelKit

/// SHIFT + PLUG-IN first chooses an instrument, then a sound or the Live browser.
final class SynthLauncher {
    enum Action {
        case initial, patch(String), browse

        var title: String {
            switch self {
            case .initial: return "Init"
            case .patch(let name): return name
            case .browse: return "Browse presets…"
            }
        }
    }

    private let order: [String]
    private let kinds: [String: String]
    private let store: NativePatchStore
    private var patches: [[String]]?
    private var index = 0
    private var cls: String?
    private var items = [Action]()
    private var parentIndex = 0

    init(order: [String], kinds: [String: String], store: NativePatchStore) {
        self.order = order
        self.kinds = kinds
        self.store = store
    }

    func scan(changed: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self, order, store] in
            let patches = order.map(store.list)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.patches = patches
                if self.cls == nil { changed() }
            }
        }
    }

    func move(_ delta: Int) {
        let count = cls == nil ? order.count : items.count
        index = max(0, min(count - 1, index + delta))
    }

    func back() -> Bool {
        guard cls != nil else { return false }
        cls = nil
        index = parentIndex
        return true
    }

    func choose() -> (cls: String, action: Action)? {
        if let cls { return (cls, items[index]) }
        guard order.indices.contains(index) else { return nil }
        let key = order[index]
        parentIndex = index
        cls = key
        // Freeze the choices on entry so a late scan cannot shift the selection.
        let names = patches?[index] ?? store.list(key)
        items = [.initial] + names.map(Action.patch) + [.browse]
        index = 0
        return nil
    }

    func view(footer text: String, warning: Bool) -> SoundEditorView {
        var view = SoundEditorView(groups: ["New synth"], sectionTitle: "New synth",
                                      sectionDetail: cls.map { kinds[$0] ?? $0 } ?? "Live's instruments",
                                      buttonLabels: Array(repeating: "", count: 7) + ["Close"], footer: text,
                                      footerWarning: warning)
        if let cls = cls {
            view.menuTitle = "\(kinds[cls] ?? cls) · onto the selected track"
            view.menuRows = items.indices.map { i in
                SoundEditorView.MenuRow(title: items[i].title, detail: i == 0 ? "Live's default sound" : "",
                                           selected: i == index)
            }
        } else {
            view.menuTitle = "New synth · replaces the track's instrument"
            view.menuRows = order.indices.map { i in
                SoundEditorView.MenuRow(title: kinds[order[i]] ?? "",
                                           detail: patches.map { "\($0[i].count) MK3" } ?? "…",
                                           selected: i == index)
            }
        }
        view.menuHint = "Turn the 4-D to choose · push to open · tilt left goes back"
        view.d8Highlighted = true
        return view
    }
}
