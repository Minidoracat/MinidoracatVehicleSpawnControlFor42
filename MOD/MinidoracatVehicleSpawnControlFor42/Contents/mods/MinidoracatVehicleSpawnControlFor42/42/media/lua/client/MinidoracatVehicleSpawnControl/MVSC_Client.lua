-- MinidoracatVehicleSpawnControl 客戶端資料模型：收伺服器快照、維護未套用的草稿、用共用核心即時算占比。
-- 伺服器才是權威；這裡只送意圖（apply／restore），結果以伺服器回覆與 changed 通知為準。
require "MinidoracatVehicleSpawnControl/MVSC_Core"

local M = MinidoracatVehicleSpawnControl
local C = {}
M.Client = C
M.NET_MODULE = "MinidoracatVehicleSpawnControl"

C.data = nil        -- { revision, base = { zones, aliasOf }, catalog, info, config, status, history, respawn, loadedAt, backupSlots }
C.draft = nil       -- raw 設定（與 config.json 同格式），面板編輯的對象
C.draftBase = nil   -- 草稿是從哪個修訂開始編的；套用時送這個，伺服器才認得出編輯期間別人改過
C.latest = nil      -- 知道的伺服器最新修訂（快照、changed、過期拒絕取最大）；放棄時據此決定要不要重新載入
C.version = 0
C.applying = nil
C.listeners = {}
local requestId = 0
local editStart -- 送出或放棄時的設定；回覆前的新編輯只和這份比

-- ---------------------------------------------------------------- 傳輸
function C.send(cmd, args)
    local p = getPlayer()
    if isClient() then
        sendClientCommand(p, M.NET_MODULE, cmd, args or {})
    elseif M.ServerNet then
        M.ServerNet.onClientCommand(M.NET_MODULE, cmd, p, args or {}) -- 單人：同一個 Lua 狀態直接呼叫
    end
end

function C.on(fn) C.listeners[#C.listeners + 1] = fn end
function C.off(fn)
    for i = #C.listeners, 1, -1 do
        if C.listeners[i] == fn then table.remove(C.listeners, i) end
    end
end
local function emit(event, args)
    for _, fn in ipairs(C.listeners) do fn(event, args) end
end

local function pending()
    requestId = requestId + 1
    return { sync = requestId, deadline = getTimestampMs() + 30000 }
end

function C.request()
    local load = pending()
    load.zones, load.vehicles, load.zoneCount, load.vehicleCount = {}, {}, 0, 0
    C.loading = load
    C.send("hello", { sync = load.sync })
end

-- ---------------------------------------------------------------- 快照組裝
-- 只進不退：多人時較新修訂的通知可能比較早請求的快照先到
local function seen(rev)
    rev = tonumber(rev)
    if rev and rev > (C.latest or 0) then C.latest = rev end
end

-- 草稿的基準不是已知最新的修訂：提示過期（有編輯時套用要確認才覆寫；放棄會重新載入）。
-- 沒有編輯時基準一律等於手上的快照（快照、放棄、改回原值都會對齊），所以這也涵蓋「快照本身落後」
local function syncStale()
    C.stale = C.latest ~= nil and C.draftBase ~= C.latest and C.latest or nil
end

local function buildInfo(catalog)
    local info = { scripts = {}, sourceOf = {}, isNew = {} }
    for full, v in pairs(catalog) do
        info.scripts[full] = true
        info.sourceOf[full] = v.source
        if v.new then info.isNew[full] = true end
    end
    return info
end

local function localName(v, full)
    local key = "IGUI_VehicleName" .. tostring(v.nameKey)
    local text = getText(key)
    if text ~= nil and text ~= key then return text end
    if v.name and v.name ~= full then return v.name end
    return full
end

local function finishSnapshot(args)
    -- 比手上的快照舊（兩次重新載入的回覆反序抵達）：丟掉，不讓資料與「目前」欄退回舊修訂
    if C.data and tonumber(args.revision) and tonumber(args.revision) < (tonumber(C.data.revision) or 0) then
        C.loading = nil
        emit("loadDropped", args) -- 載入結束但資料沒換：面板照樣檢查還落不落後
        return
    end
    local L = C.loading
    local base = { zones = {}, aliasOf = {} }
    for name, z in pairs(L.zones) do
        base.zones[name] = { vehicles = z.vehicles or {}, params = z.params or {}, aliases = z.aliases or {}, special = z.special }
        for _, a in ipairs(z.aliases or {}) do base.aliasOf[a] = name end
    end
    for full, v in pairs(L.vehicles) do v.display = localName(v, full) end
    -- 回覆前改回舊值也算編輯。只有還原或放棄後完全沒改，才可以跟著新快照前進。
    local replace = not C.hasChanges() and (not editStart or editStart == C.data.config)
    if not C.applying then editStart = nil end
    -- 補車統計（伺服器回報幾秒前補的，換成本機時間，客戶端與伺服器的時鐘不必一致）
    local now = getTimestampMs()
    local respawn = args.respawn
    if type(respawn) == "table" and type(respawn.recent) == "table" then
        for _, e in ipairs(respawn.recent) do e.atMs = now - (tonumber(e.ago) or 0) * 1000 end
    end
    C.data = { revision = args.revision, base = base, catalog = L.vehicles, info = buildInfo(L.vehicles),
        config = args.config or M.toRaw(M.defaultConfig()), status = args.status or {}, history = args.history or {},
        respawn = type(respawn) == "table" and respawn or nil, loadedAt = now, backupSlots = tonumber(args.backupSlots) }
    C.loading = nil
    seen(args.revision)
    if replace then
        C.draft = M.copy(C.data.config)
        if C.applying then editStart = C.data.config end
    end
    C.version = C.version + 1
    if replace or not C.hasChanges() then C.draftBase = args.revision end
    syncStale()
    emit("loaded", args)
end

-- RELIABLE 不保證順序。只收本次請求的資料，重複批次不重算筆數。
local function receive(part, args)
    local L = C.loading
    if not L or args.sync ~= L.sync then return end
    if part == "begin" then
        L.header = args
    elseif part == "done" then
        L.footer = args
    else
        local items = L[part]
        local count = part == "zones" and "zoneCount" or "vehicleCount"
        for k, v in pairs(args.items) do
            if not items[k] then L[count] = L[count] + 1 end
            items[k] = v
        end
    end
    if L.header and L.footer and L.zoneCount == L.header.zones and L.vehicleCount == L.header.vehicles then
        finishSnapshot(L.footer)
    end
end

local function endLoad(args)
    if not C.loading or args.sync ~= C.loading.sync then return false end
    C.loading = nil
    return true
end

local function accept(args)
    seen(args.revision)
    if args.revision > C.data.revision then
        C.data.config, C.data.revision = args.config, args.revision
        C.data.status, C.data.history = args.status, args.history
        C.currentFor = nil
    end
    -- M.revert 寫的是差異的第一個值；反向比對可一併重播刪除和 false。
    local draft = M.copy(C.data.config)
    for _, change in ipairs(M.changes(C.draft, editStart)) do
        -- 政策先於車款重播。保留備份明寫的例外，只有預設停用才需要新加例外。
        if change.k == "vehicle" and change.p == "enabled" and C.data.info.isNew[change.s]
            and (change.a == true or (change.b == false and M.enabled(C.draft, C.data.info, change.s))) then
            local target = draft.vehicles[change.s]
            change.a = (draft.newVehicles == "disable" or (target and target.enabled == true)) and true or nil
        end
        M.revert(draft, change)
    end
    C.draft = draft
    C.version = C.version + 1
    -- 清空車池時顯示的預設可能是 0；換到有車的備份後，刪鍵不一定還代表 0。
    if C.applying.params then
        local eff = C.effective()
        for zone, values in pairs(C.applying.params) do
            for param, v in pairs(values) do
                local implied = eff[zone].implied[param] or M.PARAM_DEFAULTS[param]
                local edit = { k = "param", z = zone, p = param }
                if v ~= implied then edit.a = v end
                M.revert(draft, edit)
            end
        end
        C.version = C.version + 1
    end
    C.draftBase = C.hasChanges() and math.max(C.draftBase, args.revision) or C.data.revision
end

C.handlers = {
    part = function(args)
        local req = args.cmd == "applyResult" and C.applying or C.loading
        if not req or req.sync ~= args.sync then return end
        req.parts = req.parts or {}
        local batch = req.parts[args.batch] or { count = 0 }
        req.parts[args.batch] = batch
        if batch[args.index] then return end
        batch[args.index] = args.text
        batch.count = batch.count + 1
        if args.last then batch.total = args.index end
        if batch.total ~= batch.count then return end
        local data = M.jsonDecode(table.concat(batch))
        req.parts[args.batch] = nil
        if data then C.handlers[args.cmd](data) end
    end,
    begin = function(args) receive("begin", args) end,
    zones = function(args) receive("zones", args) end,
    vehicles = function(args) receive("vehicles", args) end,
    done = function(args) receive("done", args) end,
    applyResult = function(args)
        if args.sync and (not C.applying or args.sync ~= C.applying.sync) then return end
        if args.ok then
            if not C.applying then return end
            accept(args)
        elseif args.status and C.data and args.revision == C.data.revision then
            C.data.status = args.status
            C.data.history = args.history or C.data.history -- 要還原的備份剛發現缺了或壞了
            emit("status", args)
        end
        local recheck = C.applying and C.applying.recheck
        C.applying, editStart = nil, nil
        if args.stale then seen(args.revision) end
        syncStale()
        emit("applyResult", args)
        if args.ok or recheck or (not args.stale and C.stale and not C.loading) then C.request() end
    end,
    changed = function(args)
        if not C.data then
            if C.loading and (args.source == "read" or (args.ok and args.revision > (C.latest or 0))) then
                if args.ok then seen(args.revision) end
                C.request()
            end
            return
        end
        if args.revision and args.revision < C.data.revision then return end -- 晚到的舊通知
        local st = C.data.status
        if args.source == "read" or st.unreadable ~= args.unreadable then
            -- 設定檔不見了或放回來。通知、快照與套用回覆都沒有先後保證：先換標記，再一律重抓，以伺服器現況為準（草稿會保留）
            st.unreadable = args.unreadable
            emit("status", args)
            if C.applying then C.applying.recheck = true else C.request() end
        end
        if args.ok then seen(args.revision) end
        if args.ok and args.revision > C.data.revision then
            syncStale()
            -- 自己的 changed 可能比 applyResult 早到；由成功回覆統一重載一次。
            if C.applying then return end
            if C.hasChanges() then emit("stale", args)
            else C.request() end
        elseif args.ok and args.source == "file" and not st.ok and not C.applying then
            C.request() -- 寫壞又改回重建的預設，修訂不變：重抓狀態讓錯誤消失，草稿會保留
        elseif not args.ok and args.source == "file" then
            -- 通知只帶錯誤；警告（含「設定檔不見了」）還在，重新整理前先留著
            C.data.status = { ok = false, source = "file", revision = C.data.revision, errors = args.errors or {}, unreadable = args.unreadable,
                warnings = st.warnings, rebuilt = st.rebuilt, fallback = st.fallback, newVehicles = st.newVehicles }
            emit("status", args)
        end
    end,
    loadFailed = function(args)
        if endLoad(args) then emit("loadFailed", args) end
    end,
    denied = function(args)
        if args.cmd == "hello" and not endLoad(args) then return end
        if args.cmd == "apply" or args.cmd == "restore" then
            if args.sync and (not C.applying or args.sync ~= C.applying.sync) then return end
            C.applying, editStart = nil, nil
        end
        emit("denied", args)
    end,
    spawnResult = function(args) emit("spawnResult", args) end,
}

function C.onServerCommand(module, command, args)
    if module ~= M.NET_MODULE then return end
    local fn = C.handlers[command]
    if fn then fn(args or {}) end
end
Events.OnServerCommand.Add(C.onServerCommand)

-- 寫入可能已生效，逾時只能查現況，不能重送。舊回覆由 sync 擋下。
function C.checkTimeout()
    if not (C.applying or C.loading) then return end
    local now = getTimestampMs()
    if C.applying and now >= C.applying.deadline then
        -- 仍須保護送出後改回舊值的編輯，直到查詢到伺服器實際套用的版本。
        C.applying = nil
        emit("applyResult", { ok = false, reason = "timeout" })
        C.request()
    elseif C.loading and now >= C.loading.deadline then
        C.handlers.loadFailed({ cmd = "hello", sync = C.loading.sync })
    end
end

-- 目前生效的修訂是怎麼來、何時套用的（回傳 source, at）。開服時設定沒變不會新增修訂，status 記的是較晚那次
-- 開服檢查，所以先看變更紀錄最後一筆；對不上（紀錄沒寫成）才退回 status。更早的同號紀錄是修訂倒退之前的，不是這一版
function C.revisionOrigin()
    local d = C.data
    if not d then return nil, nil end
    local h = d.history or {}
    local last = h[#h]
    if last and last.revision == d.revision then return last.source, last.at end
    local st = d.status or {}
    return st.source, st.checkedAt
end

-- ---------------------------------------------------------------- 草稿
-- 用 M.changes：數量要和「未套用變更」列出的明細一致，設定檔明寫倍率 1 與沒寫算相同。
-- 面板每幀問好幾次：草稿的修改都經過 touched／discard／快照（C.version 遞增），依版本與兩份表快取
function C.changes()
    if not (C.data and C.draft) then return {} end
    local c = C.changesCache
    if not (c and c.version == C.version and c.data == C.data and c.draft == C.draft) then
        c = { version = C.version, data = C.data, draft = C.draft, list = M.changes(C.data.config, C.draft) }
        C.changesCache = c
    end
    return c.list
end

function C.hasChanges()
    return #C.changes() > 0
end

-- 有未套用變更的區域集合 { [zone] = true }；依 C.changes() 回傳的表身分快取（不用 tostring，Kahlua 會逐筆串表）
function C.changedZones()
    local list = C.changes()
    if C.changedZonesFor ~= list then
        local set = {}
        for _, e in ipairs(list) do
            if e.z then set[e.z] = true end
        end
        C.changedZonesFor, C.changedZonesSet = list, set
    end
    return C.changedZonesSet
end

-- 伺服器在編輯期間換了修訂而手上的快照還是舊的：放棄後重新載入，回到伺服器目前的設定
function C.discard()
    if not C.data then return end
    local reload = C.latest ~= nil and C.latest ~= C.data.revision
    C.draft, C.draftBase = M.copy(C.data.config), C.data.revision
    editStart = C.applying and C.data.config or nil
    if C.applying then C.applying.params = nil end
    syncStale() -- 重新載入被拒時仍提示落後，可以再按一次
    C.version = C.version + 1
    emit("draft")
    if reload then C.request() end
end

-- seen：確認覆寫時使用者看過的伺服器修訂號；nil（或非數字）時送 draftBase
function C.apply(seen)
    if not (C.data and C.draft) or C.applying or C.loading then return end
    local req = pending()
    local args = { base = tonumber(seen) or C.draftBase, sync = req.sync, config = C.draft }
    if isClient() and not M.fitsCommand(args) then
        emit("applyResult", { ok = false, reason = "size" })
        return
    end
    editStart = M.copy(C.draft)
    C.applying = req
    C.send("apply", args)
end

function C.restore(revision)
    if not C.data or C.applying or C.loading or C.stale or C.hasChanges() then return end
    editStart = C.data.config
    C.applying = pending()
    C.send("restore", { revision = revision, base = C.data.revision, sync = C.applying.sync })
end

-- 生成到身邊另要 ManipulateVehicle（同原版 /addvehicle）；按鈕停用只是方便，伺服器 N.canSpawn 每次重查
function C.canSpawn()
    if not isClient() then return true end
    local p = getPlayer()
    local role = p and p:getRole()
    return role ~= nil and role:hasCapability(Capability.ManipulateVehicle)
end

function C.spawn(full, skin)
    C.send("spawn", { full = full, skin = skin })
end

-- key 是引擎查的區名；被 MOD 併成別名時 effective 只有正式名的鍵
local function hasVehicles(eff, key)
    local z = eff[C.data.base.aliasOf[key] or key]
    if z then
        for _ in pairs(z.vehicles) do return true end
    end
    return false
end

-- 草稿生效後這區的估算狀態：
--   "normal"   = 自身清單有車，可照 M.stallChance 估算
--   "none"     = 清單空，且不會改抽到任何有車的區（一定一台都不生，估算顯示 0%）
--   "redirect" = 清單空，但設定檔明寫的燒毀車／特殊車機率會改抽到別區（抽到空清單還會中斷該塊停車區，無法用本區 spawnRate 估算）
-- 引擎用整數讀機率（rawgetInt 截去小數，VehicleType.java:96,128）；
-- 燒毀車先判（:178-185，>=100 就不會走特殊車），改抽 normalburnt／specialburnt；特殊車從 specialVehicles 抽（:191-193）。
function C.spawnEstimateState(zone)
    local eff = C.effective()
    local z = eff and eff[zone]
    if not z or hasVehicles(eff, zone) then return "normal" end
    local burnt = math.floor(z.params.chanceToSpawnBurnt or 0)
    if burnt > 0 and (hasVehicles(eff, "normalburnt") or hasVehicles(eff, "specialburnt")) then
        return "redirect"
    end
    if burnt >= 100 then return "none" end
    if math.floor(z.params.chanceToSpawnSpecial or 0) > 0 then
        return "redirect"
    end
    return "none"
end

function C.spawnsNothing(zone)
    return C.spawnEstimateState(zone) == "none"
end

-- 草稿轉成 validate 結構才能交給 build；草稿只會由面板產生，驗證失敗代表程式錯
function C.effective()
    if not (C.data and C.draft) then return nil end
    if C.cacheVersion == C.version and C.cache then return C.cache end
    local cfg = M.validate(C.draft, { zones = C.data.base.zones, aliasOf = C.data.base.aliasOf, scripts = C.data.info.scripts })
    cfg = cfg or M.defaultConfig()
    C.cache = M.build(C.data.base, cfg, C.data.info)
    C.cacheCfg = cfg
    C.cacheVersion = C.version
    return C.cache
end

local function touched()
    C.version = (C.version or 0) + 1
    if (C.muted or 0) > 0 then return end
    -- 改到和快照一樣就等於沒有編輯：基準對齊這份快照（快照已落後時照樣提示，放棄會重新載入）。
    -- 不在這裡重新載入：單人會在滑桿拖曳的呼叫堆疊裡同步換掉草稿
    if C.data and not C.hasChanges() then C.draftBase = C.data.revision end
    syncStale()
    emit("draft")
end

-- 批次編輯：中間不發 draft 事件，結束只發一次（一次改上百台車時面板不必逐台重建）
function C.batch(fn)
    C.muted = (C.muted or 0) + 1
    local ok, err = pcall(fn)
    C.muted = C.muted - 1
    touched()
    if not ok then error(err) end
end

-- 撤銷單一未套用變更（e 為 M.changes / C.changes 的一項）
function C.revert(e)
    if not (C.draft and e) then return false end
    if not M.revert(C.draft, e) then return false end
    local edits = C.applying and C.applying.params
    if e.k == "param" and edits and edits[e.z] then edits[e.z][e.p] = nil end
    touched()
    return true
end

local function zoneEntry(zone)
    C.draft.zones[zone] = C.draft.zones[zone] or {}
    return C.draft.zones[zone]
end

local function cleanZoneWeights(zone)
    local z = C.draft.zones[zone]
    if not z then return end
    if z.weights then
        local empty = true -- Kahlua 沒有 next()
        for _ in pairs(z.weights) do empty = false break end
        if empty then z.weights = nil end
    end
    local zEmpty = true
    for _ in pairs(z) do zEmpty = false break end
    if zEmpty then C.draft.zones[zone] = nil end
end

-- 設區域權重；等於原始權重（或原分布沒有此車且設為 0）就移除覆寫（草稿保持最小）
function C.setWeight(zone, script, w)
    w = math.max(0, math.floor(w * 100 + 0.5) / 100)
    local orig = C.data.base.zones[zone] and C.data.base.zones[zone].vehicles[script]
    if (orig and orig.spawnChance == w) or (not orig and w == 0) then
        local z = C.draft.zones[zone]
        if z and z.weights then
            z.weights[script] = nil
            cleanZoneWeights(zone)
        end
    else
        local z = zoneEntry(zone)
        z.weights = z.weights or {}
        z.weights[script] = w
    end
    touched()
end

-- 草稿沒寫時實際會套用的參數（M.build 的 implied；清單空的區特殊車、燒毀車是 0），沒有就是引擎預設
local function impliedParam(zone, param)
    local eff = C.effective()
    local v = eff and eff[zone] and eff[zone].implied[param]
    if v == nil then return M.PARAM_DEFAULTS[param] end
    return v
end

-- 等於不覆寫時會套用的值就移除覆寫（草稿保持最小）
function C.setParam(zone, param, v)
    local z = zoneEntry(zone)
    if impliedParam(zone, param) == v then z[param] = nil else z[param] = v end
    if C.applying then
        local edits = C.applying.params or {}
        C.applying.params = edits
        edits[zone] = edits[zone] or {}
        edits[zone][param] = v
    end
    touched()
end

function C.setEnabled(script, enabled)
    local v = C.draft.vehicles[script] or {}
    if enabled then v.enabled = nil else v.enabled = false end
    if C.draft.newVehicles == "disable" and enabled and C.data.info.isNew[script] then v.enabled = true end
    C.draft.vehicles[script] = v
    if v.enabled == nil and v.multiplier == nil then C.draft.vehicles[script] = nil end
    touched()
end

function C.resetZoneWeights(zone, scripts)
    local z = C.draft.zones[zone]
    if z and z.weights then
        for _, s in ipairs(scripts) do z.weights[s] = nil end
        cleanZoneWeights(zone)
    end
    touched()
end

function C.resetZone(zone)
    C.draft.zones[zone] = nil
    if C.applying and C.applying.params then C.applying.params[zone] = nil end
    touched()
end

function C.setNewVehicles(mode)
    C.draft.newVehicles = mode
    touched()
end

-- 補車設定（草稿）：key＝enabled／unseenHours／density／safehouseMargin
function C.respawnOf(key)
    local r = C.draft and C.draft.respawn
    if r and r[key] ~= nil then return r[key] end
    return M.RESPAWN_DEFAULTS[key]
end

-- 等於預設就移除（草稿保持最小，同 setMultiplier）
function C.setRespawn(key, value)
    local range = M.RESPAWN_RANGES[key]
    if range then
        value = math.max(range[1], math.min(range[2], value))
        if key == "safehouseMargin" then value = math.floor(value + 0.5) end
    end
    local r = C.draft.respawn or {}
    if value == M.RESPAWN_DEFAULTS[key] then r[key] = nil else r[key] = value end
    local empty = true -- Kahlua 沒有 next()
    for _ in pairs(r) do empty = false break end
    C.draft.respawn = (not empty) and r or nil
    touched()
end

-- 倍率（設計 4.1 的來源層／車輛層）：kind 是 "sources" 或 "vehicles"；1 表示沒有覆寫
function C.multOf(kind, key)
    local e = C.draft[kind] and C.draft[kind][key]
    return e and e.multiplier or 1
end

function C.setMultiplier(kind, key, m)
    m = math.max(0, math.floor(m * 100 + 0.5) / 100)
    C.draft[kind] = C.draft[kind] or {}
    local e = C.draft[kind][key] or {}
    if m == 1 then e.multiplier = nil else e.multiplier = m end
    C.draft[kind][key] = e
    local empty = true -- Kahlua 沒有 next()
    for _ in pairs(e) do empty = false break end
    if empty then C.draft[kind][key] = nil end
    touched()
end

-- 目前（草稿）某區某車的權重：有覆寫用覆寫，否則原始
function C.weightOf(zone, script)
    local z = C.draft.zones[zone]
    if z and z.weights and z.weights[script] ~= nil then return z.weights[script] end
    local orig = C.data.base.zones[zone] and C.data.base.zones[zone].vehicles[script]
    return orig and orig.spawnChance or 0
end

-- 生效值可能暫時蓋過草稿，例如特殊車清單全空。
function C.paramOf(zone, param)
    local eff = C.effective()
    local z = eff and eff[zone]
    local v = z and z.params[param]
    if v == nil then return M.PARAM_DEFAULTS[param] end
    return v
end

-- 原本（沒有任何覆寫）時某車在某區的占比 0–1；每份快照算一次
function C.baseShare(zone, script)
    if C.baseFor ~= C.data then
        C.baseFor, C.baseShares = C.data, {}
        for name, z in pairs(M.build(C.data.base, M.defaultConfig(), C.data.info)) do
            local total, shares = 0, {}
            for _, def in pairs(z.vehicles) do total = total + def.spawnChance end
            for s, def in pairs(z.vehicles) do shares[s] = total > 0 and def.spawnChance / total or 0 end
            C.baseShares[name] = shares
        end
    end
    local z = C.baseShares[zone]
    return z and z[script] or 0
end

-- 目前已套用設定（C.data.config）算出的生效表與各區占比（0–1）；每份快照算一次並快取
local function ensureCurrent()
    if not C.data then return nil, nil end
    if C.currentFor ~= C.data then
        local cfg = M.validate(C.data.config, { zones = C.data.base.zones, aliasOf = C.data.base.aliasOf, scripts = C.data.info.scripts })
        cfg = cfg or M.defaultConfig()
        local built = M.build(C.data.base, cfg, C.data.info)
        local shares = {}
        for name, z in pairs(built) do
            local total, s = 0, {}
            for _, def in pairs(z.vehicles) do total = total + def.spawnChance end
            for script, def in pairs(z.vehicles) do s[script] = total > 0 and def.spawnChance / total or 0 end
            shares[name] = s
        end
        C.currentFor, C.currentBuilt, C.currentShares = C.data, built, shares
    end
    return C.currentBuilt, C.currentShares
end

-- 目前伺服器已套用設定下某車在某區的占比 0–1（同 C.baseShare）；不在該區或尚未載入回 0
function C.currentShare(zone, script)
    local _, shares = ensureCurrent()
    local z = shares and shares[zone]
    return z and z[script] or 0
end

-- 目前伺服器已套用設定下某區的參數值；沒寫時退回引擎預設（與 C.paramOf 同單位與退回規則）
function C.currentParam(zone, param)
    local built = ensureCurrent()
    local z = built and built[zone]
    if not z then return nil end
    local v = z.params[param]
    if v == nil then return M.PARAM_DEFAULTS[param] end
    return v
end

function C.isEnabled(script)
    local cfg = C.effective() and C.cacheCfg
    return cfg and M.enabled(cfg, C.data.info, script)
end
