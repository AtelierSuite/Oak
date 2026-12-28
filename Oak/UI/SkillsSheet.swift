import SwiftUI
import UniformTypeIdentifiers

/// Menu → Skills (#13): list, import, enable/disable, details.
struct SkillsSheet: View {
    @Environment(AppModel.self) private var app
    #if DEBUG && ATELIER_SCREENSHOTS && os(macOS)
    @State private var showingTimetable = ScreenshotMode.stage == "08-routines"
    #endif
    @State private var importing = false
    @State private var toDelete: Skill?
    @State private var activeDraft: SkillDraft?

    var body: some View {
        let store = app.skills
        List {
            if let error = store.lastImportError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("importError")
                }
            }
            if store.skills.isEmpty {
                Section {
                    EmptySkillsView()
                }
            } else {
                Section {
                    ForEach(store.skills) { skill in
                        NavigationLink {
                            SkillDetailView(name: skill.name)
                        } label: {
                            SkillRow(skill: skill)
                        }
                        .accessibilityIdentifier("skill-\(skill.name)")
                        .swipeActions(edge: .trailing) {
                            Button("Delete", role: .destructive) { toDelete = skill }
                        }
                        .contextMenu {
                            Button("Run", systemImage: "play") { run(skill) }
                            Button(skill.enabled ? "Disable" : "Enable") { store.setEnabled(skill.name, !skill.enabled) }
                            Button("Delete", systemImage: "trash", role: .destructive) { toDelete = skill }
                        }
                    }
                } footer: {
                    Text("Type / in the prompt bar to run a skill.")
                }
            }
            let availableExamples = ExampleSkills.all.filter { store.skill(named: $0.name) == nil }
            if !availableExamples.isEmpty {
                Section("Examples") {
                    ForEach(availableExamples) { example in
                        ExampleSkillRow(example: example) {
                            addExample(example)
                        }
                    }
                }
            }
        }
        .navigationTitle("Skills")
        #if DEBUG && ATELIER_SCREENSHOTS && os(macOS)
        .navigationDestination(isPresented: $showingTimetable) {
            SkillDetailView(name: "ferry-times")
        }
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Import", systemImage: "square.and.arrow.down") { importing = true }
                    .accessibilityIdentifier("importSkill")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder, .zip, UTType(filenameExtension: "md") ?? .plainText, .plainText],
                      allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            importSkill(url)
        }
        .confirmationDialog("A skill named \(app.skillConflict?.name ?? "") already exists.", isPresented: Binding(get: { app.skillConflict != nil }, set: { if !$0 { app.skillConflict = nil } }), titleVisibility: .visible, presenting: app.skillConflict) { conflict in
            Button("Replace", role: .destructive) { importSkill(conflict.url, replace: true) }
            Button(role: .cancel) { app.skillConflict = nil }
        }
        .confirmationDialog("Delete /\(toDelete?.name ?? "")?", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), titleVisibility: .visible) {
            Button("Delete Skill", role: .destructive) {
                if let s = toDelete { try? store.delete(s.name) }
                toDelete = nil
            }
        }
        .navigationDestination(item: $activeDraft) { draft in
            SkillDraftEditorView(draft: draft)
        }
        .onAppear {
            if let draft = app.pendingSkillDraft { activeDraft = draft }
        }
        .onChange(of: app.pendingSkillDraft) { _, draft in
            activeDraft = draft
        }
        .onChange(of: activeDraft) { _, draft in
            if draft == nil, app.pendingSkillDraft != nil { app.pendingSkillDraft = nil }
        }
    }

    private func importSkill(_ url: URL, replace: Bool = false) {
        do {
            try app.skills.importSkill(from: url, mode: replace ? .replace : .failOnConflict)
            app.skillConflict = nil
        } catch SkillError.conflict(let name) {
            app.skillConflict = AppModel.SkillConflict(url: url, name: name)
        } catch {
            app.skills.lastImportError = error.localizedDescription
        }
    }

    private func addExample(_ example: ExampleSkill) {
        withAnimation {
            do {
                try app.skills.installExample(example)
            } catch {
                app.skills.lastImportError = error.localizedDescription
            }
        }
    }

    private func run(_ skill: Skill) {
        app.presentedSheet = nil
        app.selectedCommand = skill.name
        app.focusPrompt(prefill: "")
    }
}

private struct ExampleSkillRow: View {
    let example: ExampleSkill
    let onAdd: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("/" + example.name).font(.body.monospaced().weight(.semibold))
                Text(example.localizedSummary).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Add", action: onAdd)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("addExample-\(example.name)")
        }
        .padding(.vertical, 2)
    }
}

private struct SkillRow: View {
    @Environment(AppModel.self) private var app
    let skill: Skill

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("/" + skill.name).font(.body.monospaced().weight(.semibold))
                Text(skill.description).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 6) {
                    if !skill.allowedDomains.isEmpty {
                        Badge(text: skill.allowedDomains.count == 1 ? skill.allowedDomains[0] : String(localized: "\(skill.allowedDomains.count) domains"),
                              systemImage: "globe")
                    }
                }
            }
            Spacer()
            Toggle("Enabled", isOn: Binding(get: { skill.enabled }, set: { app.skills.setEnabled(skill.name, $0) }))
                .labelsHidden()
                .accessibilityIdentifier("toggle-\(skill.name)")
        }
        .opacity(skill.enabled ? 1 : 0.6)
    }
}

private struct Badge: View {
    let text: String
    let systemImage: String

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: .capsule)
    }
}

private struct EmptySkillsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("No skills yet", systemImage: "puzzlepiece.extension").font(.headline)
            Text("A skill teaches Oak a repeatable task. It's a folder (or .zip) with a SKILL.md file, or a single .md file:")
                .font(.callout)
            Text(verbatim: "---\nname: order-groceries\ndescription: Re-order my usual groceries\n---\n# Instructions…")
                .font(.caption.monospaced())
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: .rect(cornerRadius: 8))
            Text("Tap Import to add one, then run it with /name in the prompt bar.")
                .font(.callout)
            Link("How to write skills", destination: URL(string: "https://github.com/AtelierSuite/Oak#writing-skills")!)
                .font(.callout)
        }
        .padding(.vertical, 6)
        .accessibilityIdentifier("skillsEmptyState")
    }
}

/// Row detail: rendered SKILL.md, files, metadata, Run, Rename, Export, Delete.
private struct SkillDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var name: String
    @State private var renaming = false
    @State private var newName = ""
    @State private var renameError: String?
    @State private var confirmDelete = false

    var body: some View {
        if let skill = app.skills.skill(named: name) {
            List {
                Section {
                    Button("Run /\(skill.name)", systemImage: "play.fill") {
                        app.presentedSheet = nil
                        app.selectedCommand = skill.name
                        app.focusPrompt(prefill: "")
                    }
                    .disabled(!skill.enabled)
                    .accessibilityIdentifier("runSkill")
                }
                Section("Instructions") {
                    Text(AnswerCard.render(app.skills.skillMarkdown(skill.name) ?? skill.body))
                        .textSelection(.enabled)
                }
                Section("Details") {
                    LabeledContent("Description", value: skill.description)
                    if !skill.allowedDomains.isEmpty {
                        LabeledContent("Allowed domains", value: skill.allowedDomains.joined(separator: ", "))
                    }
                    if let hint = skill.argumentsHint { LabeledContent("Arguments", value: hint) }
                    LabeledContent("Imported", value: skill.importedAt.formatted(date: .abbreviated, time: .shortened))
                    if let src = skill.sourceFilename { LabeledContent("Source", value: src) }
                }
                if !skill.files.isEmpty {
                    Section("Files") {
                        ForEach(skill.files, id: \.self) { Text($0).font(.callout.monospaced()) }
                    }
                }
                Section {
                    Button("Rename", systemImage: "pencil") { newName = skill.name; renaming = true }
                    if let url = try? app.skills.exportZip(skill.name) {
                        ShareLink(item: url) { Label("Export", systemImage: "square.and.arrow.up") }
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                        .accessibilityIdentifier("deleteSkill")
                }
            }
            .navigationTitle("/" + skill.name)
            .alert("Rename skill", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("Rename") {
                    do { try app.skills.rename(skill.name, to: newName); name = newName } catch { renameError = error.localizedDescription }
                }
                Button(role: .cancel) {}
            }
            .alert("Couldn't rename", isPresented: Binding(get: { renameError != nil }, set: { if !$0 { renameError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(renameError ?? "") }
            .confirmationDialog("Delete /\(skill.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Skill", role: .destructive) {
                    try? app.skills.delete(skill.name)
                    dismiss()
                }
            }
        } else {
            ContentUnavailableView("Skill removed", systemImage: "puzzlepiece.extension")
        }
    }
}

private struct SkillDraftEditorView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var description: String
    @State private var domainsText: String
    @State private var bodyText: String
    @State private var saveError: String?

    init(draft: SkillDraft) {
        _name = State(initialValue: draft.name)
        _description = State(initialValue: draft.description)
        _domainsText = State(initialValue: draft.allowedDomains.joined(separator: ", "))
        _bodyText = State(initialValue: draft.body)
    }

    private var parsedDomains: [String] {
        domainsText.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        Form {
            if let saveError {
                Section {
                    Label(saveError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            Section("Skill") {
                TextField("Name", text: $name)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .accessibilityIdentifier("draftSkillName")
                TextField("Description", text: $description)
                    .accessibilityIdentifier("draftSkillDescription")
                TextField("Allowed domains (optional)", text: $domainsText)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .accessibilityIdentifier("draftSkillDomains")
            }
            Section("Instructions") {
                TextEditor(text: $bodyText)
                    .font(.callout.monospaced())
                    .frame(minHeight: 220)
                    .accessibilityIdentifier("draftSkillBody")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("New Skill")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(role: .cancel) {
                    app.pendingSkillDraft = nil
                    dismiss()
                }
                .accessibilityIdentifier("cancelSkillDraft")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(role: .confirm) {
                    save()
                }
                .accessibilityIdentifier("saveSkillDraft")
            }
        }
    }

    private func save() {
        let draft = SkillDraft(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            allowedDomains: parsedDomains,
            body: bodyText
        )
        let markdown = draft.renderMarkdown()
        do {
            try app.skills.install(files: ["SKILL.md": Data(markdown.utf8)], sourceFilename: nil, mode: .failOnConflict)
            app.pendingSkillDraft = nil
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
