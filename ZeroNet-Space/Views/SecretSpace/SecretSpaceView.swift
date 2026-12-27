import SwiftData
import SwiftUI

struct SecretSpaceView: View {
    @Environment(\.vaultUsesSidebar) private var usesSidebar
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var guest: GuestModeManager
    @EnvironmentObject private var authentication: AuthenticationViewModel
    @Query(sort: \SecretNote.modifiedAt, order: .reverse) private var notes: [SecretNote]
    @Query private var folders: [VaultFolder]
    @ObservedObject private var settings = AppSettings.shared
    @State private var pendingOperation: GuestDeletion?
    private var library = MediaFolderScope()
    @State private var movingNote: SecretNote?
    @State private var noteToDelete: SecretNote?
    @State private var destination: DiaryDestination?
    @State private var recoveries: [DiaryDocument] = []
    @State private var error: String?
    @State private var loadTask: Task<Void, Never>?
    @State private var loading = false

    private struct DiaryDestination: Identifiable, Hashable {
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
        let document: DiaryDocument
        var editing = false
        var legacy = false
        var legacyDraft = false
        var expectedModifiedAt: Date?
        var sourceRecoveryID: UUID?
        var id: UUID { document.recoveryID }
    }

    private var visibleNotes: [SecretNote] {
        settings.isVIP ? notes.filter { library.section.includes($0.folderID) } : notes
    }

    private var visibleRecoveries: [DiaryDocument] {
        guard settings.isVIP else { return recoveries }
        let saved = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let liveFolders = Set(folders.filter { $0.moduleRawValue == FolderModule.note.rawValue }.map(\.id))
        return recoveries.filter { draft in
            let destination: UUID?
            if let note = saved[draft.id] { destination = note.folderID }
            else { destination = draft.initialFolderID.flatMap { liveFolders.contains($0) ? $0 : nil } }
            return library.section.includes(destination)
        }
    }

    private var canAccess: Bool {
        guest.hasLibraryAccess && authentication.isAuthenticated && GuestWorkspace.permits(context.container)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if !canAccess || (visibleNotes.isEmpty && visibleRecoveries.isEmpty) {
                    let action = canAccess ? library.emptyAction(hasOtherItems: !notes.isEmpty) : nil
                    VaultEmptyState(icon: action != nil ? "folder" : "book.closed",
                                    title: action?.title ?? String(localized: "secretSpace.empty.title"),
                                    hint: canAccess ? String(localized: "diary.emptyHint") : nil) {
                        if canAccess {
                            action
                            Button(action: create) {
                                Label(String(localized: "note.new"), systemImage: "square.and.pencil")
                                    .frame(maxWidth: .infinity, minHeight: 24)
                            }
                            .accessibilityIdentifier("diary.emptyNew")
                        }
                    }
                } else {
                    List {
                        if !library.selecting && !visibleRecoveries.isEmpty {
                            Section(String(localized: "diary.recovered")) {
                                ForEach(visibleRecoveries, id: \.recoveryID) { document in
                                    Button { destination = .init(document: document, editing: true,
                                        expectedModifiedAt: document.baseModifiedAt, sourceRecoveryID: document.recoveryID) } label: {
                                        VStack(alignment: .leading) {
                                            Text(document.title.isEmpty ? String(localized: "secretNote.defaultTitle") : document.title)
                                            Text(String(localized: "diary.recoveryHint")).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                        ForEach(visibleNotes.sorted { left, right in
                            if left.isFavorite != right.isFavorite { return left.isFavorite }
                            return left.modifiedAt > right.modifiedAt
                        }) { note in
                            if library.selecting {
                                library.selectable(note.id) { DiaryNoteRow(note: note) }
                            } else {
                                Button { open(note) } label: {
                                    DiaryNoteRow(note: note)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        if library.isEnabled {
                                            Button { movingNote = note } label: {
                                                Label(String(localized: "gallery.moveToFolder"), systemImage: "folder")
                                            }
                                        }
                                        library.assignAction(for: [note.id])
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button { noteToDelete = note } label: {
                                            Label(String(localized: "common.delete"), systemImage: "trash")
                                        }
                                        .tint(.red)
                                        .accessibilityIdentifier("diary.deleteRequest")
                                    }
                                    .swipeActions(edge: .leading, allowsFullSwipe: !settings.isVIP) {
                                        if settings.isVIP {
                                            Button { movingNote = note } label: {
                                                Label(String(localized: "gallery.moveToFolder"), systemImage: "folder")
                                            }.tint(.vaultAccent)
                                        }
                                        Button { pin(note) } label: {
                                            Label(String(localized: note.isFavorite ? "secretSpace.unpin" : "secretSpace.pin"), systemImage: "pin")
                                        }.tint(.orange)
                                    }
                            }
                        }
                    }.listStyle(.insetGrouped)
                }
            }
            .mediaFolderNavigation(.note, scope: library, notes: notes, visibleNotes: visibleNotes,
                                   disabled: loading)
            .sheet(item: $movingNote) { note in
                VaultMoveSheet(module: .note, media: [], notes: [note]) { library.receipt = $0 }
            }
            .overlay { if loading { ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            .toolbar(usesSidebar ? .hidden : .visible, for: .tabBar)
            .navigationTitle(String(localized: "secretSpace.title"))
            .toolbar {
                if canAccess && !library.selecting {
                    ToolbarItem(placement: .topBarLeading) { VaultSearchButton() }
                }
                if canAccess && !library.selecting {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { create() } label: { Image(systemName: "plus") }
                            .accessibilityLabel(String(localized: "note.new"))
                            .accessibilityIdentifier("diary.new")
                    }
                }
            }
            .navigationDestination(item: $destination) { item in
                NoteEditorView(document: item.document, editing: item.editing, legacy: item.legacy, legacyDraft: item.legacyDraft, expectedModifiedAt: item.expectedModifiedAt,
                               sourceRecoveryID: item.sourceRecoveryID)
            }
            .guestDeletionConfirmation($pendingOperation)
            .alert(String(localized: "diary.deleteTitle"), isPresented: Binding(
                get: { noteToDelete != nil },
                set: { if !$0 { noteToDelete = nil } }
            ), presenting: noteToDelete) { note in
                Button(String(localized: "common.delete"), role: .destructive) {
                    pendingOperation = GuestDeletion(ids: [note.id])
                }
                Button(String(localized: "common.cancel"), role: .cancel) {}
            } message: { _ in
                Text(GuestDeletion.message(String(localized: "diary.deleteMessage")))
            }
            .alert(String(localized: "common.error"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button(String(localized: "common.ok")) { error = nil }
            } message: { Text(error ?? "") }
        }
        .tint(.vaultAccent)
        .task(id: notes.map { "\($0.id)-\($0.modifiedAt.timeIntervalSince1970)" }.joined()) { await loadRecoveries() }
        .onChange(of: library.section) { _, _ in
            loadTask?.cancel()
            loading = false
            movingNote = nil
            noteToDelete = nil
        }
        .onChange(of: settings.isVIP) { _, enabled in
            noteToDelete = nil
            if !enabled { library.reset(); movingNote = nil }
        }
        .onChange(of: guest.currentMode) { _, _ in
            noteToDelete = nil
            if !guest.hasLibraryAccess { library.reset(); movingNote = nil; loadTask?.cancel(); loading = false; destination = nil; recoveries = []; error = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            noteToDelete = nil
            library.reset(); movingNote = nil; loadTask?.cancel(); loading = false; destination = nil; recoveries = []; error = nil
        }
    }

    private func create() {
        guard canAccess else { return }
        let draft = SecretNoteDraftManager.shared.loadDraft(ownerAuthenticated: guest.isOwnerMode)
        var document = DiaryDocument.legacy(id: UUID(), title: draft?.title ?? "", content: draft?.content ?? "", date: Date())
        document.initialFolderID = library.importFolderID
        destination = .init(document: document, editing: true, legacyDraft: draft != nil)
    }

    private func open(_ note: SecretNote) {
        guard canAccess, let password = authentication.sessionPassword else { return }
        let generation = authentication.presentationGeneration
        let storage = DiaryStorage.shared
        let sourceFolderID = note.folderID
        let id = note.id, title = note.title, content = note.content, date = note.createdAt, modified = note.modifiedAt, cipher = note.encryptedDiary
        loading = true; loadTask?.cancel()
        loadTask = Task { @MainActor in
            do {
                var document = try await Task.detached(priority: .userInitiated) {
                    if let cipher {
                        let document = try storage.decrypt(cipher, password: password)
                        guard document.id == id else { throw CocoaError(.coderReadCorrupt) }
                        return document
                    }
                    var document = DiaryDocument.legacy(id: id, title: title, content: content, date: date)
                    document.updatedAt = modified
                    return document
                }.value
                guard !Task.isCancelled, authentication.canPresentSensitiveResult(generation) else { return }
                loading = false
                // An explicitly saved conflict copy starts alongside the version that was opened.
                document.initialFolderID = settings.isVIP ? sourceFolderID : nil
                destination = .init(document: document, legacy: cipher == nil, expectedModifiedAt: modified)
            } catch {
                guard !Task.isCancelled, authentication.canPresentSensitiveResult(generation) else { return }
                loading = false; self.error = String(localized: "diary.openFailed")
            }
        }
    }

    private func loadRecoveries() async {
        guard canAccess, let password = authentication.sessionPassword else { recoveries = []; return }
        let generation = authentication.presentationGeneration
        let storage = DiaryStorage.shared
        do {
            let scan = try await Task.detached(priority: .utility) { try storage.scanRecoveries(password: password) }.value
            guard !Task.isCancelled, authentication.canPresentSensitiveResult(generation) else { return }
            var committed: [UUID: Data] = [:]
            for document in scan.documents {
                if let note = notes.first(where: { $0.id == document.id }), let cipher = note.encryptedDiary { committed[document.id] = cipher }
            }
            let filtered = await Task.detached(priority: .utility) {
                scan.documents.filter { document in
                    guard let cipher = committed[document.id],
                          let saved = try? storage.decrypt(cipher, password: password) else { return true }
                    return saved.recoveryID != document.recoveryID || saved.updatedAt != document.updatedAt
                }
            }.value
            guard !Task.isCancelled, authentication.canPresentSensitiveResult(generation) else { return }
            recoveries = filtered.sorted { $0.updatedAt > $1.updatedAt }
            if scan.unreadableCount > 0 { self.error = String(localized: "diary.recoveryFailed") }
        } catch {
            guard !Task.isCancelled, authentication.canPresentSensitiveResult(generation) else { return }
            self.error = String(localized: "diary.recoveryFailed")
        }
    }

    private func pin(_ note: SecretNote) {
        guard canAccess else { return }
        note.isFavorite.toggle()
        do { try context.save() } catch { context.rollback(); self.error = String(localized: "diary.saveFailed.message") }
    }
}

struct DiaryNoteRow: View {
    let note: SecretNote
    var showsPhotoPreview = false
    @EnvironmentObject private var authentication: AuthenticationViewModel
    @State private var title = ""
    @State private var preview = ""
    @State private var photoCount = 0
    @State private var cover: UIImage?

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title.isEmpty ? String(localized: "secretNote.defaultTitle") : title).font(.headline).lineLimit(1)
                if note.isFavorite { Image(systemName: "pin.fill").foregroundStyle(.orange).font(.caption) }
            }
            if !preview.isEmpty { Text(preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            HStack {
                Text(note.createdAt, format: .dateTime.year().month().day()).font(.caption).foregroundStyle(.secondary)
                if photoCount > 0 { Label("\(photoCount)", systemImage: "photo").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if showsPhotoPreview, let cover {
                Image(uiImage: cover).resizable().scaledToFill()
                    .frame(width: 64, height: 64).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
            }
            summary
        }
        .padding(.vertical, 6)
        .task(id: note.modifiedAt) {
            cover = nil
            let generation = authentication.presentationGeneration
            guard authentication.canPresentSensitiveResult(generation),
                  let password = authentication.sessionPassword else { return }
            if let cipher = note.encryptedDiary {
                do {
                    let storage = DiaryStorage.shared
                    let document = try await Task.detached(priority: .utility) { try storage.decrypt(cipher, password: password) }.value
                    guard !Task.isCancelled, authentication.canPresentSensitiveResult(generation) else { return }
                    title = document.title; preview = String(document.plainText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)); photoCount = document.photoCount
                    if showsPhotoPreview, let photo = document.runs.first(where: { $0.photo != nil })?.photo {
                        let image = await ThumbnailImageLoader.shared.image(for: photo.id.uuidString, data: photo.jpeg, maxPixelSize: 192)
                        guard !Task.isCancelled, authentication.canPresentSensitiveResult(generation) else { return }
                        cover = image
                    }
                } catch {
                    guard authentication.canPresentSensitiveResult(generation) else { return }
                    title = String(localized: "diary.openFailed"); preview = ""; photoCount = 0
                }
            } else { title = note.title; preview = note.preview }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in title = ""; preview = ""; photoCount = 0; cover = nil }
    }
}
