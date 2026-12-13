import Foundation

/// 正文全文内容检索用例 (跨章节多段落关键词匹配与上下文提取，坐标与排版引擎完全对齐)
public final class SearchBookContentUseCase: Sendable {
    public init() {}

    /// 流式并发检索指定全书章节内的关键词命中项
    public func search(
        keyword: String,
        book: Book,
        chapters: [Chapter],
        getChapterContentUseCase: GetChapterContentUseCase,
        config: ReaderConfig? = nil,
        maxMatches: Int = 200) -> AsyncStream<BookSearchMatch> {
        let cleanKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)

        return AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                let resolvedConfig = config ?? ReaderConfigStore.load()
                let convertedKeyword = resolvedConfig.chineseConversion.convert(cleanKeyword)
                guard !convertedKeyword.isEmpty, !chapters.isEmpty else {
                    continuation.finish()
                    return
                }

                var matchCount = 0
                for chapter in chapters {
                    if Task.isCancelled || matchCount >= maxMatches {
                        break
                    }
                    let chapterMatches = await Self.searchChapter(
                        chapter,
                        keyword: convertedKeyword,
                        book: book,
                        config: resolvedConfig,
                        getChapterContentUseCase: getChapterContentUseCase)
                    for match in chapterMatches {
                        if Task.isCancelled || matchCount >= maxMatches {
                            break
                        }
                        continuation.yield(match)
                        matchCount += 1
                    }
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private static func searchChapter(
        _ chapter: Chapter,
        keyword: String,
        book: Book,
        config: ReaderConfig,
        getChapterContentUseCase: GetChapterContentUseCase) async -> [BookSearchMatch] {
        guard let rawContent = try? await getChapterContentUseCase.execute(
            chapter: chapter,
            origin: book.origin,
            forceRefresh: false,
            cacheInMemory: false),
              !rawContent.isEmpty,
              !Task.isCancelled else {
            return []
        }

        let built = TextLayoutEngine.shared.buildPaginatedFullText(
            chapterTitle: chapter.title,
            content: rawContent,
            config: config,
            bookName: book.name,
            bookOrigin: book.origin)

        return extractMatches(
            keyword: keyword,
            content: built.fullText,
            startLocation: built.titlePrefixLength,
            chapter: chapter)
    }

    private static func extractMatches(
        keyword: String,
        content: String,
        startLocation: Int = 0,
        chapter: Chapter) -> [BookSearchMatch] {
        var results: [BookSearchMatch] = []
        let nsContent = content as NSString
        let safeStart = min(max(0, startLocation), nsContent.length)
        var searchRange = NSRange(location: safeStart, length: nsContent.length - safeStart)

        while searchRange.location < nsContent.length {
            let found = nsContent.range(
                of: keyword,
                options: .caseInsensitive,
                range: searchRange)

            if found.location == NSNotFound {
                break
            }

            // 按 UTF-16 字形边界裁剪前后上下文，避免截断生僻字或 Emoji 代理对
            let prefixStart = max(safeStart, found.location - 18)
            let suffixEnd = min(nsContent.length, found.location + found.length + 28)
            let rawRange = NSRange(location: prefixStart, length: suffixEnd - prefixStart)
            let safeRange = nsContent.rangeOfComposedCharacterSequences(for: rawRange)
            var snippet = nsContent.substring(with: safeRange)
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\u{3000} \t"))

            if safeRange.location > safeStart {
                snippet = "..." + snippet
            }
            if safeRange.location + safeRange.length < nsContent.length {
                snippet += "..."
            }

            results.append(BookSearchMatch(
                chapterIndex: chapter.index,
                chapterTitle: chapter.title,
                snippet: snippet,
                matchOffset: found.location,
                matchLength: found.length))

            searchRange.location = found.location + max(found.length, 1)
            searchRange.length = nsContent.length - searchRange.location
        }

        return results
    }
}
