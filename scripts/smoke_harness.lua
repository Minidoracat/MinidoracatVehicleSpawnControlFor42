--[[
煙霧測試骨架：用假的 PZ 全域載入**真正的** MOD Lua，跑行為情境並斷言結果。

    lua scripts/smoke_harness.lua        （repo 根目錄執行；標準 Lua 5.x 即可）

為什麼需要（兩類 luac -p 抓不到的錯誤，皆為正式服實際事故）：
- 改函式簽章漏改呼叫點：語法完全合法，要等該路徑真的執行才炸
  （實例：hotspotKey 兩參數改三參數，刪除成功後的 log 聚合路徑必崩）
- 邏輯回歸：安全把關（範圍／阻隔／保護規則）被改壞時，「執行到並斷言」是唯一防線

限制（必須誠實面對）：這是標準 Lua，不是遊戲的 Kahlua。
- 標準 Lua 有 next/xpcall，Kahlua 沒有——本 harness **測不出**誤用，
  那由 scripts/verify_mod.py 的靜態掃描負責（發版前兩者都要跑）
- Kahlua 專屬行為（table.sort 遞迴深度、Java instance field 不暴露、rawget 呼叫形式、
  每個 table 都是 LinkedHashMap 的記憶體成本）只能靠反編譯查證與實機測試

寫情境的原則：
- 情境要「執行到會炸的路徑」——刪除後的收尾、跨 tick 的第二輪、聚合輸出，都是重災區
- 安全邊界要有**反面**斷言（範圍外／被阻隔／受保護的對象必須存活），不是只測 happy path
- 新防線寫完先「植入違規證明它會抓」再信任它——測不出來的測試等於沒有測試
]]

-- 家族佈局固定，直接填死最省事；scaffold 時由模板替換佔位符
local MEDIA = "MOD/MinidoracatVehicleSpawnControlFor42/Contents/mods/MinidoracatVehicleSpawnControlFor42/42/media/lua"
-- ===== 假的 PZ 全域（依 MOD 實際用到的 API 增補）=====
-- 起始時間要夠大：週期類邏輯常寫成 now - lastAt >= interval 而 lastAt 初值 0
local nowMs = 5000000
function getTimestampMs() return nowMs end
function isClient() return false end
function isServer() return true end
local TEXT = { IGUI_VehicleNameCarNormal = "Chevalier Nyala", IGUI_VehicleNameSmallCar = "Chevalier Dart" }
function getText(key) return TEXT[key] or key end

local handlers = {}
Events = setmetatable({}, {
    __index = function(_, name)
        return { Add = function(fn) handlers[name] = handlers[name] or {}; table.insert(handlers[name], fn) end }
    end,
})
local function fire(name, ...)
    for _, fn in ipairs(handlers[name] or {}) do fn(...) end
end

-- java 風格清單（size()/get(i)，0-based）
local function javaList(items)
    return { size = function() return #items end, get = function(_, i) return items[i + 1] end, _raw = items }
end

-- 假檔案系統：getFileWriter 只允許 ini/cfg/txt/log/json（LuaManager.java:1035），其他副檔名回 nil（家族 e2e.md 踩坑錄）
-- getFileReader／getFileWriter／cacheFileExists 只當下方假 ModStorage 的底層；測試暫時換掉它們來模擬讀寫失敗。
local FS = {}
function cacheFileExists(path) return FS[path] ~= nil end
function getMyDocumentFolder() return "X:/fixture" end
local ALLOWED = { ini = true, cfg = true, txt = true, log = true, json = true }
function getFileReader(path, _)
    local text = FS[path]
    if text == nil then return nil end
    local lines, i = {}, 0
    for line in string.gmatch(text .. "\n", "(.-)\r?\n") do lines[#lines + 1] = line end
    if string.sub(text, -1) == "\n" then lines[#lines] = nil end
    return {
        readLine = function() i = i + 1; return lines[i] end,
        skip = function(_, offset)
            local pos = 0
            while pos < offset and lines[i + 1] do
                i = i + 1
                pos = pos + #lines[i] + 1
            end
            return math.min(pos, #text)
        end,
        close = function() end,
    }
end
function getFileWriter(path, _, append)
    local ext = string.match(path, "%.(%w+)$")
    if not ALLOWED[ext or ""] then return nil end
    local buf = append and (FS[path] or "") or ""
    return { write = function(_, s) buf = buf .. s end, close = function() FS[path] = buf end }
end

-- 42.23 ModStorage：reader 逐檔回退到 Lua/，writer 開檔即截斷新根。宿主用 rawget 分辨實體檔，不用讀回推斷。
-- 預設是沒有舊根資料的新安裝；privateStorage(legacy) 換成帶舊根的一套，回傳的函式還原上一套。
local function privateStorage(legacy)
    local original, oldExists, oldStorage = FS, fileExists, getModStorage
    local current = setmetatable({}, { __index = legacy })
    FS = current
    local root = "mod_storage/minidoracatvehiclespawncontrolfor42/"
    fileExists = function(path)
        for prefix, files in pairs({ [root] = current, ["Lua/"] = legacy }) do
            local full = "X:/fixture/" .. prefix
            if string.sub(path, 1, #full) == full then return rawget(files, string.sub(path, #full + 1)) ~= nil end
        end
        error("unexpected path " .. path)
    end
    local storage = {
        reader = function(_, path) return getFileReader(path, false) end,
        writer = function(_, path)
            local w = getFileWriter(path, true, false)
            if w then current[path] = "" end
            return w
        end,
        exists = function(_, path) return cacheFileExists(path) end,
    }
    getModStorage = function() return storage end
    return function()
        getModStorage, fileExists, FS = oldStorage, oldExists, original
    end
end
privateStorage({})

-- 假車輛 script：來源由 getLoadedScriptBodies（modId、body 交錯）決定
local SCRIPTS = {}
local function addScript(full, modId, model, skins, overrider, wheels)
    local bodies = { modId, "body" }
    if overrider then bodies[3] = overrider; bodies[4] = "body2" end
    SCRIPTS[#SCRIPTS + 1] = {
        getFullName = function() return full end,
        getName = function() return string.match(full, "%.(.+)$") end,
        getCarModelName = function() return model end,
        getSkinCount = function() return skins end,
        getWheelCount = function() return wheels or 4 end,
        getLoadedScriptBodies = function() return javaList(bodies) end,
    }
end
addScript("Base.CarNormal", "pz-vanilla", "CarNormal", 3)
addScript("Base.SmallCar", "pz-vanilla", "SmallCar", 2, "SomeRetexture")
addScript("Base.VanAmbulance", "pz-vanilla", nil, 1)
addScript("MilPack.M35", "MilPack", nil, 1)
addScript("Base.PickUpTruck", "pz-vanilla", nil, 1)
addScript("Base.CarNormalBurnt", "pz-vanilla", nil, 1, nil, 0)
-- 3D 預覽的代理車種也是已註冊的車種（MOD 腳本 MinidoracatVehicleSpawnControl_PreviewVehicles.txt），目錄不得列出。
-- 01 是開機時的燒毀車外殼（零輪）；02 模擬單人預覽過、被載入成一般車的代理（有輪）
addScript("MVSCPreview.PreviewBurnt01", "MinidoracatVehicleSpawnControlFor42", nil, 0, nil, 0)
addScript("MVSCPreview.PreviewBurnt02", "MinidoracatVehicleSpawnControlFor42", nil, 1, nil, 4)
-- getVehicle 也接受不帶模組的短名（MOD 常這樣寫進區域表，E2E core-mp 實見 "SemiTruck"）
local function getVehicle(_, name)
    for _, sc in ipairs(SCRIPTS) do
        local full = sc.getFullName()
        if full == name or string.match(full, "%.(.+)$") == name then return sc end
    end
    return nil
end
ScriptManager = { instance = { getAllVehicleScripts = function() return javaList(SCRIPTS) end, getVehicle = getVehicle } }
function getModInfoByID(id)
    if id == "MilPack" then return { getName = function() return "Military Pack" end } end
    return nil
end

-- 假網路：ServerNet 以 sendServerCommand 回覆，送到本機玩家就交給 Client（模擬 MP）
local ME = { getUsername = function() return "admin1" end }
local admin, manip = true, true
ME.getRole = function() return { hasCapability = function(_, cap)
    return admin and (cap == "SandboxOptions" or (cap == "ManipulateVehicle" and manip)) end } end
Capability = { SandboxOptions = "SandboxOptions", ManipulateVehicle = "ManipulateVehicle" }
function getPlayer() return ME end
-- 真引擎：開服套用（OnInitGlobalModData）時 udpEngine 還沒建立，getOnlinePlayers 會 NPE（GameServer.java:3585）
local serverStarted = false
function getOnlinePlayers()
    if not serverStarted then error("NullPointerException: GameServer.udpEngine is null") end
    return javaList({ ME })
end
local sent = {}
local function deepcopy(v)
    if type(v) ~= "table" then return v end
    local o = {}
    for k, x in pairs(v) do o[k] = deepcopy(x) end
    return o
end
function sendServerCommand(player, module, cmd, args)
    sent[#sent + 1] = cmd
    if player == ME and MinidoracatVehicleSpawnControl.Client then
        MinidoracatVehicleSpawnControl.Client.onServerCommand(module, cmd, deepcopy(args)) -- 網路序列化＝複製
    end
end
function sendClientCommand() error("client uses direct path when not isClient()") end

local resets = 0
VehicleType = { Reset = function() resets = resets + 1 end }

local function freshDistribution()
    local business = { vehicles = { ["Base.SmallCar"] = { index = -1, spawnChance = 10 } }, spawnRate = 8 }
    VehicleZoneDistribution = {
        parkingstall = { vehicles = {
            ["Base.CarNormal"] = { index = -1, spawnChance = 20 },
            ["Base.SmallCar"] = { index = -1, spawnChance = 15 },
            ["MilPack.M35"] = { index = -1, spawnChance = 2 },
            -- 查不到的車名：寫錯（'67 Impala 的 MOD 實見）、前後多了空白
            ["Base.67chevyImpala"] = { index = -1, spawnChance = 2 },
            ["Base.SmallCar "] = { index = -1, spawnChance = 4 },
        } },
        police = { vehicles = { ["Base.CarNormal"] = { index = 1, spawnChance = 5 }, PickUpTruck = { index = -1, spawnChance = 3 } }, specialCar = true, spawnRate = 50 },
        business = business,
        business2 = business,
        -- 和原版 42.21 一樣不是特殊區（原版 VehicleZoneDefinition.lua 的 luxuryDealership 沒有 specialCar）
        luxuryDealership = { vehicles = { ["Base.CarNormal"] = { index = -1, spawnChance = 1 } } },
    }
end
freshDistribution()

-- ===== 載入受測程式碼 =====
local loaded = {}
function require(name)
    if loaded[name] then return true end
    loaded[name] = true
    for _, dir in ipairs({ "shared", "server", "client" }) do
        local chunk = loadfile(MEDIA .. "/" .. dir .. "/" .. name .. ".lua")
        if chunk then chunk() return true end
    end
    error("require 找不到: " .. name)
end
require "MinidoracatVehicleSpawnControl/MVSC_Json"
require "MinidoracatVehicleSpawnControl/MVSC_Core"
require "MinidoracatVehicleSpawnControl/MVSC_Server"
require "MinidoracatVehicleSpawnControl/MVSC_ServerNet"
require "MinidoracatVehicleSpawnControl/MVSC_Client"
local M = MinidoracatVehicleSpawnControl
local S = M.Server
local DIR = "MinidoracatVehicleSpawnControl/"

-- ===== 測試工具 =====
local failures = 0
local function check(ok, label)
    if ok then print("  PASS  " .. label)
    else failures = failures + 1; print("  FAIL  " .. label) end
end
local function readJson(path) return FS[path] and M.jsonDecode(FS[path]) end
local function writeConfig(cfg) FS[DIR .. "config.json"] = M.jsonEncode(cfg, true) end
local function advance(ms) nowMs = nowMs + ms; fire("OnTick") end
local function live(zone) return VehicleZoneDistribution[zone].vehicles end
-- 不變式：生效的表裡絕不能有 <= 0 或 NaN 的權重（全 0 會變 NaN 並固定選最後一台）
local function noBadWeights()
    for _, def in pairs(VehicleZoneDistribution) do
        for _, v in pairs(def.vehicles) do
            if not (v.spawnChance > 0) then return false end
        end
    end
    return true
end

-- ===== 情境 =====
print("情境一：首次開服建立預設設定，原始分布不變")
fire("OnInitGlobalModData", true)
serverStarted = true
check(S.nextPoll ~= nil, "開服流程完整跑完（輪詢已排程）")
check(FS[DIR .. "config.json"] ~= nil, "建立 config.json")
check(resets == 1, "套用後呼叫一次 VehicleType.Reset")
check(live("parkingstall")["Base.CarNormal"].spawnChance == 20 and live("parkingstall")["MilPack.M35"].spawnChance == 2, "預設設定不改權重")
local cat = readJson(DIR .. "catalog.json")
check(cat and cat.vehicles["MilPack.M35"].source == "MilPack" and cat.vehicles["MilPack.M35"].sourceName == "Military Pack", "MOD 車依 script 載入紀錄分類")
check(cat.vehicles["Base.SmallCar"].source == "pz-vanilla" and cat.vehicles["Base.SmallCar"].overriddenBy[1] == "SomeRetexture", "被覆寫的原版車仍算原版，並列出覆寫者")
check(cat.vehicles["Base.CarNormal"].name == "Chevalier Nyala" and cat.vehicles["Base.VanAmbulance"].name == "Base.VanAmbulance", "顯示名稱走 IGUI_VehicleName，缺翻譯退回 script 名")
check(cat.zones.business and cat.zones.business.aliases[1] == "business2" and cat.zones.business2 == nil, "別名區域只列一次並記在 aliases")
check(math.abs(cat.zones.parkingstall.vehicles["Base.CarNormal"].percent - 54.1) < 0.01, "目錄顯示正規化後的占比")
check(cat.vehicles["MVSCPreview.PreviewBurnt01"] == nil, "3D 預覽的代理車種不進車輛目錄")
check(live("parkingstall")["Base.67chevyImpala"] == nil and live("parkingstall")["Base.SmallCar "] == nil
    and cat.zones.parkingstall.original["Base.67chevyImpala"] == nil, "區域表裡查不到的車名（寫錯、前後多空白）不留在生效表與目錄")
check(VehicleZoneDistribution.luxurydealership == VehicleZoneDistribution.luxuryDealership and cat.zones.luxuryDealership.aliases[1] == "luxurydealership"
    and cat.zones.luxurydealership == nil, "有大寫的區域補上指向同一張表的小寫名稱（引擎只用小寫查），目錄仍以原樣鍵列出")
local st = readJson(DIR .. "status.json")
check(st.ok == true and st.revision == 1 and #st.newVehicles == 0, "首次安裝時現有車輛都不算新偵測")
advance(61000)
check(resets == 1 and readJson(DIR .. "status.json").revision == 1, "開服後第一次輪詢不會把自己寫的檔當成外部修改（readLine 會吃掉結尾換行）")

print("情境二：外部修改設定檔，60 秒內輪詢套用")
writeConfig({ schema = 1, sources = { MilPack = { multiplier = 0.5 } }, vehicles = { ["Base.SmallCar"] = { enabled = false }, ["Base.PickUpTruck"] = { enabled = false } },
    zones = { parkingstall = { spawnRate = 30, weights = { ["Base.CarNormal"] = 40, ["Base.VanAmbulance"] = 4 }, skins = { ["Base.CarNormal"] = 2 } },
        business = { chanceToSpawnBurnt = 10 }, luxuryDealership = { chanceToSpawnKey = 100 } } })
advance(30000)
check(resets == 1, "未到輪詢時間不套用")
advance(31000)
check(resets == 2, "輪詢到變更後再 Reset 一次")
local p = live("parkingstall")
check(p["Base.CarNormal"].spawnChance == 40 and p["Base.CarNormal"].index == 2, "區域權重與指定塗裝生效")
check(p["Base.VanAmbulance"] and p["Base.VanAmbulance"].spawnChance == 4, "可以把車加進原本沒有它的區域")
check(p["MilPack.M35"].spawnChance == 1, "來源倍率套用在 MOD 車")
check(p["Base.SmallCar"] == nil and next(live("business")) == nil, "停用的車從所有區域移除（business 因此變空）")
check(VehicleZoneDistribution.parkingstall.spawnRate == 30 and VehicleZoneDistribution.business2.chanceToSpawnBurnt == 10, "區域參數生效，別名共用同一張表")
check(VehicleZoneDistribution.business.chanceToSpawnSpecial == 0 and VehicleZoneDistribution.business.chanceToSpawnBurnt == 10,
    "清單空的區不再改抽特殊車；管理員明確設定的參數照用")
check(noBadWeights(), "生效表沒有 <= 0 的權重")
check(live("police").PickUpTruck == nil and live("police")["Base.PickUpTruck"] == nil, "區域表裡的短名也會被停用（快照時轉成完整名稱）")
check(VehicleZoneDistribution.luxuryDealership.chanceToSpawnKey == 100, "大小寫混用的原版區域鍵照原樣接受")
check(readJson(DIR .. "status.json").revision == 2 and FS[DIR .. "backups/config-3.json"] ~= nil, "修訂號遞增並備份被接受的設定")

print("情境三：內容沒變不重套")
advance(61000)
check(resets == 2, "設定檔未變時不 Reset")

print("情境四：JSON 語法錯誤保留舊設定並指出行號")
FS[DIR .. "config.json"] = '{\n  "zones": {\n    "parkingstall": { "spawnRate": 5, }\n  }\n}'
advance(61000)
st = readJson(DIR .. "status.json")
check(resets == 2 and VehicleZoneDistribution.parkingstall.spawnRate == 30, "語法錯誤不套用")
check(st.ok == false and string.find(st.errors[1], "^line 3:") ~= nil, "錯誤訊息帶行號：" .. tostring(st.errors[1]))

print("情境五：值錯誤全部列出且不套用")
writeConfig({ newVehicles = "maybe", zones = { Parkingstall = {}, luxurydealership = {}, business2 = {}, parkingstall = { spawnRate = 150, weights = { ["Base.CarNormal"] = -1 } } } })
advance(61000)
st = readJson(DIR .. "status.json")
local all = table.concat(st.errors, "\n")
check(resets == 2 and #st.errors == 6, "六個錯誤都回報且未套用（" .. #st.errors .. "）")
check(string.find(all, 'use "parkingstall"', 1, true) and string.find(all, 'configure "luxuryDealership" instead', 1, true) and string.find(all, 'configure "business" instead', 1, true)
    and string.find(all, "zones.parkingstall.weights.Base.CarNormal", 1, true), "錯誤指出路徑與改法")

print("情境六：整區所有車權重設 0 → 清單為空，不留 0 權重")
writeConfig({ zones = { police = { weights = { ["Base.CarNormal"] = 0, ["Base.PickUpTruck"] = 0 } } } })
advance(61000)
check(resets == 3 and next(live("police")) == nil, "police 清單為空")
check(VehicleZoneDistribution.police.specialCar == false and VehicleZoneDistribution.police.chanceToSpawnSpecial == 0
    and VehicleZoneDistribution.police.chanceToSpawnBurnt == 0, "清空的特殊區不當特殊區、不改抽特殊車與燒毀車（別的區不會抽到空清單，整區一台都不生）")
check(noBadWeights(), "生效表沒有 <= 0 的權重")
check(live("parkingstall")["Base.SmallCar"] ~= nil and VehicleZoneDistribution.parkingstall.spawnRate == nil, "每次都從原始分布重算（上一份設定的停用與參數不殘留）")

print("情境七：重開服後新偵測的 MOD 車依 newVehicles 政策")
addScript("MilPack.Scout", "MilPack", nil, 1)
freshDistribution()
VehicleZoneDistribution.parkingstall.vehicles["MilPack.Scout"] = { index = -1, spawnChance = 3 }
writeConfig({ newVehicles = "disable" })
S.base = nil
fire("OnInitGlobalModData", false)
st = readJson(DIR .. "status.json")
check(st.newVehicles[1] == "MilPack.Scout" and #st.newVehicles == 1, "重開服後只標出新出現的車")
check(live("parkingstall")["MilPack.Scout"] == nil and live("parkingstall")["MilPack.M35"] ~= nil, "disable 政策只擋新車")
check(readJson(DIR .. "catalog.json").vehicles["MilPack.Scout"].enabled == false, "目錄標示新車為停用")
writeConfig({ newVehicles = "disable", vehicles = { ["MilPack.Scout"] = { enabled = true } } })
advance(61000)
check(live("parkingstall")["MilPack.Scout"] ~= nil, "明確啟用後生效")

print("情境八：開服時設定檔損壞仍以原始分布啟動")
freshDistribution()
FS[DIR .. "config.json"] = "{ broken"
S.base = nil
local before = resets
fire("OnInitGlobalModData", false)
check(resets == before + 1 and live("parkingstall")["Base.CarNormal"].spawnChance == 20, "用原始分布啟動並 Reset")
check(readJson(DIR .. "status.json").ok == false and readJson(DIR .. "catalog.json") ~= nil, "狀態回報錯誤，目錄仍產生")

print("情境八之二：config.json 開頭有 BOM（記事本、PowerShell 5.1 會寫）開服與輪詢照常套用")
-- Kahlua 的字串是 UTF-16，BOM 讀進來是一個字元 U+FEFF：以 "\1" 開頭的文字假裝第一個字元是它
local realByte = string.byte
local function asKahlua(fn)
    string.byte = function(str, i, ...)
        if (i == nil or i == 1) and realByte(str, 1) == 1 then return 65279 end
        return realByte(str, i, ...)
    end
    local ok, err = pcall(fn)
    string.byte = realByte
    -- 模擬結束後，磁碟也要換回 PUC Lua 看得懂的 UTF-8，否則下一次開服看到的備份開頭是控制字元。
    for path, text in pairs(FS) do
        if realByte(text, 1) == 1 then FS[path] = "\239\187\191" .. string.sub(text, 2) end
    end
    if not ok then error(err, 0) end
end
for _, bom in ipairs({ { "\239\187\191", "UTF-8 三位元組", function(fn) fn() end }, { "\1", "Kahlua 的 U+FEFF", asKahlua } }) do
    local prefix, label, run = bom[1], bom[2], bom[3]
    freshDistribution()
    FS[DIR .. "config.json"] = prefix .. M.jsonEncode({ zones = { parkingstall = { spawnRate = 30 } } }, true)
    S.base = nil
    run(function() fire("OnInitGlobalModData", false) end)
    check(readJson(DIR .. "status.json").ok == true and VehicleZoneDistribution.parkingstall.spawnRate == 30, label .. "：開服套用，不退回原始分布")
    FS[DIR .. "config.json"] = prefix .. M.jsonEncode({ zones = { parkingstall = { spawnRate = 40 } } }, true)
    run(function() advance(61000) end)
    check(readJson(DIR .. "status.json").ok == true and VehicleZoneDistribution.parkingstall.spawnRate == 40, label .. "：輪詢套用")
end

print("情境八之三：寫檔失敗、靜默截斷、換行讀回、例外復原與備份／副檔風險")
do
    local snapFS, snapDist = {}, VehicleZoneDistribution
    for k, v in pairs(FS) do snapFS[k] = v end
    local snapS = { base = S.base, cfg = S.cfg, state = S.state, history = S.history, status = S.status,
        info = S.info, lastText = S.lastText, nextPoll = S.nextPoll, notify = S.notify }
    local snapResets, snapNow, snapAdmin = resets, nowMs, admin
    local realWriter, realReader, realBuild, realReset, realPrint = getFileWriter, getFileReader, M.build, VehicleType.Reset, print

    local function rateJson(r, tail)
        return M.jsonEncode({ schema = 1, zones = { parkingstall = { spawnRate = r } } }, true) .. (tail or "\n")
    end
    local function panelApply(text) return S.applyText(text, "panel", { write = true, user = "admin1" }) end
    local function hasWarn(sub)
        for _, w in ipairs((S.status and S.status.warnings) or {}) do
            if string.find(w, sub, 1, true) then return true end
        end
        return false
    end
    local function withWriter(fn, body)
        getFileWriter = fn
        local ok, r1, r2, r3 = pcall(body)
        getFileWriter = realWriter
        if not ok then error(r1, 0) end
        return r1, r2, r3
    end
    local function withReader(fn, body)
        getFileReader = fn
        local ok, r1, r2, r3 = pcall(body)
        getFileReader = realReader
        if not ok then error(r1, 0) end
        return r1, r2, r3
    end
    local function truncWriter(match, stub)
        return function(p, c, a)
            if match(p) then return { write = function() end, close = function() FS[p] = stub end } end
            return realWriter(p, c, a)
        end
    end
    local function reboot() freshDistribution(); S.base, S.pendingDropped = nil, false; fire("OnInitGlobalModData", false) end
    local function bootFresh(cfgText, writer)
        getFileWriter, getFileReader, M.build, VehicleType.Reset, S.notify, admin = realWriter, realReader, realBuild, realReset, snapS.notify, true
        for k in pairs(FS) do FS[k] = nil end
        if cfgText ~= nil then FS[S.CONFIG] = cfgText end
        withWriter(writer or realWriter, reboot)
    end
    local cfgWrites = 0
    local function countCfgWriter(p, c, a)
        if p == S.CONFIG then cfgWrites = cfgWrites + 1 end
        return realWriter(p, c, a)
    end

    -- 1. 拒寫（panel／restore／全域 nil）回 'save' 並保留現況；驗證／語法錯誤不帶 'save'
    bootFresh(rateJson(25))
    local rev0, resets0, hist0, disk0, notifiedOk = S.state.revision, resets, #S.history, FS[S.CONFIG], false
    S.notify = function(ok) if ok then notifiedOk = true end end
    local ok1, errs1, kind1 = withWriter(function() return nil end, function() return panelApply(rateJson(60)) end)
    local okNil, errsNil, kindNil = withWriter(nil, function() return panelApply(rateJson(60)) end)
    S.notify = snapS.notify
    advance(61000)
    check(ok1 == false and #errs1 >= 1 and kind1 == "save" and okNil == false and #errsNil >= 1 and kindNil == "save",
        "panel 拒寫（回 nil／全域 nil）回傳 false, errors, 'save'")
    check(not notifiedOk and S.state.revision == rev0 and resets == resets0 and #S.history == hist0
        and S.cfg.zones.parkingstall.params.spawnRate == 25 and VehicleZoneDistribution.parkingstall.spawnRate == 25
        and FS[S.CONFIG] == disk0 and S.status.ok == true,
        "panel 拒寫不改 cfg/live/revision/history/status 與原檔，輪詢不重套")

    panelApply(rateJson(35))
    local revR, diskR = S.state.revision, FS[S.CONFIG]
    local ok3, errs3, kind3 = withWriter(function() return nil end, function()
        return S.applyText(S.readBackup(S.history[1].slot), "restore", { write = true, user = "admin1" })
    end)
    local okBad, _, kindBad = panelApply(rateJson(999))
    local okSyn, _, kindSyn = panelApply("{ broken")
    check(ok3 == false and #errs3 >= 1 and kind3 == "save" and S.state.revision == revR
        and VehicleZoneDistribution.parkingstall.spawnRate == 35 and FS[S.CONFIG] == diskR,
        "restore 拒寫回 'save' 且保留現有設定與原檔")
    check(okBad == false and kindBad == nil and okSyn == false and kindSyn == nil,
        "反例：驗證與語法錯誤不帶第 3 參數 'save'")

    -- 2. PrintWriter 靜默截斷、無法回寫、外部原子換檔、讀回失敗、還原前換檔與寫入前競態
    local revT, resetsT, shortLen = S.state.revision, resets, #FS[S.CONFIG]
    local longText = M.jsonEncode({ schema = 1,
        vehicles = { ["Base.CarNormal"] = { multiplier = 1.5 }, ["Base.SmallCar"] = { multiplier = 0.5 }, ["MilPack.M35"] = { enabled = false } },
        zones = { parkingstall = { spawnRate = 70, chanceToSpawnKey = 80 } } }, true) .. "\n"
    local longPrefix = string.sub(longText, 1, 14)
    local okT, _, kindT = withWriter(function(p, c, a)
        if p ~= S.CONFIG then return realWriter(p, c, a) end
        local buf = ""
        return { write = function(_, s) buf = buf .. s end,
            close = function() FS[p] = #buf > shortLen + 20 and string.sub(buf, 1, 12) or buf end }
    end, function() return panelApply(longText) end)
    local rec = M.jsonDecode(FS[S.CONFIG] or "")
    advance(61000)
    check(okT == false and kindT == "save" and S.state.revision == revT and resets == resetsT
        and VehicleZoneDistribution.parkingstall.spawnRate == 35 and rec and rec.zones.parkingstall.spawnRate == 35,
        "靜默截斷回 'save'、自動保全上個有效 config.json，輪詢不重套")
    do
        local crlfText = string.gsub(longText, "\n", "\r\n")
        local okCrlf, _, kindCrlf = withWriter(function(p, c, a)
            if p ~= S.CONFIG then return realWriter(p, c, a) end
            local buf = ""
            return { write = function(_, s) buf = buf .. s end,
                close = function() FS[p] = #buf > shortLen + 20 and string.sub(buf, 1, 15) or buf end }
        end, function() return panelApply(crlfText) end)
        local recCrlf = M.jsonDecode(FS[S.CONFIG] or "")
        check(okCrlf == false and kindCrlf == "save" and recCrlf and recCrlf.zones.parkingstall.spawnRate == 35,
            "CRLF 靜默截斷正規化換行後正確辨識為前綴並復原原檔")
    end
    for _, stub in ipairs({ { longPrefix, "半截前綴" }, { "", "截成空檔" } }) do
        local okF, _, kindF = withWriter(truncWriter(function(p) return p == S.CONFIG end, stub[1]), function() return panelApply(longText) end)
        advance(61000)
        check(okF == false and kindF == "save" and resets == resetsT and S.state.revision == revT
            and VehicleZoneDistribution.parkingstall.spawnRate == 35 and S.status.ok == true,
            "無法回寫（" .. stub[2] .. "）：回 'save'，輪詢不把截斷檔當新設定")
    end
    do
        local function recoveryWarnings()
            local n = 0
            for _, w in ipairs(readJson(S.STATUS).warnings) do
                if string.find(w, S.CONFIG, 1, true) then n = n + 1 end
            end
            return n
        end
        check(recoveryWarnings() == 1, "寫入與回復都失敗時狀態檔應提醒重啟前核對設定，重試不重複警告")
        local failedAgain = withWriter(truncWriter(function(p) return p == S.CONFIG end, ""),
            function() return panelApply(longText) end)
        advance(61000)
        check(not failedAgain and FS[S.CONFIG] == "" and recoveryWarnings() == 1,
            "連續兩次截成空檔，不能把第二次的空檔當成復原成功")
        local cutOnce = false
        local retry = withWriter(function(p, c, a)
            if p ~= S.CONFIG or cutOnce then return realWriter(p, c, a) end
            cutOnce = true
            return { write = function() end, close = function() FS[p] = longPrefix end }
        end, function() return panelApply(longText) end)
        local recovered = readJson(S.CONFIG)
        check(not retry and recovered and recovered.zones.parkingstall.spawnRate == 35 and recoveryWarnings() == 0,
            "重試仍失敗但復原時已可寫，應回到第一次寫入前的完整設定而非空檔")
        check(panelApply(rateJson(46)) and recoveryWarnings() == 0, "設定成功重寫後移除回復失敗警告")
    end
    do
        -- 寫入截斷後回寫原檔的 close() 期間外部原子換入有效完整 JSON：不覆蓋也不吞進 lastText
        bootFresh(rateJson(35))
        local extRestore = rateJson(64)
        local calls = 0
        local okRF, _, kindRF = withWriter(function(p, c, a)
            if p ~= S.CONFIG then return realWriter(p, c, a) end
            calls = calls + 1
            local n = calls
            return { write = function() end, close = function() FS[p] = n == 1 and longPrefix or extRestore end }
        end, function() return panelApply(longText) end)
        local revRF = S.state.revision
        check(okRF == false and kindRF == "save" and calls == 2 and FS[S.CONFIG] == extRestore
            and VehicleZoneDistribution.parkingstall.spawnRate == 35,
            "退回失敗時外部換入有效 JSON：保留外部檔且當下未誤套")
        advance(61000)
        check(S.state.revision == revRF + 1 and VehicleZoneDistribution.parkingstall.spawnRate == 64 and S.status.ok == true,
            "退回失敗遇外部有效 JSON 不吞進 lastText，下輪 S.poll() 正常讀取套用")

        -- writer.close 時外部原子換入另一份有效完整 JSON（涵蓋 '{}' 與完整設定）：禁止回寫且不吞進 lastText
        for _, ext in ipairs({ { "{}", nil, "合法短 JSON {}" }, { rateJson(66), 66, "另一份完整設定" } }) do
            bootFresh(rateJson(35))
            local revW = S.state.revision
            cfgWrites = 0
            local okExt, _, kindExt = withWriter(function(p, c, a)
                if p ~= S.CONFIG then return realWriter(p, c, a) end
                cfgWrites = cfgWrites + 1
                return { write = function() end, close = function() FS[p] = ext[1] end }
            end, function() return panelApply(longText) end)
            check(okExt == false and kindExt == "save" and cfgWrites == 1 and FS[S.CONFIG] == ext[1]
                and S.state.revision == revW and VehicleZoneDistribution.parkingstall.spawnRate == 35,
                "writer.close 時外部換入" .. ext[3] .. "：禁止回寫，外部內容保留")
            advance(61000)
            check(S.state.revision == revW + 1 and VehicleZoneDistribution.parkingstall.spawnRate == ext[2] and S.status.ok == true,
                "writer.close 時外部換入" .. ext[3] .. "：不吞進 lastText，下輪 S.poll() 正常套用")
        end

        -- 寫完讀回失敗（nil）：絕不因 nil 猜測回寫，恢復可讀後下輪輪詢套用外部檔
        bootFresh(rateJson(35))
        local revNil, extNil, sawWrite = S.state.revision, rateJson(63), false
        cfgWrites = 0
        local okNilRead, _, kindNilRead = withReader(function(p, create)
            if p == S.CONFIG and sawWrite then return nil end
            return realReader(p, create)
        end, function()
            return withWriter(function(p, c, a)
                if p ~= S.CONFIG then return realWriter(p, c, a) end
                cfgWrites = cfgWrites + 1
                return { write = function() end, close = function() sawWrite = true; FS[p] = extNil end }
            end, function() return panelApply(longText) end)
        end)
        check(okNilRead == false and kindNilRead == "save" and cfgWrites == 1 and FS[S.CONFIG] == extNil
            and S.state.revision == revNil and VehicleZoneDistribution.parkingstall.spawnRate == 35,
            "寫後讀回 nil：不猜測回寫、不覆蓋磁碟")
        advance(61000)
        check(S.state.revision == revNil + 1 and VehicleZoneDistribution.parkingstall.spawnRate == 63,
            "寫後讀回 nil 恢復可讀後，下輪 S.poll() 正常讀取外部新檔")

        local function applyWithoutReadback(writer)
            local tried = false
            return withReader(function(p, create)
                if p == S.CONFIG and tried then return nil end
                return realReader(p, create)
            end, function()
                return withWriter(function(p, c, a)
                    if p ~= S.CONFIG then return realWriter(p, c, a) end
                    tried = true
                    return writer(p, c, a)
                end, function() return panelApply(rateJson(70)) end)
            end)
        end
        do
            bootFresh(rateJson(35))
            local old = S.state.revision
            local ok, _, reason = applyWithoutReadback(function() return nil end)
            FS[S.CONFIG] = rateJson(70)
            advance(61000)
            check(not ok and reason == "save" and S.state.revision == old + 1
                and VehicleZoneDistribution.parkingstall.spawnRate == 70 and FS[S.CONFIG] == rateJson(70),
                "從未取得 writer：服主隨後換入同一份備份也不得回滾")
        end

        local function retryBeforePoll()
            bootFresh(rateJson(35))
            local old = S.state.revision
            local first = applyWithoutReadback(realWriter)
            FS[S.CONFIG] = rateJson(35)
            local retry = panelApply(rateJson(70))
            advance(61000)
            check(not first and retry and S.state.revision == old + 1 and FS[S.CONFIG] == rateJson(70)
                and VehicleZoneDistribution.parkingstall.spawnRate == 70,
                "成功重試相同內容後，不得在下次輪詢回滾已核准的設定")
        end
        retryBeforePoll()

        do
            -- 只有開服建不了預設檔（S.lastText == nil 且無檔）才會用生效設定復原；刪掉使用中的檔另有拒寫斷言
            bootFresh(nil, function() return nil end)
            local old, n = S.state.revision, #S.history
            S.status.warnings = {}
            local ok = applyWithoutReadback(realWriter)
            check(hasWarn(S.CONFIG) and #readJson(S.STATUS).warnings == 1,
                "設定無法讀回時，輪詢核對前狀態檔已記錄待復原警告")
            withReader(function(p, create)
                if p == S.CONFIG and FS[p] ~= rateJson(70) then return nil end
                return realReader(p, create)
            end, S.poll)
            advance(61000)
            check(not ok and S.state.revision == old and #S.history == n and S.lastText == S.readText(S.CONFIG)
                and M.jsonDecode(S.lastText).zones.parkingstall == nil,
                "缺檔時用生效設定復原，即使回寫後再度讀不到，也不能把自己的復原當成新修訂")
            check(not hasWarn(S.CONFIG) and #readJson(S.STATUS).warnings == 0,
                "延後核對確認已復原後，清除狀態檔的待復原警告")
        end
        do
            bootFresh(rateJson(35))
            S.status.warnings[1] = "untouched"
            applyWithoutReadback(realWriter)
            FS[S.CONFIG] = rateJson(35)
            advance(61000)
            local warnings = readJson(S.STATUS).warnings
            check(#warnings == 1 and warnings[1] == "untouched",
                "核對時服主已恢復原檔：清掉待復原提示而不動其他警告")
        end

        local cut = truncWriter(function() return true end, rateJson(70):sub(1, 17))
        for _, partial in ipairs({ false, true }) do
            bootFresh(rateJson(35))
            local old = S.state.revision
            local ok, _, reason = applyWithoutReadback(partial and cut or realWriter)
            advance(61000)
            advance(61000)
            check(not ok and reason == "save" and S.state.revision == old
                and VehicleZoneDistribution.parkingstall.spawnRate == 35 and S.readText(S.CONFIG) == rateJson(35, ""),
                "讀回與復原都暫時讀不到，恢復後不能把失敗的" .. (partial and "截斷檔" or "完整寫入") .. "當成外部設定")
        end

        -- 還原前換檔：寫入截斷後、進入還原前再讀確認之間被外部換成有效 JSON，放棄回寫並由下輪輪詢讀取
        bootFresh(rateJson(35))
        local revSwap, extSwap, wroteTrunc, postReads = S.state.revision, rateJson(67), false, 0
        cfgWrites = 0
        local okSwap, _, kindSwap = withReader(function(p, create)
            local r = realReader(p, create)
            if p == S.CONFIG and wroteTrunc then
                postReads = postReads + 1
                if postReads == 1 then FS[S.CONFIG] = extSwap end -- writeVerified 讀到截斷前綴後，外部立刻換檔
            end
            return r
        end, function()
            return withWriter(function(p, c, a)
                if p ~= S.CONFIG then return realWriter(p, c, a) end
                cfgWrites = cfgWrites + 1
                return { write = function() end, close = function() wroteTrunc = true; FS[p] = longPrefix end }
            end, function() return panelApply(longText) end)
        end)
        check(okSwap == false and kindSwap == "save" and postReads >= 2 and cfgWrites == 1 and FS[S.CONFIG] == extSwap
            and S.state.revision == revSwap and VehicleZoneDistribution.parkingstall.spawnRate == 35,
            "還原前換檔（寫入截斷）：再讀確認攔下回寫、保留外部檔")
        advance(61000)
        check(S.state.revision == revSwap + 1 and VehicleZoneDistribution.parkingstall.spawnRate == 67,
            "還原前換檔不吞進 lastText，下輪 S.poll() 正常套用")

        -- 寫入前競態：prevDisk 與 S.lastText 不符（兩次讀檔間外部改變）拒寫回 'conflict'
        bootFresh(rateJson(35))
        local revRace, extRace = S.state.revision, rateJson(68)
        FS[S.CONFIG] = extRace
        cfgWrites = 0
        local okRace, errsRace, kindRace = withWriter(countCfgWriter, function() return panelApply(rateJson(72)) end)
        check(okRace == false and #errsRace >= 1 and kindRace == "conflict" and cfgWrites == 0 and FS[S.CONFIG] == extRace
            and S.state.revision == revRace and VehicleZoneDistribution.parkingstall.spawnRate == 35,
            "寫入前競態（prevDisk ~= lastText）：拒寫回 'conflict'、不寫檔且保留外部檔")
        advance(61000)
        check(S.state.revision == revRace + 1 and VehicleZoneDistribution.parkingstall.spawnRate == 68,
            "寫入前競態拒寫後不吞進 lastText，下輪 S.poll() 正常套用")

        -- 先輪詢後換檔：命令層套用外部檔，請管理員確認新修訂。
        bootFresh(rateJson(35))
        local function swapBetweenReads(external, loseAt, tamperAt)
            local reply, refusal, reads = M.ServerNet.reply, nil, 0
            M.ServerNet.reply = function(p, cmd, a)
                if cmd == "applyResult" then refusal = a end
            end
            cfgWrites = 0
            -- 原本沒有檔時，readText 先查檔、不開 reader：換檔要落在第一次查檔之後
            local probe, swapped = fileExists, rawget(FS, S.CONFIG) ~= nil
            if not swapped then
                fileExists = function(path)
                    local found = probe(path)
                    if not swapped and string.sub(path, -#S.CONFIG) == S.CONFIG then
                        swapped, FS[S.CONFIG] = true, external
                    end
                    return found
                end
            end
            withReader(function(p, create)
                local r = realReader(p, create)
                if p == S.CONFIG then
                    reads = reads + 1
                    if reads == 1 and swapped then FS[S.CONFIG] = external end
                    if reads == loseAt then return nil end
                    if reads == tamperAt then FS[S.HISTORY] = FS[S.HISTORY] .. "\n " end
                end
                return r
            end, function()
                withWriter(countCfgWriter, function()
                    M.ServerNet.onClientCommand(M.NET_MODULE, "apply", ME,
                        { base = S.state.revision, config = { schema = 1, zones = { parkingstall = { spawnRate = 74 } } } })
                end)
            end)
            fileExists = probe
            M.ServerNet.reply = reply
            return refusal
        end
        local revNet, extNet = S.state.revision, rateJson(69)
        local refusal = swapBetweenReads(extNet)
        check(refusal and refusal.stale and refusal.revision == revNet + 1 and cfgWrites == 0
            and FS[S.CONFIG] == extNet and VehicleZoneDistribution.parkingstall.spawnRate == 69,
            "兩次讀檔之間換檔：保留並套用外部設定，回覆新的修訂號")
        advance(61000)
        check(S.state.revision == revNet + 1 and VehicleZoneDistribution.parkingstall.spawnRate == 69,
            "剛處理的外部修訂不會在下次輪詢重複套用")
        refusal = swapBetweenReads("{ broken")
        check(refusal.reason == "invalidFile" and refusal.errors and string.find(refusal.errors[1], "^line 1:") and cfgWrites == 0 and FS[S.CONFIG] == "{ broken"
            and S.state.revision == revNet + 1, "兩次讀檔間換入壞檔：回報拒收，不能覆寫")
        bootFresh(nil, function() return nil end)
        refusal = swapBetweenReads(extNet)
        check(refusal.stale and cfgWrites == 0 and FS[S.CONFIG] == extNet and VehicleZoneDistribution.parkingstall.spawnRate == 69,
            "預設檔建立失敗後遇到換檔且能重讀：保留並套用外部檔")
        bootFresh(nil, function() return nil end)
        local revLose = S.state.revision
        refusal = swapBetweenReads(extNet, 2)
        check(refusal.reason == "unreadable" and cfgWrites == 0 and FS[S.CONFIG] == extNet and S.state.revision == revLose,
            "預設檔建立失敗後遇到換檔且無法再次讀取：不得誤報新檔語法錯誤")
        bootFresh(rateJson(35))
        refusal = swapBetweenReads(extNet, nil, 2)
        check(not refusal.ok and refusal.reason == nil and refusal.errors and string.find(refusal.errors[1], S.HISTORY, 1, true)
            and cfgWrites == 0, "換檔後重讀才被副檔檢查擋下：回報這次的副檔錯誤")
        bootFresh(rateJson(35))
        local failed = withWriter(truncWriter(function(p) return p == S.CONFIG or p == S.STATUS end, ""), function()
            return M.ServerNet.handlers.apply(ME, {config = { schema = 1 }})
        end)
        check(failed.reason == "save" and failed.status and failed.status.recoveryPending and #failed.status.warnings >= 1,
            "設定、復原、狀態檔都無法寫入時，面板立即收到核對原檔的警告")

        -- 缺檔／新建不誤判為 conflict；無檔期間外部新建檔仍受保護
        bootFresh(rateJson(35))
        FS[S.CONFIG] = nil -- 原檔被外部刪除、S.lastText 仍為舊值：42.23 讀檔會退回 Lua/ 舊檔，不能當成空白重建
        local okDel, _, kindDel = panelApply(rateJson(56))
        check(okDel == false and kindDel == "unreadable" and VehicleZoneDistribution.parkingstall.spawnRate == 35 and FS[S.CONFIG] == nil,
            "使用中的設定檔被刪：面板不重建、不改分布")

        bootFresh(nil, function() return nil end) -- 開服拒寫，S.lastText == nil 且無檔
        local okNew, _, kindNew = panelApply(rateJson(57))
        check(okNew == true and kindNew == nil and VehicleZoneDistribution.parkingstall.spawnRate == 57 and FS[S.CONFIG] ~= nil,
            "開服無檔新建不誤判為 conflict，允許面板建立 config.json")

        bootFresh(nil, function() return nil end) -- S.lastText == nil，此時外部新建檔案
        local extNew = rateJson(59)
        FS[S.CONFIG] = extNew
        cfgWrites = 0
        local okExtNew, _, kindExtNew = withWriter(countCfgWriter, function() return panelApply(rateJson(73)) end)
        check(okExtNew == false and kindExtNew == "conflict" and cfgWrites == 0 and FS[S.CONFIG] == extNew,
            "開服無檔期間外部新建檔：拒寫回 'conflict' 保護外部檔")
        advance(61000)
        check(VehicleZoneDistribution.parkingstall.spawnRate == 59 and S.status.ok == true,
            "外部新建檔受保護後，下輪 S.poll() 正常套用")
    end
    FS[S.CONFIG] = rateJson(48); advance(61000)
    check(VehicleZoneDistribution.parkingstall.spawnRate == 48 and S.status.ok == true, "外部修正後輪詢恢復套用")

    -- 3. 正常換行讀回（LF、CRLF、無尾換行、結尾雙換行）
    for _, c in ipairs({ { rateJson(41, "\n"), 41, "LF" }, { string.gsub(rateJson(42, "\n"), "\n", "\r\n"), 42, "CRLF" },
        { rateJson(43, ""), 43, "無尾換行" }, { rateJson(44, "\n\n"), 44, "結尾雙換行" } }) do
        local okN, _, kindN = panelApply(c[1])
        local rNow = resets; advance(61000)
        check(okN == true and kindN == nil and VehicleZoneDistribution.parkingstall.spawnRate == c[2] and resets == rNow,
            "正常換行讀回（" .. c[3] .. "）通過驗證且不觸發重複輪詢")
    end

    -- 4. M.build／writeLive 拋錯：不先污染 cfg 或寫檔、安全復原 live 與 panel 檔、外部輪詢不覆寫外部檔
    local revE, histE, diskE, rateE = S.state.revision, #S.history, FS[S.CONFIG], S.cfg.zones.parkingstall.params.spawnRate
    local carW0, policeSpec0 = live("parkingstall")["Base.CarNormal"].spawnChance, VehicleZoneDistribution.police.specialCar
    cfgWrites = 0; M.build = function() error("boom-build") end
    local okBuild = pcall(withWriter, countCfgWriter, function() return panelApply(rateJson(80)) end)
    M.build = realBuild
    check(not okBuild and cfgWrites == 0 and S.cfg.zones.parkingstall.params.spawnRate == rateE
        and VehicleZoneDistribution.parkingstall.spawnRate == rateE and S.state.revision == revE and FS[S.CONFIG] == diskE,
        "M.build 拋錯原樣傳出，不污染 cfg 也不寫 config.json")

    local badLiveText = M.jsonEncode({ schema = 1, zones = { parkingstall = { spawnRate = 91, weights = { ["Base.CarNormal"] = 99 } },
        police = { weights = { ["Base.CarNormal"] = 0, ["Base.PickUpTruck"] = 0 } } } }, true) .. "\n"
    local failOnce = true
    VehicleType.Reset = function() if failOnce then failOnce = false; error("boom-reset") end; realReset() end
    local okLive = pcall(panelApply, badLiveText)
    VehicleType.Reset = realReset
    local diskAfter, rAfterLive = M.jsonDecode(FS[S.CONFIG] or ""), resets; advance(61000)
    check(not okLive and VehicleZoneDistribution.parkingstall.spawnRate == rateE
        and live("parkingstall")["Base.CarNormal"].spawnChance == carW0 and VehicleZoneDistribution.police.specialCar == policeSpec0
        and S.cfg.zones.parkingstall.params.spawnRate == rateE and S.state.revision == revE and #S.history == histE
        and diskAfter and diskAfter.zones.parkingstall.spawnRate == rateE and resets == rAfterLive,
        "writeLive 途中拋錯（panel）：復原 live 與 config.json，輪詢不重套")

    local extRaw = '{\n  "zones": { "parkingstall": { "spawnRate": 88 } }\n}  '
    FS[S.CONFIG], cfgWrites, failOnce = extRaw, 0, true
    VehicleType.Reset = function() if failOnce then failOnce = false; error("boom-reset-file") end; realReset() end
    local okPoll = pcall(withWriter, countCfgWriter, S.poll)
    VehicleType.Reset = realReset
    check(not okPoll and cfgWrites == 0 and FS[S.CONFIG] == extRaw
        and VehicleZoneDistribution.parkingstall.spawnRate == rateE and S.state.revision == revE,
        "writeLive 途中拋錯（外部輪詢）：復原 live 且絕不覆寫外部檔")

    -- writeLive 拋錯且還原前被外部換檔或讀不到（nil）：復原 live 但絕不覆寫磁碟，外部檔由下輪 S.poll() 套用
    do
        bootFresh(rateJson(44))
        local revWL, extWL = S.state.revision, rateJson(65)
        cfgWrites, failOnce = 0, true
        VehicleType.Reset = function()
            if failOnce then failOnce = false; FS[S.CONFIG] = extWL; error("boom-reset-swap") end
            realReset()
        end
        local okWLSwap = pcall(withWriter, countCfgWriter, function() return panelApply(badLiveText) end)
        VehicleType.Reset = realReset
        check(not okWLSwap and cfgWrites == 1 and FS[S.CONFIG] == extWL
            and VehicleZoneDistribution.parkingstall.spawnRate == 44 and S.state.revision == revWL,
            "writeLive 途中外部換檔並拋錯：復原 live 但放棄回寫，保留外部檔")
        advance(61000)
        check(S.state.revision == revWL + 1 and VehicleZoneDistribution.parkingstall.spawnRate == 65,
            "writeLive 途中外部換檔不吞進 lastText，下輪 S.poll() 正常套用")

        bootFresh(rateJson(44))
        local revWLNil, hideOnRestore = S.state.revision, false
        cfgWrites, failOnce = 0, true
        VehicleType.Reset = function()
            if failOnce then failOnce = false; hideOnRestore = true; error("boom-reset-nil") end
            realReset()
        end
        local okWLNil = pcall(withReader, function(p, create)
            if p == S.CONFIG and hideOnRestore then return nil end
            return realReader(p, create)
        end, function() return withWriter(countCfgWriter, function() return panelApply(badLiveText) end) end)
        VehicleType.Reset = realReset
        check(not okWLNil and cfgWrites == 1 and VehicleZoneDistribution.parkingstall.spawnRate == 44 and S.state.revision == revWLNil,
            "writeLive 拋錯且還原前讀回 nil：復原 live 但不猜測回寫")
    end

    bootFresh(rateJson(52))
    local reader = getFileReader
    local diskBefore = FS[S.CONFIG]
    getFileReader = function(path, create)
        if path == S.CONFIG then return nil end
        return reader(path, create)
    end
    local okRead, _, readReason = panelApply(rateJson(71))
    check(not okRead and readReason == "unreadable" and FS[S.CONFIG] == diskBefore
        and VehicleZoneDistribution.parkingstall.spawnRate == 52, "檔案存在但無法讀取時面板不覆寫")
    for _, blocked in ipairs({ S.CONFIG, S.STATE, S.HISTORY }) do
        getFileReader = function(path, create)
            if path == blocked then return nil end
            return reader(path, create)
        end
        local before = FS[blocked]
        reboot()
        check(not S.base and FS[blocked] == before and FS[S.CONFIG] == diskBefore, "開服保護不可讀的 " .. blocked)
        getFileReader = reader
        advance(61000)
        check(S.base and VehicleZoneDistribution.parkingstall.spawnRate == 52 and S.state.revision == 1,
            "檔案恢復可讀後重試初始化且不多一個修訂")
    end

    -- 5. S.init 寫預設失敗不印成功且不誤套殘檔；寫預設期間外部換入有效檔不吞進 lastText；開服不覆寫使用者外部壞檔
    do
        local collect = S.collectScripts
        S.collectScripts = function()
            FS[S.CONFIG] = rateJson(48)
            return collect()
        end
        bootFresh(nil)
        S.collectScripts = collect
        check(VehicleZoneDistribution.parkingstall.spawnRate == 48 and FS[S.CONFIG] == rateJson(48),
            "開服列舉車種途中收到服主設定，使用新檔而不寫預設值")
    end
    local defPrefix = string.sub(M.jsonEncode(M.defaultConfig(), true), 1, 14)
    for _, m in ipairs({
        { "拒寫", function() return nil end },
        { "靜默截斷", truncWriter(function(p) return p == S.CONFIG end, defPrefix) },
        { "寫入拋錯留殘檔", function(p, c, a)
            if p == S.CONFIG then return { write = function() FS[p] = defPrefix; error("io") end, close = function() end } end
            return realWriter(p, c, a)
        end },
    }) do
        local createdLog = false
        print = function(msg) if string.find(tostring(msg), "created default", 1, true) then createdLog = true end end
        bootFresh(nil, m[2])
        print = realPrint
        local rNow = resets; advance(61000)
        check(not createdLog and S.state.revision == 0 and S.status and S.status.ok == false
            and S.nextPoll ~= nil and live("parkingstall")["Base.CarNormal"].spawnChance == 20 and resets == rNow,
            "S.init 寫預設失敗（" .. m[1] .. "）：不印 created default、不記成功修訂且輪詢不誤套殘檔")
        check(panelApply(rateJson(39)) and S.state.revision == 1 and VehicleZoneDistribution.parkingstall.spawnRate == 39,
            "初次建立中斷後，恢復寫入時可由管理員從面板重新儲存（" .. m[1] .. "）")
    end
    do
        local extBoot = rateJson(61)
        bootFresh(nil, truncWriter(function(p) return p == S.CONFIG end, extBoot))
        check(S.state.revision == 0 and FS[S.CONFIG] == extBoot and S.lastText == nil,
            "S.init 寫預設期間外部換入有效 JSON：保留外部檔且不吞進 lastText")
        advance(61000)
        check(S.state.revision == 1 and VehicleZoneDistribution.parkingstall.spawnRate == 61 and S.status.ok == true,
            "S.init 寫預設遇外部換檔後，下輪 S.poll() 正常套用")
    end
    local userBroken = "{ broken // user external"
    cfgWrites = 0; bootFresh(userBroken, countCfgWriter)
    check(cfgWrites == 0 and FS[S.CONFIG] == userBroken, "開服遇使用者外部壞檔絕不覆寫")
    do
        local function rejectedAtBoot()
            local ok, _, reason = panelApply(rateJson(72))
            return not ok and reason == "invalidFile" and FS[S.CONFIG] == defPrefix
        end
        bootFresh(defPrefix)
        check(rejectedAtBoot(), "開服前已存在同樣的半截檔案，也不得當成自己的殘檔")
        bootFresh(nil, function(p, c, a)
            if p == S.CONFIG then FS[p] = defPrefix; return nil end
            return realWriter(p, c, a)
        end)
        advance(61000)
        check(rejectedAtBoot(), "初次建立時沒取得 writer 不得覆寫服主另存的同內容檔案")
        bootFresh(nil, truncWriter(function(p) return p == S.CONFIG end, defPrefix))
        FS[S.CONFIG] = rateJson(44)
        advance(61000)
        FS[S.CONFIG] = defPrefix
        advance(61000)
        check(rejectedAtBoot(), "初次建立失敗後檔案已換過，舊片段不能再由面板覆寫")
        local function delayedInitialRead()
            bootFresh(nil, function(p, c, a)
                if p ~= S.CONFIG then return realWriter(p, c, a) end
                return { write = function() FS[p] = defPrefix end, close = function()
                    getFileReader = function(path, create)
                        if path ~= S.CONFIG then return realReader(path, create) end
                        return nil
                    end
                end }
            end)
            getFileReader = realReader
        end
        delayedInitialRead()
        advance(61000)
        check(panelApply(rateJson(54)) and VehicleZoneDistribution.parkingstall.spawnRate == 54,
            "初建片段一度讀不到：下次輪詢核對後允許重新儲存")
        delayedInitialRead()
        FS[S.CONFIG] = rateJson(47)
        advance(61000)
        check(S.state.revision == 1 and VehicleZoneDistribution.parkingstall.spawnRate == 47,
            "初建暫不可讀期間換入外部設定，恢復後照常套用")
    end
    bootFresh(userBroken, function() return nil end)
    S.saveStatus()
    check(not hasWarn(S.STATUS) and hasWarn(S.STATE) and hasWarn(S.CATALOG) and not readJson(S.STATUS).ok,
        "開服拒收壞檔又無法寫入任何副檔：恢復後只清除所有狀態檔寫入警告")

    -- S.init 途中 M.build／writeLive 拋 Lua 例外：預先排程可重試、不記失敗檔為 lastText、重試不重拍已改動的 live 表
    do
        local function prepBoot(cfgText)
            getFileWriter, getFileReader, M.build, VehicleType.Reset, S.notify, admin = realWriter, realReader, realBuild, realReset, snapS.notify, true
            for k in pairs(FS) do FS[k] = nil end
            FS[S.CONFIG] = cfgText
            freshDistribution()
            S.base, S.lastText, S.nextPoll = nil, nil, nil
        end

        prepBoot(nil)
        M.build = function() error("boom-boot-partial") end
        local initOk = withWriter(truncWriter(function(p) return p == S.CONFIG end, defPrefix),
            function() return pcall(fire, "OnInitGlobalModData", false) end)
        M.build = realBuild
        advance(61000)
        check(not initOk and S.base and FS[S.CONFIG] == defPrefix and panelApply(rateJson(48))
            and VehicleZoneDistribution.parkingstall.spawnRate == 48,
            "自建殘檔後開服再拋錯，排程重試後仍可從面板儲存")
        prepBoot(rateJson(50))
        M.build = function() error("boom-boot-build") end
        local okInitBuild = pcall(fire, "OnInitGlobalModData", false)
        M.build = realBuild
        check(not okInitBuild and S.base == nil and S.nextPoll ~= nil and S.lastText == nil,
            "S.init 中 M.build 拋錯：已排程重試、未發布 S.base 且不把失敗檔記為 lastText")
        advance(61000)
        local revAfterBuild = S.state.revision
        advance(61000)
        check(S.base ~= nil and revAfterBuild == 1 and S.state.revision == 1
            and VehicleZoneDistribution.parkingstall.spawnRate == 50 and S.status.ok == true,
            "S.init 中 M.build 拋錯後，下輪 tick 自動重試恢復且不再重套")

        prepBoot(rateJson(53))
        local failBootLive = true
        VehicleType.Reset = function()
            if failBootLive then failBootLive = false; error("boom-boot-reset") end
            realReset()
        end
        local okInitLive = pcall(fire, "OnInitGlobalModData", false)
        VehicleType.Reset = realReset
        check(not okInitLive and S.base == nil and S.nextPoll ~= nil and S.lastText == nil,
            "S.init 中 writeLive 拋錯：已排程重試且不把失敗檔記為 lastText")
        -- 模擬失敗後 live 表留有改動；重試必須沿用原快照，不得重拍髒 live 表
        VehicleZoneDistribution.parkingstall.vehicles["Base.CarNormal"].spawnChance = 999
        VehicleZoneDistribution.parkingstall.spawnRate = 88
        advance(61000)
        check(S.base ~= nil and S.state.revision == 1 and VehicleZoneDistribution.parkingstall.spawnRate == 53
            and live("parkingstall")["Base.CarNormal"].spawnChance == 20 and S.status.ok == true,
            "S.init 中 writeLive 拋錯後重試恢復，沿用原始快照而非髒 live 表")
        FS[S.CONFIG] = "{}\n"
        advance(61000)
        check(VehicleZoneDistribution.parkingstall.spawnRate == nil
            and live("parkingstall")["Base.CarNormal"].spawnChance == 20,
            "改回空設定後還原真正的原始權重與參數（確認未重拍已改動的 live 表）")

        prepBoot("{ broken")
        failBootLive = true
        VehicleType.Reset = function()
            if failBootLive then failBootLive = false; error("boom-boot-fallback") end
            realReset()
        end
        local okInitBad = pcall(fire, "OnInitGlobalModData", false)
        VehicleType.Reset = realReset
        check(not okInitBad and S.base == nil and S.nextPoll ~= nil and S.lastText == nil,
            "S.init 壞檔 fallback 拋錯：已排程重試且不把壞檔提前記為 lastText")
        advance(61000)
        check(S.base ~= nil and S.status.ok == false and FS[S.CONFIG] == "{ broken"
            and live("parkingstall")["Base.CarNormal"].spawnChance == 20,
            "S.init 壞檔 fallback 拋錯後重試完成原始分布啟動且不覆寫壞檔")
        FS[S.CONFIG] = rateJson(54)
        advance(61000)
        check(S.status.ok == true and VehicleZoneDistribution.parkingstall.spawnRate == 54,
            "壞檔開服恢復後，外部修好設定可由輪詢套用")
    end

    -- 6. 備份／副檔失敗、無 slot 歷史重載、S.readBackup 缺值與權限邊界
    bootFresh(rateJson(20))
    FS[DIR .. "backups/config-" .. ((S.state.revision + 1) % S.BACKUP_SLOTS + 1) .. ".json"] = rateJson(11) -- 模擬舊槽殘留
    local okBak, errsBak, kindBak = withWriter(function(p, c, a)
        return not string.find(p, "backups/", 1, true) and realWriter(p, c, a) or nil
    end, function() return panelApply(rateJson(55)) end)
    local revNoBak = S.state.revision
    local resNoBak = M.ServerNet.handlers.restore(ME, { revision = revNoBak })
    check(okBak == true and #errsBak == 0 and kindBak == nil and S.status.ok == true
        and VehicleZoneDistribution.parkingstall.spawnRate == 55 and S.history[#S.history].slot == nil and hasWarn("backup"),
        "備份拒寫：設定生效、history 缺 slot、warnings 可察覺")
    check(S.readBackup(nil) == nil and S.readBackup(0) == nil and S.readBackup(S.BACKUP_SLOTS + 1) == nil
        and S.readBackup("bad") == nil and S.readBackup(M.JSON_NULL) == nil
        and (resNoBak == nil or resNoBak.ok == false) and S.state.revision == revNoBak
        and VehicleZoneDistribution.parkingstall.spawnRate == 55,
        "S.readBackup 缺值／非法槽號安全回 nil，無 slot 修訂不可還原")

    local okBakT = withWriter(truncWriter(function(p) return string.find(p, "backups/", 1, true) ~= nil end, '{"schema":'),
        function() return panelApply(rateJson(58)) end)
    check(okBakT == true and S.history[#S.history].slot == nil and hasWarn("backup"),
        "備份靜默截斷：設定生效、slot 為 nil、warnings 可察覺")
    local histN, firstSlot = #S.history, S.history[1].slot
    reboot()
    check(#S.history >= histN and S.history[1].slot == firstSlot and S.history[2].slot == nil and S.history[3].slot == nil
        and S.base and S.history[#S.history].source == "boot" and S.history[#S.history].changes == nil,
        "loadHistory 保留無 slot 有效歷史紀錄（不當整份壞檔），原有效 slot 不丟；無槽修訂重開不讀同號舊槽")
    FS[S.HISTORY] = '[{"revision":1,"at":1,"source":"boot","user":"","slot":2},{"revision":2,"at":2,"source":"panel","user":"a","slot":null},{"revision":3,"at":3,"source":"panel","user":"a"}]'
    reboot()
    check(#S.history >= 3 and S.history[1].slot == 2 and S.history[2].slot == nil and S.history[3].slot == nil,
        "loadHistory 對 JSON null／缺 slot 皆保留有效紀錄並正規化為 nil")

    local revAux = S.state.revision
    local okAux, errsAux, kindAux = withWriter(function(p, c, a)
        if p == S.STATE or p == S.CATALOG then return nil end
        if p == S.HISTORY or p == S.STATUS then return { write = function() end, close = function() FS[p] = '{"x":' end } end
        return realWriter(p, c, a)
    end, function() return panelApply(rateJson(62)) end)
    check(okAux == true and #errsAux == 0 and kindAux == nil and S.status.ok == true
        and S.state.revision == revAux + 1 and VehicleZoneDistribution.parkingstall.spawnRate == 62
        and hasWarn(S.STATE) and hasWarn(S.CATALOG) and hasWarn(S.HISTORY) and hasWarn(S.STATUS),
        "輔助檔失敗不謊報未套用，state/catalog/history/status 皆在 warnings 可察覺")
    local warnCount = #S.status.warnings
    withWriter(function() return nil end, S.saveStatus)
    check(#S.status.warnings == warnCount and hasWarn(S.STATUS), "定時重寫狀態失敗不重複加警告")
    S.saveStatus()
    check(not hasWarn(S.STATUS) and hasWarn(S.CATALOG) and readJson(S.STATUS).ok, "狀態重新寫入成功只清掉自己的警告")
    local maxRev = S.state.revision
    FS[S.STATE] = M.jsonEncode({ revision = 1, firstSeen = S.state.firstSeen }, true) .. "\n"
    FS[S.HISTORY] = M.jsonEncode(S.history, true) .. "\n"
    reboot()
    check(S.state.revision >= maxRev, "state.json 落後 history.json 時重開服修訂號不倒退")

    -- 歷史最後一筆 revision 不等於 state.revision 時，重開服即使設定與舊歷史備份相同也不去重
    do
        bootFresh(rateJson(20))
        local okH = withWriter(function(p, c, a)
            return p ~= S.HISTORY and realWriter(p, c, a) or nil
        end, function() return panelApply(rateJson(55)) end)
        -- 此時磁碟 state.json 為 rev 2，history.json 最後一筆仍為 rev 1（備份內容 rate=20）
        FS[S.CONFIG] = rateJson(20)
        reboot()
        local lastH = S.history[#S.history]
        check(okH == true and S.state.revision == 3 and lastH and lastH.revision == 3 and lastH.source == "boot"
            and lastH.changes == nil and VehicleZoneDistribution.parkingstall.spawnRate == 20,
            "歷史最後 revision 不等於 state 時，重開服即使內容與舊歷史備份相同仍不去重")
    end

    local revPerm, ratePerm = S.state.revision, VehicleZoneDistribution.parkingstall.spawnRate
    cfgWrites, admin = 0, false
    withWriter(countCfgWriter, function()
        M.ServerNet.onClientCommand(M.NET_MODULE, "apply", ME, { base = revPerm, config = { schema = 1, zones = { parkingstall = { spawnRate = 77 } } } })
        M.ServerNet.onClientCommand(M.NET_MODULE, "restore", ME, { base = revPerm, revision = 1 })
    end)
    check(cfgWrites == 0 and S.state.revision == revPerm and VehicleZoneDistribution.parkingstall.spawnRate == ratePerm,
        "非管理員送 apply／restore 被拒且完全不觸發寫檔")

    for _, scale in ipairs({ 1e-50, 1e40 }) do
        bootFresh(M.jsonEncode({ schema = 1, zones = { police = {
            weights = { ["Base.CarNormal"] = scale, ["Base.PickUpTruck"] = 2 * scale },
        } } }))
        local liveCars = live("police")
        local a, b = liveCars["Base.CarNormal"].spawnChance, liveCars["Base.PickUpTruck"].spawnChance
        check(a >= 1e-36 and b <= 1e36 and b == 2 * a and S.cfg.zones.police.weights["Base.CarNormal"] == scale,
            "整區極端權重交給 float 仍保留 1:2，原設定不動：" .. scale)
    end

    print("情境八之四：兩根、輪替、轉存中斷與雙重啟")
    do
        bootFresh(rateJson(1))
        FS[S.CONFIG] = "[{}]"
        advance(61000)
        reboot()
        reboot()
        check(S.base and S.state.revision == 2, "已接受的寬鬆 JSON 輪詢備份後可重開，不加修訂")
        bootFresh(rateJson(1))
        for i = 2, 49 do panelApply(rateJson(i)) end
        local seeded = M.jsonDecode(FS[S.STATE])
        seeded.firstSeen["MilPack.Scout"] = 1797120000 -- 非零首見，轉存不得洗回 0
        FS[S.STATE] = M.jsonEncode(seeded)
        local old, original = FS, FS[S.HISTORY]
        local oldSeen = readJson(S.STATE).firstSeen
        local lastSlot = DIR .. "backups/config-10.json"
        local function emptyNew() return next(FS) == nil end
        local function stopped(label)
            reboot()
            check(not S.base and emptyNew() and old[S.HISTORY] == original, label)
        end
        for _, path in ipairs({ S.STATE, S.HISTORY }) do
            local saved = old[path]
            for _, bad in ipairs({ "", "null", "{", "[]", "{}", '{"revision":2,"firstSeen":null}',
                '{"revision":2,"firstSeen":{"Base.CarNormal":"bad"}}', '[{"revision":1},false]' }) do
                old[path] = bad
                reboot()
                check(not S.base and old[path] == bad, "不覆寫損毀 " .. path .. " " .. bad)
            end
            old[path] = saved
        end
        reboot()
        check(S.base and S.state.revision == 49, "損毀修好後重開沿用原修訂")
        local finish = privateStorage(old)
        local validState = old[S.STATE]
        old[S.STATE] = nil
        stopped("歷史有修訂卻缺 state：不得重建")
        old[S.STATE] = validState
        local slot = old[lastSlot]
        for _, bad in ipairs({ "", '{"schema":2}', '{"newVehicles":"bogus"}', rateJson(101) }) do
            old[lastSlot] = bad
            reboot()
            check(S.base and S.state.revision == 50 and not S.restorePoint(S.history[#S.history - 1])
                and rawget(FS, lastSlot) and S.readBackup(10) .. "\n" == (bad:gsub("\n$", "")) .. "\n",
                "舊資料夾最近的備份無法套用：照常搬完，那一版不得當成可還原 " .. bad)
            for p in pairs(FS) do FS[p] = nil end
        end
        old[lastSlot] = slot
        local status = old[S.STATUS]
        local pending = M.jsonDecode(status)
        pending.recoveryPending = true
        old[S.STATUS] = M.jsonEncode(pending)
        stopped("尚待復原的舊設定不得發布")
        local oldCfgBefore = old[S.CONFIG]
        FS[S.STATUS] = status
        reboot()
        check(S.base and rawget(FS, S.CONFIG) == oldCfgBefore and M.jsonDecode(old[S.STATUS]).recoveryPending,
            "新根狀態遮蔽舊根：照 0.5.2 每次開服寫的新根狀態接手，舊根原樣")
        for p in pairs(FS) do FS[p] = nil end
        old[S.STATUS] = status
        local oldCfg = old[S.CONFIG]
        old[S.CONFIG] = "{"
        stopped("壞舊設定不得在新根建預設")
        old[S.CONFIG] = oldCfg
        local probe = fileExists
        fileExists = function() return nil end
        stopped("實體根無法確認時零寫入")
        fileExists = probe
        withReader(function(path, create)
            if path ~= S.HISTORY then return realReader(path, create) end
            local i = 0
            return { readLine = function()
                i = i + 1
                if i == 1 then return original end
                return
            end, close = function() end }
        end, function() stopped("讀到合法 JSON 後 Java 中斷回零值：不是 EOF") end)
        withWriter(truncWriter(function(path) return path == S.HISTORY end, "["), reboot)
        check(not S.base and rawget(FS, S.HISTORY) == "[" and rawget(FS, S.CONFIG) == nil
            and old[S.HISTORY] == original, "轉存歷史截斷：保留原文、不切主檔")
        local partial = M.copy(FS)
        reboot()
        check(not S.base and rawget(FS, S.CONFIG) == nil and FS[S.HISTORY] == partial[S.HISTORY], "半套新檔重啟停寫")
        for p in pairs(FS) do FS[p] = nil end
        local receipt = DIR .. "storage.txt"
        for _, failure in ipairs({ "open", "cut", "read" }) do
            local before = resets
            withReader(function(p, c)
                if p == receipt and failure == "read" then return nil end
                return realReader(p, c)
            end, function()
                withWriter(function(p, c, a)
                    if p == receipt and failure == "open" then return nil end
                    if p == receipt and failure == "cut" then return { write = function() end, close = function() end } end
                    return realWriter(p, c, a)
                end, reboot)
            end)
            check(not S.base and resets == before and rawget(FS, S.STATUS) == nil and old[S.HISTORY] == original,
                "轉存確認失敗不宣告已套用：" .. failure)
            reboot()
            reboot()
            check((failure ~= "cut" and S.base and S.state.revision == 49) or (failure == "cut" and not S.base),
                "雙重啟：收據沒寫出或讀回失敗會補上，空收據仍停：" .. failure)
            for p in pairs(FS) do FS[p] = nil end
        end
        for p, text in pairs(old) do FS[p] = text end
        FS[S.CONFIG] = rateJson(73)
        reboot()
        check(S.base and VehicleZoneDistribution.parkingstall.spawnRate == 73 and old[S.CONFIG] == oldCfg
            and rawget(FS, receipt) == "1\n", "兩根整套都在、新根另有設定：採用新根並補收據，舊根不動")
        -- 0.5.2 在 42.23 只把當次寫的檔放進新根，同名舊檔讀不到；逐路徑新根優先、舊根補缺
        local oldSnap = M.copy(old)
        local function seedNew(seed)
            for p in pairs(FS) do FS[p] = nil end
            for p, text in pairs(seed) do FS[p] = text end
        end
        local function oldIntact()
            for p, text in pairs(oldSnap) do
                if old[p] ~= text then return false end
            end
            return true
        end
        local function warned()
            for _, w in ipairs(S.status.warnings) do
                if w:find("Legacy", 1, true) then return true end
            end
        end
        seedNew({ [S.STATE] = old[S.STATE], [S.STATUS] = old[S.STATUS], [S.CATALOG] = old[S.CATALOG] })
        reboot()
        check(S.base and S.state.revision == 49 and #S.history == 49 and rawget(FS, S.HISTORY) == original
            and rawget(FS, lastSlot) == slot and rawget(FS, S.CONFIG) == oldCfg and rawget(FS, receipt) == "1\n" and oldIntact(),
            "0.5.2 在 42.23 開服只留 state／status／catalog：接手並逐字補齊設定、歷史與槽")
        local adopted = FS[S.HISTORY]
        reboot()
        reboot()
        check(S.base and S.state.revision == 49 and FS[S.HISTORY] == adopted, "接手後雙重啟不加修訂")
        FS[S.CONFIG] = rateJson(50)
        advance(61000)
        local slot1 = DIR .. "backups/config-1.json"
        local r50 = { [S.STATE] = FS[S.STATE], [S.HISTORY] = FS[S.HISTORY], [S.STATUS] = FS[S.STATUS],
            [S.CATALOG] = FS[S.CATALOG], [slot1] = FS[slot1] }
        check(S.state.revision == 50 and S.history[50].slot == 1 and r50[slot1] ~= old[slot1], "前置：修訂 50 寫在槽 1")
        seedNew(r50)
        old[S.CONFIG] = rateJson(50)
        reboot()
        check(S.base and S.state.revision == 50 and #S.history == 50 and rawget(FS, slot1) == r50[slot1]
            and VehicleZoneDistribution.parkingstall.spawnRate == 50 and rawget(FS, lastSlot) == slot,
            "0.5.2 外部改舊設定的殘留：修訂 50 接手，新根槽 1 不被舊根的修訂 40 蓋掉")
        old[S.CONFIG] = oldCfg
        r50[S.CONFIG] = rateJson(50)
        seedNew(r50)
        reboot()
        check(S.base and S.state.revision == 50 and VehicleZoneDistribution.parkingstall.spawnRate == 50
            and oldIntact() and warned(), "0.5.2 面板殘留：生效的是新根設定，舊根原樣並提示舊設定仍在")
        local state48 = M.jsonDecode(old[S.STATE])
        state48.revision = 48
        seedNew({ [S.STATE] = M.jsonEncode(state48) })
        reboot()
        check(S.base and S.state.revision == 49, "新根 state 落後舊根歷史：以歷史修訂接手")
        seedNew({})
        withWriter(function(p, c, a)
            if p == S.STATE then return nil end
            return realWriter(p, c, a)
        end, reboot)
        check(not S.base and rawget(FS, lastSlot) == slot and rawget(FS, S.STATE) == nil, "轉存到 state 開檔失敗：停在半套")
        local rewrites = 0
        withWriter(function(p, c, a)
            if p:find("backups/", 1, true) then rewrites = rewrites + 1 end
            return realWriter(p, c, a)
        end, reboot)
        check(S.base and S.state.revision == 49 and rewrites == 0 and rawget(FS, receipt) == "1\n", "重開從缺的檔續傳，不重寫已在新根的槽")
        for _, bad in ipairs({ M.jsonEncode(pending), "{" }) do
            seedNew({ [S.STATUS] = bad })
            reboot()
            check(not S.base and rawget(FS, S.STATUS) == bad and rawget(FS, S.HISTORY) == nil and rawget(FS, receipt) == nil,
                "要搬舊設定時，新根狀態待復原或損毀：拒絕且零複製 " .. bad)
        end
        seedNew({ [S.STATUS] = M.jsonEncode(pending), [S.CONFIG] = oldCfg })
        reboot()
        check(S.base and S.state.revision == 49, "設定已在新根時不看待復原旗標")
        seedNew({ [S.CONFIG] = "{" })
        reboot()
        check(not S.base and rawget(FS, S.HISTORY) == nil and rawget(FS, receipt) == nil and oldIntact(),
            "新根設定是殘檔：拒絕、零複製、不寫收據")
        for p in pairs(FS) do FS[p] = nil end
        reboot()
        check(S.base and S.state.revision == 49 and #S.history == 49 and rawget(FS, S.HISTORY) == original
            and rawget(FS, lastSlot) == slot and rawget(FS, S.CONFIG) == oldCfg
            and S.state.firstSeen["MilPack.Scout"] == oldSeen["MilPack.Scout"], "純舊轉存保留原設定、首見、49 筆歷史與槽")
        old[S.CONFIG] = rateJson(77)
        reboot()
        check(S.state.revision == 49 and VehicleZoneDistribution.parkingstall.spawnRate == 49,
            "已驗證新根優先，忽略舊目錄相反設定")
        FS[S.CONFIG] = rateJson(50)
        advance(61000)
        check(S.state.revision == 50 and S.history[50].slot == 1 and VehicleZoneDistribution.parkingstall.spawnRate == 50,
            "外部只改新檔：第 50 筆寫槽 1")
        panelApply(rateJson(51))
        check(S.state.revision == 51 and #S.history == 50 and S.history[1].revision == 2 and S.history[50].slot == 2
            and old[S.HISTORY] == original, "第 51 筆只輪替最舊紀錄，不寫舊根")
        local expired = M.ServerNet.handlers.restore(ME, { revision = 41 })
        local restored = M.ServerNet.handlers.restore(ME, { revision = 42 })
        check(not expired.ok and restored.ok and S.state.revision == 52 and VehicleZoneDistribution.parkingstall.spawnRate == 42,
            "只可還原最近十版，還原 42 之後新增 52")
        local hist, cfg = FS[S.HISTORY], FS[S.CONFIG]
        reboot()
        reboot()
        check(S.base and S.state.revision == 52 and FS[S.HISTORY] == hist and FS[S.CONFIG] == cfg
            and readJson(S.CATALOG).revision == 52 and readJson(S.STATUS).revision == 52, "雙重啟不重複寫修訂")
        FS[S.HISTORY] = ""
        local notify, notices = S.notify, 0
        S.notify = function(ok, source) if not ok and source == "file" then notices = notices + 1 end end
        local refused = M.ServerNet.handlers.apply(ME, { config = { schema = 1 } })
        check(not refused.ok and refused.errors and refused.errors[1]:find(S.HISTORY, 1, true)
            and FS[S.HISTORY] == "" and FS[S.CONFIG] == cfg, "執行中零長歷史不覆蓋，面板指明檔案")
        FS[S.CONFIG] = rateJson(66)
        advance(61000)
        local failure = readJson(S.STATUS)
        check(not failure.ok and failure.storageError == S.HISTORY and notices == 1 and S.state.revision == 52,
            "輪詢拒寫在狀態檔及面板可見，不重複通知")
        S.notify = notify
        FS[S.CONFIG], FS[S.HISTORY] = cfg, hist
        local again = withWriter(function(p, c, a)
            if p == S.CONFIG then return nil end
            return realWriter(p, c, a)
        end, function()
            return M.ServerNet.handlers.apply(ME, { config = { schema = 1, zones = { parkingstall = { spawnRate = 63 } } } })
        end)
        check(not again.ok and again.reason == "save", "歷史恢復後主檔寫入失敗：回覆寫入失敗，不沿用先前的歷史錯誤")
        FS[S.HISTORY] = ""
        reboot()
        check(not S.base and FS[S.HISTORY] == "", "零長新歷史不改讀舊根")
        FS[S.HISTORY] = hist
        reboot()
        FS[lastSlot] = nil
        check(not M.ServerNet.handlers.restore(ME, { revision = 49 }).ok, "刪新槽後不從舊根還原")
        FS[S.CONFIG] = nil
        advance(61000)
        check(S.state.revision == 52 and not panelApply(rateJson(60)) and rawget(FS, S.CONFIG) == nil,
            "刪新設定後輪詢與面板都不復活舊檔")
        do
            local noSlot = M.copy(FS)
            reboot()
            local e = S.history[#S.history - 4]
            check(S.base and S.status.rebuilt and S.status.rebuilt.restore == 52 and rawget(FS, lastSlot) == nil and e.revision == 49 and not S.restorePoint(e),
                "刪新設定又缺一個備份槽：照常建預設，缺的不從舊根補、標成不能還原")
            for p in pairs(FS) do FS[p] = nil end
            for p, text in pairs(noSlot) do FS[p] = text end
        end

        -- 設定檔不見就建預設。writer 開檔即截斷，所以中斷點用「開某個檔那一刻的整套檔案」重現
        local defaultText = M.jsonEncode(M.defaultConfig(), true) .. "\n"
        local function rebuilt() return S.status and S.status.rebuilt end
        local function rebuiltWarnings()
            local n = 0
            for _, w in ipairs((S.status or {}).warnings or {}) do
                if w:find("was missing", 1, true) then n = n + 1 end
            end
            return n
        end
        local function put(files)
            for p in pairs(FS) do FS[p] = nil end
            for p, text in pairs(files) do FS[p] = text end
        end
        local function crashAt(path)
            local saved
            withWriter(function(p, c, a)
                if p == path and not saved then saved = M.copy(FS) end
                return realWriter(p, c, a)
            end, reboot)
            return saved
        end
        FS[lastSlot] = slot
        local lost = M.copy(FS)
        reboot()
        check(S.base and S.state.revision == 53 and FS[S.CONFIG] == defaultText and VehicleZoneDistribution.parkingstall.spawnRate ~= 77
            and VehicleZoneDistribution.parkingstall.spawnRate ~= 42 and old[S.CONFIG] == rateJson(77) and S.status.ok,
            "有收據、設定檔不見：建預設照常運作、修訂往上加，不看舊根過時的設定")
        check(rebuilt() and rebuilt().restore == 52 and rebuiltWarnings() == 1 and S.status.warnings[1] == rebuilt().text
            and readJson(S.STATUS).rebuilt.restore == 52, "狀態檔警告設定檔不見了，指出可還原第 52 版")
        local kept = FS[S.HISTORY]
        reboot()
        check(S.state.revision == 53 and FS[S.HISTORY] == kept and rebuilt() and rebuilt().restore == 52 and rebuiltWarnings() == 1,
            "警告跨重開保留，不加修訂")
        FS[S.CONFIG] = nil
        reboot()
        check(S.state.revision == 53 and #S.history == 50 and FS[DIR .. "backups/config-5.json"] == lost[DIR .. "backups/config-5.json"]
            and FS[S.CONFIG] == defaultText and rebuilt() and rebuilt().restore == 52,
            "再刪一次：不多吃備份槽，仍指向同一版")
        local back = M.ServerNet.handlers.restore(ME, { revision = 52 })
        check(back.ok and S.state.revision == 54 and VehicleZoneDistribution.parkingstall.spawnRate == 42 and not rebuilt() and rebuiltWarnings() == 0,
            "還原指出的那一版：設定回來，警告消失")
        reboot()
        check(S.state.revision == 54 and not rebuilt() and VehicleZoneDistribution.parkingstall.spawnRate == 42, "還原後重開不再警告")

        for _, cut in ipairs({ "", string.sub(defaultText, 1, 9), defaultText }) do
            put(lost)
            local mid = crashAt(S.CONFIG)
            mid[S.CONFIG] = cut
            put(mid)
            reboot()
            check(S.base and S.status.ok and S.state.revision == 53 and FS[S.CONFIG] == defaultText and rebuilt() and rebuilt().restore == 52,
                "建預設寫到一半中斷（" .. #cut .. " 字）：重開接續並保留警告")
            FS[S.CONFIG] = ""
            reboot()
            check(S.base and not S.status.ok and FS[S.CONFIG] == "", "接續完成後才變成空檔：不覆蓋")
        end
        put(lost)
        local mid = crashAt(S.HISTORY)
        put(mid)
        reboot()
        check(S.base and S.status.ok and FS[S.CONFIG] == defaultText and rebuilt() and rebuilt().restore == 52,
            "寫完設定、還沒寫紀錄就中斷：重開仍有警告並指向第 52 版")
        local function noWrite(path, after)
            return function(p, c, a)
                if p == path and (not after or after()) then return nil end
                return realWriter(p, c, a)
            end
        end
        for _, path in ipairs({ S.STATE, S.HISTORY, DIR .. "backups/config-4.json" }) do
            put(lost)
            withWriter(noWrite(path, function() return rawget(FS, S.CONFIG) ~= nil end), reboot)
            check(S.status.ok and rebuilt() and rebuilt().restore == 52 and hasWarn("failed to write"), "建好預設後有一個檔寫不進去：照常運作並警告 " .. path)
            reboot()
            check(S.status.ok and rebuilt() and rebuilt().restore == 52, "重開後仍指向第 52 版 " .. path)
            withWriter(noWrite(S.STATE), function() M.ServerNet.handlers.restore(ME, { revision = 52 }) end)
            local after = S.state.revision
            reboot()
            check(S.state.revision == after and VehicleZoneDistribution.parkingstall.spawnRate == 42 and not rebuilt() and rebuiltWarnings() == 0,
                "還原時 state 寫不進去：重開後警告不復活 " .. path)
        end
        put(lost)
        reboot()
        withWriter(noWrite(S.STATE), function() M.ServerNet.handlers.restore(ME, { revision = 51 }) end)
        FS[S.CONFIG] = nil
        reboot()
        check(S.state.revision == 55 and rebuilt() and rebuilt().restore == 54, "還原後 state 沒寫成又刪一次：指向剛還原的那一版")
        for _, odd in ipairs({ "60", "-1", '"x"' }) do
            put(lost)
            reboot()
            FS[S.HISTORY] = string.gsub(FS[S.HISTORY], '"rebuilt":%s*%d+', '"rebuilt": ' .. odd)
            reboot()
            check(not S.base, "紀錄裡重建的欄位壞了：和其他欄位一樣停下，不默默丟掉警告 " .. odd)
        end
        for _, same in ipairs({ '{"schema":1}', defaultText .. "\n" }) do
            put(lost)
            reboot()
            FS[S.CONFIG] = same
            advance(61000)
            check(S.status.ok and S.state.revision == 53 and rebuilt() and rebuilt().restore == 52, "把重建的預設重存一次、內容沒變：警告還在、不加修訂 " .. #same)
            reboot()
            check(S.status.ok and S.state.revision == 53 and rebuilt() and rebuilt().restore == 52, "重開後警告也還在 " .. #same)
        end
        put(lost)
        withWriter(noWrite(DIR .. "backups/config-4.json"), reboot)
        check(S.status.ok and rebuilt() and rebuilt().restore == 52 and not S.history[#S.history].slot, "重建時備份槽寫不進去：照常警告")
        FS[S.CONFIG] = '{"schema":1}'
        reboot()
        check(S.status.ok and S.state.revision == 53 and rebuilt() and rebuilt().restore == 52, "重建那筆沒有備份可比、又重存過：重開仍警告")
        check(panelApply(FS[S.CONFIG]) and not rebuilt(), "從面板套用同樣的內容：算服主確認過，警告消失")
        put(lost)
        withWriter(noWrite(S.HISTORY), reboot)
        withWriter(noWrite(S.HISTORY), function()
            FS[S.CONFIG] = "{"
            advance(61000)
        end)
        FS[S.CONFIG] = '{"schema":1}'
        advance(61000)
        reboot()
        check(S.status.ok and S.state.revision == 53 and rebuilt() and rebuilt().restore == 52, "重建那筆紀錄連兩次沒寫成、中間還寫壞過：輪詢補寫，重開仍警告")
        put(lost)
        withWriter(noWrite(S.HISTORY), reboot)
        FS[S.HISTORY] = "someone else"
        advance(61000)
        check(FS[S.HISTORY] == "someone else", "變更紀錄被換過：不補寫蓋掉")
        put(lost)
        reboot()
        panelApply(FS[S.CONFIG])
        FS[S.CONFIG] = nil -- 不見的本來就是預設：修訂不變，記號不會自動失效
        withWriter(noWrite(S.HISTORY), reboot)
        advance(61000)
        FS[S.CONFIG] = ""
        reboot()
        check(FS[S.CONFIG] == "" and not S.status.ok, "紀錄補寫成功後記號也撤掉：之後的空檔不覆蓋")
        local PENDING = DIR .. "rebuilding.txt"
        put(lost)
        withWriter(noWrite(PENDING, function() return rawget(FS, S.CONFIG) ~= nil end), reboot)
        check(rawget(FS, PENDING) == "52\n" and S.status.ok, "重建完成但記號清不掉：照常運作")
        FS[S.CONFIG] = ""
        reboot()
        check(FS[S.CONFIG] == "" and not S.status.ok, "清不掉的記號已失效：之後的空檔不覆蓋")
        put(lost)
        reboot()
        FS[S.CONFIG] = nil -- 重建的預設還在生效時又刪：不加修訂，記號不會自動失效
        withWriter(noWrite(PENDING, function() return rawget(FS, S.CONFIG) ~= nil end), reboot)
        check(S.status.ok and S.state.revision == 53 and rawget(FS, PENDING) == "53\n", "同版重建完成但記號清不掉")
        advance(61000)
        check(rawget(FS, PENDING) == "-\n", "下次輪詢再撤一次")
        put(lost)
        mid = crashAt(S.HISTORY)
        put(mid)
        local blind
        withReader(function(p, c)
            if p == PENDING and not blind then blind = true; return nil end
            return realReader(p, c)
        end, reboot)
        check(blind and not S.base and FS[S.STATE] == mid[S.STATE] and FS[PENDING] == mid[PENDING], "接續時記號一時讀不到：先不動")
        advance(61000)
        check(S.base and rebuilt() and rebuilt().restore == 52, "下輪讀到記號：接續並警告")
        put(lost)
        mid = crashAt(S.CONFIG)
        mid[S.CONFIG] = string.sub(defaultText, 1, 9)
        put(mid)
        local reads = 0
        withReader(function(p, c)
            if p == S.CONFIG then
                reads = reads + 1
                if reads == 2 then return nil end
            end
            return realReader(p, c)
        end, reboot)
        check(not S.base and FS[PENDING] == mid[PENDING], "接續前殘檔一時讀不到：先不動，記號留著")
        advance(61000)
        check(S.base and FS[S.CONFIG] == defaultText and rebuilt(), "下輪讀到殘檔：接著寫完")
        put(mid)
        FS[S.CONFIG] = rateJson(68)
        withWriter(noWrite(S.HISTORY), reboot)
        check(S.status.ok and FS[PENDING] == "-\n", "殘檔換成有效設定、紀錄寫不進去：記號照樣撤回")
        put(lost)
        withWriter(function(p, c, a)
            if p == PENDING and rawget(FS, S.CONFIG) ~= nil then return nil end
            local w = realWriter(p, c, a)
            if p == PENDING then FS[S.CONFIG] = "" end
            return w
        end, function()
            reboot()
            advance(61000)
        end)
        check(S.base and FS[S.CONFIG] == "" and not S.status.ok, "開檔前換檔、記號撤不掉：同一次開服不再採信")
        put(lost)
        withWriter(function(p, c, a)
            if p == PENDING and rawget(FS, S.CONFIG) ~= nil then return nil end
            local w = realWriter(p, c, a)
            if p == PENDING then FS[S.CONFIG] = rateJson(65) end
            return w
        end, reboot)
        FS[S.CONFIG] = nil
        do
            local build = M.build
            M.build = function() error("private diagnostic") end
            local threw = not pcall(advance, 61000)
            M.build = build
            check(threw and not S.base and FS[S.CONFIG] == defaultText, "放棄一次後檔案又不見：重新建檔，套用途中拋錯")
        end
        advance(61000)
        check(S.base and rebuilt() and rebuilt().restore == 52, "同一次開服再試：認得這次的記號，警告還在")
        put(lost)
        local denied
        withReader(function(p, c)
            if p == PENDING and not denied then denied = true; return nil end
            return realReader(p, c)
        end, reboot)
        check(denied and not S.status.ok and rawget(FS, S.CONFIG) == nil, "記號寫了讀不回：不建檔")
        FS[S.CONFIG] = ""
        reboot()
        check(FS[S.CONFIG] == "" and not S.status.ok, "記號已撤回：之後的空檔不覆蓋")
        put(lost)
        mid = crashAt(S.CONFIG)
        mid[S.CONFIG] = string.sub(defaultText, 1, 9)
        put(mid)
        withReader(function(p, c)
            local r = realReader(p, c)
            if p == S.CONFIG then FS[S.CONFIG] = "" end
            return r
        end, reboot)
        check(not S.base and FS[S.CONFIG] == "", "接續前殘檔被換成空檔：先不動")
        advance(61000)
        check(S.base and not S.status.ok and FS[S.CONFIG] == "", "下輪也不當成自己的殘檔覆寫")
        put(lost)
        mid = crashAt(S.HISTORY)
        mid[S.HISTORY] = nil
        put(mid)
        reboot()
        local same = not S.base
        for p, text in pairs(mid) do same = same and FS[p] == text end
        check(same, "重建到一半又弄丟變更紀錄：備份還在就停下，一個檔都不動")
        put(lost)
        withWriter(noWrite(S.CONFIG), reboot)
        check(S.base and not S.status.ok and rawget(FS, S.CONFIG) == nil, "設定檔開不了：狀態顯示失敗")
        FS[S.CONFIG] = ""
        reboot()
        check(FS[S.CONFIG] == "" and not S.status.ok, "我們沒開過設定檔：之後出現的空檔不覆蓋")
        put(lost)
        withWriter(truncWriter(function(p) return p == S.CONFIG end, string.sub(defaultText, 1, 9)), reboot)
        check(S.base and not S.status.ok, "預設檔被截斷：狀態顯示失敗")
        FS[S.CONFIG] = '{ "zones": '
        advance(61000)
        FS[S.CONFIG] = ""
        reboot()
        check(FS[S.CONFIG] == "" and not S.status.ok, "殘檔被服主換掉過：之後的空檔不覆蓋")
        put(lost)
        mid = crashAt(S.CONFIG)
        mid[S.CONFIG] = string.sub(defaultText, 1, 9)
        put(mid)
        withWriter(noWrite(S.CONFIG), reboot)
        check(not S.status.ok, "接續重建時設定檔開不了：狀態顯示失敗")
        reboot()
        check(S.status.ok and FS[S.CONFIG] == defaultText and rebuilt() and rebuilt().restore == 52, "下次開服仍認得自己的殘檔")
        put(lost)
        mid = crashAt(S.CONFIG)
        for _, own in ipairs({ '{ "zones": ', rateJson(64) }) do
            put(mid)
            FS[S.CONFIG] = own
            reboot()
            check(S.base and FS[S.CONFIG] == own and not rebuilt() and S.status.ok == (own == rateJson(64)),
                "中斷後服主自己放了設定檔：不覆蓋、不當成重建 " .. #own)
            FS[S.CONFIG] = ""
            reboot()
            check(S.base and FS[S.CONFIG] == "" and not S.status.ok, "之後變成空檔也不覆蓋 " .. #own)
        end
        for _, bad in ipairs({ "", "{", string.sub(defaultText, 1, 9) }) do
            put(lost)
            FS[S.CONFIG] = bad
            reboot()
            check(S.base and not S.status.ok and FS[S.CONFIG] == bad and S.state.revision == 52 and not rebuilt(),
                "設定檔還在但空的或壞的：不是不見，不覆蓋 " .. #bad)
        end
        put(lost)
        withWriter(noWrite(PENDING), reboot)
        check(rawget(FS, S.CONFIG) == nil and S.status.ok == false and FS[S.STATE] == lost[S.STATE],
            "記不下「正在重建」就不建檔，狀態顯示失敗")
        reboot()
        check(S.base and S.status.ok and S.state.revision == 53 and rebuilt() and rebuilt().restore == 52, "寫得進去後重開就建好")
        for _, own in ipairs({ "", string.sub(defaultText, 1, 9) }) do
            put(lost)
            withWriter(function(p, c, a)
                local w = realWriter(p, c, a)
                if p == PENDING and rawget(FS, S.CONFIG) == nil then FS[S.CONFIG] = own end
                return w
            end, reboot)
            check(not S.base and FS[S.CONFIG] == own, "重建途中出現空檔或殘檔：先不動 " .. #own)
            advance(61000)
            check(S.base and not S.status.ok and FS[S.CONFIG] == own, "下輪也不當成自己的殘檔覆寫 " .. #own)
        end
        for _, at in ipairs({ PENDING, S.HISTORY }) do
            put(lost)
            withWriter(function(p, c, a)
                if p == PENDING and at == PENDING and rawget(FS, S.CONFIG) == nil then
                    local w = realWriter(p, c, a)
                    FS[S.CONFIG] = rateJson(65)
                    return w
                end
                return realWriter(p, c, a)
            end, function()
                if at == PENDING then return reboot() end
                withReader(function(p, c)
                    if p == S.HISTORY then FS[S.CONFIG] = rateJson(65) end
                    return realReader(p, c)
                end, reboot)
            end)
            check(not S.base and FS[S.CONFIG] == rateJson(65), "重建途中服主放回設定檔：不截斷 " .. at)
            advance(61000)
            check(S.base and FS[S.CONFIG] == rateJson(65) and VehicleZoneDistribution.parkingstall.spawnRate == 65 and not rebuilt(),
                "下輪套用服主放回的設定 " .. at)
        end
        put({ [receipt] = "1\n" })
        reboot()
        check(S.base and S.state.revision == 1 and FS[S.CONFIG] == defaultText and rebuilt() and rebuilt().restore == nil and rebuiltWarnings() == 1,
            "只剩收據：建預設並警告，沒有可還原的版本就不指版本")
        reboot()
        check(S.base and S.state.revision == 1 and rebuilt() and rebuiltWarnings() == 1, "只剩收據重建後再開服：舊根多出的備份不擋下")
        for _, at in ipairs({ PENDING, S.CONFIG, S.STATE, DIR .. "backups/config-2.json", S.CATALOG, S.HISTORY, S.STATUS }) do
            put({ [receipt] = "1\n" })
            mid = crashAt(at)
            put(mid)
            reboot()
            check(S.base and S.status.ok and S.state.revision <= 2 and #S.history == 1 and FS[S.CONFIG] == defaultText and rebuiltWarnings() == 1,
                "只剩收據、重建到一半中斷：重開接續 " .. at)
        end
        put({ [receipt] = "1\n" })
        withWriter(noWrite(S.HISTORY), reboot)
        reboot()
        check(S.base and S.status.ok and S.state.revision == 2 and #S.history == 1 and rebuiltWarnings() == 1, "只剩收據、第一筆紀錄寫不進去：重開補上")
        put({ [receipt] = "1\n", [S.CONFIG] = rateJson(62) })
        withWriter(noWrite(S.HISTORY), reboot)
        check(S.status.ok and S.state.revision == 1, "只剩收據與自訂設定：修訂 1，紀錄沒寫成")
        local custom = FS[DIR .. "backups/config-2.json"]
        FS[S.CONFIG] = nil
        reboot()
        check(S.status.ok and rebuiltWarnings() == 1 and custom and M.jsonDecode(custom).zones.parkingstall.spawnRate == 62
            and FS[DIR .. "backups/config-2.json"] == custom, "接著設定又不見：不覆寫那一份備份")
        put({ [receipt] = "1\n" })
        withWriter(noWrite(S.HISTORY), reboot)
        FS[S.CONFIG] = "{ broken"
        advance(61000)
        reboot()
        check(S.base and not S.status.ok, "只剩收據、第一筆沒記下又改壞設定：狀態顯示失敗")
        FS[S.CONFIG] = rateJson(63)
        reboot()
        check(S.base and S.status.ok and S.state.revision == 2 and VehicleZoneDistribution.parkingstall.spawnRate == 63 and not rebuilt(),
            "修好後照常開服")
        put({ [receipt] = "1\n" })
        withWriter(noWrite(S.CONFIG), reboot)
        check(S.base and not S.status.ok, "只剩收據、設定檔開不了：狀態顯示失敗")
        reboot()
        check(S.status.ok and S.state.revision == 1 and rebuiltWarnings() == 1, "只剩收據、上次設定檔開不了：重開仍當成重建並警告")
        put({ [receipt] = "1\n" })
        local first = crashAt(S.HISTORY)
        first[S.HISTORY] = nil
        for name, change in pairs({
            ["不只一版"] = function(f) f[S.STATE] = string.gsub(f[S.STATE], '"revision":%s*1', '"revision": 2') end,
            ["還有別的備份"] = function(f) f[DIR .. "backups/config-5.json"] = rateJson(66) end,
        }) do
            local files = {}
            for p, text in pairs(first) do files[p] = text end
            change(files)
            put(files)
            reboot()
            local kept = not S.base
            for p, text in pairs(files) do kept = kept and FS[p] == text end
            check(kept, "沒有變更紀錄而且不是自己剛寫的第一筆：停下，一個檔都不動 " .. name)
        end
        put(lost)
        reboot()
        FS[DIR .. "backups/config-4.json"] = rateJson(67)
        FS[S.CONFIG] = nil
        reboot()
        check(S.state.revision == 53 and rebuilt() and rebuilt().restore == 52, "預設內容換過後又刪一次：仍指向最初不見的那一版")
        put(lost)
        FS[DIR .. "backups/config-3.json"] = '{"schema":1,"zones":{"luxurydealership":{"spawnRate":5}}}'
        reboot()
        check(S.base and S.state.revision == 53 and rebuilt() and rebuilt().restore == 51,
            "最近一份備份現在收不下（區域已成別名）：改指前一版可還原的")
        put(lost)
        FS[S.STATE] = nil
        reboot()
        check(not S.base and rawget(FS, S.CONFIG) == nil, "設定與 state 都不見但紀錄還在：仍停下")
        for p in pairs(FS) do FS[p] = nil end
        old[S.CONFIG] = nil
        reboot()
        check(not S.base and next(FS) == nil, "沒有收據、舊根有 state 卻沒有設定：停下，不建預設也不寫收據")
        finish()

        local trace = {}
        local finishFresh = privateStorage(trace)
        reboot()
        check(S.base and S.state.revision == 1 and not rebuilt() and rebuiltWarnings() == 0, "第一次安裝建預設不警告")
        lost = M.copy(FS)
        FS[S.HISTORY] = nil
        reboot()
        check(not S.base and rawget(FS, S.HISTORY) == nil and FS[S.STATE] == lost[S.STATE], "沒有收據、有修訂號卻沒有紀錄：照舊停下")
        put(lost)
        reboot()
        panelApply(rateJson(50))
        FS[S.CONFIG] = nil
        lost = M.copy(FS)
        for _, left in ipairs({ S.CATALOG, S.STATUS, S.STATE, DIR .. "backups/config-3.json", receipt }) do
            trace[left] = "{}"
            put(lost)
            reboot()
            check(not S.base and rawget(FS, S.CONFIG) == nil and rawget(FS, receipt) == nil, "沒有收據、舊根還有本 MOD 的檔：停下 " .. left)
            trace[left] = nil
        end
        put(lost)
        reboot()
        check(S.base and S.state.revision == 3 and FS[S.CONFIG] == defaultText and rebuilt() and rebuilt().restore == 2
            and rawget(FS, receipt) == nil, "從沒用過舊版的伺服器刪掉設定檔：建預設並指向第 2 版")
        FS[S.CONFIG] = rateJson(51)
        advance(61000)
        check(S.state.revision == 4 and not rebuilt() and rebuiltWarnings() == 0, "手改設定檔後警告消失")
        panelApply('{"schema":1}')
        FS[S.CONFIG] = nil
        reboot()
        check(S.base and S.state.revision == 5 and FS[S.CONFIG] == defaultText and rebuilt() and rebuilt().restore == nil and rebuiltWarnings() == 1,
            "不見的那版本來就是預設：警告但不加修訂、不指版本")
        FS[S.CONFIG] = '{"schema":1}'
        advance(61000)
        check(S.status.ok and S.state.revision == 5 and rebuilt() and rebuilt().restore == nil, "再重存一次：一樣不指版本")
        put({ [S.CONFIG] = rateJson(60) })
        withWriter(function() return nil end, reboot)
        advance(61000)
        reboot()
        check(S.status.ok and S.state.revision == 1 and VehicleZoneDistribution.parkingstall.spawnRate == 60, "只有設定檔、開服時整個資料夾不能寫：恢復後重開照常")
        put({})
        local encodeOld = M.jsonEncode
        M.jsonEncode = function(v, pretty)
            if v == S.cfg and trace[S.CONFIG] == nil then trace[S.CONFIG] = rateJson(69) end
            return encodeOld(v, pretty)
        end
        reboot()
        M.jsonEncode = encodeOld
        check(not S.base and rawget(FS, S.CONFIG) == nil, "沒有收據、開檔前舊根才出現設定：不建預設")
        advance(61000)
        check(S.base and VehicleZoneDistribution.parkingstall.spawnRate == 69 and rawget(FS, receipt) == "1\n", "下輪接手舊根剛出現的設定")
        finishFresh()
        local finishClean = privateStorage({})
        reboot()
        check(S.base and S.state.revision == 1 and rawget(FS, S.CONFIG) and rawget(FS, S.HISTORY), "乾淨安裝只在新根建檔")
        local fresh = FS[S.STATE]
        for p in pairs(FS) do FS[p] = nil end
        FS[S.STATE] = string.gsub(fresh, '"revision":%s*%d+', '"revision": 0')
        local appeared = rateJson(61)
        withReader(function(p, c)
            if p == S.STATE and rawget(FS, S.CONFIG) == nil then FS[S.CONFIG] = appeared end
            return realReader(p, c)
        end, reboot)
        check(FS[S.CONFIG] == appeared and not S.base, "讀整組期間才出現的設定：不被預設檔截斷")
        advance(61000)
        check(VehicleZoneDistribution.parkingstall.spawnRate == 61 and FS[S.CONFIG] == appeared, "下一次輪詢套用新出現的設定")
        for _ = 2, 4 do panelApply(rateJson(60 + _)) end
        local full, fullRev = M.copy(FS), S.state.revision
        for p in pairs(FS) do FS[p] = nil end
        FS[S.CONFIG] = full[S.CONFIG]
        withReader(function(p, c)
            if p == S.CONFIG then for k, v in pairs(full) do FS[k] = v end end
            return realReader(p, c)
        end, reboot)
        check(not S.base and FS[S.STATE] == full[S.STATE] and FS[S.HISTORY] == full[S.HISTORY],
            "讀設定時才部署的整套副檔：本輪不當首次安裝覆寫")
        advance(61000)
        check(S.base and S.state.revision == fullRev and #S.history == #readJson(S.HISTORY), "下輪沿用原修訂")
        local lateOld = {}
        local finishLate = privateStorage(lateOld)
        FS[S.STATE] = string.gsub(fresh, '"revision":%s*%d+', '"revision": 0')
        withReader(function(p, c)
            if p == S.STATE and lateOld[S.CONFIG] == nil then lateOld[S.CONFIG] = rateJson(66) end
            return realReader(p, c)
        end, reboot)
        check(not S.base and rawget(FS, S.CONFIG) == nil, "舊根晚到的設定：本輪不建預設")
        advance(61000)
        check(S.base and VehicleZoneDistribution.parkingstall.spawnRate == 66 and rawget(FS, DIR .. "storage.txt") == "1\n",
            "下輪走接手流程搬入舊根設定")
        finishLate()
        local histOk = FS[S.HISTORY]
        for _, bad in ipairs({ { '"b":%s*%d+', '"b":false' }, { '"k":%s*"param"', '"k":"bogus"' }, { '"b":%s*%d+', '"b":"16"' },
            { '"z":%s*"parkingstall"', '"z":7' },
            { '"p":%s*"spawnRate"', '"p":"enabled"', '"b":%s*%d+', '"b":false', '"a":%s*%d+,', '' } }) do
            FS[S.HISTORY] = histOk
            for i = 1, #bad, 2 do FS[S.HISTORY] = string.gsub(FS[S.HISTORY], bad[i], bad[i + 1], 1) end
            reboot()
            check(not S.base and FS[S.HISTORY] ~= histOk, "變更明細型別不符：整份歷史不收 " .. bad[2])
        end
        FS[S.HISTORY] = histOk
        bootFresh(rateJson(1))
        panelApply(rateJson(2))
        panelApply(rateJson(3))
        local h, revAlias = readJson(S.HISTORY), S.state.revision
        FS[DIR .. "backups/config-" .. h[#h - 1].slot .. ".json"] = '{"schema":1,"zones":{"luxurydealership":{"spawnRate":5}}}'
        reboot()
        local resAlias = S.base and M.ServerNet.handlers.restore(ME, { revision = h[#h - 1].revision })
        check(S.base and S.state.revision == revAlias and resAlias and resAlias.ok == false
            and VehicleZoneDistribution.parkingstall.spawnRate == 3, "舊槽用了現在成為別名的區域：照常開服，還原時才拒收")
        local finishZero = privateStorage({ [S.STATE] = '{"revision":0,"firstSeen":{}}' })
        withWriter(function(p, c, a)
            if p == DIR .. "storage.txt" then FS[S.CONFIG] = rateJson(67) end
            return realWriter(p, c, a)
        end, reboot)
        check(not S.base and FS[S.CONFIG] == rateJson(67), "轉存寫檔期間才出現的設定：不建預設截斷")
        advance(61000)
        check(S.base and VehicleZoneDistribution.parkingstall.spawnRate == 67, "下輪套用新出現的設定")
        for p in pairs(FS) do FS[p] = nil end
        local encode = M.jsonEncode
        M.jsonEncode = function(v, pretty)
            if v == S.cfg and rawget(FS, S.CONFIG) == nil then FS[S.CONFIG] = rateJson(68) end
            return encode(v, pretty)
        end
        reboot()
        M.jsonEncode = encode
        check(not S.base and FS[S.CONFIG] == rateJson(68), "編預設檔時才出現的設定：開檔前再探，不截斷")
        advance(61000)
        check(S.base and VehicleZoneDistribution.parkingstall.spawnRate == 68, "下輪套用編預設檔時才出現的設定")
        for p in pairs(FS) do FS[p] = nil end
        reboot()
        check(S.base and S.state.revision == 1 and rawget(FS, S.CONFIG) ~= nil and rawget(FS, DIR .. "storage.txt") == "1\n",
            "舊根只有首建失敗留下的 state：轉存後建預設設定")
        finishZero()
        finishClean()
    end

    print("情境八之五：備份缺壞、紀錄倒退照常開服並標出少了還原點；停著時說得出原因")
    ;(function() -- 主程式的 local 已接近 200 個上限
        local N = M.ServerNet
        local RECEIPT = DIR .. "storage.txt"
        local function slotOf(rev) return DIR .. "backups/config-" .. (rev % S.BACKUP_SLOTS + 1) .. ".json" end
        local function put(files)
            for p in pairs(FS) do FS[p] = nil end
            for p, text in pairs(files) do FS[p] = text end
        end
        local function same(files)
            for p, text in pairs(files) do
                if rawget(FS, p) ~= text then return false end
            end
            for p in pairs(FS) do
                if files[p] == nil then return false end
            end
            return true
        end
        -- 管理員打開面板時實際收到的回覆
        local function hello()
            local reply, got = N.reply, {}
            N.reply = function(_, cmd, args) got[cmd] = args end
            N.onClientCommand(M.NET_MODULE, "hello", ME, { sync = 1 })
            N.reply = reply
            return got
        end
        local function seen(rev) -- 變更紀錄頁的那一筆（同號取最後一筆）
            local got = {}
            for _, e in ipairs((hello().done or {}).history or {}) do
                if e.revision == rev then got = e end
            end
            return got
        end
        local function problem() return (hello().loadFailed or {}).problem or {} end
        local function restore(rev) return S.base and N.handlers.restore(ME, { revision = rev }) or {} end
        local function rate() return VehicleZoneDistribution.parkingstall.spawnRate end
        local function hiding(path, body)
            withReader(function(p, c)
                if p == path then return nil end
                return realReader(p, c)
            end, body)
        end
        bootFresh(rateJson(1))
        for i = 2, 12 do panelApply(rateJson(i)) end
        local full = M.copy(FS)

        for _, receipt in ipairs({ false, true }) do
            full[RECEIPT] = receipt and "1\n" or nil
            for _, case in ipairs({ { "不見" }, { "空檔", "" }, { "寫到一半", '{"schema":' }, { "內容不合", rateJson(101) }, { "讀不到", full[slotOf(7)], true } }) do
                local label = case[1] .. (receipt and "（搬過舊資料夾）" or "（沒用過舊版）")
                put(full)
                FS[slotOf(7)] = case[2]
                local before = M.copy(FS)
                local function scenario()
                    reboot()
                    check(S.base and S.status.ok and S.state.revision == 12 and rate() == 12 and not S.status.rebuilt,
                        "一份備份" .. label .. "：照常開服套用，不加修訂")
                    check(seen(7).lost and seen(7).slot == nil and seen(8).slot and not seen(8).lost, "只有那一版標少了還原點：" .. label)
                    local reply = restore(7)
                    check(reply.ok == false and reply.reason == "backup" and S.state.revision == 12 and rate() == 12, "少了還原點的不能還原：" .. label)
                    check(FS[slotOf(7)] == before[slotOf(7)] and FS[S.HISTORY] == before[S.HISTORY] and FS[S.STATE] == before[S.STATE],
                        "備份與紀錄原檔不動：" .. label)
                end
                if case[3] then hiding(slotOf(7), scenario) else scenario() end
                FS[slotOf(7)] = full[slotOf(7)]
                reboot()
                check(seen(7).slot and not seen(7).lost and restore(7).ok and rate() == 7, "補回備份後重開就能還原：" .. label)
            end
        end
        full[RECEIPT] = nil

        put(full)
        FS[slotOf(12)] = nil
        reboot()
        check(S.base and S.status.ok and rate() == 12 and S.state.revision == 13 and seen(13).source == "boot" and seen(13).changes == nil
            and seen(12).lost, "目前這版的備份不見：照常套用，多記一筆開服修訂，不拿更舊的版本來比")
        put(full)
        FS[slotOf(3)] = nil
        reboot()
        check(seen(3).lost and not seen(2).lost and seen(2).slot == nil, "保留範圍邊界：第 10 舊的標少了還原點，更舊的只是過期")
        put(full)
        FS[slotOf(7)] = '{"schema":1,"zones":{"luxurydealership":{"spawnRate":5}}}'
        reboot()
        local alias = restore(7)
        check(seen(7).slot and not seen(7).lost and alias.ok == false and alias.errors and alias.reason == nil and seen(7).slot,
            "備份的區域現在是別名：不算壞，還原時照舊列出原因")
        put({ [S.CONFIG] = full[S.CONFIG], [slotOf(7)] = full[slotOf(7)] })
        hiding(slotOf(7), reboot)
        check(not S.base and rawget(FS, S.STATE) == nil, "沒有變更紀錄卻有讀不到的備份：不當第一次安裝")
        hiding(slotOf(7), function()
            check(S.readGroup(DIR, { S.CONFIG, slotOf(7) }) == nil, "沒有指定可以缺的檔（補車足跡）：讀不到仍整組不收")
        end)

        -- 還原當下備份才缺壞：不讓面板誤以為沒事，也不把標記寫進紀錄檔
        put(full)
        reboot()
        FS[slotOf(7)] = nil
        local gone = restore(7)
        local shown
        for _, e in ipairs(gone.history or {}) do if e.revision == 7 then shown = e end end
        check(gone.reason == "backup" and shown and shown.lost and shown.slot == nil and gone.status and gone.revision == 12,
            "開服後備份才不見：還原時回報並附上更新後的紀錄")
        panelApply(rateJson(13))
        check(readJson(S.HISTORY)[7].slot == 8 and readJson(S.HISTORY)[7].lost == nil, "標記只在記憶體，紀錄檔的內容照舊")

        -- 紀錄倒退（0.5.2 時刪過 state.json）：[1..14, 1, 2]
        local function rewound(tail)
            bootFresh(rateJson(1))
            for i = 2, 14 do panelApply(rateJson(i)) end
            local h = M.copy(S.history)
            for _, rev in ipairs(tail or { 1, 2 }) do
                h[#h + 1] = { revision = rev, at = nowMs, source = "panel", user = "admin1", slot = rev % S.BACKUP_SLOTS + 1 }
                FS[slotOf(rev)] = rateJson(40 + rev)
                FS[S.CONFIG] = rateJson(40 + rev)
                FS[S.STATE] = M.jsonEncode({ revision = rev, firstSeen = S.state.firstSeen })
            end
            FS[S.HISTORY] = M.jsonEncode(h)
        end
        rewound()
        reboot()
        check(S.base and S.status.ok and S.state.revision == 2 and rate() == 42 and #S.history == 16, "修訂倒退：照常開服套用，不加修訂、紀錄都留著")
        check(seen(2).slot and seen(1).slot and not seen(1).lost and seen(14).lost and seen(7).lost and seen(14).slot == nil,
            "倒退之後的照常可還原，倒退之前的標少了還原點")
        check(not seen(6).lost and seen(6).slot == nil, "倒退之前、清單上已經超過 10 筆的只算過期")
        check(restore(14).reason == "backup" and restore(5).reason == "backup" and S.state.revision == 2 and rate() == 42, "倒退之前的不能還原")
        FS[slotOf(1)] = "{"
        check(restore(1).reason == "backup" and rate() == 42, "同號時只認最後一筆：備份壞了不往前找舊的那筆")
        FS[slotOf(1)] = rateJson(41)
        reboot()
        check(restore(1).ok and rate() == 41 and S.state.revision == 3, "還原倒退之後的版本：從最後一筆往下編號")
        reboot()
        check(S.base and S.state.revision == 3 and rate() == 41, "重開不變")
        rewound({ 1, 2, 2 })
        reboot()
        check(S.base and S.state.revision == 2 and rate() == 42, "同號連續兩筆也算倒退：照常開服")
        rewound()
        FS[S.HISTORY] = string.gsub(FS[S.HISTORY], '"revision":%s*14', '"revision": 0')
        reboot()
        check(not S.base, "修訂 0 仍不收")
        put(full)
        FS[S.STATE] = string.gsub(FS[S.STATE], '"revision":%s*12', '"revision": 14')
        reboot()
        check(S.state.revision == 15 and seen(6).slot and seen(5).slot == nil and not seen(5).lost, "紀錄漏寫幾筆只是跳號：不標少了還原點")

        -- 搬舊資料夾途中
        local legacy = M.copy(full)
        local finishMove = privateStorage(legacy)
        legacy[slotOf(7)] = nil
        reboot()
        check(S.base and rate() == 12 and rawget(FS, RECEIPT) == "1\n" and rawget(FS, slotOf(7)) == nil and seen(7).lost, "舊資料夾少一份備份：照常搬完")
        for _, bad in ipairs({ "", "{" }) do
            legacy[slotOf(7)] = bad
            put({})
            reboot()
            check(S.base and rate() == 12 and rawget(FS, RECEIPT) == "1\n" and seen(7).lost and legacy[slotOf(7)] == bad
                and rawget(FS, slotOf(8)) == full[slotOf(8)], "舊資料夾有一份壞備份：照常搬完 " .. #bad)
        end
        legacy[slotOf(7)] = full[slotOf(7)]
        put({})
        hiding(slotOf(7), reboot)
        check(not S.base and next(FS) == nil and problem().code == "unreadable" and problem().file == "backups/config-8.json" and problem().old,
            "舊資料夾的備份讀不到：先不搬，指出是哪一個檔")
        put({ [slotOf(7)] = "{" })
        reboot()
        check(not S.base and rawget(FS, RECEIPT) == nil and rawget(FS, slotOf(7)) == "{" and problem().code == "damaged"
            and problem().file == "backups/config-8.json" and not problem().old, "上次搬到一半的殘檔遮住舊資料夾的好備份：停下，不寫收據")
        rewound() -- FS 是新資料夾
        local mixed = { [S.HISTORY] = FS[S.HISTORY], [S.STATE] = FS[S.STATE], [S.CONFIG] = FS[S.CONFIG], [slotOf(2)] = FS[slotOf(2)] }
        put(mixed)
        reboot()
        check(S.base and rate() == 42 and seen(2).slot and seen(1).slot == nil and rawget(FS, slotOf(1)) == nil and legacy[slotOf(1)] == full[slotOf(1)],
            "紀錄倒退過、那個槽只剩舊資料夾那份：分不出是哪一版的，不拿來還原")
        check(rawget(FS, slotOf(9)) == nil and legacy[slotOf(9)] == full[slotOf(9)], "倒退之前那幾版的槽也不搬進新資料夾")
        for k in pairs(legacy) do legacy[k] = nil end
        for k, v in pairs(full) do legacy[k] = v end
        legacy[S.CONFIG] = '{"schema":'
        put({})
        reboot()
        check(not S.base and next(FS) == nil and problem().code == "damaged" and problem().file == "config.json" and problem().old
            and string.find(problem().detail or "", "^line 1:"), "舊資料夾的設定檔壞：先不搬，指出是舊資料夾那份與錯在哪一行")
        legacy[S.CONFIG], legacy[S.STATUS] = full[S.CONFIG], '{"ok":true,"recoveryPending":true}'
        reboot()
        check(not S.base and problem().code == "damaged" and problem().file == "status.json" and problem().old, "舊資料夾有待復原的設定檔：先不搬，指出狀態檔")
        legacy[S.STATUS] = nil
        withWriter(function(q, c, a)
            if q == slotOf(7) then return nil end
            return realWriter(q, c, a)
        end, reboot)
        check(not S.base and problem().code == "migrate" and problem().file == "backups/config-8.json", "搬檔案時寫不進去：指出沒搬成功的檔")
        -- 上次重建寫到一半，唯一的備份還在舊資料夾：先停下，不搬也不寫收據
        for k in pairs(legacy) do legacy[k] = nil end
        legacy[slotOf(3)] = full[slotOf(3)]
        put({ [S.STATE] = full[S.STATE], [S.HISTORY] = full[S.HISTORY], [DIR .. "rebuilding.txt"] = "12\n",
            [S.CONFIG] = M.jsonEncode(M.defaultConfig(), true) .. "\n" })
        local halfway = M.copy(FS)
        reboot()
        check(not S.base and same(halfway) and problem().code == "missing", "接續重建要停下時，還沒開始搬舊資料夾的檔")
        check(string.find(problem().detail or "", "Lua/" .. slotOf(3), 1, true), "唯一的備份還在舊資料夾：提示寫出是舊資料夾那份")
        finishMove()

        -- 設定檔不見又缺備份
        put(full)
        FS[S.CONFIG], FS[slotOf(12)] = nil, nil
        reboot()
        check(S.base and S.status.ok and S.state.revision == 13 and S.status.rebuilt and S.status.rebuilt.restore == 11, "設定檔不見、最近一份備份也不見：建預設並指向前一份好的")
        FS[slotOf(13)] = nil
        reboot()
        check(S.status.ok and S.state.revision == 13 and S.status.rebuilt and S.status.rebuilt.restore == 11, "重建那版的備份又不見：警告還在、不加修訂")
        FS[slotOf(11)] = nil
        local moved = restore(11)
        check(moved.reason == "backup" and S.status.rebuilt.restore == 10 and S.status.warnings[1] == S.status.rebuilt.text
            and string.find(S.status.rebuilt.text, "revision 10", 1, true) and readJson(S.STATUS).rebuilt.restore == 10,
            "警告指的那份備份還原時才發現不見：改指下一份好的")
        put(full)
        FS[S.CONFIG] = nil
        for i = 4, 12 do FS[slotOf(i)] = nil end
        local last = M.copy(FS)
        reboot()
        check(not S.base and same(last) and problem().code == "missing" and problem().file == "config.json"
            and string.find(problem().detail or "", "backups/config-4.json", 1, true), "只剩最舊一份好備份：重建會蓋掉它，停下並指出來")
        FS[S.CONFIG] = FS[slotOf(3)]
        advance(61000)
        check(S.base and rate() == 3, "拿那份備份補回設定檔：下一次重試就恢復")
        -- 會被重建蓋掉的那一槽讀不到：可能就是最後一份好的，不能當成沒有
        local function only(revs, files)
            put(full)
            FS[S.CONFIG] = nil
            for i = 3, 12 do FS[slotOf(i)] = revs[i] end
            for q, text in pairs(files or {}) do FS[q] = text end
            return M.copy(FS)
        end
        local kept = only({ [3] = full[slotOf(3)] })
        hiding(slotOf(3), reboot)
        check(not S.base and same(kept) and problem().code == "unreadable" and problem().file == "backups/config-4.json",
            "只剩一份備份而且讀不到：重建會蓋掉它，停下並指出來")
        only({ [3] = full[slotOf(3)], [4] = full[slotOf(4)] })
        hiding(slotOf(3), reboot)
        check(S.base and S.state.revision == 13 and S.status.rebuilt and S.status.rebuilt.restore == 4, "還有別份好備份：讀不到的那一槽照常輪替")
        kept = only({ [3] = full[slotOf(3)], [4] = full[slotOf(4)] })
        hiding(slotOf(4), reboot)
        check(not S.base and same(kept) and problem().file == "config.json" and string.find(problem().detail or "", "backups/config-4.json", 1, true),
            "另一份備份讀不到：不能當成退路，保住讀得到的那份")
        -- 備份的區域現在是別名：還原得改檔，比不上能直接用的那份
        local aliased = '{"schema":1,"zones":{"luxurydealership":{"spawnRate":5}}}'
        kept = only({ [3] = full[slotOf(3)], [4] = aliased })
        reboot()
        check(not S.base and same(kept) and string.find(problem().detail or "", "backups/config-4.json", 1, true)
            and not string.find(problem().detail, "correct", 1, true), "另一份備份要改過才能用：保留能直接用的那份")
        kept = only({ [3] = aliased })
        reboot()
        check(not S.base and same(kept) and string.find(problem().detail or "", "correct", 1, true), "只剩要改過才能用的備份：也不蓋掉，提示要先修正")
        only({ [3] = aliased, [4] = full[slotOf(4)] })
        reboot()
        check(S.base and S.status.rebuilt and S.status.rebuilt.restore == 4, "還有能直接用的備份：照常重建")
        -- 上次重建寫到一半中斷，重開接續時也一樣
        local defaultText = M.jsonEncode(M.defaultConfig(), true) .. "\n"
        for _, cut in ipairs({ "", string.sub(defaultText, 1, 9), defaultText }) do
            kept = only({ [3] = full[slotOf(3)] }, { [S.CONFIG] = cut, [DIR .. "rebuilding.txt"] = "12\n" })
            reboot()
            check(not S.base and same(kept) and string.find(problem().detail or "", "backups/config-4.json", 1, true),
                "接續上次沒寫完的重建（" .. #cut .. " 字）：只剩一份好備份時停下，不蓋掉它")
        end
        kept = only({ [4] = full[slotOf(4)] }, { [S.CONFIG] = defaultText, [DIR .. "rebuilding.txt"] = "12\n",
            [S.STATE] = string.gsub(full[S.STATE], '"revision":%s*12', '"revision": 13') })
        reboot()
        check(not S.base and same(kept) and string.find(problem().detail or "", "backups/config-5.json", 1, true), "重建只差紀錄沒寫成就中斷：再加一版會蓋掉的那份也保住")
        kept = only({ [12] = full[slotOf(12)] }, { [S.CONFIG] = "", [DIR .. "rebuilding.txt"] = "12\n" })
        hiding(DIR .. "rebuilding.txt", reboot)
        check(not S.base and same(kept) and problem().code == "unreadable" and problem().file == "rebuilding.txt", "重建的進度記號讀不到：指出是哪一個檔")
        -- 寫完備份但讀回失敗的那版不記槽號，檔案卻可能是完整的
        kept = only({ [3] = full[slotOf(3)] }, { [S.HISTORY] = string.gsub(full[S.HISTORY], '"slot":%s*4', '"slotless": 4') })
        check(kept[S.HISTORY] ~= full[S.HISTORY], "（前提）第 3 版沒有槽號")
        reboot()
        check(not S.base and same(kept) and string.find(problem().detail or "", "backups/config-4.json", 1, true), "紀錄沒記到的備份檔：重建會蓋掉它，也停下")
        -- 只剩的那份就是預設：重建不會少掉任何東西，停下反而解不開（照提示複製回去仍像沒寫完的重建）
        only({ [3] = defaultText }, { [S.CONFIG] = "", [DIR .. "rebuilding.txt"] = "12\n" })
        reboot()
        check(S.base and S.state.revision == 13 and S.status.rebuilt ~= nil, "只剩的備份就是預設：照常接續重建")
        kept = only({ [3] = full[slotOf(3)], [4] = defaultText })
        reboot()
        check(not S.base and same(kept), "別份備份只是預設：不能代替服主改過的那份")
        only({ [3] = full[slotOf(3)], [12] = defaultText })
        reboot()
        check(S.base and S.state.revision == 12 and rawget(FS, slotOf(3)) == full[slotOf(3)], "不見的那版本來就是預設：不加修訂、蓋不到舊備份，照常開服")
        put(full)
        FS[S.CONFIG] = nil
        for i = 5, 12 do FS[slotOf(i)] = nil end
        reboot()
        FS[S.CONFIG], FS[slotOf(13)] = nil, nil
        reboot()
        check(S.base and S.state.revision == 13 and S.status.rebuilt and S.status.rebuilt.restore == 4 and FS[slotOf(4)] == full[slotOf(4)],
            "重建過又刪一次、只剩一份好備份：不加修訂就不會蓋掉它，照常開服")
        put(full)
        FS[S.CONFIG] = nil
        for i = 3, 12 do FS[slotOf(i)] = "{" end
        reboot()
        check(S.base and S.status.ok and S.status.rebuilt and S.status.rebuilt.restore == nil, "一份好備份都不剩：沒有東西會被蓋掉，照常建預設")

        -- 停著的時候面板拿得到原因；只有檔名，沒有伺服器路徑；沒權限的人拿不到
        for _, case in ipairs({
            { S.HISTORY, "", "damaged", "history.json" }, { S.STATE, "{", "damaged", "state.json" },
            { S.HISTORY, '[{"revision":0,"at":1,"source":"boot","user":""}]', "damaged", "history.json" },
            { S.STATE, nil, "missing", "state.json" }, { S.HISTORY, nil, "missing", "history.json" }, { S.STATE, full[S.STATE], "unreadable", "state.json" },
            { RECEIPT, "2", "damaged", "storage.txt" },
        }) do
            put(full)
            FS[case[1]] = case[2]
            local function look()
                reboot()
                local got = problem()
                check(not S.base and got.code == case[3] and got.file == case[4] and not got.old, "停著時說得出原因：" .. case[3] .. " " .. case[4])
                check(got.code and not string.find(M.jsonEncode(got), "fixture", 1, true) and not string.find(M.jsonEncode(got), "mod_storage", 1, true),
                    "原因裡沒有伺服器路徑：" .. case[3] .. " " .. case[4])
                admin = false
                local other = hello()
                admin = true
                check(other.denied and not other.loadFailed and not other.denied.problem, "沒權限的人只拿到拒絕：" .. case[3])
            end
            if case[3] == "unreadable" then hiding(case[1], look) else look() end
            put(full)
            advance(61000)
            check(S.base and hello().done and S.loadProblem == nil, "修好後一分鐘內恢復：" .. case[3] .. " " .. case[4])
        end

        -- 設定檔壞掉：開服時沒有任何設定生效，和執行中改壞（舊設定還在）要分得出來
        bootFresh("{ broken")
        check(S.base and not S.status.ok and S.status.fallback and readJson(S.STATUS).fallback, "開服設定檔壞：狀態標明目前沒有設定生效")
        FS[S.CONFIG] = '{ "zones": '
        advance(61000)
        check(not S.status.ok and S.status.fallback, "又改成另一份壞檔：仍沒有設定生效")
        FS[S.CONFIG] = rateJson(30)
        advance(61000)
        check(S.status.ok and not S.status.fallback and rate() == 30, "修好後套用，標記消失")
        FS[S.CONFIG] = "{\n broken"
        advance(61000)
        check(not S.status.ok and not S.status.fallback and rate() == 30, "執行中改壞：舊設定還在，不標沒有設定生效")
        local refused = N.handlers.apply(ME, { config = { schema = 1 } })
        check(refused.reason == "invalidFile" and refused.errors and string.find(refused.errors[1], "^line 2:"), "壞檔擋下套用時附上錯在哪一行")

        -- 執行中設定檔讀不到：和「被拒收」分開記，讀回來時各歸各
        hiding(S.CONFIG, function() advance(61000) end)
        check(S.status.unreadable and not S.status.ok and rate() == 30, "壞檔又讀不到：兩件事都記著")
        advance(61000)
        check(not S.status.unreadable and not S.status.ok and string.find(S.status.errors[1], "^line 2:"), "讀回同一份壞檔：不能當成修好了")
        put(full)
        reboot()
        local rev = S.state.revision
        hiding(S.CONFIG, function()
            advance(61000)
            check(S.status.unreadable and S.status.ok and readJson(S.STATUS).unreadable and rate() == 12 and S.state.revision == rev,
                "執行中讀不到設定檔：設定照舊，狀態看得到")
            check(N.handlers.apply(ME, { config = { schema = 1 } }).reason == "unreadable", "讀不到時面板套用：說是讀不到，不說寫入失敗")
        end)
        advance(61000)
        check(not S.status.unreadable and S.status.ok and not readJson(S.STATUS).unreadable and S.state.revision == rev, "讀得到又沒變：標記消失、不加修訂")
        FS[S.CONFIG] = nil
        advance(61000)
        check(S.status.unreadable and S.status.ok and rate() == 12 and rawget(FS, S.CONFIG) == nil, "執行中設定檔不見：同樣看得到，不自己補檔")
        local _, err = M.jsonDecode('{\n"a": 1\n"b": 2\n}')
        check(string.find(err, "^line [23]:") and not string.find(err, "\n", 1, true), "JSON 錯誤只有一行：面板單行顯示不會溢出")
    end)()

    -- 還原進入前的完整環境
    getFileWriter, getFileReader, M.build, VehicleType.Reset, print = realWriter, realReader, realBuild, realReset, realPrint
    for k in pairs(FS) do FS[k] = nil end
    for k, v in pairs(snapFS) do FS[k] = v end
    S.base, S.cfg, S.state, S.history, S.status = snapS.base, snapS.cfg, snapS.state, snapS.history, snapS.status
    S.info, S.lastText, S.nextPoll, S.notify = snapS.info, snapS.lastText, snapS.nextPoll, snapS.notify
    VehicleZoneDistribution = snapDist
    resets, nowMs, admin = snapResets, snapNow, snapAdmin
end

print("情境九：JSON 編解碼往返")
for _, v in ipairs({ 0.0000001, 0.99999999, 1.0000001, 0.12345678 }) do
    local encoded = M.jsonEncode(v)
    check(not encoded:match("%.$") and M.jsonDecode(encoded) == v, "小數不變成 0 或以小數點結尾：" .. encoded)
end
local round = M.jsonDecode(M.jsonEncode({ a = { 1, 2 }, b = "中文\n\"x\"", c = 0.25, d = {} }, true))
check(round and round.a[2] == 2 and round.b == "中文\n\"x\"" and round.c == 0.25, "縮排輸出可解回原值")

print("情境十：沒有權限的人拿不到資料也不能套用")
freshDistribution()
FS[DIR .. "config.json"] = "{}"
S.base = nil
fire("OnInitGlobalModData", false)
local Cl = M.Client
local N = M.ServerNet
N.ZONE_BATCH, N.VEHICLE_BATCH = 2, 2 -- 小批次，確保多段組裝真的被走到
admin = false
sent = {}
Cl.request()
check(sent[1] == "denied" and #sent == 1 and Cl.data == nil, "非管理員只收到 denied")
check(Cl.loading == nil, "重新載入被拒就結束載入，不卡在「載入中」")
local revBefore = readJson(DIR .. "status.json").revision
Cl.data = { revision = revBefore }
Cl.draft = { zones = { parkingstall = { spawnRate = 99 } } }
Cl.apply(revBefore)
check(readJson(DIR .. "status.json").revision == revBefore and VehicleZoneDistribution.parkingstall.spawnRate == nil, "非管理員送套用也被伺服器拒絕")
Cl.data, Cl.draft = nil, nil

print("情境十一：管理員分批收到完整快照")
admin = true
sent = {}
Cl.request()
local zoneMsgs = 0
for _, c in ipairs(sent) do if c == "zones" then zoneMsgs = zoneMsgs + 1 end end
local zoneCount = 0
for _ in pairs(Cl.data.base.zones) do zoneCount = zoneCount + 1 end
check(zoneMsgs == 2 and zoneCount == 4 and Cl.data.base.aliasOf.business2 == "business", "區域分批送達並組回別名（" .. zoneMsgs .. " 批）")
check(Cl.data.catalog["MilPack.M35"].display == "MilPack.M35" and Cl.data.catalog["Base.CarNormal"].display == "Chevalier Nyala", "客戶端用自己的語言翻譯車名，缺翻譯退回 script 名")
check(Cl.data.revision == S.state.revision and #Cl.changes() == 0, "草稿等於伺服器設定")
check(Cl.data.loadedAt == getTimestampMs(), "快照記下載入時間 loadedAt")

print("情境十一之二：快照倒序、交錯、重複與中途失敗")
do
    local orig, packets = N.reply, {}
    local oldData, oldDraft, oldLatest = Cl.data, Cl.draft, Cl.latest
    Cl.data, Cl.draft, Cl.latest = nil, nil, nil
    N.reply = function(_, cmd, args) packets[#packets + 1] = { cmd, deepcopy(args) } end
    Cl.request()
    local first = Cl.loading.sync
    N.reply = orig
    Cl.handlers.changed({ ok = true, revision = S.state.revision })
    check(not Cl.loading and Cl.data and Cl.data.revision == S.state.revision, "第一次載入途中有更新，改收新的完整資料")
    Cl.handlers.denied({ cmd = "hello", sync = first })
    Cl.data, Cl.draft, Cl.latest = oldData, oldDraft, oldLatest
    packets = {}
    N.reply = function(_, cmd, args) packets[#packets + 1] = { cmd, deepcopy(args) } end
    local function deliver(i)
        local p = packets[i]
        Cl.onServerCommand(M.NET_MODULE, p[1], p[2])
    end
    local old = Cl.data
    Cl.request()
    local n = #packets
    Cl.request()
    N.reply = orig
    local last = #packets
    deliver(last) -- done 早於 begin
    deliver(n + 1)
    for i = 1, n do deliver(i) end
    Cl.handlers.denied({ cmd = "hello", sync = packets[1][2].sync })
    Cl.handlers.loadFailed({ cmd = "hello", sync = packets[1][2].sync })
    for i = last - 1, n + 3, -1 do deliver(i); deliver(i) end
    check(Cl.loading and Cl.data == old, "前一輪完整回覆、拒絕或重複批次都不能讓缺一批的快照結束")
    deliver(n + 2)
    check(not Cl.loading and Cl.data ~= old and Cl.data.base.aliasOf.business2 == "business"
        and Cl.data.base.zones.police.special and Cl.data.catalog["MilPack.M35"], "最後一批補齊才安裝，特殊區與目錄都在")
    old = Cl.data
    deliver(n + 1)
    deliver(last)
    check(Cl.data == old and not Cl.loading, "完成後才到的重複 begin 和 done 不重開載入")
    packets = {}
    N.reply = function(_, cmd, args) packets[#packets + 1] = { cmd, deepcopy(args) } end
    Cl.request()
    N.reply = orig
    for i = #packets, 1, -1 do deliver(i) end
    check(not Cl.loading and Cl.data ~= old and Cl.data.base.zones.parkingstall and Cl.data.catalog["Base.CarNormal"],
        "整份倒序，begin 最後到也組得起來")
    old = Cl.data
    local base, events = S.base, {}
    local function listen(ev, args) events[ev] = args end
    Cl.on(listen)
    S.base = nil
    Cl.request()
    S.base = base
    check(events.loadFailed and not Cl.loading and Cl.data == old and not events.applyResult, "開服初期只結束載入，保留上次完整資料")
    events.loadFailed = nil
    local hello = N.handlers.hello
    N.handlers.hello = function(player, args)
        N.reply(player, "begin", { sync = args.sync, zones = 1, vehicles = 0 })
        error("private diagnostic")
    end
    Cl.request()
    N.handlers.hello = hello
    check(events.loadFailed and not Cl.loading and Cl.data == old and not events.loadFailed.errors, "begin 之後伺服器出錯也能結束，診斷不傳給玩家")
    local apply, spawn = S.applyText, N.handlers.spawn
    S.applyText = function() error("private diagnostic") end
    N.handlers.spawn = S.applyText
    Cl.setParam("parkingstall", "spawnRate", 23)
    Cl.apply(nil)
    S.applyText = apply
    check(events.applyResult and not events.applyResult.ok and events.applyResult.reason == "command" and not events.applyResult.errors
        and not Cl.applying and Cl.paramOf("parkingstall", "spawnRate") == 23, "套用丟例外仍保留編輯、解除等待、不洩漏診斷")
    events.applyResult = nil
    Cl.spawn("Base.CarNormal", 0)
    N.handlers.spawn = spawn
    check(events.spawnResult and not events.spawnResult.ok and not events.applyResult, "生成指令失敗不冒充套用回覆")
    Cl.off(listen)
    Cl.discard()
end

print("情境十一之三：大型快照、失聯和遲到的寫入結果")
do
    local data, packets, send = Cl.data, {}, sendServerCommand
    local oldStatus, oldSend = S.status, Cl.send
    local notice = string.rep("abc", 12000)
    S.status = { warnings = { notice }, ok = true, revision = S.state.revision }
    sendServerCommand = function(p, module, cmd, args)
        assert(M.fitsCommand(args))
        if cmd == "part" then packets[#packets + 1] = args else send(p, module, cmd, args) end
    end
    Cl.request()
    S.status, sendServerCommand = oldStatus, send
    check(#packets > 1 and Cl.loading and Cl.data == data, "單一字串超過 short：拆成多包，收齊前不換資料")
    for i = #packets, 2, -1 do Cl.handlers.part(packets[i]); Cl.handlers.part(packets[i]) end
    check(Cl.loading and Cl.data == data, "大型快照的末片先到與重複不會提早完成")
    Cl.handlers.part(packets[1])
    check(not Cl.loading and Cl.data.status.warnings[1] == notice, "大字串逐片重組後沒有截斷")
    local events = {}
    local function listen(ev, a) events[ev] = a end
    Cl.on(listen)
    Cl.send = function() end
    Cl.request()
    advance(30001)
    Cl.checkTimeout()
    check(events.loadFailed and not Cl.loading and Cl.data.status.warnings[1] == notice, "快照缺批次逾時，保留可用的舊資料")
    local isClient0, writes, rev = isClient, 0, S.state.revision
    isClient = function() return true end
    Cl.send = function(cmd) if cmd == "apply" then writes = writes + 1 end end
    local vehicles = {}
    for i = 1, 30000 do vehicles["ExampleVehiclePack.SampleCar" .. i] = i end
    Cl.draft.zones.parkingstall = { weights = vehicles }
    Cl.apply(nil)
    check(not Cl.applying and writes == 0 and events.applyResult.reason == "size"
        and Cl.draft.zones.parkingstall.weights["ExampleVehiclePack.SampleCar30000"] == 30000, "大型多人草稿不送出超過緩衝區的命令且保留內容")
    isClient = isClient0
    Cl.discard()
    Cl.setParam("parkingstall", "spawnRate", 23)
    Cl.apply(nil)
    local first = Cl.applying.sync
    Cl.send = oldSend
    advance(30001)
    Cl.checkTimeout()
    check(not Cl.applying and writes == 1 and events.applyResult.reason == "timeout" and Cl.data.revision == rev
        and Cl.paramOf("parkingstall", "spawnRate") == 23 and Cl.hasChanges(), "逾時查詢現況，不重送寫入，不丟草稿")
    Cl.send = function() end
    Cl.apply(nil)
    local second = Cl.applying.sync
    Cl.handlers.applyResult({ ok = false, sync = first, reason = "command" })
    Cl.handlers.denied({ cmd = "apply", sync = first })
    check(Cl.applying and Cl.applying.sync == second and events.applyResult.reason == "timeout", "舊封包不能結束下一次套用")
    Cl.handlers.denied({ cmd = "apply", sync = second })
    Cl.send = oldSend
    Cl.off(listen)
    Cl.discard()
end

print("情境十二：面板編輯後套用，伺服器寫檔並記錄是誰改的")
Cl.setWeight("parkingstall", "Base.CarNormal", 55)
Cl.setParam("parkingstall", "spawnRate", 40)
Cl.setEnabled("MilPack.M35", false)
check(#Cl.changes() == 3, "草稿記錄三項變更（" .. #Cl.changes() .. "）")
local eff = Cl.effective()
check(eff.parkingstall.vehicles["MilPack.M35"] == nil and eff.parkingstall.vehicles["Base.CarNormal"].spawnChance == 55, "客戶端即時算出套用後結果")
Cl.setWeight("parkingstall", "Base.SmallCar", 15)
check(#Cl.changes() == 3, "改回原始權重不算變更")
-- 逐項撤銷（M.revert／C.revert）：三項逐一撤銷，變更數 3→2→1→0，其他項不變
do
    local revList = Cl.changes()
    local byKind = {}
    for _, e in ipairs(revList) do byKind[e.k] = e end
    check(Cl.revert(byKind.weight) and #Cl.changes() == 2 and Cl.weightOf("parkingstall", "Base.CarNormal") == 20
        and Cl.paramOf("parkingstall", "spawnRate") == 40 and not Cl.isEnabled("MilPack.M35"),
        "逐項撤銷第 1 項（weight）：變更數降為 2，其餘兩項不變")
    check(Cl.revert(byKind.param) and #Cl.changes() == 1 and Cl.paramOf("parkingstall", "spawnRate") == M.PARAM_DEFAULTS.spawnRate
        and not Cl.isEnabled("MilPack.M35"),
        "逐項撤銷第 2 項（param）：變更數降為 1，最後一項不變")
    check(Cl.revert(byKind.vehicle) and #Cl.changes() == 0 and Cl.isEnabled("MilPack.M35")
        and Cl.draft.zones.parkingstall == nil and Cl.draft.vehicles["MilPack.M35"] == nil,
        "逐項撤銷第 3 項（vehicle.enabled）：變更數歸 0，空子表一併移除")
    -- 其餘種類與直接寫 raw（vehicle.enabled = true 不能因 newVehicles 改成 keep 而變成 nil）
    local rRaw = { schema = 1, newVehicles = "disable", sources = { MilPack = { multiplier = 2 } },
        vehicles = { ["MilPack.Scout"] = { enabled = true, multiplier = 1.5 } },
        zones = { parkingstall = { skins = { ["Base.CarNormal"] = 2 } } },
        respawn = { enabled = true, unseenHours = 72 } }
    local rDraft = M.copy(rRaw)
    rDraft.newVehicles = "keep"
    rDraft.respawn = nil
    rDraft.sources.MilPack = nil
    rDraft.vehicles["MilPack.Scout"] = { enabled = false, multiplier = 3 }
    rDraft.zones.parkingstall.skins["Base.CarNormal"] = 1
    local rDiff = M.changes(rRaw, rDraft)
    check(#rDiff == 7, "（前提）7 種變更同時存在（" .. #rDiff .. "）")
    for _, e in ipairs(rDiff) do M.revert(rDraft, e) end
    check(#M.changes(rRaw, rDraft) == 0 and rDraft.vehicles["MilPack.Scout"].enabled == true
        and rDraft.vehicles["MilPack.Scout"].multiplier == 1.5 and rDraft.respawn.unseenHours == 72
        and rDraft.zones.parkingstall.skins["Base.CarNormal"] == 2,
        "M.revert 覆蓋全種類，且 vehicle.enabled 直接寫回 raw 的 true（不走 setEnabled）")
    -- 撤銷為預設時移除鍵與空表
    local rClean = { schema = 1, newVehicles = "keep", sources = { MilPack = { multiplier = 0.5 } },
        vehicles = { ["MilPack.M35"] = { multiplier = 2 } },
        zones = { parkingstall = { skins = { ["Base.CarNormal"] = 1 } } },
        respawn = { enabled = true } }
    for _, e in ipairs(M.changes(M.toRaw(M.defaultConfig()), rClean)) do M.revert(rClean, e) end
    check(rClean.sources.MilPack == nil and rClean.vehicles["MilPack.M35"] == nil and rClean.zones.parkingstall == nil and rClean.respawn == nil,
        "M.revert 回到預設時清除覆寫鍵與空表")
end
-- 重新做原本的三項編輯並套用
Cl.setWeight("parkingstall", "Base.CarNormal", 55)
Cl.setParam("parkingstall", "spawnRate", 40)
Cl.setEnabled("MilPack.M35", false)
local rev0 = S.state.revision
local draftGap = true
Cl.on(function(ev) if ev == "applyResult" and Cl.draft == nil then draftGap = false end end)
Cl.apply(nil)
check(draftGap and Cl.applying == nil, "套用後到新快照送達前草稿一直存在，完成後清掉 applying")
check(S.state.revision == rev0 + 1 and live("parkingstall")["Base.CarNormal"].spawnChance == 55 and VehicleZoneDistribution.parkingstall.spawnRate == 40, "伺服器套用面板的設定")
local rev12 = S.state.revision
local disk = M.jsonDecode(FS[DIR .. "config.json"])
check(disk.zones.parkingstall.weights["Base.CarNormal"] == 55 and disk.vehicles["MilPack.M35"].enabled == false, "config.json 寫入面板的設定")
local hist = readJson(DIR .. "history.json")
check(hist[#hist].source == "panel" and hist[#hist].user == "admin1" and hist[#hist].revision == rev0 + 1, "變更紀錄記下來源與操作者")
local found = {}
for _, c in ipairs(hist[#hist].changes or {}) do
    found[c.k .. "|" .. tostring(c.z) .. "|" .. tostring(c.s) .. "|" .. tostring(c.p)] = c.b
end
check(hist[#hist].changeCount == 3 and found["weight|parkingstall|Base.CarNormal|nil"] == 55 and found["param|parkingstall|nil|spawnRate"] == 40
    and found["vehicle|nil|MilPack.M35|enabled"] == false, "變更紀錄逐項記下改了什麼（車名含點也完整保留）")
check(Cl.data.revision == rev0 + 1 and #Cl.changes() == 0, "套用後重新載入，沒有殘留的未套用變更")
local resetsNow = resets
advance(61000)
check(resets == resetsNow, "面板寫的檔不會被輪詢當成外部修改再套一次")

print("情境十三：編輯期間檔案被外部修改 → 提示過期，覆寫必須綁看過的修訂（★2）")
Cl.setWeight("parkingstall", "Base.CarNormal", 77)
local cfgNow = M.jsonDecode(FS[DIR .. "config.json"])
cfgNow.zones.police = { spawnRate = 5 }
writeConfig(cfgNow)
advance(61000)
check(Cl.stale == S.state.revision and Cl.weightOf("parkingstall", "Base.CarNormal") == 77, "外部修改只提示，不蓋掉編輯中的草稿")
local results = {}
Cl.on(function(ev, a) if ev == "applyResult" then results[#results + 1] = a end end)
Cl.apply(nil)
check(results[1] and results[1].stale == true and live("parkingstall")["Base.CarNormal"].spawnChance == 55, "未綁新修訂前（apply(nil)）拒絕覆寫")
Cl.send("apply", { force = true, base = Cl.draftBase, config = Cl.draft })
check(results[2] and results[2].stale == true and live("parkingstall")["Base.CarNormal"].spawnChance == 55, "直接送 force=true 加舊 base 仍回 stale（伺服器已移除 force）")
local oldSeen = Cl.latest
cfgNow = M.jsonDecode(FS[DIR .. "config.json"])
cfgNow.zones.police = { spawnRate = 12 }
writeConfig(cfgNow)
local unpolled = FS[S.CONFIG]
Cl.apply(oldSeen)
check(results[3] and results[3].stale == true and results[3].revision == oldSeen + 1 and FS[S.CONFIG] == unpolled
    and VehicleZoneDistribution.police.spawnRate == 12 and live("parkingstall")["Base.CarNormal"].spawnChance == 55,
    "送出前檔案剛改、還沒輪詢到：保留外部內容並拒絕舊的 seen")
Cl.apply(Cl.latest)
check(results[4] and results[4].ok and live("parkingstall")["Base.CarNormal"].spawnChance == 77, "送目前看過的修訂（apply(Cl.latest)）成功覆寫")

print("情境十四：面板送來無效設定不會寫檔，也不蓋掉檔案狀態")
local nr14 = #results
local diskBefore = FS[DIR .. "config.json"]
local statusBefore = FS[DIR .. "status.json"]
Cl.draft.zones.parkingstall.spawnRate = 500
Cl.apply(nil)
check(results[nr14 + 1] and results[nr14 + 1].ok == false and #results[nr14 + 1].errors == 1, "回報錯誤給送出的人")
check(FS[DIR .. "config.json"] == diskBefore and FS[DIR .. "status.json"] == statusBefore, "config.json 與 status.json 都沒被改")
Cl.discard()
check(#Cl.changes() == 0, "放棄變更回到伺服器設定")

print("情境十五：還原到舊修訂")
local nr15 = #results
Cl.restore(rev12)
check(results[nr15 + 1] and results[nr15 + 1].ok and Cl.applying == nil and live("parkingstall")["Base.CarNormal"].spawnChance == 55, "還原後生效的是舊修訂的設定")
check(readJson(DIR .. "history.json")[#readJson(DIR .. "history.json")].source == "restore", "還原也記進變更紀錄")
Cl.restore(S.state.revision - 10)
check(results[nr15 + 2] and results[nr15 + 2].ok == false and Cl.applying == nil, "超過保留範圍的修訂拒絕還原")
do
    local rev = S.state.revision
    local file = M.copy(Cl.data.config)
    file.zones.police = { spawnRate = 24 }
    writeConfig(file)
    local external = FS[S.CONFIG]
    Cl.restore(rev - 1)
    local reply = results[nr15 + 3]
    check(reply.stale and reply.cmd == "restore" and S.state.revision == rev + 1
        and FS[S.CONFIG] == external and VehicleZoneDistribution.police.spawnRate == 24, "還原也不能蓋掉尚未輪詢的檔案")
    Cl.request()
    local bad = '{"schema":1, "zones":'
    FS[S.CONFIG] = bad
    Cl.setParam("police", "spawnRate", 63)
    Cl.apply(nil)
    check(results[#results].reason == "invalidFile" and FS[S.CONFIG] == bad and S.state.revision == rev + 1
        and Cl.paramOf("police", "spawnRate") == 63, "手改檔語法錯誤：面板不能蓋掉原檔，保留草稿")
    Cl.discard()
    local count = #results
    Cl.restore(rev)
    check(#results == count + 1 and results[#results].reason == "invalidFile" and FS[S.CONFIG] == bad,
        "上次輪詢已拒收的檔案：還原也不能蓋掉")
    FS[S.CONFIG] = external
    advance(61000)
    check(S.status.ok and VehicleZoneDistribution.police.spawnRate == 24, "修好檔案後恢復套用")
    Cl.request()
    rev = S.state.revision
    local slot = DIR .. "backups/config-" .. ((rev - 1) % S.BACKUP_SLOTS + 1) .. ".json"
    local kept = FS[slot]
    FS[slot] = nil
    Cl.restore(rev - 1)
    local h = Cl.data.history
    check(results[#results].reason == "backup" and Cl.data.revision == rev and h[#h - 1].revision == rev - 1 and h[#h - 1].lost and not h[#h - 1].slot
        and Cl.applying == nil, "還原時備份才不見：面板那一版立刻改成少了還原點")
    FS[slot] = kept
    -- 開著面板時設定檔不見、又放回同一份：不必重新整理就看得到，草稿不動
    local shown = 0
    local function listen(ev) if ev == "status" then shown = shown + 1 end end
    Cl.on(listen)
    Cl.setWeight("parkingstall", "Base.CarNormal", 66)
    local text = FS[S.CONFIG]
    for _ = 1, 2 do
        FS[S.CONFIG] = nil
        advance(61000)
        check(Cl.data.status.unreadable and Cl.data.status.ok and shown % 2 == 1, "設定檔不見：開著的面板馬上知道")
        FS[S.CONFIG] = text
        advance(61000)
        check(not Cl.data.status.unreadable and Cl.data.status.ok and shown % 2 == 0 and Cl.data.revision == rev, "放回同一份：開著的面板馬上恢復")
    end
    check(Cl.weightOf("parkingstall", "Base.CarNormal") == 66 and not Cl.stale and not Cl.loading, "這兩個通知不動草稿")
    -- 草稿已經過期時也看得到
    local newer = M.jsonDecode(text)
    newer.sources = { [M.VANILLA] = { multiplier = 3 } }
    writeConfig(newer)
    advance(61000)
    text = FS[S.CONFIG]
    FS[S.CONFIG] = nil
    advance(61000)
    check(Cl.stale == S.state.revision and Cl.data.status.unreadable, "草稿過期時設定檔不見：照樣看得到")
    FS[S.CONFIG] = text
    advance(61000)
    check(Cl.stale == S.state.revision and not Cl.data.status.unreadable, "草稿過期時放回來：照樣恢復")
    Cl.discard()
    -- 回覆沒有先後保證：變化之前組好的快照或失敗回覆晚到，不能把提示洗掉
    local realDone, realResult = Cl.handlers.done, Cl.handlers.applyResult
    Cl.handlers.done = function(a)
        Cl.handlers.done = realDone
        FS[S.CONFIG] = nil
        advance(61000)
        realDone(a)
    end
    Cl.request()
    check(Cl.data.status.unreadable and not Cl.loading, "快照在路上時設定檔不見：以後來的為準")
    FS[S.CONFIG] = text
    advance(61000)
    rev = S.state.revision
    Cl.setWeight("parkingstall", "Base.CarNormal", 67)
    Cl.handlers.applyResult = function(a)
        Cl.handlers.applyResult = realResult
        FS[S.CONFIG] = nil
        advance(61000)
        realResult(a)
    end
    local realWriter = getFileWriter
    getFileWriter = function(q, c, a) if q ~= S.CONFIG then return realWriter(q, c, a) end end
    Cl.apply(nil)
    getFileWriter = realWriter
    check(S.state.revision == rev and Cl.data.status.unreadable, "套用失敗的回覆晚到：不把設定檔不見的提示洗掉")
    FS[S.CONFIG] = text
    advance(61000)
    Cl.discard()
    Cl.handlers.changed({ ok = false, source = "file", revision = Cl.data.revision - 1, errors = { "old" }, unreadable = true })
    check(Cl.data.status.ok and not Cl.data.status.unreadable, "較舊修訂的通知晚到：不蓋掉現況")
    FS[S.CONFIG] = nil
    advance(61000)
    Cl.handlers.changed({ ok = false, source = "file", revision = Cl.data.revision, errors = { "cannot read state.json" }, unreadable = true })
    check(Cl.data.status.unreadable and #Cl.data.status.errors == 1, "設定檔不見時又有套用被拒：兩件事都看得到")
    FS[S.CONFIG] = text
    advance(61000)
    -- 不見又放回來的兩個通知倒序到
    Cl.handlers.changed({ ok = true, source = "read", revision = Cl.data.revision })
    Cl.handlers.changed({ ok = true, source = "read", revision = Cl.data.revision, unreadable = true })
    check(not Cl.data.status.unreadable, "兩個通知倒序到：以伺服器現況為準")
    -- 倒序的兩個通知中間夾一份較早的快照：每個通知和當下的標記都相同，仍要再確認
    FS[S.CONFIG] = nil
    advance(61000)
    Cl.data.status.unreadable = nil
    Cl.handlers.changed({ ok = true, source = "read", revision = Cl.data.revision })
    check(Cl.data.status.unreadable, "通知和手上的標記相同時也再確認一次")
    FS[S.CONFIG] = text
    advance(61000)
    -- 只是讀不讀得到變了：不重送錯誤明細（可能大到封包放不下，被縮成沒有內容的一份）
    local notified, realNotify = nil, S.notify
    S.notify = function(ok, source, errors) notified = { source = source, errors = errors } realNotify(ok, source, errors) end
    FS[S.CONFIG] = "{ broken"
    advance(61000)
    FS[S.CONFIG] = nil
    advance(61000)
    check(Cl.data.status.unreadable and not Cl.data.status.ok and #Cl.data.status.errors > 0, "壞檔又不見：拒收的錯誤還在，另外標讀不到")
    check(notified and notified.source == "read" and notified.errors == nil, "這個通知不帶錯誤明細")
    S.notify = realNotify
    FS[S.CONFIG] = text
    advance(61000)
    check(Cl.data.status.ok and not Cl.data.status.unreadable, "放回好檔：兩個標記都消失")
    Cl.off(listen)
    Cl.request()
    rev = S.state.revision
    Cl.data.status.fallback = true
    Cl.handlers.changed({ ok = false, source = "file", errors = { "line 1" } })
    check(Cl.data.status.fallback and Cl.data.status.errors[1] == "line 1", "沒有設定生效時又收到壞檔通知：標記留著")
    local origin = Cl.data.history
    Cl.data.history = { { revision = rev, source = "panel", at = 1 }, { revision = rev + 5, source = "restore", at = 2 } }
    local src = Cl.revisionOrigin()
    check(src == Cl.data.status.source, "倒退之前的同號紀錄不當成目前這版的來源")
    Cl.data.history = origin
end

print("情境十六：toRaw／changes 往返（M.diff 已移除）")
local raw = { schema = 1, newVehicles = "keep", sources = {}, vehicles = { ["Base.CarNormal"] = { enabled = false } },
    zones = { parkingstall = { spawnRate = 20, weights = { ["Base.SmallCar"] = 3 } } } }
local cfgv = M.validate(raw, { zones = S.base.zones, aliasOf = S.base.aliasOf, scripts = S.info.scripts })
check(M.diff == nil, "M.diff 已移除")
check(#M.changes(raw, M.toRaw(cfgv)) == 0, "validate 後轉回原格式沒有差異")
check(#M.changes(raw, { schema = 1, newVehicles = "keep", sources = {}, vehicles = {}, zones = {} }) == 3, "有差異時逐項列出")

do
    local st = Cl.data.status
    Cl.data.status = { ok = true, errors = {}, warnings = { "missing" }, rebuilt = { text = "missing" } }
    Cl.handlers.changed({ ok = false, source = "file", revision = Cl.data.revision, errors = { "bad" } })
    local now = Cl.data.status
    check(not now.ok and now.errors[1] == "bad" and now.rebuilt.text == "missing" and #now.warnings == 1, "設定檔寫壞的通知不蓋掉「設定檔不見了」的警告")
    Cl.setWeight("parkingstall", "Base.CarNormal", 66)
    Cl.handlers.changed({ ok = true, source = "file", revision = Cl.data.revision })
    check(Cl.data.status.ok and Cl.weightOf("parkingstall", "Base.CarNormal") == 66 and not Cl.stale, "改回重建的預設、修訂不變：面板的錯誤消失，草稿還在")
    Cl.discard()
    Cl.data.status = st
end

print("情境十六之二：草稿的基準修訂（過期時放棄、重新載入、還原、數量與明細一致）")
Cl.discard()
local nr = #results
-- 外部改 police 的生成率；回傳改完的修訂號
local function externalEdit(rate)
    local c = M.jsonDecode(FS[DIR .. "config.json"])
    c.zones.police = c.zones.police or {}
    c.zones.police.spawnRate = rate
    writeConfig(c)
    advance(61000)
    return S.state.revision
end
Cl.setWeight("parkingstall", "Base.CarNormal", 66)
local extA = externalEdit(7)
check(Cl.stale == extA and Cl.data.revision < extA, "有草稿時外部修改只提示")
Cl.discard()
check(Cl.stale == nil and Cl.data.revision == extA and #Cl.changes() == 0 and Cl.paramOf("police", "spawnRate") == 7,
    "過期時放棄會重新載入伺服器目前的設定（不是回到舊快照）")
Cl.setWeight("parkingstall", "Base.CarNormal", 66)
local extB = externalEdit(9)
Cl.request() -- 重開面板
check(Cl.weightOf("parkingstall", "Base.CarNormal") == 66, "重新載入保留未套用的編輯")
check(Cl.stale == extB, "重新載入後仍提示伺服器在編輯期間改過")
Cl.apply(nil)
check(results[nr + 1] and results[nr + 1].stale == true and S.state.revision == extB and VehicleZoneDistribution.police.spawnRate == 9,
    "重新載入後套用仍要確認，不會不經確認蓋掉別人的修改")
Cl.discard()
check(Cl.stale == nil and #Cl.changes() == 0 and Cl.paramOf("police", "spawnRate") == 9, "重新載入後放棄回到伺服器目前的設定")
Cl.setWeight("parkingstall", "Base.CarNormal", 64)
Cl.apply(nil)
check(results[nr + 2] and results[nr + 2].ok and S.state.revision == extB + 1, "放棄後的新編輯直接套用，不會被當成過期")
-- 保留的草稿和新設定一樣（別人套用了同樣的修改）：等於沒有編輯，基準跟著前進
Cl.setWeight("parkingstall", "Base.CarNormal", 63)
local cC = M.jsonDecode(FS[DIR .. "config.json"])
cC.zones.parkingstall.weights["Base.CarNormal"] = 63
writeConfig(cC)
advance(61000)
local extD = S.state.revision
check(Cl.stale == extD, "（前提）別人改成同樣的值時先提示過期")
Cl.request()
check(Cl.stale == nil and Cl.draftBase == extD and #Cl.changes() == 0, "保留的草稿和新設定一樣時換成新快照，不留過期提示")
-- 過期後把編輯改到和新快照一樣（自己的改回、別人的照抄）：基準對齊快照，下一筆編輯直接套用
Cl.setWeight("parkingstall", "Base.CarNormal", 62)
local extE = externalEdit(8)
Cl.request()
check(Cl.stale == extE and Cl.draftBase == extD, "重新載入保留編輯並提示過期")
Cl.setWeight("parkingstall", "Base.CarNormal", 63)
check(Cl.stale == extE, "只改回自己的編輯、別人的修改還沒跟上時仍提示過期")
Cl.setParam("police", "spawnRate", 8)
check(Cl.stale == nil and Cl.draftBase == extE and #Cl.changes() == 0, "改到和快照一樣就不再提示過期")
Cl.setWeight("parkingstall", "Base.CarNormal", 61)
local nr2 = #results
Cl.apply(nil)
check(results[nr2 + 1] and results[nr2 + 1].ok and S.state.revision == extE + 1, "改回後的新編輯直接套用")
-- 編輯中別人改了、再把自己的編輯改回：沒有未套用的變更，但手上的快照落後，照樣提示；放棄（不必確認）會重新載入
Cl.setWeight("parkingstall", "Base.CarNormal", 58)
local extG = externalEdit(4)
Cl.setWeight("parkingstall", "Base.CarNormal", 61)
check(#Cl.changes() == 0 and Cl.stale == extG and Cl.data.revision < extG, "改回原值後仍提示快照落後")
Cl.discard()
check(Cl.data.revision == extG and Cl.stale == nil and Cl.paramOf("police", "spawnRate") == 4, "沒有編輯、只是落後時放棄也會重新載入")
-- 漏收 changed（例如當時暫時沒有權限），只靠套用被拒得知過期：放棄仍會重新載入
local realChanged = Cl.handlers.changed
Cl.handlers.changed = function() end
Cl.setWeight("parkingstall", "Base.CarNormal", 60)
local extF = externalEdit(6)
Cl.handlers.changed = realChanged
check(Cl.stale == nil and Cl.data.revision < extF, "（前提）沒收到 changed 時客戶端不知道過期")
Cl.apply(false) -- 既有 E2E 呼叫端仍傳 false，tonumber(false) 為 nil 應退回 draftBase
check(results[nr2 + 2] and results[nr2 + 2].stale == true and Cl.stale == extF, "套用被拒時記下伺服器目前的修訂（apply(false) 仍相容）")
Cl.discard()
check(Cl.data.revision == extF and Cl.paramOf("police", "spawnRate") == 6 and #Cl.changes() == 0, "只靠套用被拒得知過期，放棄也會重新載入")
-- 較新修訂的 changed 比較早請求的快照先到（回覆之間沒有先後保證）：晚到的舊快照不會蓋掉已知的較新修訂
local realDone = Cl.handlers.done
local extH
Cl.handlers.done = function(a)
    Cl.handlers.done = realDone
    extH = externalEdit(3) -- 快照送出後伺服器又改了，它的 changed 先處理
    realDone(a)
end
Cl.setWeight("parkingstall", "Base.CarNormal", 59)
Cl.request()
Cl.handlers.done = realDone
check(extH ~= nil and Cl.stale == extH and Cl.data.revision == extH - 1, "晚到的舊快照不會把過期提示退回舊修訂")
Cl.discard()
check(Cl.data.revision == extH and Cl.stale == nil and Cl.paramOf("police", "spawnRate") == 3, "放棄時照已知的較新修訂重新載入")
Cl.setWeight("parkingstall", "Base.CarNormal", 66)
local revR = S.state.revision
Cl.restore(revR - 1)
check(S.state.revision == revR and Cl.weightOf("parkingstall", "Base.CarNormal") == 66, "有未套用的編輯時不還原，編輯不會被蓋掉")
Cl.discard()
local cM = M.jsonDecode(FS[DIR .. "config.json"])
cM.sources = { [M.VANILLA] = { multiplier = 1 } } -- 設定檔明寫 1（等於沒有覆寫）
writeConfig(cM)
advance(61000)
Cl.setMultiplier("sources", M.VANILLA, 0.5)
Cl.setMultiplier("sources", M.VANILLA, 1)
check(#Cl.changes() == #M.changes(Cl.data.config, Cl.draft) and not Cl.hasChanges(), "改回 1 不算變更：數量與明細一致（設定檔明寫 1 時）")
cM.sources = {}
writeConfig(cM)
advance(61000)
Cl.discard()
-- ★1：套用送出到快照抵達之間插入編輯，快照抵達後編輯必須保留、draftBase 對齊剛套用的新修訂
do
    Cl.setWeight("parkingstall", "Base.CarNormal", 68)
    local doneOrig = Cl.handlers.done
    Cl.handlers.done = function(a)
        Cl.handlers.done = doneOrig
        Cl.setParam("parkingstall", "spawnRate", 35) -- 送出套用後、新快照抵達前插入的新編輯
        doneOrig(a)
    end
    local nr3 = #results
    Cl.apply(nil)
    Cl.handlers.done = doneOrig
    local r1 = S.state.revision
    local pending1 = Cl.changes()
    check(results[nr3 + 1] and results[nr3 + 1].ok and Cl.paramOf("parkingstall", "spawnRate") == 35
        and Cl.weightOf("parkingstall", "Base.CarNormal") == 68, "★1：套用送出到快照之間的編輯保留")
    check(#pending1 == 1 and pending1[1].k == "param" and pending1[1].p == "spawnRate" and pending1[1].b == 35,
        "★1：未套用變更只剩那筆新插入的編輯")
    check(Cl.draftBase == r1 and Cl.stale == nil, "★1：draftBase 對齊剛套用的新修訂，不誤報過期")
    Cl.apply(nil)
    check(results[nr3 + 2] and results[nr3 + 2].ok and S.state.revision == r1 + 1
        and VehicleZoneDistribution.parkingstall.spawnRate == 35 and #Cl.changes() == 0,
        "★1：保留的編輯再套用直接成功")
    -- ★1 邊界：快照抵達前把剛套用的欄位改回舊值（相對舊快照 dirty==false，相對新快照有變更）也不得被覆蓋
    local prevCarW = Cl.weightOf("parkingstall", "Base.CarNormal")
    Cl.setWeight("parkingstall", "Base.CarNormal", 72)
    Cl.handlers.done = function(a)
        Cl.handlers.done = doneOrig
        Cl.setWeight("parkingstall", "Base.CarNormal", prevCarW)
        doneOrig(a)
    end
    Cl.apply(nil)
    Cl.handlers.done = doneOrig
    check(Cl.weightOf("parkingstall", "Base.CarNormal") == prevCarW and #Cl.changes() == 1 and Cl.draftBase == S.state.revision,
        "★1 邊界：快照前把欄位改回舊快照值也不會被新快照覆蓋")
    Cl.discard()
    -- ★1 時序：新修訂的快照比套用回覆先到（回覆之間沒有先後保證），送出後改回舊值的編輯不得被蓋掉
    local w0 = Cl.weightOf("parkingstall", "Base.CarNormal")
    local arOrig = Cl.handlers.applyResult
    local held
    Cl.setWeight("parkingstall", "Base.CarNormal", w0 + 5)
    Cl.handlers.applyResult = function(a) held = a end
    Cl.apply(nil)
    Cl.handlers.applyResult = arOrig
    Cl.setWeight("parkingstall", "Base.CarNormal", w0)
    Cl.request()
    check(held and held.ok and Cl.weightOf("parkingstall", "Base.CarNormal") == w0 and #Cl.changes() == 1,
        "★1 時序：套用回覆前先到的新快照不會蓋掉送出後改回的編輯")
    arOrig(held)
    check(Cl.weightOf("parkingstall", "Base.CarNormal") == w0 and #Cl.changes() == 1
        and Cl.draftBase == S.state.revision and Cl.stale == nil, "★1 時序：回覆到了以後基準對齊剛套用的修訂")
    Cl.apply(nil)
    w0 = Cl.weightOf("parkingstall", "Base.CarNormal")
    -- ★1 時序：回覆後、它觸發的新快照之前，先到一份較早請求的舊快照
    local savedL, savedA
    Cl.handlers.done = function(a) Cl.handlers.done = doneOrig; savedL, savedA = Cl.loading, a end
    Cl.request()
    Cl.loading = nil
    Cl.setWeight("parkingstall", "Base.CarNormal", w0 + 7)
    local realReq = Cl.request
    Cl.request = function() end
    Cl.apply(nil)
    Cl.request = realReq
    Cl.loading = savedL
    doneOrig(savedA)
    check(Cl.weightOf("parkingstall", "Base.CarNormal") == w0 + 7 and Cl.draftBase == S.state.revision and not Cl.hasChanges(),
        "★1 時序：舊快照不會讓已接受的設定變回待套用")
    local extJ = externalEdit(11) -- 新快照到之前別人又套用了：草稿沒再編輯，仍要整份換成新設定
    Cl.request()
    check(Cl.weightOf("parkingstall", "Base.CarNormal") == w0 + 7 and Cl.paramOf("police", "spawnRate") == 11
        and #Cl.changes() == 0 and Cl.draftBase == extJ and Cl.stale == nil,
        "★1 時序：舊快照之後別人又套用，新快照到了照樣取代草稿，不把自己套用過的設定當成未套用變更")
    -- 套用被拒（面板開著時被拿掉權限）後改回原值、沒按放棄：之後別人的修改照常載入，不殘留「套用中」
    local realSend = Cl.send
    Cl.send = function() end
    Cl.setWeight("parkingstall", "Base.CarNormal", w0 + 9)
    Cl.apply(nil)
    Cl.send = realSend
    Cl.handlers.denied({ cmd = "apply" })
    Cl.setWeight("parkingstall", "Base.CarNormal", w0 + 7)
    local extK = externalEdit(12)
    check(#Cl.changes() == 0 and Cl.paramOf("police", "spawnRate") == 12 and Cl.draftBase == extK and Cl.stale == nil,
        "套用被拒後改回原值，別人的修改照常載入")
    -- 套用途中放棄（放棄確認框比套用先開）：回覆後的快照照常取代草稿，不留「改回套用前」的反向變更
    local chOrig = Cl.handlers.changed
    Cl.setWeight("parkingstall", "Base.CarNormal", w0 + 11)
    Cl.handlers.applyResult = function(a) held = a end
    Cl.handlers.changed = function() end
    Cl.apply(nil)
    Cl.handlers.applyResult, Cl.handlers.changed = arOrig, chOrig
    Cl.discard()
    arOrig(held)
    check(Cl.weightOf("parkingstall", "Base.CarNormal") == w0 + 11 and #Cl.changes() == 0
        and Cl.draftBase == S.state.revision and Cl.stale == nil, "套用途中放棄：回覆後的快照取代草稿，不留反向變更")
    -- 套用途中放棄後又編輯：只保留放棄後改過的欄位
    local rate0 = Cl.paramOf("parkingstall", "spawnRate")
    Cl.setWeight("parkingstall", "Base.CarNormal", w0 + 13)
    Cl.handlers.applyResult = function(a) held = a end
    Cl.handlers.changed = function() end
    Cl.apply(nil)
    Cl.handlers.applyResult, Cl.handlers.changed = arOrig, chOrig
    Cl.discard()
    Cl.setParam("parkingstall", "spawnRate", rate0 + 3)
    arOrig(held)
    check(Cl.paramOf("parkingstall", "spawnRate") == rate0 + 3 and Cl.weightOf("parkingstall", "Base.CarNormal") == w0 + 13
        and #Cl.changes() == 1 and Cl.draftBase == S.state.revision and Cl.stale == nil,
        "套用途中放棄後又編輯：只保留新編輯，不多一筆撤回")
    Cl.discard()
    local applied = S.state.revision
    local helloCount, hello = 0, N.handlers.hello
    N.handlers.hello = function(player, args) helloCount = helloCount + 1; hello(player, args) end
    Cl.handlers.applyResult = function(a) held = a end
    Cl.restore(applied - 1)
    Cl.handlers.applyResult = arOrig
    Cl.setEnabled("Base.SmallCar", false)
    Cl.apply(nil)
    check(S.state.revision == applied + 1 and Cl.applying, "還原回覆前不能再送套用")
    arOrig(held)
    N.handlers.hello = hello
    check(helloCount == 1 and #Cl.changes() == 1 and Cl.changes()[1].b == false
        and Cl.weightOf("parkingstall", "Base.CarNormal") == w0 + 11 and Cl.draftBase == S.state.revision,
        "還原只重載一次，保留期間設定的 false，不反向撤回還原")
    Cl.discard()
    Cl.handlers.applyResult = function(a) held = a end
    Cl.setWeight("parkingstall", "Base.CarNormal", w0 + 14)
    Cl.apply(nil)
    Cl.handlers.applyResult = arOrig
    Cl.discard()
    Cl.setParam("parkingstall", "spawnRate", rate0 + 4)
    arOrig(held)
    check(#Cl.changes() == 1 and Cl.paramOf("parkingstall", "spawnRate") == rate0 + 4
        and Cl.weightOf("parkingstall", "Base.CarNormal") == w0 + 14, "changed 先到、途中放棄再編輯也不會多撤回一筆")
    Cl.discard()
    Cl.setWeight("parkingstall", "Base.CarNormal", w0 + 15)
    Cl.handlers.done = function(a)
        Cl.handlers.done = doneOrig
        Cl.discard()
        Cl.setParam("parkingstall", "spawnRate", rate0 + 5)
        doneOrig(a)
    end
    Cl.apply(nil)
    check(#Cl.changes() == 1 and Cl.paramOf("parkingstall", "spawnRate") == rate0 + 5
        and Cl.weightOf("parkingstall", "Base.CarNormal") == w0 + 15, "成功回覆之後、快照之前放棄再編輯也只留新編輯")
    Cl.discard()
    Cl.setWeight("parkingstall", "Base.CarNormal", w0 + 16)
    Cl.handlers.applyResult = function(a) held = a end
    Cl.apply(nil)
    Cl.handlers.applyResult = arOrig
    admin = false
    arOrig(held)
    admin = true
    check(not Cl.loading and not Cl.applying and not Cl.hasChanges() and Cl.data.revision == S.state.revision
        and Cl.data.status.revision == Cl.data.revision and Cl.data.history[#Cl.data.history].revision == Cl.data.revision,
        "套用成功但重載被拒，設定、狀態與紀錄仍在同一修訂，沒有待套用變更")
    Cl.setParam("parkingstall", "spawnRate", rate0 + 6)
    arOrig(held)
    check(#Cl.changes() == 1 and Cl.paramOf("parkingstall", "spawnRate") == rate0 + 6, "重複的成功回覆不會清空新編輯")
    Cl.request()
    check(#Cl.changes() == 1 and Cl.paramOf("parkingstall", "spawnRate") == rate0 + 6, "權限恢復後重載不會誤清新編輯")
    Cl.discard()
    -- 套用途中別人先套用、確認放棄：放棄觸發的新快照比套用被拒的回覆先到，沒再編輯的草稿照樣換成新快照
    local sendOrig = Cl.send
    Cl.send = function(cmd, a) if cmd ~= "apply" then sendOrig(cmd, a) end end -- 套用請求還在路上
    Cl.setWeight("parkingstall", "Base.CarNormal", w0 + 17)
    Cl.apply(nil)
    Cl.send = sendOrig
    local extM = externalEdit(14)
    Cl.discard()
    check(#Cl.changes() == 0 and Cl.draftBase == extM and Cl.stale == nil and Cl.paramOf("police", "spawnRate") == 14,
        "套用途中放棄、新快照先到：沒再編輯的草稿換成新快照")
    Cl.handlers.applyResult({ ok = false, stale = true, revision = extM })
    check(#Cl.changes() == 0 and Cl.stale == nil, "之後到的套用被拒回覆不留變更、不提示過期")
    Cl.setWeight("parkingstall", "Base.CarNormal", w0 + 18)
    Cl.handlers.applyResult = function(a) held = a end
    Cl.apply(nil)
    Cl.handlers.applyResult = arOrig
    local newest = externalEdit(17)
    Cl.discard()
    Cl.setParam("police", "spawnRate", 21)
    arOrig(held)
    check(Cl.draftBase == newest and not Cl.stale and Cl.paramOf("police", "spawnRate") == 21
        and #Cl.changes() == 1, "新快照上已重新編輯，後到的舊成功回覆不能把基準推回去")
    Cl.discard()
    do
        local car = "MilPack.M35"
        local saveNew = S.info.isNew[car]
        S.info.isNew[car] = true
        Cl.request()
        Cl.setNewVehicles("disable")
        Cl.setEnabled(car, true)
        Cl.apply(nil)
        -- 備份停用新車且不含單車覆寫。
        local file = M.copy(Cl.data.config)
        file.vehicles[car] = nil
        writeConfig(file)
        advance(61000)
        local target = S.state.revision
        Cl.setNewVehicles("keep")
        Cl.setEnabled(car, false)
        Cl.apply(nil)
        Cl.handlers.applyResult = function(a) held = a end
        Cl.restore(target)
        Cl.handlers.applyResult = arOrig
        Cl.setEnabled(car, true)
        arOrig(held)
        check(Cl.draft.newVehicles == "disable" and Cl.isEnabled(car) and #Cl.changes() == 1
            and Cl.changes()[1].b == true, "還原途中重新啟用新車，跨到預設停用政策後仍保留啟用意圖")
        Cl.discard()
        Cl.setNewVehicles("keep")
        Cl.apply(nil)
        local keep = S.state.revision
        Cl.setNewVehicles("disable")
        Cl.apply(nil)
        Cl.handlers.applyResult = function(a) held = a end
        Cl.restore(keep)
        Cl.handlers.applyResult = arOrig
        Cl.setEnabled(car, true)
        arOrig(held)
        check(Cl.draft.newVehicles == "keep" and Cl.isEnabled(car) and not Cl.hasChanges(),
            "還原至預設啟用時，途中啟用的新車不應留下多餘的覆寫")
        local explicit = M.copy(Cl.data.config)
        explicit.vehicles[car] = { enabled = true }
        writeConfig(explicit)
        advance(61000)
        local keepEnabled = S.state.revision
        Cl.restore(target)
        Cl.handlers.applyResult = function(a) held = a end
        Cl.restore(keepEnabled)
        Cl.handlers.applyResult = arOrig
        Cl.setEnabled(car, true)
        arOrig(held)
        check(Cl.draft.newVehicles == "keep" and Cl.draft.vehicles[car] and Cl.draft.vehicles[car].enabled == true
            and not Cl.hasChanges(), "還原目標明寫了啟用新車，途中啟用不能反向刪除這項例外")
        S.info.isNew[car] = saveNew
        Cl.discard()
        Cl.setNewVehicles("keep")
        Cl.setEnabled(car, false)
        Cl.apply(nil)
    end
    do
        local prior = M.copy(Cl.data.config)
        local before = Cl.paramOf("parkingstall", "spawnRate")
        Cl.setParam("parkingstall", "spawnRate", before + 1)
        Cl.handlers.applyResult = function(a) held = a end
        Cl.apply(nil)
        Cl.handlers.applyResult = arOrig
        Cl.setParam("parkingstall", "spawnRate", before)
        advance(30001)
        Cl.checkTimeout()
        arOrig(held)
        check(Cl.data.revision == S.state.revision and Cl.paramOf("parkingstall", "spawnRate") == before
            and #Cl.changes() == 1 and Cl.changes()[1].a == before + 1, "成功回覆逾時：仍保留等待時改回舊值的編輯")
        Cl.discard()
        local file = { schema = 1, zones = { parkingstall = { chanceToSpawnSpecial = 60 } } }
        writeConfig(file)
        advance(61000)
        local target = S.state.revision
        file.zones.parkingstall = { chanceToSpawnSpecial = 25,
            weights = { ["Base.CarNormal"] = 0, ["Base.SmallCar"] = 0, ["MilPack.M35"] = 0 } }
        writeConfig(file)
        advance(61000)
        Cl.handlers.applyResult = function(a) held = a end
        Cl.restore(target)
        Cl.handlers.applyResult = arOrig
        Cl.setParam("parkingstall", "chanceToSpawnSpecial", 0)
        arOrig(held)
        check(Cl.data.config.zones.parkingstall.chanceToSpawnSpecial == 60
            and Cl.paramOf("parkingstall", "chanceToSpawnSpecial") == 0 and #Cl.changes() == 1,
            "空區等待還原時手動設定 0，車池恢復後仍保留 0 而非隨原版預設變成 5")
        Cl.discard()
        writeConfig(prior)
        advance(61000)
    end
    -- 兩次重新載入的回覆反序：較舊的整份快照晚到時丟掉，資料不退回舊修訂
    local dropped = false
    Cl.on(function(ev) if ev == "loadDropped" then dropped = true end end)
    local oldL, oldA
    Cl.handlers.done = function(a) Cl.handlers.done = doneOrig; oldL, oldA = Cl.loading, a end
    Cl.request()
    Cl.loading = nil
    local extL = externalEdit(13)
    check(Cl.data.revision == extL and Cl.loading == nil, "（前提）新修訂的快照先到")
    Cl.loading = oldL
    doneOrig(oldA)
    check(Cl.data.revision == extL and Cl.loading == nil and Cl.paramOf("police", "spawnRate") == 13 and #Cl.changes() == 0
        and dropped, "較舊的快照晚到時丟掉，不退回舊修訂、不卡在載入中，並通知面板載入已結束")
    -- 這區清單清空且沒有改抽特殊車、燒毀車：一台都不生（面板估算顯示 0%）；會改抽時回 "redirect"（不顯示錯誤估算）
    check(not Cl.spawnsNothing("parkingstall") and Cl.spawnEstimateState("parkingstall") == "normal",
        "（前提）一般停車格有車可生（狀態 normal）")
    for full in pairs(Cl.effective().parkingstall.vehicles) do Cl.setWeight("parkingstall", full, 0) end
    check(Cl.spawnsNothing("parkingstall") and Cl.spawnEstimateState("parkingstall") == "none",
        "清單清空且不改抽時 spawnsNothing 為真（狀態 none）")
    require "MinidoracatVehicleSpawnControl/MVSC_UI"
    local num = M.UI.num
    check(num(1.999) == "2" and num(0.004) == "<0.01" and num(0) == "0" and num(0.5) == "0.5" and num(100.001) == "100"
        and num(1.25) == "1.25", "U.num：不留尾端小數點，四捨五入成 0 的正數寫 <0.01")
    check(M.UI.numInput(0.001) == "0.001" and M.UI.numInput(16) == "16" and tonumber(M.UI.numInput(0.004)) == 0.004
        and M.UI.numInput(0.0000001) == "0.0000001" and M.UI.numInput(1.1 * 100) == "110",
        "輸入框初值讀得回原值（不用 <0.01，極小正數不縮成 0，浮點誤差不顯示成一長串）")
    do
        local tmOrig = getTextManager
        getTextManager = function() return { MeasureStringX = function(_, _, s) return #s end } end
        check(M.UI.breakWords("aa bbbbbbbbbbbbbbbb", 7, "font") == "aa bbbbbbb bbbbbbb bb", "提示框：比畫面寬的字先斷開")
        check(M.UI.breakWords("aaaa bbbb <LINE>  <LINE> cc\ndd", 7, "font") == "aaaa bbbb <LINE>  <LINE> cc\ndd",
            "提示框：其餘原樣不動，分行與空行照留")
        getTextManager = tmOrig
    end
    Cl.setParam("parkingstall", "chanceToSpawnSpecial", 5)
    check(not Cl.spawnsNothing("parkingstall") and Cl.spawnEstimateState("parkingstall") == "redirect",
        "清單空但明寫特殊車機率且有活特殊區時狀態為 redirect（不顯示完整 stallChance）")
    do
        local polCars = {}
        for full in pairs(Cl.effective().police.vehicles) do polCars[#polCars + 1] = full end
        for _, full in ipairs(polCars) do Cl.setWeight("police", full, 0) end
        local effEmpty = Cl.effective()
        check(Cl.spawnsNothing("parkingstall") and Cl.spawnEstimateState("parkingstall") == "none",
            "全部特殊區清空時，明寫特殊車機率的空區仍算真無車（狀態 none）")
        check(effEmpty.parkingstall.params.chanceToSpawnSpecial == 0 and effEmpty.parkingstall.implied.chanceToSpawnSpecial == 0
            and Cl.draft.zones.parkingstall.chanceToSpawnSpecial == 5,
            "全部特殊區清空時，空普通區明寫特殊車機率生效值與 implied 皆壓 0，草稿原值 5 保留")
        check(effEmpty.business.params.chanceToSpawnSpecial == 0 and effEmpty.business.implied.chanceToSpawnSpecial == 0
            and effEmpty.business.params.spawnRate == 8,
            "全部特殊區清空時，有車普通區未明寫的預設特殊車機率也壓 0，不影響其他參數")
        Cl.resetZoneWeights("police", polCars)
        local effRestored = Cl.effective()
        check(effRestored.parkingstall.params.chanceToSpawnSpecial == 5 and Cl.spawnEstimateState("parkingstall") == "redirect"
            and effRestored.business.params.chanceToSpawnSpecial == nil,
            "特殊區恢復有車後，保留的明寫改抽與普通區原預設皆自動恢復")
    end
    Cl.setParam("parkingstall", "chanceToSpawnSpecial", 0.5)
    check(Cl.spawnsNothing("parkingstall") and Cl.spawnEstimateState("parkingstall") == "none",
        "機率小於 1 時引擎讀成 0（rawgetInt），仍算不生")
    Cl.setParam("parkingstall", "chanceToSpawnBurnt", 5)
    check(Cl.spawnsNothing("parkingstall") and Cl.spawnEstimateState("parkingstall") == "none",
        "明寫燒毀車機率但 normalburnt／specialburnt 都沒車（假分布沒有這兩區）時仍算不生")
    Cl.setParam("parkingstall", "chanceToSpawnSpecial", 50)
    Cl.setParam("parkingstall", "chanceToSpawnBurnt", 100)
    check(Cl.spawnsNothing("parkingstall") and Cl.spawnEstimateState("parkingstall") == "none",
        "燒毀車機率 100 且燒毀清單皆空時，不會進入特殊車分支，仍算真無車（狀態 none）")
    Cl.setParam("parkingstall", "chanceToSpawnSpecial", 0)
    local bz = Cl.data.base.zones
    bz.normalburnt = { vehicles = bz.police.vehicles, params = {}, aliases = {} } -- 暫時補一張有車的燒毀車清單
    Cl.setParam("parkingstall", "chanceToSpawnBurnt", 6) -- 經 touched 讓 effective 重算
    check(not Cl.spawnsNothing("parkingstall") and Cl.spawnEstimateState("parkingstall") == "redirect",
        "燒毀車清單僅一張有車時，明寫燒毀車機率的空區狀態為 redirect（不顯示完整 stallChance）")
    bz.normalburnt = nil
    Cl.data.base.aliasOf.normalburnt = "police" -- 燒毀車清單被 MOD 併成別名
    Cl.setParam("parkingstall", "chanceToSpawnBurnt", 7)
    check(not Cl.spawnsNothing("parkingstall") and Cl.spawnEstimateState("parkingstall") == "redirect",
        "燒毀車清單是別名時照正式名查，空區狀態為 redirect")
    Cl.data.base.aliasOf.normalburnt = nil
    -- 塞車區每格生成機率鎖定規則：原版四區（不區分大小寫、純塞車別名）無效；併入一般區或 specialCar、與一般區皆可調
    do
        check(M.isSpawnRateIgnored("trafficjamw", { aliases = {} })
            and M.isSpawnRateIgnored("trafficjame", { aliases = {} })
            and M.isSpawnRateIgnored("trafficjams", { aliases = {} })
            and M.isSpawnRateIgnored("trafficjamn", { aliases = {} }),
            "原版四個塞車區 spawnRate 由遊戲固定（isSpawnRateIgnored 為真）")
        check(M.isSpawnRateIgnored("TrafficJamW", { aliases = { "trafficjamw" } })
            and M.isSpawnRateIgnored("trafficjame", { aliases = { "TrafficJamW", "trafficjamn", "trafficjams" } }),
            "塞車區大小寫變體與純塞車別名併表仍視為固定")
        check(not M.isSpawnRateIgnored("trafficjamw", { aliases = { "zcustom" } })
            and not M.isSpawnRateIgnored("parkingstall", { aliases = { "trafficjamw" } })
            and not M.isSpawnRateIgnored("trafficjamw", { aliases = {}, special = true }),
            "MOD 把塞車區與一般區併表或標成 specialCar 時不誤停用 spawnRate")
        check(not M.isSpawnRateIgnored("parkingstall", { aliases = {} })
            and not M.isSpawnRateIgnored("police", { aliases = {}, special = true })
            and not M.isSpawnRateIgnored("luxuryDealership", { aliases = { "luxurydealership" } }),
            "一般停車區與特殊區 spawnRate 正常可調")
    end
    Cl.discard()
    -- ★3：對已有覆寫的區 resetZone 後，該區雖已不在 draft.zones，仍在 changedZones() 裡
    check(Cl.changedZones().parkingstall == nil and Cl.changedZones() == Cl.changedZones(), "★3：乾淨時不在 changedZones，且同表快取")
    Cl.resetZone("parkingstall")
    check(Cl.draft.zones.parkingstall == nil and Cl.changedZones().parkingstall == true,
        "★3：對已套用覆寫的區 resetZone 後，draft.zones 無此鍵但仍在 changedZones() 裡")
    Cl.discard()
    Cl.setEnabled("Base.SmallCar", false)
    check(Cl.changedZones().parkingstall == nil and Cl.changedZones().police == nil, "★3：非區域變更不把區域放進 changedZones()")
    Cl.discard()
    -- 新加入再移出變更數不變；原版車移出後可用 resetZoneWeights 加回
    local nAdd0 = #Cl.changes()
    Cl.setWeight("parkingstall", "Base.VanAmbulance", 10)
    check(#Cl.changes() == nAdd0 + 1, "新加入原本不在這區的車算一項變更")
    Cl.setWeight("parkingstall", "Base.VanAmbulance", 0)
    check(#Cl.changes() == nAdd0 and (Cl.draft.zones.parkingstall.weights or {})["Base.VanAmbulance"] == nil,
        "base 無此車且權重設 0 時移除覆寫，新加入再移出變更數不變")
    Cl.setWeight("business", "Base.SmallCar", 0)
    check(Cl.weightOf("business", "Base.SmallCar") == 0 and #Cl.changes() == nAdd0 + 1, "原版車設 0 記成移除覆寫")
    Cl.resetZoneWeights("business", { "Base.SmallCar" })
    check(Cl.weightOf("business", "Base.SmallCar") == 10 and #Cl.changes() == nAdd0 and Cl.draft.zones.business == nil,
        "原版車移出後用 resetZoneWeights 加回，權重還原且不留空表")
end

print("情境十七：面板的來源／車輛倍率（整包調降，其他來源占比跟著上升）")
do
    Cl.discard()
    local curBeforeM35 = Cl.currentShare("parkingstall", "MilPack.M35")
    local curBeforeCar = Cl.currentShare("parkingstall", "Base.CarNormal")
    local curParamBefore = Cl.currentParam("parkingstall", "spawnRate")
    local curParamDefault = Cl.currentParam("parkingstall", "chanceToSpawnKey")
    check(curBeforeM35 == 0 and curBeforeCar > 0 and curParamBefore == 35 and curParamDefault == M.PARAM_DEFAULTS.chanceToSpawnKey,
        "目前占比與目前參數反映伺服器已套用設定（未覆寫參數退回引擎預設）")
    Cl.setEnabled("MilPack.M35", true) -- 情境十二已套用停用；先放回區域清單
    local n0 = #Cl.changes()
    local function shares(zone)
        local total, by = 0, {}
        for s, def in pairs(Cl.effective()[zone].vehicles) do
            total = total + def.spawnChance
            local src = Cl.data.info.sourceOf[s]
            by[src] = (by[src] or 0) + def.spawnChance
        end
        return total, by
    end
    local mixedZone, modSrc
    for zone in pairs(Cl.effective()) do
        local _, by = shares(zone)
        for src in pairs(by) do
            if src ~= M.VANILLA and by[M.VANILLA] then mixedZone, modSrc = zone, src end
        end
    end
    check(mixedZone ~= nil, "測試資料有同時含原版與 MOD 車的區域")
    local t0, by0 = shares(mixedZone)
    local baseW, baseT = 0, 0
    for s2, d in pairs(Cl.data.base.zones[mixedZone].vehicles) do
        baseT = baseT + d.spawnChance
        if s2 == "MilPack.M35" then baseW = d.spawnChance end
    end
    local b0 = Cl.baseShare(mixedZone, "MilPack.M35")
    Cl.setMultiplier("sources", M.VANILLA, 0.5)
    Cl.setParam("parkingstall", "spawnRate", 75)
    check(Cl.baseShare(mixedZone, "MilPack.M35") == b0 and math.abs(b0 - baseW / baseT) < 1e-9, "原本占比（baseShare）照原始分布算，不受草稿影響")
    check(Cl.currentShare(mixedZone, "MilPack.M35") == curBeforeM35 and Cl.currentShare(mixedZone, "Base.CarNormal") == curBeforeCar
        and Cl.currentParam("parkingstall", "spawnRate") == curParamBefore,
        "目前占比（currentShare）與目前參數（currentParam）不受草稿影響")
    Cl.setParam("parkingstall", "spawnRate", curParamBefore)
    local t1, by1 = shares(mixedZone)
    local expect = by0[modSrc] / (by0[M.VANILLA] * 0.5 + by0[modSrc])
    check(math.abs(by1[modSrc] / t1 - expect) < 1e-9 and by1[modSrc] / t1 > by0[modSrc] / t0,
        "原版整包 ×0.5 後 MOD 占比上升到 " .. string.format("%.1f%%", by1[modSrc] / t1 * 100))
    check(#Cl.changes() == n0 + 1 and Cl.multOf("sources", M.VANILLA) == 0.5, "來源倍率記成一項變更")
    -- 套用後目前占比與目前參數跟著更新（原本占比仍不變）
    Cl.setParam("parkingstall", "spawnRate", 75)
    local expectedAfter = by1[modSrc] / t1
    Cl.apply(nil)
    check(math.abs(Cl.currentShare(mixedZone, "MilPack.M35") - expectedAfter) < 1e-9
        and Cl.currentParam("parkingstall", "spawnRate") == 75
        and Cl.baseShare(mixedZone, "MilPack.M35") == b0,
        "套用後目前占比與目前參數跟著新快照更新，原版占比不變")
    -- 復原倍率測「調回 1 不留覆寫」與「清掉倍率不影響停用」
    Cl.setMultiplier("sources", M.VANILLA, 1)
    check(Cl.draft.sources[M.VANILLA] == nil, "倍率調回 1 不留覆寫")
    Cl.setEnabled("MilPack.M35", false)
    Cl.setMultiplier("vehicles", "MilPack.M35", 2)
    Cl.setMultiplier("vehicles", "MilPack.M35", 1)
    check(Cl.draft.vehicles["MilPack.M35"] and Cl.draft.vehicles["MilPack.M35"].enabled == false, "清掉車輛倍率不會連停用一起清掉")
    Cl.discard()
end

-- 生效表的指紋（區域權重、塗裝序號與參數；jsonEncode 依鍵排序）
local function liveFingerprint()
    local out = {}
    for zone, def in pairs(VehicleZoneDistribution) do
        local p = {}
        for k in pairs(M.ZONE_PARAMS) do p[k] = def[k] end
        p.specialCar = def.specialCar
        out[zone] = { vehicles = def.vehicles, params = p }
    end
    return M.jsonEncode(out)
end

print("情境十八：重開服但設定沒變：照常套用，不新增修訂、備份與紀錄")
local revB = S.state.revision
local histN = #readJson(DIR .. "history.json")
local lastEntry = readJson(DIR .. "history.json")[histN]
local slotPath = DIR .. "backups/config-" .. (revB % S.BACKUP_SLOTS + 1) .. ".json"
local slotBefore = FS[slotPath]
local liveBefore = liveFingerprint()
freshDistribution()
S.base = nil
local resetsB = resets
fire("OnInitGlobalModData", false)
check(resets == resetsB + 1 and liveFingerprint() == liveBefore, "重開服後分布表回到原狀，設定照常重套並 Reset")
check(S.state.revision == revB and readJson(DIR .. "status.json").revision == revB and readJson(DIR .. "state.json").revision == revB, "修訂號不變")
check(#readJson(DIR .. "history.json") == histN and FS[slotPath] == slotBefore, "不新增變更紀錄，也不覆寫下一個備份槽")
local stB = readJson(DIR .. "status.json")
check(stB.ok == true and stB.source == "boot", "狀態仍記下這次開服檢查")
Cl.request()
local originSrc, originAt
if Cl.revisionOrigin then originSrc, originAt = Cl.revisionOrigin() end
check(Cl.data.revision == revB and originSrc == lastEntry.source and originAt == lastEntry.at,
    "面板的「修訂 #N｜來自…」描述目前修訂怎麼來的（" .. tostring(originSrc) .. "），不是較晚那次開服檢查")

print("情境十九：伺服器關著時改過設定檔：開服記一筆修訂並列出差異")
local cfgOff = M.jsonDecode(FS[DIR .. "config.json"])
cfgOff.zones = cfgOff.zones or {}
cfgOff.zones.luxuryDealership = cfgOff.zones.luxuryDealership or {}
cfgOff.zones.luxuryDealership.chanceToSpawnKey = 42
writeConfig(cfgOff)
freshDistribution()
S.base = nil
fire("OnInitGlobalModData", false)
local hOff = readJson(DIR .. "history.json")
local eOff = hOff[#hOff]
check(S.state.revision == revB + 1 and eOff.revision == revB + 1 and eOff.source == "boot"
    and #hOff == math.min(histN + 1, S.HISTORY_MAX) and hOff[#hOff - 1].revision == revB,
    "開服發現檔案改過就記成新修訂，紀錄已滿也保留最近兩版")
local sawOff = false
for _, c in ipairs(eOff.changes or {}) do
    if c.k == "param" and c.z == "luxuryDealership" and c.p == "chanceToSpawnKey" and c.b == 42 then sawOff = true end
end
check(sawOff and eOff.changeCount == 1 and VehicleZoneDistribution.luxuryDealership.chanceToSpawnKey == 42, "紀錄只列出關服期間改的那一項，並已生效")

print("情境二十：3D 預覽的代理車種（換塗裝、拆零件、額度、只用全新外殼）")
-- 假引擎：客戶端用 getScriptManager()；原車種、樣板與代理各自假一份（Kahlua 方法呼叫都帶 self）
local function vec(x, y, z) return { x = function() return x end, y = function() return y end, z = function() return z end } end
local function fmodel(id, file)
    return { getId = function() return id end, getFile = function() return file end, getScale = function() return 1 end,
        getOffset = function() return vec(0, 0.5, 0) end, getRotate = function() return vec(0, 0, 0) end,
        getAttachmentNameParent = function() return nil end, getAttachmentNameSelf = function() return nil end }
end
local function fpart(id, models)
    return { getId = function() return id end, getModelCount = function() return #models end, getModel = function(_, k) return models[k + 1] end }
end
local function fvehicle(full, skins, parts, bodies)
    return { getFullName = function() return full end, getSkinCount = function() return skins end,
        getModel = function() return fmodel(nil, full .. "Body") end,
        getPartCount = function() return #parts end, getPart = function(_, i) return parts[i + 1] end,
        getWheel = function(_, i) return { getId = function() return "Wheel" .. i end } end,
        getLoadedScriptBodies = function() return javaList(bodies) end }
end
local PV_VEHICLES = {
    -- 遮罩寫在 template! 樣板裡（原版有 117 台車這樣寫）
    ["Base.Plain"] = fvehicle("Base.Plain", 2, { fpart("DoorFrontLeft", { fmodel("door", "PlainDoor") }) },
        { "pz-vanilla", "vehicle Plain { template! = PlainT, skin { texture = Vehicles/plain_b, } }" }),
    -- GloveBox 三個模型（車頂內裝、車頂、燈條）要拆；保險桿兩個模型是「多選一」款式（可裝物品兩種）不拆
    ["Mod.Van"] = fvehicle("Mod.Van", 2, {
        fpart("GloveBox", { fmodel("int", "VanInterior"), fmodel("roof", "VanRoof"), fmodel("bar", "VanLightbar") }),
        fpart("Bumper", { fmodel("bumper0", "VanBumper0"), fmodel("bumperA", "VanBumperA") }) },
        { "VanMod", "vehicle Van { skin { texture = Vehicles/van_a, } skin { texture = Vehicles/van_b, textureMask = Vehicles/van_b_mask, } textureMask = Vehicles/van_mask, }" }),
    ["Mod.Van2"] = fvehicle("Mod.Van2", 1, { fpart("GloveBox", { fmodel("int", "VanInterior"), fmodel("roof", "VanRoof") }) },
        { "VanMod", "vehicle Van2 { skin { texture = Vehicles/van2, } }" }),
}
local ITEMS = { Bumper = { "Base.VanBumper0", "Base.VanBumperA" }, GloveBox = { "Base.GloveBox" } }
local PROXIES = {}
for i = 1, 3 do
    local px = { loads = {}, skins = 0, parts = 0, bullet = 0, textures = 0 }
    px.getSkinCount = function() return px.skins end
    px.getPartCount = function() return px.parts end
    px.Load = function(_, _, text)
        px.loads[#px.loads + 1] = text
        for _ in string.gmatch(text, "skin%s*{") do px.skins = px.skins + 1 end
    end
    px.copyPartsFrom = function(_, src) px.parts = px.parts + src:getPartCount() end
    px.copyWheelsFrom = function() end
    px.toBullet = function() px.bullet = px.bullet + 1 end
    PROXIES[string.format("MVSCPreview.PreviewBurnt%02d", i)] = px
end
local PV_TEMPLATES = { PlainT = { getLoadedScriptBodies = function()
    return javaList({ "pz-vanilla", "template vehicle PlainT { skin { texture = Vehicles/plain_a, } textureMask = Vehicles/plain_mask, }" })
end } }
function getScriptManager()
    return { getVehicle = function(_, name) return PV_VEHICLES[name] or PROXIES[name] end,
        getVehicleTemplate = function(_, name) return PV_TEMPLATES[name] end }
end
function getCell() return {} end
BaseVehicle = {
    new = function()
        local bv = {}
        bv.setScript = function() end
        bv.getPartById = function(_, id)
            return { getItemType = function() return ITEMS[id] and javaList(ITEMS[id]) end,
                getWheelIndex = function() return -1 end, getParent = function() return nil end }
        end
        return bv
    end,
    LoadVehicleTextures = function(px) px.textures = px.textures + 1 end,
}
require "MinidoracatVehicleSpawnControl/MVSC_Preview"
local PV = M.Preview
local p1, p2, p3 = PROXIES["MVSCPreview.PreviewBurnt01"], PROXIES["MVSCPreview.PreviewBurnt02"], PROXIES["MVSCPreview.PreviewBurnt03"]
p2.parts = 1 -- 其他 MOD 開服時替所有車種加零件（Immersive Snow 的 ISnowShell），代理也有；這不算用過
local name, state = PV.resolve("Base.Plain", 0, "Vehicles/plain_a")
check(name == "Base.Plain" and state == "engine" and PV.remaining() == 3, "預設塗裝、沒有要拆的零件：直接預覽原車種，不用代理；其他 MOD 加過零件的代理也算全新")
name, state = PV.resolve("Base.Plain", 1, "Vehicles/plain_b")
local head = p1.loads[1] or ""
check(name == "MVSCPreview.PreviewBurnt01" and state == "proxy" and string.find(head, "texture = Vehicles/plain_b,", 1, true) ~= nil,
    "第 1 款塗裝載入代理")
check(string.find(head, "textureMask = Vehicles/plain_mask,", 1, true) ~= nil, "遮罩寫在 template! 樣板裡也找得到")
check(p1.parts == 1 and p1.bullet == 1 and p1.textures == 1, "代理複製零件，並更新物理與世界用的貼圖")
local loadsBefore = #p1.loads
check(PV.resolve("Base.Plain", 1, "Vehicles/plain_b") == name and #p1.loads == loadsBefore and PV.remaining() == 2, "看過的組合沿用同一個代理")
name, state = PV.resolve("Mod.Van", 0, "Vehicles/van_a")
local patch = p2.loads[2] or ""
check(name == "MVSCPreview.PreviewBurnt02" and state == "proxy", "有多模型零件的車，預設塗裝也用代理（其他 MOD 加過零件的代理照用）")
check(string.find(patch, "part GloveBox { model roof { scale = 0, } }", 1, true) ~= nil
    and string.find(patch, "part GloveBoxMVSC2 { model bar { file = VanLightbar,", 1, true) ~= nil, "原零件裡的其餘模型縮成 0、另開零件畫")
check(string.find(patch, "Bumper", 1, true) == nil, "「多選一」款式的零件不拆")
check(string.find(p2.loads[1] or "", "textureMask = Vehicles/van_mask,", 1, true) ~= nil, "第 0 款沒有自己的遮罩時用車種層級的")
p3.skins = 1 -- 模擬 Lua 單獨重載：記錄清掉了、代理仍是上次的內容
name, state = PV.resolve("Mod.Van", 1, "Vehicles/van_b")
check(name == nil and state == "exhausted" and #p3.loads == 0, "不重用已用過的代理；用完時第 1 款以後回 nil（改畫貼圖）")
name, state = PV.resolve("Mod.Van2", 0, "Vehicles/van2")
check(name == "Mod.Van2" and state == "exhausted", "用完時第 0 款照原車種顯示並標示額度用完")
check(PV.resolve("Mod.Van", 0, "Vehicles/van_a") == "MVSCPreview.PreviewBurnt02" and PV.resolve("Base.Plain", 0, "Vehicles/plain_a") == "Base.Plain",
    "用完後看過的組合與不需要代理的車照常")

print("情境二十一：世界上的代理車種一加入世界就換成一般車種")
-- 一律挑候選的最後一個：代理排在 SCRIPTS 最後，候選沒排除代理就會挑到它
function ZombRand(n) return n - 1 end
local function worldVehicle(full, skin)
    local v = { script = getVehicle(nil, full), skin = skin or -1, sets = 0 }
    v.getScript = function() return v.script end
    v.setScript = function(_, name) v.script = getVehicle(nil, name); v.sets = v.sets + 1 end
    v.getSkinCount = function() return v.script.getSkinCount() end
    v.getSkinIndex = function() return v.skin end
    v.setSkinIndex = function(_, i) v.skin = i end
    v.getX = function() return 10758.5 end
    v.getY = function() return 9772.5 end
    return v
end
local shell = worldVehicle("MVSCPreview.PreviewBurnt01", 7)
fire("OnSpawnVehicleStart", shell)
check(shell.script.getFullName() == "Base.CarNormalBurnt", "零輪的代理（拿掉車輛 MOD 後被頂替的殘骸、管理員生的）換成燒毀車")
check(shell.skin == 0, "沿用的塗裝序號超出新車種的塗裝數時重挑")
local used = worldVehicle("MVSCPreview.PreviewBurnt02")
fire("OnSpawnVehicleStart", used)
check(used.script.getWheelCount() > 0 and not M.isPreviewScript(used.script.getFullName()), "有輪的代理（單人預覽過的）換成一般車")
local normal = worldVehicle("Base.CarNormal", 2)
fire("OnSpawnVehicleStart", normal)
check(normal.sets == 0 and normal.skin == 2, "一般車種不動")

print("情境二十二：清單空的區不會被別的區抽到；清單恢復後回到原狀")
freshDistribution()
VehicleZoneDistribution.SwatOnly = { vehicles = { ["Base.CarNormal"] = { index = -1, spawnChance = 1 } }, specialCar = true }
writeConfig({ zones = { police = { weights = { ["Base.CarNormal"] = 0, ["Base.PickUpTruck"] = 0 } } } })
S.base = nil
fire("OnInitGlobalModData", false)
local pol = VehicleZoneDistribution.police
check(pol.specialCar == false and VehicleZoneDistribution.swatonly == nil and VehicleZoneDistribution.SwatOnly.specialCar == true,
    "特殊區不補小寫別名（每個鍵各算一個特殊區，補了抽到它的機會加倍）")
local emptyStall = { weights = { ["Base.CarNormal"] = 0, ["Base.SmallCar"] = 0, ["MilPack.M35"] = 0 } }
writeConfig({ zones = { parkingstall = emptyStall } })
advance(61000)
check(pol.specialCar == true and pol.chanceToSpawnSpecial == nil and pol.chanceToSpawnBurnt == nil, "清單恢復後回到原本的特殊區與參數")
check(next(live("parkingstall")) == nil and pol.chanceToSpawnNormal == 0 and VehicleZoneDistribution.SwatOnly.chanceToSpawnNormal == 0,
    "parkingstall 清空後特殊區不再換成一般車（換過去會抽到空清單）")
writeConfig({ zones = { parkingstall = emptyStall, police = { chanceToSpawnNormal = 30 } } })
advance(61000)
check(pol.chanceToSpawnNormal == 30 and noBadWeights(), "管理員明確設定的參數照用")
do
    local emptyPol = { weights = { ["Base.CarNormal"] = 0, ["Base.PickUpTruck"] = 0 } }
    local emptySwat = { weights = { ["Base.CarNormal"] = 0 } }
    -- 部分特殊區清空（SwatOnly 仍有車）：有池時保留既定行為，不壓普通區預設、允許空普通區明寫改抽
    writeConfig({ zones = {
        police = emptyPol,
        parkingstall = { weights = emptyStall.weights, chanceToSpawnSpecial = 15 },
    } })
    advance(61000)
    check(VehicleZoneDistribution.business.chanceToSpawnSpecial == nil
        and VehicleZoneDistribution.parkingstall.chanceToSpawnSpecial == 15,
        "仍有可用特殊區時，普通區不壓 0 且空普通區明寫改抽特殊區照用")
    -- 全部特殊區皆無可用車：所有普通區（預設與明寫）及清空成普通區的原特殊區皆強制壓 0，保留原設定與無關參數
    local allSpecialEmptyCfg = { zones = {
        police = { weights = emptyPol.weights, chanceToSpawnSpecial = 9 },
        SwatOnly = emptySwat,
        parkingstall = { weights = emptyStall.weights, chanceToSpawnSpecial = 15, chanceToSpawnBurnt = 12 },
        business = { chanceToSpawnSpecial = 25, spawnRate = 22 },
    } }
    writeConfig(allSpecialEmptyCfg)
    advance(61000)
    local diskAll = readJson(DIR .. "config.json")
    check(pol.specialCar == false and VehicleZoneDistribution.SwatOnly.specialCar == false,
        "全部特殊區清空後生效表已無任何 specialCar 區")
    check(VehicleZoneDistribution.luxuryDealership.chanceToSpawnSpecial == 0
        and VehicleZoneDistribution.business.chanceToSpawnSpecial == 0
        and VehicleZoneDistribution.parkingstall.chanceToSpawnSpecial == 0
        and pol.chanceToSpawnSpecial == 0,
        "全部特殊區無可用車時，預設與明寫的 chanceToSpawnSpecial（含清空的原特殊區）一律壓 0 避開空池 NPE")
    check(VehicleZoneDistribution.business.spawnRate == 22
        and VehicleZoneDistribution.parkingstall.chanceToSpawnBurnt == 12,
        "無特殊池只壓 chanceToSpawnSpecial，其他無關參數照用不鎖死")
    check(S.cfg.zones.business.params.chanceToSpawnSpecial == 25
        and S.cfg.zones.parkingstall.params.chanceToSpawnSpecial == 15
        and S.cfg.zones.police.params.chanceToSpawnSpecial == 9
        and diskAll.zones.business.chanceToSpawnSpecial == 25,
        "強制壓 0 不竄改使用者原始設定（S.cfg 與 config.json 保留原值）")
    -- 恢復其中一個特殊區（SwatOnly 有車，police 仍空）：預設與保留的明寫值一起恢復
    writeConfig({ zones = {
        police = { weights = emptyPol.weights, chanceToSpawnSpecial = 9 },
        parkingstall = { weights = emptyStall.weights, chanceToSpawnSpecial = 15, chanceToSpawnBurnt = 12 },
        business = { chanceToSpawnSpecial = 25, spawnRate = 22 },
    } })
    advance(61000)
    check(VehicleZoneDistribution.SwatOnly.specialCar == true
        and VehicleZoneDistribution.luxuryDealership.chanceToSpawnSpecial == nil
        and VehicleZoneDistribution.business.chanceToSpawnSpecial == 25
        and VehicleZoneDistribution.parkingstall.chanceToSpawnSpecial == 15
        and pol.chanceToSpawnSpecial == 9 and noBadWeights(),
        "任一特殊區恢復有車後，預設與明寫的 chanceToSpawnSpecial 立即恢復")
    -- 經全局停用車種把全部特殊區清光也一樣壓 0，重啟後恢復
    writeConfig({ vehicles = { ["Base.CarNormal"] = { enabled = false }, ["Base.PickUpTruck"] = { enabled = false } } })
    advance(61000)
    check(pol.specialCar == false and VehicleZoneDistribution.SwatOnly.specialCar == false
        and VehicleZoneDistribution.business.chanceToSpawnSpecial == 0 and VehicleZoneDistribution.business.spawnRate == 8,
        "經全域停用車種清空所有特殊區時，有車普通區也自動壓 0")
    -- 還原為本情境原結尾狀態，讓後續情境二十三不受影響
    writeConfig({ zones = { parkingstall = emptyStall, police = { chanceToSpawnNormal = 30 } } })
    advance(61000)
end

print("情境二十三：面板顯示實際會套用的參數（整區停用時特殊車、燒毀車是 0）")
Cl.request()
Cl.discard()
check(Cl.paramOf("police", "chanceToSpawnSpecial") == 5, "清單有車時顯示原本的值（區域沒寫就是引擎預設 5）")
Cl.batch(function()
    for s in pairs(Cl.data.base.zones.police.vehicles) do Cl.setWeight("police", s, 0) end
end)
check(Cl.paramOf("police", "chanceToSpawnSpecial") == 0 and Cl.paramOf("police", "chanceToSpawnBurnt") == 0,
    "整區停用後顯示實際會套用的 0，不是原本的 5")
Cl.setParam("police", "chanceToSpawnSpecial", 5)
check(Cl.draft.zones.police.chanceToSpawnSpecial == 5 and Cl.paramOf("police", "chanceToSpawnSpecial") == 5, "整區停用時拉到 5 記成明寫的參數")
Cl.setParam("police", "chanceToSpawnSpecial", 0)
check(Cl.draft.zones.police.chanceToSpawnSpecial == nil, "拉回實際會套用的 0 就移除覆寫，不留多餘的變更")
Cl.discard()
do
    Cl.batch(function()
        for s in pairs(Cl.data.base.zones.police.vehicles) do Cl.setWeight("police", s, 0) end
        for s in pairs(Cl.data.base.zones.SwatOnly.vehicles) do Cl.setWeight("SwatOnly", s, 0) end
    end)
    check(Cl.paramOf("business", "chanceToSpawnSpecial") == 0 and Cl.paramOf("business", "spawnRate") == 8,
        "所有特殊區清空時，未明寫的有車普通區透過 implied 顯示 0，無關參數維持原值")
    Cl.setParam("business", "chanceToSpawnSpecial", 15)
    check(Cl.draft.zones.business.chanceToSpawnSpecial == 15 and Cl.paramOf("business", "chanceToSpawnSpecial") == 0
        and Cl.effective().business.specialLocked and Cl.effective().business.params.chanceToSpawnSpecial == 0,
        "無特殊池時明寫 chanceToSpawnSpecial：草稿保留原值 15，生效表仍壓為 0")
    Cl.setParam("business", "chanceToSpawnSpecial", 0)
    check(Cl.draft.zones.business.chanceToSpawnSpecial == nil,
        "無特殊池時把普通區特殊車機率拉回 0（等於 implied）即移除覆寫")
    Cl.setParam("business", "chanceToSpawnSpecial", 15)
    Cl.resetZoneWeights("SwatOnly", { "Base.CarNormal" })
    check(not Cl.effective().business.specialLocked and Cl.paramOf("business", "chanceToSpawnSpecial") == 15
        and Cl.effective().business.params.chanceToSpawnSpecial == 15
        and Cl.paramOf("luxuryDealership", "chanceToSpawnSpecial") == 5
        and Cl.effective().luxuryDealership.params.chanceToSpawnSpecial == nil,
        "恢復特殊區後，保留的明寫值 15 與未明寫普通區預設 5 皆恢復生效")
    Cl.discard()
end

print("情境二十四：補車設定（預設關閉、範圍檢查、只寫和預設不同的值）")
local rctx = { zones = S.base.zones, aliasOf = S.base.aliasOf, scripts = S.info.scripts }
local rcfg = M.validate({ respawn = { enabled = true, unseenHours = 72 } }, rctx)
check(rcfg and rcfg.respawn.enabled == true and rcfg.respawn.unseenHours == 72 and rcfg.respawn.density == 100
    and rcfg.respawn.safehouseMargin == 10, "開啟並改門檻，其餘用預設")
check(M.validate({}, rctx).respawn.enabled == false, "沒寫這段＝關閉")
local _, rerrs = M.validate({ respawn = { unseenHours = 0, density = 5, safehouseMargin = 2.5, enabled = "yes" } }, rctx)
check(#rerrs == 4, "門檻 0、比例 5、外圍不是整數、開關不是布林都整份拒絕")
check(M.toRaw(M.validate({}, rctx)).respawn == nil, "沒寫 respawn 時轉回原格式也沒有這段")
local rch = M.changes({}, { respawn = { enabled = true, unseenHours = 72 } })
check(#rch == 2 and rch[1].k == "respawn" and rch[2].k == "respawn", "變更紀錄列出補車開關與門檻")
check(M.stallChance(16, 4) == 0.17 and M.stallChance(16, 5) == 0.33 and M.stallChance(16, 3) == 0.12
    and M.stallChance(16, 2) == 0.03 and M.stallChance(16, 1) == 0, "每格機率照引擎公式：一般 17%、高 33%、低 12%、極低 3%、無 0")
Cl.request()
Cl.discard()
Cl.setRespawn("enabled", true)
check(#Cl.changes() == 1, "面板開啟補車是一項變更")
Cl.setRespawn("enabled", false)
check(Cl.draft.respawn == nil and #Cl.changes() == 0, "關回預設就移除覆寫，草稿保持最小")
Cl.setRespawn("unseenHours", 99999)
check(Cl.respawnOf("unseenHours") == 8760, "門檻夾在 1–8760")
Cl.discard()

-- ===== 補車的假引擎（只在這幾個情境用；前面的情境不載入 MVSC_Respawn）=====
function getTimestamp() return math.floor(nowMs / 1000) end
function getWorld() return { getWorld = function() return "harness world" end } end
local MD = {}
ModData = { getOrCreate = function(key) MD[key] = MD[key] or {}; return MD[key] end }
local worldAge = 1000
function getGameTime() return { getWorldAgeHours = function() return worldAge end, getMinutesPerDay = function() return 90 end } end
function ZombRandFloat(a) return a end
function instanceof(o, cls) return type(o) == "table" and o._class == cls end
IsoDirections = { N = "N", S = "S", W = "W", E = "E" }
-- 旗標名本身當值；假格子的 has 查 flags。只認真引擎有的名字（IsoFlagType.java），打錯字在這裡就丟錯
local FLAG_NAMES = { collideN = 1, collideW = 1, WallN = 1, WallW = 1, WallNW = 1, WallSE = 1, WindowN = 1, WindowW = 1,
    DoorWallN = 1, DoorWallW = 1, doorN = 1, doorW = 1, HoppableN = 1, HoppableW = 1 }
IsoFlagType = setmetatable({}, { __index = function(_, k) return FLAG_NAMES[k] and k or error("no IsoFlagType." .. tostring(k)) end })
IsoPropertyType = { GARAGE_DOOR = "GarageDoor" }
SandboxVars = { CarSpawnRate = 4, CarAlarm = 4, EnableVehicles = true }
local SAFEHOUSES = {}
SafeHouse = { getSafehouseList = function() return javaList(SAFEHOUSES) end }
IsoWorld = { class = {} }
__classmetatables = { [IsoWorld.class] = { __index = { registerVehiclesZone = function(_, _, kind, _, _, _, _, _, props)
    if kind ~= "Vehicle" and kind ~= "ParkingStall" then return nil end
    if props and rawget(props, "Direction") == "North" then return end -- IsoDirections.valueOf 拋例外，MethodCaller 只記 log
    return { isFaceDirection = function() return props ~= nil and props.FaceDirection == true end }
end } } }
for _, sc in ipairs(SCRIPTS) do
    sc.getExtents = function() return vec(2, 1.5, 5) end
    sc.com = vec(0, 0, 0)
    sc.getCenterOfMassOffset = function() return sc.com end
end
local TYPES = {}
local function vtype(key) TYPES[key] = TYPES[key] or { key = key }; return TYPES[key] end
VehicleType.getTypeFromName = function(key) return VehicleZoneDistribution[key] and vtype(key) or nil end
VehicleType.getRandomVehicleType = function(name)
    local k = string.lower(name)
    return VehicleZoneDistribution[k] and vtype(k) or nil
end
VehicleType.hasTypeForZone = function(name) return VehicleZoneDistribution[string.lower(name)] ~= nil end
local SQ, OCC, PLACED = {}, {}, {}
local REJECT = false
local LATE = false -- 引擎要過幾幀才把剛放的車放進區塊的車輛清單（isVehicleIntersecting 暫時看不到；E2E respawn SP 實見）
local LOTZONE = { since = 500, cons = false }
LOTZONE.getHoursSinceLastSeen = function() return LOTZONE.since end
LOTZONE.haveCons = function() return LOTZONE.cons end
local function fsq(x, y)
    local s = { flags = {} }
    s.getX = function() return x end
    s.getY = function() return y end
    s.isSolidFloor = function() return true end
    s.isSolid = function() return false end
    s.isSolidTrans = function() return false end
    s.HasTree = function() return false end
    s.isWaterSquare = function() return false end
    s.isVehicleIntersecting = function() return OCC[x .. "," .. y] == true end
    s.getMovingObjects = function() return { isEmpty = function() return not s.flags.zombie end } end
    s.getDeadBody = function() return nil end
    s.getWorldObjects = function() return { isEmpty = function() return not s.flags.item end } end
    s.getObjects = function() return javaList(s.flags.built and { { _class = "IsoThumpable" } } or {}) end
    s.isOutside = function() return not s.flags.indoor end
    s.HasStairs = function() return s.flags.stairs == true end
    s.has = function(_, flag) return s.flags[flag] == true end
    s.getZone = function() return LOTZONE end
    return s
end
for x = 1020, 1070 do
    for y = 1020, 1045 do SQ[x .. "," .. y] = fsq(x, y) end
end
function getCell() return { getGridSquare = function(_, x, y, z) return z == 0 and SQ[x .. "," .. y] or nil end } end
local function fchunk(wx, wy, isNew)
    return { isNewChunk = function() return isNew == true end,
        getGridSquare = function(_, x, y, z) return z == 0 and SQ[(wx * 8 + x) .. "," .. (wy * 8 + y)] or nil end }
end
-- addVehicleDebug：車心在格子西北角；佔用車心周圍的格子（之後 isVehicleIntersecting 看得到）
-- 原版 ProfessionVehicles.CheckSwap 在 addToWorld 裡把列在換車表的車款換掉（ProfessionVehicles.lua:261-315），這裡照做
function addVehicleDebug(script, dir, skin, sq)
    local swap = ProfessionVehicles and ProfessionVehicles[string.match(script, "%.(.+)$")]
    if swap then script, skin = swap.General[1], 0 end
    local part = { getInventoryItem = function() return nil end,
        getLuaFunction = function(_, n) return n == "create" and "Vehicles.Create.Test" or nil end }
    part.setRandomCondition = function() part.randomized = true end
    local v = { script = script, dir = dir, skin = skin, x = sq.getX(), y = sq.getY(), part = part }
    v.getSqlId = function() return REJECT and -1 or 7 end
    v.setZone = function(_, z) v.zone = z end
    v.setVehicleType = function(_, t) v.vtype = t end
    v.setDoColor = function(_, b) v.doColor = b end
    v.setColorHSV = function(_, h, s, val) v.hsv = { h, s, val } end
    v.setAlarmed = function(_, b) v.alarmed = b end
    v.getPartCount = function() return 1 end
    v.getPartByIndex = function() return part end
    v.getScriptName = function() return script end
    v.setRust = function(_, r) v.rust = r end
    v.locked = true
    v.createVehicleKey = function() return { keyFor = script } end
    v.setCurrentKey = function(_, k) v.key = k end
    v.repair = function() v.repaired = true end
    local door = { setLocked = function(_, b) v.locked = b end }
    v.getPassengerDoor = function(_, seat) return seat == 0 and { getDoor = function() return door end } or nil end
    if not REJECT then
        if not LATE then
            for x = v.x - 1, v.x do
                for y = v.y - 2, v.y + 2 do OCC[x .. "," .. y] = true end
            end
        end
        PLACED[#PLACED + 1] = v
    end
    return v
end
Vehicles = { Create = { Test = function(_, part) part.created = true end } }
ME.px, ME.py, ME.pz = 5000, 5000, 0
ME.getX = function() return ME.px end
ME.getY = function() return ME.py end
ME.getZ = function() return ME.pz end
ME.getDir = function() return ME.dir or IsoDirections.N end
require "MinidoracatVehicleSpawnControl/MVSC_Respawn"
local R, T = M.Respawn, M.RespawnTrack
fire("OnServerStarted")
local H = 3600

print("情境二十五：玩家足跡（現實時間）與「這次有人來之前空了多久」")
T.init()
check(T.dir == "MinidoracatVehicleSpawnControl/respawn/harness_world/", "紀錄放在世界名子資料夾（不能當檔名的字元換成底線）")
local t0 = getTimestamp()
T.setEnabled(true, t0)
ME.px, ME.py = 10000, 10000
local home = T.key(math.floor(10000 / 64), math.floor(10000 / 64))
local farLot = T.key(math.floor(10200 / 64), math.floor(10000 / 64))
-- 只有這幾格有車位（平常由 R.buildIndex 給）；原點外的兩格給下面的跨原點存檔用
T.lots = { [home] = true, [home + 1] = true, [farLot] = true, [T.key(-1, 250)] = true, [T.key(250, -1)] = true }
T.tick(t0)
check(T.cells[home] and T.cells[home].last == t0 and T.cells[home + 1] and T.count() == 2, "玩家附近 88 格內有車位的 64×64 格記成現在，沒有車位的不記")
check(T.cells[farLot] == nil, "88 格外不記")
local homeChunk = T.key(1250, 1250)
ME.px = 20000
T.tick(t0 + 61)
local t1 = t0 + 8 * 24 * H
ME.px = 10000
T.tick(t1)
local q1, fe1 = T.quietBefore(home, homeChunk, t1)
check(q1 == t1 - t0 and fe1 == false, "離開 8 天後回來：從這次來的那刻往前算，空了 8 天")
T.tick(t1 + 300)
check(T.quietBefore(home, homeChunk, t1 + 300) == t1 - t0, "同一次來訪 5 分鐘後還是看來訪前（不是看最後一次）")
T.markRefilled(homeChunk, t1 + 300)
check(T.quietBefore(home, homeChunk, t1 + 400) < 0, "補過之後，同一次來訪不會再符合")
check(T.quietBefore(home, T.key(1251, 1250), t1 + 400) == t1 - t0, "同一格的其他區塊照常（還沒補過）")
ME.px = 20000
T.tick(t1 + 700)
check(T.quietBefore(home, T.key(1251, 1250), t1 + 700 + H) == 400 + H, "最後一次有人是 1 小時多前（已離開）：只空了 1 小時多，不到門檻")
local q2, fe2 = T.quietBefore(T.key(1, 1), T.key(8, 8), t1)
check(fe2 == true and q2 == t1 - t0, "開啟後沒人去過的格子：只能從開啟那刻算")
T.markRefilled(T.key(8, 8), t1)
local _, _, seen1 = T.quietBefore(T.key(1, 1), T.key(8, 8), t1 + H)
local _, _, seen2 = T.quietBefore(home, homeChunk, t1 + 700 + H)
check(seen1 == false and seen2 == true, "評估過（記成補過）不等於有人去過：只看足跡")
T.refilled[T.key(8, 8)] = nil

print("情境二十六：紀錄只寫伺服器本機檔，兩份輪流寫，寫到一半讀另一份")
T.save(t1 + 800)
local cells1 = T.count()
T.dir, T.enabledAt, T.cells, T.refilled = nil, nil, {}, {}
T.init()
check(T.enabledAt == t0 and T.count() == cells1 and T.refilled[homeChunk] == t1 + 300, "重開後讀回開啟時間、足跡與補過的區塊")
local mdKeys = {}
for k in pairs(MD[T.MODDATA]) do mdKeys[#mdKeys + 1] = k end
check(#mdKeys == 1 and mdKeys[1] == "worldId", "全域 ModData 只有世界識別碼，沒有玩家足跡")
T.save(t1 + 900)
local newest = T.dir .. (T.gen % 2 == 0 and "tracker-a.txt" or "tracker-b.txt")
check(FS[newest] ~= nil and FS[T.dir .. (T.gen % 2 == 0 and "tracker-b.txt" or "tracker-a.txt")] ~= nil, "兩份檔案都在")
local gen2 = T.gen
FS[newest] = string.gsub(FS[newest], "end gen=%d+\n$", "")
T.dir, T.enabledAt, T.cells = nil, nil, {}
T.init()
check(T.enabledAt == t0 and T.gen == gen2 - 1, "最新一份沒有結尾行（寫到一半當機）就讀上一份")
local realId = MD[T.MODDATA].worldId
MD[T.MODDATA].worldId = "another-world"
T.dir, T.enabledAt, T.cells = nil, nil, {}
T.init()
check(T.enabledAt == nil and T.count() == 0, "同名的另一個世界不沿用紀錄")
MD[T.MODDATA].worldId = realId
worldAge = worldAge + 10
T.dir, T.enabledAt, T.cells = nil, nil, {}
T.init()
check(T.enabledAt == nil, "世界在沒有記錄的情況下跑了 10 遊戲小時：從頭記")
worldAge = worldAge - 10
T.dir, T.enabledAt, T.cells = nil, nil, {}
T.init()
check(T.enabledAt == t0, "世界時間沒有多跑時照常讀回")
do
    local old, dir, prior = FS, T.dir, T.gen
    local receipt = dir .. "storage.txt"
    old[receipt] = "1\n" -- 從 42.23 回退整套存檔後再次升級
    local finish = privateStorage(old)
    local good = dir .. (prior % 2 == 0 and "tracker-a.txt" or "tracker-b.txt")
    local other = dir .. (prior % 2 == 0 and "tracker-b.txt" or "tracker-a.txt")
    local function adoptTracker(seed)
        for p in pairs(FS) do FS[p] = nil end
        for p, text in pairs(seed) do FS[p] = text end
        T.dir, T.enabledAt, T.cells = nil, nil, {}
        T.init()
        return T.dir == dir and T.enabledAt == t0 and rawget(FS, receipt) == "1\n"
    end
    -- 0.5.2 在 42.23 照代數奇偶輪寫進新根，遮蔽的是舊根較舊那份
    check(adoptTracker({ [other] = (string.gsub(old[good], "gen=%d+", "gen=" .. (prior + 1))) })
        and T.gen == prior + 1 and rawget(FS, good) == old[good], "新根有較新一份：採用新根並補舊根另一份")
    check(adoptTracker({ [other] = "cut" }) and T.gen == prior and rawget(FS, good) == old[good] and rawget(FS, other) == "cut",
        "新根那份是殘檔：讀舊根的完整代數，不覆寫殘檔")
    check(adoptTracker({ [other] = (string.gsub(old[good], "gen=%d+", "gen=" .. (prior - 1))) }) and T.gen == prior,
        "新根那份完整但代數較小：取舊根較大代數")
    for p in pairs(FS) do FS[p] = nil end
    T.dir, T.enabledAt, T.cells = nil, nil, {}
    T.init()
    check(T.gen == prior and rawget(FS, good) == old[good] and T.enabledAt == t0, "舊世界足跡獨立轉存，保留另一份完整代數")
    local marker = rawget(FS, receipt)
    check(marker == "1\n", "舊根有收據仍須重新確認新根")
    T.dir, FS[receipt] = nil, nil
    T.init()
    check(T.dir == dir and T.gen == prior and rawget(FS, receipt) == marker, "兩根都有足跡、無收據：採用新根並補收據")
    T.dir = nil
    T.init()
    check(T.dir == dir and T.gen == prior, "已驗證的足跡重開讀新根")
    local latest = rawget(FS, good)
    FS[good], T.dir = nil, nil
    T.init()
    check(not T.dir and rawget(FS, good) == nil, "已切換後最新一份足跡不見：停補，不退回較舊那份也不從舊根補")
    FS[good], T.dir = latest, nil
    T.init()
    local writer = getFileWriter
    getFileWriter = function(path)
        return { write = function() end, close = function() FS[path] = "cut" end }
    end
    T.save(t1 + 910)
    T.save(t1 + 920)
    getFileWriter = writer
    check(T.gen == prior and rawget(FS, good) == old[good], "足跡連續截斷不輪替完整槽")
    FS[good] = ""
    T.dir = nil
    T.init()
    check(not T.dir, "足跡兩份都壞不得用空資料覆寫")
    FS[good], FS[newest] = nil, nil
    T.init()
    check(not T.dir and not rawget(FS, good), "已切換的足跡兩份都刪除也不復活舊根")
    finish()
    T.dir = dir
    T.markAround(64, 16000, t1 + 930)
    T.markAround(16000, 64, t1 + 930)
    T.markRefilled(T.key(-1, 250), t1 + 930)
    T.save(t1 + 931)
    T.save(t1 + 932)
    local gen = T.gen
    local function reloadEdge()
        T.dir, T.cells, T.refilled = nil, {}, {}
        T.init()
        return T.dir and T.gen == gen and T.cells[T.key(-1, 250)] and T.cells[T.key(250, -1)]
            and T.refilled[T.key(-1, 250)] == t1 + 930
    end
    check(reloadEdge(), "足跡涵蓋原點兩軸外的格子，雙槽重開仍可讀")
    for _, file in ipairs({ "tracker-a.txt", "tracker-b.txt" }) do
        FS[dir .. file] = FS[dir .. file]:gsub("([cr]) %-1 250 ", "%1 -1 -65286 ")
    end
    check(reloadEdge(), "舊 Kahlua 負餘數的足跡與補車紀錄還原原鍵")
    local a, b = dir .. "tracker-a.txt", dir .. "tracker-b.txt"
    local keepA, keepB = FS[a], FS[b]
    FS[a], FS[b], T.dir = "", "", nil
    local snap, nextPoll, start = S.status, S.nextPoll, nowMs
    S.status = { ok = true, warnings = {} }
    S.nextPoll = nowMs + 1000000
    advance(1)
    local blocked = M.jsonDecode(FS[S.STATUS]).warnings[1]
    check(not T.dir and blocked and blocked:find("respawn", 1, true), "足跡損壞會在狀態檔警告")
    FS[a], FS[b] = keepA, keepB
    advance(61000)
    check(not T.dir, "不在一分鐘後重讀整張地圖")
    advance(540000)
    check(T.dir and not T.retryAt and #S.status.warnings == 0, "足跡重試成功後移除警告")
    S.status, S.nextPoll, nowMs = snap, nextPoll, start
end

print("情境二十七：車位照引擎算法（方向、步距、重複區、塞車區、2 樓）")
local reg = __classmetatables[IsoWorld.class].__index.registerVehiclesZone
local W0 = {}
reg(W0, "", "ParkingStall", 100, 200, 0, 9, 5, nil)
reg(W0, "parkingstall", "ParkingStall", 100, 300, 0, 5, 2, nil)
reg(W0, "police", "ParkingStall", 200, 200, 0, 5, 12, { Direction = "E", FaceDirection = true })
reg(W0, "", "ParkingStall", 100, 200, 0, 9, 5, nil)
reg(W0, "TrafficJamW", "ParkingStall", 0, 0, 0, 30, 30, nil)
reg(W0, "", "ParkingStall", 300, 300, 1, 9, 5, nil)
reg(W0, "Forest", "Forest", 400, 400, 0, 9, 5, nil)
reg(W0, "parkingstall", "ParkingStall", 1030, 1030, 0, 30, 5, nil)
fire("OnLoadedMapZones")
check(#R.zones == 4 and R.indexOk == true, "重複區、塞車區、2 樓、非停車區都不收")
check(R.zones[1].dir == "N" and R.zones[2].dir == "W" and R.zones[3].dir == "E" and R.zones[3].face == true, "預設朝北；寬 5 高 2 朝西；Direction 屬性照用")
local function stallsIn(ck)
    local out, flat = {}, R.byChunk[ck] or {}
    for i = 1, #flat, 3 do out[#out + 1] = flat[i + 1] .. "," .. flat[i + 2] end
    return table.concat(out, " ")
end
check(stallsIn(T.key(12, 25)) == "101,202" and stallsIn(T.key(13, 25)) == "104,202 107,202", "朝北：每 3 格一位，從原點加 1.5 起算")
check(stallsIn(T.key(12, 37)) == "102,301", "朝西：x 從原點加 2.5、y 從原點加 1.5")
check(stallsIn(T.key(25, 25)) == "202,201 202,204 202,207" and stallsIn(T.key(25, 26)) == "202,210", "朝東：每排 3 格")
check(R.stallCount == 3 + 1 + 4 + 10, "四個區共 18 個車位")

print("情境二十八：補到這一格原版的平均車數，不是補滿；只補空位、不靠近玩家")
local LOT_BLOCK = T.key(16, 16)
writeConfig({ respawn = { enabled = true } })
advance(61000)
advance(1000)
check(R.on == true and T.enabledAt ~= nil, "設定檔開啟後補車開始執行")
ME.px, ME.py = 5000, 5000
nowMs = nowMs + 8 * 24 * H * 1000
fire("LoadChunk", fchunk(129, 129))
advance(5000)
check(#PLACED == 0, "區塊載入後先等 15 秒（存檔車還在讀資料庫）")
advance(11000)
local target = R.target(10 * M.stallChance(16, 4), 100, LOT_BLOCK)
check(#PLACED == target and target >= 1 and target <= 2, "10 個空車位、每格 17%：補 " .. target .. " 台（原版平均約 1.7 台），不是補滿")
local v1 = PLACED[1]
check(v1 and v1.vtype == "parkingstall" and v1.zone == "parkingstall" and v1.part.randomized and v1.part.created
    and v1.rust == 0, "補上的車照區域參數重抽零件車況、跑零件的 create")
fire("LoadChunk", fchunk(129, 129))
advance(16000)
check(#PLACED == target, "同一次來訪重新載入區塊不會再補")
local function resetLot()
    PLACED, OCC, T.refilled = {}, {}, {}
    R.justPlaced = {}
    R.window = { start = getTimestamp(), placed = 0, blocks = 0, near = 0, blocked = 0, protected = 0, rejected = 0 }
end
do
    local reset, calls = VehicleType.Reset, 0
    VehicleType.Reset = function()
        calls = calls + 1
        if calls == 1 then error("reset failed") end
        TYPES = {}
        reset()
    end
    local ok = pcall(S.applyText, '{"schema":1}', "panel", { write = true })
    VehicleType.Reset = reset
    resetLot()
    R.fillBlock(LOT_BLOCK, getTimestamp())
    check(not ok and calls == 2 and #PLACED == target, "回滾重建 Java 車型後，補車仍能辨識原區域")
end
VehicleZoneDistribution.parkingstall.spawnRate = 99 -- 每格 100%：方便看每一道門
resetLot()
R.fillBlock(LOT_BLOCK, getTimestamp())
check(#PLACED == 10, "每格 100% 時 10 個空位都補")
resetLot()
OCC["1031,1032"], OCC["1034,1032"] = true, true
S.cfg.respawn.density = 50
R.fillBlock(LOT_BLOCK, getTimestamp())
check(R.target(10, 50, LOT_BLOCK) == 5 and #PLACED == 3, "比例 50%（目標 5 台）、已經有 2 台車：只補 3 台，已有的車算在內")
S.cfg.respawn.density = 100
resetLot()
S.cfg.respawn.density = 50
LATE = true
local hidden = {}
for x = 1040, 1058 do
    local k = x .. ",1032"
    if SQ[k] then hidden[k], SQ[k] = SQ[k], nil end
end
R.fillBlock(LOT_BLOCK, getTimestamp()) -- 單人先載入西邊 3 個車位所在的區塊
for k, s in pairs(hidden) do SQ[k] = s end
R.fillBlock(LOT_BLOCK, getTimestamp()) -- 其餘區塊下一幀才載入，剛放的車還看不到
LATE = false
check(#PLACED == R.target(10, 50, LOT_BLOCK), "區塊分兩次載入、剛放的車還看不到：合計仍只補到目標 "
    .. R.target(10, 50, LOT_BLOCK) .. " 台（實際 " .. #PLACED .. "）")
S.cfg.respawn.density = 100
resetLot()
SQ["1033,1033"].flags.item = true
R.fillBlock(LOT_BLOCK, getTimestamp())
check(#PLACED == 8 and R.window.blocked == 2, "地上有物品的車位不放（車身含旋轉餘量，跨到相鄰兩格的範圍）")
SQ["1033,1033"].flags.item = nil
resetLot()
for _, sc in ipairs(SCRIPTS) do sc.com = vec(0, 0, 0.9) end -- 重心偏 0.9 格：車框南北各多查一格（y 1029 在停車區北邊外面）
SQ["1033,1029"].flags.item = true
R.fillBlock(LOT_BLOCK, getTimestamp())
check(#PLACED == 8 and R.window.blocked == 2, "補車的車框也把重心偏移算進去（偏 0.9 格：車框多出的那一格有物品，兩個車位不放）")
for _, sc in ipairs(SCRIPTS) do sc.com = vec(0, 0, 0) end
SQ["1033,1029"].flags.item = nil
resetLot()
ME.px, ME.py = 1045, 1110
R.fillBlock(LOT_BLOCK, getTimestamp())
check(#PLACED == 0 and R.window.near == 10, "玩家 88 格內一台都不放")
ME.px, ME.py = 5000, 5000
resetLot()
SAFEHOUSES[1] = { getX = function() return 1000 end, getY = function() return 1000 end, getX2 = function() return 1030 end, getY2 = function() return 1030 end }
R.fillBlock(LOT_BLOCK, getTimestamp())
check(#PLACED == 6 and R.window.protected == 4, "安全屋外圍 10 格加半個車身內不放（車心 x < 1043 的 4 格）")
SAFEHOUSES[1] = nil
resetLot()
LOTZONE.cons = true
R.fillBlock(LOT_BLOCK, getTimestamp())
check(#PLACED == 0 and R.window.protected == 10, "玩家在這區蓋過東西就不補")
LOTZONE.cons = false
resetLot()
LOTZONE.since = worldAge - 1
R.fillBlock(LOT_BLOCK, getTimestamp())
check(#PLACED == 0, "沒人去過的區（只有引擎生故事時的標記）不補")
LOTZONE.since = 500
resetLot()
LOTZONE.since = worldAge - 1 -- 專用伺服器只在看見室內格子時更新區域（IsoGridSquare.CalcVisibility），戶外停車場常常沒記到
local seenAt = getTimestamp() - math.floor(7.5 * 24 * H) -- 足跡：開啟後、7.5 天前有人來過這一格
T.cells[LOT_BLOCK] = { last = seenAt, start = seenAt - H }
R.fillBlock(LOT_BLOCK, getTimestamp())
check(#PLACED == 10, "引擎沒記到（多人只認看過室內），足跡有開啟後的來訪紀錄：照補")
T.cells[LOT_BLOCK] = nil
LOTZONE.since = 500
resetLot()
LOTZONE.since = worldAge - 1 -- 這次來訪前沒人看過
R.fillBlock(LOT_BLOCK, getTimestamp())
LOTZONE.since = 0 -- 玩家這次走進去看到了
R.fillBlock(LOT_BLOCK, getTimestamp()) -- 同一次來訪，區塊又排進佇列一次
check(#PLACED == 0, "這次來訪才第一次看見的區：同一次來訪再載入也不補")
LOTZONE.since = 500
resetLot()
for wx = 128, 132 do fire("LoadChunk", fchunk(wx, 129, true)) end
R.fillBlock(LOT_BLOCK, getTimestamp())
check(#PLACED == 0, "這次才第一次生成的區塊交給引擎，不補")
resetLot()
REJECT = true
R.fillBlock(LOT_BLOCK, getTimestamp())
check(#PLACED == 0 and R.window.rejected == 10, "引擎沒把車放進世界（sqlId -1）不算數、不改車況")
REJECT = false
resetLot()
T.enabledAt = getTimestamp() - H
LOTZONE.since = 200
R.fillBlock(LOT_BLOCK, getTimestamp())
check(#PLACED == 0, "剛開啟 1 小時、引擎記錄 200 遊戲小時前有人（約現實 12.5 小時）：不到 168 小時")
resetLot()
LOTZONE.since, worldAge = 3000, 5000
R.fillBlock(LOT_BLOCK, getTimestamp())
check(#PLACED == 10, "引擎記錄 3000 遊戲小時前有人（約現實 187 小時）：開啟當天就補")
worldAge = 1000
LOTZONE.since = 500
do
    T.markAround(1045, 1120, getTimestamp())
    T.save(getTimestamp())
    local a, b, since, cells = T.dir .. "tracker-a.txt", T.dir .. "tracker-b.txt", T.enabledAt, T.count()
    local keepA, keepB = FS[a], FS[b]
    FS[S.CONFIG] = nil
    S.base, T.dir, T.enabledAt, T.cells, T.refilled, R.cfgSeen, R.on = nil, nil, nil, {}, {}, nil, false
    fire("OnInitGlobalModData", false)
    advance(61000)
    advance(1000)
    check(S.status.ok and S.status.rebuilt and not R.on and FS[a] == keepA and FS[b] == keepB, "設定檔不見、重建預設：補車先停著，不清足跡")
    FS[S.CONFIG] = '{"schema":1}'
    advance(61000)
    advance(61000)
    check(S.lastText == '{"schema":1}' and S.status.rebuilt and not R.on and FS[a] == keepA and FS[b] == keepB, "把重建的預設重存一次：足跡也不清")
    M.ServerNet.handlers.restore(ME, { revision = S.status.rebuilt.restore })
    advance(1000)
    check(cells > 0 and R.on and T.enabledAt == since and T.count() == cells, "還原後補車接著原本的足跡")
end
print("情境二十八（續）：有人去過的停車場，空滿門檻後不管多久都補")
do
    local DAY = 24 * H
    nowMs = nowMs + 100 * DAY * 1000 -- 假時鐘從 0 附近起算，下面要用到「40 天前」
    VehicleZoneDistribution.parkingstall.spawnRate = 99 -- 每格 100%：補滿 10 台
    local keepHours, keepEnabled, keepCells = S.cfg.respawn.unseenHours, T.enabledAt, T.cells
    local function threshold(hours)
        S.cfg.respawn.unseenHours = hours
    end
    -- 重啟：只留得下存過檔的東西
    local function restart()
        T.dir, T.enabledAt, T.cells, T.refilled = nil, nil, {}, {}
        T.savedAt, T.pending, T.marked, R.queue, R.justPlaced = nil, false, {}, {}, {}
        T.init()
    end
    local function near(now) T.markAround(1045, 1120, now) end -- 88 格內、但離停車位夠遠
    -- 第 0 天開啟補車、有人來過（visited），之後每天存檔一次，第 days 天重啟後有人回來；回傳補了幾台
    local function comeBack(hours, days, visited, later)
        resetLot()
        threshold(hours)
        local t = getTimestamp()
        T.enabledAt, T.cells = t, {}
        if visited then near(t + 60) end
        for d = 1, math.floor(days) do T.save(t + d * DAY) end
        if later then threshold(later) end
        local back = t + 60 + math.floor(days * DAY)
        T.save(back - 1)
        restart()
        near(back)
        R.fillBlock(LOT_BLOCK, back + 15)
        return #PLACED, back
    end
    local EXTRA = { 0.5, 0.99, 1.01, 7, 30, 90 } -- 比門檻多空了幾天
    for _, hours in ipairs({ 72, 168 }) do
        local seen = { outdoor = "", indoor = "", never = "" }
        for _, extra in ipairs(EXTRA) do
            for kind in pairs(seen) do
                LOTZONE.since = kind == "indoor" and 500 or worldAge - 1 -- 多人伺服器只有看過室內才有引擎紀錄
                seen[kind] = seen[kind] .. " " .. comeBack(hours, hours / 24 + extra, kind ~= "never")
            end
        end
        LOTZONE.since = worldAge - 1
        check(seen.outdoor == " 10 10 10 10 10 10", "門檻 " .. hours .. " 小時、戶外有人去過：多空 0.5～90 天都補滿 10 台（" .. seen.outdoor .. " ）")
        check(seen.indoor == " 10 10 10 10 10 10", "門檻 " .. hours .. " 小時、有室內紀錄：照舊都補（" .. seen.indoor .. " ）")
        check(seen.never == " 0 0 0 0 0 0", "門檻 " .. hours .. " 小時、從來沒人去過：都不補（" .. seen.never .. " ）")
        check(comeBack(hours, hours / 24 - 0.1, true) == 0, "門檻 " .. hours .. " 小時：差 0.1 天還沒滿就不補")
    end
    check(comeBack(72, 5, true, 168) == 0 and comeBack(72, 30, true, 168) == 10, "空著的期間門檻改大：空 5 天不補、空 30 天補")
    check(comeBack(168, 5, true, 72) == 10 and comeBack(168, 2, true, 72) == 0, "空著的期間門檻改小：空 5 天就補、空 2 天不補")

    -- 補過之後一直有人在，待得比門檻還久
    local _, back = comeBack(72, 30, true)
    for h = 0, 80 * 6 do near(back + h * 600) end
    T.save(back + 80 * H)
    PLACED, OCC, R.justPlaced = {}, {}, {} -- 車都被開走，區塊卸下又載入
    R.fillBlock(LOT_BLOCK, back + 80 * H + 20)
    check(#PLACED == 0, "同一次來訪待了 80 小時（門檻 72）：不補第二次")
    for h = 80 * 6, 80 * 6 + 1 do near(back + h * 600) end
    near(back + 80 * H + 600 + 73 * H)
    R.fillBlock(LOT_BLOCK, back + 80 * H + 600 + 73 * H + 15)
    check(#PLACED == 10, "離開後再空滿門檻：照常補")
    local visit = select(2, comeBack(72, 30, true))
    PLACED, OCC, R.justPlaced = {}, {}, {}
    T.refilled[T.key(129, 129)] = nil -- 這個區塊這次來訪還沒載入過
    for h = 0, 80 * 6 do near(visit + h * 600) end
    T.save(visit + 80 * H)
    R.fillBlock(LOT_BLOCK, visit + 80 * H + 20)
    check(#PLACED > 0 and #PLACED < 10, "同一格裡這次第一次載入的區塊：旁邊的人待再久都照補（" .. #PLACED .. " 台），補過的不補")
    -- 離開、再空滿門檻、又有人來：補過的紀錄被足跡蓋過，才從檔案拿掉
    for h = 80 * 6, 80 * 6 + 1 do near(visit + h * 600) end
    T.save(visit + 81 * H)
    local kept = 0
    for _ in pairs(T.refilled) do kept = kept + 1 end
    T.save(visit + 82 * H)
    check(kept == 0 and next(T.refilled) == nil, "離開後補過的紀錄就不用留（足跡更晚）")
    resetLot()
    local at = getTimestamp()
    T.enabledAt = at - 40 * DAY
    T.cells = { [LOT_BLOCK] = { last = at, start = at - 72 * H + 20, prev = at - 30 * DAY } }
    for _, ck in ipairs(R.chunksOfBlock[LOT_BLOCK]) do T.refilled[ck] = at - 72 * H - 20 end
    T.save(at)
    R.fillBlock(LOT_BLOCK, at + 15)
    check(#PLACED == 0, "足跡比補車晚更新 40 秒：補過的紀錄到期那一刻也不補第二次")

    -- 30 天前只從旁邊經過（足跡記了、那一格沒載入）；這次才第一次生成
    local function firstGenerated(reload, hours)
        resetLot()
        threshold(hours or 72)
        local t = getTimestamp()
        T.enabledAt, T.cells = t - 40 * DAY, {}
        near(t - 30 * DAY)
        near(t)
        T.save(t)
        if reload == "enterFresh" or reload == "enterOff" then T.setEnabled(false, t) end -- 上次是關著的，進場前才開／進場後才開
        local entering = reload == "enter" or reload == "enterFresh" or reload == "enterOff"
        if entering then T.dir, T.enabledAt, T.cells, R.on, R.cfgSeen = nil, nil, {}, false, nil end -- 單人進場：第一批區塊比第一個 tick 早，還沒讀檔
        if reload ~= "none" then
            for wx = 128, 132 do fire("LoadChunk", fchunk(wx, 129, true)) end
        end
        if entering then
            T.init()
            S.cfg.respawn.enabled = reload ~= "enterOff"
            R.configure(S.cfg, getTimestamp())
            S.cfg.respawn.enabled = true
            R.configure(S.cfg, getTimestamp())
        end
        if reload == "restart" then advance(10000) end -- 10 秒內存檔；專用伺服器關服不觸發 OnSave
        if reload == "paused" then nowMs = nowMs + 10000; fire("OnTickEvenPaused") end -- 沒人在線就暫停，只剩這個事件
        if reload == "restart" or reload == "paused" then restart() end
        for wx = 128, 132 do fire("LoadChunk", fchunk(wx, 129)) end
        local now = getTimestamp()
        near(now)
        R.fillBlock(LOT_BLOCK, now + 20)
        return #PLACED
    end
    check(firstGenerated("none") == 10, "對照：同樣的足跡、沒有重新生成，會補滿")
    check(firstGenerated("enter") == 0, "單人進場時第一批剛生成的區塊（足跡檔還沒讀）：不補")
    LOTZONE.since = 500 -- 同一個引擎區域的別處 500 遊戲小時前有人看過，換算成 31 現實小時
    check(firstGenerated("enterFresh", 24) == 0, "上次關著、進場前才開補車，第一批剛生成的區塊：不補")
    check(firstGenerated("enterOff", 24) == 10, "關著進場、之後才在面板開啟：進場那批照引擎的時間換算，不多等一個門檻")
    LOTZONE.since = worldAge - 1
    check(firstGenerated("paused") == 0, "剛生成完玩家就離線、伺服器暫停 10 秒後關服：不補")
    check(firstGenerated("reload") == 0, "引擎剛照原版生過車的格，同一次來訪卸下又載入：不補")
    check(firstGenerated("restart") == 0, "引擎剛照原版生過車的格，馬上重啟再回來：不補")

    -- 補完馬上重啟，沒有 OnSave
    resetLot()
    local n = getTimestamp()
    T.enabledAt, T.cells = n - 40 * DAY, {}
    near(n - 30 * DAY)
    near(n)
    T.save(n)
    R.fillBlock(LOT_BLOCK, n)
    check(#PLACED == 10, "30 天沒人的停車場：剛輪存完就補滿")
    advance(10000)
    PLACED, OCC = {}, {}
    restart()
    near(getTimestamp())
    R.fillBlock(LOT_BLOCK, getTimestamp() + 20)
    check(#PLACED == 0, "補完 10 秒後重啟：補過的紀錄已經存檔，不會再補一次")

    -- 沒人去過、只評估過的停車場：評估的紀錄滿了門檻也不算有人去過
    resetLot()
    LOTZONE.since = worldAge - 1
    T.cells = {}
    for _, ck in ipairs(R.chunksOfBlock[LOT_BLOCK]) do T.refilled[ck] = n - 100 * H end
    near(n)
    R.fillBlock(LOT_BLOCK, n + 15)
    check(#PLACED == 0, "沒人去過、100 小時前評估過（門檻 72）：不補")

    -- 舊版的檔案：沒有車位的格讀進來、下次存檔丟掉；新檔每一行舊版都讀得懂（舊版遇到不認得的行會整份判壞、停止補車）
    T.cells[T.key(300, 300)] = { last = n, start = n }
    T.save(n + 60)
    local text = FS[T.dir .. (T.gen % 2 == 0 and "tracker-a.txt" or "tracker-b.txt")]
    local cells, bad = 0, 0
    for line in string.gmatch(text, "[^\n]+") do
        if string.find(line, "^c %-?%d+ %-?%d+ %d+ %d+ %d+$") then cells = cells + 1
        elseif not string.find(line, "^r %-?%d+ %-?%d+ %d+$") and not string.find(line, "^# MinidoracatVehicleSpawnControl respawn tracker v1$")
            and not string.find(line, "^gen=%d+ world=%S+ enabledAt=%d+ savedAt=%d+ worldAge=[%d%.]+$") and line ~= "end gen=" .. T.gen then bad = bad + 1 end
    end
    check(T.cells[T.key(300, 300)] == nil and cells == T.count() and bad == 0, "沒有車位的格存檔時丟掉，格式和舊版相同")

    -- 有一個停車區沒能登記進索引：分不出哪些格沒有車位，足跡一格都不能丟
    reg(W0, "parkingstall", "ParkingStall", 5000, 5000, 0, 9, 5, setmetatable({}, { __index = function(_, k)
        if k == "Direction" then error("broken property table") end
    end }))
    fire("OnLoadedMapZones")
    local lost = T.key(78, 78)
    T.cells[lost] = { last = n, start = n }
    T.save(n + 61)
    T.save(n + 62)
    check(R.indexError and R.indexOk and T.cells[lost] ~= nil, "有停車區登記失敗：其他照補，足跡全部留著")
    T.markAround(78 * 64 + 30, 78 * 64 + 30, n + 5000)
    check(T.cells[lost].last == n + 5000 and T.cells[T.key(77, 77)] == nil, "登記失敗的停車區：已有的足跡照樣更新，不新增別的格")
    R.indexError = nil
    reg(W0, "parkingstall", "ParkingStall", 5000, 5000, 0, 9, 5, { Direction = "North" })
    check(R.indexError ~= nil, "引擎沒收下停車區（Direction 寫錯）：也算登記失敗")
    R.indexError = nil
    reg(W0, "Forest", "Forest", 400, 400, 0, 9, 5, nil)
    fire("OnLoadedMapZones")
    T.save(n + 63)
    check(T.cells[lost] == nil and T.count() > 0, "索引完整時才丟沒有車位的格")

    -- 索引這次開服沒建成
    local count, since = T.count(), T.enabledAt
    R.indexOk = false
    R.configure(S.cfg, n)
    check(R.on == false and T.enabledAt == since and T.count() == count and count > 0, "停車區索引沒建成：只停補，不清足跡")
    R.indexOk = true
    R.configure(S.cfg, n)

    -- 卸下又載入：存檔車是跟著第二次載入才讀回來的
    resetLot()
    R.queue = {}
    T.enabledAt = getTimestamp() - 40 * DAY
    T.cells[LOT_BLOCK] = { last = getTimestamp() - 30 * DAY, start = getTimestamp() - 30 * DAY }
    fire("LoadChunk", fchunk(129, 129))
    advance(10000)
    fire("LoadChunk", fchunk(129, 129))
    advance(10000)
    check(#PLACED == 0, "10 秒內卸下又載入：從第二次載入重新等 15 秒")
    advance(6000)
    check(#PLACED > 0, "第二次載入滿 15 秒後才補")
    R.queue = {}
    threshold(keepHours)
    T.enabledAt, T.cells, LOTZONE.since = keepEnabled, keepCells, 500
    resetLot()
end
VehicleZoneDistribution.parkingstall.spawnRate = nil
writeConfig({})
advance(61000)
advance(1000)
check(R.on == false and T.enabledAt == nil and T.count() == 0, "關閉後停止記錄並清掉足跡")
do
    local sumMp = R.summary()
    local realIsServer = isServer
    isServer = function() return false end
    local sumSp = R.summary()
    isServer = realIsServer
    Cl.request()
    check(sumMp.minDist == R.MP_MIN and sumSp.minDist == R.SP_MIN and Cl.data.respawn and Cl.data.respawn.minDist == R.MP_MIN,
        "R.summary().minDist 依多人／單人回報最小距離並隨快照送到客戶端")
end

print("情境二十九：生成到身邊（由近到遠、不疊車、牆與室內、樓上、權限、亂送的參數）")
PLACED, OCC, R.spawned, R.loaded, R.loadedOld = {}, {}, {}, {}, {}
ME.px, ME.py, ME.dir = 1045, 1035, IsoDirections.E
-- R.spawned 的車框 { x0, y0, x1, y1 } 裡每一格都要符合 ok(x, y)
local function boxAll(b, ok)
    for x = b[1], b[3] do
        for y = b[2], b[4] do
            if not ok(x, y) then return false end
        end
    end
    return true
end
local function awayFromMe(x, y) return math.max(math.abs(x - ME.px), math.abs(y - ME.py)) > 1 end
LATE = true -- 兩台都在引擎還看不到時放：第二台只能靠 R.spawned 避開第一台
local v1 = R.spawnNear(ME, "Base.CarNormal", 2)
check(v1 and v1.skin == 2 and v1.dir == "E" and math.max(math.abs(v1.x - ME.px), math.abs(v1.y - ME.py)) == 3,
    "放在最近能放下的一圈（3 格）、用指定塗裝、車頭朝玩家面向")
check(v1 and boxAll(R.spawned[1], awayFromMe), "車框不含玩家周圍一格")
local v2 = R.spawnNear(ME, "Base.CarNormal", 0)
LATE = false
local b1, b2 = R.spawned[1], R.spawned[2]
check(v2 and b2 and (b2[1] > b1[3] or b1[1] > b2[3] or b2[2] > b1[4] or b1[2] > b2[4]), "連按兩次：第一台引擎還看不到，第二台不疊在第一台上")
PLACED, OCC, R.spawned = {}, {}, {}
for _, s in pairs(SQ) do
    if s.getY() <= ME.py - 2 then s.flags.indoor = true end
    if s.getX() == ME.px - 2 then s.flags.WallW = true end
end
local v3 = R.spawnNear(ME, "Base.CarNormal", 0)
check(v3 and boxAll(R.spawned[1], function(x, y) local s = SQ[x .. "," .. y]; return not s.flags.indoor and not s.flags.WallW end),
    "車框避開室內與牆（北半邊是室內、西邊兩格有一道牆）")
-- 戶外、沒有牆旗標、squareFree 也擋不到的三種：北邊一排關著的車庫門、西邊戶外樓梯、南邊圍籬門。只剩東邊放得下
PLACED, OCC, R.spawned = {}, {}, {}
for _, s in pairs(SQ) do
    s.flags.indoor, s.flags.WallW = nil, nil
    if s.getY() <= ME.py - 2 then s.flags.GarageDoor = true end
    if s.getX() <= ME.px - 2 then s.flags.stairs = true end
    if s.getY() >= ME.py + 4 then s.flags.doorN = true end
end
local v4 = R.spawnNear(ME, "Base.CarNormal", 0)
check(v4 and boxAll(R.spawned[1], function(x, y) local s = SQ[x .. "," .. y]; return not (s.flags.GarageDoor or s.flags.stairs or s.flags.doorN) end),
    "車框避開車庫門、戶外樓梯、圍籬門")
for _, s in pairs(SQ) do s.flags.GarageDoor, s.flags.stairs, s.flags.doorN, s.flags.item = nil, nil, nil, true end
local none, why = R.spawnNear(ME, "Base.CarNormal", 0)
check(none == nil and why == "noroom" and #PLACED == 1, "12 格內沒有空地：回 noroom、不放車")
for _, s in pairs(SQ) do s.flags.item = nil end
ME.pz = 1
local _, upWhy = R.spawnNear(ME, "Base.CarNormal", 0)
ME.pz = -1
local _, downWhy = R.spawnNear(ME, "Base.CarNormal", 0)
ME.pz = 0
check(upWhy == "upstairs" and downWhy == "upstairs" and #PLACED == 1, "樓上與地下室都不放（規格：只放 z=0；原版 /addvehicle 只拒樓上）")
R.spawned = {}
REJECT = true
local rj, rjWhy = R.spawnNear(ME, "Base.CarNormal", 0)
REJECT = false
check(rj == nil and rjWhy == "rejected" and #R.spawned == 0, "引擎沒放進世界（sqlId -1）：回 rejected、不記成剛放的車")
PLACED, OCC, R.spawned = {}, {}, {}
local carScript = ScriptManager.instance:getVehicle("Base.CarNormal")
carScript.com = vec(0, 0.3, 3) -- MOD 拖車那種重心偏移：車身往一頭多伸 3 格
local vc = R.spawnNear(ME, "Base.CarNormal", 0)
carScript.com = vec(0, 0, 0)
local bc = R.spawned[1]
check(vc and bc and bc[3] - bc[1] + 1 >= 12 and boxAll(bc, awayFromMe), "車框把重心偏移算進去（車長 5、偏 3 格：車頭朝東的車框至少 12 格寬）")
PLACED, OCC, R.spawned = {}, {}, {}
-- 原版換車表（VanSeats_Mural → 當地壁畫車）不能把玩家選的車款換掉；放完換車表要原樣還原（自然生車與補車照常換）
local muralSwap = { General = { "Base.VanSeats_LadyDelighter" } }
ProfessionVehicles = { CarNormal = muralSwap }
local vs = R.spawnNear(ME, "Base.CarNormal", 3)
check(vs and vs.script == "Base.CarNormal" and vs.skin == 3 and ProfessionVehicles.CarNormal == muralSwap,
    "原版換車表裡的車款照選的車款與塗裝生成，換車表放完就還原")
ProfessionVehicles = nil
PLACED, OCC, R.spawned = {}, {}, {}
local beside = fchunk(math.floor((ME.px + 10) / 8), math.floor(ME.py / 8), false) -- 不是玩家所在的區塊，但在搜尋範圍內
fire("LoadChunk", beside)
local sv, svWhy = R.spawnNear(ME, "Base.CarNormal", 0)
check(sv == nil and svWhy == "settling" and #PLACED == 0, "MP 身邊的舊區塊剛載入（存檔車還沒讀回）：回 settling、不放車")
nowMs = nowMs + R.SETTLE_MP * 1000
check(R.spawnNear(ME, "Base.CarNormal", 0) ~= nil, "等滿 R.SETTLE_MP 秒就照常放")
PLACED, OCC, R.spawned, R.loaded, R.loadedOld = {}, {}, {}, {}, {}
fire("LoadChunk", fchunk(math.floor(ME.px / 8), math.floor(ME.py / 8), true))
check(R.spawnNear(ME, "Base.CarNormal", 0) ~= nil, "新區塊沒有存檔車要讀回：剛載入也照放")
-- 車框碰不到、但 isVehicleIntersecting 會查到的鄰近區塊（車框最遠 16 格，再外 4 格）：那裡的存檔車車身可能伸進車框
PLACED, OCC, R.spawned, R.loaded, R.loadedOld = {}, {}, {}, {}, {}
fire("LoadChunk", fchunk(math.floor((ME.px + 20) / 8), math.floor(ME.py / 8), false))
local fv, fvWhy = R.spawnNear(ME, "Base.CarNormal", 0)
check(fv == nil and fvWhy == "settling" and #PLACED == 0, "車框外 4 格內的舊區塊剛載入也等（那裡的車可能伸進車框）")
R.loaded, R.loadedOld = {}, {}
PLACED, OCC, R.spawned = {}, {}, {}
local results = {}
local function onSpawnResult(e, a) if e == "spawnResult" then results[#results + 1] = a end end
Cl.on(onSpawnResult)
Cl.spawn("Base.CarNormal", 99)
local car = PLACED[1]
check(results[1] and results[1].ok and results[1].full == "Base.CarNormal" and car and car.skin == 2,
    "面板送 spawn：伺服器放車並回 spawnResult；塗裝序號 99 夾到最後一款（3 款 → 2）")
check(car and car.key and car.key.keyFor == "Base.CarNormal" and car.repaired and car.locked == false,
    "車況同原版 /addvehicle：鑰匙插在車上、修好、駕駛座車門解鎖")
manip = false
Cl.spawn("Base.CarNormal", 0)
check(results[2] and results[2].ok == false and results[2].reason == "denied" and #PLACED == 1, "少 ManipulateVehicle：回 denied、不放車")
manip, admin = true, false
sent = {}
Cl.spawn("Base.CarNormal", 0)
check(sent[1] == "denied" and #sent == 1 and #results == 2 and #PLACED == 1, "少 SandboxOptions：整個命令被拒，不放車")
admin = true
Cl.spawn("MVSCPreview.PreviewBurnt01", 0)
Cl.spawn("Base.NoSuchCar", 0)
Cl.spawn({ "Base.CarNormal" }, { 1 })
check(results[3] and results[3].reason == "unknown" and results[4] and results[4].reason == "unknown"
    and results[5] and results[5].reason == "unknown" and #PLACED == 1, "預覽代理車種、不存在的車名、亂送的型別：回 unknown、不放車")
Cl.off(onSpawnResult)

print()
if failures > 0 then
    print(failures .. " 項失敗")
    os.exit(1)
end
print("全部通過")
