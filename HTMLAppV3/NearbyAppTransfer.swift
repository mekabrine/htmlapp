import ImageIO
import MultipeerConnectivity
import SwiftUI
import UIKit

struct NearbyDevice: Identifiable {
    let id: MCPeerID
    let name: String
    let isTablet: Bool
    let token: String
    var turn: UInt8
}

struct NearbyOffer: Identifiable {
    let id = UUID()
    let sender: String
    let names: [String]
    let preview: UIImage?
    /// Cross-device app identities. Lets the receiver offer to update apps it
    /// already has instead of installing duplicates. Empty from older senders.
    var lineageIDs: [String] = []

    var title: String { names.count == 1 ? names[0] : "\(names.count) apps" }
}

final class NearbyAppTransfer: NSObject, ObservableObject, MCSessionDelegate,
                               MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
    private static let service = "htmlapp-share"
    private static let offerHandshake = Data("HTMLAPP_OFFER_V2".utf8)
    private static let accepted = Data("HTMLAPP_ACCEPTED_V2".utf8)
    private static let declined = Data("HTMLAPP_DECLINED_V2".utf8)
    private static let importReceipt = Data("HTMLAPP_IMPORTED_V2".utf8)
    private static let archiveName = "HTMLApp.htmlapp.zip"
    private static let maxPreviewBytes = 150_000
    static let maximumArchiveBytes = 100_000_000

    private struct OfferPacket: Codable {
        let names: [String]
        let preview: Data?
        /// Added in 1.10: lineage IDs, parallel to `names`. Optional so older
        /// versions on either side keep working.
        var ids: [String]? = nil
    }

    @Published private(set) var devices: [NearbyDevice] = []
    @Published private(set) var offer: NearbyOffer?
    @Published private(set) var received: URL?
    @Published private(set) var acceptedByReceiver = false
    @Published private(set) var recipientConfirmed = false
    @Published private(set) var sendingBusy = false
    @Published private(set) var transferActive = false
    @Published var status = ""
    @Published var receiverScreenVisible = false
    @Published var isSaving = false
    /// 0...1 while app bytes are moving; nil otherwise.
    @Published private(set) var transferProgress: Double?
    /// The receiver chose "Update" for apps it already has.
    @Published private(set) var updateExistingOnImport = false
    private var progressObservation: NSKeyValueObservation?

    private let motion = NearbyDeviceOrientation()
    private let token = UUID().uuidString.lowercased()
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var session: MCSession?
    private var peer: MCPeerID?
    private var outgoingOffer: Data?
    private var outbound: URL?
    private var authorizedInbound = false
    private var incomingResource = false
    private let inboundLock = NSLock()
    private var inboundTicket: (session: MCSession, peer: MCPeerID, started: Bool)?
    private var libraryVisible = false

    /// The name from Settings › General › About › Name. iOS 16+ returns it
    /// thanks to the user-assigned-device-name entitlement; without it iOS
    /// returns a generic model name like "iPhone".
    static var systemDeviceName: String? {
        let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == UIDevice.current.model ? nil : name
    }

    static var usesSystemName: Bool {
        (UserDefaults.standard.string(forKey: "htmlapp.nearbyDeviceName") ?? "").isEmpty
    }

    static var displayName: String {
        migrateToSystemNameIfPossible()
        let alias = UserDefaults.standard.string(forKey: "htmlapp.nearbyDeviceName") ?? ""
        return clippedName(alias.isEmpty ? UIDevice.current.name : alias, maxBytes: 56, fallback: "Apple device")
    }

    /// Earlier versions asked people to type their device name because iOS
    /// only returned "iPhone". Once the real name is available, use it.
    private static func migrateToSystemNameIfPossible() {
        let key = "htmlapp.nearbyDeviceName.systemMigrated"
        guard !UserDefaults.standard.bool(forKey: key), systemDeviceName != nil else { return }
        UserDefaults.standard.set(true, forKey: key)
        UserDefaults.standard.removeObject(forKey: "htmlapp.nearbyDeviceName")
    }

    static func setDisplayName(_ name: String) {
        let clean = clippedName(name, maxBytes: 56, fallback: "")
        UserDefaults.standard.set(clean, forKey: "htmlapp.nearbyDeviceName")
    }

    private static func clippedName(_ name: String, maxBytes: Int, fallback: String) -> String {
        var value = ""
        for char in name.trimmingCharacters(in: .whitespacesAndNewlines)
            where char.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
            if value.utf8.count + String(char).utf8.count > maxBytes { break }
            value.append(char)
        }
        return value.isEmpty ? fallback : value
    }

    override init() {
        super.init()
        motion.onChange = { [weak self] in
            guard let self else { return }
            self.devices = self.devices.map { device in
                var updated = device
                updated.turn = self.motion.turns[device.token] ?? 0
                return updated
            }
        }
    }

    func setLibraryVisible(_ visible: Bool) {
        libraryVisible = visible
        if visible {
            startAdvertising()
        } else {
            stopAdvertising()
            if outgoingOffer == nil && received == nil { resetSession() }
        }
    }

    func restartDiscovery() {
        stopAdvertising()
        let wasBrowsing = browser != nil
        stopBrowsing()
        if wasBrowsing { startBrowsing() }
        else { startAdvertising() }
    }

    private func startAdvertising() {
        guard libraryVisible, browser == nil, advertiser == nil else { return }
        let local = MCPeerID(displayName: Self.displayName)
        let details = ["version": "2", "token": token, "type": UIDevice.current.userInterfaceIdiom == .pad ? "pad" : "phone"]
        let service = MCNearbyServiceAdvertiser(peer: local, discoveryInfo: details, serviceType: Self.service)
        advertiser = service
        service.delegate = self
        service.startAdvertisingPeer()
        motion.advertise(token: token)
    }

    private func stopAdvertising() {
        advertiser?.stopAdvertisingPeer()
        advertiser = nil
        motion.stopAdvertising()
    }

    func startBrowsing() {
        guard browser == nil else { return }
        resetSession()
        stopAdvertising()
        let service = MCNearbyServiceBrowser(peer: MCPeerID(displayName: Self.displayName), serviceType: Self.service)
        browser = service
        service.delegate = self
        service.startBrowsingForPeers()
        motion.browse()
        status = "Looking for nearby devices…"
    }

    private func stopBrowsing() {
        browser?.stopBrowsingForPeers()
        browser = nil
        motion.stopBrowsing()
        devices = []
    }

    func endSending() {
        stopBrowsing()
        resetSession()
        startAdvertising()
    }

    func invite(_ device: NearbyDevice, names: [String], lineageIDs: [String] = [], preview: Data?) {
        guard let browser, session == nil, devices.contains(where: { $0.id == device.id }) else {
            status = "That device is no longer nearby. Choose a device again."
            return
        }
        let packet = OfferPacket(names: names.prefix(30).map { Self.clippedName($0, maxBytes: 180, fallback: "HTML app") },
                                 preview: preview.flatMap { $0.count <= Self.maxPreviewBytes ? $0 : nil },
                                 ids: lineageIDs.isEmpty ? nil : Array(lineageIDs.prefix(30).map { String($0.prefix(80)) }))
        guard !packet.names.isEmpty, let bytes = try? JSONEncoder().encode(packet) else { return }
        let session = connect(local: browser.myPeerID, remote: device.id)
        outgoingOffer = bytes
        status = "Waiting for \(device.name) to respond…"
        browser.invitePeer(device.id, to: session, withContext: Self.offerHandshake, timeout: 20)
        expire(session, after: 60, message: "No response. You can choose the device again.") {
            !$0.acceptedByReceiver
        }
    }

    private func connect(local: MCPeerID, remote: MCPeerID) -> MCSession {
        let session = MCSession(peer: local, securityIdentity: nil, encryptionPreference: .required)
        self.session = session
        peer = remote
        session.delegate = self
        transferActive = true
        return session
    }

    private func expire(_ connection: MCSession, after seconds: Double, message: String, when shouldExpire: @escaping (NearbyAppTransfer) -> Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self, weak connection] in
            guard let self, let connection, self.session === connection, shouldExpire(self) else { return }
            self.resetSession()
            self.status = message
        }
    }

    private func resetSession(preserveReceipt: Bool = false) {
        let old = session
        session = nil
        setInboundTicket(nil)
        old?.disconnect()
        peer = nil
        offer = nil
        outgoingOffer = nil
        authorizedInbound = false
        incomingResource = false
        acceptedByReceiver = false
        if !preserveReceipt { recipientConfirmed = false }
        transferActive = false
        sendingBusy = false
        progressObservation = nil
        transferProgress = nil
        if let outbound { try? FileManager.default.removeItem(at: outbound) }
        outbound = nil
    }

    private func track(_ progress: Progress?) {
        progressObservation = nil
        guard let progress else { transferProgress = nil; return }
        transferProgress = 0
        progressObservation = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            DispatchQueue.main.async {
                guard let self, self.transferProgress != nil else { return }
                self.transferProgress = min(1, max(0, fraction))
            }
        }
    }

    func answer(_ accept: Bool, updateExisting: Bool = false) {
        guard offer != nil, let session, let peer else { return }
        offer = nil
        updateExistingOnImport = accept && updateExisting
        authorizedInbound = accept
        if accept { setInboundTicket((session, peer, false)) }
        do {
            try session.send(accept ? Self.accepted : Self.declined, toPeers: [peer], with: .reliable)
            status = accept ? "Receiving app…" : "Transfer declined."
            // Give the reliable response time to leave before disconnecting.
            if !accept {
                expire(session, after: 1, message: "Transfer declined.") { _ in true }
            } else {
                expire(session, after: 90, message: "The sender didn’t finish the transfer.") { !$0.incomingResource }
            }
        } catch {
            resetSession()
            status = "The sender disconnected."
        }
    }

    func send(_ url: URL) {
        guard let session, let peer, acceptedByReceiver, !sendingBusy else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        outbound = url
        sendingBusy = true
        status = "Sending app without saved data…"
        expire(session, after: 120, message: "The transfer timed out.") { $0.sendingBusy }
        let progress = session.sendResource(at: url, withName: Self.archiveName, toPeer: peer) { [weak self, weak session] error in
            DispatchQueue.main.async {
                guard let self, let session, self.session === session else { return }
                try? FileManager.default.removeItem(at: url)
                self.outbound = nil
                self.sendingBusy = false
                self.progressObservation = nil
                self.transferProgress = nil
                if self.recipientConfirmed { return }
                if let error {
                    self.resetSession()
                    self.status = "Transfer failed: \(error.localizedDescription)"
                } else {
                    self.status = "Sent. Waiting for the receiving device to save it…"
                    self.expire(session, after: 90, message: "The receiving device didn’t confirm saving.") { !$0.recipientConfirmed }
                }
            }
        }
        track(progress)
    }

    func failSending(_ message: String) {
        resetSession()
        status = message
    }

    func finishImport(success: Bool, message: String) {
        if success, let session, let peer {
            try? session.send(Self.importReceipt, toPeers: [peer], with: .reliable)
        }
        if let received { try? FileManager.default.removeItem(at: received) }
        received = nil
        isSaving = false
        updateExistingOnImport = false
        status = message
        UINotificationFeedbackGenerator().notificationOccurred(success ? .success : .error)
        if let session {
            expire(session, after: 1, message: message) { _ in true }
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        DispatchQueue.main.async {
            guard self.browser === browser, info?["version"] == "2",
                  let token = info?["token"], token != self.token,
                  UUID(uuidString: token) != nil else { return }
            let isTablet = info?["type"] == "pad"
            let device = NearbyDevice(id: peerID, name: peerID.displayName, isTablet: isTablet,
                                      token: token, turn: self.motion.turns[token] ?? 0)
            self.devices.removeAll { $0.id == peerID }
            self.devices.append(device)
            self.devices.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async {
            guard self.browser === browser else { return }
            self.devices.removeAll { $0.id == peerID }
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        DispatchQueue.main.async {
            guard self.browser === browser else { return }
            self.status = "Can’t find nearby devices. Check Local Network access in Settings."
        }
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        DispatchQueue.main.async {
            guard self.advertiser === advertiser, self.libraryVisible, self.session == nil,
                  context == Self.offerHandshake else { invitationHandler(false, nil); return }
            // Open only the encrypted control channel. App bytes are sent after Receive.
            let session = self.connect(local: advertiser.myPeerID, remote: peerID)
            invitationHandler(true, session)
            self.expire(session, after: 22, message: "The sender didn’t deliver a preview.") {
                $0.offer == nil && !$0.authorizedInbound
            }
        }
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        DispatchQueue.main.async {
            guard self.advertiser === advertiser else { return }
            self.status = "Nearby receiving is unavailable. Check Local Network access in Settings."
        }
    }

    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async {
            guard self.session === session, self.peer == peerID else { return }
            if state == .connected, let offer = self.outgoingOffer {
                do { try session.send(offer, toPeers: [peerID], with: .reliable) }
                catch { self.failSending("Couldn’t send the preview. Choose the device again.") }
            } else if state == .notConnected {
                if self.received != nil { return }
                self.resetSession(preserveReceipt: true)
                if !self.recipientConfirmed { self.status = "The device disconnected. You can try again." }
            }
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        DispatchQueue.main.async {
            guard self.session === session, self.peer == peerID else { return }
            if self.outgoingOffer != nil {
                switch data {
                case Self.accepted: self.acceptedByReceiver = true
                case Self.declined: self.failSending("\(peerID.displayName) declined the transfer.")
                case Self.importReceipt where self.acceptedByReceiver:
                    self.recipientConfirmed = true
                    self.status = "The other device saved your app!"
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                default: break
                }
                return
            }

            guard self.libraryVisible, self.offer == nil, !self.authorizedInbound,
                  data.count <= 210_000,
                  let packet = try? JSONDecoder().decode(OfferPacket.self, from: data),
                  (1...30).contains(packet.names.count) else { return }
            let names = packet.names.map { Self.clippedName($0, maxBytes: 180, fallback: "HTML app") }
            let ids = (packet.ids ?? []).prefix(30).filter { !$0.isEmpty && $0.count <= 80 }
            self.offer = NearbyOffer(sender: peerID.displayName, names: names, preview: Self.decodePreview(packet.preview),
                                     lineageIDs: Array(ids))
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self.expire(session, after: 50, message: "The nearby offer expired.") { $0.offer != nil }
        }
    }

    private static func decodePreview(_ data: Data?) -> UIImage? {
        guard let data, data.count <= maxPreviewBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let attributes = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = attributes[kCGImagePropertyPixelWidth] as? Int,
              let height = attributes[kCGImagePropertyPixelHeight] as? Int,
              (1...1_024).contains(width), (1...1_024).contains(height), abs(width - height) <= 2 else { return nil }
        return UIImage(data: data)
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {
        stream.close()
    }

    private func setInboundTicket(_ ticket: (session: MCSession, peer: MCPeerID, started: Bool)?) {
        inboundLock.lock()
        inboundTicket = ticket
        inboundLock.unlock()
    }

    private func claimInboundResource(session: MCSession, peer: MCPeerID, starting: Bool) -> Bool {
        inboundLock.lock()
        defer { inboundLock.unlock() }
        guard let ticket = inboundTicket, ticket.session === session,
              ticket.peer == peer, ticket.started != starting else { return false }
        inboundTicket = starting ? (session, peer, true) : nil
        return true
    }

    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {
        guard resourceName == Self.archiveName, progress.totalUnitCount <= Int64(Self.maximumArchiveBytes),
              claimInboundResource(session: session, peer: peerID, starting: true) else {
            progress.cancel()
            return
        }
        DispatchQueue.main.async {
            guard self.session === session, self.peer == peerID, self.authorizedInbound else { return }
            self.incomingResource = true
            self.status = "Receiving app…"
            self.track(progress)
            self.expire(session, after: 120, message: "The transfer timed out.") {
                $0.received == nil && $0.authorizedInbound
            }
        }
    }

    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
        guard resourceName == Self.archiveName,
              claimInboundResource(session: session, peer: peerID, starting: false) else { return }
        do {
            if let error { throw error }
            guard let localURL, let size = try localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  (1...Self.maximumArchiveBytes).contains(size) else { throw HTMLAppPackageError.invalidArchive }
            // Multipeer removes the supplied URL when this callback returns.
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent("Nearby-\(UUID().uuidString).zip")
            try FileManager.default.copyItem(at: localURL, to: destination)
            DispatchQueue.main.async {
                guard self.session === session, self.peer == peerID, self.authorizedInbound, self.received == nil else {
                    try? FileManager.default.removeItem(at: destination)
                    return
                }
                self.authorizedInbound = false
                self.progressObservation = nil
                self.transferProgress = nil
                self.received = destination
            }
        } catch {
            DispatchQueue.main.async {
                guard self.session === session else { return }
                self.resetSession()
                self.status = "Receive failed: \(error.localizedDescription)"
            }
        }
    }

}

private struct NearbyOfferPopup: View {
    let offer: NearbyOffer
    /// Names of apps on this device that the offer would update.
    let existingNames: [String]
    let answer: (Bool, Bool) -> Void
    @State private var shown = false

    private var updatesAll: Bool { !existingNames.isEmpty && existingNames.count == offer.names.count }

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(shown ? 0.45 : 0)).ignoresSafeArea()
                .onTapGesture {}
            CompatViewThatFits(in: .vertical) {
                card
            } compact: {
                ScrollView { card }
            }
            .frame(maxWidth: 420)
            .padding(20)
            .scaleEffect(shown ? 1 : 0.88)
            .opacity(shown ? 1 : 0)
        }
        .accessibilityElement(children: .contain)
        .onAppear {
            withAnimation(HTMLAppMotion.reduceMotion ? nil : HTMLAppMotion.bouncy) { shown = true }
        }
    }

    private func respond(_ accept: Bool, update: Bool) {
        withAnimation(HTMLAppMotion.reduceMotion ? nil : HTMLAppMotion.snappy) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + (HTMLAppMotion.reduceMotion ? 0 : 0.18)) {
            answer(accept, update)
        }
    }

    private var card: some View {
        VStack(spacing: 16) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image = offer.preview {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .accessibilityLabel("Preview of \(offer.title)")
                    } else {
                        // Senders older than 1.10 may not include a picture.
                        Image(systemName: "app.dashed")
                            .font(.system(size: 44, weight: .light))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.secondary.opacity(0.08))
                    }
                }
                .frame(maxWidth: 260)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1))
                if !existingNames.isEmpty {
                    Label("Update", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .htmlGlassCapsule()
                        .padding(10)
                        .accessibilityHidden(true)
                }
            }
            VStack(spacing: 6) {
                Text(offer.sender.uppercased())
                    .kerning(0.6)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Text(headline)
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                if offer.names.count > 1 {
                    Text(offer.names.joined(separator: ", "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.center)
                }
            }
            if !existingNames.isEmpty {
                Label(updatesAll
                      ? "You already have \(existingNames.count == 1 ? "this app" : "these apps"). Updating keeps your data, folder and permissions."
                      : "\(existingNames.count) of these apps are already in your Library.",
                      systemImage: "info.circle")
                    .font(.footnote)
                    .multilineTextAlignment(.leading)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.secondary)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            VStack(spacing: 10) {
                if !existingNames.isEmpty {
                    Button { respond(true, update: true) } label: {
                        Label(updatesAll ? "Update" : "Update & Add New", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .htmlGlassButtonStyle(prominent: true)
                    Button { respond(true, update: false) } label: {
                        Label("Install as a Copy", systemImage: "plus.square.on.square")
                            .frame(maxWidth: .infinity)
                    }
                    .htmlGlassButtonStyle()
                } else {
                    Button { respond(true, update: false) } label: {
                        Label("Receive", systemImage: "arrow.down.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .htmlGlassButtonStyle(prominent: true)
                }
                Button("Decline", role: .cancel) { respond(false, update: false) }
                    .font(.subheadline.weight(.medium))
                    .padding(.top, 2)
            }
            .controlSize(.large)
            Text("Only receive apps from devices you recognize. Saved data is never sent.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(22)
        .htmlGlassCard(cornerRadius: 30)
    }

    private var headline: String {
        if updatesAll {
            return existingNames.count == 1 ? "Update \(existingNames[0])?" : "Update \(existingNames.count) apps?"
        }
        return "Wants to send you \(offer.title)"
    }
}

struct NearbyLibraryReceiver: ViewModifier {
    @ObservedObject var transfer: NearbyAppTransfer
    let enabled: Bool
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(transfer.offer != nil && !transfer.receiverScreenVisible)
            .task(id: enabled && scenePhase != .background) {
                transfer.setLibraryVisible(enabled && scenePhase != .background)
            }
            .overlay {
                if let offer = transfer.offer, !transfer.receiverScreenVisible {
                    NearbyOfferPopup(offer: offer,
                                     existingNames: store.existingApps(matchingLineage: offer.lineageIDs).values.map(\.name).sorted(),
                                     answer: { accept, update in transfer.answer(accept, updateExisting: update) })
                }
            }
            .overlay(alignment: .top) {
                if let progress = transfer.transferProgress, !transfer.receiverScreenVisible {
                    NearbyProgressPill(title: "Receiving", progress: progress)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(HTMLAppMotion.fluid, value: transfer.transferProgress != nil)
            .onChange(of: transfer.received) { url in
                guard let url, !transfer.isSaving else { return }
                transfer.isSaving = true
                let update = transfer.updateExistingOnImport
                Task { @MainActor in
                    do {
                        let result = try store.importPortablePackage(from: url, replaceExisting: false,
                                                                     includePersonalData: false,
                                                                     updateMatchingApps: update)
                        let message = result.updated > 0 && result.installed == 0
                            ? "Updated in your Library!" : "App saved to Library!"
                        transfer.finishImport(success: true, message: message)
                    } catch {
                        let message = "Couldn’t save the received app: \(error.localizedDescription)"
                        transfer.finishImport(success: false, message: message)
                        if !transfer.receiverScreenVisible { store.errorMessage = message }
                    }
                }
            }
    }
}

/// Compact glass progress capsule for app bytes moving between devices.
struct NearbyProgressPill: View {
    let title: String
    let progress: Double

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .foregroundStyle(.tint)
            Text(title).font(.subheadline.weight(.semibold))
            ProgressView(value: progress)
                .frame(width: 90)
            Text("\(Int((progress * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .compatNumericTransition()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .htmlGlassCapsule()
        .animation(HTMLAppMotion.snappy, value: progress)
        .accessibilityElement(children: .combine)
    }
}

/// Animated "looking for devices" radar.
private struct NearbyRadar: View {
    @State private var expand = false

    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { ring in
                Circle()
                    .stroke(Color.accentColor.opacity(0.25), lineWidth: 1)
                    .scaleEffect(expand ? 1 : 0.2)
                    .opacity(expand ? 0 : 0.9)
                    .animation(.easeOut(duration: 2.4).repeatForever(autoreverses: false).delay(Double(ring) * 0.8),
                               value: expand)
            }
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .background(Circle().fill(Color.accentColor))
        }
        .frame(width: 150, height: 150)
        .onAppear {
            guard !HTMLAppMotion.reduceMotion else { return }
            expand = true
        }
        .accessibilityHidden(true)
    }
}

struct NearbyAppTransferView: View {
    let appIDs: Set<String>
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var transfer: NearbyAppTransfer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var chosenDevice: NearbyDevice?
    @State private var editingName = false
    @State private var deviceName = ""
    @State private var previewApps: [SavedHTMLApp] = []
    @State private var sentAppIDs = Set<String>()
    @State private var sentPreview: UIImage?
    @State private var previewTask: Task<Void, Never>?

    private var sending: Bool { !appIDs.isEmpty }

    var body: some View {
        List {
            if sending {
                senderContent
            } else {
                Section {
                    VStack(spacing: 12) {
                        NearbyRadar()
                        Text("Ready to receive").font(.headline)
                        Text("Keep HTMLApp open. Offers from nearby devices appear here and in the Library. If you already have an app, you can update it instead of getting a copy.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        if transfer.isSaving { ProgressView("Saving to your Library…") }
                        if let progress = transfer.transferProgress {
                            NearbyProgressPill(title: "Receiving", progress: progress)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
            }
            if !transfer.status.isEmpty {
                Section {
                    Label(transfer.status, systemImage: statusSymbol)
                        .foregroundStyle(.secondary)
                        .id(transfer.status)
                        .transition(.opacity)
                }
            }
            Section {
                Button {
                    deviceName = NearbyAppTransfer.usesSystemName ? "" : NearbyAppTransfer.displayName
                    editingName = true
                } label: {
                    CompatLabeledContent("Your device name", value: NearbyAppTransfer.displayName)
                }
                .disabled(transfer.transferActive || chosenDevice != nil)
            } footer: {
                if NearbyAppTransfer.usesSystemName && NearbyAppTransfer.systemDeviceName != nil {
                    Text("Uses the name from Settings › General › About › Name. Tap to use a different name just for Nearby Transfer.")
                } else if NearbyAppTransfer.usesSystemName {
                    Text("iOS only shared a generic name. Tap to enter the name from Settings › General › About › Name.")
                } else {
                    Text("A custom name for Nearby Transfer. Clear it to use the name from Settings.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .animation(HTMLAppMotion.fluid, value: transfer.devices.map(\.token))
        .animation(HTMLAppMotion.fluid, value: transfer.status)
        .animation(HTMLAppMotion.fluid, value: transfer.transferProgress != nil)
        .navigationTitle(sending ? "Send Nearby" : "Nearby Transfer")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Nearby device name", isPresented: $editingName) {
            TextField("Device name", text: $deviceName)
            Button("Save") {
                NearbyAppTransfer.setDisplayName(deviceName)
                transfer.restartDiscovery()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Leave it blank to use the name from Settings › General › About.")
        }
        .accessibilityHidden(!sending && transfer.offer != nil)
        .overlay {
            if !sending, let offer = transfer.offer {
                NearbyOfferPopup(offer: offer,
                                 existingNames: store.existingApps(matchingLineage: offer.lineageIDs).values.map(\.name).sorted(),
                                 answer: { accept, update in transfer.answer(accept, updateExisting: update) })
            }
        }
        .onAppear {
            transfer.receiverScreenVisible = !sending
            if sending { transfer.startBrowsing() }
        }
        .onChange(of: scenePhase) { phase in
            guard sending else { return }
            if phase == .background {
                previewTask?.cancel()
                chosenDevice = nil
                transfer.endSending()
            } else if phase == .active {
                transfer.startBrowsing()
            }
        }
        .onDisappear {
            previewTask?.cancel()
            previewTask = nil
            transfer.receiverScreenVisible = false
            if sending { transfer.endSending() }
        }
        .onChange(of: transfer.acceptedByReceiver) { accepted in
            if accepted && sending { sendSelectedApps() }
        }
        .onChange(of: transfer.recipientConfirmed) { confirmed in
            guard confirmed, sending else { return }
            for appID in sentAppIDs {
                ForgeConversationLog.append(appID, kind: "share", text: "Nearby recipient confirmed importing this app.")
            }
            // Let the success state register before closing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { dismiss() }
        }
    }

    private var statusSymbol: String {
        if transfer.recipientConfirmed { return "checkmark.circle.fill" }
        if transfer.status.lowercased().contains("fail") || transfer.status.lowercased().contains("declined") { return "exclamationmark.triangle" }
        return "info.circle"
    }

    @ViewBuilder
    private var senderContent: some View {
        Section {
            if !previewApps.isEmpty || !appIDs.isEmpty {
                let apps = store.orderedApps.filter { appIDs.contains($0.id) }
                HStack(spacing: -10) {
                    ForEach(apps.prefix(5)) { app in
                        AppIconView(app: app, size: 44)
                            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color(uiColor: .systemBackground), lineWidth: 2))
                    }
                    Spacer(minLength: 16)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(apps.count == 1 ? apps.first?.name ?? "" : "\(apps.count) apps").font(.headline).lineLimit(1)
                        Text("Code and icon only — no saved data").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        Section {
            if transfer.devices.isEmpty {
                VStack(spacing: 10) {
                    NearbyRadar()
                    Text("Looking for nearby devices…").font(.subheadline.weight(.medium))
                    Text("On the other device, open HTMLApp. Its Library is ready to receive.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            ForEach(transfer.devices) { device in
                Button {
                    prepareOffer(for: device)
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: device.isTablet ? "ipad" : "iphone")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.white)
                            .rotationEffect(.degrees(Double(device.turn) * 90))
                            .animation(reduceMotion ? nil : HTMLAppMotion.bouncy, value: device.turn)
                            .frame(width: 44, height: 44)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .accessibilityLabel(device.isTablet ? "iPad" : "iPhone")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).foregroundStyle(.primary)
                            Text(chosenDevice?.id == device.id ? "Preparing…" : "Tap to send")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if chosenDevice?.id == device.id { ProgressView() }
                        else { Image(systemName: "paperplane.fill").foregroundStyle(.tint) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(HTMLPressableButtonStyle(scale: 0.97))
                .disabled(chosenDevice != nil || transfer.transferActive)
                .transition(.htmlRise)
            }
        } header: {
            Text("Devices with HTMLApp open")
        } footer: {
            Text("The other device sees a preview and chooses to receive it — or to update its copy if it already has this app.")
        }

        if let device = chosenDevice {
            Section {
                HStack(spacing: 14) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Rendering a preview").font(.subheadline.weight(.semibold))
                        Text("\(device.name) will see it before accepting.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            .transition(.htmlRise)
        } else if transfer.transferActive {
            Section {
                if let sentPreview {
                    HStack(spacing: 14) {
                        Image(uiImage: sentPreview)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 1))
                            .accessibilityLabel("Preview sent with the offer")
                        Text("The other device sees this preview before it accepts.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let progress = transfer.transferProgress {
                    NearbyProgressPill(title: "Sending", progress: progress)
                        .frame(maxWidth: .infinity)
                } else if transfer.recipientConfirmed {
                    Label("Delivered", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    ProgressView(transfer.sendingBusy ? "Sending app…" : "Waiting for the receiving device…")
                }
            }
        }
    }

    private func prepareOffer(for device: NearbyDevice) {
        guard chosenDevice == nil, !transfer.transferActive else { return }
        let apps = store.orderedApps.filter { appIDs.contains($0.id) }
        guard !apps.isEmpty, apps.count <= 30 else {
            transfer.status = apps.isEmpty ? "These apps are no longer in your Library." : "Select 30 apps or fewer to send together."
            return
        }
        UISelectionFeedbackGenerator().selectionChanged()
        previewApps = apps
        sentPreview = nil
        withAnimation(HTMLAppMotion.fluid) { chosenDevice = device }
        // Always render the apps' home screens and send that picture with
        // the offer, so the receiver knows what they're accepting.
        previewTask?.cancel()
        previewTask = Task { @MainActor in
            let data = await NearbyPreviewImage.make(for: apps)
            guard !Task.isCancelled, chosenDevice?.id == device.id else { return }
            sentPreview = UIImage(data: data)
            withAnimation(HTMLAppMotion.fluid) { chosenDevice = nil }
            transfer.invite(device, names: apps.map(\.name),
                            lineageIDs: apps.map(\.lineageID), preview: data)
        }
    }

    private func sendSelectedApps() {
        let reviewed = previewApps
        let reviewedIDs = Set(reviewed.map(\.id))
        guard !reviewedIDs.isEmpty,
              reviewed.allSatisfy({ reviewedApp in
                store.apps.contains { $0.id == reviewedApp.id && $0.updatedAt == reviewedApp.updatedAt &&
                        $0.name == reviewedApp.name && $0.html == reviewedApp.html }
              }) else {
            transfer.failSending("An app changed after its preview was made. Choose the device to create a new offer.")
            return
        }
        do {
            let url = try store.createNearbyPackage(appIDs: reviewedIDs)
            let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let size, (1...NearbyAppTransfer.maximumArchiveBytes).contains(size) else {
                try? FileManager.default.removeItem(at: url)
                transfer.failSending("The package is unavailable or exceeds the 100 MB transfer limit.")
                return
            }
            sentAppIDs = reviewedIDs
            transfer.send(url)
        } catch {
            transfer.failSending("Couldn’t prepare the apps: \(error.localizedDescription)")
        }
    }
}
