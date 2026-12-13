import CoreText
import SwiftUI
import UIKit

/// 单页排版内容呈现视图（支持 6 槽位自定义页眉页脚、正文章节大标题、自定义配色与 CoreText 零冗余绘制）
public struct ReaderPageView: View, Equatable {
    public enum SpineEdge: Sendable {
        case none
        case trailing // 左页右侧紧邻书脊
        case leading  // 右页左侧紧邻书脊
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.page == rhs.page
            && lhs.bookTitle == rhs.bookTitle
            && lhs.totalPages == rhs.totalPages
            && lhs.totalChapters == rhs.totalChapters
            && lhs.maxContentWidth == rhs.maxContentWidth
            && lhs.spineEdge == rhs.spineEdge
            && lhs.config.pageVisualKey == rhs.config.pageVisualKey
    }

    let page: ReaderPage
    let bookTitle: String
    let totalPages: Int
    let totalChapters: Int
    let config: ReaderConfig
    let maxContentWidth: CGFloat?
    let spineEdge: SpineEdge

    public init(
        page: ReaderPage,
        bookTitle: String = "",
        totalPages: Int,
        totalChapters: Int = 1,
        config: ReaderConfig,
        maxContentWidth: CGFloat? = nil,
        spineEdge: SpineEdge = .none) {
        self.page = page
        self.bookTitle = bookTitle
        self.totalPages = totalPages
        self.totalChapters = totalChapters
        self.config = config
        self.maxContentWidth = maxContentWidth
        self.spineEdge = spineEdge
    }

    private var leadingPadding: CGFloat {
        config.leftMargin + (spineEdge == .leading ? 16 : 0)
    }

    private var trailingPadding: CGFloat {
        config.rightMargin + (spineEdge == .trailing ? 16 : 0)
    }

    public var body: some View {
        let topHeight = TextLayoutEngine.effectiveTopMargin(for: config)
        let bottomHeight = TextLayoutEngine.effectiveBottomMargin(for: config)
        let halfCanvasPad = TextLayoutEngine.verticalCanvasPadding / 2
        let textColor = config.effectiveTextColor
        let bgColor = config.effectiveBackgroundColor

        ZStack {
            VStack(spacing: 0) {
                if config.showHeader {
                    VStack(spacing: 3) {
                        tipBarRow(
                            left: config.tipConfig.headerLeft,
                            center: config.tipConfig.headerCenter,
                            right: config.tipConfig.headerRight,
                            textColor: textColor)

                        if config.showHeaderDivider {
                            Rectangle()
                                .fill(textColor.opacity(0.14))
                                .frame(height: 0.5)
                        }
                    }
                    .frame(maxWidth: maxContentWidth ?? .infinity)
                    .padding(.leading, leadingPadding)
                    .padding(.trailing, trailingPadding)
                    .padding(.bottom, 2)
                    .frame(height: topHeight, alignment: .bottom)
                } else {
                    Spacer().frame(height: topHeight)
                }

                let extraTitleTop = (page.titlePrefixLength > 0 && config.titleStyle.alignment != .hidden)
                    ? config.titleStyle.topSpacing
                    : 0
                CoreTextPageCanvas(
                    content: page.contentText,
                    titlePrefixLength: page.titlePrefixLength,
                    config: config)
                    .frame(maxWidth: maxContentWidth ?? .infinity, maxHeight: .infinity)
                    .padding(.leading, leadingPadding)
                    .padding(.trailing, trailingPadding)
                    .padding(.top, halfCanvasPad + extraTitleTop)
                    .padding(.bottom, halfCanvasPad)

                if config.showFooter {
                    VStack(spacing: 3) {
                        if config.showFooterDivider {
                            Rectangle()
                                .fill(textColor.opacity(0.14))
                                .frame(height: 0.5)
                        }

                        tipBarRow(
                            left: config.tipConfig.footerLeft,
                            center: config.tipConfig.footerCenter,
                            right: config.tipConfig.footerRight,
                            textColor: textColor)
                    }
                    .frame(maxWidth: maxContentWidth ?? .infinity)
                    .padding(.leading, leadingPadding)
                    .padding(.trailing, trailingPadding)
                    .padding(.top, 2)
                    .frame(height: bottomHeight, alignment: .top)
                } else {
                    Spacer().frame(height: bottomHeight)
                }
            }

            if spineEdge != .none {
                spineShadowOverlay
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(bgColor)
        .ignoresSafeArea()
    }

    private func tipBarRow(
        left: ReadTipItem,
        center: ReadTipItem,
        right: ReadTipItem,
        textColor: Color) -> some View {
        let fontSize = config.tipConfig.tipFontSize
        let foreground = textColor.opacity(0.50)

        return HStack(spacing: 8) {
            tipSlotView(left, fontSize: fontSize, color: foreground)
                .frame(maxWidth: .infinity, alignment: .leading)

            if center != .none {
                tipSlotView(center, fontSize: fontSize, color: foreground)
                    .frame(maxWidth: .infinity, alignment: .center)
            }

            tipSlotView(right, fontSize: fontSize, color: foreground)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private func tipSlotView(_ item: ReadTipItem, fontSize: CGFloat, color: Color) -> some View {
        switch item {
        case .none:
            EmptyView()

        case .bookTitle:
            let displayBookTitle = config.chineseConversion == .none
                ? bookTitle
                : config.chineseConversion.convert(bookTitle)
            Text(displayBookTitle)
                .font(.system(size: fontSize))
                .foregroundStyle(color)

        case .chapterTitle:
            Text(page.chapterTitle)
                .font(.system(size: fontSize))
                .foregroundStyle(color)

        case .time:
            LiveClockTipView(fontSize: fontSize, color: color)

        case .battery:
            LiveBatteryTipView(fontSize: fontSize, color: color)

        case .pageAndTotal:
            Text("\(page.pageIndex + 1)/\(max(totalPages, 1))")
                .font(.system(size: fontSize).monospacedDigit())
                .foregroundStyle(color)

        case .chapterProgress:
            let pct = Int(round(Double(page.pageIndex + 1) / Double(max(totalPages, 1)) * 100))
            Text("\(pct)%")
                .font(.system(size: fontSize).monospacedDigit())
                .foregroundStyle(color)

        case .bookProgress:
            Text(bookProgressPercent)
                .font(.system(size: fontSize).monospacedDigit())
                .foregroundStyle(color)

        case .chapterIndex:
            Text("\(page.chapterIndex + 1)/\(max(totalChapters, 1))")
                .font(.system(size: fontSize).monospacedDigit())
                .foregroundStyle(color)

        case .remainingPages:
            let left = max(totalPages - page.pageIndex - 1, 0)
            Text(left == 0 ? "本章末页" : "余\(left)页")
                .font(.system(size: fontSize).monospacedDigit())
                .foregroundStyle(color)
        }
    }

    private var bookProgressPercent: String {
        let safeChapters = max(totalChapters, 1)
        let safePages = max(totalPages, 1)
        let chapterBase = Double(page.chapterIndex) / Double(safeChapters)
        let inChapter = Double(page.pageIndex + 1) / Double(safePages) / Double(safeChapters)
        let total = min(max((chapterBase + inChapter) * 100.0, 0), 100)
        return String(format: "%.1f%%", total)
    }

    @ViewBuilder
    private var spineShadowOverlay: some View {
        let shadowAlpha = config.isEffectiveDark ? 0.22 : 0.06
        HStack(spacing: 0) {
            if spineEdge == .leading {
                LinearGradient(
                    colors: [Color.black.opacity(shadowAlpha), .clear],
                    startPoint: .leading,
                    endPoint: .trailing)
                    .frame(width: 18)
                Spacer()
            } else if spineEdge == .trailing {
                Spacer()
                LinearGradient(
                    colors: [.clear, Color.black.opacity(shadowAlpha)],
                    startPoint: .leading,
                    endPoint: .trailing)
                    .frame(width: 18)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct LiveClockTipView: View {
    let fontSize: CGFloat
    let color: Color

    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(context.date, format: .dateTime.hour().minute())
                .font(.system(size: fontSize).monospacedDigit())
                .foregroundStyle(color)
        }
    }
}

private struct LiveBatteryTipView: View {
    let fontSize: CGFloat
    let color: Color
    @ObservedObject private var monitor = BatteryMonitor.shared

    var body: some View {
        Group {
            if monitor.level >= 0 {
                HStack(spacing: 3) {
                    Image(systemName: Self.batterySymbol(for: monitor.level))
                    Text("\(Int(round(monitor.level * 100)))%")
                }
                .font(.system(size: fontSize).monospacedDigit())
                .foregroundStyle(color)
            }
        }
        .onAppear { monitor.acquire() }
        .onDisappear { monitor.release() }
    }

    private static func batterySymbol(for level: Float) -> String {
        switch level {
        case ..<0.15: return "battery.0percent"
        case ..<0.40: return "battery.25percent"
        case ..<0.65: return "battery.50percent"
        case ..<0.90: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

@MainActor
enum ReaderBatteryMonitoringController {
    static func stopMonitoring() {
        BatteryMonitor.shared.forceStop()
    }
}

@MainActor
private final class BatteryMonitor: ObservableObject {
    static let shared = BatteryMonitor()
    @Published private(set) var level: Float = -1
    nonisolated(unsafe) private var observer: NSObjectProtocol?
    private var activeSubscribers = 0

    func acquire() {
        activeSubscribers += 1
        if !UIDevice.current.isBatteryMonitoringEnabled {
            UIDevice.current.isBatteryMonitoringEnabled = true
        }
        level = UIDevice.current.batteryLevel
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: UIDevice.batteryLevelDidChangeNotification,
                object: nil,
                queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.level = UIDevice.current.batteryLevel
                }
            }
        }
    }

    func release() {
        guard activeSubscribers > 0 else { return }
        activeSubscribers -= 1
        if activeSubscribers == 0 {
            forceStop()
        }
    }

    func forceStop() {
        activeSubscribers = 0
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        if UIDevice.current.isBatteryMonitoringEnabled {
            UIDevice.current.isBatteryMonitoringEnabled = false
        }
    }
}
