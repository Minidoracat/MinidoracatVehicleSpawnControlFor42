-- MinidoracatVehicleSpawnControl 面板共用：主題色（MinidoracatUI 框架，缺席時退回同值直角）、文字、數字格式、區域分組。
require "MinidoracatVehicleSpawnControl/MVSC_Client"

local M = MinidoracatVehicleSpawnControl
local U = {}
M.UI = U

-- 家族 UI 框架（require=MinidoracatUIFor42）；缺席或版本不符就用同值色票＋直角繪製，不帶半套狀態運行
if not (MinidoracatUI and MinidoracatUI.v1) then pcall(require, "MinidoracatUI/V1") end
local FW = MinidoracatUI and MinidoracatUI.v1
local fwOk = FW ~= nil and FW.API_MAJOR == 1 and FW.API_REVISION >= 1 and FW.Theme ~= nil
if fwOk and FW.API_REVISION >= 24 and FW.CAPABILITIES and FW.CAPABILITIES.whatsNew and FW.WhatsNew then
    FW.WhatsNew.register({
        modId = "MinidoracatVehicleSpawnControlFor42",
        since = "0.6.0",
        name = "IGUI_MVSC_Title",
        text = "IGUI_MVSC_WhatsNew",
    })
end
U.theme = fwOk and FW.Theme.create({ variant = "dark" }) or nil
U.COL = U.theme and U.theme.colors or {
    surface = { r = 0, g = 0, b = 0, a = 0.8 }, well = { r = 0, g = 0, b = 0, a = 0.5 },
    border = { r = 0.4, g = 0.4, b = 0.4, a = 1 }, text = { r = 1, g = 1, b = 1, a = 1 },
    textMuted = { r = 0.62, g = 0.62, b = 0.62, a = 1 }, textFaint = { r = 0.55, g = 0.55, b = 0.55, a = 1 },
    accent = { r = 1, g = 0.85, b = 0.4, a = 1 }, hover = { r = 1, g = 1, b = 1, a = 0.06 },
    selected = { r = 1, g = 1, b = 1, a = 0.12 }, errorSurface = { r = 0.3, g = 0.05, b = 0.05, a = 0.5 },
    errorText = { r = 0.9, g = 0.35, b = 0.3, a = 1 },
}
U.COL.warning = U.COL.warning or { r = 1, g = 0.55, b = 0.2, a = 1 } -- 框架 rev 18 起才有，值相同
-- 琥珀底上的文字用深色（淺底 4.5:1），危險操作用 errorText（全面板唯一的紅）
U.COL.onAccent = { r = 0.1, g = 0.08, b = 0.02, a = 1 }

function U.fill(el, x, y, w, h, token, shape)
    local c = type(token) == "table" and token or U.COL[token]
    if not c then return end
    if U.theme then U.theme:fill(el, x, y, w, h, c, shape)
    else el:drawRect(x, y, w, h, c.a, c.r, c.g, c.b) end
end

function U.border(el, x, y, w, h, token, shape)
    local c = type(token) == "table" and token or U.COL[token]
    if not c then return end
    if U.theme then U.theme:border(el, x, y, w, h, c, shape)
    else el:drawRectBorder(x, y, w, h, c.a, c.r, c.g, c.b) end
end

function U.text(el, s, x, y, token, font)
    local c = type(token) == "table" and token or U.COL[token or "text"]
    el:drawText(tostring(s), x, y, c.r, c.g, c.b, c.a, font or UIFont.Small)
end

function U.textRight(el, s, x, y, token, font)
    local c = type(token) == "table" and token or U.COL[token or "text"]
    el:drawTextRight(tostring(s), x, y, c.r, c.g, c.b, c.a, font or UIFont.Small)
end

-- 文字截斷：寬度不夠就加 …，完整值由呼叫端放進 tooltip／資訊欄
function U.fit(s, w, font)
    s = tostring(s)
    local tm = getTextManager()
    font = font or UIFont.Small
    if tm:MeasureStringX(font, s) <= w then return s end
    local n = string.len(s)
    while n > 1 and tm:MeasureStringX(font, string.sub(s, 1, n) .. "...") > w do n = n - 1 end
    return string.sub(s, 1, n) .. "..."
end

-- 不把 nil 傳進 getText（42.20 起所有翻譯值都跑 String.formatted，佔位只用 %1–%4）
function U.T(key, a, b, c, d)
    local k = "IGUI_MVSC_" .. key
    if a == nil then return getText(k) end
    if b == nil then return getText(k, a) end
    if c == nil then return getText(k, a, b) end
    if d == nil then return getText(k, a, b, c) end
    return getText(k, a, b, c, d)
end

function U.num(v)
    if v == nil then return "-" end
    if v == math.floor(v) then return tostring(math.floor(v)) end
    -- 兩位小數：去掉尾端的 0 與小數點（1.999 -> "2"）；四捨五入成 0 的正數寫 "<0.01"，不和「不生成」的 0 混淆
    local s = string.format("%.2f", v):gsub("0+$", ""):gsub("%.$", "")
    if s == "0" and v > 0 then return "<0.01" end
    return s
end

-- 輸入框的初值：讀得回的數字（不用 U.num 的 "<0.01"），小數留到 6 位。呼叫端靠「文字沒改」判斷原樣確認、不寫回，
-- 所以不必讀回原值（1.1 * 100 這類浮點誤差照樣顯示 110），只是極小的正數不能縮成 "0"：那時往上加位數（最多 15 位）
function U.numInput(v)
    if v == math.floor(v) then return tostring(math.floor(v)) end
    local s
    for p = 6, 15 do
        s = string.format("%." .. p .. "f", v):gsub("0+$", ""):gsub("%.$", "")
        if tonumber(s) ~= 0 then return s end
    end
    return s
end

-- 一項設定變更（M.changes 的元素）的值格式化與呈現；確認框、變更紀錄與單句摘要共用
local PARAM_LABEL = { spawnRate = "ParamSpawnRate", chanceToSpawnBurnt = "ParamBurnt", chanceToSpawnSpecial = "ParamSpecial",
    baseVehicleQuality = "ParamQuality", chanceToSpawnNormal = "ParamNormal", chanceToPartDamage = "ParamPartDamage",
    chanceToSpawnKey = "ParamKey" }

U.CHANGE_GROUPS = { "source", "vehicle", "zone", "respawn", "policy" }

local function carName(s)
    local v = M.Client.data and M.Client.data.catalog[s]
    return v and v.display or s
end

local function mult(v) return "x" .. U.num(v) end

-- 單一值格式化：withUnit 為 true 時補車門檻／安全屋距離附單位（表格儲存格用）；false 留純數字給單句翻譯模板接單位
local function formatChangeValue(e, v, withUnit)
    local T = U.T
    if e.k == "policy" then
        return v == "disable" and T("NewDisable", nil, nil, nil, nil) or T("NewKeep", nil, nil, nil, nil)
    elseif e.k == "respawn" and e.p == "enabled" then
        return T(v == true and "RespawnOn" or "RespawnOff", nil, nil, nil, nil)
    elseif e.k == "respawn" and e.p == "density" then
        return U.num(v) .. "%"
    elseif e.k == "respawn" then
        if withUnit then
            return T(e.p == "safehouseMargin" and "TilesValue" or "HoursValue", U.num(v), nil, nil, nil)
        end
        return U.num(v)
    elseif e.k == "source" then
        return mult(v)
    elseif e.k == "vehicle" and e.p == "enabled" then
        if v == nil then return T("ValueDefault", nil, nil, nil, nil) end
        return T(v == false and "MarkDisabled" or "RespawnOn", nil, nil, nil, nil)
    elseif e.k == "vehicle" then
        return mult(v)
    elseif e.k == "param" then
        if v == nil then return T("ValueDefault", nil, nil, nil, nil) end
        local scale = e.p == "baseVehicleQuality" and 100 or 1
        return U.num(v * scale) .. "%"
    elseif e.k == "weight" then
        if v == nil then return T("ValueDefault", nil, nil, nil, nil) end
        return v == 0 and T("ValueRemoved", nil, nil, nil, nil) or U.num(v)
    end
    if v == nil then return T("ValueDefault", nil, nil, nil, nil) end
    return v < 0 and T("SkinRandom", nil, nil, nil, nil) or T("SkinIndex", tostring(v + 1), nil, nil, nil)
end

-- 變更表格的儲存格資料：回 { group, title, sub, a, b }；group 為 U.CHANGE_GROUPS 之一
function U.changeCells(e)
    local T = U.T
    local a, b = formatChangeValue(e, e.a, true), formatChangeValue(e, e.b, true)
    if e.k == "policy" then
        return { group = "policy", title = T("NewPolicy", nil, nil, nil, nil), sub = nil, a = a, b = b }
    elseif e.k == "respawn" then
        local titleKey = e.p == "enabled" and "RespawnTitle"
            or (e.p == "density" and "RespawnDensity"
            or (e.p == "safehouseMargin" and "RespawnMargin" or "RespawnHours"))
        return { group = "respawn", title = T(titleKey, nil, nil, nil, nil), sub = nil, a = a, b = b }
    elseif e.k == "source" then
        return { group = "source", title = U.packName(e.s), sub = nil, a = a, b = b }
    elseif e.k == "vehicle" then
        return { group = "vehicle", title = carName(e.s), sub = e.s, a = a, b = b }
    elseif e.k == "param" then
        local title = T("RespawnRow", U.zoneLabel(e.z), T(PARAM_LABEL[e.p] or e.p, nil, nil, nil, nil), nil, nil)
        return { group = "zone", title = title, sub = nil, a = a, b = b }
    end
    -- weight／skin：歸在區域組，顯示區域名＋車名，副標放腳本名
    local title = T("RespawnRow", U.zoneLabel(e.z), carName(e.s), nil, nil)
    return { group = "zone", title = title, sub = e.s, a = a, b = b }
end

function U.describeChange(e)
    local T = U.T
    if e.k == "policy" then
        return T("ChangePolicy", formatChangeValue(e, e.a, false), formatChangeValue(e, e.b, false), nil, nil)
    elseif e.k == "respawn" and e.p == "enabled" then
        return T(e.b == true and "ChangeRespawnOn" or "ChangeRespawnOff", nil, nil, nil, nil)
    elseif e.k == "respawn" and e.p == "density" then
        return T("ChangeRespawnDensity", formatChangeValue(e, e.a, false), formatChangeValue(e, e.b, false), nil, nil) -- 翻譯不放裸 %
    elseif e.k == "respawn" then
        return T(e.p == "safehouseMargin" and "ChangeRespawnMargin" or "ChangeRespawnHours",
            formatChangeValue(e, e.a, false), formatChangeValue(e, e.b, false), nil, nil)
    elseif e.k == "source" then
        return T("ChangeSource", U.packName(e.s), formatChangeValue(e, e.a, false), formatChangeValue(e, e.b, false), nil)
    elseif e.k == "vehicle" and e.p == "enabled" then
        return T(e.b == false and "ChangeDisabled" or "ChangeEnabled", carName(e.s), nil, nil, nil)
    elseif e.k == "vehicle" then
        return T("ChangeVehicleMult", carName(e.s), formatChangeValue(e, e.a, false), formatChangeValue(e, e.b, false), nil)
    elseif e.k == "param" then
        return T("ChangeParam", U.zoneLabel(e.z), T(PARAM_LABEL[e.p] or e.p, nil, nil, nil, nil),
            formatChangeValue(e, e.a, false), formatChangeValue(e, e.b, false))
    elseif e.k == "weight" then
        return T("ChangeWeight", U.zoneLabel(e.z), carName(e.s),
            formatChangeValue(e, e.a, false), formatChangeValue(e, e.b, false))
    end
    return T("ChangeSkin", U.zoneLabel(e.z), carName(e.s),
        formatChangeValue(e, e.a, false), formatChangeValue(e, e.b, false))
end

-- 來源（MOD）顯示名：原版一律叫「原版」，其他用 MOD 名；目錄換新時重建快取
local packNames, packData
function U.packName(src)
    if src == M.VANILLA then return U.T("Source_pz-vanilla") end
    if packData ~= M.Client.data then
        packData, packNames = M.Client.data, {}
        for _, v in pairs(packData and packData.catalog or {}) do packNames[v.source] = v.sourceName end
    end
    return packNames[src] or src
end

function U.pct(v)
    if v == nil then return "-" end
    return string.format("%.1f%%", v)
end

-- 真實時間差轉「N 分鐘前」
function U.ago(ms)
    if not ms then return "-" end
    local d = math.max(0, math.floor((getTimestampMs() - ms) / 1000))
    if d < 60 then return U.T("AgoSeconds") end
    if d < 3600 then return U.T("AgoMinutes", tostring(math.floor(d / 60))) end
    if d < 86400 then return U.T("AgoHours", tostring(math.floor(d / 3600))) end
    return U.T("AgoDays", tostring(math.floor(d / 86400)))
end

function U.sourceLabel(source)
    return getTextOrNull("IGUI_MVSC_Source_" .. tostring(source)) or tostring(source)
end

-- 區域分組（原版鍵；其他一律「MOD 自訂」）。順序＝面板顯示順序。
U.ZONE_GROUPS = {
    { id = "Parking", zones = { "parkingstall", "trailerpark", "junkyard" } },
    { id = "Quality", zones = { "bad", "medium", "good", "sport", "luxuryDealership" } },
    { id = "Service", zones = { "police", "prison", "fire", "ranger", "ambulance", "postal", "farm", "business", "mccoy",
        "carpenter", "spiffo", "radio", "fossoil", "scarlet", "massgenfac", "transit", "network3", "kyheralds", "lectromax",
        "knoxdisti", "advertising", "airportshuttle", "airportservice" } },
    { id = "Traffic", zones = { "trafficjamw", "trafficjame", "trafficjamn", "trafficjams" } },
    { id = "Story", zones = { "trades", "delivery", "professional", "middleClass", "struggling", "evacuee", "racecar",
        "normalburnt", "specialburnt" } },
}

function U.zoneLabel(zone)
    return getTextOrNull("IGUI_MVSC_Zone_" .. zone) or zone
end

-- 回傳 { {group=id, zones={...}}, ... }，每組內依顯示名排序；不在表內的歸 Mod 組
function U.groupZones(names)
    local known, out = {}, {}
    for _, g in ipairs(U.ZONE_GROUPS) do
        local list = {}
        for _, z in ipairs(g.zones) do
            if names[z] then list[#list + 1] = z; known[z] = true end
        end
        if #list > 0 then out[#out + 1] = { group = g.id, zones = list } end
    end
    local rest = {}
    for z in pairs(names) do
        if not known[z] then rest[#rest + 1] = z end
    end
    if #rest > 0 then
        M.sortSafe(rest)
        out[#out + 1] = { group = "Mod", zones = rest }
    end
    return out
end

-- 依寬度換行：先以空白斷詞，單字仍太長（中日文沒有空白）就逐字斷
function U.wrap(s, w, font)
    font = font or UIFont.Small
    local tm = getTextManager()
    local out, line = {}, ""
    local function push(word)
        local cand = line == "" and word or (line .. " " .. word)
        if tm:MeasureStringX(font, cand) <= w then line = cand return end
        if line ~= "" then out[#out + 1] = line; line = "" end
        if tm:MeasureStringX(font, word) <= w then line = word return end
        local cur = ""
        for i = 1, string.len(word) do
            local ch = string.sub(word, i, i)
            if tm:MeasureStringX(font, cur .. ch) > w and cur ~= "" then out[#out + 1] = cur; cur = ch
            else cur = cur .. ch end
        end
        line = cur
    end
    for word in string.gmatch(tostring(s), "%S+") do push(word) end
    if line ~= "" then out[#out + 1] = line end
    return out
end

-- 提示框文字逐段（<LINE>）依寬度斷好；提示框自己不看畫面寬，也不斷沒有空白的中日文
function U.wrapTip(s, w, font)
    local out = {}
    for part in string.gmatch(s .. "<LINE>", "(.-)<LINE>") do
        for _, line in ipairs(U.wrap(part, w, font)) do out[#out + 1] = line end
    end
    return table.concat(out, " <LINE> ")
end

function U.fontH(font)
    return getTextManager():getFontHeight(font or UIFont.Small)
end
