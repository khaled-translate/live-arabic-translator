import Foundation

/// A small, conservative pass that makes Apple's Modern Standard Arabic output sound more like
/// the Levantine Arabic Khaled actually speaks. It is a phrase map, not a dialect model.
///
/// Matching works on whole words, so "لماذا" is never rewritten from inside "ماذا تفعل".
public enum LevantineGlossary {
    /// Longest phrases first, so a two-word phrase wins over a single word inside it.
    static let phrasePairs: [(from: [String], to: String)] = {
        let raw: [(String, String)] = [
            ("ماذا تفعل", "شو بتعمل"),
            ("ماذا تريد", "شو بدك"),
            ("جيد جداً", "منيح كتير"),
            ("كيف حالك", "كيفك"),
            ("لا أعرف", "ما بعرف"),
            ("لا أريد", "ما بدي"),
            ("أريد أن", "بدي"),
            ("لماذا", "ليش"),
            ("الآن", "هلق"),
            ("حسناً", "طيب"),
            ("حسنا", "طيب"),
            ("كثيراً", "كتير"),
            ("جداً", "كتير"),
            ("أيضاً", "كمان"),
            ("فقط", "بس"),
            ("هكذا", "هيك"),
            ("أين", "وين"),
            ("متى", "إيمتى"),
            ("شيء", "شي")
        ]
        return raw
            .map { (from: $0.0.split(separator: " ").map(String.init), to: $0.1) }
            .sorted { $0.from.count > $1.from.count }
    }()

    public static func apply(to text: String) -> String {
        let tokens = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init)
        guard !tokens.isEmpty else { return "" }

        var output: [String] = []
        var index = 0

        while index < tokens.count {
            var replaced = false
            for pair in phrasePairs where pair.from.count <= tokens.count - index {
                let slice = Array(tokens[index..<(index + pair.from.count)])
                if slice == pair.from {
                    output.append(pair.to)
                    index += pair.from.count
                    replaced = true
                    break
                }
            }
            if !replaced {
                output.append(tokens[index])
                index += 1
            }
        }

        return output.joined(separator: " ")
    }
}
