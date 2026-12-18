import Foundation
import SwiftUI

struct AIGeneratedAsset: Equatable {
    var name: String
    var script: String
}

struct AIGenerationOutput {
    var html = ""
    var patch = ""
    var description = ""
    var iconScript = ""
    var assetScripts: [AIGeneratedAsset] = []
    var refinedBrief = ""
}

struct AIResearchPlan: Sendable {
    var publicQueries: [String] = []
    var deviceQueries: [String] = []

    var isEmpty: Bool {
        publicQueries.isEmpty && deviceQueries.isEmpty
    }
}

struct AIPlanningResult: Sendable {
    var brief: String
    var research: AIResearchPlan
    var purpose: String = ""
    var assumptions: [String] = []
    var impliedFeatures: [String] = []
    var capabilities: [String] = []
    var recommendedMode: String? = nil
    var backendRequired = false
}

enum ForgeTestMode: String, CaseIterable, Identifiable {
    case skip, fast, balanced
    var id: String { rawValue }
    var label: String {
        switch self {
        case .skip: return "Skip tests (fastest)"
        case .fast: return "Fast checks + repair"
        case .balanced: return "Balanced checks + repair"
        }
    }
    static var selected: ForgeTestMode {
        ForgeTestMode(rawValue: UserDefaults.standard.string(forKey: "forgeTestMode") ?? "fast") ?? .fast
    }
}

enum AIGenerationError: LocalizedError {
    case notConfigured, invalidEndpoint, missingHTML, invalidPatch, missingIcon
    case provider(String), unresolvedAppChecks([String])

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Configure an AI API URL and model in Settings first."
        case .invalidEndpoint: return "The configured AI API URL is invalid."
        case .missingHTML: return "The AI response did not contain a complete HTML app."
        case .invalidPatch: return "The AI couldn't produce a change that fits this app, so nothing was changed. Try describing the change a little differently."
        case .missingIcon: return "The AI could not produce a valid, renderable app icon."
        case .unresolvedAppChecks(let issues):
            return "App checks are still failing. Your draft was kept. " + issues.joined(separator: " ")
        case .provider(let message): return message
        }
    }
}

struct AIProviderRequestError: LocalizedError {
    let statusCode: Int?
    let message: String
    let retryable: Bool
    let retryAfter: TimeInterval?

    var errorDescription: String? { message }
}

@MainActor
final class AIGenerationSession: ObservableObject {
    @Published var activity: [String] = []
    @Published var progressNote = "Getting the workspace ready."
    @Published var phase = "Preparing" {
        didSet {
            if oldValue != phase {
                activity.append(phase)
                if activity.count > 40 { activity.removeFirst() }
                progressNote = Self.defaultProgressNote(for: phase)
            }
        }
    }
    @Published var streamedHTML = "" {
        didSet { recordSourceChange(from: oldValue) }
    }
    /// Live added / removed / edited line counts and data heartbeat.
    @Published var editPulse = ForgeEditPulse()

    // Cross-app access. The view supplies the library; Forge asks before
    // reading any other app and keeps approved edits until the user saves.
    var libraryApps: () -> [SavedHTMLApp] = { [] }
    var libraryFolderName: (SavedHTMLApp) -> String? = { _ in nil }
    @Published var accessPrompt: ForgeAppAccessPrompt?
    private var accessContinuation: CheckedContinuation<[String: ForgeAppAccessGrant], Never>?
    private(set) var crossAppNeeds: [ForgeAppAccessNeed] = []
    private(set) var crossAppGrants: [String: ForgeAppAccessGrant] = [:]
    private var crossAppContext = ""
    /// Full details of the app the person is in, given to every prompt.
    private(set) var currentAppInfo = ""
    @Published private(set) var otherAppEdits: [ForgeOtherAppEdit] = []
    private var diffTask: Task<Void, Never>?
    /// Set before internal swaps (placeholder copy in and out) that aren't edits.
    private var suppressNextDiff = false
    @Published var refinedBrief = ""
    @Published var description = ""
    @Published var iconScript = ""
    @Published var renderedIconData: Data?
    @Published var verificationReport = ""
    @Published var lastEditSummary = ""
    @Published var wantsUIPolish = false
    @Published var errorMessage: String?
    @Published var isWorking = false
    @Published private(set) var skippableStage: String?
    private var skipCurrentOperation: (() -> Void)?
    private var skipWasRequested = false
    @Published var streamedByteCount = 0
    @Published var streamedSection = "css"
    @Published var qaRepairResponseBytes = 0
    @Published var sectionByteCounts: [String: Int] = [:]
    @Published var failedPhase: String?

    private(set) var originalPrompt = ""
    private var generationStartedAt = Date()
    private var lastResearch = ""
    var checkpointRequests: [String] = []
    var checkpointSummaries: [String] = []
    var pendingCheckpointEdit: String?
    private(set) var sourceReadyForChecks = false
    private(set) var lastEditWasComplex = false
    @Published private(set) var draftHasBlockingQA = false
    @Published private(set) var failedCheckRetries = 0
    @Published private(set) var continuedAfterFailedChecks = false

    var canContinueAfterFailedChecks: Bool {
        !isWorking && !continuedAfterFailedChecks && failedCheckRetries >= 2 &&
            (sourceReadyForChecks || draftHasBlockingQA) && latestPartialHTML.isEmpty && !streamedHTML.trimmed.isEmpty
    }
    private var editingExistingApp = false
    private var checkpointExistingAppID: String?
    var runtimeBackendRequired = false
    private var latestPartialHTML = ""
    private var iconRefreshAllowed = true

    private static func sectionForLatestStream(_ text: String, fallback: String) -> String {
        let lower = text.lowercased()
        let markers = ["<style": "css", "<body": "body", "<script": "script",
                       "</script>": "body", "</style>": "body"]
        let last = markers.compactMap { (tag, label) -> (Int, String)? in
            guard let range = lower.range(of: tag, options: .backwards) else { return nil }
            return (lower.distance(from: lower.startIndex, to: range.lowerBound), label)
        }.max { $0.0 < $1.0 }
        return last?.1 ?? fallback
    }

    private static func defaultProgressNote(for phase: String) -> String {
        switch phase {
        case "Preparing": return "Getting the workspace ready."
        case "Improving your prompt": return "Turning your request into a concrete product brief without adding unrelated scope."
        case "Planning APIs and capabilities": return "Checking which parts should stay local and which need verified device or web capabilities."
        case "Designing the app": return "Choosing the core workflow, data model, and responsive navigation before coding."
        case "Checking device and web APIs": return "Verifying HTMLApp capabilities and external data sources before depending on them."
        case "Checking current-place context": return "Checking whether permitted device location and Apple Maps can resolve nearby venues."
        case "Checking device capabilities": return "Matching the requested features to HTMLApp's documented native and browser capabilities."
        case "Finding useful public APIs": return "Looking for no-key data sources, then verifying documentation before integration."
        case "Using web research": return "Applying the research evidence to the implementation without extrapolating beyond it."
        case "Planning web research": return "Deciding what current facts or API documentation actually need to be checked."
        case "Generating live preview": return "Writing the real HTML, CSS, state, persistence, and interactions now."
        case "Retrying generation without streaming": return "The live stream stopped, so I’m finishing the same build with a non-streaming request."
        case "Continuing unfinished generation": return "Continuing exactly where the generated app was cut off instead of restarting it."
        case "Repairing AI output", "Repairing incomplete output": return "Recovering the incomplete response while preserving the finished parts."
        case "Improving the requested change": return "Reducing the edit request to the smallest coherent change that preserves existing behavior."
        case "Checking APIs for this change": return "Verifying whether this edit needs new runtime capabilities or external data."
        case "Preparing focused patch": return "Skipping unnecessary capability research and going straight to the local code change."
        case "Patching the app": return "Applying a focused code patch and preserving unrelated storage, navigation, and behavior."
        case "Generating app icon", "Designing final app icon": return "Designing a simple app-specific icon that stays readable at Home Screen size."
        case "Checking app icon", "Repairing app icon": return "Rendering the icon locally and fixing it if the script is invalid or too detailed."
        case "Retrying app checks": return "Checking the current draft again and attempting a repair if a problem is confirmed."
        case "Running app checks": return "Loading the generated HTML in an isolated offscreen WebView and checking real runtime failures at phone and iPad widths."
        case "Reviewing source (not running device tests)": return "Combining runtime findings with source checks for a focused release review."
        case "Diagnosing failed app checks": return "The Prompt Planner is using the test failures and source to pinpoint what needs to change."
        case "Repairing confirmed app error": return "The Coding Agent is applying the repair to the affected code."
        case "Rechecking repaired app": return "Running the same app checks on the repaired draft."
        case "Polishing the interface": return "Refining the visual hierarchy without changing the app’s working product model."
        case "Draft recovered": return "Recovered the latest local Forge draft. Nothing was sent or resumed automatically."
        case "Ready to review": return "The generated source is ready for you to try on-device and review."
        case "Generation stopped", "Edit stopped", "Verification stopped": return "The current operation stopped; completed source has been preserved where possible."
        default: return "Working on the current build stage."
        }
    }

    private static func friendlyMessage(for error: Error) -> String {
        if let provider = error as? AIProviderRequestError {
            if let status = provider.statusCode {
                switch status {
                case 401, 403:
                    return "The AI provider rejected the API key or account access. Check your key in Settings, then retry."
                case 404:
                    return "The configured AI endpoint or model was not found. Check the API URL and model name in Settings."
                case 408:
                    return "The AI provider timed out. Your current draft was kept; retry when the connection is stable."
                case 429:
                    if let retryAfter = provider.retryAfter, retryAfter > 0 {
                        return "The AI provider is rate limiting requests. Try again in about \(Int(ceil(retryAfter))) seconds."
                    }
                    return "The AI provider is rate limiting requests. Your current draft was kept; wait a moment and retry."
                case 500...599:
                    return "The AI provider is temporarily unavailable. Your current draft was kept; retry shortly."
                default:
                    break
                }
            }
            let lower = provider.message.lowercased()
            if lower.contains("context") && (lower.contains("length") || lower.contains("token")) {
                return "This request exceeded the model's context limit. Shorten the request or use a model with a larger context window."
            }
            if lower.contains("max_tokens") || lower.contains("max_completion_tokens") {
                return "The model rejected the configured output-token setting. Forge tried its compatibility fallback; check the selected model if this continues."
            }
            return "The AI provider could not complete this step. Your current draft was kept. Open AI Debug for the technical details."
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return "You appear to be offline. Your current draft was kept; reconnect and retry."
            case .timedOut:
                return "The AI request timed out. Your current draft was kept; retry when the connection is stable."
            default:
                return "The network request failed. Your current draft was kept; retry when the connection is stable."
            }
        }
        if error is AIGenerationError {
            return error.localizedDescription
        }
        return "Forge could not complete this step. Your current draft was kept. Open AI Debug for technical details, then retry."
    }

    private static func changeMayNeedIconRefresh(_ change: String) -> Bool {
        let lower = change.lowercased()
        let signals = [
            "app icon", "icon", "logo", "branding", "brand identity",
            "rebrand", "rename the app", "rename app", "app name"
        ]
        return signals.contains { signal in
            let escaped = NSRegularExpression.escapedPattern(for: signal)
            let pattern = #"(?<![\p{L}\p{N}_])"# + escaped + #"(?![\p{L}\p{N}_])"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
            return regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) != nil
        }
    }

    private func publishModelProgress(_ raw: String) {
        let clean = raw.replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != progressNote else { return }
        progressNote = String(clean.prefix(160))
        let event = "AI: \(progressNote)"
        if activity.last != event {
            activity.append(event)
            if activity.count > 40 { activity.removeFirst() }
        }
    }

    func load(existing app: SavedHTMLApp) {
        editingExistingApp = true
        checkpointRequests = []
        checkpointSummaries = []
        iconRefreshAllowed = false
        checkpointExistingAppID = app.id
        originalPrompt = "Maintain and improve the existing HTML app named \(app.name). Preserve its current purpose and working behavior unless the user explicitly asks to change them."
        streamedHTML = app.html
        description = app.summary
        renderedIconData = app.favicon
        let semantic = ForgeSemanticAppModelStore.load(for: app.id)
            ?? ForgeSemanticAppModel.build(html: app.html, purpose: app.summary)
        refinedBrief = "Editing \(app.name) with AI. Existing functionality is the starting point and revisions will be applied as patches.\n" + semantic.summary +
            (ForgeAppManifestStore.load(for: app.id).map { "\n" + $0.planningSummary } ?? "")
        verificationReport = ""
        phase = "Ready for AI edits"
    }

    func skipCurrentStage() {
        guard let skipCurrentOperation else { return }
        skipWasRequested = true
        skipCurrentOperation()
    }

    /// Cancel an optional model call without cancelling the entire Forge run.
    /// If an optional stage is skipped, the caller preserves its safe input.
    private func optionalStage<T: Sendable>(
        _ title: String,
        operation: @escaping () async throws -> T
    ) async throws -> T? {
        skipWasRequested = false
        let worker = Task { try await operation() }
        skippableStage = title
        skipCurrentOperation = { worker.cancel() }
        defer {
            skippableStage = nil
            skipCurrentOperation = nil
        }
        return try await withTaskCancellationHandler {
            do {
                let result = try await worker.value
                return skipWasRequested ? nil : result
            } catch {
                if skipWasRequested { return nil }
                throw error
            }
        } onCancel: {
            worker.cancel()
        }
    }

    /// App checks are optional for the person waiting: Skip keeps the draft as
    /// it is now (including any repair already applied) and marks it unchecked.
    private func runSkippableChecks(_ checks: @escaping () async throws -> Void) async throws {
        let completed: Void? = try await optionalStage("App checks", operation: checks)
        if completed == nil {
            verificationReport = "App checks were skipped. Try every important button before relying on this app."
            draftHasBlockingQA = false
            AIDebugTraceStore.shared.append("FORGE SKIP", "App checks were skipped by the user.")
        }
    }

    func generate(prompt: String, originalUserPrompt: String? = nil, researchReport: String = "", preplanned: AIPlanningResult? = nil, fromVoice: Bool = false, preserveIcon: Bool = false, attachments: [ForgeAttachment]? = nil) async {
        editPulse = ForgeEditPulse()
        let inputs = attachments ?? []
        await ForgeAttachmentContext.$images.withValue(inputs) {
            await generateWithAttachments(prompt: prompt + ForgeAttachment.textContext(inputs),
                originalUserPrompt: originalUserPrompt, researchReport: researchReport,
                preplanned: preplanned, fromVoice: fromVoice, preserveIcon: preserveIcon)
        }
        guard !Task.isCancelled else { return }
        streamedHTML = ForgeAttachment.materialize(streamedHTML, items: inputs)
    }

    private func generateWithAttachments(prompt: String, originalUserPrompt: String? = nil, researchReport: String = "", preplanned: AIPlanningResult? = nil, fromVoice: Bool = false, preserveIcon: Bool = false) async {
        let config = AISettingsStore.configuration
        guard config.isConfigured else { errorMessage = AIGenerationError.notConfigured.localizedDescription; return }
        let savedIconScript = iconScript
        if !preserveIcon {
            editingExistingApp = false
            checkpointExistingAppID = nil
        }
        sourceReadyForChecks = false
        draftHasBlockingQA = false
        resetCheckRetryState()
        iconRefreshAllowed = !preserveIcon
        defer { if preserveIcon { iconScript = savedIconScript } }
        originalPrompt = originalUserPrompt ?? prompt
        runtimeBackendRequired = ForgeBackendContract.requiresBackend(request: originalPrompt, html: "")
        isWorking = true
        errorMessage = nil
        failedPhase = nil
        verificationReport = ""
        do {
            let suppliedResearch = researchReport.trimmingCharacters(in: .whitespacesAndNewlines)
            let improved: String
            if preserveIcon {
                improved = prompt
                lastResearch = suppliedResearch
            } else if !fromVoice && (ForgeRunOptions.quick || AIHTMLAgent.canSkipPreflight(for: originalUserPrompt ?? prompt)) {
                improved = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                refinedBrief = improved
                let semanticCapabilities = ForgeCapabilityPlan.infer(originalPrompt)
                let localCapabilities = Array(Set(
                    AIHTMLAgent.fastPathCapabilityQueries(for: originalPrompt) +
                    semanticCapabilities.researchQueries
                )).sorted()
                let knownAPIs = HTMLAppDeviceAPIResearch.research(queries: localCapabilities)
                lastResearch = [suppliedResearch, knownAPIs].filter { !$0.isEmpty }.joined(separator: "\n\n")
                phase = "Generating live preview"
            } else {
                phase = "Designing the app"
                // Plan the user's intent without inflating planning tokens with
                // the full style mockup. Preserve the raw chosen HTML for CODING.
                let visualReference: String
                if let originalUserPrompt, prompt.hasPrefix(originalUserPrompt) {
                    visualReference = String(prompt.dropFirst(originalUserPrompt.count))
                } else {
                    visualReference = ""
                }
                let planning: AIPlanningResult?
                if let preplanned {
                    planning = preplanned
                    AIDebugTraceStore.shared.append("PREFLIGHT", "Reused prompt planning prepared while choosing a look.")
                } else {
                    planning = try await optionalStage("Prompt improvement") {
                        try await AIHTMLAgent.planPrompt(
                            originalUserPrompt ?? prompt,
                            config: AISettingsStore.configuration(for: .planner),
                            fromVoice: fromVoice
                        )
                    }
                }
                if let planning {
                runtimeBackendRequired = HTMLAppBackendFeature.enabled && (runtimeBackendRequired || planning.backendRequired)
                improved = planning.brief + visualReference
                refinedBrief = improved
                let plan = planning.research

                let capabilityPlan = ForgeCapabilityPlan.infer(originalPrompt)
                let resolvedQueries = Array(Set(plan.deviceQueries + capabilityPlan.researchQueries)).sorted()
                let deviceResearch = HTMLAppDeviceAPIResearch.research(queries: resolvedQueries)
                AIDebugTraceStore.shared.append(
                    "DEVICE API RESEARCH",
                    deviceResearch.isEmpty ? "No internal device capability research was needed." : deviceResearch
                )
                let publicResearch: String
                if suppliedResearch.isEmpty {
                    if plan.isEmpty {
                        phase = "Designing the app"
                    } else if !plan.deviceQueries.isEmpty && !plan.publicQueries.isEmpty {
                        phase = "Checking device and web APIs"
                    } else if !plan.deviceQueries.isEmpty {
                        phase = "Checking device capabilities"
                    } else {
                        phase = "Finding useful public APIs"
                    }
                    let publicQueries = plan.publicQueries.filter { ForgeCurrentPlace.needsExternalResearch(query: $0, for: originalPrompt) }
                    if publicQueries.isEmpty {
                        publicResearch = ""
                    } else {
                        publicResearch = try await optionalStage("API research") {
                            await SafePublicAPIResearch.research(queries: publicQueries)
                        } ?? ""
                    }
                } else {
                    phase = plan.deviceQueries.isEmpty ? "Using web research" : "Checking device capabilities"
                    publicResearch = ""
                }

                lastResearch = [deviceResearch, suppliedResearch, publicResearch]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n\n")
                phase = "Generating live preview"
                } else {
                    improved = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    refinedBrief = improved
                    lastResearch = suppliedResearch
                    phase = "Generating live preview"
                    AIDebugTraceStore.shared.append("FORGE SKIP", "Optional prompt improvement was skipped.")
                }
            }

            lastResearch += "\n\n" + ForgePublicAPICatalog.context(for: originalPrompt)
            let backendLine = HTMLAppBackendFeature.enabled
                ? "BACKEND REQUIREMENT: " + (runtimeBackendRequired ? "A complete runtime v2 source/manifest bundle and connected frontend are mandatory. Do not substitute a local-only demo." : "Use a runtime backend if needed by the actual requested workflow.") + "\n\n"
                : ""
            let generationBrief = """
            \(backendLine)AUTHORITATIVE USER REQUEST (takes precedence over inferred defaults):
            \(prompt)

            IMPLEMENTATION BRIEF (advisory expansion; preserve the request's constraints):
            \(improved)
            \(currentAppInfo.isEmpty ? "" : "\nThe person asked for this new app while using another app.\n" + currentAppInfo)
            \(crossAppContext)
            """

            // Pre-design an icon while the coding model streams. An invalid
            // speculative icon is ignored in favor of the existing repair path.
            let iconWorker: Task<String?, Never>? = (preserveIcon || ForgeRunOptions.quick) ? nil : Task {
                do {
                    return try await AIHTMLAgent.generateIconScript(
                        html: "", originalPrompt: self.originalPrompt,
                        previousScript: "", config: AISettingsStore.configuration(for: .icon)
                    )
                } catch {
                    return nil
                }
            }
            defer { iconWorker?.cancel() }
            let systemPrompt = AIHTMLAgent.systemPrompt(research: lastResearch)
            var full = ""
            var recoveredFromStream: AIGenerationOutput?
            var receivedBytes = 0
            var lastPreviewBytes = 0
            var lastPreviewAt = Date.distantPast
            var lastProgressAt = Date.distantPast
            var lastPublishedByteCount = 0
            var progressTail = ""
            var pulseLines = 0
            var pulseBytes = 0
            var lastPulseAt = Date()
            streamedSection = "css"
            sectionByteCounts = [:]
            editPulse.beginRequest()
            do {
                let stream = try await AIProviderClient.stream(
                    config: config,
                    system: systemPrompt,
                    messages: [("user", generationBrief)]
                )
                for try await piece in stream {
                    try Task.checkCancellation()
                    full += piece
                    receivedBytes += piece.utf8.count
                    pulseBytes += piece.utf8.count
                    pulseLines += ForgeLineDiff.newlineCount(piece)
                    progressTail += piece
                    if progressTail.utf8.count > 12_000 {
                        progressTail = String(progressTail.suffix(8_000))
                    }

                    let now = Date()
                    if now.timeIntervalSince(lastProgressAt) >= 0.2 {
                        editPulse.receive(bytes: pulseBytes, over: now.timeIntervalSince(lastPulseAt), at: now)
                        editPulse.record(.added, count: pulseLines)
                        pulseBytes = 0
                        pulseLines = 0
                        lastPulseAt = now
                        streamedSection = Self.sectionForLatestStream(progressTail, fallback: streamedSection)
                        sectionByteCounts[streamedSection, default: 0] += max(0, receivedBytes - lastPublishedByteCount)
                        lastPublishedByteCount = receivedBytes
                        streamedByteCount = receivedBytes
                        if let note = AIHTMLAgent.streamingProgress(in: progressTail) {
                            publishModelProgress(note)
                        }
                        lastProgressAt = now
                    }

                    // Parsing and reloading a WKWebView on every small chunk made
                    // long generations increasingly expensive. Keep the last good
                    // preview and refresh only at coarse, stable checkpoints.
                    if receivedBytes - lastPreviewBytes >= 30_000,
                       now.timeIntervalSince(lastPreviewAt) >= 2.5 {
                        let partial = AIHTMLAgent.parsePartial(full)
                        if HTMLStreamRepair.isSafeForLivePreview(partial.html) {
                            apply(partial, partial: true)
                            lastPreviewBytes = receivedBytes
                            lastPreviewAt = now
                        }
                    }
                }
                streamedSection = Self.sectionForLatestStream(progressTail, fallback: streamedSection)
                sectionByteCounts[streamedSection, default: 0] += max(0, receivedBytes - lastPublishedByteCount)
                streamedByteCount = receivedBytes
                let partial = AIHTMLAgent.parsePartial(full)
                if HTMLStreamRepair.isSafeForLivePreview(partial.html) {
                    apply(partial, partial: true)
                }
            } catch {
                try Task.checkCancellation()
                if full.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    phase = "Retrying generation without streaming"
                    full = try await AIProviderClient.complete(
                        config: config,
                        system: systemPrompt,
                        messages: [("user", generationBrief)]
                    )
                    apply(AIHTMLAgent.parsePartial(full), partial: true)
                } else {
                    // Preserve useful streamed output. Continue from the cutoff instead
                    // of discarding it and paying for a full non-streaming restart.
                    recoveredFromStream = try await recoverIncompleteGeneration(
                        fullResponse: &full,
                        brief: generationBrief,
                        systemPrompt: systemPrompt,
                        config: config
                    )
                }
            }

            var final = recoveredFromStream ?? AIHTMLAgent.parse(full)
            if final.html.trimmed.isEmpty {
                final = try await recoverIncompleteGeneration(
                    fullResponse: &full,
                    brief: generationBrief,
                    systemPrompt: systemPrompt,
                    config: config
                )
            }
            guard !final.html.trimmed.isEmpty else { throw AIGenerationError.missingHTML }
            apply(final, partial: false)
            collectOtherAppEdits(from: full)
            let modulePlan = AIHTMLAgent.value("htmlapp_modules", in: full)
            if !modulePlan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                phase = "Building app modules"
                streamedHTML = try await ForgeModuleBundle.generate(plan: modulePlan, html: streamedHTML,
                                                                    brief: generationBrief, config: config)
            }
            let finalAssets = await refineGeneratedAssets(final.assetScripts)
            await installGeneratedAssets(finalAssets)
            sourceReadyForChecks = true
            persistCheckpoint()
            var speculativeIconAccepted = false
            if iconScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let candidate = await iconWorker?.value, !candidate.isEmpty,
               AIHTMLAgent.iconQualityIssue(candidate) == nil,
               let rendered = await AIIconRenderer.render(script: candidate) {
                iconScript = candidate
                renderedIconData = rendered
                speculativeIconAccepted = true
                AIDebugTraceStore.shared.append("ICON", "Used an icon generated alongside the app.")
            }
            if !preserveIcon {
                _ = try await optionalStage("App icon") {
                    try await self.ensureValidIcon(
                        config: AISettingsStore.configuration(for: .icon),
                        // Reuse a valid coding-agent draft unless a separate icon artist is selected.
                        forceRegenerate: !ForgeRunOptions.quick && !speculativeIconAccepted && (AISettingsStore.usesSpecialistProvider(for: .icon) ||
                            AISettingsStore.iconModel != AISettingsStore.model)
                    )
                }
            }
            persistCheckpoint()
            try await runSkippableChecks { try await self.verifyAndRepair(config: config) }
            try await ensureRuntimeBackend(config: config)
            try Task.checkCancellation()
            phase = "Ready to review"
            persistCheckpoint()
        } catch is CancellationError {
            failedPhase = phase
            errorMessage = nil
            persistCheckpoint()
            phase = "Generation stopped"
        } catch {
            failedPhase = phase
            AIDebugTraceStore.shared.append("GENERATION ERROR", error.localizedDescription)
            errorMessage = Self.friendlyMessage(for: error)
            persistCheckpoint()
            phase = "Generation stopped"
        }
        isWorking = false
    }

    func revise(change: String, researchReport: String = "", historyContext: String = "", styleInstruction: String? = nil, attachments: [ForgeAttachment]? = nil) async {
        var pulse = ForgeEditPulse()
        pulse.baseLines = max(1, ForgeLineDiff.lineCount(streamedHTML))
        editPulse = pulse
        let inputs = attachments ?? []
        await ForgeAttachmentContext.$images.withValue(inputs) {
            await reviseWithAttachments(change: change + ForgeAttachment.textContext(inputs),
                researchReport: researchReport, historyContext: historyContext, styleInstruction: styleInstruction)
        }
        guard !Task.isCancelled else { return }
        streamedHTML = ForgeAttachment.materialize(streamedHTML, items: inputs)
    }

    private func reviseWithAttachments(change: String, researchReport: String = "", historyContext: String = "", styleInstruction: String? = nil) async {
        guard !streamedHTML.trimmed.isEmpty else { return }
        let config = AISettingsStore.configuration
        guard config.isConfigured else { errorMessage = AIGenerationError.notConfigured.localizedDescription; return }
        lastEditSummary = ""
        lastEditWasComplex = false
        let beforeEditSourceReady = sourceReadyForChecks
        let beforeEditBlockingQA = draftHasBlockingQA
        let beforeEditVerification = verificationReport
        let beforeEditCheckRetries = failedCheckRetries
        let beforeEditContinued = continuedAfterFailedChecks
        resetCheckRetryState()
        sourceReadyForChecks = false
        let beforeEditHTML = streamedHTML
        let editSource = ForgeEditIconContext(beforeEditHTML)
        let beforeEditDescription = description
        let beforeEditIconScript = iconScript
        let beforeEditIcon = renderedIconData
        isWorking = true
        errorMessage = nil
        failedPhase = nil
        verificationReport = ""
        wantsUIPolish = false
        do {
            suppressNextDiff = true
            streamedHTML = editSource.html
            let cleanChange = change.trimmingCharacters(in: .whitespacesAndNewlines)
            var semanticModel = ForgeSemanticAppModel.build(html: streamedHTML, purpose: description)
            if let appID = checkpointExistingAppID,
               let retained = ForgeSemanticAppModelStore.load(for: appID) {
                semanticModel.recentEdits = retained.recentEdits
                if let manifest = ForgeAppManifestStore.load(for: appID) {
                    semanticModel.acceptance = Array(Set(semanticModel.acceptance +
                                                         manifest.acceptanceCriteria)).sorted()
                }
            }
            let editContract = ForgeEditContract.make(
                request: cleanChange, model: semanticModel, taste: ForgeTasteMemory.summary
            )
            lastEditWasComplex = [.behavior, .dataModel, .nativeCapability, .architecture, .bugFix].contains(editContract.scope)
            AIDebugTraceStore.shared.append("SEMANTIC EDIT CONTRACT",
                "Scope: \(editContract.scope.rawValue); targets: \(editContract.targets.joined(separator: ", ")); capability candidates: \(editContract.recommendedCapabilities.joined(separator: ", "))")
            iconRefreshAllowed = Self.changeMayNeedIconRefresh(cleanChange) || renderedIconData == nil
            let suppliedResearch = researchReport.trimmingCharacters(in: .whitespacesAndNewlines)
            let shouldPlanResearch = !suppliedResearch.isEmpty || AIHTMLAgent.needsCapabilityResearch(for: change)
            let plan: AIResearchPlan
            if shouldPlanResearch {
                phase = "Checking APIs for this change"
                plan = try await optionalStage("API check") {
                    try await AIHTMLAgent.planResearch(original: self.originalPrompt, revision: cleanChange, config: AISettingsStore.configuration(for: .planner))
                } ?? AIResearchPlan()
            } else {
                phase = "Preparing focused patch"
                plan = AIResearchPlan()
                AIDebugTraceStore.shared.append(
                    "RESEARCH PLANNER",
                    "Skipped because this edit is local UI/behavior work and does not introduce a new device or web capability."
                )
            }
            // The structured edit interpreter can identify bridge methods
            // even when the optional research planner misses a terse prompt.
            let candidateQueries = Array(Set(plan.deviceQueries +
                editContract.recommendedCapabilities +
                ForgeCapabilityPlan.infer(cleanChange).researchQueries)).sorted()
            let deviceResearch = HTMLAppDeviceAPIResearch.research(queries: candidateQueries)
            AIDebugTraceStore.shared.append(
                "DEVICE API RESEARCH",
                deviceResearch.isEmpty ? "No new internal device capability research was needed for this edit." : deviceResearch
            )
            let publicResearch: String
            if suppliedResearch.isEmpty, !plan.publicQueries.isEmpty {
                let publicQueries = plan.publicQueries.filter { ForgeCurrentPlace.needsExternalResearch(query: $0, for: cleanChange) }
                publicResearch = try await optionalStage("API research") {
                    await SafePublicAPIResearch.research(queries: publicQueries)
                } ?? ""
            } else {
                publicResearch = ""
            }
            let research = [deviceResearch, suppliedResearch, publicResearch, ForgePublicAPICatalog.context(for: cleanChange)]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
            if !research.isEmpty { lastResearch = research }

            phase = "Patching the app"
            // Excerpts save tokens only for purely visual or wording edits.
            // Anything that touches behavior needs the scripts too: a
            // CSS-only excerpt once made a simple settings toggle take 12
            // minutes of failed patches and an impossible full rewrite.
            let permitsFocusedContext = [ForgeEditScope.appearance, .copy].contains(editContract.scope)
                && editContract.interpretationConfidence >= 0.80
                && !Self.editTouchesBehavior(cleanChange)
            let focusedSource = permitsFocusedContext
                ? ForgeFocusedEditContext.make(source: streamedHTML, request: cleanChange,
                                               semanticTargets: editContract.targets) : nil
            let sourceContext = focusedSource ?? "<htmlapp_existing>\n" + streamedHTML + "\n</htmlapp_existing>"
            AIDebugTraceStore.shared.append("EDIT SOURCE CONTEXT",
                focusedSource == nil ? "Full source included for safe patching." :
                    "Explicit selector match: focused excerpts supplied; patch recovery retains complete original.")
            let visualTargetHint = ForgeVisualEditQualityGate.targetHint(
                html: streamedHTML, request: cleanChange
            )
            let user = """
Current app:
\(sourceContext)

\(visualTargetHint)

Semantic app model and preserved invariants:
\(semanticModel.summary)
\(checkpointExistingAppID.flatMap { ForgeAppManifestStore.load(for: $0)?.planningSummary } ?? "")

EDIT IMPLEMENTATION CONTRACT:
\(editContract.implementationBrief)

Requested edit:
\(cleanChange)

\(historyContext)
\(currentAppInfo)
\(crossAppContext)

\(styleInstruction ?? "")
"""
            let response = try await streamedCompletion(
                config: config,
                system: AIHTMLAgent.patchSystemPrompt(research: lastResearch),
                messages: [("user", user)],
                liveKind: .changed
            )
            collectOtherAppEdits(from: response)
            let initialOutput = AIHTMLAgent.parse(ForgeCrossApp.removingOtherAppPatches(response))
            // The edit contract returns a concise one-sentence edit summary.
            // Fall back to a meaningful description of the requested change.
            let concise = AIHTMLAgent.value("edit_summary", in: response)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            lastEditSummary = AIHTMLAgent.shortEditSummary(concise)
            AIDebugTraceStore.shared.append("EDIT SUMMARY", lastEditSummary)
            wantsUIPolish = AIHTMLAgent.editNeedsPolish(response: response, requestedChange: cleanChange)
            let changedSource = initialOutput.patch.isEmpty ? initialOutput.html : initialOutput.patch
            let changedText = changedSource.lowercased()
            streamedSection = changedText.contains("<script") || changedText.contains("javascript")
                ? "script" : (changedText.contains("<style") || changedText.contains("css")
                    ? "css" : "body")
            sectionByteCounts = [streamedSection: changedSource.utf8.count]
            streamedByteCount = response.utf8.count
            AIDebugTraceStore.shared.append("EDIT PATCH VOLUME",
                "Source bytes: \(changedSource.utf8.count); response bytes: \(response.utf8.count); section: \(streamedSection)")
            var output = try await applyEditOutputWithRecovery(
                initialOutput,
                requestedChange: cleanChange,
                config: config
            )
            var acceptance = ForgeEditAcceptance.issues(before: editSource.html, after: streamedHTML, request: cleanChange)
            if acceptance.isEmpty {
                phase = "Checking requested edit"
                let reviewNotes = (try? await ForgeEditOutcomeReview.issues(
                    before: editSource.html, after: streamedHTML,
                    contract: editContract.implementationBrief,
                    config: AISettingsStore.testerConfiguration
                )) ?? []
                if !reviewNotes.isEmpty {
                    // Semantic review is useful guidance, but model judgment is
                    // too subjective to roll back an otherwise valid edit.
                    AIDebugTraceStore.shared.append("EDIT OUTCOME ADVISORY",
                        reviewNotes.joined(separator: "\n"))
                    verificationReport = "Edit applied. Review note: " +
                        reviewNotes.joined(separator: " ")
                }
            }
            if !acceptance.isEmpty {
                phase = "Repairing incomplete edit"
                streamedHTML = editSource.html
                let retry = try await streamedCompletion(
                    config: config, system: AIHTMLAgent.patchSystemPrompt(research: lastResearch),
                    messages: [("user", """
                    The prior edit FAILED acceptance. Do not repeat it or claim success.
                    \(acceptance.joined(separator: "\n"))
                    \(editContract.implementationBrief)
                    ORIGINAL SOURCE (patch against this):
                    <htmlapp_existing>\(editSource.html)</htmlapp_existing>
                    Return an effective patch implementing the requested behavior.
                    """)], maxTokens: 16000, liveKind: .changed)
                output = try await applyEditOutputWithRecovery(AIHTMLAgent.parse(retry), requestedChange: cleanChange, config: config)
                lastEditSummary = AIHTMLAgent.shortEditSummary(AIHTMLAgent.value("edit_summary", in: retry))
                let outcomeIssues = (try? await ForgeEditOutcomeReview.issues(
                    before: editSource.html, after: streamedHTML,
                    contract: editContract.implementationBrief,
                    config: AISettingsStore.testerConfiguration
                )) ?? []
                if !outcomeIssues.isEmpty {
                    AIDebugTraceStore.shared.append("EDIT REPAIR ADVISORY",
                        outcomeIssues.joined(separator: "\n"))
                }
                guard ForgeEditAcceptance.issues(before: editSource.html, after: streamedHTML, request: cleanChange).isEmpty else {
                    throw AIGenerationError.invalidPatch
                }
            }
            if let issue = ForgeVisualEditQualityGate.issue(
                before: beforeEditHTML, after: streamedHTML, request: cleanChange
            ) {
                // Visual heuristics can catch suspicious layouts, but they do
                // not have enough context to reject a user's usable edit.
                AIDebugTraceStore.shared.append("VISUAL EDIT ADVISORY", issue)
                verificationReport = "Edit applied with a visual QA note: " + issue
            }
            let dataSafety = ForgeEditSafetyGate.violations(
                before: beforeEditHTML, after: streamedHTML, request: cleanChange
            )
            if !dataSafety.isEmpty {
                let details = dataSafety.map(\.description).joined(separator: "\n")
                AIDebugTraceStore.shared.append("EDIT DATA PRESERVATION", details)
                let strictDataScopes: Set<ForgeEditScope> = [.appearance, .copy, .accessibility, .screenLayout]
                if strictDataScopes.contains(editContract.scope) {
                    throw AIGenerationError.invalidPatch
                }
                verificationReport = "Edit applied with a data-preservation note: " + details
            }
            if !output.description.isEmpty { description = output.description }
            if iconRefreshAllowed, !output.iconScript.isEmpty { iconScript = output.iconScript }
            if !output.refinedBrief.isEmpty { refinedBrief = output.refinedBrief }
            let revisedAssets = await refineGeneratedAssets(output.assetScripts)
            await installGeneratedAssets(revisedAssets)

            if iconRefreshAllowed && (!output.iconScript.isEmpty || renderedIconData == nil) {
                try await ensureValidIcon(
                    config: AISettingsStore.configuration(for: .icon),
                    forceRegenerate: false
                )
            } else if editingExistingApp {
                AIDebugTraceStore.shared.append("ICON", "Preserved the existing app icon because this edit did not request an icon or identity change.")
            }
            let reviewedEditHTML = streamedHTML
            sourceReadyForChecks = true
            persistCheckpoint()
            try await runSkippableChecks { try await self.verifyAndRepair(config: config, editRequest: cleanChange, beforeEdit: beforeEditHTML) }
            try await ensureRuntimeBackend(config: config, request: originalPrompt + "\n" + cleanChange)
            if streamedHTML != reviewedEditHTML {
                let outcomeIssues = (try? await ForgeEditOutcomeReview.issues(
                    before: editSource.html, after: streamedHTML,
                    contract: editContract.implementationBrief,
                    config: AISettingsStore.testerConfiguration
                )) ?? []
                if !outcomeIssues.isEmpty {
                    AIDebugTraceStore.shared.append("POST-QA EDIT ADVISORY",
                        outcomeIssues.joined(separator: "\n"))
                }
            }
            // The verification repair may also edit HTML; protect the final
            // artifact after that pass, not only the first patch candidate.
            let finalSafety = ForgeEditSafetyGate.violations(
                before: beforeEditHTML, after: streamedHTML, request: cleanChange
            )
            if !finalSafety.isEmpty {
                let details = finalSafety.map(\.description).joined(separator: "\n")
                AIDebugTraceStore.shared.append("POST-REPAIR DATA PRESERVATION", details)
                let strictDataScopes: Set<ForgeEditScope> = [.appearance, .copy, .accessibility, .screenLayout]
                if strictDataScopes.contains(editContract.scope) {
                    throw AIGenerationError.invalidPatch
                }
                verificationReport = "Edit applied with a data-preservation note: " + details
            }
            if let issue = ForgeVisualEditQualityGate.issue(
                before: beforeEditHTML, after: streamedHTML, request: cleanChange
            ) {
                AIDebugTraceStore.shared.append("POST-REPAIR VISUAL QA ADVISORY", issue)
                verificationReport = "Edit applied with a visual QA note: " + issue
            }
            guard ForgeEditAcceptance.issues(before: editSource.html, after: streamedHTML, request: cleanChange).isEmpty else {
                throw AIGenerationError.invalidPatch
            }
            try Task.checkCancellation()
            suppressNextDiff = true
            streamedHTML = editSource.restoringIcons(in: streamedHTML)
            phase = "Ready to review"
            persistCheckpoint()
        } catch is CancellationError {
            failedPhase = phase
            sourceReadyForChecks = beforeEditSourceReady
            draftHasBlockingQA = beforeEditBlockingQA
            verificationReport = beforeEditVerification
            failedCheckRetries = beforeEditCheckRetries
            continuedAfterFailedChecks = beforeEditContinued
            streamedHTML = beforeEditHTML
            description = beforeEditDescription
            iconScript = beforeEditIconScript
            renderedIconData = beforeEditIcon
            errorMessage = nil
            AIDebugTraceStore.shared.append("EDIT ROLLBACK", "Canceled edit restored previous working draft.")
            persistCheckpoint()
            phase = "Edit stopped"
        } catch {
            failedPhase = phase
            sourceReadyForChecks = beforeEditSourceReady
            draftHasBlockingQA = beforeEditBlockingQA
            verificationReport = beforeEditVerification
            failedCheckRetries = beforeEditCheckRetries
            continuedAfterFailedChecks = beforeEditContinued
            streamedHTML = beforeEditHTML
            description = beforeEditDescription
            iconScript = beforeEditIconScript
            renderedIconData = beforeEditIcon
            AIDebugTraceStore.shared.append("EDIT ERROR", error.localizedDescription)
            AIDebugTraceStore.shared.append("EDIT ROLLBACK", "Restored previous HTML (\(beforeEditHTML.utf8.count) bytes) without changing saved app.")
            errorMessage = Self.friendlyMessage(for: error)
            persistCheckpoint()
            phase = "Edit stopped"
        }
        isWorking = false
    }

    private func applyEditOutputWithRecovery(
        _ initialOutput: AIGenerationOutput,
        requestedChange: String,
        config: AIProviderConfiguration
    ) async throws -> AIGenerationOutput {
        func apply(_ output: AIGenerationOutput) -> HTMLPatchApplication {
            if !output.patch.trimmed.isEmpty {
                return HTMLPatchApplier.applyDetailed(output.patch, to: streamedHTML)
            }
            if !output.html.trimmed.isEmpty {
                return HTMLPatchApplication(html: output.html, failureReason: nil, contextSnippet: "")
            }
            return HTMLPatchApplication(
                html: nil,
                failureReason: "The model returned neither a patch nor a replacement HTML document.",
                contextSnippet: String(streamedHTML.prefix(2200))
            )
        }

        var output = initialOutput
        var application = apply(output)
        if let html = application.html {
            streamedHTML = html
            return output
        }

        let firstFailure = application.failureReason ?? "The patch could not be applied safely."
        AIDebugTraceStore.shared.append("PATCH RECOVERY", firstFailure)

        phase = "Repairing AI output"
        // Always show the complete source on retry: the first request may have
        // used excerpts that lacked the code the change needs.
        let fullSource = streamedHTML.utf8.count <= 600_000
        let sourceBlock = fullSource
            ? "COMPLETE CURRENT SOURCE:\n<htmlapp_existing>\n\(streamedHTML)\n</htmlapp_existing>"
            : "RELEVANT CURRENT SOURCE:\n<source_snippet>\n\(application.contextSnippet)\n</source_snippet>"
        func retryPrompt(failure: String, failedPatch: String, final: Bool) -> String {
            """
The previous answer could not be applied.

FAILURE:
\(failure)

\(sourceBlock)

FAILED ANSWER:
<htmlapp_patch>
\(String(failedPatch.prefix(6_000)))
</htmlapp_patch>

REQUESTED CHANGE:
\(requestedChange)

You now have \(fullSource ? "the complete source, including every script, handler and storage call" : "the relevant source"). Implement the change now; do not ask for more code and do not explain instead of patching. Return one <htmlapp_patch> whose SEARCH blocks are copied character for character from the source above and each match exactly once. \(final ? "Use as few, small blocks as possible: one block per place that changes. " : "")No Markdown fences. Don't change unrelated behavior.
"""
        }
        let retryResponse = try await streamedCompletion(
            config: config,
            system: AIHTMLAgent.patchSystemPrompt(research: lastResearch),
            messages: [("user", retryPrompt(failure: firstFailure, failedPatch: output.patch, final: false))],
            maxTokens: 12_000,
            liveKind: .changed
        )
        output = AIHTMLAgent.parse(retryResponse)
        application = apply(output)
        if let html = application.html {
            streamedHTML = html
            return output
        }

        let secondFailure = application.failureReason ?? "The corrected patch still could not be applied safely."
        // Rewriting a large app as one response exceeds provider output
        // limits and can take many minutes. Only small apps get a full
        // replacement; larger ones get one last patch attempt.
        guard streamedHTML.utf8.count <= Self.fullReplacementLimit else {
            AIDebugTraceStore.shared.append("PATCH FINAL ATTEMPT", secondFailure)
            phase = "Repairing AI output"
            let finalResponse = try await streamedCompletion(
                config: config,
                system: AIHTMLAgent.patchSystemPrompt(research: lastResearch),
                messages: [("user", retryPrompt(failure: secondFailure, failedPatch: output.patch, final: true))],
                maxTokens: 12_000,
                liveKind: .changed
            )
            output = AIHTMLAgent.parse(finalResponse)
            application = apply(output)
            if let html = application.html {
                streamedHTML = html
                return output
            }
            AIDebugTraceStore.shared.append("PATCH GAVE UP", application.failureReason ?? "No applicable patch.")
            throw AIGenerationError.invalidPatch
        }
        AIDebugTraceStore.shared.append("PATCH FULL REPLACEMENT", secondFailure)

        phase = "Repairing incomplete output"
        let replacementUser = """
Two focused patch attempts failed, so return a complete replacement document for this existing app.

CURRENT APP:
<htmlapp_existing>
\(streamedHTML)
</htmlapp_existing>

REQUESTED CHANGE:
\(requestedChange)

LAST PATCH FAILURE:
\(secondFailure)

Preserve all unrelated features, storage keys, APIs, navigation, data schemas, permissions, widgets/background definitions, and working behavior. Apply only the requested change. Return the normal HTMLApp response format with one complete <htmlapp_code> document and no Markdown fences.
"""
        let replacementResponse = try await streamedCompletion(
            config: config,
            system: AIHTMLAgent.systemPrompt(research: lastResearch),
            messages: [("user", replacementUser)],
            maxTokens: 32000,
            liveKind: .changed
        )
        let replacementOutput = AIHTMLAgent.parse(replacementResponse)
        guard !replacementOutput.html.trimmed.isEmpty else { throw AIGenerationError.invalidPatch }
        streamedHTML = replacementOutput.html
        return replacementOutput
    }

    /// Largest app (bytes) Forge will ask the AI to rewrite in one response.
    static let fullReplacementLimit = 60_000

    /// Edits that change logic, settings or data, not just looks or wording.
    static func editTouchesBehavior(_ request: String) -> Bool {
        let lower = request.lowercased()
        let words = ["toggle", "setting", "option", "save", "store", "remember", "round", "calculat", "logic",
                     "when ", "if ", "after ", "before ", "button that", "timer", "notif", "remind", "sync",
                     "filter", "sort", "search", "clock", "count", "total", "track", "add a feature", "feature",
                     "should ", "make it so", "let me", "allow", "import", "export", "widget", "live activit",
                     "data", "record", "history", "streak", "score", "level", "payment", "pay ", "schedule"]
        return words.contains { lower.contains($0) }
    }

    func beginDraft(prompt: String) {
        editingExistingApp = false
        checkpointExistingAppID = nil
        originalPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        sourceReadyForChecks = false
        pendingCheckpointEdit = nil
        resetCheckRetryState()
        latestPartialHTML = ""
        generationStartedAt = Date()
        persistCheckpoint()
    }

    func persistCheckpoint() {
        let checkpointHTML = latestPartialHTML.isEmpty ? streamedHTML : latestPartialHTML
        guard !originalPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        ForgeDraftCheckpointStore.save(
            ForgeDraftCheckpoint(
                startedAt: generationStartedAt,
                savedAt: Date(),
                originalPrompt: originalPrompt,
                refinedBrief: refinedBrief,
                research: lastResearch,
                html: checkpointHTML,
                description: description,
                iconScript: iconScript,
                phase: phase,
                existingAppID: checkpointExistingAppID,
                streamedByteCount: streamedByteCount,
                backendRequired: runtimeBackendRequired,
                verification: verificationReport,
                editSummary: lastEditSummary,
                appliedRequests: checkpointRequests,
                appliedSummaries: checkpointSummaries,
                sourceReadyForChecks: sourceReadyForChecks && latestPartialHTML.isEmpty,
                pendingEdit: pendingCheckpointEdit,
                blockingQA: draftHasBlockingQA,
                failedCheckRetries: failedCheckRetries,
                continuedAfterFailedChecks: continuedAfterFailedChecks
            )
        )
    }

    func restore(checkpoint: ForgeDraftCheckpoint, existingIcon: Data? = nil) {
        checkpointExistingAppID = checkpoint.existingAppID
        editingExistingApp = checkpoint.existingAppID != nil
        generationStartedAt = checkpoint.startedAt ?? checkpoint.savedAt
        originalPrompt = checkpoint.originalPrompt
        runtimeBackendRequired = HTMLAppBackendFeature.enabled && (checkpoint.backendRequired ?? ForgeBackendContract.requiresBackend(request: checkpoint.originalPrompt, html: checkpoint.html))
        refinedBrief = checkpoint.refinedBrief
        lastResearch = checkpoint.research
        streamedHTML = checkpoint.html
        latestPartialHTML = ""
        description = checkpoint.description
        iconScript = checkpoint.iconScript
        renderedIconData = existingIcon
        streamedByteCount = checkpoint.streamedByteCount
        verificationReport = checkpoint.verification ?? ""
        lastEditSummary = checkpoint.editSummary ?? ""
        checkpointRequests = checkpoint.appliedRequests ?? []
        checkpointSummaries = checkpoint.appliedSummaries ?? []
        sourceReadyForChecks = checkpoint.sourceReadyForChecks == true || checkpoint.phase == "Background result received"
        pendingCheckpointEdit = checkpoint.pendingEdit
        draftHasBlockingQA = checkpoint.blockingQA == true
        failedCheckRetries = checkpoint.failedCheckRetries ?? 0
        continuedAfterFailedChecks = checkpoint.continuedAfterFailedChecks == true
        errorMessage = nil
        failedPhase = nil
        isWorking = false
        if continuedAfterFailedChecks {
            phase = "Continuing with unresolved checks"
        } else if failedCheckRetries > 0 {
            phase = "Verification stopped"
        } else {
            phase = "Draft recovered"
        }
    }

    private func resetCheckRetryState() {
        failedCheckRetries = 0
        continuedAfterFailedChecks = false
    }

    func continueAfterFailedChecks() {
        guard canContinueAfterFailedChecks else { return }
        continuedAfterFailedChecks = true
        errorMessage = nil
        phase = "Continuing with unresolved checks"
        persistCheckpoint()
    }

    func clearCheckpoint() {
        ForgeDraftCheckpointStore.clear()
    }

    func keepCurrentPartialDraft() {
        if !latestPartialHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            streamedHTML = latestPartialHTML
            latestPartialHTML = ""
        }
        persistCheckpoint()
    }

    func showTutorialExample(_ html: String) {
        // Onboarding must not overwrite a recoverable real generation checkpoint.
        streamedHTML = html
        isWorking = false
        phase = "Ready to review — practice calculator"
        errorMessage = nil
    }

    func acceptExternalHTML(_ html: String) {
        if streamedHTML != html { resetCheckRetryState() }
        streamedHTML = html
        draftHasBlockingQA = false
        verificationReport = ""
        persistCheckpoint()
    }

    func verifyCurrent(omitIcon: Bool = false, retryingChecks: Bool = false) async {
        guard !isWorking, !Task.isCancelled else { return }
        guard !streamedHTML.trimmed.isEmpty else {
            errorMessage = AIGenerationError.missingHTML.localizedDescription
            return
        }

        let config = AISettingsStore.configuration
        isWorking = true
        errorMessage = nil
        failedPhase = nil
        if retryingChecks {
            AIDebugTraceStore.shared.begin(originalPrompt: originalPrompt, config: config)
            phase = "Retrying app checks"
        }
        defer {
            isWorking = false
            if retryingChecks {
                let outcome = errorMessage.map { "Failed: " + $0 } ?? phase
                AIDebugTraceStore.shared.finish(outcome: outcome)
            }
        }
        do {
            if !retryingChecks && !omitIcon && !editingExistingApp {
                try await ensureValidIcon(config: config)
            }
            try await verifyAndRepair(config: config, forceChecks: retryingChecks)
            if retryingChecks && !omitIcon && !editingExistingApp && renderedIconData == nil {
                try await ensureValidIcon(config: config)
            }
            try await ensureRuntimeBackend(config: config)
            try Task.checkCancellation()
            resetCheckRetryState()
            phase = "Ready to review"
            persistCheckpoint()
        } catch is CancellationError {
            failedPhase = phase
            errorMessage = nil
            phase = "Verification stopped"
            persistCheckpoint()
        } catch {
            if retryingChecks, !Task.isCancelled {
                failedCheckRetries = min(2, failedCheckRetries + 1)
            }
            failedPhase = phase
            AIDebugTraceStore.shared.append("VERIFICATION ERROR", error.localizedDescription)
            errorMessage = Self.friendlyMessage(for: error)
            phase = "Verification stopped"
            persistCheckpoint()
        }
    }

    private func recoverIncompleteGeneration(
        fullResponse: inout String,
        brief: String,
        systemPrompt: String,
        config: AIProviderConfiguration
    ) async throws -> AIGenerationOutput {
        var partial = AIHTMLAgent.parsePartial(fullResponse)
        guard !partial.html.trimmed.isEmpty else {
            phase = "Repairing AI output"
            let prompt = AIHTMLAgent.recoveryPrompt(response: fullResponse, brief: brief, research: lastResearch)
            let repaired = try await streamedCompletion(config: config, system: prompt.system,
                                                        messages: [("user", prompt.user)], liveKind: .changed)
            return AIHTMLAgent.parse(repaired)
        }

        for _ in 0..<2 {
            phase = "Continuing unfinished generation"
            let continuation = try await streamedCompletion(
                config: config,
                acceptPartial: true,
                system: systemPrompt,
                messages: [
                    ("user", brief),
                    ("assistant", fullResponse),
                    ("user", """
Your previous response was cut off before the HTMLApp output was complete. Continue exactly from the character where you stopped. Do not restart, repeat earlier sections, or wrap the continuation in Markdown. Finish the remaining HTML/CSS/JavaScript and close </htmlapp_code>.
""")
                ]
            )
            guard !continuation.trimmed.isEmpty else { break }
            fullResponse += continuation
            partial = AIHTMLAgent.parsePartial(fullResponse)
            apply(partial, partial: true)
            let parsed = AIHTMLAgent.parse(fullResponse)
            if !parsed.html.trimmed.isEmpty { return parsed }
        }

        phase = "Repairing incomplete output"
        let prompt = AIHTMLAgent.recoveryPrompt(response: fullResponse, brief: brief, research: lastResearch)
        let repaired = try await streamedCompletion(config: config, system: prompt.system,
                                                    messages: [("user", prompt.user)], liveKind: .changed)
        let parsed = AIHTMLAgent.parse(repaired)
        if !parsed.html.trimmed.isEmpty { return parsed }
        // Last resort: close any open tags in the streamed draft so the user
        // keeps a working preview instead of losing the whole run.
        let closed = HTMLStreamRepair.previewDocument(partial.html)
        if closed.count > 2_000, closed.range(of: "</html>", options: .caseInsensitive) != nil {
            AIDebugTraceStore.shared.append("RECOVERY FALLBACK", "Recovery returned no HTML; kept the closed partial draft.")
            var fallback = partial
            fallback.html = closed
            return fallback
        }
        throw AIGenerationError.missingHTML
    }

    private func ensureValidIcon(
        config: AIProviderConfiguration,
        forceRegenerate: Bool = false
    ) async throws {
        phase = iconScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Generating app icon" : "Checking app icon"

        var candidate = iconScript.trimmingCharacters(in: .whitespacesAndNewlines)
        var repairReason: String?
        var lastError: Error?

        if forceRegenerate {
            phase = "Designing final app icon"
            do {
                let designed = try await AIHTMLAgent.generateIconScript(
                    html: streamedHTML,
                    originalPrompt: originalPrompt,
                    previousScript: candidate,
                    repairReason: "Create the final original icon for this product. Preserve a strong silhouette while welcoming layered detail, dimensional composition, and a fresh palette. Reject repetitive flat ticks/discs and default green templates.",
                    config: config
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                if !designed.isEmpty { candidate = designed }
            } catch {
                lastError = error
                AIDebugTraceStore.shared.append("ICON ARTIST", "The dedicated icon pass failed; validating the coding-agent draft instead. \(error.localizedDescription)")
            }
        }

        for attempt in 0..<2 {
            if !candidate.isEmpty {
                if let rendered = await AIIconRenderer.render(script: candidate) {
                    if let qualityIssue = AIHTMLAgent.iconQualityIssue(candidate) {
                        repairReason = qualityIssue
                        AIDebugTraceStore.shared.append("ICON QUALITY", "Attempt \(attempt + 1) rendered, but was rejected: \(qualityIssue)")
                    } else {
                        iconScript = candidate
                        renderedIconData = rendered
                        AIDebugTraceStore.shared.append("ICON RENDER", "Rendered and passed icon-quality checks on attempt \(attempt + 1).")
                        return
                    }
                } else {
                    repairReason = "The previous icon script did not render successfully in HTMLApp. Repair or replace it using only the supported icon commands."
                    AIDebugTraceStore.shared.append("ICON RENDER", "Local render failed on attempt \(attempt + 1). Asking the AI to repair the script.")
                }
            }

            phase = candidate.isEmpty ? "Generating app icon" : "Repairing app icon"
            guard config.isConfigured else { throw AIGenerationError.notConfigured }
            do {
                candidate = try await AIHTMLAgent.generateIconScript(
                    html: streamedHTML,
                    originalPrompt: originalPrompt,
                    previousScript: candidate,
                    repairReason: repairReason,
                    config: config
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.isEmpty {
                    repairReason = "The previous response omitted the mandatory <icon_script>. Return a complete replacement icon script."
                }
            } catch {
                lastError = error
                repairReason = "The previous icon-generation request failed: \(error.localizedDescription). Return only a compact valid icon script."
                AIDebugTraceStore.shared.append("ICON GENERATION RETRY", "Attempt \(attempt + 1) failed: \(error.localizedDescription)")
            }
        }

        if !candidate.isEmpty, let rendered = await AIIconRenderer.render(script: candidate) {
            iconScript = candidate
            renderedIconData = rendered
            AIDebugTraceStore.shared.append("ICON RENDER", "Rendered locally after the final repair attempt.")
            return
        }

        let fallback = AIHTMLAgent.fallbackIconScript(html: streamedHTML, originalPrompt: originalPrompt)
        if let rendered = await AIIconRenderer.render(script: fallback) {
            iconScript = fallback
            renderedIconData = rendered
            AIDebugTraceStore.shared.append("ICON FALLBACK", "The provider could not produce a usable icon, so HTMLApp created a local purpose-aware fallback instead of blocking the app.")
            return
        }

        AIDebugTraceStore.shared.append(
            "ICON FALLBACK",
            lastError.map { "Icon generation failed and the local script fallback did not render: \($0.localizedDescription). Saving remains available; HTMLApp will derive a local icon from the document." }
                ?? "The local icon fallback did not render. Saving remains available; HTMLApp will derive a local icon from the document."
        )
        iconScript = ""
        renderedIconData = nil
        return
    }

    /// Deterministic red flags that the actual requested workflow is missing.
    /// These source checks can identify missing code paths, but cannot verify
    /// live network or location results.
    private static func coreWorkflowWarnings(prompt: String, html: String) -> [String] {
        let goal = prompt.lowercased()
        let code = html.lowercased()
        var warnings: [String] = []
        if ForgeCurrentPlace.query(in: prompt) != nil {
            if !code.contains("getcurrentposition") && !code.contains("watchposition") {
                warnings.append("Current venue: use foreground device geolocation so the user does not need to enter their current position.")
            }
            if !code.contains("nearbyplaces") && !code.contains("forge.confirmedvenue") {
                warnings.append("Current venue: resolve the nearby venue with HTMLAppNative.map.nearbyPlaces and confirm a candidate; keep manual search as a fallback.")
            }
            if ForgeCurrentPlace.requestsDrivingETA(prompt) && !code.contains("drivingeta") {
                warnings.append("Current venue: use HTMLAppNative.map.drivingETA from the live position to the confirmed venue.")
            }
        }
        if ForgeCurrentPlace.requestsWalkingRoute(prompt) {
            let hasNativeRoute = code.range(of: #"\.walkingroute\s*\(|['"]map\.walkingroute['"]"#, options: .regularExpression) != nil
            let hasExternalRoute = code.contains("fetch(") && (code.contains("/routing") || code.contains("foot-walking"))
            if !hasNativeRoute && !hasExternalRoute {
                warnings.append("Walking route: implement the requested in-app route steps, distance and minutes using HTMLAppNative.map.walkingRoute. A straight-line distance or Apple Maps handoff alone does not meet the request.")
            } else if hasNativeRoute &&
                        !(code.contains("distancemeters") && code.contains("expectedtraveltimeseconds") &&
                          code.contains("steps") && code.contains("instructions")) {
                warnings.append("Walking route: display the route's distanceMeters, expectedTravelTimeSeconds and step instructions in the app.")
            }
        }
        if ForgeCurrentPlace.requestsNearbyDiscovery(prompt) && !code.contains("nearbyplaces") && !code.contains("fetch(") && !code.contains("network.request") {
            warnings.append("Nearby search: the requested results need real category lookups using HTMLAppNative.map.nearbyPlaces.")
        }
        let routeIntent = (goal.contains("nearest") || goal.contains("nearby")) &&
            (goal.contains("direction") || goal.contains("route"))
        if routeIntent {
            if !code.contains("getcurrentposition") && !code.contains("watchposition") {
                warnings.append("Core workflow: no foreground location request was found.")
            }
            if !code.contains("fetch(") && !code.contains("maps.apple.com") && !code.contains("nearbyplaces") {
                warnings.append("Core workflow: no real nearby-search or map handoff data path was found.")
            }
            if !code.contains("route/v1") && !code.contains("directions") && !code.contains("mapkit") && !code.contains("drivingeta") {
                warnings.append("Core workflow: no driving route or directions implementation was found.")
            }
            if !code.contains("miles") && !code.contains("distance") {
                warnings.append("Core workflow: requested distance display is missing.")
            }
        }
        // A GPS fix supplies coordinates, not a postal address or road limits.
        // Check that generated location apps use a real lookup API rather than
        // treating those values as implicit geolocation properties.
        if (goal.contains("street address") || goal.contains("current address") ||
            goal.contains("my address") || goal.contains("street name")) &&
            !code.contains("reversegeocode") && !code.contains("geocod") &&
            !code.contains("nominatim") {
            warnings.append("Core workflow: address display requires a geocoding lookup after a GPS fix; GPS alone does not contain a street address.")
        }
        if (goal.contains("speed limit") || goal.contains("posted limit")) &&
            !code.contains("roadspeedlimit") && !code.contains("maxspeed") &&
            !code.contains("speedlimit") && !code.contains("overpass") {
            warnings.append("Core workflow: road speed limits require a mapped road-data provider, not GPS speed.")
        }
        let networkOrLocation = code.contains("fetch(") ||
            code.contains("getcurrentposition") || code.contains("watchposition")
        if networkOrLocation && !code.contains("loading") &&
            !code.contains("finding") && !code.contains("calculating") &&
            !code.contains("progress") {
            warnings.append("Loading UX: no meaningful async loading status found.")
        }
        if networkOrLocation && !code.contains("finally") {
            warnings.append("Loading UX: async cleanup path is missing; a failed request could leave the app busy.")
        }
        return warnings
    }

    private func ensureRuntimeBackend(config: AIProviderConfiguration, request: String? = nil) async throws {
        let intent = request ?? originalPrompt
        for attempt in 0...2 {
            let issues = ForgeBackendContract.issues(request: intent, html: streamedHTML, required: runtimeBackendRequired) + ForgeWidgetTimeContract.issues(request: intent, html: streamedHTML)
            guard !issues.isEmpty else { return }
            guard attempt < 2 else {
                throw HTMLAppBackendError(message: "The requested runtime feature is incomplete. " + issues.joined(separator: " "), status: 422)
            }
            try Task.checkCancellation()
            guard config.isConfigured else { throw AIGenerationError.notConfigured }
            phase = ForgeBackendContract.requiresBackend(request: intent, html: streamedHTML) ? "Building the backend" : "Building widget updates"
            AIDebugTraceStore.shared.append("BACKEND COMPLETENESS", issues.joined(separator: "\n"))
            let icon = ForgeEditIconContext(streamedHTML)
            let response = try await AIProviderClient.complete(config: config,
                system: AIHTMLAgent.patchSystemPrompt(research: lastResearch),
                messages: [("user", """
                \(HTMLAppBackendFeature.enabled ? "Complete the requested runtime and widget workflow, including any required runtime bundle and matching frontend." : "Repair only the documented widget/time workflow.")
                Preserve the current app identity, stored data and working UI.
                Authoritative request: \(intent)
                Blocking issues: \(issues.joined(separator: "\n"))
                Return a working patch or complete htmlapp_code.
                Current source:
                \(icon.html)
                """)])
            let patch = AIHTMLAgent.patch(from: response)
            if !patch.trimmed.isEmpty, let html = HTMLPatchApplier.apply(patch, to: icon.html) {
                streamedHTML = icon.restoringIcons(in: html)
            } else {
                let output = AIHTMLAgent.parse(response)
                guard !output.html.trimmed.isEmpty else { throw HTMLAppBackendError(message: "Forge did not return an applicable backend repair.", status: 422) }
                streamedHTML = icon.restoringIcons(in: output.html)
            }
            persistCheckpoint()
        }
    }

    private func verifyAndRepair(config: AIProviderConfiguration, editRequest: String? = nil, beforeEdit: String? = nil, forceChecks: Bool = false) async throws {
        try Task.checkCancellation()
        streamedHTML = ForgeAttachment.materialize(streamedHTML, items: ForgeAttachmentContext.images)
        try await ensureRuntimeBackend(config: config)
        phase = "Running app checks"
        let previousFailure = draftHasBlockingQA ? String(verificationReport.prefix(1200)) : ""
        qaRepairResponseBytes = 0

        let normalized = HTMLQualityChecks.normalizeDocument(streamedHTML)
        if normalized != streamedHTML {
            streamedHTML = normalized
            AIDebugTraceStore.shared.append("LOCAL AUTOFIX", "Normalized document metadata or closed a complete HTML root without using AI.")
        }
        let original = streamedHTML
        var testMode = ForgeTestMode.selected
        let legacyFixture = beforeEdit.flatMap(HTMLRuntimeVerifier.legacyStorageFixture)
            ?? HTMLRuntimeVerifier.legacyStorageFixture(original)
        let priorWorkflows = beforeEdit.map(HTMLRuntimeVerifier.workflowFixtures) ?? []
        let previousWorkflows = priorWorkflows.isEmpty ? HTMLRuntimeVerifier.workflowFixtures(original) : priorWorkflows
        if testMode == .fast, editRequest != nil, lastEditWasComplex { testMode = .balanced }
        if forceChecks && testMode == .skip { testMode = .fast }
        if testMode == .skip {
            draftHasBlockingQA = false
            let warnings = HTMLQualityChecks.issues(in: original) + Self.coreWorkflowWarnings(prompt: originalPrompt, html: original)
            verificationReport = "Tests skipped at your request. App behavior and buttons have NOT been verified. " + warnings.joined(separator: " ")
            AIDebugTraceStore.shared.append("QA SKIPPED", verificationReport)
            return
        }

        let request = editRequest.map { originalPrompt + "\n" + $0 } ?? originalPrompt
        var initial = await appCheckFindings(in: original, mode: testMode, request: request, legacyFixture: legacyFixture, previousWorkflows: previousWorkflows)
        try Task.checkCancellation()
        if !initial.blocking.isEmpty {
            // Runtime findings can be flaky (timers, animations, slow first
            // layout). Run once more and keep only what reproduces, so a
            // working app isn't reported as broken.
            phase = "Double-checking app checks"
            let confirm = await appCheckFindings(in: original, mode: testMode, request: request, legacyFixture: legacyFixture, previousWorkflows: previousWorkflows)
            try Task.checkCancellation()
            let reproduced = Set(confirm.blocking.map(Self.issueKey))
            let flaky = initial.blocking.filter { !reproduced.contains(Self.issueKey($0)) }
            if !flaky.isEmpty {
                AIDebugTraceStore.shared.append("QA CONFIRMATION", "Not reproduced on a second run, so not treated as failures:\n" + flaky.joined(separator: "\n"))
                initial = (initial.blocking.filter { reproduced.contains(Self.issueKey($0)) }, initial.advisory)
            }
        }
        if !initial.blocking.isEmpty, let beforeEdit, beforeEdit != original {
            // For edits, only problems the edit introduced count. Checks that
            // the unedited app fails too (a PIN lock screen hiding records, a
            // flow the test can't reach) are not the edit's fault.
            phase = "Comparing with the previous version"
            let baseline = await appCheckFindings(in: beforeEdit, mode: testMode, request: request, legacyFixture: legacyFixture, previousWorkflows: previousWorkflows)
            try Task.checkCancellation()
            let baselineKeys = Set(baseline.blocking.map(Self.issueKey))
            let preexisting = initial.blocking.filter { baselineKeys.contains(Self.issueKey($0)) }
            if !preexisting.isEmpty {
                AIDebugTraceStore.shared.append("QA BASELINE", "Also failed before this edit, so not blamed on it:\n" + preexisting.joined(separator: "\n"))
                initial = (initial.blocking.filter { !baselineKeys.contains(Self.issueKey($0)) }, initial.advisory)
            }
        }
        AIDebugTraceStore.shared.append("QA CLASSIFICATION",
            "Blocking: \(initial.blocking.count); Advisory: \(initial.advisory.count)\n" +
            (initial.blocking + initial.advisory).joined(separator: "\n"))
        let unavailableChecks = initial.advisory.filter {
            $0.hasPrefix("Workflow verification unavailable:") || $0.hasPrefix("Storage verification unavailable:")
        }
        // A check that couldn't run is a limit of the test harness, not a
        // defect in the app, so it never fails the build.
        draftHasBlockingQA = !initial.blocking.isEmpty
        if initial.blocking.isEmpty {
            let summary = testMode == .fast
                ? "Fast local smoke checks passed."
                : "Local JavaScript, layout and interaction smoke tests passed."
            let note = unavailableChecks.isEmpty ? [] : ["Some checks couldn't run in the background, so try the main buttons once."]
            verificationReport = ([summary] + note + initial.advisory.filter { !unavailableChecks.contains($0) }).joined(separator: " ")
            return
        }

        verificationReport = initial.blocking.joined(separator: " ")

        // Keep the candidate separate until it passes the same checks as the original.
        // QUICK changes generation routing, but a confirmed failure still uses both configured roles.
        let iconContext = ForgeEditIconContext(original)
        // The App Tester role diagnoses failed checks; the user can pick its model in Settings.
        let tester = AISettingsStore.testerConfiguration
        let coder = ForgeRunOptions.$quick.withValue(false) { AISettingsStore.configuration(for: .coder) }
        guard coder.isConfigured else { throw AIGenerationError.notConfigured }
        var repairEvidence = lastResearch
        if ForgeCurrentPlace.requestsWalkingRoute(request) {
            let routeDocs = HTMLAppDeviceAPIResearch.research(queries: ["map.walkingRoute", "map.nearbyPlaces"])
            repairEvidence += "\n\nInstalled map capabilities:\n" + routeDocs
        }
        if !previousFailure.isEmpty {
            repairEvidence += "\nA previous repair attempt was rejected. Reconsider the diagnosis using the current probe evidence. Previous retest: " + previousFailure
        }
        let runtimeDiagnostics = initial.advisory.filter {
            $0.hasPrefix("opaque script error:") || $0.hasPrefix("unhandled rejection:") ||
                $0.hasPrefix("console.error:") || $0.hasPrefix("resource error:")
        }
        var plan = ""
        phase = "Diagnosing failed app checks"
        do {
            plan = try await AIHTMLAgent.planQARepair(
                html: iconContext.html, request: request, issues: initial.blocking,
                previousFailure: previousFailure, runtimeDiagnostics: runtimeDiagnostics, config: tester)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            AIDebugTraceStore.shared.append("QA DIAGNOSIS ERROR", error.localizedDescription)
        }

        try Task.checkCancellation()
        phase = "Repairing confirmed app error"
        var remaining = initial.blocking
        var repairedHTML: String?
        var repairSummary = ""
        do {
            for attempt in 0..<2 {
                try Task.checkCancellation()
                let response = try await AIHTMLAgent.applyQARepair(
                    html: iconContext.html, request: request, research: repairEvidence,
                    issues: initial.blocking, plan: plan, config: coder)
                qaRepairResponseBytes += response.utf8.count
                repairSummary = Self.repairSummary(in: response)
                let output = AIHTMLAgent.parse(response)
                let patchResult = output.patch.trimmed.isEmpty ? nil
                    : HTMLPatchApplier.applyDetailed(output.patch, to: iconContext.html)
                let fixed: String? = patchResult == nil ? output.html : patchResult?.html
                if let fixed, !fixed.trimmed.isEmpty, fixed != iconContext.html {
                    repairedHTML = iconContext.restoringIcons(in: fixed)
                    break
                }
                let issue = patchResult?.failureReason ?? "The AI repair did not change the draft."
                AIDebugTraceStore.shared.append("QA PATCH", issue)
                if attempt == 1 {
                    remaining.append(issue)
                } else {
                    repairEvidence += "\nThe previous repair was rejected without changing the draft. " + issue
                    if let snippet = patchResult?.contextSnippet, !snippet.isEmpty {
                        repairEvidence += "\nExact source around the failed match:\n" + snippet
                    }
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            AIDebugTraceStore.shared.append("QA REPAIR ERROR", error.localizedDescription)
            remaining.append(Self.friendlyMessage(for: error))
        }

        try Task.checkCancellation()
        if let repairedHTML {
            phase = "Rechecking repaired app"
            let retest = await appCheckFindings(in: repairedHTML, mode: testMode, request: request, legacyFixture: legacyFixture, previousWorkflows: previousWorkflows)
            try Task.checkCancellation()
            // An interrupted WebView check cannot confirm that the original defect was fixed.
            let couldNotRun = retest.advisory.filter(Self.isHarnessLimitation)
            remaining = retest.blocking + couldNotRun
            let oldModel = ForgeSemanticAppModel.build(html: original, purpose: "")
            let repairedModel = ForgeSemanticAppModel.build(html: repairedHTML, purpose: "")
            let missingScreens = Set(oldModel.screenIDs ?? []).subtracting(repairedModel.screenIDs ?? [])
            if !missingScreens.isEmpty {
                remaining.append("Repair removed existing screens: " + missingScreens.sorted().joined(separator: ", "))
            }
            remaining += ForgeEditSafetyGate.violations(before: original, after: repairedHTML, request: request).map(\.description)
            if remaining.isEmpty {
                streamedHTML = repairedHTML
                draftHasBlockingQA = false
                let issue = String((initial.blocking.first ?? "App check failure").prefix(160))
                verificationReport = (["Detected: \(issue) \(repairSummary.isEmpty ? "Applied a targeted repair." : repairSummary) Retest passed."] + retest.advisory).joined(separator: " ")
                AIDebugTraceStore.shared.append("QA RETEST", verificationReport)
                return
            }
            AIDebugTraceStore.shared.append("QA RETEST", remaining.joined(separator: "\n"))
        }
        // Only soft findings (layout, tap targets, runtime warnings) and no
        // verified fix: keep the app that works instead of reporting failure.
        // An edit may change a flow on purpose, so a changed workflow is soft there.
        if initial.blocking.allSatisfy({ Self.isSoftIssue($0) || (editRequest != nil && $0.hasPrefix("Workflow regression:")) }) {
            streamedHTML = original
            draftHasBlockingQA = false
            let first = String((initial.blocking.first ?? "").prefix(160))
            verificationReport = (["Forge noticed something it couldn't confirm a fix for (\(first)). The app itself loads and runs, so it was kept as is; try that part once."]
                + initial.advisory.filter { !Self.isHarnessLimitation($0) }).joined(separator: " ")
            AIDebugTraceStore.shared.append("QA SOFT FINDING", "Kept the working app. Unfixed soft findings:\n" + initial.blocking.joined(separator: "\n"))
            return
        }
        verificationReport = remaining.joined(separator: " ")
        throw AIGenerationError.unresolvedAppChecks(remaining)
    }

    /// Findings the test harness reports about itself (timeouts, unavailable
    /// WebView), which say nothing about the app.
    static func isHarnessLimitation(_ issue: String) -> Bool {
        issue.hasPrefix("Runtime: offscreen WebView verification timed out") ||
            issue.hasPrefix("Runtime: WebView was unavailable") ||
            issue.hasPrefix("Workflow verification unavailable:") ||
            issue.hasPrefix("Storage verification unavailable:")
    }

    /// Blocking findings that make an app less polished but don't stop it
    /// working. Forge still tries to fix them, but never fails a build over
    /// them. Syntax errors, blank pages, failed loads, lost saved data and
    /// broken previous workflows stay hard failures.
    static func isSoftIssue(_ issue: String) -> Bool {
        let soft = ["Runtime: horizontal page overflow", "Runtime: unmarked horizontal scroller",
                    "Runtime: page zoom allowed", "Runtime tapability:", "Switch layout:", "3D viewer QA:",
                    "uncaught error:", "Native navigation:", "Core workflow:",
                    "Runtime: offscreen WebView verification timed out"]
        return soft.contains { issue.hasPrefix($0) }
    }

    /// Stable identity for comparing findings across two runs (counts vary).
    static func issueKey(_ issue: String) -> String {
        String(String(issue.prefix(64)).lowercased().filter { !$0.isNumber })
    }

    private static func repairSummary(in response: String) -> String {
        let summary = AIHTMLAgent.value("repair_summary", in: response).split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return String(summary.prefix(180))
    }

    private func appCheckFindings(in html: String, mode: ForgeTestMode, request: String, legacyFixture: ForgeLegacyStorageFixture?, previousWorkflows: [ForgeWorkflowFixture]) async -> (blocking: [String], advisory: [String]) {
        let structural = HTMLQualityChecks.issues(in: html)
        let functional = Self.coreWorkflowWarnings(prompt: request, html: html)
        let testDriving = html.contains("data-forge-drive-start") ||
            (ForgeCurrentPlace.query(in: request) != nil && ForgeCurrentPlace.requestsDrivingETA(request))
        let runtime = await HTMLRuntimeVerifier.verify(html: html, timeout: mode == .fast ? 3 : 6, testDriving: testDriving, legacyFixture: legacyFixture ?? HTMLRuntimeVerifier.legacyStorageFixture(html),
            workflows: previousWorkflows.isEmpty ? HTMLRuntimeVerifier.workflowFixtures(html) : previousWorkflows)
        let blocking = HTMLQualityChecks.blockingIssues(structural) +
            functional.filter {
                $0.hasPrefix("Current venue:") || $0.hasPrefix("Walking route:") ||
                $0.hasPrefix("Nearby search:") || (mode == .balanced && $0.hasPrefix("Core workflow:"))
            } +
            runtime.filter { issue in
                issue.hasPrefix("JavaScript syntax in inline script") ||
                issue.hasPrefix("JavaScript did not compile") ||
                issue.hasPrefix("Runtime: WebView navigation failed") ||
                issue.hasPrefix("Runtime: WebView failed to load the generated document") ||
                issue.hasPrefix("Runtime: document body rendered empty") ||
                issue.hasPrefix("Runtime: horizontal page overflow") ||
                issue.hasPrefix("Runtime: unmarked horizontal scroller") ||
                issue.hasPrefix("Runtime: page zoom allowed") ||
                issue.hasPrefix("Current venue:") ||
                issue.hasPrefix("Legacy storage:") ||
                issue.hasPrefix("Workflow regression:") ||
                (testDriving && issue.hasPrefix("Runtime: offscreen WebView verification timed out")) ||
                issue.hasPrefix("Runtime tapability:") ||
                issue.hasPrefix("Switch layout:") ||
                issue.hasPrefix("3D viewer QA:") ||
                issue.hasPrefix("uncaught error:") ||
                issue.hasPrefix("Runtime: document became blank") ||
                issue.hasPrefix("Native navigation:")
            }
        return (blocking, (structural + runtime + functional).filter { !blocking.contains($0) })
    }

    private func refineGeneratedAssets(_ assets: [AIGeneratedAsset]) async -> [AIGeneratedAsset] {
        guard !assets.isEmpty else { return [] }
        // Render valid draft assets immediately. Calling a second AI artist for
        // every small decorative image adds significant generation latency.
        // Keep optional specialist refinement for users who configured one.
        guard AISettingsStore.usesSpecialistProvider(for: .icon) else {
            AIDebugTraceStore.shared.append("ASSET FAST PATH",
                "Used coding-agent asset drafts directly; skipped redundant artwork model request.")
            return assets
        }
        phase = "Refining generated artwork"
        do {
            let html = streamedHTML
            let prompt = originalPrompt
            guard let refined = try await optionalStage("Artwork", operation: {
                try await AIHTMLAgent.refineAssetScripts(
                    html: html,
                    originalPrompt: prompt,
                    drafts: assets,
                    config: AISettingsStore.configuration(for: .icon)
                )
            }) else { return assets }
            return refined.isEmpty ? assets : refined
        } catch {
            AIDebugTraceStore.shared.append("ASSET ARTIST", "The dedicated asset-art pass failed; using the coding-agent artwork drafts. \(error.localizedDescription)")
            return assets
        }
    }

    private func installGeneratedAssets(_ assets: [AIGeneratedAsset]) async {
        guard !assets.isEmpty else { return }
        var installed = 0
        var html = streamedHTML

        for asset in assets.prefix(6) {
            let cleanName = AIHTMLAgent.safeAssetName(asset.name)
            guard !cleanName.isEmpty,
                  let png = await AIIconRenderer.render(script: asset.script) else {
                AIDebugTraceStore.shared.append("ASSET RENDER", "Skipped an asset because its name or IconScript was invalid.")
                continue
            }
            let token = "{{HTMLAPP_ASSET:\(cleanName)}}"
            guard html.contains(token) else {
                AIDebugTraceStore.shared.append("ASSET RENDER", "Rendered \(cleanName), but no matching token was present in the generated HTML.")
                continue
            }
            let dataURL = "data:image/png;base64," + png.base64EncodedString()
            html = html.replacingOccurrences(of: token, with: dataURL)
            installed += 1
        }

        streamedHTML = html
        if installed > 0 {
            AIDebugTraceStore.shared.append("GENERATED ASSETS", "Rendered and embedded \(installed) portable PNG asset(s) directly into the HTMLApp.")
        }
    }

    // MARK: Cross-app access

    /// Runs before research and coding so every approval is asked at once,
    /// up front; after that the person can leave while Forge works.
    ///
    /// `currentApp` is the app the person is in. When editing it, Forge may
    /// only ask for its saved data. When building a new app or answering from
    /// inside it, its code is included without asking (data still needs
    /// approval). Other apps are matched from the inventory only (name, id,
    /// favorite, folder, last used); their code and data are read only after
    /// the person approves.
    func prepareCrossAppAccess(request: String, currentApp: SavedHTMLApp? = nil, editingCurrentApp: Bool = false) async {
        crossAppNeeds = []
        crossAppGrants = [:]
        crossAppContext = ""
        otherAppEdits = []
        HTMLAppLinkStore.previewScopes = [:]
        HTMLAppLinkStore.previewNames = [:]
        currentAppInfo = currentApp.map { ForgeCrossApp.appInfo($0, folder: libraryFolderName($0)) } ?? ""

        var implicitNeeds: [ForgeAppAccessNeed] = []
        if let currentApp, !editingCurrentApp {
            crossAppGrants[currentApp.id] = ForgeAppAccessGrant(code: true)
            implicitNeeds.append(ForgeAppAccessNeed(appID: currentApp.id, name: currentApp.name,
                                                    icon: currentApp.resolvedIconData, folder: libraryFolderName(currentApp),
                                                    wantsCode: true, wantsData: false, wantsEdit: false,
                                                    reason: "You were using this app when you asked."))
        }
        let library = libraryApps()
        let others = library.filter { $0.id != currentApp?.id }
        let mentionsOthers = !others.isEmpty && ForgeCrossApp.mightReferenceOtherApps(request, appNames: others.map(\.name))
        let mayNeedCurrentData = currentApp != nil && ForgeCrossApp.mightNeedSavedData(request)
        let config = AISettingsStore.configuration(for: .planner)
        guard config.isConfigured, mentionsOthers || mayNeedCurrentData || (currentApp != nil && !editingCurrentApp) else {
            finishPreflight(needs: implicitNeeds, apps: library)
            return
        }

        phase = "Checking what Forge needs"
        let inventory = ForgeCrossApp.inventory(others, folderName: libraryFolderName)
        let response: String
        do {
            response = try await AIProviderClient.complete(
                config: config, system: ForgeCrossApp.plannerSystem,
                messages: [("user", ForgeCrossApp.plannerUser(request: request, inventory: inventory,
                                                              currentApp: currentAppInfo, currentAppID: currentApp?.id,
                                                              editingCurrentApp: editingCurrentApp))],
                timeout: 60, maxTokens: 1_200, plannerRole: true)
        } catch {
            AIDebugTraceStore.shared.append("CROSS-APP PLAN", "Skipped: \(error.localizedDescription)")
            finishPreflight(needs: implicitNeeds, apps: library)
            return
        }
        let needs: [ForgeAppAccessNeed] = ForgeCrossApp.parsePlan(response).compactMap { plan in
            if let currentApp, plan.id == currentApp.id {
                // The current app: only its saved data ever needs a prompt.
                guard plan.data == true else { return nil }
                return ForgeAppAccessNeed(appID: currentApp.id, name: currentApp.name, icon: currentApp.resolvedIconData,
                                          folder: libraryFolderName(currentApp), wantsCode: false, wantsData: true,
                                          wantsEdit: false, wantsLink: false,
                                          reason: (plan.reason ?? "").trimmed.isEmpty ? "To use what you've saved in this app." : (plan.reason ?? "").trimmed)
            }
            guard let app = others.first(where: { $0.id == plan.id }) else { return nil }
            let code = plan.code == true, data = plan.data == true, edit = plan.edit == true, link = plan.link == true
            guard code || data || edit || link else { return nil }
            return ForgeAppAccessNeed(appID: app.id, name: app.name, icon: app.resolvedIconData,
                                      folder: libraryFolderName(app), wantsCode: (code || link) && !edit,
                                      wantsData: data, wantsEdit: edit, wantsLink: link,
                                      reason: (plan.reason ?? "").trimmed.isEmpty ? "Needed for this request." : (plan.reason ?? "").trimmed)
        }
        AIDebugTraceStore.shared.append("CROSS-APP PLAN", needs.isEmpty ? "Nothing to ask for."
            : needs.map { "\($0.name): code \($0.wantsCode) data \($0.wantsData) edit \($0.wantsEdit) link \($0.wantsLink)" }.joined(separator: "\n"))
        guard !needs.isEmpty, !Task.isCancelled else {
            finishPreflight(needs: implicitNeeds, apps: library)
            return
        }

        phase = "Waiting for your approval"
        let grants = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<[String: ForgeAppAccessGrant], Never>) in
                accessContinuation = continuation
                accessPrompt = ForgeAppAccessPrompt(request: request, needs: needs)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resolveAccess([:]) }
        }
        AIDebugTraceStore.shared.append("CROSS-APP APPROVAL", grants.isEmpty ? "User allowed nothing."
            : grants.map { "\($0.key): code \($0.value.code) data \($0.value.data) edit \($0.value.edit) link \($0.value.link)" }.joined(separator: "\n"))
        for (appID, grant) in grants {
            var merged = crossAppGrants[appID] ?? ForgeAppAccessGrant()
            merged.code = merged.code || grant.code
            merged.data = merged.data || grant.data
            merged.edit = merged.edit || grant.edit
            merged.link = merged.link || grant.link
            crossAppGrants[appID] = merged
        }
        let implicitIDs = Set(implicitNeeds.map(\.appID))
        finishPreflight(needs: implicitNeeds + needs.filter { !implicitIDs.contains($0.appID) || $0.wantsData }, apps: library)
    }

    private func finishPreflight(needs: [ForgeAppAccessNeed], apps: [SavedHTMLApp]) {
        crossAppNeeds = needs
        guard !crossAppGrants.isEmpty else { return }
        // One context entry per app, even if it appears in two needs.
        var seen = Set<String>()
        let unique = needs.filter { seen.insert($0.appID).inserted }
        crossAppContext = ForgeCrossApp.contextBlock(needs: unique, grants: crossAppGrants, apps: apps)
        for (appID, grant) in crossAppGrants where grant.link {
            HTMLAppLinkStore.previewScopes[appID] = grant.edit ? [.read, .write] : [.read]
            HTMLAppLinkStore.previewNames[appID] = apps.first { $0.id == appID }?.name
        }
    }

    func resolveAccess(_ grants: [String: ForgeAppAccessGrant]) {
        accessPrompt = nil
        let continuation = accessContinuation
        accessContinuation = nil
        continuation?.resume(returning: grants)
    }

    /// Applies `<htmlapp_other_patch>` blocks to approved apps, kept as
    /// pending edits until the user saves.
    private func collectOtherAppEdits(from response: String) {
        let patches = ForgeCrossApp.otherAppPatches(in: response)
        guard !patches.isEmpty else { return }
        let apps = libraryApps()
        for (appID, patch) in patches {
            guard crossAppGrants[appID]?.edit == true, let app = apps.first(where: { $0.id == appID }) else {
                AIDebugTraceStore.shared.append("OTHER APP PATCH", "Ignored a change to \(appID): editing was not approved.")
                continue
            }
            let existing = otherAppEdits.first { $0.appID == appID }
            let context = ForgeEditIconContext(existing?.html ?? app.html)
            let result = HTMLPatchApplier.applyDetailed(patch, to: context.html)
            guard let patched = result.html, patched != context.html else {
                AIDebugTraceStore.shared.append("OTHER APP PATCH", "\(app.name): \(result.failureReason ?? "no change")")
                continue
            }
            let html = context.restoringIcons(in: patched)
            if let index = otherAppEdits.firstIndex(where: { $0.appID == appID }) {
                otherAppEdits[index].html = html
            } else {
                otherAppEdits.append(ForgeOtherAppEdit(appID: appID, name: app.name, originalHTML: app.html, html: html))
            }
            AIDebugTraceStore.shared.append("OTHER APP PATCH", "Prepared a change to \(app.name).")
        }
    }

    /// Clears cross-app state after the draft is saved or discarded.
    func finishCrossAppRun() {
        currentAppInfo = ""
        crossAppNeeds = []
        crossAppGrants = [:]
        crossAppContext = ""
        otherAppEdits = []
        HTMLAppLinkStore.previewScopes = [:]
        HTMLAppLinkStore.previewNames = [:]
    }

    /// Streams an AI request so the screen shows live bytes and line activity
    /// instead of sitting silent for minutes. If streaming fails before any
    /// text arrives, it falls back to a normal request. With `acceptPartial`,
    /// text received before a mid-stream failure is returned (continuations
    /// can use it); otherwise the request is retried without streaming so a
    /// cut-off patch is never applied.
    func streamedCompletion(
        config: AIProviderConfiguration,
        acceptPartial: Bool = false,
        system: String,
        messages: [(String, String)],
        maxTokens: Int? = nil,
        liveKind: ForgeEditPulse.Kind = .added
    ) async throws -> String {
        var text = ""
        var pendingBytes = 0
        var pendingLines = 0
        var lastPublish = Date()
        editPulse.beginRequest()
        do {
            let stream = try await AIProviderClient.stream(config: config, system: system,
                                                          messages: messages, maxTokens: maxTokens)
            for try await piece in stream {
                try Task.checkCancellation()
                text += piece
                pendingBytes += piece.utf8.count
                pendingLines += ForgeLineDiff.newlineCount(piece)
                let now = Date()
                if now.timeIntervalSince(lastPublish) >= 0.2 {
                    editPulse.receive(bytes: pendingBytes, over: now.timeIntervalSince(lastPublish), at: now)
                    editPulse.record(liveKind, count: pendingLines)
                    streamedByteCount = editPulse.bytes
                    pendingBytes = 0
                    pendingLines = 0
                    lastPublish = now
                    if let note = AIHTMLAgent.streamingProgress(in: String(text.suffix(6_000))) {
                        publishModelProgress(note)
                    }
                }
            }
            editPulse.receive(bytes: pendingBytes, over: Date().timeIntervalSince(lastPublish))
            editPulse.record(liveKind, count: pendingLines)
            streamedByteCount = editPulse.bytes
            return text
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            if acceptPartial, text.utf8.count >= 1_000 {
                AIDebugTraceStore.shared.append("STREAM PARTIAL KEPT", "Kept \(text.utf8.count) bytes after: \(error.localizedDescription)")
                return text
            }
            // Retrying the same request without streaming only helps when the
            // stream never got going. After an output limit, or once text
            // arrived, it would hit the same limit again after minutes.
            let hitLimit = error.localizedDescription.contains("output or context limit")
            if hitLimit || !text.isEmpty {
                AIDebugTraceStore.shared.append("STREAM STOPPED", "Not retrying without streaming after: \(error.localizedDescription)")
                throw error
            }
            AIDebugTraceStore.shared.append("STREAM FALLBACK", "Retrying without streaming after: \(error.localizedDescription)")
            editPulse.beginRequest()
            return try await AIProviderClient.complete(config: config, system: system,
                                                       messages: messages, maxTokens: maxTokens)
        }
    }

    /// Feeds real source changes into the visualizer. Runs the diff off the
    /// main thread; streamed new builds already counted their lines.
    private func recordSourceChange(from oldValue: String) {
        let newValue = streamedHTML
        if suppressNextDiff {
            suppressNextDiff = false
            return
        }
        guard !oldValue.isEmpty, !newValue.isEmpty, oldValue != newValue else { return }
        diffTask?.cancel()
        diffTask = Task.detached(priority: .utility) { [weak self] in
            let counts = ForgeLineDiff.counts(old: oldValue, new: newValue)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.editPulse.record(.added, count: counts.added)
                self.editPulse.record(.removed, count: counts.removed)
                self.editPulse.record(.changed, count: counts.changed)
            }
        }
    }

    private func apply(_ output: AIGenerationOutput, partial: Bool) {
        if !output.html.isEmpty {
            if partial {
                latestPartialHTML = HTMLStreamRepair.previewDocument(output.html)
            } else {
                streamedHTML = output.html
                latestPartialHTML = ""
            }
        }
        if !output.description.isEmpty { description = output.description }
        if !output.iconScript.isEmpty { iconScript = output.iconScript }
        if !output.refinedBrief.isEmpty { refinedBrief = output.refinedBrief }
        persistCheckpoint()
    }
}

actor AIRequestGate {
    static let shared = AIRequestGate()
    private var nextAllowedAt = Date.distantPast

    func waitIfNeeded() async {
        let minimum = AISettingsStore.requestDelaySeconds
        let now = Date()
        guard minimum > 0 else {
            nextAllowedAt = now
            return
        }

        // Reserve this caller's slot before sleeping. Actor methods are re-entrant
        // across awaits, so updating after sleep lets concurrent callers pass together.
        let allowedAt = max(now, nextAllowedAt)
        nextAllowedAt = allowedAt.addingTimeInterval(minimum)
        let remaining = allowedAt.timeIntervalSince(now)
        if remaining > 0 {
            let nanoseconds = UInt64((remaining * 1_000_000_000).rounded())
            try? await Task.sleep(nanoseconds: nanoseconds)
        }
    }
}

actor AIStreamActivity {
    private var lastContentAt = Date()
    private var finished = false

    func markContent() {
        lastContentAt = Date()
    }

    func markFinished() {
        finished = true
    }

    func shouldTimeout(after seconds: TimeInterval) -> Bool {
        !finished && Date().timeIntervalSince(lastContentAt) >= seconds
    }
}

enum AIProviderClient {
    static func complete(
        config: AIProviderConfiguration,
        system: String,
        messages: [(String, String)],
        timeout: TimeInterval = 300,
        maxTokens: Int? = nil,
        retryOnTransient: Bool = true,
        plannerRole: Bool = false
    ) async throws -> String {
        guard let endpoint = config.endpointURL() else { throw AIGenerationError.invalidEndpoint }
        await logRequest(kind: "COMPLETE", config: config, endpoint: endpoint, system: system, messages: messages)
        let monitorID = await AIRequestMonitor.shared.begin()
        defer { Task { @MainActor in AIRequestMonitor.shared.end(monitorID) } }

        var lastError: Error?
        var tokenParameterOverride: String?
        let maximumAttempts = retryOnTransient ? 3 : 1
        for attempt in 1...maximumAttempts {
            try Task.checkCancellation()
            await AIRequestGate.shared.waitIfNeeded()
            try Task.checkCancellation()
            do {
                var request = makeRequest(config: config, endpoint: endpoint, timeout: timeout)
                request.httpBody = try JSONSerialization.data(
                    withJSONObject: requestBody(
                        config: config,
                        system: system,
                        messages: messages,
                        stream: false,
                        maxTokens: maxTokens,
                        tokenParameterOverride: tokenParameterOverride,
                        plannerRole: plannerRole
                    )
                )
                let (data, response) = try await URLSession.shared.data(for: request)
                await AIRequestMonitor.shared.markData()
                try validate(response, data: data)
                guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw AIGenerationError.provider("The AI provider returned invalid JSON.")
                }

                try Task.checkCancellation()
                if let failure = ForgeGenerationResponseGuard.failure(in: object) {
                    throw AIProviderRequestError(statusCode: nil, message: failure, retryable: false, retryAfter: nil)
                }
                let text = responseText(object, type: config.compatibility)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    let shape = responseShape(object)
                    throw AIGenerationError.provider("The AI provider returned a successful response without usable text (\(shape)).")
                }
                let finishReason = (object["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String ?? "unspecified"
                let usage = object["usage"] as? [String: Any]
                let completionTokens = usage?["completion_tokens"] as? Int
                    ?? usage?["output_tokens"] as? Int
                let visibleTokens = usage?["completion_tokens_details"] as? [String: Any]
                let reasoningTokens = visibleTokens?["reasoning_tokens"] as? Int
                let responseMetadata = "Finish: \(finishReason); visible characters: \(text.count); output tokens: \(completionTokens.map { String($0) } ?? "unknown"); reasoning tokens: \(reasoningTokens.map { String($0) } ?? "unknown")"
                await MainActor.run {
                    AIDebugTraceStore.shared.append("AI RESPONSE METADATA", responseMetadata)
                    AIDebugTraceStore.shared.append("AI RESPONSE", text)
                }
                return text
            } catch {
                lastError = error

                if config.compatibility == .openAI,
                   maxTokens != nil,
                   tokenParameterOverride == nil,
                   let providerError = error as? AIProviderRequestError,
                   providerError.statusCode == 400,
                   shouldRetryWithMaxCompletionTokens(providerError.message) {
                    tokenParameterOverride = "max_completion_tokens"
                    await MainActor.run {
                        AIDebugTraceStore.shared.append(
                            "AI REQUEST PARAMETER FALLBACK",
                            "Provider rejected max_tokens; retrying with max_completion_tokens."
                        )
                    }
                    continue
                }

                let retry = retryInfo(for: error)
                let willRetry = attempt < maximumAttempts && retry.retryable
                let delay = willRetry ? retryDelay(forAttempt: attempt, retryAfter: retry.retryAfter) : 0
                await MainActor.run {
                    AIDebugTraceStore.shared.append(
                        willRetry ? "AI REQUEST RETRY" : "AI REQUEST ERROR",
                        willRetry
                            ? "Attempt \(attempt) of \(maximumAttempts) failed: \(error.localizedDescription)\nRetrying in \(String(format: "%.1f", delay)) seconds."
                            : error.localizedDescription
                    )
                }
                if willRetry {
                    try Task.checkCancellation()
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                throw error
            }
        }
        throw lastError ?? AIGenerationError.provider("The AI request failed.")
    }

    // File-backed request for iOS background URLSession. The Authorization
    // header stays on the request; the persisted body contains no API key.
    static func backgroundUploadRequest(
        config: AIProviderConfiguration, system: String, messages: [(String, String)]
    ) throws -> (URLRequest, URL) {
        guard let endpoint = config.endpointURL(),
              endpoint.scheme?.lowercased() == "https" else {
            throw AIGenerationError.invalidEndpoint
        }
        let body = requestBody(config: config, system: system, messages: messages,
                               stream: false, maxTokens: 24_000)
        let data = try JSONSerialization.data(withJSONObject: body)
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ForgeBackgroundUploads", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(UUID().uuidString + ".json")
        try data.write(to: file, options: .atomic)
        var request = makeRequest(config: config, endpoint: endpoint, timeout: 600)
        request.timeoutInterval = 600
        return (request, file)
    }

    static func backgroundResponseText(_ data: Data, type: AIProviderConfiguration.Compatibility) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard ForgeGenerationResponseGuard.failure(in: object) == nil else { return nil }
        let text = responseText(object, type: type).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func stream(config: AIProviderConfiguration, system: String, messages: [(String, String)], maxTokens: Int? = nil) async throws -> AsyncThrowingStream<String, Error> {
        try Task.checkCancellation()
        await AIRequestGate.shared.waitIfNeeded()
        try Task.checkCancellation()
        guard let endpoint = config.endpointURL() else { throw AIGenerationError.invalidEndpoint }
        await logRequest(kind: "STREAM", config: config, endpoint: endpoint, system: system, messages: messages)
        var request = makeRequest(config: config, endpoint: endpoint, timeout: 300)
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody(config: config, system: system, messages: messages, stream: true, maxTokens: maxTokens))
        return AsyncThrowingStream { continuation in
            let activity = AIStreamActivity()

            let worker = Task {
                var rawResponse = ""
                let monitorID = await AIRequestMonitor.shared.begin()
                var lastMark = Date.distantPast
                defer { Task { @MainActor in AIRequestMonitor.shared.end(monitorID) } }
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw AIProviderRequestError(statusCode: nil, message: "The AI provider returned an invalid HTTP response.", retryable: true, retryAfter: nil)
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        var detail = ""
                        for try await line in bytes.lines {
                            detail += line + "\n"
                            if detail.utf8.count >= 1500 { break }
                        }
                        let trimmed = String(detail.prefix(1500)).trimmingCharacters(in: .whitespacesAndNewlines)
                        throw providerHTTPError(http, detail: trimmed)
                    }

                    var wasTruncated = false
                    var receivedTerminalEvent = false
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { receivedTerminalEvent = true; break }
                        await activity.markContent()
                        guard let data = payload.data(using: .utf8),
                              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                        if let streamError = streamError(from: object, type: config.compatibility) {
                            throw streamError
                        }
                        receivedTerminalEvent = receivedTerminalEvent || ForgeGenerationResponseGuard.isTerminal(object)
                        if let failure = ForgeGenerationResponseGuard.failure(in: object) {
                            throw AIProviderRequestError(statusCode: nil, message: failure, retryable: false, retryAfter: nil)
                        }
                        if streamWasTruncated(object, type: config.compatibility) {
                            wasTruncated = true
                        }
                        if let text = streamedText(object, type: config.compatibility), !text.isEmpty {
                            await activity.markContent()
                            rawResponse += text
                            continuation.yield(text)
                            if Date().timeIntervalSince(lastMark) > 0.5 {
                                lastMark = Date()
                                await AIRequestMonitor.shared.markData()
                            }
                        }
                    }
                    guard !rawResponse.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw AIProviderRequestError(statusCode: nil, message: "The AI stream completed without text.", retryable: true, retryAfter: nil)
                    }
                    if wasTruncated {
                        throw AIProviderRequestError(statusCode: nil, message: "The AI stream reached the provider output-token limit.", retryable: false, retryAfter: nil)
                    }
                    guard receivedTerminalEvent else {
                        throw AIProviderRequestError(statusCode: nil, message: "The AI stream disconnected before completion. Partial code was not accepted.", retryable: true, retryAfter: nil)
                    }
                    try Task.checkCancellation()
                    await activity.markFinished()
                    let completedResponse = rawResponse
                    await MainActor.run { AIDebugTraceStore.shared.append("AI STREAM RESPONSE", completedResponse) }
                    continuation.finish()
                } catch {
                    await activity.markFinished()
                    let partialResponse = rawResponse
                    let errorText = error.localizedDescription
                    await MainActor.run {
                        AIDebugTraceStore.shared.append("AI STREAM ERROR", errorText + "\nPartial response:\n" + partialResponse)
                    }
                    continuation.finish(throwing: error)
                }
            }

            let watchdog = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if Task.isCancelled { break }
                    if await activity.shouldTimeout(after: 120) {
                        continuation.finish(throwing: AIGenerationError.provider("AI streaming stalled for 120 seconds. Continuing from any partial output."))
                        worker.cancel()
                        break
                    }
                }
            }

            continuation.onTermination = { _ in
                worker.cancel()
                watchdog.cancel()
            }
        }
    }

    private static func makeRequest(config: AIProviderConfiguration, endpoint: URL, timeout: TimeInterval = 180) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        switch config.compatibility {
        case .openAI:
            if !config.apiKey.isEmpty { request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization") }
        case .anthropic:
            if !config.apiKey.isEmpty { request.setValue(config.apiKey, forHTTPHeaderField: "x-api-key") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }
        return request
    }

    private static func logRequest(
        kind: String,
        config: AIProviderConfiguration,
        endpoint: URL,
        system: String,
        messages: [(String, String)]
    ) async {
        var value = "Type: \(kind)\nAPI URL: \(config.apiURL)\nEndpoint: \(endpoint.absoluteString)\nModel: \(config.model)\nCompatibility: \(config.compatibility.rawValue)\n\n[SYSTEM]\n\(system)"
        for (role, content) in messages {
            value += "\n\n[\(role.uppercased())]\n\(content)"
        }
        let requestTrace = value
        await MainActor.run { AIDebugTraceStore.shared.append("AI REQUEST", requestTrace) }
    }

    private static func requestBody(
        config: AIProviderConfiguration,
        system: String,
        messages: [(String, String)],
        stream: Bool,
        maxTokens: Int?,
        tokenParameterOverride: String? = nil,
        plannerRole: Bool = false
    ) -> [String: Any] {
        switch config.compatibility {
        case .openAI:
            var list: [[String: Any]] = [["role": "system", "content": system]]
            list.append(contentsOf: messages.map { ["role": $0.0, "content": $0.1] as [String: Any] })
            if let index = list.lastIndex(where: { $0["role"] as? String == "user" }), !ForgeAttachmentContext.images.isEmpty {
                var parts: [[String: Any]] = [["type": "text", "text": messages.last(where: { $0.0 == "user" })?.1 ?? ""]]
                for item in ForgeAttachmentContext.images {
                    if let jpeg = item.jpeg {
                        parts.append(["type": "text", "text": "Reference image: " + item.name])
                        parts.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]])
                    }
                }
                list[index]["content"] = parts
            }
            var body: [String: Any] = ["model": config.model, "messages": list, "stream": stream]
            if let maxTokens {
                body[tokenParameterOverride ?? "max_tokens"] = max(64, maxTokens)
            }
            // Only the first-party OpenAI endpoint is known to support this
            // parameter. Generic OpenAI-compatible proxies may reject it.
            let host = URLComponents(string: config.apiURL)?.host?.lowercased()
            let model = config.model.lowercased()
            let reasoningModel = model.hasPrefix("gpt-5") ||
                model.hasPrefix("gpt-6") || model.hasPrefix("o1") ||
                model.hasPrefix("o3") || model.hasPrefix("o4")
            if ForgeRunOptions.quick,
               UserDefaults.standard.object(forKey: "ai.quickLowReasoning") as? Bool != false,
               host == "api.openai.com", reasoningModel,
               !model.contains("-pro") {
                body["reasoning_effort"] = "low"
            } else if !ForgeRunOptions.quick, host == "api.openai.com",
                      (model.hasPrefix("gpt-5") || model.hasPrefix("gpt-6")),
                      !model.contains("-pro") {
                body["reasoning_effort"] = "medium"
            }
            // Creative sampling is safe only for compatible non-reasoning
            // models on the first-party endpoint.
            if plannerRole && !reasoningModel && host == "api.openai.com" {
                body["temperature"] = 0.9
            }
            if plannerRole && reasoningModel && host == "api.openai.com",
               !model.contains("-pro") {
                body["reasoning_effort"] = ForgeRunOptions.quick ? "low" : "medium"
            }
            return body
        case .anthropic:
            var list: [[String: Any]] = messages.map { ["role": $0.0 == "assistant" ? "assistant" : "user", "content": $0.1] }
            if let index = list.lastIndex(where: { $0["role"] as? String == "user" }), !ForgeAttachmentContext.images.isEmpty {
                var parts: [[String: Any]] = []
                for item in ForgeAttachmentContext.images {
                    if let jpeg = item.jpeg {
                        parts.append(["type": "text", "text": "Reference image: " + item.name])
                        parts.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]])
                    }
                }
                parts.append(["type": "text", "text": messages.last(where: { $0.0 == "user" })?.1 ?? ""])
                list[index]["content"] = parts
            }
            var systemValue: Any = system
            // Only the official Anthropic API is guaranteed to understand
            // cache_control. Keep the stable contract before dynamic research.
            if URLComponents(string: config.apiURL)?.host?.lowercased() == "api.anthropic.com",
               system.count >= 1024 {
                let separators = ["\n\nUSER VISUAL TASTE", "\n\nRESEARCH RESULTS",
                                  "\n\nHTMLAPP RESEARCH", "\n\nUSER REQUEST"]
                let cut = separators.compactMap { system.range(of: $0)?.lowerBound }.min() ?? system.endIndex
                let prefix = String(system[..<cut])
                if prefix.count >= 1024 {
                    var blocks: [[String: Any]] = [[
                        "type": "text", "text": prefix,
                        "cache_control": ["type": "ephemeral"]
                    ]]
                    if cut != system.endIndex {
                        blocks.append(["type": "text", "text": String(system[cut...])])
                    }
                    systemValue = blocks
                }
            }
            return [
                "model": config.model,
                "max_tokens": maxTokens.map { max(64, $0) } ?? 32000,
                "system": systemValue,
                "messages": list,
                "stream": stream
            ]
        }
    }

    private static func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        let detail = String(decoding: data.prefix(1500), as: UTF8.self)
        throw providerHTTPError(http, detail: detail)
    }

    private static func providerHTTPError(_ http: HTTPURLResponse, detail: String) -> AIProviderRequestError {
        let status = http.statusCode
        let retryable = [408, 409, 425, 429].contains(status) || (500...599).contains(status)
        let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0) }
        let suffix = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = suffix.isEmpty ? "AI provider error \(status)." : "AI provider error \(status): \(suffix)"
        return AIProviderRequestError(statusCode: status, message: message, retryable: retryable, retryAfter: retryAfter)
    }

    private static func responseText(_ object: [String: Any], type: AIProviderConfiguration.Compatibility) -> String {
        switch type {
        case .openAI:
            if let choices = object["choices"] as? [[String: Any]], let first = choices.first {
                if let message = first["message"] as? [String: Any] {
                    let text = textContent(message["content"])
                    if !text.isEmpty { return text }
                }
                if let text = first["text"] as? String, !text.isEmpty { return text }
            }
            if let text = object["output_text"] as? String, !text.isEmpty { return text }
            if let output = object["output"] as? [[String: Any]] {
                let text = output.compactMap { item -> String? in
                    if let content = item["content"] { return textContent(content) }
                    if let text = item["text"] as? String { return text }
                    return nil
                }.joined()
                if !text.isEmpty { return text }
            }
            return ""
        case .anthropic:
            if let blocks = object["content"] as? [[String: Any]] {
                return blocks.compactMap { $0["text"] as? String }.joined()
            }
            return ""
        }
    }

    private static func textContent(_ value: Any?) -> String {
        if let string = value as? String { return string }
        if let blocks = value as? [[String: Any]] {
            return blocks.compactMap { block in
                if let text = block["text"] as? String { return text }
                if let text = block["content"] as? String { return text }
                return nil
            }.joined()
        }
        if let block = value as? [String: Any] {
            return (block["text"] as? String) ?? (block["content"] as? String) ?? ""
        }
        return ""
    }

    private static func streamedText(_ object: [String: Any], type: AIProviderConfiguration.Compatibility) -> String? {
        switch type {
        case .openAI:
            guard let choices = object["choices"] as? [[String: Any]], let first = choices.first else { return nil }
            if let delta = first["delta"] as? [String: Any] {
                let text = textContent(delta["content"])
                if !text.isEmpty { return text }
            }
            if let text = first["text"] as? String, !text.isEmpty { return text }
            return nil
        case .anthropic:
            guard object["type"] as? String == "content_block_delta", let delta = object["delta"] as? [String: Any] else { return nil }
            return delta["text"] as? String
        }
    }

    private static func responseShape(_ object: [String: Any]) -> String {
        let topKeys = object.keys.sorted().prefix(8).joined(separator: ",")
        if let choices = object["choices"] as? [[String: Any]], let first = choices.first {
            let choiceKeys = first.keys.sorted().prefix(8).joined(separator: ",")
            if let message = first["message"] as? [String: Any] {
                let messageKeys = message.keys.sorted().prefix(8).joined(separator: ",")
                return "keys=[\(topKeys)] choice=[\(choiceKeys)] message=[\(messageKeys)]"
            }
            return "keys=[\(topKeys)] choice=[\(choiceKeys)]"
        }
        return "keys=[\(topKeys)]"
    }

    private static func streamError(from object: [String: Any], type: AIProviderConfiguration.Compatibility) -> AIProviderRequestError? {
        if type == .anthropic, object["type"] as? String == "error",
           let error = object["error"] as? [String: Any] {
            let kind = (error["type"] as? String) ?? "provider_error"
            let message = (error["message"] as? String) ?? "Anthropic returned a streaming error."
            let retryable = kind == "overloaded_error" || kind == "rate_limit_error" || kind == "api_error"
            return AIProviderRequestError(statusCode: nil, message: "AI provider stream error (\(kind)): \(message)", retryable: retryable, retryAfter: nil)
        }
        if let error = object["error"] as? [String: Any] {
            let message = (error["message"] as? String) ?? "The AI provider returned a streaming error."
            return AIProviderRequestError(statusCode: nil, message: "AI provider stream error: \(message)", retryable: false, retryAfter: nil)
        }
        return nil
    }

    private static func streamWasTruncated(_ object: [String: Any], type: AIProviderConfiguration.Compatibility) -> Bool {
        switch type {
        case .openAI:
            guard let choices = object["choices"] as? [[String: Any]], let first = choices.first else { return false }
            let reason = (first["finish_reason"] as? String)?.lowercased()
            return reason == "length" || reason == "max_tokens"
        case .anthropic:
            guard object["type"] as? String == "message_delta",
                  let delta = object["delta"] as? [String: Any],
                  let reason = (delta["stop_reason"] as? String)?.lowercased() else { return false }
            return reason == "max_tokens" || reason == "length"
        }
    }

    private static func shouldRetryWithMaxCompletionTokens(_ message: String) -> Bool {
        let lower = message.lowercased()
        guard lower.contains("max_tokens") else { return false }
        return lower.contains("max_completion_tokens")
            || lower.contains("unsupported")
            || lower.contains("not supported")
            || lower.contains("invalid parameter")
            || lower.contains("unknown parameter")
    }

    private static func retryInfo(for error: Error) -> (retryable: Bool, retryAfter: TimeInterval?) {
        if error is CancellationError { return (false, nil) }
        if let providerError = error as? AIProviderRequestError {
            return (providerError.retryable, providerError.retryAfter)
        }
        if let urlError = error as? URLError {
            let retryable = [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet].contains(urlError.code)
            return (retryable, nil)
        }
        let message = error.localizedDescription.lowercased()
        return (
            message.contains("without usable text") || message.contains("did not contain text") || message.contains("invalid json"),
            nil
        )
    }

    private static func retryDelay(forAttempt attempt: Int, retryAfter: TimeInterval?) -> TimeInterval {
        if let retryAfter, retryAfter > 0 { return min(retryAfter, 60) }
        let base = min(1.2 * pow(2.0, Double(max(0, attempt - 1))), 12.0)
        return base + Double.random(in: 0...(base * 0.25))
    }
}

enum AIHTMLAgent {
    static let designGuide = ForgeProductContract.rules + "\n\n" + """
Build one complete, self-contained standards-compliant HTML file with semantic HTML, all CSS in <style>, all JavaScript in <script>, inline SVG icons, and no build step. Unless the user explicitly requests a demo/mockup/snippet, treat the result as a full application: complete core workflows, real persistent state, appropriate create/edit/delete/search/import/export behavior, useful settings/help when warranted, honest lifecycle behavior, meaningful loading/empty/error/offline/permission states, and no dead controls. It must behave like a real mobile product with clear hierarchy, native-feeling navigation, useful pressed states, sheets/overlays where appropriate, smooth state transitions, 44px minimum touch targets, excellent phone/iPad resizing, polished light/dark appearance, accessible forms, and release-quality cleanup. Respect prefers-reduced-motion, prefers-contrast, and prefers-reduced-transparency.

SAFE AREA AND FIXED APP SCALE ARE NON-NEGOTIABLE: use <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover"> and reusable env(safe-area-inset-top/right/bottom/left) CSS variables. HTMLApp is edge-to-edge, so the root/top chrome must own the top inset exactly once and interactive content must never sit behind the notch/Dynamic Island/status bar. Bottom bars must own the Home Indicator inset, and landscape must respect left/right cutouts. Full-bleed backgrounds may extend under cutouts; content and controls may not. The DOCUMENT must not horizontally scroll, including on narrow iPhones and landscape. Permit horizontal scrolling only within deliberate component containers marked data-htmlapp-horizontal-scroll="true" (for example a carousel, graph or wide table); all other layouts must reflow. Never use body-level overflow-x:hidden as a substitute for fixing an oversized element. No pinch/double-tap page zoom or focus-triggered zoom: use >=16px input fonts and a responsive layout. Preserve text-size accessibility and reflow at larger text sizes.

Use the HTMLApp runtime rather than assuming ordinary Safari limitations:
- Camera/mic: navigator.mediaDevices.getUserMedia; stop tracks when finished; MediaRecorder/Web Audio when available.
- Location: navigator.geolocation.getCurrentPosition and watchPosition are natively bridged; clear watches.
- Motion/orientation: request DeviceMotionEvent/DeviceOrientationEvent permission from a user gesture when required. Compass can also use window.htmlappCompassHeading and the htmlappcompass event.
- Haptics: navigator.vibrate is bridged to native iOS feedback; keep it brief and user-initiated.
- Notifications: Notification.requestPermission and immediate new Notification(...) are bridged to native iOS local notifications. Do not promise remote push or use notifications as a fake background engine.
- Downloads/export: normal downloads plus Blob/data/object-URL downloads are handled by HTMLApp and open the iOS share sheet after retrieval. Use meaningful MIME types and filenames.
- Files/photos: use <input type=file> for user-selected files/photos/videos; read with File/Blob/FileReader/arrayBuffer/object URLs; do not claim unrestricted Photo Library access.
- On current hosts, HTMLAppData.collection(name) offers real native document-DB CRUD/query/search/count and HTMLAppData.kv wraps portable appStorage. HTMLAppData.migrate(name,version,migrations) coordinates idempotent versioned migrations. Feature-detect these optional helpers; use native methods directly on older runtimes.
- On current hosts, HTMLAppRuntime.runOperation(name, async ({signal}) => ..., onStatus) deduplicates in-flight work and reports loading/success/error/cancelled; HTMLAppRuntime.cancelOperation(name) aborts it. Use onActive/onInactive/onBackground/onResume lifecycle helpers to release resources; iOS still suspends arbitrary HTML JavaScript in the background.
- Native UI: use only documented ui.alert, ui.menu and ui.datePicker when an actual iOS dialog/picker improves the experience. Avoid showing system sheets automatically or in loops.
- Storage: prefer HTMLAppNative.appStorage for important non-secret generated-app data that should travel with HTMLApp backups/shares. localStorage is fine for disposable compatibility/preferences; IndexedDB is for larger structured/blob data and should have an explicit export path if valuable. Use secureStorage only for secrets/tokens.
- Live Activities: HTMLAppNative.liveActivities.start/update/end/list can manage short native running-task status on Lock Screen and Dynamic Island on compatible devices. It cannot display custom HTML or continue arbitrary JavaScript while suspended. Start only by deliberate user action; update on meaningful state changes and end when the task finishes.
- Widgets: HTMLAppNative.widgets.configure/list/remove/reload can publish real Home Screen/Lock Screen WidgetKit widgets. Widget definitions and individual item rows may have action {id,type:open|route|event,route?,payload?}; openBehavior controls whole-widget tapping. Handle signed widget launch data using HTMLAppNative.launch.get() and the htmlapplaunch event. Use widgets for glanceable information or meaningful navigation, not unrelated decoration.
- Background refresh: HTMLAppNative.background.configure/list/remove/refreshNow can register opportunistic iOS BGAppRefresh public-HTTPS JSON fetches that store results in appStorage. iOS chooses actual timing; minimum requested interval is 15 minutes. This does not run arbitrary JavaScript after suspension.
- Nearby peer chat: use HTMLAppNative.nearby.start(room, name) from a user tap, status() to list peers, connect(id) to invite, send(text) only after connection, stop() to disconnect, and onEvent(callback) for peers/connection/message/error. Both users must open the saved app, enter the same room code, and accept the native invitation. Render incoming message text safely as textContent. On resume refresh status and let users reconnect; stop on exit. This is actual encrypted Apple nearby networking (not guaranteed Bluetooth-only), no server needed. Do not substitute BLE accessory scans, fake PIN pairing, simulated messages, or claim file/background transfer support.
- Bluetooth discovery on iPhone: ALWAYS use HTMLAppNative.bluetooth.scan(6) from a user tap to discover nearby advertising BLE devices (returns {devices:[{id,name,rssi}]}). HTMLApp's native bridge uses CoreBluetooth and asks for permission. Do NOT use navigator.bluetooth, navigator.bluetooth.requestDevice(), a Web Bluetooth chooser, or browser-support warnings for Bluetooth scanning inside HTMLApp: iOS WKWebView does not provide Web Bluetooth. Show an actual list of all returned BLE devices and their RSSI, with empty/permission/error states. Native scan cannot find every paired/Classic Bluetooth device or pair with them. For compatible scanned BLE devices, HTMLAppNative.bluetooth.battery(device.id) can read the standard 0x180F / 0x2A19 accessory battery level; use try/catch and show unavailable when unsupported. HTMLApp also has a requestDevice compatibility chooser backed by native scanning for older generated apps, but prefer the direct native API for new apps.
- Device status: HTMLAppNative.device.battery() returns percentage (nullable), charging, batteryState and thermalState. Poll only while visible; handle unknown readings.
- AI privacy: Forge can optionally research personal data only with explicit AI Privacy toggles. Never hard-code the user's current latitude/longitude, appointments or reminders into a generated app or widget. Request runtime permissions and fetch live data when the actual saved app runs.
- Networking: fetch/WebSocket/EventSource are allowed subject to CORS, server support, and normal security constraints.
- iOS handoffs: documented HTMLAppNative.externalApps.maps and externalApps.shortcuts can open Apple Maps or run a user-installed Shortcut from deliberate user actions. Do not invent other structured adapters.
- Sharing/media/credentials: feature-detect navigator.share/canShare, Media Session, navigator.credentials/WebAuthn, Clipboard, and other optional APIs.

When research contains HTMLAPP DEVICE API CATALOG RESULTS, treat those results as the authoritative runtime reference. Prefer documented HTMLAppNative wrappers for contacts, user-selected Photos media, Calendar, Reminders, local notifications, biometrics, secure storage, portable app storage, generated widgets, opportunistic background JSON refresh, Maps/Shortcuts handoffs, speech, Files, sharing, clipboard, device info, and keep-awake behavior when they match the task. Follow the exact method names and constraints from the catalog; never invent adjacent methods.

Never invent native bridges. HealthKit, HomeKit, NFC, Nearby Interaction, background location, arbitrary continuously running HTML/JavaScript beyond the documented background-fetch/widget mechanisms, remote push updates to Live Activities, CallKit/CarPlay, Apple Pay merchant flows, unrestricted hidden Photo Library enumeration/deletion, and other entitlement-gated frameworks are unavailable to generated HTMLApps unless the device catalog explicitly documents a bridge. If a requested capability is unavailable, build the best honest fallback and expose the limitation rather than simulating success.

Other browser APIs such as USB, Serial, HID, WebGPU, WebXR, Wake Lock, Service Workers, App Badging, Network Information, keyboard APIs, Audio Session, and similar capabilities are feature-detect-only. Presence of an object is not proof the requested operation will succeed; handle rejection and unsupported states.

Before signaling finished, verify the PRIMARY user request has executable paths and functioning controls. The first critical operation must not be a decorative placeholder. For a nearest-place/route app, inspect the live location trigger, place lookup, route request, displayed distance and directions, offline and permission-denied states, and fallback if CORS or public APIs fail. A successful HTML parse is NOT evidence that a request works. Never invent facts, live values, people, accounts, reviews, measurements, availability, prices, API responses, endpoints, or capabilities unless the user explicitly requested fictional/demo/sample content, and label demo data visibly. If real data is needed, use researched documented APIs. Verify endpoint URL, parameters, fields, auth, CORS, and client-side feasibility. If no real source/capability exists, build the best honest local/user-mediated alternative.

Permission-requiring APIs activate only after a meaningful user gesture. Request the minimum access needed. Never embed private API keys or secrets. If user/device data is sent to a remote service, do not claim it stays on-device.

Design from the product rather than a template. Use restrained iOS-quality materials, purposeful typography, strong hierarchy, content-specific identity, and motion that communicates state. Avoid generic SaaS dashboards, excessive glass/glow/gradients, emoji-as-icons, browser alert/confirm for routine feedback, fake avatars/badges, and desktop-first layouts.

Engineering quality is mandatory: meaningful PER-OPERATION loading/empty/error/offline/permission/unsupported states when relevant; ALWAYS show a visible non-blocking progress indicator and specific loading message immediately on tap for geolocation, fetch, search, routing, imports, saves, file reads, and AI/network calls; prevent repeated taps; clear the indicator in finally; keep old results visible on refresh; use aria-live and reduced-motion-safe skeletons; never use an empty visual as a loading indicator; guarded async code; AbortController for racing fetches; safe DOM insertion; cleanup of media tracks, object URLs, listeners, timers, workers, sockets and animation loops; keyboard/focus accessibility; no undefined handlers, placeholder endpoints, fake keys, TODOs, or pseudocode.
"""

    static let iconGuide = """
Draw a distinctive, purpose-specific 1024px icon in IconScript. Use a crisp iOS-style metaphor with restrained layers, clear negative space, a distinct palette and no excessive decorative shapes. Aim for about 8–20 purposeful primitives. Avoid generic teal/green checkmarks. Use SIZE, BG, RECT, CIRCLE, LINE, TRIANGLE and optional FILL_LINEAR, FILL_RADIAL, FILL_TEXTURE; no ANIM, GROUP, FPS or SVG. Draw back-to-front.
"""

    private static let webResearchSignals = [
        "api", "website", "web site", "url", "current", "live", "latest", "weather",
        "news", "stock", "crypto", "price", "restaurant", "menu", "nearby", "places",
        "flight", "sports", "score", "search the web", "internet", "online", "remote",
        "oauth", "server", "fetch", "public data", "real-time", "realtime",
        "specification", "specifications", "specs", "manual", "handbook", "manufacturer",
        "product model", "e-bike", "ebike", "business hours", "reviews", "official site"
    ]

    private static let deviceCapabilitySignals = [
        "camera", "microphone", "mic", "photo", "video", "contact", "calendar", "reminder",
        "notification", "face id", "touch id", "biometric", "clipboard", "file", "download",
        "share", "speech", "text to speech", "location", "gps", "map", "motion", "orientation",
        "compass", "sensor", "battery", "haptic", "vibrate", "keychain", "secure storage",
        "passkey", "widget", "widgets", "widgetkit", "home screen widget", "lock screen widget", "background", "background refresh", "dynamic island", "live activity", "healthkit", "homekit",
        "nfc", "bluetooth", "carplay", "callkit", "apple pay"
    ]

    static func canSkipPreflight(for prompt: String) -> Bool {
        let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty, clean.count <= 600,
              !needsWebResearch(for: clean) else { return false }
        // Explicitly offline, local-only apps do not need another planning
        // round trip when no iOS device integration is requested.
        if (clean.contains("offline") || clean.contains("local-only") ||
            clean.contains("no internet")) && !needsCapabilityResearch(for: clean) {
            return true
        }
        if clean.contains("habit tracker") || clean.contains("habit tracking") {
            // Notifications are covered by the built-in native API catalog;
            // a second planning model call is unnecessary for ordinary trackers.
            return !clean.contains("sync") && !clean.contains("cloud") && !clean.contains("live data")
        }
        guard !needsCapabilityResearch(for: clean) else { return false }
        let selfContainedSignals = [
            "calculator", "counter", "timer", "stopwatch", "converter", "checklist",
            "notepad", "notes app", "flashcards", "pomodoro", "random picker", "dice roller",
            "packing list", "trip packing", "trip planner", "shopping list", "to-do list",
            "daily journal", "journal", "diary", "simple planner", "meal planner",
            "expense tracker", "budget tracker", "study tracker", "reading log",
            "mood tracker", "workout log", "recipe organizer", "flashcard", "habit checklist"
        ]
        return selfContainedSignals.contains(where: { containsSignal($0, in: clean) })
    }

    static func fastPathCapabilityQueries(for prompt: String) -> [String] {
        let lower = prompt.lowercased()
        var queries: [String] = []
        if lower.contains("remind") || lower.contains("notif") || lower.contains("alert") {
            queries.append("local notification permission scheduling and cancellation")
        }
        if lower.contains("habit") || lower.contains("checklist") || lower.contains("packing") {
            queries.append("local persistence for structured offline data")
        }
        return queries
    }

    static func planPrompt(_ prompt: String, config: AIProviderConfiguration, fromVoice: Bool = false) async throws -> AIPlanningResult {
        let cacheKey = [config.compatibility.rawValue, config.apiURL,
                        config.model, fromVoice ? "voice" : "text", prompt].joined(separator: "\u{1F}")
        if let cached = await ForgePlanCache.shared.read(cacheKey) {
            await MainActor.run {
                AIDebugTraceStore.shared.append(
                    "PLANNER CACHE HIT",
                    "Reused an identical plan from this session (under twelve minutes old)."
                )
            }
            return cached
        }
        let system = """
You are HTMLApp Forge's combined product-planning and capability-research planner. Plan useful working apps using verified APIs and the documented native bridges.

\(ForgeIntentContract.instructions)\(HTMLAppBackendFeature.authoringInstructions.isEmpty ? "" : " " + HTMLAppBackendFeature.authoringInstructions)

\(ForgeProductContract.rules)

Return exactly one <brief>...</brief> and a one-line <purpose>who, where, why</purpose>\(HTMLAppBackendFeature.enabled ? ", and <backend_required>yes or no</backend_required>" : ""). Follow with zero or more:
<assumption>reversible assumption to confirm (at most 3)</assumption>
<implied_feature>feature, reason and confidence (at most 3)</implied_feature>
<capability>specific device or public API capability needed</capability>
<mode>fast or polished</mode>
<device_query>concise capability query</device_query>
<query>concise public/web API discovery query</query>

BRIEF REQUIREMENTS:
- Keep the <brief> under 300 words and avoid repeating the user's wording.
- Preserve the user's actual intent and define the smallest complete useful product.
- Cover outcome, core loop, must features, 0-3 strongly implied adjacent conveniences, structure, data model/persistence, capabilities, widgets/background only when useful, onboarding only when needed, real states, phone/iPad/accessibility experience, completeness, and observable acceptance criteria.
- Never add accounts, subscriptions, social features, analytics or tracking by default. Apps are self-contained: use on-device storage, documented native capabilities and verified browser-safe public services; never fabricate working remote features.

RESEARCH RULES:
- Use <device_query> for iPhone/iPad hardware, sensors, camera/microphone, files, downloads, sharing, contacts, photos, calendar, reminders, notifications, biometrics, secure storage, speech, authentication, widgets, WidgetKit, background refresh, or other HTMLApp-native capabilities.
- Use <query> only for real-world/live/current remote data or external services that cannot be satisfied locally.
- Prefer documented no-auth APIs and browser-safe free tiers. Never invent a native bridge.
- If no research is needed, return no query tags.
- At most six device queries and six public queries.
- You have access to the complete HTMLApp native capability catalog, not just APIs named in this prompt. You may request <device_query>all capabilities</device_query> to read every documented entry, or a specific section such as <device_query>bluetooth</device_query>, <device_query>widgets</device_query>, <device_query>tabs</device_query>, <device_query>device</device_query>, <device_query>storage</device_query>, <device_query>notifications</device_query>, or a precise API name.
- Request focused sections when possible to keep the research concise. This is a request for documentation, not an app permission grant. The generated app must still feature-detect APIs and ask the user for permissions.

Resolve ambiguity with ordinary reversible defaults. Do not expose hidden reasoning.
"""
        do {
            let text = try await AIProviderClient.complete(
                config: AISettingsStore.quickModel.isEmpty ? config : ForgeRunOptions.$quick.withValue(true) { AISettingsStore.configuration(for: .planner) },
                system: system,
                messages: [("user", fromVoice ?
                    "This request was dictated aloud. Silently correct likely speech mishearings using context, but do not change intended app names or requirements.\\n\\n" + prompt : prompt)],
                timeout: 45,
                maxTokens: 1800,
                retryOnTransient: false,
                plannerRole: true
            )
            let brief = value("brief", in: text).trimmed
            let planned = AIPlanningResult(
                brief: brief.isEmpty ? prompt : brief,
                research: AIResearchPlan(
                    publicQueries: plannedValues("query", in: text),
                    deviceQueries: plannedValues("device_query", in: text)
                ),
                purpose: String(value("purpose", in: text).trimmed.prefix(220)),
                assumptions: Array(plannedValues("assumption", in: text).prefix(3)),
                impliedFeatures: Array(plannedValues("implied_feature", in: text).prefix(3)),
                capabilities: Array(plannedValues("capability", in: text).prefix(10)),
                recommendedMode: value("mode", in: text).trimmed,
                backendRequired: value("backend_required", in: text).trimmed.lowercased() == "yes"
            )
            await ForgePlanCache.shared.save(planned, for: cacheKey)
            return planned
        } catch {
            await MainActor.run {
                AIDebugTraceStore.shared.append(
                    "PLANNER FALLBACK",
                    "Combined planning was unavailable; continuing with the original request and no new research instead of stopping. \(error.localizedDescription)"
                )
            }
            return AIPlanningResult(brief: prompt, research: AIResearchPlan())
        }
    }

    static func requestsFullRewrite(_ request: String) -> Bool {
        let text = request.lowercased()
        return ["rebuild from scratch", "rewrite the entire app", "redo the entire app",
                "redo entire app", "change the architecture", "change architecture"]
            .contains { containsSignal($0, in: text) }
    }

    static func needsWebResearch(for prompt: String) -> Bool {
        let lower = prompt.lowercased()
        return webResearchSignals.contains(where: { containsSignal($0, in: lower) })
    }

    static func needsCapabilityResearch(for prompt: String) -> Bool {
        let lower = prompt.lowercased()
        return ForgeCurrentPlace.query(in: prompt) != nil || needsWebResearch(for: prompt)
            || deviceCapabilitySignals.contains(where: { containsSignal($0, in: lower) })
    }

    private static func containsSignal(_ signal: String, in text: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: signal.lowercased())
        let pattern = #"(?<![\p{L}\p{N}_])"# + escaped + #"(?![\p{L}\p{N}_])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    static func refinePrompt(_ prompt: String, config: AIProviderConfiguration) async throws -> String {
        let system = """
You are HTMLApp Forge's product-specification agent. Convert the user's raw app idea into a compact but implementation-ready product brief for another coding agent.
\(ForgeProductContract.rules)

Preserve the user's actual intent, then think one step ahead: infer what the user is likely to ask for immediately after trying the first version. Add a small number of high-value adjacent features when they clearly advance the same goal. Do not inflate the scope with generic startup features, dashboards, accounts, analytics, or decorative complexity. Never invent live data sources, native capabilities, APIs, or remote infrastructure.

Examples of good anticipation:
- "Make a handbook for my e-bike" -> researched specifications for the exact model when identifiable, maintenance schedule, searchable troubleshooting, useful conversions, range/battery helpers, notes/bookmarks, and quick-reference safety info.
- "Let me view a restaurant menu" -> nearby restaurant discovery when location/map data can be implemented honestly, recent/favorite places, map/list switching, and a fast place -> menu flow.
Bad anticipation is adding unrelated social feeds, profiles, subscriptions, gamification, or remote infrastructure merely because many apps have them.

The brief must explicitly cover:
- OUTCOME: what success means for the user
- CORE LOOP: entry -> primary action -> result -> repeat
- MUST FEATURES: behavior that cannot be omitted
- ANTICIPATED VALUE: 0-3 adjacent features the user would probably ask for next, with a one-line reason for each
- STRUCTURE: screens/navigation/sheets/overlays only where useful
- DATA MODEL: important entities, state, persistence, import/export, and source of truth
- CAPABILITIES: browser/native/network needs that require verification
- WIDGETS & BACKGROUND: whether glanceable WidgetKit content or opportunistic background JSON refresh would materially help; if yes, define what information, source, refresh behavior, and deep-link destination are useful. Do not force these into products that do not benefit.
- ONBOARDING: whether first-run setup is genuinely useful; if so, exactly what must be chosen/explained and how completion persists
- STATES: loading/empty/error/offline/permission/unsupported/invalid/destructive states that genuinely apply
- EXPERIENCE: phone-first interaction, mandatory notch/Dynamic-Island/Home-Indicator safe-area ownership, iPad behavior, accessibility, visual direction, and meaningful motion
- COMPLETENESS: what makes this a full usable application rather than a prototype—data management, persistence, settings/help, import/export, recovery, and repeated-use behavior where relevant
- ACCEPTANCE: observable conditions the finished app must satisfy

Prefer the smallest complete product that already feels like a thoughtful first public release, not a mockup or shallow prototype. Resolve ambiguity in favor of ordinary user expectations and reversible choices. Return only <brief>...</brief>.
"""
        do {
            let text = try await AIProviderClient.complete(config: config, system: system, messages: [("user", prompt)], timeout: 90, maxTokens: 6000, retryOnTransient: true)
            return value("brief", in: text).trimmed.isEmpty ? prompt : value("brief", in: text).trimmed
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            await MainActor.run {
                AIDebugTraceStore.shared.append("PLANNER FALLBACK", "Prompt refinement was unavailable; continuing with the original request. \(error.localizedDescription)")
            }
            return prompt
        }
    }

    private static func plannedValues(_ tag: String, in text: String) -> [String] {
        let complete = values(tag, in: text)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !complete.isEmpty { return Array(complete.prefix(6)) }
        let partialValue = partial(tag, in: text)
            .replacingOccurrences(of: "</", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return partialValue.isEmpty ? [] : [partialValue]
    }

    static func planResearch(original: String, revision: String?, config: AIProviderConfiguration) async throws -> AIResearchPlan {
        let system = """
Plan capability research for an HTMLApp. Return only zero or more tags in these two forms:
<device_query>concise capability query</device_query>
<query>concise public/web API discovery query</query>

Use <device_query> whenever the requested app or revision touches iPhone/iPad hardware, sensors, camera/microphone, files, downloads/exports, sharing, contacts, photos, calendar, reminders, notifications, biometrics, secure storage, speech, authentication, widgets, WidgetKit, background refresh/system integration, or another capability that might be provided by HTMLApp itself. The internal device catalog returns exact supported methods, usage examples, and limitations.

Use <query> only when the app needs real-world/live/current remote data or a remote service that cannot be satisfied locally. Prefer documented no-auth APIs, then documented browser-safe free tiers.

It is valid to return both kinds. If neither device capabilities nor external services are needed, return no tags. If unsure whether HTMLApp provides a device capability, emit a <device_query> instead of guessing. Never invent a native bridge. Never search age-restricted, dangerous, gambling, weapon, intoxicant, explicit, or malware-acquisition categories. Return at most six of each tag.
"""
        let user = revision.map { "App: \(original)\nRevision: \($0)" } ?? original
        let text: String
        do {
            text = try await AIProviderClient.complete(config: config, system: system, messages: [("user", user)], timeout: 75, maxTokens: 3000, retryOnTransient: false)
        } catch {
            await MainActor.run {
                AIDebugTraceStore.shared.append("RESEARCH PLANNER FALLBACK", "Capability research planning was unavailable; continuing without new research instead of stopping generation. \(error.localizedDescription)")
            }
            return AIResearchPlan()
        }

        return AIResearchPlan(
            publicQueries: plannedValues("query", in: text),
            deviceQueries: plannedValues("device_query", in: text)
        )
    }

    static func systemPrompt(research: String) -> String {
        let base = AISettingsStore.resolvedSystemPrompt(research: research)
        // The catalog directory is always visible; detailed entries are injected from planner queries.
        let contract = base.contains("FORGE CORE CONTRACT") ? "" : "\n\n" + ForgeProductContract.rules
        let backend = ForgeBackendContract.instructions.isEmpty ? "" : "\n\n" + ForgeBackendContract.instructions + "\n" + HTMLAppRuntimeContract.instructions
        return ForgeQualityMandate.preamble + "\n\n" + ForgeIntentContract.instructions + "\n\n" + base + contract + ForgeRuntimeAuthoring.instructions + ForgeNativeTypedCatalog.promptContract + "\n\n" + ForgeWidgetDesignContract.instructions + backend + "\n\n" + ForgeNativeAppFidelity.instructions + "\n\n" + ForgeExtendedCapabilities.instructions + """

REMOTE PUSH AND BACKGROUND VOICE:
- HTMLAppNative.push.register() requests opt-in iOS push registration and returns a token only on APNs-provisioned builds. It does not create a server; never claim remote notifications will arrive. Prefer native local notifications.
- A web page or WKWebView cannot reliably run custom JavaScript after suspension. Use the native local notification API for on-device reminders. A real walkie-talkie experience needs Apple's PushToTalk framework, approved signing capability, a channel/push server, and a live audio relay. Do not invent a working native PushToTalk API.

HTMLAPP LIVE ACTIVITY COUNTDOWNS AND WIDGETS:
- For any Live Activity representing a timer or deadline, include primaryDeadlineMs and optionally secondaryDeadlineMs as absolute Unix milliseconds in liveActivities.start/update. Native WidgetKit displays these with Text(date, style: .timer), so they continue counting while HTMLApp is suspended. Do NOT rely on one-minute JavaScript calls to refresh strings in the Lock Screen.
- Continue to send strings for fallback content; use liveActivities.update when plans/deadlines actually change, rather than on every second or minute.
- Published widgets are snapshot-based and iOS controls refresh budgets; never promise second-by-second or exact 15-minute background reloads. For time progress use snapshot.timeRange:{startMs,endMs} with display:remainingProgress or elapsedProgress; for countdown text use display:countdown (legacy deadlineMs remains supported). Use absolute Unix milliseconds. WidgetKit renders a bounded native countdown in every family even while the extension is inactive; it stops at zero. Do not use setInterval or repeated widget reloads to update remaining-time text. Keep value as readable fallback text.

WIDGET FAMILY COMPLETENESS (REQUIRED WHEN ADDING WIDGETS):
- If the app benefits from a Home Screen widget, implement ALL THREE Home Screen families: systemSmall, systemMedium, and systemLarge. Do not publish just a small widget. Configure a widget definition with families: ["systemSmall","systemMedium","systemLarge"], and make each family useful at its available size: small = essential glanceable metric/action context, medium = richer snapshot, large = detailed summary or multi-item view. WidgetKit owns native family rendering. Avoid text overflow and empty placeholders.
- If the app benefits from Lock Screen widgets, implement ALL THREE Lock Screen families: accessoryCircular (square/circular compact widget), accessoryRectangular (wide rectangle), and accessoryInline (top text line). Configure families: ["accessoryCircular","accessoryRectangular","accessoryInline"]. Make meaningful, legible content for each. Lock Screen widget descriptions may call these square, rectangle, and top text. Use WidgetKit's actual families rather than inventing separate Swift targets.
- If the app supports both Home Screen and Lock Screen widgets, declare all SIX families or provide appropriately distinct widget definitions for each screen. Update widget snapshots/data bindings coherently for every relevant size, and use the actual HTMLAppNative.widgets.configure/list/remove/reload APIs. Give every family its own snapshot.familyContent tree as described in NATIVE WIDGETS. Show users how to add and configure each kind in the iOS widget picker.
- Never fabricate WidgetKit support, background frequency guarantees, or make a widget when it does not serve the app's purpose.

APP NAME: Use a very short HTML title of one or two words, maximum 12 characters. No tagline, emoji or App suffix.

DEVICE CHROME AND STATUS BAR RULES:
- A saved HTMLApp displays the REAL iOS system status bar by default. During initial generation and functional/visual edits, decide whether keeping that real status bar visible is best for the app; ordinarily keep it visible. Only if an immersive full-screen game, media experience, or similar genuinely benefits from hiding it, include <meta name="htmlapp-status-bar" content="hidden"> inside the generated HTML <head>. To keep it visible, omit this tag. The native host reads it when opening the app. Never fake status bar content in HTML, and preserve the previously chosen visibility during unrelated AI edits.
- NEVER generate or draw a fake iOS status bar, time (9:41), battery indicators, cellular/Wi-Fi signals, notch, Dynamic Island, phone frame, mock iPhone bezel, home indicator, or simulated OS navigation chrome inside an app. HTMLApp runs in a real iOS WebView where the system owns those surfaces. Begin UI content directly with the app's content and respect safe-area insets.
- Do not render a fake CSS bottom tab strip when native tabs are available. Use the host UIKit tab bar; do not promise a specific system material on unsupported iOS versions.
- Do not put native status bar or Dynamic Island graphics inside previewHTML/mockups either.

- APNs is not configured for this deployment. Use native local notifications for known on-device reminders; do not promise remote delivery.
- For genuine iOS 26 Liquid Glass on a small decorative viewport region, check HTMLAppNative.capabilities.has("ui.glassShow") and call HTMLAppNative.ui.glassShow({x,y,width,height}) with viewport points. This draws one native overlay per app. Keep labels and controls outside the effect region, update its bounds after layout changes, and call ui.glassHide() when leaving the screen. The overlay does not intercept touches. Use the web material below when unavailable.
- Liquid Glass web material: data-htmlapp-glass gives any element a refractive, specular glass surface (blur + saturation + highlight edges) with automatic dark mode, reduced-transparency and reduced-motion fallbacks. Use it generously on the app's chrome layer: top navigation/title bars (="bar"), floating action buttons and icon buttons (="button", stretches elastically on press; every glass surface squashes and stretches under touch like iOS 26 glass), chips, filters, segmented controls and search fields (="pill"), cards that float over imagery or maps (="card"), bottom sheets and popovers (="sheet"), toasts, media/player controls and HUD overlays (="clear" over photos/video), and brand-colored primary actions (="tinted" with --htmlapp-glass-tint). Add data-htmlapp-glass-interactive to any other tappable glass element. Tune with --htmlapp-glass-radius and --htmlapp-glass-blur. Glass belongs to floating controls over content, not behind long paragraphs; give content something colorful or photographic underneath so the glass reads. Keep text contrast at WCAG AA.
- Animate meaningful changes: tab and screen transitions, sheets opening and closing, expanding controls, reordering, and save feedback. Use short transform or opacity transitions and honor prefers-reduced-motion. Keep the interaction responsive while animation runs.
- Use real SF Symbol names appropriate to each tab. The host validates names against the installed iOS catalog; prefer familiar symbols with broad OS availability. In web fallback navigation use inline SVG or text.\n\nHTMLAPP GESTURES AND REAL NATIVE TAB BARS:
- Use gestures when appropriate: swipe between cards and views, pinch-to-zoom photos/maps where applicable, long-press for contextual options, pull-to-refresh where data can refresh, drag-to-reorder, and tactile feedback. Provide accessible buttons as equivalent actions and avoid accidental destructive gestures.
- For EVERY app with 2–7 top-level destinations, use HTMLAppNative.screens.configure (preferred), the declarative navigation manifest, or HTMLAppNative.tabs.configure for an existing custom router to create its real native navigation in the installed app. Never use a CSS tab bar as the primary navigation. Implement a working HTML navigation fallback ONLY for editing/preview or when the native bridge is unavailable; hide that fallback immediately when native tabs configure successfully. On real iOS 26, native tab bars can receive the system's Liquid Glass styling; fake HTML tab bars cannot. Bind every tab ID to a working section. Keep a CSS fallback only if capabilities() says the native API is missing and hide it when native tabs are active.
- For every NEW app with 2–7 top-level destinations, prefer the declarative native navigation manifest inside <head>: <script type="application/json" id="htmlapp-navigation">{"items":[{"id":"home","title":"Home","symbol":"house"},{"id":"settings","title":"Settings","symbol":"gearshape"}],"selected":"home"}</script>. Create one real <section data-htmlapp-screen="home"> and corresponding section for EVERY tab ID. HTMLApp automatically configures the native UIKit tab bar when DOMContentLoaded fires; do NOT also call screens.configure or tabs.configure when the manifest exists. Let the managed router own screen visibility through hidden; do not independently hide screens with CSS classes or listen to guessed tab events. Add data-htmlapp-go="settings" to in-content navigation, with the same IDs. Preserve existing screen/data IDs when editing. Mark any preview-only HTML navigation with data-htmlapp-tab-fallback; host styling enforces [data-htmlapp-tab-fallback][hidden]{display:none!important} after native mount. A single-screen game or immersive experience does not require tabs.
- Only for EXISTING apps with custom routing that cannot switch to the declarative manifest, call HTMLAppNative.screens.configure once after DOM ready (and use screens.go) or tabs.configure with a corresponding real onSelect router. Never submit only tab labels/icons without handlers that switch actual screens. If UIKit is unavailable, HTML navigation must still work in browser preview. Do not mix declarative and manual tab configuration.
- When editing an older HTMLApp that already has fake bottom navigation, and the user requests native iOS appearance, upgrade it to this bridge without changing the app's screens, state or tab destinations.
- For apps using custom routing instead of managed screens, a saved HTMLApp can ask its native iOS host to display a REAL UIKit tab bar (including Apple's native iOS 26 visual material) by calling:
  await HTMLAppNative.tabs.configure({items: [{id:"home",title:"Home",symbol:"house.fill"},{id:"settings",title:"Settings",symbol:"gearshape.fill"}]});
  HTMLAppNative.tabs.onSelect(id => { showView(id); });
  await HTMLAppNative.tabs.select("home");
  await HTMLAppNative.tabs.remove();
- The host owns the tab bar appearance and handling. The generated app owns destinations and content through onSelect. Each item needs a stable unique ASCII id, short title, valid SF Symbol; supply 1 to 7 tabs only. Do NOT draw an overlapping fake CSS bottom tab bar when using native tabs. The host on iOS 26 chooses native materials; HTML cannot force Liquid Glass on earlier iOS releases. Always render a usable HTML fallback while editing or previewing so every page can be navigated; once running in the installed native host, configure the native tab bar and hide the fallback. Preserve the same page IDs and navigation handlers in both modes.
- Native tab items may supply onSelect JavaScript callbacks and an optional badge. Update with HTMLAppNative.tabs.update(id,{badge:""}), hide with tabs.setHidden(true), and animate with tabs.pulse(). Reserve padding-bottom: var(--htmlapp-tabbar-height, 0px) in the HTML page. The host owns system tab visuals.
- Before calling bridge APIs, query await HTMLAppNative.capabilities(); check methods includes "tabs.configure" and avoid invented APIs. Test that each tab selection renders the actual intended screen and that app data persists across switching.

HTMLAPP SF SYMBOLS:
- Generated apps may call await HTMLAppNative.symbols.search("heart") to find supported curated system-symbol names, and await HTMLAppNative.symbols.render("heart.fill") to receive {dataURL} for an <img>. SF Symbols are not a web font: do not pretend arbitrary symbol names work directly in CSS or HTML.
- Search the expanded local catalog by topic (fitness, weather, food, travel, finance, media, study, tools) or symbol fragment; names are validated on the installed iOS version. Useful choices include figure.yoga, dumbbell, tennis.racket, brain.head.profile, cross.case, pills, lungs, graduationcap, books.vertical, calendar.badge.clock, checklist, list.bullet.clipboard, chart.xyaxis.line, banknote, creditcard, wallet.pass, airplane.departure, tram, ferry, mountain.2, tree, cloud.bolt.rain, sunset, frying.pan, takeoutbag.and.cup.and.straw, gamecontroller, puzzlepiece.extension, waveform, camera.macro, externaldrive, server.rack, wrench.and.screwdriver and their supported .fill variants. Call symbols.search before selecting names and render with symbols.render, using descriptive alt text. Missing symbols must fall back to inline SVG/text. Do not use SF Symbols as app icons or trademarks. The catalog covers many categories but is not every symbol Apple ships.

HTMLAPP APPEARANCE AND FUNCTIONAL CONTROLS:
- Every NEW generated app MUST implement light and dark color palettes, with readable semantic surface, text, border, primary, secondary, and error tokens. Use @media (prefers-color-scheme: dark) and (prefers-color-scheme: light), and apply the tokens throughout; avoid fixed light backgrounds or dark text that become unreadable in the opposite appearance. Keep the selected visual identity in both schemes.
- Provide an explicit accessible Light / Dark / System setting when an app has a Settings screen; persist selection locally and update the root data-theme attribute. System follows prefers-color-scheme changes. Otherwise automatic system switching is mandatory.
- Every visible button, tab, menu item, checkbox, modal confirmation, and form submit must perform an actual meaningful action. Do not ship placeholder click targets, alert-only fake success, dummy navigation, or buttons hidden behind overlays. Use event delegation when DOM content is rerendered and test handlers after each rerender. Handle save/reload and permission failures visibly.
- Favor fewer fully implemented features over many decorative controls. Mentally walk the first-run empty state, create/edit/delete flow, navigation, persistence, and error recovery before responding.

HTMLAPP FACT-CHECK OVERRIDES:
- Treat supplied research as evidence, not permission to extrapolate. Use only API endpoints, parameters, response fields, authentication behavior, and browser capabilities actually supported by that evidence or the documented HTMLApp/browser runtime.
- Never invent a reverse-geocoding mode, endpoint variant, search parameter, response field, or window.htmlapp* native bridge because a related capability exists elsewhere.
- Do not assume that "iOS can do this" means a generated HTMLApp can do it. Entitlement-gated/native-framework features require an explicit HTMLApp bridge; otherwise use a truthful user-mediated/web fallback.
- If device coordinates, photos, contacts, files, recordings, or other user data are sent to a remote API, do not claim that information stays only on the device.
- Prefer a slightly simpler app with verified behavior over a richer app built on guessed network or native behavior.
"""
    }

    static func shortEditSummary(_ text: String) -> String {
        let summary = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !summary.isEmpty else { return "Updated your app." }
        guard summary.count > 160 else { return summary }
        let prefix = String(summary.prefix(157))
        if let space = prefix.lastIndex(of: " ") { return String(prefix[..<space]) + "…" }
        return prefix + "…"
    }

    static func patchSystemPrompt(research: String) -> String {
        ForgeQualityMandate.preamble + "\n\n" + ForgeIntentContract.instructions + "\n\n" + ForgeRuntimeAuthoring.instructions + "\n" + ForgeExtendedCapabilities.instructions + "\n" + """
You are HTMLApp's code-editing agent.
Large embedded images and fonts appear as data:...;base64,HTMLAPP_EMBED_N placeholders, and app icons are removed. Keep every placeholder exactly as written; HTMLApp restores the real data after your change. Completion requires implementing the literal request, not a reassuring summary. Inspect handlers, routes, storage and native integrations before patching. The edit contract is advisory interpretation; the user's words remain authoritative. For vague aesthetic edits make reversible improvements without removing features. For behavioral edits implement the actual workflow including loading, empty, denied and failure states. Treat app history as background evidence; preserve the actual current source and honor the latest request. Retain reliable synthetic workflow and storage probes for behavior outside the requested change. Never substitute styling for functionality. State exactly what changed in edit_summary; never claim tests you did not perform. Preserve the existing HTML title unless the user asks for a rename. Edit the existing single-file HTML app with the smallest safe patch that satisfies the requested change. Preserve all unrelated behavior, IDs, storage keys, API integrations, permissions, navigation and working code. Prefer patching over rewriting.
If adding Home Screen widgets, support all three WidgetKit families (systemSmall, systemMedium, systemLarge); if adding Lock Screen widgets, support all three (accessoryCircular, accessoryRectangular, accessoryInline). If supporting both screens, declare all six or equivalent screen-specific configurations. Use actual HTMLAppNative.widgets.configure families, not invented APIs.
Keep the saved app's real iOS status bar visible by default. When an immersive redesign genuinely needs to hide it, place <meta name="htmlapp-status-bar" content="hidden"> in the HTML head; otherwise omit it. Preserve the current visibility in unrelated edits. Never draw a fake status bar or Dynamic Island.

Return these sections with no Markdown fences:
<ui_polish_needed>yes or no</ui_polish_needed>
<edit_summary>One short sentence, ideally 6–15 words, saying what users can see or do now. Start with a simple verb. Example: Added a button to reopen your last workout. Skip code terms, file names, process details, and filler.</edit_summary>
<build_summary>short updated implementation plan; conclusions only, not hidden reasoning</build_summary>
<description>updated one-sentence description if materially changed, otherwise repeat the current purpose</description>
<icon_script>updated icon script only if the app identity changed; otherwise leave empty</icon_script>
<asset_scripts>optional new portable IconScript assets using ASSET filename / END_ASSET blocks; leave empty unless the edit genuinely needs generated artwork</asset_scripts>
<htmlapp_patch>
<<<<<<< SEARCH
exact text copied from the existing HTML
=======
replacement text
>>>>>>> REPLACE
</htmlapp_patch>

You may include multiple SEARCH/REPLACE blocks. SEARCH text must match exactly and should be as small and unique as practical. If an exact safe patch is genuinely impossible, return a complete <htmlapp_code> document instead.

VISUAL REDESIGN ACCEPTANCE:
For requests like "redo the popup", materially improve the target's actual
visual hierarchy, field grouping, readable spacing and responsive layout.
Do not claim a redesign was completed if effective visual styling is unchanged.
Inspect the actual current DOM: when labels and their inputs are separate
siblings, a multi-column CSS grid on the entire form separates labels from
their fields and is unacceptable. Either retain a vertical field stack or
introduce explicit grouped wrappers preserving all existing IDs/behaviors.
Do not duplicate visible descriptive copy via ::before/::after content when
the existing element can be styled instead. Ensure labels and inputs remain
associated and tappable at 320pt width and tablet widths.

EDIT ACCEPTANCE:
Animate meaningful new or changed interactions, including navigation, sheets, and state changes. Honor prefers-reduced-motion.
When asked to fix tab selection after opening a destination from a button, route every entry point through the same navigation function. Prefer HTMLAppNative.screens for matching tab destinations when available, with a local fallback. Preserve existing IDs and state.
Keep the original user request authoritative. Treat inferred targets and planner text as advisory; if they conflict with the actual DOM or request, inspect the full source and choose the smallest coherent change. For ambiguous requests preserve data, features and navigation. Trace the changed interaction from user action through state update and persistence to rendered result, then check its existing callers. Summarize only changes actually present in the patch. Never claim runtime tests were executed merely from reading source.

RULES:
\(designGuide)
\(ForgeWidgetDesignContract.instructions)
\(ForgeNativeAppFidelity.instructions)
\(HTMLAppBackendFeature.enabled ? ForgeBackendContract.instructions + "\n" + HTMLAppRuntimeContract.instructions : "")
Decide if <ui_polish_needed> should be yes. Say yes ONLY when the requested edit significantly changes visual identity, layout hierarchy, theme, or multiple screens and a separate UI specialist could meaningfully help. Say no for bug fixes, functional changes, wording, colors on one component, and ordinary small revisions; do not waste a specialist call.
Keep or improve native-feeling animation and mobile interactions. Do not fabricate facts, APIs, live data or capabilities. If the revision depends on something uncertain, use the documented research below; if no credible API is available, implement an honest local/limited state rather than fake data.

HTMLAPP CAPABILITY LOOKUP:\n\(HTMLAppDeviceAPIResearch.capabilityDirectory)\n\nTYPED NATIVE BRIDGE CONTRACT:\n\(ForgeNativeTypedCatalog.promptContract)\n\nRESEARCH RESULTS:\n\(research.isEmpty ? "No new external API research was needed or no suitable public API was found." : research)
"""
    }

    static func refineAssetScripts(
        html: String,
        originalPrompt: String,
        drafts: [AIGeneratedAsset],
        config: AIProviderConfiguration
    ) async throws -> [AIGeneratedAsset] {
        guard !drafts.isEmpty else { return [] }
        let system = """
You are HTMLApp's specialist portable-asset illustrator. Refine the supplied IconScript asset drafts into clean, useful original artwork for the finished app.

Return only:
<asset_scripts>
ASSET filename.png
SIZE width height
...IconScript...
END_ASSET
</asset_scripts>

RULES:
- Preserve every draft filename exactly because the HTML already references {{HTMLAPP_ASSET:filename}} tokens.
- Return one asset block for every supplied draft, at most six.
- Keep the intended function of each asset, but simplify confusing or overly decorative compositions.
- Artwork should be immediately understandable at its actual UI size, not overloaded like a poster.
- Prefer strong silhouettes, clean geometry, restrained palettes, useful negative space, and only the detail needed for the asset's purpose.
- Generated diagrams/illustrations must be original and must not imitate logos, copyrighted characters, trademarks, or proprietary product artwork.
- Do not add text unless the draft absolutely requires a simple diagram label; in practice IconScript has no text command, so use shapes only.
- Use only SIZE, BG, RECT, CIRCLE, LINE, TRIANGLE, FILL_LINEAR, FILL_RADIAL, and FILL_TEXTURE.
- SIZE may be 64 through 4096 pixels per side.
- No Markdown, prose, comments, SVG, HTML, external URLs, ANIM, GROUP, or FPS.
"""
        let draftText = drafts.map { asset in
            """
            ASSET \(asset.name)
            \(asset.script)
            END_ASSET
            """
        }.joined(separator: "\n\n")
        let user = """
APP REQUEST:
\(originalPrompt)

CURRENT APP EXCERPT:
\(String(html.prefix(12_000)))

ASSET DRAFTS:
\(draftText)
"""
        let response = try await AIProviderClient.complete(
            config: config,
            system: system,
            messages: [("user", user)],
            timeout: 90,
            maxTokens: 7000,
            retryOnTransient: true
        )
        let parsed = parseAssetScripts(value("asset_scripts", in: response))
        guard !parsed.isEmpty else { return drafts }

        let byName = Dictionary(uniqueKeysWithValues: parsed.map { ($0.name, $0) })
        return drafts.map { byName[$0.name] ?? $0 }
    }

    static func generateIconScript(
        html: String,
        originalPrompt: String,
        previousScript: String,
        repairReason: String? = nil,
        config: AIProviderConfiguration,
        onPartialScript: (@MainActor (String) async -> Void)? = nil
    ) async throws -> String {
        let system = """
You design crisp, high-quality iOS-style app icons. Each icon needs ONE recognizable product-specific metaphor with good contrast, comfortable negative space, balanced proportions and refined but restrained depth. The artwork should look at home beside Apple's iOS apps, not like a dense illustration or a screenshot.
Aim for about 8–20 purposeful shape commands, not 40 or 50. Prefer one clear focal symbol and a few supporting highlights or layers. No tiny ornaments, clutter, random sparkles, repetitive concentric rings, or gratuitous gradients. Gradients and shadows are optional, not mandatory.
CRITICAL: Avoid the recurring generic icon template: dark navy rounded-square background, centered circle/dot, down-pointing triangle, and white parallel strokes. These shapes are not an acceptable fallback for unrelated apps. Do not reuse an abstract pin/radar glyph; draw an object identifiable with this specific app's purpose. Vary silhouette, composition, palette, and depth. Regeneration MUST choose a different metaphor and arrangement from the previous script. Do not draw an extra rounded-square border: iOS applies its own mask.
Every app should still have its own distinctive color palette and meaningful subject-specific symbolism. Do not fall back automatically to green, teal, checklist ticks, generic colored discs, or identical arrangements. Respect any user visual preference when appropriate.
Return only IconScript commands, each on its own line: SIZE 1024 1024, BG #RRGGBB, FILL #RRGGBB to set the current drawing color, and RECT x y width height / CIRCLE cx cy radius / LINE x1 y1 x2 y2 thickness / TRIANGLE x1 y1 x2 y2 x3 y3. Each shape inherits the most recent FILL. You may alternatively append a #RRGGBB color to a shape line. FILL_LINEAR, FILL_RADIAL, FILL_TEXTURE are allowed before a shape with two hex colors. Use an opaque background and at least one clearly visible foreground subject. No SVG, HTML, Markdown, lettering, emoji or comments.
"""
        let context = iconDesignBrief(html: html, originalPrompt: originalPrompt) + "\n" + AISettingsStore.creativeDirection
        let user = """
APP IDENTITY BRIEF:
\(context)

PREVIOUS ICON SCRIPT:
\(previousScript.isEmpty ? "None — create a fresh, purpose-built concept." : previousScript)

REPAIR / QUALITY NOTE:
\(repairReason ?? "None. Produce a polished icon without asking the user for more icon details.")
"""
        await MainActor.run {
            AIDebugTraceStore.shared.append("ICON CONTEXT", context)
        }

        var lastError: Error?
        for retry in 1...3 {
            do {
                let response: String
                if let onPartialScript, retry == 1 {
                    var streamed = ""
                    let chunks = try await AIProviderClient.stream(
                        config: config,
                        system: system,
                        messages: [("user", user)]
                    )
                    var lastYield = Date.distantPast
                    for try await chunk in chunks {
                        try Task.checkCancellation()
                        streamed += chunk
                        if Date().timeIntervalSince(lastYield) >= 0.45 {
                            await onPartialScript(iconScriptFromProviderResponse(streamed))
                            lastYield = Date()
                        }
                    }
                    response = streamed
                    await onPartialScript(iconScriptFromProviderResponse(streamed))
                } else {
                    response = try await AIProviderClient.complete(
                        config: config,
                        system: system,
                        messages: [("user", user)],
                        timeout: 75,
                        maxTokens: 3200,
                        retryOnTransient: false
                    )
                }
                let parsed = iconScriptFromProviderResponse(response)
                if !parsed.isEmpty { return parsed }
                await MainActor.run {
                    AIDebugTraceStore.shared.append("ICON COMPLETE RETRY", "Attempt \(retry) returned no usable icon script.")
                }
            } catch {
                lastError = error
                await MainActor.run {
                    AIDebugTraceStore.shared.append("ICON COMPLETE RETRY", "Attempt \(retry) failed: \(error.localizedDescription)")
                }
            }
        }
        if let lastError { throw lastError }
        return ""
    }

    private static func iconScriptFromProviderResponse(_ response: String) -> String {
        let tagged = value("icon_script", in: response).trimmed
        if !tagged.isEmpty { return tagged }
        var bare = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = bare.range(of: "SIZE ", options: .caseInsensitive) {
            bare = String(bare[start.lowerBound...]).trimmed
        }
        let upper = bare.uppercased()
        guard upper.contains("SIZE "),
              ["BG ", "RECT ", "CIRCLE ", "LINE ", "TRIANGLE "].contains(where: { upper.contains($0) }),
              !upper.contains("<HTML") else { return "" }
        return bare
    }

    static func iconQualityIssue(_ script: String) -> String? {
        let lines = script
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let commands = lines.compactMap { $0.split(whereSeparator: \.isWhitespace).first?.uppercased() }
        let shapeCommands = commands.filter { ["RECT", "CIRCLE", "LINE", "TRIANGLE"].contains($0) }
        let shapeKinds = Set(shapeCommands)
        guard commands.contains("SIZE"), commands.contains("BG") else {
            return "The icon must include SIZE 1024 1024 and a full opaque BG."
        }
        guard shapeCommands.count >= 5 else {
            return "The icon is too sparse and generic. Add product-specific composition or depth while keeping it legible at small size."
        }
        guard shapeKinds.count >= 2 else {
            return "The icon relies on only one primitive type. Add purposeful supporting geometry so the concept reads as designed rather than autogenerated."
        }
        if shapeCommands.count > 30 {
            return "The icon is too intricate for an iOS Home Screen. Keep one distinct metaphor, a few balanced layers, and typically 8–20 intentional shapes."
        }
        return nil
    }

    static func fallbackIconScript(html: String, originalPrompt: String) -> String {
        let palette = fallbackIconPalette(html)
        let background = palette.0, accent = palette.1, light = palette.2
        let intent = (originalPrompt + " " + String(html.prefix(8_000))).lowercased()

        if intent.contains("weather") || intent.contains("forecast") {
            return """
SIZE 1024 1024
BG \(background)
FILL_RADIAL \(accent) \(background)
CIRCLE 330 320 205 \(accent)
CIRCLE 330 320 125 \(light)
LINE 330 82 330 145 30 \(light)
LINE 110 320 174 320 30 \(light)
LINE 486 164 532 118 28 \(light)
CIRCLE 500 585 210 \(light)
CIRCLE 690 590 160 \(light)
CIRCLE 360 620 145 \(light)
RECT 315 580 515 190 \(light)
LINE 380 810 350 885 30 \(accent)
LINE 540 810 510 885 30 \(accent)
LINE 700 810 670 885 30 \(accent)
"""
        }
        if intent.contains("game") || intent.contains("engine") || intent.contains("synapse") || intent.contains("canvas") {
            return """
SIZE 1024 1024
BG \(background)
FILL_RADIAL \(accent) \(background)
CIRCLE 512 512 330 \(accent)
CIRCLE 512 512 246 \(background)
LINE 300 330 512 512 38 \(accent)
LINE 724 330 512 512 38 \(accent)
LINE 300 694 512 512 38 \(accent)
LINE 724 694 512 512 38 \(accent)
CIRCLE 300 330 78 \(light)
CIRCLE 724 330 78 \(light)
CIRCLE 300 694 78 \(light)
CIRCLE 724 694 78 \(light)
FILL_RADIAL \(light) \(accent)
CIRCLE 512 512 138 \(light)
TRIANGLE 478 430 478 594 620 512 \(background)
CIRCLE 512 512 42 \(accent)
"""
        }
        if intent.contains("music") || intent.contains("audio") || intent.contains("sound") {
            return """
SIZE 1024 1024
BG \(background)
FILL_LINEAR \(accent) \(light)
RECT 440 210 110 470 \(accent)
RECT 540 210 300 105 \(accent)
LINE 548 420 808 350 52 \(light)
CIRCLE 365 705 132 \(accent)
CIRCLE 715 650 132 \(accent)
CIRCLE 365 705 62 \(background)
CIRCLE 715 650 62 \(background)
LINE 210 360 210 580 30 \(light)
LINE 270 320 270 620 30 \(light)
LINE 330 385 330 555 30 \(light)
"""
        }
        if intent.contains("calculator") || intent.contains("math") {
            return """
SIZE 1024 1024
BG \(background)
RECT 238 150 548 724 \(light)
RECT 290 210 444 150 \(background)
CIRCLE 340 475 54 \(accent)
CIRCLE 512 475 54 \(accent)
CIRCLE 684 475 54 \(accent)
CIRCLE 340 635 54 \(accent)
CIRCLE 512 635 54 \(accent)
CIRCLE 684 635 54 \(accent)
LINE 316 785 364 737 30 \(background)
LINE 316 737 364 785 30 \(background)
LINE 488 760 536 760 30 \(background)
LINE 684 724 684 796 30 \(background)
LINE 648 760 720 760 30 \(background)
"""
        }
        if intent.contains("map") || intent.contains("location") || intent.contains("place") {
            return """
SIZE 1024 1024
BG \(background)
FILL_RADIAL \(accent) \(background)
CIRCLE 512 420 260 \(accent)
TRIANGLE 332 565 692 565 512 866 \(accent)
CIRCLE 512 420 128 \(background)
CIRCLE 512 420 66 \(light)
LINE 240 760 400 700 26 \(light)
LINE 624 720 800 650 26 \(light)
LINE 250 825 430 760 26 \(light)
LINE 610 790 790 720 26 \(light)
"""
        }
        if intent.contains("note") || intent.contains("write") || intent.contains("editor") || intent.contains("code") {
            return """
SIZE 1024 1024
BG \(background)
RECT 220 150 584 724 \(light)
TRIANGLE 680 150 804 274 680 274 \(accent)
LINE 320 390 430 500 34 \(accent)
LINE 430 500 320 610 34 \(accent)
LINE 704 390 594 500 34 \(accent)
LINE 594 500 704 610 34 \(accent)
LINE 485 650 555 350 32 \(background)
LINE 315 735 710 735 22 \(background)
"""
        }
        return """
SIZE 1024 1024
BG \(background)
FILL_RADIAL \(accent) \(background)
CIRCLE 512 512 330 \(accent)
CIRCLE 512 512 235 \(background)
TRIANGLE 512 275 742 665 282 665 \(light)
CIRCLE 512 512 105 \(accent)
LINE 512 185 512 255 28 \(light)
LINE 215 512 285 512 28 \(light)
LINE 739 512 809 512 28 \(light)
LINE 305 305 355 355 28 \(light)
LINE 669 669 719 719 28 \(light)
"""
    }

    private static func fallbackIconPalette(_ html: String) -> (String, String, String) {
        guard let regex = try? NSRegularExpression(pattern: "#[0-9A-Fa-f]{6}") else {
            return ("#111827", "#7C3AED", "#F8FAFC")
        }
        let range = NSRange(html.startIndex..., in: html)
        var colors: [String] = []
        for match in regex.matches(in: html, range: range) {
            guard let swiftRange = Range(match.range, in: html) else { continue }
            let color = String(html[swiftRange])
            if !colors.contains(where: { $0.caseInsensitiveCompare(color) == .orderedSame }) {
                colors.append(color)
            }
            if colors.count == 8 { break }
        }
        return (colors.first ?? "#111827", colors.dropFirst().first ?? "#7C3AED", colors.dropFirst(2).first ?? "#F8FAFC")
    }

    private static func iconDesignBrief(html: String, originalPrompt: String) -> String {
        func firstMatch(_ pattern: String, in source: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                  let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
                  match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: source) else { return nil }
            return String(source[range])
                .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let title = firstMatch(#"<title[^>]*>(.*?)</title>"#, in: html)
        let description = firstMatch(#"<meta[^>]+name=["']description["'][^>]+content=["']([^"']+)["']"#, in: html)
            ?? firstMatch(#"<meta[^>]+content=["']([^"']+)["'][^>]+name=["']description["']"#, in: html)

        var stripped = html
        stripped = stripped.replacingOccurrences(of: #"<style(?s:.*?)</style>"#, with: " ", options: [.regularExpression, .caseInsensitive])
        stripped = stripped.replacingOccurrences(of: #"<script(?s:.*?)</script>"#, with: " ", options: [.regularExpression, .caseInsensitive])
        stripped = stripped.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        stripped = stripped.replacingOccurrences(of: #"&[A-Za-z0-9#]+;"#, with: " ", options: .regularExpression)
        stripped = stripped.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let visible = String(stripped.prefix(1_800)).trimmingCharacters(in: .whitespacesAndNewlines)

        let lower = html.lowercased()
        let categories: [(String, [String])] = [
            ("game / simulation engine", ["game", "canvas", "engine", "player", "level", "sprite"]),
            ("weather", ["weather", "forecast", "temperature", "precipitation"]),
            ("music / audio", ["audio", "music", "playlist", "waveform"]),
            ("developer / code editor", ["code", "editor", "javascript", "console", "developer"]),
            ("calculator / math", ["calculator", "equation", "math", "compute"]),
            ("maps / location", ["map", "location", "latitude", "longitude"]),
            ("notes / writing", ["note", "document", "textarea", "markdown"]),
            ("media / photos", ["photo", "image", "gallery", "camera"])
        ]
        let ranked = categories.map { item in
            (item.0, item.1.reduce(0) { $0 + (lower.components(separatedBy: $1).count - 1) })
        }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        let categoryText = ranked.prefix(3).map { "\($0.0) (signal \($0.1))" }.joined(separator: ", ")

        guard let colorRegex = try? NSRegularExpression(pattern: "#[0-9A-Fa-f]{6}") else {
            return "Original request: \(originalPrompt)\nTitle: \(title ?? "Unknown")\nVisible app text: \(visible)"
        }
        var colors: [String] = []
        for match in colorRegex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html) else { continue }
            let color = String(html[range]).uppercased()
            if !colors.contains(color) { colors.append(color) }
            if colors.count == 8 { break }
        }

        return """
Original request: \(originalPrompt)
HTML title: \(title ?? "Not found")
Meta description: \(description ?? "Not found")
Likely product category: \(categoryText.isEmpty ? "Infer from the title and visible labels." : categoryText)
UI palette candidates (not mandatory): \(colors.isEmpty ? "Choose a distinctive product-specific palette." : colors.joined(separator: ", "))
Visible labels/content excerpt: \(visible.isEmpty ? "No useful visible text extracted; infer from title and code-category signals." : visible)
Icon direction: infer the most distinctive product metaphor yourself. Do not require the user to provide icon details.
"""
    }

    static func planQARepair(
        html: String, request: String, issues: [String], previousFailure: String,
        runtimeDiagnostics: [String], config: AIProviderConfiguration
    ) async throws -> String {
        let system = """
Diagnose confirmed failures in a generated HTMLApp using the supplied source and local WebKit test results.
For each distinct root cause, name the specific selectors, handlers or identifiers involved, describe the
smallest required changes, and state what the rerun should verify. Group symptoms that share a cause.
For managed native navigation, HTMLApp toggles the hidden property on data-htmlapp-screen elements and
dispatches htmlapp:native-tab-select with detail.id. CSS that independently hides an unhidden screen
must be corrected so the router owns visibility. Keep tab IDs and existing screen contents.
Preserve working features and data. Use only the source and test evidence. Treat the reported viewport mode, selector presence and computed visibility as facts; never blame an inactive CSS mode. Return a short repair plan in
<repair_plan>...</repair_plan>. Do not return a patch or replacement HTML.
"""
        let user = """
APP REQUEST:
\(request)

CONFIRMED FAILURES:
\(issues.joined(separator: "\n"))

RUNTIME DIAGNOSTICS (may explain startup failures):
\(runtimeDiagnostics.prefix(5).joined(separator: "\n"))

PREVIOUS RETEST:
\(previousFailure.isEmpty ? "None." : previousFailure)

SOURCE:
<htmlapp_existing>
\(html)
</htmlapp_existing>
"""
        let response = try await AIProviderClient.complete(
            config: config, system: system, messages: [("user", user)],
            timeout: 25, maxTokens: 850, retryOnTransient: false)
        return value("repair_plan", in: response)
    }

    static func applyQARepair(
        html: String, request: String, research: String, issues: [String], plan: String,
        config: AIProviderConfiguration
    ) async throws -> String {
        let system = """
\(ForgeQualityMandate.preamble)

You are HTMLApp's Coding Agent. Apply the smallest code changes that resolve the confirmed app-check failures.
Verify the diagnosis against the source. If the diagnosis is unavailable, use the test failures directly.
Preserve the app's UI, working controls, IDs, storage keys, bundled files and native integrations.
Return one <htmlapp_patch> section containing one or more blocks. Use the literal markers "<<<<<<< SEARCH", "=======", and ">>>>>>> REPLACE", each on its own line. Put the exact source between the first two markers and the replacement between the last two.
If a patch cannot express the change, return a complete <htmlapp_code>...</htmlapp_code> document.
Include <repair_summary>one sentence explaining the actual change</repair_summary>.
"""
        let user = """
APP REQUEST:
\(request)

CONFIRMED FAILURES:
\(issues.joined(separator: "\n"))

REPAIR PLAN:
\(plan.isEmpty ? "No planner diagnosis available. Use the confirmed failures above." : plan)

CAPABILITY / API EVIDENCE:
\(research)

SOURCE:
<htmlapp_existing>
\(html)
</htmlapp_existing>
"""
        return try await AIProviderClient.complete(config: config, system: system, messages: [("user", user)],
                                                  timeout: 65, maxTokens: 4500, retryOnTransient: false)
    }

    static func review(html: String, originalPrompt: String, research: String, localIssues: [String], config: AIProviderConfiguration) async throws -> String {
        let system = """
\(ForgeQualityMandate.preamble)

You are HTMLApp's final QA reviewer. Review the complete HTML/CSS/JavaScript source for likely functional defects and mobile UI quality problems. Check that controls have actions, navigation and state transitions make sense, APIs are not fabricated, error/loading/empty states are honest, permissions require gestures, touch targets are usable, light/dark layouts are coherent, and motion makes the app feel alive without being distracting. Also check for obvious syntax/DOM-reference problems.

Do not claim you visually rendered or device-tested anything you cannot actually observe. Do not invent failures. If you find a concrete issue, return a minimal exact SEARCH/REPLACE patch. If no concrete source-level issue is found, leave <htmlapp_patch> empty.

Return only:
<verification>brief QA summary including what was checked and any limitations</verification>
<htmlapp_patch>optional SEARCH/REPLACE blocks</htmlapp_patch>
"""
        let user = """
Original request/intent:
\(originalPrompt)

Local static checks:
\(localIssues.isEmpty ? "No local structural warnings." : localIssues.joined(separator: "\n"))

Relevant API research:
\(research.isEmpty ? "None." : research)

HTML to review:
<htmlapp_existing>
\(html)
</htmlapp_existing>
"""
        return try await AIProviderClient.complete(config: config, system: system, messages: [("user", user)])
    }

    static func recoverGeneration(
        response: String,
        brief: String,
        research: String,
        config: AIProviderConfiguration
    ) async throws -> String {
        let prompt = recoveryPrompt(response: response, brief: brief, research: research)
        return try await AIProviderClient.complete(config: config, system: prompt.system, messages: [("user", prompt.user)])
    }

    static func recoveryPrompt(response: String, brief: String, research: String) -> (system: String, user: String) {
        let system = """
\(ForgeQualityMandate.preamble)

You are HTMLApp's recovery editor. The previous app-generation response was truncated or malformed. Reconstruct it into one complete, valid HTMLApp response while preserving all useful work already present. Fix unclosed HTML/CSS/JavaScript, missing required sections, duplicated cutoff text, and obvious source errors. Do not invent APIs or data. Return exactly:
<build_summary>concise implementation conclusions</build_summary>
<description>one sentence</description>
<icon_script>static icon drawing script</icon_script>
<asset_scripts>optional ASSET filename / END_ASSET IconScript blocks needed by the recovered HTML</asset_scripts>
<htmlapp_code><!DOCTYPE html>...one complete self-contained app...</htmlapp_code>
No Markdown fences and no text outside those sections.
"""
        let user = """
Original brief:
\(brief)

Research evidence:
\(research.isEmpty ? "None." : research)

Interrupted/malformed response:
<interrupted_response>
\(response)
</interrupted_response>
"""
        return (system, user)
    }

    static func editNeedsPolish(response: String, requestedChange: String) -> Bool {
        let decision = value("ui_polish_needed", in: response).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if decision == "yes" { return true }
        if decision == "no" { return false }
        // Older providers without the tag still skip unnecessary extra requests.
        let text = requestedChange.lowercased()
        return ["redesign entire", "redesign the app", "whole ui", "entire interface", "new design language",
                "new visual style", "complete makeover"].contains { text.contains($0) }
    }

    static func parse(_ text: String) -> AIGenerationOutput {
        let summary = value("build_summary", in: text).trimmed
        return AIGenerationOutput(
            html: sanitizeHTMLPayload(value("htmlapp_code", in: text)),
            patch: patch(from: text),
            description: value("description", in: text).trimmed,
            iconScript: value("icon_script", in: text).trimmed,
            assetScripts: parseAssetScripts(value("asset_scripts", in: text)),
            refinedBrief: summary.isEmpty ? value("thinking", in: text).trimmed : summary
        )
    }

    static func parsePartial(_ text: String) -> AIGenerationOutput {
        let summary = partial("build_summary", in: text).trimmed
        return AIGenerationOutput(
            html: sanitizeHTMLPayload(partial("htmlapp_code", in: text)),
            patch: sanitizePatchPayload(partial("htmlapp_patch", in: text)),
            description: partial("description", in: text).trimmed,
            iconScript: partial("icon_script", in: text).trimmed,
            assetScripts: parseAssetScripts(value("asset_scripts", in: text)),
            refinedBrief: summary.isEmpty ? partial("thinking", in: text).trimmed : summary
        )
    }

    private static func stripMarkdownFences(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let newline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: newline)...])
            }
        }
        if text.hasSuffix("```") {
            text = String(text.dropLast(3))
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sanitizeHTMLPayload(_ raw: String) -> String {
        var html = stripMarkdownFences(raw)
        if let start = html.range(of: "<!DOCTYPE html", options: [.caseInsensitive])?.lowerBound
            ?? html.range(of: "<html", options: [.caseInsensitive])?.lowerBound {
            html = String(html[start...])
        }
        // Use the LAST </html>. Apps that build HTML inside JavaScript (custom
        // keyboards, exports, previews) contain "</html>" in a string, and
        // cutting at the first one silently truncated their scripts.
        if let end = html.range(of: "</html>", options: [.caseInsensitive, .backwards])?.upperBound {
            html = String(html[..<end])
        }
        return stripProgressMarkers(html).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sanitizePatchPayload(_ raw: String) -> String {
        var patch = stripMarkdownFences(raw)
        if !patch.hasPrefix("<search>"), let start = patch.range(of: "<<<<<<< SEARCH")?.lowerBound {
            patch = String(patch[start...])
        }
        return patch.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func streamingProgress(in text: String) -> String? {
        if let marker = latestProgressNote(in: text) { return marker }
        if text.contains("<htmlapp_code>") {
            return "Building the responsive interface and wiring the app’s real behavior."
        }
        if text.contains("<asset_scripts>") {
            return "Preparing only the portable visual assets this app actually needs."
        }
        if text.contains("<icon_script>") {
            return "Sketching an app-specific icon before the dedicated icon pass validates it."
        }
        if text.contains("<description>") {
            return "Locking the finished product scope before writing the app."
        }
        if text.contains("<build_summary>") || text.contains("<thinking>") {
            return "Turning the product plan into concrete build decisions."
        }
        return nil
    }

    static func latestProgressNote(in text: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?is)<!--\s*HTMLAPP_PROGRESS:\s*(.*?)\s*-->"#,
            options: []
        ) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.matches(in: text, range: range).last,
              match.numberOfRanges > 1,
              let noteRange = Range(match.range(at: 1), in: text) else { return nil }
        let clean = String(text[noteRange])
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : String(clean.prefix(160))
    }

    static func stripProgressMarkers(_ html: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?is)<!--\s*HTMLAPP_PROGRESS:\s*.*?-->"#,
            options: []
        ) else { return html }
        let range = NSRange(html.startIndex..., in: html)
        return regex.stringByReplacingMatches(in: html, range: range, withTemplate: "")
    }

    static func safeAssetName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let clean = trimmed.unicodeScalars.map { allowed.contains($0) ? Character(String($0)) : Character("-") }
        return String(clean).trimmingCharacters(in: CharacterSet(charactersIn: "-.")).prefix(80).description
    }

    private static func parseAssetScripts(_ text: String) -> [AIGeneratedAsset] {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        var result: [AIGeneratedAsset] = []
        var currentName: String?
        var currentLines: [String] = []

        func finish() {
            guard let currentName else { return }
            let name = safeAssetName(currentName)
            let script = currentLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, !script.isEmpty, !result.contains(where: { $0.name == name }) {
                result.append(AIGeneratedAsset(name: name, script: script))
            }
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.uppercased().hasPrefix("ASSET ") {
                finish()
                currentName = String(line.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
                currentLines = []
            } else if line.uppercased() == "END_ASSET" {
                finish()
                currentName = nil
                currentLines = []
            } else if currentName != nil {
                currentLines.append(rawLine)
            }
        }
        finish()
        return Array(result.prefix(6))
    }

    static func verification(from text: String) -> String { value("verification", in: text).trimmed }
    static func patch(from text: String) -> String {
        HTMLPatchApplier.responsePayload(in: text) { sanitizePatchPayload($0) }
    }
    static func iconScript(from text: String) -> String { value("icon_script", in: text) }

    private static func values(_ tag: String, in text: String) -> [String] {
        var result: [String] = []
        var remaining = text[...]
        let open = "<\(tag)>"; let close = "</\(tag)>"
        while let start = remaining.range(of: open) {
            let tail = remaining[start.upperBound...]
            guard let end = tail.range(of: close) else { break }
            result.append(String(tail[..<end.lowerBound]).trimmed)
            remaining = tail[end.upperBound...]
        }
        return result
    }

    static func value(_ tag: String, in text: String) -> String { values(tag, in: text).first ?? "" }
    private static func partial(_ tag: String, in text: String) -> String {
        let open = "<\(tag)>"; let close = "</\(tag)>"
        guard let start = text.range(of: open) else { return "" }
        let tail = text[start.upperBound...]
        if let end = tail.range(of: close) { return String(tail[..<end.lowerBound]) }
        return String(tail)
    }
}

struct HTMLPatchApplication {
    let html: String?
    let failureReason: String?
    let contextSnippet: String

    var succeeded: Bool { html != nil }
}

enum HTMLPatchApplier {
    private struct Block {
        let search: String
        let replacement: String
    }

    static func responsePayload(in response: String, sanitize: (String) -> String) -> String {
        let open = "<htmlapp_patch>", close = "</htmlapp_patch>"
        var rest = response[...]
        var payloads: [String] = []
        while let start = rest.range(of: open) {
            let body = rest[start.upperBound...]
            guard let end = body.range(of: close),
                  body[..<end.lowerBound].range(of: open) == nil else {
                // Preserve malformed output as a failed patch, never a partial transaction.
                return open
            }
            let payload = sanitize(String(body[..<end.lowerBound]))
            if !payload.isEmpty { payloads.append(payload) }
            rest = body[end.upperBound...]
        }
        return payloads.joined(separator: "\n")
    }

    static func apply(_ patch: String, to source: String) -> String? {
        applyDetailed(patch, to: source).html
    }

    static func applyDetailed(_ patch: String, to source: String) -> HTMLPatchApplication {
        guard let blocks = parseBlocks(patch), !blocks.isEmpty else {
            return HTMLPatchApplication(
                html: nil,
                failureReason: "The patch did not contain a complete SEARCH/REPLACE block.",
                contextSnippet: String(source.prefix(1800))
            )
        }

        var result = source
        for (offset, block) in blocks.enumerated() {
            let match = uniqueRange(of: block.search, in: result)
            switch match {
            case .success(let range):
                result.replaceSubrange(range, with: block.replacement)
            case .failure(let reason, let hintRange):
                return HTMLPatchApplication(
                    html: nil,
                    failureReason: "SEARCH block \(offset + 1) failed: \(reason)",
                    contextSnippet: sourceSnippet(in: result, around: hintRange, fallbackSearch: block.search)
                )
            }
        }

        return HTMLPatchApplication(html: result, failureReason: nil, contextSnippet: "")
    }

    private enum MatchResult {
        case success(Range<String.Index>)
        case failure(String, Range<String.Index>?)
    }

    private static func parseBlocks(_ patch: String) -> [Block]? {
        let text = patch.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<search>") {
            return parseTaggedBlocks(text)
        }
        enum State { case outside, search, replacement }
        var state = State.outside
        var search: [String] = []
        var replacement: [String] = []
        var blocks: [Block] = []
        for line in patch.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            switch line {
            case "<<<<<<< SEARCH":
                guard state == .outside else { return nil }
                search = []; replacement = []; state = .search
            case "=======":
                guard state == .search else { return nil }
                state = .replacement
            case ">>>>>>> REPLACE":
                guard state == .replacement else { return nil }
                let original = search.joined(separator: "\n")
                guard !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                blocks.append(Block(search: original, replacement: replacement.joined(separator: "\n")))
                state = .outside
            default:
                switch state {
                case .outside:
                    guard line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                case .search: search.append(line)
                case .replacement: replacement.append(line)
                }
            }
        }
        // Reject the whole transaction if even the last block was cut off.
        return state == .outside ? blocks : nil
    }

    private static func parseTaggedBlocks(_ text: String) -> [Block]? {
        let pattern = #"\s*<search>\s*<!\[CDATA\[([\s\S]*?)\]\]>\s*</search>\s*<replace>\s*<!\[CDATA\[([\s\S]*?)\]\]>\s*</replace>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let complete = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: complete)
        guard let last = matches.last, NSMaxRange(last.range) == complete.length else { return nil }
        var blocks: [Block] = []
        var nextLocation = 0
        for match in matches {
            guard match.range.location == nextLocation,
                  let searchRange = Range(match.range(at: 1), in: text),
                  let replacementRange = Range(match.range(at: 2), in: text) else { return nil }
            let search = String(text[searchRange])
            guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !search.contains("]]>") else { return nil }
            let replacement = String(text[replacementRange])
            guard !replacement.contains("]]>") else { return nil }
            blocks.append(Block(search: search, replacement: replacement))
            nextLocation = NSMaxRange(match.range)
        }
        return blocks
    }

    private static func uniqueRange(of search: String, in source: String) -> MatchResult {
        let exact = allRanges(of: search, in: source, limit: 3)
        if exact.count == 1 { return .success(exact[0]) }
        if exact.count > 1 {
            return .failure("the exact SEARCH text matched more than once; the model must make the block more specific.", exact[0])
        }

        let tokens = search.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else {
            return .failure("the SEARCH text was empty after whitespace normalization.", nil)
        }
        let pattern = tokens
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: #"\s+"#)
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return .failure("the whitespace-normalized SEARCH pattern could not be compiled.", nil)
        }
        let matches = regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
        if matches.count == 1, let range = Range(matches[0].range, in: source) {
            return .success(range)
        }
        if matches.count > 1, let range = Range(matches[0].range, in: source) {
            return .failure("the whitespace-normalized SEARCH text matched more than once; the model must make the block more specific.", range)
        }
        return .failure("the SEARCH text matched zero times, even after whitespace normalization.", nil)
    }

    private static func allRanges(of needle: String, in haystack: String, limit: Int) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var cursor = haystack.startIndex
        while cursor < haystack.endIndex,
              let range = haystack.range(of: needle, range: cursor..<haystack.endIndex) {
            ranges.append(range)
            if ranges.count >= limit { break }
            cursor = range.upperBound
        }
        return ranges
    }

    private static func sourceSnippet(
        in source: String,
        around range: Range<String.Index>?,
        fallbackSearch: String
    ) -> String {
        var anchor = range
        if anchor == nil {
            let line = fallbackSearch
                .split(separator: "\n")
                .map(String.init)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty && $0.count >= 8 })
            if let line, let found = source.range(of: line) { anchor = found }
        }

        guard let anchor else { return String(source.prefix(2200)) }
        let lower = source.index(anchor.lowerBound, offsetBy: -900, limitedBy: source.startIndex) ?? source.startIndex
        let upper = source.index(anchor.upperBound, offsetBy: 900, limitedBy: source.endIndex) ?? source.endIndex
        return String(source[lower..<upper])
    }
}

enum HTMLQualityChecks {
    /// Correct trivial, deterministic document metadata locally before doing
    /// any expensive AI review. Do not inject layout CSS or modify app logic.
    static func normalizeDocument(_ html: String) -> String {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return html }
        var result = html
        if !result.lowercased().contains("<!doctype html") {
            result = "<!DOCTYPE html>\n" + result
        }
        if !result.lowercased().contains("name=\"viewport\"") &&
           !result.lowercased().contains("name='viewport'"),
           let head = result.range(of: #"<head\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
            result.insert(contentsOf: "\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, viewport-fit=cover\">", at: head.upperBound)
        }
        let markup = documentMarkup(result)
        if captures(#"(?i)<(html)\b[^>]*>"#, in: markup).count == 1,
           markup.range(of: #"(?i)</html\s*>"#, options: .regularExpression) == nil,
           markup.range(of: #"(?i)</body\s*>\s*$"#, options: .regularExpression) != nil {
            result += "\n</html>"
        }
        return result
    }

    private static func documentMarkup(_ html: String) -> String {
        html.replacingOccurrences(of: #"(?is)<!--.*?-->|(<script\b[^>]*>).*?(</script\s*>)|(<style\b[^>]*>).*?(</style\s*>)"#,
                                  with: "$1$2$3$4", options: .regularExpression)
    }

    static func blockingIssues(_ issues: [String]) -> [String] {
        issues.filter { issue in
            issue.hasPrefix("Unbalanced ") ||
            issue.hasPrefix("Contains an unresolved generated-asset token")
        }
    }

    static func issues(in html: String) -> [String] {
        let lower = html.lowercased()
        var issues: [String] = []
        if !lower.contains("<!doctype html") { issues.append("Missing <!DOCTYPE html>.") }
        if !lower.contains("name=\"viewport\"") && !lower.contains("name='viewport'") { issues.append("Missing mobile viewport metadata.") }
        if !lower.contains("viewport-fit=cover") { issues.append("Viewport must include viewport-fit=cover for HTMLApp's edge-to-edge WebView.") }
        if !lower.contains("safe-area-inset-top") { issues.append("Missing top safe-area handling; content may sit under the notch or Dynamic Island.") }
        if !lower.contains("safe-area-inset-bottom") { issues.append("Missing bottom safe-area handling for the Home Indicator.") }
        let markup = documentMarkup(html)
        for tag in ["script", "style", "body", "html"] {
            let opened = captures("(?i)<(\(tag))\\b[^>]*>", in: markup).count
            let closed = captures("(?i)</(\(tag))\\s*>", in: markup).count
            if opened != closed { issues.append("Unbalanced <\(tag)> tags.") }
        }
        if lower.contains("alert(") { issues.append("Uses browser alert(); routine feedback should use in-app UI.") }
        if lower.contains("confirm(") { issues.append("Uses browser confirm(); destructive confirmation should use in-app UI.") }
        if lower.contains("example.com") || lower.contains("your_api_key") || lower.contains("api-key-here") { issues.append("Contains a likely placeholder endpoint or key.") }
        if html.contains("{{HTMLAPP_ASSET:") { issues.append("Contains an unresolved generated-asset token.") }

        let ids = captures(#"(?i)\bid\s*=\s*["']([^"']+)["']"#, in: html)
        let duplicateIDs = Dictionary(grouping: ids, by: { $0 })
            .filter { $0.value.count > 1 }
            .keys
            .sorted()
        if !duplicateIDs.isEmpty {
            issues.append("Duplicate DOM id values: " + duplicateIDs.prefix(8).joined(separator: ", ") + ".")
        }

        let referencedIDs =
            captures(#"(?i)getElementById\(\s*["']([^"']+)["']\s*\)"#, in: html) +
            captures(#"(?i)querySelector\(\s*["']#([^"']+)["']\s*\)"#, in: html)
        let knownIDs = Set(ids)
        let missingIDs = Set(referencedIDs.filter { !knownIDs.contains($0) }).sorted()
        if !missingIDs.isEmpty {
            issues.append("JavaScript references missing DOM id values: " + missingIDs.prefix(8).joined(separator: ", ") + ".")
        }

        if matches(#"(?is)<script\b[^>]*\bsrc\s*=\s*["']https?://"#, in: html)
            || matches(#"(?is)<link\b[^>]*\brel\s*=\s*["']stylesheet["'][^>]*\bhref\s*=\s*["']https?://"#, in: html) {
            issues.append("Contains remote script or stylesheet dependencies; generated HTMLApps should remain self-contained and offline-capable.")
        }
        return issues
    }

    private static func captures(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
    }

    private static func matches(_ pattern: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

actor HTMLAppPublicAPICatalogCache {
    static let shared = HTMLAppPublicAPICatalogCache()
    private var text: String?
    private var fetchedAt = Date.distantPast

    func read(_ url: URL) async -> String? {
        if let text, Date().timeIntervalSince(fetchedAt) < 86_400 { return text }
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 12)
        request.setValue("HTMLApp/1.6", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
              data.count < 3_000_000,
              let decoded = String(data: data, encoding: .utf8) else { return text }
        text = decoded
        fetchedAt = Date()
        return decoded
    }
}

enum SafePublicAPIResearch {
    private static let publicAPIsURL = URL(string: "https://raw.githubusercontent.com/public-apis/public-apis/master/README.md")!
    private static let excluded = ["gambling", "betting", "casino", "alcohol", "beer", "wine", "weapon", "firearm", "drug", "porn", "adult", "malware"]

    static func research(queries: [String]) async -> String {
        guard !queries.isEmpty else { return "" }
        async let publicCatalog = fetchText(publicAPIsURL)
        let catalog = await publicCatalog
        var output: [String] = [ForgeProductContract.catalog]

        for query in queries where safe(query) {
            let terms = searchTerms(query)
            var matches: [String] = []

            if let catalog {
                let rows = catalog.split(separator: "\n").map(String.init).filter { row in
                    guard row.hasPrefix("|") else { return false }
                    let columns = row.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                    guard columns.count > 3, columns[3].lowercased() == "no", safe(row) else { return false }
                    let description = columns[1].components(separatedBy: "](").first ?? columns[1]
                    let rowWords = Set(searchTerms(description + " " + columns[2]))
                    return !rowWords.isDisjoint(with: terms)
                }
                matches.append(contentsOf: rows.prefix(6))
            }


            if matches.isEmpty {
                output.append("Query: \(query)\nNo matching no-key API listing was found. Browse official documentation or use a local fallback.")
            } else {
                output.append("Query: \(query)\n" + matches.joined(separator: "\n"))
            }
        }
        return output.joined(separator: "\n\n")
    }

    private static func fetchText(_ url: URL) async -> String? {
        await HTMLAppPublicAPICatalogCache.shared.read(url)
    }

    private static func searchTerms(_ query: String) -> [String] {
        let noise: Set<String> = ["api", "apis", "app", "auth", "browser", "safe", "with", "from", "the", "and", "for",
                                  "all", "key", "data", "get", "using", "use", "free", "real", "time", "around"]
        return query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count > 2 && !noise.contains($0) }
    }

    private static func safe(_ text: String) -> Bool {
        let lower = text.lowercased()
        return !excluded.contains(where: { lower.contains($0) })
    }
}

enum HTMLStreamRepair {
    static func isSafeForLivePreview(_ fragment: String) -> Bool {
        guard !fragment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return count("<script", fragment) == count("</script>", fragment)
    }

    static func previewDocument(_ fragment: String) -> String {
        var html = fragment
        let lower = html.lowercased()
        if !lower.contains("<!doctype") && !lower.contains("<html") {
            html = "<!DOCTYPE html><html><head><meta name=\"viewport\" content=\"width=device-width,initial-scale=1,viewport-fit=cover\"></head><body>" + html
        }
        if count("<script", html) > count("</script>", html) { html += "\n</script>" }
        if count("<style", html) > count("</style>", html) { html += "\n</style>" }
        if count("<head", html) > count("</head>", html) { html += "\n</head>" }
        if count("<body", html) > count("</body>", html) { html += "\n</body>" }
        if count("<html", html) > count("</html>", html) { html += "\n</html>" }
        return html
    }
    private static func count(_ needle: String, _ haystack: String) -> Int { haystack.lowercased().components(separatedBy: needle).count - 1 }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}



// Hold embedded favicon bytes locally; the editor only needs the app source.
/// The source as Forge's AI sees it: icon <link> tags removed, and every
/// large embedded image or font (base64 data URI) replaced by a short
/// placeholder. Both are restored exactly after the AI's change, so the
/// app never loses them and no tokens are spent on them.
struct ForgeEditIconContext {
    let html: String
    private let tags: [String]
    private var embeds: [String: String] = [:]
    private static let embed = try! NSRegularExpression(
        pattern: #"data:([a-zA-Z0-9.+/-]+);base64,([A-Za-z0-9+/=]{1500,})"#)
    static let embedPrefix = "HTMLAPP_EMBED_"
    private static let link = try! NSRegularExpression(
        pattern: #"<link\b(?:[^>"']|"[^"]*"|'[^']*')*>"#, options: .caseInsensitive)
    private static let rel = try! NSRegularExpression(
        pattern: #"\srel\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#, options: .caseInsensitive)
    private static let inlineImage = try! NSRegularExpression(
        pattern: #"\shref\s*=\s*["']?data:image/"#, options: .caseInsensitive)

    init(_ source: String) {
        self.init(source, tokenizeEmbeds: true)
    }

    private init(_ source: String, tokenizeEmbeds: Bool) {
        let matches = Self.link.matches(in: source, range: NSRange(source.startIndex..., in: source))
        let original = source as NSString
        let icons = matches.filter { match in
            let tag = original.substring(with: match.range) as NSString
            let range = NSRange(location: 0, length: tag.length)
            guard Self.inlineImage.firstMatch(in: tag as String, range: range) != nil,
                  let rel = Self.rel.firstMatch(in: tag as String, range: range) else { return false }
            return (1...3).contains { index in
                let attribute = rel.range(at: index)
                guard attribute.location != NSNotFound else { return false }
                return tag.substring(with: attribute).lowercased().split(whereSeparator: \.isWhitespace)
                    .contains { ["icon", "apple-touch-icon", "apple-touch-icon-precomposed", "mask-icon"].contains(String($0)) }
            }
        }
        tags = icons.map { original.substring(with: $0.range) }
        let stripped = NSMutableString(string: source)
        for icon in icons.reversed() { stripped.deleteCharacters(in: icon.range) }
        guard tokenizeEmbeds else {
            html = stripped as String
            return
        }
        let text = stripped as String
        let found = Self.embed.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        let tokenized = NSMutableString(string: text)
        var map: [String: String] = [:]
        for (index, match) in found.enumerated().reversed() {
            let payload = (text as NSString).substring(with: match.range(at: 2))
            let token = Self.embedPrefix + String(index + 1)
            map[token] = payload
            tokenized.replaceCharacters(in: match.range(at: 2), with: token)
        }
        embeds = map
        html = tokenized as String
    }

    /// Restores icons and embedded data into the AI's revised source.
    func restoringIcons(in revised: String) -> String {
        var result = revised
        if !tags.isEmpty {
            result = Self.inserting(tags.joined(separator: "\n"), into: Self(revised, tokenizeEmbeds: false).html)
        }
        guard !embeds.isEmpty, result.contains(Self.embedPrefix) else { return result }
        // Longest tokens first so EMBED_1 never clobbers EMBED_12.
        for (token, payload) in embeds.sorted(by: { $0.key.count > $1.key.count }) {
            result = result.replacingOccurrences(of: token, with: payload)
        }
        return result
    }

    static func inserting(_ tags: String, into html: String) -> String {
        guard let end = html.range(of: "</head>", options: .caseInsensitive) else {
            return tags + "\n" + html
        }
        var result = html
        result.insert(contentsOf: tags + "\n", at: end.lowerBound)
        return result
    }
}
