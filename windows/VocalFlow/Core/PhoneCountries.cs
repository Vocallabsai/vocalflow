namespace VocalFlow.Core;

/// <summary>A country in the sign-in phone picker.</summary>
public sealed record PhoneCountry(
    string Iso,
    string Name,
    string Dial,          // calling code without "+"
    int Min,              // digits of a national (mobile) number
    int Max,
    string? FirstDigits,  // digits a valid mobile number may start with, when the country has a rule
    string Example)       // the field's placeholder
{
    /// <summary>"🇮🇳" from "IN" (Windows fonts show these as letters, so the UI uses the name instead).</summary>
    public string Flag => string.Concat(Iso.Select(c => char.ConvertFromUtf32(0x1F1E6 + c - 'A')));

    /// <summary>"India  +91", for the picker.</summary>
    public string PickerLabel => $"{Name}  +{Dial}";
}

/// <summary>
/// Calling codes and phone rules for the sign-in phone field: the same list and rules as JetMail's
/// and EazyReach's sign-in (and the macOS PhoneCountries). India comes first and is the default. Pure.
/// </summary>
public static class PhoneCountries
{
    public static readonly IReadOnlyList<PhoneCountry> All = new PhoneCountry[]
    {
        new("IN", "India", "91", 10, 10, "6789", "98765 43210"),
        new("US", "United States", "1", 10, 10, null, "415 555 0132"),
        new("GB", "United Kingdom", "44", 9, 10, null, "7400 123456"),
        new("AE", "United Arab Emirates", "971", 8, 9, null, "50 123 4567"),
        new("SG", "Singapore", "65", 8, 8, null, "8123 4567"),
        new("AU", "Australia", "61", 9, 9, null, "412 345 678"),
        new("CA", "Canada", "1", 10, 10, null, "416 555 0132"),
        new("DE", "Germany", "49", 10, 11, null, "1512 3456789"),
        new("FR", "France", "33", 9, 9, null, "6 12 34 56 78"),
        new("HK", "Hong Kong", "852", 8, 8, null, "5123 4567"),
        new("ID", "Indonesia", "62", 9, 12, null, "812 3456 789"),
        new("JP", "Japan", "81", 10, 10, null, "90 1234 5678"),
        new("MY", "Malaysia", "60", 9, 10, null, "12 345 6789"),
        new("NL", "Netherlands", "31", 9, 9, null, "6 12345678"),
        new("NZ", "New Zealand", "64", 8, 10, null, "21 123 4567"),
        new("PH", "Philippines", "63", 10, 10, null, "917 123 4567"),
        new("SA", "Saudi Arabia", "966", 9, 9, null, "51 234 5678"),
        new("ZA", "South Africa", "27", 9, 9, null, "71 123 4567"),
        new("KR", "South Korea", "82", 9, 10, null, "10 1234 5678"),
        new("ES", "Spain", "34", 9, 9, null, "612 34 56 78"),
        new("CH", "Switzerland", "41", 9, 9, null, "78 123 45 67"),
        new("TH", "Thailand", "66", 8, 9, null, "81 234 5678"),
    };

    public const string DefaultIso = "IN";

    public static PhoneCountry Country(string iso) => All.FirstOrDefault(c => c.Iso == iso) ?? All[0];

    public static string DigitsOnly(string value) => new(value.Where(c => c >= '0' && c <= '9').ToArray());

    /// <summary>
    /// What the phone field keeps of what was typed or pasted: digits only, at most the country's
    /// length. A pasted "+91 98765 43210" keeps the number, not the calling code.
    /// </summary>
    public static string SanitizeInput(string raw, PhoneCountry c)
    {
        var d = DigitsOnly(raw);
        if (d.Length > c.Max && d.StartsWith(c.Dial, StringComparison.Ordinal)) d = d[c.Dial.Length..];
        return d.Length > c.Max ? d[..c.Max] : d;
    }

    /// <summary>Digits of a one-time code, at most <paramref name="length"/> of them.</summary>
    public static string SanitizeCode(string raw, int length = 6)
    {
        var d = DigitsOnly(raw);
        return d.Length > length ? d[..length] : d;
    }

    /// <summary>National digits grouped for display: "98765 43210", "415 555 0132", "7400 123456".</summary>
    public static string FormatNational(string digits, PhoneCountry c)
    {
        string Slice(int from, int? to = null)
        {
            var end = Math.Min(to ?? digits.Length, digits.Length);
            return from < end ? digits[from..end] : "";
        }
        if (c.Iso == "IN" && digits.Length > 5) return $"{Slice(0, 5)} {Slice(5)}";
        if (c.Max == 10 && digits.Length > 3)
            return string.Join(" ", new[] { Slice(0, 3), Slice(3, 6), Slice(6) }.Where(s => s.Length > 0));
        return digits.Length > 4 ? $"{Slice(0, 4)} {Slice(4)}" : digits;
    }

    private static string LengthText(PhoneCountry c) => c.Min == c.Max ? c.Min.ToString() : $"{c.Min}–{c.Max}";

    /// <summary>
    /// Whether the national number is valid for the country. <paramref name="submitting"/> also reports
    /// an empty or too-short number (while typing those aren't errors yet).
    /// </summary>
    public static (bool Valid, string? Error) Check(string digits, PhoneCountry c, bool submitting = false)
    {
        if (digits.Length == 0) return (false, submitting ? "Enter your phone number." : null);
        if (c.FirstDigits is { } first && !first.Contains(digits[0]))
            return (false, $"Enter a valid {c.Name} mobile number.");
        if (digits.Length > c.Max)
            return (false, $"That's too long: {c.Name} numbers are {LengthText(c)} digits.");
        if (digits.Length < c.Min)
            return (false, submitting ? $"That's too short: {c.Name} numbers are {LengthText(c)} digits." : null);
        return (true, null);
    }

    /// <summary>"+919876543210"</summary>
    public static string E164(string digits, PhoneCountry c) => $"+{c.Dial}{digits}";

    /// <summary>"+91 98765 4••••": where the code went, without showing the whole number.</summary>
    public static string Masked(string digits, PhoneCountry c)
    {
        var shown = digits[..Math.Max(0, digits.Length - 4)];
        var dots = new string('•', Math.Min(4, digits.Length));
        return $"+{c.Dial} {FormatNational(shown + dots, c)}";
    }

    /// <summary>The country and national digits of "+919876543210", or null when no country fits.</summary>
    public static (PhoneCountry Country, string National)? Split(string e164)
    {
        var digits = DigitsOnly(e164);
        // Longest calling code first, so "+971…" isn't read as "+9…".
        foreach (var c in All.OrderByDescending(c => c.Dial.Length))
        {
            if (!digits.StartsWith(c.Dial, StringComparison.Ordinal)) continue;
            var national = digits[c.Dial.Length..];
            if (national.Length >= c.Min && national.Length <= c.Max) return (c, national);
        }
        return null;
    }

    /// <summary>"+91 98765 43210" from "+919876543210", for showing a signed-in account's number.</summary>
    public static string DisplayE164(string e164)
        => Split(e164) is { } s ? $"+{s.Country.Dial} {FormatNational(s.National, s.Country)}" : e164;

    /// <summary>"+91 98765 4••••" from "+919876543210" (Settings → Account).</summary>
    public static string MaskedE164(string e164)
        => Split(e164) is { } s ? Masked(s.National, s.Country) : e164;
}
