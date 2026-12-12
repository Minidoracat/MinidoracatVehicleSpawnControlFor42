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
-- 套用送出當下的草稿版本。有值＝套用還沒回覆（快照只在和新設定相同時取代草稿）；回覆成功時轉進 replaceDraft.version。
-- nil＝沒有進行中的套用（還原、套用被拒）。套用途中放棄時改記放棄後的版本：放棄後沒再編輯，回覆後的快照照常取代草稿
C.sentVersion = nil
C.applying = nil
C.listeners = {}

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

function C.request()
    C.loading = { zones = {}, vehicles = {} }
    C.send("hello", {})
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
        base.zones[name] = { vehicles = z.vehicles or {}, params = z.params or {}, aliases = z.aliases or {} }
        for _, a in ipairs(z.aliases or {}) do base.aliasOf[a] = name end
    end
    for full, v in pairs(L.vehicles) do v.display = localName(v, full) end
    local dirty = C.hasChanges()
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
    -- 保留的草稿仍以舊修訂為基準（照樣提示過期）；套用送出到快照之間的編輯也保留，並改以剛套用的修訂為基準；
    -- 和新設定已經一樣就等於沒有編輯，換成新快照
    local rd = C.replaceDraft
    local rev = tonumber(args.revision)
    local replace
    if rd and rd.revision and rev and rev < rd.revision then
        -- 比剛套用的修訂舊的快照（較早的請求晚到）：留著 rd 等新快照，草稿不動
        rd = nil
        replace = false
    elseif rd then
        C.replaceDraft = nil
        replace = rd.version == nil or rd.version == C.version
    elseif C.sentVersion then
        -- 套用還沒回覆：草稿是送出的那份或之後的編輯，和舊快照比沒有差異也不代表沒有編輯，留著（和新快照一樣才換）。
        -- 例外是套用途中放棄、之後沒再編輯（草稿等於舊快照、版本還是放棄當下的）：照常換成新快照
        replace = not dirty and C.sentVersion == C.version
    else
        replace = not dirty
    end
    if replace or not C.hasChanges() then
        C.draft, C.draftBase = M.copy(C.data.config), args.revision
    elseif rd then
        C.draftBase = rd.revision
    end
    -- 快照換了 data，effective 的快取靠版本失效，所以照樣遞增；草稿沒再被編輯時，等著比對的兩個版本號跟著前進，
    -- 否則下一份快照會誤以為送出後改過草稿、不肯取代（別人在這之間套用時，自己套用過的設定會被當成未套用變更）
    local v0 = C.version or 0
    C.version = v0 + 1
    if C.replaceDraft and C.replaceDraft.version == v0 then C.replaceDraft.version = C.version end
    if C.sentVersion == v0 then C.sentVersion = C.version end
    syncStale()
    emit("loaded", args)
end

C.handlers = {
    begin = function(args) C.loading = { sync = args.sync, zones = {}, vehicles = {} } end,
    zones = function(args)
        if not C.loading or C.loading.sync ~= args.sync then return end
        for k, v in pairs(args.items) do C.loading.zones[k] = v end
    end,
    vehicles = function(args)
        if not C.loading or C.loading.sync ~= args.sync then return end
        for k, v in pairs(args.items) do C.loading.vehicles[k] = v end
    end,
    done = function(args)
        if not C.loading or C.loading.sync ~= args.sync then return end
        finishSnapshot(args)
    end,
    applyResult = function(args)
        C.applying = nil
        -- 套用成功：下一份快照只在草稿沒再被改動時才取代（還原時 sentVersion 為 nil，一律取代）。
        -- 草稿本身不清空——快照送達前面板每幀都還在讀它
        if args.ok then C.replaceDraft = { version = C.sentVersion, revision = args.revision } end
        C.sentVersion = nil
        -- 過期拒絕帶著伺服器目前的修訂：就算漏收了 changed，放棄時也知道要重新載入
        if args.stale then
            seen(args.revision)
            syncStale()
        end
        emit("applyResult", args)
        if args.ok then C.request() end
    end,
    changed = function(args)
        if not C.data then return end
        if args.ok then seen(args.revision) end
        if args.ok and args.revision ~= C.data.revision then
            if C.hasChanges() then
                syncStale() -- 有未套用的編輯：只提示，不蓋掉
                emit("stale", args)
            else
                C.request()
            end
        elseif not args.ok and args.source == "file" then
            C.data.status = { ok = false, source = "file", revision = C.data.revision, errors = args.errors or {} }
            emit("status", args)
        end
    end,
    -- 重新載入被拒（面板開著時被拿掉權限）：快照不會來了，結束這次載入，不卡在「載入中」。
    -- 已收到 begin 的載入是另一次獲准的請求（回覆之間沒有先後保證），不取消
    denied = function(args)
        if args.cmd == "hello" and C.loading and not C.loading.sync then C.loading = nil end
        if args.cmd == "apply" or args.cmd == "restore" then C.applying, C.sentVersion = nil, nil end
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

-- 目前生效的修訂是怎麼來、何時套用的（回傳 source, at）。開服時設定沒變不會新增修訂，status 記的是較晚那次
-- 開服檢查，所以先從變更紀錄找這個修訂；找不到（紀錄被截掉）才退回 status
function C.revisionOrigin()
    local d = C.data
    if not d then return nil, nil end
    local h = d.history or {}
    for i = #h, 1, -1 do
        if h[i].revision == d.revision then return h[i].source, h[i].at end
    end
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
    C.replaceDraft = nil
    C.draft, C.draftBase = M.copy(C.data.config), C.data.revision
    syncStale() -- 重新載入被拒時仍提示落後，可以再按一次
    C.version = (C.version or 0) + 1
    -- 套用途中放棄：回覆後的快照只在放棄後沒再編輯時取代草稿（不把放棄的舊設定留成反向變更）；
    -- 放棄後又編輯就留著，連同撤回剛套用那筆一起列在確認清單，不默默丟掉新編輯
    if C.sentVersion then C.sentVersion = C.version end
    emit("draft")
    if reload then C.request() end
end

-- seen：確認覆寫時使用者看過的伺服器修訂號；nil（或非數字）時送 draftBase
function C.apply(seen)
    if not (C.data and C.draft) then return end
    C.sentVersion = C.version
    C.applying = true
    C.send("apply", { base = tonumber(seen) or C.draftBase, config = C.draft })
end

-- 還原成功會以新快照取代草稿，有未套用的編輯時不送（面板同時停用按鈕並說明）
function C.restore(revision)
    if C.hasChanges() then return end
    C.sentVersion = nil
    C.applying = true
    C.send("restore", { revision = revision })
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

-- 草稿生效後這區一台都不生：清單空，也不改抽特殊車或燒毀車（M.build 的 implied；設定檔寫明的機率照用）。
-- 引擎用整數讀機率（rawgetInt 截去小數，VehicleType.java:96,128）；燒毀車改抽 normalburnt／specialburnt（:178-183），兩張都空就抽不到
function C.spawnsNothing(zone)
    local eff = C.effective()
    local z = eff and eff[zone]
    if not z or hasVehicles(eff, zone) then return false end
    if math.floor(z.params.chanceToSpawnSpecial or 0) > 0 then return false end
    return math.floor(z.params.chanceToSpawnBurnt or 0) <= 0 or not (hasVehicles(eff, "normalburnt") or hasVehicles(eff, "specialburnt"))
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

-- 面板顯示的參數＝實際會套用的值：草稿有寫用草稿，否則用 impliedParam
function C.paramOf(zone, param)
    local z = C.draft.zones[zone]
    if z and z[param] ~= nil then return z[param] end
    return impliedParam(zone, param)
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
