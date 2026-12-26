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
6. 11:03–11:06 使用同一修改版 4fff0302 的 Release 产物：iPhone 17 Pro 26.5 上上述 2 项均通过；iPad mini (A17 Pro) 26.5 上上述 2 项和 testLibraryResizingOnIPad、testIPadNativeTabPlacementAndSidebarCatalog 共 4 项均通过。27.0 与 26.5 行为不同，不能假定另一台设备也会通过。
7. 11:06–11:12 [Model 8](Migration.md) 已独立提交 dd40fa81。实际模拟器逐版本迁移、物理索引、异常保护及耗时核验通过。**不在有个人数据的设备运行此分支；升级后无法直接用生产版打开旧测试容器。** 不把本分支回退覆盖到同一个日用库。新库和旧库的时间、磁盘占用及风险分开记录。
8. 11:12–11:19 [第三组](Results-03.md) 详情列表首屏 726 → 125 ms，补齐 64 个缺失 ID 后的首页候选选择仍有约 10×；完整继续阅读列表慢 2–6%，需改进。iPad mini 27 的 4 项布局、4 项迁移、2 项书库正确性均通过（另跳过 2 项计时）。iPhone 27.0 详情搜索 3 个用例独立运行时 2 项通过，首项 testDetailListSearchPreservesItemGeometry 无法取得搜索框焦点；基线同序重跑同一用例也在 641、642、644、647、656 行失败。全套第一轮时该项通过，不能因此放宽断言。

9. 11:19–11:21 iPhone 17 Pro 26.5 新版扩大回归 13 项：10 通过（迁移 4、书库 2、根标签页标题 1、详情列表搜索 3），跳过计时 2；testLibraryTitleFollowsScrolling 的分组小幅滚动在 1053 行三次断言失败，之前单独跑两项标题通过。因此不能简单归因于 27.0。iPhone 27.0 单独补跑 5 项搜索有 4 通过，仍是上述焦点用例失败。未改动原有任何断言。

10. 11:22–11:41 [第四组](Results-04.md) 下载清单改用同目录相对文件状态查询；索引无变化不重新写；页 URL 仅按需创建并限制数量。300/2048 页有变动的刷新加阅读器快照分别 22.15× / 32.29×，仅重复快照 2.77× / 3.76×，部分清单补齐 7.56×。只测本地元数据，不含图片像素或首屏呈现。26.5、27.0 两台 iPhone 模拟器的合成库都通过手工修改、索引丢失和换目录回归。[原理及取舍](Downloads.md)。

11. 11:47–12:06 [第五组](Results-05.md) 实际带多语言标签的瀑布流 180 本，首屏 75–80 → 35–37 ms（两次对照 2.15–2.16×），图片标签估高 9.05–9.93×；详情列表 7 次位移 0.98–1.05×，尚无可靠收益。标签文本和图片共用一次 Markdown 解析，测宽按字体有界复用；[机制与风险](Tags.md)。iPhone 模拟器 26.5、27.0 定向功能各 42 通过、3 项性能测试跳过。脚本另跑两项性能对照，复测顺序相反。

12. 12:12–12:29 [第六组](Results-06.md) 完整继续阅读列表的回退已消除，16,384 条内存记录三次对照 2.45–3.96×。3,072 本 SQLite 取首页 12 本 10.32–11.40×，同时读取全部返回标签时 6.47–7.06×；完整列表连标签 1.57–1.71×。按标量时间排序、还原批内下标、延迟数据库快照标签解码；[原理及代价](Reading.md)。iPhone 26.5 / 27.0 模拟器各 57 项通过、9 个计时默认跳过；逆序另测 5 个计时，详情列表 7 次位移 0.95×，继续关注。

13. 12:37–12:58 [第七组](Results-07.md) 进度投影与阅读元数据并行，按缺失 ID 和历史量决定是否分批查日期，合并尚未开始的完整快照，读操作仍排在此前写入后。32,768 历史 / 2,048 进度缺 1 条时准备时间约 3.32–5.11×；32 次连续书签切换到重新读取 9.11–11.20×，同步提交段反而增加约 0.31–1.32 ms，单次写入没有明确收益。负载波动显著，含初版反例及所有中位数。[改动与成本](Reading.md)。26.5 / 27.0 各 65 项通过、11 项计时跳过，无失败。非冷启动结论。

14. 13:02–13:22 [第八组](Results-08.md) 搜索页最近 10 条数据库查询 9.96–14.70×；4,096 条非预解码历史返回约 5.4–5.6×，累计混合匹配约 3.1×，读完所有标签 0.97–1.04×。384 行查询到首个可见单元格 1.17–2.11×，未计外部图片。[按模式解码、差异比较和刷新隔离](Database.md)。iPhone 27.0 / 26.5 各 118 项通过、13 项计时默认跳过；加测原 ID 不变时切换语言和模式的单元格，两版系统均通过。

15. 13:27–13:48 [第九组](Results-09.md) 逐页清单仅在下载中免去 JSON 键排序，保留每页原子替换。300 页累计编码加写入 1.09–1.25×，2,048 页尾段 1.12–1.39×，带链接中段 0.99–1.16×，总写入字节数未减。进度发布改排小键，1,024 本有订阅时三组 3.97–4.66×，无整库观察者跳过排序。仅为本地处理收益。[机制、代价与后续限制](Downloads.md)。iPhone 26.5、27.0 各 59 通过、5 项计时跳过；另跑含中断补页与独立操作订阅的 5 项模拟器验证都通过。

16. 13:52–14:15 [第十组](Results-10.md) 同一快照、列宽和内容字号复用估高，按新快照和宽度失效，[说明](Grid.md)。384 项只切换头部占位 6 次从 304–314 ms 到 0.74–0.81 ms，不是用户操作或跨快照收益。带预览配置的详情列表首屏累计 3.78–4.75×，12 次深跳反而 0.80–0.96×；撤回未奏效的标签和侧滑简化。27.0 定向 58 通过、9 跳过，26.5 同 ID 语言更新首次 1 项失败，单独及同组复测通过，留待追查。

17. 14:17–14:41 [第十一组](Results-11.md) 复现原版和上轮同 ID 语言更新丢失，改用内容快照并跳过相同内容的重复映射，[说明](Grid.md)。两系统手机与平板重复 80 次通过，手机各 61 通过、10 跳过。2,048 项仅切换加载状态 16 次同步更新累计 23.75–27.88×；菜单列表深跳仍慢于基线。

18. 14:42–15:06 [第十二组](Results-12.md) 阅读器原图缓存命中时避免整张图转 PNG 再解码，保留大幅缩图等旧路径。实际 Kingfisher 请求到回调 2.84–7.22×，包含写盘 1.69–2.62×；仅已解码原图处理与绘制 10.95–26.91×，直接字节无明确收益。两系统手机、平板各 41 通过、2 跳过。记录了像素偏差、回退条件、两轮进程峰值。

### 本机工作目录（不提交产物）

专用模拟器 `EhPanda Perf 181`。构建暂存于 `/private/tmp/EhPerf181.mb7BNSWe`（base、ddbase、ddnew、Packages）。测试只对隔离模拟器操作。接续前检查分支、git status、时间和正在运行的任务，读取本文件末尾及各模块记录。不要并发启动两组计时。

| 隔离设备 | PERF_SIM |
| --- | --- |
| iPhone 18 Pro 27.0 | 4D43C45C-B9A5-4D9A-AB17-9FA31B51EBA3 |
| iPhone 17 Pro 26.5 | 45BDADF1-17C5-4F1F-A0EA-0F6935054E38 |
| iPad mini A17 Pro 26.5 | FF9C2A58-0CF6-496B-AC51-C1C3F1594EC0 |
| iPad mini A17 Pro 27.0 | AD6558D7-8434-4455-B574-9F04863B279C |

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

首次实验本机使用已有依赖目录的 APFS 副本，模拟器 `4D43C45C-B9A5-4D9A-AB17-9FA31B51EBA3`。每个构建目录只用一个 SDK。按需替换类名；test 不传类名跑全部宿主测试，measure 必须指定类名；测试进程不设置 EH_PERF 时会跳过耗时基准。11:07 起 ddnew 只编译 arm64，脚本选择最近的测试产物。为复用本机 ddnew 的依赖构建产物，可在 new build 的 xcodebuild 参数中保持 ONLY_ACTIVE_ARCH=YES ARCHS=arm64。ddbase 仍是双架构，原始生产代码未动。两个构建不要同时进行。

```bash
export PERF_ROOT=/private/tmp/EhPerf181.mb7BNSWe
export PERF_SIM=4D43C45C-B9A5-4D9A-AB17-9FA31B51EBA3
bash Docs/Performance/run.sh base build
bash Docs/Performance/run.sh new build
bash Docs/Performance/run.sh base measure PerfShelfTests PerfGridTests
bash Docs/Performance/run.sh new measure PerfShelfTests PerfGridTests
bash Docs/Performance/run.sh new test
```

## 接续优先级

1. 优先建立第 4 项冷启动独立基准，检查延迟和峰值内存。第十一组已解决同 ID 更新；第十二组已测实际像素解码和原图缓存，后续可查连续翻页的异步写回、阅读器初次挂载与首图显示。
2. 带菜单详情列表 12 次深跳出现负收益，检查 DetailRow、预览标识和 List 复用成本，保留功能。脚本 new measure PerfTagsTests 也会重跑视图；不要假定 renderRevision 相同即译文相同。可先推进第 4 项独立冷启动。低干扰时复测第七组的准备和提交开销，尤其进度全部齐全场景，禁止与构建或其他测量并行。
3. 第九组已测逐页清单和整库进度发布。下一步可测真实图片像素解码、书库整库索引启动读取/写入，或大量下载更新时 SwiftUI 后续消费。阅读器和详情目前也订阅整库，阅读器收到每本书的进度后都要验证当前目录；若改按 ID 通知，务必保留手动刷新、替换文件检测和订阅时的初始快照。不要跳过逐页持久化或仅凭 ID/相等性抑制内容更新。
4. 冷启动需独立进程与合成离线夹具，宿主 XCTest 的 AppUtil.isTesting 会跳过实际启动。优先量启动到正确首屏、UI 滚动的慢帧、峰值内存，分离磁盘冷/热和网络。审查 AppDelegateReducer 的清理、首页多路请求、SettingReducer 完整环境解码，未经测量不把它们计入收益。
5. 多窗口、标题、菜单预览、侧滑、登录和无痕必须保留。验证上述 iOS 27.0 布局和焦点差异。最终跑 26.5/27.0 完整回归和基准重测，记录实际全部结果。用户未要求远端推送、部署、发布或处理个人数据。只在独立本地分支提交，严禁把 project.pbxproj 的原有 4 组签名差异带入提交。
