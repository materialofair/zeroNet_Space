import AVFoundation

/// All players share the system session. Capture ownership on the main actor,
/// but serialize the potentially blocking hardware work away from the UI.
@MainActor
final class MediaAudioSession {
    static let shared = MediaAudioSession()
    nonisolated enum Mode: Sendable { case playback, video, recording, inactive }

    private let queue = DispatchQueue(label: "com.zeronetspace.media-session", qos: .userInitiated)
    private let apply: @Sendable (Mode) throws -> Void
    private var videos: Set<UUID> = []
    private var audio: UUID?

    init(apply: @escaping @Sendable (Mode) throws -> Void = { try AVAudioSession.configureMedia($0) }) {
        self.apply = apply
    }

    // Inline previews and full-screen players can overlap or disappear twice.
    func beginVideo(_ id: UUID) {
        guard videos.insert(id).inserted, videos.count == 1, audio == nil else { return }
        enqueue(.video)
    }

    func endVideo(_ id: UUID) {
        guard videos.remove(id) != nil, videos.isEmpty, audio == nil else { return }
        enqueue(.inactive)
    }

    func beginAudio(_ id: UUID, recording: Bool) async throws {
        try Task.checkCancellation()
        audio = id
        try await withCheckedThrowingContinuation { completion in
            enqueue(recording ? .recording : .playback, completion: completion)
        }
    }

    /// Without explicit preparation, play() acquires the audio hardware on the
    /// caller's thread. Hand off a silent player and recheck the folder before play.
    func preparedPlayer(at url: URL, for id: UUID) async throws -> AVAudioPlayer {
        try Task.checkCancellation()
        guard audio == id else { throw CancellationError() }
        return try await withCheckedThrowingContinuation { completion in
            queue.async {
                do {
                    let player = try AVAudioPlayer(contentsOf: url)
                    guard player.prepareToPlay() else { throw ImportError.loadFailed }
                    completion.resume(returning: player)
                } catch {
                    completion.resume(throwing: error)
                }
            }
        }
    }

    func endAudio(_ id: UUID) {
        guard audio == id else { return }
        audio = nil
        enqueue(videos.isEmpty ? .inactive : .video)
    }

    private func enqueue(_ mode: Mode, completion: CheckedContinuation<Void, Error>? = nil) {
        queue.async { [apply] in
            do {
                try apply(mode)
                completion?.resume()
            } catch {
                if let completion {
                    completion.resume(throwing: error)
                } else if mode == .video {
                    NSLog("Unable to activate audio session (%d)", (error as NSError).code)
                }
                // Deactivation is best effort. The player has already stopped.
            }
        }
    }
}

extension AVAudioSession {
    fileprivate nonisolated static func configureMedia(_ mode: MediaAudioSession.Mode) throws {
        let session = AVAudioSession.sharedInstance()
        switch mode {
        case .playback: try session.setCategory(.playback, mode: .default)
        case .video: try session.setCategory(.playback, mode: .moviePlayback)
        case .recording: try session.setCategory(.record, mode: .default, options: [.allowBluetoothHFP])
        case .inactive:
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            return
        }
        try session.setActive(true)
    }
}
