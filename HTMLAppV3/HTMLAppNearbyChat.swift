import Foundation
import MultipeerConnectivity
import CryptoKit
import UIKit

/// Foreground, user-approved, encrypted text sessions. Room codes are
/// discovery filters, not identity authentication; invitations require consent.
@MainActor
final class HTMLAppNearbyChat: NSObject, MCNearbyServiceBrowserDelegate, MCNearbyServiceAdvertiserDelegate, MCSessionDelegate {
    private var browser: MCNearbyServiceBrowser?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var session: MCSession?
    private var room = ""
    private var peers: [String: MCPeerID] = [:]
    private var pendingPeer: MCPeerID?
    private var pendingInvitation: ((Bool, MCSession?) -> Void)?
    private weak var invitationAlert: UIAlertController?
    var emit: (([String: Any]) -> Void)?
    var presenter: (() -> UIViewController?)?

    func start(room code: String, name: String) throws -> [String: Any] {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (6...64).contains(code.utf8.count), (1...48).contains(name.utf8.count),
              UIApplication.shared.applicationState == .active else {
            throw failure("Enter a shared room code (6–64 bytes) and display name (1–48 bytes) while the app is open.")
        }
        stop()
        room = SHA256.hash(data: Data(code.utf8)).map { String(format: "%02x", $0) }.joined()
        let local = MCPeerID(displayName: name)
        let connection = MCSession(peer: local, securityIdentity: nil, encryptionPreference: .required)
        connection.delegate = self
        session = connection
        let a = MCNearbyServiceAdvertiser(peer: local, discoveryInfo: ["room": room], serviceType: "htmlapp-chat")
        let b = MCNearbyServiceBrowser(peer: local, serviceType: "htmlapp-chat")
        a.delegate = self; b.delegate = self
        advertiser = a; browser = b
        a.startAdvertisingPeer(); b.startBrowsingForPeers()
        return status()
    }

    func status() -> [String: Any] {
        let connected = session?.connectedPeers ?? []
        let items: [[String: Any]] = peers.map { ["id": $0.key, "name": $0.value.displayName, "connected": connected.contains($0.value)] }
        return ["active": session != nil, "peers": items, "connected": !connected.isEmpty]
    }

    func connect(_ id: String) throws {
        guard let peer = peers[id], let browser, let session,
              pendingPeer == nil, pendingInvitation == nil, session.connectedPeers.isEmpty,
              UIApplication.shared.applicationState == .active else {
            throw failure("Select an available nearby peer while no connection is active.")
        }
        pendingPeer = peer
        browser.invitePeer(peer, to: session, withContext: Data(room.utf8), timeout: 20)
        expireInvitation(session: session, peer: peer)
    }

    func send(_ text: String) throws {
        let bytes = Data(text.utf8)
        guard !bytes.isEmpty, bytes.count <= 4096, let session,
              !session.connectedPeers.isEmpty, UIApplication.shared.applicationState == .active else {
            throw failure("Connect to a peer first and send a message of at most 4096 bytes.")
        }
        try session.send(bytes, toPeers: session.connectedPeers, with: .reliable)
    }

    func stop() {
        pendingInvitation?(false, nil); pendingInvitation = nil
        invitationAlert?.dismiss(animated: false); invitationAlert = nil
        advertiser?.stopAdvertisingPeer(); advertiser?.delegate = nil
        browser?.stopBrowsingForPeers(); browser?.delegate = nil
        session?.delegate = nil; session?.disconnect()
        advertiser = nil; browser = nil; session = nil
        peers.removeAll(); pendingPeer = nil; room = ""
    }

    private func failure(_ message: String) -> NSError {
        NSError(domain: "HTMLAppNearbyChat", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private func id(for peer: MCPeerID) -> String {
        if let id = peers.first(where: { $0.value == peer })?.key { return id }
        let id = UUID().uuidString; peers[id] = peer; return id
    }
    private func changed() { emit?(["type": "peers", "status": status()]) }
    private func expireInvitation(session: MCSession, peer: MCPeerID) {
        Task { [weak self, weak session] in
            try? await Task.sleep(nanoseconds: 21_000_000_000)
            guard let self, let session, self.session === session, self.pendingPeer == peer,
                  !session.connectedPeers.contains(peer) else { return }
            self.pendingPeer = nil
            self.emit?(["type": "error", "message": "Invitation expired. Try again."])
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor [weak self] in
            guard let self, self.browser === browser, info?["room"] == self.room, self.peers.count < 32 else { return }
            _ = self.id(for: peerID); self.changed()
        }
    }
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor [weak self] in
            guard let self, self.browser === browser, self.session?.connectedPeers.contains(peerID) != true else { return }
            self.peers = self.peers.filter { $0.value != peerID }; self.changed()
        }
    }
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.browser === browser else { return }
            self.stop(); self.emit?(["type": "error", "message": error.localizedDescription]); self.changed()
        }
    }
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.advertiser === advertiser else { return }
            self.stop(); self.emit?(["type": "error", "message": error.localizedDescription]); self.changed()
        }
    }
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor [weak self] in
            guard let self, self.advertiser === advertiser, let session = self.session,
                  session.connectedPeers.isEmpty, self.pendingPeer == nil, self.pendingInvitation == nil,
                  context == Data(self.room.utf8), UIApplication.shared.applicationState == .active,
                  let presenter = self.presenter?(), presenter.presentedViewController == nil else {
                invitationHandler(false, nil); return
            }
            self.pendingInvitation = invitationHandler
            let alert = UIAlertController(title: "Nearby chat request", message: "\(peerID.displayName) wants to connect to your current chat room. Accept only if you recognize this person.", preferredStyle: .alert)
            self.invitationAlert = alert
            alert.addAction(UIAlertAction(title: "Decline", style: .cancel) { [weak self] _ in
                self?.pendingInvitation?(false, nil); self?.pendingInvitation = nil
            })
            alert.addAction(UIAlertAction(title: "Connect", style: .default) { [weak self] _ in
                guard let self, self.session === session else { return }
                self.pendingPeer = peerID
                self.pendingInvitation?(true, session); self.pendingInvitation = nil
                self.expireInvitation(session: session, peer: peerID)
            })
            presenter.present(alert, animated: true)
            Task { [weak self, weak alert] in
                try? await Task.sleep(nanoseconds: 18_000_000_000)
                guard let self, let alert, self.invitationAlert === alert, self.pendingInvitation != nil else { return }
                self.pendingInvitation?(false, nil); self.pendingInvitation = nil
                alert.dismiss(animated: true)
            }
        }
    }
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor [weak self] in
            guard let self, self.session === session else { return }
            if state != .connecting { self.pendingPeer = nil }
            let id = self.id(for: peerID)
            let value = state == .connected ? "connected" : state == .connecting ? "connecting" : "disconnected"
            self.emit?(["type": "connection", "id": id, "name": peerID.displayName, "state": value]); self.changed()
        }
    }
    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard data.count <= 4096, let text = String(data: data, encoding: .utf8), !text.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self, self.session === session, session.connectedPeers.contains(peerID),
                  UIApplication.shared.applicationState == .active else { return }
            self.emit?(["type": "message", "id": self.id(for: peerID), "name": peerID.displayName, "text": text])
        }
    }
    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) { stream.close() }
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) { progress.cancel() }
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
