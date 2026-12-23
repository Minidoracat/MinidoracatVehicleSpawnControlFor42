-- MinidoracatVehicleSpawnControl 伺服器端網路命令（管理面板）。
--   權限：每個命令都在伺服器重新檢查 Capability.SandboxOptions（原版「沙盒設定」同一權限，ISAdminPanelUI.lua:226；
--   預設 moderator／admin 有，Roles.java:446-469）。UI 的 enable 只是方便，不是防線。生成到身邊（spawn）另查 ManipulateVehicle。
--   傳輸：目錄與區域分批送（單一命令走 1 MB 緩衝，UdpConnection.java:39-44）。
--   單人：sendServerCommand 在非伺服器端是 no-op（LuaManager.java:8902-8906），所以直接呼叫 client 的處理函式。
if isClient() then return end
require "MinidoracatVehicleSpawnControl/MVSC_Server"

local M = MinidoracatVehicleSpawnControl
local S = M.Server
local N = {}
M.ServerNet = N

M.NET_MODULE = "MinidoracatVehicleSpawnControl"
N.ZONE_BATCH = 8
N.VEHICLE_BATCH = 60

function N.canAdmin(player)
    if not isServer() then return true end -- 單人：本機玩家就是擁有者（入口在地上按右鍵的選單）
    local role = player and player:getRole()
    return role ~= nil and role:hasCapability(Capability.SandboxOptions)
end

-- 生成到身邊另要 ManipulateVehicle，同原版 /addvehicle（AddVehicleCommand.java:40-42）；SandboxOptions 已在 N.onClientCommand 查過。
-- 預設 moderator、admin 兩項都有（Roles.java:446-469），自訂角色可能只給其中一項
function N.canSpawn(player)
    if not isServer() then return true end
    local role = player and player:getRole()
    return role ~= nil and role:hasCapability(Capability.ManipulateVehicle)
end

-- 大型設定、歷史或單區車種清單可能單獨就超過引擎的封包容量。
local batchId = 0
local function sendParts(player, cmd, args)
    local text = M.jsonEncode(args, false)
    batchId = batchId + 1
    local pos, index = 1, 0
    while pos <= #text do
        local last = math.min(pos + 9999, #text)
        local unit = string.byte(text, last)
        if unit >= 55296 and unit < 56320 then last = last - 1 end -- 不從 UTF-16 代理對中間切開
        index = index + 1
        sendServerCommand(player, M.NET_MODULE, "part", { cmd = cmd, sync = args.sync, batch = batchId,
            index = index, last = last == #text, text = string.sub(text, pos, last) })
        pos = last + 1
    end
end

function N.reply(player, cmd, args)
    if not isServer() then
        if M.Client then M.Client.onServerCommand(M.NET_MODULE, cmd, args) end
        return
    end
    if not M.fitsCommand(args) then
        if args.sync then return sendParts(player, cmd, args) end
        -- 非請求式的通知只送狀態；錯誤明細留在下一份快照。
        args = { ok = false, reason = "size", revision = args.revision, source = args.source }
    end
    sendServerCommand(player, M.NET_MODULE, cmd, args)
end

-- 寫入成功後權限可能已變更，不依賴下一次 hello 才取得該修訂的設定、警告與備份狀態。
local function revisionData()
    return { revision = S.state.revision, config = M.toRaw(S.cfg), status = M.copy(S.status or {}), history = S.historyView() }
end

-- 面板需要的全部資料：原始分布、車輛目錄、目前設定、狀態、變更紀錄
function N.sendSnapshot(player, sync)
    local zoneNames, vehicleNames = M.sortedKeys(S.base.zones), M.sortedKeys(S.info.catalog)
    N.reply(player, "begin", { sync = sync, revision = S.state.revision, zones = #zoneNames, vehicles = #vehicleNames })
    local batch = {}
    local n = 0
    for _, name in ipairs(zoneNames) do
        local z = S.base.zones[name]
        batch[name] = { vehicles = M.copy(z.vehicles), params = M.copy(z.params), aliases = M.copy(z.aliases), special = z.special }
        n = n + 1
        if n >= N.ZONE_BATCH then N.reply(player, "zones", { sync = sync, items = batch }); batch, n = {}, 0 end
    end
    if n > 0 then N.reply(player, "zones", { sync = sync, items = batch }) end
    batch, n = {}, 0
    for _, full in ipairs(vehicleNames) do
        local v = S.info.catalog[full]
        batch[full] = { nameKey = v.nameKey, name = v.name, source = v.source, sourceName = v.sourceName,
            skins = v.skins, new = S.info.isNew[full] == true }
        n = n + 1
        if n >= N.VEHICLE_BATCH then N.reply(player, "vehicles", { sync = sync, items = batch }); batch, n = {}, 0 end
    end
    if n > 0 then N.reply(player, "vehicles", { sync = sync, items = batch }) end
    local data = revisionData()
    data.sync, data.backupSlots = sync, S.BACKUP_SLOTS
    if M.Respawn then data.respawn = M.Respawn.summary() end
    N.reply(player, "done", data)
end

local function username(player)
    return player and player:getUsername() or "local"
end

N.handlers = {}

N.handlers.hello = function(player, args)
    N.sendSnapshot(player, args.sync)
end

local function applyConfig(player, text, source)
    local ok, errors, reason = S.applyText(text, source, { write = true, user = username(player) })
    if ok then
        local result = revisionData()
        result.ok = true
        return result
    end
    if reason == "conflict" then
        local accepted, pollErrors = S.poll()
        if accepted then
            return { ok = false, stale = true, cmd = source == "panel" and "apply" or "restore", revision = S.state.revision }
        end
        reason = accepted == false and "invalidFile" or S.status.unreadable and "unreadable" or "save"
        errors = pollErrors or errors -- 重讀時被副檔檢查擋下，回報這次的副檔錯誤
    end
    local failure = { ok = false, revision = S.state.revision, reason = reason }
    if reason == "invalidFile" then failure.errors = S.status.errors end -- 錯在哪一行
    if reason == "save" or reason == "unreadable" then
        failure.status = M.copy(S.status)
        -- 只有這次被副檔檢查擋下時才回副檔錯誤（同一張表）；先前留下的 storageError 不代表這次失敗的原因
        if S.status.storageError and errors == S.status.errors then failure.reason, failure.errors = nil, errors end
    end
    if not reason then failure.errors = errors end
    return failure
end

-- args = { base = 草稿基準修訂號（或確認覆寫時使用者看過的修訂號）, config = raw 設定 }
N.handlers.apply = function(player, args)
    if type(args.config) ~= "table" then return { ok = false, errors = { "missing config" } } end
    return applyConfig(player, M.jsonEncode(args.config, true) .. "\n", "panel")
end

-- args = { base, revision }：只能還原到備份槽還沒被覆寫的修訂（最近 10 次）
N.handlers.restore = function(player, args)
    local rev = tonumber(args.revision)
    local entry
    for _, e in ipairs(S.history) do
        if e.revision == rev then entry = e end
    end
    local text = entry and S.restoreText(entry)
    if not text then -- 過期、缺了或壞了：附上最新的紀錄，面板才不會繼續給還原鈕
        return { ok = false, reason = "backup", revision = S.state.revision, status = M.copy(S.status), history = S.historyView() }
    end
    return applyConfig(player, text, "restore")
end

-- 車況同原版 /addvehicle（AddVehicleCommand.java:111-115）：鑰匙插在點火開關、零件全修好、駕駛座車門解鎖
local function readyToDrive(v)
    v:setCurrentKey(v:createVehicleKey())
    v:repair()
    local door = v:getPassengerDoor(0)
    if door and door:getDoor() then door:getDoor():setLocked(false) end
end

-- args = { full = 車款全名, skin = 塗裝序號 }：都是客戶端送來的，伺服器自己驗。只寫 server-console，不進變更紀錄（那裡只記設定修訂）
N.handlers.spawn = function(player, args)
    local full = tostring(args.full)
    local reply = { ok = false, full = full, radius = M.Respawn.SPAWN_RADIUS }
    if not N.canSpawn(player) then
        reply.reason = "denied"
    elseif not S.info.catalog[full] then -- 目錄不含預覽代理車種
        reply.reason = "unknown"
    else
        local count = ScriptManager.instance:getVehicle(full):getSkinCount()
        local skin = math.max(0, math.min(math.floor(tonumber(args.skin) or 0), count - 1)) -- VehicleScript.getSkin 不檢查範圍
        local v, reason = M.Respawn.spawnNear(player, full, skin)
        if v then readyToDrive(v) end
        reply.ok, reply.reason = v ~= nil, reason
    end
    print(M.LOG .. "spawn " .. full .. " by " .. username(player) .. ": " .. (reply.reason or "placed"))
    return reply
end

local function dispatch(command, player, args)
    if not N.canAdmin(player) then
        print(M.LOG .. "denied " .. command .. " from " .. username(player))
        return "denied", { cmd = command, sync = command == "hello" and args.sync or nil }
    end
    if not (S.base and S.info and S.state and S.cfg) then
        if command == "hello" and S.loadProblem then
            return "loadFailed", { ok = false, cmd = command, sync = args.sync, problem = S.loadProblem }
        end
        return nil, nil
    end
    if command == "hello" then
        N.handlers.hello(player, args)
        return "sent", nil
    end
    if command == "spawn" then return "spawnResult", N.handlers.spawn(player, args) end
    -- 服主可能剛手改檔案，不能等下一分鐘才發現面板已經覆蓋了它。
    S.poll()
    if tonumber(args.base) ~= S.state.revision then
        return "applyResult", { ok = false, cmd = command, stale = true, revision = S.state.revision }
    end
    return "applyResult", N.handlers[command](player, args)
end

function N.onClientCommand(module, command, player, args)
    if module ~= M.NET_MODULE or not N.handlers[command] then return end
    args = type(args) == "table" and args or {}
    if command == "hello" then
        -- 只回傳識別這輪請求的數字，不把任意客戶端資料放進每一批快照。
        args = { sync = type(args.sync) == "number" and args.sync or 0 }
    end
    local ok, reply, result = pcall(dispatch, command, player, args)
    if not ok or not reply then
        print(M.LOG .. command .. " failed: " .. tostring(reply or "server not ready"))
        reply = command == "hello" and "loadFailed" or command == "spawn" and "spawnResult" or "applyResult"
        result = { ok = false, cmd = command, reason = "command" }
        if command == "hello" then result.sync = args.sync end
    end
    if reply == "sent" then return end
    if (command == "apply" or command == "restore") and type(args.sync) == "number" then result.sync = args.sync end
    N.reply(player, reply, result)
end

-- 任何來源套用或拒絕後，通知線上有權限的人（面板開著就會提示重新載入）
-- 開服套用時伺服器網路還沒啟動：OnInitGlobalModData 早於 GameServer.startServer 建立 udpEngine，
-- 這時 getOnlinePlayers 會 NPE（GameServer.java:3585）；也沒有人在線，直接略過。
S.notify = function(ok, source, errors)
    if source == "boot" then return end
    local args = { ok = ok, source = source, revision = S.state and S.state.revision or 0, errors = errors,
        unreadable = S.status.unreadable }
    if not isServer() then
        N.reply(nil, "changed", args)
        return
    end
    local players = getOnlinePlayers()
    for i = 0, players:size() - 1 do
        local p = players:get(i)
        if N.canAdmin(p) then N.reply(p, "changed", args) end
    end
end

Events.OnClientCommand.Add(N.onClientCommand)
