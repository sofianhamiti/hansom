import SwiftUI

/// An answer apart from its evidence. The harness ends an answer with the quotes it names ("proven" in harness.rs):
/// [^1] in new ones, [1] in those of before. Only when all of it fits that form is anything taken out.
struct AnswerSources {
    /// What to read and copy.
    let answer: String
    /// Each quote with its page, for when the user asks for it.
    let list: String?

    private static let heading = "\n\n**Exact quotes**\n"
    private static let entry = try! NSRegularExpression(pattern: #"^(\d+)\. (“.*”(?: \(\[[^\]]*\]\(\S+\)\))?)$"#)
    /// Code, which stays as it is, or a number with its space.
    private static let code = #"(?s:(`+)(?!`).*?(?<!`)\1(?!`))"#

    init(_ text: String) {
        guard let parts = Self.parts(text) else { (answer, list) = (text, nil); return }
        (answer, list) = parts
    }

    private static func parts(_ text: String) -> (String, String?)? {
        guard Answer.cells(text) == nil, let at = text.range(of: heading, options: .backwards) else { return nil }
        let body = String(text[..<at.lowerBound])
        var quotes: [String] = []
        for line in text[at.upperBound...].components(separatedBy: "\n") {
            let whole = NSRange(line.startIndex..., in: line)
            guard let m = entry.firstMatch(in: line, range: whole), Int(line[Range(m.range(at: 1), in: line)!]) == quotes.count + 1 else { return nil }
            quotes.append("- " + line[Range(m.range(at: 2), in: line)!])
        }
        // The harness numbers them in the order of the answer: 1 comes first, and none is left out.
        func named(_ sign: String) -> Bool {
            var last = 0
            for m in matches(" \\[\(sign)(\\d{1,4})\\]", body) {
                guard let n = Int(body[Range(m.range(at: 1), in: body)!]), n <= quotes.count else { continue }
                if n > last + 1 { return false }
                last = max(last, n)
            }
            return last == quotes.count
        }
        guard let sign = [#"\^"#, ""].first(where: named) else { return nil }
        let number = " \\[\(sign)(?:\((1...quotes.count).map(String.init).joined(separator: "|")))\\](?!\\()"
        let run = "\(number)(?:(?:,|;| and)?\(number))*"
        let out = NSMutableString(string: body)
        for m in matches("\(code)|(?m:^)\(run) ?| ?\\(\(run)\\)|\(run)", body).reversed() where m.range(at: 1).location == NSNotFound {
            out.deleteCharacters(in: m.range)
        }
        return (out as String, quotes.joined(separator: "\n"))
    }

    private static func matches(_ pattern: String, _ text: String) -> [NSTextCheckingResult] {
        try! NSRegularExpression(pattern: pattern).matches(in: text, range: NSRange(text.startIndex..., in: text))
    }
}

/// The answer, and under it its sources when there are any. They open on a click.
struct SourcedAnswer: View {
    var text: String
    /// Longer than this, it scrolls.
    var most: CGFloat
    /// The answer whose sources are open.
    @Binding var opened: String?

    var body: some View {
        let parts = AnswerSources(text), open = opened == text
        VStack(alignment: .leading, spacing: 8) {
            Answer(text: parts.answer, most: parts.list == nil ? most : open ? most * 0.6 : most - 32)
            if let list = parts.list {
                Button { opened = open ? nil : text } label: {
                    HStack(spacing: 4) {
                        Text("Sources")
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).rotationEffect(.degrees(open ? 90 : 0))
                    }.font(.system(size: 12)).foregroundStyle(Color.hint).frame(height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed")
                if open { Answer(text: list, most: most * 0.4 - 40) }
            }
        }
    }
}
