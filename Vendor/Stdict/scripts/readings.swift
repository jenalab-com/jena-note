// 표준 입력의 줄(첫 칸이 형태)마다, 추가 사전 없는 Kiwi가 그 꼴을 어떻게 읽는지 붙여 적는다: `꼴/품사/아는말(1|0)` …
import Foundation
import Kiwi
@main struct Readings {
    static func main() {
        let handle = kiwi_init(CommandLine.arguments[1], 1, Int32(KIWI_BUILD_LOAD_DEFAULT_DICT | KIWI_BUILD_LOAD_MULTI_DICT), 0)!
        var options = kiwi_analyze_option_t()
        options.match_options = Int32(KIWI_MATCH_ALL | KIWI_MATCH_OOV_CHR_MODEL)
        while let line = readLine() {
            let form = String(line.split(separator: "\t", omittingEmptySubsequences: false)[0])
            guard let result = kiwi_analyze(handle, form, 1, options, nil) else { print(line + "\t?"); continue }
            var cells: [String] = []
            for index in 0..<kiwi_res_word_num(result, 0) {
                let id = kiwi_res_morpheme_id(result, 0, index, handle)
                cells.append("\(String(cString: kiwi_res_form(result, 0, index)))/\(String(cString: kiwi_res_tag(result, 0, index)))/\(id >= 64 ? 1 : 0)")
            }
            kiwi_res_close(result)
            print(line + "\t" + cells.joined(separator: " "))
        }
    }
}
