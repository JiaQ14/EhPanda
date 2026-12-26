# 第十一组：同 ID 更新正确性与无内容变化的列表提交

2026-12-26 14:17 起，北京时间。对照 6bd2285d（181），Release，隔离模拟器、合成数据。优化是分支截至本轮的累计效果。实现及失效规则见 [Grid](Grid.md)。

## 复现和修复

第十组的偶发错误在原版也能复现。历史页同一本书的语言变化后，辅助功能标签仍是旧语言。全局 Gallery 相等只看 gid，SwiftUI 在把新内容送到 diffable 之前就可能判定相等。改用局部的内容快照，把行的稳定身份与展示内容分开，不改变模型的全局判等。仅此修复的中间版已通过两组复测；没有增加等待时间（每阶段最多 3 秒、每 20 ms 检查）。

在对应 Release xctestrun 上运行 `xcodebuild test-without-building -xctestrun <路径> -destination 'platform=iOS Simulator,id=<UUID>' -parallel-testing-enabled NO -test-iterations <次数> -test-repetition-relaunch-enabled NO -only-testing:EhPandaTests/PerfDatabaseTests/testHistoryGridReconfiguresSameIDWithNewLanguage`。基线测试直接填标签，未更换生产代码。P/F 是用例通过/失败；一次失败可包含多个断言，原版 4/6 次失败，分支上一版 10/10 次失败。

最终版另加 `-only-testing:EhPandaTests/PerfGridTests/testGridUpdatesKeepLatestActionsAndSameIDMetadata`，验证 80 项重排、去重、同 ID 内容和最新操作回调。iPhone 18 Pro 各 15 轮、iPad mini 各 5 轮，共 80 次用例均通过。

```text
181 26.5 手机 | PPFFFF | Executed 6 tests, with 8 failures (0 unexpected) in 25.309 (25.313) seconds
f06cb201 26.5 手机 | FFFFFFFFFF | Executed 10 tests, with 19 failures (0 unexpected) in 58.760 (58.769) seconds
中间版 26.5 手机 | PPPPPPPPPPPP | Executed 12 tests, with 0 failures (0 unexpected) in 1.345 (1.350) seconds
中间版 27.0 手机 | PPPPPPPPPPPP | Executed 12 tests, with 0 failures (0 unexpected) in 1.333 (1.339) seconds
本轮 26.5 手机 | PPPPPPPPPPPPPPPPPPPPPPPPPPPPPP | Executed 30 tests, with 0 failures (0 unexpected) in 3.026 (3.036) seconds
本轮 27.0 手机 | PPPPPPPPPPPPPPPPPPPPPPPPPPPPPP | Executed 30 tests, with 0 failures (0 unexpected) in 2.999 (3.009) seconds
本轮 26.5 平板 | PPPPPPPPPP | Executed 10 tests, with 0 failures (0 unexpected) in 1.343 (1.348) seconds
本轮 27.0 平板 | PPPPPPPPPP | Executed 10 tests, with 0 failures (0 unexpected) in 1.260 (1.265) seconds
```

两种系统的手机定向回归各 71 项，61 通过、10 个计时测试按默认设置跳过、0 失败。按 [README](README.md) 选择 PERF_SIM，分别执行：

```bash
bash Docs/Performance/run.sh new test PerfTagsTests PerfGridTests PerfShelfTests PerfDatabaseTests TagSuggestionEngineTests GalleryIdentityTests WaterfallLayoutTests/testPinchDensityUsesViewportWidthAndClampsToReadableColumns WaterfallLayoutTests/testPinchReflowKeepsAnchorAndClampsToContent WaterfallLayoutTests/testThumbnailInformationHeightIsStableAndContentDependent WaterfallLayoutTests/testCacheStatusUsesAStableWaterfallHeight WaterfallLayoutTests/testPlacesItemsInShortestColumnAndBreaksTiesToLeadingColumn WaterfallLayoutTests/testFullWidthItemStartsBelowEveryColumn WaterfallLayoutTests/testLargeLayoutStaysInsideBoundsWithoutOverlaps WaterfallLayoutTests/testEmptyLayoutHasNoContentHeight WaterfallLayoutTests/testInvalidGeometryReturnsEmptyLayout WaterfallLayoutTests/testIncrementalMeasuredHeightRelayoutMatchesFullCalculation WaterfallLayoutTests/testMeasuredHeightUpdatesKeepGalleryColumnsStable WaterfallLayoutTests/testSpatialQueryMatchesBruteForceAfterHeightChangesAndAppend WaterfallLayoutTests/testDiffableAppendSnapshotAfterLayoutItemsMatchesFullCalculation WaterfallLayoutTests/testDiffableReplacementSnapshotAfterLayoutItemsMatchesFullCalculation WaterfallLayoutTests/testDatasetClassifierRecognizesAppendWithinSameDataset WaterfallLayoutTests/testDatasetClassifierRejectsSharedPrefixAcrossDatasets WaterfallLayoutTests/testDatasetClassifierReplacesIdenticalItemsAfterFullReload WaterfallLayoutTests/testContentCommitGateDefersChangesUntilScrollingAndPendingCommitsFinish WaterfallLayoutTests/testRefreshStateMachineWaitsForCommittedContentAfterOperationCompletes WaterfallLayoutTests/testRefreshStateMachineWaitsForFastOperationGestureToEnd WaterfallLayoutTests/testRefreshStateMachineAcceptsContentBeforeOperationCompletes WaterfallLayoutTests/testRefreshStateMachineAcceptsCoalescedTerminalContentUpdate WaterfallLayoutTests/testRefreshStateMachineAcceptsCoalescedTerminalContentAfterOperationCompletes WaterfallLayoutTests/testRefreshWaitsWhenScrollEndsBeforeDeferredTerminalRevisionCommits WaterfallLayoutTests/testRefreshStateMachineRejectsDuplicateRefreshesAndCompletions WaterfallLayoutTests/testFavoritesPullToRefreshKeepsFirstRow
```

## 计时

iPhone 18 Pro iOS 27.0。用 UIHostingController 承载 GenericList，2,048 项无图片 URL 的纯封面，同一数组交替 loading/idle 16 次，强制布局，检查数量、首项实例和标签、滚动位置；预热一次，采样五次。非空、无待提交更新且展示参数不变时保留已有映射和内容，仍更新回调与翻页状态。共享数组可快速判定相同，不同存储最坏仍须逐项比较，额外字段如最近打开时间也可能带来多余重配。收益限于同步界面更新，不包括网络、图片或端到端启动。

先基线后分支。标签与菜单场景口径见 [第十组](Results-10.md)，可分别用 `bash Docs/Performance/run.sh base measure PerfGridTests` 和 `bash Docs/Performance/run.sh base measure PerfTagsTests`，再将 base 改为 new。下表只列选取的基准。带标签标准菜单首屏 4.14×，但带菜单的 12 次深跳为 0.85–0.95×，仍有回退，不能用首屏收益替代滑动体验。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 同一 2,048 项，切换加载状态 16 次 | 27.711 | 1.167 | 23.75× | 10240 |
| 共享译文估高 | 50.350 | 10.868 | 4.63× | 35869874 |
| 图片译文估高 | 110.135 | 11.070 | 9.95× | 36696832 |
| 独立译文估高 | 46.004 | 33.695 | 1.37× | 37225668 |
| 瀑布流首屏 180 | 79.505 | 40.651 | 1.96× | 用例断言 |
| 瀑布流移动 7 次 | 110.660 | 93.638 | 1.18× | 用例断言 |
| 详情首屏 180 | 42.197 | 28.755 | 1.47× | 用例断言 |
| 详情移动 7 次 | 181.273 | 175.647 | 1.03× | 用例断言 |
| 标准菜单无标签首屏 384 | 129.523 | 29.098 | 4.45× | 用例断言 |
| 标准菜单无标签移动 12 次 | 259.774 | 303.925 | 0.85× | 用例断言 |
| 标准菜单带标签首屏 384 | 135.437 | 32.691 | 4.14× | 用例断言 |
| 标准菜单带标签移动 12 次 | 319.317 | 335.743 | 0.95× | 用例断言 |
| 下载菜单及侧滑首屏 384 | 124.092 | 29.834 | 4.16× | 用例断言 |
| 下载菜单及侧滑移动 12 次 | 326.880 | 343.954 | 0.95× | 用例断言 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Grid pending n=2048 repeats=16 median_ms=27.710958383977413 samples_ms=[38.55099994689226, 27.21408335492015, 26.49195829872042, 27.710958383977413, 27.90329174604267] checksum=10240
EH_PERF TagHeight shared n=320 median_ms=50.350000034086406 checksum=35869874 samples_ms=[49.39891665708274, 50.350000034086406, 59.42979163955897, 48.539166687987745, 51.69779167044908]
EH_PERF TagHeight images n=320 median_ms=110.1350833196193 checksum=36696832 samples_ms=[99.18008325621486, 97.39066660404205, 126.74612493719906, 110.1350833196193, 113.72679169289768]
EH_PERF TagHeight distinct n=320 median_ms=46.00433330051601 checksum=37225668 samples_ms=[46.79775005206466, 46.135416720062494, 46.00433330051601, 45.431541628204286, 45.939625008031726]
EH_PERF TagList waterfall mount n=180 median_ms=79.50458326376975 samples_ms=[81.7962916335091, 74.30741668213159, 85.07266663946211, 76.19883329607546, 79.50458326376975]
EH_PERF TagList waterfall scroll n=180 median_ms=110.66037497948855 samples_ms=[113.6562917381525, 104.15254172403365, 110.66037497948855, 109.5705833286047, 117.86999995820224]
EH_PERF TagList detail mount n=180 median_ms=42.196791619062424 samples_ms=[43.10887504834682, 44.7951250243932, 39.742999942973256, 42.196791619062424, 39.0697083203122]
EH_PERF TagList detail scroll n=180 median_ms=181.27308343537152 samples_ms=[180.57112500537187, 200.88808331638575, 173.96554176229984, 183.44674992840737, 181.27308343537152]
EH_PERF TagMenu plain mount n=384 median_ms=129.52262500766665 samples_ms=[127.31699994765222, 131.76933338399976, 132.9714166931808, 126.77733332384378, 129.52262500766665] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=259.7742083016783 samples_ms=[259.7742083016783, 281.3740000128746, 231.46170831751078, 276.42320829909295, 236.01654160302132] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=135.43737505096942 samples_ms=[134.15612501557916, 136.90554164350033, 140.2732916176319, 132.11566663812846, 135.43737505096942] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=319.3171250168234 samples_ms=[325.16499992925674, 319.3171250168234, 316.97808334138244, 336.68820827733725, 318.8739166362211] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=124.09191660117358 samples_ms=[127.71733326371759, 123.9957083016634, 131.24391669407487, 124.09191660117358, 122.82091670203954] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=326.88037503976375 samples_ms=[326.95262506604195, 323.7450416199863, 353.50279172416776, 307.4339999584481, 326.88037503976375] deepest=[204, 204, 204, 204, 204]

EH_PERF Grid pending n=2048 repeats=16 median_ms=1.1668333318084478 samples_ms=[1.145916641689837, 1.227624947205186, 1.1668333318084478, 1.1159999994561076, 3.4188333665952086] checksum=10240
EH_PERF TagHeight shared n=320 median_ms=10.867750039324164 checksum=35869874 samples_ms=[11.206666706129909, 10.701374965719879, 10.632833349518478, 10.867750039324164, 18.072833423502743]
EH_PERF TagHeight images n=320 median_ms=11.06974994763732 checksum=36696832 samples_ms=[10.835374938324094, 11.007833294570446, 11.06974994763732, 11.172958300448954, 11.335416580550373]
EH_PERF TagHeight distinct n=320 median_ms=33.69545831810683 checksum=37225668 samples_ms=[34.94916670024395, 33.69545831810683, 30.907291686162353, 31.902999966405332, 36.684875027276576]
EH_PERF TagList waterfall mount n=180 median_ms=40.65091663505882 samples_ms=[40.65091663505882, 36.962624988518655, 38.15862501505762, 48.17654169164598, 45.23833328858018]
EH_PERF TagList waterfall scroll n=180 median_ms=93.63754163496196 samples_ms=[93.63754163496196, 89.14866670966148, 89.20787496026605, 131.91875000484288, 128.56662494596094]
EH_PERF TagList detail mount n=180 median_ms=28.754958300851285 samples_ms=[30.2700832253322, 28.754958300851285, 28.838458354584873, 26.308958302251995, 27.39391673821956]
EH_PERF TagList detail scroll n=180 median_ms=175.6473333807662 samples_ms=[192.73062492720783, 167.1076666098088, 175.6473333807662, 165.3466667048633, 183.90399997588247]
EH_PERF TagMenu plain mount n=384 median_ms=29.09816661849618 samples_ms=[35.2388332830742, 24.510083254426718, 31.59229166340083, 26.883666636422276, 29.09816661849618] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=303.9253333117813 samples_ms=[307.75604175869375, 269.2212082911283, 313.67437506560236, 277.51512499526143, 303.9253333117813] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=32.6913750031963 samples_ms=[35.3398333536461, 29.197625000961125, 29.23574997112155, 32.792250043712556, 32.6913750031963] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=335.7426250586286 samples_ms=[323.6110833240673, 355.7587916729972, 322.9462499730289, 335.7426250586286, 372.2151666879654] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=29.834208427928388 samples_ms=[38.07445825077593, 29.834208427928388, 29.51424999628216, 36.16416675504297, 28.561166720464826] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=343.9537916565314 samples_ms=[374.89091674797237, 385.5132916942239, 324.75091668311507, 309.30591665674, 343.9537916565314] deepest=[204, 204, 204, 204, 204]
```
</details>


再以相反顺序单跑 PerfGridTests（先分支后基线，表格仍按基线在前整理）。相同内容状态切换 27.88×，与第一组 23.75× 方向一致。前两行是此前的空间查询和页脚优化复核，不重复计入新增收益。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 12,000 项查可见区 4,096 次 | 15.238 | 5.998 | 2.54× | 196767784 |
| 12,000 项仅改页脚 128 次 | 27.904 | 0.136 | 205.15× | 57764992 |
| 2,048 项仅切换加载状态 16 次 | 30.397 | 1.090 | 27.88× | 10240 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Grid visible galleries=12000 iterations=4096 samples=7 median_ms=15.237927436828613 checksum=196767784
EH_PERF Grid footer galleries=12000 iterations=128 samples=7 median_ms=27.90391445159912 checksum=57764992
EH_PERF Grid pending n=2048 repeats=16 median_ms=30.397000024095178 samples_ms=[29.595333384349942, 29.757208307273686, 30.935833347029984, 32.21908339764923, 30.397000024095178] checksum=10240

EH_PERF Grid visible galleries=12000 iterations=4096 samples=7 median_ms=5.998015403747559 checksum=196767784
EH_PERF Grid footer galleries=12000 iterations=128 samples=7 median_ms=0.1360177993774414 checksum=57764992
EH_PERF Grid pending n=2048 repeats=16 median_ms=1.090124947950244 samples_ms=[1.090124947950244, 1.0962083470076323, 1.0152083123102784, 1.1107916943728924, 0.9773332858458161] checksum=10240
```
</details>
