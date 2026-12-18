import XCTest
@testable import OpenContextsCore

final class NumberInputTests: XCTestCase {
    /// Numbers that exist in the view: 11, 12, 21 (and so prefixes 1 and 2).
    private let existing: Set<String> = ["1", "11", "12", "2", "21"]
    private var accepts: (String) -> Bool { { self.existing.contains($0) } }

    func testDigitFirstStartsNumberInputUpToTwoDigits() {
        var input = NumberInput()
        XCTAssertEqual(input.type("2", maxDigits: 2, accepts: accepts), .number("2"))
        XCTAssertEqual(input.type("1", maxDigits: 2, accepts: accepts), .number("21"))
        XCTAssertEqual(input.type("1", maxDigits: 2, accepts: accepts), .ignored)
        XCTAssertEqual(input.prefix, "21")
    }

    func testCurrentAppViewTakesOneDigit() {
        var input = NumberInput()
        XCTAssertEqual(input.type("1", maxDigits: 1, accepts: { $0 == "1" }), .number("1"))
        XCTAssertEqual(input.type("1", maxDigits: 1, accepts: { _ in true }), .ignored)
    }

    func testUnknownNumbersAndZeroAreIgnored() {
        var input = NumberInput()
        XCTAssertEqual(input.type("9", maxDigits: 2, accepts: accepts), .ignored)
        XCTAssertEqual(input.type("0", maxDigits: 2, accepts: accepts), .ignored)
        XCTAssertEqual(input.prefix, "")
    }

    func testLetterDuringNumberInputIsIgnored() {
        var input = NumberInput()
        _ = input.type("2", maxDigits: 2, accepts: accepts)
        _ = input.type("1", maxDigits: 2, accepts: accepts)
        XCTAssertEqual(input.backspace(), .number("2"))
        XCTAssertEqual(input.type("f", maxDigits: 2, accepts: accepts), .ignored)
        XCTAssertEqual(input.searchText, "")
    }

    func testRejectedDigitThenBackspaceLetsLetterSearch() {
        var input = NumberInput()
        _ = input.type("2", maxDigits: 2, accepts: accepts)
        XCTAssertEqual(input.type("9", maxDigits: 2, accepts: accepts), .ignored)
        XCTAssertEqual(input.backspace(), .number(""))
        XCTAssertEqual(input.type("f", maxDigits: 2, accepts: accepts), .search("f"))
    }

    func testSwitcherShortcutKeyIgnoredDuringNumberInputTypedDuringSearchElseSteps() {
        var input = NumberInput()
        XCTAssertEqual(input.shortcutPress, .step)
        _ = input.type("2", maxDigits: 2, accepts: accepts)
        XCTAssertEqual(input.shortcutPress, .ignore)
        _ = input.backspace()
        _ = input.type("f", maxDigits: 2, accepts: accepts)
        XCTAssertEqual(input.shortcutPress, .type)
    }

    func testRejectedDigitDoesNotStopTheShortcutFromStepping() {
        var input = NumberInput()
        XCTAssertEqual(input.type("0", maxDigits: 2, accepts: accepts), .ignored)
        XCTAssertEqual(input.shortcutPress, .step)
    }

    func testLetterFirstSearchesAndLaterDigitsAreSearchText() {
        var input = NumberInput()
        XCTAssertEqual(input.type("f", maxDigits: 2, accepts: accepts), .search("f"))
        XCTAssertEqual(input.type("2", maxDigits: 2, accepts: accepts), .search("f2"))
        XCTAssertEqual(input.backspace(), .search("f"))
        XCTAssertEqual(input.backspace(), .search(""))
        XCTAssertEqual(input.backspace(), .search(""))
        XCTAssertEqual(input.type("2", maxDigits: 2, accepts: accepts), .number("2"))
    }
}
