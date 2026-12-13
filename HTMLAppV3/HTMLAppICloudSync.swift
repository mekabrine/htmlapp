import Foundation
import CryptoKit

/// Optional iCloud Documents mirroring. Local Library and portable data remain
/// authoritative while iCloud is disabled or unavailable.
enum HTMLAppICloudPreferences {
    static let appsKey = "htmlapp.icloud.syncApps"
    static let dataKey = "htmlapp.icloud.syncData"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: appsKey) }
    static var includeData: Bool { enabled && UserDefaults.standard.bool(forKey: dataKey) }
    private static let deletedKey = "htmlapp.icloud.deleted"
    static var deleted: [String: Double] {
        get { UserDefaults.standard.dictionary(forKey: deletedKey) as? [String: Double] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: deletedKey) }
    }
    // A hash of the last agreed snapshot is enough to detect independent edits;
    // do not store another copy of personal values in UserDefaults.
    static func fingerprint<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let bytes = try? encoder.encode(value) else { return nil }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    static func appFingerprint(_ app: SavedHTMLApp) -> String? {
        var stable = app
        stable.lastOpenedAt = nil
        return fingerprint(stable)
    }
    static func baseline(kind: String, id: String) -> String? {
        UserDefaults.standard.string(forKey: "htmlapp.icloud.baseline." + kind + "." + id)
    }
    static func markSynced(kind: String, id: String, fingerprint: String) {
        UserDefaults.standard.set(fingerprint, forKey: "htmlapp.icloud.baseline." + kind + "." + id)
    }
    static func markDeleted(_ id: String) {
        var items = deleted
        items[id] = Date().timeIntervalSince1970
        deleted = items
    }
}

actor HTMLAppICloudSync {
    static let shared = HTMLAppICloudSync()
    private let fm = FileManager.default
    private var syncing = false

    struct Incoming: Sendable {
        var apps: [SavedHTMLApp] = []
        var folders: [LibraryFolder] = []
        var data: [String: [String: String]] = [:]
        var deleted: [String: Double] = [:]
        var conflicts: Set<String> = []
    }

    /// FileManager's ubiquity lookup can block: never call on the main actor.
    private func folder() -> URL? {
        guard let container = fm.url(forUbiquityContainerIdentifier: nil) else { return nil }
        let folder = container.appendingPathComponent("Documents/HTMLAppSync", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func read(_ url: URL) -> Data? {
        if fm.isUbiquitousItem(at: url) { try? fm.startDownloadingUbiquitousItem(at: url) }
        var result: Data?
        var error: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &error) { coordinated in
            result = try? Data(contentsOf: coordinated)
        }
        return result
    }

    private func write(_ data: Data, at url: URL) {
        var error: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: [], error: &error) { coordinated in
            try? data.write(to: coordinated, options: .atomic)
        }
    }

    // Coordinate the comparison and write together on this device. Never
    // replace an unreadable placeholder or an unexpectedly changed cloud file.
    private func writeIfUnchanged(_ bytes: Data, at url: URL, expected: Data?) -> Bool {
        var coordinatorError: NSError?
        var succeeded = false
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: [], error: &coordinatorError) { coordinated in
            if let expected {
                guard let actual = try? Data(contentsOf: coordinated), actual == expected else { return }
            } else {
                guard !fm.fileExists(atPath: coordinated.path), !fm.isUbiquitousItem(at: coordinated) else { return }
            }
            do { try bytes.write(to: coordinated, options: .atomic); succeeded = true }
            catch { succeeded = false }
        }
        return coordinatorError == nil && succeeded
    }

    func exchange(localApps: [SavedHTMLApp], localFolders: [LibraryFolder], localData: [String: [String: String]], localDeleted: [String: Double]) -> Incoming {
        guard HTMLAppICloudPreferences.enabled, !syncing, let root = folder() else { return Incoming() }
        syncing = true
        defer { syncing = false }
        let appRoot = root.appendingPathComponent("Apps", isDirectory: true)
        let dataRoot = root.appendingPathComponent("Data", isDirectory: true)
        try? fm.createDirectory(at: appRoot, withIntermediateDirectories: true)
        if HTMLAppICloudPreferences.includeData {
            try? fm.createDirectory(at: dataRoot, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        var incoming = Incoming()
        var deletions = localDeleted
        let deleteRoot = root.appendingPathComponent("Deleted", isDirectory: true)
        try? fm.createDirectory(at: deleteRoot, withIntermediateDirectories: true)
        for url in (try? fm.contentsOfDirectory(at: deleteRoot, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "json" {
            if let bytes = read(url), let time = try? JSONDecoder().decode(Double.self, from: bytes) {
                let id = url.deletingPathExtension().lastPathComponent
                deletions[id] = max(deletions[id] ?? 0, time)
            }
        }
        for (id, time) in deletions where (localDeleted[id] ?? 0) >= time {
            if let bytes = try? encoder.encode(time) {
                write(bytes, at: deleteRoot.appendingPathComponent(id + ".json"))
            }
        }
        incoming.deleted = deletions
        let foldersURL = root.appendingPathComponent("folders.json")
        let folderFileExists = fm.fileExists(atPath: foldersURL.path)
        let remoteFolderBytes = folderFileExists ? read(foldersURL) : nil
        let remoteFolders = remoteFolderBytes.flatMap {
            try? JSONDecoder().decode([LibraryFolder].self, from: $0)
        }
        if let remoteFolders {
            incoming.folders = remoteFolders.filter { cloud in
                !localFolders.contains(where: { $0.id == cloud.id })
            }
        }
        // Do not replace a cloud folder index that has not finished downloading.
        if !folderFileExists || remoteFolders != nil {
            var mergedFolders = localFolders
            mergedFolders.append(contentsOf: incoming.folders)
            if let bytes = try? encoder.encode(mergedFolders) { write(bytes, at: foldersURL) }
        }
        var remote: [String: SavedHTMLApp] = [:]
        var remoteBytes: [String: Data] = [:]
        var unreadableRemoteIDs = Set<String>()
        for url in (try? fm.contentsOfDirectory(at: appRoot, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "json" {
            if let bytes = read(url), let app = try? JSONDecoder().decode(SavedHTMLApp.self, from: bytes) {
                remote[app.id] = app
                remoteBytes[app.id] = bytes
            } else {
                // An iCloud file placeholder is not proof that the remote file
                // is absent. Never overwrite it while download is pending.
                unreadableRemoteIDs.insert(url.deletingPathExtension().lastPathComponent)
            }
        }
        for app in localApps {
            if (deletions[app.id] ?? 0) > app.updatedAt.timeIntervalSince1970 { continue }
            guard let localFingerprint = HTMLAppICloudPreferences.appFingerprint(app) else { continue }
            let cloudURL = appRoot.appendingPathComponent(app.id + ".json")
            if let cloud = remote.removeValue(forKey: app.id),
               let cloudFingerprint = HTMLAppICloudPreferences.appFingerprint(cloud) {
                let base = HTMLAppICloudPreferences.baseline(kind: "source", id: app.id)
                if localFingerprint == cloudFingerprint {
                    HTMLAppICloudPreferences.markSynced(kind: "source", id: app.id, fingerprint: localFingerprint)
                } else if localFingerprint == base {
                    incoming.apps.append(cloud)
                } else if cloudFingerprint == base, let bytes = try? encoder.encode(app) {
                    if writeIfUnchanged(bytes, at: cloudURL, expected: remoteBytes[app.id]) {
                        HTMLAppICloudPreferences.markSynced(kind: "source", id: app.id, fingerprint: localFingerprint)
                    } else { incoming.conflicts.insert(app.id) }
                } else {
                    // Both versions changed (or no common baseline is known).
                    // Leave both intact rather than guessing from device clocks.
                    incoming.conflicts.insert(app.id)
                }
            } else if !unreadableRemoteIDs.contains(app.id),
                      let bytes = try? encoder.encode(app),
                      writeIfUnchanged(bytes, at: cloudURL, expected: nil) {
                HTMLAppICloudPreferences.markSynced(kind: "source", id: app.id, fingerprint: localFingerprint)
            }
        }
        incoming.apps.append(contentsOf: remote.values.filter { (deletions[$0.id] ?? 0) <= $0.updatedAt.timeIntervalSince1970 })

        if HTMLAppICloudPreferences.includeData {
            // Preserve per-app data independently and never mirror permissions,
            // tokens, app-specific Keychain items, or OS authorization decisions.
            let ids = Set(localApps.map(\.id)).union(incoming.apps.map(\.id)).filter { deletions[$0] == nil }
            for id in ids {
                let url = dataRoot.appendingPathComponent(id + ".json")
                // Unreadable local data must never be published as an empty snapshot.
                if localApps.contains(where: { $0.id == id }) && localData[id] == nil { continue }
                let values = localData[id] ?? [:]
                let localURL = HTMLAppPortableDataStore.fileURL(appID: id)
                guard let current = try? HTMLAppPortableDataStore.allChecked(appID: id),
                      current == values, let localFingerprint = HTMLAppICloudPreferences.fingerprint(values) else { continue }
                let hasLocal = fm.fileExists(atPath: localURL.path)
                let hasCloud = fm.fileExists(atPath: url.path) || fm.isUbiquitousItem(at: url)
                if hasCloud {
                    guard let bytes = read(url),
                          let decoded = try? JSONDecoder().decode([String: String].self, from: bytes),
                          let cloudFingerprint = HTMLAppICloudPreferences.fingerprint(decoded) else { continue }
                    let base = HTMLAppICloudPreferences.baseline(kind: "data", id: id)
                    if hasLocal && localFingerprint == cloudFingerprint {
                        HTMLAppICloudPreferences.markSynced(kind: "data", id: id, fingerprint: localFingerprint)
                    } else if !hasLocal || localFingerprint == base {
                        incoming.data[id] = decoded
                    } else if cloudFingerprint == base, let encoded = try? encoder.encode(values) {
                        if writeIfUnchanged(encoded, at: url, expected: bytes) {
                            HTMLAppICloudPreferences.markSynced(kind: "data", id: id, fingerprint: localFingerprint)
                        } else { incoming.conflicts.insert(id) }
                    } else { incoming.conflicts.insert(id) }
                } else if fm.fileExists(atPath: localURL.path), let bytes = try? encoder.encode(values) {
                    if writeIfUnchanged(bytes, at: url, expected: nil) {
                        HTMLAppICloudPreferences.markSynced(kind: "data", id: id, fingerprint: localFingerprint)
                    } else { incoming.conflicts.insert(id) }
                }
            }
        }
        return incoming
    }
}
