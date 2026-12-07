import Foundation
import HiPayPayments

/// What a card order asks the gateway to do with the payment.
public enum HiPayOperation: Sendable {
    /// Authorize and capture at once.
    case sale
    /// Authorize only: your backend captures or cancels the order later, with its own credentials.
    case authorization

    var kmp: HiPayPayments.Operation {
        switch self {
        case .sale: return .sale
        case .authorization: return .authorization
        }
    }
}
