import Foundation

/// One reversible switch. Keep backend code, credentials and pending work intact.
enum HTMLAppBackendFeature {
    static let enabled = false
    static let unavailableMessage = "HTMLApp backends are temporarily disabled. Your saved backend data and configuration have been kept."
    /// Backends are dormant. Forge's prompts must not mention them at all, so the
    /// model never plans around, references or "explains away" a backend.
    /// The original wording is kept in `legacyAuthoringInstructions` for the day
    /// the feature is revived.
    static var authoringInstructions: String { enabled ? legacyAuthoringInstructions : "" }
    static let legacyAuthoringInstructions = """
    HTMLApp-hosted backends are temporarily disabled. Do not generate server bundles,
    deploy servers, or use HTMLApp's backend bridge. Use documented on-device
    storage and native capabilities, or verified browser-safe public services.
    Explain any feature that still requires an external server; never fake success.
    Preserve existing backend source and data during unrelated edits, without activating it.
    """
}
