internal import Combine
import Foundation
import SwiftData

@MainActor
final class VaultLookupModel: ObservableObject {
    enum State: Equatable {
        case start, sample, loading, building, saving, paused, ready, unreadable, clearing
    }

    @Published private(set) var state = State.start
    @Published private(set) var groups = [[LookupHit]]()
    @Published private(set) var searching = false
    @Published private(set) var completed = 0
    @Published private(set) var issue: String?
    @Published var query = ""
    @Published var visualEnabled = false
    @Published var scanEnabled = false
    @Published private(set) var reference: String?
    @Published private(set) var compared = 0
    private(set) var compareCount = 0
    private(set) var compareSkipped = 0
    private(set) var limitedVision = false
    private(set) var topicCounts = [VisualTopic: Int]()
    private(set) var entries = [LookupEntry]()
    private(set) var skipped = 0
    private(set) var partial = false
    private var work: Task<Void, Never>?
    private var lookup: Task<Void, Never>?
    private let worker: VaultLookup
    private weak var auth: AuthenticationViewModel?
    private weak var context: ModelContext?
    private var generation: UUID?
    private var run = UUID()
    private var sources: [Source] = []
    private var photoItems = [MediaItem]()
    private var photosByID = [UUID: MediaItem]()
    private var locations: [UUID: String] = [:]
    private var bytes = 0
    private var cache = [UUID: LookupEntry]()
    var total: Int { sources.count }
    var isSearchable: Bool { state == .sample || state == .paused || state == .ready }
    var hasCache: Bool { FileManager.default.fileExists(atPath: VaultLookup.cacheURL.path) }

    private enum Source {
        case media(MediaItem)
        case diary(UUID, Date)
        var id: UUID {
            switch self {
            case .media(let item): item.id
            case .diary(let id, _): id
            }
        }
    }

    init(worker: VaultLookup = .shared) { self.worker = worker }

    deinit {
        work?.cancel()
        lookup?.cancel()
    }

    private var active: Bool {
        guard let generation else { return false }
        return auth?.canPresentSensitiveResult(generation) == true
    }

    private var authorized: Bool { active && AppSettings.shared.isVIP }

    func bind(_ auth: AuthenticationViewModel) {
        self.auth = auth
        generation = auth.presentationGeneration
    }

    func sample() {
        guard active else { return }
        reset()
        state = .sample
        let names = [String(localized: "lookup.samplePhoto"), String(localized: "lookup.samplePDF"),
                     String(localized: "lookup.sampleNote")]
        for (kind, name) in zip(LookupEntry.Kind.allCases, names) {
            let id = UUID()
            locations[id] = String(localized: "lookup.sampleFolder")
            entries.append(.init(id: id, kind: kind, stamp: "", name: name,
                                 pages: [.init(page: kind == .pdf ? 2 : nil, text: String(localized: "lookup.sampleText"))]))
        }
        query = "7316"
        search()
    }

    func folder(for id: UUID) -> String { locations[id] ?? String(localized: "folders.root") }

    /// No SwiftData fetch occurs on the free demo or before consent.
    func start(in context: ModelContext, rebuild: Bool = false, visual: Bool? = nil, scans: Bool? = nil) {
        guard authorized, GuestWorkspace.permits(context.container), auth?.sessionPasswordData != nil else { return }
        let wasVisual = visualEnabled
        let useVision = visual ?? wasVisual
        let wasScanning = scanEnabled
        let useScans = scans ?? wasScanning
        reset()
        visualEnabled = useVision
        scanEnabled = useScans
        state = .loading
        let token = run
        work = Task { [weak self] in
            guard let self, valid(token) else { return }
            do {
                if !rebuild {
                    guard let password = auth?.sessionPassword else { throw CancellationError() }
                    let archive = try await worker.restore(password: password)
                    guard valid(token) else { return }
                    guard let archive else { state = .start; return }
                    visualEnabled = archive.visualEnabled == true
                    scanEnabled = archive.scanEnabled == true
                    cache = Dictionary(archive.entries.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
                    try collect(in: context)
                    if archive.paused {
                        await restorePaused(token)
                        return
                    }
                } else {
                    // Clear the old index before rebuilding after revocation.
                    if (wasVisual && !useVision) || (wasScanning && !useScans) {
                        try await worker.clear()
                        guard valid(token) else { return }
                    }
                    try collect(in: context)
                }
                await build(token)
            } catch {
                guard valid(token) else { return }
                reset()
                state = .unreadable
            }
        }
    }

    private func collect(in context: ModelContext) throws {
        self.context = context
        let folders = try context.fetch(FetchDescriptor<VaultFolder>())
        for module in [FolderModule.photo, .document, .note] {
            for folder in folderLocations(in: folders, module: module) { locations[folder.id] = folder.path }
        }
        let items = try context.fetch(FetchDescriptor<MediaItem>(
            predicate: #Predicate { $0.typeRawValue == "photo" || $0.typeRawValue == "document" }))
            .sorted { $0.createdAt > $1.createdAt }
        for item in items where item.type == .photo || item.isPDFDocument {
            if item.type == .photo {
                photoItems.append(item)
                photosByID[item.id] = item
            }
            if let folder = item.folderID { locations[item.id] = locations[folder] }
            sources.append(.media(item))
        }
        var notes = FetchDescriptor<SecretNote>(sortBy: [SortDescriptor(\.modifiedAt, order: .reverse)])
        // Fetch metadata first. A diary can contain many MB of external photo storage.
        notes.propertiesToFetch = [\.id, \.folderID, \.modifiedAt]
        for note in try context.fetch(notes) {
            if let folder = note.folderID { locations[note.id] = locations[folder] }
            sources.append(.diary(note.id, note.modifiedAt))
        }
    }

    private func valid(_ token: UUID) -> Bool { run == token && authorized && !Task.isCancelled }

    private func diary(_ id: UUID, modified: Date) throws -> VaultLookup.Diary {
        var descriptor = FetchDescriptor<SecretNote>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let note = try context?.fetch(descriptor).first, note.modifiedAt == modified else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return .init(note)
    }

    private func read(_ source: Source, cachedOnly: Bool) async throws -> LookupEntry {
        let previous = cache[source.id]
        guard let password = auth?.sessionPassword else { throw CancellationError() }
        switch source {
        case .media(let item):
            let media = VaultLookup.Media(id: item.id, kind: item.isPDFDocument ? .pdf : .photo,
                                          path: item.encryptedPath, size: item.fileSize, name: item.fullFileName,
                                          live: item.isLivePhoto)
            return try await worker.media(media, password: password, cached: previous, cachedOnly: cachedOnly,
                                          visual: visualEnabled, scans: scanEnabled)
        case .diary(let id, let modified):
            if let previous, previous.kind == .diary,
               previous.stamp == VaultLookup.diaryStamp(modified, scans: scanEnabled) {
                return previous
            }
            guard !cachedOnly else { throw CocoaError(.fileReadCorruptFile) }
            return try await worker.diary(diary(id, modified: modified), password: password, scans: scanEnabled)
        }
    }

    private func append(_ entry: LookupEntry) {
        let cost = entry.size
        if bytes + cost <= VaultLookup.textBudget {
            bytes += cost
            entries.append(entry)
            if entry.pages.isEmpty && entry.visual?.topics.isEmpty != false { skipped += 1 }
            if let analysis = entry.visual {
                limitedVision = limitedVision || analysis.incomplete
                for topic in analysis.topics { topicCounts[topic, default: 0] += 1 }
            }
            partial = partial || entry.partial
        } else {
            partial = true
            skipped += 1
        }
    }

    /// Only live unchanged sources count as completed. Deletions and edits cannot surface stale text.
    private func restorePaused(_ token: UUID) async {
        var done = [Source]()
        var pending = [Source]()
        for source in sources {
            guard valid(token) else { return }
            if cache[source.id] != nil, let entry = try? await read(source, cachedOnly: true) {
                guard valid(token) else { return }
                append(entry)
                done.append(source)
            } else {
                pending.append(source)
            }
        }
        guard valid(token) else { return }
        sources = done + pending
        cache.removeAll()
        completed = done.count
        state = .paused
    }

    private func build(_ token: UUID) async {
        guard valid(token) else { return }
        state = .building
        while completed < total {
            guard valid(token) else { return }
            let source = sources[completed]
            do {
                let entry = try await read(source, cachedOnly: false)
                guard valid(token) else { return }
                append(entry)
            } catch {
                guard valid(token) else { return }
                skipped += 1
            }
            cache[source.id] = nil
            completed += 1
        }
        cache.removeAll()
        state = .saving
        await save(token, paused: false)
        guard valid(token) else { return }
        state = .ready
        search()
    }

    private func save(_ token: UUID, paused: Bool) async {
        guard valid(token), let password = auth?.sessionPassword else { return }
        do {
            try await worker.save(.init(entries: entries, paused: paused, visualEnabled: visualEnabled,
                                        scanEnabled: scanEnabled), password: password)
        } catch {
            if valid(token) { issue = String(localized: "lookup.saveError") }
        }
    }

    func pause() {
        guard authorized, state == .building else { return }
        work?.cancel()
        run = UUID()
        state = .saving
        let token = run
        work = Task { [weak self] in
            guard let self else { return }
            await save(token, paused: true)
            guard valid(token) else { return }
            state = .paused
            search()
        }
    }

    func resume() {
        guard authorized, state == .paused else { return }
        work?.cancel()
        lookup?.cancel()
        groups = []
        searching = false
        issue = nil
        run = UUID()
        let token = run
        work = Task { [weak self] in await self?.build(token) }
    }

    func search() {
        guard reference == nil else { return }
        lookup?.cancel()
        groups = []
        searching = false
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSearchable, active, !term.isEmpty, state == .sample || authorized else { return }
        let token = run
        searching = true
        lookup = Task { [weak self, entries, worker] in
            do {
                try await Task.sleep(for: .milliseconds(125))
                let result = try await worker.search(term, in: entries)
                guard let self, run == token, !Task.isCancelled, active, state == .sample || authorized else { return }
                groups = VaultLookup.sections(result)
                searching = false
            } catch { /* A new query, reset or lock superseded this one. */ }
        }
    }

    var photos: [MediaItem] {
        guard visualEnabled, authorized, state == .ready else { return [] }
        return photoItems
    }

    func compare(_ photo: MediaItem) {
        guard authorized, visualEnabled, state == .ready, let password = auth?.sessionPassword else { return }
        let items = photos.map {
            VaultLookup.Media(id: $0.id, kind: .photo, path: $0.encryptedPath, size: $0.fileSize,
                              name: $0.fullFileName, live: $0.isLivePhoto)
        }
        guard let anchor = items.first(where: { $0.id == photo.id }), items.count > 1 else { return }
        lookup?.cancel()
        reference = anchor.name
        groups = []
        compareSkipped = 0
        compared = 0
        compareCount = items.count
        searching = true
        let token = run
        lookup = Task { @MainActor [weak self, worker] in
            do {
                let (hits, skipped) = try await worker.similar(to: anchor, among: items, password: password) {
                    [weak self] count in
                    guard let self, self.valid(token), self.reference != nil else { return }
                    self.compared = count
                }
                guard let self, valid(token), reference != nil else { return }
                groups = VaultLookup.sections(hits)
                compareSkipped = skipped
                searching = false
            } catch {
                guard let self, valid(token), reference != nil else { return }
                searching = false
                compareSkipped = items.count
            }
        }
    }

    func endComparison() {
        lookup?.cancel()
        reference = nil
        search()
    }

    func photo(for id: UUID) -> MediaItem? {
        authorized ? photosByID[id] : nil
    }

    func preview(_ hit: LookupHit) async throws -> Preview {
        guard authorized, let source = sources.first(where: { $0.id == hit.id }),
              let password = auth?.sessionPassword else { throw CancellationError() }
        let token = run
        let result: Preview
        switch source {
        case .media(let item) where item.isPDFDocument:
            let data = try await worker.pdfData(path: item.encryptedPath, password: password, size: item.fileSize)
            result = .pdf(data)
        case .diary(let id, let modified):
            result = .diary(try await worker.document(diary(id, modified: modified), password: password))
        default: throw CocoaError(.fileReadCorruptFile)
        }
        guard valid(token) else { throw CancellationError() }
        return result
    }

    enum Preview { case pdf(Data), diary(DiaryDocument) }

    func clear() {
        guard active else { return }
        reset()
        state = .clearing
        let token = run
        work = Task { [weak self, worker] in
            do {
                try await worker.clear()
                guard let self, run == token, active else { return }
                state = .start
            } catch {
                guard let self, run == token, active else { return }
                state = .unreadable
                issue = String(localized: "lookup.clearError")
            }
        }
    }

    func revoke() {
        generation = nil
        reset()
    }

    func reset() {
        run = UUID()
        work?.cancel()
        work = nil
        lookup?.cancel()
        lookup = nil
        query = ""
        entries = []
        groups = []
        searching = false
        completed = 0
        context = nil
        sources = []
        photoItems = []
        photosByID = [:]
        locations = [:]
        cache = [:]
        skipped = 0
        visualEnabled = false
        scanEnabled = false
        reference = nil
        compared = 0
        compareCount = 0
        compareSkipped = 0
        limitedVision = false
        topicCounts = [:]
        bytes = 0
        partial = false
        issue = nil
        state = .start
    }
}

private extension VaultLookup.Diary {
    @MainActor init(_ note: SecretNote) {
        self.init(id: note.id, updated: note.modifiedAt, title: note.title, content: note.content, cipher: note.encryptedDiary)
    }
}
