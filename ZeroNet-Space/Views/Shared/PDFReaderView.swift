import PDFKit
import SwiftUI

struct PDFReaderView: View {
    private enum Source: Hashable, Sendable {
        case data(Data)
        case url(URL)

        nonisolated func open() -> PDFDocument? {
            switch self {
            case .data(let data): PDFDocument(data: data)
            case .url(let url): PDFDocument(url: url)
            }
        }
    }

    private enum LoadState {
        case loading
        case ready(PDFDocument)
        case invalid
        case locked
    }

    private let source: Source
    private let initialPage: Int
    private let onShare: (() -> Void)?
    @State private var state: LoadState = .loading
    @StateObject private var navigation = PDFPageNavigation()
    @State private var showingJump = false

    init(data: Data, onShare: (() -> Void)? = nil, showsTopControls: Bool = true, initialPage: Int = 1) {
        self.initialPage = initialPage
        source = .data(data)
        self.onShare = showsTopControls ? onShare : nil
    }

    init(url: URL, onShare: (() -> Void)? = nil) {
        initialPage = 1
        source = .url(url)
        self.onShare = onShare
    }

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView()
            case .invalid:
                ContentUnavailableView(String(localized: "pdfReader.invalid"), systemImage: "doc")
                    .accessibilityIdentifier("pdf.invalid")
            case .locked:
                ContentUnavailableView(String(localized: "pdfReader.locked"), systemImage: "lock.doc")
                    .accessibilityIdentifier("pdf.locked")
            case .ready(let document):
                VStack(spacing: 0) {
                    PDFCanvas(document: document, navigation: navigation, initialPage: initialPage)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    controls(pageCount: document.pageCount)
                }
                .sheet(isPresented: $showingJump) {
                    PDFPageEntry(pageCount: document.pageCount) { page in
                        navigation.go(to: page - 1)
                    }
                }
            }
        }
        .task(id: source) {
            state = .loading
            showingJump = false
            let document = await Task.detached(priority: .userInitiated) { [source] in source.open() }.value
            guard !Task.isCancelled else { return }
            if let document, document.isLocked {
                state = .locked
            } else if let document, document.pageCount > 0 {
                state = .ready(document)
            } else {
                state = .invalid
            }
        }
    }

    private func controls(pageCount: Int) -> some View {
        HStack(spacing: 8) {
            PDFPagingButton(symbol: "chevron.backward", label: String(localized: "pdfReader.previous"),
                            identifier: "pdf.previous") {
                navigation.go(to: navigation.index - 1)
            }
            .frame(width: 44, height: 44)
            .disabled(navigation.index == 0)

            Button { showingJump = true } label: {
                Text(verbatim: "\(navigation.index + 1) / \(pageCount)")
                    .monospacedDigit().frame(minHeight: 44)
            }
            .accessibilityHint(String(localized: "pdfReader.goToPage"))
            .accessibilityIdentifier("pdf.pageIndicator")
            .disabled(pageCount == 1)

            PDFPagingButton(symbol: "chevron.forward", label: String(localized: "pdfReader.next"),
                            identifier: "pdf.next") {
                navigation.go(to: navigation.index + 1)
            }
            .frame(width: 44, height: 44)
            .disabled(navigation.index >= pageCount - 1)

            Spacer(minLength: 0)
            Button { navigation.view?.fitWidth() } label: {
                Image(systemName: "arrow.left.and.right").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(String(localized: "pdfReader.fitWidth"))
            .accessibilityIdentifier("pdf.fitWidth")
            if GuestModeManager.shared.canShare, let onShare {
                Button(action: onShare) {
                    Image(systemName: "square.and.arrow.up").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(String(localized: "common.share"))
            }
        }
        .padding(.horizontal, 8)
        .background(.bar)
    }

    static func pageNumber(from input: String, pageCount: Int) -> Int? {
        let digits = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !digits.isEmpty, digits.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) else { return nil }
        let normalized = digits.compactMap(\.wholeNumberValue).map(String.init).joined()
        guard let page = Int(normalized), page > 0, page <= pageCount else { return nil }
        return page
    }
}

// UIControl sends one touchUpInside per tap, including rapid consecutive taps on iPad.
private struct PDFPagingButton: UIViewRepresentable {
    let symbol: String
    let label: String
    let identifier: String
    let action: () -> Void

    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func activate() { action() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.addTarget(context.coordinator, action: #selector(Coordinator.activate), for: .touchUpInside)
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        button.isEnabled = context.environment.isEnabled
        context.coordinator.action = action
    }
}

private struct PDFPageEntry: View {
    let pageCount: Int
    let jump: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var input = ""

    private var page: Int? { PDFReaderView.pageNumber(from: input, pageCount: pageCount) }

    var body: some View {
        NavigationStack {
            Form {
                TextField("1–\(pageCount)", text: $input)
                    .accessibilityLabel(String(localized: "pdfReader.goToPage"))
                    .accessibilityIdentifier("pdf.jumpField")
                    // iPad's floating number pad can intercept the sheet's
                    // Done and Cancel actions. Keep digits on the main keyboard.
                    .keyboardType(UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .numberPad)
                    .submitLabel(.done)
                    .focused($focused)
                    .onSubmit(confirm)
            }
            .navigationTitle(String(localized: "pdfReader.goToPage"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.cancel")) { dismiss() }
                        .accessibilityIdentifier("pdf.jumpCancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.done"), action: confirm)
                        .disabled(page == nil).accessibilityIdentifier("pdf.jumpConfirm")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { focused = true }
    }

    private func confirm() {
        guard let page else { return }
        jump(page)
        dismiss()
    }
}

private final class PDFPageNavigation: NSObject, ObservableObject {
    @Published private(set) var index = 0
    weak var view: ReadingPDFView?

    func go(to index: Int) {
        guard let view, let document = view.document, index >= 0, index < document.pageCount,
              let page = document.page(at: index) else { return }
        self.index = index
        UIView.performWithoutAnimation { view.go(to: page) }
    }

    @objc func pageChanged() {
        // A layout pass can change PDFKit's current page. Read its latest position
        // after layout without treating the observation as another navigation request.
        DispatchQueue.main.async { [weak self] in
            guard let self, let view, let document = view.document, let page = view.currentPage else { return }
            let current = document.index(for: page)
            if current < document.pageCount, current != index { index = current }
        }
    }
}

private final class ReadingPDFView: PDFView {
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        GuestModeManager.shared.canShare && super.canPerformAction(action, withSender: sender)
    }

    private var lastWidth: CGFloat = 0
    private var fittedScale: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, abs(lastWidth - bounds.width) > 0.5 else { return }
        let zoom = fittedScale > 0 ? scaleFactor / fittedScale : 1
        fitWidth(relativeZoom: zoom)
    }

    struct ReadingPosition {
        let page: PDFPage
        let point: CGPoint?
    }

    var readingPosition: ReadingPosition? {
        guard let page = currentPage else { return nil }
        let destination = currentDestination
        return ReadingPosition(page: page, point: destination?.page === page ? destination?.point : nil)
    }

    func restore(_ position: ReadingPosition) {
        guard position.page.document === document else { return }
        if let point = position.point, position.page.bounds(for: displayBox).contains(point) {
            go(to: PDFDestination(page: position.page, at: point))
            if currentPage !== position.page { go(to: position.page) }
        } else {
            go(to: position.page)
        }
    }

    func fitWidth(relativeZoom: CGFloat = 1) {
        let isFirstLayout = fittedScale == 0
        guard bounds.width > 0, bounds.height > 0, let first = document?.page(at: 0) else { return }
        let page = isFirstLayout ? first : (currentPage ?? first)
        let rect = convert(page.bounds(for: displayBox), from: page)
        guard rect.width > 0, scaleFactor > 0 else { return }
        let margins = pageBreakMargins
        let availableWidth = max(1, bounds.width - margins.left - margins.right)
        let fit = availableWidth * scaleFactor / rect.width
        guard fit.isFinite, fit > 0 else { return }
        let position = isFirstLayout ? ReadingPosition(page: first, point: nil) : readingPosition
        lastWidth = bounds.width
        fittedScale = fit
        minScaleFactor = min(fit, 0.25)
        maxScaleFactor = max(fit * 5, 4)
        scaleFactor = min(maxScaleFactor, max(minScaleFactor, fit * relativeZoom))
        if let position { restore(position) }
    }
}

private final class ReadingPDFController: UIViewController {
    let pdfView = ReadingPDFView()

    private var openedDocument: PDFDocument?
    var initialPage = 1

    override func loadView() { view = pdfView }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // On presentation PDFKit has gone through provisional sizes. Establish the
        // initial position once, after the reader has its onscreen dimensions.
        if let document = pdfView.document, document !== openedDocument, let first = document.page(at: min(max(1, initialPage), document.pageCount) - 1) {
            openedDocument = document
            pdfView.layoutIfNeeded()
            pdfView.go(to: first)
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        // PDFKit can change its current page as soon as UIKit changes the bounds.
        // Capture the location before layout and restore after the final rotation layout.
        let position = pdfView.readingPosition
        super.viewWillTransition(to: size, with: coordinator)
        guard let position else { return }
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let view = self?.pdfView else { return }
            view.layoutIfNeeded()
            view.restore(position)
        }
    }
}

private struct PDFCanvas: UIViewControllerRepresentable {
    let document: PDFDocument
    let navigation: PDFPageNavigation
    let initialPage: Int

    func makeCoordinator() -> PDFPageNavigation { navigation }

    func makeUIViewController(context: Context) -> ReadingPDFController {
        let controller = ReadingPDFController()
        controller.initialPage = initialPage
        let view = controller.pdfView
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .secondarySystemBackground
        navigation.view = view
        NotificationCenter.default.addObserver(navigation, selector: #selector(PDFPageNavigation.pageChanged),
                                               name: .PDFViewPageChanged, object: view)
        view.document = document
        navigation.pageChanged()
        return controller
    }

    func updateUIViewController(_ controller: ReadingPDFController, context: Context) {
        let view = controller.pdfView
        if view.document !== document {
            view.document = document
            view.fitWidth()
            navigation.pageChanged()
        }
    }

    static func dismantleUIViewController(_ controller: ReadingPDFController, coordinator: PDFPageNavigation) {
        let view = controller.pdfView
        NotificationCenter.default.removeObserver(coordinator, name: .PDFViewPageChanged, object: view)
        if coordinator.view === view { coordinator.view = nil }
        view.document = nil
    }
}
