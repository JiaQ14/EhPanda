# 第二十二组：暂停书的索引恢复与首页更新

**大混合库核对 102.69 → 81.18 ms（1.26×），每次重启少一次约 942 KB 的索引替换。暂停书的普通与原图链接都恢复，且不进入全库索引。** 但大混合库设置完成至最近下载显示机会 252.46 → 269.05 ms，慢约 17 ms。保留减少磁盘写入的改动，下一轮针对首页重复求值实测。

## 试验设计

- 测量 [第二十一组](Results-21.md) 之后的两个提交：A = `a23a51e8`，B = `e1cabdfe`。A 已有强制恢复未完成书的修复。两版都用 B 的相同探针和运行脚本。环境仍是 iPhone 18 Pro / iOS 27.0 模拟器，Xcode 27.3，arm64 Release，离线新进程，文件系统缓存可能已热。使用[第二十组](Results-20.md#范围)的大小两档合成数据，独立目录，未使用个人数据或实际下载服务。两版在同一机器上先 A 再 B，不是交错测试；构建与计时不同时进行。
- 每版按顺序测三组：partial（v2 混合库）、downloads（v2 全部完成）、partial-upgrade（v1 混合库）。每组各规模先独立进程造库，再启动 8 次。共 96 个启动样本，其中 12 个首次启动不纳入表格；另有 12 个造库进程不计入。表格按同次调用相减，再取中位数；时间单位 ms，A/B 用未取整值。各组完整数据见 [CSV](Launch/Results-22.csv)。
- 混合库让末尾 1/8 的书处于手动暂停：小库 16 本中 2 本缺第 8 页，大库 256 本中 32 本缺第 48 页。每本对应的单书清单保留该页的普通/原图两个不同的 `example.invalid` 直链，全库索引不保留。禁止自动恢复。真实启动中检查首份状态没有链接、首次核对之后每本暂停书和页号对应的双链接均正确、状态仍为手动暂停，且磁盘索引不包含链接；检查首末 ID、总数、横条前十二本和首图成功。额外的整库落盘校验在计时和内存峰值采样后，进程退出前执行。
- `indexWrites` 只数首次核对结束前进入 `writeLibraryIndexNow` 的次数，非文件系统写入总数；`writeStart`、`writeEnd` 含索引投影、编码、原子写入和属性刷新。`secondState` 是 CacheReducer 第二次接收整库状态的时刻，晚于后台扫描结束不代表这段都是 I/O。各 `body` 计数为两个 HomeShelf 及其 ShelfBook 的 SwiftUI 求值次数，不是实际绘制帧数；统计到整个启动探针结束，快慢版采样时间可能不同。

## 改动和成本

1. 当前版 JSON 在 Decodable 包装内读取版本，直接使用同一 Decoder 解码目录，避免先解完整个数据的头部再传一次同样的字节。仅遇到 v1 重新按 Unix 秒解码，不支持的版本及解码错误仍回退；保留文件大小、链接、原子替换等边界。多维护一个版本分派器，不更改磁盘格式。
2. A 中仅因暂停书恢复清单中的两个直链，即使最终持久化的值与原来相同，仍会重写整个索引。B 复用与写盘一致的脱敏投影，**不取消目录检查、暂停书清单恢复、发布、用户手动刷新或逐页清单检查点**。只有有效的原索引仍在、目录数量未变化、逐项复用或重扫后的指纹及磁盘字段一致才允许省写。对活动状态、增删、改名、替换、异常输入、v1 转换、原索引被清理继续保守写入。
3. Gallery 的普通相等只比较 gid。把 GenericList 内的内容比较提到 Gallery 复用，另检查标题、链接、标签、日期等，避免同 ID 修改漏写。未更改导航、Hashable 和列表原有语义。成本是在重读的相同指纹项上比较内容及页映射，最坏与重扫书的页数和标签数相关；一旦已知要写，后续不再比较。暂不推断文件时间和大小完全相同的原地修改。

## 混合书库

两个混合组略去首次启动后均已是 v2，合并后每版每规模 14 个正式样本。两批分别看：大库 partial 的核对 102.42 → 82.35 ms，partial-upgrade 的后七次 103.00 → 80.84 ms。首次 v1 升级不是常态：A/B 大库各一次为 376.79 / 382.64 ms，小库为 21.70 / 23.86 ms。两版首次均全量核对并写一次，且文件版本切到 2。后续各次均只重扫 2 或 32 本暂停书，B 全部无需再写索引。A 的大库 partial 组内写索引中位 21.41 ms，和节省的核对时间相符。恢复来源断言只覆盖合成输入，不代表保证远端 URL 永不过期。

| 指标 | 小库 A | 小库 B | 倍数 | 大库 A | 大库 B | 倍数 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 进程到下载第一本封面成功后第二次回调 | 1906.17 | 1930.08 | 0.99× | 1954.79 | 1996.25 | 0.98× |
| 设置完成至下载显示机会 | 202.27 | 203.71 | 0.99× | 252.46 | 269.05 | 0.94× |
| 设置完成至首份下载状态 | 61.43 | 60.11 | 1.02× | 101.65 | 102.19 | 0.99× |
| 索引读取和解码 | 5.51 | 5.39 | 1.02× | 25.16 | 23.41 | 1.08× |
| 索引读取至内存就绪 | 5.90 | 5.77 | 1.02× | 28.66 | 26.94 | 1.06× |
| 下载首状态至横条出现 | 30.43 | 30.80 | 0.99× | 32.37 | 33.34 | 0.97× |
| 横条出现至首本封面成功 | 83.25 | 84.56 | 0.98× | 50.93 | 101.98 | 0.50× |
| 首次目录核对 | 6.97 | 5.92 | 1.18× | 102.69 | 81.18 | 1.26× |
| 设置完成至首次核对完成 | 68.74 | 66.18 | 1.04× | 203.69 | 183.50 | 1.11× |
| 最大回调间隔 | 201.59 | 245.47 | 0.82× | 190.43 | 191.24 | 1.00× |
| 进程峰值 MiB | 324.17 | 323.71 |  | 346.85 | 342.13 |  |
| 重扫目录数（本） | 2.00 | 2.00 |  | 32.00 | 32.00 |  |
| 收到整库状态次数 | 2.00 | 2.00 |  | 2.00 | 2.00 |  |
| 写入索引次数 | 1.00 | 0.00 |  | 1.00 | 0.00 |  |
| 最近下载横条 body | 5.00 | 5.00 |  | 5.00 | 5.00 |  |
| 最近下载卡片 body | 60.00 | 60.00 |  | 48.00 | 48.00 |  |
| 继续阅读横条 body | 11.00 | 11.00 |  | 11.00 | 11.00 |  |
| 继续阅读卡片 body | 132.00 | 132.00 |  | 120.00 | 120.00 |  |
| 进程探针 | 1309.27 | 1331.97 | 0.98× | 1305.78 | 1332.04 | 0.98× |
| 封面相对探针 | 598.68 | 598.96 | 1.00× | 653.52 | 671.84 | 0.97× |
| 核对结束到再次交付 | 92.86 | 90.88 | 1.02× | 42.09 | 45.97 | 0.92× |
| 首图成功到显示机会 | 30.89 | 27.48 | 1.12× | 67.53 | 31.88 | 2.12× |

**首页仍有负收益。** 大库在 A 的 14 次中，没有一次第二次整库状态先于首图成功；B 中变为 10 次。B 的首图成功晚了，但从成功到第二个显示回调的等待缩短。就算扣掉启动至 App 探针约 26 ms 的批间变化，仍慢约 18 ms；不能用一次 IO 的成功解释全部 UI 变化。小库最大回调间隔也出现波动。第二次发布不可盲删：这一轮它实际承载了 2/32 本的普通及原图链接，而显示的十二本书没有变化。下轮应隔离卡片无变化时的重算，不能跳过来源恢复、首页手势、进度与下载标记更新。

## 全部完成

A/B 每版每规模 7 个正式样本。均零重扫、零索引写入、两个整库状态。注意大库首次核对结束与 Reducer 第二次获得整库状态相隔中位 95.52 / 91.26 ms；即便单纯目录检查只要约 25 ms，也不能忽略排队与界面开销。继续阅读/最近下载两条横栏在此期间共约 14 次 body 求值，且两条横栏之间没有重合 ID。

| 指标 | 小库 A | 小库 B | 倍数 | 大库 A | 大库 B | 倍数 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 进程到下载第一本封面成功后第二次回调 | 1880.40 | 1898.75 | 0.99× | 1949.87 | 1995.72 | 0.98× |
| 设置完成至下载显示机会 | 180.87 | 176.59 | 1.02× | 253.36 | 260.83 | 0.97× |
| 设置完成至首份下载状态 | 57.37 | 56.31 | 1.02× | 101.50 | 101.63 | 1.00× |
| 索引读取和解码 | 5.45 | 5.53 | 0.99× | 25.10 | 23.32 | 1.08× |
| 索引读取至内存就绪 | 5.84 | 5.91 | 0.99× | 28.60 | 26.78 | 1.07× |
| 下载首状态至横条出现 | 26.51 | 27.30 | 0.97× | 30.43 | 29.72 | 1.02× |
| 横条出现至首本封面成功 | 72.40 | 71.27 | 1.02× | 93.50 | 90.99 | 1.03× |
| 首次目录核对 | 2.96 | 2.89 | 1.02× | 25.83 | 25.38 | 1.02× |
| 设置完成至首次核对完成 | 60.50 | 59.36 | 1.02× | 127.13 | 127.00 | 1.00× |
| 最大回调间隔 | 242.41 | 244.14 | 0.99× | 190.24 | 200.95 | 0.95× |
| 进程峰值 MiB | 323.86 | 323.48 |  | 337.28 | 337.11 |  |
| 重扫目录数（本） | 0.00 | 0.00 |  | 0.00 | 0.00 |  |
| 收到整库状态次数 | 2.00 | 2.00 |  | 2.00 | 2.00 |  |
| 写入索引次数 | 0.00 | 0.00 |  | 0.00 | 0.00 |  |
| 最近下载横条 body | 4.00 | 4.00 |  | 4.00 | 4.00 |  |
| 最近下载卡片 body | 48.00 | 48.00 |  | 48.00 | 48.00 |  |
| 继续阅读横条 body | 10.00 | 10.00 |  | 10.00 | 10.00 |  |
| 继续阅读卡片 body | 120.00 | 120.00 |  | 120.00 | 120.00 |  |

## 与 181 对照

仅比较全完成场景。取[第二十组](Launch/Results-20.csv)的 14 个 `6bd2285d` 正式样本与 B 的 7 个，加入了轻量 body 计数等探针，不同批次。不能由此推断局部 157× 等于整个 App 的加速，实际大库进程至首封有显示机会为约 1.39×。这是合成首页的两个横栏、离线新进程到第二个显示回调，不是整屏绘制或交互完成。

| 指标 | 小库 181 | 小库 B | 倍数 | 大库 181 | 大库 B | 倍数 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 进程到下载第一本封面成功后第二次回调 | 1908.04 | 1898.75 | 1.00× | 2782.97 | 1995.72 | 1.39× |
| 设置完成至下载显示机会 | 189.18 | 176.59 | 1.07× | 1024.93 | 260.83 | 3.93× |
| 设置完成至首份下载状态 | 67.48 | 56.31 | 1.20× | 806.07 | 101.63 | 7.93× |
| 索引读取至内存就绪 | 17.49 | 5.91 | 2.96× | 736.48 | 26.78 | 27.50× |
| 首次目录核对 | 79.08 | 2.89 | 27.33× | 3989.79 | 25.38 | 157.18× |
| 设置完成至首次核对完成 | 147.19 | 59.36 | 2.48× | 4791.64 | 127.00 | 37.73× |
| 进程峰值 MiB | 326.31 | 323.48 |  | 607.36 | 337.11 |  |

## 补充微测

用同一测试文件的索引微测，A 之前 `67b588c3` 与 B 的宿主测试分属两轮，非交错，也不含目录核对或首页。512 × 96 页读 67.62 → 67.35 ms，没有明确改善；写 51.85 → 56.82 ms，反而更慢。这项微测直接调 Store.save，不经过本轮跳过重写的 manager 逻辑，不能将次数减少误写为编码器变快。保留具体读写样本供复核。

<details><summary>两轮索引微测（旧、新）</summary>

```text
EH_PERF LibraryIndex load books=24 pages=32 median_ms=1.5950202941894531 samples_ms=[1.6260147094726562, 1.56402587890625, 1.6230344772338867, 1.5949010848999023, 1.6189813613891602, 1.582026481628418, 1.5950202941894531] checksum=65015
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.5490055084228516 samples_ms=[1.679062843322754, 1.5530586242675781, 1.5429258346557617, 1.522064208984375, 1.5499591827392578, 1.5360116958618164, 1.5490055084228516] checksum=65015
EH_PERF LibraryIndex load books=512 pages=96 median_ms=67.61801242828369 samples_ms=[68.03202629089355, 67.61801242828369, 66.51890277862549, 67.66903400421143, 67.61801242828369, 67.10708141326904, 68.09306144714355] checksum=3289203
EH_PERF LibraryIndex save books=512 pages=96 median_ms=51.85103416442871 samples_ms=[52.363038063049316, 51.85103416442871, 51.92410945892334, 52.091002464294434, 50.86195468902588, 51.47290229797363, 51.70702934265137] checksum=3289203
EH_PERF LibraryIndex load books=24 pages=32 median_ms=1.5130043029785156 samples_ms=[1.5920400619506836, 1.5130043029785156, 1.4400482177734375, 1.5560388565063477, 1.5619993209838867, 1.425027847290039, 1.4330148696899414] checksum=65015
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.4969110488891602 samples_ms=[1.546025276184082, 1.5870332717895508, 1.453995704650879, 1.4899969100952148, 1.5610456466674805, 1.4969110488891602, 1.4499425888061523] checksum=65015
EH_PERF LibraryIndex load books=512 pages=96 median_ms=67.3450231552124 samples_ms=[67.49403476715088, 67.04199314117432, 66.7799711227417, 68.55499744415283, 66.37704372406006, 67.3450231552124, 67.99089908599854] checksum=3289203
EH_PERF LibraryIndex save books=512 pages=96 median_ms=56.82110786437988 samples_ms=[57.37292766571045, 60.19902229309082, 60.292959213256836, 56.355953216552734, 56.32591247558594, 56.11896514892578, 56.82110786437988] checksum=3289203
```

</details>

## 验证与复现

- B 在 iOS 27.0 与 26.5 两台专用 iPhone 模拟器分别执行 98 项，87 通过、11 项按开关跳过、0 失败。另在两系统各单独运行 `new restart` 1/1 通过，在 27.0 单独跑下载测量 9/9 通过。覆盖同 ID 不同标题、页身份变化、活动与恢复标记、指纹变化、直链脱敏、旧版/畸形/过大/链接与索引删除后重建、手改目录、阅读和生命周期。恢复测试在真实队列准备后检查索引文件身份未变化，随后暂停并检查清单和全库索引，不实际联网。
- 按[总说明](README.md#复现)设置 PERF_ROOT、PERF_SIM，先使用空测试宿主；启动对照另用[启动专用模拟器](Results-13.md#复现)。基准不和构建并行。脚本归档指定版本的源码，不修改工作区。使用该轮脚本对两版同样注入探针。

```bash
bash Docs/Performance/run.sh new restart
bash Docs/Performance/run.sh new test PerfDownloadsTests GalleryCacheLibraryIndexTests JHenTaiCacheImporterTests DownloadGroupTests DownloadGroupPresentationTests GalleryCacheActivityUnitProgressTests PerfShelfTests ReadingLibraryTests/testDetailDownloadButtonKeepsItsSizeThroughStatusChanges ReadingLibraryTests/testReaderOwnershipAndQueueSurviveTwentySwitches ReadingLibraryTests/testSmartGroupRulesAndManualMembershipAreIndependent ReadingLibraryTests/testThousandBookIndexAndTenThousandRecordSearch ReadingLibraryTests/testSwitchingBooksCancelsEachCacheSubscription ReadingLibraryTests/testReorderWhileDownloadsStartOrFinish ReadingLibraryTests/testManualPauseAndNetworkPolicySurviveRestart ReadingLibraryTests/testInspectionReportsWithoutEditingUserFiles ReadingLibraryTests/testBookNeighborsRespectGroupOrderAndExcludeTasks ReadingLibraryTests/testLibraryAggregationAndRecentCutoff ReadingLibraryTests/testLibrarySeparatesTasksAndFiltersStatusBeforeSorting ReadingLibraryTests/testDeletingDownloadsClosesOnlyTheMatchingDetail ReadingLibraryTests/testLibraryReconcilesMissingPagesAndCoverOnlyLayout ReadingLibraryTests/testLegacyGroupsAndCoverMoves ReadingReloadStateTests ReadingImageRetryRouteTests ReadingPageIndexMapperTests ReadingImageLoadRequestGateTests PerfDatabaseTests/testGalleryListSnapshotSeparatesContentFromIdentity PerfDatabaseTests/testSnapshotDiffAndDeferredSearch PerfDatabaseTests/testHistoryGridReconfiguresSameIDWithNewLanguage PerfLibraryTests/testHomeDownloadsRespectDuplicateOrderMetadataAndLimits
bash Docs/Performance/run.sh new measure PerfDownloadsTests
```

```bash
export EH_DOWNLOADS=1
ruby Docs/Performance/Launch/build.rb a23a51e8
ruby Docs/Performance/Launch/build.rb e1cabdfe
for rev in a23a51e8 e1cabdfe; do
  EH_PARTIAL_INDEX=1 ruby Docs/Performance/Launch/run.rb "$rev" 7
  ruby Docs/Performance/Launch/run.rb "$rev" 7
  EH_PARTIAL_INDEX=1 EH_LEGACY_INDEX=1 ruby Docs/Performance/Launch/run.rb "$rev" 7
done
ruby Docs/Performance/Launch/summary.rb Docs/Performance/Launch/Results-22.csv
```
