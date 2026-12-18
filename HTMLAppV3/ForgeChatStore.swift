import Foundation

// MARK: - Conversations

/// An app Forge built, edited or pointed to, shown as an invite-style card.
struct ForgeAppCard: Codable, Equatable {
    let appID: String
    /// "Built", "Edited" or "Open".
    let verb: String
}

struct ForgeChatMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable {
        case user, assistant, notice
        /// Results of Forge's actions. Sent to the model, never shown.
        case tool
    }
    var id = UUID()
    let role: Role
    var text: String
    var appCard: ForgeAppCard? = nil
    var createdAt = Date()
}

struct ForgeConversation: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var createdAt = Date()
    var updatedAt = Date()
    /// The app the chat was started from, if any.
    var focusAppID: String?
    /// Rolling summary of older messages, so long chats stay cheap.
    var summary = ""
    var messages: [ForgeChatMessage] = []

    var visibleMessages: [ForgeChatMessage] { messages.filter { $0.role != .tool } }
    var preview: String {
        visibleMessages.last(where: { $0.role == .assistant || $0.role == .user })?.text
            .replacingOccurrences(of: "\n", with: " ").prefix(90).description ?? ""
    }
}

/// Saved Forge chats, kept in Application Support.
@MainActor
final class ForgeChatStore: ObservableObject {
    static let shared = ForgeChatStore()
    static let conversationLimit = 60
    static let messageLimit = 240

    @Published private(set) var conversations: [ForgeConversation] = []
    private var loaded = false
    private var saveScheduled = false

    private var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ForgeChats", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("chats.json")
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? decoder.decode([ForgeConversation].self, from: data) {
            conversations = saved.sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    func conversation(_ id: UUID) -> ForgeConversation? {
        loadIfNeeded()
        return conversations.first { $0.id == id }
    }

    func create(focusAppID: String?) -> ForgeConversation {
        loadIfNeeded()
        let conversation = ForgeConversation(title: "New chat", focusAppID: focusAppID)
        conversations.insert(conversation, at: 0)
        if conversations.count > Self.conversationLimit { conversations.removeLast(conversations.count - Self.conversationLimit) }
        scheduleSave()
        return conversation
    }

    func update(_ conversation: ForgeConversation) {
        loadIfNeeded()
        var copy = conversation
        copy.updatedAt = Date()
        if copy.messages.count > Self.messageLimit { copy.messages.removeFirst(copy.messages.count - Self.messageLimit) }
        if copy.title == "New chat", let first = copy.messages.first(where: { $0.role == .user }) {
            copy.title = String(first.text.replacingOccurrences(of: "\n", with: " ").prefix(48))
        }
        conversations.removeAll { $0.id == copy.id }
        conversations.insert(copy, at: 0)
        scheduleSave()
    }

    func delete(_ id: UUID) {
        conversations.removeAll { $0.id == id }
        scheduleSave()
    }

    /// Adds an "open this app" card after Forge builds or edits an app.
    func appendAppCard(conversationID: UUID, appID: String, verb: String) {
        guard var conversation = conversation(conversationID) else { return }
        conversation.messages.append(ForgeChatMessage(role: .assistant, text: "", appCard: ForgeAppCard(appID: appID, verb: verb)))
        conversation.messages.append(ForgeChatMessage(role: .tool, text: "[TOOL RESULTS]\nForge \(verb.lowercased()) the app with id \(appID) and the person saved it."))
        update(conversation)
        NotificationCenter.default.post(name: Self.didChange, object: conversationID)
    }

    static let didChange = Notification.Name("ForgeChatStore.didChange")

    /// The chat that just asked Forge to build or edit; the Forge screen
    /// claims it so the saved app can be posted back as a card.
    private var pendingLink: (id: UUID, at: Date)?
    /// Set after a build from a chat is saved, so the Library reopens it.
    @Published var reopenRequest: UUID?

    func markPendingLink(_ conversationID: UUID) { pendingLink = (conversationID, Date()) }

    func claimPendingLink() -> UUID? {
        defer { pendingLink = nil }
        guard let link = pendingLink, Date().timeIntervalSince(link.at) < 90 else { return nil }
        return link.id
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            let snapshot = self.conversations
            let url = self.fileURL
            DispatchQueue.global(qos: .utility).async {
                if let data = try? encoder.encode(snapshot) { try? data.write(to: url, options: .atomic) }
            }
        }
    }
}

// MARK: - Memory

/// Short facts Forge keeps between chats ("prefers dark themes", "the
/// Pretzel Plan app is for work shifts"). Capped and compact so every chat
/// can include it cheaply; the person can see and delete each one.
@MainActor
final class ForgeMemoryStore: ObservableObject {
    static let shared = ForgeMemoryStore()
    static let limit = 40

    struct Item: Identifiable, Codable, Equatable {
        var id = UUID()
        var text: String
        var createdAt = Date()
    }

    @Published private(set) var items: [Item] = []
    private let key = "htmlapp.forge.memory.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Item].self, from: data) {
            items = saved
        }
    }

    @discardableResult
    func remember(_ raw: String) -> Bool {
        let text = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard text.count >= 3 else { return false }
        let lower = text.lowercased()
        // Replace a near-duplicate instead of piling up variants.
        items.removeAll { $0.text.lowercased() == lower || $0.text.lowercased().contains(lower) || lower.contains($0.text.lowercased()) }
        items.append(Item(text: text))
        if items.count > Self.limit { items.removeFirst(items.count - Self.limit) }
        save()
        return true
    }

    @discardableResult
    func forget(_ raw: String) -> Int {
        let needle = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return 0 }
        let before = items.count
        items.removeAll { $0.text.lowercased().contains(needle) || needle.contains($0.text.lowercased()) }
        save()
        return before - items.count
    }

    func delete(_ item: Item) {
        items.removeAll { $0.id == item.id }
        save()
    }

    func clear() {
        items = []
        save()
    }

    /// Newest first, capped so the prompt stays small.
    var promptBlock: String {
        var lines: [String] = []
        var size = 0
        for item in items.reversed() {
            let line = "- " + item.text
            size += line.utf8.count
            if size > 2_500 { break }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: - Settings access

/// What Forge may see and change in HTMLApp's settings for debugging.
/// API keys live in the Keychain and are never included; anything that
/// looks like a secret, and per-app saved data, is filtered out as well.
@MainActor
enum ForgeSettingsAccess {
    struct Entry {
        let key: String
        let value: Any
        var display: String {
            switch value {
            case let bool as Bool: return bool ? "true" : "false"
            case let number as NSNumber: return number.stringValue
            case let string as String:
                // Never echo a key someone pasted into a URL.
                let safe = string.replacingOccurrences(of: #"(?i)((?:api[_-]?)?key|token|secret|sig)=[^&\s]+"#,
                                                       with: "$1=hidden", options: .regularExpression)
                return safe.count > 160 ? String(safe.prefix(160)) + "…" : safe
            default: return String(describing: value)
            }
        }
        var changeable: Bool {
            if let string = value as? String { return string.count <= 160 }
            return value is NSNumber || value is Bool
        }
    }

    private static let secretWords = ["apikey", "api_key", "api.key", "api-key", "secret", "token", "password",
                                      "passcode", "credential", "bearer", "authorization", "private", "pin"]
    private static let excludedPrefixes = ["htmlapp.appdata", "htmlapp.portable", "htmlapp.linkedapps",
                                           "htmlapp.notificationactions", "htmlapp.runtime.localid",
                                           "htmlapp.forge.memory", "htmlapp.widget", "htmlapp.securestorage",
                                           "htmlapp.sqlite", "htmlapp.shared.", "htmlapp.forge.conversation",
                                           "htmlapp.forgeworkhistory", "htmlapp.camera", "htmlapp.icloud.baseline",
                                           "htmlapp.icloud.deleted", "htmlapp.backend.pending"]

    static func entries() -> [Entry] {
        UserDefaults.standard.dictionaryRepresentation().compactMap { key, value in
            let lower = key.lowercased()
            guard lower.contains("htmlapp") || lower.hasPrefix("forge"),
                  !secretWords.contains(where: lower.contains),
                  !excludedPrefixes.contains(where: lower.hasPrefix) else { return nil }
            guard value is String || value is NSNumber || value is Bool else { return nil }
            return Entry(key: key, value: value)
        }
        .sorted { $0.key < $1.key }
    }

    static func snapshot() -> String {
        var lines = ["API key: " + (AISettingsStore.apiKey.isEmpty ? "not set" : "set (hidden)")]
        lines.append("AI model: \(AISettingsStore.model)" + (AISettingsStore.quickModel.isEmpty ? "" : " · quick model: \(AISettingsStore.quickModel)"))
        lines.append("App Tester model: " + (AISettingsStore.verifierModelOverride.isEmpty ? "same as coding model" : AISettingsStore.verifierModelOverride))
        lines.append("App checks mode: \(ForgeTestMode.selected.rawValue)")
        lines.append("Whisper available: \(HTMLAppOfflineSpeech.whisperAvailable ? "yes" : "no")")
        for entry in entries().prefix(220) {
            lines.append("\(entry.key) = \(entry.display)")
        }
        return lines.joined(separator: "\n")
    }

    enum ChangeError: LocalizedError {
        case unknown(String), notAllowed(String), badValue(String)
        var errorDescription: String? {
            switch self {
            case .unknown(let key): return "There is no setting named \(key)."
            case .notAllowed(let key): return "\(key) can't be changed from a chat."
            case .badValue(let key): return "That value doesn't fit \(key)."
            }
        }
    }

    /// Validates a change; returns (old, new) display values without applying it.
    static func prepare(key: String, value raw: String) throws -> (old: String, new: Any, newDisplay: String) {
        guard let entry = entries().first(where: { $0.key == key }) else { throw ChangeError.unknown(key) }
        guard entry.changeable else { throw ChangeError.notAllowed(key) }
        // Where the API key is sent, and what apps may reach, stay with the person.
        let lower = key.lowercased()
        guard !["url", "endpoint", "host", "domain", "network", "permission", "approved"].contains(where: lower.contains) else {
            throw ChangeError.notAllowed(key)
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let newValue: Any
        switch entry.value {
        case is String:
            guard text.count <= 160 else { throw ChangeError.badValue(key) }
            newValue = text
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            guard let bool = parseBool(text) else { throw ChangeError.badValue(key) }
            newValue = bool
        case is Bool:
            guard let bool = parseBool(text) else { throw ChangeError.badValue(key) }
            newValue = bool
        case let number as NSNumber:
            if String(cString: number.objCType) == "d" || String(cString: number.objCType) == "f" {
                guard let double = Double(text) else { throw ChangeError.badValue(key) }
                newValue = double
            } else {
                guard let int = Int(text) else { throw ChangeError.badValue(key) }
                newValue = int
            }
        default:
            throw ChangeError.notAllowed(key)
        }
        let display = Entry(key: key, value: newValue).display
        return (entry.display, newValue, display)
    }

    static func apply(key: String, value: Any) {
        UserDefaults.standard.set(value, forKey: key)
    }

    private static func parseBool(_ text: String) -> Bool? {
        switch text.lowercased() {
        case "true", "yes", "on", "1", "enabled": return true
        case "false", "no", "off", "0", "disabled": return false
        default: return nil
        }
    }
}
