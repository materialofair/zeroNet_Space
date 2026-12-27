import SwiftUI

struct PrivacyCanvas: View {
    let image: CGImage
    let masks: [CGRect]
    let add: (CGRect) -> Void
    @GestureState private var draft: CGRect?

    var body: some View {
        Image(decorative: image, scale: 1)
            .resizable().scaledToFit()
            .overlay {
                GeometryReader { proxy in
                    let size = proxy.size
                    ZStack(alignment: .topLeading) {
                        Color.clear
                        ForEach(masks.indices, id: \.self) { i in
                            mask(masks[i], size, draft: false)
                        }
                        if let draft { mask(draft, size, draft: true) }
                    }
                    .contentShape(Rectangle())
                    .highPriorityGesture(DragGesture(minimumDistance: 0)
                        .updating($draft) { value, state, _ in
                            state = PhotoPrivacy.stroke(from: value.startLocation, to: value.location, size: size)
                        }
                        .onEnded { value in
                            if let box = PhotoPrivacy.stroke(from: value.startLocation, to: value.location, size: size) {
                                add(box)
                            }
                        })
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "mask.drag"))
            .accessibilityIdentifier("mask.canvas")
    }

    private func mask(_ box: CGRect, _ size: CGSize, draft: Bool) -> some View {
        Rectangle().fill(.black)
            .overlay { if draft { Rectangle().strokeBorder(.white, style: StrokeStyle(lineWidth: 2, dash: [5, 4])) } }
            .frame(width: box.width * size.width, height: box.height * size.height)
            .offset(x: box.minX * size.width, y: box.minY * size.height)
            .allowsHitTesting(false)
    }
}

/// Review only the flattened export. Pinching cannot uncover the source.
struct PrivacyZoom: UIViewRepresentable {
    let image: UIImage

    final class Viewer: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()
        private var lastSize: CGSize = .zero

        init(_ image: UIImage) {
            super.init(frame: .zero)
            delegate = self
            backgroundColor = .black
            picture.image = image
            picture.contentMode = .scaleAspectFit
            picture.frame = CGRect(origin: .zero, size: image.size)
            addSubview(picture)
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            accessibilityIdentifier = "mask.result"
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let image = picture.image, bounds.size != lastSize, bounds.width > 0, bounds.height > 0 else { return }
            lastSize = bounds.size
            let fit = min(bounds.width / image.size.width, bounds.height / image.size.height)
            minimumZoomScale = fit
            maximumZoomScale = max(fit * 5, 1)
            zoomScale = fit
            centerPicture()
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPicture() }

        private func centerPicture() {
            picture.center = CGPoint(x: max(bounds.width, picture.frame.width) / 2,
                                     y: max(bounds.height, picture.frame.height) / 2)
        }
    }

    func makeUIView(context: Context) -> Viewer { Viewer(image) }
    func updateUIView(_ view: Viewer, context: Context) {}
}
