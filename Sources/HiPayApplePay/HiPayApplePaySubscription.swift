//
//  HiPayApplePaySubscription.swift
//  HiPayApplePay
//
//  The Swift entry points for an Apple Pay subscription: the SDK places the first payment
//  (`paySubscription`), or it returns the mandate only and the merchant backend places it
//  (`tokenizeSubscription`).
//
//  Thin wrappers over the shared Kotlin flow — `runApplePaySubscription` /
//  `runApplePaySubscriptionTokenOnly` — so the sheet, the checks and the results are identical here
//  and on Compose Multiplatform. Nothing is validated in Swift: every rule lives in the core.
//

import Foundation
import HiPayCore
@_implementationOnly import HiPayPayments

// MARK: - Terms

/// The plan types, a HiPay notion never sent to the wallet. Expected inputs and total due today:
/// - ``simple``: no start, no end, no trial; total = the regular amount.
/// - ``deferred``: a start after today, no end, no trial; total = 0.
/// - ``bounded``: an end, an optional start after today, no trial; total = the regular amount, 0 with a start.
/// - ``trial``: a trial, no start (the SDK computes it), an optional end; total = the trial amount.
public enum HiPayRecurringPlan: Sendable {
    case simple
    case trial
    case deferred
    case bounded
}

/// The billing interval unit.
public enum HiPayRecurringInterval: Sendable {
    case day
    case week
    case month
    case year
}

/// The recurring instalment, `amount` per `intervalCount` `interval`s.
///
/// Amounts are decimal strings with at most the currency's ISO 4217 decimals. Dates are `YYYY-MM-DD`,
/// when the plan takes them; pass `nil`, never an empty string, when it does not. `startDate` is the
/// first payment; `endDate` is the end of the subscription, excluded: the last payment falls one
/// interval before it. Twelve monthly payments from 2026-12-17 end on 2027-12-17 (last payment
/// 2027-11-17), and the Apple Pay sheet reads 12 months.
public struct HiPayRecurringBilling: Sendable {
    public var label: String
    public var amount: String
    public var interval: HiPayRecurringInterval
    public var intervalCount: Int
    public var startDate: String?
    public var endDate: String?

    public init(
        label: String,
        amount: String,
        interval: HiPayRecurringInterval,
        intervalCount: Int,
        startDate: String? = nil,
        endDate: String? = nil
    ) {
        self.label = label
        self.amount = amount
        self.interval = interval
        self.intervalCount = intervalCount
        self.startDate = startDate
        self.endDate = endDate
    }
}

/// A trial from today for `intervalCount` `interval`s, free (`"0"`) or paid; `amount` covers the whole
/// trial, once. The regular billing starts when it ends.
public struct HiPayTrialBilling: Sendable {
    public var label: String
    public var amount: String
    public var interval: HiPayRecurringInterval
    public var intervalCount: Int

    public init(label: String, amount: String, interval: HiPayRecurringInterval, intervalCount: Int) {
        self.label = label
        self.amount = amount
        self.interval = interval
        self.intervalCount = intervalCount
    }
}

/// The subscription terms the Apple Pay sheet shows, as the merchant describes them. The SDK checks
/// them against the `plan` before the sheet opens and computes only what follows from them: the trial
/// end and the total due today.
///
/// URLs are `https` strings. `tokenNotificationURL` is where Apple notifies the merchant of changes
/// to the token; it is mandatory. An empty `billingAgreement` means absent.
public struct HiPayRecurringTerms: Sendable {
    public var plan: HiPayRecurringPlan
    public var paymentDescription: String
    public var regularBilling: HiPayRecurringBilling
    public var trialBilling: HiPayTrialBilling?
    public var managementURL: String
    public var tokenNotificationURL: String
    public var billingAgreement: String?

    public init(
        plan: HiPayRecurringPlan,
        paymentDescription: String,
        regularBilling: HiPayRecurringBilling,
        trialBilling: HiPayTrialBilling? = nil,
        managementURL: String,
        tokenNotificationURL: String,
        billingAgreement: String? = nil
    ) {
        self.plan = plan
        self.paymentDescription = paymentDescription
        self.regularBilling = regularBilling
        self.trialBilling = trialBilling
        self.managementURL = managementURL
        self.tokenNotificationURL = tokenNotificationURL
        self.billingAgreement = billingAgreement
    }
}

extension HiPayRecurringTerms: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Redacted: the two URLs may carry the merchant's own identifiers or keys.
    public var description: String {
        "HiPayRecurringTerms(plan: \(plan), regularBilling: \(regularBilling.amount) every \(regularBilling.intervalCount) "
            + "\(regularBilling.interval), trial: \(trialBilling.map(\.amount) ?? "none"), "
            + "managementURL: <redacted>, tokenNotificationURL: <redacted>)"
    }

    public var debugDescription: String { description }

    /// `dump` walks the stored properties whatever `description` says: list them without the URLs.
    public var customMirror: Mirror {
        Mirror(self, children: [
            "plan": plan, "paymentDescription": paymentDescription, "regularBilling": regularBilling,
            "trialBilling": trialBilling as Any, "managementURL": "<redacted>", "tokenNotificationURL": "<redacted>",
            "billingAgreement": billingAgreement as Any,
        ], displayStyle: .struct)
    }
}

// MARK: - Mandate

/// What the merchant backend needs to charge the subscription: the reusable token and the card it
/// stands for. Hand it to your backend and never persist or log the token in the app.
///
/// `paymentProduct` is the product to use for the first payment, when the backend places it, and for
/// every next instalment. `transactionReference` is the first payment's reference; absent when the SDK
/// placed no payment or when its response was lost.
///
/// The schedule the sheet showed, as `yyyy-MM-dd`, for the backend to charge on: `regularStartDate` is the
/// first regular instalment (the trial end, the start you set, or the day of the enrolment);
/// `trialStartDate` and `trialEndDate` bound the trial, `nil` without one.
public struct HiPayRecurringMandate: Sendable {
    public let token: String
    public let brand: String?
    public let domesticNetwork: String?
    public let paymentProduct: String
    public let maskedPan: String?
    public let expiryMonth: String?
    public let expiryYear: String?
    public let transactionReference: String?
    public let regularStartDate: String?
    public let trialStartDate: String?
    public let trialEndDate: String?
}

extension HiPayRecurringMandate: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Redacted: `print` and string interpolation would otherwise emit the token.
    public var description: String {
        "HiPayRecurringMandate(brand: \(brand ?? "nil"), domesticNetwork: \(domesticNetwork ?? "nil"), "
            + "paymentProduct: \(paymentProduct), maskedPan: \(maskedPan ?? "nil"), "
            + "expiry: \(expiryMonth ?? "nil")/\(expiryYear ?? "nil"), "
            + "transactionReference: \(transactionReference ?? "nil"), "
            + "regularStartDate: \(regularStartDate ?? "nil"), trialStartDate: \(trialStartDate ?? "nil"), "
            + "trialEndDate: \(trialEndDate ?? "nil"), token: <redacted>)"
    }

    public var debugDescription: String { description }

    /// `dump`, crash reporters and loggers walk the stored properties through reflection, whatever
    /// `description` says: list them with the token redacted.
    public var customMirror: Mirror {
        Mirror(self, children: [
            "token": "<redacted>", "brand": brand as Any, "domesticNetwork": domesticNetwork as Any,
            "paymentProduct": paymentProduct, "maskedPan": maskedPan as Any, "expiryMonth": expiryMonth as Any,
            "expiryYear": expiryYear as Any, "transactionReference": transactionReference as Any,
            "regularStartDate": regularStartDate as Any, "trialStartDate": trialStartDate as Any,
            "trialEndDate": trialEndDate as Any,
        ], displayStyle: .struct)
    }
}

// MARK: - Outcomes

/// The outcome of ``HiPayApplePayPayment/paySubscription(configuration:applePay:order:terms:referenceDate:customerCountry:)``,
/// decided on the transaction state, never on the HTTP code.
///
/// A closed sheet, a decline and a transaction in error are outcomes, not errors. A thrown ``HiPayError``
/// means invalid input, a payment already in progress, a reusable token that could not be obtained (no
/// order placed), or an order request the gateway rejected outright (`.api`, `.client`).
public enum HiPayApplePaySubscriptionOutcome: Sendable {
    /// The first payment went through: the subscription is active.
    case accepted(transaction: HiPayTransaction, mandate: HiPayRecurringMandate, amountDue: String, currency: String)
    /// The issuer refused the first payment; no mandate.
    case declined(HiPayTransaction)
    /// Not yet known: the gateway reported pending, or the order response was lost, came too late, was a
    /// server error or could not be read (no transaction then). The customer may have been charged: do not pay again, let the backend
    /// reconcile on `orderId` with the mandate.
    case pending(orderId: String, transaction: HiPayTransaction?, mandate: HiPayRecurringMandate,
                 amountDue: String, currency: String)
    /// The payment did not go through: an abandoned authentication challenge or a gateway error; no mandate.
    case notCompleted(HiPayTransaction)
    /// The customer closed the sheet without authorizing: no order, no mandate. Not an error.
    case cancelled
    /// An outcome this version of the facade does not model. Never treat it as success or as a
    /// cancellation: reconcile on the order id.
    case unknown(String)
}

/// The outcome of ``HiPayApplePayPayment/tokenizeSubscription(configuration:applePay:terms:referenceDate:currency:countryCode:customerCountry:)``:
/// the SDK places no payment, your backend places the first one with the mandate.
public enum HiPayApplePaySubscriptionTokenOutcome: Sendable {
    /// The reusable token is valid. `amountDue` and `currency` are what the sheet showed as due today.
    case enrolled(mandate: HiPayRecurringMandate, amountDue: String, currency: String)
    /// The customer closed the sheet without authorizing: no mandate. Not an error.
    case cancelled
    /// An outcome this version of the facade does not model: treat it as no mandate.
    case unknown(String)
}

// MARK: - Entry points

extension HiPayApplePayPayment {

    /// Enrols the customer in an Apple Pay subscription and places its first payment, a Sale.
    ///
    /// For `simple` plans and `bounded` plans starting now, whose total due today is the regular amount,
    /// which `order` must carry. Checks run before the sheet and a failing one shows and calls nothing;
    /// each failure is ``HiPayError/validation(reason:)`` naming the parameter. A second call while an
    /// Apple Pay sheet is open fails with `.validation` too, so a double tap cannot create two orders.
    /// Cancelling the calling `Task` does not dismiss the sheet: wait for the outcome.
    ///
    /// - Parameters:
    ///   - referenceDate: today's date as your backend states it, `YYYY-MM-DD`: the trial end and the
    ///     date checks follow it, never the device clock.
    ///   - customerCountry: the customer's ISO country, optional; it narrows the networks offered.
    /// Call it from the Apple Pay button's tap action; the `.subscribe` button type suits it.
    @available(iOS 16.0, *)
    public static func paySubscription(
        configuration: HiPayConfiguration,
        applePay: HiPayApplePayConfiguration,
        order: HiPayApplePayOrder,
        terms: HiPayRecurringTerms,
        referenceDate: String,
        customerCountry: String? = nil
    ) async throws -> HiPayApplePaySubscriptionOutcome {
        // Built outside the do/catch: a rejected option already throws a mapped HiPayError, and
        // re-wrapping it through HiPayError.from would erase the case.
        let kmpOrder = try order.kmp
        do {
            let result = try await ApplePayPresenter_iosKt.runApplePaySubscription(
                config: configuration.kmpConfig,
                applePayConfig: applePay.kmp,
                order: kmpOrder,
                terms: terms.kmp,
                referenceDate: referenceDate,
                customerCountry: customerCountry
            )
            return HiPayApplePaySubscriptionOutcome(result)
        } catch {
            throw HiPayError.from(error)
        }
    }

    /// Enrols the customer in an Apple Pay subscription without a payment and returns the mandate.
    ///
    /// Your backend places the first payment with it, right after the enrolment, and every next
    /// instalment on the mandate's `paymentProduct`. Any plan. The sheet shows the total due today, in
    /// `currency`. Checks run before the sheet; each failure is ``HiPayError/validation(reason:)``, as is
    /// a second call while an Apple Pay sheet is open. Cancelling the calling `Task` does not dismiss the
    /// sheet: wait for the outcome, or the mandate is lost.
    ///
    /// - Parameters:
    ///   - referenceDate: today's date as your backend states it, `YYYY-MM-DD`.
    ///   - countryCode: the merchant's ISO country, required by Apple Pay.
    ///   - customerCountry: the customer's ISO country, optional; it narrows the networks offered.
    /// Call it from the Apple Pay button's tap action; the `.subscribe` button type suits it.
    @available(iOS 16.0, *)
    public static func tokenizeSubscription(
        configuration: HiPayConfiguration,
        applePay: HiPayApplePayConfiguration,
        terms: HiPayRecurringTerms,
        referenceDate: String,
        currency: String,
        countryCode: String,
        customerCountry: String? = nil
    ) async throws -> HiPayApplePaySubscriptionTokenOutcome {
        do {
            let result = try await ApplePayPresenter_iosKt.runApplePaySubscriptionTokenOnly(
                config: configuration.kmpConfig,
                applePayConfig: applePay.kmp,
                terms: terms.kmp,
                referenceDate: referenceDate,
                currency: currency,
                countryCode: countryCode,
                customerCountry: customerCountry
            )
            return HiPayApplePaySubscriptionTokenOutcome(result)
        } catch {
            throw HiPayError.from(error)
        }
    }
}

// MARK: - Bridges (private: integrators only ever see the Swift types above)

private extension HiPayRecurringTerms {
    var kmp: RecurringTerms {
        RecurringTerms(
            plan: plan.kmp,
            paymentDescription: paymentDescription,
            regularBilling: regularBilling.kmp,
            trialBilling: trialBilling?.kmp,
            managementURL: managementURL,
            tokenNotificationURL: tokenNotificationURL,
            billingAgreement: billingAgreement
        )
    }
}

private extension HiPayRecurringBilling {
    var kmp: RecurringBilling {
        RecurringBilling(
            label: label,
            amount: amount,
            interval: interval.kmp,
            intervalCount: Int32(clamping: intervalCount),
            startDate: startDate,
            endDate: endDate
        )
    }
}

private extension HiPayTrialBilling {
    var kmp: TrialBilling {
        TrialBilling(label: label, amount: amount, interval: interval.kmp, intervalCount: Int32(clamping: intervalCount))
    }
}

private extension HiPayRecurringPlan {
    var kmp: RecurringPlan {
        switch self {
        case .simple: return .simple
        case .trial: return .trial
        case .deferred: return .deferred
        case .bounded: return .bounded
        }
    }
}

private extension HiPayRecurringInterval {
    var kmp: RecurringInterval {
        switch self {
        case .day: return .day
        case .week: return .week
        case .month: return .month
        case .year: return .year
        }
    }
}

private extension HiPayRecurringMandate {
    init(_ kmp: RecurringMandate) {
        self.init(
            token: kmp.token,
            brand: kmp.brand,
            domesticNetwork: kmp.domesticNetwork,
            paymentProduct: kmp.paymentProduct,
            maskedPan: kmp.pan,
            expiryMonth: kmp.expiryMonth,
            expiryYear: kmp.expiryYear,
            transactionReference: kmp.transactionReference,
            regularStartDate: kmp.regularStartDate,
            trialStartDate: kmp.trialStartDate,
            trialEndDate: kmp.trialEndDate
        )
    }
}

private extension HiPayApplePaySubscriptionOutcome {
    /// One case per Kotlin subclass; ordered so no case can be swallowed by a superclass match.
    init(_ kmp: ApplePaySubscriptionResult) {
        switch kmp {
        case let accepted as ApplePaySubscriptionResult.Accepted:
            self = .accepted(
                transaction: HiPayTransaction(accepted.transaction),
                mandate: HiPayRecurringMandate(accepted.mandate),
                amountDue: accepted.amountDue,
                currency: accepted.currency
            )
        case let declined as ApplePaySubscriptionResult.Declined:
            self = .declined(HiPayTransaction(declined.transaction))
        case let pending as ApplePaySubscriptionResult.Pending:
            self = .pending(
                orderId: pending.orderId,
                transaction: pending.transaction.map(HiPayTransaction.init),
                mandate: HiPayRecurringMandate(pending.mandate),
                amountDue: pending.amountDue,
                currency: pending.currency
            )
        case let notCompleted as ApplePaySubscriptionResult.NotCompleted:
            self = .notCompleted(HiPayTransaction(notCompleted.transaction))
        case is ApplePaySubscriptionResult.Cancelled:
            self = .cancelled
        default:
            self = .unknown(String(describing: type(of: kmp)))
        }
    }
}

private extension HiPayApplePaySubscriptionTokenOutcome {
    init(_ kmp: ApplePaySubscriptionTokenResult) {
        switch kmp {
        case let enrolled as ApplePaySubscriptionTokenResult.Enrolled:
            self = .enrolled(
                mandate: HiPayRecurringMandate(enrolled.mandate),
                amountDue: enrolled.amountDue,
                currency: enrolled.currency
            )
        case is ApplePaySubscriptionTokenResult.Cancelled:
            self = .cancelled
        default:
            self = .unknown(String(describing: type(of: kmp)))
        }
    }
}
