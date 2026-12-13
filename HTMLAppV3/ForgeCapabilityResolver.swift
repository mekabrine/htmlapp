import Foundation

/// Deterministic, bounded capability inference for terse Forge instructions.
/// These are *research candidates*, not authorization or fabricated support.
struct ForgeCapabilityPlan {
    let nativeMethods: [String]
    let browserCapabilities: [String]
    let permissions: [String]
    let constraints: [String]

    var researchQueries: [String] { nativeMethods }

    var implementationBrief: String {
        """
        NATIVE API CANDIDATES (verify against the installed bridge registry):
        \(nativeMethods.joined(separator: ", "))
        BROWSER CAPABILITIES:
        \(browserCapabilities.joined(separator: ", "))
        POSSIBLE SAVED-APP PERMISSIONS (request only after user gesture):
        \(permissions.joined(separator: ", "))
        KNOWN IMPLEMENTATION CONSTRAINTS:
        \(constraints.joined(separator: " | "))
        """
    }

    static func requiresBackend(request: String, html: String) -> Bool {
        guard HTMLAppBackendFeature.enabled else { return false }
        let content = html.lowercased()
        if content.contains("htmlapp-backend") || content.contains("backend.request") ||
            content.contains("backend.subscribe") || content.contains("backend?.request") { return true }
        let text = request.lowercased()
        if ["bluetooth", "nearby", "close by", "peer-to-peer"].contains(where: text.contains) &&
            ["chat", "message", "talk", "multiplayer"].contains(where: text.contains) &&
            !["cloud", "server", "internet"].contains(where: text.contains) { return false }
        if ["local only", "local-only", "offline only", "offline-only", "no backend", "without a backend"].contains(where: text.contains) { return false }
        if ["backend", "webhook", "cloud storage", "cloud text", "cloud sync", "server-side", "server side", "api endpoint", "shared chat", "encrypted chat", "multi-user", "multiplayer"].contains(where: text.contains) { return true }
        if text.contains("cloud") && ["storage", "text", "sync", "save", "notes"].contains(where: text.contains) { return true }
        if text.contains("shared") && ["list", "notes", "storage", "messages", "data"].contains(where: text.contains) { return true }
        if text.contains("api") && ["send", "receive", "phone", "message", "store", "upload"].contains(where: text.contains) { return true }
        return text.contains("chat") && ["friends", "family", "other people", "each other"].contains(where: text.contains)
    }

    static func infer(_ request: String) -> ForgeCapabilityPlan {
        let lower = request.lowercased()
        // Remove harmless articles so short prompts like "scan a receipt"
        // and "scan receipt" resolve to the same capability plan.
        let normalized = lower.replacingOccurrences(
            of: #"\b(a|an|the|my|some)\s+"#,
            with: "",
            options: .regularExpression
        )
        func mentions(_ words: [String]) -> Bool {
            words.contains { lower.contains($0) || normalized.contains($0) }
        }
        var methods = [String]()
        var browsers = [String]()
        var constraints = [String]()

        if mentions(["camera", "take photo", "photo capture", "snap picture"]) &&
            !mentions(["video record", "record video"]) {
            methods.append("camera.capturePhoto")
        }
        if mentions(["record video", "video recording", "film a video", "video capture",
                     "capture video", "shoot video"]) {
            methods.append("video.capture")
            constraints.append("Video capture needs Camera and Microphone consent and remains foreground-only")
        }
        if mentions(["voice memo", "voice note", "record audio", "audio recorder",
                     "record sound", "microphone recording", "audio clip"]) {
            methods += ["audio.record", "audio.stopRecording", "audio.play", "audio.levels"]
            constraints.append("Audio recording and playback use app-scoped M4A files; background recording is not guaranteed")
        }
        if mentions(["color picker", "choose color", "pick a color", "select a colour"]) {
            methods.append("ui.colorPicker")
        }
        if mentions(["scan document", "scan receipt", "document scan", "receipt scanner"]) {
            methods += ["documents.scan", "vision.recognizeText"]
            constraints.append("Document scanning is user-triggered and uses the camera")
        }
        if mentions(["scan qr", "qr code", "barcode"]) {
            methods += ["vision.scanCodes"]
        }
        if mentions(["recognize text", "ocr", "text from image"]) {
            methods += ["vision.recognizeText"]
        }
        let nearbyChat = mentions(["bluetooth", "nearby", "close by", "peer-to-peer", "local network"]) &&
            mentions(["chat", "message", "talk", "multiplayer"])
        if nearbyChat {
            methods += ["nearby.start", "nearby.status", "nearby.connect", "nearby.send", "nearby.stop"]
            constraints.append("For real nearby text messaging use the native nearby transport, not accessory BLE scans. Both users enter a shared room code and choose a peer; receiver approves natively. Foreground only, encrypted Apple nearby networking, no guaranteed Bluetooth-only transport or background delivery.")
        } else if mentions(["bluetooth", "gatt", "nearby sensor"]) ||
            lower.range(of: #"\bble\b"#, options: .regularExpression) != nil {
            methods.append("bluetooth.scan")
            if mentions(["read characteristic", "gatt", "ble data", "sensor reading",
                         "notify", "subscribe", "peripheral"]) {
                methods += ["bluetooth.gattRead", "bluetooth.gattSubscribe", "bluetooth.gattStop"]
            }
            constraints.append("Bluetooth requires scanned BLE devices; no arbitrary Classic Bluetooth or background scanning")
        }
        if mentions(["geocode", "find address", "search address", "address lookup",
                     "place to coordinates", "place search"]) {
            methods.append("location.geocode")
            constraints.append("Forward geocoding uses Apple's service, not device GPS; addresses may be approximate")
        }
        if mentions(["distance between", "great circle", "distance calculator",
                     "coordinate distance", "as crow flies"]) {
            methods.append("location.distance")
            constraints.append("Distance between supplied coordinates is an offline straight-line estimate, not route length")
        }
        if mentions(["offline status", "network status", "connectivity",
                     "wifi or cellular", "online or offline", "connection state"]) {
            methods.append("network.status")
            constraints.append("A satisfied network path does not prove that a particular endpoint is reachable")
        }
        if ForgeCurrentPlace.query(in: request) != nil {
            methods.append("map.nearbyPlaces")
            browsers.append("navigator.geolocation (foreground, permission-gated)")
            constraints.append("Resolve current venue from fresh GPS and ask the user to confirm the candidate before saving it; typing is a fallback.")
        }
        if ForgeCurrentPlace.requestsWalkingRoute(request) {
            methods += ["map.walkingRoute", "map.embed", "externalApps.maps"]
            browsers.append("navigator.geolocation (foreground, permission-gated)")
            constraints.append("Keep requested route details in the app. Show real walking steps, routed distance and ETA; Apple Maps walking handoff is a fallback.")
        }
        if ForgeCurrentPlace.requestsNearbyDiscovery(request) {
            methods.append("map.nearbyPlaces")
            browsers.append("navigator.geolocation (foreground, permission-gated)")
            constraints.append("Use one nearby query per requested category and label search coverage. Keep a confirmed school fixed as the search center.")
        }
        if ForgeCurrentPlace.requestsDrivingETA(request) {
            methods.append("map.drivingETA")
            constraints.append("Use Apple Maps for estimated driving time; refresh on movement in the foreground without re-resolving the destination.")
        }
        if mentions(["location", "gps", "track route", "speedometer", "where am i",
                     "how far", "nearby", "geofence"]) {
            browsers.append("navigator.geolocation (foreground, permission-gated)")
            constraints.append("Only foreground GPS is generally available; no unrestricted background tracking")
            if mentions(["street", "address", "reverse geocod", "geocod"]) {
                methods.append("location.reverseGeocode")
            }
            if mentions(["speed limit", "posted speed"]) {
                methods.append("location.roadSpeedLimit")
                constraints.append("Mapped road limits can be unknown or inaccurate; never infer posted limits")
            }
        }
        if mentions(["map", "directions", "open in maps", "navigate to"]) {
            methods.append("externalApps.maps")
        }
        if mentions(["apple reminders", "ios reminders", "reminders list",
                     "reminder tasks", "reminders app"]) {
            methods += ["reminders.list", "reminders.create", "reminders.update"]
        } else if mentions(["remind me", "reminder", "notification", "alert me later",
                            "notify me"]) {
            methods += ["notifications.schedule", "notifications.cancel"]
            constraints.append("Schedule a native notification; do not depend on JS timers while backgrounded")
        }
        if mentions(["calendar", "schedule event", "appointment"]) {
            methods += ["calendar.events", "calendar.createEvent"]
        }
        if mentions(["healthkit", "apple health", "step count", "heart health",
                     "health data"]) {
            methods += ["health.available", "health.today"]
            constraints.append("HealthKit access is read-only and data-type-specific")
        }
        if mentions(["nfc", "ndef", "scan tag"]) {
            methods += ["nfc.available", "nfc.readNDEF"]
            if mentions(["write tag", "write nfc", "encode tag"]) { methods.append("nfc.writeText") }
        }
        if mentions(["contact picker", "choose contact", "pick contact"]) {
            methods.append("contacts.pick")
        } else if mentions(["contact list", "address book", "all contacts"]) {
            methods.append("contacts.list")
        }
        if mentions(["home screen widget", "widget", "lock screen widget"]) {
            methods += ["widgets.configure", "widgets.reload"]
            constraints.append("WidgetKit definitions require provisioned extension; widgets do not run HTML")
        }
        if mentions(["live activity", "dynamic island"]) {
            methods += ["liveActivities.start", "liveActivities.update", "liveActivities.end"]
            constraints.append("Live Activities require iOS 16.2+ and enabled system authorization")
        }
        if mentions(["shortcut", "siri", "action button"]) {
            methods.append("shortcuts.consumeAction")
            constraints.append("Generated apps can handle host-routed actions; they cannot install arbitrary App Intents")
        }
        if mentions(["spotlight", "system search"]) {
            methods += ["spotlight.enable", "spotlight.index"]
        }
        if mentions(["native api", "rest api", "http api", "api endpoint",
                     "fetch json", "connect to server"]) {
            methods.append("network.request")
            constraints.append("Native networking needs per-app consent and approval of each public HTTPS domain")
        }
        if mentions(["transcrib", "speech to text", "dictation", "voice recognition"]) {
            methods += ["speech.recognize", "speech.stopRecognizing"]
        }
        if mentions(["text to speech", "read aloud", "speak text"]) {
            methods += ["speech.speak", "speech.stop"]
        }
        if mentions(["local ai", "on-device ai", "apple intelligence"]) {
            methods += ["ai.localAvailable", "ai.localComplete"]
            constraints.append("On-device AI is hardware/iOS-dependent and may not be available")
        } else if mentions(["ai chat", "ai assistant", "generate with ai", "chatbot"]) {
            methods += ["ai.available", "ai.complete"]
            constraints.append("Cloud AI uses the user's configured provider and may transmit content")
        }
        if mentions(["background refresh", "scheduled background fetch"]) {
            methods.append("background.configure")
            constraints.append("iOS schedules BGAppRefresh opportunistically; no continuous JS execution")
        }
        if mentions(["save data", "persistent", "database", "history", "track entries",
                     "notes", "journal"]) {
            methods += ["db.put", "db.query", "db.get"]
            browsers.append("HTMLAppData.collection (when supported)")
            constraints.append("Preserve collection IDs and use idempotent migrations for schema changes")
        }
        if mentions(["export", "share file", "share recording", "backup"]) {
            methods.append("share.present")
        }

        if Self.requiresBackend(request: request, html: "") {
            methods += ["backend.status", "backend.request"]
            constraints.append("Managed runtime v2 supports generated Python, persistent SQLite and custom routes. Include the full source/manifest bundle and matching frontend; do not substitute a local-only demo.")
            if mentions(["push", "notification", "phone message"]) { methods += ["notifications.schedule"]
                constraints.append("APNs is unavailable on this deployment. Use foreground polling and local alerts; suspended-app instant remote delivery is not supported.") }
        }
        methods = Array(Set(methods)).sorted()
        browsers = Array(Set(browsers)).sorted()
        constraints = Array(Set(constraints)).sorted()
        let permissions = Array(Set(methods.compactMap {
            ForgeAppManifest.permissionName($0)
        } + (methods.contains("video.capture") ? ["microphone"] : []))).sorted()
        return ForgeCapabilityPlan(nativeMethods: methods,
                                   browserCapabilities: browsers,
                                   permissions: permissions, constraints: constraints)
    }
}

/// Identifies requests that use the device's current venue as an input.
enum ForgeCurrentPlace {
    static func query(in request: String) -> String? {
        let text = request.lowercased().replacingOccurrences(of: "’", with: "'")
        for (category, clues) in [
            ("school", ["school", "campus", "university"]),
            ("hotel", ["hotel", "motel", "resort"]),
            ("restaurant", ["restaurant", "diner", "bistro"]),
            ("cafe", ["cafe", "café", "coffee shop"]),
            ("store", ["store", "supermarket", "grocery store"])
        ] {
            for clue in clues {
                let before = ["this ", "current ", "i'm at a ", "i am at a ", "i'm at the ",
                              "i am at the ", "staying at a ", "staying at the "]
                let after = [" i'm at", " im at", " i am at", " i'm staying", " i am staying",
                             " we're at", " we are at", " i'm in", " i am in"]
                if before.contains(where: { text.contains($0 + clue) }) ||
                    after.contains(where: { text.contains(clue + $0) }) {
                    return category
                }
            }
        }
        return nil
    }

    static func requestsNearbyDiscovery(_ request: String) -> Bool {
        let text = request.lowercased()
        let local = ["nearby", "around", "near ", "nearest", "closest"].contains(where: text.contains)
        return local && ["gas station", "fast food", "restaurant", "shop", "store", "places", "point of interest"].contains(where: text.contains)
    }

    static func requestsWalkingRoute(_ request: String) -> Bool {
        let text = request.lowercased()
        return ["walking", "on foot", "pedestrian"].contains(where: text.contains) &&
            ["direction", "route", "distance", "miles", "minutes", "time"].contains(where: text.contains)
    }

    static func needsExternalResearch(query: String, for request: String) -> Bool {
        let text = query.lowercased()
        if requestsNearbyDiscovery(request) &&
            ["nearby", "points of interest", "places api"].contains(where: text.contains) { return false }
        if requestsWalkingRoute(request) &&
            ["walking route", "walking direction", "pedestrian rout"].contains(where: text.contains) { return false }
        return true
    }

    static func requestsDrivingETA(_ request: String) -> Bool {
        let text = request.lowercased()
        return ["drive time", "driving time", "driving eta", "drive back", "drive to",
                "how long a drive", "how long it takes to drive", "how long the drive",
                "time to drive", "how far of a drive", " eta "].contains(where: text.contains)
    }
}
