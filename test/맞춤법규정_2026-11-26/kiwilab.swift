// Kiwi 동작 실험 도구. 표준 입력의 각 줄을 분석해 형태소(오타 비용 *)와 kiwi_space 결과를 적는다.
// 사용: kiwilab <모델 폴더> [--dict <사용자 사전>] [--typo <KIWI_TYPO_* 번호>] [--plain]
//   --plain  빌더를 거치지 않고 앱의 예전 방식(kiwi_init)으로 연다.
import Foundation
import Kiwi

@main struct KiwiLab {
    static func main() {
        var arguments = Array(CommandLine.arguments.dropFirst())
        let model = arguments.removeFirst()
        var dict: String?, typoSet = Int32(KIWI_TYPO_BASIC_TYPO_SET), plain = false
        while !arguments.isEmpty {
            switch arguments.removeFirst() {
            case "--dict": dict = arguments.removeFirst()
            case "--typo": typoSet = Int32(arguments.removeFirst())!
            case "--plain": plain = true
            default: break
            }
        }
        let options = Int32(KIWI_BUILD_LOAD_DEFAULT_DICT | KIWI_BUILD_LOAD_MULTI_DICT)
        let handle: OpaquePointer
        if plain {
            handle = kiwi_init(model, 1, options, 0)!
        } else {
            let builder = kiwi_builder_init(model, 1, options, 0)!
            if let dict {
                let added = kiwi_builder_load_dict(builder, dict)
                FileHandle.standardError.write("dict entries: \(added) \(added < 0 ? String(cString: kiwi_error()) : "")\n".data(using: .utf8)!)
            }
            handle = kiwi_builder_build(builder, nil, 0)!
            kiwi_builder_close(builder)
        }
        let typos = typoSet == 0 ? nil : kiwi_typo_prepare(kiwi_typo_get_default(typoSet))
        while let line = readLine() {
            var option = kiwi_analyze_option_t()
            option.match_options = Int32(KIWI_MATCH_ALL | KIWI_MATCH_OOV_CHR_MODEL)
            option.typo_transformer = typos
            option.typo_threshold = 2.5
            guard let result = kiwi_analyze(handle, line, 1, option, nil) else { print("ERR"); continue }
            let tokens = (0..<kiwi_res_word_num(result, 0)).map { index -> String in
                let cost = kiwi_res_typo_cost(result, 0, index)
                return "\(String(cString: kiwi_res_form(result, 0, index)))/\(String(cString: kiwi_res_tag(result, 0, index)))"
                    + "@\(kiwi_res_position(result, 0, index))+\(kiwi_res_length(result, 0, index))" + (cost > 0 ? "*\(cost)" : "")
            }.joined(separator: " ")
            kiwi_res_close(result)
            let spaced = kiwi_space(handle, line, 1).map { pointer -> String in
                defer { kiwi_free_string(pointer) }
                return String(cString: pointer)
            } ?? "ERR"
            print("\(line)\n    \(tokens)\n    space: \(spaced)")
        }
    }
}
