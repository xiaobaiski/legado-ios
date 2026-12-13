import SwiftUI
import UIKit

extension PageCurlReaderView {
    @MainActor
    public final class Coordinator: NSObject,
        UIPageViewControllerDataSource,
        UIPageViewControllerDelegate,
        UIGestureRecognizerDelegate {
        var parent: PageCurlReaderView
        weak var hostPageController: UIPageViewController?
        var lastRenderedChapter = -1
        var lastRenderedPageIndex = -1
        var lastPageCount = -1
        var lastContentRevision = -1
        var lastVisualKey: ReaderPageVisualKey?
        var lastWasLoading = false
        private var controllerCache: [Int: IndexedPageHostingController] = [:]
        var pendingAdoptedSentinel: AdoptedSentinelTarget?
        var isTransitioning = false
        var transitionGeneration = 0
        private var lastChapterRequestAt: Date = .distantPast

        init(parent: PageCurlReaderView) {
            self.parent = parent
        }

        func clearControllerCache() {
            controllerCache.removeAll()
        }

        func adoptSentinelIfNeeded(
            on controller: UIPageViewController,
            chapterIndex: Int,
            targetAligned: Int,
            visualKey: ReaderPageVisualKey) -> Bool {
            guard lastRenderedChapter != chapterIndex,
                  lastVisualKey == visualKey,
                  let adopted = pendingAdoptedSentinel,
                  adopted.chapter == chapterIndex,
                  adopted.pageIndex == targetAligned,
                  let activeVC = controller.viewControllers?.first as? IndexedPageHostingController,
                  activeVC.chapterSentinel != .none else {
                return false
            }
            pendingAdoptedSentinel = nil
            activeVC.chapterSentinel = .none
            activeVC.pageIndex = targetAligned
            controllerCache = [targetAligned: activeVC]
            lastRenderedChapter = chapterIndex
            lastRenderedPageIndex = targetAligned
            lastVisualKey = visualKey
            lastPageCount = parent.pages.count
            lastContentRevision = parent.contentRevision
            controller.setViewControllers([activeVC], direction: .forward, animated: false)
            return true
        }

        private func requestChapterTurnIfAllowed(_ action: @escaping @MainActor () -> Void) {
            let now = Date()
            guard now.timeIntervalSince(lastChapterRequestAt) > 0.55 else { return }
            lastChapterRequestAt = now
            Task { @MainActor in
                action()
            }
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let view = recognizer.view,
                  view.bounds.width > 0,
                  view.bounds.height > 0 else { return }
            let location = recognizer.location(in: view)
            let xRatio = min(max(location.x / view.bounds.width, 0), 1)
            let yRatio = min(max(location.y / view.bounds.height, 0), 1)
            parent.onTapLocation(xRatio, yRatio)
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began else { return }
            parent.onLongPress()
        }

        @objc func handleBoundaryPan(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .ended,
                  !parent.pages.isEmpty,
                  !isTransitioning,
                  pendingAdoptedSentinel == nil else { return }
            if let active = hostPageController?.viewControllers?.first as? IndexedPageHostingController,
               active.chapterSentinel != .none {
                return
            }
            let deltaX = recognizer.translation(in: recognizer.view).x
            let deltaY = recognizer.translation(in: recognizer.view).y
            guard abs(deltaX) > abs(deltaY), abs(deltaX) > 52 else { return }

            let aligned = alignedIndex(parent.currentPageIndex)
            let step = effectivePageStep
            let supportsSentinel = effectivePageStep == 1 || usesSpreadController
            let hasPrevSentinel = supportsSentinel && parent.prevChapterTailPage != nil
            let hasNextSentinel = supportsSentinel && parent.nextChapterHeadPage != nil
            if deltaX > 52, aligned <= 0, parent.chapterIndex > 0, !hasPrevSentinel {
                requestChapterTurnIfAllowed { [weak self] in
                    self?.parent.onRequestPrevChapter()
                }
            } else if deltaX < -52,
                      aligned + step >= parent.pages.count,
                      parent.chapterIndex + 1 < parent.totalChapters,
                      !hasNextSentinel {
                requestChapterTurnIfAllowed { [weak self] in
                    self?.parent.onRequestNextChapter()
                }
            }
        }

        public func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool {
            true
        }

        private var effectivePageStep: Int {
            parent.isDualPage ? 2 : 1
        }

        private var usesSpreadController: Bool {
            parent.isDualPage && parent.transitionStyle == .scroll
        }

        func alignedIndex(_ index: Int) -> Int {
            guard !parent.pages.isEmpty else { return 0 }
            let clamped = min(max(index, 0), parent.pages.count - 1)
            return effectivePageStep == 2 ? (clamped - clamped % 2) : clamped
        }

        func makeControllersFor(pageIndex: Int) -> [UIViewController] {
            guard !parent.pages.isEmpty else { return [] }
            let leftIndex = alignedIndex(pageIndex)
            if usesSpreadController {
                return [makeSpreadController(forLeftIndex: leftIndex)]
            }
            if effectivePageStep == 2 {
                let leftVC = makePageController(for: leftIndex)
                let rightVC = leftIndex + 1 < parent.pages.count
                    ? makePageController(for: leftIndex + 1)
                    : makeBlankPageController(pageIndex: leftIndex + 1)
                return [leftVC, rightVC]
            }
            return [makePageController(for: leftIndex)]
        }
    }
}

extension PageCurlReaderView.Coordinator {
    private func makePageController(for index: Int) -> IndexedPageHostingController {
        if let cached = controllerCache[index] {
            return cached
        }
        let page = parent.pages[index]
        let spineEdge: ReaderPageView.SpineEdge = effectivePageStep == 2
            ? (index % 2 == 0 ? .trailing : .leading)
            : .none
        let view = ReaderPageView(
            page: page,
            bookTitle: parent.bookTitle,
            totalPages: parent.pages.count,
            totalChapters: parent.totalChapters,
            config: parent.config,
            maxContentWidth: effectivePageStep == 2 ? nil : parent.maxSingleWidth,
            spineEdge: spineEdge)
        let controller = IndexedPageHostingController(pageIndex: index, sentinel: .none, rootView: .single(view))
        controller.view.backgroundColor = UIColor(parent.config.effectiveBackgroundColor)
        cacheController(controller, for: index)
        return controller
    }

    private func makeSpreadController(forLeftIndex leftIndex: Int) -> IndexedPageHostingController {
        if let cached = controllerCache[leftIndex] {
            return cached
        }
        let rightPage = leftIndex + 1 < parent.pages.count ? parent.pages[leftIndex + 1] : nil
        let view = ReaderDualPageSpreadView(
            leftPage: parent.pages[leftIndex],
            rightPage: rightPage,
            bookTitle: parent.bookTitle,
            totalPages: parent.pages.count,
            totalChapters: parent.totalChapters,
            config: parent.config)
        let controller = IndexedPageHostingController(pageIndex: leftIndex, sentinel: .none, rootView: .dual(view))
        controller.view.backgroundColor = UIColor(parent.config.effectiveBackgroundColor)
        cacheController(controller, for: leftIndex)
        return controller
    }

    private func makeSentinelController(
        page: ReaderPage,
        totalPages: Int,
        sentinel: ChapterSentinel) -> IndexedPageHostingController {
        let view = ReaderPageView(
            page: page,
            bookTitle: parent.bookTitle,
            totalPages: totalPages,
            totalChapters: parent.totalChapters,
            config: parent.config,
            maxContentWidth: parent.maxSingleWidth,
            spineEdge: .none)
        let controller = IndexedPageHostingController(
            pageIndex: page.pageIndex,
            sentinel: sentinel,
            rootView: .single(view))
        controller.view.backgroundColor = UIColor(parent.config.effectiveBackgroundColor)
        return controller
    }

    private func makeDualSentinelController(
        leftPage: ReaderPage,
        rightPage: ReaderPage?,
        totalPages: Int,
        sentinel: ChapterSentinel) -> IndexedPageHostingController {
        let view = ReaderDualPageSpreadView(
            leftPage: leftPage,
            rightPage: rightPage,
            bookTitle: parent.bookTitle,
            totalPages: totalPages,
            totalChapters: parent.totalChapters,
            config: parent.config)
        let controller = IndexedPageHostingController(
            pageIndex: leftPage.pageIndex,
            sentinel: sentinel,
            rootView: .dual(view))
        controller.view.backgroundColor = UIColor(parent.config.effectiveBackgroundColor)
        return controller
    }

    private func cacheController(_ controller: IndexedPageHostingController, for index: Int) {
        controllerCache[index] = controller
        while controllerCache.count > 7 {
            let anchor = parent.currentPageIndex
            if let farthest = controllerCache.keys.max(by: { abs($0 - anchor) < abs($1 - anchor) }) {
                controllerCache.removeValue(forKey: farthest)
            } else {
                break
            }
        }
    }

    private func makeBlankPageController(pageIndex: Int) -> IndexedPageHostingController {
        let dummy = ReaderPage(
            pageIndex: pageIndex,
            chapterIndex: parent.chapterIndex,
            chapterTitle: "",
            textRange: NSRange(location: 0, length: 0),
            contentText: "")
        var blankConfig = parent.config
        blankConfig.showHeader = false
        blankConfig.showFooter = false
        let view = ReaderPageView(
            page: dummy,
            bookTitle: parent.bookTitle,
            totalPages: parent.pages.count,
            totalChapters: parent.totalChapters,
            config: blankConfig,
            spineEdge: .leading)
        let controller = IndexedPageHostingController(
            pageIndex: pageIndex,
            sentinel: .none,
            rootView: .single(view))
        controller.view.backgroundColor = UIColor(parent.config.effectiveBackgroundColor)
        return controller
    }

    // MARK: - UIPageViewControllerDataSource

    public func pageViewController(
        _: UIPageViewController,
        viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let current = viewController as? IndexedPageHostingController,
              current.chapterSentinel == .none else { return nil }
        if usesSpreadController {
            let prevLeft = alignedIndex(current.pageIndex) - 2
            if prevLeft >= 0 {
                return makeSpreadController(forLeftIndex: prevLeft)
            }
            if current.pageIndex == 0, parent.chapterIndex > 0, let prevTail = parent.prevChapterTailPage {
                let isEven = parent.prevChapterPageCount % 2 == 0
                let left = isEven ? (parent.prevChapterTailLeftPage ?? prevTail) : prevTail
                let right = (isEven && parent.prevChapterTailLeftPage != nil) ? prevTail : nil
                return makeDualSentinelController(
                    leftPage: left,
                    rightPage: right,
                    totalPages: max(parent.prevChapterPageCount, 1),
                    sentinel: .prevChapter)
            }
            return nil
        }
        let prevIndex = current.pageIndex - 1
        if prevIndex >= 0 && prevIndex < parent.pages.count {
            return makePageController(for: prevIndex)
        }
        if effectivePageStep == 1,
           current.pageIndex == 0,
           parent.chapterIndex > 0,
           let prevTail = parent.prevChapterTailPage {
            return makeSentinelController(
                page: prevTail,
                totalPages: max(parent.prevChapterPageCount, 1),
                sentinel: .prevChapter)
        }
        return nil
    }

    public func pageViewController(
        _: UIPageViewController,
        viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let current = viewController as? IndexedPageHostingController,
              current.chapterSentinel == .none else { return nil }
        if usesSpreadController {
            let nextLeft = alignedIndex(current.pageIndex) + 2
            if nextLeft < parent.pages.count {
                return makeSpreadController(forLeftIndex: nextLeft)
            }
            if parent.chapterIndex + 1 < parent.totalChapters, let nextHead = parent.nextChapterHeadPage {
                return makeDualSentinelController(
                    leftPage: nextHead,
                    rightPage: parent.nextChapterSecondPage,
                    totalPages: max(parent.nextChapterPageCount, 1),
                    sentinel: .nextChapter)
            }
            return nil
        }
        let nextIndex = current.pageIndex + 1
        if nextIndex >= 0 && nextIndex < parent.pages.count {
            return makePageController(for: nextIndex)
        }
        if effectivePageStep == 2 && nextIndex == parent.pages.count && nextIndex % 2 == 1 {
            return makeBlankPageController(pageIndex: nextIndex)
        }
        if effectivePageStep == 1,
           current.pageIndex == parent.pages.count - 1,
           parent.chapterIndex + 1 < parent.totalChapters,
           let nextHead = parent.nextChapterHeadPage {
            return makeSentinelController(
                page: nextHead,
                totalPages: max(parent.nextChapterPageCount, 1),
                sentinel: .nextChapter)
        }
        return nil
    }

    // MARK: - UIPageViewControllerDelegate

    public func pageViewController(
        _: UIPageViewController,
        willTransitionTo _: [UIViewController]) {
        transitionGeneration += 1
        isTransitioning = true
    }

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating _: Bool,
        previousViewControllers _: [UIViewController],
        transitionCompleted completed: Bool) {
        isTransitioning = false
        guard completed,
              let first = pageViewController.viewControllers?.first as? IndexedPageHostingController else {
            return
        }
        switch first.chapterSentinel {
        case .nextChapter:
            pendingAdoptedSentinel = AdoptedSentinelTarget(
                chapter: parent.chapterIndex + 1,
                pageIndex: 0)
            controllerCache.removeAll()
            parent.onRequestNextChapter()

        case .prevChapter:
            let rawLast = max(parent.prevChapterPageCount - 1, 0)
            let prevLastPage = effectivePageStep == 2 ? (rawLast - rawLast % 2) : rawLast
            pendingAdoptedSentinel = AdoptedSentinelTarget(
                chapter: parent.chapterIndex - 1,
                pageIndex: prevLastPage)
            controllerCache.removeAll()
            parent.onRequestPrevChapter()

        case .none:
            let newIndex = alignedIndex(first.pageIndex)
            lastRenderedPageIndex = newIndex
            parent.onPageChanged(newIndex)
        }
    }
}

enum ChapterSentinel {
    case none
    case prevChapter
    case nextChapter
}

struct AdoptedSentinelTarget {
    let chapter: Int
    let pageIndex: Int
}

private enum PageHostingRootView: View {
    case single(ReaderPageView)
    case dual(ReaderDualPageSpreadView)

    var body: some View {
        switch self {
        case let .single(view):
            view.equatable()

        case let .dual(view):
            view.equatable()
        }
    }
}

private final class IndexedPageHostingController: UIHostingController<PageHostingRootView> {
    var pageIndex: Int
    var chapterSentinel: ChapterSentinel

    init(pageIndex: Int, sentinel: ChapterSentinel = .none, rootView: PageHostingRootView) {
        self.pageIndex = pageIndex
        self.chapterSentinel = sentinel
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
