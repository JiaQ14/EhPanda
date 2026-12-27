# 第二十一组：下载索引重启复用和旧版升级

**新进程读取未变动的完整书库，不再因日期精度损失重扫。** 大库首次目录核对 332 → 26 ms（13.00×），峰值少约 22 MiB；但相对上次优化，大库首页首本下载封面有显示机会反而晚约 37 ms。与 181 的跨批对照仍快约 1.42×，并不是整体提速十倍。

## 改动和代价

- [第二十组](Results-20.md)定位到索引中把日期转换为 Unix 秒会丢失最低一位。提交 `67b588c3` 在 GalleryCacheLibraryIndexStore 只升级**可重建的库索引**：v2 按 Date 自身 2001 参考秒数读写；先读同一份 Data 的版本号，v1 仍按 1970 秒数读。没有放宽时间精度、按毫秒取整或跳过枚举。保持原文件名，使新旧版不会各用不同的过期副本。降级时旧版拒绝未知版本，需从实际目录重建。用户下载清单的 ISO 8601 格式、Core Data、下载文件均不迁移。
- 首份状态可先显示旧条目；把 v1 已加载 ID 放进待复核集合，首次成功核对后只保留忙碌项。按当前版本原子写入，写失败不标干净，重启可能再付一次核对开销。读取前清空 URL 属性缓存，仍限制 64 MiB，普通文件、非符号链接、实际字节数相符才解码；损坏、未知版本、过大等按无可用索引恢复。
- 目录及两份元数据仍要查询属性，完整未变的目录省掉清单解码、逐页文件检查和无谓索引替换。仍非 O(1)，仍依赖系统的文件时间和大小，不能检测未改变指纹的原地修改。多一次版本头解码增加 CPU，实测大库读取和解码慢约 2.3 ms。

## 同轮增量对比

[原始 CSV](Launch/Results-21.csv) 共 80 次启动（含预热或首次升级 10 次；另有 10 次独立造库）。延续[第二十组夹具](Results-20.md#范围)：Xcode 27.3、iPhone 18 Pro 模拟器 iOS 27.0、arm64 Release、离线、磁盘热、新建进程。16 本 × 8 页和 256 本 × 48 页，首页两条横栏，每本首张真实合成 PNG，其余仅占位。先验证升级，再用 `200a6a51`、`67b588c3`、`67b588c3`、`200a6a51` 四组，每组每个规模预热 1 次、正式 7 次。下表每个值取 14 次中位数，间隔先相减再统计，单位 ms，倍数为旧 / 新。旧构建复用上轮的离线产物，所以 diskSchema 列为空；新探针在计时及峰值取样之后额外核验落盘版本。

| 指标 | 小库 v1 | 小库 v2 | 倍数 | 大库 v1 | 大库 v2 | 倍数 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 进程到 App 探针 | 1301.20 | 1303.99 | 1.00× | 1303.73 | 1304.24 | 1.00× |
| 进程到继续阅读和设置就绪后第二次回调 | 1737.07 | 1747.44 | 0.99× | 1757.77 | 1749.71 | 1.00× |
| 进程到下载第一本封面成功后第二次回调 | 1883.00 | 1887.07 | 1.00× | 1928.70 | 1965.75 | 0.98× |
| App 探针至下载显示机会 | 580.25 | 580.10 | 1.00× | 622.48 | 660.73 | 0.94× |
| 设置完成至下载显示机会 | 190.00 | 188.31 | 1.01× | 221.05 | 259.35 | 0.85× |
| 设置完成至首份下载状态 | 61.11 | 61.20 | 1.00× | 99.96 | 102.17 | 0.98× |
| 索引读取和解码 | 4.97 | 5.47 | 0.91× | 22.84 | 25.13 | 0.91× |
| 条目校验、规范化 | 0.36 | 0.35 | 1.01× | 3.19 | 3.29 | 0.97× |
| 索引读取至内存就绪 | 5.36 | 5.85 | 0.92× | 26.16 | 28.63 | 0.91× |
| 下载首状态至横条出现 | 31.55 | 30.84 | 1.02× | 32.41 | 30.96 | 1.05× |
| 横条出现至首本封面成功 | 74.35 | 72.75 | 1.02× | 53.11 | 92.74 | 0.57× |
| 首次目录核对 | 19.93 | 2.95 | 6.77× | 331.57 | 25.51 | 13.00× |
| 设置完成至首次核对完成 | 80.76 | 64.25 | 1.26× | 433.15 | 127.57 | 3.40× |
| 最大回调间隔 | 245.13 | 239.06 | 1.03× | 193.31 | 189.11 | 1.02× |
| 进程峰值 MiB | 324.30 | 323.76 |  | 359.34 | 337.05 |  |
| 重扫目录数（本） | 14.50 | 0.00 |  | 223.00 | 0.00 |  |
| 收到整库状态次数 | 2.00 | 2.00 |  | 2.00 | 2.00 |  |

- 旧版两个大库各重扫 218 和 228 本，小库 15 和 14 本；新版所有完整书库的重启均为 0，包括预热。这里的“重扫”是进入 `reconciledItem(from:)`，并非不检查文件属性。
- 大库 14/14 次从核对完成晚于封面成功变成早于封面成功。两版都收到两次整库状态，可能是第二次状态落在封面加载关键区间，需单独量化重绘和 actor 时序，不能据此判定因果。小库两版都是核对先结束。不能为了消除这 37 ms 直接按 ID 去重，手工刷新、替换和含相同 ID 的新元数据必须生效。
- `localFrame` 是首页最近下载横条出现且首图 Kingfisher 成功后第二个 CADisplayLink 回调，不是像素呈现或全部图片就绪。进程峰值包含启动和核对等，慢版本的观察窗口也较长；不是稳定内存或真机数据。

## 旧版升级

单独的 upgrade 组以旧编码种库。首次启动（i=0，各规模只有一个样本，不参与上述对比）分别重扫 16、256 本，核对用时 21.66、386.47 ms。随后每个规模再启动 7 次，重扫均为 0，核对中位 2.83、25.79 ms。所有启动结束时索引版本均为 2。未模拟磁盘写满或进程中途被杀。

## 相对 181

这里用[上一轮原始数据](Launch/Results-20.csv)的 `6bd2285d` 与本轮 `67b588c3` 比，夹具相同但**不是交错同批**，反映分支累积变化，不作为本次单项归因。

| 指标 | 小库 181 | 小库分支 | 倍数 | 大库 181 | 大库分支 | 倍数 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 进程到下载第一本封面成功后第二次回调 | 1908.04 | 1887.07 | 1.01× | 2782.97 | 1965.75 | 1.42× |
| 设置完成至下载显示机会 | 189.18 | 188.31 | 1.00× | 1024.93 | 259.35 | 3.95× |
| 设置完成至首份下载状态 | 67.48 | 61.20 | 1.10× | 806.07 | 102.17 | 7.89× |
| 索引读取至内存就绪 | 17.49 | 5.85 | 2.99× | 736.48 | 28.63 | 25.72× |
| 首次目录核对 | 79.08 | 2.95 | 26.85× | 3989.79 | 25.51 | 156.40× |
| 设置完成至首次核对完成 | 147.19 | 64.25 | 2.29× | 4791.64 | 127.57 | 37.56× |
| 进程峰值 MiB | 326.31 | 323.76 |  | 607.36 | 337.05 |  |

## 回归和边界

- iPhone 18 Pro / 27.0、iPhone 17 Pro / 26.5 Release 各执行 92 项，82 通过、10 项需性能开关而跳过、0 失败。含相邻可表示时间、32 个真实临时目录的时间、v1 日期、损坏/未知版本、大小上限、符号链接、手工增删替换、暂停和队列、阅读器单书订阅。另在 27.0 开启 EH_PERF 跑下载组 9/9 通过，含中断、操作流、书库启动、单书观察、索引读写、逐页清单和阅读快照。
- 这轮进程样本都是**已完成书籍**。全库索引为隐私会删掉逐页远端链接，单书清单才保留未完成页的下载来源。提高命中率后，不能再依赖时间误差碰巧使暂停书重读清单。下轮优先用跨进程夹具补测仅有直接地址的未完成书恢复，检查缺失目录标识/页标识与旧清单，避免在排队写回时破坏来源。

## 复现

按[启动说明](Results-13.md#复现)配置隔离的根目录和空模拟器。勿和其他基准、构建并行。旧构建用第二十组的脚本也可；所有组使用独立合成书库。

```bash
export EH_DOWNLOADS=1
ruby Docs/Performance/Launch/build.rb 200a6a51
ruby Docs/Performance/Launch/build.rb 67b588c3
EH_LEGACY_INDEX=1 ruby Docs/Performance/Launch/run.rb 67b588c3 7
ruby Docs/Performance/Launch/run.rb 200a6a51 7
ruby Docs/Performance/Launch/run.rb 67b588c3 7
ruby Docs/Performance/Launch/run.rb 67b588c3 7
ruby Docs/Performance/Launch/run.rb 200a6a51 7
ruby Docs/Performance/Launch/summary.rb Docs/Performance/Launch/Results-21.csv
```

在独立的 XCTest 空模拟器按[总说明](README.md#复现)构建后，功能回归选择器与本轮一致：

```bash
bash Docs/Performance/run.sh new test PerfDownloadsTests GalleryCacheLibraryIndexTests JHenTaiCacheImporterTests DownloadGroupTests DownloadGroupPresentationTests GalleryCacheActivityUnitProgressTests PerfShelfTests ReadingLibraryTests/testDetailDownloadButtonKeepsItsSizeThroughStatusChanges ReadingLibraryTests/testReaderOwnershipAndQueueSurviveTwentySwitches ReadingLibraryTests/testSmartGroupRulesAndManualMembershipAreIndependent ReadingLibraryTests/testThousandBookIndexAndTenThousandRecordSearch ReadingLibraryTests/testSwitchingBooksCancelsEachCacheSubscription ReadingLibraryTests/testReorderWhileDownloadsStartOrFinish ReadingLibraryTests/testManualPauseAndNetworkPolicySurviveRestart ReadingLibraryTests/testInspectionReportsWithoutEditingUserFiles ReadingLibraryTests/testBookNeighborsRespectGroupOrderAndExcludeTasks ReadingLibraryTests/testLibraryAggregationAndRecentCutoff ReadingLibraryTests/testLibrarySeparatesTasksAndFiltersStatusBeforeSorting ReadingLibraryTests/testDeletingDownloadsClosesOnlyTheMatchingDetail ReadingLibraryTests/testLibraryReconcilesMissingPagesAndCoverOnlyLayout ReadingLibraryTests/testLegacyGroupsAndCoverMoves ReadingReloadStateTests ReadingImageRetryRouteTests ReadingPageIndexMapperTests ReadingImageLoadRequestGateTests
bash Docs/Performance/run.sh new measure PerfDownloadsTests
```
