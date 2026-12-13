import Foundation

/// 获取书籍目录章节列表用例（纯本地存储读取，支持本地 TXT 修改目录规则后强制重分章）
public final class GetBookTocUseCase: Sendable {
    private let bookRepository: BookRepository
    private let bookCacheRepository: BookCacheRepository

    public init(
        bookRepository: BookRepository,
        bookCacheRepository: BookCacheRepository = BookCacheRepositoryImpl()) {
        self.bookRepository = bookRepository
        self.bookCacheRepository = bookCacheRepository
    }

    public func execute(book: Book, forceRefresh: Bool = false) async throws -> [Chapter] {
        let existing = try await bookRepository.getChapters(for: book.bookUrl)
        guard forceRefresh,
              book.isLocalFile,
              book.originName == "本地书籍",
              !existing.isEmpty else {
            return existing
        }
        return try await resplitTxtChaptersIfPossible(book: book, existing: existing) ?? existing
    }

    private func resplitTxtChaptersIfPossible(book: Book, existing: [Chapter]) async throws -> [Chapter]? {
        let fullText = combineCachedChapterText(bookUrl: book.bookUrl, existing: existing)
        guard !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let reparsed = TxtTocParser.parse(text: fullText)
        guard !reparsed.isEmpty, shouldApplyResplit(reparsed: reparsed, existing: existing) else {
            return nil
        }
        return try await persistResplitChapters(reparsed, for: book)
    }

    private func combineCachedChapterText(bookUrl: String, existing: [Chapter]) -> String {
        var sections: [String] = []
        sections.reserveCapacity(existing.count)
        for chapter in existing {
            guard let body = bookCacheRepository.getCachedChapterContent(
                bookUrl: bookUrl,
                index: chapter.index) else {
                continue
            }
            if shouldKeepBodyWithoutPrependingTitle(title: chapter.title, body: body) {
                sections.append(body)
            } else {
                sections.append("\(chapter.title)\n\(body)")
            }
        }
        return sections.joined(separator: "\n")
    }

    private func shouldKeepBodyWithoutPrependingTitle(title: String, body: String) -> Bool {
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDefaultChunk = title.hasPrefix("第 ") && title.hasSuffix(" 节")
        let isGenericTitle = title == "正文" || title == "前言"
        return isDefaultChunk || isGenericTitle || trimmedBody.hasPrefix(title)
    }

    private func shouldApplyResplit(reparsed: [ParsedTxtChapter], existing: [Chapter]) -> Bool {
        reparsed.count != existing.count
            || zip(reparsed, existing).contains(where: { $0.title != $1.title })
    }

    private func persistResplitChapters(_ reparsed: [ParsedTxtChapter], for book: Book) async throws -> [Chapter] {
        try? bookCacheRepository.clearBookCache(bookUrl: book.bookUrl)
        BookCacheVersionRegistry.shared.bumpBook(bookUrl: book.bookUrl)

        let chapters = reparsed.map { item in
            Chapter(
                url: "\(book.bookUrl)/\(item.index)",
                title: item.title,
                bookUrl: book.bookUrl,
                index: item.index,
                isCached: true)
        }
        for item in reparsed {
            try bookCacheRepository.saveChapterContent(bookUrl: book.bookUrl, index: item.index, content: item.content)
        }
        try await bookRepository.saveChapters(chapters, for: book.bookUrl)
        try await bookRepository.saveBook(updatedBookMetadata(book, chapters: chapters))
        return chapters
    }

    private func updatedBookMetadata(_ book: Book, chapters: [Chapter]) -> Book {
        var updatedBook = book
        updatedBook.totalChapterNum = chapters.count
        updatedBook.latestChapterTitle = chapters.last?.title
        if chapters.indices.contains(updatedBook.durChapterIndex) {
            updatedBook.durChapterTitle = chapters[updatedBook.durChapterIndex].title
        } else {
            updatedBook.durChapterIndex = max(min(updatedBook.durChapterIndex, chapters.count - 1), 0)
            updatedBook.durChapterPos = 0
            updatedBook.durChapterTitle = chapters.first?.title
        }
        return updatedBook
    }
}
