import CoreText
import Foundation
import UIKit

/// 与排版及全文检索共用的标准化章节全文载体
public struct PaginatedFullText: Sendable {
    public let fullText: String
    public let titlePrefixLength: Int
    public let displayTitle: String

    public init(fullText: String, titlePrefixLength: Int, displayTitle: String) {
        self.fullText = fullText
        self.titlePrefixLength = titlePrefixLength
        self.displayTitle = displayTitle
    }
}

/// 基于 CoreText 的高性能非阻塞分页排版引擎（支持正文章节大标题排版、CTFramesetter 预热缓存与协作式取消）
public final class TextLayoutEngine: Sendable {
    public static let shared = TextLayoutEngine()
    public static let verticalCanvasPadding: CGFloat = 6
    private static let paragraphTrimChars = CharacterSet(charactersIn: " \t\u{3000}\u{00A0}\r")
    private let framesetterCache = FramesetterCache()

    public init() {}

    /// 清空 CTFramesetter 渲染缓存（如规则修改或内存告警时调用）
    public func clearRenderCache() {
        framesetterCache.clear()
    }

    /// 预热指定单页的 CoreText 排版框架，让后续翻页实现零卡顿直出
    public func warmFramesetter(for page: ReaderPage, config: ReaderConfig) {
        _ = cachedFramesetter(
            content: page.contentText,
            titlePrefixLength: page.titlePrefixLength,
            config: config)
    }

    /// 读取或构建并缓存单页 CTFramesetter（线程安全，供预热与主线程绘制共享）
    public func cachedFramesetter(
        content: String,
        titlePrefixLength: Int,
        config: ReaderConfig) -> CTFramesetter? {
        guard !content.isEmpty else { return nil }
        let cacheKey = Self.framesetterKey(content: content, titlePrefixLength: titlePrefixLength, config: config)
        if let hit = framesetterCache.object(forKey: cacheKey) {
            return hit
        }
        let attributed = createAttributedString(
            content: content,
            config: config,
            titlePrefixLength: titlePrefixLength)
        guard attributed.length > 0 else { return nil }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        framesetterCache.setObject(framesetter, forKey: cacheKey)
        return framesetter
    }

    /// 计算与 ReaderPageView 严格像素对齐的有效页眉高度
    public static func effectiveTopMargin(for config: ReaderConfig) -> CGFloat {
        let minHeader = max(config.tipConfig.tipFontSize + 11, 22)
        return config.showHeader ? max(config.topMargin, minHeader) : config.topMargin
    }

    /// 计算与 ReaderPageView 严格像素对齐的有效页脚高度
    public static func effectiveBottomMargin(for config: ReaderConfig) -> CGFloat {
        let minFooter = max(config.tipConfig.tipFontSize + 9, 20)
        return config.showFooter ? max(config.bottomMargin, minFooter) : config.bottomMargin
    }

    /// 规范化章节文本（Legado 去重标题 + 智能重分段 + 替换净化规则 + 繁简转换 + 统一段首缩进）
    public func normalizeContent(
        _ content: String,
        chapterTitle: String? = nil,
        bookName: String? = nil,
        bookOrigin: String? = nil,
        config: ReaderConfig) -> String {
        let purified = PurifyContentUseCase.shared.processContent(
            content,
            bookName: bookName,
            chapterTitle: chapterTitle,
            sourceUrl: bookOrigin,
            enableReplace: config.enableReplaceRule,
            removeSameTitle: config.removeSameTitle,
            reSegment: config.reSegment)

        let converted = config.chineseConversion.convert(purified)
        let indentPrefix = String(repeating: "\u{3000}", count: max(0, min(config.paragraphIndent, 4)))

        let paragraphs = converted
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: Self.paragraphTrimChars) }
            .filter { !$0.isEmpty }

        if paragraphs.isEmpty {
            return converted
        }
        return paragraphs.map { indentPrefix + $0 }.joined(separator: "\n")
    }

    /// 构造与分页坐标系完全一致的正文全文（供分页器与书内全文搜索共用）
    public func buildPaginatedFullText(
        chapterTitle: String,
        content: String,
        config: ReaderConfig,
        bookName: String? = nil,
        bookOrigin: String? = nil) -> PaginatedFullText {
        let purifiedTitle = PurifyContentUseCase.shared.purifyTitle(
            chapterTitle,
            bookName: bookName,
            sourceUrl: bookOrigin,
            enableReplace: config.enableReplaceRule)
        let displayTitle = config.chineseConversion.convert(purifiedTitle)
        let normalized = normalizeContent(
            content,
            chapterTitle: chapterTitle,
            bookName: bookName,
            bookOrigin: bookOrigin,
            config: config)
        let convertedTitle = displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let includeBodyTitle = config.titleStyle.alignment != .hidden && !convertedTitle.isEmpty
        let fullText = includeBodyTitle ? "\(convertedTitle)\n\(normalized)" : normalized
        let titlePrefixLength = includeBodyTitle ? ((convertedTitle + "\n") as NSString).length : 0
        return PaginatedFullText(
            fullText: fullText,
            titlePrefixLength: titlePrefixLength,
            displayTitle: displayTitle)
    }

    /// 将整章文本依据屏幕可视区域和排版配置精确切割为多个 ReaderPage（首部按 `titleStyle` 渲染章节大标题）
    public func paginate(
        chapterTitle: String,
        content: String,
        chapterIndex: Int,
        bounds: CGRect,
        config: ReaderConfig,
        bookName: String? = nil,
        bookOrigin: String? = nil,
        shouldCancel: (@Sendable () -> Bool)? = nil) -> [ReaderPage] {
        if shouldCancel?() == true { return [] }
        let built = buildPaginatedFullText(
            chapterTitle: chapterTitle,
            content: content,
            config: config,
            bookName: bookName,
            bookOrigin: bookOrigin)
        if shouldCancel?() == true { return [] }
        let displayTitle = built.displayTitle

        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return [
                ReaderPage(
                    pageIndex: 0,
                    chapterIndex: chapterIndex,
                    chapterTitle: displayTitle,
                    textRange: NSRange(location: 0, length: 0),
                    contentText: displayTitle.isEmpty ? "本章内容为空" : displayTitle),
            ]
        }

        let renderRect = contentRenderRect(for: bounds, config: config)
        let attrString = createAttributedString(
            content: built.fullText,
            config: config,
            titlePrefixLength: built.titlePrefixLength)
        let topOffset = (built.titlePrefixLength > 0 && config.titleStyle.alignment != .hidden)
            ? config.titleStyle.topSpacing
            : 0

        let request = PageSliceRequest(
            attrString: attrString,
            chapterTitle: displayTitle,
            chapterIndex: chapterIndex,
            renderRect: renderRect,
            chapterTitlePrefixLength: built.titlePrefixLength,
            firstPageTopOffset: topOffset)
        let pages = slicePages(request: request, shouldCancel: shouldCancel)
        if shouldCancel?() == true { return [] }

        if pages.isEmpty {
            return [
                ReaderPage(
                    pageIndex: 0,
                    chapterIndex: chapterIndex,
                    chapterTitle: displayTitle,
                    textRange: NSRange(location: 0, length: 0),
                    contentText: built.fullText),
            ]
        }
        return pages
    }

    private func slicePages(
        request: PageSliceRequest,
        shouldCancel: (@Sendable () -> Bool)?) -> [ReaderPage] {
        let framesetter = CTFramesetterCreateWithAttributedString(request.attrString as CFAttributedString)
        let path = CGPath(rect: request.renderRect, transform: nil)
        let firstHeight = max(request.renderRect.height - max(request.firstPageTopOffset, 0), 80)
        let firstPath = request.firstPageTopOffset > 0
            ? CGPath(rect: CGRect(x: 0, y: 0, width: request.renderRect.width, height: firstHeight), transform: nil)
            : path
        let nsText = request.attrString.string as NSString
        let totalLength = request.attrString.length

        var pages: [ReaderPage] = []
        var textPos = 0
        var pageIndex = 0

        while textPos < totalLength {
            if shouldCancel?() == true {
                return []
            }
            let activePath = (textPos == 0) ? firstPath : path
            var frame = CTFramesetterCreateFrame(framesetter, CFRange(location: textPos, length: 0), activePath, nil)
            var visibleRange = CTFrameGetVisibleStringRange(frame)
            if visibleRange.length == 0, textPos == 0, request.firstPageTopOffset > 0 {
                frame = CTFramesetterCreateFrame(framesetter, CFRange(location: textPos, length: 0), path, nil)
                visibleRange = CTFrameGetVisibleStringRange(frame)
            }

            let nsRange: NSRange
            if visibleRange.length > 0 {
                nsRange = NSRange(location: visibleRange.location, length: visibleRange.length)
            } else {
                // 防止单字符/段落过高导致 CTFrame 返回 0 长度而截断后文，强制至少推进一个完整字形簇
                let fallback = nsText.rangeOfComposedCharacterSequence(at: textPos)
                guard fallback.length > 0 else { break }
                nsRange = fallback
            }

            let pageTitlePrefix = max(0, min(request.chapterTitlePrefixLength - nsRange.location, nsRange.length))
            pages.append(ReaderPage(
                pageIndex: pageIndex,
                chapterIndex: request.chapterIndex,
                chapterTitle: request.chapterTitle,
                textRange: nsRange,
                contentText: nsText.substring(with: nsRange),
                titlePrefixLength: pageTitlePrefix))

            textPos = nsRange.location + nsRange.length
            pageIndex += 1
        }
        return pages
    }

    /// 计算除去上下左右边距的实际排版矩阵（严格按 leftMargin / rightMargin / topMargin / bottomMargin 像素级对齐）
    public func contentRenderRect(for bounds: CGRect, config: ReaderConfig) -> CGRect {
        let renderWidth: CGFloat
        if config.isDualPageActive(for: bounds) {
            let centerGutter: CGFloat = 32
            let singleColumnWidth = (bounds.width - centerGutter) / 2
            renderWidth = max(singleColumnWidth - config.leftMargin - config.rightMargin, 120)
        } else {
            renderWidth = max(bounds.width - config.leftMargin - config.rightMargin, 120)
        }
        let topReserve = Self.effectiveTopMargin(for: config)
        let bottomReserve = Self.effectiveBottomMargin(for: config)
        let renderHeight = max(bounds.height - topReserve - bottomReserve - Self.verticalCanvasPadding, 100)
        return CGRect(x: 0, y: 0, width: renderWidth, height: renderHeight)
    }

    /// 构造具备中文段落特征与正文章节大标题的排版富文本（分页与 CoreText 页面绘制共用，保证像素级一致）
    public func createAttributedString(
        title _: String = "",
        content: String,
        config: ReaderConfig,
        titlePrefixLength: Int = 0) -> NSAttributedString {
        let font = config.resolvedUIFont()
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = config.lineSpacing
        paragraphStyle.paragraphSpacing = config.paragraphSpacing
        paragraphStyle.alignment = config.isTextJustified ? .justified : .left
        paragraphStyle.lineBreakMode = .byWordWrapping

        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraphStyle,
            .foregroundColor: UIColor(config.effectiveTextColor),
        ]
        if config.letterSpacing != 0 {
            attributes[.kern] = config.letterSpacing
        }

        let mutable = NSMutableAttributedString(string: content, attributes: attributes)

        let clampedTitleLen = min(max(titlePrefixLength, 0), mutable.length)
        if clampedTitleLen > 0, config.titleStyle.alignment != .hidden {
            let titleFont = config.resolvedUIFont(
                size: config.fontSize + config.titleStyle.sizeDelta,
                isBold: true)
            let titleParagraph = NSMutableParagraphStyle()
            titleParagraph.alignment = config.titleStyle.alignment == .center ? .center : .left
            titleParagraph.paragraphSpacingBefore = config.titleStyle.topSpacing
            titleParagraph.paragraphSpacing = config.titleStyle.bottomSpacing
            titleParagraph.lineSpacing = max(config.lineSpacing * 0.6, 4)

            mutable.addAttributes([
                .font: titleFont,
                .paragraphStyle: titleParagraph,
            ], range: NSRange(location: 0, length: clampedTitleLen))
        }
        return mutable
    }

    private static func framesetterKey(
        content: String,
        titlePrefixLength: Int,
        config: ReaderConfig) -> String {
        let style = config.titleStyle
        return [
            config.fontFamily.rawValue,
            config.customFontName ?? "",
            "\(config.fontSize)",
            config.fontWeight.rawValue,
            config.isBoldFont ? "1" : "0",
            "\(config.lineSpacing)",
            "\(config.paragraphSpacing)",
            "\(config.letterSpacing)",
            config.isTextJustified ? "1" : "0",
            config.theme.rawValue,
            config.customTextHex,
            style.alignment.rawValue,
            "\(style.sizeDelta)",
            "\(style.topSpacing)",
            "\(style.bottomSpacing)",
            "\(titlePrefixLength)",
            content,
        ].joined(separator: "|")
    }
}

private struct PageSliceRequest {
    let attrString: NSAttributedString
    let chapterTitle: String
    let chapterIndex: Int
    let renderRect: CGRect
    let chapterTitlePrefixLength: Int
    let firstPageTopOffset: CGFloat
}

private final class FramesetterBox: NSObject {
    let value: CTFramesetter

    init(_ value: CTFramesetter) {
        self.value = value
    }
}

private final class FramesetterCache: @unchecked Sendable {
    private let cache: NSCache<NSString, FramesetterBox> = {
        let storage = NSCache<NSString, FramesetterBox>()
        storage.countLimit = 48
        return storage
    }()

    func object(forKey key: String) -> CTFramesetter? {
        cache.object(forKey: key as NSString)?.value
    }

    func setObject(_ value: CTFramesetter, forKey key: String) {
        cache.setObject(FramesetterBox(value), forKey: key as NSString)
    }

    func clear() {
        cache.removeAllObjects()
    }
}
