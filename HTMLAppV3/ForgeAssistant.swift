import SwiftUI

// MARK: - Intent routing

/// What the person wants from Forge.
enum ForgeIntent: Equatable {
    case build
    case edit(appID: String)
    case answer
}

/// Decides whether a request means "build a new app", "change an existing
/// app" or "just answer my question". Clear build requests never pay for a
/// model call; only question-like requests, or ones that name an existing
/// app, are classified by the AI.
enum ForgeIntentRouter {
    private static let questionOpeners = [
        "what", "how", "why", "which", "where", "who", "when", "does ", "do ", "did ", "is ", "are ",
        "was ", "were ", "can ", "could ", "should ", "would ", "will ", "explain", "tell me", "show me how",
        "help me understand", "whats", "hows", "is there", "are there", "remind me", "list my", "summarize",
        "compare", "do i ", "have i", "am i"
    ]
    private static let buildOpeners = [
        "make ", "build ", "create ", "generate ", "design ", "i want an app", "i want a app", "i need an app",
        "i need a app", "an app ", "a app ", "app that", "app for", "app to "
    ]
    private static let editVerbs = [
        "add ", "change ", "fix ", "remove ", "delete the", "update ", "rename ", "redesign ", "make it ",
        "make the ", "turn ", "replace ", "move ", "hide ", "show the", "put ", "improve ", "let me ",
        "connect ", "link "
    ]

    static func looksLikeQuestion(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if lower.hasSuffix("?") { return true }
        return questionOpeners.contains { lower.hasPrefix($0) }
    }

    static func isClearBuild(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return buildOpeners.contains { lower.hasPrefix($0) } && !lower.hasSuffix("?")
    }

    /// Inside an app, requests are edits unless they read as a question or
    /// clearly ask for a separate, new app. Only those pay for routing.
    static func needsRoutingInApp(_ text: String) -> Bool {
        // Always classify first: voice transcripts vary too much for phrase
        // matching ("make an other app" was once treated as an edit).
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func mentionsNewApp(_ text: String) -> Bool {
        let lower = text.lowercased()
        let phrases = ["new app", "another app", "separate app", "different app", "second app", "an app that",
                       "an app for", "an app to", "a app that", "make me an app", "build me an app", "create an app",
                       "make an app", "build an app", "start over with a new", "an other app", "a nother app", "one more app"]
        return phrases.contains { lower.contains($0) }
    }

    /// Whether the new-app flow should ask the router.
    static func needsRouting(_ text: String, appNames: [String]) -> Bool {
        // A plain "make a …" with no apps to confuse it with is always a build.
        if appNames.isEmpty && isClearBuild(text) { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func route(_ text: String, apps: [SavedHTMLApp], focusApp: SavedHTMLApp?) async -> ForgeIntent {
        let fallback: ForgeIntent
        if focusApp != nil && mentionsNewApp(text) {
            fallback = .build
        } else if looksLikeQuestion(text) && !containsRequestVerb(text) {
            fallback = .answer
        } else {
            fallback = focusApp.map { .edit(appID: $0.id) } ?? .build
        }
        let config = routerConfiguration
        guard config.isConfigured else { return fallback }
        let inventory = apps.prefix(150).map { app in
            "- id \(app.id): \(app.name)\(app.summary.isEmpty ? "" : " — " + String(app.summary.prefix(120)))"
        }.joined(separator: "\n")
        let current = focusApp.map { app in
            """

            The person is INSIDE this app right now:
            - id: \(app.id)
            - name: \(app.name)
            - description: \(app.summary.isEmpty ? "(none)" : String(app.summary.prefix(300)))
            "It", "this", "here" and "the app" mean this app.
            """
        } ?? "\nThe person is in the Library, not inside an app."
        let system = """
        You route requests inside HTMLApp, an iPhone app where Forge builds and edits small apps. Messages are often spoken, so expect filler words and transcription slips ("an other app" means "another app").
        Decide what the person wants:
        - "build": a NEW, separate app. Signals: "make/build/create (me) an app", "another app", "a new app", "a separate app", "an app that/for/to …", describing a whole different purpose.
        - "edit": change an EXISTING app. Set app_id. Inside an app, changes to "it/this/the app" or to things on its screen are edits of that app ("add dark mode", "make the button bigger", "can you make it blue?"). Naming a different existing app means an edit of that app.
        - "answer": information only, nothing built or changed: questions about their apps, how this app works, what Forge or HTMLApp can do, advice or ideas ("what does this button do?", "which of my apps tracks money?", "can Forge make widgets?").
        A polite request phrased as a question ("can you make a timer app?", "could you add a reset button?") is build or edit, not answer.
        Being inside an app does NOT make "make another app that …" an edit: that is build.
        \(current)
        Return only: <intent>{"intent":"build|edit|answer","app_id":""}</intent>
        """
        let user = "MESSAGE:\n\(text)\n\nTHEIR APPS:\n\(inventory.isEmpty ? "(none)" : inventory)"
        guard let response = try? await AIProviderClient.complete(
            config: config, system: system, messages: [("user", user)],
            timeout: 25, maxTokens: 200, plannerRole: true
        ) else { return fallback }
        var body = AIHTMLAgent.value("intent", in: response)
        if body.isEmpty, let start = response.firstIndex(of: "{"), let end = response.lastIndex(of: "}"), start < end {
            body = String(response[start...end])
        }
        guard let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let intent = object["intent"] as? String else { return fallback }
        switch intent {
        case "answer": return .answer
        case "edit":
            let id = (object["app_id"] as? String) ?? ""
            if apps.contains(where: { $0.id == id }) { return .edit(appID: id) }
            if let focusApp { return .edit(appID: focusApp.id) }
            return .build
        default:
            return focusApp.map { .edit(appID: $0.id) } ?? .build
        }
    }

    private static func containsRequestVerb(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["make", "build", "create", "add ", "change", "fix", "remove", "turn ", "update"].contains { lower.contains($0) }
    }

    /// The quick model when one is set (routing is a tiny task), otherwise the planner.
    private static var routerConfiguration: AIProviderConfiguration {
        if !AISettingsStore.quickModel.isEmpty {
            return ForgeRunOptions.$quick.withValue(true) { AISettingsStore.configuration(for: .planner) }
        }
        return AISettingsStore.configuration(for: .planner)
    }
}
