/*@ai:risk=3|deps=ExportService,MediaItem|lines=400*/
//
//  BatchExportView.swift
//  ZeroNet-Space
//
//  批量导出视图
//  选择文件并导出到系统分享界面
//

import SwiftData
import SwiftUI

struct BatchExportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject var authViewModel: AuthenticationViewModel
    @ObservedObject private var guest = GuestModeManager.shared

    @Query private var storedItems: [MediaItem]
    private let visibleItemIDs: Set<UUID>

    init(visibleItemIDs: Set<UUID>, initialSelection: Set<UUID> = []) {
        self.visibleItemIDs = visibleItemIDs
        _selectedItems = State(initialValue: initialSelection.intersection(visibleItemIDs))
    }

    private var allItems: [MediaItem] {
        guard guest.canShare, authViewModel.isAuthenticated, GuestWorkspace.permits(modelContext.container) else { return [] }
        return storedItems.filter { visibleItemIDs.contains($0.id) }
    }

    @State private var selectedItems: Set<UUID>
    @State private var isExporting: Bool = false
    @State private var showShareSheet: Bool = false
    @State private var exportedURLs: [URL] = []
    @State private var exportRequestID = UUID()
    @State private var errorMessage: String?
    @State private var showError: Bool = false
    @State private var exportTotalCount: Int = 0
    @State private var exportedCount: Int = 0
    @State private var exportStatusText: String = ""

    private let exportService = ExportService.shared

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isExporting {
                    exportingView
                } else {
                    selectionView
                }
            }
            .navigationTitle(String(localized: "export.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.cancel")) {
                        if isExporting {
                            cancelExportOperation()
                        } else {
                            dismiss()
                        }
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.export")) {
                        startExport()
                    }
                    .disabled(selectedItems.isEmpty || isExporting)
                    .accessibilityIdentifier("batchExport.confirm")
                }
            }
            .tint(.vaultAccent)
            .onChange(of: allItems.map(\.id), initial: true) { _, ids in
                selectedItems.formIntersection(ids)
            }
            .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in
                revokeAccess()
            }
            .onChange(of: guest.canShare) { _, allowed in
                if !allowed { revokeAccess() }
            }
            .onDisappear {
                if isExporting { cancelExportOperation() }
            }
            .sheet(isPresented: $showShareSheet, onDismiss: clearShare) {
                if guest.canShare { ShareSheet(items: exportedURLs) }
            }
            .alert(String(localized: "export.failed"), isPresented: $showError) {
                Button(String(localized: "common.ok"), role: .cancel) {}
            } message: {
                if let error = errorMessage {
                    Text(error)
                }
            }
        }
    }

    // MARK: - Selection View

    private var selectionView: some View {
        VStack(spacing: 0) {
            // 选择统计
            HStack {
                Text(String(format: String(localized: "export.selectedCount"), selectedItems.count))
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                Spacer()

                if !selectedItems.isEmpty && selectedItems.count < allItems.count {
                    Button {
                        selectedItems.removeAll()
                    } label: {
                        Text(String(localized: "export.clear"))
                            .font(.subheadline)
                    }
                }

                Button {
                    selectAll()
                } label: {
                    Text(
                        selectedItems.count == allItems.count
                            ? String(localized: "export.deselectAll")
                            : String(localized: "common.selectAll")
                    )
                    .font(.subheadline)
                }
                .disabled(allItems.isEmpty)
            }
            .padding()
            .background(Color(.systemGroupedBackground))

            if guest.isOwnerMode, !selectedItems.isEmpty {
                NavigationLink {
                    GuestOwnerGate(hint: String(localized: "protection.verify")) { _ in
                        ShareSelectionView(allowed: selectedItems)
                    }
                    .navigationTitle(String(localized: "packet.title"))
                } label: {
                    Label(String(localized: "packet.title"), systemImage: "lock.doc")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityIdentifier("batchExport.encrypted")
            }

            Divider()

            // 文件列表
            if allItems.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(allItems) { item in
                            ExportItemRow(
                                item: item,
                                isSelected: selectedItems.contains(item.id)
                            ) {
                                toggleSelection(item)
                            }

                            Divider()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Exporting View

    private var exportingView: some View {
        VStack(spacing: 24) {
            Spacer()

            // 进度指示器
            ProgressView(value: exportProgressValue, total: 1.0) {
                Text(
                    exportStatusText.isEmpty
                        ? String(localized: "filePreview.exporting") : exportStatusText
                )
                .font(.headline)
            } currentValueLabel: {
                Text("\(Int(exportProgressValue * 100))%")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .progressViewStyle(.linear)
            .frame(maxWidth: 300)

            Text(String(localized: "export.decrypting"))
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            Spacer()
        }
        .padding()
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "tray")
                .font(.system(size: 60))
                .foregroundColor(.secondary)

            Text(String(localized: "export.empty.title"))
                .font(.title3)
                .fontWeight(.medium)

            Text(String(localized: "export.empty.subtitle"))
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private func toggleSelection(_ item: MediaItem) {
        if selectedItems.contains(item.id) {
            selectedItems.remove(item.id)
        } else {
            selectedItems.insert(item.id)
        }
    }

    private func selectAll() {
        if selectedItems.count == allItems.count {
            selectedItems.removeAll()
        } else {
            selectedItems = Set(allItems.map { $0.id })
        }
    }

    private func startExport() {
        guard !selectedItems.isEmpty else { return }

        // 获取选中的媒体项
        let itemsToExport = allItems.filter { selectedItems.contains($0.id) }

        let generation = authViewModel.presentationGeneration
        guard guest.canShare, !itemsToExport.isEmpty, authViewModel.canPresentSensitiveResult(generation) else { return }

        // 开始导出
        isExporting = true
        exportTotalCount = itemsToExport.count
        exportedCount = 0
        exportStatusText =
            exportTotalCount > 0
            ? String(
                format: String(localized: "export.decryptingProgress"),
                1,
                exportTotalCount)
            : ""

        // 获取当前密码
        guard let password = authViewModel.sessionPassword else {
            errorMessage = String(localized: "export.error.noPassword")
            showError = true
            isExporting = false
            return
        }

        // 执行导出
        let requestID = UUID()
        exportRequestID = requestID
        exportService.exportItems(
            itemsToExport,
            password: password,
            progressHandler: { processed, total in
                DispatchQueue.main.async {
                    guard guest.canShare, authViewModel.canPresentSensitiveResult(generation) && exportRequestID == requestID else { return }
                    self.exportedCount = processed
                    if processed < total {
                        self.exportStatusText = String(
                            format: String(localized: "export.decryptingProgress"),
                            processed + 1,
                            total)
                    } else {
                        self.exportStatusText = String(localized: "export.preparingShare")
                    }
                }
            }
        ) { result in
            guard guest.canShare, authViewModel.canPresentSensitiveResult(generation) && exportRequestID == requestID else {
                if case .success(let urls) = result { exportService.cleanupExportedFiles(urls) }
                return
            }
            switch result {
            case .success(let urls):
                exportedURLs = urls
                exportedCount = exportTotalCount

                isExporting = false
                showShareSheet = true

            case .failure(let error):
                isExporting = false
                exportedCount = 0
                exportTotalCount = 0
                exportStatusText = ""
                if case .cancelled = error { return }
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }

    private var exportProgressValue: Double {
        guard exportTotalCount > 0 else { return 0 }
        return Double(exportedCount) / Double(exportTotalCount)
    }
}

extension BatchExportView {
    private func revokeAccess() {
        if isExporting { cancelExportOperation() }
        showShareSheet = false
        clearShare()
        dismiss()
    }

    private func clearShare() {
        exportService.cleanupExportedFiles(exportedURLs)
        exportedURLs.removeAll()
    }

    private func cancelExportOperation() {
        exportRequestID = UUID()
        exportService.cancelCurrentExport()
        exportStatusText = ""
        exportedCount = 0
        exportTotalCount = 0
        isExporting = false
    }
}

// MARK: - Export Item Row

struct ExportItemRow: View {
    let item: MediaItem
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                // 选择标记
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(isSelected ? .vaultAccent : .secondary)

                // 文件图标
                Image(systemName: item.type.iconName)
                    .font(.title2)
                    .foregroundColor(.vaultAccent)
                    .frame(width: 40)

                // 文件信息
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.fullFileName)
                        .font(.body)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    HStack {
                        Text(item.type.displayName)
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Text("•")
                            .foregroundColor(.secondary)

                        Text(item.formattedFileSize)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()
            }
            .padding()
            .background(isSelected ? Color.vaultAccent.opacity(0.1) : Color.clear)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("batchExport.item." + item.type.rawValue)
    }
}

// MARK: - Share Sheet

struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        ExportService.createShareController(for: items)
    }

    final class Coordinator {
        var urls: [URL] = []
    }
    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.urls = items
        return coordinator
    }
    static func dismantleUIViewController(_ uiViewController: UIActivityViewController, coordinator: Coordinator) {
        ExportService.shared.cleanupExportedFiles(coordinator.urls)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {
        // No update needed
    }
}

#Preview {
    BatchExportView(visibleItemIDs: [])
        .modelContainer(for: MediaItem.self, inMemory: true)
        .environmentObject(AuthenticationViewModel())
}
