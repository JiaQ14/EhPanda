# 第八组：历史快照、混合检索与首屏

2026-12-26 13:02–13:22，北京。隔离 iPhone 18 Pro / iOS 27.0 模拟器，Release，arm64。基线是 6bd2285d 加相同基准，修改版含之前的 Model 8 非唯一索引、列表行和标签优化。不能将本轮差值全部归因于某一个改动。[原理和代价](Database.md)，[环境和复现步骤](README.md)。

## 结论

对生产代码定稿的两轮比较：

- 最近 10 条从 1.49–1.63 ms 到 0.11–0.15 ms（9.96–14.70×）；100 条从 3.92–3.97 ms 到 0.31–0.34 ms（11.81–12.50×）。只测数据库到画廊值，不含搜索界面、App Intent 调用或系统索引写入。绝对节省为几毫秒。
- 完整 4,096 条非预解码历史取回约 5.38–5.62×；含标题匹配约 4×，同时使用标签和标题约 3.1×。在最后主动取出所有标签后，混合检索累计时间约 0.97–1.04×；首轮原型也有 0.96× 的反例。带标签瀑布流预解码取回约 1.04–1.09×，小夹具读取有 0.90–0.93× 的退步。
- 实际 384 条从查询到可见单元格：纯封面 1.28–1.47×，不显示标签的瀑布流 1.17×，带标签瀑布流 1.37–1.46×，带标签的详情列表 1.87–2.11×。界面还有其他成本，不能把前面的查询加速当成 UI 的加速。

## 夹具和计时

1. `PerfDatabaseTests.testHistoryBenchmark` 在独立临时 SQLite 插入 4,096 行，打开日期各异，12 个作者词条，1/16 标题命中 Jade，作者分 8 类。每轮 reset context，预热 1 轮测 5 轮中位数。旧版调用绑定的容器不便注入，夹具复现原请求、批大小、限制和实体转换，省略派发包装；新版调用实际 history 函数。用合成主队列 context 隔离查询算法开销，不包含创建后台 context、切换线程或清 OS 缓存。逐行验证倒序和标签，核对实际匹配 ID，表中校验和为有序的所有返回 ID 按位置加权。最近 10、100 只列读取时间，代码仍在计时后检验标签等结果。
2. 全量与预解码检索词为 Jade；混合检索词为 `artist:author0-1$ Jade`，应返回 256 个匹配项。列出的 load、search、allTags 都从查询开始累计，不可相加。search 不含输入防抖，不是只测热缓存检索；allTags 额外访问全部画廊的标签（包括未命中的）。
3. `testHistoryMountBenchmark` 单独建 384 条的库，用私有 context 再由 UIHostingController 挂载真实 GenericList，检查返回数组最近第一项、集合条目总数及首项可见。read 是该轮读取，mount 从查询开始到产生可见单元格。没有外部 URL、翻译词库、网络、图片 I/O、导航动画、TCA 派发和用户实际手势；不是冷启动到最终像素，也没有统计滚动 FPS。独立新建宿主，1 次预热、5 次计时。主机负载存在波动，以下提供全部样本。
4. 初版对所有来源重排混合查询的条件，定稿只针对数据库快照重排，额外防止历史刷新后提交旧结果。第二轮与第三轮生产代码相同；最后一轮 UI 测试通过生产 Setting 属性传递策略，并增加同一 ID 切换语言与布局的界面用例。

## 初版（13:08 基线，13:11 修改）

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 最近 10 | 1.973 | 0.093 | 21.11× | 330224895 |
| 最近 100 | 4.132 | 0.347 | 11.90× | 30320346450 |
| 全量取回 | 74.789 | 15.238 | 4.91× | 50355389245440 |
| 全量 + 标题匹配 | 81.469 | 21.880 | 3.72× | 50355389245440 |
| 全量 + 标题匹配 + 读完标签 | 81.506 | 84.119 | 0.97× | 50355389245440 |
| 预解码取回 | 73.864 | 74.983 | 0.99× | 50355389245440 |
| 预解码 + 标题匹配 | 80.313 | 81.547 | 0.98× | 50355389245440 |
| 预解码 + 标题匹配 + 读完标签 | 80.345 | 81.577 | 0.98× | 50355389245440 |
| 混合检索取回 | 73.073 | 14.716 | 4.97× | 50355389245440 |
| 混合检索含匹配 | 76.522 | 25.686 | 2.98× | 50355389245440 |
| 混合检索 + 读完标签 | 76.556 | 79.713 | 0.96× | 50355389245440 |
| 纯封面读取 | 7.957 | 1.381 | 5.76× | 用例断言 |
| 纯封面至首屏 | 24.681 | 18.600 | 1.33× | 用例断言 |
| 瀑布流不显示标签读取 | 7.426 | 1.355 | 5.48× | 用例断言 |
| 瀑布流不显示标签至首屏 | 44.340 | 39.849 | 1.11× | 用例断言 |
| 瀑布流带标签读取 | 6.900 | 6.913 | 1.00× | 用例断言 |
| 瀑布流带标签至首屏 | 73.339 | 50.194 | 1.46× | 用例断言 |
| 详情列表带标签读取 | 7.738 | 1.501 | 5.15× | 用例断言 |
| 详情列表带标签至首屏 | 60.068 | 30.578 | 1.96× | 用例断言 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF History recent load n=10 median_ms=1.9725416786968708 samples_ms=[2.142083249054849, 2.1267500706017017, 1.9725416786968708, 1.8909999635070562, 1.7530834302306175] checksum=330224895
EH_PERF History spotlight load n=100 median_ms=4.1317499708384275 samples_ms=[4.163249977864325, 4.361791652627289, 4.1317499708384275, 4.0391250513494015, 4.077958292327821] checksum=30320346450
EH_PERF History all load n=4096 median_ms=74.78904165327549 samples_ms=[74.78904165327549, 74.91087506059557, 74.94183338712901, 74.41745838150382, 73.20291665382683] checksum=50355389245440
EH_PERF History all search n=4096 median_ms=81.46904164459556 samples_ms=[81.46904164459556, 81.47241675760597, 81.62549999542534, 80.94591670669615, 79.64033330790699] checksum=50355389245440
EH_PERF History all allTags n=4096 median_ms=81.50608337018639 samples_ms=[81.50608337018639, 81.51350007392466, 81.66354172863066, 80.98162501119077, 79.6780833043158] checksum=50355389245440
EH_PERF History preloaded load n=4096 median_ms=73.8635000307113 samples_ms=[73.3219999819994, 74.43712500389665, 72.97716662287712, 74.9739584280178, 73.8635000307113] checksum=50355389245440
EH_PERF History preloaded search n=4096 median_ms=80.31287509948015 samples_ms=[79.87637503538281, 81.34570834226906, 79.46237502619624, 81.77391672506928, 80.31287509948015] checksum=50355389245440
EH_PERF History preloaded allTags n=4096 median_ms=80.34475008025765 samples_ms=[79.91283328738064, 81.37829171027988, 79.50520829763263, 81.8140417104587, 80.34475008025765] checksum=50355389245440
EH_PERF History tagFirst load n=4096 median_ms=73.07258329819888 samples_ms=[76.20704174041748, 72.97708326950669, 73.53379169944674, 73.07258329819888, 72.30937504209578] checksum=50355389245440
EH_PERF History tagFirst search n=4096 median_ms=76.52174995746464 samples_ms=[79.69229167792946, 76.52174995746464, 76.9802916329354, 76.44937501754612, 75.89466671925038] checksum=50355389245440
EH_PERF History tagFirst allTags n=4096 median_ms=76.55558327678591 samples_ms=[79.72933340352029, 76.55558327678591, 77.01312506105751, 76.46699994802475, 75.9111667284742] checksum=50355389245440
EH_PERF HistoryUI covers tags=false read n=384 median_ms=7.957416702993214 samples_ms=[7.029833388514817, 12.455624993890524, 7.957416702993214, 12.407708331011236, 7.034624926745892]
EH_PERF HistoryUI covers tags=false mount n=384 median_ms=24.68058338854462 samples_ms=[24.68058338854462, 27.38891658373177, 22.82012498471886, 26.950125000439584, 24.56779161002487]
EH_PERF HistoryUI waterfall tags=false read n=384 median_ms=7.4262082343921065 samples_ms=[11.64829172194004, 7.7607083367183805, 6.859125103801489, 7.4262082343921065, 7.1758333360776305]
EH_PERF HistoryUI waterfall tags=false mount n=384 median_ms=44.339541578665376 samples_ms=[47.73750004824251, 43.6781250173226, 42.43341670371592, 48.43170824460685, 44.339541578665376]
EH_PERF HistoryUI waterfall tags=true read n=384 median_ms=6.899749976582825 samples_ms=[8.670791750773787, 7.70666659809649, 6.828124984167516, 6.899749976582825, 6.847291602753103]
EH_PERF HistoryUI waterfall tags=true mount n=384 median_ms=73.33870825823396 samples_ms=[76.4606250450015, 78.90591665636748, 67.42370838765055, 72.02595833223313, 73.33870825823396]
EH_PERF HistoryUI detail tags=true read n=384 median_ms=7.738083368167281 samples_ms=[7.218791637569666, 8.192416746169329, 7.738083368167281, 7.5226250337436795, 7.84037506673485]
EH_PERF HistoryUI detail tags=true mount n=384 median_ms=60.06849999539554 samples_ms=[60.06849999539554, 59.68695832416415, 58.73079167213291, 61.098541715182364, 60.299833421595395]

EH_PERF History recent load n=10 median_ms=0.0934583367779851 samples_ms=[0.19012507982552052, 0.0934583367779851, 0.091916648671031, 0.12504158075898886, 0.07933331653475761] checksum=330224895
EH_PERF History spotlight load n=100 median_ms=0.3472083481028676 samples_ms=[0.3020833246409893, 0.3833333030343056, 0.3472083481028676, 0.2993750385940075, 0.37908332888036966] checksum=30320346450
EH_PERF History all load n=4096 median_ms=15.237666666507721 samples_ms=[14.659333392046392, 15.237666666507721, 14.350833254866302, 23.711416637524962, 16.963624977506697] checksum=50355389245440
EH_PERF History all search n=4096 median_ms=21.87954168766737 samples_ms=[21.087833330966532, 21.87954168766737, 20.831666653975844, 30.278499936684966, 23.66129169240594] checksum=50355389245440
EH_PERF History all allTags n=4096 median_ms=84.1186250327155 samples_ms=[77.64741661958396, 84.1186250327155, 83.44420825596899, 87.36879169009626, 87.81712502241135] checksum=50355389245440
EH_PERF History preloaded load n=4096 median_ms=74.98291658703238 samples_ms=[72.33837491367012, 73.41837498825043, 82.29591662529856, 74.98291658703238, 75.37379174027592] checksum=50355389245440
EH_PERF History preloaded search n=4096 median_ms=81.5465833293274 samples_ms=[78.80654162727296, 80.08354157209396, 88.8055416289717, 81.5465833293274, 81.95308339782059] checksum=50355389245440
EH_PERF History preloaded allTags n=4096 median_ms=81.57695829868317 samples_ms=[78.83399992715567, 80.11333330068737, 88.83408328983933, 81.57695829868317, 81.98316674679518] checksum=50355389245440
EH_PERF History tagFirst load n=4096 median_ms=14.715583296492696 samples_ms=[16.448333393782377, 16.316333319991827, 14.715583296492696, 13.777291751466691, 14.120499952696264] checksum=50355389245440
EH_PERF History tagFirst search n=4096 median_ms=25.686208275146782 samples_ms=[27.117624995298684, 26.946416590362787, 25.686208275146782, 24.191958364099264, 24.758000043220818] checksum=50355389245440
EH_PERF History tagFirst allTags n=4096 median_ms=79.71295830793679 samples_ms=[81.0187499737367, 80.64241660758853, 79.71295830793679, 78.36750010028481, 78.15691665746272] checksum=50355389245440
EH_PERF HistoryUI covers tags=false read n=384 median_ms=1.3807916548103094 samples_ms=[1.6457916935905814, 1.606291625648737, 1.303041586652398, 1.320500043220818, 1.3807916548103094]
EH_PERF HistoryUI covers tags=false mount n=384 median_ms=18.5995833016932 samples_ms=[21.262666676193476, 18.5995833016932, 17.97437493223697, 16.731291660107672, 18.612708314321935]
EH_PERF HistoryUI waterfall tags=false read n=384 median_ms=1.3552916934713721 samples_ms=[2.504791715182364, 1.4394999016076326, 1.2489167274907231, 1.313250046223402, 1.3552916934713721]
EH_PERF HistoryUI waterfall tags=false mount n=384 median_ms=39.848583401180804 samples_ms=[41.30079166498035, 39.56033324357122, 40.24800006300211, 39.06170837581158, 39.848583401180804]
EH_PERF HistoryUI waterfall tags=true read n=384 median_ms=6.9130416959524155 samples_ms=[6.9130416959524155, 7.355708279646933, 6.9818333722651005, 6.715916679240763, 6.560208275914192]
EH_PERF HistoryUI waterfall tags=true mount n=384 median_ms=50.19358335994184 samples_ms=[50.19358335994184, 54.92683337070048, 52.45179170742631, 48.35487494710833, 48.68162493221462]
EH_PERF HistoryUI detail tags=true read n=384 median_ms=1.5011667273938656 samples_ms=[1.60866673104465, 1.729999901726842, 1.5011667273938656, 1.4054584316909313, 1.4575000386685133]
EH_PERF HistoryUI detail tags=true mount n=384 median_ms=30.577791738323867 samples_ms=[34.1526250122115, 34.738833317533135, 30.577791738323867, 27.679625083692372, 28.547041700221598]
```
</details>

## 定稿（13:15 修改，13:16 基线）

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 最近 10 | 1.487 | 0.149 | 9.96× | 330224895 |
| 最近 100 | 3.967 | 0.336 | 11.81× | 30320346450 |
| 全量取回 | 76.020 | 14.131 | 5.38× | 50355389245440 |
| 全量 + 标题匹配 | 82.649 | 20.714 | 3.99× | 50355389245440 |
| 全量 + 标题匹配 + 读完标签 | 82.687 | 76.619 | 1.08× | 50355389245440 |
| 预解码取回 | 75.878 | 69.647 | 1.09× | 50355389245440 |
| 预解码 + 标题匹配 | 82.404 | 76.213 | 1.08× | 50355389245440 |
| 预解码 + 标题匹配 + 读完标签 | 82.439 | 76.239 | 1.08× | 50355389245440 |
| 混合检索取回 | 74.970 | 14.656 | 5.12× | 50355389245440 |
| 混合检索含匹配 | 78.434 | 25.235 | 3.11× | 50355389245440 |
| 混合检索 + 读完标签 | 78.462 | 81.096 | 0.97× | 50355389245440 |
| 纯封面读取 | 7.231 | 1.421 | 5.09× | 用例断言 |
| 纯封面至首屏 | 26.401 | 17.988 | 1.47× | 用例断言 |
| 瀑布流不显示标签读取 | 7.101 | 2.527 | 2.81× | 用例断言 |
| 瀑布流不显示标签至首屏 | 46.766 | 40.036 | 1.17× | 用例断言 |
| 瀑布流带标签读取 | 6.996 | 7.508 | 0.93× | 用例断言 |
| 瀑布流带标签至首屏 | 71.805 | 49.264 | 1.46× | 用例断言 |
| 详情列表带标签读取 | 6.955 | 1.635 | 4.25× | 用例断言 |
| 详情列表带标签至首屏 | 66.656 | 35.631 | 1.87× | 用例断言 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF History recent load n=10 median_ms=1.4871249441057444 samples_ms=[1.682333298958838, 1.5056249685585499, 1.457958365790546, 1.4871249441057444, 1.4821250224485993] checksum=330224895
EH_PERF History spotlight load n=100 median_ms=3.9673333521932364 samples_ms=[4.148041713051498, 3.932291641831398, 3.946708282455802, 3.9673333521932364, 4.056458245031536] checksum=30320346450
EH_PERF History all load n=4096 median_ms=76.01966673973948 samples_ms=[74.13904170971364, 74.47750004939735, 78.02625000476837, 77.14645832311362, 76.01966673973948] checksum=50355389245440
EH_PERF History all search n=4096 median_ms=82.64887507539243 samples_ms=[80.54624998476356, 81.11695828847587, 84.7629583440721, 83.80649995524436, 82.64887507539243] checksum=50355389245440
EH_PERF History all allTags n=4096 median_ms=82.68687501549721 samples_ms=[80.57641668710858, 81.16045838687569, 84.80383327696472, 83.84179160930216, 82.68687501549721] checksum=50355389245440
EH_PERF History preloaded load n=4096 median_ms=75.87808335665613 samples_ms=[74.90741659421474, 73.50404164753854, 77.82245834823698, 77.14266667608172, 75.87808335665613] checksum=50355389245440
EH_PERF History preloaded search n=4096 median_ms=82.4035833356902 samples_ms=[81.37449994683266, 80.09708335157484, 84.35799996368587, 83.88370834290981, 82.4035833356902] checksum=50355389245440
EH_PERF History preloaded allTags n=4096 median_ms=82.43900001980364 samples_ms=[81.4089166233316, 80.12379158753902, 84.39320826437324, 83.92233331687748, 82.43900001980364] checksum=50355389245440
EH_PERF History tagFirst load n=4096 median_ms=74.97049996163696 samples_ms=[74.10958327818662, 77.5693750474602, 75.29175002127886, 73.83379165548831, 74.97049996163696] checksum=50355389245440
EH_PERF History tagFirst search n=4096 median_ms=78.43387499451637 samples_ms=[77.75045826565474, 81.13908336963505, 78.7020834395662, 77.22295832354575, 78.43387499451637] checksum=50355389245440
EH_PERF History tagFirst allTags n=4096 median_ms=78.46208335831761 samples_ms=[77.7821249794215, 81.17004169616848, 78.74687504954636, 77.24195823539048, 78.46208335831761] checksum=50355389245440
EH_PERF HistoryUI covers tags=false read n=384 median_ms=7.230583345517516 samples_ms=[7.01787497382611, 7.1410833625122905, 7.230583345517516, 8.361791726201773, 7.644541678018868]
EH_PERF HistoryUI covers tags=false mount n=384 median_ms=26.40112501103431 samples_ms=[24.333208333700895, 24.964833399280906, 26.40112501103431, 29.469916713424027, 27.163208345882595]
EH_PERF HistoryUI waterfall tags=false read n=384 median_ms=7.101499941200018 samples_ms=[6.929708295501769, 7.09004164673388, 7.147208321839571, 7.1222500409930944, 7.101499941200018]
EH_PERF HistoryUI waterfall tags=false mount n=384 median_ms=46.766416635364294 samples_ms=[44.45258330088109, 47.6617916719988, 47.7228332310915, 45.225708396174014, 46.766416635364294]
EH_PERF HistoryUI waterfall tags=true read n=384 median_ms=6.996041629463434 samples_ms=[6.90054171718657, 6.955208373256028, 7.948999991640449, 6.996041629463434, 7.259208359755576]
EH_PERF HistoryUI waterfall tags=true mount n=384 median_ms=71.80454162880778 samples_ms=[74.00520832743496, 70.43349999003112, 70.86158322636038, 72.87737494334579, 71.80454162880778]
EH_PERF HistoryUI detail tags=true read n=384 median_ms=6.955291726626456 samples_ms=[7.291875081136823, 10.087375063449144, 6.955291726626456, 6.861708359792829, 6.719583296217024]
EH_PERF HistoryUI detail tags=true mount n=384 median_ms=66.65616668760777 samples_ms=[68.8242083415389, 73.76504177227616, 66.65616668760777, 60.27837505098432, 58.03008330985904]

EH_PERF History recent load n=10 median_ms=0.14937494415789843 samples_ms=[0.1705000177025795, 0.10533328168094158, 0.17612497322261333, 0.14937494415789843, 0.10204175487160683] checksum=330224895
EH_PERF History spotlight load n=100 median_ms=0.33587496727705 samples_ms=[0.3172500291839242, 0.33587496727705, 0.31154160387814045, 0.35233329981565475, 0.3530415706336498] checksum=30320346450
EH_PERF History all load n=4096 median_ms=14.131333329714835 samples_ms=[14.131333329714835, 24.659416754730046, 14.324833289720118, 13.92924995161593, 14.056125073693693] checksum=50355389245440
EH_PERF History all search n=4096 median_ms=20.714333397336304 samples_ms=[20.694166654720902, 31.082333414815366, 24.08424997702241, 20.44579165522009, 20.714333397336304] checksum=50355389245440
EH_PERF History all allTags n=4096 median_ms=76.61945838481188 samples_ms=[76.40504161827266, 92.19220839440823, 79.22204164788127, 75.89849992655218, 76.61945838481188] checksum=50355389245440
EH_PERF History preloaded load n=4096 median_ms=69.64724999852479 samples_ms=[78.9159582927823, 69.64724999852479, 69.62891668081284, 68.98591667413712, 70.21145825274289] checksum=50355389245440
EH_PERF History preloaded search n=4096 median_ms=76.21254166588187 samples_ms=[85.3589583421126, 76.21254166588187, 76.1746249627322, 75.52112499251962, 76.86112495139241] checksum=50355389245440
EH_PERF History preloaded allTags n=4096 median_ms=76.23875001445413 samples_ms=[85.38558334112167, 76.23875001445413, 76.20120828505605, 75.5426250398159, 76.88483328092843] checksum=50355389245440
EH_PERF History tagFirst load n=4096 median_ms=14.656416606158018 samples_ms=[13.601666665636003, 13.658375013619661, 14.656416606158018, 18.246166640892625, 17.384583363309503] checksum=50355389245440
EH_PERF History tagFirst search n=4096 median_ms=25.23479168303311 samples_ms=[23.811125080101192, 23.95308332052082, 25.23479168303311, 28.65066670347005, 28.155500069260597] checksum=50355389245440
EH_PERF History tagFirst allTags n=4096 median_ms=81.09583333134651 samples_ms=[76.49929169565439, 76.11458329483867, 81.09583333134651, 81.68299996759742, 82.3843750404194] checksum=50355389245440
EH_PERF HistoryUI covers tags=false read n=384 median_ms=1.4213749673217535 samples_ms=[2.470083301886916, 1.4213749673217535, 1.2715833727270365, 1.3560833176597953, 3.967750002630055]
EH_PERF HistoryUI covers tags=false mount n=384 median_ms=17.98841659910977 samples_ms=[24.776958394795656, 17.192041617818177, 16.347625060006976, 17.98841659910977, 23.025625036098063]
EH_PERF HistoryUI waterfall tags=false read n=384 median_ms=2.5267916498705745 samples_ms=[1.3824999332427979, 2.5267916498705745, 1.5337084187194705, 2.9069583397358656, 2.812583348713815]
EH_PERF HistoryUI waterfall tags=false mount n=384 median_ms=40.03645828925073 samples_ms=[40.03645828925073, 39.33195839636028, 39.68308342155069, 40.92766670510173, 41.669833357445896]
EH_PERF HistoryUI waterfall tags=true read n=384 median_ms=7.508041686378419 samples_ms=[7.508041686378419, 6.909583345986903, 6.752708344720304, 13.505625072866678, 15.507166623137891]
EH_PERF HistoryUI waterfall tags=true mount n=384 median_ms=49.2638333234936 samples_ms=[49.2638333234936, 47.7169583318755, 47.63520834967494, 58.34054166916758, 66.94479158613831]
EH_PERF HistoryUI detail tags=true read n=384 median_ms=1.6346249030902982 samples_ms=[1.5327082946896553, 1.4585833996534348, 1.6346249030902982, 2.3024582769721746, 2.7708749985322356]
EH_PERF HistoryUI detail tags=true mount n=384 median_ms=35.63149995170534 samples_ms=[35.63149995170534, 28.220125008374453, 28.642666642554104, 39.1043332638219, 37.906625075265765]
```
</details>

## 完整数据库类（13:19 修改，13:20 基线）

本组同时包含第一轮的数据库混合写入，未将其与历史读取相加。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 数据库混合写入 | 347.417 | 5.204 | 66.76× | 640800 |
| 最近 10 | 1.627 | 0.111 | 14.70× | 330224895 |
| 最近 100 | 3.924 | 0.314 | 12.50× | 30320346450 |
| 全量取回 | 79.775 | 14.195 | 5.62× | 50355389245440 |
| 全量 + 标题匹配 | 86.322 | 20.635 | 4.18× | 50355389245440 |
| 全量 + 标题匹配 + 读完标签 | 86.370 | 76.476 | 1.13× | 50355389245440 |
| 预解码取回 | 77.964 | 75.132 | 1.04× | 50355389245440 |
| 预解码 + 标题匹配 | 84.764 | 82.308 | 1.03× | 50355389245440 |
| 预解码 + 标题匹配 + 读完标签 | 84.792 | 82.337 | 1.03× | 50355389245440 |
| 混合检索取回 | 78.324 | 16.132 | 4.86× | 50355389245440 |
| 混合检索含匹配 | 82.163 | 26.708 | 3.08× | 50355389245440 |
| 混合检索 + 读完标签 | 82.180 | 78.832 | 1.04× | 50355389245440 |
| 纯封面读取 | 7.424 | 1.432 | 5.18× | 用例断言 |
| 纯封面至首屏 | 24.571 | 19.240 | 1.28× | 用例断言 |
| 瀑布流不显示标签读取 | 7.269 | 2.138 | 3.40× | 用例断言 |
| 瀑布流不显示标签至首屏 | 46.055 | 39.207 | 1.17× | 用例断言 |
| 瀑布流带标签读取 | 7.436 | 8.260 | 0.90× | 用例断言 |
| 瀑布流带标签至首屏 | 74.081 | 54.163 | 1.37× | 用例断言 |
| 详情列表带标签读取 | 7.420 | 1.626 | 4.56× | 用例断言 |
| 详情列表带标签至首屏 | 62.629 | 29.645 | 2.11× | 用例断言 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Database cacheGalleries median_ms=347.4169969558716 samples_ms=[351.7279624938965, 354.91907596588135, 345.7050323486328, 332.57198333740234, 337.84401416778564, 347.4169969558716, 350.7789373397827] checksum=640800
EH_PERF History recent load n=10 median_ms=1.627291669137776 samples_ms=[1.62604171782732, 1.5896250260993838, 1.6410833923146129, 1.6539166681468487, 1.627291669137776] checksum=330224895
EH_PERF History spotlight load n=100 median_ms=3.9241666672751307 samples_ms=[3.908375045284629, 4.047500086016953, 3.8784999633207917, 3.9241666672751307, 3.9443332934752107] checksum=30320346450
EH_PERF History all load n=4096 median_ms=79.77495831437409 samples_ms=[76.64566661696881, 75.9495833190158, 79.94295831304044, 81.18787501007318, 79.77495831437409] checksum=50355389245440
EH_PERF History all search n=4096 median_ms=86.3218333106488 samples_ms=[83.72754161246121, 82.97116670291871, 87.03658333979547, 87.95929176267236, 86.3218333106488] checksum=50355389245440
EH_PERF History all allTags n=4096 median_ms=86.3697916502133 samples_ms=[83.75520829576999, 82.99949998036027, 87.07512496039271, 88.00366672221571, 86.3697916502133] checksum=50355389245440
EH_PERF History preloaded load n=4096 median_ms=77.9636666411534 samples_ms=[81.1266666278243, 80.79079166054726, 77.9636666411534, 72.32683338224888, 72.57345831021667] checksum=50355389245440
EH_PERF History preloaded search n=4096 median_ms=84.7636666148901 samples_ms=[87.66524994280189, 87.72983332164586, 84.7636666148901, 79.14654177147895, 79.04479163698852] checksum=50355389245440
EH_PERF History preloaded allTags n=4096 median_ms=84.79237498249859 samples_ms=[87.70899998489767, 87.76545827277005, 84.79237498249859, 79.171416698955, 79.07129172235727] checksum=50355389245440
EH_PERF History tagFirst load n=4096 median_ms=78.3237082650885 samples_ms=[77.68004166428, 78.68641661480069, 79.08383326139301, 77.29245827067643, 78.3237082650885] checksum=50355389245440
EH_PERF History tagFirst search n=4096 median_ms=82.16291666030884 samples_ms=[81.11320831812918, 82.26204162929207, 82.82683335710317, 81.00420830305666, 82.16291666030884] checksum=50355389245440
EH_PERF History tagFirst allTags n=4096 median_ms=82.18012494035065 samples_ms=[81.15012501366436, 82.30033330619335, 82.86887500435114, 81.04499999899417, 82.18012494035065] checksum=50355389245440
EH_PERF HistoryUI covers tags=false read n=384 median_ms=7.424291572533548 samples_ms=[7.424291572533548, 7.129666744731367, 7.7093333238735795, 8.74783331528306, 7.019291748292744]
EH_PERF HistoryUI covers tags=false mount n=384 median_ms=24.571083369664848 samples_ms=[24.893749970942736, 24.571083369664848, 25.564208277501166, 24.16058338712901, 22.81937503721565]
EH_PERF HistoryUI waterfall tags=false read n=384 median_ms=7.268749992363155 samples_ms=[6.675416720099747, 6.945083383470774, 7.41433328948915, 7.268749992363155, 7.488916744478047]
EH_PERF HistoryUI waterfall tags=false mount n=384 median_ms=46.05483333580196 samples_ms=[43.677541660144925, 47.23470832686871, 45.44187500141561, 46.667333343066275, 46.05483333580196]
EH_PERF HistoryUI waterfall tags=true read n=384 median_ms=7.436291663907468 samples_ms=[8.4091667085886, 7.436291663907468, 7.1200833190232515, 8.016750100068748, 7.110958336852491]
EH_PERF HistoryUI waterfall tags=true mount n=384 median_ms=74.0810832940042 samples_ms=[75.2391250571236, 75.98520827013999, 74.0810832940042, 71.6401666868478, 70.78841666225344]
EH_PERF HistoryUI detail tags=true read n=384 median_ms=7.42033333517611 samples_ms=[7.42033333517611, 7.527083391323686, 7.144708302803338, 7.1091249119490385, 7.503375061787665]
EH_PERF HistoryUI detail tags=true mount n=384 median_ms=62.62924999464303 samples_ms=[68.74604162294418, 60.85141666699201, 61.228208360262215, 62.62924999464303, 63.454791670665145]

EH_PERF Database cacheGalleries median_ms=5.2040815353393555 samples_ms=[5.910038948059082, 4.966974258422852, 8.668899536132812, 6.763935089111328, 5.2040815353393555, 4.9430131912231445, 4.8999786376953125] checksum=640800
EH_PERF History recent load n=10 median_ms=0.11070829350501299 samples_ms=[0.14833337627351284, 0.07808324880897999, 0.11070829350501299, 0.09912496898323298, 0.13462500646710396] checksum=330224895
EH_PERF History spotlight load n=100 median_ms=0.3139582695439458 samples_ms=[0.3306666621938348, 0.37649995647370815, 0.2869999734684825, 0.2856666687875986, 0.3139582695439458] checksum=30320346450
EH_PERF History all load n=4096 median_ms=14.195291674695909 samples_ms=[18.993083271197975, 13.628624961711466, 13.862166670151055, 14.195291674695909, 14.59795841947198] checksum=50355389245440
EH_PERF History all search n=4096 median_ms=20.635124994441867 samples_ms=[25.48295829910785, 20.223166677169502, 20.469541661441326, 20.635124994441867, 21.218375070020556] checksum=50355389245440
EH_PERF History all allTags n=4096 median_ms=76.47604157682508 samples_ms=[80.15449997037649, 75.41508332360536, 76.47604157682508, 77.45108334347606, 75.78862505033612] checksum=50355389245440
EH_PERF History preloaded load n=4096 median_ms=75.1319999108091 samples_ms=[80.61712502967566, 79.51375003904104, 75.1319999108091, 69.43000003229827, 72.73100002203137] checksum=50355389245440
EH_PERF History preloaded search n=4096 median_ms=82.30795827694237 samples_ms=[87.2209999943152, 86.19075000751764, 82.30795827694237, 76.17962500080466, 79.24737501889467] checksum=50355389245440
EH_PERF History preloaded allTags n=4096 median_ms=82.33712497167289 samples_ms=[87.2500833356753, 86.22770837973803, 82.33712497167289, 76.20820833835751, 79.27612506318837] checksum=50355389245440
EH_PERF History tagFirst load n=4096 median_ms=16.132083372212946 samples_ms=[14.536875067278743, 16.885999939404428, 16.805416671559215, 16.132083372212946, 16.08162501361221] checksum=50355389245440
EH_PERF History tagFirst search n=4096 median_ms=26.707875076681376 samples_ms=[25.12091665994376, 27.559416717849672, 27.56895835045725, 26.662291609682143, 26.707875076681376] checksum=50355389245440
EH_PERF History tagFirst allTags n=4096 median_ms=78.83241667877883 samples_ms=[77.64166663400829, 80.48604161012918, 78.85233336128294, 78.83241667877883, 78.28933338169008] checksum=50355389245440
EH_PERF HistoryUI covers tags=false read n=384 median_ms=1.4321249909698963 samples_ms=[1.290791667997837, 1.7501666443422437, 1.4321249909698963, 1.4143332373350859, 1.6552916495129466]
EH_PERF HistoryUI covers tags=false mount n=384 median_ms=19.240499939769506 samples_ms=[16.78349997382611, 22.613874985836446, 20.075458334758878, 19.240499939769506, 17.255291691981256]
EH_PERF HistoryUI waterfall tags=false read n=384 median_ms=2.1379583049565554 samples_ms=[1.2589582474902272, 2.9393333243206143, 2.1379583049565554, 2.203500014729798, 1.8518749857321382]
EH_PERF HistoryUI waterfall tags=false mount n=384 median_ms=39.20724999625236 samples_ms=[37.872541579417884, 39.20724999625236, 37.98541671130806, 39.46387500036508, 45.87874992284924]
EH_PERF HistoryUI waterfall tags=true read n=384 median_ms=8.259624941274524 samples_ms=[8.259624941274524, 8.162208367139101, 16.45500003360212, 7.220541592687368, 8.356583304703236]
EH_PERF HistoryUI waterfall tags=true mount n=384 median_ms=54.16312499437481 samples_ms=[47.367916675284505, 50.93437503091991, 60.323333367705345, 54.16312499437481, 54.861500044353306]
EH_PERF HistoryUI detail tags=true read n=384 median_ms=1.6258333344012499 samples_ms=[1.5297499485313892, 1.6258333344012499, 2.0985000301152468, 1.820625038817525, 1.5937916468828917]
EH_PERF HistoryUI detail tags=true mount n=384 median_ms=29.644833295606077 samples_ms=[28.29558332450688, 29.644833295606077, 35.001249983906746, 35.17083334736526, 29.609541641548276]
```
</details>

## 回归

- 27.0 与 26.5 两套隔离 iPhone 模拟器定向各 131 项，118 通过、13 个计时默认跳过、无失败。包括实际 SQLite 待保存的增删改、limit 0 和 2、重复 ID、清空后持有的快照、同 ID 不同标签、相同 JSON 不同编码、正反向标签和文本组合、刷新和清空时到达的旧结果。另含进度、索引、迁移、隐私、搜索编辑、选取的系统索引模拟用例和 25 个瀑布流布局/刷新状态测试。
- 最后新增 `testHistoryGridReconfiguresSameIDWithNewLanguage`。UIHostingController 承载真实纯封面列表并切成瀑布流，保持 ID 不变，只变更标签，校验可见单元格的本地化辅助功能语言。更新测试后整类在 27.0 优化版 9 项通过、基线 4 项通过（含计时），26.5 优化版 6 通过、3 计时跳过。此前待查的标题与搜索焦点不在本组。
- 同步 PerfDatabaseTests.swift 到隔离的基线测试目录并按 README 构建，切换 PERF_SIM 后执行。第一次/第二次对照只选 testHistoryPendingChangesDuplicatesAndClear、testHistoryBenchmark 和 testHistoryMountBenchmark。无 EH_PERF 时默认跳过计时，以下 test 命令在当前源码上会比 131 项再多一个新增的语言用例。

```bash
bash Docs/Performance/run.sh base measure PerfDatabaseTests
bash Docs/Performance/run.sh new measure PerfDatabaseTests
bash Docs/Performance/run.sh new test PerfReadingTests PerfDatabaseTests PerfShelfTests PerfLibraryTests PerfTagsTests PerfDownloadsTests GalleryIdentityTests GalleryLocalSearchMatcherTests GalleryCacheLibraryIndexTests ListParserTests GalleryDetailParserTests \
    ReadingLibraryTests/testProgressUpgradeBookmarksAndHistoryClearSurviveReload \
    ReadingLibraryTests/testReaderEntryImmediatelyPublishesOneBookAcrossWindows \
    ReadingLibraryTests/testContinueReadingSelectionRestoresTabBar \
    ReadingLibraryTests/testHomeShelfDeduplicatesBeforeLimitingAndKeepsOrder \
    ReadingLibraryTests/testLegacyProgressNeedsVisibleHistoryAndNeverOverridesMetadata \
    ReadingLibraryTests/testResumeFinishRestartAndManualStatusKeepBookmarks \
    ReadingLibraryTests/testReaderOwnershipAndQueueSurviveTwentySwitches \
    ReadingLibraryTests/testLibrarySeparatesTasksAndFiltersStatusBeforeSorting \
    ReadingLibraryTests/testThousandBookIndexAndTenThousandRecordSearch \
    PerfMigrationTests \
    PerfIndexesTests/testNonuniqueGIDsAndHistoryChanges \
    Beta4Tests/testPrivateSessionRejectsDeferredWritesButAllowsExplicitRemoval \
    Beta4Tests/testHistoryClearRejectsPendingSnapshotsAndFilters \
    SearchQueryEditingTests \
    TagSuggestionEngineTests \
    AppIntentsTests/testEntityMergeKeepsRecentOrderAndUsesCachedLocalCover \
    AppIntentsTests/testPrivateBrowsingSkipsIndexingButStillAllowsTurningOffSpotlight \
    AppIntentsTests/testClearingHistoryWhilePrivateDeletesIndexUntilRecordingResumes \
    AppIntentsTests/testAppWindowNavigationStateIsIndependent \
    AppIntentsTests/testSpotlightSynchronizationSkipsUnchangedSnapshots \
    WaterfallLayoutTests/testPinchDensityUsesViewportWidthAndClampsToReadableColumns \
    WaterfallLayoutTests/testPinchReflowKeepsAnchorAndClampsToContent \
    WaterfallLayoutTests/testThumbnailInformationHeightIsStableAndContentDependent \
    WaterfallLayoutTests/testCacheStatusUsesAStableWaterfallHeight \
    WaterfallLayoutTests/testPlacesItemsInShortestColumnAndBreaksTiesToLeadingColumn \
    WaterfallLayoutTests/testFullWidthItemStartsBelowEveryColumn \
    WaterfallLayoutTests/testLargeLayoutStaysInsideBoundsWithoutOverlaps \
    WaterfallLayoutTests/testEmptyLayoutHasNoContentHeight \
    WaterfallLayoutTests/testInvalidGeometryReturnsEmptyLayout \
    WaterfallLayoutTests/testIncrementalMeasuredHeightRelayoutMatchesFullCalculation \
    WaterfallLayoutTests/testMeasuredHeightUpdatesKeepGalleryColumnsStable \
    WaterfallLayoutTests/testSpatialQueryMatchesBruteForceAfterHeightChangesAndAppend \
    WaterfallLayoutTests/testDiffableAppendSnapshotAfterLayoutItemsMatchesFullCalculation \
    WaterfallLayoutTests/testDiffableReplacementSnapshotAfterLayoutItemsMatchesFullCalculation \
    WaterfallLayoutTests/testDatasetClassifierRecognizesAppendWithinSameDataset \
    WaterfallLayoutTests/testDatasetClassifierRejectsSharedPrefixAcrossDatasets \
    WaterfallLayoutTests/testDatasetClassifierReplacesIdenticalItemsAfterFullReload \
    WaterfallLayoutTests/testContentCommitGateDefersChangesUntilScrollingAndPendingCommitsFinish \
    WaterfallLayoutTests/testRefreshStateMachineWaitsForCommittedContentAfterOperationCompletes \
    WaterfallLayoutTests/testRefreshStateMachineWaitsForFastOperationGestureToEnd \
    WaterfallLayoutTests/testRefreshStateMachineAcceptsContentBeforeOperationCompletes \
    WaterfallLayoutTests/testRefreshStateMachineAcceptsCoalescedTerminalContentUpdate \
    WaterfallLayoutTests/testRefreshStateMachineAcceptsCoalescedTerminalContentAfterOperationCompletes \
    WaterfallLayoutTests/testRefreshWaitsWhenScrollEndsBeforeDeferredTerminalRevisionCommits \
    WaterfallLayoutTests/testRefreshStateMachineRejectsDuplicateRefreshesAndCompletions
```
