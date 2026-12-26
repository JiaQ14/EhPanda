# 第四十组：四台隔离模拟器的完整 Release 回归

**三台全量运行没有失败；iPhone 18 Pro / 27.0 有两项标题用例失败，不能说回归全绿。** 这组不改生产和测试，也不把跑测试花的时间计入性能收益。目标是检查前 39 组优化整合在一起后，对已有功能及新加的正确性约束有什么影响。

## 全量矩阵

分支 `e89a391a`，Xcode 27.3，arm64 Release，允许测试，单进程串行，未打开 `EH_PERF` 或 `EH_INDEX_RESTART`。复用最后一次 build-for-testing，按表顺序跑 test-without-building。手机 27.0 为[上轮末尾](Results-39.md)那次，未重复计入。总时间取 XCTest 最后一行括号里的秒数，不含编译、安装与报告导出。

| 设备和系统 | 系统构建 | 用例 | 通过 | 跳过 | 失败用例 | 失败断言 | 秒 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| iPhone 18 Pro 27.0 | 24A5380i | 392 | 343 | 47 | 2 | 22 | 255.287 |
| iPhone 17 Pro 26.5 | 23F77 | 392 | 345 | 47 | 0 | 0 | 261.089 |
| iPad mini (A17 Pro) 26.5 | 23F77 | 392 | 345 | 47 | 0 | 0 | 271.543 |
| iPad mini (A17 Pro) 27.0 | 24A5380i | 392 | 345 | 47 | 0 | 0 | 269.194 |

- 从四份 xcresult 的 Test Case 节点按标识对齐、去重检查，与 XCTest 终端汇总交叉验证。[逐项矩阵](Results-40.csv)中四台都有同样的 392 个用例。合计 1,568 个用例实例，1,378 通过、188 跳过、2 失败、0 意外错误。不是 1,378 个不同用例，也不是 22 个失败用例。
- 341 项在四台都通过，其中 85 项是以 Perf 开头的功能或一致性测试。包括旧模型迁移与异常库保护、损坏索引与断点、同名封面替换、书架的辅助字号高度、原图与裁剪、阅读面板、菜单等。45 项专用测试在四台均跳过，计时、压力与冷重启需分开运行。另四项为设备限定，两项只在 iPad 运行（原生标签栏、缩窄窗口），两项只在 iPhone 运行（搜索位置、全部页面复用），各自在适用的两台都通过。其余两项仅在手机 27.0 失败。
- 特别检查了 `testLibraryResizingOnIPad`：两台平板均通过。此项将宿主宽度缩至 406 pt 并设置 compact，覆盖瀑布流、封面、详情，滚动 70 pt 后检查首张位置、标题缩小和后续稳定性。它用代码驱动滚动和特征切换，不是真实悬浮窗口拖动和手指惯性。
- 新旧版本之间对 ReadingLibraryTests 的修改为单书订阅测试换 mock 并核对 gid，WaterfallLayoutTests 的修改为清理已删除的两个下载状态字段。此处涉及的标题、焦点及缩窄窗口断言与等待时间没有变。书库标题对应源码在新版本比基线多一行，不能按两个文件的相同行号盲比。

## 手机 27.0 重现与对照

全量结束后，在同一台 iPhone 18 Pro / 27.0 上再单独运行书库与根页标题两项，按旧、新、新、旧顺序；再分别单跑一次历史上失败过的详情样式搜索焦点。基线为原版 `6bd2285d` 的 Release 测试宿主。各次启动独立 XCTest 进程，模拟器连续使用，不把这几轮重复运行合入上面全量的通过数。

| 次序 | 版本 | 用例数 | 书库标题失败断言 | 根页标题失败断言 | 通过用例 | 秒 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| titles1 | 6bd2285d | 2 | 23 | 10 | 0 | 50.296 |
| titles2 | e89a391a | 2 | 16 | 10 | 0 | 50.289 |
| titles3 | e89a391a | 2 | 21 | 10 | 0 | 50.454 |
| titles4 | 6bd2285d | 2 | 23 | 10 | 0 | 50.420 |
| focus1 | 6bd2285d | 1 | 不涉及 | 不涉及 | 1 | 10.746 |
| focus2 | e89a391a | 1 | 不涉及 | 不涉及 | 1 | 10.791 |

[失败原文和源码行号](Results-40-failures.csv)：full 22 条（书库 14、根页 8），titles1–4 共 123 条。已去掉绝对路径。按测试名、对齐后的行号、完整消息（含实测值和模式）去重，基线与分支各得到相同的 30 种组合。说明本组观察到的失败表现也能在原版复现，**不能推出失败概率相同、都是测试问题、或线上完全没有回归**。

- 书库在部分模式中初始即为 17 pt 小标题、108 pt 栏，设置 10 / 20 / 10 pt 偏移后标题仍在约 73.67 pt，随后也没有可缩小的空间；下拉后检到 34 pt 标题，筛选行相差 52 pt。另有切换到分组后栏高 108 而期望 160 的情况。根页用例同样检测到初始字体不大于 24 pt，滚动后栏高仍为 108。保留真实异常和原断言，不通过额外延时或忽略某版本来换绿。
- 此前出现的 `testDetailListSearchPreservesItemGeometry` 焦点问题本组四台全量及单独基线、分支均通过。之前也出现过 26.5 书库小幅移动失败，不能凭本轮通过宣称已消失。下一步应在真机和模拟器的真实应用入口记录初始 inset、可见标题、是否获得键盘焦点及首帧视图顺序，与测试的 UIHostingController 和 setContentOffset 方式分开比较。
- 本组没执行每个单独开关下的压力测试，尤其不覆盖[第 39 组](Results-39.md)的竖排超时。运行中没有部署真机，也没有更改签名、处理真实书库或验证线上账号。

## 复现

按 [README](README.md#复现) 配好两套产物、PERF_ROOT 及 PERF_SIM。每台各执行一次全量；定向检查仅在手机 27.0，切换 PERF_SIM 后执行。若要核对原始测试树，对终端输出的每个结果包运行 `xcrun xcresulttool get test-results tests --path <结果包路径>`，读取 nodeType 为 Test Case 的 nodeIdentifier、result 和 Failure Message 子节点。不要按包含 Failed 的用例名判断失败。

```bash
bash Docs/Performance/run.sh new test
for rev in base new new base; do
    bash Docs/Performance/run.sh "$rev" test ReadingLibraryTests/testLibraryTitleFollowsScrolling WaterfallLayoutTests/testRootTitlesAfterScrollingAndSwitchingTabs
done
for rev in base new; do
    bash Docs/Performance/run.sh "$rev" test WaterfallLayoutTests/testDetailListSearchPreservesItemGeometry
done
```

本组手机 27.0 标题复现命令返回 65，按次核查日志后继续；不同轮次的断言数可以变化。矩阵可单独用 CSV 阅读，统计时排除标题行，每列分别计算 Passed / Skipped / Failed。
