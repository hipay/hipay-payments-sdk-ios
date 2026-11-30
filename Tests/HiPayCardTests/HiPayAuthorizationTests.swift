import Foundation
import HiPayPayments
@testable import HiPayApplePay
@testable import HiPayCard
@testable import HiPayCore
import XCTest

/// The Swift authorization surface, offline: the vault and the order go through the controller's
/// seams, the recovery store is the real Keychain one. Covers the order it places, a lost or failed
/// response, the in-flight refusal, the list and acknowledge, the redaction, and the Apple Pay entry's
/// checks before any call.
@MainActor
final class HiPayAuthorizationTests: XCTestCase {

    private let configuration = HiPayConfiguration(
        username: "swift-authorization-test-user",
        password: "pw",
        environment: .stage
    )
    private let tokenValue = String(repeating: "a", count: 64)
    private var attempts: [CardOrderAttempt] = []

    override func setUp() async throws {
        try await clearAll()
    }

    override func tearDown() async throws {
        HiPayApplePayPayment.authorizationRunner = nil
        try await clearAll()
    }

    private func clearAll() async throws {
        let recovery = hiPayPaymentRecovery(configuration: configuration)
        for payment in try await recovery.unresolvedPayments() {
            _ = try await recovery.acknowledge(orderId: payment.orderId)
        }
        _ = createSecureCardStore(configuration: configuration).clearAll()
    }

    private func kmpToken(multiUse: Bool) -> CardToken {
        CardToken(
            token: tokenValue, requestId: nil, cardId: nil, multiUse: KotlinInt(int: multiUse ? 1 : 0),
            brand: "VISA", pan: "411111xxxxxx1111", cardHolder: "JANE DOE", cardExpiryMonth: "12",
            cardExpiryYear: "2031", issuer: nil, country: nil, domesticNetwork: nil, cardType: nil,
            cardCategory: nil, forbiddenIssuerCountry: nil
        )
    }

    private func transaction(
        _ state: String, status: String?, reference: String? = "800000000001", forwardUrl: String? = nil
    ) -> HiPayTransaction {
        HiPayTransaction(kmpTransaction(state, status: status, reference: reference, forwardUrl: forwardUrl))
    }

    private func kmpTransaction(
        _ state: String, status: String?, reference: String? = "800000000001", forwardUrl: String? = nil
    ) -> Transaction {
        Transaction(
            stateRaw: state, status: status, transactionReference: reference, forwardUrl: forwardUrl, reason: nil,
            message: nil, paymentProduct: nil, authorizedAmount: nil, capturedAmount: nil, eci: nil, test: nil,
            dateCreated: nil, dateUpdated: nil, threeDSecure: nil, order: nil, paymentMethod: nil
        )
    }

    private func controller(
        answer: @escaping () throws -> HiPayTransaction = { throw HiPayError.network }
    ) -> HiPayCardEntryController {
        let controller = HiPayCardEntryController(configuration: configuration)
        controller.tokenResolver = { [unowned self] multiUse in HiPayCardToken(self.kmpToken(multiUse: multiUse)) }
        controller.orderResolver = { [unowned self] attempt in
            self.attempts.append(attempt)
            return try answer()
        }
        return controller
    }

    private func authorize(_ controller: HiPayCardEntryController, orderId: String = "SW-AUTH-1", saveCard: Bool = false) async throws -> HiPayCardAuthorization {
        try await controller.authorize(
            orderId: orderId, amount: "1.00", description: "d", redirectScheme: "hipaydemo",
            signature: "sig", saveCard: saveCard
        )
    }

    func testAuthorizePlacesAnAuthorizationAndReturnsTheTokenReferenceAndTransaction() async throws {
        let authorized = transaction("completed", status: "116")
        let controller = controller { authorized }

        let result = try await authorize(controller)

        let attempt = try XCTUnwrap(attempts.first)
        XCTAssertEqual(attempt.operation, .authorization)
        XCTAssertEqual(attempt.cardToken, tokenValue)
        XCTAssertEqual(attempt.signature, "sig")
        XCTAssertFalse(attempt.oneClick)
        XCTAssertEqual(result.token, tokenValue)
        XCTAssertEqual(result.transactionReference, "800000000001")
        XCTAssertEqual(result.transaction.state, .completed)
        XCTAssertEqual(result.transaction.status, "116")
        XCTAssertFalse(controller.isProcessing)
        let listed = try XCTUnwrap(controller.authorizations.first)
        XCTAssertEqual(listed.orderId, "SW-AUTH-1")
        XCTAssertTrue(listed.isOpen)
    }

    func testPayStillPlacesASale() async throws {
        let controller = controller { self.transaction("completed", status: "118") }

        _ = try await controller.pay(orderId: "SW-SALE-1", amount: "1.00", description: "d", redirectScheme: "hipaydemo")

        XCTAssertEqual(attempts.first?.operation, .sale)
        XCTAssertTrue(controller.authorizations.isEmpty)
    }

    func testSaveCardTokenizesMultiUse() async throws {
        let controller = controller { self.transaction("completed", status: "116") }
        var requested: [Bool] = []
        controller.tokenResolver = { [unowned self] multiUse in
            requested.append(multiUse)
            return HiPayCardToken(self.kmpToken(multiUse: multiUse))
        }

        _ = try await authorize(controller, orderId: "SW-AUTH-S1")
        _ = try await authorize(controller, orderId: "SW-AUTH-S2", saveCard: true)

        XCTAssertEqual(requested, [false, true])
        XCTAssertEqual(attempts.map(\.oneClick), [false, true])
    }

    /// A lost response or a 5xx: no error, pending, no reference, and the order is still listed.
    func testALostOrFailedOrderResponseIsPendingAndFollowed() async throws {
        for failure in [HiPayError.network, HiPayError.server(httpStatus: 503)] {
            let controller = controller { throw failure }

            let result = try await authorize(controller)

            XCTAssertEqual(result.transaction.state, .pending)
            XCTAssertNil(result.transactionReference)
            XCTAssertEqual(controller.authorizations.first?.orderId, "SW-AUTH-1")
        }
    }

    /// A sale keeps its own rule: a 5xx is an answer, thrown.
    func testAServerErrorOnASaleStillThrows() async {
        let controller = controller { throw HiPayError.server(httpStatus: 503) }
        do {
            _ = try await controller.pay(orderId: "SW-SALE-2", amount: "1.00", description: "d", redirectScheme: "hipaydemo")
            XCTFail("expected the server error")
        } catch HiPayError.server {
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func testARefusedTokenizationIsThrownAndNotFollowed() async {
        let controller = controller()
        controller.tokenResolver = { _ in throw HiPayError.client(httpStatus: 400) }
        do {
            _ = try await authorize(controller)
            XCTFail("expected the refusal")
        } catch HiPayError.client {
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertTrue(controller.authorizations.isEmpty, "no order was sent")
    }

    /// The order may exist once sent: a failure after that still follows it.
    func testAnAuthorizeThatFailsAfterTheOrderWasSentStillFollowsIt() async {
        let controller = controller { throw HiPayError.unknown(message: "connection torn down mid-flight") }
        do {
            _ = try await authorize(controller)
            XCTFail("expected the failure")
        } catch {
        }
        XCTAssertEqual(controller.authorizations.first?.orderId, "SW-AUTH-1")
        XCTAssertTrue(controller.authorizations.first?.isOpen ?? false)
        XCTAssertFalse(controller.isProcessing)
    }

    /// The polling updates the list: an entry acknowledged elsewhere leaves it at the first read (5 s).
    func testPollingUpdatesTheList() async throws {
        let store = createPendingPaymentStore(configuration: configuration)
        let controller = controller {
            // What the gateway client records before it sends.
            _ = store.record(orderId: "SW-AUTH-1", amount: "1.00", currency: "EUR", authorization: true)
            return self.transaction("completed", status: "116")
        }
        _ = try await authorize(controller)
        XCTAssertEqual(controller.authorizations.first?.orderId, "SW-AUTH-1")
        _ = store.acknowledge(orderId: "SW-AUTH-1")

        let polling = Task { await controller.pollAuthorizations() }
        defer { polling.cancel() }
        let deadline = Date().addingTimeInterval(10)
        while !controller.authorizations.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertTrue(controller.authorizations.isEmpty, "acknowledged elsewhere: gone after the first read")
    }

    private func savedCardController() async -> (HiPayCardEntryController, HiPaySavedCard?) {
        let card = SavedCard(
            token: String(repeating: "t", count: 64), maskedPan: "411111xxxxxx1111", network: "VISA",
            holder: "JANE DOE", expiryMonth: "12", expiryYear: "2031"
        )
        XCTAssertTrue(createSecureCardStore(configuration: configuration).save(card: card, consentGiven: true))
        let controller = HiPayCardEntryController(configuration: configuration, oneClickEnabled: true).withOfflineCeiling()
        await controller.refreshSavedCards()
        return (controller, controller.selectedSavedCard)
    }

    /// saveCard: the card is saved only once the authorization is accepted, and its token is returned.
    func testSaveCardSavesOnlyAnAcceptedAuthorizationAndReturnsTheSavedToken() async throws {
        let declined = controller { self.transaction("declined", status: "113") }
        fill(declined)
        _ = try await authorize(declined, orderId: "SW-SAVE-1", saveCard: true)
        XCTAssertTrue(createSecureCardStore(configuration: configuration).list().isEmpty, "a refused authorization saves nothing")

        let accepted = controller { self.transaction("completed", status: "116") }
        fill(accepted)
        let result = try await authorize(accepted, orderId: "SW-SAVE-2", saveCard: true)

        XCTAssertEqual(accepted.lastSaveOutcome, .saved)
        let saved = try XCTUnwrap(createSecureCardStore(configuration: configuration).list().first)
        XCTAssertEqual(saved.token, result.token)
    }

    /// A selected saved card: no tokenization, its stored token, and saveCard ignored.
    func testASelectedCardIsAuthorizedWithItsTokenAndSaveCardIgnored() async throws {
        let (controller, card) = await savedCardController()
        XCTAssertNotNil(card)
        var tokenized = false
        controller.tokenResolver = { [unowned self] multiUse in
            tokenized = true
            return HiPayCardToken(self.kmpToken(multiUse: multiUse))
        }
        controller.orderResolver = { [unowned self] attempt in
            self.attempts.append(attempt)
            return self.transaction("completed", status: "116")
        }

        let result = try await authorize(controller, orderId: "SW-OC-1", saveCard: true)

        XCTAssertFalse(tokenized)
        XCTAssertEqual(attempts.first?.oneClick, true)
        XCTAssertEqual(result.token, String(repeating: "t", count: 64))
        XCTAssertEqual(createSecureCardStore(configuration: configuration).list().count, 1, "nothing new saved")
        XCTAssertNil(controller.lastSaveOutcome)
    }

    func testASecondAuthorizeWhileAPaymentIsInFlightIsRefusedWithoutAnOrder() async throws {
        let controller = controller()
        var second: Error?
        controller.orderResolver = { [unowned self] attempt in
            self.attempts.append(attempt)
            do {
                _ = try await self.authorize(controller, orderId: "SW-AUTH-2ND")
            } catch {
                second = error
            }
            return self.transaction("completed", status: "118")
        }

        _ = try await controller.pay(orderId: "SW-SALE-3", amount: "1.00", description: "d", redirectScheme: "hipaydemo")

        XCTAssertEqual(attempts.count, 1)
        guard case HiPayError.validation? = second as? HiPayError else {
            return XCTFail("expected a validation error, got \(String(describing: second))")
        }
    }

    func testAcknowledgeRemovesTheEntryFromTheStoreAndTheList() async throws {
        let controller = controller { self.transaction("completed", status: "116") }
        _ = try await authorize(controller)
        // The order seam bypasses the gateway client, so record the entry the order would have left.
        _ = createPendingPaymentStore(configuration: configuration)
            .record(orderId: "SW-AUTH-1", amount: "1.00", currency: "EUR", authorization: true)

        let removed = try await controller.acknowledgeAuthorization(orderId: "SW-AUTH-1")

        XCTAssertTrue(removed)
        XCTAssertTrue(controller.authorizations.isEmpty)
        let left = try await hiPayPaymentRecovery(configuration: configuration).unresolvedPayments()
        XCTAssertTrue(left.isEmpty)
        let again = try await controller.acknowledgeAuthorization(orderId: "SW-AUTH-1")
        XCTAssertFalse(again)
    }

    func testRefreshOfAnOrderThisControllerDidNotAuthorizeIsNil() async throws {
        let refreshed = try await controller().refreshAuthorization(orderId: "UNKNOWN")
        XCTAssertNil(refreshed)
    }

    /// The order seam recorded nothing, so the store cannot answer for it: the read is refused
    /// rather than dropping the order from the list.
    func testAnUnrecordedAuthorizationIsKeptWhenItsRefreshFails() async throws {
        let controller = controller { self.transaction("completed", status: "116") }
        _ = try await authorize(controller)
        do {
            _ = try await controller.refreshAuthorization(orderId: "SW-AUTH-1")
            XCTFail("expected the read to be refused")
        } catch {
        }
        XCTAssertEqual(controller.authorizations.first?.orderId, "SW-AUTH-1")
    }

    func testPollingEndsWithTheCallingTask() async throws {
        let controller = controller()
        let polling = Task { await controller.pollAuthorizations() }
        try await Task.sleep(nanoseconds: 100_000_000)
        polling.cancel()
        await polling.value
    }

    func testTheTokenIsRedactedFromDescriptionAndMirror() {
        let authorization = HiPayCardAuthorization(
            token: tokenValue, transactionReference: "800000000001",
            transaction: transaction("completed", status: "116")
        )

        XCTAssertFalse(String(describing: authorization).contains(tokenValue))
        XCTAssertFalse(String(reflecting: authorization).contains(tokenValue))
        var dumped = ""
        dump(authorization, to: &dumped)
        XCTAssertFalse(dumped.contains(tokenValue))
        XCTAssertTrue(dumped.contains("<redacted>"))
    }

    func testAPendingAuthorizationMapsEveryField() {
        let kmp = HiPayPendingPayment(
            orderId: "SW-1", lastState: .forwarding, amount: "1.00", currency: "EUR",
            createdAt: 1_000, referenceKnown: false
        )
        let entry = HiPayPendingAuthorization(kmp)

        XCTAssertEqual(entry.orderId, "SW-1")
        XCTAssertEqual(entry.state, .forwarding)
        XCTAssertTrue(entry.isOpen)
        XCTAssertNil(entry.status)
        XCTAssertEqual(entry.createdAt, Date(timeIntervalSince1970: 1))
        XCTAssertFalse(entry.referenceKnown)
    }

    /// Every outcome of an Apple Pay authorization, switched over exhaustively.
    func testTheApplePayAuthorizationOutcomeIsExhaustive() {
        func describe(_ outcome: HiPayApplePayOutcome) -> String {
            switch outcome {
            case .completed: return "completed"
            case .declined: return "declined"
            case .pending: return "pending"
            case .notCompleted: return "notCompleted"
            case .cancelled: return "cancelled"
            case .unknown: return "unknown"
            }
        }
        XCTAssertEqual(describe(.cancelled), "cancelled")
    }

    /// The order's options are checked by the shared validation before any call: an authorization
    /// cannot be turned into a sale through a custom field.
    func testTheApplePayAuthorizationRefusesAnOperationOverrideBeforeAnyCall() async {
        let order = HiPayApplePayOrder(
            orderId: "AP-1", amount: "9.99", currency: "EUR", countryCode: "FR", description: "d",
            redirectScheme: "hipaydemo", options: HiPayOrderOptions(custom: ["operation": "Sale"])
        )
        do {
            _ = try await HiPayApplePayPayment.authorize(
                configuration: configuration,
                applePay: HiPayApplePayConfiguration(
                    merchantIdentifier: "merchant.com.example", privateKeyPassword: "p12", merchantDisplayName: "Example"
                ),
                order: order
            )
            XCTFail("expected a validation error")
        } catch HiPayError.validation(let reason) {
            XCTAssertTrue(reason.contains("operation"), reason)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    private func fill(_ controller: HiPayCardEntryController) {
        controller.holder = "JANE DOE"
        controller.cardNumber = "4111 1111 1111 1111"
        controller.expiry = "12/31"
        controller.cvc = "123"
    }

    /// A refusal proves no order exists: thrown, not followed, and its store entry removed.
    func testARefusedAuthorizationIsNeitherFollowedNorKept() async throws {
        for refusal in [HiPayError.api(code: 1000, message: "refused"), HiPayError.cardNoLongerValid] {
            let store = createPendingPaymentStore(configuration: configuration)
            let controller = controller {
                // What the gateway client records before it sends.
                _ = store.record(orderId: "SW-AUTH-1", amount: "1.00", currency: "EUR", authorization: true)
                throw refusal
            }
            do {
                _ = try await authorize(controller)
                XCTFail("expected the refusal")
            } catch {
            }
            XCTAssertTrue(controller.authorizations.isEmpty)
            XCTAssertFalse(controller.isProcessing, "released after a failed authorize")
            let left = try await hiPayPaymentRecovery(configuration: configuration).unresolvedPayments()
            XCTAssertTrue(left.isEmpty, "\(refusal)")
        }
    }

    /// A retry with the same order id after a lost answer: the gateway refuses it as already paid, the
    /// error is thrown and the first authorization stays recorded and followed.
    func testAReusedOrderIdKeepsFollowingTheFirstAuthorization() async throws {
        let store = createPendingPaymentStore(configuration: configuration)
        var answer: Error = HiPayError.network
        let controller = controller {
            // What the gateway client records before it sends.
            _ = store.record(orderId: "SW-AUTH-1", amount: "1.00", currency: "EUR", authorization: true)
            throw answer
        }
        _ = try await authorize(controller)
        _ = store.complete(orderId: "SW-AUTH-1", reference: "800000000001", state: .completed, status: "116")
        answer = HiPayError.api(code: 3010004, message: "This order has already been paid")

        do {
            _ = try await authorize(controller)
            XCTFail("expected the refusal")
        } catch HiPayError.api(let code, _) {
            XCTAssertEqual(code, 3010004)
        }

        XCTAssertEqual(controller.authorizations.map(\.orderId), ["SW-AUTH-1"])
        let kept = try await hiPayPaymentRecovery(configuration: configuration).unresolvedPayments()
        XCTAssertEqual(kept.map(\.orderId), ["SW-AUTH-1"])
        XCTAssertEqual(kept.first?.status, "116")
        XCTAssertEqual(kept.first?.referenceKnown, true)
        XCTAssertFalse(controller.isProcessing)
    }

    /// A refused option is checked before the order counts as sent: nothing is sent nor followed.
    func testAnInvalidOptionThrowsValidationAndNothingIsFollowed() async {
        let controller = controller { self.transaction("completed", status: "116") }
        do {
            _ = try await controller.authorize(
                orderId: "SW-AUTH-OPT", amount: "1.00", description: "d", redirectScheme: "hipaydemo",
                options: HiPayOrderOptions(custom: ["operation": "Sale"])
            )
            XCTFail("expected a validation error")
        } catch HiPayError.validation {
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertTrue(attempts.isEmpty)
        XCTAssertTrue(controller.authorizations.isEmpty)
    }

    func testTheListIsNewestFirst() async throws {
        let controller = controller { self.transaction("completed", status: "116") }
        _ = try await authorize(controller, orderId: "SW-AUTH-OLD")
        _ = try await authorize(controller, orderId: "SW-AUTH-NEW")

        XCTAssertEqual(controller.authorizations.map(\.orderId), ["SW-AUTH-NEW", "SW-AUTH-OLD"])
    }

    /// A challenge resolves for authorize() exactly as for pay(), on the same simulated answers.
    func testThreeDSOutcomesMatchPay() async throws {
        let accept = URL(string: "hipaydemo://hipay-payments/gateway/orders/SW-3DS/accept")!
        let cases: [(URL?, HiPayTransaction?, HiPayTransactionState)] = [
            (accept, transaction("completed", status: "116"), .completed),
            (nil, transaction("forwarding", status: nil), .forwarding),
            (accept, transaction("declined", status: "113"), .declined),
            (accept, nil, .pending),
        ]
        for (callback, read, expected) in cases {
            func challenged() -> HiPayCardEntryController {
                let controller = controller {
                    self.transaction("forwarding", status: "140", forwardUrl: "https://3ds.example")
                }
                controller.challengeResolver = { _ in callback }
                controller.transactionResolver = { _, _ in
                    guard let read else { throw HiPayError.network }
                    return read
                }
                return controller
            }
            let paid = try await challenged().pay(orderId: "SW-SALE-3DS", amount: "1.00", description: "d", redirectScheme: "hipaydemo")
            let authorized = try await authorize(challenged(), orderId: "SW-3DS")
            XCTAssertEqual(paid.state, expected)
            XCTAssertEqual(authorized.transaction.state, paid.state)
            XCTAssertEqual(authorized.transaction.status, paid.status)
        }
    }

    /// The Apple Pay authorization hands the converted order to the shared flow and returns its outcome.
    func testTheApplePayAuthorizationReturnsTheFlowOutcome() async throws {
        let applePay = HiPayApplePayConfiguration(
            merchantIdentifier: "merchant.com.example", privateKeyPassword: "p12", merchantDisplayName: "Example"
        )
        let order = HiPayApplePayOrder(
            orderId: "AP-1", amount: "9.99", currency: "EUR", countryCode: "FR", description: "d", redirectScheme: "hipaydemo"
        )
        let outcomes: [(HiPayApplePayOutcome, String)] = [
            (.completed(HiPayTransaction(kmpTransaction("completed", status: "116"))), "completed"),
            (.pending(HiPayTransaction(kmpTransaction("pending", status: nil, reference: nil))), "pending"),
            (.cancelled, "cancelled"),
        ]
        for (flowOutcome, expected) in outcomes {
            var operationOrder: String?
            HiPayApplePayPayment.authorizationRunner = { kmpOrder in
                operationOrder = kmpOrder.orderId
                return flowOutcome
            }
            let outcome = try await HiPayApplePayPayment.authorize(configuration: configuration, applePay: applePay, order: order)
            XCTAssertEqual(operationOrder, "AP-1")
            switch outcome {
            case .completed(let tx):
                XCTAssertEqual(expected, "completed")
                XCTAssertEqual(tx.status, "116")
            case .pending(let tx):
                XCTAssertEqual(expected, "pending")
                XCTAssertNil(tx.transactionReference)
            case .cancelled: XCTAssertEqual(expected, "cancelled")
            default: XCTFail("unexpected outcome for \(expected)")
            }
        }
    }

    /// The CVV is used by the tokenization; a failed one leaves authorize() where it leaves pay():
    /// every entered field cleared on the way out, the controller free, nothing sent.
    // Apple Pay orders are followed on the account that placed them.
    func testTheRecoveryConfigurationIsTheDedicatedApplePayAccount() {
        let applePay = HiPayApplePayConfiguration(
            merchantIdentifier: "merchant.test", privateKeyPassword: "p12", merchantDisplayName: "Shop",
            applePayUsername: "apple-pay-user"
        )
        let account = applePay.recoveryConfiguration(for: configuration)
        XCTAssertEqual(account.username, "apple-pay-user")
        XCTAssertEqual(account.password, configuration.password)
        XCTAssertEqual(account.environment, configuration.environment)
    }

    func testTheRecoveryConfigurationIsTheCardAccountWithoutAnApplePayUsername() {
        for username in [nil, "", "  "] as [String?] {
            let applePay = HiPayApplePayConfiguration(
                merchantIdentifier: "merchant.test", privateKeyPassword: "p12", merchantDisplayName: "Shop",
                applePayUsername: username
            )
            let account = applePay.recoveryConfiguration(for: configuration)
            XCTAssertEqual(account.username, configuration.username)
            XCTAssertEqual(account.password, configuration.password)
        }
    }

    func testAFailedTokenizationLeavesTheSameStateAsPay() async {
        for useAuthorize in [false, true] {
            let controller = controller()
            fill(controller)
            var cvcAtTokenization: String?
            controller.tokenResolver = { [unowned controller] _ in
                cvcAtTokenization = controller.cvc
                throw HiPayError.network
            }
            do {
                if useAuthorize {
                    _ = try await authorize(controller)
                } else {
                    _ = try await controller.pay(orderId: "SW-SALE-TOK", amount: "1.00", description: "d", redirectScheme: "hipaydemo")
                }
                XCTFail("expected the tokenization failure")
            } catch {
            }
            XCTAssertEqual(cvcAtTokenization, "123")
            XCTAssertEqual(controller.cvc, "")
            XCTAssertFalse(controller.isProcessing)
            XCTAssertTrue(attempts.isEmpty)
            XCTAssertTrue(controller.authorizations.isEmpty)
        }
    }
}
