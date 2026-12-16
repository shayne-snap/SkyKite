import AppKit
import SkyKiteClient
import SkyKiteCore
import SwiftUI

/// Menu-bar popover: ultra-minimal command surface (no inline history clutter).
struct PopoverView: View {
    @ObservedObject var state: AppState
    var openSettings: () -> Void = {}

    @StateObject private var perms = PermissionsModel()
    @FocusState private var askFocused: Bool
    @State private var apps: [NSRunningApplication] = []
    @State private var inlineKeyDraft = ""
    @State private var inlineKeyFailed = false

    private var chosenProvider: ProviderCatalog.Provider {
        ProviderCatalog.provider(named: state.provider)
    }

    private var missingPermissions: [(label: String, pane: String)] {
        guard state.effectiveMode != .dryRun else { return [] }
        var missing: [(String, String)] = []
        if !perms.screen { missing.append(("Screen Recording", "Privacy_ScreenCapture")) }
        if !perms.accessibility { missing.append(("Accessibility", "Privacy_Accessibility")) }
        return missing
    }

    private var showPermissionsCard: Bool {
        !missingPermissions.isEmpty && !state.permissionsDismissed
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            commandBar
                .padding(.horizontal, 14)
                .padding(.bottom, hasUnifiedArea ? 10 : 12)

            if let t = state.current {
                nowCard(t)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            } else if state.missingKey != nil {
                inlineKeyCard
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            } else if showPermissionsCard {
                inlinePermissionsCard
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            } else if let note = state.statusNote {
                noticeBanner(note)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            } else if let outcome = state.lastOutcome {
                lastOutcomeBar(outcome)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            } else if state.effectiveMode != .drive {
                scopeHint
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }

            Divider().overlay(P.hairline)
            footer
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .background(P.surface.opacity(Theme.Accessibility.reduceTransparency ? 1 : 0))
        .onAppear {
            refreshApps()
            perms.refresh()
            perms.poll()
        }
        .onDisappear { perms.timer?.invalidate() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refreshApps() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in refreshApps() }
    }

    private var hasUnifiedArea: Bool {
        state.current != nil || state.missingKey != nil || showPermissionsCard || state.statusNote != nil || state.lastOutcome != nil || state.effectiveMode != .drive
    }

    // MARK: - 1. Header

    var header: some View {
        HStack(spacing: 6) {
            DropMark(size: 18)
            Text("SkyKite").font(T.headline).foregroundStyle(P.ink)
            Spacer(minLength: 4)
            scopeMenu
            Button(action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 12.5))
                    .foregroundStyle(P.ink2)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Settings")
            .accessibilityLabel("Settings")
        }
    }

    var scopeMenu: some View {
        Menu {
            Button {
                state.selectAllScreen()
            } label: {
                Label("All Screen", systemImage: state.effectiveMode == .drive ? "checkmark" : "display")
            }

            Divider()
            Section("Background · hands-free") {
                if apps.isEmpty {
                    Text("No open apps")
                } else {
                    ForEach(apps, id: \.processIdentifier) { app in
                        let selected = state.effectiveMode == .background && state.target?.processIdentifier == app.processIdentifier
                        Button {
                            state.selectBackgroundApp(app)
                        } label: {
                            HStack {
                                if selected {
                                    Image(systemName: "checkmark")
                                } else if let icon = app.icon {
                                    Image(nsImage: icon)
                                }
                                Text(app.localizedName ?? String(app.processIdentifier))
                            }
                        }
                    }
                }
            }

            Divider()
            Section("Safe preview") {
                Button {
                    state.selectPreviewOnly()
                } label: {
                    Label("Preview only (Dry-run)", systemImage: state.effectiveMode == .dryRun ? "checkmark" : "eye")
                }
                Button {
                    state.runDemo()
                } label: {
                    Label("Run 10s Demo", systemImage: "play.circle")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: state.scopeIcon)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(P.canopy)
                Text(state.scopeLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(P.ink2)
                    .lineLimit(1)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(state.current != nil || state.live || state.listening)
        .accessibilityLabel("Target scope")
    }

    func refreshApps() {
        apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0 != NSRunningApplication.current
        }.sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    }

    // MARK: - 2. Unified Command Bar

    var commandBar: some View {
        HStack(spacing: 6) {
            if state.listening {
                Circle().fill(P.canopy).frame(width: 7, height: 7)
                Text("Listening… release to send")
                    .font(T.callout)
                    .foregroundStyle(P.canopy)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Send") { state.stopListening() }
                    .buttonStyle(LinkButton(color: P.canopy))
            } else {
                TextField("Ask SkyKite…", text: $state.draft)
                    .textFieldStyle(.plain)
                    .font(T.body)
                    .foregroundStyle(P.ink)
                    .focused($askFocused)
                    .onSubmit { state.ask(state.draft) }
                    .onKeyPress(.upArrow) { state.recallPreviousPrompt() ? .handled : .ignored }
                    .onKeyPress(.downArrow) { state.recallNextPrompt() ? .handled : .ignored }
                    .disabled(state.missingKey != nil || state.scope == .needsTarget)

                if state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(state.hotkeyLabel)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(P.ink3)
                        .padding(.horizontal, 4)
                } else {
                    Button { state.ask(state.draft) } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 21))
                            .foregroundStyle(P.canopy)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send")
                }

                liveButton
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, 5)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(P.surfaceSunken))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(askFocused || state.listening || state.live ? P.canopy.opacity(0.55) : P.hairlineStrong, lineWidth: askFocused || state.listening || state.live ? 1.25 : 0.5)
        )
    }

    var liveButton: some View {
        let disabled = chosenProvider.scripted || state.missingKey != nil || state.scope == .needsTarget
        return Button {
            state.setLive(!state.live)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: state.live ? "waveform" : "mic.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("Live")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(state.live ? .white : (disabled ? P.ink3 : P.ink))
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(state.live ? P.canopy : P.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(state.live ? Color.clear : P.hairlineStrong, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(state.live ? "Stop Live voice session" : "Start continuous Live voice & screen session")
        .accessibilityLabel(state.live ? "Stop Live" : "Start Live")
    }

    // MARK: - 3. Unified Status & Progressive Setup Area

    var inlineKeyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Add an API key to start")
                    .font(T.headline)
                    .foregroundStyle(P.ink)
                Spacer()
                Button("Try Demo") { state.runDemo() }
                    .buttonStyle(LinkButton(color: P.canopy))
            }

            HStack(spacing: 8) {
                Picker("", selection: Binding(
                    get: { state.provider },
                    set: { name in
                        state.provider = name
                        state.model = ProviderCatalog.provider(named: name).defaultModel
                        inlineKeyDraft = ""
                        inlineKeyFailed = false
                        state.modelSettingsChanged()
                    }
                )) {
                    ForEach(ProviderCatalog.providers.filter { !$0.scripted }, id: \.name) {
                        Text($0.name).tag($0.name)
                    }
                }
                .labelsHidden()
                .frame(width: 120)

                Spacer()

                if chosenProvider.keyURL != nil {
                    Button {
                        AppState.openKeyConsole(for: state.provider)
                    } label: {
                        HStack(spacing: 3) {
                            Text("Get a key")
                            Image(systemName: "arrow.up.right").font(.system(size: 9.5, weight: .semibold))
                        }
                    }
                    .buttonStyle(LinkButton(color: P.canopy))
                }
            }

            if let account = chosenProvider.keyAccount {
                HStack(spacing: 6) {
                    SecureField("Paste \(chosenProvider.name) API key", text: $inlineKeyDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { saveInlineKey(account: account) }
                    Button("Save") { saveInlineKey(account: account) }
                        .buttonStyle(PrimaryButton())
                        .disabled(inlineKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if inlineKeyFailed {
                    Text("Could not save to Keychain. Try again.")
                        .font(T.caption)
                        .foregroundStyle(P.cutaway)
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).stroke(P.hairline, lineWidth: 0.5))
    }

    private func saveInlineKey(account: String) {
        let cleaned = inlineKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let ok = KeychainStore.save(cleaned, account: account)
        inlineKeyFailed = !ok
        guard ok else { return }
        inlineKeyDraft = ""
        state.modelSettingsChanged()
    }

    var inlinePermissionsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("Permissions needed")
                    .font(T.headline)
                    .foregroundStyle(P.ink)
                Spacer()
                Button("Try Demo") { state.runDemo() }
                    .buttonStyle(LinkButton(color: P.canopy))
                Button {
                    state.permissionsDismissed = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(P.ink3)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("Hide for now")
                .accessibilityLabel("Hide permissions reminder")
            }

            ForEach(missingPermissions, id: \.pane) { item in
                HStack(spacing: 8) {
                    Image(systemName: "circle")
                        .font(.system(size: 11))
                        .foregroundStyle(P.ink3)
                    Text(item.label)
                        .font(T.body)
                        .foregroundStyle(P.ink)
                    Spacer()
                    Button {
                        PermissionsModel.open(item.pane)
                    } label: {
                        HStack(spacing: 3) {
                            Text("Allow")
                            Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                        }
                    }
                    .buttonStyle(LinkButton(color: P.canopy))
                }
                .frame(height: 22)
            }

            if !perms.screen {
                HStack(spacing: 6) {
                    Text("Enabled Screen Recording?")
                        .font(T.caption)
                        .foregroundStyle(P.ink2)
                    Button("Relaunch") { AppState.relaunchApp() }
                        .buttonStyle(LinkButton(color: P.canopy))
                        .help("macOS requires relaunching after granting Screen Recording")
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).stroke(P.hairline, lineWidth: 0.5))
    }

    func noticeBanner(_ note: String) -> some View {
        let isTakeover = note.contains("You took control")
        let keyRelated = note.localizedCaseInsensitiveContains("key") || note.contains("401") || note.contains("403")
        let unreachable: Bool = { if case .unreachable = state.status { return true }; return false }()

        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: isTakeover ? "hand.raised.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(isTakeover ? P.holdDeep : P.cutaway)
                .padding(.top, 1)
            Text(note)
                .font(T.callout)
                .foregroundStyle(P.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            if keyRelated {
                Button("Settings") { openSettings() }
                    .buttonStyle(LinkButton(color: P.canopy))
            } else if unreachable {
                Button("Retry") { state.connect() }
                    .buttonStyle(LinkButton(color: P.canopy))
            } else {
                Button {
                    state.statusNote = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(P.ink3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
        .accessibilityElement(children: .combine)
    }

    var scopeHint: some View {
        HStack(spacing: 6) {
            Image(systemName: state.effectiveMode == .dryRun ? "eye" : "macwindow")
                .font(.system(size: 10))
                .foregroundStyle(P.ink3)
            Text(state.effectiveMode == .background
                 ? "Works inside \(state.target?.localizedName ?? "target app") · your pointer stays put."
                 : state.effectiveMode.note)
                .font(T.caption)
                .foregroundStyle(P.ink2)
            Spacer(minLength: 0)
        }
    }

    func lastOutcomeBar(_ outcome: LastOutcome) -> some View {
        HStack(spacing: 8) {
            StepGlyph(status: outcome.ok ? .done : .failed)
            Text(outcome.summary)
                .font(T.callout)
                .foregroundStyle(P.ink2)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                state.ask(outcome.title)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(P.ink2)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help("Run again: \(outcome.title)")
            .accessibilityLabel("Run again")
            Button {
                state.lastOutcome = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(P.ink3)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
    }

    func nowCard(_ t: ActiveTask) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(t.title).font(T.headline).foregroundStyle(P.ink).lineLimit(1)
                    Spacer()
                    Text(elapsed(t.duration)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink2)
                    Button { state.stop() } label: {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1.5).fill(P.cutaway).frame(width: 7, height: 7)
                            Text("Stop").font(T.label).foregroundStyle(P.ink)
                        }
                        .padding(.horizontal, 7).frame(height: 22)
                        .background(Capsule().fill(P.surface))
                        .overlay(Capsule().stroke(P.hairlineStrong, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop task")
                }
                .padding(.bottom, t.steps.isEmpty ? 0 : 8)

                if !t.steps.isEmpty {
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(P.hairlineStrong).frame(width: 1).padding(.leading, 7.5).padding(.vertical, 8)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(t.steps.suffix(5)) { s in
                                stepRow(s, time: ctx.date.timeIntervalSinceReferenceDate)
                            }
                        }
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
            .animation(Theme.Motion.soft, value: t.steps)
        }
    }

    func stepRow(_ s: Step, time: Double) -> some View {
        HStack(spacing: 8) {
            StepGlyph(status: s.status, time: time).background(Circle().fill(P.surfaceSunken))
            Text(s.text).font(s.status == .active || s.status == .waiting ? T.headline : T.body)
                .foregroundStyle(s.status == .todo ? P.ink3 : P.ink).lineLimit(1)
            Spacer()
            if s.status == .waiting {
                Text("confirm").font(T.mono).foregroundStyle(P.hold)
            } else if s.totalMs > 0 {
                Text(String(format: "%.1f s", s.totalMs / 1000)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink3)
            }
        }
        .frame(height: 23)
    }

    // MARK: - 4. Quiet Model Footer

    private var footerDotColor: Color {
        if state.missingKey != nil { return P.hold }
        if state.live || state.listening { return P.canopy }
        if state.label != .idle { return state.label.dot }
        return P.landed
    }

    var footer: some View {
        HStack(spacing: 10) {
            Button(action: openSettings) {
                HStack(spacing: 6) {
                    Circle().fill(footerDotColor).frame(width: 6, height: 6)
                    Text(state.activeModelSummary)
                        .font(T.caption)
                        .foregroundStyle(P.ink2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .buttonStyle(.plain)
            .help("Change model or API key")

            Spacer(minLength: 6)

            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(LinkButton())
        }
    }

    func elapsed(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}
