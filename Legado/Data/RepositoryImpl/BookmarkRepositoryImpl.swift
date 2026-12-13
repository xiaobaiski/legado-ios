import Foundation
import SwiftData

/// 基于 SwiftData @ModelActor 的书签数据仓储实现
@ModelActor
public actor BookmarkRepositoryImpl: BookmarkRepository {
    public func getAllBookmarks() throws -> [Bookmark] {
        let descriptor = FetchDescriptor<BookmarkEntity>(
            sortBy: [
                SortDescriptor(\.bookName, order: .forward),
                SortDescriptor(\.chapterIndex, order: .forward),
                SortDescriptor(\.time, order: .reverse),
            ])
        let entities = try modelContext.fetch(descriptor)
        return entities.map { $0.toDomain() }
    }

    public func getBookmarks(bookName: String, bookAuthor: String) throws -> [Bookmark] {
        let predicate = #Predicate<BookmarkEntity> { entity in
            entity.bookName == bookName && entity.bookAuthor == bookAuthor
        }
        let descriptor = FetchDescriptor<BookmarkEntity>(
            predicate: predicate,
            sortBy: [
                SortDescriptor(\.chapterIndex, order: .forward),
                SortDescriptor(\.chapterPos, order: .forward),
                SortDescriptor(\.time, order: .reverse),
            ])
        let entities = try modelContext.fetch(descriptor)
        return entities.map { $0.toDomain() }
    }

    public func saveBookmark(_ bookmark: Bookmark) throws {
        let targetId = bookmark.id
        let predicate = #Predicate<BookmarkEntity> { entity in
            entity.id == targetId
        }
        let descriptor = FetchDescriptor<BookmarkEntity>(predicate: predicate)

        if let existing = try modelContext.fetch(descriptor).first {
            existing.chapterIndex = bookmark.chapterIndex
            existing.chapterPos = bookmark.chapterPos
            existing.chapterName = bookmark.chapterName
            existing.bookText = bookmark.bookText
            existing.content = bookmark.content
        } else {
            let entity = BookmarkEntity(from: bookmark)
            modelContext.insert(entity)
        }
        try modelContext.save()
    }

    public func saveBookmarks(_ bookmarks: [Bookmark]) throws {
        guard !bookmarks.isEmpty else { return }
        var deduplicated: [Bookmark] = []
        var indexById: [String: Int] = [:]
        for bookmark in bookmarks {
            if let existingIdx = indexById[bookmark.id] {
                deduplicated[existingIdx] = bookmark
            } else {
                indexById[bookmark.id] = deduplicated.count
                deduplicated.append(bookmark)
            }
        }

        let targetIds = Array(indexById.keys)
        var existingById: [String: BookmarkEntity] = [:]
        for start in stride(from: 0, to: targetIds.count, by: 500) {
            let batch = Array(targetIds[start ..< min(start + 500, targetIds.count)])
            let predicate = #Predicate<BookmarkEntity> { batch.contains($0.id) }
            let fetched = try modelContext.fetch(FetchDescriptor<BookmarkEntity>(predicate: predicate))
            for entity in fetched {
                existingById[entity.id] = entity
            }
        }

        for bookmark in deduplicated {
            if let existing = existingById[bookmark.id] {
                existing.chapterIndex = bookmark.chapterIndex
                existing.chapterPos = bookmark.chapterPos
                existing.chapterName = bookmark.chapterName
                existing.bookText = bookmark.bookText
                existing.content = bookmark.content
            } else {
                let entity = BookmarkEntity(from: bookmark)
                existingById[bookmark.id] = entity
                modelContext.insert(entity)
            }
        }
        try modelContext.save()
    }

    public func deleteBookmark(id: String) throws {
        let predicate = #Predicate<BookmarkEntity> { entity in
            entity.id == id
        }
        let descriptor = FetchDescriptor<BookmarkEntity>(predicate: predicate)
        let entities = try modelContext.fetch(descriptor)
        for entity in entities {
            modelContext.delete(entity)
        }
        try modelContext.save()
    }

    public func deleteBookmarks(ids: [String]) throws {
        let targetIds = Array(Set(ids))
        guard !targetIds.isEmpty else { return }
        for start in stride(from: 0, to: targetIds.count, by: 500) {
            let batch = Array(targetIds[start ..< min(start + 500, targetIds.count)])
            let predicate = #Predicate<BookmarkEntity> { entity in
                batch.contains(entity.id)
            }
            let descriptor = FetchDescriptor<BookmarkEntity>(predicate: predicate)
            let entities = try modelContext.fetch(descriptor)
            for entity in entities {
                modelContext.delete(entity)
            }
        }
        try modelContext.save()
    }

    public func getBookmarks(bookUrl: String) throws -> [Bookmark] {
        let predicate = #Predicate<BookmarkEntity> { entity in
            entity.bookUrl == bookUrl
        }
        let descriptor = FetchDescriptor<BookmarkEntity>(
            predicate: predicate,
            sortBy: [
                SortDescriptor(\.chapterIndex, order: .forward),
                SortDescriptor(\.chapterPos, order: .forward),
                SortDescriptor(\.time, order: .reverse),
            ])
        return try modelContext.fetch(descriptor).map { $0.toDomain() }
    }

    public func deleteBookmarks(forBookUrl bookUrl: String) throws {
        let predicate = #Predicate<BookmarkEntity> { entity in
            entity.bookUrl == bookUrl
        }
        let descriptor = FetchDescriptor<BookmarkEntity>(predicate: predicate)
        for entity in try modelContext.fetch(descriptor) {
            modelContext.delete(entity)
        }
        try modelContext.save()
    }

    public func updateBookMetadata(bookUrl: String, bookName: String, bookAuthor: String) throws {
        let predicate = #Predicate<BookmarkEntity> { entity in
            entity.bookUrl == bookUrl
        }
        let descriptor = FetchDescriptor<BookmarkEntity>(predicate: predicate)
        let entities = try modelContext.fetch(descriptor)
        guard !entities.isEmpty else { return }

        let currentIds = Set(entities.map(\.id))
        let candidateIds = entities.map { "\(bookName)_\(bookAuthor)_\($0.time)" }
        var occupiedIds = Set<String>()
        for start in stride(from: 0, to: candidateIds.count, by: 500) {
            let batch = Array(candidateIds[start ..< min(start + 500, candidateIds.count)])
            let collisionPredicate = #Predicate<BookmarkEntity> { batch.contains($0.id) }
            let existingCollisions = try modelContext.fetch(
                FetchDescriptor<BookmarkEntity>(predicate: collisionPredicate))
            for item in existingCollisions where !currentIds.contains(item.id) {
                occupiedIds.insert(item.id)
            }
        }

        for entity in entities {
            entity.bookName = bookName
            entity.bookAuthor = bookAuthor
            var candidateTime = entity.time
            var nextId = "\(bookName)_\(bookAuthor)_\(candidateTime)"
            while occupiedIds.contains(nextId) {
                candidateTime += 1
                nextId = "\(bookName)_\(bookAuthor)_\(candidateTime)"
            }
            entity.time = candidateTime
            entity.id = nextId
            occupiedIds.insert(nextId)
        }
        try modelContext.save()
    }
}
