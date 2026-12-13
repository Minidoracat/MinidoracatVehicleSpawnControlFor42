-- MinidoracatVehicleSpawnControl 核心（純邏輯，不碰引擎）：設定驗證、原始分布快照、計算套用後的區域表。
-- 引擎事實（出處見 AGENTS.md「API 出處對照」與踩坑錄）：
--   * VehicleType.init 以 100/權重總和正規化；權重全 0 會變 NaN 並固定選到最後一台（VehicleType.java:72-81、IsoChunk.java:1321-1333）
--     → 停用一律「從清單移除」，套用結果不得出現 <= 0 的權重。
--   * 停車區抽到空清單或不存在的車名時 RandomizeModel 回 false，那塊停車區在這個區塊剩下的車位都不生
--     （IsoChunk.java:1003-1005,1317-1319,1333-1337）。抽到的不一定是自己的清單：一般區每格有 chanceToSpawnSpecial
--     改抽一個 specialCar 區、各區有 chanceToSpawnBurnt 改抽燒毀車、特殊區有 chanceToSpawnNormal 改用 parkingstall
--     （VehicleType.java:178-193）→ 快照丟掉查不到的車名；「整區停用」＝清單清空，並讓別的區不會再抽到它（M.build）。
--   * spawnRate=0 仍有 1%（IsoChunk.java:995 用 <=），所以不拿 spawnRate 當停用開關。
--   * 快取以原樣鍵存入、查詢先轉小寫（VehicleType.java:55,135,160,173）：有大寫的區域鍵引擎永遠查不到。原版與 MOD 都有
--     （luxuryDealership、middleClass、MOD 的 SemiTankerOnly）；設定檔仍用執行期表的原樣鍵，伺服器開服時另補小寫別名（MVSC_Server）。
require "MinidoracatVehicleSpawnControl/MVSC_Json"
MinidoracatVehicleSpawnControl = MinidoracatVehicleSpawnControl or {}
local M = MinidoracatVehicleSpawnControl

M.MOD_ID = "MinidoracatVehicleSpawnControlFor42"
M.PRIVATE_ROOT = "mod_storage/" .. string.lower(M.MOD_ID) .. "/"
if getModStorage ~= nil then
    M.STORAGE_ROOT = M.PRIVATE_ROOT
else
    -- compat-4222: 穩定後刪舊引擎根目錄分支，保留 mod_storage 與舊資料轉存。
    M.STORAGE_ROOT = "Lua/"
end
M.LOG = "[MinidoracatVehicleSpawnControlFor42] "
M.SCHEMA = 1
M.VANILLA = "pz-vanilla" -- ScriptManager.java:652
-- 3D 預覽換塗裝用的代理車種（media/scripts/MinidoracatVehicleSpawnControl_PreviewVehicles.txt）：不是真的車，目錄與設定都不列
M.PREVIEW_MODULE = "MVSCPreview"
function M.isPreviewScript(full)
    return string.sub(full, 1, #M.PREVIEW_MODULE + 1) == M.PREVIEW_MODULE .. "."
end

-- 可覆寫的區域參數與範圍（VehicleType.java:20-36,87-133 讀取的數值欄位）
M.ZONE_PARAMS = {
    spawnRate = { 0, 100 },
    chanceToSpawnNormal = { 0, 100 },
    chanceToSpawnBurnt = { 0, 100 },
    chanceToSpawnSpecial = { 0, 100 },
    chanceToPartDamage = { 0, 100 },
    chanceToSpawnKey = { 0, 100 },
    baseVehicleQuality = { 0, 2 },
}

-- 區域沒寫這個欄位時引擎用的值（VehicleType.java:20-36）；面板顯示用
M.PARAM_DEFAULTS = { spawnRate = 16, chanceToSpawnNormal = 80, chanceToSpawnBurnt = 0, chanceToSpawnSpecial = 5,
    chanceToPartDamage = 0, chanceToSpawnKey = 70, baseVehicleQuality = 1.0 }

-- 已探索停車區補車（MVSC_Respawn）：預設關閉。unseenHours 是現實小時（getTimestamp），不是遊戲小時
M.RESPAWN_DEFAULTS = { enabled = false, unseenHours = 168, density = 100, safehouseMargin = 10 }
M.RESPAWN_RANGES = { unseenHours = { 1, 8760 }, density = { 10, 100 }, safehouseMargin = { 0, 50 } }

function M.defaultConfig()
    local respawn = {}
    for k, v in pairs(M.RESPAWN_DEFAULTS) do respawn[k] = v end
    return { schema = M.SCHEMA, newVehicles = "keep", sources = {}, vehicles = {}, zones = {}, respawn = respawn }
end

-- 引擎在一個車位放車的機率（IsoChunk.AddVehicles_OnZone :984-995）：區域 spawnRate 依沙盒 CarSpawnRate 換算
-- （1 無、2 極低 /10 進位、3 低 /1.5 進位、4 一般、5 高 ×2；反編譯把 5 寫成固定 2，javap 看到的是 ×2），
-- 判斷用 Rand.Next(100) <= chance 所以多 1%。補車的目標車數與面板說明共用
function M.stallChance(spawnRate, carSpawnRate)
    local rate, s = tonumber(spawnRate) or M.PARAM_DEFAULTS.spawnRate, tonumber(carSpawnRate) or 4
    if s == 1 then return 0 end
    if s == 2 then rate = math.ceil(rate / 10)
    elseif s == 3 then rate = math.ceil(rate / 1.5)
    elseif s == 5 then rate = rate * 2 end
    return math.min(rate + 1, 100) / 100
end

-- 原版塞車路段（IsoChunk.java:1384,1451,1518,1585,1686,1754-1798）：每個車位放車機率寫死門檻 80（<=），
-- 不讀 VehicleType.spawnRate。只在「正式名與全部別名都是這四個鍵（忽略大小寫）、且不是 specialCar」時為真：
-- 若 MOD 把塞車區與一般停車區併成同表（或標成特殊區被一般區隨機抽到），改 spawnRate 仍會影響一般車位，不誤停用。
local TRAFFIC_JAM_KEYS = {
    trafficjamw = true,
    trafficjame = true,
    trafficjams = true,
    trafficjamn = true,
}

function M.isSpawnRateIgnored(name, baseZone)
    if type(name) ~= "string" or not TRAFFIC_JAM_KEYS[string.lower(name)] then return false end
    if type(baseZone) == "table" then
        if baseZone.special == true then return false end
        for _, alias in ipairs(baseZone.aliases or {}) do
            if type(alias) ~= "string" or not TRAFFIC_JAM_KEYS[string.lower(alias)] then return false end
        end
    end
    return true
end

-- ---------------------------------------------------------------- 原始分布快照
-- dist＝VehicleZoneDistribution。business2–12 等別名指向同一張表：以表身分分組，
-- 字典序最小的鍵當正式名稱，其他記成 aliases（只寫回一次，也不接受別名當設定鍵）。
-- resolve(name) 回完整 script 名或 nil：MOD 常用不帶模組的短名（如 "SemiTruck"，E2E core-mp 實見），引擎查得到
-- （ScriptManager.getVehicle），但停用與倍率以完整名稱比對，所以快照時統一成完整名稱；同名合併時權重相加。
-- 查不到的（車名寫錯、前後多了空白、車輛 MOD 沒裝）不放進快照，記在 dropped[車名] = { 區域… }：
-- 引擎抽到這種條目時那塊停車區剩下的車位都不生（IsoChunk.java:1333-1337,1003-1005），留著只會害別的車少生。
local function copyVehicles(vehicles, resolve, dropped, zone)
    local out = {}
    if type(vehicles) ~= "table" then return out end
    for script, def in pairs(vehicles) do
        if type(def) == "table" then
            local name = tostring(script)
            local full = name
            if resolve then full = resolve(name) end
            if full == nil then
                local zones = dropped[name] or {}
                zones[#zones + 1] = zone
                dropped[name] = zones
            else
                local w = tonumber(def.spawnChance) or 0
                local cur = out[full]
                if cur then cur.spawnChance = cur.spawnChance + w
                else out[full] = { index = tonumber(def.index) or -1, spawnChance = w } end
            end
        end
    end
    return out
end

function M.snapshot(dist, resolve)
    local byTable, keysOf = {}, {}
    for key, def in pairs(dist) do
        if type(def) == "table" then
            local k = tostring(key)
            if not keysOf[def] then keysOf[def] = {}; byTable[#byTable + 1] = def end
            local list = keysOf[def]
            list[#list + 1] = k
        end
    end
    local base = { zones = {}, aliasOf = {}, dropped = {} }
    for _, def in ipairs(byTable) do
        local keys = M.sortSafe(keysOf[def])
        local name = keys[1]
        local params = {}
        for p in pairs(M.ZONE_PARAMS) do params[p] = def[p] end
        local aliases = {}
        for i = 2, #keys do aliases[#aliases + 1] = keys[i]; base.aliasOf[keys[i]] = name end
        -- special：原本是特殊區（specialCar）的才記，套用時清單空了就暫時取消（M.build）
        base.zones[name] = { vehicles = copyVehicles(def.vehicles, resolve, base.dropped, name), params = params, aliases = aliases,
            special = def.specialCar == true or nil, live = def }
    end
    return base
end

-- ---------------------------------------------------------------- 驗證
-- 回 cfg, errors, warnings。有任何 error 整份拒絕（保留舊設定）；warning 只是被忽略的項目。
local function isObject(v) return type(v) == "table" and v ~= M.JSON_NULL end

local function checkNumber(v, lo, hi)
    return type(v) == "number" and v >= lo and v < math.huge and (hi == nil or v <= hi)
end

-- ctx = { zones = base.zones, aliasOf = base.aliasOf, scripts = { [fullName] = true } }
function M.validate(raw, ctx)
    local errors, warnings = {}, {}
    local function err(path, msg) errors[#errors + 1] = path .. ": " .. msg end
    local function warn(path, msg) warnings[#warnings + 1] = path .. ": " .. msg end
    if not isObject(raw) then
        err("(root)", "must be a JSON object { ... }")
        return nil, errors, warnings
    end
    local cfg = M.defaultConfig()
    local known = { schema = true, revision = true, newVehicles = true, sources = true, vehicles = true, zones = true,
        respawn = true }
    for k in pairs(raw) do
        if not known[k] then warn(k, "unknown key, ignored") end
    end
    if raw.schema ~= nil and raw.schema ~= M.SCHEMA then err("schema", "must be " .. M.SCHEMA) end
    if raw.newVehicles ~= nil then
        if raw.newVehicles == "keep" or raw.newVehicles == "disable" then cfg.newVehicles = raw.newVehicles
        else err("newVehicles", 'must be "keep" or "disable"') end
    end

    if raw.respawn ~= nil then
        if not isObject(raw.respawn) then err("respawn", 'must be an object like { "enabled": true }')
        else
            for k, v in pairs(raw.respawn) do
                local path, range = "respawn." .. k, M.RESPAWN_RANGES[k]
                if k == "enabled" then
                    if type(v) == "boolean" then cfg.respawn.enabled = v
                    else err(path, "must be true or false") end
                elseif range then
                    if checkNumber(v, range[1], range[2]) and (k ~= "safehouseMargin" or v == math.floor(v)) then cfg.respawn[k] = v
                    else err(path, "must be a number from " .. range[1] .. " to " .. range[2]) end
                else
                    warn(path, "unknown key, ignored")
                end
            end
        end
    end

    if raw.sources ~= nil then
        if not isObject(raw.sources) then err("sources", "must be an object { \"<modId>\": { ... } }")
        else
            for modId, s in pairs(raw.sources) do
                local path = "sources." .. modId
                if not isObject(s) then err(path, "must be an object like { \"multiplier\": 0.5 }")
                else
                    local entry = {}
                    if s.multiplier ~= nil then
                        if checkNumber(s.multiplier, 0) then entry.multiplier = s.multiplier
                        else err(path .. ".multiplier", "must be a number >= 0") end
                    end
                    cfg.sources[modId] = entry
                end
            end
        end
    end

    if raw.vehicles ~= nil then
        if not isObject(raw.vehicles) then err("vehicles", "must be an object { \"<Module.Script>\": { ... } }")
        else
            for script, v in pairs(raw.vehicles) do
                local path = "vehicles." .. script
                if not isObject(v) then err(path, "must be an object like { \"enabled\": false }")
                else
                    local entry = {}
                    if v.enabled ~= nil then
                        if type(v.enabled) == "boolean" then entry.enabled = v.enabled
                        else err(path .. ".enabled", "must be true or false") end
                    end
                    if v.multiplier ~= nil then
                        if checkNumber(v.multiplier, 0) then entry.multiplier = v.multiplier
                        else err(path .. ".multiplier", "must be a number >= 0") end
                    end
                    if not ctx.scripts[script] then warn(path, "vehicle script not found (mod removed?), kept but has no effect") end
                    cfg.vehicles[script] = entry
                end
            end
        end
    end

    if raw.zones ~= nil then
        if not isObject(raw.zones) then err("zones", "must be an object { \"<zone>\": { ... } }")
        else
            -- 大小寫不同但其實存在的鍵：報錯並給正確寫法（不然管理員會以為設定生效了）
            local byLower = {}
            for name in pairs(ctx.zones) do byLower[string.lower(name)] = name end
            for alias in pairs(ctx.aliasOf) do
                local k = string.lower(alias)
                byLower[k] = byLower[k] or alias
            end
            for zone, z in pairs(raw.zones) do
                local path = "zones." .. zone
                local exact = byLower[string.lower(zone)]
                if not ctx.zones[zone] and not ctx.aliasOf[zone] and exact then
                    err(path, 'zone names are case-sensitive, use "' .. exact .. '"')
                elseif ctx.aliasOf[zone] then
                    err(path, 'is an alias of "' .. ctx.aliasOf[zone] .. '", configure "' .. ctx.aliasOf[zone] .. '" instead')
                elseif not isObject(z) then
                    err(path, "must be an object")
                else
                    if not ctx.zones[zone] then warn(path, "zone not found (mod removed?), kept but has no effect") end
                    local entry = { params = {}, weights = {}, skins = {} }
                    for k, v in pairs(z) do
                        local range = M.ZONE_PARAMS[k]
                        if range then
                            if checkNumber(v, range[1], range[2]) then entry.params[k] = v
                            else err(path .. "." .. k, "must be a number from " .. range[1] .. " to " .. range[2]) end
                        elseif k ~= "weights" and k ~= "skins" then
                            warn(path .. "." .. k, "unknown key, ignored")
                        end
                    end
                    if z.weights ~= nil then
                        if not isObject(z.weights) then err(path .. ".weights", "must be an object { \"<Module.Script>\": <number> }")
                        else
                            for script, w in pairs(z.weights) do
                                if not checkNumber(w, 0) then err(path .. ".weights." .. script, "must be a number >= 0 (0 removes it from this zone)")
                                else
                                    entry.weights[script] = w
                                    if not ctx.scripts[script] then warn(path .. ".weights." .. script, "vehicle script not found, ignored") end
                                end
                            end
                        end
                    end
                    if z.skins ~= nil then
                        if not isObject(z.skins) then err(path .. ".skins", "must be an object { \"<Module.Script>\": <index> }")
                        else
                            for script, i in pairs(z.skins) do
                                if not checkNumber(i, -1) or i ~= math.floor(i) then err(path .. ".skins." .. script, "must be a whole number, -1 means random")
                                else entry.skins[script] = i end
                            end
                        end
                    end
                    cfg.zones[zone] = entry
                end
            end
        end
    end
    if #errors > 0 then return nil, M.sortSafe(errors), M.sortSafe(warnings) end
    return cfg, errors, M.sortSafe(warnings)
end

-- ---------------------------------------------------------------- 計算
-- info = { sourceOf = { [script] = modId }, isNew = { [script] = true }, scripts = { [script] = true } }
-- 回 { [zone] = { vehicles = {...}, params = {...}, implied = {...}, special = <bool|nil> } }，vehicles 只含權重 > 0 的車；
-- implied＝設定檔沒寫時實際會用的參數；params＝設定檔明寫值，沒寫就是 implied（面板顯示與「等於就不覆寫」都比 implied）；
-- 若所有特殊區皆無可用車，chanceToSpawnSpecial 生效值與 implied 皆強制為 0（保留 cfg 原設定），special 只有快照時是特殊區的才有，清單空時為 false。
function M.enabled(cfg, info, script)
    local v = cfg.vehicles[script]
    if v and v.enabled ~= nil then return v.enabled end
    if cfg.newVehicles == "disable" and info.isNew[script] then return false end
    return true
end

function M.multiplier(cfg, info, script)
    local m = 1
    local src = cfg.sources[info.sourceOf[script] or ""]
    if src and src.multiplier then m = m * src.multiplier end
    local v = cfg.vehicles[script]
    if v and v.multiplier then m = m * v.multiplier end
    return m
end

-- Kahlua 沒有 next()
local function isEmpty(t)
    for _ in pairs(t) do return false end
    return true
end

function M.build(base, cfg, info)
    local out = {}
    for name, zone in pairs(base.zones) do
        local zc = cfg.zones[name]
        local weights = {}
        for script, def in pairs(zone.vehicles) do weights[script] = { index = def.index, w = def.spawnChance } end
        if zc then
            for script, w in pairs(zc.weights) do
                if info.scripts[script] then
                    local cur = weights[script]
                    if cur then cur.w = w else weights[script] = { index = -1, w = w } end
                end
            end
        end
        local vehicles, largest, rescale = {}, 0, false
        for script, e in pairs(weights) do
            local w = e.w * M.multiplier(cfg, info, script)
            if w > 0 and M.enabled(cfg, info, script) then
                if w > 1e300 then w = 1e300 end
                if w < 1e-30 or w > 1e30 then rescale = true end
                if w > largest then largest = w end
                local index = e.index
                if zc and zc.skins[script] ~= nil then index = zc.skins[script] end
                vehicles[script] = { index = index, spawnChance = w }
            end
        end
        -- Java 用 float 算 100 / 總權重。只縮放極端車池，避免歸零或溢位；原設定不動。
        if rescale then
            for _, def in pairs(vehicles) do
                def.spawnChance = math.max(1e-30, def.spawnChance / largest)
            end
        end
        out[name] = { vehicles = vehicles }
    end
    -- 別的區抽到空清單一樣會中斷（見檔頭）：清單空的區不當特殊區、不改抽特殊車與燒毀車（整區停用＝一台都不生）；
    -- parkingstall 空了，特殊區也不再換成一般車。管理員在設定檔寫明的參數照用。
    -- 例外：所有 specialCar 區皆無可用車時 VehicleType.specialVehicles 為空，普通區觸發 chanceToSpawnSpecial 會因
    -- PZArrayUtil.pickRandom 回 null 在 VehicleType.java:191-195 NPE → 生效值與 implied 強制壓 0，原設定留在 cfg 待有池恢復。
    -- 已知限制：燒毀車固定從 normalburnt／specialburnt 抽（VehicleType.java:178-185），只清空其中一張時抽到它仍會中斷；
    -- 要處理得把抽到空的那張導向另一張，等有人這樣設定再做。
    local stallEmpty = out.parkingstall ~= nil and isEmpty(out.parkingstall.vehicles)
    local hasSpecial = false
    for name, zone in pairs(base.zones) do
        if zone.special and not isEmpty(out[name].vehicles) then
            hasSpecial = true
            break
        end
    end
    for name, zone in pairs(base.zones) do
        local zc = cfg.zones[name]
        local o = out[name]
        local empty = isEmpty(o.vehicles)
        local implied = {}
        for p in pairs(M.ZONE_PARAMS) do implied[p] = zone.params[p] end
        if empty then implied.chanceToSpawnBurnt = 0 end
        if empty or not hasSpecial then implied.chanceToSpawnSpecial = 0 end
        if zone.special then
            o.special = not empty
            if o.special and stallEmpty then implied.chanceToSpawnNormal = 0 end
        end
        local params = {}
        for p in pairs(M.ZONE_PARAMS) do
            if zc and zc.params[p] ~= nil then params[p] = zc.params[p] else params[p] = implied[p] end
        end
        -- VehicleType 會直接取用抽中的特殊車。空池不能抽，但要保留設定供恢復。
        if not hasSpecial then
            params.chanceToSpawnSpecial = 0
            o.specialLocked = true
        end
        o.params, o.implied = params, implied
    end
    return out
end

-- ---------------------------------------------------------------- 面板共用
function M.copy(v)
    if type(v) ~= "table" or v == M.JSON_NULL then return v end
    local out = {}
    for k, x in pairs(v) do out[k] = M.copy(x) end
    return out
end

-- validate 產出的結構轉回 config.json 的格式（面板送回伺服器、寫檔）。respawn 只寫和預設不同的值（同其他欄位，草稿保持最小）
function M.toRaw(cfg)
    local raw = { schema = M.SCHEMA, newVehicles = cfg.newVehicles, sources = M.copy(cfg.sources),
        vehicles = M.copy(cfg.vehicles), zones = {} }
    for k, v in pairs(cfg.respawn or {}) do
        if v ~= M.RESPAWN_DEFAULTS[k] then
            raw.respawn = raw.respawn or {}
            raw.respawn[k] = v
        end
    end
    for name, z in pairs(cfg.zones) do
        local e = M.copy(z.params)
        local hasW, hasS = false, false
        for _ in pairs(z.weights) do hasW = true end
        for _ in pairs(z.skins) do hasS = true end
        if hasW then e.weights = M.copy(z.weights) end
        if hasS then e.skins = M.copy(z.skins) end
        raw.zones[name] = e
    end
    return raw
end

function M.head(list, n)
    local out = {}
    for i = 1, math.min(#list, n) do out[i] = list[i] end
    return out
end

-- 兩份 raw 設定的結構化差異（變更紀錄與「未套用變更」用來寫人看得懂的摘要）。
-- 每項 { k = 種類, z = 區域, s = 車／來源, p = 參數, a = 舊值, b = 新值 }；k：policy／respawn／source／vehicle／param／weight／skin。
-- 不用點號路徑：車名本身含點（Base.CarNormal），拆不回來
function M.changes(a, b)
    a, b = a or {}, b or {}
    local out = {}
    local function add(e)
        if e.a ~= e.b then out[#out + 1] = e end
    end
    local function each(ta, tb, fn)
        local keys = {}
        for k in pairs(ta or {}) do keys[k] = true end
        for k in pairs(tb or {}) do keys[k] = true end
        for _, k in ipairs(M.sortedKeys(keys)) do fn(k, (ta or {})[k], (tb or {})[k]) end
    end
    add({ k = "policy", a = a.newVehicles or "keep", b = b.newVehicles or "keep" })
    local ra, rb = a.respawn or {}, b.respawn or {}
    for _, p in ipairs(M.sortedKeys(M.RESPAWN_DEFAULTS)) do
        local x, y = ra[p], rb[p]
        if x == nil then x = M.RESPAWN_DEFAULTS[p] end
        if y == nil then y = M.RESPAWN_DEFAULTS[p] end
        add({ k = "respawn", p = p, a = x, b = y })
    end
    each(a.sources, b.sources, function(src, x, y)
        add({ k = "source", s = src, a = (x or {}).multiplier or 1, b = (y or {}).multiplier or 1 })
    end)
    each(a.vehicles, b.vehicles, function(s, x, y)
        x, y = x or {}, y or {}
        add({ k = "vehicle", s = s, p = "enabled", a = x.enabled, b = y.enabled })
        add({ k = "vehicle", s = s, p = "multiplier", a = x.multiplier or 1, b = y.multiplier or 1 })
    end)
    local params = M.sortedKeys(M.PARAM_DEFAULTS)
    each(a.zones, b.zones, function(zone, x, y)
        x, y = x or {}, y or {}
        for _, p in ipairs(params) do add({ k = "param", z = zone, p = p, a = x[p], b = y[p] }) end
        each(x.weights, y.weights, function(s, wa, wb) add({ k = "weight", z = zone, s = s, a = wa, b = wb }) end)
        each(x.skins, y.skins, function(s, sa, sb) add({ k = "skin", z = zone, s = s, a = sa, b = sb }) end)
    end)
    return out
end

local function pruneZone(raw, zone)
    local z = raw.zones and raw.zones[zone]
    if not z then return end
    if z.weights and isEmpty(z.weights) then z.weights = nil end
    if z.skins and isEmpty(z.skins) then z.skins = nil end
    if isEmpty(z) then raw.zones[zone] = nil end
end

-- 把 M.changes 產出的單一項目 e（{ k, z, s, p, a, b }）寫回舊值 e.a；等於預設就移除鍵，空子表一起清。
-- vehicle.enabled 直接寫 raw（nil／true／false），不走 Client.setEnabled（避免受目前的 newVehicles 影響）
function M.revert(raw, e)
    if not (raw and e) then return false end
    local k = e.k
    if k == "policy" then
        raw.newVehicles = e.a
    elseif k == "respawn" then
        if e.a == nil or e.a == M.RESPAWN_DEFAULTS[e.p] then
            if raw.respawn then
                raw.respawn[e.p] = nil
                if isEmpty(raw.respawn) then raw.respawn = nil end
            end
        else
            raw.respawn = raw.respawn or {}
            raw.respawn[e.p] = e.a
        end
    elseif k == "source" then
        if e.a == nil or e.a == 1 then
            if raw.sources and raw.sources[e.s] then
                raw.sources[e.s].multiplier = nil
                if isEmpty(raw.sources[e.s]) then raw.sources[e.s] = nil end
            end
        else
            raw.sources = raw.sources or {}
            raw.sources[e.s] = raw.sources[e.s] or {}
            raw.sources[e.s].multiplier = e.a
        end
    elseif k == "vehicle" then
        if e.p == "enabled" then
            if e.a == nil then
                if raw.vehicles and raw.vehicles[e.s] then
                    raw.vehicles[e.s].enabled = nil
                    if isEmpty(raw.vehicles[e.s]) then raw.vehicles[e.s] = nil end
                end
            else
                raw.vehicles = raw.vehicles or {}
                raw.vehicles[e.s] = raw.vehicles[e.s] or {}
                raw.vehicles[e.s].enabled = e.a
            end
        elseif e.p == "multiplier" then
            if e.a == nil or e.a == 1 then
                if raw.vehicles and raw.vehicles[e.s] then
                    raw.vehicles[e.s].multiplier = nil
                    if isEmpty(raw.vehicles[e.s]) then raw.vehicles[e.s] = nil end
                end
            else
                raw.vehicles = raw.vehicles or {}
                raw.vehicles[e.s] = raw.vehicles[e.s] or {}
                raw.vehicles[e.s].multiplier = e.a
            end
        else
            return false
        end
    elseif k == "param" then
        if e.a == nil then
            if raw.zones and raw.zones[e.z] then
                raw.zones[e.z][e.p] = nil
                pruneZone(raw, e.z)
            end
        else
            raw.zones = raw.zones or {}
            raw.zones[e.z] = raw.zones[e.z] or {}
            raw.zones[e.z][e.p] = e.a
        end
    elseif k == "weight" then
        if e.a == nil then
            if raw.zones and raw.zones[e.z] and raw.zones[e.z].weights then
                raw.zones[e.z].weights[e.s] = nil
                pruneZone(raw, e.z)
            end
        else
            raw.zones = raw.zones or {}
            raw.zones[e.z] = raw.zones[e.z] or {}
            raw.zones[e.z].weights = raw.zones[e.z].weights or {}
            raw.zones[e.z].weights[e.s] = e.a
        end
    elseif k == "skin" then
        if e.a == nil then
            if raw.zones and raw.zones[e.z] and raw.zones[e.z].skins then
                raw.zones[e.z].skins[e.s] = nil
                pruneZone(raw, e.z)
            end
        else
            raw.zones = raw.zones or {}
            raw.zones[e.z] = raw.zones[e.z] or {}
            raw.zones[e.z].skins = raw.zones[e.z].skins or {}
            raw.zones[e.z].skins[e.s] = e.a
        end
    else
        return false
    end
    return true
end
