import SkyKiteClient
import SkyKiteCore
import SwiftUI

/// Single-page compact Settings: 440 x 540, zero sidebar, zero redundant knobs.
struct SettingsView: View {
    @ObservedObject var state: AppState
    @StateObject private var perms = PermissionsModel()
    @State private var keyDraft = ""
    @State private var replacingKey = false
    @State private var saveFailed = false
    @State private var liveKeyDraft = ""
    @State private var replacingLiveKey = false
    @State private var liveSaveFailed = false
    @State private var keychainRev = 0
    @State private var permCheckNote: String?

    var chosenProvider: ProviderCatalog.Provider {
        ProviderCatalog.provider(named: state.provider)
    }

    var chosenLivePreset: (label: String, spec: String, keyAccount: String) {
        LiveProviders.appPresets.first { $0.spec == state.liveProvider } ?? LiveProviders.appPresets[0]
    }

    var body: some View {
        let _ = keychainRev
        let _ = state.keychainRevision
        let p = chosenProvider
        let livePreset = chosenLivePreset
        let liveNeedsSeparateKey = livePreset.keyAccount != p.keyAccount

        Form {
            Section(header: FormHeader("Model")) {
                LabeledContent("Provider") {
                    Picker("", selection: Binding(get: { state.provider }, set: { name in
                        state.provider = name
                        state.model = ProviderCatalog.provider(named: name).defaultModel
                        keyDraft = ""
                        replacingKey = false
                        saveFailed = false
                        state.modelSettingsChanged()
                    })) {
                        ForEach(ProviderCatalog.providers, id: \.name) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                LabeledContent("Model") {
                    TextField("", text: $state.model, prompt: Text("Model name"))
                        .labelsHidden()
                        .font(T.mono)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(width: 210)
                        .onSubmit { state.modelSettingsChanged() }
                }

                if let account = p.keyAccount {
                    linkedKeyRow(
                        label: "\(p.name) key",
                        placeholder: "Paste \(p.name) key",
                        account: account,
                        draft: $keyDraft,
                        replacing: $replacingKey,
                        failed: $saveFailed
                    )
                }

                if p.keyURL != nil {
                    HStack {
                        Text("Stored in Keychain, never written to files.")
                            .font(T.caption).foregroundStyle(P.ink3)
                        Spacer(minLength: 4)
                        Button {
                            AppState.openKeyConsole(for: p.name)
                        } label: {
                            HStack(spacing: 3) {
                                Text("Get a key")
                                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                            }
                        }
                        .buttonStyle(LinkButton(color: P.canopy))
                    }
                }

                LabeledContent("Live model") {
                    Picker("", selection: $state.liveProvider) {
                        ForEach(LiveProviders.appPresets, id: \.spec) { preset in
                            Text("\(preset.label) (\(preset.spec.split(separator: ":").last ?? ""))").tag(preset.spec)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 230)
                }

                if liveNeedsSeparateKey {
                    linkedKeyRow(
                        label: "\(livePreset.label) key",
                        placeholder: "Paste key",
                        account: livePreset.keyAccount,
                        draft: $liveKeyDraft,
                        replacing: $replacingLiveKey,
                        failed: $liveSaveFailed
                    )
                }
            }

            Section(header: FormHeader("Controls & Safety")) {
                LabeledContent("Push to talk") {
                    Picker("", selection: $state.talkHotkey) {
                        ForEach(TalkHotkey.allCases) { preset in
                            Text(preset.menuLabel).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                Toggle(isOn: $state.confirmRisky) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Confirm risky actions")
                        Text("Ask before sending, deleting, or paying. Move mouse or press Esc twice to stop.")
                            .font(T.caption).foregroundStyle(P.ink2)
                    }
                }
            }

            Section(header: FormHeader("Permissions")) {
                permissionRow("Screen Recording", perms.screen, "Privacy_ScreenCapture")
                permissionRow("Accessibility", perms.accessibility, "Privacy_Accessibility")
                permissionRow("Microphone", perms.microphone, "Privacy_Microphone")
                HStack(spacing: 8) {
                    Button("Check all permissions") {
                        checkAllPermissions()
                    }
                    if let note = permCheckNote {
                        Text(note)
                            .font(T.caption)
                            .foregroundStyle(allPermissionsReady ? P.landed : P.holdDeep)
                    }
                    Spacer()
                    if !perms.screen {
                        Button("Relaunch") { AppState.relaunchApp() }
                    }
                }
            }

            Section {
                HStack(spacing: 10) {
                    DropMark(size: 18)
                    Text("SkyKite \(SkyKite.version)")
                        .font(T.callout).foregroundStyle(P.ink2)
                    Spacer()
                    Button("Run Demo") { state.runDemo() }
                        .disabled(state.current != nil || state.live || state.listening)
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(CanopySwitch())
        .tint(P.canopy)
        .frame(width: 440, height: 590)
        .onAppear { perms.refresh(); perms.poll() }
        .onDisappear { perms.timer?.invalidate() }
    }

    @ViewBuilder
    func linkedKeyRow(
        label: String,
        placeholder: String,
        account: String,
        draft: Binding<String>,
        replacing: Binding<Bool>,
        failed: Binding<Bool>
    ) -> some View {
        let hasKey = KeychainStore.has(account: account)
        if hasKey && !replacing.wrappedValue {
            LabeledContent(label) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(P.landed)
                    Text("Saved").font(T.callout).foregroundStyle(P.ink2)
                    Button("Replace") {
                        draft.wrappedValue = ""
                        failed.wrappedValue = false
                        replacing.wrappedValue = true
                    }
                    Button("Remove") {
                        KeychainStore.delete(account: account)
                        keychainRev += 1
                        state.modelSettingsChanged()
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(label) {
                    HStack(spacing: 6) {
                        SecureField("", text: draft, prompt: Text(placeholder))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 165)
                            .onSubmit { saveKey(draft: draft, account: account, replacing: replacing, failed: failed) }
                        Button("Save") {
                            saveKey(draft: draft, account: account, replacing: replacing, failed: failed)
                        }
                        .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if hasKey {
                            Button("Cancel") {
                                draft.wrappedValue = ""
                                replacing.wrappedValue = false
                                failed.wrappedValue = false
                            }
                        }
                    }
                }
                if failed.wrappedValue {
                    Text("Could not save to Keychain. Try again.").font(T.caption).foregroundStyle(.red)
                }
            }
        }
    }

    func saveKey(draft: Binding<String>, account: String, replacing: Binding<Bool>, failed: Binding<Bool>) {
        let cleaned = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let ok = KeychainStore.save(cleaned, account: account)
        failed.wrappedValue = !ok
        guard ok else { return }
        draft.wrappedValue = ""
        replacing.wrappedValue = false
        keychainRev += 1
        state.modelSettingsChanged()
    }

    private var allPermissionsReady: Bool {
        perms.screen && perms.accessibility && perms.microphone
    }

    private func checkAllPermissions() {
        perms.refresh()
        var missing: [(String, String)] = []
        if !perms.screen { missing.append(("Screen Recording", "Privacy_ScreenCapture")) }
        if !perms.accessibility { missing.append(("Accessibility", "Privacy_Accessibility")) }
        if !perms.microphone { missing.append(("Microphone", "Privacy_Microphone")) }

        if missing.isEmpty {
            permCheckNote = "All ready"
            return
        }
        permCheckNote = "\(missing.count) needed"
        // Request the first missing permission so System Settings opens cleanly to it.
        if let first = missing.first {
            PermissionsModel.open(first.1)
        }
    }

    func permissionRow(_ name: String, _ ok: Bool, _ pane: String) -> some View {
        LabeledContent(name) {
            if ok {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(P.landed)
                    Text("Allowed")
                        .font(T.callout)
                        .foregroundStyle(P.ink2)
                }
            } else {
                Button {
                    PermissionsModel.open(pane)
                } label: {
                    HStack(spacing: 3) {
                        Text("Allow")
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                    }
                }
            }
        }
    }
}
