import Foundation

// MARK: - 缓存、字体与 WebDAV 同步任务扩展

extension SettingsViewModel {
    func refreshCacheSizeAsync() {
        guard let manageBookCacheUseCase else { return }
        cacheTask?.cancel()
        cacheTask = Task { [weak self] in
            let size = await Task.detached(priority: .utility) {
                manageBookCacheUseCase.calculateTotalCacheSize()
            }.value
            guard let self, !Task.isCancelled else { return }
            self.updateState { $0.cacheSizeBytes = size }
        }
    }

    func clearAllCacheAsync() {
        updateState { $0.cacheSizeBytes = 0 }
        guard let manageBookCacheUseCase else {
            emitEffect(.showToast("已清理临时缓存正文"))
            emitEffect(.hapticFeedback)
            return
        }
        cacheTask?.cancel()
        cacheTask = Task { [weak self] in
            do {
                let remainingSize = try await Task.detached(priority: .userInitiated) {
                    try manageBookCacheUseCase.clearAllCache()
                    return manageBookCacheUseCase.calculateTotalCacheSize()
                }.value
                guard let self, !Task.isCancelled else { return }
                self.updateState { $0.cacheSizeBytes = remainingSize }
                self.emitEffect(.showToast("已清理临时缓存正文"))
                self.emitEffect(.hapticFeedback)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.emitEffect(.showToast("清理缓存失败: \(error.localizedDescription)"))
            }
        }
    }

    func refreshReaderAndFontsAsync() {
        updateState {
            $0.readerConfig = ReaderConfigStore.load()
            $0.importedFonts = LocalFontManager.shared.cachedImportedFonts()
        }
        readerRefreshTask?.cancel()
        readerRefreshTask = Task { [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                let fonts = LocalFontManager.shared.listImportedFonts()
                let today = ReadRecordStore.shared.todayReadSeconds()
                return (fonts, today)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.updateState {
                $0.importedFonts = snapshot.0
                $0.todayReadSeconds = snapshot.1
            }
        }
    }

    func applyFontSelection(
        postScriptName: String?,
        displayName: String?,
        resetFamily: Bool,
        toast: String?) {
        var updated = state.readerConfig
        updated.customFontName = postScriptName
        updated.customFontDisplayName = displayName
        if resetFamily {
            updated.fontFamily = .system
        }
        updateState { $0.readerConfig = updated }
        ReaderConfigStore.save(updated)
        realtimeSyncService?.scheduleRulesPush()
        if let toast {
            emitEffect(.showToast(toast))
        }
        if updated.isHapticEnabled || toast != nil {
            emitEffect(.hapticFeedback)
        }
    }

    func handleImportLocalFonts(urls: [URL]) {
        guard !urls.isEmpty else { return }
        fontTask?.cancel()
        fontTask = Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                defer {
                    LocalFontManager.shared.cleanupStagingFiles(for: urls)
                }
                var imported: [ImportedFont] = []
                var lastError: Error?
                for url in urls {
                    if Task.isCancelled { break }
                    do {
                        let fonts = try LocalFontManager.shared.importFonts(from: url, cleanupStaging: false)
                        imported.append(contentsOf: fonts)
                    } catch {
                        lastError = error
                    }
                }
                let allFonts = LocalFontManager.shared.listImportedFonts()
                return SettingsFontImportOutcome(
                    imported: imported,
                    allFonts: allFonts,
                    errorMessage: lastError?.localizedDescription)
            }.value

            guard let self, !Task.isCancelled else { return }
            self.updateState { $0.importedFonts = outcome.allFonts }
            if let first = outcome.imported.first {
                var updated = self.state.readerConfig
                updated.customFontName = first.postScriptName
                updated.customFontDisplayName = first.displayName
                self.updateState { $0.readerConfig = updated }
                ReaderConfigStore.save(updated)
                self.realtimeSyncService?.scheduleRulesPush()
                let msg = outcome.imported.count == 1
                    ? "已导入并应用字体「\(first.displayName)」"
                    : "成功导入 \(outcome.imported.count) 款字体样式并应用「\(first.displayName)」"
                self.emitEffect(.showToast(msg))
                self.emitEffect(.hapticFeedback)
            } else if let errorMessage = outcome.errorMessage {
                self.emitEffect(.showToast("字体导入失败: \(errorMessage)"))
            }
        }
    }

    func handleDeleteLocalFont(_ font: ImportedFont) {
        fontTask?.cancel()
        fontTask = Task { [weak self] in
            do {
                let outcome = try await Task.detached(priority: .userInitiated) {
                    let removed = try LocalFontManager.shared.deleteFont(font)
                    let updatedFonts = LocalFontManager.shared.listImportedFonts()
                    return (removed, updatedFonts)
                }.value
                guard let self, !Task.isCancelled else { return }
                self.updateState { $0.importedFonts = outcome.1 }
                if let currentName = self.state.readerConfig.customFontName,
                   outcome.0.contains(currentName) {
                    var updated = self.state.readerConfig
                    updated.customFontName = nil
                    updated.customFontDisplayName = nil
                    updated.fontFamily = .system
                    self.updateState { $0.readerConfig = updated }
                    ReaderConfigStore.save(updated)
                    self.realtimeSyncService?.scheduleRulesPush()
                }
                self.emitEffect(.showToast("已删除字体「\(font.displayName)」"))
                self.emitEffect(.hapticFeedback)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.emitEffect(.showToast("删除字体失败: \(error.localizedDescription)"))
            }
        }
    }
}

// MARK: - WebDAV 同步与配置持久化

extension SettingsViewModel {
    func runConnectionTest() {
        runWebDAVTask(
            setBusy: { $0.isTestingConnection = $1 },
            failurePrefix: "连接失败",
            operation: { config in
                _ = try await self.webDAVClient.testConnection(config: config)
                self.updateState {
                    $0.errorMessage = nil
                    $0.successMessage = "WebDAV 服务器连接成功，认证通过！"
                }
                self.emitEffect(.showToast("WebDAV 认证通过，连接成功"))
            })
    }

    func runBackup() {
        let options = state.webDAVConfig.syncOptions
        guard validateSyncOptions(options) else { return }

        runWebDAVTask(
            setBusy: { $0.isBackingUp = $1 },
            failurePrefix: "备份失败",
            operation: { [weak self] config in
                guard let self else { return }
                let summary = try await self.backupUseCase.execute(config: config, options: options)
                let msg = Self.formatSyncSummary(summary, options: options, isRestore: false)
                self.updateState {
                    $0.lastBackupSummary = summary
                    $0.errorMessage = nil
                    $0.successMessage = "云端备份成功：\(msg)"
                }
                self.emitEffect(.showToast(msg))
            })
    }

    func runRestore() {
        let options = state.webDAVConfig.syncOptions
        guard validateSyncOptions(options) else { return }

        runWebDAVTask(
            setBusy: { $0.isRestoring = $1 },
            failurePrefix: "还原失败",
            operation: { [weak self] config in
                guard let self else { return }
                let summary = try await self.restoreUseCase.execute(config: config, options: options)
                let msg = Self.formatSyncSummary(summary, options: options, isRestore: true)
                self.updateState {
                    $0.lastBackupSummary = summary
                    $0.errorMessage = nil
                    $0.successMessage = "云端还原成功：\(msg)"
                }
                if options.syncRules {
                    self.send(.refreshReaderConfig)
                }
                if options.syncProgress || options.syncBookFiles {
                    self.onBookshelfUpdated?()
                }
                self.emitEffect(.showToast(msg))
            })
    }

    private func validateSyncOptions(_ options: WebDAVSyncOptions) -> Bool {
        guard options.hasAnySelection else {
            let msg = "请至少选择一项需要同步的内容"
            updateState {
                $0.errorMessage = msg
                $0.successMessage = nil
            }
            emitEffect(.showToast(msg))
            return false
        }
        return true
    }

    private static func formatSyncSummary(
        _ summary: WebDAVBackupSummary,
        options: WebDAVSyncOptions,
        isRestore: Bool) -> String {
        var parts: [String] = []
        if options.syncProgress {
            parts.append("\(summary.bookCount) 本书进度")
            if summary.bookmarkCount > 0 {
                parts.append("\(summary.bookmarkCount) 条书签")
            }
        }
        if options.syncRules {
            parts.append("\(summary.ruleCount) 条规则与排版")
        }
        if options.syncBookFiles {
            parts.append("\(summary.bookFileCount) 本本地书籍文件")
        }
        let sizeKB = max(summary.dataSizeBytes / 1024, 1)
        var text = parts.joined(separator: "、") + " (\(sizeKB) KB)"
        if isRestore, summary.skippedBookCount > 0 {
            text += "；已跳过 \(summary.skippedBookCount) 本缺失文件的本地书籍"
        } else if !isRestore, summary.skippedBookCount > 0 {
            text += "；跳过 \(summary.skippedBookCount) 本未变更书籍"
        }
        return text
    }

    func runWebDAVTask(
        setBusy: @escaping (inout SettingsState, Bool) -> Void,
        failurePrefix: String,
        operation: @escaping @MainActor (WebDAVConfig) async throws -> Void) {
        flushPendingConfigSave()
        guard state.webDAVConfig.isValid else {
            let msg = "请输入有效的 WebDAV 服务器地址"
            updateState {
                $0.errorMessage = msg
                $0.successMessage = nil
            }
            emitEffect(.showToast(msg))
            return
        }

        updateState {
            setBusy(&$0, true)
            $0.errorMessage = nil
            $0.successMessage = nil
        }
        let config = state.webDAVConfig

        webDAVTask?.cancel()
        webDAVTask = Task { [weak self] in
            do {
                try await operation(config)
                guard let self, !Task.isCancelled else { return }
                self.updateState { setBusy(&$0, false) }
                self.emitEffect(.hapticFeedback)
            } catch is CancellationError {
                self?.updateState { setBusy(&$0, false) }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.updateState {
                    setBusy(&$0, false)
                    $0.successMessage = nil
                    $0.errorMessage = error.localizedDescription
                }
                self.emitEffect(.showToast("\(failurePrefix): \(error.localizedDescription)"))
            }
        }
    }

    func scheduleConfigSave() {
        saveConfigTask?.cancel()
        saveConfigTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !Task.isCancelled else { return }
            self.flushPendingConfigSave()
        }
    }

    func flushPendingConfigSave() {
        saveConfigTask?.cancel()
        saveConfigTask = nil
        pendingConfigToFlush = nil
        saveCurrentConfig()
    }

    func saveCurrentConfig() {
        WebDAVConfigStore.save(state.webDAVConfig)
    }

    static func loadSavedWebDAVConfig() -> WebDAVConfig {
        WebDAVConfigStore.loadForEditing()
    }
}

private struct SettingsFontImportOutcome: Sendable {
    let imported: [ImportedFont]
    let allFonts: [ImportedFont]
    let errorMessage: String?
}
