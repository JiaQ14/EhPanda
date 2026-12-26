# 第三十三组：首次书架挂载究竟花在哪里

[第 32 组](Results-32.md) 所有最长 CADisplayLink 回调间隔都跨过继续阅读横条出现。单凭先后关系不能证明是横条造成。这里在同一份独立启动二进制中隔离两笔开销：菜单与预览修饰器，以及屏外卡片。只改临时模拟器归档的测量分支，不从主工程移除操作。

## 设计

- 产品取自本地 `7969f232`（与 `1c309a6b` 产品相同，已撤回上组候选）。[临时探针](Launch/shelf.rb) 只在 EH_SHELF=1 构建。隔离的 iPhone 18 Pro / iOS 27.0 模拟器、Release。沿用 [启动夹具](Launch/Probe.swift)：未登录、只展示继续阅读、无外部请求和图片，12 本 120 页合成书名均短，顺序固定。小库 64 条历史、48 条进度、无译词；大库 16,384 条历史、4,096 条进度、16,384 条译词。每组重新造库，文件缓存可以是热的。
- eager 是保留功能的对照，HStack 和标准菜单。plain **只作诊断**，仍有 12 本卡片和按钮，进入修饰器中没有配置的分支，不挂预览、菜单和分享弹窗修饰器，手机标准模式无需拖放。不能拿它当成保留功能的优化。lazy 只将这一条 HStack 替换成 LazyHStack，保持菜单、原始 12 本、点击与全部入口，未做额外定高；测试屏外卡片延后构造的收益上限之一。这些操作通过启动环境选取，控制分支与计数器在三种模式都存在。
- uniqueCards 是直到退出前窗口期进入过 ShelfBook.body 的不同 ID 数；initialCards 截止书架和设置就绪后的第二个显示回调。cardBodies 为累计求值，menuBodies 只统计配置非空的标准菜单分支（非菜单实际打开），previewStores 统计预览创建 DetailReducer.Store 的次数。run.rb 逐次校验顺序、进度、译词、模式、卡片计数及预览未实例化。没有计入手势操作与真实图片 I/O。读表切勿混淆代码求值、实际绘制次数与用户可见帧。
- [96 条进程样本](Launch/Results-33.csv)：三种配置各两组，正序再反序，每组每规模预热 1 次、正式 7 次。下表每格合并 14 条正式记录，逐进程计算时间差再取中位。单位毫秒，内存为 MiB，计数为次。该探针没有用于 181，不能将不同组间的绝对时长相减后归因。181 与最新生产版本已有对照见 [第 30 组](Results-30.md)，其下载启动场景与本组不同。

## 结果

| 指标 | 小库原样 | 去菜单实验 | 懒加载实验 | 大库原样 | 去菜单实验 | 懒加载实验 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 进程 → App 标记 | 1297.38 | 1294.89 | 1300.95 | 1300.95 | 1297.11 | 1302.36 |
| 阅读就绪 → 书架 | 156.07 | 153.51 | 151.30 | 157.26 | 154.13 | 151.83 |
| 书架 → 设置 | 56.09 | 55.95 | 54.83 | 56.64 | 55.98 | 55.24 |
| 进程 → 书架 | 1635.16 | 1631.46 | 1632.89 | 1645.91 | 1640.11 | 1645.43 |
| App → 两项就绪 | 392.92 | 389.63 | 386.13 | 403.78 | 399.63 | 396.92 |
| App → 显示机会 | 432.95 | 433.20 | 421.55 | 445.49 | 440.18 | 431.30 |
| 进程 → 显示机会 | 1729.68 | 1730.75 | 1724.62 | 1750.01 | 1738.03 | 1734.63 |
| 最大回调间隔 | 211.84 | 236.60 | 207.72 | 186.77 | 181.32 | 176.09 |
| 峰值 MiB | 310.80 | 310.20 | 306.81 | 324.44 | 323.78 | 320.73 |
| 显示时已求值书数 | 12.00 | 12.00 | 4.00 | 12.00 | 12.00 | 4.00 |
| 全程已求值书数 | 12.00 | 12.00 | 4.00 | 12.00 | 12.00 | 4.00 |
| 卡片 body 次数 | 60.00 | 61.00 | 20.00 | 53.50 | 59.00 | 21.00 |
| 标准菜单分支次数 | 108.00 | 0.00 | 36.00 | 108.00 | 0.00 | 36.00 |
| 预览 Store 创建数 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 | 0.00 |

| 顺序 | 方案 | 小库显示 | App 后 | 最大间隔 | 峰值 MiB | 大库显示 | App 后 | 最大间隔 | 峰值 MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | eager | 1736.21 | 434.76 | 242.07 | 310.80 | 1736.91 | 439.06 | 186.50 | 324.27 |
| 2 | plain | 1730.47 | 431.42 | 240.57 | 310.17 | 1736.12 | 442.53 | 180.41 | 323.69 |
| 3 | lazy | 1727.08 | 421.51 | 234.02 | 306.84 | 1731.31 | 431.97 | 177.20 | 320.77 |
| 4 | lazy | 1723.06 | 423.18 | 175.00 | 306.80 | 1739.27 | 431.27 | 175.80 | 320.70 |
| 5 | plain | 1731.22 | 434.82 | 236.43 | 310.25 | 1741.43 | 435.61 | 181.67 | 323.95 |
| 6 | eager | 1721.45 | 432.29 | 187.04 | 310.75 | 1759.18 | 447.32 | 188.01 | 324.48 |

- **不移除、不延迟菜单可用性**。12 本时会进入标准菜单分支 108 次（中位数），但三种状态下没有一次新建预览 Store。绕开菜单后小库 App 标记后耗时约多 0.25 ms、大库少 5.31 ms，方向并不一致。减少昂贵 Store 初始化的优化已在之前完成。菜单分支次数并不说明应用为每本书打开过九次预览。
- **只做需要的卡片值得继续验证**。lazy 在 28 条正式记录中，显示和退出观测点均只需 4 本，不是砍掉其余 8 本。App 标记至显示机会小库少 11.40 ms、大库少 14.19 ms，峰值约少 4.0 / 3.7 MiB；进程开始至显示机会只从 1,730 / 1,750 ms 变为 1,725 / 1,735 ms。大库最长间隔两轮都减小，但小库各组波动很大。三组各 28/28 例最大间隔仍覆盖书架出现，25/28 例也覆盖设置就绪。屏外卡片不足以解释主要阻塞。不能把求值数量少三分之二说成整个界面快三倍。
- 风险：滚动时创建后续卡片和解码、视图与预览的生存期改变。LazyHStack 的横条高度还可能受首本书影响，尤其第一本只有一行、末尾标题两行或阅读页码在大字号下换行。真实项目中一条最多 12 本，付出这些代价前必须证明额外收益。此处没有在生产目录改成 LazyHStack。

## 高度与滚动

新增 `PerfShelfTests.testHomeShelfFitsLastTitleAndKeepsScrollExtent`。在带有标准菜单的真实 HomeShelf 和外层垂直 ScrollView/LazyVStack 上放 12 本，前 11 本标题一个字母、最后一本 12,345 页和两行标题。单独测量第一本与末本的理想高度，确保夹具有差异。在普通与辅助字号下分别测最近下载、继续阅读。通过真实横向 UIScrollView 编程定位到末端再返回，检查能到达、横向内容宽度和横条高度不跳、第一屏和末屏都能容下最长标签。与手指速度、吸附轨迹及滚动帧率不同，也没有使用网络图片。

原实现重建 ddnew 后，iPhone 27.0 和 iPad 26.5 各 11 通过、2 个计时跳过、0 失败，包括同路径封面替换、去重、预览重新打开和上一组迁移遮罩。单位 pt：

```text
# iPhone 18 Pro 27.0
EH_PERF ShelfExtent section=resume size=large width=1524.0 height=226.0 first=206.0 last=226.0
EH_PERF ShelfExtent section=resume size=accessibility2 width=1524.0 height=309.0 first=241.0 last=309.0
EH_PERF ShelfExtent section=downloads size=large width=1524.0 height=204.66666666666666 first=184.66666666666666 last=204.66666666666666
EH_PERF ShelfExtent section=downloads size=accessibility2 width=1524.0 height=238.66666666666666 first=202.66666666666666 last=238.66666666666666
# iPad mini A17 Pro 26.5
EH_PERF ShelfExtent section=resume size=large width=1524.0 height=226.0 first=206.0 last=226.0
EH_PERF ShelfExtent section=resume size=accessibility2 width=1524.0 height=309.0 first=241.0 last=309.0
EH_PERF ShelfExtent section=downloads size=large width=1524.0 height=204.5 first=184.5 last=204.5
EH_PERF ShelfExtent section=downloads size=accessibility2 width=1524.0 height=238.5 first=202.5 last=238.5
```

## 复现

先按 [README](README.md) 设定隔离 PERF_ROOT，选择一台专用宿主模拟器跑功能回归，再切换启动专用设备。不同时构建和计时。以下结果不涉及私人书库、签名和真机。

```bash
bash Docs/Performance/run.sh new test PerfShelfTests PerfMigrationOverlayTests ReadingLibraryTests/testHomeShelfDeduplicatesBeforeLimitingAndKeepsOrder
export PERF_SIM=9559B26A-11E5-452D-B6EE-5B4AB52E0148
EH_SHELF=1 ruby Docs/Performance/Launch/build.rb 7969f232
for row in eager plain lazy lazy plain eager
do
    EH_SHELF=1 EH_ROW="$row" ruby Docs/Performance/Launch/run.rb 7969f232 7
done
ruby Docs/Performance/Launch/summary.rb Docs/Performance/Launch/Results-33.csv
```

所有 12 份已归档的启动 CSV 均通过 summary.rb 校验。首屏实验保留同一层分支和计数，故不能以实际正式包测量看待。横条回归另用 `git archive 7969f232` 的临时项目，复制更新后的 PerfShelfTests.swift，仅替换 HomeShelves.swift 中 HomeShelf 的一个 HStack 为 LazyHStack，不注入启动探针。在独立 DerivedData 下按相同 Release 配置构建，仅运行新增的高度测试。

## 结论

**不采用直接替换。** 独立临时 LazyHStack 构建在两台设备各有 8 次高度断言失败，横条始终取第一本的高度而非最长标签需要的高度。普通字号少 20 pt，辅助字号继续阅读少 68 pt、最近下载少 36 pt。滚到最后也没有足够空间。现版保留原 HStack 和所有操作。下一步可在不改变标题与进度换行的前提下只延后重型封面部分，且要把后续滑动与额外布局开销一起算进去。以下是未采用版本的观测。

    # iPhone 18 Pro 27.0
    EH_PERF ShelfExtent section=resume size=large width=1524.0 height=206.0 first=206.0 last=226.0
    EH_PERF ShelfExtent section=resume size=accessibility2 width=1524.0 height=241.0 first=241.0 last=309.0
    EH_PERF ShelfExtent section=downloads size=large width=1524.0 height=184.66666666666666 first=184.66666666666666 last=204.66666666666666
    EH_PERF ShelfExtent section=downloads size=accessibility2 width=1524.0 height=202.66666666666666 first=202.66666666666666 last=238.66666666666666
    # iPad mini A17 Pro 26.5
    EH_PERF ShelfExtent section=resume size=large width=1524.0 height=206.0 first=206.0 last=226.0
    EH_PERF ShelfExtent section=resume size=accessibility2 width=1524.0 height=241.0 first=241.0 last=309.0
    EH_PERF ShelfExtent section=downloads size=large width=1524.0 height=184.5 first=184.5 last=204.5
    EH_PERF ShelfExtent section=downloads size=accessibility2 width=1524.0 height=202.5 first=202.5 last=238.5
