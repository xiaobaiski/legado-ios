import CryptoKit
import Foundation

/// 本地章节正文与缓存持久化仓库实现
/// - 临时缓存存于 `Caches/LegadoChapters`
/// - 本地导入书籍（`local://`）优先持久化于 `Application Support/LegadoLocalBooks`，免受系统存储空间自动回收，并兼容读取旧版路径
public final class BookCacheRepositoryImpl: BookCacheRepository, @unchecked Sendable {
    private static let legacyHexByteLimit = 96
    private static let apfsSafeHexByteLimit = 125
    private static let localHexPrefix = Data("local://".utf8).map { String(format: "%02x", $0) }.joined()
    private static let localShaPrefix = "local_"

    private let fileManager: FileManager
    private let baseDirectory: URL
    private let localBooksDirectory: URL?
    private let indexCacheLock = NSLock()
    private var cachedIndicesByBookUrl: [String: Set<Int>] = [:]
    private var indexMutationVersionByBookUrl: [String: UInt64] = [:]

    public init(
        fileManager: FileManager = .default,
        baseDirectory: URL? = nil) {
        self.fileManager = fileManager
        if let baseDirectory {
            self.baseDirectory = baseDirectory
            self.localBooksDirectory = nil
        } else {
            let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            self.baseDirectory = caches.appendingPathComponent("LegadoChapters", isDirectory: true)
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.localBooksDirectory = appSupport.appendingPathComponent("LegadoLocalBooks", isDirectory: true)
        }
    }

    public static func deterministicKey(for bookUrl: String) -> String {
        if bookUrl.utf8.count <= legacyHexByteLimit {
            return legacyHexKey(for: bookUrl)
        }
        let digest = SHA256.hash(data: Data(bookUrl.utf8))
        let shaHex = digest.map { String(format: "%02x", $0) }.joined()
        return bookUrl.hasPrefix("local://") ? "\(localShaPrefix)\(shaHex)" : "sha_\(shaHex)"
    }

    static func legacyHexKey(for bookUrl: String) -> String {
        Data(bookUrl.utf8).map { String(format: "%02x", $0) }.joined()
    }

    private static func isLocalCacheEntryName(_ name: String) -> Bool {
        name.hasPrefix(localHexPrefix) || name.hasPrefix(localShaPrefix)
    }

    private func readDirectories(for bookUrl: String) -> [URL] {
        let primaryKey = Self.deterministicKey(for: bookUrl)
        let isLocal = bookUrl.hasPrefix("local://")
        var dirs = directories(forKey: primaryKey, isLocal: isLocal, requireExisting: false)

        let byteCount = bookUrl.utf8.count
        if byteCount > Self.legacyHexByteLimit, byteCount <= Self.apfsSafeHexByteLimit {
            let legacyKey = Self.legacyHexKey(for: bookUrl)
            if legacyKey != primaryKey {
                dirs.append(contentsOf: directories(forKey: legacyKey, isLocal: isLocal, requireExisting: true))
            }
        }
        return dirs
    }

    private func directories(forKey key: String, isLocal: Bool, requireExisting: Bool) -> [URL] {
        var result: [URL] = []
        if isLocal, let localBooksDirectory {
            let appSupportDir = localBooksDirectory.appendingPathComponent(key, isDirectory: true)
            if !requireExisting || fileManager.fileExists(atPath: appSupportDir.path) {
                result.append(appSupportDir)
            }
        }
        let cacheDir = baseDirectory.appendingPathComponent(key, isDirectory: true)
        if !requireExisting || fileManager.fileExists(atPath: cacheDir.path) {
            result.append(cacheDir)
        }
        return result
    }

    private func writeDirectory(for bookUrl: String) -> URL {
        let key = Self.deterministicKey(for: bookUrl)
        if bookUrl.hasPrefix("local://"), let localBooksDirectory {
            return localBooksDirectory.appendingPathComponent(key, isDirectory: true)
        }
        return baseDirectory.appendingPathComponent(key, isDirectory: true)
    }

    public func isChapterCached(bookUrl: String, index: Int) -> Bool {
        getCachedChapterIndices(bookUrl: bookUrl).contains(index)
    }

    public func getCachedChapterIndices(bookUrl: String) -> Set<Int> {
        indexCacheLock.lock()
        if let cached = cachedIndicesByBookUrl[bookUrl] {
            indexCacheLock.unlock()
            return cached
        }
        let versionBefore = indexMutationVersionByBookUrl[bookUrl] ?? 0
        indexCacheLock.unlock()

        let indices = scanCachedIndicesFromDisk(bookUrl: bookUrl)

        indexCacheLock.lock()
        if (indexMutationVersionByBookUrl[bookUrl] ?? 0) == versionBefore {
            cachedIndicesByBookUrl[bookUrl] = indices
        }
        indexCacheLock.unlock()
        return indices
    }

    public func getCachedChapterContent(bookUrl: String, index: Int) -> String? {
        for dir in readDirectories(for: bookUrl) {
            let url = dir.appendingPathComponent("\(index).txt")
            if fileManager.fileExists(atPath: url.path) {
                return try? String(contentsOf: url, encoding: .utf8)
            }
        }
        return nil
    }

    public func saveChapterContent(bookUrl: String, index: Int, content: String) throws {
        let dir = writeDirectory(for: bookUrl)
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let fileUrl = dir.appendingPathComponent("\(index).txt")
        try content.write(to: fileUrl, atomically: true, encoding: .utf8)

        indexCacheLock.lock()
        indexMutationVersionByBookUrl[bookUrl, default: 0] &+= 1
        if var cached = cachedIndicesByBookUrl[bookUrl] {
            cached.insert(index)
            cachedIndicesByBookUrl[bookUrl] = cached
        }
        indexCacheLock.unlock()
        BookCacheVersionRegistry.shared.bumpChapter(bookUrl: bookUrl, index: index)
    }

    public func calculateBookCacheSize(bookUrl: String) -> Int64 {
        var total: Int64 = 0
        for dir in readDirectories(for: bookUrl) where fileManager.fileExists(atPath: dir.path) {
            total += directorySize(at: dir)
        }
        return total
    }

    public func getBookCacheInfo(bookUrl: String, totalChapters: Int) -> BookCacheInfo {
        indexCacheLock.lock()
        let versionBefore = indexMutationVersionByBookUrl[bookUrl] ?? 0
        indexCacheLock.unlock()

        let scanned = scanBookDirectories(bookUrl: bookUrl)

        indexCacheLock.lock()
        if (indexMutationVersionByBookUrl[bookUrl] ?? 0) == versionBefore {
            cachedIndicesByBookUrl[bookUrl] = scanned.indices
        }
        indexCacheLock.unlock()

        return BookCacheInfo(
            bookUrl: bookUrl,
            cachedCount: scanned.indices.count,
            totalCount: totalChapters,
            sizeInBytes: scanned.totalBytes)
    }

    public func clearBookCache(bookUrl: String) throws {
        for dir in readDirectories(for: bookUrl) where fileManager.fileExists(atPath: dir.path) {
            try fileManager.removeItem(at: dir)
        }
        indexCacheLock.lock()
        indexMutationVersionByBookUrl[bookUrl, default: 0] &+= 1
        cachedIndicesByBookUrl.removeValue(forKey: bookUrl)
        indexCacheLock.unlock()
        BookCacheVersionRegistry.shared.bumpBook(bookUrl: bookUrl)
    }

    public func clearAllCache() throws {
        if fileManager.fileExists(atPath: baseDirectory.path) {
            let entries = try fileManager.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil)
            for entry in entries where !Self.isLocalCacheEntryName(entry.lastPathComponent) {
                try fileManager.removeItem(at: entry)
            }
        }
        for dir in residualTemporaryDirectories() {
            if let items = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for item in items {
                    try? fileManager.removeItem(at: item)
                }
            }
        }
        indexCacheLock.lock()
        for key in cachedIndicesByBookUrl.keys where !key.hasPrefix("local://") {
            cachedIndicesByBookUrl.removeValue(forKey: key)
            indexMutationVersionByBookUrl[key, default: 0] &+= 1
        }
        indexCacheLock.unlock()
        BookCacheVersionRegistry.shared.bumpNonLocalAll()
    }

    public func calculateTotalCacheSize() -> Int64 {
        var totalSize: Int64 = 0
        if fileManager.fileExists(atPath: baseDirectory.path),
           let entries = try? fileManager.contentsOfDirectory(
               at: baseDirectory,
               includingPropertiesForKeys: [.fileSizeKey],
               options: [.skipsHiddenFiles]) {
            for entry in entries where !Self.isLocalCacheEntryName(entry.lastPathComponent) {
                totalSize += directorySize(at: entry)
            }
        }
        for dir in residualTemporaryDirectories() {
            totalSize += directorySize(at: dir)
        }
        return totalSize
    }

    private func scanCachedIndicesFromDisk(bookUrl: String) -> Set<Int> {
        var indices = Set<Int>()
        for dir in readDirectories(for: bookUrl) {
            guard let files = try? fileManager.contentsOfDirectory(atPath: dir.path) else {
                continue
            }
            for file in files where file.hasSuffix(".txt") {
                let name = (file as NSString).deletingPathExtension
                if let idx = Int(name) {
                    indices.insert(idx)
                }
            }
        }
        return indices
    }

    private func scanBookDirectories(bookUrl: String) -> (indices: Set<Int>, totalBytes: Int64) {
        var indices = Set<Int>()
        var totalBytes: Int64 = 0
        for dir in readDirectories(for: bookUrl) where fileManager.fileExists(atPath: dir.path) {
            guard let enumerator = fileManager.enumerator(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]) else {
                continue
            }
            for case let url as URL in enumerator {
                if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
                   let size = values.fileSize {
                    totalBytes += Int64(size)
                }
                if url.pathExtension == "txt",
                   let idx = Int(url.deletingPathExtension().lastPathComponent) {
                    indices.insert(idx)
                }
            }
        }
        return (indices, totalBytes)
    }

    private func residualTemporaryDirectories() -> [URL] {
        guard localBooksDirectory != nil else { return [] }
        var dirs = [
            fileManager.temporaryDirectory.appendingPathComponent("LegadoImportStaging", isDirectory: true),
        ]
        if let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
            dirs.append(docs.appendingPathComponent("Inbox", isDirectory: true))
        }
        return dirs
    }

    private func directorySize(at targetUrl: URL) -> Int64 {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: targetUrl.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let values = try? targetUrl.resourceValues(forKeys: [.fileSizeKey])
            return Int64(values?.fileSize ?? 0)
        }
        guard let enumerator = fileManager.enumerator(
            at: targetUrl,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]) else {
            return 0
        }
        var sum: Int64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                sum += Int64(size)
            }
        }
        return sum
    }
}
