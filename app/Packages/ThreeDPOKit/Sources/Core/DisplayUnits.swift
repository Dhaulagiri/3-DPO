import Foundation

/// The units sizes are shown in. A design's code, its files and everything sent to the toolkit or
/// an agent stay in millimetres; this only decides what a person reads and types.
///
/// One setting for the whole app, imperial unless the user chooses metric. Every length on screen
/// goes through here, so that no view formats millimetres on its own.
public enum DisplayUnits: String, Codable, Sendable, CaseIterable {
    case imperial, metric

    public static let millimetresPerInch = 25.4
    static let defaultsKey = "displayUnits"

    /// The user's choice, imperial if they have made none.
    public static func saved(in defaults: UserDefaults = .standard) -> DisplayUnits {
        defaults.string(forKey: defaultsKey).flatMap(DisplayUnits.init) ?? .imperial
    }

    public func save(in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    // MARK: lengths

    /// "in" or "mm".
    public var lengthSymbol: String { self == .imperial ? "in" : "mm" }

    /// A length in millimetres as a number in these units.
    public func length(millimetres: Double) -> Double {
        self == .imperial ? millimetres / Self.millimetresPerInch : millimetres
    }

    /// A number the user typed in these units, in millimetres.
    public func millimetres(length: Double) -> Double {
        self == .imperial ? length * Self.millimetresPerInch : length
    }

    /// The number alone: "3.94", "0.063", "100". Inches get two decimals, three under an inch so
    /// that a 1.6 mm wall does not read as 0.06; millimetres get two. Trailing zeros are dropped.
    public func lengthNumber(millimetres: Double, locale: Locale = .current) -> String {
        let value = length(millimetres: millimetres)
        return Self.number(value, decimals: self == .imperial && abs(value) < 1 ? 3 : 2, locale)
    }

    /// Rounded to so many decimals, or to two figures if that would make 0 of something.
    private static func number(_ value: Double, decimals: Int, _ locale: Locale) -> String {
        let style = FloatingPointFormatStyle<Double>.number.locale(locale)
        if value == 0 { return 0.0.formatted(style) }
        let vanishes = abs(value) * pow(10, Double(decimals)) < 0.5
        return value.formatted(vanishes ? style.precision(.significantDigits(1...2)) : style.precision(.fractionLength(0...decimals)))
    }

    /// "3.94 in", "100 mm".
    public func lengthText(millimetres: Double, locale: Locale = .current) -> String {
        "\(lengthNumber(millimetres: millimetres, locale: locale)) \(lengthSymbol)"
    }

    /// The number in a field the user can type in: "3.937", "0.0625", "100". It has as few decimals
    /// as say the length to a hundredth of a millimetre, so that 1/16 or 3 3/8 in, once typed, is
    /// still what the field shows. Inches get four decimals at most, millimetres two.
    public func editableNumber(millimetres: Double, locale: Locale = .current) -> String {
        let value = length(millimetres: millimetres)
        let most = self == .imperial ? 4 : 2
        let decimals = (0..<most).first { decimals in
            let scale = pow(10, Double(decimals))
            return abs(self.millimetres(length: (value * scale).rounded() / scale) - millimetres) < 0.01
        } ?? most
        return value.formatted(.number.precision(.fractionLength(0...decimals)).locale(locale))
    }

    /// A length as a person types it, in millimetres: "4", "3/16", "1 1/2" or "1-1/2" in these
    /// units, or with a unit of its own, as in "4 in", "4\"" and "25mm". `nil` unless the whole
    /// text is a length, so that "1/x" is not read as 1.
    public func millimetres(typed text: String, locale: Locale = .current) -> Double? {
        guard let match = text.trimmingCharacters(in: .whitespaces).lowercased()
            .wholeMatch(of: /(.*?)\s*(in\.?|inch|inches|"|″|”|“|''|mm|millimet(?:er|re)s?)?/),
            let number = Self.typedNumber(String(match.1), locale) else { return nil }
        let units: DisplayUnits = match.2.map { $0.hasPrefix("m") ? .metric : .imperial } ?? self
        return units.millimetres(length: number)
    }

    /// A percentage as a person types it, "150%" or "62.5 %", as a factor. `nil` for anything else.
    public static func factor(typed text: String, locale: Locale = .current) -> Double? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard text.hasSuffix("%") else { return nil }
        return typedNumber(text.dropLast().trimmingCharacters(in: .whitespaces), locale).map { $0 / 100 }
    }

    /// A decimal as the locale writes it, a fraction, or a whole number and a fraction.
    private static func typedNumber(_ text: String, _ locale: Locale) -> Double? {
        if let match = text.wholeMatch(of: /([-+]?)(?:(\d+)(?:\s+|\s*-\s*))?(\d+)\s*[\/⁄]\s*(\d+)/) {
            guard let top = Double(match.3), let bottom = Double(match.4), bottom != 0 else { return nil }
            let size = (match.2.flatMap { Double($0) } ?? 0) + top / bottom
            return match.1 == "-" ? -size : size
        }
        // A format style would take "100 abc" for 100; this wants the whole text.
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        return formatter.number(from: text)?.doubleValue
    }

    /// A bounding box, "3.94 × 2.36 × 1.00 in". Its sides get the same number of decimals, so that
    /// they read as one figure: two, or three if a side is under a tenth of an inch.
    public func sizeText(millimetres: [Double], locale: Locale = .current) -> String {
        sides(millimetres, locale).joined(separator: " × ") + " \(lengthSymbol)"
    }

    /// The same for VoiceOver: "3.94 by 2.36 by 0.98 inches".
    public func spokenSizeText(millimetres: [Double], locale: Locale = .current) -> String {
        sides(millimetres, locale).joined(separator: " by ") + (self == .imperial ? " inches" : " millimeters")
    }

    /// One length for VoiceOver: "0.35 inches".
    public func spokenLengthText(millimetres: Double, locale: Locale = .current) -> String {
        "\(lengthNumber(millimetres: millimetres, locale: locale)) \(self == .imperial ? "inches" : "millimeters")"
    }

    private func sides(_ millimetres: [Double], _ locale: Locale, extraDecimals: Int = 0) -> [String] {
        let values = millimetres.map(length)
        let isThin = self == .imperial && values.contains { $0 != 0 && abs($0) < 0.1 }
        return Self.alike(values, decimals: (isThin ? 3 : 2) + extraDecimals, locale)
    }

    /// Numbers that are read together, all with as many decimals as the one that needs most of
    /// those allowed. "100 × 60 × 25" needs none. One too small to show gets them all some more.
    private static func alike(_ values: [Double], decimals: Int, _ locale: Locale) -> [String] {
        func rounded(_ value: Double, _ decimals: Int) -> Double {
            let scale = pow(10, Double(decimals))
            return (value * scale).rounded() / scale
        }
        var most = decimals
        while most < 6, values.contains(where: { $0 != 0 && rounded($0, most) == 0 }) { most += 1 }
        let needed = (0..<most).first { fewer in values.allSatisfy { rounded($0, fewer) == rounded($0, most) } } ?? most
        return values.map { ($0 + 0).formatted(.number.precision(.fractionLength(needed)).locale(locale)) }
    }

    /// "0.39 sq in", "250 mm²".
    public func areaText(squareMillimetres: Double, locale: Locale = .current) -> String {
        "\(areaNumber(squareMillimetres, locale)) \(self == .imperial ? "sq in" : "mm²")"
    }

    /// The same for VoiceOver: "0.39 square inches".
    public func spokenAreaText(squareMillimetres: Double, locale: Locale = .current) -> String {
        "\(areaNumber(squareMillimetres, locale)) square \(self == .imperial ? "inches" : "millimeters")"
    }

    private func areaNumber(_ squareMillimetres: Double, _ locale: Locale) -> String {
        Self.spaceNumber(self == .imperial ? squareMillimetres / pow(Self.millimetresPerInch, 2) : squareMillimetres, locale)
    }

    private func volumeNumbers(_ cubicMillimetres: [Double], _ locale: Locale, extraDecimals: Int = 0) -> [String] {
        let values = cubicMillimetres.map { self == .imperial ? $0 / pow(Self.millimetresPerInch, 3) : $0 }
        // Two figures say more of a volume this small, and then each needs its own decimals.
        if values.contains(where: { abs($0) < 0.1 }) { return values.map { Self.spaceNumber($0, locale, extraDecimals) } }
        return Self.alike(values, decimals: 2 + extraDecimals, locale)
    }

    /// Two decimals, or two figures for an area or a volume so small that they would say little.
    private static func spaceNumber(_ value: Double, _ locale: Locale, _ extraDecimals: Int = 0) -> String {
        let style = FloatingPointFormatStyle<Double>.number.locale(locale)
        return value.formatted(abs(value) < 0.1 ? style.precision(.significantDigits(1...(2 + extraDecimals)))
                                                : style.precision(.fractionLength(0...(2 + extraDecimals))))
    }

    /// "1.22 cu in", "20,000 mm³".
    public func volumeText(cubicMillimetres: Double, locale: Locale = .current) -> String {
        "\(volumeNumbers([cubicMillimetres], locale)[0]) \(self == .imperial ? "cu in" : "mm³")"
    }

    // MARK: the toolkit's text

    /// A sentence of the toolkit's as a person is to read it. The toolkit writes millimetres,
    /// because the agent reads the same words; here every size in it is written in these units.
    /// The forms are in docs/worker-protocol.md, "Sizes in text". Anything else comes through as
    /// it is: counts, degrees, and names such as "0.20mm Standard", which has no space.
    ///
    /// For showing only. What an agent is sent is the text as it came.
    public func text(fromToolkit text: String, locale: Locale = .current) -> String {
        guard self == .imperial else { return text }
        // Line by line, because a line is what compares one size with another.
        return text.components(separatedBy: "\n").map { line in
            let sizes = WrittenSize.all(in: line)
            // "3.94 × 2.36 in, expected 3.94 × 2.36 in" would be no reason to fail: sizes that
            // differ are to look different, so such a line gets another decimal or two.
            var shown: [[String]] = []
            for extraDecimals in 0...2 {
                shown = figures(sizes, locale, extraDecimals: extraDecimals)
                if Self.tellsApart(sizes, shown) { break }
            }
            var result = line
            for (size, figures) in zip(sizes, shown).reversed() {
                result.replaceSubrange(size.range, with: size.written(figures))
            }
            return result
        }.joined(separator: "\n")
    }

    /// The same to be read aloud, for VoiceOver: "Cylindrical face, diameter 0.17 inches hole",
    /// "Flat face facing plus Z". Symbols that a voice skips or spells out become words.
    public func spokenText(fromToolkit text: String, locale: Locale = .current) -> String {
        let shown = self.text(fromToolkit: text, locale: locale)
        return Self.spoken.reduce(shown) { result, word in result.replacing(word.symbol) { "\($0.output.1)\(word.words)" } }
    }

    /// Each symbol, after whatever comes before it, and what is said instead.
    private static var spoken: [(symbol: Regex<(Substring, Substring)>, words: String)] {
        [(/()⌀/, "diameter "), (/()mm[2²]\b/, "square millimeters"), (/()mm[3³]\b/, "cubic millimeters"), (/(\d\)? )mm\b/, "millimeters"),
         (/()\bsq in\b/, "square inches"), (/()\bcu in\b/, "cubic inches"), (/(\d\)? )in\b/, "inches"),
         (/(\d)(?: [x×] )(?=\d)/, " by "),
         (/(^|[\s(])\+(?=[XYZ\d])/, "plus "), (/(^|[\s(])-(?=[XYZ\d])/, "minus ")]
    }

    /// Whether every two boxes, and every two volumes, that are not the same read differently.
    private static func tellsApart(_ sizes: [WrittenSize], _ shown: [[String]]) -> Bool {
        for (a, first) in zip(sizes, shown) where a.isBox || a.power == 3 {
            for (b, second) in zip(sizes, shown) where b.isBox == a.isBox && b.power == a.power {
                for index in a.numbers.indices {
                    for other in b.numbers.indices where !a.isBox || other == index {
                        if a.numbers[index] != b.numbers[other], first[index] == second[other] { return false }
                    }
                }
            }
        }
        return true
    }

    /// The figures for the sizes in one line. Its boxes are there to be compared, and so are its
    /// volumes, so all of a kind have the same number of decimals.
    private func figures(_ sizes: [WrittenSize], _ locale: Locale, extraDecimals: Int) -> [[String]] {
        var boxes = sides(sizes.filter(\.isBox).flatMap(\.numbers), locale, extraDecimals: extraDecimals)[...]
        var volumes = volumeNumbers(sizes.filter { $0.power == 3 }.flatMap(\.numbers), locale, extraDecimals: extraDecimals)[...]
        func take(_ count: Int, from figures: inout ArraySlice<String>) -> [String] {
            defer { figures = figures.dropFirst(count) }
            return Array(figures.prefix(count))
        }
        return sizes.map { size in
            if size.isBox { return take(size.numbers.count, from: &boxes) }
            return switch size.power {
            case 2: size.numbers.map { areaNumber($0, locale) }
            case 3: take(size.numbers.count, from: &volumes)
            default: size.numbers.map { lengthNumber(millimetres: $0, locale: locale) }
            }
        }
    }

    // MARK: Bambu Studio's text

    /// A warning of Bambu Studio's as a person is to read it. The ones an ordinary part brings up
    /// are said in plain words; any other is quoted, so that it is plain whose words they are.
    ///
    /// For showing only. What an agent is sent is the text as it came.
    public func text(fromSlicer warning: String, locale: Locale = .current) -> String {
        let warning = warning.trimmingCharacters(in: .whitespacesAndNewlines)
        if warning.isEmpty { return "" }
        return Self.plainWords(for: warning) ?? "Bambu Studio says: “\(text(fromToolkit: warning, locale: locale))”"
    }

    // The sentences as Bambu Studio 02.09 writes them.
    private static func plainWords(for warning: String) -> String? {
        /// The model by its name in a project, which may have several. A design's own part is
        /// always "part.stl", which would tell the user nothing.
        func the(_ name: Substring) -> String { name == "part.stl" ? "the model" : "“\(name)”" }
        func aTotal(of regions: Substring) -> String { regions == "1" ? "1 place" : "\(regions) places" }

        if let match = warning.wholeMatch(of: /It seems object (.+) has (floating regions|floating cantilever|large overhangs)\. Please re-orient the object or enable support generation\./) {
            let model = the(match.1)
            let problem = switch match.2 {
            case "floating regions": "Part of \(model) starts in mid-air, joined to nothing below it"
            case "floating cantilever": "Part of \(model) hangs in the air with nothing under it"
            default: "Part of \(model) leans out a long way with nothing under it"
            }
            return "\(problem). Turn it another way up, or turn on supports."
        }
        if let match = warning.wholeMatch(of: /Model "(.+)" has (\d+) overhang region\(s\) that could not get support\. .+/) {
            return "Supports could not reach \(aTotal(of: match.2)) where \(the(match.1)) overhangs. Turn it another way up, or try the other kind of supports."
        }
        if let match = warning.wholeMatch(of: /Model "(.+)" has (\d+) overhang region\(s\)\. Because "Support on build plate only" is enabled, .+/) {
            return "Supports may only stand on the build plate, so \(aTotal(of: match.2)) where \(the(match.1)) overhangs got none. Turn it another way up."
        }
        return nil
    }

    // MARK: filament

    /// How much filament a print pulls off the spool: "39.1 ft" or "11.93 m". Weight stays in
    /// grams in both, because that is how a spool is sold and labelled.
    public func filamentLengthText(metres: Double, locale: Locale = .current) -> String {
        self == .imperial
            ? "\((metres / 0.3048).formatted(.number.precision(.fractionLength(1)).locale(locale))) ft"
            : "\(metres.formatted(.number.precision(.fractionLength(2)).locale(locale))) m"
    }

    // MARK: the bed grid

    /// The side of one square of the bed grid, in millimetres: an inch, or 10 mm.
    public var gridSpacing: Double { self == .imperial ? Self.millimetresPerInch : 10 }

    /// What one square of the grid is, for a caption beside it: "1 in squares".
    public var gridCaption: String { self == .imperial ? "1 in squares" : "10 mm squares" }

    /// The same to be read aloud: "1 inch squares".
    public var spokenGridCaption: String { self == .imperial ? "1 inch squares" : "10 millimeter squares" }
}

extension SliceSummary {
    /// "49 min", "2 h 5 min".
    public var timeText: String {
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }

    /// "36.2 g". Grams in both systems.
    public var gramsText: String { String(format: "%.1f g", grams) }

    public var hasSupports: Bool { supports.map { $0 != .off } ?? false }

    /// "4 copies", or `nil` for one.
    public var copiesText: String? { copies.flatMap { $0 > 1 ? "\($0) copies" : nil } }

    /// "with Lid and 2 of Clip", or `nil` when the print is of the design alone.
    public var othersText: String? {
        guard let others, !others.isEmpty else { return nil }
        return "with " + ListFormatter.localizedString(byJoining: others.map { $0.copies == 1 ? $0.name : "\($0.copies) of \($0.name)" })
    }

    /// "3 beds", when the figures are of several prints together.
    public var bedsText: String? { beds.flatMap { $0 > 1 ? "\($0) beds" : nil } }

    /// The print in one line: "49 min · 36.2 g · 39.1 ft", and "· 4 copies" and "· with supports" if
    /// it has them, so that it is plain why the figures went up.
    public func figures(in units: DisplayUnits, locale: Locale = .current) -> String {
        [timeText, gramsText, units.filamentLengthText(metres: metres, locale: locale), copiesText, othersText, bedsText, hasSupports ? "with supports" : nil]
            .compactMap(\.self).joined(separator: " · ")
    }
}

/// A size as the toolkit writes it, found in its text: one or more numbers and one unit.
private struct WrittenSize {
    enum Shape { case one, point, box, range(String) }

    var range: Range<String.Index>
    var shape: Shape
    var numbers: [Double]
    /// 1 for a length, 2 for an area, 3 for a volume.
    var power: Int
    /// The toolkit writes the sign of a change even when it is a plus.
    var hasPlus: [Bool]

    var isBox: Bool { if case .box = shape { true } else { false } }

    private static let number = #"[+-]?\d+(?:\.\d+)?(?:e[+-]?\d+)?"#
    /// 1: a point. 2: a box. 3 and 5: a range, joined by 4. 6: one number. 7: the unit's power.
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?<![\w.])(?:(\(N(?:, N)+\))|(N(?: [x×] N)+)|(N)(\.\.|-)(N)|(N)) mm([23²³])?(?![\w/²³])"#
            .replacingOccurrences(of: "N", with: number))
    private static let numbers = try! NSRegularExpression(pattern: number)

    static func all(in text: String) -> [WrittenSize] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            func group(_ index: Int) -> String? { Range(match.range(at: index), in: text).map { String(text[$0]) } }
            guard let range = Range(match.range, in: text) else { return nil }
            let shape: Shape, written: [String]
            if let list = group(1) ?? group(2) {
                shape = group(1) != nil ? .point : .box
                written = numbers.matches(in: list, range: NSRange(list.startIndex..., in: list)).map { String(list[Range($0.range, in: list)!]) }
            } else if let low = group(3), let joint = group(4), let high = group(5) {
                (shape, written) = (.range(joint), [low, high])
            } else if let one = group(6) {
                (shape, written) = (.one, [one])
            } else {
                return nil
            }
            let power = switch group(7) { case "2", "²": 2; case "3", "³": 3; default: 1 }
            return WrittenSize(range: range, shape: shape, numbers: written.compactMap(Double.init), power: power,
                               hasPlus: written.map { $0.hasPrefix("+") })
        }
    }

    func written(_ figures: [String]) -> String {
        let signed = zip(figures, hasPlus).map { $1 ? "+\($0)" : $0 }
        let unit = [1: "in", 2: "sq in", 3: "cu in"][power]!
        return switch shape {
        case .one: "\(signed[0]) \(unit)"
        case .point: "(\(signed.joined(separator: ", "))) \(unit)"
        case .box: "\(signed.joined(separator: " × ")) \(unit)"
        case .range(let joint): "\(signed.joined(separator: joint)) \(unit)"
        }
    }
}
