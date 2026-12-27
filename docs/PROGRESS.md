# Haunt 离线复活项目进度

> 断点文件。每次继续工作先读这里，再检查工作区和模拟器实际状态。

## 已完成

### 基础可运行原型
- 反编译 APK、LuaJIT 字节码、C#、DEX。
- 用本地 `offline.lua` 替换 TCP 传输并应答启动/登录/主界面/关卡进战斗所需协议。
- 绕过 Java 层签名哈希退出检查（`com.vkix.irv.bktqt.c`）。
- 去除缺少 `libtolua.so` 的 x86 原生库，只保留完整 `armeabi-v7a`。
- 重新打包、zipalign、签名；最终包已验证能离线进主房间和第一关战斗。

### 目标 1：本地账户与自由选择模式（本轮）
- 启动停留在原版登录界面，不再自动填账号或自动进入游戏。
- 移除自动选择剧情模式的测试脚本。
- 新增本地账户库 `Application.persistentDataPath/haunt_offline_accounts.json`。
- 注册：检查本地重名，写入账户名、随机 salt、非可逆摘要、玩家 ID；成功后沿用原版自动登录流程。
- 登录：本地查账户和校验密码；不存在提示账号错误，错误密码提示密码错误。
- 密码不再写入 PlayerPrefs 的 `Pwd`，登录表单只预填上次用户名。
- 登录成功后沿用原版 `XuanZeMoShi()` 模式选择界面；挑战模式初始 `roguelike_unlock=0`，保持锁定直到剧情通关。
- 新档默认姐姐房间 / 通往屋外的门锁为未解锁（`0`）。
- 通过运行时覆盖测试：
  - 无账户登录 -> 提示账号错误，无网络请求。
  - 注册“旅人甲”/8 位密码 -> 本地创建，自动登录到模式选择界面。
  - 截图确认显示“剧情模式/挑战模式(锁)”。
  - 强制停止重开后账户仍存在，用户名已预填、密码为空。
  - 错误密码被拒；正确密码成功进入模式选择。
  - 重复注册同名账户被拒。
- 已重新打包为 v4（`F:\ai\haunt-rev\Haunt-offline-v4.apk`），安装到模拟器后删除所有外部 Lua 覆盖并确认最终包加载本地账户、停在登录界面不自动登录。
- 交付目录已更新为 v4：SHA-256 `33C8C4C98CEC9C7B1EF44794D732E9D251A0A28C2874BC4D3A0C9B8018218FD6`。
- 旧 v3 及旧截图归档在 `F:\ai\haunt-rev\archive`。

**目标 1 已交付，下一步等待用户说继续后进入目标 2。**

## 阶段二（已完成，v5）

- 每个账户保存 `level_nodes`，通关 5122 成功更新节点进度，5120 按存档生成 `level_infos`。
- 实测第一关后“灼热的梦境”25%，重开保留；最终 v5 纯 APK 启动正常。
- v5 作为保留基线：`F:\ai\格蕾特的小屋\离线复活版\Haunt-offline.apk`，SHA-256 `83BE791D60457177B9471B9962025406B6D7D31195BFE2F0469AA5508A44C5EA`。

## 阶段三调查：两个房间（未生成新 APK）

- 姐姐的房间：`MainView.ClickScenes` 分支调用 `AppSceneManager.AppChangeLevel("room_sister", ..., "res/sences/room_sister.unity.unity3d")`。
- 原 APK 没有 `room_sister` / `out_door` 场景资源；`files.txt` 无条目，ZIP 中也无对应文件，整个 F:\ai 工作区搜索也没有。
- `AppSceneManager.onLoad` 不检查 `BundleManager.LoadAsync` 是否返回 null 就直接 `SceneManager.LoadSceneAsync`；缺少场景时协程 `yield break`，`isLoading` 不清，加载画面永久停留。
- 通往屋外的门：Lua 中只有 `out_door_lock` 字段、提示文字和门动画，没有找到任何进入房间的 `AppChangeLevel` 调用。
- 结论：这不是补一个 5153/7680 之类本地协议包就能修好的问题；精简 APK 缺少对应场景资源，出不到入口。需要完整资源包/数据 OBB 或确认该版本本来未开放这两个区域。v5 已保持房间锁=0，不会提前进入无限加载。

## 阶段四（已完成，v6）

- 两个缺少场景资源的房间已按用户决定从需求中移除。
- 读取原包 `LootGroup` / `LootGroup_Item` / `Level.LootID`，第一关本地生成金币×40、科技点×10，通过原版胜利界面显示并入账。
- 通关时保存金币、科技点、SAN、三色钻石和章节进度到账户 JSON。
- 实测：通关前 50000/100/100 → 通关后 50040/110/100，节点 0→1；最终 v6 纯 APK 重启后数据保留。
- 新 APK：`F:\ai\格蕾特的小屋\离线复活版\Haunt-offline-v6.apk`，SHA-256 `77691FC7CE474E3DBDB74D74271BB8B2F1517160A8BDFB2DC59333986C432800`。
- 保留基线 v5 `Haunt-offline.apk` 未覆盖；v6 是额外文件。

## 下一步候选

1. 通关后的剧情/门事件（7655），本地按进度触发台词、奖励、日记、SAN 变化。
2. 宠物奖励本地化（列入待办）：用户回忆宠物可能通过游戏场景事件、通关结算或进入下一关时获得。需要结合 `LootGroup_Item` 的 Type=2、`Global.AddNpc`、`Rec_7626` 宠物列表与关卡/门事件配置确认实际来源，再把获得结果写入账户存档并在登录时恢复。
   - 注：不把“每击杀一只怪物即时掉落”当作事实；怪物 `LootID` 是否存在有效用途待确认。
3. 商店/技能/宠物等深层系统状态。

## 阶段五（已完成，v7）

- 查实 Type=2 宠物掉落是真实数据：Level 3/14/23/34 的 LootID 分别引用组 17/18/19/20，对应 NPC ID 10/5/1/8。怪物表未引用这些组，因此不是击杀即时掉落。
- 第 1 章第 3 关实机集成测试：奖励金币×40、黄钻×1、科技点×10、SAN×5、宠物「仙女棒」×1；原版 WinResult 显示并入账，快照记录 `pets:[10]`, `san:105`, `yellow_diamond:1`。
- 登录应答 7626 从账户 pets 重建宠物记录；重开后日志 `NPCALL 2 v.pet_id =10`、`NpcCount=1`，宠物恢复成功。
- v7：`F:\ai\格蕾特的小屋\离线复活版\Haunt-offline-v7.apk`，SHA-256 `3B7A795A0F07C05D904C461A149762AF1DCA7037D94008B70EBAF6F9079F05E0`。
- v5 基线 `Haunt-offline.apk` 与 v6 `Haunt-offline-v6.apk` 均保留未覆盖。模拟器当前装的是 v7 纯 APK。

## 阶段六（已完成，v8）

- 实现本地 7655 门剧情触发：每次通关后预定下一条未领取的 `Room_Door` 日记事件，进入主界面时投递；点击原版主门后播放动画并打开日记。
- 本地顺序：事件 4→5→12→10→11（对应日记 2/4/22/6/7）。event 9 的 Value 是 "1,2,3,4"，原版 OpenDoorEvent 不能按单个日记索引，已排除。这是本地排期，不是原服务器精确顺序。
- 新增账户存档字段：`story_events_done`、`pending_story_event`、`pending_story_san_applied`、`diary_record`。
- 实测第 1 章第 4 关通关后预定事件 4；重启进主界面自动投递；点击主门打开日记 2，存档 `story_events_done:[4]`、`diary_record:",2"`、`pending_story_event:0`。
- SAN 实测：早期构建误把 SAN 上限钳到 100；已修正为只保底 0。最终代码用事件 5 复测：SAN 110→115（+5），领取日记 4，账户最终 `story_events_done:[4,5]`、`diary_record:",2,4"`、`san:115`、`pending_story_event:0`。
- 最终 v8（修正版）：`F:\ai\格蕾特的小屋\离线复活版\Haunt-offline-v8.apk`，SHA-256 `AAB2BDF9C60F0949052C80C7DAB5BAC42B76740C2EB7FC67AEEB95F746DB25A6`。
- v5/v6/v7 旧 APK 均保留；模拟器当前安装 v8 纯 APK。

## 阶段七（已完成，v9）

- 在 v8 日记事件基础上补齐 `Room_Door` 的提示型 Class1 与奖励型 Class2。本地顺序：日记 `4,5,12,10,11` → 提示 `1,2,3` → 奖励 `6,7,8`（事件 9 因多日记值不兼容仍排除）。
- Class1：`Value` 按语言 ID 显示，投递时应用 SAN 变化并标记完成。实测 event2 SAN 100→95，点击门显示“关门！关门！”。
- Class2：`Value` 按 LootGroup ID 本地生成 common_items，原版奖励弹窗发放入账，轮询检测数值变化后快照存档。实测 event7 LootGroup10 → 金币×30、SAN100→110，金币50080→50110，完成后 pending 清零。
- 空奖励组（如 event6 Odds0）投递后直接完成，点击门走原版“空空如也”。
- 最终 v9：`F:\ai\格蕾特的小屋\离线复活版\Haunt-offline-v9.apk`，大小 88,332,317 字节，SHA-256 `CFBF777B3A769A4AEFFE3CA5072422A1490879D4AD9EED08A0ACDF74EEF209DD`。
- v5/v6/v7/v8 均保留未覆盖；模拟器当前安装 v9 纯 APK。测试账户存档：done `[4,5,7,2]`、diary `,2,4`、SAN95、金币50110、宠物10、节点4。

## 下一步候选

1. `Room_Cthulhu` 文本事件与商店事件（先梳理 7655 event_type≠1 → OpenDoorEvent 的 else 分支、商品表、购买协议）。
2. 更多账户字段的持久化（除宠物/货币/日记/事件外）。

## 阶段八（已完成，v10）

- 接入 `Room_Cthulhu`：文本事件 2..7（Language 71..76，SAN -5）；商店事件10。本地顺序排在全部门事件之后，保存在独立 `cthulhu_events_done` 数组。
- 实测文本 event2：SAN100→95，记录完成。
- 实测商店 event10：原版“克鲁苏的微笑”三项商品展示；新增 5135→7656 购买应答，包装 Shopping 记录选中行ID。选中 row8 红钻×3 价格220：金币50110→49890、红钻0→3、SAN95→90，存档并回传正确。
- 注意：自动化测试中动画后的 showShop 会关闭，为检查购买流程由测试驱动重新置 showShop=true 调原版 ShowShopView；正常逻辑仍是原版动画期间点击克苏鲁。
- 最终 v10：`F:\ai\格蕾特的小屋\离线复活版\Haunt-offline-v10.apk`，88,332,317 字节，SHA-256 `92D2A52E887E447FCF6751F47FCCF41002ED56D5A8B9B7F9D69833A1002D12A9`。
- 保留 v5..v9 所有旧包；模拟器当前装 v10 纯 APK；账户存档 cthulhu done[2,10]，金币49890，SAN90，红钻3，宠物10，门事件done[4,5,7,2]。

## 阶段九（已完成，v11）

- 战斗内新增加屏幕切换按钮：复制原版 ReStart 按钮样式，放在战斗 Panel 左上方，文字实时显示“1倍速/2倍速”。只战斗中创建，离开后销毁并恢复 timeScale=1，新战斗默认1倍。
- 用 `LuaBehaviour:AddClick` 绑定；先清掉克隆按钮复制的原监听。看门狗每0.05秒在战斗激活且 timeScale>0 时保持玩家选择值；暂停(0)不覆盖，结算冻结不强制；离开战斗恢复1并记日志。
- 实测真实 adb 点击：1→2 日志 timeScale=2、截图2倍速；2→1 日志 timeScale=1。打开原版梦境暂停仍正常冻结，继续后恢复；返回主页日志 `battle speed reset: left battle view, timeScale=1`。
- 最终 v11：`F:\ai\格蕾特的小屋\离线复活版\Haunt-offline-v11.apk`，88,332,317 字节，SHA-256 `2FFB70977052713BFA7F1DBADCD6AE2725B1439C70E81EE64C78EE657B783810`。
- v5..v10 全部保留；模拟器当前安装 v11 纯 APK。

## 阶段十 A（已完成，v12）

- 用户反馈：开局两个宠物/玩具没有加入队伍；后面获得的宠物正常，因此从“灼热的梦境”75%开始缺两个开局宠物。
- 原版开场文案/教程显示初始玩具是 **大舌头（Npc7）** 与 **弹弓（Npc6）**；第1章第3关奖励的仙女棒是后续宠物。
- 修复：`ensureProgress` 对无 `starter_pets_granted` 的账户做一次迁移，把 `[6,7]` 放在 pets 前面并去重保留已有宠物；新账户同样获得。加载后立即保存。
- 实测迁移：旧账户 pets[10] → `[6,7,10]`；进主界面日志 NPCALL 2 依次 pet_id6/7/10，`NpcCount=3 rosters=3 details=6:弹弓 | 7:大舌头 | 10:仙女棒`。最终 v12纯包启动存档仍保留。
- v12：`F:\ai\格蕾特的小屋\离线复活版\Haunt-offline-v12.apk`，88,332,317字节，SHA-256 `680ADC3BEEF509ACE0E16EEFF48C0748E04ECD2244004DC73A75A4299E4E98F8`。旧包全保留，模拟器当前v12。

## 用户后续要求（尚未实现，逐阶段做、每阶段新APK）

- B：大喵天赋点无法获得，应在每次胜利结算后获得，需要找代码字段与结算流程实现发放/持久化。
- C：科技树无法正常使用，需要修。
- D：重新寻找剧情：用户从旧试玩视频发现首次进入应有教程关，大喵说“家里怎么着火了？主人，小心！”。已在本阶段确认原包确实有 `data/newplayer.lua`（11组新手流程）和 `data/newplayer_guide.lua`（48条，TextID 901 正是这句），还有 `guideview.lua`/`guidecontrol.lua`；此前首轮原型强行 `BattleControlCS.doguide=false` 且假装 guide=false 跳过了整个教程。后续需恢复/本地驱动教程。

## 阶段十 B（已完成，v13）

- 定位：大喵天赋点是 `Global.PlayerInfo.hinge.skillpoints`；登录7625的 `energy_hub.skillpoints` 和7676 `cat_property_change.energy_hub` 会更新；`global.lua` unlock_trigger_type21也会加点。旧离线 `energyHub()` 固定 skillpoints=0。
- 修复：账户新增持久 `talent_points`；7625按账户返回 skillpoints；5122 sucess==1 时每次+1，同步当前 HingeModel 并随账户保存；失败不加。
- 实测：开始0；一次成功→日志 total=1, hinge1 saved1；失败保持1；第二次成功→ total=2 hinge2 saved2；最终v13纯包重启保留。
- 说明：客户端没有固定每次给几点，当前采用每胜1点。
- v13：`F:\ai\格蕾特的小屋\离线复活版\Haunt-offline-v13.apk`，SHA-256 `2A0DF9A900FCE12969634762931AB1DEB9E4E38B3B9E032A4E65031B466B9F57`。旧包重新核对补齐并保留，模拟器当前v13。
- 下一步 C：科技树无法正常使用，需研究天赋点分配协议5108/5109→7621/7622/7675等。

## 阶段十 C（已完成，v14）

- 实现科技树协议：5108加点→7621 result/skill_id/skill_point（客户端SkillPointAdd刷新）；7675同步等级；5109重置→7622（退点、清空等级和主动槽）；5110/5111主动技能选择/取消并持久字段 active_skill1/2。
- 账户新增 talent_ranks、active_skill1/2；7625返回 skill_point 列表恢复等级；energyHub 根据 ResultClass=3 的 Value 累加属性（如利爪攻击+5/级），战斗HingeModel同步。
- 实测：进入科技树点2→1，talent_ranks["2"]=1,attack10→15；再点→0,rank2,attack20；截图验证「利爪2/3、天赋点0、攻击力20」。重开日志 points0 rank2=2 globalPoints0 attack20 dataPoint2，恢复成功。发送5109后refunded2 total2, rank2 nil globalPoints2 attack10，存档talent_ranks:{}、talent_points2。
- 注意自动测试直接ShowHingeSkill绕过先点具体天赋卡，SkillPointAdd末尾SC(var0_18=nil)报一次测试路径nil，但协议入账/存档/显示已成功；正常UI点击会先设置var0_18。
- v14：`F:\ai\格蕾特的小屋\离线复活版\Haunt-offline-v14.apk`，88,332,317字节，SHA-256 `8EA01607E5E92CBB01E8E11147A43633E3E3E36A146AA5DD2410AABFE463DAE6`。v5..v13保留，模拟器当前v14。
- 下一步 D：恢复原版教程关（数据 newplayer/newplayer_guide 已确认存在。

## 阶段十 D（教程开场已完成，v15）

- 证据：原包 newplayer(.lua) 11组、newplayer_guide 48步、TextID901就是“家里怎么着了？主人，小心！”实际原文“家里怎么着火了？主人，小心！”；此前离线强制 Guide=false / doguide=false 跳过教程。
- 修复：删掉5112强制Guide=false，BattleControlCS.doguide=true；新注册账户 tutorial_enabled=true；旧存档迁移时默认tutorial_enabled=false保持原进度不被打乱。buildAccountInfo把新账户story_flag清空或传回 guide_groups+逗号；新增5136更新教程完成组并保存。教程Place=1自动 request_into_level(1,1)→BATTLE，原版绿色格与提示显示，speed按钮也正常。
- 实测新账户 新旅人/abc12345：登录选择剧情→7503→GuideCondition story_flag=1→showView Guide→PrepareData Place1→进入教程战斗→story_flag变2。最终v15纯包启动 accounts loaded2、Login；账户数据库有旧账号旅人甲(tutorial false)和新账号(tutorial true)，last新旅人，密码空。截图验证-v15-新手教程关.png。
- v15：`F:\ai\格蕾特的小屋\离线复活版\Haunt-offline-v15.apk`，88,332,317字节，SHA-256 `AB6738EEF73C73D17DDFED744FC6D9D8B63220C03F87B8867630B72F9C44F134`。旧包v5..v14保留。
- 未完成：整段11组48步完整验证；后续步骤涉及科技树/训练室/冰箱/探险/大喵天赋等交互协议，可能停在未处理请求。老账户不自动补教程，测试请用新账户新旅人/abc12345或注册新账号。

## 阶段十一（v16，用户实测中，未模拟器验证）

- 用户要求：之后不要助手跑模拟器测试，改完直接出新APK由用户测试。
- v16个性改造：新增 pet_skills 账户表持久化每宠物3个个性技能；buildPetInfos回填pet_lock1/2/3；实现5114→7627+立即7629完成、5133→7651+7629。离线立即完成，不做原服务器计时等待。
- v16已构建签名但未安装未测试：`Haunt-offline-v16.apk`，88,336,413字节，SHA256 `8868F7D07CCAE6983F47F5BFE75BB7B46ED90B464B8F94E15FA81C042D90D83B`。ZIP test None、签名验证退出0。等用户反馈。
- 待修：训练室（5116/5117/5118/5119）、采购（5130/5123）、派遣（5125-5128）等。

## 阶段十二（v17，未实测）

- 用户反馈：初始三只玩具还缺蜡烛(3)；个性改造间 v16 正常；训练室/冒险小队/冰箱采购仍卡会话；想要点右下角玩具再点空白格子快速部署；天赋点回血在战斗不生效。用户允许虚拟机测试但>10分钟停下交用户。
- v17 已改：ensureProgress 一次性补 starter_candle_granted 并将ID3插到 pets 开头（新账户 [3,6,7]，旧账户 [3,6,7,10]）。energyHub 对 ResultClass 1/2/4 按已点等级取 M_SkillPointsInfo.Value[rank] 的 Skill ID 列表写入 energy_hub.skill，使 BattleView 添加回血等被动技能。
- v17 已静态打包签名，未模拟器实测：`Haunt-offline-v17.apk` 88,336,413字节，SHA256 `56EFA316F8F88906A3CE966A4D4AB2BBE21CCF39193DE1576AE0FBDEF841B732`。
- 待办：训练室/采购/派遣协议本地化；快速部署交互；用户测试反馈。

## 阶段十三（v18，快速部署实验版，未实测）

- 用户允许虚拟机测试但>10分钟停下交用户。v18在v17基础加“点击玩具→点空白格部署”：轮询 Input.mousePosition/GetMouseButtonUp；包装 BattleView.CSCallshowAttribute，在右下区域点卡片设置 selected；包装用原版 OnPointerDown(info, card.transform, anim)->异步等待 VerticalUI._obj ghost->Camera.ScreenToWorldPoint→MapManager.OnItemDrag校验enablePos→GetSelectBuildingInMap→ghost定位→BattleView.OnPointerUp完成；无效退回原样、点同卡取消；教程禁用。
- 未实测，风险：鼠标事件映射、卡片捕获、异步ghost完成时机。静态打包签名：`Haunt-offline-v18.apk`，88,336,413字节，SHA256 `307C473733C8A2697DCC29EF03E35CBD791201D13901AC1490B7B9218BC4983E`。
- 仍需：训练室/采购/派遣协议本地化待处理。

## 阶段十四（v19，训练室初版，未实测）

- 新增 pet_stats 持久化；buildPetInfos 用存档覆盖 base 属性。
- 路由 5118→7632 返回四台解锁机器 dur100/100；5116 检查/立即7630成功+7633完成(add_value1,train_over1)，按type加属性1并save pet_stats；5117→7631成功；5119→7634成功返回cur_gold。
- 未测试：`Haunt-offline-v19.apk` 88,336,413字节 SHA256 `BFFAC567E2CEB27013B24C097DAD59625E834F1654995F8D14102585ADCDBEA4`。
- 仍待：采购、派遣协议；接收用户 v18/v19 实测反馈。

## 阶段十五（v20，采购初版，未实测）

- 新增 foods 存档；5124→7640 返回 foods；5130→7647 status0；5123→7638 result1 后立刻7639 food_ids1 consume_gold0 fridge_full0，读回Global.FoodsList写账户foods保存。
- 未测试：v20 APK 88,336,413字节 SHA256 `8ACDD5CF378461121C23F882A2C1227CC46FFA25168516EEF6B869CB039C1176`。
- 待：5129喂食、采购员分配、派遣5125-5128等。

## 阶段十六（v21，喂食/员工分配/派遣初版，未实测）

- 5115员工分配按type状态1/5/6+7628 pets_info并持久 pet_stats.pet_status；5129喂食按Food.Satiation加饱和上限200，7645后同步foods/pet_stats。
- expedition账户state/rewards/explorers：5126查询空闲或state3奖励1-1-10；5125立即派完发7641+7642state3；5127召回7643+7652+7642state3；5128发7644奖励金币10并重置状态。
- v21 APK 88,336,413字节 SHA256 `B0ED204B71B252B577DB726C8B0A6D50F50A847E471A63821F5B79D8D077375D`，未实测。待用户测试反馈。

## 阶段十七（v22，未实测）

- 用户实测 v21：冒险小队能派遣但无法收货；冰箱采购员无法取消。
- 根因：7644缺remain_foods_info -> Rec7644 string.len(nil)异常，补""。5115忽略cancle_masters，补处理将宠物status复位0并加入7628 pets_info，存pet_stats。
- v22：`Haunt-offline-v22.apk` 88,336,413字节 SHA256 `59EA383EAB3812EBDF60F72B2B1980ED5EA3AB6C3543DF474041252115D96CB2`。

## 阶段十八（v23，未实测）

- 用户反馈训练室只能训练力量，切换训练属性出现加载。定位 TrainRoomView.Login_request_master 发送5115 type=2，v22 statusByType缺[2] => 失败；补 [2]=3（train_master）。统一处理select/cancle写pet_stats并回7628 pets_info。
- v23：`Haunt-offline-v23.apk` 88,336,413字节 SHA256 `A6AC6B64F3D8AA22913D0B79F9DA82C80E6501D66C990B1771E57F73FBAC12AA`，未实测。

## 阶段十九（v24，研究所科技解锁初版，未实测）

- 用户要求账户相关不管，其余能处理的解决。补 technologies 存档、5131返回全部Technology节点状态、5132校验扣点立即解锁并存 technologies[id]=1返回7649。
- v24：`Haunt-offline-v24.apk` 88,340,509字节 SHA256 `9A02DD50BA0FCBA55E11630928A5C188BE89552FE87637FA7BCABDD8E26C8D15`，未实测。挑战模式仍未实现。

### 挑战模式分阶段实现（goal active）

- 用户同意继续在同一对话中分阶段推进。Round4 产出 v25：账户 game_crystal/game_silver/roguelike_status默认1/roguelike_nickname；7501返回账户值；5141→7663初态；5149/5154→7673昵称并status2；5142→7664退出。
- v25 APK 88,340,509字节 SHA256 `F8BCDC6654E1CE43013DDA0F08023F6AE358561651DA0DE46780B86E5717E394`，未实测。仍非可玩挑战，后续补新挑战生成/路线/卡牌/战斗。

### Round 9 关键发现：挑战专属协议是单独的 client2rog/rog2c 通道

- 之前只扫 client2world 漏了 `client2rog_protocol_pb` 与 `client2rog_msg_type_pb`，挑战事件主循环走这一组。
- 请求：20001 start、20002 request_event、20003 select_event、20004 merchant_ui_rob、20005 merchant_ui_cancel_buy、20006 merchant_ui_buy_item、20007 rest_ui_select_option、20008 mystery_ui_select_option。
- 响应解析 `net/challengeservermessage.lua`：25002 request_event_result(area_id,event_id[])→显示三事件；25003 select_event_result(event_id,goods_id,area_id,npc_id)→打开 Merchant/Mystery/Rest 或进入战斗选择；25004..25008 分别为商人/休息/神秘结果。
- 需要让 offline.route 同时处理 20002..20008，并按对应响应回包。
- Round9 仅完成逆向，还未写入新路由/新APK。

## 阶段二十（v27，剧情反馈修正，未实测）

- 用户回到剧情：冰箱还是无法取消采购员；冒险能收但没得到战利品。
- v27：5115 放宽select_masters空表条件，type4若取消名单丢失/两边为空则回退释放所有status6采购员，写pets_info/status0；派遣奖励从gold10改为 `1-1-100|1-7-5|1-4-1`（金币100、科技5、红钻1）并原版入账+持久化。
- v27 APK 88,340,509 bytes SHA256 `A330BFBB2AF07E0BF1C33168F0FAFE09AC742BFA031A6A2618D49CBCF0125154`。包含v25/v26未完成的挑战骨架但不影响剧情。未实测。

## 阶段二十一（v28，剧情回归修复，未实测）

- 用户反馈：训练室又只能练耐力；冒险出发/领取无战利品感；快速部署又不触发。
- 快速部署：quickInstallWrapper原只一次flag；重进战斗BattleView重建导致包装丢失。改存wrapper引用，若CSCallshowAttribute不再等于wrapper则重新包。
- 训练：buildPetInfos不再读statGroup.pet_status；5115不再持久临时pet_status，避免残留教练/员工状态干扰；type2 live回应保留。
- 派遣：奖励仍金币100/科技5/红钻1，领取后额外Global.Alert明确到账，日志为证。未实测。
- v28 APK 88,340,509 bytes SHA256 `6FD532501130446FBE9CA177843CACF44ED857DEC1EDCCB12A0ADCDF998171C6`，ZIP/sign验证通过，未实机。

## 阶段二十二（v29，用户要求补充战利品颜色）

- 冒险小队固定奖励加黄钻+1、蓝钻+1；列表 `1-1-100|1-7-5|1-4-1|1-5-1|1-6-1`，提示同步。v29 APK 88,340,509字节 SHA256 `239D1EAC679E71983E17534DF286F56A3B212AF00F289A2B8F11521A41491D71`，未实机测试。

## 阶段二十三（v30，科技进度补完成推送）

- 用户问研究时间进度是否联网：代码确认原版7649仅启动，进度只由服务器7650 update_process驱动，客户端仅显示；无本地完成定时器。离线版即时完成需补7650最终状态。v30加 `{technology_id=unlockId,is_unlock=2,unlock_process=10,unlock_trigger_type=0,unlock_trigger_value=0,unlock_time=0}`。APK 88,340,509字节 SHA256 `A17ED9D09830D273239CD03E131CF75237B6D6F8A3C2A30DB4B6BDCDF649B3E9`，未实机。

## 阶段二十四（v31，快速部署范围+训练诊断）

- 用户反馈训练选其他属性结算仍只涨耐力；快速部署时灵时不灵疑点击范围小。
- v31扩大 quickIsBottomCard y<40%H x>25%W；quickIsGridArea 12%..90%H。训练逻辑未改，只加日志request_type/field/before-after供用户反馈定位（若请求machine_type本身为1则需改客户端训练选择流程）。APK 88,340,509字节 SHA256 `CA78025239404D6E62652546571C2919EFFCF24457EBFB9A4A604CF0A4AEB39B`，未实机。

## 阶段二十五（v32，训练室修复，模拟器实测通过）

- 实机注册trainer1并通过改存档跳过教程；通过诊断直接进入训练室，点中间器械(力量)选宠物确认。
- 日志：request_type=2 field=force；随后原版 HANDLER ERROR 7633 nil（ui_exercise prefab异步未加载，被同步7633 destroy nil）。根因是离线即时完成同帧7633。
- v32：7630后utils.setTimeout0.8再deliver7633并save。模拟器复测日志 request_type=2 pet=3 force 21->22，无 HANDLER ERROR，stamina=20 lucky=20 intelligence=20。最终交付APK剔除诊断自动进入代码；内部test6含诊断，仅验证用。快速部署范围扩大继承v31但本轮只验证训练。
- 最终 `Haunt-offline-v32.apk` 88,340,509字节 SHA256 `DE9D08149E0FB81D1EA9F231658C12C750E85F9AD84B254193D1DCBD1319F041`。

### v32 四属性补测（新默认虚拟机 emulator-5560，账号 trainer2）

- 初始 pet_stats 四属性均20。进入训练室分别点右侧单车与下方棋盘。
- 幸运：request_type=3 pet=3 field=lucky，20→21，无 HANDLER ERROR；其余 stamina20 force20 intelligence20。
- 智力：request_type=4 pet=3 field=intelligence，20→21，无 HANDLER ERROR；存档真实为 stamina20 force20 lucky21 intelligence21。
- 结合前一台VM力量 type=2 20→22 的验证：v32 的2/3/4三个非耐力分支均已实测。耐力旧版已可用。无需新APK，v32仍为最新。

## 进行中目标：完整挑战模式（Roguelike）

- 用户要求不再做阶段汇报，直到整个挑战模式完成再交付。
- 已建立持久目标 `goal-b51eb281-8143-41c7-8519-553f1d457d6a`。
- 客户端请求：5138 request_battle、5139 level_balance、5140 select_card、5141 request_status、5143 give_up_battle、5144 refresh_card、5145 buy_item、5146 buy_status、5147 open_new_chanllenge；另5142 mode_logout 也需按需处理。
- 响应：7661 level_balance_result、7662 select_card_result、7663 request_status_result、7664 mode_logout_result、7665 give_up_result、7666 gem_skill_result、7667 refresh_card_result、7668 buy_item_result、7669 open_roguelike_mode、7670/7671/7672 后续推送。
- 实现原则：先读全 `view/challenge/challengeview.lua` 的状态转换及 `Socketserver.Rec_7661..7672`，建立独立 per-account roguelike 存档（status、route/event、cards/pets、hp、currency、shop、rewards），逐步补齐并在模拟器测试；测试预计超过10分钟时停下交用户。

## 已记住的待办：战斗「点击部署」快捷操作（尚未实现）

- 用户需求：点击右下角玩具卡片完成选中，再点击战场空白格子即可部署；保留原拖拽方式。
- 可复用：BattleView.OnPointerDown / OnPointerUp / LoadBuilding、MapManager.Instance:GetSelectBuildingInMap / OriginPosition、原版能量/格子/数量限制。
- 待做：单点卡片与地图的触摸路由、选中状态与取消/切换、屏幕坐标转格子、放置后扣能量并清理选中、避免干扰教程拖拽。
- 用户表示先记住，暂不在 v17 中实现。

## 未完成 / 已记录问题

1. 剧情通关后进度不推进、没有触发剧情。
2. 姐姐的房间进入后无限加载。
3. 通往屋外的门进不去 / 无限加载。
4. 挑战模式按原版应通关剧情后解锁；目前只保证入口初始锁定，解锁条件与挑战模式内容还未实现。
5. 更深入的商店、技能加点、宠物培育、探险等服务器交互尚未实现。
6. 每个账户的独立进度存档（金币、关卡、剧情 flags）尚未实现；目前只有账户凭据和初始合成号。

## 下一步顺序

1. 完成目标 1 的最终包验证并交付。
2. 目标 2：本地持久化进度模型 + 通关更新进度解锁下一关。
3. 目标 3：剧情触发（事件/门锁/SAN/剧情标记）。
4. 目标 4：姐姐的房间、通往屋外的门进房所需数据。
5. 目标 5：挑战模式解锁条件与可玩内容。

## 关键文件

- 离线源码：`F:\ai\haunt-rev\overlay\data\lua\offline.lua`
- 覆盖入口：`F:\ai\haunt-rev\overlay\data\lua\main.lua`
- 打包工程：`F:\ai\haunt-rev\apktool`
- 签名密钥：`F:\ai\haunt-rev\signing\haunt-offline.jks`（store/key 密码 `haunt-offline`，别名 `haunt-offline`）
- 交付目录：`F:\ai\格蕾特的小屋\离线复活版`
- 未改动原始备份：`F:\ai\格蕾特的小屋\Haunt.apk.1`，SHA-256 `13EC2769FEE686DDA442904FC697EC26FDCD544F18B8203F729BF2D98E4AFC9F`

## 阶段二十六（v33，完整挑战模式主循环，模拟器实测）

- 先核对 v32：unsigned 内嵌 `offline.lua` 与源一致（67,835 字节，SHA-256 `108bc71dcb17d3ebc19b4a38edb7c958b24a6d0e015bcdfdac581684915b0ec0`），ZIP test 通过。
- 在 `offline.lua` 内新增本地挑战服务端：每账户独立 `roguelike_run` schema1 持久化（层数/历史快照/种子/SAN/银币/晶体/奖励卡/事件/当前地区/待处理战斗/刷新/本局宠物副本/大喵天赋表等），与剧情字段隔离。
- world 路由：5141→7663（恢复 status/cards/refresh/san）、5149/5154→7673、5142→7664、5147→7671、5143→7665、5144→7667、5140→7662、5139→7661、5138→7660、5145/5146→7668/7670、5150→7674排行；首次设置昵称后自动新建第一局（原客户端仅结算后才显示 Initialize）。
- 独立 client2rog 通道 20002..20008 已接入离线队列，回 25002..25008；`deliver` 对 25xxx 调 `ChallengeServerMessage`。事件三选一按 `Roguelike_Level.Weight` 抽；选择战斗时在 25003 后立刻推 7660，否则事件面板会卡住无法点床。
- 商人：4商品列表（merchantId-npcId-newGemId-oldGemId）、25006 回包、购买校验/扣银币或SAN/已购/失败、成功结束事件并刷新顶部货币；实测扣30银币100→70、pet6.lock1=88 持久化、界面关闭、下次点床正常出现新三选一。
- 休息：实测大喵100→263/325（+50%）、宠物3 HP/ATK 50/10→55/15；25007/7676 正常。
- 神秘：实测神秘1选“利爪”奖励（25008 event_type7/custom_value201）、SAN50→40持久化且下一事件界面显示40；其它事件类型实现但未逐一实机。
- 选卡：真实胜利后显示三张卡，选攻击+5→pet3 atk10→15、银币10、SAN51、深度1；选NPC卡→新增pet4、count1；刷新5→95→再10→85，refresh_count1→2，三张卡更换，重启恢复待选卡与刷新计数。
- 大喵能量枢纽按本局 talent_ranks 重建（被动/主动/普通攻击/基础属性），修复 ResultClass2 active_skill 应回填 M_SkillPointsInfo 行ID。战斗胜利/失败均走5139；修复冻结 timeScale=0 时离线队列不再出队的问题：schedulePump 改用 `utils.setIntervalIgnoreTimeScale` 单次自清理 timer。实际无增强新号两次失败得到结算卷轴；给测试存档天赋升满后真实击败 level102，服务端 `battle won depth=1 hp=325/325 silver=10 san=51`，7661成功。精英15波未等到击杀即中断。
- 放弃：测试存档深度20、旧最高0→5143→7665，结算卷轴显示20关/42水晶；账户 `game_crystal=42`、`roguelike_history_max=20`、status3。杀进程重登后恢复结算、顶部水晶42；点重新开始→5147新局，层/银/宠物/天赋重置而账户42水晶与历史20保留。5142回模式选择成功；选择剧情成功进原版主房间，无HANDLER/ROUTE ERROR。
- 源码最终：130,396 字节；内嵌 APK 中 130,474 字节，SHA-256 `99195ee45149dce7219b9fd4006fd53260268b65336fd62d962da618ca2875e2`。ZIP test通过，apksigner v1/v2/v3通过，无测试标记/自动进入钩子，仅替换 v32 模板 offline.lua。
- 最终交付：`F:\ai\格蕾特的小屋\离线复活版\Haunt-offline-v33.apk`，88,352,797 字节，SHA-256 `B026465EA50C6F6A2EC2F1E84FB61F53B6946158EDDA6A168B0C69BA1F2FF46E`；说明 `README-v33.md`。旧 v5..v32 全部保留。
- 真实未验证风险（README-v33已列）：普通难度无修改新号只到失败/失败结算，完整胜利与深度20结算用了测试存档增强/跳深度；神秘仅实测Mystery1的SelectGetItem，其他/ mystery5..10→100..105映射/Level后续为推断；打劫无奖励、只做状态；5145/5146水晶商店入口ShopBtn prefab默认inactive未实机购买；精英/全部24地区/全部卡未逐一实机。

## 阶段二十七（v34，下方两排长按介绍被快捷部署吞掉，模拟器实测）

- 根因：v21起 `quickIsBottomCard(mouse)` 按 `mouse.y < Screen.height*0.40 and mouse.x > Screen.width*0.25` 判底部手牌；v31扩大后覆盖棋盘最下面两排。`wrappedShow(info)` 命中区域就设 `quickDeploy.selected=info` 并 return，不调用原版 `originalShow(info)`（原版显示介绍要等0.5s协程），所以下方两排场上玩具和敌人长按介绍不出；上方正常。同 toy 类型还可能在长按后被误选为待部署。
- 修复：删除位置识别；新增 `quickFindHandCardByInfo(root,info)` 在 `Btns/Mask` 激活子对象里遍历 `AddEvent.info`，仅 `ev.info == info`（TowerInfo对象身份）才当手牌并拦截；其他一律传 `originalShow(info)`。`quickDeploy` 增加 selectedCard/selectedEvent 并统一 quickClearSelection，快捷部署开始优先用缓存的手牌组件。
- 调试中发现过 Lua 取 `RectTransform.rect.width` 不可用、世界坐标/像素密度也不可直接比；这些几何方案未进最终包。最终用对象身份，与分辨率无关。
- 模拟器（默认VM emulator-5558，2340x1080 root，test4与最终v34字节/SHA相同）实测：底牌“大舌头”点击日志 `quick deploy selected toy=c_dashetou energy=30`；长按下排场上召唤“满月”(694,725)日志 `field press passed to original intro (满月)` 两次，原版 `BattleView.CSCallshowAttribute`执行，保持按压截图右侧“满月”面板（HP50、攻击35、间隔2、介绍“不能再胖了…”）；无HANDLER/ROUTE ERROR。选中大舌头时长按满月后再点格子，日志 `quick deploy placed toy=c_dashetou at grid x=11.617... y=-0.33...`，快捷部署成功；该局实际胜利。证据 `challenge_work/evidence/v34-lower-row-toy-intro.png`、`v34-after-quickdeploy-win.png`。
- 同源判断：敌人/场上玩具都不是 hand card info，统一走 originalShow；本轮截图实测是下方召唤物，未单独截到敌人保持按压弹窗。
- 最终源132,085字节，内嵌132,163字节，SHA-256 `7faa8b9337764e13b90d1fd38e817019aac382b5384729d7c88df3c3114bce4a`；APK 88,352,797字节，SHA-256 `8192B989CDC5639D17B8E84923869BC81AA62B17D92A2B1043863A49B2067D68`，README-v34.md，v33等旧包全部保留。

## 阶段二十八（v35，科技树“天赋点”+5不到账，模拟器实测）

- 用户反馈科技树里升级“获得五个天赋点”的科技后点数没到账。定位 `decompiled/data/technology.lua` ID23..29：Class=21, ClassValue=5, Des=大喵天赋异禀可以分配点数+5。客户端 `Global.ContinueAll` 只在7650 `is_unlock=2 && unlock_trigger_type==21` 时给 `PlayerInfo.hinge.skillpoints += unlock_trigger_value`；旧离线5132只扣科技点、存technologies[id]=1，没加record.talent_points，7650写死trigger_type0/value0，5131也只把1显示研究中。所以界面显示完成但点数=0，重启也丢。
- 修复：5132成功后technologies[id]=2；Class21把ClassValue5加入持久record.talent_points、写technology_rewards[id]=true防重复，7650改发trigger21/value5让客户端HingeModel/UI即时刷新。5131对state2返回is_unlock2/process10。ensureProgress一次性迁移旧state1/2：Class21缺奖励则补发5、写marker，revision=1；二次启动不重复奖励。已处理state1/2再5132拒绝。
- 模拟器默认VM emulator-5558 2340x1080 root，test1与最终v35 SHA相同。实机路径：剧情模式→点大喵→科技树→点“天赋点”节点→确定。日志 `process id=5132`→`technology unlocked instantly: id=23 cost=10 remaining=90 talent_points=5 trigger=21/5`→deliver7649→deliver7650。画面立即显示“天赋点：5”、进度满“已解锁完成”；JSON technology_points=90,talent_points=5,technologies{"23":2},technology_rewards{"23":true},revision1。强停重开再登录打开大喵仍显示天赋点5。
- 旧档迁移测试：fixture technology_points90,technologies{"23":1},talent_points0→启动日志 `technology reward migrated: id=23 talent+5 total=5`，JSON变2/5/marker/revision1；再次强停启动无迁移日志且仍5，未重复发奖。
- 证据 `challenge_work/evidence/v35-tech-talent-points5-unlocked.png`、`v35-talent-points5-after-restart.png`、`v35-technology-talent-reward-log.txt`。范围：只修Class21天赋点效果链，其他科技类型独立效果未扩展。
- 最终源134,329字节，内嵌134,407字节，SHA-256 `6c7e2f4cf4e4b7e27565471bcbe62232019b13d819b873ef5c55129708e8eb59`；APK 88,352,797字节，SHA-256 `9f7d18b22b6924461ef7c2959a3f7487b6b0a3b01151c2f9a9bda2329bb5e2bf`，README-v35.md，旧包全部保留。

## 阶段二十九（v36，审计并修复其余科技奖励链，模拟器实测）

- 用户怀疑其他科技也有类似问题。审计确认：v34及以前所有科技7650 trigger写死0/0，客户端ContinueAll不应用任何效果；服务端只扣科技点不写奖励；buildAccountInfo登录只回账户默认tech字段，不回record奖励后值；Class20宠物不进record.pets；Class17/18器械未用完成2+对应trigger刷新。v35只补了Class21，其余旧档被设2仍缺效果。
- v36统一 `applyTechnologyEffect(record,tech,id)`：Class1..8锁标志=1；10 gem_room+=v；11 gem_workernum+=v；12 expedition_workernum+=v；13 food_workernum+=v；14 train_workernum+=v；15 food_bagup+=v；17/18器械功能由state2+trigger刷新；20按ClassValue把宠物加入record.pets(已有则不重复)；21 talent_points+=v；22 train_up+=v。5132完成存technologies[id]=2、写每项technology_rewards标记并保存，7650改发triggerType=tech.Class, triggerValue=tech.ClassValue。ensureProgress初始化这些字段并revision2一次性给旧存档补全缺失效果，二次启动不重复。buildAccountInfo把16个奖励相关record字段回传PlayerInfoModel。
- 实测默认VM emulator-5558 2340x1080 root，v36-test1与最终v36字节/SHA相同。构造v35形态36科技全state2、只Class21有marker/talent_points5、其余数值字段缺失。v36迁移后JSON核对：gem_workernum2, train_workernum2, food_workernum2, expedition_workernum3, food_bagup26, train_up135, gem_room3, talent_points35, pets[3,6,7,10,4,2], locks全1, tech全2, rewards36项, revision2, technology_points100。强停再启动无迁移日志且数值不变。UI显示天赋点35与已完成黄色节点。
- 实机非天赋点：fixture只缺id21(Class20 value2磁铁)，UI成功路径大喵→科技树→新伙伴→确定。日志 `technology unlocked instantly: id=21 class=20 cost=10 remaining=90 talent_points=35 trigger=20/2 reward=pet 2 unlocked`→7649→7650→客户端 `21--20--2--2` `unlock_trigger_type20` `解锁了新宠物 npc.pet_id =2`；画面“已解锁完成”。JSON pets新增2一次, technologies21=2, reward21=true, techpoints90, 其余奖励值不变。截图 v36-all-tech-migrated-ui.png、v36-live-pet-unlock-complete.png；日志 v36-all-technology-rewards-log.txt。
- 边界：全类型由迁移测试核对字段值；逐个UI解锁只实走v35 Class21与v36 Class20。员工/容量/器械最终界面未逐一进房间截图。NeedTechnology/Request仍由客户端UI限制，服端未加独立防作弊校验。
- 最终源138,636字节，内嵌138,714字节，SHA-256 `5bdbe3345853a211321f846fff137e5ec6735982cba58c3638cd5c45e827df44`；APK 88,356,893字节，SHA-256 `45fadcdecda421946e8be0c0ae12ba55726ebdd46ae6a017c3d39c39bc779734`，README-v36.md，旧包全部保留。
