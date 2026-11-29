import Foundation
import XCTest
@testable import JenaNoteKit

/// 규정 문서의 예시를 실제 엔진에 넣는다. 목록은 `Orthography/*.tsv`(항, 종류, 입력, 기대, 비고)이며
/// 고시 본문에서 뽑아 만든다(`test/맞춤법규정_2026-11-26/build_gosi_corpus.py`).
final class OrthographyRegulationTests: XCTestCase {
    private struct Example {
        let article: String, kind: String, input: String, expected: String
    }

    private func examples(_ name: String) throws -> [Example] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Orthography", withExtension: nil)).appendingPathComponent(name)
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").dropFirst().compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            return fields.count >= 4 ? Example(article: fields[0], kind: fields[1], input: fields[2], expected: fields[3]) : nil
        }
    }

    /// KEEP은 그대로 두고, FIX·FIX-D는 기대대로 고친다. GAP은 알려진 한계라 잘못 바꾸지만 않으면 된다.
    private func verify(_ name: String, minimum: Int) async throws {
        let examples = try examples(name)
        XCTAssertGreaterThanOrEqual(examples.count, minimum, "\(name)을 다 읽지 못했다")
        for example in examples {
            let output = try await KiwiProofreadingEngine.shared.check(example.input)
            let label = "제\(example.article)항 \(example.kind): \(example.input)"
            if example.kind == "GAP" {
                XCTAssertTrue(output == example.input || output == example.expected, "\(label) → \(output)")
            } else {
                XCTAssertEqual(output, example.expected, label)
            }
        }
    }

    /// 한글 맞춤법(문화체육관광부 고시 제2017-12호) 제5~57항과 부록 문장 부호의 예시.
    func testHangeulMatchumbeopExamples() async throws {
        try await verify("hangeul-matchumbeop.tsv", minimum: 2000)
    }

    /// 표준어 규정(문화체육관광부 고시 제2017-13호) 제1부 표준어 사정 원칙 제3~26항의 예시.
    func testPyojuneoGyujeongExamples() async throws {
        try await verify("pyojuneo-gyujeong.tsv", minimum: 1100)
    }

    /// 『한글 맞춤법·표준어 규정 해설』(국립국어원 2018) 본문의 예와 2011~2018년 추가 표준어.
    func testHaeseolExamples() async throws {
        try await verify("haeseol.tsv", minimum: 2000)
    }

    /// 『문장 부호 해설』(국립국어원 2014)의 해설 용례. 부호 둘레와 바른 문장을 건드리지 않아야 한다.
    func testMunjangBuhoExamples() async throws {
        try await verify("munjang-buho.tsv", minimum: 80)
    }

    /// 외래어 표기법(문화체육관광부 고시 제2017-14호)의 한글 표기 용례와 원칙에서 나오는 잘못.
    func testOeraeeoPyogibeopExamples() async throws {
        try await verify("oeraeeo-pyogibeop.tsv", minimum: 900)
    }

    /// 국어의 로마자 표기법(문화체육관광부 고시 제2014-42호) 용례의 한글 표기(지명·인명).
    func testRomajaPyogibeopExamples() async throws {
        try await verify("romaja-pyogibeop.tsv", minimum: 90)
    }

    /// 잘못 띄운 말을 붙이는지(`도망 칠`, `먹 었다`, `그 때`), 바르게 띄운 말은 두는지(`집 안`, `한 번`, `안 되는`).
    func testWronglySpacedWordsAreJoinedAndRightOnesKept() async throws {
        try await verify("spacing.tsv", minimum: 130)
    }

    /// 규정 예시에 없는 일상·소설 문장을 바른 글로 두는지 본다.
    func testEverydaySentencesAreLeftAlone() async throws {
        try await verify("everyday.tsv", minimum: 80)
    }

    /// 표준국어대사전이 비표준어로 안내하는 표기 가운데 바른 표기와 가까운 것(`로보트`, `설농탕`, `해꼬지`).
    func testStandardDictionaryRedirects() async throws {
        try await verify("stdict-redirects.tsv", minimum: 1100)
    }

    /// 고친 낱말의 받침이 달라지면 뒤의 조사도 따라 바뀐다(`로보트가` → `로봇이`, `로보트다` → `로봇이다`).
    func testParticleFollowsTheCorrectedWord() async throws {
        try await verify("particles.tsv", minimum: 20)
    }

    /// 2019년 판 뒤에 사전에 오른 낱말(`안개등`, `사제간`, `가다오다`): 옛 목록으로는 쪼개자고 하던 것들이다.
    func testWordsAddedToTheDictionaryAreKept() async throws {
        try await verify("stdict-additions.tsv", minimum: 40)
    }

    /// 표준국어대사전의 예문: 드문 낱말이 든 바른 문장을 그대로 두는지 본다.
    func testStandardDictionaryExamplesAreLeftAlone() async throws {
        try await verify("stdict-examples.tsv", minimum: 2900)
    }

    /// 사전의 「버릴 표기 → 바른 표기」 줄은 Kiwi가 읽을 수 있어야 하고 앱의 교정표와 같아야 한다.
    func testRegulationDictionariesLoadAndListCorrections() throws {
        let model = try XCTUnwrap(KiwiProofreadingEngine.bundledModelURL())
        let dictionaries = KiwiProofreadingEngine.orthographyDictionaries(beside: model)
        XCTAssertFalse(dictionaries.isEmpty)
        let corrections = KiwiProofreadingEngine.corrections(in: dictionaries)
        XCTAssertEqual(corrections["망서리/VV"], "망설이")
        XCTAssertEqual(corrections["핑게/NNG"], "핑계")
        XCTAssertEqual(corrections["삼춘/NNG"], "삼촌")
        XCTAssertNil(corrections["목거리/NNG"], "바른 말로 등록한 줄은 교정 대상이 아니다")
        XCTAssertTrue(KiwiProofreadingEngine.registeredWords(in: dictionaries).contains("목거리/NNG"))
        // 다른 뜻으로 바른 말이 되는 표기는 버릴 표기로 넣지 않는다.
        for valid in ["가치/NNG", "거치/VV", "장군/NNG", "일군/NNG", "사레/NNG", "수양/NNG", "보통이/NNG", "주초/NNG", "어귀/NNG", "상치/NNG"] {
            XCTAssertNil(corrections[valid], valid)
        }
    }

    func testSpacingLimitsAcceptOnlyRequiredSpaces() {
        func insertable(_ text: String, _ tokens: [(String, String, Int, Int)], words: Set<String> = [], listed: Set<String> = [],
                        particles: Set<String> = []) -> Set<Int> {
            KiwiProofreadingEngine.spacingLimits(tokens.map { ($0.0, $0.1, NSRange(location: $0.2, length: $0.3)) }, in: text,
                                                 isParticle: particles.contains, isListed: listed.contains,
                                                 isWord: { form, _ in words.contains(form) }).insertable
        }
        // `-는지`는 어미이고, 의존 명사 `지`는 `-ㄴ/-은` 뒤에만 온다.
        XCTAssertEqual(insertable("없는지", [("없", "VA", 0, 1), ("는", "ETM", 1, 1), ("지", "NNB", 2, 1)]), [])
        XCTAssertEqual(insertable("떠난지", [("떠나", "VV", 0, 2), ("ᆫ", "ETM", 1, 1), ("지", "NNB", 2, 1)]), [2])
        // 줄어든 `하`(`-다더라`)는 글 속의 자리가 아니다.
        XCTAssertEqual(insertable("먹는다더라", [("먹", "VV", 0, 1), ("는다고", "EC", 1, 2), ("하", "VV", 3, 0), ("더라", "EF", 3, 2)]), [])
        // 명사 뒤에서 Kiwi가 의존 명사로 읽는 꼬리는 접미사일 수 있다. 접미사가 아닌 것만 가른다.
        XCTAssertEqual(insertable("기미년", [("기미", "NNG", 0, 2), ("년", "NNB", 2, 1)]), [])
        XCTAssertEqual(insertable("회의중", [("회의", "NNG", 0, 2), ("중", "NNB", 2, 1)]), [2])
        // 조사와 합쳐 조사가 되는 꼬리(`에서`)는 동사로 읽혀도 가르지 않는다.
        XCTAssertEqual(insertable("선두에서", [("선두", "NNG", 0, 2), ("에", "JKB", 2, 1), ("서", "VV", 3, 1), ("어", "EC", 3, 1)], particles: ["에서"]), [])
        // 대사전에 오른 낱말 안쪽은 가르지 않는다. 단위 명사는 예외다(`한개`는 다른 낱말이기도 하다).
        XCTAssertEqual(insertable("한나절은", [("한", "MM", 0, 1), ("나절", "NNB", 1, 2), ("은", "JX", 3, 1)], listed: ["한나절"]), [])
        XCTAssertEqual(insertable("한개", [("한", "MM", 0, 1), ("개", "NNB", 1, 1)], listed: ["한개"]), [1])
        // 제2항: 조사 뒤에서 새 단어가 시작한다.
        XCTAssertEqual(insertable("학교에갔다", [("학교", "NNG", 0, 2), ("에", "JKB", 2, 1), ("가", "VV", 3, 1), ("았", "EP", 3, 1), ("다", "EF", 4, 1)]), [3])
        // 제42항: 관형사형 뒤 의존 명사.
        XCTAssertEqual(insertable("할수", [("하", "VV", 0, 1), ("ᆯ", "ETM", 0, 1), ("수", "NNB", 1, 1)]), [1])
        // 단어 + 단어, 관형사형 + 명사는 합성어일 수 있어 그대로 둔다.
        XCTAssertEqual(insertable("사고방식", [("사고", "NNG", 0, 2), ("방식", "NNG", 2, 2)]), [])
        XCTAssertEqual(insertable("거센소리", [("거세", "VA", 0, 2), ("ᆫ", "ETM", 1, 1), ("소리", "NNG", 2, 2)]), [])
        // 붙인 꼴이 사전에 있는 말이면 가르지 않는다.
        XCTAssertEqual(insertable("이중", [("이", "MM", 0, 1), ("중", "NNB", 1, 1)], words: ["이중"]), [])
        XCTAssertEqual(insertable("이중", [("이", "MM", 0, 1), ("중", "NNB", 1, 1)]), [1])
        // 제43항: 고유어 수 뒤 단위는 띄우고, 한자어 수·숫자 뒤와 시각은 붙여 쓸 수 있다.
        XCTAssertEqual(insertable("열살", [("열", "NR", 0, 1), ("살", "NNB", 1, 1)]), [1])
        XCTAssertEqual(insertable("삼학년", [("삼", "NR", 0, 1), ("학년", "NNG", 1, 2)]), [])
        XCTAssertEqual(insertable("10개", [("10", "SN", 0, 2), ("개", "NNB", 2, 1)]), [])
        XCTAssertEqual(insertable("두시", [("두", "MM", 0, 1), ("시", "NNB", 1, 1)]), [])
        // 해설: 성 한 글자 뒤 `군`도 같고, 조사 뒤 `요`와 어미 뒤 `그래`는 조사다.
        XCTAssertEqual(insertable("김군", [("김", "NNP", 0, 1), ("군", "NNB", 1, 1)]), [])
        XCTAssertEqual(insertable("날씨는요", [("날씨", "NNG", 0, 2), ("는", "JX", 2, 1), ("요", "MM", 3, 1)]), [])
        XCTAssertEqual(insertable("맑군그래", [("맑", "VA", 0, 1), ("군", "EC", 1, 1), ("그래", "IC", 2, 2)]), [])
        // 해설: `안`·`못`은 앞의 부사에 붙여 쓰지 않는다.
        XCTAssertEqual(insertable("잘안 와", [("잘", "MAG", 0, 1), ("안", "MAG", 1, 1), ("오", "VV", 3, 1), ("아", "EF", 3, 1)]), [1])
        // 제46항: 단음절어가 셋 이상 이어지면 붙여 쓸 수 있다.
        XCTAssertEqual(insertable("좀더 큰것", [("좀", "MAG", 0, 1), ("더", "MAG", 1, 1), ("크", "VA", 3, 1), ("ᆫ", "ETM", 3, 1), ("것", "NNB", 4, 1)]), [])
        // 제47항: 올듯하다는 허용, 조사가 끼면 띄운다(공백 규칙이 맡는다).
        XCTAssertEqual(insertable("올듯하다", [("오", "VV", 0, 1), ("ᆯ", "ETM", 0, 1), ("듯", "NNB", 1, 1), ("하", "XSA", 2, 1), ("다", "EF", 3, 1)]), [])
        // 제48항: 성명 뒤 호칭은 띄우고, 성 한 글자 뒤 `씨`는 뜻에 따라 갈린다.
        XCTAssertEqual(insertable("채영신씨", [("채영신", "NNP", 0, 3), ("씨", "NNB", 3, 1)]), [3])
        XCTAssertEqual(insertable("박씨", [("박", "NNP", 0, 1), ("씨", "NNB", 1, 1)]), [])
    }

    func testSpacedPiecesJoinOnlyWhenTheSpacedFormCannotStand() {
        let words: Set<String> = ["도망치/VV", "생각나/VV", "돌아가/VV", "그때/NNG", "눈앞/NNG", "조용히/MAG", "어느새/MAG",
                                  "만나/VV", "되어가/VV", "종결어미/NNG", "이외/NNG", "한번/NNG", "좀더/MAG", "집안/NNG", "안되/VV", "과일/NNG",
                                  "걷어올리/VV", "남하/VV", "각처/NNG", "뜻있/VA"]
        func joins(_ previous: (String, String), _ written: String, _ next: (String, String)) -> Bool {
            KiwiProofreadingEngine.formsOneWord(previous: previous, written: written, next: next) { words.contains("\($0)/\($1)") }
        }
        // 조사 없이 띄운 명사 + 동사, `-아/-어` + 동사, 지시 관형사 + 그에만 붙는 명사, 짧은 명사 + 앞·속·밖, 어근 + 히.
        XCTAssertTrue(joins(("도망", "NNG"), "도망", ("치", "VV")))
        XCTAssertTrue(joins(("생각", "NNG"), "생각", ("나", "VV")))
        XCTAssertTrue(joins(("아", "EC"), "돌아", ("가", "VV")))
        XCTAssertTrue(joins(("그", "MM"), "그", ("때", "NNG")))
        XCTAssertTrue(joins(("눈", "NNG"), "눈", ("앞", "NNG")))
        XCTAssertTrue(joins(("조용", "XR"), "조용", ("히", "NNG")))
        XCTAssertTrue(joins(("어느", "MM"), "어느", ("새", "NNG")))
        // 붙인 꼴이 사전에 있어도 띄운 꼴이 성립하면 두는 것.
        XCTAssertFalse(joins(("만", "JX"), "놀아만", ("나", "VV")), "조사 뒤")
        XCTAssertFalse(joins(("어", "EC"), "되어", ("가", "VX")), "보조 용언은 띄어 씀이 원칙")
        XCTAssertFalse(joins(("종결", "NNG"), "종결", ("어미", "NNG")), "명사 + 명사")
        XCTAssertFalse(joins(("이", "MM"), "이", ("외", "NNB")), "이 외에도")
        XCTAssertFalse(joins(("한", "MM"), "한", ("번", "NNB")), "수 관형사")
        XCTAssertFalse(joins(("좀", "MAG"), "좀", ("더", "MAG")))
        XCTAssertFalse(joins(("집", "NNG"), "집", ("안", "NNG")), "집 안과 집안은 다른 말")
        XCTAssertFalse(joins(("안", "MAG"), "안", ("되", "VV")), "안 되다와 안되다는 뜻이 다르다")
        XCTAssertFalse(joins(("과", "JC"), "월과", ("일", "NNG")))
        XCTAssertFalse(joins(("10", "SN"), "", ("개", "NNB")), "숫자 뒤 단위는 띄어도 된다")
        XCTAssertFalse(joins(("어", "EC"), "걷어", ("올리", "VV")), "두 동사로도 쓴다: 소매를 걷어 올리다")
        XCTAssertFalse(joins(("남", "NNG"), "남", ("하", "VV")), "남 하는 대로")
        XCTAssertFalse(joins(("뜻", "NNG"), "뜻", ("있", "VA")), "뜻(이) 있는")
        XCTAssertFalse(joins(("각", "MM"), "각", ("처", "NNG")), "관형사 + 명사")
        XCTAssertFalse(KiwiProofreadingEngine.formsOneWord(previous: ("도망", "NNG"), written: "도망", next: ("치", "VV"), modified: true) { words.contains("\($0)/\($1)") },
                       "꾸미는 말이 있는 명사는 동사의 목적어다")
        // 어미는 어간 뒤에만, `밖에`는 부정 서술어가 있을 때만 붙인다.
        XCTAssertTrue(KiwiProofreadingEngine.attachesAcrossSpace("었", "EP", after: "VV"))
        XCTAssertFalse(KiwiProofreadingEngine.attachesAcrossSpace("음", "ETN", after: "ETM"))
        XCTAssertTrue(KiwiProofreadingEngine.attachesAcrossSpace("밖에", "JX", after: "NNB", negated: true))
        XCTAssertFalse(KiwiProofreadingEngine.attachesAcrossSpace("밖에", "JX", after: "NNG", negated: false))
        // 조사는 체언이나 다른 조사 뒤에만, `하다`는 꾸미는 말이 없는 명사에만 붙인다.
        XCTAssertFalse(KiwiProofreadingEngine.attachesAcrossSpace("와", "JC", after: "MAG"), "드디어 와")
        XCTAssertTrue(KiwiProofreadingEngine.attachesAcrossSpace("하", "XSV", after: "NNG"))
        XCTAssertFalse(KiwiProofreadingEngine.attachesAcrossSpace("하", "XSV", after: "NNG", modified: true), "거지 취급 하였다")
    }

    func testDictionaryWordsAreRecognizedInConjugatedForms() {
        let listed: Set<String> = ["한나절", "먹고살다", "두두룩하다", "핼끔거리다", "게접스럽다", "삿되다", "끔적끔적하다"]
        func prefixes(_ word: String) -> [Int] { KiwiProofreadingEngine.listedPrefixes(of: word, isListed: listed.contains) }
        XCTAssertEqual(prefixes("한나절은"), [3])
        XCTAssertEqual(prefixes("먹고사는"), [3], "ㄹ 탈락")
        XCTAssertEqual(prefixes("두두룩한"), [4], "어미가 받침으로 붙은 꼴")
        XCTAssertEqual(prefixes("핼끔거렸다"), [4], "ㅣ + 어 → ㅕ")
        XCTAssertEqual(prefixes("게접스러운"), [5], "ㅂ 불규칙")
        XCTAssertEqual(prefixes("끔적끔적했다"), [5], "하여 → 해")
        XCTAssertEqual(prefixes("삿된"), [2])
        XCTAssertEqual(prefixes("학교에갔다"), [])
        let text = "문인을 통매하였다" as NSString
        XCTAssertTrue(KiwiProofreadingEngine.isInsideListedWord(6, in: text, isListed: ["통매하다"].contains))
        XCTAssertFalse(KiwiProofreadingEngine.isInsideListedWord(4, in: text, isListed: ["통매하다"].contains), "낱말의 첫머리는 안쪽이 아니다")
    }

    func testStandardDictionaryFindsSortedLines() {
        let data = Data(["가", "나다", "다람쥐", "힣"].sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }.joined(separator: "\n").appending("\n").utf8)
        for word in ["가", "나다", "다람쥐", "힣"] { XCTAssertTrue(StandardDictionary.contains(word, in: data), word) }
        for word in ["", "나", "다람", "다람쥐들", "하"] { XCTAssertFalse(StandardDictionary.contains(word, in: data), word) }
    }

    func testPunctuationKeepsTheWritersSpacing() {
        let tokens = [("민수", "NNP", 0, 2), ("·", "SP", 2, 1), ("영희", "NNP", 3, 2)].map { ($0.0, $0.1, NSRange(location: $0.2, length: $0.3)) }
        let limits = KiwiProofreadingEngine.spacingLimits(tokens, in: "민수·영희")
        XCTAssertEqual(limits.frozen, [2, 3])
        XCTAssertEqual(KiwiProofreadingEngine.preserveProtectedSpacing(source: "민수·영희", candidate: "민수· 영희", protected: [],
                                                                       insertableAt: limits.insertable, frozenAt: limits.frozen), "민수·영희")
    }

    func testLoanwordEditsFollowTheTranscriptionPrinciples() {
        let known: Set<String> = ["커피숍", "주스", "플래시", "리더십", "옐로", "조", "주리"]
        func edits(_ form: String, _ tag: String, unknown: Bool = false) -> [String] {
            KiwiProofreadingEngine.loanwordEdits([(form, tag, NSRange(location: 0, length: (form as NSString).length))],
                                                 unknown: unknown ? [0] : [], in: form, isWord: known.contains, isLoanword: known.contains).map(\.text)
        }
        // 제1장 제3항: 받침은 ㄱㄴㄹㅁㅂㅅㅇ만. Kiwi가 모르는 말일 때만 본다.
        XCTAssertEqual(edits("커피숖", "NNP", unknown: true), ["커피숍"])
        XCTAssertEqual(edits("커피숖", "NNG"), [])
        // 제3장 제1절: ㅈ·ㅊ 뒤 이중 모음, 어말 쉬·쉽, 오우.
        XCTAssertEqual(edits("쥬스", "NNG"), ["주스"])
        XCTAssertEqual(edits("플래쉬", "NNP"), ["플래시"])
        XCTAssertEqual(edits("리더쉽", "NNG"), ["리더십"])
        XCTAssertEqual(edits("옐로우", "NNG"), ["옐로"])
        // 이름은 두고(쥬리), 짧은 말의 `오우`는 다른 낱말이며(조우), 고친 꼴이 사전에 없으면 고치지 않는다.
        XCTAssertEqual(edits("쥬리", "NNP"), [])
        XCTAssertEqual(edits("조우", "NNG"), [])
        XCTAssertEqual(edits("쥬라기", "NNG"), [])
    }

    func testEndingAndInitialSoundEdits() {
        func tokens(_ list: [(String, String, Int, Int)]) -> [(form: String, tag: String, range: NSRange)] {
            list.map { ($0.0, $0.1, NSRange(location: $0.2, length: $0.3)) }
        }
        // 제11항 다만: 모음·ㄴ 뒤는 열·율, 그 밖의 받침 뒤는 률.
        XCTAssertEqual(KiwiProofreadingEngine.liquidInitialEdits(tokens([("비률", "NNG", 0, 2)]), in: "비률").map(\.text), ["율"])
        XCTAssertEqual(KiwiProofreadingEngine.liquidInitialEdits(tokens([("합격", "NNG", 0, 2), ("율", "XSN", 2, 1)]), in: "합격율").map(\.text), ["률"])
        XCTAssertEqual(KiwiProofreadingEngine.liquidInitialEdits(tokens([("법률", "NNG", 0, 2)]), in: "법률").map(\.text), [])
        XCTAssertEqual(KiwiProofreadingEngine.liquidInitialEdits(tokens([("정열", "NNG", 0, 2)]), in: "정열").map(\.text), [])
        // 제34항: ㅏ·ㅓ 어간은 반드시 준다. ㅅ 불규칙(나아)과 ㅐ 어간(개어)은 대상이 아니다.
        XCTAssertTrue(KiwiProofreadingEngine.hasUncontractedEnding(tokens([("가", "VV", 0, 1), ("았", "EP", 1, 1), ("다", "EF", 2, 1)]), in: "가았다"))
        XCTAssertFalse(KiwiProofreadingEngine.hasUncontractedEnding(tokens([("가", "VV", 0, 1), ("았", "EP", 0, 1), ("다", "EF", 1, 1)]), in: "갔다"))
        XCTAssertFalse(KiwiProofreadingEngine.hasUncontractedEnding(tokens([("나", "VV", 0, 1), ("아도", "EC", 1, 2)]), in: "나아도"))
        XCTAssertFalse(KiwiProofreadingEngine.hasUncontractedEnding(tokens([("개", "VV", 0, 1), ("어", "EC", 1, 1)]), in: "개어"))
        // 제35항 해설: ㅗ 어간 가운데 `오다`만 반드시 준다(`보아`는 그대로).
        XCTAssertTrue(KiwiProofreadingEngine.hasUncontractedEnding(tokens([("오", "VV", 0, 1), ("았", "EP", 1, 1), ("다", "EF", 2, 1)]), in: "오았다"))
        XCTAssertFalse(KiwiProofreadingEngine.hasUncontractedEnding(tokens([("보", "VV", 0, 1), ("았", "EP", 1, 1), ("다", "EF", 2, 1)]), in: "보았다"))
        // 제56항: 되풀이한 -던지는 -든지, 하나뿐인 -던지는 뜻에 달렸다.
        let pair = tokens([("가", "VV", 0, 1), ("던지", "EC", 1, 2), ("오", "VV", 4, 1), ("던지", "EC", 5, 2)])
        XCTAssertEqual(KiwiProofreadingEngine.endingEdits(pair, in: "가던지 오던지").map(\.text), ["든", "든"])
        XCTAssertEqual(KiwiProofreadingEngine.endingEdits(Array(pair.prefix(2)), in: "가던지").map(\.text), [])
    }
}
