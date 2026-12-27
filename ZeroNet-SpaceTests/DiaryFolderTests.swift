import SwiftData
import XCTest
@testable import ZeroNet_Space

@MainActor
final class DiaryFolderTests: XCTestCase {
    func testRecoveredNewDiaryRespectsFolderAndExistingEditsPreserveMoves() throws {
        let previousMode = GuestModeManager.shared.currentMode
        let previousVIP = AppSettings.shared.isVIP
        defer {
            GuestModeManager.shared.setAuthenticationMode(previousMode)
            AppSettings.shared.isVIP = previousVIP
        }
        GuestModeManager.shared.setAuthenticationMode(.owner)
        AppSettings.shared.isVIP = true

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiaryStorage(directory: root)
        let password = "Folder diary fixture"
        let container = try ModelContainer(for: SecretNote.self, VaultFolder.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let first = VaultFolder(name: "Original", parentID: nil, module: .note)
        let second = VaultFolder(name: "Moved", parentID: nil, module: .note)
        context.insert(first)
        context.insert(second)
        try context.save()
        var draft = DiaryDocument.legacy(id: UUID(), title: "Fictional diary", content: "", date: Date())
        draft.initialFolderID = first.id
        let cipher = try storage.encrypt(draft, password: password)

        XCTAssertThrowsError(try storage.commit(draft, encrypted: cipher, container: container,
            save: { _ in throw CocoaError(.fileWriteOutOfSpace) }))
        let recovery = try XCTUnwrap(storage.recoveries(password: password).first)
        XCTAssertEqual(recovery.initialFolderID, first.id)
        try storage.commit(recovery, encrypted: cipher, container: container)

        let note = try XCTUnwrap(context.fetch(FetchDescriptor<SecretNote>()).first)
        XCTAssertEqual(note.folderID, first.id)
        try VaultFolderStore(context: context).move(media: [], notes: [note], module: .note, to: second.id)
        let beforeEdit = draft.updatedAt
        draft.title = "Edited after the move"
        draft.updatedAt = beforeEdit.addingTimeInterval(1)
        try storage.commit(draft, encrypted: storage.encrypt(draft, password: password),
                           container: container, expectedModifiedAt: beforeEdit)
        let refreshed = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<SecretNote>()).first)
        XCTAssertEqual(refreshed.folderID, second.id)
    }

    func testDeletedWrongModuleAndExpiredDestinationsFallBackToRoot() throws {
        let previousMode = GuestModeManager.shared.currentMode
        let previousVIP = AppSettings.shared.isVIP
        defer {
            GuestModeManager.shared.setAuthenticationMode(previousMode)
            AppSettings.shared.isVIP = previousVIP
        }
        GuestModeManager.shared.setAuthenticationMode(.owner)
        AppSettings.shared.isVIP = true
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = DiaryStorage(directory: root)
        let container = try ModelContainer(for: SecretNote.self, VaultFolder.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let photoFolder = VaultFolder(name: "Photos", parentID: nil, module: .photo)
        let noteFolder = VaultFolder(name: "Notes", parentID: nil, module: .note)
        container.mainContext.insert(photoFolder)
        container.mainContext.insert(noteFolder)
        try container.mainContext.save()
        for id in [UUID(), photoFolder.id, noteFolder.id] {
            if id == noteFolder.id { AppSettings.shared.isVIP = false }
            var draft = DiaryDocument.legacy(id: UUID(), title: "Draft", content: "", date: Date())
            draft.initialFolderID = id
            try storage.commit(draft, encrypted: storage.encrypt(draft, password: "Fixture"), container: container)
        }
        let saved = try ModelContext(container).fetch(FetchDescriptor<SecretNote>())
        XCTAssertEqual(saved.count, 3)
        XCTAssertTrue(saved.allSatisfy { $0.folderID == nil })
    }
}
