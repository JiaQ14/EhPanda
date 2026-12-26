# 第三十七组：本地阅读器提前准备一跨页

## 为什么做

第 35 组降低了普通模式的界面装配成本，第 36 组显示换大图时主要还在等待文件与像素，不能靠优化 UI 就推断实际翻页速度。旧版 `ReadingReducer.prefetchImages` 明确过滤本地文件，网络预取并不解码本地下一页。第 36 组的 Warm 是实验夹具调用 Kingfisher；**本组移除夹具预热**，Warm 只开应用使用的 `preparesLocalPages`，Demand 在同一个二进制关闭此选项。两侧都只执行读图、页面校验和等长的模拟阅读停顿。

## 实现与约束

- `ReadingView.swift` 只允许预取设置大于 0、活跃窗口、没有弹窗和滑块预览、非整页翻译的阅读器准备本地图像；翻译已有自己的调度。未改变网络预取窗口、数据库模型、翻译、识别或实际需求图加载。
- `AdvancedList.swift` 在显示本地图或滚动结束时排一个低优先级任务，75 ms 后再读取当前跨页的下一**逻辑**跨页；不按显示下标猜 RTL、宽页、单双页配对。检查仍可见、下一页不可见、没有手势和缩放、没有低电量和严重发热。换页、重载、布局变化、开始拖动、禁用、拆除时取消；内存警告后本次协调器不再预热。未加入用户可见进度、失败、书签、访问记录或请求 URL。
- `ReaderImageProcessor.swift` 共享一个与前台请求队列分开的 actor，一次只做一个本地读图，双页按张串行；只读带 revision 的 file URL。用与实际展示完全一致的目标像素、crop、sourceKey 和版本，先查处理后内存缓存，读出后用同一个 processor，返回前复核取消和是否已有结果，只存 Kingfisher 内存。旧版本不会在同名新图上命中，不写磁盘，不缓存错误；失败、动图、超限一律留给原路径。
- 初版用 URL 属性判断文件长度，原子替换后第二张 141 px PNG 测试取不到图。改为只打开图像所在目录及其文件（O_NOFOLLOW，文件加 O_NONBLOCK），用 fstat 已打开描述符确认普通文件及长度，单次最多读取长度加一，不接受长度不符。不会为这个路径新增另一个常驻文件索引。
- 不超过 12 MiB 的文件，目标长边不超过 3,072 px。一个 3,072² 的四字节像素图约 36 MiB，仅为数量级估算，内存还包括解码中间结果、文件、系统缓存和已显示图片，不是总内存硬上限。取消不会中断已经进入的同步解码，可能浪费工作；极快翻页与前台需求可短暂重复读图。持续顺序阅读将下一次开销放在上一页停留期间，不能据此推断 CPU 或功耗降低。

## 竖向定位与反例

- 先用第 36 组生产代码、新的 `testVerticalPagingStress` 在 iPad mini 26.5 只测 Demand，连续 24 轮、264 个目标未再现 +195 pt。初版提前解码开关交替，第 3 轮（Demand）目标第 9 页没有成功回调，3 秒超时。两次异常都不是 Warm 独有，因未捕获前一次异常时的完整时序，不声称证明同一根因。
- 322 pt 宽的这批图中第 2 页真实高度约 655 pt，默认 460 pt，差值约为前次偏差。纵向 UICollectionView 出队预取的 cell 原先就能发出比例变化并在尚未显示时失效整个布局，之后 willDisplay 再配置一次。试过把竖向首次绑定放到 willDisplay，仍在第 3 轮 Demand 第 9 页超时，放弃。该次目标 frame 和 offset 都为 y=4890，目标高 460、可见高度 410，系统却同时报告 [0, 7, 9, 8] 四个可见下标，包含根本不在视口的第 1 页。原先以此最小下标锚定必然选错。改成从 collectionViewLayout 的属性按实际视口相交且最靠上的 cell 锚定，并防止迟到的 didEndDisplaying 取消已被重用为另一页的请求。没有调整 1 pt 阈值、等待期限、可见性或回调断言。
- 一次早期手机试跑宿主没有连接到前台 scene；随后提前启动专用模拟器再测。初版平板计时中途有另一台模拟器启动，且尚未改为 fd 检查，未计入最终数据。

最终锚点实现的平板压力测试 24 轮均通过（264 个目标，各 12 轮 Demand / Warm 交替），每轮相邻命中依次为 2、8、1、8、2、8、2、8、2、8、0、8、1、8、0、8、1、8、1、8、1、8、1、8。小概率 UIKit 时序问题并不能以一次压力通过证明消除，保持该测试和诊断。

## 可复查数据

两台模拟器 Release arm64，同一个构建、相同处理器和一套图片，每次装载随机新 revision，串行。使用第 36 组 32 个文件夹具：宽 322 pt，单页高 410、双页高 210，2,048 个逻辑页，JPEG 1,040–1,610 × 2,272，按下标循环。每一套首位置之后依次连续 8 次，跳至中部和末尾；每个位置要求回调已成功、真实 cell 的图片已显示、尺寸和次序、无待处理请求、竖向锚点全部符合，未包含真实 GPU 绘制、OCR、用户手势、阅读统计、远程请求和完整进程启动。

- [原始样本](Results-37.csv) 每行 5 个样本和中位数。每种方向、开关先各预热一次，然后交替次序采五次。[相邻命中](Results-37-counts.csv) 含第 0 次预热，可检验每次切换之前**整跨页** 0–8 次命中，不能反推实际 I/O 次数。
- 两种模式各等待 140 ms 模拟停留。表中毫秒仅包含切换开始至前述条件成立，**不包含这段停留**、命中探测和额外 55 次空更新。表中为 Demand → Warm，速比为前者中位数除以后者中位数。按次计算总和再取中位，不能相加各列。命中是 5 次实测 40 个相邻目标的合计。中间和末尾复用了相同文件中的部分图片，跳页不能视为完全冷读。相邻计时衡量可见等待；即使做到 10 倍也不代表解码本身、全程翻阅或整个应用快了 10 倍。
- 由于 6bd2285d 无此开关，且旧版主动预热可能在 26.5 触发上轮异常，不用旧版 Warm 做对照。直接旧版对照见[第 36 组](Results-36.md)的无停顿实验。本次将 80b4caea 对应的上一轮 post 数据作为无停顿参考，不混用 16 文件旧夹具。

| 设备 | 方向 | 相邻 8 次 ms | 倍数 | 跳转 2 次 ms | 倍数 | 全 10 次 ms | 倍数 | 命中 / 40 |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| phone27 | single | 276.68 → 13.10 | 21.12× | 40.33 → 37.60 | 1.07× | 314.03 → 50.70 | 6.19× | 0 → 40 |
| phone27 | dualRTL | 273.57 → 9.79 | 27.93× | 8.63 → 5.03 | 1.72× | 282.61 → 14.83 | 19.06× | 0 → 40 |
| phone27 | vertical | 311.97 → 20.86 | 14.95× | 45.41 → 28.23 | 1.61× | 356.77 → 49.07 | 7.27× | 0 → 40 |
| pad26 | single | 119.82 → 15.68 | 7.64× | 13.01 → 16.03 | 0.81× | 137.28 → 29.72 | 4.62× | 5 → 40 |
| pad26 | dualRTL | 191.60 → 14.33 | 13.37× | 9.86 → 6.35 | 1.55× | 193.93 → 22.81 | 8.50× | 6 → 40 |
| pad26 | vertical | 177.99 → 26.21 | 6.79× | 20.72 → 28.38 | 0.73× | 203.69 → 56.05 | 3.63× | 6 → 40 |

| 无停顿场景（ms） | 手机 36 | 手机 37 | 平板 36 | 平板 37 |
|---|---:|---:|---:|---:|
| ReaderUI single300 turns10 | 12.157 | 10.449 | 15.980 | 16.091 |
| ReaderUI single2048 turns10 | 12.277 | 12.399 | 16.612 | 17.579 |
| ReaderUI dualRTL2048 turns10 | 13.985 | 13.705 | 17.892 | 17.069 |
| ReaderUI vertical2048 turns10 | 18.317 | 16.576 | 23.571 | 24.325 |
| ReaderLarge vertical300 first | 24.028 | 20.176 | 16.368 | 17.403 |
| ReaderLarge vertical300 turns10 | 249.187 | 194.489 | 126.732 | 136.477 |
| ReaderLarge single2048 first | 24.247 | 20.574 | 15.776 | 16.333 |
| ReaderLarge single2048 turns10 | 238.274 | 173.484 | 108.116 | 114.977 |
| ReaderLarge dualRTL2048 first | 55.333 | 42.982 | 34.875 | 36.912 |
| ReaderLarge dualRTL2048 turns10 | 222.675 | 170.419 | 128.546 | 136.585 |
| ReaderLarge vertical2048 first | 24.788 | 21.754 | 15.848 | 16.483 |
| ReaderLarge vertical2048 turns10 | 205.065 | 180.947 | 111.923 | 113.944 |

新代码在两台设备 6 组的相邻目标均全部命中。单看连续翻页的等待，手机 14.95–27.93×、平板 6.79–13.37×。加两次不连续跳转后手机 6.19–19.06×、平板 3.63–8.50×。平板单页、竖向的跳转本身分别多 3.02、7.66 ms。若把 10 次固定停顿 1,400 ms 也算上，手机单页从约 1,714 到 1,451 ms 仅 1.18×，平板竖向约 1,604 到 1,456 ms 仅 1.10×。这些是依据设定停顿的示例，不是实测总墙钟时长。

不留阅读停顿，75 ms 一般来不及开始预热。与上一组不同会话比，手机大图 turns10 较快，平板大图全部较慢（增加约 2.0–9.7 ms / 10 次），不能宣称无停顿也加速；小图有正负波动。不同场次热状态与主机负载会影响结果，建议再测同二进制开关、不同停顿、不同源文件、反向翻页和 12 MiB 附近的输入。

最终版本手机 27.0 与平板 26.5 各 3 项计时通过，扩大回归各 56 项中 50 通过，另 6 项性能开关跳过，零失败。iPad 额外执行独立竖向压力测试。

## 回归及复现

见 README 配置 PERF_ROOT、PERF_SIM；先启动专用模拟器，按设备串行。压力测试单独运行，默认回归不强制运行计时。testLocalLookaheadUsesOnlyVersionedMemoryPixels 覆盖无版本、过大尺寸、同 URL 原子替换、crop、取消、空文件、链接、实际像素和内存缓存类型。测试进程只用临时合成数据。

```bash
bash Docs/Performance/run.sh new build
bash Docs/Performance/run.sh new measure PerfReaderCollectionTests/testVerticalPagingStress
bash Docs/Performance/run.sh new measure PerfReaderCollectionTests
bash Docs/Performance/run.sh new test PerfReaderCollectionTests PerfReaderPixelsTests ReaderToolbarTests ReadingImageRetryRouteTests ReadingPageIndexMapperTests ReadingImageLoadRequestGateTests ReadingReloadStateTests ReaderTranslationTests ReaderImageProcessorTests ReadingLibraryTests/testReaderEntryImmediatelyPublishesOneBookAcrossWindows ReadingLibraryTests/testReaderOwnershipAndQueueSurviveTwentySwitches ReadingLibraryTests/testSwitchingBooksCancelsEachCacheSubscription ReadingLibraryTests/testCropKeepsThinInkAndDoesNotAlterBlankPages ReadingLibraryTests/testBookPreferencesAreSparseAndBackwardCompatible ReadingLibraryTests/testCompletionRequiresTheEntireLastSpreadToBeVisibleAndLoaded ReadingLibraryTests/testSpreadsRetainLogicalPageThroughAllPairings ReadingLibraryTests/testPageJumpBoundsAndHomePreferences ReadingLibraryTests/testPrefetchBoundsOnLongAndShortBooks
```

后续特别关注：四套模拟器大回归、真实手势滚动、内存高水位与热降频，跨分屏切换、WebP/GIF 动图、相册替换和正在下载的部分图库。模拟器主动停留和内存检查不能代替真机续航数据。
