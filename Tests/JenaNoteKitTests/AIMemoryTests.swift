import AppKit
import XCTest
@testable import JenaNoteKit

final class AIMemoryTests: XCTestCase {
    private var root: URL!
    private var savedSend: AIMemorySummarizer.Send!
    private var savedPaths: [AIProvider: String] = [:]

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        savedSend = AIMemorySummarizer.shared.send
        for provider in AIProvider.allCases { savedPaths[provider] = AISettings.customPath(for: provider) }
    }

    override func tearDown() {
        AIMemorySummarizer.shared.send = savedSend
        for (provider, path) in savedPaths { AISettings.setPath(path, for: provider) }
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func entry(_ provider: AIProvider, tab: String, _ role: String, _ text: String, at seconds: TimeInterval) -> AIMemoryEntry {
        AIMemoryEntry(time: Date(timeIntervalSince1970: 1_800_000_000 + seconds), provider: provider.rawValue,
                      tab: tab, role: role, text: text, document: "1화")
    }

    private func wait(_ condition: () -> Bool, seconds: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    }

    func testFolderLivesInsideTheWorkOrAppSupportForOutside() {
        let key = root.appendingPathComponent("등대지기").path
        XCTAssertEqual(AIMemoryStore.directory(forWorkKey: key).path, key + "/.jenanote/memory")
        XCTAssertEqual(AIMemoryStore.directory(forWorkKey: AIChatTabStore.outsideKey), AIMemoryStore.outsideDirectory)
        XCTAssertFalse(AIMemoryStore.outsideDirectory.path.hasPrefix(AISettings.applicationSupport.path),
                       "Tests must not write into the author's real memory")
    }

    func testLogsAreKeptPerTabAndScopesReadWhatTheyShould() throws {
        let store = AIMemoryStore(directory: root)
        store.append(entry(.claude, tab: "A", "user", "주인공 이름은 민서로 하자", at: 0))
        store.append(entry(.codex, tab: "B", "user", "1화 제목 추천해줘", at: 1))
        store.append(entry(.claude, tab: "A", "assistant", "좋아요, 민서로 갑니다", at: 2))
        store.append(entry(.codex, tab: "B", "assistant", "「마지막 불빛」", at: 3))
        let logs = try FileManager.default.subpathsOfDirectory(atPath: root.appendingPathComponent("log").path).filter { $0.hasSuffix(".jsonl") }
        XCTAssertEqual(logs.count, 2, "One append-only file per tab")
        XCTAssertEqual(store.pending(for: .shared).map(\.entry.text),
                       ["주인공 이름은 민서로 하자", "1화 제목 추천해줘", "좋아요, 민서로 갑니다", "「마지막 불빛」"])
        XCTAssertEqual(store.pending(for: .provider(.claude)).count, 2)
        XCTAssertEqual(store.pending(for: .provider(.codex)).map(\.entry.role), ["user", "assistant"])

        let firstTwo = Array(store.pending(for: .shared).prefix(2))
        var through: [String: Int] = [:]
        for item in firstTwo { through[item.file] = item.end }
        store.setSummary("## 정한 것\n- 주인공: 민서", for: .shared, through: through)
        XCTAssertEqual(store.summary(for: .shared), "## 정한 것\n- 주인공: 민서")
        XCTAssertEqual(store.pending(for: .shared).map(\.entry.text), ["좋아요, 민서로 갑니다", "「마지막 불빛」"])
        XCTAssertEqual(store.pending(for: .provider(.claude)).count, 2, "Each scope keeps its own position")
    }

    func testADamagedPositionInTheStateFileDoesNotCrash() throws {
        let store = AIMemoryStore(directory: root)
        store.append(entry(.claude, tab: "A", "user", "첫 줄", at: 0))
        let file = try XCTUnwrap(store.pending(for: .shared).first?.file)
        let state = ["cursors": ["shared": [file: -5]]]
        try JSONSerialization.data(withJSONObject: state).write(to: root.appendingPathComponent("state.json"))
        XCTAssertEqual(store.pending(for: .shared).map(\.entry.text), ["첫 줄"], "A negative position reads from the start")
    }

    func testAHalfWrittenLastLineWaitsForTheNextRead() throws {
        let store = AIMemoryStore(directory: root)
        store.append(entry(.claude, tab: "A", "user", "완성된 줄", at: 0))
        let file = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.pathExtension == "jsonl" })
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"partial\":".utf8))
        try handle.close()
        XCTAssertEqual(store.pending(for: .shared).map(\.entry.text), ["완성된 줄"])
    }

    func testSharingIsOnByDefaultAndStoredInTheWork() {
        let store = AIMemoryStore(directory: root)
        XCTAssertTrue(store.shareAcrossAIs)
        XCTAssertEqual(store.scope(for: .codex), .shared)
        store.shareAcrossAIs = false
        XCTAssertFalse(AIMemoryStore(directory: root).shareAcrossAIs, "The choice is saved with the work")
        XCTAssertEqual(store.scope(for: .codex), .provider(.codex))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("settings.json").path))
    }

    func testContextLeavesOutTheCurrentTabAndBoundsRecentLines() {
        let store = AIMemoryStore(directory: root)
        for i in 0..<40 { store.append(entry(.codex, tab: "B", "user", "코덱스 \(i)", at: Double(i))) }
        store.append(entry(.claude, tab: "A", "user", "지금 탭", at: 100))
        let context = store.context(for: .shared, excludingTab: "A", maximumEntries: 30)
        XCTAssertEqual(context.recent.count, 30)
        XCTAssertEqual(context.recent.last?.text, "코덱스 39", "The newest lines are kept")
        XCTAssertFalse(context.recent.contains { $0.tab == "A" }, "The current tab already sends its own history")
    }

    func testSummarizerCatchesUpInChunksAndAdvances() {
        let store = AIMemoryStore(directory: root)
        let long = String(repeating: "가", count: 15_000)
        for i in 0..<3 { store.append(entry(.claude, tab: "A", "user", long + "\(i)", at: Double(i))) }
        var prompts: [String] = []
        AIMemorySummarizer.shared.send = { provider, prompt, _, completion in
            XCTAssertEqual(provider, .claude)
            prompts.append(prompt)
            completion(.success("## 정한 것\n- 요약 \(prompts.count)"))
        }
        var finished = false
        AIMemorySummarizer.shared.summarize(store, scope: .shared, provider: .claude, model: "", minimum: 1) { _ in finished = true }
        wait { finished }
        XCTAssertGreaterThan(prompts.count, 1, "A long backlog is sent in more than one request")
        XCTAssertTrue(prompts[1].contains("- 요약 1"), "Each request continues from the previous summary")
        XCTAssertTrue(store.pending(for: .shared).isEmpty)
        XCTAssertEqual(store.summary(for: .shared), "## 정한 것\n- 요약 \(prompts.count)")
    }

    func testBelowTheThresholdNothingIsSent() {
        let store = AIMemoryStore(directory: root)
        store.append(entry(.claude, tab: "A", "user", "하나", at: 0))
        var sent = false
        AIMemorySummarizer.shared.send = { _, _, _, completion in sent = true; completion(.success("x")) }
        AIMemorySummarizer.shared.summarize(store, scope: .shared, provider: .claude, model: "")
        XCTAssertFalse(sent)
    }

    func testTurningSharingOnLaterIncludesTheOtherAIsLogs() {
        let store = AIMemoryStore(directory: root)
        store.shareAcrossAIs = false
        store.append(entry(.claude, tab: "A", "user", "클로드에게 한 말", at: 0))
        store.append(entry(.codex, tab: "B", "user", "코덱스에게 한 말", at: 1))
        var prompts: [String] = []
        AIMemorySummarizer.shared.send = { _, prompt, _, completion in prompts.append(prompt); completion(.success("요약")) }
        var done = false
        AIMemorySummarizer.shared.summarize(store, scope: store.scope(for: .claude), provider: .claude, model: "", minimum: 1) { _ in done = true }
        wait { done }
        XCTAssertFalse(prompts[0].contains("코덱스에게 한 말"), "Separate memory sees only its own AI")
        store.shareAcrossAIs = true
        done = false
        AIMemorySummarizer.shared.summarize(store, scope: store.scope(for: .claude), provider: .claude, model: "", minimum: 1) { _ in done = true }
        wait { done }
        XCTAssertTrue(prompts[1].contains("코덱스에게 한 말") && prompts[1].contains("클로드에게 한 말"),
                      "Shared memory reads every AI's log, including what was said while sharing was off")
    }

    func testPromptCarriesMemoryForTheAI() throws {
        let document = MarkdownDocument()
        document.content = NSMutableAttributedString(string: "본문")
        let snapshot = AIEditSnapshot(document: document, selection: NSRange(location: 0, length: 0))
        let memory = AIMemoryContext(summary: "## 정한 것\n- 주인공: 민서", recent: [entry(.codex, tab: "B", "user", "제목은?", at: 0)])
        let prompt = try AIPrompt.make(snapshot: snapshot, messages: [], request: "이어서", mode: .guide,
                                       hasSelection: false, memory: memory)
        XCTAssertTrue(prompt.contains(AIPrompt.memoryInstruction))
        XCTAssertTrue(prompt.contains("주인공: 민서"))
        XCTAssertTrue(prompt.contains("제목은?"))
        let without = try AIPrompt.make(snapshot: snapshot, messages: [], request: "이어서", mode: .guide, hasSelection: false)
        XCTAssertFalse(without.contains(AIPrompt.memoryInstruction))
    }

    /// End to end: what was said in the Claude tab reaches the Codex tab's request, and closing a tab summarizes.
    func testAnotherAITabContinuesFromTheConversation() throws {
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let captured = root.appendingPathComponent("gemini-input.txt")
        for (provider, answer) in [(AIProvider.claude, "민서로 하죠"), (.gemini, "민서예요")] {
            let key = provider == .claude ? "result" : "response"
            let json = String(decoding: try JSONSerialization.data(withJSONObject: [key: answer]), as: UTF8.self)
            let capture = provider == .gemini ? "cat > \(AITerminal.quote(captured.path))" : "cat >/dev/null"
            let script = "#!/bin/sh\n\(capture)\nprintf '%s' \(AITerminal.quote(json))\n"
            let file = bin.appendingPathComponent(provider.rawValue)
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            AISettings.setPath(file.path, for: provider)
        }
        let work = root.appendingPathComponent("등대지기")
        let store = AIChatTabStore()
        store.registeredFolders = { [work] }
        let panel = AIChatPanelController(store: store)
        let memoryDirectory = work.appendingPathComponent(".jenanote/memory")
        let memory = AIMemoryStore(directory: memoryDirectory)
        panel.memoryStore = { _ in memory }
        let document = MarkdownDocument()
        document.fileURL = work.appendingPathComponent("1화.md")
        document.content = NSMutableAttributedString(string: "본문")
        panel.currentDocument = { document }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = panel
        defer { panel.suspend(); window.close() }
        panel.switchDocument()
        var summarized: [String] = []
        AIMemorySummarizer.shared.send = { _, prompt, _, completion in summarized.append(prompt); completion(.success("## 정한 것\n- 주인공: 민서")) }

        panel.open(.claude)
        let claude = try XCTUnwrap(panel.activeChat)
        claude.input.string = "주인공 이름은 민서로 하자"
        claude.send()
        wait { !claude.isAwaitingResponse }
        XCTAssertEqual(memory.pending(for: .shared).map(\.entry.role), ["user", "assistant"])

        panel.open(.gemini)
        let gemini = try XCTUnwrap(panel.activeChat)
        gemini.input.string = "주인공 이름이 뭐였지?"
        gemini.send()
        wait { !gemini.isAwaitingResponse }
        let sent = try String(contentsOf: captured, encoding: .utf8)
        XCTAssertTrue(sent.contains("주인공 이름은 민서로 하자"), "Gemini sees what the author told Claude")
        XCTAssertTrue(gemini.tab.conversation.messages.contains { $0.role == "assistant" && $0.text == "민서예요" })
        XCTAssertTrue(sent.contains(AIPrompt.memoryInstruction))

        panel.close(gemini.tab.id)
        wait { !summarized.isEmpty && memory.pending(for: .shared).isEmpty }
        XCTAssertEqual(summarized.count, 1, "Closing a tab folds the rest into the summary")
        XCTAssertTrue(memory.pending(for: .shared).isEmpty)
        XCTAssertEqual(memory.summary(for: .shared), "## 정한 것\n- 주인공: 민서")
        XCTAssertTrue(FileManager.default.fileExists(atPath: memoryDirectory.appendingPathComponent("summary/shared.md").path))
    }
}
