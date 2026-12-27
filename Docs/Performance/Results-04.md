# 第四组：下载核对、增量索引与阅读器本地快照

2026-12-26，北京时间 11:26 起，专用 iPhone 18 Pro / iOS 27.0 模拟器，Release arm64，基线为 6bd2285d。测试、运行参数和隔离要求见 [Downloads](Downloads.md) 及 [复现步骤](README.md)。一次预热，随后 5 次取中位数，顺序执行。基线只加入测试、没有带入产品优化；新版本的额外边界检查均在计时外。

## 计量范围

- Downloads 只测清单核对或候选发现，强制比对所有文件名和页码。三个场景组合了第一组的候选选择和此轮校验，不能把组合收益全算给单一改动。
- Snapshot 在模拟器容器生成一本已完成的书，每页一个 1 字节的测试文件，封面复用第 1 页。调用真实的 `GalleryCacheManager.refresh(manual: true)`，随后调用阅读器使用的 `localImageSnapshot`，比对页映射和 UUID。每轮第一次改清单修改时间以强制核对；第二次无修改，最后连续取 20 次快照。含 actor 调度、文件系统查询、索引处理，不含网络、像素解码、渲染或首次安装。样本数据和系统文件缓存已热。
- 联合计时包含前一项，不可加总，不能将两列中位数相减作为独立开销。基线 2048 页刷新跨过文件观察通知的 400 ms 延迟，重复刷新可能排在首次快照前。保留原始数据，不把两者的差额算作 URL 构造时间。
- 中途发现 2048 页连续 20 次快照，优化版单轮中位 11.270 ms，比 181 的 10.002 ms 还慢；另一轮为 7.849 ms。二次检查看到同一次验证要两次解析 Downloads 路径。改为使用已捕获路径按目录 UUID 和名称匹配，再重新验证根路径和文件资源标识，主动清掉 URL 上旧的属性缓存，文件标识不可用时保留清单验证。遇相同 gid 的多个副本要按目录线性查找，通常只有一个。补了整目录被同名替换的验证，不能仅为加速而信任旧快照。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 完整清单 2048 页 | 275.569 | 2.699 | 102.10× | 5899066070 |
| 1/4 清单 2048 页 | 103.645 | 13.716 | 7.56× | 5899066070 |
| 从 0 编号 2048 页 | 42.195 | 12.459 | 3.39× | 5898798290 |
| 改动后刷新 300 页 | 100.132 | 4.172 | 24.00× | 用例断言 |
| 改动后刷新 + 快照 300 页 | 100.570 | 4.541 | 22.15× | 用例断言 |
| 连续 20 次快照 300 页 | 7.389 | 2.666 | 2.77× | 用例断言 |
| 无变动刷新 300 页 | 18.148 | 0.539 | 33.67× | 用例断言 |
| 无变动刷新 + 快照 300 页 | 18.706 | 0.978 | 19.13× | 用例断言 |
| 改动后刷新 2048 页 | 724.554 | 23.933 | 30.27× | 用例断言 |
| 改动后刷新 + 快照 2048 页 | 862.334 | 26.704 | 32.29× | 用例断言 |
| 连续 20 次快照 2048 页 | 10.002 | 2.659 | 3.76× | 用例断言 |
| 无变动刷新 2048 页 | 120.803 | 0.627 | 192.69× | 用例断言 |
| 无变动刷新 + 快照 2048 页 | 121.595 | 2.191 | 55.50× | 用例断言 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Downloads scenario=complete pages=2048 samples=5 median_ms=275.569 checksum=5899066070
EH_PERF Downloads scenario=partial pages=2048 samples=5 median_ms=103.645 checksum=5899066070
EH_PERF Downloads scenario=zeroBased pages=2048 samples=5 median_ms=42.195 checksum=5898798290
EH_PERF Snapshot changed pages=300 median_ms=100.13198852539062 samples_ms=[100.13198852539062, 107.99205303192139, 131.19900226593018, 97.9679822921753, 99.59602355957031]
EH_PERF Snapshot changedAndOpen pages=300 median_ms=100.5699634552002 samples_ms=[100.5699634552002, 108.58702659606934, 131.85393810272217, 98.37806224822998, 100.12197494506836]
EH_PERF Snapshot repeat20 pages=300 median_ms=7.388949394226074 samples_ms=[7.789969444274902, 12.605071067810059, 7.380962371826172, 7.388949394226074, 7.22503662109375]
EH_PERF Snapshot unchanged pages=300 median_ms=18.148064613342285 samples_ms=[18.148064613342285, 20.141959190368652, 26.04806423187256, 17.073988914489746, 15.938043594360352]
EH_PERF Snapshot unchangedAndOpen pages=300 median_ms=18.706083297729492 samples_ms=[18.706083297729492, 20.67697048187256, 26.57902240753174, 17.683982849121094, 16.384005546569824]
EH_PERF Snapshot changed pages=2048 median_ms=724.5540618896484 samples_ms=[724.5540618896484, 737.4609708786011, 776.190996170044, 692.613959312439, 719.6069955825806]
EH_PERF Snapshot changedAndOpen pages=2048 median_ms=862.3340129852295 samples_ms=[834.2190980911255, 984.2599630355835, 881.6999197006226, 806.7359924316406, 862.3340129852295]
EH_PERF Snapshot repeat20 pages=2048 median_ms=10.0020170211792 samples_ms=[8.842945098876953, 10.0020170211792, 12.908101081848145, 9.43899154663086, 10.435938835144043]
EH_PERF Snapshot unchanged pages=2048 median_ms=120.80299854278564 samples_ms=[110.84091663360596, 146.65210247039795, 103.19805145263672, 120.80299854278564, 130.57291507720947]
EH_PERF Snapshot unchangedAndOpen pages=2048 median_ms=121.59502506256104 samples_ms=[111.4109754562378, 147.2550630569458, 103.99997234344482, 121.59502506256104, 131.15596771240234]

EH_PERF Downloads scenario=complete pages=2048 samples=5 median_ms=2.699 checksum=5899066070
EH_PERF Downloads scenario=partial pages=2048 samples=5 median_ms=13.716 checksum=5899066070
EH_PERF Downloads scenario=zeroBased pages=2048 samples=5 median_ms=12.459 checksum=5898798290
EH_PERF Snapshot changed pages=300 median_ms=4.171967506408691 samples_ms=[4.126071929931641, 7.46309757232666, 4.171967506408691, 5.099058151245117, 3.8900375366210938]
EH_PERF Snapshot changedAndOpen pages=300 median_ms=4.540920257568359 samples_ms=[4.490971565246582, 8.679032325744629, 4.540920257568359, 6.005048751831055, 4.235982894897461]
EH_PERF Snapshot repeat20 pages=300 median_ms=2.665996551513672 samples_ms=[2.606987953186035, 5.084037780761719, 2.6530027389526367, 2.7359724044799805, 2.665996551513672]
EH_PERF Snapshot unchanged pages=300 median_ms=0.5390644073486328 samples_ms=[0.5120038986206055, 1.448988914489746, 0.5390644073486328, 1.5599727630615234, 0.4800558090209961]
EH_PERF Snapshot unchangedAndOpen pages=300 median_ms=0.9779930114746094 samples_ms=[0.8550882339477539, 1.932978630065918, 0.9779930114746094, 1.9119977951049805, 0.8220672607421875]
EH_PERF Snapshot changed pages=2048 median_ms=23.933053016662598 samples_ms=[23.933053016662598, 23.312926292419434, 22.159934043884277, 25.081992149353027, 25.5889892578125]
EH_PERF Snapshot changedAndOpen pages=2048 median_ms=26.703953742980957 samples_ms=[25.60603618621826, 26.703953742980957, 23.736000061035156, 28.786897659301758, 27.215003967285156]
EH_PERF Snapshot repeat20 pages=2048 median_ms=2.6590824127197266 samples_ms=[2.508997917175293, 2.853989601135254, 2.6590824127197266, 4.665970802307129, 2.484917640686035]
EH_PERF Snapshot unchanged pages=2048 median_ms=0.6269216537475586 samples_ms=[0.5840063095092773, 0.6860494613647461, 0.6269216537475586, 1.4810562133789062, 0.594019889831543]
EH_PERF Snapshot unchangedAndOpen pages=2048 median_ms=2.1910667419433594 samples_ms=[2.143979072570801, 4.227042198181152, 2.17592716217041, 5.0040483474731445, 2.1910667419433594]
```
</details>

## 验证和边界

- iOS 27.0 基线 6 项、修改后 7 项（含两项计时）全部通过。检查缺失补齐、重名优先级、文件夹、隐藏文件、百分号、中文、空格、目录逃逸、内外部符号链接和范围。新版再验证 NUL、父目录链接、清洁索引不换 inode、模拟索引被清理后能重建、未生成 URL 表时失效删除、过期页 UUID 不删、补入不同扩展名后的字节数和 UUID、同名目录被替换不返回旧快照、移走目录后结果为空。
- iPhone 17 Pro / iOS 26.5 模拟器，用仓库脚本运行新版 `new measure PerfDownloadsTests`，2 项通过（含以上真实目录操作）。2048 页改动后刷新加快照 23.527 ms，无改动 3.217 ms。仅作跨系统回归，不与 27.0 的基线比较。
- iOS 27.0 扩大功能回归：61 项中 57 通过，4 项未设置 EH_PERF 跳过，0 失败。包括模拟下载、活动、分组、书库、队列繁忙时手动刷新、暂停后重新核对和阅读路由。复现：
```bash
bash Docs/Performance/run.sh new test PerfDownloadsTests GalleryCacheLibraryIndexTests PerfShelfTests PerfLibraryTests JHenTaiCacheImporterTests DownloadGroupTests DownloadGroupPresentationTests ReadingImageRetryRouteTests ReadingImageLoadRequestGateTests ReadingReloadStateTests GalleryCacheActivityUnitProgressTests
```
- 没有真机和渲染结论。库中多本同时变动、文件尚未下载到本地的云端占位符、下载中逐页清单写入和相同指纹的外部编辑仍需独立评估。单本 2048 页的 192.69× 是无变动时跳过绝大多数工作的结果，不代表启动或翻页加速。
