import Foundation
import ActivityKit

@available(iOS 16.2, *)
struct HTMLAppForgeActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var phase: String
        var progress: Double
        /// Zero-based index into `HTMLAppForgeStages.all`.
        var stage: Int? = nil
        /// True once Forge has a reviewable result (success state).
        var finished: Bool? = nil
        /// True when the run stopped or failed.
        var failed: Bool? = nil
    }
    var jobID: String
    var isEdit: Bool
    var startedAt: Date? = nil
    /// Short label for what is being built, e.g. the request's first words.
    var title: String? = nil
}

/// The stages shown in Forge's Dynamic Island stepper.
enum HTMLAppForgeStages {
    static let all: [(title: String, symbol: String)] = [
        ("Plan", "lightbulb.fill"),
        ("Research", "globe"),
        ("Build", "hammer.fill"),
        ("Check", "checkmark.seal.fill"),
        ("Polish", "paintbrush.fill")
    ]

    /// Maps a Forge phase string to a stage index.
    static func stage(for phase: String) -> Int {
        let text = phase.lowercased()
        if ["polish", "overhaul", "icon", "artwork", "redesign"].contains(where: text.contains) { return 4 }
        if ["check", "verif", "repair", "diagnos", "review"].contains(where: text.contains) { return 3 }
        if ["generat", "patch", "build", "modules", "continu", "writing"].contains(where: text.contains) { return 2 }
        if ["research", "api", "web", "capabilit", "place", "browsing", "search"].contains(where: text.contains) { return 1 }
        return 0
    }
}
