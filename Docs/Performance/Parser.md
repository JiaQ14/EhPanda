# 画廊列表解析

范围：EhPanda 3.0.0 (181)，基线 `6bd2285d`，入口 `Parser.parseGalleries(doc:)`。

## 原因与改动

列表的五种显示模式共用缩略图面板解析。原来每个 `div` 都调用一次
`at_css("img")`。Kanna 5.3.0 会把 CSS 转成 XPath，再创建查询上下文。
即使没有图片也要付出这笔开销。面板还会反复提取同一节点的文本，
对每个带非空 `onclick` 的日期候选新建 `DateFormatter`，并在所有模式下查找上传者。

- 每个面板只执行一次 `.//div/descendant::img[1]`。它取每个 `div` 的第一张后代图片，
  不是取整个面板的第一张图，也不是遍历所有图片。保留 `data-src` 优先、种子图标过滤和最后一个有效封面胜出的规则。
- 每个 `div` 只读取一次文本。只有 Extended 从面板查询上传者；
  Minimal、Minimal+ 和 Compact 仍从行内的 `glhide` 读取，Thumbnail 不返回上传者。
- 每次列表解析共用一个局部日期格式器，沿用原格式、GMT 和 `en_US_POSIX`。
  不跨请求共享可变状态，也不缓存页面或解析结果。

## 收益与成本

用本地 Kanna 和隔离编译的列表解析代码，在 `EhPandaTests/Resources/Parser/List` 的
21 个 HTML 样本中统计了 2,050 个面板。按节点数和调用点计算：

| 操作 | 基线 | 改动后 |
| --- | ---: | ---: |
| 面板封面查询 | 30,730 次 CSS 查询 | 2,050 次 XPath 查询 |
| 非 Extended 面板内无用的上传者查询 | 19,865 | 0 |
| 发布日期格式器创建 | 4,300 | 21 |

仍需扫描面板并解析每个候选日期。批量 XPath 的临时结果随单个面板的候选图片数增长，
格式器随列表解析结束释放。表中是操作次数，不是耗时或加速比；模拟器数据见[对照结果](Results-01.md)。

## 复现

1. 将 `EhPandaTests/Tests/PerfParserTests.swift` 加入 `EhPandaTests` 的编译源。
   基线和改动版使用同一测试文件、资源、设备与构建配置，测试不依赖新 API。
2. 在测试进程设置环境变量 `EH_PERF=1`，单独运行
   `EhPandaTests/PerfParserTests/testBenchmark`。默认跳过，不设耗时阈值。
3. 每轮包含 FrontPage 五种模式、Toplists Compact 和本地合成的 100 条 Extended，
   共 650 条。先构造 Kanna 文档并预热一轮，再计时 7 轮，取中位数。
   计时仅覆盖列表解析，不含文件读取、HTML 建树和校验。
4. 比较两版 `EH_PERF Parser` 输出的 `galleries` 和 `checksum`，一致后再比较
   `median_ms`。校验值按顺序包含画廊 ID、页数、发布时间、封面和上传者。

## 正确性与风险

嵌套的 `div` 可能指向同一张图片。XPath 合并重复节点，但按文档顺序返回；
外层的第一张图不会晚于内层的第一张图，重复赋值也不改变最终封面。
不能简化为 `.//img`，否则可能错误采用同一个 `div` 内的第二张图。

隔离对照基线时逐字段比较了全部 2,050 条结果，包含标签内容与颜色，结果一致。
不能仅比较 `Gallery ==`，该方法只比较 ID。常规回归运行 `ListParserTests` 和
`PerfParserTests`，覆盖嵌套图片、延迟加载、种子图标、无效行跳过、日期复用、
上传者与弃权标记、无模式选择器时回退到 Compact，以及空列表的 IP 封禁错误。
