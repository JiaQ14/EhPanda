# 第二十六组：把详情预览的 Store 推迟到实际挂载

北京时间 2026-12-26 20:32 起。代码 `a4f9ff3e`；对照 181 `6bd2285d`，本轮前生产版本 `c3870936`。专用模拟器，Xcode 27.3，Release arm64，合成数据。只用本地分支。承接[第十组](Results-10.md)、[第十一组](Results-11.md)。

## 找到的工作与改动

- 有预览时，SwiftUI 会在列表滚动时构造 `contextMenu` 的 preview 视图值。旧初始化器直接建 DetailReducer.State，包含阅读、归档、评论容器、预览等子状态和独立 UUID，再组装 TCA Store。即使没有一次真正长按也有成本。临时在旧初始化路径和改后工厂各放同样的一次性静态探针：只跑四个 PerfTags 计时，旧路径在 TagMenu 期间打印 `EH_PERF PreviewStore built`，新工厂未打印。**只验证是否触发，不代表次数或内存计量。** 已移除探针。
- 改为在 `@StateObject` 的自动闭包内调用工厂（包括 State 构造）。视图未挂载时只保存待执行闭包和输入；同一次打开重算 body 沿用自己的 Store，不和其他行/窗口共享。菜单入参改用第十一组的 Entry 比较内容，避免只按 gid 比对就忽略同一本的新资料。行身份仍是 gid，打开身份仍是 gid + 本行预览消失计数，不拿标签版本代替内容相等。原有分享 sheet 仍在重建边界外，侧滑、拖放、收藏二级菜单和下载菜单不变。共享该修饰器的主页、搜索和网格同样走这条路径，但没有据此推算它们的节省时间。
- **代价和边界**：原来预付的 State 和 Store 初始化移到长按预览真正挂载时；加入一次延迟闭包与状态持有，同 ID 元数据比较在不同标签快照上可能展开标签。已打开的预览在一次展示内维持初始内容和数据库更新，不跟着列表重建重置；关闭仍派发 teardown，下次再取新的行内容。没测真机长按首帧、峰值内存、菜单动画或网络，不能把跳转总耗时当作帧率。后续需在真机手动复核连续两次收藏子菜单、右键、拖出、多窗口和分享。
- **撤回的尝试**：给详情 List 集中挂一个分享 sheet，并让下载菜单不挂 sheet。单轮 plain 有改善，tags/actions 深跳反而增加；不足以改变原有分享呈现边界，已完整撤回。未移除任何手势或通过不建菜单来提高成绩。

## 口径

沿用 `PerfTagsTests/testMenuScrollBenchmark`：实际 GenericList 详情模式，384 项无封面 URL、无 galleryURL、1–12 标签。plain 是标准菜单隐藏标签、tags 是标准菜单加译文、actions 是下载菜单加两侧动作。预热一轮，再五轮取中位数，单位 ms。mount 截至宿主列表可见；scroll12 是按视口高度 1、2、3、5、9、16、32、16、9、5、2、0 倍同步切换并布局的总时间。最深可见下标、总数与回到首行的高度都要核对。没有真正打开菜单。各轮与编译及其他计时串行执行。下表的版本差为此前与本轮的**累计**效果，本轮独立收益参考实验表，不拼接不同口径的数字。

## iPhone 18 Pro / iOS 27.0

第一组先分支再基线；第二组先基线再分支。表格按 181 → 分支排列，倍数 = 181 / 分支。

| 场景 | 181 一 | 分支一 | 倍数一 | 181 二 | 分支二 | 倍数二 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| TagMenu plain mount n=384 | 131.096 | 25.284 | 5.18× | 128.899 | 23.558 | 5.47× |
| TagMenu plain scroll12 n=384 | 244.173 | 235.223 | 1.04× | 246.707 | 234.850 | 1.05× |
| TagMenu tags mount n=384 | 128.725 | 29.277 | 4.40× | 131.196 | 28.293 | 4.64× |
| TagMenu tags scroll12 n=384 | 304.279 | 311.026 | 0.98× | 314.090 | 304.138 | 1.03× |
| TagMenu actions mount n=384 | 124.379 | 26.832 | 4.64× | 131.011 | 28.936 | 4.53× |
| TagMenu actions scroll12 n=384 | 308.197 | 294.255 | 1.05× | 313.929 | 313.579 | 1.00× |

- 三场景首屏累计 **4.40–5.47×**，并非本轮单独获得。第十组出现过的持续负收益本次没有重现到相同程度。深跳 plain 约少 9–12 ms，tags 一轮多 6.75 ms、另一轮少 9.95 ms，actions 少 0.35–13.94 ms。带标签的深跳应视为**接近持平，不能宣布已稳定提速**。最深下标固定为 206/204/204。
- 对本轮前的同日单次采样，plain 深跳 265.98 → 234.85–235.22 ms，首屏 28.90 → 23.56–25.28 ms。单次前值可能受主机波动影响，不可把差额都归于延迟构造。两个标签场景之前是 314.87/308.92 ms，与最终采样区间相近。
- 无菜单 180 项来自同一脚本串行运行的另一项测试。无菜单 detail 7 次跳转一轮快 25.95 ms，另一轮慢 3.81 ms，说明环境波动不容忽视。只有有菜单的路径会创建预览。

| 辅助对照 | 181 一 | 分支一 | 181 二 | 分支二 |
| --- | ---: | ---: | ---: | ---: |
| TagList waterfall mount n=180 | 78.949 | 39.028 | 77.150 | 37.777 |
| TagList waterfall scroll n=180 | 109.104 | 98.798 | 116.830 | 94.003 |
| TagList detail mount n=180 | 43.772 | 27.856 | 41.800 | 27.534 |
| TagList detail scroll n=180 | 185.507 | 159.554 | 179.362 | 183.173 |

### 探索阶段（非定稿）

按运行顺序列出。撤回的分享试验和延迟构造试验互相独立，后者没有叠加前者，探针仅用于定位。各列都通过四项计时测试。

| 场景 | 181 | c3870936 | 共享 sheet | 延迟工厂探针版 | 181 再测 |
| --- | ---: | ---: | ---: | ---: | ---: |
| TagMenu plain mount n=384 | 129.800 | 28.898 | 27.686 | 24.898 | 126.096 |
| TagMenu plain scroll12 n=384 | 246.527 | 265.981 | 246.580 | 219.373 | 238.779 |
| TagMenu tags mount n=384 | 132.271 | 31.194 | 33.284 | 31.751 | 135.800 |
| TagMenu tags scroll12 n=384 | 311.177 | 314.869 | 329.376 | 316.303 | 331.519 |
| TagMenu actions mount n=384 | 124.795 | 31.271 | 27.754 | 29.783 | 127.824 |
| TagMenu actions scroll12 n=384 | 319.236 | 308.918 | 342.202 | 316.277 | 340.970 |

## iPad mini A17 Pro / iPadOS 26.5

一轮先基线后分支，各四项计时用例通过。最深下标都是 267。首屏累计 2.88–3.18×，深跳 1.01–1.19×。可见范围不同，不和手机合并，单轮不能排除顺序和热机影响。

| 场景 | 181 | 分支 | 倍数 |
| --- | ---: | ---: | ---: |
| TagMenu plain mount n=384 | 114.065 | 35.913 | 3.18× |
| TagMenu plain scroll12 n=384 | 290.377 | 287.899 | 1.01× |
| TagMenu tags mount n=384 | 124.911 | 42.614 | 2.93× |
| TagMenu tags scroll12 n=384 | 437.335 | 366.328 | 1.19× |
| TagMenu actions mount n=384 | 122.782 | 42.649 | 2.88× |
| TagMenu actions scroll12 n=384 | 394.464 | 359.329 | 1.10× |

## 回归与风险

- 新增 `PerfShelfTests/testPreviewDefersStoreAndReopensWithFreshContent`。使用 UIHostingController 和无外部依赖的计数 reducer；挂带预览的菜单和构造未显示视图时不建 Store。直接挂载后重算同一身份不重复创建；模拟消失后修订号更换，同 gid 新标题、另一本分别获得独立的取消域，三轮出现和 teardown 的域匹配。与原有分享测试（连续两次）互补，**不等同于触发系统真实长按或操作子菜单**。
- iPhone 18 Pro 27.0 / iPad mini 26.5 定向回归各 28 项，其中 24 通过，4 项计时按开关跳过，0 失败。包括分页与 500 行按需加载、同 ID 元数据与语言、搜索前后几何和锚点、书库、动作、窗口与分享。iPhone 另有一轮单测直接验证预览挂载。功能回归与计时不要合并成不重复的用例数。
- 下一步：有真实本地封面的连续滚动，与上述无图同步跳转分开；先复测第七组启动准备/写入提交，再看阅读器首图、长列表可见项及文件读写。

## 复现

按 [README](README.md) 准备基线、PERF_ROOT 与 PERF_SIM，编译相应的 Release 后再运行。测试类由同一份源码注册到基线，新增预览用例在 `!PERF_BASELINE` 内。以下列出手机的定稿顺序；平板同一功能组，计时顺序为 base 后 new。

```bash
bash Docs/Performance/run.sh new measure PerfTagsTests
bash Docs/Performance/run.sh base measure PerfTagsTests
bash Docs/Performance/run.sh base measure PerfTagsTests
bash Docs/Performance/run.sh new measure PerfTagsTests
bash Docs/Performance/run.sh new test PerfTagsTests PerfShelfTests/testDetailRowsAreLazyAndKeepPagination PerfShelfTests/testPreviewDefersStoreAndReopensWithFreshContent PerfShelfTests/testCoverRemovalAndLinkAreRevalidated PerfGridTests/testGridUpdatesKeepLatestActionsAndSameIDMetadata PerfDatabaseTests/testGalleryListSnapshotSeparatesContentFromIdentity PerfDatabaseTests/testHistoryGridReconfiguresSameIDWithNewLanguage ReadingLibraryTests/testSharePresentsAgainWhenPreviewIsDismissed ReadingLibraryTests/testLibraryScreensAtDeviceWidth ReadingLibraryTests/testContinueReadingSelectionRestoresTabBar WaterfallLayoutTests/testScrolledDetailListSearchPreservesVisibleGallery WaterfallLayoutTests/testShowAllDetailSearchPreservesNavigationGeometry WaterfallLayoutTests/testDetailListSearchPreservesItemGeometry AppIntentsTests/testDetailSessionsUseIndependentCancellationScopes AppIntentsTests/testGallerySceneActivityRoutesToGalleryWindow AppIntentsTests/testGallerySceneActivityPreservesSheetDetachmentToken
```

<details>
<summary>原始计时（时间顺序，分段对应版本）</summary>

```text
手机 181 首次
EH_PERF TagMenu plain mount n=384 median_ms=129.80037496890873 samples_ms=[129.80037496890873, 135.4164166841656, 123.68950003292412, 128.389083314687, 133.0899166641757] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=246.52691674418747 samples_ms=[246.0427082842216, 302.30570829007775, 246.52691674418747, 234.8815833684057, 249.78270824067295] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=132.27075000759214 samples_ms=[132.27075000759214, 141.50854165200144, 137.06862495746464, 131.11575006041676, 124.64733328670263] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=311.17691670078784 samples_ms=[303.96458331961185, 311.17691670078784, 349.43937498610467, 351.0301250498742, 304.6632499899715] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=124.79466665536165 samples_ms=[137.60470831766725, 130.54166664369404, 124.79466665536165, 121.88954162411392, 118.73787501826882] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=319.23641671892256 samples_ms=[270.9431665716693, 341.2752916337922, 353.61508338246495, 319.23641671892256, 293.97454170975834] deepest=[204, 204, 204, 204, 204]

手机 c3870936
EH_PERF TagMenu plain mount n=384 median_ms=28.898333315737545 samples_ms=[30.485541676171124, 28.898333315737545, 31.543541699647903, 24.764750036410987, 27.368791634216905] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=265.9805417060852 samples_ms=[272.559208329767, 287.8235833486542, 265.9805417060852, 261.5930000320077, 235.62400008086115] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=31.19379165582359 samples_ms=[32.19850000459701, 28.636208386160433, 30.257666599936783, 35.04912497010082, 31.19379165582359] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=314.8690416710451 samples_ms=[310.70262496359646, 340.9853749908507, 295.4250416951254, 314.8690416710451, 372.25074996240437] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=31.27070830669254 samples_ms=[29.03895836789161, 31.27070830669254, 25.190333370119333, 33.78154174424708, 31.47241671103984] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=308.9178749360144 samples_ms=[281.31558327004313, 378.0112500535324, 319.3489166442305, 308.9178749360144, 308.63329174462706] deepest=[204, 204, 204, 204, 204]

手机 共享 sheet（已撤回）
EH_PERF PreviewStore built
EH_PERF TagMenu plain mount n=384 median_ms=27.686458313837647 samples_ms=[26.896541588939726, 27.686458313837647, 22.627416648902, 29.84366670716554, 31.926208292134106] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=246.58024997916073 samples_ms=[246.58024997916073, 242.1262499410659, 233.4035832900554, 303.0608750414103, 313.2007083622739] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=33.28387497458607 samples_ms=[35.701291635632515, 33.291750005446374, 33.28387497458607, 25.50366660580039, 29.781958321109414] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=329.37604165636003 samples_ms=[361.27241665963084, 332.97683333512396, 329.37604165636003, 301.8982916837558, 297.64279164373875] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=27.75379177182913 samples_ms=[35.34966672305018, 27.75379177182913, 24.594250018708408, 37.42837498430163, 27.1111250622198] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=342.20225003082305 samples_ms=[350.76204163488, 385.0338333286345, 257.9792500473559, 331.13979164045304, 342.20225003082305] deepest=[204, 204, 204, 204, 204]

手机 延迟工厂探针版
EH_PERF TagMenu plain mount n=384 median_ms=24.89841659553349 samples_ms=[26.85795829165727, 24.175166618078947, 25.871458346955478, 21.60620829090476, 24.89841659553349] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=219.37266667373478 samples_ms=[232.5982917100191, 231.134666595608, 208.23445834685117, 218.8835833221674, 219.37266667373478] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=31.750833266414702 samples_ms=[32.70437498576939, 31.750833266414702, 24.709166609682143, 26.711749960668385, 33.56654162053019] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=316.302708350122 samples_ms=[316.302708350122, 320.07154170423746, 284.77799997199327, 269.453875022009, 331.36795833706856] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=29.783333302475512 samples_ms=[27.248916681855917, 30.513458303175867, 29.584791627712548, 32.22354163881391, 29.783333302475512] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=316.27662491519004 samples_ms=[299.06674998346716, 292.4292499665171, 344.7595000034198, 357.79754165560007, 316.27662491519004] deepest=[204, 204, 204, 204, 204]

手机 181 再测
EH_PERF TagMenu plain mount n=384 median_ms=126.09608331695199 samples_ms=[124.0761250955984, 132.96954170800745, 124.77670831140131, 126.09608331695199, 136.02670829277486] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=238.77916659694165 samples_ms=[238.77916659694165, 251.26516667660326, 260.9106249874458, 230.86150002200156, 228.6951666465029] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=135.8001249609515 samples_ms=[126.51454168371856, 139.26799991168082, 135.8001249609515, 142.48029165901244, 129.6766250161454] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=331.51937497314066 samples_ms=[318.99320834781975, 331.51937497314066, 340.6357083003968, 382.5545416912064, 304.8012083163485] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=127.82374990638345 samples_ms=[127.82374990638345, 125.36779174115509, 127.44537508115172, 129.3052916880697, 128.43708333093673] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=340.9701249329373 samples_ms=[345.0670000165701, 348.76004164107144, 301.45895830355585, 321.9457915984094, 340.9701249329373] deepest=[204, 204, 204, 204, 204]

手机 分支一
EH_PERF TagMenu plain mount n=384 median_ms=25.283999973908067 samples_ms=[27.184541686438024, 24.735541664995253, 25.283999973908067, 23.868749965913594, 31.66062489617616] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=235.2231666445732 samples_ms=[216.74495830666274, 237.20254166983068, 239.53570832964033, 219.47587502654642, 235.2231666445732] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=29.277416761033237 samples_ms=[25.885666720569134, 26.37529163621366, 29.277416761033237, 31.75120835658163, 33.458624966442585] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=311.026000068523 samples_ms=[269.505541655235, 301.0574165964499, 311.026000068523, 334.6927083330229, 335.7703334186226] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=26.832166709937155 samples_ms=[28.979499940760434, 27.093166601844132, 23.004333372227848, 26.832166709937155, 25.329749914817512] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=294.25545828416944 samples_ms=[294.25545828416944, 290.04200000781566, 314.12141665350646, 270.6759583670646, 310.2427084231749] deepest=[204, 204, 204, 204, 204]

手机 181 一
EH_PERF TagMenu plain mount n=384 median_ms=131.09554164111614 samples_ms=[136.5913333138451, 128.85054165963084, 130.71191671770066, 131.09554164111614, 135.26629167608917] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=244.17329160496593 samples_ms=[244.17329160496593, 260.3062082780525, 238.57441660948098, 246.00695841945708, 217.1740416670218] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=128.72529169544578 samples_ms=[121.03166664019227, 127.19899998046458, 132.14458338916302, 128.72529169544578, 133.15508340019733] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=304.2794583598152 samples_ms=[302.9022499686107, 303.382791695185, 313.44829173758626, 304.2794583598152, 310.59812498278916] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=124.378583393991 samples_ms=[124.378583393991, 123.31958336289972, 116.71016667969525, 131.11983332782984, 136.3406250020489] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=308.19695838727057 samples_ms=[325.6310416618362, 322.3028334323317, 270.8397916285321, 308.19695838727057, 302.47766664251685] deepest=[204, 204, 204, 204, 204]

手机 181 二
EH_PERF TagMenu plain mount n=384 median_ms=128.8993749767542 samples_ms=[122.29608336929232, 124.97062503825873, 128.8993749767542, 129.04987507499754, 135.01179171726108] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=246.70737504493445 samples_ms=[251.0341249871999, 246.70737504493445, 241.56429164577276, 267.355416668579, 239.48712495621294] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=131.19620841462165 samples_ms=[129.84045827761292, 132.29270826559514, 136.87033334281296, 131.19620841462165, 128.5705000627786] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=314.0899583231658 samples_ms=[314.0899583231658, 334.07500002067536, 287.5037082703784, 303.3577083842829, 329.97995836194605] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=131.0110833728686 samples_ms=[135.03133330959827, 131.0110833728686, 134.6929999999702, 120.79333327710629, 119.56583324354142] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=313.9290000544861 samples_ms=[330.5634582648054, 295.22629163693637, 313.9290000544861, 345.71008337661624, 307.06487491261214] deepest=[204, 204, 204, 204, 204]

手机 分支二
EH_PERF TagMenu plain mount n=384 median_ms=23.557750042527914 samples_ms=[23.433583322912455, 23.557750042527914, 23.499749950133264, 30.981833348050714, 23.967750021256506] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=234.85029162839055 samples_ms=[230.69212504196912, 234.85029162839055, 242.49287496786565, 260.9545832965523, 233.285375055857] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=28.293166658841074 samples_ms=[28.787333401851356, 28.293166658841074, 30.41666664648801, 26.424583280459046, 27.005166630260646] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=304.13829162716866 samples_ms=[304.13829162716866, 290.33337510190904, 310.13904162682593, 330.77679167035967, 301.76895833574235] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=28.935624985024333 samples_ms=[34.35487509705126, 26.44112496636808, 26.81624994147569, 36.30366665311158, 28.935624985024333] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=313.5792500106618 samples_ms=[314.942583325319, 335.8889583032578, 306.3607916701585, 313.5792500106618, 301.02091666776687] deepest=[204, 204, 204, 204, 204]

平板 181
EH_PERF TagMenu plain mount n=384 median_ms=114.06470835208893 samples_ms=[114.06470835208893, 114.28262502886355, 116.86395842116326, 113.38183342013508, 113.64549992140383] deepest=[267, 267, 267, 267, 267]
EH_PERF TagMenu plain scroll12 n=384 median_ms=290.3767917305231 samples_ms=[286.6305833449587, 290.3767917305231, 288.2887083105743, 295.46074999962, 295.58074998203665] deepest=[267, 267, 267, 267, 267]
EH_PERF TagMenu tags mount n=384 median_ms=124.91079163737595 samples_ms=[127.83075007610023, 126.25829165335745, 121.2479165988043, 122.02450004406273, 124.91079163737595] deepest=[267, 267, 267, 267, 267]
EH_PERF TagMenu tags scroll12 n=384 median_ms=437.3352499678731 samples_ms=[435.3163333144039, 439.50433330610394, 435.1923749782145, 463.1567499600351, 437.3352499678731] deepest=[267, 267, 267, 267, 267]
EH_PERF TagMenu actions mount n=384 median_ms=122.78166669420898 samples_ms=[140.74870839249343, 135.30283339787275, 121.3537500007078, 120.57041667867452, 122.78166669420898] deepest=[267, 267, 267, 267, 267]
EH_PERF TagMenu actions scroll12 n=384 median_ms=394.4644166622311 samples_ms=[511.8673749966547, 473.22608332615346, 393.43012508470565, 394.4644166622311, 394.44470836315304] deepest=[267, 267, 267, 267, 267]

平板 分支
EH_PERF TagMenu plain mount n=384 median_ms=35.91283329296857 samples_ms=[42.47666662558913, 35.91283329296857, 33.13804161734879, 36.23441664967686, 35.4387917323038] deepest=[267, 267, 267, 267, 267]
EH_PERF TagMenu plain scroll12 n=384 median_ms=287.89874992799014 samples_ms=[348.24420837685466, 387.1962499106303, 275.4817083477974, 287.89874992799014, 283.1212083110586] deepest=[267, 267, 267, 267, 267]
EH_PERF TagMenu tags mount n=384 median_ms=42.61404159478843 samples_ms=[41.22258338611573, 42.694916715845466, 42.61404159478843, 42.26937494240701, 43.09195827227086] deepest=[267, 267, 267, 267, 267]
EH_PERF TagMenu tags scroll12 n=384 median_ms=366.327750030905 samples_ms=[359.1551666613668, 361.6037500323728, 391.85416663531214, 366.327750030905, 371.18779157754034] deepest=[267, 267, 267, 267, 267]
EH_PERF TagMenu actions mount n=384 median_ms=42.64941671863198 samples_ms=[43.60274993814528, 42.64941671863198, 42.04991669394076, 40.24041665252298, 43.43016666825861] deepest=[267, 267, 267, 267, 267]
EH_PERF TagMenu actions scroll12 n=384 median_ms=359.32858334854245 samples_ms=[360.66337500233203, 355.7488333899528, 359.32858334854245, 371.6760833049193, 358.5915000876412] deepest=[267, 267, 267, 267, 267]
```
</details>
