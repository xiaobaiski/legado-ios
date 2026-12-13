import Foundation

// MARK: - 进度、书签、分组与规则恢复流水线

extension RestoreFromWebDAVUseCase {
    func restoreProgressAndMetadata(
        bundle: WebDAVBackupBundle,
        remoteProgressItems: [WebDAVBookProgress],
        localBooks: inout [Book],
        dirtyBookUrls: inout Set<String>,
        handledArchiveUrls: Set<String>) async throws -> ProgressRestoreResult {
        var syncResult = syncRemoteBooks(
            bundle.books,
            localBooks: &localBooks,
            dirtyBookUrls: &dirtyBookUrls,
            handledArchiveUrls: handledArchiveUrls)

        if !remoteProgressItems.isEmpty {
            let appliedUrls = applyRealtimeProgressItems(
                remoteProgressItems,
                localBooks: &localBooks,
                dirtyBookUrls: &dirtyBookUrls)
            syncResult.syncedUrls.formUnion(appliedUrls)
        }

        if let records = bundle.readRecords, !records.isEmpty {
            readRecordStore.mergeRecords(records)
        }

        let bookmarkCount = try await restoreBookmarks(
            bundle.bookmarks,
            localBooks: localBooks,
            skippedUrls: syncResult.skippedUrls)

        try await restoreBookGroups(bundle.bookGroups, books: localBooks)

        return ProgressRestoreResult(
            books: syncResult.syncedUrls.count,
            bookmarks: bookmarkCount,
            skipped: syncResult.skipped)
    }

    func syncRemoteBooks(
        _ remoteBooks: [Book],
        localBooks: inout [Book],
        dirtyBookUrls: inout Set<String>,
        handledArchiveUrls: Set<String>) -> BookSyncResult {
        var syncedUrls = handledArchiveUrls
        var skippedBooks = 0
        var skippedUrls = Set<String>()

        for remoteBook in remoteBooks {
            if let existing = WebDAVSyncHelper.findMatchingBook(
                name: remoteBook.name,
                author: remoteBook.author,
                bookUrl: remoteBook.bookUrl,
                in: localBooks) {
                let merged = WebDAVSyncHelper.mergeRemoteProgress(
                    remote: remoteBook,
                    into: existing,
                    preferRemote: true)
                upsertLocalBook(merged, in: &localBooks)
                dirtyBookUrls.insert(merged.bookUrl)
                syncedUrls.insert(merged.bookUrl)
                continue
            }
            if WebDAVSyncHelper.isLocalImportedBook(remoteBook),
               bookCacheRepository?.getCachedChapterIndices(bookUrl: remoteBook.bookUrl).isEmpty != false {
                skippedBooks += 1
                skippedUrls.insert(remoteBook.bookUrl)
                continue
            }

            localBooks.append(remoteBook)
            dirtyBookUrls.insert(remoteBook.bookUrl)
            syncedUrls.insert(remoteBook.bookUrl)
        }
        return BookSyncResult(syncedUrls: syncedUrls, skipped: skippedBooks, skippedUrls: skippedUrls)
    }

    func applyRealtimeProgressItems(
        _ items: [WebDAVBookProgress],
        localBooks: inout [Book],
        dirtyBookUrls: inout Set<String>) -> Set<String> {
        var updatedUrls = Set<String>()
        for item in items {
            guard let existing = WebDAVSyncHelper.findMatchingBook(
                name: item.name,
                author: item.author,
                bookUrl: item.bookUrl,
                in: localBooks),
                  let merged = WebDAVSyncHelper.mergeProgressItem(item, into: existing, preferRemote: false) else {
                continue
            }
            upsertLocalBook(merged, in: &localBooks)
            dirtyBookUrls.insert(merged.bookUrl)
            updatedUrls.insert(merged.bookUrl)
        }
        return updatedUrls
    }

    func upsertLocalBook(_ book: Book, in localBooks: inout [Book]) {
        if let idx = localBooks.firstIndex(where: { $0.bookUrl == book.bookUrl }) {
            localBooks[idx] = book
        } else {
            localBooks.append(book)
        }
    }

    func restoreBookmarks(
        _ bookmarks: [Bookmark]?,
        localBooks: [Book],
        skippedUrls: Set<String>) async throws -> Int {
        guard let bookmarkRepository, let bookmarks, !bookmarks.isEmpty else { return 0 }
        var toSave: [Bookmark] = []
        toSave.reserveCapacity(bookmarks.count)
        for bookmark in bookmarks where !skippedUrls.contains(bookmark.bookUrl) {
            let matched = WebDAVSyncHelper.findMatchingBook(
                name: bookmark.bookName,
                author: bookmark.bookAuthor,
                bookUrl: bookmark.bookUrl,
                in: localBooks)
            guard matched != nil || !bookmark.bookUrl.hasPrefix("local://") else { continue }
            let targetUrl = matched?.bookUrl ?? bookmark.bookUrl
            toSave.append(Bookmark(
                time: bookmark.time,
                bookName: bookmark.bookName,
                bookAuthor: bookmark.bookAuthor,
                bookUrl: targetUrl,
                chapterIndex: bookmark.chapterIndex,
                chapterPos: bookmark.chapterPos,
                chapterName: bookmark.chapterName,
                bookText: bookmark.bookText,
                content: bookmark.content))
        }
        if !toSave.isEmpty {
            try await bookmarkRepository.saveBookmarks(toSave)
        }
        return toSave.count
    }

    func restoreBookGroups(_ remoteGroups: [BookGroup]?, books: [Book]) async throws {
        guard let bookGroupRepository else { return }
        let existing = try await bookGroupRepository.getGroups()
        var existingNames = Set(existing.map(\.name))
        var existingIds = Set(existing.map(\.id))
        var nextOrder = (existing.map(\.order).max() ?? -1) + 1
        let reservedNames: Set<String> = ["全部", "在读", "未读", "完结"]
        var groupsToSave: [BookGroup] = []

        for group in remoteGroups ?? [] {
            let trimmed = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !reservedNames.contains(trimmed),
                  !existingNames.contains(trimmed) else { continue }
            let groupId = existingIds.contains(group.id) ? UUID().uuidString : group.id
            groupsToSave.append(BookGroup(id: groupId, name: trimmed, order: nextOrder))
            existingNames.insert(trimmed)
            existingIds.insert(groupId)
            nextOrder += 1
        }

        for book in books {
            guard let rawName = book.groupName else { continue }
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !reservedNames.contains(trimmed),
                  !existingNames.contains(trimmed) else { continue }
            let group = BookGroup(name: trimmed, order: nextOrder)
            groupsToSave.append(group)
            existingNames.insert(trimmed)
            existingIds.insert(group.id)
            nextOrder += 1
        }

        if !groupsToSave.isEmpty {
            try await bookGroupRepository.saveGroups(groupsToSave)
        }
    }

    func restoreRulesAndConfig(bundle: WebDAVBackupBundle) -> Int {
        if !bundle.replaceRules.isEmpty {
            replaceRuleStore.saveRules(bundle.replaceRules)
        }
        if let txtRules = bundle.txtTocRules, !txtRules.isEmpty {
            txtTocRuleStore.saveRules(txtRules)
        }
        if let configJson = bundle.readerConfigJson, !configJson.isEmpty {
            readerConfigImporter(configJson)
        }
        return bundle.replaceRules.count + (bundle.txtTocRules?.count ?? 0)
    }
}

struct ProgressRestoreResult {
    let books: Int
    let bookmarks: Int
    let skipped: Int
}

struct BookSyncResult {
    var syncedUrls: Set<String>
    let skipped: Int
    let skippedUrls: Set<String>
}
