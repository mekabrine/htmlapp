import Foundation

/// Fast library search. Each app's searchable text (name, summary, the words
/// people see on screen, and the source without embedded images) is extracted
/// once, cached by app and version, and searched off the main thread.
/// Matching ignores case and accents and accepts several words in any order.
final class LibrarySearchIndex: @unchecked Sendable {
    static let shared = LibrarySearchIndex()

    private struct Entry {
        let signature: String
        let name: String
        let summary: String
        let visible: String
        let source: String
    }

    private let queue = DispatchQueue(label: "com.mekabrine.htmlapp.library-search", qos: .userInitiated)
    private var entries: [String: Entry] = [:]

    /// App IDs best match first; ties keep the library's own order.
    func search(_ query: String, in apps: [SavedHTMLApp]) async -> [String] {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.performSearch(query, in: apps))
            }
        }
    }

    /// Builds missing entries in the background so the first search is instant.
    func warm(_ apps: [SavedHTMLApp]) {
        queue.async {
            for app in apps { _ = self.entry(for: app) }
            self.prune(keeping: Set(apps.map(\.id)))
        }
    }

    /// Synchronous search for callers that need a value immediately.
    func searchNow(_ query: String, in apps: [SavedHTMLApp]) -> [String] {
        queue.sync { performSearch(query, in: apps) }
    }

    /// Runs on `queue`, which owns the cache.
    private func performSearch(_ query: String, in apps: [SavedHTMLApp]) -> [String] {
        let phrase = Self.fold(query)
        let tokens = phrase.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return apps.map(\.id) }
        var scored: [(id: String, score: Int, order: Int)] = []
        for (order, app) in apps.enumerated() {
            let entry = entry(for: app)
            var total = 0
            var matchedAll = true
            for token in tokens {
                let best = Self.score(token, in: entry)
                if best == 0 { matchedAll = false; break }
                total += best
            }
            guard matchedAll else { continue }
            if tokens.count > 1 {
                if entry.name.contains(phrase) { total += 250 }
                else if entry.summary.contains(phrase) || entry.visible.contains(phrase) { total += 120 }
            }
            if entry.name == phrase { total += 400 }
            scored.append((app.id, total, order))
        }
        return scored.sorted { $0.score == $1.score ? $0.order < $1.order : $0.score > $1.score }.map(\.id)
    }

    private static func score(_ token: String, in entry: Entry) -> Int {
        if entry.name.hasPrefix(token) { return 500 }
        if entry.name.range(of: "\\b" + NSRegularExpression.escapedPattern(for: token), options: .regularExpression) != nil { return 450 }
        if entry.name.contains(token) { return 400 }
        if entry.summary.contains(token) { return 300 }
        if entry.visible.contains(token) { return 200 }
        if entry.source.contains(token) { return 100 }
        return 0
    }

    private func entry(for app: SavedHTMLApp) -> Entry {
        let signature = "\(app.updatedAt.timeIntervalSince1970)|\(app.html.utf8.count)|\(app.name)|\(app.summary.count)"
        if let cached = entries[app.id], cached.signature == signature { return cached }
        let withoutImages = Self.stripEmbeddedData(app.html)
        let entry = Entry(
            signature: signature,
            name: Self.fold(app.name),
            summary: Self.fold(app.summary),
            visible: Self.fold(String(HTMLTools.visibleText(in: withoutImages).prefix(40_000))),
            source: Self.fold(String(withoutImages.prefix(250_000)))
        )
        entries[app.id] = entry
        return entry
    }

    private func prune(keeping ids: Set<String>) {
        entries = entries.filter { ids.contains($0.key) }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Removes base64 images and fonts, which are large and never useful to search.
    static func stripEmbeddedData(_ html: String) -> String {
        html.replacingOccurrences(of: #"data:[a-zA-Z0-9.+/-]+;base64,[A-Za-z0-9+/=\s]{64,}"#,
                                  with: "data:", options: .regularExpression)
    }
}
