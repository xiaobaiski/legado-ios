import Foundation

extension BookshelfViewModel {
    func performBatchRemove() {
        let targets = Array(state.displayedSelectedBookUrls)
        guard !targets.isEmpty else { return }

        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            guard let self else { return }
            var removedCount = 0
            var lastError: Error?
            for bookUrl in targets {
                if Task.isCancelled { return }
                do {
                    try await self.removeBookFromShelfUseCase.execute(bookUrl: bookUrl)
                    removedCount += 1
                } catch {
                    lastError = error
                }
            }
            guard !Task.isCancelled else { return }
            let books = (try? await self.getBookshelfUseCase.execute()) ?? self.state.books
            guard !Task.isCancelled else { return }
            self.updateState {
                $0.books = books
                $0.selectedBookUrls.removeAll()
                $0.isBatchMode = false
            }
            if removedCount > 0 {
                self.emitEffect(.showToast("已成功移出 \(removedCount) 本书"))
                self.emitEffect(.hapticFeedback)
            } else if let lastError {
                self.emitEffect(.showToast("批量移出失败: \(lastError.localizedDescription)"))
            }
        }
    }

    func performBatchMove(groupName: String?) {
        let targets = state.displayedSelectedBookUrls
        guard !targets.isEmpty, let saveBookToShelfUseCase else { return }

        let snapshot = state.books
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            guard let self else { return }
            var movedCount = 0
            var lastError: Error?
            for book in snapshot where targets.contains(book.bookUrl) {
                if Task.isCancelled { return }
                var updated = book
                updated.groupName = groupName
                do {
                    try await saveBookToShelfUseCase.execute(updated)
                    movedCount += 1
                } catch {
                    lastError = error
                }
            }
            guard !Task.isCancelled else { return }
            let books = (try? await self.getBookshelfUseCase.execute()) ?? self.state.books
            guard !Task.isCancelled else { return }
            self.updateState {
                $0.books = books
                $0.selectedBookUrls.removeAll()
                $0.isBatchMode = false
            }
            if movedCount > 0 {
                let targetTitle = groupName ?? "未分组"
                self.emitEffect(.showToast("已将 \(movedCount) 本书移动至「\(targetTitle)」"))
                self.emitEffect(.hapticFeedback)
            } else if let lastError {
                self.emitEffect(.showToast("批量移动失败: \(lastError.localizedDescription)"))
            }
        }
    }

    func performMoveSingleBook(bookUrl: String, groupName: String?) {
        guard let book = state.books.first(where: { $0.bookUrl == bookUrl }),
              let saveBookToShelfUseCase else { return }

        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            guard let self else { return }
            do {
                var updated = book
                updated.groupName = groupName
                try await saveBookToShelfUseCase.execute(updated)
                guard !Task.isCancelled else { return }
                let books = try await self.getBookshelfUseCase.execute()
                guard !Task.isCancelled else { return }
                self.updateState { $0.books = books }
                let targetTitle = groupName ?? "未分组"
                self.emitEffect(.showToast("已将《\(book.name)》移动至「\(targetTitle)」"))
                self.emitEffect(.hapticFeedback)
            } catch {
                guard !Task.isCancelled else { return }
                self.emitEffect(.showToast("移动分组失败: \(error.localizedDescription)"))
            }
        }
    }

    func performAddGroup(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if state.groups.contains(trimmed) {
            emitEffect(.showToast("分组「\(trimmed)」已存在或为系统内置分组"))
            return
        }
        let nextOrder = (state.customGroups.map(\.order).max() ?? -1) + 1
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let group = BookGroup(name: trimmed, order: nextOrder)
                try await self.saveBookGroupUseCase?.execute(group)
                guard !Task.isCancelled else { return }
                self.loadData(force: true)
                self.emitEffect(.showToast("分组「\(trimmed)」创建成功"))
                self.emitEffect(.hapticFeedback)
            } catch {
                guard !Task.isCancelled else { return }
                self.emitEffect(.showToast("创建分组失败: \(error.localizedDescription)"))
            }
        }
    }

    func performDeleteGroup(id: String) {
        let deletedName = state.customGroups.first(where: { $0.id == id })?.name
        let snapshotBooks = state.books
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.deleteBookGroupUseCase?.execute(id: id)
                guard !Task.isCancelled else { return }
                if let deletedName, let saveBookToShelfUseCase {
                    for book in snapshotBooks where book.groupName == deletedName {
                        if Task.isCancelled { return }
                        var updated = book
                        updated.groupName = nil
                        try await saveBookToShelfUseCase.execute(updated)
                    }
                    guard !Task.isCancelled else { return }
                    if self.state.selectedGroup == deletedName {
                        self.updateState { $0.selectedGroup = "全部" }
                    }
                }
                self.loadData(force: true)
                self.emitEffect(.showToast("已删除分组"))
                self.emitEffect(.hapticFeedback)
            } catch {
                guard !Task.isCancelled else { return }
                self.emitEffect(.showToast("删除分组失败: \(error.localizedDescription)"))
            }
        }
    }

    func performUpdateBookMetadata(bookUrl: String, name: String, author: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty,
              let book = state.books.first(where: { $0.bookUrl == bookUrl }),
              let saveBookToShelfUseCase else { return }

        let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAuthor = trimmedAuthor.isEmpty ? "本地导入" : trimmedAuthor
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            guard let self else { return }
            do {
                var updated = book
                updated.name = trimmedName
                updated.author = resolvedAuthor
                try await saveBookToShelfUseCase.execute(updated)
                guard !Task.isCancelled else { return }
                try await self.bookmarkRepository?.updateBookMetadata(
                    bookUrl: bookUrl,
                    bookName: trimmedName,
                    bookAuthor: resolvedAuthor)
                guard !Task.isCancelled else { return }
                let books = try await self.getBookshelfUseCase.execute()
                guard !Task.isCancelled else { return }
                self.updateState { $0.books = books }
                self.emitEffect(.showToast("已更新《\(trimmedName)》信息"))
                self.emitEffect(.hapticFeedback)
            } catch {
                guard !Task.isCancelled else { return }
                self.emitEffect(.showToast("更新书籍信息失败: \(error.localizedDescription)"))
            }
        }
    }
}
