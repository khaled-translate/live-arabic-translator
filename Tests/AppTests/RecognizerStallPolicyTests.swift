import XCTest
@testable import LiveArabicTranslator

final class RecognizerStallPolicyTests: XCTestCase {
    func testFiresOnSilenceAfterResultsAlreadyArrived() {
        let policy = RecognizerStallPolicy()
        // The field bug: 31 partials already counted, so an old partialCount == 0 rule never fired.
        XCTAssertTrue(policy.shouldRestart(buffersHandedOver: 46, secondsSinceLastResult: 9, attempts: 0))
    }

    func testDoesNotFireWhileResultsAreArriving() {
        let policy = RecognizerStallPolicy()
        XCTAssertFalse(policy.shouldRestart(buffersHandedOver: 46, secondsSinceLastResult: 2, attempts: 0))
    }

    func testDoesNotFireWithoutBuffers() {
        let policy = RecognizerStallPolicy()
        XCTAssertFalse(policy.shouldRestart(buffersHandedOver: 0, secondsSinceLastResult: 30, attempts: 0))
    }

    func testStopsAfterTheRestartBudget() {
        let policy = RecognizerStallPolicy()
        XCTAssertFalse(policy.shouldRestart(buffersHandedOver: 46, secondsSinceLastResult: 30, attempts: policy.maxRestarts))
    }
}
