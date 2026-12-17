import Foundation
import AVFoundation
import Speech

/// Shared record-then-transcribe recognizer used by the "Alternative"
/// dictation engine.
///
/// iOS 16+: WhisperKit, from the embedded HTMLAppWhisper framework. The
/// framework is not linked (WhisperKit requires iOS 16 and the app deploys to
/// iOS 15), so it is loaded at runtime here.
/// iOS 15, or if the framework can't load: Apple's speech recognizer,
/// on device when supported.
@MainActor
final class HTMLAppOfflineSpeech {
    static let shared = HTMLAppOfflineSpeech()
    private init() {}

    /// True when Whisper transcription is available on this device.
    static var whisperAvailable: Bool { HTMLAppWhisperBridge.shared.isAvailable }

    func preloadIfSelected() {
        guard UserDefaults.standard.string(forKey: "htmlapp.dictationEngine") == "whisper",
              HTMLAppWhisperBridge.shared.isAvailable else { return }
        Task {
            await HTMLAppGPUCache.maintenance.value
            HTMLAppWhisperBridge.shared.preload()
        }
    }

    func transcribe(fileURL: URL, resetModel: Bool = false) async throws -> String {
        let words: String
        if HTMLAppWhisperBridge.shared.isAvailable {
            words = try await HTMLAppWhisperBridge.shared.transcribe(path: fileURL.path, reset: resetModel)
        } else {
            words = try await Self.appleFileTranscription(fileURL)
        }
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "HTMLAppWhisper", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "No transcription was returned."])
        }
        return trimmed
    }

    /// Transcribes a finished recording with SFSpeechRecognizer, preferring
    /// on-device recognition so it keeps working without a connection.
    private static func appleFileTranscription(_ url: URL) async throws -> String {
        let status = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else {
            throw NSError(domain: "HTMLAppWhisper", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Speech Recognition permission is off. Turn it on in Settings › HTMLApp."
            ])
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            throw NSError(domain: "HTMLAppWhisper", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Speech recognition isn't available right now."
            ])
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        if #available(iOS 16.0, *) { request.addsPunctuation = true }

        final class Box: @unchecked Sendable {
            var task: SFSpeechRecognitionTask?
            var finished = false
        }
        let box = Box()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                box.task = recognizer.recognitionTask(with: request) { result, error in
                    guard !box.finished else { return }
                    if let result, result.isFinal {
                        box.finished = true
                        continuation.resume(returning: result.bestTranscription.formattedString)
                    } else if let error {
                        box.finished = true
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            box.task?.cancel()
        }
    }
}

/// Loads HTMLAppWhisper.framework on iOS 16+ and calls its Objective-C entry
/// points. On iOS 15 nothing is loaded, so WhisperKit's iOS 16 symbols are
/// never touched.
@MainActor
final class HTMLAppWhisperBridge {
    static let shared = HTMLAppWhisperBridge()
    private typealias Completion = @convention(block) (NSString?, NSString?) -> Void
    private typealias TranscribeIMP = @convention(c) (AnyObject, Selector, NSString, Bool, Completion) -> Void
    private typealias PreloadIMP = @convention(c) (AnyObject, Selector) -> Void
    private let transcribeSelector = NSSelectorFromString("transcribe:reset:completion:")
    private let preloadSelector = NSSelectorFromString("preload")
    private var engine: NSObject?
    private var attempted = false

    private init() {}

    var isAvailable: Bool { loadedEngine() != nil }

    private func loadedEngine() -> NSObject? {
        if let engine { return engine }
        guard #available(iOS 16.0, *), !attempted else { return nil }
        attempted = true
        guard let frameworks = Bundle.main.privateFrameworksURL,
              let bundle = Bundle(url: frameworks.appendingPathComponent("HTMLAppWhisper.framework")) else {
            NSLog("HTMLApp Whisper: framework is not embedded.")
            return nil
        }
        do { try bundle.loadAndReturnError() } catch {
            NSLog("HTMLApp Whisper: framework failed to load: %@", error.localizedDescription)
            return nil
        }
        guard let type = NSClassFromString("HTMLAppWhisperEngine") as? NSObject.Type else {
            NSLog("HTMLApp Whisper: engine class not found.")
            return nil
        }
        let instance = type.init()
        guard instance.responds(to: transcribeSelector), instance.responds(to: preloadSelector) else { return nil }
        engine = instance
        return instance
    }

    func preload() {
        guard let engine = loadedEngine(), let method = engine.method(for: preloadSelector) else { return }
        unsafeBitCast(method, to: PreloadIMP.self)(engine, preloadSelector)
    }

    func transcribe(path: String, reset: Bool) async throws -> String {
        guard let engine = loadedEngine(), let method = engine.method(for: transcribeSelector) else {
            throw NSError(domain: "HTMLAppWhisper", code: 5, userInfo: [NSLocalizedDescriptionKey: "Whisper isn't available on this device."])
        }
        let call = unsafeBitCast(method, to: TranscribeIMP.self)
        let selector = transcribeSelector
        return try await withCheckedThrowingContinuation { continuation in
            let completion: Completion = { text, error in
                if let text { continuation.resume(returning: text as String) }
                else {
                    continuation.resume(throwing: NSError(domain: "HTMLAppWhisper", code: 6, userInfo: [
                        NSLocalizedDescriptionKey: (error as String?) ?? "Whisper transcription failed."]))
                }
            }
            call(engine, selector, path as NSString, reset, completion)
        }
    }
}
