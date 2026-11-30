import Foundation
import Kiwi

/// All native handles are owned by the serial worker; model loading never blocks AppKit.
final class KiwiProofreadingEngine: @unchecked Sendable {
    static let shared = KiwiProofreadingEngine()
    private let worker = DispatchQueue(label: "com.jenalab.jenanote.proofreading", qos: .userInitiated)
    private let modelURL: @Sendable () -> URL?
    private var handle: OpaquePointer?
    private var typos: OpaquePointer?
    private var blocklist: OpaquePointer?
    /// `버릴 표기/품사` → 바른 표기, read from the regulation dictionaries.
    private var corrections: [String: String] = [:]
    /// `형태/품사` of the standard words the regulation dictionaries register.
    private var registered: Set<String> = []
    /// Headwords of the 표준국어대사전, to confirm that a joined or corrected form is a word.
    private var standard: StandardDictionary?

    init(modelURL: @escaping @Sendable () -> URL? = { KiwiProofreadingEngine.bundledModelURL() }) {
        self.modelURL = modelURL
    }

    deinit {
        if let typos { kiwi_prepared_typo_close(typos) }
        if let blocklist { kiwi_morphset_close(blocklist) }
        if let handle { kiwi_close(handle) }
    }

    static func bundledModelURL() -> URL? {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("KiwiModel"),
           FileManager.default.fileExists(atPath: url.appendingPathComponent("cong.mdl").path) {
            return url
        }
        if Bundle.main.bundleURL.pathExtension == "app" { return nil }
        return Bundle.module.url(forResource: "KiwiModel", withExtension: nil)
    }

    func prewarm() {
        worker.async { [self] in _ = try? load() }
    }

    func check(_ text: String) async throws -> String {
        try Task.checkCancellation()
        let corrected: String = try await withCheckedThrowingContinuation { continuation in
            worker.async { [self] in
                do {
                    let handle = try load()
                    continuation.resume(returning: try correct(text, handle: handle))
                } catch { continuation.resume(throwing: error) }
            }
        }
        try Task.checkCancellation()
        return corrected
    }

    private func load() throws -> OpaquePointer {
        if let handle { return handle }
        guard let url = modelURL() else { throw AIError(message: L10n.tr("proof.modelMissing")) }
        // Keep original allomorphs and exclude typo.dict: that dictionary accepts misspellings
        // as ordinary forms, preventing correction candidates from being identified.
        let options = Int32(KIWI_BUILD_LOAD_DEFAULT_DICT | KIWI_BUILD_LOAD_MULTI_DICT)
        // The regulation dictionaries ship beside the model. A missing or malformed one is a packaging
        // error, not a reason to proofread silently without the rules.
        let dictionaries = Self.orthographyDictionaries(beside: url)
        guard !dictionaries.isEmpty, let listed = StandardDictionary(folder: dictionaries[0].deletingLastPathComponent()),
              let builder = kiwi_builder_init(url.path, 1, options, 0) else {
            throw AIError(message: L10n.tr("proof.engineFailed"))
        }
        defer { kiwi_builder_close(builder) }
        var added = Set<String>()
        for dictionary in dictionaries {
            guard let words = Self.load(dictionary, into: builder) else { throw AIError(message: L10n.tr("proof.engineFailed")) }
            added.formUnion(words)
        }
        guard let loaded = kiwi_builder_build(builder, nil, 0) else {
            throw AIError(message: L10n.tr("proof.engineFailed"))
        }
        guard let prepared = Self.prepareTypos(), let blocked = Self.blocklist(for: loaded) else {
            kiwi_close(loaded)
            throw AIError(message: L10n.tr("proof.engineFailed"))
        }
        handle = loaded
        typos = prepared
        blocklist = blocked
        corrections = Self.corrections(in: dictionaries)
        registered = added
        standard = listed
        return loaded
    }

    /// Words and discarded spellings taken from the orthography regulations, in Kiwi's dictionary format.
    static func orthographyDictionaries(beside model: URL) -> [URL] {
        let folder = model.deletingLastPathComponent().appendingPathComponent("Orthography")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "dict" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func hasFinalConsonant(_ text: String) -> Bool {
        guard let last = text.unicodeScalars.last?.value, (0xAC00...0xD7A3).contains(last) else { return false }
        return (last - 0xAC00) % 28 != 0
    }

    /// Reads a regulation dictionary into the builder and returns the words it had to register (`형태/품사`).
    ///
    /// Kiwi's own loader is not used because registering a word Kiwi already knows adds a second copy without
    /// usage statistics (it only skips a copy with the same statistics id). A discarded spelling is therefore
    /// attached to Kiwi's own entry for the standard word, and the standard word is registered only when Kiwi
    /// lacks it. `nil` means a malformed line.
    static let discardedSpellingBonus: Float = 3
    static func load(_ dictionary: URL, into builder: OpaquePointer) -> Set<String>? {
        guard let text = try? String(contentsOf: dictionary, encoding: .utf8) else { return nil }
        var added = Set<String>()
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t").map(String.init)
            guard fields.count >= 2 else { return nil }
            let score = fields.count > 2 ? Float(fields[2]) ?? 0 : 0
            if fields[1].contains(" + ") {
                // `누레 \t 누렇/VA-I + 어/EC`: a form analyzed as given.
                let parts = fields[1].components(separatedBy: " + ").map { $0.split(separator: "/", maxSplits: 1).map(String.init) }
                guard parts.allSatisfy({ $0.count == 2 }) else { return nil }
                var morphs = parts.map { strdup($0[0]) }, tags = parts.map { strdup($0[1]) }
                defer { (morphs + tags).forEach { free($0) } }
                let result = morphs.withUnsafeMutableBufferPointer { morphs in
                    tags.withUnsafeMutableBufferPointer { tags in
                        morphs.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: morphs.count) { morphPointers in
                            tags.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: tags.count) { tagPointers in
                                kiwi_builder_add_pre_analyzed_word(builder, fields[0], Int32(parts.count), morphPointers, tagPointers, score, nil)
                            }
                        }
                    }
                }
                guard result == 0 else { return nil }
            } else if let slash = fields[1].lastIndex(of: "/") {
                let (standard, tag) = (String(fields[1][..<slash]), String(fields[1][fields[1].index(after: slash)...]))
                // A discarded spelling is not a word in any other sense, so reading it whole is preferred to
                // cutting it into pieces that happen to be words (`객적다` → 객 + 적다).
                // The spellings taken from the dictionary by rule (`stdict-`) get no such preference.
                let score = score + (dictionary.lastPathComponent.hasPrefix("stdict-") ? 0 : Self.discardedSpellingBonus)
                kiwi_clear_error()
                if kiwi_builder_add_alias_word(builder, fields[0], tag, score, standard) != 0,
                   kiwi_error().map({ String(cString: $0).contains("cannot find") }) == true {
                    kiwi_clear_error()
                    _ = kiwi_builder_add_word(builder, standard, tag, 0)
                    added.insert("\(standard)/\(tag)")
                    guard kiwi_builder_add_alias_word(builder, fields[0], tag, score, standard) == 0 else { return nil }
                }
            } else {
                _ = kiwi_builder_add_word(builder, fields[0], fields[1], score)
                added.insert("\(fields[0])/\(fields[1])")
            }
        }
        kiwi_clear_error()
        return added
    }

    /// A `형태 \t 품사` line registers a standard word: `["목거리/NNG"]`.
    static func registeredWords(in dictionaries: [URL]) -> Set<String> {
        var words = Set<String>()
        for url in dictionaries {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") where !line.hasPrefix("#") {
                let fields = line.split(separator: "\t")
                if fields.count >= 2, !fields[1].contains("/") { words.insert("\(fields[0])/\(fields[1])") }
            }
        }
        return words
    }

    /// A `버릴 표기 \t 바른 표기/품사` line makes Kiwi read the discarded spelling as the standard word.
    /// The same line tells the app what to suggest: `["망서리/VV": "망설이"]`.
    static func corrections(in dictionaries: [URL]) -> [String: String] {
        var table: [String: String] = [:]
        for url in dictionaries {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") where !line.hasPrefix("#") {
                let fields = line.split(separator: "\t")
                guard fields.count >= 2, !fields[1].contains(" "), let slash = fields[1].lastIndex(of: "/") else { continue }
                table["\(fields[0])/\(fields[1][fields[1].index(after: slash)...])"] = String(fields[1][..<slash])
            }
        }
        return table
    }

    /// Kiwi's default typo set lists confusable spellings in both directions so that noisy text can still
    /// be analyzed. Used for suggestions it trades one correct word for another (`이에` → `위에`,
    /// `용언은` → `용어는`, `앞말` → `암말`, `맞히다` ↔ `맞추다`). This set keeps only the misspellings an
    /// orthography rule names, in the direction of the error:
    /// - vowels that sound alike: ㅐ/ㅔ, ㅖ → ㅔ (제8항), ㅢ → ㅣ after a consonant (제9항), ㅙ/ㅚ/ㅞ (제35항)
    /// - final consonants: ㅅ for ㅆ (`갓다`), simplified clusters (`일따` for `읽다`)
    /// - tensing after ㄱ·ㅂ (제5항 다만: `국쑤`), palatalization (제6항: `구지`), `안`/`않`
    /// - 제53항: `-ㄹ지·-ㄹ수록·-ㄹ게` endings written with a tense consonant (`올찌`)
    /// - a final consonant carried over to the next syllable (제23·24항: `오뚜기`, `깜짜기다`), never the
    ///   reverse, which reads `용어는` into a correct `용언은`
    /// - `ㅟ어` contracted to ㅕ (`사겨` for `사귀어`)
    /// Left out: words told apart by meaning (제57항 `맞추다/맞히다`, `받치다/바치다`, `-던/-든`, `때/데`),
    /// nasalization (`앞말/암말`), `이` read as `의`·`위`, and `ㅣ어`/`ㅕ`, both correct (제36항 `피어/펴`).
    /// The cost weight stays at Kiwi's default: raising it lost corrections without removing false ones.
    private static let typoRules: [(original: [String], misspelled: [String], cost: Float, condition: Int32)] = {
        let none: Int32 = 0, vowel: Int32 = 2, applosive: Int32 = 8
        var rules: [(original: [String], misspelled: [String], cost: Float, condition: Int32)] = [
            (["ㅐ", "ㅔ"], ["ㅐ", "ㅔ"], 1, none), (["ㅐ", "ㅔ"], ["ㅒ", "ㅖ"], 1.5, none),
            (["ㅒ", "ㅖ"], ["ㅐ", "ㅔ"], 1.5, none), (["ㅒ", "ㅖ"], ["ㅒ", "ㅖ"], 1, none),
            (["ㅚ", "ㅙ", "ㅞ"], ["ㅚ", "ㅙ", "ㅞ", "ㅐ", "ㅔ"], 1, none), (["ㅝ"], ["ㅗ", "ㅓ"], 1, none),
            (["ㅟ", "ㅢ"], ["ㅣ"], 1, none), (["위", "의"], ["이"], .infinity, none),
            (["ᆩ", "ᆪ"], ["ᆨ", "ᆩ", "ᆪ"], 1.5, none), (["ᆬ", "ᆭ"], ["ᆫ", "ᆬ", "ᆭ"], 1.5, none),
            (["ᆰ", "ᆱ", "ᆲ", "ᆳ", "ᆴ", "ᆵ", "ᆶ"], ["ᆯ", "ᆰ", "ᆱ", "ᆲ", "ᆳ", "ᆴ", "ᆵ", "ᆶ"], 1.5, none),
            (["ᆺ", "ᆻ"], ["ᆺ", "ᆻ"], 1, none), (["안"], ["않"], 1.5, none),
            (["ᆮ이", "지"], ["ᆮ이", "지"], 1, none), (["ᆮ여", "져"], ["ᆮ여", "져"], 1, none),
            (["ᇀ이", "치"], ["ᇀ이", "치"], 1, none), (["ᇀ여", "쳐"], ["ᇀ여", "쳐"], 1, none),
            (["ᇂᄒ", "ᆨᄒ", "ᇂᄀ"], ["ᇂᄒ", "ᆨᄒ", "ᇂᄀ"], 1, none),
            (["은", "는"], ["은", "는"], 2, none), (["을", "를"], ["을", "를"], 2, none),
            (["ㅟ어"], ["ㅕ"], 1, none),
            (["지"], ["찌"], 1.5, none), (["수"], ["쑤"], 1.5, none), (["게"], ["께"], 1.5, none)
        ]
        for pair in [["자", "쟈"], ["재", "쟤"], ["저", "져"], ["제", "졔"], ["조", "죠", "줘"], ["주", "쥬"],
                     ["차", "챠"], ["채", "챼"], ["처", "쳐"], ["체", "쳬"], ["초", "쵸", "춰"], ["추", "츄"],
                     ["유", "류"], ["므", "무"], ["브", "부"], ["프", "푸"], ["르", "루"], ["러", "뤄"]] {
            rules.append((pair, pair, 1, none))
        }
        for pair in [["ᄀ", "ᄁ"], ["ᄃ", "ᄄ"], ["ᄇ", "ᄈ"], ["ᄉ", "ᄊ"], ["ᄌ", "ᄍ"]] { rules.append((pair, pair, 1, applosive)) }
        // Final consonant + ㅇ (or ㅎ) written as the next syllable's initial, after an open syllable.
        for (original, misspelled) in [(["ᆨᄋ"], "ᄀ"), (["ᆩᄋ"], "ᄁ"), (["ᆫᄋ", "ᆫᄒ", "ᆭᄋ"], "ᄂ"), (["ᆮᄋ"], "ᄃ"), (["ᆯᄋ", "ᆯᄒ"], "ᄅ"),
                                       (["ᆷᄋ"], "ᄆ"), (["ᆸᄋ"], "ᄇ"), (["ᆺᄋ"], "ᄉ"), (["ᆻᄋ"], "ᄊ"), (["ᆽᄋ"], "ᄌ"),
                                       (["ᆾᄋ", "ᆾᄒ", "ᆽᄒ"], "ᄎ"), (["ᆿᄋ", "ᆿᄒ", "ᆨᄒ"], "ᄏ"), (["ᇀᄋ", "ᇀᄒ", "ᆮᄒ"], "ᄐ"),
                                       (["ᇁᄋ", "ᇁᄒ", "ᆸᄒ"], "ᄑ")] {
            rules.append((original, [misspelled], 1, vowel))
        }
        rules += [(["ᆬᄋ"], ["ᆫᄌ"], 1, vowel), (["ᆰᄋ"], ["ᆯᄀ"], 1, vowel), (["ᆰᄒ"], ["ᆯᄏ"], 1, vowel)]
        return rules
    }()
    /// Misspellings the model dictionary lists as ordinary morphemes. Blocking them lets the
    /// typo rules or the adverb rule (제51항) find the standard form.
    private static let blockedMorphemes = [("ᆯ께", "EF"), ("ᆯ께", "EC"), ("을께", "EF"), ("ᆯ께요", "EF"), ("을께요", "EF"), ("께", "EF"),
                                           ("깨끗히", "MAG"), ("일일히", "MAG"),
                                           ("번번히", "MAG"), ("틈틈히", "MAG"), ("곰곰히", "MAG"), ("솔직이", "MAG")]

    static func prepareTypos() -> OpaquePointer? {
        guard let typos = kiwi_typo_init() else { return nil }
        defer { kiwi_typo_close(typos) }
        for rule in typoRules {
            var originals = rule.original.map { strdup($0) }, misspellings = rule.misspelled.map { strdup($0) }
            defer { (originals + misspellings).forEach { free($0) } }
            let added = originals.withUnsafeMutableBufferPointer { original in
                misspellings.withUnsafeMutableBufferPointer { misspelled in
                    original.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: original.count) { originalStrings in
                        misspelled.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: misspelled.count) { misspelledStrings in
                            kiwi_typo_add(typos, originalStrings, Int32(original.count), misspelledStrings, Int32(misspelled.count), rule.cost, rule.condition)
                        }
                    }
                }
            }
            guard added == 0 else { return nil }
        }
        return kiwi_typo_prepare(typos)
    }

    private static func blocklist(for handle: OpaquePointer) -> OpaquePointer? {
        guard let set = kiwi_new_morphset(handle) else { return nil }
        for (form, tag) in blockedMorphemes where kiwi_morphset_add(set, form, tag) < 0 {
            kiwi_morphset_close(set)
            return nil
        }
        return set
    }

    private struct Token {
        let form: String
        let tag: String
        let range: NSRange
        let typoCost: Float
        /// Not in the dictionary: Kiwi guessed a noun from the characters.
        let isUnknown: Bool
        var isProtected: Bool { tag == "NNP" || tag == "SL" || tag == "SN" || tag.hasPrefix("W_") }
        /// A word of its own, as opposed to a particle, ending or suffix.
        var isContent: Bool { tag.hasPrefix("N") || tag.hasPrefix("M") || tag == "IC" || tag == "XR" || (tag.hasPrefix("V") && tag != "VCP") }
    }

    private func tokens(_ text: String, handle: OpaquePointer, allowingTypos: Bool = true) throws -> [Token] {
        var options = kiwi_analyze_option_t()
        options.match_options = Int32(KIWI_MATCH_ALL | KIWI_MATCH_OOV_CHR_MODEL)
        options.typo_transformer = allowingTypos ? typos : nil
        options.blocklist = blocklist
        options.typo_threshold = 2.5
        options.dialect_cost = 3
        guard let result = kiwi_analyze(handle, text, 1, options, nil) else {
            throw AIError(message: L10n.tr("proof.engineFailed"))
        }
        defer { kiwi_res_close(result) }
        let count = kiwi_res_word_num(result, 0)
        guard count >= 0 else { throw AIError(message: L10n.tr("proof.engineFailed")) }
        return try (0..<count).map { index in
            guard let form = kiwi_res_form(result, 0, index), let tag = kiwi_res_tag(result, 0, index) else {
                throw AIError(message: L10n.tr("proof.engineFailed"))
            }
            let range = NSRange(location: Int(kiwi_res_position(result, 0, index)),
                                length: Int(kiwi_res_length(result, 0, index)))
            guard range.location >= 0, NSMaxRange(range) <= (text as NSString).length else {
                throw AIError(message: L10n.tr("proof.invalid"))
            }
            // Kiwi gives an out-of-vocabulary word the placeholder morpheme of its tag, which has a low id.
            let label = String(cString: tag), id = kiwi_res_morpheme_id(result, 0, index, handle)
            let content = label.hasPrefix("N") || label.hasPrefix("V") || label.hasPrefix("M") || label == "XR"
            return Token(form: String(cString: form), tag: label, range: range,
                         typoCost: kiwi_res_typo_cost(result, 0, index), isUnknown: content && id >= 0 && id < 64)
        }
    }

    private func correct(_ text: String, handle: OpaquePointer) throws -> String {
        // Preserve layout whitespace verbatim. Analyze ordinary spaces in their sentence context.
        let separators = try NSRegularExpression(pattern: "[^\\S ]+")
        let source = text as NSString
        var output = "", cursor = 0
        for match in separators.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            output += try correctSegment(source.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), handle: handle)
            output += source.substring(with: match.range)
            cursor = NSMaxRange(match.range)
        }
        output += try correctSegment(source.substring(from: cursor), handle: handle)
        return output
    }

    private func correctSegment(_ text: String, handle: OpaquePointer) throws -> String {
        var core = text.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty else { return text }
        let leading = String(text.prefix(while: { $0 == " " }))
        let trailing = String(text.reversed().prefix(while: { $0 == " " }).reversed())
        var analyzed = try tokens(core, handle: handle)
        let unknown = Set(analyzed.indices.filter { analyzed[$0].isUnknown })
        // A discarded spelling from the regulations has its own correction (`대싸리` → `댑싸리`).
        let candidates = analyzed.map { corrections["\($0.form)/\($0.tag)"] == nil ? ($0.form, $0.tag, $0.range) : ($0.form, "", $0.range) }
        let loanwords = Self.loanwordEdits(candidates, unknown: unknown, in: core,
                                           isWord: { form in
                                               guard let standard = self.standard else { return false }
                                               // Also a conjugated form of a listed verb (`드레져` is `드레지다`).
                                               return standard.isListed(form) || Self.listedPrefixes(of: form, isListed: standard.isListed).contains(form.count)
                                           },
                                           isLoanword: { self.standard?.isLoanword($0) == true })
        if !loanwords.isEmpty {
            let edited = NSMutableString(string: core)
            for edit in loanwords.sorted(by: { $0.range.location > $1.range.location }) { edited.replaceCharacters(in: edit.range, with: edit.text) }
            core = edited as String
            analyzed = try tokens(core, handle: handle)
        }
        let foreign: [Token] = analyzed.filter { $0.tag == "SL" || $0.tag == "SN" || $0.tag.hasPrefix("W_") }
        let protected = foreign.map(\.range)
        let corrected = KoreanOrthographyRules.correct(core, excluding: protected)
        return leading + (try correctBody(corrected, handle: handle)) + trailing
    }

    private func isMorpheme(_ form: String, _ tag: String, handle: OpaquePointer) -> Bool {
        var ids = [UInt32](repeating: 0, count: 1)
        return kiwi_find_morphemes(handle, form, tag, -1, &ids, 1) > 0
    }

    /// 외래어 표기법: spellings a loanword cannot have, corrected when the result is a word Kiwi knows.
    /// - 제1장 제3항: finals are ㄱㄴㄹㅁㅂㅅㅇ only (`커피숖` → `커피숍`, `로봍` → `로봇`). Only for a word Kiwi
    ///   does not know; native words keep their finals (`숲`, `밭`, `부엌`).
    /// - 제3장 제1절 제3·4항: ㅈ·ㅊ before a vowel take no glide (`쥬스`, `비젼`, `챠트`). Names are left alone.
    /// - 제3장 제1절 제3항 2: a final [ʃ] is `시` (`플래쉬`, `리더쉽`), in words of three syllables or more.
    /// - 제3장 제1절 제8항: [ou] is `오` (`옐로우`), likewise (`조우`, `호우` are words of their own).
    /// A spelling the dictionary lists is never touched, and every result must be a word the dictionary
    /// marks as a loanword, so native words are out of reach (`대싸리` is not `대사리`).
    static func loanwordEdits(_ tokens: [(form: String, tag: String, range: NSRange)], unknown: Set<Int>, in text: String,
                              isWord: (String) -> Bool, isLoanword: (String) -> Bool) -> [(range: NSRange, text: String)] {
        let ns = text as NSString
        let glides: [UInt32: UInt32] = [2: 0, 6: 4, 12: 8, 17: 13]       // ㅑ ㅕ ㅛ ㅠ → ㅏ ㅓ ㅗ ㅜ
        let finals: [UInt32: UInt32] = [26: 17, 25: 19, 7: 19, 24: 1]    // ㅍ → ㅂ, ㅌ·ㄷ → ㅅ, ㅋ → ㄱ
        var edits: [(range: NSRange, text: String)] = []
        for (index, token) in tokens.enumerated() where ["NNG", "NNP"].contains(token.tag) && ns.substring(with: token.range) == token.form {
            var syllables = token.form.unicodeScalars.map(\.value)
            guard syllables.count >= 2, syllables.allSatisfy({ (0xAC00...0xD7A3).contains($0) }), !isWord(token.form) else { continue }
            let (common, guessed) = (token.tag == "NNG", unknown.contains(index))
            // 제1장 제4항: no tense stops (`까페` → `카페`, `써비스` → `서비스`). Native words begin with tense
            // consonants too, so only a spelling Kiwi has met as a noun and the dictionary does not list is
            // tried, and it is changed only when exactly one plain or aspirated reading is a dictionary word.
            if common, !guessed {
                var readings: [[UInt32]] = [[]]
                for syllable in syllables {
                    let code = syllable - 0xAC00, rest = code % 588
                    let options: [UInt32] = [1: [0, 15], 4: [3, 16], 8: [7, 17], 10: [9], 13: [12, 14]][code / 588] ?? [code / 588]
                    readings = readings.flatMap { reading in options.map { reading + [0xAC00 + $0 * 588 + rest] } }
                    if readings.count > 16 { break }
                }
                let plain = Set(readings.filter { $0.count == syllables.count && $0 != syllables }
                    .map { String(String.UnicodeScalarView($0.compactMap(Unicode.Scalar.init))) }.filter(isLoanword))
                if plain.count == 1, let only = plain.first {
                    edits.append((token.range, only))
                    continue
                }
            }
            for position in syllables.indices {
                let code = syllables[position] - 0xAC00
                var (initial, vowel, final) = (code / 588, code / 28 % 21, code % 28)
                if common, [12, 13, 14].contains(initial), let plain = glides[vowel] { vowel = plain }
                if guessed, let plain = finals[final] { final = plain }
                syllables[position] = 0xAC00 + initial * 588 + vowel * 28 + final
            }
            if syllables.count >= 3 {
                let last = syllables.count - 1
                if syllables[last] == 0xC26C { syllables[last] = 0xC2DC }           // 쉬 → 시
                else if syllables[last] == 0xC27D { syllables[last] = 0xC2ED }      // 쉽 → 십
                else if common, syllables[last] == 0xC6B0, (syllables[last - 1] - 0xAC00) % 588 == 8 * 28 { syllables.removeLast() }   // 오우 → 오
            }
            let candidate = String(String.UnicodeScalarView(syllables.compactMap(Unicode.Scalar.init)))
            if candidate != token.form, isLoanword(candidate) { edits.append((token.range, candidate)) }
        }
        return edits
    }

    /// Protect a name and its attached particles, not the rest of a space-less sentence.
    private func spacingProtection(_ tokens: [Token]) -> [NSRange] {
        var ranges: [NSRange] = []
        for (index, token) in tokens.enumerated() where token.isProtected {
            var end = NSMaxRange(token.range)
            if token.tag == "NNP" {
                var hasParticle = false
                for next in tokens.dropFirst(index + 1) {
                    guard next.range.location == end else { break }
                    if next.tag.hasPrefix("J") { hasParticle = true }
                    else if hasParticle || !(next.tag == "NNP" || next.tag == "NNG") || Self.titles.contains(next.form) { break }
                    end = NSMaxRange(next.range)
                }
            }
            ranges.append(NSRange(location: token.range.location, length: end - token.range.location))
        }
        return ranges
    }

    private func correctBody(_ text: String, handle: OpaquePointer) throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        let words = try NSRegularExpression(pattern: "[^ ]+")
        let source = text as NSString
        let analyzed = try tokens(text, handle: handle)
        // What the text says when read as written, needed only to judge a typo reading.
        let literal = analyzed.contains { $0.typoCost > 0 } ? try tokens(text, handle: handle, allowingTypos: false) : []
        let corrected = NSMutableString(string: text)
        // Computed on all tokens: a fully dropped `하` is a zero-length token outside any word.
        func has(_ form: String, _ tag: String) -> Bool { isMorpheme(form, tag, handle: handle) }
        let particleTags = ["JKS", "JKC", "JKG", "JKO", "JKB", "JKV", "JKQ", "JX", "JC", "EF", "EC", "ETN", "ETM"]
        func isParticle(_ form: String) -> Bool { particleTags.contains { has(form, $0) } }
        let morphemes = analyzed.map { ($0.form, $0.tag, $0.range) }
        // The dictionary decides what is an adverb: Kiwi lists misspellings too (`그윽히`), and a noun of
        // the same spelling is not one (`쓸쓸이`, `똥똥이`).
        func isAdverb(_ form: String) -> Bool { standard?.isAdverb(form) ?? has(form, "MAG") }
        let ruleEdits = Self.contractedHaEdits(morphemes, in: text, takesHada: { has($0, "XR") || self.standard?.isWord($0 + "하다") == true })
            + Self.adverbSuffixEdits(morphemes, in: text, isAdverb: isAdverb, takesHada: { has($0, "XR") })
            + Self.liquidInitialEdits(morphemes, in: text) + Self.endingEdits(morphemes, in: text)
        for word in words.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            var parts = analyzed.filter { NSIntersectionRange($0.range, word.range).length > 0 }
            var rules = ruleEdits
            // A typo reading of something the dictionary lists is a different word, not a correction
            // (`온점` is not a slip for `원점`, nor `네일` for `내일`).
            // A spelling the regulations discard by name stays correctable (`구지`, `게집`).
            if parts.contains(where: { part in
                guard part.typoCost > 0, part.tag.hasPrefix("N") || part.tag == "MAG", part.range.length >= 2 else { return false }
                let written = source.substring(with: part.range)
                return self.standard?.isListed(written) == true && !corrections.keys.contains { $0.hasPrefix(written + "/") }
            }) { continue }
            // Whether the dictionary accounts for the word as written: a headword, or a conjugated one, with
            // nothing after it but a particle or two (`숫지고`, `삿된`, `빠각댄다`, `두억시니가`).
            var listedLengths: [Int]?
            let run = String(source.substring(with: word.range).prefix { ("가"..."힣").contains($0) })
            func listed() -> [Int] {
                if let listedLengths { return listedLengths }
                let lengths = Self.listedPrefixes(of: run, isListed: { self.standard?.isListed($0) == true })
                listedLengths = lengths
                return lengths
            }
            func listedWord() -> Bool {
                listed().contains { length in
                    let rest = String(run.dropFirst(length))
                    return rest.isEmpty || isParticle(rest)
                        || rest.indices.dropFirst().contains { isParticle(String(rest[..<$0])) && isParticle(String(rest[$0...])) }
                }
            }
            // Kiwi's cost also marks a reading that is not a typo at all (`딸랑` → 따르 + 아 + ᆼ).
            let typos = analyzed.filter { $0.typoCost > 0 && $0.range.location >= word.range.location && NSMaxRange($0.range) <= NSMaxRange(word.range) }
            var stands = false
            if !typos.isEmpty {
                let written = literal.filter { NSIntersectionRange($0.range, word.range).length > 0 }
                // `-ㄹ께`, `-ㄹ껄` for `-ㄹ게`, `-ㄹ걸` and `안`/`않` are spelling, whatever the word.
                let spelling = typos.allSatisfy { typo in
                    ["안", "않"].contains(typo.form)
                        || (typo.tag.hasPrefix("E") && ["께", "껄", "꺼", "쑤", "찌", "쎄"].contains(where: source.substring(with: typo.range).contains))
                }
                if typos.contains(where: { registered.contains("\($0.form)/\($0.tag)") }) {
                    // Words added from the regulations have no usage statistics, so Kiwi reaches for them too
                    // readily (`둥그시다` → `둥긋이`, `숫지고` → `숫쥐고`).
                    if (!written.isEmpty && !written.contains(where: { $0.isUnknown || $0.tag == "NNP" })
                        && written.filter(\.isContent).count <= parts.filter(\.isContent).count) || listedWord() {
                        parts = written
                        rules = []
                        stands = true
                    }
                } else if !spelling {
                    // A typo reading swaps the word for another one, which only the meaning could justify
                    // (`네가` → `내가`, `덴 소` → `된 소`, `가로대` → `가로되`). It is accepted where the text cannot
                    // be read as written: not when every piece is a word Kiwi knows or a name, nor when the
                    // dictionary lists the word.
                    // Pieces Kiwi knows do not make a reading if there are more of them (`끝낫습니다` as 끝 + 낫 + 습니다).
                    if (!written.isEmpty && !written.contains(where: \.isUnknown)
                        && written.filter(\.isContent).count <= parts.filter(\.isContent).count) || listedWord() {
                        parts = written
                        rules = []
                        stands = true
                    }
                }
            }
            guard !parts.isEmpty, !parts.contains(where: \.isProtected),
                  parts.allSatisfy({ $0.range.location >= word.range.location && NSMaxRange($0.range) <= NSMaxRange(word.range) }) else { continue }
            // A discarded spelling is corrected only where the word begins: `로인` is `노인`, `히로인` is not.
            let first = parts.first { !Self.symbolTags.contains($0.tag) }
            func discarded(_ part: Token) -> String? { corrections["\(part.form)/\(part.tag.prefix(while: { $0 != "-" }))"] }
            // A typo reading that lands on a discarded spelling proves nothing (`수지` → `수쥐` → `숫쥐`).
            guard !parts.contains(where: { $0.typoCost > 0 && discarded($0) != nil }) else { continue }

            let vowelEnding = parts.count > 1 && first.map { $0.range == parts[0].range } == true
                && parts[1].tag.hasPrefix("E") && ["아", "어", "았", "었", "으"].contains(where: parts[1].form.hasPrefix)
            let standard = first.flatMap { first in
                discarded(first) ?? (vowelEnding && first.tag.hasPrefix("V") ? Self.fullStems[first.form] : nil)
            }
            let endings = parts.contains { Self.attachedEndings["\($0.form)/\($0.tag)"] != nil }
            // Where the standard word ends differently (`로보트` → `로봇`), the particle after it changes with it
            // (`로보트가` → `로봇이`), so the word is put together again instead of being patched in place.
            let allomorph = parts.count > 1 && standard.map { Self.hasFinalConsonant($0) != Self.hasFinalConsonant(first!.form) } == true
            let conjugated = endings || (standard != nil && first!.tag.hasPrefix("V")) || allomorph
            // A typo reading must leave one word: `둥그시다` is not `둥긋이` + a stray `다`.
            let misspelled = !stands && parts.indices.contains { parts[$0].typoCost > 0 } && !parts.indices.dropLast().contains {
                let next = parts[$0 + 1]
                return parts[$0].typoCost > 0 && next.typoCost == 0 && !Self.symbolTags.contains(next.tag)
                    && !(next.tag.hasPrefix("J") || next.tag.hasPrefix("E") || next.tag.hasPrefix("X") || next.tag == "VCP")
            }
            // An ending Kiwi finds uncontracted or misspelled in what the dictionary lists whole is its own
            // misreading (`삿된` → 사 + 앗 + 되 + ㄴ).
            let reshaped = (Self.hasUncontractedEnding(parts.map { ($0.form, $0.tag, $0.range) }, in: text)
                            || parts.contains(where: { $0.tag == "EP" && ["앗", "엇"].contains($0.form) }))
                && !(!run.isEmpty && listed().contains(run.count))
            guard conjugated || misspelled || reshaped else {
                var edits = rules.filter { NSIntersectionRange($0.range, word.range) == $0.range }
                if let standard, let first, source.substring(with: first.range) == first.form { edits.append((first.range, standard)) }
                for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
                    corrected.replaceCharacters(in: edit.range, with: edit.text)
                }
                continue
            }
            guard let joiner = kiwi_new_joiner(handle, 0) else { throw AIError(message: L10n.tr("proof.engineFailed")) }
            defer { kiwi_joiner_close(joiner) }
            // A copula dropped after a vowel has no width (`로보트다` is 로보트 + 이 + 다) and comes back after a
            // final consonant (`로봇이다`).
            let pieces = !allomorph ? parts : (stands ? literal : analyzed).filter {
                NSIntersectionRange($0.range, word.range).length > 0
                    || ($0.range.length == 0 && $0.range.location > word.range.location && $0.range.location < NSMaxRange(word.range))
            }
            for part in pieces {
                var form = part.tag == "EP" ? ["앗": "았", "엇": "었"][part.form] ?? part.form : part.form
                if let standard, let first, part.range == first.range, part.form == first.form { form = standard }
                if let ending = Self.attachedEndings["\(part.form)/\(part.tag)"] { form = ending }
                // The standard stem may end in a vowel where the written one had a final consonant:
                // `애닯으니` is `애달프니`, `머물으면` is `머무르면`.
                if let standard, let first, part.tag.hasPrefix("E"), form.count > 1, form.hasPrefix("으"),
                   Self.hasFinalConsonant(first.form), !Self.hasFinalConsonant(standard) { form.removeFirst() }
                guard kiwi_joiner_add(joiner, form, part.tag, 0) == 0 else { throw AIError(message: L10n.tr("proof.engineFailed")) }
            }
            guard let joined = kiwi_joiner_get(joiner) else { throw AIError(message: L10n.tr("proof.engineFailed")) }
            let replacement = String(cString: joined)
            guard !replacement.isEmpty else { throw AIError(message: L10n.tr("proof.invalid")) }
            corrected.replaceCharacters(in: word.range, with: replacement)
        }
        let input = corrected as String
        let spacingTokens = try tokens(input, handle: handle)
        let protectedRanges = spacingProtection(spacingTokens)
        var rules = Self.orthographySpacing(spacingTokens.map { ($0.form, $0.tag, $0.range) }, in: input)
        // A split a rule asks for inside a word the dictionary lists rests on a misreading (`통매하였다` → 통 + 매어 + 하였다).
        if let standard, !rules.splits.isEmpty {
            var locations: [Int] = [], location = 0
            for character in input {
                if character != " " { locations.append(location) }
                location += String(character).utf16.count
            }
            rules.splits = rules.splits.filter { offset in
                !(locations.indices.contains(offset) && Self.isInsideListedWord(locations[offset], in: input as NSString, isListed: standard.isListed))
            }
        }
        // A verb is listed in the dictionary with `-다`; a noun or adverb as it stands.
        func oneWord(_ form: String, _ tag: String) -> Bool {
            tag.hasPrefix("V") ? has(form, tag) || standard?.isWord(form + "다") == true : standard?.isWord(form) == true
        }
        // Pairs that are one word whenever they meet (`그 동안`, `이 것`, `우리 나라`), which Kiwi's spacing
        // model does not always ask to join.
        var joins = rules.joins
        for index in spacingTokens.indices.dropFirst() {
            let (left, right) = (spacingTokens[index - 1], spacingTokens[index])
            guard right.range.location == NSMaxRange(left.range) + 1, Self.alwaysJoined(left: (left.form, left.tag), right: (right.form, right.tag)),
                  left.range.location == 0 || (input as NSString).character(at: left.range.location - 1) == 0x20,
                  standard?.isWord(left.form + right.form) == true else { continue }
            joins.insert((input as NSString).substring(to: right.range.location).filter { $0 != " " }.count)
        }
        // A spacing model can concatenate unfamiliar names with neighboring words.
        // Remove existing boundaries only within a token or before a grammatical suffix.
        var retainedSpaces = Set<Int>()
        let source16 = input as NSString
        var utf16Offset = 0, letterOffset = 0
        for character in input {
            if character == " " {
                let withinToken = spacingTokens.contains {
                    $0.range.location < utf16Offset && NSMaxRange($0.range) > utf16Offset
                }
                let next = spacingTokens.firstIndex { $0.range.location > utf16Offset }
                let suffix = next.map { index -> Bool in
                    let (token, previous) = (spacingTokens[index], index > 0 ? spacingTokens[index - 1] : nil)
                    // 조사 `밖에` goes with a negative predicate (`할 수밖에 없다`); otherwise it is the noun `밖`.
                    let negated = spacingTokens[index...].prefix { $0.tag != "SF" }.contains { Self.negatives.contains($0.form) }
                    // Whether the noun before the space has a modifier of its own (`거지 취급 하였다`, `좋은 일 하다`).
                    // A comma before it makes it the last item of a list (`교화, 구제 하겠다는`, `공책, 신문, 지갑 들을`).
                    let modified = index >= 2 && NSMaxRange(spacingTokens[index - 2].range) < spacingTokens[index - 1].range.location
                        && (["ETM", "MM", "JKG", "SP"].contains(spacingTokens[index - 2].tag) || spacingTokens[index - 2].tag.hasPrefix("N"))
                    // A particle or an ending is followed by nothing but more of the same. Where a word follows in
                    // the same stretch, Kiwi has read the beginning of that word as one (`의남매` → 의 + 남매).
                    var reach = NSMaxRange(token.range), wordFollows = false
                    for later in spacingTokens[(index + 1)...] {
                        guard later.range.location <= reach, !Self.symbolTags.contains(later.tag) else { break }
                        reach = max(reach, NSMaxRange(later.range))
                        if later.range.length > 0, (later.isContent && later.tag != "VX") || later.tag == "XSN" { wordFollows = true }
                    }
                    if wordFollows, !token.isContent { return false }
                    if token.form == "들", token.tag == "XSN", index >= 2, spacingTokens[index - 2].tag == "SP" { return false }
                    if Self.attachesAcrossSpace(token.form, token.tag, after: previous?.tag ?? "", unknown: previous?.isUnknown == true, negated: negated, modified: modified) { return true }
                    // `-ㄹ수록` cut twice (`볼 수 록`).
                    if token.form == "수", previous?.tag == "ETM", spacingTokens.indices.contains(index + 1), spacingTokens[index + 1].form == "록" { return true }
                    if token.form == "록", previous?.form == "수", index >= 2, spacingTokens[index - 2].tag == "ETM" { return true }
                    guard let previous, NSMaxRange(previous.range) <= utf16Offset, !previous.isUnknown, !token.isUnknown else { return false }
                    var start = utf16Offset
                    while start > 0, (0xAC00...0xD7A3).contains(source16.character(at: start - 1)) { start -= 1 }
                    let before = source16.substring(with: NSRange(location: start, length: utf16Offset - start))
                    return Self.formsOneWord(previous: (previous.form, previous.tag), written: before, next: (token.form, token.tag), modified: modified, isWord: oneWord)
                } ?? false
                if !withinToken && !suffix { retainedSpaces.insert(letterOffset) }
            } else { letterOffset += 1 }
            utf16Offset += String(character).utf16.count
        }
        guard let spaced = kiwi_space(handle, input, 1) else { throw AIError(message: L10n.tr("proof.engineFailed")) }
        defer { kiwi_free_string(spaced) }
        retainedSpaces.subtract(joins)
        let limits = Self.spacingLimits(spacingTokens.map { ($0.form, $0.tag, $0.range) }, in: input, splitsUnlistedVerbs: standard != nil,
                                        unknown: Set(spacingTokens.indices.filter { spacingTokens[$0].isUnknown }),
                                        isParticle: isParticle, isListed: { self.standard?.isListed($0) == true },
                                        isWord: { form, tags in
                                            tags.contains { has(form, $0) }
                                                || (tags.contains("VV") ? self.standard?.isWord(form + "다") : self.standard?.isListed(form)) == true
                                        })
        return Self.preserveProtectedSpacing(source: input, candidate: String(cString: spaced), protected: protectedRanges,
                                             preservingSpacesAt: retainedSpaces, keepingJoinedAt: joins, splittingAt: rules.splits,
                                             insertableAt: limits.insertable, frozenAt: limits.frozen)
    }

    /// Whether a space before this token is a spacing error that may be closed (제41항: `학교 에`,
    /// `공부 하다`, `사람 들`, `먹 었다`). Kiwi also reads ordinary words as endings (`퍼진 음을` → 음/ETN)
    /// and as suffixes after an adverb (`조용히 했다` → 하/XSV), so an ending attaches only to a stem and
    /// `-하다`, `-들` only to a noun or root. `같이` is an adverb as often as a particle, and `밖에` is a
    /// particle only with a negative predicate (`할 수밖에 없다`, but `한 가지 일 밖에 또 다른 일`).
    static func attachesAcrossSpace(_ form: String, _ tag: String, after previous: String, unknown: Bool = false, negated: Bool = false,
                                    modified: Bool = false) -> Bool {
        // After a word Kiwi only guessed, `이` may be the bound noun (`아실 이`), not a particle.
        if unknown { return false }
        // A particle follows a nominal or another particle, not an adverb or an ending (`드디어 와`, `찾는 이나`).
        if tag.hasPrefix("J") {
            guard previous.hasPrefix("N") || previous.hasPrefix("J") || ["XSN", "ETN", "SN", "SL", "SH"].contains(previous) else { return false }
            return form == "밖에" ? negated : form != "같이"
        }
        if tag == "VCP" { return previous.hasPrefix("N") }
        if tag.hasPrefix("E") { return previous.hasPrefix("V") || ["EP", "XSV", "XSA"].contains(previous) }
        // A noun with a modifier of its own is the object of `하다`, not its stem (`거지 취급 하였다`).
        if modified, tag == "XSV" || tag == "XSA", previous.hasPrefix("N") { return false }
        return tag.hasPrefix("XS") && (previous.hasPrefix("N") || previous == "XR")
    }
    private static let negatives: Set<String> = ["없", "못", "안", "않", "모르", "아니", "말"]

    /// Whether two pieces the writer spaced are one dictionary word, so that the space is an error
    /// (`도망 칠`, `생각 났다`, `돌아 갔다`, `그 때`, `눈 앞`, `조용 히`). Kiwi's spacing model must still ask
    /// for the join; this decides whether to believe it. Being listed as a word when joined is not enough —
    /// `종결 어미`, `월과 일`, `10 개`, `이 외에도`, `좀 더` are all right as written, and the dictionary's own
    /// examples write `걷어 올리다`, `거지 취급 하였다`, `수 명의` — so only these are accepted:
    /// - a root + verb (`흔 들다`), since a root cannot stand alone; a noun without a modifier of its own +
    ///   `치다·나다·들다` (`도망 치다`, `힘 들다`); a sound-symbolic adverb + `-이다·-거리다·-대다` (`끄덕 였다`).
    ///   Never an auxiliary (제47항: `되어 가다` is the rule).
    /// - `-아/-어` + verb only for the fixed verbs of motion (`돌아 가다`, `들어 오다`).
    /// - `이·그·저` + a noun that only exists attached to them (`이 것`, `그 때`, `이 번`, `그 녀`), and
    ///   `어느새·온종일·한숨`. Any other determiner + noun stands as two words (`각 처`, `딴 판`).
    /// - a prefix + noun; a short noun + `앞·속·밖` (`눈 앞`, `마음 속`, `창 밖`). `집 안` and `집안` are different words.
    /// - a root or adverb + `히·이` (`조용 히`).
    static func formsOneWord(previous: (form: String, tag: String), written: String, next: (form: String, tag: String),
                             modified: Bool = false, isWord: (String, String) -> Bool) -> Bool {
        func listed(_ tags: [String]) -> Bool { tags.contains { isWord(written + next.form, $0) } }
        guard !written.isEmpty, next.tag != "VX", next.tag != "NNP" else { return false }
        if next.tag.hasPrefix("V") {
            // A root cannot stand alone (`흔 들다`). A noun can, as the subject or object of the verb with its
            // particle dropped (`남 하는 대로`, `뜻 있는`, `상 당한`), so only the verbs that make compounds
            // freely are joined, and only a noun without a modifier of its own.
            let nominal = previous.tag == "XR"
                || (["NNG", "NP"].contains(previous.tag) && written == previous.form && !modified && compoundingVerbs.contains(next.form))
            let compound = previous.tag == "EC" && ["아", "어"].contains(previous.form) && motionCompounds.contains(written + next.form)
            let mimetic = previous.tag == "MAG" && previous.form.count >= 2 && ["이", "거리", "대"].contains(next.form)
            return (nominal || compound || mimetic) && listed(["VV", "VA"])
        }
        if ["히", "이"].contains(next.form), ["XR", "MAG"].contains(previous.tag) { return listed(["MAG"]) }
        guard next.tag.hasPrefix("N") else { return false }
        switch previous.tag {
        case "MM":
            // Kiwi also reads the particle `이` as the determiner (`바둑알이 때깍거리다`).
            if ["이", "그", "저", "요"].contains(previous.form) {
                return written == previous.form && demonstrativeNouns.contains(next.form) && listed(["NP", "NNG", "NNB", "MAG"])
            }
            // A determiner and a noun stand as two words whatever the joined form means (`각 처`, `딴 판`, `수 명`).
            return fixedDeterminerWords.contains(previous.form + next.form) && listed(["NNG", "MAG", "NP"])
        case "XPN": return listed(["NNG"])
        case "NNG": return ["앞", "속", "밖"].contains(next.form) && previous.form.count <= 2 && listed(["NNG"])
        default: return false
        }
    }
    /// `이·그·저` + a noun that is one word with them in every sense, and `우리나라`. Left out: `그 새`
    /// (a bird), `그 이` (a tooth), `이 중` (of these), which can also be two words.
    static func alwaysJoined(left: (form: String, tag: String), right: (form: String, tag: String)) -> Bool {
        (left.tag == "MM" && ["이", "그", "저"].contains(left.form) && ["것", "곳", "때", "번", "쪽", "날", "분", "놈", "녀", "동안"].contains(right.form))
            || (left.form == "우리" && right.form == "나라")
    }
    private static let objectVerbs: Set<String> = ["먹", "마시", "읽", "듣", "입", "벗", "씻", "쉬", "부르"]
    private static let demonstrativeNouns: Set<String> = ["것", "곳", "때", "번", "쪽", "날", "분", "놈", "녀", "이", "동안", "사이", "즈음"]
    private static let fixedDeterminerWords: Set<String> = ["어느새", "온종일", "한숨"]
    private static let compoundingVerbs: Set<String> = ["치", "나", "들"]
    /// `-아/-어` + verb is two verbs as often as one (`걷어 올리다`, `떠 올렸다`, `받아 들자`); these are the ones
    /// that are a single verb of motion or change in ordinary use.
    private static let motionCompounds: Set<String> = ["돌아가", "돌아오", "돌아서", "돌아보", "들어가", "들어오", "올라가", "올라오",
                                                      "내려가", "내려오", "일어나", "일어서", "살아나", "살아남", "태어나", "깨어나",
                                                      "벗어나", "나아가", "다가가", "다가오"]

    /// Kiwi's spacing model re-analyzes the sentence without its spaces, so it splits words it does not
    /// know (`첫 아들`, `금 목걸이`, `거센 소리`) and spaces punctuation (`민수· 영희`). On the National
    /// Institute's own commentary, following it changed 22% of correctly written lines. A space the
    /// writer did not type is therefore accepted only at `insertable` offsets, where a rule requires one:
    /// - 제2항: after a particle, or a connective or final ending, a new word begins (`학교에갔다`).
    /// - 제42·43·45항: a bound noun or a connecting word (`할수`, `한개`, `국장겸`, `이사장및`).
    /// - `안`·`못` before a predicate (`안먹는다`), a title after a full name (제48항: `채영신씨`).
    /// Everywhere else an attached form may be one word, which only a dictionary can decide, so it stays:
    /// - word + word (`사고방식`), modifier or nominal ending + noun (`거센소리`, `지난해`, `붙임표`),
    ///   `-아/-어` + verb (`건너질러`), unless the same word already misses a required space
    ///   (`오늘학교에갔다`) or a location noun follows a longer noun (`책상위`; `눈앞`, `문밖` are words);
    /// - whatever Kiwi's dictionary lists as one word when joined (`이중`, `해설`, `못하다`);
    /// - forms that are an ending, a suffix or a word depending on the meaning (`-는데/데`, `-ㄴ바/바`,
    ///   `사업차`, `한번`, `박씨`);
    /// - spellings a rule permits: after a numeral (제43항 다만: `삼학년`, `2대대`, `두시`), one-syllable
    ///   words in a run (제46항), `올듯하다` (제47항).
    /// `frozen` offsets touch a punctuation mark and keep the writer's spacing either way.
    static let symbolTags: Set<String> = ["SF", "SP", "SS", "SSO", "SSC", "SE", "SO", "SW"]
    private static let clockUnits: Set<String> = ["시", "분", "초"]
    private static let locationNouns: Set<String> = ["위", "아래", "밑", "앞", "옆", "밖", "사이"]
    /// 제45항: words that link or list (`이사장및 이사들`, `열내지 스물`), whatever tag Kiwi gives them.
    private static let connectors: Set<String> = ["및", "내지"]
    /// 제47항: `듯하다·만하다·법하다·성싶다·척하다…` may be attached to the word before (`올듯하다`).
    private static let auxiliaryNouns: Set<String> = ["듯", "만", "법", "성", "척", "체", "양", "뻔"]
    /// 제48항: a title after a name is spaced (`최치원 선생`); `씨·군·양·옹` are bound nouns Kiwi already marks.
    static let titles: Set<String> = ["선생", "박사", "장군"]
    /// After a bare surname these name the family or the person either way (해설: `홍씨`, `김군`, `박양`).
    /// `군·양·옹` after two syllables are as often part of a word (`로마군`, `한국군`).
    private static let honorifics: Set<String> = ["씨", "군", "양", "옹"]
    /// Bound nouns that are as often the tail of an ending or of a compound (`모르는데`, `살아온바`, `바깥쪽`).
    private static let ambiguousBoundNouns: Set<String> = ["데", "쪽"]
    /// Bound nouns that follow a noun and are never a suffix (제42·45항: `국장 겸 과장`, `사과, 배 등`, `회의 중`).
    private static let boundAfterNoun: Set<String> = ["겸", "등", "등등", "등지", "따위", "때문", "중", "내", "외", "간", "측", "대"]
    private static let durations: Set<String> = ["하루", "이틀", "사흘", "나흘", "닷새", "엿새", "이레", "여드레", "아흐레", "열흘", "보름", "며칠", "얼마", "한참"]
    /// Units that are spaced after a native numeral even where the joined form is some other word (`한개`).
    private static let unitNouns: Set<String> = ["개", "명", "마리", "권", "살"]
    private static let nativeNumerals = ["하나", "둘", "셋", "넷", "다섯", "여섯", "일곱", "여덟", "아홉", "열",
                                         "스물", "서른", "마흔", "쉰", "예순", "일흔", "여든", "아흔"]

    /// How many syllables at the beginning of a Hangul word make up something the dictionary lists: the
    /// word as it stands (two syllables or more), or a verb or adjective in a conjugated form (`먹고사는` →
    /// `먹고살다`, `두두룩한` → `두두룩하다`, `핼끔거렸다` → `핼끔거리다`, `게접스러운` → `게접스럽다`).
    /// Only the last syllable is undone: a fused ending (ㄴ·ㄹ·ㅁ·ㅂ·ㅆ), a dropped ㄹ, a contracted vowel
    /// (ㅕ ← ㅣ어, 해 ← 하여, ㅙ ← ㅚ어, ㅘ ← ㅗ아, ㅝ ← ㅜ어) and the ㅂ-irregular `우`.
    static func listedPrefixes(of word: String, isListed: (String) -> Bool) -> [Int] {
        let syllables = word.unicodeScalars.map(\.value)
        guard !syllables.isEmpty, syllables.allSatisfy({ (0xAC00...0xD7A3).contains($0) }) else { return [] }
        func text(_ values: [UInt32]) -> String { String(String.UnicodeScalarView(values.compactMap(Unicode.Scalar.init))) }
        func syllable(_ initial: UInt32, _ vowel: UInt32, _ final: UInt32) -> UInt32 { 0xAC00 + (initial * 21 + vowel) * 28 + final }
        let contracted: [UInt32: UInt32] = [6: 20, 10: 11, 9: 8, 14: 13]
        var lengths: [Int] = []
        for count in 1...syllables.count {
            let head = Array(syllables[..<(count - 1)]), last = syllables[count - 1] - 0xAC00
            let (initial, vowel, final) = (last / 588, last % 588 / 28, last % 28)
            var stems = [head + [syllables[count - 1]]]
            if final == 0 { stems.append(head + [syllable(initial, vowel, 8)]) }
            if final == 0 || [4, 8, 16, 17, 20].contains(final) {
                stems.append(head + [syllable(initial, vowel, 0)])
                if let open = contracted[vowel] { stems.append(head + [syllable(initial, open, 0)]) }
                if initial == 18, vowel == 1 { stems.append(head + [syllable(18, 0, 0)]) }
                if initial == 11, vowel == 13 || vowel == 14, let before = head.last, (before - 0xAC00) % 28 == 0 {
                    stems.append(head.dropLast() + [before + 17])
                }
            }
            if (count >= 2 && isListed(text(stems[0]))) || stems.contains(where: { isListed(text($0) + "다") }) { lengths.append(count) }
        }
        return lengths
    }

    /// Whether a place in the text falls inside the part of its word that the dictionary lists.
    static func isInsideListedWord(_ location: Int, in text: NSString, isListed: (String) -> Bool) -> Bool {
        var start = location, end = location
        while start > 0, (0xAC00...0xD7A3).contains(text.character(at: start - 1)) { start -= 1 }
        while end < text.length, (0xAC00...0xD7A3).contains(text.character(at: end)) { end += 1 }
        guard location > start else { return false }
        return listedPrefixes(of: text.substring(with: NSRange(location: start, length: end - start)), isListed: isListed)
            .contains { $0 > location - start }
    }

    static func spacingLimits(_ tokens: [(form: String, tag: String, range: NSRange)], in text: String, splitsUnlistedVerbs: Bool = false,
                              unknown: Set<Int> = [], isParticle: (String) -> Bool = { _ in false },
                              isListed: (String) -> Bool = { _ in false },
                              isWord: (_ form: String, _ tags: [String]) -> Bool = { _, _ in false }) -> (insertable: Set<Int>, frozen: Set<Int>) {
        let ns = text as NSString
        // Letters (characters other than a space) before each UTF-16 offset, counted once for the whole text.
        var counts = [Int](repeating: 0, count: ns.length + 1), offset = 0, count = 0
        for character in text {
            let width = String(character).utf16.count
            for step in 0..<width { counts[offset + step] = count }
            offset += width
            if character != " " { count += 1 }
        }
        counts[ns.length] = count
        func letters(before location: Int) -> Int { counts[min(max(location, 0), ns.length)] }
        func word(_ tag: String) -> Bool { tag.hasPrefix("N") || tag.hasPrefix("V") || tag.hasPrefix("M") || tag == "IC" }
        var insertable = Set<Int>(), frozen = Set<Int>(), end = 0, wordStart = 0
        // Boundaries inside a stretch the dictionary lists as one word. Kiwi cuts a word it does not know
        // into pieces it does (`한나절` → 한 + 나절, `깜짝거리다` → 깜짝 + 거리 + 이다, `수의사가` → 수 + 의 + 사가),
        // and those pieces then look like a particle or a bound noun in need of a space. The text itself is
        // looked up, so that the answer does not rest on the cut.
        var listedAnswers: [Int: Bool] = [:]
        func listedInside(_ location: Int) -> Bool {
            if let answer = listedAnswers[location] { return answer }
            let answer = isInsideListedWord(location, in: ns, isListed: isListed)
            listedAnswers[location] = answer
            return answer
        }
        // Boundaries that may hide a compound, accepted once the same word shows a required split.
        var compounds: [Int] = [], runOn = false
        func closeWord() {
            if runOn { insertable.formUnion(compounds) }
            compounds = []
            runOn = false
        }
        // Words (a stem with its endings and suffixes, particles aside) of one syllable, in runs of 3+.
        var short = Set<Int>(), run: [Int] = [], unit: (start: Int, range: NSRange)?
        func closeRun() {
            if run.count >= 3 { short.formUnion(run) }
            run = []
        }
        func closeUnit() {
            guard let closing = unit else { return }
            unit = nil
            if (ns.substring(with: closing.range) as String).count == 1 { run.append(closing.start) } else { closeRun() }
        }
        for (index, token) in tokens.enumerated() {
            if word(token.tag), token.tag != "VCP" {
                closeUnit()
                unit = (index, token.range)
            } else if token.tag.hasPrefix("E") || token.tag.hasPrefix("XS") || token.tag == "VCP", let open = unit {
                unit = (open.start, NSUnionRange(open.range, token.range))
            } else if !token.tag.hasPrefix("J") {
                closeUnit()
                closeRun()
            }
        }
        closeUnit()
        closeRun()
        for (index, current) in tokens.enumerated() {
            defer { end = max(end, NSMaxRange(current.range)) }
            if symbolTags.contains(current.tag) {
                frozen.insert(letters(before: current.range.location))
                frozen.insert(letters(before: NSMaxRange(current.range)))
            }
            if current.range.location > end || symbolTags.contains(current.tag) {
                closeWord()
                wordStart = symbolTags.contains(current.tag) ? NSMaxRange(current.range) : current.range.location
            }
            // Only a boundary between whole syllables that the writer left attached.
            guard index > 0, current.range.location == end, end > 0, ns.character(at: end - 1) != 0x20 else { continue }
            let previous = tokens[index - 1]
            // Whether the word so far is a name: Kiwi may cut an unfamiliar one (`채영/NNP 신/NNG`).
            let start = wordStart
            func named() -> Bool { tokens[..<index].reversed().prefix { $0.range.location >= start }.contains { $0.tag == "NNP" } }
            guard word(current.tag), current.tag != "VCP", word(previous.tag) || previous.tag.hasPrefix("J") || previous.tag.hasPrefix("E") else { continue }
            let offset = letters(before: current.range.location)
            if connectors.contains(current.form) {
                insertable.insert(offset)
                continue
            }
            // An elided `하` (`먹는다더라` is 먹 + 는다고 + 하 + 더라) is not a place in the text.
            guard current.range.length > 0 else { continue }
            // Next to a word Kiwi only guessed, its cut is a guess as well (`핼끔거렸다`, `송그리고`). A title
            // after a name is the exception: names are never in a dictionary (`채영신 씨`).
            if unknown.contains(index) || unknown.contains(index - 1), !honorifics.contains(current.form), !titles.contains(current.form) { continue }
            // `-는지`, `-ㄹ지` are endings; the bound noun `지` (time since) follows only `-ㄴ/-은` (`떠난 지`).
            if current.form == "지", current.tag == "NNB", previous.tag == "ETM", ["는", "ᆯ", "을"].contains(where: previous.form.hasSuffix) { continue }
            // `-ㄴ즉` is an ending (`신분인즉`, `땐즉`).
            if current.form == "즉" { continue }
            // A doubled word is one word (`쏼쏼`, `근들근들하는`).
            if current.range.location > wordStart,
               ns.substring(from: current.range.location).hasPrefix(ns.substring(with: NSRange(location: wordStart, length: current.range.location - wordStart))) { continue }
            let next = tokens.indices.contains(index + 1) && tokens[index + 1].range.location <= NSMaxRange(current.range) ? tokens[index + 1] : nil
            // `-ㄹ뿐더러` is one ending. After a stem in ㄹ, `듯` is the ending `-듯` (`떨듯`, `졸듯이`), which Kiwi
            // cannot tell from `-ㄹ 듯` (`떨` + 듯 or `떠` + ㄹ + 듯).
            if current.form == "뿐", next?.form == "더러" { continue }
            if current.form.hasPrefix("듯"), previous.tag == "ETM", previous.form == "ᆯ", index >= 2,
               isWord(ns.substring(with: NSRange(location: tokens[index - 2].range.location,
                                                 length: current.range.location - tokens[index - 2].range.location)), ["VV", "VA"]) { continue }
            // What follows up to the end of the word, when it is itself a particle or an ending, or makes one
            // with the particle before it (`놀다가`, `콧구멍에다`, `선두에서`, `핀셋으로써`, `젖을까`, `계봉이더러`).
            var tailEnd = current.range.location
            while tailEnd < ns.length, (0xAC00...0xD7A3).contains(ns.character(at: tailEnd)) { tailEnd += 1 }
            let tail = ns.substring(with: NSRange(location: current.range.location, length: tailEnd - current.range.location))
            // 제43항: a unit is spaced after a native numeral (`열 살`). After digits or a Sino-Korean numeral
            // it may be attached (다만: `10개`, `삼학년`), as may a clock unit (`두시`).
            let counted = previous.tag == "NR" && current.tag == "NNB" && !clockUnits.contains(current.form)
                && nativeNumerals.contains(where: previous.form.hasSuffix)
            guard previous.form != "제", counted || !["NR", "SN"].contains(previous.tag) else { continue }
            // 제46항: one-syllable words in a run of three or more may be attached (`좀더 큰것`, `한잎 두잎`).
            // A bound noun after a modifier still splits (`할수`), except `것`, which the rule itself lists.
            // `안`·`못` are never joined to the adverb before them (해설: `더못 가`, `잘안 와`).
            let shortRun = short.contains(index) && !(previous.tag == "ETM" && current.tag == "NNB" && current.form != "것")
                && !(current.tag == "MAG" && ["안", "못"].contains(current.form))
            // 제47항: `올듯하다`, `아는척한다` may stay attached.
            let permitted = (current.tag == "NNB" && previous.tag == "ETM" && auxiliaryNouns.contains(current.form)
                                && next.map { ["하", "싶"].contains($0.form) } == true)
                || (current.tag == "NNB" && numeralDeterminers.contains(previous.form) && clockUnits.contains(current.form))
            // Meaning decides: `한번/한 번`, `박씨/박 씨` (and `목화씨`), `-는데/-는 데`, a lone trailing `다`.
            // `거리` is attached to a noun (`반찬거리`); `요` and `그래` after a particle or ending are
            // particles themselves (제17·41항: `날씨는요`, `맑군그래`); `-리만큼` is one ending (제57항).
            // `바` with a particle is the bound noun (`뜻한 바를`); `차` after a noun is a suffix (`사업차`).
            let ambiguous = (current.form == "번" && previous.form == "한")
                || (current.tag == "NNB" && ambiguousBoundNouns.contains(current.form))
                || (current.tag == "NNB" && current.form == "바" && next?.tag.hasPrefix("J") != true)
                || (current.tag == "NNB" && current.form == "차" && previous.tag.hasPrefix("N"))
                || (honorifics.contains(current.form) && !(current.range.location - wordStart >= (current.form == "씨" ? 2 : 3) && named()))
                || (current.form == "요" && previous.tag.hasPrefix("J"))
                || (current.form == "만큼" && previous.tag == "EC" && previous.form.hasSuffix("리"))
                || (current.form == "그래" && previous.tag.hasPrefix("E"))
                || (current.tag == "NNB" && current.form == "거리" && previous.tag.hasPrefix("N"))
                || (current.form == "다" && current.tag == "MAG" && index == tokens.count - 1)
            // Joined, the two are a word Kiwi knows: its analysis of this sentence is the doubtful part.
            let joined = ns.substring(with: NSRange(location: wordStart, length: NSMaxRange(current.range) - wordStart))
            // A unit after a native numeral is spaced whatever the dictionary lists (`한개` is also a kind of dog).
            let counting = current.tag == "NNB" && (counted || numeralDeterminers.contains(previous.form))
            let before = ns.substring(with: NSRange(location: wordStart, length: max(0, current.range.location - wordStart)))
            // Other numeral + noun words are words in their own right (`한나절`, `한술`, `한가지`, `한편`).
            // So is `-ㄹ 수 있다/없다`, whatever noun the joined syllables spell (`갈수`, `살수`).
            let able = current.form == "수" && previous.tag == "ETM" && tokens[(index + 1)...].prefix(3).contains { ["있", "없"].contains($0.form) }
            let unit = (counting && unitNouns.contains(current.form)) || able
            if !unit, listedInside(current.range.location) { continue }
            let listed = unit ? false
                : current.tag.hasPrefix("V") ? isWord(previous.form + current.form, ["VV", "VA", "VX"]) || isWord(before + current.form, ["VV", "VA", "VX"])
                : NSMaxRange(current.range) > wordStart && isWord(joined, ["NNG", "NNP", "NNB", "NP", "MAG", "MM"])
            if shortRun || permitted || ambiguous || listed { continue }
            let afterEnding = previous.tag.hasPrefix("E")
            if previous.tag.hasPrefix("J") || previous.tag == "EF" || (previous.tag == "EC" && !["아", "어", "여"].contains(previous.form)) {
                // An auxiliary Kiwi recognized is spaced as the rule says (제47항: `읽어도 보고`, `먹나 보다`).
                // The older endings `-옵-`, `-오리다`, `-로다` after `이` are the copula (`전답이옵니다`, `문장이로고`).
                if previous.form == "이", tail.hasPrefix("옵") || ["오리다", "오며", "오이다", "올시다", "로고", "로다", "로라", "로구나", "로세", "로소이다"].contains(tail) { continue }
                if previous.form == "으", tail.hasPrefix("옵") || tail.hasPrefix("오") { continue }
                let verbal = tail.count >= 2 && (current.tag == "VX" || ["보", "하"].contains(current.form))
                if current.tag != "NNB", !verbal, isParticle(tail) || isParticle(ns.substring(with: previous.range) + tail) { continue }
                insertable.insert(offset)
                runOn = true
            } else if current.tag == "MAJ" {
                insertable.insert(offset)
            } else if current.tag == "NNB" {
                // After a modifier or a numeral a bound noun is spaced (`할 수`, `한 개`, `몇 개`). After a noun Kiwi
                // gives the same tag to what is a suffix or the tail of a word (`기미년`, `바로크식`, `뼘가량`,
                // `창의병`), so only bound nouns that are never suffixes are split there.
                // `만` after a length of time is the bound noun (`사흘 만에`); elsewhere `만에` is two particles.
                let elapsed = current.form == "만" && next?.form == "에"
                    && (["NNB", "NR", "SN"].contains(previous.tag) || durations.contains(previous.form))
                // `내` needs its particle (`기간 내에`); bare, it ends many names of places (`새끼내 사람들`).
                let bound = boundAfterNoun.contains(current.form) && (current.form != "내" || next?.tag.hasPrefix("J") == true)
                if previous.tag == "ETM" || previous.tag == "MM" || counting || bound || honorifics.contains(current.form) || elapsed {
                    insertable.insert(offset)
                } else {
                    compounds.append(offset)
                }
            } else if afterEnding {
                compounds.append(offset)
            } else if previous.tag == "MAG", ["안", "못"].contains(previous.form), current.tag.hasPrefix("V") {
                insertable.insert(offset)
            } else if previous.tag == "MAG", current.tag == "MAG", ["안", "못"].contains(current.form) {
                // 제46항 해설: `더못 가`, `잘안 와` are not permitted joins.
                insertable.insert(offset)
            } else if current.tag == "NNG", previous.tag.hasPrefix("N"),
                      (locationNouns.contains(current.form) && previous.range.length >= 2 && next?.tag.hasPrefix("J") != false)
                        || (previous.tag == "NNP" && titles.contains(current.form)) {
                insertable.insert(offset)
            } else if splitsUnlistedVerbs, previous.tag == "NNG", objectVerbs.contains(current.form), next?.tag.hasPrefix("E") == true {
                // Noun + verb that no dictionary lists as one verb (`밥먹었다` → `밥 먹었다`); listed ones
                // (`도망치다`, `낮잡다`) never get here. Kiwi cuts unknown nouns into a noun and a short "verb"
                // (`양념감` → 양념 + 가 + ㅁ, `밥빼기`), so only verbs that are unmistakable are split.
                insertable.insert(offset)
            } else {
                compounds.append(offset)
            }
        }
        closeWord()
        return (insertable, frozen)
    }

    /// 제34항: a stem ending in ㅏ·ㅓ·ㅕ always contracts with `-아/-어, -았-/-었-` (`가았다` → `갔다`).
    /// ㅐ·ㅔ stems may stay open (`개어`). `나아·저어·자아` are skipped: they are the ㅅ-irregular
    /// `낫다·젓다·잣다`, which Kiwi can also read as `나다·저다·자다`.
    static func hasUncontractedEnding(_ tokens: [(form: String, tag: String, range: NSRange)], in text: String) -> Bool {
        let ns = text as NSString
        for index in tokens.indices.dropFirst() {
            let (stem, ending) = (tokens[index - 1], tokens[index])
            guard ["VV", "VA", "VX"].contains(stem.tag), !["하", "나", "저", "자"].contains(stem.form), ns.substring(with: stem.range) == stem.form,
                  ending.tag.hasPrefix("E"), ending.range.location == NSMaxRange(stem.range), ending.range.length > 0,
                  let last = stem.form.unicodeScalars.last?.value, (0xAC00...0xD7A3).contains(last), (last - 0xAC00) % 28 == 0,
                  let initial = ending.form.first, ns.substring(with: NSRange(location: ending.range.location, length: 1)) == String(initial) else { continue }
            let vowel = (last - 0xAC00) / 28 % 21
            if (vowel == 0 && "아았".contains(initial)) || ([4, 6].contains(vowel) && "어었".contains(initial)) { return true }
            // 제35항 해설: `오다` alone among ㅗ stems is written only in its contracted form (`오았다` → `왔다`).
            if stem.form == "오", "아았".contains(initial) { return true }
        }
        return false
    }

    /// 제11항 다만: after a vowel or ㄴ, `렬·률` are written `열·율` (`나열`, `비율`, `실패율`); after any
    /// other final they keep ㄹ (`합격률`, `법률`). `열` is left alone because it is also 熱 (`정열`, `발열`).
    static func liquidInitialEdits(_ tokens: [(form: String, tag: String, range: NSRange)], in text: String) -> [(range: NSRange, text: String)] {
        let ns = text as NSString
        var edits: [(range: NSRange, text: String)] = []
        for token in tokens where ["NNG", "XSN"].contains(token.tag) && token.range.length > 0 && NSMaxRange(token.range) >= 2 {
            let last = NSRange(location: NSMaxRange(token.range) - 1, length: 1)
            let previous = ns.character(at: last.location - 1)
            guard (0xAC00...0xD7A3).contains(previous) else { continue }
            let final = Int(previous - 0xAC00) % 28
            let open = final == 0 || final == 4
            switch (ns.substring(with: last), open) {
            case ("률", true): edits.append((last, "율"))
            case ("렬", true): edits.append((last, "열"))
            case ("율", false): edits.append((last, "률"))
            default: break
            }
        }
        return edits
    }

    /// Endings the regulations fix by form alone:
    /// - 제15항 붙임 2: the final ending after `-시-` is `-오`, not `요` (`오시요` → `오시오`).
    /// - 제56항 1: a past event takes `-더라, -던데` (`춥드라`, `잘하든데`); `얼마나 놀랐든지 몰라` is `-던지`.
    /// - 제56항 2: a choice takes `-든지`, so `-던지` repeated in one sentence is `-든지` (`가던지 오던지`).
    /// - 표준어 규정 제25항: `안절부절하다` is `안절부절못하다`.
    /// A single `-든`, `-든가`, `-던지` depends on the meaning and is left to the writer.
    /// - 표준어 규정 제11·17·25항: `-읍니다, -구료, -게시리, -지만서도` are `-습니다, -구려, -게끔, -지만`.
    private static let pastEndings = ["드라": "더라", "든데": "던데", "읍니다": "습니다", "구료": "구려", "게시리": "게끔", "지만서도": "지만"]
    /// 표준어 규정 제17항: `-(으)ㄹ려고` is `-(으)려고` (`할려고` → `하려고`). The ㄹ sits under the stem,
    /// so the word is joined again. A ㄹ stem keeps its own ㄹ (`살려고`), which Kiwi reads as `살` + `려고`.
    static let attachedEndings = ["ᆯ려고/EC": "려고", "을려고/EC": "으려고"]
    /// 표준어 규정 제16항: the short stems `머물-, 서둘-, 서툴-` do not take a vowel ending
    /// (`머물었다` → `머물렀다`); before a consonant both are standard (`머물고`, `머무르고`).
    static let fullStems = ["머물": "머무르", "서둘": "서두르", "서툴": "서투르"]
    private static let degreeAdverbs: Set<String> = ["얼마나", "어찌나"]

    static func endingEdits(_ tokens: [(form: String, tag: String, range: NSRange)], in text: String) -> [(range: NSRange, text: String)] {
        let ns = text as NSString
        var edits: [(range: NSRange, text: String)] = []
        func written(_ token: (form: String, tag: String, range: NSRange)) -> Bool {
            token.range.length == (token.form as NSString).length && ns.substring(with: token.range) == token.form
        }
        var sentence: [Int] = []
        func closeSentence() {
            defer { sentence = [] }
            let degree = sentence.contains { degreeAdverbs.contains(tokens[$0].form) }
            let choices = sentence.filter { tokens[$0].form == "던지" && tokens[$0].tag == "EC" && written(tokens[$0]) }
            if !degree, choices.count >= 2 {
                for index in choices { edits.append((NSRange(location: tokens[index].range.location, length: 1), "든")) }
            }
            for index in sentence where degree && tokens[index].form == "든지" && tokens[index].tag == "EC" && written(tokens[index])
                && tokens.indices.contains(index + 1) && tokens[index + 1].form == "모르" {
                edits.append((NSRange(location: tokens[index].range.location, length: 1), "던"))
            }
        }
        for (index, token) in tokens.enumerated() {
            if token.tag == "SF" { closeSentence(); continue }
            sentence.append(index)
            if token.form == "하", token.tag.hasPrefix("XS") || token.tag.hasPrefix("V"), index > 0, tokens[index - 1].form == "안절부절",
               NSMaxRange(tokens[index - 1].range) == token.range.location {
                edits.append((NSRange(location: token.range.location, length: 0), "못"))
            }
            guard token.tag.hasPrefix("E"), written(token) else { continue }
            if let standard = pastEndings[token.form] {
                edits.append((token.range, standard))
            } else if token.form == "요", token.tag == "EF", index > 0, tokens[index - 1].tag == "EP",
                      ["시", "으시"].contains(tokens[index - 1].form), NSMaxRange(tokens[index - 1].range) == token.range.location {
                edits.append((token.range, "오"))
            }
        }
        closeSentence()
        return edits
    }

    /// 한글 맞춤법 제51항: an adverb ending is `-이` after a ㅅ final, a repeated noun, an adverb or a
    /// non-`-하다` stem (`깨끗이`, `곳곳이`, `일찍이`, `많이`) and `-히` after a `-하다` root (`꼼꼼히`).
    /// Kiwi splits misspelled adverbs into root + 이/히. A `-하다` root (XR) not ending in ㄱ follows the
    /// rule alone (`간편히` is not a listed adverb); every other swap also needs the result to be a listed
    /// adverb, since ㄱ finals go both ways (`깊숙이`, `넉넉히`).
    static func adverbSuffixEdits(_ tokens: [(form: String, tag: String, range: NSRange)], in text: String,
                                  isAdverb: (String) -> Bool, takesHada: (String) -> Bool) -> [(range: NSRange, text: String)] {
        let ns = text as NSString
        var edits: [(range: NSRange, text: String)] = []
        for index in tokens.indices.dropFirst() {
            let (root, suffix) = (tokens[index - 1], tokens[index])
            // Kiwi reads the `이` of a misspelled adverb as a subject particle after a root or an adverb
            // (`과감이`, `가만이`). After a noun it may really be one (`급이 다르다`), so that is left alone.
            let particle = suffix.form == "이" && ["JKS", "XSN"].contains(suffix.tag) && ["XR", "MAG"].contains(root.tag)
            guard ["이", "히"].contains(suffix.form), suffix.tag == "XSM" || particle || (suffix.tag == "EC" && root.tag.hasPrefix("VA")),
                  suffix.range.location == NSMaxRange(root.range), suffix.range.length == 1,
                  ns.substring(with: suffix.range) == suffix.form,
                  let last = root.form.unicodeScalars.last?.value, (0xAC00...0xD7A3).contains(last) else { continue }
            let other = suffix.form == "이" ? "히" : "이"
            // The whole word up to the suffix: Kiwi cuts unknown roots apart (`가/XPN 붓/NNG 히`).
            var start = root.range.location
            while start > 0, ns.character(at: start - 1) != 0x20, (0xAC00...0xD7A3).contains(ns.character(at: start - 1)) { start -= 1 }
            let whole = ns.substring(with: NSRange(location: start, length: suffix.range.location - start))
            if !isAdverb(whole + suffix.form), isAdverb(whole + other) {
                edits.append((suffix.range, other))
                continue
            }
            guard !particle else { continue }
            // Kiwi may split a repeated noun into two tokens (`틈/NNG 틈/NNG 히`).
            let doubled = index >= 2 && tokens[index - 2].form == root.form && tokens[index - 2].tag == "NNG"
                && NSMaxRange(tokens[index - 2].range) == root.range.location
            let rootStart = doubled ? tokens[index - 2].range.location : root.range.location
            let rootText = ns.substring(with: NSRange(location: rootStart, length: NSMaxRange(root.range) - rootStart))
            let half = rootText.count / 2
            let repeated = root.tag == "NNG" && rootText.count >= 2 && rootText.count % 2 == 0 && rootText.prefix(half) == rootText.suffix(half)
            let final = Int(last - 0xAC00) % 28
            let expected: String, ruleOnly: Bool
            if final == 19 || repeated || root.tag.hasPrefix("VA") { (expected, ruleOnly) = ("이", false) }
            else if takesHada(root.form) { (expected, ruleOnly) = ("히", root.tag == "XR" && ![1, 2, 24].contains(final)) }
            else if root.tag == "MAG" { (expected, ruleOnly) = ("이", false) }
            else { continue }
            // An adverb the dictionary lists as written stands (`작히`).
            if expected != suffix.form, !isAdverb(rootText + suffix.form), ruleOnly || isAdverb(rootText + expected) {
                edits.append((suffix.range, expected))
            }
        }
        return edits
    }

    /// 한글 맞춤법 제40항: when `하` of `-하다` contracts, it drops entirely after a [ㄱ·ㄷ·ㅂ] final
    /// (`넉넉지`, `생각건대`, `깨끗지`) and otherwise merges as an aspirate (`흔치`, `간편케`, `회상컨대`).
    /// Kiwi already analyzes both spellings as stem + `하` + ending, so only the surface ending is fixed.
    /// Fully spelled `하지` and lexicalized adverbs (`요컨대`, `결코`) are untouched.
    private static let contractedEndings: [String: String] = ["지": "치", "건대": "컨대", "게": "케", "도록": "토록", "다": "타"]
    /// Finals pronounced [ㄱ·ㄷ·ㅂ]: ㄱ ㄲ ㄳ ㄷ ㄺ ㄼ ㄿ ㅂ ㅄ ㅅ ㅆ ㅈ ㅊ ㅋ ㅌ ㅍ.
    private static let obstruentFinals: Set<Int> = [1, 2, 3, 7, 9, 11, 14, 17, 18, 19, 20, 22, 23, 24, 25, 26]

    static func contractedHaEdits(_ tokens: [(form: String, tag: String, range: NSRange)], in text: String,
                                  takesHada: (String) -> Bool = { _ in true }) -> [(range: NSRange, text: String)] {
        let ns = text as NSString
        var edits: [(range: NSRange, text: String)] = []
        for index in tokens.indices.dropFirst(2) {
            let (stem, ha, ending) = (tokens[index - 2], tokens[index - 1], tokens[index])
            guard ["XR", "NNG"].contains(stem.tag), ha.form == "하", ["XSA", "XSV"].contains(ha.tag),
                  let aspirated = contractedEndings[ending.form], ending.tag.hasPrefix("E"),
                  ha.range.location == NSMaxRange(stem.range), ending.range.location == ha.range.location,
                  ha.range.length <= 1, ending.range.length == (ending.form as NSString).length,
                  let last = ns.substring(with: stem.range).unicodeScalars.last?.value, (0xAC00...0xD7A3).contains(last) else { continue }
            let surface = ns.substring(with: ending.range)
            // `그러다`, `나무래다` also parse as root + dropped `하` + `다`; `-타` is never suggested.
            guard surface == aspirated || (surface == ending.form && ending.form != "다") else { continue }
            // Kiwi also supplies a `하` after a stem it does not know (`곱다랗게`, `흘게`), so the stem must be
            // one that takes `-하다`; none ends in ㅎ.
            guard Int(last - 0xAC00) % 28 != 27, takesHada(stem.form) else { continue }
            let expected = obstruentFinals.contains(Int(last - 0xAC00) % 28) ? ending.form : aspirated
            if surface != expected { edits.append((ending.range, expected)) }
        }
        return edits
    }

    /// Word boundaries decided by the orthography rules rather than by Kiwi's spacing model.
    /// `joins` are letter offsets that must not hold a space: required joins (any input) and
    /// permitted joins (only where the source was already attached). `splits` require a space.
    /// - 제47항: `-어 지다` and adjective + `-어 하다` are written together (`지워진다`, `예뻐한다`);
    ///   a phrase + `-어 하다` is spaced (`먹고 싶어 하다`); other `-아/-어` + auxiliaries may be
    ///   written either way, so an attached source (`꺼져간다`) is kept, except after a derived
    ///   predicate of three or more syllables (`공부해 보아라`).
    /// - 제42항: `뿐·대로·만큼` after a nominal are particles (`남자뿐`), after a modifier bound nouns.
    /// - A Sino-Korean noun with a suffix-like syllable (`수출량`, `생산력`) is one word, not `수출 량`.
    ///   Ordinary one-syllable nouns still split (`책상위에` → `책상 위에`); names have separate protection.
    private static let sinoNounSuffixes: Set<String> = ["량", "률", "율", "력"]
    private static let nominalParticles: Set<String> = ["뿐", "대로", "만큼"]
    /// Native numeral determiners Kiwi tags MM after a numeral (`열/NR 두/MM`).
    private static let numeralDeterminers: Set<String> = ["한", "두", "세", "네", "서", "석", "너", "넉", "닷", "엿"]
    /// 제44항 group units: a number may be spaced after these (`십이억 삼천`).
    private static let numeralGroupUnits = ["만", "억", "조", "경"]

    static func orthographySpacing(_ tokens: [(form: String, tag: String, range: NSRange)], in text: String) -> (joins: Set<Int>, splits: Set<Int>) {
        let ns = text as NSString
        func letters(before location: Int) -> Int { ns.substring(to: location).filter { $0 != " " }.count }
        func attached(_ location: Int) -> Bool { location > 0 && ns.character(at: location - 1) != 0x20 }
        func syllables(_ range: NSRange) -> Int { ns.substring(with: range).count }
        func nominal(_ tag: String) -> Bool { ["NNG", "NNP", "NP", "NR", "SN"].contains(tag) }
        var joins = Set<Int>(), splits = Set<Int>()
        for index in tokens.indices.dropFirst() {
            let (current, previous) = (tokens[index], tokens[index - 1])
            let boundary = current.range.location
            guard boundary > 0, boundary < ns.length, NSMaxRange(previous.range) <= boundary else { continue }
            let offset = letters(before: boundary)
            if current.tag == "VX", previous.tag == "EC", ["아", "어", "여"].contains(previous.form) {
                let stem = index >= 2 ? tokens[index - 2].tag : ""
                let adjective = stem.hasPrefix("VA") || stem == "XSA"
                // 제47항 해설: after a derived predicate the auxiliary is spaced, unless the predicate's form
                // has only two syllables (`공부해 보아라`, but `구해본다`). Kiwi marks `-하다` words as noun + 하.
                let derived = index >= 3 && stem.hasPrefix("XS") && tokens[index - 2].form == "하"
                    && ["NNG", "XR"].contains(tokens[index - 3].tag) && syllables(tokens[index - 3].range) >= 2
                // What follows `지` must be its endings: with a noun or a case particle there, Kiwi has read the
                // beginning of another word as the auxiliary (`피하여 지선`, `거북하여 지게를`, `갖추어 진달하시면`).
                var reach = NSMaxRange(current.range), later = index + 1, auxiliary = true
                while later < tokens.count, tokens[later].range.location <= reach, !symbolTags.contains(tokens[later].tag) {
                    let tag = tokens[later].tag
                    if tag.hasPrefix("N") || tag.hasPrefix("M") || tag == "XSN" || (tag.hasPrefix("JK") && tokens[later - 1].tag == "EC") { auxiliary = false }
                    reach = max(reach, NSMaxRange(tokens[later].range))
                    later += 1
                }
                if (current.form == "지" && auxiliary) || (current.form == "하" && adjective) { joins.insert(offset) }
                else if current.form == "하", stem.hasPrefix("VV") || stem.hasPrefix("VX") { splits.insert(offset) }
                else if current.form != "하", derived, attached(boundary) { splits.insert(offset) }
                else if current.form != "하", attached(boundary) { joins.insert(offset) }
            } else if current.tag == "VX", current.form == "싶", previous.tag == "NNB", previous.form == "성" {
                // `성싶다` is one word (제47항).
                joins.insert(offset)
            } else if current.tag == "VCP", current.range.length > 0, nominal(previous.tag), !attached(boundary) {
                // 제41항: `이다` is a particle (`꽃 입니다` → `꽃입니다`).
                joins.insert(offset)
            } else if current.form == "하", ["VX", "XSA", "XSV"].contains(current.tag), previous.tag.hasPrefix("J"), index >= 2,
                      tokens[index - 2].tag == "NNB", auxiliaryNouns.contains(tokens[index - 2].form), attached(boundary) {
                // 제47항 다만: with a particle in between, the auxiliary is spaced (`올 듯도 하다`).
                splits.insert(offset)
            } else if current.tag == "NNB", nominalParticles.contains(current.form), nominal(previous.tag) {
                joins.insert(offset)
            } else if attached(boundary), current.tag == "NNB", current.form == "거", previous.tag == "ETM",
                      tokens.indices.contains(index + 1), tokens[index + 1].tag == "JKO", tokens[index + 1].range.location == boundary {
                // `그럴걸` (ending -ㄹ걸, 제53항) and `먹을 걸` (것을) differ only in meaning; keep the writer's choice.
                joins.insert(offset)
            } else if attached(boundary), current.tag == "NNG", previous.tag.hasPrefix("NN"), previous.tag != "NNB",
                      Self.sinoNounSuffixes.contains(current.form), syllables(previous.range) >= 2 {
                joins.insert(offset)
            } else if attached(boundary), NSMaxRange(previous.range) == boundary, current.tag.hasPrefix("J") {
                // 제41항: a particle stays on the word before it. Kiwi's spacing re-analyzes the sentence
                // on its own and can read `렌즈가방의` as `렌즈 가방의`.
                joins.insert(offset)
            } else if attached(boundary), NSMaxRange(previous.range) == boundary, previous.tag == "NR",
                      current.tag == "NR" || (current.tag == "MM" && Self.numeralDeterminers.contains(current.form)),
                      !Self.numeralGroupUnits.contains(where: previous.form.hasSuffix) {
                // 제44항: numbers are spaced by 만 groups, so `열두` and `스물다섯` are one word.
                joins.insert(offset)
            }
        }
        return (joins, splits)
    }

    /// Kiwi's spacing API must not change characters, names, numbers, URLs or edge whitespace.
    static func preserveProtectedSpacing(source: String, candidate: String, protected: [NSRange], preservingSpacesAt retainedSpaces: Set<Int> = [],
                                         keepingJoinedAt joins: Set<Int> = [], splittingAt splits: Set<Int> = [],
                                         insertableAt insertable: Set<Int>? = nil, frozenAt frozen: Set<Int> = []) -> String {
        let letters = Array(source.filter { $0 != " " })
        guard letters == Array(candidate.filter { $0 != " " }) else { return source }
        func spaces(_ value: String) -> Set<Int> {
            var positions = Set<Int>(), index = 0
            for character in value {
                if character == " " { positions.insert(index) } else { index += 1 }
            }
            return positions
        }
        let original = spaces(source)
        var proposed = spaces(candidate)
        var locked: Set<Int> = [0, letters.count]
        let ns = source as NSString
        // Only internal boundaries are locked. Spaces before/after the protected span may change.
        for range in protected where range.location >= 0 && NSMaxRange(range) <= ns.length {
            let start = ns.substring(to: range.location).filter { $0 != " " }.count
            let length = ns.substring(with: range).filter { $0 != " " }.count
            if length > 1 { locked.formUnion((start + 1)..<(start + length)) }
        }
        if let insertable { proposed = proposed.filter { original.contains($0) || insertable.contains($0) } }
        proposed.subtract(frozen)
        proposed.formUnion(original.intersection(frozen))
        proposed.subtract(locked)
        proposed.formUnion(original.intersection(locked))
        proposed.formUnion(original.intersection(retainedSpaces))
        proposed.subtract(joins.subtracting(locked))
        proposed.formUnion(splits.subtracting(locked))
        var output = ""
        for index in 0...letters.count {
            if proposed.contains(index) { output += " " }
            if index < letters.count { output.append(letters[index]) }
        }
        return output
    }
}
