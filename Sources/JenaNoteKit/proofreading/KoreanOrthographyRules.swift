import Foundation

/// Narrow spelling rules, not a context-aware grammar checker. Suggestions still require approval.
enum KoreanOrthographyRules {
    private struct Rule {
        let regex: NSRegularExpression
        let replacement: String
        init(_ pattern: String, _ replacement: String) {
            self.regex = try! NSRegularExpression(pattern: pattern)
            self.replacement = replacement
        }
    }
    // Bound noun replacements to a complete word or an explicit Korean particle/ending.
    private static let start = #"(?<![\p{L}\p{N}_])"#
    private static let end = #"(?![\p{L}\p{N}_])"#
    private static let particles = #"(에(?:는|도|서)?|은|는|이|가|을|를|의|도|만|부터|까지|이나|이면|이다|이야|입니다)?"#
    /// Every Hangul syllable whose final consonant is ㄹ, except `껄` itself (`껄껄 웃다`).
    private static let rieulFinalSyllables = String(String.UnicodeScalarView((0..<399).compactMap { Unicode.Scalar(0xAC00 + $0 * 28 + 8) })).replacingOccurrences(of: "껄", with: "")
    private static let rules = [
        Rule(start + "오랫만" + particles + end, "오랜만$1"),
        Rule(start + "몇 ?일" + particles + end, "며칠$1"),
        Rule(start + "않 ?되요" + end, "안 돼요"),
        // 제40항 붙임 1: `않-` is `아니하-`. Before `되다` the word is the adverb `안` (`않된다` → `안 된다`).
        Rule(start + "않 ?(되|된|됩|돼|됐|될|됨)", "안 $1"),
        Rule(start + "되요" + end, "돼요"),
        Rule(start + "안되요" + end, "안 돼요"),
        // `됬` is never a standard syllable: 되었 contracts to 됐 (제35항 붙임 2).
        Rule("됬", "됐"),
        // 제53항: the ending `-ㄹ걸` is written with a plain ㄱ (`그럴껄` → `그럴걸`).
        Rule("([" + rieulFinalSyllables + "])껄(요)?" + end, "$1걸$2"),
        // 제53항: the rest of the listed endings (`갈꺼나`, `옳을쎄`, `볼쎄라`, `죽을찌언정`, `그러할찐대`, `아니올씨다`).
        Rule("([" + rieulFinalSyllables + "])꺼나" + end, "$1거나"),
        // `눈에 띄다` (to catch the eye) is `뜨이다`; `띠다` is to wear or to show (`미소를 띠다`).
        Rule("눈에 (잘 |안 |확 )?띠(는|다|었|어|고|게|지|니|면|네)", "눈에 $1띄$2"),
        Rule("눈에 (잘 |안 |확 )?띤" + end, "눈에 $1띈"),
        // `글쎄` is a word of its own.
        Rule("(?!(?<![가-힣])글쎄)([" + rieulFinalSyllables + "])쎄(라)?" + end, "$1세$2"),
        Rule("([" + rieulFinalSyllables + "])찌(니라|라도|어다|언정)" + end, "$1지$2"),
        Rule("([" + rieulFinalSyllables + "])찐(대|저)" + end, "$1진$2"),
        Rule("올씨다" + end, "올시다"),
        // 제35항 붙임 2: `되어`가 줄면 `돼`다. `되서·되야·되도`는 `돼서·돼야·돼도`, 문장을 끝내는 `되`는 `돼`이고,
        // 자음 어미 앞은 줄지 않은 `되`다(`돼고·돼는·돼면`). `돼지`는 낱말이라 건드리지 않는다. `뵈다`도 같다.
        Rule("되(서|야)", "돼$1"),
        Rule("되도" + end, "돼도"),
        Rule("되(?=[.!?])", "돼"),
        Rule("돼(고|는|면|며|므로|기|니|자|다|던|든|겠|게)", "되$1"),
        Rule("됀", "된"), Rule("됄", "될"), Rule("됌", "됨"),
        Rule("뵈요", "봬요"), Rule("뵜", "뵀"),
        // 제18항 4: `담그다·잠그다`는 `담가·잠가`로 활용한다(`담궈·잠궜다`).
        Rule("(잠|담)궈", "$1가"), Rule("(잠|담)궜", "$1갔"),
        // 제39항 해설: `-잖-·-찮-`을 `쟎·챦`으로 적지 않는다.
        Rule("쟎", "잖"), Rule("챦", "찮"),
        // 제40항 해설: 어간의 ㅎ은 받침으로 적는다(`이렇든`). `아뭏든·하옇든`은 사전이 맡는다.
        Rule(start + "(이|저|그)러튼", "$1렇든"), Rule(start + "어떠튼", "어떻든"),
        Rule(start + "눈꼽" + particles + end, "눈곱$1"),
        Rule(start + "머릿말" + particles + end, "머리말$1"),
        Rule(start + "웬지" + end, "왠지"),
        // `아무것` is one word; Kiwi's spacing model leaves `아무 것` alone.
        Rule(start + "아무 것", "아무것"),
        // 표준어 규정 제26항 해설: `아니다` takes `-에요/-어요`, so `아니예요·아니여요` are wrong.
        Rule(start + "아니예요", "아니에요"),
        Rule(start + "아니여요", "아니어요"),
        Rule(start + "할께요" + end, "할게요")
    ]

    static func correct(_ text: String, excluding protected: [NSRange] = []) -> String {
        // Gather against the original string so protected ranges remain valid after replacement.
        var edits: [(NSRange, String)] = []
        for rule in rules {
            for match in rule.regex.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)) {
                guard !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                      !edits.contains(where: { NSIntersectionRange($0.0, match.range).length > 0 }) else { continue }
                edits.append((match.range, rule.regex.replacementString(for: match, in: text, offset: 0, template: rule.replacement)))
            }
        }
        let output = NSMutableString(string: text)
        for (range, replacement) in edits.sorted(by: { $0.0.location > $1.0.location }) {
            output.replaceCharacters(in: range, with: replacement)
        }
        return output as String
    }
}
