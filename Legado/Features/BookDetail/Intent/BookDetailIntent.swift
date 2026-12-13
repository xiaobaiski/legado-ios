import Foundation

/// 书籍详情用户交互意图
public enum BookDetailIntent: ViewIntent, Equatable, Sendable {
    /// 加载书籍详情与目录（优先使用本地缓存）
    case loadDetail
    /// 手动刷新书籍详情与目录（允许触发本地 TXT 重分章）
    case refreshDetail
    /// 加入或移出书架
    case toggleBookshelf
    /// 打开目录抽屉
    case openToc
    /// 关闭目录抽屉
    case closeToc
    /// 切换目录正倒序
    case toggleTocReverse
    /// 过滤目录关键词
    case updateTocSearch(String)
    /// 点击某个目录章节直接阅读
    case selectChapter(Chapter)
    /// 点击某个书签跳转阅读
    case selectBookmark(Bookmark)
    /// 删除指定书签
    case deleteBookmark(id: String)
}

/// 书籍详情一次性副作用
public enum BookDetailEffect: ViewEffect, Equatable, Sendable {
    case showToast(String)
    case navigateToReader(chapterIndex: Int)
    case navigateToBookmark(chapterIndex: Int, offset: Int)
    case hapticFeedback
    case didAddToShelf
    case didRemoveFromShelf(shouldDismiss: Bool)
}
