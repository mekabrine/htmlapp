import Foundation
import NaturalLanguage
import Vision
import MapKit
import CoreLocation
import UIKit
import WebKit
import Contacts
import ContactsUI
import PhotosUI
import Photos
import UserNotifications
import EventKit
import LocalAuthentication
import UniformTypeIdentifiers
import AVFoundation
import ActivityKit
import CoreMotion
import Security
import WidgetKit
import SwiftUI

@MainActor
final class HTMLNativeAPIBridge: NSObject, CNContactPickerDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
    private weak var webView: WKWebView?
    private let appID: String
    private weak var permissionCoordinator: NativePermissionCoordinator?

    private var contactPickerCallbackID: String?
    private var photoPickerCallbackID: String?
    private var filePickerCallbackID: String?
    private let eventStore = EKEventStore()
    private let speechSynthesizer = AVSpeechSynthesizer()
    private let speechRecognition = HTMLAppSpeechRecognition()
    private let offlineSpeech = ForgeDictation()
    private var offlineSpeechID: String?
    private var offlineSpeechLimit: Task<Void, Never>?
    private let nfcReader = HTMLAppNFCReader()
    private let coreHaptics = HTMLAppCoreHapticsService()
    private let gamepads = HTMLAppGamepadService()
    private var documentScanner: HTMLAppDocumentScanner?
    private var drawingPresenter: HTMLAppDrawingPresenter?
    private var nativeMusic: HTMLAppNativeMusic?
    private var nativeControls: HTMLAppNativeControlsSession?
    private var coreMLService: HTMLAppCoreMLService?
    private var modelTasks: [String: Task<Void, Never>] = [:]
    private var cameraFrames: HTMLAppCameraFrames?
    private var cameraCapture: HTMLAppCameraCapture?
    private var audioService: HTMLAppAudioService?
    private var videoCapture: HTMLAppVideoCapture?
    private var aiTasks: [String: Task<Void, Never>] = [:]
    private var networkTasks: [String: Task<Void, Never>] = [:]
    private var networkStatusObserver: NSObjectProtocol?
    private var controlStateObserver: NSObjectProtocol?
    private var controlResumeObserver: NSObjectProtocol?
    private let motionStream = CMMotionManager()
    private var motionBackgroundObserver: NSObjectProtocol?
    private let pedometer = CMPedometer()
    private let altimeter = CMAltimeter()
    private var liquidGlassView: UIVisualEffectView?
    private var nativeScene: HTMLAppNativeScene?
    private var embeddedMap: HTMLAppEmbeddedMap?
    private var activeMapLookups: Set<String> = []
    private var nativeTabBar: HTMLAppNativeTabBar?
    private let bluetoothDiscovery = HTMLAppBluetoothDiscovery()
    private let nearbyChat = HTMLAppNearbyChat()
    private var previousBrightness: CGFloat?
    private var previousIdleTimerDisabled: Bool?

    init(webView: WKWebView, appID: String, permissionCoordinator: NativePermissionCoordinator?) {
        self.webView = webView
        self.appID = appID
        self.permissionCoordinator = permissionCoordinator
        super.init()
        controlStateObserver = NotificationCenter.default.addObserver(forName: HTMLAppSystemControlStore.stateChanged,
            object: nil, queue: .main) { [weak self] notification in
            guard let target = notification.object as? String else { return }
            Task { @MainActor in
                guard let self, self.appID == target else { return }
                self.emitSystemControlState()
            }
        }
        controlResumeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.emitSystemControlState()
                self?.deliverPendingNotificationActions(after: 0.6)
            }
        }
        motionBackgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.motionStream.stopDeviceMotionUpdates()
                self?.nearbyChat.stop()
            }
        }
        _ = HTMLAppNetworkStatus.shared
        networkStatusObserver = NotificationCenter.default.addObserver(
            forName: HTMLAppNetworkStatus.notification,
            object: nil, queue: .main
        ) { [weak self] notification in
            let payload = notification.userInfo as? [String: Any] ?? [:]
            Task { @MainActor [weak self] in
                self?.emitNetworkEvent(payload)
            }
        }
    }

    private func performBackendOperation(id: String, method: String, args: [String: Any], link: HTMLAppBackendLink) {
        if method == "backend.read" {
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let result = try await HTMLAppBackendAPI.request(link, path: "/data", method: "GET",
                                                                    key: link.runtimeReadKey ?? link.readKey)
                    self.resolve(id, value: result)
                } catch {
                    self.reject(id, code: "backend_request_failed", message: error.localizedDescription)
                }
            }
        } else {
            withPermission(.notifications, id: id) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        try await HTMLAppBackendProvisioning.registerPhoneIfReady(link)
                        let result = try await HTMLAppBackendAPI.send(link, title: args["title"] as? String ?? "HTMLApp",
                                                                     body: args["body"] as? String ?? "")
                        self.resolve(id, value: result)
                    } catch {
                        self.reject(id, code: "backend_request_failed", message: error.localizedDescription)
                    }
                }
            }
        }
    }

    func clearLiquidGlass() {
        nearbyChat.stop()
        nativeMusic?.stop(); nativeMusic = nil
        motionStream.stopDeviceMotionUpdates()
        cameraFrames?.stop(); cameraFrames = nil
        embeddedMap?.hide()
        embeddedMap = nil
        nativeScene?.shutdown()
        nativeScene = nil
        liquidGlassView?.removeFromSuperview()
        liquidGlassView = nil
    }

    func clearNativeTabs() {
        nativeTabBar?.remove()
        nativeTabBar = nil
    }

    func shutdown() {
        if let controlStateObserver { NotificationCenter.default.removeObserver(controlStateObserver) }
        if let controlResumeObserver { NotificationCenter.default.removeObserver(controlResumeObserver) }
        controlStateObserver = nil
        controlResumeObserver = nil
        nativeMusic?.stop(); nativeMusic = nil
        modelTasks.values.forEach { $0.cancel() }; modelTasks.removeAll(); coreMLService = nil
        motionStream.stopDeviceMotionUpdates()
        if let observer = motionBackgroundObserver { NotificationCenter.default.removeObserver(observer) }
        motionBackgroundObserver = nil
        clearLiquidGlass()
        nativeControls?.finish(animated: false)
        HTMLAppNativeListService.dismiss(appID: appID)
        clearNativeTabs()
        speechRecognition.stop()
        offlineSpeechLimit?.cancel()
        offlineSpeech.cancel()
        offlineSpeechID = nil
        speechSynthesizer.stopSpeaking(at: .immediate)
        coreHaptics.stop()
        gamepads.stop()
        bluetoothDiscovery.cancel()
        cameraCapture = nil
        audioService?.shutdown()
        audioService = nil
        videoCapture = nil
        aiTasks.values.forEach { $0.cancel() }
        aiTasks.removeAll()
        networkTasks.values.forEach { $0.cancel() }
        networkTasks.removeAll()
        if let networkStatusObserver {
            NotificationCenter.default.removeObserver(networkStatusObserver)
            self.networkStatusObserver = nil
        }
        if let previousBrightness {
            UIScreen.main.brightness = previousBrightness
            self.previousBrightness = nil
        }
        if let previousIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
            self.previousIdleTimerDisabled = nil
        }
    }

    func handle(_ body: [String: Any]) {
        guard let id = body["id"] as? String,
              let method = body["method"] as? String else { return }
        let args = body["args"] as? [String: Any] ?? [:]
        if !HTMLAppBackendFeature.enabled && method.hasPrefix("backend.") {
            reject(id, code: "backend_disabled", message: HTMLAppBackendFeature.unavailableMessage)
            return
        }
        // Generated canonical schema validates known top-level payload shapes
        // before touching native frameworks. Service-specific range, origin
        // and permission validation remains mandatory in each operation.
        if let issue = HTMLAppBridgeRegistry.argumentIssue(method: method, arguments: args) {
            reject(id, code: "invalid_arguments", message: issue)
            return
        }

        switch method {
        case "audio.record":
            withPermission(.microphone, id: id) { [weak self] in
                guard let self else { return }
                let maxDuration = (args["maxDuration"] as? NSNumber)?.doubleValue ?? 60
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        let value = try await self.audioServiceForApp().record(maxDuration: maxDuration)
                        self.resolve(id, value: value)
                    } catch {
                        self.reject(id, code: "audio_record_failed", message: error.localizedDescription)
                    }
                }
            }
        case "audio.stopRecording":
            do {
                guard let audioService else {
                    reject(id, code: "audio_not_recording", message: "No recording is active.")
                    return
                }
                resolve(id, value: try audioService.stopRecording())
            } catch {
                reject(id, code: "audio_stop_failed", message: error.localizedDescription)
            }
        case "audio.cancelRecording":
            resolve(id, value: audioService?.cancelRecording() ?? ["cancelled": false])
        case "audio.levels":
            resolve(id, value: audioService?.levels() ?? ["recording": false, "levelDB": -160.0])
        case "audio.play":
            guard let relative = args["url"] as? String else {
                reject(id, code: "invalid_arguments", message: "Provide a previously recorded app-scoped audio URL.")
                return
            }
            do {
                resolve(id, value: try audioServiceForApp().play(relative: relative))
            } catch {
                reject(id, code: "audio_play_failed", message: error.localizedDescription)
            }
        case "audio.pause":
            resolve(id, value: audioService?.pause() ?? ["playing": false])
        case "audio.stop":
            resolve(id, value: audioService?.stop() ?? ["playing": false])
        case "video.capture":
            withPermission(.camera, id: id) { [weak self] in
                guard let self else { return }
                self.withPermission(.microphone, id: id) { [weak self] in
                    guard let self else { return }
                    guard self.videoCapture == nil else {
                        self.reject(id, code: "video_busy",
                                    message: "Finish or cancel the current video recording.")
                        return
                    }
                    guard let presenter = self.topViewController() else {
                        self.reject(id, code: "presentation_failed",
                                    message: "No active view controller can present the camera.")
                        return
                    }
                    let capture = HTMLAppVideoCapture(
                        root: SourceCache.shared.baseURL(appID: self.appID),
                        options: args
                    ) { [weak self] result in
                        guard let self else { return }
                        self.videoCapture = nil
                        switch result {
                        case .success(let payload): self.resolve(id, value: payload)
                        case .failure(let error):
                            self.reject(id, code: "video_capture_failed",
                                        message: error.localizedDescription)
                        }
                    }
                    self.videoCapture = capture
                    do { try capture.present(from: presenter) }
                    catch {
                        self.videoCapture = nil
                        self.reject(id, code: "video_unavailable",
                                    message: error.localizedDescription)
                    }
                }
            }
        case "music.loadBank":
            withPermission(.files, id: id) { [weak self] in
                guard let self else { return }
                guard let file = self.localResourceURL(args["url"] as? String ?? "") else {
                    self.reject(id, code: "invalid_bank", message: "Choose an app-owned SF2/DLS sound bank."); return
                }
                do {
                    if self.nativeMusic == nil { self.nativeMusic = HTMLAppNativeMusic() }
                    let program = args["program"] as? Int ?? 0
                    guard (0...127).contains(program) else { throw HTMLAppNativeMusic.Failure.invalid }
                    try self.nativeMusic?.load(file, program: UInt8(program)); self.resolve(id, value: ["loaded": true])
                } catch { self.reject(id, code: "music_failed", message: error.localizedDescription) }
            }
        case "music.noteOn", "music.noteOff":
            do {
                guard let nativeMusic else { throw HTMLAppNativeMusic.Failure.unavailable }
                try nativeMusic.note(args, on: method == "music.noteOn"); resolve(id, value: ["played": true])
            } catch { reject(id, code: "music_failed", message: error.localizedDescription) }
        case "music.stop":
            nativeMusic?.stop(); nativeMusic = nil; resolve(id, value: ["stopped": true])
        case "midi.destinations", "midi.send":
            if nativeMusic == nil { nativeMusic = HTMLAppNativeMusic() }
            do {
                if method == "midi.destinations" { resolve(id, value: ["destinations": nativeMusic?.destinations() ?? []]) }
                else { try nativeMusic?.send(args); resolve(id, value: ["sent": true]) }
            } catch { reject(id, code: "midi_failed", message: error.localizedDescription) }
        case "coreML.load", "coreML.infer", "coreML.unload":
            withPermission(.files, id: id) { [weak self] in
                guard let self else { return }
                if self.coreMLService == nil { self.coreMLService = HTMLAppCoreMLService(root: SourceCache.shared.baseURL(appID: self.appID)) }
                guard let service = self.coreMLService else { return }
                guard self.modelTasks.count < 2 else { self.reject(id, code: "model_busy", message: "Wait for the current model operation."); return }
                self.modelTasks[id] = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.modelTasks.removeValue(forKey: id) }
                    do {
                        let result: [String: Any]
                        if method == "coreML.load" { result = try await service.load(path: args["url"] as? String ?? "") }
                        else if method == "coreML.infer" { result = try await service.infer(id: args["modelID"] as? String ?? "", imagePath: args["imageURL"] as? String ?? "") }
                        else { await service.unload(id: args["modelID"] as? String ?? ""); result = ["unloaded": true] }
                        try Task.checkCancellation(); self.resolve(id, value: result)
                    } catch { self.reject(id, code: "model_failed", message: error.localizedDescription) }
                }
            }
        case "camera.startFrames":
            withPermission(.camera, id: id) { [weak self] in
                Task { @MainActor in
                    guard let self, self.appID != "PREVIEW", let webView = self.webView else { return }
                    let status = AVCaptureDevice.authorizationStatus(for: .video)
                    var allowed = status == .authorized
                    if status == .notDetermined { allowed = await AVCaptureDevice.requestAccess(for: .video) }
                    guard allowed else { self.reject(id, code: "camera_denied", message: "Camera permission denied."); return }
                    self.cameraFrames?.stop()
                    let capture = HTMLAppCameraFrames(root: SourceCache.shared.baseURL(appID: self.appID))
                    do { try capture.mount(in: webView, frame: args["frame"] as? [String: Any] ?? [:]) }
                    catch { self.reject(id, code: "camera_frame_invalid", message: error.localizedDescription); return }
                    self.cameraFrames = capture
                    capture.start(front: args["camera"] as? String == "front") { [weak self] result in
                        guard let self else { return }
                        switch result {
                        case .success: self.resolve(id, value: ["started": true])
                        case .failure(let error): capture.stop(); self.reject(id, code: "camera_failed", message: error.localizedDescription)
                        }
                    }
                }
            }
        case "camera.captureFrame":
            guard let cameraFrames else { reject(id, code: "camera_not_running", message: "Start the foreground camera first."); return }
            cameraFrames.frame { [weak self] result in
                switch result {
                case .success(let frame): self?.resolve(id, value: frame)
                case .failure(let error): self?.reject(id, code: "camera_frame_failed", message: error.localizedDescription)
                }
            }
        case "camera.stopFrames":
            cameraFrames?.stop(); cameraFrames = nil
            resolve(id, value: ["stopped": true])
        case "camera.capturePhoto":
            withPermission(.camera, id: id) { [weak self] in
                guard let self else { return }
                guard self.cameraCapture == nil else {
                    self.reject(id, code: "camera_busy", message: "Finish or cancel the current camera capture first.")
                    return
                }
                guard let presenter = self.topViewController() else {
                    self.reject(id, code: "presentation_failed", message: "No active view controller can present the camera.")
                    return
                }
                let capture = HTMLAppCameraCapture(
                    root: SourceCache.shared.baseURL(appID: self.appID), options: args
                ) { [weak self] result in
                    guard let self else { return }
                    self.cameraCapture = nil
                    switch result {
                    case .success(let payload):
                        self.resolve(id, value: payload)
                    case .failure(let error):
                        let code = (error as NSError).domain == "HTMLAppCamera" &&
                            (error as NSError).code == 5 ? "cancelled" : "camera_capture_failed"
                        self.reject(id, code: code, message: error.localizedDescription)
                    }
                }
                self.cameraCapture = capture
                do {
                    try capture.present(from: presenter)
                } catch {
                    self.cameraCapture = nil
                    self.reject(id, code: "camera_unavailable", message: error.localizedDescription)
                }
            }
        case "image.filter":
            guard let relative = args["url"] as? String,
                  let effect = args["effect"] as? String,
                  let source = localResourceURL(relative),
                  relative.hasPrefix("native-imports/") || relative.hasPrefix("native-outputs/") else {
                reject(id, code: "invalid_media_url", message: "Choose an app-owned imported image first.")
                return
            }
            let root = SourceCache.shared.baseURL(appID: appID)
            Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    let result = try HTMLAppMediaToolkit.filterImage(source: source, root: root, effect: effect)
                    await self?.resolve(id, value: result)
                } catch {
                    await self?.reject(id, code: "image_processing_failed", message: error.localizedDescription)
                }
            }
        case "pdf.inspect":
            guard let relative = args["url"] as? String,
                  relative.hasPrefix("native-imports/"),
                  let source = localResourceURL(relative),
                  source.pathExtension.lowercased() == "pdf" else {
                reject(id, code: "invalid_pdf_url", message: "Select an imported PDF from this saved app.")
                return
            }
            Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    let result = try HTMLAppMediaToolkit.inspectPDF(source: source)
                    await self?.resolve(id, value: result)
                } catch {
                    await self?.reject(id, code: "pdf_read_failed", message: error.localizedDescription)
                }
            }
        case "vision.recognizeText", "vision.scanCodes", "vision.classifyImage", "vision.detectFaces":
            guard let dataURL = args["imageDataURL"] as? String,
                  dataURL.hasPrefix("data:image/"),
                  let separator = dataURL.firstIndex(of: ","),
                  let bytes = Data(base64Encoded: String(dataURL[dataURL.index(after: separator)...])),
                  bytes.count <= 8 * 1024 * 1024,
                  let image = UIImage(data: bytes),
                  let cgImage = image.cgImage else {
                reject(id, code: "invalid_image", message: "Supply an image data URL smaller than 8 MiB.")
                return
            }
            // Bound pixel processing to protect memory on older iPhones.
            let maxDimension: CGFloat = 1600
            let scale = min(1, maxDimension / max(image.size.width, image.size.height))
            let processingImage: CGImage
            if scale < 1 {
                let target = CGSize(width: max(1, floor(image.size.width * scale)),
                                    height: max(1, floor(image.size.height * scale)))
                let renderer = UIGraphicsImageRenderer(size: target)
                let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
                processingImage = resized.cgImage ?? cgImage
            } else {
                processingImage = cgImage
            }
            let request: VNRequest
            switch method {
            case "vision.recognizeText": request = VNRecognizeTextRequest()
            case "vision.scanCodes": request = VNDetectBarcodesRequest()
            case "vision.classifyImage": request = VNClassifyImageRequest()
            default: request = VNDetectFaceRectanglesRequest()
            }
            Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    try VNImageRequestHandler(cgImage: processingImage).perform([request])
                    let output: [String: Any]
                    switch method {
                    case "vision.recognizeText":
                        let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
                        output = ["lines": observations.compactMap { observation -> [String: Any]? in
                            guard let top = observation.topCandidates(1).first else { return nil }
                            return ["text": top.string, "confidence": top.confidence,
                                    "box": ["x": observation.boundingBox.minX, "y": observation.boundingBox.minY,
                                            "width": observation.boundingBox.width, "height": observation.boundingBox.height]]
                        }]
                    case "vision.scanCodes":
                        let observations = (request.results as? [VNBarcodeObservation]) ?? []
                        output = ["codes": observations.map { ["value": $0.payloadStringValue ?? "", "symbology": $0.symbology.rawValue] }]
                    case "vision.classifyImage":
                        let observations = (request.results as? [VNClassificationObservation]) ?? []
                        output = ["classes": observations.prefix(8).map { ["label": $0.identifier, "confidence": String($0.confidence)] }]
                    default:
                        let observations = (request.results as? [VNFaceObservation]) ?? []
                        output = ["count": observations.count, "faces": observations.map {
                            ["x": $0.boundingBox.minX, "y": $0.boundingBox.minY,
                             "width": $0.boundingBox.width, "height": $0.boundingBox.height]
                        }]
                    }
                    await MainActor.run { [weak self] in self?.resolve(id, value: output) }
                } catch {
                    await MainActor.run { [weak self] in
                        self?.reject(id, code: "vision_unavailable", message: "On-device image analysis failed.")
                    }
                }
            }
        case "language.detect", "language.tokenize", "language.sentiment", "language.entities":
            guard let input = args["text"] as? String, !input.isEmpty,
                  input.utf8.count <= 32768 else {
                reject(id, code: "invalid_arguments", message: "Provide nonempty text of at most 32 KiB.")
                return
            }
            let tagger = NLTagger(tagSchemes: [.lexicalClass, .sentimentScore, .nameType])
            tagger.string = input
            switch method {
            case "language.detect":
                resolve(id, value: ["language": NLLanguageRecognizer.dominantLanguage(for: input)?.rawValue ?? "und"])
            case "language.sentiment":
                let score = tagger.tag(at: input.startIndex, unit: .paragraph, scheme: .sentimentScore).0?.rawValue
                resolve(id, value: ["score": Double(score ?? "") ?? 0])
            case "language.tokenize":
                var tokens: [[String: Any]] = []
                tagger.enumerateTags(in: input.startIndex..<input.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace]) { tag, range in
                    if tokens.count < 2048 {
                        tokens.append(["text": String(input[range]), "type": tag?.rawValue ?? "unknown"])
                    }
                    return tokens.count < 2048
                }
                resolve(id, value: ["tokens": tokens])
            default:
                var entities: [[String: String]] = []
                tagger.enumerateTags(in: input.startIndex..<input.endIndex, unit: .word, scheme: .nameType, options: [.omitWhitespace, .joinNames]) { tag, range in
                    if let tag, entities.count < 256 {
                        entities.append(["text": String(input[range]), "type": tag.rawValue])
                    }
                    return entities.count < 256
                }
                resolve(id, value: ["entities": entities])
            }
        case "db.put", "db.get", "db.delete", "db.query", "db.count", "db.export", "db.import", "db.search", "db.vectorSearch":
            guard appID != "PREVIEW" else {
                reject(id, code: "preview_restricted", message: "Database access is unavailable in preview.")
                return
            }
            do {
                let result: Any
                if method == "db.vectorSearch" {
                    guard let collection = args["collection"] as? String,
                          let query = args["text"] as? String else {
                        reject(id, code: "invalid_search", message: "Collection and query text are required.")
                        return
                    }
                    result = ["items": try HTMLAppVectorSearch.search(
                        appID: appID, collection: collection, query: query,
                        limit: args["limit"] as? Int ?? 20
                    )]
                } else if method == "db.search" {
                    guard let collection = args["collection"] as? String,
                          let text = args["text"] as? String else {
                        reject(id, code: "invalid_search", message: "Collection and text are required.")
                        return
                    }
                    let matches: [[String: Any]]
                    if args["mode"] as? String == "fts" {
                        matches = try HTMLAppDocumentDatabase.fullTextSearch(
                            appID: appID, collection: collection,
                            text: text, limit: args["limit"] as? Int ?? 50
                        )
                    } else {
                        matches = try HTMLAppDocumentDatabase.search(
                            appID: appID, collection: collection,
                            text: text, limit: args["limit"] as? Int ?? 50
                        )
                    }
                    result = ["items": matches]
                } else if method == "db.export" {
                    result = try HTMLAppDocumentDatabase.exportJSON(appID: appID)
                } else if method == "db.import" {
                    guard let payload = args["payload"] as? [String: Any] else {
                        reject(id, code: "invalid_backup", message: "A database backup payload is required.")
                        return
                    }
                    result = ["imported": try HTMLAppDocumentDatabase.importJSON(appID: appID, payload: payload)]
                } else {
                    result = try HTMLAppDocumentDatabase.perform(appID: appID, method: method, args: args)
                }
                resolve(id, value: result)
            } catch {
                reject(id, code: "database_error", message: "Document database operation failed or exceeded its quota.")
            }
        case "spotlight.enable":
            guard #available(iOS 16.0, *) else {
                reject(id, code: "unsupported_os", message: "Spotlight indexing requires iOS 16 or later.")
                return
            }
            withPermission(.spotlight, id: id) { [weak self] in
                guard let self else { return }
                UserDefaults.standard.set(true, forKey: "htmlapp.spotlight.enabled." + self.appID)
                self.resolve(id, value: ["enabled": true])
            }
        case "spotlight.index", "spotlight.remove", "spotlight.clear":
            guard #available(iOS 16.0, *) else {
                reject(id, code: "unsupported_os", message: "Spotlight indexing requires iOS 16 or later.")
                return
            }
            guard appID != "PREVIEW",
                  HTMLPermissionStore.choice(for: .spotlight, appID: appID) == .allow,
                  UserDefaults.standard.bool(forKey: "htmlapp.spotlight.enabled." + appID) else {
                reject(id, code: "permission_denied", message: "Spotlight indexing requires saved-app permission.")
                return
            }
            let key = args["key"] as? String ?? ""
            let title = args["title"] as? String ?? ""
            let summary = args["summary"] as? String ?? ""
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    if method == "spotlight.index" {
                        try await HTMLAppSpotlightIndex.index(appID: self.appID, key: key, title: title, summary: summary)
                    } else if method == "spotlight.remove" {
                        try await HTMLAppSpotlightIndex.remove(appID: self.appID, key: key)
                    } else {
                        try await HTMLAppSpotlightIndex.removeAll(appID: self.appID)
                    }
                    self.resolve(id, value: ["ok": true])
                } catch {
                    self.reject(id, code: "spotlight_error", message: "Spotlight indexing request failed.")
                }
            }
        case "shortcuts.consumeAction":
            let pendingName = UserDefaults.standard.string(forKey: "htmlapp.shortcut.openName") ?? ""
            let pendingAction = UserDefaults.standard.string(forKey: "htmlapp.shortcut.pendingAction") ?? ""
            let currentName = args["appName"] as? String ?? ""
            guard appID != "PREVIEW", !currentName.isEmpty,
                  pendingName.caseInsensitiveCompare(currentName) == .orderedSame,
                  !pendingAction.isEmpty else {
                resolve(id, value: ["action": NSNull()])
                return
            }
            UserDefaults.standard.removeObject(forKey: "htmlapp.shortcut.pendingAction")
            resolve(id, value: ["action": pendingAction])
        case "speech.listen", "speech.recognize":
            withPermission(.microphone, id: id) { [weak self] in
                guard let self else { return }
                let locale = args["locale"] as? String ?? Locale.current.identifier
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if UserDefaults.standard.string(forKey: "htmlapp.dictationEngine") == "whisper" {
                        await self.startOfflineSpeech(id: id)
                        return
                    }
                    do {
                        try await self.speechRecognition.start(locale: locale) { [weak self] result in
                            guard let self else { return }
                            switch result {
                            case .success(let transcript):
                                if transcript["final"] as? Bool == true { self.resolve(id, value: transcript) }
                            case .failure:
                                self.reject(id, code: "speech_error", message: "Speech recognition failed.")
                            }
                        }
                    } catch {
                        self.reject(id, code: "speech_unavailable", message: "Speech recognition requires microphone and speech permission.")
                    }
                }
            }
        case "speech.listenStop", "speech.stopRecognizing":
            if offlineSpeech.recording {
                offlineSpeech.stop()
            } else if let pending = offlineSpeechID, !offlineSpeech.transcribingOffline {
                offlineSpeech.cancel()
                offlineSpeechID = nil
                reject(pending, code: "speech_cancelled", message: "Recording was stopped before it started.")
            } else {
                speechRecognition.stop()
            }
            resolve(id, value: ["stopped": true])
        case "ai.cancel":
            guard let requestID = args["requestID"] as? String, let task = aiTasks.removeValue(forKey: requestID) else {
                resolve(id, value: ["cancelled": false])
                return
            }
            task.cancel()
            reject(requestID, code: "cancelled", message: "AI request cancelled.")
            resolve(id, value: ["cancelled": true])
        case "ai.available":
            let enabled = UserDefaults.standard.bool(forKey: "htmlapp.aiBridge.enabled")
            let config = AISettingsStore.configuration
            let permitted = HTMLPermissionStore.choice(for: .ai, appID: appID) == .allow
            let ready = enabled && permitted && config.isConfigured
            let usageKey = "htmlapp.aiBridge.usage." + appID
            let currentTime = Date().timeIntervalSince1970
            let used = (UserDefaults.standard.array(forKey: usageKey) as? [Double] ?? [])
                .filter { currentTime - $0 < 60 }.count
            let total = UserDefaults.standard.integer(forKey: "htmlapp.aiBridge.total." + appID)
            resolve(id, value: ["available": ready, "provider": ready ? "configured" : "unavailable",
                                "onDevice": false, "streaming": true,
                                "models": ready ? [config.model] : [],
                                "remainingRequests": ready ? max(0, 10 - used) : 0,
                                "remainingBudget": ready ? max(0, 10 - used) : 0,
                                "totalRequests": total] as [String: Any])
        case "ai.localAvailable":
            let modelReason = HTMLAppLocalAgent.availabilityMessage
            let enabled = UserDefaults.standard.bool(forKey: "htmlapp.aiBridge.enabled")
            resolve(id, value: [
                "available": enabled && modelReason == nil,
                "modelAvailable": modelReason == nil,
                "onDevice": true,
                "reason": !enabled ? "Enable generated-app AI access in HTMLApp Settings." : (modelReason ?? "")
            ])
        case "ai.localComplete":
            guard UserDefaults.standard.bool(forKey: "htmlapp.aiBridge.enabled") else {
                reject(id, code: "ai_disabled", message: "Enable generated-app AI access in HTMLApp Settings.")
                return
            }
            let system = (args["system"] as? String) ?? "Be helpful, accurate and concise."
            let prompt: String
            if let raw = args["messages"] {
                guard args["prompt"] == nil,
                      let messages = raw as? [[String: String]],
                      (1...12).contains(messages.count),
                      messages.last?["role"] == "user",
                      messages.allSatisfy({
                          ["user", "assistant"].contains($0["role"] ?? "") &&
                              !($0["content"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      }),
                      let data = try? JSONSerialization.data(withJSONObject: messages.map {
                          ["role": $0["role"] ?? "", "content": $0["content"] ?? ""]
                      }, options: [.sortedKeys]),
                      let transcript = String(data: data, encoding: .utf8) else {
                    reject(id, code: "invalid_arguments", message: "Send 1–12 user or assistant messages ending in a user message, or send one prompt.")
                    return
                }
                prompt = "Continue this conversation. Reply to the final user message only.\n" + transcript
            } else {
                prompt = args["prompt"] as? String ?? ""
            }
            guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  prompt.utf8.count <= 4000, system.utf8.count <= 1200 else {
                reject(id, code: "invalid_arguments", message: "Keep the prompt or conversation under 4 KB. Shorten older chat messages and try again.")
                return
            }
            let structured = args["format"] as? String == "structured"
            let json = args["format"] as? String == "json"
            let cloudFallback = args["fallback"] as? String == "cloud"
            withPermission(.ai, id: id) { [weak self] in
                guard let self else { return }
                let key = "htmlapp.localAI.usage." + self.appID
                let now = Date().timeIntervalSince1970
                let previous = (UserDefaults.standard.array(forKey: key) as? [Double] ?? [])
                    .filter { now - $0 < 60 }
                guard previous.count < 4 else {
                    self.reject(id, code: "rate_limited", message: "Local AI is limited to four requests per minute per saved app.")
                    return
                }
                UserDefaults.standard.set(previous + [now], forKey: key)
                self.aiTasks[id] = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.aiTasks.removeValue(forKey: id) }
                    do {
                        let result = try await HTMLAppLocalAgent.complete(
                            prompt: prompt, system: system,
                            json: json, structured: structured
                        )
                        try Task.checkCancellation()
                        self.resolve(id, value: result)
                    } catch {
                        guard !Task.isCancelled else {
                            self.reject(id, code: "cancelled", message: "On-device AI request cancelled.")
                            return
                        }
                        guard cloudFallback,
                              AISettingsStore.configuration.isConfigured else {
                            self.reject(id, code: "local_ai_failed",
                                        message: error.localizedDescription)
                            return
                        }
                        // Even with the caller's explicit cloud-fallback flag,
                        // confirm that the user agrees to disclose this specific
                        // prompt to their configured AI service.
                        let approved: Bool = await withCheckedContinuation { continuation in
                            let shown = HTMLAppNativeUIService.alert(
                                args: [
                                    "title": "Switch to Cloud AI?",
                                    "message": "The on-device model couldn't answer. Send this saved app's prompt to your configured AI provider for this request?",
                                    "actions": [
                                        ["id": "deny", "title": "Stay On Device", "style": "cancel"],
                                        ["id": "allow", "title": "Use Cloud Once"]
                                    ]
                                ], appID: self.appID, menu: false
                            ) { selection in
                                continuation.resume(returning: selection?["id"] as? String == "allow")
                            }
                            if !shown { continuation.resume(returning: false) }
                        }
                        guard approved, !Task.isCancelled else {
                            self.reject(id, code: "cloud_fallback_declined",
                                        message: "Cloud AI fallback wasn't approved. No prompt was sent.")
                            return
                        }
                        let quota = "htmlapp.aiBridge.usage." + self.appID
                        let moment = Date().timeIntervalSince1970
                        let uses = (UserDefaults.standard.array(forKey: quota) as? [Double] ?? [])
                            .filter { moment - $0 < 60 }
                        guard uses.count < 10 else {
                            self.reject(id, code: "rate_limited", message: "Cloud AI rate limit reached.")
                            return
                        }
                        UserDefaults.standard.set(uses + [moment], forKey: quota)
                        let totalKey = "htmlapp.aiBridge.total." + self.appID
                        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: totalKey) + 1, forKey: totalKey)
                        do {
                            let instruction = structured
                                ? system + "\nReturn a JSON object with exactly the fields: answer (string), summary (string), confident (boolean)."
                                : system
                            let text = try await AIProviderClient.complete(
                                config: AISettingsStore.configuration,
                                system: instruction,
                                messages: [("user", prompt)],
                                timeout: 60, maxTokens: 1024
                            )
                            try Task.checkCancellation()
                            if structured,
                               let data = text.data(using: .utf8),
                               let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                               let answer = value["answer"] as? String,
                               let summary = value["summary"] as? String,
                               let confident = value["confident"] as? Bool {
                                self.resolve(id, value: [
                                    "text": text, "json": value, "answer": answer,
                                    "summary": summary, "confident": confident,
                                    "format": "structured", "provider": "cloud",
                                    "fallback": true
                                ])
                            } else if structured {
                                self.reject(id, code: "invalid_structured_output",
                                            message: "Cloud provider didn't return the requested fields.")
                            } else {
                                self.resolve(id, value: [
                                    "text": text, "format": json ? "json" : "text",
                                    "provider": "cloud", "fallback": true
                                ])
                            }
                        } catch {
                            guard !Task.isCancelled else { return }
                            self.reject(id, code: "cloud_ai_failed",
                                        message: "The configured cloud provider couldn't complete this request.")
                        }
                    }
                }
            }
        case "ai.stream":
            guard UserDefaults.standard.bool(forKey: "htmlapp.aiBridge.enabled") else {
                reject(id, code: "ai_disabled", message: "AI access is disabled in Settings.")
                return
            }
            let config = AISettingsStore.configuration
            guard config.isConfigured else {
                reject(id, code: "ai_unavailable", message: "Configure an AI provider in Settings.")
                return
            }
            let system = (args["system"] as? String) ?? "Be helpful, accurate and concise."
            guard let prompt = args["prompt"] as? String,
                  !prompt.isEmpty, prompt.utf8.count <= 8192,
                  system.utf8.count <= 2048 else {
                reject(id, code: "invalid_arguments", message: "Provide a prompt up to 8 KB and system instruction up to 2 KB.")
                return
            }
            withPermission(.ai, id: id) { [weak self] in
                guard let self else { return }
                let key = "htmlapp.aiBridge.usage." + self.appID
                let now = Date().timeIntervalSince1970
                let used = (UserDefaults.standard.array(forKey: key) as? [Double] ?? [])
                    .filter { now - $0 < 60 }
                guard used.count < 10 else {
                    self.reject(id, code: "rate_limited", message: "AI request limit reached. Try again in one minute.")
                    return
                }
                UserDefaults.standard.set(used + [now], forKey: key)
                let totalKey = "htmlapp.aiBridge.total." + self.appID
                UserDefaults.standard.set(UserDefaults.standard.integer(forKey: totalKey) + 1, forKey: totalKey)
                let maxTokens = max(64, min(2048, (args["maxTokens"] as? Int) ?? 512))
                self.aiTasks[id] = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.aiTasks.removeValue(forKey: id) }
                    var text = ""
                    do {
                        let stream = try await AIProviderClient.stream(
                            config: config, system: system,
                            messages: [("user", prompt)], maxTokens: maxTokens
                        )
                        for try await chunk in stream {
                            try Task.checkCancellation()
                            guard text.utf8.count + chunk.utf8.count <= 128_000 else {
                                throw AIGenerationError.provider("AI stream exceeded its maximum response size.")
                            }
                            text += chunk
                            self.emitAIStreamEvent([
                                "requestID": id, "delta": chunk, "done": false
                            ])
                        }
                        try Task.checkCancellation()
                        self.emitAIStreamEvent(["requestID": id, "done": true])
                        self.resolve(id, value: ["text": text, "requestID": id])
                    } catch is CancellationError {
                        self.emitAIStreamEvent(["requestID": id, "done": true, "cancelled": true])
                        self.reject(id, code: "cancelled", message: "AI streaming was cancelled.")
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.emitAIStreamEvent([
                            "requestID": id, "done": true, "error": "stream_failed"
                        ])
                        self.reject(id, code: "ai_stream_failed",
                                    message: "The AI streaming provider could not complete this request.")
                    }
                }
            }
        case "ai.complete", "ai.classify":
            guard UserDefaults.standard.bool(forKey: "htmlapp.aiBridge.enabled") else {
                reject(id, code: "ai_disabled", message: "AI access is disabled in Settings.")
                return
            }
            let config = AISettingsStore.configuration
            guard config.isConfigured else {
                reject(id, code: "ai_unavailable", message: "Configure an AI provider in Settings.")
                return
            }
            let prompt: String
            if method == "ai.classify" {
                guard let value = args["text"] as? String,
                      let labels = args["labels"] as? [String], !labels.isEmpty,
                      labels.count <= 20, labels.allSatisfy({ !$0.isEmpty && $0.count <= 80 }) else {
                    reject(id, code: "invalid_arguments", message: "Provide text and 1–20 short labels.")
                    return
                }
                prompt = "Classify this text into exactly one of these labels: " + labels.joined(separator: ", ")
                    + ". Respond with the label only.\nText: " + value
            } else {
                guard let value = args["prompt"] as? String else {
                    reject(id, code: "invalid_arguments", message: "A prompt is required.")
                    return
                }
                prompt = value
            }
            let system = (args["system"] as? String) ?? "Be helpful, accurate and concise."
            guard !prompt.isEmpty, prompt.utf8.count <= 8192, system.utf8.count <= 2048 else {
                reject(id, code: "prompt_too_large", message: "Prompt or system instruction exceeds the per-request limit.")
                return
            }
            withPermission(.ai, id: id) { [weak self] in
                guard let self else { return }
                let key = "htmlapp.aiBridge.usage." + self.appID
                let now = Date().timeIntervalSince1970
                let previous = (UserDefaults.standard.array(forKey: key) as? [Double] ?? [])
                    .filter { now - $0 < 60 }
                guard previous.count < 10 else {
                    self.reject(id, code: "rate_limited", message: "AI request limit reached. Try again in one minute.")
                    return
                }
                UserDefaults.standard.set(previous + [now], forKey: key)
                let totalKey = "htmlapp.aiBridge.total." + self.appID
                UserDefaults.standard.set(UserDefaults.standard.integer(forKey: totalKey) + 1, forKey: totalKey)
                let maxTokens = max(64, min(2048, (args["maxTokens"] as? Int) ?? 512))
                self.aiTasks[id] = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.aiTasks.removeValue(forKey: id) }
                    do {
                        let result = try await AIProviderClient.complete(
                            config: config, system: system,
                            messages: [("user", prompt)], timeout: 60, maxTokens: maxTokens)
                        guard !Task.isCancelled else { return }
                        if method == "ai.classify" {
                            let labels = args["labels"] as? [String] ?? []
                            guard let match = labels.first(where: { $0.caseInsensitiveCompare(result.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }) else {
                                self.reject(id, code: "classification_failed", message: "The provider did not return a valid label.")
                                return
                            }
                            self.resolve(id, value: ["label": match, "confidence": NSNull()] as [String: Any])
                        } else if args["json"] as? Bool == true {
                            guard let data = result.data(using: .utf8),
                                  let parsed = try? JSONSerialization.jsonObject(with: data),
                                  parsed is [String: Any] || parsed is [Any] else {
                                self.reject(id, code: "invalid_json", message: "AI provider did not return valid JSON.")
                                return
                            }
                            self.resolve(id, value: ["text": result, "json": parsed])
                        } else {
                            self.resolve(id, value: ["text": result])
                        }
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.reject(id, code: "ai_request_failed", message: "The configured AI provider could not complete this request.")
                    }
                }
            }
        case "device.info":
            deviceInfo(id: id)
        case "nearby.start":
            withPermission(.localNetwork, id: id) { [weak self] in
                guard let self else { return }
                self.nearbyChat.presenter = { [weak self] in self?.topViewController() }
                self.nearbyChat.emit = { [weak self] detail in
                    guard let self, HTMLPermissionStore.choice(for: .localNetwork, appID: self.appID) == .allow,
                          let bytes = try? JSONSerialization.data(withJSONObject: detail),
                          let json = String(data: bytes, encoding: .utf8) else { return }
                    self.webView?.evaluateJavaScript("window.dispatchEvent(new CustomEvent('htmlapp:nearby',{detail:\(json)}));")
                }
                do {
                    self.resolve(id, value: try self.nearbyChat.start(room: args["room"] as? String ?? "", name: args["name"] as? String ?? ""))
                } catch { self.reject(id, code: "nearby_failed", message: error.localizedDescription) }
            }
        case "nearby.status":
            if HTMLPermissionStore.choice(for: .localNetwork, appID: appID) != .allow { nearbyChat.stop() }
            resolve(id, value: nearbyChat.status())
        case "nearby.connect", "nearby.send":
            guard appID != "PREVIEW", HTMLPermissionStore.choice(for: .localNetwork, appID: appID) == .allow else {
                nearbyChat.stop()
                reject(id, code: "permission_denied", message: "Start nearby chat and approve local network access first.")
                return
            }
            do {
                if method == "nearby.connect" { try nearbyChat.connect(args["id"] as? String ?? "") }
                else { try nearbyChat.send(args["text"] as? String ?? "") }
                resolve(id, value: ["ok": true])
            } catch { reject(id, code: "nearby_failed", message: error.localizedDescription) }
        case "nearby.stop":
            nearbyChat.stop()
            resolve(id, value: ["stopped": true])
        case "bluetooth.scan":
            withPermission(.bluetooth, id: id) { [weak self] in
                guard let self else { return }
                let seconds = (args["seconds"] as? NSNumber)?.doubleValue ?? 6
                self.bluetoothDiscovery.scan(seconds: seconds) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success(let devices): self.resolve(id, value: ["devices": devices])
                    case .failure: self.reject(id, code: "bluetooth_unavailable",
                                                message: "Bluetooth discovery is unavailable. Check iOS permission and Bluetooth Settings.")
                    }
                }
            }
        case "bluetooth.gattSubscribe":
            withPermission(.bluetooth, id: id) { [weak self] in
                guard let self else { return }
                guard let deviceID = args["id"] as? String,
                      let service = args["service"] as? String,
                      let characteristic = args["characteristic"] as? String else {
                    self.reject(id, code: "invalid_arguments", message: "Provide device ID and service and characteristic UUIDs.")
                    return
                }
                self.bluetoothDiscovery.gatt(
                    deviceID: deviceID, service: service, characteristic: characteristic,
                    writeData: nil, subscribe: true,
                    onNotification: { [weak self] data in
                        self?.emitBLEEvent(data)
                    }) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success(let value): self.resolve(id, value: value)
                    case .failure(let error): self.reject(id, code: "gatt_subscribe_failed", message: error.localizedDescription)
                    }
                }
            }
        case "bluetooth.gattStop":
            bluetoothDiscovery.stopSubscription()
            resolve(id, value: ["stopped": true])
        case "bluetooth.gattRead", "bluetooth.gattWrite", "bluetooth.gattSubscribe", "bluetooth.gattStop":
            withPermission(.bluetooth, id: id) { [weak self] in
                guard let self else { return }
                guard let deviceID = args["id"] as? String,
                      let service = args["service"] as? String,
                      let characteristic = args["characteristic"] as? String else {
                    self.reject(id, code: "invalid_arguments", message: "Provide scanned device id, service UUID, and characteristic UUID.")
                    return
                }
                let data: Data?
                if method == "bluetooth.gattWrite" {
                    guard let base64 = args["dataBase64"] as? String,
                          let bytes = Data(base64Encoded: base64), bytes.count <= 512 else {
                        self.reject(id, code: "invalid_arguments", message: "GATT writes require up to 512 base64-decoded bytes.")
                        return
                    }
                    data = bytes
                } else { data = nil }
                self.bluetoothDiscovery.gatt(
                    deviceID: deviceID, service: service, characteristic: characteristic,
                    writeData: data) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success(let value): self.resolve(id, value: value)
                    case .failure(let error):
                        self.reject(id, code: "gatt_unavailable", message: error.localizedDescription)
                    }
                }
            }
        case "bluetooth.battery":
            guard let deviceID = args["id"] as? String else {
                reject(id, code: "invalid_device", message: "Provide the ID of a device from a BLE scan.")
                return
            }
            withPermission(.bluetooth, id: id) { [weak self] in
                guard let self else { return }
                self.bluetoothDiscovery.readBattery(deviceID: deviceID) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success(let level): self.resolve(id, value: ["percentage": level])
                    case .failure(let error):
                        self.reject(id, code: "battery_unavailable", message: error.localizedDescription)
                    }
                }
            }
        case "tabs.configure":
            guard appID != "PREVIEW" else {
                reject(id, code: "preview_restricted", message: "Native tabs are unavailable in preview.")
                return
            }
            guard let entries = args["items"] as? [[String: Any]], (1...7).contains(entries.count) else {
                reject(id, code: "invalid_tabs", message: "Provide 1–7 native tabs.")
                return
            }
            let labels = entries.compactMap { entry -> HTMLAppNativeTabBar.Tab? in
                guard let id = entry["id"] as? String,
                      id.range(of: #"^[A-Za-z][A-Za-z0-9_-]{0,31}$"#, options: .regularExpression) != nil,
                      let label = entry["title"] as? String, !label.isEmpty, label.count <= 24 else { return nil }
                let symbol = entry["symbol"] as? String ?? "square"
                let badge = entry["badge"] as? String
                guard badge == nil || badge!.count <= 5 else { return nil }
                return .init(id: id, title: label,
                             symbol: UIImage(systemName: symbol) != nil ? symbol : "app.fill",
                             badge: badge)
            }
            guard labels.count == entries.count, Set(labels.map(\.id)).count == labels.count else {
                reject(id, code: "invalid_tabs", message: "Every native tab needs a unique, valid ID and title.")
                return
            }
            if nativeTabBar == nil, let webView {
                nativeTabBar = HTMLAppNativeTabBar(webView: webView)
            }
            nativeTabBar?.configure(tabs: labels, selected: args["selected"] as? String)
            resolve(id, value: ["enabled": nativeTabBar != nil, "count": labels.count])
        case "tabs.select":
            guard let tab = args["id"] as? String, nativeTabBar?.select(id: tab) == true else {
                reject(id, code: "unknown_tab", message: "Configure this native tab first.")
                return
            }
            resolve(id, value: ["selected": tab])
        case "tabs.update":
            let tab = args["id"] as? String ?? ""
            let badge = args["badge"] as? String
            let title = args["title"] as? String
            let symbol = args["symbol"] as? String
            let valid = (badge?.count ?? 0) <= 5 && (title?.count ?? 0) <= 24
            guard valid, nativeTabBar?.update(id: tab, badge: badge, title: title,
                symbol: symbol.flatMap { UIImage(systemName: $0) != nil ? $0 : nil }) == true else {
                reject(id, code: "invalid_tab", message: "Tab not found or change invalid.")
                return
            }
            resolve(id, value: ["updated": true])
        case "tabs.setHidden":
            nativeTabBar?.setHidden(args["hidden"] as? Bool ?? false, animated: args["animated"] as? Bool ?? true)
            resolve(id, value: ["ok": true])
        case "tabs.pulse":
            nativeTabBar?.pulse()
            resolve(id, value: ["ok": true])
        case "tabs.remove":
            nativeTabBar?.remove()
            nativeTabBar = nil
            resolve(id, value: ["removed": true])
        case "push.register":
            withPermission(.notifications, id: id) { [weak self] in
                guard let self else { return }
                HTMLAppRemotePushService.shared.register { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success(let token):
                        self.resolve(id, value: ["token": token, "appID": self.appID])
                    case .failure(let error):
                        self.reject(id, code: "push_unavailable",
                                    message: error.localizedDescription)
                    }
                }
            }
        case "capabilities.list":
            resolve(id, value: [
                "protocolVersion": HTMLAppBridgeRegistry.protocolVersion,
                "descriptorVersion": HTMLAppBridgeRegistry.descriptorVersion,
                "methods": HTMLAppBridgeRegistry.methods.filter { HTMLAppBackendFeature.enabled || !$0.hasPrefix("backend.") },
                "permissions": HTMLPermission.allCases.map { $0.rawValue },
                "widgetCustomization": [
                    "schemaVersion": 2,
                    "elementTypes": HTMLAppWidgetElement.types.sorted(),
                    "timeFormats": HTMLAppWidgetSnapshot.timeFormats.sorted(),
                    "liveSelectedTimeUnits": { if #available(iOS 18.0, *) { return true }; return false }(),
                    "maxElements": 96,
                    "maxDepth": 6
                ] as [String: Any],
                "torchAvailable": AVCaptureDevice.default(for: .video)?.hasTorch ?? false,
                "controlCenterAvailable": {
                    if #available(iOS 18.0, *) { return self.appID != "PREVIEW" && HTMLAppSharedContainer.appGroupAvailable }
                    return false
                }(),
                "liveActivitiesAvailable": {
                    if #available(iOS 16.2, *) {
                        return ActivityAuthorizationInfo().areActivitiesEnabled
                    }
                    return false
                }()
            ])
        case "capabilities.describe":
            guard let name = args["method"] as? String,
                  var value = HTMLAppBridgeRegistry.describe(name) else {
                reject(id, code: "unsupported_method", message: "The requested capability is not registered.")
                return
            }
            if !HTMLAppBackendFeature.enabled && name.hasPrefix("backend.") {
                reject(id, code: "backend_disabled", message: HTMLAppBackendFeature.unavailableMessage)
                return
            }
            let hardwareAvailable: Bool
            if name == "camera.capturePhoto" || name == "video.capture" {
                hardwareAvailable = UIImagePickerController.isSourceTypeAvailable(.camera)
            } else if name.hasPrefix("nfc.") {
                hardwareAvailable = HTMLAppNFCReader.available
            } else if name.hasPrefix("health.") {
                hardwareAvailable = HTMLAppHealthReader.available
            } else if name == "device.torch" {
                hardwareAvailable = AVCaptureDevice.default(for: .video)?.hasTorch ?? false
            } else if name.hasPrefix("controls.") {
                if #available(iOS 18.0, *) { hardwareAvailable = HTMLAppSharedContainer.appGroupAvailable }
                else { hardwareAvailable = false }
            } else if name.hasPrefix("liveActivities.") {
                if #available(iOS 16.2, *) {
                    hardwareAvailable = ActivityAuthorizationInfo().areActivitiesEnabled
                } else {
                    hardwareAvailable = false
                }
            } else {
                hardwareAvailable = true
            }
            let permission = HTMLAppBridgeRegistry.permission(for: name)
            value["implemented"] = true
            value["available"] = appID != "PREVIEW" && hardwareAvailable
            value["hostPolicy"] = permission.map {
                HTMLPermissionStore.choice(for: $0, appID: appID).rawValue
            } ?? "not_required"
            value["availabilityNote"] = "Available means compiled and supported by available hardware; it does not grant host permission or prove iOS authorization. Check permissions.status."
            resolve(id, value: value)
        case "permissions.status":
            guard let name = args["permission"] as? String,
                  let permission = HTMLPermission(rawValue: name) else {
                reject(id, code: "invalid_arguments", message: "Provide a supported permission name.")
                return
            }
            let policy = HTMLPermissionStore.choice(for: permission, appID: appID)
            Task { [weak self] in
                guard let self else { return }
                let systemStatus = await HTMLAppSystemPermissionStatus.read(for: permission)
                let systemDenied = systemStatus == "denied" || systemStatus == "restricted"
                let available = self.appID != "PREVIEW" && systemStatus != "unavailable"
                self.resolve(id, value: [
                    "permission": name,
                    "hostPolicy": policy.rawValue,
                    "systemAuthorization": systemStatus,
                    "available": available,
                    "canRequest": available && policy != .deny && !systemDenied,
                    "settingsRequired": policy == .deny || systemDenied,
                    "note": "Host consent and iOS system consent are independent. Unknown and per_data_type states require the actual framework operation to check authorization."
                ] as [String: Any])
            }
        case "permissions.openSettings":
            guard let url = URL(string: UIApplication.openSettingsURLString) else {
                reject(id, code: "settings_unavailable", message: "Could not open iOS settings.")
                return
            }
            UIApplication.shared.open(url) { [weak self] success in
                Task { @MainActor in
                    self?.resolve(id, value: ["opened": success])
                }
            }
        case "permissions.request":
            guard let name = args["permission"] as? String,
                  let permission = HTMLPermission(rawValue: name) else {
                reject(id, code: "invalid_arguments", message: "Provide a supported permission name.")
                return
            }
            withPermission(permission, id: id) { [weak self] in
                self?.resolve(id, value: [
                    "permission": name, "hostAllowed": true,
                    "systemAuthorization": "unknown"
                ])
            }
        case "ui.glassShow":
            guard #available(iOS 26.0, *), let webView else {
                reject(id, code: "unsupported_os", message: "Native Liquid Glass requires iOS 26.")
                return
            }
            guard let x = (args["x"] as? NSNumber)?.doubleValue,
                  let y = (args["y"] as? NSNumber)?.doubleValue,
                  let width = (args["width"] as? NSNumber)?.doubleValue,
                  let height = (args["height"] as? NSNumber)?.doubleValue,
                  [x, y, width, height].allSatisfy({ $0.isFinite }),
                  width >= 1, height >= 1, width <= 1200, height <= 240,
                  abs(x) <= 2000, abs(y) <= 2000 else {
                reject(id, code: "invalid_glass_bounds", message: "Provide a small, finite viewport rectangle.")
                return
            }
            let frame = CGRect(x: x, y: y, width: width, height: height).intersection(webView.bounds)
            guard !frame.isEmpty else {
                clearLiquidGlass()
                resolve(id, value: ["visible": false])
                return
            }
            let glass = liquidGlassView ?? UIVisualEffectView(effect: UIGlassEffect(style: .regular))
            glass.frame = frame
            glass.layer.cornerRadius = min(22, frame.height / 2)
            glass.layer.cornerCurve = .continuous
            glass.clipsToBounds = true
            glass.isUserInteractionEnabled = false
            glass.accessibilityElementsHidden = true
            if glass.superview == nil { webView.addSubview(glass) }
            liquidGlassView = glass
            resolve(id, value: ["visible": true])
        case "ui.glassHide":
            clearLiquidGlass()
            resolve(id, value: ["visible": false])
        case "ui.controls":
            guard let fields = HTMLAppNativeControl.parse(args["fields"]) else {
                reject(id, code: "invalid_arguments", message: "Provide 1 to 16 valid native controls with distinct IDs.")
                return
            }
            guard nativeControls == nil, let window = webView?.window,
                  window.windowScene?.activationState == .foregroundActive,
                  let presenter = HTMLAppNativeUIService.presenter(for: appID),
                  presenter.viewIfLoaded?.window === window else {
                reject(id, code: "ui_unavailable", message: "Open native controls from a tap in the active saved app.")
                return
            }
            let session = HTMLAppNativeControlsSession(requestID: id) { [weak self] result in
                self?.nativeControls = nil
                self?.resolve(id, value: result)
            }
            nativeControls = session
            let title = String((args["title"] as? String ?? "Settings").prefix(100))
            session.present(from: presenter, title: title.isEmpty ? "Settings" : title, fields: fields)
        case "ui.alert", "ui.menu":
            let shown = HTMLAppNativeUIService.alert(args: args, appID: appID,
                                                     menu: method == "ui.menu") { [weak self] selection in
                self?.resolve(id, value: selection ?? ["cancelled": true])
            }
            if !shown {
                reject(id, code: "ui_unavailable", message: "Cannot present this native dialog now. Use a user tap and try again.")
            }
        case "ui.list":
            let shown = HTMLAppNativeListService.present(
                args: args, appID: appID
            ) { [weak self] selected in
                self?.resolve(id, value: selected)
            } onRefresh: { [weak self] sessionID in
                self?.emitNativeListRefresh(sessionID: sessionID)
            }
            if !shown {
                reject(id, code: "ui_unavailable",
                       message: "Cannot show the native list. Use a user tap, valid items and only one open list.")
            }
        case "ui.listUpdate":
            guard let result = HTMLAppNativeListService.update(args: args, appID: appID) else {
                reject(id, code: "invalid_arguments",
                       message: "No active native list or invalid item IDs. Provide at most 200 distinct items.")
                return
            }
            resolve(id, value: result)
        case "ui.listDismiss":
            let dismissed = HTMLAppNativeListService.dismiss(appID: appID)
            resolve(id, value: ["dismissed": dismissed])
        case "ui.colorPicker":
            let shown = HTMLAppNativeUIService.colorPicker(args: args, appID: appID) { [weak self] selected in
                self?.resolve(id, value: selected)
            }
            if !shown {
                reject(id, code: "ui_unavailable",
                       message: "Cannot present the native color picker now. Try after a deliberate tap.")
            }
        case "ui.datePicker":
            let shown = HTMLAppNativeUIService.datePicker(args: args, appID: appID) { [weak self] selection in
                self?.resolve(id, value: selection)
            }
            if !shown {
                reject(id, code: "ui_unavailable", message: "Cannot present the native date picker now. Use a user tap and try again.")
            }
        case "bridge.cancel":
            guard let target = args["targetID"] as? String, !target.isEmpty,
                  target != id else {
                reject(id, code: "invalid_arguments", message: "Provide a valid target request ID.")
                return
            }
            if let nativeControls, nativeControls.requestID == target {
                nativeControls.finish()
                resolve(id, value: ["cancelled": true])
                return
            }
            let task = aiTasks.removeValue(forKey: target) ?? networkTasks.removeValue(forKey: target)
            task?.cancel()
            resolve(id, value: ["cancelled": task != nil])
        case "network.status":
            resolve(id, value: HTMLAppNetworkStatus.shared.snapshot())
        case "network.allowedDomains":
            resolve(id, value: ["domains": HTMLAppNetworkDomainConsent.approved(for: appID)])
        case "network.revokeDomain":
            guard let host = args["host"] as? String, !host.isEmpty else {
                reject(id, code: "invalid_arguments", message: "Provide a domain to revoke.")
                return
            }
            HTMLAppNetworkDomainConsent.revoke(host: host.lowercased(), appID: appID)
            resolve(id, value: ["revoked": true])
        case "backend.subscribe", "backend.unsubscribe":
            withPermission(.notifications, id: id) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        guard let link = HTMLAppBackendStore.link(for: self.appID), link.sdkVersion == 2,
                              let session = args["session"] as? String, !session.isEmpty else {
                            throw HTMLAppBackendError(message: "Sign in to a backend resource before subscribing.")
                        }
                        let token: String = try await withCheckedThrowingContinuation { continuation in
                            HTMLAppRemotePushService.shared.register { continuation.resume(with: $0) }
                        }
                        let result = try await HTMLAppBackendAPI.raw("/v2/apps/" + link.appID + "/devices",
                            method: method == "backend.subscribe" ? "PUT" : "DELETE", key: link.readKey,
                            body: ["session": session, "deviceToken": token])
                        HTMLAppRuntimeSubscriptions.remember(localID: self.appID, session: session, remove: method == "backend.unsubscribe")
                        self.resolve(id, value: result)
                    } catch { self.reject(id, code: "backend_subscription_failed", message: error.localizedDescription) }
                }
            }
        case "backend.request":
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    guard let link = HTMLAppBackendStore.link(for: self.appID), link.sdkVersion == 2,
                          let path = args["path"] as? String,
                          path.range(of: #"^/[A-Za-z0-9_/?=&.~-]*$"#, options: .regularExpression) != nil,
                          !path.contains(".."), !path.hasPrefix("/_platform") else {
                        throw HTMLAppBackendError(message: "No connected runtime or invalid route.")
                    }
                    let method = args["method"] as? String ?? "GET"
                    guard ["GET", "POST", "PUT", "PATCH", "DELETE"].contains(method) else { throw HTMLAppBackendError(message: "Unsupported method.") }
                    let result = try await HTMLAppBackendAPI.runtimeRequest(link, path: path, method: method, body: args["body"] as? [String: Any], session: args["session"] as? String)
                    self.resolve(id, value: result)
                } catch { self.reject(id, code: "backend_request_failed", message: error.localizedDescription) }
            }
        case "backend.status":
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.appID != "PREVIEW" { await HTMLAppBackendProvisioning.flush() }
                let link = self.appID == "PREVIEW" ? nil : HTMLAppBackendStore.link(for: self.appID)
                if let link, link.sendKey != nil, UIApplication.shared.applicationState == .active {
                    try? await HTMLAppBackendProvisioning.registerPhoneIfReady(link)
                }
                if let link, link.sdkVersion == 2 {
                    do { self.resolve(id, value: try await HTMLAppBackendAPI.runtimeStatus(link)) }
                    catch { self.reject(id, code: "backend_status_failed", message: error.localizedDescription) }
                } else {
                    self.resolve(id, value: ["linked": link != nil, "sdkVersion": link == nil ? 0 : 1, "canNotify": link?.sendKey != nil])
                }
            }
        case "backend.read", "backend.notify":
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.appID != "PREVIEW" { await HTMLAppBackendProvisioning.flush() }
                guard self.appID != "PREVIEW", let link = HTMLAppBackendStore.link(for: self.appID) else {
                    self.reject(id, code: "backend_unlinked", message: HTMLAppBackendProvisioning.status(for: self.appID)
                                ?? "Enter your secret in Settings → Automatic backends to connect this app.")
                    return
                }
                self.performBackendOperation(id: id, method: method, args: args, link: link)
            }
        case "network.request":
            guard let host = HTMLAppNetworkBridge.validatedHost(args) else {
                reject(id, code: "invalid_url", message: "Only public HTTPS domain URLs without IP literals, LAN or embedded credentials are allowed.")
                return
            }
            withPermission(.network, id: id) { [weak self] in
                guard let self else { return }
                HTMLAppNetworkDomainConsent.request(host: host, appID: self.appID) { [weak self] approved in
                    guard let self else { return }
                    guard approved else {
                        self.reject(id, code: "domain_denied", message: "Network access to this domain was not approved.")
                        return
                    }
                    self.networkTasks[id] = Task { @MainActor [weak self] in
                        guard let self else { return }
                        defer { self.networkTasks.removeValue(forKey: id) }
                        do {
                            let result = try await HTMLAppNetworkBridge.perform(args)
                            guard !Task.isCancelled else { return }
                            self.resolve(id, value: result)
                        } catch is CancellationError {
                            self.reject(id, code: "cancelled", message: "Native network request was cancelled.")
                        } catch {
                            guard !Task.isCancelled else { return }
                            self.reject(id, code: "network_error", message: error.localizedDescription)
                        }
                    }
                }
            }
        case "device.battery":
            UIDevice.current.isBatteryMonitoringEnabled = true
            let device = UIDevice.current
            let level = device.batteryLevel
            let state: String
            switch device.batteryState {
            case .charging: state = "charging"
            case .full: state = "full"
            case .unplugged: state = "unplugged"
            default: state = "unknown"
            }
            let thermal: String
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: thermal = "nominal"
            case .fair: thermal = "fair"
            case .serious: thermal = "serious"
            case .critical: thermal = "critical"
            @unknown default: thermal = "unknown"
            }
            resolve(id, value: [
                "percentage": level < 0 ? NSNull() : NSNumber(value: Int((level * 100).rounded())),
                "charging": state == "charging" || state == "full",
                "batteryState": state, "thermalState": thermal
            ])
        case "device.brightness":
            withPermission(.displayControl, id: id) { [weak self] in
                guard let self else { return }
                if let level = args["level"] as? NSNumber {
                    if self.previousBrightness == nil { self.previousBrightness = UIScreen.main.brightness }
                    UIScreen.main.brightness = CGFloat(max(0, min(1, level.doubleValue)))
                }
                self.resolve(id, value: ["level": Double(UIScreen.main.brightness)])
            }
        case "motion.start":
            withPermission(.motion, id: id) { [weak self] in
                guard let self else { return }
                guard self.motionStream.isDeviceMotionAvailable else {
                    self.reject(id, code: "motion_unavailable", message: "Device motion is unavailable."); return
                }
                let hz = (args["frequency"] as? NSNumber)?.doubleValue ?? 30
                guard hz.isFinite else { self.reject(id, code: "invalid_frequency", message: "Frequency must be finite."); return }
                self.motionStream.stopDeviceMotionUpdates()
                self.motionStream.deviceMotionUpdateInterval = 1 / min(60, max(1, hz))
                self.motionStream.startDeviceMotionUpdates(to: .main) { [weak self] data, error in
                    guard let self else { return }
                    guard let data, error == nil else { self.motionStream.stopDeviceMotionUpdates(); return }
                    let payload: [String: Any] = ["timestamp": data.timestamp,
                        "acceleration": ["x": data.userAcceleration.x, "y": data.userAcceleration.y, "z": data.userAcceleration.z],
                        "gravity": ["x": data.gravity.x, "y": data.gravity.y, "z": data.gravity.z],
                        "rotationRate": ["x": data.rotationRate.x, "y": data.rotationRate.y, "z": data.rotationRate.z],
                        "attitude": ["roll": data.attitude.roll, "pitch": data.attitude.pitch, "yaw": data.attitude.yaw]]
                    guard let bytes = try? JSONSerialization.data(withJSONObject: payload),
                          let json = String(data: bytes, encoding: .utf8) else { return }
                    self.webView?.evaluateJavaScript("window.dispatchEvent(new CustomEvent('htmlapp:motion',{detail:\(json)}));")
                }
                self.resolve(id, value: ["started": true, "frequency": min(60, max(1, hz))])
            }
        case "motion.stop":
            motionStream.stopDeviceMotionUpdates()
            resolve(id, value: ["stopped": true])
        case "motion.pedometer":
            withPermission(.motion, id: id) { [weak self] in
                guard let self else { return }
                guard CMPedometer.isStepCountingAvailable() else {
                    self.reject(id, code: "pedometer_unavailable",
                                message: "This device does not support step-count history.")
                    return
                }
                let days = min(7, max(1, (args["days"] as? NSNumber)?.intValue ?? 1))
                let today = Calendar.current.startOfDay(for: Date())
                guard let start = Calendar.current.date(byAdding: .day, value: 1 - days, to: today) else {
                    self.reject(id, code: "invalid_date", message: "Could not calculate the date range.")
                    return
                }
                self.pedometer.queryPedometerData(from: start, to: Date()) { [weak self] data, error in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if error != nil || data == nil {
                            self.reject(id, code: "motion_denied",
                                message: "Steps were unavailable; allow Motion & Fitness in iOS Settings.")
                            return
                        }
                        guard let data else { return }
                        self.resolve(id, value: [
                            "steps": data.numberOfSteps.intValue,
                            "distanceMeters": data.distance?.doubleValue as Any? ?? NSNull(),
                            "floorsAscended": data.floorsAscended?.intValue as Any? ?? NSNull(),
                            "days": days
                        ])
                    }
                }
            }
        case "motion.altitude":
            withPermission(.motion, id: id) { [weak self] in
                guard let self else { return }
                guard CMAltimeter.isRelativeAltitudeAvailable() else {
                    self.reject(id, code: "altimeter_unavailable",
                                message: "This device has no barometer.")
                    return
                }
                self.altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] reading, error in
                    guard let self else { return }
                    self.altimeter.stopRelativeAltitudeUpdates()
                    guard let reading, error == nil else {
                        self.reject(id, code: "altimeter_failed", message: "Barometer reading unavailable.")
                        return
                    }
                    self.resolve(id, value: [
                        "relativeAltitudeMeters": reading.relativeAltitude.doubleValue,
                        "pressureKPa": reading.pressure.doubleValue
                    ])
                }
            }
        case "device.torch":
            withPermission(.camera, id: id) { [weak self] in
                guard let self else { return }
                Task {
                    let status = AVCaptureDevice.authorizationStatus(for: .video)
                    var permitted = status == .authorized
                    if status == .notDetermined {
                        permitted = await AVCaptureDevice.requestAccess(for: .video)
                    }
                    guard permitted else {
                        self.reject(id, code: "camera_denied", message: "Camera access must be allowed in iOS Settings.")
                        return
                    }
                    guard let camera = AVCaptureDevice.default(for: .video), camera.hasTorch else {
                        self.reject(id, code: "torch_unavailable", message: "There is no supported flashlight on this device.")
                        return
                    }
                    do {
                        try camera.lockForConfiguration()
                        defer { camera.unlockForConfiguration() }
                        camera.torchMode = (args["enabled"] as? Bool ?? false) ? .on : .off
                        self.resolve(id, value: ["enabled": camera.isTorchActive])
                    } catch {
                        self.reject(id, code: "torch_failed", message: "Flashlight could not be configured.")
                    }
                }
            }
        case "symbols.search":
            let query = (args["query"] as? String ?? "").lowercased()
            let names = HTMLAppSymbolCatalog.search(query).filter { UIImage(systemName: $0) != nil }
            let exact = !query.isEmpty && UIImage(systemName: query) != nil ? [query] : []
            resolve(id, value: ["names": Array((exact + names.filter { !exact.contains($0) }).prefix(200))])
        case "symbols.render":
            let name = args["name"] as? String ?? ""
            guard let image = UIImage(systemName: name)?.withTintColor(.black, renderingMode: .alwaysOriginal),
                  let data = image.pngData() else {
                reject(id, code: "unsupported_symbol", message: "This SF Symbol is unavailable on this iOS version.")
                return
            }
            resolve(id, value: ["dataURL": "data:image/png;base64," + data.base64EncodedString()])

        case "device.keepAwake":
            withPermission(.displayControl, id: id) { [weak self] in
                guard let self else { return }
                if self.previousIdleTimerDisabled == nil { self.previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled }
                UIApplication.shared.isIdleTimerDisabled = args["enabled"] as? Bool ?? false
                self.resolve(id, value: ["enabled": UIApplication.shared.isIdleTimerDisabled])
            }
        case "clipboard.readText":
            withPermission(.clipboard, id: id) { [weak self] in
                guard let self else { return }
                self.resolve(id, value: ["text": UIPasteboard.general.string ?? ""])
            }
        case "clipboard.writeText":
            withPermission(.clipboard, id: id) { [weak self] in
                guard let self else { return }
                UIPasteboard.general.string = args["text"] as? String ?? ""
                self.resolve(id, value: ["written": true])
            }
        case "gamepad.list":
            resolve(id, value: ["controllers": gamepads.list()])
        case "gamepad.start":
            guard appID != "PREVIEW" else {
                reject(id, code: "preview_restricted", message: "Live gamepads are unavailable in preview.")
                return
            }
            resolve(id, value: ["controllers": gamepads.start { [weak self] state in
                self?.emitGamepadEvent(state)
            }])
        case "gamepad.stop":
            gamepads.stop()
            resolve(id, value: ["stopped": true])
        case "haptics.pattern":
            guard let pulses = args["pulses"] as? [[String: Any]] else {
                reject(id, code: "invalid_arguments", message: "Provide a bounded array of haptic pulses.")
                return
            }
            do {
                resolve(id, value: try coreHaptics.play(pulses))
            } catch {
                reject(id, code: "haptics_failed", message: error.localizedDescription)
            }
        case "haptics.play":
            let values = (args["pattern"] as? [NSNumber])?.map { $0.intValue } ?? [8]
            HTMLHapticsBridge.perform(pattern: values)
            resolve(id, value: ["played": true])
        case "share.present":
            presentShare(id: id, args: args)
        case "system.open":
            withPermission(.externalApps, id: id) { [weak self] in
                self?.openURL(id: id, value: args["url"] as? String ?? "")
            }
        case "nfc.available":
            resolve(id, value: ["available": HTMLAppNFCReader.available])
        case "nfc.writeText":
            withPermission(.nfc, id: id) { [weak self] in
                guard let self else { return }
                guard let text = args["text"] as? String,
                      !text.isEmpty, text.utf8.count <= 2048 else {
                    self.reject(id, code: "invalid_arguments", message: "Provide at most 2048 UTF-8 bytes of NDEF text.")
                    return
                }
                guard let presenter = self.topViewController() else {
                    self.reject(id, code: "presentation_failed", message: "Cannot present NFC write confirmation.")
                    return
                }
                let alert = UIAlertController(
                    title: "Write NFC Tag?",
                    message: "This saved app wants to replace the data on a nearby NFC tag with its text. Existing tag data may be permanently lost.",
                    preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
                    self?.reject(id, code: "cancelled", message: "NFC write cancelled.")
                })
                alert.addAction(UIAlertAction(title: "Continue", style: .default) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        do {
                            let written = try await self.nfcReader.writeText(text)
                            self.resolve(id, value: ["written": written])
                        } catch {
                            self.reject(id, code: "nfc_write_failed", message: error.localizedDescription)
                        }
                    }
                })
                presenter.present(alert, animated: true)
            }
        case "nfc.readNDEF":
            withPermission(.nfc, id: id) { [weak self] in
                guard let self else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let records = try await self.nfcReader.read()
                        self.resolve(id, value: ["records": records])
                    } catch {
                        self.reject(id, code: "nfc_unavailable", message: "NFC scanning was cancelled, denied, or unavailable.")
                    }
                }
            }
        case "health.available":
            resolve(id, value: ["available": HTMLAppHealthReader.available])
        case "health.range":
            withPermission(.health, id: id) { [weak self] in
                guard let self else { return }
                guard let quantity = args["quantity"] as? String,
                      let start = args["start"] as? Double,
                      let end = args["end"] as? Double,
                      start.isFinite, end.isFinite,
                      start < end, end - start <= 366 * 86_400 else {
                    self.reject(id, code: "invalid_arguments", message: "Provide quantity, start and end Unix timestamps for up to 366 days.")
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let result = try await HTMLAppHealthReader().readRange(
                            quantity, start: Date(timeIntervalSince1970: start),
                            end: Date(timeIntervalSince1970: end))
                        self.resolve(id, value: result)
                    } catch {
                        self.reject(id, code: "health_unavailable", message: error.localizedDescription)
                    }
                }
            }
        case "health.today":
            withPermission(.health, id: id) { [weak self] in
                guard let self else { return }
                guard let quantity = args["quantity"] as? String else {
                    self.reject(id, code: "invalid_arguments", message: "Provide quantity: steps, distance, or activeEnergy.")
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let result = try await HTMLAppHealthReader().readToday(quantity)
                        self.resolve(id, value: result)
                    } catch {
                        self.reject(id, code: "health_unavailable", message: "Health access is not available or was not authorized for this data type.")
                    }
                }
            }
        case "location.roadSpeedLimit":
            withPermission(.location, id: id) { [weak self] in
                guard let self else { return }
                self.withPermission(.roadData, id: id) { [weak self] in
                    guard let self else { return }
                    guard let latitude = args["latitude"] as? Double,
                          let longitude = args["longitude"] as? Double,
                          latitude.isFinite, longitude.isFinite,
                          (-90...90).contains(latitude), (-180...180).contains(longitude) else {
                        self.reject(id, code: "invalid_coordinates", message: "Valid coordinates are required.")
                        return
                    }
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        do {
                            let result = try await HTMLAppRoadDataLookup.shared.speedLimit(
                                appID: self.appID, latitude: latitude, longitude: longitude)
                            self.resolve(id, value: result)
                        } catch let error as HTMLAppRoadDataLookup.LookupError {
                            let code: String
                            switch error {
                            case .rateLimited: code = "road_data_rate_limited"
                            case .invalidCoordinates: code = "invalid_coordinates"
                            case .unavailable: code = "road_data_provider_unavailable"
                            }
                            self.reject(id, code: code, message: error.localizedDescription)
                        } catch {
                            self.reject(id, code: "road_data_provider_unavailable", message: "Mapped road data request failed. Check connectivity and try again.")
                        }
                    }
                }
            }
        case "location.backgroundEnable", "location.backgroundStatus", "location.backgroundRead":
            withPermission(.location, id: id) { [weak self] in
                guard let self else { return }
                if method == "location.backgroundEnable" {
                    self.resolve(id, value: HTMLAppBackgroundLocation.enable(appID: self.appID, distance: (args["distanceMeters"] as? NSNumber)?.doubleValue ?? 25))
                } else if method == "location.backgroundRead" {
                    self.resolve(id, value: ["samples": HTMLAppBackgroundLocation.read(appID: self.appID)])
                } else { self.resolve(id, value: HTMLAppBackgroundLocation.status(appID: self.appID)) }
            }
        case "location.backgroundDisable":
            resolve(id, value: HTMLAppBackgroundLocation.disable(appID: appID))
        case "location.distance":
            guard let lat1 = args["latitude1"] as? Double,
                  let lon1 = args["longitude1"] as? Double,
                  let lat2 = args["latitude2"] as? Double,
                  let lon2 = args["longitude2"] as? Double else {
                reject(id, code: "invalid_coordinates", message: "Two coordinate pairs are required.")
                return
            }
            do {
                resolve(id, value: try HTMLAppAddressLookup.distance(
                    latitude1: lat1, longitude1: lon1,
                    latitude2: lat2, longitude2: lon2))
            } catch {
                reject(id, code: "invalid_coordinates", message: error.localizedDescription)
            }
        case "location.geocode":
            guard let query = args["query"] as? String,
                  (2...180).contains(query.trimmingCharacters(in: .whitespacesAndNewlines).count) else {
                reject(id, code: "invalid_arguments", message: "Provide a 2–180 character place or address.")
                return
            }
            withPermission(.location, id: id) { [weak self] in
                guard let self else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        self.resolve(id, value: try await HTMLAppAddressLookup.geocode(query))
                    } catch {
                        self.reject(id, code: "geocode_unavailable", message: error.localizedDescription)
                    }
                }
            }
        case "location.reverseGeocode":
            withPermission(.location, id: id) { [weak self] in
                guard let self else { return }
                guard let latitude = args["latitude"] as? Double,
                      let longitude = args["longitude"] as? Double,
                      latitude.isFinite, longitude.isFinite,
                      (-90...90).contains(latitude), (-180...180).contains(longitude) else {
                    self.reject(id, code: "invalid_coordinates", message: "Valid latitude and longitude are required.")
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let result = try await HTMLAppAddressLookup.reverse(latitude: latitude, longitude: longitude)
                        self.resolve(id, value: result)
                    } catch {
                        self.reject(id, code: "geocode_unavailable", message: "Apple could not determine a street address at these coordinates. Check connectivity or try again.")
                    }
                }
            }
        case "scene.show":
            guard appID != "PREVIEW", let webView else { reject(id, code: "preview_unavailable", message: "Native scenes require a saved app."); return }
            let present = { [weak self] in
                guard let self else { return }
                do {
                    if self.nativeScene == nil { self.nativeScene = HTMLAppNativeScene(webView: webView) }
                    try self.nativeScene?.show(args)
                    self.resolve(id, value: ["visible": true])
                } catch { self.reject(id, code: "scene_failed", message: error.localizedDescription) }
            }
            if args["ar"] as? Bool == true {
                withPermission(.camera, id: id) { [weak self] in
                    Task { @MainActor in
                        let status = AVCaptureDevice.authorizationStatus(for: .video)
                        var allowed = status == .authorized
                        if status == .notDetermined { allowed = await AVCaptureDevice.requestAccess(for: .video) }
                        if allowed { present() }
                        else { self?.reject(id, code: "camera_denied", message: "AR requires camera permission.") }
                    }
                }
            } else { present() }
        case "scene.hide":
            nativeScene?.shutdown(); nativeScene = nil
            resolve(id, value: ["hidden": true])
        case "map.nearbyPlaces", "map.drivingETA", "map.walkingRoute":
            guard let latitude = args["latitude"] as? Double, let longitude = args["longitude"] as? Double,
                  CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: latitude, longitude: longitude)) else {
                reject(id, code: "invalid_coordinates", message: "Provide valid latitude and longitude.")
                return
            }
            let origin = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let destination: CLLocationCoordinate2D?
            if let lat = args["destinationLatitude"] as? Double, let lon = args["destinationLongitude"] as? Double {
                destination = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            } else { destination = nil }
            if method == "map.nearbyPlaces" {
                guard let query, (2...120).contains(query.count) else {
                    reject(id, code: "invalid_arguments", message: "Provide a 2–120 character place name or category.")
                    return
                }
            } else {
                guard let destination, CLLocationCoordinate2DIsValid(destination) else {
                    reject(id, code: "invalid_coordinates", message: "Provide a valid destination.")
                    return
                }
            }
            withPermission(.location, id: id) { [weak self] in
                guard let self else { return }
                guard UIApplication.shared.applicationState == .active else {
                    self.reject(id, code: "foreground_required", message: "Open the app to look up places or directions.")
                    return
                }
                guard self.activeMapLookups.insert(method).inserted else {
                    self.reject(id, code: "map_lookup_in_progress", message: "Wait for the current Apple Maps lookup to finish.")
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.activeMapLookups.remove(method) }
                    do {
                        if method == "map.nearbyPlaces", let query {
                            let places = try await HTMLAppPlaceLookup.nearby(query: query, latitude: latitude, longitude: longitude)
                            self.resolve(id, value: places.map(\.payload))
                        } else if let destination {
                            if method == "map.walkingRoute" {
                                self.resolve(id, value: try await HTMLAppPlaceLookup.walkingRoute(from: origin, to: destination))
                            } else {
                                self.resolve(id, value: try await HTMLAppPlaceLookup.drivingETA(from: origin, to: destination))
                            }
                        }
                    } catch let error as MKError where error.code == .loadingThrottled {
                        self.reject(id, code: "map_lookup_throttled", message: "Apple Maps is limiting requests. Wait a moment and try again.")
                    } catch {
                        self.reject(id, code: "map_lookup_unavailable", message: "Apple Maps could not complete the lookup. Check connectivity and try again.")
                    }
                }
            }
        case "map.embed":
            guard appID != "PREVIEW", let webView else { reject(id, code: "preview_unavailable", message: "Embedded maps require a saved app."); return }
            do {
                if embeddedMap == nil { embeddedMap = HTMLAppEmbeddedMap(webView: webView) }
                try embeddedMap?.show(args)
                resolve(id, value: ["visible": true])
            } catch { embeddedMap?.hide(); reject(id, code: "invalid_map", message: error.localizedDescription) }
        case "map.hide":
            embeddedMap?.hide(); embeddedMap = nil
            resolve(id, value: ["hidden": true])
        case "map.show":
            withPermission(.location, id: id) { [weak self] in
                guard let self else { return }
                guard let presenter = self.topViewController() else {
                    self.reject(id, code: "presentation_failed", message: "No foreground view controller is available.")
                    return
                }
                if HTMLAppNativeMapPresenter.show(args, from: presenter) {
                    self.resolve(id, value: ["presented": true])
                } else {
                    self.reject(id, code: "invalid_region", message: "Provide valid latitude and longitude in region.")
                }
            }
        case "externalApps.maps":
            withPermission(.externalApps, id: id) { [weak self] in
                self?.openMaps(id: id, args: args)
            }
        case "externalApps.shortcuts":
            withPermission(.externalApps, id: id) { [weak self] in
                self?.runShortcut(id: id, args: args)
            }
        case "files.pick":
            withPermission(.files, id: id) { [weak self] in self?.pickFiles(id: id, args: args) }
        case "files.read":
            withPermission(.files, id: id) { [weak self] in self?.readPickedPhoto(id: id, args: args, namespace: "files") }
        case "contacts.pick":
            withPermission(.contacts, id: id) { [weak self] in self?.pickContact(id: id) }
        case "contacts.list":
            withPermission(.contacts, id: id) { [weak self] in self?.listContacts(id: id, args: args) }
        case "contacts.create":
            withPermission(.contacts, id: id) { [weak self] in self?.createContact(id: id, args: args) }
        case "drawing.open":
            guard appID != "PREVIEW" else {
                reject(id, code: "preview_restricted", message: "Native drawing is unavailable in preview.")
                return
            }
            guard drawingPresenter == nil, let presenter = topViewController() else {
                reject(id, code: "presentation_failed", message: "A drawing sheet is already open or cannot be presented.")
                return
            }
            let drawing = HTMLAppDrawingPresenter(
                root: SourceCache.shared.baseURL(appID: appID)) { [weak self] result in
                guard let self else { return }
                self.drawingPresenter = nil
                switch result {
                case .success(let data): self.resolve(id, value: data)
                case .failure(let error): self.reject(id, code: "drawing_cancelled", message: error.localizedDescription)
                }
            }
            drawingPresenter = drawing
            let navigation = UINavigationController(rootViewController: drawing)
            navigation.modalPresentationStyle = .fullScreen
            navigation.isModalInPresentation = true
            presenter.present(navigation, animated: true)
        case "documents.scan":
            withPermission(.camera, id: id) { [weak self] in
                guard let self else { return }
                guard self.documentScanner == nil else {
                    self.reject(id, code: "scanner_busy", message: "A document scan is already open.")
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let status = AVCaptureDevice.authorizationStatus(for: .video)
                    var granted = status == .authorized
                    if status == .notDetermined {
                        granted = await AVCaptureDevice.requestAccess(for: .video)
                    }
                    guard granted else {
                        self.reject(id, code: "camera_denied", message: "Allow camera access in iOS Settings to scan documents.")
                        return
                    }
                    guard let presenter = self.topViewController() else {
                        self.reject(id, code: "presentation_failed", message: "No view controller can present the scanner.")
                        return
                    }
                    let scanner = HTMLAppDocumentScanner(
                        root: SourceCache.shared.baseURL(appID: self.appID)) { [weak self] result in
                        guard let self else { return }
                        self.documentScanner = nil
                        switch result {
                        case .success(let pages): self.resolve(id, value: ["pages": pages])
                        case .failure(let error): self.reject(id, code: "scan_failed", message: error.localizedDescription)
                        }
                    }
                    self.documentScanner = scanner
                    do { try scanner.present(from: presenter) }
                    catch {
                        self.documentScanner = nil
                        self.reject(id, code: "scan_unavailable", message: error.localizedDescription)
                    }
                }
            }
        case "photos.pick":
            withPermission(.photoLibrary, id: id) { [weak self] in self?.pickPhotos(id: id, args: args) }
        case "photos.read":
            readPickedPhoto(id: id, args: args)
        case "photos.save":
            withPermission(.photoLibrary, id: id) { [weak self] in self?.savePhotoLibraryAsset(id: id, args: args) }
        case "calendar.createEvent":
            withPermission(.calendar, id: id) { [weak self] in self?.createEvent(id: id, args: args) }
        case "calendar.events":
            withPermission(.calendar, id: id) { [weak self] in self?.listEvents(id: id, args: args) }
        case "calendar.updateEvent":
            withPermission(.calendar, id: id) { [weak self] in self?.updateEvent(id: id, args: args) }
        case "calendar.deleteEvent":
            withPermission(.calendar, id: id) { [weak self] in self?.deleteEvent(id: id, args: args) }
        case "reminders.create":
            withPermission(.reminders, id: id) { [weak self] in self?.createReminder(id: id, args: args) }
        case "reminders.list":
            withPermission(.reminders, id: id) { [weak self] in self?.listReminders(id: id, args: args) }
        case "reminders.update":
            withPermission(.reminders, id: id) { [weak self] in self?.updateReminder(id: id, args: args) }
        case "reminders.delete":
            withPermission(.reminders, id: id) { [weak self] in self?.deleteReminder(id: id, args: args) }
        case "notifications.installSound":
            withPermission(.notifications, id: id) { [weak self] in self?.installNotificationSound(id: id, args: args) }
        case "notifications.schedule":
            withPermission(.notifications, id: id) { [weak self] in self?.scheduleNotification(id: id, args: args) }
        case "notifications.cancel":
            cancelNotifications(id: id, args: args)
        case "notifications.pendingActions":
            resolve(id, value: ["actions": appID == "PREVIEW" ? [] : HTMLAppNotificationActionStore.drain(appID: appID)])
        case "biometrics.authenticate":
            withPermission(.biometrics, id: id) { [weak self] in self?.authenticate(id: id, args: args) }
        case "secureStorage.set":
            secureStorageSet(id: id, args: args)
        case "secureStorage.get":
            secureStorageGet(id: id, args: args)
        case "secureStorage.remove":
            secureStorageRemove(id: id, args: args)
        case "keyboard.configure":
            configureKeyboard(id: id, args: args)
        case "keyboard.status":
            let current = HTMLAppKeyboardStore.load()
            resolve(id, value: [
                "available": HTMLAppKeyboardStore.isAvailable,
                "published": current != nil,
                "isThisApp": current?.appID == appID,
                "name": current?.name ?? "",
                "turnedOn": HTMLAppKeyboardStore.lastSeen != nil,
                "setupSteps": "Settings > General > Keyboard > Keyboards > Add New Keyboard > HTMLApp Keyboard, then tap HTMLApp Keyboard and turn on Allow Full Access"
            ])
        case "keyboard.remove":
            guard appID != "PREVIEW" else { resolve(id, value: ["removed": false, "preview": true]); return }
            HTMLAppKeyboardStore.remove(ownedBy: appID)
            resolve(id, value: ["removed": true])
        case "linkedApps.list":
            linkedAppsList(id: id)
        case "linkedApps.read", "linkedApps.all", "linkedApps.write", "linkedApps.remove", "linkedApps.db":
            linkedAppsCall(method, id: id, args: args)
        case "appStorage.get":
            portableDataGet(id: id, args: args)
        case "appStorage.set":
            portableDataSet(id: id, args: args)
        case "appStorage.remove":
            portableDataRemove(id: id, args: args)
        case "appStorage.all":
            portableDataAll(id: id)
        case "appStorage.clear":
            do {
                try HTMLAppPortableDataStore.clearChecked(appID: appID)
                resolve(id, value: ["cleared": true])
            } catch {
                reject(id, code: "storage_write_failed", message: "Could not clear saved app data. Try again after freeing device storage.")
            }
        case "controls.configure":
            configureSystemControls(id: id, args: args)
        case "controls.read":
            if #available(iOS 18.0, *), appID != "PREVIEW" {
                do { resolve(id, value: try HTMLAppSystemControlService.snapshot(appID: appID)) }
                catch { reject(id, code: "control_read_failed", message: error.localizedDescription) }
            } else { reject(id, code: "unsupported_ios", message: "System controls require a saved app on iOS 18 or later.") }
        case "controls.set":
            if #available(iOS 18.0, *), appID != "PREVIEW" {
                do {
                    let values = try HTMLAppSystemControlService.values(args["values"] ?? [String: Any]())
                    try HTMLAppSystemControlStore.set(appID: appID, values: values)
                    resolve(id, value: try HTMLAppSystemControlService.snapshot(appID: appID))
                } catch { reject(id, code: "control_write_failed", message: error.localizedDescription) }
            } else { reject(id, code: "unsupported_ios", message: "System controls require a saved app on iOS 18 or later.") }
        case "controls.acknowledge":
            guard #available(iOS 18.0, *), appID != "PREVIEW", let ids = args["ids"] as? [String], ids.count <= 64 else {
                reject(id, code: "invalid_arguments", message: "Provide up to 64 event IDs in a saved app on iOS 18 or later.")
                return
            }
            do {
                try HTMLAppSystemControlStore.repository().mutate { document in
                    document.events.removeAll { $0.appID == appID && ids.contains($0.id) }
                }
                resolve(id, value: ["acknowledged": true])
            } catch { reject(id, code: "control_write_failed", message: error.localizedDescription) }
        case "controls.remove":
            guard #available(iOS 18.0, *), appID != "PREVIEW" else {
                reject(id, code: "unsupported_ios", message: "System controls require a saved app on iOS 18 or later.")
                return
            }
            do {
                try HTMLAppSystemControlStore.remove(appID: appID)
                resolve(id, value: ["removed": true])
            } catch { reject(id, code: "control_write_failed", message: error.localizedDescription) }
        case "liveActivities.perform":
            guard #available(iOS 16.2, *), let activityID = args["id"] as? String,
                  let action = args["action"] as? String, ["pause", "resume", "complete"].contains(action) else {
                reject(id, code: "invalid_arguments", message: "Provide an activity ID and pause, resume or complete action on iOS 16.2 or later.")
                return
            }
            withPermission(.liveActivities, id: id) { [weak self] in
                guard let self else { return }
                Task {
                    do {
                        try await HTMLAppSystemControlExecutor.shared.activityAction(appID: self.appID,
                            activityID: activityID, kind: "activity." + action)
                        self.resolve(id, value: ["updated": true])
                    } catch { self.reject(id, code: "live_activity_failed", message: error.localizedDescription) }
                }
            }
        case "liveActivities.start":
            if #available(iOS 16.2, *) {
                withPermission(.liveActivities, id: id) { [weak self] in
                    guard let self else { return }
                    do {
                        let info = try HTMLAppLiveActivityService.start(appID: self.appID, args: args)
                        self.resolve(id, value: info)
                    } catch { self.reject(id, code: "live_activity_failed", message: error.localizedDescription) }
                }
            } else {
                reject(id, code: "unsupported_ios", message: "Live Activities require iOS 16.2 or later.")
            }
        case "liveActivities.update":
            if #available(iOS 16.2, *) {
                withPermission(.liveActivities, id: id) { [weak self] in
                    guard let self else { return }
                    Task {
                        do {
                            let result = try await HTMLAppLiveActivityService.update(appID: self.appID, args: args)
                            self.resolve(id, value: result)
                        } catch { self.reject(id, code: "live_activity_failed", message: error.localizedDescription) }
                    }
                }
            } else {
                reject(id, code: "unsupported_ios", message: "Live Activities require iOS 16.2 or later.")
            }
        case "liveActivities.end":
            if #available(iOS 16.2, *) {
                Task {
                    do {
                        let result = try await HTMLAppLiveActivityService.end(appID: appID, args: args)
                        resolve(id, value: result)
                    } catch { reject(id, code: "live_activity_failed", message: error.localizedDescription) }
                }
            } else {
                reject(id, code: "unsupported_ios", message: "Live Activities require iOS 16.2 or later.")
            }
        case "liveActivities.list":
            if #available(iOS 16.2, *) {
                resolve(id, value: ["activities": HTMLAppLiveActivityService.list(appID: appID)])
            } else {
                resolve(id, value: ["activities": []])
            }
        case "widgets.configure":
            configureWidget(id: id, args: args)
        case "widgets.list":
            listWidgets(id: id)
        case "widgets.remove":
            removeWidget(id: id, args: args)
        case "widgets.reload":
            HTMLAppWidgetReloadCoordinator.request()
            resolve(id, value: ["reloaded": true])
        case "background.configure":
            guard let rawURL = args["url"] as? String,
                  let host = HTMLAppNetworkBridge.validatedHost(["url": rawURL]) else {
                reject(id, code: "invalid_url", message: "Scheduled refresh requires a public HTTPS DNS hostname.")
                return
            }
            withPermission(.network, id: id) { [weak self] in
                guard let self else { return }
                HTMLAppNetworkDomainConsent.request(host: host, appID: self.appID) {
                    [weak self] approved in
                    guard let self else { return }
                    guard approved else {
                        self.reject(id, code: "domain_denied",
                            message: "Scheduled network refresh needs approval for this domain.")
                        return
                    }
                    self.configureBackgroundJob(id: id, args: args)
                }
            }
        case "background.list":
            listBackgroundJobs(id: id)
        case "background.remove":
            removeBackgroundJob(id: id, args: args)
        case "background.refreshNow":
            refreshBackgroundJobNow(id: id, args: args)
        case "speech.speak":
            speak(id: id, args: args)
        case "speech.stop":
            speechSynthesizer.stopSpeaking(at: .immediate)
            resolve(id, value: ["stopped": true])
        default:
            reject(id, code: "unsupported_method", message: "Unknown native method: \(method)")
        }
    }

    private func configureSystemControls(id: String, args: [String: Any]) {
        guard #available(iOS 18.0, *), appID != "PREVIEW", webView?.window != nil else {
            reject(id, code: "unsupported_ios", message: "Publish controls from a saved app on iOS 18 or later.")
            return
        }
        do {
            let publication = try HTMLAppSystemControlService.parse(appID: appID, args: args)
            if publication.permissions.contains(.liveActivities), !ActivityAuthorizationInfo().areActivitiesEnabled {
                throw HTMLAppSystemControlError.unavailable
            }
            authorizeSystemControls(publication, index: 0, id: id)
        } catch { reject(id, code: "invalid_arguments", message: error.localizedDescription) }
    }

    @available(iOS 18.0, *)
    private func authorizeSystemControls(_ publication: HTMLAppSystemControlService.Publication, index: Int, id: String) {
        if index < publication.permissions.count {
            withPermission(publication.permissions[index], id: id) { [weak self] in
                self?.authorizeSystemControls(publication, index: index + 1, id: id)
            }
            return
        }
        if publication.permissions.contains(.notifications) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
                    guard allowed else { throw HTMLAppSystemControlError.permission }
                    self.publishSystemControls(publication, id: id)
                } catch { self.reject(id, code: "permission_denied", message: error.localizedDescription) }
            }
        } else { publishSystemControls(publication, id: id) }
    }

    @available(iOS 18.0, *)
    private func publishSystemControls(_ publication: HTMLAppSystemControlService.Publication, id: String) {
        do {
            try HTMLAppSystemControlStore.publish(appID: appID, definitions: publication.definitions, initial: publication.initial)
            resolve(id, value: ["published": true, "count": publication.definitions.count,
                "instructions": "Open Control Center, add HTMLApp Open, HTMLApp Button or HTMLApp Toggle, then choose the project and action."])
        } catch { reject(id, code: "control_write_failed", message: error.localizedDescription) }
    }

    /// Fires 'htmlapp:notification-action' for notification taps and action
    /// buttons recorded while the app wasn't running. Called after the page
    /// loads and whenever HTMLApp becomes active.
    func deliverPendingNotificationActions(after delay: TimeInterval = 0.8) {
        guard appID != "PREVIEW" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let webView = self.webView else { return }
            let actions = HTMLAppNotificationActionStore.drain(appID: self.appID)
            guard !actions.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: actions),
                  let json = String(data: data, encoding: .utf8) else { return }
            webView.evaluateJavaScript("(function(list){for(const detail of list){window.dispatchEvent(new CustomEvent('htmlapp:notification-action',{detail}));}})(\(json));")
        }
    }

    private func emitSystemControlState() {
        guard appID != "PREVIEW", let webView else { return }
        if #available(iOS 18.0, *),
           let snapshot = try? HTMLAppSystemControlService.snapshot(appID: appID),
           let bytes = try? JSONSerialization.data(withJSONObject: snapshot),
           let json = String(data: bytes, encoding: .utf8) {
            webView.evaluateJavaScript("window.dispatchEvent(new CustomEvent('htmlapp:controls',{detail:\(json)}));", completionHandler: nil)
        }
        if #available(iOS 16.2, *),
           let bytes = try? JSONSerialization.data(withJSONObject: ["activities": HTMLAppLiveActivityService.list(appID: appID)]),
           let json = String(data: bytes, encoding: .utf8) {
            webView.evaluateJavaScript("window.dispatchEvent(new CustomEvent('htmlapp:live-activities',{detail:\(json)}));", completionHandler: nil)
        }
    }

    private func withPermission(_ permission: HTMLPermission, id: String, action: @escaping @MainActor () -> Void) {
        guard appID != "PREVIEW" else {
            reject(id, code: "preview_restricted", message: "This native capability is unavailable in preview mode.")
            return
        }
        guard let permissionCoordinator else {
            reject(id, code: "bridge_unavailable", message: "The native permission coordinator is unavailable.")
            return
        }
        permissionCoordinator.requestHTMLPermission(permission) { [weak self] allowed in
            guard let self else { return }
            if allowed { action() }
            else { self.reject(id, code: "permission_denied", message: "\(permission.title) permission was denied for this HTML app.") }
        }
    }

    private func deviceInfo(id: String) {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let screen = UIScreen.main
        let batteryLevel = device.batteryLevel >= 0 ? Double(device.batteryLevel) : nil
        var payload: [String: Any] = [
            "name": device.name,
            "model": device.model,
            "systemName": device.systemName,
            "systemVersion": device.systemVersion,
            "idiom": device.userInterfaceIdiom == .pad ? "pad" : "phone",
            "screen": [
                "width": screen.bounds.width,
                "height": screen.bounds.height,
                "scale": screen.scale,
                "nativeScale": screen.nativeScale,
                "brightness": screen.brightness
            ],
            "batteryState": batteryStateName(device.batteryState),
            "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "thermalState": thermalStateName(ProcessInfo.processInfo.thermalState),
            "locale": Locale.current.identifier,
            "timeZone": TimeZone.current.identifier
        ]
        if let batteryLevel { payload["batteryLevel"] = batteryLevel }
        resolve(id, value: payload)
    }

    private func batteryStateName(_ state: UIDevice.BatteryState) -> String {
        switch state {
        case .charging: return "charging"
        case .full: return "full"
        case .unplugged: return "unplugged"
        default: return "unknown"
        }
    }

    private func thermalStateName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    private func presentShare(id: String, args: [String: Any]) {
        guard let presenter = topViewController() else {
            reject(id, code: "presentation_failed", message: "No active view controller is available.")
            return
        }
        var items: [Any] = []
        if let text = args["text"] as? String, !text.isEmpty { items.append(text) }
        if let rawURL = args["url"] as? String {
            if (rawURL.hasPrefix("native-imports/audio/") ||
                rawURL.hasPrefix("native-imports/videos/")),
               let file = localResourceURL(rawURL) {
                // Explicit user share sheet: export an app-owned recording
                // without exposing the file to an arbitrary website.
                items.append(file)
            } else if let url = URL(string: rawURL), url.scheme != nil {
                items.append(url)
            }
        }
        guard !items.isEmpty else {
            reject(id, code: "invalid_arguments", message: "Share requires text or url.")
            return
        }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        configurePopover(sheet, presenter: presenter)
        sheet.completionWithItemsHandler = { [weak self] activity, completed, _, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.reject(id, code: "share_failed", message: error.localizedDescription)
                } else {
                    self.resolve(id, value: ["completed": completed, "activity": activity?.rawValue ?? ""])
                }
            }
        }
        presenter.present(sheet, animated: true)
    }

    // MARK: Custom keyboard

    private func configureKeyboard(id: String, args: [String: Any]) {
        let html = args["html"] as? String ?? ""
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              html.utf8.count <= HTMLAppKeyboardStore.maximumBytes else {
            reject(id, code: "invalid_keyboard", message: "Keyboard HTML must be non-empty and at most 2 MB.")
            return
        }
        guard appID != "PREVIEW" else {
            // Drafts can't replace the user's active keyboard.
            resolve(id, value: ["published": false, "preview": true])
            return
        }
        guard HTMLAppKeyboardStore.isAvailable else {
            reject(id, code: "keyboard_unavailable", message: "This copy of HTMLApp was signed without a way to share data with its keyboard (no App Group or shared keychain in the certificate's profile). Re-sign it with a certificate whose profile includes an App Group or keychain access for its team.")
            return
        }
        let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let height = (args["height"] as? Double) ?? (args["height"] as? Int).map(Double.init) ?? 260
        let definition = HTMLAppKeyboardDefinition(
            appID: appID, appName: name.isEmpty ? "HTMLApp" : String(name.prefix(40)),
            name: name.isEmpty ? "HTMLApp Keyboard" : String(name.prefix(40)), html: html,
            height: min(HTMLAppKeyboardStore.maximumHeight, max(HTMLAppKeyboardStore.minimumHeight, height)),
            updatedAt: Date())
        guard HTMLAppKeyboardStore.save(definition) else {
            reject(id, code: "keyboard_write_failed", message: "The keyboard could not be saved. Free some storage and try again.")
            return
        }
        resolve(id, value: ["published": true, "turnedOn": HTMLAppKeyboardStore.lastSeen != nil])
    }

    // MARK: Linked apps (user-approved cross-app data)

    private func linkedScopes(_ provider: String) -> Set<HTMLAppLinkScope> {
        if appID == "PREVIEW" { return HTMLAppLinkStore.previewScopes[provider] ?? [] }
        return HTMLAppLinkStore.scopes(consumer: appID, provider: provider)
    }

    private func linkedAppsList(id: String) {
        let items: [[String: Any]]
        if appID == "PREVIEW" {
            items = HTMLAppLinkStore.previewScopes.map { entry in
                ["appID": entry.key, "name": HTMLAppLinkStore.previewNames[entry.key] ?? "",
                 "canWrite": entry.value.contains(.write)]
            }
        } else {
            items = HTMLAppLinkStore.links(for: appID).map { link in
                ["appID": link.providerID, "name": link.providerName, "canWrite": link.canWrite]
            }
        }
        resolve(id, value: ["apps": items])
    }

    private func linkedAppsCall(_ method: String, id: String, args: [String: Any]) {
        let provider = (args["appID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let scopes = linkedScopes(provider)
        guard !provider.isEmpty, provider != appID, scopes.contains(.read) else {
            reject(id, code: "not_linked", message: "This app isn't linked to that app. Ask Forge to connect them; the user approves each link.")
            return
        }
        let dbMethod = args["method"] as? String ?? ""
        let readOnlyDB: Set<String> = ["db.get", "db.query", "db.count", "db.search"]
        let writableDB: Set<String> = ["db.put", "db.delete"]
        if method == "linkedApps.db", !readOnlyDB.contains(dbMethod), !writableDB.contains(dbMethod) {
            reject(id, code: "unsupported_method", message: "linkedApps.db supports db.get, db.query, db.count, db.search, db.put and db.delete.")
            return
        }
        let writing = method == "linkedApps.write" || method == "linkedApps.remove" ||
            (method == "linkedApps.db" && writableDB.contains(dbMethod))
        if writing && !scopes.contains(.write) {
            reject(id, code: "read_only_link", message: "This link only allows reading the other app's data.")
            return
        }
        if writing && appID == "PREVIEW" {
            // Testing never changes another app's real data.
            resolve(id, value: ["saved": true, "simulated": true])
            return
        }
        let key = (args["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if method == "linkedApps.read" || method == "linkedApps.write" || method == "linkedApps.remove" {
            guard !key.isEmpty, key.count <= 200 else {
                reject(id, code: "invalid_key", message: "Portable app-data keys must be 1-200 characters.")
                return
            }
        }
        do {
            switch method {
            case "linkedApps.read":
                let stored = try HTMLAppPortableDataStore.allChecked(appID: provider)[key]
                resolve(id, value: ["value": stored as Any? ?? NSNull()])
            case "linkedApps.all":
                resolve(id, value: ["values": try HTMLAppPortableDataStore.allChecked(appID: provider)])
            case "linkedApps.write":
                let value = args["value"] as? String ?? ""
                guard value.utf8.count <= 4 * 1024 * 1024 else {
                    reject(id, code: "value_too_large", message: "One portable app-data value cannot exceed 4 MB.")
                    return
                }
                try HTMLAppPortableDataStore.setChecked(appID: provider, key: key, value: value)
                resolve(id, value: ["saved": true])
            case "linkedApps.remove":
                try HTMLAppPortableDataStore.removeChecked(appID: provider, key: key)
                resolve(id, value: ["removed": true])
            default:
                let dbArgs = args["args"] as? [String: Any] ?? [:]
                if dbMethod == "db.search" {
                    guard let collection = dbArgs["collection"] as? String, let text = dbArgs["text"] as? String else {
                        reject(id, code: "invalid_search", message: "Collection and text are required.")
                        return
                    }
                    let items = try HTMLAppDocumentDatabase.search(appID: provider, collection: collection, text: text,
                                                                   limit: dbArgs["limit"] as? Int ?? 50)
                    resolve(id, value: ["items": items])
                } else {
                    resolve(id, value: try HTMLAppDocumentDatabase.perform(appID: provider, method: dbMethod, args: dbArgs))
                }
            }
        } catch {
            reject(id, code: "linked_storage_failed", message: "The linked app's data could not be used. It may have been deleted or is out of space.")
        }
    }

    private func portableDataGet(id: String, args: [String: Any]) {
        let key = (args["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty, key.count <= 200 else {
            reject(id, code: "invalid_key", message: "Portable app-data keys must be 1-200 characters.")
            return
        }
        do {
            let stored = try HTMLAppPortableDataStore.allChecked(appID: appID)[key]
            resolve(id, value: ["value": stored as Any? ?? NSNull()])
        } catch { reject(id, code: "storage_read_failed", message: "Saved data could not be read. The original file was preserved.") }
    }

    private func portableDataSet(id: String, args: [String: Any]) {
        let key = (args["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let value = args["value"] as? String ?? ""
        guard !key.isEmpty, key.count <= 200 else {
            reject(id, code: "invalid_key", message: "Portable app-data keys must be 1-200 characters.")
            return
        }
        guard value.utf8.count <= 4 * 1024 * 1024 else {
            reject(id, code: "value_too_large", message: "One portable app-data value cannot exceed 4 MB.")
            return
        }
        do {
            try HTMLAppPortableDataStore.setChecked(appID: appID, key: key, value: value)
            resolve(id, value: ["saved": true])
        } catch {
            reject(id, code: "storage_write_failed", message: "Could not save app data. Check device storage and try again.")
        }
    }

    private func portableDataRemove(id: String, args: [String: Any]) {
        let key = (args["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else {
            reject(id, code: "invalid_key", message: "A portable app-data key is required.")
            return
        }
        do {
            try HTMLAppPortableDataStore.removeChecked(appID: appID, key: key)
            resolve(id, value: ["removed": true])
        } catch {
            reject(id, code: "storage_write_failed", message: "Could not remove saved app data.")
        }
    }

    private func portableDataAll(id: String) {
        do { resolve(id, value: ["values": try HTMLAppPortableDataStore.allChecked(appID: appID)]) }
        catch { reject(id, code: "storage_read_failed", message: "Saved data could not be read. The original file was preserved.") }
    }

    private func startOfflineSpeech(id: String) async {
        guard offlineSpeechID == nil else {
            reject(id, code: "speech_busy", message: "A transcription is already in progress.")
            return
        }
        offlineSpeechID = id
        await offlineSpeech.start(tapToStop: true)
        guard offlineSpeechID == id else { return }
        guard offlineSpeech.recording else {
            offlineSpeechID = nil
            reject(id, code: "speech_unavailable", message: offlineSpeech.status)
            return
        }
        offlineSpeech.offlineCompletion = { [weak self] result in
            guard let self, self.offlineSpeechID == id else { return }
            self.offlineSpeechID = nil
            self.offlineSpeechLimit?.cancel()
            switch result {
            case .success(let text): self.resolve(id, value: ["text": text, "final": true])
            case .failure: self.reject(id, code: "speech_error", message: self.offlineSpeech.status)
            }
        }
        offlineSpeechLimit = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 90_000_000_000) }
            catch { return }
            guard let self, self.offlineSpeechID == id, self.offlineSpeech.recording else { return }
            self.offlineSpeech.stop()
        }
    }

    private func validWidgetAction(_ value: Any?) -> HTMLAppWidgetAction? {
        guard let raw = value as? [String: Any],
              let actionID = validGeneratedIdentifier(raw["id"] as? String),
              let type = raw["type"] as? String,
              ["open", "route", "event"].contains(type) else { return nil }
        let route = raw["route"] as? String
        guard route == nil || route!.count <= 120 else { return nil }
        let payload: String?
        if let text = raw["payload"] as? String {
            payload = text
        } else if let object = raw["payload"], JSONSerialization.isValidJSONObject(object),
                  let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
                  let text = String(data: data, encoding: .utf8) {
            payload = text
        } else {
            payload = nil
        }
        guard payload == nil || payload!.utf8.count <= 2048 else { return nil }
        return HTMLAppWidgetAction(id: actionID, type: type, route: route, payload: payload)
    }

    private func configureWidget(id: String, args: [String: Any]) {
        if appID != "PREVIEW" { _ = HTMLAppProviderStorage.repairPreviouslyApprovedGroup() }
        guard let widgetID = validGeneratedIdentifier(args["id"] as? String),
              let snapshotArgs = args["snapshot"] as? [String: Any] else {
            reject(id, code: "invalid_arguments", message: "widgets.configure requires a safe id and snapshot object.")
            return
        }

        let existing = HTMLAppWidgetStore.definitions(appID: appID)
        if !existing.contains(where: { $0.widgetID == widgetID }), existing.count >= 8 {
            reject(id, code: "widget_limit", message: "One HTMLApp can publish at most 8 widgets.")
            return
        }

        let rawName = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = String((rawName.isEmpty ? "HTMLApp Widget" : rawName).prefix(80))
        let allowedFamilies: Set<String> = [
            "systemSmall", "systemMedium", "systemLarge", "systemExtraLarge",
            "accessoryInline", "accessoryCircular", "accessoryRectangular"
        ]
        let requestedFamilies = (args["families"] as? [String] ?? [])
            .filter { allowedFamilies.contains($0) }
        let families = requestedFamilies.isEmpty
            ? ["systemSmall", "systemMedium", "systemLarge"]
            : Array(requestedFamilies.prefix(7))

        guard let snapshot = widgetSnapshot(from: snapshotArgs) else {
            reject(id, code: "invalid_widget", message: "The widget snapshot contains invalid or oversized content.")
            return
        }
        if args["images"] != nil, appID != "PREVIEW" {
            do { try HTMLAppWidgetImageStore.save(appID: appID, images: args["images"]) }
            catch {
                reject(id, code: "invalid_widget_image", message: error.localizedDescription)
                return
            }
        }

        var refreshSpec: HTMLAppWidgetRefreshSpec?
        if let refresh = args["refresh"] as? [String: Any] {
            guard let rawURL = refresh["url"] as? String,
                  let url = URL(string: rawURL),
                  url.scheme?.lowercased() == "https" else {
                reject(id, code: "invalid_refresh_url", message: "Widget background refresh supports public HTTPS JSON endpoints only.")
                return
            }
            let interval = min(max((refresh["intervalMinutes"] as? NSNumber)?.intValue ?? 15, 15), 1440)
            let rawBindings = refresh["bindings"] as? [String: Any] ?? [:]
            var bindings: [String: String] = [:]
            for (target, source) in rawBindings.prefix(24) {
                guard let source = source as? String,
                      target.count <= 80,
                      source.count <= 240 else { continue }
                bindings[target] = source
            }
            refreshSpec = HTMLAppWidgetRefreshSpec(
                url: url.absoluteString,
                intervalMinutes: interval,
                bindings: bindings
            )
        }

        var definition = HTMLAppWidgetDefinition(
            appID: appID,
            widgetID: widgetID,
            name: name,
            primary: args["primary"] as? Bool ?? existing.first(where: { $0.widgetID == widgetID })?.primary ?? HTMLAppWidgetStore.all().isEmpty,
            families: families,
            snapshot: snapshot,
            refresh: refreshSpec,
            updatedAt: Date(),
            lastRefreshAt: existing.first(where: { $0.widgetID == widgetID })?.lastRefreshAt,
            lastError: nil
        )
        definition.action = validWidgetAction(args["action"])
        if let behavior = args["openBehavior"] as? String, ["openApp", "action"].contains(behavior) {
            definition.openBehavior = behavior
        }
        if let requested = args["dataBindings"] as? [String: String] {
            let allowed: Set<String> = ["title", "subtitle", "value", "footer", "eyebrow", "unit", "progress", "deadlineMs", "timeRange.startMs", "timeRange.endMs"]
            let valid = requested.filter {
                allowed.contains($0.key) && !$0.value.isEmpty && $0.value.count <= 200
            }
            definition.dataBindings = Dictionary(uniqueKeysWithValues: valid.prefix(7).map { ($0.key, $0.value) })
        }
        if appID != "PREVIEW" && !HTMLAppSharedContainer.appGroupAvailable {
            reject(id, code: "app_group_unavailable", message: "Automatic widget storage recovery found no accessible common App Group. Both signed binaries need matching authorized App Group profiles.")
            return
        }
        if appID != "PREVIEW" {
            do {
                HTMLAppWidgetActionLink.ensureSecret()
                _ = try HTMLAppWidgetStore.saveVerified(definition)
                if let bindings = definition.dataBindings {
                    for storageKey in Set(bindings.values) {
                        let latest = HTMLAppPortableDataStore.get(appID: appID, key: storageKey)
                        HTMLAppWidgetStore.updateFromPortableData(appID: appID, key: storageKey, value: latest)
                    }
                }
                // A failed probe must not misrepresent a successfully persisted publication.
                _ = try? HTMLAppWidgetDiagnostics.begin()
                HTMLAppWidgetReloadCoordinator.request()
                HTMLAppBackgroundCoordinator.shared.schedule()
            } catch {
                let failure = (error as? HTMLAppWidgetStoreError) ?? HTMLAppWidgetRepository.failure("store_write_failed", error)
                reject(id, code: failure.code, message: failure.message)
                return
            }
        }
        resolve(id, value: [
            "id": definition.id,
            "widgetID": definition.widgetID,
            "name": definition.name,
            "families": definition.families,
            "backgroundRefresh": definition.refresh != nil,
            "preview": appID == "PREVIEW",
            "published": appID != "PREVIEW",
            "reloadRequested": appID != "PREVIEW",
            "extensionVerified": false,
            "appGroupAvailable": HTMLAppSharedContainer.appGroupAvailable
        ])
    }

    private func listWidgets(id: String) {
        let values: [[String: Any]]
        do { values = try HTMLAppWidgetStore.readAll().filter { $0.appID == appID }.map(widgetJSON) }
        catch {
            let failure = (error as? HTMLAppWidgetStoreError) ?? HTMLAppWidgetRepository.failure("store_read_failed", error)
            reject(id, code: failure.code, message: failure.message)
            return
        }
        resolve(id, value: ["widgets": values, "count": values.count, "appGroupAvailable": HTMLAppSharedContainer.appGroupAvailable, "iOS16PrimaryOnly": ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 17])
    }

    private func removeWidget(id: String, args: [String: Any]) {
        let widgetID = validGeneratedIdentifier(args["id"] as? String)
        do { try HTMLAppWidgetStore.removeVerified(appID: appID, widgetID: widgetID) }
        catch {
            let failure = (error as? HTMLAppWidgetStoreError) ?? HTMLAppWidgetRepository.failure("store_write_failed", error)
            reject(id, code: failure.code, message: failure.message)
            return
        }
        HTMLAppWidgetReloadCoordinator.request()
        resolve(id, value: ["removed": true, "all": widgetID == nil])
    }

    private func configureBackgroundJob(id: String, args: [String: Any]) {
        guard let jobID = validGeneratedIdentifier(args["id"] as? String),
              let rawURL = args["url"] as? String,
              let url = URL(string: rawURL),
              HTMLAppNetworkBridge.validatedHost(["url": rawURL]) != nil,
              let storageKey = (args["storageKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !storageKey.isEmpty,
              storageKey.count <= 200 else {
            reject(id, code: "invalid_arguments", message: "background.configure requires id, public HTTPS url, and storageKey.")
            return
        }

        let existing = HTMLAppBackgroundJobStore.jobs(appID: appID)
        if !existing.contains(where: { $0.jobID == jobID }), existing.count >= 6 {
            reject(id, code: "background_job_limit", message: "One HTMLApp can register at most 6 background fetch jobs.")
            return
        }

        let interval = min(max((args["intervalMinutes"] as? NSNumber)?.intValue ?? 30, 15), 1440)
        let jsonPath = (args["jsonPath"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(240)
            .description
        let widgetID = validGeneratedIdentifier(args["widgetID"] as? String)
        let previous = existing.first(where: { $0.jobID == jobID })

        let job = HTMLAppBackgroundFetchJob(
            appID: appID,
            jobID: jobID,
            url: url.absoluteString,
            intervalMinutes: interval,
            storageKey: storageKey,
            jsonPath: jsonPath?.isEmpty == false ? jsonPath : nil,
            widgetID: widgetID,
            enabled: args["enabled"] as? Bool ?? true,
            updatedAt: Date(),
            lastRunAt: previous?.lastRunAt,
            lastError: previous?.lastError
        )
        if appID != "PREVIEW" {
            HTMLAppBackgroundJobStore.save(job)
            HTMLAppBackgroundCoordinator.shared.schedule()
        }
        resolve(id, value: backgroundJobJSON(job).merging([
            "scheduled": appID != "PREVIEW",
            "opportunistic": true,
            "preview": appID == "PREVIEW"
        ]) { _, new in new })
    }

    private func listBackgroundJobs(id: String) {
        let jobs = HTMLAppBackgroundJobStore.jobs(appID: appID).map(backgroundJobJSON)
        resolve(id, value: ["jobs": jobs, "count": jobs.count])
    }

    private func removeBackgroundJob(id: String, args: [String: Any]) {
        let jobID = validGeneratedIdentifier(args["id"] as? String)
        HTMLAppBackgroundJobStore.remove(appID: appID, jobID: jobID)
        HTMLAppBackgroundCoordinator.shared.schedule()
        resolve(id, value: ["removed": true, "all": jobID == nil])
    }

    private func refreshBackgroundJobNow(id: String, args: [String: Any]) {
        let jobID = validGeneratedIdentifier(args["id"] as? String)
        Task { [weak self] in
            guard let self else { return }
            let results = await HTMLAppBackgroundCoordinator.shared.runNow(appID: self.appID, jobID: jobID)
            let payload = results.map(self.backgroundJobJSON)
            self.resolve(id, value: ["jobs": payload, "count": payload.count])
        }
    }

    private func widgetSnapshot(from args: [String: Any]) -> HTMLAppWidgetSnapshot? {
        func text(_ key: String, limit: Int = 180) -> String? {
            guard let raw = args[key] as? String else { return nil }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : String(value.prefix(limit))
        }

        let rawLayout = text("layout", limit: 24)?.lowercased()
        let allowedLayouts: Set<String> = ["metric", "list", "status", "progress", "image", "ring"]
        let layout = rawLayout.flatMap { allowedLayouts.contains($0) ? $0 : nil }

        var items: [HTMLAppWidgetItem] = []
        if let rawItems = args["items"] as? [[String: Any]] {
            for (index, raw) in rawItems.prefix(8).enumerated() {
                let label = String(((raw["label"] as? String) ?? "").prefix(80))
                let value = String(((raw["value"] as? String) ?? "").prefix(120))
                if label.isEmpty && value.isEmpty { continue }
                let detail = (raw["detail"] as? String).map { String($0.prefix(120)) }
                let symbol = (raw["systemSymbol"] as? String).map { String($0.prefix(80)) }
                let progress = (raw["progress"] as? NSNumber).map { min(max($0.doubleValue, 0), 1) }
                items.append(.init(
                    id: (raw["id"] as? String).flatMap(validGeneratedIdentifier) ?? "item-\(index)",
                    label: label,
                    value: value,
                    detail: detail,
                    systemSymbol: symbol,
                    progress: progress,
                    action: validWidgetAction(raw["action"])
                ))
            }
        }

        let image = text("imageBase64", limit: 1_500_000)
        if let image, image.utf8.count > 1_500_000 { return nil }

        if let value = args["deadlineMs"], !(value is NSNull) {
            guard let number = value as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  HTMLAppWidgetSnapshot.validDeadline(number.doubleValue) != nil else { return nil }
        }
        var timeRange: HTMLAppWidgetTimeRange?
        let display = text("display", limit: 32)
        if let display, !HTMLAppWidgetSnapshot.timeDisplays.contains(display) { return nil }
        if let raw = args["timeRange"], !(raw is NSNull) {
            guard let range = raw as? [String: Any],
                  let start = range["startMs"] as? NSNumber, let end = range["endMs"] as? NSNumber,
                  CFGetTypeID(start) != CFBooleanGetTypeID(), CFGetTypeID(end) != CFBooleanGetTypeID() else { return nil }
            func label(_ key: String) -> String? { (range[key] as? String).map { String($0.prefix(80)) } }
            let interval = HTMLAppWidgetTimeRange(startMs: start.doubleValue, endMs: end.doubleValue,
                upcomingLabel: label("upcomingLabel"), inProgressLabel: label("inProgressLabel"), completedLabel: label("completedLabel"))
            guard interval.interval != nil else { return nil }
            timeRange = interval
        }
        if display != nil && timeRange == nil { return nil }
        let timeFormat = text("timeFormat", limit: 32)
        if let timeFormat, !HTMLAppWidgetSnapshot.timeFormats.contains(timeFormat) { return nil }
        var nodeCount = 0
        func element(_ raw: Any) -> HTMLAppWidgetElement? {
            func bounded(_ raw: Any, depth: Int) -> Bool {
                nodeCount += 1
                guard depth <= 6, nodeCount <= 96, let object = raw as? [String: Any] else { return false }
                let keys: Set<String> = ["type", "children", "text", "field", "systemSymbol", "imageBase64", "alignment", "spacing", "padding", "fontSize", "fontWeight", "fontDesign", "lineLimit", "minimumScale", "foregroundHex", "backgroundHex", "cornerRadius", "opacity", "width", "height", "progress", "timeFormat", "accessibilityLabel", "verticalAlignment", "expand", "borderHex", "borderWidth", "symbolRenderingMode"]
                guard Set(object.keys).isSubset(of: keys) else { return false }
                if let children = object["children"] {
                    guard let children = children as? [Any] else { return false }
                    return children.allSatisfy { bounded($0, depth: depth + 1) }
                }
                return true
            }
            guard bounded(raw, depth: 0), JSONSerialization.isValidJSONObject(raw),
                  let data = try? JSONSerialization.data(withJSONObject: raw), data.count <= 120_000,
                  let node = try? JSONDecoder().decode(HTMLAppWidgetElement.self, from: data) else { return nil }
            var count = 0
            return node.isValid(count: &count) ? node : nil
        }
        var content: HTMLAppWidgetElement?
        if let raw = args["content"] { guard let node = element(raw) else { return nil }; content = node }
        var familyContent: [String: HTMLAppWidgetElement]?
        if let raw = args["familyContent"] {
            let families: Set<String> = ["systemSmall", "systemMedium", "systemLarge", "systemExtraLarge", "accessoryInline", "accessoryCircular", "accessoryRectangular"]
            guard let map = raw as? [String: Any], Set(map.keys).isSubset(of: families) else { return nil }
            var result: [String: HTMLAppWidgetElement] = [:]
            for (family, value) in map { guard let node = element(value) else { return nil }; result[family] = node }
            familyContent = result
        }
        return HTMLAppWidgetSnapshot(
            layout: layout,
            deadlineMs: HTMLAppWidgetSnapshot.validDeadline((args["deadlineMs"] as? NSNumber)?.doubleValue),
            timeRange: timeRange,
            display: display,
            timeFormat: timeFormat,
            automaticStatus: args["automaticStatus"] as? Bool,
            content: content,
            familyContent: familyContent,
            eyebrow: text("eyebrow"),
            title: text("title"),
            subtitle: text("subtitle", limit: 240),
            value: text("value"),
            unit: text("unit", limit: 40),
            footer: text("footer", limit: 180),
            systemSymbol: text("systemSymbol", limit: 80),
            progress: (args["progress"] as? NSNumber).map { min(max($0.doubleValue, 0), 1) },
            backgroundHex: text("backgroundHex", limit: 16),
            backgroundSecondaryHex: text("backgroundSecondaryHex", limit: 16),
            foregroundHex: text("foregroundHex", limit: 16),
            accentHex: text("accentHex", limit: 16),
            imageBase64: image,
            items: items.isEmpty ? nil : items
        )
    }

    private func widgetJSON(_ widget: HTMLAppWidgetDefinition) -> [String: Any] {
        var value: [String: Any] = [
            "id": widget.id,
            "widgetID": widget.widgetID,
            "name": widget.name,
            "primary": widget.primary,
            "families": widget.families,
            "updatedAt": widget.updatedAt.timeIntervalSince1970
        ]
        if let last = widget.lastRefreshAt { value["lastRefreshAt"] = last.timeIntervalSince1970 }
        if let error = widget.lastError { value["lastError"] = error }
        value["backgroundRefresh"] = widget.refresh != nil
        value["openBehavior"] = widget.openBehavior ?? "openApp"
        return value
    }

    private func backgroundJobJSON(_ job: HTMLAppBackgroundFetchJob) -> [String: Any] {
        var value: [String: Any] = [
            "id": job.jobID,
            "url": job.url,
            "intervalMinutes": job.intervalMinutes,
            "storageKey": job.storageKey,
            "enabled": job.enabled,
            "opportunistic": true
        ]
        if let path = job.jsonPath { value["jsonPath"] = path }
        if let widgetID = job.widgetID { value["widgetID"] = widgetID }
        if let last = job.lastRunAt { value["lastRunAt"] = last.timeIntervalSince1970 }
        if let error = job.lastError { value["lastError"] = error }
        return value
    }

    private func validGeneratedIdentifier(_ raw: String?) -> String? {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty, value.count <= 80 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return value
    }

    private func openURL(id: String, value: String) {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              !["javascript", "data", "blob", "file", "itms-services"].contains(scheme) else {
            reject(id, code: "invalid_url", message: "The requested URL uses a blocked or invalid scheme.")
            return
        }
        UIApplication.shared.open(url, options: [:]) { [weak self] success in
            Task { @MainActor in
                guard let self else { return }
                if success { self.resolve(id, value: ["opened": true]) }
                else { self.reject(id, code: "open_failed", message: "iOS could not open the requested URL.") }
            }
        }
    }

    private func openMaps(id: String, args: [String: Any]) {
        let latitude = (args["latitude"] as? NSNumber)?.doubleValue
        let longitude = (args["longitude"] as? NSNumber)?.doubleValue
        let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let directions = args["directions"] as? Bool ?? false
        let walking = args["transport"] as? String == "walking"

        if let latitude, let longitude,
           (-90...90).contains(latitude), (-180...180).contains(longitude) {
            let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)))
            if let name, !name.isEmpty { item.name = name }
            let mode = walking ? MKLaunchOptionsDirectionsModeWalking : MKLaunchOptionsDirectionsModeDriving
            let options = directions ? [MKLaunchOptionsDirectionsModeKey: mode] : [:]
            if item.openInMaps(launchOptions: options) { resolve(id, value: ["opened": true, "app": "maps"]) }
            else { reject(id, code: "open_failed", message: "Apple Maps could not be opened.") }
            return
        }

        guard !query.isEmpty else {
            reject(id, code: "invalid_arguments", message: "Provide a map query or valid latitude/longitude.")
            return
        }

        var components = URLComponents(string: "https://maps.apple.com/")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query)
        ] + (directions ? [URLQueryItem(name: "dirflg", value: walking ? "w" : "d")] : [])
        guard let url = components?.url else {
            reject(id, code: "invalid_arguments", message: "The Maps request could not be created.")
            return
        }
        UIApplication.shared.open(url, options: [:]) { [weak self] success in
            Task { @MainActor in
                guard let self else { return }
                if success { self.resolve(id, value: ["opened": true, "app": "maps"]) }
                else { self.reject(id, code: "open_failed", message: "Apple Maps could not be opened.") }
            }
        }
    }

    private func runShortcut(id: String, args: [String: Any]) {
        let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else {
            reject(id, code: "invalid_arguments", message: "A Shortcut name is required.")
            return
        }

        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        var items = [URLQueryItem(name: "name", value: name)]
        if let input = args["input"] as? String, !input.isEmpty {
            items.append(URLQueryItem(name: "input", value: "text"))
            items.append(URLQueryItem(name: "text", value: input))
        }
        components.queryItems = items
        guard let url = components.url else {
            reject(id, code: "invalid_arguments", message: "The Shortcut request could not be created.")
            return
        }

        UIApplication.shared.open(url, options: [:]) { [weak self] success in
            Task { @MainActor in
                guard let self else { return }
                if success { self.resolve(id, value: ["opened": true, "app": "shortcuts"]) }
                else { self.reject(id, code: "open_failed", message: "Shortcuts could not run the requested shortcut.") }
            }
        }
    }

    private func pickFiles(id: String, args: [String: Any]) {
        guard let presenter = topViewController() else {
            reject(id, code: "presentation_failed", message: "No active view controller is available.")
            return
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        filePickerCallbackID = id
        presenter.present(picker, animated: true)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard let id = filePickerCallbackID else { return }
        filePickerCallbackID = nil
        reject(id, code: "cancelled", message: "File selection was cancelled.")
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let id = filePickerCallbackID else { return }
        filePickerCallbackID = nil
        var output: [[String: Any]] = []
        for url in urls {
            if let item = importFile(url: url, namespace: "files") { output.append(item) }
        }
        resolve(id, value: output)
    }

    private func pickContact(id: String) {
        guard let presenter = topViewController() else {
            reject(id, code: "presentation_failed", message: "No active view controller is available.")
            return
        }
        let picker = CNContactPickerViewController()
        picker.delegate = self
        contactPickerCallbackID = id
        presenter.present(picker, animated: true)
    }

    func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
        guard let id = contactPickerCallbackID else { return }
        contactPickerCallbackID = nil
        reject(id, code: "cancelled", message: "Contact selection was cancelled.")
    }

    func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
        guard let id = contactPickerCallbackID else { return }
        contactPickerCallbackID = nil
        resolve(id, value: contactPayload(contact))
    }

    private func listContacts(id: String, args: [String: Any]) {
        let store = CNContactStore()
        store.requestAccess(for: .contacts) { [weak self] granted, error in
            Task { @MainActor in
                guard let self else { return }
                guard granted else {
                    self.reject(id, code: "system_permission_denied", message: error?.localizedDescription ?? "iOS Contacts access was denied.")
                    return
                }
                let limit = max(1, min(args["limit"] as? Int ?? 500, 2000))
                let keys: [CNKeyDescriptor] = [
                    CNContactIdentifierKey as CNKeyDescriptor,
                    CNContactGivenNameKey as CNKeyDescriptor,
                    CNContactFamilyNameKey as CNKeyDescriptor,
                    CNContactOrganizationNameKey as CNKeyDescriptor,
                    CNContactPhoneNumbersKey as CNKeyDescriptor,
                    CNContactEmailAddressesKey as CNKeyDescriptor,
                    CNContactPostalAddressesKey as CNKeyDescriptor,
                    CNContactBirthdayKey as CNKeyDescriptor
                ]
                let request = CNContactFetchRequest(keysToFetch: keys)
                var values: [[String: Any]] = []
                do {
                    try store.enumerateContacts(with: request) { contact, stop in
                        values.append(self.contactPayload(contact))
                        if values.count >= limit { stop.pointee = true }
                    }
                    self.resolve(id, value: values)
                } catch {
                    self.reject(id, code: "contacts_failed", message: error.localizedDescription)
                }
            }
        }
    }

    private func createContact(id: String, args: [String: Any]) {
        let store = CNContactStore()
        store.requestAccess(for: .contacts) { [weak self] granted, error in
            Task { @MainActor in
                guard let self else { return }
                guard granted else {
                    self.reject(id, code: "system_permission_denied", message: error?.localizedDescription ?? "iOS Contacts access was denied.")
                    return
                }

                let contact = CNMutableContact()
                contact.givenName = args["givenName"] as? String ?? ""
                contact.familyName = args["familyName"] as? String ?? ""
                contact.organizationName = args["organizationName"] as? String ?? ""

                if let phones = args["phones"] as? [[String: Any]] {
                    contact.phoneNumbers = phones.compactMap { item in
                        guard let value = item["value"] as? String, !value.isEmpty else { return nil }
                        let label = item["label"] as? String ?? CNLabelPhoneNumberMobile
                        return CNLabeledValue(label: label, value: CNPhoneNumber(stringValue: value))
                    }
                }
                if let emails = args["emails"] as? [[String: Any]] {
                    contact.emailAddresses = emails.compactMap { item in
                        guard let value = item["value"] as? String, !value.isEmpty else { return nil }
                        let label = item["label"] as? String ?? CNLabelHome
                        return CNLabeledValue(label: label, value: value as NSString)
                    }
                }

                guard !contact.givenName.isEmpty || !contact.familyName.isEmpty || !contact.organizationName.isEmpty || !contact.phoneNumbers.isEmpty || !contact.emailAddresses.isEmpty else {
                    self.reject(id, code: "invalid_arguments", message: "A contact needs at least a name, organization, phone number, or email address.")
                    return
                }

                let request = CNSaveRequest()
                request.add(contact, toContainerWithIdentifier: nil)
                do {
                    try store.execute(request)
                    self.resolve(id, value: ["id": contact.identifier, "created": true])
                } catch {
                    self.reject(id, code: "contacts_failed", message: error.localizedDescription)
                }
            }
        }
    }

    private func contactPayload(_ contact: CNContact) -> [String: Any] {
        let phones = contact.phoneNumbers.map { ["label": CNLabeledValue<NSString>.localizedString(forLabel: $0.label ?? ""), "value": $0.value.stringValue] }
        let emails = contact.emailAddresses.map { ["label": CNLabeledValue<NSString>.localizedString(forLabel: $0.label ?? ""), "value": String($0.value)] }
        let addresses = contact.postalAddresses.map {
            let value = $0.value
            return [
                "label": CNLabeledValue<CNPostalAddress>.localizedString(forLabel: $0.label ?? ""),
                "street": value.street,
                "city": value.city,
                "state": value.state,
                "postalCode": value.postalCode,
                "country": value.country,
                "isoCountryCode": value.isoCountryCode
            ]
        }
        var result: [String: Any] = [
            "id": contact.identifier,
            "givenName": contact.givenName,
            "familyName": contact.familyName,
            "organizationName": contact.organizationName,
            "phones": phones,
            "emails": emails,
            "addresses": addresses
        ]
        if let birthday = contact.birthday {
            var value: [String: Int] = [:]
            if let year = birthday.year { value["year"] = year }
            if let month = birthday.month { value["month"] = month }
            if let day = birthday.day { value["day"] = day }
            if !value.isEmpty { result["birthday"] = value }
        }
        return result
    }

    private func pickPhotos(id: String, args: [String: Any]) {
        guard let presenter = topViewController() else {
            reject(id, code: "presentation_failed", message: "No active view controller is available.")
            return
        }
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        // Prefer the existing original representation, avoiding expensive
        // HEIC/RAW/video transcodes when the user taps Add.
        configuration.preferredAssetRepresentationMode = .current
        configuration.selectionLimit = max(1, min(args["limit"] as? Int ?? 1, 20))
        switch (args["media"] as? String ?? "any").lowercased() {
        case "images": configuration.filter = .images
        case "videos": configuration.filter = .videos
        default: configuration.filter = .any(of: [.images, .videos, .livePhotos])
        }
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        photoPickerCallbackID = id
        presenter.present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let id = photoPickerCallbackID else { return }
        photoPickerCallbackID = nil
        guard !results.isEmpty else {
            reject(id, code: "cancelled", message: "Photo selection was cancelled.")
            return
        }

        // Import on a background queue. Sending many full-size data URLs from
        // the main actor can stall WebKit for a minute or exhaust its memory.
        // iOS removes PHPicker's temporary file as soon as its callback exits:
        // copy it synchronously *inside* that callback, then process the copy.
        let destinationRoot = SourceCache.shared.baseURL(appID: appID)
        let group = DispatchGroup()
        let lock = NSLock()
        var imported = [(Int, [String: Any])]()
        var failures = 0
        for (index, result) in results.enumerated() {
            let provider = result.itemProvider
            let typeIdentifier = provider.registeredTypeIdentifiers.first(where: {
                UTType($0)?.conforms(to: .image) == true
            }) ?? provider.registeredTypeIdentifiers.first(where: {
                UTType($0)?.conforms(to: .movie) == true
            })
            guard let typeIdentifier else { failures += 1; continue }
            group.enter()
            let name = provider.suggestedName
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("htmlapp-photo-" + UUID().uuidString)
                .appendingPathExtension(UTType(typeIdentifier)?.preferredFilenameExtension ?? "jpg")
            let finish: (Bool) -> Void = { staged in
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { try? FileManager.default.removeItem(at: staging); group.leave() }
                    guard staged,
                          let item = Self.importPhotoOffMain(url: staging, root: destinationRoot,
                                                             preferredName: name, typeIdentifier: typeIdentifier) else {
                        lock.lock(); failures += 1; lock.unlock()
                        return
                    }
                    lock.lock(); imported.append((index, item)); lock.unlock()
                }
            }
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                var staged = false
                if let url {
                    staged = (try? FileManager.default.copyItem(at: url, to: staging)) != nil
                }
                if staged {
                    finish(true)
                } else {
                    provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                        let saved = data.flatMap { try? $0.write(to: staging, options: .atomic) } != nil
                        finish(saved)
                    }
                }
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            if imported.isEmpty {
                self.reject(id, code: "photo_import_failed",
                            message: "The selected photos could not be loaded. Check available storage and iCloud Photos downloads, then retry.")
            } else {
                let ordered = imported.sorted { $0.0 < $1.0 }.map { $0.1 }
                // Older generated apps expect an array directly.
                self.resolve(id, value: ordered)
                if failures > 0 {
                    AIDebugTraceStore.shared.append("PHOTO PICKER", "Imported \\(ordered.count) photos; \\(failures) selected items failed.")
                }
            }
        }
    }

    // This helper must not use the main actor or a shared mutable import cache.
    // Data conversion and base64 encoding happen off-main.
    nonisolated private static func importPhotoOffMain(
        url: URL, root: URL, preferredName: String?, typeIdentifier: String
    ) -> [String: Any]? {
        let extensionName = UTType(typeIdentifier)?.preferredFilenameExtension ?? "jpg"
        let folderName = "native-imports/photos/" + UUID().uuidString
        let folder = root.appendingPathComponent(folderName, isDirectory: true)
        let rawName = (preferredName?.isEmpty == false ? preferredName! : "photo") + "." + extensionName
        let name = String(rawName.components(separatedBy: CharacterSet(charactersIn: "/\\\\:?%*|\\\"<>\\n\\r\\t")).joined(separator: "_").prefix(180))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(name)
            try FileManager.default.copyItem(at: url, to: destination)
            let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            guard size > 0 else { return nil }
            let type = UTType(typeIdentifier)?.preferredMIMEType ?? "application/octet-stream"
            let relative = folderName + "/" + name
            // Keep the picker response small, independent of image size.
            // The injected fetch shim calls photos.read for each URL on demand.
            return [
                "name": name, "localURL": relative, "url": relative,
                "mimeType": type, "size": size
            ]
        } catch {
            return nil
        }
    }

    private func readPickedPhoto(id: String, args: [String: Any], namespace: String = "photos") {
        guard let relative = args["url"] as? String,
              (namespace == "files" ? relative.hasPrefix("native-imports/files/") : relative.hasPrefix("native-imports/photos/")),
              let file = localResourceURL(relative) else {
            reject(id, code: "invalid_import_url", message: "This picked file is no longer available in this saved app.")
            return
        }
        let requestedOffset = args["offset"] as? Int ?? 0
        let requestedLength = args["length"] as? Int ?? 192 * 1024
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
                guard size >= 0 && size <= (namespace == "files" ? 150_000_000 : 55_000_000) else {
                    await self?.reject(id, code: "import_too_large", message: "The imported file exceeds the read limit (Files: 150 MB; Photos: 55 MB).")
                    return
                }
                // Chunk the response to bound WebKit message size. A single
                // base64 string for a 20–50 MB original can freeze WebKit and
                // time out the pending bridge request.
                guard requestedOffset >= 0, requestedOffset <= size,
                      requestedLength > 0 else {
                    await self?.reject(id, code: "invalid_photo_range", message: "Invalid photo data range.")
                    return
                }
                let offset = requestedOffset
                let length = min(requestedLength, 192 * 1024, size - offset)
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(offset))
                let data = try handle.read(upToCount: length) ?? Data()
                let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                await self?.resolve(id, value: [
                    "data": data.base64EncodedString(),
                    "mimeType": mime,
                    "offset": offset,
                    "total": size,
                    "complete": offset + data.count >= size
                ])
            } catch {
                await self?.reject(id, code: "photo_read_failed", message: "Could not read the picked photo from local storage.")
            }
        }
    }

    private func savePhotoLibraryAsset(id: String, args: [String: Any]) {
        guard let rawURL = args["url"] as? String else {
            reject(id, code: "invalid_arguments", message: "photos.save requires an image URL.")
            return
        }
        let source: URL
        var temporarySource: URL?
        if rawURL.hasPrefix("data:image/"),
           let comma = rawURL.firstIndex(of: ","),
           let data = Data(base64Encoded: String(rawURL[rawURL.index(after: comma)...])) {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
            do {
                try data.write(to: temp, options: .atomic)
                source = temp
                temporarySource = temp
            } catch {
                reject(id, code: "invalid_arguments", message: "Unable to read image data.")
                return
            }
        } else if let local = localResourceURL(rawURL) {
            source = local
        } else {
            reject(id, code: "invalid_arguments", message: "photos.save requires a URL returned by HTMLAppNative.photos.pick.")
            return
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard let self else { return }
            guard status == .authorized || status == .limited else {
                Task { @MainActor in
                    self.reject(id, code: "system_permission_denied", message: "iOS Photos add permission was denied.")
                }
                return
            }

            let type = UTType(filenameExtension: source.pathExtension)
            let resourceType: PHAssetResourceType = type?.conforms(to: .movie) == true ? .video : .photo
            _ = temporarySource
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: resourceType, fileURL: source, options: nil)
            } completionHandler: { success, error in
                Task { @MainActor in
                    if success { self.resolve(id, value: ["saved": true]) }
                    else { self.reject(id, code: "photos_save_failed", message: error?.localizedDescription ?? "The media could not be saved to Photos.") }
                }
            }
        }
    }

    private func createEvent(id: String, args: [String: Any]) {
        requestCalendarAccess { [weak self] granted, error in
            guard let self else { return }
            guard granted else {
                self.reject(id, code: "system_permission_denied", message: error?.localizedDescription ?? "iOS Calendar access was denied.")
                return
            }
            guard let title = args["title"] as? String, !title.isEmpty,
                  let start = self.date(from: args["start"]),
                  let end = self.date(from: args["end"]) else {
                self.reject(id, code: "invalid_arguments", message: "Calendar event requires title, start, and end.")
                return
            }
            let event = EKEvent(eventStore: self.eventStore)
            event.title = title
            event.startDate = start
            event.endDate = max(end, start.addingTimeInterval(60))
            event.notes = args["notes"] as? String
            event.location = args["location"] as? String
            event.isAllDay = args["allDay"] as? Bool ?? false
            if let rawURL = args["url"] as? String { event.url = URL(string: rawURL) }
            event.calendar = self.eventStore.defaultCalendarForNewEvents
            do {
                try self.eventStore.save(event, span: .thisEvent, commit: true)
                self.resolve(id, value: ["id": event.eventIdentifier ?? "", "created": true])
            } catch {
                self.reject(id, code: "calendar_failed", message: error.localizedDescription)
            }
        }
    }

    private func listEvents(id: String, args: [String: Any]) {
        requestCalendarAccess { [weak self] granted, error in
            guard let self else { return }
            guard granted else {
                self.reject(id, code: "system_permission_denied", message: error?.localizedDescription ?? "iOS Calendar access was denied.")
                return
            }
            let start = self.date(from: args["start"]) ?? Date()
            let end = self.date(from: args["end"]) ?? Calendar.current.date(byAdding: .month, value: 1, to: start) ?? start.addingTimeInterval(2_592_000)
            let limit = max(1, min(args["limit"] as? Int ?? 250, 1000))
            let predicate = self.eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
            let events = Array(self.eventStore.events(matching: predicate).prefix(limit)).map { event in
                [
                    "id": event.eventIdentifier ?? "",
                    "title": event.title ?? "",
                    "start": ISO8601DateFormatter().string(from: event.startDate),
                    "end": ISO8601DateFormatter().string(from: event.endDate),
                    "allDay": event.isAllDay,
                    "location": event.location ?? "",
                    "notes": event.notes ?? "",
                    "calendarTitle": event.calendar.title
                ] as [String: Any]
            }
            self.resolve(id, value: events)
        }
    }

    private func updateEvent(id: String, args: [String: Any]) {
        requestCalendarAccess { [weak self] granted, error in
            guard let self else { return }
            guard granted else {
                self.reject(id, code: "system_permission_denied", message: error?.localizedDescription ?? "iOS Calendar access was denied.")
                return
            }
            guard let eventID = args["id"] as? String,
                  let event = self.eventStore.event(withIdentifier: eventID) else {
                self.reject(id, code: "not_found", message: "The calendar event could not be found.")
                return
            }
            if let title = args["title"] as? String { event.title = title }
            if let start = self.date(from: args["start"]) { event.startDate = start }
            if let end = self.date(from: args["end"]) { event.endDate = end }
            if let notes = args["notes"] as? String { event.notes = notes }
            if let location = args["location"] as? String { event.location = location }
            if let allDay = args["allDay"] as? Bool { event.isAllDay = allDay }
            if let rawURL = args["url"] as? String { event.url = rawURL.isEmpty ? nil : URL(string: rawURL) }
            if event.endDate <= event.startDate { event.endDate = event.startDate.addingTimeInterval(60) }
            do {
                try self.eventStore.save(event, span: .thisEvent, commit: true)
                self.resolve(id, value: ["id": event.eventIdentifier ?? eventID, "updated": true])
            } catch {
                self.reject(id, code: "calendar_failed", message: error.localizedDescription)
            }
        }
    }

    private func deleteEvent(id: String, args: [String: Any]) {
        requestCalendarAccess { [weak self] granted, error in
            guard let self else { return }
            guard granted else {
                self.reject(id, code: "system_permission_denied", message: error?.localizedDescription ?? "iOS Calendar access was denied.")
                return
            }
            guard let eventID = args["id"] as? String,
                  let event = self.eventStore.event(withIdentifier: eventID) else {
                self.reject(id, code: "not_found", message: "The calendar event could not be found.")
                return
            }
            do {
                try self.eventStore.remove(event, span: .thisEvent, commit: true)
                self.resolve(id, value: ["deleted": true])
            } catch {
                self.reject(id, code: "calendar_failed", message: error.localizedDescription)
            }
        }
    }

    private func requestCalendarAccess(_ completion: @escaping @MainActor (Bool, Error?) -> Void) {
        if #available(iOS 17.0, *) {
            eventStore.requestFullAccessToEvents { granted, error in
                Task { @MainActor in completion(granted, error) }
            }
        } else {
            eventStore.requestAccess(to: .event) { granted, error in
                Task { @MainActor in completion(granted, error) }
            }
        }
    }

    private func createReminder(id: String, args: [String: Any]) {
        requestReminderAccess { [weak self] granted, error in
            guard let self else { return }
            guard granted else {
                self.reject(id, code: "system_permission_denied", message: error?.localizedDescription ?? "iOS Reminders access was denied.")
                return
            }
            guard let title = args["title"] as? String, !title.isEmpty else {
                self.reject(id, code: "invalid_arguments", message: "Reminder requires a title.")
                return
            }
            guard let calendar = self.eventStore.defaultCalendarForNewReminders() else {
                self.reject(id, code: "reminder_failed", message: "No writable reminders list is available.")
                return
            }
            let reminder = EKReminder(eventStore: self.eventStore)
            reminder.title = title
            reminder.notes = args["notes"] as? String
            reminder.calendar = calendar
            if let due = self.date(from: args["due"]) {
                reminder.dueDateComponents = Calendar.current.dateComponents(in: TimeZone.current, from: due)
            }
            do {
                try self.eventStore.save(reminder, commit: true)
                self.resolve(id, value: ["id": reminder.calendarItemIdentifier, "created": true])
            } catch {
                self.reject(id, code: "reminder_failed", message: error.localizedDescription)
            }
        }
    }

    private func listReminders(id: String, args: [String: Any]) {
        requestReminderAccess { [weak self] granted, error in
            guard let self else { return }
            guard granted else {
                self.reject(id, code: "system_permission_denied", message: error?.localizedDescription ?? "iOS Reminders access was denied.")
                return
            }
            let limit = max(1, min(args["limit"] as? Int ?? 250, 1000))
            let predicate = self.eventStore.predicateForReminders(in: nil)
            self.eventStore.fetchReminders(matching: predicate) { reminders in
                Task { @MainActor in
                    let values = (reminders ?? []).prefix(limit).map { reminder in
                        var item: [String: Any] = [
                            "id": reminder.calendarItemIdentifier,
                            "title": reminder.title ?? "",
                            "notes": reminder.notes ?? "",
                            "completed": reminder.isCompleted,
                            "calendarTitle": reminder.calendar.title
                        ]
                        if let components = reminder.dueDateComponents,
                           let date = Calendar.current.date(from: components) {
                            item["due"] = ISO8601DateFormatter().string(from: date)
                        }
                        return item
                    }
                    self.resolve(id, value: Array(values))
                }
            }
        }
    }

    private func updateReminder(id: String, args: [String: Any]) {
        requestReminderAccess { [weak self] granted, error in
            guard let self else { return }
            guard granted else {
                self.reject(id, code: "system_permission_denied", message: error?.localizedDescription ?? "iOS Reminders access was denied.")
                return
            }
            guard let reminderID = args["id"] as? String,
                  let reminder = self.eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder else {
                self.reject(id, code: "not_found", message: "The reminder could not be found.")
                return
            }
            if let title = args["title"] as? String { reminder.title = title }
            if let notes = args["notes"] as? String { reminder.notes = notes }
            if let completed = args["completed"] as? Bool { reminder.isCompleted = completed }
            if args.keys.contains("due") {
                if let due = self.date(from: args["due"]) {
                    reminder.dueDateComponents = Calendar.current.dateComponents(in: TimeZone.current, from: due)
                } else {
                    reminder.dueDateComponents = nil
                }
            }
            do {
                try self.eventStore.save(reminder, commit: true)
                self.resolve(id, value: ["id": reminder.calendarItemIdentifier, "updated": true])
            } catch {
                self.reject(id, code: "reminder_failed", message: error.localizedDescription)
            }
        }
    }

    private func deleteReminder(id: String, args: [String: Any]) {
        requestReminderAccess { [weak self] granted, error in
            guard let self else { return }
            guard granted else {
                self.reject(id, code: "system_permission_denied", message: error?.localizedDescription ?? "iOS Reminders access was denied.")
                return
            }
            guard let reminderID = args["id"] as? String,
                  let reminder = self.eventStore.calendarItem(withIdentifier: reminderID) as? EKReminder else {
                self.reject(id, code: "not_found", message: "The reminder could not be found.")
                return
            }
            do {
                try self.eventStore.remove(reminder, commit: true)
                self.resolve(id, value: ["deleted": true])
            } catch {
                self.reject(id, code: "reminder_failed", message: error.localizedDescription)
            }
        }
    }

    private func requestReminderAccess(_ completion: @escaping @MainActor (Bool, Error?) -> Void) {
        if #available(iOS 17.0, *) {
            eventStore.requestFullAccessToReminders { granted, error in
                Task { @MainActor in completion(granted, error) }
            }
        } else {
            eventStore.requestAccess(to: .reminder) { granted, error in
                Task { @MainActor in completion(granted, error) }
            }
        }
    }

    private func installNotificationSound(id: String, args: [String: Any]) {
        guard let name = args["name"] as? String,
              name.range(of: #"^[A-Za-z0-9_-]{1,64}\.(caf|wav|aiff)$"#,
                         options: [.regularExpression, .caseInsensitive]) != nil,
              let base64 = args["base64"] as? String,
              base64.count <= 7_000_000,
              let data = Data(base64Encoded: base64),
              !data.isEmpty, data.count <= 5_000_000 else {
            reject(id, code: "invalid_sound", message: "Provide a .caf, .wav, or .aiff filename and up to 5 MB of base64 audio.")
            return
        }
        do {
            let sounds = try FileManager.default.url(for: .libraryDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
                .appendingPathComponent("Sounds", isDirectory: true)
            try FileManager.default.createDirectory(at: sounds, withIntermediateDirectories: true)
            try data.write(to: sounds.appendingPathComponent(name), options: .atomic)
            resolve(id, value: ["installed": true, "name": name])
        } catch {
            reject(id, code: "sound_install_failed", message: error.localizedDescription)
        }
    }

    private func scheduleNotification(id: String, args: [String: Any]) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, error in
            guard let self else { return }
            guard granted else {
                Task { @MainActor in
                    self.reject(id, code: "system_permission_denied", message: error?.localizedDescription ?? "iOS notification permission was denied.")
                }
                return
            }
            Task { @MainActor in
                let content = UNMutableNotificationContent()
                content.title = args["title"] as? String ?? "HTMLApp"
                content.body = args["body"] as? String ?? ""
                if args["silent"] as? Bool == true {
                    content.sound = nil
                } else if let name = args["sound"] as? String,
                          name.range(of: #"^[A-Za-z0-9_-]{1,64}\.(caf|wav|aiff)$"#,
                                         options: [.regularExpression, .caseInsensitive]) != nil {
                    content.sound = UNNotificationSound(named: UNNotificationSoundName(rawValue: name))
                } else {
                    content.sound = .default
                }

                let requestedID = (args["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let identifier = "native.\(self.appID)." + ((requestedID?.isEmpty == false ? requestedID! : UUID().uuidString))
                let fireDate = self.date(from: args["at"])
                let seconds = max(1, fireDate?.timeIntervalSinceNow ?? (args["afterSeconds"] as? Double ?? 1))
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)

                // Tag the notification with its app so taps and action buttons reach it.
                var userInfo: [String: Any] = ["htmlAppID": self.appID]
                if let extra = args["userInfo"] as? [String: Any] {
                    var strings: [String: String] = [:]
                    for (key, value) in extra.prefix(20) where key.count <= 64 {
                        strings[key] = String(String(describing: value).prefix(500))
                    }
                    userInfo["htmlAppUserInfo"] = strings
                }
                let actions = Self.notificationActions(from: args["actions"])
                let category: UNNotificationCategory?
                if actions.isEmpty {
                    category = nil
                } else {
                    let signature = actions.map { "\($0.identifier):\($0.title):\($0.options.rawValue)" }.joined(separator: "|")
                    var hash: UInt64 = 5381
                    for byte in signature.utf8 { hash = (hash &* 33) ^ UInt64(byte) }
                    let categoryID = "htmlapp.actions.\(self.appID).\(String(hash, radix: 36))"
                    category = UNNotificationCategory(identifier: categoryID, actions: actions, intentIdentifiers: [], options: [])
                    content.categoryIdentifier = categoryID
                    userInfo["htmlAppForegroundActions"] = actions.filter { $0.options.contains(.foreground) }.map(\.identifier)
                }
                content.userInfo = userInfo
                let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)

                let center = UNUserNotificationCenter.current()
                let add = {
                    center.add(request) { error in
                        Task { @MainActor in
                            if let error { self.reject(id, code: "notification_failed", message: error.localizedDescription) }
                            else { self.resolve(id, value: ["id": identifier, "scheduled": true]) }
                        }
                    }
                }
                if let category {
                    // Categories must be registered before the notification is added.
                    center.getNotificationCategories { existing in
                        var merged = existing.filter { $0.identifier != category.identifier }
                        merged.insert(category)
                        center.setNotificationCategories(merged)
                        add()
                    }
                } else {
                    add()
                }
            }
        }
    }

    /// Up to four buttons: [{id, title, destructive?, foreground?}].
    private static func notificationActions(from raw: Any?) -> [UNNotificationAction] {
        guard let items = raw as? [[String: Any]] else { return [] }
        return items.prefix(4).compactMap { item in
            guard let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  id.range(of: #"^[A-Za-z0-9_.-]{1,64}$"#, options: .regularExpression) != nil,
                  let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { return nil }
            var options: UNNotificationActionOptions = []
            if item["destructive"] as? Bool == true { options.insert(.destructive) }
            if item["foreground"] as? Bool == true { options.insert(.foreground) }
            return UNNotificationAction(identifier: id, title: String(title.prefix(40)), options: options)
        }
    }

    private func cancelNotifications(id: String, args: [String: Any]) {
        let center = UNUserNotificationCenter.current()
        let prefix = "native.\(appID)."
        if let rawID = args["id"] as? String, !rawID.isEmpty {
            let identifier = rawID.hasPrefix(prefix) ? rawID : prefix + rawID
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            resolve(id, value: ["cancelled": true])
            return
        }

        center.getPendingNotificationRequests { [weak self] requests in
            guard let self else { return }
            let ids = requests.map(\.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers: ids)
            center.removeDeliveredNotifications(withIdentifiers: ids)
            Task { @MainActor in self.resolve(id, value: ["cancelled": true, "count": ids.count]) }
        }
    }

    private func authenticate(id: String, args: [String: Any]) {
        let context = LAContext()
        let biometricsOnly = args["biometricsOnly"] as? Bool ?? false
        let policy: LAPolicy = biometricsOnly ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
        var authError: NSError?
        guard context.canEvaluatePolicy(policy, error: &authError) else {
            reject(id, code: "biometrics_unavailable", message: authError?.localizedDescription ?? "Device authentication is unavailable.")
            return
        }
        let reason = (args["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        context.evaluatePolicy(policy, localizedReason: reason?.isEmpty == false ? reason! : "Authenticate to continue in this HTML app.") { [weak self] success, error in
            Task { @MainActor in
                guard let self else { return }
                if success {
                    self.resolve(id, value: ["authenticated": true, "biometryType": self.biometryName(context.biometryType)])
                } else {
                    self.reject(id, code: "authentication_failed", message: error?.localizedDescription ?? "Authentication failed.")
                }
            }
        }
    }

    private func biometryName(_ type: LABiometryType) -> String {
        if #available(iOS 17.0, *), type == .opticID { return "opticID" }
        switch type {
        case .faceID: return "faceID"
        case .touchID: return "touchID"
        default: return "none"
        }
    }

    private func secureStorageSet(id: String, args: [String: Any]) {
        guard appID != "PREVIEW" else {
            reject(id, code: "preview_restricted", message: "Secure storage is unavailable in preview mode.")
            return
        }
        guard let key = validStorageKey(args["key"] as? String),
              let value = args["value"] as? String,
              let data = value.data(using: .utf8) else {
            reject(id, code: "invalid_arguments", message: "secureStorage.set requires a non-empty key and string value.")
            return
        }
        let service = secureStorageService
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecSuccess { resolve(id, value: ["stored": true]) }
        else { reject(id, code: "keychain_failed", message: "Keychain write failed (\(status)).") }
    }

    private func secureStorageGet(id: String, args: [String: Any]) {
        guard let key = validStorageKey(args["key"] as? String) else {
            reject(id, code: "invalid_arguments", message: "secureStorage.get requires a non-empty key.")
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: secureStorageService,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            resolve(id, value: ["value": NSNull()])
        } else if status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) {
            resolve(id, value: ["value": value])
        } else {
            reject(id, code: "keychain_failed", message: "Keychain read failed (\(status)).")
        }
    }

    private func secureStorageRemove(id: String, args: [String: Any]) {
        guard let key = validStorageKey(args["key"] as? String) else {
            reject(id, code: "invalid_arguments", message: "secureStorage.remove requires a non-empty key.")
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: secureStorageService,
            kSecAttrAccount as String: key
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound { resolve(id, value: ["removed": true]) }
        else { reject(id, code: "keychain_failed", message: "Keychain delete failed (\(status)).") }
    }

    private var secureStorageService: String { "com.mekabrine.htmlapp.native.\(appID)" }

    private func validStorageKey(_ raw: String?) -> String? {
        let key = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty, key.count <= 128 else { return nil }
        return key
    }

    private func speak(id: String, args: [String: Any]) {
        guard let text = args["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            reject(id, code: "invalid_arguments", message: "speech.speak requires text.")
            return
        }
        let utterance = AVSpeechUtterance(string: String(text.prefix(20_000)))
        if let language = args["language"] as? String { utterance.voice = AVSpeechSynthesisVoice(language: language) }
        if let rate = args["rate"] as? Double { utterance.rate = Float(max(0.1, min(rate, 0.6))) }
        if let pitch = args["pitch"] as? Double { utterance.pitchMultiplier = Float(max(0.5, min(pitch, 2.0))) }
        speechSynthesizer.speak(utterance)
        resolve(id, value: ["speaking": true])
    }

    private func date(from value: Any?) -> Date? {
        if let timestamp = value as? Double {
            return Date(timeIntervalSince1970: timestamp > 10_000_000_000 ? timestamp / 1000 : timestamp)
        }
        if let number = value as? NSNumber {
            let timestamp = number.doubleValue
            return Date(timeIntervalSince1970: timestamp > 10_000_000_000 ? timestamp / 1000 : timestamp)
        }
        guard let string = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: string)
    }

    private func importFile(url: URL, namespace: String, preferredName: String? = nil, typeIdentifier: String? = nil) -> [String: Any]? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let root = SourceCache.shared.baseURL(appID: appID)
        let folderName = "native-imports/\(namespace)/\(UUID().uuidString)"
        let folder = root.appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var filename = (preferredName?.isEmpty == false ? preferredName! : url.lastPathComponent)
        if filename.isEmpty { filename = "import" }
        if URL(fileURLWithPath: filename).pathExtension.isEmpty,
           let typeIdentifier,
           let type = UTType(typeIdentifier),
           let ext = type.preferredFilenameExtension {
            filename += ".\(ext)"
        }
        filename = safeFilename(filename)
        let destination = folder.appendingPathComponent(filename)
        do {
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.copyItem(at: url, to: destination)
            let attributes = try? FileManager.default.attributesOfItem(atPath: destination.path)
            let bytes = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            let relative = folderName + "/" + filename
            let type = UTType(filenameExtension: destination.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            var item: [String: Any] = [
                "name": filename,
                "url": relative,
                "mimeType": type,
                "size": bytes
            ]
            // Provide a directly renderable URL for photo picker consumers.
            // Relative file paths alone are not always accessible to generated
            // HTML pages, particularly when their base URL differs.
            if namespace == "photos", type.hasPrefix("image/"),
               bytes > 0, bytes <= 20_000_000,
               let imageData = try? Data(contentsOf: destination) {
                let displayURL = "data:\(type);base64,\(imageData.base64EncodedString())"
                item["dataURL"] = displayURL
                // Legacy apps call fetch(picks[0].url) directly. A relative
                // native-imports path is not reliably fetchable by WKWebView.
                item["localURL"] = relative
                item["url"] = displayURL
            }
            return item
        } catch {
            return nil
        }
    }

    private func localResourceURL(_ relative: String) -> URL? {
        guard !relative.isEmpty,
              !relative.hasPrefix("/"),
              !relative.contains("..") else { return nil }
        let root = SourceCache.shared.baseURL(appID: appID).standardizedFileURL
        let candidate = root.appendingPathComponent(relative).standardizedFileURL
        guard candidate.path.hasPrefix(root.path + "/"),
              FileManager.default.fileExists(atPath: candidate.path) else { return nil }
        return candidate
    }

    private func safeFilename(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t")
        let cleaned = raw.components(separatedBy: forbidden).joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        return String((cleaned.isEmpty ? "import" : cleaned).prefix(180))
    }

    private func configurePopover(_ sheet: UIActivityViewController, presenter: UIViewController) {
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
    }

    private func topViewController() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return nil }
        var current = root
        while let presented = current.presentedViewController { current = presented }
        if let navigation = current as? UINavigationController { return navigation.visibleViewController ?? navigation }
        if let tab = current as? UITabBarController { return tab.selectedViewController ?? tab }
        return current
    }

    private func audioServiceForApp() -> HTMLAppAudioService {
        if let audioService { return audioService }
        let service = HTMLAppAudioService(root: SourceCache.shared.baseURL(appID: appID)) {
            [weak self] detail in self?.emitAudioEvent(detail)
        }
        audioService = service
        return service
    }

    private func emitNativeListRefresh(sessionID: String) {
        let detail = ["sessionID": sessionID]
        guard let data = try? JSONSerialization.data(withJSONObject: detail),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript(
            "window.dispatchEvent(new CustomEvent('htmlapp:ui-list-refresh', { detail: \(json) }));")
    }

    private func emitAIStreamEvent(_ detail: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(detail),
              let data = try? JSONSerialization.data(withJSONObject: detail),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript(
            "window.dispatchEvent(new CustomEvent('htmlapp:ai-stream', { detail: \(json) }));")
    }

    private func emitNetworkEvent(_ detail: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(detail),
              let data = try? JSONSerialization.data(withJSONObject: detail),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript(
            "window.dispatchEvent(new CustomEvent('htmlapp:network', { detail: \(json) }));")
    }

    private func emitAudioEvent(_ detail: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(detail),
              let data = try? JSONSerialization.data(withJSONObject: detail),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript(
            "window.dispatchEvent(new CustomEvent('htmlapp:audio', { detail: \(json) }));")
    }

    private func emitGamepadEvent(_ detail: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(detail),
              let data = try? JSONSerialization.data(withJSONObject: detail),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript(
            "window.dispatchEvent(new CustomEvent('htmlapp:gamepad', { detail: \(json) }));")
    }

    private func emitBLEEvent(_ detail: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(detail),
              let data = try? JSONSerialization.data(withJSONObject: detail),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript(
            "window.dispatchEvent(new CustomEvent('htmlapp:ble', { detail: \(json) }));")
    }

    private func resolve(_ id: String, value: Any) {
        sendCallback(id: id, ok: true, value: value)
    }

    private func reject(_ id: String, code: String, message: String) {
        sendCallback(id: id, ok: false, value: ["code": code, "message": message])
    }

    private func sendCallback(id: String, ok: Bool, value: Any) {
        let payload: [Any] = [id, ok, value]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.__htmlappNativeResolve && window.__htmlappNativeResolve.apply(null, \(json));")
    }
}

enum HTMLNativeAPIScript {
    static let source = #"""
    (() => {
      if (window.HTMLAppNative) return;

      let sequence = 0;
      const pending = new Map();

      const call = (method, args = {}, options = {}) => new Promise((resolve, reject) => {
        if (options.signal?.aborted) {
          reject(Object.assign(new Error('Native request cancelled.'), { code: 'cancelled' }));
          return;
        }
        const handler = window.webkit?.messageHandlers?.htmlappNative;
        if (!handler) {
          reject(Object.assign(new Error('HTMLApp native bridge is unavailable.'), { code: 'bridge_unavailable' }));
          return;
        }
        const id = `native-${Date.now()}-${++sequence}`;
        if (typeof options.onDispatch === 'function') options.onDispatch(id);
        // Pickers and system authorization sheets may stay open longer than
        // simple data calls. Every pending request still has a finite deadline.
        const interactive = /^(controls\.configure|files\.pick|photos\.(?:pick|read)|contacts\.pick|calendar\.|nfc\.readNDEF|health\.today|biometrics\.|share\.|speech\.listen|speech\.recognize|audio\.record|video\.capture|ui\.(?:alert|menu|datePicker|colorPicker|list|controls))/.test(method);
        const deadline = interactive ? 180000 : (method.startsWith('ai.') ? 120000 : 30000);
        const cancelNative = () => {
          try { handler.postMessage({ id: 'cancel-' + id, method: 'bridge.cancel', args: { targetID: id } }); } catch (_) {}
        };
        const timer = setTimeout(() => {
          if (!pending.has(id)) return;
          pending.delete(id);
          options.signal?.removeEventListener('abort', onAbort);
          if (method === 'ui.controls') cancelNative();
          const error = new Error('Native request timed out: ' + method);
          error.code = 'native_timeout';
          reject(error);
        }, deadline);
        const onAbort = () => {
          const item = pending.get(id);
          if (!item) return;
          pending.delete(id);
          clearTimeout(timer);
          options.signal?.removeEventListener('abort', onAbort);
          cancelNative();
          reject(Object.assign(new Error('Native request cancelled.'), { code: 'cancelled' }));
        };
        pending.set(id, { resolve, reject, method, timer, onAbort, cancelNative, signal: options.signal });
        options.signal?.addEventListener('abort', onAbort, { once: true });
        try {
          handler.postMessage({ id, method, args, protocolVersion: 2 });
        } catch (error) {
          clearTimeout(timer);
          pending.delete(id);
          options.signal?.removeEventListener('abort', onAbort);
          reject(error);
        }
      });

      window.__htmlappNativeResolve = (id, ok, value) => {
        const item = pending.get(id);
        if (!item) return;
        pending.delete(id);
        clearTimeout(item.timer);
        item.signal?.removeEventListener('abort', item.onAbort);
        if (ok) {
          if (item.method === 'widgets.configure') document.getElementById('__htmlappWidgetError')?.remove();
          item.resolve(value);
          return;
        }
        const error = new Error(value?.message || 'Native operation failed.');
        error.code = value?.code || 'native_error';
        if (item.method === 'widgets.configure') {
          // Existing generated apps may swallow the rejection behind a generic error.
          // Show a safe native diagnostic without changing their saved HTML/local data.
          let panel = document.getElementById('__htmlappWidgetError');
          if (!panel) {
            panel = document.createElement('div');
            panel.id = '__htmlappWidgetError';
            panel.setAttribute('role', 'alert');
            const phone = /iPhone|iPod/i.test(navigator.userAgent || '') || !window.matchMedia?.('(min-width: 600px)').matches;
            const edge = phone ? 'top:calc(env(safe-area-inset-top, 0px) + 12px);' : 'bottom:12px;';
            panel.style.cssText = 'position:fixed;' + edge + 'left:12px;right:12px;z-index:2147483647;padding:16px;background:#321b20;color:white;border:1px solid #f99;border-radius:12px;font:14px system-ui;max-height:40vh;overflow:auto';
            (document.body || document.documentElement).appendChild(panel);
          }
          panel.replaceChildren();
          const detail = document.createElement('div');
          detail.textContent = 'Widget publication failed [' + error.code + ']: ' + error.message;
          const close = document.createElement('button');
          close.textContent = 'Dismiss';
          close.onclick = () => panel.remove();
          panel.append(detail, close);
        }
        item.reject(error);
      };

      window.addEventListener('htmlapp:native-tab-select', event => {
        // Wait for UIKit mount to hide HTML fallback; an RPC alone is insufficient.
        for (const fallback of document.querySelectorAll('[data-htmlapp-tab-fallback]'))
          fallback.hidden = true;
        const fn = window.HTMLAppNative?.tabs?._handlers?.[event.detail?.id];
        if (typeof fn === 'function') fn(event.detail.id);
      });

      // PHPicker returns file-backed originals. Fetch the bytes in bounded
      // chunks instead of sending one huge base64 response through WKWebView.
      const originalFetch = typeof window.fetch === 'function' ? window.fetch.bind(window) : () => Promise.reject(new Error('Fetch unavailable'));
      const readPickedPhoto = async (url, options, method = 'photos.read') => {
        const parts = [];
        let offset = 0;
        let total = null;
        let mime = 'application/octet-stream';
        while (true) {
          if (options?.signal?.aborted) throw new DOMException('Import cancelled', 'AbortError');
          const piece = await call(method, { url, offset, length: 192 * 1024 });
          const raw = atob(piece.data || '');
          const bytes = new Uint8Array(raw.length);
          for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
          if (!bytes.length && !piece.complete) throw new Error('Photo import stopped unexpectedly');
          parts.push(bytes);
          offset += bytes.length;
          total = piece.total;
          mime = piece.mimeType || mime;
          if (piece.complete) break;
          if (!Number.isSafeInteger(total) || offset > total) throw new Error('Invalid photo import size');
        }
        const blob = new Blob(parts, { type: mime });
        return new Response(blob, { status: 200, headers: { 'Content-Type': mime } });
      };
      window.fetch = (resource, options) => {
        const value = typeof resource === 'string' ? resource : (resource?.url || '');
        const normalized = value.startsWith('./') ? value.slice(2) : value;
        if (normalized.startsWith('native-imports/files/')) {
          return readPickedPhoto(normalized, options, 'files.read');
        }
        if (!normalized.startsWith('native-imports/photos/')) {
          return originalFetch(resource, options);
        }
        return readPickedPhoto(normalized, options);
      };

      // In-memory, bounded tool-calling conversation over existing RPCs.
      // Sensitive tool results require fresh consent before forwarding to AI.
      const createAISession = (settings = {}) => {
        const catalog = {
          'calendar.events': ['Read calendar events', true],
          'reminders.list': ['Read reminders', true],
          'health.today': ['Read today health metrics', true],
          'db.get': ['Read a stored app document', true],
          'db.query': ['Read stored app documents', true],
          'db.search': ['Search stored app documents', true],
          'db.searchFullText': ['Full-text search stored app documents', true],
          'device.battery': ['Read battery charge and device heat status', false],
          'location.current': ['Read current device location', true],
          'reminders.create': ['Create a reminder', true],
          'calendar.createEvent': ['Create a calendar event', true]
        };
        const enabled = [...new Set(Array.isArray(settings.tools) ? settings.tools : [])]
          .filter(key => typeof key === 'string' && Object.hasOwn(catalog, key))
          .slice(0, 8);
        const system = String(settings.system || 'Be accurate and concise.').slice(0, 600);
        const history = [];
        let inFlight = false;
        const ask = async (question, options = {}) => {
          const input = String(question || '').trim();
          if (!input || input.length > 1800)
            throw new RangeError('Use 1 to 1800 characters.');
          if (inFlight) throw new Error('This AI session is already busy.');
          if (options.signal?.aborted) throw new Error('AI session cancelled.');
          inFlight = true;
          const observations = [];
          try {
            for (let round = 0; round < 4; round++) {
              if (options.signal?.aborted) throw new Error('AI session cancelled.');
              const task = {
                conversation: history.slice(-6).map(item => ({
                  role: item.role, content: item.content.slice(0, 500)
                })).concat([{ role: 'user', content: input }]),
                tools: enabled.map(name => ({ name, description: catalog[name][0],
                  args: 'JSON object matching native API arguments' })),
                observations: observations.slice(-3)
              };
              const output = await call('ai.complete', {
                system: system + '\nReply using JSON {"type":"answer","text":"..."} ' +
                  'or {"type":"tool","name":"approved tool","arguments":{...}}. ' +
                  'One tool per reply. Never invent methods or claim unverified results.',
                prompt: JSON.stringify(task).slice(0, 6500),
                maxTokens: 1000
              }, { signal: options.signal });
              const raw = String(output?.text || '');
              let reply;
              try { reply = JSON.parse(raw); }
              catch (_) { reply = { type: 'answer', text: raw }; }
              if (reply?.type !== 'tool') {
                const text = String(reply?.text || raw).slice(0, 12000);
                history.push({ role: 'user', content: input });
                history.push({ role: 'assistant', content: text });
                if (history.length > 12) history.splice(0, history.length - 12);
                return { text, toolCalls: observations.length };
              }
              const name = reply.name;
              if (!enabled.includes(name) || observations.length >= 3) {
                observations.push({ error: 'Tool not enabled or limit reached.' });
                continue;
              }
              const args = reply.arguments && typeof reply.arguments === 'object' &&
                !Array.isArray(reply.arguments) ? reply.arguments : {};
              if (catalog[name][1]) {
                const approval = await call('ui.alert', {
                  title: 'Allow this AI tool call?',
                  message: catalog[name][0] + '. This may read personal data or ' +
                    'change your records. Results will go to your configured AI ' +
                    'provider. Approve this one call?',
                  actions: [
                    { id: 'deny', title: 'Not now', style: 'cancel' },
                    { id: 'allow', title: 'Allow Once', style: 'default' }
                  ]
                }, { signal: options.signal });
                if (approval?.cancelled || approval?.id !== 'allow') {
                  observations.push({ name, error: 'User denied access.' });
                  continue;
                }
              }
              try {
                let result;
                if (name === 'location.current') {
                  result = await new Promise((resolve, reject) => {
                    if (!navigator.geolocation) return reject(new Error('Location unavailable.'));
                    navigator.geolocation.getCurrentPosition(
                      p => resolve({ latitude: p.coords.latitude,
                        longitude: p.coords.longitude, accuracy: p.coords.accuracy }),
                      reject, { enableHighAccuracy: false, timeout: 15000 });
                  });
                } else if (name === 'db.searchFullText') {
                  result = await call('db.search', { ...args, mode: 'fts' },
                    { signal: options.signal });
                } else {
                  result = await call(name, args, { signal: options.signal });
                }
                observations.push({ name, result: JSON.stringify(result).slice(0, 2000) });
              } catch (error) {
                observations.push({ name,
                  error: String(error?.message || 'Unavailable').slice(0, 160) });
              }
            }
            throw new Error('The AI did not finish within its three-tool limit.');
          } finally {
            inFlight = false;
          }
        };
        return Object.freeze({
          ask,
          clear: () => { if (inFlight) throw new Error('AI busy.'); history.length = 0; },
          get history() { return history.map(item => ({ ...item })); },
          get tools() { return enabled.slice(); }
        });
      };

      // One router owns visibility for apps that opt into managed screens.
      let screenRouter = null;
      const screens = {
        configure: async ({ items, selected } = {}) => {
          if (screenRouter) throw new Error('Configure screens once per document.');
          if (!Array.isArray(items) || items.length < 1 || items.length > 7)
            throw new RangeError('Provide 1 to 7 screen tabs.');
          const pages = new Map();
          for (const page of document.querySelectorAll('[data-htmlapp-screen]')) {
            const id = page.getAttribute('data-htmlapp-screen');
            if (!id || pages.has(id)) throw new Error('Screen IDs must be unique and nonempty.');
            pages.set(id, page);
          }
          const ids = new Set(items.map(item => item.id));
          const initial = selected ?? items[0].id;
          if (ids.size !== items.length || ids.size !== pages.size || !ids.has(initial)
              || [...ids].some(id => !pages.has(id)))
            throw new Error('Every screen must have exactly one matching tab ID.');
          const show = id => {
            if (!pages.has(id)) return;
            screenRouter.active = id;
            for (const [key, page] of pages) page.hidden = key !== id;
            for (const control of document.querySelectorAll('[data-htmlapp-go]')) {
              if (control.getAttribute('data-htmlapp-go') === id) control.setAttribute('aria-current', 'page');
              else control.removeAttribute('aria-current');
            }
          };
          screenRouter = { show, pages, active: initial, native: false };
          show(initial);
          const setNative = enabled => {
            screenRouter.native = enabled;
            for (const fallback of document.querySelectorAll('[data-htmlapp-tab-fallback]'))
              fallback.hidden = enabled;
          };
          screenRouter.setNative = setNative;
          setNative(false);
          window.addEventListener('htmlapp:native-tab-select', event => {
            const id = event.detail?.id;
            if (!pages.has(id)) return;
            const mounted = screenRouter.native;
            setNative(true);
            // The first event confirms UIKit mounted, which can happen after
            // configure resolves. Preserve navigation made while waiting.
            if (!mounted && screenRouter.active !== id) void screens.go(screenRouter.active);
            else show(id);
          });
          document.addEventListener('click', event => {
            if (event.defaultPrevented || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
            const control = event.target?.closest?.('[data-htmlapp-go]');
            const id = control?.getAttribute('data-htmlapp-go');
            if (!pages.has(id) || control.disabled || control.getAttribute('aria-disabled') === 'true') return;
            event.preventDefault();
            void screens.go(id);
          });
          try {
            await api.tabs.configure({ items, selected: initial });
          } catch {
            // The HTML controls already work without UIKit.
          }
          return { enabled: screenRouter.native };
        },
        go: async id => {
          if (!screenRouter?.pages.has(id)) return false;
          if (screenRouter.native) {
            try {
              // UIKit emits the same selection event as a tap on the tab bar.
              await api.tabs.select(id);
              return true;
            } catch {
              screenRouter.setNative(false);
            }
          }
          screenRouter.show(id);
          return true;
        }
      };

      let nearbyTail = Promise.resolve();
      let pendingNearby = 0;
      function nearbyPlaces(latitude, longitude, query) {
        if (pendingNearby >= 8) {
          return Promise.reject(Object.assign(new Error('Wait for nearby searches to finish.'), { code: 'map_lookup_in_progress' }));
        }
        pendingNearby++;
        const result = nearbyTail.then(() => call('map.nearbyPlaces', { latitude, longitude, query }));
        nearbyTail = result.then(() => { pendingNearby--; }, () => { pendingNearby--; });
        return result;
      }

      const api = {
        call,
        capabilities: () => call('capabilities.list'),
        permissions: {
          status: (permission) => call('permissions.status', { permission }),
          request: (permission) => call('permissions.request', { permission }),
          openSettings: () => call('permissions.openSettings')
        },
        ui: {
          controls: (options = {}, request = {}) => {
            if (globalThis.navigator?.userActivation?.isActive === false) {
              return Promise.reject(Object.assign(new Error('Open native controls from a user tap.'), {code: 'gesture_required'}));
            }
            return call('ui.controls', options, request);
          },
          alert: (options = {}) => call('ui.alert', options),
          menu: (options = {}) => call('ui.menu', options),
          datePicker: (options = {}) => call('ui.datePicker', options),
          colorPicker: (options = {}) => call('ui.colorPicker', options),
          list: (options = {}) => call('ui.list', options),
          listUpdate: (items = [], sessionID) =>
            call('ui.listUpdate', sessionID ? { items, sessionID } : { items }),
          glassShow: ({x, y, width, height}) => call('ui.glassShow', {x, y, width, height}),
          glassHide: () => call('ui.glassHide'),
          listDismiss: () => call('ui.listDismiss')
        },
        events: {
          on: (name, handler) => {
            if (typeof handler !== 'function' || !/^[a-z0-9:-]{1,60}$/.test(name))
              throw new TypeError('Provide a supported event name and listener.');
            const listener = event => handler(event.detail);
            window.addEventListener('htmlapp:' + name, listener);
            return () => window.removeEventListener('htmlapp:' + name, listener);
          }
        },
        music: {
          loadBank: (url, program = 0) => call('music.loadBank', {url, program}),
          noteOn: (note, velocity = 90) => call('music.noteOn', {note, velocity}),
          noteOff: note => call('music.noteOff', {note}),
          stop: () => call('music.stop')
        },
        midi: {
          destinations: () => call('midi.destinations'),
          send: (destination, bytes) => call('midi.send', {destination, bytes})
        },
        coreML: {
          load: url => call('coreML.load', {url}),
          infer: (modelID, imageURL) => call('coreML.infer', {modelID, imageURL}),
          unload: modelID => call('coreML.unload', {modelID})
        },
        camera: {
          startFrames: options => call('camera.startFrames', options),
          captureFrame: () => call('camera.captureFrame'),
          stopFrames: () => call('camera.stopFrames'),
          capturePhoto: (options = {}) => call('camera.capturePhoto', options)
        },
        video: {
          capture: (options = {}) => call('video.capture', options)
        },
        audio: {
          record: (options = {}) => call('audio.record', options),
          stopRecording: () => call('audio.stopRecording'),
          cancelRecording: () => call('audio.cancelRecording'),
          levels: () => call('audio.levels'),
          play: (url) => call('audio.play', { url: String(url || '') }),
          pause: () => call('audio.pause'),
          stop: () => call('audio.stop')
        },
        backend: {
          request: (options) => call('backend.request', options),
          subscribe: (session) => call('backend.subscribe', {session}),
          unsubscribe: (session) => call('backend.unsubscribe', {session}),
          status: () => call('backend.status'),
          read: () => call('backend.read'),
          notify: ({ title, body }) => call('backend.notify', { title, body })
        },
        network: {
          request: (options = {}) => {
            const { signal, ...args } = options;
            return call('network.request', args, { signal });
          },
          status: () => call('network.status'),
          allowedDomains: () => call('network.allowedDomains'),
          revokeDomain: (host) => call('network.revokeDomain', { host })
        },
        nfc: {
          available: () => call('nfc.available'),
          readNDEF: () => call('nfc.readNDEF'),
          writeText: (text) => call('nfc.writeText', { text })
        },
        health: {
          available: () => call('health.available'),
          today: (quantity) => call('health.today', { quantity }),
          range: (quantity, start, end) => call('health.range', { quantity, start, end })
        },
        location: {
          backgroundEnable: (distanceMeters = 25) => call('location.backgroundEnable', {distanceMeters}),
          backgroundDisable: () => call('location.backgroundDisable'),
          backgroundStatus: () => call('location.backgroundStatus'),
          backgroundRead: () => call('location.backgroundRead'),
          distance: (latitude1, longitude1, latitude2, longitude2) =>
            call('location.distance', { latitude1, longitude1, latitude2, longitude2 }),
          geocode: (query) => call('location.geocode', { query: String(query ?? '') }),
          reverseGeocode: (latitude, longitude) => call('location.reverseGeocode', { latitude, longitude }),
          roadSpeedLimit: (latitude, longitude) => call('location.roadSpeedLimit', { latitude, longitude })
        },
        scene: {
          show: options => call('scene.show', options),
          hide: () => call('scene.hide'),
          onSelect: callback => { const handler = event => callback(event.detail); window.addEventListener('htmlapp:scene-select', handler); return () => window.removeEventListener('htmlapp:scene-select', handler); }
        },
        map: {
          nearbyPlaces,
          walkingRoute: (latitude, longitude, destinationLatitude, destinationLongitude) =>
            call('map.walkingRoute', { latitude, longitude, destinationLatitude, destinationLongitude }),
          drivingETA: (latitude, longitude, destinationLatitude, destinationLongitude) =>
            call('map.drivingETA', { latitude, longitude, destinationLatitude, destinationLongitude }),
          embed: options => call('map.embed', options),
          hide: () => call('map.hide'),
          onSelect: callback => { const handler = event => callback(event.detail); window.addEventListener('htmlapp:map-select', handler); return () => window.removeEventListener('htmlapp:map-select', handler); },
          show: (options = {}) => call('map.show', options)
        },
        image: {
          filter: (url, effect) => call('image.filter', { url, effect })
        },
        pdf: {
          inspect: (url) => call('pdf.inspect', { url })
        },
        vision: {
          recognizeText: (imageDataURL) => call('vision.recognizeText', { imageDataURL }),
          scanCodes: (imageDataURL) => call('vision.scanCodes', { imageDataURL }),
          classifyImage: (imageDataURL) => call('vision.classifyImage', { imageDataURL }),
          detectFaces: (imageDataURL) => call('vision.detectFaces', { imageDataURL })
        },
        language: {
          detect: (text) => call('language.detect', { text: String(text ?? '') }),
          tokenize: (text) => call('language.tokenize', { text: String(text ?? '') }),
          sentiment: (text) => call('language.sentiment', { text: String(text ?? '') }),
          entities: (text) => call('language.entities', { text: String(text ?? '') })
        },
        spotlight: {
          enable: () => call('spotlight.enable'),
          index: (key, title, summary) => call('spotlight.index', { key, title, summary }),
          remove: (key) => call('spotlight.remove', { key }),
          clear: () => call('spotlight.clear')
        },
        shortcuts: {
          consumeAction: (appName) => call('shortcuts.consumeAction', { appName })
        },
        db: {
          put: (collection, id, document) => call('db.put', { collection, id, document }),
          get: (collection, id) => call('db.get', { collection, id }),
          delete: (collection, id) => call('db.delete', { collection, id }),
          query: (collection, options = {}) => call('db.query', { collection, ...options }),
          count: (collection) => call('db.count', { collection }),
          search: (collection, text, limit = 50) => call('db.search', { collection, text, limit }),
          searchFullText: (collection, text, limit = 50) =>
            call('db.search', { collection, text, limit, mode: 'fts' }),
          vectorSearch: (collection, text, limit = 20) =>
            call('db.vectorSearch', { collection, text, limit }),
          export: () => call('db.export'),
          import: (payload) => call('db.import', { payload })
        },
        ai: {
          available: () => call('ai.available'),
          localAvailable: () => call('ai.localAvailable'),
          localComplete: (options = {}) => {
            const { signal, ...args } = options;
            let requestID;
            const cancel = () => {
              if (requestID) void call('ai.cancel', { requestID }).catch(() => {});
            };
            signal?.addEventListener('abort', cancel, { once: true });
            return call('ai.localComplete', args, {
              signal, onDispatch: id => { requestID = id; }
            }).finally(() => signal?.removeEventListener('abort', cancel));
          },
          complete: (options = {}) => call('ai.complete', options),
          stream: (options = {}) => {
            const { signal, onToken, ...args } = options;
            let requestID = null;
            const onChunk = event => {
              const detail = event.detail || {};
              if (detail.requestID !== requestID || !detail.delta) return;
              if (typeof onToken === 'function') {
                try { onToken(detail.delta, detail); }
                catch (error) { console.error('AI stream listener failed:', error); }
              }
            };
            window.addEventListener('htmlapp:ai-stream', onChunk);
            return call('ai.stream', args, {
              signal,
              onDispatch: id => { requestID = id; }
            }).finally(() => {
              window.removeEventListener('htmlapp:ai-stream', onChunk);
            });
          },
          classify: (options = {}) => call('ai.classify', options),
          cancel: (requestID) => call('ai.cancel', { requestID }),
          createSession: (settings = {}) => createAISession(settings)
        },
        motion: {
          start: (options = {}) => call('motion.start', options),
          stop: () => call('motion.stop'),
          onData: callback => { const handler = event => callback(event.detail); window.addEventListener('htmlapp:motion', handler); return () => window.removeEventListener('htmlapp:motion', handler); },
          pedometer: (days = 1) => call('motion.pedometer', { days: Number(days) }),
          altitude: () => call('motion.altitude')
        },
        nearby: {
          start: (room, name) => call('nearby.start', {room, name}),
          status: () => call('nearby.status'),
          connect: id => call('nearby.connect', {id}),
          send: text => call('nearby.send', {text}),
          stop: () => call('nearby.stop'),
          onEvent: callback => { const handler = event => callback(event.detail); window.addEventListener('htmlapp:nearby', handler); return () => window.removeEventListener('htmlapp:nearby', handler); }
        },
        bluetooth: {
          scan: (seconds = 6) => call('bluetooth.scan', { seconds: Number(seconds) }),
          battery: (id) => call('bluetooth.battery', { id: String(id || '') }),
          gattRead: (id, service, characteristic) => call('bluetooth.gattRead', { id, service, characteristic }),
          gattWrite: (id, service, characteristic, dataBase64) =>
            call('bluetooth.gattWrite', { id, service, characteristic, dataBase64 }),
          gattSubscribe: (id, service, characteristic) =>
            call('bluetooth.gattSubscribe', { id, service, characteristic }),
          gattStop: () => call('bluetooth.gattStop')
        },
        screens,
        tabs: {
          configure: async (input, opts = {}) => {
            const items = Array.isArray(input) ? input : input?.items;
            if (!Array.isArray(items) || items.length < 1 || items.length > 7)
              throw new RangeError('Provide 1 to 7 native tabs.');
            const handlers = {};
            const cleaned = items.map(item => {
              if (typeof item.onSelect === 'function') handlers[item.id] = item.onSelect;
              return { id: item.id, title: item.title, symbol: item.symbol, badge: item.badge };
            });
            const selected = opts.selected || input?.selected || items[0].id;
            api.tabs._handlers = handlers;
            const result = await call('tabs.configure', { items: cleaned, selected });
            // Keep HTML preview navigation visible until UIKit confirms mount.
            return result;
          },
          _handlers: {},
          select: (id) => call('tabs.select', { id: String(id || '') }),
          update: (id, props = {}) => call('tabs.update', {
            id: String(id || ''), badge: props.badge, title: props.title, symbol: props.symbol
          }),
          setHidden: (hidden, animated = true) =>
            call('tabs.setHidden', { hidden: !!hidden, animated: !!animated }),
          pulse: () => call('tabs.pulse'),
          remove: async () => {
            const result = await call('tabs.remove');
            api.tabs._handlers = {};
            for (const fallback of document.querySelectorAll('[data-htmlapp-tab-fallback]'))
              fallback.hidden = false;
            return result;
          },
          onSelect: (handler) => {
            if (typeof handler !== 'function') throw new TypeError('onSelect requires a function');
            window.addEventListener('htmlapp:native-tab-select', e => handler(e.detail.id));
          }
        },
        push: {
          register: () => call('push.register')
        },
        symbols: {
          search: (query = '') => call('symbols.search', { query: String(query) }),
          render: (name) => call('symbols.render', { name: String(name || '') })
        },
        launch: {
          get: () => {
            const context = window.htmlappLaunch || null;
            window.htmlappLaunch = null;
            return Promise.resolve(context);
          }
        },
        device: {
          info: () => call('device.info'),
          battery: () => call('device.battery'),
          keepAwake: (enabled = true) => call('device.keepAwake', { enabled: !!enabled }),
          brightness: (level) => call('device.brightness', level == null ? {} : { level: Number(level) }),
          torch: (enabled = true) => call('device.torch', { enabled: !!enabled })
        },
        clipboard: {
          readText: () => call('clipboard.readText'),
          writeText: (text) => call('clipboard.writeText', { text: String(text ?? '') })
        },
        gamepad: {
          list: () => call('gamepad.list'),
          start: () => call('gamepad.start'),
          stop: () => call('gamepad.stop')
        },
        haptics: {
          play: (pattern = [8]) => call('haptics.play', { pattern: Array.isArray(pattern) ? pattern : [pattern] }),
          pattern: (pulses = []) => call('haptics.pattern', { pulses })
        },
        share: {
          present: (options = {}) => call('share.present', options)
        },
        system: {
          open: (url) => call('system.open', { url: String(url || '') })
        },
        externalApps: {
          maps: (options = {}) => call('externalApps.maps', options || {}),
          shortcuts: (name, input = '') => call('externalApps.shortcuts', {
            name: String(name || ''),
            input: String(input ?? '')
          })
        },
        files: {
          pick: (options = {}) => call('files.pick', options),
          read: (url, options = {}) => call('files.read', { ...options, url })
        },
        contacts: {
          pick: () => call('contacts.pick'),
          list: (options = {}) => call('contacts.list', options),
          create: (contact) => call('contacts.create', contact || {})
        },
        drawing: {
          open: () => call('drawing.open')
        },
        documents: {
          scan: () => call('documents.scan')
        },
        photos: {
          pick: (options = {}) => call('photos.pick', options),
          read: (url) => call('photos.read', { url }),
          save: (url) => call('photos.save', { url: String(url || '') })
        },
        calendar: {
          createEvent: (event) => call('calendar.createEvent', event || {}),
          events: (options = {}) => call('calendar.events', options),
          updateEvent: (event) => call('calendar.updateEvent', event || {}),
          deleteEvent: (id) => call('calendar.deleteEvent', { id: String(id || '') })
        },
        reminders: {
          create: (reminder) => call('reminders.create', reminder || {}),
          list: (options = {}) => call('reminders.list', options),
          update: (reminder) => call('reminders.update', reminder || {}),
          delete: (id) => call('reminders.delete', { id: String(id || '') })
        },
        notifications: {
          schedule: (notification) => call('notifications.schedule', notification || {}),
          installSound: (name, base64) => call('notifications.installSound', {name, base64}),
          cancel: (options = {}) => call('notifications.cancel', options),
          pendingActions: async () => (await call('notifications.pendingActions'))?.actions || []
        },
        biometrics: {
          authenticate: (options = {}) => call('biometrics.authenticate', options)
        },
        secureStorage: {
          set: (key, value) => call('secureStorage.set', { key: String(key || ''), value: String(value ?? '') }),
          get: (key) => call('secureStorage.get', { key: String(key || '') }),
          remove: (key) => call('secureStorage.remove', { key: String(key || '') })
        },
        appStorage: {
          get: async (key) => {
            const result = await call('appStorage.get', { key: String(key || '') });
            if (result?.value == null) return null;
            try { return JSON.parse(result.value); } catch (_) { return result.value; }
          },
          set: (key, value) => call('appStorage.set', {
            key: String(key || ''),
            value: JSON.stringify(value)
          }),
          remove: (key) => call('appStorage.remove', { key: String(key || '') }),
          all: async () => {
            const result = await call('appStorage.all');
            const output = {};
            for (const [key, value] of Object.entries(result?.values || {})) {
              try { output[key] = JSON.parse(value); } catch (_) { output[key] = value; }
            }
            return output;
          },
          clear: () => call('appStorage.clear')
        },
        keyboard: {
          configure: (options = {}) => call('keyboard.configure', {
            html: String(options.html || ''),
            height: Number(options.height) || 260,
            name: String(options.name || document.title || '')
          }),
          status: () => call('keyboard.status'),
          remove: () => call('keyboard.remove')
        },
        linkedApps: {
          list: async () => (await call('linkedApps.list'))?.apps || [],
          read: async (appID, key) => {
            const result = await call('linkedApps.read', { appID: String(appID || ''), key: String(key || '') });
            if (result?.value == null) return null;
            try { return JSON.parse(result.value); } catch (_) { return result.value; }
          },
          all: async (appID) => {
            const result = await call('linkedApps.all', { appID: String(appID || '') });
            const output = {};
            for (const [key, value] of Object.entries(result?.values || {})) {
              try { output[key] = JSON.parse(value); } catch (_) { output[key] = value; }
            }
            return output;
          },
          write: (appID, key, value) => call('linkedApps.write', {
            appID: String(appID || ''), key: String(key || ''), value: JSON.stringify(value)
          }),
          remove: (appID, key) => call('linkedApps.remove', { appID: String(appID || ''), key: String(key || '') }),
          db: (appID, method, args = {}) => call('linkedApps.db', {
            appID: String(appID || ''), method: String(method || ''), args: args || {}
          })
        },
        controls: {
          configure: (options = {}) => {
            if (globalThis.navigator?.userActivation?.isActive === false) {
              return Promise.reject(Object.assign(new Error('Publish controls from a user tap.'), {code: 'gesture_required'}));
            }
            return call('controls.configure', options);
          },
          read: () => call('controls.read'),
          set: values => call('controls.set', {values}),
          acknowledge: ids => call('controls.acknowledge', {ids}),
          remove: () => call('controls.remove')
        },
        liveActivities: {
          perform: (id, action) => call('liveActivities.perform', {id, action}),
          start: (definition) => call('liveActivities.start', definition || {}),
          update: (id, state = {}) => call('liveActivities.update', { ...state, id: String(id || '') }),
          end: (id, finalState = {}) => call('liveActivities.end', { ...(finalState || {}), id: String(id || '') }),
          list: () => call('liveActivities.list')
        },
        widgets: {
          configure: (definition) => call('widgets.configure', definition || {}),
          list: () => call('widgets.list'),
          remove: (id) => call('widgets.remove', id ? { id: String(id) } : {}),
          reload: () => call('widgets.reload')
        },
        background: {
          configure: (job) => call('background.configure', job || {}),
          list: () => call('background.list'),
          remove: (id) => call('background.remove', id ? { id: String(id) } : {}),
          refreshNow: (id) => call('background.refreshNow', id ? { id: String(id) } : {})
        },
        speech: {
          speak: (text, options = {}) => call('speech.speak', { ...options, text: String(text ?? '') }),
          stop: () => call('speech.stop'),
          listen: (locale) => call('speech.listen', { locale }),
          recognize: (options = {}) => call('speech.recognize', { locale: options.locale }),
          listenStop: () => call('speech.listenStop'),
          stopRecognizing: () => call('speech.stopRecognizing')
        }
      };

      api.protocolVersion = 2;
      api.capabilities.list = api.capabilities;
      api.capabilities.has = async method => {
        const snapshot = await api.capabilities();
        return Array.isArray(snapshot?.methods) && snapshot.methods.includes(method);
      };
      api.capabilities.describe = method => call('capabilities.describe', { method });
      window.addEventListener('pagehide', () => {
        for (const [id, item] of pending) {
          clearTimeout(item.timer);
          item.signal?.removeEventListener('abort', item.onAbort);
          if (item.method === 'ui.controls') item.cancelNative();
          item.reject(Object.assign(new Error('WebView navigated away.'), { code: 'cancelled' }));
          pending.delete(id);
        }
      });
      window.HTMLApp = window.HTMLApp || {};
      window.HTMLApp.capabilities = () => api.capabilities();
      Object.defineProperty(window, 'HTMLAppNative', {
        configurable: false,
        enumerable: true,
        writable: false,
        value: Object.freeze(api)
      });
    })();
    """#
}


// Curated, stable iOS 16-compatible catalog; avoid claiming the system can
// enumerate all SF Symbols, which UIKit does not publicly expose.
enum HTMLAppSymbolCatalog {
    private static let seeds = """
house house.fill gearshape gearshape.fill plus plus.circle plus.circle.fill minus minus.circle checkmark checkmark.circle checkmark.circle.fill xmark xmark.circle
star star.fill heart heart.fill bell bell.fill calendar clock stopwatch timer hourglass magnifyingglass line.3.horizontal slider.horizontal.3
square.grid.2x2 square.grid.2x2.fill list.bullet folder folder.fill doc doc.text doc.on.doc square.and.arrow.up arrow.down.doc
arrow.clockwise arrow.counterclockwise arrow.left arrow.right arrow.up arrow.down chevron.left chevron.right chevron.up chevron.down
trash trash.fill pencil pencil.circle paintbrush paintpalette scissors paperclip link lock lock.fill lock.open shield checkmark.shield
person person.fill person.crop.circle person.2 person.3 figure.walk figure.run figure.strengthtraining.traditional
bolt bolt.fill flame flame.fill leaf leaf.fill drop drop.fill sun.max sun.max.fill moon moon.fill cloud cloud.fill cloud.rain cloud.sun
wifi antenna.radiowaves.left.and.right airplane car bicycle bus tram map map.fill mappin location location.fill globe
camera camera.fill photo photo.fill video video.fill mic mic.fill speaker.wave.2 headphones play play.fill pause pause.fill stop stop.fill
backward.fill forward.fill music.note waveform chart.bar chart.bar.fill chart.line.uptrend.xyaxis chart.pie gauge speedometer
battery.100percent battery.50percent iphone ipad desktopcomputer laptopcomputer keyboard printer externaldrive
book book.fill bookmark bookmark.fill text.alignleft textformat text.cursor rectangle.stack square.stack cube.box shippingbox
fork.knife cup.and.saucer cart cart.fill bag bag.fill creditcard dollar signpost.right gift gift.fill
questionmark.circle info.circle exclamationmark.triangle hand.tap hand.raised eye eye.slash wrench screwdriver hammer
square.on.square rectangle.portrait.on.rectangle.portrait app.badge apps.iphone square.grid.3x3.fill

figure.yoga figure.pilates figure.mind.and.body figure.cooldown figure.hiking figure.climbing figure.cycling figure.outdoor.cycle figure.indoor.cycle figure.pool.swim figure.open.water.swim figure.rower figure.elliptical figure.core.training figure.cross.training figure.dance figure.golf figure.tennis figure.badminton figure.basketball figure.soccer figure.skiing.downhill figure.snowboarding figure.skating figure.boxing figure.jumprope figure.stairs figure.roll dumbbell sportscourt tennis.racket tennisball soccerball basketball baseball football volleyball hockey.puck trophy medal rosette target
brain brain.head.profile lungs cross cross.case medical.thermometer thermometer medium medicine bottle pills pill bandage heart.text.square heart.circle waveform.path.ecg stethoscope syringe ivfluid.bag testtube vitals bolt.heart bed.double facemask allergen hand.wave hand.thumbsup hand.thumbsdown accessibility figure.stand ear ear.badge.waveform hearingdevice eye.circle eyeglasses
checklist list.bullet.clipboard list.clipboard list.number list.dash calendar.badge.clock calendar.badge.plus calendar.badge.minus calendar.circle clock.badge.checkmark clock.arrow.circlepath alarm stopwatch.fill timer.square hourglass.bottomhalf.filled note note.text note.text.badge.plus square.and.pencil pencil.tip pencil.and.outline highlighter signature eraser ruler graduationcap books.vertical book.closed character.book.closed text.book.closed newspaper doc.richtext doc.plaintext doc.badge.plus doc.text.magnifyingglass doc.zipper doc.append doc.text.below.ecg clipboard note.text tag tag.circle bookmark.circle tray tray.and.arrow.down tray.and.arrow.up tray.2 archivebox folder.badge.plus folder.badge.gearshape folder.badge.person.crop person.text.rectangle person.crop.rectangle.stack
banknote dollarsign dollarsign.circle eurosign sterlingsign yensign bitcoinsign creditcard.circle wallet.pass bitcoinsign.circle chart.xyaxis.line chart.bar.xaxis chart.dots.scatter chart.bar.doc chart.pie.fill percent number equal multiply divide plusminus function sum currency.dollar.circle building.columns building.2 building store storefront receipt text.document checkmark.seal shippingbox.circle suitcase suitcase.rolling handbag briefcase basket cart.badge.plus cart.badge.minus bag.circle barcode qrcode qrcode.viewfinder scanner
sunrise sunset sun.haze sun.dust cloud.fog cloud.drizzle cloud.heavyrain cloud.snow cloud.sleet cloud.hail cloud.bolt cloud.bolt.rain cloud.moon cloud.moon.rain cloud.sun.rain wind wind.snow snowflake tornado hurricane thermometer.sun thermometer.snowflake humidity rainbow moon.stars sparkles mountain.2 tree palm.tree cactus flower water.waves water.waves.and.arrow.up water.waves.and.arrow.down fish bird ant ladybug pawprint hare tortoise lizard dog cat
frying.pan takeoutbag.and.cup.and.straw cup.and.saucer mug wineglass waterbottle birthday.cake carrot leaf.circle fork.knife.circle oven microwave refrigerator dishwasher cooktop flame.circle avocado popcorn icecream cone salad
car.side car.front.waves.up car.2 bus.doubledecker tram.circle tram.fill train.side.front.car train.side.middle.car train.side.rear.car cablecar ferry sailboat fuelpump ev.charger steeringwheel engine.combustion road.lanes point.topleft.down.to.point.bottomright.curvepath arrow.triangle.turn.up.right.diamond map.circle globe.americas globe.europe.africa globe.asia.australia airplane.circle airplane.departure airplane.arrival airplane.ticket passport backpack tent beach.umbrella binoculars compass mappin.and.ellipse mappin.circle location.circle location.north location.north.line paperplane
play.circle pause.circle stop.circle record.circle backward.end forward.end goforward.10 gobackward.10 repeat repeat.1 shuffle airplayaudio airplayvideo music.note.list music.mic waveform.circle waveform.path waveform.path.badge.plus speaker.slash speaker.wave.1 speaker.wave.3 hifispeaker radio tv play.rectangle film camera.circle camera.macro camera.aperture camera.filters photo.on.rectangle.angled photo.stack photo.artframe video.circle videoprojector headphones.circle earbuds airpods gamecontroller arcade.stick dice puzzlepiece.extension paintbrush.pointed eyedropper swatchpalette theatermasks guitar pianokeys metronome
terminal chevron.left.forwardslash.chevron.right curlybraces square.grid.3x3 cpu memorychip server.rack internaldrive externaldrive.badge.wifi opticaldisc network point.3.connected.trianglepath personalhotspot dot.radiowaves.left.and.right wifi.slash wifi.exclamationmark iphone.radiowaves.left.and.right ipad.landscape applewatch display display.2 macwindow computermouse magicmouse command option shift return delete.left escape rectangle.and.pencil.and.ellipsis switch.2 power powerplug poweroutlet.type.b battery.0percent battery.25percent battery.75percent battery.100percent.bolt lock.shield lock.rectangle shield.lefthalf.filled key key.horizontal key.radiowaves.forward
hand.tap hand.draw hand.point.up hand.pinch hand.point.up.left hand.point.up.braille hand.raised.fingers.spread arrow.up.and.down arrow.left.and.right arrow.up.left.and.arrow.down.right arrow.down.right.and.arrow.up.left arrow.triangle.2.circlepath arrows.up.and.down arrowshape.turn.up.left arrow.uturn.backward arrow.turn.down.right arrow.down.circle arrow.up.circle arrow.right.circle arrow.left.circle chevron.compact.down chevron.compact.up ellipsis ellipsis.circle line.3.horizontal.decrease circle circle.dotted square rectangle rectangle.portrait capsule oval triangle diamond hexagon pentagon octagon seal square.dashed rectangle.dashed checkmark.square xmark.square plus.square minus.square plus.forwardslash.minus square.split.2x2 rectangle.split.3x1 rectangle.grid.1x2 rectangle.grid.2x2 square.grid.4x3.fill square.3.layers.3d
person.badge.plus person.badge.minus person.crop.circle.badge.checkmark person.2.circle person.2.wave.2 bubble.left bubble.right bubble.left.and.bubble.right bubble.middle.bottom quote.bubble message envelope envelope.open envelope.badge bell.badge bell.slash megaphone phone phone.circle phone.arrow.up.right video.badge.waveform wave.3.right wave.3.left shareplay rectangle.inset.filled.and.person.filled
wrench.and.screwdriver wrench.adjustable hammer.fill screwdriver.fill lightbulb lightbulb.led light.switch smoke smoke.fill fan fanblades air.conditioner heater house.lodge house.and.flag door.left.hand.open door.left.hand.closed window.vertical.open sensor garage cabinet drawer table.furniture chair sofa lamp.desk lamp.floor outlet thermostat sprinkler shower bathtub washer dryer vacuum
""".split(whereSeparator: \.isWhitespace).map(String.init)

    // Some variants are newer or absent; search filters every candidate through
    // UIImage on the installed OS, and render validates again before use.
    static let names: [String] = Array(Set(seeds.flatMap { name in
        [name, name + ".fill", name + ".circle", name + ".circle.fill"]
    })).sorted()

    private static let topics: [String: [String]] = [
        "fitness": ["figure.", "dumbbell", "sport", "ball", "trophy"],
        "health": ["heart", "cross", "pill", "brain", "lungs", "medical", "stethoscope"],
        "weather": ["sun", "moon", "cloud", "wind", "snow", "thermometer", "humidity"],
        "food": ["fork", "cup", "mug", "frying", "takeout", "carrot", "wineglass"],
        "travel": ["airplane", "car", "bus", "train", "tram", "ferry", "map", "suitcase", "globe"],
        "finance": ["banknote", "sign", "creditcard", "wallet", "chart", "percent", "building.columns"],
        "media": ["play", "pause", "music", "waveform", "photo", "camera", "film", "speaker"],
        "study": ["book", "graduation", "pencil", "doc", "note", "brain"],
        "tools": ["wrench", "hammer", "screwdriver", "ruler", "gear", "terminal"],
        "nature": ["leaf", "tree", "mountain", "water", "bird", "fish", "paw", "flower"]
    ]

    static func search(_ query: String) -> [String] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return names }
        return names.filter { name in
            words.allSatisfy { word in
                name.contains(word) || (topics[word]?.contains(where: { name.contains($0) }) ?? false)
            }
        }
    }

}



