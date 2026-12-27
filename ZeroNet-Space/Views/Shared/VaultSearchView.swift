import SwiftData
import SwiftUI

/// Presented from Photos, Files and Diary. Filename search remains independent.
struct VaultSearchButton: View {
    @State private var presented = false
    @ObservedObject private var settings = AppSettings.shared
    @EnvironmentObject private var auth: AuthenticationViewModel
    @EnvironmentObject private var guest: GuestModeManager

    var body: some View {
        if guest.hasLibraryAccess && auth.isAuthenticated && (settings.isVIP || guest.isOwnerMode) {
            Button { presented = true } label: {
                Label(String(localized: "lookup.title"), systemImage: "text.magnifyingglass")
            }
            .accessibilityIdentifier("lookup.open")
            .sheet(isPresented: $presented) { VaultSearchView() }
            .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in presented = false }
            .onChange(of: guest.currentMode) { _, _ in if !guest.hasLibraryAccess { presented = false } }
        }
    }
}

private struct VaultSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var auth: AuthenticationViewModel
    @EnvironmentObject private var guest: GuestModeManager
    @StateObject private var model = VaultLookupModel()
    @ObservedObject private var settings = AppSettings.shared
    @State private var purchase = false
    @State private var clearing = false
    @State private var changingVision = false
    @State private var changingScans = false
    @State private var choosingReference = false
    @State private var preview: LookupHit?
    @State private var session: UUID?
    @FocusState private var typing: Bool

    private var active: Bool {
        guard let session else { return false }
        return guest.hasLibraryAccess && auth.canPresentSensitiveResult(session)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if active {
                    VStack(alignment: .leading, spacing: 16) {
                        switch model.state {
                        case .start: intro
                        case .loading, .clearing, .saving:
                            ProgressView().frame(maxWidth: .infinity, minHeight: 124)
                                .accessibilityLabel(String(localized: "lookup.loading"))
                        case .unreadable:
                            if model.issue == nil { Text(String(localized: "lookup.error")) }
                            clearButton
                        case .building: progress
                        case .ready, .paused, .sample:
                            if settings.isVIP || model.state == .sample {
                                results
                            }
                        }
                        if let issue = model.issue {
                            Label(issue, systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(18).frame(maxWidth: 640)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(String(localized: "lookup.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.close")) { close() }
                        .disabled(model.state == .saving || model.state == .clearing)
                        .accessibilityIdentifier("lookup.close")
                }
                if active, model.state != .clearing, model.state != .saving, model.state != .sample,
                   model.state == .ready || model.state == .paused || model.state == .building || model.hasCache {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            if settings.isVIP && model.state != .building {
                                Button { changingVision = true } label: {
                                    Label(model.visualEnabled ? String(localized: "visual.disable")
                                                              : String(localized: "visual.enable"),
                                          systemImage: "photo.on.rectangle")
                                }
                                .accessibilityIdentifier("visual.manage")
                                Button { changingScans = true } label: {
                                    Label(model.scanEnabled ? String(localized: "scan.disable") : String(localized: "scan.enable"),
                                          systemImage: "text.viewfinder")
                                }
                                .accessibilityIdentifier("scan.manage")
                                Button { model.start(in: context, rebuild: true) } label: {
                                    Label(String(localized: "lookup.rebuild"), systemImage: "arrow.clockwise")
                                }.accessibilityIdentifier("lookup.rebuild")
                            }
                            clearButton
                        } label: {
                            Label(String(localized: "lookup.manage"), systemImage: "ellipsis.circle")
                        }
                        .accessibilityIdentifier("lookup.manage")
                    }
                }
            }
        }
        .tint(.vaultAccent)
        .interactiveDismissDisabled(model.state == .saving || model.state == .clearing)
        .onAppear {
            guard session == nil, guest.hasLibraryAccess, auth.isAuthenticated else { return }
            session = auth.presentationGeneration
            model.bind(auth)
            if settings.isVIP && model.hasCache { model.start(in: context) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in close() }
        .onReceive(NotificationCenter.default.publisher(for: .vaultLibraryChanged)) { _ in close() }
        .onChange(of: guest.currentMode) { _, _ in if !guest.hasLibraryAccess { close() } }
        .onChange(of: settings.isVIP) { _, enabled in
            guard active else { return }
            if !enabled { close(); return }
            preview = nil
            model.reset()
            if model.hasCache { model.start(in: context) }
        }
        .onDisappear { model.revoke(); session = nil }
        .alert(String(localized: "lookup.clear"), isPresented: $clearing) {
            Button(String(localized: "lookup.clear"), role: .destructive) { model.clear() }
                .accessibilityIdentifier("lookup.confirmClear")
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: { Text(String(localized: "lookup.clearHint")) }
        .alert(String(localized: "visual.title"), isPresented: $changingVision) {
            Button(model.visualEnabled ? String(localized: "visual.disable") : String(localized: "visual.enable")) {
                model.start(in: context, rebuild: true, visual: !model.visualEnabled)
            }
            .accessibilityIdentifier("visual.confirm")
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: {
            Text(model.visualEnabled ? String(localized: "visual.disableHint") : String(localized: "visual.privacy"))
        }
        .alert(String(localized: "scan.index"), isPresented: $changingScans) {
            Button(model.scanEnabled ? String(localized: "scan.disable") : String(localized: "scan.enable")) {
                model.start(in: context, rebuild: true, scans: !model.scanEnabled)
            }
            .accessibilityIdentifier("scan.confirm")
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: {
            Text(model.scanEnabled ? String(localized: "scan.revoke") : scanScope)
        }
        .sheet(isPresented: $choosingReference) {
            if active && settings.isVIP && model.visualEnabled {
                ReferencePhotoPicker(photos: model.photos) { item in
                    choosingReference = false
                    model.compare(item)
                }
            }
        }
        .sheet(isPresented: $purchase) {
            if active && guest.isOwnerMode { VIPPurchaseView(reason: .lookup) {} }
        }
        .sheet(item: $preview) { hit in
            if active && (model.state == .sample || settings.isVIP) {
                LookupPreview(hit: hit, model: model)
            }
        }
    }

    private func close() {
        session = nil
        model.revoke()
        preview = nil
        clearing = false
        changingVision = false
        choosingReference = false
        purchase = false
        dismiss()
    }

    private var clearButton: some View {
        Button(role: .destructive) { clearing = true } label: {
            Label(String(localized: "lookup.clear"), systemImage: "trash")
        }.accessibilityIdentifier("lookup.clear")
    }

    private var scanScope: String {
        String(format: String(localized: "scan.privacy"), VaultLookup.scanPageLimit, VaultLookup.diaryImageLimit)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "text.magnifyingglass")
                .font(.largeTitle).foregroundStyle(.tint).padding(15)
                .background(Color.vaultAccent.opacity(0.10), in: Circle())
                .accessibilityHidden(true)
            Text(String(localized: "lookup.scope")).font(.title2.bold())
            Label(String(localized: "lookup.privacy"), systemImage: "lock.shield")
                .font(.callout).foregroundStyle(.secondary)
            if settings.isVIP {
                Toggle(isOn: $model.visualEnabled) {
                    Label(String(localized: "visual.title"), systemImage: "photo.on.rectangle")
                }
                .accessibilityIdentifier("visual.consent")
                if model.visualEnabled {
                    Text(String(localized: "visual.privacy")).font(.footnote).foregroundStyle(.secondary)
                }
                Toggle(isOn: $model.scanEnabled) {
                    Label(String(localized: "scan.index"), systemImage: "text.viewfinder")
                }
                .accessibilityIdentifier("scan.consent")
                if model.scanEnabled {
                    Text(scanScope).font(.footnote).foregroundStyle(.secondary)
                }
                Button { model.start(in: context, rebuild: true) } label: {
                    Text(String(localized: "lookup.enable")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("lookup.enable")
            } else if guest.isOwnerMode {
                Button { model.sample() } label: {
                    Text(String(localized: "lookup.sample")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("lookup.sample")
                upgrade
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    private var upgrade: some View {
        Button { typing = false; purchase = true } label: {
            Label(String(localized: "lookup.vip"), systemImage: "lock.open")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
        }.accessibilityIdentifier("lookup.vip")
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 12) {
            let paused = model.state == .paused
            Text(String(format: String(localized: paused ? "lookup.paused" : "lookup.progress"),
                        model.completed, model.total))
                .font(.headline.monospacedDigit())
            ProgressView(value: Double(model.completed), total: Double(max(1, model.total)))
            Button {
                if paused { model.resume() } else { model.pause() }
            } label: {
                Label(String(localized: paused ? "lookup.resume" : "lookup.pause"),
                      systemImage: paused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier(paused ? "lookup.resume" : "lookup.pause")
        }
        .padding().background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder private var results: some View {
        if model.state == .sample {
            Text(String(localized: "lookup.sampleHint")).font(.subheadline).foregroundStyle(.secondary)
        } else if model.state == .paused {
            progress
        } else {
            Label(String(format: String(localized: "lookup.ready"), model.completed - model.skipped), systemImage: "lock.fill")
                .font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("lookup.ready")
        }
        if let reference = model.reference {
            comparison(reference)
        } else if model.state == .ready && model.total == 0 {
            ContentUnavailableView(String(localized: "lookup.empty"), systemImage: "tray")
        } else {
            field
            if model.visualEnabled && model.query.isEmpty {
                visualOptions
            }
            if model.skipped > 0 {
                Text(String(format: String(localized: "lookup.skipped"), model.skipped))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if model.partial {
                Text(String(localized: "lookup.partial")).font(.footnote).foregroundStyle(.secondary)
            }
            if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(model.visualEnabled ? String(localized: "visual.hint") :
                        String(localized: model.state == .sample ? "lookup.sampleQuery" : "lookup.hint"))
                    .foregroundStyle(.secondary)
                Text(String(localized: "lookup.scope")).font(.callout).foregroundStyle(.secondary)
                if model.scanEnabled {
                    Label(String(localized: "scan.index"), systemImage: "text.viewfinder")
                        .font(.callout).foregroundStyle(Color.vaultAccent)
                        .accessibilityIdentifier("scan.active")
                }
            } else if model.searching {
                ProgressView().frame(maxWidth: .infinity)
            } else if model.groups.isEmpty {
                ContentUnavailableView {
                    Label(model.visualEnabled ? String(localized: "library.noMatches") : String(localized: "lookup.noResults"),
                          systemImage: "text.magnifyingglass")
                        .accessibilityIdentifier("lookup.noResults")
                } description: { Text(String(localized: "lookup.noResultsHint")) }
            } else {
                hitList
            }
        }
        if model.state == .sample { upgrade }
    }

    @ViewBuilder private var visualOptions: some View {
        let topics = VisualTopic.allCases.filter { model.topicCounts[$0] != nil }
            .sorted { model.topicCounts[$0, default: 0] > model.topicCounts[$1, default: 0] }
        if !topics.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(topics, id: \.self) { topic in
                        Button {
                            typing = false
                            model.query = topic.title
                        } label: {
                            HStack(spacing: 6) {
                                Text(topic.title)
                                Text(model.topicCounts[topic, default: 0], format: .number).monospacedDigit()
                            }
                        }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule)
                        .accessibilityIdentifier("visual.topic." + topic.rawValue)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        if model.photos.count > 1 {
            Button { typing = false; choosingReference = true } label: {
                Label(String(localized: "visual.compare"), systemImage: "square.stack.3d.down.right")
            }
            .accessibilityIdentifier("visual.compare")
        }
        if model.limitedVision {
            Text(String(localized: "visual.limited")).font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func comparison(_ name: String) -> some View {
        HStack {
            Label(name, systemImage: "photo").font(.headline).lineLimit(2)
            Spacer()
            Button(String(localized: "common.close")) { model.endComparison() }
                .accessibilityIdentifier("visual.close")
        }
        if model.searching {
            ProgressView(value: Double(model.compared), total: Double(max(1, model.compareCount))) {
                Text(String(format: String(localized: "visual.progress"), model.compared, model.compareCount))
            }
        } else {
            Text(String(localized: "visual.closest")).font(.callout).foregroundStyle(.secondary)
            if model.compareSkipped > 0 {
                Text(String(format: String(localized: "visual.skipped"), model.compareSkipped))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if model.groups.isEmpty { Text(String(localized: "library.noMatches")) }
            hitList
        }
    }

    private var field: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(model.visualEnabled ? String(localized: "visual.placeholder") : String(localized: "lookup.placeholder"),
                      text: $model.query)
                .focused($typing).autocorrectionDisabled().textInputAutocapitalization(.never)
                .modifier(VaultPrivateInput()).privacySensitive().submitLabel(.search).onSubmit { typing = false }
                .accessibilityIdentifier("lookup.field")
                .onChange(of: model.query) { _, _ in model.search() }
            if !model.query.isEmpty {
                Button { model.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 38, height: 44)
                }.accessibilityLabel(String(localized: "library.clearSearch"))
            }
        }
        .padding(.horizontal, 12).frame(minHeight: 48)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
    }

    private var hitList: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(model.groups, id: \.first?.id) { hits in
                if let kind = hits.first?.kind {
                    Label(kind.title, systemImage: kind.icon)
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(hits) { hit in
                        Button { typing = false; preview = hit } label: {
                            HStack {
                                if hit.kind == .photo, let photo = model.photo(for: hit.id) {
                                    SearchPhotoThumbnail(item: photo, size: 64)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(marked(hit.title)).font(.headline).lineLimit(2)
                                    if !hit.snippet.isEmpty { Text(marked(hit.snippet)).font(.body).lineLimit(3) }
                                    Text(model.folder(for: hit.id) + hit.pageSuffix)
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                            }
                            .padding(13).frame(maxWidth: .infinity)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("lookup.result." + kind.rawValue)
                    }
                }
            }
        }
    }

    private func marked(_ text: String) -> AttributedString {
        var label = AttributedString(text)
        let term = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty, model.reference == nil, let range = label.range(of: term, options: VaultLookup.options) {
            label[range].backgroundColor = Color.yellow.opacity(0.35)
        }
        return label
    }
}

private extension LookupEntry.Kind {
    var title: String {
        switch self {
        case .photo: String(localized: "lookup.scopePhoto")
        case .pdf: String(localized: "lookup.scopePDF")
        case .diary: String(localized: "lookup.scopeDiary")
        }
    }

    var icon: String {
        switch self {
        case .photo: "photo"
        case .pdf: "doc.text"
        case .diary: "book.closed"
        }
    }
}

private extension LookupHit {
    var title: String { name.isEmpty ? String(localized: "secretNote.defaultTitle") : name }
    var pageSuffix: String { page.map { " · " + String(format: String(localized: "lookup.page"), $0) } ?? "" }
}

private struct LookupPreview: View {
    let hit: LookupHit
    @ObservedObject var model: VaultLookupModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = DiaryTextController()
    @State private var content: VaultLookupModel.Preview?
    @State private var attachment: DiaryDocument.Photo?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if model.state == .sample {
                    VStack(spacing: 16) {
                        Image(systemName: hit.kind.icon).font(.largeTitle).foregroundStyle(.tint)
                        Text(hit.title + hit.pageSuffix).font(.headline)
                        Text(String(localized: "lookup.sampleText")).font(.title2)
                        Text(String(localized: "lookup.sampleHint")).foregroundStyle(.secondary)
                    }.padding().multilineTextAlignment(.center)
                } else if let item = model.photo(for: hit.id) {
                    ZoomableImageView(photo: item).background(.black)
                } else if let content {
                    switch content {
                    case .pdf(let data):
                        PDFReaderView(data: data, initialPage: hit.page ?? 1)
                    case .diary(let document):
                        DiaryTextView(controller: controller, document: document, editing: false,
                                      heading: AnyView(Text(hit.title).font(.title2.bold()).padding()),
                                      onChange: {}, onPhoto: { _, photo in attachment = photo })
                            .modifier(VaultPrivateInput())
                            .task {
                                // Locate the actual TextKit range, including embedded image placeholders.
                                await Task.yield()
                                guard !Task.isCancelled, let view = controller.view,
                                      !controller.locked, let text = view.text else { return }
                                let term = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
                                if let range = text.range(of: term, options: VaultLookup.options) {
                                    view.layoutIfNeeded()
                                    view.scrollRangeToVisible(NSRange(range, in: text))
                                }
                            }
                    }
                } else if failed {
                    ContentUnavailableView(String(localized: "lookup.openError"), systemImage: "exclamationmark.triangle")
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(hit.kind == .diary ? hit.kind.title : hit.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.close")) { dismiss() }
                        .accessibilityIdentifier("lookup.previewClose")
                }
            }
        }
        .task {
            guard model.state != .sample, hit.kind != .photo else { return }
            do { content = try await model.preview(hit) }
            catch { if !Task.isCancelled { failed = true } }
        }
        .sheet(item: $attachment) { photo in DiaryFullPhotoView(photo: photo) }
        .onDisappear { attachment = nil; content = nil; controller.clear() }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            attachment = nil
            content = nil
            controller.clear()
            dismiss()
        }
    }
}
