import SwiftUI
import WebKit

/// Settings (#14): model, Claude, agent, privacy, about.
struct SettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            ModelSection()
            ClaudeSection()
            Section("Agent") {
                Stepper("Max steps: \(settings.maxSteps)", value: $settings.maxSteps, in: 5...200, step: 5)
                Stepper("Max duration: \(settings.maxDurationMinutes) min", value: $settings.maxDurationMinutes, in: 1...60)
                Toggle("Require confirmation for sensitive actions", isOn: $settings.requireConfirmation)
                if !settings.requireConfirmation {
                    Text("Purchases and payments always need your confirmation.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("Show thinking summaries in status", isOn: $settings.showThinkingSummaries)
            }
            PrivacySection()
            Section {
                Link(destination: URL(string: "https://github.com/AtelierSuite/Oak")!) {
                    HStack {
                        Text("Source Code")
                        Spacer()
                        Text(verbatim: "AtelierSuite/Oak")
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(.primary)
                .accessibilityIdentifier("sourceCodeLink")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }
}

private struct ModelSection: View {
    @Environment(AppModel.self) private var app
    @State private var availability: [PrimaryModel: Availability] = [:]

    var body: some View {
        @Bindable var settings = app.settings
        Section {
            Picker("Primary model", selection: $settings.primaryModel) {
                ForEach(PrimaryModel.allCases) { m in
                    Text(m.title).tag(m)
                }
            }
            .accessibilityIdentifier("primaryModel")
            ForEach(PrimaryModel.allCases) { m in
                if case .unavailable(let reason)? = availability[m] {
                    Label("\(m.title): \(reason)", systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Picker("Escalation to Claude", selection: $settings.escalationPolicy) {
                ForEach(EscalationPolicy.allCases) { Text($0.title).tag($0) }
            }
        } header: {
            Text("Model")
        } footer: {
            Text("Oak starts tasks on the primary model. When Apple's model can't finish a task, Oak can hand it to Claude.")
        }
        .task(id: app.settings.secretsVersion) {
            availability = [
                .appleAutomatic: AppleProvider.availability(.onDevice),
                .appleOnDevice: AppleProvider.availability(.onDevice),
                .applePrivateCloud: AppleProvider.availability(.privateCloud),
                .claude: app.settings.hasClaudeAPIKey ? .available : .unavailable(reason: "Add an API key below."),
            ]
        }
    }
}

private struct ClaudeSection: View {
    @Environment(AppModel.self) private var app
    @State private var keyInput = ""
    @State private var testResult: String?
    @State private var testing = false
    @State private var newHeaderName = ""
    @State private var newHeaderValue = ""

    var body: some View {
        @Bindable var settings = app.settings
        let usesClaude = settings.primaryModel == .claude || settings.escalationPolicy != .never
        Section {
            TextField("Endpoint", text: $settings.claudeEndpoint)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
            if let error = SettingsStore.validateEndpoint(settings.claudeEndpoint) {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            if let masked = settings.maskedAPIKey {
                LabeledContent("API key", value: masked)
                Button("Remove API key", role: .destructive) { settings.setClaudeAPIKey(nil) }
            } else {
                SecureField("API key", text: $keyInput)
                    .textContentType(.password)
                    .onSubmit(saveKey)
                    .accessibilityIdentifier("apiKeyField")
                Button("Save API key", action: saveKey).disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                TextField("Model", text: $settings.claudeModel)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                Menu {
                    ForEach(ClaudeConfig.suggestedModels, id: \.self) { m in Button(m) { settings.claudeModel = m } }
                } label: { Image(systemName: "chevron.up.chevron.down") }
                .accessibilityLabel("Suggested models")
            }
            if usesClaude {
                Picker("Reasoning level", selection: $settings.claudeEffort) {
                    Text("Low").tag("low"); Text("Medium").tag("medium"); Text("High").tag("high")
                    Text("X-High").tag("xhigh"); Text("Max").tag("max")
                }
                .pickerStyle(.segmented)
            }
            Stepper("Max output tokens: \(settings.claudeMaxTokens)", value: $settings.claudeMaxTokens, in: 1024...128_000, step: 1024)
            Toggle("Retry refusals on a fallback model", isOn: $settings.claudeRefusalFallback)
            DisclosureGroup("Custom headers") {
                ForEach(settings.claudeCustomHeaders.keys.sorted(), id: \.self) { name in
                    HStack {
                        Text(name).font(.callout.monospaced())
                        Spacer()
                        Text("••••").foregroundStyle(.secondary)
                        Button(role: .destructive) {
                            var h = settings.claudeCustomHeaders; h[name] = nil; settings.setClaudeCustomHeaders(h)
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                    }
                }
                TextField("Header name", text: $newHeaderName).autocorrectionDisabled()
                SecureField("Value", text: $newHeaderValue)
                Button("Add header") {
                    var h = settings.claudeCustomHeaders
                    h[newHeaderName.trimmingCharacters(in: .whitespaces)] = newHeaderValue
                    settings.setClaudeCustomHeaders(h)
                    newHeaderName = ""; newHeaderValue = ""
                }
                .disabled(newHeaderName.trimmingCharacters(in: .whitespaces).isEmpty || newHeaderValue.isEmpty)
            }
            Button {
                Task { await test() }
            } label: {
                HStack { Text("Test connection"); if testing { Spacer(); ProgressView().controlSize(.small) } }
            }
            .disabled(testing || !settings.hasClaudeAPIKey || SettingsStore.validateEndpoint(settings.claudeEndpoint) != nil)
            if let testResult {
                Text(testResult).font(.footnote).foregroundStyle(testResult == "Connected." ? .green : .red)
                    .textSelection(.enabled)
            }
        } header: {
            Text("Claude")
        } footer: {
            Text("The API key and custom headers are stored in the Keychain on this device only.")
        }
    }

    private func saveKey() {
        let key = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        app.settings.setClaudeAPIKey(key)
        keyInput = ""
    }

    private func test() async {
        testing = true
        defer { testing = false }
        let error = await ClaudeProvider(config: app.settings.claudeConfig).testConnection()
        testResult = error ?? "Connected."
    }
}

private struct PrivacySection: View {
    @Environment(AppModel.self) private var app
    @State private var confirmClear = false
    @State private var cleared: String?

    var body: some View {
        Section {
            Button("Clear website data", role: .destructive) { confirmClear = true }
                .confirmationDialog("Clear cookies, logins and site data?", isPresented: $confirmClear) {
                    Button("Clear website data", role: .destructive) {
                        Task {
                            let store = WKWebsiteDataStore.default()
                            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
                            cleared = "Website data cleared."
                        }
                    }
                }
            Button("Clear transcript") {
                app.session.transcript.clear()
                app.session.finalAnswer = nil
                cleared = "Transcript cleared."
            }
            .disabled(app.session.isRunning)
            if let cleared { Text(cleared).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Privacy")
        } footer: {
            Text("""
            With Apple Intelligence, tasks run on this device (or on Apple's Private Cloud Compute when available). \
            With Claude, your prompt, page snapshots, page text and screenshots for the task are sent to the Claude \
            endpoint above. Passwords and codes you enter in Oak's secure form are never sent to any model. \
            Cookies and site data are never sent.
            """)
        }
    }
}
