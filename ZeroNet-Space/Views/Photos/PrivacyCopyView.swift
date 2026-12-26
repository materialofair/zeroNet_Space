import SwiftUI

/// An explicit, single-photo export. The original share action is independent.
/// Automatic suggestions are temporary and never go into the search index.
struct PrivacyCopyView: View {
    let photo: MediaItem

    @EnvironmentObject private var auth: AuthenticationViewModel
    @ObservedObject private var guest = GuestModeManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var source: PhotoPrivacy?
    @State private var groups = Set(PhotoPrivacy.Group.allCases)
    @State private var manual = [CGRect]()
    @State private var failed = false
    @State private var rendered: [PhotoPrivacy.Copy] = []
    @State private var format = PhotoPrivacy.Format.png
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var work: Task<Void, Never>?
    @State private var output: URL?
    @State private var sharing = false
    @State private var request = UUID()

    private var allowed: Bool { guest.canShare && auth.isAuthenticated }

    var body: some View {
        NavigationStack {
            Group {
                if !allowed { Color.clear }
                else if failed {
                    ContentUnavailableView {
                        Label(String(localized: "export.failed"), systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(String(localized: "mask.error"))
                    } actions: {
                        Button(String(localized: "common.retry")) { start() }
                    }
                } else if let copy = rendered.first(where: { $0.id == format }), let image = UIImage(data: copy.data) {
                    review(image, copy)
                } else if let source {
                    editor(source)
                } else {
                    ProgressView(String(localized: "mask.detect"))
                }
            }
            .navigationTitle(rendered.isEmpty ? String(localized: "mask.title") : String(localized: "mask.preview"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.close")) { close() }
                        .accessibilityIdentifier("mask.close")
                }
            }
        }
        .task { start() }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in close() }
        .onChange(of: guest.canShare) { _, permitted in if !permitted { close() } }
        .onDisappear { if !sharing { reset() } }
        .sheet(isPresented: $sharing, onDismiss: discard) {
            if let output, allowed { ShareSheet(items: [output]) }
        }
    }

    private func editor(_ source: PhotoPrivacy) -> some View {
        let boxes = PhotoPrivacy.Group.allCases.flatMap { group in
            groups.contains(group) ? source.regions[group] ?? [] : []
        } + manual
        return GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 16) {
                    PrivacyCanvas(image: source.image, masks: boxes) { manual.append($0) }
                        .frame(height: min(540, max(206, geometry.size.height * 0.48)))
                    HStack(alignment: .firstTextBaseline) {
                        Text(String(localized: "mask.drag")).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            _ = manual.popLast()
                        } label: {
                            Label(String(localized: "mask.undo"), systemImage: "arrow.uturn.backward")
                                .font(.callout.weight(.semibold))
                        }
                        .disabled(manual.isEmpty)
                        .accessibilityIdentifier("mask.undo")
                    }
                    VStack(spacing: 0) {
                        ForEach(PhotoPrivacy.Group.allCases, id: \.self) { group in
                            let count = source.regions[group]?.count ?? 0
                            if count > 0 {
                                Toggle(isOn: Binding(get: { groups.contains(group) }, set: { selected in
                                    if selected { groups.insert(group) } else { groups.remove(group) }
                                })) {
                                    Label(String(format: group.title, count), systemImage: group.symbol)
                                }
                                .tint(Color.vaultAccent)
                                .frame(minHeight: 48)
                                .accessibilityIdentifier("mask." + group.symbol)
                            }
                        }
                        Label(source.hasLocation ? String(localized: "mask.location") : String(localized: "mask.metadata"),
                              systemImage: "location.slash")
                            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                            .font(.subheadline)
                    }
                    .padding(.horizontal)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    VStack(alignment: .leading, spacing: 8) {
                        if source.incomplete {
                            Label(String(localized: "mask.partial"), systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.primary)
                        }
                        Text(source.stillOnly ? String(localized: "mask.still") : String(localized: "mask.scope"))
                        Text(String(localized: "mask.notice"))
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: 780)
                .padding()
                .frame(maxWidth: .infinity)
            }
            .disabled(work != nil)
            .background(Color(uiColor: .systemGroupedBackground))
            .safeAreaInset(edge: .bottom) {
                Button {
                    process {
                        let copies = try await vaultWork { try source.copies(masks: boxes) }
                        try Task.checkCancellation()
                        rendered = copies
                    }
                } label: {
                    Label(String(format: String(localized: "mask.review"), boxes.count), systemImage: "eye")
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.vaultAccent)
                .disabled(work != nil)
                .accessibilityIdentifier("mask.review")
                .accessibilityValue(String(boxes.count))
                .padding().background(.regularMaterial)
            }
        }
    }

    private func review(_ image: UIImage, _ copy: PhotoPrivacy.Copy) -> some View {
        let narrow = verticalSize == .compact
        let layout = narrow ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            PrivacyZoom(image: image)
                .id(copy.id)
                .accessibilityLabel(String(localized: "mask.preview"))
                .accessibilityIdentifier("mask.result")
            ViewThatFits(in: .vertical) {
                controls(image, copy).fixedSize(horizontal: false, vertical: true)
                ScrollView { controls(image, copy) }.frame(maxHeight: narrow ? nil : 260)
            }
            .frame(maxWidth: narrow ? 305 : 650)
        }
    }

    private func controls(_ image: UIImage, _ copy: PhotoPrivacy.Copy) -> some View {
        VStack(spacing: 10) {
            Picker(String(localized: "mask.format"), selection: $format) {
                ForEach(rendered) { item in
                    let size = ByteCountFormatter.string(fromByteCount: Int64(item.data.count), countStyle: .file)
                    Text(verbatim: item.id.rawValue + " · " + size).tag(item.id)
                }
            }
            .pickerStyle(.segmented)
            .disabled(work != nil)
            .accessibilityIdentifier("mask.format")
            let size = ByteCountFormatter.string(fromByteCount: photo.fileSize, countStyle: .file)
            Text(String(format: String(localized: "mask.dimensions"), Int(image.size.width), Int(image.size.height), size))
                .font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("mask.size")
                .accessibilityValue(copy.id.rawValue)
            Text(String(localized: "mask.verify")).font(.callout)
                .foregroundStyle(.secondary).frame(maxWidth: 640, alignment: .leading)
            HStack {
                Button(String(localized: "mask.edit")) { rendered = [] }
                    .accessibilityIdentifier("mask.edit")
                Spacer()
                Button { send(copy) } label: {
                    Label(String(localized: "mask.share"), systemImage: "square.and.arrow.up")
                        .frame(minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("mask.share")
            }
            .disabled(work != nil)
            .tint(Color.vaultAccent)
        }
        .padding(.horizontal).padding(.vertical, 12)
    }

    private func start() {
        guard source == nil, work == nil, allowed else { return }
        failed = false
        process {
            guard let key = auth.sessionPassword, !key.isEmpty else { throw ExportError.invalidPassword }
            let item = try PhotoPrivacy.Source(photo)
            let preview = try await vaultWork {
                try PhotoPrivacy.load(item.read(password: key), live: item.live)
            }
            try Task.checkCancellation()
            source = preview
        }
    }

    private func send(_ copy: PhotoPrivacy.Copy) {
        guard copy.id == format, output == nil, allowed else { return }
        process {
            let folder = ExportService.reserveDirectory()
            do {
                let file = try await vaultWork { try copy.save(to: folder) }
                try Task.checkCancellation()
                guard allowed else { throw CancellationError() }
                output = file
                sharing = true
            } catch {
                ExportService.discardDirectory(folder)
                throw error
            }
        }
    }

    private func process(_ run: @escaping @MainActor () async throws -> Void) {
        guard allowed, work == nil else { return }
        let id = UUID(), generation = auth.presentationGeneration
        request = id
        work = Task { @MainActor in
            defer { if request == id { work = nil } }
            do {
                try Task.checkCancellation()
                try await run()
                guard id == request else { return }
                if !allowed || !auth.canPresentSensitiveResult(generation) { reset() }
            } catch {
                guard id == request, !Task.isCancelled, auth.canPresentSensitiveResult(generation) else { return }
                source = nil
                rendered = []
                failed = true
            }
        }
    }

    private func discard() {
        if let output { ExportService.shared.cleanupExportedFiles([output]) }
        output = nil
    }

    private func close() {
        reset()
        dismiss()
    }

    private func reset() {
        request = UUID()
        work?.cancel()
        work = nil
        sharing = false
        discard()
        source = nil
        manual.removeAll()
        rendered = []
        format = .png
    }
}

private extension PhotoPrivacy.Group {
    var title: String {
        switch self {
        case .faces: String(localized: "mask.faces")
        case .text: String(localized: "mask.text")
        case .codes: String(localized: "mask.codes")
        }
    }

    var symbol: String {
        switch self {
        case .faces: "person.crop.square"
        case .text: "textformat"
        case .codes: "qrcode"
        }
    }
}
