import AppKit
import Foundation
import UniformTypeIdentifiers

// AgentPanda Business and Enterprise, paid through Veyro (VocalLabs' PhonePe payments service) by
// way of AgentPanda's server: the app never sees a payment key. The server prices a month ($14 Business,
// $35 Enterprise, in rupees at the day's rate plus 18% GST), starts the payment, and grants the
// month once Veyro says the money arrived (superduperfast `panda/billing`, the user's request on
// 2026-12-23; Enterprise became something to buy the same day).
//
//   GET  /panda/billing                         plan, paid_until, prices, limits
//   POST /panda/billing/checkout                customer details -> payment_id, checkout_url
//   GET  /panda/billing/payments                past payments that went through, newest first
//   GET  /panda/billing/payments/{id}           the payment's state (the server checks with Veyro)
//   GET  /panda/billing/payments/{id}/invoice   its GST invoice as a PDF (from Veyro)

// MARK: - Models

/// A month of a plan in rupees: the price before tax, the GST and what is charged.
struct BillingPrice: Decodable, Equatable {
    let usdCents: Int
    let fxRate: Double
    let rateDate: String?
    let basePaise: Int
    let gstPaise: Int
    let chargePaise: Int
}

struct BillingStatus: Decodable, Equatable {
    struct Limits: Decodable, Equatable {
        let streamSeconds: Int?
        let polishCalls: Int?
    }

    let plan: String
    let paidUntil: Date?
    let price: BillingPrice?
    let enterprisePrice: BillingPrice?
    let limits: Limits?
    /// The server can take a payment now (Veyro is set up and there's a price).
    let canBuy: Bool?
    /// Units of each currency per US dollar, to show prices in the viewer's own currency.
    let usdRates: [String: Double]?

    var isBuyable: Bool { isBuyable(.business) }

    /// A month of `tier` as the server prices it (Basic has none).
    func price(for tier: PlanTier) -> BillingPrice? {
        switch tier {
        case .basic: return nil
        case .business: return price
        case .enterprise: return enterprisePrice
        }
    }

    /// The server can take a payment for a month of `tier` now.
    func isBuyable(_ tier: PlanTier) -> Bool { (canBuy ?? true) && price(for: tier) != nil }

    /// The plan in force: Business or Enterprise until `paid_until`, else Basic.
    func tier(now: Date = Date()) -> PlanTier {
        guard paidUntil.map({ $0 > now }) ?? true else { return .basic }
        return PlanTier(rawValue: plan) ?? .basic
    }

    /// Business that hasn't run out yet.
    func isBusiness(now: Date = Date()) -> Bool { tier(now: now) == .business }

    /// Today's speech-to-text cap: the server's word, else the plan's (nil: no cap).
    func streamLimit(now: Date = Date()) -> TimeInterval? {
        if let limits { return limits.streamSeconds.map(TimeInterval.init) }
        return tier(now: now).streamLimit
    }
}

/// What an account pays for. Limits are per account (the phone number signed in), the same in
/// every workspace. Business and Enterprise are bought a month at a time; Enterprise also makes
/// team workspaces.
enum PlanTier: String, Equatable, Identifiable {
    case basic, business, enterprise

    var id: String { rawValue }

    var name: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// Speech-to-text a day: 12 h, 16 h, or no cap.
    var streamLimit: TimeInterval? {
        switch self {
        case .basic: return 12 * 3600
        case .business: return 16 * 3600
        case .enterprise: return nil
        }
    }
}

struct BillingCheckout: Decodable, Equatable {
    let paymentId: String
    let checkoutUrl: URL
    let expiresAt: Date?
    let chargePaise: Int
}

struct BillingPayment: Decodable, Equatable {
    /// created, pending, completed, failed or expired.
    let state: String
    let plan: String?
    let paidUntil: Date?
    let invoiceNumber: String?

    var isFinal: Bool { ["completed", "failed", "expired"].contains(state) }
}

/// A payment that went through, for the Billing page's list. The invoice number comes once Veyro
/// has raised the GST invoice; until then there is nothing to download.
struct BillingReceipt: Decodable, Equatable, Identifiable {
    let paymentId: String
    /// "business" or "enterprise" (missing from older servers: business).
    let plan: String?
    let chargePaise: Int
    let paidAt: Date?
    /// The month was given (false only while the server is still confirming it).
    let credited: Bool
    let invoiceNumber: String?

    var id: String { paymentId }
    var tier: PlanTier { PlanTier(rawValue: plan ?? "") ?? .business }
}

private struct BillingReceipts: Decodable {
    let payments: [BillingReceipt]
}

/// Who the GST invoice is for. Email and state are always needed; a business adds its GSTIN and
/// address.
struct BillingCustomer: Equatable {
    var email = ""
    var name = ""
    var state = ""
    var isBusiness = false
    var gstin = ""
    var street = ""
    var city = ""
    var zip = ""

    var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// What's still missing or wrong, in a few words; nil when it can be sent.
    var problem: String? {
        let email = trimmedEmail
        guard let at = email.firstIndex(of: "@"), email[email.index(after: at)...].contains("."),
              !email.contains(" ") else { return "Enter your email" }
        guard GSTStates.codes.contains(state) else { return "Choose your state" }
        if isBusiness {
            let gst = gstin.trimmingCharacters(in: .whitespaces).uppercased()
            guard gst.count == 15, gst.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                return "Enter a 15-character GSTIN"
            }
            guard !street.trimmingCharacters(in: .whitespaces).isEmpty,
                  !city.trimmingCharacters(in: .whitespaces).isEmpty else { return "Enter the address" }
            let pin = zip.trimmingCharacters(in: .whitespaces)
            guard pin.count == 6, pin.allSatisfy(\.isNumber) else { return "Enter a 6-digit PIN code" }
        }
        return nil
    }

    /// The checkout request's body.
    var json: [String: Any] {
        var body: [String: Any] = ["email": trimmedEmail, "state": state]
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { body["name"] = name }
        if isBusiness {
            body["gstin"] = gstin.trimmingCharacters(in: .whitespaces).uppercased()
            body["address"] = [
                "street": street.trimmingCharacters(in: .whitespaces),
                "city": city.trimmingCharacters(in: .whitespaces),
                "zip": zip.trimmingCharacters(in: .whitespaces),
            ]
        }
        return body
    }
}

/// The GST state codes Veyro takes (its guide's Appendix A), for the state picker.
enum GSTStates {
    static let all: [(code: String, name: String)] = [
        ("AN", "Andaman and Nicobar Islands"), ("AP", "Andhra Pradesh"), ("AR", "Arunachal Pradesh"),
        ("AS", "Assam"), ("BR", "Bihar"), ("CH", "Chandigarh"), ("CG", "Chhattisgarh"),
        ("DN", "Dadra and Nagar Haveli and Daman and Diu"), ("DL", "Delhi"), ("GA", "Goa"),
        ("GJ", "Gujarat"), ("HR", "Haryana"), ("HP", "Himachal Pradesh"), ("JK", "Jammu and Kashmir"),
        ("JH", "Jharkhand"), ("KA", "Karnataka"), ("KL", "Kerala"), ("LA", "Ladakh"),
        ("LD", "Lakshadweep"), ("MP", "Madhya Pradesh"), ("MH", "Maharashtra"), ("MN", "Manipur"),
        ("ML", "Meghalaya"), ("MZ", "Mizoram"), ("NL", "Nagaland"), ("OD", "Odisha"),
        ("PY", "Puducherry"), ("PB", "Punjab"), ("RJ", "Rajasthan"), ("SK", "Sikkim"),
        ("TN", "Tamil Nadu"), ("TS", "Telangana"), ("TR", "Tripura"), ("UP", "Uttar Pradesh"),
        ("UK", "Uttarakhand"), ("WB", "West Bengal"), ("OT", "Other Territory"),
    ]
    static let codes = Set(all.map(\.code))
}

// MARK: - Formatting

enum BillingFormat {
    /// "₹1,411", "₹1,41,100": whole rupees, Indian grouping.
    static func rupees(_ paise: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_IN")
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = paise % 100 == 0 ? 0 : 2
        formatter.minimumFractionDigits = paise % 100 == 0 ? 0 : 2
        let text = formatter.string(from: NSNumber(value: Double(paise) / 100)) ?? "\(paise / 100)"
        return "₹" + text
    }

    /// "$14".
    static func dollars(_ cents: Int) -> String {
        cents % 100 == 0 ? "$\(cents / 100)" : String(format: "$%.2f", Double(cents) / 100)
    }

    /// A plan's monthly price as this Mac's region sees it (the user's request, 2026-12-23):
    /// rupees with GST in India (the server's price), else the dollar price in the region's own
    /// currency at the day's rate ("€13", "£11", "AED 51"), else dollars. Payment itself is always
    /// in rupees (Veyro).
    static func planPrice(_ price: BillingPrice?, usdCents: Int, rates: [String: Double]? = nil,
                          india: Bool = BillingRegion.isIndia, currency: String? = BillingRegion.currency,
                          locale: Locale = .current) -> String {
        if india, let price { return rupees(price.chargePaise) }
        guard let currency, currency != "USD", currency != "INR", let rate = rates?[currency],
              rate.isFinite, rate > 0 else { return dollars(usdCents) }
        return money(Double(usdCents) / 100 * rate, currency: currency, locale: locale)
    }

    /// An amount in a currency, the way the Mac's locale writes it; whole units from 10 up.
    static func money(_ amount: Double, currency: String, locale: Locale = .current) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        let whole = amount >= 10 || amount == 0
        formatter.maximumFractionDigits = whole ? 0 : 2
        formatter.minimumFractionDigits = whole ? 0 : 2
        let value = whole ? amount.rounded() : amount
        return formatter.string(from: NSNumber(value: value)) ?? "\(currency) \(Int(value))"
    }

    /// "23 Jan 2027".
    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }
}

/// Where prices are shown for: India when the Mac's region is India, or its clock runs on India
/// time. Read on this Mac only; nothing is sent anywhere.
enum BillingRegion {
    static var isIndia: Bool { isIndia(region: Locale.current.region?.identifier, timeZone: TimeZone.current.identifier) }
    /// The region's currency ("EUR"), from the Mac's Language & Region settings.
    static var currency: String? { Locale.current.currency?.identifier }

    static func isIndia(region: String?, timeZone: String) -> Bool {
        if let region { return region.uppercased() == "IN" }
        return ["Asia/Kolkata", "Asia/Calcutta"].contains(timeZone)
    }
}

// MARK: - App link

/// `agentpanda://billing/return?payment=<id>`: the browser's way back to the app after checkout.
/// The server's return page opens it (Info.plist registers the scheme).
enum BillingLink {
    static let scheme = "agentpanda"

    /// Whether `url` is checkout's way back, and the payment it names (only a real payment id).
    static func checkoutReturn(_ url: URL) -> (matches: Bool, paymentID: String?) {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == "billing" else { return (false, nil) }
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "payment" }?.value
        return (true, id.flatMap { UUID(uuidString: $0) == nil ? nil : $0.lowercased() })
    }
}

// MARK: - Service

struct BillingError: Error, Equatable {
    let status: Int
    let code: String?
    let message: String

    /// What the page says: a few plain words, never the server's own text.
    var userMessage: String {
        switch code {
        case "bad_customer_details": return "Check your email, state and GSTIN."
        case "billing_unavailable", "pricing_unavailable": return "Payments aren't available right now. Try again later."
        case "invoice_not_ready": return "The invoice isn't ready yet. Try again soon."
        case "invoice_unavailable": return "Couldn't get the invoice. Try again."
        default:
            if status == 401 { return "Your session ended. Sign in again." }
            if status == 404 { return "Payments aren't available yet." }
            if status == 429 { return "Too many tries. Wait a little and try again." }
            return "Something went wrong. Try again."
        }
    }
}

/// Talks to AgentPanda's server about billing, with the signed-in user's login token.
struct BillingService {
    var backend: PandaBackend = .shared
    var session: URLSession = .shared

    func status() async throws -> BillingStatus {
        try await send(BillingStatus.self, "panda/billing")
    }

    func checkout(_ customer: BillingCustomer, plan: PlanTier = .business) async throws -> BillingCheckout {
        try await send(BillingCheckout.self, "panda/billing/checkout", method: "POST",
                       body: Self.checkoutBody(customer, plan: plan))
    }

    /// The checkout request: the invoice details and the plan a month is bought of.
    static func checkoutBody(_ customer: BillingCustomer, plan: PlanTier) throws -> Data {
        var body = customer.json
        body["plan"] = plan.rawValue
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    func payment(_ id: String) async throws -> BillingPayment {
        try await send(BillingPayment.self, "panda/billing/payments/\(id)")
    }

    /// The account's payments that went through, newest first.
    func payments() async throws -> [BillingReceipt] {
        try await send(BillingReceipts.self, "panda/billing/payments").payments
    }

    /// One payment's GST invoice, the PDF itself.
    func invoice(_ id: String) async throws -> Data {
        let data = try await sendRaw("panda/billing/payments/\(id)/invoice", accept: "application/pdf")
        guard data.starts(with: Data("%PDF".utf8)) else {
            throw BillingError(status: 502, code: "invoice_unavailable", message: "not a PDF")
        }
        return data
    }

    private func send<T: Decodable>(_ type: T.Type, _ path: String, method: String = "GET",
                                    body: Data? = nil) async throws -> T {
        try Self.decoder.decode(T.self, from: await sendRaw(path, method: method, body: body))
    }

    private func sendRaw(_ path: String, method: String = "GET", body: Data? = nil,
                         accept: String = "application/json") async throws -> Data {
        guard let token = await backend.token() else {
            throw BillingError(status: 401, code: nil, message: "signed out")
        }
        var request = URLRequest(url: backend.baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 45 // the server may wait on Veyro, which waits on PhonePe or Zoho
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw BillingError(status: status, code: object?["error_code"] as? String,
                               message: object?["error"] as? String ?? "HTTP \(status)")
        }
        return data
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = parseDate(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Not an RFC 3339 date: \(text)"))
        }
        return decoder
    }()

    /// RFC 3339, with or without fractional seconds.
    static func parseDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}

// MARK: - Store

/// The billing page's state: the plan and prices, and a payment in progress, which is polled
/// every few seconds (and again whenever the app comes back to the front) until it's final.
@MainActor
final class BillingStore: ObservableObject {
    static let shared = BillingStore()

    enum Checkout: Equatable {
        case idle
        case starting
        /// Paying in the browser; polled until final. `url` is nil when the app only learned the
        /// payment from the browser's link back.
        case waiting(paymentID: String, url: URL?, expiresAt: Date?)
        /// Paid; the invoice number is there once Veyro has raised the invoice.
        case paid(until: Date?, paymentID: String, invoiceNumber: String?)
        case failed(String)
    }

    /// Posted when a payment this app was waiting on ends (`userInfo["paid"]`): the app comes
    /// back to the front on the Billing page.
    static let paymentFinished = Notification.Name("AgentPandaPaymentFinished")

    @Published private(set) var status: BillingStatus?
    /// Why the plan couldn't be loaded (nil while it's loading or loaded).
    @Published private(set) var loadError: BillingError?
    @Published private(set) var checkout: Checkout = .idle
    /// Past payments that went through, newest first (empty until loaded).
    @Published private(set) var payments: [BillingReceipt] = []

    private let service: BillingService
    private var polling: Task<Void, Never>?
    private var activeObserver: NSObjectProtocol?
    private static let pollEvery: UInt64 = 4_000_000_000

    init(service: BillingService = BillingService()) {
        self.service = service
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.checkNow() }
        }
    }

    var isBusiness: Bool { status?.isBusiness() ?? false }
    var tier: PlanTier { status?.tier() ?? .basic }

    func refresh() async {
        do {
            let fresh = try await service.status()
            status = fresh
            loadError = nil
            UsageMeter.shared.limit = fresh.streamLimit()
        } catch let error as BillingError {
            // Signed out: forget the last account's plan. Anything else keeps what was shown.
            if error.status == 401 { status = nil }
            loadError = error
        } catch {
            loadError = BillingError(status: 0, code: nil, message: error.localizedDescription)
        }
    }

    /// Past payments; what was shown stays if the server can't be reached.
    func loadPayments() async {
        do {
            payments = try await service.payments()
        } catch let error as BillingError where error.status == 401 {
            payments = []
        } catch {}
    }

    /// One payment's invoice PDF, or what went wrong in a few words.
    func invoice(for paymentID: String) async -> Result<Data, BillingError> {
        do {
            return .success(try await service.invoice(paymentID))
        } catch let error as BillingError {
            return .failure(error)
        } catch {
            return .failure(BillingError(status: 0, code: nil, message: error.localizedDescription))
        }
    }

    /// Starts a payment for a month of `plan` and opens its checkout in the browser.
    func startCheckout(_ customer: BillingCustomer, plan: PlanTier = .business) async {
        polling?.cancel()
        checkout = .starting
        do {
            let started = try await service.checkout(customer, plan: plan)
            checkout = .waiting(paymentID: started.paymentId, url: started.checkoutUrl, expiresAt: started.expiresAt)
            NSWorkspace.shared.open(started.checkoutUrl)
            poll(started.paymentId, until: started.expiresAt)
        } catch let error as BillingError {
            checkout = .failed(error.userMessage)
        } catch {
            checkout = .failed("Couldn't reach AgentPanda. Check your internet and try again.")
        }
    }

    /// Opens the checkout of the payment in progress again (the tab was closed).
    func reopenCheckout() {
        if case .waiting(_, let url?, _) = checkout { NSWorkspace.shared.open(url) }
    }

    /// The browser came back (`agentpanda://billing/return`): check the payment now, even if the
    /// sheet was closed or the app was quit since checkout began.
    func checkoutReturned(paymentID: String?) {
        if case .waiting = checkout {
            checkNow()
        } else if let paymentID {
            checkout = .waiting(paymentID: paymentID, url: nil, expiresAt: nil)
            poll(paymentID, until: nil)
        }
        Task { await refresh() }
    }

    var canReopenCheckout: Bool {
        if case .waiting(_, .some, _) = checkout { return true }
        return false
    }

    /// Signed out: nothing of the last account stays.
    func signedOut() {
        reset()
        status = nil
        loadError = nil
        payments = []
        UsageMeter.shared.limit = UsageMeter.dailyLimit
    }

    /// Back to the start, after a payment ended or the sheet was closed.
    func reset() {
        polling?.cancel()
        polling = nil
        checkout = .idle
    }

    private func checkNow() {
        guard case .waiting(let id, _, let expiresAt) = checkout else { return }
        poll(id, until: expiresAt)
    }

    private func poll(_ id: String, until expiresAt: Date?) {
        polling?.cancel()
        // A little past the checkout's end, in case the payment lands at the last moment.
        let giveUp = (expiresAt ?? Date().addingTimeInterval(15 * 60)).addingTimeInterval(120)
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let payment = try? await self.service.payment(id), payment.isFinal {
                    await self.finish(payment, id: id)
                    return
                }
                if Date() > giveUp {
                    self.checkout = .failed("The payment didn't go through. Try again.")
                    return
                }
                try? await Task.sleep(nanoseconds: Self.pollEvery)
            }
        }
    }

    private func finish(_ payment: BillingPayment, id: String) async {
        switch payment.state {
        case "completed":
            checkout = .paid(until: payment.paidUntil, paymentID: id, invoiceNumber: payment.invoiceNumber)
            await refresh()
            await loadPayments()
        case "expired":
            checkout = .failed("The checkout timed out. Try again.")
        default:
            checkout = .failed("The payment didn't go through. Try again.")
        }
        NotificationCenter.default.post(name: Self.paymentFinished, object: nil,
                                        userInfo: ["paid": payment.state == "completed"])
    }
}

// MARK: - Invoice file

/// Saving a GST invoice: a save panel that starts in Downloads with the invoice's name, then the PDF
/// opens.
enum InvoiceFile {
    /// "AgentPanda invoice INV-0001.pdf"; the payment id's first part when there's no number.
    static func name(invoiceNumber: String?, paymentID: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String((invoiceNumber ?? "").prefix(60).unicodeScalars.map {
            allowed.contains($0) ? Character($0) : "-"
        }).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "AgentPanda invoice \(cleaned.isEmpty ? String(paymentID.prefix(8)) : cleaned).pdf"
    }

    /// Asks where to save the PDF, writes it and opens it. False when the save was cancelled.
    @MainActor
    @discardableResult
    static func save(_ pdf: Data, name: String) throws -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        try pdf.write(to: url, options: .atomic)
        NSWorkspace.shared.open(url)
        return true
    }
}

// MARK: - Saved details

/// The last invoice details, so a renewal doesn't ask again. Kept on this Mac only.
enum BillingDetails {
    private enum Key {
        static let email = "billing_email", name = "billing_name", state = "billing_state"
        static let business = "billing_is_business", gstin = "billing_gstin"
        static let street = "billing_street", city = "billing_city", zip = "billing_zip"
    }

    static func load(defaults: UserDefaults = .standard, fallbackName: String) -> BillingCustomer {
        var c = BillingCustomer()
        c.email = defaults.string(forKey: Key.email) ?? ""
        c.name = defaults.string(forKey: Key.name) ?? fallbackName
        c.state = defaults.string(forKey: Key.state) ?? ""
        c.isBusiness = defaults.bool(forKey: Key.business)
        c.gstin = defaults.string(forKey: Key.gstin) ?? ""
        c.street = defaults.string(forKey: Key.street) ?? ""
        c.city = defaults.string(forKey: Key.city) ?? ""
        c.zip = defaults.string(forKey: Key.zip) ?? ""
        return c
    }

    static func save(_ c: BillingCustomer, defaults: UserDefaults = .standard) {
        defaults.set(c.trimmedEmail, forKey: Key.email)
        defaults.set(c.name, forKey: Key.name)
        defaults.set(c.state, forKey: Key.state)
        defaults.set(c.isBusiness, forKey: Key.business)
        defaults.set(c.gstin, forKey: Key.gstin)
        defaults.set(c.street, forKey: Key.street)
        defaults.set(c.city, forKey: Key.city)
        defaults.set(c.zip, forKey: Key.zip)
    }
}
