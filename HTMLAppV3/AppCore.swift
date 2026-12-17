import SwiftUI
import CryptoKit
import UIKit
import WidgetKit

@main
struct HTMLAppMain: App {
    @UIApplicationDelegateAdaptor(HTMLAppBackgroundURLSessionDelegate.self) private var backgroundURLDelegate
    @StateObject private var store = AppStore()
    @StateObject private var nearbyTransfer = NearbyAppTransfer()
    @AppStorage("onboardingComplete") private var onboardingComplete = false
    @AppStorage("htmlapp.lastOpenedVersion") private var lastOpenedVersion = ""
    @AppStorage("htmlapp.previousOpenedVersion") private var previousOpenedVersion = ""
    @AppStorage("htmlapp.lastSeenBuild") private var lastSeenBuild = ""
    @State private var presentingWhatsNew = false
    @State private var detectedPreviousVersion: String?
    @State private var checkedVersionThisLaunch = false
    @State private var deferredExternalURL: URL?
    @Environment(\.scenePhase) private var scenePhase

    init() {
        HTMLNotificationCenterDelegate.shared.activate()
        HTMLAppBackgroundCoordinator.shared.register()
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            HTMLAppForgeContinuedProcessing.register()
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if store.lockScreenVoiceCreatePresented {
                    LockScreenVoiceCreateView {
                        store.lockScreenVoiceCreatePresented = false
                    }
                    .environmentObject(store)
                } else if store.runningApp != nil {
                    HTMLAppRunningCover(store: store)
                } else if !store.libraryLoaded {
                    // Never mount an empty Library while its disk snapshot is
                    // loading. A URL route can still replace this launch view.
                    ProgressView("Opening Library…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .systemGroupedBackground))
                        .task {
                            do { try await Task.sleep(nanoseconds: 180_000_000) }
                            catch { return }
                            guard store.runningApp == nil, !store.lockScreenVoiceCreatePresented else { return }
                            // Also runs when returning from a direct launch,
                            // whose launch maintenance intentionally skipped it.
                            await store.prewarmLibrary()
                        }
                } else {
                    HTMLAppDisplayRoot()
                }
            }
                .modifier(NearbyLibraryReceiver(
                    transfer: nearbyTransfer,
                    enabled: onboardingComplete && !presentingWhatsNew && store.libraryLoaded &&
                        store.runningApp == nil && !store.lockScreenVoiceCreatePresented
                ))
                .environmentObject(store)
                .environmentObject(nearbyTransfer)
                .fullScreenCover(isPresented: Binding(
                    get: { !onboardingComplete },
                    set: { if !$0 { onboardingComplete = true } }
                )) {
                    OnboardingView(complete: $onboardingComplete)
                        .interactiveDismissDisabled(true)
                }
                .fullScreenCover(isPresented: $presentingWhatsNew, onDismiss: {
                    recordVersionSeen()
                    deliverSystemControlOpen()
                    store.setExternalHTMLImportReady(onboardingComplete)
                    if let url = deferredExternalURL {
                        deferredExternalURL = nil
                        store.openDeepLink(url)
                    }
                }) {
                    HTMLAppWhatsNewView(previousVersion: detectedPreviousVersion) {
                        presentingWhatsNew = false
                    }
                    .interactiveDismissDisabled(true)
                }
                .onAppear {
                    #if DEBUG
                    prepareUITestImportsIfRequested()
                    #endif
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 220_000_000)
                        guard store.runningApp == nil, !store.lockScreenVoiceCreatePresented else { return }
                        checkVersionOnLaunch()
                    }
                    store.setExternalHTMLImportReady(
                        onboardingComplete && !presentingWhatsNew
                    )
                    deliverSystemControlOpen()
                }
                .onChange(of: presentingWhatsNew) { showing in
                    // Opening the gate before fullScreenCover.onDismiss
                    // finishes may cause SwiftUI to discard the import sheet.
                    if showing { store.setExternalHTMLImportReady(false) }
                }
                .onReceive(NotificationCenter.default.publisher(for: HTMLAppSystemControlStore.openRequested)) { _ in
                    deliverSystemControlOpen()
                }
                .onReceive(NotificationCenter.default.publisher(for: Notification.Name("HTMLApp.FaceDownShakeExit"))) { _ in
                    // The runner is a SwiftUI full-screen cover, not a UIKit
                    // controller that can reliably be dismissed via responders.
                    if let current = store.runningApp {
                        NotificationCenter.default.post(
                            name: Notification.Name("HTMLAppCaptureRuntimeState"),
                            object: current.id)
                    }
                    store.runningApp = nil
                }
                .task {
                    // Let a cold URL/Lock Screen route win the first launch
                    // turn. Library/cloud/model maintenance is unnecessary
                    // while a requested app or voice capture is opening.
                    try? await Task.sleep(nanoseconds: 180_000_000)
                    guard store.runningApp == nil, !store.lockScreenVoiceCreatePresented else { return }
                    await store.prewarmLibrary()
                    guard store.runningApp == nil, !store.lockScreenVoiceCreatePresented else { return }
                    store.claimShareExtensionFiles()
                    _ = HTMLAppGPUCache.maintenance
                    await HTMLAppOfflineSpeech.shared.preloadIfSelected()
                    await store.syncICloud()
                    store.prepareAutomaticBackends()
                    await HTMLAppBackendProvisioning.flush()
                    await HTMLAppBackendDeletionQueue.flush()
                    if let diagnosis = HTMLAppProviderStorage.repairPreviouslyApprovedGroup() {
                        NSLog("HTMLApp widget signing status: %@", diagnosis)
                    }
                    if #available(iOS 16.2, *) {
                        HTMLAppSiriShortcuts.updateAppShortcutParameters()
                        await HTMLAppForgeActivityService.recoverStale()
                    }
                    HTMLAppBackgroundCoordinator.shared.schedule()
                    _ = await HTMLAppBackgroundCoordinator.shared.runDueJobs()
                    ForgeBackgroundUpload.shared.reconnectIfNeeded()
                }
                .onReceive(NotificationCenter.default.publisher(for: HTMLAppPortableDataStore.localDataChanged)) { _ in
                    if store.libraryLoaded, HTMLAppICloudPreferences.includeData { store.requestICloudSync() }
                }
                .onReceive(NotificationCenter.default.publisher(for: HTMLAppNetworkStatus.notification)) { _ in
                    Task {
                        await HTMLAppBackendProvisioning.flush()
                        await HTMLAppBackendDeletionQueue.flush()
                    }
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active {
                        if store.libraryLoaded, HTMLAppProviderStorage.repairPreviouslyApprovedGroup() != nil {
                            HTMLAppWidgetReloadCoordinator.request()
                        }
                        deliverSystemControlOpen()
                        if store.runningApp == nil, !store.lockScreenVoiceCreatePresented {
                            Task { await HTMLAppOfflineSpeech.shared.preloadIfSelected() }
                        }
                        if store.libraryLoaded {
                            Task {
                                _ = await HTMLAppBackgroundCoordinator.shared.runDueJobs()
                                store.prepareAutomaticBackends()
                                await HTMLAppBackendProvisioning.flush()
                                await HTMLAppBackendDeletionQueue.flush()
                            }
                            store.requestICloudSync()
                            store.claimShareExtensionFiles()
                            store.presentNextExternalHTMLImport()
                        }
                    }
                }
                .onChange(of: onboardingComplete) { finished in
                    guard finished else {
                        store.setExternalHTMLImportReady(false)
                        return
                    }
                    checkedVersionThisLaunch = false
                    checkVersionOnLaunch()
                    store.setExternalHTMLImportReady(!presentingWhatsNew)
                    deliverSystemControlOpen()
                }
                // Root-owned external import sheet survives cold launches,
                // nested folders, onboarding and Library-specific modals.
                .sheet(item: $store.externalImportPayload) { payload in
                    ImportHTMLDestinationView(payload: payload)
                        .environmentObject(store)
                }
                .onChange(of: store.externalImportPayload) { payload in
                    if payload == nil { store.presentNextExternalHTMLImport() }
                }
                .sheet(item: $store.pendingWebClipGuideApp) { app in
                    HTMLAppHomeScreenGuide(
                        appName: app.name, appID: app.id, profileURL: store.pendingWebClipProfileURL,
                        openInSafari: { store.openWebClipProfileInSafari(for: app) },
                        exportProfile: { store.exportProfile(for: app) }
                    )
                }
                .alert("Library recovery needed", isPresented: $store.showLibraryRecoveryAlert) {
                    Button("Keep Library Protected", role: .cancel) {
                        store.showLibraryRecoveryAlert = false
                    }
                    if store.libraryCorruptCopyName != nil {
                        Button("Start Empty Library", role: .destructive) {
                            store.allowNewLibraryAfterRecoveryCopy()
                        }
                    }
                } message: {
                    Text("HTMLApp couldn't read your saved apps. It preserved the damaged file rather than deleting it. Starting empty will not restore those apps. Use Keep Library Protected until you've recovered your data.")
                }
                .onOpenURL { url in
                    if url.scheme?.lowercased() == "htmlapp",
                       url.host?.lowercased() == "import-inbox" {
                        store.claimShareExtensionFiles()
                        store.presentNextExternalHTMLImport()
                        return
                    }
                    if url.isFileURL, ["html", "htm", "xhtml", "htmk"].contains(url.pathExtension.lowercased()) {
                        // The Library may not yet exist during cold launch or
                        // may be covered by onboarding/release notes. Retain
                        // the request in AppStore instead of posting a
                        // notification that can be lost before it subscribes.
                        store.queueExternalHTMLFile(url)
                        if presentingWhatsNew { presentingWhatsNew = false }
                        return
                    }
                    // A cold Lock Screen launch can race the What's New cover.
                    // Route once that cover is fully dismissed on older iOS.
                    if presentingWhatsNew && url.scheme?.lowercased() == "htmlapp" &&
                        ["voice-create", "open"].contains(url.host?.lowercased() ?? "") {
                        recordVersionSeen()
                        presentingWhatsNew = false
                        store.openDeepLink(url)
                    } else if presentingWhatsNew && url.scheme?.lowercased() == "htmlapp" &&
                        url.host?.lowercased() == "import" {
                        deferredExternalURL = url
                        presentingWhatsNew = false
                    } else {
                        store.openDeepLink(url)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .htmlAppNotificationOpened)) { notification in
                    if let url = notification.object as? URL {
                        store.openDeepLink(url)
                    }
                }
                .onChange(of: store.runningApp?.id) { id in
                    if id == nil { store.ensureLibraryLoaded() }
                }
        }
    }

    private func deliverSystemControlOpen() {
        guard onboardingComplete, !presentingWhatsNew,
              let open = try? HTMLAppSystemControlStore.takeOpen() else { return }
        var parts = URLComponents()
        parts.scheme = "htmlapp"
        parts.host = "open"
        parts.queryItems = [URLQueryItem(name: "id", value: open.appID)]
        guard let url = parts.url else { return }
        HTMLAppWidgetLaunchStore.receive(control: open)
        store.openDeepLink(url)
    }

    #if DEBUG
    private func prepareUITestImportsIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-HTMLAppUITestExternalImport") ||
              args.contains("-HTMLAppUITestSharedInbox") else { return }
        // Avoid the release notes cover hiding the import route during the
        // actual UI regression test. This affects only test-launched Debug
        // builds and never production user defaults.
        lastOpenedVersion = HTMLAppReleaseNotes.installedVersion
        lastSeenBuild = installedBuildFingerprint
        let html = "<!doctype html><html><head><title>UI Import Fixture</title></head><body><h1>Import QA</h1></body></html>"
        if args.contains("-HTMLAppUITestExternalImport") {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("htmlapp-UI-test-external.html")
            try? html.data(using: .utf8)?.write(to: url, options: .atomic)
            store.queueExternalHTMLFile(url)
        }
        if args.contains("-HTMLAppUITestSharedInbox"),
           let group = FileManager.default.containerURL(
               forSecurityApplicationGroupIdentifier: "group.com.mekabrine.htmlapp"
           ) {
            let folder = group.appendingPathComponent("IncomingHTML", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder,
                                                      withIntermediateDirectories: true)
            try? html.data(using: .utf8)?.write(
                to: folder.appendingPathComponent("From-Share-UI-Test.html"),
                options: .atomic
            )
        }
    }
    #endif

    private var installedBuildFingerprint: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? HTMLAppReleaseNotes.installedVersion
        let build = info["CFBundleVersion"] as? String ?? "0"
        let notes = HTMLAppReleaseNotes.entries(for: version).map(\.id).joined(separator: ",")
        return "\(version)-\(build)-\(notes)"
    }

    private func checkVersionOnLaunch() {
        guard onboardingComplete, !checkedVersionThisLaunch else { return }
        checkedVersionThisLaunch = true
        let installed = HTMLAppReleaseNotes.installedVersion
        guard installed != "Unknown" else { return }
        let fingerprint = installedBuildFingerprint
        // A new build can contain new changes without a marketing version bump.
        // Present release notes on first install and on each distinct build.
        guard lastSeenBuild != fingerprint || lastOpenedVersion != installed else { return }
        detectedPreviousVersion = lastOpenedVersion.isEmpty || lastOpenedVersion == installed ? nil : lastOpenedVersion
        presentingWhatsNew = true
    }

    private func recordVersionSeen() {
        let installed = HTMLAppReleaseNotes.installedVersion
        guard installed != "Unknown" else { return }
        if !lastOpenedVersion.isEmpty && installed != lastOpenedVersion {
            previousOpenedVersion = lastOpenedVersion
        }
        lastOpenedVersion = installed
        lastSeenBuild = installedBuildFingerprint
    }
}

struct WebsiteUpdateBanner: View {
    @EnvironmentObject private var store: AppStore
    let app: SavedHTMLApp

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Website Update Ready")
                .font(.headline)
            Text("A newer downloaded copy of \(app.name) is ready.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack {
                Button("Next Launch") { store.keepPendingWebsiteUpdateForNextLaunch() }
                    .buttonStyle(.bordered)
                Button("Update Now") { store.applyPendingWebsiteUpdate(app, relaunch: true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(radius: 8)
        .padding(.horizontal, 16)
    }
}

/// Keep the presentation alive while swapping the app-specific WebView.
private struct HTMLAppRunningCover: View {
    @ObservedObject var store: AppStore

    var body: some View {
        if let app = store.runningApp {
            WebRunner(app: app)
                .id(app.id)
                .environmentObject(store)
                .interactiveDismissDisabled(true)
                .onChange(of: store.pendingSwitchApp?.id) { id in
                    if id != nil { HTMLAppFirstUseTips.show("switch") }
                }
                .alert("Switch HTML app?", isPresented: Binding(
                    get: { store.pendingSwitchApp != nil },
                    set: { if !$0 { store.pendingSwitchApp = nil } }
                )) {
                    Button("Switch App") { store.confirmPendingSwitch() }
                    Button("Keep Current App", role: .cancel) { store.pendingSwitchApp = nil }
                } message: {
                    Text("Switch to the other app? Your current app will close only after you choose Switch App.")
                }
                .overlay(alignment: .top) {
                    if store.pendingWebsiteUpdate?.id == app.id {
                        WebsiteUpdateBanner(app: app)
                            .environmentObject(store)
                            .padding(.top, 12)
                    }
                }
        }
    }
}

struct ForgeHandoff: Identifiable {
    enum Kind {
        /// `contextAppID`: the app the person was in; its code is shared automatically.
        case build(prompt: String, contextAppID: String?)
        case edit(app: SavedHTMLApp, change: String)
    }
    let id = UUID()
    let kind: Kind
}

struct SavedHTMLApp: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var summary: String
    var html: String
    var favicon: Data?
    var createdAt: Date
    var updatedAt: Date
    var lastOpenedAt: Date?
    var isFavorite: Bool?
    var folderName: String? // Legacy flat-folder field; migrated into folderID.
    var folderID: String?   // One primary placement. Additional placements are lightweight LibraryAppLink references.
    var websiteSourceURL: String?
    var websiteFingerprint: String?
    /// Cross-device identity. Copies received from another device keep the
    /// sender's lineage so a later transfer can update them instead of
    /// installing a duplicate. Nil for apps that originated here.
    var originID: String? = nil

    /// The stable identity shared with other devices.
    var lineageID: String { originID ?? id }
}

struct LibraryFolder: Identifiable, Codable, Hashable, Sendable {
    static let defaultTintHex = "#5B9DFF"

    var id: String
    var name: String
    var parentID: String?
    var tintHex: String
    var createdAt: Date
}

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var voiceCreateRequest = 0
    @Published private(set) var remoteHTMLImportRequest: URL?
    // Files/Open In and Share Sheet can arrive before the Library is visible.
    // Retain incoming URLs until the import UI consumes them.
    @Published private(set) var pendingExternalHTMLFiles: [URL] = []
    @Published var externalImportPayload: HTMLFileImportPayload?
    private var externalImportPresentationScheduled = false
    @Published private(set) var canPresentExternalHTMLImport = false
    @Published private(set) var apps: [SavedHTMLApp] = []
    @Published private(set) var folders: [LibraryFolder] = []
    @Published var runningApp: SavedHTMLApp?
    @Published private(set) var libraryLoaded = false
    @Published var lockScreenVoiceCreatePresented = false
    @Published var pendingSwitchApp: SavedHTMLApp?
    /// Set by Forge when a request turns out to be for a different screen
    /// (edit another app, or build a new one from a chat). The Library opens it.
    @Published var forgeHandoff: ForgeHandoff?
    private var switchRequest: UUID?
    @Published var pendingWebClipGuideApp: SavedHTMLApp?
    @Published var pendingWebClipProfileURL: URL?
    @Published var pendingWebsiteUpdate: SavedHTMLApp?
    @Published var errorMessage: String?
    @Published var notice: String?
    @Published private(set) var libraryLoadBlocked = false
    @Published var showLibraryRecoveryAlert = false
    @Published private(set) var libraryCorruptCopyName: String?

    private let libraryURL: URL
    private let launchCacheURL: URL
    private let folderRecordsDefaultsKey = "htmlapp.libraryFolderRecords.v2"
    private let legacyFolderDefaultsKey = "htmlapp.libraryFolders"
    private var pendingInsertionFolderID: String?
    private var deferredLaunchSave: Task<Void, Never>?
    private var pendingDirectOpenID: String?

    var orderedApps: [SavedHTMLApp] {
        apps.filter { $0.isFavorite == true } + apps.filter { $0.isFavorite != true }
    }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HTMLApp", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        libraryURL = base.appendingPathComponent("library.json")
        launchCacheURL = base.appendingPathComponent("LaunchCache", isDirectory: true)
    }

    func ensureLibraryLoaded() {
        guard !libraryLoaded else { return }
        load()
        finishLibraryLoad()
    }

    private var libraryPrewarm: Task<[SavedHTMLApp]?, Never>?

    /// Decode the normal launch snapshot away from the main actor. Direct URL
    /// launches use LaunchCache and do not need to wait for this operation.
    func prewarmLibrary() async {
        guard !libraryLoaded else { return }
        if libraryPrewarm == nil {
            let url = libraryURL
            libraryPrewarm = Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode([SavedHTMLApp].self, from: data)
            }
        }
        let snapshot = await libraryPrewarm?.value
        libraryPrewarm = nil
        guard !libraryLoaded else { return }
        if let snapshot {
            apps = snapshot
            finishLibraryLoad()
        } else {
            // Keep the existing backup/corrupt-library recovery path.
            ensureLibraryLoaded()
        }
    }

    private func finishLibraryLoad() {
        loadFoldersAndMigrate()
        libraryLoaded = true
        if let pendingDirectOpenID,
           let index = apps.firstIndex(where: { $0.id == pendingDirectOpenID }) {
            apps[index].lastOpenedAt = Date()
            self.pendingDirectOpenID = nil
            save()
        }
        if !libraryLoadBlocked {
            FolderAppLinkStore.shared.prune(
                validAppIDs: Set(apps.map(\.id)),
                validFolderIDs: Set(folders.map(\.id))
            )
            refreshLaunchCache()
        }
    }

    /// Pull remote changes without deleting local apps. iCloud absence never
    /// clears or blocks the local Library.
    func syncICloud() async {
        guard HTMLAppICloudPreferences.enabled, !libraryLoadBlocked else { return }
        let snapshot = apps
        let portable: [String: [String: String]] = HTMLAppICloudPreferences.includeData
            ? Dictionary(uniqueKeysWithValues: apps.compactMap { app in
                guard let values = try? HTMLAppPortableDataStore.allChecked(appID: app.id) else { return nil }
                return (app.id, values)
            })
            : [:]
        let incoming = await HTMLAppICloudSync.shared.exchange(localApps: snapshot, localFolders: folders, localData: portable, localDeleted: HTMLAppICloudPreferences.deleted)
        guard HTMLAppICloudPreferences.enabled, !libraryLoadBlocked else { return }
        let beforeIncoming = apps
        var acceptedSource: [String: String] = [:]
        var changed = false
        var foldersChanged = false
        for cloud in incoming.folders where !folders.contains(where: { $0.id == cloud.id }) {
            folders.append(cloud)
            foldersChanged = true
        }
        if foldersChanged { persistFolders() }
        var deleted = HTMLAppICloudPreferences.deleted
        for (id, time) in incoming.deleted {
            deleted[id] = max(deleted[id] ?? 0, time)
        }
        HTMLAppICloudPreferences.deleted = deleted
        let oldCount = apps.count
        apps.removeAll { item in (deleted[item.id] ?? 0) > item.updatedAt.timeIntervalSince1970 }
        if apps.count != oldCount { changed = true }
        for cloud in incoming.apps {
            guard (deleted[cloud.id] ?? 0) <= cloud.updatedAt.timeIntervalSince1970 else { continue }
            if let index = apps.firstIndex(where: { $0.id == cloud.id }) {
                guard let captured = snapshot.first(where: { $0.id == cloud.id }),
                      HTMLAppICloudPreferences.appFingerprint(apps[index]) == HTMLAppICloudPreferences.appFingerprint(captured) else {
                    notice = "iCloud found a new local edit during sync. Both versions were kept."
                    continue
                }
                apps[index] = cloud
                acceptedSource[cloud.id] = HTMLAppICloudPreferences.appFingerprint(cloud)
                changed = true
            } else {
                var imported = cloud
                if let folderID = imported.folderID, !folders.contains(where: { $0.id == folderID }) {
                    imported.folderID = nil
                }
                apps.append(imported)
                acceptedSource[cloud.id] = HTMLAppICloudPreferences.appFingerprint(imported)
                changed = true
            }
        }
        if changed {
            guard save() else { apps = beforeIncoming; return }
            for (id, fingerprint) in acceptedSource {
                HTMLAppICloudPreferences.markSynced(kind: "source", id: id, fingerprint: fingerprint)
            }
        }
        for (id, values) in incoming.data where HTMLAppICloudPreferences.includeData {
            // No cross-app access: only the matching saved app owns its store.
            guard apps.contains(where: { $0.id == id }) else { continue }
            let expected: [String: String]
            if let captured = portable[id] { expected = captured }
            else if !snapshot.contains(where: { $0.id == id }) { expected = [:] }
            else { continue }
            do {
                try HTMLAppPortableDataStore.replaceChecked(appID: id, values: values, expected: expected)
                if let fingerprint = HTMLAppICloudPreferences.fingerprint(values) {
                    HTMLAppICloudPreferences.markSynced(kind: "data", id: id, fingerprint: fingerprint)
                }
            } catch { errorMessage = "Could not safely apply iCloud data: " + error.localizedDescription }
        }
        if !incoming.conflicts.isEmpty {
            notice = "iCloud found conflicting changes. Local and cloud copies were kept; back up both devices before resolving them."
        }
    }

    func requestICloudSync() {
        guard HTMLAppICloudPreferences.enabled else { return }
        Task { await syncICloud() }
    }

    func prepareNewItemDestination(_ folderID: String?) {
        if let folderID, folders.contains(where: { $0.id == folderID }) {
            pendingInsertionFolderID = folderID
        } else {
            pendingInsertionFolderID = nil
        }
    }

    func add(html: String, summary: String, backendTemplate: String? = nil, runtimeID: String? = nil) async {
        let name = HTMLTools.title(in: html) ?? "Untitled App"
        let icon = await HTMLAppIconTools.savedIcon(html: html, name: name)
        _ = addLocalHTML(html: html, name: name, summary: summary, icon: icon,
                         backendTemplate: backendTemplate, runtimeID: runtimeID)
    }

    @discardableResult
    private func addLocalHTML(html: String, name: String, summary: String, icon: Data?,
                              backendTemplate: String? = nil, runtimeID: String? = nil) -> Bool {
        let now = Date()
        let destination = validPendingInsertionFolderID()
        let app = SavedHTMLApp(
            id: runtimeID ?? makeID(), name: name,
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            html: html, favicon: icon,
            createdAt: now, updatedAt: now, lastOpenedAt: now,
            isFavorite: false, folderName: nil, folderID: destination,
            websiteSourceURL: nil, websiteFingerprint: nil
        )
        apps.insert(app, at: 0)
        guard save() else { apps.removeAll { $0.id == app.id }; return false }
        pendingInsertionFolderID = nil
        HTMLAppRuntimeBackend.importPublicLink(app.html, localID: app.id)
        if let backendTemplate { HTMLAppBackendProvisioning.enqueue(app, template: backendTemplate) }
        Task(priority: .utility) { await SourceCache.shared.refresh(app: app, force: false) }
        return true
    }

    enum LocalHTMLImportOutcome: Equatable { case installed, updated, needsDestination }

    func importLocalHTML(_ payload: HTMLFileImportPayload, icon: Data? = nil,
                         installIfUnmatched: Bool = true) async throws -> LocalHTMLImportOutcome {
        let defaultName = (payload.fileName as NSString).deletingPathExtension
        let name = HTMLTools.title(in: payload.html) ?? defaultName
        let importedIcon: Data?
        if let icon { importedIcon = icon }
        else { importedIcon = await HTMLAppIconTools.savedIcon(html: payload.html, name: name) }

        let matches = apps.filter { app in
            guard app.websiteSourceURL == nil, app.name.caseInsensitiveCompare(name) == .orderedSame,
                  let importedIcon else { return false }
            return app.favicon == importedIcon || app.resolvedIconData == importedIcon
        }
        if matches.count > 1 {
            if !installIfUnmatched { return .needsDestination }
            throw ForgeAttachment.Failure.message("Several saved apps have the same name and icon. Open the file from Files and choose a destination if you need to update a specific copy.")
        }
        if let app = matches.first {
            guard updateLocalHTML(app, html: payload.html, name: app.name, summary: app.summary, icon: app.favicon ?? importedIcon) else {
                throw ForgeAttachment.Failure.message(errorMessage ?? "The app update could not be saved.")
            }
            return .updated
        }
        guard installIfUnmatched else { return .needsDestination }
        guard addLocalHTML(html: payload.html, name: name, summary: "Imported from " + payload.fileName, icon: importedIcon) else {
            throw ForgeAttachment.Failure.message(errorMessage ?? "The app could not be saved.")
        }
        return .installed
    }

    func addTransferredApp(
        _ incoming: SavedHTMLApp,
        portableData: [String: String]? = nil,
        widgets: [HTMLAppWidgetDefinition]? = nil,
        backgroundJobs: [HTMLAppBackgroundFetchJob]? = nil
    ) async {
        if let source = incoming.websiteSourceURL,
           !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           (try? await addWebsite(urlString: source)) != nil {
            if let imported = apps.first,
               let index = apps.firstIndex(where: { $0.id == imported.id }) {
                apps[index].summary = incoming.summary
                apps[index].isFavorite = incoming.isFavorite
                if let favicon = incoming.favicon { apps[index].favicon = favicon }
                save()
                if let portableData {
                    HTMLAppPortableDataStore.replace(appID: apps[index].id, values: portableData)
                }
                installTransferredIntegrations(
                    appID: apps[index].id,
                    widgets: widgets,
                    backgroundJobs: backgroundJobs
                )
            }
            notice = "Received \(incoming.name) and refreshed its saved website."
            return
        }

        let now = Date()
        let id = makeID()
        let destination = validPendingInsertionFolderID()
        let icon: Data?
        if let incomingIcon = incoming.favicon {
            icon = incomingIcon
        } else {
            icon = await HTMLAppIconTools.savedIcon(html: incoming.html, name: incoming.name)
        }
        let app = SavedHTMLApp(
            id: id,
            name: incoming.name,
            summary: incoming.summary,
            html: incoming.html,
            favicon: icon,
            createdAt: incoming.createdAt,
            updatedAt: max(incoming.updatedAt, now),
            lastOpenedAt: now,
            isFavorite: incoming.isFavorite,
            folderName: nil,
            folderID: destination,
            websiteSourceURL: nil,
            websiteFingerprint: nil,
            originID: incoming.lineageID
        )
        pendingInsertionFolderID = nil
        apps.insert(app, at: 0)
        HTMLAppRuntimeBackend.importPublicLink(app.html, localID: app.id)
        if let portableData {
            HTMLAppPortableDataStore.replace(appID: id, values: portableData)
        }
        installTransferredIntegrations(appID: id, widgets: widgets, backgroundJobs: backgroundJobs)
        save()
        Task(priority: .utility) { await SourceCache.shared.refresh(app: app, force: false) }
        notice = "Received \(app.name)."
    }

    func installTransferredIntegrations(
        appID: String,
        widgets: [HTMLAppWidgetDefinition]?,
        backgroundJobs: [HTMLAppBackgroundFetchJob]?
    ) {
        if let widgets {
            HTMLAppWidgetStore.replace(appID: appID, with: widgets)
        }
        if let backgroundJobs {
            HTMLAppBackgroundJobStore.replace(appID: appID, with: backgroundJobs)
        }
        if widgets != nil {
            WidgetCenter.shared.reloadAllTimelines()
        }
        if backgroundJobs != nil {
            HTMLAppBackgroundCoordinator.shared.schedule()
        }
    }

    func addWebsite(urlString: String) async throws {
        guard let url = WebsiteArchiveManager.shared.normalizedURL(urlString) else { throw WebsiteArchiveError.invalidURL }
        let id = makeID()
        let snapshot = try await WebsiteArchiveManager.shared.download(url: url, appID: id)
        try WebsiteArchiveManager.shared.installInitial(snapshot, appID: id)
        let name = HTMLTools.title(in: snapshot.html) ?? url.host ?? "Downloaded Website"
        let icon = await HTMLAppIconTools.savedIcon(html: snapshot.html, name: name)
        let now = Date()
        let destination = validPendingInsertionFolderID()
        let app = SavedHTMLApp(
            id: id,
            name: name,
            summary: "Downloaded from \(url.host ?? url.absoluteString)",
            html: snapshot.html,
            favicon: icon,
            createdAt: now,
            updatedAt: now,
            lastOpenedAt: now,
            isFavorite: false,
            folderName: nil,
            folderID: destination,
            websiteSourceURL: url.absoluteString,
            websiteFingerprint: snapshot.fingerprint
        )
        pendingInsertionFolderID = nil
        apps.insert(app, at: 0)
        save()
        notice = "Downloaded \(name)."
    }

    // Full-source checkpoints are stored separately from library.json. This
    // intentionally survives app restarts and does not modify app user data.
    struct AIEditCheckpoint: Codable, Identifiable {
        var id: UUID
        var created: Date
        var html: String
        var summary: String
        var note: String
        var requests: [String]? = nil
        var verification: String? = nil
        var priorActiveRevisions: [UUID]? = nil
        var activeRevisionsAfter: [UUID]? = nil
        // Written before committing the Library. An interrupted edit can be
        // reconciled against the actual installed source on the next read.
        var pendingSourceHash: String? = nil
    }

    private func sourceHash(_ html: String) -> String {
        SHA256.hash(data: Data(html.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func editHistoryURL(for id: String) -> URL {
        let safeID = id.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        let folder = libraryURL.deletingLastPathComponent().appendingPathComponent("AIEditHistory", isDirectory: true)
        return folder.appendingPathComponent(safeID + ".json")
    }

    func editHistory(for app: SavedHTMLApp) -> [AIEditCheckpoint] {
        guard let data = try? Data(contentsOf: editHistoryURL(for: app.id)),
              var records = try? JSONDecoder().decode([AIEditCheckpoint].self, from: data) else { return [] }
        if let pending = records.last, let expected = pending.pendingSourceHash,
           let current = apps.first(where: { $0.id == app.id }) {
            if sourceHash(current.html) == expected {
                records[records.count - 1].pendingSourceHash = nil
            } else if current.html == pending.html {
                // The Library never committed this edit. Don't expose a
                // revision that was never applied.
                records.removeLast()
            }
        }
        return records
    }

    func updateFromAI(_ app: SavedHTMLApp, html: String, summary: String, note: String, requests: [String] = [], verification: String = "") async {
        guard let current = apps.first(where: { $0.id == app.id }), current.html != html else {
            await update(app, html: html, summary: summary)
            return
        }
        var history = editHistory(for: app)
        let active = history.last?.activeRevisionsAfter ?? []
        let id = UUID()
        let checkpoint = AIEditCheckpoint(id: id, created: Date(), html: current.html,
            summary: current.summary, note: note, requests: requests, verification: verification,
            priorActiveRevisions: active, activeRevisionsAfter: active + [id], pendingSourceHash: sourceHash(html))
        history.append(checkpoint)
        let url = editHistoryURL(for: app.id)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(history)
            try data.write(to: url, options: .atomic)
        } catch {
            errorMessage = "Could not save the previous edit version. The AI edit was not applied."
            return
        }
        guard await update(app, html: html, summary: summary) else {
            try? JSONEncoder().encode(Array(history.dropLast())).write(to: url, options: .atomic)
            return
        }
        history[history.count - 1].pendingSourceHash = nil
        do { try JSONEncoder().encode(history).write(to: url, options: .atomic) }
        catch { NSLog("HTMLApp edit journal will be reconciled on next read: %@", error.localizedDescription) }
        ForgeConversationLog.append(app.id, kind: "revision", text: note)
    }

    func restoreAIEdit(_ app: SavedHTMLApp, checkpointID: UUID) async {
        guard let current = apps.first(where: { $0.id == app.id }) else { return }
        var history = editHistory(for: app)
        guard let chosen = history.first(where: { $0.id == checkpointID }) else { return }
        history.append(AIEditCheckpoint(id: UUID(), created: Date(), html: current.html,
                                        summary: current.summary, note: "Before restore",
                                        priorActiveRevisions: history.last?.activeRevisionsAfter,
                                        activeRevisionsAfter: chosen.priorActiveRevisions ?? [], pendingSourceHash: sourceHash(chosen.html)))
        let url = editHistoryURL(for: app.id)
        do {
            try JSONEncoder().encode(history).write(to: url, options: .atomic)
        } catch {
            errorMessage = "Could not preserve current version; restore canceled."
            return
        }
        guard await update(current, html: chosen.html, summary: chosen.summary) else {
            try? JSONEncoder().encode(Array(history.dropLast())).write(to: url, options: .atomic)
            return
        }
        history[history.count - 1].pendingSourceHash = nil
        do { try JSONEncoder().encode(history).write(to: url, options: .atomic) }
        catch { NSLog("HTMLApp restore journal will be reconciled on next read: %@", error.localizedDescription) }
        let position = history.firstIndex(where: { $0.id == checkpointID }) ?? history.count
        let count = history.dropFirst(position).filter { $0.note != "Before restore" }.count
        ForgeConversationLog.append(app.id, kind: "revert", text: "User reverted \(max(1, count)) saved edit(s) by restoring checkpoint \(chosen.created.formatted()).")
        ForgeSemanticAppModelStore.save(for: app.id, html: chosen.html, purpose: chosen.summary)
        notice = "Restored earlier HTML version."
    }

    func clearAIEditHistory(for app: SavedHTMLApp) {
        let url = editHistoryURL(for: app.id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) }
        catch { errorMessage = "Could not clear old AI edit history." }
    }

    @discardableResult
    func update(_ app: SavedHTMLApp, html: String, summary: String) async -> Bool {
        let name = HTMLTools.title(in: html) ?? app.name
        let icon = await HTMLAppIconTools.savedIcon(html: html, name: name)
        return updateLocalHTML(app, html: html, name: name, summary: summary, icon: icon)
    }

    private func updateLocalHTML(_ app: SavedHTMLApp, html: String, name: String, summary: String, icon: Data?) -> Bool {
        guard let index = apps.firstIndex(where: { $0.id == app.id }) else { return false }
        let previous = apps[index]
        apps[index].name = name
        apps[index].summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        apps[index].html = html
        apps[index].favicon = icon
        apps[index].updatedAt = Date()
        apps[index].lastOpenedAt = Date()
        guard save() else { apps[index] = previous; return false }
        HTMLAppRuntimeStateStore.remove(appID: app.id)
        let updated = apps[index]
        Task(priority: .utility) { await SourceCache.shared.refresh(app: updated, force: false) }
        return true
    }

    func updateWebsiteSource(_ app: SavedHTMLApp, urlString: String) async throws {
        guard let url = WebsiteArchiveManager.shared.normalizedURL(urlString) else { throw WebsiteArchiveError.invalidURL }
        let snapshot = try await WebsiteArchiveManager.shared.download(url: url, appID: app.id)
        try WebsiteArchiveManager.shared.installInitial(snapshot, appID: app.id)
        guard let index = apps.firstIndex(where: { $0.id == app.id }) else { return }
        let name = HTMLTools.title(in: snapshot.html) ?? url.host ?? app.name
        apps[index].name = name
        apps[index].html = snapshot.html
        HTMLAppRuntimeStateStore.remove(appID: app.id)
        apps[index].websiteSourceURL = url.absoluteString
        apps[index].websiteFingerprint = snapshot.fingerprint
        apps[index].favicon = await HTMLAppIconTools.savedIcon(html: snapshot.html, name: name)
        apps[index].updatedAt = Date()
        apps[index].lastOpenedAt = Date()
        save()
        notice = "Website source updated."
    }

    func rebuildIcons() async {
        for index in apps.indices {
            apps[index].favicon = await HTMLAppIconTools.savedIcon(html: apps[index].html, name: apps[index].name)
        }
        save()
        notice = "All saved icons were rebuilt."
    }

    func setGeneratedIcon(_ data: Data, for app: SavedHTMLApp) {
        guard let index = apps.firstIndex(where: { $0.id == app.id }) else { return }
        apps[index].favicon = data
        apps[index].updatedAt = Date()
        apps[index].lastOpenedAt = Date()
        save()
        notice = "Updated icon for \(apps[index].name)."
    }

    func prepareAutomaticBackends() {
        guard HTMLAppBackendFeature.enabled else { return }
        Task { await HTMLAppRuntimeSubscriptions.refresh() }
        guard HTMLAppBackendProvisioning.isPaired else { return }
        for app in apps {
            if let template = HTMLAppBackendProvisioning.template(in: app.html) {
                HTMLAppBackendProvisioning.enqueue(app, template: template, startImmediately: false)
            }
        }
    }

    func launch(_ app: SavedHTMLApp) {
        ensureLibraryLoaded()
        switchRequest = nil
        guard var index = apps.firstIndex(where: { $0.id == app.id }) else { return }

        if apps[index].websiteSourceURL != nil,
           let pending = try? WebsiteArchiveManager.shared.activatePending(appID: app.id) {
            apps[index].html = pending.html
            apps[index].websiteFingerprint = pending.fingerprint
            apps[index].websiteSourceURL = pending.sourceURL
            apps[index].name = HTMLTools.title(in: pending.html) ?? apps[index].name
            apps[index].updatedAt = Date()
            save()
            index = apps.firstIndex(where: { $0.id == app.id }) ?? index
        }

        apps[index].lastOpenedAt = Date()
        let launchedApp = apps[index]
        HTMLAppRuntimeStateStore.opened(appID: app.id)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { runningApp = launchedApp }

        // Start the presentation before promotion and background source work.
        Task(priority: .utility) { [weak self] in
            guard let self, self.runningApp?.id == launchedApp.id else { return }
            if HTMLAppWidgetStore.activate(appID: launchedApp.id) { HTMLAppWidgetReloadCoordinator.request() }
            if let template = HTMLAppBackendProvisioning.template(in: launchedApp.html) {
                HTMLAppBackendProvisioning.enqueue(launchedApp, template: template)
            }
            let offlineCache = HTMLAppOfflineCache.shared
            if !HTMLAppSourcePolicy.networkOnly, !offlineCache.isOffline {
                if offlineCache.shouldRefreshOnOpen(appID: launchedApp.id) {
                    await offlineCache.refreshFromHTML(appID: launchedApp.id, html: launchedApp.html)
                } else {
                    await offlineCache.cacheLibrariesOnOpen(appID: launchedApp.id, html: launchedApp.html)
                }
            }
        }
        deferredLaunchSave?.cancel()
        deferredLaunchSave = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 700_000_000) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.save()
        }

        if apps[index].websiteSourceURL != nil {
            let appID = apps[index].id
            Task { await refreshWebsiteInBackground(appID: appID) }
        }
    }

    func applyPendingWebsiteUpdate(_ app: SavedHTMLApp, relaunch: Bool) {
        guard let pending = try? WebsiteArchiveManager.shared.activatePending(appID: app.id),
              let index = apps.firstIndex(where: { $0.id == app.id }) else {
            pendingWebsiteUpdate = nil
            return
        }
        apps[index].html = pending.html
        apps[index].websiteFingerprint = pending.fingerprint
        apps[index].websiteSourceURL = pending.sourceURL
        apps[index].name = HTMLTools.title(in: pending.html) ?? apps[index].name
        apps[index].updatedAt = Date()
        save()
        let updated = apps[index]
        pendingWebsiteUpdate = nil
        Task {
            if let freshIcon = await HTMLAppIconTools.savedIcon(html: updated.html, name: updated.name),
               let newIndex = apps.firstIndex(where: { $0.id == updated.id }) {
                apps[newIndex].favicon = freshIcon
                save()
            }
        }
        if relaunch, runningApp?.id == updated.id {
            runningApp = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self,
                      let latest = self.apps.first(where: { $0.id == updated.id }) else { return }
                self.runningApp = latest
            }
        }
    }

    func keepPendingWebsiteUpdateForNextLaunch() {
        pendingWebsiteUpdate = nil
        notice = "The downloaded website will update on its next launch."
    }

    func toggleFavorite(_ app: SavedHTMLApp) {
        guard let index = apps.firstIndex(where: { $0.id == app.id }) else { return }
        apps[index].isFavorite = !(apps[index].isFavorite == true)
        save()
        notice = apps[index].isFavorite == true ? "Pinned \(apps[index].name) to the top." : "Removed \(apps[index].name) from favorites."
    }

    func folder(withID id: String?) -> LibraryFolder? {
        guard let id else { return nil }
        return folders.first(where: { $0.id == id })
    }

    func childFolders(of parentID: String?) -> [LibraryFolder] {
        folders
            .filter { $0.parentID == parentID }
            .sorted { left, right in
                left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
            }
    }

    /// Returns canonical app records for this folder. Extra folder appearances are only lightweight links.
    func apps(in folderID: String?) -> [SavedHTMLApp] {
        let linkedIDs = FolderAppLinkStore.shared.appIDs(in: folderID)
        return orderedApps.filter { $0.folderID == folderID || linkedIDs.contains($0.id) }
    }

    func directAppCount(in folderID: String?) -> Int {
        apps(in: folderID).count
    }

    func descendantAppCount(in folderID: String) -> Int {
        let folderIDs = subtreeFolderIDs(startingAt: folderID)
        var appIDs: Set<String> = []
        for id in folderIDs {
            appIDs.formUnion(apps(in: id).map(\.id))
        }
        return appIDs.count
    }

    func subtreeFolderIDs(startingAt folderID: String) -> Set<String> {
        guard folders.contains(where: { $0.id == folderID }) else { return [] }
        var result: Set<String> = [folderID]
        var frontier = [folderID]
        while let current = frontier.popLast() {
            let children = folders.filter { $0.parentID == current }.map(\.id)
            for child in children where !result.contains(child) {
                result.insert(child)
                frontier.append(child)
            }
        }
        return result
    }

    @discardableResult
    func createFolder(_ rawName: String, parentID: String? = nil) -> LibraryFolder? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        guard parentID == nil || folders.contains(where: { $0.id == parentID }) else {
            errorMessage = "The destination folder no longer exists."
            return nil
        }
        guard !siblingNameExists(name, parentID: parentID) else {
            errorMessage = "A folder named \(name) already exists here."
            return nil
        }
        let folder = LibraryFolder(
            id: UUID().uuidString,
            name: name,
            parentID: parentID,
            tintHex: LibraryFolder.defaultTintHex,
            createdAt: Date()
        )
        folders.append(folder)
        persistFolders()
        return folder
    }

    func renameFolder(_ folder: LibraryFolder, to rawName: String) {
        guard let index = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard !siblingNameExists(name, parentID: folders[index].parentID, excludingID: folder.id) else {
            errorMessage = "A folder named \(name) already exists here."
            return
        }
        folders[index].name = name
        persistFolders()
    }

    func setFolderTint(_ folder: LibraryFolder, hex: String) {
        guard let index = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        folders[index].tintHex = hex
        persistFolders()
    }

    func moveFolder(_ folder: LibraryFolder, toParent destinationID: String?) {
        guard let index = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        guard destinationID == nil || folders.contains(where: { $0.id == destinationID }) else {
            errorMessage = "The destination folder no longer exists."
            return
        }
        let blocked = subtreeFolderIDs(startingAt: folder.id)
        if let destinationID, blocked.contains(destinationID) {
            errorMessage = "A folder cannot be moved inside itself."
            return
        }
        folders[index].name = uniqueFolderName(folders[index].name, parentID: destinationID, excludingID: folder.id)
        folders[index].parentID = destinationID
        persistFolders()
        notice = "Moved \(folders[index].name)."
    }

    /// Duplicates only the folder structure and app references. App-owned storage is never copied.
    func copyFolder(_ folder: LibraryFolder, toParent destinationID: String?) {
        guard folders.contains(where: { $0.id == folder.id }) else { return }
        guard destinationID == nil || folders.contains(where: { $0.id == destinationID }) else {
            errorMessage = "The destination folder no longer exists."
            return
        }
        let sourceIDs = subtreeFolderIDs(startingAt: folder.id)
        if let destinationID, sourceIDs.contains(destinationID) {
            errorMessage = "A folder cannot be copied inside itself."
            return
        }

        let originalFolders = folders
        var mapping: [String: String] = [:]

        func cloneFolderTree(sourceID: String, newParentID: String?, isRoot: Bool) {
            guard let source = originalFolders.first(where: { $0.id == sourceID }) else { return }
            let desiredName = isRoot ? source.name + " Copy" : source.name
            let copied = LibraryFolder(
                id: UUID().uuidString,
                name: uniqueFolderName(desiredName, parentID: newParentID),
                parentID: newParentID,
                tintHex: source.tintHex,
                createdAt: Date()
            )
            folders.append(copied)
            mapping[source.id] = copied.id

            for child in originalFolders
                .filter({ $0.parentID == source.id })
                .sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
                cloneFolderTree(sourceID: child.id, newParentID: copied.id, isRoot: false)
            }
        }

        cloneFolderTree(sourceID: folder.id, newParentID: destinationID, isRoot: true)
        FolderAppLinkStore.shared.copyPlacements(folderIDMapping: mapping, canonicalApps: apps)
        persistFolders()
        notice = "Copied \(folder.name) using shared app links."
    }

    func deleteFolder(_ folder: LibraryFolder) {
        guard let folderIndex = folders.firstIndex(where: { $0.id == folder.id }) else { return }
        let parentID = folders[folderIndex].parentID

        let childIDs = folders.filter { $0.parentID == folder.id }.map(\.id)
        for childID in childIDs {
            guard let index = folders.firstIndex(where: { $0.id == childID }) else { continue }
            folders[index].name = uniqueFolderName(
                folders[index].name,
                parentID: parentID,
                excludingID: folders[index].id
            )
            folders[index].parentID = parentID
        }

        FolderAppLinkStore.shared.moveAliases(from: folder.id, to: parentID, canonicalApps: apps)
        for index in apps.indices where apps[index].folderID == folder.id {
            apps[index].folderID = parentID
            apps[index].folderName = nil
        }

        folders.removeAll { $0.id == folder.id }
        persistFolders()
        save()
        notice = "Deleted \(folder.name). Its contents were moved up one level."
    }

    /// Moves only the appearance of an app from the folder the user is looking at.
    /// If that appearance is a copied link, the canonical app and all other appearances stay untouched.
    func movePlacement(_ app: SavedHTMLApp, fromFolderID sourceFolderID: String?, toFolderID destinationFolderID: String?) {
        guard destinationFolderID == nil || folders.contains(where: { $0.id == destinationFolderID }) else {
            errorMessage = "The destination folder no longer exists."
            return
        }
        guard let index = apps.firstIndex(where: { $0.id == app.id }) else { return }

        if apps[index].folderID == sourceFolderID {
            FolderAppLinkStore.shared.remove(appID: app.id, folderID: destinationFolderID)
            apps[index].folderID = destinationFolderID
            apps[index].folderName = nil
            save()
        } else {
            FolderAppLinkStore.shared.moveAlias(
                appID: app.id,
                from: sourceFolderID,
                to: destinationFolderID,
                canonicalApps: apps
            )
        }

        notice = destinationFolderID.flatMap { folder(withID: $0)?.name }.map {
            "Moved \(apps[index].name) to \($0)."
        } ?? "Moved \(apps[index].name) to the library."
    }

    /// Compatibility path for callers that move the app's primary placement.
    func move(_ app: SavedHTMLApp, toFolderID folderID: String?) {
        movePlacement(app, fromFolderID: app.folderID, toFolderID: folderID)
    }

    func delete(_ app: SavedHTMLApp) {
        guard apps.contains(where: { $0.id == app.id }) else { return }
        let previous = apps
        apps.removeAll { $0.id == app.id }
        guard save() else { apps = previous; return }
        HTMLAppOpeningPreviewCache.setEnabled(false, for: app.id)
        _ = HTMLAppBackgroundLocation.disable(appID: app.id)
        ForgeVenueSeed.remove(app.id)
        HTMLAppBackendProvisioning.cancel(app.id)
        HTMLAppBackendDeletionQueue.enqueue(app.id)
        HTMLAppICloudPreferences.markDeleted(app.id)
        FolderAppLinkStore.shared.removeAll(appID: app.id)
        requestICloudSync()
        SourceCache.shared.remove(appID: app.id)
        HTMLAppRuntimeStateStore.remove(appID: app.id)
        ForgeSemanticAppModelStore.remove(for: app.id)
        ForgeAppManifestStore.remove(for: app.id)
        WebsiteArchiveManager.shared.remove(appID: app.id)
        HTMLPermissionStore.reset(appID: app.id)
        HTMLSensorPermissionPolicy.reset(appID: app.id)
        HTMLAppPortableDataStore.clear(appID: app.id)
        HTMLAppWidgetStore.remove(appID: app.id)
        HTMLAppWidgetImageStore.removeAll(appID: app.id)
        HTMLAppLinkStore.removeAll(involving: app.id)
        HTMLAppKeyboardStore.remove(ownedBy: app.id)
        try? HTMLAppSystemControlStore.remove(appID: app.id)
        HTMLAppBackgroundJobStore.remove(appID: app.id)
        HTMLAppBackgroundCoordinator.shared.schedule()
    }

    /// Byte sizes of the raw export with and without its embedded icon.
    func rawExportSizes(_ app: SavedHTMLApp) -> (withIcon: Int, withoutIcon: Int) {
        let shared = HTMLAppRuntimeBackend.sharedHTML(app.html, localID: app.id)
        return (shared.utf8.count, ForgeEditIconContext(shared).html.utf8.count)
    }

    func exportHTML(_ app: SavedHTMLApp, includeIcon: Bool = true) {
        let safeName = HTMLFileName.safe(app.name)
        let fileName = safeName.lowercased().hasSuffix(".html") ? safeName : safeName + ".html"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(fileName)
        do {
            let shared = HTMLAppRuntimeBackend.sharedHTML(app.html, localID: app.id)
            let source = includeIcon ? shared : ForgeEditIconContext(shared).html
            try Data(source.utf8).write(to: url, options: .atomic)
            SharePresenter.present(items: [url]) { destination, completed in
                if completed { ForgeConversationLog.append(app.id, kind: "share", text: "User completed HTML export to \(destination?.rawValue ?? "an unspecified destination"). This is an observed share, not proof of approval.") }
            }
        } catch {
            errorMessage = "The HTML file could not be exported."
        }
    }

    func createNearbyPackage(appIDs: Set<String>) throws -> URL {
        let selected = apps.filter { appIDs.contains($0.id) }.map { original in
            var clean = original
            clean.html = HTMLAppRuntimeBackend.sharedHTML(original.html, localID: original.id)
            clean.lastOpenedAt = nil
            clean.isFavorite = nil
            clean.originID = original.lineageID
            return clean
        }
        guard !selected.isEmpty else { throw HTMLAppPackageError.invalidArchive }
        let links = FolderAppLinkStore.shared.snapshot(appIDs: Set(selected.map(\.id)))
        let url = try HTMLAppPackageTransfer.createArchive(apps: selected, folders: foldersForPortableExport(apps: selected, links: links), links: links, includePersonalData: false)
        let unique = FileManager.default.temporaryDirectory.appendingPathComponent("Nearby-Send-\(UUID().uuidString).zip")
        try FileManager.default.copyItem(at: url, to: unique)
        return unique
    }

    func exportPortablePackage(appIDs requestedIDs: Set<String>? = nil) {
        let selected = requestedIDs.map { ids in apps.filter { ids.contains($0.id) } } ?? apps
        guard !selected.isEmpty else {
            errorMessage = "Choose at least one HTMLApp to export."
            return
        }

        let selectedIDs = Set(selected.map(\.id))
        let links = FolderAppLinkStore.shared.snapshot(appIDs: selectedIDs)
        let folders = foldersForPortableExport(apps: selected, links: links)

        do {
            let url = try HTMLAppPackageTransfer.createArchive(
                apps: selected,
                folders: folders,
                links: links
            )
            SharePresenter.present(items: [url]) { destination, completed in
                if completed {
                    for app in selected { ForgeConversationLog.append(app.id, kind: "share", text: "User shared an app package to \(destination?.rawValue ?? "an unspecified destination").") }
                }
            }
            notice = selected.count == apps.count
                ? "HTMLApp backup ready to share."
                : "Portable package ready for \(selected.count) app\(selected.count == 1 ? "" : "s")."
        } catch {
            errorMessage = "The HTMLApp package could not be created: \(error.localizedDescription)"
        }
    }

    /// Local apps that share a lineage with any of `lineageIDs`, keyed by the
    /// incoming lineage. Used to offer "Update" instead of a duplicate install.
    func existingApps(matchingLineage lineageIDs: [String]) -> [String: SavedHTMLApp] {
        var result: [String: SavedHTMLApp] = [:]
        for lineage in lineageIDs where result[lineage] == nil {
            if let match = apps.first(where: { $0.lineageID == lineage || $0.id == lineage }) {
                result[lineage] = match
            }
        }
        return result
    }

    @discardableResult
    func importPortablePackage(from url: URL, replaceExisting: Bool, includePersonalData: Bool = true,
                               updateMatchingApps: Bool = false) throws -> (installed: Int, updated: Int) {
        let decoded = try HTMLAppPackageTransfer.readArchive(from: url)
        let imported = decoded.bundle
        guard !libraryLoadBlocked else { throw HTMLAppPackageError.invalidArchive }
        guard Set(imported.apps.map(\.id)).count == imported.apps.count,
              Set(imported.folders.map(\.id)).count == imported.folders.count else {
            throw HTMLAppPackageError.invalidArchive
        }

        if replaceExisting {
            // Keep a recoverable copy before destructive replacement.
            let previousApps = apps
            let previousFolders = folders
            let previousLinks = FolderAppLinkStore.shared.snapshot()
            let recovery = try HTMLAppPackageTransfer.createArchive(apps: apps, folders: folders, links: previousLinks, includePersonalData: true)
            let recoveryRoot = libraryURL.deletingLastPathComponent().appendingPathComponent("RestoreRecovery", isDirectory: true)
            try FileManager.default.createDirectory(at: recoveryRoot, withIntermediateDirectories: true)
            let recoveryURL = recoveryRoot.appendingPathComponent(UUID().uuidString + ".htmlapp.zip")
            try FileManager.default.copyItem(at: recovery, to: recoveryURL)
            var completed = false
            defer {
                if !completed {
                    apps = previousApps
                    folders = previousFolders
                    FolderAppLinkStore.shared.replaceAll(with: previousLinks, canonicalApps: apps, folders: folders)
                    // The full pre-restore archive remains available for recovery.
                    errorMessage = "Backup replacement failed. Your earlier library and a recovery archive were retained at " + recoveryURL.lastPathComponent
                }
            }
            for app in apps {
                HTMLAppOpeningPreviewCache.setEnabled(false, for: app.id)
                SourceCache.shared.remove(appID: app.id)
                ForgeSemanticAppModelStore.remove(for: app.id)
                ForgeAppManifestStore.remove(for: app.id)
                WebsiteArchiveManager.shared.remove(appID: app.id)
                HTMLPermissionStore.reset(appID: app.id)
                HTMLSensorPermissionPolicy.reset(appID: app.id)
                HTMLAppPortableDataStore.clear(appID: app.id)
                HTMLAppWidgetStore.remove(appID: app.id)
                HTMLAppBackgroundJobStore.remove(appID: app.id)
            }

            apps = imported.apps
            folders = imported.folders
            FolderAppLinkStore.shared.replaceAll(
                with: imported.links,
                canonicalApps: apps,
                folders: folders
            )

            let identityMap = Dictionary(uniqueKeysWithValues: imported.apps.map { ($0.id, $0.id) })
            if includePersonalData {
                try HTMLAppPackageTransfer.restoreCache(decoded.cacheFiles, appIDMap: identityMap)
                restorePortablePermissions(bundle: imported, appIDMap: identityMap)
                try restorePortableAppData(bundle: imported, appIDMap: identityMap)
                restorePortableWebsiteState(bundle: imported, appIDMap: identityMap)
                restoreGeneratedIntegrations(bundle: imported, appIDMap: identityMap)
            }
            restoreForgeMetadata(bundle: imported, appIDMap: identityMap, includeConversation: includePersonalData)

            guard save() else { throw HTMLAppPackageError.invalidArchive }
            persistFolders()
            completed = true
            notice = "Restored \(apps.count) HTMLApp\(apps.count == 1 ? "" : "s") from backup."
            return (apps.count, 0)
        }

        // Apps that will update an existing local copy keep their local folder;
        // only create the package folders that newly installed apps need.
        let updatingOldIDs: Set<String> = updateMatchingApps ? Set(imported.apps.filter { incoming in
            apps.contains { $0.lineageID == incoming.lineageID || $0.id == incoming.lineageID }
        }.map(\.id)) : []
        let packageFoldersByID = Dictionary(uniqueKeysWithValues: imported.folders.map { ($0.id, $0) })
        var neededFolderIDs = Set(imported.apps.filter { !updatingOldIDs.contains($0.id) }.compactMap(\.folderID))
        neededFolderIDs.formUnion(imported.links.filter { !updatingOldIDs.contains($0.appID) }.compactMap(\.folderID))
        var ancestorQueue = Array(neededFolderIDs)
        while let next = ancestorQueue.popLast() {
            if let parent = packageFoldersByID[next]?.parentID, !neededFolderIDs.contains(parent) {
                neededFolderIDs.insert(parent)
                ancestorQueue.append(parent)
            }
        }
        let foldersToCreate = updatingOldIDs.isEmpty ? imported.folders
            : imported.folders.filter { neededFolderIDs.contains($0.id) }

        var folderIDMap: [String: String] = [:]
        let importedFoldersByID = Dictionary(uniqueKeysWithValues: foldersToCreate.map { ($0.id, $0) })
        var remainingFolders = foldersToCreate
        var safety = remainingFolders.count + 2

        while !remainingFolders.isEmpty, safety > 0 {
            safety -= 1
            var progressed = false

            for folder in remainingFolders {
                let canCreate = folder.parentID == nil || folder.parentID.flatMap { folderIDMap[$0] } != nil || importedFoldersByID[folder.parentID ?? ""] == nil
                guard canCreate else { continue }

                let mappedParent = folder.parentID.flatMap { folderIDMap[$0] }
                let newID = UUID().uuidString
                let copied = LibraryFolder(
                    id: newID,
                    name: uniqueFolderName(folder.name, parentID: mappedParent),
                    parentID: mappedParent,
                    tintHex: folder.tintHex,
                    createdAt: folder.createdAt
                )
                folders.append(copied)
                folderIDMap[folder.id] = newID
                remainingFolders.removeAll { $0.id == folder.id }
                progressed = true
            }

            if !progressed { break }
        }

        for folder in remainingFolders {
            let newID = UUID().uuidString
            folders.append(LibraryFolder(
                id: newID,
                name: uniqueFolderName(folder.name, parentID: nil),
                parentID: nil,
                tintHex: folder.tintHex,
                createdAt: folder.createdAt
            ))
            folderIDMap[folder.id] = newID
        }

        var appIDMap: [String: String] = [:]
        var importedApps: [SavedHTMLApp] = []
        var updatedNames: [String] = []
        let now = Date()
        for var app in imported.apps {
            let oldID = app.id
            let lineage = app.lineageID
            if updateMatchingApps,
               let index = apps.firstIndex(where: { $0.lineageID == lineage || $0.id == lineage }) {
                // Same app from another device: update the code in place and
                // keep this device's data, folder, favorite and permissions.
                let local = apps[index]
                recordExternalUpdateCheckpoint(for: local, note: "Before nearby update")
                apps[index].html = app.html
                apps[index].name = app.name
                apps[index].summary = app.summary
                if let icon = app.favicon { apps[index].favicon = icon }
                apps[index].updatedAt = now
                apps[index].lastOpenedAt = now
                HTMLAppRuntimeStateStore.remove(appID: local.id)
                appIDMap[oldID] = local.id
                updatedNames.append(local.name)
                ForgeConversationLog.append(local.id, kind: "revision", text: "Updated from a nearby device.")
                continue
            }
            let newID = makeID()
            app.id = newID
            app.originID = lineage
            app.folderID = app.folderID.flatMap { folderIDMap[$0] }
            app.folderName = nil
            app.lastOpenedAt = now
            app.updatedAt = now
            appIDMap[oldID] = newID
            importedApps.append(app)
        }

        apps.insert(contentsOf: importedApps, at: 0)
        FolderAppLinkStore.shared.appendImported(
            imported.links.filter { !updatingOldIDs.contains($0.appID) },
            appIDMap: appIDMap,
            folderIDMap: folderIDMap,
            canonicalApps: apps
        )
        if includePersonalData {
            try HTMLAppPackageTransfer.restoreCache(decoded.cacheFiles, appIDMap: appIDMap)
            restorePortablePermissions(bundle: imported, appIDMap: appIDMap)
            try restorePortableAppData(bundle: imported, appIDMap: appIDMap)
            restorePortableWebsiteState(bundle: imported, appIDMap: appIDMap)
            restoreGeneratedIntegrations(bundle: imported, appIDMap: appIDMap)
        }

        restoreForgeMetadata(bundle: imported, appIDMap: appIDMap, includeConversation: includePersonalData)
        guard save() else { throw HTMLAppPackageError.invalidArchive }
        persistFolders()
        FolderAppLinkStore.shared.prune(
            validAppIDs: Set(apps.map(\.id)),
            validFolderIDs: Set(folders.map(\.id))
        )
        for app in apps where appIDMap.values.contains(app.id) {
            Task(priority: .utility) { await SourceCache.shared.refresh(app: app, force: false) }
        }
        if updatedNames.isEmpty {
            notice = "Imported \(importedApps.count) HTMLApp\(importedApps.count == 1 ? "" : "s") as portable copies."
        } else if importedApps.isEmpty {
            notice = updatedNames.count == 1 ? "Updated \(updatedNames[0])." : "Updated \(updatedNames.count) apps."
        } else {
            notice = "Updated \(updatedNames.count) and added \(importedApps.count) app\(importedApps.count == 1 ? "" : "s")."
        }
        return (importedApps.count, updatedNames.count)
    }

    /// Saves the current source as a restorable checkpoint before code that
    /// didn't come from Forge (e.g. a nearby update) replaces it.
    private func recordExternalUpdateCheckpoint(for app: SavedHTMLApp, note: String) {
        var history = editHistory(for: app)
        let active = history.last?.activeRevisionsAfter ?? []
        history.append(AIEditCheckpoint(id: UUID(), created: Date(), html: app.html, summary: app.summary,
                                        note: note, priorActiveRevisions: active, activeRevisionsAfter: active))
        let url = editHistoryURL(for: app.id)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Array(history.suffix(40))) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func claimShareExtensionFiles() {
        let staged = HTMLExternalFileInbox.claimSharedDocuments()
        guard !staged.isEmpty else { return }
        if let running = runningApp {
            NotificationCenter.default.post(
                name: Notification.Name("HTMLAppCaptureRuntimeState"),
                object: running.id
            )
            runningApp = nil
        }
        pendingExternalHTMLFiles.append(contentsOf: staged)
        presentNextExternalHTMLImport()
    }

    func queueExternalHTMLFile(_ url: URL) {
        guard url.isFileURL,
              ["html", "htm", "xhtml", "htmk"].contains(url.pathExtension.lowercased()) else {
            return
        }
        do {
            // This scope can expire before the Library appears. Copy the
            // incoming document immediately to the private temporary inbox.
            let staged = try HTMLExternalFileInbox.stage(url)
            if let running = runningApp {
                NotificationCenter.default.post(
                    name: Notification.Name("HTMLAppCaptureRuntimeState"),
                    object: running.id
                )
                runningApp = nil
            }
            pendingExternalHTMLFiles.append(staged)
            presentNextExternalHTMLImport()
        } catch {
            errorMessage = "Couldn't prepare that HTML file: \(error.localizedDescription)"
        }
    }

    func setExternalHTMLImportReady(_ ready: Bool) {
        canPresentExternalHTMLImport = ready
        if ready { presentNextExternalHTMLImport() }
    }

    func presentNextExternalHTMLImport() {
        guard canPresentExternalHTMLImport,
              externalImportPayload == nil,
              !externalImportPresentationScheduled,
              runningApp == nil,
              !pendingExternalHTMLFiles.isEmpty else { return }
        externalImportPresentationScheduled = true
        // Defer the presentation until iOS has dismissed the prior
        // full-screen cover, app switch or document-provider open animation.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in
            guard let self else { return }
            guard self.canPresentExternalHTMLImport,
                  self.externalImportPayload == nil,
                  self.runningApp == nil,
                  !self.pendingExternalHTMLFiles.isEmpty else {
                self.externalImportPresentationScheduled = false
                return
            }
            let url = self.pendingExternalHTMLFiles.removeFirst()
            Task {
                defer {
                    HTMLExternalFileInbox.disposeIfStaged(url)
                    self.externalImportPresentationScheduled = false
                    self.presentNextExternalHTMLImport()
                }
                do {
                    let payload = try HTMLFileImportPayload.read(url)
                    let outcome = try await self.importLocalHTML(payload, installIfUnmatched: false)
                    if outcome == .updated {
                        self.notice = "Updated " + (HTMLTools.title(in: payload.html) ?? payload.fileName) + "."
                    } else {
                        self.externalImportPayload = payload
                    }
                } catch {
                    self.errorMessage = "Couldn't open the shared HTML file: \(error.localizedDescription)"
                }
            }
        }
    }

    func takeExternalHTMLFile() -> URL? {
        guard !pendingExternalHTMLFiles.isEmpty else { return nil }
        return pendingExternalHTMLFiles.removeFirst()
    }

    func openDeepLink(_ url: URL) {
        if url.scheme?.lowercased() == "htmlapp",
           url.host?.lowercased() == "forge" {
            // The Live Activity is a return-to-app action. Existing Forge
            // presentations remain open; startup recovery handles a killed job.
            return
        }
        if url.scheme?.lowercased() == "htmlapp",
           url.host?.lowercased() == "voice-create" {
            lockScreenVoiceCreatePresented = true
            return
        }
        if url.scheme?.lowercased() == "htmlapp",
           url.host?.lowercased() == "import" {
            do {
                remoteHTMLImportRequest = try RemoteHTMLImport.sourceURL(from: url)
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }
        guard url.scheme?.lowercased() == "htmlapp",
              url.host?.lowercased() == "open",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let id = components.queryItems?.first(where: { $0.name == "id" })?.value else {
            errorMessage = "No saved HTML app matched that URL."
            return
        }
        if !libraryLoaded, let cached = cachedLaunchApp(id: id) {
            HTMLAppWidgetLaunchStore.receive(url: url, appID: cached.id)
            presentDirect(cached)
            return
        }
        ensureLibraryLoaded()
        guard let app = apps.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
            errorMessage = "No saved HTML app matched that URL."
            return
        }

        HTMLAppWidgetLaunchStore.receive(url: url, appID: app.id)
        guard let current = runningApp, current.id != app.id else {
            launch(app)
            return
        }

        // URL-scheme launches are explicit navigation requests. Preserve the
        // outgoing app's continuously captured state and switch immediately.
        pendingSwitchApp = nil
        replaceRunningApp(with: app)
    }

    func takeRemoteHTMLImportRequest() -> URL? {
        defer { remoteHTMLImportRequest = nil }
        return remoteHTMLImportRequest
    }

    func confirmPendingSwitch() {
        guard let app = pendingSwitchApp else { return }
        pendingSwitchApp = nil
        replaceRunningApp(with: app)
    }

    func installWebClip(for app: SavedHTMLApp) {
        // Display instructions immediately; the ephemeral loopback listener
        // must start when Safari is opened, not while the user reads the guide.
        pendingWebClipProfileURL = nil
        pendingWebClipGuideApp = app
    }

    func openWebClipProfileInSafari(for app: SavedHTMLApp) {
        LocalProfileDownload.shared.start(profile: WebClipProfile.mobileConfigData(for: app)) { [weak self] result in
            switch result {
            case .success(let url):
                self?.pendingWebClipProfileURL = url
                UIApplication.shared.open(url)
            case .failure(let error):
                self?.errorMessage = "Could not prepare the Home Screen profile: \(error.localizedDescription)"
            }
        }
    }

    func exportProfile(for app: SavedHTMLApp) {
        let data = WebClipProfile.mobileConfigData(for: app)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("HTMLApp-\(app.id).mobileconfig")
        do {
            try data.write(to: url, options: .atomic)
            SharePresenter.present(items: [url])
        } catch {
            errorMessage = "The profile could not be exported."
        }
    }

    func results(for query: String) -> [SavedHTMLApp] {
        let ordered = orderedApps
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return ordered }
        // Cached, accent-insensitive, multi-word search (see LibrarySearchIndex).
        let byID = Dictionary(ordered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return LibrarySearchIndex.shared.searchNow(query, in: ordered).compactMap { byID[$0] }
    }

    private func refreshWebsiteInBackground(appID: String) async {
        guard let index = apps.firstIndex(where: { $0.id == appID }),
              let source = apps[index].websiteSourceURL,
              let url = WebsiteArchiveManager.shared.normalizedURL(source) else { return }
        do {
            let changed = try await WebsiteArchiveManager.shared.stageIfChanged(
                url: url,
                appID: appID,
                currentFingerprint: apps[index].websiteFingerprint
            )
            guard changed, let latestIndex = apps.firstIndex(where: { $0.id == appID }) else { return }
            if UserDefaults.standard.bool(forKey: "autoApplyWebsiteUpdates") {
                applyPendingWebsiteUpdate(apps[latestIndex], relaunch: runningApp?.id == appID)
            } else {
                pendingWebsiteUpdate = apps[latestIndex]
            }
        } catch {
            // Keep the current downloaded copy when offline or refreshing fails.
        }
    }

    private func replaceRunningApp(with app: SavedHTMLApp) {
        guard let current = runningApp else { launch(app); return }
        let request = UUID()
        switchRequest = request
        let finish: ([String: Any]?) -> Void = { [weak self] snapshot in
            guard let self, self.switchRequest == request,
                  self.runningApp?.id == current.id else { return }
            if let snapshot { HTMLAppRuntimeStateStore.save(appID: current.id, body: snapshot) }
            self.launch(app)
        }
        // A responsive WebView returns the final checkpoint immediately.
        // Only a stalled or missing view uses the deadline.
        NotificationCenter.default.post(
            name: Notification.Name("HTMLAppCaptureRuntimeState"),
            object: current.id,
            userInfo: ["completion": finish])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { finish(nil) }
    }

    private func foldersForPortableExport(apps selectedApps: [SavedHTMLApp], links: [LibraryAppLink]) -> [LibraryFolder] {
        var needed = Set(selectedApps.compactMap(\.folderID))
        needed.formUnion(links.compactMap(\.folderID))

        var frontier = Array(needed)
        while let id = frontier.popLast() {
            guard let folder = folders.first(where: { $0.id == id }),
                  let parentID = folder.parentID,
                  needed.insert(parentID).inserted else { continue }
            frontier.append(parentID)
        }

        return folders.filter { needed.contains($0.id) }
    }

    private func restoreForgeMetadata(bundle: HTMLAppPortableBundle,
                                      appIDMap: [String: String], includeConversation: Bool = false) {
        if includeConversation {
            for (oldID, entries) in bundle.conversations ?? [:] {
                if let newID = appIDMap[oldID] { ForgeConversationLog.merge(newID, incoming: entries) }
            }
        }
        // Never trust unverified imported AI instructions in a package
        // manifest. Rebuild structural metadata from each imported HTML.
        for app in bundle.apps {
            guard let newID = appIDMap[app.id] else { continue }
            ForgeSemanticAppModelStore.save(for: newID, html: app.html,
                                            purpose: app.summary)
        }
    }

    private func restorePortablePermissions(bundle: HTMLAppPortableBundle, appIDMap: [String: String]) {
        // A portable package may come from another person/device. Never inherit
        // sensitive sub-app permission grants silently; require fresh consent.
        for newID in appIDMap.values {
            HTMLPermissionStore.reset(appID: newID)
            HTMLSensorPermissionPolicy.reset(appID: newID)
        }
    }


    private func restorePortableAppData(bundle: HTMLAppPortableBundle, appIDMap: [String: String]) throws {
        for (oldID, values) in bundle.appData ?? [:] {
            guard let newID = appIDMap[oldID] else { continue }
            try HTMLAppPortableDataStore.replaceChecked(appID: newID, values: values)
        }
        for (oldID, snapshot) in bundle.databaseSnapshots ?? [:] {
            guard let newID = appIDMap[oldID] else { continue }
            let payload = try JSONSerialization.jsonObject(with: snapshot)
            guard let object = payload as? [String: Any] else { throw HTMLAppPackageError.invalidArchive }
            try HTMLAppDocumentDatabase.restorePortableSnapshot(appID: newID, snapshot: object, replacing: true)
        }
    }


    private func restorePortableWebsiteState(bundle: HTMLAppPortableBundle, appIDMap: [String: String]) {
        guard let states = bundle.websiteStates else { return }
        for (oldID, state) in states {
            guard let newID = appIDMap[oldID] else { continue }
            WebsiteArchiveManager.shared.restorePortableState(state, appID: newID)
        }
    }


    private func restoreGeneratedIntegrations(bundle: HTMLAppPortableBundle, appIDMap: [String: String]) {
        for (oldID, newID) in appIDMap {
            if let definitions = bundle.widgetDefinitions?.filter({ $0.appID == oldID }) {
                HTMLAppWidgetStore.replace(appID: newID, with: definitions)
            } else {
                HTMLAppWidgetStore.remove(appID: newID)
            }

            if let jobs = bundle.backgroundJobs?.filter({ $0.appID == oldID }) {
                HTMLAppBackgroundJobStore.replace(appID: newID, with: jobs)
            } else {
                HTMLAppBackgroundJobStore.remove(appID: newID)
            }
        }

        HTMLAppBackgroundCoordinator.shared.schedule()
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func validPendingInsertionFolderID() -> String? {
        guard let pendingInsertionFolderID,
              folders.contains(where: { $0.id == pendingInsertionFolderID }) else { return nil }
        return pendingInsertionFolderID
    }

    private func siblingNameExists(_ name: String, parentID: String?, excludingID: String? = nil) -> Bool {
        folders.contains { folder in
            folder.id != excludingID &&
            folder.parentID == parentID &&
            folder.name.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    private func uniqueFolderName(_ desiredName: String, parentID: String?, excludingID: String? = nil) -> String {
        let trimmed = desiredName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Folder" : trimmed
        if !siblingNameExists(base, parentID: parentID, excludingID: excludingID) { return base }
        var counter = 2
        while siblingNameExists("\(base) \(counter)", parentID: parentID, excludingID: excludingID) { counter += 1 }
        return "\(base) \(counter)"
    }

    private func makeID() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var value = ""
        repeat { value = String((0..<6).compactMap { _ in alphabet.randomElement() }) }
        while apps.contains(where: { $0.id == value })
        return value
    }

    private var libraryBackupURL: URL {
        libraryURL.appendingPathExtension("bak")
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: libraryURL.path) else {
            if let fallback = try? Data(contentsOf: libraryBackupURL),
               let recovered = try? JSONDecoder().decode([SavedHTMLApp].self, from: fallback) {
                apps = recovered
                try? fallback.write(to: libraryURL, options: .atomic)
            }
            return
        }
        do {
            let data = try Data(contentsOf: libraryURL)
            apps = try JSONDecoder().decode([SavedHTMLApp].self, from: data)
        } catch {
            // Preserve exact damaged bytes before attempting any recovery.
            let stamp = Int(Date().timeIntervalSince1970)
            let name = "library.corrupt-\(stamp).json"
            let archive = libraryURL.deletingLastPathComponent().appendingPathComponent(name)
            do {
                try FileManager.default.copyItem(at: libraryURL, to: archive)
                libraryCorruptCopyName = name
            } catch {
                libraryLoadBlocked = true
                showLibraryRecoveryAlert = true
                errorMessage = "Your Library couldn't be read or safely copied. Saving is blocked to protect your apps."
                return
            }
            if let backup = try? Data(contentsOf: libraryBackupURL),
               let recovered = try? JSONDecoder().decode([SavedHTMLApp].self, from: backup) {
                apps = recovered
                do {
                    try backup.write(to: libraryURL, options: .atomic)
                    notice = "Library recovered from its last valid backup. The damaged original was preserved as \(name)."
                } catch {
                    libraryLoadBlocked = true
                    showLibraryRecoveryAlert = true
                    errorMessage = "A backup was found, but restoration failed. Saving is blocked; your Library files are preserved."
                }
            } else {
                libraryLoadBlocked = true
                showLibraryRecoveryAlert = true
                errorMessage = "Your Library couldn't be read. Its damaged data was saved as \(name). Saving is blocked until you choose how to recover."
            }
        }
    }

    /// Never overwrite an unreadable library simply because the in-memory
    /// array is empty. The user must explicitly acknowledge this recovery risk.
    func allowNewLibraryAfterRecoveryCopy() {
        guard libraryLoadBlocked, libraryCorruptCopyName != nil else { return }
        do {
            try FileManager.default.removeItem(at: libraryURL)
        } catch {
            errorMessage = "The damaged Library couldn't be moved out of the way. Saving remains blocked."
            return
        }
        libraryLoadBlocked = false
        showLibraryRecoveryAlert = false
        notice = "Starting a fresh Library. Your original library copy remains available for recovery."
        save()
    }

    @discardableResult
    private func save() -> Bool {
        guard !libraryLoadBlocked else {
            errorMessage = "Library changes weren't saved because recovery is required. Your existing files remain untouched."
            return false
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let result = try encoder.encode(apps)
            // Keep one known-good previous snapshot, not an empty failed load.
            if FileManager.default.fileExists(atPath: libraryURL.path) {
                let previous = try Data(contentsOf: libraryURL)
                _ = try JSONDecoder().decode([SavedHTMLApp].self, from: previous)
                try previous.write(to: libraryBackupURL, options: .atomic)
            }
            try result.write(to: libraryURL, options: .atomic)
            refreshLaunchCache()
            requestICloudSync()
            return true
        } catch {
            errorMessage = "The library couldn't be saved. Existing data and its backup were kept."
            return false
        }
    }

    private func cachedLaunchApp(id: String) -> SavedHTMLApp? {
        let safe = id.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        guard !safe.isEmpty, safe.caseInsensitiveCompare(id) == .orderedSame else { return nil }
        let url = launchCacheURL.appendingPathComponent(safe).appendingPathExtension("json")
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let app = try? JSONDecoder().decode(SavedHTMLApp.self, from: data),
              app.id.caseInsensitiveCompare(id) == .orderedSame else { return nil }
        return app
    }

    private func refreshLaunchCache() {
        let snapshot = apps
        let directory = launchCacheURL
        Task.detached(priority: .utility) {
            let manager = FileManager.default
            try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let valid = Set(snapshot.map { $0.id })
            for app in snapshot {
                guard let data = try? encoder.encode(app) else { continue }
                try? data.write(to: directory.appendingPathComponent(app.id).appendingPathExtension("json"), options: .atomic)
            }
            for url in (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
                where url.pathExtension == "json" && !valid.contains(url.deletingPathExtension().lastPathComponent) {
                try? manager.removeItem(at: url)
            }
        }
    }

    private func presentDirect(_ app: SavedHTMLApp) {
        pendingDirectOpenID = app.id
        HTMLAppRuntimeStateStore.opened(appID: app.id)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { runningApp = app }
        Task(priority: .utility) {
            if HTMLAppWidgetStore.activate(appID: app.id) { HTMLAppWidgetReloadCoordinator.request() }
        }
    }

    private func loadFoldersAndMigrate() {
        if let data = UserDefaults.standard.data(forKey: folderRecordsDefaultsKey),
           let decoded = try? JSONDecoder().decode([LibraryFolder].self, from: data) {
            folders = decoded
        }

        var changed = false
        let legacyStored = UserDefaults.standard.stringArray(forKey: legacyFolderDefaultsKey) ?? []
        var legacyNames = legacyStored
        legacyNames.append(contentsOf: apps.compactMap(\.folderName))

        var rootNameToID: [String: String] = [:]
        for folder in folders where folder.parentID == nil {
            rootNameToID[folder.name.lowercased()] = folder.id
        }

        for rawName in legacyNames {
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let key = name.lowercased()
            if rootNameToID[key] == nil {
                let folder = LibraryFolder(
                    id: UUID().uuidString,
                    name: uniqueFolderName(name, parentID: nil),
                    parentID: nil,
                    tintHex: LibraryFolder.defaultTintHex,
                    createdAt: Date()
                )
                folders.append(folder)
                rootNameToID[key] = folder.id
                changed = true
            }
        }

        for index in folders.indices {
            if let parentID = folders[index].parentID,
               parentID == folders[index].id || !folders.contains(where: { $0.id == parentID }) {
                folders[index].parentID = nil
                changed = true
            }
        }

        for index in folders.indices {
            var seen: Set<String> = [folders[index].id]
            var parentID = folders[index].parentID
            while let current = parentID {
                if seen.contains(current) {
                    folders[index].parentID = nil
                    changed = true
                    break
                }
                seen.insert(current)
                parentID = folders.first(where: { $0.id == current })?.parentID
            }
        }

        for index in apps.indices {
            if let folderID = apps[index].folderID,
               folders.contains(where: { $0.id == folderID }) {
                if apps[index].folderName != nil {
                    apps[index].folderName = nil
                    changed = true
                }
                continue
            }

            if let legacy = apps[index].folderName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !legacy.isEmpty {
                let key = legacy.lowercased()
                if let folderID = rootNameToID[key] {
                    apps[index].folderID = folderID
                } else {
                    let folder = LibraryFolder(
                        id: UUID().uuidString,
                        name: uniqueFolderName(legacy, parentID: nil),
                        parentID: nil,
                        tintHex: LibraryFolder.defaultTintHex,
                        createdAt: Date()
                    )
                    folders.append(folder)
                    rootNameToID[key] = folder.id
                    apps[index].folderID = folder.id
                }
                apps[index].folderName = nil
                changed = true
            } else if apps[index].folderID != nil {
                apps[index].folderID = nil
                changed = true
            }
        }

        persistFolders()
        if changed { save() }
        UserDefaults.standard.removeObject(forKey: legacyFolderDefaultsKey)
    }

    private func persistFolders() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(folders)
            UserDefaults.standard.set(data, forKey: folderRecordsDefaultsKey)
        } catch {
            errorMessage = "The folder layout could not be saved."
        }
    }
}

