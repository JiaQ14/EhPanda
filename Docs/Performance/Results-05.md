# 第五组：从词典到瀑布流首屏

2026-12-26 11:47 起，隔离 iPhone 18 Pro / iOS 27.0 模拟器，Release，实际均为 arm64。基线 6bd2285d 仅加入相同计时代码。脚本、环境见 [README](README.md)；缓存边界、失效与代价见 [Tags](Tags.md)。测量对象是完整分支与 181，含此前的补全分片、列表行和网格调整，不能把差额都算到本轮。

## 构造与方法

- 补全和查词延续第一轮口径，字典 16,385 条、7 个词，查词 256 个固定词各 16 次；预热后 7 轮中位数。它们与下面的真实视图测量是不同用例。
- 测高：每轮 320 本，每本 1–12 个标签，列宽 108–240 pt，调用生产代码 `GalleryThumbnailCell.informationHeight` 和真实查词。每轮更换译文，预热后测 5 轮。共享场景在 96 个中日英标签中选择，图片场景每 5 个含一张 Markdown 图片（只做地址验证和折行估算）；独立场景词条无重复，部分 Markdown 相同前缀仍可能形成相同显示文字。以 5 轮每本高度乘序号的和核对。初版试过每本均为 12 个标签，全部达到 4 行封顶导致三组校验值相同，已废弃该组并先在 181 改测可区分的夹具。
- UI：UIHostingController 承载真实 GenericList，180 本、128 个词、显示译文，不加载任何外部图片。每轮新建宿主并更换词典。计时到 UICollectionView 已产生可见单元格，验证条目数、首项；再依次跳至 1、2、3、5、3、1、0 个视口的偏移，每次同步布局，确认看到了更靠后的条目并能回到首项。该段含重用及视图创建，不含真实手势、动画帧、图片 I/O 和后续异步工作，不能据此推算 FPS。预热后 5 轮。

## 第一轮（完整类）

11:52 基线，12:02 修改后。两版在同一类中调用相同计时方法；新增的并发冲刷、字体和标量检查仅优化版执行，不在计时内。另做以下逆序复测。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 7 个异步补全词 | 310.706 | 177.124 | 1.75× | 2406141007200425005 |
| 4096 次重复查词 | 27.625 | 2.527 | 10.93× | 17326384849112424512 |
| 共享译文测高 | 48.011 | 10.451 | 4.59× | 35869874 |
| 共享译文带图片测高 | 106.225 | 10.699 | 9.93× | 36696832 |
| 无重复译文测高 | 45.668 | 29.643 | 1.54× | 37225668 |
| 瀑布流首屏 | 74.977 | 34.880 | 2.15× | 用例断言 |
| 瀑布流 7 次位移 | 99.189 | 86.233 | 1.15× | 用例断言 |
| 详情列表首屏 | 37.833 | 29.435 | 1.29× | 用例断言 |
| 详情列表 7 次位移 | 168.203 | 171.150 | 0.98× | 用例断言 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Tags completion samples=7 median_ms=310.7060194015503 checksum=2406141007200425005
EH_PERF Tags lookup samples=7 median_ms=27.624964714050293 checksum=17326384849112424512
EH_PERF TagHeight shared n=320 median_ms=48.011125065386295 checksum=35869874 samples_ms=[48.586625023745, 48.0139582650736, 47.6785417413339, 48.011125065386295, 47.65750002115965]
EH_PERF TagHeight images n=320 median_ms=106.22549999970943 checksum=36696832 samples_ms=[88.1382500519976, 106.22549999970943, 112.41604166571051, 109.63062499649823, 96.64704161696136]
EH_PERF TagHeight distinct n=320 median_ms=45.66770838573575 checksum=37225668 samples_ms=[46.51983338408172, 44.63879170361906, 44.643625034950674, 45.66770838573575, 47.07637499086559]
EH_PERF TagList waterfall mount n=180 median_ms=74.97666671406478 samples_ms=[75.77887503430247, 74.10024991258979, 74.97666671406478, 72.29945831932127, 80.5063332663849]
EH_PERF TagList waterfall scroll n=180 median_ms=99.18862499762326 samples_ms=[96.26158326864243, 99.8926250031218, 99.18862499762326, 97.87441662047058, 134.21087502501905]
EH_PERF TagList detail mount n=180 median_ms=37.832958274520934 samples_ms=[42.12070826906711, 37.832958274520934, 36.001458298414946, 46.468166750855744, 36.36429167818278]
EH_PERF TagList detail scroll n=180 median_ms=168.20333327632397 samples_ms=[202.42270827293396, 157.7492083888501, 178.5458333324641, 168.20333327632397, 156.5709999995306]

EH_PERF Tags completion samples=7 median_ms=177.1240234375 checksum=2406141007200425005
EH_PERF Tags lookup samples=7 median_ms=2.526998519897461 checksum=17326384849112424512
EH_PERF TagHeight shared n=320 median_ms=10.451458394527435 checksum=35869874 samples_ms=[10.375083307735622, 10.798666626214981, 10.451458394527435, 10.4267499409616, 10.46975003555417]
EH_PERF TagHeight images n=320 median_ms=10.699041653424501 checksum=36696832 samples_ms=[10.703374980948865, 10.699041653424501, 10.667458293028176, 11.175458319485188, 10.566291632130742]
EH_PERF TagHeight distinct n=320 median_ms=29.64270836673677 checksum=37225668 samples_ms=[29.995583347044885, 30.581749975681305, 29.64270836673677, 29.357291641645133, 28.926291619427502]
EH_PERF TagList waterfall mount n=180 median_ms=34.88033334724605 samples_ms=[36.84237506240606, 34.70712504349649, 35.49566655419767, 34.88033334724605, 34.75829167291522]
EH_PERF TagList waterfall scroll n=180 median_ms=86.2330833915621 samples_ms=[86.2330833915621, 84.55070829950273, 95.54954175837338, 84.25966661889106, 86.25129167921841]
EH_PERF TagList detail mount n=180 median_ms=29.434625059366226 samples_ms=[32.695624977350235, 30.59629164636135, 26.897833333350718, 29.434625059366226, 27.678500046022236]
EH_PERF TagList detail scroll n=180 median_ms=171.1495000636205 samples_ms=[218.11745828017592, 172.8937498992309, 158.72004174161702, 171.1495000636205, 164.36533338855952]
```
</details>

## 逆序复测（脚本）

12:04 修改后，12:05 基线。只运行两个计时方法，不执行其他用例。下表仍按基线在前展示。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 7 个异步补全词 | 303.915 | 149.370 | 2.03× | 2406141007200425005 |
| 4096 次重复查词 | 21.292 | 2.808 | 7.58× | 17326384849112424512 |
| 共享译文测高 | 50.585 | 10.774 | 4.69× | 35869874 |
| 共享译文带图片测高 | 99.386 | 10.978 | 9.05× | 36696832 |
| 无重复译文测高 | 46.415 | 31.357 | 1.48× | 37225668 |
| 瀑布流首屏 | 80.417 | 37.193 | 2.16× | 用例断言 |
| 瀑布流 7 次位移 | 111.574 | 102.476 | 1.09× | 用例断言 |
| 详情列表首屏 | 44.857 | 30.228 | 1.48× | 用例断言 |
| 详情列表 7 次位移 | 177.009 | 167.979 | 1.05× | 用例断言 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Tags completion samples=7 median_ms=303.9149045944214 checksum=2406141007200425005
EH_PERF Tags lookup samples=7 median_ms=21.29197120666504 checksum=17326384849112424512
EH_PERF TagHeight shared n=320 median_ms=50.58491672389209 checksum=35869874 samples_ms=[51.678791642189026, 51.2649166630581, 50.58491672389209, 50.539166666567326, 50.54879165254533]
EH_PERF TagHeight images n=320 median_ms=99.38608331140131 checksum=36696832 samples_ms=[97.55295841023326, 98.56970829423517, 109.47029164526612, 104.94254168588668, 99.38608331140131]
EH_PERF TagHeight distinct n=320 median_ms=46.414791722781956 checksum=37225668 samples_ms=[47.68462502397597, 45.36366672255099, 46.76550009753555, 46.414791722781956, 44.88291672896594]
EH_PERF TagList waterfall mount n=180 median_ms=80.41687496006489 samples_ms=[79.76108335424215, 80.41687496006489, 81.7750416463241, 78.19729170296341, 82.37441664095968]
EH_PERF TagList waterfall scroll n=180 median_ms=111.57387495040894 samples_ms=[103.00370829645544, 131.06787495780736, 102.97683335375041, 116.52245838195086, 111.57387495040894]
EH_PERF TagList detail mount n=180 median_ms=44.85708335414529 samples_ms=[44.85708335414529, 40.777166723273695, 49.17029163334519, 47.05566668417305, 38.986625033430755]
EH_PERF TagList detail scroll n=180 median_ms=177.00929171405733 samples_ms=[174.45637506898493, 168.26250008307397, 204.86579171847552, 178.91479167155921, 177.00929171405733]

EH_PERF Tags completion samples=7 median_ms=149.37007427215576 checksum=2406141007200425005
EH_PERF Tags lookup samples=7 median_ms=2.8079748153686523 checksum=17326384849112424512
EH_PERF TagHeight shared n=320 median_ms=10.77429170254618 checksum=35869874 samples_ms=[10.77429170254618, 10.884499992243946, 10.780000011436641, 10.648249997757375, 10.703249950893223]
EH_PERF TagHeight images n=320 median_ms=10.97795832902193 checksum=36696832 samples_ms=[10.97795832902193, 11.096333269961178, 10.975375073030591, 11.186958407051861, 10.855541680939496]
EH_PERF TagHeight distinct n=320 median_ms=31.356958323158324 checksum=37225668 samples_ms=[37.930874968878925, 31.472041737288237, 31.356958323158324, 31.344958348199725, 31.144541571848094]
EH_PERF TagList waterfall mount n=180 median_ms=37.193499971181154 samples_ms=[41.47033323533833, 37.193499971181154, 36.67983342893422, 35.92887497507036, 37.75716666132212]
EH_PERF TagList waterfall scroll n=180 median_ms=102.47620835434645 samples_ms=[129.73020831122994, 90.14470828697085, 103.07208332233131, 102.47620835434645, 90.7405000180006]
EH_PERF TagList detail mount n=180 median_ms=30.227541690692306 samples_ms=[26.60595835186541, 26.011249981820583, 30.72670823894441, 33.00937497988343, 30.227541690692306]
EH_PERF TagList detail scroll n=180 median_ms=167.97858336940408 samples_ms=[157.40370843559504, 167.97858336940408, 199.08950000535697, 189.8422084050253, 163.3044999325648]
```
</details>

## 解释和边界

- 中间版本只有 Markdown/链接检测器/Emoji 的改动时，共享、图片、独立三种测高分别为 32.567 / 33.272 / 32.979 ms；复用字体对应文本的测宽结果、避免多余的数组展开后，共享和图片均约 11 ms。独立场景仍需实际测宽。比较不同词典分布时，不能只选最快的缓存命中场景。
- 180 本开启标签且翻译的瀑布流首屏中位时间减少约 40–43 ms。详情列表首屏也有改善，但连续位移没有可靠改善：第一轮慢约 1.8%，第二轮快约 5.4%，与轮内离散程度相比很小。下一步分别查 SwiftUI 布局、单元格身份和菜单成本，不能仅根据绘制前的估高断言滚动提升。
- 新增宽度测试最初直接按 Double 全等比较。连续两次 NSString 测量出现 28 个差值，最大 2.55e-8 pt，实际用于换行的 ceil 全部完全相同。现在新测试同时要求原值误差 ≤ 1e-6 pt 且 ceil **全等**；既有断言未改。覆盖字号 11→23→11、超限、淘汰、重音、标量、图像标题回退、无文本、引用图片、链接与说明顺序以及并发缓存轮换。全类 11 项（含两项计时）通过。
- iPhone 18 Pro 27.0、iPhone 17 Pro 26.5 模拟器各 45 项，其中 42 通过、3 项计时未启用跳过、0 失败。含标签多词搜索的三条 UI 提交路径、翻译更新、词典竞争、搜索编辑、解析器、网格及高度断言。未在此轮重新验证全量布局、真机及像素下载。

```bash
bash Docs/Performance/run.sh base measure PerfTagsTests
bash Docs/Performance/run.sh new measure PerfTagsTests
bash Docs/Performance/run.sh new test PerfTagsTests TagSuggestionEngineTests SearchQueryEditingTests GalleryLocalSearchMatcherTests ListParserTests GalleryDetailParserTests PerfGridTests WaterfallLayoutTests/testThumbnailInformationHeightIsStableAndContentDependent WaterfallLayoutTests/testCacheStatusUsesAStableWaterfallHeight ReadingLibraryTests/testLibraryReconcilesMissingPagesAndCoverOnlyLayout WaterfallLayoutTests/testSearchRootSubmitsCompletedTag WaterfallLayoutTests/testSearchRootSubmitsMultipleTagsWithExistingHistory WaterfallLayoutTests/testSearchRootSubmitsPlainTextAfterClearingTag
```
