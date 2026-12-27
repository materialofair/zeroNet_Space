import Foundation

/// Device-local display choices. Stable numeric values keep names, paths and
/// library contents out of preferences and of the system clipboard.
struct FolderAppearance: Equatable {
    enum Tint: Int, CaseIterable {
        case automatic = 0, blue = 1, teal = 2, violet = 3, orange = 4, rose = 5, green = 6
    }

    enum Symbol: Int, CaseIterable {
        case automatic = 0, heart = 1, home = 2, travel = 3, work = 4, study = 5, star = 6, receipt = 7
    }

    var tint: Tint = .automatic
    var symbol: Symbol = .automatic

    init(tint: Tint = .automatic, symbol: Symbol = .automatic) {
        self.tint = tint
        self.symbol = symbol
    }

    init?(value: [Int]) {
        guard value.count == 2, let tint = Tint(rawValue: value[0]),
              let symbol = Symbol(rawValue: value[1]) else { return nil }
        self.init(tint: tint, symbol: symbol)
    }

    var value: [Int] { [tint.rawValue, symbol.rawValue] }
}
