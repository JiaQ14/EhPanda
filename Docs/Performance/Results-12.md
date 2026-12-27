# 第十二组：阅读器的已缓存原图

2026-12-26 14:42 起，北京时间。基线 6bd2285d，模拟器 iPhone 18 Pro / iOS 27.0，Release，Kingfisher 7.12.0。只用确定性生成的四色块、纹理、细线、留白与透明边缘，不访问个人内容或网络。

## 哪些翻页会走到这里

- `ReadingReducer.prefetchImages` 将邻页的远程 URL 交给 `ImageClient.prefetchImages`，Kingfisher 的预取器可先把默认处理器的原图放入内存或磁盘。实际 `ReadingImageSlotView.loadImage` 请求的是当前列宽、裁边选项等对应的阅读器处理图。若处理图还没缓存、但原图已存在，`KingfisherManager.retrieveImageFromCache` 会取出原图，以 `.image` 调用 `ReaderImageProcessor`。阅读器还会缓存远程原图，故首次切换目标尺寸、阅读模式也可能命中这条分支。
- 7.12.0 的 `DownsamplingImageProcessor.process` 处理 `.data` 可直接用 ImageIO；处理 `.image` 时先调用 `image.kf.data(format: .unknown)`，实际是归一化后将整张图 **编码成 PNG**，紧接着再解码生成缩略图。原图即便已解码也要付出该成本。这不是网络慢，亦不是预取无效。
- 现在仅对方向向上、无动画、8 位 RGB 且目标上限为整数像素的 CG 位图走捷径。原图长边不超过目标时用 `preparingForDisplay` 在处理队列准备像素，不放大。小于 2:1 的缩小按原颜色空间、高质量插值直接绘制到目标像素大小的位图，保留透明通道和目标 scale。仍执行同样的裁边、缓存、异步请求检查、回调、翻译和 Live Text 逻辑。不新建持久缓存，不改下载原件。大比例缩图、半像素边界、特殊格式、无法绘制均回退。缓存键未改，已有阅读器处理图继续复用。
- **不适用**：首次把字节交给处理器（本地文件/下载）、已命中目标尺寸处理图、导出原图的零目标尺寸、GIF/WebP 动图。本次不改它们，也不能把本次收益乘到所有页。预取命中率未知。对照指标不含网络、手指滑动和 GPU 呈现。旧版和新版都仍有后续异步编码处理图的开销。

## 质量与取舍

首个实现使用 `preparingThumbnail`，出现 8 个尺寸偏差和 3 个像素误差超限；直接高质量绘制但不加边界仍有 4 个断言失败；再加测正好 2:1 时发现 680 × 541 缩至长边 340，ImageIO 给 270 而普通四舍五入给 271。最终保留了这些样本和旧断言，限制直绘适用范围。对比像素在 sRGB 预乘 RGBA 8 位空间完成；每张图绝对通道误差的均值须小于 2（0–255），尺寸、方向和 scale 必须相同。并非逐位等同：JPEG 解码、颜色转换和缩放细节可以不同，极细线条和近白内容的自动裁边仍需真实素材复核。

额外成本为分支和目标位图；两条路径都可能解出全尺寸原图，不能以去掉 PNG 就推导峰值内存。测试记录进程自启动以来的 `ru_maxrss`，包含 XCTest、合成图生成、原图准备、前序用例等。它是该进程的历史高水位，不是单个场景的分配量，前后不能相减当作精确增量。两版均未新增长驻图像缓存。

## 如何读表

- `testBenchmark`：目标 1,206 × 1,723。每次重新创建输入。三种场景依次是 JPEG 字节、刚创建的懒解码 UIImage、预先执行 `.kf.decoded` 的 UIImage。仅计处理器和强制把结果画到同尺寸位图的时间；准备输入、模拟磁盘预解码不在计时内。每次验证高度以及空白和非白区域；checksum 是五次尺寸校验值之和，不替代像素测试。
- `testManagerBenchmark`：独立临时目录、实际 KingfisherManager、只准读缓存、空数据提供者。每次换新键，预置内存 UIImage 或磁盘 JPEG，断言源已存在、处理图不存在。测从发起获取到收到处理图的回调，包含队列调度、可选的磁盘查找与预解码。wait=false 是通常设置，wait=true 则显式等待写入处理图。两者都在计时之后检查内存复用并串行读回磁盘图，防止把上次异步写入算给下一次。文件缓存是热的，不是冷磁盘。
- 每种场景预热一次、计五次，中位数单位 ms。脚本仅跑性能用例；尺寸与像素对照见下方独立功能回归。

## 结果

- **常规请求到回调**：1,200 × 1,680 内存原图约 58 → 8 ms（6.98–7.22×），磁盘原图 61 → 16–17 ms（3.47–3.93×）；2,400 × 3,400 内存原图 229–241 → 65–69 ms（3.48–3.55×），磁盘原图 221 → 73–78 ms（2.84–3.02×）。等处理图写完后仅 1.69–2.62×。这是原图缓存命中但处理图缺失的子集。
- **纯处理与绘制**：已解码两组约 11× 和 27×，不包含最初解码。直接从字节处理 0.95–1.07×，没有确认收益。合成 JPEG 的纹理会影响 PNG 压缩成本，不能假定所有漫画有相同比值。
- 两次进程峰值为 398.6 → 385.4 MiB、398.6 → 383.9 MiB，只表示本轮测试进程观察到的值。额外验证使用另一进程，不混入本表。
- 对照顺序 base → new → new → base；每轮均为独立宿主的两项计时测试，均通过。原始输出保留每组中位数、五次样本、校验值，缓存管理器行还列进程高水位（字节）。

### 第一轮

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 1,200 × 1,680 直接字节 | 16.691 | 15.764 | 1.06× | 60008400 |
| 同尺寸预取 UIImage | 61.008 | 8.507 | 7.17× | 60008400 |
| 同尺寸已解码原图 | 48.933 | 1.819 | 26.91× | 60008400 |
| 2,400 × 3,400 直接字节 | 76.149 | 71.468 | 1.07× | 60808615 |
| 同尺寸预取 UIImage | 242.847 | 62.631 | 3.88× | 60808615 |
| 同尺寸已解码原图 | 176.097 | 16.087 | 10.95× | 60808615 |
| 1,200 × 1,680 内存原图到回调 | 57.820 | 8.286 | 6.98× | 60008400 |
| 同上，等处理图写盘 | 97.215 | 57.570 | 1.69× | 60008400 |
| 1,200 × 1,680 磁盘原图到回调 | 60.582 | 17.457 | 3.47× | 60008400 |
| 同上，等处理图写盘 | 95.641 | 55.241 | 1.73× | 60008400 |
| 2,400 × 3,400 内存原图到回调 | 229.443 | 64.700 | 3.55× | 60808615 |
| 同上，等处理图写盘 | 267.081 | 108.869 | 2.45× | 60808615 |
| 2,400 × 3,400 磁盘原图到回调 | 221.072 | 77.926 | 2.84× | 60808615 |
| 同上，等处理图写盘 | 255.780 | 115.705 | 2.21× | 60808615 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF ReaderPixels bytes 1200x1680 median_ms=16.690750024281442 samples_ms=[18.125208327546716, 16.690750024281442, 16.396708320826292, 17.48312497511506, 16.513958340510726] checksum=60008400
EH_PERF ReaderPixels prefetched 1200x1680 median_ms=61.00804160814732 samples_ms=[64.59712504874915, 68.72191664297134, 61.00804160814732, 60.688375029712915, 60.85304159205407] checksum=60008400
EH_PERF ReaderPixels disk-original 1200x1680 median_ms=48.93320833798498 samples_ms=[48.93320833798498, 45.83250009454787, 50.10695836972445, 45.673458371311426, 49.26166660152376] checksum=60008400
EH_PERF ReaderPixels bytes 2400x3400 median_ms=76.14929170813411 samples_ms=[75.61633340083063, 75.85145824123174, 76.14929170813411, 76.8292082939297, 78.18062498699874] checksum=60808615
EH_PERF ReaderPixels prefetched 2400x3400 median_ms=242.84658336546272 samples_ms=[229.27070828154683, 240.88024999946356, 247.70916672423482, 242.94391670264304, 242.84658336546272] checksum=60808615
EH_PERF ReaderPixels disk-original 2400x3400 median_ms=176.0967082809657 samples_ms=[180.04491669125855, 175.16816675197333, 177.04204167239368, 176.0967082809657, 172.5761666893959] checksum=60808615
EH_PERF Manager 1200x1680 memory=true wait=false median_ms=57.81966669019312 samples_ms=[67.13958329055458, 57.83379159402102, 57.284958311356604, 56.81554169859737, 57.81966669019312] checksum=60008400 process_peak_before=417972224 process_peak_after=417972224
EH_PERF Manager 1200x1680 memory=true wait=true median_ms=97.21549996174872 samples_ms=[95.24762502405792, 97.21549996174872, 97.64366666786373, 97.05733333248645, 97.7825834415853] checksum=60008400 process_peak_before=417972224 process_peak_after=417972224
EH_PERF Manager 1200x1680 memory=false wait=false median_ms=60.5824583908543 samples_ms=[72.30812497437, 61.71233335044235, 60.5824583908543, 57.49120831023902, 58.8797916425392] checksum=60008400 process_peak_before=417972224 process_peak_after=417972224
EH_PERF Manager 1200x1680 memory=false wait=true median_ms=95.64062498975545 samples_ms=[93.50054163951427, 97.3408332793042, 95.64062498975545, 94.80033337604254, 95.67612502723932] checksum=60008400 process_peak_before=417972224 process_peak_after=417972224
EH_PERF Manager 2400x3400 memory=true wait=false median_ms=229.44295837078243 samples_ms=[231.33379174396396, 222.8494583396241, 229.44295837078243, 223.45625003799796, 251.61733338609338] checksum=60808615 process_peak_before=417972224 process_peak_after=417972224
EH_PERF Manager 2400x3400 memory=true wait=true median_ms=267.08054170012474 samples_ms=[267.08054170012474, 279.3246249202639, 269.05387500301003, 264.11604159511626, 266.18999999482185] checksum=60808615 process_peak_before=417972224 process_peak_after=417972224
EH_PERF Manager 2400x3400 memory=false wait=false median_ms=221.0716666886583 samples_ms=[224.6107916580513, 221.0716666886583, 215.05816676653922, 225.0778750749305, 217.2042082529515] checksum=60808615 process_peak_before=417972224 process_peak_after=417972224
EH_PERF Manager 2400x3400 memory=false wait=true median_ms=255.78041677363217 samples_ms=[255.78041677363217, 257.4613749748096, 252.1429166663438, 254.26412501838058, 260.1911249803379] checksum=60808615 process_peak_before=417972224 process_peak_after=417972224

EH_PERF ReaderPixels bytes 1200x1680 median_ms=15.764249954372644 samples_ms=[17.51354173757136, 15.450291568413377, 15.76000009663403, 15.79387509264052, 15.764249954372644] checksum=60008400
EH_PERF ReaderPixels prefetched 1200x1680 median_ms=8.507208316586912 samples_ms=[8.653333294205368, 8.674125070683658, 8.507208316586912, 8.497166680172086, 8.484874968416989] checksum=60008400
EH_PERF ReaderPixels disk-original 1200x1680 median_ms=1.8187083769589663 samples_ms=[1.9211666658520699, 1.8129167146980762, 1.7768749967217445, 1.8187083769589663, 1.97049998678267] checksum=60008400
EH_PERF ReaderPixels bytes 2400x3400 median_ms=71.46812498103827 samples_ms=[71.46812498103827, 71.47800002712756, 71.55841670464724, 71.30650000181049, 70.97374997101724] checksum=60808615
EH_PERF ReaderPixels prefetched 2400x3400 median_ms=62.63095827307552 samples_ms=[61.543916701339185, 61.37612508609891, 62.63095827307552, 63.582083326764405, 63.68316663429141] checksum=60808615
EH_PERF ReaderPixels disk-original 2400x3400 median_ms=16.086541581898928 samples_ms=[15.833666664548218, 15.944166691042483, 16.086541581898928, 16.286166734062135, 16.155333374626935] checksum=60808615
EH_PERF Manager 1200x1680 memory=true wait=false median_ms=8.28616670332849 samples_ms=[8.28616670332849, 8.714083349332213, 7.917499984614551, 7.75341666303575, 8.584999945014715] checksum=60008400 process_peak_before=392331264 process_peak_after=392331264
EH_PERF Manager 1200x1680 memory=true wait=true median_ms=57.56962497252971 samples_ms=[45.71729165036231, 46.536291716620326, 58.532583294436336, 57.56962497252971, 63.696958241052926] checksum=60008400 process_peak_before=392331264 process_peak_after=392331264
EH_PERF Manager 1200x1680 memory=false wait=false median_ms=17.456583329476416 samples_ms=[14.891166589222848, 15.013250056654215, 30.109708313830197, 18.127541756257415, 17.456583329476416] checksum=60008400 process_peak_before=392331264 process_peak_after=392331264
EH_PERF Manager 1200x1680 memory=false wait=true median_ms=55.24074996355921 samples_ms=[66.22204172890633, 58.3539167419076, 55.24074996355921, 52.95291671063751, 49.82416669372469] checksum=60008400 process_peak_before=392331264 process_peak_after=392331264
EH_PERF Manager 2400x3400 memory=true wait=false median_ms=64.69999998807907 samples_ms=[70.67716668825597, 64.69999998807907, 64.68258332461119, 68.06466670241207, 63.391958246938884] checksum=60808615 process_peak_before=392331264 process_peak_after=392331264
EH_PERF Manager 2400x3400 memory=true wait=true median_ms=108.86925004888326 samples_ms=[107.84033325035125, 118.85666660964489, 108.86925004888326, 108.79074991680682, 108.9030000148341] checksum=60808615 process_peak_before=392331264 process_peak_after=392331264
EH_PERF Manager 2400x3400 memory=false wait=false median_ms=77.92620838154107 samples_ms=[116.80620827246457, 87.93087501544505, 77.92620838154107, 70.77216659672558, 71.39145827386528] checksum=60808615 process_peak_before=392331264 process_peak_after=404078592
EH_PERF Manager 2400x3400 memory=false wait=true median_ms=115.70462491363287 samples_ms=[118.14295838121325, 122.07166675943881, 115.70462491363287, 114.22866664361209, 113.41300001367927] checksum=60808615 process_peak_before=404078592 process_peak_after=404078592
```
</details>


### 第二轮（倒序执行）

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 1,200 × 1,680 直接字节 | 16.172 | 16.987 | 0.95× | 60008400 |
| 同尺寸预取 UIImage | 62.656 | 9.418 | 6.65× | 60008400 |
| 同尺寸已解码原图 | 49.617 | 1.864 | 26.61× | 60008400 |
| 2,400 × 3,400 直接字节 | 78.891 | 78.543 | 1.00× | 60808615 |
| 同尺寸预取 UIImage | 244.706 | 67.531 | 3.62× | 60808615 |
| 同尺寸已解码原图 | 185.917 | 16.633 | 11.18× | 60808615 |
| 1,200 × 1,680 内存原图到回调 | 57.861 | 8.009 | 7.22× | 60008400 |
| 同上，等处理图写盘 | 97.257 | 46.414 | 2.10× | 60008400 |
| 1,200 × 1,680 磁盘原图到回调 | 61.458 | 15.619 | 3.93× | 60008400 |
| 同上，等处理图写盘 | 97.911 | 56.974 | 1.72× | 60008400 |
| 2,400 × 3,400 内存原图到回调 | 240.758 | 69.214 | 3.48× | 60808615 |
| 同上，等处理图写盘 | 285.701 | 109.162 | 2.62× | 60808615 |
| 2,400 × 3,400 磁盘原图到回调 | 220.579 | 73.019 | 3.02× | 60808615 |
| 同上，等处理图写盘 | 259.580 | 115.222 | 2.25× | 60808615 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF ReaderPixels bytes 1200x1680 median_ms=16.171541763469577 samples_ms=[18.25037505477667, 16.52279170230031, 16.171541763469577, 16.149000031873584, 16.07379165943712] checksum=60008400
EH_PERF ReaderPixels prefetched 1200x1680 median_ms=62.65566672664136 samples_ms=[65.19929168280214, 62.17504164669663, 61.291583348065615, 62.65566672664136, 68.28037498053163] checksum=60008400
EH_PERF ReaderPixels disk-original 1200x1680 median_ms=49.61737501434982 samples_ms=[49.61737501434982, 49.87479164265096, 48.17162500694394, 49.47495833039284, 50.87187502067536] checksum=60008400
EH_PERF ReaderPixels bytes 2400x3400 median_ms=78.89108324889094 samples_ms=[80.24654164910316, 78.17724999040365, 84.50816676486284, 77.98679161351174, 78.89108324889094] checksum=60808615
EH_PERF ReaderPixels prefetched 2400x3400 median_ms=244.70595840830356 samples_ms=[252.32658337336034, 243.31387504935265, 232.72583330981433, 244.70595840830356, 247.00116668827832] checksum=60808615
EH_PERF ReaderPixels disk-original 2400x3400 median_ms=185.91737491078675 samples_ms=[186.40383332967758, 183.23083326686174, 182.6665416592732, 185.91737491078675, 186.52674998156726] checksum=60808615
EH_PERF Manager 1200x1680 memory=true wait=false median_ms=57.86087503656745 samples_ms=[56.89745827112347, 59.408708242699504, 58.996583335101604, 57.271125027909875, 57.86087503656745] checksum=60008400 process_peak_before=417939456 process_peak_after=417939456
EH_PERF Manager 1200x1680 memory=true wait=true median_ms=97.25729166530073 samples_ms=[93.66941661573946, 97.25729166530073, 96.03287500794977, 100.17033340409398, 99.74641655571759] checksum=60008400 process_peak_before=417939456 process_peak_after=417939456
EH_PERF Manager 1200x1680 memory=false wait=false median_ms=61.45750009454787 samples_ms=[61.787541722878814, 61.17883324623108, 61.45750009454787, 58.342333300970495, 63.20866663008928] checksum=60008400 process_peak_before=417939456 process_peak_after=417939456
EH_PERF Manager 1200x1680 memory=false wait=true median_ms=97.9107916355133 samples_ms=[93.19254162255675, 97.34229173045605, 97.9107916355133, 106.24283330980688, 101.77266667596996] checksum=60008400 process_peak_before=417939456 process_peak_after=417939456
EH_PERF Manager 2400x3400 memory=true wait=false median_ms=240.75791670475155 samples_ms=[240.75791670475155, 241.1293333861977, 237.20070836134255, 264.5795416319743, 239.55933330580592] checksum=60808615 process_peak_before=417939456 process_peak_after=417939456
EH_PERF Manager 2400x3400 memory=true wait=true median_ms=285.70137498900294 samples_ms=[285.70137498900294, 276.33958333171904, 286.55529173556715, 270.16683330293745, 291.21270834002644] checksum=60808615 process_peak_before=417939456 process_peak_after=417939456
EH_PERF Manager 2400x3400 memory=false wait=false median_ms=220.57908331044018 samples_ms=[219.11541663575917, 220.57908331044018, 221.2977915769443, 224.35612499248236, 212.04987505916506] checksum=60808615 process_peak_before=417939456 process_peak_after=417939456
EH_PERF Manager 2400x3400 memory=false wait=true median_ms=259.58016666118056 samples_ms=[254.69983334187418, 257.17970833647996, 280.48904170282185, 259.58016666118056, 266.60470839124173] checksum=60808615 process_peak_before=417939456 process_peak_after=417939456

EH_PERF ReaderPixels bytes 1200x1680 median_ms=16.98658335953951 samples_ms=[18.80941668059677, 17.013666685670614, 16.752208350226283, 16.98658335953951, 16.959749977104366] checksum=60008400
EH_PERF ReaderPixels prefetched 1200x1680 median_ms=9.417708264663815 samples_ms=[9.269833331927657, 9.156708256341517, 10.668208240531385, 11.739083332940936, 9.417708264663815] checksum=60008400
EH_PERF ReaderPixels disk-original 1200x1680 median_ms=1.8644583178684115 samples_ms=[2.0302500342950225, 1.8229583511129022, 1.8644583178684115, 1.8578333547338843, 1.9194583874195814] checksum=60008400
EH_PERF ReaderPixels bytes 2400x3400 median_ms=78.54283333290368 samples_ms=[78.54283333290368, 77.99479155801237, 78.72125005815178, 80.19304170738906, 78.23475007899106] checksum=60808615
EH_PERF ReaderPixels prefetched 2400x3400 median_ms=67.5311665982008 samples_ms=[67.67283333465457, 67.5311665982008, 66.72954163514078, 66.89204159192741, 68.21354164276272] checksum=60808615
EH_PERF ReaderPixels disk-original 2400x3400 median_ms=16.633416642434895 samples_ms=[16.633416642434895, 17.46841671410948, 17.392458277754486, 15.320333419367671, 16.221583355218172] checksum=60808615
EH_PERF Manager 1200x1680 memory=true wait=false median_ms=8.008916629478335 samples_ms=[7.587583269923925, 7.660291623324156, 8.008916629478335, 8.927625021897256, 8.289125049486756] checksum=60008400 process_peak_before=392511488 process_peak_after=392511488
EH_PERF Manager 1200x1680 memory=true wait=true median_ms=46.414374955929816 samples_ms=[45.545416651293635, 46.414374955929816, 48.778750002384186, 46.192708308808506, 53.575375000946224] checksum=60008400 process_peak_before=392511488 process_peak_after=392511488
EH_PERF Manager 1200x1680 memory=false wait=false median_ms=15.619416604749858 samples_ms=[15.237499959766865, 15.351958340033889, 15.94950002618134, 15.619416604749858, 16.638333327136934] checksum=60008400 process_peak_before=392511488 process_peak_after=392511488
EH_PERF Manager 1200x1680 memory=false wait=true median_ms=56.973541737534106 samples_ms=[55.3332082927227, 56.973541737534106, 58.38570836931467, 56.770875002257526, 57.31041671242565] checksum=60008400 process_peak_before=392511488 process_peak_after=392511488
EH_PERF Manager 2400x3400 memory=true wait=false median_ms=69.2143333144486 samples_ms=[70.64950000494719, 94.81199993751943, 67.58983340114355, 69.2143333144486, 63.64254164509475] checksum=60808615 process_peak_before=392511488 process_peak_after=392511488
EH_PERF Manager 2400x3400 memory=true wait=true median_ms=109.16191665455699 samples_ms=[109.16191665455699, 127.89795838762075, 110.0641667144373, 106.51120834518224, 104.38625002279878] checksum=60808615 process_peak_before=392511488 process_peak_after=392511488
EH_PERF Manager 2400x3400 memory=false wait=false median_ms=73.01904167979956 samples_ms=[76.41279161907732, 84.14320833981037, 73.01904167979956, 68.44824994914234, 68.70370823889971] checksum=60808615 process_peak_before=392511488 process_peak_after=402440192
EH_PERF Manager 2400x3400 memory=false wait=true median_ms=115.22199993487448 samples_ms=[149.82058329042047, 134.53216664493084, 115.22199993487448, 109.64608332142234, 111.99012491852045] checksum=60808615 process_peak_before=402440192 process_peak_after=402522112
```
</details>


## 复现及限制

按 [README](README.md) 生成相同的两套 Release 产物；基线只引入测试与测试注册，不换生产文件。手机模拟器上运行：

```bash
bash Docs/Performance/run.sh base measure PerfReaderPixelsTests
bash Docs/Performance/run.sh new measure PerfReaderPixelsTests
bash Docs/Performance/run.sh new test PerfReaderPixelsTests ReaderImageProcessorTests ReaderTranslationTests ReaderToolbarTests ReadingImageRetryRouteTests ReadingImageLoadRequestGateTests ReadingPageIndexMapperTests ReadingReloadStateTests ReadingLibraryTests/testCropKeepsThinInkAndDoesNotAlterBlankPages ReadingLibraryTests/testPrefetchBoundsOnLongAndShortBooks ReadingLibraryTests/testSpreadsRetainLogicalPageThroughAllPairings ReadingLibraryTests/testCompletionRequiresTheEntireLastSpreadToBeVisibleAndLoaded
```

四台隔离模拟器定向各 43 项：41 通过、2 项性能默认跳过、无失败。每台对比 12 种尺寸 × JPEG/透明 PNG × 4 个目标边长的 96 组图；最大通道平均绝对差 0.6061 以内。另检查方向与镜像、零尺寸原图、两种裁边、请求取消与重试、GIF 缓存、页顺序、翻译覆盖与工具栏。27.0 仍出现前面记录过的 SwiftUI _UIReparentingView 警告。未验证真实硬件性能或端侧翻译。

```text
iPhone 27.0 | EH_PERF ReaderPixels max_mean_error=0.6060281132433678 | Executed 43 tests, with 2 tests skipped and 0 failures (0 unexpected) in 19.429 (19.443) seconds
iPhone 26.5 | EH_PERF ReaderPixels max_mean_error=0.6060281132433678 | Executed 43 tests, with 2 tests skipped and 0 failures (0 unexpected) in 20.629 (20.643) seconds
iPad 27.0 | EH_PERF ReaderPixels max_mean_error=0.6060281132433678 | Executed 43 tests, with 2 tests skipped and 0 failures (0 unexpected) in 21.439 (21.453) seconds
iPad 26.5 | EH_PERF ReaderPixels max_mean_error=0.6060281132433678 | Executed 43 tests, with 2 tests skipped and 0 failures (0 unexpected) in 21.611 (21.625) seconds
```

下一步：单独量化连续翻页的处理图写回队列、原图缓存命中率和首次解码。不能用丢弃缓存或降低画质来优化本轮已量到的 PNG 写盘成本。冷启动仍须另测。
