# 第九组：下载中的逐页清单与进度发布

2026-12-26 13:27 起，北京时间。条件同 [README](README.md)：6bd2285d 的归档和性能分支，iPhone 18 Pro 模拟器 iOS 27.0，Release、串行测试，没有并行编译。下文每个计时项都是预热一次、记录五次、比较中位数。见[改动、原理和代价](Downloads.md)。

## 结论

- 有一个书库订阅者时，1,024 本、24 次整库排序与进度通知从约 93–98 ms 降至 21–25 ms，三次成对比较 **3.97–4.66×**。每次平均节省约 3 ms，不含 SwiftUI 的后续消费。完全没有列表观察者时原来仍在排序，现在不再做；空通知耗时接近计时器分辨率，刻意不报倍数。常驻书库、详情和阅读器都可能持有订阅，不能把空订阅当作主场景。
- 每张图片移动后，仍写一次完整清单。300 页累计编码与原子写 1.09–1.25×；2,048 页末段 16 次写 1.12–1.39×；保留两类待处理 URL 的中段为 0.99–1.16×，一次轻微负收益，**不能认定后者有稳定加速**。单独编码三组均有收益，实际文件写入受系统负载影响。无论是否排序，三种样本总写入量依次仍为 3,616,503、2,510,160、2,990,648 字节。未测试图片传输、网络错误、磁盘耗电或物理设备，没有证据说整本网络下载快了 10 倍。
- 下方复测的目录核验、变更刷新与快照主要受第四组改动影响，是相对 181 的累计差异，不归到本轮代码名下。没有合并进度事件、降低检查点频率或改变恢复时机。若继续消除写放大，需要先设计跨版本可恢复、与手动修改和失效删除兼容的增量格式，不能只按秒少写几次。

## 计时范围

1. `testManifestBenchmark` 对照基线私有 writeManifest 的同配置 JSONEncoder（ISO 8601、prettyPrinted、sortedKeys、16 MiB），新版直接调用生产 `GalleryCacheManager.manifestData`。二者一样地将 Data 原子写到临时目录。每页更新文件、UUID、字节数、日期及链接；生成输入、恢复校验不计时。两列耗时分别累计编码、编码加原子替换，**包含关系，不可相加**。300 页从空映射写至最后一页；大本只测 2033–2048、1025–1040 两个区间，后者从 1,024 条待处理链接对开始。用真实解码器回读和断言；checksum 为 5 次恢复终点的文件页码和加剩余普通链接数。计时不包括切到完成状态的额外写入、索引指纹或文件夹校验。
2. `testPublicationBenchmark` 建立空的独立模拟器下载库，1,024 个临时目录，各一张 1 字节的占位图片。每四本有一本还缺一页，日期不同；手动刷新后调用 24 次 `reorderWaiting([])`，走与下载写入共用的真实 actor publish 路径，无实际任务或网络。先无订阅，再保留一个订阅，读取 newest(1) 的最后快照并断言全部 ID 和顺序、结束清空。checksum 是书目数，不是内容哈希。时间包含 actor 切换和通知，不包含下游 UI，实测基线无观察者时有一次约 640 ms 异常，可能受目录变更回调等影响，保留原样。
3. 功能测试检查活动状态、暂停、失败、完成及恢复前后数据一致，非下载态与旧格式逐字节比较、16 MiB 拒写、重复队列 ID、离线/蜂窝网络显示、同时间稳定顺序。额外的 `testInterruptedManifestAndOperationWithoutLibrarySubscriber` 在独立模拟器中模拟二号文件移动后未提交检查点，确认能补页、保留已有 UUID、自动恢复标志正确，单任务订阅收到排队、手动暂停、完成事件，未启动网络。没有在普通设备、正式账户或有内容的下载库试验。

## 首次成对测量（先 181，后新版）

只选清单和发布两个计时方法。对照和新版各通过 2 项。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 300 页写 1–300，编码 | 54.444 | 44.937 | 1.21× | 225750 |
| 300 页写 1–300，编码+原子写 | 133.633 | 122.805 | 1.09× | 225750 |
| 2,048 页末 16 次，编码 | 38.368 | 28.364 | 1.35× | 10490880 |
| 2,048 页末 16 次，编码+原子写 | 43.789 | 33.142 | 1.32× | 10490880 |
| 2,048 页中段 16 次带链接，编码 | 35.747 | 32.519 | 1.10× | 2711640 |
| 2,048 页中段 16 次带链接，编码+原子写 | 41.146 | 41.657 | 0.99× | 2711640 |
| 无订阅，24 次通知（仅消除空工作） | 99.583 | 0.002 | 不计倍数 | 1024 |
| 有列表订阅，24 次通知 | 98.172 | 24.716 | 3.97× | 1024 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Manifest encode pages=300 writes=1...300 urls=false median_ms=54.4438362121582 samples_ms=[56.81812763214111, 54.494500160217285, 54.4438362121582, 53.7337064743042, 53.314805030822754] checksum=225750 bytes=3616503
EH_PERF Manifest encodeWrite pages=300 writes=1...300 urls=false median_ms=133.63277912139893 samples_ms=[145.42925357818604, 132.16304779052734, 133.63277912139893, 134.03451442718506, 125.11122226715088] checksum=225750 bytes=3616503
EH_PERF Manifest encode pages=2048 writes=2033...2048 urls=false median_ms=38.36798667907715 samples_ms=[38.36798667907715, 38.60580921173096, 38.95986080169678, 38.07878494262695, 37.932753562927246] checksum=10490880 bytes=2510160
EH_PERF Manifest encodeWrite pages=2048 writes=2033...2048 urls=false median_ms=43.78867149353027 samples_ms=[44.21710968017578, 43.78867149353027, 44.17729377746582, 42.76299476623535, 42.66798496246338] checksum=10490880 bytes=2510160
EH_PERF Manifest encode pages=2048 writes=1025...1040 urls=true median_ms=35.74705123901367 samples_ms=[36.103010177612305, 35.00831127166748, 35.74705123901367, 37.15085983276367, 35.05849838256836] checksum=2711640 bytes=2990648
EH_PERF Manifest encodeWrite pages=2048 writes=1025...1040 urls=true median_ms=41.146159172058105 samples_ms=[41.28706455230713, 39.98589515686035, 41.146159172058105, 42.706966400146484, 40.67718982696533] checksum=2711640 bytes=2990648
EH_PERF Publication noSubscriber items=1024 repeats=24 median_ms=99.58302974700928 samples_ms=[106.02700710296631, 99.58302974700928, 99.234938621521, 639.8379802703857, 98.53291511535645] checksum=1024
EH_PERF Publication subscribed items=1024 repeats=24 median_ms=98.17206859588623 samples_ms=[98.17206859588623, 102.16701030731201, 101.59599781036377, 96.51100635528564, 94.12801265716553] checksum=1024

EH_PERF Manifest encode pages=300 writes=1...300 urls=false median_ms=44.9368953704834 samples_ms=[46.20325565338135, 45.59206962585449, 44.9368953704834, 43.96629333496094, 44.007062911987305] checksum=225750 bytes=3616503
EH_PERF Manifest encodeWrite pages=300 writes=1...300 urls=false median_ms=122.80464172363281 samples_ms=[124.54390525817871, 126.64365768432617, 122.80464172363281, 113.3267879486084, 114.41946029663086] checksum=225750 bytes=3616503
EH_PERF Manifest encode pages=2048 writes=2033...2048 urls=false median_ms=28.363943099975586 samples_ms=[30.051112174987793, 28.363943099975586, 30.082106590270996, 28.256893157958984, 28.30517292022705] checksum=10490880 bytes=2510160
EH_PERF Manifest encodeWrite pages=2048 writes=2033...2048 urls=false median_ms=33.14208984375 samples_ms=[39.13891315460205, 33.14208984375, 35.296082496643066, 32.93895721435547, 33.09071063995361] checksum=10490880 bytes=2510160
EH_PERF Manifest encode pages=2048 writes=1025...1040 urls=true median_ms=32.51922130584717 samples_ms=[30.913949012756348, 37.23502159118652, 36.3922119140625, 32.51922130584717, 30.209064483642578] checksum=2711640 bytes=2990648
EH_PERF Manifest encodeWrite pages=2048 writes=1025...1040 urls=true median_ms=41.6569709777832 samples_ms=[38.28549385070801, 46.50712013244629, 46.359896659851074, 41.6569709777832, 38.92374038696289] checksum=2711640 bytes=2990648
EH_PERF Publication noSubscriber items=1024 repeats=24 median_ms=0.0020265579223632812 samples_ms=[0.0020265579223632812, 0.0020265579223632812, 0.0020265579223632812, 0.0020265579223632812, 0.0019073486328125] checksum=1024
EH_PERF Publication subscribed items=1024 repeats=24 median_ms=24.71601963043213 samples_ms=[34.45994853973389, 37.56105899810791, 24.71601963043213, 20.954012870788574, 20.78402042388916] checksum=1024
```
</details>

## 逆序复测（先新版，后 181）

同一套脚本运行目录核验、清单、发布及快照 4 项，均通过。表格和原始行仍先列 181。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 完整清单 2,048 页 | 292.737 | 2.470 | 118.52× | 5899066070 |
| 部分清单 2,048 页 | 103.615 | 12.402 | 8.35× | 5899066070 |
| 从零编号 2,048 页 | 43.389 | 11.025 | 3.94× | 5898798290 |
| 300 页写 1–300，编码 | 62.798 | 46.213 | 1.36× | 225750 |
| 300 页写 1–300，编码+原子写 | 156.974 | 126.076 | 1.25× | 225750 |
| 2,048 页末 16 次，编码 | 40.583 | 33.176 | 1.22× | 10490880 |
| 2,048 页末 16 次，编码+原子写 | 47.450 | 42.366 | 1.12× | 10490880 |
| 2,048 页中段 16 次带链接，编码 | 37.858 | 33.642 | 1.13× | 2711640 |
| 2,048 页中段 16 次带链接，编码+原子写 | 44.295 | 42.887 | 1.03× | 2711640 |
| 无订阅，24 次通知（仅消除空工作） | 92.361 | 0.002 | 不计倍数 | 1024 |
| 有列表订阅，24 次通知 | 93.462 | 21.387 | 4.37× | 1024 |
| 300 页，变更刷新 | 107.387 | 6.889 | 15.59× | 用例断言 |
| 300 页，变更刷新+快照 | 108.014 | 7.537 | 14.33× | 用例断言 |
| 300 页，重复快照 20 次 | 7.455 | 3.791 | 1.97× | 用例断言 |
| 300 页，无变动刷新 | 17.553 | 0.617 | 28.45× | 用例断言 |
| 300 页，无变动刷新+快照 | 18.173 | 1.020 | 17.82× | 用例断言 |
| 2048 页，变更刷新 | 733.403 | 18.606 | 39.42× | 用例断言 |
| 2048 页，变更刷新+快照 | 855.924 | 20.719 | 41.31× | 用例断言 |
| 2048 页，重复快照 20 次 | 9.360 | 2.629 | 3.56× | 用例断言 |
| 2048 页，无变动刷新 | 106.955 | 0.743 | 143.94× | 用例断言 |
| 2048 页，无变动刷新+快照 | 107.565 | 2.419 | 44.47× | 用例断言 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Downloads scenario=complete pages=2048 samples=5 median_ms=292.737 checksum=5899066070
EH_PERF Downloads scenario=partial pages=2048 samples=5 median_ms=103.615 checksum=5899066070
EH_PERF Downloads scenario=zeroBased pages=2048 samples=5 median_ms=43.389 checksum=5898798290
EH_PERF Manifest encode pages=300 writes=1...300 urls=false median_ms=62.7979040145874 samples_ms=[62.92271614074707, 67.34836101531982, 62.7979040145874, 58.822035789489746, 54.286956787109375] checksum=225750 bytes=3616503
EH_PERF Manifest encodeWrite pages=300 writes=1...300 urls=false median_ms=156.97383880615234 samples_ms=[156.97383880615234, 182.98637866973877, 177.09803581237793, 154.26373481750488, 139.9604082107544] checksum=225750 bytes=3616503
EH_PERF Manifest encode pages=2048 writes=2033...2048 urls=false median_ms=40.582895278930664 samples_ms=[38.54107856750488, 38.96772861480713, 41.50092601776123, 40.582895278930664, 44.05558109283447] checksum=10490880 bytes=2510160
EH_PERF Manifest encodeWrite pages=2048 writes=2033...2048 urls=false median_ms=47.44982719421387 samples_ms=[43.4190034866333, 44.07811164855957, 50.10414123535156, 47.44982719421387, 52.99186706542969] checksum=10490880 bytes=2510160
EH_PERF Manifest encode pages=2048 writes=1025...1040 urls=true median_ms=37.857890129089355 samples_ms=[38.66016864776611, 38.43188285827637, 37.679195404052734, 37.857890129089355, 36.067962646484375] checksum=2711640 bytes=2990648
EH_PERF Manifest encodeWrite pages=2048 writes=1025...1040 urls=true median_ms=44.29507255554199 samples_ms=[46.050071716308594, 45.35102844238281, 44.29507255554199, 44.19982433319092, 41.1151647567749] checksum=2711640 bytes=2990648
EH_PERF Publication noSubscriber items=1024 repeats=24 median_ms=92.3609733581543 samples_ms=[95.26395797729492, 90.43300151824951, 92.3609733581543, 90.5759334564209, 92.49401092529297] checksum=1024
EH_PERF Publication subscribed items=1024 repeats=24 median_ms=93.46199035644531 samples_ms=[97.31602668762207, 96.01104259490967, 93.46199035644531, 89.30003643035889, 85.86502075195312] checksum=1024
EH_PERF Snapshot changed pages=300 median_ms=107.38706588745117 samples_ms=[99.38693046569824, 97.77200222015381, 107.38706588745117, 110.79096794128418, 118.98601055145264]
EH_PERF Snapshot changedAndOpen pages=300 median_ms=108.01398754119873 samples_ms=[99.8079776763916, 98.27804565429688, 108.01398754119873, 111.27996444702148, 120.63908576965332]
EH_PERF Snapshot repeat20 pages=300 median_ms=7.454991340637207 samples_ms=[7.035017013549805, 7.454991340637207, 9.315967559814453, 7.101893424987793, 14.527082443237305]
EH_PERF Snapshot unchanged pages=300 median_ms=17.553091049194336 samples_ms=[15.817999839782715, 16.319990158081055, 17.612099647521973, 17.553091049194336, 31.08799457550049]
EH_PERF Snapshot unchangedAndOpen pages=300 median_ms=18.17309856414795 samples_ms=[16.206979751586914, 16.778945922851562, 18.402099609375, 18.17309856414795, 32.283902168273926]
EH_PERF Snapshot changed pages=2048 median_ms=733.4030866622925 samples_ms=[791.856050491333, 712.6630544662476, 757.9469680786133, 733.4030866622925, 728.3799648284912]
EH_PERF Snapshot changedAndOpen pages=2048 median_ms=855.9240102767944 samples_ms=[896.5229988098145, 840.5590057373047, 969.8919057846069, 855.9240102767944, 831.1330080032349]
EH_PERF Snapshot repeat20 pages=2048 median_ms=9.359955787658691 samples_ms=[9.063005447387695, 10.721087455749512, 9.359955787658691, 8.440971374511719, 9.672999382019043]
EH_PERF Snapshot unchanged pages=2048 median_ms=106.95505142211914 samples_ms=[102.29599475860596, 116.7900562286377, 106.62806034088135, 110.72802543640137, 106.95505142211914]
EH_PERF Snapshot unchangedAndOpen pages=2048 median_ms=107.56504535675049 samples_ms=[102.96201705932617, 117.77698993682861, 107.38110542297363, 111.41300201416016, 107.56504535675049]

EH_PERF Downloads scenario=complete pages=2048 samples=5 median_ms=2.470 checksum=5899066070
EH_PERF Downloads scenario=partial pages=2048 samples=5 median_ms=12.402 checksum=5899066070
EH_PERF Downloads scenario=zeroBased pages=2048 samples=5 median_ms=11.025 checksum=5898798290
EH_PERF Manifest encode pages=300 writes=1...300 urls=false median_ms=46.21255397796631 samples_ms=[44.16084289550781, 45.77374458312988, 47.64449596405029, 47.020554542541504, 46.21255397796631] checksum=225750 bytes=3616503
EH_PERF Manifest encodeWrite pages=300 writes=1...300 urls=false median_ms=126.0756254196167 samples_ms=[120.14484405517578, 126.0756254196167, 130.77926635742188, 126.24204158782959, 122.66504764556885] checksum=225750 bytes=3616503
EH_PERF Manifest encode pages=2048 writes=2033...2048 urls=false median_ms=33.17606449127197 samples_ms=[31.05318546295166, 35.938143730163574, 33.06472301483154, 33.17606449127197, 36.3311767578125] checksum=10490880 bytes=2510160
EH_PERF Manifest encodeWrite pages=2048 writes=2033...2048 urls=false median_ms=42.3659086227417 samples_ms=[37.04690933227539, 44.53408718109131, 41.11826419830322, 42.3659086227417, 46.166181564331055] checksum=10490880 bytes=2510160
EH_PERF Manifest encode pages=2048 writes=1025...1040 urls=true median_ms=33.641815185546875 samples_ms=[30.24923801422119, 30.175328254699707, 33.641815185546875, 36.29434108734131, 35.256028175354004] checksum=2711640 bytes=2990648
EH_PERF Manifest encodeWrite pages=2048 writes=1025...1040 urls=true median_ms=42.88685321807861 samples_ms=[38.55299949645996, 38.434386253356934, 42.88685321807861, 45.75634002685547, 45.14002799987793] checksum=2711640 bytes=2990648
EH_PERF Publication noSubscriber items=1024 repeats=24 median_ms=0.0020265579223632812 samples_ms=[0.0019073486328125, 0.0020265579223632812, 0.0020265579223632812, 0.0020265579223632812, 0.0019073486328125] checksum=1024
EH_PERF Publication subscribed items=1024 repeats=24 median_ms=21.38698101043701 samples_ms=[21.003007888793945, 22.822976112365723, 21.38698101043701, 21.095991134643555, 24.15001392364502] checksum=1024
EH_PERF Snapshot changed pages=300 median_ms=6.888985633850098 samples_ms=[6.888985633850098, 11.335015296936035, 7.676959037780762, 5.532979965209961, 5.0879716873168945]
EH_PERF Snapshot changedAndOpen pages=300 median_ms=7.5370073318481445 samples_ms=[7.5370073318481445, 12.696981430053711, 8.157968521118164, 6.0089826583862305, 5.543947219848633]
EH_PERF Snapshot repeat20 pages=300 median_ms=3.7909746170043945 samples_ms=[3.7909746170043945, 8.51595401763916, 3.3179521560668945, 5.36191463470459, 3.453969955444336]
EH_PERF Snapshot unchanged pages=300 median_ms=0.6170272827148438 samples_ms=[0.6690025329589844, 0.8040666580200195, 0.5980730056762695, 0.5719661712646484, 0.6170272827148438]
EH_PERF Snapshot unchangedAndOpen pages=300 median_ms=1.0199546813964844 samples_ms=[1.0199546813964844, 1.4150142669677734, 0.9760856628417969, 0.9210109710693359, 1.0390281677246094]
EH_PERF Snapshot changed pages=2048 median_ms=18.606066703796387 samples_ms=[19.155025482177734, 18.32890510559082, 18.606066703796387, 18.501996994018555, 19.88399028778076]
EH_PERF Snapshot changedAndOpen pages=2048 median_ms=20.719051361083984 samples_ms=[20.838022232055664, 20.013928413391113, 20.353078842163086, 20.719051361083984, 21.53003215789795]
EH_PERF Snapshot repeat20 pages=2048 median_ms=2.6290416717529297 samples_ms=[2.6290416717529297, 2.6509761810302734, 2.835988998413086, 2.606987953186035, 2.5349855422973633]
EH_PERF Snapshot unchanged pages=2048 median_ms=0.7430315017700195 samples_ms=[0.6209611892700195, 0.6170272827148438, 0.7430315017700195, 0.9199380874633789, 0.8569955825805664]
EH_PERF Snapshot unchangedAndOpen pages=2048 median_ms=2.418994903564453 samples_ms=[2.1969079971313477, 2.2090673446655273, 2.418994903564453, 2.557039260864258, 2.4930238723754883]
```
</details>

## 增补恢复回归后的复测（先新版，后 181）

仅再增加中断恢复用例，未改变生产实现和计时方法。iOS 27.0 两边均通过 5 项；iOS 26.5 另跑新版 5 项也通过，未用不同系统做速度对照。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 完整清单 2,048 页 | 295.602 | 3.467 | 85.26× | 5899066070 |
| 部分清单 2,048 页 | 106.024 | 13.517 | 7.84× | 5899066070 |
| 从零编号 2,048 页 | 43.516 | 11.697 | 3.72× | 5898798290 |
| 300 页写 1–300，编码 | 61.614 | 48.602 | 1.27× | 225750 |
| 300 页写 1–300，编码+原子写 | 172.472 | 137.562 | 1.25× | 225750 |
| 2,048 页末 16 次，编码 | 40.744 | 29.087 | 1.40× | 10490880 |
| 2,048 页末 16 次，编码+原子写 | 48.340 | 34.809 | 1.39× | 10490880 |
| 2,048 页中段 16 次带链接，编码 | 38.551 | 30.689 | 1.26× | 2711640 |
| 2,048 页中段 16 次带链接，编码+原子写 | 45.654 | 39.207 | 1.16× | 2711640 |
| 无订阅，24 次通知（仅消除空工作） | 101.721 | 0.002 | 不计倍数 | 1024 |
| 有列表订阅，24 次通知 | 97.950 | 21.004 | 4.66× | 1024 |
| 300 页，变更刷新 | 110.168 | 4.256 | 25.89× | 用例断言 |
| 300 页，变更刷新+快照 | 110.691 | 4.871 | 22.72× | 用例断言 |
| 300 页，重复快照 20 次 | 7.429 | 3.176 | 2.34× | 用例断言 |
| 300 页，无变动刷新 | 18.567 | 0.581 | 31.96× | 用例断言 |
| 300 页，无变动刷新+快照 | 19.059 | 0.944 | 20.19× | 用例断言 |
| 2048 页，变更刷新 | 689.096 | 18.062 | 38.15× | 用例断言 |
| 2048 页，变更刷新+快照 | 897.004 | 19.681 | 45.58× | 用例断言 |
| 2048 页，重复快照 20 次 | 9.440 | 2.540 | 3.72× | 用例断言 |
| 2048 页，无变动刷新 | 105.430 | 0.580 | 181.79× | 用例断言 |
| 2048 页，无变动刷新+快照 | 105.996 | 2.142 | 49.49× | 用例断言 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Downloads scenario=complete pages=2048 samples=5 median_ms=295.602 checksum=5899066070
EH_PERF Downloads scenario=partial pages=2048 samples=5 median_ms=106.024 checksum=5899066070
EH_PERF Downloads scenario=zeroBased pages=2048 samples=5 median_ms=43.516 checksum=5898798290
EH_PERF Manifest encode pages=300 writes=1...300 urls=false median_ms=61.614394187927246 samples_ms=[68.06552410125732, 61.92433834075928, 61.614394187927246, 56.169867515563965, 54.473042488098145] checksum=225750 bytes=3616503
EH_PERF Manifest encodeWrite pages=300 writes=1...300 urls=false median_ms=172.47164249420166 samples_ms=[185.1717233657837, 174.06141757965088, 172.47164249420166, 143.8506841659546, 132.73286819458008] checksum=225750 bytes=3616503
EH_PERF Manifest encode pages=2048 writes=2033...2048 urls=false median_ms=40.74358940124512 samples_ms=[40.74358940124512, 40.89534282684326, 41.06295108795166, 40.10283946990967, 40.66908359527588] checksum=10490880 bytes=2510160
EH_PERF Manifest encodeWrite pages=2048 writes=2033...2048 urls=false median_ms=48.3396053314209 samples_ms=[48.3396053314209, 48.392295837402344, 48.33996295928955, 46.398043632507324, 46.34213447570801] checksum=10490880 bytes=2510160
EH_PERF Manifest encode pages=2048 writes=1025...1040 urls=true median_ms=38.5509729385376 samples_ms=[39.250850677490234, 37.89412975311279, 38.5509729385376, 38.85364532470703, 37.8192663192749] checksum=2711640 bytes=2990648
EH_PERF Manifest encodeWrite pages=2048 writes=1025...1040 urls=true median_ms=45.65417766571045 samples_ms=[45.65417766571045, 44.50106620788574, 45.77493667602539, 45.978546142578125, 43.43914985656738] checksum=2711640 bytes=2990648
EH_PERF Publication noSubscriber items=1024 repeats=24 median_ms=101.72092914581299 samples_ms=[92.70799160003662, 93.22094917297363, 101.72092914581299, 104.30908203125, 647.104024887085] checksum=1024
EH_PERF Publication subscribed items=1024 repeats=24 median_ms=97.94998168945312 samples_ms=[96.63701057434082, 93.24002265930176, 97.94998168945312, 103.41405868530273, 110.93294620513916] checksum=1024
EH_PERF Snapshot changed pages=300 median_ms=110.1679801940918 samples_ms=[109.62605476379395, 126.48701667785645, 110.1679801940918, 106.72307014465332, 132.41493701934814]
EH_PERF Snapshot changedAndOpen pages=300 median_ms=110.69095134735107 samples_ms=[110.18204689025879, 127.06100940704346, 110.69095134735107, 107.22100734710693, 134.62793827056885]
EH_PERF Snapshot repeat20 pages=300 median_ms=7.428884506225586 samples_ms=[7.428884506225586, 8.719921112060547, 7.125973701477051, 9.679913520812988, 7.274031639099121]
EH_PERF Snapshot unchanged pages=300 median_ms=18.56696605682373 samples_ms=[18.56696605682373, 20.37501335144043, 17.307043075561523, 18.187999725341797, 26.488065719604492]
EH_PERF Snapshot unchangedAndOpen pages=300 median_ms=19.059062004089355 samples_ms=[19.059062004089355, 21.323084831237793, 17.79305934906006, 18.82004737854004, 27.328968048095703]
EH_PERF Snapshot changed pages=2048 median_ms=689.0959739685059 samples_ms=[692.7779912948608, 743.812084197998, 689.0959739685059, 679.286003112793, 682.9020977020264]
EH_PERF Snapshot changedAndOpen pages=2048 median_ms=897.0040082931519 samples_ms=[815.1290416717529, 968.0889844894409, 908.9959859848022, 796.3690757751465, 897.0040082931519]
EH_PERF Snapshot repeat20 pages=2048 median_ms=9.439945220947266 samples_ms=[9.271025657653809, 11.528968811035156, 8.78596305847168, 9.439945220947266, 12.049078941345215]
EH_PERF Snapshot unchanged pages=2048 median_ms=105.430006980896 samples_ms=[104.42197322845459, 112.51699924468994, 105.430006980896, 117.71690845489502, 102.65707969665527]
EH_PERF Snapshot unchangedAndOpen pages=2048 median_ms=105.9960126876831 samples_ms=[105.0349473953247, 113.17610740661621, 105.9960126876831, 118.38996410369873, 103.2170057296753]

EH_PERF Downloads scenario=complete pages=2048 samples=5 median_ms=3.467 checksum=5899066070
EH_PERF Downloads scenario=partial pages=2048 samples=5 median_ms=13.517 checksum=5899066070
EH_PERF Downloads scenario=zeroBased pages=2048 samples=5 median_ms=11.697 checksum=5898798290
EH_PERF Manifest encode pages=300 writes=1...300 urls=false median_ms=48.60234260559082 samples_ms=[46.67556285858154, 48.023104667663574, 48.677802085876465, 48.60234260559082, 49.01254177093506] checksum=225750 bytes=3616503
EH_PERF Manifest encodeWrite pages=300 writes=1...300 urls=false median_ms=137.56191730499268 samples_ms=[129.3356418609619, 137.56191730499268, 134.8738670349121, 140.8451795578003, 143.3941125869751] checksum=225750 bytes=3616503
EH_PERF Manifest encode pages=2048 writes=2033...2048 urls=false median_ms=29.087066650390625 samples_ms=[29.087066650390625, 28.670907020568848, 28.425097465515137, 31.076669692993164, 30.718326568603516] checksum=10490880 bytes=2510160
EH_PERF Manifest encodeWrite pages=2048 writes=2033...2048 urls=false median_ms=34.80875492095947 samples_ms=[34.80875492095947, 34.05964374542236, 33.483147621154785, 36.89873218536377, 36.67426109313965] checksum=10490880 bytes=2510160
EH_PERF Manifest encode pages=2048 writes=1025...1040 urls=true median_ms=30.689239501953125 samples_ms=[29.56998348236084, 28.02109718322754, 32.40704536437988, 34.10077095031738, 30.689239501953125] checksum=2711640 bytes=2990648
EH_PERF Manifest encodeWrite pages=2048 writes=1025...1040 urls=true median_ms=39.20698165893555 samples_ms=[35.935044288635254, 34.96730327606201, 41.02182388305664, 44.26991939544678, 39.20698165893555] checksum=2711640 bytes=2990648
EH_PERF Publication noSubscriber items=1024 repeats=24 median_ms=0.0020265579223632812 samples_ms=[0.0020265579223632812, 0.0020265579223632812, 0.0020265579223632812, 0.0020265579223632812, 0.0019073486328125] checksum=1024
EH_PERF Publication subscribed items=1024 repeats=24 median_ms=21.00396156311035 samples_ms=[20.02894878387451, 19.914984703063965, 23.105978965759277, 26.53789520263672, 21.00396156311035] checksum=1024
EH_PERF Snapshot changed pages=300 median_ms=4.256010055541992 samples_ms=[3.7970542907714844, 4.256010055541992, 4.122018814086914, 4.425048828125, 4.465937614440918]
EH_PERF Snapshot changedAndOpen pages=300 median_ms=4.871010780334473 samples_ms=[5.95402717590332, 4.642009735107422, 4.477024078369141, 4.871010780334473, 5.594968795776367]
EH_PERF Snapshot repeat20 pages=300 median_ms=3.175973892211914 samples_ms=[4.171013832092285, 2.492070198059082, 4.32896614074707, 2.8100013732910156, 3.175973892211914]
EH_PERF Snapshot unchanged pages=300 median_ms=0.5810260772705078 samples_ms=[0.6250143051147461, 0.5350112915039062, 0.46694278717041016, 0.6400346755981445, 0.5810260772705078]
EH_PERF Snapshot unchangedAndOpen pages=300 median_ms=0.9440183639526367 samples_ms=[1.0290145874023438, 0.8759498596191406, 0.8109807968139648, 0.9989738464355469, 0.9440183639526367]
EH_PERF Snapshot changed pages=2048 median_ms=18.06199550628662 samples_ms=[20.399928092956543, 18.514037132263184, 17.894983291625977, 18.06199550628662, 17.709016799926758]
EH_PERF Snapshot changedAndOpen pages=2048 median_ms=19.681096076965332 samples_ms=[22.249937057495117, 20.15399932861328, 19.479990005493164, 19.681096076965332, 19.332051277160645]
EH_PERF Snapshot repeat20 pages=2048 median_ms=2.539992332458496 samples_ms=[2.5649070739746094, 2.478957176208496, 2.400994300842285, 2.539992332458496, 2.727985382080078]
EH_PERF Snapshot unchanged pages=2048 median_ms=0.5799531936645508 samples_ms=[0.8500814437866211, 0.5680322647094727, 0.5530118942260742, 0.5859136581420898, 0.5799531936645508]
EH_PERF Snapshot unchangedAndOpen pages=2048 median_ms=2.1419525146484375 samples_ms=[2.5020837783813477, 2.117037773132324, 2.0960569381713867, 2.1419525146484375, 2.174973487854004]
```
</details>

## 复现与回归

按 README 准备专用模拟器和构建目录，复制同一份 PerfDownloadsTests.swift 并分别编译两端。功能组在新增中断恢复用例之前运行，iPhone 27.0 与 26.5 均为 64 项：59 通过、5 项计时默认跳过、0 失败。新增用例需用 measure；更新后它在普通模式也会跳过。所有计时数据来自模拟器沙盒，不含用户文件。

```bash
bash Docs/Performance/run.sh new test PerfDownloadsTests GalleryCacheLibraryIndexTests JHenTaiCacheImporterTests DownloadGroupTests DownloadGroupPresentationTests GalleryCacheActivityUnitProgressTests PerfShelfTests ReadingLibraryTests/testDetailDownloadButtonKeepsItsSizeThroughStatusChanges ReadingLibraryTests/testReaderOwnershipAndQueueSurviveTwentySwitches ReadingLibraryTests/testSmartGroupRulesAndManualMembershipAreIndependent ReadingLibraryTests/testThousandBookIndexAndTenThousandRecordSearch ReadingLibraryTests/testSwitchingBooksCancelsEachCacheSubscription ReadingLibraryTests/testReorderWhileDownloadsStartOrFinish ReadingLibraryTests/testManualPauseAndNetworkPolicySurviveRestart ReadingLibraryTests/testInspectionReportsWithoutEditingUserFiles ReadingLibraryTests/testBookNeighborsRespectGroupOrderAndExcludeTasks ReadingLibraryTests/testLibraryAggregationAndRecentCutoff ReadingLibraryTests/testLibrarySeparatesTasksAndFiltersStatusBeforeSorting ReadingLibraryTests/testDeletingDownloadsClosesOnlyTheMatchingDetail ReadingLibraryTests/testLibraryReconcilesMissingPagesAndCoverOnlyLayout ReadingLibraryTests/testLegacyGroupsAndCoverMoves
bash Docs/Performance/run.sh new measure PerfDownloadsTests
bash Docs/Performance/run.sh base measure PerfDownloadsTests
```
