import SwiftData
import SwiftUI

struct VaultRestoreRoute: Hashable {}
private struct VaultProtectionRoute: Hashable {}

extension View {
    func vaultProtectionDestination() -> some View {
        navigationDestination(for: VaultProtectionRoute.self) { _ in
            GuestOwnerGate(hint: String(localized: "protection.verify")) { _ in
                VaultProtectionView()
            }
            .navigationTitle(String(localized: "protection.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
        }
    }

    /// Attach to a stable ancestor. The empty-state button disappears as soon
    /// as the first restored item is committed, before the success screen.
    func vaultRestoreDestination() -> some View {
        navigationDestination(for: VaultRestoreRoute.self) { _ in
            GuestOwnerGate(hint: String(localized: "protection.verify")) { _ in
                BackupView(mode: .restore)
            }
            .navigationTitle(String(localized: "backup.shortcut"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
        }
    }
}

struct VaultProtectionLink: View {
    var body: some View {
        Section {
            NavigationLink(value: VaultProtectionRoute()) {
                ProtectionLabel(title: String(localized: "protection.title"),
                                subtitle: String(localized: "protection.summary"), icon: "shield.lefthalf.filled")
            }
            .accessibilityIdentifier("protection.open")
            NavigationLink {
                ShareInboxView()
            } label: {
                ProtectionLabel(title: String(localized: "inbox.title"),
                                subtitle: String(localized: "tray.hint"), icon: "tray.and.arrow.down")
            }
            .accessibilityIdentifier("inbox.open")
        }
    }
}

private struct VaultProtectionView: View {
    private enum Page: Hashable {
        case create, restore, folder, share, check, trash
    }

    @Environment(\.modelContext) private var context
    @EnvironmentObject private var auth: AuthenticationViewModel
    @State private var snapshot: LibraryCounts?
    @State private var deleted = 0
    @State private var failed = false

    var body: some View {
        List {
            if let snapshot {
                Section {
                    LibrarySummary(snapshot: snapshot)
                }
                Section {
                    NavigationLink(value: Page.create) {
                        ProtectionLabel(title: String(localized: "backup.create"),
                                        subtitle: String(localized: "backup.createHint"), icon: "lock.doc")
                    }
                    .accessibilityIdentifier("backup.create")
                    .disabled(snapshot.total == 0 && !snapshot.hasFolders)

                    NavigationLink(value: Page.restore) {
                        ProtectionLabel(title: String(localized: "backup.open"),
                                        subtitle: String(localized: "backup.openHint"), icon: "arrow.down.doc")
                    }
                    .accessibilityIdentifier("backup.open")

                    NavigationLink(value: Page.folder) {
                        ProtectionLabel(title: String(localized: "auto.title"),
                                        subtitle: String(localized: "auto.subtitle"), icon: "folder.badge.gearshape")
                    }
                    .accessibilityIdentifier("auto.open")

                    NavigationLink(value: Page.share) {
                        ProtectionLabel(title: String(localized: "packet.title"),
                                        subtitle: String(localized: "packet.hint"), icon: "lock.doc")
                    }
                    .accessibilityIdentifier("packet.open")
                    .disabled(snapshot.total == 0)

                    NavigationLink(value: Page.check) {
                        ProtectionLabel(title: String(localized: "check.title"),
                                        subtitle: String(localized: "check.subtitle"), icon: "doc.text.magnifyingglass")
                    }
                    .accessibilityIdentifier("check.open")
                    .disabled(snapshot.total == 0)

                    NavigationLink(value: Page.trash) {
                        HStack {
                            ProtectionLabel(title: String(localized: "trash.title"),
                                            subtitle: String(localized: "trash.summary"), icon: "trash")
                            Spacer()
                            Text(deleted, format: .number).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("trash.open")
                } footer: {
                    Text(String(localized: "auto.advice"))
                }
                BackupReaderExport()
            } else if failed {
                Text(String(localized: "protection.error"))
                Button(String(localized: "common.retry"), action: refresh)
            } else {
                ProgressView(String(localized: "common.loading"))
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .frame(maxWidth: 850)
        .background(Color(.systemGroupedBackground))
        // Keep the destinations inside the verified owner's subtree but outside
        // reusable list cells. Construct only the selected page during a push.
        .navigationDestination(for: Page.self) { page in
            switch page {
            case .create: BackupView(mode: .create)
            case .restore: BackupView(mode: .restore)
            case .folder: FolderBackupView()
            case .share: ShareSelectionView()
            case .check: VaultCheckView()
            case .trash: RecentlyDeletedView()
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: .vaultLibraryChanged)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            snapshot = nil
            deleted = 0
        }
    }

    private func refresh() {
        do {
            let library = try OwnerLibrary(context: context, auth: auth)
            let reader = try library.writer()
            deleted = try reader.fetchCount(FetchDescriptor<VaultTrashItem>())
            snapshot = try LibraryCounts(context: reader)
            failed = false
        } catch {
            snapshot = nil
            failed = true
        }
    }
}

private struct ProtectionLabel: View {
    let title: String
    let subtitle: String
    let icon: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title3.weight(.medium))
                .foregroundStyle(Color.vaultAccent)
                .frame(width: 42, height: 42)
                .background(Color.vaultAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 5)
    }
}

extension FolderModule {
    var protectionIcon: String {
        switch self {
        case .photo: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .document: "doc.text"
        case .note: "book.closed"
        }
    }

    var protectionName: String {
        switch self {
        case .photo: String(localized: "tab.photos")
        case .video: String(localized: "tab.videos")
        case .audio: String(localized: "tab.audio")
        case .document: String(localized: "tab.files")
        case .note: String(localized: "tab.secretSpace")
        }
    }

    var protectionColor: Color {
        switch self {
        case .photo: .vaultAccent
        case .video: .indigo
        case .audio: .pink
        case .document: .blue
        case .note: .orange
        }
    }
}

/// Opening Settings should not deserialize diary bodies, thumbnails or filenames.
struct LibraryCounts {
    let counts: [String: Int]
    let total: Int
    let hasFolders: Bool

    init(context: ModelContext) throws {
        var media = FetchDescriptor<MediaItem>()
        media.propertiesToFetch = [\.typeRawValue, \.fileExtension]
        var values = [String: Int]()
        try context.enumerate(media, batchSize: 250) { item in values[item.type.rawValue, default: 0] += 1 }
        values[FolderModule.note.rawValue] = try context.fetchCount(FetchDescriptor<SecretNote>())
        counts = values
        total = values.values.reduce(0, +)
        hasFolders = try context.fetchCount(FetchDescriptor<VaultFolder>()) > 0
    }
}

private struct LibrarySummary: View {
    let snapshot: LibraryCounts
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let counts = snapshot.counts
        VStack(alignment: .leading, spacing: 14) {
            if size.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) { title; total }
            } else {
                HStack(spacing: 10) {
                    title
                    Spacer(minLength: 0)
                    total
                }
            }
            if snapshot.total > 0 {
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        ForEach(FolderModule.allCases, id: \.rawValue) { module in
                            let ratio = CGFloat(counts[module.rawValue] ?? 0) / CGFloat(snapshot.total)
                            module.protectionColor.frame(width: geo.size.width * ratio)
                        }
                    }
                }
                .frame(height: 8).clipShape(Capsule()).accessibilityHidden(true)
            }
            if snapshot.total > 0 { ModuleCounts(counts: counts) }
        }
        .padding(.vertical, 6)
    }

    private var title: some View {
        HStack(spacing: 7) {
            Image(systemName: "lock.shield.fill").accessibilityHidden(true)
            Text(String(localized: "protection.library"))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("protection.library")
        }
        .foregroundStyle(Color.vaultAccent).font(.subheadline.weight(.medium))
    }

    private var total: some View {
        Text(String(format: String(localized: "folders.itemCount"), snapshot.total))
            .font(.title2.bold()).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("protection.total")
    }
}

struct ModuleCounts: View {
    let counts: [String: Int]
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth: CGFloat = 22

    var body: some View {
        let columns = [GridItem(.adaptive(minimum: size.isAccessibilitySize ? 245 : 124), alignment: .leading)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            ForEach(FolderModule.allCases, id: \.rawValue) { module in
                HStack(spacing: 7) {
                    Image(systemName: module.protectionIcon)
                        .foregroundStyle(module.protectionColor).frame(width: iconWidth).accessibilityHidden(true)
                    Text(module.protectionName)
                    Text(counts[module.rawValue] ?? 0, format: .number)
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct ProtectionSelectionIcon: View {
    let selected: Bool

    var body: some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title2)
            .foregroundStyle(selected ? Color.vaultAccent : .secondary)
            .accessibilityHidden(true)
    }
}
