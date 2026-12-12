-- 「車輛」分頁（v2 改寫）：左＝來源（含整包倍率）與車款（可多選＋結果外提示）；
-- 單選右半＝上卡（左 3D 預覽＋四視角鈕，右車款詳情、編號色票、生成到身邊、此車倍率與算式）＋下卡（單行區域權重表）；
-- 多選右半＝中卡（已選車款表＋列尾取消＋清除選取）＋右卡（作用範圍、每款倍率＋快捷 chip、四顆批次操作）。
require "ISUI/ISPanel"
require "ISUI/ISScrollingListBox"
require "Vehicles/ISUI/ISUI3DScene"
require "MinidoracatVehicleSpawnControl/MVSC_Widgets"
require "MinidoracatVehicleSpawnControl/MVSC_Preview"

local M = MinidoracatVehicleSpawnControl
local C, U, W = M.Client, M.UI, M.W
local T = U.T

MVSC_VehicleTab = ISPanel:derive("MVSC_VehicleTab")
local Tab = MVSC_VehicleTab
local PAD = W.PAD
local IN = 12 -- 一般模式的卡片內距
local ALL = "*"
local MULTS = { 0, 0.1, 0.25, 0.5, 0.75, 1, 1.5, 2, 3, 5 } -- 倍率步進器的預設刻度
local QUICK_MULTS = { 0.5, 1, 2 } -- 批次倍率快捷 chip

-- ---------------------------------------------------------------- 資料與工具
local function sourcesOf(catalog)
    local counts, news, names = {}, {}, {}
    for _, v in pairs(catalog) do
        counts[v.source] = (counts[v.source] or 0) + 1
        if v.new then news[v.source] = (news[v.source] or 0) + 1 end
        names[v.source] = v.sourceName
    end
    local mods = {}
    for src in pairs(counts) do
        if src ~= M.VANILLA then mods[#mods + 1] = src end
    end
    M.sortSafe(mods, function(a, b) return string.lower(names[a] or a) < string.lower(names[b] or b) end)
    return counts, news, names, mods
end

-- 車款分組：同顯示名的變體收成一組（原版有 34 個 script 同名，設計文件限制 6）
function Tab:buildGroups()
    local q = string.lower(self.query or "")
    local groups, order = {}, {}
    for full, v in pairs(C.data.catalog) do
        local okSrc = self.source == ALL or v.source == self.source
        local okQ = q == "" or string.find(string.lower(v.display), q, 1, true) or string.find(string.lower(full), q, 1, true)
        if okSrc and okQ then
            local g = groups[v.display]
            if not g then g = { name = v.display, members = {} }; groups[v.display] = g; order[#order + 1] = v.display end
            g.members[#g.members + 1] = full
        end
    end
    M.sortSafe(order, function(a, b) return string.lower(a) < string.lower(b) end)
    local out = {}
    for _, name in ipairs(order) do
        M.sortSafe(groups[name].members)
        out[#out + 1] = groups[name]
    end
    return out
end

-- 塗裝色票：每款的原始貼圖縮圖，點一下切換 3D 預覽的塗裝（MVSC_Preview）。
-- 名稱只能由 BaseVehicle:getSkin() 取得：建一台不加入世界的車逐款讀（Skin 類別沒暴露給 Lua）
local skinCache = {}
local function skinsOf(full)
    if skinCache[full] == nil then
        local names = {}
        local ok = pcall(function()
            local bv = BaseVehicle.new(getCell())
            bv:setScript(full)
            for i = 0, bv:getSkinCount() - 1 do
                bv:setSkinIndex(i)
                names[#names + 1] = bv:getSkin()
            end
        end)
        skinCache[full] = ok and names or {}
    end
    return skinCache[full]
end

-- 有些 MOD 會替車種加上綁了輪子、卻沒有模型的零件（例：Immersive Snow 0.5.2 的 ISnowWheel*）。引擎預覽的 initWheelModel
-- 直接讀這種零件的模型清單（null）→ 每幀 NPE，被 UIManager 接住後該幀其餘 UI 全部不畫（UI3DScene.java:7374）。
-- Lua 讀不到零件的 wheel 欄位，改用不加入世界的暫時車以 getWheelIndex 判斷；回傳第一個這種零件的 id。不快取：那類 MOD 之後可能補上模型
local function brokenWheelPart(full)
    local found
    local ok, err = pcall(function()
        local bv = BaseVehicle.new(getCell())
        bv:setScript(full)
        for i = 0, bv:getPartCount() - 1 do
            local part = bv:getPartByIndex(i)
            local sp = part:getScriptPart()
            if part:getWheelIndex() >= 0 and sp and sp:getModelCount() == 0 then
                found = part:getId()
                return
            end
        end
    end)
    if not ok then print(M.LOG .. "preview check failed for " .. tostring(full) .. ": " .. tostring(err)) end
    return found
end

-- 倍率在預設刻度間跳；手動輸入的非刻度值往相鄰刻度靠
local function stepMult(v, dir)
    v = v or 1
    if dir > 0 then
        for _, m in ipairs(MULTS) do
            if m > v + 1e-9 then return m end
        end
        return v
    end
    for i = #MULTS, 1, -1 do
        if MULTS[i] < v - 1e-9 then return MULTS[i] end
    end
    return 0
end

local function fmtMult(v)
    if v == nil then return T("MultMixed", nil, nil, nil, nil) end
    if v == 0 then return T("MultOff", nil, nil, nil, nil) end
    return "x" .. U.num(v) -- 遊戲字型沒有「×」
end

local function fmtMultShort(v)
    return "x" .. U.num(v or 1)
end

-- 權重：1 以上每次 ±1，不到 1 時 ±0.1（原版有 0.15 這類小權重）；大數字點數值直接輸入
local function stepWeight(v, dir)
    v = v or 0
    local step = (v < 1 or (dir < 0 and v <= 1)) and 0.1 or 1
    return math.max(0, math.floor((v + dir * step) * 100 + 0.5) / 100)
end

local function insideRect(r, x, y)
    return r ~= nil and x >= r[1] and x < r[1] + r[3] and y >= r[2] and y < r[2] + r[4]
end

-- 隨字級縮放的中性 pill（W.badge 固定 20px 高，字級 3–5 時文字會溢出，這裡用 max(20, FH+4) 並支援截字）
local function pillWidth(text, icon)
    local iw = (icon and W.icon) and 16 or 0
    return getTextManager():MeasureStringX(UIFont.Small, text) + 16 + iw
end

local function drawPill(el, text, x, y, maxW, token, icon)
    local fh = U.fontH(UIFont.Small)
    local h = math.max(20, fh + 4)
    local iw = (icon and W.icon) and 16 or 0
    local padX = 8
    local avail = math.max(0, maxW - padX * 2 - iw)
    local fit = U.fit(text, avail, UIFont.Small)
    local tw = getTextManager():MeasureStringX(UIFont.Small, fit)
    local w = math.min(maxW, tw + padX * 2 + iw)
    if w < 16 then return 0 end
    local tok = token or "textMuted"
    local c = U.COL[tok] or U.COL.textMuted
    U.fill(el, x, y, w, h, { r = c.r, g = c.g, b = c.b, a = 0.12 }, "pill")
    U.border(el, x, y, w, h, { r = c.r, g = c.g, b = c.b, a = 0.48 }, "pill")
    local tx = x + padX
    if iw > 0 then
        if W.icon(el, icon, tx, y + math.floor((h - 12) / 2), 12, tok) then tx = tx + iw end
    end
    U.text(el, fit, tx, y + math.floor((h - fh) / 2), tok, UIFont.Small)
    return w
end

-- 單選下卡「區域權重表」5 欄幾何計算：W.header 與每一列 MVSC_ZoneWeightRow 共用
local function computeZoneCols(innerW, ch, tm)
    local gap = 8
    local padL = 10
    local padR = 8
    local actW = math.max(52,
        math.max(tm:MeasureStringX(UIFont.Small, T("VehZoneRemove", nil, nil, nil, nil)),
            tm:MeasureStringX(UIFont.Small, T("VehZoneAddBack", nil, nil, nil, nil)),
            tm:MeasureStringX(UIFont.Small, T("VehColAction", nil, nil, nil, nil))) + 20)
    -- Stepper 中間數值鈕左右各有 4px 間距（MVSC_Widgets Stepper:createChildren）
    local numW = math.max(40, tm:MeasureStringX(UIFont.Small, "999.9") + 16)
    local wtW = math.max(ch * 2 + 8 + numW, tm:MeasureStringX(UIFont.Small, T("ColWeight", nil, nil, nil, nil)) + 12)
    local effSample = T("VehEffWeightVal", "999.9", nil, nil, nil)
    local effW = math.max(tm:MeasureStringX(UIFont.Small, effSample),
        tm:MeasureStringX(UIFont.Small, T("VehColEffWeight", nil, nil, nil, nil))) + 14
    local shareFullSample = T("VehShareCurArrow", "100.0%", nil, nil, nil) .. T("VehShareDraft", "100.0%", nil, nil, nil)
    local shareShortSample = T("VehShareShortArrow", "100.0%", nil, nil, nil) .. "100.0%"
    local shareFullW = tm:MeasureStringX(UIFont.Small, shareFullSample) + 12
    local shareShortW = math.max(tm:MeasureStringX(UIFont.Small, shareShortSample),
        tm:MeasureStringX(UIFont.Small, T("ColShare", nil, nil, nil, nil))) + 12
    local minNameW = math.max(110, math.floor(innerW * 0.20))
    local fixedOther = padL + wtW + effW + actW + padR + gap * 4
    local availShare = math.max(60, innerW - fixedOther - minNameW)
    -- 完整「目前 a% -> 草稿 b%」放不下時退回短格式「a% -> b%」，多出的寬度還給區域名稱欄
    local shareW = shareFullW <= availShare and shareFullW or math.min(availShare, shareShortW)
    -- 仍放不下時優先壓縮 stepper 數字欄與有效權重欄，保證 5 欄絕不重疊
    if padL + minNameW + wtW + effW + shareW + actW + padR + gap * 4 > innerW then
        shareW = math.max(64, math.min(shareShortW, availShare))
        effW = math.max(48, math.min(effW, math.floor(innerW - padL - padR - gap * 4 - minNameW - wtW - actW - shareW)))
        if effW < 48 then
            wtW = math.max(ch * 2 + 36, wtW - (48 - effW))
            effW = 48
        end
    end
    local nameW = math.max(60, innerW - padL - padR - gap * 4 - wtW - effW - shareW - actW)
    local c1x = padL
    local c2x = c1x + nameW + gap
    local c3x = c2x + wtW + gap
    local c4x = c3x + effW + gap
    local c5x = c4x + shareW + gap
    return {
        { x = c1x, w = nameW },
        { x = c2x, w = wtW },
        { x = c3x, w = effW },
        { x = c4x, w = shareW },
        { x = c5x, w = actW },
    }
end

-- 多選中卡「已選車款表」4 欄幾何計算：W.header 與 drawPickedRow 共用
local function computePickedCols(innerW, fh, tm)
    local gap = 6
    local padL = 10
    local xW = math.max(24, fh + 8)
    local mW = math.max(tm:MeasureStringX(UIFont.Small, T("VehColVehMult", nil, nil, nil, nil)),
        tm:MeasureStringX(UIFont.Small, "x0.25")) + 12
    local sW = math.min(math.floor(innerW * 0.28),
        math.max(tm:MeasureStringX(UIFont.Small, T("ColSource", nil, nil, nil, nil)) + 16, 72))
    local nameW = math.max(80, innerW - padL - xW - mW - sW - gap * 3 - 4)
    local c1x = padL
    local c2x = c1x + nameW + gap
    local c3x = c2x + sW + gap
    local c4x = c3x + mW + gap
    return {
        { x = c1x, w = nameW },
        { x = c2x, w = sW },
        { x = c3x, w = mW },
        { x = c4x, w = xW },
    }
end

-- ---------------------------------------------------------------- 建立與版面計算
function Tab:new(x, y, w, h)
    local o = ISPanel:new(x, y, w, h)
    setmetatable(o, self)
    self.__index = self
    o.background = false
    o.source = ALL
    o.query = ""
    o.expanded = {}
    o.zoneRows = {}
    o.zoneKeys = {}
    o.filtered = {}
    o.filteredSet = {}
    o.nSources = 4
    o.sel = W.selection()
    o.viewX, o.viewY = 0, 0
    o.skin = 0 -- 預覽中的塗裝（0 起算）
    o.tipRects = {}
    return o
end

-- 依可用高度決定 normal／compact／tight 與單選上下卡的所有座標（零寫死像素、由上往下累加）
function Tab:computeSingleLayout(rx, rw, bodyY, bodyH)
    local FH = U.fontH(UIFont.Small)
    local FM = U.fontH(UIFont.Medium)
    local ch = W.ctrlH()
    local hh = W.headerH()
    local badgeHN = math.max(20, FH + 4)

    -- 1. 檢查 normal 模式是否容納上卡＋下卡至少 2 列區域表（toggleBtn 在表下）
    local swNormal = 82 -- 足夠 1 列 44px 或 2 列 38px
    local topNeedNormal = IN + (FM + 2) + (FH + 6) + (badgeHN + 6) + (FH + 4) + swNormal + 6
        + (FH * 2 + 4) + 6 + ch + 8 + 1 + 6 + ch + 4 + FH + IN
    local botMinNormal = IN + math.max(FH, ch) + 6 + hh + (ch + 8) * 2 + 8 + ch + IN

    -- 2. compact 模式：塗裝說明 1 行、色票 28px（至少 2 列＝62px）、toggleBtn 移到表頭列
    local swMin = 28 * 2 + 6 -- 2 列 x 28px，滿足 preview-sp 全塗裝斷言
    local inC, gapC = 8, 4
    local topNeedCompact = inC + (FM + 2) + (FH + 4) + (badgeHN + 4) + (FH + 4) + swMin + 4
        + (FH + 2) + 4 + ch + 6 + 1 + 4 + ch + 2 + FH + inC
    local botMinCompact = inC + math.max(FH, ch) + 4 + hh + (ch + 4) * 2 + inC

    local compact, tight = false, false
    if topNeedNormal + PAD + botMinNormal > bodyH then
        compact = true
        if topNeedCompact + 8 + botMinCompact > bodyH then
            tight = true
        end
    end
    self.compact = compact
    self.tight = tight

    local inP = tight and 6 or (compact and 8 or IN)
    local gap = tight and 2 or (compact and 4 or 6)
    local cardGap = tight and 6 or (compact and 8 or PAD)
    local rowH = tight and (ch + 2) or (compact and (ch + 4) or (ch + 8))
    self.inP = inP
    self.gap = gap
    self.zoneRowH = rowH

    local topH
    if not compact then
        topH = topNeedNormal
    elseif not tight then
        topH = topNeedCompact
    else
        -- tight（720p 字級 3–5）：保留色票 2 列 x 28px 與下卡至少 2 列，車名與腳本同列、spawnBtn 與 vehMult 同列
        local badgeHT = math.max(20, FH + 2)
        local botMinT = inP + math.max(FH, ch) + gap + hh + rowH * 2 + inP
        local topMinT = inP + FH + gap + badgeHT + gap + swMin + gap + ch + inP
        topH = math.max(topMinT, math.min(topMinT + FH + gap, bodyH - cardGap - botMinT))
        -- 若連最小上卡＋最小下卡都略超，上卡保持 topMinT（確保色票 2 列），下卡貼齊底緣不超出面板
        if topH + cardGap + botMinT > bodyH then
            topH = math.max(topMinT, bodyH - cardGap - botMinT)
        end
    end

    local botY = bodyY + topH + cardGap
    local botH = math.max(inP * 2 + ch + hh, bodyY + bodyH - botY)

    -- 上卡左右分割：左 46% 3D 預覽、右 54% 車款詳情
    local prevW = math.floor((rw - inP * 2 - PAD) * 0.46)
    local detX = rx + inP + prevW + PAD
    local detW = rx + rw - inP - detX
    local sceneX = rx + inP
    local sceneY = bodyY + inP + FH + gap
    local viewBtnY = bodyY + topH - inP - ch
    local sceneH = math.max(40, viewBtnY - gap - sceneY)

    -- 上卡右逐行定位（由上往下累加，保證零重疊）
    local D = { x = detX, w = detW }
    local dy = bodyY + inP
    if tight then
        local badgeHT = math.max(20, FH + 2)
        D.nameY = dy; dy = dy + FH + gap
        D.pillY = dy; D.pillH = badgeHT; D.skinLabelInPill = true; dy = dy + badgeHT + gap
        D.swatchY = dy; D.swatchH = swMin; dy = dy + swMin + gap
        local bottomRowY = bodyY + topH - inP - ch
        if bottomRowY - dy >= FH + gap then
            D.noteY = dy; D.noteMaxLines = 1
        end
        D.spawnY = bottomRowY
        D.vehMultY = bottomRowY
        D.sameActionRow = true
    else
        local badgeH = math.max(20, FH + 4)
        local swH = compact and swMin or swNormal
        D.nameY = dy; dy = dy + FM + 2
        D.scriptY = dy; dy = dy + FH + (compact and 4 or 6)
        D.pillY = dy; D.pillH = badgeH; dy = dy + badgeH + (compact and 4 or 6)
        D.skinLabelY = dy; dy = dy + FH + 4
        D.swatchY = dy; D.swatchH = swH; dy = dy + swH + (compact and 4 or 6)
        D.noteY = dy; D.noteMaxLines = compact and 1 or 2
        local noteH = compact and (FH + 2) or (FH * 2 + 4)
        dy = dy + noteH + (compact and 4 or 6)
        D.spawnY = dy; dy = dy + ch + (compact and 6 or 8)
        D.divY = dy; dy = dy + 1 + (compact and 4 or 6)
        D.vehMultY = dy; dy = dy + ch + (compact and 2 or 4)
        D.formulaY = dy
    end

    -- 下卡幾何
    local B = {
        x = rx, y = botY, w = rw, h = botH,
        headY = botY + inP,
        headH = math.max(FH, ch),
        toggleInHeader = compact,
    }
    B.tableX = rx + inP
    B.tableW = rw - inP * 2
    B.headerY = B.headY + B.headH + gap
    B.boxY = B.headerY + hh
    if compact then
        B.boxH = math.max(rowH, botY + botH - inP - B.boxY)
    else
        B.toggleY = botY + botH - inP - ch
        B.boxH = math.max(rowH, B.toggleY - gap - B.boxY)
    end

    self.S = {
        topRect = { rx, bodyY, rw, topH },
        botRect = { rx, botY, rw, botH },
        prevX = sceneX, prevW = prevW, prevHeadY = bodyY + inP,
        sceneX = sceneX, sceneY = sceneY, sceneW = prevW, sceneH = sceneH,
        viewBtnY = viewBtnY,
        D = D, B = B,
    }
end

-- 計算多選中右兩卡幾何與 batchCompact（字級 3–5 時四顆按鈕 2x2 並排，避免溢出底框）
function Tab:computeBatchLayout(rx, rw, bodyY, bodyH)
    local FH = U.fontH(UIFont.Small)
    local ch = W.ctrlH()
    local hh = W.headerH()
    local inP = self.inP
    local gap = self.gap
    local bmW = math.floor((rw - PAD) * 0.48)
    local brX = rx + bmW + PAD
    local brW = self.width - brX

    -- 中卡：標題＋清除選取、摘要行、表頭、pickedList
    local M1 = { x = rx, y = bodyY, w = bmW, h = bodyH }
    M1.headY = bodyY + inP
    M1.headH = math.max(FH, ch)
    M1.sumY = M1.headY + M1.headH + gap
    M1.headerY = M1.sumY + FH + gap
    M1.tableX = rx + inP
    M1.tableW = bmW - inP * 2
    M1.listY = M1.headerY + hh
    M1.listH = math.max(FH + 12, bodyY + bodyH - inP - M1.listY)

    -- 右卡：計算完整垂直排列所需高度
    local chipH = math.max(24, FH + 8)
    local fullNeed = inP + FH + 4 + (FH * 2 + 2) + 8 + ch + 6 + chipH + 6 + FH + 10
        + FH + 4 + ch + 6 + ch + 6 + FH + 10 + FH + 4 + ch + 6 + ch + inP
    local bCompact = fullNeed > bodyH
    local R = { x = brX, y = bodyY, w = brW, h = bodyH, compact = bCompact, chipH = chipH }
    local y = bodyY + inP
    if not bCompact then
        R.titleY = y; y = y + FH + 4
        R.scopeY = y; R.scopeLines = 2; y = y + FH * 2 + 6
        R.multY = y; y = y + ch + 6
        R.chipY = y; y = y + chipH + 6
        R.multNoteY = y; y = y + FH + 10
        R.zoneHeadY = y; y = y + FH + 4
        R.btnY = { y, y + ch + 6, 0, 0 }
        y = y + ch * 2 + 12
        R.zoneNoteY = y; y = y + FH + 10
        R.enHeadY = y; y = y + FH + 4
        R.btnY[3] = y
        R.btnY[4] = y + ch + 6
    else
        local g = 4
        R.titleY = y; y = y + FH + g
        R.scopeY = y; R.scopeLines = 1; y = y + FH + g + 2
        R.multY = y; y = y + ch + g
        R.chipY = y; y = y + chipH + g + 2
        R.zoneHeadY = y; y = y + FH + g
        R.btnY = { y, y, 0, 0 }
        y = y + ch + g + 2
        R.enHeadY = y; y = y + FH + g
        R.btnY[3] = y
        R.btnY[4] = y
    end
    self.BM = M1
    self.BR = R
end

function Tab:createChildren()
    local FH = U.fontH(UIFont.Small)
    local ch = W.ctrlH()
    local tm = getTextManager()

    self.noticeY = 0
    self.bodyY = FH + 6
    local bodyH = self.height - self.bodyY
    local lw = math.floor(self.width * 0.27)
    local rx = lw + PAD
    local rw = self.width - rx
    self.lw, self.rx, self.rw, self.bodyH = lw, rx, rw, bodyH

    self:computeSingleLayout(rx, rw, self.bodyY, bodyH)
    self:computeBatchLayout(rx, rw, self.bodyY, bodyH)

    local inP = self.inP
    local gap = self.gap

    -- 左欄：搜尋、來源清單、整包倍率、車款統計＋結果外提示、車款清單
    local srcStepW = math.min(math.floor((lw - inP * 2) * 0.48),
        ch * 2 + math.max(54, tm:MeasureStringX(UIFont.Small, "x0.25") + 22))
    self.srcStepW = srcStepW
    local searchY = self.bodyY + inP + FH + (self.tight and 2 or (self.compact and 4 or 8))
    self.search = W.search(self, inP, searchY, lw - inP * 2, ch, T("SearchVehicle", nil, nil, nil, nil))
    self.srcLabelY = searchY + ch + (self.tight and 2 or (self.compact and 4 or 6))
    self.srcTop = self.srcLabelY + FH + (self.compact and 2 or 4)
    self.srcRowH = FH + (self.tight and 4 or (self.compact and 6 or 10))
    -- tight（720p 字級 3–5）左欄與已選表切單行（腳本名在滑過提示裡），確保表格至少留 2 列
    self.vehRowH = self.tight and (FH + 8) or (FH * 2 + (self.compact and 6 or 12))
    self.sourceList = W.list(self, inP - 4, self.srcTop, lw - inP * 2 + 8, self.srcRowH * 4, self.srcRowH,
        Tab.drawSourceRow, self, Tab.onSource)
    self.sourceList.tab = self
    self.srcMult = W.stepper(self, lw - inP - srcStepW, 0, srcStepW, ch, {
        get = function() return C.multOf("sources", self.source) end,
        set = function(v) C.setMultiplier("sources", self.source, v) end,
        step = stepMult, format = fmtMult,
        title = T("SourceMult", nil, nil, nil, nil), prompt = T("MultPrompt", nil, nil, nil, nil) })
    local keepTitle = T("VehKeepFiltered", nil, nil, nil, nil)
    local keepW = math.min(math.floor((lw - inP * 2) * 0.56), tm:MeasureStringX(UIFont.Small, keepTitle) + 16)
    self.hiddenRowH = math.max(FH + 4, self.compact and (FH + 4) or math.min(ch, FH + 8))
    self.keepFilteredBtn = W.button(self, lw - inP - keepW, 0, keepW, self.hiddenRowH, keepTitle,
        self, Tab.onKeepFiltered, "ghost", nil)
    self.keepFilteredBtn:setVisible(false)
    self.vehicleList = W.list(self, inP - 4, 0, lw - inP * 2 + 8, 100, self.vehRowH, Tab.drawVehicleRow, nil, nil)
    self.vehicleList.tab = self
    self.vehicleList.onMouseDown = Tab.onVehicleMouseDown
    self:layoutLeft(4)

    -- 單選上卡左：唯一 3D 預覽場景＋四顆視角鈕
    local S = self.S
    self.scene = ISUI3DScene:new(S.sceneX, S.sceneY, S.sceneW, S.sceneH)
    self.scene:initialise()
    self.scene:instantiate()
    self.scene.background = true
    self.scene.backgroundColor = { r = 0.045, g = 0.045, b = 0.05, a = 1 }
    self.scene.borderColor = { r = 1, g = 1, b = 1, a = 0.06 }
    self:addChild(self.scene)
    local j = self.scene.javaObject
    -- 左鍵旋轉、右鍵（或 Shift＋左鍵）平移、滾輪以畫面中心縮放、雙擊重設。
    -- 平移量自己記：UI3DScene 沒有讀寫 viewX／viewY 的命令，原版朝游標縮放會改掉它，重設就歸不了零
    self.scene:setView("UserDefined")
    self.scene.onMouseDown = Tab.sceneDown
    self.scene.onMouseUp = Tab.sceneUp
    self.scene.onMouseUpOutside = Tab.sceneUp
    self.scene.onRightMouseDown = Tab.sceneRightDown
    self.scene.onRightMouseUp = Tab.sceneRightUp
    self.scene.onRightMouseUpOutside = Tab.sceneRightUp
    self.scene.onMouseMove = Tab.sceneMove
    self.scene.onMouseMoveOutside = Tab.sceneMove
    self.scene.onMouseWheel = Tab.sceneWheel
    self.scene.onMouseDoubleClick = Tab.sceneDouble
    j:fromLua1("setMaxZoom", 20)
    self:setAngle(Tab.ANGLES.iso)
    j:fromLua1("setDrawGrid", false)
    j:fromLua1("createVehicle", "v")
    j:fromLua2("setObjectVisible", "v", false)

    -- 四顆視角鈕依文字量測分寬，避免最後一顆帶圖示的「重設視角」被截斷
    local views = { { "ViewFront", "front" }, { "ViewSide", "side" }, { "ViewTop", "top" }, { "ViewReset", "iso" } }
    local vgap = 6
    local vNeeds, vSum = {}, 0
    for i, v in ipairs(views) do
        local label = T(v[1], nil, nil, nil, nil)
        local nw = tm:MeasureStringX(UIFont.Small, label) + (v[2] == "iso" and 22 or 0) + 18
        vNeeds[i] = nw
        vSum = vSum + nw
    end
    local availV = S.prevW - vgap * 3
    self.viewBtns = {}
    local vx = S.prevX
    for i, v in ipairs(views) do
        local bw
        if i == #views then
            bw = math.max(30, S.prevX + S.prevW - vx)
        elseif vSum <= availV then
            bw = vNeeds[i] + math.floor((availV - vSum) / #views)
        else
            bw = math.max(30, math.floor(availV * vNeeds[i] / vSum))
        end
        local b = W.button(self, vx, S.viewBtnY, bw, ch, T(v[1], nil, nil, nil, nil), self, Tab.onView, "secondary",
            v[2] == "iso" and "reload" or nil)
        b.view = v[2]
        self.viewBtns[i] = b
        vx = vx + bw + vgap
    end

    -- 單選上卡右：生成到身邊＋此車倍率
    local D = S.D
    local vehStepW = math.min(math.floor(D.w * (D.sameActionRow and 0.45 or 0.48)),
        ch * 2 + math.max(58, tm:MeasureStringX(UIFont.Small, "x0.25") + 24))
    self.vehStepW = vehStepW
    local spawnTitle = T("SpawnHere", nil, nil, nil, nil)
    local maxSpawnW = D.sameActionRow and (D.w - vehStepW - 8) or D.w
    local spawnW = math.min(maxSpawnW, math.max(120, tm:MeasureStringX(UIFont.Small, spawnTitle) + 44))
    self.spawnBtn = W.button(self, D.x, D.spawnY, spawnW, ch, spawnTitle, self, Tab.onSpawn, "secondary", "plus")
    self.canSpawn = nil -- 權限可能在面板開著時被改（RolesPacket），prerender 每幀比對
    self.vehMult = W.stepper(self, D.x + D.w - vehStepW, D.vehMultY, vehStepW, ch, {
        get = function() return self.selectedFull and C.multOf("vehicles", self.selectedFull) or 1 end,
        set = function(v) if self.selectedFull then C.setMultiplier("vehicles", self.selectedFull, v) end end,
        step = stepMult, format = fmtMult,
        title = T("VehicleMult", nil, nil, nil, nil), prompt = T("MultPrompt", nil, nil, nil, nil) })

    -- 單選下卡：表頭＋捲動容器＋加入區域＋停用／啟用按鈕
    local B = S.B
    local addTitle = T("AddZone", nil, nil, nil, nil)
    local addW = math.min(math.floor(B.tableW * 0.36), tm:MeasureStringX(UIFont.Small, addTitle) + 44)
    local addX = B.x + B.w - inP - addW
    self.addBtn = W.button(self, addX, B.headY, addW, ch, addTitle, self, Tab.onAddZone, "secondary", "layers")
    if B.toggleInHeader then
        local disW = tm:MeasureStringX(UIFont.Small, T("DisableEverywhere", nil, nil, nil, nil))
        local enaW = tm:MeasureStringX(UIFont.Small, T("EnableEverywhere", nil, nil, nil, nil))
        local togW = math.min(math.floor((B.tableW - addW - gap) * 0.52), math.max(disW, enaW) + 24)
        self.toggleBtn = W.button(self, addX - gap - togW, B.headY, togW, ch,
            T("DisableEverywhere", nil, nil, nil, nil), self, Tab.onToggle, "danger", nil)
    else
        self.toggleBtn = W.button(self, B.tableX, B.toggleY, B.tableW, ch,
            T("DisableEverywhere", nil, nil, nil, nil), self, Tab.onToggle, "danger", nil)
    end
    self.zoneBox = ISPanel:new(B.tableX, B.boxY, B.tableW, B.boxH)
    self.zoneBox:initialise()
    self.zoneBox:instantiate()
    self.zoneBox.background = false
    self.zoneBox:addScrollBars()
    self.zoneBox:setScrollChildren(true)
    self.zoneBox.onMouseWheel = function(box, del)
        box:setYScroll(box:getYScroll() - del * 40)
        return true
    end
    self.zoneBox.prerender = function(box) box:setStencilRect(0, 0, box.width, box.height) end
    self.zoneBox.render = function(box) box:clearStencilRect() end
    self:addChild(self.zoneBox)
    self.zoneCols = computeZoneCols(math.max(200, B.tableW - 14), ch, tm)

    -- 多選中卡：清除選取＋已選車款表（pickedList）
    local BM = self.BM
    local clearTitle = T("ClearSelection", nil, nil, nil, nil)
    local clearW = math.min(math.floor(BM.w * 0.45), tm:MeasureStringX(UIFont.Small, clearTitle) + 20)
    self.clearBtn = W.button(self, BM.x + BM.w - inP - clearW, BM.headY, clearW, ch, clearTitle,
        self, Tab.onClearSel, "ghost", nil)
    local pickedRowH = self.tight and (FH + 8) or (FH * 2 + (self.compact and 6 or 10))
    self.pickedList = W.list(self, BM.tableX, BM.listY, BM.tableW, BM.listH, pickedRowH, Tab.drawPickedRow, nil, nil)
    self.pickedList.tab = self
    self.pickedList.onMouseDown = Tab.onPickedMouseDown
    self.pickedCols = computePickedCols(math.max(160, BM.tableW - 14), FH, tm)

    -- 多選右卡：每款倍率＋三顆 chip（x0.5／x1／x2）＋四顆批次鈕（加入、移出、啟用、停用）
    local BR = self.BR
    local bStepW = math.min(math.floor((BR.w - inP * 2) * 0.54),
        ch * 2 + math.max(66, tm:MeasureStringX(UIFont.Small, T("MultMixed", nil, nil, nil, nil)) + 26))
    self.batchStepW = bStepW
    self.batchMult = W.stepper(self, BR.x + BR.w - inP - bStepW, BR.multY, bStepW, ch, {
        get = function() return self:commonMult() end,
        set = function(v)
            local keys = self.sel:keys()
            C.batch(function()
                for _, k in ipairs(keys) do C.setMultiplier("vehicles", k, v) end
            end)
        end,
        step = stepMult, format = fmtMult,
        title = T("BatchMult", nil, nil, nil, nil), prompt = T("MultPrompt", nil, nil, nil, nil) })
    self.multChips = {}
    local chipGap = 8
    local chipWidths, chipTotal = {}, 0
    for i, mv in ipairs(QUICK_MULTS) do
        local label = fmtMultShort(mv)
        local cw = math.max(48, tm:MeasureStringX(UIFont.Small, label) + 24)
        chipWidths[i] = cw
        chipTotal = chipTotal + cw + (i > 1 and chipGap or 0)
    end
    local chipMaxW = BR.w - inP * 2
    local chipScale = chipTotal > chipMaxW and (chipMaxW - chipGap * (#QUICK_MULTS - 1)) / math.max(1, chipTotal - chipGap * (#QUICK_MULTS - 1)) or 1
    local cx = BR.x + inP
    for i, mv in ipairs(QUICK_MULTS) do
        local label = fmtMultShort(mv)
        local cw = math.max(36, math.floor(chipWidths[i] * chipScale))
        local chip = W.button(self, cx, BR.chipY, cw, BR.chipH, label, self, Tab.onQuickMult, "chip", nil)
        chip.multVal = mv
        self.multChips[i] = chip
        cx = cx + cw + chipGap
    end
    self.batchBtns = {}
    local specs = {
        { "BatchAddZone", Tab.onBatchAdd, "secondary", "layers" },
        { "BatchRemoveZone", Tab.onBatchRemove, "secondary", nil },
        { "BatchEnable", Tab.onBatchEnable, "secondary", nil },
        { "BatchDisable", Tab.onBatchDisable, "danger", nil },
    }
    local btnFullW = BR.w - inP * 2
    local halfW = math.floor((btnFullW - 8) / 2)
    for i, s in ipairs(specs) do
        local bx, bw
        if BR.compact then
            local rightCol = (i == 2 or i == 4)
            bx = rightCol and (BR.x + inP + halfW + 8) or (BR.x + inP)
            bw = rightCol and (btnFullW - halfW - 8) or halfW
        else
            bx, bw = BR.x + inP, btnFullW
        end
        local b = W.button(self, bx, BR.btnY[i], bw, ch, T(s[1], "0", nil, nil, nil), self, s[2], s[3], s[4])
        if BR.compact and i == 1 then b.hint = T("VehBatchZoneNote", nil, nil, nil, nil) end
        self.batchBtns[i] = b
    end
    if BR.compact then
        self.batchMult.opts.tip = T("VehBatchMultNote", nil, nil, nil, nil)
    end

    self:updateMode()
    self:refresh()
end

-- 左欄動態排版：來源清單依內容決定高度，結果外提示列只在 hiddenCount > 0 時佔高度，其餘給車款清單
function Tab:layoutLeft(nSources)
    if nSources then self.nSources = nSources end
    local n = self.nSources or 4
    local FH = U.fontH(UIFont.Small)
    local ch = W.ctrlH()
    local inP = self.inP
    local gap = self.tight and 2 or (self.compact and 4 or 8)
    local listGap = self.tight and 2 or (self.compact and 4 or 6)
    local showHidden = self:hiddenSelectedCount() > 0
    self.showHiddenRow = showHidden

    local midH = gap + ch + gap + 1 + gap + FH + (showHidden and (gap + self.hiddenRowH) or 0) + listGap
    local bottomLimit = self.bodyY + self.bodyH - inP
    local availLists = math.max(self.srcRowH + self.vehRowH, bottomLimit - self.srcTop - midH)
    local minVehH = math.min(self.vehRowH * 2, math.max(self.vehRowH, availLists - self.srcRowH))
    local maxSrcH = math.max(self.srcRowH, availLists - minVehH)
    local wantSrcH = math.min(math.max(n, 1), 6) * self.srcRowH
    local srcH = math.min(wantSrcH, maxSrcH)

    W.placeList(self.sourceList, self.srcTop, srcH)
    self.multY = self.srcTop + srcH + gap
    self.srcMult:setY(self.multY)
    self.leftDivY = self.multY + ch + gap
    self.vehTop = self.leftDivY + 1 + gap
    local listTop = self.vehTop + FH + listGap
    if showHidden then
        self.hiddenY = self.vehTop + FH + gap
        self.keepFilteredBtn:setY(self.hiddenY)
        self.keepFilteredBtn:setVisible(true)
        listTop = self.hiddenY + self.hiddenRowH + listGap
    else
        self.hiddenY = nil
        self.keepFilteredBtn:setVisible(false)
    end
    W.placeList(self.vehicleList, listTop, math.max(1, bottomLimit - listTop))
end

-- ---------------------------------------------------------------- 重建與選取統計
function Tab:hiddenSelectedCount()
    local fset = self.filteredSet or {}
    local n = 0
    for k in pairs(self.sel.set) do
        if not fset[k] then n = n + 1 end
    end
    return n
end

function Tab:refresh()
    if not C.data then return end
    local counts, news, names, mods = sourcesOf(C.data.catalog)
    local total = 0
    for _, n in pairs(counts) do total = total + n end
    local list = self.sourceList
    list:clear()
    list:addItem(T("SourceAll", nil, nil, nil, nil), { key = ALL, count = total })
    list:addItem(T("Source_pz-vanilla", nil, nil, nil, nil),
        { key = M.VANILLA, count = counts[M.VANILLA] or 0, new = news[M.VANILLA] },
        T("Source_pz-vanilla", nil, nil, nil, nil))
    for _, src in ipairs(mods) do
        list:addItem(names[src] or src, { key = src, count = counts[src], new = news[src] },
            (names[src] or src) .. " <LINE> " .. src)
    end
    self.nSources = #list.items
    self:rebuildVehicles()
    -- 重新載入（例如套用後）保留選取，只拿掉已不存在的車
    for k in pairs(self.sel.set) do
        if not C.data.catalog[k] then self.sel.set[k] = nil end
    end
    self:afterSelect()
end

function Tab:rebuildVehicles()
    local list = self.vehicleList
    local keepY = list:getYScroll()
    list:clear()
    local groups = self:buildGroups()
    -- 目前篩選下的所有車款（含收合群組內的變體），給全選與計算結果外已選數用
    self.filtered = {}
    self.filteredSet = {}
    for _, g in ipairs(groups) do
        for _, full in ipairs(g.members) do
            self.filtered[#self.filtered + 1] = full
            self.filteredSet[full] = true
        end
    end
    for _, g in ipairs(groups) do
        if #g.members == 1 then
            list:addItem(g.name, { kind = "vehicle", full = g.members[1] }, self:vehicleTip(g.members[1]))
        else
            list:addItem(g.name, { kind = "group", name = g.name, members = g.members }, g.name)
            if self.expanded[g.name] or (self.query or "") ~= "" then
                for _, full in ipairs(g.members) do
                    list:addItem(full, { kind = "vehicle", full = full, child = true }, self:vehicleTip(full))
                end
            end
        end
    end
    self:layoutLeft(nil)
    list:setYScroll(keepY)
end

function Tab:rebuildPicked()
    local list = self.pickedList
    if not list then return end
    local keepY = list:getYScroll()
    list:clear()
    if self.mode ~= "batch" or not C.data then return end
    for _, full in ipairs(self.sel:keys()) do
        if C.data.catalog[full] then
            list:addItem(full, { full = full }, self:vehicleTip(full))
        end
    end
    list:setYScroll(keepY)
end

function Tab:vehicleTip(full)
    local v = C.data.catalog[full]
    return table.concat({ v.display, full, T("InfoSource", U.packName(v.source), nil, nil, nil) }, " <LINE> ")
end

-- 目前清單看得到的車款列（Shift 範圍選取用這個順序）
function Tab:visibleKeys()
    local keys = {}
    for _, it in ipairs(self.vehicleList.items) do
        if it.item.kind == "vehicle" then keys[#keys + 1] = it.item.full end
    end
    return keys
end

-- 外部指定一台車（區域分頁的「開啟」、E2E）：只選這台並預覽
function Tab:select(full)
    if not (C.data and C.data.catalog[full]) then return end
    self.sel:only(full)
    self.expanded[C.data.catalog[full].display] = true
    self:focus(full)
    self:updateMode()
    self:rebuildVehicles()
    self:rebuildZones()
    self:rebuildPicked()
end

function Tab:focus(full)
    self.selectedFull = full
    self.skin = 0
    self.blockedPart = brokenWheelPart(full)
    if self.blockedPart then
        print(M.LOG .. "preview skipped for " .. full .. ": part " .. self.blockedPart .. " has a wheel but no model")
    end
    self:showPreview()
end

-- 把選中的車與塗裝送進 3D 場景：要換塗裝或補零件時交給代理車種，代理用完時第 1 款以後改畫貼圖（render）
function Tab:showPreview()
    local j = self.scene.javaObject
    local name, state
    if self.blockedPart then
        state = "blocked"
    else
        name, state = M.Preview.resolve(self.selectedFull, self.skin, skinsOf(self.selectedFull)[self.skin + 1])
    end
    self.previewState = state
    self.shownScript = name
    if name then j:fromLua2("setVehicleScript", "v", name) end
    j:fromLua2("setObjectVisible", "v", name ~= nil)
    -- 初始化當下模型若還沒載入，場景會一直空白直到再次 setVehicleScript（UI3DScene.java:6100-6104）
    self.resetAt = name and 30 or nil
    self:updateMode()
end

-- 代理用完時，第 1 款以後的塗裝改以原始貼圖顯示在預覽區
function Tab:showsTexture()
    return self.mode == "single" and self.previewState == "exhausted" and self.shownScript == nil
end

function Tab:afterSelect()
    local n = self.sel:count()
    if n == 1 then
        local k = self.sel:keys()[1]
        if k ~= self.selectedFull then self:focus(k) end
    elseif n == 0 then
        self.selectedFull = nil
    end
    self:layoutLeft(nil)
    self:updateMode()
    self:rebuildZones()
    self:rebuildPicked()
end

-- 三種模式：沒選（empty）、一台（single）、多台（batch）
function Tab:updateMode()
    local n = self.sel:count()
    local mode = n == 0 and "empty" or (n == 1 and "single" or "batch")
    self.mode = mode
    local single, batch = mode == "single", mode == "batch"
    -- 場景是子元件、會蓋住本分頁的繪製：改畫貼圖時先收起來
    self.scene:setVisible(single and not self:showsTexture())
    for _, b in ipairs(self.viewBtns) do
        b:setVisible(not batch)
        b:setUsable(single)
    end
    self.clearBtn:setVisible(batch)
    self.spawnBtn:setVisible(single)
    self.vehMult:setVisible(single)
    self.zoneBox:setVisible(single)
    self.addBtn:setVisible(single)
    self.toggleBtn:setVisible(single)
    self.pickedList:setVisible(batch)
    self.batchMult:setVisible(batch)
    for _, c in ipairs(self.multChips) do c:setVisible(batch) end
    for _, b in ipairs(self.batchBtns) do b:setVisible(batch) end
    if not single then
        for _, row in ipairs(self.zoneRows) do W.tip(row, nil) end
    end
    if batch then
        self.batchBtns[4]:setTitle(T("BatchDisable", tostring(n), nil, nil, nil))
    end
end

-- 這台車出現的區域：原始分布有它、草稿有寫、或伺服器已套用設定裡把它加進去（移出後仍留列供「加回」）
function Tab:zonesOf(full)
    local out = {}
    local cfgZones = C.data.config and C.data.config.zones
    for name, z in pairs(C.data.base.zones) do
        local dz = C.draft.zones[name]
        local cz = cfgZones and cfgZones[name]
        if z.vehicles[full]
            or (dz and dz.weights and dz.weights[full] ~= nil)
            or (cz and cz.weights and (cz.weights[full] or 0) > 0) then
            out[#out + 1] = name
        end
    end
    return M.sortSafe(out, function(a, b) return string.lower(U.zoneLabel(a)) < string.lower(U.zoneLabel(b)) end)
end

-- 表頭「區域權重（N）」：取草稿中有效權重 > 0 的區域數（已移出或整車停用不計）
function Tab:activeZoneCount(full)
    local eff = C.effective()
    if not (eff and full) then return 0 end
    local n = 0
    for _, z in pairs(eff) do
        local def = z.vehicles and z.vehicles[full]
        if def and def.spawnChance and def.spawnChance > 0 then n = n + 1 end
    end
    return n
end

function Tab:syncToggleBtn(full)
    if not (full and C.data) then return end
    local enabled = C.isEnabled(full)
    self.toggleBtn:setTitle(T(enabled and "DisableEverywhere" or "EnableEverywhere", nil, nil, nil, nil))
    self.toggleBtn.style = enabled and "danger" or "secondary"
end

function Tab:rebuildZones()
    local keepY = self.zoneBox and self.zoneBox:getYScroll() or 0
    for _, row in ipairs(self.zoneRows) do
        W.tip(row, nil)
        self.zoneBox:removeChild(row)
    end
    self.zoneRows = {}
    self.zoneKeys = {}
    local full = self.selectedFull
    if self.mode ~= "single" or not (full and C.data) then return end
    local rh = self.zoneRowH
    local rowW = math.max(200, self.zoneBox.width - 14)
    local y = 0
    local zones = self:zonesOf(full)
    for _, zone in ipairs(zones) do
        local row = MVSC_ZoneWeightRow:new(0, y, rowW, rh, self, zone)
        row:initialise()
        row:instantiate()
        self.zoneBox:addChild(row)
        self.zoneRows[#self.zoneRows + 1] = row
        self.zoneKeys[#self.zoneKeys + 1] = zone
        y = y + rh
    end
    self.zoneBox:setScrollHeight(y)
    self.zoneBox:setYScroll(keepY)
    self:syncToggleBtn(full)
end

-- 草稿變動（含確認框逐項撤銷、移出新加入的車、啟用／停用切換）：區域清單有增減才重建列，否則只更新按鈕狀態
function Tab:onDraft()
    if not (C.data and self.mode == "single" and self.selectedFull) then return end
    self:syncToggleBtn(self.selectedFull)
    local now = self:zonesOf(self.selectedFull)
    local same = #now == #self.zoneKeys
    if same then
        for i = 1, #now do
            if now[i] ~= self.zoneKeys[i] then same = false; break end
        end
    end
    if not same then self:rebuildZones() end
end

-- 每幀呼叫（步進器顯示與倍率膠囊）：不用 sel:keys()，它是插入排序，全選上千台時每幀要數十毫秒
function Tab:commonMult()
    local v
    for k in pairs(self.sel.set) do
        local m = C.multOf("vehicles", k)
        if v == nil then v = m elseif v ~= m then return nil end
    end
    return v
end

-- ---------------------------------------------------------------- 事件
function Tab:onSource(item)
    self.source = item.key
    self:rebuildVehicles()
end

-- 群組列：勾選框＝全選／取消這組變體，其餘位置展開／收合；車款列：清單慣例（點選、Ctrl、Shift、勾選框）
function Tab.onVehicleMouseDown(list, x, y)
    local sb = (list.vscroll and list.vscroll:isVisible()) and 14 or 0
    if x >= list:getWidth() - sb then return false end
    local row = list:rowAt(x, y)
    if row < 1 or not list.items[row] then return true end
    local tab, d = list.tab, list.items[row].item
    if d.kind == "group" then
        if x >= 30 and x < 52 then
            tab:toggleMany(d.members)
        else
            tab.expanded[d.name] = not tab.expanded[d.name]
            tab:rebuildVehicles()
        end
        return true
    end
    local keys = tab:visibleKeys()
    local at
    for i, k in ipairs(keys) do
        if k == d.full then at = i end
    end
    local cx = d.child and 30 or 8
    tab.sel:click(keys, at, x >= cx - 4 and x < cx + 22)
    tab:afterSelect()
    return true
end

-- 多選中卡「已選車款表」：點列尾 x 取消該車的選取（避開右側捲軸）
function Tab.onPickedMouseDown(list, x, y)
    local sb = (list.vscroll and list.vscroll:isVisible()) and 14 or 0
    if x >= list:getWidth() - sb then return false end
    local row = list:rowAt(x, y)
    if row < 1 or not list.items[row] then return true end
    local tab = list.tab
    local cols = tab.pickedCols
    if cols and x >= cols[4].x - 4 and x < cols[4].x + cols[4].w + 4 then
        local full = list.items[row].item.full
        tab.sel.set[full] = nil
        tab:afterSelect()
    end
    return true
end

function Tab:toggleMany(keys)
    local all = self.sel:state(keys) == true
    for _, k in ipairs(keys) do self.sel.set[k] = (not all) or nil end
    self:afterSelect()
end

function Tab:onKeepFiltered()
    self.sel:retain(self.filtered or {})
    self:afterSelect()
end

-- 車款標題列的勾選框：全選／取消目前篩選下的所有車款；塗裝色票：切換預覽的塗裝
function Tab:onMouseDown(x, y)
    local inP = self.inP
    if x >= inP - 4 and x <= inP + 24 and y >= self.vehTop - 2 and y <= self.vehTop + U.fontH(UIFont.Small) + 4 then
        self.sel:toggleAll(self.filtered or {})
        self:afterSelect()
        return true
    end
    if self.mode == "single" and self.swatches then
        for i, r in ipairs(self.swatches) do
            if x >= r[1] and x < r[1] + r[3] and y >= r[2] and y < r[2] + r[3] then
                if self.skin ~= i - 1 then
                    self.skin = i - 1
                    self:showPreview()
                end
                return true
            end
        end
    end
    return true
end

function Tab:onClearSel()
    self.sel:clear()
    self:afterSelect()
end

function Tab:onSpawn()
    if self.selectedFull then C.spawn(self.selectedFull, self.skin) end
end

function Tab:onQuickMult(button)
    if button and button.multVal ~= nil then
        self.batchMult.opts.set(button.multVal)
    end
end

-- 與原版預設視角同角度（UI3DScene.java:2603-2626）；iso＝開啟時的斜俯視
Tab.ANGLES = { front = { 0, 0, 0 }, side = { 0, 270, 0 }, top = { 0, 90, 90 }, iso = { 25, 135, 0 } }
local ZOOM = 5

function Tab:setAngle(a)
    self.rot = { a[1], a[2], a[3] }
    self.zoom = ZOOM
    local j = self.scene.javaObject
    j:fromLua3("setViewRotation", a[1], a[2], a[3])
    j:fromLua1("setZoom", ZOOM)
    self:pan(self.viewX, self.viewY) -- 平移歸零
end

-- dragView(dx, dy)：viewX -= dx、viewY -= dy（UI3DScene.java:1053-1059）；引擎取整數，這裡同步記
function Tab:pan(dx, dy)
    dx, dy = math.floor(dx + 0.5), math.floor(dy + 0.5)
    if dx == 0 and dy == 0 then return end
    self.scene.javaObject:fromLua2("dragView", dx, dy)
    self.viewX, self.viewY = self.viewX - dx, self.viewY - dy
end

function Tab:onView(button)
    self:setAngle(Tab.ANGLES[button.view])
end

-- 以下掛在 scene 上，self 是 scene、parent 是本分頁
function Tab.sceneDown(scene)
    scene.mouseDown = true
    scene.panning = isShiftKeyDown()
    return true
end

function Tab.sceneUp(scene)
    scene.mouseDown, scene.panning = false, false
    return true
end

function Tab.sceneRightDown(scene)
    scene.rightDown = true
    return true
end

function Tab.sceneRightUp(scene)
    scene.rightDown = false
    return true
end

function Tab.sceneMove(scene, dx, dy)
    local tab = scene.parent
    if scene.rightDown or (scene.mouseDown and scene.panning) then
        tab:pan(dx, dy)
        return
    end
    if not scene.mouseDown then return end
    local r = tab.rot
    r[2] = (r[2] + dx / 2) % 360
    r[1] = math.max(-89, math.min(89, r[1] + dy / 2))
    scene.javaObject:fromLua3("setViewRotation", r[1], r[2], r[3])
end

-- 以畫面中心縮放並保留平移：平移量是「縮放後像素」，要依 zoomMult 比例換算（UI3DScene.java:379-381,2596）
function Tab.sceneWheel(scene, del)
    local tab = scene.parent
    local z = math.max(1, math.min(20, tab.zoom - del))
    if z == tab.zoom then return true end
    local r = math.exp((z - tab.zoom) * 0.2)
    scene.javaObject:fromLua1("setZoom", z)
    tab:pan(tab.viewX - tab.viewX * r, tab.viewY - tab.viewY * r)
    tab.zoom = z
    return true
end

function Tab.sceneDouble(scene)
    scene.parent:setAngle(Tab.ANGLES.iso)
    return true
end

function Tab:targets()
    return { self.selectedFull }
end

local function zonePickerGroups(names)
    local groups = {}
    for _, g in ipairs(U.groupZones(names)) do
        local items = {}
        for _, z in ipairs(g.zones) do items[#items + 1] = { U.zoneLabel(z), z } end
        groups[#groups + 1] = { title = T("Group_" .. g.group, nil, nil, nil, nil), items = items }
    end
    return groups
end

function Tab:onAddZone(button)
    local present = {}
    for _, z in ipairs(self:zonesOf(self.selectedFull)) do present[z] = true end
    local names = {}
    for z in pairs(C.data.base.zones) do
        if not present[z] then names[z] = true end
    end
    W.picker(button:getAbsoluteX(), button:getAbsoluteY() + button.height + 4, zonePickerGroups(names), self, Tab.addToZone,
        { search = T("SearchZone", nil, nil, nil, nil), anchorTop = button:getAbsoluteY(), anchor = button })
end

function Tab:addToZone(zone)
    for _, full in ipairs(self:targets()) do C.setWeight(zone, full, 10) end
    self:rebuildZones()
end

function Tab:onToggle()
    local full = self.selectedFull
    if C.isEnabled(full) then
        local v = C.data.catalog[full]
        W.dialog({ title = T("DisableEverywhere", nil, nil, nil, nil),
            message = T("ConfirmDisable", v.display, nil, nil, nil),
            confirm = T("DisableEverywhere", nil, nil, nil, nil),
            danger = true, onConfirm = function()
                C.setEnabled(full, false)
                self:rebuildZones()
            end })
    else
        C.setEnabled(full, true)
        self:rebuildZones()
    end
end

-- 批次：加入區域只補「還不在那區」的車（權重 10），不動已有的權重
function Tab:onBatchAdd(button)
    local names = {}
    for z in pairs(C.data.base.zones) do names[z] = true end
    W.picker(button:getAbsoluteX(), button:getAbsoluteY() + button.height + 4, zonePickerGroups(names), self, Tab.batchAddTo,
        { search = T("SearchZone", nil, nil, nil, nil), anchorTop = button:getAbsoluteY(), anchor = button })
end

function Tab:batchAddTo(zone)
    local keys = self.sel:keys()
    C.batch(function()
        for _, k in ipairs(keys) do
            if C.weightOf(zone, k) == 0 then C.setWeight(zone, k, 10) end
        end
    end)
end

function Tab:onBatchRemove(button)
    local names, any = {}, false
    for _, k in ipairs(self.sel:keys()) do
        for _, z in ipairs(self:zonesOf(k)) do
            if C.weightOf(z, k) > 0 then names[z], any = true, true end
        end
    end
    if not any then return end
    W.picker(button:getAbsoluteX(), button:getAbsoluteY() + button.height + 4, zonePickerGroups(names), self, Tab.batchRemoveFrom,
        { search = T("SearchZone", nil, nil, nil, nil), anchorTop = button:getAbsoluteY(), anchor = button })
end

function Tab:batchRemoveFrom(zone)
    local keys = self.sel:keys()
    C.batch(function()
        for _, k in ipairs(keys) do C.setWeight(zone, k, 0) end
    end)
end

function Tab:onBatchEnable()
    local keys = self.sel:keys()
    C.batch(function()
        for _, k in ipairs(keys) do C.setEnabled(k, true) end
    end)
end

function Tab:onBatchDisable()
    local keys = self.sel:keys()
    local cnt = tostring(#keys)
    W.dialog({ title = T("BatchDisable", cnt, nil, nil, nil),
        message = T("ConfirmBatchDisable", cnt, nil, nil, nil),
        confirm = T("BatchDisable", cnt, nil, nil, nil), danger = true, onConfirm = function()
            C.batch(function()
                for _, k in ipairs(keys) do C.setEnabled(k, false) end
            end)
        end })
end

-- ---------------------------------------------------------------- 繪製
function Tab:prerender()
    -- 中文輸入法組字送出不觸發 onTextChange（家族 pitfalls UI 段）：每幀比對文字
    local q = self.search:getText()
    if q ~= self.query then
        self.query = q
        self:rebuildVehicles()
    end
    if self.resetAt then
        self.resetAt = self.resetAt - 1
        if self.resetAt <= 0 then
            self.resetAt = nil
            if self.shownScript then self.scene.javaObject:fromLua2("setVehicleScript", "v", self.shownScript) end
        end
    end
    local can = C.canSpawn()
    if can ~= self.canSpawn then
        self.canSpawn = can
        self.spawnBtn:setUsable(can)
        self.spawnBtn.hint = T(can and "SpawnTip" or "SpawnDenied", nil, nil, nil, nil)
    end
    self.srcMult:setVisible(self.source ~= ALL)
    if self.mode == "batch" then
        local common = self:commonMult()
        for _, chip in ipairs(self.multChips) do
            chip.active = common ~= nil and math.abs(common - chip.multVal) < 1e-6
        end
    end

    -- 卡片底框
    W.card(self, 0, self.bodyY, self.lw, self.bodyH)
    if self.mode == "batch" then
        W.card(self, self.BM.x, self.BM.y, self.BM.w, self.BM.h)
        W.card(self, self.BR.x, self.BR.y, self.BR.w, self.BR.h)
    else
        local tR, bR = self.S.topRect, self.S.botRect
        W.card(self, tR[1], tR[2], tR[3], tR[4])
        W.card(self, bR[1], bR[2], bR[3], bR[4])
    end

    -- 依上一幀記錄的截斷／說明熱區決定分頁層級滑過提示
    local tip
    if self:isMouseOver() then
        local mx, my = self:getMouseX(), self:getMouseY()
        for _, r in ipairs(self.tipRects) do
            if insideRect(r, mx, my) then tip = r[5]; break end
        end
    end
    W.tip(self, tip)
end

function Tab:addTipRect(x, y, w, h, text)
    if text and text ~= "" and w > 0 and h > 0 then
        self.tipRects[#self.tipRects + 1] = { x, y, w, h, text }
    end
end

function Tab:render()
    self.tipRects = {}
    local FH = U.fontH(UIFont.Small)
    -- 頂部提示行（只在車輛、區域分頁頂部畫）
    local notice = T("NewChunksNotice", nil, nil, nil, nil)
    local fitNotice = U.fit(notice, self.width - 4, UIFont.Small)
    U.text(self, fitNotice, 2, self.noticeY, "textMuted", UIFont.Small)
    if fitNotice ~= notice then self:addTipRect(2, self.noticeY, self.width - 4, FH, notice) end

    self:renderLeft()
    if self.mode == "batch" then
        self:renderBatch()
    else
        self:renderSingle()
    end
end

function Tab:renderLeft()
    local FH = U.fontH(UIFont.Small)
    local ch = W.ctrlH()
    local inP = self.inP
    local tm = getTextManager()

    U.text(self, T("ColVehicles", nil, nil, nil, nil), inP, self.bodyY + inP, "text", UIFont.Small)
    U.text(self, T("ColSource", nil, nil, nil, nil), inP, self.srcLabelY, "textMuted", UIFont.Small)

    -- 整包倍率列
    local multTextY = self.multY + math.floor((ch - FH) / 2)
    if self.source ~= ALL then
        local lbl = T("VehSourceMultFor", U.packName(self.source), nil, nil, nil)
        local maxW = math.max(0, self.lw - inP * 2 - self.srcStepW - 8)
        local fit = U.fit(lbl, maxW, UIFont.Small)
        U.text(self, fit, inP, multTextY, "text", UIFont.Small)
        if fit ~= lbl then self:addTipRect(inP, self.multY, maxW, ch, lbl) end
    else
        local hint = T("SourceMultHint", nil, nil, nil, nil)
        local maxW = self.lw - inP * 2
        local fit = U.fit(hint, maxW, UIFont.Small)
        U.text(self, fit, inP, multTextY, "textFaint", UIFont.Small)
        if fit ~= hint then self:addTipRect(inP, self.multY, maxW, ch, hint) end
    end

    -- 分隔線
    U.fill(self, inP, self.leftDivY, self.lw - inP * 2, 1, { r = 1, g = 1, b = 1, a = 0.14 }, "rect")

    -- 車款統計列：全選勾選框＋「符合 N 款」／「已選 N 款」
    local keys = self.filtered or {}
    W.checkbox(self, inP, self.vehTop + math.floor((FH - 16) / 2), self.sel:state(keys))
    local selCount = self.sel:count()
    local selTxt = T("SelectedCount", tostring(selCount), nil, nil, nil)
    local selW = tm:MeasureStringX(UIFont.Small, selTxt)
    U.textRight(self, selTxt, self.lw - inP, self.vehTop, selCount > 0 and "text" or "textMuted", UIFont.Small)
    local matchTxt = T("VehMatchedCount", tostring(#keys), nil, nil, nil)
    local matchAvail = math.max(0, self.lw - inP * 2 - 24 - selW - 8)
    local fitMatch = U.fit(matchTxt, matchAvail, UIFont.Small)
    U.text(self, fitMatch, inP + 24, self.vehTop, "textMuted", UIFont.Small)
    if fitMatch ~= matchTxt then self:addTipRect(inP + 24, self.vehTop, matchAvail, FH, matchTxt) end

    -- 結果外已選提示列（N > 0 才顯示）
    if self.showHiddenRow and self.hiddenY then
        local hidden = self:hiddenSelectedCount()
        local hy = self.hiddenY
        local hh = self.hiddenRowH
        local tx = inP
        if W.icon(self, "warning", tx, hy + math.floor((hh - 14) / 2), 14, "textMuted") then tx = tx + 18 end
        local htxt = T("VehHiddenSelected", tostring(hidden), nil, nil, nil)
        local avail = math.max(0, self.keepFilteredBtn:getX() - tx - 6)
        local fit = U.fit(htxt, avail, UIFont.Small)
        U.text(self, fit, tx, hy + math.floor((hh - FH) / 2), "textMuted", UIFont.Small)
        if fit ~= htxt then self:addTipRect(inP, hy, avail + 18, hh, htxt) end
    end
end

function Tab:renderSingle()
    local FH = U.fontH(UIFont.Small)
    local FM = U.fontH(UIFont.Medium)
    local ch = W.ctrlH()
    local tm = getTextManager()
    local S = self.S
    local D, B = S.D, S.B
    local sc = self.scene

    -- 上卡左標題與操作提示
    local prevTitle = T("ColPreview", nil, nil, nil, nil)
    U.text(self, prevTitle, S.prevX, S.prevHeadY, "text", UIFont.Small)
    local prevTitleW = tm:MeasureStringX(UIFont.Small, prevTitle)

    if self.mode == "empty" then
        local drag = T("DragHint", nil, nil, nil, nil)
        local dAvail = math.max(0, S.prevW - prevTitleW - 18)
        U.textRight(self, U.fit(drag, dAvail, UIFont.Small), S.prevX + S.prevW - 6, S.prevHeadY, "textFaint", UIFont.Small)
        U.fill(self, sc:getX(), sc:getY(), sc.width, sc.height, sc.backgroundColor, "rect")
        U.border(self, sc:getX(), sc:getY(), sc.width, sc.height, { r = 1, g = 1, b = 1, a = 0.08 }, "rect")
        local pick = T("PickVehicle", nil, nil, nil, nil)
        local pw = tm:MeasureStringX(UIFont.Small, pick)
        U.text(self, U.fit(pick, sc.width - 16, UIFont.Small),
            sc:getX() + math.max(8, math.floor((sc.width - pw) / 2)),
            sc:getY() + math.floor((sc.height - FH) / 2), "textMuted", UIFont.Small)
        U.text(self, T("WhereSpawns", nil, nil, nil, nil), B.tableX, B.headY, "text", UIFont.Small)
        local ey = B.headerY
        for _, line in ipairs(U.wrap(T("EmptyRight", nil, nil, nil, nil), B.tableW, UIFont.Small)) do
            if ey + FH > B.y + B.h - self.inP then break end
            U.text(self, line, B.tableX, ey, "textMuted", UIFont.Small)
            ey = ey + FH + 2
        end
        return
    end

    local full = self.selectedFull
    if not (full and C.data and C.data.catalog[full]) then return end
    local v = C.data.catalog[full]
    local names = skinsOf(full)

    -- 上卡左：3D 預覽或貼圖退回
    if self:showsTexture() then
        local peek = T("SkinPeek", tostring(self.skin + 1), tostring(#names), nil, nil)
        U.textRight(self, U.fit(peek, math.max(0, S.prevW - prevTitleW - 18), UIFont.Small),
            S.prevX + S.prevW - 6, S.prevHeadY, "text", UIFont.Small)
        U.fill(self, sc:getX(), sc:getY(), sc.width, sc.height, sc.backgroundColor, "rect")
        U.border(self, sc:getX(), sc:getY(), sc.width, sc.height, { r = 1, g = 1, b = 1, a = 0.08 }, "rect")
        local tex = names[self.skin + 1] and getTexture("media/textures/" .. names[self.skin + 1] .. ".png")
        if tex then
            local size = math.min(sc.width, sc.height)
            self:drawTextureScaled(tex, sc:getX() + math.floor((sc.width - size) / 2),
                sc:getY() + math.floor((sc.height - size) / 2), size, size, 1, 1, 1, 1)
        end
    else
        local drag = T("DragHint", nil, nil, nil, nil)
        local dAvail = math.max(0, S.prevW - prevTitleW - 18)
        local fitDrag = U.fit(drag, dAvail, UIFont.Small)
        U.textRight(self, fitDrag, S.prevX + S.prevW - 6, S.prevHeadY, "textFaint", UIFont.Small)
        if fitDrag ~= drag then self:addTipRect(S.prevX + prevTitleW + 8, S.prevHeadY, dAvail, FH, drag) end
    end

    -- 上卡右：車名、腳本名、資訊 pill、塗裝、說明、生成旁註、此車倍率與算式
    local sm = C.multOf("sources", v.source)
    local vm = C.multOf("vehicles", full)
    local formula = T("VehMultFormula", fmtMultShort(sm), fmtMultShort(vm), fmtMultShort(sm * vm), nil)
    local noteText = self.blockedPart and T("PreviewBlockedNote", nil, nil, nil, nil)
        or (#names > 1 and T("PreviewPaintNote", nil, nil, nil, nil) or T("PreviewColorNote", nil, nil, nil, nil))
    if self.previewState == "exhausted" then
        noteText = noteText .. " " .. T("PreviewQuotaNote", nil, nil, nil, nil)
    end
    local skinLbl = #names > 0 and T("VehCurrentSkin", tostring(math.min(self.skin + 1, #names)),
        tostring(#names), nil, nil) or nil

    if D.sameActionRow then
        -- tight（720p 字級 3–5）：壓成 4 列保留色票 2 列 x 28px
        local combined = v.display .. "  (" .. full .. ")"
        local fitName = U.fit(combined, D.w, UIFont.Small)
        U.text(self, fitName, D.x, D.nameY, "text", UIFont.Small)
        self:addTipRect(D.x, D.nameY, D.w, FH, v.display .. " <LINE> " .. full .. " <LINE> " .. formula)
        local pillMaxX = D.x + D.w
        if skinLbl then
            local skinW = tm:MeasureStringX(UIFont.Small, skinLbl)
            U.textRight(self, U.fit(skinLbl, math.floor(D.w * 0.45), UIFont.Small), D.x + D.w,
                D.pillY + math.floor((D.pillH - FH) / 2), "text", UIFont.Small)
            pillMaxX = D.x + D.w - math.min(skinW, math.floor(D.w * 0.45)) - 8
        end
        local bx = D.x
        bx = bx + drawPill(self, T("InfoSource", U.packName(v.source), nil, nil, nil),
            bx, D.pillY, math.max(0, pillMaxX - bx), "textMuted", nil) + 6
        if pillMaxX - bx >= 40 then
            drawPill(self, T("InfoSkins", tostring(v.skins or #names), nil, nil, nil),
                bx, D.pillY, math.max(0, pillMaxX - bx), "textMuted", nil)
        end
        if D.noteY then
            local fitNote = U.fit(noteText, D.w, UIFont.Small)
            U.text(self, fitNote, D.x, D.noteY, "textFaint", UIFont.Small)
            self:addTipRect(D.x, D.noteY, D.w, FH, noteText .. " <LINE> " .. formula)
        end
    else
        local fitName = U.fit(v.display, D.w, UIFont.Medium)
        U.text(self, fitName, D.x, D.nameY, "text", UIFont.Medium)
        if fitName ~= v.display then self:addTipRect(D.x, D.nameY, D.w, FM, v.display) end
        U.text(self, U.fit(full, D.w, UIFont.Small), D.x, D.scriptY, "textMuted", UIFont.Small)

        -- 中性資訊 pill：來源、塗裝數、停用／新偵測（不溢位）
        local bx, rightLim = D.x, D.x + D.w
        bx = bx + drawPill(self, T("InfoSource", U.packName(v.source), nil, nil, nil),
            bx, D.pillY, math.max(0, rightLim - bx), "textMuted", nil) + 6
        if rightLim - bx >= 40 then
            bx = bx + drawPill(self, T("InfoSkins", tostring(v.skins or #names), nil, nil, nil),
                bx, D.pillY, math.max(0, rightLim - bx), "textMuted", nil) + 6
        end
        if not C.isEnabled(full) and rightLim - bx >= 40 then
            bx = bx + drawPill(self, T("StatusDisabled", nil, nil, nil, nil),
                bx, D.pillY, math.max(0, rightLim - bx), "textMuted", "lock") + 6
        end
        if v.new and rightLim - bx >= 40 then
            drawPill(self, T("BadgeNew", nil, nil, nil, nil),
                bx, D.pillY, math.max(0, rightLim - bx), "textMuted", "tag")
        end

        if skinLbl then
            U.text(self, U.fit(skinLbl, D.w, UIFont.Small), D.x, D.skinLabelY, "text", UIFont.Small)
        end

        -- 塗裝說明：normal 最多 2 行，compact 縮成 1 行（全文進滑過提示）
        if D.noteMaxLines == 1 then
            local fitN = U.fit(noteText, D.w, UIFont.Small)
            U.text(self, fitN, D.x, D.noteY, "textFaint", UIFont.Small)
            self:addTipRect(D.x, D.noteY, D.w, FH + 2, noteText)
        else
            local lines = U.wrap(noteText, D.w, UIFont.Small)
            local ny = D.noteY
            for i = 1, math.min(2, #lines) do
                local txt = (i == 2 and #lines > 2) and U.fit(lines[2] .. " " .. lines[3], D.w, UIFont.Small) or lines[i]
                U.text(self, txt, D.x, ny, "textFaint", UIFont.Small)
                ny = ny + FH + 2
            end
            if #lines > 2 then self:addTipRect(D.x, D.noteY, D.w, FH * 2 + 4, noteText) end
        end

        -- 生成到身邊旁註
        local sideX = self.spawnBtn:getRight() + 10
        local sideAvail = D.x + D.w - sideX
        if sideAvail >= 48 then
            local sideTxt = T("VehSpawnInstant", nil, nil, nil, nil)
            local fitSide = U.fit(sideTxt, sideAvail, UIFont.Small)
            local sy = D.spawnY + math.floor((ch - FH) / 2)
            U.text(self, fitSide, sideX, sy, "textMuted", UIFont.Small)
            if fitSide ~= sideTxt then self:addTipRect(sideX, D.spawnY, sideAvail, ch, sideTxt) end
        end

        -- 分隔線＋此車倍率＋算式行
        U.fill(self, D.x, D.divY, D.w, 1, { r = 1, g = 1, b = 1, a = 0.14 }, "rect")
        local multAvail = math.max(0, D.w - self.vehStepW - 8)
        U.text(self, U.fit(T("VehicleMult", nil, nil, nil, nil), multAvail, UIFont.Small),
            D.x, D.vehMultY + math.floor((ch - FH) / 2), "text", UIFont.Small)
        local fitF = U.fit(formula, D.w, UIFont.Small)
        U.text(self, fitF, D.x, D.formulaY, "textMuted", UIFont.Small)
        if fitF ~= formula then self:addTipRect(D.x, D.formulaY, D.w, FH, formula) end
    end

    -- 色票（保留 drawSwatches(names, x, y, w, h) 簽名；固定在專屬區塊內，不被說明或按鈕擠壓）
    self.swatches = nil
    if #names > 1 then
        self:drawSwatches(names, D.x, D.swatchY, D.w, D.swatchH)
    end

    -- 下卡：標題列（「這台車會在哪裡生成」＋「區域權重（N）」）
    local rightBtnX = B.toggleInHeader and self.toggleBtn:getX() or self.addBtn:getX()
    local headRightLim = rightBtnX - 8
    local headTY = B.headY + math.floor((B.headH - FH) / 2)
    local whereTxt = T("WhereSpawns", nil, nil, nil, nil)
    local cntTxt = T("VehZoneWeightCount", tostring(self:activeZoneCount(full)), nil, nil, nil)
    local whereW = tm:MeasureStringX(UIFont.Small, whereTxt)
    local cntW = tm:MeasureStringX(UIFont.Small, cntTxt)
    if B.tableX + whereW + 12 + cntW <= headRightLim then
        U.text(self, whereTxt, B.tableX, headTY, "text", UIFont.Small)
        U.text(self, cntTxt, B.tableX + whereW + 12, headTY, "textMuted", UIFont.Small)
    else
        local fullHead = whereTxt .. "  " .. cntTxt
        U.text(self, U.fit(fullHead, math.max(0, headRightLim - B.tableX), UIFont.Small), B.tableX, headTY, "text", UIFont.Small)
    end

    -- 下卡表格外框＋W.header 共用表頭
    local tableH = (B.boxY + B.boxH) - B.headerY
    U.border(self, B.tableX, B.headerY, B.tableW, tableH, { r = 1, g = 1, b = 1, a = 0.12 }, "rect")
    local cols = self.zoneCols
    W.header(self, B.tableX, B.headerY, B.tableW, {
        { text = T("VehColZoneName", nil, nil, nil, nil), x = cols[1].x, w = cols[1].w, align = "left" },
        { text = T("ColWeight", nil, nil, nil, nil), x = cols[2].x, w = cols[2].w, align = "left" },
        { text = T("VehColEffWeight", nil, nil, nil, nil), x = cols[3].x, w = cols[3].w, align = "left" },
        { text = T("ColShare", nil, nil, nil, nil), x = cols[4].x, w = cols[4].w, align = "left" },
        { text = T("VehColAction", nil, nil, nil, nil), x = cols[5].x, w = cols[5].w, align = "right" },
    })

    if #self.zoneRows == 0 then
        local ly = self.zoneBox:getY() + 8
        for _, line in ipairs(U.wrap(T("NoZones", nil, nil, nil, nil), self.zoneBox.width - 16, UIFont.Small)) do
            if ly + FH > self.zoneBox:getBottom() - 4 then break end
            U.text(self, line, self.zoneBox:getX() + 10, ly, "textMuted", UIFont.Small)
            ly = ly + FH + 2
        end
    end
end

function Tab:renderBatch()
    local FH = U.fontH(UIFont.Small)
    local ch = W.ctrlH()
    local inP = self.inP
    local BM, BR = self.BM, self.BR
    -- 每幀都畫，同 commonMult 不排序整個選取：直接數，來源照各自最小的車名排（＝排序後依序出現的順序）
    local totalSel = 0
    local bySrc, firstKey, srcOrder = {}, {}, {}
    for k in pairs(self.sel.set) do
        totalSel = totalSel + 1
        local src = C.data.catalog[k] and C.data.catalog[k].source or "?"
        if not bySrc[src] then bySrc[src] = 0; srcOrder[#srcOrder + 1] = src end
        bySrc[src] = bySrc[src] + 1
        if not firstKey[src] or k < firstKey[src] then firstKey[src] = k end
    end
    M.sortSafe(srcOrder, function(a, b) return firstKey[a] < firstKey[b] end)
    local hidden = self:hiddenSelectedCount()
    local visibleSel = math.max(0, totalSel - hidden)

    -- 中卡標題：「已選車款（N）」
    local pickedTitle = T("VehBatchPickedTitle", tostring(totalSel), nil, nil, nil)
    local pHeadAvail = math.max(0, self.clearBtn:getX() - (BM.x + inP) - 8)
    U.text(self, U.fit(pickedTitle, pHeadAvail, UIFont.Small),
        BM.x + inP, BM.headY + math.floor((BM.headH - FH) / 2), "text", UIFont.Small)

    -- 中卡摘要行：各來源台數｜目前結果 N 款，其他 M 款
    local srcParts = {}
    for _, src in ipairs(srcOrder) do
        srcParts[#srcParts + 1] = T("VehBatchSrcItem", U.packName(src), tostring(bySrc[src]), nil, nil)
    end
    local visPart = hidden > 0
        and T("VehBatchSummaryVis", tostring(visibleSel), tostring(hidden), nil, nil)
        or T("VehBatchSummaryAllVis", tostring(totalSel), nil, nil, nil)
    local sumText = table.concat(srcParts, ", ") .. " | " .. visPart
    local sumAvail = BM.w - inP * 2
    local fitSum = U.fit(sumText, sumAvail, UIFont.Small)
    U.text(self, fitSum, BM.x + inP, BM.sumY, "textMuted", UIFont.Small)
    if fitSum ~= sumText or #srcParts > 1 then
        local tipLines = {}
        for _, p in ipairs(srcParts) do tipLines[#tipLines + 1] = p end
        tipLines[#tipLines + 1] = visPart
        self:addTipRect(BM.x + inP, BM.sumY, sumAvail, FH, table.concat(tipLines, " <LINE> "))
    end

    -- 中卡表頭與外框
    local pTableH = (BM.listY + BM.listH) - BM.headerY
    U.border(self, BM.tableX, BM.headerY, BM.tableW, pTableH, { r = 1, g = 1, b = 1, a = 0.12 }, "rect")
    local pc = self.pickedCols
    W.header(self, BM.tableX, BM.headerY, BM.tableW, {
        { text = T("VehColModelScript", nil, nil, nil, nil), x = pc[1].x, w = pc[1].w, align = "left" },
        { text = T("ColSource", nil, nil, nil, nil), x = pc[2].x, w = pc[2].w, align = "left" },
        { text = T("VehColVehMult", nil, nil, nil, nil), x = pc[3].x, w = pc[3].w, align = "left" },
    })

    -- 右卡：標題、作用範圍、每款倍率、區域分組、啟用狀態分組
    local rx = BR.x + inP
    local rw = BR.w - inP * 2
    U.text(self, U.fit(T("VehBatchEditTitle", tostring(totalSel), nil, nil, nil), rw, UIFont.Small),
        rx, BR.titleY, "text", UIFont.Small)
    local scope = hidden > 0
        and T("VehBatchScopeHidden", tostring(hidden), nil, nil, nil)
        or T("VehBatchScopeAll", nil, nil, nil, nil)
    if BR.scopeLines == 1 then
        local fitS = U.fit(scope, rw, UIFont.Small)
        U.text(self, fitS, rx, BR.scopeY, "textMuted", UIFont.Small)
        if fitS ~= scope then self:addTipRect(rx, BR.scopeY, rw, FH, scope) end
    else
        local lines = U.wrap(scope, rw, UIFont.Small)
        local sy = BR.scopeY
        for i = 1, math.min(2, #lines) do
            local txt = (i == 2 and #lines > 2) and U.fit(lines[2] .. " " .. lines[3], rw, UIFont.Small) or lines[i]
            U.text(self, txt, rx, sy, "textMuted", UIFont.Small)
            sy = sy + FH + 2
        end
        if #lines > 2 then self:addTipRect(rx, BR.scopeY, rw, FH * 2 + 4, scope) end
    end

    local multAvail = math.max(0, rw - self.batchStepW - 8)
    U.text(self, U.fit(T("BatchMult", nil, nil, nil, nil), multAvail, UIFont.Small),
        rx, BR.multY + math.floor((ch - FH) / 2), "text", UIFont.Small)

    if BR.multNoteY then
        local mn = T("VehBatchMultNote", nil, nil, nil, nil)
        local fitMn = U.fit(mn, rw, UIFont.Small)
        U.text(self, fitMn, rx, BR.multNoteY, "textMuted", UIFont.Small)
        if fitMn ~= mn then self:addTipRect(rx, BR.multNoteY, rw, FH, mn) end
    end
    U.text(self, T("ColZones", nil, nil, nil, nil), rx, BR.zoneHeadY, "textMuted", UIFont.Small)
    if BR.zoneNoteY then
        local zn = T("VehBatchZoneNote", nil, nil, nil, nil)
        local fitZn = U.fit(zn, rw, UIFont.Small)
        U.text(self, fitZn, rx, BR.zoneNoteY, "textMuted", UIFont.Small)
        if fitZn ~= zn then self:addTipRect(rx, BR.zoneNoteY, rw, FH, zn) end
    end
    U.text(self, T("VehBatchEnableGroup", nil, nil, nil, nil), rx, BR.enHeadY, "textMuted", UIFont.Small)
end

-- 依可用空間縮放色票並加畫編號，塞不下的列不畫；預覽中的那款用強調色框，滑過的框變亮
-- 簽名保留：drawSwatches(names, x, y, w, h)
function Tab:drawSwatches(names, x, y, w, h)
    local gap = 6
    local s = self.compact and 28 or 44
    local cols = 1
    while true do
        cols = math.max(1, math.floor((w + gap) / (s + gap)))
        if s <= 28 or math.ceil(#names / cols) * (s + gap) - gap <= h then break end
        s = s - 4
    end
    local mx, my = self:getMouseX(), self:getMouseY()
    local fh = U.fontH(UIFont.Small)
    local tm = getTextManager()
    self.swatches = {}
    for i, name in ipairs(names) do
        local sx = x + ((i - 1) % cols) * (s + gap)
        local sy = y + math.floor((i - 1) / cols) * (s + gap)
        if sy + s > y + h then break end
        local tex = getTexture("media/textures/" .. name .. ".png")
        U.fill(self, sx, sy, s, s, "well", "rect")
        if tex then self:drawTextureScaled(tex, sx, sy, s, s, 1, 1, 1, 1) end
        local active = self.skin == i - 1
        local hover = self:isMouseOver() and mx >= sx and mx < sx + s and my >= sy and my < sy + s
        -- 左上角畫半透底襯編號（字高放得進色票時才畫，避免 720p 字級 3–5 數字突出色票底緣；滑過永遠提示款號）
        if fh <= s - 2 then
            local idxTxt = tostring(i)
            local iw = tm:MeasureStringX(UIFont.Small, idxTxt)
            local bgW = math.min(s - 2, iw + 6)
            local bgH = math.min(s - 2, fh)
            U.fill(self, sx + 1, sy + 1, bgW, bgH, { r = 0, g = 0, b = 0, a = 0.65 }, "rect")
            U.text(self, idxTxt, sx + 4, sy + 1, active and "accent" or "text", UIFont.Small)
        end
        self:addTipRect(sx, sy, s, s, T("SkinIndex", tostring(i), nil, nil, nil))
        local col = active and U.COL.accent or { r = 1, g = 1, b = 1, a = hover and 0.65 or 0.2 }
        U.border(self, sx, sy, s, s, col, "rect")
        if active and s >= 12 then
            U.border(self, sx + 1, sy + 1, s - 2, s - 2, col, "rect")
        end
        self.swatches[i] = { sx, sy, s }
    end
end

function Tab.drawSourceRow(list, y, item)
    local d = item.item
    local tab = list.tab
    local w = W.rowBg(list, y, item, tab.source == d.key)
    local fh = U.fontH(UIFont.Small)
    local ph = math.max(20, fh + 4)
    local tm = getTextManager()
    local mid = y + math.floor((list.itemheight - fh) / 2)
    local pillY = y + math.floor((list.itemheight - ph) / 2)
    local rx = w - 12
    U.textRight(list, tostring(d.count), rx, mid, "textMuted", UIFont.Small)
    rx = rx - tm:MeasureStringX(UIFont.Small, tostring(d.count)) - 8
    local m = d.key ~= ALL and C.multOf("sources", d.key) or 1
    if m ~= 1 then
        local label = fmtMult(m)
        local pw = math.min(math.max(0, rx - 30), pillWidth(label, nil))
        if pw >= 16 then
            rx = rx - pw
            drawPill(list, label, rx, pillY, pw, "text", nil)
            rx = rx - 6
        end
    end
    if d.new and d.new > 0 then
        local label = T("BadgeNewCount", tostring(d.new), nil, nil, nil)
        local pw = math.min(math.max(0, rx - 30), pillWidth(label, "tag"))
        if pw >= 16 then
            rx = rx - pw
            drawPill(list, label, rx, pillY, pw, "textMuted", "tag")
            rx = rx - 6
        end
    end
    U.text(list, U.fit(item.text, math.max(0, rx - 22), UIFont.Small), 14, mid,
        tab.source == d.key and "accent" or "text", UIFont.Small)
    return y + list.itemheight
end

function Tab.drawVehicleRow(list, y, item)
    -- W.list 換掉了原版會跳過畫面外列的 doDrawItem（ISScrollingListBox.lua:309-311）：車款可能上千列，自己跳
    if y + list:getYScroll() + list.itemheight <= 0 or y + list:getYScroll() >= list.height then return y + list.itemheight end
    local d = item.item
    local tab = list.tab
    local fh = U.fontH(UIFont.Small)
    local ph = math.max(20, fh + 4)
    local tm = getTextManager()
    if d.kind == "group" then
        local w = W.rowBg(list, y, item, false)
        local cy = y + math.floor((list.itemheight - 16) / 2)
        local open = tab.expanded[d.name]
        if not W.icon(list, open and "chevronDown" or "chevronRight", 8, cy, 16, "textMuted") then
            U.text(list, open and "v" or ">", 10, cy, "textMuted", UIFont.Small)
        end
        W.checkbox(list, 30, cy, tab.sel:state(d.members))
        local count = T("Variants", tostring(#d.members), nil, nil, nil)
        U.textRight(list, count, w - 12, y + math.floor((list.itemheight - fh) / 2), "textMuted", UIFont.Small)
        U.text(list, U.fit(d.name, math.max(0, w - 12 - tm:MeasureStringX(UIFont.Small, count) - 64), UIFont.Small),
            54, y + math.floor((list.itemheight - fh) / 2), "text", UIFont.Small)
        return y + list.itemheight
    end
    local on = tab.sel:has(d.full)
    local w = W.rowBg(list, y, item, on)
    local v = C.data.catalog[d.full]
    local cx = d.child and 30 or 8
    W.checkbox(list, cx, y + math.floor((list.itemheight - 16) / 2), on)
    local x = cx + 24
    local enabled = C.isEnabled(d.full)
    local right = w - 8
    local pillY = tab.tight and (y + math.floor((list.itemheight - ph) / 2)) or (y + 3)
    local m = C.multOf("vehicles", d.full)
    if not enabled then
        local lbl = T("MarkDisabled", nil, nil, nil, nil)
        local pw = math.min(math.max(0, right - x - 20), pillWidth(lbl, "lock"))
        if pw >= 16 then right = right - pw; drawPill(list, lbl, right, pillY, pw, "textMuted", "lock") end
    elseif v.new then
        local lbl = T("BadgeNew", nil, nil, nil, nil)
        local pw = math.min(math.max(0, right - x - 20), pillWidth(lbl, "tag"))
        if pw >= 16 then right = right - pw; drawPill(list, lbl, right, pillY, pw, "textMuted", "tag") end
    elseif m ~= 1 then
        local lbl = fmtMult(m)
        local pw = math.min(math.max(0, right - x - 20), pillWidth(lbl, nil))
        if pw >= 16 then right = right - pw; drawPill(list, lbl, right, pillY, pw, "text", nil) end
    end
    if tab.tight then
        U.text(list, U.fit(v.display, math.max(0, right - x - 6), UIFont.Small), x,
            y + math.floor((list.itemheight - fh) / 2), enabled and "text" or "textFaint", UIFont.Small)
    else
        U.text(list, U.fit(v.display, math.max(0, right - x - 6), UIFont.Small), x, y + 4,
            enabled and "text" or "textFaint", UIFont.Small)
        U.text(list, U.fit(d.full, math.max(0, w - x - 12), UIFont.Small), x, y + fh + 6, "textMuted", UIFont.Small)
    end
    return y + list.itemheight
end

-- 多選中卡「已選車款表」列繪製：車名＋腳本名（tight 單行）、來源、此車倍率、列尾 x（點擊取消選取）
function Tab.drawPickedRow(list, y, item)
    local tab = list.tab
    local full = item.item.full
    local v = C.data and C.data.catalog[full]
    local fh = U.fontH(UIFont.Small)
    local h = list.itemheight
    local w = W.rowBg(list, y, item, false)
    if not v then return y + h end
    local cols = tab.pickedCols
    local mid = y + math.floor((h - fh) / 2)
    local enabled = C.isEnabled(full)
    if tab.tight then
        U.text(list, U.fit(v.display, math.max(0, cols[1].w - 4), UIFont.Small), cols[1].x, mid,
            enabled and "text" or "textFaint", UIFont.Small)
    else
        U.text(list, U.fit(v.display, math.max(0, cols[1].w - 4), UIFont.Small), cols[1].x, y + 4,
            enabled and "text" or "textFaint", UIFont.Small)
        U.text(list, U.fit(full, math.max(0, cols[1].w - 4), UIFont.Small), cols[1].x, y + fh + 6, "textMuted", UIFont.Small)
    end
    U.text(list, U.fit(U.packName(v.source), math.max(0, cols[2].w - 4), UIFont.Small), cols[2].x, mid, "textMuted", UIFont.Small)
    local m = C.multOf("vehicles", full)
    U.text(list, U.fit(fmtMult(m), math.max(0, cols[3].w - 4), UIFont.Small), cols[3].x, mid,
        m ~= 1 and "text" or "textMuted", UIFont.Small)

    -- 列尾取消按鈕（自繪命中，避開捲軸區）
    local bx = cols[4].x
    local bw = math.min(cols[4].w, math.max(18, w - bx - 4))
    local mx = list:getMouseX()
    local hoverX = list.mouseoverselected == item.index and mx >= bx - 4 and mx < bx + bw + 4 and mx < w
    if hoverX then
        U.fill(list, bx, y + 4, bw, h - 8, "hover", nil)
    end
    local tok = hoverX and "text" or "textMuted"
    if not W.icon(list, "close", bx + math.floor((bw - 12) / 2), y + math.floor((h - 12) / 2), 12, tok) then
        local tm = getTextManager()
        local xw = tm:MeasureStringX(UIFont.Small, "x")
        U.text(list, "x", bx + math.floor((bw - xw) / 2), mid, tok, UIFont.Small)
    end
    U.fill(list, 6, y + h - 1, w - 12, 1, { r = 1, g = 1, b = 1, a = 0.06 }, "rect")
    return y + h
end

-- ---------------------------------------------------------------- 單行區域權重列（區域名、stepper、有效權重、占比、移出／加回）
MVSC_ZoneWeightRow = ISPanel:derive("MVSC_ZoneWeightRow")
local Row = MVSC_ZoneWeightRow

function Row:new(x, y, w, h, tab, zone)
    local o = ISPanel:new(x, y, w, h)
    setmetatable(o, self)
    self.__index = self
    o.tab, o.zone = tab, zone
    o.background = false
    return o
end

function Row:createChildren()
    local ch = W.ctrlH()
    local tab, zone = self.tab, self.zone
    local cols = tab.zoneCols
    local cy = math.floor((self.height - ch) / 2)
    self.stepper = W.stepper(self, cols[2].x, cy, cols[2].w, ch, {
        get = function() return C.weightOf(zone, tab.selectedFull) end,
        set = function(v) C.setWeight(zone, tab.selectedFull, v) end,
        step = stepWeight, format = function(v) return U.num(v or 0) end,
        title = T("SetWeight", nil, nil, nil, nil), prompt = T("WeightPrompt", nil, nil, nil, nil) })
    self.actionBtn = W.button(self, cols[5].x, cy, cols[5].w, ch,
        T("VehZoneRemove", nil, nil, nil, nil), self, Row.onAction, "ghost", nil)
    self.removeBtn = self.actionBtn -- 保留舊欄位別名
end

function Row:onAction()
    local full = self.tab.selectedFull
    if not full then return end
    if C.weightOf(self.zone, full) > 0 then
        C.setWeight(self.zone, full, 0)
    else
        -- 加回規則：未套用變更裡有此區此車的 weight 項目就撤銷回已套用值，沒有才還原回原版
        local found
        for _, e in ipairs(C.changes()) do
            if e.k == "weight" and e.z == self.zone and e.s == full then
                found = e
                break
            end
        end
        if found then
            C.revert(found)
        else
            C.resetZoneWeights(self.zone, { full })
        end
    end
end
Row.onRemove = Row.onAction

function Row:prerender()
    local full = self.tab.selectedFull
    if not (full and C.data) then return end
    local fh = U.fontH(UIFont.Small)
    local tm = getTextManager()
    local cols = self.tab.zoneCols
    local mid = math.floor((self.height - fh) / 2)

    local eff = C.effective()
    local z = eff and eff[self.zone]
    local total, mine = 0, nil
    if z then
        for s, def in pairs(z.vehicles) do
            total = total + def.spawnChance
            if s == full then mine = def.spawnChance end
        end
    end

    local rawW = C.weightOf(self.zone, full)
    local removed = rawW <= 0
    self.stepper:setVisible(not removed)
    self.actionBtn:setTitle(T(removed and "VehZoneAddBack" or "VehZoneRemove", nil, nil, nil, nil))
    self.actionBtn:setUsable(true)

    local overBox = self.tab.zoneBox:isMouseOver()
    local hover = overBox and self:isMouseOver()
    if hover then U.fill(self, 0, 0, self.width, self.height, "hover", "rect") end
    U.fill(self, 4, self.height - 1, self.width - 8, 1, { r = 1, g = 1, b = 1, a = 0.08 }, "rect")

    -- 欄 1：區域名稱
    local zLabel = U.zoneLabel(self.zone)
    U.text(self, U.fit(zLabel, math.max(0, cols[1].w - 6), UIFont.Small),
        cols[1].x, mid, (not removed and mine ~= nil) and "text" or "textMuted", UIFont.Small)

    -- 欄 2：已移出時隱藏 stepper、改畫中性 pill
    if removed then
        local badgeH = math.max(20, fh + 4)
        drawPill(self, T("MarkRemoved", nil, nil, nil, nil),
            cols[2].x, math.floor((self.height - badgeH) / 2), cols[2].w, "textMuted", nil)
    end

    -- 欄 3：有效權重（nil 顯示 "-"）
    local effTxt = mine ~= nil and T("VehEffWeightVal", U.num(mine), nil, nil, nil) or "-"
    U.text(self, U.fit(effTxt, math.max(0, cols[3].w - 4), UIFont.Small), cols[3].x, mid, "textMuted", UIFont.Small)

    -- 欄 4：占比「目前 a% -> 草稿 b%」（寬度不夠退回「a% -> b%」）；目前灰字、草稿白字
    local curPct = U.pct(C.currentShare(self.zone, full) * 100)
    local draftPct = U.pct(mine and total > 0 and mine / total * 100 or 0)
    local basePct = U.pct(C.baseShare(self.zone, full) * 100)
    local leftFull = T("VehShareCurArrow", curPct, nil, nil, nil)
    local rightFull = T("VehShareDraft", draftPct, nil, nil, nil)
    -- AngelCodeFont.getWidth(xadvance=false) 對尾端空白只加 charDef.width=0（AngelCodeFont.java:302-306），手動補 5px 讓箭頭與草稿不黏連
    local lwFull = tm:MeasureStringX(UIFont.Small, leftFull) + 5
    local rwFull = tm:MeasureStringX(UIFont.Small, rightFull)
    if lwFull + rwFull <= cols[4].w - 2 then
        U.text(self, leftFull, cols[4].x, mid, "textMuted", UIFont.Small)
        U.text(self, rightFull, cols[4].x + lwFull, mid, "text", UIFont.Small)
    else
        local leftShort = T("VehShareShortArrow", curPct, nil, nil, nil)
        local lwShort = tm:MeasureStringX(UIFont.Small, leftShort) + 5
        local maxShareW = math.max(0, cols[4].w - 2)
        if lwShort < maxShareW - 14 then
            U.text(self, leftShort, cols[4].x, mid, "textMuted", UIFont.Small)
            U.text(self, U.fit(draftPct, maxShareW - lwShort, UIFont.Small),
                cols[4].x + lwShort, mid, "text", UIFont.Small)
        else
            U.text(self, U.fit(leftShort .. draftPct, maxShareW, UIFont.Small),
                cols[4].x, mid, "text", UIFont.Small)
        end
    end

    -- 滑過提示：區域名、目前→草稿全文、原版占比（避開子按鈕自帶 tooltip）
    local onCtrl = (self.stepper:isVisible() and self.stepper:isMouseOver()) or self.actionBtn:isMouseOver()
    if hover and not onCtrl then
        local tip = table.concat({
            zLabel .. " (" .. self.zone .. ")",
            leftFull .. rightFull,
            T("VehShareBaseTip", basePct, nil, nil, nil),
        }, " <LINE> ")
        W.tip(self, tip)
    else
        W.tip(self, nil)
    end
end
