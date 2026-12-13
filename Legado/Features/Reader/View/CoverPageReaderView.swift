import SwiftUI

/// 原生 120Hz 跟手平滑覆盖翻页视图（支持单/双页、预渲染邻章跨章过渡与弹性边界阻尼）
public struct CoverPageReaderView: View {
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
    let config: ReaderConfig
    let isDualPage: Bool
    let isHUDVisible: Bool
    let onNextPage: () -> Void
    let onPrevPage: () -> Void
    let onTapLocation: (CGFloat, CGFloat) -> Void
    let onLongPress: () -> Void
    let onDismissHUD: () -> Void
    let onBoundaryReached: (Bool) -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var activeDirection: Int = 0
    @State private var isAnimatingTurn = false
    @State private var pendingTurnDirection = 0
    @State private var turnGeneration = 0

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
        config: ReaderConfig,
        isDualPage: Bool,
        isHUDVisible: Bool,
        onNextPage: @escaping () -> Void,
        onPrevPage: @escaping () -> Void,
        onTapLocation: @escaping (CGFloat, CGFloat) -> Void,
        onLongPress: @escaping () -> Void,
        onDismissHUD: @escaping () -> Void,
        onBoundaryReached: @escaping (Bool) -> Void) {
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
        self.config = config
        self.isDualPage = isDualPage
        self.isHUDVisible = isHUDVisible
        self.onNextPage = onNextPage
        self.onPrevPage = onPrevPage
        self.onTapLocation = onTapLocation
        self.onLongPress = onLongPress
        self.onDismissHUD = onDismissHUD
        self.onBoundaryReached = onBoundaryReached
    }

    private var pageStep: Int {
        isDualPage ? 2 : 1
    }

    private var alignedCurrentIndex: Int {
        guard !pages.isEmpty else { return 0 }
        let clamped = min(max(currentPageIndex, 0), pages.count - 1)
        return pageStep == 2 ? (clamped - clamped % 2) : clamped
    }

    private var currentSpread: CoverSpreadSpec? {
        spreadSpec(atLeftIndex: alignedCurrentIndex, sourcePages: pages, totalPages: pages.count)
    }

    private var nextSpread: CoverSpreadSpec? {
        let nextIndex = alignedCurrentIndex + pageStep
        if nextIndex < pages.count {
            return spreadSpec(atLeftIndex: nextIndex, sourcePages: pages, totalPages: pages.count)
        }
        guard let nextHead = nextChapterHeadPage else { return nil }
        return CoverSpreadSpec(
            leftPage: nextHead,
            rightPage: isDualPage ? nextChapterSecondPage : nil,
            totalPages: max(nextChapterPageCount, 1),
            isDualPage: isDualPage)
    }

    private var prevSpread: CoverSpreadSpec? {
        let prevIndex = alignedCurrentIndex - pageStep
        if prevIndex >= 0 {
            return spreadSpec(atLeftIndex: prevIndex, sourcePages: pages, totalPages: pages.count)
        }
        if alignedCurrentIndex > 0 {
            return spreadSpec(atLeftIndex: 0, sourcePages: pages, totalPages: pages.count)
        }
        guard let prevTail = prevChapterTailPage else { return nil }
        if isDualPage {
            let isEven = prevChapterPageCount % 2 == 0
            let left = isEven ? (prevChapterTailLeftPage ?? prevTail) : prevTail
            let right = (isEven && prevChapterTailLeftPage != nil) ? prevTail : nil
            return CoverSpreadSpec(
                leftPage: left,
                rightPage: right,
                totalPages: max(prevChapterPageCount, 1),
                isDualPage: true)
        }
        return CoverSpreadSpec(
            leftPage: prevTail,
            rightPage: nil,
            totalPages: max(prevChapterPageCount, 1),
            isDualPage: false)
    }

    private var canTurnForward: Bool {
        alignedCurrentIndex + pageStep < pages.count || chapterIndex + 1 < totalChapters
    }

    private var canTurnBackward: Bool {
        alignedCurrentIndex > 0 || chapterIndex > 0
    }

    public var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            ZStack {
                config.effectiveBackgroundColor.ignoresSafeArea()
                layerContent(width: width)
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture()
                    .onEnded { value in
                        let xRatio = min(max(value.location.x / width, 0), 1)
                        let yRatio = min(max(value.location.y / max(geo.size.height, 1), 0), 1)
                        handleCoverTap(xRatio: xRatio, yRatio: yRatio, width: width)
                    })
            .onLongPressGesture(minimumDuration: 0.55) {
                if !isHUDVisible && !isAnimatingTurn && activeDirection == 0 && dragOffset == 0 {
                    onLongPress()
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .local)
                    .onChanged { value in
                        handleDragChanged(value, width: width)
                    }
                    .onEnded { value in
                        handleDragEnded(value, width: width)
                    })
        }
        .ignoresSafeArea()
        .onChange(of: chapterIndex) { _, _ in
            cancelAndResetTurnState()
        }
        .onChange(of: currentPageIndex) { _, _ in
            cancelAndResetTurnState()
        }
        .onChange(of: isHUDVisible) { _, newValue in
            if newValue {
                cancelAndResetTurnState()
            }
        }
        .onDisappear {
            cancelAndResetTurnState()
        }
    }
}

private extension CoverPageReaderView {
    @ViewBuilder
    func layerContent(width: CGFloat) -> some View {
        if activeDirection == 1, let current = currentSpread {
            if let next = nextSpread {
                renderSpread(next)
            }
            renderSpread(current)
                .overlay(alignment: .trailing) {
                    coverEdgeShadow(progress: min(max(-dragOffset / width, 0), 1))
                }
                .offset(x: dragOffset)
        } else if activeDirection == -1, let current = currentSpread {
            renderSpread(current)
            if let prev = prevSpread {
                renderSpread(prev)
                    .overlay(alignment: .trailing) {
                        coverEdgeShadow(progress: min(max(dragOffset / width, 0), 1))
                    }
                    .offset(x: dragOffset - width)
            }
        } else if let current = currentSpread {
            renderSpread(current)
                .offset(x: dragOffset)
        }
    }

    func coverEdgeShadow(progress: CGFloat) -> some View {
        let opacity = (config.isEffectiveDark ? 0.34 : 0.18) * (1.0 - progress * 0.45)
        return LinearGradient(
            colors: [Color.black.opacity(opacity), .clear],
            startPoint: .leading,
            endPoint: .trailing)
            .frame(width: 22)
            .offset(x: 22)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    func renderSpread(_ spec: CoverSpreadSpec) -> some View {
        if spec.isDualPage {
            ReaderDualPageSpreadView(
                leftPage: spec.leftPage,
                rightPage: spec.rightPage,
                bookTitle: bookTitle,
                totalPages: spec.totalPages,
                totalChapters: totalChapters,
                config: config)
                .equatable()
        } else {
            ReaderPageView(
                page: spec.leftPage,
                bookTitle: bookTitle,
                totalPages: spec.totalPages,
                totalChapters: totalChapters,
                config: config,
                maxContentWidth: nil)
                .equatable()
        }
    }

    func spreadSpec(atLeftIndex left: Int, sourcePages: [ReaderPage], totalPages: Int) -> CoverSpreadSpec? {
        guard sourcePages.indices.contains(left) else { return nil }
        let right = (isDualPage && left + 1 < sourcePages.count) ? sourcePages[left + 1] : nil
        return CoverSpreadSpec(
            leftPage: sourcePages[left],
            rightPage: right,
            totalPages: totalPages,
            isDualPage: isDualPage)
    }

    func handleDragChanged(_ value: DragGesture.Value, width: CGFloat) {
        guard !isAnimatingTurn, !isHUDVisible else { return }
        let horizontal = value.translation.width
        let vertical = value.translation.height
        guard abs(horizontal) > abs(vertical), abs(horizontal) > 6 else { return }

        if horizontal < 0 {
            activeDirection = canTurnForward ? 1 : 0
            if canTurnForward {
                dragOffset = max(horizontal, -width)
            } else {
                dragOffset = -pow(abs(horizontal), 0.72)
            }
        } else {
            activeDirection = canTurnBackward ? -1 : 0
            if canTurnBackward {
                dragOffset = min(horizontal, width)
            } else {
                dragOffset = pow(horizontal, 0.72)
            }
        }
    }

    func handleDragEnded(_ value: DragGesture.Value, width: CGFloat) {
        guard !isAnimatingTurn else { return }
        if isHUDVisible {
            if abs(value.translation.width) > 30 {
                onDismissHUD()
            }
            resetDragImmediate()
            return
        }

        let translationX = value.translation.width
        let predictedX = value.predictedEndTranslation.width
        let threshold = width * 0.18
        let velocityThreshold = width * 0.34

        if activeDirection == 1, canTurnForward,
           translationX < -threshold || predictedX < -velocityThreshold {
            turnGeneration += 1
            commitAnimatedTurn(direction: 1, width: width, expectedGen: turnGeneration)
        } else if activeDirection == -1, canTurnBackward,
                  translationX > threshold || predictedX > velocityThreshold {
            turnGeneration += 1
            commitAnimatedTurn(direction: -1, width: width, expectedGen: turnGeneration)
        } else {
            if translationX < -threshold && !canTurnForward {
                onBoundaryReached(true)
            } else if translationX > threshold && !canTurnBackward {
                onBoundaryReached(false)
            }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                dragOffset = 0
                activeDirection = 0
            }
        }
    }

    func handleCoverTap(xRatio: CGFloat, yRatio: CGFloat, width: CGFloat) {
        if isHUDVisible {
            cancelAndResetTurnState()
            onDismissHUD()
            return
        }
        let action = resolvedTapAction(xRatio: xRatio, yRatio: yRatio)
        if !config.tapToTurnPage && action != .toggleHUD {
            return
        }

        if isAnimatingTurn {
            handleTapWhileAnimating(action: action, xRatio: xRatio, yRatio: yRatio)
            return
        }

        if activeDirection != 0 {
            cancelAndResetTurnState()
        }

        switch action {
        case .nextPage:
            if canTurnForward {
                triggerTapTurn(direction: 1, width: width)
            } else {
                onBoundaryReached(true)
            }

        case .prevPage:
            if canTurnBackward {
                triggerTapTurn(direction: -1, width: width)
            } else {
                onBoundaryReached(false)
            }

        default:
            onTapLocation(xRatio, yRatio)
        }
    }

    func handleTapWhileAnimating(action: TapZoneAction, xRatio: CGFloat, yRatio: CGFloat) {
        let committedDir = finalizeInFlightTurn()
        let isAtLastPage = alignedCurrentIndex + pageStep >= pages.count
        let crossedChapter = (committedDir == 1 && isAtLastPage) || (committedDir == -1 && alignedCurrentIndex == 0)
        if action == .nextPage && !crossedChapter {
            onNextPage()
        } else if action == .prevPage && !crossedChapter {
            onPrevPage()
        } else if action != .nextPage && action != .prevPage {
            onTapLocation(xRatio, yRatio)
        }
    }

    func resolvedTapAction(xRatio: CGFloat, yRatio: CGFloat) -> TapZoneAction {
        let action = config.tapZoneConfig.action(atXRatio: xRatio, yRatio: yRatio)
        if !config.tapZoneConfig.hasMenuZone,
           xRatio >= 1.0 / 3.0, xRatio <= 2.0 / 3.0,
           yRatio >= 1.0 / 3.0, yRatio <= 2.0 / 3.0 {
            return .toggleHUD
        }
        return action
    }

    func triggerTapTurn(direction: Int, width: CGFloat) {
        turnGeneration += 1
        let expectedGen = turnGeneration
        pendingTurnDirection = direction
        activeDirection = direction
        dragOffset = 0
        isAnimatingTurn = true
        DispatchQueue.main.async {
            guard expectedGen == turnGeneration else { return }
            commitAnimatedTurn(direction: direction, width: width, expectedGen: expectedGen)
        }
    }

    func commitAnimatedTurn(direction: Int, width: CGFloat, expectedGen: Int) {
        isAnimatingTurn = true
        pendingTurnDirection = direction
        let targetOffset = direction == 1 ? -width : width
        withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.21)) {
            dragOffset = targetOffset
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.21) {
            guard expectedGen == turnGeneration else { return }
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                dragOffset = 0
                activeDirection = 0
                isAnimatingTurn = false
                pendingTurnDirection = 0
                if direction == 1 {
                    onNextPage()
                } else {
                    onPrevPage()
                }
            }
        }
    }

    @discardableResult
    func finalizeInFlightTurn() -> Int {
        let dir = pendingTurnDirection != 0 ? pendingTurnDirection : activeDirection
        cancelAndResetTurnState()
        if dir == 1 {
            onNextPage()
        } else if dir == -1 {
            onPrevPage()
        }
        return dir
    }

    func cancelAndResetTurnState() {
        turnGeneration += 1
        pendingTurnDirection = 0
        resetDragImmediate()
    }

    func resetDragImmediate() {
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            dragOffset = 0
            activeDirection = 0
            isAnimatingTurn = false
        }
    }
}

private struct CoverSpreadSpec {
    let leftPage: ReaderPage
    let rightPage: ReaderPage?
    let totalPages: Int
    let isDualPage: Bool
}
