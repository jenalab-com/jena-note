// 규정 예시 목록(TSV: 항, 종류, 입력, 기대, 비고)을 실제 교정 엔진에 넣고 결과를 견준다.
// 빌드·실행은 같은 폴더의 README.md 참고. 통과한 줄은 세기만 하고, 어긋난 줄은 형태소 분석과 함께 적는다.
import Foundation
import Kiwi
struct AIError: LocalizedError { let message: String; var errorDescription: String? { message } }
enum L10n { static func tr(_ key: String) -> String { key } }
extension Bundle { static var module: Bundle { .main } }

/// 엔진과 같은 사전·오타 규칙으로 분석한다(엔진이 막아 둔 형태소 목록만 빠진다).
func dump(_ handle: OpaquePointer, _ typos: OpaquePointer, _ text: String) -> String {
    var options = kiwi_analyze_option_t()
    options.match_options = Int32(KIWI_MATCH_ALL | KIWI_MATCH_OOV_CHR_MODEL)
    options.typo_transformer = typos
    options.typo_threshold = 2.5
    options.dialect_cost = 3
    guard let result = kiwi_analyze(handle, text, 1, options, nil) else { return "ERR" }
    defer { kiwi_res_close(result) }
    return (0..<kiwi_res_word_num(result, 0)).map { index in
        let cost = kiwi_res_typo_cost(result, 0, index)
        return "\(String(cString: kiwi_res_form(result, 0, index)))/\(String(cString: kiwi_res_tag(result, 0, index)))" + (cost > 0 ? "*" : "")
    }.joined(separator: " ")
}

@main struct RegulationProbe {
    static func main() async throws {
        let model = CommandLine.arguments[1]
        let rows = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
            .split(separator: "\n").dropFirst().map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        let engine = KiwiProofreadingEngine(modelURL: { URL(fileURLWithPath: model, isDirectory: true) })
        let builder = kiwi_builder_init(model, 1, Int32(KIWI_BUILD_LOAD_DEFAULT_DICT | KIWI_BUILD_LOAD_MULTI_DICT), 0)!
        for dictionary in KiwiProofreadingEngine.orthographyDictionaries(beside: URL(fileURLWithPath: model, isDirectory: true)) {
            precondition(KiwiProofreadingEngine.load(dictionary, into: builder) != nil, dictionary.lastPathComponent)
        }
        let handle = kiwi_builder_build(builder, nil, 0)!
        kiwi_builder_close(builder)
        let typos = KiwiProofreadingEngine.prepareTypos()!
        var counts: [String: Int] = [:]
        for row in rows where row.count >= 4 {
            let (article, kind, input, expected) = (row[0], row[1], row[2], row[3])
            let output = try await engine.check(input)
            // KEEP: OK 그대로 / CHANGED 바꿈(오탐). FIX: PASS 고침 / MISS 그대로 둠 / WRONG 다르게 바꿈.
            // GAP(알려진 한계): MISS는 예상한 결과라 세기만 한다.
            let mark = kind == "KEEP" ? (output == expected ? "OK" : "CHANGED")
                                      : (output == expected ? "PASS" : (output == input ? "MISS" : "WRONG"))
            if kind == "GAP", mark == "MISS" { counts["GAP MISS", default: 0] += 1; continue }
            counts["\(kind) \(mark)", default: 0] += 1
            guard mark != "OK", mark != "PASS" else { continue }
            print("[\(mark)]\t\(article)\t\(kind)\t\(input)\t→ \(output)" + (kind == "KEEP" ? "" : "\t(기대: \(expected))"))
            print("\t\ttokens: \(dump(handle, typos, input))")
        }
        print("")
        for key in counts.keys.sorted() { print("\(key): \(counts[key]!)") }
    }
}
