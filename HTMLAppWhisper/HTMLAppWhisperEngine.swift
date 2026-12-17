import Foundation
import WhisperKit

/// WhisperKit lives in this separate iOS 16+ framework so HTMLApp itself can
/// still deploy to iOS 15. The app embeds the framework without linking it and
/// loads it at runtime only on iOS 16 or later (see HTMLAppOfflineSpeech).
/// Keep the Objective-C names below in sync with HTMLAppWhisperBridge.
@objc(HTMLAppWhisperEngine)
public final class HTMLAppWhisperEngine: NSObject {
    private var whisper: WhisperKit?
    private var loadingTask: Task<WhisperKit, Error>?

    @objc public override init() { super.init() }

    @objc(preload)
    public func preload() {
        Task { @MainActor in _ = try? await self.preparedModel() }
    }

    @MainActor
    private func preparedModel() async throws -> WhisperKit {
        if let whisper { return whisper }
        if loadingTask == nil {
            loadingTask = Task { try await WhisperKit() }
        }
        guard let task = loadingTask else { throw NSError(domain: "HTMLAppWhisper", code: 2) }
        do {
            let model = try await task.value
            whisper = model
            loadingTask = nil
            return model
        } catch {
            loadingTask = nil
            throw error
        }
    }

    /// Completion receives (transcript, nil) or (nil, error message).
    @objc(transcribe:reset:completion:)
    public func transcribe(_ path: String, reset: Bool, completion: @escaping (NSString?, NSString?) -> Void) {
        Task { @MainActor in
            if reset {
                // A failed decoder/model initialization must not poison the
                // next attempt on the same recording.
                self.loadingTask?.cancel()
                self.loadingTask = nil
                self.whisper = nil
            }
            do {
                let model = try await self.preparedModel()
                let result = try await model.transcribe(audioPath: path)
                let words = result.map(\.text).joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                completion(words as NSString, nil)
            } catch {
                completion(nil, error.localizedDescription as NSString)
            }
        }
    }
}
