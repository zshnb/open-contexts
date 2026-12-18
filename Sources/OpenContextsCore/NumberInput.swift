import Foundation

/// The typed text of one held-modifier switcher session when window numbers are on.
///
/// A digit typed first starts number input; anything else starts a search. Once number input has
/// started, letters are ignored. Characters must be fed in the order they were typed.
public struct NumberInput: Equatable {
    public enum Result: Equatable {
        /// The accepted number prefix changed; it may now be empty.
        case number(String)
        /// The search text changed; it may now be empty.
        case search(String)
        /// The key changes nothing.
        case ignored
    }

    /// What a press of the switcher's own shortcut key (a non-digit, non-navigation key) should do.
    public enum ShortcutPress: Equatable {
        case ignore, type, step
    }

    public private(set) var prefix = ""
    public private(set) var searchText = ""

    public init() {}

    /// - Parameters:
    ///   - character: the typed character.
    ///   - maxDigits: 2 when the switcher lists every app, 1 for the current app only.
    ///   - accepts: whether a prefix matches at least one window in the current view.
    public mutating func type(_ character: String, maxDigits: Int, accepts: (String) -> Bool) -> Result {
        let isDigit = character.count == 1 && character.first.map { $0.isASCII && $0.isNumber } == true
        if isDigit, searchText.isEmpty {
            guard prefix.count < maxDigits else { return .ignored }
            let candidate = prefix + character
            guard accepts(candidate) else { return .ignored }
            prefix = candidate
            return .number(prefix)
        }
        guard prefix.isEmpty else { return .ignored }
        searchText += character
        return .search(searchText)
    }

    /// During number input the key is ignored (R5b); during a search it is typed; otherwise it cycles.
    public var shortcutPress: ShortcutPress {
        if !prefix.isEmpty { return .ignore }
        if !searchText.isEmpty { return .type }
        return .step
    }

    public mutating func backspace() -> Result {
        if !prefix.isEmpty {
            prefix.removeLast()
            return .number(prefix)
        }
        if !searchText.isEmpty { searchText.removeLast() }
        return .search(searchText)
    }
}
