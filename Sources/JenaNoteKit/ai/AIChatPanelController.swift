import AppKit

/// AI 창. 위의 탭 줄에서 AI 를 골라 탭을 열고, 탭마다 대화가 따로 이어진다.
/// 탭 묶음은 작품(사이드바에 등록한 폴더)마다 따로라, 다른 작품의 문서를 열면 그 작품의 탭으로 바뀐다.
final class AIChatPanelController: NSViewController {
    var currentDocument: (() -> MarkdownDocument?)?
    var currentSelection: (() -> NSRange)?
    var applyEdit: ((AIEditSnapshot, String) throws -> Void)?
    /// 설치 안 된 AI 를 고르면 설정의 AI 탭을 연다. Injectable for tests.
    var showSettings: () -> Void = { PreferencesWindowController.shared.showAI() }

    let store: AIChatTabStore
    private(set) var workspace: AIChatWorkspace?
    /// 이 창에서 연 탭의 대화창. 다른 작품의 탭도 뒤에서 응답을 마칠 수 있게 창이 열린 동안 남겨 둔다.
    private var chats: [UUID: AIChatViewController] = [:]
    let tabBar = AITabBarView()
    let addButton = NSButton()
    /// 작품의 대화 기억 — 공유 켜고 끄기, 지금 요약하기, 폴더 열기
    let memoryButton = NSButton()
    /// Injectable for tests.
    var memoryStore: (String) -> AIMemoryStore = { AIMemoryStore.forWorkKey($0) }
    var memory: AIMemoryStore? { workspace.map { memoryStore($0.key) } }
    private let content = NSView()
    let chooser = NSStackView()

    init(store: AIChatTabStore = .shared) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 지금 보이는 탭의 대화창
    var activeChat: AIChatViewController? {
        guard let tab = workspace?.selected else { return nil }
        return chats[tab.id]
    }

    override func loadView() {
        view = AIChatSurface()
        view.frame = NSRect(x: 0, y: 0, width: AIChatViewController.defaultPanelWidth, height: 640)
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: L10n.tr("ai.tab.new"))
        addButton.bezelStyle = .texturedRounded
        addButton.toolTip = L10n.tr("ai.tab.new")
        addButton.setAccessibilityLabel(L10n.tr("ai.tab.new"))
        addButton.target = self
        addButton.action = #selector(showProviderMenu(_:))
        addButton.setContentHuggingPriority(.required, for: .horizontal)
        memoryButton.bezelStyle = .texturedRounded
        memoryButton.target = self
        memoryButton.action = #selector(showMemoryMenu(_:))
        memoryButton.setContentHuggingPriority(.required, for: .horizontal)
        tabBar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tabBar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [tabBar, addButton, memoryButton])
        bar.orientation = .horizontal
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 0, right: 12)

        chooser.orientation = .vertical
        chooser.alignment = .centerX
        chooser.spacing = 8
        chooser.translatesAutoresizingMaskIntoConstraints = false

        content.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        view.addSubview(content)
        content.addSubview(chooser)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: bar.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            chooser.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            chooser.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            chooser.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 16)
        ])
    }

    // MARK: - Document

    /// 열린 문서가 바뀌었다. 다른 작품이면 그 작품의 탭 묶음으로 바꾼다.
    func switchDocument() {
        _ = view
        let next = store.workspace(for: currentDocument?())
        if next !== workspace {
            workspace = next
            showSelected()
            updateMemoryButton()
        }
        // 뒤의 탭도 옛 문서 기준으로 준비하던 일은 멈추고, 문서 이름을 맞춘다.
        for chat in chats.values { chat.switchDocument() }
    }

    func suspend() {
        for chat in chats.values { chat.suspend() }
    }

    // MARK: - Tabs

    func open(_ provider: AIProvider) {
        _ = view
        if workspace == nil { workspace = store.workspace(for: currentDocument?()) }
        guard let workspace else { return }
        guard AISettings.canAttemptRequest(with: provider) else { showSettings(); return }
        workspace.open(provider)
        showSelected()
        activeChat?.switchDocument()
        if let chat = activeChat { view.window?.makeFirstResponder(chat.input) }
    }

    func select(_ id: UUID) {
        guard let workspace, workspace.tabs.contains(where: { $0.id == id }) else { return }
        workspace.selectedID = id
        showSelected()
    }

    func close(_ id: UUID) {
        guard let workspace else { return }
        if let chat = chats.removeValue(forKey: id) {
            chat.suspend()
            // 닫기 전에 남은 대화를 요약에 넣어 둔다 — 다음에 어느 탭을 열어도 이어지게.
            chat.summarizeMemory(minimum: 1)
            chat.view.removeFromSuperview()
            chat.removeFromParent()
        }
        workspace.close(id)
        showSelected()
    }

    @objc private func showProviderMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for provider in AIProvider.allCases {
            let installed = AISettings.canAttemptRequest(with: provider)
            let title = installed ? provider.title : provider.title + " — " + L10n.tr("ai.tab.notInstalled")
            let item = NSMenuItem(title: title, action: #selector(chooseProvider(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = provider.rawValue
            if !installed {
                item.attributedTitle = NSAttributedString(string: title, attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.menuFont(ofSize: 0)])
            }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    // MARK: - Memory

    func updateMemoryButton() {
        guard let memory else { return }
        let shared = memory.shareAcrossAIs
        let busy = AIMemorySummarizer.shared.isRunning(memory, .shared)
            || AIProvider.allCases.contains { AIMemorySummarizer.shared.isRunning(memory, .provider($0)) }
        let symbol = shared ? "brain.head.profile" : "brain"
        memoryButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: L10n.tr("ai.memory.title"))
            ?? NSImage(systemSymbolName: "brain", accessibilityDescription: L10n.tr("ai.memory.title"))
        memoryButton.contentTintColor = shared ? .controlAccentColor : .secondaryLabelColor
        let state = L10n.tr(shared ? "ai.memory.sharedHint" : "ai.memory.separateHint")
        memoryButton.toolTip = L10n.tr("ai.memory.title") + " — " + state + (busy ? "\n" + L10n.tr("ai.memory.summarizing") : "")
        memoryButton.setAccessibilityLabel(L10n.tr("ai.memory.title"))
        memoryButton.setAccessibilityValue(state)
    }

    @objc private func showMemoryMenu(_ sender: NSButton) {
        guard let memory else { return }
        let menu = NSMenu()
        let share = NSMenuItem(title: L10n.tr("ai.memory.share"), action: #selector(toggleMemorySharing), keyEquivalent: "")
        share.target = self
        share.state = memory.shareAcrossAIs ? .on : .off
        menu.addItem(share)
        let hint = NSMenuItem(title: L10n.tr(memory.shareAcrossAIs ? "ai.memory.sharedHint" : "ai.memory.separateHint"), action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        menu.addItem(.separator())
        let summarize = NSMenuItem(title: L10n.tr("ai.memory.summarizeNow"), action: #selector(summarizeNow), keyEquivalent: "")
        summarize.target = self
        summarize.isEnabled = activeChat != nil
        menu.addItem(summarize)
        let open = NSMenuItem(title: L10n.tr("ai.memory.openFolder"), action: #selector(openMemoryFolder), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    /// 공유를 켜면 다른 AI 와의 대화까지 요약에 넣어 따라잡는다. 끄면 AI 마다 자기 요약을 다음 응답 뒤에 따라잡는다.
    @objc func toggleMemorySharing() {
        guard let memory else { return }
        memory.shareAcrossAIs.toggle()
        activeChat?.summarizeMemory(minimum: 1)
        updateMemoryButton()
    }

    @objc func summarizeNow() {
        activeChat?.summarizeMemory(minimum: 1)
    }

    @objc private func openMemoryFolder() {
        guard let memory else { return }
        try? FileManager.default.createDirectory(at: memory.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(memory.directory)
    }

    @objc private func chooseProvider(_ sender: Any?) {
        let raw = (sender as? NSMenuItem)?.representedObject as? String
            ?? (sender as? NSButton)?.identifier?.rawValue
        guard let raw, let provider = AIProvider(rawValue: raw) else { return }
        open(provider)
    }

    /// 탭 줄과 본문을 고른 탭에 맞춘다.
    private func showSelected() {
        for chat in chats.values where chat.view.superview != nil {
            chat.view.removeFromSuperview()
        }
        rebuildTabStrip()
        guard let tab = workspace?.selected else {
            rebuildChooser()
            chooser.isHidden = false
            return
        }
        chooser.isHidden = true
        let chat = chats[tab.id] ?? makeChat(for: tab)
        chat.view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(chat.view)
        NSLayoutConstraint.activate([
            chat.view.topAnchor.constraint(equalTo: content.topAnchor),
            chat.view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            chat.view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            chat.view.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
    }

    private func makeChat(for tab: AIChatTab) -> AIChatViewController {
        let chat = AIChatViewController(tab: tab)
        chat.currentDocument = { [weak self] in self?.currentDocument?() }
        chat.currentSelection = { [weak self] in self?.currentSelection?() ?? NSRange(location: 0, length: 0) }
        chat.applyEdit = { [weak self] snapshot, text in
            guard let apply = self?.applyEdit else { throw AIError(message: L10n.tr("ai.noDocument")) }
            try apply(snapshot, text)
        }
        chat.onBusyChange = { [weak self] _ in self?.rebuildTabStrip() }
        chat.memory = workspace.map { memoryStore($0.key) }
        chat.onMemoryChange = { [weak self] in self?.updateMemoryButton() }
        addChild(chat)
        chats[tab.id] = chat
        chat.switchDocument()
        return chat
    }

    private func rebuildTabStrip() {
        guard let workspace else { tabBar.setItems([]); return }
        let selected = workspace.selected?.id
        tabBar.setItems(workspace.tabs.map { tab in
            let item = AITabItemView(id: tab.id, title: tab.title, busy: chats[tab.id]?.isAwaitingResponse == true)
            item.isSelected = tab.id == selected
            item.onSelect = { [weak self] in self?.select(tab.id) }
            item.onClose = { [weak self] in self?.close(tab.id) }
            return item
        })
    }

    /// 탭이 하나도 없을 때 — 기본 AI 가 없으니 여기서 고른다.
    private func rebuildChooser() {
        for view in chooser.arrangedSubviews { chooser.removeArrangedSubview(view); view.removeFromSuperview() }
        let title = NSTextField(labelWithString: L10n.tr("ai.tab.choose"))
        title.font = .systemFont(ofSize: 13, weight: .medium)
        chooser.addArrangedSubview(title)
        for provider in AIProvider.allCases {
            let installed = AISettings.canAttemptRequest(with: provider)
            let button = NSButton(title: installed ? provider.title : provider.title + " — " + L10n.tr("ai.tab.notInstalled"),
                                  target: self, action: #selector(chooseProvider(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(provider.rawValue)
            button.bezelStyle = .rounded
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
            if !installed { button.contentTintColor = .secondaryLabelColor; button.toolTip = L10n.tr("ai.tab.openSettings") }
            chooser.addArrangedSubview(button)
        }
    }
}
