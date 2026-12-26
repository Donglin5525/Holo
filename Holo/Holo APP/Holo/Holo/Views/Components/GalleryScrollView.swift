//
//  GalleryScrollView.swift
//  Holo
//
//  图片浏览共享组件 — 可缩放 UIScrollView + 手势穿透 TabView
//  供 AttachmentGalleryView 和 ThoughtGalleryView 共用
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - UIScrollView 包装，支持双指缩放 + 拖动平移

#if canImport(UIKit)
struct ZoomableScrollView: UIViewRepresentable {
    let image: UIImage
    /// 缩放状态变化回调（zoomScale > 1 = 已放大）；宿主用于让位下拉关闭等手势
    var onZoomingChanged: ((Bool) -> Void)? = nil

    func makeUIView(context: Context) -> GalleryScrollView {
        let scrollView = GalleryScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 5.0
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        scrollView.addSubview(imageView)

        // 双击缩放
        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        imageView.addGestureRecognizer(doubleTap)

        return scrollView
    }

    func updateUIView(_ scrollView: GalleryScrollView, context: Context) {
        guard let imageView = scrollView.subviews.first as? UIImageView else { return }
        context.coordinator.onZoomingChanged = onZoomingChanged
        if imageView.image !== image {
            imageView.image = image
            scrollView.zoomScale = scrollView.minimumZoomScale
            scrollView.resetLayoutCache()
        } else {
            scrollView.setNeedsLayout()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    // MARK: - Coordinator

    class Coordinator: NSObject, UIScrollViewDelegate {
        var onZoomingChanged: ((Bool) -> Void)?
        private var lastZoomingState = false

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            scrollView.subviews.first
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            guard let imageView = scrollView.subviews.first as? UIImageView else { return }
            let boundsSize = scrollView.bounds.size
            let frameSize = imageView.frame.size

            imageView.frame = CGRect(
                x: max((boundsSize.width - frameSize.width) / 2, 0),
                y: max((boundsSize.height - frameSize.height) / 2, 0),
                width: frameSize.width,
                height: frameSize.height
            )

            let zooming = scrollView.zoomScale > scrollView.minimumZoomScale
            if zooming != lastZoomingState {
                lastZoomingState = zooming
                onZoomingChanged?(zooming)
            }
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView = gesture.view?.superview as? UIScrollView,
                  let imageView = gesture.view as? UIImageView else { return }

            if scrollView.zoomScale > scrollView.minimumZoomScale {
                scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
            } else {
                let location = gesture.location(in: imageView)
                let zoomScale: CGFloat = 2.5
                let zoomRect = CGRect(
                    x: location.x - scrollView.bounds.width / zoomScale / 2,
                    y: location.y - scrollView.bounds.height / zoomScale / 2,
                    width: scrollView.bounds.width / zoomScale,
                    height: scrollView.bounds.height / zoomScale
                )
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }
    }
}

// MARK: - 自定义 ScrollView：响应容器尺寸变化居中铺图 + 未缩放时禁用拖拽手势以穿透给 TabView / Sheet

class GalleryScrollView: UIScrollView {
    private var lastLaidOutBoundsSize: CGSize = .zero
    private var lastLaidOutImageSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard zoomScale <= minimumZoomScale,
              let imageView = subviews.first as? UIImageView,
              let imageSize = imageView.image?.size,
              imageSize.width > 0, imageSize.height > 0,
              bounds.width > 0, bounds.height > 0 else { return }

        if bounds.size != lastLaidOutBoundsSize || imageSize != lastLaidOutImageSize {
            lastLaidOutBoundsSize = bounds.size
            lastLaidOutImageSize = imageSize
            relayoutImageView(imageView, imageSize: imageSize)
        }
    }

    private func relayoutImageView(_ imageView: UIImageView, imageSize: CGSize) {
        let boundsSize = bounds.size
        let fitScale = min(
            boundsSize.width / imageSize.width,
            boundsSize.height / imageSize.height
        )
        let displaySize = CGSize(
            width: imageSize.width * fitScale,
            height: imageSize.height * fitScale
        )
        imageView.frame = CGRect(
            x: (boundsSize.width - displaySize.width) / 2,
            y: (boundsSize.height - displaySize.height) / 2,
            width: displaySize.width,
            height: displaySize.height
        )
        contentSize = displaySize
    }

    func resetLayoutCache() {
        lastLaidOutBoundsSize = .zero
        lastLaidOutImageSize = .zero
        setNeedsLayout()
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // 拖拽手势仅在缩放状态下激活，否则交给 TabView / Sheet 处理翻页或下拉关闭
        if gestureRecognizer == panGestureRecognizer {
            return zoomScale > minimumZoomScale
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

#else
/// macOS：按容器宽高完整居中适配，避免双向 ScrollView 将原图按像素尺寸撑爆；支持双击放大与还原
struct ZoomableScrollView: View {
    let image: UIImage
    var onZoomingChanged: ((Bool) -> Void)? = nil

    @State private var scale: CGFloat = 1.0

    var body: some View {
        GeometryReader { proxy in
            let fitSize = Self.fittedSize(imageSize: image.size, in: proxy.size)
            let zoomedSize = CGSize(width: fitSize.width * scale, height: fitSize.height * scale)

            ScrollView([.horizontal, .vertical], showsIndicators: scale > 1.01) {
                Image(nsImage: image)
                    .resizable()
                    .frame(width: zoomedSize.width, height: zoomedSize.height)
                    .frame(
                        minWidth: proxy.size.width,
                        minHeight: proxy.size.height,
                        alignment: .center
                    )
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            scale = scale > 1.05 ? 1.0 : 2.2
                            onZoomingChanged?(scale > 1.05)
                        }
                    }
            }
        }
    }

    private static func fittedSize(imageSize: CGSize, in bounds: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0,
              bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let ratio = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        return CGSize(width: imageSize.width * ratio, height: imageSize.height * ratio)
    }
}
#endif
