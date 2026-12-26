# EhPanda 181 性能实验

- 基线：`6bd2285d`（3.0.0 Beta 5 / 181）。仅在本地 `codex/performance-181` 工作，不改 main，不提交个人签名。
- 北京时间 2026-12-26 10:37 开始，2026-12-27 04:37 截止。最后 37 分钟预留给汇总、风险与复现。
- 目标：保留功能，争取关键路径 10 倍。以同场景「旧中位耗时 / 新中位耗时」报告。不能把重复热缓存、单次命中、减少操作次数或局部加速当成整个应用的倍数。冷启动、界面、数据库、计算分别列示；未测、负收益、主动放弃的方案也记录。
- 环境：Xcode 27.3 (27C47)，专用 iPhone 18 Pro / iOS 27.0 模拟器，Release `-O`、`ENABLE_TESTABILITY=YES`。手工生成的记录和仓库内固定的 HTML；不采集真实个人书库、账户和网络内容。计时和后台重编译分开。必要时在 26.5、iPad 再跑交互回归。
- 审查门槛：真实生产调用路径，前后同样输入和可核对的输出；解释成本移到哪里、额外内存、失效和回退条件；定向用例后集成回归。实验性改动未通过前不作为已交付结果。

## 工作记录与交接

1. 10:37–10:41 建分支，核实仅原有签名差异。从 git archive 建独立基线；准备 Release XCTest 和隔离模拟器。六项并行检查：数据库请求、标签、网格、书库筛选、下载、解析。主线程负责首屏、对照测试、数据库索引验证及整合。
2. 首轮排查：书库每次生成展示字典即对每本书发起目录和封面校验；同一批还会重复读取配置和重新筛选。计划改为按需校验并量化首屏和滚动的代价。Model 7 三个 gid 无显式索引，先测真实旧库升级和读写差异，不直接修改历史模型。
3. 10:47–10:53 [第一组数据](Results-01.md)：混合数据库写入 56.88×，书库 500 本首行 1.76–3.84×。下载完整清单仅 1.05×。7 组计时和 19 项定向功能回归通过。按模块看每组表内链接，含原理、成本、失效和正确性边界。
4. 10:54–10:58 [第二组数据](Results-02.md)：首页候选选择约 11.7×，大词库配置减少约 26.54 ms；完整列表和缺失补齐需改进。[索引原型](Index-prototype.md)测得：新库四项生效，旧库仅改索引时没有任何一项生效。该组仅实验，不计入生产加速。
5. 10:57–11:03 最新 Release 全量：295 项中通过 281，跳过 12（10 项计时、2 项 iPad），失败 2 项共 31 处断言。原版 6bd2285d 在相同 iOS 27.0 (24A5380i) 模拟器单独重跑相同两项，也失败（26 处断言）：ReadingLibraryTests/testLibraryTitleFollowsScrolling、WaterfallLayoutTests/testRootTitlesAfterScrollingAndSwitchingTabs。出现首屏标题已缩至 17 pt、栏高 108 pt，无法继续收缩；并非新用例失败，但不能据此排除时序回归。保留原断言，比较 26.5、iPad 及更多轮次。另有系统 UIHostingController 的 _UIReparentingView 警告。
6. 接续：验证并改进详情列表可见行/分页、继续阅读回退、Model 8 升级和首次启动兼容性。测首页、缓存恢复、启动首个可交互画面；评估阅读器翻页/预加载、长列表滚动、进度写入。多窗口及大标题/筛选/收藏刷新行为必须保留。

### 本机工作目录（不提交产物）

专用模拟器 `EhPanda Perf 181`。构建暂存于 `/private/tmp/EhPerf181.mb7BNSWe`（base、ddbase、ddnew、Packages）。测试只对隔离模拟器操作。接续前检查分支、git status、时间和正在运行的任务，读取本文件末尾及各模块记录。不要并发启动两组计时。

### 复现

所有命令从项目根目录执行。使用独立模拟器，已有项目依赖和插件应在构建前完成校验。首轮从 6bd2285d 的归档构造 base，只复制测试并注册；不要把优化后的 App 源码、模型、签名或完整项目文件覆盖到旧版。基线把 PERF_BASELINE 传给编译器，生产代码没有该分支。后续增加新的测试文件时也应同步测试注册。已有工作目录可直接使用最后一组命令。

```bash
export PERF_ROOT="$(mktemp -d /private/tmp/EhPerf181.XXXXXXXX)"
export PERF_SIM="$(xcrun simctl create 'EhPanda Perf 181' com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-0)"
xcrun simctl boot "$PERF_SIM"
mkdir "$PERF_ROOT/base"
git archive 6bd2285d | tar -xf - -C "$PERF_ROOT/base"
cp EhPandaTests/Tests/Perf*Tests.swift "$PERF_ROOT/base/EhPandaTests/Tests/"
git diff -U0 6bd2285d HEAD -- EhPanda.xcodeproj/project.pbxproj | awk '/^@@ / {hunk=$0; next} !hunk {print; next} /^\+.*Perf[A-Za-z0-9]+Tests\.swift/ {if (hunk != "sent") print hunk; hunk="sent"; print}' | git -C "$PERF_ROOT/base" apply --unidiff-zero -
xcodebuild -resolvePackageDependencies -project EhPanda.xcodeproj -scheme EhPanda -clonedSourcePackagesDirPath "$PERF_ROOT/Packages"
```

首次实验本机使用已有依赖目录的 APFS 副本，模拟器 `4D43C45C-B9A5-4D9A-AB17-9FA31B51EBA3`。每个构建目录只用一个 SDK。按需替换类名；test 不传类名跑全部宿主测试，measure 必须指定类名；测试进程不设置 EH_PERF 时会跳过耗时基准。

```bash
export PERF_ROOT=/private/tmp/EhPerf181.mb7BNSWe
export PERF_SIM=4D43C45C-B9A5-4D9A-AB17-9FA31B51EBA3
bash Docs/Performance/run.sh base build
bash Docs/Performance/run.sh new build
bash Docs/Performance/run.sh base measure PerfShelfTests PerfGridTests
bash Docs/Performance/run.sh new measure PerfShelfTests PerfGridTests
bash Docs/Performance/run.sh new test
```
