import XCTest
@testable import OpenContextsCore

final class WindowEligibilityTests: XCTestCase {
    func testAuxiliaryWindowsAreExcludedDespiteTitles() {
        XCTAssertFalse(include(.attributes(role: "AXWindow", subrole: "AXDialog"), hasTitle: true))
        XCTAssertFalse(include(.attributes(role: "AXWindow", subrole: "AXUnknown"), hasTitle: true))
        XCTAssertFalse(include(.attributes(role: "AXWindow", subrole: "AXSystemDialog"), hasTitle: true))
    }

    func testTaskWindowsRemainEligible() {
        XCTAssertTrue(include(.attributes(role: "AXWindow", subrole: "AXStandardWindow"), hasTitle: true))
        XCTAssertTrue(include(.attributes(role: "AXWindow", subrole: "AXDialog"), isModal: true))
        XCTAssertTrue(include(.attributes(role: "AXWindow", subrole: "AXSystemDialog"), isModal: true))
        XCTAssertTrue(include(.attributes(role: "AXWindow", subrole: "AXDialog"),
                              hasTitle: true, taskCapability: .supported))
        XCTAssertTrue(include(.attributes(role: "AXWindow", subrole: "AXUnknown"),
                              taskCapability: .supported))
        XCTAssertFalse(include(.attributes(role: "AXWindow", subrole: "AXFloatingWindow")))
        XCTAssertFalse(include(.attributes(role: "AXPopover", subrole: nil)))
        XCTAssertFalse(include(.attributes(role: "AXWindow", subrole: nil)))
    }

    func testNewBlankNonModalDialogIsExcludedDespiteTaskCapability() {
        let dialog = WindowCandidateState.attributes(role: "AXWindow", subrole: "AXDialog")
        XCTAssertFalse(include(dialog, taskCapability: .supported))
        XCTAssertTrue(include(dialog, hasTitle: true, taskCapability: .supported))
        XCTAssertTrue(include(dialog, hasDocument: true, taskCapability: .supported))
        XCTAssertTrue(include(dialog, isModal: true, taskCapability: .supported))
        XCTAssertTrue(include(dialog, modalStatusUnknown: true, taskCapability: .supported))
    }

    func testTrackedDialogLosingItsTitleWhileHiddenStillRequiresTaskCapability() {
        let dialog = WindowCandidateState.attributes(role: "AXWindow", subrole: "AXDialog")
        XCTAssertTrue(include(dialog, taskCapability: .supported, previouslyTracked: true))
        XCTAssertTrue(include(dialog, taskCapability: .readFailed, previouslyTracked: true))
        XCTAssertFalse(include(dialog, taskCapability: .unsupported, previouslyTracked: true))
        XCTAssertFalse(include(dialog, taskCapability: .readFailed))
    }

    func testRestoredHiddenDialogNeedsLiveWindowAndCapability() {
        let dialog = WindowCandidateState.attributes(role: "AXWindow", subrole: "AXDialog")
        XCTAssertTrue(include(dialog, taskCapability: .supported, matchesHiddenWindow: true))
        XCTAssertFalse(include(dialog, taskCapability: .readFailed, matchesHiddenWindow: true))
        XCTAssertFalse(include(dialog, taskCapability: .unsupported, matchesHiddenWindow: true))
        XCTAssertFalse(include(.notListed, taskCapability: .supported, matchesHiddenWindow: true))
        XCTAssertFalse(include(.attributeReadFailed, matchesHiddenWindow: true))
        XCTAssertFalse(include(.attributes(role: "AXWindow", subrole: "AXSystemDialog"),
                               taskCapability: .supported, matchesHiddenWindow: true))
    }

    func testHiddenWindowHistorySurvivesRestartOnlyForSameProcessAndWindow() throws {
        let launch = Date(timeIntervalSinceReferenceDate: 12345.123456)
        var history = HiddenWindowHistory()
        history.record(processID: 7, launchDate: launch, windowIDs: [41, 42])
        let data = try PropertyListEncoder().encode(history)
        var restored = try PropertyListDecoder().decode(HiddenWindowHistory.self, from: data)
        XCTAssertEqual(restored.candidates(processID: 7, launchDate: launch, isHidden: true), [41, 42])
        XCTAssertTrue(restored.candidates(processID: 8, launchDate: launch, isHidden: true).isEmpty)
        XCTAssertTrue(restored.candidates(processID: 7, launchDate: launch.addingTimeInterval(1),
                                          isHidden: true).isEmpty)
        XCTAssertTrue(history.candidates(processID: 7, launchDate: launch, isHidden: false).isEmpty)
        XCTAssertTrue(history.candidates(processID: 7, launchDate: launch, isHidden: true).isEmpty)
    }

    func testNonModalSystemDialogIsExcludedDespiteTaskCapability() {
        let systemDialog = WindowCandidateState.attributes(role: "AXWindow", subrole: "AXSystemDialog")
        XCTAssertFalse(include(systemDialog, taskCapability: .supported))
        XCTAssertFalse(include(systemDialog, taskCapability: .supported, previouslyTracked: true))
    }

    func testSystemDialogUnknownModalStatusOnlyRetainsKnownWindow() {
        let systemDialog = WindowCandidateState.attributes(role: "AXWindow", subrole: "AXSystemDialog")
        XCTAssertFalse(include(systemDialog, modalStatusUnknown: true, taskCapability: .supported))
        XCTAssertTrue(include(systemDialog, modalStatusUnknown: true,
                              taskCapability: .supported, previouslyTracked: true))
    }

    func testTransientFailureRetainsKnownWindowButConfirmedRemovalDoesNot() {
        XCTAssertTrue(include(.attributeReadFailed, previouslyTracked: true))
        XCTAssertTrue(include(.missingRole, previouslyTracked: true))
        XCTAssertFalse(include(.attributeReadFailed, previouslyTracked: false))
        XCTAssertFalse(include(.notListed, previouslyTracked: true))
        XCTAssertTrue(include(.attributes(role: "AXWindow", subrole: "AXDialog"),
                              modalStatusUnknown: true,
                              taskCapability: .readFailed, previouslyTracked: true))
        XCTAssertFalse(include(.attributes(role: "AXWindow", subrole: "AXDialog"),
                               hasTitle: true, previouslyTracked: true))
    }

    func testBlankWindowRequiresOrdinaryWindowCapability() {
        let standard = WindowCandidateState.attributes(role: "AXWindow", subrole: "AXStandardWindow")
        XCTAssertFalse(include(standard))
        XCTAssertTrue(include(standard, taskCapability: .supported))
        XCTAssertTrue(include(standard, hasTitle: true))
        XCTAssertTrue(include(standard, hasDocument: true))
        XCTAssertFalse(include(standard, taskCapability: .readFailed))
        XCTAssertTrue(include(standard, taskCapability: .readFailed, previouslyTracked: true))
    }

    private func include(
        _ state: WindowCandidateState,
        hasTitle: Bool = false,
        hasDocument: Bool = false,
        isModal: Bool = false,
        modalStatusUnknown: Bool = false,
        taskCapability: WindowTaskCapability = .unsupported,
        previouslyTracked: Bool = false,
        matchesHiddenWindow: Bool = false
    ) -> Bool {
        WindowEligibilityPolicy.shouldInclude(
            state,
            hasTitle: hasTitle,
            hasDocument: hasDocument,
            isModal: isModal,
            modalStatusUnknown: modalStatusUnknown,
            taskCapability: taskCapability,
            previouslyTracked: previouslyTracked,
            matchesHiddenWindow: matchesHiddenWindow
        )
    }
}
