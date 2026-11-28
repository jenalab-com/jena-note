import AppKit

/// AI 설정. 쓸 AI 는 대화창의 탭에서 고르므로, 여기서는 AI 마다 설치·로그인 상태와 할 일만 보여 준다.
final class AISettingsViewController: NSViewController {
    /// AI 한 줄의 컨트롤. Internal so tests can read the state shown.
    final class ProviderRow {
        let provider: AIProvider
        let title = NSTextField(labelWithString: "")
        let detail = NSTextField(wrappingLabelWithString: "")
        let installButton: NSButton
        let loginButton: NSButton
        let checkButton: NSButton
        let docsButton: NSButton
        let browseButton: NSButton
        let runButton: NSButton
        var state: AIProviderLoginState = .checking

        init(provider: AIProvider, target: AISettingsViewController) {
            self.provider = provider
            installButton = SettingsButton(title: L10n.tr("ai.install"), target: target, action: #selector(AISettingsViewController.install(_:)), primary: true)
            loginButton = SettingsButton(title: L10n.tr("ai.login"), target: target, action: #selector(AISettingsViewController.login(_:)), primary: true)
            checkButton = SettingsButton(title: L10n.tr("ai.recheck"), target: target, action: #selector(AISettingsViewController.recheck(_:)))
            docsButton = SettingsButton(title: L10n.tr("ai.instructions"), target: target, action: #selector(AISettingsViewController.openDocs(_:)))
            browseButton = SettingsButton(title: L10n.tr("ai.browse"), target: target, action: #selector(AISettingsViewController.browsePath(_:)))
            runButton = SettingsButton(title: L10n.tr("ai.local.run"), target: target, action: #selector(AISettingsViewController.toggleLocalServer(_:)), primary: true)
            for button in [installButton, loginButton, checkButton, docsButton, browseButton, runButton] {
                button.identifier = NSUserInterfaceItemIdentifier(provider.rawValue)
            }
            title.stringValue = provider.title
            title.font = .systemFont(ofSize: 13, weight: .medium)
            detail.font = .systemFont(ofSize: 11)
            detail.textColor = .secondaryLabelColor
            detail.maximumNumberOfLines = 3
            detail.lineBreakMode = .byTruncatingMiddle
        }

        var view: NSView {
            let texts = NSStackView(views: [title, detail])
            texts.orientation = .vertical
            texts.alignment = .leading
            texts.spacing = 2
            texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
            detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let buttons = NSStackView(views: [installButton, loginButton, checkButton, runButton, docsButton, browseButton])
            buttons.orientation = .horizontal
            buttons.spacing = 6
            buttons.setContentHuggingPriority(.required, for: .horizontal)
            let row = NSStackView(views: [texts, buttons])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 12
            return SettingsRow(content: row)
        }
    }

    private(set) var rows: [ProviderRow] = []
    private let addressField = NSTextField()
    private let help = NSTextField(wrappingLabelWithString: "")
    private var observers: [NSObjectProtocol] = []
    private var processes: [AIProvider: AIProcess] = [:]
    private var probes: [AIProvider: AIClient] = [:]
    /// 재확인(짧은 요청)으로 연결을 확인한 실행 파일. 상태 명령이 없는 AI 는 이걸로만 로그인을 안다.
    private var verifiedConnections = Set<String>()
    private var generation = UUID()

    private func connectionKey(_ provider: AIProvider) -> String? {
        AISettings.executable(for: provider).map { provider.rawValue + ":" + $0.path }
    }

    func row(for provider: AIProvider) -> ProviderRow? { rows.first { $0.provider == provider } }

    override func loadView() {
        rows = AIProvider.allCases.map { ProviderRow(provider: $0, target: self) }
        addressField.placeholderString = AISettings.defaultLocalServerAddress
        addressField.stringValue = AISettings.localServerAddress
        addressField.setAccessibilityLabel(L10n.tr("ai.local.address"))
        addressField.target = self
        addressField.action = #selector(addressChanged)

        var cardRows: [NSView] = rows.map(\.view)
        cardRows.append(SettingsRow(title: L10n.tr("ai.local.address"), control: SettingsFieldContainer(addressField, width: 220)))
        let page = SettingsPageView(title: L10n.tr("ai.settings"))
        page.addSection(L10n.tr("ai.section.tool"), card: SettingsCard(rows: cardRows))
        help.font = .systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        help.stringValue = L10n.tr("ai.setupHelp") + "\n" + L10n.tr("ai.grokProfile") + "\n\n" + L10n.tr("ai.local.help")
        let helpBox = NSStackView(views: [help])
        helpBox.orientation = .vertical
        helpBox.alignment = .leading
        page.addSection(nil, card: SettingsCard(rows: [SettingsRow(content: helpBox)]))
        help.widthAnchor.constraint(equalTo: helpBox.widthAnchor).isActive = true
        view = page

        observers.append(NotificationCenter.default.addObserver(forName: AILocalServer.stateDidChange, object: AILocalServer.shared,
                                                                queue: .main) { [weak self] _ in self?.showLocal() })
        // 로그인은 터미널에서 끝난다 — 앱으로 돌아오면 다시 본다.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            guard self?.view.window?.isVisible == true else { return }
            self?.refreshAll()
        })
        refreshAll()
    }

    deinit {
        for process in processes.values { process.cancel() }
        for probe in probes.values { probe.cancel() }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refreshAll()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        for process in processes.values { process.cancel() }
        for probe in probes.values { probe.cancel() }
        processes.removeAll()
        probes.removeAll()
        generation = UUID()
    }

    // MARK: - State

    func refreshAll() {
        generation = UUID()
        for row in rows { refresh(row) }
    }

    private func refresh(_ row: ProviderRow) {
        let provider = row.provider
        if provider == .local { AILocalServer.shared.refresh(); showLocal(); return }
        processes[provider]?.cancel()
        if let key = connectionKey(provider), verifiedConnections.contains(key) { show(row, .loggedIn); return }
        show(row, .checking)
        let token = generation
        processes[provider] = AIProviderStatus.check(provider) { [weak self, weak row] state in
            guard let self, let row, self.generation == token else { return }
            self.processes[provider] = nil
            self.show(row, state)
        }
    }

    func show(_ row: ProviderRow, _ state: AIProviderLoginState) {
        row.state = state
        let path = AISettings.executable(for: row.provider)?.path
        let words: String
        switch state {
        case .notInstalled: words = L10n.tr("ai.state.notInstalled")
        case .checking: words = L10n.tr("ai.state.checking")
        case .loggedIn: words = L10n.tr("ai.loggedIn")
        case .loggedOut: words = L10n.tr("ai.state.loggedOut")
        case .unknown: words = L10n.tr("ai.state.unknown")
        case .failed(let message): words = String(message.prefix(300))
        }
        row.detail.stringValue = [words, path].compactMap { $0 }.joined(separator: " · ")
        row.detail.toolTip = row.detail.stringValue
        let installed = state != .notInstalled
        row.installButton.isHidden = installed
        row.docsButton.isHidden = installed
        row.loginButton.isHidden = !installed || state == .loggedIn || state == .checking
        // 로그인 여부를 모를 때만 재확인(짧은 요청)을 권한다. 상태 명령이 답하면 필요 없다.
        let unsure: Bool
        switch state {
        case .unknown, .failed: unsure = true
        default: unsure = false
        }
        row.checkButton.isHidden = !installed || !unsure
        row.runButton.isHidden = true
    }

    private func showLocal() {
        guard let row = row(for: .local) else { return }
        for button in [row.installButton, row.loginButton, row.checkButton] { button.isHidden = true }
        row.docsButton.isHidden = AISettings.executable(for: .local) != nil
        row.runButton.isHidden = false
        row.runButton.title = L10n.tr("ai.local.run")
        row.runButton.isEnabled = true
        var words: String
        switch AILocalServer.shared.state {
        case .stopped: words = L10n.tr("ai.local.stopped")
        case .failed(let message): words = String(message.prefix(300))
        case .starting(let since):
            let seconds = Int(Date().timeIntervalSince(since))
            words = String(format: L10n.tr("ai.local.starting"), String(format: "%d:%02d", seconds / 60, seconds % 60))
            row.runButton.title = L10n.tr("ai.local.stop")
        case .running(let owned):
            words = L10n.tr(owned ? "ai.local.running" : "ai.local.external")
            row.runButton.title = L10n.tr("ai.local.stop")
            // Stopping a server this app did not start is not this app's call.
            row.runButton.isEnabled = owned
        }
        let path = AISettings.customPath(for: .local)
        if path.isEmpty { words += " · " + L10n.tr("ai.local.noExecutable") }
        row.detail.stringValue = [words, path.isEmpty ? nil : path].compactMap { $0 }.joined(separator: " · ")
        row.detail.toolTip = row.detail.stringValue
    }

    // MARK: - Actions

    private func provider(of sender: Any?) -> AIProvider? {
        ((sender as? NSView)?.identifier?.rawValue).flatMap(AIProvider.init(rawValue:))
    }

    @objc func install(_ sender: Any?) {
        guard let provider = provider(of: sender), let row = row(for: provider) else { return }
        row.detail.stringValue = L10n.tr("ai.installing")
        AITerminal.open(provider: provider, install: true) { [weak row] error in
            row?.detail.stringValue = error?.localizedDescription ?? L10n.tr("ai.installOpened")
        }
    }

    @objc func login(_ sender: Any?) {
        guard let provider = provider(of: sender), let row = row(for: provider) else { return }
        AITerminal.open(provider: provider, install: false) { [weak row] error in
            row?.detail.stringValue = error?.localizedDescription ?? L10n.tr("ai.loginOpened")
        }
    }

    @objc func openDocs(_ sender: Any?) {
        guard let provider = provider(of: sender) else { return }
        NSWorkspace.shared.open(provider.documentation)
    }

    @objc func browsePath(_ sender: Any?) {
        guard let provider = provider(of: sender), let row = row(for: provider) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = L10n.tr(provider == .local ? "ai.local.pathPlaceholder" : "ai.pathPlaceholder")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        AISettings.setPath(url.path, for: provider)
        refresh(row)
    }

    @objc func toggleLocalServer(_ sender: Any?) {
        addressChanged()
        switch AILocalServer.shared.state {
        case .starting, .running: AILocalServer.shared.stop()
        case .stopped, .failed: AILocalServer.shared.start()
        }
    }

    @objc private func addressChanged() {
        AISettings.localServerAddress = addressField.stringValue
        AILocalServer.shared.refresh()
    }

    /// 상태 명령이 없는 AI 의 로그인 확인 — 짧은 요청을 보내므로 소량의 사용량이 든다.
    @objc func recheck(_ sender: Any?) {
        guard let provider = provider(of: sender), let row = row(for: provider),
              AISettings.executable(for: provider) != nil else { return }
        show(row, .checking)
        row.detail.stringValue = L10n.tr("ai.checking")
        let token = generation
        let client = AIClient()
        probes[provider] = client
        client.send(provider: provider, prompt: "Reply with exactly JENANOTE_OK. Do not use any tools.") { [weak self, weak row] result in
            guard let self, let row, self.generation == token else { return }
            self.probes[provider] = nil
            switch result {
            case .success(let answer) where answer.trimmingCharacters(in: .whitespacesAndNewlines) == "JENANOTE_OK":
                if let key = self.connectionKey(provider) { self.verifiedConnections.insert(key) }
                self.show(row, .loggedIn)
            case .success:
                self.show(row, .failed(L10n.tr("ai.unexpectedProbe")))
            case .failure(let error):
                self.show(row, .failed(error.localizedDescription))
            }
        }
    }
}
