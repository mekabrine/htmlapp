# Nearby text chat (HTMLApp 1.9.38)

Forge uses the new native nearby bridge for real foreground peer messaging. The bridge uses Apple's MultipeerConnectivity, with encryption required; iOS selects the underlying transport (which may include peer-to-peer Wi-Fi or Bluetooth). It does not promise Bluetooth-only connectivity or suspended-app delivery.

Both users open a compatible saved app, enter the same shared room code (6–64 UTF-8 bytes), and choose display names. Start discovery from a user action after approving Local Network. Select a discovered peer to invite; the recipient must approve the native connection alert. A room code is a discovery filter, not authenticated identity. Verify the other person's identity out of band where needed.

```js
const nearby = HTMLAppNative.nearby;
const unsubscribe = nearby.onEvent(event => {
  // peers: event.status; connection: event.state; message: event.text; error: event.message
  // Render peer names and messages as text, not HTML.
});
await nearby.start(roomCode, displayName);
const state = await nearby.status();
// From a user-selected peer action:
await nearby.connect(selectedPeerID);
// Only after the connected event:
await nearby.send(messageText);
// When finished:
await nearby.stop();
unsubscribe();
```

Status returns {active, connected, peers:[{id,name,connected}]}. Invitations can time out. Text messages are limited to 4096 UTF-8 bytes. A successful send means the local transport accepted the message, not that the recipient read it. No server or account is required. File transfer and group chat are not supported by this bridge. Discovery and sessions stop when the host backgrounds or the WebView navigates; refresh status and reconnect on return.

## Manual device checks (not yet executed)

- On two physical iOS devices, install the same compatible chat app; test discovery, matching and nonmatching room codes, accept/decline, bidirectional text, disconnect, background/foreground, denied Local Network permission and retry.
- Open a saved app, enter form data, background it and induce WebKit process eviction; verify that the canonical app reloads without stale native tabs and that available form/scroll state is restored.
- Generate and edit with a configured UI specialist; test Yes, No, timeout, cancellation, provider failure and verification rollback.
- Test backup roundtrip with SQLite and key-value data, unreadable storage, write failure and failed restoration.
