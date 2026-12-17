import SwiftUI
import UIKit

/// Curated release notes travel with the app, without network access.
/// Add a new entry when shipping another release line; never infer changes
/// from a build number or claim an unavailable remote changelog.
enum HTMLAppReleaseNotes {
    struct Entry: Identifiable {
        let id: String
        let title: String
        let description: String
        let symbol: String
        let tint: Color
    }

    // Compile-time release identity. This is not computed from a possibly
    // stale IPA Info.plist or the GitHub runner's commit count.
    static let compiledVersion = "1.10.0"
    static let compiledBuild = "145"

    static var installedVersion: String { compiledVersion }
    static var installedBuild: String { compiledBuild }
    static var packagedVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Missing"
    }
    static var packagedBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Missing"
    }
    static var packagingMatchesCode: Bool {
        packagedVersion == compiledVersion && packagedBuild == compiledBuild
    }

    static func entries(for version: String) -> [Entry] {
        guard version == compiledVersion else { return [] }
        return [
            Entry(id: "ios15-liquid-glass", title: "Runs on iOS 15 and up",
                  description: "HTMLApp now works on iOS 15 through iOS 27, with Liquid Glass controls on iOS 26 and later.",
                  symbol: "iphone.gen3", tint: .blue),
            Entry(id: "forge-skip-steps", title: "Skip slow steps",
                  description: "While Forge builds, tap Skip on web research, API checks, the UI redesign, icon, artwork or app checks to keep going on a slow connection.",
                  symbol: "forward.fill", tint: .orange),
            Entry(id: "forge-picks-style", title: "Forge picks the look",
                  description: "Forge now designs a strong visual style on its own, so you go straight from your idea to your app.",
                  symbol: "wand.and.stars", tint: .purple),
            Entry(id: "voice-edits-autosave", title: "Voice edits save themselves",
                  description: "Edits you speak to a running app save automatically, with Undo. Edit with AI still lets you preview before saving.",
                  symbol: "mic.fill", tint: .pink),
            Entry(id: "nearby-updates", title: "Nearby Transfer can update apps",
                  description: "Sending an app to someone who already has it offers to update their copy and keep their data. Transfers now show live progress.",
                  symbol: "dot.radiowaves.left.and.right", tint: .cyan),
            Entry(id: "rich-live-activities", title: "Richer widgets and Live Activities",
                  description: "Forge can design order-tracker style Live Activities and widgets with logos, steppers, delivery tracks, badges and alerts.",
                  symbol: "rectangle.3.group.fill", tint: .green),
            Entry(id: "forge-dynamic-island", title: "New Forge Dynamic Island",
                  description: "See Forge's current stage, a step tracker, elapsed time and progress in the Dynamic Island and on the Lock Screen.",
                  symbol: "sparkles", tint: .indigo),
            Entry(id: "library-polish", title: "Smoother Library",
                  description: "The grid adapts to any screen and rotation without cutting off apps, and new, received or updated apps jump to the top of Recently Used.",
                  symbol: "square.grid.2x2.fill", tint: .blue),
            Entry(id: "settings-onboarding", title: "New Settings and tutorial",
                  description: "Settings are grouped by what you do, and the tutorial now teaches everything HTMLApp can do.",
                  symbol: "gearshape.fill", tint: .gray),
            Entry(id: "raw-export-icon", title: "Smaller code exports",
                  description: "Export Raw Code can leave out the embedded icon to make the file smaller.",
                  symbol: "doc.text", tint: .teal)
        ]
    }
}

struct HTMLAppWhatsNewView: View {
    let previousVersion: String?
    let onDone: () -> Void
    @State private var expandedHistoryItem: HistoryItemID?
    private var version: String { HTMLAppReleaseNotes.installedVersion }
    private var updates: [HTMLAppReleaseNotes.Entry] { HTMLAppReleaseNotes.entries(for: version) }

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 42, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 86, height: 86)
                            .background(
                                LinearGradient(colors: [.indigo, .purple, .pink],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 25)
                            )
                            .padding(.bottom, 8)

                        Text("What’s new in \(version)")
                            .font(.largeTitle.bold())
                            .minimumScaleFactor(0.8)
                        Text("VERSION \(version) · BUILD \(HTMLAppReleaseNotes.installedBuild)")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.secondary)
                        if !HTMLAppReleaseNotes.packagingMatchesCode {
                            Label("This IPA's packaged version does not match the app code. Please update your build process.", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }

                    if updates.isEmpty {
                        whatsNewRow(title: "You're on version \(version)",
                                    detail: "Detailed release notes have not been published for this version.",
                                    symbol: "checkmark.seal.fill", tint: .blue)
                    } else {
                        Text("Highlights in this version")
                            .font(.headline)
                        ForEach(updates) { item in
                            whatsNewRow(title: item.title, detail: item.description,
                                        symbol: item.symbol, tint: item.tint)
                        }
                    }
                    releaseHistory
                    Text("You can find this page again in Settings → What's New.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(24)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .safeAreaInset(edge: .bottom) {
                Button(action: onDone) {
                    Text("Continue to HTMLApp")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(.regularMaterial)
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private struct HistoryItemID: Equatable {
        let version: String
        let index: Int
    }

    private struct Release: Decodable, Identifiable {
        struct Change: Decodable {
            let title: String
            let description: String
            let symbol: String?
            let tint: String?
        }

        let changes: [Change]?
        let version: String
        let summary: String
        var id: String { version }
    }

    private static let history: [Release] = {
        guard let url = Bundle.main.url(forResource: "HTMLApp-Changelog", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Release].self, from: data)) ?? []
    }()

    @ViewBuilder private var releaseHistory: some View {
        let oldVersion = previousVersion.flatMap {
            $0.isEmpty || $0.compare(version, options: .numeric) != .orderedAscending ? nil : $0
        }
        let releases = Self.history.filter { release in
            release.version.compare(version, options: .numeric) != .orderedDescending &&
                (oldVersion.map { release.version.compare($0, options: .numeric) == .orderedDescending } ?? true)
        }
        if !releases.isEmpty {
            DisclosureGroup(oldVersion.map { "What happened since \($0)" } ?? "Release history") {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(releases) { release in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(release.version)
                                .font(.subheadline.bold().monospacedDigit())
                                .accessibilityAddTraits(.isHeader)
                            if let changes = release.changes, !changes.isEmpty {
                                ForEach(changes.indices, id: \.self) { index in
                                    historyRow(changes[index], id: HistoryItemID(version: release.version, index: index))
                                }
                            } else {
                                Text(release.summary).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 16)
            }
        }
    }

    private func historyRow(_ change: Release.Change, id: HistoryItemID) -> some View {
        let isExpanded = expandedHistoryItem == id
        let tint: Color = switch change.tint {
        case "red": .red
        case "orange": .orange
        case "yellow": .yellow
        case "green": .green
        case "mint": .mint
        case "teal": .teal
        case "cyan": .cyan
        case "indigo": .indigo
        case "purple": .purple
        case "pink": .pink
        case "gray": .gray
        default: .blue
        }
        let symbol = change.symbol.flatMap { UIImage(systemName: $0) == nil ? nil : $0 } ?? "sparkles"
        return Button {
            expandedHistoryItem = isExpanded ? nil : id
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 32, height: 32)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(change.title).font(.footnote.weight(.semibold))
                    if isExpanded {
                        Text(change.description).font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 7)
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.top, 10)
                    .accessibilityHidden(true)
            }
            .padding(8)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }

    private func whatsNewRow(title: String, detail: String,
                             symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 15) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 50, height: 50)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 15))
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(15)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }
}

