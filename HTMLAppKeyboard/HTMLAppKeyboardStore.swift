import Foundation

/// The one HTML keyboard currently published by a saved app, shared with the
/// keyboard extension through the App Group. Compiled into both targets.
struct HTMLAppKeyboardDefinition: Codable, Equatable {
    var appID: String
    var appName: String
    var name: String
    var html: String
    var height: Double
    var updatedAt: Date
}

enum HTMLAppKeyboardStore {
    static let groupID = "group.com.mekabrine.htmlapp"
    static let minimumHeight: Double = 160
    static let maximumHeight: Double = 400
    static let maximumBytes = 2 * 1024 * 1024

    private static var directory: URL? {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else { return nil }
        let folder = base.appendingPathComponent("Keyboard", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static var definitionURL: URL? { directory?.appendingPathComponent("keyboard.json") }
    private static var seenURL: URL? { directory?.appendingPathComponent("keyboard-last-seen.txt") }

    static var isAvailable: Bool { directory != nil }

    static func load() -> HTMLAppKeyboardDefinition? {
        guard let url = definitionURL, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(HTMLAppKeyboardDefinition.self, from: data)
    }

    @discardableResult
    static func save(_ definition: HTMLAppKeyboardDefinition) -> Bool {
        guard let url = definitionURL else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(definition) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    static func remove(ownedBy appID: String) {
        guard let current = load(), current.appID == appID, let url = definitionURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Written by the keyboard each time iOS shows it, so the app can tell
    /// whether the user has turned it on.
    static func markSeen() {
        guard let url = seenURL else { return }
        try? String(Date().timeIntervalSince1970).write(to: url, atomically: true, encoding: .utf8)
    }

    static var lastSeen: Date? {
        guard let url = seenURL, let text = try? String(contentsOf: url, encoding: .utf8),
              let seconds = Double(text) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
