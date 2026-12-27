# 第十四组：启动时过期图片链接清理

2026-12-26，专用 iPhone 18 Pro / iOS 27.0 模拟器、Release、临时 SQLite。入口是 `AppDelegateReducer.migration(.onDatabasePreparationSuccess)` 触发的 `DatabaseClient.live.removeExpiredImageURLs()`。和第十三组的进程测量不同，这里只测此调用，包含异步调度和保存，不含进程、页面挂载和其他启动任务。

## 方案与边界

- 181 的逻辑：先在主线程读超过一周的全部历史 ID，再按 250 个一组去状态表查图片、原图、预览、缩略图四列，逐组保存、让出执行权。即使上次已清空所有链接，16,384 条旧历史仍会走 66 组。第十三组的数字包含被其他任务抢占的时间，不能直接作为可节约量。
- 新逻辑：先查是否存在早于截止日期的记录，只取一个对象 ID，整个库都新时不扫状态。否则用独立只读上下文，在后台只投影四列中任一非空的状态 gid。回到主线程后按每批 250 个候选重新查询是否仍过期，同批的日期校验和状态更新之间没有挂起点，仍用原有主上下文和逐批保存，避免跨上下文覆盖与陈旧对象。没有 SQL 直写或持久缓存。
- 扫描前就开始临时观察主上下文的同步保存；扫描期间新增或更新且仍有链接的状态，本轮不再清空，覆盖无痕或预览更新而没有新打开日期的路径。只在此调用内记录，结束即注销。清理自己的写入四列均为空，故不触发此保护。主上下文若有尚未提交的编辑，则不代替其它逻辑保存，停止本轮，等待下次启动。数据库读取失败时不进行对应清理。清理不是撤销下载，也不删除记录。
- 维持严格 `lastOpenDate < cutoff`；时间等于阈值、未打开、无对应历史、仅最近打开的状态均保留。重复历史 ID 维持 181 的存在性规则（任意一条过期即命中），重复状态行同批处理。依赖当前所有业务写入走主上下文；如未来加入外部同步写，需要额外的冲突处理。保护范围不是跨进程事务。
- 代价：后台仍扫描状态表，最坏暂存全部带链接 ID，内存 O(带链接状态数)，不是常量；大型 BLOB 的磁盘页仍可能触发读取。每批多一次日期复核，链接极多但老历史极少时有反向成本。监听保存有少量回调和集合内存；并发修改会推迟部分清理。观察到保存间隔尖峰，不能承诺每帧达到 60 或 120 Hz。

## 测量方法

[PerfCleanupTests.swift](../../EhPandaTests/Tests/PerfCleanupTests.swift) 仅编入模拟器测试。检查生产容器尚未装载、无注册对象、无未提交变更且在 XCTest 中，才挂接临时 UUID 目录下的 SQLite，使用真实生产方法而非算法替身；结束时重置上下文、卸载并清掉临时夹具。在 6bd2285d 使用原模型，第十三组末 193b260f 和候选使用索引版模型。每个场景各新建库，预热一次，五次取中位数；轮间恢复 URL 并重置主上下文，计时后重新读出每行进度及链接，核对数量和校验值。温热文件缓存，非磁盘冷读。

- 小库：64 条旧历史 / 48 条状态。大库默认为 16,384 条历史 / 4,096 条状态。空扫没有链接。稀疏：32 个状态各带 1 KiB 链接数据，前 8 条新，清掉其余 24 条。密集：4,096 个状态均有链接，分别测全新并有其它旧历史、全库仅有 4,096 条近期记录、全部过期。链接列按 ID 轮换，不是真实链接接入或解码。
- 总时长：进入清理至异步返回的墙钟时间。最大间隔：主队列每隔 1 ms 请求一个回调，含头尾采样，先取每轮最长两次采样间隔，再取五轮中位数。短于 1 ms 时可能只有起止两点；计入调度和其它主队列任务，**不是**帧丢失率、独占 CPU 或最坏帧时间。单位均为 ms。

## 对照结果

各列按运行顺序，最后两列都以最终代码为分母。A 为候选 250 条（默认 pending 选项、局部监听对象），B 改为 100 条（探测排除未提交、拆出监听对象），最终保留 B 的组织，批次恢复 250。计时并非随机交错；小样本差异不用于证明微小改动收益。

| 场景 | 181 | 193b260f | A | B | 最终 | 对 181 | 对上轮 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 小库空扫 · 总时长 | 0.317 | 0.297 | 0.237 | 0.179 | 0.195 | 1.63× | 1.52× |
| 小库空扫 · 最大间隔 | 0.320 | 0.300 | 0.241 | 0.182 | 0.199 | 1.61× | 1.51× |
| 大库空扫 · 总时长 | 34.987 | 25.566 | 1.268 | 0.991 | 1.529 | 22.88× | 16.72× |
| 大库空扫 · 最大间隔 | 6.335 | 6.079 | 1.086 | 0.998 | 1.087 | 5.83× | 5.59× |
| 稀疏 32 条 · 总时长 | 36.472 | 27.245 | 2.736 | 2.286 | 2.643 | 13.80× | 10.31× |
| 稀疏 32 条 · 最大间隔 | 7.234 | 7.303 | 1.505 | 1.191 | 1.375 | 5.26× | 5.31× |
| 链接均新但有旧历史 · 总时长 | 98.306 | 20.091 | 10.198 | 17.491 | 11.151 | 8.82× | 1.80× |
| 链接均新但有旧历史 · 最大间隔 | 6.790 | 5.680 | 2.060 | 2.029 | 2.074 | 3.27× | 2.74× |
| 全库均新 · 总时长 | 1.407 | 1.024 | 1.012 | 1.010 | 1.295 | 1.09× | 0.79× |
| 全库均新 · 最大间隔 | 1.415 | 1.031 | 1.026 | 1.017 | 1.307 | 1.08× | 0.79× |
| 清理 4,096 条 · 总时长 | 182.317 | 95.072 | 66.678 | 115.577 | 72.677 | 2.51× | 1.31× |
| 清理 4,096 条 · 最大间隔 | 12.877 | 11.612 | 10.298 | 11.590 | 13.857 | 0.93× | 0.84× |

- 相比 181，大库空清理省约 33.46 ms，稀疏省约 33.83 ms；扣除已有索引等优化，分别省约 24.04、24.60 ms。只有这两项的**独立清理总时长**超过十倍。小库仅少约 0.12 ms。全库均新比上轮约多 0.27 ms，绝对差值小但未证明改善。
- 4,096 条密集删除的总时长约省 110 ms，不过最大主队列间隔中位数比 181 多约 0.98 ms，最慢样本约 16.41 ms。最初 A 的最长间隔样本甚至达到 21.10 ms。不能用总时间证明解决卡顿。尝试把批次减至 100，提交次数增多，密集删除达 115.58 ms，超过上轮；间隔也没有稳定地变短，故使用原 250。未来可以基于实际 BLOB 体积增加反向分布压力测试。
- 第十三组的大库正好无链接，但实际进程关键路径还包含许多重叠任务。下一步用启动专用构建复测，不把上面的差值从启动数字里直接扣减。

<details>
<summary>首次比较原始记录，含放弃的候选和优化前分支</summary>

### 6bd2285d

```text
EH_PERF Cleanup small total median_ms=0.31725 samples_ms=[0.372833, 0.262042, 0.319666, 0.238333, 0.31725] checksum=1176
EH_PERF Cleanup small gap median_ms=0.320041 samples_ms=[0.377375, 0.265167, 0.322333, 0.241708, 0.320041] checksum=1176
EH_PERF Cleanup empty total median_ms=34.9875 samples_ms=[35.618042, 34.489833, 34.9875, 34.813834, 35.13775] checksum=8390656
EH_PERF Cleanup empty gap median_ms=6.334833 samples_ms=[6.471666, 6.334833, 6.306625, 6.363292, 6.267584] checksum=8390656
EH_PERF Cleanup few total median_ms=36.471625 samples_ms=[36.547292, 36.1765, 37.194666, 36.263042, 36.471625] checksum=8391268
EH_PERF Cleanup few gap median_ms=7.234166 samples_ms=[7.227958, 7.28025, 7.987208, 7.15075, 7.234166] checksum=8391268
EH_PERF Cleanup recent total median_ms=98.305916 samples_ms=[98.305916, 85.39175, 90.801, 107.477, 107.210084] checksum=151031808
EH_PERF Cleanup recent gap median_ms=6.7895 samples_ms=[6.722583, 6.948125, 6.7895, 6.734, 12.428417] checksum=151031808
EH_PERF Cleanup activeOnly total median_ms=1.406833 samples_ms=[2.471375, 1.369667, 1.406833, 1.037209, 1.430708] checksum=151031808
EH_PERF Cleanup activeOnly gap median_ms=1.4155 samples_ms=[2.490625, 1.379167, 1.4155, 1.0435, 1.441666] checksum=151031808
EH_PERF Cleanup full total median_ms=182.31675 samples_ms=[187.481417, 179.934375, 195.68025, 182.31675, 180.888] checksum=8390656
EH_PERF Cleanup full gap median_ms=12.876542 samples_ms=[13.680708, 11.819791, 16.777375, 12.876542, 12.364417] checksum=8390656
```

### 193b260f

```text
EH_PERF Cleanup small total median_ms=0.296709 samples_ms=[0.358333, 0.296709, 0.237708, 0.349, 0.271959] checksum=1176
EH_PERF Cleanup small gap median_ms=0.299792 samples_ms=[0.3635, 0.299792, 0.24075, 0.351, 0.27625] checksum=1176
EH_PERF Cleanup empty total median_ms=25.565625 samples_ms=[24.0745, 32.035666, 21.22675, 28.887, 25.565625] checksum=8390656
EH_PERF Cleanup empty gap median_ms=6.07925 samples_ms=[8.5335, 6.07925, 6.022708, 8.845541, 6.065166] checksum=8390656
EH_PERF Cleanup few total median_ms=27.244917 samples_ms=[29.848917, 21.970959, 27.244917, 29.220958, 25.130959] checksum=8391268
EH_PERF Cleanup few gap median_ms=7.3025 samples_ms=[7.405209, 7.145916, 7.453542, 6.985666, 7.3025] checksum=8391268
EH_PERF Cleanup recent total median_ms=20.090708 samples_ms=[15.248, 22.811292, 23.118958, 19.99925, 20.090708] checksum=151031808
EH_PERF Cleanup recent gap median_ms=5.679792 samples_ms=[5.23375, 5.159125, 5.679792, 6.144875, 6.081209] checksum=151031808
EH_PERF Cleanup activeOnly total median_ms=1.024333 samples_ms=[1.280166, 1.096583, 0.999708, 0.941709, 1.024333] checksum=151031808
EH_PERF Cleanup activeOnly gap median_ms=1.031292 samples_ms=[1.290584, 1.106916, 1.006292, 0.949792, 1.031292] checksum=151031808
EH_PERF Cleanup full total median_ms=95.071917 samples_ms=[118.587584, 103.666208, 95.071917, 93.693375, 94.050208] checksum=8390656
EH_PERF Cleanup full gap median_ms=11.611583 samples_ms=[11.611583, 13.946667, 10.7485, 10.804584, 13.377625] checksum=8390656
```

### 候选 A

```text
EH_PERF Cleanup small total median_ms=0.237208 samples_ms=[0.3065, 0.250125, 0.225375, 0.189417, 0.237208] checksum=1176
EH_PERF Cleanup small gap median_ms=0.241125 samples_ms=[0.31275, 0.254, 0.228875, 0.191708, 0.241125] checksum=1176
EH_PERF Cleanup empty total median_ms=1.267958 samples_ms=[1.267958, 1.254291, 1.081917, 1.454375, 2.117083] checksum=8390656
EH_PERF Cleanup empty gap median_ms=1.08625 samples_ms=[1.030333, 1.045917, 1.08625, 1.459833, 1.738541] checksum=8390656
EH_PERF Cleanup few total median_ms=2.73625 samples_ms=[2.73625, 2.801958, 2.762917, 2.648042, 2.395417] checksum=8391268
EH_PERF Cleanup few gap median_ms=1.505083 samples_ms=[1.505083, 1.737125, 1.653583, 1.470708, 1.332417] checksum=8391268
EH_PERF Cleanup recent total median_ms=10.197959 samples_ms=[10.197959, 8.416083, 10.623167, 9.114292, 11.696084] checksum=151031808
EH_PERF Cleanup recent gap median_ms=2.060208 samples_ms=[2.311584, 2.031291, 2.025125, 2.060208, 2.073292] checksum=151031808
EH_PERF Cleanup activeOnly total median_ms=1.012292 samples_ms=[0.96425, 0.967917, 1.012292, 1.087208, 1.0805] checksum=151031808
EH_PERF Cleanup activeOnly gap median_ms=1.0265 samples_ms=[0.970875, 0.977875, 1.0265, 1.097458, 1.090458] checksum=151031808
EH_PERF Cleanup full total median_ms=66.6785 samples_ms=[66.6785, 62.356334, 95.442625, 110.85425, 66.337084] checksum=8390656
EH_PERF Cleanup full gap median_ms=10.298458 samples_ms=[10.298458, 9.43425, 21.099125, 12.090916, 9.603416] checksum=8390656
```

### 候选 B

```text
EH_PERF Cleanup small total median_ms=0.1795 samples_ms=[0.244375, 0.156416, 0.137708, 0.1795, 0.18075] checksum=1176
EH_PERF Cleanup small gap median_ms=0.182375 samples_ms=[0.251959, 0.159208, 0.140208, 0.182375, 0.1835] checksum=1176
EH_PERF Cleanup empty total median_ms=0.990833 samples_ms=[0.990833, 1.001917, 1.115667, 0.971416, 0.983417] checksum=8390656
EH_PERF Cleanup empty gap median_ms=0.998417 samples_ms=[0.998417, 1.008, 1.032959, 0.976792, 0.988583] checksum=8390656
EH_PERF Cleanup few total median_ms=2.286459 samples_ms=[3.171542, 2.213125, 2.286459, 2.3015, 2.255917] checksum=8391268
EH_PERF Cleanup few gap median_ms=1.190708 samples_ms=[1.99525, 1.13275, 1.190708, 1.244291, 1.184166] checksum=8391268
EH_PERF Cleanup recent total median_ms=17.490708 samples_ms=[17.809125, 17.490708, 22.009917, 13.022292, 13.021709] checksum=151031808
EH_PERF Cleanup recent gap median_ms=2.028708 samples_ms=[2.028167, 2.029667, 2.028708, 2.029417, 2.028625] checksum=151031808
EH_PERF Cleanup activeOnly total median_ms=1.01025 samples_ms=[0.948791, 1.020375, 1.074041, 1.01025, 1.001458] checksum=151031808
EH_PERF Cleanup activeOnly gap median_ms=1.017209 samples_ms=[0.958791, 1.028833, 1.080625, 1.017209, 1.009334] checksum=151031808
EH_PERF Cleanup full total median_ms=115.577333 samples_ms=[144.750167, 110.615291, 94.093583, 118.026125, 115.577333] checksum=8390656
EH_PERF Cleanup full gap median_ms=11.589583 samples_ms=[11.136333, 11.503333, 11.589583, 12.437834, 11.651666] checksum=8390656
```

### 最终

```text
EH_PERF Cleanup small total median_ms=0.194959 samples_ms=[0.241333, 0.193625, 0.19475, 0.284542, 0.194959] checksum=1176
EH_PERF Cleanup small gap median_ms=0.198667 samples_ms=[0.245625, 0.196917, 0.198667, 0.288125, 0.19725] checksum=1176
EH_PERF Cleanup empty total median_ms=1.528958 samples_ms=[1.602792, 1.528958, 1.546875, 1.485208, 1.195042] checksum=8390656
EH_PERF Cleanup empty gap median_ms=1.087083 samples_ms=[1.083167, 1.024, 1.496666, 1.087083, 1.201666] checksum=8390656
EH_PERF Cleanup few total median_ms=2.643 samples_ms=[2.935708, 2.434625, 2.643, 2.448667, 2.729625] checksum=8391268
EH_PERF Cleanup few gap median_ms=1.37475 samples_ms=[1.837625, 1.369625, 1.37475, 1.372458, 1.674583] checksum=8391268
EH_PERF Cleanup recent total median_ms=11.150958 samples_ms=[9.607417, 11.71325, 9.344541, 12.282584, 11.150958] checksum=151031808
EH_PERF Cleanup recent gap median_ms=2.074166 samples_ms=[2.033792, 2.074166, 2.056375, 2.291042, 2.158708] checksum=151031808
EH_PERF Cleanup activeOnly total median_ms=1.295416 samples_ms=[0.943541, 1.002583, 1.677583, 1.570708, 1.295416] checksum=151031808
EH_PERF Cleanup activeOnly gap median_ms=1.306875 samples_ms=[0.950542, 1.013875, 1.686916, 1.580125, 1.306875] checksum=151031808
EH_PERF Cleanup full total median_ms=72.677375 samples_ms=[67.731709, 72.677375, 129.038667, 89.604, 70.618959] checksum=8390656
EH_PERF Cleanup full gap median_ms=13.85675 samples_ms=[11.372208, 11.923375, 16.408875, 13.85675, 14.632583] checksum=8390656
```

</details>

### 复测

采用最终版测试文件重新编译基线（夹具创建 GalleryMO 改用显式实体名，增加仅新分支运行的变更保护测试），连续单独运行两版 PerfCleanupTests 全类并启用 EH_PERF。181 两项、分支四项通过。大库空清理和稀疏两组仍超过十倍，小库和全新库分别比原版多约 0.033 和 0.027 ms，属未验证收益。密集清理最大间隔的方向发生变化，不宣称改善。

| 场景 | 181 (ms) | 修改后 (ms) | 倍数 | 共同校验值 |
| --- | ---: | ---: | ---: | ---: |
| 小库空扫 · 总时长 | 0.236 | 0.269 | 0.88× | 1176 |
| 小库空扫 · 最大间隔 | 0.239 | 0.273 | 0.88× | 1176 |
| 大库空扫 · 总时长 | 37.959 | 1.859 | 20.42× | 8390656 |
| 大库空扫 · 最大间隔 | 6.361 | 1.673 | 3.80× | 8390656 |
| 稀疏 32 条 · 总时长 | 43.333 | 2.604 | 16.64× | 8391268 |
| 稀疏 32 条 · 最大间隔 | 8.093 | 1.377 | 5.88× | 8391268 |
| 链接均新但有旧历史 · 总时长 | 93.800 | 9.908 | 9.47× | 151031808 |
| 链接均新但有旧历史 · 最大间隔 | 7.161 | 2.030 | 3.53× | 151031808 |
| 全库均新 · 总时长 | 1.043 | 1.071 | 0.97× | 151031808 |
| 全库均新 · 最大间隔 | 1.051 | 1.085 | 0.97× | 151031808 |
| 清理 4,096 条 · 总时长 | 184.747 | 83.630 | 2.21× | 8390656 |
| 清理 4,096 条 · 最大间隔 | 12.644 | 11.783 | 1.07× | 8390656 |

<details>
<summary>原始计时行（先基线，后修改）</summary>

```text
EH_PERF Cleanup small total median_ms=0.235958 samples_ms=[0.357417, 0.235958, 0.292, 0.233333, 0.205458] checksum=1176
EH_PERF Cleanup small gap median_ms=0.23875 samples_ms=[0.362125, 0.23875, 0.294292, 0.236709, 0.207959] checksum=1176
EH_PERF Cleanup empty total median_ms=37.9585 samples_ms=[36.284166, 36.747709, 38.020708, 37.9585, 48.756834] checksum=8390656
EH_PERF Cleanup empty gap median_ms=6.360875 samples_ms=[6.240834, 6.310542, 6.360875, 6.499708, 10.971209] checksum=8390656
EH_PERF Cleanup few total median_ms=43.333166 samples_ms=[40.291583, 44.195542, 42.216042, 43.333166, 44.624958] checksum=8391268
EH_PERF Cleanup few gap median_ms=8.093375 samples_ms=[8.093375, 7.839709, 7.818958, 8.547542, 8.885959] checksum=8391268
EH_PERF Cleanup recent total median_ms=93.799958 samples_ms=[86.32925, 93.799958, 99.933542, 114.319625, 90.062458] checksum=151031808
EH_PERF Cleanup recent gap median_ms=7.16075 samples_ms=[6.96975, 7.235666, 6.969, 12.1515, 7.16075] checksum=151031808
EH_PERF Cleanup activeOnly total median_ms=1.043417 samples_ms=[1.196334, 1.043417, 1.03325, 1.047916, 0.992584] checksum=151031808
EH_PERF Cleanup activeOnly gap median_ms=1.051334 samples_ms=[1.205875, 1.051334, 1.0405, 1.056208, 0.999666] checksum=151031808
EH_PERF Cleanup full total median_ms=184.747208 samples_ms=[174.478541, 191.548625, 184.747208, 194.477291, 173.447625] checksum=8390656
EH_PERF Cleanup full gap median_ms=12.64425 samples_ms=[12.393792, 13.6185, 14.091584, 12.64425, 12.16625] checksum=8390656

EH_PERF Cleanup small total median_ms=0.26925 samples_ms=[0.26925, 0.477666, 0.27275, 0.207083, 0.152208] checksum=1176
EH_PERF Cleanup small gap median_ms=0.272708 samples_ms=[0.272708, 0.481166, 0.27775, 0.209792, 0.154916] checksum=1176
EH_PERF Cleanup empty total median_ms=1.858541 samples_ms=[1.335291, 3.056417, 2.487542, 1.663208, 1.858541] checksum=8390656
EH_PERF Cleanup empty gap median_ms=1.673083 samples_ms=[1.088167, 2.30825, 2.091708, 1.673083, 1.312084] checksum=8390656
EH_PERF Cleanup few total median_ms=2.603792 samples_ms=[3.072291, 2.612167, 2.603792, 2.319458, 2.381584] checksum=8391268
EH_PERF Cleanup few gap median_ms=1.377292 samples_ms=[1.808583, 2.619458, 1.377292, 1.184417, 1.213834] checksum=8391268
EH_PERF Cleanup recent total median_ms=9.908292 samples_ms=[9.908292, 10.246125, 10.812667, 9.524875, 9.757209] checksum=151031808
EH_PERF Cleanup recent gap median_ms=2.029708 samples_ms=[2.026375, 2.255625, 2.029708, 1.460459, 2.218333] checksum=151031808
EH_PERF Cleanup activeOnly total median_ms=1.070583 samples_ms=[1.258291, 1.265833, 0.961125, 0.991458, 1.070583] checksum=151031808
EH_PERF Cleanup activeOnly gap median_ms=1.08525 samples_ms=[1.267042, 1.27325, 0.969708, 1.002375, 1.08525] checksum=151031808
EH_PERF Cleanup full total median_ms=83.630333 samples_ms=[85.711417, 74.756292, 76.285834, 104.020208, 83.630333] checksum=8390656
EH_PERF Cleanup full gap median_ms=11.783041 samples_ms=[11.783041, 11.585667, 11.501708, 16.745292, 12.978625] checksum=8390656
```
</details>

## 正确性与复现

iPhone 18 Pro 27.0、iPhone 17 Pro 26.5 模拟器分别运行四组测试，均 19 项通过，8 项计时默认跳过，无失败。覆盖重复行、孤立状态、四列分别和同时命中、非链接列保留、清理幂等、日期恰好等于阈值、未保存对象不被捎带提交。在 800 行清理的首批 willSave 内选两条未清理的数据模拟后续批次的并发写入，一条刷新预览而不改日期，一条更新打开日期，两条均保留；下一次仅保留近期项。此测试验证同一主上下文写入的保护，不是并发压力上限。

按 [README](README.md) 准备临时目录和构建，baseline 复制测试文件并注册，切勿复制新版生产代码或模型。

```bash
bash Docs/Performance/run.sh base measure PerfCleanupTests
bash Docs/Performance/run.sh new measure PerfCleanupTests
bash Docs/Performance/run.sh new test PerfCleanupTests PerfDatabaseTests PerfReadingTests PerfMigrationTests
```
