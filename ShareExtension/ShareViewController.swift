import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// No database, Keychain group, login field or app-opening URL in this target.
final class ShareViewController: UIViewController {
    private var installed = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !installed, let context = extensionContext else { return }
        installed = true
        let items = context.inputItems.compactMap { $0 as? NSExtensionItem }
        let providers = items.flatMap { $0.attachments ?? [] }
        let form = ShareRequest(providers: providers) { [weak self] accepted in
            guard let context = self?.extensionContext else { return }
            if accepted {
                context.completeRequest(returningItems: nil)
            } else {
                context.cancelRequest(withError: CocoaError(.userCancelled))
            }
        }
        let controller = UIHostingController(rootView: form)
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(controller.view)
        controller.didMove(toParent: self)
    }
}

private struct ShareRequest: View {
    let providers: [NSItemProvider]
    let finish: (Bool) -> Void
    @State private var task: Task<Void, Never>?
    @State private var completed = 0
    @State private var message: String?
    @State private var sent = false
    @State private var ready = false
    @State private var committing = false
    private let accent = Color(red: 0.04, green: 0.49, blue: 0.47)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Image(systemName: sent ? "checkmark.seal.fill" : "lock.doc.fill")
                        .font(.system(size: 46, weight: .medium)).foregroundStyle(accent)
                        .padding(.top, 14)
                    Text(sent ? String(localized: "receive.sent") : String(localized: "inbox.title"))
                        .font(.title2.bold())
                    if let message {
                        Text(message).font(.body).accessibilityIdentifier("receive.message")
                    } else if sent {
                        Text(String(localized: "receive.next")).accessibilityIdentifier("receive.success")
                    } else if ready {
                        Text(String(format: String(localized: "receive.count"), providers.count))
                            .font(.headline)
                        Text(String(localized: "receive.explain"))
                        Text(String(localized: "receive.motion")).font(.footnote).foregroundStyle(.secondary)
                        if task != nil {
                            ProgressView(value: Double(completed), total: Double(providers.count))
                        } else {
                            Button { receive() } label: {
                                Label(String(localized: "receive.accept"), systemImage: "tray.and.arrow.down")
                                    .font(.headline).padding(.vertical, 7).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("receive.accept")
                        }
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: 480, alignment: .leading)
                .padding(24)
            }
            .navigationTitle("SealedPocket")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(sent ? String(localized: "receive.done") : String(localized: "receive.cancel")) {
                        task?.cancel()
                        finish(sent)
                    }
                    .disabled(committing)
                    .accessibilityIdentifier("receive.close")
                }
            }
        }
        .tint(accent)
        .onAppear {
            do {
                guard (1...ShareInbox.batchLimit).contains(providers.count) else { throw InboxFailure.overLimit }
                guard try ShareInbox.system().receiver() != nil else { throw InboxFailure.disabled }
                ready = true
            } catch { message = Self.description(error) }
        }
        .onDisappear { if !committing { task?.cancel() } }
    }

    private static func description(_ error: Error) -> String {
        (error as? InboxFailure)?.localizedDescription ?? String(localized: "receive.failed")
    }

    private func receive() {
        guard ready, task == nil else { return }
        task = Task { @MainActor in
            defer { task = nil; committing = false }
            do {
                let inbox = try ShareInbox.system()
                let batch = try inbox.begin()
                defer { if !sent { inbox.abandon(batch) } }
                for provider in providers {
                    try Task.checkCancellation()
                    try await SharedAttachment.copy(provider, to: batch)
                    completed += 1
                }
                try Task.checkCancellation()
                committing = true
                let count = providers.count
                try await Task.detached(priority: .userInitiated) {
                    try inbox.publish(batch, expected: count)
                }.value
                sent = true
            } catch {
                if !Task.isCancelled { message = Self.description(error) }
            }
        }
    }
}

private nonisolated enum SharedAttachment {
    /// File representations can vanish as soon as the provider callback returns.
    /// Seal the bytes during that callback instead of copying them into the group.
    static func copy(_ provider: NSItemProvider, to batch: ShareInbox.Batch) async throws {
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init).filter {
            $0.conforms(to: .data) && !$0.conforms(to: .url) && !$0.conforms(to: .directory)
        }
        let primary = types.first(where: {
            $0.conforms(to: .image) || $0.conforms(to: .audiovisualContent) || $0.conforms(to: .pdf)
        }) ?? types.first(where: { $0.preferredFilenameExtension != nil }) ?? types.first
        guard let type = primary else { throw InboxFailure.unsupported }
        let suggested = provider.suggestedName
        let progress = Progress(totalUnitCount: 1)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let load = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                    do {
                        guard !progress.isCancelled else { throw CancellationError() }
                        guard error == nil, let url, url.isFileURL else { throw InboxFailure.unsupported }
                        let name = displayName(url, type: type, suggested: suggested)
                        try batch.add(file: url, name: name) { progress.isCancelled }
                        continuation.resume()
                    } catch { continuation.resume(throwing: error) }
                }
                progress.addChild(load, withPendingUnitCount: 1)
            }
        } onCancel: { progress.cancel() }
    }

    private static func displayName(_ url: URL, type: UTType, suggested: String?) -> String {
        let invalid = CharacterSet.controlCharacters.union(.illegalCharacters).union(CharacterSet(charactersIn: "/\\:"))
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
        let raw = (suggested?.isEmpty == false ? suggested : nil) ?? url.lastPathComponent
        let name = raw.components(separatedBy: invalid).joined(separator: "_").trimmingCharacters(in: trim)
        let suffix = (name as NSString).pathExtension
        let ext = [suffix, url.pathExtension, type.preferredFilenameExtension ?? ""].first {
            !$0.isEmpty && $0.utf8.count < 20 && $0.rangeOfCharacter(from: invalid) == nil
                && UTType(filenameExtension: $0)?.conforms(to: type) == true
        } ?? type.preferredFilenameExtension ?? "bin"
        var stem = (name as NSString).deletingPathExtension.trimmingCharacters(in: trim)
        while stem.utf8.count > 216 { stem.removeLast() }
        return (stem.isEmpty ? "Import" : stem) + "." + ext
    }
}
