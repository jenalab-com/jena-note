import AppKit
import XCTest
@testable import JenaNoteKit

final class AIChatPanelTests: XCTestCase {
    private var root: URL!
    private var savedPaths: [AIProvider: String] = [:]

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for provider in AIProvider.allCases { savedPaths[provider] = AISettings.customPath(for: provider) }
    }

    override func tearDown() {
        for (provider, path) in savedPaths { AISettings.setPath(path, for: provider) }
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    /// A fake CLI that answers after `delay` seconds.
    private func fakeCLI(_ provider: AIProvider, answer: String, delay: Double = 0) throws {
        let directory = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = directory.appendingPathComponent(provider.rawValue)
        let json = String(decoding: try JSONSerialization.data(withJSONObject: ["result": answer]), as: UTF8.self)
        try "#!/bin/sh\ncat >/dev/null\nsleep \(delay)\nprintf '%s' \(AITerminal.quote(json))\n"
            .write(to: fixture, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
        AISettings.setPath(fixture.path, for: provider)
    }

    private func document(_ relative: String) -> MarkdownDocument {
        let document = MarkdownDocument()
        document.fileURL = root.appendingPathComponent(relative)
        document.content = NSMutableAttributedString(string: "본문")
        return document
    }

    private func makePanel(showing shown: @escaping () -> MarkdownDocument?) -> (AIChatPanelController, AIChatTabStore, NSWindow) {
        let store = AIChatTabStore()
        let works = root!
        store.registeredFolders = { [works.appendingPathComponent("등대지기"), works.appendingPathComponent("에세이")] }
        let panel = AIChatPanelController(store: store)
        panel.currentDocument = shown
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = panel
        panel.switchDocument()
        return (panel, store, window)
    }

    private func wait(_ condition: () -> Bool, seconds: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    }

    func testStartsByAskingWhichAIAndOpensTabsPerChoice() throws {
        try fakeCLI(.claude, answer: "네")
        try fakeCLI(.codex, answer: "네")
        let episode = document("등대지기/1화.md")
        let (panel, _, window) = makePanel { episode }
        defer { panel.suspend(); window.close() }
        XCTAssertNil(panel.activeChat)
        XCTAssertFalse(panel.chooser.isHidden, "No default AI: the empty panel offers the choice")
        panel.open(.claude)
        panel.open(.codex)
        XCTAssertTrue(panel.chooser.isHidden)
        XCTAssertEqual(panel.activeChat?.provider, .codex)
        let claude = try XCTUnwrap(panel.workspace?.tabs.first)
        panel.select(claude.id)
        XCTAssertEqual(panel.activeChat?.provider, .claude)
        XCTAssertTrue(panel.activeChat?.view.superview != nil)
    }

    func testUninstalledAIOpensSettingsInsteadOfATab() throws {
        AISettings.setPath("/nonexistent/grok", for: .grok)
        let episode = document("등대지기/1화.md")
        let (panel, _, window) = makePanel { episode }
        defer { window.close() }
        var opened = false
        panel.showSettings = { opened = true }
        panel.open(.grok)
        XCTAssertTrue(opened)
        XCTAssertEqual(panel.workspace?.tabs.count, 0)
    }

    func testTabsFollowTheWorkAcrossDocuments() throws {
        try fakeCLI(.claude, answer: "네")
        var shown = document("등대지기/1화.md")
        let (panel, _, window) = makePanel { shown }
        defer { panel.suspend(); window.close() }
        panel.open(.claude)
        let tab = try XCTUnwrap(panel.workspace?.selected)
        tab.conversation.messages.append(.init(role: "user", text: "주인공 이름이 뭐였지?"))

        shown = document("등대지기/2화.md")
        panel.switchDocument()
        XCTAssertTrue(panel.workspace?.selected === tab, "Another episode of the same work keeps the conversation")
        XCTAssertEqual(panel.activeChat?.documentLabel.stringValue, shown.displayName)

        shown = document("에세이/봄.md")
        panel.switchDocument()
        XCTAssertNil(panel.activeChat, "Another work starts with its own (empty) tabs")
        XCTAssertFalse(panel.chooser.isHidden)

        shown = document("등대지기/3화.md")
        panel.switchDocument()
        XCTAssertTrue(panel.workspace?.selected === tab, "Coming back restores the work's tabs")
        XCTAssertEqual(tab.conversation.messages.count, 1)
    }

    func testBackgroundTabFinishesItsAnswerAndShowsProgress() throws {
        try fakeCLI(.claude, answer: "늦은 답", delay: 0.6)
        try fakeCLI(.codex, answer: "빠른 답")
        let episode = document("등대지기/1화.md")
        let (panel, _, window) = makePanel { episode }
        defer { panel.suspend(); window.close() }
        panel.open(.claude)
        let claude = try XCTUnwrap(panel.activeChat)
        claude.input.string = "천천히 답해줘"
        claude.send()
        XCTAssertTrue(claude.isAwaitingResponse)
        panel.open(.codex)
        let spinners = { (view: NSView) -> Int in
            func all(_ v: NSView) -> [NSView] { v.subviews.flatMap { [$0] + all($0) } }
            return all(view).compactMap { $0 as? NSProgressIndicator }.filter { $0.style == .spinning }.count
        }
        XCTAssertEqual(spinners(panel.view), 1, "The waiting background tab shows progress in the tab strip")
        wait { !claude.isAwaitingResponse }
        XCTAssertTrue(claude.tab.conversation.messages.contains { $0.role == "assistant" && $0.text == "늦은 답" })
        XCTAssertEqual(spinners(panel.view), 0)
        XCTAssertEqual(panel.activeChat?.provider, .codex, "An answer in the background does not switch tabs")
    }

    func testClosingABusyTabStopsItsRequest() throws {
        try fakeCLI(.claude, answer: "답", delay: 2)
        let episode = document("등대지기/1화.md")
        let (panel, _, window) = makePanel { episode }
        defer { panel.suspend(); window.close() }
        panel.open(.claude)
        let chat = try XCTUnwrap(panel.activeChat)
        chat.input.string = "질문"
        chat.send()
        XCTAssertTrue(chat.isAwaitingResponse)
        panel.close(chat.tab.id)
        XCTAssertFalse(chat.isAwaitingResponse)
        XCTAssertEqual(panel.workspace?.tabs.count, 0)
        XCTAssertFalse(panel.chooser.isHidden)
    }

    func testTabsLineUpFromTheLeftWithCloseInsideEachTab() throws {
        try fakeCLI(.claude, answer: "네")
        try fakeCLI(.codex, answer: "네")
        let episode = document("등대지기/1화.md")
        let (panel, _, window) = makePanel { episode }
        defer { panel.suspend(); window.close() }
        window.setContentSize(NSSize(width: 360, height: 640))
        panel.open(.claude)
        panel.open(.codex)
        window.layoutIfNeeded()
        panel.tabBar.layoutSubtreeIfNeeded()
        let items = panel.tabBar.items
        XCTAssertEqual(items.map(\.label.stringValue), ["Claude Code", "Codex (GPT)"], "Tabs keep the order they were opened")
        XCTAssertEqual(items[0].frame.minX, 3, accuracy: 0.5, "The first tab starts at the left edge")
        XCTAssertEqual(items[1].frame.minX, items[0].frame.maxX + 4, accuracy: 0.5, "The second tab follows the first")
        XCTAssertEqual(items.map(\.isSelected), [false, true])
        for item in items {
            XCTAssertTrue(item.bounds.contains(item.closeButton.frame), "The close button sits inside its tab")
        }
        items[0].onSelect?()
        XCTAssertEqual(panel.activeChat?.provider, .claude)
        panel.tabBar.items[0].onClose?()
        XCTAssertEqual(panel.tabBar.items.map(\.label.stringValue), ["Codex (GPT)"])
        XCTAssertEqual(panel.tabBar.items[0].frame.minX, 3, accuracy: 0.5)
    }

    func testEachTabKeepsItsOwnModel() throws {
        try fakeCLI(.claude, answer: "네")
        let episode = document("등대지기/1화.md")
        let (panel, _, window) = makePanel { episode }
        defer { panel.suspend(); window.close() }
        panel.open(.claude)
        let first = try XCTUnwrap(panel.activeChat)
        first.tab.conversation.model = "opus"
        panel.open(.claude)
        let second = try XCTUnwrap(panel.activeChat)
        second.tab.conversation.model = "haiku"
        XCTAssertEqual(first.options.selectedModel, "opus")
        XCTAssertEqual(second.options.selectedModel, "haiku")
    }

    /// Screenshot for review, only when asked.
    func testCapturePanel() throws {
        guard let out = ProcessInfo.processInfo.environment["JN_PANEL_SHOT"] else { throw XCTSkip("capture only") }
        try fakeCLI(.claude, answer: "네")
        try fakeCLI(.codex, answer: "네")
        let episode = document("등대지기/1화.md")
        let (panel, _, window) = makePanel { episode }
        defer { panel.suspend(); window.close() }
        window.setContentSize(NSSize(width: 320, height: 640))
        window.setFrameOrigin(NSPoint(x: 80, y: 200))
        window.makeKeyAndOrderFront(nil)
        func shot(_ name: String) {
            window.displayIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-o", "-x", "-l", "\(window.windowNumber)", out + "/" + name + ".png"]
            try? task.run(); task.waitUntilExit()
        }
        shot("panel-empty")
        panel.open(.claude)
        panel.open(.codex)
        panel.open(.claude)
        shot("panel-tabs")
        let settings = AISettingsViewController()
        let settingsWindow = NSWindow(contentRect: NSRect(x: 80, y: 200, width: 640, height: 640),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        settingsWindow.isReleasedWhenClosed = false
        settingsWindow.contentViewController = settings
        settingsWindow.setContentSize(NSSize(width: 640, height: 640))
        settingsWindow.setFrameOrigin(NSPoint(x: 80, y: 200))
        settingsWindow.makeKeyAndOrderFront(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        settingsWindow.displayIfNeeded()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-o", "-x", "-l", "\(settingsWindow.windowNumber)", out + "/settings-ai.png"]
        try? task.run(); task.waitUntilExit()
        settingsWindow.close()
    }
}
