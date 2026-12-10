//
//  ThoughtGalleryView.swift
//  Holo
//
//  想法附件全屏图片浏览器 — 横向滑动、双指缩放、页码指示
//
//  性能口径（多图卡顿专项）：缩略图先行上屏（后台通道秒出 300px），原图解码
//  完成后替换；只保证当前页与左右邻页——此前打开即主线程逐张读 5 个大二进制、
//  并发全量解码 N 张 2048px 位图（约 80MB 内存）且无缓存的历史不再重演。
//

import SwiftUI
import CoreData

struct ThoughtGalleryView: View {
    let attachments: [ThoughtAttachment]
    let startIndex: Int

    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex: Int
    @State private var thumbnails: [UIImage?]
    @State private var fullImages: [UIImage?]
    #if os(macOS)
    @FocusState private var pagerFocused: Bool
    #endif

    init(attachments: [ThoughtAttachment], startIndex: Int) {
        self.attachments = attachments
        self.startIndex = startIndex
        self._currentIndex = State(initialValue: startIndex)
        self._thumbnails = State(initialValue: Array(repeating: nil, count: attachments.count))
        self._fullImages = State(initialValue: Array(repeating: nil, count: attachments.count))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                // 顶部关闭按钮
                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 28))
                            .foregroundColor(.white.opacity(0.8))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)

                // 图片区域
                #if os(macOS)
                // 桌面：macOS 的 TabView 会在顶部画出系统页签条（图里那枚橙白小胶囊），且不能左右翻页；
                // 改为单页 + 左右按钮 + 方向键
                macPager
                #else
                TabView(selection: $currentIndex) {
                    ForEach(Array(attachments.renderable.enumerated()), id: \.offset) { index, _ in
                        ZoomableImageView(
                            image: pageImage(index),
                            isLoading: pageImage(index) == nil,
                            onSingleTap: { dismiss() }
                        )
                        .tag(index)
                    }
                }
                #if canImport(UIKit)
                .tabViewStyle(.page(indexDisplayMode: .never))
                #endif
                #endif

                // 页码指示器
                Text("\(currentIndex + 1)/\(attachments.count)")
                    .font(ThoughtLayout.body.weight(.medium))
                    .foregroundColor(.white.opacity(0.7))
                    .padding(.bottom, 40)
            }
        }
        #if os(macOS)
        .frame(minHeight: 600, idealHeight: 740)
        .focusable()
        .focusEffectDisabled()
        .focused($pagerFocused)
        .onAppear { pagerFocused = true }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        #endif
        // 全屏图库阅读页：边缘右滑返回（fullScreenCover 无系统返回；左缘与翻页手势共存）
        .holoEdgeSwipeBack { dismiss() }
        .task {
            await ensurePages(around: startIndex)
        }
        .onChange(of: currentIndex) { _, newIndex in
            Task { await ensurePages(around: newIndex) }
        }
    }

    #if os(macOS)
    private var macPager: some View {
        ZoomableImageView(
            image: pageImage(currentIndex),
            isLoading: pageImage(currentIndex) == nil,
            onSingleTap: { dismiss() }
        )
        .id(currentIndex)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .overlay(alignment: .leading) { macStepButton(systemName: "chevron.left", delta: -1) }
        .overlay(alignment: .trailing) { macStepButton(systemName: "chevron.right", delta: 1) }
    }

    @ViewBuilder
    private func macStepButton(systemName: String, delta: Int) -> some View {
        let target = currentIndex + delta
        if attachments.renderable.indices.contains(target) {
            Button { step(delta) } label: {
                Image(systemName: systemName)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.16)))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
        }
    }

    private func step(_ delta: Int) {
        let target = currentIndex + delta
        guard attachments.renderable.indices.contains(target) else { return }
        currentIndex = target
    }
    #endif

    // MARK: - 按页加载

    /// 两轮加载：先把窗口内三页的缩略图全部点亮（快），再逐页补原图（慢）。
    private func ensurePages(around index: Int) async {
        let window = [index, index + 1, index - 1]
        for i in window {
            guard attachments.indices.contains(i), thumbnails[i] == nil else { continue }
            let objectID = attachments[i].objectID
            if let fromBlob = await AttachmentImageLoader.thumbnail(objectID: objectID) {
                thumbnails[i] = fromBlob
            } else {
                thumbnails[i] = await legacyThumbnail(i)
            }
        }
        for i in window {
            guard attachments.indices.contains(i), fullImages[i] == nil else { continue }
            let objectID = attachments[i].objectID
            if let fromBlob = await AttachmentImageLoader.fullImage(objectID: objectID) {
                fullImages[i] = fromBlob
            } else {
                fullImages[i] = await legacyFull(i)
            }
        }
    }

    private func pageImage(_ index: Int) -> UIImage? {
        guard fullImages.indices.contains(index) else { return nil }
        return fullImages[index] ?? thumbnails[index]
    }

    /// 旧附件回退（1.0 早期磁盘版，CoreData 无二进制）：只有 blob 通道落空
    /// 才读文件名（fire 附件行）——新附件 blob 必有，主线程不碰附件行。
    private func legacyThumbnail(_ index: Int) async -> UIImage? {
        let attachment = attachments[index]
        let owner = attachment.thought?.id ?? attachment.id
        return await AttachmentImageLoader.thumbnail(
            objectID: attachment.objectID,
            fallbackFileName: attachment.thumbnailFileName,
            ownerID: owner
        )
    }

    private func legacyFull(_ index: Int) async -> UIImage? {
        let attachment = attachments[index]
        let owner = attachment.thought?.id ?? attachment.id
        return await AttachmentImageLoader.fullImage(
            objectID: attachment.objectID,
            fallbackFileName: attachment.fileName,
            ownerID: owner
        )
    }
}
