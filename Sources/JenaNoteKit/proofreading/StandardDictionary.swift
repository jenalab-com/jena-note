import Foundation

/// Headwords of the 표준국어대사전, used to check a spelling, never to judge an unlisted one wrong:
/// names, new words and a writer's own coinages are not in any dictionary.
///
/// The lists are sorted text files, one headword per line (`Vendor/Stdict`). They are mapped into
/// memory and searched by bisection, so nothing is loaded until a word is looked up.
final class StandardDictionary: @unchecked Sendable {
    private let words: Data
    private let phrases: Data
    private let loanwords: Data
    private let adverbs: Data

    /// `nil` when the lists are missing: a packaging error the engine reports, not a reason to guess.
    init?(folder: URL) {
        guard let words = try? Data(contentsOf: folder.appendingPathComponent("stdict-words.txt"), options: .alwaysMapped),
              let phrases = try? Data(contentsOf: folder.appendingPathComponent("stdict-phrases.txt"), options: .alwaysMapped),
              let loanwords = try? Data(contentsOf: folder.appendingPathComponent("stdict-loanwords.txt"), options: .alwaysMapped),
              let adverbs = try? Data(contentsOf: folder.appendingPathComponent("stdict-adverbs.txt"), options: .alwaysMapped),
              !words.isEmpty else { return nil }
        self.words = words
        self.phrases = phrases
        self.loanwords = loanwords
        self.adverbs = adverbs
    }

    /// A headword that is one word (`도망치다`, `그동안`, `눈앞`): spacing it is an error.
    func isWord(_ form: String) -> Bool { Self.contains(form, in: words) }

    /// A headword written as a phrase that may also be joined (`종결 어미`, `종결어미`): both are right.
    func isPhrase(_ form: String) -> Bool { Self.contains(form, in: phrases) }

    /// A headword the dictionary marks as a loanword (`카페`, `서비스`, `주스`).
    func isLoanword(_ form: String) -> Bool { Self.contains(form, in: loanwords) }

    /// A headword with a sense as an adverb (`깨끗이`, `그윽이`); `쓸쓸이`, a noun, is not one.
    func isAdverb(_ form: String) -> Bool { Self.contains(form, in: adverbs) }

    /// Either of the two: the joined form is at least acceptable.
    func isListed(_ form: String) -> Bool { isWord(form) || isPhrase(form) }

    /// Bisection over newline-separated lines sorted by UTF-8 bytes.
    static func contains(_ form: String, in data: Data) -> Bool {
        let key = Array(form.utf8)
        guard !key.isEmpty else { return false }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            var low = 0, high = bytes.count
            while low < high {
                var start = (low + high) / 2
                while start > low, bytes[start - 1] != 0x0A { start -= 1 }
                var end = start
                while end < high, bytes[end] != 0x0A { end += 1 }
                let line = bytes[start..<end]
                if line.elementsEqual(key) { return true }
                if line.lexicographicallyPrecedes(key) { low = end + 1 } else { high = start }
            }
            return false
        }
    }
}
