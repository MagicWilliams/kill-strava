import Foundation

/// Why a confirm card didn't go through. `message` is what the athlete reads under it: a bare
/// "didn't go through" left David tapping Confirm on a card that could never succeed.
///
/// Declared here rather than inside `ChatStore` because `ConfirmRetry` below and the test that
/// pins it both have to see every case, and the cases are pure data plus one line of copy.
enum ActionError: Error {
    case badParams
    /// `plan` turned the card away for something on it (#184: `distance_required`). Same
    /// words as `badParams` for the athlete; the reason is for `coach.action_failed`.
    case planRefused(String)
    /// An end_goal card with no goal or plan left to end (#238).
    case nothingToEnd
    /// `plan` is out of allowance for now. Nothing is wrong with the card.
    case usageLimited(UsageLimit.Refusal)
    var message: String {
        switch self {
        case .badParams, .planRefused:
            return "That card is missing something the plan needs. Ask the coach to propose it again."
        case .nothingToEnd:
            return GoalRetirement.nothingToEnd
        case .usageLimited(let refusal):
            return refusal.message
        }
    }
}

/// "Would tapping this card again do anything?"
///
/// A card that ends `.failed` has always come back as **Retry**, and that was true of the
/// failure the button was written for: a Supabase read or write inside `applyAmend`/`applyAdd`
/// that lost the network. Tap again on a better connection and the write lands.
///
/// It is not true of a rejection the card earned on its own content. Every
/// `RunCorrection.Rejection` is computed from the facts stated on the card, and so are
/// `ActionError.badParams` and `.nothingToEnd`; `confirm` resends that same payload unchanged,
/// so the second attempt reaches the identical `throw`. On 2026-12-27 one account tapped
/// through that loop three times in four seconds and logged three identical
/// `coach.action_failed` rows with `nothingStated` (#317). The button was the whole
/// instruction, and it pointed at the one thing that could not help.
///
/// Two cases stay retriable. `.usageLimited` never reaches here at all: `apply` answers it
/// before the classification, with a notice rather than an error, because waiting is what
/// makes the next tap work. `.planRefused` is the `plan` function's judgment of the payload
/// rather than this app's, and #317 did not ask to reclassify it; if it should also lose its
/// Retry, that is one line here and a case in the test.
///
/// Deliberately narrow, like `Cancellation`: anything unrecognized is retriable. A card that
/// wrongly keeps its Retry costs a tap and an error row. A card that wrongly loses it strands
/// a change the athlete asked for behind a button that is gone.
enum ConfirmRetry {

    static func isRetriable(_ error: Error) -> Bool {
        if error is RunCorrection.Rejection { return false }
        if let action = error as? ActionError {
            switch action {
            case .badParams, .nothingToEnd: return false
            case .planRefused, .usageLimited: return true
            }
        }
        return true
    }
}
