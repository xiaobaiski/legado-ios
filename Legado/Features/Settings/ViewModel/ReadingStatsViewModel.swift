import Foundation

/// 阅读统计页面只读展示状态
public struct ReadingStatsState: ViewState, Equatable, Sendable {
    public var isLoading: Bool
    public var records: [ReadRecord]
    public var todaySeconds: TimeInterval
    public var totalSeconds: TimeInterval
    public var formattedTodayDuration: String
    public var formattedTotalDuration: String
    public var formattedRecordDurations: [String: String]

    public init(
        isLoading: Bool = false,
        records: [ReadRecord] = [],
        todaySeconds: TimeInterval = 0,
        totalSeconds: TimeInterval = 0,
        formattedTodayDuration: String = "0 分钟",
        formattedTotalDuration: String = "0 分钟",
        formattedRecordDurations: [String: String] = [:]) {
        self.isLoading = isLoading
        self.records = records
        self.todaySeconds = todaySeconds
        self.totalSeconds = totalSeconds
        self.formattedTodayDuration = formattedTodayDuration
        self.formattedTotalDuration = formattedTotalDuration
        self.formattedRecordDurations = formattedRecordDurations
    }
}

/// 阅读统计页面交互意图
public enum ReadingStatsIntent: ViewIntent, Equatable, Sendable {
    case onAppear
    case clearAll
}

/// 阅读统计页面副作用
public enum ReadingStatsEffect: ViewEffect, Equatable, Sendable {
    case hapticFeedback
}

/// 阅读统计与时长记录 MVI 状态中枢（异步后台读取统计文件并预格式化展示文案）
@MainActor
public final class ReadingStatsViewModel:
    BaseMVIViewModel<ReadingStatsState, ReadingStatsIntent, ReadingStatsEffect> {
    private let store: ReadRecordStore
    nonisolated(unsafe) private var loadTask: Task<Void, Never>?

    public init(store: ReadRecordStore = .shared) {
        self.store = store
        super.init(initialState: ReadingStatsState())
    }

    deinit {
        loadTask?.cancel()
    }

    override public func send(_ intent: ReadingStatsIntent) {
        switch intent {
        case .onAppear:
            reloadAsync()

        case .clearAll:
            clearAllAsync()
        }
    }

    private func reloadAsync() {
        loadTask?.cancel()
        updateState { $0.isLoading = true }
        let store = self.store

        loadTask = Task { [weak self] in
            let snapshot = await Task.detached(priority: .userInitiated) {
                let records = store.allRecordsSorted()
                let today = store.todayReadSeconds()
                let total = store.totalReadSeconds()
                var formattedMap: [String: String] = [:]
                formattedMap.reserveCapacity(records.count)
                for record in records {
                    formattedMap[record.id] = ReadRecordStore.formatDuration(record.readTimeSeconds)
                }
                return ReadingStatsSnapshot(
                    records: records,
                    todaySeconds: today,
                    totalSeconds: total,
                    formattedToday: ReadRecordStore.formatDuration(today),
                    formattedTotal: ReadRecordStore.formatDuration(total),
                    formattedRecordDurations: formattedMap)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.updateState { state in
                state.isLoading = false
                state.records = snapshot.records
                state.todaySeconds = snapshot.todaySeconds
                state.totalSeconds = snapshot.totalSeconds
                state.formattedTodayDuration = snapshot.formattedToday
                state.formattedTotalDuration = snapshot.formattedTotal
                state.formattedRecordDurations = snapshot.formattedRecordDurations
            }
        }
    }

    private func clearAllAsync() {
        loadTask?.cancel()
        let store = self.store
        updateState {
            $0.records = []
            $0.todaySeconds = 0
            $0.totalSeconds = 0
            $0.formattedTodayDuration = "0 分钟"
            $0.formattedTotalDuration = "0 分钟"
            $0.formattedRecordDurations = [:]
        }

        loadTask = Task { [weak self] in
            await Task.detached(priority: .userInitiated) {
                store.clearAll()
            }.value
            guard let self, !Task.isCancelled else { return }
            self.emitEffect(.hapticFeedback)
        }
    }
}

private struct ReadingStatsSnapshot: Sendable {
    let records: [ReadRecord]
    let todaySeconds: TimeInterval
    let totalSeconds: TimeInterval
    let formattedToday: String
    let formattedTotal: String
    let formattedRecordDurations: [String: String]
}
