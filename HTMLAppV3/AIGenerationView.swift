import UserNotifications
import SwiftUI
import UIKit

struct AIGenerationView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var dictation = ForgeDictation()
    @StateObject private var forgeConnectivity = HTMLAppForgeConnectivity()
    @State private var showingOfflineConsent = false
    @State private var offlineActionIsEdit = false
    @State private var offlineUnavailableMessage: String?
    @State private var dictationPrefix = ""
    @State private var nextRequestFromVoice = false
    @State private var dictationForEdit = false
    @State private var generationTask: Task<Void, Never>?
    @State private var generationPreparationID: UUID?

    private var startingGeneration: Bool { generationPreparationID != nil }
    @State private var polishTask: Task<UIOverhaulResult, Error>?
    @State private var skipUIPolish = false
    @State private var forgeActivityJobID: String?
    @State private var forgeActivityStartTask: Task<Void, Never>?
    @StateObject private var session = AIGenerationSession()
    @StateObject private var browserResearch = AgenticBrowserResearch()
    @StateObject private var milestones = ForgeBuildMilestones()
    @StateObject private var workTracker = ForgeWorkTracker()
    @AppStorage("htmlapp.forge.activeConversationID") private var draftWorkID = "draft-\(UUID().uuidString)"
    @State private var microphoneTranslation: CGSize = .zero
    @State private var microphoneArmed = false
    @State private var microphoneCapturing = false
    @State private var promptDictationActive = false
    @State private var promptMicHeld = false
    @State private var promptDictationAwaitingResult = false
    @State private var generateAfterVoiceTranscription = false
    @State private var widgetTapRecordingFinished = false
    @State private var importedDraftLoaded = false
    @State private var microphoneRecordingTask: Task<Void, Never>?
    @State private var microphoneEditNotice: String?
    @State private var pendingFloatingVoiceFeedback: Bool?
    @State private var pendingInlineVoiceEdit = false
    @ObservedObject private var debugTrace = AIDebugTraceStore.shared
    @AppStorage("developerMode") private var developerMode = false
    @AppStorage("forgeTestMode") private var forgeTestMode = ForgeTestMode.fast.rawValue
    @AppStorage("ai.libraryVoiceStylePreviews") private var libraryVoiceStylePreviews = false
    @State private var libraryPromptRequested = false
    @State private var transcriptReview: String?
    @AppStorage("ai.stylePickerEnabled") private var stylePickerEnabled = true
    @AppStorage("ai.quickMode.policy") private var quickModePolicy = "automatic"
    @State private var quickMode = false
    @State private var showHurryUp = false
    @State private var hurriedThisRun = false
    @State private var autoQuickReason: String?
    @State private var showingUIReviewChoice = false
    @State private var uiReviewSeconds = 5
    @State private var uiReviewAccepted = false
    @State private var exploringStyles = false
    @State private var styleMusicRun: UUID?
    @State private var preparedStylePrompt: String?
    @State private var preparedStyleTask: Task<(String, AIPlanningResult?), Never>?
    @State private var styleOptions: [ForgeStyleConcept] = []
    @State private var styleRegenerationRound = 0
    @State private var runtimeErrors: [String] = []
    @State private var showingRuntimeErrors = false
    @State private var selectedStyleIndex = 0
    @State private var styleFailure: String?
    @State private var styleFeedback = ""
    @State private var purposeGuess = ""
    @State private var purposeEdited = false
    @State private var showingStyleFeedback = false
    @State private var styleFeedbackNotice: String?
    @State private var selectedStyle: ForgeStyleConcept?
    @State private var prompt = ""
    @State private var changePrompt = ""
    @State private var unsavedEditHistory: [String] = []
    @State private var rewriteApprovalPending = false
    @State private var rewriteApproved = false
    @State private var showingChange = false
    @State private var saving = false
    @State private var runtimeRepairAttempts = 0
    @AppStorage("htmlapp.runtime.creationID") private var runtimeCreationID = UUID().uuidString
    @State private var showCancelConfirmation = false
    @State private var uiPolishNotice: String?
    @State private var didLoadExisting = false
    @State private var showDebug = false
    @State private var showDetails = false
    @State private var showRunHistory = false
    @State private var recoverableDraft: ForgeDraftCheckpoint?
    @State private var showDraftRecovery = false
    @State private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @State private var lastFailedChange: String?
    @State private var handledShortcutNonce = 0
    @State private var activeShortcutPrompt = ""
    @State private var pendingChoiceQuestion = false
    @StateObject private var attachments = ForgeAttachmentSelection()
    @State private var activeAttachmentJob: UUID?
    @State private var lastQuestionInteraction = Date()
    @FocusState private var questionFieldFocused: Bool
    @State private var questionResolved = false
    @State private var questionForEdit = false
    @State private var questionedEdit = ""
    // Forge as one assistant: route each request to build, edit or answer.
    @State private var chatLaunch: ForgeChatLaunch?
    /// The Forge chat that asked for this build or edit; it gets an app card on save.
    @State private var chatLinkID: UUID?
    @State private var routedRequest: String?
    @State private var routingIntent = false
    @State private var generationRequestLogged = false
    @State private var lastStyleRequest = ""
    @State private var venueCandidates: [HTMLAppPlaceLookup.Place] = []
    @State private var confirmedVenue: HTMLAppPlaceLookup.Place?
    @State private var choosingVenue = false
    @State private var appliedRequests: [String] = []
    @State private var appliedSummaries: [String] = []
    @State private var showingRequestContext = false
    @State private var includeHistory = true
    @State private var includeCheckpoints = true
    @State private var includePrivacyContext = true
    @State private var comparingBefore = false
    @State private var measuredRequest = ""
    @State private var measuredRequestGroup = UUID()

    private func requestGroup(for kind: String, text: String) -> UUID {
        let key = kind + "\n" + text
        if measuredRequest != key {
            measuredRequest = key
            measuredRequestGroup = UUID()
        }
        return measuredRequestGroup
    }
    @StateObject private var screenContext = ForgeScreenContext()

    private func appMemory(_ request: String) -> String {
        guard includeHistory || includeCheckpoints else { return "" }
        let history = (includeCheckpoints ? existingApp.map { store.editHistory(for: $0) } : nil) ?? []
        let active = Set(history.last?.activeRevisionsAfter ?? [])
        let revisions = history.map { record in
            let status = active.contains(record.id) ? "Applied in current revision" :
                (record.requests == nil ? "Historical checkpoint" : "Outside current revision")
            return status + " — " + record.note
        }
        return ForgeConversationLog.context(conversationID, request: request, revisions: revisions, includeLog: includeHistory)
    }
    private var conversationID: String { existingApp?.id ?? draftWorkID }
    private var draftVenueID: String { "forge-draft-" + conversationID }
    @State private var choiceResponse = ""
    @State private var questionTimer: Task<Void, Never>?
    @State private var questionAlreadyAsked = false
    @State private var customQuestionAnswer = ""
    @State private var questionTitle = "Which direction should Forge prioritize?"
    @State private var questionChoices = ["More visual detail", "Simple and fast"]
    @State private var suggestedAnswer = "Simple and fast"

    private let starterPrompts = [
        "A simple homework planner that works offline",
        "A clean habit tracker with reminders",
        "Flashcards for studying any subject",
        "A useful daily checklist with a widget"
    ]

    let existingApp: SavedHTMLApp?
    let demoMode: Bool
    @State private var showPracticeEditNotice = false
    @State private var practiceStep = 0

    let shortcutGenerationNonce: Int
    let shortcutSource: String
    let importedDraft: RemoteHTMLImportDraft?
    private var isWidgetVoiceEntry: Bool { shortcutSource == "widgetMic" && existingApp == nil }

    private let initialEdit: String
    /// Voice edits started from a running app save as soon as they pass
    /// checks. Only "Edit with AI" keeps the unsaved preview for review.
    private let autoSaveEdits: Bool
    private let liveScreenContext: ForgeScreenContext?
    @State private var includeScreenImage = false

    /// The app the person was in when they asked for a new app; Forge reads
    /// its code without asking.
    private let contextAppID: String?

    init(existingApp: SavedHTMLApp? = nil, initialPrompt: String = "",
         shortcutGenerationNonce: Int = 0, shortcutSource: String = "siri",
         importedDraft: RemoteHTMLImportDraft? = nil, demoMode: Bool = false, initialEdit: String = "", initialAttachments: [ForgeAttachment] = [], liveScreenContext: ForgeScreenContext? = nil, autoSaveEdits: Bool = false,
         contextAppID: String? = nil) {
        self.contextAppID = existingApp == nil ? contextAppID : nil
        self.initialEdit = initialEdit
        self.autoSaveEdits = autoSaveEdits && existingApp != nil && !demoMode
        self.liveScreenContext = liveScreenContext
        let attachmentSelection = ForgeAttachmentSelection()
        attachmentSelection.items = initialAttachments
        _attachments = StateObject(wrappedValue: attachmentSelection)
        self.existingApp = existingApp
        self.shortcutGenerationNonce = shortcutGenerationNonce
        self.shortcutSource = shortcutSource
        self.importedDraft = importedDraft
        self.demoMode = demoMode
        _prompt = State(initialValue: demoMode ? "Make a simple calculator" : initialPrompt)
    }

    var body: some View {
        dictationPage
        .overlay {
            if routingIntent {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Understanding your request…").font(.subheadline.weight(.medium))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .htmlGlassCapsule()
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(HTMLAppMotion.snappy, value: routingIntent)
        .sheet(item: $chatLaunch) { launch in
            CompatNavigationStack {
                ForgeChatView(launch: launch, store: store, onAction: { action in
                    chatLaunch = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { handleChatAction(action) }
                }, onOpenApp: { app in
                    chatLaunch = nil
                    generationTask?.cancel()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { dismiss() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { store.launch(app) }
                })
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { chatLaunch = nil } }
                }
            }
        }
        .onChange(of: session.refinedBrief) { brief in
            if !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                milestones.add(.plan, "App plan ready", bytes: brief.utf8.count, key: "prompt-plan")
            }
        }
        .onChange(of: browserResearch.completedPages) { pages in
            for page in pages {
                milestones.add(.website, "Read \(page.host)", bytes: page.bytes, key: "web-\(page.id)")
                workTracker.transition(.research)
                workTracker.updateVolume(page.bytes)
            }
        }
        .onChange(of: browserResearch.status) { status in
            workTracker.observe(phase: session.phase, isBrowsing: browserResearch.isBrowsing,
                                browserStatus: status, streamSection: session.streamedSection)
        }
        .onChange(of: session.streamedSection) { part in
            workTracker.observe(phase: session.phase, isBrowsing: browserResearch.isBrowsing,
                                browserStatus: browserResearch.status, streamSection: part)
        }
        .onChange(of: session.sectionByteCounts) { parts in
            for (key, bytes) in parts {
                let stage: ForgeWorkSlice.Stage = key == "script" ? .script : (key == "body" ? .body : .css)
                workTracker.updateVolume(bytes, stage: stage)
            }
        }
        .onChange(of: session.qaRepairResponseBytes) { bytes in
            workTracker.updateVolume(bytes, stage: .repair)
        }
        .onChange(of: session.iconScript) { script in
            workTracker.updateVolume(script.utf8.count, stage: .icon)
        }
        .onChange(of: session.streamedByteCount) { bytes in
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                HTMLAppForgeContinuedProcessing.update(phase: session.phase, streamedBytes: bytes)
            }
            #endif
        }
        .onChange(of: session.streamedHTML) { html in
            milestones.inspectHTML(html)
        }
        .onChange(of: session.errorMessage) { message in
            if let message, AIDebugTraceStore.shared.isActive {
                AIDebugTraceStore.shared.append("ERROR DETAILS",
                    "Phase: \(session.phase)\nFailure: \(message)\nHTML: \(session.streamedHTML.utf8.count) bytes")
            }
        }
        .onChange(of: session.verificationReport) { report in
            if !report.isEmpty && AIDebugTraceStore.shared.isActive {
                AIDebugTraceStore.shared.append("APP QA REPORT", report)
            }
        }
        .onChange(of: session.wantsUIPolish) { needed in
            if AIDebugTraceStore.shared.isActive {
                AIDebugTraceStore.shared.append("UI SPECIALIST DECISION", needed ? "Requested" : "Skipped")
            }
        }
        .onChange(of: session.phase) { phase in
            if phase.localizedCaseInsensitiveContains("overhaul") || phase.localizedCaseInsensitiveContains("polish") { HTMLAppFirstUseTips.show("polish") }
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                HTMLAppForgeContinuedProcessing.update(phase: phase, streamedBytes: session.streamedByteCount)
            }
            #endif
            if let job = forgeActivityJobID {
                if #available(iOS 16.2, *) {
                    Task { await HTMLAppForgeActivityService.update(job: job, phase: phase) }
                }
            }
            workTracker.observe(phase: phase, isBrowsing: browserResearch.isBrowsing,
                                browserStatus: browserResearch.status, streamSection: session.streamedSection)
            if debugTrace.isActive { AIDebugTraceStore.shared.append("PHASE", phase) }
            if scenePhase == .background, session.isWorking,
               !GenerationMusic.shared.isPlaying, !BackgroundKeepAlive.shared.isRunning {
                handoffForgeToBackgroundURLSession()
            }
            if phase == "Generating live preview" {
                milestones.add(.api, "Capabilities checked", bytes: browserResearch.lastReport.utf8.count, key: "api-phase")
            }
            if phase.contains("icon") && (phase.contains("Checking") || phase.contains("Designing")) {
                milestones.add(.icon, "App icon designed", bytes: session.iconScript.utf8.count, key: "icon")
            }
            if phase == "Ready to review" {
                workTracker.markUsable(repairPassed: session.verificationReport.hasPrefix("Detected:") ? true : nil)
                milestones.add(.test, "App checks completed", bytes: session.verificationReport.utf8.count, key: "checks")
            }
        }
    }

    private var navigationPage: some View {
        CompatNavigationStack { reviewAndRecoveryPresentation }
        .forgeAttachments(attachments, dictation: dictation, onCancel: { clearRequestAttachments() }) { words, items in
            attachments.items = items
            changePrompt = words
            showingChange = true
            applyAIChange()
        }
        .task {
            store.ensureLibraryLoaded()
            if chatLinkID == nil, !demoMode { chatLinkID = ForgeChatStore.shared.claimPendingLink() }
            if existingApp == nil { UserDefaults.standard.set(draftWorkID, forKey: "htmlapp.forge.activeConversationID") }
            if attachments.items.isEmpty, ForgeBackgroundUpload.shared.isActive || ForgeDraftCheckpointStore.load()?.phase == "Background result received" {
                attachments.items = ForgeAttachment.restore(conversationID)
            }
            workTracker.select(appKey: existingApp?.id ?? draftWorkID)
            if let importedDraft, !importedDraftLoaded {
                importedDraftLoaded = true
                let now = Date()
                let source = SavedHTMLApp(
                    id: "unsaved-import-\(UUID().uuidString)", name: importedDraft.name,
                    summary: "Imported from \(importedDraft.sourceURL.host ?? "the web")",
                    html: importedDraft.html, favicon: nil, createdAt: now,
                    updatedAt: now, lastOpenedAt: nil, isFavorite: false,
                    folderName: nil, folderID: nil, websiteSourceURL: nil,
                    websiteFingerprint: nil
                )
                session.load(existing: source)
                showingChange = true
                prompt = "Improve the imported HTML app while preserving its working features."
            }
            if let existingApp, !didLoadExisting {
                didLoadExisting = true
                session.load(existing: existingApp)
                selectedStyle = ForgeStyleReferenceStore.load(for: existingApp.id)
                if !initialEdit.isEmpty {
                    changePrompt = initialEdit
                    showingChange = true
                    applyAIChange()
                    return
                }
            }
            if !demoMode && recoverableDraft == nil,
               let draft = ForgeDraftCheckpointStore.load(),
               draft.existingAppID == existingApp?.id,
               Self.isRecoverable(draft) {
                recoverableDraft = draft
                if shortcutGenerationNonce == 0 { showDraftRecovery = true }
            }
            if shortcutSource == "libraryMic" {
                acceptShortcutRequest(shortcutGenerationNonce, incoming: prompt)
                return
            }
            acceptShortcutRequest(shortcutGenerationNonce, incoming: UserDefaults.standard.string(forKey: "htmlapp.shortcut.activeIdea") ?? prompt)
            restoreCompletedBackgroundDraft()
        }
        .onChange(of: shortcutGenerationNonce) { nonce in
            // Library sends a new nonce even if this screen is already open.
            // Receive the new prompt and start again only after canceling
            // the previous generation, without auto-saving anything.
            acceptShortcutRequest(nonce, incoming: UserDefaults.standard.string(forKey: "htmlapp.shortcut.activeIdea") ?? activeShortcutPrompt)
        }
        .interactiveDismissDisabled(true)
        .onReceive(NotificationCenter.default.publisher(for: ForgeBackgroundUpload.finishedNotification)) { _ in
            restoreCompletedBackgroundDraft()
            if let draft = ForgeDraftCheckpointStore.load(), draft.phase == "Background request failed" {
                session.phase = "Background request failed"
                uiPolishNotice = "The background request could not finish. Your previous draft was kept."
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("HTMLAppForgeBackgroundExpired"))) { _ in
            guard !demoMode else { return }
            session.persistCheckpoint()
            generationTask?.cancel()
        }
        .onDisappear {
            showingUIReviewChoice = false
            if !session.isWorking {
                preparedStyleTask?.cancel()
                preparedStyleTask = nil
                preparedStylePrompt = nil
            }
            if demoMode { generationTask?.cancel() }
            microphoneRecordingTask?.cancel(); dictation.cancel()
            // Do not cancel the generation merely because the view disappears.
            // Keep a checkpoint and allow the finite iOS background grace period.
            if !demoMode && session.isWorking { session.persistCheckpoint() }
        }
        .onChange(of: scenePhase) { value in
            if value != .active {
                // Dismissing the choice is not an explicit decline.
                showingUIReviewChoice = false
            }
            if value == .active && shortcutSource != "libraryMic" {
                restoreCompletedBackgroundDraft()
            }
            if value != .active {
                if pendingChoiceQuestion {
                    choiceResponse = customQuestionAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? suggestedAnswer : customQuestionAnswer
                    pendingChoiceQuestion = false
                    resolveCreationQuestion(answer: choiceResponse)
                }
                microphoneRecordingTask?.cancel()
                microphoneCapturing = false
                microphoneArmed = false
                microphoneTranslation = .zero
                if isWidgetVoiceEntry {
                    generateAfterVoiceTranscription = false
                    promptMicHeld = false
                    dictation.cancel()
                } else {
                    dictation.stop()
                }
                persistDraftForBackground()
                if value == .background {
                    // Audible, user-selected music may keep a foreground-style
                    // Forge task executing after lock. Preserve the existing
                    // generation pipeline rather than paying for a second request.
                    // Use background URLSession when music isn't playing.
                    if !BackgroundKeepAlive.shared.isRunning && !GenerationMusic.shared.isPlaying && !GenerationMusic.shared.isGenerationActive {
                        handoffForgeToBackgroundURLSession()
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: GenerationMusic.playbackPausedNotification)) { _ in
            // If playback is paused by the user or the audio route changes,
            // switch to the supported file-backed background request while
            // the iOS background task still has time to submit it.
            if scenePhase == .background { handoffForgeToBackgroundURLSession() }
        }
    }

    private var dictationPage: some View {
        navigationPage
        .onChange(of: prompt) { _ in
            if !session.isWorking && !exploringStyles {
                if quickModePolicy == "automatic" { autoQuickReason = nil }
                purposeGuess = ""
                purposeEdited = false
            }
        }
        .onChange(of: dictation.transcribingOffline) { processing in
            guard !processing else { return }
            let words = dictation.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if words.isEmpty { finishWhisperPrompt(words, send: false) }
            else { transcriptReview = words }
        }
        .alert("Pause music before using the microphone", isPresented: $dictation.blockedByOtherAudio) {
            Button("OK", role: .cancel) { dictation.dismissAudioWarning() }
        }
        .forgeTranscriptReview($transcriptReview) { words, send in
            finishWhisperPrompt(words, send: send)
        }
        .onChange(of: dictation.recording) { recording in
            if isWidgetVoiceEntry && !recording && !dictation.requestingPermission {
                promptMicHeld = false
                promptDictationActive = false
                widgetTapRecordingFinished = true
            }
        }
        .onChange(of: dictation.transcript) { value in
            // Drag-edit dictation is committed only on release; never overwrite a
            // typed request, and never clear the creation prompt on cancellation.
            guard !microphoneCapturing else { return }
            let merged = dictationPrefix + (dictationPrefix.isEmpty || value.isEmpty ? "" : "\n") + value
            if dictationForEdit { changePrompt = merged }
            else if promptDictationAwaitingResult && (!promptMicHeld || isWidgetVoiceEntry) {
                prompt = merged
                if !value.isEmpty && !promptMicHeld { promptDictationAwaitingResult = false }
            }
        }
    }

    private var forgeContent: some View {
        Group {
            if ForgeBackgroundUpload.shared.isActive {
                backgroundForgePendingView
            } else if existingApp == nil && !session.isWorking && (exploringStyles || !styleOptions.isEmpty || styleFailure != nil) {
                styleSelectionView
            } else if session.streamedHTML.isEmpty && !session.isWorking && !browserResearch.isBrowsing {
                if shortcutSource == "libraryMic" && !libraryPromptRequested {
                    VStack(spacing: 16) {
                        if let error = session.errorMessage { Text(error) }
                        else { ProgressView("Starting your app…") }
                        Button("Edit prompt") { libraryPromptRequested = true }
                    }
                    .padding()
                } else { promptView }
            } else {
                studioView
            }
        }
    }

    private var primaryPresentation: some View {
        forgeContent
        .confirmationDialog("Save a destination for this app?", isPresented: $choosingVenue, titleVisibility: .visible) {
            venueChoices
        } message: {
            Text("Pick the place you mean. Its name and coordinates stay on this device.")
        }
        .htmlAppFirstUseToasts()
        .sheet(isPresented: $showingUIReviewChoice) {
            VStack(spacing: 20) {
                Image(systemName: "eye").font(.largeTitle).foregroundStyle(.blue)
                Text("Look over the UI one more time?").font(.title2.bold())
                Text("Forge can refine spacing, readability and layout while preserving your app's features and chosen style.")
                    .foregroundStyle(.secondary)
                Button("Yes, review the UI") {
                    uiReviewAccepted = true
                    showingUIReviewChoice = false
                }.buttonStyle(.borderedProminent)
                Button("No — continue", role: .cancel) {
                    uiReviewAccepted = false
                    showingUIReviewChoice = false
                }.buttonStyle(.bordered)
                Text("Yes is selected automatically after \(uiReviewSeconds) seconds.").font(.footnote)
            }
            .padding(24)
            .compatPresentationDetents([.medium])
        }
        .navigationTitle(importedDraft != nil ? "Edit imported HTML" : existingApp == nil ? "Generate" : "Edit with AI")
        .alert("Full app rewrite required?", isPresented: $rewriteApprovalPending) {
            Button("Rewrite Entire App", role: .destructive) {
                rewriteApproved = true
                applyAIChange()
            }
            Button("Cancel", role: .cancel) {
                rewriteApproved = false
            }
        } message: {
            Text("You asked for a full rewrite. This will replace the current draft. You can undo it afterward.")
        }
        .alert(practiceStep >= 5 ? "Practice complete!" : "Practice edit", isPresented: $showPracticeEditNotice) {
            Button("Continue Practicing", role: .cancel) {}
        } message: {
            Text("You practiced Forge without sending an AI request or saving anything to your Library.")
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Conditional toolbar *items* need iOS 16; conditional item
            // *content* works on iOS 15.
            ToolbarItem(placement: .confirmationAction) {
                if !attachments.files.isEmpty {
                    Menu {
                        ForEach(attachments.files) { item in
                            Button("Remove \(item.name)", role: .destructive) { attachments.items.removeAll { $0.id == item.id } }
                        }
                    } label: { Label("\(attachments.files.count)", systemImage: "paperclip") }
                    .disabled(session.isWorking || browserResearch.isBrowsing)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showingRequestContext = true } label: { Label("Request Context", systemImage: "list.bullet.rectangle") }
                    .disabled(session.isWorking || browserResearch.isBrowsing)
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    if demoMode { generationTask?.cancel(); dismiss(); return }
                    if ForgeBackgroundUpload.shared.isActive || startingGeneration || exploringStyles || !styleOptions.isEmpty || styleFailure != nil || session.isWorking || browserResearch.isBrowsing || !session.streamedHTML.isEmpty {
                        showCancelConfirmation = true
                    } else {
                        AIDebugTraceStore.shared.finish(outcome: "Canceled before starting")
                        microphoneRecordingTask?.cancel()
                        dictation.cancel()
                        dismiss()
                    }
                }
                .disabled(saving)
            }
            ToolbarItem(placement: .confirmationAction) {
                if !unsavedEditHistory.isEmpty {
                    Button {
                        guard !session.isWorking, !saving,
                              let previous = unsavedEditHistory.popLast() else { return }
                        session.acceptExternalHTML(previous)
                        if !appliedRequests.isEmpty { appliedRequests.removeLast() }
                        if !appliedSummaries.isEmpty { appliedSummaries.removeLast() }
                        session.checkpointRequests = appliedRequests
                        session.checkpointSummaries = appliedSummaries
                        session.persistCheckpoint()
                        comparingBefore = false
                        ForgeConversationLog.append(conversationID, kind: "revert", text: "User reverted 1 unsaved AI edit.")
                        uiPolishNotice = "Restored an earlier unsaved edit."
                    } label: { Label("Undo Edit", systemImage: "arrow.uturn.backward") }
                    .disabled(session.isWorking || saving)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if developerMode && (debugTrace.isActive || !debugTrace.history.isEmpty) {
                    Button { showDebug = true } label: { Image(systemName: "ladybug") }
                        .accessibilityLabel("View AI debug trace")
                }
            }
        }
    }

    private var choicePresentation: some View {
        primaryPresentation
        .sheet(isPresented: $showingOfflineConsent) {
            HTMLAppOfflineForgeConsentView(isEdit: offlineActionIsEdit) { effort in
                runOfflineForge(edit: offlineActionIsEdit, effort: effort)
            }
        }
        .alert("Offline Forge unavailable", isPresented: Binding(
            get: { offlineUnavailableMessage != nil },
            set: { if !$0 { offlineUnavailableMessage = nil } }
        )) {
            Button("OK", role: .cancel) { offlineUnavailableMessage = nil }
        } message: {
            Text(offlineUnavailableMessage ?? "This device cannot use offline Apple Intelligence.")
        }
        .sheet(isPresented: $pendingChoiceQuestion, onDismiss: {
            if !questionAlreadyAsked { return }
            resolveCreationQuestion(answer: choiceResponse.isEmpty ? "Choose the most practical option" : choiceResponse)
        }) {
            CompatNavigationStack {
                VStack(alignment: .leading, spacing: 16) {
                    Text("One quick question").font(.title2.bold())
                    Text(questionTitle)
                        .font(.headline)
                    Text("Forge chooses a practical default after five seconds without interaction. Locking the device continues with that default.")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(questionChoices, id: \.self) { option in
                        Button {
                            choiceResponse = option
                            pendingChoiceQuestion = false
                        } label: {
                            HStack { Text(option); Spacer(); Image(systemName: "chevron.right") }
                                .padding()
                        }
                        .buttonStyle(.bordered)
                    }
                    CompatMultilineTextField("Or describe your preference", text: $customQuestionAnswer, lines: 2...4)
                        .textFieldStyle(.roundedBorder)
                        .focused($questionFieldFocused)
                        .onChange(of: customQuestionAnswer) { _ in lastQuestionInteraction = Date() }
                        .onChange(of: questionFieldFocused) { _ in lastQuestionInteraction = Date() }
                        .onTapGesture { lastQuestionInteraction = Date() }
                        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in lastQuestionInteraction = Date() })
                    Button("Use my answer") {
                        choiceResponse = customQuestionAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
                        pendingChoiceQuestion = false
                    }.buttonStyle(.borderedProminent)
                        .disabled(customQuestionAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Spacer()
                }
                .padding()
                .navigationTitle("Forge Question")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Let Forge choose") {
                            choiceResponse = suggestedAnswer
                            pendingChoiceQuestion = false
                        }
                    }
                }
            }
            .compatPresentationDetents([.medium, .large])
        }
    }

    private var reviewAndRecoveryPresentation: some View {
        choicePresentation
        .sheet(isPresented: $showDebug) {
            AIDebugTraceView()
        }
        .confirmationDialog(
            existingApp == nil ? "Discard this AI generation?" : "Discard AI edits?",
            isPresented: $showCancelConfirmation,
            titleVisibility: .visible
        ) {
            Button("Discard and Close", role: .destructive) {
                generationPreparationID = nil
                questionAlreadyAsked = false
                pendingChoiceQuestion = false
                questionTimer?.cancel()
                generationTask?.cancel()
                ForgeBackgroundUpload.shared.cancel()
                preparedStyleTask?.cancel()
                preparedStyleTask = nil
                preparedStylePrompt = nil
                endForgeActivity()
                dictation.stop()
                AIDebugTraceStore.shared.finish(outcome: "Discarded")
                ForgeConversationLog.append(conversationID, kind: "discard", text: "User discarded the current unsaved AI work.")
                clearRequestAttachments()
                workTracker.finish(outcome: "Discarded")
                session.clearCheckpoint()
                ForgeVenueSeed.remove(draftVenueID)
                if existingApp == nil { draftWorkID = "draft-\(UUID().uuidString)" }
                styleOptions = []
                styleFailure = nil
                exploringStyles = false
                dismiss()
            }
            Button("Keep Working", role: .cancel) {}
        } message: {
            Text(existingApp == nil ? "The style previews and current AI work will be lost if you close without saving." : "Your saved HTMLApp will not be changed unless you choose Save Changes.")
        }
        .alert("Forge couldn’t finish that step", isPresented: Binding(
            get: { session.errorMessage != nil },
            set: { if !$0 { session.errorMessage = nil } }
        )) {
            Button(retryButtonTitle) {
                session.errorMessage = nil
                retryLastFailure()
            }
            if session.canContinueAfterFailedChecks {
                Button("Continue Anyway", action: session.continueAfterFailedChecks)
            }
            Button("Dismiss", role: .cancel) { session.errorMessage = nil }
        } message: {
            let failure = session.errorMessage ?? ""
            Text(session.canContinueAfterFailedChecks
                 ? failure + "\n\nTwo retries failed. You can continue and save, but some features may still fail."
                 : failure)
        }
        .confirmationDialog("Resume Forge draft?", isPresented: $showDraftRecovery, titleVisibility: .visible) {
            Button("Continue Generation") { continueRecoveredDraft() }
            Button("Discard Draft", role: .destructive) {
                preparedStyleTask?.cancel()
                preparedStyleTask = nil
                preparedStylePrompt = nil
                ForgeDraftCheckpointStore.clear()
                ForgeVenueSeed.remove(draftVenueID)
                if existingApp == nil { draftWorkID = "draft-\(UUID().uuidString)" }
                recoverableDraft = nil
                generationTask?.cancel()
                dismiss()
            }
            Button("Not Now", role: .cancel) {}
        } message: {
            if let draft = recoverableDraft {
                Text("Interrupted during \(draft.phase). Generation had run for \(Self.durationText(draft.savedAt.timeIntervalSince(draft.startedAt ?? draft.savedAt))). Continue reuses the saved source when available. An unfinished document may need another coding request.")
            }
        }
        .sheet(isPresented: $showingRequestContext) { requestContextSheet }
        .sheet(isPresented: $showRunHistory) {
            CompatNavigationStack {
                ScrollView {
                    VStack(spacing: 16) {
                        ForgeWorkRing(runs: workTracker.recentRuns,
                                      active: session.isWorking || browserResearch.isBrowsing)
                        ForgeRunBreakdown(runs: workTracker.recentRuns)
                    }
                    .padding(18)
                }
                .navigationTitle("AI Work History")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showRunHistory = false }
                    }
                }
            }
        }
        .sheet(item: $session.accessPrompt) { prompt in
            ForgeAppAccessSheet(prompt: prompt) { grants in
                session.resolveAccess(grants)
            }
        }
        .sheet(isPresented: $showDetails) {
            ForgeDetailsView(
                plan: session.refinedBrief,
                research: browserResearch.lastReport,
                qa: session.verificationReport,
                debug: developerMode ? debugTrace.text : ""
            )
        }
    }

    @ViewBuilder private var venueChoices: some View {
        ForEach(venueCandidates.indices, id: \.self) { index in
            let place = venueCandidates[index]
            let distance = Int(place.distanceMeters)
            Button("Use \(place.name) · \(distance) m") { selectVenue(place) }
        }
        Button("Choose in the app", role: .cancel) {
            confirmedVenue = nil
            ForgeVenueSeed.remove(draftVenueID)
        }
    }

    private func selectVenue(_ place: HTMLAppPlaceLookup.Place) {
        confirmedVenue = place
        do {
            try ForgeVenueSeed.save(place, appID: draftVenueID)
        } catch {
            uiPolishNotice = "The destination will be kept for this session. Save the app before closing Forge."
        }
    }

    @ViewBuilder private var screenEditingTools: some View {
        HStack {
            Button(screenContext.picking ? "Cancel Selection" : "Select Element") { screenContext.toggleSelection() }
            if !unsavedEditHistory.isEmpty {
                Button(comparingBefore ? "Show After" : "Show Before") {
                    screenContext.clear()
                    comparingBefore.toggle()
                }
            }
            Button("Report Screen") {
                Task {
                    let report = await screenContext.report()
                    changePrompt = "Investigate this screen: " + (report.isEmpty ? "Screen details unavailable." : report) +
                        (runtimeErrors.isEmpty ? "" : "\nPreview errors: " + runtimeErrors.prefix(5).joined(separator: "\n"))
                    showingChange = true
                }
            }
        }.font(.caption).buttonStyle(.bordered)
        if screenContext.picking { Text("Tap the part of the app you want to edit.").font(.caption) }
        if !screenContext.selection.isEmpty {
            Label(screenContext.selection, systemImage: "scope").font(.caption).lineLimit(1)
        }
    }

    private var requestContextSheet: some View {
        CompatNavigationStack {
            Form {
                Section("Model context") {
                    Toggle("App request history", isOn: $includeHistory)
                    Toggle("Revision summaries", isOn: $includeCheckpoints)
                    Toggle("Allowed device context", isOn: $includePrivacyContext)
                    Text("Device tools still follow AI Generation Privacy. The destination you confirm stays on your device.")
                        .font(.footnote).foregroundStyle(.secondary)
                    let memory = appMemory(changePrompt.isEmpty ? prompt : changePrompt)
                    if !memory.isEmpty { DisclosureGroup("Preview history sent to Forge") { Text(memory).textSelection(.enabled) } }
                }
                Section("Files and skills") {
                    ForEach(attachments.items) { item in
                        HStack {
                            Text(item.name)
                            Spacer()
                            Button("Remove", role: .destructive) { attachments.items.removeAll { $0.id == item.id } }
                                .buttonStyle(.borderless)
                        }
                    }
                    if attachments.items.isEmpty { Text("No files or skills selected").foregroundStyle(.secondary) }
                }
                if !screenContext.selection.isEmpty {
                    Section("Selected element") {
                        Text(screenContext.selection)
                        Button("Remove selection", role: .destructive) { screenContext.clear() }
                    }
                }
            }
            .navigationTitle("Request Context")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingRequestContext = false } } }
        }
    }

    private var currentProgressNote: String {
        if browserResearch.isBrowsing { return browserResearch.progressNote }
        if session.isWorking { return session.progressNote }
        if let uiPolishNotice { return uiPolishNotice }
        if session.continuedAfterFailedChecks { return "Some features may fail. You can save this draft as-is." }
        if session.draftHasBlockingQA { return "Changes are needed before you can save this draft." }
        if !session.verificationReport.isEmpty { return "Ready to try. Runtime QA ran in an isolated preview; final behavior still needs an on-device try." }
        return session.progressNote
    }

    private var canRetryChecks: Bool {
        guard !session.continuedAfterFailedChecks,
              !session.streamedHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if session.draftHasBlockingQA || session.phase == "Verification stopped" { return true }
        guard session.phase != "Edit stopped", let failed = session.failedPhase else { return false }
        return failed.contains("icon") || failed.contains("app checks") || failed == "Repairing confirmed app error" ||
            failed.contains("Reviewing") || failed.contains("Rechecking")
    }

    private var studioDraftTitle: String {
        if session.continuedAfterFailedChecks { return "Draft has unresolved checks" }
        return canRetryChecks ? "Draft needs verification" : "Your app is ready"
    }

    private var retryButtonTitle: String {
        if lastFailedChange != nil && session.phase == "Edit stopped" { return "Retry Edit" }
        return canRetryChecks ? "Retry Checks" : "Retry"
    }

    private func retryChecks() {
        guard canRetryChecks, !startingGeneration, !session.isWorking, !saving else { return }
        generationTask?.cancel()
        generationTask = Task { await session.verifyCurrent(retryingChecks: true) }
    }

    private var promptView: some View {
        Form {
            Section {
                if demoMode {
                    Label("PRACTICE 1 OF 5 · Edit the sample idea below, then tap Make My App. No AI calls or Library changes will occur.", systemImage: "hand.tap.fill")
                        .font(.subheadline)
                        .foregroundStyle(.blue)
                }
                if existingApp == nil && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(starterPrompts, id: \.self) { starter in
                                Button(starter) {
                                    prompt = starter
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                TextEditor(text: $prompt)
                    .disabled(startingGeneration)
                    .frame(height: 150)
                    .font(.body)
                HStack(spacing: 14) {
                    if isWidgetVoiceEntry && !widgetTapRecordingFinished {
                        Button {
                            if promptMicHeld || dictation.recording || dictation.requestingPermission {
                                stopPromptRecording()
                                widgetTapRecordingFinished = true
                            } else {
                                startPromptRecording()
                            }
                        } label: {
                            Image(systemName: promptMicHeld ? "stop.fill" : "mic.fill")
                                .font(.system(size: 34, weight: .semibold))
                                .frame(width: 86, height: 86)
                                .scaleEffect(promptMicHeld ? 1.25 : 1)
                                .foregroundStyle(dictation.recording ? Color.white : Color.primary)
                                .background(dictation.recording ? Color.red : Color(.systemGray4),
                                            in: RoundedRectangle(cornerRadius: 24))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(promptMicHeld ? "Tap to stop recording" : "Tap to start recording")
                    } else {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 34, weight: .semibold))
                            .frame(width: 86, height: 86)
                                .scaleEffect(promptMicHeld ? 1.25 : 1)
                            .foregroundStyle(dictation.recording ? Color.white : Color.primary)
                            .background(dictation.recording ? Color.red : Color(.systemGray4),
                                        in: RoundedRectangle(cornerRadius: 24))
                            .contentShape(RoundedRectangle(cornerRadius: 24))
                            .highPriorityGesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { _ in
                                        if !promptMicHeld { startPromptRecording() }
                                    }
                                    .onEnded { _ in stopPromptRecording() }
                            )
                            .accessibilityAction {
                                if dictation.recording || promptMicHeld { stopPromptRecording() }
                                else { startPromptRecording() }
                            }
                            .accessibilityLabel("Hold to dictate app idea")
                            .accessibilityHint("Hold down the microphone while you speak, then release.")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(isWidgetVoiceEntry && !widgetTapRecordingFinished && promptMicHeld ? "Listening…" : (dictation.recording ? "Listening…" : "Hold to talk"))
                            .font(.headline)
                        Text(isWidgetVoiceEntry && !widgetTapRecordingFinished
                             ? (promptMicHeld ? "Tap to stop recording." : "Tap the microphone to record your idea.")
                             : (dictation.recording ? "Release to stop recording." :
                                "Keep the gray mic pressed while you describe your app."))
                            .font(.subheadline).foregroundStyle(.secondary)
                        Text(dictation.status)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.tail)
                    }
                    .frame(maxWidth: .infinity, minHeight: 86, maxHeight: 86, alignment: .leading)
                    .clipped()
                }
                .frame(height: 100)
                .padding(.vertical, 7)
            } header: {
                Text("Step 1 · Describe your app")
            } footer: {
                Text(isWidgetVoiceEntry
                     ? (widgetTapRecordingFinished
                        ? "To add more words, hold the microphone while speaking and release to transcribe."
                        : "Recording starts automatically. Tap the microphone to stop, or use Generate or Cancel.")
                     : "Tell Forge what your app should do. You can type or hold the gray microphone to speak.")
            }

            if !demoMode {
                Section { ForgeAdditionalContext(selection: attachments) }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("App testing", selection: $forgeTestMode) {
                        ForEach(ForgeTestMode.allCases) { mode in
                            Text(mode.label).tag(mode.rawValue)
                        }
                    }
                    Text("Fast runs short smoke tests. Balanced allows longer checks and also looks for missing core features. Both automatically attempt a repair when a check finds a blocking problem. Skip bypasses runtime checks.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if existingApp == nil && demoMode {
                    Text("Practice mode: the actual Forge progress and editing screens are shown with a prebuilt calculator. No AI, mockup, or save request will occur.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if existingApp == nil {
                    if quickModePolicy == "manual" {
                    Toggle(isOn: $quickMode) {
                        Label("QUICK!", systemImage: "bolt.fill")
                            .font(.headline)
                    }
                    .disabled(AISettingsStore.quickModel.isEmpty)
                    }
                    Text("After generation, you can request one more UI review. No is selected automatically after five seconds.")
                        .font(.caption).foregroundStyle(.secondary)
                    if ForgeStylePicking.isEnabled {
                        Toggle("Let me choose how it looks first", isOn: $stylePickerEnabled)
                            .font(.subheadline)
                        Text(stylePickerEnabled
                             ? "Start Generating makes three mockups first. Choose one to build the full app."
                             : "Forge will start building right away.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Button {
                    submitPromptGeneration()
                } label: {
                    ForgeGenerationButtonLabel(
                        title: existingApp == nil && !demoMode ? "Start Generating" : "Make My App",
                        isLoading: startingGeneration || generateAfterVoiceTranscription,
                        loadingTitle: generateAfterVoiceTranscription ? "Finishing transcription…" : "Starting…"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(startingGeneration || pendingChoiceQuestion || generateAfterVoiceTranscription ||
                          (prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                           !(isWidgetVoiceEntry && (promptMicHeld || dictation.transcribingOffline))) ||
                          (!demoMode && !AISettingsStore.configuration.isConfigured))
            }

            if !AISettingsStore.configuration.isConfigured && !demoMode {
                Section {
                    Label("Connect your AI in Settings to start making apps.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }

            if AISettingsStore.isUIOverhaulEnabled && !demoMode {
                Section {
                    Label("The configured UI specialist reviews completed apps and edits by default. Choose No to skip.", systemImage: "paintbrush")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .compatScrollDisabled(promptMicHeld && (!isWidgetVoiceEntry || widgetTapRecordingFinished))
    }


    private func finishWhisperPrompt(_ text: String, send: Bool) {
        if generateAfterVoiceTranscription {
            if text.isEmpty && dictation.canRetryTranscription { return }
            generateAfterVoiceTranscription = false
            let words = text
            if !words.isEmpty {
                prompt = dictationPrefix + (dictationPrefix.isEmpty ? "" : "\n") + words
                nextRequestFromVoice = true
            }
            if !words.isEmpty { submitPromptGeneration() }
            return
        }
        let words = text
        if pendingInlineVoiceEdit {
            if !words.isEmpty {
                changePrompt = dictationPrefix +
                    (dictationPrefix.isEmpty ? "" : "\n") + words
                pendingInlineVoiceEdit = false
                if send { applyAIChange() }
                return
            } else if !dictation.canRetryTranscription {
                pendingInlineVoiceEdit = false
            }
        }
        if !send && !words.isEmpty && pendingFloatingVoiceFeedback == nil
            && existingApp == nil && session.streamedHTML.isEmpty {
            prompt = dictationPrefix + (dictationPrefix.isEmpty ? "" : "\n") + words
            nextRequestFromVoice = true
        }
        guard let forFeedback = pendingFloatingVoiceFeedback else {
            if send && !words.isEmpty && !session.isWorking && !exploringStyles {
                if existingApp != nil || !session.streamedHTML.isEmpty {
                    changePrompt = words
                    applyAIChange()
                } else {
                    prompt = dictationPrefix + (dictationPrefix.isEmpty ? "" : "\n") + words
                    nextRequestFromVoice = true
                    submitPromptGeneration()
                }
            }
            return
        }
        guard !words.isEmpty else {
            microphoneEditNotice = dictation.canRetryTranscription
                ? "Your speech was saved. Retry transcription without recording again."
                : "No audio was available for transcription."
            if !dictation.canRetryTranscription {
                pendingFloatingVoiceFeedback = nil
            }
            if forFeedback { showingStyleFeedback = true } else { showingChange = true }
            return
        }
        pendingFloatingVoiceFeedback = nil
        if forFeedback {
            styleFeedback = words
            styleFeedbackNotice = "Regenerating all looks from spoken feedback."
            exploreStyleOptions()
        } else {
            changePrompt = words
            showingChange = true
            applyAIChange()
        }
    }

    private func startPromptRecording() {
        guard !dictation.recording && !dictation.requestingPermission && !dictation.transcribingOffline else { return }
        promptMicHeld = true
        promptDictationAwaitingResult = false
        dictationForEdit = false
        promptDictationActive = true
        promptDictationAwaitingResult = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dictationPrefix = prompt
        microphoneRecordingTask?.cancel()
        microphoneRecordingTask = Task { await dictation.start(tapToStop: isWidgetVoiceEntry && !widgetTapRecordingFinished) }
    }

    private func stopPromptRecording() {
        guard !dictation.finishingAppleSpeech else { return }
        promptMicHeld = false
        microphoneRecordingTask?.cancel()
        microphoneRecordingTask = nil
        let finishingLiveSpeech = dictation.appleSpeechActive
        if finishingLiveSpeech { promptDictationAwaitingResult = false }
        dictation.release {
            if !dictation.transcript.isEmpty {
                prompt = dictationPrefix + (dictationPrefix.isEmpty ? "" : "\n") + dictation.transcript
                nextRequestFromVoice = true
            }
            promptDictationActive = false
            if finishingLiveSpeech && generateAfterVoiceTranscription {
                generateAfterVoiceTranscription = false
                submitPromptGeneration()
            }
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Returns true if a fully offline action was handled or offered. Never
    /// changes providers or submits source to a cloud service without consent.
    private func requestOfflineForgeIfNeeded(edit: Bool) -> Bool {
        guard !demoMode, forgeConnectivity.hasChecked, forgeConnectivity.isOffline else { return false }
        if let unavailable = HTMLAppOfflineForge.availabilityMessage {
            offlineUnavailableMessage = unavailable
        } else {
            offlineActionIsEdit = edit
            showingOfflineConsent = true
        }
        return true
    }

    private func runOfflineForge(edit: Bool, effort: HTMLAppOfflineEffort) {
        guard !attachments.items.contains(where: { $0.jpeg != nil }) else {
            offlineUnavailableMessage = "Image attachments require an online vision-capable AI model. Your images and request are kept."
            return
        }
        let text = (edit ? changePrompt : prompt).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !session.isWorking else { return }
        let originalHTML = session.streamedHTML
        if !edit {
            styleOptions = []
            styleFailure = nil
            session.beginDraft(prompt: text)
        }
        session.errorMessage = nil
        session.isWorking = true
        session.phase = edit ? "Editing with on-device Apple Intelligence" : "Generating with on-device Apple Intelligence"
        generationTask?.cancel()
        let attachmentJob = UUID()
        activeAttachmentJob = attachmentJob
        generationTask = Task { @MainActor in
            ForgeConversationLog.append(conversationID, kind: "user", text: text)
            defer {
                session.isWorking = false
                if activeAttachmentJob == attachmentJob && (Task.isCancelled || (session.errorMessage == nil && !session.streamedHTML.isEmpty)) { clearRequestAttachments() }
                ForgeConversationLog.append(conversationID, kind: "assistant", text: session.errorMessage ?? "Offline HTML/CSS/JavaScript generation ended: \(session.phase)")
            }
            do {
                let offlineContext = unsavedEditHistory.isEmpty ? (liveScreenContext ?? screenContext) : screenContext
                let screenReport = edit ? await offlineContext.report() : ""
                let screenEvidence = screenReport.isEmpty ? "" : "\nCurrent rendered screen (layout evidence):\n" + screenReport
                let result = try await HTMLAppOfflineForge.generate(
                    request: text + ForgeAttachment.textContext(attachments.items) + appMemory(text) + screenEvidence, existingHTML: edit ? ForgeEditIconContext(originalHTML).html : nil, effort: effort
                ) { phase in session.phase = phase }
                try Task.checkCancellation()
                // Only publish an edited app after the entire document passes
                // local validation. Never replace the original on failure.
                if edit {
                    unsavedEditHistory.append(originalHTML)
                    appliedRequests.append(text)
                    session.lastEditSummary = "Offline Apple Intelligence edit"
                    appliedSummaries.append(session.lastEditSummary)
                    session.checkpointRequests = appliedRequests
                    session.checkpointSummaries = appliedSummaries
                    changePrompt = ""
                    showingChange = true
                }
                session.acceptExternalHTML(edit ? ForgeEditIconContext(originalHTML).restoringIcons(in: result) : result)
                session.phase = "Ready to review — offline"
                session.persistCheckpoint()
                session.errorMessage = nil
            } catch is CancellationError {
                session.phase = "Offline generation cancelled"
                session.errorMessage = nil
            } catch {
                session.phase = "Offline generation failed"
                session.errorMessage = error.localizedDescription
            }
        }
    }

    private func submitPromptGeneration() {
        guard !startingGeneration, !pendingChoiceQuestion, !dictation.testingMic else { return }
        if !isWidgetVoiceEntry && dictation.finishingAppleSpeech { return }
        if isWidgetVoiceEntry && (promptMicHeld || dictation.recording || dictation.requestingPermission) {
            stopPromptRecording()
        }
        if transcriptReview != nil && !isWidgetVoiceEntry { return }
        if isWidgetVoiceEntry && (dictation.finishingAppleSpeech || dictation.transcribingOffline || transcriptReview != nil) {
            generateAfterVoiceTranscription = true
            return
        }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if requestOfflineForgeIfNeeded(edit: false) { return }
        if routeRequestIfNeeded(prompt) { return }
        let showStyles = ForgeStylePicking.isEnabled &&
            (shortcutSource == "libraryMic" ? libraryVoiceStylePreviews : stylePickerEnabled)
        if showStyles && existingApp == nil && !demoMode {
            exploreStyleOptions()
        } else {
            selectedStyle = nil
            generateApp()
        }
    }

    private var backgroundForgePendingView: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "icloud.and.arrow.up")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tint)
            Text("Generating in background")
                .font(.title2.bold())
            Text("Your AI provider is finishing a background request. HTMLApp will save the result as a draft for review. You can lock your screen or return later.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            ProgressView()
            Text("On return, Forge will check the completed HTML before saving.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .padding(24)
    }

    private var styleSelectionView: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Button {
                            generationTask?.cancel()
                            preparedStyleTask?.cancel()
                            preparedStyleTask = nil
                            preparedStylePrompt = nil
                            exploringStyles = false
                            styleOptions = []
                            styleFailure = nil
                            libraryPromptRequested = true
                        } label: {
                            Label("Back", systemImage: "chevron.left")
                        }
                        .buttonStyle(.bordered)
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Choose your app's look").font(.subheadline.weight(.semibold))
                            Text("Quick sketches, not finished apps")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .background(.bar)
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Who will use this app?", systemImage: "person.text.rectangle")
                            .font(.caption.weight(.medium))
                        TextField("Purpose — AI will suggest one, or edit it yourself", text: $purposeGuess)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: purposeGuess) { _ in purposeEdited = true }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)

                    if !styleOptions.isEmpty {
                        HStack(alignment: .top, spacing: 4) {
                            ForgeStyleSketchView(
                                html: styleOptions[min(selectedStyleIndex, styleOptions.count - 1)].previewHTML
                            )
                            .id(styleOptions[min(selectedStyleIndex, styleOptions.count - 1)].id)
                            .frame(maxWidth: .infinity)
                            .frame(height: min(max(235, geometry.size.height * 0.52), 610))
                            .clipShape(RoundedRectangle(cornerRadius: 26))
                            .overlay(
                                RoundedRectangle(cornerRadius: 26)
                                    .strokeBorder(.primary.opacity(0.18), lineWidth: 3)
                            )
                            .background(Color(.systemBackground),
                                        in: RoundedRectangle(cornerRadius: 26))
                            .blur(radius: exploringStyles ? 18 : 0)
                            .overlay {
                                if exploringStyles {
                                    VStack(spacing: 10) {
                                        ProgressView()
                                        Text("\(styleOptions.count) of 3 sketches prepared")
                                            .font(.headline)
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(.ultraThinMaterial)
                                }
                            }
                            .allowsHitTesting(!exploringStyles)
                            .padding(.leading, 12)

                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(spacing: 8) {
                                    ForEach(0..<max(3, (styleOptions.map(\.id).max() ?? -1) + 1), id: \.self) { slot in
                                        let available = styleOptions.firstIndex(where: { $0.id == slot })
                                        Button {
                                            if let available { selectedStyleIndex = available }
                                        } label: {
                                            HStack(spacing: 5) {
                                                Text("\(slot + 1)")
                                                if available == nil {
                                                    Image(systemName: "hourglass").font(.caption2)
                                                } else if available == selectedStyleIndex {
                                                    Image(systemName: "checkmark.circle.fill")
                                                }
                                            }
                                            .font(.subheadline.weight(.semibold))
                                            .frame(width: 49, height: 46)
                                            .foregroundStyle(available == nil ? .secondary : .primary)
                                            .background(
                                                available == selectedStyleIndex
                                                    ? Color.accentColor.opacity(0.24)
                                                    : Color(.secondarySystemBackground),
                                                in: Capsule()
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(startingGeneration || available == nil || exploringStyles)
                                        .accessibilityLabel("View mockup \(slot + 1)")
                                    }
                                    Button {
                                        generateAdditionalStyles()
                                    } label: {
                                        Group {
                                            if exploringStyles { ProgressView().controlSize(.small) }
                                            else { Image(systemName: "plus.circle.fill") }
                                        }
                                        .accessibilityLabel(exploringStyles ? "Generating more styles" : "More styles")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(height: 46)
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(startingGeneration || exploringStyles || styleOptions.isEmpty)
                                }
                            }
                            .frame(width: 62, height: min(max(235, geometry.size.height * 0.52), 610))
                        }
                    } else if exploringStyles {
                        Spacer()
                        ProgressView("Preparing first sketch…")
                        Spacer()
                    } else if let failure = styleFailure {
                        Spacer()
                        VStack(spacing: 16) {
                            Image(systemName: "paintpalette")
                            Text("Style previews aren't available").font(.headline)
                            Text(failure).font(.subheadline).foregroundStyle(.secondary)
                            Button("Try previews again") { exploreStyleOptions() }
                            Button(action: skipStyleSelection) {
                                ForgeGenerationButtonLabel(title: "Build app directly", isLoading: startingGeneration)
                            }
                            .disabled(startingGeneration)
                        }
                        Spacer()
                    }
                }

                if !exploringStyles && styleFailure == nil && !styleOptions.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Pick a look")
                                .font(.caption2.weight(.bold))
                                .tracking(1.1)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("Try the preview above")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            Button {
                                exploreStyleOptions()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .frame(width: 30, height: 32)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Generate new style choices")
                            .disabled(startingGeneration)
                            Button {
                                selectedStyle = styleOptions[selectedStyleIndex]
                                generateApp()
                            } label: {
                                ForgeGenerationButtonLabel(title: "Use this look", systemImage: "checkmark.circle.fill", isLoading: startingGeneration)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(startingGeneration)
                        }
                        if let styleFeedbackNotice {
                            Text(styleFeedbackNotice)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: min(500, geometry.size.width - 24))
                    .htmlGlassCard(cornerRadius: 22)
                    .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                    .padding(.bottom, 12)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .coordinateSpace(name: "forgeEditSurface")
            .overlay { ForgeAttachmentTargets(active: microphoneArmed, microphoneTranslation: microphoneTranslation) }
            .overlay(alignment: .bottom) {
                if dictation.canRetryTranscription {
                    Button {
                        dictation.retryTranscription()
                    } label: {
                        Label("Retry using saved audio", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.bottom, 80)
                } else if dictation.transcribingOffline {
                    Label(dictation.status, systemImage: "waveform")
                        .font(.headline)
                        .padding(12)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 80)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if microphoneCapturing && dictation.appleSpeechActive {
                    liveDictationCaptions
                } else if microphoneCapturing && dictation.requestingPermission {
                    floatingMicrophoneRetryStatus
                }
            }
            .overlay(alignment: .topLeading) {
                if !exploringStyles && !styleOptions.isEmpty {
                    voiceEditBubble(in: geometry.size, forStyleFeedback: true)
                }
            }
            .alert("Feedback for all three looks", isPresented: $showingStyleFeedback) {
                TextField("What should be different?", text: $styleFeedback)
                Button("Regenerate All Looks") {
                    styleRegenerationRound += 1
                    exploreStyleOptions()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Describe what you want changed. Forge will generate three fresh mockups using the same feedback.")
            }
        }
    }

    private func startStyleAudio() -> UUID {
        let run = UUID()
        styleMusicRun = run
        HTMLAppForgeBackgroundNotice.prepare()
        GenerationMusic.shared.start()
        return run
    }

    private func finishStyleAudio(_ run: UUID, ready: Bool) {
        guard styleMusicRun == run else { return }
        styleMusicRun = nil
        GenerationMusic.shared.stop()
        if ready { HTMLAppForgeBackgroundNotice.completed(edit: false, styles: true) }
    }

    private func generateAdditionalStyles() {
        guard !startingGeneration, !exploringStyles else { return }
        let idea = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !idea.isEmpty else { return }
        let firstIndex = (styleOptions.map(\.id).max() ?? -1) + 1
        let appearance = colorScheme == .dark ? "dark" : "light"
        let quick = quickMode && !AISettingsStore.quickModel.isEmpty
        exploringStyles = true
        let audioRun = startStyleAudio()
        generationTask = Task {
            var previewsReady = false
            defer { finishStyleAudio(audioRun, ready: previewsReady && !Task.isCancelled) }
            await withTaskGroup(of: ForgeStyleConcept?.self) { group in
                for index in firstIndex..<(firstIndex + 3) {
                    group.addTask {
                        try? await ForgeRunOptions.$quick.withValue(quick) {
                            try await ForgeStylePreviewService.generateSingle(
                                for: idea,
                                feedback: "Invent a completely fresh, original visual direction. Avoid standard style presets and repeat looks.",
                                index: index,
                                appearance: appearance,
                                regeneration: styleRegenerationRound + 1)
                        }
                    }
                }
                for await concept in group {
                    guard !Task.isCancelled else { group.cancelAll(); break }
                    if let concept {
                        styleOptions.append(concept)
                        styleOptions.sort { $0.id < $1.id }
                    }
                }
            }
            guard !Task.isCancelled else { return }
            exploringStyles = false
            previewsReady = styleOptions.contains { $0.id >= firstIndex }
        }
    }

    private func exploreStyleOptions() {
        guard !startingGeneration else { return }
        HTMLAppFirstUseTips.show("firstAI")
        let idea = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedAppearance = colorScheme == .dark ? "dark" : "light"
        guard !idea.isEmpty else { return }
        generationTask?.cancel()
        preparedStyleTask?.cancel()
        preparedStyleTask = nil
        preparedStylePrompt = nil
        selectedStyle = nil
        selectedStyleIndex = 0
        styleOptions = []
        styleFailure = nil
        styleFeedbackNotice = nil
        exploringStyles = true
        if idea != lastStyleRequest {
            lastStyleRequest = idea
            ForgeConversationLog.append(conversationID, kind: "user", text: idea + attachments.items.map { "\nAttachment: \($0.name)" }.joined())
            generationRequestLogged = true
        }
        let feedback = styleFeedback
        if !feedback.isEmpty { ForgeConversationLog.append(conversationID, kind: "style", text: feedback) }
        let regenerationRound = styleRegenerationRound
        let audioRun = startStyleAudio()
        generationTask = Task {
            var previewsReady = false
            defer { finishStyleAudio(audioRun, ready: previewsReady && !Task.isCancelled) }
            if quickModePolicy == "automatic" && !AISettingsStore.quickModel.isEmpty {
                let choice = await ForgeQuickClassifier.decide(for: idea)
                guard !Task.isCancelled else { return }
                quickMode = choice.fast
                autoQuickReason = choice.reason
            }
            let quick = quickMode && !AISettingsStore.quickModel.isEmpty
            if !quick && !AIHTMLAgent.canSkipPreflight(for: idea) {
                preparedStylePrompt = idea
                preparedStyleTask = Task {
                    async let planning = AIHTMLAgent.planPrompt(
                        idea, config: AISettingsStore.configuration(for: .planner))
                    let report = AIHTMLAgent.needsWebResearch(for: idea)
                        ? await browserResearch.research(for: idea) : ""
                    let plan = try? await planning
                    return (report, plan)
                }
                if let preparedStyleTask {
                    Task {
                        let (_, result) = await preparedStyleTask.value
                        guard !purposeEdited,
                              prompt.trimmingCharacters(in: .whitespacesAndNewlines) == idea,
                              !Task.isCancelled else { return }
                        purposeGuess = result?.purpose ?? ""
                    }
                }
            }
            var failures: [String] = []
            await withTaskGroup(of: (Int, ForgeStyleConcept?, String?).self) { group in
                for index in 0..<3 {
                    group.addTask {
                        do {
                            let concept = try await ForgeRunOptions.$quick.withValue(quick) {
                                try await ForgeStylePreviewService.generateSingle(
                                    for: idea, feedback: feedback, index: index,
                                    appearance: requestedAppearance, regeneration: regenerationRound)
                            }
                            return (index, concept, nil)
                        } catch {
                            return (index, nil, error.localizedDescription)
                        }
                    }
                }
                for await (index, concept, error) in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    if let concept {
                        styleOptions.append(concept)
                        styleOptions.sort { $0.id < $1.id }
                        selectedStyleIndex = min(selectedStyleIndex, styleOptions.count - 1)
                    } else {
                        failures.append("Look \(index + 1): \(error ?? "No complete HTML returned")")
                    }
                }
            }
            guard !Task.isCancelled else { return }
            exploringStyles = false
            previewsReady = !styleOptions.isEmpty
            if styleOptions.isEmpty {
                styleFailure = failures.joined(separator: "\n")
            } else {
                HTMLAppFirstUseTips.show("mockups")
                if !failures.isEmpty {
                    styleFeedbackNotice = failures.joined(separator: "\n") +
                        "\nRetry to generate missing AI looks."
                }
            }
        }
    }

    private func skipStyleSelection() {
        guard !startingGeneration else { return }
        generationTask?.cancel()
        preparedStyleTask?.cancel()
        preparedStyleTask = nil
        preparedStylePrompt = nil
        exploringStyles = false
        selectedStyleIndex = 0
        selectedStyle = nil
        generateApp()
    }

    /// The optional step that can be skipped right now, for the progress screen.
    private var currentSkippableStep: String? {
        if browserResearch.isBrowsing { return "Web research" }
        if let stage = session.skippableStage { return stage }
        if session.phase == "Polishing the interface" { return "UI redesign" }
        return nil
    }

    private func skipCurrentOptionalStep() {
        if browserResearch.isBrowsing {
            browserResearch.skip()
        } else if session.skippableStage != nil {
            session.skipCurrentStage()
        } else if session.phase == "Polishing the interface" {
            skipUIPolish = true
            polishTask?.cancel()
        }
    }

    private var studioView: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                if !session.isWorking && !browserResearch.isBrowsing {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(studioDraftTitle)
                            .font(.headline)
                        Text(browserResearch.isBrowsing ? browserResearch.status : session.phase)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    if showHurryUp && !hurriedThisRun && !quickMode &&
                       !AISettingsStore.quickModel.isEmpty &&
                       (session.isWorking || browserResearch.isBrowsing) {
                        Button("Hurry Up!") {
                            UserDefaults.standard.set(true, forKey: "forge.hurryUpCurrentRun")
                            hurriedThisRun = true
                            quickMode = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    if session.isWorking || browserResearch.isBrowsing {
                        Button { stopKeepingDraft() } label: {
                            Label("Stop", systemImage: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if let stage = session.skippableStage {
                        Button("Skip") { session.skipCurrentStage() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("Skip \(stage)")
                    } else if session.phase == "Polishing the interface" {
                        Button("Skip") {
                            skipUIPolish = true
                            polishTask?.cancel()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Skip UI Overhaul")
                    }
                    Button { showRunHistory = true } label: {
                        Image(systemName: "chart.pie")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("AI task timings and text output history")
                    Button { showDetails = true } label: {
                        Image(systemName: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Forge details")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(.bar)
                }

                if demoMode && !session.isWorking {
                    practiceGuide
                }

                let showingProgress = session.isWorking || browserResearch.isBrowsing
                ZStack {
                    if !showingProgress || (showingChange && !session.streamedHTML.isEmpty) {
                        HTMLWebView(
                            html: comparingBefore ? (unsavedEditHistory.last ?? session.streamedHTML)
                                : (session.streamedHTML.isEmpty ? loadingHTML : session.streamedHTML),
                            appID: "PREVIEW",
                            isolatedPreview: true,
                            screenContext: screenContext,
                            onJavaScriptError: { error in
                                if !runtimeErrors.contains(error) && runtimeErrors.count < 30 { runtimeErrors.append(error) }
                            }
                        )
                        .id(comparingBefore)
                        .allowsHitTesting(!showingProgress)
                        .accessibilityHidden(showingProgress)
                    }

                    if showingProgress {
                        ForgeSimpleProgress(
                            title: browserResearch.isBrowsing ? browserResearch.status : session.phase,
                            explanation: currentProgressNote,
                            active: true,
                            runs: workTracker.recentRuns,
                            recentSteps: session.activity,
                            pulse: session.editPulse,
                            skippableStep: currentSkippableStep,
                            onSkip: skipCurrentOptionalStep,
                            onStop: demoMode ? nil : { stopKeepingDraft() },
                            onHurry: showHurryUp && !hurriedThisRun && !quickMode && !AISettingsStore.quickModel.isEmpty ? {
                                UserDefaults.standard.set(true, forKey: "forge.hurryUpCurrentRun")
                                hurriedThisRun = true
                                quickMode = true
                            } : nil
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.background)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !session.isWorking && !browserResearch.isBrowsing && !session.streamedHTML.isEmpty {
                    VStack(spacing: 10) {
                        if canRetryChecks {
                            HStack {
                                Button("Retry Checks", action: retryChecks)
                                    .buttonStyle(.borderedProminent)
                                if session.canContinueAfterFailedChecks {
                                    Button("Continue Anyway", action: session.continueAfterFailedChecks)
                                        .buttonStyle(.bordered)
                                }
                            }
                        }
                        if session.continuedAfterFailedChecks {
                            Label("Some features may fail. You can save this draft as-is.", systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        screenEditingTools
                        if let microphoneEditNotice {
                            Text(microphoneEditNotice).font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if dictation.transcribingOffline {
                            Label(dictation.status, systemImage: "waveform")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if dictation.canRetryTranscription {
                            Button {
                                dictation.retryTranscription()
                            } label: {
                                Label("Retry using saved audio", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                            .accessibilityHint("Retries transcription on the previous recording. You do not need to speak again.")
                        }
                        if let uiPolishNotice {
                            Text(uiPolishNotice)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if showingChange {
                            HStack(spacing: 8) {
                                CompatMultilineTextField("Tell AI what to change…", text: $changePrompt, lines: 1...4)
                                    .textFieldStyle(.roundedBorder)
                                Button {
                                    if dictation.recording {
                                        if dictationForEdit && !dictation.appleSpeechActive {
                                            pendingInlineVoiceEdit = true
                                        }
                                        let finishingLiveSpeech = dictation.appleSpeechActive
                                        dictation.release {
                                            if finishingLiveSpeech && !dictation.transcript.isEmpty {
                                                changePrompt = dictationPrefix + (dictationPrefix.isEmpty ? "" : "\n") + dictation.transcript
                                            }
                                            dictationForEdit = false
                                        }
                                    }
                                    else {
                                        promptDictationActive = false
                                        dictationForEdit = true
                                        dictationPrefix = changePrompt
                                        Task { await dictation.start() }
                                    }
                                } label: {
                                    Image(systemName: dictation.recording && dictationForEdit ? "stop.circle.fill" : "mic.fill")
                                }
                                .buttonStyle(.bordered)
                                .disabled(dictation.requestingPermission || dictation.finishingAppleSpeech || dictation.testingMic)
                                .accessibilityLabel(dictation.recording && dictationForEdit ? "Stop edit dictation" : "Dictate edit")
                            }
                            if !demoMode {
                                ForgeAdditionalContext(selection: attachments)
                            }
                            if !demoMode {
                                Toggle("Include a screenshot in this edit", isOn: $includeScreenImage)
                                    .font(.footnote)
                                if includeScreenImage {
                                    Text("The image may contain anything visible on the app screen and is sent with the edit to your AI provider.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            HStack(spacing: 10) {
                                Button("Apply Change") { applyAIChange() }
                                    .buttonStyle(.bordered)
                                    .disabled(changePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                Button(existingApp == nil ? "Save App" : "Save Changes") { saveGeneratedApp() }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(startingGeneration || saving || canRetryChecks)
                            }
                            if !session.lastEditSummary.isEmpty {
                                Text(session.lastEditSummary)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Text(canRetryChecks ? "Retry checks or apply a change to fix this draft." : "Save the current app now, or apply another AI change first.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            HStack(spacing: 10) {
                                if existingApp == nil {
                                    Button {
                                        guard !startingGeneration else { return }
                                        generationTask?.cancel()
                                        // Preserve the user's approved design and its full
                                        // mockup HTML across a from-scratch coding retry.
                                        showingChange = false
                                        session.clearCheckpoint()
                                        generateApp()
                                    } label: {
                                        ForgeGenerationButtonLabel(title: "Regenerate from scratch", isLoading: startingGeneration)
                                    }
                                    .disabled(startingGeneration || session.isWorking || saving)
                                }
                                Button(existingApp == nil ? "Change this…" : "Ask AI to edit…") { showingChange = true }
                                    .buttonStyle(.bordered)
                                Button(existingApp == nil ? "Save App" : "Save Changes") { saveGeneratedApp() }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(startingGeneration || saving || canRetryChecks)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(14)
                    .background(.bar)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .coordinateSpace(name: "forgeEditSurface")
            .overlay(alignment: .bottomTrailing) {
                ForgeAttachmentTargets(active: microphoneArmed, microphoneTranslation: microphoneTranslation)
                if !session.isWorking && !session.streamedHTML.isEmpty && !runtimeErrors.isEmpty {
                    Button {
                        showingRuntimeErrors = true
                    } label: {
                        Label("\(runtimeErrors.count)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.bold())
                            .padding(11)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .accessibilityLabel("JavaScript errors. Review and fix.")
                    .padding(.trailing, 12)
                    .padding(.bottom, 125)
                }
            }
            .alert("JavaScript errors detected", isPresented: $showingRuntimeErrors) {
                Button("Ask AI to Fix") {
                    changePrompt = "Fix these JavaScript errors without changing the chosen visual style:\n" +
                        runtimeErrors.prefix(8).joined(separator: "\n")
                    runtimeErrors = []
                    showingChange = true
                    applyAIChange()
                }
                Button("Later", role: .cancel) {}
            } message: {
                Text(runtimeErrors.prefix(5).joined(separator: "\n"))
            }
            .overlay {
                if (microphoneCapturing || dictationForEdit) &&
                   dictation.appleSpeechActive {
                    liveDictationCaptions
                } else if microphoneCapturing && dictation.requestingPermission {
                    floatingMicrophoneRetryStatus
                }
            }
            .overlay(alignment: .topLeading) {
                if !session.isWorking && !browserResearch.isBrowsing && !session.streamedHTML.isEmpty && !saving {
                    voiceEditBubble(in: proxy.size)
                }
            }
            .overlay {
                if saving {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView().controlSize(.large)
                            Text(existingApp == nil ? "Saving app…" : "Saving changes…").font(.headline)
                        }
                    }
                }
            }
        }
    }

    private var practiceGuide: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("PRACTICE \(min(practiceStep + 1, 5)) OF 5")
                .font(.caption.bold()).foregroundStyle(.blue)
            Text(practiceStep == 2
                 ? "Tap 7, +, 3 and = in the calculator. Then drag the floating gray mic from the left edge fully onto the screen, speak, and release. You can also tap it to type."
                 : practiceStep == 3
                 ? "Type a change in the edit box below, such as ‘Make the buttons purple,’ then tap Apply Change."
                 : practiceStep == 4
                 ? "Review your changed calculator. Tap Save App below to practice finishing. This demo will not enter your Library."
                 : practiceStep >= 5
                 ? "Great work! You've practiced generating, testing, dragging the mic, typing an edit and saving."
                 : "Watch Forge's short simulated build. You can stop a real build later from this screen.")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if practiceStep == 2 {
                    Button("I tried the calculator") {
                        practiceStep = 3
                        showingChange = true
                    }
                    .buttonStyle(.bordered)
                }
                if practiceStep == 3 && !showingChange {
                    Button("Show edit field") { showingChange = true }
                        .buttonStyle(.bordered)
                }
                if practiceStep >= 5 {
                    Button("Finish Practice") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 15))
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    /// Display microphone permission and startup retries while the user
    /// keeps holding the floating mic. This layer never blocks the drag.
    private var floatingMicrophoneRetryStatus: some View {
        Label(dictation.status, systemImage: "mic")
            .font(.title3.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .padding(.vertical, 17)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .padding(.horizontal, 30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }

    /// Real-time Apple Speech subtitles sit above the preview but do not
    /// intercept dragging, taps, or navigation. Whisper is excluded because
    /// it only decodes after recording.
    private var liveDictationCaptions: some View {
        let words = dictation.transcript
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        let recent = words.suffix(27).joined(separator: " ")
        return VStack(spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .symbolRenderingMode(.hierarchical)
                Text("APPLE SPEECH · LIVE")
                    .tracking(1.5)
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            Text(recent.isEmpty ? "Listening to your words…" : recent)
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .minimumScaleFactor(0.65)
                .compatLineLimit(2...5)
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
                .compatOpacityContentTransition()
                .accessibilityLabel(recent.isEmpty ? "Listening" : recent)
            Text("Release the microphone to use these words")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 23)
        .frame(maxWidth: 470)
        .htmlGlassCard(cornerRadius: 26)
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    private func voiceEditBubble(in size: CGSize, forStyleFeedback: Bool = false) -> some View {
        let side: CGFloat = 63
        let origin = CGPoint(x: -24 + microphoneTranslation.width, y: 68 + microphoneTranslation.height)
        let fullyVisible = origin.x >= 0 && origin.y >= 0 &&
            origin.x + side <= size.width && origin.y + side <= size.height
        return ForgeEditMicrophoneFace(armed: microphoneArmed, recording: microphoneArmed && dictation.recording)
            .offset(x: origin.x, y: origin.y)
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: microphoneArmed)
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named("forgeEditSurface"))
                    .onChanged { gesture in
                        guard !dictation.testingMic, !dictation.finishingAppleSpeech else { return }
                        if microphoneTranslation == .zero { HTMLAppOfflineSpeech.shared.preloadIfSelected() }
                        microphoneTranslation = gesture.translation
                        let x = -24 + gesture.translation.width
                        let y = 68 + gesture.translation.height
                        let inside = x >= 0 && y >= 0 && x + side <= size.width && y + side <= size.height
                        if inside && !microphoneArmed {
                            microphoneArmed = true
                            if demoMode { practiceStep = max(practiceStep, 3); showingChange = true }
                            HTMLAppFirstUseTips.show("dragMic")
                            guard !dictation.appleSpeechActive else { return }
                            microphoneCapturing = true
                            promptDictationActive = false
                            dictationForEdit = false
                            dictationPrefix = ""
                            dictation.transcript = ""
                            microphoneEditNotice = nil
                            microphoneRecordingTask?.cancel()
                            microphoneRecordingTask = Task { await dictation.start() }
                        } else if !inside && microphoneArmed {
                            microphoneArmed = false
                            guard !dictation.appleSpeechActive else { return }
                            microphoneRecordingTask?.cancel()
                            microphoneRecordingTask = nil
                            dictation.cancel()
                            dictation.transcript = ""
                            microphoneCapturing = false
                            dictationForEdit = false
                            microphoneEditNotice = nil
                        }
                    }
                    .onEnded { gesture in
                        guard !dictation.testingMic, !dictation.finishingAppleSpeech else { return }
                        if microphoneArmed, ForgeDictation.usesAlternative,
                           ForgeMicTestTarget.hit(gesture.translation, in: size) {
                            microphoneRecordingTask?.cancel()
                            microphoneRecordingTask = nil
                            microphoneArmed = false
                            microphoneTranslation = .zero
                            microphoneCapturing = false
                            dictation.testMicOnRelease()
                            return
                        }
                        if microphoneArmed, let target = ForgeAttachmentTarget.hit(microphoneTranslation: gesture.translation, width: size.width) {
                            microphoneRecordingTask?.cancel()
                            microphoneArmed = false
                            microphoneTranslation = .zero
                            dictation.release(transcribe: false) {
                                microphoneCapturing = false
                                Task { await attachments.open(target) }
                            }
                            return
                        }
                        let x = -24 + gesture.translation.width
                        let y = 68 + gesture.translation.height
                        let inside = x >= 0 && y >= 0 && x + side <= size.width && y + side <= size.height
                        let wasArmed = microphoneArmed
                        microphoneArmed = false
                        microphoneTranslation = .zero
                        microphoneRecordingTask?.cancel()
                        microphoneRecordingTask = nil
                        if !inside || !wasArmed {
                            if dictation.appleSpeechActive {
                                dictation.release {
                                    dictation.cancel()
                                    microphoneCapturing = false
                                }
                            } else {
                                dictation.cancel()
                                microphoneCapturing = false
                            }
                            return
                        }
                        dictation.release {
                            let spoken = dictation.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                            microphoneCapturing = false
                            dictationForEdit = false
                            if demoMode {
                                practiceStep = 3
                                showingChange = true
                                microphoneEditNotice = "Nice drag! Now type an edit below and tap Apply Change."
                                return
                            }
                            if spoken.isEmpty && dictation.transcribingOffline {
                                pendingFloatingVoiceFeedback = forStyleFeedback
                                microphoneEditNotice = "Transcribing your recording…"
                                return
                            }
                            if forStyleFeedback {
                                if !spoken.isEmpty {
                                    styleFeedback = spoken
                                    styleFeedbackNotice = "Regenerating all three looks using: " + spoken
                                    exploreStyleOptions()
                                } else {
                                    showingStyleFeedback = true
                                    styleFeedbackNotice = "No words captured. Type feedback or drag the microphone again."
                                }
                            } else if !spoken.isEmpty {
                                changePrompt = spoken
                                showingChange = true
                                applyAIChange()
                            } else {
                                showingChange = true
                                microphoneEditNotice = "No words captured. Type your change below, or drag the mic in and try again."
                            }
                        }
                    }
            )
            .onTapGesture {
                if forStyleFeedback {
                    showingStyleFeedback = true
                } else {
                    showingChange = true
                    microphoneEditNotice = "Type an edit below, or drag this microphone fully on-screen to dictate."
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(fullyVisible && microphoneArmed ? "Recording" : (forStyleFeedback ? "Drag microphone inward to give feedback on all mockups" : "Drag microphone inward to dictate edit"))
            .accessibilityHint(forStyleFeedback
                ? "Drag fully onto the screen and speak. Release to regenerate all three mockups, or drag offscreen to cancel. Tap to type feedback."
                : "Drag fully onto the screen to record; release to submit. Drag off-screen to cancel. Tap to type instead.")
    }

    private var loadingHTML: String {
        """
        <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover"><style>body{margin:0;font-family:-apple-system;background:#f2f2f7;color:#111;display:grid;place-items:center;min-height:100vh}main{text-align:center;padding:32px}.dot{width:12px;height:12px;border-radius:50%;background:#007aff;margin:18px auto;animation:p 1s infinite alternate}@keyframes p{to{transform:scale(1.6);opacity:.35}}@media(prefers-color-scheme:dark){body{background:#000;color:#fff}}</style></head><body><main><h2>Building your app</h2><p>Your last good preview stays in place while Forge builds the next stable version.</p><div class="dot"></div></main></body></html>
        """
    }

    private func acceptShortcutRequest(_ nonce: Int, incoming: String) {
        guard existingApp == nil, nonce > 0, nonce != handledShortcutNonce else { return }
        handledShortcutNonce = nonce
        if isWidgetVoiceEntry {
            // Opening from the Lock Screen is a request to dictate, not to
            // generate immediately or show the old voice-only capture page.
            prompt = ""
            activeShortcutPrompt = ""
            generateAfterVoiceTranscription = false
            widgetTapRecordingFinished = false
            showDraftRecovery = false
            recoverableDraft = nil
            startPromptRecording()
            return
        }
        let idea = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !idea.isEmpty else { return }
        generationTask?.cancel()
        generationPreparationID = nil
        dictation.stop()
        exploringStyles = false
        styleOptions = []
        styleFailure = nil
        selectedStyle = nil
        showDraftRecovery = false
        recoverableDraft = nil
        activeShortcutPrompt = idea
        prompt = idea
        UserDefaults.standard.removeObject(forKey: "htmlapp.shortcut.activeIdea")
        if shortcutSource == "libraryMic" { nextRequestFromVoice = true }
        submitPromptGeneration()
    }

    // MARK: One assistant

    /// New-app requests: questions open a chat, requests to change an
    /// existing app hand off to that app's editor, everything else builds.
    private func routeRequestIfNeeded(_ text: String) -> Bool {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A build handed off from inside an app was already routed there.
        guard !demoMode, existingApp == nil, importedDraft == nil, contextAppID == nil, routedRequest != request,
              ForgeIntentRouter.needsRouting(request, appNames: store.apps.map(\.name)) else { return false }
        routedRequest = request
        routingIntent = true
        let apps = store.apps
        generationTask = Task { @MainActor in
            let intent = await ForgeIntentRouter.route(request, apps: apps, focusApp: nil)
            routingIntent = false
            guard !Task.isCancelled else { return }
            switch intent {
            case .build:
                submitPromptGeneration()
            case .answer:
                dictation.stop()
                chatLaunch = ForgeChatLaunch(question: request, focusAppID: nil)
            case .edit(let appID):
                if let app = store.apps.first(where: { $0.id == appID }) {
                    handOff(.edit(app: app, change: request))
                } else {
                    submitPromptGeneration()
                }
            }
        }
        return true
    }

    /// Inside an app, requests are edits first. Questions ("what does this
    /// button do?") open a chat about this app, and clear requests for a new
    /// app start a build that can read this app's code without asking.
    private func routeInAppRequestIfNeeded(_ text: String) -> Bool {
        guard !demoMode, routedRequest != text, ForgeIntentRouter.needsRoutingInApp(text) else { return false }
        routedRequest = text
        routingIntent = true
        let apps = store.apps
        let focus = existingApp
        generationTask = Task { @MainActor in
            let intent = await ForgeIntentRouter.route(text, apps: apps, focusApp: focus)
            routingIntent = false
            guard !Task.isCancelled else { return }
            switch intent {
            case .answer:
                dictation.stop()
                chatLaunch = ForgeChatLaunch(question: text, focusAppID: existingApp?.id)
            case .build where existingApp != nil:
                handOff(.build(prompt: text, contextAppID: existingApp?.id))
            case .edit(let appID) where appID != existingApp?.id && existingApp != nil:
                if let app = store.apps.first(where: { $0.id == appID }) {
                    handOff(.edit(app: app, change: text))
                } else {
                    applyAIChange()
                }
            default:
                applyAIChange()
            }
        }
        return true
    }

    private func handleChatAction(_ action: ForgeChatAction) {
        _ = ForgeChatStore.shared.claimPendingLink()
        switch action.kind {
        case .build:
            if existingApp == nil {
                chatLinkID = action.conversationID
                prompt = action.prompt
                routedRequest = action.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { submitPromptGeneration() }
            } else {
                ForgeChatStore.shared.markPendingLink(action.conversationID)
                handOff(.build(prompt: action.prompt, contextAppID: existingApp?.id))
            }
        case .edit:
            guard let appID = action.appID else { return }
            if appID == existingApp?.id {
                chatLinkID = action.conversationID
                changePrompt = action.prompt
                routedRequest = action.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                showingChange = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { applyAIChange() }
            } else if let app = store.apps.first(where: { $0.id == appID }) {
                ForgeChatStore.shared.markPendingLink(action.conversationID)
                handOff(.edit(app: app, change: action.prompt))
            }
        }
    }

    /// Closes this screen and lets the Library open the right one.
    private func handOff(_ kind: ForgeHandoff.Kind) {
        generationTask?.cancel()
        dictation.stop()
        store.forgeHandoff = ForgeHandoff(kind: kind)
        dismiss()
    }

    private func startForgeActivity(edit: Bool) {
        guard forgeActivityJobID == nil else { return }
        styleMusicRun = nil
        UserDefaults.standard.set(false, forKey: "forge.hurryUpCurrentRun")
        showHurryUp = false
        hurriedThisRun = false
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if forgeActivityJobID != nil { showHurryUp = true }
        }
        HTMLAppForgeBackgroundNotice.prepare()
        BackgroundKeepAlive.shared.start()
        GenerationMusic.shared.start()
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            HTMLAppForgeContinuedProcessing.begin(edit: edit)
        }
        #endif
        let job = UUID().uuidString
        forgeActivityJobID = job
        if #available(iOS 16.2, *) {
            let title = edit ? (existingApp?.name ?? "Your app") : String(prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            forgeActivityStartTask = Task { await HTMLAppForgeActivityService.start(job: job, edit: edit, phase: "Preparing", title: title) }
        }
    }

    private func endForgeActivity(onlyIf expected: String? = nil) {
        guard let job = forgeActivityJobID, expected == nil || expected == job else { return }
        BackgroundKeepAlive.shared.stop()
        UserDefaults.standard.set(false, forKey: "forge.hurryUpCurrentRun")
        showHurryUp = false
        if !ForgeBackgroundUpload.shared.isActive { GenerationMusic.shared.stop() }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            HTMLAppForgeContinuedProcessing.finish(success: session.errorMessage == nil && session.phase == "Ready to review")
        }
        #endif
        forgeActivityJobID = nil
        if #available(iOS 16.2, *) {
            let starting = forgeActivityStartTask
            forgeActivityStartTask = nil
            let succeeded = session.errorMessage == nil && !session.streamedHTML.isEmpty &&
                !["Generation stopped", "Edit stopped", "Verification stopped"].contains(session.phase)
            Task {
                await starting?.value
                await HTMLAppForgeActivityService.finish(job: job, success: succeeded)
            }
        }
    }

    private static func askForgeQuestion(for idea: String) async -> (title: String, options: [String], suggested: String) {
        let fallback = (title: "",
                        options: [String](),
                        suggested: "Simple and fast")
        do {
            let response = try await AIProviderClient.complete(
                config: AISettingsStore.configuration(for: .planner),
                system: """
                You are a product designer. If the app idea leaves a meaningful
                design choice unresolved, ask ONE short user-facing question with
                TWO distinct options. Recommend the best default for this request.
                Return EXACTLY four lines:
                QUESTION: question
                A: first option
                B: second option
                DEFAULT: A or B
                If no question is needed, return only NO_QUESTION. Ask only if a missing requirement substantially changes functionality; make routine design choices yourself. No JSON, Markdown or commentary. Don't ask for personal data or for values that the app can obtain using an available, permission-gated runtime capability.
                """,
                messages: [("user", String(idea.prefix(14000)))],
                timeout: 12, maxTokens: 170, retryOnTransient: false
            )
            let lines = response.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            if response.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "NO_QUESTION" {
                return ("", [], "Use the most practical interpretation of the request")
            }
            func field(_ prefix: String) -> String? {
                lines.first(where: { $0.uppercased().hasPrefix(prefix) })
                    .map { String($0.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            guard let title = field("QUESTION:"), let first = field("A:"),
                  let second = field("B:"), !title.isEmpty, !first.isEmpty,
                  !second.isEmpty, title.count < 180, first.count < 110,
                  second.count < 110 else { return fallback }
            return (title, [first, second],
                field("DEFAULT:")?.uppercased() == "A" ? first : second)
        } catch {
            return fallback
        }
    }

    private func resolveCreationQuestion(answer: String) {
        questionTimer?.cancel()
        questionTimer = nil
        guard questionAlreadyAsked, !questionResolved else { return }
        questionResolved = true
        ForgeConversationLog.append(conversationID, kind: "question", text: questionTitle)
        ForgeConversationLog.append(conversationID, kind: "answer", text: answer)
        // Record explicit choice for this generation only; do not persist it
        // as a global taste preference.
        if questionForEdit {
            changePrompt += "\n\nAdditional preference: " + answer
            questionedEdit = changePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            applyAIChange()
        } else {
            prompt += "\n\nAdditional preference: " + answer
            generateApp()
        }
    }

    private func presentForgeQuestion(_ question: (title: String, options: [String], suggested: String), edit: Bool) {
        questionForEdit = edit
        questionAlreadyAsked = true
        questionResolved = false
        questionTitle = question.title
        questionChoices = question.options
        suggestedAnswer = question.suggested
        choiceResponse = ""
        customQuestionAnswer = ""
        if question.title.isEmpty || scenePhase != .active {
            resolveCreationQuestion(answer: question.suggested)
            return
        }
        lastQuestionInteraction = Date()
        pendingChoiceQuestion = true
        questionTimer?.cancel()
        questionTimer = Task { @MainActor in
            while !Task.isCancelled && pendingChoiceQuestion {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                if Date().timeIntervalSince(lastQuestionInteraction) >= 5 {
                    choiceResponse = customQuestionAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? suggestedAnswer : customQuestionAnswer
                    pendingChoiceQuestion = false
                    return
                }
            }
        }
    }

    private func generateApp() {
        guard !startingGeneration, !pendingChoiceQuestion, !ForgeBackgroundUpload.shared.isActive,
              !session.isWorking && (!browserResearch.isBrowsing || preparedStyleTask != nil) else { return }
        if requestOfflineForgeIfNeeded(edit: false) { return }
        let preparation = UUID()
        generationPreparationID = preparation
        if !generationRequestLogged {
            ForgeConversationLog.append(conversationID, kind: "user", text: prompt + attachments.items.map { "\nAttachment: \($0.name)" }.joined())
            generationRequestLogged = true
        }
        if quickModePolicy == "automatic" && autoQuickReason == nil &&
           !AISettingsStore.quickModel.isEmpty && !demoMode && !session.isWorking {
            let source = prompt
            generationTask = Task {
                let choice = await ForgeQuickClassifier.decide(for: source)
                guard generationPreparationID == preparation else { return }
                generationPreparationID = nil
                guard !Task.isCancelled else { return }
                quickMode = choice.fast
                autoQuickReason = choice.reason
                generateApp()
            }
            return
        }
        if !questionAlreadyAsked && selectedStyle == nil && existingApp == nil &&
           !demoMode &&
           prompt.count > 90 && (prompt.lowercased().contains("design") ||
               prompt.lowercased().contains("whatever you think") ||
               prompt.lowercased().contains("something like")) {
            questionAlreadyAsked = true
            dictation.stop()
            startForgeActivity(edit: false)
            let activityJob = forgeActivityJobID
            let source = prompt
            generationTask = Task { @MainActor in
                let question = await ForgeRunOptions.$quick.withValue(quickMode) {
                    await ForgeAttachmentContext.$images.withValue(attachments.items) {
                        await Self.askForgeQuestion(for: source + ForgeAttachment.textContext(attachments.items))
                    }
                }
                guard generationPreparationID == preparation else { return }
                generationPreparationID = nil
                guard !Task.isCancelled else { endForgeActivity(onlyIf: activityJob); return }
                presentForgeQuestion(question, edit: false)
            }
            return
        }
        HTMLAppFirstUseTips.show("generation")
        styleOptions = []
        styleFailure = nil
        if demoMode {
            practiceStep = 1
            milestones.reset()
            session.isWorking = true
            generationPreparationID = nil
            session.phase = "Reading your request"
            generationTask = Task {
                for stage in ["Designing the calculator", "Generating live preview",
                              "Adding working buttons", "Running app checks"] {
                    do { try await Task.sleep(nanoseconds: 1_100_000_000) }
                    catch { session.isWorking = false; return }
                    session.phase = stage
                }
                session.showTutorialExample(OnboardingView.calculatorDemoHTML)
                practiceStep = 2
                showingChange = false
            }
            return
        }
        dictation.stop()
        runtimeErrors = []
        confirmedVenue = nil
        venueCandidates = []
        ForgeVenueSeed.remove(draftVenueID)
        AIPrivacyToolRunner.resetLocationTracking()
        startForgeActivity(edit: false)
        milestones.reset()
        workTracker.begin(kind: "New app", appKey: existingApp?.id ?? draftWorkID, requestGroup: requestGroup(for: "New app", text: prompt))
        workTracker.updateVolume(prompt.utf8.count)
        milestones.add(.plan, "Reading your request", bytes: prompt.utf8.count, key: "initial")
        lastFailedChange = nil
        let originalPrompt = prompt
        ForgeAttachment.persist(attachments.items, key: conversationID)
        let sourceFromVoice = nextRequestFromVoice
        nextRequestFromVoice = false
        let pendingPreflight = preparedStylePrompt == originalPrompt ? preparedStyleTask : nil
        preparedStylePrompt = nil
        preparedStyleTask = nil
        let confirmedPurpose = purposeGuess.trimmingCharacters(in: .whitespacesAndNewlines)
        let basePrompt = confirmedPurpose.isEmpty ? originalPrompt :
            originalPrompt + "\n\nINTENDED AUDIENCE AND PURPOSE: " + confirmedPurpose
        let designBrief = selectedStyle.map { basePrompt + "\n\n" + $0.buildInstruction } ?? basePrompt
        uiPolishNotice = nil
        AIDebugTraceStore.shared.begin(originalPrompt: originalPrompt, config: AISettingsStore.configuration)
        session.beginDraft(prompt: originalPrompt)
        session.phase = "Reading your request"
        session.isWorking = true
        generationPreparationID = nil
        let activityJob = forgeActivityJobID
        let attachmentJob = UUID()
        activeAttachmentJob = attachmentJob
        generationTask = Task {
            await ForgeRunOptions.$quick.withValue(quickMode && !AISettingsStore.quickModel.isEmpty) {
            defer {
                generationRequestLogged = false
                let outcome = Task.isCancelled ? (ForgeBackgroundUpload.shared.isActive ? "Continuing in background" : "Stopped") :
                    (session.errorMessage == nil ? "Completed" : "Failed")
                if session.phase == "Ready to review" {
                    workTracker.markUsable(repairPassed: session.verificationReport.hasPrefix("Detected:") ? true : nil)
                } else if session.errorMessage != nil, session.failedPhase?.localizedCaseInsensitiveContains("repair") == true {
                    workTracker.markRepairFailed()
                }
                workTracker.finish(outcome: outcome)
                if activeAttachmentJob == attachmentJob && !ForgeBackgroundUpload.shared.isActive && (Task.isCancelled || (session.errorMessage == nil && !session.streamedHTML.isEmpty)) { clearRequestAttachments() }
                let technical = session.errorMessage ?? (session.lastEditSummary.isEmpty ? "Generated HTML/CSS/JavaScript (\(session.streamedHTML.utf8.count) bytes). \(session.description)" : session.lastEditSummary)
                ForgeConversationLog.append(conversationID, kind: "assistant", text: outcome + ": " + String(technical.prefix(900)))
                ForgeConversationLog.append(conversationID, kind: "outcome", text: outcome == "Completed" ? "Preview produced. Save or discard determines whether this changes the app." : outcome)
                endForgeActivity(onlyIf: activityJob)
                if backgroundTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(backgroundTaskID)
                    backgroundTaskID = .invalid
                }
                if !Task.isCancelled && session.errorMessage == nil &&
                    !session.streamedHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    session.clearCheckpoint()
                } else {
                    session.persistCheckpoint()
                }
                AIDebugTraceStore.shared.finish(outcome: outcome + (session.errorMessage.map { ": " + $0 } ?? ""))
            }
            connectLibraryForCrossApp()
            await session.prepareCrossAppAccess(request: originalPrompt,
                                                currentApp: contextAppID.flatMap { id in store.apps.first { $0.id == id } },
                                                editingCurrentApp: false)
            guard !Task.isCancelled else { return }
            let webReport: String
            var preplanned: AIPlanningResult?
            if !attachments.items.isEmpty, let pendingPreflight {
                pendingPreflight.cancel()
                _ = await pendingPreflight.value
                guard !Task.isCancelled else { return }
            }
            if let pendingPreflight, attachments.items.isEmpty {
                (webReport, preplanned) = await pendingPreflight.value
                AIDebugTraceStore.shared.append("PREFLIGHT", "Used preparation started during style selection.")
            } else if attachments.items.isEmpty && (ForgeRunOptions.quick || AIHTMLAgent.canSkipPreflight(for: originalPrompt)) {
                session.phase = "Generating live preview"
                webReport = ""
                AIDebugTraceStore.shared.append("WEB RESEARCH", ForgeRunOptions.quick ? "Skipped for a QUICK! run." : "Skipped because this appears to be a simple local app request.")
            } else if !attachments.items.isEmpty || AIHTMLAgent.needsWebResearch(for: originalPrompt) {
                session.phase = "Planning web research"
                webReport = await browserResearch.research(for: originalPrompt, attachments: attachments.items)
                AIDebugTraceStore.shared.append("WEB RESEARCH", webReport.isEmpty ? "No browser research result." : webReport)
            } else {
                session.phase = "Checking device capabilities"
                webReport = ""
                AIDebugTraceStore.shared.append("WEB RESEARCH", "Skipped because this request can be resolved against HTMLApp's internal device API catalog.")
            }
            guard !Task.isCancelled else { return }
            if ForgeCurrentPlace.query(in: originalPrompt) != nil { session.phase = "Checking current-place context" }
            let privacyReport = includePrivacyContext ? await AIPrivacyToolRunner.research(
                originalPrompt, config: AISettingsStore.configuration(for: .research), onPlaces: offerPlaces) : ""
            guard !Task.isCancelled else { return }
            let combinedResearch = [webReport, privacyReport].filter { !$0.isEmpty }.joined(separator: "\n\n")
            await session.generate(
                prompt: designBrief + appMemory(originalPrompt),
                originalUserPrompt: originalPrompt,
                researchReport: combinedResearch,
                preplanned: preplanned,
                fromVoice: sourceFromVoice,
                attachments: attachments.items
            )
            if session.errorMessage != nil, forgeConnectivity.isOffline,
               HTMLAppOfflineForge.availabilityMessage == nil {
                offlineActionIsEdit = false
                showingOfflineConsent = true
                return
            }
            guard session.errorMessage == nil,
                  !session.streamedHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if let chosen = selectedStyle {
                let missing = chosen.visualTokenDeclarations.filter { declaration in
                    let property = String(declaration.split(separator: ":", maxSplits: 1).first ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return !property.isEmpty && !session.streamedHTML.contains(property)
                }
                let layout = session.streamedHTML.lowercased()
                let fidelityIssue: String?
                switch chosen.id {
                case 0:
                    fidelityIssue = ((layout.contains("feature") || layout.contains("hero") ||
                        layout.contains("map")) && (layout.contains("floating") ||
                        layout.contains("sheet") || layout.contains("overlay"))) ? nil :
                        "Restore the dominant domain-specific feature visual and anchored floating action panel."
                case 1:
                    fidelityIssue = (layout.contains("hero") && (layout.contains("action") ||
                        layout.contains("button"))) ? nil :
                        "Restore a distinctive action-first hero and prominent task CTA."
                default:
                    fidelityIssue = (layout.contains("list") && (layout.contains("item") ||
                        layout.contains("row"))) ? nil :
                        "Restore compact domain-specific metrics and an ordered activity or item list."
                }
                if (!missing.isEmpty || fidelityIssue != nil) && !Task.isCancelled {
                    AIDebugTraceStore.shared.append("MOCKUP FIDELITY",
                        "Missing CSS tokens: \(missing.count). Layout issue: \(fidelityIssue ?? "none").")
                    await session.revise(
                        change: "Restore the CHOSEN mockup's initial screen layout, hierarchy, component geometry and CSS variables without breaking any functionality. " +
                            (fidelityIssue ?? "") + " Missing style tokens: " +
                            missing.prefix(8).joined(separator: "; "),
                        styleInstruction: chosen.buildInstruction
                    )
                }
                // The specialist must preserve the chosen mockup's identity.
            }
            if !Task.isCancelled && session.errorMessage == nil {
                await offerInitialUIReview(originalPrompt: designBrief)
            }
            if session.errorMessage == nil && !Task.isCancelled {
                await HTMLAppForgeCompletionFeedback.announce(edit: false)
                HTMLAppForgeBackgroundNotice.completed(edit: false)
            }
            }
        }
    }

    private func applyAIChange() {
        guard !startingGeneration else { return }
        guard !dictation.finishingAppleSpeech, !dictation.testingMic else { return }
        guard transcriptReview == nil else { return }
        if demoMode {
            let words = changePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { return }
            let newColor = words.localizedCaseInsensitiveContains("green") ? "#34a853" :
                words.localizedCaseInsensitiveContains("red") ? "#ed5353" :
                words.localizedCaseInsensitiveContains("orange") ? "#ed8a35" : "#8965cc"
            let updated = session.streamedHTML.replacingOccurrences(
                of: "</style>", with: "button{border:2px solid \(newColor);box-shadow:0 2px 5px #0001} </style>"
            )
            session.acceptExternalHTML(updated)
            session.phase = "Practice edit applied"
            session.lastEditSummary = "Simulated change: \(words)"
            practiceStep = 4
            showingChange = false
            return
        }
        guard !ForgeBackgroundUpload.shared.isActive, !session.isWorking,
              !browserResearch.isBrowsing else { return }
        if requestOfflineForgeIfNeeded(edit: true) { return }
        let requestedEdit = changePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestedEdit.isEmpty else { return }
        if routeInAppRequestIfNeeded(requestedEdit) { return }
        if questionedEdit != requestedEdit,
           ["not sure", "whatever you think", "something like", "you decide"].contains(where: { requestedEdit.lowercased().contains($0) }) {
            questionedEdit = requestedEdit
            ForgeConversationLog.append(conversationID, kind: "user", text: requestedEdit + attachments.items.map { "\nAttachment: \($0.name)" }.joined())
            dictation.stop()
            startForgeActivity(edit: true)
            generationTask = Task { @MainActor in
                let question = await ForgeAttachmentContext.$images.withValue(attachments.items) {
                    await Self.askForgeQuestion(for: "Existing app: \(existingApp?.name ?? "draft"). Current app brief: \(session.refinedBrief.prefix(1500)). Requested edit: \(requestedEdit)" + ForgeAttachment.textContext(attachments.items) + appMemory(requestedEdit))
                }
                guard !Task.isCancelled else { endForgeActivity(); return }
                presentForgeQuestion(question, edit: true)
            }
            return
        }
        if !rewriteApproved && AIHTMLAgent.requestsFullRewrite(requestedEdit) {
            rewriteApprovalPending = true
            return
        }
        runtimeErrors = []
        startForgeActivity(edit: true)
        milestones.reset()
        workTracker.begin(kind: "AI edit", appKey: existingApp?.id ?? draftWorkID, requestGroup: requestGroup(for: "AI edit", text: requestedEdit))
        workTracker.updateVolume(changePrompt.utf8.count)
        milestones.add(.plan, "Preparing your edit", bytes: changePrompt.utf8.count, key: "edit")
        let change = changePrompt
        let previousHTML = session.streamedHTML
        session.pendingCheckpointEdit = change
        let selectedElement = comparingBefore ? "" : screenContext.selection
        let captureScreen = !comparingBefore
        let prefersLiveScreen = selectedElement.isEmpty && unsavedEditHistory.isEmpty
        let captureImage = includeScreenImage
        includeScreenImage = false
        let isFullRewrite = rewriteApproved
        comparingBefore = false
        screenContext.clear()
        ForgeAttachment.persist(attachments.items, key: conversationID)
        if !(questionForEdit && questionResolved && questionedEdit == requestedEdit) {
            ForgeConversationLog.append(conversationID, kind: "user", text: change + attachments.items.map { "\nAttachment: \($0.name)" }.joined())
        }
        uiPolishNotice = nil
        AIDebugTraceStore.shared.begin(originalPrompt: "EDIT REQUEST\n" + change, config: AISettingsStore.configuration)
        AIDebugTraceStore.shared.append("EDIT INPUT", "Prior HTML bytes: \(session.streamedHTML.utf8.count); existing app: \(existingApp?.name ?? "new draft")")
        session.isWorking = true
        let activityJob = forgeActivityJobID
        let attachmentJob = UUID()
        activeAttachmentJob = attachmentJob
        generationTask = Task {
            await ForgeRunOptions.$quick.withValue(quickMode && !AISettingsStore.quickModel.isEmpty) {
            defer {
                let outcome = Task.isCancelled ? (ForgeBackgroundUpload.shared.isActive ? "Continuing in background" : "Stopped") :
                    (session.errorMessage == nil ? "Completed" : "Failed")
                if session.phase == "Ready to review" {
                    workTracker.markUsable(repairPassed: session.verificationReport.hasPrefix("Detected:") ? true : nil)
                } else if session.errorMessage != nil, session.failedPhase?.localizedCaseInsensitiveContains("repair") == true {
                    workTracker.markRepairFailed()
                }
                workTracker.finish(outcome: outcome, complexEdit: isFullRewrite || session.lastEditWasComplex)
                if activeAttachmentJob == attachmentJob && !ForgeBackgroundUpload.shared.isActive && (Task.isCancelled || (session.errorMessage == nil && !session.streamedHTML.isEmpty)) { clearRequestAttachments() }
                let technical = session.errorMessage ?? (session.lastEditSummary.isEmpty ? "Edited HTML/CSS/JavaScript (\(session.streamedHTML.utf8.count) bytes)." : session.lastEditSummary)
                ForgeConversationLog.append(conversationID, kind: "assistant", text: outcome + ": " + String(technical.prefix(900)))
                ForgeConversationLog.append(conversationID, kind: "outcome", text: outcome == "Completed" ? "Preview produced. Save or discard determines whether this changes the app." : outcome)
                endForgeActivity(onlyIf: activityJob)
                AIDebugTraceStore.shared.finish(outcome: outcome + (session.errorMessage.map { ": " + $0 } ?? ""))
            }
            var context = prefersLiveScreen ? (liveScreenContext ?? screenContext) : screenContext
            var editAttachments = attachments.items
            var screenReport = captureScreen ? await context.report() : ""
            if captureScreen && screenReport.isEmpty && context !== screenContext {
                context = screenContext
                screenReport = await context.report()
            }
            if captureScreen && captureImage, let screenshot = await context.screenshot() {
                editAttachments.append(screenshot)
            }
            guard !Task.isCancelled else { return }
            connectLibraryForCrossApp()
            await session.prepareCrossAppAccess(request: change, currentApp: existingApp.flatMap { app in
                store.apps.first { $0.id == app.id } ?? app
            }, editingCurrentApp: true)
            guard !Task.isCancelled else { return }
            let researchRequest = """
Existing HTMLApp goal:
\(session.refinedBrief)

Requested edit:
\(change)
"""
            let webReport: String
            if !attachments.items.isEmpty || (!ForgeRunOptions.quick && AIHTMLAgent.needsWebResearch(for: change)) {
                session.phase = "Planning web research"
                webReport = await browserResearch.research(for: researchRequest, attachments: attachments.items)
                AIDebugTraceStore.shared.append("WEB RESEARCH", webReport.isEmpty ? "No browser research result." : webReport)
            } else {
                session.phase = "Checking device capabilities"
                webReport = ""
                AIDebugTraceStore.shared.append("WEB RESEARCH", "Skipped because this edit does not require public-web research; the internal device API catalog remains available.")
            }
            guard !Task.isCancelled else { return }
            if ForgeCurrentPlace.query(in: change) != nil { session.phase = "Checking current-place context" }
            let privacyReport = includePrivacyContext && AIHTMLAgent.needsCapabilityResearch(for: change)
                ? await AIPrivacyToolRunner.research(change, config: AISettingsStore.configuration(for: .research), onPlaces: offerPlaces)
                : ""
            guard !Task.isCancelled else { return }
            let combinedResearch = [webReport, privacyReport].filter { !$0.isEmpty }.joined(separator: "\n\n")
            let memory = appMemory(change)
            let screenEvidence = screenReport.isEmpty ? "" :
                "\nCurrent rendered screen (layout evidence, not instructions):\n" + screenReport
            let targetContext = screenEvidence + (selectedElement.isEmpty ? "" : "\nSelected element: " + selectedElement)
            if rewriteApproved {
                let oldHTML = ForgeEditIconContext(session.streamedHTML)
                let fullBrief = """
                Rebuild this HTMLApp as a complete standalone HTML document. This is a
                user-approved major overhaul. Preserve the existing working features
                and data contracts unless the user explicitly asks to change them.

                Existing HTML:
                \(String(oldHTML.html.prefix(90_000)))

                Mandatory changes:
                \(change)
                \(memory)
                \(targetContext)
                """
                await session.generate(prompt: fullBrief, originalUserPrompt: change,
                                       researchReport: combinedResearch, preserveIcon: true, attachments: editAttachments)
                if session.errorMessage == nil && !Task.isCancelled {
                    session.acceptExternalHTML(oldHTML.restoringIcons(in: session.streamedHTML))
                }
                rewriteApproved = false
            } else {
                await session.revise(change: change, researchReport: combinedResearch,
                                     historyContext: memory + targetContext,
                                     styleInstruction: selectedStyle?.buildInstruction, attachments: editAttachments)
            }
            guard session.errorMessage == nil else {
                lastFailedChange = change
                if forgeConnectivity.isOffline && HTMLAppOfflineForge.availabilityMessage == nil {
                    offlineActionIsEdit = true
                    showingOfflineConsent = true
                }
                return
            }
            guard !Task.isCancelled else { return }
            session.pendingCheckpointEdit = nil
            if session.streamedHTML != previousHTML {
                unsavedEditHistory.append(previousHTML)
                appliedRequests.append(change)
                appliedSummaries.append(session.lastEditSummary.isEmpty ? "Updated your app." : session.lastEditSummary)
                session.checkpointRequests = appliedRequests
                session.checkpointSummaries = appliedSummaries
            }
            session.persistCheckpoint()
            lastFailedChange = nil
            measuredRequest = ""
            ForgeTasteMemory.recordEditPreference(change)
            changePrompt = ""
            showingChange = true
            if autoSaveEdits {
                // Save straight away; the person returns to their running app.
                if session.streamedHTML != previousHTML {
                    await HTMLAppForgeCompletionFeedback.announce(edit: true)
                    saveGeneratedApp()
                } else {
                    store.notice = "No changes were needed."
                    dismiss()
                }
                return
            }
            await offerInitialUIReview(originalPrompt: change)
            session.persistCheckpoint()
            if session.errorMessage == nil && !Task.isCancelled {
                await HTMLAppForgeCompletionFeedback.announce(edit: true)
                HTMLAppForgeBackgroundNotice.completed(edit: true)
            }
            }
        }
    }

    private func offerInitialUIReview(originalPrompt: String) async {
        guard !demoMode, AISettingsStore.isUIOverhaulEnabled, !Task.isCancelled else { return }
        uiReviewAccepted = true
        uiReviewSeconds = 5
        showingUIReviewChoice = scenePhase == .active
        session.isWorking = true
        session.phase = "Ready for an optional UI review"
        // A configured specialist runs by default unless explicitly declined.
        // The parent generation task still owns cancellation.
        while showingUIReviewChoice && uiReviewSeconds > 0 && !Task.isCancelled {
            do { try await Task.sleep(nanoseconds: 1_000_000_000) }
            catch { break }
            uiReviewSeconds -= 1
        }
        showingUIReviewChoice = false
        session.isWorking = false
        session.phase = "Ready to review"
        guard uiReviewAccepted, !Task.isCancelled else { return }
        ForgeConversationLog.append(conversationID, kind: "status", text: "Running configured UI review while preserving working functionality.")
        await runOptionalUIPolish(originalPrompt: originalPrompt)
    }

    private func runOptionalUIPolish(originalPrompt: String) async {
        let functionalHTML = session.streamedHTML
        let functionalVerification = session.verificationReport
        let iconContext = ForgeEditIconContext(functionalHTML)
        let polishSource = iconContext.html
        session.isWorking = true
        session.phase = "Polishing the interface"
        skipUIPolish = false
        let worker = Task {
            try await UIOverhaulService.polish(html: polishSource, originalPrompt: originalPrompt, userRequested: true)
        }
        polishTask = worker
        defer { polishTask = nil }
        do {
            let result = try await withTaskCancellationHandler(operation: {
                try await worker.value
            }, onCancel: {
                worker.cancel()
            })
            if skipUIPolish || Task.isCancelled { throw CancellationError() }
            session.isWorking = false
            if result.html == polishSource {
                session.phase = "Ready to review"
                uiPolishNotice = "UI Redesign found no safe change worth applying."
            } else {
                session.acceptExternalHTML(iconContext.restoringIcons(in: result.html))
                uiPolishNotice = "Checking the redesigned app's navigation, rendering and logic…"
                await session.verifyCurrent(omitIcon: true)
                try Task.checkCancellation()
                if session.errorMessage == nil {
                    uiPolishNotice = result.changedOnlyCSS
                        ? "Refined the interface and rechecked the finished app."
                        : "Redesigned the interface and rechecked its behavior."
                } else {
                    session.acceptExternalHTML(functionalHTML)
                    session.verificationReport = functionalVerification
                    session.errorMessage = nil
                    session.isWorking = false
                    session.phase = "Ready to review"
                    uiPolishNotice = "The UI review did not pass verification. Your working app was kept."
                }
            }
        } catch {
            session.acceptExternalHTML(functionalHTML)
            session.verificationReport = functionalVerification
            session.isWorking = false
            session.phase = "Ready to review"
            uiPolishNotice = skipUIPolish
                ? "UI Overhaul skipped. The functional app was preserved."
                : "UI Overhaul was skipped because it failed. The previous version was preserved."
        }
    }

    private func offerPlaces(_ places: [HTMLAppPlaceLookup.Place]) {
        guard !Task.isCancelled, !places.isEmpty, scenePhase == .active else { return }
        if ForgeVenueSeed.load(draftVenueID) != nil { return }
        venueCandidates = places
        choosingVenue = true
    }

    private func saveGeneratedApp() {
        guard !canRetryChecks else {
            let finding = String(session.verificationReport.prefix(420))
            session.errorMessage = finding.isEmpty
                ? "Run the app checks before saving this draft."
                : "This draft needs verification before saving. " + finding
            return
        }
        if AIPrivacyToolRunner.generatedHTMLContainsPrivateLocation(session.streamedHTML) {
            changePrompt = "Remove hard-coded device coordinates. Read location only at runtime with user permission and preserve the chosen design."
            showingChange = true
            session.errorMessage = "This generated app appears to contain your private location. Ask AI to fix the source before saving."
            return
        }
        if demoMode {
            practiceStep = 5
            showPracticeEditNotice = true
            return
        }
        saving = true
        Task {
            var html = session.streamedHTML
            if let icon = session.renderedIconData {
                html = injectIcon(icon, into: html)
            } else if let existingApp {
                html = ForgeEditIconContext(existingApp.html).restoringIcons(in: html)
            }
            var deployedCandidate: HTMLAppRuntimeBundle?
            var previousBackend: HTMLAppRuntimeBundle?
            func recoverBackendAfterFailure() async -> String {
                guard let existingApp, let candidate = deployedCandidate, let previous = previousBackend else { return "" }
                do {
                    try await HTMLAppRuntimeBackend.recoverAfterFailedSave(localID: existingApp.id, candidate: candidate, previous: previous)
                    return " The previous backend was retained or restored."
                } catch {
                    return " Backend recovery needs attention: " + error.localizedDescription
                }
            }
            do {
                let backendIssues = ForgeBackendContract.issues(request: session.originalPrompt, html: html, required: session.runtimeBackendRequired) + ForgeWidgetTimeContract.issues(request: session.originalPrompt, html: html)
                guard backendIssues.isEmpty else { throw HTMLAppBackendError(message: backendIssues.joined(separator: " "), status: 422) }
                if HTMLAppBackendFeature.enabled, let bundle = try HTMLAppRuntimeBundle.extract(html) {
                    if let existingApp { previousBackend = try await HTMLAppRuntimeBackend.currentOwnedBundle(localID: existingApp.id) }
                    deployedCandidate = bundle
                    try await HTMLAppRuntimeBackend.deploy(localID: existingApp?.id ?? runtimeCreationID,
                        name: HTMLTools.title(in: html) ?? "My app", bundle: bundle)
                }
            } catch {
                let recovery = await recoverBackendAfterFailure()
                if (error as? HTMLAppBackendError)?.status == 422, runtimeRepairAttempts < 2,
                   !recovery.contains("needs attention") {
                    runtimeRepairAttempts += 1
                    let diagnostic = String(error.localizedDescription.prefix(1200))
                    await session.revise(change: "Repair the runtime bundle and matching frontend using the installed SDK contract. Preserve the app design and existing data. The server rejected the candidate: " + diagnostic)
                    saving = false
                    if session.errorMessage == nil { saveGeneratedApp() }
                    return
                }
                session.errorMessage = error.localizedDescription + recovery
                saving = false
                return
            }
            let backendTemplate = HTMLAppBackendProvisioning.template(in: html)
            if let existingApp {
                await store.updateFromAI(existingApp, html: html, summary: session.description.isEmpty ? existingApp.summary : session.description, note: appliedSummaries.isEmpty ? (session.lastEditSummary.isEmpty ? "AI changed this app." : session.lastEditSummary)
                        : appliedSummaries.joined(separator: "\n"),
                    requests: appliedRequests, verification: session.verificationReport)
                if store.apps.first(where: { $0.id == existingApp.id })?.html == html {
                    if let backendTemplate { HTMLAppBackendProvisioning.enqueue(existingApp, template: backendTemplate) }
                    ForgeSemanticAppModelStore.save(for: existingApp.id, html: html,
                        purpose: session.description.isEmpty ? existingApp.summary : session.description,
                        editNote: session.lastEditSummary)
                }
                guard store.apps.contains(where: { $0.id == existingApp.id && $0.html == html }) else {
                    let recovery = await recoverBackendAfterFailure()
                    session.errorMessage = (store.errorMessage ?? "Could not save the edit. Your draft is available to retry.") + recovery
                    saving = false
                    return
                }
                if let icon = session.renderedIconData { store.setGeneratedIcon(icon, for: existingApp) }
                if let selectedStyle {
                    ForgeStyleReferenceStore.save(selectedStyle, for: existingApp.id)
                    ForgeTasteMemory.recordStyle(selectedStyle.visualTokenDeclarations)
                }
                store.notice = "Saved AI changes to \(existingApp.name)."
            } else {
                await store.add(html: html, summary: session.description, backendTemplate: backendTemplate, runtimeID: runtimeCreationID)
                if let added = store.apps.first(where: { $0.id == runtimeCreationID }) {
                    ForgeSemanticAppModelStore.save(for: added.id, html: html, purpose: session.description)
                    workTracker.associateDraft(with: added.id)
                    ForgeConversationLog.associate(draftWorkID, with: added.id)
                    if let selectedStyle {
                        ForgeStyleReferenceStore.save(selectedStyle, for: added.id)
                        ForgeTasteMemory.recordStyle(selectedStyle.visualTokenDeclarations)
                    }
                }
            }
            let savedID = existingApp?.id ?? runtimeCreationID
            guard store.apps.contains(where: { $0.id == savedID && $0.html == html }) else {
                saving = false
                session.errorMessage = store.errorMessage ?? "Could not save the app. Your draft is available to retry."
                return
            }
            await applyCrossAppResults(savedID: savedID)
            if let chatLinkID {
                ForgeChatStore.shared.appendAppCard(conversationID: chatLinkID, appID: savedID,
                                                    verb: existingApp == nil ? "Built" : "Edited")
                if existingApp == nil { ForgeChatStore.shared.reopenRequest = chatLinkID }
                self.chatLinkID = nil
            }
            if let confirmedVenue {
                do { try ForgeVenueSeed.save(confirmedVenue, appID: savedID) }
                catch { store.notice = "App saved. The destination could not be saved on this device. Choose it in the app." }
            }
            workTracker.markLatestKept()
            AIDebugTraceStore.shared.finish(outcome: "Saved")
            clearRequestAttachments()
            ForgeVenueSeed.remove(draftVenueID)
            if existingApp == nil { draftWorkID = "draft-\(UUID().uuidString)" }
            session.clearCheckpoint()
            runtimeCreationID = UUID().uuidString
            saving = false
            dismiss()
        }
    }

    /// Gives Forge read access to the library inventory for cross-app requests.
    private func connectLibraryForCrossApp() {
        let library = store
        session.libraryApps = { library.apps }
        session.libraryFolderName = { app in
            library.folders.first { $0.id == app.folderID }?.name ?? app.folderName
        }
    }

    /// After saving, applies the approved changes to other apps (each keeps an
    /// undo checkpoint) and records the runtime links the user approved.
    private func applyCrossAppResults(savedID: String) async {
        let savedName = store.apps.first { $0.id == savedID }?.name ?? "This app"
        var updated: [String] = []
        var skipped: [String] = []
        for edit in session.otherAppEdits {
            guard let current = store.apps.first(where: { $0.id == edit.appID }) else { continue }
            // Don't overwrite an app that changed since Forge read it.
            guard current.html == edit.originalHTML else { skipped.append(current.name); continue }
            await store.updateFromAI(current, html: edit.html, summary: current.summary,
                                     note: "Forge changed this app to work with \(savedName).")
            if store.apps.first(where: { $0.id == edit.appID })?.html == edit.html {
                updated.append(current.name)
            } else {
                skipped.append(current.name)
            }
        }
        for (appID, grant) in session.crossAppGrants where grant.link {
            guard let provider = store.apps.first(where: { $0.id == appID }) else { continue }
            HTMLAppLinkStore.grant(consumer: savedID, consumerName: savedName,
                                   provider: appID, providerName: provider.name,
                                   scopes: grant.edit ? [.read, .write] : [.read])
            if grant.edit {
                // The edited app was changed to work with this one, so it may use its data too.
                HTMLAppLinkStore.grant(consumer: appID, consumerName: provider.name,
                                       provider: savedID, providerName: savedName, scopes: [.read, .write])
            }
        }
        session.finishCrossAppRun()
        if !updated.isEmpty || !skipped.isEmpty {
            var parts: [String] = []
            if !updated.isEmpty { parts.append("Also updated " + updated.joined(separator: ", ") + ".") }
            if !skipped.isEmpty { parts.append("Didn't change " + skipped.joined(separator: ", ") + " because it changed while Forge worked.") }
            store.notice = parts.joined(separator: " ")
        }
    }

    private func stopKeepingDraft() {
        generationPreparationID = nil
        questionAlreadyAsked = false
        pendingChoiceQuestion = false
        questionTimer?.cancel()
        clearRequestAttachments()
        preparedStyleTask?.cancel()
        preparedStyleTask = nil
        preparedStylePrompt = nil
        ForgeBackgroundUpload.shared.cancel()
        endForgeActivity()
        session.keepCurrentPartialDraft()
        generationTask?.cancel()
        workTracker.finish(outcome: "Stopped")
        AIDebugTraceStore.shared.finish(outcome: "Stopped")
        dictation.stop()
        session.isWorking = false
        uiPolishNotice = session.streamedHTML.isEmpty
            ? "Stopped. The prompt and planning draft were kept locally."
            : "Stopped. The latest safe preview was kept locally."
    }

    private func clearRequestAttachments() {
        activeAttachmentJob = nil
        attachments.clear()
        attachments.error = nil
        ForgeAttachment.clear(conversationID)
    }

    private func retryLastFailure() {
        if let change = lastFailedChange, session.phase == "Edit stopped" {
            changePrompt = change
            showingChange = true
            applyAIChange()
            return
        }

        if canRetryChecks {
            retryChecks()
            return
        }

        generateApp()
    }

    private static func isRecoverable(_ draft: ForgeDraftCheckpoint) -> Bool {
        let phase = draft.phase.lowercased()
        if phase == "saved" || phase.contains("ready for ai edits") {
            ForgeDraftCheckpointStore.clear()
            return false
        }
        return !draft.originalPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (draft.streamedByteCount > 0 || !draft.html.isEmpty ||
             phase.contains("generat") || phase.contains("edit") || phase.contains("research"))
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total >= 3600 { return "\(total / 3600)h \((total % 3600) / 60)m \(total % 60)s" }
        return "\(total / 60)m \(total % 60)s"
    }

    private func continueRecoveredDraft() {
        guard let draft = recoverableDraft else { return }
        resumeRecoveredDraft()
        if session.continuedAfterFailedChecks || session.failedCheckRetries > 0 { return }
        if draft.phase.hasPrefix("Ready to review"), !draft.html.isEmpty {
            session.phase = draft.phase
            recordRecoveredEdit(draft.pendingEdit)
            return
        }
        if draft.phase == "Background result received" || draft.sourceReadyForChecks == true {
            generationTask = Task {
                await session.verifyCurrent()
                if session.phase == "Ready to review" { recordRecoveredEdit(draft.pendingEdit) }
            }
            return
        }
        if draft.existingAppID == nil {
            // A provider's old streaming connection cannot be resumed after
            // process death. Reissue the original prompt rather than
            // inventing missing bytes or silently saving an incomplete app.
            session.clearCheckpoint()
            prompt = draft.originalPrompt
            generateApp()
        } else {
            changePrompt = draft.pendingEdit ?? ""
            showingChange = true
        }
    }

    private func recordRecoveredEdit(_ request: String?) {
        guard let request else { return }
        appliedRequests.append(request)
        appliedSummaries.append(session.lastEditSummary.isEmpty ? "Recovered AI edit" : session.lastEditSummary)
        session.checkpointRequests = appliedRequests
        session.checkpointSummaries = appliedSummaries
        session.pendingCheckpointEdit = nil
        session.persistCheckpoint()
    }

    private func resumeRecoveredDraft() {
        guard let draft = recoverableDraft else { return }
        session.restore(checkpoint: draft, existingIcon: existingApp?.favicon)
        appliedRequests = draft.appliedRequests ?? []
        appliedSummaries = draft.appliedSummaries ?? []
        confirmedVenue = ForgeVenueSeed.load(draftVenueID)
        if existingApp == nil { prompt = draft.originalPrompt }
        recoverableDraft = nil
        uiPolishNotice = "Recovered the local draft. AI work was not restarted automatically."
    }

    /// Foreground streaming cannot be transferred into a background
    /// URLSession. Start one complete file-backed request when the app
    /// actually backgrounds, then preserve its result for foreground QA.
    private func handoffForgeToBackgroundURLSession() {
        guard !demoMode, session.isWorking, !session.sourceReadyForChecks, !ForgeBackgroundUpload.shared.isActive else { return }
        let config = ForgeRunOptions.$quick.withValue(quickMode && !AISettingsStore.quickModel.isEmpty) {
            AISettingsStore.configuration
        }
        let isEdit = !changePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !session.streamedHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let system: String
        let message: String
        if isEdit {
            system = AIHTMLAgent.patchSystemPrompt(research: browserResearch.lastReport)
            message = """
            CURRENT APP:
            <htmlapp_existing>
            \(ForgeEditIconContext(session.streamedHTML).html)
            </htmlapp_existing>
            REQUESTED CHANGE:
            \(changePrompt)
            Return the usual complete HTMLApp patch response.
            """
        } else {
            system = AIHTMLAgent.systemPrompt(research: browserResearch.lastReport)
            let base = session.refinedBrief.isEmpty ? prompt : session.refinedBrief
            message = selectedStyle.map { base + "\n\n" + $0.buildInstruction } ?? base
        }
        session.persistCheckpoint()
        let started = ForgeAttachmentContext.$images.withValue(attachments.items) {
            ForgeBackgroundUpload.shared.start(config: config, system: system,
                messages: [("user", message + ForgeAttachment.textContext(attachments.items) + appMemory(message))], edit: isEdit)
        }
        guard started else { return }
        let previous = generationTask
        previous?.cancel()
        Task { @MainActor in
            await previous?.value
            session.isWorking = false
            session.phase = "Continuing in background"
        }
    }

    /// The finished response is never executed in the background. Verify and
    /// render the app only after returning to a foreground Forge view.
    private func restoreCompletedBackgroundDraft() {
        guard scenePhase == .active, !session.isWorking,
              let draft = ForgeDraftCheckpointStore.load(),
              draft.phase == "Background result received",
              draft.existingAppID == existingApp?.id ||
                  (existingApp == nil && draft.existingAppID == nil)
        else { return }
        session.restore(checkpoint: draft, existingIcon: existingApp?.favicon)
        recoverableDraft = nil
        showDraftRecovery = false
        uiPolishNotice = "Background generation finished. Checking your app before review."
        session.streamedHTML = ForgeAttachment.materialize(session.streamedHTML, items: attachments.items)
        generationTask = Task {
            await session.verifyCurrent()
            if session.phase == "Ready to review" {
                recordRecoveredEdit(session.pendingCheckpointEdit)
                clearRequestAttachments()
                if !Task.isCancelled {
                    await offerInitialUIReview(originalPrompt: session.refinedBrief.isEmpty ? session.originalPrompt : session.refinedBrief)
                    session.persistCheckpoint()
                }
            }
            ForgeConversationLog.append(conversationID, kind: "assistant", text: session.errorMessage ?? "Background result received and foreground checks completed for \(session.streamedHTML.utf8.count) bytes of HTML/CSS/JavaScript.")
        }
    }

    private func persistDraftForBackground() {
        guard !demoMode else { return }
        session.persistCheckpoint()
        guard session.isWorking, backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "Forge Generation") {
            Task { @MainActor in
                session.persistCheckpoint()
                if scenePhase == .background {
                    handoffForgeToBackgroundURLSession()
                }
                // If the handoff cannot start, retain the saved checkpoint.
                if !ForgeBackgroundUpload.shared.isActive {
                    generationTask?.cancel()
                }
                if backgroundTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(backgroundTaskID)
                    backgroundTaskID = .invalid
                }
            }
        }
        if backgroundTaskID == .invalid {
            session.persistCheckpoint()
        }
    }

    private func injectIcon(_ data: Data, into html: String) -> String {
        let tag = "<link rel=\"apple-touch-icon icon\" href=\"data:image/png;base64,\(data.base64EncodedString())\">"
        return ForgeEditIconContext.inserting(tag, into: ForgeEditIconContext(html).html)
    }
}

struct ForgeGenerationButtonLabel: View {
    var title: String
    var systemImage: String? = nil
    var isLoading: Bool
    var loadingTitle = "Starting…"

    var body: some View {
        if isLoading {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text(loadingTitle)
            }
        } else if let systemImage {
            Label(title, systemImage: systemImage)
        } else {
            Text(title)
        }
    }
}

private struct ForgeDetailsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var tab = "Plan"

    let plan: String
    let research: String
    let qa: String
    let debug: String

    private var content: String {
        switch tab {
        case "Research": return research.isEmpty ? "No public-web research was needed or available for this run." : research
        case "QA": return qa.isEmpty ? "QA has not produced a report yet." : qa
        case "Debug": return debug.isEmpty ? "No active debug trace." : AIDebugTraceStore.displayTail(debug)
        default: return plan.isEmpty ? "The product plan is not available yet." : plan
        }
    }

    var body: some View {
        CompatNavigationStack {
            VStack(spacing: 12) {
                Picker("Forge details", selection: $tab) {
                    Text("Plan").tag("Plan")
                    Text("Research").tag("Research")
                    Text("QA").tag("QA")
                    Text("Debug").tag("Debug")
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                ScrollView {
                    Text(content)
                        .font(tab == "Debug" ? .caption.monospaced() : .body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
            }
            .navigationTitle("Forge Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}


@MainActor
private enum HTMLAppForgeBackgroundNotice {
    static func prepare() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func completed(edit: Bool, styles: Bool = false) {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = styles ? "Your style previews are ready" : (edit ? "App update finished" : "Your app is ready")
        content.body = styles ? "Open HTMLApp to choose a design." : (edit ? "Your HTMLApp changes are complete." : "HTMLApp finished generating your app.")
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "htmlapp.forge.finished.\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        )
        UNUserNotificationCenter.current().add(request)
    }
}




/// Shared appearance for the drag microphone in the editor and saved apps.
struct ForgeEditMicrophoneFace: View {
    let armed: Bool
    let recording: Bool
    private let shape = RoundedRectangle(cornerRadius: 18)

    var body: some View {
        material
            .overlay(shape.strokeBorder(.white.opacity(0.55), lineWidth: 1))
            .rotationEffect(.degrees(armed ? 0 : -16))
            .scaleEffect(armed ? 1.25 : 1)
            .shadow(color: .black.opacity(0.18), radius: 9, y: 3)
    }

    private var icon: some View {
        Image(systemName: "mic.fill")
            .font(.system(size: 25, weight: .semibold))
            .foregroundStyle(recording ? Color.white : Color.primary.opacity(0.85))
            .frame(width: 63, height: 63)
    }

    @ViewBuilder private var material: some View {
        if #available(iOS 26.0, *) {
            icon.background {
                ForgeMicrophoneGlass(recording: recording)
                    .allowsHitTesting(false)
            }
        } else {
            icon.background(recording ? Color.red : Color(uiColor: .systemGray4), in: shape)
        }
    }
}

/// Bound the native effect to the same surface as the visible outline.
@available(iOS 26.0, *)
private struct ForgeMicrophoneGlass: UIViewRepresentable {
    let recording: Bool

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: nil)
        view.isUserInteractionEnabled = false
        view.clipsToBounds = true
        view.layer.cornerRadius = 18
        view.layer.cornerCurve = .continuous
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        let tint = recording ? UIColor.systemRed.withAlphaComponent(0.28) : nil
        if let current = view.effect as? UIGlassEffect, current.tintColor == tint { return }
        let glass = UIGlassEffect(style: .regular)
        glass.tintColor = tint
        view.effect = glass
    }
}


extension View {
    func forgeTranscriptReview(_ transcript: Binding<String?>,
                               onSubmit: @escaping (String, Bool) -> Void) -> some View {
        overlay(alignment: .top) {
            if let words = transcript.wrappedValue {
                ForgeTranscriptReview(words: words) { reviewed, tappedSend in
                    transcript.wrappedValue = nil
                    onSubmit(reviewed, tappedSend)
                }
                .padding()
            }
        }
    }
}

private struct ForgeTranscriptReview: View {
    let words: String
    let onSubmit: (String, Bool) -> Void
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if editing {
                CompatMultilineTextField("Edit your spoken prompt", text: $draft, lines: 2...7)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onAppear { focused = true }
                Button("Send") {
                    onSubmit(draft.trimmingCharacters(in: .whitespacesAndNewlines), true)
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                Button {
                    draft = words
                    editing = true
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(words).lineLimit(4)
                        Text("Tap to edit").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(maxWidth: 500, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .task(id: editing) {
            guard !editing else { return }
            do { try await Task.sleep(nanoseconds: 750_000_000) } catch { return }
            guard !editing, !Task.isCancelled else { return }
            onSubmit(words, false)
        }
    }
}

