import Foundation

/// Live signal of what Forge is doing to the source, used by the voxel
/// visualizer and the "receiving / waiting" status line.
///
/// Counts are cumulative for the current run; the view reacts to increases.
/// `lastDataAt` is the last time any bytes arrived from the AI, which lets the
/// screen say plainly when Forge is waiting on the provider instead of looking
/// stuck.
struct ForgeEditPulse: Equatable {
    enum Kind { case added, removed, changed }

    var added = 0
    var removed = 0
    var changed = 0
    /// Bytes received from the AI in the current request.
    var bytes = 0
    var lastDataAt: Date?
    /// When the current AI request began, for "waiting 0:42" copy.
    var requestStartedAt: Date?
    /// Moving estimate of bytes per second while data flows.
    var bytesPerSecond: Double = 0
    /// Lines in the app before an edit (0 for a new build). Edits show voxel
    /// changes in proportion to this, so removing half the file removes half
    /// the voxels.
    var baseLines = 0

    mutating func record(_ kind: Kind, count: Int) {
        guard count > 0 else { return }
        switch kind {
        case .added: added += count
        case .removed: removed += count
        case .changed: changed += count
        }
    }

    mutating func beginRequest(at date: Date = Date()) {
        requestStartedAt = date
        bytes = 0
        bytesPerSecond = 0
    }

    mutating func receive(bytes newBytes: Int, over interval: TimeInterval, at date: Date = Date()) {
        guard newBytes > 0 else { return }
        bytes += newBytes
        lastDataAt = date
        let instant = interval > 0 ? Double(newBytes) / interval : 0
        bytesPerSecond = bytesPerSecond == 0 ? instant : bytesPerSecond * 0.7 + instant * 0.3
    }
}

/// Cheap line diff for the visualizer. It compares line multisets instead of
/// running a full LCS, which is O(n) and accurate enough to say how many lines
/// were added, removed, or edited. Paired add/remove lines count as edits.
enum ForgeLineDiff {
    struct Counts: Equatable {
        var added = 0
        var removed = 0
        var changed = 0
    }

    static func counts(old: String, new: String) -> Counts {
        var tally: [Substring: Int] = [:]
        for line in significantLines(old) { tally[line, default: 0] += 1 }
        var added = 0
        for line in significantLines(new) {
            if let count = tally[line], count > 0 {
                tally[line] = count - 1
            } else {
                added += 1
            }
        }
        let removed = tally.values.reduce(0, +)
        let changed = min(added, removed)
        return Counts(added: added - changed, removed: removed - changed, changed: changed)
    }

    private static func significantLines(_ text: String) -> [Substring] {
        text.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    /// Non-empty lines, matching what `counts` compares.
    static func lineCount(_ text: String) -> Int {
        significantLines(text).count
    }

    /// Number of line breaks in a streamed chunk.
    static func newlineCount(_ text: String) -> Int {
        var count = 0
        for byte in text.utf8 where byte == 10 { count += 1 }
        return count
    }
}

/// Tracks AI requests in flight across every Forge call (plan, research,
/// build, checks, icon), so the progress screen can tell "waiting for the AI"
/// apart from "working on device". Updates are throttled to stay cheap.
@MainActor
final class AIRequestMonitor: ObservableObject {
    static let shared = AIRequestMonitor()

    @Published private(set) var inFlight = 0
    /// Start of the oldest request still running.
    @Published private(set) var waitingSince: Date?
    /// Last time any request received bytes.
    @Published private(set) var lastDataAt: Date?

    private var starts: [UUID: Date] = [:]

    func begin() -> UUID {
        let id = UUID()
        starts[id] = Date()
        inFlight = starts.count
        waitingSince = starts.values.min()
        return id
    }

    func end(_ id: UUID) {
        starts[id] = nil
        inFlight = starts.count
        waitingSince = starts.values.min()
    }

    func markData() {
        let now = Date()
        if let last = lastDataAt, now.timeIntervalSince(last) < 0.5 { return }
        lastDataAt = now
    }

}
