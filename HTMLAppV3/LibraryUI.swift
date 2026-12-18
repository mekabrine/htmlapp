import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum FolderDestinationOperation: Identifiable {
    case moveFolder(LibraryFolder)
    case copyFolder(LibraryFolder)
    case moveApp(SavedHTMLApp, sourceFolderID: String?)

    var id: String {
        switch self {
        case .moveFolder(let folder): return "move-folder-\(folder.id)"
        case .copyFolder(let folder): return "copy-folder-\(folder.id)"
        case .moveApp(let app, let sourceFolderID): return "move-app-\(app.id)-\(sourceFolderID ?? "root")"
        }
    }
}

private struct NearbyTransferRoute: Identifiable {
    let id = UUID()
    let appIDs: Set<String>
}

struct LibraryView: View {
    @EnvironmentObject private var store: AppStore
    @AppStorage("libraryLayout") private var libraryLayout = "list"
    @AppStorage("librarySortMode") private var librarySortModeRaw = LibrarySortMode.alphabeticalAZ.rawValue
    @AppStorage("librarySortDateBasis") private var librarySortDateBasisRaw = LibrarySortDateBasis.modified.rawValue
    @AppStorage("libraryFoldersOnTop") private var libraryFoldersOnTop = true
    @AppStorage("libraryFavoritesOnTop") private var libraryFavoritesOnTop = true

    @State private var searchText = ""
    /// Results for the current search, computed off the main thread.
    @State private var searchResultIDs: [String]?
    @State private var searchTask: Task<Void, Never>?
    @State private var folderPath: [LibraryFolder] = []
    @State private var editor: EditorMode?
    @State private var websiteEditorApp: SavedHTMLApp?
    @State private var websiteSourcesApp: SavedHTMLApp?
    @State private var showSettings = false
    @State private var showAllApps = false
    @State private var showAddOptions = false
    @State private var showGenerator = false
    @State private var libraryVoiceRequest: LibraryVoiceRequest?
    @State private var forgeEditHandoff: ForgeHandoff?
    @State private var askForgeLaunch: ForgeChatLaunch?
    @State private var showForgeChats = false
    @State private var checkedInterruptedForgeThisLaunch = false
    @State private var remoteHTMLDraft: RemoteHTMLImportDraft?
    @State private var remoteImportWorking = false
    @State private var remoteImportTask: Task<Void, Never>?
    @State private var shortcutPrompt = ""
    @State private var shortcutGenerationNonce = 0
    @State private var shortcutSource = "siri"
    @AppStorage("developerMode") private var backendDeveloperMode = false
    @State private var backendDetailsApp: SavedHTMLApp?
    @State private var aiEditorApp: SavedHTMLApp?
    @State private var editHistoryApp: SavedHTMLApp?
    @State private var aiIconApp: SavedHTMLApp?
    @State private var importingFile = false
    @State private var showWebsiteImporter = false
    @State private var nearbyTransferRoute: NearbyTransferRoute?
    @State private var importingHTMLBatch = false
    @State private var pendingDelete: SavedHTMLApp?
    @State private var permissionsApp: SavedHTMLApp?
    @State private var storageManagementApp: SavedHTMLApp?
    @State private var refreshingID: String?
    @State private var rawExportApp: SavedHTMLApp?

    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var newFolderParentID: String?
    @State private var renamingFolder: LibraryFolder?
    @State private var renameFolderName = ""
    @State private var tintFolder: LibraryFolder?
    @State private var pendingFolderDelete: LibraryFolder?
    @State private var destinationOperation: FolderDestinationOperation?

    private var sortMode: LibrarySortMode {
        LibrarySortMode(rawValue: librarySortModeRaw) ?? .alphabeticalAZ
    }

    private var sortDateBasis: LibrarySortDateBasis {
        LibrarySortDateBasis(rawValue: librarySortDateBasisRaw) ?? .modified
    }

    private var globalSearchActive: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        CompatPathNavigationStack(path: $folderPath) {
            libraryPage(folderID: nil)
        } destination: { folder in
            libraryPage(folderID: folder.id)
        }
        .overlay(alignment: .topLeading) {
            if folderPath.isEmpty {
                LibraryCreateMicrophone { words, attachments in
                    libraryVoiceRequest = LibraryVoiceRequest(prompt: words, attachments: attachments)
                }
            }
        }
        // Present from the navigation container, not the root page. This keeps
        // dialogs/sheets active while a nested folder destination is on screen.
        .htmlAppFirstUseToasts()
        .onChange(of: searchText) { scheduleSearch($0) }
        .onChange(of: store.apps.count) { _ in scheduleSearch(searchText, debounce: false) }
        .task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard store.runningApp == nil, !store.lockScreenVoiceCreatePresented else { return }
            store.ensureLibraryLoaded()
            LibrarySearchIndex.shared.warm(store.apps)
            HTMLAppWebWarmup.prime()
            await HTMLAppOfflineSpeech.shared.preloadIfSelected()
        }
        .sheet(item: $editor) { EditorView(mode: $0).environmentObject(store) }
        .sheet(item: $websiteEditorApp) { WebsiteSourceEditorView(app: $0).environmentObject(store) }
        .sheet(item: $websiteSourcesApp) { WebsiteSourcesView(app: $0).environmentObject(store) }
        .sheet(isPresented: $showSettings) { SettingsView().environmentObject(store) }
        .sheet(isPresented: $showAllApps) { AllHTMLAppsView().environmentObject(store) }
        .sheet(isPresented: $showWebsiteImporter) { WebsiteImportView().environmentObject(store) }
        .fullScreenCover(isPresented: $showGenerator, onDismiss: {
            shortcutPrompt = ""
            shortcutSource = "siri"
            shortcutGenerationNonce = 0
        }) {
            AIGenerationView(initialPrompt: shortcutPrompt, shortcutGenerationNonce: shortcutGenerationNonce, shortcutSource: shortcutSource).environmentObject(store).interactiveDismissDisabled(true)
        }
        .fullScreenCover(item: $libraryVoiceRequest) { request in
            AIGenerationView(initialPrompt: request.prompt, shortcutGenerationNonce: 1,
                             shortcutSource: "libraryMic", initialAttachments: request.attachments,
                             contextAppID: request.contextAppID)
                .environmentObject(store)
                .interactiveDismissDisabled(true)
        }
        .fullScreenCover(item: $remoteHTMLDraft) { draft in
            AIGenerationView(importedDraft: draft)
                .environmentObject(store)
                .interactiveDismissDisabled(true)
        }
        .sheet(item: $askForgeLaunch) { launch in
            CompatNavigationStack {
                ForgeChatView(launch: launch, store: store, onAction: { action in
                    askForgeLaunch = nil
                    performChatAction(action)
                }, onOpenApp: { app in
                    askForgeLaunch = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { store.launch(app) }
                })
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { askForgeLaunch = nil } }
                }
            }
        }
        .sheet(isPresented: $showForgeChats) {
            ForgeChatsHomeView(store: store, onAction: { action in
                performChatAction(action)
            }, onOpenApp: { app in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { store.launch(app) }
            })
        }
        .onReceive(ForgeChatStore.shared.$reopenRequest) { id in
            guard let id else { return }
            ForgeChatStore.shared.reopenRequest = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                guard store.runningApp == nil else { return }
                askForgeLaunch = ForgeChatLaunch(question: "", focusAppID: nil, conversationID: id)
            }
        }
        .fullScreenCover(item: $forgeEditHandoff) { handoff in
            if case .edit(let app, let change) = handoff.kind {
                AIGenerationView(existingApp: app, initialEdit: change)
                    .environmentObject(store)
                    .interactiveDismissDisabled(true)
            }
        }
        .onChange(of: store.forgeHandoff?.id) { _ in
            guard let handoff = store.forgeHandoff else { return }
            // A running app is its own full-screen cover; close it so the new
            // Forge screen can appear, then let each dismissal finish.
            let closingRunner = store.runningApp != nil
            if let current = store.runningApp {
                NotificationCenter.default.post(name: Notification.Name("HTMLAppCaptureRuntimeState"), object: current.id)
                store.runningApp = nil
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (closingRunner ? 1.3 : 0.7)) {
                guard store.forgeHandoff?.id == handoff.id else { return }
                store.forgeHandoff = nil
                switch handoff.kind {
                case .build(let prompt, let contextAppID):
                    libraryVoiceRequest = LibraryVoiceRequest(prompt: prompt, attachments: [], contextAppID: contextAppID)
                case .edit:
                    forgeEditHandoff = handoff
                }
            }
        }
        .fullScreenCover(item: $aiEditorApp) { app in
            AIGenerationView(existingApp: app).environmentObject(store).interactiveDismissDisabled(true)
        }
        .sheet(item: $backendDetailsApp) { app in
            HTMLAppBackendView(app: app).environmentObject(store)
        }
        .sheet(item: $editHistoryApp) { app in
            CompatNavigationStack {
                List {
                    NavigationLink("What Forge Remembers") { ForgeConversationLogView(appID: app.id) }
                    let history = store.editHistory(for: app)
                    if history.isEmpty {
                        Text("No AI edit checkpoints yet. Earlier versions appear after you save an AI edit.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(history.reversed()) { checkpoint in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(checkpoint.note).font(.headline)
                            Text(checkpoint.created.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                            if checkpoint.requests?.isEmpty == false || checkpoint.verification?.isEmpty == false {
                                DisclosureGroup("Requests and checks") {
                                    ForEach(Array((checkpoint.requests ?? []).enumerated()), id: \.offset) { _, request in
                                        Text(request).textSelection(.enabled)
                                    }
                                    if let verification = checkpoint.verification, !verification.isEmpty {
                                        Text(verification).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            Button("Restore this version") {
                                Task {
                                    await store.restoreAIEdit(app, checkpointID: checkpoint.id)
                                    editHistoryApp = nil
                                }
                            }
                        }
                    }
                }
                .htmlAppFirstUseToasts()
                .onAppear { HTMLAppFirstUseTips.show("restore") }
                .navigationTitle("AI Edit History")
                .toolbar { ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { editHistoryApp = nil }
                } }
            }
        }
        .sheet(item: $aiIconApp) { app in
            AIIconGenerationView(app: app).environmentObject(store)
        }
        .sheet(item: $permissionsApp) { EnhancedAppPermissionsView(app: $0) }
        .sheet(item: $storageManagementApp) { HTMLAppStorageManagementView(app: $0) }
        .overlay {
            if importingHTMLBatch {
                ProgressView("Importing HTML files…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .fullScreenCover(item: $nearbyTransferRoute) { route in
            CompatNavigationStack {
                NearbyAppTransferView(appIDs: route.appIDs)
                    .environmentObject(store)
                    .htmlAppFirstUseToasts()
                    .onAppear { HTMLAppFirstUseTips.show("nearby") }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { nearbyTransferRoute = nil }
                        }
                    }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("HTMLAppVoiceCreateRequested"))) { _ in
            handlePendingShortcut()
        }
        .onChange(of: store.voiceCreateRequest) { _ in
            handlePendingShortcut()
        }
        .onChange(of: store.remoteHTMLImportRequest) { _ in
            beginRemoteHTMLImportIfRequested()
        }
        .onAppear {
            handlePendingShortcut()
            beginRemoteHTMLImportIfRequested()
            if !checkedInterruptedForgeThisLaunch && !showGenerator {
                checkedInterruptedForgeThisLaunch = true
                if let stale = ForgeDraftCheckpointStore.load(),
                   ["Ready to review", "Saved", "Completed"].contains(stale.phase) {
                    ForgeDraftCheckpointStore.clear()
                }
                if let checkpoint = ForgeDraftCheckpointStore.load(), !showGenerator,
                   !["Ready to review", "Saved", "Completed"].contains(checkpoint.phase) {
                    if checkpoint.existingAppID == nil {
                        // Never auto-open an already saved app just because a
                        // stale edit draft exists. Its history remains available
                        // explicitly from the Library's Edit with AI action.
                        showGenerator = true
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            handlePendingShortcut()
            beginRemoteHTMLImportIfRequested()
        }
        .overlay {
            if remoteImportWorking {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView().controlSize(.large)
                        Text("Downloading HTML for AI editing…").font(.headline)
                        Button("Cancel Download") {
                            remoteImportTask?.cancel()
                            remoteImportWorking = false
                        }
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("HTMLAppShortcutRequested"))) { _ in
            handlePendingShortcut()
        }
        .sheet(item: $tintFolder) { folder in
            FolderTintPicker(folder: folder) { hex in
                store.setFolderTint(folder, hex: hex)
                LibraryFolderActivityStore.markModified(folder.id)
            }
        }
        .sheet(item: $destinationOperation) { operation in
            FolderDestinationPicker(
                title: destinationTitle(operation),
                actionTitle: destinationActionTitle(operation),
                excludedFolderIDs: excludedDestinationIDs(operation)
            ) { destinationID in
                applyDestination(operation, destinationID: destinationID)
            }
            .environmentObject(store)
        }
        .confirmationDialog("What would you like to do?", isPresented: $showAddOptions, titleVisibility: .visible) {
            Button("Make an App with AI") { showGenerator = true }
            Button("Ask Forge a Question") { askForgeLaunch = ForgeChatLaunch(question: "", focusAppID: nil) }
            Button("Save a Website") { showWebsiteImporter = true }
            Button("Write HTML Code") { editor = .new }
            Button("Import HTML Files") { importingFile = true }
                .disabled(importingHTMLBatch)
            Button("Receive an App from Another Device") {
                nearbyTransferRoute = NearbyTransferRoute(appIDs: [])
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Choose the easiest way to get started. You can create with AI, add a website or file, or receive an app from someone nearby.")
        }
        .alert("New Folder", isPresented: $showNewFolder) {
            TextField("Folder name", text: $newFolderName)
            Button("Create") {
                if let created = store.createFolder(newFolderName, parentID: newFolderParentID) {
                    LibraryFolderActivityStore.markModified(created.id)
                }
                newFolderName = ""
                newFolderParentID = nil
            }
            Button("Cancel", role: .cancel) {
                newFolderName = ""
                newFolderParentID = nil
            }
        } message: {
            Text("The new folder will be created inside the folder you are currently viewing.")
        }
        .alert(
            "Rename Folder",
            isPresented: Binding(
                get: { renamingFolder != nil },
                set: { if !$0 { renamingFolder = nil } }
            )
        ) {
            TextField("Folder name", text: $renameFolderName)
            Button("Rename") {
                if let folder = renamingFolder {
                    store.renameFolder(folder, to: renameFolderName)
                    LibraryFolderActivityStore.markModified(folder.id)
                }
                renamingFolder = nil
                renameFolderName = ""
            }
            Button("Cancel", role: .cancel) {
                renamingFolder = nil
                renameFolderName = ""
            }
        } message: {
            Text("Renaming a folder does not change the apps or nested folders inside it.")
        }
        .fileImporter(
            isPresented: $importingFile,
            // Some Files providers label .html/.htm as generic data instead
            // of public.html, so type-restricted picking can disable the file.
            // Accept Files items, then inspect the selected extension ourselves.
            allowedContentTypes: [.item],
            allowsMultipleSelection: true,
            onCompletion: importFile
        )
        .confirmationDialog(
            "Delete \(pendingDelete?.name ?? "this app")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let app = pendingDelete { store.delete(app) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            if HTMLAppBackendFeature.enabled, let app = pendingDelete, HTMLAppBackendStore.link(for: app.id) != nil {
                Text("This also deletes the linked VPS backend and its data. If offline, HTMLApp will retry when it runs online.")
            } else {
                Text("This removes the saved app, its folder links, and its local data.")
            }
        }
        .confirmationDialog(
            "Delete \(pendingFolderDelete?.name ?? "this folder")?",
            isPresented: Binding(get: { pendingFolderDelete != nil }, set: { if !$0 { pendingFolderDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Folder", role: .destructive) {
                if let folder = pendingFolderDelete {
                    store.deleteFolder(folder)
                    LibraryFolderActivityStore.remove(folder.id)
                }
                pendingFolderDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingFolderDelete = nil }
        } message: {
            Text("The folder itself will be deleted. Its app links and nested folders will be moved up one level, so no app data is copied or lost.")
        }
        .confirmationDialog(
            "Include the app icon?",
            isPresented: Binding(get: { rawExportApp != nil }, set: { if !$0 { rawExportApp = nil } }),
            titleVisibility: .visible,
            presenting: rawExportApp
        ) { app in
            let sizes = store.rawExportSizes(app)
            Button("Remove Icon — \(byteLabel(sizes.withoutIcon))") {
                store.exportHTML(app, includeIcon: false)
                rawExportApp = nil
            }
            Button("Keep Icon — \(byteLabel(sizes.withIcon))") {
                store.exportHTML(app, includeIcon: true)
                rawExportApp = nil
            }
            Button("Cancel", role: .cancel) { rawExportApp = nil }
        } message: { _ in
            Text("The icon is embedded in the HTML file. Removing it makes the file smaller; the app keeps working and HTMLApp makes a new icon if it's imported again.")
        }
        .alert(
            "HTMLApp",
            isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })
        ) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .overlay(alignment: .bottom) {
            if let notice = store.notice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .htmlGlassCapsule()
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 18)
                    .id(notice)
                    .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.92)))
                    .onAppear {
                        let shown = notice
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                            if store.notice == shown {
                                withAnimation(HTMLAppMotion.fluid) { store.notice = nil }
                            }
                        }
                    }
            }
        }
        .animation(HTMLAppMotion.bouncy, value: store.notice)
    }

    /// A build or edit that a Forge chat asked for.
    private func performChatAction(_ action: ForgeChatAction) {
        switch action.kind {
        case .build:
            store.forgeHandoff = ForgeHandoff(kind: .build(prompt: action.prompt, contextAppID: nil))
        case .edit:
            if let app = store.apps.first(where: { $0.id == action.appID }) {
                store.forgeHandoff = ForgeHandoff(kind: .edit(app: app, change: action.prompt))
            }
        }
    }

    private func handlePendingShortcut() {
        // The Lock Screen widget opens the normal Forge prompt screen. Its
        // microphone starts there, without a separate voice-capture modal.
        if UserDefaults.standard.bool(forKey: "htmlapp.voiceCreatePending") {
            UserDefaults.standard.removeObject(forKey: "htmlapp.voiceCreatePending")
            store.lockScreenVoiceCreatePresented = true
            return
        }
        if let name = UserDefaults.standard.string(forKey: "htmlapp.shortcut.openName") {
            store.ensureLibraryLoaded()
            UserDefaults.standard.removeObject(forKey: "htmlapp.shortcut.openName")
            let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let app = store.apps.first(where: { $0.name.localizedCaseInsensitiveCompare(wanted) == .orderedSame })
                ?? store.apps.first(where: { $0.name.localizedCaseInsensitiveContains(wanted) }) {
                store.launch(app)
            } else {
                store.notice = "Couldn't find the saved app named \(wanted). Check its name in Library."
            }
        }
        if let idea = UserDefaults.standard.string(forKey: "htmlapp.shortcut.createPrompt") {
            UserDefaults.standard.removeObject(forKey: "htmlapp.shortcut.createPrompt")
            shortcutPrompt = idea
            shortcutSource = "siri"
            UserDefaults.standard.set(idea, forKey: "htmlapp.shortcut.activeIdea")
            shortcutGenerationNonce += 1
            showGenerator = true
        }
    }

    private func beginRemoteHTMLImportIfRequested() {
        guard let url = store.takeRemoteHTMLImportRequest() else { return }
        remoteImportTask?.cancel()
        remoteImportTask = Task { @MainActor in
            remoteImportWorking = true
            defer { remoteImportWorking = false }
            do {
                let draft = try await RemoteHTMLImport.download(url)
                guard !Task.isCancelled else { return }
                remoteHTMLDraft = draft
            } catch is CancellationError {
                // Cancel leaves the Library unchanged.
            } catch {
                store.errorMessage = "Could not import HTML from that link: \(error.localizedDescription)"
            }
        }
    }

    private func libraryPage(folderID: String?) -> some View {
        let folders = visibleFolders(in: folderID)
        let apps = visibleApps(in: folderID)
        let entries = sortedEntries(folders: folders, apps: apps)
        let folderName = folderID.flatMap { store.folder(withID: $0)?.name }
        let queryIsEmpty = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return Group {
            if folderID == nil && store.apps.isEmpty && store.folders.isEmpty && queryIsEmpty {
                EmptyLibraryView { prepareAdd(in: nil) }
            } else if entries.isEmpty {
                ContentUnavailableViewCompat(
                    title: queryIsEmpty ? "Folder is Empty" : (searchResultIDs == nil ? "Searching…" : "No Results"),
                    systemImage: queryIsEmpty ? "folder" : "magnifyingglass",
                    message: queryIsEmpty
                        ? "Create a folder or add an HTML app here."
                        : "Search checks names, descriptions and what's inside every saved app, including apps in nested folders."
                )
            } else if libraryLayout == "grid" {
                PagedLibraryGrid(
                    entries: entries,
                    openFolder: openFolder,
                    openApp: store.launch,
                    folderMenu: { AnyView(folderMenu(for: $0)) },
                    appMenu: { app in
                        AnyView(appMenu(for: app, sourceFolderID: sourceFolderID(for: app, pageFolderID: folderID)))
                    }
                )
            } else {
                libraryList(folderID: folderID, entries: entries)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(folderName ?? "HTMLApp")
        .searchable(text: $searchText, prompt: "Search all HTML apps")
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if folderID == nil {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                }
            }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Menu {
                    Button { UserDefaults.standard.set(true, forKey: "htmlapp.carDisplay") } label: {
                        Label("Car display", systemImage: "car.fill")
                    }
                    Button {
                        showForgeChats = true
                    } label: {
                        Label("Forge Chats", systemImage: "bubble.left.and.bubble.right")
                    }
                    Button { showAllApps = true } label: {
                        Label("See All Apps", systemImage: "square.stack.3d.up")
                    }
                    Button {
                        newFolderParentID = folderID
                        newFolderName = ""
                        showNewFolder = true
                    } label: {
                        Label("Create Folder", systemImage: "folder.badge.plus")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("More Library options")
                Button { prepareAdd(in: folderID) } label: {
                    Label("Create", systemImage: "plus")
                        .compatFontWeight(.semibold)
                }
                .accessibilityLabel("Create or import an app")
            }
        }
    }

    private func sortedEntries(folders: [LibraryFolder], apps: [SavedHTMLApp]) -> [LibraryDisplayItem] {
        LibrarySorter.sortedItems(
            folders: folders,
            apps: apps,
            mode: sortMode,
            dateBasis: sortDateBasis,
            foldersOnTop: libraryFoldersOnTop,
            favoritesOnTop: libraryFavoritesOnTop
        )
    }

    private func libraryList(folderID: String?, entries: [LibraryDisplayItem]) -> some View {
        List {
            ForEach(entries) { entry in
                switch entry {
                case .folder(let folder):
                    Button { openFolder(folder) } label: {
                        FolderListRow(
                            folder: folder,
                            appCount: store.descendantAppCount(in: folder.id),
                            subfolderCount: store.childFolders(of: folder.id).count
                        )
                    }
                    .buttonStyle(HTMLPressableButtonStyle(scale: 0.97))
                    .contextMenu { folderMenu(for: folder) }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))

                case .app(let app):
                    Button { store.launch(app) } label: {
                        ListAppRow(app: app, refreshing: refreshingID == app.id)
                    }
                    .buttonStyle(HTMLPressableButtonStyle(scale: 0.97))
                    .contextMenu {
                        appMenu(for: app, sourceFolderID: sourceFolderID(for: app, pageFolderID: folderID))
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button { store.toggleFavorite(app) } label: {
                            Label(app.isFavorite == true ? "Unfavorite" : "Favorite", systemImage: app.isFavorite == true ? "star.slash" : "star")
                        }
                        .tint(.yellow)
                        Button { refresh(app) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                            .tint(.indigo)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { pendingDelete = app } label: { Label("Delete", systemImage: "trash") }
                        Button { edit(app) } label: { Label(app.websiteSourceURL == nil ? "Code" : "URL", systemImage: "pencil") }
                            .tint(.orange)
                        Button { aiEditorApp = app } label: { Label("AI Edit", systemImage: "sparkles") }
                            .tint(.purple)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                }
            }
        }
        .listStyle(.plain)
        .compatScrollContentBackgroundHidden()
        .animation(HTMLAppMotion.fluid, value: entries.map(\.id))
    }

    @ViewBuilder
    private func folderMenu(for folder: LibraryFolder) -> some View {
        Button { destinationOperation = .moveFolder(folder) } label: { Label("Move To", systemImage: "folder") }
        Button { destinationOperation = .copyFolder(folder) } label: { Label("Copy To", systemImage: "doc.on.doc") }
        Button {
            renamingFolder = folder
            renameFolderName = folder.name
        } label: { Label("Rename", systemImage: "pencil") }
        Button { tintFolder = folder } label: { Label("Choose Tint", systemImage: "paintpalette") }
        Divider()
        Button(role: .destructive) { pendingFolderDelete = folder } label: { Label("Delete", systemImage: "trash") }
    }

    @ViewBuilder
    private func appMenu(for app: SavedHTMLApp, sourceFolderID: String?) -> some View {
        Menu {
            Button { store.toggleFavorite(app) } label: {
                Label(app.isFavorite == true ? "Remove Favorite" : "Favorite", systemImage: "star.fill")
            }
            Button { destinationOperation = .moveApp(app, sourceFolderID: sourceFolderID) } label: {
                Label("Move", systemImage: "folder")
            }
            Button { permissionsApp = app } label: { Label("Permissions", systemImage: "hand.raised") }
            Button { aiEditorApp = app } label: { Label("Edit with AI", systemImage: "sparkles") }
            Button { aiIconApp = app } label: { Label("Regenerate Icon", systemImage: "app.badge") }
        } label: { Label("Everyday Usage", systemImage: "hand.tap") }
        .onAppear { HTMLAppFirstUseTips.show("context") }

        Menu {
            Button { nearbyTransferRoute = NearbyTransferRoute(appIDs: [app.id]) } label: {
                Label("Nearby Transfer", systemImage: "antenna.radiowaves.left.and.right")
            }
            Button { store.installWebClip(for: app) } label: {
                Label("Add to Homescreen", systemImage: "apps.iphone")
            }
            Button {
                UIPasteboard.general.string = "htmlapp://open?id=\(app.id)"
                HTMLAppFirstUseTips.show("copyLink", appName: app.name)
            } label: { Label("Copy Local link to app", systemImage: "link") }
            Button { requestRawExport(app) } label: { Label("Export Raw Code", systemImage: "doc.text") }
        } label: { Label("Sharing", systemImage: "square.and.arrow.up") }

        Menu {
            Button { editHistoryApp = app } label: { Label("Restore AI Edit", systemImage: "clock.arrow.circlepath") }
            Button { edit(app) } label: { Label("Edit Raw Code", systemImage: "chevron.left.forwardslash.chevron.right") }
            let portableBytes = (try? HTMLAppPortableDataStore.fileURL(appID: app.id).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let databaseBytes = (try? HTMLAppDocumentDatabase.databaseURL(appID: app.id).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            Text("App source and icon: " + ByteCountFormatter.string(fromByteCount: Int64(app.html.utf8.count + (app.favicon?.count ?? 0)), countStyle: .file))
            Text("Saved app data: " + ByteCountFormatter.string(fromByteCount: Int64(portableBytes + databaseBytes), countStyle: .file))
            Button { storageManagementApp = app } label: { Label("Manage Storage", systemImage: "externaldrive") }
            Button { UIPasteboard.general.string = app.id } label: { Label("Copy ID", systemImage: "number") }
            Button { refresh(app) } label: { Label("Refresh External Sources", systemImage: "arrow.clockwise") }
            if backendDeveloperMode && HTMLAppBackendFeature.enabled {
                Section("BACKEND") {
                    Button { backendDetailsApp = app } label: { Label("Backend details", systemImage: "server.rack") }
                    if let backend = HTMLAppBackendStore.link(for: app.id) {
                        Button { UIPasteboard.general.string = backend.appID } label: {
                            Label("Copy Backend ID", systemImage: "number")
                        }
                    }
                }
            }
        } label: { Label("Developer", systemImage: "chevron.left.forwardslash.chevron.right") }
        Button(role: .destructive) { pendingDelete = app } label: { Label("Delete", systemImage: "trash") }
    }

    private func visibleFolders(in parentID: String?) -> [LibraryFolder] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.isEmpty else { return [] }
        return store.childFolders(of: parentID)
    }

    private func visibleApps(in folderID: String?) -> [SavedHTMLApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.apps(in: folderID) }
        // Search is global rather than scoped to the currently-open folder, and
        // returns canonical apps so linked folder appearances don't duplicate.
        guard let ids = searchResultIDs else { return [] }
        let byID = Dictionary(store.apps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    /// Debounced so typing stays smooth; the index does the work off the main thread.
    private func scheduleSearch(_ text: String, debounce: Bool = true) {
        searchTask?.cancel()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResultIDs = nil
            return
        }
        let apps = store.orderedApps
        searchTask = Task {
            if debounce { try? await Task.sleep(nanoseconds: 110_000_000) }
            guard !Task.isCancelled else { return }
            let ids = await LibrarySearchIndex.shared.search(query, in: apps)
            guard !Task.isCancelled else { return }
            withAnimation(HTMLAppMotion.snappy) { searchResultIDs = ids }
        }
    }

    private func sourceFolderID(for app: SavedHTMLApp, pageFolderID: String?) -> String? {
        globalSearchActive ? app.folderID : pageFolderID
    }

    private func openFolder(_ folder: LibraryFolder) {
        searchText = ""
        LibraryFolderActivityStore.markOpened(folder.id)
        folderPath.append(folder)
    }

    /// Raw code export asks whether to keep the embedded icon only when
    /// leaving it out actually makes the file meaningfully smaller.
    private func requestRawExport(_ app: SavedHTMLApp) {
        let sizes = store.rawExportSizes(app)
        if sizes.withIcon - sizes.withoutIcon > 2_000 {
            rawExportApp = app
        } else {
            store.exportHTML(app)
        }
    }

    private func byteLabel(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    private func prepareAdd(in folderID: String?) {
        store.prepareNewItemDestination(folderID)
        showAddOptions = true
    }

    private func destinationTitle(_ operation: FolderDestinationOperation) -> String {
        switch operation {
        case .moveFolder(let folder): return "Move \(folder.name)"
        case .copyFolder(let folder): return "Copy \(folder.name)"
        case .moveApp(let app, _): return "Move \(app.name)"
        }
    }

    private func destinationActionTitle(_ operation: FolderDestinationOperation) -> String {
        switch operation {
        case .copyFolder: return "Copy"
        case .moveFolder, .moveApp: return "Move"
        }
    }

    private func excludedDestinationIDs(_ operation: FolderDestinationOperation) -> Set<String> {
        switch operation {
        case .moveFolder(let folder), .copyFolder(let folder):
            return store.subtreeFolderIDs(startingAt: folder.id)
        case .moveApp:
            return []
        }
    }

    private func applyDestination(_ operation: FolderDestinationOperation, destinationID: String?) {
        switch operation {
        case .moveFolder(let folder):
            store.moveFolder(folder, toParent: destinationID)
            LibraryFolderActivityStore.markModified(folder.id)
        case .copyFolder(let folder):
            store.copyFolder(folder, toParent: destinationID)
        case .moveApp(let app, let sourceFolderID):
            store.movePlacement(app, fromFolderID: sourceFolderID, toFolderID: destinationID)
        }
        destinationOperation = nil
    }

    private func edit(_ app: SavedHTMLApp) {
        if app.websiteSourceURL != nil { websiteEditorApp = app }
        else { editor = .edit(app) }
    }

    private func importFile(_ result: Result<[URL], Error>) {
        guard !importingHTMLBatch else { return }
        do {
            let urls = try result.get()
            guard !urls.isEmpty else { return }
            importingHTMLBatch = true
            Task {
                defer { importingHTMLBatch = false }
                await importHTMLBatch(urls)
            }
        } catch {
            store.errorMessage = "Couldn't open the selected files: " + error.localizedDescription
        }
    }

    private func importHTMLBatch(_ urls: [URL]) async {
        var installed = 0
        var updated = 0
        var serverDependent: [String] = []
        var failures: [String] = []
        let iconExtensions: Set<String> = ["png", "jpg", "jpeg", "ico", "heic"]
        let icons = urls.filter { iconExtensions.contains($0.pathExtension.lowercased()) }
        for url in urls where !icons.contains(url) {
            defer { HTMLExternalFileInbox.disposeIfStaged(url) }
            do {
                let payload = try HTMLFileImportPayload.read(url)
                let stem = url.deletingPathExtension().lastPathComponent
                let companionIcons = icons.filter { $0.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(stem) == .orderedSame }
                guard companionIcons.count <= 1 else {
                    throw ForgeAttachment.Failure.message("Select only one matching icon per HTML file.")
                }
                let icon = try companionIcons.first.map(HTMLAppIconTools.readImportIcon)
                switch try await store.importLocalHTML(payload, icon: icon) {
                case .installed: installed += 1
                case .updated: updated += 1
                case .needsDestination: break
                }
                if payload.callsOriginalServer { serverDependent.append(payload.fileName) }
            } catch {
                failures.append(url.lastPathComponent + ": " + error.localizedDescription)
            }
        }
        if installed + updated == 0 && failures.isEmpty { failures.append("Select an HTML file along with any companion icon.") }
        if installed + updated > 0 { store.notice = "Installed \(installed), updated \(updated)." }
        if !serverDependent.isEmpty {
            failures.append("These files still need their original server for some features: " + serverDependent.joined(separator: ", ") + ". Use Website Import if you need those features.")
        }
        if !failures.isEmpty { store.errorMessage = failures.joined(separator: "\n") }
    }

    private func refresh(_ app: SavedHTMLApp) {
        refreshingID = app.id
        Task {
            if app.websiteSourceURL != nil {
                store.launch(app)
            } else {
                await SourceCache.shared.refresh(app: app, force: true)
                store.notice = "\(app.name) refreshed."
            }
            refreshingID = nil
        }
    }
}

func folderTintColor(_ hex: String) -> Color {
    let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
        return Color(uiColor: .systemBlue)
    }
    let red = Double((value >> 16) & 0xFF) / 255.0
    let green = Double((value >> 8) & 0xFF) / 255.0
    let blue = Double(value & 0xFF) / 255.0
    return Color(red: red, green: green, blue: blue)
}

func folderTintHex(_ color: Color) -> String {
    let uiColor = UIColor(color)
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    guard uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
        return LibraryFolder.defaultTintHex
    }
    return String(
        format: "#%02X%02X%02X",
        Int((red * 255).rounded()),
        Int((green * 255).rounded()),
        Int((blue * 255).rounded())
    )
}

struct FolderGlyph: View {
    let folder: LibraryFolder
    var size: CGFloat = 58

    var body: some View {
        Image(systemName: "folder.fill")
            .resizable()
            .scaledToFit()
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(folderTintColor(folder.tintHex))
            .frame(width: size, height: size * 0.82)
            .accessibilityHidden(true)
    }
}

struct FolderListRow: View {
    let folder: LibraryFolder
    let appCount: Int
    let subfolderCount: Int

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(folderTintColor(folder.tintHex).opacity(0.12))
                    .frame(width: 58, height: 58)
                FolderGlyph(folder: folder, size: 42)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(folder.name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                HStack(spacing: 8) {
                    Label("\(appCount) app\(appCount == 1 ? "" : "s")", systemImage: "square.grid.2x2")
                    if subfolderCount > 0 {
                        Label("\(subfolderCount) folder\(subfolderCount == 1 ? "" : "s")", systemImage: "folder")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(Rectangle())
    }
}

struct FolderTintPicker: View {
    @Environment(\.dismiss) private var dismiss
    let folder: LibraryFolder
    let save: (String) -> Void
    @State private var tint: Color

    init(folder: LibraryFolder, save: @escaping (String) -> Void) {
        self.folder = folder
        self.save = save
        _tint = State(initialValue: folderTintColor(folder.tintHex))
    }

    var body: some View {
        CompatNavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        Image(systemName: "folder.fill")
                            .resizable()
                            .scaledToFit()
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(tint)
                            .frame(width: 112, height: 92)
                            .padding(.vertical, 18)
                        Spacer()
                    }
                }
                Section {
                    ColorPicker("Folder Tint", selection: $tint, supportsOpacity: false)
                } footer: {
                    Text("The tint is applied lightly to the folder icon throughout the library and folder picker.")
                }
            }
            .navigationTitle("Choose Tint")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(folderTintHex(tint))
                        dismiss()
                    }
                }
            }
        }
    }
}

struct FolderDestinationPicker: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("librarySortMode") private var librarySortModeRaw = LibrarySortMode.alphabeticalAZ.rawValue
    @AppStorage("librarySortDateBasis") private var librarySortDateBasisRaw = LibrarySortDateBasis.modified.rawValue
    @AppStorage("libraryFavoritesOnTop") private var libraryFavoritesOnTop = true

    let title: String
    let actionTitle: String
    let excludedFolderIDs: Set<String>
    let choose: (String?) -> Void
    @State private var path: [String] = []

    private var sortMode: LibrarySortMode { LibrarySortMode(rawValue: librarySortModeRaw) ?? .alphabeticalAZ }
    private var sortDateBasis: LibrarySortDateBasis { LibrarySortDateBasis(rawValue: librarySortDateBasisRaw) ?? .modified }

    var body: some View {
        CompatPathNavigationStack(path: $path) {
            level(folderID: nil)
        } destination: { folderID in
            level(folderID: folderID)
        }
    }

    private func level(folderID: String?) -> some View {
        let folders = LibrarySorter.sortedFolders(store.childFolders(of: folderID), mode: sortMode, dateBasis: sortDateBasis)
        let apps = LibrarySorter.sortedApps(store.apps(in: folderID), mode: sortMode, dateBasis: sortDateBasis, favoritesOnTop: libraryFavoritesOnTop)
        let canChooseHere = folderID.map { !excludedFolderIDs.contains($0) } ?? true
        let currentName = folderID.flatMap { store.folder(withID: $0)?.name } ?? "HTMLApp"

        return List {
            if !folders.isEmpty {
                Section("Folders") {
                    ForEach(folders) { folder in
                        if excludedFolderIDs.contains(folder.id) {
                            folderPickerRow(folder).opacity(0.35)
                        } else {
                            Button { path.append(folder.id) } label: {
                                HStack {
                                    folderPickerRow(folder)
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if !apps.isEmpty {
                Section("Apps") {
                    ForEach(apps) { app in
                        HStack(spacing: 12) {
                            AppIconView(app: app, size: 34).saturation(0.15).opacity(0.45)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name).lineLimit(1)
                                Text(app.id).font(.caption.monospaced())
                            }
                            .foregroundStyle(.tertiary)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .allowsHitTesting(false)
                    }
                }
            }
            if folders.isEmpty && apps.isEmpty {
                Section {
                    Label("This folder is empty.", systemImage: "folder").foregroundStyle(.secondary)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Button {
                choose(folderID)
                dismiss()
            } label: {
                Text("\(actionTitle) Here")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canChooseHere)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(currentName).font(.headline).lineLimit(1)
                    Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Cancel") { dismiss() } }
        }
    }

    private func folderPickerRow(_ folder: LibraryFolder) -> some View {
        let count = store.descendantAppCount(in: folder.id)
        return HStack(spacing: 12) {
            FolderGlyph(folder: folder, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name).foregroundStyle(.primary).lineLimit(1)
                Text("\(count) app\(count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ListAppRow: View {
    let app: SavedHTMLApp
    let refreshing: Bool

    var body: some View {
        HStack(spacing: 14) {
            AppIconView(app: app, size: 58)
                .overlay(alignment: .topTrailing) {
                    if app.isFavorite == true {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .padding(4)
                            .background(.ultraThinMaterial, in: Circle())
                            .offset(x: 5, y: -5)
                    }
                }
            VStack(alignment: .leading, spacing: 5) {
                Text(app.name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                if !app.summary.isEmpty {
                    Text(app.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 7) {
                    // IDs are available from long-press → Copy ID; don't display
                    // technical strings in every app row.
                    if app.websiteSourceURL != nil {
                        Label("Website", systemImage: "arrow.down.circle.fill").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
            Spacer(minLength: 8)
            if refreshing { ProgressView() }
            else { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// Home Screen–style paged grid. Columns, rows and icon size are derived from
/// the space actually available, so pages never clip at the top or bottom —
/// including iPad rotation, Split View and iPhone landscape. The visible page
/// is preserved across size changes.
struct PagedLibraryGrid: View {
    let entries: [LibraryDisplayItem]
    let openFolder: (LibraryFolder) -> Void
    let openApp: (SavedHTMLApp) -> Void
    let folderMenu: (LibraryFolder) -> AnyView
    let appMenu: (SavedHTMLApp) -> AnyView

    @State private var page = 0
    @State private var anchorID: String?

    private struct Metrics: Hashable {
        var columns: Int
        var rows: Int
        var icon: CGFloat
        var cellHeight: CGFloat
        var rowSpacing: CGFloat
        var horizontalPadding: CGFloat
        var perPage: Int { max(1, columns * rows) }
    }

    private static let labelHeight: CGFloat = 32
    private static let indicatorHeight: CGFloat = 30
    private static let topPadding: CGFloat = 14

    private func metrics(for size: CGSize) -> Metrics {
        let regular = size.width >= 600
        let horizontalPadding: CGFloat = regular ? 28 : 14
        let usableWidth = max(1, size.width - horizontalPadding * 2)
        let targetCell: CGFloat = regular ? 116 : 84
        let columns = min(regular ? 8 : 6, max(3, Int(usableWidth / targetCell)))
        let icon = min(regular ? 84 : 70, max(48, usableWidth / CGFloat(columns) - (regular ? 34 : 20)))
        let rowSpacing: CGFloat = regular ? 26 : 20
        let cellHeight = icon + 7 + Self.labelHeight
        let usableHeight = max(1, size.height - Self.topPadding - Self.indicatorHeight)
        let rows = max(1, Int((usableHeight + rowSpacing) / (cellHeight + rowSpacing)))
        return Metrics(columns: columns, rows: rows, icon: icon, cellHeight: cellHeight,
                       rowSpacing: rowSpacing, horizontalPadding: horizontalPadding)
    }

    private func pages(_ metrics: Metrics) -> [[LibraryDisplayItem]] {
        stride(from: 0, to: entries.count, by: metrics.perPage).map {
            Array(entries[$0..<min($0 + metrics.perPage, entries.count)])
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = metrics(for: proxy.size)
            let pages = pages(metrics)
            TabView(selection: $page) {
                ForEach(Array(pages.enumerated()), id: \.offset) { index, items in
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: metrics.columns),
                              alignment: .center, spacing: metrics.rowSpacing) {
                        ForEach(items) { entry in
                            cell(entry, metrics: metrics)
                                .transition(.htmlRise)
                        }
                    }
                    .padding(.horizontal, metrics.horizontalPadding)
                    .padding(.top, Self.topPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: pages.count > 1 ? .always : .never))
            .indexViewStyle(.page(backgroundDisplayMode: pages.count > 1 ? .interactive : .never))
            // Rebuild the pager when its geometry changes; UIKit's page
            // controller otherwise keeps a stale content offset after rotation,
            // which shows up as a half-cut page.
            .id(metrics)
            .onChange(of: metrics) { newMetrics in
                restorePage(for: newMetrics)
            }
            .onChange(of: page) { newPage in
                rememberAnchor(page: newPage, metrics: metrics)
            }
            .onAppear { clampPage(pages.count) }
            .onChange(of: entries.count) { _ in clampPage(self.pages(metrics).count) }
            .animation(HTMLAppMotion.fluid, value: entries.map(\.id))
        }
    }

    private func rememberAnchor(page: Int, metrics: Metrics) {
        let index = page * metrics.perPage
        anchorID = entries.indices.contains(index) ? entries[index].id : nil
    }

    private func restorePage(for metrics: Metrics) {
        guard let anchorID, let index = entries.firstIndex(where: { $0.id == anchorID }) else {
            clampPage(pages(metrics).count)
            return
        }
        page = index / metrics.perPage
    }

    private func clampPage(_ count: Int) {
        if page >= count { page = max(0, count - 1) }
    }

    @ViewBuilder
    private func cell(_ entry: LibraryDisplayItem, metrics: Metrics) -> some View {
        switch entry {
        case .folder(let folder):
            Button { openFolder(folder) } label: {
                VStack(spacing: 7) {
                    ZStack {
                        RoundedRectangle(cornerRadius: metrics.icon * 0.26, style: .continuous)
                            .fill(folderTintColor(folder.tintHex).opacity(0.13))
                        FolderGlyph(folder: folder, size: metrics.icon * 0.72)
                    }
                    .frame(width: metrics.icon, height: metrics.icon)
                    label(folder.name)
                }
                .frame(maxWidth: .infinity)
                .frame(height: metrics.cellHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(HTMLPressableButtonStyle(scale: 0.9))
            .contextMenu { folderMenu(folder) }
        case .app(let app):
            Button { openApp(app) } label: {
                VStack(spacing: 7) {
                    AppIconView(app: app, size: metrics.icon)
                        .shadow(color: Color.black.opacity(0.14), radius: 6, y: 3)
                        .overlay(alignment: .topTrailing) {
                            if app.isFavorite == true {
                                Image(systemName: "star.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.yellow)
                                    .padding(4)
                                    .background(.regularMaterial, in: Circle())
                                    .offset(x: 5, y: -5)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                    label(app.name)
                }
                .frame(maxWidth: .infinity)
                .frame(height: metrics.cellHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(HTMLPressableButtonStyle(scale: 0.9))
            .contextMenu { appMenu(app) }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.primary)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .frame(height: Self.labelHeight, alignment: .top)
    }
}

struct EmptyLibraryView: View {
    let add: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(.secondary)
                .htmlAppear()
            VStack(spacing: 8) {
                Text("No apps yet").font(.title2.bold()).multilineTextAlignment(.center)
                Text("Describe an idea and Forge builds it. You can also import HTML, save a website, or receive an app from someone nearby.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .htmlAppear(delay: 0.06)
            Button(action: add) {
                Label("Create an App", systemImage: "plus")
                    .font(.headline)
            }
            .htmlGlassButtonStyle(prominent: true)
            .controlSize(.large)
            .htmlAppear(delay: 0.12)
        }
        .frame(maxWidth: 460)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ContentUnavailableViewCompat: View {
    let title: String
    let systemImage: String
    let message: String
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: systemImage).font(.system(size: 46)).foregroundStyle(.secondary)
            Text(title).font(.title2.bold())
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(30)
    }
}



// The Library uses the same microphone face as saved apps and the editor.
private struct LibraryVoiceRequest: Identifiable {
    let id = UUID()
    let prompt: String
    let attachments: [ForgeAttachment]
    var contextAppID: String? = nil
}

private struct LibraryCreateMicrophone: View {
    let onPrompt: (String, [ForgeAttachment]) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var dictation = ForgeDictation()
    @State private var translation = CGSize.zero
    @State private var stretch = CGSize(width: 1, height: 1)
    @State private var armed = false
    @State private var awaitingTranscript = false
    @State private var transcriptReview: String?
    @State private var usedWhisper = false
    @State private var touched = false
    @State private var recordingTask: Task<Void, Never>?
    @State private var returnTask: Task<Void, Never>?
    @StateObject private var attachmentSelection = ForgeAttachmentSelection()

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ForgeAttachmentTargets(active: armed, microphoneTranslation: translation)
                ForgeEditMicrophoneFace(armed: armed, recording: dictation.recording)
                    .scaleEffect(x: stretch.width, y: stretch.height)
                    .offset(x: -24 + translation.width, y: 68 + translation.height)
                    .accessibilityLabel("Drag microphone inward, speak, then release to create an app")
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in
                            guard !awaitingTranscript, transcriptReview == nil, returnTask == nil,
                                  !dictation.testingMic, !dictation.finishingAppleSpeech else { return }
                            if !touched {
                                touched = true
                                HTMLAppOfflineSpeech.shared.preloadIfSelected()
                            }
                            translation = value.translation
                            let inside = isInside(translation, size: proxy.size)
                            if inside && !armed {
                                armed = true
                                if !dictation.appleSpeechActive {
                                    dictation.transcript = ""
                                    recordingTask = Task { await dictation.start(tapToStop: true) }
                                }
                            } else if !inside && armed {
                                armed = false
                                if !dictation.appleSpeechActive {
                                    recordingTask?.cancel()
                                    dictation.cancel()
                                }
                            }
                        }
                        .onEnded { value in
                            guard !awaitingTranscript, returnTask == nil else { return }
                            if armed, ForgeDictation.usesAlternative,
                               ForgeMicTestTarget.hit(value.translation, in: proxy.size) {
                                recordingTask?.cancel()
                                resetPosition()
                                dictation.testMicOnRelease()
                                return
                            }
                            if armed, let target = ForgeAttachmentTarget.hit(microphoneTranslation: value.translation, width: proxy.size.width) {
                                recordingTask?.cancel()
                                resetPosition()
                                dictation.release(transcribe: false) {
                                    Task { await attachmentSelection.open(target) }
                                }
                                return
                            }
                            touched = false
                            awaitingTranscript = armed && isInside(value.translation, size: proxy.size)
                            recordingTask?.cancel()
                            if awaitingTranscript {
                                let finishingLiveSpeech = dictation.appleSpeechActive
                                dictation.release {
                                    if finishingLiveSpeech { finishIfReady() }
                                }
                                usedWhisper = dictation.transcribingOffline
                            } else if dictation.appleSpeechActive {
                                dictation.release { dictation.cancel() }
                            } else { dictation.cancel() }
                            if reduceMotion {
                                resetPosition()
                                finishIfReady()
                                return
                            }
                            let horizontal = abs(translation.width) >= abs(translation.height)
                            withAnimation(.easeOut(duration: 0.07)) {
                                stretch = horizontal ? CGSize(width: 1.24, height: 0.86)
                                    : CGSize(width: 0.86, height: 1.24)
                            }
                            returnTask = Task { @MainActor in
                                do { try await Task.sleep(nanoseconds: 70_000_000) } catch { return }
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.68)) { resetPosition() }
                                do { try await Task.sleep(nanoseconds: 90_000_000) } catch { return }
                                returnTask = nil
                                finishIfReady()
                            }
                        })
            }
        }
        .forgeAttachments(attachmentSelection, dictation: dictation) { words, items in
            onPrompt(words, items)
        }
        .overlay(alignment: .top) {
            if (awaitingTranscript && (dictation.transcribingOffline || dictation.canRetryTranscription))
                || (armed && !dictation.recording) {
                VStack {
                    Text(dictation.status)
                    if dictation.canRetryTranscription {
                        Button("Retry transcription") { dictation.retryTranscription() }
                        Button("Cancel") {
                            awaitingTranscript = false
                            dictation.cancel()
                        }
                    }
                }
                .font(.footnote)
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding()
            }
        }
        .alert("Pause music before using the microphone", isPresented: $dictation.blockedByOtherAudio) {
            Button("OK", role: .cancel) { dictation.dismissAudioWarning() }
        }
        .forgeTranscriptReview($transcriptReview) { words, _ in
            onPrompt(words, attachmentSelection.items)
        }
        .onChange(of: dictation.transcribingOffline) { processing in
            if !processing { finishIfReady() }
        }
        .onDisappear {
            recordingTask?.cancel()
            returnTask?.cancel()
            returnTask = nil
            awaitingTranscript = false
            resetPosition()
            dictation.cancel()
        }
    }

    private func isInside(_ drag: CGSize, size: CGSize) -> Bool {
        let x = -24 + drag.width
        let y = 68 + drag.height
        return x >= 0 && y >= 0 && x + 63 <= size.width && y + 63 <= size.height
    }

    private func resetPosition() {
        armed = false
        translation = .zero
        stretch = CGSize(width: 1, height: 1)
    }

    private func finishIfReady() {
        guard awaitingTranscript, returnTask == nil, !dictation.transcribingOffline, !dictation.finishingAppleSpeech else { return }
        let words = dictation.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if words.isEmpty && dictation.canRetryTranscription { return }
        awaitingTranscript = false
        if !words.isEmpty {
            if usedWhisper { transcriptReview = words } else { onPrompt(words, attachmentSelection.items) }
        }
    }
}

