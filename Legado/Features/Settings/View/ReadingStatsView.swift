import SwiftUI

/// 阅读统计与阅读时长记录页面（对标 Legado「阅读记录」，遵循 MVI 单向数据流）
public struct ReadingStatsView: View {
    @StateObject private var viewModel: ReadingStatsViewModel
    @State private var isShowingClearAlert = false
    @State private var hapticTrigger = false

    public init(viewModel: @autoclosure @escaping () -> ReadingStatsViewModel = ReadingStatsViewModel()) {
        _viewModel = StateObject(wrappedValue: viewModel())
    }

    public var body: some View {
        Group {
            if viewModel.state.records.isEmpty && !viewModel.state.isLoading {
                VStack(spacing: 16) {
                    summaryCardsRow
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                    ContentUnavailableView(
                        "暂无阅读记录",
                        systemImage: "chart.bar.xaxis",
                        description: Text("打开书架中的书籍开始阅读后，这里会自动累计每日与单本书阅读时长"))
                        .frame(maxHeight: .infinity)
                }
            } else {
                List {
                    Section {
                        summaryCardsRow
                            .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                            .listRowBackground(Color.clear)
                    }

                    if viewModel.state.isLoading && viewModel.state.records.isEmpty {
                        Section {
                            HStack {
                                Spacer()
                                ProgressView("正在加载阅读统计...")
                                Spacer()
                            }
                            .listRowBackground(Color.clear)
                        }
                    } else {
                        Section("书籍阅读时长排行") {
                            ForEach(viewModel.state.records) { record in
                                recordRow(record)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("阅读统计")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !viewModel.state.records.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        isShowingClearAlert = true
                    } label: {
                        Image(systemName: "trash")
                    }
                }
            }
        }
        .onAppear {
            viewModel.send(.onAppear)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: hapticTrigger)
        .onReceive(viewModel.effectPublisher) { effect in
            if case .hapticFeedback = effect, ReaderConfigStore.isHapticEnabled {
                hapticTrigger.toggle()
            }
        }
        .alert("清空阅读统计", isPresented: $isShowingClearAlert) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                viewModel.send(.clearAll)
            }
        } message: {
            Text("确定清空所有今日与历史阅读时长记录吗？不会影响书架中的书籍和阅读进度。")
        }
    }

    private func recordRow(_ record: ReadRecord) -> some View {
        let durationText = viewModel.state.formattedRecordDurations[record.id] ?? "0 分钟"
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(record.bookName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(record.bookAuthor.isEmpty ? "本地导入" : record.bookAuthor)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(durationText)
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
                Text(record.lastReadDate, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var summaryCardsRow: some View {
        HStack(spacing: 12) {
            statCard(
                title: "今日阅读",
                value: viewModel.state.formattedTodayDuration,
                icon: "sun.max.fill",
                tint: .orange)

            statCard(
                title: "累计时长",
                value: viewModel.state.formattedTotalDuration,
                icon: "clock.fill",
                tint: .blue)

            statCard(
                title: "读过书籍",
                value: "\(viewModel.state.records.count) 本",
                icon: "books.vertical.fill",
                tint: .purple)
        }
    }

    private func statCard(title: String, value: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(tint)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}
