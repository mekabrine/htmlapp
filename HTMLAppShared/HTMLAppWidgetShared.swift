import Foundation
import CryptoKit
#if canImport(UIKit)
import UIKit
#endif

enum HTMLAppSharedContainer {
    static let originalGroupID = "group.com.mekabrine.htmlapp"
    static var appGroupID: String { HTMLAppProviderStorage.selectedGroup }
    static var directory: URL? { HTMLAppProviderStorage.directory(group: appGroupID) }

    static var appGroupAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) != nil
    }

    static var defaults: UserDefaults {
        appGroupID == originalGroupID ? (UserDefaults(suiteName: originalGroupID) ?? .standard) : .standard
    }
}

/// A widget link proves it was authored by the current App Group rather than
/// trusting action IDs supplied by an arbitrary external URL.
enum HTMLAppWidgetActionLink {
    private static var secretURL: URL? {
        HTMLAppSharedContainer.directory?.appendingPathComponent("htmlapp-widget-action-key-v1.bin")
    }

    static func ensureSecret() {
        guard let url = secretURL else { return }
        guard (try? Data(contentsOf: url))?.count != 32 else { return }
        let key = SymmetricKey(size: .bits256)
        let bytes = key.withUnsafeBytes { Data($0) }
        try? bytes.write(to: url, options: .atomic)
    }

    static func signature(appID: String, widgetID: String,
                          actionID: String, itemID: String?) -> String? {
        guard let url = secretURL, let bytes = try? Data(contentsOf: url),
              bytes.count == 32 else { return nil }
        let message = [appID, widgetID, actionID, itemID ?? ""].joined(separator: "\\n")
        let digest = HMAC<SHA256>.authenticationCode(for: Data(message.utf8),
                                                     using: SymmetricKey(data: bytes))
        return Data(digest).base64EncodedString()
    }
}

struct HTMLAppWidgetAction: Codable, Hashable {
    var id: String
    var type: String
    var route: String?
    var payload: String?

    init(id: String, type: String = "open", route: String? = nil, payload: String? = nil) {
        self.id = id
        self.type = type
        self.route = route
        self.payload = payload
    }
}

struct HTMLAppWidgetItem: Codable, Hashable, Identifiable {
    var id: String
    var label: String
    var value: String
    var detail: String?
    var systemSymbol: String?
    var progress: Double?
    var action: HTMLAppWidgetAction? = nil

    init(
        id: String = UUID().uuidString,
        label: String,
        value: String,
        detail: String? = nil,
        systemSymbol: String? = nil,
        progress: Double? = nil,
        action: HTMLAppWidgetAction? = nil
    ) {
        self.id = id
        self.label = label
        self.value = value
        self.detail = detail
        self.systemSymbol = systemSymbol
        self.progress = progress
        self.action = action
    }
}

/// A declarative interval; no app-specific meaning or JavaScript is needed by WidgetKit.
struct HTMLAppWidgetTimeRange: Codable, Hashable {
    var startMs: Double
    var endMs: Double
    var upcomingLabel: String? = nil
    var inProgressLabel: String? = nil
    var completedLabel: String? = nil

    var interval: ClosedRange<Date>? {
        guard HTMLAppWidgetSnapshot.validDeadline(startMs) != nil,
              HTMLAppWidgetSnapshot.validDeadline(endMs) != nil, endMs > startMs else { return nil }
        return Date(timeIntervalSince1970: startMs / 1000)...Date(timeIntervalSince1970: endMs / 1000)
    }
    func label(at date: Date) -> String {
        guard let interval else { return "Unavailable" }
        if date < interval.lowerBound { return upcomingLabel ?? "Upcoming" }
        if date >= interval.upperBound { return completedLabel ?? "Finished" }
        return inProgressLabel ?? "In progress"
    }
}

struct HTMLAppWidgetPoint: Codable, Hashable {
    var x: Double
    var y: Double
    var isValid: Bool { x.isFinite && y.isFinite && (0...1).contains(x) && (0...1).contains(y) }
}

/// A bounded native view description, never executable Swift/HTML inside a widget.
struct HTMLAppWidgetElement: Codable, Hashable {
    var type: String
    var children: [HTMLAppWidgetElement]? = nil
    var text: String? = nil
    var field: String? = nil
    var systemSymbol: String? = nil
    var imageBase64: String? = nil
    var alignment: String? = nil
    var spacing: Double? = nil
    var padding: Double? = nil
    var fontSize: Double? = nil
    var fontWeight: String? = nil
    var fontDesign: String? = nil
    var lineLimit: Int? = nil
    var minimumScale: Double? = nil
    var foregroundHex: String? = nil
    var backgroundHex: String? = nil
    var cornerRadius: Double? = nil
    var opacity: Double? = nil
    var width: Double? = nil
    var height: Double? = nil
    var progress: Double? = nil
    var timeFormat: String? = nil
    var accessibilityLabel: String? = nil
    var verticalAlignment: String? = nil
    var expand: Bool? = nil
    var borderHex: String? = nil
    var borderWidth: Double? = nil
    var symbolRenderingMode: String? = nil
    var samples: [Double]? = nil
    var points: [HTMLAppWidgetPoint]? = nil
    var colors: [String]? = nil
    var minimum: Double? = nil
    var maximum: Double? = nil
    var lineWidth: Double? = nil
    var segments: Int? = nil
    var closed: Bool? = nil
    // Schema 3: richer branded layouts (order trackers, delivery tracks, badges).
    /// Named image published with widgets.configure/liveActivities images:{name: base64}.
    var imageName: String? = nil
    /// fit (default) or fill for image nodes.
    var contentMode: String? = nil
    /// stepper: ordered stage labels; currentStep is the zero-based active stage.
    var steps: [String]? = nil
    var currentStep: Int? = nil
    /// track: marker symbol travels along a bar; endSymbol sits at the destination.
    var endSymbol: String? = nil
    var rotation: Double? = nil
    var offsetX: Double? = nil
    var offsetY: Double? = nil
    var italic: Bool? = nil
    var strikethrough: Bool? = nil
    var monospacedDigit: Bool? = nil
    /// uppercase or lowercase.
    var textCase: String? = nil
    var kerning: Double? = nil
    /// Background gradient for any node (2–5 hex colors, top-leading → bottom-trailing).
    var gradientColors: [String]? = nil
    var shadowRadius: Double? = nil
    var shadowHex: String? = nil
    /// Numbers roll between updates instead of cross-fading (iOS 17+).
    var numeric: Bool? = nil
    /// Width/height ratio for images and shapes.
    var aspectRatio: Double? = nil
    /// Marks the node as accent-tinted in tinted/Lock Screen rendering modes.
    var accentable: Bool? = nil

    static let types: Set<String> = ["row", "column", "overlay", "text", "symbol", "image", "timer", "progress", "ring", "spacer", "divider", "circle", "rectangle", "capsule", "lineChart", "barChart", "waveform", "gauge", "segmentedMeter", "route", "path", "gradient", "stepper", "track", "badge", "label"]
    static let fields: Set<String> = ["title", "subtitle", "value", "unit", "footer", "eyebrow"]
    func isValid(depth: Int = 0, count: inout Int) -> Bool {
        count += 1
        guard depth <= 6, count <= 96, Self.types.contains(type),
              alignment == nil || ["leading", "center", "trailing"].contains(alignment!),
              field == nil || Self.fields.contains(field!),
              verticalAlignment == nil || ["top", "center", "bottom", "firstTextBaseline"].contains(verticalAlignment!),
              symbolRenderingMode == nil || ["monochrome", "hierarchical", "palette", "multicolor"].contains(symbolRenderingMode!),
              timeFormat == nil || HTMLAppWidgetSnapshot.timeFormats.contains(timeFormat!),
              fontWeight == nil || ["regular", "medium", "semibold", "bold", "heavy"].contains(fontWeight!),
              fontDesign == nil || ["default", "rounded", "serif", "monospaced"].contains(fontDesign!),
              (text?.count ?? 0) <= 500, (systemSymbol?.count ?? 0) <= 100,
              (accessibilityLabel?.count ?? 0) <= 200,
              (imageBase64?.utf8.count ?? 0) <= 100_000 else { return false }
        for (number, bounds) in [(spacing, 0.0...40.0), (padding, 0...40), (fontSize, 8...96),
                                 (minimumScale, 0.3...1), (cornerRadius, 0...100), (opacity, 0...1),
                                 (width, 1...600), (height, 1...600), (progress, 0...1), (borderWidth, 0...12)] {
            if let number, !number.isFinite || !bounds.contains(number) { return false }
        }
        if let lineLimit, !(1...6).contains(lineLimit) { return false }
        if let lineWidth, !lineWidth.isFinite || !(1...16).contains(lineWidth) { return false }
        if let segments, !(2...32).contains(segments) { return false }
        if let samples, samples.count > 64 || samples.contains(where: { !$0.isFinite || abs($0) > 1_000_000 }) { return false }
        if let points, points.count > 64 || points.contains(where: { !$0.isValid }) { return false }
        if let colors, !(2...5).contains(colors.count) || colors.contains(where: {
            $0.range(of: #"^#[0-9A-Fa-f]{6}$"#, options: .regularExpression) == nil
        }) { return false }
        for value in [minimum, maximum].compactMap({ $0 }) {
            if !value.isFinite || abs(value) > 1_000_000 { return false }
        }
        if let minimum, let maximum, minimum >= maximum { return false }
        for (number, bounds) in [(rotation, -360.0...360.0), (offsetX, -200...200), (offsetY, -200...200),
                                 (kerning, -2...12), (shadowRadius, 0...24), (aspectRatio, 0.1...10)] {
            if let number, !number.isFinite || !bounds.contains(number) { return false }
        }
        if let imageName, !HTMLAppWidgetImageStore.isValidName(imageName) { return false }
        if let contentMode, !["fit", "fill"].contains(contentMode) { return false }
        if let textCase, !["uppercase", "lowercase"].contains(textCase) { return false }
        if let steps, !(2...6).contains(steps.count) || steps.contains(where: { $0.count > 24 }) { return false }
        if let currentStep, !(0...6).contains(currentStep) { return false }
        if (endSymbol?.count ?? 0) > 100 { return false }
        let hexPattern = #"^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$"#
        if let shadowHex, shadowHex.range(of: hexPattern, options: .regularExpression) == nil { return false }
        if let gradientColors, !(2...5).contains(gradientColors.count) || gradientColors.contains(where: {
            $0.range(of: hexPattern, options: .regularExpression) == nil
        }) { return false }
        if type == "stepper", (steps?.count ?? 0) < 2 { return false }
        if ["lineChart", "barChart", "waveform"].contains(type), (samples?.count ?? 0) < 2 { return false }
        if ["route", "path"].contains(type), (points?.count ?? 0) < 2 { return false }
        let container = ["row", "column", "overlay"].contains(type)
        if !container && !(children ?? []).isEmpty { return false }
        return (children ?? []).allSatisfy { $0.isValid(depth: depth + 1, count: &count) }
    }
}

struct HTMLAppWidgetSnapshot: Codable, Hashable {
    var layout: String?
    var deadlineMs: Double? = nil
    var timeRange: HTMLAppWidgetTimeRange? = nil
    var display: String? = nil
    var timeFormat: String? = nil
    var automaticStatus: Bool? = nil
    var content: HTMLAppWidgetElement? = nil
    var familyContent: [String: HTMLAppWidgetElement]? = nil
    static let timeFormats: Set<String> = ["automatic", "hoursMinutesSeconds", "minutesSeconds", "hoursMinutes", "seconds", "minutes", "hours"]

    func customContent(for family: String) -> HTMLAppWidgetElement? { familyContent?[family] ?? content }
    var needsMinuteTimeline: Bool {
        let formats = ["hoursMinutes", "minutes", "hours"]
        func needs(_ node: HTMLAppWidgetElement) -> Bool {
            (node.type == "timer" && formats.contains(node.timeFormat ?? timeFormat ?? "automatic")) || (node.children ?? []).contains(where: needs)
        }
        return formats.contains(timeFormat ?? "automatic") || content.map(needs) == true || (familyContent?.values.contains(where: needs) ?? false)
    }
    func formattedTime(at date: Date, format: String? = nil, referenceDate: Date? = nil) -> String {
        let range = nativeTimeInterval ?? countdownDeadline.map { min(referenceDate ?? date, $0)...$0 }
        guard let range else { return value ?? "—" }
        let duration = range.upperBound.timeIntervalSince(range.lowerBound)
        let elapsed = min(max(date.timeIntervalSince(range.lowerBound), 0), duration)
        let seconds = Int((countsDown ? duration - elapsed : elapsed).rounded(countsDown ? .up : .down))
        switch format ?? timeFormat ?? "automatic" {
        case "seconds": return "\(seconds)s"
        case "minutes": return "\(seconds / 60)m"
        case "hours": return "\(seconds / 3600)h"
        case "hoursMinutes": return "\(seconds / 3600)h \(seconds % 3600 / 60)m"
        case "minutesSeconds": return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
        default:
            if seconds >= 3600 { return "\(seconds / 3600):" + String(format: "%02d:%02d", seconds % 3600 / 60, seconds % 60) }
            return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
        }
    }
    var eyebrow: String?
    var title: String?
    var subtitle: String?
    var value: String?
    var unit: String?
    var footer: String?
    var systemSymbol: String?
    var progress: Double?
    var backgroundHex: String?
    var backgroundSecondaryHex: String?
    var foregroundHex: String?
    var accentHex: String?
    var imageBase64: String?
    var items: [HTMLAppWidgetItem]?

    /// Countdown bounds are shared by the host bridge, bindings and widget renderer.
    static func validDeadline(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0, value <= 253_402_300_799_000 else { return nil }
        return value
    }
    var countdownDeadline: Date? {
        Self.validDeadline(deadlineMs).map { Date(timeIntervalSince1970: $0 / 1000) }
    }
    static let timeDisplays: Set<String> = ["countdown", "elapsed", "remainingProgress", "elapsedProgress"]
    var nativeTimeInterval: ClosedRange<Date>? { timeRange?.interval }
    var countsDown: Bool { !["elapsed", "elapsedProgress"].contains(display ?? "countdown") }
    var showsTimeProgress: Bool {
        nativeTimeInterval != nil && ["remainingProgress", "elapsedProgress"].contains(display ?? "")
    }
    func presentation(at date: Date) -> Self {
        var result = self
        if automaticStatus != false, nativeTimeInterval != nil, let timeRange {
            result.subtitle = timeRange.label(at: date)
            result.footer = timeRange.label(at: date)
            // A formatted percent is a snapshot, not a dynamic timer value.
            result.unit = nil
        }
        return result
    }
    mutating func setTimeBoundary(_ field: String, milliseconds: Double?) {
        guard let milliseconds = Self.validDeadline(milliseconds) else { timeRange = nil; return }
        var range = timeRange ?? HTMLAppWidgetTimeRange(startMs: 0, endMs: 0)
        if field == "timeRange.startMs" { range.startMs = milliseconds }
        else { range.endMs = milliseconds }
        timeRange = range
    }
    var hasDisplayValue: Bool {
        nativeTimeInterval != nil || countdownDeadline != nil || !(value ?? "").isEmpty
    }

    static let placeholder = HTMLAppWidgetSnapshot(
        layout: "metric",
        eyebrow: "HTMLApp",
        title: "Generated Widget",
        subtitle: "Open HTMLApp to configure this widget.",
        value: "—",
        unit: nil,
        footer: nil,
        systemSymbol: "square.grid.2x2.fill",
        progress: nil,
        backgroundHex: "#15171B",
        backgroundSecondaryHex: "#242832",
        foregroundHex: "#FFFFFF",
        accentHex: "#65A9FF",
        imageBase64: nil,
        items: nil
    )
}

struct HTMLAppWidgetRefreshSpec: Codable, Hashable {
    var url: String
    var intervalMinutes: Int
    var bindings: [String: String]

    init(url: String, intervalMinutes: Int = 15, bindings: [String: String] = [:]) {
        self.url = url
        self.intervalMinutes = min(max(intervalMinutes, 15), 1440)
        self.bindings = bindings
    }
}

struct HTMLAppWidgetDefinition: Codable, Hashable, Identifiable {
    var appID: String
    var widgetID: String
    var name: String
    var primary: Bool
    var families: [String]
    var snapshot: HTMLAppWidgetSnapshot
    var refresh: HTMLAppWidgetRefreshSpec?
    var updatedAt: Date
    var lastRefreshAt: Date?
    var lastError: String?
    /// Optional explicit portable-data key mappings for fields shown in the widget.
    var dataBindings: [String: String]? = nil
    var action: HTMLAppWidgetAction? = nil
    var openBehavior: String? = nil

    var id: String { appID + "::" + widgetID }

    static func unavailable() -> HTMLAppWidgetDefinition {
        var definition = placeholder(id: "unavailable")
        definition.snapshot.title = "Widget unavailable"
        definition.snapshot.subtitle = "HTMLApp and Widgets need the same signed App Group."
        definition.snapshot.eyebrow = "SIGNING"
        definition.snapshot.value = "!"
        definition.snapshot.footer = "Check Settings"
        definition.snapshot.systemSymbol = "exclamationmark.triangle.fill"
        definition.snapshot.accentHex = "#FFB347"
        return definition
    }

    static func placeholder(id: String = "placeholder") -> HTMLAppWidgetDefinition {
        HTMLAppWidgetDefinition(
            appID: "placeholder",
            widgetID: id,
            name: "HTMLApp Widget",
            primary: true,
            families: ["systemSmall", "systemMedium", "systemLarge", "accessoryInline", "accessoryCircular", "accessoryRectangular"],
            snapshot: .placeholder,
            refresh: nil,
            updatedAt: Date(),
            lastRefreshAt: nil,
            lastError: nil
        )
    }
}

struct HTMLAppWidgetStoreError: LocalizedError {
    let code: String
    let message: String
    var errorDescription: String? { "\(code): \(message)" }
    static let unavailable = Self(code: "app_group_unavailable", message: "Shared container unavailable in this process. Both app and extension need the same App Group authorized by their signing profiles. Entitlement injection alone cannot authorize Feather installations.")
}

// All read/modify/write transactions coordinate on the same URL across processes.
// The existing array schema and filename remain compatible with installed versions.
final class HTMLAppWidgetRepository {
    let file: URL
    let legacy: () -> Data?
    init(directory: URL, legacy: @escaping () -> Data? = { nil }) {
        file = directory.appendingPathComponent("htmlapp-widgets-v2.json")
        self.legacy = legacy
    }

    private func coordinated<T>(write: Bool, _ body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        let accessor: (URL) -> Void = { url in result = Result { try body(url) } }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        if write {
            coordinator.coordinate(writingItemAt: file, options: [], error: &coordinationError, byAccessor: accessor)
        } else {
            coordinator.coordinate(readingItemAt: file, options: [], error: &coordinationError, byAccessor: accessor)
        }
        if let error = coordinationError { throw Self.failure("store_coordination_failed", error) }
        guard let result else { throw HTMLAppWidgetStoreError(code: "store_coordination_failed", message: "Shared file access did not run.") }
        return try result.get()
    }

    static func failure(_ code: String, _ error: Error) -> HTMLAppWidgetStoreError {
        // Never emit localized filesystem errors: they can contain private paths.
        let e = error as NSError
        return .init(code: code, message: "Shared widget storage failed (\(e.domain), \(e.code)). Unlock the device and check both signing profiles and App Group authorization.")
    }

    private func read(_ url: URL) throws -> [HTMLAppWidgetDefinition] {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch {
            let e = error as NSError
            guard e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoSuchFileError else {
                throw Self.failure("store_read_failed", error)
            }
            guard let old = legacy() else { return [] }
            data = old
        }
        do { return Self.normalized(try JSONDecoder().decode([HTMLAppWidgetDefinition].self, from: data)) }
        catch { throw HTMLAppWidgetStoreError(code: "store_decode_failed", message: "Widget data could not be decoded. Existing data was preserved; restore a compatible backup or republish after diagnosis.") }
    }

    static func normalized(_ values: [HTMLAppWidgetDefinition]) -> [HTMLAppWidgetDefinition] {
        let sorted = values.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
        var seen = Set<String>()
        var unique = sorted.filter { seen.insert($0.id).inserted }
        let primary = unique.first(where: { $0.primary })?.id ?? unique.first?.id
        for i in unique.indices { unique[i].primary = unique[i].id == primary }
        return unique
    }

    func all() throws -> [HTMLAppWidgetDefinition] { try coordinated(write: false, read) }

    @discardableResult
    func mutate(_ change: (inout [HTMLAppWidgetDefinition]) throws -> Void) throws -> [HTMLAppWidgetDefinition] {
        try coordinated(write: true) { url in
            var values = try read(url)
            try change(&values)
            values = Self.normalized(values)
            do {
                let data = try JSONEncoder().encode(values)
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                let verified = try JSONDecoder().decode([HTMLAppWidgetDefinition].self, from: Data(contentsOf: url))
                guard verified == values else { throw HTMLAppWidgetStoreError(code: "store_verify_failed", message: "Saved snapshot did not match read-back.") }
            } catch let error as HTMLAppWidgetStoreError { throw error }
            catch { throw Self.failure("store_write_failed", error) }
            return values
        }
    }

    func save(_ definition: HTMLAppWidgetDefinition) throws -> HTMLAppWidgetDefinition {
        let values = try mutate { values in
            values.removeAll { $0.id == definition.id }
            var fresh = definition
            fresh.updatedAt = Date()
            if fresh.primary { for i in values.indices { values[i].primary = false } }
            values.append(fresh)
        }
        return values.first { $0.id == definition.id }!
    }

    // A network request started before a publication must never overwrite that publication.
    func refresh(_ refreshed: HTMLAppWidgetDefinition, original: HTMLAppWidgetDefinition) throws {
        try mutate { values in
            guard let i = values.firstIndex(where: { $0.id == original.id }), values[i] == original else { return }
            values[i].snapshot = refreshed.snapshot
            values[i].lastRefreshAt = refreshed.lastRefreshAt
            values[i].lastError = refreshed.lastError
            values[i].updatedAt = refreshed.updatedAt
        }
    }
}

enum HTMLAppWidgetStore {
    static func repository() throws -> HTMLAppWidgetRepository {
        _ = HTMLAppProviderStorage.repairPreviouslyApprovedGroup()
        guard let directory = HTMLAppSharedContainer.directory else { throw HTMLAppWidgetStoreError.unavailable }
        return HTMLAppWidgetRepository(directory: directory) {
            HTMLAppSharedContainer.appGroupID == HTMLAppSharedContainer.originalGroupID ? UserDefaults(suiteName: HTMLAppSharedContainer.originalGroupID)?.data(forKey: "htmlapp.shared.widgets.v1") : nil
        }
    }
    static func readAll() throws -> [HTMLAppWidgetDefinition] { try repository().all() }
    static func all() -> [HTMLAppWidgetDefinition] { (try? readAll()) ?? [] }
    static func definitions(appID: String) -> [HTMLAppWidgetDefinition] { all().filter { $0.appID == appID } }
    static func updateFromPortableData(appID: String, key: String, value: String?) {
        guard definitions(appID: appID).contains(where: { $0.dataBindings?.values.contains(key) == true }) else { return }
        report {
            _ = try repository().mutate { widgets in
                for index in widgets.indices where widgets[index].appID == appID {
                    guard let bindings = widgets[index].dataBindings, !bindings.isEmpty else { continue }
                    // The generated HTMLApp opts into these specific fields/keys.
                    // Other apps' keys must never be read or published.
                    let parsed: String
                    if let value, let bytes = value.data(using: .utf8),
                       let decoded = try? JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed]) {
                        parsed = String(describing: decoded)
                    } else { parsed = value ?? "" }
                    let fieldNames = bindings.filter { $0.value == key }.map(\.key)
                    guard !fieldNames.isEmpty else { continue }
                    for field in fieldNames {
                        switch field {
                        case "title": widgets[index].snapshot.title = String(parsed.prefix(100))
                        case "subtitle": widgets[index].snapshot.subtitle = String(parsed.prefix(180))
                        case "timeRange.startMs", "timeRange.endMs": widgets[index].snapshot.setTimeBoundary(field, milliseconds: Double(parsed))
                        case "deadlineMs": widgets[index].snapshot.deadlineMs = HTMLAppWidgetSnapshot.validDeadline(Double(parsed))
                        case "value": widgets[index].snapshot.value = String(parsed.prefix(50))
                        case "footer": widgets[index].snapshot.footer = String(parsed.prefix(180))
                        case "eyebrow": widgets[index].snapshot.eyebrow = String(parsed.prefix(50))
                        case "unit": widgets[index].snapshot.unit = String(parsed.prefix(30))
                        case "progress": widgets[index].snapshot.progress = Double(parsed).map { max(0, min(1, $0)) }
                        default: break
                        }
                    }
                    widgets[index].updatedAt = Date()
                }
            }
        }
    }

    static func definition(compositeID: String) -> HTMLAppWidgetDefinition? { all().first { $0.id == compositeID } }
    @discardableResult
    static func activate(appID: String) -> Bool {
        do {
            guard let repository = try? repository(),
                  let candidate = try repository.all().first(where: { $0.appID == appID }) else { return false }
            try setPrimaryVerified(compositeID: candidate.id)
            return true
        } catch {
            return false
        }
    }
    static func preferredDefinition() -> HTMLAppWidgetDefinition? { all().first(where: { $0.primary }) }
    @discardableResult
    static func saveVerified(_ definition: HTMLAppWidgetDefinition) throws -> HTMLAppWidgetDefinition { try repository().save(definition) }
    static func save(_ definition: HTMLAppWidgetDefinition) { report { _ = try saveVerified(definition) } }
    static func setPrimaryVerified(compositeID: String) throws {
        try repository().mutate { values in
            guard values.contains(where: { $0.id == compositeID }) else { throw HTMLAppWidgetStoreError(code: "widget_not_found", message: "Republish this widget before selecting it.") }
            for i in values.indices { values[i].primary = values[i].id == compositeID }
        }
    }
    static func setPrimary(compositeID: String) { report { try setPrimaryVerified(compositeID: compositeID) } }
    static func replace(appID: String, with definitions: [HTMLAppWidgetDefinition]) {
        report {
            try repository().mutate { values in
                values.removeAll { $0.appID == appID }
                values.append(contentsOf: definitions.map { value in
                    var copy = value; copy.appID = appID; copy.updatedAt = Date(); return copy
                })
            }
        }
    }
    static func removeVerified(appID: String, widgetID: String? = nil) throws {
        try repository().mutate { values in values.removeAll { $0.appID == appID && (widgetID == nil || $0.widgetID == widgetID) } }
    }
    static func remove(appID: String, widgetID: String? = nil) { report { try removeVerified(appID: appID, widgetID: widgetID) } }
    static func report(_ work: () throws -> Void) {
        do { try work() } catch { NSLog("HTMLApp widget operation failed: %@", error.localizedDescription) }
    }
}

struct HTMLAppWidgetProbe: Codable {
    let nonce: String
    let createdAt: Date
}
struct HTMLAppWidgetReceipt: Codable {
    let nonce: String
    let process: String
    let phase: String
    let family: String
    let definitionDigest: String?
    let status: String
    let date: Date
}

enum HTMLAppWidgetDiagnostics {
    private static func url(_ name: String) throws -> URL {
        guard let root = HTMLAppSharedContainer.directory else { throw HTMLAppWidgetStoreError.unavailable }
        return root.appendingPathComponent(name)
    }
    static func digest(_ definition: HTMLAppWidgetDefinition) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: (try? encoder.encode(definition)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }
    static func begin() throws -> String {
        let probe = HTMLAppWidgetProbe(nonce: UUID().uuidString, createdAt: Date())
        do {
            try JSONEncoder().encode(probe).write(to: url("widget-probe.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch let error as HTMLAppWidgetStoreError { throw error }
        catch { throw HTMLAppWidgetRepository.failure("probe_write_failed", error) }
        return probe.nonce
    }
    static func acknowledge(phase: String, family: String, definition: HTMLAppWidgetDefinition?, status: String) {
        // Only an extension process can acknowledge; app-side preview reads are not evidence.
        guard Bundle.main.bundleURL.pathExtension == "appex",
              let data = try? Data(contentsOf: url("widget-probe.json")),
              let probe = try? JSONDecoder().decode(HTMLAppWidgetProbe.self, from: data) else { return }
        let receipt = HTMLAppWidgetReceipt(nonce: probe.nonce, process: "widget-extension", phase: phase, family: family,
            definitionDigest: definition.map(digest), status: status, date: Date())
        try? JSONEncoder().encode(receipt).write(to: url("widget-receipt-\(phase).json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    static func summary() -> String {
        var lines = ["Main process container: \(HTMLAppSharedContainer.appGroupAvailable ? "available" : "unavailable")",
            "Selected group: \(HTMLAppSharedContainer.appGroupID)",
            "Declared groups in this binary: \(HTMLAppSigningGroups.declared.count). Declaration alone is not proof of sandbox access."]
        do { lines.append("Decoded definitions: \(try HTMLAppWidgetStore.readAll().count)") }
        catch { lines.append(error.localizedDescription) }
        guard let data = try? Data(contentsOf: url("widget-probe.json")),
              let probe = try? JSONDecoder().decode(HTMLAppWidgetProbe.self, from: data) else { return lines.joined(separator: "\n") }
        lines.append("Probe: \(probe.nonce)")
        if let data = try? Data(contentsOf: url("widget-receipt-timeline.json")),
           let receipt = try? JSONDecoder().decode(HTMLAppWidgetReceipt.self, from: data), receipt.nonce == probe.nonce {
            lines.append("Extension acknowledged: \(receipt.status), \(receipt.family), \(receipt.date.formatted())")
            let matches = HTMLAppWidgetStore.all().contains { digest($0) == receipt.definitionDigest }
            lines.append("Timeline decoded current published snapshot: \(matches ? "yes" : "no")")
        } else { lines.append("Extension acknowledgement pending. This does not prove a signing failure; add a widget and request reload.") }
        return lines.joined(separator: "\n")
    }
}

// Both providers use this resolver. Failures are real timeline entries, never a generic gallery placeholder.
enum HTMLAppWidgetResolver {
    static let primaryID = "htmlapp-primary"
    static func resolve(values: [HTMLAppWidgetDefinition], selectedID: String?, family: String) throws -> HTMLAppWidgetDefinition {
        let values = HTMLAppWidgetRepository.normalized(values)
        let definition: HTMLAppWidgetDefinition?
        if let id = selectedID, id != primaryID {
            definition = values.first { $0.id == id }
        } else {
            let primary = values.first { $0.primary }
            definition = primary.flatMap { preferred in
                preferred.families.contains(family) ? preferred
                    : values.first { $0.appID == preferred.appID && $0.families.contains(family) } ?? preferred
            }
        }
        guard let definition else { throw HTMLAppWidgetStoreError(code: "widget_not_found", message: "Publish a widget in HTMLApp, then select it in Widgets & Background or Edit Widget.") }
        guard definition.families.contains(family) else { throw HTMLAppWidgetStoreError(code: "widget_family_mismatch", message: "Republish this widget for this size or add one of its published sizes.") }
        return definition
    }
    static func load(selectedID: String?, family: String, phase: String) -> HTMLAppWidgetDefinition {
        do {
            let definition = try resolve(values: HTMLAppWidgetStore.readAll(), selectedID: selectedID, family: family)
            HTMLAppWidgetDiagnostics.acknowledge(phase: phase, family: family, definition: definition, status: "decoded")
            return definition
        } catch {
            let error = (error as? HTMLAppWidgetStoreError) ?? HTMLAppWidgetRepository.failure("store_read_failed", error)
            HTMLAppWidgetDiagnostics.acknowledge(phase: phase, family: family, definition: nil, status: error.code)
            var definition = HTMLAppWidgetDefinition.unavailable()
            definition.snapshot.title = "Widget needs attention"
            definition.snapshot.eyebrow = error.code
            definition.snapshot.subtitle = error.message
            definition.snapshot.footer = "Open Widgets & Background"
            return definition
        }
    }
}

struct HTMLAppBackgroundFetchJob: Codable, Hashable, Identifiable {
    var appID: String
    var jobID: String
    var url: String
    var intervalMinutes: Int
    var storageKey: String
    var jsonPath: String?
    var widgetID: String?
    var enabled: Bool
    var updatedAt: Date
    var lastRunAt: Date?
    var lastError: String?

    var id: String { appID + "::" + jobID }
}

enum HTMLAppBackgroundJobStore {
    private static let key = "htmlapp.shared.backgroundJobs.v1"

    static func all() -> [HTMLAppBackgroundFetchJob] {
        guard HTMLAppSharedContainer.appGroupAvailable else { return [] }
        guard let data = HTMLAppSharedContainer.defaults.data(forKey: key),
              let values = try? JSONDecoder().decode([HTMLAppBackgroundFetchJob].self, from: data) else {
            return []
        }
        return values
    }

    static func jobs(appID: String) -> [HTMLAppBackgroundFetchJob] {
        all().filter { $0.appID == appID }
    }

    static func save(_ job: HTMLAppBackgroundFetchJob) {
        var values = all()
        values.removeAll { $0.id == job.id }
        var fresh = job
        fresh.intervalMinutes = min(max(fresh.intervalMinutes, 15), 1440)
        fresh.updatedAt = Date()
        values.append(fresh)
        persist(values)
    }

    static func replace(appID: String, with jobs: [HTMLAppBackgroundFetchJob]) {
        var values = all().filter { $0.appID != appID }
        values.append(contentsOf: jobs.map { value in
            var copy = value
            copy.appID = appID
            copy.updatedAt = Date()
            return copy
        })
        persist(values)
    }

    static func remove(appID: String, jobID: String? = nil) {
        var values = all()
        if let jobID {
            values.removeAll { $0.appID == appID && $0.jobID == jobID }
        } else {
            values.removeAll { $0.appID == appID }
        }
        persist(values)
    }

    static func updateRuntimeState(id: String, lastRunAt: Date?, lastError: String?) {
        var values = all()
        guard let index = values.firstIndex(where: { $0.id == id }) else { return }
        values[index].lastRunAt = lastRunAt
        values[index].lastError = lastError
        persist(values)
    }

    private static func persist(_ values: [HTMLAppBackgroundFetchJob]) {
        guard HTMLAppSharedContainer.appGroupAvailable else { return }
        guard let data = try? JSONEncoder().encode(values) else { return }
        HTMLAppSharedContainer.defaults.set(data, forKey: key)
    }
}

enum HTMLAppJSONPath {
    static func value(at path: String, in root: Any) -> Any? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return root }

        var current: Any? = root
        for component in trimmed.split(separator: ".").map(String.init) {
            guard let currentValue = current else { return nil }
            if let dictionary = currentValue as? [String: Any] {
                current = dictionary[component]
            } else if let array = currentValue as? [Any],
                      let index = Int(component),
                      array.indices.contains(index) {
                current = array[index]
            } else {
                return nil
            }
        }
        return current
    }

    static func displayString(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let string = value as? String { return string }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
           let string = String(data: data, encoding: .utf8) {
            return string
        }
        return String(describing: value)
    }

    static func jsonString(_ value: Any) -> String? {
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) {
            return String(data: data, encoding: .utf8)
        }
        return displayString(value)
    }

    static func applyBindings(_ bindings: [String: String], json: Any, to original: HTMLAppWidgetSnapshot) -> HTMLAppWidgetSnapshot {
        var snapshot = original
        for (target, sourcePath) in bindings {
            let value = value(at: sourcePath, in: json)
            switch target {
            case "eyebrow": snapshot.eyebrow = displayString(value)
            case "title": snapshot.title = displayString(value)
            case "subtitle": snapshot.subtitle = displayString(value)
            case "timeRange.startMs", "timeRange.endMs":
                let number = (value as? NSNumber)?.doubleValue ?? displayString(value).flatMap(Double.init)
                snapshot.setTimeBoundary(target, milliseconds: number)
            case "deadlineMs":
                let number = (value as? NSNumber)?.doubleValue ?? displayString(value).flatMap(Double.init)
                snapshot.deadlineMs = HTMLAppWidgetSnapshot.validDeadline(number)
            case "value": snapshot.value = displayString(value)
            case "unit": snapshot.unit = displayString(value)
            case "footer": snapshot.footer = displayString(value)
            case "progress":
                if let number = value as? NSNumber {
                    snapshot.progress = min(max(number.doubleValue, 0), 1)
                } else if let string = displayString(value), let number = Double(string) {
                    snapshot.progress = min(max(number, 0), 1)
                }
            default:
                applyItemBinding(target: target, value: value, snapshot: &snapshot)
            }
        }
        return snapshot
    }

    private static func applyItemBinding(target: String, value: Any?, snapshot: inout HTMLAppWidgetSnapshot) {
        let parts = target.split(separator: ".").map(String.init)
        guard parts.count == 3, parts[0] == "items", let index = Int(parts[1]), index >= 0, index < 8 else { return }

        var items = snapshot.items ?? []
        while items.count <= index {
            items.append(HTMLAppWidgetItem(label: "", value: ""))
        }

        switch parts[2] {
        case "label": items[index].label = displayString(value) ?? ""
        case "value": items[index].value = displayString(value) ?? ""
        case "detail": items[index].detail = displayString(value)
        case "progress":
            if let number = value as? NSNumber {
                items[index].progress = min(max(number.doubleValue, 0), 1)
            } else if let string = displayString(value), let number = Double(string) {
                items[index].progress = min(max(number, 0), 1)
            }
        default: break
        }
        snapshot.items = items
    }
}

enum HTMLAppWidgetNetwork {
    static func refreshed(_ definition: HTMLAppWidgetDefinition) async -> HTMLAppWidgetDefinition {
        guard let refresh = definition.refresh,
              let url = URL(string: refresh.url),
              url.scheme?.lowercased() == "https" else {
            return definition
        }

        var result = definition
        do {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 18
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let (data, response) = try await URLSession.shared.data(for: request)
            guard data.count <= 2_000_000,
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }

            let json = try JSONSerialization.jsonObject(with: data)
            result.snapshot = HTMLAppJSONPath.applyBindings(refresh.bindings, json: json, to: result.snapshot)
            result.lastRefreshAt = Date()
            result.lastError = nil
            result.updatedAt = Date()
            return result
        } catch {
            result.lastError = error.localizedDescription
            result.updatedAt = Date()
            return result
        }
    }
}





/// Named images an HTMLApp publishes for its widgets and Live Activities.
/// Images live in the shared App Group, so a Live Activity can show a real
/// logo or photo without spending its 4 KB ActivityKit payload budget.
enum HTMLAppWidgetImageStore {
    static let maximumImages = 16
    static let maximumEncodedBytes = 1_500_000
    static let maximumPixelSide: CGFloat = 640

    static func isValidName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9_-]{1,40}$"#, options: .regularExpression) != nil
    }

    private static func safeAppID(_ appID: String) -> String {
        String(appID.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }.prefix(80))
    }

    static func directory(appID: String) -> URL? {
        let id = safeAppID(appID)
        guard !id.isEmpty else { return nil }
        return HTMLAppSharedContainer.directory?
            .appendingPathComponent("WidgetImages", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    static func url(appID: String, name: String) -> URL? {
        guard isValidName(name) else { return nil }
        return directory(appID: appID)?.appendingPathComponent(name + ".png")
    }

    #if canImport(UIKit)
    /// Saves `{name: base64 or data URL}`. A null/empty value removes that
    /// image. Returns the names that are now stored.
    @discardableResult
    static func save(appID: String, images raw: Any?) throws -> [String] {
        guard let images = raw as? [String: Any], !images.isEmpty else { return names(appID: appID) }
        guard images.count <= maximumImages, let folder = directory(appID: appID) else {
            throw NSError(domain: "HTMLAppWidgetImages", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Publish at most \(maximumImages) widget images per call."])
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, value) in images {
            guard isValidName(name), let target = url(appID: appID, name: name) else {
                throw NSError(domain: "HTMLAppWidgetImages", code: 2, userInfo: [NSLocalizedDescriptionKey:
                    "Widget image names use 1–40 letters, digits, - or _."])
            }
            let encoded = (value as? String) ?? ""
            if encoded.isEmpty {
                try? FileManager.default.removeItem(at: target)
                continue
            }
            guard encoded.utf8.count <= maximumEncodedBytes else {
                throw NSError(domain: "HTMLAppWidgetImages", code: 3, userInfo: [NSLocalizedDescriptionKey:
                    "Widget image \(name) is too large; keep each under about 1 MB."])
            }
            let body = encoded.components(separatedBy: ",").last ?? encoded
            guard let data = Data(base64Encoded: body, options: .ignoreUnknownCharacters),
                  let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else {
                throw NSError(domain: "HTMLAppWidgetImages", code: 4, userInfo: [NSLocalizedDescriptionKey:
                    "Widget image \(name) is not a valid PNG or JPEG."])
            }
            let scale = min(1, maximumPixelSide / max(image.size.width * image.scale, image.size.height * image.scale))
            let size = CGSize(width: max(1, (image.size.width * image.scale * scale).rounded()),
                              height: max(1, (image.size.height * image.scale * scale).rounded()))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let png = UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            try png.write(to: target, options: .atomic)
        }
        return names(appID: appID)
    }

    static func image(appID: String, name: String) -> UIImage? {
        guard let url = url(appID: appID, name: name),
              let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }
    #endif

    static func names(appID: String) -> [String] {
        guard let folder = directory(appID: appID),
              let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return files.filter { $0.hasSuffix(".png") }.map { String($0.dropLast(4)) }.sorted()
    }

    static func removeAll(appID: String) {
        guard let folder = directory(appID: appID) else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}
