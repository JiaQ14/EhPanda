# 第二十九组：大下载库的页表编码

## 先比较方案

生产基底 `79629e09`，在模拟器测试中临时比较三种方案，同一批合成数据依次执行。每种均包含打包、JSON 编码、临时文件原子替换，随后重新读文件、解码和还原两张字典；每次断言还原结果，校验在计时之外。各预热一次、正式 7 次，表中为中位 ms。不是冷磁盘测量，进程内反复读取刚写过的文件。系统：Xcode 27.3，arm64 Release，iPhone 18 Pro 模拟器 27.0 和 iPad mini A17 Pro 模拟器 26.5，串行。

- 原版实验对照为本分支 v2，已免排序。每本的文件、UUID 都是以页号为键的 JSON 字典。24 × 32 页 65,015 字节，512 × 96 页 3,289,203 字节。
- binary=false：另存去掉页表的摘要，按页号写文件名数组和 UUID 数组，后者仍是逐个字符串。分别 58,031、2,812,531 字节。只去掉数字键，仍有大量 UUID 解析和格式化。
- binary=true：在上述基础上把 UUID 数组换成一段 Data，用 JSON 原生 Base64 读写，不转义斜线。分别 44,567、1,945,715 字节。试验以可选字段区分两种编码，仅验证正常数据。表中两种试验均包含字典到试验结构的转换，但使用同一测试方法的局部变量，析构和最终格式的严格检查不完全等价。临时代码未留在 App 或测试中；最终选择第二个方向，**只采纳正式生产实现的成绩**。

| 单项 / 每本页数 | iPhone | iPad |
| --- | ---: | ---: |
| LibraryIndex load books=24 pages=32 | 1.363 | 1.550 |
| LibraryIndex save books=24 pages=32 | 1.489 | 1.650 |
| IndexFormat binary=false load books=24 pages=32 | 0.999 | 1.117 |
| IndexFormat binary=false save books=24 pages=32 | 1.184 | 1.513 |
| IndexFormat binary=true load books=24 pages=32 | 0.661 | 0.807 |
| IndexFormat binary=true save books=24 pages=32 | 0.926 | 1.297 |
| LibraryIndex load books=512 pages=96 | 61.762 | 64.481 |
| LibraryIndex save books=512 pages=96 | 52.171 | 55.531 |
| IndexFormat binary=false load books=512 pages=96 | 38.948 | 40.440 |
| IndexFormat binary=false save books=512 pages=96 | 31.632 | 42.035 |
| IndexFormat binary=true load books=512 pages=96 | 19.059 | 21.492 |
| IndexFormat binary=true save books=512 pages=96 | 19.105 | 29.150 |

## 实现边界

`7338759f` 改动 [GalleryCacheLibraryIndex](../../EhPanda/App/Tools/Clients/CacheClient.swift) 和 Store，不修改 GalleryCacheItem 编码，单书清单继续可直接导入。原理、取舍见[下载记录](Downloads.md#第八轮完整页表紧凑编码)。

1. 用 Codable 枚举明确区分 dense 和 mapped。只有两张表都为 1…N 时才走 dense；不依赖封面名、排序区域、文件后缀和数字命名规则，也不重新生成 UUID。页数在 1…10,000 才计算 N × 16；还原前要求长度、文件数、摘要无冲突，按 16 字节一组读取。受损索引整体退回原有重建路径。既有校验只能检测结构错误，不能检测恰好仍合法的内容篡改。
2. 继续用同一路径和上限、原子替换，v2 升级需写一次而不要求完整且指纹未变的目录重扫；v1 仍须逐目录核对。回退到旧程序会重建。暂停书的清单读取和直链恢复逻辑不改。未通过比较 ID 抑制更新，未降低检查点频率。
3. 索引读写仍为 O(总页数)，额外的瞬间内存和新旧两代格式维护是代价。无完整页表的库仍需逐个字典键解码，还多了一层枚举，不能套用完整库倍率。冷进程中实际的分配峰值、界面获益与首次升级成本须用独立启动探针验证。

## 生产对照

正式回归用 [testLibraryIndexBenchmark](../../EhPandaTests/Tests/PerfDownloadsTests.swift)，基线源码为 `6bd2285d`，测试方法和新版逐字一致。预热 1 次、7 次正式，下面记录每轮中位数，单位 ms。两端各测基线一次、新版两次，先手机基线→新版、平板新版→基线，再在专项下载组重跑两端新版。每本有独立目录 ID，全部为连续页号，逐页唯一 UUID，文件名形如 12.jpg。本组比较包含旧版排序等前面各轮改动，v2 单项对照见前表。计时包含文件 I/O，不含打开 App、核对目录或创建图片文件。

| 场景 | 手机基线 | 手机新版 | 手机复测 | 平板基线 | 平板新版 | 平板复测 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| LibraryIndex load books=24 pages=32 | 1.356 | 0.753 | 0.759 | 1.413 | 0.747 | 0.767 |
| LibraryIndex save books=24 pages=32 | 1.701 | 1.027 | 1.039 | 1.719 | 1.136 | 1.162 |
| LibraryIndex load books=512 pages=96 | 64.188 | 21.467 | 21.534 | 70.268 | 21.187 | 21.639 |
| LibraryIndex save books=512 pages=96 | 65.372 | 21.623 | 21.599 | 70.404 | 27.778 | 29.342 |

- 大库读取 **2.98–3.32×**、写入 **2.40–3.03×**；文件从 3,291,251 字节降至 1,953,907 字节（−40.6%）。和同次试验的 v2 相比，手机读取从 61.76 降到 21.47–21.53 ms，写入从 52.17 降到 21.60–21.62 ms，非交错、不同进程。
- 小库读取 **1.79–1.89×**、写入 **1.48–1.66×**，各节省不到 1 ms。文件从 65,111 降至 44,951 字节（−31.0%）。不应因此推断小书库的界面可感知变快或索引读写本身已达十倍。

## 正确性

- 两台模拟器各执行 107 个用例，95 通过、12 个需专用开关而跳过，0 失败。另各单独跑新测试宿主恢复 1/1，下载性能组 9/9。跳过的另两项为书架性能计时。无真实下载、个人数据或真机。
- 新增 10,000 页上限、已知 UUID 字节序、非连续字典、nil 与空表、任意扩展名、非 ASCII 分解字符、v2 精度及升级、非法 Base64、截断/超长载荷与摘要页表冲突。覆盖 v1、未知版、尺寸与软链接、相邻时间、外部增删与恢复、单书订阅、多任务和暂停/重启来源等已有边界。
- 同一宿主已经载入后的目录复核：标称 128 本 × 8 页（预加 8 本，每轮移走一本），手机无变动 13.57 ms、进入并删一本至核对完成 18.68 ms；平板分别 11.94、17.22 ms。这个测试确认订阅与重扫路径没有被跳过，不用来证明初次启动的收益。

## 跨进程升级

使用单独的离线 Startup 模拟器跑真实 Release 进程，不是宿主 XCTest。[16 次原始进程样本](Launch/Results-29.csv)。分两档各一次造库、一次 v2 首次升级（i=0）、再七次读取 v3（i=1…7）。采用[第 25 组混合库](Results-25.md)同样的 16 × 8、256 × 48 本地文件、历史、进度与译词规模。末尾 1/8 的书缺最后一页且为手动暂停，直链仅存于该书清单。每次验证首次状态无直链、核对后恢复两个来源、没有自动下载、磁盘索引仍脱敏。下载封面只要求第一本成功后第二次显示回调，不等同于所有像素绘制完毕。

| 指标（时间 ms） | 小库首次 1 次 | 小库后续中位 | 大库首次 1 次 | 大库后续中位 |
| --- | ---: | ---: | ---: | ---: |
| 读取和解码 | 5.77 | 6.49 | 24.57 | 15.20 |
| 索引到内存就绪 | 6.07 | 6.85 | 28.26 | 18.43 |
| 首次核对（含落盘） | 8.17 | 5.95 | 95.64 | 80.87 |
| 其中写索引 | 2.66 | 未写 | 17.29 | 未写 |
| 进程至下载显示机会 | 1930.75 | 1901.17 | 1907.26 | 1951.30 |
| 设置完成至下载显示机会 | 152.95 | 165.00 | 171.97 | 222.49 |
| 进程峰值 MiB | 324.52 | 323.83 | 344.97 | 342.27 |

所有 16 次均得到两次状态、磁盘版本 3，只重扫暂停的 2 / 32 本，未因为格式升级重扫完整书。两次升级各写一次索引，后 14 次均未写。对比第 25 组 `c3870936` 的七次混合库中位数，大库索引 941,605 → 655,564 字节，读取至内存就绪 27.58 → 18.43 ms（1.50×）；进程到下载显示机会 1984.01 → 1951.30 ms（1.02×），峰值 341.45 → 342.27 MiB。小库索引 21,733 → 19,340 字节，内存就绪却从 5.79 到 6.85 ms，进程到显示机会 1916.52 → 1901.17 ms。比较跨时间且包含第 26–28 组，不能推断界面差值都是编码引起的，更不能从首次单次样本推断启动加速。下一轮再测完整库和 v1 → v3 迁移，按同场次和上版比较，关注小库负收益及冷进程框架固定开销。

## 复现

按 [README](README.md#复现) 准备两个版本与空专用模拟器。每台串行执行。单独计时可对各自的 Metrics.xctestrun 添加 `-only-testing:EhPandaTests/PerfDownloadsTests/testLibraryIndexBenchmark`。首次执行先用 measure 生成该文件。

```bash
bash Docs/Performance/run.sh new test PerfDownloadsTests GalleryCacheLibraryIndexTests JHenTaiCacheImporterTests DownloadGroupTests DownloadGroupPresentationTests GalleryCacheActivityUnitProgressTests PerfShelfTests ReadingLibraryTests/testDetailDownloadButtonKeepsItsSizeThroughStatusChanges ReadingLibraryTests/testReaderOwnershipAndQueueSurviveTwentySwitches ReadingLibraryTests/testSmartGroupRulesAndManualMembershipAreIndependent ReadingLibraryTests/testThousandBookIndexAndTenThousandRecordSearch ReadingLibraryTests/testSwitchingBooksCancelsEachCacheSubscription ReadingLibraryTests/testReorderWhileDownloadsStartOrFinish ReadingLibraryTests/testManualPauseAndNetworkPolicySurviveRestart ReadingLibraryTests/testInspectionReportsWithoutEditingUserFiles ReadingLibraryTests/testBookNeighborsRespectGroupOrderAndExcludeTasks ReadingLibraryTests/testLibraryAggregationAndRecentCutoff ReadingLibraryTests/testLibrarySeparatesTasksAndFiltersStatusBeforeSorting ReadingLibraryTests/testDeletingDownloadsClosesOnlyTheMatchingDetail ReadingLibraryTests/testLibraryReconcilesMissingPagesAndCoverOnlyLayout ReadingLibraryTests/testLegacyGroupsAndCoverMoves ReadingReloadStateTests ReadingImageRetryRouteTests ReadingPageIndexMapperTests ReadingImageLoadRequestGateTests PerfDatabaseTests/testGalleryListSnapshotSeparatesContentFromIdentity PerfDatabaseTests/testSnapshotDiffAndDeferredSearch PerfDatabaseTests/testHistoryGridReconfiguresSameIDWithNewLanguage PerfLibraryTests/testHomeDownloadsRespectDuplicateOrderMetadataAndLimits
bash Docs/Performance/run.sh new restart
bash Docs/Performance/run.sh new measure PerfDownloadsTests
bash Docs/Performance/run.sh base measure PerfDownloadsTests
```

启动测量另设 PERF_SIM 到名为 EhPanda Perf 181 Startup 的专用空模拟器，保持 PERF_ROOT 为独立临时目录。结果有预热行，启动汇总自动剔除，首次升级开销从 i=0 直接计算。

```bash
export EH_DOWNLOADS=1
ruby Docs/Performance/Launch/build.rb 7338759f
EH_LEGACY_INDEX=2 EH_PARTIAL_INDEX=1 ruby Docs/Performance/Launch/run.rb 7338759f 7
ruby Docs/Performance/Launch/summary.rb Docs/Performance/Launch/Results-29.csv
```

## 原始数据

checksum 为文件逻辑字节数，不是分配的磁盘块。LibraryStartup 行中的 checksum 是书数乘页数。试验夹具与生产实现分开记录。

<details>
<summary>试验及对照原始 7 次计时</summary>

```text
## iPhone 试验
EH_PERF LibraryIndex load books=24 pages=32 median_ms=1.3630390167236328 samples_ms=[1.4148950576782227, 1.362919807434082, 1.3630390167236328, 1.3450384140014648, 1.4339685440063477, 1.4330148696899414, 1.356959342956543] checksum=65015
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.4890432357788086 samples_ms=[1.4870166778564453, 1.4530420303344727, 1.5579462051391602, 1.4619827270507812, 1.4899969100952148, 1.5439987182617188, 1.4890432357788086] checksum=65015
EH_PERF IndexFormat binary=false load books=24 pages=32 median_ms=0.9989738464355469 samples_ms=[0.9789466857910156, 1.0280609130859375, 1.0039806365966797, 0.9989738464355469, 0.9629726409912109, 1.0840892791748047, 0.9659528732299805] checksum=58031
EH_PERF IndexFormat binary=false save books=24 pages=32 median_ms=1.1839866638183594 samples_ms=[1.1750459671020508, 1.1299848556518555, 1.170039176940918, 1.1839866638183594, 1.1910200119018555, 1.2029409408569336, 1.194000244140625] checksum=58031
EH_PERF IndexFormat binary=true load books=24 pages=32 median_ms=0.661015510559082 samples_ms=[0.641942024230957, 0.6539821624755859, 0.661015510559082, 0.716090202331543, 0.6680488586425781, 0.6589889526367188, 0.6639957427978516] checksum=44567
EH_PERF IndexFormat binary=true save books=24 pages=32 median_ms=0.925898551940918 samples_ms=[0.9189844131469727, 0.8900165557861328, 0.9009838104248047, 0.925898551940918, 0.96893310546875, 0.9510517120361328, 1.006007194519043] checksum=44567
EH_PERF LibraryIndex load books=512 pages=96 median_ms=61.76197528839111 samples_ms=[62.895894050598145, 61.169981956481934, 62.548041343688965, 61.895012855529785, 60.53602695465088, 61.76197528839111, 61.56611442565918] checksum=3289203
EH_PERF LibraryIndex save books=512 pages=96 median_ms=52.17099189758301 samples_ms=[53.51901054382324, 52.53899097442627, 51.43892765045166, 52.17099189758301, 52.5059700012207, 51.55503749847412, 51.37896537780762] checksum=3289203
EH_PERF IndexFormat binary=false load books=512 pages=96 median_ms=38.94805908203125 samples_ms=[43.95294189453125, 39.00504112243652, 38.94805908203125, 38.89501094818115, 38.89608383178711, 46.52297496795654, 38.302063941955566] checksum=2812531
EH_PERF IndexFormat binary=false save books=512 pages=96 median_ms=31.632065773010254 samples_ms=[31.632065773010254, 31.547904014587402, 32.20701217651367, 32.22692012786865, 31.54897689819336, 32.17804431915283, 31.60691261291504] checksum=2812531
EH_PERF IndexFormat binary=true load books=512 pages=96 median_ms=19.058942794799805 samples_ms=[18.87798309326172, 19.044041633605957, 19.213080406188965, 22.02606201171875, 19.24300193786621, 19.058942794799805, 18.93794536590576] checksum=1945715
EH_PERF IndexFormat binary=true save books=512 pages=96 median_ms=19.105076789855957 samples_ms=[18.723011016845703, 18.806934356689453, 18.74995231628418, 19.70803737640381, 19.883036613464355, 19.251108169555664, 19.105076789855957] checksum=1945715

## iPad 试验
EH_PERF LibraryIndex load books=24 pages=32 median_ms=1.5500783920288086 samples_ms=[1.5900135040283203, 1.5500783920288086, 1.5590190887451172, 1.5610456466674805, 1.5240907669067383, 1.4979839324951172, 1.5339851379394531] checksum=65015
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.650094985961914 samples_ms=[1.8039941787719727, 1.7029047012329102, 1.7729997634887695, 1.6380548477172852, 1.5929937362670898, 1.650094985961914, 1.6260147094726562] checksum=65015
EH_PERF IndexFormat binary=false load books=24 pages=32 median_ms=1.1169910430908203 samples_ms=[1.1169910430908203, 1.1190176010131836, 1.0889768600463867, 1.116037368774414, 1.125931739807129, 1.157999038696289, 1.0900497436523438] checksum=58031
EH_PERF IndexFormat binary=false save books=24 pages=32 median_ms=1.5130043029785156 samples_ms=[1.5200376510620117, 1.5360116958618164, 1.466989517211914, 1.4439821243286133, 1.5130043029785156, 1.4939308166503906, 1.5319585800170898] checksum=58031
EH_PERF IndexFormat binary=true load books=24 pages=32 median_ms=0.8070468902587891 samples_ms=[0.7779598236083984, 0.8909702301025391, 0.8070468902587891, 0.8310079574584961, 0.7829666137695312, 0.7749795913696289, 0.8070468902587891] checksum=44567
EH_PERF IndexFormat binary=true save books=24 pages=32 median_ms=1.2969970703125 samples_ms=[1.2270212173461914, 1.2969970703125, 1.3359785079956055, 1.3600587844848633, 1.3079643249511719, 1.2270212173461914, 1.2669563293457031] checksum=44567
EH_PERF LibraryIndex load books=512 pages=96 median_ms=64.48090076446533 samples_ms=[64.92900848388672, 64.15796279907227, 64.48090076446533, 65.49298763275146, 63.94302845001221, 64.53001499176025, 64.11993503570557] checksum=3289203
EH_PERF LibraryIndex save books=512 pages=96 median_ms=55.53090572357178 samples_ms=[54.849982261657715, 55.45198917388916, 56.10311031341553, 59.28695201873779, 60.23001670837402, 55.53090572357178, 55.5269718170166] checksum=3289203
EH_PERF IndexFormat binary=false load books=512 pages=96 median_ms=40.43996334075928 samples_ms=[40.67504405975342, 40.25101661682129, 40.33803939819336, 40.47799110412598, 39.91806507110596, 40.43996334075928, 40.75205326080322] checksum=2812531
EH_PERF IndexFormat binary=false save books=512 pages=96 median_ms=42.03498363494873 samples_ms=[41.259050369262695, 41.31603240966797, 41.760921478271484, 42.724013328552246, 42.03498363494873, 44.172048568725586, 44.088006019592285] checksum=2812531
EH_PERF IndexFormat binary=true load books=512 pages=96 median_ms=21.49200439453125 samples_ms=[21.49200439453125, 21.154046058654785, 21.693944931030273, 21.487951278686523, 21.607041358947754, 21.702051162719727, 21.41106128692627] checksum=1945715
EH_PERF IndexFormat binary=true save books=512 pages=96 median_ms=29.150009155273438 samples_ms=[29.359102249145508, 29.022932052612305, 28.735041618347168, 29.150009155273438, 31.915903091430664, 32.396912574768066, 29.070019721984863] checksum=1945715

## iPhone 6bd2285d
EH_PERF LibraryIndex load books=24 pages=32 median_ms=1.3560056686401367 samples_ms=[1.4050006866455078, 1.4429092407226562, 1.4040470123291016, 1.3560056686401367, 1.3380050659179688, 1.2999773025512695, 1.2999773025512695] checksum=65111
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.7009973526000977 samples_ms=[1.7609596252441406, 1.7110109329223633, 1.7080307006835938, 1.7009973526000977, 1.6509294509887695, 1.5740394592285156, 1.5870332717895508] checksum=65111
EH_PERF LibraryIndex load books=512 pages=96 median_ms=64.18800354003906 samples_ms=[63.909053802490234, 64.42403793334961, 64.12005424499512, 64.37599658966064, 64.38601016998291, 63.876986503601074, 64.18800354003906] checksum=3291251
EH_PERF LibraryIndex save books=512 pages=96 median_ms=65.37199020385742 samples_ms=[63.45701217651367, 64.65303897857666, 66.23494625091553, 65.11902809143066, 65.37199020385742, 65.57095050811768, 66.28501415252686] checksum=3291251

## iPhone 7338759f 独立
EH_PERF LibraryIndex load books=24 pages=32 median_ms=0.7529258728027344 samples_ms=[0.7929801940917969, 0.7529258728027344, 0.7320642471313477, 0.7359981536865234, 0.7780790328979492, 0.7250308990478516, 0.7610321044921875] checksum=44951
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.0269880294799805 samples_ms=[1.260995864868164, 1.0859966278076172, 1.0019540786743164, 0.9950399398803711, 1.0319948196411133, 1.0269880294799805, 0.9949207305908203] checksum=44951
EH_PERF LibraryIndex load books=512 pages=96 median_ms=21.466970443725586 samples_ms=[22.601008415222168, 21.559953689575195, 20.95198631286621, 21.189093589782715, 21.466970443725586, 21.342039108276367, 25.949954986572266] checksum=1953907
EH_PERF LibraryIndex save books=512 pages=96 median_ms=21.62301540374756 samples_ms=[21.708965301513672, 20.289063453674316, 21.8660831451416, 21.939992904663086, 21.62301540374756, 20.956039428710938, 20.732998847961426] checksum=1953907

## iPhone 7338759f 下载组
EH_PERF LibraryIndex load books=24 pages=32 median_ms=0.7590055465698242 samples_ms=[0.7590055465698242, 0.7749795913696289, 0.7259845733642578, 0.819087028503418, 0.782012939453125, 0.7539987564086914, 0.7479190826416016] checksum=44951
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.0390281677246094 samples_ms=[1.0390281677246094, 1.0329484939575195, 1.0360479354858398, 1.1109113693237305, 1.071929931640625, 1.0360479354858398, 1.0510683059692383] checksum=44951
EH_PERF LibraryIndex load books=512 pages=96 median_ms=21.533966064453125 samples_ms=[21.363019943237305, 23.182034492492676, 22.047996520996094, 23.734092712402344, 20.86806297302246, 21.432995796203613, 21.533966064453125] checksum=1953907
EH_PERF LibraryIndex save books=512 pages=96 median_ms=21.5989351272583 samples_ms=[20.811080932617188, 21.47996425628662, 21.937966346740723, 22.66991138458252, 21.628975868225098, 21.31795883178711, 21.5989351272583] checksum=1953907
EH_PERF LibraryStartup checked books=16 pages=4 median_ms=4.165053367614746 samples_ms=[4.611968994140625, 9.797930717468262, 3.5649538040161133, 4.221916198730469, 3.611922264099121, 4.165053367614746, 4.1610002517700195] checksum=64 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup clean books=16 pages=4 median_ms=2.586960792541504 samples_ms=[2.9009580612182617, 3.894925117492676, 2.4080276489257812, 2.586960792541504, 2.321004867553711, 2.7300119400024414, 2.562999725341797] checksum=64 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup first books=16 pages=4 median_ms=0.2739429473876953 samples_ms=[0.3389120101928711, 0.26595592498779297, 0.24998188018798828, 0.2739429473876953, 0.2599954605102539, 0.3039836883544922, 0.29098987579345703] checksum=64 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup checked books=128 pages=8 median_ms=18.679022789001465 samples_ms=[18.679022789001465, 31.76093101501465, 19.482970237731934, 17.940044403076172, 16.54493808746338, 16.644001007080078, 18.812060356140137] checksum=1024 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup clean books=128 pages=8 median_ms=13.568997383117676 samples_ms=[13.120889663696289, 16.777992248535156, 14.138936996459961, 13.88704776763916, 12.866020202636719, 13.004064559936523, 13.568997383117676] checksum=1024 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup first books=128 pages=8 median_ms=0.3859996795654297 samples_ms=[0.4240274429321289, 12.90595531463623, 0.40602684020996094, 0.3859996795654297, 0.3439188003540039, 0.35893917083740234, 0.3380775451660156] checksum=1024 publications=[2, 2, 2, 2, 2, 2, 2]

## iPad 6bd2285d
EH_PERF LibraryIndex load books=24 pages=32 median_ms=1.4129877090454102 samples_ms=[1.4269351959228516, 1.395106315612793, 1.4830827713012695, 1.4270544052124023, 1.4129877090454102, 1.3909339904785156, 1.3709068298339844] checksum=65111
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.7189979553222656 samples_ms=[1.8019676208496094, 1.7129182815551758, 1.7189979553222656, 1.7919540405273438, 1.7560720443725586, 1.7150640487670898, 1.6870498657226562] checksum=65111
EH_PERF LibraryIndex load books=512 pages=96 median_ms=70.26803493499756 samples_ms=[68.61603260040283, 68.15099716186523, 69.70298290252686, 70.44899463653564, 70.41001319885254, 71.00796699523926, 70.26803493499756] checksum=3291251
EH_PERF LibraryIndex save books=512 pages=96 median_ms=70.404052734375 samples_ms=[67.60895252227783, 67.85905361175537, 70.03200054168701, 70.404052734375, 71.10893726348877, 71.35307788848877, 70.76394557952881] checksum=3291251

## iPad 7338759f 独立
EH_PERF LibraryIndex load books=24 pages=32 median_ms=0.7469654083251953 samples_ms=[0.8469820022583008, 0.7499456405639648, 0.7300376892089844, 0.7990598678588867, 0.7129907608032227, 0.7159709930419922, 0.7469654083251953] checksum=44951
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.1360645294189453 samples_ms=[1.260995864868164, 1.1360645294189453, 1.1390447616577148, 3.0989646911621094, 1.096963882446289, 1.0700225830078125, 1.0780096054077148] checksum=44951
EH_PERF LibraryIndex load books=512 pages=96 median_ms=21.1869478225708 samples_ms=[21.422982215881348, 20.73192596435547, 21.667957305908203, 22.406935691833496, 20.932912826538086, 21.1869478225708, 20.48802375793457] checksum=1953907
EH_PERF LibraryIndex save books=512 pages=96 median_ms=27.778029441833496 samples_ms=[27.590036392211914, 27.655959129333496, 27.778029441833496, 28.694987297058105, 27.72510051727295, 28.948068618774414, 27.902960777282715] checksum=1953907

## iPad 7338759f 下载组
EH_PERF LibraryIndex load books=24 pages=32 median_ms=0.7669925689697266 samples_ms=[0.8310079574584961, 0.7669925689697266, 0.7290840148925781, 0.7649660110473633, 0.738978385925293, 0.7849931716918945, 0.8820295333862305] checksum=44951
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.1620521545410156 samples_ms=[1.1448860168457031, 1.1219978332519531, 1.145005226135254, 1.170039176940918, 1.1620521545410156, 1.3270378112792969, 1.5300512313842773] checksum=44951
EH_PERF LibraryIndex load books=512 pages=96 median_ms=21.638989448547363 samples_ms=[21.072983741760254, 22.104978561401367, 21.2479829788208, 21.638989448547363, 21.05700969696045, 22.58002758026123, 21.68405055999756] checksum=1953907
EH_PERF LibraryIndex save books=512 pages=96 median_ms=29.341936111450195 samples_ms=[31.913042068481445, 29.458999633789062, 28.28502655029297, 29.107093811035156, 29.53505516052246, 28.110980987548828, 29.341936111450195] checksum=1953907
EH_PERF LibraryStartup checked books=16 pages=4 median_ms=4.028916358947754 samples_ms=[4.028916358947754, 3.782987594604492, 3.764986991882324, 7.806062698364258, 7.579922676086426, 3.6350488662719727, 5.141973495483398] checksum=64 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup clean books=16 pages=4 median_ms=2.7480125427246094 samples_ms=[2.557992935180664, 2.7480125427246094, 2.5789737701416016, 6.013989448547363, 12.835979461669922, 2.09200382232666, 10.836958885192871] checksum=64 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup first books=16 pages=4 median_ms=0.3209114074707031 samples_ms=[0.3209114074707031, 0.2739429473876953, 0.2880096435546875, 0.5240440368652344, 0.6469488143920898, 0.26702880859375, 0.4609823226928711] checksum=64 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup checked books=128 pages=8 median_ms=17.22395420074463 samples_ms=[16.291022300720215, 17.261028289794922, 18.2650089263916, 16.137003898620605, 17.22395420074463, 18.133997917175293, 15.815019607543945] checksum=1024 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup clean books=128 pages=8 median_ms=11.941909790039062 samples_ms=[11.587977409362793, 12.423992156982422, 11.941909790039062, 11.345982551574707, 12.053966522216797, 12.604951858520508, 10.975003242492676] checksum=1024 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup first books=128 pages=8 median_ms=0.3910064697265625 samples_ms=[0.3910064697265625, 0.34797191619873047, 0.44095516204833984, 0.3800392150878906, 0.44095516204833984, 0.4889965057373047, 0.3820657730102539] checksum=1024 publications=[2, 2, 2, 2, 2, 2, 2]
```

</details>
