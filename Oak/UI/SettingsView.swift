import SwiftUI
import WebKit

/// Settings (#14): model, API credentials, agent, privacy, about.
struct SettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            ModelSection()
            if settings.primaryModel != .applePrivateCloud {
                APISection(openAI: settings.primaryModel == .openAI).id(settings.primaryModel)
            }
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
            Picker("Model", selection: $settings.primaryModel) {
                ForEach(PrimaryModel.allCases) { m in
                    Text(m.title).tag(m)
                }
            }
            .accessibilityIdentifier("primaryModel")
            if case .unavailable(let reason)? = availability[settings.primaryModel] {
                Label("\(settings.primaryModel.title): \(reason)", systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Model")
        } footer: {
            Text("Every task runs on this model only. Oak never switches models during a task.")
        }
        .task(id: app.settings.secretsVersion) {
            availability = [
                .applePrivateCloud: AppleProvider.availability(),
                .openAI: app.settings.openAIProvider != nil ? .available : .unavailable(reason: String(localized: "Add an API key below.")),
                .claude: app.settings.hasClaudeAPIKey ? .available : .unavailable(reason: String(localized: "Add an API key below.")),
            ]
        }
    }
}

private struct APISection: View {
    let openAI: Bool
    @Environment(AppModel.self) private var app
    @State private var keyInput = ""
    @State private var testResult: String?
    @State private var testing = false
    @State private var testSucceeded = false

    var body: some View {
        @Bindable var settings = app.settings
        let model = openAI ? $settings.openAIModel : $settings.claudeModel
        let maskedKey = openAI ? SettingsStore.mask(settings.openAIAPIKey) : settings.maskedAPIKey
        Section {
            if !openAI {
                TextField("Endpoint", text: $settings.claudeEndpoint)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                if let error = SettingsStore.validateEndpoint(settings.claudeEndpoint) {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
            if let masked = maskedKey {
                LabeledContent("API key", value: masked)
                Button("Remove API key", role: .destructive) { setKey(nil) }
            } else {
                SecureField("API key", text: $keyInput)
                    .textContentType(.password)
                    .onSubmit(saveKey)
                    .accessibilityIdentifier("apiKeyField")
                Button("Save API key", action: saveKey).disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                TextField("Model", text: model)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                Menu {
                    ForEach(openAI ? OpenAIProvider.suggestions : ClaudeConfig.suggestedModels, id: \.self) { m in Button(m) { model.wrappedValue = m } }
                } label: { Image(systemName: "chevron.up.chevron.down") }
                .accessibilityLabel("Suggested models")
            }
            Button {
                Task { await test() }
            } label: {
                HStack { Text("Test connection"); if testing { Spacer(); ProgressView().controlSize(.small) } }
            }
            .disabled(testing || maskedKey == nil || (!openAI && SettingsStore.validateEndpoint(settings.claudeEndpoint) != nil))
            if let testResult {
                Text(testResult).font(.footnote).foregroundStyle(testSucceeded ? .green : .red)
                    .textSelection(.enabled)
            }
        } header: {
            Text(openAI ? "OpenAI" : "Claude")
        } footer: {
            Text("The API key is stored in the Keychain on this device only.")
        }
    }

    private func setKey(_ key: String?) {
        if openAI { app.settings.setOpenAIAPIKey(key) } else { app.settings.setClaudeAPIKey(key) }
        testResult = nil
    }

    private func saveKey() {
        let key = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        setKey(key)
        keyInput = ""
    }

    private func test() async {
        testing = true
        defer { testing = false }
        let error: String?
        if openAI {
            guard let provider = app.settings.openAIProvider else { return }
            error = await provider.testConnection()
        } else {
            guard let config = app.settings.claudeConfig else { return }
            error = await ClaudeProvider(config: config).testConnection()
        }
        testSucceeded = error == nil
        testResult = error ?? String(localized: "Connected.")
    }
}

private struct PrivacySection: View {
    @Environment(AppModel.self) private var app
    @State private var confirmClear = false
    @State private var confirmClearHistory = false
    @State private var cleared: String?

    var body: some View {
        @Bindable var settings = app.settings
        Section {
            Picker("Keep task history", selection: $settings.historyRetention) {
                ForEach(TaskHistoryRetention.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .onChange(of: settings.historyRetention) { _, retention in
                app.history.prune(retention: retention)
            }
            .accessibilityIdentifier("historyRetentionPicker")
            Button("Clear task history", role: .destructive) { confirmClearHistory = true }
                .disabled(app.history.records.isEmpty)
                .confirmationDialog("Clear all saved task history?", isPresented: $confirmClearHistory) {
                    Button("Clear task history", role: .destructive) {
                        app.history.clearAll()
                        cleared = String(localized: "Task history cleared.")
                    }
                    Button(role: .cancel) {}
                }
            Button("Clear website data", role: .destructive) { confirmClear = true }
                .confirmationDialog("Clear cookies, logins and site data?", isPresented: $confirmClear) {
                    Button("Clear website data", role: .destructive) {
                        Task {
                            let store = WKWebsiteDataStore.default()
                            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
                            cleared = String(localized: "Website data cleared.")
                        }
                    }
                }
            Button("Clear transcript") {
                app.session.transcript.clear()
                app.session.finalAnswer = nil
                cleared = String(localized: "Transcript cleared.")
            }
            .disabled(app.session.isRunning)
            if let cleared { Text(cleared).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Privacy")
        } footer: {
            Text("""
            With Private Cloud Compute, tasks run on Apple's Private Cloud Compute servers. \
            With Claude or OpenAI, your prompt, page snapshots, page text and screenshots are sent to the selected \
            provider's API. Passwords and codes you enter in Oak's secure form are never sent to any model or saved in history. \
            Cookies and site data are never sent.
            """)
        }
    }
}
