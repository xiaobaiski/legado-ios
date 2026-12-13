import SwiftUI

/// 章节目录与书签抽屉组件（采用原生 UITableView 固定行高 O(1) 精准定位，打开瞬间居中聚焦当前阅读章节）
public struct BookTocSheet: View {
    public enum Tab: String, CaseIterable, Identifiable {
        case toc = "目录"
        case bookmark = "书签"

        public var id: String {
            rawValue
        }
    }

    let chapters: [Chapter]
    let durChapterIndex: Int
    let isReverse: Bool
    let searchText: String
    let bookmarks: [Bookmark]
    let precomputedChapters: [Chapter]?
    let tocRevision: Int?
    let onToggleReverse: () -> Void
    let onSearchChange: (String) -> Void
    let onSelectChapter: (Chapter) -> Void
    let onSelectBookmark: (Bookmark) -> Void
    let onDeleteBookmark: (Bookmark) -> Void

    @State private var selectedTab: Tab = .toc
    @State private var scrollCommand: TocScrollCommand?
    @State private var fallbackChapters: [Chapter]
    @State private var fallbackRevision: Int = 0
    @State private var appliedFilterKey: String
    @Environment(\.dismiss) private var dismiss

    public init(
        chapters: [Chapter],
        durChapterIndex: Int,
        isReverse: Bool,
        searchText: String,
        bookmarks: [Bookmark] = [],
        precomputedChapters: [Chapter]? = nil,
        tocRevision: Int? = nil,
        onToggleReverse: @escaping () -> Void,
        onSearchChange: @escaping (String) -> Void,
        onSelectChapter: @escaping (Chapter) -> Void,
        onSelectBookmark: @escaping (Bookmark) -> Void = { _ in },
        onDeleteBookmark: @escaping (Bookmark) -> Void = { _ in }) {
        self.chapters = chapters
        self.durChapterIndex = durChapterIndex
        self.isReverse = isReverse
        self.searchText = searchText
        self.bookmarks = bookmarks
        self.precomputedChapters = precomputedChapters
        self.tocRevision = tocRevision
        self.onToggleReverse = onToggleReverse
        self.onSearchChange = onSearchChange
        self.onSelectChapter = onSelectChapter
        self.onSelectBookmark = onSelectBookmark
        self.onDeleteBookmark = onDeleteBookmark
        let initialKey = Self.makeFilterKey(chapters: chapters, isReverse: isReverse, searchText: searchText)
        _appliedFilterKey = State(initialValue: initialKey)
        if precomputedChapters == nil {
            _fallbackChapters = State(initialValue: BookDetailState.filterChapters(
                chapters,
                isReverse: isReverse,
                searchText: searchText))
        } else {
            _fallbackChapters = State(initialValue: [])
        }
    }

    private var activeDisplayedChapters: [Chapter] {
        precomputedChapters ?? fallbackChapters
    }

    private var activeTocRevision: Int {
        tocRevision ?? fallbackRevision
    }

    private var fallbackFilterKey: String {
        Self.makeFilterKey(chapters: chapters, isReverse: isReverse, searchText: searchText)
    }

    private static func makeFilterKey(chapters: [Chapter], isReverse: Bool, searchText: String) -> String {
        "\(chapters.count)|\(chapters.first?.url ?? "")|\(chapters.last?.url ?? "")|\(isReverse)|\(searchText)"
    }

    private var displayedBookmarks: [Bookmark] {
        guard !searchText.isEmpty else { return bookmarks }
        return bookmarks.filter {
            $0.chapterName.localizedCaseInsensitiveContains(searchText) ||
                $0.bookText.localizedCaseInsensitiveContains(searchText) ||
                $0.content.localizedCaseInsensitiveContains(searchText)
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                tabSegmentedControl
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                ZStack {
                    tocSection
                        .opacity(selectedTab == .toc ? 1 : 0)
                        .allowsHitTesting(selectedTab == .toc)
                        .accessibilityHidden(selectedTab != .toc)

                    if selectedTab == .bookmark {
                        bookmarkSection
                    }
                }
            }
            .navigationTitle(selectedTab == .toc ? "目录" : "书签")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: Binding(
                    get: { searchText },
                    set: { onSearchChange($0) }),
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: selectedTab == .toc ? "搜索章节名..." : "搜索书签与笔记...")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .font(.body.weight(.semibold))
                }
            }
        }
        .presentationDetents([.fraction(0.55), .medium, .large])
        .presentationBackground(.ultraThinMaterial)
        .task(id: fallbackFilterKey) {
            let currentKey = fallbackFilterKey
            guard precomputedChapters == nil, currentKey != appliedFilterKey else { return }
            let source = chapters
            let reversed = isReverse
            let query = searchText
            if !query.isEmpty {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
            }
            let filtered = await Task.detached(priority: .userInitiated) {
                BookDetailState.filterChapters(source, isReverse: reversed, searchText: query)
            }.value
            guard !Task.isCancelled else { return }
            appliedFilterKey = currentKey
            fallbackChapters = filtered
            fallbackRevision &+= 1
        }
    }

    private var tabSegmentedControl: some View {
        Picker("视图", selection: $selectedTab) {
            ForEach(Tab.allCases) { tab in
                Text(tab.rawValue).tag(tab)
            }
        }
        .pickerStyle(.segmented)
    }

    private var tocSection: some View {
        let items = activeDisplayedChapters
        return VStack(spacing: 0) {
            tocToolbar
            Divider()

            if items.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                TocChapterTableView(
                    chapters: items,
                    tocRevision: activeTocRevision,
                    currentChapterIndex: durChapterIndex,
                    scrollCommand: scrollCommand,
                    onSelectChapter: onSelectChapter)
            }
        }
    }
}

// MARK: - 目录工具栏与书签列表

private extension BookTocSheet {
    var tocToolbar: some View {
        HStack(spacing: 8) {
            Text("共 \(chapters.count) 章")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Spacer()

            toolbarPill(title: "定位", icon: "scope") {
                scrollCommand = TocScrollCommand(target: .currentChapter, animated: true)
            }

            toolbarPill(title: "顶", icon: "arrow.up.to.line") {
                scrollCommand = TocScrollCommand(target: .top, animated: true)
            }

            toolbarPill(title: "底", icon: "arrow.down.to.line") {
                scrollCommand = TocScrollCommand(target: .bottom, animated: true)
            }

            toolbarPill(title: isReverse ? "倒序" : "正序", icon: "arrow.up.arrow.down") {
                onToggleReverse()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    func toolbarPill(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.caption2)
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial)
            .clipShape(Capsule(style: .continuous))
            .overlay(Capsule(style: .continuous).stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
        }
        .tint(.primary)
    }

    @ViewBuilder var bookmarkSection: some View {
        if bookmarks.isEmpty {
            ContentUnavailableView(
                "暂无书签",
                systemImage: "bookmark",
                description: Text("阅读时轻触右上角书签按钮或长按正文添加批注书签"))
        } else if displayedBookmarks.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else {
            List {
                ForEach(displayedBookmarks) { bookmark in
                    bookmarkRow(bookmark)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                onDeleteBookmark(bookmark)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    func bookmarkRow(_ bookmark: Bookmark) -> some View {
        Button {
            onSelectBookmark(bookmark)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(bookmark.chapterName)
                        .font(.subheadline.bold())
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)

                    Spacer()

                    Text(bookmark.formattedDate)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Text(bookmark.bookText)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !bookmark.content.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "note.text")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(bookmark.content)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}
