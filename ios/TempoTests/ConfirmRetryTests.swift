import XCTest
@testable import Tempo

/// A confirm card that fails comes back as **Retry**, and for the failure that button was
/// written for that is honest: a Supabase read or write that lost the network lands on the
/// next tap.
///
/// It is a lie for a rejection the card earned on its own content. On 2026-12-27 one account
/// logged three identical `coach.action_failed` rows in four seconds, all `nothingStated`:
/// `RunCorrection.amend` refused a card that stated no change, `confirm` resent the same
/// payload, and it refused it again, three times, because nothing about tapping Retry edits
/// the card. The athlete was following the only instruction on screen (#317).
///
/// These pin the classification rather than the button, because that is the part that can be
/// wrong silently. The failure mode in each direction is unequal and worth naming: a card that
/// wrongly keeps Retry costs a tap and an error row, while a card that wrongly loses it
/// strands a change the athlete asked for behind a button that is no longer there. So
/// `isRetriable` defaults to true, and every `false` below is a case somebody chose.
final class ConfirmRetryTests: XCTestCase {

    // MARK: - Rejections the card earned on its own facts

    /// Every `RunCorrection.Rejection`. Written as a switch rather than a list so that adding
    /// a case to `Rejection` fails to compile here until somebody decides which side it is on.
    private func everyRejection() -> [RunCorrection.Rejection] {
        let all: [RunCorrection.Rejection] = [
            .nothingStated,
            .notPositive("distance"),
            .unreadableTime("duration"),
            .contradictory("a pace and a duration"),
            .incomplete("a distance or a duration"),
            .implausiblePace,
            .implausibleHeartRate,
        ]
        for rejection in all {
            switch rejection {
            case .nothingStated, .notPositive, .unreadableTime, .contradictory,
                 .incomplete, .implausiblePace, .implausibleHeartRate:
                continue
            }
        }
        return all
    }

    func testEveryRunCorrectionRejectionIsNonRetriable() {
        for rejection in everyRejection() {
            XCTAssertFalse(
                ConfirmRetry.isRetriable(rejection),
                "\(rejection) is computed from the card's own stated facts, so resending that "
                + "card unchanged reaches the same refusal"
            )
        }
    }

    /// The exact case from #317, called out on its own because it is the one that happened.
    func testNothingStatedIsNonRetriable() {
        XCTAssertFalse(ConfirmRetry.isRetriable(RunCorrection.Rejection.nothingStated))
    }

    /// A card missing something the plan needs is missing it on the second tap too.
    func testBadParamsIsNonRetriable() {
        XCTAssertFalse(ConfirmRetry.isRetriable(ActionError.badParams))
    }

    /// An end_goal card with no goal or plan left to end (#238). Confirming again ends the
    /// same nothing.
    func testNothingToEndIsNonRetriable() {
        XCTAssertFalse(ConfirmRetry.isRetriable(ActionError.nothingToEnd))
    }

    // MARK: - Failures a second tap can genuinely clear

    /// The failure Retry was written for: the write reached the network and the network lost
    /// it. Nothing about the card is wrong.
    func testTransientNetworkFailureIsRetriable() {
        XCTAssertTrue(ConfirmRetry.isRetriable(URLError(.networkConnectionLost)))
        XCTAssertTrue(ConfirmRetry.isRetriable(URLError(.timedOut)))
    }

    /// A row that came back in a shape the app couldn't read is not the card's fault either,
    /// and the next read may well succeed.
    func testDecodingFailureIsRetriable() {
        let context = DecodingError.Context(codingPath: [], debugDescription: "distance_m missing")
        XCTAssertTrue(ConfirmRetry.isRetriable(DecodingError.valueNotFound(Int.self, context)))
    }

    /// Unrecognized errors keep their button. This is the default the whole classification
    /// leans on: `ConfirmRetry` takes Retry away only from cases named above, never by
    /// failing to recognise something.
    func testAnUnrecognizedErrorIsRetriable() {
        struct SomethingNew: Error {}
        XCTAssertTrue(ConfirmRetry.isRetriable(SomethingNew()))
    }

    /// `plan` refusing the payload is left retriable on purpose (#184). It is the function's
    /// judgment, not this app's, and #317 scoped itself to the client-side rejections.
    func testPlanRefusedKeepsItsRetryForNow() {
        XCTAssertTrue(ConfirmRetry.isRetriable(ActionError.planRefused(PlanRequest.distanceRequired)))
    }

    /// A used-up allowance says nothing about the card. `apply` answers this one before the
    /// classification is consulted, with a notice instead of an error; it is pinned here so
    /// that stays true if the order ever changes.
    func testUsageLimitedIsRetriable() {
        let refusal = UsageLimit.Refusal(message: "Out of allowance for now.")
        XCTAssertTrue(ConfirmRetry.isRetriable(ActionError.usageLimited(refusal)))
    }

    // MARK: - Cancellation is a separate question

    /// A cancelled confirm is not a rejected card, and it must not lose its Retry: the write
    /// may never have been attempted (#155 and the chain after it).
    func testCancellationKeepsItsRetry() {
        XCTAssertTrue(ConfirmRetry.isRetriable(CancellationError()))
        XCTAssertTrue(ConfirmRetry.isRetriable(URLError(.cancelled)))
    }
}
