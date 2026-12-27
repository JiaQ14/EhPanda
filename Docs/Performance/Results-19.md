# 第十九组：书库首值、增量核对和真实索引文件

## 结论

对照 `6bd2285d`，不是单个修改的消融。128 本一组时，收到首份书库后移出一本，通过 CacheReducer 得到正确结果，在 27.0 为 **115.52 → 18.91 ms**，26.5 为 **101.46 → 21.92 ms**。每次两次状态，下游不必再处理一份重复首值。新系统首值在小库至多快约 0.13 ms，不能声称解决了所有启动等待。无变动主动刷新中，只有 27.0 小组的一轮超过 10×，该组旧版波动明显。上一轮之前已有延迟构建本地图像 URL、避免写入未变动索引、精简排序键和按书通知；下表是它们与[此次变化](Downloads.md#第五轮书库启动和目录复用)叠加的结果。

## 方法

- Xcode 27.3，模拟器 Release，四次运行依次为 27.0 基线、新版，26.5 新版、基线。同一时刻只跑一组。每项先做一次预热，再计 7 次，表内是中位数，保留离群点。不开真机、不加载个人数据，只有空测试容器与合成输入。无网络请求。
- `testLibraryIndexBenchmark`：`GalleryCacheLibraryIndexStore` 在临时目录编码并原子替换，再马上用生产解码读取。24 × 32 和 512 × 96 个文件名和 UUID，日期、指纹及封面。表中校验值为磁盘字节数，**另在计时外逐次断言反序列化对象与原对象完整相等**。不计真实图片。读路径没改；小库反而慢 0.015/0.049 ms，应按无明确收益处理。大库读仍约 62–65 ms，只读到 Codable 值，尚无目录规范化、UI。大库写约 1.23× 来自前面取消整库索引键排序，不是编码开销已经消失。
- `testLibraryStartupBenchmark`：使用真实 GalleryCacheManager、Downloads、每页 1 字节和完整 JSON 清单。先导入，随后每次间隔 650 ms 让上一次的文件通知去抖（400 ms）结束。先测无变动直接刷新 `clean`。再建新 Store、使用真实下载依赖及空分组测试依赖，关闭自动续传。计时从 `.onAppear` 到 Reducer 应用首份快照为 `first`，然后由测试观察者把一个目录原子移到同容器的临时目录，直到显示移除结果为 `checked`。后者包括前者、一次移动、增量检查、写入索引和消费结果；不能相加。每个 Store 等到核对后才取消，检查排序后的全部 ID、初值数目和最终页数。各组按最终本数标记，含预热从 24/136 本开始，测量时每次首值依次有 23…17 / 135…129 本。校验值为末次结果的总页数；publications 是从开始到核对后为止的状态通知次数，不含更晚的文件观察通知。**已在内存里的索引**，不是 App 冷启动或首帧。两类保存均未预留任务写入或实际联网的成本。
- 实验修正：起初在创建 Store 前删除文件，256×32 基线 8 次全部、缩至 128×8 仍有 3 次在首值之前被文件观察者核对，导致“首值包含旧书”前提不成立。废弃这两次尝试，改为在第一条状态已到达后移动并等待上次文件事件。第一次共用 URL 还会在原子替换后从 Foundation 取到上一次文件大小；改成分文件并直接读取 Data.count，重新计时。没有用错误的校验值计算倍数。

## iPhone 18 Pro / 27.0

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 24 本 × 32 页：索引读 | 1.372 | 1.387 | 0.99× | 65111 |
| 24 本 × 32 页：索引写 | 1.679 | 1.503 | 1.12× | 65111 |
| 512 本 × 96 页：索引读 | 62.676 | 61.985 | 1.01× | 3291251 |
| 512 本 × 96 页：索引写 | 63.400 | 51.663 | 1.23× | 3291251 |
| 16 本 × 4 页：进入至核对后 | 23.651 | 3.910 | 6.05× | 64 |
| 16 本 × 4 页：无变动刷新 | 30.306 | 2.376 | 12.76× | 64 |
| 16 本 × 4 页：首值 | 0.397 | 0.267 | 1.49× | 64 |
| 128 本 × 8 页：进入至核对后 | 115.524 | 18.914 | 6.11× | 1024 |
| 128 本 × 8 页：无变动刷新 | 115.071 | 16.255 | 7.08× | 1024 |
| 128 本 × 8 页：首值 | 0.723 | 0.424 | 1.71× | 1024 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF LibraryIndex load books=24 pages=32 median_ms=1.3719797134399414 samples_ms=[1.4081001281738281, 1.4170408248901367, 1.3380050659179688, 1.3000965118408203, 1.314997673034668, 1.3790130615234375, 1.3719797134399414] checksum=65111
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.6789436340332031 samples_ms=[1.757979393005371, 1.6789436340332031, 1.6989707946777344, 1.611948013305664, 1.607060432434082, 1.6880035400390625, 1.6449689865112305] checksum=65111
EH_PERF LibraryIndex load books=512 pages=96 median_ms=62.67595291137695 samples_ms=[61.22398376464844, 63.21299076080322, 62.67595291137695, 62.43395805358887, 63.49194049835205, 62.500953674316406, 62.97099590301514] checksum=3291251
EH_PERF LibraryIndex save books=512 pages=96 median_ms=63.4000301361084 samples_ms=[61.79499626159668, 62.14404106140137, 63.44103813171387, 63.99095058441162, 63.4000301361084, 63.8890266418457, 63.22896480560303] checksum=3291251
EH_PERF LibraryStartup checked books=16 pages=4 median_ms=23.65100383758545 samples_ms=[20.316004753112793, 15.053033828735352, 40.39299488067627, 32.28294849395752, 16.746997833251953, 23.65100383758545, 39.656996726989746] checksum=64 publications=[2, 3, 3, 2, 3, 2, 3]
EH_PERF LibraryStartup clean books=16 pages=4 median_ms=30.305981636047363 samples_ms=[42.97196865081787, 37.59896755218506, 24.67203140258789, 43.37608814239502, 30.305981636047363, 25.390028953552246, 19.778966903686523] checksum=64 publications=[2, 3, 3, 2, 3, 2, 3]
EH_PERF LibraryStartup first books=16 pages=4 median_ms=0.39696693420410156 samples_ms=[0.39696693420410156, 0.370025634765625, 20.83301544189453, 0.5990266799926758, 0.3180503845214844, 0.33605098724365234, 21.47495746612549] checksum=64 publications=[2, 3, 3, 2, 3, 2, 3]
EH_PERF LibraryStartup checked books=128 pages=8 median_ms=115.5240535736084 samples_ms=[111.86504364013672, 167.43898391723633, 108.06405544281006, 115.5240535736084, 137.4359130859375, 116.50800704956055, 112.7389669418335] checksum=1024 publications=[3, 3, 3, 3, 3, 3, 3]
EH_PERF LibraryStartup clean books=128 pages=8 median_ms=115.07093906402588 samples_ms=[115.07093906402588, 115.26107788085938, 117.1189546585083, 112.3960018157959, 123.24798107147217, 103.19197177886963, 108.64007472991943] checksum=1024 publications=[3, 3, 3, 3, 3, 3, 3]
EH_PERF LibraryStartup first books=128 pages=8 median_ms=0.7230043411254883 samples_ms=[0.7320642471313477, 0.8820295333862305, 0.7230043411254883, 0.7120370864868164, 1.641988754272461, 0.7090568542480469, 0.6219148635864258] checksum=1024 publications=[3, 3, 3, 3, 3, 3, 3]

EH_PERF LibraryIndex load books=24 pages=32 median_ms=1.3870000839233398 samples_ms=[1.4939308166503906, 1.3870000839233398, 1.3970136642456055, 1.3610124588012695, 1.3170242309570312, 1.4020204544067383, 1.3289451599121094] checksum=65111
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.50299072265625 samples_ms=[1.5670061111450195, 1.5369653701782227, 1.5369653701782227, 1.4579296112060547, 1.4820098876953125, 1.4300346374511719, 1.50299072265625] checksum=65111
EH_PERF LibraryIndex load books=512 pages=96 median_ms=61.985015869140625 samples_ms=[62.05606460571289, 62.33203411102295, 61.929941177368164, 62.4769926071167, 61.86807155609131, 61.16199493408203, 61.985015869140625] checksum=3291251
EH_PERF LibraryIndex save books=512 pages=96 median_ms=51.66304111480713 samples_ms=[52.693963050842285, 52.42598056793213, 51.66304111480713, 51.409006118774414, 51.34701728820801, 51.355957984924316, 51.7040491104126] checksum=3291251
EH_PERF LibraryStartup checked books=16 pages=4 median_ms=3.910064697265625 samples_ms=[4.243016242980957, 3.9730072021484375, 3.6649703979492188, 3.806948661804199, 3.5070180892944336, 3.910064697265625, 4.481077194213867] checksum=64 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup clean books=16 pages=4 median_ms=2.375960350036621 samples_ms=[2.5609731674194336, 2.4480819702148438, 2.3239850997924805, 2.375960350036621, 2.6710033416748047, 2.364039421081543, 2.126932144165039] checksum=64 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup first books=16 pages=4 median_ms=0.26702880859375 samples_ms=[0.2969503402709961, 0.25093555450439453, 0.2319812774658203, 0.26094913482666016, 0.27108192443847656, 0.26702880859375, 0.3370046615600586] checksum=64 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup checked books=128 pages=8 median_ms=18.914103507995605 samples_ms=[19.393086433410645, 18.02504062652588, 18.133997917175293, 18.861055374145508, 20.062923431396484, 36.49699687957764, 18.914103507995605] checksum=1024 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup clean books=128 pages=8 median_ms=16.25502109527588 samples_ms=[12.367963790893555, 12.52293586730957, 13.698101043701172, 23.56696128845215, 17.245888710021973, 17.64810085296631, 16.25502109527588] checksum=1024 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup first books=128 pages=8 median_ms=0.4239082336425781 samples_ms=[0.45108795166015625, 0.38504600524902344, 0.3669261932373047, 0.3991127014160156, 0.4239082336425781, 14.44101333618164, 0.4240274429321289] checksum=1024 publications=[2, 2, 2, 2, 2, 2, 2]
```
</details>

## iPhone 17 Pro / 26.5

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 24 本 × 32 页：索引读 | 1.473 | 1.522 | 0.97× | 65111 |
| 24 本 × 32 页：索引写 | 1.718 | 1.583 | 1.09× | 65111 |
| 512 本 × 96 页：索引读 | 70.137 | 65.370 | 1.07× | 3291251 |
| 512 本 × 96 页：索引写 | 69.166 | 56.157 | 1.23× | 3291251 |
| 16 本 × 4 页：进入至核对后 | 13.761 | 3.695 | 3.72× | 64 |
| 16 本 × 4 页：无变动刷新 | 14.831 | 2.507 | 5.92× | 64 |
| 16 本 × 4 页：首值 | 0.312 | 0.298 | 1.05× | 64 |
| 128 本 × 8 页：进入至核对后 | 101.456 | 21.920 | 4.63× | 1024 |
| 128 本 × 8 页：无变动刷新 | 108.887 | 26.595 | 4.09× | 1024 |
| 128 本 × 8 页：首值 | 0.691 | 0.539 | 1.28× | 1024 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF LibraryIndex load books=24 pages=32 median_ms=1.473069190979004 samples_ms=[1.4890432357788086, 1.5120506286621094, 1.8939971923828125, 1.4710426330566406, 1.4289617538452148, 1.4700889587402344, 1.473069190979004] checksum=65111
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.7180442810058594 samples_ms=[1.777052879333496, 1.7719268798828125, 2.0929574966430664, 1.7009973526000977, 1.7180442810058594, 1.701951026916504, 1.690983772277832] checksum=65111
EH_PERF LibraryIndex load books=512 pages=96 median_ms=70.13702392578125 samples_ms=[72.27694988250732, 71.57397270202637, 70.60098648071289, 67.97504425048828, 70.13702392578125, 69.26906108856201, 68.79603862762451] checksum=3291251
EH_PERF LibraryIndex save books=512 pages=96 median_ms=69.16594505310059 samples_ms=[71.51305675506592, 72.95501232147217, 65.9559965133667, 66.78199768066406, 67.81899929046631, 71.36702537536621, 69.16594505310059] checksum=3291251
EH_PERF LibraryStartup checked books=16 pages=4 median_ms=13.760924339294434 samples_ms=[13.760924339294434, 28.661012649536133, 14.660000801086426, 13.064026832580566, 11.857986450195312, 11.576056480407715, 14.819025993347168] checksum=64 publications=[3, 3, 3, 2, 2, 2, 3]
EH_PERF LibraryStartup clean books=16 pages=4 median_ms=14.830946922302246 samples_ms=[28.133034706115723, 14.830946922302246, 15.308976173400879, 13.669967651367188, 12.978911399841309, 11.770963668823242, 22.176027297973633] checksum=64 publications=[3, 3, 3, 2, 2, 2, 3]
EH_PERF LibraryStartup first books=16 pages=4 median_ms=0.31197071075439453 samples_ms=[0.31197071075439453, 14.411091804504395, 0.3559589385986328, 0.2859830856323242, 0.29098987579345703, 0.2809762954711914, 0.36907196044921875] checksum=64 publications=[3, 3, 3, 2, 2, 2, 3]
EH_PERF LibraryStartup checked books=128 pages=8 median_ms=101.45604610443115 samples_ms=[103.0360460281372, 106.90891742706299, 108.428955078125, 97.87499904632568, 101.45604610443115, 95.57497501373291, 96.88305854797363] checksum=1024 publications=[3, 3, 3, 3, 3, 3, 3]
EH_PERF LibraryStartup clean books=128 pages=8 median_ms=108.88707637786865 samples_ms=[132.32898712158203, 115.3709888458252, 108.41000080108643, 108.88707637786865, 100.40104389190674, 119.07696723937988, 97.74196147918701] checksum=1024 publications=[3, 3, 3, 3, 3, 3, 3]
EH_PERF LibraryStartup first books=128 pages=8 median_ms=0.6909370422363281 samples_ms=[0.6849765777587891, 0.6959438323974609, 0.7829666137695312, 1.1789798736572266, 0.6730556488037109, 0.6909370422363281, 0.6580352783203125] checksum=1024 publications=[3, 3, 3, 3, 3, 3, 3]

EH_PERF LibraryIndex load books=24 pages=32 median_ms=1.5219449996948242 samples_ms=[1.6330480575561523, 1.5219449996948242, 1.5488862991333008, 1.6750097274780273, 1.5109777450561523, 1.3689994812011719, 1.3599395751953125] checksum=65111
EH_PERF LibraryIndex save books=24 pages=32 median_ms=1.583099365234375 samples_ms=[1.7609596252441406, 1.5560388565063477, 1.583099365234375, 1.672983169555664, 1.746058464050293, 1.580953598022461, 1.4600753784179688] checksum=65111
EH_PERF LibraryIndex load books=512 pages=96 median_ms=65.36996364593506 samples_ms=[67.83008575439453, 65.81401824951172, 65.36996364593506, 64.12601470947266, 64.99409675598145, 64.03899192810059, 65.68098068237305] checksum=3291251
EH_PERF LibraryIndex save books=512 pages=96 median_ms=56.15699291229248 samples_ms=[57.59692192077637, 55.9689998626709, 55.89795112609863, 56.18095397949219, 53.665995597839355, 56.15699291229248, 56.38992786407471] checksum=3291251
EH_PERF LibraryStartup checked books=16 pages=4 median_ms=3.6950111389160156 samples_ms=[3.876924514770508, 3.6950111389160156, 4.522085189819336, 3.6150217056274414, 4.873991012573242, 3.4101009368896484, 3.263115882873535] checksum=64 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup clean books=16 pages=4 median_ms=2.5069713592529297 samples_ms=[2.642035484313965, 2.5540590286254883, 2.623915672302246, 2.382040023803711, 2.5069713592529297, 2.14993953704834, 2.010941505432129] checksum=64 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup first books=16 pages=4 median_ms=0.2980232238769531 samples_ms=[0.2759695053100586, 0.32699108123779297, 0.3800392150878906, 0.2899169921875, 0.42700767517089844, 0.2980232238769531, 0.2930164337158203] checksum=64 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup checked books=128 pages=8 median_ms=21.919965744018555 samples_ms=[22.657036781311035, 22.534966468811035, 22.39406108856201, 21.893978118896484, 21.82304859161377, 21.919965744018555, 19.565939903259277] checksum=1024 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup clean books=128 pages=8 median_ms=26.594996452331543 samples_ms=[30.27200698852539, 26.594996452331543, 27.7329683303833, 19.299030303955078, 31.7840576171875, 20.904064178466797, 17.399072647094727] checksum=1024 publications=[2, 2, 2, 2, 2, 2, 2]
EH_PERF LibraryStartup first books=128 pages=8 median_ms=0.538945198059082 samples_ms=[0.5170106887817383, 0.538945198059082, 0.5619525909423828, 0.46896934509277344, 0.5500316619873047, 0.5559921264648438, 0.44596195220947266] checksum=1024 publications=[2, 2, 2, 2, 2, 2, 2]
```
</details>

## 验证与复查

- 两个手机模拟器各执行 89 项，79 通过、10 项未开启计时跳过、0 失败。另用脚本重跑下载组全部 9 个特殊用例，两个系统均通过；128 本进入到核对后分别为 18.36、22.24 ms，无变动刷新 13.27、26.43 ms。计时对照后只加强夹具失败清理并增加脏清单测试，生产实现未变化。iPad mini 27.0 另跑 PerfDownloadsTests、DownloadGroupPresentationTests 和 GalleryCacheLibraryIndexTests，31 通过、9 项跳过、0 失败。
- 新测试在刷新和恢复两个阶段分别用可控的流阻塞，验证首值仅一次、刷新失败仍按开关恢复、同 ID 替换、恢复时手工导入及连续进入；两个 Store 订阅和取消、取消慢刷新时不再启动恢复；非法页码和多余 UUID、错误 URL 清理，活动状态恢复标志、重复核对以及目录被替换为符号链接。已有测试覆盖真实队列和手工增删、索引丢失重建、跨窗口观察、失效及替换。
- 按 [README](README.md#复现) 建基线与新版，选择独立的空模拟器并设置 PERF_ROOT、PERF_SIM。脚本 measure 包含其他下载用例。要只跑两项可对脚本生成的 Metrics.xctestrun 选 `PerfDownloadsTests/testLibraryIndexBenchmark` 和 `PerfDownloadsTests/testLibraryStartupBenchmark`。

```bash
bash Docs/Performance/run.sh base measure PerfDownloadsTests
bash Docs/Performance/run.sh new measure PerfDownloadsTests
bash Docs/Performance/run.sh new test PerfDownloadsTests GalleryCacheLibraryIndexTests JHenTaiCacheImporterTests DownloadGroupTests DownloadGroupPresentationTests GalleryCacheActivityUnitProgressTests PerfShelfTests ReadingLibraryTests/testDetailDownloadButtonKeepsItsSizeThroughStatusChanges ReadingLibraryTests/testReaderOwnershipAndQueueSurviveTwentySwitches ReadingLibraryTests/testSmartGroupRulesAndManualMembershipAreIndependent ReadingLibraryTests/testThousandBookIndexAndTenThousandRecordSearch ReadingLibraryTests/testSwitchingBooksCancelsEachCacheSubscription ReadingLibraryTests/testReorderWhileDownloadsStartOrFinish ReadingLibraryTests/testManualPauseAndNetworkPolicySurviveRestart ReadingLibraryTests/testInspectionReportsWithoutEditingUserFiles ReadingLibraryTests/testBookNeighborsRespectGroupOrderAndExcludeTasks ReadingLibraryTests/testLibraryAggregationAndRecentCutoff ReadingLibraryTests/testLibrarySeparatesTasksAndFiltersStatusBeforeSorting ReadingLibraryTests/testDeletingDownloadsClosesOnlyTheMatchingDetail ReadingLibraryTests/testLibraryReconcilesMissingPagesAndCoverOnlyLayout ReadingLibraryTests/testLegacyGroupsAndCoverMoves ReadingReloadStateTests ReadingImageRetryRouteTests ReadingPageIndexMapperTests ReadingImageLoadRequestGateTests
```

下一步：把含大量下载的合成索引加入独立进程启动用例，先拆解 JSON 解码和目录核对实测占比。若需要改格式，必须兼容旧索引、限制内存与总字节、原子替换，失败仍能从 Downloads 和清单重建。不要为了显示更快而跳过外部导入或读图前的身份核对。
