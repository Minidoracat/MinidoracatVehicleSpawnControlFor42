-- 「補車」分頁（已探索停車區補車，伺服器 MVSC_Respawn）：左卡＝補車設定草稿（切換開關、三項步進器、最小距離、提示），
-- 右卡＝伺服器執行情況（更新時間、重新整理、狀態行、兩張數字卡、略過三格、最近補車表）。
require "ISUI/ISPanel"
require "ISUI/ISScrollingListBox"
require "MinidoracatVehicleSpawnControl/MVSC_Widgets"

local M = MinidoracatVehicleSpawnControl
local C, U, W = M.Client, M.UI, M.W
local T = U.T

local GAP = W.PAD
local IN = 12
local IN_C = 8
local TOGGLE_W = 36
local CARD_BORDER = { r = 1, g = 1, b = 1, a = 0.08 }
local ROW_DIV = { r = 1, g = 1, b = 1, a = 0.06 }

MVSC_RespawnTab = ISPanel:derive("MVSC_RespawnTab")
local Tab = MVSC_RespawnTab

function Tab:new(x, y, w, h)
    local o = ISPanel:new(x, y, w, h)
    setmetatable(o, self)
    self.__index = self
    o.background = false
    return o
end

-- 一天以內每次 1 小時，之後每次 1 天
local function stepHours(v, dir)
    v = v or M.RESPAWN_DEFAULTS.unseenHours
    if dir > 0 then return v < 24 and v + 1 or v + 24 end
    return v <= 24 and v - 1 or v - 24
end

-- 小時數整除 24 時附天數（例：「168 小時（7 天）」）
local function formatHours(v)
    v = v or 0
    if v >= 24 and math.floor(v / 24) * 24 == v then
        return T("RespawnHoursDays", U.num(v), U.num(math.floor(v / 24)), nil, nil)
    end
    return T("HoursValue", U.num(v), nil, nil, nil)
end

-- 一般停車格每個車位有車的機率（照目前草稿與沙盒「車輛數量」）：說明 100% 是原版平均、不是每格補滿。
-- 回傳 state（"normal"／"none"／"redirect"）與格式化百分比（"redirect" 時為 nil，避免顯示錯誤估算）
local function stallEstimate()
    local carRate = SandboxVars and SandboxVars.CarSpawnRate
    if carRate == 1 then return "none", "0%" end
    local base = C.data and C.data.base
    local pz = base and (base.aliasOf.parkingstall or "parkingstall") or nil
    local rate = pz and C.draft and base.zones[pz] and C.paramOf(pz, "spawnRate") or nil
    if rate then
        local state = C.spawnEstimateState(pz)
        if state == "none" then return "none", "0%" end
        if state == "redirect" then return "redirect", nil end
    end
    return "normal", U.num(math.floor(M.stallChance(rate, carRate) * 100 + 0.5)) .. "%"
end

local function minDistText()
    local r = C.data and C.data.respawn
    if not (r and r.minDist ~= nil) then return nil end
    local key = isClient() and "RespawnMinDistMP" or "RespawnMinDistSP"
    return T(key, U.num(r.minDist), nil, nil, nil)
end

local function statusInfo(r)
    if not r then
        return "clock", T("RespawnStateWaiting", nil, nil, nil, nil), "textMuted"
    elseif not r.indexOk then
        return "warning", T("RespawnStateBroken", nil, nil, nil, nil), "errorText"
    elseif r.on then
        return "check", T("RespawnRunning", nil, nil, nil, nil), "text"
    end
    return "pause", T("RespawnStateOff", nil, nil, nil, nil), "textMuted"
end

local function placedCardInfo(r)
    local label = T("RespawnCardPlaced", nil, nil, nil, nil)
    if not r then
        return label, "-", "-"
    end
    local w = r.window or {}
    local val = T("RespawnVehiclesCount", U.num(r.placed or 0), nil, nil, nil)
    local sub = T("RespawnLastWindow", U.num(w.placed or 0), nil, nil, nil)
    return label, val, sub
end

local function trackedCardInfo(r)
    local label = T("RespawnCardTracked", nil, nil, nil, nil)
    if not r then
        return label, "-", T("RespawnStateWaiting", nil, nil, nil, nil)
    end
    if not r.on then
        return label, "-", T("RespawnStateOff", nil, nil, nil, nil)
    end
    local hours = math.floor((r.trackedFor or 0) / 3600)
    local unseen = r.unseenHours or 0
    local val = T("HoursValue", U.num(hours), nil, nil, nil)
    local subKey = hours < unseen and "RespawnTrackUnder" or "RespawnTrackReady"
    return label, val, T(subKey, U.num(unseen), nil, nil, nil)
end

local function skipCellsInfo(r)
    local w = r and r.window or nil
    local nNear = w and U.num(w.near or 0) or "-"
    local nBlocked = w and U.num(w.blocked or 0) or "-"
    local nProt = w and U.num(w.protected or 0) or "-"
    local c1 = T("RespawnSkipNear", nNear, nil, nil, nil)
    local c2 = T("RespawnSkipBlocked", nBlocked, nil, nil, nil)
    local c3 = T("RespawnSkipProtected", nProt, nil, nil, nil)
    local full = T("RespawnSkipped", nNear, nBlocked, nProt, nil)
    return c1, c2, c3, full
end

Tab.ROWS = {
    { key = "unseenHours", label = "RespawnHours", prompt = "RespawnHoursPrompt", step = stepHours,
        format = formatHours,
        sub = function() return T("RespawnHoursSub", nil, nil, nil, nil) end,
        tip = function() return T("RespawnHoursTip", U.num(C.respawnOf("unseenHours")), nil, nil, nil) end },
    { key = "density", label = "RespawnDensity", prompt = "RespawnDensityPrompt",
        step = function(v, dir) return (v or 100) + dir * 10 end,
        format = function(v) return U.num(v or 0) .. "%" end,
        sub = function()
            local state, pct = stallEstimate()
            if state == "redirect" then return T("RespawnDensitySubRedirect", "100%", nil, nil, nil) end
            return T("RespawnDensitySub", "100%", pct, nil, nil)
        end,
        tip = function()
            local state, pct = stallEstimate()
            if state == "redirect" then return T("RespawnDensityTipRedirect", nil, nil, nil, nil) end
            return T("RespawnDensityTip", pct, nil, nil, nil)
        end },
    { key = "safehouseMargin", label = "RespawnMargin", prompt = "RespawnMarginPrompt",
        step = function(v, dir) return (v or 0) + dir * 5 end,
        format = function(v) return T("TilesValue", U.num(v or 0), nil, nil, nil) end,
        sub = function() return T("RespawnMarginSub", nil, nil, nil, nil) end,
        tip = function() return T("RespawnMarginTip", nil, nil, nil, nil) end },
}

-- 最近補車表四欄配置（區域吃剩餘寬，其餘三欄量表頭與最長樣本字串）；表頭與資料列共用
local function computeCols(tm, rightIW)
    local tableW = math.max(180, rightIW - 14) -- 右側預留捲軸空間
    local colZone = T("RespawnColZone", nil, nil, nil, nil)
    local colPos = T("RespawnColPos", nil, nil, nil, nil)
    local colCnt = T("RespawnColCount", nil, nil, nil, nil)
    local colWhen = T("ColWhen", nil, nil, nil, nil)

    local wWhen = math.max(
        tm:MeasureStringX(UIFont.Small, colWhen),
        tm:MeasureStringX(UIFont.Small, T("AgoSeconds", nil, nil, nil, nil)),
        tm:MeasureStringX(UIFont.Small, T("AgoMinutes", "59", nil, nil, nil)),
        tm:MeasureStringX(UIFont.Small, T("AgoHours", "23", nil, nil, nil)),
        tm:MeasureStringX(UIFont.Small, T("AgoDays", "99", nil, nil, nil))) + 12
    local wCnt = math.max(
        tm:MeasureStringX(UIFont.Small, colCnt),
        tm:MeasureStringX(UIFont.Small, T("RespawnVehiclesCount", "99", nil, nil, nil))) + 12
    local wPos = math.max(
        tm:MeasureStringX(UIFont.Small, colPos),
        tm:MeasureStringX(UIFont.Small, "19999, 19999")) + 12

    local minZone = 90
    local padTotal = 10 + 18 -- 左縮排 10 + 三個 6px 欄間距
    local maxRight = math.max(90, tableW - padTotal - minZone)
    local sumRight = wPos + wCnt + wWhen
    if sumRight > maxRight then
        local scale = maxRight / sumRight
        wPos = math.max(30, math.floor(wPos * scale))
        wCnt = math.max(30, math.floor(wCnt * scale))
        wWhen = math.max(30, maxRight - wPos - wCnt)
    end

    local wZone = math.max(40, tableW - padTotal - wPos - wCnt - wWhen)
    local xZone = 10
    local xPos = xZone + wZone + 6
    local xCnt = xPos + wPos + 6
    local xWhen = xCnt + wCnt + 6
    return {
        { text = colZone, x = xZone, w = wZone, align = "left" },
        { text = colPos, x = xPos, w = wPos, align = "left" },
        { text = colCnt, x = xCnt, w = wCnt, align = "left" },
        { text = colWhen, x = xWhen, w = wWhen, align = "left" },
    }
end

-- 版面由上往下累加，依字高與可用高度自動決定是否啟用 compact（720p 字級 5 不重疊、表格至少 2 列）
local function buildLayout(tab)
    local FH = U.fontH(UIFont.Small)
    local FM = U.fontH(UIFont.Medium)
    local ch = W.ctrlH()
    local hdrH = W.headerH()
    local tm = getTextManager()

    local headH = math.max(FM, 20)
    local introLinesAll = U.wrap(T("RespawnIntro", nil, nil, nil, nil), tab.width, UIFont.Small)
    local introN = math.max(1, math.min(2, #introLinesAll))
    local cardY0 = headH + 6 + introN * (FH + 2) + 8
    local cardH0 = tab.height - cardY0

    local leftNeed0 = IN + math.max(FH, ch) + 12 + 3 * (ch + 4 + FH + 12) + FH + 10 + (FH + 2) * 2 + IN
    local kpiH0 = 16 + FH + 4 + FM + 4 + FH
    local rightNeed0 = IN + math.max(FH, ch) + 8 + math.max(FH, 16) + 10 + kpiH0 + 10
        + (FH + 4 + FH + 14) + 10 + (FH + 4) + hdrH + (FH + 10) * 2 + IN
    local compact = leftNeed0 > cardH0 or rightNeed0 > cardH0

    local pad = compact and IN_C or IN
    local introLines = compact and 1 or introN
    local introGap = compact and 4 or 8
    local headGap = compact and 2 or 6
    local cardY = headH + headGap + introLines * (FH + 2) + introGap
    local cardH = math.max(120, tab.height - cardY)

    local leftW = math.floor((tab.width - GAP) * 0.46)
    local rightX = leftW + GAP
    local rightW = tab.width - rightX
    local leftInX, leftIW = pad, leftW - pad * 2
    local rightInX, rightIW = rightX + pad, rightW - pad * 2

    local L = {
        compact = compact,
        pad = pad,
        head = 0,
        headH = headH,
        introY = headH + headGap,
        introLines = introLines,
        introH = introLines * (FH + 2),
        left = { x = 0, y = cardY, w = leftW, h = cardH },
        right = { x = rightX, y = cardY, w = rightW, h = cardH },
        leftInX = leftInX,
        leftIW = leftIW,
        rightInX = rightInX,
        rightIW = rightIW,
        rowH = ch,
    }

    -- 左卡：標題＋切換開關、三列設定、最小距離、卡底提示
    local ly = cardY + pad
    L.lHeadY = ly
    local onText = T("RespawnToggleOn", nil, nil, nil, nil)
    local offText = T("RespawnToggleOff", nil, nil, nil, nil)
    local toggleTextW = math.max(tm:MeasureStringX(UIFont.Small, onText), tm:MeasureStringX(UIFont.Small, offText))
    L.toggleW = math.min(math.floor(leftIW * 0.48), TOGGLE_W + 8 + toggleTextW + 4)
    L.toggleX = leftInX + leftIW - L.toggleW
    L.lTitleW = math.max(40, L.toggleX - leftInX - 8)
    ly = ly + math.max(FH, ch) + (compact and 6 or 12)

    local valW = math.max(
        tm:MeasureStringX(UIFont.Small, formatHours(8760)),
        tm:MeasureStringX(UIFont.Small, "100%"),
        tm:MeasureStringX(UIFont.Small, T("TilesValue", "50", nil, nil, nil))) + 20
    L.stepW = math.max(ch * 2 + 40, math.min(math.floor(leftIW * 0.58), ch * 2 + 8 + valW))
    L.stepX = leftInX + leftIW - L.stepW
    L.labelW = math.max(40, L.stepX - leftInX - 8)

    L.rows = {}
    L.rowSubY = {}
    for i = 1, #Tab.ROWS do
        L.rows[i] = ly
        if compact then
            ly = ly + ch + 6
        else
            L.rowSubY[i] = ly + ch + 4
            ly = ly + ch + 4 + FH + 12
        end
    end
    L.minDistY = ly
    local hintText = T("RespawnHint", nil, nil, nil, nil)
    local hintWrap = compact and 1 or math.max(1, math.min(2, #U.wrap(hintText, leftIW, UIFont.Small)))
    local hintH = hintWrap * (FH + 2)
    L.hintMaxLines = hintWrap
    L.hintY = math.max(L.minDistY + FH + (compact and 4 or 8), cardY + cardH - pad - hintH)
    if L.hintY + hintH > cardY + cardH - pad then
        L.hintY = cardY + cardH - pad - FH
        L.hintMaxLines = 1
    end
    L.hintH = L.hintMaxLines * (FH + 2)

    -- 右卡：標題列、狀態行、兩張數字卡、略過三格、最近補車表
    local ry = cardY + pad
    L.rHeadY = ry
    local refLabel = T("RespawnRefresh", nil, nil, nil, nil)
    L.refW = math.min(math.floor(rightIW * 0.42), tm:MeasureStringX(UIFont.Small, refLabel) + 40)
    L.refX = rightInX + rightIW - L.refW
    ry = ry + math.max(FH, ch) + (compact and 4 or 8)

    L.rStateY = ry
    ry = ry + math.max(FH, 16) + (compact and 4 or 10)

    L.rCardsY = ry
    L.rCardsH = compact and (FH + 8) or kpiH0
    local kpiGap = 8
    L.kpiW1 = math.floor((rightIW - kpiGap) / 2)
    L.kpiW2 = rightIW - kpiGap - L.kpiW1
    L.kpiX1 = rightInX
    L.kpiX2 = rightInX + L.kpiW1 + kpiGap
    ry = ry + L.rCardsH + (compact and 4 or 10)

    if not compact then
        L.rSkipTitleY = ry
        ry = ry + FH + 4
    end
    L.rSkipY = ry
    L.rSkipH = compact and (FH + 8) or (FH + 14)
    local sw1 = math.floor(rightIW / 3)
    local sw2 = math.floor((rightIW - sw1) / 2)
    local sw3 = rightIW - sw1 - sw2
    L.skipCells = {
        { x = rightInX, w = sw1 },
        { x = rightInX + sw1, w = sw2 },
        { x = rightInX + sw1 + sw2, w = sw3 },
    }
    ry = ry + L.rSkipH + (compact and 4 or 10)

    if not compact then
        L.rRecentTitleY = ry
        ry = ry + FH + 4
    end
    L.rHeaderY = ry
    L.rHeaderH = hdrH
    L.rListY = ry + hdrH
    L.rListH = math.max(20, cardY + cardH - pad - L.rListY)
    L.listRowH = compact and (FH + 4) or (FH + 10)
    return L
end

function Tab:createChildren()
    local L = buildLayout(self)
    self.L = L
    self.compact = L.compact
    self.labelW = L.labelW

    local ch = L.rowH
    self.toggle = W.toggle(self, L.toggleX, L.lHeadY, false, self, Tab.onToggle,
        T("RespawnToggleOff", nil, nil, nil, nil), L.toggleW, ch)

    self.steppers = {}
    for i, r in ipairs(Tab.ROWS) do
        local row = r
        self.steppers[i] = W.stepper(self, L.stepX, L.rows[i], L.stepW, ch, {
            get = function() return C.data and C.respawnOf(row.key) or nil end,
            set = function(v) if C.draft then C.setRespawn(row.key, v) end end,
            step = row.step,
            format = row.format,
            title = T(row.label, nil, nil, nil, nil),
            prompt = T(row.prompt, nil, nil, nil, nil),
        })
    end

    self.reloadBtn = W.button(self, L.refX, L.rHeadY, L.refW, ch,
        T("RespawnRefresh", nil, nil, nil, nil), self, Tab.onReload, "secondary", "reload")

    self.cols = computeCols(getTextManager(), L.rightIW)
    self.recent = W.list(self, L.rightInX, L.rListY, L.rightIW, L.rListH, L.listRowH, Tab.drawRecent, nil, nil)
    self.recent.cols = self.cols
    self:refresh()
end

-- 切換開關回呼（簽名配合 W.toggle：接收 boolean）；保留方法名供 E2E 呼叫
function Tab:onToggle(on)
    if C.draft then C.setRespawn("enabled", on == true) end
end

function Tab:onReload()
    if not (C.applying or C.loading) then C.request() end
end

function Tab:refresh()
    if not self.recent then return end
    self.recent:clear()
    local r = C.data and C.data.respawn
    for _, e in ipairs(r and r.recent or {}) do
        local zone = U.zoneLabel(tostring(e.zone))
        local pos = tostring(e.x) .. ", " .. tostring(e.y)
        local cnt = T("RespawnVehiclesCount", tostring(e.n), nil, nil, nil)
        self.recent:addItem(tostring(e.zone), e, zone .. " (" .. pos .. ") " .. cnt)
    end
end

-- 滑過一列的標籤（或該列短說明）就回傳列號，顯示對應詳細說明；(16, L.rows[1] + 6) 固定落在第 1 列標籤內
function Tab:respawnRow(mx, my)
    local L = self.L
    if mx < L.leftInX or mx >= L.leftInX + L.leftIW then return nil end
    local FH = U.fontH(UIFont.Small)
    for i, y in ipairs(L.rows) do
        if my >= y and my < y + L.rowH and mx < L.stepX - 4 then return i end
        if not self.compact and my >= L.rowSubY[i] and my < L.rowSubY[i] + FH then return i end
    end
    return nil
end

local function inBox(mx, my, x, y, w, h)
    return mx >= x and mx < x + w and my >= y and my < y + h
end

function Tab:hoverTip(mx, my)
    local L = self.L
    local FH = U.fontH(UIFont.Small)
    local row = self:respawnRow(mx, my)
    if row then return Tab.ROWS[row].tip() end

    -- 簡介被截斷時滑過看全文
    if inBox(mx, my, 0, L.introY, self.width, L.introH) then
        local intro = T("RespawnIntro", nil, nil, nil, nil)
        local wrapped = U.wrap(intro, self.width, UIFont.Small)
        if self.compact or #wrapped > L.introLines then return intro end
    end

    -- 最小距離行或卡底提示被截斷時滑過看全文
    local tm = getTextManager()
    if inBox(mx, my, L.leftInX, L.minDistY, L.leftIW, FH) then
        local txt = minDistText()
        if txt and tm:MeasureStringX(UIFont.Small, txt) > L.leftIW then return txt end
    end
    if inBox(mx, my, L.leftInX, L.hintY, L.leftIW, L.hintH) then
        local hint = T("RespawnHint", nil, nil, nil, nil)
        if self.compact or #U.wrap(hint, L.leftIW, UIFont.Small) > L.hintMaxLines then return hint end
    end

    -- 狀態行被截斷時滑過看全文（例如索引失敗的說明較長）
    local r = C.data and C.data.respawn
    if inBox(mx, my, L.rightInX, L.rStateY, L.rightIW, math.max(FH, 16)) then
        local _, sText = statusInfo(r)
        if tm:MeasureStringX(UIFont.Small, sText) > L.rightIW - 22 then return sText end
    end

    -- 右卡兩張數字卡（compact 隱藏副文或字被截斷時顯示完整三行）
    if inBox(mx, my, L.kpiX1, L.rCardsY, L.kpiW1, L.rCardsH) then
        local a, b, c = placedCardInfo(r)
        local pad = self.compact and 12 or 20
        if self.compact or tm:MeasureStringX(UIFont.Small, c) > L.kpiW1 - pad
            or tm:MeasureStringX(UIFont.Medium, b) > L.kpiW1 - pad then
            return a .. " <LINE> " .. b .. " <LINE> " .. c
        end
    elseif inBox(mx, my, L.kpiX2, L.rCardsY, L.kpiW2, L.rCardsH) then
        local a, b, c = trackedCardInfo(r)
        local pad = self.compact and 12 or 20
        if self.compact or tm:MeasureStringX(UIFont.Small, c) > L.kpiW2 - pad
            or tm:MeasureStringX(UIFont.Medium, b) > L.kpiW2 - pad then
            return a .. " <LINE> " .. b .. " <LINE> " .. c
        end
    end

    -- 右卡略過三格（compact 隱藏小標或任一格字被截斷時顯示完整略過句）
    if inBox(mx, my, L.rightInX, L.rSkipY, L.rightIW, L.rSkipH) then
        local c1, c2, c3, full = skipCellsInfo(r)
        local cs = L.skipCells
        if self.compact
            or tm:MeasureStringX(UIFont.Small, c1) > cs[1].w - 14
            or tm:MeasureStringX(UIFont.Small, c2) > cs[2].w - 14
            or tm:MeasureStringX(UIFont.Small, c3) > cs[3].w - 14 then
            return full
        end
    end
    return nil
end

function Tab:prerender()
    local L = self.L
    W.card(self, L.left.x, L.left.y, L.left.w, L.left.h)
    W.card(self, L.right.x, L.right.y, L.right.w, L.right.h)
    local on = C.data ~= nil and C.draft ~= nil and C.respawnOf("enabled") == true
    self.toggle:setOn(on)
    self.toggle:setLabel(T(on and "RespawnToggleOn" or "RespawnToggleOff", nil, nil, nil, nil))
    self.toggle:setUsable(C.draft ~= nil)
    self.reloadBtn:setUsable(not (C.applying or C.loading))
    for i, s in ipairs(self.steppers) do s.opts.tip = Tab.ROWS[i].tip() end
    local tip = self:isMouseOver() and self:hoverTip(self:getMouseX(), self:getMouseY()) or nil
    W.tip(self, tip)
end

local function drawKpiCard(tab, x, y, w, h, label, val, sub)
    W.card(tab, x, y, w, h)
    local FH = U.fontH(UIFont.Small)
    if tab.compact then
        local txt = label .. ": " .. val
        U.text(tab, U.fit(txt, math.max(0, w - 12), UIFont.Small), x + 6, y + math.floor((h - FH) / 2), "text", UIFont.Small)
        return
    end
    local FM = U.fontH(UIFont.Medium)
    local iw = math.max(0, w - 20)
    U.text(tab, U.fit(label, iw, UIFont.Small), x + 10, y + 8, "textMuted", UIFont.Small)
    U.text(tab, U.fit(val, iw, UIFont.Medium), x + 10, y + 8 + FH + 4, "text", UIFont.Medium)
    U.text(tab, U.fit(sub, iw, UIFont.Small), x + 10, y + 8 + FH + 4 + FM + 4, "textMuted", UIFont.Small)
end

function Tab:drawLeft()
    local L = self.L
    local FH = U.fontH(UIFont.Small)
    local ch = L.rowH

    local titleY = L.lHeadY + math.floor((ch - FH) / 2)
    U.text(self, U.fit(T("RespawnSettingsTitle", nil, nil, nil, nil), L.lTitleW, UIFont.Small),
        L.leftInX, titleY, "text", UIFont.Small)

    for i, r in ipairs(Tab.ROWS) do
        local label = U.fit(T(r.label, nil, nil, nil, nil), L.labelW, UIFont.Small)
        U.text(self, label, L.leftInX, L.rows[i] + math.floor((ch - FH) / 2), "text", UIFont.Small)
        if not self.compact then
            U.text(self, U.fit(r.sub(), L.leftIW, UIFont.Small), L.leftInX, L.rowSubY[i], "textMuted", UIFont.Small)
        end
    end

    local dist = minDistText()
    if dist then
        U.text(self, U.fit(dist, L.leftIW, UIFont.Small), L.leftInX, L.minDistY, "textMuted", UIFont.Small)
    end

    local hint = T("RespawnHint", nil, nil, nil, nil)
    if L.hintMaxLines == 1 then
        U.text(self, U.fit(hint, L.leftIW, UIFont.Small), L.leftInX, L.hintY, "textFaint", UIFont.Small)
    else
        local lines = U.wrap(hint, L.leftIW, UIFont.Small)
        for i = 1, math.min(L.hintMaxLines, #lines) do
            local line = i == L.hintMaxLines and #lines > L.hintMaxLines
                and U.fit(lines[i] .. " " .. lines[i + 1], L.leftIW, UIFont.Small) or lines[i]
            U.text(self, line, L.leftInX, L.hintY + (i - 1) * (FH + 2), "textFaint", UIFont.Small)
        end
    end
end

function Tab:drawRight()
    local L = self.L
    local FH = U.fontH(UIFont.Small)
    local tm = getTextManager()
    local r = C.data and C.data.respawn

    -- 標題列：伺服器執行情況 ＋ 更新於…（重新整理鈕在最右）
    local titleY = L.rHeadY + math.floor((L.rowH - FH) / 2)
    local servTitle = T("RespawnServerTitle", nil, nil, nil, nil)
    local updText = C.data and C.data.loadedAt and T("RespawnUpdated", U.ago(C.data.loadedAt), nil, nil, nil) or nil
    local avail = math.max(0, L.refX - L.rightInX - 10)
    if updText then
        local tw = tm:MeasureStringX(UIFont.Small, servTitle)
        local uw = tm:MeasureStringX(UIFont.Small, updText)
        local titleMax = tw + 10 + uw <= avail and tw or math.floor(avail * 0.55)
        local usedTitle = math.min(tw, titleMax)
        local updMax = math.max(0, avail - usedTitle - 8)
        U.text(self, U.fit(servTitle, titleMax, UIFont.Small), L.rightInX, titleY, "text", UIFont.Small)
        if updMax > 20 then
            U.textRight(self, U.fit(updText, updMax, UIFont.Small), L.refX - 10, titleY, "textMuted", UIFont.Small)
        end
    else
        U.text(self, U.fit(servTitle, avail, UIFont.Small), L.rightInX, titleY, "text", UIFont.Small)
    end

    -- 狀態行
    local sIcon, sText, sToken = statusInfo(r)
    local sx = L.rightInX
    local sRowH = math.max(FH, 16)
    if W.icon(self, sIcon, sx, L.rStateY + math.floor((sRowH - 16) / 2), 16, sToken) then sx = sx + 22 end
    U.text(self, U.fit(sText, math.max(0, L.rightInX + L.rightIW - sx), UIFont.Small),
        sx, L.rStateY + math.floor((sRowH - FH) / 2), sToken, UIFont.Small)

    -- 兩張數字卡（已補台數、足跡時數）
    local pLabel, pVal, pSub = placedCardInfo(r)
    drawKpiCard(self, L.kpiX1, L.rCardsY, L.kpiW1, L.rCardsH, pLabel, pVal, pSub)
    local tLabel, tVal, tSub = trackedCardInfo(r)
    drawKpiCard(self, L.kpiX2, L.rCardsY, L.kpiW2, L.rCardsH, tLabel, tVal, tSub)

    -- 略過三格
    if not self.compact then
        U.text(self, U.fit(T("RespawnSkipTitle", nil, nil, nil, nil), L.rightIW, UIFont.Small),
            L.rightInX, L.rSkipTitleY, "textMuted", UIFont.Small)
    end
    W.card(self, L.rightInX, L.rSkipY, L.rightIW, L.rSkipH)
    local c1, c2, c3 = skipCellsInfo(r)
    local texts = { c1, c2, c3 }
    local skipTY = L.rSkipY + math.floor((L.rSkipH - FH) / 2)
    for i = 1, 3 do
        local cell = L.skipCells[i]
        if i > 1 then
            U.fill(self, cell.x, L.rSkipY + 1, 1, math.max(0, L.rSkipH - 2), CARD_BORDER, "rect")
        end
        U.text(self, U.fit(texts[i], math.max(0, cell.w - 14), UIFont.Small), cell.x + 8, skipTY, "text", UIFont.Small)
    end

    -- 最近補車表（標題、表頭、清單外框、空表提示）
    if not self.compact then
        U.text(self, U.fit(T("RespawnRecent", nil, nil, nil, nil), L.rightIW, UIFont.Small),
            L.rightInX, L.rRecentTitleY, "textMuted", UIFont.Small)
    end
    W.header(self, L.rightInX, L.rHeaderY, L.rightIW, self.cols)
    U.border(self, L.rightInX, L.rHeaderY, L.rightIW, L.rHeaderH + L.rListH, CARD_BORDER, nil)
    if #self.recent.items == 0 then
        U.text(self, U.fit(T("RespawnNone", nil, nil, nil, nil), math.max(0, L.rightIW - 20), UIFont.Small),
            L.rightInX + 10, L.rListY + 8, "textFaint", UIFont.Small)
    end
end

function Tab:render()
    local L = self.L
    local FH = U.fontH(UIFont.Small)
    local x = 0
    if W.icon(self, "carSedan", x, L.head + math.floor((L.headH - 20) / 2), 20, "text") then x = x + 28 end
    U.text(self, U.fit(T("RespawnTitle", nil, nil, nil, nil), math.max(0, self.width - x), UIFont.Medium),
        x, L.head, "text", UIFont.Medium)

    local intro = T("RespawnIntro", nil, nil, nil, nil)
    if self.compact then
        U.text(self, U.fit(intro, self.width, UIFont.Small), 0, L.introY, "textMuted", UIFont.Small)
    else
        local lines = U.wrap(intro, self.width, UIFont.Small)
        for i = 1, math.min(L.introLines, #lines) do
            local line = i == L.introLines and #lines > L.introLines
                and U.fit(lines[i] .. " " .. lines[i + 1], self.width, UIFont.Small) or lines[i]
            U.text(self, line, 0, L.introY + (i - 1) * (FH + 2), "textMuted", UIFont.Small)
        end
    end

    self:drawLeft()
    self:drawRight()
end

function Tab.drawRecent(list, y, item)
    local e = item.item
    local w = W.rowBg(list, y, item, false)
    local cols = list.cols
    if not cols then return y + list.itemheight end
    local fh = U.fontH(UIFont.Small)
    local ty = y + math.floor((list.itemheight - fh) / 2)
    local zone = U.zoneLabel(tostring(e.zone))
    local pos = tostring(e.x) .. ", " .. tostring(e.y)
    local cnt = T("RespawnVehiclesCount", tostring(e.n), nil, nil, nil)
    local ago = U.ago(e.atMs)
    local wWhen = math.max(0, math.min(cols[4].w, w - cols[4].x - 6))
    U.text(list, U.fit(zone, cols[1].w, UIFont.Small), cols[1].x, ty, "text", UIFont.Small)
    U.text(list, U.fit(pos, cols[2].w, UIFont.Small), cols[2].x, ty, "text", UIFont.Small)
    U.text(list, U.fit(cnt, cols[3].w, UIFont.Small), cols[3].x, ty, "text", UIFont.Small)
    U.text(list, U.fit(ago, wWhen, UIFont.Small), cols[4].x, ty, "textMuted", UIFont.Small)
    U.fill(list, 4, y + list.itemheight - 1, math.max(0, w - 8), 1, ROW_DIV, "rect")
    return y + list.itemheight
end
