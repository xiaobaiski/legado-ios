import SwiftUI

// MARK: - 外观与快捷开关区

extension ReaderTypographyPanel {
    var appearanceControlsSection: some View {
        VStack(spacing: 14) {
            brightnessSection
            warmthSliderSection
            themesGridSection
            quickToggleButtons
            footerActionRow
        }
        .padding(.vertical, 2)
    }

    private var warmthSliderSection: some View {
        let warmth = activeConfig.eyeProtectionWarmth
        return HStack(spacing: 10) {
            Image(systemName: "eye")
                .font(.caption)
                .foregroundStyle(.orange)

            Slider(
                value: throttledAppearanceBinding(
                    get: { activeConfig.eyeProtectionWarmth },
                    set: { $0.eyeProtectionWarmth = $1 }),
                in: 0 ... 0.45,
                step: 0.05) { isEditing in
                    if !isEditing {
                        commitDraftIfNeeded()
                    }
                }
                .tint(.orange)

            Text(warmth > 0 ? "暖光\(Int(warmth * 100))%" : "护眼关")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)
        }
    }

    private var brightnessSection: some View {
        HStack(spacing: 10) {
            Image(systemName: "sun.min")
                .font(.caption)
                .foregroundStyle(.secondary)

            Slider(
                value: throttledAppearanceBinding(
                    get: { activeConfig.customBrightness },
                    set: {
                        $0.followSystemBrightness = false
                        $0.customBrightness = $1
                    }),
                in: 0.05 ... 1.0,
                step: 0.01) { isEditing in
                    if !isEditing {
                        commitDraftIfNeeded()
                    }
                }
                .tint(.accentColor)

            Image(systemName: "sun.max.fill")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                update { $0.followSystemBrightness.toggle() }
            } label: {
                let isFollow = activeConfig.followSystemBrightness
                Text("系统")
                    .font(.caption.weight(isFollow ? .semibold : .regular))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(
                                isFollow
                                    ? Color.accentColor.opacity(0.18)
                                    : Color.secondary.opacity(0.12)))
                    .foregroundStyle(isFollow ? Color.accentColor : Color.primary)
            }
            .buttonStyle(.plain)
        }
    }

    private var themesGridSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(ReaderTheme.allCases) { theme in
                    let isSelected = config.theme == theme
                    let swatchBg = theme == .custom
                        ? HexColorCodec.color(from: config.customBackgroundHex, fallback: theme.backgroundColor)
                        : theme.backgroundColor
                    let swatchText = theme == .custom
                        ? HexColorCodec.color(from: config.customTextHex, fallback: theme.textColor)
                        : theme.textColor

                    Button {
                        update { $0.applyTheme(theme) }
                    } label: {
                        VStack(spacing: 4) {
                            ZStack {
                                Circle()
                                    .fill(swatchBg)
                                    .frame(width: 38, height: 38)
                                    .overlay(
                                        Circle()
                                            .stroke(
                                                isSelected ? Color.accentColor : Color.secondary.opacity(0.25),
                                                lineWidth: isSelected ? 2.5 : 0.8))

                                Text("文")
                                    .font(.caption.bold())
                                    .foregroundStyle(swatchText)
                            }

                            Text(theme.name)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var quickToggleButtons: some View {
        HStack(spacing: 8) {
            quickPillToggle(
                title: config.isEffectiveDark ? "日间模式" : "夜间模式",
                icon: config.isEffectiveDark ? "sun.max.fill" : "moon.fill",
                isOn: config.isEffectiveDark) {
                    update { $0.toggleNightMode() }
                }

            quickPillToggle(
                title: "震动反馈",
                icon: config.isHapticEnabled ? "iphone.radiowaves.left.and.right" : "iphone.slash",
                isOn: config.isHapticEnabled) {
                    update { $0.isHapticEnabled.toggle() }
                }

            quickPillToggle(
                title: isAutoPaging ? "停止自动" : "自动翻页",
                icon: isAutoPaging ? "pause.circle.fill" : "play.circle",
                isOn: isAutoPaging,
                action: onToggleAutoPage)
        }
    }

    private func quickPillToggle(
        title: String,
        icon: String,
        isOn: Bool,
        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2)
                Text(title)
                    .font(.caption.weight(isOn ? .semibold : .regular))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                Capsule(style: .continuous)
                    .fill(isOn ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.10)))
            .foregroundStyle(isOn ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var footerActionRow: some View {
        HStack(spacing: 10) {
            Button(action: onOpenMoreSettings) {
                Label("更多阅读设置", systemImage: "slider.horizontal.3")
                    .font(.caption.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            Button(action: onResetConfig) {
                Label("恢复默认", systemImage: "arrow.counterclockwise")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    func draftBinding(
        get getter: @escaping (ReaderConfig) -> Double,
        set setter: @escaping (inout ReaderConfig, Double) -> Void) -> Binding<Double> {
        Binding(
            get: { getter(activeConfig) },
            set: { newVal in
                var next = draftConfig ?? config
                setter(&next, newVal)
                draftConfig = next
            })
    }

    func throttledAppearanceBinding(
        get getter: @escaping (ReaderConfig) -> Double,
        set setter: @escaping (inout ReaderConfig, Double) -> Void) -> Binding<Double> {
        Binding(
            get: { getter(activeConfig) },
            set: { newVal in
                var next = draftConfig ?? config
                setter(&next, newVal)
                draftConfig = next
                let now = Date()
                if now.timeIntervalSince(lastLiveCommitAt) >= 0.08 {
                    lastLiveCommitAt = now
                    onUpdateConfig(next)
                }
            })
    }

    func commitDraftIfNeeded() {
        guard let pending = draftConfig else { return }
        draftConfig = nil
        lastLiveCommitAt = .distantPast
        if pending != config {
            onUpdateConfig(pending)
        }
    }
}
