print('=== HAUNT OFFLINE OVERLAY ACTIVE ===')
local var_0_0
local var_0_1
local var_0_2
local var_0_3
local var_0_4
local var_0_5

function Main()
	require("Init")
	require("offline")
	require("View.Loading.LoadingView")

	local var_1_0 = UnityEngine.GameObject.Find("Canvas").transform

	Global.NilObj = UnityEngine.GameObject.Find("Canvas").transform:Find("NiLObg").gameObject
	Global.EventSystemObj = UnityEngine.GameObject.Find("Canvas").transform:Find("EventSystem").gameObject

	LoadingView.onInit()
	VIEWM.showView(VIEW.LOGIN)
	ReadPlayerprefs()
	PrepareSound()
end

function OnLoadHandler()
	var_0_3 = var_0_3 + 1

	local var_2_0 = var_0_3 / var_0_2

	var_0_0:GetComponent("Image").fillAmount = math.min(1, var_2_0)

	UIF:Text(var_0_1):SetText("加载必要组件中...")
	UIF:Text(Text_LoadingPer):SetText(math.round(math.min(1, var_2_0) * 100))

	local var_2_1 = -520 + 1127 * var_2_0

	if var_2_1 < -509 then
		var_2_1 = -509
	elseif var_2_1 > 595 then
		var_2_1 = 595
	end

	UIF:Image(Text_LoadingIcon):Position(var_2_1, -321.5)
	print("hasLoadCount:" .. var_0_3 .. "    totalLoadCount:" .. var_0_2)

	if var_0_3 == var_0_2 then
		VIEWM.showView(VIEW.BASE)
	else
		local var_2_2 = table.shift(var_0_5)

		if var_2_2 then
			if var_2_2.type == 1 then
				resMgr:LoadPrefab(var_2_2.abName, var_2_2.assetName, OnLoadHandler, AssetCache.Persistant, LoadSource.Auto, LoadPriority.High, 0.05)
			elseif var_2_2.type == 2 then
				utils.setTimeout(0, function()
					local var_3_0 = 1

					if var_2_2.loadtype then
						var_3_0 = var_2_2.loadtype
					end

					soundMgr:Add(SoundInfoBase.New(var_2_2.name, var_2_2.group, var_3_0), OnLoadHandler, AssetCache.Persistant)
				end)
			elseif var_2_2.type == 3 then
				utils.setTimeout(0, function()
					resMgr:LoadPrefab(var_2_2.model_path, OnLoadHandler)
				end)
			elseif var_2_2.type == 4 then
				print("preloadEffectName: " .. var_2_2.abName)
				resMgr:PrepareEffect(var_2_2.abName, var_2_2.assetName, OnLoadHandler)
			end
		end
	end
end

function OnLevelWasLoaded(arg_5_0)
	collectgarbage("collect")

	Time.timeSinceLevelLoad = 0
end

function __G__TRACKBACK__(arg_6_0)
	print("----------------------------------------")
	print("LUA ERROR: " .. tostring(arg_6_0) .. "\n")
	print(debug.traceback("", 2))
	print("----------------------------------------")
	Global.Prompt("客户端异常，请重新启动客户端", function(arg_7_0)
		socketMgr:SocketClose()
		Application.Quit()
	end)

	local var_6_0 = tostring(arg_6_0) .. debug.traceback("", 2)

	logError(var_6_0)
end

function reload(arg_8_0)
	package.loaded[arg_8_0] = nil

	return require(arg_8_0)
end

function send_gate()
	local var_9_0 = client2gate_protocol_pb.packetc2g_select_gate()

	var_9_0.new_ip = "111.111.111"
	var_9_0.new_port = 6666

	local var_9_1 = var_9_0:SerializeToString()

	print("msg.packet_id" .. var_9_0.packet_id)

	local var_9_2 = Common.InitHead(var_9_0.packet_id, var_9_1)

	tcpNetWork:Initialize("192.168.2.131", 15001)
	tcpNetWork:Tsend(var_9_2)
end

function ReadPlayerprefs()
	s = BattleControlCS:ReadPlayerprefs()

	print("ReadPlayerprefs" .. s)

	if s ~= "" and s ~= nil then
		if string.contains(s, ",") then
			ss = string.split(s, ",")

			for iter_10_0, iter_10_1 in pairs(ss) do
				table.insert(Global.BattleSelectCard, iter_10_1)
			end
		else
			table.insert(Global.BattleSelectCard, s)
		end
	end
end

function PrepareSound()
	for iter_11_0 = 1, 30 do
		sound = "Res/Sound/" .. audio:getData(iter_11_0).Res

		soundMgr:Add(SoundInfoBase.New(sound, 1, 2), function()
			return
		end, AssetCache.Persistant)
	end
end
