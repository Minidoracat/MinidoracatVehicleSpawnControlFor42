-- MinidoracatVehicleSpawnControl 伺服器端（MP 專用伺服器與單人的權威端；MP client 不跑）。
--   開服：替有大寫的區域補小寫別名 → 快照原始 VehicleZoneDistribution（丟掉查不到的車名）→ 列舉車輛 script 與來源 MOD
--   → 讀 config.json → 改表 → VehicleType.Reset()
--   之後每 60 秒（真實時間）讀一次 config.json，內容變了才解析、驗證、套用。
-- 引擎事實：改表後必須 Reset() 才會生效；Reset 與生車同在伺服器主迴圈，可隨時呼叫
--   （VehicleType.java:231-234、GameServer.java:1012；E2E spike-mp 2026-09-26 實機驗證）。
-- 檔名相對 M.STORAGE_ROOT。42.23 的 reader 會逐檔退回 Lua/，只有開服轉存可用這條回退路徑。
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
local RECEIPT = DIR .. "storage.txt"
S.HISTORY_MAX = 50
S.BACKUP_SLOTS = 10
S.POLL_MS = 60000

-- ---------------------------------------------------------------- 檔案
local function exists(path)
    return fileExists(getMyDocumentFolder() .. "/" .. M.STORAGE_ROOT .. path)
end

local function openReader(path)
    return getModStorage():reader(path)
end

local function openWriter(path)
    return getModStorage():writer(path)
end

-- Kahlua：正常 EOF 回一個 nil，Java 讀取中斷卻可能回零個值而不拋 Lua 錯誤。
-- 回布林不用 error()：被 pcall 接住的錯誤仍會進引擎錯誤清單（家族 pitfalls.md）。呼叫時 readLine() 必須是最後一個引數。
local function checkedLine(...)
    return select("#", ...) == 1, (...)
end

local function readFile(path)
    local okO, r = pcall(openReader, path)
    if not okO then
        print(M.LOG .. "cannot read " .. path .. ": " .. tostring(r))
        return nil
    end
    if not r then return nil end
    local lines = {}
    local okR, done = pcall(function()
        while true do
            local got, line = checkedLine(r:readLine())
            if not got then return false end
            if line == nil then return true end
            lines[#lines + 1] = line
        end
    end)
    local okC, errC = pcall(r.close, r)
    if not okR or not done then
        print(M.LOG .. "cannot read " .. path .. ": " .. (okR and "readLine failed" or tostring(done)))
        return nil
    end
    if not okC then
        print(M.LOG .. "cannot close " .. path .. ": " .. tostring(errC))
        return nil
    end
    return table.concat(lines, "\n")
end

function S.readText(path)
    if exists(path) ~= true then return nil end
    local text = readFile(path)
    if exists(path) ~= true then return nil end
    return text
end

function S.writeText(path, text)
    local okO, w = pcall(openWriter, path)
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

-- 足跡可達數萬行。常態存檔只查長度與結尾代數，不為驗截斷把每一行搬回 Lua。
function S.verifyFooter(path, offset, footer)
    if exists(path) ~= true then return false end
    local ok, r = pcall(openReader, path)
    if not ok or not r then return false end
    local read, matches = pcall(function()
        if r:skip(offset) ~= offset then return false end
        local got, line = checkedLine(r:readLine())
        if not got or line ~= footer then return false end
        got, line = checkedLine(r:readLine())
        return got and line == nil
    end)
    local closed = pcall(r.close, r)
    return read and matches and closed and exists(path) == true
end

-- state/history 只由本 MOD 寫；開服後若有人換檔或上次寫入截斷，不能用記憶體副本覆蓋。
local metadata = {}
local function writeJson(path, value)
    local json = M.jsonEncode(value, true)
    if path == S.STATE and metadata[path] == json then return true end
    local ok, text = writeVerified(path, json .. "\n")
    if ok and (path == S.STATE or path == S.HISTORY) then metadata[path] = text end
    return ok
end

-- 磁碟上的已經不是我們最後寫成的那份（被換掉、寫到一半、讀不到）
local function metadataMoved(path)
    local prior = metadata[path]
    return exists(path) ~= (prior ~= nil) or (prior and S.readText(path) ~= prior)
end

local function existsOld(path)
    return fileExists(getMyDocumentFolder() .. "/Lua/" .. path)
end

-- 設定與各世界足跡各自成組，不從無法判讀的檔案建預設。
-- 沒有收據時逐路徑新根優先、舊根補缺：0.5.2 在 42.23 照樣把部分檔寫進新根，同名的舊根檔再也讀不到
-- （ModStorage.java:217-232），只能接手疊層再由呼叫端整組驗證。第二個回傳值是要從舊根補的路徑。
-- backups 只給主設定，值是備份檔的路徑集合：有收據就是早已整組搬完，舊根的檔一律過時、不讀；新根缺哪個檔由呼叫端判斷
-- （第三個回傳值為真）。讀不到的備份當成空檔回傳（還原不了，但不是沒有檔案），另列在第四個回傳值；還沒搬完時照停，舊根那份可能是好的。
-- 足跡不帶：少一份時看不出較新的代數去了哪，沿用較舊那份可能重複補車，只能停下。
-- 失敗回 nil、原因、檔案、是不是舊根那份（給 S.loadProblem）。
function S.readGroup(dir, paths, backups)
    local files, fromOld, shadowed, unread, hasCurrent, legacy = {}, {}, {}, {}, false, false
    local storage = getModStorage()
    if not storage then return nil end
    for _, path in ipairs(paths) do
        local current, old = exists(path), existsOld(path)
        -- 世界目錄若為保留名，ModStorage 會拒絕查檔。不另換名字，避免寫出第二份。
        local ok, found = pcall(storage.exists, storage, path)
        if not ok or found ~= (current or old) then
            print(M.LOG .. "cannot locate " .. path .. ": " .. tostring(found))
            return nil, "unreadable", path
        end
        if type(current) ~= "boolean" or type(old) ~= "boolean" then return nil, "unreadable", path end
        if current then hasCurrent = true end
        if old and current then shadowed[#shadowed + 1] = path end
        if old and not current then legacy, fromOld[path] = true, true end
        if current or old then files[path] = true end
    end
    -- 收據只認本次新根。整套資料退回 42.22 後，舊根也可能留有上一次的收據。
    local receipt = dir .. "storage.txt"
    local marked = exists(receipt)
    local settled = backups ~= nil and marked == true
    if settled then
        for path in pairs(fromOld) do files[path] = nil end
        legacy, hasCurrent = false, true
    end
    if type(marked) ~= "boolean" or (marked and (legacy or not hasCurrent or S.readText(receipt) ~= "1")) then
        print(M.LOG .. "incomplete migration: check both Lua/ and " .. M.STORAGE_ROOT .. dir)
        return nil, marked == true and S.readText(receipt) and "damaged" or "unreadable", receipt
    end
    local adopt = not marked and (legacy or #shadowed > 0)
    if adopt and #shadowed > 0 then
        print(M.LOG .. "both Lua/ and " .. M.STORAGE_ROOT .. " have " .. table.concat(shadowed, ", ")
            .. "; using the " .. M.STORAGE_ROOT .. " copies")
    end
    for _, path in ipairs(paths) do
        if files[path] then
            local text = readFile(path)
            local moved = exists(path) ~= not fromOld[path]
            if not text or moved then
                print(M.LOG .. "cannot verify " .. path)
                if moved then return nil, "changed", path end
                if adopt or not (backups and backups[path]) then return nil, "unreadable", path, fromOld[path] end
                unread[path] = true
            end
            files[path] = text or ""
        end
    end
    -- 探測時不存在、讀整組期間才部署的檔：本輪不建預設也不轉存，下輪整組重讀（還會讀舊根時兩根都要看）
    for _, path in ipairs(paths) do
        if not files[path] and (exists(path) ~= false or (not settled and existsOld(path) ~= false)) then
            print(M.LOG .. path .. " appeared while loading")
            return nil, "changed", path
        end
    end
    return files, adopt and fromOld or nil, settled, unread
end

-- 只在整組驗證後呼叫，只補新根缺的檔。失敗留下兩邊現場供核對，絕不刪檔或改舊根；重開會從缺的檔續傳。
-- 失敗回 false、原因、檔案。
function S.copyLegacy(dir, paths, files, fromOld)
    for _, path in ipairs(paths) do
        local text = files[path]
        if text and fromOld[path] then
            if readFile(path) ~= text or exists(path) ~= false or not writeVerified(path, text .. "\n") then
                print(M.LOG .. "migration stopped at " .. path .. "; check both folders before restarting")
                return false, "migrate", path
            end
        end
    end
    for _, path in ipairs(paths) do
        if exists(path) ~= (files[path] ~= nil) or (files[path] and S.readText(path) ~= files[path]) then
            print(M.LOG .. "files changed during migration: " .. path)
            return false, "changed", path
        end
    end
    local receipt = dir .. "storage.txt"
    if exists(receipt) ~= false or not writeVerified(receipt, "1\n") then return false, "migrate", receipt end
    print(M.LOG .. "verified migration to " .. M.STORAGE_ROOT .. dir)
    return true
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
local function record(v)
    return type(v) == "table" and v ~= M.JSON_NULL
end

local function natural(n)
    return type(n) == "number" and n >= 0 and n < 9007199254740991 and n == math.floor(n)
end

local function loadState(text)
    if not text then return { revision = 0 } end
    local st = M.jsonDecode(text)
    if not record(st) or not natural(st.revision) or not record(st.firstSeen) then return nil end
    for full, at in pairs(st.firstSeen) do
        if type(full) ~= "string" or not natural(at) then return nil end
    end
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
    local paused = "Vehicle refill paused: check the world's respawn files and host log."
    for i = #warnings, 1, -1 do
        if warnings[i] == message or warnings[i] == paused then table.remove(warnings, i) end
    end
    if M.RespawnTrack and M.RespawnTrack.retryAt then warnings[#warnings + 1] = paused end
    if not writeJson(S.STATUS, S.status) then
        warnings[#warnings + 1] = message
        print(M.LOG .. "config warning: " .. message)
    end
end

local function backupPath(slot)
    return DIR .. "backups/config-" .. slot .. ".json"
end

-- 接受的設定依修訂號輪流寫進 10 個槽；寫入失敗回 nil，不留假槽號以免讀到舊槽。
local function backup(text)
    local slot = S.state.revision % S.BACKUP_SLOTS + 1
    local path = backupPath(slot)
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
    return S.readText(backupPath(n))
end

-- 還在保留範圍卻還原不了的紀錄（備份缺了、壞了，或紀錄倒退之前的）。只在記憶體：開服時重新判斷，補回檔案就恢復
local lost = {}

function S.restorePoint(e)
    return e.slot ~= nil and not lost[e] and S.state.revision - e.revision < S.BACKUP_SLOTS
end

-- 給面板的變更紀錄（複本，單人模式不能動到要寫進檔案的那張表）：還原不了的不帶 slot，不是單純過期的標 lost。
-- 倒退之前的修訂號和現在不能比，再看它是不是清單最後幾筆
function S.historyView()
    local list = M.copy(S.history)
    for i, e in ipairs(S.history) do
        if not S.restorePoint(e) then
            list[i].slot = nil
            list[i].lost = S.state.revision - e.revision < S.BACKUP_SLOTS and #list - i < S.BACKUP_SLOTS or nil
        end
    end
    return list
end

-- 一份備份現在收不收得下、檔案本身好不好。區域別名與車款隨 MOD 增減而變：現況不過才改驗格式與數值，那種不算壞，還原時再列原因。
-- 先驗現況：NO_ENV 對每個車款、區域都產警告並插入排序，大設定會慢上百倍。
local NO_ENV = { zones = {}, aliasOf = {}, scripts = {} }
local function checkBackup(text, ctx)
    local raw = M.jsonDecode(text)
    local cfg = M.validate(raw, ctx)
    return cfg, cfg or M.validate(raw, NO_ENV)
end

local function currentEnv()
    return { zones = S.base.zones, aliasOf = S.base.aliasOf, scripts = S.info.scripts }
end

-- 設定檔不見時能指給服主還原的那一版：不見之前最近一份現在仍收得下的備份（車輛 MOD 換過後舊備份可能已不合現況）。
-- 不見的那版本來就等於預設（沒加修訂）時什麼都沒丟，不指版本
local function restorable(last)
    if last.rebuilt == last.revision then return nil end
    for i = #S.history - 1, 1, -1 do
        local e = S.history[i]
        if e.revision <= last.rebuilt and S.restorePoint(e)
            and M.validate(M.jsonDecode(S.readBackup(e.slot)), currentEnv()) then return e.revision end
    end
    return nil
end

-- 「設定檔不見、已建預設」的警告；面板靠 text 認出這筆，改寫成玩家語言
local function rebuiltNote()
    local last = S.history[#S.history]
    if not (last and last.rebuilt) then return nil end
    local restore = restorable(last)
    return { restore = restore, text = S.CONFIG .. " was missing; created defaults."
        .. (restore and (" To undo, restore revision " .. restore .. " from History.") or "") }
end

-- 還原要用的備份內容。缺了或壞了回 nil 並記住，警告指著它時改指下一份好的
function S.restoreText(e)
    if not S.restorePoint(e) then return nil end
    local text = S.readBackup(e.slot)
    local _, good = checkBackup(text, currentEnv())
    if good then return text end
    print(M.LOG .. "missing or damaged backup: " .. backupPath(e.slot))
    lost[e] = true
    if S.status.rebuilt then
        S.status.rebuilt = rebuiltNote()
        S.status.warnings[1] = S.status.rebuilt.text -- writeStatus 永遠把它放第一筆
        S.saveStatus()
    end
    return nil
end

local function writeStatus(ok, source, errors, warnings)
    local newList = {}
    for full in pairs(S.info.isNew) do newList[#newList + 1] = full end
    local rebuilt, warns = rebuiltNote(), {}
    if rebuilt then warns[1] = rebuilt.text end
    for _, w in ipairs(warnings or {}) do warns[#warns + 1] = w end
    if existsOld(S.CONFIG) then
        warns[#warns + 1] = "Legacy config still present. Edit " .. M.STORAGE_ROOT .. S.CONFIG .. " only."
    end
    -- fallback＝開服後還沒有任何設定套用成功，目前是遊戲原本的分布；執行中才改壞的不算，舊設定還在
    S.status = { ok = ok, source = source, revision = S.state.revision, checkedAt = getTimestampMs(),
        errors = errors or {}, warnings = warns, rebuilt = rebuilt, fallback = S.fallback or nil, newVehicles = M.sortSafe(newList) }
    S.saveStatus()
end

S.historyUnsaved = false -- 記憶體裡的紀錄還沒寫成，輪詢時補寫
local function saveHistory()
    S.historyUnsaved = not writeJson(S.HISTORY, S.history)
    return not S.historyUnsaved
end

local function addHistory(entry)
    local list = S.history
    list[#list + 1] = entry
    while #list > S.HISTORY_MAX do table.remove(list, 1) end
    return saveHistory()
end

-- PENDING＝正在重建 config.json，內容是當時變更紀錄最後一筆的修訂號，紀錄多一筆就自動失效。
-- writer 開檔即截斷，中斷會留下空檔或預設文字的前段，有這個記號才認得是自己的殘檔、可以重寫。
local PENDING = DIR .. "rebuilding.txt"
S.pendingDropped = false -- 該撤回但沒寫成：不再採信磁碟上的舊記號，輪詢時再撤到成功為止
local function pendingMark(history)
    local last = history[#history]
    return string.format("%.0f", last and last.revision or 0)
end

-- 讀不到回 nil：不能當成沒有記號，否則重建好的預設會被當成服主的設定
local function readPending()
    if S.pendingDropped or exists(PENDING) == false then return "-" end
    return S.readText(PENDING)
end

local function clearPending()
    S.pendingDropped = exists(PENDING) ~= false and S.readText(PENDING) ~= "-" and not writeVerified(PENDING, "-\n")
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
function S.changesFrom(source, cfg, previous)
    if source ~= "boot" then previous = S.cfg end
    if not previous then return nil end
    return M.changes(M.toRaw(previous), M.toRaw(cfg))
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
-- 第三個回傳值：寫入失敗 "save"、讀不到設定檔 "unreadable"、磁碟已變更 "conflict"、外部檔案被拒收 "invalidFile"。
function S.applyText(text, source, opts)
    opts = opts or {}
    local raw, perr = M.jsonDecode(text)
    local cfg, errors, warnings
    if raw == nil then
        errors, warnings = { tostring(perr) }, {}
    else
        cfg, errors, warnings = M.validate(raw, currentEnv())
    end
    if not cfg then
        for _, e in ipairs(errors) do print(M.LOG .. "config rejected (" .. source .. "): " .. e) end
        if not opts.write then -- 面板送錯只回給送的人，不蓋掉檔案狀態
            rejectedText = text
            clearPending() -- 殘檔已被服主換掉，之後的空檔不是我們的
            writeStatus(false, source, errors, warnings)
        end
        notify(false, source, errors)
        return false, errors, nil
    end
    if source ~= "boot" then
        for _, path in ipairs({ S.STATE, S.HISTORY }) do
            if metadataMoved(path) then
                if S.status.storageError ~= path then
                    local message = "Changed or unreadable " .. path .. "; check the file before restarting."
                    print(M.LOG .. message)
                    S.status.ok, S.status.source, S.status.checkedAt = false, "file", getTimestampMs()
                    S.status.storageError, S.status.errors = path, { message }
                    S.saveStatus()
                    notify(false, "file", S.status.errors)
                end
                return false, S.status.errors, "save"
            end
        end
    end
    local changes = S.changesFrom(source, cfg, opts.previous)
    -- 開服時和上一筆紀錄內容相同：照常重套（重開服後分布表回到原狀），但不加修訂號、不備份、不寫變更紀錄，
    -- 否則每次重啟都留一筆「與前一版內容相同」，10 個備份槽幾天內就被同一份設定洗掉（服主 2026-10-03 要求）。
    -- changes 為 nil（沒有上一筆可比，例如第一次開服）照常記成新修訂
    -- 紀錄上的 rebuilt＝這筆是設定檔不見後重建的，值是不見的那一版。最後一筆有它就警告，改設定或還原會多一筆，警告自然消失。
    -- 檔案內容還是預設（這時 S.cfg 就是預設）代表服主沒處理過，頂多重存了一次：沿用同一筆，警告與補車足跡都留著
    local last = S.history[#S.history]
    local untouched = (source == "boot" or source == "file") and last and last.rebuilt
        and #M.changes(M.toRaw(S.cfg), M.toRaw(cfg)) == 0
    local unchanged = untouched or source == "boot" and changes ~= nil and #changes == 0
    -- 先完成純計算再寫檔與改表：M.build 失敗時不污染 S.cfg、不寫 config.json
    local built = M.build(S.base, cfg, S.info)
    local prevDisk, prevLastText, expected, writtenReadBack, wroteConfig
    if opts.write then
        prevDisk = S.readText(S.CONFIG)
        -- 已知有檔卻讀不到時不重建：新檔被刪後 ModStorage 的 reader 會回退到 Lua/ 舊檔（Lua/ModStorage.java:217-233）。
        if prevDisk == nil and (exists(S.CONFIG) ~= false or S.lastText ~= nil) then
            print(M.LOG .. "refused to overwrite unreadable " .. S.CONFIG)
            return false, { "cannot read " .. S.CONFIG }, "unreadable"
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
    rejectedText, S.fallback = nil, false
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
    local histOk = true
    if not unchanged then
        histOk = addHistory({ revision = S.state.revision, at = getTimestampMs(), source = source, user = opts.user or "", slot = slot,
            changes = changes and M.head(changes, S.HISTORY_CHANGES) or nil,
            changeCount = changes and #changes or nil, rebuilt = opts.rebuilt })
    elseif opts.rebuilt and not last.rebuilt then
        last.rebuilt = opts.rebuilt
        histOk = saveHistory()
    end
    if not histOk then warnings[#warnings + 1] = "failed to write " .. S.HISTORY end
    if histOk or not opts.rebuilt then clearPending() end
    writeStatus(true, source, {}, warnings)
    for _, w in ipairs(warnings) do print(M.LOG .. "config warning: " .. w) end
    if unchanged then
        print(M.LOG .. "config unchanged since revision " .. S.state.revision .. ", re-applied without a new revision (" .. source .. ")")
    else
        print(M.LOG .. "applied config revision " .. S.state.revision .. " (" .. source .. (opts.user and (", " .. opts.user) or "") .. ")")
    end
    notify(true, source, {})
    return true, {}, nil
end

-- 種類 → 面板顯示必備的字串欄位（M.changes）
local CHANGE_KINDS = { policy = {}, respawn = { "p" }, source = { "s" }, vehicle = { "s", "p" }, param = { "z", "p" },
    weight = { "z", "s" }, skin = { "z", "s" } }
-- 第二個回傳值：最後一段連續遞增從第幾筆開始。0.5.2 時刪過 state.json 會從 1 重新編號（[..14, 1, 2]），
-- 前後兩段共用備份槽，分不出槽裡是哪一段寫的，所以更早的都不能還原
local function loadHistory(text)
    if not text then return {}, 1 end
    local list = M.jsonDecode(text)
    if not record(list) or #list == 0 or #list > S.HISTORY_MAX then return nil end
    local prev, start = 0, 1
    for n, e in ipairs(list) do
        if not record(e) or not natural(e.revision) or e.revision < 1 or not natural(e.at)
            or type(e.source) ~= "string" or type(e.user) ~= "string" then return nil end
        if e.revision <= prev then start = n end
        if e.slot == M.JSON_NULL then e.slot = nil end
        if e.slot ~= nil and e.slot ~= e.revision % S.BACKUP_SLOTS + 1 then return nil end
        if e.rebuilt ~= nil and (not natural(e.rebuilt) or e.rebuilt > e.revision) then return nil end
        if e.changeCount ~= nil and not natural(e.changeCount) then return nil end
        if e.changes ~= nil then
            if not record(e.changes) or #e.changes > S.HISTORY_CHANGES then return nil end
            for i, change in pairs(e.changes) do
                if type(i) ~= "number" or not record(change) or not CHANGE_KINDS[change.k] then return nil end
                for _, key in ipairs(CHANGE_KINDS[change.k]) do
                    if type(change[key]) ~= "string" then return nil end
                end
                -- 面板依種類直接格式化舊值與新值（MVSC_UI.formatChangeValue）：型別不對就整份不收
                local want = change.k == "policy" and "string"
                    or (change.k == "vehicle" or change.k == "respawn") and change.p == "enabled" and "boolean" or "number"
                for _, side in ipairs({ "a", "b" }) do
                    if change[side] == M.JSON_NULL then change[side] = nil end
                    if change[side] ~= nil and type(change[side]) ~= want then return nil end
                end
            end
        end
        prev = e.revision
    end
    return list, start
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

-- 停著不動的原因，只給有權限的面板看（MVSC_ServerNet）：file 是資料夾裡的檔名，不含伺服器路徑；
-- old＝Lua/ 那份；detail＝第一條錯誤（沒有就是 nil）
local function stop(code, path, old, detail)
    S.loadProblem = { code = code, file = string.sub(path, #DIR + 1), old = old or nil,
        detail = detail and string.sub(detail, 1, 300) or nil }
    return nil
end

-- writer 開檔即截斷且沒有「不存在才建立」：開檔前一刻再探，載入期間才出現或換過的設定交給下一輪整組重讀。
-- 沒有收據時兩根都探；有收據就不讀舊根，過時的舊設定本來就可能一直在
local function configChanged(text)
    local changed
    local now = text and S.readText(S.CONFIG)
    if text then changed = now ~= text
    else changed = exists(S.CONFIG) ~= false or (exists(RECEIPT) ~= true and existsOld(S.CONFIG) ~= false) end
    if changed then
        print(M.LOG .. S.CONFIG .. " appeared while loading; will retry on next poll")
        stop("changed", S.CONFIG, nil, nil)
        -- 出現的不是我們的檔。原本是自己的殘檔（text）時，讀到別的內容才算換過，一時讀不到不算
        if text == nil or now ~= nil then clearPending() end
    end
    return changed
end

-- rebuild＝以前有設定、現在檔案不見了（不是第一次安裝）：建預設但要警告。resume＝接續上次寫到一半的重建
local function applyBoot(text, previous, rebuild, resume)
    local bootError
    local defaultText = M.jsonEncode(S.cfg, true) .. "\n"
    local whole = normalizeText(defaultText)
    local last = S.history[#S.history]
    if text == nil or (rebuild and text ~= whole) then
        if not resume and configChanged(text) then return false end
        if rebuild then
            print(M.LOG .. S.CONFIG .. " is missing; rebuilding defaults")
            S.pendingDropped = false
            if not resume and not writeVerified(PENDING, pendingMark(S.history) .. "\n") then
                bootError = "failed to write " .. PENDING
                clearPending()
            elseif configChanged(text) then return false end
        end
        interruptedDefault = nil
        local ok, readBack, reason
        if not bootError then ok, readBack, reason = writeVerified(S.CONFIG, defaultText) end
        if bootError then
            print(M.LOG .. bootError)
        elseif ok then
            text = readBack
            print(M.LOG .. "created default " .. S.CONFIG)
        else
            bootError = "failed to create default " .. S.CONFIG
            print(M.LOG .. bootError)
            local cur = readBack or S.readText(S.CONFIG)
            if (reason == "open" and text == nil) or (cur ~= nil and not isOwnOrPrefix(cur, whole)) then
                clearPending() -- 磁碟上沒有我們的殘檔
            elseif cur == nil then
                pendingRestore = { creating = true, expected = whole }
                interruptedDefault = pendingRestore
            else
                interruptedDefault = { fragment = cur }
                text = cur
            end
        end
    -- 開服途中拋錯再試：看過內容的殘檔必須逐字相同，未讀回的才比對預設檔前綴。
    elseif not rebuild and interruptedDefault and (text == interruptedDefault.fragment
        or (interruptedDefault.expected and isOwnOrPrefix(text, interruptedDefault.expected))) then
        bootError = "failed to create default " .. S.CONFIG
    end
    if not bootError then interruptedDefault = nil end
    local lost = rebuild and (last and last.revision or 0) or nil
    if bootError or not S.applyText(text, "boot", { previous = previous, rebuilt = lost }) then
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

-- 順序也是轉存順序：最後才讓管理員的 config 出現在新根。
local paths, backups = {}, {}
for i = 1, S.BACKUP_SLOTS do
    paths[i] = backupPath(i)
    backups[paths[i]] = true
end
paths[#paths + 1] = S.HISTORY
paths[#paths + 1] = S.STATE
paths[#paths + 1] = S.CONFIG

local function loadFiles(scripts)
    local files, fromOld, settled, unread = S.readGroup(DIR, paths, backups)
    if not files then
        local code, path, old = fromOld, settled, unread -- 失敗時的回傳值，見 readGroup
        return code and stop(code, path, old, nil)
    end
    local state = loadState(files[S.STATE])
    local history, start = loadHistory(files[S.HISTORY])
    if not state or not history then
        local path = state and S.HISTORY or S.STATE
        local _, err = M.jsonDecode(files[path])
        return stop("damaged", path, fromOld and fromOld[path], err)
    end
    local missing = not files[S.CONFIG]
    -- 有紀錄卻沒有設定檔：已搬完或從沒用過舊版才能重建預設；舊根還留著本 MOD 的檔，設定可能還沒搬過來
    if missing and #history > 0 and not settled and (fromOld or existsOld(S.CATALOG) ~= false
        or existsOld(S.STATUS) ~= false or existsOld(RECEIPT) ~= false) then
        print(M.LOG .. S.CONFIG .. " is missing and Lua/ still has files of this mod")
        return stop("missing", S.CONFIG, nil, nil)
    end
    local rebuild = missing and (#history > 0 or settled)
    if #history > 0 then
        if not files[S.STATE] then return stop("missing", S.STATE, nil, nil) end
        state.revision = math.max(state.revision, history[#history].revision)
    else
        -- 有收據、第一筆還沒進紀錄就中斷：從下一版接續，不覆寫它的備份槽
        local first = settled and state.revision == 1
        if state.revision > 0 and not first then return stop("missing", S.HISTORY, nil, nil) end
        for i = 1, S.BACKUP_SLOTS do
            if files[paths[i]] and not (first and i == 1 % S.BACKUP_SLOTS + 1) then return stop("missing", S.HISTORY, nil, nil) end
        end
    end
    local ctx = { zones = bootBase.zones, aliasOf = bootBase.aliasOf, scripts = scripts }
    local last, previous = history[#history], nil
    if start > 1 then
        print(M.LOG .. "history.json restarts at revision " .. history[start].revision .. "; older entries cannot be restored")
        -- 紀錄在新根而槽只剩舊根那份：分不出是哪一段寫的，不搬，原檔留在舊根
        for path in pairs(fromOld and not fromOld[S.HISTORY] and backups or {}) do
            if fromOld[path] then files[path], fromOld[path] = nil, nil end
        end
    end
    local whole, resume = normalizeText(M.jsonEncode(M.defaultConfig(), true) .. "\n"), false
    if isOwnOrPrefix(files[S.CONFIG], whole) then
        local mark = readPending()
        if mark == nil then
            print(M.LOG .. "cannot read " .. PENDING .. "; will retry on next poll")
            return stop("unreadable", PENDING, nil, nil)
        end
        resume = mark == pendingMark(history)
    end
    rebuild = rebuild or resume
    -- 備份還有多少用：2＝現在就能用、1＝合格式但要改過才能用、0＝缺了、壞了或就是預設。讀不到的可能是好的
    local function worth(path, cfg, good)
        return files[path] ~= whole and ((cfg or unread[path]) and 2 or good and 1) or 0
    end
    local nextPath, others = paths[(state.revision + 1) % S.BACKUP_SLOTS + 1], 0
    lost = {}
    for i, e in ipairs(history) do
        if i < start then
            lost[e] = true
        elseif e.slot and state.revision - e.revision < S.BACKUP_SLOTS then
            local path = paths[e.slot]
            local cfg, good = checkBackup(files[path], ctx)
            if path ~= nextPath and not unread[path] then others = math.max(others, worth(path, cfg, good)) end
            if not good then
                print(M.LOG .. "missing or damaged backup: " .. path)
                -- 兩根都有、要用的新根那份卻壞了，多半是上次搬到一半的殘檔：寫了收據就再也不讀舊根那份好的，先停下
                if files[path] and fromOld and not fromOld[path] and existsOld(path) ~= false then return stop("damaged", path, nil, nil) end
                lost[e] = true
            end
            if e == last and e.revision == state.revision then previous = cfg end
        end
    end
    -- 重建多記一版會蓋掉 nextPath。別份都代替不了它就是服主唯一的退路，先停下；看檔案本身，寫完讀回失敗的那版紀錄裡沒有槽號。
    -- 最後一版的備份還能用就不必擋：它是預設時不加修訂、蓋不到，不是預設時它就是退路。重建過又刪一次也不加修訂（S.applyText 的 unchanged）
    if rebuild and last and not last.rebuilt and not previous then
        local cfg, good = checkBackup(files[nextPath], ctx)
        if worth(nextPath, cfg, good) > others then
            print(M.LOG .. S.CONFIG .. " is missing and rebuilding it would overwrite " .. nextPath .. ", the only backup left")
            if unread[nextPath] then return stop("unreadable", nextPath, nil, "config.json is missing, and this is the only backup left") end
            return stop("missing", S.CONFIG, nil, (fromOld and fromOld[nextPath] and "Lua/" .. nextPath or string.sub(nextPath, #DIR + 1)) .. " is the only good backup left; copy it to config.json"
                .. (cfg and "" or " and correct the errors shown afterwards"))
        end
    end
    if fromOld then
        -- 不論在哪一根都要驗：上次轉存中斷留在新根的殘檔，不能被收據蓋章。兩根都沒有設定（首建失敗只留 state）由開服建預設。
        if files[S.CONFIG] then
            local raw, err = M.jsonDecode(files[S.CONFIG])
            local cfg, errors = M.validate(raw, ctx)
            if not cfg then
                print(M.LOG .. "check " .. (fromOld[S.CONFIG] and "Lua/" or M.STORAGE_ROOT) .. S.CONFIG .. " before migrating")
                return stop("damaged", S.CONFIG, fromOld[S.CONFIG], err or errors and errors[1])
            end
        end
        -- 要搬舊根設定時不能有待復原警告。0.5.2 每次開服都寫新根狀態，同名的舊根狀態已讀不到，只能看疊層這份。
        if fromOld[S.CONFIG] then
            local cur, old = exists(S.STATUS), existsOld(S.STATUS)
            local status = (cur or old) and M.jsonDecode(readFile(S.STATUS))
            if type(cur) ~= "boolean" or type(old) ~= "boolean" or getModStorage():exists(S.STATUS) ~= (cur or old)
                or ((cur or old) and (not record(status) or type(status.ok) ~= "boolean" or status.recoveryPending)) then
                print(M.LOG .. "unresolved config recovery; verify the original before migrating")
                return stop("damaged", S.STATUS, not cur, "a failed save may have left config.json incomplete; check it first")
            end
        end
        local copied, code, path = S.copyLegacy(DIR, paths, files, fromOld)
        if not copied then return stop(code, path, nil, nil) end
    end
    metadata[S.STATE], metadata[S.HISTORY], S.historyUnsaved = files[S.STATE], files[S.HISTORY], false
    return state, history, files[S.CONFIG], previous, rebuild, resume
end

function S.init()
    if S.base then return end
    S.nextPoll = getTimestampMs() + S.POLL_MS
    S.loadProblem = nil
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
    local state, history, text, previous, rebuild, resume = loadFiles(scripts)
    if not state then
        print(M.LOG .. "storage not verified; check config, state, history and backups before restarting; will retry on next poll")
        return
    end
    pendingRestore, rejectedText = nil, nil
    S.state, S.history = state, history
    S.info = { catalog = catalog, scripts = scripts, sourceOf = {}, isNew = markSeen(S.state, scripts, getTimestampMs()) }
    for full, s in pairs(catalog) do S.info.sourceOf[full] = s.source end
    S.cfg, S.fallback = M.defaultConfig(), true
    S.lastText = nil
    S.base = bootBase
    local ok, err = pcall(applyBoot, text, previous, rebuild, resume)
    if not ok or err == false then
        S.base = nil
        S.lastText = nil
        if ok then return end
        error(err, 0)
    end
    S.nextPoll = getTimestampMs() + S.POLL_MS
end

function S.poll()
    -- state 也沒寫成時不補：只有紀錄、沒有 state 的資料夾下次開服會被擋下
    if S.historyUnsaved and metadata[S.STATE] and not metadataMoved(S.HISTORY) and saveHistory() then S.pendingDropped = true end
    if S.pendingDropped then clearPending() end
    local text = S.readText(S.CONFIG)
    -- 讀不到（打不開或不見了）時設定照舊，只讓面板看得到。和 ok／errors 分開記：讀回同一份壞檔時，原本的拒收不能一起消失
    if (S.status.unreadable == true) ~= (text == nil) then
        S.status.unreadable = text == nil or nil
        S.saveStatus()
        notify(S.status.ok, "read", nil) -- 開著的面板要馬上看到；設定與錯誤都沒變，不重送
    end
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
    local accepted, errors, reason = S.applyText(text, "file", nil)
    if reason == "save" then return nil, errors end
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
