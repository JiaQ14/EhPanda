# 第十七组：阅读器与详情按书订阅下载状态

2026-12-26 16:47 起，北京时间。基线 6bd2285d，优化侧为 786743c0 加本次修改。Release、串行、仅独立模拟器、空 Downloads 下自建清单与单字节文件；没有调用 activate、访问网络、获取真实图像或改动用户文件。每场景预热一次、再取五次中位数。原理和维护约束见[下载记录](Downloads.md)。

## 结论

- 保留一个常驻整库订阅者，在另外一本书 12 次入队、12 次暂停的过程中，原版给阅读器的初始快照加重复校验共 25 次，现在只有 1 次初始校验，两系统正式采样均一致。最后给正在读的书发真实的入队事件，仍能唤醒并校验完整快照。这一信号也要校验，计时包含，计数不含。
- 变动流程含实际清单原子写、书库排序与消费、阅读器校验和终点信号，27.0 从 72.35 到 57.66 ms（1.25×），26.5 从 64.84 到 40.03 ms（1.62×）。相比原版也包含此前对整库发布、快照的优化，不能单独归因于新通道。**不是网络下载速度、滚动帧率或整本阅读耗时。**
- 对 256 本的库连续 12 次建立详情订阅并取首值，27.0 12.13 → 0.18 ms，26.5 10.67 → 0.09 ms。节省量约每次 0.9–1.0 ms；小分母使倍数易波动。没有测 SwiftUI 挂载、数据库加载或封面呈现。读同一本书下载中仍会按需查验该目录，没有降低写入频率。常驻整库流仍需排序；不能拿没有整库订阅者的空发布声称端到端加速。

## 方法与校验

`PerfDownloadsTests/testItemObservationBenchmark`：256 本，目标 A 有 300/301 页，B 有 1/2 页，其余各 1/1。先手动刷新并预取 A 的快照，书库监听本次所有变化。initial 使用生产 actor 直接取首值（181 整库中 first，现版直接取 A），检查每轮 12 次命中合计 3,600 个文件。alongside 使用单个异步消费者模拟阅读器，每次实收事件查询 A 的本地文件并对比目录 UUID、页面 UUID、完整 URL 字典；基线也用事件列表找 A 的状态作为停止条件。先操作 B，每步等待整库事件且验证状态，24 份列表合计 6,144 项。随后 A 入队，收到后结束计时；下一轮前暂停 A。两版保留流的最新一条缓冲语义，因此计数是实际处理次数而不是理论值，两行 reader 字段为同一组记录。此处验证入队和暂停所用的定向发布路径，不模拟传输中的网络请求。

`testItemSubscriptionLifecycle` 在优化侧单独核验 nil 首值、首次手工导入、两窗口同订阅、元数据不变也发刷新、排队、暂停、同路径同 ID 但新目录和新页面的替换、失效页、删除以及删除后仍可继续接收 nil。已有 `testSwitchingBooksCancelsEachCacheSubscription` 改为注入单书流，增加 gid 断言，保留 20 次取消检查。另有原先的目录被替换、被清理的索引重建、中断恢复、操作级进度及结束回归。未在真实「文件」App 或真实下载并发下触发系统文件协调回调；延后刷新时的事件顺序仍有真机验证空间。

## iPhone 18 Pro / 27.0

正式对照先新后旧。顺带复测[第四组](Results-04.md)和[第九组](Results-09.md)场景，只将 Observer 两行视为新实验；各计时区间可能嵌套，不可相加。无整库订阅时现版耗时接近计时分辨率。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 完整文件名核验 2,048 页 | 275.394 | 2.953 | 93.26× | 5899066070 |
| 部分清单补齐 2,048 页 | 104.134 | 13.445 | 7.75× | 5899066070 |
| 从 0 编号导入 2,048 页 | 42.633 | 12.098 | 3.52× | 5898798290 |
| 书库常驻，另一书 12 对排队与暂停 + 本书排队 | 72.347 | 57.659 | 1.25× | 6144 |
| 12 次详情订阅到取得首项 | 12.127 | 0.180 | 67.37× | 3600 |
| 300 页编码 | 55.895 | 47.839 | 1.17× | 225750 |
| 300 页编码加写入 | 143.067 | 136.153 | 1.05× | 225750 |
| 2,048 页末段编码 | 39.965 | 28.761 | 1.39× | 10490880 |
| 2,048 页末段编码加写入 | 46.219 | 34.599 | 1.34× | 10490880 |
| 含待处理链接中段编码 | 37.772 | 27.351 | 1.38× | 2711640 |
| 含待处理链接中段编码加写入 | 45.225 | 33.360 | 1.36× | 2711640 |
| 无整库订阅 | 93.848 | 0.002 | 不计倍数 | 1024 |
| 1,024 本 24 次有整库订阅 | 93.597 | 21.340 | 4.39× | 1024 |
| 有变动刷新 300 页 | 106.689 | 4.126 | 25.86× | 用例断言 |
| 有变动刷新及首次打开 300 页 | 107.137 | 4.541 | 23.59× | 用例断言 |
| 连续查 20 次 300 页 | 7.365 | 2.705 | 2.72× | 用例断言 |
| 无变动刷新 300 页 | 16.649 | 0.598 | 27.84× | 用例断言 |
| 无变动刷新及首次打开 300 页 | 17.169 | 0.973 | 17.65× | 用例断言 |
| 有变动刷新 2048 页 | 702.647 | 37.518 | 18.73× | 用例断言 |
| 有变动刷新及首次打开 2048 页 | 907.314 | 40.031 | 22.67× | 用例断言 |
| 连续查 20 次 2048 页 | 9.091 | 4.505 | 2.02× | 用例断言 |
| 无变动刷新 2048 页 | 106.218 | 0.902 | 117.77× | 用例断言 |
| 无变动刷新及首次打开 2048 页 | 106.987 | 2.740 | 39.05× | 用例断言 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Downloads scenario=complete pages=2048 samples=5 median_ms=275.394 checksum=5899066070
EH_PERF Downloads scenario=partial pages=2048 samples=5 median_ms=104.134 checksum=5899066070
EH_PERF Downloads scenario=zeroBased pages=2048 samples=5 median_ms=42.633 checksum=5898798290
EH_PERF Observer alongside items=256 repeats=12 median_ms=72.34704494476318 samples_ms=[80.45101165771484, 75.49190521240234, 72.34704494476318, 69.62299346923828, 66.68901443481445] checksum=6144 reader=[25, 25, 25, 25, 25]
EH_PERF Observer initial items=256 repeats=12 median_ms=12.126922607421875 samples_ms=[13.337969779968262, 11.183977127075195, 12.126922607421875, 10.362982749938965, 12.350082397460938] checksum=3600 reader=[25, 25, 25, 25, 25]
EH_PERF Manifest encode pages=300 writes=1...300 urls=false median_ms=55.89485168457031 samples_ms=[56.98573589324951, 54.630398750305176, 55.87208271026611, 55.89485168457031, 57.13152885437012] checksum=225750 bytes=3616503
EH_PERF Manifest encodeWrite pages=300 writes=1...300 urls=false median_ms=143.0671215057373 samples_ms=[148.86093139648438, 137.5213861465454, 143.0671215057373, 140.31851291656494, 148.86319637298584] checksum=225750 bytes=3616503
EH_PERF Manifest encode pages=2048 writes=2033...2048 urls=false median_ms=39.96479511260986 samples_ms=[39.99662399291992, 39.5960807800293, 40.434837341308594, 39.96479511260986, 39.26539421081543] checksum=10490880 bytes=2510160
EH_PERF Manifest encodeWrite pages=2048 writes=2033...2048 urls=false median_ms=46.2186336517334 samples_ms=[46.2186336517334, 45.703768730163574, 47.243595123291016, 46.396851539611816, 45.568108558654785] checksum=10490880 bytes=2510160
EH_PERF Manifest encode pages=2048 writes=1025...1040 urls=true median_ms=37.772178649902344 samples_ms=[37.772178649902344, 37.81616687774658, 38.63799571990967, 36.89908981323242, 37.30618953704834] checksum=2711640 bytes=2990648
EH_PERF Manifest encodeWrite pages=2048 writes=1025...1040 urls=true median_ms=45.224905014038086 samples_ms=[45.48287391662598, 45.224905014038086, 45.3106164932251, 43.54524612426758, 43.94221305847168] checksum=2711640 bytes=2990648
EH_PERF Publication noSubscriber items=1024 repeats=24 median_ms=93.84799003601074 samples_ms=[93.87707710266113, 93.84799003601074, 93.64092350006104, 92.35596656799316, 661.1719131469727] checksum=1024
EH_PERF Publication subscribed items=1024 repeats=24 median_ms=93.59705448150635 samples_ms=[92.30995178222656, 96.18592262268066, 93.89495849609375, 93.59705448150635, 92.73803234100342] checksum=1024
EH_PERF Snapshot changed pages=300 median_ms=106.68909549713135 samples_ms=[102.28097438812256, 111.96005344390869, 106.68909549713135, 105.85904121398926, 116.35196208953857]
EH_PERF Snapshot changedAndOpen pages=300 median_ms=107.13708400726318 samples_ms=[102.8130054473877, 112.51509189605713, 107.13708400726318, 106.423020362854, 118.21997165679932]
EH_PERF Snapshot repeat20 pages=300 median_ms=7.364988327026367 samples_ms=[7.565975189208984, 7.108926773071289, 7.364988327026367, 6.929993629455566, 7.4520111083984375]
EH_PERF Snapshot unchanged pages=300 median_ms=16.64900779724121 samples_ms=[16.64900779724121, 16.855955123901367, 16.426920890808105, 16.641974449157715, 21.481990814208984]
EH_PERF Snapshot unchangedAndOpen pages=300 median_ms=17.16899871826172 samples_ms=[17.16899871826172, 17.364978790283203, 16.873955726623535, 17.09604263305664, 22.350072860717773]
EH_PERF Snapshot changed pages=2048 median_ms=702.6469707489014 samples_ms=[687.3760223388672, 702.6469707489014, 724.5490550994873, 878.3169984817505, 686.1609220504761]
EH_PERF Snapshot changedAndOpen pages=2048 median_ms=907.3139429092407 samples_ms=[907.3139429092407, 941.1540031433105, 837.9509449005127, 1018.48304271698, 894.2159414291382]
EH_PERF Snapshot repeat20 pages=2048 median_ms=9.091019630432129 samples_ms=[10.145068168640137, 9.034037590026855, 9.091019630432129, 11.160016059875488, 8.63790512084961]
EH_PERF Snapshot unchanged pages=2048 median_ms=106.21809959411621 samples_ms=[106.21809959411621, 124.97401237487793, 103.92403602600098, 114.88091945648193, 98.96695613861084]
EH_PERF Snapshot unchangedAndOpen pages=2048 median_ms=106.98699951171875 samples_ms=[106.98699951171875, 125.59902667999268, 104.50506210327148, 115.49293994903564, 99.58505630493164]

EH_PERF Downloads scenario=complete pages=2048 samples=5 median_ms=2.953 checksum=5899066070
EH_PERF Downloads scenario=partial pages=2048 samples=5 median_ms=13.445 checksum=5899066070
EH_PERF Downloads scenario=zeroBased pages=2048 samples=5 median_ms=12.098 checksum=5898798290
EH_PERF Observer alongside items=256 repeats=12 median_ms=57.65891075134277 samples_ms=[63.94696235656738, 63.85993957519531, 57.65891075134277, 46.972036361694336, 45.23897171020508] checksum=6144 reader=[1, 1, 1, 1, 1]
EH_PERF Observer initial items=256 repeats=12 median_ms=0.1800060272216797 samples_ms=[0.1800060272216797, 0.10001659393310547, 0.308990478515625, 0.15592575073242188, 0.20503997802734375] checksum=3600 reader=[1, 1, 1, 1, 1]
EH_PERF Manifest encode pages=300 writes=1...300 urls=false median_ms=47.838687896728516 samples_ms=[44.941067695617676, 45.01354694366455, 48.743486404418945, 50.33230781555176, 47.838687896728516] checksum=225750 bytes=3616503
EH_PERF Manifest encodeWrite pages=300 writes=1...300 urls=false median_ms=136.15262508392334 samples_ms=[120.59342861175537, 116.87755584716797, 142.67873764038086, 143.78654956817627, 136.15262508392334] checksum=225750 bytes=3616503
EH_PERF Manifest encode pages=2048 writes=2033...2048 urls=false median_ms=28.76114845275879 samples_ms=[28.645038604736328, 28.612136840820312, 28.804898262023926, 28.76114845275879, 28.978824615478516] checksum=10490880 bytes=2510160
EH_PERF Manifest encodeWrite pages=2048 writes=2033...2048 urls=false median_ms=34.5989465713501 samples_ms=[34.43777561187744, 34.829139709472656, 34.53671932220459, 34.5989465713501, 35.61758995056152] checksum=10490880 bytes=2510160
EH_PERF Manifest encode pages=2048 writes=1025...1040 urls=true median_ms=27.351021766662598 samples_ms=[27.298808097839355, 27.58312225341797, 27.351021766662598, 27.160048484802246, 33.303141593933105] checksum=2711640 bytes=2990648
EH_PERF Manifest encodeWrite pages=2048 writes=1025...1040 urls=true median_ms=33.35976600646973 samples_ms=[33.35976600646973, 33.46896171569824, 32.986998558044434, 32.70113468170166, 42.79124736785889] checksum=2711640 bytes=2990648
EH_PERF Publication noSubscriber items=1024 repeats=24 median_ms=0.0020265579223632812 samples_ms=[0.0020265579223632812, 0.0029802322387695312, 0.0020265579223632812, 0.0020265579223632812, 0.0020265579223632812] checksum=1024
EH_PERF Publication subscribed items=1024 repeats=24 median_ms=21.340012550354004 samples_ms=[20.209908485412598, 23.41294288635254, 20.944952964782715, 22.45306968688965, 21.340012550354004] checksum=1024
EH_PERF Snapshot changed pages=300 median_ms=4.12595272064209 samples_ms=[4.12595272064209, 3.94594669342041, 4.768013954162598, 4.438996315002441, 4.089951515197754]
EH_PERF Snapshot changedAndOpen pages=300 median_ms=4.54103946685791 samples_ms=[4.54103946685791, 4.36091423034668, 5.244016647338867, 4.805922508239746, 4.5059919357299805]
EH_PERF Snapshot repeat20 pages=300 median_ms=2.7049779891967773 samples_ms=[2.7049779891967773, 3.3320188522338867, 2.6710033416748047, 2.552032470703125, 2.907991409301758]
EH_PERF Snapshot unchanged pages=300 median_ms=0.5980730056762695 samples_ms=[0.6039142608642578, 0.5540847778320312, 0.5509853363037109, 0.5980730056762695, 0.6549358367919922]
EH_PERF Snapshot unchangedAndOpen pages=300 median_ms=0.9729862213134766 samples_ms=[0.9620189666748047, 0.9729862213134766, 0.9000301361083984, 1.0570287704467773, 1.0039806365966797]
EH_PERF Snapshot changed pages=2048 median_ms=37.51802444458008 samples_ms=[38.52999210357666, 38.45393657684326, 29.577016830444336, 37.51802444458008, 32.9509973526001]
EH_PERF Snapshot changedAndOpen pages=2048 median_ms=40.0310754776001 samples_ms=[42.30999946594238, 42.0689582824707, 31.631112098693848, 40.0310754776001, 34.91497039794922]
EH_PERF Snapshot repeat20 pages=2048 median_ms=4.504919052124023 samples_ms=[3.054976463317871, 4.504919052124023, 9.194016456604004, 3.359079360961914, 4.800081253051758]
EH_PERF Snapshot unchanged pages=2048 median_ms=0.9019374847412109 samples_ms=[0.9019374847412109, 0.7870197296142578, 0.9429454803466797, 0.7519721984863281, 1.8019676208496094]
EH_PERF Snapshot unchangedAndOpen pages=2048 median_ms=2.7399063110351562 samples_ms=[2.727031707763672, 3.872036933898926, 2.672910690307617, 2.7399063110351562, 5.600929260253906]
```
</details>

## iPhone 17 Pro / 26.5

正式对照先旧后新，仅跑两项新增用例（基线仅计时）。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 书库常驻，另一书 12 对排队与暂停 + 本书排队 | 64.839 | 40.028 | 1.62× | 6144 |
| 12 次详情订阅到取得首项 | 10.673 | 0.094 | 113.48× | 3600 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Observer alongside items=256 repeats=12 median_ms=64.83900547027588 samples_ms=[68.42803955078125, 64.83900547027588, 66.50006771087646, 64.30304050445557, 63.284993171691895] checksum=6144 reader=[25, 25, 25, 25, 25]
EH_PERF Observer initial items=256 repeats=12 median_ms=10.673046112060547 samples_ms=[11.958956718444824, 11.130928993225098, 10.531902313232422, 10.370016098022461, 10.673046112060547] checksum=3600 reader=[25, 25, 25, 25, 25]

EH_PERF Observer alongside items=256 repeats=12 median_ms=40.02809524536133 samples_ms=[32.38701820373535, 40.02809524536133, 41.98610782623291, 40.341973304748535, 38.275957107543945] checksum=6144 reader=[1, 1, 1, 1, 1]
EH_PERF Observer initial items=256 repeats=12 median_ms=0.0940561294555664 samples_ms=[0.0940561294555664, 0.11599063873291016, 0.06699562072753906, 0.0959634780883789, 0.04100799560546875] checksum=3600 reader=[1, 1, 1, 1, 1]
```
</details>

## 复现与回归

1. 按 [README](README.md) 准备独立基线、测试源、模拟器和构建产物。在不同版本的系统上用相应的 PERF_SIM，串行执行。普通功能组每台各 84 项，76 通过、8 个需显式开启的用例跳过、0 失败。之后对计时测试补充分场景校验和及提前失败保护，重新编译两侧；27.0 measure 新 7、旧 6 全通过，26.5 单独跑新增用例新 2、旧 1 全通过。
2. 直接复现两项时使用脚本生成的 Metrics.xctestrun，保留 EH_PERF=1，指定 `-only-testing:EhPandaTests/PerfDownloadsTests/testItemObservationBenchmark`，优化版另加 `-only-testing:EhPandaTests/PerfDownloadsTests/testItemSubscriptionLifecycle`。

```bash
bash Docs/Performance/run.sh new test PerfDownloadsTests GalleryCacheLibraryIndexTests JHenTaiCacheImporterTests DownloadGroupTests DownloadGroupPresentationTests GalleryCacheActivityUnitProgressTests PerfShelfTests ReadingLibraryTests/testDetailDownloadButtonKeepsItsSizeThroughStatusChanges ReadingLibraryTests/testReaderOwnershipAndQueueSurviveTwentySwitches ReadingLibraryTests/testSmartGroupRulesAndManualMembershipAreIndependent ReadingLibraryTests/testThousandBookIndexAndTenThousandRecordSearch ReadingLibraryTests/testSwitchingBooksCancelsEachCacheSubscription ReadingLibraryTests/testReorderWhileDownloadsStartOrFinish ReadingLibraryTests/testManualPauseAndNetworkPolicySurviveRestart ReadingLibraryTests/testInspectionReportsWithoutEditingUserFiles ReadingLibraryTests/testBookNeighborsRespectGroupOrderAndExcludeTasks ReadingLibraryTests/testLibraryAggregationAndRecentCutoff ReadingLibraryTests/testLibrarySeparatesTasksAndFiltersStatusBeforeSorting ReadingLibraryTests/testDeletingDownloadsClosesOnlyTheMatchingDetail ReadingLibraryTests/testLibraryReconcilesMissingPagesAndCoverOnlyLayout ReadingLibraryTests/testLegacyGroupsAndCoverMoves ReadingReloadStateTests ReadingImageRetryRouteTests ReadingPageIndexMapperTests ReadingImageLoadRequestGateTests
bash Docs/Performance/run.sh new measure PerfDownloadsTests
bash Docs/Performance/run.sh base measure PerfDownloadsTests
```

<details>
<summary>首轮开发验证（27.0，旧后新，未纳入正式表格）</summary>

这轮两项都打印了首值的 3,600 校验值；后续改为每个场景单独核算，旧版的 alongside 数字不作列表校验依据。

```text
EH_PERF Observer alongside items=256 repeats=12 median_ms=68.00699234008789 samples_ms=[68.00699234008789, 64.26000595092773, 64.07403945922852, 71.49708271026611, 75.09493827819824] checksum=3600 reader=[25, 25, 25, 25, 25]
EH_PERF Observer initial items=256 repeats=12 median_ms=10.513901710510254 samples_ms=[10.409951210021973, 10.263919830322266, 10.513901710510254, 10.684013366699219, 10.717034339904785] checksum=3600 reader=[25, 25, 25, 25, 25]
EH_PERF Observer alongside items=256 repeats=12 median_ms=61.74600124359131 samples_ms=[61.74600124359131, 64.13304805755615, 67.73698329925537, 54.09395694732666, 57.492971420288086] checksum=3600 reader=[1, 1, 1, 1, 1]
EH_PERF Observer initial items=256 repeats=12 median_ms=0.1341104507446289 samples_ms=[0.15401840209960938, 0.03898143768310547, 0.1341104507446289, 0.19097328186035156, 0.07295608520507812] checksum=3600 reader=[1, 1, 1, 1, 1]
```
</details>

## 后续

首页 HomeView 每次读取 downloads 会构造全字典，recentDownloads 排序并映射所有完整书，HomeShelf 却只显示去重后的前 12 项。下一步测每次进度变动时的首页重建，保留日文标题、创建时间同序时按 ID 排序、「显示全部」、分组与打开阅读器时最新的本地版本，不能仅以 ID 判断变更。
