//
//  HoloVisionExtractionService.swift
//  Holo
//
//  截图识别记账 · 视觉抽取客户端（docs/plans/2026-09-09-screenshot-receipt-billing-plan.md §4）
//  两段式架构的第一段：图片 → /v1/ai/vision/extract → 图片理解单。
//  第二段（理解单 + 随图文字 → 现有 intent 管道）由 ChatViewModel 视图分支承接。
//
//  契约要点：
//  - 图片本地压缩 ≤1MB、剥 EXIF/GPS（与反馈截图同一管线标准），服务端识别完即弃。
//  - 拒识判定（外币/转账/未支付等）以服务端理解单为准；服务端有确定性护栏
//    （amountOriginalText 外币符号强制拒识），客户端不再重复实现。
//  - 账户匹配（拍板 6）：微信/支付宝/尾号关键词匹配既有账户，匹配不到落默认账户。
//

import Foundation
import CoreData
import os.log
#if canImport(UIKit)
import UIKit
#endif
import ImageIO

// MARK: - DTO

struct HoloVisionExtractionRequest: Encodable {
    /// base64 编码的 JPEG（≤1.5MB，服务端校验魔数）
    let image: String
    /// 多图合单（长图切片或连续小票，1~4 张 base64 JPEG；nil 时不编码，兼容老后端）
    var images: [String]? = nil
    /// 用户随图附言（可空）
    let text: String?
    /// 客户端能力声明（契约 v4 + 一期小账明细）：老后端忽略未知字段，不声明的老客户端恒按旧口径拦截
    var capabilities: [String] = HoloVisionExtractionRequest.supportedCapabilities
    /// 用户自定义记账分类紧凑树（可选；无自定义分类时不编码该键，兼容老后端）
    var customCategoriesHint: String? = nil
    /// 用户历史高频标准物品词（可选；供后端对齐 canonicalItem，无历史词时不编码该键，兼容老后端）
    var knownItemsHint: String? = nil
    /// 方案 A 两阶段同一次动作的幂等额度键（一、二阶段共用，只扣 1 次识图额度）
    var usageActionId: String? = nil

    static let supportedCapabilities = [
        HoloVisionUnderstanding.personalTransfer,
        HoloVisionUnderstanding.receiptLineItems
    ]

    static let fastAsyncCapabilities = [
        HoloVisionUnderstanding.personalTransfer,
        HoloVisionUnderstanding.receiptLineItemsAsync
    ]
}

struct HoloVisionLineItemsRequest: Encodable {
    let image: String
    var images: [String]? = nil
    let text: String?
    var customCategoriesHint: String? = nil
    var paidTotal: Double? = nil
    var merchant: String? = nil
    var usageActionId: String? = nil
}

struct HoloVisionLineItemsResponse: Decodable {
    let ok: Bool
    let receiptDetail: HoloVisionReceiptDetail?
}

struct HoloVisionExtractionResponse: Decodable {
    let ok: Bool
    let understanding: HoloVisionUnderstanding
    /// 服务端护栏改写记录（观测用）
    let guards: [HoloVisionGuard]?
    /// v2 自动化总闸（2026-09-14 完整方案 §26.2）：缺失一律按 false 处理
    let automationPolicy: HoloVisionAutomationPolicy?
}

struct HoloVisionAutomationPolicy: Decodable {
    let autoCommitAllowed: Bool?
    let policyVersion: String?
}

struct HoloVisionUnderstanding: Decodable {
    /// var：客户端护栏（转给自己名下的卡）可把整单改判为 B 类，见 removeOwnAccountTransfers
    var imageType: String
    /// 无关图细分类受控枚举（2026-12-28）：仅 imageType == "unrelated" 时后端下发（system_screen/chat/product_or_cart/summary_chart/content_feed/photo/other），其余图型与老后端缺键为 nil
    var unrelatedCategory: String? = nil
    let confidence: Double
    // ---- v2 契约字段（2026-09-14 完整方案 §26.2）：全部可选，旧服务端缺字段 → 自动写资格由门禁判定 ----
    let schemaVersion: Int?
    let paymentStatus: String?
    let paymentStatusOriginalText: String?
    /// 后端 v1 起就有（护栏归一为 CNY/FOREIGN），旧客户端只是没解码
    let currency: String?
    let summary: String?
    let merchant: String?
    let paidAt: String?
    let paymentChannel: String?
    let amountOriginalText: String?
    let items: [HoloVisionItem]?
    var transactions: [HoloVisionTransaction]
    /// 方案 A 快速探针：图中是否包含 ≥2 件商品的购物明细（旧服务端缺键为 nil）
    var hasLineItems: Bool? = nil
    let rejectReason: String?

    /// 可记账图型（其余图型一律拒识，与后端 BILLABLE_TYPES 对齐）
    var isBillable: Bool {
        imageType == HoloVisionUnderstanding.receipt
            || imageType == HoloVisionUnderstanding.paymentScreenshot
            || imageType == HoloVisionUnderstanding.personalTransfer
    }

    static let receipt = "receipt"
    static let paymentScreenshot = "payment_screenshot"
    /// v4（2026-11-06）：与他人之间的转账/红包（真实收支，可记账）
    static let personalTransfer = "personal_transfer"
    /// v4 收窄：自己账户之间挪钱（还款/提现/充值/理财申赎），仍拒识
    static let transferScreenshot = "transfer_screenshot"
    /// 一期 M1（2026-12-20）：声明后，多商品消费小票返回结构化购物小账明细
    static let receiptLineItems = "receipt_line_items"
    /// 方案 A（2026-12-20）：声明后，一阶段仅返回主账单与 hasLineItems 探针，明细由独立专路异步补齐
    static let receiptLineItemsAsync = "receipt_line_items_async"

    /// 客户端护栏（v4/v5）：转账对象是用户自己名下的卡 = 自己账户之间挪钱（B 类），剔除该笔；
    /// 适用于 personal_transfer 截图，以及 payment_screenshot 混合账单列表中的个人转账笔。
    /// 全部剔除则整单改判 transfer_screenshot 走 B 类拒识。返回剔除笔数。
    mutating func removeOwnAccountTransfers(isOwnAccount: (String?) -> Bool) -> Int {
        guard imageType == Self.personalTransfer || imageType == Self.paymentScreenshot else { return 0 }
        let before = transactions.count
        transactions.removeAll { tx in
            guard let account = tx.transfer?.counterpartyAccount else { return false }
            return isOwnAccount(account)
        }
        let removed = before - transactions.count
        if removed > 0, transactions.isEmpty {
            imageType = Self.transferScreenshot
        }
        return removed
    }
}

struct HoloVisionItem: Decodable {
    let name: String?
    let amount: Double?
}

/// 字段级置信度（v2）：nil = 模型未提供 = 不可作为自动写依据（§26.2）
struct HoloVisionFieldConfidence: Decodable {
    let amount: Double?
    let direction: Double?
    let paymentStatus: Double?
    let date: Double?
    let merchant: Double?
    let paymentChannel: Double?
}

struct HoloVisionTransaction: Decodable {
    /// "expense" | "income"
    let type: String?
    let amount: Double
    let note: String?
    let date: String?
    // ---- v2 逐笔新增 ----
    let amountOriginalText: String?
    let confidence: HoloVisionFieldConfidence?
    /// 分类语义候选（方案 §7）：分类最终匹配在 iOS 本地完成
    let categoryCandidate: String?
    let normalizedCategoryCandidate: String?
    let semanticCategoryHint: String?
    // ---- v3 逐笔新增：该笔自己的支付渠道（契约 2026-09-19，一图多笔渠道可能不同）----
    /// 旧服务端无此字段 → nil，账户解析回落整单顶层渠道
    let paymentChannel: String?
    // ---- v4/v5 逐笔新增：转账/红包信息（契约 2026-11-06 / 2026-12-04）----
    /// personal_transfer 截图，以及 payment_screenshot 混合账单列表中的个人转账/红包/收款条目非 nil
    /// （后端恒输出该键；普通消费笔与旧服务端缺键 → nil）
    let transfer: HoloVisionTransferInfo?
    // ---- 一期 M1（2026-12-20）：购物小账明细（形状真源 HoloBackend/src/vision/receiptLineItemsContract.js）----
    /// 单品消费、纯支付截图、转账或旧服务端缺键时为 nil
    let receiptDetail: HoloVisionReceiptDetail?
    // ---- 2026-12-25：独立标准物品词（与展示名 note 解耦，仅单一明确日常物品填充，宁缺毋滥）----
    var canonicalItem: String? = nil

    var isIncome: Bool { type == "income" }

    /// 逐笔渠道优先，回落整单顶层渠道（v3 前的旧行为）
    func effectivePaymentChannel(fallback: String?) -> String? {
        paymentChannel ?? fallback
    }
}

/// 转账/红包信息（契约 v4，形状真源 HoloBackend/src/vision/understandingContract.js normalizeTransferInfo）
struct HoloVisionTransferInfo: Decodable, Equatable {
    /// "transfer" | "red_packet"（后端钳制）。与 imageType 同用 String：后端新增类型不致老包整包解码失败
    let kind: String
    /// 对方名称（群红包为群名）
    let counterparty: String?
    /// 转到/来自的银行卡原文（如「招商银行(1234)」），用于判定是不是转给自己名下的卡
    let counterpartyAccount: String?
    /// 待对方收款/待你收款/红包未领完：照常记账，确认页提示「被退回记得删掉」
    let awaitingReceipt: Bool

    static let redPacketKind = "red_packet"
    var isRedPacket: Bool { kind == Self.redPacketKind }

    /// 待收款提示（确认页方向行与聊天提示共用一份文案）。东林 11-06 拍板：待收款照常记，被退回自己删
    static func awaitingReceiptHint(isIncome: Bool) -> String {
        isIncome
            ? String(localized: "你还没收款，过期退回的话记得删掉这笔。")
            : String(localized: "对方还没收款，被退回的话记得删掉这笔。")
    }
}

struct HoloVisionGuard: Decodable {
    let field: String?
    let reason: String?
}

/// 购物小账明细（一期 M1；形状真源 HoloBackend/src/vision/receiptLineItemsContract.js）
struct HoloVisionReceiptDetail: Codable, Equatable, Sendable {
    var merchant: String?
    var listTotal: Double
    var shippingFee: Double
    var discountTotal: Double
    var paidTotal: Double
    /// "exact" | "proportional" | "partial_with_residual"
    var allocationMode: String
    var residualAmount: Double
    var warningReason: String?
    var items: [HoloVisionReceiptLineItem]
}

/// 购物小账单条商品明细（强类型对齐后端 receiptLineItemsContract.js）
struct HoloVisionReceiptLineItem: Codable, Equatable, Sendable {
    var index: Int
    var rawName: String
    var normalizedName: String
    var brand: String?
    var specText: String?
    var standardAmount: Double?
    var standardUnit: String?
    var quantity: Double
    var listAmount: Double
    var paidAmount: Double
    var unitPricePerStandard: Double?
    var unitPriceLabel: String?
    var categoryCandidate: String?
    var normalizedCategoryCandidate: String?
    var semanticCategoryHint: String?
    var attributeTags: [String]
    var needsReview: Bool
    var reviewHint: String?
    /// 确认前用户在草稿明细页手动改选的已有支出分类 ID（后端 JSON 不含此键，草稿落盘保留）
    var userSelectedCategoryId: UUID? = nil
}

// MARK: - 图片管线

nonisolated enum HoloVisionImagePipeline {

    /// 上行标准：长边 2000 像素起步 + 循环降质 ≤1MB，重绘剥离 EXIF/GPS（隐私红线：不上传位置元数据）。
    /// 不复用 AttachmentFileManager.compressImage：它按「点」降采样，在 scale 3 屏上
    /// 实际像素是 3 倍（单测实锤 7200px），视觉 token 随像素走；这里显式在像素空间处理。
    /// 逐级降尺寸兜底（2000→1400→980→686px）：极端图在低质量档仍超 1MB 时缩尺寸重来，
    /// 保证产出 ≤ 服务端 1.5MB 上限。aggressive=true 是服务端 413 后的二次尝试（1200px 起步）。
    static func compressedJPEG(from rawData: Data, aggressive: Bool = false) -> Data? {
        #if canImport(UIKit)
        let source: UIImage
        if let direct = UIImage(data: rawData) {
            source = direct
        } else if let imageSource = CGImageSourceCreateWithData(rawData as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) {
            source = UIImage(cgImage: cgImage)
        } else {
            return nil
        }
        let pixelWidth = source.size.width * source.scale
        let pixelHeight = source.size.height * source.scale
        let longestPixel = max(pixelWidth, pixelHeight)

        var maxDimension: CGFloat = aggressive ? 1200 : 2000
        var best: Data?
        for _ in 0..<4 {
            let ratio = min(1, maxDimension / longestPixel)
            let targetSize = CGSize(width: pixelWidth * ratio, height: pixelHeight * ratio)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let downsampled = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
                source.draw(in: CGRect(origin: .zero, size: targetSize))
            }
            var quality: CGFloat = aggressive ? 0.6 : 0.75
            var data = downsampled.jpegData(compressionQuality: quality)
            while let current = data, current.count > FeedbackImageCompressor.maxBytes, quality > 0.3 {
                quality -= 0.15
                data = downsampled.jpegData(compressionQuality: quality)
            }
            if let data, data.count <= FeedbackImageCompressor.maxBytes {
                return data
            }
            if let data, best == nil || data.count < best!.count {
                best = data
            }
            maxDimension *= 0.7
        }
        return best
        #else
        // macOS：UIGraphicsImageRenderer 不可用，走 ImageIO 等价管线
        // （缩到 maxDimension 上限 + 逐级降质至 ≤ maxBytes，产物语义一致：剥离 EXIF 的 JPEG）
        guard let cgImage = Self.cgDownsample(rawData, maxPixel: aggressive ? 1200 : 2000) else { return nil }
        var best: Data?
        var quality: CGFloat = aggressive ? 0.6 : 0.75
        var data = Self.cgJPEG(cgImage, quality: quality)
        while let current = data, current.count > FeedbackImageCompressor.maxBytes, quality > 0.3 {
            quality -= 0.15
            data = Self.cgJPEG(cgImage, quality: quality)
        }
        if let data, data.count <= FeedbackImageCompressor.maxBytes {
            return data
        }
        if let data, best == nil || data.count < best!.count {
            best = data
        }
        return best
        #endif
    }

    #if !canImport(UIKit)
    private static func cgDownsample(_ data: Data, maxPixel: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func cgJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
    #endif

    /// 后台压缩：原图解码/重绘/JPEG 编码是几百毫秒级的 CPU 重活，同步跑在调用方
    /// 线程（识图/聊天入口都是 MainActor）会直接顶掉系统转场与弹层动画帧；
    /// 挪后台后主线程只做纯值编排。压缩参数与同步版完全一致，产物字节不变。
    static func compressedJPEGInBackground(from rawData: Data, aggressive: Bool = false) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            compressedJPEG(from: rawData, aggressive: aggressive)
        }.value
    }

    // MARK: - 超长图高清分段切片 & 多图合单管线（一期 M2，2026-12-20）

    static let maxMultiImageCount = 4

    /// 将 1~4 张原图预处理为上传用 JPEG 数组：
    /// - 单张超长图（高宽比 ≥ 2.2 且像素高 > 2200）自动竖向切片为 2~4 段（10% 重叠防切字），每段独立压缩 ≤ 1MB；
    /// - 普通单图原样走 compressedJPEG，行为零变化；
    /// - 多图最多取 4 张，逐张 compressedJPEG。
    static func preparedVisionJPEGPayloads(from rawImages: [Data], aggressive: Bool = false) -> [Data] {
        let bounded = Array(rawImages.prefix(maxMultiImageCount))
        guard !bounded.isEmpty else { return [] }
        if bounded.count == 1, let single = bounded.first {
            if let slices = sliceTallImageIfNeeded(single, aggressive: aggressive), slices.count >= 2 {
                return slices
            }
            return compressedJPEG(from: single, aggressive: aggressive).map { [$0] } ?? []
        }
        return bounded.compactMap { compressedJPEG(from: $0, aggressive: aggressive) }
    }

    static func preparedVisionJPEGPayloadsInBackground(from rawImages: [Data], aggressive: Bool = false) async -> [Data] {
        await Task.detached(priority: .userInitiated) {
            preparedVisionJPEGPayloads(from: rawImages, aggressive: aggressive)
        }.value
    }

    /// 检测并切片竖向超长截图（山姆/盒马/外卖长订单），保持小字规格清晰。
    /// 返回 nil 表示非超长图或切片失败，调用方回落单图压缩。
    private static func sliceTallImageIfNeeded(_ rawData: Data, aggressive: Bool) -> [Data]? {
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 2200 else { return nil }
        let ratio = Double(height) / Double(width)
        guard ratio >= 2.2 else { return nil }

        // 目标每段高度约 width * 1.65，上下重叠 10%，控制在 2~4 段
        let idealSliceHeight = Double(width) * 1.65
        let sliceCount = min(maxMultiImageCount, max(2, Int(ceil(Double(height) / idealSliceHeight))))
        let step = Double(height) / Double(sliceCount)
        let overlap = step * 0.10

        var results: [Data] = []
        for idx in 0..<sliceCount {
            let yStart = max(0, Int(floor(Double(idx) * step - (idx == 0 ? 0 : overlap))))
            let yEnd = min(height, Int(ceil(Double(idx + 1) * step + (idx == sliceCount - 1 ? 0 : overlap))))
            let cropHeight = yEnd - yStart
            guard cropHeight > 0,
                  let cropped = cgImage.cropping(to: CGRect(x: 0, y: yStart, width: width, height: cropHeight)),
                  let encoded = encodeCroppedCGImage(cropped, maxPixel: aggressive ? 1100 : 1600, aggressive: aggressive) else {
                return nil
            }
            results.append(encoded)
        }
        return results.count >= 2 ? results : nil
    }

    private static func encodeCroppedCGImage(_ cgImage: CGImage, maxPixel: CGFloat, aggressive: Bool) -> Data? {
        #if canImport(UIKit)
        let image = UIImage(cgImage: cgImage)
        let longest = max(CGFloat(cgImage.width), CGFloat(cgImage.height))
        let scaleRatio = min(1, maxPixel / max(longest, 1))
        let targetSize = CGSize(width: CGFloat(cgImage.width) * scaleRatio, height: CGFloat(cgImage.height) * scaleRatio)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        var quality: CGFloat = aggressive ? 0.58 : 0.78
        var data = resized.jpegData(compressionQuality: quality)
        while let current = data, current.count > FeedbackImageCompressor.maxBytes, quality > 0.3 {
            quality -= 0.15
            data = resized.jpegData(compressionQuality: quality)
        }
        return data
        #else
        var working = cgImage
        let longest = max(CGFloat(cgImage.width), CGFloat(cgImage.height))
        if longest > maxPixel {
            let factor = maxPixel / longest
            let newW = max(1, Int((CGFloat(cgImage.width) * factor).rounded()))
            let newH = max(1, Int((CGFloat(cgImage.height) * factor).rounded()))
            if let ctx = CGContext(
                data: nil, width: newW, height: newH,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.interpolationQuality = .high
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
                if let scaled = ctx.makeImage() {
                    working = scaled
                }
            }
        }
        var quality: CGFloat = aggressive ? 0.58 : 0.78
        var data = Self.cgJPEG(working, quality: quality)
        while let current = data, current.count > FeedbackImageCompressor.maxBytes, quality > 0.3 {
            quality -= 0.15
            data = Self.cgJPEG(working, quality: quality)
        }
        return data
        #endif
    }
}

// MARK: - 聊天图片缩略图存储（拍板 5：聊天里存缩略图）
//
// 缩略图不进 Core Data：以「消息 ID → 确定性路径」落盘（Documents/ChatVisionImages/），
// 避免为 ChatMessage 加字段触发 CloudKit schema 增量部署（可与 1.0.3 后续一起做）。
// 气泡渲染时按路径探测，文件不存在（如换设备同步的历史）就不显示图。

enum VisionImageStore {

    private static var directory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ChatVisionImages", isDirectory: true)
    }

    /// 图片数量缓存（0...3）：气泡每次重画都会探测，缓存精确张数后
    /// thumbnailURL / thumbnailURLs 全路径零磁盘 stat 系统调用。
    /// NSCache 自带线程安全，内存压力逐出后最多退回一次磁盘探测。
    private static let countCache: NSCache<NSUUID, NSNumber> = {
        let cache = NSCache<NSUUID, NSNumber>()
        cache.countLimit = 500
        return cache
    }()

    static func save(_ jpegData: Data, messageID: UUID) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? jpegData.write(to: url(for: messageID))
        countCache.setObject(NSNumber(value: 1), forKey: messageID as NSUUID)
    }

    /// 多图保存（最多 3 张）：第 1 张沿用 `<uuid>.jpg` 兼容既有单图读取，
    /// 第 2、3 张存 `<uuid>_1.jpg` / `<uuid>_2.jpg`。
    static func saveAll(_ jpegDatas: [Data], messageID: UUID) {
        guard !jpegDatas.isEmpty else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let savedCount = min(jpegDatas.count, 3)
        for (idx, data) in jpegDatas.prefix(savedCount).enumerated() {
            let target = idx == 0 ? url(for: messageID) : extraURL(for: messageID, index: idx)
            try? data.write(to: target)
        }
        countCache.setObject(NSNumber(value: savedCount), forKey: messageID as NSUUID)
    }

    private static func imageCount(for messageID: UUID) -> Int {
        let key = messageID as NSUUID
        if let cached = countCache.object(forKey: key) {
            return cached.intValue
        }
        let first = url(for: messageID)
        guard FileManager.default.fileExists(atPath: first.path) else {
            countCache.setObject(NSNumber(value: 0), forKey: key)
            return 0
        }
        var count = 1
        for idx in 1...2 {
            let extra = extraURL(for: messageID, index: idx)
            if FileManager.default.fileExists(atPath: extra.path) {
                count += 1
            } else {
                break
            }
        }
        countCache.setObject(NSNumber(value: count), forKey: key)
        return count
    }

    static func thumbnailURL(for messageID: UUID) -> URL? {
        imageCount(for: messageID) > 0 ? url(for: messageID) : nil
    }

    /// 读取一条消息关联的全部缩略图（1~3 张，首张优先；命中缓存零磁盘 stat）
    static func thumbnailURLs(for messageID: UUID) -> [URL] {
        let count = imageCount(for: messageID)
        guard count > 0 else { return [] }
        var result = [url(for: messageID)]
        if count > 1 {
            for idx in 1..<count {
                result.append(extraURL(for: messageID, index: idx))
            }
        }
        return result
    }

    private static func url(for messageID: UUID) -> URL {
        directory.appendingPathComponent("\(messageID.uuidString).jpg")
    }

    private static func extraURL(for messageID: UUID, index: Int) -> URL {
        directory.appendingPathComponent("\(messageID.uuidString)_\(index).jpg")
    }
}

// MARK: - 服务

@MainActor
final class HoloVisionExtractionService {

    static let shared = HoloVisionExtractionService()

    private let logger = Logger(subsystem: "com.holo.app", category: "HoloVisionExtraction")

    /// 识别失败的统一错误（ChatViewModel 落为失败气泡）
    struct VisionError: LocalizedError {
        let userMessage: String
        var errorDescription: String? { userMessage }
    }

    /// 一次识别的完整产物（理解单 + 账户匹配 + 防重提示）
    struct ExtractionOutcome {
        let understanding: HoloVisionUnderstanding
        /// 拒识文案（imageType 不可记账或低置信时非 nil）
        let rejectionText: String?
        /// 防重软提示（拍板 9：只提示不阻断）
        let duplicateHints: [String]
        /// 支付通道匹配到的账户（拍板 6：确认后归位；nil = 落默认账户）
        let matchedAccount: Account?
        /// 服务端护栏改写记录（门禁：出现护栏改写不得自动写）
        let guards: [HoloVisionGuard]?
        /// v2 自动化总闸（缺失 = false = 不得自动写）
        let automationPolicy: HoloVisionAutomationPolicy?
    }

    private let apiClient = APIClient.shared

    /// 上传识别。调用方传原始图数据（内部走压缩管线）。
    /// 服务端 413（图片超限）时自动压得更小重试一次——用户只需看到结果，不该看到体积报错。
    /// - Parameter precompressedJPEG: 协调器已算过摘要的规范化 JPEG（幂等基准必须与上传字节一致）；
    ///   传 nil 时内部压缩（聊天路径）。aggressive 重试始终重新压缩。
    func extract(
        rawImageData: Data,
        caption: String?,
        precompressedJPEG: Data? = nil
    ) async throws -> ExtractionOutcome {
        try await extract(
            rawImages: [rawImageData],
            caption: caption,
            precompressedJPEGs: precompressedJPEG.map { [$0] }
        )
    }

    /// 多图合单 / 长图分段上传识别（1~4 张，同一次请求合并去重，不重复扣额度）。
    func extract(
        rawImages: [Data],
        caption: String?,
        precompressedJPEGs: [Data]? = nil,
        capabilities: [String] = HoloVisionExtractionRequest.supportedCapabilities,
        usageActionId: String? = nil
    ) async throws -> ExtractionOutcome {
        do {
            return try await runExtractionWithServerRetry(
                rawImages: rawImages,
                caption: caption,
                precompressedJPEGs: precompressedJPEGs,
                capabilities: capabilities,
                usageActionId: usageActionId
            )
        } catch let error as APIError {
            guard case .httpError(let statusCode, _) = error, statusCode == 413 else {
                throw error
            }
            do {
                return try await runExtractionWithServerRetry(
                    rawImages: rawImages,
                    caption: caption,
                    precompressedJPEGs: nil,
                    aggressive: true,
                    capabilities: capabilities,
                    usageActionId: usageActionId
                )
            } catch APIError.httpError(413, _) {
                throw VisionError(userMessage: String(localized: "这张图太大了，处理不了。换一张小一点的试试。"))
            }
        }
    }

    /// 方案 A 一阶段快速主账单识别（仅返主账单与 hasLineItems 探针，首屏 ~2-3s）。
    func extractFastMainBill(
        rawImages: [Data],
        caption: String?,
        precompressedJPEGs: [Data]? = nil,
        usageActionId: String
    ) async throws -> ExtractionOutcome {
        try await extract(
            rawImages: rawImages,
            caption: caption,
            precompressedJPEGs: precompressedJPEGs,
            capabilities: HoloVisionExtractionRequest.fastAsyncCapabilities,
            usageActionId: usageActionId
        )
    }

    /// 方案 A 二阶段商品明细专路（共享一阶段 usageActionId 时不重复扣额度）。
    func extractLineItems(
        precompressedJPEGs: [Data],
        usageActionId: String,
        paidTotal: Double?,
        merchant: String?,
        caption: String?
    ) async throws -> HoloVisionReceiptDetail? {
        guard !precompressedJPEGs.isEmpty else { return nil }
        let customCategoriesHint = await MainActor.run {
            HoloCustomCategoryPromptBuilder.currentHint(queryText: caption)
        }
        let encodedImages = precompressedJPEGs.map { $0.base64EncodedString() }
        let request = APIRequest(
            baseURL: HoloBackendEnvironment.baseURL,
            path: "/v1/ai/vision/extract-line-items",
            method: .post,
            headers: [
                "Content-Type": "application/json",
                "X-Holo-Device-Id": HoloBackendDeviceIdentity.shared.deviceId,
            ],
            body: HoloVisionLineItemsRequest(
                image: encodedImages[0],
                images: encodedImages.count > 1 ? encodedImages : nil,
                text: caption?.isEmpty == false ? caption : nil,
                customCategoriesHint: customCategoriesHint,
                paidTotal: paidTotal,
                merchant: merchant,
                usageActionId: usageActionId
            ),
            bodySizeLimitBytes: 10 * 1024 * 1024
        )
        let response: HoloVisionLineItemsResponse = try await apiClient.send(request)
        return response.receiptDetail
    }

    /// 服务端瞬时失败（502/503/504：上游模型偶发坏输出、网关抖动）自动重试一次。
    /// 14 天生产实测失败率 ~8%，失败单次白等 15-20s 且快捷指令场景用户只能手走全流程；
    /// 429 限流不重试（立即重打必然仍被限）。
    private func runExtractionWithServerRetry(
        rawImages: [Data],
        caption: String?,
        precompressedJPEGs: [Data]?,
        aggressive: Bool = false,
        capabilities: [String] = HoloVisionExtractionRequest.supportedCapabilities,
        usageActionId: String? = nil
    ) async throws -> ExtractionOutcome {
        do {
            return try await runExtraction(
                rawImages: rawImages,
                caption: caption,
                precompressedJPEGs: precompressedJPEGs,
                aggressive: aggressive,
                capabilities: capabilities,
                usageActionId: usageActionId
            )
        } catch let error as APIError {
            guard case .httpError(let statusCode, _) = error,
                  statusCode == 502 || statusCode == 503 || statusCode == 504 else {
                throw error
            }
            return try await runExtraction(
                rawImages: rawImages,
                caption: caption,
                precompressedJPEGs: precompressedJPEGs,
                aggressive: aggressive,
                capabilities: capabilities,
                usageActionId: usageActionId
            )
        }
    }

    private func runExtraction(
        rawImages: [Data],
        caption: String?,
        precompressedJPEGs: [Data]?,
        aggressive: Bool,
        capabilities: [String] = HoloVisionExtractionRequest.supportedCapabilities,
        usageActionId: String? = nil
    ) async throws -> ExtractionOutcome {
        let jpegs: [Data]
        if let precompressedJPEGs, !precompressedJPEGs.isEmpty {
            jpegs = precompressedJPEGs
        } else {
            let prepared = await HoloVisionImagePipeline.preparedVisionJPEGPayloadsInBackground(
                from: rawImages,
                aggressive: aggressive
            )
            guard !prepared.isEmpty else {
                throw VisionError(userMessage: String(localized: "图片读取失败，请换一张试试"))
            }
            jpegs = prepared
        }

        let (customCategoriesHint, knownItemsHint) = await MainActor.run {
            (
                HoloCustomCategoryPromptBuilder.currentHint(queryText: caption),
                TransactionLineItemRepository.shared.fetchTopNormalizedItemNamesHint()
            )
        }
        let encodedImages = jpegs.map { $0.base64EncodedString() }
        let request = APIRequest(
            baseURL: HoloBackendEnvironment.baseURL,
            path: "/v1/ai/vision/extract",
            method: .post,
            headers: [
                "Content-Type": "application/json",
                "X-Holo-Device-Id": HoloBackendDeviceIdentity.shared.deviceId,
            ],
            body: HoloVisionExtractionRequest(
                image: encodedImages[0],
                images: encodedImages.count > 1 ? encodedImages : nil,
                text: caption?.isEmpty == false ? caption : nil,
                capabilities: capabilities,
                customCategoriesHint: customCategoriesHint,
                knownItemsHint: knownItemsHint,
                usageActionId: usageActionId
            ),
            // 合法大 body：压缩图 base64（多图最多 4 张，10MB 防真正异常巨物）。
            bodySizeLimitBytes: 10 * 1024 * 1024
        )
        let response: HoloVisionExtractionResponse = try await apiClient.send(request)
        var understanding = response.understanding
        var guards = response.guards
        // 客户端护栏（v4）：「转账」的对象是自己名下的卡 → 自己账户间挪钱，不记收支。
        // 剔除必须可观测：追加 guard，部分剔除时快捷指令门禁据此转「识别结果有异常，请人工核对」
        let removedOwnTransfers = understanding.removeOwnAccountTransfers {
            FinanceTransactionDraftResolver.shared.isOwnAccount(cardText: $0)
        }
        if removedOwnTransfers > 0 {
            guards = (guards ?? []) + [HoloVisionGuard(field: "transactions", reason: "own_account_transfer_removed")]
            logger.info("Removed \(removedOwnTransfers) transfer(s) to the user's own card; imageType now \(understanding.imageType, privacy: .public)")
        }

        let rejection = rejectionText(for: understanding)
        let hints = rejection == nil ? await duplicateHints(for: understanding) : []
        let account = rejection == nil ? matchedAccount(for: understanding) : nil

        return ExtractionOutcome(
            understanding: understanding,
            rejectionText: rejection,
            duplicateHints: hints,
            matchedAccount: account,
            guards: guards,
            automationPolicy: response.automationPolicy
        )
    }

    // MARK: 拒识文案（拍板 1/7 + 方案 §3.3：宁可问不瞎猜落库）
    // internal 供单测锁定图型→文案映射

    func rejectionText(for understanding: HoloVisionUnderstanding) -> String? {
        // 低置信红线：金额都不确定就不出确认卡，引导重拍或手填
        if understanding.isBillable && understanding.confidence < 0.45 {
            return String(localized: "这张图我不太看得清金额，不敢替你记。重新拍一张清楚的，或者手动记一笔？")
        }
        guard !understanding.isBillable || understanding.transactions.isEmpty else { return nil }
        if understanding.isBillable && !understanding.transactions.isEmpty { return nil }

        switch understanding.imageType {
        case HoloVisionUnderstanding.receipt, HoloVisionUnderstanding.paymentScreenshot:
            // 全额退款（契约 v5）：后端清空交易并置 refunded，明确说「不用记账」，
            // 不能落成下面的「没认出金额」误导用户重拍
            if understanding.paymentStatus == "refunded" {
                return String(localized: "这笔订单已全额退款，不用记账。")
            }
            // 可记账图型但没有可解析的交易
            return String(localized: "图里像是消费凭证，但我没能可靠地认出金额。重新拍一张，或手动记一笔？")
        case HoloVisionUnderstanding.personalTransfer:
            // 转账/红包没有可记的交易（v4）：已退回/失败/取消说明原因；其余是没认出金额
            if ReceiptBookingPolicy.transferNotCompletedStatuses.contains(understanding.paymentStatus ?? "") {
                return String(localized: "这笔转账或红包已经退回、过期或没有完成，不用记账。")
            }
            return String(localized: "这张图我不太看得清金额，不敢替你记。重新拍一张清楚的，或者手动记一笔？")
        case HoloVisionUnderstanding.transferScreenshot:
            // v4 收窄为 B 类：自己账户之间挪钱（与他人之间的转账/红包已放行记账）
            return String(localized: "这是还款、提现或理财这类资金挪动，不算收入也不算支出，我就不记了。")
        case "wealth_screenshot":
            return String(localized: "这是理财/余额页面，没有需要记的账。")
        case "list_note":
            return String(localized: "这是一份清单。清单转任务功能还在路上，辛苦先手动建任务。")
        case "foreign_currency":
            return String(localized: "这是外币消费，目前只支持人民币记账，可以换算后手动记一笔。")
        case "pending_order":
            return String(localized: "订单还没支付。支付完成后再拍给我，我帮你记。")
        default:
            return String(localized: "这张图里我没找到能记的账。拍张小票或支付截图试试？")
        }
    }

    // MARK: 第二段拼装：理解单 → 自然语言（走现有 intent 管道，零改动）

    func stage2Text(for understanding: HoloVisionUnderstanding, caption: String?) -> String {
        var lines: [String] = [String(localized: "【图片记账】请把图片里识别出的以下交易记下来：")]
        for (index, transaction) in understanding.transactions.enumerated() {
            let direction = transaction.isIncome
                ? String(localized: "收入")
                : String(localized: "支出")
            var line = "\(index + 1). \(direction)¥\(formatAmount(transaction.amount))"
            if let transfer = transaction.transfer {
                // 转账/红包：说清对方与方向，记账管道才会落到 转账/转入/红包 科目（而不是把人名当商户）
                line += Self.transferPhrase(transfer, isIncome: transaction.isIncome, fallbackName: understanding.merchant)
                if let note = transaction.note, !note.isEmpty {
                    line += String(localized: "，说明「\(note)」")
                }
            } else {
                let merchant = transaction.note ?? understanding.merchant ?? understanding.summary
                if let merchant, !merchant.isEmpty {
                    line += String(localized: "，商户「\(merchant)」")
                }
            }
            if let date = transaction.date {
                line += String(localized: "，日期 \(date)")
            }
            lines.append(line)
        }
        if let channel = understanding.paymentChannel {
            lines.append(String(localized: "支付方式：\(channel)"))
        }
        let itemNames = (understanding.items ?? []).compactMap { item -> String? in
            guard let name = item.name else { return nil }
            return "\(name) ¥\(formatAmount(item.amount ?? 0))"
        }
        if !itemNames.isEmpty {
            lines.append(String(localized: "明细：\(itemNames.joined(separator: "；"))"))
        }
        if let caption, !caption.isEmpty {
            lines.append(String(localized: "用户附言：「\(caption)」"))
        }
        return lines.joined(separator: "\n")
    }

    /// 转账/红包短语（第二段文字）：方向×类型四种说法；对方缺失时回落整单商户，再回落「对方」
    static func transferPhrase(_ transfer: HoloVisionTransferInfo, isIncome: Bool, fallbackName: String?) -> String {
        let name = transfer.counterparty ?? fallbackName ?? String(localized: "对方")
        switch (transfer.isRedPacket, isIncome) {
        case (false, false): return String(localized: "，转账给「\(name)」")
        case (false, true): return String(localized: "，收到「\(name)」的转账")
        case (true, false): return String(localized: "，发给「\(name)」的红包")
        case (true, true): return String(localized: "，收到「\(name)」的红包")
        }
    }

    private func formatAmount(_ amount: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: amount)) ?? String(format: "%.2f", amount)
    }

    // MARK: 账户匹配（拍板 6：自动识别微信/支付宝，卡上可改）
    // 匹配规则整体在 FinanceTransactionDraftResolver（方案 §27.2：移出为公共解析器），
    // 这里只是聊天路径的薄壳；固定账户语义见 ReceiptBookingCoordinator。

    private func matchedAccount(for understanding: HoloVisionUnderstanding) -> Account? {
        guard let channel = understanding.paymentChannel, !channel.isEmpty else { return nil }
        switch FinanceTransactionDraftResolver.shared.resolveAccount(channel: channel, choice: .automatic) {
        case .resolved(let id, _, let usedDefault):
            // 落默认账户时返回 nil：聊天确认卡的账户行只在「识别出更合适账户」时高亮（既有口径）
            return usedDefault ? nil : FinanceRepository.shared.findAccount(by: id)
        case .fixedUnavailable, .noAccountAvailable:
            return nil
        }
    }

    // MARK: 防重软检测（拍板 9：只提示不阻断，借鉴 BillDuplicateDetector 口径）
    //
    // 窗口按「创建时间」而非交易日期：用户连拍同一张旧小票时，两笔的交易日期
    // 都是票面旧日期，按日期比对会漏报；「最近创建 + 金额/方向相同」才是
    // 「你可能刚记过这笔」的真实语义。

    private func duplicateHints(for understanding: HoloVisionUnderstanding) async -> [String] {
        let calendar = Calendar.current
        let now = Date()
        guard let createdAfter = calendar.date(byAdding: .day, value: -2, to: now) else { return [] }
        let recentlyCreated = (try? await FinanceRepository.shared.recentlyCreatedTransactions(since: createdAfter)) ?? []

        var hints: [String] = []
        for transaction in understanding.transactions.prefix(3) {
            let amount = Decimal(transaction.amount)
            let hit = recentlyCreated.first { existing in
                guard existing.isReconciliationAdjustment == false else { return false }
                let existingAmount = existing.amount.decimalValue
                let sameDirection = (transaction.isIncome && existing.type == "income")
                    || (!transaction.isIncome && existing.type == "expense")
                return abs(existingAmount - amount) < Decimal(string: "0.005")! && sameDirection
            }
            if let hit {
                let dayText = DateFormatter.localizedString(from: hit.date, dateStyle: .short, timeStyle: .none)
                hints.append(String(localized: "提醒：这笔可能已经记过（\(dayText) ¥\(formatAmount(transaction.amount))），确认前请留意，避免重复。"))
            }
        }
        return hints
    }
}

// MARK: - 确认后账户归位（拍板 6）

extension FinanceRepository {

    /// 近 N 天创建的交易（识图防重软检测窗口；按 createdAt 过滤而非交易日期，
    /// 语义见 duplicateHints 注释）。谓词下推+截断，替代旧「全库物化再内存 filter」
    /// ——旧实现拍一张小票就把上万账单整表搬到主线程，只为找最近两天的几十条
    /// （2026-10-30 性能审计 C5）。
    func recentlyCreatedTransactions(since createdAfter: Date, limit: Int = 200) async throws -> [Transaction] {
        let request = Transaction.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "createdAt >= %@", createdAfter as NSDate),
            FinanceTransactionOccurrencePolicy.occurredPredicate(),
            NSPredicate(format: "deletedAt == nil")
        ])
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
        request.fetchLimit = limit
        return DuplicateRowFilter.deduplicatingCopies(try context.fetch(request))
    }

    /// 截图记账确认后把交易搬到匹配账户：IntentRouter 落库走默认账户，
    /// 识别出的支付通道匹配到更合适账户时只换 account 关系，
    /// 不动分类/金额/统计口径（对余额与统计的影响与用户手动改账户一致）。
    func moveTransactionToAccount(transactionId: UUID, accountId: UUID) async throws {
        guard let transaction = findTransactions(by: [transactionId]).first,
              let account = findAccount(by: accountId) else { return }
        transaction.account = account
        transaction.updatedAt = Date()
        try context.save()
    }
}
