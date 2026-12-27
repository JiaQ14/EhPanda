# 第十组：列表深跳与估高复用

北京 13:52 起，iPhone 18 Pro / iOS 27.0 模拟器，Release。基于 6bd2285d 归档加同口径测试，修改后指整个性能分支；在当前提交中**只有瀑布流布局改动进入生产代码**。下列两个对照各自预热一次、测五次取中位数，先基线后新版、再新版后基线。两版两组各 4 个测试通过。原理与成本见 [Grid](Grid.md)。

## 解读

- **同一快照且只移动头部**：384 条带标签内容，反复改头部占位后调用 prepare，五轮共 11,520 次估高调用降到零，6 次布局约 304–314 ms → 0.74–0.81 ms。该局部数字是假设快照和宽度没变的上限，**不是用户操作的速度**；当 SwiftUI 同时触发重新 setItems，则即使相同 ID 也不能重用上个词典的结果。宽度变化每轮仍得计算 2,304 次，耗时约 306–308 ms → 61–62 ms，后者主要来自之前的译文解析和字体宽度改动，不归功于本次缓存。
- **有菜单的详情列表**：有 384 条的标准菜单、下载菜单首屏约 128–132 ms → 28–34 ms，3.78–4.75×。但是拉到第 204/206 项再返回的 12 次跳转比 181 **慢**，各场景约 0.80–0.96×。未带菜单的 180 条详情 7 次跳转约 1.10–1.14×，此前也有 0.95×。首屏推迟了部分视图工作，不能认为滚动已改善；本次保留负结果供定位。直接组合首屏加跳转也不能代表用户帧率。
- **未保留的实现**：试过无图标签直接用 Text 跳过 HStack、没有 actionsProvider 时移除空侧滑修饰器。两次原始结果在文末，带标签菜单滚动仍无可靠收益，已撤回这组尝试，保留原有手势和视图树。下轮可比较 List 内行包装与预览标识的成本，以及实际连续滚动时慢帧和内存，不能把去掉预览当作优化。
- **功能验证**：iPhone 27.0 定向 67 项中 58 通过、9 项计时默认跳过。26.5 第一次 57 通过、9 跳过、1 失败：PerfDatabaseTests/testHistoryGridReconfiguresSameIDWithNewLanguage 两次仍读到先前语言（covers 英语、waterfall 汉语）。同构建不改断言单跑该项及网格通过，完整重跑同组 58 通过、9 跳过。未确定是宿主时序还是同 ID 更新遗漏，须继续复现，不能用成功重跑抹去首次失败。新增同 ID 替换估高闭包、改宽、局部失效、动态字号、空间查询测试均通过。

## 方法

1. `testLayoutBenchmark` 沿用[第五组](Results-05.md)；`testMenuScrollBenchmark` 在真实 GenericList 详情行设置标准菜单，分别隐藏或展示标签，再切到有前后侧滑按钮的下载菜单，合成 384 条无图数据。以可见首行计时，按视口高度的 1、2、3、5、9、16、32、16、9、5、2、0 倍同步跳转并布局，检查首项恢复、行高与总项数，记录最远可见下标。两个版本最远下标一致。未弹出菜单或实际点击操作；无网络请求，未计之后的异步渲染。
2. `testRelayoutBenchmark` 在独立 UICollectionView 设置真实 WaterfallCollectionLayout 和 GalleryThumbnailCell.informationHeight，384 条同一批合成数据，128 个译词，1–12 个标签；对比头部在 108 与 0 间切换、宽度在 438 与 712 间切换，每轮六次 prepare。校验累计内容高度及头部变化等于高度差。只对照布局计算，不是整个页面的滚动或旋转。
3. 按 README 脚本先复制相同 PerfGridTests 和 PerfTagsTests 至基线并编译，再分别用 base 和 new 做 measure PerfTagsTests（还会运行查词优化的另一个计时）。表中配对单独选择上述三个测试与 PerfGridTests/testHeightProviderIsScopedToSnapshotAndWidth，基线在条件编译中不校验命中和额外字号路径。功能组复现命令：

```bash
bash Docs/Performance/run.sh new test PerfTagsTests PerfGridTests PerfShelfTests PerfDatabaseTests TagSuggestionEngineTests GalleryIdentityTests WaterfallLayoutTests/testPinchDensityUsesViewportWidthAndClampsToReadableColumns WaterfallLayoutTests/testPinchReflowKeepsAnchorAndClampsToContent WaterfallLayoutTests/testThumbnailInformationHeightIsStableAndContentDependent WaterfallLayoutTests/testCacheStatusUsesAStableWaterfallHeight WaterfallLayoutTests/testPlacesItemsInShortestColumnAndBreaksTiesToLeadingColumn WaterfallLayoutTests/testFullWidthItemStartsBelowEveryColumn WaterfallLayoutTests/testLargeLayoutStaysInsideBoundsWithoutOverlaps WaterfallLayoutTests/testEmptyLayoutHasNoContentHeight WaterfallLayoutTests/testInvalidGeometryReturnsEmptyLayout WaterfallLayoutTests/testIncrementalMeasuredHeightRelayoutMatchesFullCalculation WaterfallLayoutTests/testMeasuredHeightUpdatesKeepGalleryColumnsStable WaterfallLayoutTests/testSpatialQueryMatchesBruteForceAfterHeightChangesAndAppend WaterfallLayoutTests/testDiffableAppendSnapshotAfterLayoutItemsMatchesFullCalculation WaterfallLayoutTests/testDiffableReplacementSnapshotAfterLayoutItemsMatchesFullCalculation WaterfallLayoutTests/testDatasetClassifierRecognizesAppendWithinSameDataset WaterfallLayoutTests/testDatasetClassifierRejectsSharedPrefixAcrossDatasets WaterfallLayoutTests/testDatasetClassifierReplacesIdenticalItemsAfterFullReload WaterfallLayoutTests/testContentCommitGateDefersChangesUntilScrollingAndPendingCommitsFinish WaterfallLayoutTests/testRefreshStateMachineWaitsForCommittedContentAfterOperationCompletes WaterfallLayoutTests/testRefreshStateMachineWaitsForFastOperationGestureToEnd WaterfallLayoutTests/testRefreshStateMachineAcceptsContentBeforeOperationCompletes WaterfallLayoutTests/testRefreshStateMachineAcceptsCoalescedTerminalContentUpdate WaterfallLayoutTests/testRefreshStateMachineAcceptsCoalescedTerminalContentAfterOperationCompletes WaterfallLayoutTests/testRefreshWaitsWhenScrollEndsBeforeDeferredTerminalRevisionCommits WaterfallLayoutTests/testRefreshStateMachineRejectsDuplicateRefreshesAndCompletions
```

## 对照一

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 共享译文估高 | 51.639 | 10.193 | 5.07× | 35869874 |
| 图片译文估高 | 98.773 | 10.586 | 9.33× | 36696832 |
| 独立译文估高 | 45.841 | 29.977 | 1.53× | 37225668 |
| 瀑布流首屏 180 | 76.489 | 36.499 | 2.10× | 用例断言 |
| 瀑布流移动 7 次 | 109.739 | 94.885 | 1.16× | 用例断言 |
| 详情首屏 180 | 45.626 | 27.313 | 1.67× | 用例断言 |
| 详情移动 7 次 | 190.222 | 166.415 | 1.14× | 用例断言 |
| 标准菜单无标签首屏 384 | 131.639 | 27.692 | 4.75× | 用例断言 |
| 标准菜单无标签移动 12 次 | 244.148 | 263.061 | 0.93× | 用例断言 |
| 标准菜单带标签首屏 384 | 130.729 | 31.743 | 4.12× | 用例断言 |
| 标准菜单带标签移动 12 次 | 325.766 | 342.077 | 0.95× | 用例断言 |
| 下载菜单及侧滑首屏 384 | 129.585 | 32.318 | 4.01× | 用例断言 |
| 下载菜单及侧滑移动 12 次 | 313.739 | 332.600 | 0.94× | 用例断言 |
| 同快照仅改头部，6 次布局 | 314.234 | 0.740 | 424.74× | 774060 |
| 切换宽度，6 次布局 | 306.104 | 61.297 | 4.99× | 1034580 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF TagHeight shared n=320 median_ms=51.63879168685526 checksum=35869874 samples_ms=[66.90479163080454, 52.01920843683183, 50.765208317898214, 48.993208329193294, 51.63879168685526]
EH_PERF TagHeight images n=320 median_ms=98.7725832965225 checksum=36696832 samples_ms=[104.08983333036304, 99.47999997530133, 98.7725832965225, 94.96212494559586, 91.59562503919005]
EH_PERF TagHeight distinct n=320 median_ms=45.84050003904849 checksum=37225668 samples_ms=[45.95658334437758, 45.84050003904849, 45.54816673044115, 45.53333332296461, 46.0139166098088]
EH_PERF TagList waterfall mount n=180 median_ms=76.4887083787471 samples_ms=[84.07970832195133, 72.95570836868137, 76.4887083787471, 75.00937499571592, 81.07070834375918]
EH_PERF TagList waterfall scroll n=180 median_ms=109.7391250077635 samples_ms=[127.2699583787471, 108.68304164614528, 114.35316666029394, 101.48045828100294, 109.7391250077635]
EH_PERF TagList detail mount n=180 median_ms=45.62633333262056 samples_ms=[46.21924995444715, 45.62633333262056, 48.351291683502495, 41.68829170521349, 44.09745836164802]
EH_PERF TagList detail scroll n=180 median_ms=190.22216671146452 samples_ms=[180.29250006657094, 230.1135417073965, 197.97324994578958, 174.19970827177167, 190.22216671146452]
EH_PERF TagMenu plain mount n=384 median_ms=131.63912505842745 samples_ms=[134.89695836324245, 131.63912505842745, 135.22966660093516, 122.48808331787586, 130.2373333601281] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=244.1481250571087 samples_ms=[232.63141664210707, 239.05870830640197, 278.96074997261167, 244.1481250571087, 252.50862503889948] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=130.7285000802949 samples_ms=[139.84670827630907, 129.74341656081378, 130.7285000802949, 130.62529161106795, 138.91591667197645] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=325.76554163824767 samples_ms=[353.040499961935, 358.28220832627267, 314.71774994861335, 298.1217916822061, 325.76554163824767] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=129.58458333741874 samples_ms=[129.58458333741874, 123.53966676164418, 124.73712500650436, 130.02204173244536, 133.33983323536813] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=313.7386665912345 samples_ms=[325.48350002616644, 341.7996666394174, 313.7386665912345, 269.9310416355729, 298.81462501361966] deepest=[204, 204, 204, 204, 204]
EH_PERF TagReflow resize=false n=384 steps=6 median_ms=314.23370831180364 checksum=774060 samples_ms=[314.23370831180364, 323.4507916495204, 319.9285416631028, 312.24562507122755, 307.346333283931] provider_calls=11520
EH_PERF TagReflow resize=true n=384 steps=6 median_ms=306.1044999631122 checksum=1034580 samples_ms=[307.3069166857749, 306.1044999631122, 302.6665833313018, 309.73291664849967, 303.0358332907781] provider_calls=11520

EH_PERF TagHeight shared n=320 median_ms=10.192708345130086 checksum=35869874 samples_ms=[10.192708345130086, 10.235708323307335, 10.045750066637993, 9.900041739456356, 10.382749955169857]
EH_PERF TagHeight images n=320 median_ms=10.585541720502079 checksum=36696832 samples_ms=[11.496999999508262, 10.692333220504224, 10.585541720502079, 10.494249989278615, 10.36520826164633]
EH_PERF TagHeight distinct n=320 median_ms=29.976583318784833 checksum=37225668 samples_ms=[30.44883336406201, 30.353833339177072, 29.976583318784833, 29.114333330653608, 29.01612501591444]
EH_PERF TagList waterfall mount n=180 median_ms=36.49916662834585 samples_ms=[36.49916662834585, 35.19129159394652, 35.832666675560176, 40.126791573129594, 48.511916771531105]
EH_PERF TagList waterfall scroll n=180 median_ms=94.88529164809734 samples_ms=[83.70712492614985, 84.4656249973923, 94.88529164809734, 166.6400000685826, 115.64408335834742]
EH_PERF TagList detail mount n=180 median_ms=27.312958263792098 samples_ms=[31.034916639328003, 27.312958263792098, 25.04391665570438, 30.155458371154964, 26.82945830747485]
EH_PERF TagList detail scroll n=180 median_ms=166.41512501519173 samples_ms=[175.81541661638767, 218.54983328375965, 166.41512501519173, 163.31895836628973, 155.74320824816823]
EH_PERF TagMenu plain mount n=384 median_ms=27.692333329468966 samples_ms=[27.692333329468966, 32.00045833364129, 26.84195840265602, 28.630958404392004, 27.301999973133206] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=263.06099991779774 samples_ms=[241.80720828007907, 288.7517915805802, 263.06099991779774, 262.22320832312107, 296.8013334320858] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=31.74274996854365 samples_ms=[31.439249985851347, 38.916291669011116, 38.27249992173165, 26.701875030994415, 31.74274996854365] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=342.07720833364874 samples_ms=[363.8947083381936, 351.6115000238642, 342.07720833364874, 330.0256666261703, 313.30308329779655] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=32.318166573531926 samples_ms=[32.49574999790639, 30.759041663259268, 30.23454174399376, 33.72050006873906, 32.318166573531926] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=332.60008331853896 samples_ms=[343.5938332695514, 332.60008331853896, 302.59912495967, 329.54974996391684, 359.6640833420679] deepest=[204, 204, 204, 204, 204]
EH_PERF TagReflow resize=false n=384 steps=6 median_ms=0.73983334004879 checksum=774060 samples_ms=[0.7615000940859318, 0.7390417158603668, 0.73983334004879, 0.7362499600276351, 0.7426666561514139] provider_calls=0
EH_PERF TagReflow resize=true n=384 steps=6 median_ms=61.29704159684479 checksum=1034580 samples_ms=[60.61499996576458, 60.589291620999575, 61.29704159684479, 63.08666663244367, 62.471958342939615] provider_calls=11520
```
</details>

## 对照二（逆序采样）

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 共享译文估高 | 53.353 | 10.979 | 4.86× | 35869874 |
| 图片译文估高 | 97.916 | 11.068 | 8.85× | 36696832 |
| 独立译文估高 | 48.266 | 31.744 | 1.52× | 37225668 |
| 瀑布流首屏 180 | 81.011 | 37.654 | 2.15× | 用例断言 |
| 瀑布流移动 7 次 | 106.720 | 98.367 | 1.08× | 用例断言 |
| 详情首屏 180 | 39.696 | 27.432 | 1.45× | 用例断言 |
| 详情移动 7 次 | 186.246 | 169.752 | 1.10× | 用例断言 |
| 标准菜单无标签首屏 384 | 129.131 | 28.972 | 4.46× | 用例断言 |
| 标准菜单无标签移动 12 次 | 246.113 | 307.848 | 0.80× | 用例断言 |
| 标准菜单带标签首屏 384 | 127.936 | 31.897 | 4.01× | 用例断言 |
| 标准菜单带标签移动 12 次 | 327.857 | 342.441 | 0.96× | 用例断言 |
| 下载菜单及侧滑首屏 384 | 130.435 | 34.463 | 3.78× | 用例断言 |
| 下载菜单及侧滑移动 12 次 | 311.313 | 361.856 | 0.86× | 用例断言 |
| 同快照仅改头部，6 次布局 | 304.360 | 0.807 | 377.23× | 774060 |
| 切换宽度，6 次布局 | 307.562 | 62.083 | 4.95× | 1034580 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF TagHeight shared n=320 median_ms=53.35341673344374 checksum=35869874 samples_ms=[52.69912502262741, 53.35341673344374, 60.257291654124856, 52.33437498100102, 54.62595832068473]
EH_PERF TagHeight images n=320 median_ms=97.91574999690056 checksum=36696832 samples_ms=[102.20125003252178, 99.83979165554047, 95.84845835343003, 97.91574999690056, 95.30658333096653]
EH_PERF TagHeight distinct n=320 median_ms=48.26620826497674 checksum=37225668 samples_ms=[49.15241664275527, 48.618958331644535, 48.203083337284625, 48.26620826497674, 47.97183338087052]
EH_PERF TagList waterfall mount n=180 median_ms=81.01062499918044 samples_ms=[81.01062499918044, 79.58141667768359, 81.0656250687316, 77.29791663587093, 83.27195839956403]
EH_PERF TagList waterfall scroll n=180 median_ms=106.72029166016728 samples_ms=[102.95450000558048, 114.98612503055483, 103.97716669831425, 106.72029166016728, 110.15912506263703]
EH_PERF TagList detail mount n=180 median_ms=39.695791667327285 samples_ms=[39.695791667327285, 47.9060000507161, 39.037875016219914, 45.14083324465901, 39.51362508814782]
EH_PERF TagList detail scroll n=180 median_ms=186.24629161786288 samples_ms=[188.08458326384425, 214.36908328905702, 169.7896666591987, 186.24629161786288, 162.42541663814336]
EH_PERF TagMenu plain mount n=384 median_ms=129.13137499708682 samples_ms=[132.73349998053163, 140.68420825060457, 123.55495837982744, 122.56645841989666, 129.13137499708682] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=246.11304176505655 samples_ms=[261.11166668124497, 248.1167083606124, 246.11304176505655, 232.24041669163853, 239.93250005878508] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=127.9355000006035 samples_ms=[132.38133338745683, 137.5123750185594, 127.9355000006035, 125.44520827941597, 127.193916705437] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=327.85658340435475 samples_ms=[327.85658340435475, 331.84337499551475, 359.8898332566023, 313.30720835831016, 305.14774995390326] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=130.43508341070265 samples_ms=[131.65312504861504, 130.43508341070265, 139.98675008770078, 122.2847499884665, 128.5975833889097] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=311.31266662850976 samples_ms=[330.28037496842444, 286.70125000644475, 334.0813333634287, 311.31266662850976, 301.4889167388901] deepest=[204, 204, 204, 204, 204]
EH_PERF TagReflow resize=false n=384 steps=6 median_ms=304.3597500072792 checksum=774060 samples_ms=[304.9776667030528, 299.2971666390076, 304.3597500072792, 298.0645000934601, 304.67870831489563] provider_calls=11520
EH_PERF TagReflow resize=true n=384 steps=6 median_ms=307.56158335134387 checksum=1034580 samples_ms=[303.9127083029598, 307.56158335134387, 312.8770833136514, 303.4297083504498, 309.61745826061815] provider_calls=11520

EH_PERF TagHeight shared n=320 median_ms=10.978791629895568 checksum=35869874 samples_ms=[11.294583324342966, 11.196791660040617, 10.843666619621217, 10.948833427391946, 10.978791629895568]
EH_PERF TagHeight images n=320 median_ms=11.067541665397584 checksum=36696832 samples_ms=[11.099708382971585, 11.067541665397584, 11.066458304412663, 11.185791692696512, 10.98716666456312]
EH_PERF TagHeight distinct n=320 median_ms=31.743749976158142 checksum=37225668 samples_ms=[31.743749976158142, 31.552375061437488, 31.455416698008776, 37.196208257228136, 34.74704176187515]
EH_PERF TagList waterfall mount n=180 median_ms=37.654416635632515 samples_ms=[39.84937502536923, 36.95708338636905, 38.04020839743316, 37.654416635632515, 37.56954160053283]
EH_PERF TagList waterfall scroll n=180 median_ms=98.3672917354852 samples_ms=[98.3672917354852, 89.72866670228541, 123.97745833732188, 122.11966677568853, 86.17212506942451]
EH_PERF TagList detail mount n=180 median_ms=27.43245824240148 samples_ms=[27.068958384916186, 27.43245824240148, 34.209375036880374, 25.593124912120402, 30.786166666075587]
EH_PERF TagList detail scroll n=180 median_ms=169.75187498610467 samples_ms=[159.50791665818542, 168.54366671759635, 172.00454173143953, 169.75187498610467, 203.4634582232684]
EH_PERF TagMenu plain mount n=384 median_ms=28.9718332933262 samples_ms=[24.82212509494275, 26.714958366937935, 31.42329165711999, 28.9718332933262, 34.86404160503298] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=307.84833326470107 samples_ms=[291.4913333952427, 254.6214583562687, 328.75404169317335, 307.84833326470107, 318.0842084111646] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=31.896791653707623 samples_ms=[35.86499998345971, 26.970333303324878, 31.896791653707623, 27.671291725710034, 40.11591663584113] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=342.4405416008085 samples_ms=[335.1024166913703, 342.4405416008085, 345.8292082650587, 283.4436249686405, 374.4299999671057] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=34.46254157461226 samples_ms=[30.325750005431473, 35.832958412356675, 34.46254157461226, 34.7852916456759, 33.93691673409194] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=361.85583332553506 samples_ms=[358.9989166939631, 397.90666673798114, 376.65941659361124, 330.7019167114049, 361.85583332553506] deepest=[204, 204, 204, 204, 204]
EH_PERF TagReflow resize=false n=384 steps=6 median_ms=0.8068333845585585 checksum=774060 samples_ms=[0.8222917094826698, 0.8068333845585585, 0.8362915832549334, 0.7643749704584479, 0.8002083050087094] provider_calls=0
EH_PERF TagReflow resize=true n=384 steps=6 median_ms=62.08337505813688 checksum=1034580 samples_ms=[62.08337505813688, 61.15608336403966, 61.98816664982587, 62.33216659165919, 63.536083325743675] provider_calls=11520
```
</details>

## 已撤回的标签和侧滑试验

```text
EH_PERF TagMenu plain mount n=384 median_ms=28.0531250173226 samples_ms=[30.935624963603914, 25.54375003091991, 28.0531250173226, 28.51133339572698, 27.190666645765305] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=251.29895831923932 samples_ms=[289.13283336441964, 307.4290417134762, 246.45974999293685, 251.29895831923932, 229.67095824424177] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=32.559874933212996 samples_ms=[32.2416250128299, 36.55591676943004, 33.72666670475155, 32.559874933212996, 28.182166628539562] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=340.28504171874374 samples_ms=[349.4751250836998, 360.6770416954532, 326.54604164417833, 330.57666674721986, 340.28504171874374] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=35.37616669200361 samples_ms=[29.231541673652828, 36.76404163707048, 40.63270834740251, 35.37616669200361, 28.72079168446362] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=371.11545831430703 samples_ms=[379.98229172080755, 371.11545831430703, 347.73108328226954, 353.7270000670105, 375.4349166993052] deepest=[204, 204, 204, 204, 204]

EH_PERF TagMenu plain mount n=384 median_ms=26.937374961562455 samples_ms=[28.46204163506627, 28.91949994955212, 26.937374961562455, 26.522833271883428, 25.888458359986544] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu plain scroll12 n=384 median_ms=285.02795833628625 samples_ms=[285.02795833628625, 269.03945836238563, 258.3013334078714, 327.35245837830007, 291.14912496879697] deepest=[206, 206, 206, 206, 206]
EH_PERF TagMenu tags mount n=384 median_ms=32.958458410575986 samples_ms=[36.67475003749132, 33.111666678451, 32.958458410575986, 32.42308332119137, 30.532749951817095] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu tags scroll12 n=384 median_ms=331.163875060156 samples_ms=[328.1599583569914, 331.163875060156, 348.683416726999, 320.11199998669326, 339.25587497651577] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions mount n=384 median_ms=30.607708264142275 samples_ms=[28.778541600331664, 34.71520834136754, 30.607708264142275, 26.106916717253625, 34.92966666817665] deepest=[204, 204, 204, 204, 204]
EH_PERF TagMenu actions scroll12 n=384 median_ms=299.52324996702373 samples_ms=[293.50987495854497, 298.6139584099874, 342.39537501707673, 299.52324996702373, 315.35654165782034] deepest=[204, 204, 204, 204, 204]
```
