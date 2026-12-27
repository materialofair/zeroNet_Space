import SwiftData
import SwiftUI

enum GuestItemSummary {
    static func description(_ rows: [GuestRow]) -> String {
        description(assigned: rows.filter { $0.sourceID != nil }.count, bytes: rows.reduce(0) { $0 + $1.bytes })
    }

    static func description(assigned: Int, bytes: Int64) -> String {
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "\(String(localized: "spaces.assigned")) \(assigned) · \(size)"
    }

    static func size(_ rows: [GuestRow]) -> String {
        ByteCountFormatter.string(fromByteCount: rows.reduce(0) { $0 + $1.bytes }, countStyle: .file)
    }
}

private extension FolderModule {
    var itemLabel: String {
        switch self {
        case .note: String(localized: "tab.secretSpace")
        case .document: String(localized: "tab.files")
        case .audio: String(localized: "tab.audio")
        case .photo: String(localized: "tab.photos")
        case .video: String(localized: "tab.videos")
        }
    }

    var itemSymbol: String { MediaType(rawValue: rawValue)?.iconName ?? "book.closed.fill" }
}

/// Summaries from another space are never resolved against the owner's model context.
struct GuestItemList: View {
    let rows: [GuestRow]
    let selection: Binding<Set<UUID>>?
    var profile: GuestProfile? = nil
    private var ownerLibrary: Bool { profile == nil }
    @State private var query = ""
    @State private var folderChoices: [FolderChoice] = []
    @State private var error: String?
    @State private var media: MediaItem?
    @State private var note: DiaryDocument?
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var auth: AuthenticationViewModel

    private struct FolderChoice: Identifiable {
        let id: UUID
        let module: FolderModule
        let label: String
        let items: Set<UUID>
    }

    private var matching: [GuestRow] {
        query.isEmpty ? rows : rows.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        if rows.isEmpty {
            ContentUnavailableView(String(localized: "spaces.empty"), systemImage: "tray")
        } else {
            Section {
                if selection != nil || !ownerLibrary || rows.count > 6 {
                    TextField(String(localized: "common.search"), text: $query)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .modifier(VaultPrivateInput()).privacySensitive()
                        .accessibilityIdentifier("spaces.search")
                }
            }
            .task {
                guard ownerLibrary, selection != nil, GuestModeManager.shared.isOwnerMode else { return }
                do { folderChoices = try folders() }
                catch { self.error = String(localized: "spaces.unavailable") }
            }
            .vaultMediaPreview(item: $media) { FolderMediaPreview(item: $0, managedProfile: profile) }
            .sheet(isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) {
                if let note { GuestDiaryPreview(document: note) }
            }
            .guestSpaceError($error)
            .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
                note = nil
                media = nil
                query = ""
            }
            if let selection, !folderChoices.isEmpty, query.isEmpty {
                Section {
                    DisclosureGroup(String(localized: "folders.title")) {
                        ForEach(folderChoices) { folder in
                            choice(folder.items, selection: selection) {
                                VStack(alignment: .leading) {
                                    Label(folder.label, systemImage: "folder")
                                    Text("\(folder.module.itemLabel) · \(folder.items.count)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("spaces.folder.\(folder.id)")
                        }
                    }
                } footer: {
                    Text(String(localized: "spaces.folderHint"))
                }
            }
            let sections = Dictionary(grouping: matching, by: \.module)
            if sections.isEmpty { ContentUnavailableView.search(text: query) }
            ForEach(FolderModule.allCases, id: \.self) { module in
                if let entries = sections[module] {
                    Section {
                        ForEach(entries) { entry in
                            HStack {
                                if let selection {
                                    choice([entry.id], selection: selection) { label(entry) }
                                        .accessibilityIdentifier("spaces.row.\(entry.id)")
                                } else {
                                    label(entry)
                                }
                                Button { open(entry) } label: {
                                    Image(systemName: "eye").frame(minWidth: 44, minHeight: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(String(localized: "folders.preview") + ", " + entry.name)
                                .accessibilityIdentifier("spaces.inspect.\(entry.id)")
                            }
                        }
                    } header: {
                        Label("\(module.itemLabel) · \(entries.count)", systemImage: module.itemSymbol)
                    }
                }
            }
        }
    }

    private func choice<Content: View>(_ ids: Set<UUID>, selection: Binding<Set<UUID>>,
                                       @ViewBuilder content: () -> Content) -> some View {
        let selected = ids.isSubset(of: selection.wrappedValue)
        return Button {
            if selected { selection.wrappedValue.subtract(ids) }
            else { selection.wrappedValue.formUnion(ids) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected ? Color.vaultAccent : .secondary)
                content()
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func label(_ row: GuestRow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.name.isEmpty ? String(localized: "secretNote.defaultTitle") : row.name)
                .foregroundStyle(.primary)
            let path = row.path.isEmpty ? String(localized: "folders.root") : row.path
            let source = row.sourceID == nil ? String(localized: "spaces.added") : String(localized: "spaces.assigned")
            let change = row.modified ? String(localized: "spaces.modified") : nil
            Text([ownerLibrary ? nil : source, change, path, GuestItemSummary.size([row])].compactMap { $0 }
                .joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // Resolve membership by UUID, never by splitting a displayed path. A folder name may itself contain a slash.
    private func folders() throws -> [FolderChoice] {
        let folders = try context.fetch(FetchDescriptor<VaultFolder>(sortBy: [SortDescriptor(\.name)]))
        let byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var memberships = [UUID: UUID]()
        var media = FetchDescriptor<MediaItem>()
        media.propertiesToFetch = [\.id, \.folderID]
        for item in try context.fetch(media) { memberships[item.id] = item.folderID }
        var notes = FetchDescriptor<SecretNote>()
        notes.propertiesToFetch = [\.id, \.folderID]
        for note in try context.fetch(notes) { memberships[note.id] = note.folderID }
        var contents = [UUID: Set<UUID>]()
        for row in rows {
            var folder = memberships[row.id]
            var visited = Set<UUID>()
            while let id = folder, let current = byID[id], visited.insert(id).inserted,
                  current.moduleRawValue == row.module.rawValue {
                contents[id, default: []].insert(row.id)
                folder = current.parentID
            }
        }
        return FolderModule.allCases.flatMap { module in
            folderLocations(in: folders, module: module).compactMap { entry -> FolderChoice? in
                guard let items = contents[entry.id] else { return nil }
                return FolderChoice(id: entry.id, module: module, label: entry.path, items: items)
            }
        }
    }

    private func open(_ row: GuestRow) {
        guard GuestModeManager.shared.isOwnerMode, let key = auth.sessionPassword else { return }
        let id = row.id
        do {
            if let profile {
                if row.module == .note {
                    note = try GuestTransfer.previewDiary(id, in: profile, auth: auth)
                } else {
                    media = try GuestTransfer.previewMedia(id, in: profile, auth: auth)
                }
                return
            }
            if row.module == .note {
                guard let entry = try context.fetch(FetchDescriptor<SecretNote>(predicate: #Predicate { $0.id == id })).first else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                if let encrypted = entry.encryptedDiary {
                    note = try DiaryStorage.shared.decrypt(encrypted, password: key)
                } else {
                    note = .legacy(id: id, title: entry.title, content: entry.content, date: entry.modifiedAt)
                }
            } else {
                guard let item = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })).first else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                media = item
            }
        } catch { self.error = String(localized: "lookup.openError") }
    }
}

private struct GuestDiaryPreview: View {
    let document: DiaryDocument
    @StateObject private var controller = DiaryTextController()
    @State private var attachment: DiaryDocument.Photo?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DiaryTextView(controller: controller, document: document, editing: false,
                          heading: AnyView(Text(document.title).font(.title2.bold()).padding()),
                          onChange: {}, onPhoto: { _, photo in attachment = photo })
                .modifier(VaultPrivateInput())
                .navigationTitle(String(localized: "spaces.readOnly"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "common.close")) { dismiss() }
                    }
                }
        }
        .sheet(item: $attachment) { photo in DiaryFullPhotoView(photo: photo) }
        .onDisappear { controller.clear() }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            attachment = nil
            controller.clear()
            dismiss()
        }
    }
}
