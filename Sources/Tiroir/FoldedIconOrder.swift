import Foundation

struct FoldedIconOrder {
    private static let key = "menu.foldedIconOrder"
    private let defaults: UserDefaults
    private var keys: [String]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        keys = Self.unique((defaults.stringArray(forKey: Self.key) ?? []).filter(Self.isPersistent))
    }

    func sorted(_ icons: [MenuIcon]) -> [MenuIcon] {
        guard !keys.isEmpty else { return icons }
        let ranks = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($0.element, $0.offset) })
        let folded = icons.enumerated().filter { $0.element.hiddenWhenCollapsed }.sorted { first, second in
            let firstRank = ranks[first.element.key] ?? keys.count
            let secondRank = ranks[second.element.key] ?? keys.count
            return firstRank == secondRank ? first.offset < second.offset : firstRank < secondRank
        }
        var reordered = icons
        for (index, icon) in zip(icons.indices.filter { icons[$0].hiddenWhenCollapsed }, folded) {
            reordered[index] = icon.element
        }
        return reordered
    }

    mutating func place(_ icon: MenuIcon, in group: MenuIconGroup, at index: Int,
                        icons: [MenuIcon], hiddenKeys: Set<String>) {
        guard group != .visible else { return }
        let groupKeys = Self.unique(sorted(icons).filter { $0.group(hiddenKeys: hiddenKeys) == group }.map(\.key))
        let peers = groupKeys.filter { $0 != icon.key }
        let target = min(max(index, 0), peers.count)
        guard !peers.isEmpty, groupKeys.firstIndex(of: icon.key) != target else { return }

        let foldedKeys = icons.filter(\.hiddenWhenCollapsed).map(\.key)
        let current = Self.unique(keys + foldedKeys)
        var updated = current.filter { $0 != icon.key }
        let neighbor = peers[min(target, peers.count - 1)]
        guard let neighborIndex = updated.firstIndex(of: neighbor) else { return }
        updated.insert(icon.key, at: target == peers.count ? neighborIndex + 1 : neighborIndex)

        keys = updated
        let persistent = updated.filter(Self.isPersistent)
        if persistent != current.filter(Self.isPersistent) {
            defaults.set(persistent, forKey: Self.key)
        }
    }

    private static func isPersistent(_ key: String) -> Bool {
        !key.hasPrefix("session:")
    }

    private static func unique(_ keys: [String]) -> [String] {
        var seen = Set<String>()
        return keys.filter { seen.insert($0).inserted }
    }
}
