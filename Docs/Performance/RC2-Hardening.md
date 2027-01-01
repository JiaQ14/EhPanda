# RC2 后的稳定性和效率回归

窗口：2027-01-01 23:49 至 2027-01-02 07:49（北京时间）。基线 `7f0bf2ac`，本地分支 `codex/rc2-hardening-189`。只用合成数据、隔离模拟器和本地依赖。不要提交已有的签名改动。各项测量只代表文中标出的代码路径。

## 01 · 视觉搜索候选打分，23:57

- 现象：对书库原名、短标题和译名打分时，每个标题 × 每条 OCR 查询都重复做 Unicode 折叠、生成相邻字符对与集合交集。
- 改动：查询在单次候选遍历前预处理；每个标题只折叠一次，直接命中不构建字符对，其他情况在多条查询间共享；只计交集大小。完全匹配时无需继续处理别名。保留原包含匹配、Dice 分数、阈值与并列规则。
- 代价：查询的归一化文本和字符对在本次遍历结束前驻留内存（实际至多三条）；不跨请求缓存 OCR 或用户数据。
- 性能：专用 iPhone 18 Pro / iOS 27 模拟器，Release，1,000 本合成书，原名含中日文、英文及编号，带独立别名，三条查询。仅计 `candidates`，一轮预热后五轮毫秒数。旧版 59.509 / 59.079 / 59.166 / 58.985 / 59.228，新版 20.842 / 20.409 / 20.334 / 20.163 / 20.188。中位数 59.166 → 20.334 ms（2.91×，约省 66%）。不含 Vision、解析、网络和 UI。
- 验证：先将新增测试单独跑在旧实现上，2/2 通过；新实现 AppIntentsTests 46 通过、0 失败、1 跳过（模拟器不支持 Vision feature print）。断言混合语言、全角和重音、包含、空值、别名及排序。测试不以耗时作为通过条件。xcresult 时间 23:52:50 / 23:55:34。

## 本机复查

使用同一份模拟器构建缓存，串行执行；替换测试选择器可复用。iPad mini 27 专用模拟器 `AD6558D7-8434-4455-B574-9F04863B279C`，iPhone 26.5 `45BDADF1-17C5-4F1F-A0EA-0F6935054E38`，iPad mini 26.5 `FF9C2A58-0CF6-496B-AC51-C1C3F1594EC0`。

```sh
xcodebuild -project EhPanda.xcodeproj -scheme EhPanda -configuration Release -destination 'platform=iOS Simulator,id=4D43C45C-B9A5-4D9A-AB17-9FA31B51EBA3' -derivedDataPath /private/tmp/EhPanda-RC2.cpGIykPd/dd -disableAutomaticPackageResolution -skipPackageUpdates -skipMacroValidation -parallel-testing-enabled NO ENABLE_TESTABILITY=YES ONLY_ACTIVE_ARCH=YES -only-testing:EhPandaTests/AppIntentsTests test
```

## 待核对

1. 视觉搜索：请求途中切站、关授权、进出无痕、取消后的结果投递；同图并发查询和缓存失效。检查 Vision 索引重建与退出竞态、封面候选预算及缓存内页复用。
2. 回看近期修复：搜索和导航、阅读器生命周期、下载队列、书库刷新和 iPad 紧凑布局。以可复现问题为准。
3. 最终多模块回归、差异审查和明确仍需真机验证的范围。
