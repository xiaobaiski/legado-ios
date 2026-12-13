import Foundation

/// 本地章节正文与缓存数据仓库协议
public protocol BookCacheRepository: Sendable {
    /// 检查指定书籍的指定章节是否已缓存在磁盘
    func isChapterCached(bookUrl: String, index: Int) -> Bool

    /// 获取指定书籍已缓存的章节索引集合
    func getCachedChapterIndices(bookUrl: String) -> Set<Int>

    /// 读取已缓存的章节文本
    func getCachedChapterContent(bookUrl: String, index: Int) -> String?

    /// 写入章节内容至磁盘缓存
    func saveChapterContent(bookUrl: String, index: Int, content: String) throws

    /// 计算指定书籍占用的缓存字节数
    func calculateBookCacheSize(bookUrl: String) -> Int64

    /// 获取指定书籍的缓存详情
    func getBookCacheInfo(bookUrl: String, totalChapters: Int) -> BookCacheInfo

    /// 清空指定书籍的本地章节正文与缓存
    func clearBookCache(bookUrl: String) throws

    /// 清空所有书籍的本地章节正文与缓存
    func clearAllCache() throws

    /// 计算所有书籍占用的总缓存字节数
    func calculateTotalCacheSize() -> Int64
}

/// 线程安全的本地章节缓存版本注册表：在缓存改写/清理时原子递增版本号，驱动 L1 内存缓存按需失效
public final class BookCacheVersionRegistry: @unchecked Sendable {
    public static let shared = BookCacheVersionRegistry()

    public struct Version: Equatable, Sendable {
        public let nonLocalGlobal: UInt64
        public let allGlobal: UInt64
        public let book: UInt64
        public let chapter: UInt64
    }

    private struct ChapterKey: Hashable {
        let bookUrl: String
        let index: Int
    }

    private let lock = NSLock()
    private var nonLocalGlobalVersion: UInt64 = 0
    private var allGlobalVersion: UInt64 = 0
    private var bookVersions: [String: UInt64] = [:]
    private var chapterVersions: [ChapterKey: UInt64] = [:]

    public init() {}

    public func bumpChapter(bookUrl: String, index: Int) {
        lock.lock()
        chapterVersions[ChapterKey(bookUrl: bookUrl, index: index), default: 0] &+= 1
        lock.unlock()
    }

    public func bumpBook(bookUrl: String) {
        lock.lock()
        bookVersions[bookUrl, default: 0] &+= 1
        chapterVersions = chapterVersions.filter { $0.key.bookUrl != bookUrl }
        lock.unlock()
    }

    public func bumpNonLocalAll() {
        lock.lock()
        nonLocalGlobalVersion &+= 1
        bookVersions = bookVersions.filter { $0.key.hasPrefix("local://") }
        chapterVersions = chapterVersions.filter { $0.key.bookUrl.hasPrefix("local://") }
        lock.unlock()
    }

    public func bumpAll() {
        lock.lock()
        allGlobalVersion &+= 1
        nonLocalGlobalVersion &+= 1
        bookVersions.removeAll()
        chapterVersions.removeAll()
        lock.unlock()
    }

    public func version(for bookUrl: String, index: Int) -> Version {
        lock.lock()
        defer { lock.unlock() }
        return Version(
            nonLocalGlobal: bookUrl.hasPrefix("local://") ? 0 : nonLocalGlobalVersion,
            allGlobal: allGlobalVersion,
            book: bookVersions[bookUrl] ?? 0,
            chapter: chapterVersions[ChapterKey(bookUrl: bookUrl, index: index)] ?? 0)
    }
}
