import Foundation

struct ForgeDraftCheckpoint: Codable, Equatable {
    var startedAt: Date?
    var savedAt: Date
    var originalPrompt: String
    var refinedBrief: String
    var research: String
    var html: String
    var description: String
    var iconScript: String
    var phase: String
    var existingAppID: String?
    var streamedByteCount: Int
    var backendRequired: Bool? = nil
    var verification: String? = nil
    var editSummary: String? = nil
    var appliedRequests: [String]? = nil
    var appliedSummaries: [String]? = nil
    var sourceReadyForChecks: Bool? = nil
    var pendingEdit: String? = nil
    var blockingQA: Bool? = nil
    var failedCheckRetries: Int? = nil
    var continuedAfterFailedChecks: Bool? = nil
}

enum ForgeDraftCheckpointStore {
    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HTMLApp", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("forge-draft.json")
    }

    static func load() -> ForgeDraftCheckpoint? {
        pendingLock.lock()
        let unsaved = pending
        pendingLock.unlock()
        if let unsaved { return unsaved }
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ForgeDraftCheckpoint.self, from: data)
    }

    private static let ioQueue = DispatchQueue(label: "com.mekabrine.htmlapp.forge-draft", qos: .utility)
    private static let pendingLock = NSLock()
    private static var pending: ForgeDraftCheckpoint?
    private static var writeScheduled = false

    /// Saves off the main thread. Rapid saves are coalesced so only the newest
    /// checkpoint is encoded and written; a large draft never stalls Forge.
    static func save(_ checkpoint: ForgeDraftCheckpoint) {
        pendingLock.lock()
        pending = checkpoint
        let shouldSchedule = !writeScheduled
        writeScheduled = true
        pendingLock.unlock()
        guard shouldSchedule else { return }
        let url = fileURL
        ioQueue.asyncAfter(deadline: .now() + 0.4) {
            pendingLock.lock()
            let latest = pending
            pending = nil
            writeScheduled = false
            pendingLock.unlock()
            guard let latest else { return }
            do {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(latest)
                try data.write(to: url, options: .atomic)
            } catch {
                // Draft recovery is best-effort and must never block Forge.
            }
        }
    }

    static func clear() {
        pendingLock.lock()
        pending = nil
        pendingLock.unlock()
        let url = fileURL
        // A write already scheduled finds nothing pending and writes nothing.
        ioQueue.sync { try? FileManager.default.removeItem(at: url) }
    }
}
