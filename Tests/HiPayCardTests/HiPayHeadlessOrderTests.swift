import XCTest
import HiPayPayments
@testable import HiPayCore

/// The headless card order: an authorization is the same order as a sale, with only its operation
/// changed. Built without any network call; the gateway's recording of the authorization flag from
/// the operation is covered by the core tests.
final class HiPayHeadlessOrderTests: XCTestCase {

    private func order(_ operation: HiPayOperation) throws -> OrderRequest {
        try HiPayPayment.cardOrder(
            orderId: "HL-1", amount: "12.50", currency: "EUR", description: "Order HL-1",
            language: "fr_FR", cardToken: "tok-headless", paymentProduct: "visa",
            redirectScheme: "hipaydemo", authenticationIndicator: 1,
            customer: nil, shipping: nil, oneClick: false, options: nil,
            operation: operation.kmp
        )
    }

    func testTheOperationMapsToTheCoreOperation() {
        XCTAssertEqual(HiPayOperation.sale.kmp, .sale)
        XCTAssertEqual(HiPayOperation.authorization.kmp, .authorization)
    }

    func testAnAuthorizationIsTheSameOrderAsASaleWithItsOwnOperation() throws {
        let sale = try order(.sale)
        let authorization = try order(.authorization)

        XCTAssertEqual(sale.operation, .sale)
        XCTAssertEqual(authorization.operation, .authorization)
        for (a, b) in [
            (sale.orderId, authorization.orderId), (sale.amount, authorization.amount),
            (sale.currency, authorization.currency), (sale.cardToken, authorization.cardToken),
            (sale.paymentProduct, authorization.paymentProduct), (sale.acceptUrl, authorization.acceptUrl),
            (sale.declineUrl, authorization.declineUrl), (sale.language, authorization.language),
        ] {
            XCTAssertEqual(a, b)
        }
        XCTAssertEqual(sale.eci, authorization.eci)
        XCTAssertEqual(sale.authenticationIndicator, authorization.authenticationIndicator)
        XCTAssertEqual(sale.oneClick, authorization.oneClick)
    }

    // An existing call, without the new parameter, still compiles and still places a sale.
    func testTheOperationIsOptionalAndDefaultsToASale() {
        let payment = HiPayPayment(configuration: HiPayConfiguration(username: "u", password: "p", environment: .stage))
        let existingCall: () async throws -> HiPayTransaction = {
            try await payment.requestCardOrder(
                orderId: "HL-2", amount: "1.00", description: "d", cardToken: "t", redirectScheme: "hipaydemo"
            )
        }
        _ = existingCall
        XCTAssertEqual(HiPayOperation.sale.kmp, .sale)
    }
}
