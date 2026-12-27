import AVFoundation
import Combine
import SwiftData
import UniformTypeIdentifiers
import XCTest

@testable import ZeroNet_Space

private nonisolated final class SessionHistory: @unchecked Sendable {
    private let lock = NSLock()
    private var values = [MediaAudioSession.Mode]()

    func append(_ mode: MediaAudioSession.Mode) {
        lock.lock()
        defer { lock.unlock() }
        values.append(mode)
    }

    var modes: [MediaAudioSession.Mode] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

@MainActor
final class AudioServiceTests: XCTestCase {
    func testAudioDetectionDoesNotReclassifyVideoOrDocuments() {
        for ext in ["m4a", ".MP3", "wav", "aiff", "aac", "caf", "flac"] {
            XCTAssertEqual(MediaType.from(fileExtension: ext), .audio)
            XCTAssertTrue(MediaType.audio.matches(fileExtension: ext))
            XCTAssertFalse(MediaType.document.matches(fileExtension: ext))
        }
        XCTAssertEqual(MediaType.from(utType: .audio), .audio)
        XCTAssertEqual(MediaType.from(mimeType: "audio/mpeg"), .audio)
        XCTAssertEqual(MediaType.from(fileExtension: "mp4"), .video)
        XCTAssertEqual(MediaType.from(fileExtension: "pdf"), .document)
        XCTAssertEqual(MediaType.from(fileExtension: "jpg"), .photo)
        XCTAssertEqual(MediaType(rawValue: "document"), .document)
    }

    func testLegacyAudioIsVisibleWithoutChangingStoredRawValue() throws {
        let container = try ModelContainer(for: MediaItem.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = MediaItem(fileName: "Old memo", fileExtension: ".M4A",
                             fileSize: 100, type: .document, encryptedPath: "legacy")
        container.mainContext.insert(item)
        try container.mainContext.save()
        let restored = try XCTUnwrap(container.mainContext.fetch(FetchDescriptor<MediaItem>()).first)
        XCTAssertEqual(restored.type, .audio)
        XCTAssertEqual(restored.typeRawValue, "document")
    }

    func testPlayableAudioEncryptsAndRoundTrips() async throws {
        let url = try makeAudioFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let original = try Data(contentsOf: url)
        let item = try await AudioImportService.importFile(url: url, password: "audio-test-password")
        defer { try? FileStorageService.shared.deleteFile(path: item.encryptedPath) }
        XCTAssertEqual(item.type, .audio)
        XCTAssertEqual(item.fileExtension, ".wav")
        XCTAssertEqual(item.duration ?? 0, 0.25, accuracy: 0.01)
        XCTAssertEqual(item.fileSize, Int64(original.count))
        XCTAssertNotEqual(try FileStorageService.shared.loadEncrypted(path: item.encryptedPath), original)
        let decrypted = try await FileStorageService.shared.createDecryptedTempFileAsync(
            path: item.encryptedPath, password: "audio-test-password", preferredExtension: item.fileExtension)
        defer { try? FileManager.default.removeItem(at: decrypted) }
        XCTAssertEqual(try Data(contentsOf: decrypted), original)
        let player = try AVAudioPlayer(contentsOf: decrypted)
        XCTAssertEqual(player.duration, 0.25, accuracy: 0.01)
    }

    func testInvalidAudioDoesNotWriteEncryptedFile() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        try Data("not audio".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let before = Set(FileStorageService.shared.getAllEncryptedFiles())
        do {
            _ = try await AudioImportService.importFile(url: url, password: "audio-test-password")
            XCTFail("Corrupt audio must be rejected")
        } catch {}
        XCTAssertEqual(Set(FileStorageService.shared.getAllEncryptedFiles()), before)
    }

    func testCancelledImportDoesNotWriteEncryptedFile() async throws {
        let url = try makeAudioFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let before = Set(FileStorageService.shared.getAllEncryptedFiles())
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await AudioImportService.importFile(url: url, password: "audio-test-password")
        }
        do {
            _ = try await task.value
            XCTFail("Cancellation must propagate")
        } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(Set(FileStorageService.shared.getAllEncryptedFiles()), before)
    }

    func testOverlappingVideoAndAudioViewsReleaseOnlyTheirOwnSessionInOrder() async throws {
        let history = SessionHistory()
        let session = MediaAudioSession { mode in
            XCTAssertFalse(Thread.isMainThread)
            history.append(mode)
        }
        let inline = UUID(), fullScreen = UUID(), audio = UUID()
        session.endVideo(inline)
        session.beginVideo(inline)
        session.beginVideo(inline)
        session.beginVideo(fullScreen)
        session.endVideo(inline)
        session.endVideo(inline)
        try await session.beginAudio(audio, recording: false)
        session.endAudio(UUID())
        session.endAudio(audio)
        session.endVideo(fullScreen)
        session.endVideo(fullScreen)
        // Wait for the preceding commands without actually requesting the microphone.
        try await session.beginAudio(audio, recording: true)
        XCTAssertEqual(history.modes, [.video, .playback, .video, .inactive, .recording])
        session.endAudio(audio)
    }

    func testPreparedPlayerStaysSilentUntilTheActiveFolderStartsIt() async throws {
        let session = MediaAudioSession()
        let owner = UUID()
        let url = try makeAudioFile()
        defer { try? FileManager.default.removeItem(at: url) }
        try await session.beginAudio(owner, recording: false)
        defer { session.endAudio(owner) }
        let player = try await session.preparedPlayer(at: url, for: owner)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.duration, 0.25, accuracy: 0.01)
        player.stop()
        do {
            _ = try await session.preparedPlayer(at: url, for: UUID())
            XCTFail("A different player must not acquire this audio session")
        } catch is CancellationError { }
    }

    func testLeavingFolderDuringSessionActivationCannotRestartPlayback() async throws {
        let started = expectation(description: "Activating the playback session")
        let stopped = expectation(description: "Released the pending session")
        let gate = DispatchSemaphore(value: 0)
        let session = MediaAudioSession { mode in
            if mode == .playback {
                started.fulfill()
                XCTAssertFalse(Thread.isMainThread)
                XCTAssertEqual(gate.wait(timeout: .now() + 10), .success)
            }
            if mode == .inactive { stopped.fulfill() }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let controller = AudioSessionController(directory: directory, session: session)
        let url = try makeAudioFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let key = UUID().uuidString
        let item = try await AudioImportService.importFile(url: url, password: key)
        defer { try? FileStorageService.shared.deleteFile(path: item.encryptedPath) }

        controller.togglePlayback(item: item, password: key)
        await fulfillment(of: [started], timeout: 10)
        XCTAssertTrue(controller.isLoading)
        controller.stopPlayback()
        gate.signal()
        await fulfillment(of: [stopped], timeout: 10)
        XCTAssertNil(controller.playingID)
        XCTAssertFalse(controller.isLoading)
        XCTAssertFalse(controller.isPlaying)
        XCTAssertNil(controller.errorMessage)
    }

    func testIdleFolderChangesDoNotRefreshAudioRowsOrStartCleanup() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let controller = AudioSessionController(directory: directory)
        var changes = 0
        let observer = controller.objectWillChange.sink { changes += 1 }
        defer { observer.cancel() }
        controller.stopPlayback()
        controller.stopPlayback()
        controller.cleanup()
        XCTAssertEqual(changes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testControllerRemovesAbandonedRecordingsOnLaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("abandoned.m4a")
        try Data("private recording".utf8).write(to: url)
        let controller = AudioSessionController(directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        controller.pauseForInterruption()
        controller.cleanup()
        XCTAssertFalse(controller.isRecording)
        XCTAssertFalse(controller.hasRecording)
        XCTAssertNil(controller.recordingURL)
        XCTAssertNil(controller.playingID)
    }

    func testAudioOriginalIsFreeAndByteIdenticalWithEitherEntitlement() async throws {
        let previousVIP = AppSettings.shared.isVIP
        defer { AppSettings.shared.isVIP = previousVIP }

        let url = try makeAudioFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let originalData = try Data(contentsOf: url)
        let item = try await AudioImportService.importFile(url: url, password: "vip-test-password")
        defer { try? FileStorageService.shared.deleteFile(path: item.encryptedPath) }

        for vip in [false, true] {
            AppSettings.shared.isVIP = vip
            let result = await withCheckedContinuation { continuation in
                ExportService.shared.exportItems([item], password: "vip-test-password") {
                    continuation.resume(returning: $0)
                }
            }
            let urls = try result.get()
            defer { ExportService.shared.cleanupExportedFiles(urls) }
            XCTAssertEqual(urls.count, 1)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(urls.first)), originalData)
        }
    }

    private func makeAudioFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 11_025))
        buffer.frameLength = 11_025
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for index in 0..<Int(buffer.frameLength) {
            samples[index] = Float(sin(Double(index) * 2 * .pi * 440 / 44_100)) * 0.2
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }
}
