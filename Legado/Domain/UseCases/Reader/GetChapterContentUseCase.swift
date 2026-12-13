import Foundation

/// 章节正文两级本地缓存与读取用例 (L1 内存 -> L2 磁盘)
public final class GetChapterContentUseCase: @unchecked Sendable {
    private final class CachedChapterEntry {
        let content: String
        let version: BookCacheVersionRegistry.Version

        init(content: String, version: BookCacheVersionRegistry.Version) {
            self.content = content
            self.version = version
        }
    }

    private let cacheRepository: BookCacheRepository
    private let memoryCache = NSCache<NSString, CachedChapterEntry>()

    public init(cacheRepository: BookCacheRepository = BookCacheRepositoryImpl()) {
        self.cacheRepository = cacheRepository
        memoryCache.countLimit = 24
        memoryCache.totalCostLimit = 8 * 1024 * 1024
    }

    /// 获取章节正文内容（先查 L1 内存，未命中时读取 L2 磁盘持久化）
    public func execute(
        chapter: Chapter,
        origin _: String = "local",
        forceRefresh: Bool = false,
        cacheInMemory: Bool = true) async throws -> String {
        let cacheKey = "\(chapter.bookUrl)_\(chapter.index)" as NSString
        let currentVersion = BookCacheVersionRegistry.shared.version(
            for: chapter.bookUrl,
            index: chapter.index)

        if !forceRefresh,
           let cachedMemory = memoryCache.object(forKey: cacheKey),
           cachedMemory.version == currentVersion {
            return cachedMemory.content
        }

        if let diskContent = cacheRepository.getCachedChapterContent(
            bookUrl: chapter.bookUrl,
            index: chapter.index) {
            if cacheInMemory {
                let latestVersion = BookCacheVersionRegistry.shared.version(
                    for: chapter.bookUrl,
                    index: chapter.index)
                memoryCache.setObject(
                    CachedChapterEntry(content: diskContent, version: latestVersion),
                    forKey: cacheKey,
                    cost: max(diskContent.utf8.count, 1))
            }
            return diskContent
        }

        memoryCache.removeObject(forKey: cacheKey)
        return ""
    }

    /// 预热下一章正文至内存缓存
    public func preload(chapter: Chapter, origin _: String = "local") {
        let keyString = "\(chapter.bookUrl)_\(chapter.index)"
        let currentVersion = BookCacheVersionRegistry.shared.version(
            for: chapter.bookUrl,
            index: chapter.index)
        if let existing = memoryCache.object(forKey: keyString as NSString),
           existing.version == currentVersion {
            return
        }
        let bookUrl = chapter.bookUrl
        let index = chapter.index
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            if let diskContent = self.cacheRepository.getCachedChapterContent(
                bookUrl: bookUrl,
                index: index) {
                let latestVersion = BookCacheVersionRegistry.shared.version(for: bookUrl, index: index)
                self.memoryCache.setObject(
                    CachedChapterEntry(content: diskContent, version: latestVersion),
                    forKey: keyString as NSString,
                    cost: max(diskContent.utf8.count, 1))
            }
        }
    }

    /// 写入本地章节正文与缓存
    public func saveChapterCache(content: String, bookUrl: String, index: Int) {
        try? cacheRepository.saveChapterContent(bookUrl: bookUrl, index: index, content: content)
        let cacheKey = "\(bookUrl)_\(index)" as NSString
        let version = BookCacheVersionRegistry.shared.version(for: bookUrl, index: index)
        memoryCache.setObject(
            CachedChapterEntry(content: content, version: version),
            forKey: cacheKey,
            cost: max(content.utf8.count, 1))
    }

    /// 使指定书籍的内存缓存失效
    public func invalidate(bookUrl: String) {
        BookCacheVersionRegistry.shared.bumpBook(bookUrl: bookUrl)
    }

    /// 清空全部内存章节缓存
    public func invalidateAll() {
        BookCacheVersionRegistry.shared.bumpAll()
        memoryCache.removeAllObjects()
    }

    /// 判断指定章节是否已缓存在磁盘
    public func isChapterCached(bookUrl: String, index: Int) -> Bool {
        cacheRepository.isChapterCached(bookUrl: bookUrl, index: index)
    }
}
