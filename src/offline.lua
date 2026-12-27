-- Haunt offline transport shim (research build).
-- Loaded after Init.lua; replaces the TCP transport and answers world/login packets locally.

print("[offline] loading transport shim")

Offline = Offline or {}
local pending = {}
local pendingCallback = nil
local pumpScheduled = false
local queue = {}
local pendingLevelRewards = {}
local selectedShopRowId = nil

-- These two tables are shipped in the APK but were normally consumed by the
-- old server; load them locally for offline reward generation.
require("Data.LootGroup")
require("Data.LootGroup_Item")
require("Data.Roguelike_RewardGroup")

tcpNetWork = {
	Close = function(self)
		print("[offline] tcp close")
	end,
	Initialize = function(self, host, port)
		print("[offline] tcp initialize skipped for " .. tostring(host) .. ":" .. tostring(port))
	end,
	ReInitialize = function(self)
		print("[offline] tcp reinitialize skipped")
	end,
	Tsend = function(self, bytes)
		-- Outgoing bytes are intentionally discarded.
	end
}

local function log(fmt, ...)
	print("[offline] " .. string.format(fmt, ...))
end

local account = {
	aid = 100001,
	nickname = "守夜人",
	gold = 50000,
	gem_workernum = 1,
	train_workernum = 1,
	food_workernum = 1,
	expedition_workernum = 1,
	food_bagup = 20,
	expedition_backvalue = 0,
	food_expendvalue = 0,
	gem_timetransform = 0,
	gem_successtransform = 0,
	train_trainvalue = 0,
	train_up = 100,
	gem_room = 1,
	gem_lock = 1,
	hub_lock = 1,
	expedition_lock = 1,
	food_lock = 1,
	train_lock = 1,
	gem_change_lock = 1,
	hub_reset_lock = 1,
	expedition_bag_lock = 1,
	food_special_lock = 1,
	technology_points = 100,
	san = 100,
	diary_record = "",
	first_login = 0,
	story_flag = "",
	sisiter_door_lock = 0,
	out_door_lock = 0
}

local ACCOUNT_STORE_PATH = Application.persistentDataPath .. "/haunt_offline_accounts.json"
local accounts = {}
local lastAccountName = nil
local currentAccount = nil

-- The original DES helper depends on a native service that is unavailable
-- during early Lua startup, so local credentials use a salted non-reversible
-- digest instead. This is for local account separation, not strong security.
local function fnv1a(text, seed)
	local hash = seed
	for i = 1, #text do
		local h = bit.bxor(hash, string.byte(text, i))
		-- FNV prime 16777619 = 0x01000193. Split the multiplication so the
		-- intermediate value stays within LuaJIT's exact 53-bit integer range.
		hash = bit.tobit(h * 403 + bit.lshift(h, 24))
	end
	return hash
end

local function makePasswordHash(username, password, salt)
	local material = salt .. "\0" .. username .. "\0" .. password
	return bit.tohex(fnv1a(material, 2166136261), 8) .. bit.tohex(fnv1a(material, 2166136262), 8)
end

local function passwordMatches(record, password)
	if record.salt == nil or record.hash == nil then
		return false
	end
	return makePasswordHash(record.name, password, record.salt) == record.hash
end

local function loadAccountStore()
	local file = io.open(ACCOUNT_STORE_PATH, "rb")
	if not file then
		print("[offline] no local account store yet")
		return
	end
	local raw = file:read("*a")
	file:close()
	if raw == nil or raw == "" then
		return
	end
	local ok, data = pcall(json.decode, raw)
	if ok and type(data) == "table" and type(data.accounts) == "table" then
		accounts = data.accounts
		lastAccountName = data.last
		print("[offline] account store loaded from " .. ACCOUNT_STORE_PATH)
	else
		log("account store is unreadable; starting with an empty list")
	end
end

local function saveAccountStore()
	local payload = json.encode({
		version = 1,
		accounts = accounts,
		last = lastAccountName or ""
	})
	local file, err = io.open(ACCOUNT_STORE_PATH, "wb")
	if not file then
		log("ERROR: cannot write local account store: %s", tostring(err))
		return false
	end
	file:write(payload)
	file:close()
	return true
end

local function findAccount(username)
	for i = 1, #accounts do
		if accounts[i].name == username then
			return accounts[i], i
		end
	end
	return nil, nil
end

-- Player fields read from account_info when the original client builds
-- PlayerInfoModel.  Technology rewards change these persisted values, so on
-- login buildAccountInfo must return the reward-adjusted record values rather
-- than the fresh-account defaults.
local TECHNOLOGY_PLAYER_FIELDS = {
	"gem_workernum", "train_workernum", "food_workernum", "expedition_workernum",
	"food_bagup", "train_up", "gem_room",
	"gem_lock", "hub_lock", "expedition_lock", "food_lock", "train_lock",
	"gem_change_lock", "hub_reset_lock", "expedition_bag_lock", "food_special_lock",
}

local TECHNOLOGY_LOCK_FIELDS = {
	[1] = "gem_lock",
	[2] = "hub_lock",
	[3] = "expedition_lock",
	[4] = "food_lock",
	[5] = "train_lock",
	[6] = "gem_change_lock",
	[7] = "hub_reset_lock",
	[8] = "expedition_bag_lock",
}

local TECHNOLOGY_REWARDS_REVISION = 2

-- Persist the server-side effect of a completed Technology entry.  Client-side
-- ContinueAll uses the same Class/ClassValue as unlock_trigger_type/value to
-- refresh the live session; this function applies the matching durable effect
-- to the local account.  The per-technology marker prevents paying twice.
local function applyTechnologyEffect(record, tech, id)
	local class = tonumber(tech.Class) or 0
	local value = tonumber(tech.ClassValue) or 0
	local lockField = TECHNOLOGY_LOCK_FIELDS[class]
	if lockField then
		record[lockField] = 1
		return lockField .. "=1"
	elseif class == 10 then
		local before = tonumber(record.gem_room) or 1
		record.gem_room = before + value
		return string.format("gem_room %s->%s", tostring(before), tostring(record.gem_room))
	elseif class == 11 then
		local before = tonumber(record.gem_workernum) or 1
		record.gem_workernum = before + value
		return string.format("gem_workernum %s->%s", tostring(before), tostring(record.gem_workernum))
	elseif class == 12 then
		local before = tonumber(record.expedition_workernum) or 1
		record.expedition_workernum = before + value
		return string.format("expedition_workernum %s->%s", tostring(before), tostring(record.expedition_workernum))
	elseif class == 13 then
		local before = tonumber(record.food_workernum) or 1
		record.food_workernum = before + value
		return string.format("food_workernum %s->%s", tostring(before), tostring(record.food_workernum))
	elseif class == 14 then
		local before = tonumber(record.train_workernum) or 1
		record.train_workernum = before + value
		return string.format("train_workernum %s->%s", tostring(before), tostring(record.train_workernum))
	elseif class == 15 then
		local before = tonumber(record.food_bagup) or 20
		record.food_bagup = before + value
		return string.format("food_bagup %s->%s", tostring(before), tostring(record.food_bagup))
	elseif class == 20 then
		local petId = value
		if petId <= 0 or not (Npc and Npc:getData(petId)) then
			return "pet data missing value=" .. tostring(petId)
		end
		for i = 1, #record.pets do
			if tonumber(record.pets[i]) == petId then
				return "pet " .. tostring(petId) .. " already owned"
			end
		end
		table.insert(record.pets, petId)
		return "pet " .. tostring(petId) .. " unlocked"
	elseif class == 21 then
		local before = tonumber(record.talent_points) or 0
		record.talent_points = before + value
		return string.format("talent_points %s->%s", tostring(before), tostring(record.talent_points))
	elseif class == 22 then
		local before = tonumber(record.train_up) or 100
		record.train_up = before + value
		return string.format("train_up %s->%s", tostring(before), tostring(record.train_up))
	elseif class == 16 or class == 17 or class == 18 or class == 19 then
		-- Training-machine research is a feature flag: the completed state
		-- (is_unlock=2) plus the original 7650 view refresh unlocks the machine.
		return "training machine flag completed"
	end
	return "no persistent stat effect for class=" .. tostring(class)
end

local function ensureProgress(record)
	if type(record.level_nodes) ~= "table" then
		record.level_nodes = {}
	end
	for chapter = 1, 10 do
		record.level_nodes[chapter] = tonumber(record.level_nodes[chapter]) or 0
	end
	record.roguelike_unlock = tonumber(record.roguelike_unlock) or 0
	record.gold = tonumber(record.gold) or account.gold
	record.technology_points = tonumber(record.technology_points) or account.technology_points
	record.san = tonumber(record.san) or account.san
	record.diary_record = tostring(record.diary_record or account.diary_record or "")
	record.red_diamond = tonumber(record.red_diamond) or 0
	record.yellow_diamond = tonumber(record.yellow_diamond) or 0
	record.blue_diamond = tonumber(record.blue_diamond) or 0
	if type(record.pets) ~= "table" then
		record.pets = {}
	end
	-- New-story starter toys: 弹弓 (6) and 大舌头 (7). Existing saves created
	-- before starter grants were stored get them once, without duplicating
	-- pets that may already have been earned through rewards.
	if not record.starter_pets_granted then
		local merged = { 6, 7 }
		for i = 1, #record.pets do
			local petId = tonumber(record.pets[i])
			if petId and petId ~= 6 and petId ~= 7 then
				merged[#merged + 1] = petId
			end
		end
		record.pets = merged
		record.starter_pets_granted = true
	end
	if not record.starter_candle_granted then
		local hasCandle = false
		for i = 1, #record.pets do
			if tonumber(record.pets[i]) == 3 then
				hasCandle = true
				break
			end
		end
		if not hasCandle then
			table.insert(record.pets, 1, 3)
		end
		record.starter_candle_granted = true
	end
	if type(record.story_events_done) ~= "table" then
		record.story_events_done = {}
	end
	if type(record.cthulhu_events_done) ~= "table" then
		record.cthulhu_events_done = {}
	end
	record.pending_story_kind = record.pending_story_kind == "cthulhu" and "cthulhu" or "door"
	record.pending_story_event = tonumber(record.pending_story_event) or 0
	record.pending_story_san_applied = record.pending_story_san_applied == true
	record.talent_points = tonumber(record.talent_points) or 0
	if type(record.talent_ranks) ~= "table" then
		record.talent_ranks = {}
	end
	record.active_skill1 = tonumber(record.active_skill1) or 0
	record.active_skill2 = tonumber(record.active_skill2) or 0
	if type(record.guide_groups) ~= "table" then
		record.guide_groups = {}
	end
	if type(record.pet_skills) ~= "table" then
		record.pet_skills = {}
	end
	if type(record.pet_stats) ~= "table" then
		record.pet_stats = {}
	end
	if type(record.foods) ~= "table" then
		record.foods = {}
	end
	if type(record.expedition) ~= "table" then
		record.expedition = { state = 0, rewards = {}, explorers = {} }
	end
	-- Reward-adjusted account values.  Old saves may not contain these fields,
	-- so seed them from the same defaults the client uses on a fresh account.
	for i = 1, #TECHNOLOGY_PLAYER_FIELDS do
		local field = TECHNOLOGY_PLAYER_FIELDS[i]
		record[field] = tonumber(record[field]) or tonumber(account[field]) or 0
	end
	if type(record.technologies) ~= "table" then
		record.technologies = {}
	end
	if type(record.technology_rewards) ~= "table" then
		record.technology_rewards = {}
	end
	-- v24..v34 stored a successful technology as state 1; v35 completed every
	-- old state but only persisted the Class-21 talent reward.  v36 revision 2
	-- finishes migrated entries and applies every missing technology effect
	-- (workers, capacity, training cap, pets, talent points, ...) exactly once.
	if record.technology_rewards_revision ~= TECHNOLOGY_REWARDS_REVISION and Technology and Technology.datas then
		for idText, stateValue in pairs(record.technologies) do
			local id = tonumber(idText)
			local state = tonumber(stateValue)
			if id and (state == 1 or state == 2) then
				record.technologies[tostring(id)] = 2
				local tech = Technology:getData(id)
				if tech and not record.technology_rewards[tostring(id)] then
					local summary = applyTechnologyEffect(record, tech, id)
					record.technology_rewards[tostring(id)] = true
					log("technology reward migrated: id=%s class=%s value=%s -> %s", tostring(id), tostring(tech.Class), tostring(tech.ClassValue), tostring(summary))
				end
			end
		end
		record.technology_rewards_revision = TECHNOLOGY_REWARDS_REVISION
	end
	record.game_crystal = tonumber(record.game_crystal) or 0
	record.game_silver = tonumber(record.game_silver) or 0
	record.roguelike_status = tonumber(record.roguelike_status) or 1
	record.roguelike_nickname = record.roguelike_nickname or record.name
	record.roguelike_history_max = tonumber(record.roguelike_history_max) or 0
	if type(record.roguelike_shop_bought) ~= "table" then record.roguelike_shop_bought = {} end
	if type(record.roguelike_shop_granted) ~= "table" then record.roguelike_shop_granted = {} end
	record.roguelike_run_count = tonumber(record.roguelike_run_count) or 0
	if (record.roguelike_status == 2 or record.roguelike_status == 3) and (type(record.roguelike_run) ~= "table" or tonumber(record.roguelike_run.schema_version) ~= 1) then
		-- Old challenge skeletons had no playable run.  Show the first-run
		-- nickname/start flow again instead of leaving an empty dead lobby.
		record.roguelike_status = 1
	end
	if type(record.roguelike_run) == "table" and tonumber(record.roguelike_run.schema_version) == 1 and record.roguelike_run.active then
		record.game_silver = tonumber(record.roguelike_run.sliver) or record.game_silver
	end
	-- Old saves predate the restored tutorial and keep their normal room start.
	if record.tutorial_enabled == nil then
		record.tutorial_enabled = false
	end
	return record
end

local function levelInfosText(record)
	local parts = {}
	for chapter = 1, 10 do
		local completed = 0
		if record and record.level_nodes then
			completed = tonumber(record.level_nodes[chapter]) or 0
		end
		parts[#parts + 1] = string.format("%d-%d-0", chapter, completed)
	end
	return table.concat(parts, "|") .. "|"
end

local function recordStoryVictory(record, chapter, node)
	if not record or not chapter or not node then
		return
	end
	ensureProgress(record)
	local group = Level_Group:getData(chapter)
	local total = group and group.LevelLink and #group.LevelLink or node
	local completed = math.max(record.level_nodes[chapter], math.min(node, total))
	if completed == record.level_nodes[chapter] then
		log("story victory did not add progress for chapter %s (already %s)", tostring(chapter), tostring(completed))
		return
	end
	record.level_nodes[chapter] = completed
	log("story progress saved: chapter %s node %s -> completed=%s/%s", tostring(chapter), tostring(node), tostring(completed), tostring(total))

	-- The original game unlocks challenge mode once the story is cleared.
	local storyComplete = true
	for chapterId = 1, 10 do
		local chapterGroup = Level_Group:getData(chapterId)
		local chapterTotal = chapterGroup and chapterGroup.LevelLink and #chapterGroup.LevelLink or 0
		if (tonumber(record.level_nodes[chapterId]) or 0) < chapterTotal then
			storyComplete = false
			break
		end
	end
	if storyComplete and tonumber(record.roguelike_unlock) ~= 1 then
		record.roguelike_unlock = 1
		log("story cleared locally: challenge mode unlocked for %s", tostring(record.name))
	end
	saveAccountStore()
end

local function createAccount(username, password)
	local salt = utils.GetRandomString(12)
	local record = {
		name = username,
		salt = salt,
		hash = makePasswordHash(username, password, salt),
		id = 100001 + #accounts,
		roguelike_unlock = 0,
		tutorial_enabled = true
	}
	ensureProgress(record)
	accounts[#accounts + 1] = record
	lastAccountName = username
	saveAccountStore()
	return record
end

local function buildAccountInfo()
	local info = {}
	for k, v in pairs(account) do
		info[k] = v
	end
	if currentAccount then
		info.aid = currentAccount.id
		info.nickname = currentAccount.name
		info.gold = currentAccount.gold
		info.technology_points = currentAccount.technology_points
		info.san = currentAccount.san
		info.diary_record = currentAccount.diary_record
		for i = 1, #TECHNOLOGY_PLAYER_FIELDS do
			local field = TECHNOLOGY_PLAYER_FIELDS[i]
			info[field] = currentAccount[field] or account[field]
		end
		if currentAccount.tutorial_enabled then
			if #currentAccount.guide_groups > 0 then
				info.story_flag = table.concat(currentAccount.guide_groups, ",") .. ","
			else
				info.story_flag = ""
			end
		else
			-- Legacy pre-tutorial accounts already skipped the opening.
			info.story_flag = "1,2,3,4,5,6,7,8,9,10,11,"
		end
	end
	return info
end

loadAccountStore()
for i = 1, #accounts do
	ensureProgress(accounts[i])
end
if #accounts > 0 then
	saveAccountStore()
end
print("[offline] local accounts loaded: " .. tostring(#accounts))

local function snapshotPersistentPlayerState(record)
	if not record then
		return
	end
	ensureProgress(record)
	if Global.PlayerInfo then
		record.gold = tonumber(Global.PlayerInfo.PlayerGlod) or record.gold
		record.technology_points = tonumber(Global.PlayerInfo.PlayerTechnologypoints) or record.technology_points
		record.san = tonumber(Global.PlayerInfo.san) or record.san
		record.diary_record = tostring(Global.PlayerInfo.diary_record or record.diary_record)
	end
	record.red_diamond = tonumber(Global.red_diamond) or record.red_diamond
	record.yellow_diamond = tonumber(Global.yellow_diamond) or record.yellow_diamond
	record.blue_diamond = tonumber(Global.blue_diamond) or record.blue_diamond
	if Global.NpcList and type(Global.NpcList.pet_info) == "table" then
		local ids = {}
		for petId, value in pairs(Global.NpcList.pet_info) do
			if value ~= nil then
				ids[#ids + 1] = tonumber(petId) or petId
			end
		end
		table.sort(ids, function(a, b) return tonumber(a) < tonumber(b) end)
		record.pets = ids
	end
	log("snapshot saved for %s: gold=%s tech=%s san=%s red=%s yellow=%s blue=%s pets=%s", tostring(record.name), tostring(record.gold), tostring(record.technology_points), tostring(record.san), tostring(record.red_diamond), tostring(record.yellow_diamond), tostring(record.blue_diamond), table.concat(record.pets, ","))
end

-- Original Room_Door entries. Diary entries (Class 3) come first in the local
-- sequence already used by v8. Class 1 prompts and Class 2 gifts follow.
-- Event 9 stores a diary-list ("1,2,3,4") that OpenDoorEvent cannot index as a
-- single diary, so that server-only entry is omitted.
local DOOR_STORY_SEQUENCE = { 4, 5, 12, 10, 11, 1, 2, 3, 6, 7, 8 }
-- Room_Cthulhu text events 2..7 (Language 71..76), then event 10 (shop).
-- Event 1 has an empty Value/Res and no visible text, so it is omitted.
local CTHULHU_STORY_SEQUENCE = { 2, 3, 4, 5, 6, 7, 10 }

local function storyEventIsDone(record, eventId)
	for i = 1, #record.story_events_done do
		if tonumber(record.story_events_done[i]) == eventId then
			return true
		end
	end
	return false
end

local function cthulhuEventIsDone(record, eventId)
	for i = 1, #record.cthulhu_events_done do
		if tonumber(record.cthulhu_events_done[i]) == eventId then
			return true
		end
	end
	return false
end

local function queueNextStoryEvent(record)
	if not record then
		return
	end
	ensureProgress(record)
	if (tonumber(record.pending_story_event) or 0) > 0 then
		return
	end
	for i = 1, #DOOR_STORY_SEQUENCE do
		local eventId = DOOR_STORY_SEQUENCE[i]
		if not storyEventIsDone(record, eventId) then
			record.pending_story_event = eventId
			record.pending_story_kind = "door"
			record.pending_story_san_applied = false
			saveAccountStore()
			log("queued next door story event %s", tostring(eventId))
			return
		end
	end
	for i = 1, #CTHULHU_STORY_SEQUENCE do
		local eventId = CTHULHU_STORY_SEQUENCE[i]
		if not cthulhuEventIsDone(record, eventId) then
			record.pending_story_event = eventId
			record.pending_story_kind = "cthulhu"
			record.pending_story_san_applied = false
			saveAccountStore()
			log("queued next Cthulhu story event %s", tostring(eventId))
			return
		end
	end
	log("all local door and Cthulhu events have been delivered")
end

local function buildPetInfos(record)
	if Global.LoginType == 2 and Offline.buildChallengePetInfos then
		return Offline.buildChallengePetInfos(record)
	end
	local result = {}
	if not record or type(record.pets) ~= "table" then
		return result
	end
	for i = 1, #record.pets do
		local petId = tonumber(record.pets[i])
		local value = petId and Npc:getData(petId) or nil
		if value then
			local lockGroup = record.pet_skills and record.pet_skills[tostring(petId)] or nil
			local statGroup = record.pet_stats and record.pet_stats[tostring(petId)] or nil
			result[#result + 1] = {
				pet_id = petId,
				pet_lock1 = tonumber(lockGroup and (lockGroup[1] or lockGroup["1"])) or 0,
				pet_lock2 = tonumber(lockGroup and (lockGroup[2] or lockGroup["2"])) or 0,
				pet_lock3 = tonumber(lockGroup and (lockGroup[3] or lockGroup["3"])) or 0,
				pet_status = tonumber(value.Status) or 0,
				pet_trainning_group = 0,
				pet_trainning_id = 0,
				pet_time = 0,
				pet_success_rate = 0,
				pet_stamina = tonumber(statGroup and (statGroup.stamina or statGroup["stamina"])) or tonumber(value.Stamina) or 0,
				pet_force = tonumber(statGroup and (statGroup.force or statGroup["force"])) or tonumber(value.Force) or 0,
				pet_lucky = tonumber(statGroup and (statGroup.lucky or statGroup["lucky"])) or tonumber(value.Lucky) or 0,
				pet_intelligence = tonumber(statGroup and (statGroup.intelligence or statGroup["intelligence"])) or tonumber(value.Intelligence) or 0,
				pet_satiation = tonumber(statGroup and (statGroup.satiation or statGroup["satiation"])) or tonumber(value.FoodSatiation) or 0,
				pet_record_value = 0,
				roguelike_hp = tonumber(value.Roguelike_Hp) or 0,
				roguelike_atk = tonumber(value.Roguelike_Atk) or 0,
				roguelike_star = tonumber(value.Roguelike_MaxStar) or 0,
				roguelike_count = 1
			}
		end
	end
	return result
end

local function nextRandom(state)
	return (state * 1103515245 + 12345) % 2147483648
end

local function parseCsvNumbers(text)
	local result = {}
	for part in string.gmatch(tostring(text or ""), "[^,]+") do
		local n = tonumber(part)
		if n ~= nil then
			result[#result + 1] = n
		end
	end
	return result
end

-- Build deterministic local level-clear rewards from the original LootID tables.
-- Monster kill drops are not generated yet; only the fixed level-clear loot is used.
local function buildLevelRewards(record, chapter, node)
	local groupInfo = Level_Group:getData(chapter)
	local levelId = nil
	if groupInfo and groupInfo.LevelLink then
		levelId = groupInfo.LevelLink[node]
	end
	levelId = levelId or Global.GameLevel
	local level = levelId and Level:getData(tonumber(levelId)) or nil
	if not level then
		return {}
	end
	local rewards = {}
	local state = (tonumber(record.id) or 1) * 131 + (tonumber(chapter) or 1) * 977 + (tonumber(node) or 1) * 131
	for groupIdText in string.gmatch(tostring(level.LootID or ""), "%d+") do
		local group = LootGroup:getData(tonumber(groupIdText))
		if group then
			state = nextRandom(state)
			local roll = state / 2147483648 * 100
			if roll < tonumber(group.Odds or 0) then
				local itemIds = parseCsvNumbers(group.Item)
				local totalWeight = 0
				for i = 1, #itemIds do
					local entry = LootGroup_Item:getData(itemIds[i])
					totalWeight = totalWeight + (entry and tonumber(entry.Weight) or 0)
				end
				if totalWeight > 0 then
					state = nextRandom(state)
					local pick = state / 2147483648 * totalWeight
					local chosen = nil
					for i = 1, #itemIds do
						local entry = LootGroup_Item:getData(itemIds[i])
						if entry then
							pick = pick - tonumber(entry.Weight or 0)
							if pick < 0 then
								chosen = entry
								break
							end
						end
					end
					if chosen then
						local counts = parseCsvNumbers(chosen.NumInterval)
						if #counts > 0 then
							state = nextRandom(state)
							local count = counts[(state % #counts) + 1]
							rewards[#rewards + 1] = {
								item_type = tonumber(chosen.Type) or 1,
								item_id = tonumber(chosen.ItemID) or 0,
								item_count = count,
								monster_group = 0
							}
						end
					end
				end
			end
		end
	end
	return rewards
end

-- Class-2 Room_Door entries store a LootGroup id in Value; roll that group
-- locally for the door gift's common_items list.
local function buildDoorRewards(record, eventId, groupId)
	local group = LootGroup:getData(tonumber(groupId))
	local rewards = {}
	if not group then
		return rewards
	end
	local state = (tonumber(record.id) or 1) * 131 + tonumber(eventId or 1) * 977
	state = nextRandom(state)
	local roll = state / 2147483648 * 100
	if roll >= tonumber(group.Odds or 0) then
		return rewards
	end
	local itemIds = parseCsvNumbers(group.Item)
	local totalWeight = 0
	for i = 1, #itemIds do
		local entry = LootGroup_Item:getData(itemIds[i])
		totalWeight = totalWeight + (entry and tonumber(entry.Weight) or 0)
	end
	if totalWeight <= 0 then
		return rewards
	end
	state = nextRandom(state)
	local pick = state / 2147483648 * totalWeight
	local chosen = nil
	for i = 1, #itemIds do
		local entry = LootGroup_Item:getData(itemIds[i])
		if entry then
			pick = pick - tonumber(entry.Weight or 0)
			if pick < 0 then
				chosen = entry
				break
			end
		end
	end
	if chosen then
		local counts = parseCsvNumbers(chosen.NumInterval)
		if #counts > 0 then
			state = nextRandom(state)
			rewards[#rewards + 1] = {
				item_type = tonumber(chosen.Type) or 1,
				item_id = tonumber(chosen.ItemID) or 0,
				item_count = counts[(state % #counts) + 1],
				monster_group = 0
			}
		end
	end
	return rewards
end

local function energyHub(record)
	if Global.LoginType == 2 and Offline.challengeEnergyHub then
		return Offline.challengeEnergyHub(record)
	end
	local hub = {
		active_skill1 = record and record.active_skill1 or 0,
		active_skill2 = record and record.active_skill2 or 0,
		skillpoints = record and tonumber(record.talent_points) or 0,
		actioninterval = 6,
		hpup = 50,
		attack = 10,
		energyup = 150,
		initenergy = 30,
		energyregain = 5,
		normalatk = 507,
		crit = 0,
		a_add = 0,
		b_add = 0,
		c_add = 0,
		c_sub = 0,
		d_add = 0,
		d_sub = 0,
		e_sub = 1,
		skill = "",
		current_hp = 50
	}
	if record then
		ensureProgress(record)
		local statFields = { [1] = "actioninterval", [7] = "hpup", [9] = "attack", [100] = "energyup", [102] = "initenergy", [103] = "energyregain" }
		local unlockedSkills = {}
		for idText, rankValue in pairs(record.talent_ranks) do
			local rank = tonumber(rankValue) or 0
			local info = M_SkillPointsInfo:getData(tonumber(idText))
			if info and rank > 0 then
				local values = parseCsvNumbers(info.Value)
				if tonumber(info.ResultClass) == 3 then
					local field = statFields[tonumber(info.SupplementClass)]
					if field then
						for i = 1, math.min(rank, #values) do
							hub[field] = hub[field] + values[i]
						end
					end
				else
					-- ResultClass 1/2/4 unlock a Skill id at each rank. These ids
					-- must be sent in energy_hub.skill; BattleView adds them as
					-- passive skills (heal, shields, on-hit effects, ...).
					local skillId = values[math.min(rank, #values)]
					if skillId then
						unlockedSkills[#unlockedSkills + 1] = tostring(skillId)
					end
				end
			end
		end
		table.sort(unlockedSkills, function(a, b) return tonumber(a) < tonumber(b) end)
		hub.skill = table.concat(unlockedSkills, ",")
	end
	return hub
end

local function buildSkillPointList(record)
	local result = {}
	if not record or type(record.talent_ranks) ~= "table" then
		return result
	end
	for idText, rankValue in pairs(record.talent_ranks) do
		local id = tonumber(idText)
		local rank = tonumber(rankValue) or 0
		if id and rank > 0 then
			result[#result + 1] = { skill_id = id, skill_point = rank }
		end
	end
	return result
end

--------------------------------------------------------------------------
-- Roguelike (challenge mode) local server.
--
-- The challenge client uses two protocol families.  World messages 5138..5154
-- are answered with 7660..7674; the in-run event loop uses the separate
-- client2rog/rog2c channel 20002..20008 <-> 25002..25008.  All state below is
-- per account and separate from the story save (pets, talents, currencies).
--------------------------------------------------------------------------

local deliver

local CFG_CHALLENGE_AREA_ORDER = { 1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 13, 14, 20, 30, 35, 40, 45, 50, 55, 60, 65, 70, 75, 100 }

local function rlLog(fmt, ...)
	log("challenge: " .. string.format(fmt, ...))
end

local function rlNumbers(text)
	local result = {}
	for part in string.gmatch(tostring(text or ""), "%-?%d+") do
		result[#result + 1] = tonumber(part)
	end
	return result
end

local function rlSplitList(text)
	local result = {}
	for part in string.gmatch(tostring(text or ""), "[^,]+") do
		if part ~= "" then result[#result + 1] = part end
	end
	return result
end

local function rlGetRun(record)
	local run = record and record.roguelike_run
	if type(run) == "table" and tonumber(run.schema_version) == 1 then
		return run
	end
	return nil
end

local function rlSave(record)
	if not record then return end
	local run = rlGetRun(record)
	if run then
		record.game_silver = tonumber(run.sliver) or 0
	end
	saveAccountStore()
end

local function rlAdvanceRng(state, bound)
	state = tonumber(state) or 123456789
	state = (state * 48271) % 2147483647
	if state <= 0 then state = 1 end
	if bound and bound > 1 then
		return state, (state % bound) + 1
	end
	return state, 1
end

local function rlRand(run, bound)
	local state, pick = rlAdvanceRng(run.rng_state, bound)
	run.rng_state = state
	return pick
end

local function rlAccountRand(record, bound)
	local state, pick = rlAdvanceRng(record.roguelike_shop_rng, bound)
	record.roguelike_shop_rng = state
	return pick
end

local function rlBaseCat()
	return {
		hpup = 50,
		current_hp = 50,
		attack = 10,
		energyup = 150,
		initenergy = 30,
		energyregain = 5,
		normalatk = 507,
		actioninterval = 6,
		crit = 0,
		talent_ranks = {}
	}
end

local function rlPetInfo(petId)
	return Npc:getData(tonumber(petId))
end

local function rlNewPetEntry(petId)
	local info = rlPetInfo(petId)
	if not info then return nil end
	return {
		id = tonumber(petId),
		count = 1,
		hp = tonumber(info.Roguelike_Hp) or 50,
		atk = tonumber(info.Roguelike_Atk) or 10,
		lock1 = 0,
		lock2 = 0,
		lock3 = 0
	}
end

local function rlAddPetCopy(run, petId)
	petId = tonumber(petId)
	local key = tostring(petId)
	local entry = run.pets[key]
	if entry and (tonumber(entry.count) or 0) > 0 then
		entry.count = (tonumber(entry.count) or 1) + 1
		return entry
	end
	if not entry then
		entry = rlNewPetEntry(petId)
		if not entry then return nil end
		run.pets[key] = entry
		local found = false
		for i = 1, #run.pet_order do
			if tonumber(run.pet_order[i]) == petId then found = true break end
		end
		if not found then run.pet_order[#run.pet_order + 1] = petId end
	else
		local fresh = rlNewPetEntry(petId)
		if not fresh then return nil end
		for k, v in pairs(fresh) do entry[k] = v end
	end
	return entry
end

local function rlRemovePetCopy(run, petId)
	petId = tonumber(petId) or tonumber(petId)
	local entry = petId and run.pets[tostring(petId)] or nil
	if not entry or (tonumber(entry.count) or 0) <= 0 then return nil end
	local count = tonumber(entry.count) or 1
	if count > 1 then
		entry.count = count - 1
		return entry.count
	end
	entry.count = 0
	return 0
end

local function rlLivePet(run, petId)
	local entry = run and run.pets and run.pets[tostring(tonumber(petId) or petId)]
	if entry and (tonumber(entry.count) or 0) > 0 then return entry end
	return nil
end

local function rlCountLivePets(run)
	local total = 0
	for _, entry in pairs(run.pets or {}) do
		total = total + (tonumber(entry.count) or 0)
	end
	return total
end

local function rlPickExistingPet(run, preferred)
	preferred = tonumber(preferred)
	if preferred and rlLivePet(run, preferred) then return preferred end
	for i = 1, #(run.pet_order or {}) do
		local petId = tonumber(run.pet_order[i])
		if petId and rlLivePet(run, petId) then return petId end
	end
	return nil
end

local function rlPickUiPet(run, field, preferred)
	preferred = tonumber(preferred)
	if preferred and rlLivePet(run, preferred) then return preferred end
	local list = run.initial_pet_ids or run.pet_order or {}
	local bestId, bestValue = nil, nil
	for i = 1, #list do
		local petId = tonumber(list[i])
		local entry = petId and rlLivePet(run, petId) or nil
		if entry then
			local value = tonumber(entry[field]) or 0
			if bestId == nil or value < bestValue then
				bestId, bestValue = petId, value
			end
		end
	end
	if bestId then return bestId end
	return rlPickExistingPet(run, nil)
end

local function rlEmptyPetSlot(entry)
	for i = 1, 3 do
		if (tonumber(entry["lock" .. i]) or 0) == 0 then return i end
	end
	return nil
end

local function rlUsedPetSlots(entry)
	local n = 0
	for i = 1, 3 do
		if (tonumber(entry["lock" .. i]) or 0) ~= 0 then n = n + 1 end
	end
	return n
end

local function rlGemAllowed(ability, petId)
	if not ability or not ability.NpcCan then return false end
	for i = 1, #ability.NpcCan do
		local allowed = tonumber(ability.NpcCan[i])
		if allowed == 0 or allowed == tonumber(petId) then return true end
	end
	return false
end

-- Choose the pet and the 1..3 slot for a GemAbility reward.  Preferred pet
-- and old slot let the purchase/select packet use the same target that was
-- shown in the offer card.
local function rlPlanGem(run, gemId, preferredPet, preferredOldGem)
	local ability = Gem_ability:getData(tonumber(gemId))
	if not ability then return nil end
	local eligible = {}
	for i = 1, #(run.pet_order or {}) do
		local petId = tonumber(run.pet_order[i])
		local entry = petId and rlLivePet(run, petId) or nil
		if entry and rlGemAllowed(ability, petId) then
			eligible[#eligible + 1] = petId
		end
	end
	if #eligible == 0 then return nil end
	local target = nil
	preferredPet = tonumber(preferredPet)
	if preferredPet then
		for i = 1, #eligible do
			if eligible[i] == preferredPet then target = preferredPet break end
		end
	end
	if not target then
		local withEmpty, sameClass = {}, {}
		for i = 1, #eligible do
			local entry = run.pets[tostring(eligible[i])]
			if rlEmptyPetSlot(entry) then withEmpty[#withEmpty + 1] = eligible[i] end
			for slot = 1, 3 do
				local currentGem = tonumber(entry["lock" .. slot]) or 0
				local oldAbility = currentGem ~= 0 and Gem_ability:getData(currentGem) or nil
				if oldAbility and ability.Roguelike_Class ~= nil and oldAbility.Roguelike_Class == ability.Roguelike_Class then
					sameClass[#sameClass + 1] = eligible[i]
					break
				end
			end
		end
		local pool = #withEmpty > 0 and withEmpty or (#sameClass > 0 and sameClass or eligible)
		target = pool[#pool > 1 and rlRand(run, #pool) or 1]
	end
	local entry = run.pets[tostring(target)]
	local index, oldGem = nil, 0
	preferredOldGem = tonumber(preferredOldGem)
	if preferredOldGem and preferredOldGem ~= 0 then
		for i = 1, 3 do
			if (tonumber(entry["lock" .. i]) or 0) == preferredOldGem then index = i oldGem = preferredOldGem break end
		end
	end
	if not index then
		index = rlEmptyPetSlot(entry)
		oldGem = 0
	end
	if not index then
		for i = 1, 3 do
			local currentGem = tonumber(entry["lock" .. i]) or 0
			local oldAbility = currentGem ~= 0 and Gem_ability:getData(currentGem) or nil
			if oldAbility and ability.Roguelike_Class ~= nil and oldAbility.Roguelike_Class == ability.Roguelike_Class then
				index, oldGem = i, currentGem
				break
			end
		end
	end
	if not index then
		index = preferredPet and 1 or rlRand(run, 3)
		oldGem = tonumber(entry["lock" .. index]) or 0
	end
	return {
		petId = target,
		index = index,
		oldGemId = oldGem,
		newGemId = tonumber(gemId),
		gemStatus = oldGem == 0 and 1 or 2
	}
end

local function rlChangeTalent(run, skillId, delta)
	local info = M_SkillPointsInfo:getData(tonumber(skillId))
	if not info then return nil, nil end
	run.cat.talent_ranks = run.cat.talent_ranks or {}
	local key = tostring(skillId)
	local oldRank = tonumber(run.cat.talent_ranks[key]) or 0
	local maxRank = tonumber(info.MaxPoints) or 0
	local newRank = math.max(0, math.min(maxRank, oldRank + (tonumber(delta) or 0)))
	if newRank == oldRank then return oldRank, oldRank end
	local beforeHp = rlBuildChallengeHub and nil
	local oldHub = nil
	-- rlBuildChallengeHub is assigned below; this branch only runs after loading.
	oldHub = rlBuildChallengeHub(run)
	run.cat.talent_ranks[key] = newRank > 0 and newRank or nil
	local newHub = rlBuildChallengeHub(run)
	if delta > 0 and newHub.hpup > oldHub.hpup then
		run.cat.current_hp = math.min(newHub.hpup, (tonumber(run.cat.current_hp) or oldHub.hpup) + (newHub.hpup - oldHub.hpup))
	end
	run.cat.current_hp = math.max(0, math.min(newHub.hpup, tonumber(run.cat.current_hp) or newHub.hpup))
	return oldRank, newRank
end

local RL_STAT_FIELDS = { [1] = "actioninterval", [7] = "hpup", [9] = "attack", [100] = "energyup", [102] = "initenergy", [103] = "energyregain" }

-- Build the same energy_hub structure as the world server, but from the
-- challenge-only talent ranks.  Result classes follow M_SkillPointsInfo:
-- 1 passive, 2 active, 3 base stat, 4 normal-attack replacement.
function rlBuildChallengeHub(run)
	if type(run) == "table" and type(run.cat) == "table" and type(run.cat.talent_ranks) == "table" then
		local ranks = run.cat.talent_ranks
	else
		run = { cat = rlBaseCat(), pets = {}, pet_order = {}, initial_pet_ids = {} }
	end
	local cat = run.cat or rlBaseCat()
	local hub = {
		active_skill1 = 0, active_skill2 = 0, skillpoints = 0,
		actioninterval = 6, hpup = 50, attack = 10, energyup = 150,
		initenergy = 30, energyregain = 5, normalatk = 507, crit = 0,
		a_add = 0, b_add = 0, c_add = 0, c_sub = 0, d_add = 0, d_sub = 0, e_sub = 1,
		skill = "", current_hp = tonumber(cat.current_hp) or 50
	}
	local ids = {}
	for idText in pairs(cat.talent_ranks or {}) do
		local id = tonumber(idText)
		if id then ids[#ids + 1] = id end
	end
	table.sort(ids)
	local active, passive = {}, {}
	for i = 1, #ids do
		local skillId = ids[i]
		local rank = tonumber(cat.talent_ranks[tostring(skillId)]) or 0
		local info = M_SkillPointsInfo:getData(skillId)
		local values = info and rlNumbers(info.Value) or {}
		local resultClass = info and tonumber(info.ResultClass) or 0
		if rank > 0 and #values > 0 then
			if resultClass == 3 then
				local field = RL_STAT_FIELDS[tonumber(info.SupplementClass)]
				if field and hub[field] ~= nil then
					for n = 1, math.min(rank, #values) do hub[field] = hub[field] + (tonumber(values[n]) or 0) end
				end
			elseif resultClass == 4 then
				hub.normalatk = tonumber(values[math.min(rank, #values)]) or hub.normalatk
			elseif resultClass == 2 then
				-- HingeModel.active_skill* stores the M_SkillPointsInfo id (the
				-- talent row), not the Skill.Value.  BattleView resolves the
				-- actual active Skill id through M_SkillPointsInfo:getData(...).
				active[#active + 1] = skillId
			else
				for n = 1, math.min(rank, #values) do
					if (tonumber(values[n]) or 0) > 0 then passive[#passive + 1] = tonumber(values[n]) end
				end
			end
		end
	end
	table.sort(passive)
	table.sort(active)
	hub.skill = table.concat(passive, ",")
	if #active >= 2 then
		hub.active_skill1 = active[#active - 1]
		hub.active_skill2 = active[#active]
	elseif #active == 1 then
		hub.active_skill1 = active[1]
	end
	hub.hpup = math.max(1, math.floor(hub.hpup))
	hub.current_hp = math.max(0, math.min(hub.hpup, tonumber(cat.current_hp) or hub.hpup))
	return hub
end

local function rlPushCat(record, run, talentId, addValue)
	if not (Global and Global.PlayerInfo) then return end
	local hub = rlBuildChallengeHub(run)
	if talentId then
		local rank = tonumber(run.cat.talent_ranks[tostring(talentId)]) or 0
		deliver(7675, { skill_id = tonumber(talentId), add_value = addValue or 0, skill_point = rank })
	end
	deliver(7676, { energy_hub = hub })
end

function Offline.challengeEnergyHub(record)
	local run = rlGetRun(record)
	if not run then
		return rlBuildChallengeHub({ cat = rlBaseCat(), pets = {}, pet_order = {}, initial_pet_ids = {} })
	end
	return rlBuildChallengeHub(run)
end

function Offline.buildChallengePetInfos(record)
	local result = {}
	local run = rlGetRun(record)
	if not run then return result end
	for i = 1, #(run.pet_order or {}) do
		local petId = tonumber(run.pet_order[i])
		local entry = petId and rlLivePet(run, petId) or nil
		local info = petId and rlPetInfo(petId) or nil
		if entry and info then
			result[#result + 1] = {
				pet_id = petId,
				pet_lock1 = tonumber(entry.lock1) or 0,
				pet_lock2 = tonumber(entry.lock2) or 0,
				pet_lock3 = tonumber(entry.lock3) or 0,
				pet_status = 0,
				pet_trainning_group = 0,
				pet_trainning_id = 0,
				pet_time = 0,
				pet_success_rate = 0,
				pet_stamina = tonumber(info.Stamina) or 0,
				pet_force = tonumber(info.Force) or 0,
				pet_lucky = tonumber(info.Lucky) or 0,
				pet_intelligence = tonumber(info.Intelligence) or 0,
				pet_satiation = tonumber(info.FoodSatiation) or 0,
				pet_record_value = 0,
				roguelike_hp = tonumber(entry.hp) or tonumber(info.Roguelike_Hp) or 50,
				roguelike_atk = tonumber(entry.atk) or tonumber(info.Roguelike_Atk) or 10,
				roguelike_star = tonumber(info.Roguelike_MaxStar) or 0,
				roguelike_count = tonumber(entry.count) or 1
			}
		end
	end
	return result
end

local function rlCreateRun(record)
	local seedSource = tonumber(record.id) or 1
	local runCount = (tonumber(record.roguelike_run_count) or 0) + 1
	record.roguelike_run_count = runCount
	local seed = ((os.time() % 2147483646) + seedSource * 104729 + runCount * 7919 + (tonumber(record.roguelike_history_max) or 0) * 17) % 2147483646 + 1
	local run = {
		schema_version = 1,
		active = true,
		settled = false,
		sub_status = 0,
		current_level = 0,
		history_max_level = tonumber(record.roguelike_history_max) or 0,
		refresh_count = 0,
		san = 50,
		sliver = 0,
		crystal_earned = 0,
		cards = {},
		events = {},
		area_id = 1,
		event_id = 0,
		combat_level_id = 0,
		merchant_offers = {},
		merchant_goods = {},
		merchant_purchased = {},
		merchant_discount = 1,
		mystery_id = 0,
		mystery_level_id = 0,
		rest_npc_id = 0,
		pending_battle = nil,
		pets = {},
		pet_order = {},
		initial_pet_ids = {},
		rng_state = seed,
		cat = rlBaseCat()
	}
	for i = 1, #(record.pets or {}) do
		local petId = tonumber(record.pets[i])
		if petId and rlPetInfo(petId) and not run.pets[tostring(petId)] then
			local entry = rlNewPetEntry(petId)
			if entry then
				run.pets[tostring(petId)] = entry
				run.pet_order[#run.pet_order + 1] = petId
				run.initial_pet_ids[#run.initial_pet_ids + 1] = petId
			end
		end
	end
	if #run.pet_order == 0 then
		for _, petId in ipairs({ 3, 6, 7 }) do
			local entry = rlAddPetCopy(run, petId)
			if entry then
				run.initial_pet_ids[#run.initial_pet_ids + 1] = petId
			end
		end
	end
	run.area_id = CFG_CHALLENGE_AREA_ORDER[1]
	record.roguelike_run = run
	record.roguelike_status = 2
	record.game_silver = 0
	return run
end

local function rlAreaForDepth(depth)
	local index = (tonumber(depth) or 0) + 1
	if index < 1 then index = 1 end
	if index > #CFG_CHALLENGE_AREA_ORDER then return CFG_CHALLENGE_AREA_ORDER[#CFG_CHALLENGE_AREA_ORDER] end
	return CFG_CHALLENGE_AREA_ORDER[index]
end

local function rlArea(run)
	local areaId = tonumber(run.area_id) or rlAreaForDepth(run.current_level)
	local area = Roguelike_Level:getData(areaId)
	if not area then
		run.area_id = rlAreaForDepth(run.current_level)
		area = Roguelike_Level:getData(run.area_id)
	end
	return area, tonumber(run.area_id)
end

local function rlRewardItem(rewardId)
	return Roguelike_RewardItem:getData(tonumber(rewardId))
end

local function rlGetMerchantRowForReward(rewardId)
	for rowId, row in pairs(Roguelike_Merchant.datas or {}) do
		if tonumber(row.Goods) == tonumber(rewardId) and tonumber(row.ID) == tonumber(rowId) then return row, tonumber(rowId) end
	end
	return nil, nil
end

local function rlShuffledCopy(list)
	local copy = {}
	for i = 1, #list do copy[i] = list[i] end
	for i = #copy, 2, -1 do
		local j = math.random(i)
		copy[i], copy[j] = copy[j], copy[i]
	end
	return copy
end

-- Gem cards are the permanent collection shown by the crystal shop.  The
-- shipped base config lists the starting collection (7,7,7,8,8,10); shop
-- purchases append newly unlocked cards to that weighted list.
local function rlGemCardPool(record)
	local pool = {}
	local cfg = M_BaseInfoCFG and M_BaseInfoCFG.getData and M_BaseInfoCFG:getData("Roguelike_initcard") or nil
	local txt = cfg and cfg.Value or "7,7,7,8,8,10"
	for _, id in ipairs(rlNumbers(txt)) do
		local item = rlRewardItem(id)
		if item and tonumber(item.Class) == 1 then pool[#pool + 1] = id end
	end
	local bought = {}
	for k in pairs(record.roguelike_shop_bought or {}) do local n = tonumber(k) if n then bought[#bought + 1] = n end end
	table.sort(bought)
	for i = 1, #bought do
		local granted = tonumber((record.roguelike_shop_granted or {})[tostring(bought[i])])
		local item = granted and rlRewardItem(granted) or nil
		if item and tonumber(item.Class) == 1 then
			for n = 1, 10 do pool[#pool + 1] = granted end
		end
	end
	if #pool == 0 then
		for _, id in ipairs({ 7, 7, 7, 8, 8, 10 }) do pool[#pool + 1] = id end
	end
	return pool
end

local function rlCardPoolForGroup(record, run, groupId)
	local ids = {}
	if groupId == 1 then
		return rlGemCardPool(record), true
	elseif groupId == 2 then
		for id = 200, 238 do
			local item = rlRewardItem(id)
			local cv = item and tonumber(item.ClassValue) or nil
			local info = cv and M_SkillPointsInfo:getData(cv) or nil
			local rank = info and tonumber((run.cat.talent_ranks or {})[tostring(cv)]) or 0
			if item and tonumber(item.Class) == 2 and info and rank < (tonumber(info.MaxPoints) or 0) then ids[#ids + 1] = id end
		end
	elseif groupId == 3 then
		for id = 500, 508 do
			local item = rlRewardItem(id)
			if item and tonumber(item.Class) == 3 and rlPetInfo(item.ClassValue) then ids[#ids + 1] = id end
		end
	elseif groupId == 4 then
		for _, id in ipairs({ 400, 401 }) do
			local item = rlRewardItem(id)
			if item then ids[#ids + 1] = id end
		end
	end
	return ids, false
end

local function rlPickRewardIds(record, run, groups, count, excluded)
	local result = {}
	if type(groups) ~= "table" or #groups == 0 then groups = { 1, 2, 3, 4 } end
	excluded = excluded or {}
	for slot = 1, count do
		local picked = nil
		for attempt = 1, 80 do
			local groupId = tonumber(groups[rlRand(run, #groups)] or 1)
			local pool, weighted = rlCardPoolForGroup(record, run, groupId)
			if #pool > 0 then
				local rewardId = pool[rlRand(run, #pool)]
				if rewardId and not excluded[rewardId] and not (weighted and false) then
					picked = rewardId
					break
				end
			end
		end
		if not picked then
			-- All groups exhausted (for example every cat talent is maxed).
			for g = 1, 4 do
				local pool = rlCardPoolForGroup(record, run, g)
				for i = 1, #pool do
					if not excluded[pool[i]] then picked = pool[i] break end
				end
				if picked then break end
			end
		end
		if not picked then break end
		excluded[picked] = true
		result[#result + 1] = picked
	end
	return result
end

local function rlEncodeCard(run, rewardId)
	local item = rlRewardItem(rewardId)
	if not item then return nil end
	local card = { cardId = tonumber(rewardId), npcId = 0, newGemId = 0, oldGemId = 0 }
	local class = tonumber(item.Class) or 0
	local cv = tonumber(item.ClassValue) or 0
	if class == 1 then
		local plan = rlPlanGem(run, cv)
		if not plan then return nil end
		card.npcId, card.newGemId, card.oldGemId = plan.petId, plan.newGemId, plan.oldGemId
	elseif class == 4 then
		card.npcId = rlPickUiPet(run, "hp") or 0
	elseif class == 5 then
		card.npcId = rlPickUiPet(run, "atk") or 0
	end
	return string.format("%d-%d-%d-%d", card.cardId, card.npcId or 0, card.newGemId or 0, card.oldGemId or 0)
end

local function rlParseCard(text)
	local a, b, c, d = tostring(text or ""):match("^%s*(%-?%d+)%-(%-?%d+)%-(%-?%d+)%-(%-?%d+)%s*$")
	if not a then return nil end
	return { cardId = tonumber(a), npcId = tonumber(b), newGemId = tonumber(c), oldGemId = tonumber(d) }
end

local function rlGenerateCards(record, run, groups, excluded)
	local blocked = {}
	for k, v in pairs(excluded or {}) do blocked[k] = v end
	local ids = rlPickRewardIds(record, run, groups, 3, blocked)
	local cards, used = {}, {}
	for i = 1, #ids do
		local encoded = rlEncodeCard(run, ids[i])
		if encoded then cards[#cards + 1] = encoded used[ids[i]] = true end
	end
	-- If a pool shrank after choices above, fill the remaining slots with any
	-- valid reward so the client always receives exactly three cards.
	local guard = 0
	while #cards < 3 and guard < 20 do
		guard = guard + 1
		local extras = rlPickRewardIds(record, run, { 3, 4, 2, 1 }, 1, blocked)
		local rewardId = extras[1]
		if not rewardId or used[rewardId] then break end
		local encoded = rlEncodeCard(run, rewardId)
		if encoded then cards[#cards + 1] = encoded used[rewardId] = true blocked[rewardId] = true end
	end
	return cards
end

-- Apply one reward item to the challenge-only state.  This is shared by card
-- selection, merchant purchases and mystery gifts so every path uses the same
-- currency/attribute rules.
local function rlApplyReward(record, run, rewardId, opts)
	opts = opts or {}
	local item = rlRewardItem(rewardId)
	if not item then return nil end
	local class = tonumber(item.Class) or 0
	local cv = tonumber(item.ClassValue) or 0
	if class == 1 then
		local plan = rlPlanGem(run, cv, opts.preferredPet, opts.preferredOldGem)
		if not plan then return nil end
		local entry = run.pets[tostring(plan.petId)]
		if not entry then return nil end
		entry["lock" .. plan.index] = plan.newGemId
		return {
			class = 1, petId = plan.petId, index = plan.index,
			oldGemId = plan.oldGemId, newGemId = plan.newGemId, gemStatus = plan.gemStatus
		}
	elseif class == 2 then
		local oldRank, newRank = rlChangeTalent(run, cv, 1)
		if not oldRank or newRank == oldRank then return nil end
		return { class = 2, talentId = cv, oldRank = oldRank, newRank = newRank, petId = 0 }
	elseif class == 3 then
		local entry = rlAddPetCopy(run, cv)
		if not entry then return nil end
		return { class = 3, petId = cv, npcId = cv }
	elseif class == 4 then
		local petId = rlPickUiPet(run, "hp", opts.preferredPet)
		local entry = petId and rlLivePet(run, petId) or nil
		if not entry then return nil end
		local delta = math.max(1, cv)
		entry.hp = (tonumber(entry.hp) or 50) + delta
		return { class = 4, petId = petId, delta = delta, newValue = entry.hp }
	elseif class == 5 then
		local petId = rlPickUiPet(run, "atk", opts.preferredPet)
		local entry = petId and rlLivePet(run, petId) or nil
		if not entry then return nil end
		local delta = math.max(1, cv)
		entry.atk = (tonumber(entry.atk) or 10) + delta
		return { class = 5, petId = petId, delta = delta, newValue = entry.atk }
	elseif class == 6 then
		run.sliver = math.max(0, (tonumber(run.sliver) or 0) + cv)
		return { class = 6, delta = cv, silver = run.sliver, petId = 0 }
	elseif class == 7 then
		run.san = math.max(0, math.min(100, (tonumber(run.san) or 0) + cv))
		return { class = 7, delta = cv, san = run.san, petId = 0 }
	elseif class == 8 then
		local delta = math.max(1, cv)
		record.game_crystal = (tonumber(record.game_crystal) or 0) + delta
		run.crystal_earned = (tonumber(run.crystal_earned) or 0) + delta
		return { class = 8, delta = delta, crystal = record.game_crystal, petId = 0 }
	end
	return nil
end

local function rlSyncClient(record, run)
	if not (Global and run) then return end
	Global.game_silver = tonumber(run.sliver) or 0
	Global.Roguilike_San = tonumber(run.san) or 0
	if record then Global.game_crystal = tonumber(record.game_crystal) or 0 end
end

local function rlRefreshChallengeEconomics()
	if ChallengeView and type(ChallengeView.RefreshEconomics) == "function" then
		pcall(ChallengeView.RefreshEconomics)
	end
end

local function rlEventChoices(run, area)
	local result = {}
	local candidates = {}
	for i = 1, 9 do
		local weight = tonumber(area and area.Weight and area.Weight[i]) or 0
		if weight > 0 then candidates[#candidates + 1] = { index = i, weight = weight } end
	end
	for slot = 1, 3 do
		local total = 0
		for i = 1, #candidates do total = total + candidates[i].weight end
		if total <= 0 then break end
		local roll = rlRand(run, total)
		local picked = 1
		for i = 1, #candidates do
			roll = roll - candidates[i].weight
			if roll <= 0 then picked = i break end
		end
		result[#result + 1] = 600 + candidates[picked].index
		table.remove(candidates, picked)
	end
	-- The shipped tables always have at least three positive entries.  Keep a
	-- safe fallback for a malformed/partial data table.
	local fallback = { 607, 608, 609 }
	local n = 1
	while #result < 3 do
		result[#result + 1] = fallback[n]
		n = n + 1
	end
	return result
end

local function rlChooseMysteryId(run, area)
	local list = area and area.Mystery or {}
	if type(list) ~= "table" or #list == 0 then return 1 end
	for attempt = 1, 8 do
		local raw = tonumber(list[#list > 1 and rlRand(run, #list) or 1]) or 1
		-- The first four table rows are story-like mysteries 1..4.  Rows 5..10
		-- in Roguelike_Level map to the shipped tables 100..105.
		local id = raw >= 5 and (raw + 95) or raw
		if Roguelike_Mystery:getData(id) then return id end
	end
	for i = 1, #list do
		local raw = tonumber(list[i]) or 1
		local id = raw >= 5 and (raw + 95) or raw
		if Roguelike_Mystery:getData(id) then return id end
	end
	return 1
end

local RL_EVENT_LEVEL_FIELDS = {
	[604] = "EliteLevel1", [605] = "EliteLevel2", [606] = "EliteLevel3",
	[607] = "ComLevel1", [608] = "ComLevel2", [609] = "ComLevel3"
}

local function rlEventLevel(run, eventType)
	local area = rlArea(run)
	local field = RL_EVENT_LEVEL_FIELDS[tonumber(eventType)]
	local list = field and area and area[field] or nil
	if type(list) == "table" and #list > 0 then
		local levelId = tonumber(list[#list > 1 and rlRand(run, #list) or 1])
		if levelId and Level:getData(levelId) then return levelId end
	end
	for _, otherField in pairs(RL_EVENT_LEVEL_FIELDS) do
		local alt = area and area[otherField] or nil
		if type(alt) == "table" then
			for i = 1, #alt do
				local levelId = tonumber(alt[i])
				if levelId and Level:getData(levelId) then return levelId end
			end
		end
	end
	return nil
end

local function rlBattleRewards(run, eventId)
	local elite = tonumber(eventId) and tonumber(eventId) >= 604 and tonumber(eventId) <= 606
	local depth = tonumber(run.current_level) or 0
	local silver = (elite and 20 or 10) + depth * 2
	local san = elite and 2 or 1
	run.pending_reward_preview = nil
	return {
		{ item_type = 1, item_id = 10, item_count = silver },
		{ item_type = 1, item_id = 11, item_count = san }
	}
end

local function rlGenerateMerchantOffers(record, run, area)
	local groups = area and area.Merchant_Reward or { 1, 1, 2, 3 }
	local ids = rlPickRewardIds(record, run, groups, #groups, {})
	run.merchant_offers = {}
	run.merchant_goods = {}
	run.merchant_purchased = {}
	run.merchant_discount = 1
	local parts = {}
	for i = 1, #ids do
		local rewardId = ids[i]
		local row, rowId = rlGetMerchantRowForReward(rewardId)
		if row and rowId then
			local item = rlRewardItem(rewardId)
			local class = item and tonumber(item.Class) or 0
			local cv = item and tonumber(item.ClassValue) or 0
			local offer = {
				rowId = rowId, rewardId = rewardId,
				price = tonumber(row.Price) or 0,
				moneyClass = tonumber(row.MoneyClass) or 10,
				npcId = 0, newGemId = 0, oldGemId = 0
			}
			if class == 1 then
				local plan = rlPlanGem(run, cv)
				if not plan then offer = nil end
				if offer then
					offer.npcId, offer.newGemId, offer.oldGemId = plan.petId, plan.newGemId, plan.oldGemId
				end
			elseif class == 4 then
				offer.npcId = rlPickUiPet(run, "hp") or 0
			elseif class == 5 then
				offer.npcId = rlPickUiPet(run, "atk") or 0
			end
			if offer then
				run.merchant_offers[#run.merchant_offers + 1] = offer
				run.merchant_goods[tostring(rowId)] = {
					rewardId = rewardId, npcId = offer.npcId,
					newGemId = offer.newGemId, oldGemId = offer.oldGemId
				}
				parts[#parts + 1] = string.format("%d-%d-%d-%d", rowId, offer.npcId or 0, offer.newGemId or 0, offer.oldGemId or 0)
			end
		end
	end
	return table.concat(parts, ",")
end

local function rlFindMerchantOffer(run, rowId)
	rowId = tonumber(rowId)
	for i = 1, #(run.merchant_offers or {}) do
		if tonumber(run.merchant_offers[i].rowId) == rowId then return run.merchant_offers[i], i end
	end
	return nil, nil
end

local function rlFindCard(run, cardId)
	cardId = tonumber(cardId)
	for i = 1, #(run.cards or {}) do
		local card = rlParseCard(run.cards[i])
		if card and card.cardId == cardId then return card, i end
	end
	return nil, nil
end

local function rlStartBattle(record, run, levelId)
	levelId = tonumber(levelId)
	if not levelId or not Level:getData(levelId) then
		log("challenge battle rejected: invalid level %s", tostring(levelId))
		deliver(7660, { result = 2 })
		return
	end
	local pending = run.pending_battle
	if not pending or tonumber(pending.level_id) ~= levelId or type(run.cards) ~= "table" or #run.cards < 3 then
		local area = rlArea(run)
		local elite = tonumber(run.event_id) and tonumber(run.event_id) >= 604 and tonumber(run.event_id) <= 606
		local groups = elite and (area and area.EliteReward) or (area and area.ComReward) or { 1, 2, 3, 4 }
		run.card_groups = groups
		run.cards = rlGenerateCards(record, run, groups)
		pending = {
			level_id = levelId,
			event_id = tonumber(run.event_id) or 0,
			rewards = rlBattleRewards(run, run.event_id)
		}
		run.pending_battle = pending
	end
	run.combat_level_id = levelId
	run.sub_status = 5
	rlSave(record)
	log("challenge battle enter: area=%s level=%s depth=%s hp=%s cards=%s rewards=%s", tostring(run.area_id), tostring(levelId), tostring(run.current_level), tostring(run.cat.current_hp), table.concat(run.cards, "|"), tostring(#(pending.rewards or {})))
	deliver(7660, {
		result = 1,
		level_id = levelId,
		card_id_1 = run.cards[1] or "",
		card_id_2 = run.cards[2] or "",
		card_id_3 = run.cards[3] or "",
		dp_monster_items = {},
		dp_level_items = pending.rewards or {},
		join_type = 0,
		current_hp = tonumber(run.cat.current_hp) or 0,
		trigger_event_id = 0
	})
end

local function rlEnsureRngSource(record)
	if not record.roguelike_shop_rng then
		record.roguelike_shop_rng = ((os.time() % 2147483000) + (tonumber(record.id) or 1) * 7919) % 2147483646 + 1
	end
end

Offline.roguelike = Offline.roguelike or {}
Offline.roguelike.getRun = function(record) return rlGetRun(record or currentAccount) end
Offline.roguelike.buildHub = rlBuildChallengeHub

local function rlOfferEvents(record, run)
	local area = rlArea(run)
	run.events = rlEventChoices(run, area)
	run.event_id = 0
	run.pending_battle = nil
	run.merchant_offers = {}
	run.merchant_goods = {}
	run.merchant_purchased = {}
	run.sub_status = 2
	rlSave(record)
	log("challenge event offers: area=%s depth=%s events=%s", tostring(run.area_id), tostring(run.current_level), table.concat(run.events, ","))
	deliver(25002, { area_id = run.area_id, event_id = { run.events[1], run.events[2], run.events[3] } })
end

local function rlSettle(record, run, reason)
	if not record or not run then return 0 end
	if run.settled then
		return tonumber(record.game_crystal) or 0
	end
	local clearBase = tonumber(Common:getData("Roguelike_ClearBase").Value) or 1
	local clearDiv = tonumber(Common:getData("Roguelike_ClearValue1").Value) or 10
	local clearBonus = tonumber(Common:getData("Roguelike_ClearValue2").Value) or 2
	local depth = tonumber(run.current_level) or 0
	local oldBest = tonumber(run.history_max_level) or tonumber(record.roguelike_history_max) or 0
	local extra = math.max(0, depth - oldBest)
	local award = math.floor(clearBase * depth / clearDiv + extra * clearBonus)
	record.game_crystal = (tonumber(record.game_crystal) or 0) + award
	run.crystal_earned = (tonumber(run.crystal_earned) or 0) + award
	record.roguelike_history_max = math.max(tonumber(record.roguelike_history_max) or 0, depth)
	record.roguelike_status = 3
	run.settled = true
	run.active = false
	run.sub_status = 9
	run.pending_battle = nil
	run.cards = {}
	run.settlement = { reason = reason or "give_up", award = award, total = record.game_crystal, depth = depth, old_best = oldBest }
	rlSave(record)
	log("challenge settled (%s): depth=%s oldBest=%s award=%s totalCrystal=%s", tostring(reason), tostring(depth), tostring(oldBest), tostring(award), tostring(record.game_crystal))
	return record.game_crystal
end

local function rlHandleBalance(record, run, msg)
	if not record or not run or run.settled or type(run.pending_battle) ~= "table" then
		deliver(7661, { result = 2 })
		return
	end
	local pending = run.pending_battle
	if tonumber(msg.level_id) ~= tonumber(pending.level_id) then
		log("challenge balance rejected: level %s != pending %s", tostring(msg.level_id), tostring(pending.level_id))
		deliver(7661, { result = 2 })
		return
	end
	local hub = rlBuildChallengeHub(run)
	local hp = tonumber(msg.current_hp) or tonumber(run.cat.current_hp) or hub.hpup
	run.cat.current_hp = math.max(0, math.min(hub.hpup, math.floor(hp + 0.5)))
	if tonumber(msg.sucess) == 1 then
		run.current_level = (tonumber(run.current_level) or 0) + 1
		for i = 1, #(pending.rewards or {}) do
			local reward = pending.rewards[i]
			if tonumber(reward.item_type) == 1 then
				local itemId, count = tonumber(reward.item_id), tonumber(reward.item_count) or 0
				if itemId == 10 then
					run.sliver = (tonumber(run.sliver) or 0) + count
				elseif itemId == 11 then
					run.san = math.max(0, math.min(100, (tonumber(run.san) or 0) + count))
				elseif itemId == 9 then
					record.game_crystal = (tonumber(record.game_crystal) or 0) + count
					run.crystal_earned = (tonumber(run.crystal_earned) or 0) + count
				end
			end
		end
		run.pending_battle = nil
		run.refresh_count = 0
		run.sub_status = 1
		run.combat_level_id = 0
		rlSave(record)
		log("challenge battle won: level=%s depth=%s hp=%s/%s silver=%s san=%s rewards=%s", tostring(msg.level_id), tostring(run.current_level), tostring(run.cat.current_hp), tostring(hub.hpup), tostring(run.sliver), tostring(run.san), tostring(#(pending.rewards or {})))
		deliver(7661, { result = 1 })
		rlSyncClient(record, run)
	else
		run.event_id = 0
		local total = rlSettle(record, run, "battle_fail")
		log("challenge battle lost: level=%s depth=%s hp=%s crystalTotal=%s", tostring(msg.level_id), tostring(run.current_level), tostring(run.cat.current_hp), tostring(total))
		deliver(7661, { result = 1 })
		deliver(7665, { result = 1, crystal_count = total })
		rlRefreshChallengeEconomics()
	end
end

local function rlHandleSelectCard(record, run, msg)
	if not record or not run or run.settled or tonumber(run.sub_status) ~= 1 then
		deliver(7662, { result = 2, card_id = tonumber(msg.card_id) or 0, pet_id = 0 })
		return
	end
	local card = rlFindCard(run, msg.card_id)
	if not card then
		log("challenge card rejected: card %s is not in current offers", tostring(msg.card_id))
		deliver(7662, { result = 2, card_id = tonumber(msg.card_id) or 0, pet_id = 0 })
		return
	end
	local applied = rlApplyReward(record, run, card.cardId, { preferredPet = card.npcId, preferredOldGem = card.oldGemId })
	if not applied then
		log("challenge card rejected: cannot apply reward %s", tostring(card.cardId))
		deliver(7662, { result = 2, card_id = card.cardId, pet_id = 0 })
		return
	end
	run.cards = {}
	run.refresh_count = 0
	run.sub_status = 0
	run.event_id = 0
	rlSave(record)
	log("challenge card selected: id=%s class=%s pet=%s depth=%s silver=%s san=%s", tostring(card.cardId), tostring(applied.class), tostring(applied.petId), tostring(run.current_level), tostring(run.sliver), tostring(run.san))
	deliver(7662, { result = 1, card_id = card.cardId, pet_id = applied.petId or 0 })
	if applied.class == 1 then
		deliver(7666, {
			pet_id = applied.petId, gem_stutas = applied.gemStatus or 1,
			index = applied.index, replace_new_skill = applied.newGemId
		})
	elseif applied.class == 2 then
		rlPushCat(record, run, applied.talentId, 1)
	end
	rlSyncClient(record, run)
end

local function rlHandleRefresh(record, run)
	if not record or not run or run.settled or tonumber(run.sub_status) ~= 1 then
		deliver(7667, { result = 2 })
		return
	end
	local price = tonumber(Common:getData("Roguelike_SilverBase").Value) or 5
	local cost = ((tonumber(run.refresh_count) or 0) + 1) * price
	if (tonumber(run.sliver) or 0) < cost then
		log("challenge refresh rejected: silver %s < cost %s", tostring(run.sliver), tostring(cost))
		deliver(7667, { result = 6 })
		return
	end
	local area = rlArea(run)
	local excluded = {}
	for i = 1, #(run.cards or {}) do
		local card = rlParseCard(run.cards[i])
		if card then excluded[card.cardId] = true end
	end
	local newCards = rlGenerateCards(record, run, run.card_groups or (area and area.ComReward) or { 1, 2, 3, 4 }, excluded)
	if #newCards < 3 then
		log("challenge refresh rejected: card pool exhausted")
		deliver(7667, { result = 5 })
		return
	end
	run.sliver = (tonumber(run.sliver) or 0) - cost
	run.refresh_count = (tonumber(run.refresh_count) or 0) + 1
	run.cards = newCards
	rlSave(record)
	log("challenge cards refreshed: cost=%s remainingSilver=%s count=%s offers=%s", tostring(cost), tostring(run.sliver), tostring(run.refresh_count), table.concat(newCards, "|"))
	deliver(7667, { result = 1, card_id_1 = newCards[1] or "", card_id_2 = newCards[2] or "", card_id_3 = newCards[3] or "" })
	rlSyncClient(record, run)
end

local function rlHandleGiveUp(record, run)
	if not record or not run or run.settled then
		if record and run and run.settled then
			deliver(7665, { result = 1, crystal_count = tonumber(record.game_crystal) or 0 })
		else
			deliver(7665, { result = 2, crystal_count = tonumber(record and record.game_crystal) or 0 })
		end
		return
	end
	local reason = type(run.pending_battle) == "table" and "battle_abandon" or "give_up"
	local total = rlSettle(record, run, reason)
	deliver(7665, { result = 1, crystal_count = total })
	rlRefreshChallengeEconomics()
end

local function rlHandleShopStatus(record)
	local ids = {}
	if record then
		for k in pairs(record.roguelike_shop_bought or {}) do
			local id = tonumber(k)
			local row = id and Roguelike_Shop:getData(id) or nil
			if row and tonumber(row.Page) == 1 then ids[#ids + 1] = id end
		end
	end
	table.sort(ids)
	local parts = {}
	for i = 1, #ids do parts[i] = tostring(ids[i]) end
	deliver(7670, { buy_items = table.concat(parts, ",") })
end

local function rlHandleShopBuy(record, msg)
	local itemId = tonumber(msg.item_id) or 0
	local row = Roguelike_Shop:getData(itemId)
	local function fail()
		deliver(7668, { result = 2, item_id = itemId, random_reward_id = 0 })
	end
	if not record or not row or tonumber(row.Page) ~= 1 then fail() return end
	local key = tostring(itemId)
	if record.roguelike_shop_bought[key] then fail() return end
	local price = tonumber(row.Price) or 0
	if (tonumber(record.game_crystal) or 0) < price then fail() return end
	local class = tonumber(row.Class) or 0
	local nums = rlNumbers(row.ClassValue)
	local granted = nil
	if class == 1 then
		granted = nums[1]
	elseif class == 3 and #nums > 0 then
		rlEnsureRngSource(record)
		granted = nums[#nums > 1 and rlAccountRand(record, #nums) or 1]
	end
	local reward = granted and rlRewardItem(granted) or nil
	if not reward then fail() return end
	record.game_crystal = (tonumber(record.game_crystal) or 0) - price
	record.roguelike_shop_bought[key] = true
	record.roguelike_shop_granted[key] = granted
	saveAccountStore()
	log("challenge crystal shop bought: item=%s cost=%s grantedReward=%s crystal=%s", tostring(itemId), tostring(price), tostring(granted), tostring(record.game_crystal))
	deliver(7668, { result = 1, item_id = itemId, random_reward_id = granted })
	Global.game_crystal = tonumber(record.game_crystal) or 0
	rlRefreshChallengeEconomics()
end

local function rlIsMysterySelect(eventType)
	eventType = tonumber(eventType)
	return eventType == 7 or eventType == 2 or eventType == 3
end

local function rlMysteryValueAllowed(eventType, value, list, run)
	eventType, value = tonumber(eventType), tonumber(value) or 0
	if eventType == 2 then
		return value == 0 or rlLivePet(run, value) ~= nil
	elseif eventType == 3 then
		if value == 0 then return true end
		return M_SkillPointsInfo:getData(value) ~= nil and (tonumber((run.cat.talent_ranks or {})[tostring(value)]) or 0) > 0
	elseif eventType == 7 then
		for i = 1, #(list or {}) do
			if tonumber(list[i]) == value then return rlRewardItem(value) ~= nil end
		end
		return false
	end
	return false
end

local function rlResolveMysteryEvent(record, run, eventType, value, ctx)
	eventType, value = tonumber(eventType) or 0, tonumber(value) or 0
	if eventType == 7 or eventType == 8 then
		local applied = rlApplyReward(record, run, value, {})
		ctx.rewardResults = ctx.rewardResults or {}
		ctx.rewardResults[#ctx.rewardResults + 1] = applied
		if applied and applied.class == 2 then
			ctx.catChanged = true
			ctx.lastTalent = applied.talentId
			ctx.talentDelta = 1
		end
		return value
	elseif eventType == 2 or eventType == 4 then
		rlRemovePetCopy(run, value)
		return value
	elseif eventType == 3 or eventType == 5 then
		local oldRank, newRank = rlChangeTalent(run, value, -1)
		if oldRank and newRank < oldRank then
			ctx.catChanged = true
			ctx.lastTalent = value
			ctx.talentDelta = -1
		end
		return value
	elseif eventType == 6 then
		local cost = math.max(0, value)
		run.sliver = math.max(0, (tonumber(run.sliver) or 0) - cost)
		ctx.cost = cost
		return run.sliver
	elseif eventType == 9 then
		local n = math.max(0, value)
		local chance = (ctx.cost and ctx.cost > 0 and n < 100) and n or 100
		local success = chance >= 100 or rlRand(run, 100) <= chance
		if success then
			local gain = (ctx.cost and ctx.cost > 0) and (ctx.cost * 3) or n
			run.sliver = (tonumber(run.sliver) or 0) + gain
		end
		return run.sliver
	elseif eventType == 10 then
		local hub = rlBuildChallengeHub(run)
		local change = math.floor(hub.hpup * value / 100)
		local hp = (tonumber(run.cat.current_hp) or hub.hpup) + change
		run.cat.current_hp = math.max(1, math.min(hub.hpup, hp))
		ctx.hpChanged = true
		return value
	elseif eventType == 1 then
		local levelId = value
		if not Level:getData(levelId) then
			levelId = rlEventLevel(run, 607) or rlEventLevel(run, 604)
		end
		run.mystery_level_id = tonumber(levelId) or 0
		ctx.hasLevel = true
		return tonumber(levelId) or value
	elseif eventType == 0 then
		return value
	end
	return value
end

local function rlRollMysteryOption(record, run, optionId, suppliedValue)
	optionId = tonumber(optionId)
	if optionId ~= 1 and optionId ~= 2 then return nil end
	local data = Roguelike_Mystery:getData(tonumber(run.mystery_id))
	if not data then return nil end
	local prefix = optionId == 1 and "Option1" or "Option2"
	local primaryClass = tonumber(data[prefix .. "Class"])
	local primaryValues = data[prefix .. "Value1"] or {}
	local secondaryClass = tonumber(data[prefix .. "a"])
	local secondaryValues = data[prefix .. "aValue1"] or {}
	local selectSlot = nil
	if rlIsMysterySelect(primaryClass) then selectSlot = "primary" end
	if not selectSlot and rlIsMysterySelect(secondaryClass) then selectSlot = "secondary" end
	local chosen = tonumber(suppliedValue) or 0
	if selectSlot == "primary" and not rlMysteryValueAllowed(primaryClass, chosen, primaryValues, run) then return nil end
	if selectSlot == "secondary" and not rlMysteryValueAllowed(secondaryClass, chosen, secondaryValues, run) then return nil end
	local eventInfos = {}
	local ctx = {}
	local function emit(eventType, candidates, isSelect)
		if not eventType or eventType == 0 then return end
		local value = 0
		if isSelect then
			value = chosen
		elseif type(candidates) == "table" and #candidates > 0 then
			value = tonumber(candidates[#candidates > 1 and rlRand(run, #candidates) or 1]) or 0
		end
		local responseValue = rlResolveMysteryEvent(record, run, eventType, value, ctx)
		eventInfos[#eventInfos + 1] = { event_type = tonumber(eventType), custom_value = tonumber(responseValue) or 0 }
	end
	emit(primaryClass, primaryValues, selectSlot == "primary")
	emit(secondaryClass, secondaryValues, selectSlot == "secondary")
	local sanAlter = data.SANAlter
	local delta = 0
	if type(sanAlter) == "table" then delta = tonumber(sanAlter[optionId]) or 0 end
	if tonumber(run.mystery_id) == 4 then delta = -delta end
	run.san = math.max(0, math.min(100, (tonumber(run.san) or 0) + delta))
	if not ctx.hasLevel then run.mystery_level_id = 0 end
	run.sub_status = ctx.hasLevel and 8 or 0
	return { result = 1, option_id = optionId, custom_value = chosen, event_infos = eventInfos }, ctx, delta
end

local function rlHandleMysterySelect(record, run, msg)
	if not record or not run or run.settled or tonumber(run.sub_status) ~= 6 then
		deliver(25008, { result = 2, option_id = tonumber(msg.option_id) or 0, custom_value = tonumber(msg.custom_value) or 0, event_infos = {} })
		return
	end
	local response, ctx, delta = rlRollMysteryOption(record, run, msg.option_id, msg.custom_value)
	if not response then
		log("challenge mystery rejected: id=%s option=%s value=%s", tostring(run.mystery_id), tostring(msg.option_id), tostring(msg.custom_value))
		deliver(25008, { result = 2, option_id = tonumber(msg.option_id) or 0, custom_value = tonumber(msg.custom_value) or 0, event_infos = {} })
		return
	end
	rlSave(record)
	local infoText = {}
	for i = 1, #response.event_infos do
		infoText[#infoText + 1] = string.format("%s:%s", tostring(response.event_infos[i].event_type), tostring(response.event_infos[i].custom_value))
	end
	log("challenge mystery chosen: id=%s option=%s sanDelta=%s san=%s silver=%s nextStatus=%s events=%s", tostring(run.mystery_id), tostring(response.option_id), tostring(delta), tostring(run.san), tostring(run.sliver), tostring(run.sub_status), table.concat(infoText, ","))
	rlSyncClient(record, run)
	deliver(25008, response)
	if ctx.catChanged then rlPushCat(record, run, ctx.lastTalent, ctx.talentDelta or 0) end
	rlSyncClient(record, run)
end

local function rlHandleMerchantBuy(record, run, msg)
	local function fail(reason)
		log("challenge merchant buy rejected: %s", tostring(reason))
		deliver(25006, { result = 2, merchant_index = tonumber(msg.merchant_index) or 0, pet_id = tonumber(msg.pet_id) or 0, rog_san = tonumber(run and run.san) or 0, rog_silver = tonumber(run and run.sliver) or 0 })
	end
	if not record or not run or run.settled or tonumber(run.sub_status) ~= 3 then fail("state") return end
	local offer = rlFindMerchantOffer(run, msg.merchant_index)
	if not offer then fail("unknown offer") return end
	if run.merchant_purchased[tostring(offer.rowId)] then fail("already bought") return end
	local row = Roguelike_Merchant:getData(tonumber(offer.rowId))
	if not row then fail("unknown merchant row") return end
	local discount = tonumber(run.merchant_discount) or 1
	local price = math.floor((tonumber(row.Price) or 0) * discount + 0.5)
	local moneyClass = tonumber(row.MoneyClass) or 10
	local oldSliver, oldSan = tonumber(run.sliver) or 0, tonumber(run.san) or 0
	if moneyClass == 10 then
		if (tonumber(run.sliver) or 0) < price then fail("silver") return end
		run.sliver = (tonumber(run.sliver) or 0) - price
	elseif moneyClass == 11 then
		if (tonumber(run.san) or 0) < price then fail("san") return end
		run.san = (tonumber(run.san) or 0) - price
	else
		fail("currency")
		return
	end
	local reward = rlRewardItem(row.Goods)
	if not reward then fail("reward") return end
	local preferredPet = tonumber(msg.pet_id)
	if not preferredPet or preferredPet == 0 then preferredPet = tonumber(offer.npcId) or 0 end
	local applied = rlApplyReward(record, run, row.Goods, { preferredPet = preferredPet, preferredOldGem = offer.oldGemId })
	if not applied then
		run.sliver, run.san = oldSliver, oldSan
		fail("apply")
		return
	end
	run.merchant_purchased[tostring(offer.rowId)] = true
	-- Rec_25006 treats a successful purchase as the end of this merchant
	-- event; its callback closes MerchantEventUI.  Mirror that state so the
	-- next request_event starts a fresh set of three choices.
	run.sub_status = 0
	rlSave(record)
	log("challenge merchant bought: row=%s reward=%s price=%s currency=%s pet=%s silver=%s san=%s", tostring(offer.rowId), tostring(row.Goods), tostring(price), tostring(moneyClass), tostring(applied.petId), tostring(run.sliver), tostring(run.san))
	if applied.class == 1 then
		deliver(7666, {
			pet_id = applied.petId, gem_stutas = applied.gemStatus or 1,
			index = applied.index, replace_new_skill = applied.newGemId
		})
	end
	deliver(25006, {
		result = 1, merchant_index = offer.rowId, pet_id = applied.petId or 0,
		rog_san = tonumber(run.san) or 0, rog_silver = tonumber(run.sliver) or 0
	})
	if applied.class == 2 then rlPushCat(record, run, applied.talentId, 1) end
	rlSyncClient(record, run)
	rlRefreshChallengeEconomics()
end

local function rlHandleRest(record, run, msg)
	local function fail()
		deliver(25007, { result = 2, option_id = tonumber(msg.option_id) or 0, san_value = tonumber(run and run.san) or 0 })
	end
	if not record or not run or run.settled or tonumber(run.sub_status) ~= 7 then fail() return end
	local optionId = tonumber(msg.option_id)
	local hub = rlBuildChallengeHub(run)
	local response = { result = 1, option_id = optionId, san_value = tonumber(run.san) or 0, cat_current_hp = tonumber(run.cat.current_hp) or hub.current_hp }
	if optionId == 1 then
		local heal = math.ceil(hub.hpup * 0.5)
		run.cat.current_hp = math.min(hub.hpup, (tonumber(run.cat.current_hp) or 0) + heal)
		response.cat_current_hp = run.cat.current_hp
		response.pet_id, response.pet_hp, response.pet_atk = 0, 0, 0
		log("challenge rest: cat healed by %s -> %s/%s", tostring(heal), tostring(run.cat.current_hp), tostring(hub.hpup))
	elseif optionId == 2 then
		local petId = tonumber(run.rest_npc_id)
		local entry = petId and rlLivePet(run, petId) or nil
		if not entry then
			petId = rlPickUiPet(run, "atk")
			entry = petId and rlLivePet(run, petId) or nil
		end
		if not entry then fail() return end
		local life = tonumber(Common:getData("Roguelike_RestLife").Value) or 5
		local attack = tonumber(Common:getData("Roguelike_RestAtt").Value) or 5
		entry.hp = (tonumber(entry.hp) or 50) + life
		entry.atk = (tonumber(entry.atk) or 10) + attack
		response.pet_id, response.pet_hp, response.pet_atk = petId, entry.hp, entry.atk
		response.cat_current_hp = tonumber(run.cat.current_hp) or hub.current_hp
		log("challenge rest: pet=%s hp/atk +%s/+%s -> %s/%s", tostring(petId), tostring(life), tostring(attack), tostring(entry.hp), tostring(entry.atk))
	else
		fail()
		return
	end
	run.sub_status = 0
	rlSave(record)
	rlSyncClient(record, run)
	deliver(25007, response)
	rlPushCat(record, run, nil)
	rlSyncClient(record, run)
end

local function rlHandleRogRequest(id, msg)
	local record = currentAccount
	local run = rlGetRun(record)
	if id == 20002 then
		if not record or not run or run.settled or tonumber(record.roguelike_status) ~= 2 then log("request_event ignored (no active run)") return end
		local state = tonumber(run.sub_status) or 0
		if state == 0 then
			rlOfferEvents(record, run)
		elseif state == 2 then
			deliver(25002, { area_id = run.area_id, event_id = { run.events[1] or 0, run.events[2] or 0, run.events[3] or 0 } })
		elseif state == 5 then
			rlStartBattle(record, run, run.combat_level_id)
		elseif state == 8 then
			local levelId = tonumber(run.mystery_level_id) or 0
			if not Level:getData(levelId) then levelId = rlEventLevel(run, 607) or rlEventLevel(run, 604) end
			run.event_id = 0
			run.pending_battle = nil
			run.combat_level_id = levelId
			run.sub_status = 5
			rlSave(record)
			rlStartBattle(record, run, levelId)
		else
			log("request_event ignored in state %s", tostring(state))
		end
	elseif id == 20003 then
		if not record or not run or run.settled or tonumber(run.sub_status) ~= 2 then log("select_event rejected: state") return end
		local eventId = tonumber(msg.event_id) or 0
		local allowed = false
		for i = 1, #(run.events or {}) do if tonumber(run.events[i]) == eventId then allowed = true break end end
		if not allowed then log("select_event rejected: event %s not offered", tostring(eventId)) return end
		run.event_id = eventId
		local area = rlArea(run)
		if eventId == 601 then
			local goods = rlGenerateMerchantOffers(record, run, area)
			run.sub_status = 3
			rlSave(record)
			log("challenge event selected: merchant area=%s offers=%s", tostring(run.area_id), goods)
			deliver(25003, { event_id = 601, goods_discount = 1, goods_id = goods, area_id = run.area_id, npc_id = 0 })
		elseif eventId == 602 then
			local mysteryId = rlChooseMysteryId(run, area)
			run.mystery_id = mysteryId
			run.mystery_level_id = 0
			run.sub_status = 6
			rlSave(record)
			log("challenge event selected: mystery id=%s area=%s", tostring(mysteryId), tostring(run.area_id))
			deliver(25003, { event_id = 602, goods_discount = 0, goods_id = "", area_id = mysteryId, npc_id = 0 })
		elseif eventId == 603 then
			local npcId = rlPickUiPet(run, "atk") or 0
			run.rest_npc_id = npcId
			run.sub_status = 7
			rlSave(record)
			log("challenge event selected: rest npc=%s", tostring(npcId))
			deliver(25003, { event_id = 603, goods_discount = 0, goods_id = "", area_id = run.area_id, npc_id = npcId })
		elseif eventId >= 604 and eventId <= 609 then
			local levelId = rlEventLevel(run, eventId)
			run.combat_level_id = tonumber(levelId) or 0
			run.pending_battle = nil
			run.sub_status = 5
			rlSave(record)
			log("challenge event selected: combat type=%s level=%s area=%s", tostring(eventId), tostring(levelId), tostring(run.area_id))
			deliver(25003, { event_id = eventId, goods_discount = 0, goods_id = "", area_id = run.area_id, npc_id = 0 })
			-- The combat select_event handler only changes state; the matching
			-- battle push must follow immediately or the event panel stays up.
			rlStartBattle(record, run, levelId)
		end
	elseif id == 20004 then
		if not record or not run or run.settled or tonumber(run.sub_status) ~= 3 then deliver(25004, { result = 2 }) return end
		run.sub_status = 4
		rlSave(record)
		log("challenge merchant robbery accepted; merchant offers abandoned")
		deliver(25004, { result = 1 })
	elseif id == 20005 then
		if not record or not run or run.settled or (tonumber(run.sub_status) ~= 3 and tonumber(run.sub_status) ~= 4) then deliver(25005, { result = 2 }) return end
		run.sub_status = 0
		run.merchant_offers, run.merchant_goods, run.merchant_purchased = {}, {}, {}
		rlSave(record)
		log("challenge merchant closed")
		deliver(25005, { result = 1 })
	elseif id == 20006 then
		rlHandleMerchantBuy(record, run, msg)
	elseif id == 20007 then
		rlHandleRest(record, run, msg)
	elseif id == 20008 then
		rlHandleMysterySelect(record, run, msg)
	else
		log("unhandled roguelike channel packet %s", tostring(id))
	end
end

local function rlHandleWorldRequest(id, msg)
	local record = currentAccount
	local run = rlGetRun(record)
	if id == 5141 then
		local data = {
			result = 1, status = 0, history_max_level = record and tonumber(record.roguelike_history_max) or 0,
			current_level_count = 0, card_id_1 = "", card_id_2 = "", card_id_3 = "", refresh_count = 0,
			san = 50, nick_name = record and (record.roguelike_nickname or record.name) or ""
		}
		if run then
			data.status = tonumber(run.sub_status) or 0
			data.history_max_level = tonumber(run.history_max_level) or 0
			data.current_level_count = tonumber(run.current_level) or 0
			data.card_id_1, data.card_id_2, data.card_id_3 = run.cards and run.cards[1] or "", run.cards and run.cards[2] or "", run.cards and run.cards[3] or ""
			data.refresh_count = tonumber(run.refresh_count) or 0
			data.san = tonumber(run.san) or 0
			data.nick_name = record.roguelike_nickname or record.name
		end
		deliver(7663, data)
		return true
	elseif id == 5147 then
		if not record then deliver(7671, { result = 2 }) return true end
		ensureProgress(record)
		rlCreateRun(record)
		rlSave(record)
		log("new challenge run created: account=%s pets=%s crystal=%s historyBest=%s", tostring(record.name), tostring(#(record.roguelike_run.pet_order or {})), tostring(record.game_crystal), tostring(record.roguelike_history_max))
		deliver(7671, { result = 1 })
		return true
	elseif id == 5149 or id == 5154 then
		if record then
			local nickName = tostring(msg.nick_name or "")
			if nickName == "" then
				deliver(7673, { result = 2 })
			else
				record.roguelike_nickname = nickName
				if record.roguelike_status == 1 then record.roguelike_status = 2 end
				saveAccountStore()
				log("roguelike nickname set: %s", nickName)
				deliver(7673, { result = 1 })
				-- On the original server creating the nickname opens the first
				-- challenge immediately (Initialize is only shown after a
				-- settlement).  Auto-create so a fresh account is playable.
				if not rlGetRun(record) then
					rlCreateRun(record)
					rlSave(record)
					log("first challenge auto-created after nickname: pets=%s", tostring(#(record.roguelike_run.pet_order or {})))
					deliver(7671, { result = 1 })
				end
			end
		else
			deliver(7673, { result = 2 })
		end
		return true
	elseif id == 5142 then
		deliver(7664, { result = record and 1 or 2 })
		return true
	elseif id == 5138 then
		if record and run and not run.settled then
			local state = tonumber(run.sub_status) or 0
			if state == 5 then
				rlStartBattle(record, run, run.combat_level_id)
			elseif state == 8 then
				local levelId = tonumber(run.mystery_level_id) or 0
				if not Level:getData(levelId) then levelId = rlEventLevel(run, 607) or rlEventLevel(run, 604) end
				run.event_id = 0
				run.pending_battle = nil
				run.combat_level_id = levelId
				run.sub_status = 5
				rlSave(record)
				rlStartBattle(record, run, levelId)
			else
				log("request_battle ignored in state %s", tostring(state))
				deliver(7660, { result = 2 })
			end
		else
			deliver(7660, { result = 2 })
		end
		return true
	elseif id == 5139 then
		rlHandleBalance(record, run, msg)
		return true
	elseif id == 5140 then
		if run and not run.settled and tonumber(run.sub_status) == 6 then
			-- Mystery "select one pet to lose": the original UI selects it
			-- through ChallengeView and sends the ordinary select_card packet.
			local data = Roguelike_Mystery:getData(tonumber(run.mystery_id))
			local optionId = nil
			if data then
				for opt = 1, 2 do
					local prefix = opt == 1 and "Option1" or "Option2"
					if tonumber(data[prefix .. "Class"]) == 2 or tonumber(data[prefix .. "a"]) == 2 then optionId = opt break end
				end
			end
			local petId = tonumber(msg.pet_id) or 0
			local response
			if optionId then
				local ctx
				response, ctx = rlRollMysteryOption(record, run, optionId, petId)
				if response then
					rlSave(record)
					rlSyncClient(record, run)
					deliver(7662, { result = 1, card_id = 1, pet_id = petId })
					if ctx and ctx.catChanged then rlPushCat(record, run, ctx.lastTalent, ctx.talentDelta or 0) end
					rlSyncClient(record, run)
					log("challenge mystery lost-npc option resolved by select_card: option=%s pet=%s", tostring(optionId), tostring(petId))
					return true
				end
			end
			deliver(7662, { result = 2, card_id = 1, pet_id = petId })
			return true
		end
		rlHandleSelectCard(record, run, msg)
		return true
	elseif id == 5143 then
		rlHandleGiveUp(record, run)
		return true
	elseif id == 5144 then
		rlHandleRefresh(record, run)
		return true
	elseif id == 5145 then
		rlHandleShopBuy(record, msg)
		return true
	elseif id == 5146 then
		rlHandleShopStatus(record)
		return true
	elseif id == 5150 then
		-- ChallengeView asks for the mission/ranking list after receiving 7626.
		-- Return the current account as a one-row local ranking page.
		local nickName = record and (record.roguelike_nickname or record.name) or ""
		deliver(7674, {
			rankList = {
				{ playerId = record and record.id or 0, nickName = nickName, history_max_level = record and tonumber(record.roguelike_history_max) or 0, history_complete_time = "本地" }
			},
			selfRank = 1
		})
		return true
	end
	return false
end

Offline.roguelike = Offline.roguelike or {}
Offline.roguelike.getRun = function(record) return rlGetRun(record or currentAccount) end
Offline.roguelike.buildHub = rlBuildChallengeHub

deliver = function(id, data)
	local handler = nil
	if id >= 25000 and id < 26000 and ChallengeServerMessage then
		handler = ChallengeServerMessage["Rec_" .. tostring(id)]
	end
	if type(handler) ~= "function" then
		handler = SocketServer["Rec_" .. tostring(id)]
	end
	if type(handler) ~= "function" then
		log("no handler for %s", tostring(id))
		return
	end
	SocketServer.ParseMsgHideLoading(id)
	log("deliver %s", tostring(id))
	local ok, err = pcall(handler, data)
	if not ok then
		log("HANDLER ERROR %s: %s", tostring(id), tostring(err))
	end
end

local function route(id, msg)
	-- The challenge protocol has its own client2rog/rog2c channel and its own
	-- world packets.  Keep it isolated from all story handlers below.
	if id >= 20002 and id <= 20008 then
		rlHandleRogRequest(id, msg)
		return
	end
	if rlHandleWorldRequest(id, msg) then
		return
	end
	if id == 7401 then
		local username = msg.strAccountName or ""
		local password = msg.strPassword or ""
		local isRegister = tonumber(msg.accRegister) == 1
		if isRegister then
			local existing = findAccount(username)
			if existing then
				log("register rejected: duplicate name %s", username)
				deliver(9002, { type = 7 })
			else
				local record = createAccount(username, password)
				currentAccount = record
				BattleControlCS:WriteInPlayerprefsByName("Accound", username)
				BattleControlCS:WriteInPlayerprefsByName("Pwd", "")
				log("local account created: %s (id=%s)", username, tostring(record.id))
				deliver(9002, {
					type = 9,
					strGateUrl = "local:0",
					strToken = "local-" .. tostring(record.id),
					strAccountName = username,
					strPassword = password,
					u32AccountID = record.id,
					unique_id = 1
				})
			end
		else
			local record = findAccount(username)
			if not record then
				log("login rejected: account not found %s", username)
				deliver(9002, { type = 8 })
			elseif not passwordMatches(record, password) then
				log("login rejected: wrong password for %s", username)
				deliver(9002, { type = 2 })
			else
				currentAccount = record
				lastAccountName = username
				BattleControlCS:WriteInPlayerprefsByName("Accound", username)
				BattleControlCS:WriteInPlayerprefsByName("Pwd", "")
				log("local login accepted: %s (id=%s)", username, tostring(record.id))
				deliver(9002, {
					type = 1,
					strGateUrl = "local:0",
					strToken = "local-" .. tostring(record.id),
					strAccountName = username,
					strPassword = password,
					u32AccountID = record.id,
					unique_id = 1
				})
			end
		end
	elseif id == 5001 then
		deliver(7501, {
			result = 1,
			game_version = Global.GAME_VERSION,
			game_crystal = currentAccount and currentAccount.game_crystal or 0,
			game_silver = currentAccount and currentAccount.game_silver or 0,
			roguelike_status = currentAccount and currentAccount.roguelike_status or 1,
			player_id = currentAccount and currentAccount.id or account.aid,
			game_roguelike_unlock = currentAccount and tonumber(currentAccount.roguelike_unlock) or 0
		})
	elseif id == 5137 then
		deliver(7659, { result = 1 })
	elseif id == 5003 then
		deliver(7503, {
			packet_id = 7503,
			account_info = buildAccountInfo(),
			monster_count = 0,
			pass_level_time = 0
		})
	elseif id == 5113 then
		local record = currentAccount
		deliver(7626, {
			pet_info = buildPetInfos(record),
			red_diamond = record and record.red_diamond or 0,
			yellow_diamond = record and record.yellow_diamond or 0,
			blue_diamond = record and record.blue_diamond or 0,
			gem_time = 0,
			gem_success = 0
		})
	elseif id == 5112 then
		deliver(7625, {
			energy_hub = energyHub(currentAccount),
			skill_point = buildSkillPointList(currentAccount)
		})
	elseif id == 5124 then
		deliver(7640, { fd_info = currentAccount and currentAccount.foods or {} })
	elseif id == 5131 then
		local techInfos = {}
		local unlocked = currentAccount and currentAccount.technologies or {}
		for id in pairs(Technology.datas) do
			local state = tonumber(unlocked[tostring(id)]) or 0
			techInfos[#techInfos + 1] = {
				technology_id = id,
				is_unlock = (state == 1 or state == 2) and state or 0,
				unlock_process = state == 2 and 10 or 0
			}
		end
		deliver(7648, { th_infos = techInfos })
	elseif id == 5132 then
		local record = currentAccount
		local unlockId = tonumber(msg.unlock_id)
		local tech = unlockId and Technology:getData(unlockId) or nil
		if record and tech then
			ensureProgress(record)
			local cost = tonumber(tech.Expend) or 0
			local points = tonumber(record.technology_points) or 0
			local previousState = tonumber(record.technologies[tostring(unlockId)]) or 0
			if previousState ~= 1 and previousState ~= 2 and points >= cost then
				record.technology_points = points - cost
				-- Offline research completes immediately.  Store the completed
				-- state (not just "started") so relogin shows it as finished.
				record.technologies[tostring(unlockId)] = 2
				local triggerType = tonumber(tech.Class) or 0
				local triggerValue = tonumber(tech.ClassValue) or 0
				local rewardSummary = "already applied"
				if not record.technology_rewards[tostring(unlockId)] then
					-- Apply the same effect types the original ContinueAll
					-- handles: locks/unlocks, gem rooms, workers, food capacity,
					-- pets, talent points and training cap.  Persist the durable
					-- result once; triggerType/Value refresh the live session.
					rewardSummary = applyTechnologyEffect(record, tech, unlockId)
					record.technology_rewards[tostring(unlockId)] = true
				end
				if Global.PlayerInfo then Global.PlayerInfo.PlayerTechnologypoints = record.technology_points end
				saveAccountStore()
				log("technology unlocked instantly: id=%s class=%s cost=%s remaining=%s talent_points=%s trigger=%s/%s reward=%s", tostring(unlockId), tostring(tech.Class), tostring(cost), tostring(record.technology_points), tostring(record.talent_points), tostring(triggerType), tostring(triggerValue), tostring(rewardSummary))
				deliver(7649, { result = 1, unlock_id = unlockId })
				-- Original progress is advanced only by server pushes (7650).
				-- Offline research completes now, so push 10/10 + finished state;
				-- otherwise the client keeps its researching dots/progress at 0/10.
				deliver(7650, { update_process = { { technology_id = unlockId, is_unlock = 2, unlock_process = 10, unlock_trigger_type = triggerType, unlock_trigger_value = triggerValue, unlock_time = 0 } } })
			else
				log("technology unlock rejected: id=%s already=%s points=%s cost=%s", tostring(unlockId), tostring(previousState), tostring(points), tostring(cost))
				deliver(7649, { result = 2, unlock_id = unlockId })
			end
		else
			deliver(7649, { result = 2, unlock_id = unlockId or 0 })
		end
	elseif id == 5120 then
		deliver(7635, {
			level_infos = levelInfosText(currentAccount),
			repeat_level_lock = 0,
			endless_mode_max_batch = 0
		})
	elseif id == 5121 then
		local chapter = tonumber(msg.chapter) or 1
		local node = tonumber(msg.node) or 1
		local rewardItems = buildLevelRewards(currentAccount, chapter, node)
		pendingLevelRewards = {
			chapter = chapter,
			node = node,
			items = rewardItems
		}
		local rewardText = {}
		for i = 1, #rewardItems do
			local item = rewardItems[i]
			rewardText[#rewardText + 1] = string.format("type=%s id=%s count=%s", tostring(item.item_type), tostring(item.item_id), tostring(item.item_count))
		end
		log("level rewards for chapter %s node %s: %s", tostring(chapter), tostring(node), #rewardText > 0 and table.concat(rewardText, "; ") or "none")
		deliver(7636, {
			result = 1,
			dp_monster_items = {},
			dp_level_items = rewardItems,
			train_add = 0,
			gem_add = 0,
			chapter = chapter,
			node = node
		})
	elseif id == 5122 then
		local chapter = tonumber(msg.chapter)
		local node = tonumber(msg.node)
		local success = tonumber(msg.sucess)
		if success == 1 then
			-- WinResult has already applied the reward list to Global.PlayerInfo.
			snapshotPersistentPlayerState(currentAccount)
			if currentAccount then
				ensureProgress(currentAccount)
				currentAccount.talent_points = (tonumber(currentAccount.talent_points) or 0) + 1
				if Global.PlayerInfo and Global.PlayerInfo.hinge then
					Global.PlayerInfo.hinge.skillpoints = currentAccount.talent_points
				end
				log("talent point awarded after victory: total=%s", tostring(currentAccount.talent_points))
			end
			recordStoryVictory(currentAccount, chapter, node)
			saveAccountStore()
			queueNextStoryEvent(currentAccount)
			if currentAccount and Global.PlayerInfo and Global.PlayerInfo.levelInfos then
				local inMemory = Global.PlayerInfo.levelInfos[chapter]
				if inMemory then
					inMemory.node = math.max(tonumber(inMemory.node) or 0, currentAccount.level_nodes[chapter] or 0)
				end
			end
		else
			log("battle result was not a victory (sucess=%s); progress unchanged", tostring(msg.sucess))
		end
		deliver(7637, { result = 1 })
	elseif id == 5002 then
		deliver(7502, { server_time = os.time() })
	elseif id == 301 then
		-- heartbeat: no reply needed
	elseif id == 5136 then
		local record = currentAccount
		local groupId = tonumber(msg.flag_value)
		if record and groupId then
			ensureProgress(record)
			local exists = false
			for i = 1, #record.guide_groups do
				if tonumber(record.guide_groups[i]) == groupId then exists = true break end
			end
			if not exists then record.guide_groups[#record.guide_groups + 1] = groupId end
			table.sort(record.guide_groups, function(a, b) return tonumber(a) < tonumber(b) end)
			saveAccountStore()
			log("tutorial group saved: %s (total=%s)", tostring(groupId), tostring(#record.guide_groups))
		end
	elseif id == 5108 then
		local skillId = tonumber(msg.skill_id)
		local record = currentAccount
		local info = skillId and M_SkillPointsInfo:getData(skillId) or nil
		if record and info then
			ensureProgress(record)
			local currentRank = tonumber(record.talent_ranks[tostring(skillId)]) or 0
			local maxRank = tonumber(info.MaxPoints) or 0
			if (tonumber(record.talent_points) or 0) > 0 and currentRank < maxRank then
				currentRank = currentRank + 1
				record.talent_ranks[tostring(skillId)] = currentRank
				record.talent_points = record.talent_points - 1
				if Global.PlayerInfo then
					Global.PlayerInfo.hinge = HingeModel.new(energyHub(record))
				end
				if Global._dataPoint then
					Global._dataPoint[skillId] = { value = currentRank }
				end
				saveAccountStore()
				log("talent assigned: id=%s rank=%s remaining=%s", tostring(skillId), tostring(currentRank), tostring(record.talent_points))
				deliver(7621, { result = 1, skill_id = skillId, skill_point = currentRank })
				deliver(7675, { skill_id = skillId, add_value = 1, skill_point = currentRank })
			else
				log("talent assign rejected: id=%s rank=%s max=%s remaining=%s", tostring(skillId), tostring(currentRank), tostring(maxRank), tostring(record.talent_points))
				deliver(7621, { result = 2, skill_id = skillId, skill_point = currentRank })
			end
		else
			log("talent assign rejected: unknown skill %s", tostring(skillId))
			deliver(7621, { result = 2, skill_id = skillId or 0, skill_point = 0 })
		end
	elseif id == 5109 then
		local record = currentAccount
		if record then
			ensureProgress(record)
			local refund = 0
			for _, rankValue in pairs(record.talent_ranks) do
				refund = refund + (tonumber(rankValue) or 0)
			end
			record.talent_ranks = {}
			record.talent_points = (tonumber(record.talent_points) or 0) + refund
			record.active_skill1 = 0
			record.active_skill2 = 0
			if Global.PlayerInfo then
				Global.PlayerInfo.hinge = HingeModel.new(energyHub(record))
			end
			saveAccountStore()
			log("talent reset: refunded=%s total=%s", tostring(refund), tostring(record.talent_points))
			deliver(7622, { result = 1 })
		else
			deliver(7622, { result = 2 })
		end
	elseif id == 5110 then
		local skillId = tonumber(msg.skill_id)
		local record = currentAccount
		if record and skillId and (tonumber(record.talent_ranks[tostring(skillId)]) or 0) > 0 then
			if record.active_skill1 ~= skillId and record.active_skill2 ~= skillId then
				if record.active_skill1 == 0 then
					record.active_skill1 = skillId
				elseif record.active_skill2 == 0 then
					record.active_skill2 = skillId
				else
					record.active_skill1 = record.active_skill2
					record.active_skill2 = skillId
				end
				if Global.PlayerInfo and Global.PlayerInfo.hinge then
					Global.PlayerInfo.hinge.active_skill1 = record.active_skill1
					Global.PlayerInfo.hinge.active_skill2 = record.active_skill2
				end
				saveAccountStore()
				log("active talent selected: id=%s slots=%s,%s", tostring(skillId), tostring(record.active_skill1), tostring(record.active_skill2))
			end
			deliver(7623, { result = 1, skill_id1 = record.active_skill1, skill_id2 = record.active_skill2 })
		else
			deliver(7623, { result = 2 })
		end
	elseif id == 5111 then
		local skillId = tonumber(msg.skill_id)
		local record = currentAccount
		if record and skillId then
			if record.active_skill1 == skillId then record.active_skill1 = 0 end
			if record.active_skill2 == skillId then record.active_skill2 = 0 end
			if Global.PlayerInfo and Global.PlayerInfo.hinge then
				Global.PlayerInfo.hinge.active_skill1 = record.active_skill1
				Global.PlayerInfo.hinge.active_skill2 = record.active_skill2
			end
			saveAccountStore()
			log("active talent cancelled: id=%s slots=%s,%s", tostring(skillId), tostring(record.active_skill1), tostring(record.active_skill2))
		end
	elseif id == 5114 or id == 5133 then
		-- Pet personality research. The original flow is a timed server-side
		-- job (7627/7651 then later 7629). Offline builds finish immediately:
		-- save the chosen personality, reply with the start result and then the
		-- original completion push so TechLabView refreshes without waiting.
		local record = currentAccount
		local petId = tonumber(msg.pet_id)
		local group = tonumber(msg.group_skill)
		local skillId = tonumber(msg.skill_id)
		local valid = record ~= nil and petId ~= nil and group ~= nil and group >= 1 and group <= 3 and skillId ~= nil
		if valid then
			local owned = false
			for i = 1, #record.pets do
				if tonumber(record.pets[i]) == petId then owned = true break end
			end
			valid = owned and Global.NpcList and Global.NpcList.pet_info and Global.NpcList.pet_info[petId] ~= nil
		end
		if valid then
			local key = tostring(petId)
			if type(record.pet_skills[key]) ~= "table" then record.pet_skills[key] = {} end
			record.pet_skills[key][tostring(group)] = skillId
			local livePet = Global.NpcList.pet_info[petId]
			if livePet then
				livePet["pet_lock" .. tostring(group)] = skillId
				livePet.pet_status = 0
				livePet.pet_trainning_group = 0
				livePet.pet_trainning_id = 0
				livePet.pet_time = 0
				livePet.pet_success_rate = 0
			end
			saveAccountStore()
			log("pet personality applied: pet=%s group=%s skill=%s", tostring(petId), tostring(group), tostring(skillId))
			if id == 5114 then
				deliver(7627, { result = 1, pet_id = petId, group_skill = group, skill_id = skillId, train_time = 0, success_rate = 100 })
			else
				deliver(7651, { result = 1, pet_id = petId, group_skill = group, skill_id = skillId, train_time = 0, success_rate = 100 })
			end
			deliver(7629, { result = 1, pet_id = petId, group_id = group, skill_id = skillId })
		else
			log("pet personality rejected: pet=%s group=%s skill=%s", tostring(petId), tostring(group), tostring(skillId))
			if id == 5114 then
				deliver(7627, { result = 2 })
			else
				deliver(7651, { result = 2 })
			end
		end
	elseif id == 5118 then
		local machines = {}
		for i = 1, 4 do
			machines[#machines + 1] = { machine_id = i, machine_status = 0, machine_unlock = 1, machine_cur_dur = 100, machine_max_dur = 100 }
		end
		deliver(7632, { train_machines = machines })
	elseif id == 5116 then
		local record = currentAccount
		local petId = tonumber(msg.pet_id)
		local machineType = tonumber(msg.machine_type)
		local live = Global.NpcList and Global.NpcList.pet_info and Global.NpcList.pet_info[petId]
		if record and live and machineType and machineType >= 1 and machineType <= 4 then
			local fields = { "stamina", "force", "lucky", "intelligence" }
			local field = fields[machineType]
			local own = "pet_" .. field
			local maxValue = tonumber(Global.PlayerInfo and Global.PlayerInfo.Train_Up) or 100
			if (tonumber(live[own]) or 0) < maxValue then
				local beforeValue = tonumber(live[own]) or 0
				deliver(7630, { result = 1, pet_id = petId, machine_type = machineType })
				-- Rec_7630 starts an async ui_exercise prefab animation. Sending
				-- 7633 in the same frame makes TrainRoomView.UpdateData destroy a
				-- prefab that has not loaded yet (nil error; only stamina survives
				-- from older leftover prefabs). Give the visual loader time, then
				-- push the actual completion.
				utils.setTimeout(0.8, function()
					deliver(7633, { mc_trains = { { machine_type = machineType, pet_id = petId, add_value = 1, train_over = 1, machine_curr_dur = 100, machine_max_dur = 100 } } })
					local key = tostring(petId)
					if type(record.pet_stats[key]) ~= "table" then record.pet_stats[key] = {} end
					record.pet_stats[key][field] = tonumber(live[own]) or 0
					saveAccountStore()
					log("training instant complete: request_type=%s pet=%s field=%s %s: %s -> %s (live stamina=%s force=%s lucky=%s intelligence=%s)", tostring(machineType), tostring(petId), field, own, tostring(beforeValue), tostring(record.pet_stats[key][field]), tostring(live.pet_stamina), tostring(live.pet_force), tostring(live.pet_lucky), tostring(live.pet_intelligence))
				end)
			else
				deliver(7630, { result = 2, pet_id = petId, machine_type = machineType })
			end
		else
			deliver(7630, { result = 2, pet_id = petId or 0, machine_type = machineType or 0 })
		end
	elseif id == 5117 then
		local petId = tonumber(msg.pet_id) or 0
		deliver(7631, { result = 1, pet_id = petId, machine_type = 0 })
	elseif id == 5119 then
		local gold = tonumber(Global.PlayerInfo and Global.PlayerInfo.PlayerGlod) or 0
		deliver(7634, { result = 1, machine_type = tonumber(msg.machine_type) or 0, cur_gold = gold })
	elseif id == 5130 then
		deliver(7647, { purchase_status = 0, purchase_time = 0 })
	elseif id == 5115 then
		-- Worker assignment (type 3 expedition, type 4 procurement, type 1
		-- research lab). Update the listed pets and answer with original 7628.
		local workerType = tonumber(msg.type) or 0
		local statusByType = { [1] = 1, [2] = 3, [3] = 5, [4] = 6 }
		local newStatus = statusByType[workerType]
		local infos = {}
		if currentAccount and newStatus then
			local chosen = type(msg.select_masters) == "table" and msg.select_masters or {}
			local cancelled = type(msg.cancle_masters) == "table" and msg.cancle_masters or {}
			-- The client writes its cancellation list to an undeclared field. If
			-- protobuf drops it, a cancel-only fridge request arrives with both
			-- lists empty; recover the currently selected buyers and release them.
			if workerType == 4 and #chosen == 0 and #cancelled == 0 and Global.NpcList and Global.NpcList.pet_info then
				local toCancel = {}
				for petId, live in pairs(Global.NpcList.pet_info) do
					if tonumber(live.pet_status) == 6 then toCancel[#toCancel + 1] = petId end
				end
				table.sort(toCancel)
				cancelled = toCancel
			end
			for i = 1, #chosen do
				local petId = tonumber(chosen[i])
				local live = petId and Global.NpcList and Global.NpcList.pet_info[petId]
				if live then
					live.pet_status = newStatus
					local key = tostring(petId)
					if type(currentAccount.pet_stats[key]) ~= "table" then currentAccount.pet_stats[key] = {} end
					infos[#infos + 1] = { pet_id = petId, pet_status = newStatus }
				end
			end
			if #cancelled > 0 then
				for i = 1, #cancelled do
					local petId = tonumber(cancelled[i])
					local live = petId and Global.NpcList and Global.NpcList.pet_info[petId]
					if live then
						live.pet_status = 0
						local key = tostring(petId)
						if type(currentAccount.pet_stats[key]) ~= "table" then currentAccount.pet_stats[key] = {} end
						infos[#infos + 1] = { pet_id = petId, pet_status = 0 }
					end
				end
			end
			saveAccountStore()
			log("worker assignment type=%s pets=%s", tostring(workerType), tostring(#infos))
			deliver(7628, { select_success = 1, type = workerType, max_count = 1, pets_info = infos })
		else
			deliver(7628, { select_success = 0, type = workerType, max_count = 0, pets_info = {} })
		end
	elseif id == 5129 then
		local petId = tonumber(msg.pet_id)
		local foodId = tonumber(msg.food_id)
		local live = petId and Global.NpcList and Global.NpcList.pet_info[petId]
		local food = foodId and Food:getData(foodId) or nil
		local hasFood = false
		if type(Global.FoodsList) == "table" then
			for i = 1, #Global.FoodsList do
				local f = Global.FoodsList[i]
				if f and tonumber(f.food_id) == foodId and (tonumber(f.food_count) or 0) > 0 then hasFood = true break end
			end
		end
		if live and food and hasFood then
			Global.FoodID = foodId
			local currentSat = tonumber(live.pet_satiation) or 100
			local newSat = math.min(200, currentSat + (tonumber(food.Satiation) or 0))
			deliver(7645, { result = 1, pet_id = petId, curr_satiation = newSat })
			if currentAccount then
				local key = tostring(petId)
				if type(currentAccount.pet_stats[key]) ~= "table" then currentAccount.pet_stats[key] = {} end
				currentAccount.pet_stats[key].satiation = newSat
				local saved = {}
				for i = 1, #Global.FoodsList do local f = Global.FoodsList[i]; if f then saved[#saved+1] = { food_id = tonumber(f.food_id), food_count = tonumber(f.food_count) or 0 } end end
				currentAccount.foods = saved
				saveAccountStore()
				log("food fed: pet=%s food=%s satiation=%s remainingFood=%s", tostring(petId), tostring(foodId), tostring(newSat), tostring(#saved))
			end
		else
			deliver(7645, { result = 2, pet_id = petId or 0, curr_satiation = live and tonumber(live.pet_satiation) or 0 })
		end
	elseif id == 5126 then
		local exp = currentAccount and currentAccount.expedition or { state = 0, rewards = {}, explorers = {} }
		local infoText = ""
		for i = 1, #(exp.explorers or {}) do
			local petId = tonumber(exp.explorers[i])
			if petId then infoText = infoText .. (i > 1 and "|" or "") .. petId .. "-60-60" end
		end
		common_items = nil
		deliver(7642, { in_explorer = tonumber(exp.state) or 0, recall_time = 0, explorer_infos = infoText, take_foods_info = "", reward_collect_infos = table.concat(exp.rewards or {}, "|"), trigger_event = "", explorer_time = 0 })
	elseif id == 5125 then
		local record = currentAccount
		local explorers = {}
		if record then
			for i = 1, #record.pets do
				local petId = tonumber(record.pets[i])
				local live = petId and Global.NpcList and Global.NpcList.pet_info[petId]
				if live and tonumber(live.pet_status) == 5 then explorers[#explorers + 1] = petId end
			end
			if #explorers == 0 and record.pets[1] then explorers = { tonumber(record.pets[1]) } end
			record.expedition = { state = 3, rewards = { "1-1-100", "1-7-5", "1-4-1", "1-5-1", "1-6-1" }, explorers = explorers }
			saveAccountStore()
			local infoText = {}
			for i = 1, #explorers do infoText[#infoText + 1] = tostring(explorers[i]) .. "-60-60" end
			deliver(7641, { result = 1, explorer_infos = table.concat(infoText, "|") })
			deliver(7642, { in_explorer = 3, recall_time = 0, explorer_infos = table.concat(infoText, "|"), take_foods_info = "", reward_collect_infos = "1-1-100|1-7-5|1-4-1|1-5-1|1-6-1", trigger_event = "", explorer_time = 0 })
			log("expedition started and instantly ready: explorers=%s", table.concat(explorers, ","))
		else
			deliver(7641, { result = 2, explorer_infos = "" })
		end
	elseif id == 5127 then
		deliver(7643, { result = 1, time = 0 })
		deliver(7652, {})
		deliver(7642, { in_explorer = 3, recall_time = 0, explorer_infos = "", take_foods_info = "", reward_collect_infos = currentAccount and table.concat(currentAccount.expedition.rewards or {}, "|") or "", trigger_event = "", explorer_time = 0 })
	elseif id == 5128 then
		local record = currentAccount
		if record and record.expedition then
			local rewards = table.concat(record.expedition.rewards or {}, "|")
			deliver(7644, { result = 1, reward_collect_infos = rewards, remain_foods_info = "" })
			for i = 1, #(record.expedition.explorers or {}) do
				local petId = tonumber(record.expedition.explorers[i])
				if petId and Global.NpcList and Global.NpcList.pet_info[petId] then Global.NpcList.pet_info[petId].pet_status = 0 end
				if petId and type(record.pet_stats[tostring(petId)]) == "table" then record.pet_stats[tostring(petId)].pet_status = 0 end
			end
			record.expedition = { state = 0, rewards = {}, explorers = {} }
			snapshotPersistentPlayerState(record)
			saveAccountStore()
			log("expedition reward collected: %s", rewards)
			pcall(function() Global.Alert("战利品到账：金币100、科技点5、红钻1、黄钻1、蓝钻1") end)
		else
			deliver(7644, { result = 2, reward_collect_infos = "" })
		end
	elseif id == 5123 then
		deliver(7638, { result = 1 })
		-- Offline instant procurement: one cheap food arrives immediately.
		deliver(7639, { food_ids = 1, consume_gold = 0, fridge_full = 0 })
		if currentAccount then
			local saved = {}
			if type(Global.FoodsList) == "table" then
				for i = 1, #Global.FoodsList do
					local f = Global.FoodsList[i]
					if f and f.food_id then saved[#saved + 1] = { food_id = tonumber(f.food_id), food_count = tonumber(f.food_count) or 0 } end
				end
			end
			currentAccount.foods = saved
			saveAccountStore()
			log("procurement instant complete: food=1 count=%s totalKinds=%s", tostring(saved[#saved] and saved[#saved].food_count), tostring(#saved))
		end
	elseif id == 5141 then
		-- Challenge lobby status for the first offline roguelike slice.
		local record = currentAccount
		deliver(7663, {
			result = 1,
			status = 0,
			history_max_level = 0,
			current_level_count = 0,
			card_id_1 = "",
			card_id_2 = "",
			card_id_3 = "",
			refresh_count = 0,
			san = 0,
			nick_name = record and record.roguelike_nickname or ""
		})
	elseif id == 5149 or id == 5154 then
		local record = currentAccount
		if record then
			record.roguelike_nickname = tostring(msg.nick_name or record.name)
			record.roguelike_status = 2
			saveAccountStore()
			log("roguelike nickname set: %s", record.roguelike_nickname)
			deliver(7673, { result = 1 })
		else
			deliver(7673, { result = 2 })
		end
	elseif id == 5142 then
		deliver(7664, { result = 1 })
	elseif id == 5147 then
		-- Initialize a fresh offline challenge run. The client responds to 7671
		-- by resetting its challenge models and re-requesting login/status.
		local record = currentAccount
		if record then
			record.roguelike_status = 2
			record.roguelike_run = {
				sub_status = 0,
				current_level = 0,
				history_max_level = tonumber(record.roguelike_history_max) or 0,
				refresh_count = 0,
				san = 100,
				nickname = record.roguelike_nickname or record.name,
				cards = {},
				sliver = tonumber(record.game_silver) or 0,
				crystal = tonumber(record.game_crystal) or 0,
				pets = {},
				bought = {},
				rewards = {}
			}
			saveAccountStore()
			log("new challenge run created")
			deliver(7671, { result = 1 })
		else
			deliver(7671, { result = 2 })
		end
	elseif id == 5135 then
		local itemId = tonumber(msg.item_id)
		local row = nil
		if selectedShopRowId then
			local candidate = Room_CthulhuShop:getData(selectedShopRowId)
			if candidate and tonumber(candidate.ItemId) == itemId then
				row = candidate
			end
		end
		if not row then
			for _, candidate in pairs(Room_CthulhuShop.datas) do
				if tonumber(candidate.ItemId) == itemId then
					row = candidate
					break
				end
			end
		end
		if row and Global.PlayerInfo then
			local cost = math.abs(tonumber(row.Value) or 0)
			local gold = tonumber(Global.PlayerInfo.PlayerGlod) or 0
			local newSan = math.max(0, (tonumber(Global.PlayerInfo.san) or account.san) + (tonumber(row.SanAdd) or 0))
			if gold < cost then
				log("shop purchase rejected: item=%s row=%s cost=%s gold=%s", tostring(itemId), tostring(row.ID), tostring(cost), tostring(gold))
				deliver(7656, { result = 2, gold_value = gold, san_value = tonumber(Global.PlayerInfo.san) or account.san })
			else
				local newGold = gold - cost
				Global.PlayerInfo.UpdateInfo(tonumber(row.ItemId), tonumber(row.Count) or 1)
				Global.PlayerInfo.PlayerGlod = newGold
				Global.PlayerInfo.san = newSan
				log("shop purchase ok: row=%s item=%s count=%s cost=%s gold %s->%s san=%s", tostring(row.ID), tostring(row.ItemId), tostring(row.Count), tostring(cost), tostring(gold), tostring(newGold), tostring(newSan))
				snapshotPersistentPlayerState(currentAccount)
				saveAccountStore()
				deliver(7656, { result = 1, gold_value = newGold, san_value = newSan })
			end
			selectedShopRowId = nil
		else
			log("shop purchase rejected: unknown item=%s", tostring(itemId))
			deliver(7656, { result = 2, gold_value = tonumber(Global.PlayerInfo and Global.PlayerInfo.PlayerGlod) or 0, san_value = tonumber(Global.PlayerInfo and Global.PlayerInfo.san) or account.san })
		end
	elseif id == 5134 then
		deliver(7654, { result = 1 })
	else
		log("unhandled packet id=%s", tostring(id))
	end
end

local function schedulePump()
	if pumpScheduled then
		return
	end
	pumpScheduled = true
	-- Challenge battles call SendChallengeResult after freezing timeScale to
	-- zero.  The client's ordinary timer uses scaled time, so the offline
	-- queue must be pumped from an unscaled one-shot timer.  The client API
	-- only exposes an unscaled repeating interval, therefore remove it from
	-- inside its first callback.
	local fire
	fire = function()
		utils.cleanInterval(fire)
		pumpScheduled = false
		local item = table.remove(queue, 1)
		if not item then
			return
		end
		log("process id=%s", tostring(item.id))
		local ok, err = xpcall(function()
			if not item.callback then
				pendingCallback = nil
			else
				pendingCallback = item.callback
			end
			SocketServer.ParseMsgHideLoading(item.id)
			route(item.id, item.msg)
			pendingCallback = nil
		end, debug.traceback)
		if not ok then
			log("ROUTE ERROR id=%s: %s", tostring(item.id), tostring(err))
			pendingCallback = nil
		end
		if #queue > 0 then
			schedulePump()
		end
	end
	utils.setIntervalIgnoreTimeScale(0.1, fire)
end

local originalSendCallFun = SocketServer.SendCallFun
local originalCallFun = SocketServer.CallFun

function SocketServer.Send(msg)
	local id = tonumber(msg.packet_id)
	SocketServer.SendMsgShowLoading(id)
	queue[#queue + 1] = { id = id, msg = msg }
	schedulePump()
end

function SocketServer.SendCallFun(msg, callback)
	local id = tonumber(msg.packet_id)
	SocketServer.SendMsgShowLoading(id)
	queue[#queue + 1] = { id = id, msg = msg, callback = callback }
	schedulePump()
end

function SocketServer.CallFun(response, a, b, c)
	if pendingCallback then
		local callback = pendingCallback
		pendingCallback = nil
		callback(response, a, b, c)
	end
end

local storyArmedFor = nil

local function isMainViewActive()
	local ok, active = pcall(function()
		local main = VIEWM and VIEWM.getView(VIEW.MAIN)
		return main ~= nil and main.active == true
	end)
	return ok and active == true
end

local function markDoorEventDone(record, eventId, detail, diaryId)
	if not storyEventIsDone(record, eventId) then
		record.story_events_done[#record.story_events_done + 1] = eventId
	end
	record.pending_story_event = 0
	record.pending_story_san_applied = false
	record.pending_story_kind = "door"
	storyArmedFor = nil
	saveAccountStore()
	if diaryId then
		log("door story event %s claimed: diary=%s san=%s", tostring(eventId), tostring(diaryId), tostring(record.san))
	else
		log("door story event %s completed: class/result=%s san=%s", tostring(eventId), tostring(detail), tostring(record.san))
	end
end

local function pendingDoorRewardApplied(record)
	if not Global.PlayerInfo then
		return false
	end
	local pi = Global.PlayerInfo
	if (tonumber(pi.PlayerGlod) or 0) ~= (tonumber(record.gold) or 0) then
		return true
	end
	if (tonumber(pi.PlayerTechnologypoints) or 0) ~= (tonumber(record.technology_points) or 0) then
		return true
	end
	if (tonumber(pi.san) or 0) ~= (tonumber(record.san) or 0) then
		return true
	end
	if (tonumber(Global.red_diamond) or 0) ~= (tonumber(record.red_diamond) or 0) then
		return true
	end
	if (tonumber(Global.yellow_diamond) or 0) ~= (tonumber(record.yellow_diamond) or 0) then
		return true
	end
	if (tonumber(Global.blue_diamond) or 0) ~= (tonumber(record.blue_diamond) or 0) then
		return true
	end
	if Global.NpcList and type(Global.NpcList.pet_info) == "table" then
		local liveCount = 0
		for _, pet in pairs(Global.NpcList.pet_info) do
			if pet ~= nil then
				liveCount = liveCount + 1
			end
		end
		if liveCount > #record.pets then
			return true
		end
	end
	return false
end

local function markCthulhuEventDone(record, eventId, detail)
	if not cthulhuEventIsDone(record, eventId) then
		record.cthulhu_events_done[#record.cthulhu_events_done + 1] = eventId
	end
	record.pending_story_event = 0
	record.pending_story_san_applied = false
	record.pending_story_kind = "door"
	storyArmedFor = nil
	saveAccountStore()
	log("Cthulhu story event %s completed: class/result=%s san=%s", tostring(eventId), tostring(detail), tostring(record.san))
end

local shopWrapperInstalled = false
local function installShopWrapper()
	if shopWrapperInstalled or not MainView or type(MainView.Shopping) ~= "function" then
		return
	end
	shopWrapperInstalled = true
	local originalShopping = MainView.Shopping
	function MainView.Shopping(arg)
		originalShopping(arg)
		local rowId = arg and arg.data and MainView.ItemIds and MainView.ItemIds[arg.data.index]
		selectedShopRowId = tonumber(rowId)
		log("shop offer selected: row=%s itemId=%s", tostring(rowId), tostring(MainView.ItemSelectId))
	end
	log("shop selection wrapper installed")
end

local function storyEventTick()
	local ok, err = pcall(function()
		installShopWrapper()
		local record = currentAccount
		if not record then
			return
		end
		ensureProgress(record)
		local eventId = tonumber(record.pending_story_event) or 0
		if eventId <= 0 then
			storyArmedFor = nil
			return
		end
		local kind = record.pending_story_kind == "cthulhu" and "cthulhu" or "door"
		if kind == "cthulhu" then
			local value = Room_Cthulhu:getData(eventId)
			if not value then
				log("queued Cthulhu event %s has no Room_Cthulhu data; skipped", tostring(eventId))
				record.pending_story_event = 0
				record.pending_story_san_applied = false
				record.pending_story_kind = "door"
				saveAccountStore()
				return
			end
			local eventClass = tonumber(value.Class)
			local key = "cthulhu:" .. tostring(record.id) .. ":" .. tostring(eventId)
			if storyArmedFor ~= key and isMainViewActive() then
				local newSan = tonumber(record.san) or account.san
				if not record.pending_story_san_applied then
					newSan = math.max(0, newSan + (tonumber(value.SanAdd) or 0))
					record.san = newSan
					record.pending_story_san_applied = true
					saveAccountStore()
				end
				storyArmedFor = key
				log("delivering Cthulhu story event %s (class=%s san=%s)", tostring(eventId), tostring(eventClass), tostring(newSan))
				deliver(7655, {
					event_type = 0,
					event_id = eventId,
					san_value = newSan,
					common_items = {}
				})
				-- Text events show immediately; the shop flag becomes usable for
				-- the normal tap-on-Kelus shop flow. Neither has a persistent
				-- claim marker, so complete the local event at delivery.
				markCthulhuEventDone(record, eventId, tostring(eventClass))
			end
			return
		end
		local value = Room_Door:getData(eventId)
		if not value then
			log("queued door event %s has no Room_Door data; skipped", tostring(eventId))
			record.pending_story_event = 0
			record.pending_story_san_applied = false
			saveAccountStore()
			return
		end
		local key = tostring(record.id) .. ":" .. tostring(eventId)
		local eventClass = tonumber(value.Class)
		if storyArmedFor ~= key then
			if isMainViewActive() then
				local newSan = tonumber(record.san) or account.san
				if not record.pending_story_san_applied then
					newSan = math.max(0, newSan + (tonumber(value.SanAdd) or 0))
					record.san = newSan
					record.pending_story_san_applied = true
					saveAccountStore()
				end
				storyArmedFor = key
				local commonItems = {}
				if eventClass == 2 then
					commonItems = buildDoorRewards(record, eventId, value.Value)
					local rewardText = {}
					for i = 1, #commonItems do
						local item = commonItems[i]
						rewardText[#rewardText + 1] = string.format("type=%s id=%s count=%s", tostring(item.item_type), tostring(item.item_id), tostring(item.item_count))
					end
					log("door event %s rewards from LootGroup %s: %s", tostring(eventId), tostring(value.Value), #rewardText > 0 and table.concat(rewardText, "; ") or "none")
				end
				log("delivering door story event %s (class=%s san=%s)", tostring(eventId), tostring(value.Class), tostring(newSan))
				deliver(7655, {
					event_type = 1,
					event_id = eventId,
					san_value = newSan,
					common_items = commonItems
				})
				if eventClass == 1 or (eventClass == 2 and #commonItems == 0) then
					markDoorEventDone(record, eventId, tostring(eventClass))
				end
			end
		elseif eventClass == 3 then
			local diaryId = tonumber(value.Value)
			local liveRecord = Global.PlayerInfo and tostring(Global.PlayerInfo.diary_record or "") or ""
			if diaryId and string.find("," .. liveRecord .. ",", "," .. tostring(diaryId) .. ",", 1, true) then
				record.diary_record = liveRecord
				markDoorEventDone(record, eventId, "diary", diaryId)
			end
		elseif eventClass == 2 then
			if pendingDoorRewardApplied(record) then
				snapshotPersistentPlayerState(record)
				markDoorEventDone(record, eventId, "gift claimed")
			end
		end
	end)
	if not ok then
		log("STORY EVENT ERROR: %s", tostring(err))
	end
	utils.setTimeout(0.5, storyEventTick)
end
utils.setTimeout(1, storyEventTick)

BattleControlCS.doguide = true
print("[offline] transport shim ready")

-- Keep only the last user name for the login form. Never pre-fill a password.
BattleControlCS:WriteInPlayerprefsByName("Accound", lastAccountName or "")
BattleControlCS:WriteInPlayerprefsByName("Pwd", "")

Offline.currentAccount = function()
	return currentAccount
end

-- The original client helper saves the password in plaintext PlayerPrefs.
-- Keep its message-building and timeout behaviour, but erase the persisted password.
local loginWrapperInstalled = false
local function installLoginWrapper()
	if loginWrapperInstalled or not LoginView or type(LoginView.ClientJoinLoginSever) ~= "function" then
		return
	end
	loginWrapperInstalled = true
	local originalClientJoinLoginSever = LoginView.ClientJoinLoginSever
	function LoginView.ClientJoinLoginSever(username, password, accRegister)
		originalClientJoinLoginSever(username, password, accRegister)
		BattleControlCS:WriteInPlayerprefsByName("Pwd", "")
	end
	print("[offline] login form wrapper installed")
end

local function installRetry()
	installLoginWrapper()
	if not loginWrapperInstalled then
		utils.setTimeout(0.1, installRetry)
	end
end
utils.setTimeout(0.1, installRetry)

-- Battle-only 1x/2x screen toggle. The watchdog only acts while the battle
-- view is active and Unity's timeScale is positive, so the original pause
-- (timeScale=0) and victory/lose freeze are preserved.
local speedToggle = {
	button = nil,
	source = nil,
	multiplier = 1,
	errorLogged = false,
}

local function updateSpeedButtonLabel()
	if not speedToggle.button then
		return
	end
	local ok = pcall(function()
		local label = speedToggle.multiplier == 2 and "2倍速" or "1倍速"
		speedToggle.button.transform:Find("Text"):GetComponent("Text").text = label
	end)
	if not ok then
		log("speed button label update failed")
	end
end

local function toggleBattleSpeed()
	speedToggle.multiplier = speedToggle.multiplier == 2 and 1 or 2
	if UnityEngine.Time.timeScale > 0 then
		UnityEngine.Time.timeScale = speedToggle.multiplier
	end
	updateSpeedButtonLabel()
	log("battle speed button -> %sx timeScale=%s", tostring(speedToggle.multiplier), tostring(UnityEngine.Time.timeScale))
end

local function ensureSpeedButton()
	if not BattleView or not BattleView.SettingBtn then
		return
	end
	local source = BattleView.SettingBtn
	if speedToggle.source == source and speedToggle.button then
		return
	end
	local ok, err = pcall(function()
		local buttonObject = newObject(BattleView.SReStartBtn)
		buttonObject.name = "OfflineBattleSpeed"
		buttonObject.transform:SetParent(source.transform.parent, false)
		buttonObject:SetActive(true)
		local rect = buttonObject:GetComponent("RectTransform")
		rect.anchoredPosition = Vector2.New(-780, 380)
		local buttonComponent = buttonObject:GetComponent("Button")
		buttonComponent.onClick:RemoveAllListeners()
		-- Use the same LuaBehaviour click bridge as the original BattleView
		-- buttons (direct UnityEvent AddListener is not exposed for closures).
		local behaviour = source.transform.parent.parent:GetComponent("LuaBehaviour")
		behaviour:AddClick(buttonObject, function()
			toggleBattleSpeed()
		end)
		speedToggle.button = buttonObject
		speedToggle.source = source
		speedToggle.multiplier = 1
		speedToggle.errorLogged = false
		updateSpeedButtonLabel()
		log("battle speed button created at panel(-780,380)")
	end)
	if not ok then
		log("SPEED BUTTON ERROR: %s", tostring(err))
	end
end

local function speedWatchdogTick()
	local ok, err = pcall(function()
		local battleView = VIEWM and VIEWM.getView(VIEW.BATTLE)
		local battleActive = battleView ~= nil and battleView.active == true
		if not battleActive then
			local wasInBattle = speedToggle.button ~= nil or speedToggle.multiplier ~= 1 or UnityEngine.Time.timeScale == 2
			if speedToggle.button then
				speedToggle.button = nil
				speedToggle.source = nil
			end
			speedToggle.multiplier = 1
			if UnityEngine.Time.timeScale == 2 then
				UnityEngine.Time.timeScale = 1
			end
			if wasInBattle then
				log("battle speed reset: left battle view, timeScale=1")
			end
			return
		end
		ensureSpeedButton()
		if not speedToggle.button then
			return
		end
		local ended = false
		if BattleView.Win and BattleView.Win.activeInHierarchy then
			ended = true
		end
		if BattleView.Lose and BattleView.Lose.activeInHierarchy then
			ended = true
		end
		if ended then
			if UnityEngine.Time.timeScale == 2 then
				UnityEngine.Time.timeScale = 1
			end
			return
		end
		local ts = UnityEngine.Time.timeScale
		if ts > 0 and ts ~= speedToggle.multiplier then
			UnityEngine.Time.timeScale = speedToggle.multiplier
		end
	end)
	if not ok and not speedToggle.errorLogged then
		speedToggle.errorLogged = true
		log("SPEED WATCHDOG ERROR: %s", tostring(err))
	end
	utils.setTimeout(0.05, speedWatchdogTick)
end
utils.setTimeout(0.5, speedWatchdogTick)

-- v18: optional tap-to-deploy. Tap a bottom-right toy card, then tap a blank
-- grid cell. Uses the same BattleView.OnPointerDown/OnPointerUp and MapManager
-- placement routines as dragging; original dragging remains untouched.
local quickDeploy = {
	selected = nil,
	selectedCard = nil,
	selectedEvent = nil,
	pending = nil,
	wrapped = false,
	battleRoot = nil,
}

local function quickClearSelection()
	quickDeploy.selected = nil
	quickDeploy.selectedCard = nil
	quickDeploy.selectedEvent = nil
end

local function quickIsGridArea(mouse)
	return mouse.y >= UnityEngine.Screen.height * 0.12 and mouse.y <= UnityEngine.Screen.height * 0.90
end

local function quickFindCard(root, info)
	if not root or not info then
		return nil, nil
	end
	local ok, card, event = pcall(function()
		local mask = root:Find("Btns/Mask")
		if not mask then return nil, nil end
		for i = 0, mask.childCount - 1 do
			local child = mask:GetChild(i).gameObject
			if child.activeInHierarchy then
				local ev = child:GetComponent("AddEvent")
				if ev and ev.info and ev.info.towerNmae == info.towerNmae then
					return child, ev
				end
			end
		end
		return nil, nil
	end)
	if not ok then
		log("QUICK DEPLOY find card error: %s", tostring(card))
		return nil, nil
	end
	return card, event
end

-- Field toys/enemies and bottom hand cards can share the same towerNmae.
-- However AddEvent.OnPointerDown passes the exact TowerInfo object stored in
-- the pressed hand card's AddEvent.info.  Comparing object identity therefore
-- separates an actual hand-card tap from a field-unit long press without any
-- screen-region guesswork (density/aspect independent).
local function quickFindHandCardByInfo(root, info)
	if not root or not info then return nil, nil end
	local ok, card, event = pcall(function()
		local mask = root:Find("Btns/Mask")
		if not mask then return nil, nil end
		for i = 0, mask.childCount - 1 do
			local child = mask:GetChild(i).gameObject
			if child.activeInHierarchy then
				local ev = child:GetComponent("AddEvent")
				if ev and ev.info and ev.info == info then
					return child, ev
				end
			end
		end
		return nil, nil
	end)
	if not ok then
		log("QUICK DEPLOY find hand card error: %s", tostring(card))
		return nil, nil
	end
	return card, event
end

local function quickInstallWrapper()
	if not BattleView or type(BattleView.CSCallshowAttribute) ~= "function" then
		return
	end
	-- BattleView is rebuilt after leaving/entering battle. Detect the restored
	-- original function instead of installing only once per APK lifetime.
	if quickDeploy.wrapper == BattleView.CSCallshowAttribute then
		return
	end
	local originalShow = BattleView.CSCallshowAttribute
	local wrappedShow
	wrappedShow = function(info)
		local battleView = VIEWM and VIEWM.getView(VIEW.BATTLE)
		local battleActive = battleView and battleView.active == true
		local guideActive = VIEWM and VIEWM.getView(VIEW.GUIDE) and VIEWM.getView(VIEW.GUIDE).active == true
		if battleActive and not guideActive then
			local root = quickDeploy.battleRoot
			if not root and BattleView.SettingBtn then
				root = BattleView.SettingBtn.transform.parent.parent
			end
			local card, event = quickFindHandCardByInfo(root, info)
			if card and event then
				local cardInfo = event.info
				if quickDeploy.selected == cardInfo then
					quickClearSelection()
					log("quick deploy cancelled")
				else
					quickDeploy.selected = cardInfo
					quickDeploy.selectedCard = card
					quickDeploy.selectedEvent = event
					log("quick deploy selected toy=%s energy=%s", tostring(cardInfo.towerNmae), tostring(cardInfo.useEnergy))
				end
				return
			end
			-- Field toy/enemy: this is the original introduction callback, so
			-- let it run normally.
			log("quick deploy: field press passed to original intro (%s)", tostring(info and (info.Name or info.towerNmae)))
		end
		return originalShow(info)
	end
	quickDeploy.wrapper = wrappedShow
	quickDeploy.wrapped = true
	BattleView.CSCallshowAttribute = wrappedShow
	log("quick deploy card wrapper installed")
end

local function quickCancelGhost(info, card, anim)
	-- Reuse the original out-of-board cleanup branch to release the preview and
	-- clear the original busy flag/order without spending energy.
	MapManager.Instance.pos = Vector3.New(-10000, -10000, 0)
	BattleView.OnPointerUp(info, card, anim)
end

local function quickBegin(info)
	local root = quickDeploy.battleRoot
	local card, event = quickDeploy.selectedCard, quickDeploy.selectedEvent
	if quickDeploy.selected ~= info or not card or not event then
		card, event = quickFindCard(root, info)
	end
	if not card or not event or not event.animationState then
		log("quick deploy: selected card not found")
		quickClearSelection()
		return
	end
	local energyText = BattleView.Cpower and BattleView.Cpower:GetText() or "0"
	if tonumber(energyText) ~= nil and tonumber(energyText) < tonumber(info.useEnergy) then
		Global.Alert("能量不足")
		return
	end
	local oldPlayer = MapManager.Instance.currentPlayer
	local oldGhost = BattleView.VerticalUI and BattleView.VerticalUI._obj
	quickDeploy.pending = { info = info, card = card, anim = event.animationState, oldPlayer = oldPlayer, oldGhost = oldGhost, ticks = 0 }
	BattleView.OnPointerDown(info, card.transform, event.animationState)
end

local function quickFinishPending(mouse)
	local pending = quickDeploy.pending
	if not pending then
		return
	end
	local ghost = BattleView.VerticalUI and BattleView.VerticalUI._obj
	local player = MapManager.Instance.currentPlayer
	if not ghost or not player or ghost == pending.oldGhost then
		pending.ticks = pending.ticks + 1
		if pending.ticks > 40 then
			log("quick deploy: preview creation timeout")
			quickDeploy.pending = nil
			quickClearSelection()
		end
		return
	end
	quickDeploy.pending = nil
	local world = UnityEngine.Camera.main:ScreenToWorldPoint(UnityEngine.Vector3.New(mouse.x, mouse.y, 0))
	local point2 = UnityEngine.Vector2.New(world.x, world.y)
	MapManager.Instance.pos = world
	MapManager.Instance:OnItemDrag(point2)
	if not MapManager.Instance.enablePos then
		log("quick deploy: cell occupied or invalid")
		quickCancelGhost(pending.info, pending.card, pending.anim)
		quickClearSelection()
		return
	end
	local v3 = MapManager.Instance:GetSelectBuildingInMap(point2)
	local origin = MapManager.Instance:OriginPosition()
	if v3.x < origin.x or v3.x > 13 then
		log("quick deploy: outside map")
		quickCancelGhost(pending.info, pending.card, pending.anim)
		quickClearSelection()
		return
	end
	ghost.transform.position = UnityEngine.Vector3.New(v3.x, v3.y, -3)
	BattleView.OnPointerUp(pending.info, pending.card, pending.anim)
	log("quick deploy placed toy=%s at grid x=%s y=%s", tostring(pending.info.towerNmae), tostring(v3.x), tostring(v3.y))
	quickClearSelection()
end

local function quickDeployTick()
	local ok, err = pcall(function()
		local battleView = VIEWM and VIEWM.getView(VIEW.BATTLE)
		local battleActive = battleView and battleView.active == true
		local guideActive = VIEWM and VIEWM.getView(VIEW.GUIDE) and VIEWM.getView(VIEW.GUIDE).active == true
		if not battleActive or guideActive then
			quickClearSelection()
			return
		end
		quickInstallWrapper()
		if not quickDeploy.battleRoot and BattleView.SettingBtn then
			quickDeploy.battleRoot = BattleView.SettingBtn.transform.parent.parent
		end
		local mouse = UnityEngine.Input.mousePosition
		if quickDeploy.pending then
			quickFinishPending(mouse)
		elseif quickDeploy.selected and UnityEngine.Input.GetMouseButtonUp(0) and quickIsGridArea(mouse) then
			quickBegin(quickDeploy.selected)
		end
	end)
	if not ok then
		log("QUICK DEPLOY ERROR: %s", tostring(err))
		quickDeploy.pending = nil
		quickClearSelection()
	end
	utils.setTimeout(0.03, quickDeployTick)
end
utils.setTimeout(0.3, quickDeployTick)
