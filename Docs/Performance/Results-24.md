# 第二十四组：首页本地封面按横条批量校验

## 问题和方案

[第二十三组](Results-23.md)解决了快照判等与内存键的问题，但每次构造书架标签可能先对 Downloads 做一次独立的根目录认证，包括定位 Documents、标准化、获取目录资源属性、解析父子路径、打开和关闭根。12 张本地封面会重复 12 遍，尤其影响 iPad 的频繁进度更新。试验保留逐本校验，不在 SwiftUI 状态里缓存长期有效的路径。

1. `HomeShelf` 先按原顺序去重、最多取 12 本，再按 gid 取其中的封面描述符。只有确实存在待验证的本地封面才访问根。每次横条求值最多验证一次根、打开一次描述符；`withRoot`、`openat`、`fstatat` 全部同步，无挂起点，根和书目录描述符分别用 defer 关闭，不存入视图或模型。若根目录打开失败则整条没有本地快照。单本检查失败不影响其余书，仍按原策略回退。完整书架仍通过单书 API 懒取，其他路径不变。
2. 不依赖条目相等性、目录时间或整个书架版本来跳过读取。文件夹和文件均须合法的单个分量，拒绝符号链接，封面必须为普通文件。按照文件设备、inode、修改时间和大小构建版本；是否仅使用内存缓存仍由封面名决定，即使文件失效也不变。没有删减菜单、选择、打开、滚动定位、下载状态发布或继续阅读更新。
3. 代价：最多两张 12 项临时字典，向按钮捕获快照，检查从标签构造提前到横条求值。单张图可能没有收益，根目录出错会统一回退至下次刷新。仍有主线程 I/O，不是无锁或异步加载；仍不能检测保留全部 stat 信息的原地改写，或根检查后再替换路径的并发竞态。

## 验证设计

- Xcode 27.3、arm64 Release 测试宿主，隔离 iPhone 18 Pro / 27.0 和 iPad mini A17 Pro / 26.5 模拟器，无用户数据或网络。未同时构建和测量。
- `testShelfSnapshotBatchIsBoundedAndRechecksChangedPaths`：16 本中只取首 12 个唯一 ID，验证无下载、无书、相同路径原子替换、书目录链接、路径越界、无文件名、无条目、封面链接、封面移除和重建。每个结果与单独校验比较，包含失败时的标签策略。
- `testShelfSnapshotBenchmark`：同一二进制、同一组 12 个 ID，分别有 1 / 6 / 12 个本地文件，逐本独立检查对照批量校验；每轮各处理 24 次横条，交替先后顺序，预热一次、正式八次，计时包含 24 次快照字典核对。逐本对照与第 23 组共用单本校验路径，但不含 SwiftUI，额外构造同一种字典以比较结果；不是进程时间。
- 宿主的 HomePNG、HomeUI 场景与[第十八组](Results-18.md#测量口径)相同，真实 HomeView 纳入十二本横条，测挂载到布局及非可见任务连续六次切换状态并强制同步布局。每场景预热一次，正式五次，原始数据含校验值。不是完整启动或帧率。

## 等值发布时的实际封面

只检查内存键不够。新增测试直接在真实 HomeView 上画 12 本，第一本放红色 PNG。待窗口像素为红后，以原子替换写蓝图，保留原路径和整份模型不变，再发送同一份 itemsUpdated。把窗口截图缩至 96 × 96，红蓝通道分别计数，要求新颜色超过 60 个像素且旧颜色少于 30 个。没有保存个人图像。这里模拟的是已收到通知的 UI，不覆盖文件系统事件源或自动同步延迟。

修复前，即使强制 layout，仍可复现已显示红色、替换后窗口一直红色（末次红 472、蓝 0）。诊断中单书版本确实发生变化，Kingfisher 读出的蓝色成功回调却出现在窗口超时之后；单给图片设置 id 无效，诊断插桩和 id 均已移除。TCA 对相等数组可能不派发属性变更，且 SwiftUI 也可以跳过相同输入的子树。因此每次 items 赋值同时增加 shelfRevision，显式传给最近下载和有本地项的继续阅读横条，**不作为视图 id**，不通过销毁横条触发重排。两设备像素测试通过。代价是即使更新来自不展示的下载，也会强制重新计算书架；还影响 State 的合成相等判断，需要进一步缩小失效范围。完整页和通用书库没有加入这个额外信号，不能外推它们也已完成同路径替换验证。

## 数据

本地代码 `126bca76`，前组为 `5212e179` [首轮](Results-23.md#宿主与回归)。单位 ms。先 iPhone 再 iPad。各设备同构建文件微测可直接对比；与前组的 UI 为跨轮数据，不能当作随机交错 A/B。

| 场景 | iPhone 前组 | iPhone 本组 | iPad 前组 | iPad 本组 |
| --- | ---: | ---: | ---: | ---: |
| HomePNG mount n=256 | 38.020 | 37.263 | 34.970 | 37.238 |
| HomePNG progress n=256 | 5.859 | 31.149 | 21.749 | 16.290 |
| HomePNG mount n=4096 | 41.253 | 32.528 | 36.840 | 32.480 |
| HomePNG progress n=4096 | 11.870 | 20.087 | 28.650 | 20.435 |
| HomeUI mount n=256 | 33.033 | 30.099 | 30.675 | 32.009 |
| HomeUI progress n=256 | 3.292 | 10.590 | 10.301 | 10.565 |
| HomeUI mount n=4096 | 30.189 | 29.938 | 31.687 | 31.087 |
| HomeUI progress n=4096 | 8.376 | 15.677 | 16.484 | 15.265 |
| ShelfFiles oneByOne n=1 |  | 3.300 |  | 3.036 |
| ShelfFiles batch n=1 |  | 3.167 |  | 3.081 |
| ShelfFiles oneByOne n=6 |  | 19.279 |  | 17.776 |
| ShelfFiles batch n=6 |  | 5.387 |  | 5.268 |
| ShelfFiles oneByOne n=12 |  | 39.334 |  | 37.275 |
| ShelfFiles batch n=12 |  | 8.242 |  | 8.156 |

- 12 本批量校验本身约 4.77× / 4.57×，单本相近。iPad 的有图 6 次更新缩短约 5.5 / 8.2 ms；iPhone 却从 5.86 / 11.87 增至 31.15 / 20.09 ms，无图也变慢。不能把微测当成总体优化。保留文件正确性改进，下一轮要定位额外失效、对照仅在相等发布时补通知的方案，再量化真实进程影响。当前 4096 项有图挂载 32.53 / 32.48 ms，对比[第十八组](Results-18.md)的 181 为 88.88 / 82.07 ms；属多轮积累、跨批，尚不足 10 倍。
- 较早批量实现的扩展回归 27.0 / 26.5 分别通过 37 / 38 项，另各跳过 6 个计时用例。一次 iPhone 计时运行在 UIWindowScene 尚未连接时失败两项；已在宿主计时前等待前台 scene，最多约 4 秒，超时仍失败。最终加入发布修复后两设备各跑 PerfShelfTests 和 PerfLibraryTests，16 项中 10 项通过、6 项开关跳过，另各 5 项计时通过。扩展回归、反序和进程测量需在最终实现上重跑。

<details>
<summary>最终宿主计时，先 iPhone 后 iPad</summary>

```text
EH_PERF HomePNG mount n=256 median_ms=37.26262494456023 samples_ms=[43.02099999040365, 37.26262494456023, 36.446041660383344, 45.04904162604362, 32.52616664394736] checksum=1100
EH_PERF HomePNG progress n=256 median_ms=31.14866663236171 samples_ms=[28.710583341307938, 35.04366672132164, 38.92116667702794, 31.14866663236171, 15.431416686624289] checksum=1100
EH_PERF HomePNG mount n=4096 median_ms=32.52750006504357 samples_ms=[33.96845830138773, 31.54029161669314, 32.52750006504357, 40.09745828807354, 31.12270834390074] checksum=17555
EH_PERF HomePNG progress n=4096 median_ms=20.087083335965872 samples_ms=[19.812708371318877, 19.13208339828998, 22.926375037059188, 20.087083335965872, 22.623291704803705] checksum=17555
EH_PERF HomeUI mount n=256 median_ms=30.0994582939893 samples_ms=[29.036625055596232, 30.0994582939893, 33.08816673234105, 29.495749971829355, 32.52762497868389] checksum=1100
EH_PERF HomeUI progress n=256 median_ms=10.589875048026443 samples_ms=[10.393041651695967, 10.638624895364046, 10.589875048026443, 10.4514166014269, 11.40058331657201] checksum=1100
EH_PERF HomeUI mount n=4096 median_ms=29.938124935142696 samples_ms=[38.80608326289803, 29.938124935142696, 28.887791675515473, 34.296166617423296, 28.43499998562038] checksum=17555
EH_PERF HomeUI progress n=4096 median_ms=15.676875016652048 samples_ms=[15.766208292916417, 15.676875016652048, 17.73995824623853, 15.206708339974284, 14.964333269745111] checksum=17555
EH_PERF ShelfFiles oneByOne n=1 repeats=24 median_ms=3.2997499220073223 samples_ms=[3.3847499871626496, 3.3259999472647905, 3.1640833476558328, 3.273499896749854, 3.0623750062659383, 3.0597917502745986, 3.339499933645129, 3.4619165817275643]
EH_PERF ShelfFiles batch n=1 repeats=24 median_ms=3.166583366692066 samples_ms=[3.3897500252351165, 3.2289583468809724, 3.155000042170286, 3.178166691213846, 3.063624957576394, 3.0539999715983868, 3.1979166669771075, 3.1472499249503016]
EH_PERF ShelfFiles oneByOne n=6 repeats=24 median_ms=19.279166648630053 samples_ms=[19.292374956421554, 18.28708336688578, 18.695999984629452, 20.206791698001325, 20.267749903723598, 18.856458365917206, 19.26595834083855, 21.26625005621463]
EH_PERF ShelfFiles batch n=6 repeats=24 median_ms=5.387250042986125 samples_ms=[5.592583445832133, 5.332958418875933, 5.736791645176709, 5.2833749214187264, 5.441541667096317, 5.046791746281087, 5.051166634075344, 5.810916656628251]
EH_PERF ShelfFiles oneByOne n=12 repeats=24 median_ms=39.33418745873496 samples_ms=[39.10679160617292, 39.561583311297, 39.00887502823025, 37.64712507836521, 42.46604174841195, 38.99475000798702, 44.002041686326265, 42.57883329410106]
EH_PERF ShelfFiles batch n=12 repeats=24 median_ms=8.242499956395477 samples_ms=[8.723958279006183, 7.882750011049211, 8.13195831142366, 8.153666625730693, 7.955249981023371, 8.340374915860593, 8.33133328706026, 12.198166688904166]

EH_PERF HomePNG mount n=256 median_ms=37.23779157735407 samples_ms=[51.21199996210635, 37.538375006988645, 34.913958283141255, 35.367333330214024, 37.23779157735407] checksum=1100
EH_PERF HomePNG progress n=256 median_ms=16.289500053972006 samples_ms=[16.289500053972006, 15.129208448342979, 15.960666700266302, 18.683041562326252, 17.529499949887395] checksum=1100
EH_PERF HomePNG mount n=4096 median_ms=32.479541609063745 samples_ms=[37.989541655406356, 32.867416623048484, 32.479541609063745, 30.591291608288884, 31.866874895058572] checksum=17555
EH_PERF HomePNG progress n=4096 median_ms=20.43516666162759 samples_ms=[19.440583419054747, 20.43516666162759, 18.407458323054016, 25.74720827396959, 20.868125022388995] checksum=17555
EH_PERF HomeUI mount n=256 median_ms=32.008666661567986 samples_ms=[29.770583263598382, 29.55508336890489, 32.24633343052119, 32.008666661567986, 32.156416680663824] checksum=1100
EH_PERF HomeUI progress n=256 median_ms=10.56475006043911 samples_ms=[10.196999995969236, 10.56475006043911, 11.618416639976203, 10.365250054746866, 11.496499995701015] checksum=1100
EH_PERF HomeUI mount n=4096 median_ms=31.087166629731655 samples_ms=[31.087166629731655, 31.544666620902717, 31.515458365902305, 29.340874985791743, 29.426124994643033] checksum=17555
EH_PERF HomeUI progress n=4096 median_ms=15.264749992638826 samples_ms=[16.279125004075468, 15.264749992638826, 14.843083336018026, 14.847708400338888, 15.588583308272064] checksum=17555
EH_PERF ShelfFiles oneByOne n=1 repeats=24 median_ms=3.036229172721505 samples_ms=[3.03333334159106, 3.03033331874758, 3.0023333383724093, 3.2432916341349483, 3.107749973423779, 3.2896249322220683, 3.008625004440546, 3.03912500385195]
EH_PERF ShelfFiles batch n=1 repeats=24 median_ms=3.0811874894425273 samples_ms=[3.2965834252536297, 3.1146666733548045, 3.0067915795370936, 3.181458334438503, 3.1429583905264735, 3.04770830553025, 3.0402500415220857, 3.0115415574982762]
EH_PERF ShelfFiles oneByOne n=6 repeats=24 median_ms=17.776041699107736 samples_ms=[17.774666659533978, 17.862000036984682, 17.777416738681495, 17.152833403088152, 17.895833356305957, 17.682333360426128, 21.636833320371807, 17.573124961927533]
EH_PERF ShelfFiles batch n=6 repeats=24 median_ms=5.268166656605899 samples_ms=[5.311208311468363, 5.050249979831278, 5.214083357714117, 5.225125001743436, 5.0945833791047335, 5.464625079184771, 5.332541652023792, 5.749749951064587]
EH_PERF ShelfFiles oneByOne n=12 repeats=24 median_ms=37.27460413938388 samples_ms=[36.76537505816668, 37.50887489877641, 36.32695833221078, 37.1240833774209, 37.415375001728535, 37.46270830743015, 37.13383327703923, 38.187791709788144]
EH_PERF ShelfFiles batch n=12 repeats=24 median_ms=8.156166644766927 samples_ms=[8.650208357721567, 8.133583352901042, 8.156916592270136, 8.155416697263718, 8.121541701257229, 8.494916721247137, 8.172166650183499, 8.095166645944118]
```
</details>

## 复现

按[工作记录](README.md#复现)准备专用模拟器和构建。各设备串行执行：

```bash
bash Docs/Performance/run.sh new test PerfShelfTests PerfLibraryTests
bash Docs/Performance/run.sh new measure PerfLibraryTests
# 扩展回归，iPad 另追加 ReadingLibraryTests/testLibraryResizingOnIPad
bash Docs/Performance/run.sh new test PerfLibraryTests PerfShelfTests ReadingLibraryTests/testHomeShelfDeduplicatesBeforeLimitingAndKeepsOrder ReadingLibraryTests/testHomeDismissalKeepsIndependentTabsAndSkipsDisabledRequests ReadingLibraryTests/testReaderEntryImmediatelyPublishesOneBookAcrossWindows ReadingLibraryTests/testContinueReadingSelectionRestoresTabBar ReadingLibraryTests/testPageJumpBoundsAndHomePreferences ReadingLibraryTests/testLibraryAggregationAndRecentCutoff ReadingLibraryTests/testBookNeighborsRespectGroupOrderAndExcludeTasks ReadingLibraryTests/testDeletingDownloadsClosesOnlyTheMatchingDetail ReadingLibraryTests/testLegacyGroupsAndCoverMoves ReadingLibraryTests/testLibraryScreensAtDeviceWidth DownloadGroupTests DownloadGroupPresentationTests PerfGridTests/testGridUpdatesKeepLatestActionsAndSameIDMetadata PerfDatabaseTests/testGalleryListSnapshotSeparatesContentFromIdentity ReadingLibraryTests/testSharePresentsAgainWhenPreviewIsDismissed ReaderToolbarTests/testReaderChromeIgnoresShelfTint PerfDownloadsTests/testSinglePageLookupAndDirectoryLinkBoundary ReadingLibraryTests/testLibraryReconcilesMissingPagesAndCoverOnlyLayout ReadingLibraryTests/testDetailDownloadButtonKeepsItsSizeThroughStatusChanges ReadingLibraryTests/testProgressUpgradeBookmarksAndHistoryClearSurviveReload
```
