# 第三十五组：按需安装阅读器实况文本交互

这一轮测的是实际阅读器的 UIKit 集合视图，从 SwiftUI 挂载到本地文件解码后设置图片，以及读到下一页、跳转与刷新。**不把页面布局次数或请求数量当作时间**。使用合成小图凸显界面工作；没有把这个数称为应用启动、阅读器完整打开、用户滑动帧率或联网提速。

## 根因和方案

阅读器首页创建 `ReadingPageCell`，每格有两个 `ReadingImageSlotView`。181 无条件给两个槽位各建 ImageAnalyzer 和 ImageAnalysisInteraction 并挂到 AnimatedImageView。默认模式是关闭，普通、翻译、空白第二槽位也承担成本。即使从来没有分析，把未使用的第二槽位 reset 也会反复清空交互。单页 300 与 2,048 的首图差异很小，没必要先重写二分查找、页码映射或长列表。

- A：让分析器惰性创建，只有 Live Text 开启、设备支持、当前图已加载且匹配 URL 才创建并挂载一次交互。仍用 automaticTextOnly，开关和换图时清空选择、高亮和分析结果，已清理或从未开始则跳过。重复使用同一交互，不在滚动时反复增删手势。保留请求 gate、OCR 取消与过期检查、翻译浮层、手势、原始下载和所有菜单。
- B：在 A 基础上另把第二槽位改成首次遇到双页才创建，后续留在复用池，切回单页隐藏并重置，命中检测改成可选的第二槽位；去掉 reset 中重复清理。单页部分数据更快，但双页十次同步切换手机 5.46 → 6.45 ms、平板 6.51 → 8.02 ms；双页十次到图也都变慢。两次样本并非完全同序，不能据此断言因果；单页收益不够稳定，不值得增加复用和交互路径，**未采用第二槽位改造**。
- 最终：只留 A，并去掉 reset 中重复的第二次清理（resetImage 已执行清理）。[实现](../../EhPanda/View/Reading/Support/AdvancedList.swift)。代价是启用实况文本的第一次分析才承担初始化，实际用过时仍持有分析器和交互至该槽位释放。模拟器结果不能回答真实设备分析耗时、系统翻译菜单识别率、选择手势是否完全一致。两图槽位的其余 UI 仍无条件创建，未扩大优化范围。

## 可复查的输入和计时

- [测试](../../EhPandaTests/Tests/PerfReaderPixelsTests.swift) 的 PerfReaderCollectionTests，采用真实 ReadingCollectionView、Coordinator、ReaderSpreads、Kingfisher、ImageSlot 和 UIHostingController。专用 iPhone 18 Pro 27.0 和 iPad mini 26.5 模拟器，Release，串行不与构建并行。主窗口中的阅读区域固定 322 × 410 pt，右翻双页 322 × 210 pt。所有模式为本地普通阅读、无文字分析。双页从右向左，单页从左向右，竖向有 4 pt 间距。
- 每次会话临时创建 32 张 PNG，宽高从 140 × 200 到 171 × 231，由页号模 32 选择。页表为 300 或 2,048 个逻辑页，并非 2,048 个不同的文件。各轮不同修订号以隔离处理图，文件可热；同轮相同 URL 仍可命中。首个位置后紧接八次相邻翻页、一次跳至中间、一次跳至末尾。无动画调用 scrollToItem、layoutIfNeeded、滚动结束回调；页码绑定、可见路径、槽位左右顺序、是否显示、每张实际 CGImage 宽高及请求 gate 都要符合预期。校验不含屏幕像素采集。与第十二组的已缓存原图路径不同，当前输入直接来自文件。
- mount = 从建立页表到集合布局；first = 从同一起点到目标页可见且加载成功；sync10 = 十次程序化切换的同步部分合计；turns10 = 十次切换直至上述目标完成的合计，含 sync10。refresh55 = 在这 11 个位置各执行 5 次未改变输入的真实 coordinator.update 与布局，单列计时。等待按 250 微秒请求一次异步唤醒，包含实际调度抖动。指标会重叠，不做加法。首次可见指集合视图与图片就绪，不是屏幕呈现时间。
- 注入本地数据、重试和加载验证回调，绕过上层业务 Store、目录扫描、网络预取、书架导航、统计与进度写回。使用模拟器可以复现布局和交互安装成本，但不能把省下的时间套到含数据库写回、全尺寸图、翻译和资源竞争的场景。功能回归另测上层状态。
- 每种场景一个预热、五次正式，取中位 ms。第 1 轮 181 手机、平板，A 平板、手机；第 2 轮 B 手机、平板，181 手机、平板，最终平板、手机。第二轮测试源加入独立的切换、交互验证与奇数末页处理，定时的输入和操作不变；最终对照采用**第二轮同测试源的 181**。全部 10 次计时会话的 [200 行原始值](Results-35.csv) 包括未保留候选。脚本设置同 README，隔离的 181 归档只补同一份测试（PERF_BASELINE）及 performanceWindowScene 支持，产品不动。

```bash
bash Docs/Performance/run.sh base measure PerfReaderCollectionTests
bash Docs/Performance/run.sh new measure PerfReaderCollectionTests
```

## 数据

### iPhone 27.0

| 场景与指标 | 181 轮一 | A | B | 181 轮二 | 最终 | 轮二比值 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| single300 first | 13.03 | 5.76 | 5.18 | 12.07 | 5.91 | 2.04× |
| single300 mount | 11.75 | 4.37 | 4.02 | 10.79 | 4.61 | 2.34× |
| single300 refresh55 | 7.38 | 1.01 | 0.93 | 7.31 | 0.98 | 7.48× |
| single300 sync10 | 27.21 | 5.49 | 4.87 | 24.81 | 5.50 | 4.51× |
| single300 turns10 | 32.14 | 11.95 | 11.01 | 32.89 | 11.53 | 2.85× |
| single2048 first | 13.02 | 5.92 | 5.45 | 12.74 | 5.78 | 2.20× |
| single2048 mount | 11.72 | 4.98 | 4.37 | 11.58 | 4.87 | 2.38× |
| single2048 refresh55 | 7.31 | 0.97 | 0.89 | 7.30 | 0.97 | 7.52× |
| single2048 sync10 | 25.82 | 5.36 | 4.15 | 25.34 | 5.27 | 4.81× |
| single2048 turns10 | 31.08 | 10.94 | 9.24 | 33.09 | 11.41 | 2.90× |
| dualRTL2048 first | 28.02 | 12.90 | 11.59 | 32.25 | 13.38 | 2.41× |
| dualRTL2048 mount | 11.85 | 4.65 | 4.93 | 11.43 | 4.82 | 2.37× |
| dualRTL2048 refresh55 | 1.42 | 1.18 | 1.31 | 1.41 | 1.26 | 1.12× |
| dualRTL2048 sync10 | 19.96 | 5.46 | 6.45 | 20.01 | 5.68 | 3.52× |
| dualRTL2048 turns10 | 29.00 | 13.15 | 15.39 | 32.98 | 12.18 | 2.71× |
| vertical2048 first | 14.06 | 6.91 | 6.46 | 14.65 | 6.86 | 2.14× |
| vertical2048 mount | 11.65 | 4.98 | 4.57 | 12.17 | 4.97 | 2.45× |
| vertical2048 refresh55 | 9.11 | 1.01 | 0.92 | 7.78 | 0.99 | 7.88× |
| vertical2048 sync10 | 20.78 | 5.90 | 4.95 | 20.77 | 5.52 | 3.76× |
| vertical2048 turns10 | 43.88 | 19.50 | 18.74 | 37.77 | 17.51 | 2.16× |

### iPad 26.5

| 场景与指标 | 181 轮一 | A | B | 181 轮二 | 最终 | 轮二比值 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| single300 first | 15.27 | 6.96 | 5.82 | 13.14 | 7.49 | 1.75× |
| single300 mount | 13.75 | 4.99 | 4.66 | 10.88 | 6.31 | 1.72× |
| single300 refresh55 | 4.00 | 2.53 | 2.52 | 3.68 | 2.85 | 1.29× |
| single300 sync10 | 26.70 | 6.68 | 6.03 | 21.93 | 8.85 | 2.48× |
| single300 turns10 | 34.57 | 13.42 | 13.38 | 29.24 | 19.35 | 1.51× |
| single2048 first | 15.63 | 6.52 | 6.52 | 13.15 | 8.28 | 1.59× |
| single2048 mount | 14.42 | 5.24 | 5.55 | 11.94 | 6.79 | 1.76× |
| single2048 refresh55 | 3.95 | 2.39 | 2.49 | 3.62 | 2.80 | 1.29× |
| single2048 sync10 | 27.20 | 6.99 | 5.95 | 21.35 | 9.31 | 2.29× |
| single2048 turns10 | 33.10 | 11.79 | 12.55 | 26.19 | 17.18 | 1.52× |
| dualRTL2048 first | 28.05 | 18.74 | 23.82 | 33.81 | 22.61 | 1.50× |
| dualRTL2048 mount | 14.19 | 4.98 | 6.03 | 11.61 | 6.01 | 1.93× |
| dualRTL2048 refresh55 | 4.36 | 3.78 | 4.02 | 4.07 | 4.06 | 1.00× |
| dualRTL2048 sync10 | 21.95 | 6.51 | 8.02 | 16.85 | 7.58 | 2.22× |
| dualRTL2048 turns10 | 32.27 | 12.95 | 15.54 | 21.80 | 17.35 | 1.26× |
| vertical2048 first | 17.47 | 7.10 | 7.15 | 14.60 | 8.95 | 1.63× |
| vertical2048 mount | 14.30 | 5.08 | 5.18 | 11.95 | 6.59 | 1.81× |
| vertical2048 refresh55 | 3.94 | 2.41 | 2.50 | 3.69 | 2.79 | 1.32× |
| vertical2048 sync10 | 20.02 | 6.47 | 6.27 | 16.54 | 8.29 | 2.00× |
| vertical2048 turns10 | 37.93 | 19.17 | 20.22 | 29.95 | 24.65 | 1.21× |

最终版 `2860fe95` 对 181 第二轮：首图就绪手机 2.04–2.41×、平板 1.50–1.75×；十次同步切换手机 3.52–4.81×、平板 2.00–2.48×；十次含加载手机 2.16–2.90×、平板 1.21–1.52×。大量相同输入刷新在手机单页和竖向时受益更大，平板双页几乎不变。平板两轮原版和候选差异都明显，数字不是固定常数。**本项没有实现整页 10 倍。** 对 300 页手机单页，十次切换含图片合计少约 21.36 ms，不是每一页少 21.36 ms。

## 验证与剩余风险

- 181 在手机单独跑 PerfReaderCollectionTests 的 49 页奇数尾页及双 → 单 → 双同格切换检查通过。B 和最终各跑两设备的相同 51 项，每次通过 48、跳过 3 个计时开关、无失败。实际页数、槽位左右顺序、图片尺寸、重置后的图像及取消请求都单独核验。基准使用 EH_PERF=1 另跑，不能用未开启时的跳过代替。
- 两个模拟器均报告 ImageAnalyzer.isSupported 为 true；普通模式无 VisionKit 交互，已载入时反复启停且重复配置，恰好一个交互、关掉后结果为空、不重新请求图片，复用清除。验证了交互安装和清理，未等待实际 OCR 识别完成，不能等价于设备上选字与复制。像素测试两端最大平均通道误差均约 0.606，保留动图、翻译替换、请求失效、面板和标题颜色等回归。
- 原始指令（在项目根目录，按 README 先设置 PERF_ROOT、PERF_SIM 并构建）：

```bash
bash Docs/Performance/run.sh new test PerfReaderCollectionTests PerfReaderPixelsTests ReaderToolbarTests ReadingImageRetryRouteTests ReadingPageIndexMapperTests ReadingImageLoadRequestGateTests ReadingReloadStateTests ReaderTranslationTests ReaderImageProcessorTests ReadingLibraryTests/testReaderEntryImmediatelyPublishesOneBookAcrossWindows ReadingLibraryTests/testReaderOwnershipAndQueueSurviveTwentySwitches ReadingLibraryTests/testSwitchingBooksCancelsEachCacheSubscription ReadingLibraryTests/testCropKeepsThinInkAndDoesNotAlterBlankPages ReadingLibraryTests/testBookPreferencesAreSparseAndBackwardCompatible ReadingLibraryTests/testCompletionRequiresTheEntireLastSpreadToBeVisibleAndLoaded ReadingLibraryTests/testSpreadsRetainLogicalPageThroughAllPairings ReadingLibraryTests/testPageJumpBoundsAndHomePreferences ReadingLibraryTests/testPrefetchBoundsOnLongAndShortBooks
```

后续值得看真实大图的首次读取与复用、垂直布局到图后更新及正文页面的本地加载，特别是多个图先后到达的滚动锚点。不要为了同步数字直接移除手势、可访问性或文本识别。未测真实网络、真实账户、设备功耗和内存峰值。
