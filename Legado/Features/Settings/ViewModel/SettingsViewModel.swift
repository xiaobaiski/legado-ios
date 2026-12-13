import Combine
import Foundation

/// 系统设置 ViewModel (MVI 状态中枢)
@MainActor
public final class SettingsViewModel: BaseMVIViewModel<SettingsState, SettingsIntent, SettingsEffect> {
    let webDAVClient: WebDAVClient
    let backupUseCase: BackupToWebDAVUseCase
    let restoreUseCase: RestoreFromWebDAVUseCase
    let manageBookCacheUseCase: ManageBookCacheUseCase?
    let realtimeSyncService: WebDAVRealtimeSyncService?
    let onBookshelfUpdated: (@MainActor () -> Void)?
    private var cancellables = Set<AnyCancellable>()
    nonisolated(unsafe) var saveConfigTask: Task<Void, Never>?
    nonisolated(unsafe) var pendingConfigToFlush: WebDAVConfig?
    nonisolated(unsafe) var webDAVTask: Task<Void, Never>?
    nonisolated(unsafe) var cacheTask: Task<Void, Never>?
    nonisolated(unsafe) var fontTask: Task<Void, Never>?
    nonisolated(unsafe) var readerRefreshTask: Task<Void, Never>?

    deinit {
        saveConfigTask?.cancel()
        webDAVTask?.cancel()
        cacheTask?.cancel()
        fontTask?.cancel()
        readerRefreshTask?.cancel()
        if let pending = pendingConfigToFlush {
            WebDAVConfigStore.save(pending)
        }
    }

    public init(
        webDAVClient: WebDAVClient = .shared,
        backupUseCase: BackupToWebDAVUseCase,
        restoreUseCase: RestoreFromWebDAVUseCase,
        manageBookCacheUseCase: ManageBookCacheUseCase? = nil,
        realtimeSyncService: WebDAVRealtimeSyncService? = nil,
        rulesRefreshPublisher: AnyPublisher<Void, Never>? = nil,
        onBookshelfUpdated: (@MainActor () -> Void)? = nil) {
        self.webDAVClient = webDAVClient
        self.backupUseCase = backupUseCase
        self.restoreUseCase = restoreUseCase
        self.manageBookCacheUseCase = manageBookCacheUseCase
        self.realtimeSyncService = realtimeSyncService
        self.onBookshelfUpdated = onBookshelfUpdated

        let savedConfig = WebDAVConfigStore.loadForEditing()
        let initialCacheSize = manageBookCacheUseCase?.calculateTotalCacheSize() ?? 0
        let initialSyncStatus = realtimeSyncService?.status ?? WebDAVRealtimeSyncStatus()

        super.init(initialState: SettingsState(
            webDAVConfig: savedConfig,
            realtimeSyncStatus: initialSyncStatus,
            cacheSizeBytes: initialCacheSize,
            todayReadSeconds: 0,
            readerConfig: ReaderConfigStore.load(),
            importedFonts: LocalFontManager.shared.cachedImportedFonts()))

        bindRealtimeSubscriptions(rulesRefreshPublisher: rulesRefreshPublisher)
    }

    private func bindRealtimeSubscriptions(rulesRefreshPublisher: AnyPublisher<Void, Never>?) {
        realtimeSyncService?.$status
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                self?.updateState { $0.realtimeSyncStatus = status }
            }
            .store(in: &cancellables)

        rulesRefreshPublisher?
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.send(.refreshReaderConfig)
            }
            .store(in: &cancellables)
    }

    override public func send(_ intent: SettingsIntent) {
        switch intent {
        case .updateWebDAVServer, .updateWebDAVUsername, .updateWebDAVPassword,
             .updateWebDAVDirectory, .updateWebDAVAllowInsecureCert, .updateWebDAVSyncOptions:
            handleConfigIntent(intent)

        case .testWebDAVConnection, .backupToWebDAV, .restoreFromWebDAV:
            handleSyncIntent(intent)

        case .refreshCacheSize, .clearAllCache, .clearNotice:
            handleGeneralIntent(intent)

        case .refreshReaderConfig, .updateReaderConfig, .resetReaderConfig,
             .importLocalFonts, .selectSystemDefaultFont, .selectFont,
             .selectLocalFont, .deleteLocalFont, .notifyRulesChanged:
            handleReaderAndFontIntent(intent)
        }
    }

    private func handleConfigIntent(_ intent: SettingsIntent) {
        switch intent {
        case let .updateWebDAVServer(val):
            mutateWebDAVConfig { $0.serverUrl = val }

        case let .updateWebDAVUsername(val):
            mutateWebDAVConfig { $0.username = val }

        case let .updateWebDAVPassword(val):
            mutateWebDAVConfig { $0.password = val }

        case let .updateWebDAVDirectory(val):
            mutateWebDAVConfig { $0.remoteDirectory = val }

        case let .updateWebDAVAllowInsecureCert(allowed):
            mutateWebDAVConfig(immediateSave: true) { $0.allowInsecureCertificate = allowed }

        case let .updateWebDAVSyncOptions(options):
            mutateWebDAVConfig(immediateSave: true) { $0.syncOptions = options }

        default:
            break
        }
    }

    private func mutateWebDAVConfig(immediateSave: Bool = false, _ mutate: (inout WebDAVConfig) -> Void) {
        updateState {
            mutate(&$0.webDAVConfig)
            $0.errorMessage = nil
            $0.successMessage = nil
        }
        if immediateSave {
            flushPendingConfigSave()
        } else {
            pendingConfigToFlush = state.webDAVConfig
            scheduleConfigSave()
        }
    }

    private func handleSyncIntent(_ intent: SettingsIntent) {
        switch intent {
        case .testWebDAVConnection:
            runConnectionTest()

        case .backupToWebDAV:
            runBackup()

        case .restoreFromWebDAV:
            runRestore()

        default:
            break
        }
    }

    private func handleGeneralIntent(_ intent: SettingsIntent) {
        switch intent {
        case .refreshCacheSize:
            refreshCacheSizeAsync()

        case .clearAllCache:
            clearAllCacheAsync()

        case .clearNotice:
            updateState {
                $0.errorMessage = nil
                $0.successMessage = nil
            }

        default:
            break
        }
    }

    private func handleReaderAndFontIntent(_ intent: SettingsIntent) {
        switch intent {
        case .refreshReaderConfig:
            refreshReaderAndFontsAsync()

        case let .updateReaderConfig(config):
            updateState { $0.readerConfig = config }
            ReaderConfigStore.save(config)
            realtimeSyncService?.scheduleRulesPush()
            if config.isHapticEnabled {
                emitEffect(.hapticFeedback)
            }

        case .resetReaderConfig:
            let defaults = ReaderConfigStore.reset()
            updateState { $0.readerConfig = defaults }
            realtimeSyncService?.scheduleRulesPush()
            emitEffect(.showToast("已恢复默认阅读排版与偏好"))
            emitEffect(.hapticFeedback)

        case .notifyRulesChanged:
            realtimeSyncService?.scheduleRulesPush()

        default:
            handleFontIntent(intent)
        }
    }

    private func handleFontIntent(_ intent: SettingsIntent) {
        switch intent {
        case let .importLocalFonts(urls):
            handleImportLocalFonts(urls: urls)

        case .selectSystemDefaultFont:
            applyFontSelection(postScriptName: nil, displayName: nil, resetFamily: true, toast: nil)

        case let .selectFont(psName, displayName):
            applyFontSelection(postScriptName: psName, displayName: displayName, resetFamily: false, toast: nil)

        case let .selectLocalFont(font):
            applyFontSelection(
                postScriptName: font.postScriptName,
                displayName: font.displayName,
                resetFamily: false,
                toast: "已切换阅读字体为「\(font.displayName)」")

        case let .deleteLocalFont(font):
            handleDeleteLocalFont(font)

        default:
            break
        }
    }
}
