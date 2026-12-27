import SwiftUI
import UniformTypeIdentifiers

/// After the final gate, UIKit owns this immutable user-authorized snapshot.
/// Keeping its provider alive lets an already chosen activity finish after the vault locks.
/// No app-owned plaintext file is created, logged, or prematurely removed.
struct DiaryPDFShareSheet: UIViewControllerRepresentable {
    let makeProviders: () -> [NSItemProvider]
    let isAllowed: () -> Bool
    let finished: () -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        guard isAllowed() else {
            DispatchQueue.main.async { finished() }
            return UIViewController()
        }
        let configuration = UIActivityItemsConfiguration(itemProviders: makeProviders())
        let controller = UIActivityViewController(activityItemsConfiguration: configuration)
        controller.completionWithItemsHandler = { _, _, _, _ in
            Task { @MainActor in finished() }
        }
        return controller
    }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}

    static func provider(for item: DiaryPDFShareItem) -> NSItemProvider {
        provider(named: item.fileName, type: .pdf, data: item.data)
    }

    static func fileProviders(for document: DiaryDocument) -> [NSItemProvider] {
        let name = String(localized: "diary.pdf.fileName")
        let text = [document.title, document.plainText].filter { !$0.isEmpty }.joined(separator: "\n\n")
        var files: [NSItemProvider] = []
        if !text.isEmpty {
            files.append(provider(named: name + ".txt", type: .utf8PlainText, data: Data(text.utf8)))
        }
        // Preserve the exact JPEG bytes in the encrypted diary, including attachment order.
        for (index, photo) in document.runs.compactMap(\.photo).enumerated() {
            let suffix = String(format: "-%02d.jpg", index + 1)
            files.append(provider(named: name + suffix, type: .jpeg, data: photo.jpeg))
        }
        return files
    }

    private static func provider(named name: String, type: UTType, data: Data) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }
}
