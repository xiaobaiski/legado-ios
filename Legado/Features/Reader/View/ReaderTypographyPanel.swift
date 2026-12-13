import SwiftUI

/// 阅读器液态玻璃排版与外观面板（对标 Legado：字号/字体/加粗/行距/段距/字距/边距/缩进/对齐/亮度/主题/翻页）
public struct ReaderTypographyPanel: View {
    private enum PanelTab: String, CaseIterable, Identifiable {
        case layout = "排版"
        case margin = "边距"
        case appearance = "外观"

        var id: String {
            rawValue
        }
    }

    let config: ReaderConfig
    let importedFonts: [ImportedFont]
    let isAutoPaging: Bool
    let onUpdateConfig: (ReaderConfig) -> Void
    let onSelectCustomFont: (ImportedFont) -> Void
    let onOpenFontImporter: () -> Void
    let onResetConfig: () -> Void
    let onOpenMoreSettings: () -> Void
    let onToggleAutoPage: () -> Void

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedTab: PanelTab = .layout
    @State private var lockHorizontalMargins = false
    @State var draftConfig: ReaderConfig?
    @State var lastLiveCommitAt: Date = .distantPast

    var activeConfig: ReaderConfig {
        draftConfig ?? config
    }

    public init(
        config: ReaderConfig,
        importedFonts: [ImportedFont] = [],
        isAutoPaging: Bool = false,
        onUpdateConfig: @escaping (ReaderConfig) -> Void,
        onSelectCustomFont: @escaping (ImportedFont) -> Void = { _ in },
        onOpenFontImporter: @escaping () -> Void = {},
        onResetConfig: @escaping () -> Void,
        onOpenMoreSettings: @escaping () -> Void,
        onToggleAutoPage: @escaping () -> Void) {
        self.config = config
        self.importedFonts = importedFonts
        self.isAutoPaging = isAutoPaging
        self.onUpdateConfig = onUpdateConfig
        self.onSelectCustomFont = onSelectCustomFont
        self.onOpenFontImporter = onOpenFontImporter
        self.onResetConfig = onResetConfig
        self.onOpenMoreSettings = onOpenMoreSettings
        self.onToggleAutoPage = onToggleAutoPage
    }

    public var body: some View {
        VStack(spacing: 12) {
            Picker("设置分组", selection: $selectedTab) {
                ForEach(PanelTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            ScrollView(showsIndicators: false) {
                switch selectedTab {
                case .layout:
                    layoutControlsSection

                case .margin:
                    marginControlsSection

                case .appearance:
                    appearanceControlsSection
                }
            }
            .frame(maxHeight: horizontalSizeClass == .regular ? 380 : 310)
        }
        .padding(14)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(
                    colorScheme == .dark ? Color.white.opacity(0.15) : Color.white.opacity(0.35),
                    lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .onDisappear {
            commitDraftIfNeeded()
        }
    }
}

// MARK: - 排版控制区

private extension ReaderTypographyPanel {
    var layoutControlsSection: some View {
        VStack(spacing: 12) {
            fontSizeRow
            fontWeightRow
            fontFamilyRow
            spacingSliders
            indentAndAlignmentRow
            pageTurnModeRow
        }
        .padding(.vertical, 2)
    }

    var fontWeightRow: some View {
        HStack(spacing: 8) {
            Text("字重")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ReaderFontWeight.allCases) { weight in
                        let isSelected = activeConfig.fontWeight == weight
                        Button {
                            update {
                                $0.fontWeight = weight
                                $0.isBoldFont = weight.isBoldLike
                            }
                        } label: {
                            Text(weight.rawValue)
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(
                                            isSelected
                                                ? Color.accentColor.opacity(0.15)
                                                : Color.secondary.opacity(0.10)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    var fontSizeRow: some View {
        HStack(spacing: 10) {
            Text("字号")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)

            Button {
                update { $0.fontSize = max($0.fontSize - 1, 12) }
            } label: {
                Image(systemName: "textformat.size.smaller")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Text("\(Int(activeConfig.fontSize))")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .frame(width: 30)

            Button {
                update { $0.fontSize = min($0.fontSize + 1, 36) }
            } label: {
                Image(systemName: "textformat.size.larger")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .tint(.primary)
    }

    var fontFamilyRow: some View {
        let importedPostScriptNames = Set(importedFonts.map(\.postScriptName))

        return HStack(spacing: 8) {
            Text("字体")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    fontChip(title: "系统默认", isSelected: activeConfig.customFontName == nil) {
                        update {
                            $0.customFontName = nil
                            $0.customFontDisplayName = nil
                            $0.fontFamily = .system
                        }
                    }

                    if let customPS = activeConfig.customFontName,
                       !customPS.isEmpty,
                       !importedPostScriptNames.contains(customPS) {
                        fontChip(title: activeConfig.customFontDisplayName ?? customPS, isSelected: true) {
                            onOpenFontImporter()
                        }
                    }

                    ForEach(importedFonts) { font in
                        let isSelected = activeConfig.customFontName == font.postScriptName
                        fontChip(title: font.displayName, isSelected: isSelected) {
                            onSelectCustomFont(font)
                        }
                    }

                    Button(action: onOpenFontImporter) {
                        Label("选择字体", systemImage: "textformat")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule(style: .continuous).fill(Color.accentColor.opacity(0.12)))
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(Color.accentColor.opacity(0.35), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    func fontChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.10)))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(
                            isSelected ? Color.accentColor.opacity(0.4) : unselectedChipBorder,
                            lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    var spacingSliders: some View {
        VStack(spacing: 8) {
            bufferedSliderRow(
                title: "行距",
                valueText: "\(Int(activeConfig.lineSpacing))",
                value: draftBinding { Double($0.lineSpacing) } set: { $0.lineSpacing = CGFloat($1) },
                range: 0 ... 24,
                step: 1)

            bufferedSliderRow(
                title: "段距",
                valueText: "\(Int(activeConfig.paragraphSpacing))",
                value: draftBinding { Double($0.paragraphSpacing) } set: { $0.paragraphSpacing = CGFloat($1) },
                range: 0 ... 32,
                step: 1)

            bufferedSliderRow(
                title: "字距",
                valueText: String(format: "%.1f", activeConfig.letterSpacing),
                value: draftBinding { Double($0.letterSpacing) } set: { $0.letterSpacing = CGFloat($1) },
                range: -1 ... 6,
                step: 0.5)
        }
    }

    var marginControlsSection: some View {
        VStack(spacing: 10) {
            bufferedSliderRow(
                title: "上边距",
                valueText: "\(Int(activeConfig.topMargin))",
                value: draftBinding { Double($0.topMargin) } set: { $0.topMargin = CGFloat($1) },
                range: 0 ... 100,
                step: 2)

            bufferedSliderRow(
                title: "下边距",
                valueText: "\(Int(activeConfig.bottomMargin))",
                value: draftBinding { Double($0.bottomMargin) } set: { $0.bottomMargin = CGFloat($1) },
                range: 0 ... 100,
                step: 2)

            bufferedSliderRow(
                title: "左边距",
                valueText: "\(Int(activeConfig.leftMargin))",
                value: draftBinding { Double($0.leftMargin) } set: {
                    $0.leftMargin = CGFloat($1)
                    if lockHorizontalMargins { $0.rightMargin = CGFloat($1) }
                },
                range: 0 ... 120,
                step: 2)

            bufferedSliderRow(
                title: "右边距",
                valueText: "\(Int(activeConfig.rightMargin))",
                value: draftBinding { Double($0.rightMargin) } set: {
                    $0.rightMargin = CGFloat($1)
                    if lockHorizontalMargins { $0.leftMargin = CGFloat($1) }
                },
                range: 0 ... 120,
                step: 2)

            marginQuickToggles
        }
        .padding(.vertical, 2)
    }

    var marginQuickToggles: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                marginToggleChip(
                    title: "联动左右",
                    icon: lockHorizontalMargins ? "link" : "link.badge.plus",
                    isOn: lockHorizontalMargins) {
                        lockHorizontalMargins.toggle()
                    }

                marginToggleChip(
                    title: "页眉",
                    icon: "rectangle.topthird.inset.filled",
                    isOn: activeConfig.showHeader) {
                        update { $0.showHeader.toggle() }
                }

                marginToggleChip(
                    title: "页脚",
                    icon: "rectangle.bottomthird.inset.filled",
                    isOn: activeConfig.showFooter) {
                        update { $0.showFooter.toggle() }
                }

                let hasDivider = activeConfig.showHeaderDivider || activeConfig.showFooterDivider
                marginToggleChip(title: "分隔线", icon: "minus", isOn: hasDivider) {
                    let next = !hasDivider
                    update {
                        $0.showHeaderDivider = next
                        $0.showFooterDivider = next
                    }
                }
            }
        }
    }

    func marginToggleChip(title: String, icon: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? Color.accentColor : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(isOn ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.10)))
        }
        .buttonStyle(.plain)
    }

    var indentAndAlignmentRow: some View {
        HStack(spacing: 8) {
            Text("缩进")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)

            ForEach([0, 1, 2], id: \.self) { indent in
                let isSelected = activeConfig.paragraphIndent == indent
                let label = indent == 0 ? "无" : "\(indent)字"
                Button {
                    update { $0.paragraphIndent = indent }
                } label: {
                    Text(label)
                        .font(.caption.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.10)))
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 4)

            Button {
                update { $0.isTextJustified.toggle() }
            } label: {
                Label(
                    activeConfig.isTextJustified ? "两端对齐" : "左对齐",
                    systemImage: activeConfig.isTextJustified ? "text.justify" : "text.alignleft")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule(style: .continuous).fill(Color.accentColor.opacity(0.12)))
            }
            .buttonStyle(.plain)
        }
    }

    var pageTurnModeRow: some View {
        HStack(spacing: 8) {
            Text("翻页")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PageTurnMode.allCases) { mode in
                        let isSelected = activeConfig.pageTurnMode == mode
                        Button {
                            update { $0.pageTurnMode = mode }
                        } label: {
                            Text(mode.rawValue)
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(
                                            isSelected
                                                ? Color.accentColor.opacity(0.15)
                                                : Color.secondary.opacity(0.10)))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .stroke(
                                            isSelected ? Color.accentColor.opacity(0.4) : unselectedChipBorder,
                                            lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    func bufferedSliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)

            Slider(value: value, in: range, step: step) { isEditing in
                if !isEditing {
                    commitDraftIfNeeded()
                }
            }
            .tint(.accentColor)

            Text(valueText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .trailing)
        }
    }
}

extension ReaderTypographyPanel {
    var unselectedChipBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.15) : Color.primary.opacity(0.12)
    }

    func update(_ mutate: (inout ReaderConfig) -> Void) {
        var next = draftConfig ?? config
        draftConfig = nil
        mutate(&next)
        onUpdateConfig(next)
    }
}
