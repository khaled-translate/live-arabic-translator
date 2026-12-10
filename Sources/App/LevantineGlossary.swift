import Foundation

/// A small, conservative pass that makes Apple's Modern Standard Arabic output sound more like
/// the Levantine Arabic Khaled actually speaks. It is a phrase map, not a dialect model.
public enum LevantineGlossary {
    public static let replacements: [(from: String, to: String)] = [
        ("ماذا تفعل", "شو بتعمل"),
        ("ماذا تريد", "شو بدك"),
        ("لماذا", "ليش"),
        ("كيف حالك", "كيفك"),
        ("لا أعرف", "ما بعرف"),
        ("لا أريد", "ما بدي"),
        ("أريد أن", "بدي"),
        ("الآن", "هلق"),
        ("حسناً", "طيب"),
        ("حسنا", "طيب"),
        ("جيد جداً", "منيح كتير"),
        ("كثيراً", "كتير"),
        ("جداً", "كتير"),
        ("أيضاً", "كمان"),
        ("فقط", "بس"),
        ("هكذا", "هيك"),
        ("أين", "وين"),
        ("متى", "إيمتى"),
        ("شيء", "شي")
    ]

    public static func apply(to text: String) -> String {
        var result = text
        for pair in replacements where result.contains(pair.from) {
            result = result.replacingOccurrences(of: pair.from, with: pair.to)
        }
        return collapseWhitespace(result)
    }

    private static func collapseWhitespace(_ text: String) -> String {
        let parts = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
        return parts.joined(separator: " ")
    }
}
