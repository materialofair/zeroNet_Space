//
//  FilePreviewView.swift
//  ZeroNet-Space
//
//  文件预览视图
//  支持 PDF、文本等多种文件格式预览
//

import SwiftUI

struct FilePreviewView: View {

    // MARK: - Properties

    let file: MediaItem

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var authViewModel: AuthenticationViewModel
    @ObservedObject private var guest = GuestModeManager.shared
    @State private var isLoading: Bool = false
    @State private var isExporting: Bool = false
    @State private var fileContent: String?
    @State private var loadError: String?
    @State private var exportedURLs: [URL] = []
    @State private var exportRequestID = UUID()
    @State private var showShareSheet = false
    @State private var exportError: String?
    @State private var showAlert = false
    @State private var confirmDelete = false
    @State private var pendingOperation: GuestDeletion?

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGroupedBackground)
                    .ignoresSafeArea()

                previewContent
            }
            .navigationTitle(file.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(String(localized: "common.close")) {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        if guest.canShare {
                            Button {
                                shareFile()
                            } label: {
                                Label(
                                    String(localized: "common.share"),
                                    systemImage: "square.and.arrow.up")
                            }
                        }

                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label(String(localized: "common.delete"), systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .onAppear(perform: loadFileContentIfNeeded)
        .guestDeletionConfirmation($pendingOperation)
        .alert(String(localized: "media.delete.title"), isPresented: $confirmDelete) {
            Button(String(localized: "common.delete"), role: .destructive) {
                pendingOperation = GuestDeletion(ids: [file.id]) { dismiss() }
            }
            Button(String(localized: "common.cancel"), role: .cancel) {}
        } message: {
            Text(GuestDeletion.message(String(localized: "media.delete.confirmation")))
        }
        .alert(String(localized: "filePreview.alert.title"), isPresented: $showAlert) {
            Button(String(localized: "common.ok"), role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
            exportRequestID = UUID()
            showShareSheet = false
            ExportService.shared.cleanupExportedFiles(exportedURLs)
            exportedURLs.removeAll()
        }
        .onDisappear { exportRequestID = UUID() }
        .sheet(
            isPresented: $showShareSheet,
            onDismiss: {
                ExportService.shared.cleanupExportedFiles(exportedURLs)
                exportedURLs.removeAll()
            }
        ) {
            if guest.canShare { ShareSheet(items: exportedURLs) }
        }
        .loadingOverlay(
            isShowing: isLoading || isExporting,
            message: isExporting
                ? String(localized: "filePreview.exporting")
                : String(localized: "filePreview.decrypting")
        )
    }

    // MARK: - Preview Content

    @ViewBuilder
    private var previewContent: some View {
        let ext = file.fileExtension.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))

        switch ext {
        case "pdf":
            ProtectedPDFReaderView(item: file).id(file.id)
        case "txt", "md":
            textPreview
        default:
            unsupportedPreview
        }
    }

    // MARK: - Text Preview

    private var textPreview: some View {
        ScrollView {
            if let error = loadError {
                Text(error)
                    .font(.body)
                    .foregroundColor(.secondary)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let content = fileContent {
                Text(content)
                    .font(.system(.body, design: .monospaced))
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if isLoading {
                ProgressView(String(localized: "filePreview.loading"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(String(localized: "filePreview.text.error"))
                    .foregroundColor(.secondary)
                    .padding()
            }
        }
        .background(Color(.systemBackground))
    }

    // MARK: - Unsupported Preview

    private var unsupportedPreview: some View {
        VStack(spacing: 20) {
            Image(systemName: "doc.questionmark")
                .font(.system(size: 60))
                .foregroundColor(.gray)

            Text(String(localized: "filePreview.unsupported"))
                .font(.headline)
                .foregroundColor(.secondary)

            Text(file.fileExtension.uppercased())
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.gray)
                .cornerRadius(8)

            if guest.canShare {
                Button {
                    shareFile()
                } label: {
                    Label(String(localized: "filePreview.export"), systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(Color.blue)
                        .cornerRadius(12)
                }
                .padding(.top)
            }
        }
    }

    // MARK: - Methods

    private func loadFileContentIfNeeded() {
        guard isTextFile, fileContent == nil, !isLoading else { return }
        guard let password = authViewModel.sessionPassword, !password.isEmpty else {
            loadError = String(localized: "filePreview.error.noPassword")
            showAlert = true
            return
        }

        isLoading = true
        loadError = nil

        let generation = authViewModel.presentationGeneration
        let files = FileStorageService.shared
        Task {
            do {
                guard authViewModel.canPresentSensitiveResult(generation), !Task.isCancelled else { return }
                let decryptedData = try await files.loadDecryptedDataAsync(
                    path: file.encryptedPath,
                    password: password,
                    preferredExtension: file.fileExtension
                )

                guard let text = String(data: decryptedData, encoding: .utf8) else {
                    throw NSError(
                        domain: "FilePreviewView",
                        code: -1,
                        userInfo: [
                            NSLocalizedDescriptionKey: String(
                                localized: "filePreview.error.parseText")
                        ]
                    )
                }

                await MainActor.run {
                    guard authViewModel.canPresentSensitiveResult(generation) else { return }
                    self.fileContent = text
                    self.isLoading = false
                }
            } catch {
                await MainActor.run {
                    guard authViewModel.canPresentSensitiveResult(generation) else { return }
                    self.loadError = String(
                        format: String(localized: "filePreview.error.decryptFailed"),
                        error.localizedDescription)
                    self.isLoading = false
                    self.showAlert = true
                }
            }
        }
    }

    private func shareFile() {
        guard guest.canShare, !isExporting else { return }
        guard let password = authViewModel.sessionPassword, !password.isEmpty else {
            exportError = String(localized: "filePreview.error.noPassword")
            return
        }

        isExporting = true
        exportError = nil

        let generation = authViewModel.presentationGeneration
        let requestID = UUID()
        exportRequestID = requestID
        ExportService.shared.exportItems([file], password: password) { result in
            guard guest.canShare, authViewModel.canPresentSensitiveResult(generation), exportRequestID == requestID else {
                if case .success(let urls) = result { ExportService.shared.cleanupExportedFiles(urls) }
                return
            }
            switch result {
            case .success(let urls):
                exportedURLs = urls
                showShareSheet = true
            case .failure(let error):
                exportError = error.localizedDescription
                showAlert = true
            }

            isExporting = false
        }
    }

    private var isTextFile: Bool {
        let ext = file.fileExtension.lowercased().trimmingCharacters(
            in: CharacterSet(charactersIn: "."))
        return ["txt", "md", "json", "csv", "log"].contains(ext)
    }

    private var alertMessage: String {
        if let exportError = exportError {
            return exportError
        }
        if let loadError = loadError {
            return loadError
        }
        return String(localized: "filePreview.error.generic")
    }
}

// MARK: - Preview

#Preview {
    let sampleFile = MediaItem(
        fileName: "sample.pdf",
        fileExtension: "pdf",
        fileSize: 512_000,
        type: .document,
        encryptedPath: "/path/to/file"
    )

    FilePreviewView(file: sampleFile)
        .environmentObject(AuthenticationViewModel())
}
