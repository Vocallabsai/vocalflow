import XCTest
@testable import VocalFlow

/// AgentPanda Business billing on the app's side (Billing.swift): reading the server's answers,
/// checking invoice details before paying, and the rupee formatting the page shows.
final class BillingTests: XCTestCase {

    // MARK: - Decoding

    func testStatusDecodesTheServersShape() throws {
        let json = """
        {"plan":"business","paid_until":"2027-01-23T10:15:00Z",
         "price":{"usd_cents":1400,"fx_rate":85.42,"rate_date":"2026-12-23","base_paise":119600,"gst_paise":21500,"charge_paise":141100},
         "enterprise_price":{"usd_cents":3500,"fx_rate":85.42,"rate_date":"2026-12-23","base_paise":299000,"gst_paise":53800,"charge_paise":352800},
         "limits":{"stream_seconds":null,"polish_calls":null},"can_buy":true}
        """
        let status = try BillingService.decoder.decode(BillingStatus.self, from: Data(json.utf8))
        XCTAssertEqual(status.plan, "business")
        XCTAssertEqual(status.price?.chargePaise, 141_100)
        XCTAssertEqual(status.price?.basePaise, 119_600)
        XCTAssertEqual(status.enterprisePrice?.usdCents, 3500)
        XCTAssertNil(status.limits?.streamSeconds)
        XCTAssertTrue(status.isBuyable)
        XCTAssertEqual(status.paidUntil, BillingService.parseDate("2027-01-23T10:15:00Z"))
        XCTAssertTrue(status.isBusiness(now: BillingService.parseDate("2027-01-01T00:00:00Z")!))
        XCTAssertFalse(status.isBusiness(now: BillingService.parseDate("2027-02-01T00:00:00Z")!))
    }

    func testBasicWithoutPriceDecodes() throws {
        let json = #"{"plan":"basic","paid_until":null,"price":null,"enterprise_price":null,"limits":{"stream_seconds":43200,"polish_calls":1000}}"#
        let status = try BillingService.decoder.decode(BillingStatus.self, from: Data(json.utf8))
        XCTAssertFalse(status.isBusiness())
        XCTAssertNil(status.price)
        XCTAssertEqual(status.limits?.streamSeconds, 43_200)
        XCTAssertFalse(status.isBuyable)
    }

    func testPlanTiersAndTheirLimits() throws {
        func status(_ plan: String, until: String?, limits: String?) throws -> BillingStatus {
            let paid = until.map { "\"\($0)\"" } ?? "null"
            let json = #"{"plan":"\#(plan)","paid_until":\#(paid),"price":null,"enterprise_price":null,"limits":\#(limits ?? "null")}"#
            return try BillingService.decoder.decode(BillingStatus.self, from: Data(json.utf8))
        }
        let now = BillingService.parseDate("2027-01-01T00:00:00Z")!
        let business = try status("business", until: "2027-01-23T10:15:00Z", limits: #"{"stream_seconds":57600,"polish_calls":null}"#)
        XCTAssertEqual(business.tier(now: now), .business)
        XCTAssertEqual(business.streamLimit(now: now), 57_600)

        let enterprise = try status("enterprise", until: "2027-06-01T00:00:00Z", limits: #"{"stream_seconds":null,"polish_calls":null}"#)
        XCTAssertEqual(enterprise.tier(now: now), .enterprise)
        XCTAssertNil(enterprise.streamLimit(now: now))

        let lapsed = try status("business", until: "2026-12-01T00:00:00Z", limits: #"{"stream_seconds":43200,"polish_calls":1000}"#)
        XCTAssertEqual(lapsed.tier(now: now), .basic)
        XCTAssertEqual(lapsed.streamLimit(now: now), 43_200)

        // An older server without limits: the plan's own.
        let noLimits = try status("business", until: "2027-01-23T10:15:00Z", limits: nil)
        XCTAssertEqual(noLimits.streamLimit(now: now), 16 * 3600)
        XCTAssertEqual(PlanTier.basic.streamLimit, 12 * 3600)
        XCTAssertNil(PlanTier.enterprise.streamLimit)
        XCTAssertEqual(PlanTier.enterprise.name, "Enterprise")
    }

    func testDatesWithFractionalSecondsAndOffsets() {
        XCTAssertNotNil(BillingService.parseDate("2026-12-23T11:45:00.123456Z"))
        XCTAssertNotNil(BillingService.parseDate("2026-12-23T17:15:00+05:30"))
        XCTAssertEqual(BillingService.parseDate("2026-12-23T17:15:00+05:30"),
                       BillingService.parseDate("2026-12-23T11:45:00Z"))
        XCTAssertNil(BillingService.parseDate("23 Dec 2026"))
    }

    func testCheckoutAndPaymentDecode() throws {
        let checkout = try BillingService.decoder.decode(BillingCheckout.self, from: Data("""
        {"payment_id":"7c41c6b6-1494-4c4c-b0a6-287b84a42a63","checkout_url":"https://app.vocallabs.ai/payments/phonepe/start?o=7c41","expires_at":"2026-12-23T11:45:00Z","charge_paise":141100}
        """.utf8))
        XCTAssertEqual(checkout.checkoutUrl.host, "app.vocallabs.ai")
        XCTAssertEqual(checkout.chargePaise, 141_100)

        let payment = try BillingService.decoder.decode(BillingPayment.self, from: Data(
            #"{"state":"completed","plan":"business","paid_until":"2027-01-23T10:15:00Z","invoice_number":"INV-001"}"#.utf8))
        XCTAssertTrue(payment.isFinal)
        XCTAssertEqual(payment.invoiceNumber, "INV-001")
        let pending = try BillingService.decoder.decode(BillingPayment.self, from: Data(
            #"{"state":"pending","plan":"basic","paid_until":null,"invoice_number":null}"#.utf8))
        XCTAssertFalse(pending.isFinal)
    }

    // MARK: - Invoice details

    func testCustomerProblems() {
        var c = BillingCustomer()
        XCTAssertEqual(c.problem, "Enter your email")
        c.email = "asha@example"
        XCTAssertEqual(c.problem, "Enter your email")
        c.email = " asha@example.com "
        XCTAssertEqual(c.problem, "Choose your state")
        c.state = "XX"
        XCTAssertEqual(c.problem, "Choose your state")
        c.state = "KA"
        XCTAssertNil(c.problem)

        c.isBusiness = true
        XCTAssertEqual(c.problem, "Enter a 15-character GSTIN")
        c.gstin = "29abcde1234f1z5"
        XCTAssertEqual(c.problem, "Enter the address")
        c.street = "12 MG Road"; c.city = "Bengaluru"; c.zip = "5600"
        XCTAssertEqual(c.problem, "Enter a 6-digit PIN code")
        c.zip = "560001"
        XCTAssertNil(c.problem)
    }

    func testCustomerJSONSendsOnlyWhatsNeeded() {
        var c = BillingCustomer(email: " asha@example.com ", name: "  ", state: "KA")
        XCTAssertEqual(c.json["email"] as? String, "asha@example.com")
        XCTAssertNil(c.json["name"])
        XCTAssertNil(c.json["gstin"])
        XCTAssertNil(c.json["address"])

        c.name = "Asha Rao"
        c.isBusiness = true
        c.gstin = "29abcde1234f1z5"
        c.street = "12 MG Road"; c.city = "Bengaluru"; c.zip = "560001"
        XCTAssertEqual(c.json["name"] as? String, "Asha Rao")
        XCTAssertEqual(c.json["gstin"] as? String, "29ABCDE1234F1Z5")
        XCTAssertEqual((c.json["address"] as? [String: String])?["zip"], "560001")
    }

    func testStatesAreVeyrosCodes() {
        XCTAssertEqual(GSTStates.all.count, GSTStates.codes.count)
        XCTAssertTrue(GSTStates.codes.isSuperset(of: ["KA", "MH", "DL", "UP", "TS", "OT"]))
        XCTAssertTrue(GSTStates.all.allSatisfy { $0.code.count == 2 && $0.code == $0.code.uppercased() })
    }

    // MARK: - Formatting and errors

    func testRupeesUseIndianGrouping() {
        XCTAssertEqual(BillingFormat.rupees(141_100), "₹1,411")
        XCTAssertEqual(BillingFormat.rupees(14_110_000), "₹1,41,100")
        XCTAssertEqual(BillingFormat.rupees(0), "₹0")
        XCTAssertEqual(BillingFormat.rupees(150), "₹1.50")
        XCTAssertEqual(BillingFormat.dollars(1400), "$14")
    }

    func testPricesFollowTheMacsRegion() throws {
        let price = try BillingService.decoder.decode(BillingPrice.self, from: Data(
            #"{"usd_cents":1400,"fx_rate":85.42,"rate_date":"2026-12-23","base_paise":119600,"gst_paise":21500,"charge_paise":141100}"#.utf8))
        XCTAssertEqual(BillingFormat.planPrice(price, usdCents: 1400, india: true), "₹1,411")
        XCTAssertEqual(BillingFormat.planPrice(price, usdCents: 1400, india: false, currency: "USD"), "$14")
        // Elsewhere, the region's own currency at the day's rate, in whole units.
        let rates = ["EUR": 0.92, "GBP": 0.79, "KWD": 0.307]
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(BillingFormat.planPrice(price, usdCents: 1400, rates: rates, india: false, currency: "EUR", locale: us), "€13")
        XCTAssertEqual(BillingFormat.planPrice(price, usdCents: 3500, rates: rates, india: false, currency: "GBP", locale: us), "£28")
        XCTAssertEqual(BillingFormat.planPrice(price, usdCents: 1400, rates: rates, india: false, currency: "KWD", locale: us)
                           .replacingOccurrences(of: "\u{00A0}", with: " "), "KWD 4.30") // the formatter's no-break space
        XCTAssertEqual(BillingFormat.planPrice(price, usdCents: 1400, rates: rates, india: false, currency: "JPY", locale: us), "$14",
                       "no rate for it: dollars")
        XCTAssertEqual(BillingFormat.planPrice(price, usdCents: 1400, rates: nil, india: false, currency: "EUR", locale: us), "$14")
        XCTAssertEqual(BillingFormat.planPrice(nil, usdCents: 3500, india: true), "$35", "no rupee price yet")
        XCTAssertTrue(BillingRegion.isIndia(region: "IN", timeZone: "Europe/London"))
        XCTAssertFalse(BillingRegion.isIndia(region: "US", timeZone: "Asia/Kolkata"), "the region setting wins")
        XCTAssertTrue(BillingRegion.isIndia(region: nil, timeZone: "Asia/Kolkata"))
        XCTAssertFalse(BillingRegion.isIndia(region: nil, timeZone: "America/New_York"))
    }

    func testTheBrowsersLinkBackToTheApp() {
        let back = BillingLink.checkoutReturn(URL(string: "agentpanda://billing/return?payment=FE46B723-85FE-4573-961D-D54591D63CA0")!)
        XCTAssertTrue(back.matches)
        XCTAssertEqual(back.paymentID, "fe46b723-85fe-4573-961d-d54591d63ca0")
        let bare = BillingLink.checkoutReturn(URL(string: "agentpanda://billing/return")!)
        XCTAssertTrue(bare.matches)
        XCTAssertNil(bare.paymentID)
        XCTAssertNil(BillingLink.checkoutReturn(URL(string: "agentpanda://billing/return?payment=../etc")!).paymentID,
                     "only a real payment id")
        XCTAssertFalse(BillingLink.checkoutReturn(URL(string: "agentpanda://notes/1")!).matches)
        XCTAssertFalse(BillingLink.checkoutReturn(URL(string: "https://billing.example.com/return")!).matches)
    }

    func testErrorsSayFewPlainWords() {
        XCTAssertEqual(BillingError(status: 400, code: "bad_customer_details", message: "x").userMessage,
                       "Check your email, state and GSTIN.")
        XCTAssertEqual(BillingError(status: 503, code: "pricing_unavailable", message: "x").userMessage,
                       "Payments aren't available right now. Try again later.")
        XCTAssertEqual(BillingError(status: 404, code: nil, message: "x").userMessage, "Payments aren't available yet.")
        XCTAssertEqual(BillingError(status: 502, code: "gateway_error", message: "x").userMessage,
                       "Something went wrong. Try again.")
        XCTAssertEqual(BillingError(status: 404, code: "invoice_not_ready", message: "x").userMessage,
                       "The invoice isn't ready yet. Try again soon.")
        XCTAssertEqual(BillingError(status: 502, code: "invoice_unavailable", message: "x").userMessage,
                       "Couldn't get the invoice. Try again.")
    }

    func testEnterpriseIsBoughtLikeBusiness() throws {
        let json = """
        {"plan":"basic","paid_until":null,
         "price":{"usd_cents":1400,"fx_rate":92.8,"rate_date":"2026-12-23","base_paise":129900,"gst_paise":23400,"charge_paise":153300},
         "enterprise_price":{"usd_cents":3500,"fx_rate":92.8,"rate_date":"2026-12-23","base_paise":324800,"gst_paise":58500,"charge_paise":383300},
         "limits":null,"can_buy":true}
        """
        let status = try BillingService.decoder.decode(BillingStatus.self, from: Data(json.utf8))
        XCTAssertEqual(status.price(for: .business)?.chargePaise, 153_300)
        XCTAssertEqual(status.price(for: .enterprise)?.chargePaise, 383_300)
        XCTAssertNil(status.price(for: .basic))
        XCTAssertTrue(status.isBuyable(.enterprise))
        XCTAssertFalse(status.isBuyable(.basic))

        // The checkout says which plan; Business when nothing else is asked for.
        let customer = BillingCustomer(email: "a@b.co", state: "KA")
        for (plan, sent) in [(PlanTier.enterprise, "enterprise"), (.business, "business")] {
            let body = try JSONSerialization.jsonObject(with: BillingService.checkoutBody(customer, plan: plan)) as? [String: Any]
            XCTAssertEqual(body?["plan"] as? String, sent)
            XCTAssertEqual(body?["email"] as? String, "a@b.co")
        }

        // A past payment says what it was for; an older server's says nothing (Business).
        let receipts = try BillingService.decoder.decode([BillingReceipt].self, from: Data("""
        [{"payment_id":"p1","plan":"enterprise","charge_paise":383300,"paid_at":null,"credited":true,"invoice_number":null},
         {"payment_id":"p2","charge_paise":153300,"paid_at":null,"credited":true,"invoice_number":null}]
        """.utf8))
        XCTAssertEqual(receipts.map(\.tier), [.enterprise, .business])
    }

    func testInvoiceFilesAreNamedAfterTheirNumber() {
        XCTAssertEqual(InvoiceFile.name(invoiceNumber: "INV/2026-27/0001", paymentID: "7c41c6b6-1494"),
                       "AgentPanda invoice INV-2026-27-0001.pdf")
        XCTAssertEqual(InvoiceFile.name(invoiceNumber: nil, paymentID: "7c41c6b6-1494-4c4c-b0a6-287b84a42a63"),
                       "AgentPanda invoice 7c41c6b6.pdf")
        XCTAssertEqual(InvoiceFile.name(invoiceNumber: "../../x", paymentID: "7c41c6b6-1494"),
                       "AgentPanda invoice x.pdf", "no path in the name")
    }

    // MARK: - Requests

    func testServiceSendsTheTokenAndReadsErrors() async throws {
        let session = StubBillingServer.session()
        let backend = PandaBackend(baseURL: URL(string: "https://api.test")!)
        backend.configure(token: { "token-123" })
        let service = BillingService(backend: backend, session: session)

        StubBillingServer.reply = (200, #"{"plan":"basic","paid_until":null,"price":null,"enterprise_price":null,"limits":null}"#)
        let status = try await service.status()
        XCTAssertEqual(status.plan, "basic")
        XCTAssertEqual(StubBillingServer.lastRequest?.url?.path, "/panda/billing")
        XCTAssertEqual(StubBillingServer.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer token-123")

        StubBillingServer.reply = (400, #"{"error_code":"bad_customer_details","error":"customer_state is required"}"#)
        do {
            _ = try await service.checkout(BillingCustomer(email: "a@b.co", state: "KA"))
            XCTFail("expected an error")
        } catch let error as BillingError {
            XCTAssertEqual(error.status, 400)
            XCTAssertEqual(error.code, "bad_customer_details")
        }
        XCTAssertEqual(StubBillingServer.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(StubBillingServer.lastRequest?.url?.path, "/panda/billing/checkout")
    }

    func testPastPaymentsAreRead() async throws {
        let backend = PandaBackend(baseURL: URL(string: "https://api.test")!)
        backend.configure(token: { "token-123" })
        let service = BillingService(backend: backend, session: StubBillingServer.session())

        StubBillingServer.reply = (200, """
        {"payments":[
          {"payment_id":"7c41c6b6-1494-4c4c-b0a6-287b84a42a63","charge_paise":141100,"paid_at":"2026-12-23T11:33:12Z","credited":true,"invoice_number":"INV-1"},
          {"payment_id":"fe46b723-85fe-4573-961d-d54591d63ca0","charge_paise":153300,"paid_at":null,"credited":true,"invoice_number":null}
        ]}
        """)
        let payments = try await service.payments()
        XCTAssertEqual(StubBillingServer.lastRequest?.url?.path, "/panda/billing/payments")
        XCTAssertEqual(payments.count, 2)
        XCTAssertEqual(payments[0].id, "7c41c6b6-1494-4c4c-b0a6-287b84a42a63")
        XCTAssertEqual(payments[0].chargePaise, 141_100)
        XCTAssertEqual(payments[0].paidAt, BillingService.parseDate("2026-12-23T11:33:12Z"))
        XCTAssertEqual(payments[0].invoiceNumber, "INV-1")
        XCTAssertNil(payments[1].invoiceNumber)
        XCTAssertNil(payments[1].paidAt)
    }

    func testTheInvoiceComesAsAPDFOrAPlainError() async throws {
        let backend = PandaBackend(baseURL: URL(string: "https://api.test")!)
        backend.configure(token: { "token-123" })
        let service = BillingService(backend: backend, session: StubBillingServer.session())
        let id = "7c41c6b6-1494-4c4c-b0a6-287b84a42a63"

        StubBillingServer.reply = (200, "%PDF-1.4 fake invoice")
        let pdf = try await service.invoice(id)
        XCTAssertEqual(String(decoding: pdf, as: UTF8.self), "%PDF-1.4 fake invoice")
        XCTAssertEqual(StubBillingServer.lastRequest?.url?.path, "/panda/billing/payments/\(id)/invoice")
        XCTAssertEqual(StubBillingServer.lastRequest?.value(forHTTPHeaderField: "Accept"), "application/pdf")
        XCTAssertEqual(StubBillingServer.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer token-123")

        StubBillingServer.reply = (404, #"{"error_code":"invoice_not_ready","error":"the invoice isn't ready yet"}"#)
        do {
            _ = try await service.invoice(id)
            XCTFail("expected an error")
        } catch let error as BillingError {
            XCTAssertEqual(error.code, "invoice_not_ready")
            XCTAssertEqual(error.userMessage, "The invoice isn't ready yet. Try again soon.")
        }

        // A 200 that isn't a PDF is never saved as one.
        StubBillingServer.reply = (200, "<html>oops</html>")
        do {
            _ = try await service.invoice(id)
            XCTFail("expected an error")
        } catch let error as BillingError {
            XCTAssertEqual(error.code, "invoice_unavailable")
        }
    }

    func testSignedOutNeverCallsTheServer() async {
        let backend = PandaBackend(baseURL: URL(string: "https://api.test")!)
        backend.configure(token: { nil })
        StubBillingServer.lastRequest = nil
        let service = BillingService(backend: backend, session: StubBillingServer.session())
        do {
            _ = try await service.status()
            XCTFail("expected an error")
        } catch let error as BillingError {
            XCTAssertEqual(error.status, 401)
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertNil(StubBillingServer.lastRequest)
    }
}

/// Answers every request with `reply` and remembers the last one.
final class StubBillingServer: URLProtocol {
    nonisolated(unsafe) static var reply: (Int, String) = (200, "{}")
    nonisolated(unsafe) static var lastRequest: URLRequest?

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubBillingServer.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastRequest = request
        let (status, body) = Self.reply
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
