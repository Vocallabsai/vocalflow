import Foundation

/// Calling codes and phone rules for the sign-in phone field — the same list and rules as
/// JetMail's and EazyReach's sign-in (`lib/auth/countries.ts`), so all three behave the same.
/// India comes first and is the default. Pure and unit-tested.
struct PhoneCountry: Hashable, Identifiable {
    let iso: String
    let name: String
    /// Calling code without "+".
    let dial: String
    /// Digits of a national (mobile) number.
    let min: Int
    let max: Int
    /// The first digit a valid mobile number starts with, when the country has a rule.
    let firstDigits: Set<Character>?
    /// Shown as the field's placeholder.
    let example: String

    var id: String { iso }

    /// "🇮🇳" from "IN".
    var flag: String {
        iso.unicodeScalars.compactMap { UnicodeScalar(0x1F1E6 + $0.value - 65) }
            .map(String.init).joined()
    }
}

enum PhoneCountries {
    static let all: [PhoneCountry] = [
        .init(iso: "IN", name: "India", dial: "91", min: 10, max: 10, firstDigits: ["6", "7", "8", "9"], example: "98765 43210"),
        .init(iso: "US", name: "United States", dial: "1", min: 10, max: 10, firstDigits: nil, example: "415 555 0132"),
        .init(iso: "GB", name: "United Kingdom", dial: "44", min: 9, max: 10, firstDigits: nil, example: "7400 123456"),
        .init(iso: "AE", name: "United Arab Emirates", dial: "971", min: 8, max: 9, firstDigits: nil, example: "50 123 4567"),
        .init(iso: "SG", name: "Singapore", dial: "65", min: 8, max: 8, firstDigits: nil, example: "8123 4567"),
        .init(iso: "AU", name: "Australia", dial: "61", min: 9, max: 9, firstDigits: nil, example: "412 345 678"),
        .init(iso: "CA", name: "Canada", dial: "1", min: 10, max: 10, firstDigits: nil, example: "416 555 0132"),
        .init(iso: "DE", name: "Germany", dial: "49", min: 10, max: 11, firstDigits: nil, example: "1512 3456789"),
        .init(iso: "FR", name: "France", dial: "33", min: 9, max: 9, firstDigits: nil, example: "6 12 34 56 78"),
        .init(iso: "HK", name: "Hong Kong", dial: "852", min: 8, max: 8, firstDigits: nil, example: "5123 4567"),
        .init(iso: "ID", name: "Indonesia", dial: "62", min: 9, max: 12, firstDigits: nil, example: "812 3456 789"),
        .init(iso: "JP", name: "Japan", dial: "81", min: 10, max: 10, firstDigits: nil, example: "90 1234 5678"),
        .init(iso: "MY", name: "Malaysia", dial: "60", min: 9, max: 10, firstDigits: nil, example: "12 345 6789"),
        .init(iso: "NL", name: "Netherlands", dial: "31", min: 9, max: 9, firstDigits: nil, example: "6 12345678"),
        .init(iso: "NZ", name: "New Zealand", dial: "64", min: 8, max: 10, firstDigits: nil, example: "21 123 4567"),
        .init(iso: "PH", name: "Philippines", dial: "63", min: 10, max: 10, firstDigits: nil, example: "917 123 4567"),
        .init(iso: "SA", name: "Saudi Arabia", dial: "966", min: 9, max: 9, firstDigits: nil, example: "51 234 5678"),
        .init(iso: "ZA", name: "South Africa", dial: "27", min: 9, max: 9, firstDigits: nil, example: "71 123 4567"),
        .init(iso: "KR", name: "South Korea", dial: "82", min: 9, max: 10, firstDigits: nil, example: "10 1234 5678"),
        .init(iso: "ES", name: "Spain", dial: "34", min: 9, max: 9, firstDigits: nil, example: "612 34 56 78"),
        .init(iso: "CH", name: "Switzerland", dial: "41", min: 9, max: 9, firstDigits: nil, example: "78 123 45 67"),
        .init(iso: "TH", name: "Thailand", dial: "66", min: 8, max: 9, firstDigits: nil, example: "81 234 5678"),
    ]

    static let defaultISO = "IN"

    static func country(iso: String) -> PhoneCountry {
        all.first { $0.iso == iso } ?? all[0]
    }

    static func digitsOnly(_ value: String) -> String {
        value.filter(\.isASCIIDigit)
    }

    /// What the phone field keeps of what was typed or pasted: digits only, at most the country's
    /// length. A pasted "+91 98765 43210" keeps the number, not the calling code.
    static func sanitizeInput(_ raw: String, _ c: PhoneCountry) -> String {
        var d = digitsOnly(raw)
        if d.count > c.max && d.hasPrefix(c.dial) { d = String(d.dropFirst(c.dial.count)) }
        return String(d.prefix(c.max))
    }

    /// Digits of a one-time code, at most `length` of them (typed or pasted, spaces and dashes dropped).
    static func sanitizeCode(_ raw: String, length: Int = 6) -> String {
        String(digitsOnly(raw).prefix(length))
    }

    /// National digits grouped for display: "98765 43210", "415 555 0132", "7400 123456".
    static func formatNational(_ digits: String, _ c: PhoneCountry) -> String {
        let d = Array(digits)
        func slice(_ from: Int, _ to: Int? = nil) -> String {
            let end = Swift.min(to ?? d.count, d.count)
            return from < end ? String(d[from..<end]) : ""
        }
        if c.iso == "IN" && d.count > 5 { return "\(slice(0, 5)) \(slice(5))" }
        if c.max == 10 && d.count > 3 {
            return [slice(0, 3), slice(3, 6), slice(6)].filter { !$0.isEmpty }.joined(separator: " ")
        }
        return d.count > 4 ? "\(slice(0, 4)) \(slice(4))" : digits
    }

    private static func lengthText(_ c: PhoneCountry) -> String {
        c.min == c.max ? String(c.min) : "\(c.min)–\(c.max)"
    }

    /// Whether the national number is valid for the country. `submitting` also reports an empty
    /// or too-short number (while typing those aren't errors yet).
    static func check(_ digits: String, _ c: PhoneCountry, submitting: Bool = false) -> (valid: Bool, error: String?) {
        if digits.isEmpty { return (false, submitting ? "Enter your phone number." : nil) }
        if let first = c.firstDigits, let d = digits.first, !first.contains(d) {
            return (false, "Enter a valid \(c.name) mobile number.")
        }
        if digits.count > c.max {
            return (false, "That's too long: \(c.name) numbers are \(lengthText(c)) digits.")
        }
        if digits.count < c.min {
            return (false, submitting ? "That's too short: \(c.name) numbers are \(lengthText(c)) digits." : nil)
        }
        return (true, nil)
    }

    /// "+919876543210"
    static func e164(_ digits: String, _ c: PhoneCountry) -> String {
        "+\(c.dial)\(digits)"
    }

    /// "+91 98765 4••••": where the code went, without showing the whole number.
    static func masked(_ digits: String, _ c: PhoneCountry) -> String {
        let shown = String(digits.prefix(Swift.max(0, digits.count - 4)))
        let dots = String(repeating: "•", count: Swift.min(4, digits.count))
        return "+\(c.dial) \(formatNational(shown + dots, c))"
    }

    /// "+91 98765 43210" from "+919876543210", for showing a signed-in account's number.
    static func displayE164(_ e164: String) -> String {
        let digits = digitsOnly(e164)
        // Longest calling code first, so "+971…" isn't read as "+9…".
        for c in all.sorted(by: { $0.dial.count > $1.dial.count }) where digits.hasPrefix(c.dial) {
            let national = String(digits.dropFirst(c.dial.count))
            if national.count >= c.min && national.count <= c.max {
                return "+\(c.dial) \(formatNational(national, c))"
            }
        }
        return e164
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
