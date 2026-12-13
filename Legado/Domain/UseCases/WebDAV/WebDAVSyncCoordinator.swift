import Foundation

/// WebDAV 云同步并发串行协调器：按目标服务端与目录串行化所有备份、恢复与实时同步读写，避免 GET -> merge -> PUT 竞态覆盖
public final class WebDAVSyncCoordinator: @unchecked Sendable {
    public static let shared = WebDAVSyncCoordinator()

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    public typealias RestoreListener = @MainActor (String?, WebDAVSyncOptions, Date?) -> Void

    private let lock = NSLock()
    private var lockedKeys: Set<String> = []
    private var waitersByKey: [String: [Waiter]] = [:]
    private var restoreListeners: [UUID: RestoreListener] = [:]

    public init() {}

    public static func coordinatorKey(for config: WebDAVConfig) -> String {
        let base = WebDAVClient.normalizeBaseUrl(config.serverUrl)?.absoluteString.lowercased()
            ?? config.trimmedServerUrl.lowercased()
        let dir = WebDAVClient.remotePathSegments(from: config.remoteDirectory).joined(separator: "/")
        return "\(base)|\(dir)"
    }

    /// 注册还原完成监听（供实时同步服务重置待推送队列与规则时间戳）
    public func registerRestoreListener(_ listener: @escaping RestoreListener) -> UUID {
        let id = UUID()
        lock.lock()
        restoreListeners[id] = listener
        lock.unlock()
        return id
    }

    public func unregisterRestoreListener(id: UUID) {
        lock.lock()
        restoreListeners.removeValue(forKey: id)
        lock.unlock()
    }

    /// 通知实时同步服务：云端还原已成功提交，清理匹配服务端的挂起推送并对齐规则时间戳
    public func notifyDidRestore(
        for config: WebDAVConfig?,
        options: WebDAVSyncOptions,
        rulesUpdatedAt: Date?) async {
        let listeners = snapshotRestoreListeners()
        guard !listeners.isEmpty else { return }
        let targetKey = config.map(Self.coordinatorKey(for:))
        await MainActor.run {
            for listener in listeners {
                listener(targetKey, options, rulesUpdatedAt)
            }
        }
    }

    /// 在指定 WebDAV 目标的互斥门控下串行执行异步操作（支持 Task 取消唤醒）
    public func withExclusiveAccess<T>(
        for config: WebDAVConfig,
        operation: () async throws -> T) async throws -> T {
        let key = Self.coordinatorKey(for: config)
        try await acquire(key: key)
        defer { release(key: key) }
        return try await operation()
    }

    private func snapshotRestoreListeners() -> [RestoreListener] {
        lock.lock()
        let listeners = Array(restoreListeners.values)
        lock.unlock()
        return listeners
    }

    private func tryAcquireImmediately(key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !lockedKeys.contains(key) else { return false }
        lockedKeys.insert(key)
        return true
    }

    private func acquire(key: String) async throws {
        try Task.checkCancellation()
        if tryAcquireImmediately(key: key) {
            return
        }

        let waiterId = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if !lockedKeys.contains(key) {
                    lockedKeys.insert(key)
                    lock.unlock()
                    continuation.resume()
                    return
                }
                waitersByKey[key, default: []].append(Waiter(id: waiterId, continuation: continuation))
                lock.unlock()
            }
        } onCancel: {
            cancelWaiter(key: key, waiterId: waiterId)
        }
    }

    private func cancelWaiter(key: String, waiterId: UUID) {
        lock.lock()
        var cancelledContinuation: CheckedContinuation<Void, Error>?
        if var list = waitersByKey[key],
           let index = list.firstIndex(where: { $0.id == waiterId }) {
            cancelledContinuation = list.remove(at: index).continuation
            if list.isEmpty {
                waitersByKey.removeValue(forKey: key)
            } else {
                waitersByKey[key] = list
            }
        }
        lock.unlock()
        cancelledContinuation?.resume(throwing: CancellationError())
    }

    private func release(key: String) {
        lock.lock()
        var nextContinuation: CheckedContinuation<Void, Error>?
        if var list = waitersByKey[key], !list.isEmpty {
            let next = list.removeFirst()
            if list.isEmpty {
                waitersByKey.removeValue(forKey: key)
            } else {
                waitersByKey[key] = list
            }
            nextContinuation = next.continuation
        } else {
            lockedKeys.remove(key)
        }
        lock.unlock()
        nextContinuation?.resume()
    }
}
