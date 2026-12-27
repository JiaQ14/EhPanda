# 第三十九组：本地原图的版本隔离和竖排长尾

## 找到另一个实际错误

- 查短暂停顿时审查了 Kingfisher 的本地路径。原本 `ReaderImageProcessor.identifier` 带本地 revision，处理结果不会相互覆盖。但 KingfisherManager.retrieveImageFromCache 在未找到处理图后，还会**去掉处理器**再按 URL 的原始键查找一遍，`.cacheMemoryOnly` 限制写入而不跳过这两次查询。找到旧原图就会把它加工成带新版本的图片。这个行为在 `6bd2285d` 和本轮前的代码中都可追到；实际红例测的是本轮前 `d34e66b0`。
- 新测试在隔离模拟器中仅为一个随机路径放入 142 px 的无版本原图。该文件实际宽 140 px，随后同名原子替换成 141 px，新旧为不同 revision。用真实的 ReadingImageSlotView 在 iPad mini 26.5 验证，改前两次都显示了 142 px，**两处断言失败**。这是主动制造的缓存状态，不推算真实用户触发比例。
- 现在将文件路径和版本组成的键同时用于 Kingfisher source、处理图和预热。尺寸、裁边和版本仍进入处理器标识，旧键不清除、不重写。只对**有版本的本地文件**预查精确的处理图内存键，不续期。缺失时直接按需读取现有本地文件，不先同步查询两种磁盘键，也绝不向网络强制刷新。命中时仍走原 Kingfisher 回调和动画路径。网络和未带版本的请求不改变缓存策略。
- 收益：新测试的两个尺寸都正确，旧原图仍留给其所有者。冷缺失减少两次磁盘缓存资格检查；Kingfisher 自带文件名集合，这并不等于减少两次文件读取。代价是额外一次内存探测，热命中时仍有 Kingfisher 自己的查找；若在预查与读取之间刚完成预热，可能多解一次。此处优先版本正确性，尚无证据表明单靠键变更就能让整次换页稳定加速。也不代替文件变动扫描，仍需已有索引给出新 revision。
- 在 iPhone 18 Pro 27.0 和 iPad mini 26.5 的 Release arm64 扩大回归各 62 项，54 通过、8 项独立基准跳过。包含原图污染、同名替换、异步命中、动图、版本键、预热生命周期、比例裁边和单/双页复用。随后只给测试加入额外诊断和偏移轨迹，未再动应用。

## 竖向排查

基于[第 38 组](Results-38.md)，相同的隔离平板、2,048 页、32 个独立合成 JPEG、322 × 410 pt。每轮新建会话，偶数 pass 关闭预热、奇数开启，0 起算。原目标页为 1…9、1025、2048。每步核验成功回调、可见像素、尺寸、页序、活动请求、图片应有高度和锚点；不放宽 3 秒等待或 1 pt 偏差。新增 215 ms 停留和 1 → 14…21 → 1025 → 2048 位移对照，分开运行，只有测试使用。偏移轨迹也会在每轮末枚举并清理该版本缓存，因此不能当作完全等价的重复。

- 一次额外的合成宿主进程采样（7 s，每 4 ms）在原代码触发第 3 轮第 9 页至少 540 ms 的延迟，24 轮仍然通过。样本中主线程 969 次有 912 次在运行循环的 mach_msg2_trap 等待，Kingfisher 串行处理队列出现 48 次。此为整个采样窗口统计而非异常区间的独立火焰图，不足以归因；不提交包含机器绝对路径的原始栈。
- 新增逐步记录后，在同一 pass=2 page=9 上，改前 140 / 215 ms 停留的实际上一步显示完成至发起本步的间隔分别为 **619 / 749 ms**，真正从请求翻页至显示却各不足 0.2 ms。改后 140 ms 复跑也出现了 650 ms 的步前间隔。因此只看翻页开始到回调，可能漏掉提前完成的阻塞。
- 首次使用新键的 140 ms 试跑在 pass=2 page=9 触发 3 秒超时。第一次记录延迟时已过去 4.358 s，触发原断言时为 4.362 s；目标 y 与视口都为 4890，尚未命中，有活动请求，无失败回调。**该轮明确失败**，CSV 仅收录失败前已完成的 30 个目标。不将它算入成功轮次，也不假设之所以超时是新键或预热，前两组已见同位置异常。
- 同应用加到 215 ms 停留，第 3 轮第 9 页 567 ms 才就绪，其中发起滚动仅约 3 ms，进程 CPU 99 ms，主线程轮询间有 520 ms 空档。位移轨迹不经过第 9 页，异常转到第 3 轮第 19 页：585 ms，滚动 0.71 ms，CPU 84 ms，轮询间最大空档 554 ms。不能归因于第 9 张 JPEG、固定时间点或同步 scrollToItem 本身。主线程是否被阻塞、调度暂停、模拟器图形提交或其他任务的贡献还需针对性跟踪。不要把启用预热的轮次全是奇数造成的偏差当作它能解决长尾的证明。
- 最终同一应用重新运行原 24 轮和偏移 6 轮均通过，**未宣称消灭超时**，没有在产品里加自动重试、延时或者关闭任何预取。

## 逐步统计

[756 条逐目标记录](Results-39.csv)，包含首张与未完成会话的已采集目标。prev 为 `d34e66b0`，key1 为当前生产代码，key2 应用相同，只给测试增加位移轨迹及超时现场诊断。下表仅汇总完整会话，排除每轮第一张，保留首轮，按最近秩取分位数（偶数时 p50 为中间较小的一个）。时间为毫秒；不与使用不同夹具的第 36、37 组连乘。

| 应用 / 模式 | 停留 ms | 预热 | 步数 | 等待 p50 | 等待 p95 | 等待最大 | 滚动 p50 | CPU p50 | 轮询最大间隔 | 上一步到本步最长间隔 |
|---|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|
| prev / regular | 140 | 关 | 120 | 13.825 | 30.804 | 32.840 | 1.223 | 16.317 | 15.788 | 619.308 |
| prev / regular | 140 | 开 | 120 | 2.587 | 16.486 | 28.974 | 0.841 | 3.079 | 4.815 | 150.526 |
| prev / regular | 215 | 关 | 30 | 12.915 | 31.178 | 36.322 | 0.911 | 15.438 | 22.712 | 749.239 |
| prev / regular | 215 | 开 | 30 | 2.588 | 17.142 | 19.468 | 0.880 | 3.036 | 5.265 | 250.265 |
| key1 / regular | 215 | 关 | 30 | 5.376 | 28.565 | 566.972 | 0.734 | 5.881 | 519.989 | 230.599 |
| key1 / regular | 215 | 开 | 30 | 3.661 | 25.933 | 28.508 | 1.452 | 4.283 | 6.089 | 231.182 |
| key2 / shifted | 140 | 关 | 30 | 13.315 | 43.830 | 584.637 | 1.171 | 16.499 | 553.734 | 150.427 |
| key2 / shifted | 140 | 开 | 30 | 4.487 | 25.199 | 28.281 | 0.999 | 5.254 | 15.740 | 174.140 |
| key2 / regular | 140 | 关 | 120 | 13.599 | 31.506 | 38.343 | 0.961 | 16.008 | 12.953 | 649.858 |
| key2 / regular | 140 | 开 | 120 | 3.793 | 16.426 | 30.370 | 1.062 | 4.495 | 4.350 | 172.042 |

- wait_ms 是触发到当前图片就绪，scroll_ms 是其中发起滚动、布局和取初始 frame 的同步部分，CPU 为同一区间进程所有线程合计；不包括等待期间之外发生的预热。polls 是等待轮询次数，gap_ms 是期间最长采样空档（不是直接的掉帧指标），calls 含控件请求模型、布局重配和预加载查询，非解码次数。peak_rss 为进程累计高水位字节。pre_ms 包含上一步成功后的断言、5 次重绘、停留及进入本步前的命中检查。每轮首张的 pre_ms 表示挂载到进入检查，prev / 140 首批是从相邻时间戳反推，无法还原新会话第一张，留空。
- 在 140 ms 完整会话，关预热的同步滚动 p50 为 1.223 → 0.961 ms，开预热为 0.841 → 1.062 ms；开预热的等待 p50 从 2.587 增至 3.793 ms，p95 从 16.486 到 16.426 ms。前后混合系统预取和不同进程，未确认统计显著性。保留键隔离是为了消除错误图片和无用的冷查询，不作为新的 10× 加速点。

## 复现

按 [README](README.md) 设置独立模拟器环境。复验红例时在 `d34e66b0` 的原有测试文件仅加入 testVersionedReaderIgnoresStaleUnversionedOriginal；若移植新测试整文件到旧源码需保留原先的 URL 键取值。当前版本：

```bash
bash Docs/Performance/run.sh new build
bash Docs/Performance/run.sh new test PerfReaderCollectionTests/testVersionedReaderIgnoresStaleUnversionedOriginal
bash Docs/Performance/run.sh new measure PerfReaderCollectionTests/testVerticalPagingStress
bash Docs/Performance/run.sh new measure PerfReaderCollectionTests/testVerticalPagingAlternateCadence
bash Docs/Performance/run.sh new measure PerfReaderCollectionTests/testVerticalPagingShiftedTrace
bash Docs/Performance/run.sh new test PerfReaderCollectionTests PerfReaderPixelsTests ReaderToolbarTests ReadingImageRetryRouteTests ReadingPageIndexMapperTests ReadingImageLoadRequestGateTests ReadingReloadStateTests ReaderTranslationTests ReaderImageProcessorTests ReadingLibraryTests/testReaderEntryImmediatelyPublishesOneBookAcrossWindows ReadingLibraryTests/testReaderOwnershipAndQueueSurviveTwentySwitches ReadingLibraryTests/testSwitchingBooksCancelsEachCacheSubscription ReadingLibraryTests/testCropKeepsThinInkAndDoesNotAlterBlankPages ReadingLibraryTests/testBookPreferencesAreSparseAndBackwardCompatible ReadingLibraryTests/testCompletionRequiresTheEntireLastSpreadToBeVisibleAndLoaded ReadingLibraryTests/testSpreadsRetainLogicalPageThroughAllPairings ReadingLibraryTests/testPageJumpBoundsAndHomePreferences ReadingLibraryTests/testPrefetchBoundsOnLongAndShortBooks
```

## 首台最终全量：iPhone 18 Pro / 27.0

02:29–02:33 北京时间，使用本组最后构建的 Release arm64 和 `bash Docs/Performance/run.sh new test`。392 个用例，343 通过、47 跳过、2 失败（22 个失败断言，0 意外失败），255.287 秒。失败为 ReadingLibraryTests.testLibraryTitleFollowsScrolling、WaterfallLayoutTests.testRootTitlesAfterScrollingAndSwitchingTabs。基线在同系统也有这两个标题失败（见工作记录第 5 条），但各布局数值有差异，不能证明不存在新影响。未放宽原检查。以下是可复查的实际失败和跳过列表：

```text
ReadingLibraryTests.swift:1054: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertEqualWithAccuracy failed: ("73.66666666666666") is not equal to ("63.66666666666666") +/- ("1.0") - covers
ReadingLibraryTests.swift:1054: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertEqualWithAccuracy failed: ("73.66666666666666") is not equal to ("53.66666666666666") +/- ("1.0") - covers
ReadingLibraryTests.swift:1054: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertEqualWithAccuracy failed: ("73.66666666666666") is not equal to ("63.66666666666666") +/- ("1.0") - covers
ReadingLibraryTests.swift:1062: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertLessThan failed: ("108.0") is not less than ("108.0") - covers
ReadingLibraryTests.swift:1063: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertLessThan failed: ("17.0") is not less than ("17.0") - covers
ReadingLibraryTests.swift:1090: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertEqualWithAccuracy failed: ("34.0") is not equal to ("17.0") +/- ("1.0") - covers
ReadingLibraryTests.swift:1093: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertEqualWithAccuracy failed: ("406.66666666666663") is not equal to ("354.66666666666663") +/- ("1.0") - covers
ReadingLibraryTests.swift:1054: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertEqualWithAccuracy failed: ("73.66666666666666") is not equal to ("63.66666666666666") +/- ("1.0") - groups
ReadingLibraryTests.swift:1054: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertEqualWithAccuracy failed: ("73.66666666666666") is not equal to ("53.66666666666666") +/- ("1.0") - groups
ReadingLibraryTests.swift:1054: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertEqualWithAccuracy failed: ("73.66666666666666") is not equal to ("63.66666666666666") +/- ("1.0") - groups
ReadingLibraryTests.swift:1062: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertLessThan failed: ("108.0") is not less than ("108.0") - groups
ReadingLibraryTests.swift:1063: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertLessThan failed: ("17.0") is not less than ("17.0") - groups
ReadingLibraryTests.swift:1090: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertEqualWithAccuracy failed: ("34.0") is not equal to ("17.0") +/- ("1.0") - groups
ReadingLibraryTests.swift:1093: -[EhPandaTests.ReadingLibraryTests testLibraryTitleFollowsScrolling] : XCTAssertEqualWithAccuracy failed: ("228.66666666666666") is not equal to ("176.66666666666666") +/- ("1.0") - groups
WaterfallLayoutTests.swift:97: -[EhPandaTests.WaterfallLayoutTests testRootTitlesAfterScrollingAndSwitchingTabs] : XCTAssertEqual failed: ("false") is not equal to ("true") - popular waterfall
WaterfallLayoutTests.swift:123: -[EhPandaTests.WaterfallLayoutTests testRootTitlesAfterScrollingAndSwitchingTabs] : XCTAssertLessThan failed: ("108.0") is not less than ("108.0") - popular waterfall
WaterfallLayoutTests.swift:97: -[EhPandaTests.WaterfallLayoutTests testRootTitlesAfterScrollingAndSwitchingTabs] : XCTAssertEqual failed: ("false") is not equal to ("true") - history waterfall
WaterfallLayoutTests.swift:123: -[EhPandaTests.WaterfallLayoutTests testRootTitlesAfterScrollingAndSwitchingTabs] : XCTAssertLessThan failed: ("108.0") is not less than ("108.0") - history waterfall
WaterfallLayoutTests.swift:97: -[EhPandaTests.WaterfallLayoutTests testRootTitlesAfterScrollingAndSwitchingTabs] : XCTAssertEqual failed: ("false") is not equal to ("true") - popular covers
WaterfallLayoutTests.swift:123: -[EhPandaTests.WaterfallLayoutTests testRootTitlesAfterScrollingAndSwitchingTabs] : XCTAssertLessThan failed: ("108.0") is not less than ("108.0") - popular covers
WaterfallLayoutTests.swift:97: -[EhPandaTests.WaterfallLayoutTests testRootTitlesAfterScrollingAndSwitchingTabs] : XCTAssertEqual failed: ("false") is not equal to ("true") - popular detail
WaterfallLayoutTests.swift:123: -[EhPandaTests.WaterfallLayoutTests testRootTitlesAfterScrollingAndSwitchingTabs] : XCTAssertLessThan failed: ("108.0") is not less than ("108.0") - popular detail

NavigationLayoutSettingTests testIPadNativeTabPlacementAndSidebarCatalog
PerfAppEnvTests testBenchmark
PerfCleanupTests testBenchmark
PerfDatabaseTests testBenchmark
PerfDatabaseTests testHistoryBenchmark
PerfDatabaseTests testHistoryMountBenchmark
PerfDownloadsTests testBenchmark
PerfDownloadsTests testFreshManagerRecoversMissingPageSourcesBeforeResume
PerfDownloadsTests testInterruptedManifestAndOperationWithoutLibrarySubscriber
PerfDownloadsTests testItemObservationBenchmark
PerfDownloadsTests testItemSubscriptionLifecycle
PerfDownloadsTests testLibraryIndexBenchmark
PerfDownloadsTests testLibraryStartupBenchmark
PerfDownloadsTests testManifestBenchmark
PerfDownloadsTests testPublicationBenchmark
PerfDownloadsTests testReaderSnapshotBenchmark
PerfGridTests testBenchmark
PerfGridTests testUnchangedGridUpdateBenchmark
PerfIndexesTests testBenchmark
PerfLibraryTests testBenchmark
PerfLibraryTests testHomeLocalCoverBenchmark
PerfLibraryTests testHomeMountBenchmark
PerfLibraryTests testHomeProjectionBenchmark
PerfMigrationTests testBenchmark
PerfParserTests testBenchmark
PerfReaderCollectionTests testBenchmark
PerfReaderCollectionTests testLargePageBenchmark
PerfReaderCollectionTests testLocalLookaheadCost
PerfReaderCollectionTests testPacedPageBenchmark
PerfReaderCollectionTests testVerticalPagingAlternateCadence
PerfReaderCollectionTests testVerticalPagingShiftedTrace
PerfReaderCollectionTests testVerticalPagingStress
PerfReaderPixelsTests testBenchmark
PerfReaderPixelsTests testManagerBenchmark
PerfReadingTests testBenchmark
PerfReadingTests testDatabaseReadingBenchmark
PerfReadingTests testDownloadBadgeBenchmark
PerfReadingTests testDownloadSnapshotBenchmark
PerfReadingTests testMetadataBenchmark
PerfReadingTests testReadingBadgeBenchmark
PerfShelfTests testBenchmark
PerfShelfTests testShelfSnapshotBenchmark
PerfTagsTests testBenchmark
PerfTagsTests testLayoutBenchmark
PerfTagsTests testMenuScrollBenchmark
PerfTagsTests testRelayoutBenchmark
ReadingLibraryTests testLibraryResizingOnIPad
```
