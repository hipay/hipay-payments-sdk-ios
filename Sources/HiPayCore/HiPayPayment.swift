import Foundation
import HiPayPayments

/// Headless payment facade: order creation and transaction fetch.
///
/// The optional `signature` switches authentication to the HS scheme — it is
/// computed by YOUR BACKEND (SHA-1 of orderId+amount+currency+passphrase),
/// never by this SDK.
public final class HiPayPayment {

    private let gateway: GatewayClient

    /// - Parameter recovery: records every order submitted here, keyed on its order id, so an
    ///   interrupted payment can be found again. The store holds no card token: nothing re-submits.
    public init(configuration: HiPayConfiguration, recovery: PendingPaymentStore? = nil) {
        if let recovery {
            gateway = GatewayClient(config: configuration.kmpConfig, recovery: recovery)
        } else {
            gateway = GatewayClient(config: configuration.kmpConfig)
        }
    }

    /// Creates a card order. The five redirect URLs follow the HiPay deep-link
    /// convention, derived from your app's `redirectScheme`
    /// (`{scheme}://hipay-payments/gateway/orders/{orderId}/{status}`).
    ///
    /// - Parameter authenticationIndicator: 0 bypass 3DS, 1 if available, 2 mandatory.
    /// - Parameter oneClick: `true` for a saved-card payment reusing a stored
    ///   multi-use token (adds `one_click=1`; ECI stays 7 — a one-click payment
    ///   is customer-initiated e-commerce, not recurring). When the gateway
    ///   rejects the stored token as unusable, the error surfaces as
    ///   `HiPayError.cardNoLongerValid`.
    /// - Parameter options: optional gateway parameters for this order — see ``HiPayOrderOptions``.
    /// - Parameter operation: `.sale` (default) or `.authorization`, which your backend then captures
    ///   or cancels. A lost response or a gateway `5xx` throws: reconcile by `orderId`.
    public func requestCardOrder(
        orderId: String,
        amount: String,
        currency: String = "EUR",
        description: String,
        language: String = "en_GB",
        cardToken: String,
        paymentProduct: String = "visa",
        redirectScheme: String,
        authenticationIndicator: Int = 0,
        signature: String? = nil,
        customer: HiPayCustomerInfo? = nil,
        shipping: HiPayCustomerInfo? = nil,
        oneClick: Bool = false,
        options: HiPayOrderOptions? = nil,
        operation: HiPayOperation = .sale
    ) async throws -> HiPayTransaction {
        try await requestCardOrder(
            orderId: orderId,
            amount: amount,
            currency: currency,
            description: description,
            language: language,
            cardToken: cardToken,
            paymentProduct: paymentProduct,
            redirectScheme: redirectScheme,
            authenticationIndicator: authenticationIndicator,
            signature: signature,
            customer: customer,
            shipping: shipping,
            oneClick: oneClick,
            options: options,
            operation: operation.kmp
        )
    }

    /// The same order with its `operation`: the card controller's `authorize(...)` places an
    /// `Authorization` through it.
    package func requestCardOrder(
        orderId: String,
        amount: String,
        currency: String,
        description: String,
        language: String,
        cardToken: String,
        paymentProduct: String,
        redirectScheme: String,
        authenticationIndicator: Int,
        signature: String?,
        customer: HiPayCustomerInfo?,
        shipping: HiPayCustomerInfo?,
        oneClick: Bool,
        options: HiPayOrderOptions?,
        operation: HiPayPayments.Operation
    ) async throws -> HiPayTransaction {
        let order = try Self.cardOrder(
            orderId: orderId, amount: amount, currency: currency, description: description,
            language: language, cardToken: cardToken, paymentProduct: paymentProduct,
            redirectScheme: redirectScheme, authenticationIndicator: authenticationIndicator,
            customer: customer, shipping: shipping, oneClick: oneClick, options: options,
            operation: operation
        )
        do {
            return HiPayTransaction(try await gateway.requestNewOrder(order: order, signature: signature))
        } catch {
            // One-click: recognize the definitive invalid-token verdict via the KMP
            // classifier — single-sourced logic, kept out of the facade.
            if oneClick,
               let kotlin = (error as NSError).userInfo["KotlinException"] as? HiPayException,
               let invalid = SavedCardPaymentKt.cardNoLongerValidOrNull(error: kotlin) {
                throw HiPayError.from(kotlin: invalid)
            }
            throw HiPayError.from(error)
        }
    }

    /// The order `requestCardOrder` sends, built without any network call.
    package static func cardOrder(
        orderId: String,
        amount: String,
        currency: String,
        description: String,
        language: String,
        cardToken: String,
        paymentProduct: String,
        redirectScheme: String,
        authenticationIndicator: Int,
        customer: HiPayCustomerInfo?,
        shipping: HiPayCustomerInfo?,
        oneClick: Bool,
        options: HiPayOrderOptions?,
        operation: HiPayPayments.Operation
    ) throws -> OrderRequest {
        // Built from the shared Kotlin contract, never from a Swift copy of the host: the parser on
        // the return side reads the same constant, and a divergence would mean the browser comes back
        // to a URL nothing handles — the payment would never resume, silently.
        let base = CallbackHostKt.hipayCallbackBase(scheme: redirectScheme, orderId: orderId)
        let order = OrderRequest(
            orderId: orderId,
            paymentProduct: paymentProduct,
            amount: amount,
            description: description,
            acceptUrl: "\(base)/accept",
            declineUrl: "\(base)/decline",
            pendingUrl: "\(base)/pending",
            exceptionUrl: "\(base)/exception",
            cancelUrl: "\(base)/cancel",
            operation: operation,
            currency: currency,
            language: language,
            customerId: nil,
            ipAddress: nil,
            customer: customer?.kmp(),
            shippingAddress: shipping?.kmp(),
            customData: [:],
            cardToken: cardToken,
            eci: 7,
            authenticationIndicator: Int32(authenticationIndicator),
            oneClick: oneClick
        )
        if let options { _ = order.withOptions(options: try options.kmp) }
        return order
    }

    /// Fetches the current transaction state — the ONLY trusted way to read
    /// the outcome after a redirect.
    public func getTransaction(reference: String, signature: String? = nil) async throws -> HiPayTransaction {
        do {
            return HiPayTransaction(try await gateway.getTransaction(reference: reference, signature: signature))
        } catch {
            throw HiPayError.from(error)
        }
    }
}
