# v36：全面修复其他科技树奖励不到账/重启丢失

## 交付

- APK：[Haunt-offline-v36.apk（从 GitHub Releases 下载）](https://github.com/weirankezhi/laoyouxifuhuo-geleitedexiaowu/releases/latest/download/Haunt-offline-v36.apk)
- 大小：88,356,893 字节
- SHA-256：`45FADCDECDA421946E8BE0C0AE12BA55726EBDD46AE6A017C3D39C39BC779734`
- 内嵌 `assets/data/lua/offline.lua`：138,714 字节，SHA-256 `5bdbe3345853a211321f846fff137e5ec6735982cba58c3638cd5c45e827df44`，与源文件一致。
- ZIP 校验及 apksigner v1/v2/v3 全部通过；旧 v5～v35 保留，v35 未修改。

## 审计结果：其他科技同样存在奖励链缺口

对照原版 `Technology.datas`、`Global.ContinueAll`、`PlayerInfoModel` 和离线服旧 `5132`：

1. v34 及更早：所有科技解锁只扣科技点、存 `technologies[id]=1`，`7650` 把 `unlock_trigger_type/value` 写死为 0/0。客户端只有 `unlock_trigger_type` 等于科技 `Class` 时才应用奖励，所以除了天赋点，其他奖励也没有即时到账。
2. 服务端只改了科技点，没有把员工数、仓库容量、训练上限、房间数或宠物奖励写回 `record`。
3. 即使写回 record，旧 `buildAccountInfo` 登录时仍返回新建账户的默认字段，不返回 `record` 里的奖励后数值，因此重启后同样丢失。
4. `Class=20` 的新宠物解锁没有加入 `record.pets`，只发完成状态无法持久化宠物。
5. `Class=17/18` 是训练器械功能开关，没有单独数值奖励，但需要完成状态 `2` 并在 `7650` 用对应类型刷新原版训练室；旧服同样只发类型 0。
6. v35 只补发了 `Class=21` 天赋点，并把旧状态转成 2；其他旧科技仍缺效果。v36 用 revision 2 一次性补全，并用每科技奖励标记防重复。

## v36 修复

- `5132` 成功后持久化完整状态 `2`，按 `tech.Class/ClassValue` 调用统一的 `applyTechnologyEffect`，再用相同的 `unlock_trigger_type=Class, unlock_trigger_value=ClassValue` 发 `7650`，让原版客户端同步刷新即时内存值。
- `applyTechnologyEffect` 完整覆盖原版 `ContinueAll` 的持久效果：

| 科技 Class / 节点 | 原始客户端应用字段 | 持久化效果 |
|---|---|---|
| 1～8（id4/3/2/5/1/30/19/16） | `gem_lock`、`hub_lock`、`expedition_lock`、`food_lock`、`train_lock`、`gem_change_lock`、`hub_reset_lock`、`expedition_bag_lock` | 对应锁定字段设为已解锁1；离线默认本为1，同时统一写标记 |
| 10（id31、32） | `gem_room` | 每个 +1，1→3 |
| 11（id33） | `GemWorkernum` / `gem_workernum` | +1，1→2 |
| 12（id17、18） | `ExpeditionWorkernum` / `expedition_workernum` | 每个 +1，1→3 |
| 13（id34） | `FoodWorkernum` / `food_workernum` | +1，1→2 |
| 14（id8） | `TrainWorkernum` / `train_workernum` | +1，1→2 |
| 15（id35、36） | `FoodBagup` / `food_bagup` | 每个 +3，20→26 |
| 17、18（id7、6） | `TrainRoomView.machinesLogin()` 的训练器械开关 | 完成状态2 + 对应类型刷新；不伪造额外数值 |
| 20（id20、21、22） | `NpcList.pet_info[value]` | 按 `ClassValue` 解锁宠物6/2/4；已有6不重复新增，2/4加入`record.pets` |
| 21（id23～29） | `hinge.skillpoints` +5 | `talent_points` 每个+5，并保留v35迁移标记防双发 |
| 22（id9～15） | `Train_Up` / `train_up` +5 | 每个+5，100→135 |

- `ensureProgress` 为老存档初始化这些字段（缺省取自原账户默认值），检查 `technology_rewards_revision ~= 2`，将旧 `1/2` 状态统一为完成2，并对没有奖励标记的已完成科技补应用一次效果；标记每项 `technology_rewards[id]=true`，之后启动不重复。
- `buildAccountInfo` 登录回包现在把 `record` 中上述所有奖励后字段返回给原版 `PlayerInfoModel`，解决“当次显示正常但重登回默认”的问题。`5131` 继续对已完成状态返回 `is_unlock=2, unlock_process=10`。

## 模拟器实测

测试机：默认VM emulator-5558，Android 11 root，2340×1080。测试 APK `v36-test1` 与最终 v36 的签名文件 SHA-256 完全相同。

### 1. 全量旧档补发（跨越所有奖励类型）

构造 v35 形态存档：36 个科技都已是完成状态2，仅 id23 天赋点有标记，`talent_points=5`，其他奖励字段缺失。v36 首次启动一次性迁移，日志逐项命中各 Class。迁移后实际读取存档：

- `gem_workernum=2`、`train_workernum=2`、`food_workernum=2`、`expedition_workernum=3`
- `food_bagup=26`、`train_up=135`、`gem_room=3`、`talent_points=35`
- 8个解锁标志全部为1
- `pets=[3,6,7,10,4,2]`：新增4和2；id20的宠物6已拥有，没有重复追加
- `technologies` 全部为2、`technology_rewards` 36项全为true、`technology_rewards_revision=2`
- 科技点未被迁移额外扣除

随后强停再启动：没有新的迁移日志，上述值完全不变，确认不会二次发奖。登录画面显示天赋点35及已完成科技节点。证据：`challenge_work/evidence/v36-all-tech-migrated-ui.png`。

### 2. 非天赋点科技实际 UI 解锁（Class20 磁铁）

构造只缺 id21（Class20, value2, “新伙伴-磁铁”）的 v36 存档，协议操作从剧情模式→大喵→科技树→点未完成“新伙伴”→确定。日志：

```
[offline] process id=5132
[offline] technology unlocked instantly: id=21 class=20 cost=10 remaining=90 talent_points=35 trigger=20/2 reward=pet 2 unlocked
[offline] deliver 7649
[offline] deliver 7650
21--20--2--2
unlock_trigger_type20
解锁了新宠物 npc.pet_id =2 v.unlock_trigger_value =2
```

- 原版界面显示进度满格、“已解锁完成”；截图 `v36-live-pet-unlock-complete.png`。
- 游戏客户端日志确认 `NpcList` 即时新增 pet_id=2，不只是服务端存档。
- 存档确认 `pets=[3,6,7,10,4,2]`、`technologies["21"]=2`、`technology_rewards["21"]=true`、科技点100→90，其他科技奖励值未变。

日志汇总：[evidence/v36-all-technology-rewards-log.txt](evidence/v36-all-technology-rewards-log.txt)

## 验证边界

- 全36节点的效果由同一个持久层迁移测试覆盖并核对最终数值；实际从UI逐项点确定验证的是 v35 的 Class21 天赋点，以及 v36 的 Class20 宠物（v36测试前已有全类型旧档迁移数据）。
- Class17/18 训练器械、各员工/房间/容量上限的最终界面数量没有逐个打开房间截图验证；它们的完成状态、字段值、登录回传代码已核对。
- 前置科技 `NeedTechnology` 和节点数量 `Request` 仍由原版客户端界面限制，离线服 `5132` 未增加独立防作弊校验；这属于权限校验，不是本次“到账/持久化”问题。
