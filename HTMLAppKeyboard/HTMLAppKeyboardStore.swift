import Foundation
import Security

/// The one HTML keyboard currently published by a saved app, shared with the
/// keyboard extension. Compiled into both targets.
struct HTMLAppKeyboardDefinition: Codable, Equatable {
    var appID: String
    var appName: String
    var name: String
    var html: String
    var height: Double
    var updatedAt: Date
}

/// How the app hands the keyboard to its extension depends on how HTMLApp was
/// signed:
/// 1. HTMLApp's own App Group (TrollStore, developer builds).
/// 2. Another App Group that the signer's profile put in both binaries.
/// 3. A shared keychain item under the signing team's prefix. Most cert
///    profiles have no App Groups at all, but they do allow `TEAMID.*`
///    keychain groups, so this works where 1 and 2 can't.
enum HTMLAppKeyboardStore {
    static let groupID = "group.com.mekabrine.htmlapp"
    static let minimumHeight: Double = 160
    static let maximumHeight: Double = 400
    static let maximumBytes = 2 * 1024 * 1024

    // MARK: Public API

    static var isAvailable: Bool { directory != nil || keychainUsable }

    /// Plain words for setup screens and support.
    static var transportDescription: String {
        if let group = activeGroup { return group == groupID ? "HTMLApp App Group" : "signer App Group \(group)" }
        if keychainUsable { return "shared keychain (\(keychainGroup ?? "?"))" }
        return "none"
    }

    static func load() -> HTMLAppKeyboardDefinition? {
        let fromFile = definitionURL.flatMap { try? Data(contentsOf: $0) }.flatMap(decode)
        let fromKeychain = keychainRead(account: definitionAccount).flatMap(decompress).flatMap(decode)
        switch (fromFile, fromKeychain) {
        case let (file?, key?): return file.updatedAt >= key.updatedAt ? file : key
        case let (file?, nil): return file
        case let (nil, key?): return key
        default: return nil
        }
    }

    @discardableResult
    static func save(_ definition: HTMLAppKeyboardDefinition) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(definition) else { return false }
        var saved = false
        if let url = definitionURL, (try? data.write(to: url, options: .atomic)) != nil { saved = true }
        // Also keep the keychain copy: the extension may only see that one
        // when the two binaries were signed with different groups.
        if let packed = compress(data), keychainWrite(packed, account: definitionAccount) { saved = true }
        return saved
    }

    static func remove(ownedBy appID: String) {
        guard let current = load(), current.appID == appID else { return }
        if let url = definitionURL { try? FileManager.default.removeItem(at: url) }
        keychainDelete(account: definitionAccount)
    }

    /// Written by the keyboard each time iOS shows it, so the app can tell
    /// whether the user has turned it on (needs Full Access to succeed).
    static func markSeen() {
        let stamp = String(Date().timeIntervalSince1970)
        if let url = seenURL { try? stamp.write(to: url, atomically: true, encoding: .utf8) }
        _ = keychainWrite(Data(stamp.utf8), account: seenAccount)
    }

    static var lastSeen: Date? {
        let fileStamp = seenURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }.flatMap(Double.init)
        let keyStamp = keychainRead(account: seenAccount).flatMap { String(data: $0, encoding: .utf8) }.flatMap(Double.init)
        guard let seconds = [fileStamp, keyStamp].compactMap({ $0 }).max() else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    // MARK: App Group

    private static let isExtension = Bundle.main.bundleURL.pathExtension == "appex"

    /// Groups this process may use: ours first, then any the signer declared.
    /// In the app, only groups the keyboard extension also declares count.
    private static let activeGroup: String? = {
        var candidates = [groupID]
        let own = HTMLAppSigningInfo.applicationGroups(of: Bundle.main)
        if isExtension {
            candidates += own
        } else if let keyboard = Bundle.main.builtInPlugInsURL.flatMap({ Bundle(url: $0.appendingPathComponent("HTMLAppKeyboard.appex")) }) {
            let theirs = Set(HTMLAppSigningInfo.applicationGroups(of: keyboard))
            candidates += own.filter { theirs.contains($0) }
        }
        var seen = Set<String>()
        let accessible = candidates.filter { seen.insert($0).inserted }
            .filter { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
        // In the extension, prefer the group that already holds a keyboard.
        if isExtension, let withKeyboard = accessible.first(where: { group in
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
                .map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Keyboard/keyboard.json").path) } ?? false
        }) {
            return withKeyboard
        }
        return accessible.first
    }()

    private static var directory: URL? {
        guard let group = activeGroup,
              let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        let folder = base.appendingPathComponent("Keyboard", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static var definitionURL: URL? { directory?.appendingPathComponent("keyboard.json") }
    private static var seenURL: URL? { directory?.appendingPathComponent("keyboard-last-seen.txt") }

    // MARK: Shared keychain

    private static let service = "com.mekabrine.htmlapp.keyboard"
    private static let definitionAccount = "keyboard.json.lzfse"
    private static let seenAccount = "keyboard-last-seen"

    /// `TEAMID.com.mekabrine.htmlapp.shared`, using the team that signed us.
    private static let keychainGroup: String? = {
        guard let team = HTMLAppSigningInfo.teamIdentifier else { return nil }
        return team + ".com.mekabrine.htmlapp.shared"
    }()

    private static let keychainUsable: Bool = {
        guard keychainGroup != nil else { return false }
        if isExtension { return keychainRead(account: definitionAccount) != nil }
        let probe = Data("HTMLApp".utf8)
        guard keychainWrite(probe, account: "probe") else { return false }
        defer { keychainDelete(account: "probe") }
        return keychainRead(account: "probe") == probe
    }()

    private static func baseQuery(account: String) -> [String: Any]? {
        guard let group = keychainGroup else { return nil }
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrAccessGroup as String: group]
    }

    private static func keychainRead(account: String) -> Data? {
        guard var query = baseQuery(account: account) else { return nil }
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    private static func keychainWrite(_ data: Data, account: String) -> Bool {
        guard let query = baseQuery(account: account) else { return false }
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query
        add[kSecValueData as String] = data
        // Readable by the keyboard after the first unlock, never synced off the phone.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    private static func keychainDelete(account: String) {
        guard let query = baseQuery(account: account) else { return }
        SecItemDelete(query as CFDictionary)
    }

    // MARK: Encoding

    private static func decode(_ data: Data) -> HTMLAppKeyboardDefinition? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(HTMLAppKeyboardDefinition.self, from: data)
    }

    private static func compress(_ data: Data) -> Data? {
        try? (data as NSData).compressed(using: .lzfse) as Data
    }

    private static func decompress(_ data: Data) -> Data? {
        try? (data as NSData).decompressed(using: .lzfse) as Data
    }
}

/// Reads what the signer actually granted: the entitlements embedded in a
/// binary and the bundle's provisioning profile. Both are XML plists inside
/// signed data, so finding the plist text is enough.
enum HTMLAppSigningInfo {
    static func applicationGroups(of bundle: Bundle) -> [String] {
        var groups: [String] = []
        for plist in plists(in: bundle) {
            let entitlements = (plist["Entitlements"] as? [String: Any]) ?? plist
            groups += (entitlements["com.apple.security.application-groups"] as? [String]) ?? []
        }
        var seen = Set<String>()
        return groups.filter { $0.hasPrefix("group.") && $0.count < 256 && seen.insert($0).inserted }
    }

    static let teamIdentifier: String? = {
        for plist in plists(in: .main) {
            if let team = (plist["TeamIdentifier"] as? [String])?.first, !team.isEmpty { return team }
            let entitlements = (plist["Entitlements"] as? [String: Any]) ?? plist
            if let team = entitlements["com.apple.developer.team-identifier"] as? String, !team.isEmpty { return team }
            if let appID = entitlements["application-identifier"] as? String,
               let prefix = appID.split(separator: ".").first, prefix.count == 10 { return String(prefix) }
        }
        return nil
    }()

    private static func plists(in bundle: Bundle) -> [[String: Any]] {
        var sources: [Data] = []
        if let profile = try? Data(contentsOf: bundle.bundleURL.appendingPathComponent("embedded.mobileprovision")) {
            sources.append(profile)
        }
        if let executable = bundle.executableURL, let data = try? Data(contentsOf: executable, options: .mappedIfSafe) {
            // The code signature, which holds the entitlements, is at the end;
            // skip string literals earlier in the binary.
            let tail = 6 * 1024 * 1024
            sources.append(data.count > tail ? data.subdata(in: data.count - tail..<data.count) : data)
        }
        return sources.flatMap(xmlPlists)
    }

    /// Every `<?xml … </plist>` run in the data that parses as a dictionary.
    private static func xmlPlists(in data: Data) -> [[String: Any]] {
        let start = Data("<?xml".utf8), end = Data("</plist>".utf8)
        var results: [[String: Any]] = []
        var cursor = data.startIndex
        // Find each closing tag, then the nearest opening before it, so
        // stray "<?xml" text earlier in a binary can't swallow the real plist.
        while results.count < 8, let close = data.range(of: end, in: cursor..<data.endIndex) {
            let floor = max(cursor, close.lowerBound - min(close.lowerBound - data.startIndex, 512 * 1024))
            if let open = data.range(of: start, options: .backwards, in: floor..<close.lowerBound) {
                let chunk = data.subdata(in: open.lowerBound..<close.upperBound)
                if let plist = try? PropertyListSerialization.propertyList(from: chunk, format: nil) as? [String: Any] {
                    results.append(plist)
                }
            }
            cursor = close.upperBound
        }
        return results
    }
}
