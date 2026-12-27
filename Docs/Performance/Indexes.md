# Core Data 查询索引实验

EhPanda 3.0.0 (181)，基线 `6bd2285d`。**仅测试原型，未上线。** 不修改 Model 7、迁移器、工程或用户数据库。

## 原因与方案

`DatabaseClient` 在内存未命中时会按 `gid == %@` 查单条记录，搜索页调用 `fetchHistoryGalleries(fetchLimit: 10)` 取最近打开的画廊。Model 7 没有对应的显式索引。限制返回条数并不限制扫描量，尤其是未命中的 ID 和需要排序的历史记录。

`PerfIndexesTests` 从宿主包读取固定的 `Model.momd/Model 7`。仅在模型副本上，为 `GalleryMO`、`GalleryStateMO`、`GalleryDetailMO` 的 `gid` 和 `GalleryMO.lastOpenDate` 分别添加单列、非唯一的 `NSFetchIndexDescription`（`.binary`）。在绑定协调器前一次性设置每个实体的索引数组。保留重复 ID、可空日期和原查询语义，不添加缓存。

## 复现与计时

1. 将 `EhPandaTests/Tests/PerfIndexesTests.swift` 加入 `EhPandaTests` 目标。基线和当前分支使用相同代码，不依赖新增生产 API。先运行该测试类，默认只检查重复 ID、日期清空、删除、排序截断、新库索引和旧库重开。
2. 在隔离测试设备的 Release 测试进程设 `EH_PERF=1`，单独运行 `EhPandaTests/PerfIndexesTests/testBenchmark`。同一测试内对比三组，轮换顺序，预热一轮后各取五轮。查找 `EH_PERF Indexes` 的 `median_ms`、`samples_ms` 和状态行。
3. 每组每轮在独立 UUID 临时目录中新建 SQLite，使用私有队列上下文。每表 10,000 行，共 30,000 行，三个实体共享相同的 ID 范围。关闭协调器后重开，结束时清理目录及附属文件。不使用共享容器、CloudKit 或网络。

| 组别 | 建库模型 → 重开模型 | 用途 |
| --- | --- | --- |
| `original` | 原版 → 原版 | 无索引对照 |
| `indexed` | 原型 → 原型 | 新库索引的读写代价 |
| `oldToIndexed` | 原版 → 原型 | 旧库首次切换，预置写入不计入原型成绩 |

- `insert`：构造对象、赋值，每 1,000 个 ID 保存并重置一次，共十批。初始每四条画廊有一条日期为空。`updateDates`：预取 500 条后计时修改日期和一次保存，不含预取。
- `open`：仅计已有库的 `addPersistentStore`，不计模型加载、元数据和 schema 检查、查询或清理。文件页可能已热，不等同冷启动。
- 三个实体各执行 200 次 `gid == %@`、`fetchLimit = 1` 查询（160 命中、40 未命中）。`recent10` 执行 100 次非空日期降序、限 10 条的查询。计时包括构造请求、执行和读取 ID，不含应用内已注册对象扫描、实体转换、图片及 UI。各指标均报告整批毫秒。
- 每轮逐项核对查询结果、顺序、每表行数、500 条更新及成功重开时的 `checksum=12315780`。不以耗时阈值判断正确性。

## 旧库与收益判读

与 `PersistenceController` 一致，关闭自动迁移和自动推断映射。分别记录实体哈希是否相同（`hashes_equal`）、元数据兼容性（`compatible`）、实际能否打开（`opened`）。若元数据不兼容且 Core Data 拒绝版本哈希，记录错误码，不把失败当成零毫秒。其他错误使测试失败。

仅对已卸载的临时库用 `SQLITE_OPEN_READONLY` 查询 `sqlite_master` 和 `pragma_index_info`，核对表名与索引首列。`before`、`after` 是四个目标列的覆盖数，`columns` 是重开后实际覆盖的列。新建对照应为 0，新建原型应为 4。旧库即使可打开，也要看到 `installed_all=true` 才能说明四列都有索引；存在索引不保证查询计划使用它。SQLite 物理命名是实现细节，仅用于实验。

本地 macOS 简化三实体合成模型的小样本检查中，旧库可打开、哈希相同，但覆盖数仍为 0；这不是 iOS Model 7 的结论。模拟器数据见[对照结果](Index-prototype.md)。 分指标计算 `original / indexed` 和 `original / oldToIndexed` 的中位数比值；没有旧库实测依据时，不将新库收益外推给已有用户、无限制历史读取或整机体验。

## 接入门槛

1. 先权衡点查和最近记录的收益与插入、更新、删除维护索引的成本。补测磁盘、WAL、首次迁移耗时和空间峰值。重复 ID 的无排序首条、相同日期的边界顺序可能改变，需用含冲突的合成数据验证调用方。
2. 保留发布过的 Model 7。若需重建旧库，另建版本并验证模型兼容性可区分。`CoreDataMigrator` 按首个兼容版本识别来源；仅加索引若哈希不变，可能误判版本或反复迁移。先验证明确的版本哈希区分、版本枚举与迁移链、映射及二次启动幂等性，不能只切换当前模型。
3. 使用 Core Data 支持的迁移路径在临时目标库建索引，核对数据和索引后再替换，失败保留可恢复的原库。覆盖早期版本升级、WAL、磁盘不足、中断恢复、回退和 CloudKit 元数据及同步。不得直接对生产 SQLite 执行 DDL，也不得用删库重建兜底。收益或迁移安全性未证实前保留现状。
