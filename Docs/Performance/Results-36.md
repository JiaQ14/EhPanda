# 第三十六组：大图换页、缓存命中重入和提前解码的收益边界

## 结论与生产改动

- 本组只改变阅读器图像请求的回调时序，不改变网络请求、文件选择、原图/裁边、持久化、预取数量或系统的滑动手势。**尚未开启额外预解码**。下面带 Warm 的行是测试夹具主动预热，不计入应用加速结果。
- 在 iPad mini 26.5 的竖向大图实验里，UIKit 抛出了 `NSInternalInconsistencyException`：“Expected dequeued view to be returned … Avoid flushing layout before returning the view”。该轮前两个横向实验已经结束，首个竖向实验未输出完整结果。排除这个会话的全部计时，保留诊断。
- 从这个 xcresult 提取的调用顺序（修前行号）：`Coordinator.configure:339 → ReadingImageSlotView.configure:1031 → loadImage:1091 → setImage → KingfisherManager.retrieveImageFromCache:561/587 → CallbackQueue.execute:54 → retrieveImageFromCache:609 → setImage:322 → loadImage:1111 → imageAspectRatioDidChange:384 → applyPendingLayoutInvalidation:396 → ReaderUICollectionView.layoutSubviews:719`。主线程命中时默认回调可在返回 cell 之前执行，纵向比例变化又要求同步 layout。即使不主动预热，回看、重复 URL、系统预取也可能命中。
- 在 `AdvancedList.swift` 的阅读器专用请求中使用 `.callbackQueue(.mainAsync)`，确保缓存完成不在这次配置调用内触发。保留 Kingfisher 的 imageView 标识和应用的 requestID、URL 校验；不跳过比例更新或锚点恢复。代价是主队列一次调度，特别是缓存命中不再同步显示。仅处理阅读器，没有全局重写 Kingfisher 行为。
- 回归 `testMemoryHitDoesNotFinishWhileConfiguringCell` 先加载，再 reset 并用同一尺寸、URL、版本明确检查处理图仍在内存，验证两次比例与完成回调均不在 configure 内执行。另有竖向 300/2,048、横向单页和 RTL 双页的实际集合视图验证。

## 测量边界

- Release arm64，隔离模拟器 iPhone 18 Pro 27.0 和 iPad mini A17 Pro 26.5，串行。一次预热、其余五个样本取中位数（毫秒），完整值见 [Results-36.csv](Results-36.csv)。181 = 6bd2285d 基线，c43117f3 = 第三十五组，post = 本组回调修复。UI 为沿用的小图；fixture 列仅代表同场大图源文件数量。
- `PerfReaderCollectionTests` 创建独立 UIWindow、UIHostingController 和实际的 ReadingCollectionView；322 × 410 pt，双页高 210。大图为临时生成 JPEG，宽 1040 + 38 × (序号 % 16)，高 2272，白底 360 条色带，质量 0.9。每次换一套 revision，循环文件模拟长书，文件系统可热。夹具没有真实图像或网络，不模拟统计写回、手指、GPU 合成或完整应用启动。
- 目标为首个逻辑位置、连续 8 次、再到中段和末尾。每次等待目标可见且报告已加载，校验下采样位图宽高（±1 px）、单双顺序、活动请求已清空；竖向还要满足 cell 高度与比例匹配、首边距偏差不超过 1 pt。主队列轮询最短等待 250 µs。同步部分 sync10 包含在 turns10 中；额外 55 次无变化刷新及最后 24 次强制失效单列，不能与翻页时间相加。

## 无停顿，16 张循环，先定位瓶颈

| 场景 / 耗时 ms | 手机 181 | 手机 c43117f3 | 平板 181 | 平板 c43117f3 |
|---|---:|---:|---:|---:|
| ReaderLarge vertical300 first | 34.627 | 33.003 | 22.164 | 16.368 |
| ReaderLarge vertical300 layout24 | 5.900 | 5.270 | 5.247 | 4.568 |
| ReaderLarge vertical300 mount | 11.404 | 4.674 | 12.905 | 5.636 |
| ReaderLarge vertical300 refresh55 | 8.207 | 1.342 | 4.557 | 2.976 |
| ReaderLarge vertical300 sync10 | 22.453 | 6.470 | 19.085 | 7.615 |
| ReaderLarge vertical300 turns10 | 275.089 | 300.751 | 130.097 | 119.114 |
| ReaderLarge single2048 first | 28.885 | 25.809 | 21.181 | 16.272 |
| ReaderLarge single2048 layout24 | 9.754 | 9.820 | 10.781 | 9.702 |
| ReaderLarge single2048 mount | 12.882 | 5.105 | 13.502 | 6.463 |
| ReaderLarge single2048 refresh55 | 8.234 | 1.394 | 4.205 | 3.051 |
| ReaderLarge single2048 sync10 | 29.330 | 7.608 | 26.141 | 9.089 |
| ReaderLarge single2048 turns10 | 210.203 | 225.463 | 123.471 | 108.405 |
| ReaderLarge dualRTL2048 first | 55.313 | 47.691 | 39.375 | 34.800 |
| ReaderLarge dualRTL2048 layout24 | 5.836 | 5.282 | 6.556 | 5.774 |
| ReaderLarge dualRTL2048 mount | 12.498 | 4.877 | 11.745 | 5.606 |
| ReaderLarge dualRTL2048 refresh55 | 1.602 | 1.438 | 4.117 | 4.075 |
| ReaderLarge dualRTL2048 sync10 | 22.961 | 6.683 | 18.383 | 7.786 |
| ReaderLarge dualRTL2048 turns10 | 166.434 | 150.349 | 107.947 | 100.997 |
| ReaderLarge vertical2048 first | 29.379 | 27.822 | 21.442 | 16.248 |
| ReaderLarge vertical2048 layout24 | 22.659 | 24.580 | 21.751 | 19.652 |
| ReaderLarge vertical2048 mount | 12.934 | 5.306 | 12.243 | 5.379 |
| ReaderLarge vertical2048 refresh55 | 8.427 | 1.321 | 4.202 | 2.527 |
| ReaderLarge vertical2048 sync10 | 24.164 | 7.587 | 17.986 | 7.154 |
| ReaderLarge vertical2048 turns10 | 219.134 | 221.982 | 127.073 | 113.912 |

第 35 组之后同步的十次切页明显更短，但大图整体没有同幅改善。手机竖向 300 页 275.09 → 300.75 ms，单页 2,048 页 210.20 → 225.46 ms，均为负收益；平板对应 130.10 → 119.11、123.47 → 108.41 ms。竖向 2,048 页强制 24 次完整布局约 20–25 ms，不应把每次切页等待的十几到几十 ms 都归给布局。保留现有布局，转测解码等待。16 张夹具对双页末端有重复，第二批改为 32 张，**不跨夹具直接求加速比**。

## 分段观测，32 张循环

- 2,048 页，Demand 只让 UIKit 和应用原有路径加载；Warm 仅在测试中，页面稳定 60 ms 后，用相同 URL、版本、目标尺寸、processor、仅内存策略请求下一逻辑跨页，再留 80 ms。Demand 等待相同时间。每轮交换先后。只提前读取本地文件，不改可见页和进度，不预测中段或末尾跳转。按目标出现前的内存状态记录整跨页命中，次数见 [Results-36-counts.csv](Results-36-counts.csv)，pass 0 是预热，requests10 不含系统主动加载。
- steps8 是连续八次的等待总和，jumps2 为两次跳转，turns10 为各次样本的总和再取中位数。三者都不含模拟阅读停顿、命中检查或后台预热时间。循环 URL 使跳转有机会复用图片，不能当作完全冷读；计时不是 CPU/耗电的减少。提前解码可能浪费读取和内存，滑动比解码快时尤其如此。

## 修后结果和夹具修正

原有等待条件是页码曾回调成功且 indexPath 可见。回调异步化后，第一次复跑在平板的小图、大图、paced 及单双切换，手机的小图各遇到一次隐藏视图、取不到 CGImage。UIKit 会在预取 cell 成功后复用它；成功的页码集合只代表“曾经加载”，不保证当前 cell 已经完成。这些会话未进入数据表。改为在原有 3 秒限时内还必须确认**当前可见 cell** 内正确数量的图像已显示且没有在途请求，再停止计时，所有图像、顺序、尺寸、锚点等断言保留。post 的数值因此还包括该检查，不能把前后几毫秒浮动直接归因于回调开销。

下表含停顿用例，修复前仅保留完整通过的手机会话。比较预热与否应在同一列中进行，而不是同行跨版本。

| 场景 / 耗时 ms | 手机 c43117f3 | 手机 post | 平板 post |
|---|---:|---:|---:|
| ReaderPaced singleDemand jumps2 | 19.064 | 19.627 | 11.890 |
| ReaderPaced singleDemand steps8 | 174.135 | 169.770 | 101.331 |
| ReaderPaced singleDemand turns10 | 192.857 | 189.480 | 120.632 |
| ReaderPaced singleWarm jumps2 | 23.667 | 19.245 | 13.306 |
| ReaderPaced singleWarm steps8 | 7.351 | 10.513 | 12.584 |
| ReaderPaced singleWarm turns10 | 30.958 | 30.754 | 34.113 |
| ReaderPaced dualRTLDemand jumps2 | 3.135 | 8.070 | 7.519 |
| ReaderPaced dualRTLDemand steps8 | 224.142 | 293.794 | 157.102 |
| ReaderPaced dualRTLDemand turns10 | 226.575 | 302.264 | 166.545 |
| ReaderPaced dualRTLWarm jumps2 | 1.842 | 3.858 | 6.086 |
| ReaderPaced dualRTLWarm steps8 | 7.338 | 11.136 | 13.298 |
| ReaderPaced dualRTLWarm turns10 | 9.034 | 13.183 | 19.383 |
| ReaderPaced verticalDemand jumps2 | 45.302 | 45.856 | 32.581 |
| ReaderPaced verticalDemand steps8 | 297.851 | 307.788 | 151.713 |
| ReaderPaced verticalDemand turns10 | 344.245 | 338.087 | 184.294 |
| ReaderPaced verticalWarm jumps2 | 41.552 | 40.676 | 13.833 |
| ReaderPaced verticalWarm steps8 | 19.541 | 22.436 | 24.430 |
| ReaderPaced verticalWarm turns10 | 59.838 | 61.728 | 42.995 |

仅比较 post 中连续 8 次的等待，模拟预热相对 Demand 的单页 / RTL 双页 / 竖向分别为：手机 16.15× / 26.38× / 13.72×；平板 8.05× / 11.81× / 6.21×。手机每遍 Warm 命中 8/8，尝试 9 / 18 / 9 次额外请求，Demand 全是 0/8；两次不连续跳转没有同样可靠的收益。这只能说明有阅读停顿且本地命中时的优化空间，不代表生产已达到这些倍数。

同场无停顿 32 文件大图对照：

| 场景 / 耗时 ms | 手机 c43117f3 | 手机 post | 平板 post |
|---|---:|---:|---:|
| ReaderLarge vertical300 first | 24.055 | 24.028 | 16.368 |
| ReaderLarge vertical300 sync10 | 5.720 | 5.481 | 7.339 |
| ReaderLarge vertical300 turns10 | 247.557 | 249.187 | 126.732 |
| ReaderLarge single2048 first | 24.643 | 24.247 | 15.776 |
| ReaderLarge single2048 sync10 | 6.934 | 7.171 | 8.523 |
| ReaderLarge single2048 turns10 | 223.051 | 238.274 | 108.116 |
| ReaderLarge dualRTL2048 first | 51.494 | 55.333 | 34.875 |
| ReaderLarge dualRTL2048 sync10 | 6.973 | 6.690 | 7.134 |
| ReaderLarge dualRTL2048 turns10 | 199.791 | 222.675 | 128.546 |
| ReaderLarge vertical2048 first | 24.371 | 24.788 | 15.848 |
| ReaderLarge vertical2048 sync10 | 7.159 | 5.716 | 6.016 |
| ReaderLarge vertical2048 turns10 | 207.945 | 205.065 | 111.923 |

手机单页和双页 2,048 页 turns10 分别多 15.22 和 22.88 ms，竖向 2,048 页少 2.88 ms。修复目的是消除同步重入，不宣称直接加速。

## 验证及未解决项

修后手机 27.0 三项计时均通过。两台独立跑集合视图功能测试各 3 通过、3 项性能测试按预期跳过。手机扩大回归 49 通过、5 个计时跳过（发生在等待条件增强之前）。平板 26.5 增补诊断后三项计时、49 个扩大回归通过，另有 5 项计时按预期跳过。平板 Demand 每遍已命中 1–3/8，Warm 均为 8/8。

**需跟进的纵向定位问题**：iPad mini 26.5 使用增强等待的第一轮，在最后一次 Demand 竖向 2,048 页（非预热）中发生一次 cell 顶边相对 contentOffset 偏离 +195 pt，阈值 1 pt。没有发生之前的出队异常。整次会话不用于报告计时。添加页码、初始与最终偏移、frame 和可见行诊断，未改变锚点断言或业务代码。一次增补诊断的完整复测未复现偏差，尚未证明解决。不要通过增大容差、重试直到通过或先强行写回 offset 来掩盖。优先验证预取到前一张图后发生比例变化时、以及首次跳至中部时的 capture / restore 逻辑。

## 复现与交接

```bash
bash Docs/Performance/run.sh new build
bash Docs/Performance/run.sh new measure PerfReaderCollectionTests
bash Docs/Performance/run.sh new test PerfReaderCollectionTests PerfReaderPixelsTests ReaderToolbarTests ReadingImageRetryRouteTests ReadingPageIndexMapperTests ReadingImageLoadRequestGateTests ReadingReloadStateTests ReaderTranslationTests ReaderImageProcessorTests ReadingLibraryTests/testReaderEntryImmediatelyPublishesOneBookAcrossWindows ReadingLibraryTests/testReaderOwnershipAndQueueSurviveTwentySwitches ReadingLibraryTests/testSwitchingBooksCancelsEachCacheSubscription ReadingLibraryTests/testCropKeepsThinInkAndDoesNotAlterBlankPages ReadingLibraryTests/testBookPreferencesAreSparseAndBackwardCompatible ReadingLibraryTests/testCompletionRequiresTheEntireLastSpreadToBeVisibleAndLoaded ReadingLibraryTests/testSpreadsRetainLogicalPageThroughAllPairings ReadingLibraryTests/testPageJumpBoundsAndHomePreferences ReadingLibraryTests/testPrefetchBoundsOnLongAndShortBooks
```

使用 README 中已设定的 PERF_ROOT / PERF_SIM，每次限一台。第 36 组版本的夹具默认使用 32 个 JPEG；重测最早 16 个文件时，将 largePages 的 0..<32 降至 0..<16，不跑 paced，原始首批的等待不含后加的 displayed 检查。旧版的专用基线实验仍使用 PERF_BASELINE，只复制测例，不要把修复后的业务代码复制过去。不建议在未修复的 iPad 26.5 上常规跑 paced，可能直接命中上述异常。

下一步用限额、可取消、对不可见和节电场景安全的生产实现替换测试的模拟预热，并在同一二进制里比较开关；需要在不预判下一次跳跃的条件下验证连续命中、同路径更新、提前退出、快速翻页、内存上限和等待成本。延迟降低若靠提前消耗 CPU 换来，不能直接称为总体性能改善。
