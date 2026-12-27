# 47 · 182 分组预览和真机验证

2026-12-27，18 小时实验结束后的追加交付。基线仍为 `6bd2285d`，本轮从 `be280ce9` 继续。第 1–46 组保留原实验结果，不是 182 的重测。保留原本机开发签名，未将签名设置、测试容器、私人数据或设备标识纳入版本控制。

## 书库顶部的分组条

- 以前每次构造按钮都会过滤完整书库，再按所属组分桶，随后在各组中找自定义封面。按钮实际只需要总数和最多两本书。现在只遍历一次，用组 ID 定位计数和小数组；全部、未分组也同步更新。取到自定义封面以后仍计数。封面在末尾也能选中，已移出本组、未完成或不存在则回退到原顺序前两本。
- [分组预览](../../EhPanda/View/Cache/LibraryGroups.swift)与首页置顶分组复用同一个计数和选封面逻辑，首页上限仍为四本。完整分组浏览、排序和筛选不变。没有常驻缓存或失效协议。
- 代价：时间仍为 O(书目数 + 分组数)，每本需字典查询；新增自选封面对照表。临时引用从保留全部合格书目变为每组最多两本和计数，另计全部与未分组。小库绝对节省不足 0.1 ms（两台真机），不等于肉眼可见的整页提速，也未测内存峰值。

## 局部计时

下表是同一个 Release XCTest 宿主内，按旧代码重建的分桶、选封面与新实现对照。单位为每次生成全部按钮数据的中位毫秒，含两边相同的摘要计算，不含 SwiftUI 渲染、磁盘和图片解码。并非整机启动或跨版本完整安装对照。

| 环境（CSV 标记） | 输入条数 | 旧 | 新 | 旧 / 新 |
| --- | ---: | ---: | ---: | ---: |
| iPhone 18 Pro 真机 27.4 (ph) | 256 | 0.0804 | 0.0552 | 1.46× |
| iPhone 18 Pro 真机 27.4 (ph) | 4096 | 2.1292 | 0.6277 | 3.39× |
| iPad mini A20 Pro 真机 27.3.1 (pd) | 256 | 0.0664 | 0.0319 | 2.08× |
| iPad mini A20 Pro 真机 27.3.1 (pd) | 4096 | 0.9558 | 0.4432 | 2.16× |
| iPhone 18 Pro 模拟器 27.0 (phone27) | 256 | 0.1347 | 0.0499 | 2.70× |
| iPhone 18 Pro 模拟器 27.0 (phone27) | 4096 | 1.9584 | 0.6648 | 2.95× |
| iPad mini A17 Pro 模拟器 26.5 (pad26) | 256 | 0.1743 | 0.0511 | 3.41× |
| iPad mini A17 Pro 模拟器 26.5 (pad26) | 4096 | 2.6623 | 0.7009 | 3.80× |

[原始计时](Results-47.csv) · [用例](../../EhPandaTests/Tests/PerfLibraryTests.swift)。12 组，每 13 条有一条未分组，每 7 条一条暂停，部分组自定义靠后的封面。每组规模预校验一次，随后 8 轮交替先后，各轮 256 条重复 24 次、4096 条重复 6 次。摘要和次数逐轮校验，另有逐组比较实际封面与顺序的功能测试。不是独立进程样本；模拟器与本机其他任务会争用资源，真机热状态、频率未锁定。只在同一设备内部比较。

## 定向回归

Xcode 27.3，Release、ENABLE_TESTABILITY=YES，合成数据。计时各单独通过一次，不计入本表。

| 环境 | 通过 / 执行 | 失败 |
| --- | ---: | --- |
| iPhone 18 Pro 真机 27.4 | 22 / 24 | 书库、根页标题，31 处断言 |
| iPad mini A20 Pro 真机 27.3.1 | 25 / 25 | 无，含窄窗切换 |
| iPhone 18 Pro 模拟器 27.0 | 21 / 23 | 同两项，33 处断言 |
| iPad mini A17 Pro 模拟器 26.5 | 24 / 24 | 无，含窄窗切换 |

共同覆盖组封面与排序、筛选、模型迁移与异常保留、网格增量更新、数据库批写与未保存状态、标签匹配、阅读图片像素与旋转、旧分组迁移和标题。模拟器额外检查阅读复用与单双页切换；真机额外检查书库汇总与时间边界、双页配对、暂停和网络策略。不是全量测试。真机定向用例在独立数据上执行，不对用户库跑写入基准。

两个未通过的原有用例：`ReadingLibraryTests/testLibraryTitleFollowsScrolling` 和 `WaterfallLayoutTests/testRootTitlesAfterScrollingAndSwitchingTabs`。iPhone 真机切换至分组后显示 108 pt 栏高、17 pt 字号，预期 160 / 34；部分根页初始已为小标题，上滑仍为 108 pt。没有修改断言。[原版同类失败](Results-40.md)仅在模拟器对照，不能据此排除真机回归。下一步应以真实手势核对冷启动、切换分组、滚动后返回、系统搜索状态和初始偏移。不要仅为通过测试而强改导航栏高度。

## 复查

按 [README](README.md) 准备隔离的 PERF_ROOT、PERF_SIM 和包依赖。最后一条离线复算第 40–47 组，不重新计时。

```sh
bash Docs/Performance/run.sh new build
bash Docs/Performance/run.sh new test PerfLibraryTests/testLibraryGroupStripPreservesMembershipOrderAndCoverFallbacks PerfLibraryTests/testPinnedPreviewCountsAllAndFindsChosenCoverOutsidePrefix
bash Docs/Performance/run.sh new measure PerfLibraryTests/testGroupStripBenchmark
ruby Docs/Performance/verify.rb
```

**升级边界**：181 → 182 包含 Model 7 → 8。本轮仅在获准的两台设备上、停用进程并在本机单独备份数据库及可用的阅读、分组记录后升级。未复制下载图片，不是完整设备备份。数据库副本通过完整性、外键及 JSON 语法检查，不代表已经做过真实恢复演练。不要直接以 181 覆盖已迁移的数据库。

## 真机升级复核

应用代码 `7085be63`，与测试宿主分开构建。确认 Release 包内只有分享扩展、无 XCTest 插件，主包和扩展使用原本机签名。两台均覆盖安装、查到 3.0.0 (182)、启动并复查进程仍在，阅读与原有分组记录文件存在。

在本机私有临时目录核对升级前后 SQLite 和 WAL 副本，未将设备数据作为基准样本。两台升级后副本的 `integrity_check` 均为 ok、`foreign_key_check` 无返回；按 [迁移测试](../../EhPandaTests/Tests/PerfMigrationTests.swift) 的列级查询确认目标四个非唯一索引。按三张业务表分别以 gid 分组比较每组行数，旧库各组都在且数量一致，应用环境记录数未减少。不记录个人条目、行数或文件路径。该检查没有逐字段验证内容、逐页校验下载图片，也不替代真实手势测试。
