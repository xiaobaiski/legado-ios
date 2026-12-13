import CoreText
import SwiftUI
import UIKit

/// CoreText 同步排版绘制画布（仅在内容、标题长度或排版参数实际变化时重建 CTFramesetter）
struct CoreTextPageCanvas: UIViewRepresentable {
    let content: String
    let titlePrefixLength: Int
    let config: ReaderConfig

    func makeUIView(context _: Context) -> CoreTextDrawView {
        let view = CoreTextDrawView()
        view.backgroundColor = UIColor(config.effectiveBackgroundColor)
        view.isOpaque = true
        view.contentMode = .redraw
        return view
    }

    func updateUIView(_ uiView: CoreTextDrawView, context _: Context) {
        uiView.updateIfNeeded(
            content: content,
            titlePrefixLength: titlePrefixLength,
            config: config)
    }
}

final class CoreTextDrawView: UIView {
    private struct RenderKey: Equatable {
        let content: String
        let titlePrefixLength: Int
        let fontFamily: ReaderFontFamily
        let customFontName: String?
        let fontSize: CGFloat
        let fontWeight: ReaderFontWeight
        let isBoldFont: Bool
        let lineSpacing: CGFloat
        let paragraphSpacing: CGFloat
        let letterSpacing: CGFloat
        let isTextJustified: Bool
        let theme: ReaderTheme
        let customBackgroundHex: String
        let customTextHex: String
        let titleStyle: ChapterTitleStyleConfig
    }

    private var lastKey: RenderKey?
    private var cachedFramesetter: CTFramesetter?
    private var cachedFrame: CTFrame?
    private var cachedFrameSize: CGSize = .zero

    func updateIfNeeded(
        content: String,
        titlePrefixLength: Int,
        config: ReaderConfig) {
        let key = RenderKey(
            content: content,
            titlePrefixLength: titlePrefixLength,
            fontFamily: config.fontFamily,
            customFontName: config.customFontName,
            fontSize: config.fontSize,
            fontWeight: config.fontWeight,
            isBoldFont: config.isBoldFont,
            lineSpacing: config.lineSpacing,
            paragraphSpacing: config.paragraphSpacing,
            letterSpacing: config.letterSpacing,
            isTextJustified: config.isTextJustified,
            theme: config.theme,
            customBackgroundHex: config.customBackgroundHex,
            customTextHex: config.customTextHex,
            titleStyle: config.titleStyle)
        guard key != lastKey else { return }
        lastKey = key
        backgroundColor = UIColor(config.effectiveBackgroundColor)
        cachedFramesetter = TextLayoutEngine.shared.cachedFramesetter(
            content: content,
            titlePrefixLength: titlePrefixLength,
            config: config)
        cachedFrame = nil
        cachedFrameSize = .zero
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if let bgColor = backgroundColor {
            context.setFillColor(bgColor.cgColor)
            context.fill(rect)
        }
        guard let framesetter = cachedFramesetter else { return }

        if cachedFrame == nil || cachedFrameSize != bounds.size {
            // 底部向下预留 24pt 余量，避免高分屏亚像素舍入导致 CTFrame 吞掉最后一行正文
            let drawRect = CGRect(x: 0, y: -24, width: bounds.width, height: bounds.height + 24)
            let path = CGPath(rect: drawRect, transform: nil)
            cachedFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
            cachedFrameSize = bounds.size
        }
        guard let frame = cachedFrame else { return }

        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1.0, y: -1.0)
        CTFrameDraw(frame, context)
        context.restoreGState()
    }
}

/// iPad 大屏双页并排阅读视图（左右双栏 + 拟真纸书中央书脊柔光折痕，宽度与 TextLayoutEngine 精确一致）
public struct ReaderDualPageSpreadView: View, Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.leftPage == rhs.leftPage
            && lhs.rightPage == rhs.rightPage
            && lhs.bookTitle == rhs.bookTitle
            && lhs.totalPages == rhs.totalPages
            && lhs.totalChapters == rhs.totalChapters
            && lhs.config.pageVisualKey == rhs.config.pageVisualKey
    }

    let leftPage: ReaderPage
    let rightPage: ReaderPage?
    let bookTitle: String
    let totalPages: Int
    let totalChapters: Int
    let config: ReaderConfig

    public init(
        leftPage: ReaderPage,
        rightPage: ReaderPage?,
        bookTitle: String = "",
        totalPages: Int,
        totalChapters: Int,
        config: ReaderConfig) {
        self.leftPage = leftPage
        self.rightPage = rightPage
        self.bookTitle = bookTitle
        self.totalPages = totalPages
        self.totalChapters = totalChapters
        self.config = config
    }

    public var body: some View {
        HStack(spacing: 0) {
            ReaderPageView(
                page: leftPage,
                bookTitle: bookTitle,
                totalPages: totalPages,
                totalChapters: totalChapters,
                config: config,
                spineEdge: .trailing)
                .equatable()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let rightPage {
                ReaderPageView(
                    page: rightPage,
                    bookTitle: bookTitle,
                    totalPages: totalPages,
                    totalChapters: totalChapters,
                    config: config,
                    spineEdge: .leading)
                    .equatable()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                config.effectiveBackgroundColor
                    .overlay(alignment: .leading) {
                        LinearGradient(
                            colors: [Color.black.opacity(config.isEffectiveDark ? 0.22 : 0.06), .clear],
                            startPoint: .leading,
                            endPoint: .trailing)
                            .frame(width: 18)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
            }
        }
        .overlay {
            Rectangle()
                .fill(config.effectiveTextColor.opacity(0.08))
                .frame(width: 0.5)
                .padding(.vertical, 28)
        }
        .background(config.effectiveBackgroundColor)
        .ignoresSafeArea()
    }
}
