import Foundation
import ActivityKit

/// Host-owned Forge progress, separate from activities created by saved HTML apps.
@MainActor
@available(iOS 16.2, *)
enum HTMLAppForgeActivityService {
    static let warning = "Do not leave HTMLApp or turn off your phone for more than 20 seconds at a time for now."
    private static var activeJob: String?
    private static var lastProgress: Double = 0
    private static var lastStage = 0

    static func recoverStale() async {
        for activity in Activity<HTMLAppForgeActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        activeJob = nil
    }

    static func start(job: String, edit: Bool, phase: String, title: String? = nil) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // Don't leave duplicate activities if a new job replaces an old job.
        await recoverStale()
        lastProgress = 0.04
        lastStage = 0
        do {
            let activity = try Activity<HTMLAppForgeActivityAttributes>.request(
                attributes: HTMLAppForgeActivityAttributes(
                    jobID: job, isEdit: edit, startedAt: Date(),
                    title: title.map { String($0.prefix(40)) }),
                content: ActivityContent(state: .init(phase: phase, progress: lastProgress, stage: 0), staleDate: nil),
                pushType: nil
            )
            activeJob = activity.attributes.jobID
        } catch {
            // Live Activities can be disabled or throttled; never interrupt Forge.
            NSLog("HTMLApp Forge Live Activity unavailable: %@", error.localizedDescription)
        }
    }

    static func update(job: String, phase: String) async {
        guard activeJob == job,
              let activity = Activity<HTMLAppForgeActivityAttributes>.activities.first(where: { $0.attributes.jobID == job })
        else { return }
        let stage = max(lastStage, HTMLAppForgeStages.stage(for: phase))
        lastStage = stage
        // Progress only moves forward: a stage's band, nudged a little on each
        // phase change within it so the bar keeps visibly advancing.
        let count = Double(HTMLAppForgeStages.all.count)
        let bandStart = Double(stage) / count
        let bandEnd = Double(stage + 1) / count
        let nudged = max(bandStart + 0.02, lastProgress + (bandEnd - bandStart) * 0.25)
        lastProgress = min(0.96, min(bandEnd - 0.01, nudged))
        await activity.update(ActivityContent(
            state: .init(phase: String(phase.prefix(85)), progress: lastProgress, stage: stage),
            staleDate: Date().addingTimeInterval(15 * 60)
        ))
    }

    static func finish(job: String, success: Bool = true) async {
        guard activeJob == job else { return }
        activeJob = nil
        for activity in Activity<HTMLAppForgeActivityAttributes>.activities where activity.attributes.jobID == job {
            let final = HTMLAppForgeActivityAttributes.ContentState(
                phase: success ? (activity.attributes.isEdit ? "Edit ready" : "Your app is ready") : "Stopped",
                progress: success ? 1 : lastProgress,
                stage: success ? HTMLAppForgeStages.all.count - 1 : lastStage,
                finished: success, failed: !success)
            // Leave the success state visible briefly, then let iOS remove it.
            await activity.end(ActivityContent(state: final, staleDate: nil),
                               dismissalPolicy: success ? .after(Date().addingTimeInterval(8)) : .immediate)
        }
    }
}
