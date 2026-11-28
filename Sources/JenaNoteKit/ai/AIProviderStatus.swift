import Foundation

/// 설정에 보이는 AI 하나의 상태. 로그인 여부는 사용량이 들지 않는 확인 방법이 있는 AI 만 바로 안다.
enum AIProviderLoginState: Equatable {
    case notInstalled
    case checking
    case loggedIn
    case loggedOut
    /// 상태 명령이 없는 AI — 재확인(짧은 요청)으로만 알 수 있다.
    case unknown
    case failed(String)
}

enum AIProviderStatus {
    /// 사용량 없이 로그인 여부를 알려 주는 명령. 없으면 nil.
    static func statusArguments(for provider: AIProvider) -> [String]? {
        switch provider {
        case .claude: return ["auth", "status"]
        case .codex: return ["login", "status"]
        case .gemini, .grok, .local: return nil
        }
    }

    /// 상태 명령의 결과를 읽는다. 판단할 수 없으면 nil.
    static func isLoggedIn(provider: AIProvider, status: Int32, stdout: String) -> Bool? {
        switch provider {
        case .claude:
            guard let data = stdout.data(using: .utf8),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let loggedIn = json["loggedIn"] as? Bool else { return status == 0 ? nil : false }
            return loggedIn
        case .codex:
            // `codex login status` 는 로그인돼 있으면 0 으로 끝나고 "Logged in using …" 을 출력한다.
            return status == 0 && stdout.localizedCaseInsensitiveContains("logged in")
                && !stdout.localizedCaseInsensitiveContains("not logged in")
        case .gemini, .grok, .local:
            return nil
        }
    }

    /// 사용량 없는 확인. 상태 명령이 없는 AI 는 설치 여부만 보고 `.unknown` 을 돌려준다.
    static func check(_ provider: AIProvider, completion: @escaping (AIProviderLoginState) -> Void) -> AIProcess? {
        guard let executable = AISettings.executable(for: provider) else { completion(.notInstalled); return nil }
        guard let arguments = statusArguments(for: provider) else { completion(.unknown); return nil }
        let process = AIProcess()
        process.run(executable: executable, arguments: arguments, timeout: 15,
                    environmentOverrides: provider.environmentOverrides) { result in
            DispatchQueue.main.async {
                switch result {
                case .failure: completion(.unknown)
                case .success(let output):
                    switch isLoggedIn(provider: provider, status: output.status, stdout: output.stdout) {
                    case .some(true): completion(.loggedIn)
                    case .some(false): completion(.loggedOut)
                    case .none: completion(.unknown)
                    }
                }
            }
        }
        return process
    }
}
