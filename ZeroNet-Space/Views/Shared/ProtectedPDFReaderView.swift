import SwiftUI

extension MediaItem {
    var isPDFDocument: Bool {
        type == .document && fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .caseInsensitiveCompare("pdf") == .orderedSame
    }
}

struct ProtectedPDFReaderView: View {
    let item: MediaItem

    @EnvironmentObject private var authentication: AuthenticationViewModel
    @State private var temporaryURL: URL?
    @State private var errorMessage: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let temporaryURL {
                PDFReaderView(url: temporaryURL)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label(String(localized: "filePreview.error.title"), systemImage: "doc")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button(String(localized: "common.retry")) { attempt += 1 }
                }
            } else {
                ProgressView(String(localized: "filePreview.decrypting"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .task(id: attempt) { await open() }
        .onDisappear(perform: removeTemporaryFile)
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            removeTemporaryFile()
        }
    }

    private func open() async {
        let generation = authentication.presentationGeneration
        guard authentication.canPresentSensitiveResult(generation),
              let password = authentication.sessionPassword, !password.isEmpty else {
            errorMessage = String(localized: "filePreview.error.noPassword")
            return
        }

        errorMessage = nil
        do {
            let url = try await FileStorageService.shared.createDecryptedTempFileAsync(
                path: item.encryptedPath, password: password, preferredExtension: ".pdf"
            )
            guard !Task.isCancelled, authentication.canPresentSensitiveResult(generation) else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            temporaryURL = url
        } catch {
            guard !Task.isCancelled, authentication.canPresentSensitiveResult(generation) else { return }
            errorMessage = String(format: String(localized: "filePreview.error.decryptFailed"), error.localizedDescription)
        }
    }

    private func removeTemporaryFile() {
        if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
        temporaryURL = nil
    }
}
