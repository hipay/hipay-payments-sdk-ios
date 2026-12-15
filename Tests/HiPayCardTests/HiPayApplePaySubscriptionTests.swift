import Foundation
@testable import HiPayApplePay
import HiPayCore
import XCTest

/// The Swift subscription surface: the types build without `#available`, both outcomes can be switched
/// over exhaustively, the terms reach the core intact (its validation answers, offline, before any sheet
/// or network call), and no token or URL leaks through `print` or `dump`. The Kotlin results have
/// internal constructors, so the result mapping cannot be driven from here: it is a one-to-one switch.
final class HiPayApplePaySubscriptionTests: XCTestCase {

    private let configuration = HiPayConfiguration(username: "user", password: "password", environment: .stage)
    private let applePay = HiPayApplePayConfiguration(
        merchantIdentifier: "merchant.com.example",
        privateKeyPassword: "p12",
        merchantDisplayName: "Example"
    )
    private let order = HiPayApplePayOrder(
        orderId: "ORDER-1",
        amount: "9.99",
        currency: "EUR",
        countryCode: "FR",
        description: "Subscription",
        redirectScheme: "example"
    )

    private func terms(plan: HiPayRecurringPlan, startDate: String? = nil) -> HiPayRecurringTerms {
        HiPayRecurringTerms(
            plan: plan,
            paymentDescription: "Monthly plan",
            regularBilling: HiPayRecurringBilling(
                label: "Monthly", amount: "9.99", interval: .month, intervalCount: 1, startDate: startDate
            ),
            managementURL: "https://example.com/manage",
            tokenNotificationURL: "https://example.com/notify"
        )
    }

    func testMalformedReferenceDateIsRefusedBeforeTheSheet() async throws {
        guard #available(iOS 16, *) else { throw XCTSkip("Apple Pay recurring requires iOS 16") }
        do {
            _ = try await HiPayApplePayPayment.tokenizeSubscription(
                configuration: configuration, applePay: applePay, terms: terms(plan: .simple),
                referenceDate: "24/11/2026", currency: "EUR", countryCode: "FR"
            )
            XCTFail("expected a validation error")
        } catch HiPayError.validation(let reason) {
            XCTAssertTrue(reason.contains("referenceDate"), reason)
        }
    }

    func testDeferredPlanIsRefusedForASaleBeforeTheSheet() async throws {
        guard #available(iOS 16, *) else { throw XCTSkip("Apple Pay recurring requires iOS 16") }
        do {
            _ = try await HiPayApplePayPayment.paySubscription(
                configuration: configuration, applePay: applePay, order: order,
                terms: terms(plan: .deferred, startDate: "2026-12-24"), referenceDate: "2026-11-24"
            )
            XCTFail("expected a validation error")
        } catch HiPayError.validation(let reason) {
            XCTAssertTrue(reason.contains("is not an immediate plan"), reason)
        }
    }

    private func tokenizeReason(_ terms: HiPayRecurringTerms) async throws -> String? {
        guard #available(iOS 16, *) else { throw XCTSkip("Apple Pay recurring requires iOS 16") }
        do {
            _ = try await HiPayApplePayPayment.tokenizeSubscription(
                configuration: configuration, applePay: applePay, terms: terms,
                referenceDate: "2026-11-24", currency: "EUR", countryCode: "FR"
            )
            return nil
        } catch HiPayError.validation(let reason) {
            return reason
        }
    }

    /// Each refusal proves one field crossed the bridge where the core expects it.
    func testTermsReachTheCoreIntact() async throws {
        var simpleWithEnd = terms(plan: .simple)
        simpleWithEnd.regularBilling.endDate = "2027-11-24"
        let endReason = try await tokenizeReason(simpleWithEnd)
        XCTAssertTrue(endReason?.contains("regularBilling.endDate is not expected") == true, endReason ?? "no error")

        let trialMissing = try await tokenizeReason(terms(plan: .trial))
        XCTAssertTrue(trialMissing?.contains("trialBilling is required") == true, trialMissing ?? "no error")

        var trialZero = terms(plan: .trial)
        trialZero.trialBilling = HiPayTrialBilling(label: "Trial", amount: "0", interval: .week, intervalCount: 0)
        let zeroReason = try await tokenizeReason(trialZero)
        XCTAssertTrue(zeroReason?.contains("trialBilling.intervalCount must be at least 1") == true, zeroReason ?? "no error")
    }

    func testNeitherPrintNorDumpRevealsTheTokenOrTheUrls() {
        let mandate = HiPayRecurringMandate(
            token: "SECRET-TOKEN", brand: "VISA", domesticNetwork: nil, paymentProduct: "visa",
            maskedPan: "411111******1111", expiryMonth: "12", expiryYear: "2030", transactionReference: "800000000001",
            regularStartDate: "2026-11-20", trialStartDate: "2026-10-20", trialEndDate: "2026-11-20"
        )
        var dumped = ""
        dump(mandate, to: &dumped)
        dump(HiPayApplePaySubscriptionTokenOutcome.enrolled(mandate: mandate, amountDue: "9.99", currency: "EUR"), to: &dumped)
        XCTAssertFalse("\(mandate)".contains("SECRET-TOKEN"))
        XCTAssertFalse(dumped.contains("SECRET-TOKEN"), dumped)
        XCTAssertTrue(dumped.contains("411111******1111"))
        // The schedule is printed and dumped: the backend and the logs need it, it is no secret.
        XCTAssertTrue("\(mandate)".contains("regularStartDate: 2026-11-20"))
        XCTAssertTrue(dumped.contains("2026-10-20"))

        var terms = terms(plan: .simple)
        terms.tokenNotificationURL = "https://example.com/notify?key=SECRET-KEY"
        var dumpedTerms = ""
        dump(terms, to: &dumpedTerms)
        XCTAssertFalse("\(terms)".contains("SECRET-KEY"))
        XCTAssertFalse(dumpedTerms.contains("SECRET-KEY"), dumpedTerms)
    }

    /// Compile-level: every case is reachable from integrator code, so a missing or renamed case fails
    /// this build rather than an integrator's.
    func testOutcomesCanBeSwitchedExhaustively() {
        func describe(_ outcome: HiPayApplePaySubscriptionOutcome) -> String {
            switch outcome {
            case .accepted: return "accepted"
            case .declined: return "declined"
            case .pending(let orderId, _, _, _, _): return "pending \(orderId)"
            case .notCompleted: return "notCompleted"
            case .cancelled: return "cancelled"
            case .unknown(let raw): return raw
            }
        }
        func describe(_ outcome: HiPayApplePaySubscriptionTokenOutcome) -> String {
            switch outcome {
            case .enrolled(_, let amountDue, let currency): return "enrolled \(amountDue) \(currency)"
            case .cancelled: return "cancelled"
            case .unknown(let raw): return raw
            }
        }
        XCTAssertEqual(describe(HiPayApplePaySubscriptionOutcome.cancelled), "cancelled")
        XCTAssertEqual(describe(HiPayApplePaySubscriptionTokenOutcome.cancelled), "cancelled")
    }
}
