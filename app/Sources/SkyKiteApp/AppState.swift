import AppKit
import AVFoundation
import Combine
import SkyKiteAgent
import SkyKiteClient
import SkyKiteCore
import Security

/// Push-to-talk global hotkey presets (Option+Space default avoids macOS input source switching).
enum TalkHotkey: String, CaseIterable, Identifiable {
    case optionSpace = "opt_space"
    case controlOptionSpace = "ctrl_opt_space"
    case controlShiftSpace = "ctrl_shift_space"
    case controlSpace = "ctrl_space"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .optionSpace: return "⌥Space"
        case .controlOptionSpace: return "⌃⌥Space"
        case .controlShiftSpace: return "⌃⇧Space"
        case .controlSpace: return "⌃Space"
        }
    }
    var menuLabel: String {
        switch self {
        case .optionSpace: return "⌥Space (Default)"
        case .controlOptionSpace: return "⌃⌥Space"
        case .controlShiftSpace: return "⌃⇧Space"
        case .controlSpace: return "⌃Space"
        }
    }
}

/// One live step shown inside the active task card while running.
struct Step: Identifiable, Equatable {
    enum Status: String { case done, active, waiting, todo, failed }
    var id: String  // cmdID
    var line: String
    var text: String
    var status: Status
    var ok = true
    var via = ""
    var totalMs: Double = 0
}

struct ActiveTask: Identifiable, Equatable {
    var id: String
    var title: String
    var started: Date
    var steps: [Step] = []
    var duration: Double { Date().timeIntervalSince(started) }
}

/// Single-line summary of the most recent completed/stopped run (replaces legacy History window).
struct LastOutcome: Equatable {
    var title: String
    var summary: String
    var ok: Bool
    var steps: Int
    var duration: Double
}

enum ConnectionStatus: Equatable {
    case off, connecting, connected, unreachable(String)
}

/// One source of truth for the popover, settings, and menu-bar status.
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var mode: InputMode {
        didSet {
            if mode != oldValue {
                defaults.set(mode.rawValue, forKey: "mode")
                if mode != .background { target = nil }
                resetScope()
            }
        }
    }
    /// Background mode's target app. Nil in All Screen / Preview only.
    @Published var target: NSRunningApplication? {
        didSet {
            if target?.processIdentifier != oldValue?.processIdentifier {
                resetScope()
            }
        }
    }

    @Published var provider: String { didSet { defaults.set(provider, forKey: "provider") } }
    @Published var model: String { didSet { defaults.set(model, forKey: "model") } }
    @Published var confirmRisky: Bool { didSet { defaults.set(confirmRisky, forKey: "confirmRisky") } }

    @Published var status: ConnectionStatus = .off
    @Published var label: BuddyState = .idle { didSet { syncMenuBarStatus() } }
    @Published var statusDetail: String? { didSet { syncMenuBarStatus() } }
    /// Compact live text beside the menu-bar icon (nil when idle -> icon only).
    @Published var menuBarText: String?
    @Published var current: ActiveTask?
    @Published var lastOutcome: LastOutcome?
    @Published var draft = ""
    @Published var listening = false { didSet { syncMenuBarStatus() } }
    @Published var live = false { didSet { syncMenuBarStatus() } }
    @Published var liveDetail: String?
    @Published var liveProvider: String { didSet { defaults.set(liveProvider, forKey: "liveProvider") } }
    /// Unified notice/error/takeover banner shown in the popover.
    @Published var statusNote: String?
    @Published var statusNoteIsWarning = false
    @Published var talkHotkey: TalkHotkey {
        didSet {
            defaults.set(talkHotkey.rawValue, forKey: "talkHotkey")
            onTalkHotkeyChanged?(talkHotkey)
        }
    }
    @Published var hotkeyLabel = TalkHotkey.optionSpace.label
    @Published var keychainRevision = 0
    @Published var permissionsDismissed = false
    /// Override target app name for offline UI screenshots (`--shot`).
    var sampleTargetName: String?

    /// Recent submitted text prompts for ↑ / ↓ recall in the command bar.
    private(set) var promptHistory: [String] = []
    private var promptCursor: Int?
    private var savedDraft = ""

    let defaults = UserDefaults.standard
    let overlay = OverlayController()
    var onSubmitDriveTask: (() -> Void)?
    var onTalkHotkeyChanged: ((TalkHotkey) -> Void)?
    var pendingText: [String] = []
    var demoRunActive = false
    var session: ClientSession?
    let mic = MicStreamer()
    var audioSeq: UInt32 = 0
    private var menuBarClearTimer: Timer?

    init() {
        let d = UserDefaults.standard
        let savedMode = InputMode(rawValue: d.string(forKey: "mode") ?? "") ?? .drive
        mode = savedMode == .background ? .drive : savedMode
        provider = d.string(forKey: "provider") ?? "Gemini"
        model = d.string(forKey: "model") ?? ProviderCatalog.provider(named: d.string(forKey: "provider") ?? "Gemini").defaultModel
        confirmRisky = d.object(forKey: "confirmRisky") as? Bool ?? true
        liveProvider = LiveProviders.forApp(d.string(forKey: "liveProvider"))
        let savedHotkey = TalkHotkey(rawValue: d.string(forKey: "talkHotkey") ?? "") ?? .optionSpace
        talkHotkey = savedHotkey
        hotkeyLabel = savedHotkey.label
        promptHistory = (d.stringArray(forKey: "recentPrompts") ?? []).prefix(20).map { $0 }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, let target = self.target,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier == target.processIdentifier else { return }
            self.target = nil
            self.mode = .drive
        }
    }

    // MARK: - Prompt Recall (↑ / ↓)

    func recordPrompt(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        promptHistory.removeAll { $0 == trimmed }
        promptHistory.insert(trimmed, at: 0)
        if promptHistory.count > 20 { promptHistory.removeLast(promptHistory.count - 20) }
        promptCursor = nil
        savedDraft = ""
        if !CommandLine.arguments.contains("--shot") {
            defaults.set(promptHistory, forKey: "recentPrompts")
        }
    }

    func recallPreviousPrompt() -> Bool {
        guard !promptHistory.isEmpty else { return false }
        if promptCursor == nil {
            savedDraft = draft
            promptCursor = 0
        } else if let idx = promptCursor, idx + 1 < promptHistory.count {
            promptCursor = idx + 1
        }
        if let idx = promptCursor {
            draft = promptHistory[idx]
        }
        return true
    }

    func recallNextPrompt() -> Bool {
        guard let idx = promptCursor else { return false }
        if idx > 0 {
            promptCursor = idx - 1
            draft = promptHistory[idx - 1]
        } else {
            promptCursor = nil
            draft = savedDraft
        }
        return true
    }

    // MARK: - Unified Scope & Model Helpers

    func selectAllScreen() {
        target = nil
        mode = .drive
    }

    func selectBackgroundApp(_ app: NSRunningApplication) {
        mode = .background
        target = app
    }

    func selectPreviewOnly() {
        target = nil
        mode = .dryRun
    }

    var scopeLabel: String {
        switch effectiveMode {
        case .dryRun: return "Preview only"
        case .background: return sampleTargetName ?? target?.localizedName ?? "Choose app…"
        case .drive: return "All Screen"
        }
    }

    var scopeIcon: String {
        switch effectiveMode {
        case .dryRun: return "eye"
        case .background: return "macwindow"
        case .drive: return "display"
        }
    }

    var effectiveMode: InputMode {
        if demoRunActive || ProviderCatalog.provider(named: provider).scripted { return .dryRun }
        return mode
    }

    var scope: SessionScope {
        SessionScope(mode: effectiveMode, pid: target.flatMap { $0.isTerminated ? nil : $0.processIdentifier })
    }

    var providerSpec: String {
        demoRunActive ? "fake:demo" : ProviderCatalog.spec(provider: provider, model: model)
    }

    var activeModelSummary: String {
        if live {
            let liveModel = liveProvider.split(separator: ":").last.map(String.init) ?? liveProvider
            return "Live · \(liveModel)"
        }
        let p = ProviderCatalog.provider(named: provider)
        if p.scripted { return "Demo · offline" }
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(p.name) · \(m.isEmpty ? p.defaultModel : m)"
    }

    func keychainKeys() -> [String: String] {
        var out: [String: String] = [:]
        for account in ProviderCatalog.keyAccounts {
            if let v = KeychainStore.read(account: account), !v.isEmpty { out[account] = v }
        }
        return out
    }

    var missingKey: String? {
        let _ = keychainRevision
        if demoRunActive { return nil }
        let p = ProviderCatalog.provider(named: provider)
        guard let account = p.keyAccount, !KeychainStore.has(account: account) else { return nil }
        return "\(p.name) needs an API key."
    }

    func makeAgentSettings() -> AgentSettings {
        var s = AgentSettings(provider: providerSpec, keys: keychainKeys())
        s.confirmRisky = confirmRisky
        s.countdown = 3
        s.settleTimeout = 1.5
        return s
    }

    // MARK: - Menu Bar Live Status

    private func syncMenuBarStatus() {
        menuBarClearTimer?.invalidate()
        menuBarClearTimer = nil

        let next: String?
        if listening {
            next = "Listening…"
        } else if live {
            if label == .working {
                next = shortMenuStatus(statusDetail ?? "Working")
            } else if label == .thinking {
                next = shortMenuStatus(statusDetail ?? "Thinking…")
            } else if label == .waiting {
                next = "Confirm…"
            } else {
                next = "Live"
            }
        } else {
            switch label {
            case .idle, .done:
                next = nil
            case .listening:
                next = "Listening…"
            case .thinking:
                next = shortMenuStatus(statusDetail ?? "Thinking…")
            case .working:
                next = shortMenuStatus(statusDetail ?? "Working…")
            case .waiting:
                next = "Confirm…"
            case .paused:
                next = statusDetail == "You took control" ? "Took control" : "Paused"
                scheduleMenuBarReset()
            case .error:
                next = "Error"
                scheduleMenuBarReset()
            }
        }
        if menuBarText != next {
            menuBarText = next
        }
    }

    private func shortMenuStatus(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 22 ? String(trimmed.prefix(21)) + "…" : trimmed
    }

    private func scheduleMenuBarReset() {
        menuBarClearTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: false) { [weak self] _ in
            guard let self, self.label == .paused || self.label == .error else { return }
            self.label = .idle
            self.statusDetail = nil
        }
    }

    // MARK: - Logging & Helpers

    private static let logQueue = DispatchQueue(label: "ai.skykite.log")
    static func appendLog(_ message: String) {
        guard !CommandLine.arguments.contains("--shot") else { return }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        logQueue.async {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("SkyKite", isDirectory: true)
            let url = dir.appendingPathComponent("skykite.log")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let attr = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attr[.size] as? Int, size > 256_000 {
                try? FileManager.default.removeItem(at: url)
            }
            if let data = line.data(using: .utf8) {
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                } else {
                    try? data.write(to: url, options: .atomic)
                }
            }
        }
    }

    static func openKeyConsole(for providerName: String) {
        guard let str = ProviderCatalog.provider(named: providerName).keyURL,
              let url = URL(string: str) else { return }
        NSWorkspace.shared.open(url)
    }

    static func relaunchApp() {
        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension == "app" else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", appURL.path]
        try? task.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSApp.terminate(nil)
        }
    }

    // MARK: - Session Lifecycle

    func resetScope() {
        if live { endLive(notify: true) }
        if listening { mic.stop(); listening = false }
        pendingText.removeAll()
        demoRunActive = false
        session?.close()
        session = nil
        status = .off
        current = nil
        statusNote = nil
        statusNoteIsWarning = false
        label = .idle
        statusDetail = nil
        overlay.model.set(state: .idle)
    }

    func connect() {
        guard scope != .needsTarget else { resetScope(); return }
        if let missing = missingKey {
            statusNote = missing
            statusNoteIsWarning = true
            status = .unreachable(missing)
            pendingText.removeAll()
            return
        }
        statusNote = nil
        statusNoteIsWarning = false
        openSession()
    }

    func modelSettingsChanged() {
        keychainRevision += 1
        resetScope()
    }

    func openSession() {
        session?.close()
        var cfg = SessionConfig()
        switch scope {
        case .needsTarget: resetScope(); return
        case .display: break
        case .process(let pid):
            guard let id = ProcessIdentity.of(pid), target?.isTerminated == false else {
                resetScope()
                return
            }
            cfg.targetApp = String(pid)
            cfg.targetIdentity = id
        }
        cfg.mode = effectiveMode
        cfg.demoFrame = demoRunActive || ProviderCatalog.provider(named: provider).scripted
        cfg.driveConsent = true
        cfg.capture.includeOwnWindows = false
        overlay.setVisibleToCapture(false)
        cfg.speakLive = false

        let s = ClientSession(config: cfg, agentSettings: makeAgentSettings(), overlay: overlay)
        s.events.connected = { [weak self, weak s] _ in
            guard let self, let s, self.session === s else { return }
            self.status = .connected
            let queued = self.pendingText
            self.pendingText.removeAll()
            queued.forEach { self.session?.sendText($0) }
            if self.live { s.startLive(provider: LiveProviders.forApp(self.liveProvider)) }
        }
        s.events.disconnected = { [weak self, weak s] why in
            guard let self, let s, self.session === s else { return }
            self.pendingText.removeAll()
            self.resetScope()
            self.status = .unreachable(why)
            self.statusNote = why
            self.statusNoteIsWarning = true
            self.overlay.model.showError(why)
        }
        s.events.liveState = { [weak self, weak s] l in
            guard let self, let s, self.session === s else { return }
            self.liveDetail = l.error ?? l.provider.map { "\($0.split(separator: ":").last ?? "") · \(Int((l.fps ?? 1).rounded())) fps" }
            if let err = l.error {
                self.statusNote = err
                self.statusNoteIsWarning = true
            }
            if !l.on && self.live { self.endLive(notify: false) }
        }
        s.events.label = { [weak self, weak s] l in
            guard let self, let s, self.session === s else { return }
            self.statusDetail = l.detail
            self.label = BuddyState(label: l.label)
            if l.label == "Paused", l.detail == "You took control" {
                self.statusNote = "Paused · You took control"
                self.statusNoteIsWarning = false
            }
        }
        s.events.task = { [weak self, weak s] update in
            guard let self, let s, self.session === s else { return }
            self.taskUpdated(update)
        }
        s.events.commandDone = { [weak self, weak s] c, out in
            guard let s, self?.session === s else { return }
            self?.commandDone(c, out)
        }
        s.events.clock = { [weak self, weak s] c in
            guard let s, self?.session === s else { return }
            self?.clock(c)
        }
        s.events.error = { [weak self, weak s] e in
            guard let s, self?.session === s else { return }
            self?.statusNote = e.message
            self?.statusNoteIsWarning = true
        }
        s.events.log = { msg in
            NSLog("SkyKite: %@", msg)
            Self.appendLog(msg)
        }
        status = .connecting
        session = s
        s.start()
    }

    func ask(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard scope != .needsTarget, !t.isEmpty else { return }
        if !demoRunActive && effectiveMode != .dryRun && (!CGPreflightScreenCaptureAccess() || !AXIsProcessTrusted()) {
            permissionsDismissed = false
        }
        recordPrompt(t)
        statusNote = nil
        statusNoteIsWarning = false
        lastOutcome = nil
        overlay.model.anchorNearPointer()
        if effectiveMode == .drive && CGPreflightScreenCaptureAccess() && AXIsProcessTrusted() {
            onSubmitDriveTask?()
        }
        if let session, status == .connected {
            session.sendText(t)
        } else {
            pendingText.append(t)
            if status != .connecting { connect() }
        }
        draft = ""
    }

    /// Safe 10-second offline Dry-run walkthrough; repeatable anytime without touching settings or windows.
    func runDemo() {
        resetScope()
        demoRunActive = true
        lastOutcome = nil
        onSubmitDriveTask?()
        pendingText = ["Demo: highlight and plan without clicking anything"]
        openSession()
    }

    func stop() {
        pendingText.removeAll()
        session?.userStop()
    }

    // MARK: - Live

    func setLive(_ on: Bool) {
        if on == live { return }
        if !on { endLive(notify: true); return }
        guard scope != .needsTarget, !ProviderCatalog.provider(named: provider).scripted else { return }
        if listening { stopListening() }
        statusNote = nil
        statusNoteIsWarning = false
        mic.onLevel = { [weak self] lv in DispatchQueue.main.async { self?.overlay.model.setMicLevel(lv) } }
        mic.onChunk = { [weak self] c in
            guard let self, self.live else { return }
            self.audioSeq &+= 1
            self.session?.sendAudio(c, seq: self.audioSeq)
        }
        do { try mic.start() } catch {
            statusNote = "Microphone unavailable. Allow Microphone in System Settings."
            statusNoteIsWarning = true
            overlay.model.showError("Microphone unavailable")
            return
        }
        live = true
        liveDetail = "Starting"
        if let session, status == .connected {
            session.startLive(provider: LiveProviders.forApp(liveProvider))
        } else if status != .connecting {
            connect()
        }
        overlay.model.set(state: .listening, text: "Live")
    }

    func endLive(notify: Bool) {
        guard live else { return }
        live = false
        liveDetail = nil
        mic.stop()
        if notify { session?.stopLive() }
        overlay.model.setMicLevel(0)
        overlay.model.set(state: .idle)
    }

    /// Push to talk: hold hotkey (default ⌥Space). In Live mode the mic is already open.
    func startListening() {
        guard scope != .needsTarget, !ProviderCatalog.provider(named: provider).scripted, !listening, !live else { return }
        if let missing = missingKey {
            statusNote = missing
            statusNoteIsWarning = true
            overlay.model.showError(missing)
            return
        }
        statusNote = nil
        statusNoteIsWarning = false
        if session == nil || status != .connected { connect() }
        guard session != nil else { return }
        session?.resumeInput()
        audioSeq = 0
        mic.onLevel = { [weak self] lv in DispatchQueue.main.async { self?.overlay.model.setMicLevel(lv) } }
        mic.onChunk = { [weak self] c in
            guard let self else { return }
            self.audioSeq &+= 1
            self.session?.sendAudio(c, seq: self.audioSeq)
        }
        do {
            try mic.start()
            listening = true
            overlay.model.set(state: .listening, text: "Listening…")
        } catch {
            statusNote = "Microphone unavailable. Allow Microphone in System Settings."
            statusNoteIsWarning = true
            overlay.model.showError("Microphone unavailable")
        }
    }

    func stopListening() {
        guard listening, !live else { return }
        mic.stop()
        listening = false
        if audioSeq == 0 {
            overlay.model.set(state: .idle)
            return
        }
        if effectiveMode == .drive { onSubmitDriveTask?() }
        session?.endAudio()
        overlay.model.set(state: .thinking, text: "Thinking…")
    }

    // MARK: - Live Task Progress & Last Outcome

    func taskUpdated(_ t: TaskUpdated) {
        if t.state == "active" {
            if var active = current, active.id == t.taskID {
                active.title = t.title
                current = active
            } else {
                current = ActiveTask(id: t.taskID, title: t.title, started: Date())
            }
            return
        }

        let elapsed = current?.id == t.taskID ? current!.duration : 0
        let count = current?.id == t.taskID ? current!.steps.count : 0
        let summary = t.notes.last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? (t.state == "done" ? "Done" : "Stopped")
        lastOutcome = LastOutcome(
            title: t.title,
            summary: summary.isEmpty ? t.title : summary,
            ok: t.state == "done",
            steps: count,
            duration: elapsed
        )
        Self.appendLog("task \(t.state) \"\(t.title)\" (\(count) steps, \(String(format: "%.1fs", elapsed))): \(summary)")
        if current?.id == t.taskID {
            current = nil
        }

        if demoRunActive {
            demoRunActive = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                guard let self, self.current == nil, !self.live else { return }
                self.session?.close()
                self.session = nil
                self.status = .off
            }
        }
    }

    func commandDone(_ c: AgentCommand, _ out: ExecOutcome) {
        guard var active = current else { return }
        var s = Step(id: c.id, line: c.line, text: Step.words(for: c.line), status: out.ok ? .done : .failed, ok: out.ok, via: out.via)
        if case .type = CommandParser.parse(c.line)?.command {
            s.line = "type [hidden]"
            s.text = out.ok ? "Typed text" : "Text entry stopped"
        }
        if let j = active.steps.firstIndex(where: { $0.id == c.id }) {
            active.steps[j] = s
        } else {
            active.steps.append(s)
        }
        current = active
    }

    func clock(_ c: ClockReport) {
        guard var active = current,
              let j = active.steps.firstIndex(where: { $0.id == c.cmdID }) else { return }
        active.steps[j].totalMs = [c.obs, c.net, c.inf, c.disp, c.app, c.fb].compactMap { $0 }.reduce(0, +)
        current = active
    }
}

extension Step {
    static func words(for line: String) -> String {
        guard let c = CommandParser.parse(line)?.command else { return line }
        switch c {
        case .type(let t): return "Typed \"\(t)\""
        case .click: return "Clicked"
        case .double: return "Double-clicked"
        case .press(let k): return "Pressed \(k.joined(separator: "+"))"
        case .scroll: return "Scrolled"
        case .drag: return "Dragged"
        case .move: return "Moved"
        case .wait(let ms): return "Waited \(ms) ms"
        case .open(let app): return "Opened \(app)"
        case .highlight(_, _, _, _, let label): return label.map { "Pointed at \"\($0)\"" } ?? "Highlighted target"
        case .say(let t): return "Said \"\(t)\""
        case .done(let t): return t.isEmpty ? "Done" : t
        case .inspect: return "Looked closer"
        default: return line
        }
    }
}

// MARK: - Keychain & permissions

enum KeychainStore {
    static let service = "ai.skykite.app"

    @discardableResult
    static func save(_ value: String, account: String) -> Bool {
        let data = Data(value.utf8)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func read(account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func has(account: String) -> Bool { !(read(account: account) ?? "").isEmpty }

    @discardableResult
    static func delete(account: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        return SecItemDelete(q as CFDictionary) == errSecSuccess
    }
}

/// Permission checks; none of these prompt on refresh.
final class PermissionsModel: ObservableObject {
    @Published var screen = CGPreflightScreenCaptureAccess()
    @Published var accessibility = AXIsProcessTrusted()
    @Published var microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    var timer: Timer?

    func poll() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
        microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
    static func open(_ pane: String) {
        switch pane {
        case "Privacy_ScreenCapture":
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        case "Privacy_Accessibility":
            if !AXIsProcessTrusted() {
                let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(opts)
            }
        case "Privacy_Microphone":
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                return
            }
        default:
            break
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
