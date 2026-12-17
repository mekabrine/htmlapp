import SwiftUI
import UniformTypeIdentifiers

/// Export the bundled skill as document bytes, never as a serialized URL.
private struct ForgeSkillExportDocument: FileDocument {
    static let filename = "HTMLApp-AI-App-Builder-SKILL.md"
    static let markdownType = UTType(filenameExtension: "md", conformingTo: .plainText) ?? .data
    static var readableContentTypes: [UTType] { [markdownType] }
    let bytes: Data

    init(bytes: Data) { self.bytes = bytes }

    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.bytes = bytes
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

struct AIConfigurationSettingsView: View {
    @AppStorage("htmlapp.aiBridge.enabled") private var aiBridgeEnabled = false
    @AppStorage("htmlapp.compactOutput.enabled") private var compactOutputEnabled = false
    @AppStorage("developerMode") private var developerMode = false
    @AppStorage("htmlapp.offlineForge.effort") private var offlineForgeEffort = "balanced"
    @AppStorage("htmlapp.forgeTaste.enabled") private var forgeTasteEnabled = false
    @AppStorage("htmlapp.forge.estimatedOutputUSDPerMillion") private var estimatedOutputUSDPerMillion = 0.0
    @State private var showTasteCleared = false
    @AppStorage("ai.quickMode.policy") private var quickModePolicy = "automatic"
    @AppStorage("ai.quickLowReasoning") private var quickLowReasoning = true
    @AppStorage("generationMusic.enabled") private var musicEnabled = false
    @AppStorage("generationMusic.url") private var musicURL = ""
    @AppStorage("generationMusic.sourceMode") private var musicSourceMode = "file"
    @AppStorage("generationMusic.remoteURL") private var remoteMusicURL = ""
    @AppStorage("generationMusic.localURL") private var localMusicURL = ""
    @AppStorage("generationMusic.volume") private var musicVolume = 0.6
    @ObservedObject private var generationMusic = GenerationMusic.shared
    @State private var compatibility = AISettingsStore.compatibility
    @State private var apiURL = AISettingsStore.apiURL
    @State private var apiKey = AISettingsStore.apiKey
    @State private var coderModel = AISettingsStore.model
    @State private var quickModel = AISettingsStore.quickModel
    @State private var plannerModel = AISettingsStore.plannerModel
    @State private var researchModel = AISettingsStore.researchModel
    @State private var uiModel = AISettingsStore.uiModel
    @State private var iconModel = AISettingsStore.iconModel
    @State private var verifierModel = AISettingsStore.verifierModelOverride
    @State private var requestDelay = AISettingsStore.requestDelaySeconds
    @State private var appearancePreference = AISettingsStore.appearancePreference
    @State private var saved = false
    @State private var showAdvancedRoles = false
    @State private var showAdvancedGeneration = false
    @State private var musicPrefetchTask: Task<Void, Never>?
    @State private var choosingMusicFile = false
    @State private var musicImportChoices: [URL] = []
    @State private var choosingImportedTrack = false
    @State private var musicFileError: String?
    @State private var skillExportDocument: ForgeSkillExportDocument?
    @State private var exportingSkill = false
    @State private var skillExportError: String?

    private func skillBytes(from url: URL) throws -> Data {
        let bytes = try Data(contentsOf: url)
        guard !bytes.isEmpty, String(data: bytes, encoding: .utf8) != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return bytes
    }

    private func saveSkill(_ url: URL) {
        do {
            skillExportDocument = ForgeSkillExportDocument(bytes: try skillBytes(from: url))
            skillExportError = nil
            exportingSkill = true
        } catch {
            skillExportError = "Could not prepare the AI builder skill: " + error.localizedDescription
        }
    }

    private func shareSkill(_ url: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ForgeSkill-" + UUID().uuidString, isDirectory: true)
        do {
            let bytes = try skillBytes(from: url)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent(ForgeSkillExportDocument.filename)
            try bytes.write(to: destination, options: .atomic)
            skillExportError = nil
            // UIKit receives a real file in a writable export location, not the bundle URL.
            SharePresenter.present(items: [destination]) { _, _ in
                try? FileManager.default.removeItem(at: directory)
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            skillExportError = "Could not share the AI builder skill: " + error.localizedDescription
        }
    }

    private func importMusic(_ selected: URL) {
        do {
            let accessed = selected.startAccessingSecurityScopedResource()
            defer { if accessed { selected.stopAccessingSecurityScopedResource() } }
            let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("GenerationMusic", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let ext = selected.pathExtension.isEmpty ? "m4a" : selected.pathExtension
            let destination = root.appendingPathComponent(UUID().uuidString + "." + ext)
            try FileManager.default.copyItem(at: selected, to: destination)
            localMusicURL = destination.absoluteString
            musicURL = localMusicURL
            musicFileError = nil
            generationMusic.prefetch()
        } catch {
            musicFileError = "Could not import audio file: " + error.localizedDescription
        }
    }

    var body: some View {
        Form {
            Section {
                Picker("API Format", selection: $compatibility) {
                    ForEach(AIProviderConfiguration.Compatibility.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                TextField("API Base URL", text: $apiURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("API Key (optional for local servers)", text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Coding model name", text: $coderModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                if !apiKey.isEmpty {
                    Button("Clear API Key", role: .destructive) {
                        apiKey = ""
                        AISettingsStore.apiKey = ""
                    }
                }
            } header: {
                Text("Provider")
            } footer: {
                Text("Shared provider for normal generation; specialist AIs can use separate endpoints, models, and Keychain keys below.")
            }

            Section {
                TextField("Same as coding model", text: $verifierModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("App Tester Model")
            } footer: {
                Text("The AI that diagnoses failed app checks, plans repairs and reviews edits. A strong reasoning model catches more bugs; a fast one finishes sooner. Used in QUICK! runs too. Leave blank to use the coding model.")
            }

            Section("AI in saved apps") {
                Toggle("Allow saved apps to request AI", isOn: $aiBridgeEnabled)
                Text("Off by default. Each saved app needs AI permission. Apple Intelligence runs on compatible devices without a provider key. Cloud requests can consume API credits.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Generation") {
                Toggle("Compact output (experimental)", isOn: $compactOutputEnabled)
                Text("Builds apps from a shared component library so they generate faster. Experimental.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Compact generation is not yet active; standard generation remains in use.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Use a subscription AI to create apps") {
                Text("Give this skill file to a subscription AI assistant so it can create standalone HTMLApp apps without configuring an API key in HTMLApp. The assistant returns an HTML file that you import into your library.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let skillURL = Bundle.main.url(forResource: "HTMLApp-AI-App-Builder-SKILL", withExtension: "md") {
                    Button { saveSkill(skillURL) } label: {
                        Label("Save AI Builder Skill to Files", systemImage: "square.and.arrow.down")
                    }
                    Button { shareSkill(skillURL) } label: {
                        Label("Share AI Builder Skill", systemImage: "square.and.arrow.up")
                    }
                    if let skillExportError {
                        Text(skillExportError).font(.caption).foregroundStyle(.red)
                    }
                } else {
                    Text("The AI builder skill is not included in this installation.")
                        .foregroundStyle(.secondary)
                }
                Text("The skill documents available native capabilities and warns that an HTML file alone cannot provide a remote API or backend. External AI subscriptions are not linked to HTMLApp automatically.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Visual taste memory") {
                Toggle("Learn my visual preferences", isOn: $forgeTasteEnabled)
                Text("Optional. HTMLApp keeps a small local summary of selected design tokens and recurring visual edit requests. It does not store whole prompts, app source or names. The summary is included in future cloud AI instructions while enabled.")
                    .font(.caption).foregroundStyle(.secondary)
                if !ForgeTasteMemory.summary.isEmpty {
                    Text(ForgeTasteMemory.summary).font(.caption.monospaced()).textSelection(.enabled)
                    Button("Clear learned preferences", role: .destructive) {
                        ForgeTasteMemory.clear()
                        showTasteCleared = true
                    }
                }
            }
            Section("Offline Forge (Experimental)") {
                Picker("Default offline effort", selection: $offlineForgeEffort) {
                    ForEach(HTMLAppOfflineEffort.allCases) { effort in
                        Text(effort.title).tag(effort.rawValue)
                    }
                }
                CompatLabeledContent("Apple Intelligence") {
                    Text(HTMLAppOfflineForge.availabilityMessage == nil ? "Ready on this device" : "Unavailable")
                        .foregroundStyle(HTMLAppOfflineForge.availabilityMessage == nil ? Color.green : Color.secondary)
                }
                Text(HTMLAppOfflineForge.availabilityMessage ?? "Offline generation is available. You will be asked to confirm before it runs.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("On-device generation needs iOS 26+, an eligible Apple Intelligence device, and a ready language model. Offline generation is generally slower and less capable and may use more battery. Cloud generation remains preferred while connected.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Look & Feel") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("What kinds of designs do you like?")
                        .font(.subheadline.weight(.medium))
                    CompatMultilineTextField("e.g. Detailed, classic and warm — or very simple", text: $appearancePreference, lines: 2...4)
                        .textInputAutocapitalization(.sentences)
                    Text("Optional. The AI chooses the actual theme, colors, animations and icon for each new app.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                Button(showAdvancedGeneration ? "Hide advanced options" : "Show advanced options") {
                    showAdvancedGeneration.toggle()
                }
            }
            if showAdvancedGeneration {
            Section("AI Work Cost Estimate") {
                HStack {
                    Text("Output price / million tokens")
                    Spacer()
                    Text("$" + String(format: "%.2f", estimatedOutputUSDPerMillion))
                        .monospacedDigit()
                }
                Slider(value: $estimatedOutputUSDPerMillion,
                       in: 0...100, step: 0.25)
                Text("Optional estimate only. Set your provider's output price; 0 hides cost estimates. The stage timeline estimates text tokens from source bytes and does NOT measure provider input, reasoning or actual billed tokens.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                TextField("QUICK! model name", text: $quickModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("Quick mode", selection: $quickModePolicy) {
                    Text("Manual").tag("manual")
                    Text("Automatic").tag("automatic")
                }
                Toggle("Low reasoning on supported OpenAI models", isOn: $quickLowReasoning)
                Text("Optional: use a smaller, faster model on your main provider for planning, coding, research, icons, previews and verification during a QUICK! run. Low reasoning is sent only to supported direct OpenAI models, never generic compatible proxies. Normal specialist settings are unchanged.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("QUICK! Generation")
            }

            Section {
                Toggle("Play music while generating", isOn: $musicEnabled)
                Picker("Music source", selection: $musicSourceMode) {
                    Text("Choose File").tag("file")
                    Text("Download URL").tag("url")
                }
                .pickerStyle(.segmented)
                .onAppear {
                    if remoteMusicURL.isEmpty && localMusicURL.isEmpty && !musicURL.isEmpty {
                        if musicURL.hasPrefix("file:") {
                            localMusicURL = musicURL
                            musicSourceMode = "file"
                        } else {
                            remoteMusicURL = musicURL
                            musicSourceMode = "url"
                        }
                    }
                }
                .onChange(of: musicSourceMode) { newMode in
                    musicURL = newMode == "url" ? remoteMusicURL : localMusicURL
                    generationMusic.prefetch()
                }
                if musicSourceMode == "url" {
                    TextField("Direct audio URL (https://…)", text: $remoteMusicURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: remoteMusicURL) { value in
                            musicURL = value
                            generationMusic.prefetch()
                        }
                } else {
                    Button {
                        choosingMusicFile = true
                    } label: {
                        Label(localMusicURL.isEmpty ? "Choose Audio File" : "Change Audio File", systemImage: "folder")
                    }
                    .fileImporter(isPresented: $choosingMusicFile,
                                  allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
                        do {
                            let files = try result.get()
                            if files.count == 1, let file = files.first { importMusic(file) }
                            else if !files.isEmpty {
                                musicImportChoices = files
                                choosingImportedTrack = true
                            }
                        } catch { musicFileError = "Could not select audio: " + error.localizedDescription }
                    }
                    .sheet(isPresented: $choosingImportedTrack, onDismiss: { musicImportChoices = [] }) {
                        ImportFileChoiceView(title: "Choose Active Track", files: musicImportChoices) { file in
                            importMusic(file)
                            choosingImportedTrack = false
                        } cancel: { choosingImportedTrack = false }
                    }
                    if !localMusicURL.isEmpty {
                        Text(URL(string: localMusicURL)?.lastPathComponent ?? "Selected audio")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let musicFileError {
                    Text(musicFileError).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Text("Volume")
                    Slider(value: $musicVolume, in: 0...1)
                        .onChange(of: musicVolume) { _ in generationMusic.applyVolume() }
                }
                Button(generationMusic.isPreview ? "Stop preview" : "Play preview") {
                    generationMusic.togglePreview()
                }
                .disabled((!generationMusic.isPreview && GenerationMusicSettings.validatedURL(musicURL) == nil) ||
                          generationMusic.isGenerationActive)
                Text(generationMusic.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Generation Music")
            } footer: {
                Text("Choose an audio file from Files or enter a direct HTTPS audio URL to download and cache it. Playback loops during generation and edits.")
            }

            }
            Section("AI & Personal Data") {
                NavigationLink {
                    AIPrivacySettingsView()
                } label: {
                    Label("AI Generation Privacy", systemImage: "hand.raised.shield")
                }
            }

            Section("AI Specialists") {
                DisclosureGroup("Advanced per-role overrides", isExpanded: $showAdvancedRoles) {
                NavigationLink { AIRoleProviderSettingsView(role: .planner) } label: {
                    specialistLabel("Thinking", symbol: "brain", role: .planner)
                }
                NavigationLink { AIRoleProviderSettingsView(role: .research) } label: {
                    specialistLabel("Research", symbol: "globe", role: .research)
                }
                NavigationLink { AIRoleProviderSettingsView(role: .coder) } label: {
                    specialistLabel("Programming", symbol: "chevron.left.forwardslash.chevron.right", role: .coder)
                }
                NavigationLink { AIRoleProviderSettingsView(role: .ui) } label: {
                    specialistLabel("UI Redesigning", symbol: "paintpalette", role: .ui)
                }
                NavigationLink { AIRoleProviderSettingsView(role: .icon) } label: {
                    specialistLabel("Icon Artist", symbol: "app.badge", role: .icon)
                }
                NavigationLink { AIRoleProviderSettingsView(role: .verifier) } label: {
                    specialistLabel("App Tester", symbol: "checkmark.shield", role: .verifier)
                }
                }
            }
            if developerMode {
            Section {
                Stepper(value: $requestDelay, in: 0...60, step: 0.1) {
                    HStack {
                        Text("Minimum request spacing")
                        Spacer()
                        Text("\(requestDelay, specifier: "%.1f") s")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Keep this low for fast agent loops. Increase it only when your API provider rate-limits consecutive planning, research, coding, icon, or QA requests.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Performance")
            }
            } // Developer Mode

            Section {
                Button {
                    save()
                } label: {
                    Label(saved ? "Saved" : "Save AI Configuration", systemImage: saved ? "checkmark.circle.fill" : "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    apiURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    coderModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .fileExporter(isPresented: $exportingSkill,
                      document: skillExportDocument,
                      contentType: ForgeSkillExportDocument.markdownType,
                      defaultFilename: ForgeSkillExportDocument.filename) { result in
            if case .failure(let error) = result {
                skillExportError = "Could not save the AI builder skill: " + error.localizedDescription
            }
        }
        .htmlAppFirstUseToasts()
        .onAppear { HTMLAppFirstUseTips.show("aiSettings") }
        .navigationTitle("AI & Creation")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            generationMusic.stopPreview()
            if !apiURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !coderModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                save(showConfirmation: false)
            }
        }
    }

    private func specialistLabel(_ name: String, symbol: String, role: AIModelRole) -> some View {
        HStack {
            Label(name, systemImage: symbol)
            Spacer()
            if AISettingsStore.usesSpecialistProvider(for: role) {
                Circle().fill(Color.green)
                    .frame(width: 7, height: 7)
                    .accessibilityLabel("Specialist enabled")
            }
        }
    }

    @ViewBuilder
    private func modelField(_ title: String, text: Binding<String>, icon: String, help: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
            TextField("Model name", text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Text(help)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 5)
    }

    private func save(showConfirmation: Bool = true) {
        AISettingsStore.compatibility = compatibility
        AISettingsStore.apiURL = apiURL.trimmingCharacters(in: .whitespacesAndNewlines)
        AISettingsStore.apiKey = apiKey
        AISettingsStore.model = coderModel
        AISettingsStore.quickModel = quickModel
        AISettingsStore.plannerModel = plannerModel
        AISettingsStore.researchModel = researchModel
        AISettingsStore.uiModel = uiModel
        AISettingsStore.iconModel = iconModel
        AISettingsStore.verifierModel = verifierModel
        AISettingsStore.requestDelaySeconds = requestDelay
        AISettingsStore.appearancePreference = appearancePreference
        if musicEnabled && GenerationMusicSettings.validatedURL(musicURL) != nil &&
           !generationMusic.isGenerationActive && !generationMusic.isPreview {
            // Prepare the real audible track before the user locks the screen.
            generationMusic.prefetch()
        }

        guard showConfirmation else { return }
        saved = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            saved = false
        }
    }
}

