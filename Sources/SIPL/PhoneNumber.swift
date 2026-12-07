import Foundation

/// Префикс набора из настроек, например «+38». Номера нормализуют и база,
/// и представления, поэтому значение доступно глобально; пишет его только
/// AppSettings.
enum PhoneNumbering {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedPrefix = ""

    static var dialPrefix: String {
        get { lock.withLock { storedPrefix } }
        set { lock.withLock { storedPrefix = newValue } }
    }

    /// Номера короче этого — внутренние и служебные: префикс к ним не добавляется.
    static let minimumExternalLength = 7
}

/// Номер в виде, в котором его набирает SIPL, или nil, если набирать нечего
/// (anonymous, пустая строка).
///
/// - `+…` и `00…` — международный формат, набирается как есть;
/// - номер, уже начинающийся с кода из префикса (`380…` при `+38`), получает «+»;
/// - остальные номера от 7 цифр получают префикс: `050…` → `+38050…`;
/// - внутренние номера, короткие и служебные коды (`105`, `*100#`) — без изменений.
///
/// Понимает то, что присылает АТС: sip:/tel:-URI с параметрами (;ext=…)
/// и метку линии перед номером («Sales-380…»).
func dialablePhone(_ value: String, prefix: String = PhoneNumbering.dialPrefix) -> String? {
    let number = splitLineLabel(phoneUserPart(value)).number
    guard let start = number.firstIndex(where: isDialSymbol) else { return nil }
    let body = number[start...]
    let symbols = String(body.filter(isDialSymbol).filter { $0 != "+" })
    guard symbols.contains(where: \.isNumber) else { return nil }
    if symbols.contains(where: { $0 == "*" || $0 == "#" }) { return symbols }

    if body.first == "+" { return "+" + symbols }
    if symbols.hasPrefix("00"), symbols.count > 4 { return "+" + symbols.dropFirst(2) }

    let prefixDigits = prefix.filter { $0.isASCII && $0.isNumber }
    guard !prefixDigits.isEmpty, symbols.count >= PhoneNumbering.minimumExternalLength else { return symbols }
    let plus = prefix.trimmingCharacters(in: .whitespaces).hasPrefix("+") ? "+" : ""
    if symbols.hasPrefix(prefixDigits), symbols.count >= prefixDigits.count + 9 {
        return plus + symbols
    }
    return plus + prefixDigits + symbols
}

/// Метка линии, которую АТС ставит перед номером: «Sales-380…» → «Sales».
/// Только для показа; при наборе она отбрасывается.
func phoneLabel(_ value: String) -> String? {
    let parts = splitLineLabel(phoneUserPart(value))
    guard let label = parts.label, dialablePhone(String(parts.number)) != nil else { return nil }
    return label
}

/// Ключ для поиска абонента: тот же номер, что набирается. Для того, что
/// набрать нельзя (anonymous), — только цифры, чтобы такие абоненты не
/// смешивались с настоящими.
func normalizePhone(_ value: String, prefix: String = PhoneNumbering.dialPrefix) -> String {
    if let phone = dialablePhone(value, prefix: prefix) { return phone }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return (trimmed.hasPrefix("+") ? "+" : "") + trimmed.filter { $0.isASCII && $0.isNumber }
}

func displayPhoneNumber(_ value: String, prefix: String = PhoneNumbering.dialPrefix) -> String {
    let normalized = normalizePhone(value, prefix: prefix)
    return normalized.isEmpty ? value.trimmingCharacters(in: .whitespacesAndNewlines) : normalized
}

private func isDialSymbol(_ character: Character) -> Bool {
    character.isASCII && (character.isNumber || character == "+" || character == "*" || character == "#")
}

/// Пользовательская часть номера без sip:/tel:, домена и параметров (;ext=…).
private func phoneUserPart(_ value: String) -> String {
    var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
    for scheme in ["sip:", "sips:", "tel:"] {
        if let range = text.range(of: scheme, options: .caseInsensitive) {
            text = String(text[range.upperBound...])
            break
        }
    }
    if let at = text.firstIndex(of: "@") { text = String(text[..<at]) }
    if let semicolon = text.firstIndex(of: ";") { text = String(text[..<semicolon]) }
    return text
}

/// Делит «Метка-номер» на части. Метка — всё до первого разделителя после
/// последней буквы («Line2-380…» → «Line2»); без разделителя номер
/// начинается сразу после последней буквы.
private func splitLineLabel(_ text: String) -> (label: String?, number: Substring) {
    guard let lastLetter = text.lastIndex(where: \.isLetter) else { return (nil, text[...]) }
    let afterLetter = text.index(after: lastLetter)
    let separators: Set<Character> = ["-", "_", "/", ":"]
    let labelEnd = text[afterLetter...].firstIndex(where: { separators.contains($0) }) ?? afterLetter
    let number = labelEnd < text.endIndex && separators.contains(text[labelEnd])
        ? text[text.index(after: labelEnd)...]
        : text[labelEnd...]
    let label = text[..<labelEnd].trimmingCharacters(in: CharacterSet(charactersIn: "+-_.:#*/ \"'<>"))
    return (label.contains(where: \.isLetter) ? label : nil, number)
}
