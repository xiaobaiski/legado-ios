import SwiftUI

// MARK: - ReaderView 内容排版与手势图层扩展

extension ReaderView {
    @ViewBuilder
    func contentLayer(width: CGFloat, safeArea: EdgeInsets = EdgeInsets()) -> some View {
        if viewModel.state.isLoading && viewModel.state.pages.isEmpty {
            ProgressView("正在排版正文...")
                .tint(viewModel.state.config.effectiveTextColor)
        } else if viewModel.state.pages.isEmpty {
            ContentUnavailableView(
                "章节内容加载失败",
                systemImage: "book.pages",
                description: Text("轻触屏幕中央呼出控制栏"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    viewModel.send(.toggleHUD)
                }
        } else if viewModel.state.isAutoPaging && viewModel.state.config.autoPageMode == .smoothScroll {
            smoothScrollContent(autoScroll: true, safeArea: safeArea)
        } else {
            switch viewModel.state.config.pageTurnMode {
            case .curl:
                pagerContent(width: width, transitionStyle: .pageCurl)

            case .cover:
                coverContent

            case .slide:
                pagerContent(width: width, transitionStyle: .scroll)

            case .scroll:
                smoothScrollContent(autoScroll: viewModel.state.isAutoPaging, safeArea: safeArea)

            case .none:
                instantPagedContent(width: width)
            }
        }
    }

    func smoothScrollContent(autoScroll: Bool, safeArea: EdgeInsets) -> some View {
        let config = viewModel.state.config
        let isPaused = viewModel.state.isHUDVisible
            || viewModel.state.isMoreSettingsVisible
            || viewModel.state.isTocSheetVisible
            || isFontChooserPresented
            || isTextActionPresented
            || isSearchContentPresented
            || scenePhase != .active
        let chapterTitle = viewModel.state.currentChapter?.title ?? ""

        return ZStack(alignment: .bottom) {
            AutoScrollReaderView(
                chapterIndex: viewModel.state.currentChapterIndex,
                chapterTitle: chapterTitle,
                contentText: viewModel.state.currentChapterText,
                titlePrefixLength: viewModel.state.pages.first?.titlePrefixLength ?? 0,
                contentRevision: viewModel.state.contentRevision,
                restoreToken: viewModel.state.scrollRestoreToken,
                initialOffset: viewModel.currentScrollTargetOffset,
                safeAreaTop: safeArea.top,
                safeAreaBottom: safeArea.bottom,
                config: config,
                isAutoScrolling: autoScroll,
                isPaused: isPaused,
                onTapCenter: {
                    viewModel.send(.toggleHUD)
                },
                onLongPress: {
                    if !viewModel.state.isHUDVisible {
                        isTextActionPresented = true
                    }
                },
                onScrollOffsetChanged: { chapterIndex, offset in
                    if viewModel.state.currentChapterIndex == chapterIndex {
                        viewModel.send(.syncScrollOffset(offset))
                    }
                },
                onScrollRestoreApplied: { chapterIndex, offset in
                    viewModel.send(.acknowledgeScrollRestore(chapterIndex: chapterIndex, offset: offset))
                },
                onPullPrevChapter: {
                    navigateAdjacentChapter(delta: -1)
                },
                onReachedBottom: {
                    if viewModel.state.currentChapterIndex + 1 < viewModel.state.chapters.count {
                        viewModel.send(.loadChapter(viewModel.state.currentChapterIndex + 1))
                    } else if viewModel.state.isAutoPaging {
                        viewModel.send(.toggleAutoPage)
                    } else {
                        toastMessage = "已经是最后一章了"
                    }
                })
                .ignoresSafeArea()
        }
    }

    var coverContent: some View {
        let state = viewModel.state
        let isDual = state.config.isDualPageActive(for: state.screenBounds)
        return CoverPageReaderView(
            bookTitle: state.book.name,
            pages: state.pages,
            currentPageIndex: state.currentPageIndex,
            chapterIndex: state.currentChapterIndex,
            totalChapters: state.chapters.count,
            prevChapterTailPage: state.prevChapterTailPage,
            prevChapterTailLeftPage: state.prevChapterTailLeftPage,
            prevChapterPageCount: state.prevChapterPageCount,
            nextChapterHeadPage: state.nextChapterHeadPage,
            nextChapterSecondPage: state.nextChapterSecondPage,
            nextChapterPageCount: state.nextChapterPageCount,
            config: state.config,
            isDualPage: isDual,
            isHUDVisible: state.isHUDVisible,
            onNextPage: { viewModel.send(.nextPage) },
            onPrevPage: { viewModel.send(.prevPage) },
            onTapLocation: { xRatio, yRatio in
                handleTapAt(xRatio: xRatio, yRatio: yRatio)
            },
            onLongPress: {
                if !viewModel.state.isHUDVisible {
                    isTextActionPresented = true
                }
            },
            onDismissHUD: { viewModel.send(.hideHUD) },
            onBoundaryReached: { isEnd in
                toastMessage = isEnd ? "已经是最后一页了" : "已经是第一页了"
            })
            .ignoresSafeArea()
    }

    func pagerContent(
        width _: CGFloat,
        transitionStyle: UIPageViewController.TransitionStyle) -> some View {
        let state = viewModel.state
        let config = state.config
        let isDual = config.isDualPageActive(for: state.screenBounds)
        let styleKey = transitionStyle == .pageCurl ? "curl" : "slide"

        return PageCurlReaderView(
            bookTitle: state.book.name,
            pages: state.pages,
            currentPageIndex: state.currentPageIndex,
            chapterIndex: state.currentChapterIndex,
            totalChapters: state.chapters.count,
            prevChapterTailPage: state.prevChapterTailPage,
            prevChapterTailLeftPage: state.prevChapterTailLeftPage,
            prevChapterPageCount: state.prevChapterPageCount,
            nextChapterHeadPage: state.nextChapterHeadPage,
            nextChapterSecondPage: state.nextChapterSecondPage,
            nextChapterPageCount: state.nextChapterPageCount,
            contentRevision: state.contentRevision,
            isLoading: state.isLoading,
            config: config,
            isDualPage: isDual,
            maxSingleWidth: nil,
            transitionStyle: transitionStyle,
            onPageChanged: { newIndex in
                viewModel.send(.jumpToPage(newIndex))
            },
            onRequestNextChapter: {
                viewModel.send(.nextPage)
            },
            onRequestPrevChapter: {
                viewModel.send(.prevPage)
            },
            onTapLocation: { xRatio, yRatio in
                handleTapAt(xRatio: xRatio, yRatio: yRatio)
            },
            onLongPress: {
                if !viewModel.state.isHUDVisible {
                    isTextActionPresented = true
                }
            })
            .id("pager_\(styleKey)_\(isDual ? 2 : 1)")
            .ignoresSafeArea()
    }

    func instantPagedContent(width: CGFloat) -> some View {
        let isDual = viewModel.state.config.isDualPageActive(for: viewModel.state.screenBounds)
        let alignedLeftIndex = isDual
            ? (viewModel.state.currentPageIndex - viewModel.state.currentPageIndex % 2)
            : viewModel.state.currentPageIndex

        return ZStack {
            if isDual, alignedLeftIndex >= 0, alignedLeftIndex < viewModel.state.pages.count {
                let leftPage = viewModel.state.pages[alignedLeftIndex]
                let rightPage = alignedLeftIndex + 1 < viewModel.state.pages.count
                    ? viewModel.state.pages[alignedLeftIndex + 1]
                    : nil
                ReaderDualPageSpreadView(
                    leftPage: leftPage,
                    rightPage: rightPage,
                    bookTitle: viewModel.state.book.name,
                    totalPages: viewModel.state.pages.count,
                    totalChapters: viewModel.state.chapters.count,
                    config: viewModel.state.config)
                    .equatable()
            } else if let page = viewModel.state.currentPage {
                ReaderPageView(
                    page: page,
                    bookTitle: viewModel.state.book.name,
                    totalPages: viewModel.state.pages.count,
                    totalChapters: viewModel.state.chapters.count,
                    config: viewModel.state.config,
                    maxContentWidth: nil)
                    .equatable()
            }
            tapGestureOverlay(width: width)
        }
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    let horizontalDelta = value.translation.width
                    let verticalDelta = value.translation.height
                    guard abs(horizontalDelta) > abs(verticalDelta), abs(horizontalDelta) > 36 else { return }
                    if viewModel.state.isHUDVisible {
                        viewModel.send(.hideHUD)
                        return
                    }
                    if horizontalDelta < 0 {
                        viewModel.send(.nextPage)
                    } else {
                        viewModel.send(.prevPage)
                    }
                })
    }

    func tapGestureOverlay(width: CGFloat) -> some View {
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            let safeWidth = max(geo.size.width, width, 1)
                            let safeHeight = max(geo.size.height, 1)
                            let xRatio = min(max(value.location.x / safeWidth, 0), 1)
                            let yRatio = min(max(value.location.y / safeHeight, 0), 1)
                            handleTapAt(xRatio: xRatio, yRatio: yRatio)
                        })
                .onLongPressGesture(minimumDuration: 0.55) {
                    if !viewModel.state.isHUDVisible {
                        isTextActionPresented = true
                    }
                }
        }
    }

    func handleTapAt(xRatio: CGFloat, yRatio: CGFloat) {
        if viewModel.state.isHUDVisible {
            viewModel.send(.hideHUD)
            return
        }

        let config = viewModel.state.config
        let action = resolveTapAction(xRatio: xRatio, yRatio: yRatio, config: config)
        if !config.tapToTurnPage && action != .toggleHUD {
            return
        }

        switch action {
        case .nextPage:
            viewModel.send(.nextPage)

        case .prevPage:
            viewModel.send(.prevPage)

        case .toggleHUD:
            viewModel.send(.toggleHUD)

        case .nextChapter:
            navigateAdjacentChapter(delta: 1)

        case .prevChapter:
            navigateAdjacentChapter(delta: -1)

        case .toggleNightMode:
            var updated = config
            updated.toggleNightMode()
            viewModel.send(.updateConfig(updated))

        case .none:
            break
        }
    }

    private func resolveTapAction(xRatio: CGFloat, yRatio: CGFloat, config: ReaderConfig) -> TapZoneAction {
        let action = config.tapZoneConfig.action(atXRatio: xRatio, yRatio: yRatio)
        // 保底安全机制：若用户把九宫格全部设为非菜单动作，点击正中仍可呼出菜单避免卡死
        if !config.tapZoneConfig.hasMenuZone,
           xRatio >= 1.0 / 3.0, xRatio <= 2.0 / 3.0,
           yRatio >= 1.0 / 3.0, yRatio <= 2.0 / 3.0 {
            return .toggleHUD
        }
        return action
    }

    func navigateAdjacentChapter(delta: Int) {
        let targetIndex = viewModel.state.currentChapterIndex + delta
        if targetIndex >= 0, targetIndex < viewModel.state.chapters.count {
            viewModel.send(.loadChapter(targetIndex))
        } else {
            toastMessage = delta > 0 ? "已经是最后一章了" : "已经是第一章了"
        }
    }
}
