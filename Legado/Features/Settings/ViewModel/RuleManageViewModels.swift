import Combine
import Foundation
import UIKit

/// 替换净化规则管理视图模型（兼容 Legado Android `replaceRule.json`）
@MainActor
public final class ReplaceRuleManageViewModel: ObservableObject {
    @Published public private(set) var rules: [ReplaceRule] = []
    @Published public private(set) var isLoading = false
    @Published public var toastMessage: String?

    private let store: ReplaceRuleStore
    public var onRulesMutated: (@MainActor () -> Void)?
    nonisolated(unsafe) private var loadTask: Task<Void, Never>?
    nonisolated(unsafe) private var mutationTask: Task<Void, Never>?
    nonisolated(unsafe) private var toastTask: Task<Void, Never>?

    public init(store: ReplaceRuleStore = .shared) {
        self.store = store
        reload()
    }

    deinit {
        loadTask?.cancel()
        mutationTask?.cancel()
        toastTask?.cancel()
    }

    public func reload() {
        loadTask?.cancel()
        isLoading = rules.isEmpty
        let store = self.store
        loadTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                store.loadRules()
            }.value
            guard let self, !Task.isCancelled else { return }
            self.isLoading = false
            self.rules = loaded
        }
    }

    public func toggleEnabled(id: String) {
        let store = self.store
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            let updated = await Task.detached(priority: .userInitiated) {
                store.toggleEnabled(id: id)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.rules = updated
            self.onRulesMutated?()
        }
    }

    public func save(_ rule: ReplaceRule) {
        guard rule.isValid else {
            showToast("规则无效：请检查正则语法或匹配内容")
            return
        }
        let store = self.store
        let label = rule.name.isEmpty ? "未命名规则" : rule.name
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            let updated = await Task.detached(priority: .userInitiated) {
                store.upsert(rule)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.rules = updated
            self.onRulesMutated?()
            self.showToast("已保存规则「\(label)」")
        }
    }

    public func delete(id: String) {
        let store = self.store
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            let updated = await Task.detached(priority: .userInitiated) {
                store.delete(id: id)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.rules = updated
            self.onRulesMutated?()
            self.showToast("已删除替换规则")
        }
    }

    public func resetDefaults() {
        let store = self.store
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            let updated = await Task.detached(priority: .userInitiated) {
                store.resetToDefaults()
            }.value
            guard let self, !Task.isCancelled else { return }
            self.rules = updated
            self.onRulesMutated?()
            self.showToast("已恢复内置净化规则")
        }
    }

    public func importFromClipboard() {
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              let data = text.data(using: .utf8) else {
            showToast("剪贴板为空，请先复制 Legado 替换规则 JSON")
            return
        }
        importDataAsync(data)
    }

    public func importFromFile(_ url: URL) {
        let store = self.store
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            let outcome: Result<(Int, [ReplaceRule]), Error> = await Task.detached(priority: .userInitiated) {
                let accessing = url.startAccessingSecurityScopedResource()
                defer {
                    if accessing {
                        url.stopAccessingSecurityScopedResource()
                    }
                    if url.path.contains("LegadoImportStaging") {
                        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    }
                }
                guard let data = try? Data(contentsOf: url) else {
                    return .failure(NSError(
                        domain: "ReplaceRuleManage",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "无法读取所选 JSON 文件"]))
                }
                do {
                    let count = try store.importLegadoJSON(data)
                    return .success((count, store.loadRules()))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            self.applyImportOutcome(outcome)
        }
    }

    public func copyExportJSON() {
        let store = self.store
        let count = rules.count
        Task { [weak self] in
            let json = await Task.detached(priority: .userInitiated) {
                store.exportLegadoJSON()
            }.value
            guard let self, !Task.isCancelled else { return }
            UIPasteboard.general.string = json
            self.showToast("已复制 \(count) 条 Legado 兼容规则 JSON")
        }
    }

    public func previewResult(sample: String, rule: ReplaceRule) -> String {
        Self.evaluatePreview(sample: sample, rule: rule)
    }

    nonisolated public static func evaluatePreview(sample: String, rule: ReplaceRule) -> String {
        guard !sample.isEmpty, rule.isValid else { return sample }
        if !rule.scopeContent && rule.scopeTitle {
            return PurifyContentUseCase.shared.purifyTitle(sample, rules: [rule], enableReplace: true)
        }
        return PurifyContentUseCase.shared.processContent(
            sample,
            rules: [rule],
            enableReplace: true,
            removeSameTitle: false,
            reSegment: false)
    }

    private func importDataAsync(_ data: Data) {
        let store = self.store
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            let outcome: Result<(Int, [ReplaceRule]), Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let count = try store.importLegadoJSON(data)
                    return .success((count, store.loadRules()))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            self.applyImportOutcome(outcome)
        }
    }

    private func applyImportOutcome(_ outcome: Result<(Int, [ReplaceRule]), Error>) {
        switch outcome {
        case let .success((count, updated)):
            rules = updated
            if count > 0 {
                onRulesMutated?()
            }
            showToast(count > 0 ? "成功导入 \(count) 条替换净化规则" : "未发现有效替换规则")

        case let .failure(error):
            showToast(error.localizedDescription)
        }
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }
}

/// TXT 目录分章规则管理视图模型（兼容 Legado Android `txtTocRule.json`）
@MainActor
public final class TxtTocRuleManageViewModel: ObservableObject {
    @Published public private(set) var rules: [TxtTocRule] = []
    @Published public private(set) var isLoading = false
    @Published public var toastMessage: String?

    private let store: TxtTocRuleStore
    public var onRulesMutated: (@MainActor () -> Void)?
    nonisolated(unsafe) private var loadTask: Task<Void, Never>?
    nonisolated(unsafe) private var mutationTask: Task<Void, Never>?
    nonisolated(unsafe) private var toastTask: Task<Void, Never>?

    public init(store: TxtTocRuleStore = .shared) {
        self.store = store
        reload()
    }

    deinit {
        loadTask?.cancel()
        mutationTask?.cancel()
        toastTask?.cancel()
    }

    public func reload() {
        loadTask?.cancel()
        isLoading = rules.isEmpty
        let store = self.store
        loadTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                store.loadRules()
            }.value
            guard let self, !Task.isCancelled else { return }
            self.isLoading = false
            self.rules = loaded
        }
    }

    public func toggleEnabled(id: Int64) {
        let store = self.store
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            let updated = await Task.detached(priority: .userInitiated) {
                store.toggleEnabled(id: id)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.rules = updated
            self.onRulesMutated?()
        }
    }

    public func save(_ rule: TxtTocRule) {
        guard rule.isValid else {
            showToast("正则表达式语法无效，请检查后重试")
            return
        }
        let store = self.store
        let label = rule.name.isEmpty ? "自定义规则" : rule.name
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            let updated = await Task.detached(priority: .userInitiated) {
                store.upsert(rule)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.rules = updated
            self.onRulesMutated?()
            self.showToast("已保存目录规则「\(label)」")
        }
    }

    public func delete(id: Int64) {
        let store = self.store
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            let updated = await Task.detached(priority: .userInitiated) {
                store.delete(id: id)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.rules = updated
            self.onRulesMutated?()
            self.showToast("已删除目录规则")
        }
    }

    public func resetDefaults() {
        let store = self.store
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            let updated = await Task.detached(priority: .userInitiated) {
                store.resetToDefaults()
            }.value
            guard let self, !Task.isCancelled else { return }
            self.rules = updated
            self.onRulesMutated?()
            self.showToast("已恢复 Legado 官方默认目录规则")
        }
    }

    public func importFromClipboard() {
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              let data = text.data(using: .utf8) else {
            showToast("剪贴板为空，请先复制 Legado txtTocRule.json")
            return
        }
        importDataAsync(data)
    }

    public func importFromFile(_ url: URL) {
        let store = self.store
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            let outcome: Result<(Int, [TxtTocRule]), Error> = await Task.detached(priority: .userInitiated) {
                let accessing = url.startAccessingSecurityScopedResource()
                defer {
                    if accessing {
                        url.stopAccessingSecurityScopedResource()
                    }
                    if url.path.contains("LegadoImportStaging") {
                        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    }
                }
                guard let data = try? Data(contentsOf: url) else {
                    return .failure(NSError(
                        domain: "TxtTocRuleManage",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "无法读取所选 JSON 文件"]))
                }
                do {
                    let count = try store.importLegadoJSON(data)
                    return .success((count, store.loadRules()))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            self.applyImportOutcome(outcome)
        }
    }

    public func copyExportJSON() {
        let store = self.store
        let count = rules.count
        Task { [weak self] in
            let json = await Task.detached(priority: .userInitiated) {
                store.exportLegadoJSON()
            }.value
            guard let self, !Task.isCancelled else { return }
            UIPasteboard.general.string = json
            self.showToast("已复制 \(count) 条 Legado TXT 目录规则 JSON")
        }
    }

    public func testRuleMatches(pattern: String, sample: String) -> [String] {
        Self.evaluateMatches(pattern: pattern, sample: sample)
    }

    nonisolated public static func evaluateMatches(
        pattern: String,
        sample: String,
        limit: Int = 20) -> [String] {
        guard !pattern.isEmpty, !sample.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
            return []
        }
        let nsSample = sample as NSString
        var results: [String] = []
        let range = NSRange(location: 0, length: nsSample.length)
        regex.enumerateMatches(in: sample, options: [], range: range) { match, _, stop in
            guard let match else { return }
            let trimmed = nsSample.substring(with: match.range).trimmingCharacters(in: .whitespacesAndNewlines)
            results.append(trimmed)
            if results.count >= limit {
                stop.pointee = true
            }
        }
        return results
    }

    private func importDataAsync(_ data: Data) {
        let store = self.store
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            let outcome: Result<(Int, [TxtTocRule]), Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let count = try store.importLegadoJSON(data)
                    return .success((count, store.loadRules()))
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            self.applyImportOutcome(outcome)
        }
    }

    private func applyImportOutcome(_ outcome: Result<(Int, [TxtTocRule]), Error>) {
        switch outcome {
        case let .success((count, updated)):
            rules = updated
            if count > 0 {
                onRulesMutated?()
            }
            showToast(count > 0 ? "成功导入 \(count) 条目录规则" : "未发现有效目录规则")

        case let .failure(error):
            showToast(error.localizedDescription)
        }
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }
}
