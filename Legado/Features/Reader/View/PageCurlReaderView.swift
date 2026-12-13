import SwiftUI
import UIKit

/// 原生 UIKit 翻页视图（统一承载「仿真卷页 pageCurl」与「平滑横向滑动 scroll」，支持单双页、边缘跨章与九宫格点按）
public struct PageCurlReaderView: UIViewControllerRepresentable {
    let bookTitle: String
    let pages: [ReaderPage]
    let currentPageIndex: Int
    let chapterIndex: Int
    let totalChapters: Int
    let prevChapterTailPage: ReaderPage?
    let prevChapterTailLeftPage: ReaderPage?
    let prevChapterPageCount: Int
    let nextChapterHeadPage: ReaderPage?
    let nextChapterSecondPage: ReaderPage?
    let nextChapterPageCount: Int
    let contentRevision: Int
    let isLoading: Bool
    let config: ReaderConfig
    let isDualPage: Bool
    let maxSingleWidth: CGFloat?
    let transitionStyle: UIPageViewController.TransitionStyle
    let onPageChanged: (Int) -> Void
    let onRequestNextChapter: () -> Void
    let onRequestPrevChapter: () -> Void
    let onTapLocation: (CGFloat, CGFloat) -> Void
    let onLongPress: () -> Void

    public init(
        bookTitle: String,
        pages: [ReaderPage],
        currentPageIndex: Int,
        chapterIndex: Int,
        totalChapters: Int,
        prevChapterTailPage: ReaderPage? = nil,
        prevChapterTailLeftPage: ReaderPage? = nil,
        prevChapterPageCount: Int = 0,
        nextChapterHeadPage: ReaderPage? = nil,
        nextChapterSecondPage: ReaderPage? = nil,
        nextChapterPageCount: Int = 0,
        contentRevision: Int = 0,
        isLoading: Bool = false,
        config: ReaderConfig,
        isDualPage: Bool,
        maxSingleWidth: CGFloat? = nil,
        transitionStyle: UIPageViewController.TransitionStyle = .pageCurl,
        onPageChanged: @escaping (Int) -> Void,
        onRequestNextChapter: @escaping () -> Void,
        onRequestPrevChapter: @escaping () -> Void,
        onTapLocation: @escaping (CGFloat, CGFloat) -> Void,
        onLongPress: @escaping () -> Void = {}) {
        self.bookTitle = bookTitle
        self.pages = pages
        self.currentPageIndex = currentPageIndex
        self.chapterIndex = chapterIndex
        self.totalChapters = totalChapters
        self.prevChapterTailPage = prevChapterTailPage
        self.prevChapterTailLeftPage = prevChapterTailLeftPage
        self.prevChapterPageCount = prevChapterPageCount
        self.nextChapterHeadPage = nextChapterHeadPage
        self.nextChapterSecondPage = nextChapterSecondPage
        self.nextChapterPageCount = nextChapterPageCount
        self.contentRevision = contentRevision
        self.isLoading = isLoading
        self.config = config
        self.isDualPage = isDualPage
        self.maxSingleWidth = maxSingleWidth
        self.transitionStyle = transitionStyle
        self.onPageChanged = onPageChanged
        self.onRequestNextChapter = onRequestNextChapter
        self.onRequestPrevChapter = onRequestPrevChapter
        self.onTapLocation = onTapLocation
        self.onLongPress = onLongPress
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIViewController(context: Context) -> UIPageViewController {
        let spine: UIPageViewController.SpineLocation = isDualPage ? .mid : .min
        let options: [UIPageViewController.OptionsKey: Any] = transitionStyle == .pageCurl
            ? [.spineLocation: spine.rawValue]
            : [:]
        let controller = UIPageViewController(
            transitionStyle: transitionStyle,
            navigationOrientation: .horizontal,
            options: options)
        controller.isDoubleSided = transitionStyle == .pageCurl && isDualPage
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        controller.view.backgroundColor = UIColor(config.effectiveBackgroundColor)

        // 禁用默认点击手势，交由 3×3 九宫格点击与长按菜单统一处理
        for recognizer in controller.gestureRecognizers where recognizer is UITapGestureRecognizer {
            recognizer.isEnabled = false
        }

        let tapRecognizer = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:)))
        tapRecognizer.cancelsTouchesInView = false
        controller.view.addGestureRecognizer(tapRecognizer)

        let longPressRecognizer = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:)))
        longPressRecognizer.minimumPressDuration = 0.55
        controller.view.addGestureRecognizer(longPressRecognizer)
        tapRecognizer.require(toFail: longPressRecognizer)

        let edgePan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleBoundaryPan(_:)))
        edgePan.delegate = context.coordinator
        edgePan.cancelsTouchesInView = false
        controller.view.addGestureRecognizer(edgePan)

        context.coordinator.hostPageController = controller
        let initialControllers = context.coordinator.makeControllersFor(pageIndex: currentPageIndex)
        if !initialControllers.isEmpty {
            controller.setViewControllers(initialControllers, direction: .forward, animated: false)
        }
        context.coordinator.lastRenderedChapter = chapterIndex
        context.coordinator.lastRenderedPageIndex = context.coordinator.alignedIndex(currentPageIndex)
        context.coordinator.lastVisualKey = config.pageVisualKey
        context.coordinator.lastPageCount = pages.count
        context.coordinator.lastContentRevision = contentRevision
        context.coordinator.lastWasLoading = isLoading
        return controller
    }

    public func updateUIViewController(_ uiViewController: UIPageViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.hostPageController = uiViewController
        let targetBg = UIColor(config.effectiveBackgroundColor)
        if uiViewController.view.backgroundColor != targetBg {
            uiViewController.view.backgroundColor = targetBg
        }

        let targetAligned = coordinator.alignedIndex(currentPageIndex)
        let visualKey = config.pageVisualKey
        let chapterChanged = coordinator.lastRenderedChapter != chapterIndex
        let layoutChanged = coordinator.lastVisualKey != visualKey
            || coordinator.lastPageCount != pages.count
            || coordinator.lastContentRevision != contentRevision
        let pageChanged = coordinator.lastRenderedPageIndex != targetAligned
        let failedPendingSentinel = coordinator.lastWasLoading
            && !isLoading
            && !chapterChanged
            && coordinator.pendingAdoptedSentinel != nil
        coordinator.lastWasLoading = isLoading

        guard chapterChanged || layoutChanged || pageChanged || failedPendingSentinel else { return }

        if coordinator.adoptSentinelIfNeeded(
            on: uiViewController,
            chapterIndex: chapterIndex,
            targetAligned: targetAligned,
            visualKey: visualKey) {
            return
        }

        coordinator.pendingAdoptedSentinel = nil
        if chapterChanged || layoutChanged {
            coordinator.clearControllerCache()
        }

        let controllers = coordinator.makeControllersFor(pageIndex: targetAligned)
        guard !controllers.isEmpty else { return }

        let shouldAnimate = !chapterChanged && !layoutChanged && pageChanged && !coordinator.isTransitioning
        let direction: UIPageViewController.NavigationDirection =
            targetAligned >= coordinator.lastRenderedPageIndex ? .forward : .reverse

        coordinator.lastRenderedChapter = chapterIndex
        coordinator.lastRenderedPageIndex = targetAligned
        coordinator.lastVisualKey = visualKey
        coordinator.lastPageCount = pages.count
        coordinator.lastContentRevision = contentRevision

        coordinator.transitionGeneration += 1
        let expectedGen = coordinator.transitionGeneration
        coordinator.isTransitioning = shouldAnimate
        uiViewController.setViewControllers(controllers, direction: direction, animated: shouldAnimate) { _ in
            Task { @MainActor [weak coordinator] in
                guard let coordinator, coordinator.transitionGeneration == expectedGen else { return }
                coordinator.isTransitioning = false
            }
        }
    }
}
