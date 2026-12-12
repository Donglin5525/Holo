//
//  GalleryVisualSupport.swift
//  Holo
//
//  长廊视觉投影接线（方案 04 §1/§2，原型场景五 1:1）：
//  时间线主预览优先展示想法头图（有头图 > 旧附件 > 文字），贴纸完整显示；
//  「找日期」升级图片月历——每天一张代表图 + N 条，日期/今天/选中标记始终在图片外。
//

import SwiftUI
import CoreData

extension CalendarEvent {
    /// 想法事件的头图位置（业务 UUID 关联；其他模块 nil）
    var heroVisualPlacement: ResolvedPlacement? {
        guard module == .thought else { return nil }
        // CalendarEvent.id 是非可选 UUID（值类型，无存量 nil 问题）
        return VisualAssetRepository.shared.resolvePlacement(
            ownerKind: Thought.visualOwnerKind,
            ownerKey: id.uuidString,
            slot: Thought.visualSlot,
            in: CoreDataStack.shared.viewContext)
    }
}

/// 长廊照片头图二进制内存缓存：避免在滚动 body 内同步执行 CoreData fetch
private enum MemoryGalleryHeroDataCache {
    static let cache: NSCache<NSUUID, NSData> = {
        let c = NSCache<NSUUID, NSData>()
        c.countLimit = 120
        return c
    }()
}

/// 时间线主预览的头图横幅：贴纸完整显示（纸感底），照片沿用裁切横幅
struct MemoryGalleryHeroBanner: View {
    let placement: ResolvedPlacement
    @State private var loadedData: Data?

    var body: some View {
        if case .assetReady(let descriptor) = placement {
            let isSticker = descriptor.kind == .sticker
            if isSticker {
                // 贴纸：完整显示 + 纸感浅底（不裁切、不加框抢形）
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.galleryInset)
                    VisualPlacementView(placement: .assetReady(descriptor), role: .list)
                        .padding(10)
                }
                .frame(height: 132)
                .padding(.bottom, 11)
            } else {
                // 照片头图：优先首帧同步命中内存缓存，未命中则 .task 异步查库，不在 body 里同步 fetch SQLite
                let data = loadedData ?? (MemoryGalleryHeroDataCache.cache.object(forKey: descriptor.assetID as NSUUID) as Data?)
                Group {
                    if let data {
                        MemoryGalleryCroppedBanner(data: data, ratio: 1.88, cornerRadius: 9)
                            .padding(.bottom, 11)
                    } else {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.galleryInset)
                            .aspectRatio(1.88, contentMode: .fit)
                            .padding(.bottom, 11)
                    }
                }
                .task(id: descriptor.assetID) {
                    guard data == nil else { return }
                    let assetID = descriptor.assetID
                    let fetched = try? await CoreDataStack.shared.performBackgroundTask { bgContext -> Data? in
                        let request = NSFetchRequest<VisualAsset>(entityName: "VisualAsset")
                        request.predicate = NSPredicate(format: "id == %@", assetID as CVarArg)
                        request.fetchLimit = 1
                        return (try? bgContext.fetch(request).first)?.value(forKey: "thumbnailData") as? Data
                    }
                    if let fetched {
                        MemoryGalleryHeroDataCache.cache.setObject(fetched as NSData, forKey: assetID as NSUUID)
                        loadedData = fetched
                    }
                }
            }
        }
    }
}

/// 找日期面板的日格（2026-11-30 空态整治：热度色块）
/// - 有代表图：缩略图铺满格子，日期叠在图上（底部渐暗保证可读）
/// - 有记录无图：按条数 3 档深浅的橙色块，日期在块内，条数 10pt 紧随其下
/// - 无记录：只留一个淡色数字，不画方块（避免 30 个空方块糊成一片）
/// - 今天：日期加橙色胶囊；选中：墨色 1.5pt 描边
struct FindDateImageCell: View {
    let day: Int
    let isToday: Bool
    let isSelected: Bool
    let thumb: CGImage?
    let count: Int?

    static let cellHeight: CGFloat = 44

    /// 热度档：1–2 条 / 3–5 条 / 6 条以上
    enum HeatTier: Int {
        case none = 0, low, mid, high

        init(count: Int?) {
            switch count ?? 0 {
            case ..<1: self = .none
            case 1...2: self = .low
            case 3...5: self = .mid
            default: self = .high
            }
        }

        var fillOpacity: Double {
            switch self {
            case .none: return 0
            case .low: return 0.13
            case .mid: return 0.30
            case .high: return 0.52
            }
        }
    }

    private var tier: HeatTier { HeatTier(count: count) }

    var body: some View {
        ZStack {
            background
            content
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.cellHeight)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.galleryInk, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var background: some View {
        if let thumb {
            Image(decorative: thumb, scale: 1.0)
                .resizable()
                .interpolation(.medium)
                .aspectRatio(contentMode: .fill)
                .overlay(
                    LinearGradient(colors: [.clear, .black.opacity(0.35)],
                                   startPoint: .center, endPoint: .bottom)
                )
        } else if tier != .none {
            Color.galleryOrange.opacity(tier.fillOpacity)
        }
    }

    private var content: some View {
        VStack(spacing: 2) {
            Text("\(day)")
                .font(.system(size: 13.5, weight: dayWeight).monospacedDigit())
                .foregroundStyle(dayColor)
                .padding(.horizontal, isToday ? 6 : 0)
                .background {
                    if isToday { Capsule().fill(Color.galleryOrange) }
                }
            if thumb == nil, let count, count > 0 {
                Text("\(count)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.galleryInk.opacity(0.6))
            }
        }
    }

    private var dayWeight: Font.Weight {
        (isSelected || isToday || tier == .high || thumb != nil) ? .semibold : .regular
    }

    private var dayColor: Color {
        if isToday { return .white }
        if thumb != nil { return .white }
        return tier == .none ? Color.galleryInk.opacity(0.38) : Color.galleryInk
    }
}

extension VisualDescriptor {
    /// 月历缩略图：320px 派生直接解（P5 换成渲染缓存通道）
    func thumbnailPixel() -> CGImage? {
        let request = NSFetchRequest<VisualAsset>(entityName: "VisualAsset")
        request.predicate = NSPredicate(format: "id == %@", assetID as CVarArg)
        request.fetchLimit = 1
        guard let asset = try? CoreDataStack.shared.viewContext.fetch(request).first,
              let data = asset.value(forKey: "thumbnailData") as? Data else { return nil }
        return VisualAssetImageProcessor.decodeWorkingCGImage(from: data)
    }
}
