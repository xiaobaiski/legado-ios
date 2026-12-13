# Changelog

## [1.4.3] - 2026-12-13

### 优化
- **应用冷启动与全局 I/O 流畅性**：
  - 将 `AppEnvironment` 启动字体扫描、样本书籍写入与外部文件“用 Legado 打开”拷贝暂存全部移出 `@MainActor`，异步完成后再发出导入事件并安全释放安全作用域权限；
  - 将 `DocumentPickerView`、`SettingsViewModel`（缓存统计、清理、字体刷新与删除）及 `ReplaceRuleManageView` / `TxtTocRuleManageView`（规则导入与正则实时测试）迁至后台并发队列与防抖任务；`ReadRecordStore` 改由串行后台队列异步落盘。
- **书架、目录、全文搜索与封面缓存加速**：
  - `BookshelfState` 预计算 `displayedBooks`、`recentReadingBook` 与 `customGroupNames`，彻底移除视图每次重绘的全量排序过滤，并避免初始化与 `.onAppear` 重复查询及批量操作跨分组误删；
  - `BookCoverImage` 新增有界负缓存（防止缺失封面反复触发磁盘探测）与按场景缩放像素阈值（默认 `240px`，详页 `480px`），命中同步内存缓存时跳过多余状态重绘；
  - `BookDetailViewModel` / `BookTocSheet` 新增 150ms 防抖过滤与 `tocRevision` O(1) 刷新标记，停止从阅读器返回详情页时强制重新分章解析；`BookSearchContentViewModel` 增加命中批次聚合与撤回态防抖。
- **阅读器渲染与手势响应升级**：
  - `ReaderTypographyPanel` 对行距/段距/字距/边距滑块实施草稿缓冲，`ReaderDualPageSpreadView` 遵循 `Equatable` 减少整树重绘；
  - `ReaderPageView` 将页眉页脚时间与电量拆分为独立实时子视图，离开阅读器自动关闭电池监听并对齐 `TextLayoutEngine` 标题繁简预转换与零长度帧防截断；
  - `PageCurlReaderView` 补充 `willTransitionTo`、token 化转场锁及长按失败依赖，全面排查清理 SwiftLint 与编译器告警（`CharsetDetector`、`VolumeButtonHandler` 等），实现零警告构建。

### 修复
- **阅读核心链路修复**：
  - 修复 `AutoScrollReaderView` 连续滚动超过 120 字符后回跳页首及异步加载后丢失页内精确恢复偏移的问题，完善所有弹窗与后台态下的自动滚动暂停判定；
  - 修复 iPad 横屏在「滑动」模式下双页排版被错误拉宽且点击/滑动步进不一致的问题，同时修复「仿真」跨章哨兵接管与 `handleBoundaryPan` 并发滑屏跳章及失败章进度错乱；
  - 修复 `CoverPageReaderView` iPad 双页跨章预览空白、高速连点吞输入及外部跳章未重置动画代次问题；
  - 修复 `LocalFontManager` 批量导入多款字体时提前误删暂存目录，以及 `VolumeButtonHandler` 连按复位竞态与退出未释放 `AVAudioSession` 问题。
- **书架详情与 WebDAV 云同步可靠性修复**：
  - 修复在详情页移出本地书籍时异步删库未完成前即刷新书架或 `deinit` 中断删库导致残留“幽灵书”的问题；
  - 修复 `RestoreFromWebDAVUseCase` 在 `rules_sync.json` 较新时丢失 `bookGroups` 分组，引入 `WebDAVSyncCoordinator` 串行门控与配置作用域恢复监听防竞态覆盖，`BackupToWebDAVUseCase` 支持指纹跳过未变更本地书籍归档上传；
  - 修复 `BookmarkRepositoryImpl.updateBookMetadata` 改名后 `entity.id` 陈旧导致书签无法删除，以及 `BookCacheRepositoryImpl` 超长书名 URL 触发 APFS 255 字节文件名上限和 `GetChapterContentUseCase` 内存缓存未失效问题；阻止 WebDAV Keychain 失败时明文回落至 `UserDefaults` 并收敛自签名证书宿主校验范围。

### 验证
- 在 `ReaderEngineTests` 与 `PurifyAndWebDAVSyncTests` 补充编码探测与预转换标题、超长 `bookUrl` SHA-256 缓存键与内存索引失效、`WebDAV` 规则较新保留分组及增量跳过、书签改名主键同步与连续滚动页内偏移恢复等单元测试；版本号升级至 `1.4.3 (143)`。

## [1.4.2] - 2026-11-30

### 优化
- **零闪屏加载与邻章预分页缓存**：
  - `ReaderViewModel` 新增窗口化邻章预分页缓存（最多保留前后共 5 章）与协作式取消机制，`loadChapterContent` 命中缓存时同步原子切换页面，切换章节时保留当前内容直至新章就绪，彻底消除“正在排版正文”闪烁；
  - `TextLayoutEngine` 新增线程安全 `CTFramesetter` 缓存并支持前后相邻页与邻章边界页的 `.utility` 级后台预热；
  - 启动阅读器零磁盘 I/O 读取已缓存的本地字体列表，并在后台线程按需完成磁盘字体目录扫描，降低首帧阻塞。
- **120Hz 全模式流畅翻页升级**：
  - 默认「覆盖」模式全面升级为原生跟手平滑覆盖翻页视图（`CoverPageReaderView`），支持实时跟手平移、页边动态投影、单指轻点平滑滑出动画及跨章无缝覆盖过渡，同时在边界提供弹性阻尼反馈；
  - 「仿真 / 滑动」模式（`PageCurlReaderView`）复用最多 7 个 `UIHostingController` 并引入邻章哨兵页无缝翻章，消除 `updateUIViewController` 高频冗余重置；
  - 「无动画」模式保持单页画布原位复用与零动画瞬间切换；「连续滚动」模式启用 `CAFrameRateRange` 60–120Hz ProMotion 高刷并优化按字符区间局部 `NSLayoutManager` 布局与冷启动定位。
- **滑块调节与落盘性能收敛**：
  - 拆分 `ReaderPageVisualKey` 与 `ReaderPaginationKey`，调节屏幕亮度、护眼暖光、自动滚动速度与实体键偏好不再触发全量视图重绘与正文重排；
  - 排版滑块连续拖动采用 45ms 重排防抖与 250ms 配置落盘防抖，普通翻页采用 350ms 合并写入数据库，退出或切后台时同步冲洗。

### 修复
- 修复开启「覆盖 / 仿真 / 滑动」等翻页模式时向上翻回上一章总是落到第 1 页而非末页的体验割裂问题；
- 修复部分单页字体/样式变动下 `CoreTextDrawView` 与 `ScrollRenderKey` 缓存未失效或亮度频繁重置 `isIdleTimerDisabled` 的冗余开销。

### 验证
- 在 `ReaderEngineTests` 与 `PurifyAndWebDAVSyncTests` 补充 `CTFramesetter` 缓存复用、协作式分页取消、`ReaderPageVisualKey` / `ReaderPaginationKey` 隔离、非阻塞字体缓存及 `ReaderViewModel` 邻章预分页与瞬时前后跨章翻页单元测试；版本号升级至 `1.4.2 (142)`。

## [1.4.1] - 2026-11-24

### 修复
- **阅读器排版与交互体验**：
  - 修复阅读页面顶部刘海/灵动岛安全区与章首大标题间距裁切问题，补充 CoreText 绘制区域底部余量避免高分屏末行被裁；
  - 统一「仿真 / 滑动」翻页与「连续滚动」手势状态机，增加转场防连点保护与边缘拖拽跨章阈值，修复连续滚动阅读进度记录、恢复偏差及章节末页切页异常；
  - 修复跟随系统自动亮度切换、退后台/弹窗期间实体音量键误拦截、iPad 双栏末页判定及有笔记书签误删问题。
- **全文检索、字体与净化规则**：
  - 对齐 `SearchBookContentUseCase` 与 `TextLayoutEngine` 的正文坐标系并支持繁简转换匹配与按字形边界截取摘要；
  - 修复 `builtin-promo-url` 净化规则误伤 `Mr.Smith` 等英文单词及单则正则超时未生效问题，并在读取历史配置时自动迁移修复；
  - 完善 `.ttc` / `.otc` 多样式本地字体解析、搜索过滤与弹窗内直接导入，`TxtTocRuleStore` 支持无数字 `id` 多规则导入且不再被空列表意外覆写默认规则。
- **本地书籍导入与编码识别**：
  - 兼容 Windows 反斜杠路径 ZIP、EPUB `<div>`/`<br>` 换行及 `<nav epub:type="toc">` 与包装封面图提取，消除 `<blockquote><p>` 文本重复；
  - 增强 `CharsetDetector` 无 BOM UTF-16 与 64KB 采样 UTF-8 识别及混合乱码容错，避免本地书大段错码；
  - 优化外部分享/文件打开导入的沙盒安全作用域暂存与 `/Documents/Inbox/` 清理，避免同书重导产生重复书架条目，并支持更新 TXT 目录规则后重新分章。
- **书架、书签与 WebDAV 同步**：
  - 修复书架/详情删书前缺少二次确认、分组重名与删组残留、`BookTocSheet` 书签跳转与展示缺失，以及常规 `/...` 路径封面加载失败问题；
  - 支持书架分组随 WebDAV 备份/还原同步并按文件名回落查找容器变更后的本地封面，阻止旧进度覆盖已读更新，新增配置输入防抖并在执行同步前冲洗；
  - 优化 WebDAV 逐级建目录容错，修复 `ReadRecordStore` 跨午夜阅读时长按日切分，并修正设置页「今日阅读时长」与状态刷新。

### 优化
- 删除书架/阅读器中频繁触发滑动震动导致的马达干扰，改由离散设置切换触发；清理本地缓存统计与 `LegadoImportStaging` 残留目录并严格保留已导入书库。
- 精简 `ReaderView`、`BookshelfViewModel` 与 `BackupToWebDAVUseCase` 超长函数，统一按钮并发互斥禁用态与版本号 `1.4.1 (141)` 展示。

### 验证
- 补充针对内置网址净化规则、EPUB DOM 与目录解析、繁简转化书内全文检索偏移对齐、TXT 目录规则无 ID 导入及 WebDAV 防旧档回退合并的单元测试（`PurifyAndWebDAVSyncTests`、`LocalBookImportTests`、`SearchBookContentTests`）。

## [1.4.0] - 2026-11-23

### 变更
- **转型为纯净本地 TXT / EPUB 阅读器**：全面移除书源管理、书城发现、多源聚合搜索、换源、在线章节批量下载、JS 规则解析引擎、新章节检查及听书（TTS / 朗读）全部相关模块、界面入口与测试代码。
- **权限与依赖精简**：移除 `Info.plist` / `project.yml` 中的 `UIBackgroundModes: audio` 后台音频权限声明，移除 `Factory` 依赖包（保留用于本地 EPUB 解析的 `SwiftSoup`），专注纯净本地阅读，保留前台实体音量键翻页与自动阅读滚屏/翻页功能。
- **保留全部核心本地阅读与云同步体验**：保留多模式翻页与 CoreText 排版、自定义导入字体、3×3 九宫格点按区域、替换净化与 TXT 目录分章规则、书内全文搜索、书签与阅读统计，以及 WebDAV 手动选择性与可选实时同步（向下兼容忽略旧版云端备份中的书源字段）。

### 优化
- **包体积与版本标识精简**：签名/未签名归档包体由 `v1.3.0` 的 `3.74 MB` 缩减至约 `2.57 MB`；「设置 -> 关于应用」清晰标注「`1.4.0 (iOS 18+ 纯净阅读版)`」，清理数据模型与缓存层的历史书源/音频注释。

### 验证
- 精简后的单元测试（`LegadoTests`）在无在线源跳测条件下的全量运行保持 100% 通过，并在 `PurifyAndWebDAVSyncTests` 及 `LegadoUITests` 补充纯净版 `AppEnvironment` 冒烟校验、旧备份字段向下兼容及无「听书 / 换源 / 书源 / 发现」反向 UI 断言；版本号升级至 `1.4.0 (140)`。

## [1.3.0] - 2026-11-23

### 安全
- **WebDAV 密码迁移至 iOS Keychain（`WebDAVKeychainStore`）**：通过 `kSecClassGenericPassword`（`AfterFirstUnlockThisDeviceOnly`）安全托管 WebDAV 密码，读写时自动将历史 `UserDefaults` 明文密码迁移并擦除；同时新增 `isEffectivelyConfigured` 校验过滤未填完整的配置，防止误发后台请求。
- **重定向凭证防泄漏与 `file://` SSRF 阻断**：`WebDAVClient` 新增 `shouldPreserveAuth` 校验，严格拦截 HTTPS 降级、跨主机与跨端口重定向携带 `Authorization` 凭据，并改用原生 `async` 会话代理清除 Swift 6 Sendable 警告；`HTTPClient` 与 `JSEngine` 统一仅放行 `http` / `https` 协议并在同步请求超时后主动 `cancel()` 任务。
- **解压炸弹与路径穿越防护**：
  - `ZipArchiveReader` 新增 10,000 条目数上限与单文件 32 MB 解压上限，校验并拒绝含 `..` / 前导斜杠 / NUL 字符的恶意路径；`WebDAVLocalBookArchive.decompress` 限制归档上限为 64 MB。
  - `ImportLocalBookUseCase` 与 `LocalFontManager` 对导入电子书/字体预先校验文件体积，对封面扩展名执行白名单清洗，并对 `LocalFontManager.deleteFont` / `RestoreFromWebDAVUseCase` 归档文件名实施单层安全路径校验。
- **防云端覆盖保护与缓存上限收敛**：`WebDAVRealtimeSyncService` 与 `BackupToWebDAVUseCase` 严格区分 HTTP 404 与其它网络/限流/解析错误，异常时立即中止 `PUT` 覆盖并保留重试队列；收敛 `CookieStore`（256 域名）与 `CacheManager`（512 条内存键值）上限，并仅在 HTTPS 请求写入系统 Cookie 时标记 `Secure`。

### 性能
- **WebDAV 会话连接池与降频上传**：新增 `WebDAVSessionPool`（LRU 复用最多 4 组会话，复用 HTTP/2 与 TLS 连接）；稳态实时推送将 `ensureDirectory` 设为 `false`，先直接 `PUT` 仅遇 404/409 再自动补建目录，减少大量冗余 `MKCOL` 请求。
- **净化规则与分章正则零冗余编译**：`PurifyContentUseCase` 与 `TxtTocParser` 直接复用 `NSCache` 正则缓存，移除每章/每次优选前触发 `rule.isValid` 的重复正则编译开销；`ImportLocalBookUseCase`、`ReplaceRule` 与 `TextLayoutEngine` 静态预编译常用正则与 `CharacterSet`。
- **字体列表缓存与滚动对比优化**：`LocalFontManager` 进程内缓存系统可用字体与已注册字体文件；`AutoScrollReaderView` 改用 `ScrollRenderKey` 结构体对比替代高开销反射字符串拼接。

### 修复
- **WebDAV 实时同步可靠性闭环**：
  - 完善「实时同步规则与排版」双向闭环，新增独立 `rules_sync.json` 按时间戳双向推送与拉取，接入冷启动、App 回前台、阅读器切回 `.active` 与规则编辑/快捷净化变更触发链。
  - 阅读器采用 `navigationGeneration` 防拉取竞态覆盖，退后台与退出阅读接入 `UIApplication` 后台任务保活与串行推送队列；设置页新增 `WebDAVRealtimeSyncStatus` 同步状态与错误显示，同步清理 SwiftLint `control_statement` 告警。

### 验证
- 在 `TTSAndWebDAVSyncTests` 补全 WebDAV 防覆盖/规则双向同步/降频 `MKCOL` 回归测试，以及 Keychain 迁移、重定向凭证防泄漏、ZIP 炸弹/路径穿越、本地 HTTP/JS `file://` SSRF 阻断与净化/分章性能一致性测试；版本号升级至 `1.3.0 (130)`。

## [1.2.0] - 2026-11-22

### 性能
- **本地封面图异步解码与内存缓存（`BookCoverImage`）**：将本地磁盘封面图的 `Data(contentsOf:)` 与 `UIImage` 解码移出主线程 `body` 计算，改为 O(1) 内存缓存命中的同步渲染与 `.task` 后台异步解码，大幅消除书架滚动掉帧。
- **CoreText 阅读页排版渲染缓存（`CoreTextDrawView`）**：精简 `RenderKey` 对比字段至排版样式与高亮范围，并缓存 `CTFrame`，避免 HUD 显隐、进度面板联动触发无效 `NSAttributedString` 重构与文本重新排版。
- **高频调用点零分配优化**：
  - `Bookmark.formattedDate` 改用 `Calendar.current.dateComponents` 计算格式化字符串，替代每次渲染重复构造 `DateFormatter`。
  - `BookmarkRepositoryImpl.deleteBookmarks(ids:)` 由 N+1 循环查询合并为单次 SwiftData 拉取与单次 `save()` 提交。
  - `SearchBookContentUseCase` 改用 `Task.detached(priority: .userInitiated)` 在后台并发执行全书搜索。
  - `BookshelfView.body` 缓存 `filteredBooks` 计算结果，消除单次渲染周期内的 3 次重复筛选与排序。

### 优化
- **生命周期与防内存泄露加固**：
  - 为 `ReaderView+Helpers` 音量键监听回调补齐 `[weak viewModel]` 弱引用；为 `ReaderViewModel`、`BookshelfViewModel`、`SearchViewModel`、`ChangeSourceViewModel` 与 `SourceManageViewModel` 的异步任务统一挂载 `Task` 句柄，在 `deinit` 时自动取消并统一使用 `[weak self]`，消除页面关闭后的悬挂任务与强引用环。
  - `TTSPlayer` 将音频中断/路由/朗读生命周期通知令牌统一托管并在 `deinit` 注销；将 `AVSpeechSynthesisVoice.speechVoices()` 枚举延后至打开 `TTSControlSheet` 时按需懒加载，并预编译静态 `sentenceRegex`。
  - 为 `RuleEvaluator.storage` 增加 512 条容量上限，防止长期运行后内存无界增长。
- **交互逻辑与架构整洁度**：
  - 优化 `ReaderView` 左右边缘切章点击提示（首章/末章边界给出明确反馈）、滑动进度条重置 `draggingChapterIndex` 状态、下滑关闭目录 Sheet 时自动清理搜索关键词。
  - 书架为空且未处于批量管理模式时隐藏「管理」按钮；本地无在线源书架在下拉刷新时亦支持触发 `WebDAVRealtimeSyncService` 增量同步。
  - 拆分 `ReaderConfig+Helpers.swift` 与 `ReaderViewModel+Sync.swift`，消除 SwiftLint 长度与复杂度告警。

### 验证
- 新增回归单元测试覆盖 `Bookmark.formattedDate` 与批量删除、`SearchBookContentUseCase` 后台搜索上限、`TTSPlayer.splitIntoSentences` 确定性及 `RuleEvaluator` 存储上限；版本号升级至 `1.2.0 (120)`。

## [1.1.2] - 2026-11-22

### 新增
- **WebDAV 可选实时自动同步（`WebDAVRealtimeSyncService`）**：
  - 在 `WebDAVSettingsView` 新增「实时自动同步」开关组：支持独立开关「启用实时同步」（默认开启）、「实时同步阅读进度」（默认开启）与「实时同步规则与排版」（默认关闭）；未配置或未主动保存有效 WebDAV 服务器时绝对零后台网络请求。
  - 阅读翻页/切章时采用 2.5 秒防抖实时上传轻量进度索引 `reading_progress.json`，退出阅读或 App 退入后台立即刷新上传；打开书籍或 App 回到前台时自动拉取最新云端阅读进度并无缝定位。

### 修复
- **跨设备恢复后打开书籍未切换至对应阅读进度的问题**：
  - 修复 `ImportLocalBookUseCase` 新导入未读书籍自带当前毫秒时间戳（导致覆盖或阻断另一设备更早阅读时间戳的进度还原）的问题，改为新书默认 `durChapterTime = 0`。
  - 修复 `RestoreFromWebDAVUseCase` 中 `.legadobook` 归档与 `bundle.books` / `reading_progress.json` 之间的进度合并与跳过逻辑，手动从云端还原会正确采用云端最新或用户显式选择的阅读章节、字偏与阅读时间。
  - 修复 `BookshelfView`、`BookDetailView` 与 `ReaderDestination` 传入过期快照章节号导致覆盖数据库最新进度的问题；打开阅读器时自动从 `BookRepository` 重读最新书籍进度。
  - 修复 `ReaderViewModel` 初始化排版期间 `.updateScreenBounds` 竞态将 `durChapterPos` 重置为第 0 页，以及刚打开书籍立即触发 `saveReadingProgress()` 覆写云端进度/时间戳的问题。

### 优化
- 完善 `BookshelfState.recentReadingBook` 与最近排序策略：优先匹配实际产生过阅读进度的书籍，并在 WebDAV 手动还原或实时拉取完成后立即通过 `bookshelfRefreshSubject` 刷新书架与“继续阅读”横幅。

## [1.1.1] - 2026-11-22

### Added
- **WebDAV Selective Sync**: Added independent toggles (`WebDAVSyncOptions`) in `WebDAVSettingsView` for syncing **Reading Progress & Bookmarks**, **Purification/TOC Rules & Typography**, and **Local Book Files**. Partial backups download and preserve unchecked remote categories in `legado_backup.json`.
- **Full Compressed Local Book File Sync**: Added `WebDAVLocalBookArchive` (Foundation zlib compression) storing chapters, `[Chapter]` TOC metadata, and local cover art under `books/<key>.legadobook` so local books transfer completely across devices.

### Fixed
- **WebDAV Ghost Book Prevention**: `RestoreFromWebDAVUseCase` matches books by exact `bookUrl` or normalized `(name, author)` and refuses to insert `local://` entries when local chapter files are absent (reporting skipped counts instead of leaving unopenable books on the bookshelf). `ReaderViewModel` also displays actionable recovery guidance if an existing local book lacks chapter files on disk.
- **Memory Leaks & Swift 6 Concurrency Warnings**: Fixed `TTSPlayer.shared` strong callback retention on `ReaderViewModel` (`[weak viewModel]` + clearing callbacks on `onDisappear`), broke the `CADisplayLink <-> Coordinator` retain cycle via `WeakDisplayLinkProxy`, added `deinit` Task/KVO cancellation across `ReaderViewModel`, `BookDetailViewModel`, `BookSearchContentViewModel`, and `VolumeButtonHandler`, and eliminated `WebDAVSessionDelegate` / unit-test `UserDefaults` sendability warnings.

### Performance
- Bounded `GetChapterContentUseCase` L1 chapter `memoryCache` (`countLimit = 24`, `totalCostLimit = 8 MB`).
- Precompiled static regexes and eliminated per-line scalar array copies in `PurifyContentUseCase.smartReSegment`; cached duplicate-title regex lookups.
- Rewrote `TxtTocParser.splitByRegex` as single-pass full-text `NSRegularExpression` match range slicing and avoided O(N) whole-book `count` during rule selection.
- Replaced per-call `DateFormatter` in `ReadRecordStore.dayKey(for:)` with `Calendar.current.dateComponents` and cached TTS lockscreen `MPMediaItemArtwork` per book/chapter.

## [1.1.0] - 2026-11-22

### Added & Improved
- **On-Demand Permissions Only**:
  - Removed automatic remote sample source seeding, remote sample cover loading (`AsyncImage`), and network-based bookshelf pull-to-refresh for local libraries so app launch, browsing, and reading never trigger unwanted network or local-network prompts.
  - `AVAudioSession` activation is deferred strictly until TTS playback starts/resumes and released cleanly on stop.
- **Bookshelf, Reader & Settings UX**:
  - Added a top "继续阅读" quick-resume banner on the bookshelf, 6-palette book-spine default covers (`BookDefaultCoverView`), remove confirmation alert, persistent grid/list layout toggle, and accurate first-chapter reading state (`在读` / `未读`).
  - Decluttered the compact iPhone reader top bar into `搜索 | 书签 | ···` menu, added persistent reading progress summary above the HUD slider, reordered single-hand bottom bar actions (`目录 | 排版 | 听书 | 日夜间 | 设置`), and removed duplicate bold toggle in favor of 5-level font weights.
  - Refactored WebDAV configuration into a dedicated `WebDAVSettingsView` subpage under a unified "云同步与存储" section.

### Fixed
- **WebDAV Connectivity & Protocol Compatibility**:
  - Declared `NSLocalNetworkUsageDescription` in `project.yml` & `Legado/Info.plist` for on-demand LAN NAS / Alist / OpenList / Synology access.
  - Added `WebDAVSessionDelegate` preserving HTTP method, body, headers, and `Authorization` across redirects, supporting HTTP Basic/Digest auth and an opt-in `允许自签名证书 (局域网 NAS HTTPS)` toggle.
  - Sent standard RFC 4918 `PROPFIND` XML body with `Depth: 1` / `OPTIONS` / `remoteDirectory` fallback, normalized `dav://` / `davs://` / schemeless / non-ASCII URLs, iterative `MKCOL`, and actionable Chinese `URLError` diagnostics.
- **Full Reader Backup, Storage & TTS Fixes**:
  - `BackupToWebDAVUseCase` / `RestoreFromWebDAVUseCase` back up and restore actual `ReplaceRuleStore`, `TxtTocRuleStore`, `ReadRecordStore`, and `ReaderConfigStore`.
  - Fixed Settings TTS speech-rate slider range (`0.5...2.0x`), cross-chapter TTS normalization & empty volume skipping, migrated `local://` book chapters to `Application Support/LegadoLocalBooks` with cache size isolation, refreshed local book reading progress on `BookDetailView` return, clamped near-end jump offsets, and bundled offline chapters 2–3 for the built-in sample book.

## [1.0.0] - 2026-11-21

### Added
- **Local Books (TXT & EPUB)**: Native UIKit `DocumentPickerView` import, `.onOpenURL` "Open In Legado", pure-Swift `ZipArchiveReader` & `EpubParser` (EPUB 2/3 metadata, TOC, local cover extraction & cache cleanup), `CharsetDetector` (UTF-8 / GBK / Big5 / UTF-16 BOM).
- **CoreText Typography & Margins**: Independent Top/Bottom/Left/Right margins with optional left-right lock, 3-tab bottom panel (`排版 | 边距 | 外观`), font size, 5-level font weight, line/paragraph/letter spacing, paragraph indent, full justification, Traditional/Simplified Chinese conversion, customizable chapter title layout (`居左 / 居中 / 隐藏`, relative size, top/bottom spacing), and 6-slot customizable header/footer info bar with dividers.
- **Real Font Picker & Local Font Loader**: Runtime device font discovery (`UIFont.familyNames`) with live Chinese preview + `TTF / OTF / TTC` local font import (`LocalFontManager`).
- **Page Turn & Auto-Reading**: Native `UIPageViewController(.pageCurl)` supporting iPhone single-page curl and iPad landscape center-spine dual-page curl; cover, slide, continuous scroll, and instant modes; Timed Paged & 60/120Hz `CADisplayLink` Smooth Vertical Auto-Scroll.
- **Themes, Night Mode & Eye Care**: One-tap Reader Day/Night toggle with theme memory, app-wide appearance mode (`跟随系统 / 日间 / 夜间`), custom RGB theme picker with auto dark detection, and warm amber blue-light filter overlay.
- **Interaction & Accessibility**: 3×3 customizable tap zones (`TapZoneConfig`) with 4 presets, hardware volume-button page turn (auto-yields during TTS), configurable keep-screen-on timer, progress bar chapter/page behavior toggle, global haptic toggle, and iPad hardware keyboard shortcuts.
- **Legado Rules Compatibility**: Full Legado Android JSON import/export compatibility for `ReplaceRule` (regex/plain text, title/content/book scope, excludeScope) and `TxtTocRule` (14 official built-in rules with multi-rule scoring & empty volume header merging), plus duplicate title removal and smart re-segmentation.
- **Reading Tools & Bookshelf**: Native `UITableView` TOC sheet focusing directly on the active chapter with Locate/Top/Bottom/Reverse controls, page text excerpt/copy/annotated bookmark/one-tap quick-purify sheet, `ReadRecordStore` daily & per-book reading time statistics, bookshelf sorting (Recent / Title / Progress), and book title/author editing.

### Performance & Quality
- Off-main-thread CoreText pagination with task cancellation on rapid slider scrubbing.
- `CTFramesetter` caching, `NSCache` compiled regex cache, `ImageIO` 600px downsampled local cover cache, and in-memory hot caches for rules and reader config.
- Verified via GitHub Actions SwiftLint, XcodeGen, 84/84 unit tests, and unsigned Release `.ipa` build.
