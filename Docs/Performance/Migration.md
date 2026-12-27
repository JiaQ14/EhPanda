# Model 8：让旧库也用上索引

EhPanda 3.0.0 (181)，基线 `6bd2285d`。验证入口：[PerfMigrationTests.swift](../../EhPandaTests/Tests/PerfMigrationTests.swift)。

## 原因与实现

按 `gid` 取一条和按 `lastOpenDate` 倒序取最近十条时，返回条数少并不意味着扫描量小。[原型实验](Index-prototype.md)发现，仅给 Model 7 的副本加索引不会区分版本哈希；已有 SQLite 能打开，但四个目标索引一个也没建。

保留 Model 1 至 7，新增并选用 Model 8。给 `GalleryMO`、`GalleryDetailMO`、`GalleryStateMO` 加 `versionHashModifier="indexes-v1"`，三者分别索引 `gid`，另索引 `GalleryMO.lastOpenDate`。四个索引均为单列、非唯一，不改变字段、去重规则或查询。新库直接建索引，旧库经 `CoreDataMigrator` 逐版升级，7→8 使用推断映射。

`requiresMigration` 只比对目标模型和存储元数据。实际迁移时才解析来源和路径；同版直接返回，拒绝降级。迁移器先做 WAL 检查点，再在独立临时目录中写目标库，全部步骤成功后通过 Core Data 替换原库。没有直接对生产 SQLite 执行 DDL。

## 正确性

- 对每个历史版本分别用动态实体描述写入合成库，再用 Core Data 复制同一个已卸载的库。一份升到 7（来源为 7 则保留），一份直接走完整链到 8。按实体比较所有字段和相同行的出现次数，不依赖对象 ID、返回顺序或 `gid` 唯一性。以 7 为参照，避免把 5→6 的 URL 转换等历史行为误判为新增损失。
- 覆盖四个实体、重复 `gid`、可空字段、非 UTF-8 二进制、URI、带小数的日期和超过 32 位的整数。核对 7、8 的哈希差异和宿主默认模型。新库及升级库均检查 `requiresMigration`，用关闭自动迁移的独立协调器重开两次。
- 只在合成库卸载后以 `SQLITE_OPEN_READONLY` 查询 `pragma_index_list` 和 `pragma_index_info`。升级前应为零，升级后首次重开前及两次重开后均应匹配四个目标列；复合、唯一或部分索引不能替代。物理表名是 Core Data 实现细节，存在索引也不保证查询计划使用它。
- 8→8 应成功且数据不变，8→7 和未知模型应抛错且原库可读；无效文件直接调用迁移应抛错且原始字节不变。读不到元数据时 `requiresMigration` 返回假，不代表文件完整。

## 复现与成本

将测试加入 `EhPandaTests`，按[运行说明](README.md)设置隔离环境。基线没有 Model 8，整个文件由 `#if !PERF_BASELINE` 保护。对照使用同一 Release 进程内的真实 Model 7 库，不用索引原型替代迁移。

```bash
bash Docs/Performance/run.sh new build
bash Docs/Performance/run.sh new test PerfMigrationTests
bash Docs/Performance/run.sh new measure PerfMigrationTests
```

`testBenchmark` 只在测试进程设置 `EH_PERF=1` 时运行。每轮新建临时库，三表各 10,000 行，每 1,000 个 ID 保存并重置，四分之一画廊日期为空。先读 7，迁移同一个库，再读 8。预热一轮，报告后五轮的中位数和原始样本，搜索 `EH_PERF Migration`。两侧均逐项核对结果、顺序、行数及 `checksum=12315780`。

| 指标 | 计量范围 |
| --- | --- |
| `migrate` | 一次真实 7→8 的 `migrateStore`，含路径解析、检查点、迁移、替换和清理；不含造数、外部版本判断及重开。 |
| `v7.disk`、`v8.disk` | 各自查询并卸载后，独立目录内主文件和残留附属文件的逻辑字节总数。不是分配块数或迁移峰值。 |
| `v7/v8.实体名` | 每表 200 次限一条的点查，160 次命中、40 次未命中，计整批毫秒。 |
| `v7/v8.recent10` | 100 次非空日期降序取十条，计整批毫秒。 |

## 收益与边界

2026-12-26 11:11 iPhone 18 Pro，iOS 27.0，Release arm64，旧库升级后实测。四个非计时用例通过，迁移基准通过。各次校验和均为 12315780。Model 7 和 8 采用相同的字段；Model 8 单独的版本标识确保旧库确实触发更新。

| 操作 | v7 毫秒 | v8 毫秒 | 加速 |
| --- | ---: | ---: | ---: |
| GalleryMO | 37.368 | 6.527 | 5.73× |
| GalleryDetailMO | 43.866 | 7.750 | 5.66× |
| GalleryStateMO | 33.791 | 6.306 | 5.36× |
| recent10 | 51.133 | 4.538 | 11.27× |

- 一次性迁移 44.289 ms（五轮 40.432–72.644 ms），不等于任意真实存储的升级时长。三表共 30,000 条的精简合成库，卸载后文件逻辑大小的中位数由 1,097,728 变为 1,572,864 字节，多 475,136 字节（464 KiB）。体积比例不能外推到带大载荷的数据库。
- [原型实验](Index-prototype.md)另测到写入成本上升约 9%。同一设置下批量写入优化后的 336 项测试为 4.825 ms，相比旧版未批处理 323.513 ms（首次实测，不把多次优化倍数相乘）。查询指标不含已注册对象查找、模型到 Swift 的转换或展示。兼容性检查只比对目标模型，原先按模型 1 开始依次加载；此次未单独计时。
- **回退边界：** 旧版程序无法读取升级后的库，禁止在日用真机、TestFlight 或有用户数据的模拟器上直接来回安装。代码回退不等于数据降级。跨版本发布前需确认升级前备份、真实云同步、设备磁盘余量以及中断恢复策略。

<details>
<summary>原始计时</summary>

```text
EH_PERF Migration rows=3x10000 checksum=12315780
EH_PERF Migration migrate median_ms=44.2889928817749 samples_ms=[41.468024253845215, 72.64399528503418, 40.431976318359375, 48.2640266418457, 44.2889928817749]
EH_PERF Migration v7.GalleryDetailMO median_ms=43.86591911315918 samples_ms=[44.52693462371826, 44.816017150878906, 42.82701015472412, 43.86591911315918, 42.1750545501709]
EH_PERF Migration v7.GalleryMO median_ms=37.368059158325195 samples_ms=[36.773085594177246, 38.71798515319824, 40.72403907775879, 36.808013916015625, 37.368059158325195]
EH_PERF Migration v7.GalleryStateMO median_ms=33.79106521606445 samples_ms=[32.95290470123291, 33.58900547027588, 33.79106521606445, 35.48991680145264, 35.560011863708496]
EH_PERF Migration v7.disk median_bytes=1097728.0 samples_bytes=[1097728.0, 1077248.0, 1101824.0, 1122304.0, 1093632.0]
EH_PERF Migration v7.recent10 median_ms=51.133036613464355 samples_ms=[52.15609073638916, 50.8190393447876, 51.96201801300049, 51.133036613464355, 50.4000186920166]
EH_PERF Migration v8.GalleryDetailMO median_ms=7.750034332275391 samples_ms=[7.750034332275391, 8.034944534301758, 7.117033004760742, 7.682919502258301, 7.75599479675293]
EH_PERF Migration v8.GalleryMO median_ms=6.527066230773926 samples_ms=[6.5239667892456055, 6.527066230773926, 6.312012672424316, 6.812930107116699, 7.076025009155273]
EH_PERF Migration v8.GalleryStateMO median_ms=6.305932998657227 samples_ms=[6.305932998657227, 6.249070167541504, 5.926966667175293, 6.653070449829102, 6.556987762451172]
EH_PERF Migration v8.disk median_bytes=1572864.0 samples_bytes=[1572864.0, 1556480.0, 1581056.0, 1601536.0, 1572864.0]
EH_PERF Migration v8.recent10 median_ms=4.53794002532959 samples_ms=[4.53794002532959, 4.557967185974121, 4.373073577880859, 4.555106163024902, 4.368066787719727]
```
</details>

索引增加写入和更新成本，迁移期间原库和临时目标库并存。大二进制载荷、空间不足、中断恢复和 CloudKit 同步需另测。重复 ID 或相同日期没有额外排序保证；测试验证数据保留，不承诺并列记录的首条不变。所有夹具仅用本地合成数据，不访问用户库或网络。
