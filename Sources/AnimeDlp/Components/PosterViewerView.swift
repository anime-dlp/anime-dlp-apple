import SwiftUI

struct PosterViewerView: View {
    let image: PlatformImage
    let title: String

    @Environment(\.dismiss) private var dismiss

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var shareButtonFrame: CGRect = .zero

    private let minScale: CGFloat = 1.0
    private let maxScale: CGFloat = 4.0

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
                .onTapGesture {
                    if scale <= 1.01 {
                        dismiss()
                    }
                }

            Image(platformImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .scaleEffect(scale)
                .offset(offset)
                .padding(16)
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        if scale > 1.01 {
                            resetZoom()
                        } else {
                            scale = 2.5
                            lastScale = 2.5
                        }
                    }
                }
                .gesture(magnificationGesture)
                .simultaneousGesture(panGesture)
        }
        .overlay(alignment: .top) {
            topBar
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 720, minHeight: 660, idealHeight: 820)
        #endif
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer()

            Button {
                PlatformShare.share(items: [image], sourceRect: shareButtonFrame)
            } label: {
                Label("Поделиться", systemImage: "square.and.arrow.up")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
            }
            .buttonStyle(.plain)
            .contentShape(.capsule)
            .glassEffect(.regular.tint(.white.opacity(0.14)).interactive(), in: .capsule)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                shareButtonFrame = frame
            }
            .help("Поделиться постером")

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .contentShape(.circle)
            .glassEffect(.regular.tint(.white.opacity(0.14)).interactive(), in: .circle)
            .keyboardShortcut(.cancelAction)
            .help("Закрыть")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(
            LinearGradient(
                colors: [.black.opacity(0.65), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        )
    }

    private var magnificationGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let next = lastScale * value.magnification
                scale = min(max(next, minScale), maxScale)
            }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1.02 {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        resetZoom()
                    }
                }
            }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard scale > 1.01 else { return }
                offset = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
            }
            .onEnded { _ in
                guard scale > 1.01 else { return }
                lastOffset = offset
            }
    }

    private func resetZoom() {
        scale = 1.0
        lastScale = 1.0
        offset = .zero
        lastOffset = .zero
    }
}

extension View {
    @ViewBuilder
    func posterViewer(
        isPresented: Binding<Bool>,
        image: PlatformImage?,
        title: String
    ) -> some View {
        #if os(iOS)
        self.fullScreenCover(isPresented: isPresented) {
            if let image {
                PosterViewerView(image: image, title: title)
            }
        }
        #else
        self.sheet(isPresented: isPresented) {
            if let image {
                PosterViewerView(image: image, title: title)
            }
        }
        #endif
    }
}
