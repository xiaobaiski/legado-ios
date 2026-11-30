import SwiftUI
import UIKit

// MARK: - ReaderConfig 计算属性、字体解析与分页差异检查扩展

extension ReaderConfig {
    public static let defaultConfig = ReaderConfig()

    /// 当前生效背景色（自定义主题自动取 `customBackgroundHex`）
    public var effectiveBackgroundColor: Color {
        theme == .custom
            ? HexColorCodec.color(from: customBackgroundHex, fallback: theme.backgroundColor)
            : theme.backgroundColor
    }

    /// 当前生效正文颜色（自定义主题自动取 `customTextHex`）
    public var effectiveTextColor: Color {
        theme == .custom
            ? HexColorCodec.color(from: customTextHex, fallback: theme.textColor)
            : theme.textColor
    }

    /// 当前主题是否属于暗色（用于同步阅读器 HUD/弹窗暗黑外观与夜间模式判断）
    public var isEffectiveDark: Bool {
        theme == .custom ? HexColorCodec.isDarkColor(hex: customBackgroundHex) : theme.isDark
    }

    /// 一键切换阅读器日间 / 夜间模式（自动记忆上一次日间与夜间主题配色，支持自定义主题）
    public mutating func toggleNightMode() {
        let customDark = HexColorCodec.isDarkColor(hex: customBackgroundHex)
        if isEffectiveDark {
            lastDarkTheme = theme
            let savedLightValid = lastLightTheme == .custom ? !customDark : !lastLightTheme.isDark
            theme = savedLightValid ? lastLightTheme : .paper
        } else {
            lastLightTheme = theme
            let savedDarkValid = lastDarkTheme == .custom ? customDark : lastDarkTheme.isDark
            theme = savedDarkValid ? lastDarkTheme : .dark
        }
    }

    /// 切换主题并同步更新日间/夜间记忆主题
    public mutating func applyTheme(_ newTheme: ReaderTheme) {
        theme = newTheme
        let dark = (newTheme == .custom) ? HexColorCodec.isDarkColor(hex: customBackgroundHex) : newTheme.isDark
        if dark {
            lastDarkTheme = newTheme
        } else {
            lastLightTheme = newTheme
        }
    }

    /// 判断给定画布尺寸下是否启用 iPad 横屏大屏双页并排阅读
    public func isDualPageActive(for bounds: CGRect) -> Bool {
        enableIPadDualPage && pageTurnMode != .scroll && bounds.width >= 820 && bounds.width >= bounds.height
    }

    /// 解析当前最终使用的 UIFont（优先自定义本地字体 + 精细字重，失败回退系统字体）
    public func resolvedUIFont(size: CGFloat? = nil, isBold: Bool? = nil) -> UIFont {
        let targetSize = size ?? fontSize
        let targetBold = isBold ?? (isBoldFont || fontWeight.isBoldLike)
        if let customName = customFontName, !customName.isEmpty,
           let baseFont = UIFont(name: customName, size: targetSize) {
            if targetBold,
               let boldDescriptor = baseFont.fontDescriptor.withSymbolicTraits(.traitBold) {
                return UIFont(descriptor: boldDescriptor, size: targetSize)
            }
            return baseFont
        }
        let effectiveWeight: ReaderFontWeight? = isBold == true ? .bold : (isBoldFont ? .semibold : fontWeight)
        return fontFamily.uiFont(size: targetSize, isBold: targetBold, weight: effectiveWeight)
    }

    /// 解析当前最终使用的 SwiftUI Font
    public func resolvedSwiftUIFont(size: CGFloat? = nil, isBold: Bool? = nil) -> Font {
        Font(resolvedUIFont(size: size, isBold: isBold))
    }

    /// 仅包含影响正文与页眉页脚绘制结果的视觉字段（过滤亮度、护眼暖光、翻页速度与交互偏好）
    public var pageVisualKey: ReaderPageVisualKey {
        ReaderPageVisualKey(config: self)
    }

    /// 仅包含影响 CoreText 分页与正文章节切分的排版字段
    public var paginationKey: ReaderPaginationKey {
        ReaderPaginationKey(config: self)
    }

    /// 判断变更是否影响排版分页（用于决定是否需要重新执行 CoreText 分页）
    public func requiresRepagination(comparedTo other: ReaderConfig) -> Bool {
        paginationKey != other.paginationKey
    }
}

/// 隔离亮度/暖光/按键等非画面重绘参数，避免拖动滑块触发全量 SwiftUI/UIKit 重绘
public struct ReaderPageVisualKey: Equatable, Hashable, Sendable {
    public let fontFamily: ReaderFontFamily
    public let customFontName: String?
    public let fontSize: CGFloat
    public let fontWeight: ReaderFontWeight
    public let isBoldFont: Bool
    public let lineSpacing: CGFloat
    public let paragraphSpacing: CGFloat
    public let letterSpacing: CGFloat
    public let paragraphIndent: Int
    public let isTextJustified: Bool
    public let theme: ReaderTheme
    public let customBackgroundHex: String
    public let customTextHex: String
    public let leftMargin: CGFloat
    public let rightMargin: CGFloat
    public let topMargin: CGFloat
    public let bottomMargin: CGFloat
    public let showHeader: Bool
    public let showFooter: Bool
    public let showHeaderDivider: Bool
    public let showFooterDivider: Bool
    public let titleStyle: ChapterTitleStyleConfig
    public let tipConfig: HeaderFooterTipConfig
    public let chineseConversion: ChineseConversionMode

    public init(config: ReaderConfig) {
        self.fontFamily = config.fontFamily
        self.customFontName = config.customFontName
        self.fontSize = config.fontSize
        self.fontWeight = config.fontWeight
        self.isBoldFont = config.isBoldFont
        self.lineSpacing = config.lineSpacing
        self.paragraphSpacing = config.paragraphSpacing
        self.letterSpacing = config.letterSpacing
        self.paragraphIndent = config.paragraphIndent
        self.isTextJustified = config.isTextJustified
        self.theme = config.theme
        self.customBackgroundHex = config.customBackgroundHex
        self.customTextHex = config.customTextHex
        self.leftMargin = config.leftMargin
        self.rightMargin = config.rightMargin
        self.topMargin = config.topMargin
        self.bottomMargin = config.bottomMargin
        self.showHeader = config.showHeader
        self.showFooter = config.showFooter
        self.showHeaderDivider = config.showHeaderDivider
        self.showFooterDivider = config.showFooterDivider
        self.titleStyle = config.titleStyle
        self.tipConfig = config.tipConfig
        self.chineseConversion = config.chineseConversion
    }
}

/// 仅追踪真正改变正文分页边界的排版与净化参数
public struct ReaderPaginationKey: Equatable, Hashable, Sendable {
    public let fontFamily: ReaderFontFamily
    public let customFontName: String?
    public let fontSize: CGFloat
    public let fontWeight: ReaderFontWeight
    public let isBoldFont: Bool
    public let lineSpacing: CGFloat
    public let paragraphSpacing: CGFloat
    public let letterSpacing: CGFloat
    public let paragraphIndent: Int
    public let isTextJustified: Bool
    public let leftMargin: CGFloat
    public let rightMargin: CGFloat
    public let topMargin: CGFloat
    public let bottomMargin: CGFloat
    public let showHeader: Bool
    public let showFooter: Bool
    public let showHeaderDivider: Bool
    public let showFooterDivider: Bool
    public let titleStyle: ChapterTitleStyleConfig
    public let tipFontSize: CGFloat
    public let chineseConversion: ChineseConversionMode
    public let enableIPadDualPage: Bool
    public let enableReplaceRule: Bool
    public let removeSameTitle: Bool
    public let reSegment: Bool
    public let isScrollMode: Bool

    public init(config: ReaderConfig) {
        self.fontFamily = config.fontFamily
        self.customFontName = config.customFontName
        self.fontSize = config.fontSize
        self.fontWeight = config.fontWeight
        self.isBoldFont = config.isBoldFont
        self.lineSpacing = config.lineSpacing
        self.paragraphSpacing = config.paragraphSpacing
        self.letterSpacing = config.letterSpacing
        self.paragraphIndent = config.paragraphIndent
        self.isTextJustified = config.isTextJustified
        self.leftMargin = config.leftMargin
        self.rightMargin = config.rightMargin
        self.topMargin = config.topMargin
        self.bottomMargin = config.bottomMargin
        self.showHeader = config.showHeader
        self.showFooter = config.showFooter
        self.showHeaderDivider = config.showHeaderDivider
        self.showFooterDivider = config.showFooterDivider
        self.titleStyle = config.titleStyle
        self.tipFontSize = config.tipConfig.tipFontSize
        self.chineseConversion = config.chineseConversion
        self.enableIPadDualPage = config.enableIPadDualPage
        self.enableReplaceRule = config.enableReplaceRule
        self.removeSameTitle = config.removeSameTitle
        self.reSegment = config.reSegment
        self.isScrollMode = config.pageTurnMode == .scroll
    }
}
