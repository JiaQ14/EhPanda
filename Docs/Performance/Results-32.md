# 第三十二组：数据库准备遮罩按需创建恢复界面

## 为什么改这里

正常启动在主页和独立详情窗口都要等数据库就绪。旧 MigrationView 在准备阶段就创建 NavigationView、错误图标、占位错误文字、重建按钮与确认对话框的呈现逻辑，只把错误内容设成透明。成功后外层遮罩又会变透明，隐藏的导航容器并未主动移走。影响发生在每次启动，和是否真的需要迁移数据库无关。

- 本地候选 `4b1da475`：保留原底色、LoadingView、标题、默认状态动画以及场景层 0.5 秒线性透明度变化。只在错误非空时构造带原背景和确认操作的导航视图，状态切换用透明度过渡。不改变 TCA 的迁移、恢复、设置、授权、清理动作，不提前显示未初始化的书架，也不延后失败警告。发生错误的场景仍要在那一刻支付导航容器的创建开销。失败到重试时界面被移走而非继续透明驻留。
- 不是 [第 15 组](Results-15.md) 探针直接套用。当时启动细分有正常路径的估计收益，但没有验证失败界面。该次方案切换整棵树，本次保留准备中的背景和进度树。需要单独报告恢复语义、显示时间和最大回调间隔，不把测量标记至迁移界面出现的加速写成整个启动倍数。
- 181 为 `6bd2285d`，改前产品 `1c309a6b`。经 git diff 对照，二者的 MigrationView 相同。新测试添加在 [PerfMigrationTests.swift](../../EhPandaTests/Tests/PerfMigrationTests.swift)，模拟器专用，和仅供新版本的 Model 8 迁移用例分开。测试以相同代码分别构建旧版和候选版本。

## 启动与失败回归

在真实 UIWindow 里挂载生产 MigrationView，使用和两个 SceneRoot 相同的 windowSize、stack 样式、外层动画，黑底作为准备完成后露出的界面。隔离的无副作用 Store 处理路由与模拟状态，不调用实际 dropDatabase、迁移与账户服务。先浅色准备，再深色准备，转浅色后模拟损坏，打开、撤销并再开确认，模拟重新准备、再次失败、第三次打开确认、再次准备到成功。每次校验原生 UIAlertController 已呈现、警告内容匹配、只有一个破坏性按钮且标题正确，收回后控制器消失。**通过发送路由和状态动作驱动，不是手指点按、也不调用破坏性按钮闭包**；多窗口双实例、真实损坏库交互、横屏及真机动画时序未覆盖。

- Xcode 27.3 Release，四台专用模拟器，181 各 1 个遮罩测试通过。候选各 14 项，12 通过、2 个 opt-in 计时跳过、无失败，共 48 通过。包括 Model 8 各旧版本迁移比对、未知/损坏输入保护、启动译词一致性、隐私状态和登录导航。初次临时基线没有注册此文件，出现 0 tests；补入四行测试引用并同步 PerfShelfTests 中等待场景的助手后确认非零执行。
- 两次的初始浅色文字、重试文字、错误区域外框均吻合。手机加载文字 (136,457,130,15)，平板 (307,578,130,15)，灰度采样每点 1 像素。深色文字纵向位置单独断言。试跑时 iPad 26.5 用整个进度组件定位，旋转中的低对比度线条使中点偏 4.5 pt，旧版自身未通过 4 pt 限制。正式改为排除中间 37 列单测文字，误差限制收紧到 2 pt，不靠放大容差。
- 从浅色白底（255）到黑底（0），发出完成动作约 200 ms 后，旧版采样 214–220，候选 170；约 800 ms 都为 0。中间样本确认存在淡出，不代表过渡曲线完全一致。截图使用 drawHierarchy(afterScreenUpdates: true)，不能当作显示帧时间。完整数据见文末。

## 独立进程对照

没用 XCTest 启动路径（它跳过真实准备），也未启用 EH_PHASES/EH_LOADING 的细分注入。用 [启动测量脚本](Launch/build.rb) 对两个提交分别 git archive、注入相同最小探针，隔离 iPhone 18 Pro 27.0，Release，未登录、仅“继续阅读”、无联网和图片。小库 64 历史 / 48 阅读 / 0 译词，大库 16,384 / 4,096 / 16,384。进程启动时间包含系统准备；磁盘缓存可热。显示机会是书架、场景、设置就绪后第二次 CADisplayLink 回调，不等于淡出结束，也不是操作响应时间。

[本轮 64 次样本](Launch/Results-32.csv)，按 ABBA 顺序每区组、每种规模先 1 次预热，再取 7 次。每版每种规模合并 14 条正式数据，表格为各指标的中位数，分段先按每进程算差值。单位毫秒，峰值为 MiB；差值＝候选减改前，负值为变小。两版均未使用测试宿主，同一套探针，计时无并行构建。

| 指标 | 小库改前 | 小库候选 | 差值 | 大库改前 | 大库候选 | 差值 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 进程 → App 标记 | 1335.80 | 1328.19 | -7.61 | 1335.05 | 1327.84 | -7.21 |
| App → 开始准备数据库 | 170.54 | 126.70 | -43.83 | 170.93 | 126.56 | -44.38 |
| 读库及阅读就绪 | 11.29 | 11.15 | -0.15 | 20.10 | 19.22 | -0.88 |
| 阅读就绪 → 书架 | 157.79 | 174.77 | 16.99 | 158.09 | 176.44 | 18.35 |
| 书架 → 设置 | 56.42 | 62.19 | 5.78 | 56.86 | 62.57 | 5.72 |
| 进程 → 书架 | 1675.03 | 1640.69 | -34.35 | 1686.54 | 1650.18 | -36.36 |
| App → 两项就绪 | 396.10 | 374.75 | -21.35 | 405.73 | 385.08 | -20.65 |
| App → 显示机会 | 437.46 | 412.16 | -25.30 | 451.08 | 426.18 | -24.90 |
| 进程 → 显示机会 | 1773.05 | 1741.14 | -31.92 | 1786.82 | 1757.11 | -29.71 |
| 进程 → 首次显示回调 | 1507.16 | 1454.37 | -52.79 | 1506.25 | 1456.07 | -50.18 |
| 最大回调间隔 | 201.00 | 266.69 | 65.69 | 187.23 | 205.56 | 18.33 |
| 最大间隔起点相对 App | 229.67 | 128.16 | -101.51 | 240.21 | 201.21 | -39.00 |
| 最大间隔终点相对 App | 419.83 | 395.38 | -24.45 | 428.02 | 404.82 | -23.20 |
| 峰值 MiB | 310.85 | 307.28 | -3.57 | 324.63 | 320.88 | -3.75 |

| 顺序 | 提交 | 小库显示 | App 后 | 最大间隔 | 峰值 MiB | 大库显示 | App 后 | 最大间隔 | 峰值 MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1c309a6b | 1773.17 | 436.84 | 245.11 | 310.83 | 1784.74 | 450.10 | 188.38 | 324.63 |
| 2 | 4b1da475 | 1740.63 | 410.90 | 267.98 | 307.27 | 1753.16 | 426.33 | 261.19 | 320.78 |
| 3 | 4b1da475 | 1741.64 | 414.29 | 265.24 | 307.30 | 1758.90 | 425.46 | 202.96 | 321.00 |
| 4 | 1c309a6b | 1769.55 | 443.42 | 193.62 | 310.86 | 1788.91 | 452.05 | 187.07 | 324.58 |

## 结论：保留回归，撤回候选

- 进程至显示机会，小/大库相对本轮前均仅约 **1.02×**。App 标记之前也少 7–8 ms，不能归功于 MigrationView。更可信的是标记后快约 25 ms（1.06×），峰值少 3.6–3.8 MiB。进入数据库准备提前约 44 ms，但阅读就绪到书架反而多 17–18 ms，设置再多近 6 ms，符合系统导航等首次构建被移到后段的现象。没有证据表明数据库本身因此变快。
- 代价是最大回调间隔，小库 201 → 267 ms，大库 187 → 206 ms。小库改前两区组本身波动较大，但两次候选均比两次对照长。候选更早收到第一次回调，因此有些连续工作会落在更长的同一回调区间，不能把差额当作等量增加的 CPU 时间。两版各 28/28 次最大间隔都跨过书架出现，改前 24/28、候选 25/28 次还跨过设置就绪。是否实际丢帧要靠真机复测。
- 与第 15 组方向一致。没有解决最长连续区间前，不为这约 25 ms 交换更长的回调空档和恢复 UI 的额外状态切换。工作树将 MigrationView 恢复为原实现，保留合成回归和独立提交供复查，未把候选计作已交付成果。此前 181 直接启动结果见第 15 组，不混算跨时段倍数；本次只对 181 做同夹具功能核对。下一轮应看首页首次创建卡片、预览与菜单时的主线程负担。

## 复现

基线在隔离临时目录中只同步 Perf*Tests.swift、测试注册；此处 PerfMigrationOverlayTests 在 181 也必须被发现且执行 1 项。按 [README](README.md) 依次指定四台专用模拟器。启动探针另指定专用 Startup 模拟器，不要在日常模拟器上运行。

```bash
bash Docs/Performance/run.sh base test PerfMigrationOverlayTests
bash Docs/Performance/run.sh new test PerfMigrationOverlayTests PerfMigrationTests PerfAppEnvTests SceneRegressionTests LoginNavigationTests
export PERF_SIM=9559B26A-11E5-452D-B6EE-5B4AB52E0148
ruby Docs/Performance/Launch/build.rb 1c309a6b
ruby Docs/Performance/Launch/build.rb 4b1da475
for revision in 1c309a6b 4b1da475 4b1da475 1c309a6b
do
    ruby Docs/Performance/Launch/run.rb "$revision" 7
done
ruby Docs/Performance/Launch/summary.rb Docs/Performance/Launch/Results-32.csv
```

## 遮罩样本

以下坐标为屏幕点。每台设备解读相同：safe 是安全区，loading 含转动标志，label 与 retry 仅统计左右文字区域，recovery 是失败界面中间范围的非背景外框，fading/finished 是背景灰度。

### 181 · iPhone 18 Pro 27.0

```text
safe=(0.0, 62.0, 402.0, 778.0) loading=(136.0, 428.0, 130.0, 44.0) label=(136.0, 457.0, 130.0, 15.0) ink=749 bg=255
recovery=(122.0, 383.0, 158.0, 131.0) ink=2905
dialog=PlatformAlertController attempt=0
dialog=PlatformAlertController attempt=1
retry=(136.0, 457.0, 130.0, 15.0)
dialog=PlatformAlertController attempt=2
retry=(136.0, 457.0, 130.0, 15.0)
fading=220 finished=0
```

### 181 · iPad mini A17 Pro 26.5

```text
safe=(0.0, 32.0, 744.0, 1081.0) loading=(307.0, 549.0, 130.0, 44.0) label=(307.0, 578.0, 130.0, 15.0) ink=783 bg=255
recovery=(293.0, 504.0, 159.0, 130.0) ink=2929
dialog=PlatformAlertController attempt=0
dialog=PlatformAlertController attempt=1
retry=(307.0, 578.0, 130.0, 15.0)
dialog=PlatformAlertController attempt=2
retry=(307.0, 578.0, 130.0, 15.0)
fading=214 finished=0
```

### 181 · iPhone 17 Pro 26.5

```text
safe=(0.0, 62.0, 402.0, 778.0) loading=(136.0, 428.0, 130.0, 44.0) label=(136.0, 457.0, 130.0, 15.0) ink=750 bg=255
recovery=(122.0, 383.0, 158.0, 130.0) ink=2901
dialog=PlatformAlertController attempt=0
dialog=PlatformAlertController attempt=1
retry=(136.0, 457.0, 130.0, 15.0)
dialog=PlatformAlertController attempt=2
retry=(136.0, 457.0, 130.0, 15.0)
fading=214 finished=0
```

### 181 · iPad mini A17 Pro 27.0

```text
safe=(0.0, 32.0, 744.0, 1081.0) loading=(307.0, 549.0, 130.0, 44.0) label=(307.0, 578.0, 130.0, 15.0) ink=777 bg=255
recovery=(293.0, 504.0, 159.0, 131.0) ink=2933
dialog=PlatformAlertController attempt=0
dialog=PlatformAlertController attempt=1
retry=(307.0, 578.0, 130.0, 15.0)
dialog=PlatformAlertController attempt=2
retry=(307.0, 578.0, 130.0, 15.0)
fading=214 finished=0
```

### 候选 · iPhone 18 Pro 27.0

```text
safe=(0.0, 62.0, 402.0, 778.0) loading=(136.0, 428.0, 130.0, 44.0) label=(136.0, 457.0, 130.0, 15.0) ink=749 bg=255
recovery=(122.0, 383.0, 158.0, 131.0) ink=2905
dialog=PlatformAlertController attempt=0
dialog=PlatformAlertController attempt=1
retry=(136.0, 457.0, 130.0, 15.0)
dialog=PlatformAlertController attempt=2
retry=(136.0, 457.0, 130.0, 15.0)
fading=170 finished=0
```

### 候选 · iPad mini A17 Pro 26.5

```text
safe=(0.0, 32.0, 744.0, 1081.0) loading=(307.0, 549.0, 130.0, 44.0) label=(307.0, 578.0, 130.0, 15.0) ink=783 bg=255
recovery=(293.0, 504.0, 159.0, 130.0) ink=2929
dialog=PlatformAlertController attempt=0
dialog=PlatformAlertController attempt=1
retry=(307.0, 578.0, 130.0, 15.0)
dialog=PlatformAlertController attempt=2
retry=(307.0, 578.0, 130.0, 15.0)
fading=170 finished=0
```

### 候选 · iPhone 17 Pro 26.5

```text
safe=(0.0, 62.0, 402.0, 778.0) loading=(136.0, 428.0, 130.0, 44.0) label=(136.0, 457.0, 130.0, 15.0) ink=750 bg=255
recovery=(122.0, 383.0, 158.0, 130.0) ink=2901
dialog=PlatformAlertController attempt=0
dialog=PlatformAlertController attempt=1
retry=(136.0, 457.0, 130.0, 15.0)
dialog=PlatformAlertController attempt=2
retry=(136.0, 457.0, 130.0, 15.0)
fading=170 finished=0
```

### 候选 · iPad mini A17 Pro 27.0

```text
safe=(0.0, 32.0, 744.0, 1081.0) loading=(307.0, 549.0, 130.0, 44.0) label=(307.0, 578.0, 130.0, 15.0) ink=777 bg=255
recovery=(293.0, 504.0, 159.0, 131.0) ink=2933
dialog=PlatformAlertController attempt=0
dialog=PlatformAlertController attempt=1
retry=(307.0, 578.0, 130.0, 15.0)
dialog=PlatformAlertController attempt=2
retry=(307.0, 578.0, 130.0, 15.0)
fading=170 finished=0
```
