// PCI: the card path — NEVER log here.
import Foundation
import HiPayCore
import HiPayPayments

/// What ``HiPayCardEntryController/authorize(orderId:amount:currency:description:language:redirectScheme:authenticationIndicator:signature:customer:shipping:threeDS:saveCard:options:)``
/// hands back: an `Authorization` order your backend captures or cancels.
///
/// `token` lives in memory only: hand it to your backend, never persist or log it.
/// `transactionReference` is nil when the order's response was lost: reconcile by your order id.
/// `transaction` is the final state, `.completed` with status `116` once authorized.
public struct HiPayCardAuthorization: Sendable {
    public let token: String
    public let transactionReference: String?
    public let transaction: HiPayTransaction
}

extension HiPayCardAuthorization: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Redacted: `print` and string interpolation would otherwise emit the token.
    public var description: String {
        "HiPayCardAuthorization(token: <redacted>, transactionReference: \(transactionReference ?? "nil"), "
            + "state: \(transaction.state), status: \(transaction.status ?? "nil"))"
    }

    public var debugDescription: String { description }

    /// `dump`, crash reporters and loggers walk the stored properties whatever `description` says.
    public var customMirror: Mirror {
        Mirror(self, children: [
            "token": "<redacted>", "transactionReference": transactionReference as Any, "transaction": transaction,
        ], displayStyle: .struct)
    }
}

/// An authorization the controller placed, as ``HiPayCardEntryController/authorizations`` lists it.
///
/// Read `isOpen` to know whether it still waits for your backend (status `116`, `112`, `142` or
/// `117`) rather than interpreting `status` yourself. `referenceKnown` is false while the order's
/// response is lost. No token, no reference: nothing here can rebuild a payment.
public struct HiPayPendingAuthorization: Sendable, Equatable {
    public let orderId: String
    public let state: HiPayTransactionState
    public let status: String?
    public let isOpen: Bool
    public let amount: String
    public let currency: String
    public let createdAt: Date
    public let referenceKnown: Bool
}

extension HiPayPendingAuthorization {
    init(_ kmp: HiPayPendingPayment) {
        let state: HiPayTransactionState
        switch kmp.lastState {
        case .completed: state = .completed
        case .forwarding: state = .forwarding
        case .pending: state = .pending
        case .declined: state = .declined
        default: state = .error
        }
        self.init(
            orderId: kmp.orderId,
            state: state,
            status: kmp.status,
            isOpen: kmp.isOpen,
            amount: kmp.amount,
            currency: kmp.currency,
            createdAt: Date(timeIntervalSince1970: TimeInterval(kmp.createdAt) / 1000),
            referenceKnown: kmp.referenceKnown
        )
    }
}
