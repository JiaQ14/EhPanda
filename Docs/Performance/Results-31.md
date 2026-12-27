# 第三十一组：下载完成时更新封面角标

**60 张纯封面挂载、已有 4,096 本下载时，增删其中一本，分支本轮前后 1.79–2.01×；增删未挂载的一本 2.67–2.98×。** 相对 181 分别是 1.76–1.84×、2.38–2.63×。按手机第一次测量，16 次修改一本合计从 16.307 到 8.124 ms，每次少约 0.51 ms。其他不显示页数的封面收益更小，所有封面同时变化时不保证更快。这不是完整列表的更新耗时，更不是下载速度或整体十倍。

## 实际路径和取舍

- `CacheReducer.State.items` 生成状态为 completed、页数有效且文件条数符合的 ID 集合。只有完成集合变化才替换；TabBarView 的 onChange（含首次）将其交给 ReadingLibrary.shared.updateDownloads。相同集合仍会被过滤。**不是每下载一页都会重绘角标**。适用场景是首次列表、完成、删除、外部更改后重新核对等，还有同时打开多窗口。
- 原来每个 `GalleryProgressOverlay` 同时读全局下载集合和单书阅读记录。即使新增的是另一本书，也会为所有已挂载角标重读进度、重建条件视图。纯封面下还要格式化页数。其他页面如书架、排行榜和历史的角标默认没有页数，未读且未下载时本来就是空的，不能只测显示页数的情况。
- **未采用全量对称差**。按 [第 28 组](Results-28.md) 的做法逐本通知需要先知道变化键；这里上游给的是两个集合，不是单条编辑。即便总数只变 1，也不能假设其余成员没变。量了直接 symmetricDifference 的成本，不等于所有差分算法的下限。无订阅也会付出时间和分配；批量更新需处理大量键的通知。没有为下载引入第二份索引、弱引用表或阈值。
- **方案 A（both，未保留）**：集合与阅读记录都由外层读取，给显式 Equatable 子视图传入 downloaded、showPageCount、pageCount、status、fraction。无关更新仍会重读阅读状态及计算进度。60 个挂载、4,096 本时，纯封面中改一本相对改前 1.44–1.79×；但不展示页数时只剩 1.01–1.06×，纯封面全部更新有低至 0.84× 的样本。
- **方案 B（split，保留）**：让外层只观察下载集合并传递单书标记。内部小视图输入为 id、页数、是否显示页数及下载标记，自己读取单书阅读记录。SwiftUI 可以跳过输入没变的子树。即使标记没变，单书翻页也有自己的依赖关系。只读原集合和记录，不手写相等判定、不缓存已格式化文本，不改变本地化、滚动命中、无障碍或存储。仍有 O(挂载数) 次外层查表，额外一个视图层级；全量导入、同时删除大量书、首建和单书场景不保证收益。未针对特定机型调阈值。

## 测量

[原始样本 CSV](Results-31.csv)；Xcode 27.3，arm64 Release，可测试，iPhone 18 Pro 27.0 / iPad mini A17 Pro 26.5 隔离模拟器，串行。每次会话运行下载像素测试及两个基准。基线 181（6bd2285d）与本轮前（b4256c7f，产品为 7338759f）各机一次，方案 A 与 B 各机两次。顺序 181 手机/平板，改前平板/手机，A 手机/平板/平板/手机，B 平板/手机/手机/平板。改前产物先构建完再编辑工作树，全程 test-without-building。省略前期没有无页数及差集用例的探索版。每个表格单元为多次计时的**总毫秒中位数**；末两列是同机旧值除以每轮新值的范围，按未取整值计算。不同会话有系统噪声，特别是单角标和全部真实变化的情况。

`PerfReadingTests.testDownloadBadgeBenchmark` 在真实 UIWindow 和 UIHostingController 中挂载生产角标，四列，合成书每本 120 页、未读；n 是挂载数，books 是预置的其他已下载书数。visible 只加/删第一本，outside 加/删一本不在视图中的书，all 同一批次改全部挂载项；每轮交替更新 16 次，每次强制 host 布局，核对集合计数和恢复状态。预热 1，正式 5。DownloadBadge 显示页数，DownloadMark 不显示页数。**不含**窗口首建、封面解码、从文件计算完成集、网络和等待显示帧；不代表可见帧率。实际 SwiftUI 也可以合并连续通知。

### 显示结果（方案 B）

| 状态 | 手机 181 | 改前 | B1 | B2 | 平板 181 | 改前 | B1 | B2 | 181/B | 改前/B |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| DownloadBadge visible n=1 books=256 | 1.617 | 1.730 | 1.649 | 1.643 | 2.435 | 2.223 | 2.330 | 2.230 | 0.98–1.09× | 0.95–1.05× |
| DownloadBadge outside n=1 books=256 | 0.353 | 0.415 | 0.216 | 0.213 | 0.975 | 0.435 | 0.270 | 0.266 | 1.63–3.67× | 1.61–1.95× |
| DownloadBadge all n=1 books=256 | 1.616 | 1.741 | 1.592 | 1.585 | 2.526 | 2.249 | 2.218 | 2.234 | 1.02–1.14× | 1.01–1.10× |
| DownloadBadge visible n=12 books=256 | 3.995 | 4.562 | 2.819 | 2.879 | 4.874 | 5.266 | 3.567 | 3.505 | 1.37–1.42× | 1.48–1.62× |
| DownloadBadge outside n=12 books=256 | 2.165 | 2.540 | 0.859 | 0.856 | 2.193 | 2.393 | 0.933 | 0.917 | 2.35–2.53× | 2.57–2.97× |
| DownloadBadge all n=12 books=256 | 12.929 | 14.479 | 13.820 | 14.101 | 21.015 | 19.427 | 18.558 | 18.290 | 0.92–1.15× | 1.03–1.06× |
| DownloadBadge visible n=60 books=256 | 13.130 | 15.461 | 7.719 | 7.785 | 15.510 | 16.534 | 8.780 | 8.067 | 1.69–1.92× | 1.88–2.05× |
| DownloadBadge outside n=60 books=256 | 9.540 | 11.126 | 3.684 | 3.848 | 9.959 | 11.369 | 3.872 | 3.767 | 2.48–2.64× | 2.89–3.02× |
| DownloadBadge all n=60 books=256 | 61.957 | 69.117 | 71.370 | 74.320 | 100.250 | 96.770 | 102.071 | 90.376 | 0.83–1.11× | 0.93–1.07× |
| DownloadBadge visible n=60 books=4096 | 14.381 | 16.307 | 8.124 | 8.187 | 15.099 | 15.200 | 8.203 | 8.481 | 1.76–1.84× | 1.79–2.01× |
| DownloadBadge outside n=60 books=4096 | 9.785 | 11.899 | 3.988 | 4.107 | 10.023 | 10.510 | 3.939 | 3.813 | 2.38–2.63× | 2.67–2.98× |
| DownloadBadge all n=60 books=4096 | 62.726 | 70.213 | 71.522 | 73.902 | 92.433 | 96.403 | 97.121 | 90.175 | 0.85–1.03× | 0.95–1.07× |
| DownloadMark visible n=12 books=256 | 2.223 | 2.329 | 2.125 | 2.106 | 2.163 | 2.373 | 2.086 | 2.094 | 1.03–1.06× | 1.10–1.14× |
| DownloadMark outside n=12 books=256 | 0.697 | 0.923 | 0.625 | 0.622 | 0.734 | 0.908 | 0.626 | 0.595 | 1.12–1.24× | 1.45–1.53× |
| DownloadMark all n=12 books=256 | 12.567 | 12.237 | 12.037 | 12.185 | 12.145 | 13.707 | 12.918 | 13.517 | 0.90–1.04× | 1.00–1.06× |
| DownloadMark visible n=60 books=4096 | 4.696 | 5.855 | 4.288 | 4.476 | 4.967 | 5.608 | 4.288 | 4.365 | 1.05–1.16× | 1.28–1.37× |
| DownloadMark outside n=60 books=4096 | 2.882 | 4.098 | 2.588 | 2.610 | 3.020 | 3.968 | 2.440 | 2.433 | 1.10–1.24× | 1.57–1.63× |
| DownloadMark all n=60 books=4096 | 55.664 | 63.974 | 59.917 | 60.893 | 60.799 | 67.819 | 65.229 | 58.241 | 0.91–1.04× | 1.04–1.16× |

只挂一项时 visible 和 all 等价，用作自对照。平板 181 的 outside 单角标结果不稳定，之前未加无页数对照的试跑为 0.406 ms，正式为 0.975 ms，不采用这一行宣称最大加速。所有 60 张同时从空变为有下载标记再移除时，纯封面的 4,096 本场景相对本轮前只有 0.95–1.07×，相对 181 为 0.85–1.03×。标记确实变了，不能跳过更新。只挂载 12 张、标记不显示页数且改一本时，相对原版 181 仅 1.03–1.06×。

### 不挂界面

独立 ReadingLibrary(file: nil)，仅传入预构造集合，64 次交替交换，预热 1、正式 7。one 是增删一个；loadClear 是空集到完整快照再清空；replace 是相同数量无交集；equal 为另建但成员相同。DownloadSet 包括 updateDownloads 和累计计数，DownloadDelta 只计算建议方案需要的差集并累计计数，**没有包含**任何真实发布和逐个通知。集合比较不同数量可直接退出，相同成员不同储存则需核对。4,096 本改一本，独立差集约 0.25–0.28 ms/次（B），已超过不少只有 12 个角标的整次更新。无需界面时直接替换约 0.004–0.005 ms/**64 次**，无理由一律强制差分。并未测算差集在上游已有增删列表时的成本。

| 状态 | 手机 181 | 改前 | B1 | B2 | 平板 181 | 改前 | B1 | B2 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| DownloadSet one n=0 steps=64 | 0.004 | 0.004 | 0.004 | 0.005 | 0.005 | 0.005 | 0.005 | 0.005 |
| DownloadSet one n=256 steps=64 | 0.004 | 0.004 | 0.004 | 0.005 | 0.005 | 0.005 | 0.004 | 0.005 |
| DownloadSet loadClear n=256 steps=64 | 0.004 | 0.005 | 0.005 | 0.005 | 0.005 | 0.005 | 0.005 | 0.005 |
| DownloadSet replace n=256 steps=64 | 0.007 | 0.007 | 0.008 | 0.008 | 0.008 | 0.006 | 0.007 | 0.006 |
| DownloadSet equal n=256 steps=64 | 0.128 | 0.150 | 0.146 | 0.147 | 0.142 | 0.139 | 0.137 | 0.144 |
| DownloadDelta one n=256 steps=64 | 0.935 | 0.914 | 0.993 | 0.908 | 1.099 | 1.027 | 0.993 | 1.082 |
| DownloadDelta loadClear n=256 steps=64 | 0.541 | 0.584 | 0.538 | 0.535 | 0.635 | 0.604 | 0.614 | 0.586 |
| DownloadDelta replace n=256 steps=64 | 1.231 | 1.236 | 1.270 | 1.327 | 1.411 | 1.407 | 1.426 | 1.600 |
| DownloadSet one n=4096 steps=64 | 0.004 | 0.004 | 0.004 | 0.004 | 0.004 | 0.004 | 0.005 | 0.004 |
| DownloadSet loadClear n=4096 steps=64 | 0.004 | 0.005 | 0.005 | 0.005 | 0.005 | 0.005 | 0.005 | 0.005 |
| DownloadSet replace n=4096 steps=64 | 0.007 | 0.006 | 0.007 | 0.008 | 0.006 | 0.006 | 0.007 | 0.008 |
| DownloadSet equal n=4096 steps=64 | 2.400 | 2.648 | 2.637 | 2.736 | 2.400 | 2.438 | 2.442 | 2.393 |
| DownloadDelta one n=4096 steps=64 | 14.268 | 16.386 | 16.108 | 15.782 | 18.141 | 18.038 | 17.900 | 17.449 |
| DownloadDelta loadClear n=4096 steps=64 | 9.059 | 9.471 | 9.607 | 9.406 | 10.883 | 10.640 | 10.538 | 10.563 |
| DownloadDelta replace n=4096 steps=64 | 19.209 | 20.050 | 20.074 | 20.442 | 22.371 | 23.299 | 22.966 | 21.447 |

### 验证与复现

- `testDownloadBadgesTrackReplacementAndDuplicateCovers` 将三张真实角标放入白底窗口，第一和第三为同一本，第二本不同。实际截取中央区域像素，核对空、增加第一本、同数量替换成第二本、增加无关项、两本皆有及清空。每轮恢复之前的共享集合与窗口；不用真实阅读记录。共 12 个会话，三项均通过，所有 396 行的计时中位和跨版本计数校验一致。此测试核对胶囊是否存在，不比较每个字形，未测真实下载与多个屏幕呈现时机。
- 保留版 `1c309a6b`，iPhone 27.0 定向 49 通过、iPad 26.5 定向 50 通过，均 12 个计时项按开关跳过、0 失败。覆盖阅读状态、记录重载、书架图像替换、继续阅读、无痕、分组、文件边界、场景、平板三种书库样式缩放。没有变更下载状态来源、通知频率和缓存策略。
- 参照 [README](README.md) 建两版，基线仅拷贝测试。下面命令可复测同一基准（measure 同时执行其余阅读计时）。只跑本组时，可从 measure 生成的 Metrics.xctestrun 以 test-without-building 选择三个 testDownload 开头的测试，不同时跑其他计时。对比前一版可从 b4256c7f 单独取快照并仅同步本次 PerfReadingTests.swift，不使用 PERF_BASELINE。CSV 中 baseline/prior/both/split 分别对应 181、改前、A 和 B；t1…t7 单位 ms，不足 7 个样本则末两格留空。未保留 A 的生产实现。

```bash
bash Docs/Performance/run.sh base measure PerfReadingTests
bash Docs/Performance/run.sh new measure PerfReadingTests
bash Docs/Performance/run.sh new test PerfReadingTests ReadingLibraryTests/testProgressUpgradeBookmarksAndHistoryClearSurviveReload ReadingLibraryTests/testReaderEntryImmediatelyPublishesOneBookAcrossWindows ReadingLibraryTests/testContinueReadingSelectionRestoresTabBar ReadingLibraryTests/testHomeShelfDeduplicatesBeforeLimitingAndKeepsOrder ReadingLibraryTests/testLegacyProgressNeedsVisibleHistoryAndNeverOverridesMetadata ReadingLibraryTests/testResumeFinishRestartAndManualStatusKeepBookmarks ReadingLibraryTests/testReaderOwnershipAndQueueSurviveTwentySwitches ReadingLibraryTests/testSmartGroupRulesAndManualMembershipAreIndependent ReadingLibraryTests/testLibraryAggregationAndRecentCutoff ReadingLibraryTests/testBookNeighborsRespectGroupOrderAndExcludeTasks ReadingLibraryTests/testSwitchingBooksCancelsEachCacheSubscription ReadingLibraryTests/testLibrarySeparatesTasksAndFiltersStatusBeforeSorting ReadingLibraryTests/testThousandBookIndexAndTenThousandRecordSearch PerfLibraryTests ReadingPageIndexMapperTests ReadingReloadStateTests SceneRegressionTests PerfShelfTests PerfDownloadsTests/testSinglePageLookupAndDirectoryLinkBoundary
# iPad:
bash Docs/Performance/run.sh new test ReadingLibraryTests/testLibraryResizingOnIPad
```

下一步：用完整混合卡片查翻页和收尾同时触发的帧耗时，以及在多窗口间推动同一本书的进度。没有证据表明需要引入集合差分或复制完整下载索引。
