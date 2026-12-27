
import SwiftUI

struct ReferencePhotoPicker: View {
    let photos: [MediaItem]
    let select: (MediaItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 16) {
                    ForEach(photos.filter { filter.isEmpty || $0.fullFileName.localizedStandardContains(filter) },
                            id: \.id) { item in
                        Button { select(item) } label: {
                            VStack(spacing: 6) {
                                SearchPhotoThumbnail(item: item, size: 100)
                                Text(item.fullFileName).font(.caption).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("visual.anchor." + item.id.uuidString)
                    }
                }
                .padding()
            }
            .searchable(text: $filter)
            .navigationTitle(String(localized: "visual.compare"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.cancel")) { dismiss() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in dismiss() }
        }
    }
}

struct SearchPhotoThumbnail: View {
    let item: MediaItem
    let size: CGFloat
    @State private var image: UIImage?
    @EnvironmentObject private var auth: AuthenticationViewModel

    var body: some View {
        ZStack {
            Color.vaultAccent.opacity(0.1)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
        .task(id: item.id) {
            image = nil
            let session = auth.presentationGeneration
            guard auth.canPresentSensitiveResult(session), let data = item.thumbnailData,
                  let key = auth.sessionPassword else { return }
            let decoded = await ThumbnailImageLoader.shared.storedImage(for: item.id, data: data, password: key)
            guard !Task.isCancelled, auth.canPresentSensitiveResult(session) else { return }
            image = decoded
        }
        .onReceive(NotificationCenter.default.publisher(for: .vaultWillLock)) { _ in image = nil }
    }
}
