-- MinidoracatVehicleSpawnControl 伺服器端（MP 專用伺服器與單人的權威端；MP client 不跑）。
--   開服：替有大寫的區域補小寫別名 → 快照原始 VehicleZoneDistribution（丟掉查不到的車名）→ 列舉車輛 script 與來源 MOD
--   → 讀 config.json → 改表 → VehicleType.Reset()
--   之後每 60 秒（真實時間）讀一次 config.json，內容變了才解析、驗證、套用。
-- 引擎事實：改表後必須 Reset() 才會生效；Reset 與生車同在伺服器主迴圈，可隨時呼叫
--   （VehicleType.java:231-234、GameServer.java:1012；E2E spike-mp 2026-09-26 實機驗證）。
-- 檔案都在 <cacheDir>/Lua/MinidoracatVehicleSpawnControl/（getFileReader/Writer 的根，LuaManager.java:5906-5932,6683-6715）。
if isClient() then return end
require "MinidoracatVehicleSpawnControl/MVSC_Core"

local M = MinidoracatVehicleSpawnControl
local S = {}
M.Server = S

local DIR = "MinidoracatVehicleSpawnControl/"
S.CONFIG = DIR .. "config.json"
S.CATALOG = DIR .. "catalog.json"
S.STATUS = DIR .. "status.json"
S.STATE = DIR .. "state.json"
S.HISTORY = DIR .. "history.json"
S.HISTORY_MAX = 50
S.BACKUP_SLOTS = 10
S.POLL_MS = 60000

-- ---------------------------------------------------------------- 檔案
function S.readText(path)
    if not getFileReader then return nil end
    local okO, r = pcall(getFileReader, path, false)
    if not okO then
        print(M.LOG .. "cannot read " .. path .. ": " .. tostring(r))
        return nil
    end
    if not r then return nil end
    local lines = {}
    local okR, errR = pcall(function()
        local line = r:readLine()
        while line ~= nil do
            lines[#lines + 1] = line
            line = r:readLine()
        end
    end)
    local okC, errC = pcall(r.close, r)
    if not okR then
        print(M.LOG .. "cannot read " .. path .. ": " .. tostring(errR))
        return nil
    end
    if not okC then
        print(M.LOG .. "cannot close " .. path .. ": " .. tostring(errC))
        return nil
    end
    return table.concat(lines, "\n")
end

function S.writeText(path, text)
    if not getFileWriter then
        print(M.LOG .. "cannot write " .. path)
        return false, "open"
    end
    local okO, w = pcall(getFileWriter, path, true, false)
    if not okO or not w then
        print(M.LOG .. "cannot write " .. path .. (okO and "" or ": " .. tostring(w)))
        return false, "open"
    end
    local okW, errW = pcall(w.write, w, text)
    local okC, errC = pcall(w.close, w)
    if not okW then
        print(M.LOG .. "cannot write " .. path .. ": " .. tostring(errW))
        return false
    end
    if not okC then
        print(M.LOG .. "cannot write " .. path .. ": " .. tostring(errC))
        return false
    end
    return true
end

-- BufferedReader.readLine 把 \r\n 與 \r 視為行尾，並吃掉最後一個換行（LuaManager.java:5910-5938）
local function normalizeText(text)
    local s = string.gsub(text, "\r\n", "\n")
    s = string.gsub(s, "\r", "\n")
    if string.sub(s, -1) == "\n" then s = string.sub(s, 1, -2) end
    return s
end

-- disk 為 S.readText 讀回值（readLine 已轉 \n 並去尾換行），expected 為 normalizeText(written)。
-- 僅明確符合本次寫入內容或其截斷前綴才回真；nil 或外部換入的其他內容一律回假。
local function isOwnOrPrefix(disk, expected)
    if disk == nil then return false end
    return #disk <= #expected and string.sub(expected, 1, #disk) == disk
end

-- LuaFileWriter 底層是 PrintWriter，寫入錯誤不拋例外也未暴露 checkError（LuaManager.java:6687-6720,12809-12826）；
-- 寫完讀回比對才能偵測靜默截斷或無法讀回。沒取得 writer 時不應復原別人另存的檔。
local function writeVerified(path, text)
    local ok, reason = S.writeText(path, text)
    if not ok then return false, nil, reason end
    local readBack = S.readText(path)
    if readBack == nil or readBack ~= normalizeText(text) then
        print(M.LOG .. "write verification failed for " .. path)
        return false, readBack
    end
    return true, readBack
end

local function writeJson(path, value)
    local ok = writeVerified(path, M.jsonEncode(value, true) .. "\n")
    return ok
end

-- ---------------------------------------------------------------- 車輛目錄
-- 來源以 script body 的載入紀錄判斷（BaseScriptObject.java:137-144：modId、body 交錯），不看 module 名。
-- 第一筆是建立者；之後的是覆寫者。
local function sourceName(modId)
    if modId == M.VANILLA then return "Project Zomboid" end
    local info = getModInfoByID(modId)
    return info and info:getName() or modId
end

local function displayName(script)
    local model = script:getCarModelName() or script:getName()
    local key = "IGUI_VehicleName" .. tostring(model)
    local text = getText(key)
    if text == nil or text == key then return script:getFullName() end
    return text
end

function S.collectScripts()
    local list = ScriptManager.instance:getAllVehicleScripts()
    local out = {}
    for i = 0, list:size() - 1 do
        local s = list:get(i)
        local full = s:getFullName()
        if not M.isPreviewScript(full) then
            local bodies = s:getLoadedScriptBodies()
            local src, overrides = "unknown", {}
            if bodies and bodies:size() > 0 then
                src = bodies:get(0)
                for j = 2, bodies:size() - 1, 2 do
                    local m = bodies:get(j)
                    if m ~= src then overrides[#overrides + 1] = m end
                end
            end
            out[full] = { name = displayName(s), nameKey = tostring(s:getCarModelName() or s:getName()), source = src,
                sourceName = sourceName(src), overriddenBy = overrides, skins = s:getSkinCount() }
        end
    end
    return out
end

-- 世界上不留 3D 預覽的代理車種。代理只會因為頂替（載入的車記著已不存在的車種，多半是拿掉車輛 MOD 後的舊車，
-- chooseRandomScript 從全部車種隨機挑，BaseVehicle.java:1596-1620）或管理員生車進到世界；客戶端用自己記憶體裡同名的
-- 車種畫世界上的車，預覽改過的那一號會讓那位管理員看到幻影車（2026-10-06 E2E proxy-overlap）。
-- 每台車加入世界都會觸發 OnSpawnVehicleStart（生成與從存檔載入：IsoChunk.java:3772、VehiclesDB2.java:522,585
-- → BaseVehicle.addToWorld :8013 → createPhysics :818），建物理之前照原版的分法重挑：零輪的換成燒毀車，有輪的
-- （單人預覽過的代理）換成一般車。
local pools
function S.replacePreviewVehicle(vehicle)
    local script = vehicle:getScript()
    if not (script and M.isPreviewScript(script:getFullName())) then return end
    if not pools then
        pools = { [true] = {}, [false] = {} }
        local list = ScriptManager.instance:getAllVehicleScripts()
        for i = 0, list:size() - 1 do
            local s = list:get(i)
            if not M.isPreviewScript(s:getFullName()) then
                local pool = pools[s:getWheelCount() > 0]
                pool[#pool + 1] = s:getFullName()
            end
        end
    end
    local pool = pools[script:getWheelCount() > 0]
    if #pool == 0 then return end
    local old, new = script:getFullName(), pool[ZombRand(#pool) + 1]
    vehicle:setScript(new)
    -- 塗裝序號沿用舊的；超出新車種的塗裝數會在畫車時出錯（VehicleScript.getSkin 不檢查範圍）
    local skins = vehicle:getSkinCount()
    if skins > 0 and (vehicle:getSkinIndex() < 0 or vehicle:getSkinIndex() >= skins) then vehicle:setSkinIndex(ZombRand(skins)) end
    print(M.LOG .. "replaced preview vehicle type " .. old .. " with " .. new .. " at "
        .. math.floor(vehicle:getX()) .. "," .. math.floor(vehicle:getY()))
end

-- ---------------------------------------------------------------- 狀態
local function loadState(text)
    local st = text and M.jsonDecode(text)
    if type(st) ~= "table" then st = {} end
    if type(st.firstSeen) ~= "table" then st.firstSeen = nil end
    st.revision = tonumber(st.revision) or 0
    return st
end

-- 首次安裝時現有車輛都記 0（不是「新偵測」）；之後才出現的記出現時間。
local function markSeen(st, scripts, now)
    local firstRun = st.firstSeen == nil
    st.firstSeen = st.firstSeen or {}
    local isNew = {}
    for full in pairs(scripts) do
        if st.firstSeen[full] == nil then st.firstSeen[full] = firstRun and 0 or now end
        if st.firstSeen[full] > 0 then isNew[full] = true end
    end
    return isNew
end

-- ---------------------------------------------------------------- 套用
local function snapshotLive()
    local saved = {}
    for name, z in pairs(S.base.zones) do
        local live = z.live
        if type(live) == "table" then
            local params = {}
            for p in pairs(M.ZONE_PARAMS) do params[p] = live[p] end
            saved[name] = { live = live, vehicles = live.vehicles, params = params, specialCar = live.specialCar }
        end
    end
    return saved
end

local function restoreLive(saved)
    for name, old in pairs(saved) do
        local ok, err = pcall(function()
            local live = old.live
            live.vehicles = old.vehicles
            for p in pairs(M.ZONE_PARAMS) do live[p] = old.params[p] end
            live.specialCar = old.specialCar
        end)
        if not ok then
            print(M.LOG .. "restoreLive failed for " .. tostring(name) .. ": " .. tostring(err))
        end
    end
    if VehicleType and VehicleType.Reset then
        local ok, err = pcall(VehicleType.Reset)
        if not ok then print(M.LOG .. "restoreLive Reset failed: " .. tostring(err)) end
    end
end

local function applyLive(built)
    for name, z in pairs(built) do
        local live = S.base.zones[name].live
        local vehicles = {}
        for script, def in pairs(z.vehicles) do vehicles[script] = { index = def.index, spawnChance = def.spawnChance } end
        live.vehicles = vehicles
        for p in pairs(M.ZONE_PARAMS) do live[p] = z.params[p] end
        if z.special ~= nil then live.specialCar = z.special end -- 清單空的特殊區不讓隨機特殊車抽到（M.build）
    end
    VehicleType.Reset() -- 下一次生車時用新表重建快取
end

local function writeLive(built)
    local saved = snapshotLive()
    local ok, err = pcall(applyLive, built)
    if not ok then
        restoreLive(saved)
        error(err, 0)
    end
end

local function writeCatalog(built)
    local vehicles, zones = {}, {}
    for full, s in pairs(S.info.catalog) do
        local e = { name = s.name, source = s.source, sourceName = s.sourceName, skins = s.skins,
            new = S.info.isNew[full] == true, enabled = M.enabled(S.cfg, S.info, full), zones = {} }
        if #s.overriddenBy > 0 then e.overriddenBy = s.overriddenBy end
        vehicles[full] = e
    end
    for name, z in pairs(built) do
        local total = 0
        for _, def in pairs(z.vehicles) do total = total + def.spawnChance end
        local list = {}
        for script, def in pairs(z.vehicles) do
            list[script] = { weight = def.spawnChance, percent = math.floor(def.spawnChance / total * 1000 + 0.5) / 10 }
            local v = vehicles[script]
            if v then v.zones[#v.zones + 1] = name end
        end
        zones[name] = { aliases = S.base.zones[name].aliases, params = z.params, vehicles = list,
            original = S.base.zones[name].vehicles }
    end
    for _, v in pairs(vehicles) do M.sortSafe(v.zones) end
    return writeJson(S.CATALOG, { revision = S.state.revision, generatedAt = getTimestampMs(),
        note = "Generated by the server. Read-only: edit config.json instead.", vehicles = vehicles, zones = zones })
end

-- 補車報表也會重寫同一個檔。失敗警告只留一筆，恢復寫入時移除。
function S.saveStatus()
    local warnings = S.status.warnings
    local message = "failed to write " .. S.STATUS
    for i = #warnings, 1, -1 do
        if warnings[i] == message then table.remove(warnings, i) end
    end
    if not writeJson(S.STATUS, S.status) then
        warnings[#warnings + 1] = message
        print(M.LOG .. "config warning: " .. message)
    end
end

local function writeStatus(ok, source, errors, warnings)
    local newList = {}
    for full in pairs(S.info.isNew) do newList[#newList + 1] = full end
    local warns = {}
    for _, w in ipairs(warnings or {}) do warns[#warns + 1] = w end
    S.status = { ok = ok, source = source, revision = S.state.revision, checkedAt = getTimestampMs(),
        errors = errors or {}, warnings = warns, newVehicles = M.sortSafe(newList) }
    S.saveStatus()
end

-- 接受的設定依修訂號輪流寫進 10 個槽（Lua 沒有刪檔 API）；回傳槽號供變更紀錄還原，寫入失敗回 nil（不留假槽號以免讀到舊槽）
local function backup(text)
    local slot = S.state.revision % S.BACKUP_SLOTS + 1
    local path = DIR .. "backups/config-" .. slot .. ".json"
    if not writeVerified(path, text) then
        print(M.LOG .. "backup failed for revision " .. S.state.revision .. " (slot " .. slot .. ")")
        return nil
    end
    return slot
end

local function validSlot(slot)
    local n = tonumber(slot)
    if not n or n ~= math.floor(n) or n < 1 or n > S.BACKUP_SLOTS then return nil end
    return n
end

function S.readBackup(slot)
    local n = validSlot(slot)
    if not n then return nil end
    return S.readText(DIR .. "backups/config-" .. n .. ".json")
end

local function addHistory(entry)
    local list = S.history
    list[#list + 1] = entry
    while #list > S.HISTORY_MAX do table.remove(list, 1) end
    return writeJson(S.HISTORY, list)
end

-- 通知線上管理員（MVSC_ServerNet 提供）。通知失敗不能中斷套用：此時修訂號已遞增、表已改好，
-- 中斷會讓 init 半途停下、輪詢永遠不啟動（E2E panel-mp 實踩：開服時 getOnlinePlayers 丟 NPE）。
local function notify(ok, source, errors)
    if not S.notify then return end
    local okCall, err = pcall(S.notify, ok, source, errors)
    if not okCall then print(M.LOG .. "notify failed: " .. tostring(err)) end
end

-- 這次套用改了什麼（變更紀錄的摘要）。開服時比對上一筆紀錄的備份（伺服器關著時可能有人改過檔），
-- 沒有可比的就不寫；其他情況比對目前生效的設定
S.HISTORY_CHANGES = 40
function S.changesFrom(source, cfg)
    local prev
    if source == "boot" then
        local last = S.history[#S.history]
        local text = last and last.revision == S.state.revision and last.slot and S.readBackup(last.slot)
        local raw = text and M.jsonDecode(text)
        local old = type(raw) == "table" and M.validate(raw, { zones = S.base.zones, aliasOf = S.base.aliasOf, scripts = S.info.scripts })
        if not old then return nil end
        prev = M.toRaw(old)
    else
        prev = M.toRaw(S.cfg)
    end
    return M.changes(prev, M.toRaw(cfg))
end

-- 寫入 config.json 失敗或 writeLive 失敗時，復原前先再讀確認磁碟仍是本次寫入內容或其截斷前綴才回寫；
-- 無法確認歸屬時先隔離；恢復可讀後不可把被拒的整份寫入當成服主的新修訂。
local pendingRestore
local recoveryWarning = "could not verify recovery of " .. S.CONFIG .. "; check the file before restarting"
local function setRecoveryWarning(needed)
    S.status.recoveryPending = needed or nil
    local warnings = S.status.warnings
    for i, w in ipairs(warnings) do
        if w == recoveryWarning then
            if not needed then table.remove(warnings, i) end
            S.saveStatus()
            return
        end
    end
    if needed then
        warnings[#warnings + 1] = recoveryWarning
        S.saveStatus()
    end
end

local function restoreConfigFile(prevDisk, prevLastText, expected)
    local before = S.readText(S.CONFIG)
    if before == nil then
        pendingRestore = { disk = prevDisk, lastText = prevLastText, expected = expected }
        print(M.LOG .. "cannot read " .. S.CONFIG .. " for recovery; will check on next poll")
        setRecoveryWarning(true)
        return false
    end
    if before == prevDisk then
        pendingRestore, S.lastText = nil, before
        setRecoveryWarning(false)
        return true
    end
    if not isOwnOrPrefix(before, expected) then
        print(M.LOG .. "skipped restoring " .. S.CONFIG .. ": file changed externally")
        return false
    end
    local fallback
    if prevDisk ~= nil then
        fallback = prevDisk .. "\n"
    else
        fallback = M.jsonEncode(M.toRaw(S.cfg), true) .. "\n"
    end
    local restored, readBack = writeVerified(S.CONFIG, fallback)
    local cur = readBack or S.readText(S.CONFIG)
    local original = prevDisk or normalizeText(fallback)
    if restored or cur == original then
        pendingRestore, S.lastText = nil, cur
        setRecoveryWarning(false)
        print(M.LOG .. "restored previous " .. S.CONFIG)
        return true
    end
    if cur == nil then
        pendingRestore = { disk = prevDisk, lastText = prevLastText, expected = expected, fallback = original }
    elseif isOwnOrPrefix(cur, expected) or isOwnOrPrefix(cur, original) then
        -- 持續寫不進去時，下一次面板重試仍須復原到第一次的原文，不把殘檔當成原文。
        pendingRestore = { disk = original, fragment = cur }
        S.lastText = cur
    else
        S.lastText = prevLastText
    end
    print(M.LOG .. "failed to restore previous " .. S.CONFIG)
    setRecoveryWarning(true)
    return false
end

-- 已拒收的外部檔案要保護；自己初次建檔留下的殘檔則允許管理員重新儲存。
local rejectedText

-- 解析＋驗證＋套用一份設定檔文字。失敗時保留目前生效的設定（也不寫檔）。
-- opts.write＝驗證通過後才寫入 config.json（面板套用、還原）；opts.user＝操作者（變更紀錄）。
-- 第三個回傳值：寫入失敗 "save"、磁碟已變更 "conflict"、外部檔案被拒收 "invalidFile"。
function S.applyText(text, source, opts)
    opts = opts or {}
    local raw, perr = M.jsonDecode(text)
    local cfg, errors, warnings
    if raw == nil then
        errors, warnings = { tostring(perr) }, {}
    else
        cfg, errors, warnings = M.validate(raw, { zones = S.base.zones, aliasOf = S.base.aliasOf, scripts = S.info.scripts })
    end
    if not cfg then
        for _, e in ipairs(errors) do print(M.LOG .. "config rejected (" .. source .. "): " .. e) end
        if not opts.write then -- 面板送錯只回給送的人，不蓋掉檔案狀態
            rejectedText = text
            writeStatus(false, source, errors, warnings)
        end
        notify(false, source, errors)
        return false, errors, nil
    end
    local changes = S.changesFrom(source, cfg)
    -- 開服時和上一筆紀錄內容相同：照常重套（重開服後分布表回到原狀），但不加修訂號、不備份、不寫變更紀錄，
    -- 否則每次重啟都留一筆「與前一版內容相同」，10 個備份槽幾天內就被同一份設定洗掉（服主 2026-10-03 要求）。
    -- changes 為 nil（沒有上一筆可比，例如第一次開服）照常記成新修訂
    local unchanged = source == "boot" and changes ~= nil and #changes == 0
    -- 先完成純計算再寫檔與改表：M.build 失敗時不污染 S.cfg、不寫 config.json
    local built = M.build(S.base, cfg, S.info)
    local prevDisk, prevLastText, expected, writtenReadBack, wroteConfig
    if opts.write then
        prevDisk = S.readText(S.CONFIG)
        if prevDisk == nil and cacheFileExists(S.CONFIG) then
            print(M.LOG .. "refused to overwrite unreadable " .. S.CONFIG)
            return false, { "cannot read " .. S.CONFIG }, "save"
        end
        if prevDisk ~= nil and prevDisk ~= S.lastText then
            print(M.LOG .. "refused to overwrite externally modified " .. S.CONFIG)
            return false, { S.CONFIG .. " changed on disk" }, "conflict"
        end
        if prevDisk ~= nil and prevDisk == rejectedText then
            return false, S.status.errors, "invalidFile"
        end
        if pendingRestore and pendingRestore.fragment == prevDisk and prevDisk ~= nil then
            prevDisk = pendingRestore.disk
        end
        prevLastText = S.lastText
        expected = normalizeText(text)
        local okWrite, readBack, reason = writeVerified(S.CONFIG, text)
        if not okWrite then
            if reason ~= "open" and (readBack == nil or isOwnOrPrefix(readBack, expected)) then
                restoreConfigFile(prevDisk, prevLastText, expected)
            elseif readBack ~= nil then
                print(M.LOG .. "skipped restoring " .. S.CONFIG .. ": file changed externally")
            end
            local saveErr = { "failed to write " .. S.CONFIG }
            print(M.LOG .. "config save failed (" .. source .. "): " .. S.CONFIG)
            return false, saveErr, "save"
        end
        writtenReadBack = readBack -- 讀回值待 writeLive 成功後再當輪詢基準（readLine 會吃掉結尾換行）
        wroteConfig = true
    end
    local okLive, errLive = pcall(writeLive, built)
    if not okLive then
        if wroteConfig then
            restoreConfigFile(prevDisk, prevLastText, expected)
        end
        error(errLive, 0)
    end
    if wroteConfig then
        pendingRestore = nil
        S.lastText = writtenReadBack
    end
    rejectedText = nil
    S.cfg = cfg
    if not unchanged then S.state.revision = S.state.revision + 1 end
    if not writeJson(S.STATE, S.state) then -- 開服時 markSeen 可能新增了首次出現的車，沒變更也要存
        warnings[#warnings + 1] = "failed to write " .. S.STATE
    end
    local slot = nil
    if not unchanged then
        slot = backup(text)
        if not slot then
            warnings[#warnings + 1] = "failed to write backup for revision " .. S.state.revision
        end
    end
    if not writeCatalog(built) then
        warnings[#warnings + 1] = "failed to write " .. S.CATALOG
    end
    if not unchanged then
        local histOk = addHistory({ revision = S.state.revision, at = getTimestampMs(), source = source, user = opts.user or "", slot = slot,
            changes = changes and M.head(changes, S.HISTORY_CHANGES) or nil,
            changeCount = changes and #changes or nil })
        if not histOk then
            warnings[#warnings + 1] = "failed to write " .. S.HISTORY
        end
    end
    writeStatus(true, source, {}, warnings)
    for _, w in ipairs(warnings) do print(M.LOG .. "config warning: " .. w) end
    if unchanged then
        print(M.LOG .. "config unchanged since revision " .. S.state.revision .. ", re-applied without a new revision (boot)")
    else
        print(M.LOG .. "applied config revision " .. S.state.revision .. " (" .. source .. (opts.user and (", " .. opts.user) or "") .. ")")
    end
    notify(true, source, {})
    return true, {}, nil
end

local function loadHistory(text)
    local list = text and M.jsonDecode(text)
    if type(list) ~= "table" then return {} end
    local out = {}
    for _, e in ipairs(list) do
        if type(e) == "table" and tonumber(e.revision) then
            e.slot = validSlot(e.slot)
            out[#out + 1] = e
        end
    end
    return out
end

-- 有大寫的區域名（原版 luxuryDealership、middleClass，MOD 的 SemiTankerOnly）引擎永遠查不到：快取以原樣鍵存、
-- 查詢先轉小寫（VehicleType.java:55,135,160,173），地圖上畫這種區的車位整塊不生車。補一個指向同一張表的小寫名稱，
-- 快照會把它記成別名，設定檔照舊用原樣鍵。特殊區不補：每個鍵各算一個特殊區（:136-138），補了隨機特殊車抽到它的機會加倍。
local function addLowercaseAliases(dist)
    local keys = {}
    for key, def in pairs(dist) do
        if type(key) == "string" and type(def) == "table" and string.lower(key) ~= key then keys[#keys + 1] = key end
    end
    for _, key in ipairs(M.sortSafe(keys)) do
        local lower, def = string.lower(key), dist[key]
        local head = M.LOG .. "zone " .. key .. " can't be found by the game (it looks zones up in lowercase); "
        if dist[lower] == nil and def.specialCar ~= true then
            dist[lower] = def
            print(head .. "added alias " .. lower)
        elseif dist[lower] == nil then
            print(head .. "not aliased: it is a special zone")
        elseif dist[lower] ~= def then
            print(head .. "not aliased: another zone is already named " .. lower)
        end
    end
end

-- ---------------------------------------------------------------- 開服與輪詢
-- 同一張 VehicleZoneDistribution 只拍一次原始快照：開服套用若途中拋錯重試，不得重拍可能已被改動的 live 表。
local bootBase, bootBaseDist, interruptedDefault

local function applyBoot(text)
    local bootError
    -- 開服途中拋錯再試：看過內容的殘檔必須逐字相同，未讀回的才比對預設檔前綴。
    if text and interruptedDefault and (text == interruptedDefault.fragment
        or (interruptedDefault.expected and isOwnOrPrefix(text, interruptedDefault.expected))) then
        bootError = "failed to create default " .. S.CONFIG
    elseif text == nil then
        interruptedDefault = nil
        local defaultText = M.jsonEncode(S.cfg, true) .. "\n"
        local ok, readBack, reason = writeVerified(S.CONFIG, defaultText)
        if ok then
            text = readBack
            print(M.LOG .. "created default " .. S.CONFIG)
        else
            bootError = "failed to create default " .. S.CONFIG
            print(M.LOG .. bootError)
            if reason ~= "open" then
                local cur = readBack or S.readText(S.CONFIG)
                local expected = normalizeText(defaultText)
                if cur == nil then
                    pendingRestore = { creating = true, expected = expected }
                    interruptedDefault = pendingRestore
                elseif isOwnOrPrefix(cur, expected) then
                    interruptedDefault = { fragment = cur }
                    text = cur
                end
            end
        end
    end
    if not bootError then interruptedDefault = nil end
    if bootError or not S.applyText(text, "boot", nil) then
        -- 開服時保留原檔，套用原始分布並讓目錄、狀態與輪詢仍可用。
        local built = M.build(S.base, S.cfg, S.info)
        writeLive(built)
        local warnings = {}
        if not writeJson(S.STATE, S.state) then warnings[#warnings + 1] = "failed to write " .. S.STATE end
        if not writeCatalog(built) then warnings[#warnings + 1] = "failed to write " .. S.CATALOG end
        for _, w in ipairs(warnings) do print(M.LOG .. "config warning: " .. w) end
        if bootError then
            writeStatus(false, "boot", { bootError }, warnings)
        elseif #warnings > 0 then
            for _, w in ipairs(warnings) do S.status.warnings[#S.status.warnings + 1] = w end
            S.saveStatus()
        end
    end
    S.lastText = text
    interruptedDefault = nil
end

function S.init()
    if S.base then return end
    S.nextPoll = getTimestampMs() + S.POLL_MS
    if bootBaseDist ~= VehicleZoneDistribution then bootBase, interruptedDefault = nil, nil end
    if not bootBase then
        addLowercaseAliases(VehicleZoneDistribution)
        bootBase = M.snapshot(VehicleZoneDistribution, function(name)
            local s = ScriptManager.instance:getVehicle(name)
            return s and s:getFullName() or nil
        end)
        bootBaseDist = VehicleZoneDistribution
        for _, name in ipairs(M.sortedKeys(bootBase.dropped)) do
            print(M.LOG .. 'removed "' .. name .. '" from zone ' .. table.concat(bootBase.dropped[name], ", ")
                .. ": no vehicle has that name (the game would stop filling the parking lot whenever it picked it)")
        end
    end
    local catalog = S.collectScripts()
    local scripts = {}
    for full in pairs(catalog) do scripts[full] = true end
    -- 拍快照、列舉車款期間服主可能剛部署檔案；讀不到既有檔不等於沒有檔案。
    local stateText = S.readText(S.STATE)
    local historyText = S.readText(S.HISTORY)
    local text = S.readText(S.CONFIG)
    if (not text and cacheFileExists(S.CONFIG)) or (not stateText and cacheFileExists(S.STATE))
        or (not historyText and cacheFileExists(S.HISTORY)) then
        print(M.LOG .. "cannot read existing configuration, state or history; will retry on next poll")
        return
    end
    pendingRestore, rejectedText = nil, nil
    S.state = loadState(stateText)
    S.history = loadHistory(historyText)
    for _, e in ipairs(S.history) do
        local rev = tonumber(e.revision)
        if rev and rev > S.state.revision then S.state.revision = rev end
    end
    S.info = { catalog = catalog, scripts = scripts, sourceOf = {}, isNew = markSeen(S.state, scripts, getTimestampMs()) }
    for full, s in pairs(catalog) do S.info.sourceOf[full] = s.source end
    S.cfg = M.defaultConfig()
    S.lastText = nil
    S.base = bootBase
    local ok, err = pcall(applyBoot, text)
    if not ok then
        S.base = nil
        S.lastText = nil
        error(err, 0)
    end
    S.nextPoll = getTimestampMs() + S.POLL_MS
end

function S.poll()
    local text = S.readText(S.CONFIG)
    if text == nil then return end
    if pendingRestore then
        local old = pendingRestore
        if text == old.fragment then return end
        pendingRestore = nil
        if text == old.disk or text == old.fallback then
            S.lastText = text
            setRecoveryWarning(false)
            return
        end
        if old.expected and isOwnOrPrefix(text, old.expected) then
            if old.creating then
                S.lastText = text
            else
                restoreConfigFile(old.disk, old.lastText, old.expected)
            end
            return
        end
    end
    if text == S.lastText then return end
    local accepted = S.applyText(text, "file", nil)
    S.lastText = text
    return accepted
end

local function onTick()
    if not S.nextPoll then return end
    local now = getTimestampMs()
    if now < S.nextPoll then return end
    S.nextPoll = now + S.POLL_MS
    if S.base then S.poll() else S.init() end
end

-- OnInitGlobalModData 在專用伺服器與單人都會觸發，且早於第一次生車（E2E spike-mp）
Events.OnInitGlobalModData.Add(S.init)
Events.OnTick.Add(onTick)
Events.OnSpawnVehicleStart.Add(S.replacePreviewVehicle)
