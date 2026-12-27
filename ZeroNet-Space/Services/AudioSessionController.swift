import AVFoundation
internal import Combine
import Foundation

@MainActor
final class AudioSessionController: NSObject, ObservableObject, AVAudioRecorderDelegate {
    static let shared = AudioSessionController()

    @Published private(set) var hasRecording = false
    @Published private(set) var isRecording = false
    @Published private(set) var canResume = false
    @Published private(set) var isPreparingRecording = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var levels = Array(repeating: Float(0), count: 40)
    @Published private(set) var playingID: UUID?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var playbackTime: Double = 0
    @Published private(set) var playbackDuration: Double = 0
    @Published var errorMessage: String?

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private(set) var recordingURL: URL?
    private var playbackURL: URL?
    private var operation: Task<Void, Never>?
    private var generation = UUID()
    private let directory: URL
    private let session: MediaAudioSession
    private let owner = UUID()

    init(directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("AudioMemos", isDirectory: true),
         session: MediaAudioSession? = nil) {
        self.directory = directory
        self.session = session ?? .shared
        super.init()
        // The application has one audio controller. Remove plaintext left by a terminated run.
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        } catch {
            errorMessage = String(localized: "audio.error.cleanup")
        }
    }

    func startRecording() {
        guard !hasRecording, !isPreparingRecording else { return }
        stopPlayback()
        isPreparingRecording = true
        let token = generation
        operation = Task {
            let granted = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled, token == generation else { return }
            guard granted else {
                isPreparingRecording = false
                errorMessage = String(localized: "audio.error.permission")
                return
            }
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
                let url = directory.appendingPathComponent(UUID().uuidString + ".m4a")
                recordingURL = url
                try await session.beginAudio(owner, recording: true)
                guard !Task.isCancelled, token == generation else { return }
                isPreparingRecording = false
                let recorder = try AVAudioRecorder(url: url, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44_100,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
                ])
                self.recorder = recorder
                recorder.delegate = self
                recorder.isMeteringEnabled = true
                guard recorder.prepareToRecord() else { throw ImportError.saveFailed }
                try FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: url.path)
                guard recorder.record() else { throw ImportError.saveFailed }
                elapsed = 0
                levels = Array(repeating: 0, count: 40)
                hasRecording = true
                isRecording = true
                canResume = true
            } catch {
                guard !Task.isCancelled, token == generation else { return }
                discardRecording()
                errorMessage = String(localized: "audio.error.recording")
            }
        }
    }

    func toggleRecording() {
        guard let recorder, !isPreparingRecording else { return }
        if isRecording {
            recorder.pause()
            isRecording = false
        } else {
            isPreparingRecording = true
            operation = Task {
                do {
                    try await session.beginAudio(owner, recording: true)
                    guard !Task.isCancelled, self.recorder === recorder else { return }
                    guard recorder.record() else { throw ImportError.saveFailed }
                    isRecording = true
                } catch {
                    guard !Task.isCancelled, self.recorder === recorder else { return }
                    errorMessage = String(localized: "audio.error.recording")
                }
                isPreparingRecording = false
            }
        }
    }

    func pauseForInterruption() {
        if isLoading { stopPlayback() }
        // A system permission dialog can itself make the scene inactive.
        // Only cancel after permission was granted and preparation started.
        if isPreparingRecording && recordingURL != nil {
            if hasRecording {
                operation?.cancel()
                isPreparingRecording = false
            } else {
                discardRecording()
            }
        }
        if isRecording {
            recorder?.pause()
            isRecording = false
        }
        player?.pause()
        isPlaying = false
    }

    func finishRecording() -> URL? {
        guard hasRecording else { return nil }
        operation?.cancel()
        operation = nil
        isPreparingRecording = false
        if let recorder {
            elapsed = recorder.currentTime
            self.recorder = nil
            recorder.stop()
        }
        isRecording = false
        canResume = false
        session.endAudio(owner)
        return recordingURL
    }

    func discardRecording() {
        guard hasRecording || recorder != nil || recordingURL != nil || isPreparingRecording else { return }
        generation = UUID()
        operation?.cancel()
        operation = nil
        isPreparingRecording = false
        recorder?.stop()
        recorder = nil
        if let url = recordingURL { removeTemporaryFile(url) }
        recordingURL = nil
        hasRecording = false
        isRecording = false
        canResume = false
        elapsed = 0
        levels = Array(repeating: 0, count: 40)
        session.endAudio(owner)
    }

    func togglePlayback(item: MediaItem, password: String) {
        guard !hasRecording, !isPreparingRecording else { return }
        guard playingID != item.id || !isLoading else { return }
        if playingID == item.id, let player {
            if player.isPlaying {
                player.pause()
                isPlaying = false
            } else {
                isLoading = true
                operation = Task {
                    do {
                        try await session.beginAudio(owner, recording: false)
                        guard !Task.isCancelled, self.player === player else { return }
                        if player.currentTime >= player.duration { player.currentTime = 0 }
                        guard player.play() else { throw ImportError.loadFailed }
                        isPlaying = true
                    } catch {
                        guard !Task.isCancelled, self.player === player else { return }
                        stopPlayback()
                        errorMessage = String(localized: "audio.error.playback")
                        return
                    }
                    isLoading = false
                }
            }
            return
        }
        stopPlayback()
        playingID = item.id
        isLoading = true
        let token = generation
        let path = item.encryptedPath
        let fileExtension = item.fileExtension
        operation = Task {
            do {
                let url = try await FileStorageService.shared.createDecryptedTempFileAsync(
                    path: path, password: password, preferredExtension: fileExtension)
                guard !Task.isCancelled, token == generation else {
                    removeTemporaryFile(url)
                    return
                }
                playbackURL = url
                try await session.beginAudio(owner, recording: false)
                guard !Task.isCancelled, token == generation else { return }
                let player = try await session.preparedPlayer(at: url, for: owner)
                guard !Task.isCancelled, token == generation else { return }
                self.player = player
                guard player.play() else { throw ImportError.loadFailed }
                playbackDuration = player.duration
                isPlaying = true
                isLoading = false
            } catch {
                guard token == generation, !Task.isCancelled else { return }
                stopPlayback()
                errorMessage = String(localized: "audio.error.playback")
            }
        }
    }

    func seek(to time: Double) {
        guard time.isFinite else { return }
        let time = min(max(time, 0), playbackDuration)
        player?.currentTime = time
        playbackTime = time
    }

    func tick() {
        if let recorder, isRecording {
            elapsed = recorder.currentTime
            recorder.updateMeters()
            levels.removeFirst()
            levels.append(pow(10, recorder.averagePower(forChannel: 0) / 40))
        }
        if let player {
            playbackTime = player.currentTime
            isPlaying = player.isPlaying
        }
    }

    func stopPlayback() {
        // Folder changes and selection can both request a stop. A second, idle
        // stop must not redraw every row or deactivate another player's session.
        guard playingID != nil || player != nil || playbackURL != nil else { return }
        generation = UUID()
        operation?.cancel()
        operation = nil
        player?.stop()
        player = nil
        if let url = playbackURL { removeTemporaryFile(url) }
        playbackURL = nil
        playingID = nil
        isPlaying = false
        isLoading = false
        playbackTime = 0
        playbackDuration = 0
        session.endAudio(owner)
    }

    func cleanup() {
        stopPlayback()
        discardRecording()
    }

    private func removeTemporaryFile(_ url: URL) {
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            errorMessage = String(localized: "audio.error.cleanup")
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder else { return }
            self.isRecording = false
            self.errorMessage = String(localized: "audio.error.recording")
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder else { return }
            self.isRecording = false
            if !flag { self.errorMessage = String(localized: "audio.error.recording") }
        }
    }
}
