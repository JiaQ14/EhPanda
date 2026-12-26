# 第一组对照：列表、书库、下载和标签

2026-12-26 10:47 / 10:52（UTC+8），旧版 6bd2285d 与首轮优化，App 3.0.0 (181)。iPhone 18 Pro 模拟器 iOS 27.0，Xcode 27.3 Release，串行。两边测试源一致，独立构建目录。同个测试内多次测量取中位数，不跨情境合成总分。每行点击模块看输入、方法和代价。数据库基线为在临时库复刻的同款算法，不是直接调用共享数据库。书库取到首行可见，不含加载清单及等待解码完成。两次各 7 个计时测试通过。另跑修改版 19 个功能用例均通过，7 个计时项按默认开关跳过。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| [数据库](Database.md) · 336 条混合写入并保存 | 323.513 | 5.688 | 56.88× | 640800 |
| [下载](Downloads.md) · 完整清单，2,048 页 | 276.853 | 262.961 | 1.05× | 5899066070 |
| 下载 · 部分清单，2,048 页 | 104.652 | 79.232 | 1.32× | 5899066070 |
| 下载 · 从 0 开始编号，2,048 页 | 42.424 | 11.591 | 3.66× | 5898798290 |
| [瀑布流](Grid.md) · 12,000 项，4,096 次可见区查询 | 14.009 | 6.466 | 2.17× | 196767784 |
| 瀑布流 · 同上，128 次页脚高度变化 | 25.559 | 0.140 | 182.63× | 57764992 |
| [书库](Library.md) · 8,192 本，添加时间排序 | 40.335 | 13.040 | 3.09× | 137509523827 |
| 书库 · 8,192 本，阅读时间排序 | 52.720 | 14.963 | 3.52× | 137485915283 |
| [解析](Parser.md) · 650 项，含 HTML | 322.339 | 129.068 | 2.50× | 8354979484544027009 |
| [书库首行](Shelf.md) · 500 本，纯封面 | 458.266 | 124.020 | 3.70× | 用例断言 |
| 书库首行 · 500 本，瀑布流 | 476.598 | 124.013 | 3.84× | 用例断言 |
| 书库首行 · 500 本，详情列表 | 726.269 | 413.365 | 1.76× | 用例断言 |
| [标签](Tags.md) · 联想补全 | 251.752 | 99.585 | 2.53× | 2406141007200425005 |
| 标签 · 重复查询与 Markdown 渲染 | 18.812 | 2.522 | 7.46× | 17326384849112424512 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Database cacheGalleries median_ms=323.5129117965698 samples_ms=[323.032021522522, 336.6810083389282, 323.79794120788574, 323.5129117965698, 316.9360160827637, 321.88403606414795, 323.9229917526245] checksum=640800
EH_PERF Downloads scenario=complete pages=2048 samples=5 median_ms=276.853 checksum=5899066070
EH_PERF Downloads scenario=partial pages=2048 samples=5 median_ms=104.652 checksum=5899066070
EH_PERF Downloads scenario=zeroBased pages=2048 samples=5 median_ms=42.424 checksum=5898798290
EH_PERF Grid visible galleries=12000 iterations=4096 samples=7 median_ms=14.00899887084961 checksum=196767784
EH_PERF Grid footer galleries=12000 iterations=128 samples=7 median_ms=25.558948516845703 checksum=57764992
EH_PERF Library sort=added n=8192 samples=7 median_ms=40.33493995666504 checksum=137509523827
EH_PERF Library sort=lastRead n=8192 samples=7 median_ms=52.719950675964355 checksum=137485915283
EH_PERF Parser median_ms=322.33893871307373 samples=7 galleries=650 checksum=8354979484544027009
EH_PERF Shelf mode=covers n=500 median_ms=458.26566661708057 samples_ms=[469.1510832635686, 458.26566661708057, 444.98183333780617, 451.0395833058283, 460.6870834250003]
EH_PERF Shelf mode=waterfall n=500 median_ms=476.59762506373227 samples_ms=[460.67358332220465, 482.3146250564605, 476.59762506373227, 463.193166651763, 495.39995833765715]
EH_PERF Shelf mode=detail n=500 median_ms=726.2691666837782 samples_ms=[730.4613749729469, 740.6934583559632, 711.5838333265856, 726.2691666837782, 722.1142916241661]
EH_PERF Tags completion samples=7 median_ms=251.75201892852783 checksum=2406141007200425005
EH_PERF Tags lookup samples=7 median_ms=18.811941146850586 checksum=17326384849112424512

EH_PERF Database cacheGalleries median_ms=5.688071250915527 samples_ms=[6.060004234313965, 5.4160356521606445, 5.645036697387695, 5.688071250915527, 5.473971366882324, 8.419990539550781, 5.885958671569824] checksum=640800
EH_PERF Downloads scenario=complete pages=2048 samples=5 median_ms=262.961 checksum=5899066070
EH_PERF Downloads scenario=partial pages=2048 samples=5 median_ms=79.232 checksum=5899066070
EH_PERF Downloads scenario=zeroBased pages=2048 samples=5 median_ms=11.591 checksum=5898798290
EH_PERF Grid visible galleries=12000 iterations=4096 samples=7 median_ms=6.466031074523926 checksum=196767784
EH_PERF Grid footer galleries=12000 iterations=128 samples=7 median_ms=0.1399517059326172 checksum=57764992
EH_PERF Library sort=added n=8192 samples=7 median_ms=13.039946556091309 checksum=137509523827
EH_PERF Library sort=lastRead n=8192 samples=7 median_ms=14.963030815124512 checksum=137485915283
EH_PERF Parser median_ms=129.0680170059204 samples=7 galleries=650 checksum=8354979484544027009
EH_PERF Shelf mode=covers n=500 median_ms=124.02041663881391 samples_ms=[140.1927083497867, 126.7418332863599, 116.52799998410046, 124.02041663881391, 100.70608335081488]
EH_PERF Shelf mode=waterfall n=500 median_ms=124.01304172817618 samples_ms=[132.90562492329627, 132.44758336804807, 118.35283332038671, 120.48350006807595, 124.01304172817618]
EH_PERF Shelf mode=detail n=500 median_ms=413.36458327714354 samples_ms=[419.01983332354575, 402.2753332974389, 413.36458327714354, 415.6906666466966, 401.91266674082726]
EH_PERF Tags completion samples=7 median_ms=99.58493709564209 checksum=2406141007200425005
EH_PERF Tags lookup samples=7 median_ms=2.521991729736328 checksum=17326384849112424512
```
</details>

## 解读与下一步

- 336 项写入超过目标；页脚变化加速很大，但原来也只需约 0.2 ms/次，不能代表滑动帧率。搜索标签的多核收益不等于节电。
- 书库真正出现首行约快 1.8 至 3.8 倍。详情列表仍需约 413 ms，应继续检查是否提前为不可见项计算尺寸/内容；需另测滚动是否变慢。
- 完整清单几乎没有改善，不足以排除文件系统噪声；还要验证手动增删、同名替换和符号链接保护。下载数字是发现页文件，不是网络下载速度。
