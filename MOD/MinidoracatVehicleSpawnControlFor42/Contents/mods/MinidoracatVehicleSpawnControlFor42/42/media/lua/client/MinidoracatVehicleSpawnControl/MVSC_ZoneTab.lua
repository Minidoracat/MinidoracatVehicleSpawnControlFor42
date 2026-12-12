-- 「區域」分頁（介面重寫 v2）：左＝分組區域卡片，右＝標題列、上半部左右並排（生成設定＋更多參數｜車型組成）、下半部車款與權重 6 欄表。
require "ISUI/ISPanel"
require "ISUI/ISScrollingListBox"
require "MinidoracatVehicleSpawnControl/MVSC_Widgets"

local M = MinidoracatVehicleSpawnControl
local C, U, W = M.Client, M.UI, M.W
local T = U.T

MVSC_ZoneTab = ISPanel:derive("MVSC_ZoneTab")
local Tab = MVSC_ZoneTab
local PAD = W.PAD
local IN = 12
local CHK = 36   -- 列首勾選欄
local ARROW = 34 -- 列尾「在車輛分頁開啟」箭頭
local SHADE = { 0.46, 0.33, 0.25, 0.19 }

-- 面板上調整的參數：前四個（sliders[1..4]）順序不可變（E2E 依索引讀）；後兩個在「更多參數」展開後顯示。
-- 車況 baseVehicleQuality 以 0–2 顯示成 0–200%，其餘皆 0–100%（範圍與預設值見 MVSC_Core.lua）
Tab.PARAMS = {
    { key = "spawnRate", label = "ParamSpawnRate", max = 100, step = 1, scale = 1 },
    { key = "chanceToSpawnBurnt", label = "ParamBurnt", max = 100, step = 1, scale = 1 },
    { key = "chanceToSpawnSpecial", label = "ParamSpecial", max = 100, step = 1, scale = 1 },
    { key = "baseVehicleQuality", label = "ParamQuality", max = 200, step = 5, scale = 100 },
    { key = "chanceToSpawnKey", label = "ParamKey", max = 100, step = 1, scale = 1 },
    { key = "chanceToPartDamage", label = "ParamPartDamage", max = 100, step = 1, scale = 1 },
}

-- Story 組（故事事件／燒毀清單）不顯示「每車位估計」；若 MOD 把故事區與一般停車區併成同表則不隱藏。
-- 塞車區改由 M.isSpawnRateIgnored 依大小寫、別名與 specialCar 統一判斷。
local STORY_ZONES = {}
for _, g in ipairs(U.ZONE_GROUPS) do
    if g.id == "Story" then
        for _, z in ipairs(g.zones) do STORY_ZONES[string.lower(z)] = true end
    end
end

local function isStoryOnlyZone(name, baseZone)
    if type(name) ~= "string" or not STORY_ZONES[string.lower(name)] then return false end
    if type(baseZone) == "table" then
        for _, alias in ipairs(baseZone.aliases or {}) do
            if type(alias) ~= "string" or not STORY_ZONES[string.lower(alias)] then return false end
        end
    end
    return true
end

local function inside(r, x, y)
    return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h
end

function Tab:new(x, y, w, h)
    local o = ISPanel:new(x, y, w, h)
    setmetatable(o, self)
    self.__index = self
    o.background = false
    o.query = ""
    o.vehQuery = ""
    o.sel = W.selection()
    o.order = {}
    o.shown = {}
    o.moreOpen = false
    o.compact = false
    o.compactRow = false
    o.hideNotice = false
    o.paramRects = {}
    o.paramTips = {}
    return o
end

function Tab:createChildren()
    local FH = U.fontH(UIFont.Small)
    local ch = W.ctrlH()
    local tm = getTextManager()
    local lw = math.floor(self.width * 0.24)
    local rx = lw + PAD
    local rw = self.width - rx
    self.lw, self.rx, self.rw = lw, rx, rw
    self.ix, self.iw = rx + IN, rw - IN * 2

    -- 左欄元件（位置與高度交給 layoutLeft / layoutRight 統一設定）
    self.search = W.search(self, IN, 0, lw - IN * 2, ch, T("SearchZone", nil, nil, nil, nil))
    self.zoneList = W.list(self, IN - 4, 0, lw - IN * 2 + 8, 100, FH + 12, Tab.drawZoneRow, self, Tab.onZone)
    self.zoneList.tab = self

    -- 右欄標題列：加入車款…、還原此區域…
    local rzw = tm:MeasureStringX(UIFont.Small, T("ResetZone", nil, nil, nil, nil)) + 44
    self.resetZoneBtn = W.button(self, self.ix + self.iw - rzw, 0, rzw, ch,
        T("ResetZone", nil, nil, nil, nil), self, Tab.onResetZone, "secondary", "reload")
    local avw = tm:MeasureStringX(UIFont.Small, T("ZoneAddVehicle", nil, nil, nil, nil)) + 44
    self.addVehBtn = W.button(self, self.resetZoneBtn:getX() - 8 - avw, 0, avw, ch,
        T("ZoneAddVehicle", nil, nil, nil, nil), self, Tab.onAddVehicle, "secondary", "plus")

    -- 生成設定：6 個參數的數值框與滑桿（前 4 固定顯示，後 2 隨「更多參數」展開）
    self.sliders = {}
    self.paramBtns = {}
    for i, p in ipairs(Tab.PARAMS) do
        local btn = W.button(self, 0, 0, 56, math.max(22, FH + 6), "-", self, Tab.onEditParam, "value", nil)
        btn.param = p
        btn.hint = T(p.label, nil, nil, nil, nil)
        self.paramBtns[i] = btn
        local s = W.slider(self, 0, 0, 100, 18, 0, p.max, p.step, self, Tab.onParam)
        s.param = p
        self.sliders[i] = s
    end
    self.moreBtn = W.button(self, 0, 0, 120, ch, T("ZoneMoreParams", nil, nil, nil, nil),
        self, Tab.onToggleMore, "ghost", nil, "chevronRight")
    self.moreBtn.hint = T("ZoneMoreParamsTip", nil, nil, nil, nil)

    -- 車款與權重：表內搜尋、清除選取、五顆批次鈕（順序不可變）、表格
    self.vehSearch = W.search(self, self.ix, 0, 200, ch, T("ZoneSearchVehicle", nil, nil, nil, nil))
    self.clearBtn = W.button(self, self.ix, 0, 90, ch, T("ClearSelection", nil, nil, nil, nil),
        self, Tab.onClearSel, "ghost", nil)
    local batchSpecs = {
        { "Halve", Tab.onHalve, nil },
        { "Double", Tab.onDouble, nil },
        { "SetWeight", Tab.onSetWeight, nil },
        { "DisableInZone", Tab.onDisableSel, nil },
        { "ResetSelected", Tab.onResetSel, "reload" },
    }
    self.batchBtns = {}
    for i, b in ipairs(batchSpecs) do
        self.batchBtns[i] = W.button(self, self.ix, 0, 90, ch, T(b[1], nil, nil, nil, nil),
            self, b[2], "secondary", b[3])
    end
    self.table = W.list(self, self.ix - 4, 0, self.iw + 8, 100, FH * 2 + 12, Tab.drawVehicleRow, nil, nil)
    self.table.tab = self
    self.table.onMouseDown = Tab.onTableMouseDown
    self.table.onMouseDoubleClick = Tab.onTableDoubleClick

    self:layoutAll()
    self:refresh()
end

-- ---------------------------------------------------------------- 版面計算（字級 1–5 與 720p 自適應）
local function placeSearch(s, x, y, w, h, fh)
    s:setX(x)
    s:setY(y)
    s:setWidth(w)
    s:setHeight(h)
    if s.entry then
        s.entry:setWidth(math.max(10, w - 38))
        s.entry:setY(math.floor((h - fh - 6) / 2))
    end
end

-- 計算右欄各區高度：先用標準配置，表格塞不下 2 列就依序啟動 compact（隱藏小標題／單行批次／單行表列／暫隱頂部提示）
local function computeMetrics(self, compact, compactRow, hideNotice, forceOneRowBatch)
    local FH, FM = U.fontH(UIFont.Small), U.fontH(UIFont.Medium)
    local ch = W.ctrlH()
    local tm = getTextManager()
    local padIn = compact and 8 or IN
    local vGap = compact and 4 or 8
    local cardY = hideNotice and 0 or (FH + (compact and 2 or 6))
    local ix, iw = self.rx + padIn, self.rw - padIn * 2
    local titleH = math.max(FM, ch)
    local topY = cardY + padIn + titleH + vGap

    local splitGap = compact and 12 or 16
    local leftW = math.floor((iw - splitGap) * 0.56)
    local rightW = iw - splitGap - leftW
    local valH = compact and (FH + 2) or math.max(24, FH + 6)
    local sliderH = compact and 14 or 18
    local paramRowH = valH + 2 + sliderH
    local paramGapY = compact and 3 or 6
    local subHeadH = compact and 0 or (FH + 6)
    local estH = compact and math.max(FH + 4, 24) or math.max(ch, FH + 8)
    local paramRows = self.moreOpen and 3 or 2
    local leftH = subHeadH + paramRowH * 2 + paramGapY + paramGapY + estH
    if paramRows == 3 then leftH = leftH + paramGapY + paramRowH end

    local barH = math.max(22, FH + (compact and 2 or 6))
    local pillH = math.max(22, FH + (compact and 2 or 6))
    local pillGapY = compact and 4 or 6
    local pillRows = compact and 1 or 2
    local compHeadH = FH + (compact and 3 or 6)
    local rightH = compHeadH + barH + pillGapY + pillH * pillRows + (pillRows > 1 and pillGapY or 0)
    local splitH = math.max(leftH, rightH)

    local divY = topY + splitH + vGap
    local secY = divY + vGap
    local secH = compact and 0 or (FH + 6)
    local batchY = secY + secH

    -- 操作列：量五顆批次鈕＋已選／清除，看能不能與表內搜尋同列
    local bGap = 6
    local btnIdeal, btnSum = {}, 0
    for i, b in ipairs(self.batchBtns) do
        local bw = tm:MeasureStringX(UIFont.Small, b.title or "") + (b.iconName and 38 or 20)
        btnIdeal[i] = bw
        btnSum = btnSum + bw
    end
    local btnsTotal = btnSum + bGap * (#self.batchBtns - 1)
    local selW = tm:MeasureStringX(UIFont.Small, T("SelectedCount", "999", nil, nil, nil))
    local clw = tm:MeasureStringX(UIFont.Small, T("ClearSelection", nil, nil, nil, nil)) + 16
    local selBlockW = selW + 4 + clw + 8
    local minSearchW = math.min(200, math.max(120, math.floor(iw * 0.20)))
    local twoRowBatch = (not forceOneRowBatch) and (minSearchW + 8 + selBlockW + btnsTotal > iw)
    local batchCtrlH = compact and math.min(ch, FH + 8) or ch
    local batchH = twoRowBatch and (batchCtrlH * 2 + 6) or batchCtrlH

    local headerY = batchY + batchH + vGap
    local headerH = W.headerH()
    local tableY = headerY + headerH
    local tableH = self.height - tableY - padIn
    local rowH = compactRow and (FH + 6) or (FH * 2 + 12)
    return {
        FH = FH, FM = FM, ch = ch, padIn = padIn, vGap = vGap, cardY = cardY,
        ix = ix, iw = iw, titleH = titleH, topY = topY,
        splitGap = splitGap, leftW = leftW, rightW = rightW,
        valH = valH, sliderH = sliderH, paramRowH = paramRowH, paramGapY = paramGapY,
        subHeadH = subHeadH, estH = estH, barH = barH, pillH = pillH, pillGapY = pillGapY,
        pillRows = pillRows, compHeadH = compHeadH, splitH = splitH,
        divY = divY, secY = secY, batchY = batchY, batchCtrlH = batchCtrlH,
        twoRowBatch = twoRowBatch, btnIdeal = btnIdeal, btnsTotal = btnsTotal,
        selW = selW, clw = clw, bGap = bGap,
        headerY = headerY, headerH = headerH, tableY = tableY, tableH = tableH, rowH = rowH,
        compact = compact, compactRow = compactRow, hideNotice = hideNotice,
    }
end

function Tab:layoutAll()
    local m = computeMetrics(self, false, false, false, false)
    if m.tableH < m.rowH * 2 then
        m = computeMetrics(self, true, false, false, false)
    end
    -- 先把表列切單行與藏頂部提示，保留兩行批次列讓五顆按鈕標題可讀；仍不足 2 列（例展開更多參數）才壓單行
    if m.tableH < m.rowH * 2 then
        m = computeMetrics(self, true, true, false, false)
    end
    if m.tableH < m.rowH * 2 then
        m = computeMetrics(self, true, true, true, false)
    end
    if m.tableH < m.rowH * 2 then
        m = computeMetrics(self, true, true, true, true)
    end

    local tm = getTextManager()
    local FH, ch, padIn = m.FH, m.ch, m.padIn
    self.cardY = m.cardY
    self.padIn = padIn
    self.ix, self.iw = m.ix, m.iw
    self.compact, self.compactRow, self.hideNotice = m.compact, m.compactRow, m.hideNotice
    self.topY, self.splitH, self.divY = m.topY, m.splitH, m.divY
    self.leftW, self.compX, self.compW = m.leftW, m.ix + m.leftW + m.splitGap, m.rightW
    self.subHeadH, self.valH, self.paramRowH, self.paramGapY = m.subHeadH, m.valH, m.paramRowH, m.paramGapY
    self.compHeadH, self.barH, self.pillH, self.pillGapY, self.pillRows = m.compHeadH, m.barH, m.pillH, m.pillGapY, m.pillRows
    self.secY, self.batchY, self.batchCtrlH, self.twoRowBatch = m.secY, m.batchY, m.batchCtrlH, m.twoRowBatch
    self.headerY = m.headerY
    self.barY = m.topY + m.compHeadH
    self.legendY = self.barY + m.barH + m.pillGapY
    self.legendH = m.pillH * m.pillRows + (m.pillRows > 1 and m.pillGapY or 0)

    -- 左欄卡片內部定位
    local leftSearchY = m.cardY + padIn + FH + (m.compact and 4 or 8)
    placeSearch(self.search, padIn, leftSearchY, self.lw - padIn * 2, ch, FH)
    local zListY = leftSearchY + ch + (m.compact and 4 or PAD)
    self.zoneList:setX(padIn - 4)
    self.zoneList:setWidth(self.lw - padIn * 2 + 8)
    W.placeList(self.zoneList, zListY, math.max(FH + 12, self.height - zListY - padIn))

    -- 右欄標題列按鈕（最右側兩顆，超寬時依可用寬收斂避免蓋住區域名）
    local titleBtnY = m.cardY + padIn + math.floor((m.titleH - ch) / 2)
    local maxBtnsW = math.floor(m.iw * 0.52)
    local rzw = tm:MeasureStringX(UIFont.Small, T("ResetZone", nil, nil, nil, nil)) + 44
    local avw = tm:MeasureStringX(UIFont.Small, T("ZoneAddVehicle", nil, nil, nil, nil)) + 44
    if rzw + avw + 8 > maxBtnsW then
        local scale = (maxBtnsW - 8) / math.max(1, rzw + avw)
        rzw, avw = math.max(60, math.floor(rzw * scale)), math.max(60, math.floor(avw * scale))
    end
    self.resetZoneBtn:setX(m.ix + m.iw - rzw)
    self.resetZoneBtn:setY(titleBtnY)
    self.resetZoneBtn:setWidth(rzw)
    self.resetZoneBtn:setHeight(ch)
    self.addVehBtn:setX(self.resetZoneBtn:getX() - 8 - avw)
    self.addVehBtn:setY(titleBtnY)
    self.addVehBtn:setWidth(avw)
    self.addVehBtn:setHeight(ch)

    -- 左半：生成設定 2×2（展開 2×3）滑桿與數值框
    local colGap = m.compact and 10 or 12
    local cellW = math.floor((m.leftW - colGap) / 2)
    local valW = math.min(math.floor(cellW * 0.42), tm:MeasureStringX(UIFont.Small, "200%") + 16)
    self.paramColGap, self.paramCellW, self.paramValW = colGap, cellW, valW
    local gridY = m.topY + m.subHeadH
    self.estY = gridY + m.paramRowH * 2 + m.paramGapY * 2
    self.estH = m.estH
    local extraY = self.estY + m.estH + m.paramGapY

    self.paramCells = {}
    for i = 1, #Tab.PARAMS do
        local row = math.floor((i - 1) / 2)
        local col = (i - 1) % 2
        local gx = m.ix + col * (cellW + colGap)
        local gy = (row < 2) and (gridY + row * (m.paramRowH + m.paramGapY)) or extraY
        local visible = i <= 4 or self.moreOpen
        self.paramCells[i] = { x = gx, y = gy, w = cellW, visible = visible }

        local btn = self.paramBtns[i]
        btn:setX(gx + cellW - valW)
        btn:setY(gy)
        btn:setWidth(valW)
        btn:setHeight(m.valH)
        btn:setVisible(visible)

        local sl = self.sliders[i]
        sl:setX(gx - 6)
        sl:setY(gy + m.valH + 2)
        sl:setWidth(cellW + 12)
        sl:setHeight(m.sliderH)
        sl:setVisible(visible)
    end

    -- 沙盒估計行右側的「更多參數」ghost 鈕（收合 chevronRight、展開 chevronDown）；trailIcon 左右共扣 42px
    local moreW = math.min(math.floor(m.leftW * 0.46),
        tm:MeasureStringX(UIFont.Small, T("ZoneMoreParams", nil, nil, nil, nil)) + 48)
    self.moreBtn:setX(m.ix + m.leftW - moreW)
    self.moreBtn:setY(self.estY)
    self.moreBtn:setWidth(moreW)
    self.moreBtn:setHeight(m.estH)
    self.moreBtn.trailIcon = self.moreOpen and "chevronDown" or "chevronRight"
    self.moreBtn.active = self.moreOpen

    -- 下半操作列：表內搜尋、已選／清除、五顆批次鈕
    local bch = m.batchCtrlH
    local bGap = m.bGap
    if not m.twoRowBatch then
        local clw = math.min(m.clw, math.max(48, math.floor(m.iw * 0.18)))
        local selW = math.min(m.selW, math.max(48, math.floor(m.iw * 0.16)))
        local searchMin = math.min(140, math.floor(m.iw * 0.18))
        local maxBtnSpace = math.max(180, m.iw - searchMin - 8 - selW - 4 - clw - 8)
        local btnsW = m.btnsTotal
        local widths = {}
        if btnsW <= maxBtnSpace then
            for i = 1, #self.batchBtns do widths[i] = m.btnIdeal[i] end
        else
            local avail = maxBtnSpace - bGap * (#self.batchBtns - 1)
            local scale = avail / math.max(1, btnsW - bGap * (#self.batchBtns - 1))
            local sum = 0
            for i = 1, #self.batchBtns do
                widths[i] = math.max(32, math.floor(m.btnIdeal[i] * scale))
                sum = sum + widths[i]
            end
            btnsW = sum + bGap * (#self.batchBtns - 1)
        end
        local bx = m.ix + m.iw - btnsW
        for i, b in ipairs(self.batchBtns) do
            b:setX(bx)
            b:setY(m.batchY)
            b:setWidth(widths[i])
            b:setHeight(bch)
            bx = bx + widths[i] + bGap
        end
        local btnsLeft = m.ix + m.iw - btnsW
        self.clearBtn:setX(btnsLeft - 8 - clw)
        self.clearBtn:setY(m.batchY)
        self.clearBtn:setWidth(clw)
        self.clearBtn:setHeight(bch)
        self.selTextRight = self.clearBtn:getX() - 4
        self.selTextY = m.batchY + math.floor((bch - FH) / 2)
        local searchW = math.min(240, math.max(80, self.selTextRight - selW - 8 - m.ix))
        placeSearch(self.vehSearch, m.ix, m.batchY, searchW, bch, FH)
        self.selTextAvail = math.max(0, self.selTextRight - (m.ix + searchW + 8))
    else
        -- 兩行模式：第 1 行搜尋＋已選／清除，第 2 行五顆批次鈕
        local row1Y = m.batchY
        local row2Y = m.batchY + bch + 6
        local clw = math.min(m.clw, math.floor(m.iw * 0.30))
        self.clearBtn:setX(m.ix + m.iw - clw)
        self.clearBtn:setY(row1Y)
        self.clearBtn:setWidth(clw)
        self.clearBtn:setHeight(bch)
        self.selTextRight = self.clearBtn:getX() - 4
        self.selTextY = row1Y + math.floor((bch - FH) / 2)
        local searchW = math.min(280, math.max(120, self.selTextRight - m.selW - 10 - m.ix))
        placeSearch(self.vehSearch, m.ix, row1Y, searchW, bch, FH)
        self.selTextAvail = math.max(0, self.selTextRight - (m.ix + searchW + 8))

        local n = #self.batchBtns
        if m.btnsTotal <= m.iw then
            local bx = m.ix
            for i, b in ipairs(self.batchBtns) do
                b:setX(bx)
                b:setY(row2Y)
                b:setWidth(m.btnIdeal[i])
                b:setHeight(bch)
                bx = bx + m.btnIdeal[i] + bGap
            end
        else
            local bw = math.floor((m.iw - bGap * (n - 1)) / n)
            for i, b in ipairs(self.batchBtns) do
                local w = (i == n) and (m.ix + m.iw - (m.ix + (i - 1) * (bw + bGap))) or bw
                b:setX(m.ix + (i - 1) * (bw + bGap))
                b:setY(row2Y)
                b:setWidth(w)
                b:setHeight(bch)
            end
        end
    end

    -- 表格與捲軸高度
    local rowHChanged = self.table.itemheight ~= m.rowH
    self.table.itemheight = m.rowH
    self.table:setX(m.ix - 4)
    self.table:setWidth(m.iw + 8)
    W.placeList(self.table, m.tableY, math.max(m.rowH * 2, m.tableH))
    if rowHChanged and C.data and self.zone then
        self:rebuildTable()
    elseif C.data and self.zone then
        self:syncParamLocks()
    end
end

-- 6 欄（勾選＋車款／腳本名＋來源＋區域權重＋有效權重＋占比＋箭頭）欄座標；表頭與列共用
function Tab:tableCols(w)
    -- 每列都會呼叫（原版清單每幀對所有列 doDrawItem）；結果只看寬度與字級，量字只在兩者變了才重做
    local fh = U.fontH(UIFont.Small)
    if self._colsW == w and self._colsFh == fh then return self._cols end
    local tm = getTextManager()
    local gap = 10
    local avail = math.max(120, w - CHK - ARROW)
    local shareW = math.max(
        tm:MeasureStringX(UIFont.Small, T("ZoneColShare", nil, nil, nil, nil)),
        tm:MeasureStringX(UIFont.Small, T("ZoneShareFrom", "100.0%", nil, nil, nil) .. "100.0%")
    ) + 14
    local effW = math.max(
        tm:MeasureStringX(UIFont.Small, T("ZoneColEffWeight", nil, nil, nil, nil)),
        tm:MeasureStringX(UIFont.Small, T("ZoneEffSrcMult", "999", "x0.5", nil, nil)),
        tm:MeasureStringX(UIFont.Small, T("MarkRemoved", nil, nil, nil, nil)) + 22,
        tm:MeasureStringX(UIFont.Small, T("MarkDisabled", nil, nil, nil, nil)) + 22
    ) + 8
    local wtW = math.max(
        tm:MeasureStringX(UIFont.Small, T("ZoneColWeight", nil, nil, nil, nil)),
        tm:MeasureStringX(UIFont.Small, "999.9")
    ) + 8
    local srcW = math.min(220, math.max(tm:MeasureStringX(UIFont.Small, T("ColSource", nil, nil, nil, nil)) + 16,
        math.floor(avail * 0.19)))

    local fixed = srcW + wtW + effW + shareW + gap * 4
    local minVeh = math.floor(avail * 0.28)
    if avail - fixed < minVeh then
        local target = math.max(80, avail - minVeh - gap * 4)
        local scale = target / math.max(1, srcW + wtW + effW + shareW)
        srcW = math.max(40, math.floor(srcW * scale))
        wtW = math.max(36, math.floor(wtW * scale))
        effW = math.max(48, math.floor(effW * scale))
        shareW = math.max(60, target - srcW - wtW - effW)
    end
    local vehW = math.max(60, avail - srcW - wtW - effW - shareW - gap * 4)
    local x0 = CHK
    local srcX = x0 + vehW + gap
    local wtX = srcX + srcW + gap
    local effX = wtX + wtW + gap
    local shareX = effX + effW + gap
    self._colsW, self._colsFh = w, fh
    self._cols = {
        vehX = x0, vehW = vehW,
        srcX = srcX, srcW = srcW,
        wtX = wtX, wtW = wtW,
        effX = effX, effW = effW,
        shareX = shareX, shareW = shareW,
    }
    return self._cols
end

-- ---------------------------------------------------------------- 資料
function Tab:refresh()
    if not C.data then return end
    local nCat = 0
    for _ in pairs(C.data.catalog) do nCat = nCat + 1 end
    self.catalogCount = nCat

    local q = string.lower(self.query or "")
    local names = {}
    for z in pairs(C.data.base.zones) do
        if q == "" or string.find(string.lower(z), q, 1, true)
            or string.find(string.lower(U.zoneLabel(z)), q, 1, true) then
            names[z] = true
        end
    end
    local list = self.zoneList
    local keepY = list:getYScroll()
    list:clear()
    for _, g in ipairs(U.groupZones(names)) do
        list:addItem(T("Group_" .. g.group, nil, nil, nil, nil), { header = true })
        for _, z in ipairs(g.zones) do list:addItem(z, { zone = z }, U.zoneLabel(z) .. " <LINE> " .. z) end
    end
    list:setYScroll(keepY)
    if not self.zone or not C.data.base.zones[self.zone] then
        self.zone = C.data.base.zones.parkingstall and "parkingstall" or nil
    end
    self:rebuildTable()
end

local function byWeight(zone)
    return function(a, b)
        local wa, wb = C.weightOf(zone, a), C.weightOf(zone, b)
        if wa ~= wb then return wa > wb end
        return a < b
    end
end

-- 表格列：原始分布、草稿覆寫的聯集；移出的也列出（標示且 0%）。
-- self.order 維持全量（E2E 在讀）；表內搜尋結果另存 self.shown 給點擊與全選使用。
-- 只在切換區域時依權重排序；編輯中維持順序，免得改完權重列就跳位（新加入的排最後）
function Tab:rebuildTable()
    local t = self.table
    local keepY = t:getYScroll()
    t:clear()
    self.shown = {}
    if not (C.data and self.zone) then return end
    local base = C.data.base.zones[self.zone]
    if not base then return end
    local seen, rows = {}, {}
    local function add(s)
        if not seen[s] and C.data.catalog[s] then seen[s] = true; rows[#rows + 1] = s end
    end
    for s in pairs(base.vehicles) do add(s) end
    local dz = C.draft.zones[self.zone]
    if dz and dz.weights then
        for s in pairs(dz.weights) do add(s) end
    end
    if self.orderZone ~= self.zone then
        M.sortSafe(rows, byWeight(self.zone))
        self.order, self.orderZone = rows, self.zone
    else
        local order, kept, added = {}, {}, {}
        for _, s in ipairs(self.order) do
            if seen[s] then order[#order + 1] = s; kept[s] = true end
        end
        for _, s in ipairs(rows) do
            if not kept[s] then added[#added + 1] = s end
        end
        for _, s in ipairs(M.sortSafe(added)) do order[#order + 1] = s end
        self.order = order
    end

    local vq = string.lower(self.vehQuery or "")
    for _, s in ipairs(self.order) do
        local v = C.data.catalog[s]
        if vq == ""
            or string.find(string.lower(v.display), vq, 1, true)
            or string.find(string.lower(s), vq, 1, true)
            or string.find(string.lower(U.packName(v.source)), vq, 1, true) then
            self.shown[#self.shown + 1] = s
            t:addItem(s, { full = s }, self:rowTip(s))
        end
    end
    self.sel:retain(self.order)
    t:setYScroll(keepY)
    self:syncSliders()
end

-- 列提示：完整車名、腳本名、來源、原版與目前占比（原版占比由主表移至此處）、開啟方式
function Tab:rowTip(full)
    local v = C.data.catalog[full]
    local basePct = U.pct(C.baseShare(self.zone, full) * 100)
    local curPct = U.pct(C.currentShare(self.zone, full) * 100)
    return table.concat({
        v.display,
        full,
        T("InfoSource", U.packName(v.source), nil, nil, nil),
        T("ZoneRowShareTip", basePct, curPct, nil, nil),
        T("RowOpenHint", nil, nil, nil, nil),
    }, " <LINE> ")
end

function Tab:isSpawnRateFixed(zone)
    local bz = C.data and C.data.base and C.data.base.zones[zone]
    return M.isSpawnRateIgnored(zone, bz)
end

function Tab:isParamLocked(zone, key)
    return key == "spawnRate" and self:isSpawnRateFixed(zone)
end

function Tab:syncParamLocks()
    for i, p in ipairs(Tab.PARAMS) do
        if p.key == "spawnRate" then
            local locked = self.zone ~= nil and self:isParamLocked(self.zone, p.key)
            local sl = self.sliders and self.sliders[i]
            if sl then
                sl.disabled = locked
                if locked then sl.dragInside = false end
            end
            local btn = self.paramBtns and self.paramBtns[i]
            if btn then
                local want = not locked
                if btn.enable ~= want then
                    btn:setUsable(want)
                    btn.pressed = false -- 停用期間按下、切回一般區才放開時不誤觸發
                end
                btn.hint = locked and T("ZoneTrafficRateFixedTip", nil, nil, nil, nil)
                    or T(p.label, nil, nil, nil, nil)
            end
        end
    end
end

-- 拖曳中的滑桿不回寫（不然會跟滑鼠搶值）
function Tab:syncSliders()
    if not self.zone then return end
    self:syncParamLocks()
    for i, p in ipairs(Tab.PARAMS) do
        local s = self.sliders[i]
        if s and not s.dragInside then s:setValue((C.paramOf(self.zone, p.key) or 0) * p.scale) end
    end
end

function Tab:onDraft()
    if self.zone then self:rebuildTable() end
end

function Tab:selected()
    return self.sel:keys()
end

-- ---------------------------------------------------------------- 事件
function Tab:onZone(item)
    if item.header then return end
    self.zone = item.zone
    self.sel:clear()
    self.vehQuery = ""
    self.paramTips = {}
    self.estTip = nil
    self.lockedSliderRect = nil
    self.lockedSliderTip = nil
    if self.vehSearch and self.vehSearch.entry then self.vehSearch.entry:setText("") end
    self:rebuildTable()
end

-- 畫面上的百分比換成設定值：引擎用 rawgetInt 讀機率（VehicleType.java:88-101），整數欄位取整才和實際一致；
-- 車況（scale ~= 1）保留兩位小數
local function paramValue(p, shown)
    if p.scale == 1 then return math.floor(shown + 0.5) end
    return math.floor(shown / p.scale * 100 + 0.5) / 100
end

function Tab:onParam(value, slider)
    if not (self.zone and slider and slider.param) then return end
    local p = slider.param
    if self:isParamLocked(self.zone, p.key) then return end
    C.setParam(self.zone, p.key, paramValue(p, value))
end

function Tab:onEditParam(button)
    if not (self.zone and button and button.param) then return end
    local p = button.param
    local zone = self.zone
    if self:isParamLocked(zone, p.key) then return end
    local cur = (C.paramOf(zone, p.key) or 0) * p.scale
    local init = U.numInput(cur)
    W.dialog({
        title = T(p.label, nil, nil, nil, nil),
        message = T("ZoneParamPrompt", tostring(p.max), nil, nil, nil),
        input = init,
        confirm = T("Ok", nil, nil, nil, nil),
        onConfirm = function(text)
            if self:isParamLocked(zone, p.key) then return end
            if text == init then return end -- 沒改就不寫（設定檔明寫的值照留）
            local n = tonumber(text)
            if not n then return end
            C.setParam(zone, p.key, paramValue(p, math.max(0, math.min(p.max, n))))
        end,
    })
end

function Tab:onToggleMore()
    self.moreOpen = not self.moreOpen
    self:layoutAll()
end

-- 列出還不在此區清單的車款，依來源分組（原版第一，其餘依來源顯示名稱排序）
local function buildVehiclePickerGroups(zone)
    local present = {}
    local base = C.data.base.zones[zone]
    if base then
        for s in pairs(base.vehicles) do present[s] = true end
    end
    local dz = C.draft.zones[zone]
    if dz and dz.weights then
        for s in pairs(dz.weights) do present[s] = true end
    end

    local bySrc, srcNames = {}, {}
    for full, v in pairs(C.data.catalog) do
        if not present[full] then
            local src = v.source
            local list = bySrc[src]
            if not list then list = {}; bySrc[src] = list end
            list[#list + 1] = { display = v.display, full = full }
            srcNames[src] = U.packName(src)
        end
    end

    local srcOrder = {}
    if bySrc[M.VANILLA] then srcOrder[1] = M.VANILLA end
    local mods = {}
    for src in pairs(bySrc) do
        if src ~= M.VANILLA then mods[#mods + 1] = src end
    end
    M.sortSafe(mods, function(a, b) return string.lower(srcNames[a] or a) < string.lower(srcNames[b] or b) end)
    for _, src in ipairs(mods) do srcOrder[#srcOrder + 1] = src end

    local groups = {}
    for _, src in ipairs(srcOrder) do
        local list = bySrc[src]
        M.sortSafe(list, function(a, b)
            local la, lb = string.lower(a.display), string.lower(b.display)
            if la ~= lb then return la < lb end
            return a.full < b.full
        end)
        local items = {}
        for _, it in ipairs(list) do items[#items + 1] = { it.display, it.full, it.full } end
        groups[#groups + 1] = { title = srcNames[src], items = items }
    end
    return groups
end

function Tab:onAddVehicle(button)
    if not (C.data and self.zone) then return end
    local groups = buildVehiclePickerGroups(self.zone)
    if #groups == 0 then return end
    local w = math.max(360, math.floor(360 * math.max(1, U.fontH(UIFont.Small) / 16)))
    W.picker(button:getAbsoluteX(), button:getAbsoluteY() + button.height + 4, groups, self, Tab.onPickVehicle, {
        width = w,
        search = T("SearchVehicle", nil, nil, nil, nil),
        anchorTop = button:getAbsoluteY(),
        anchor = button,
    })
end

-- 沿用車輛頁「加入區域」的初始權重 10；加入後選中並捲到該列（若被表內搜尋擋住則清搜尋讓新列可見）
function Tab:onPickVehicle(full)
    if not (self.zone and full) then return end
    C.setWeight(self.zone, full, 10)
    local function findShown()
        for i, s in ipairs(self.shown or {}) do
            if s == full then return i end
        end
        return nil
    end
    local idx = findShown()
    if not idx then
        if (self.vehQuery or "") ~= "" then
            self.vehQuery = ""
            if self.vehSearch and self.vehSearch.entry then self.vehSearch.entry:setText("") end
        end
        self:rebuildTable()
        idx = findShown()
    end
    self.sel:only(full)
    if idx and self.table then
        local y = (idx - 1) * self.table.itemheight
        local maxY = math.max(0, self.table:getScrollHeight() - self.table.height)
        self.table:setYScroll(-math.max(0, math.min(y, maxY)))
    end
end

-- 勾選欄＝加入／取消；列尾箭頭＝到「車輛」分頁；其他位置照清單慣例（點選、Ctrl、Shift）
function Tab.onTableMouseDown(list, x, y)
    local row = list:rowAt(x, y)
    if row < 1 or not list.items[row] then return true end
    local tab = list.tab
    if x > list:getWidth() - ARROW then
        if tab.panel then tab.panel:showVehicle(list.items[row].item.full) end
        return true
    end
    tab.sel:click(tab.shown or tab.order, row, x < CHK)
    return true
end

function Tab.onTableDoubleClick(list, x, y)
    local row = list:rowAt(x, y)
    if row > 0 and list.items[row] and list.tab.panel then list.tab.panel:showVehicle(list.items[row].item.full) end
    return true
end

-- 表頭勾選框全選／全取消（依目前表內篩選結果 self.shown）；點組成長條或來源 pill＝改選那個來源的所有車
function Tab:onMouseDown(x, y)
    local hx = self.ix - 4 + 12
    local hh = W.headerH()
    if x >= hx - 6 and x <= hx + 22 and y >= self.headerY - 2 and y <= self.headerY + hh + 2 then
        self.sel:toggleAll(self.shown or self.order)
        return true
    end
    for _, r in ipairs(self.srcRects or {}) do
        if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then
            self:selectSource(r.src)
            return true
        end
    end
    return true
end

function Tab:selectSource(src)
    self.sel:clear()
    for _, s in ipairs(self.order) do
        if C.data.catalog[s].source == src then self.sel.set[s] = true end
    end
end

function Tab:isSourceSelected(src)
    local nSel = self.sel:count()
    if nSel == 0 or not C.data then return false end
    local matched = 0
    for _, s in ipairs(self.order) do
        local v = C.data.catalog[s]
        if v and v.source == src then
            if not self.sel:has(s) then return false end
            matched = matched + 1
        end
    end
    return matched > 0 and matched == nSel
end

function Tab:onClearSel() self.sel:clear() end

local function scale(tab, factor)
    C.batch(function()
        for _, s in ipairs(tab:selected()) do C.setWeight(tab.zone, s, C.weightOf(tab.zone, s) * factor) end
    end)
end

function Tab:onHalve() scale(self, 0.5) end
function Tab:onDouble() scale(self, 2) end

function Tab:onSetWeight()
    local sel = self:selected()
    if #sel == 0 then return end
    local tab = self
    W.dialog({
        title = T("SetWeight", nil, nil, nil, nil),
        message = T("SetWeightPrompt", nil, nil, nil, nil),
        input = "10",
        confirm = T("SetWeight", nil, nil, nil, nil),
        onConfirm = function(text)
            local w = tonumber(text)
            if not w or w < 0 then return end
            C.batch(function()
                for _, s in ipairs(sel) do C.setWeight(tab.zone, s, w) end
            end)
        end,
    })
end

function Tab:onDisableSel()
    local tab = self
    C.batch(function()
        for _, s in ipairs(tab:selected()) do C.setWeight(tab.zone, s, 0) end
    end)
end

function Tab:onResetSel()
    C.resetZoneWeights(self.zone, self:selected())
end

function Tab:onResetZone()
    local zone = self.zone
    if not zone then return end
    W.dialog({
        title = T("ResetZone", nil, nil, nil, nil),
        message = T("ConfirmResetZone", U.zoneLabel(zone), nil, nil, nil),
        confirm = T("ResetZoneConfirm", nil, nil, nil, nil),
        danger = true,
        onConfirm = function() C.resetZone(zone) end,
    })
end

-- ---------------------------------------------------------------- 繪製
function Tab:zoneShares(zone)
    if self._shareVer == C.version and self._shareZone == zone and self._shareData == C.data then
        return self._sTotal, self._sBySrc, self._sPer, self._sCount
    end
    local eff = C.effective()
    local z = eff and eff[zone]
    local total, bySource, per, count = 0, {}, {}, {}
    if z then
        for s, def in pairs(z.vehicles) do
            total = total + def.spawnChance
            per[s] = def.spawnChance
            local src = C.data.catalog[s] and C.data.catalog[s].source or "?"
            bySource[src] = (bySource[src] or 0) + def.spawnChance
            count[src] = (count[src] or 0) + 1
        end
    end
    self._shareVer, self._shareZone, self._shareData = C.version, zone, C.data
    self._sTotal, self._sBySrc, self._sPer, self._sCount = total, bySource, per, count
    return total, bySource, per, count
end

function Tab:collectTip(mx, my)
    if not self:isMouseOver() then return nil end
    if self.compRect and inside(self.compRect, mx, my) and self.srcTip then return self.srcTip end
    if self.titleRect and inside(self.titleRect, mx, my) and self.titleTip then return self.titleTip end
    if self.estRect and inside(self.estRect, mx, my) and self.estTip then return self.estTip end
    if self.noteRect and inside(self.noteRect, mx, my) and self.noteTip then return self.noteTip end
    if self.lockedSliderRect and inside(self.lockedSliderRect, mx, my) and self.lockedSliderTip then
        return self.lockedSliderTip
    end
    for i, r in pairs(self.paramRects) do
        if r and inside(r, mx, my) and self.paramTips[i] then return self.paramTips[i] end
    end
    return nil
end

function Tab:prerender()
    local q = self.search:getText()
    if q ~= self.query then
        self.query = q
        self:refresh()
    end
    local vq = self.vehSearch:getText()
    if vq ~= self.vehQuery then
        self.vehQuery = vq
        self:rebuildTable()
    end

    local nSel = self.sel:count()
    for _, b in ipairs(self.batchBtns) do b:setUsable(nSel > 0) end
    self.clearBtn:setVisible(nSel > 0)
    -- 還原成原版＝清掉草稿裡這區的覆寫（含已套用的），所以看草稿有沒有這區，不看未套用變更
    self.resetZoneBtn:setUsable(self.zone ~= nil and C.draft ~= nil and C.draft.zones[self.zone] ~= nil)
    local hasMoreCars = self.zone ~= nil and C.data ~= nil and (#self.order < (self.catalogCount or 0))
    self.addVehBtn:setUsable(hasMoreCars)

    if C.data and self.zone then
        self:syncParamLocks()
        for i, p in ipairs(Tab.PARAMS) do
            local btn = self.paramBtns[i]
            if btn and btn:isVisible() then
                if self:isParamLocked(self.zone, p.key) then
                    btn:setTitle("-")
                else
                    local v = C.paramOf(self.zone, p.key)
                    btn:setTitle(v ~= nil and (U.num(v * p.scale) .. "%") or "-")
                end
            end
        end
    end

    local mx, my = self:getMouseX(), self:getMouseY()
    W.tip(self, self:collectTip(mx, my))

    if not self.hideNotice then
        U.text(self, U.fit(T("NewChunksNotice", nil, nil, nil, nil), self.width, UIFont.Small),
            0, 0, "textMuted", UIFont.Small)
    end
    local cardH = self.height - self.cardY
    W.card(self, 0, self.cardY, self.lw, cardH)
    W.card(self, self.rx, self.cardY, self.rw, cardH)
    U.text(self, T("ColZones", nil, nil, nil, nil), self.padIn, self.cardY + self.padIn, "text", UIFont.Small)
end

function Tab:drawHeader(ix, tm, FH)
    local FM = U.fontH(UIFont.Medium)
    local ty = self.cardY + self.padIn
    local title = U.zoneLabel(self.zone)
    local maxRight = self.addVehBtn:getX() - 12
    local availTitle = math.max(40, maxRight - ix)
    local fitTitle = U.fit(title, availTitle, UIFont.Medium)
    local tw = tm:MeasureStringX(UIFont.Medium, fitTitle)
    U.text(self, fitTitle, ix, ty, "text", UIFont.Medium)

    local key = self.zone
    local aliases = C.data.base.zones[self.zone].aliases
    if #aliases > 0 then key = key .. "   " .. T("Aliases", table.concat(aliases, ", "), nil, nil, nil) end
    local kx = ix + tw + 12
    local availKey = maxRight - kx
    local fitKey = availKey > 24 and U.fit(key, availKey, UIFont.Small) or ""
    if fitKey ~= "" then
        U.text(self, fitKey, kx, ty + math.floor((FM - FH) / 2), "textMuted", UIFont.Small)
    end
    self.titleRect = { x = ix, y = ty, w = math.max(0, maxRight - ix), h = math.max(FM, FH) }
    if fitTitle ~= title or fitKey ~= key then
        self.titleTip = title .. " <LINE> " .. key
    else
        self.titleTip = nil
    end
end

function Tab:drawSpawnSettings(ix, tm, FH)
    if not self.compact then
        U.text(self, T("ZoneSpawnSettings", nil, nil, nil, nil), ix, self.topY, "text", UIFont.Small)
    end
    self.paramRects = {}
    self.paramTips = {}
    self.lockedSliderRect = nil
    self.lockedSliderTip = nil
    local fixedRate = self:isSpawnRateFixed(self.zone)
    for i, p in ipairs(Tab.PARAMS) do
        local cell = self.paramCells[i]
        if cell and cell.visible then
            local gx, gy, cw = cell.x, cell.y, cell.w
            local vx = gx + cw - self.paramValW
            local textY = gy + math.floor((self.valH - FH) / 2)
            local label = T(p.label, nil, nil, nil, nil)
            if p.key == "spawnRate" and fixedRate then
                local availLbl = math.max(0, vx - 6 - gx)
                U.text(self, U.fit(label, availLbl, UIFont.Small), gx, textY, "textFaint", UIFont.Small)
                local tip = T("ZoneTrafficRateFixedTip", nil, nil, nil, nil)
                self.paramRects[i] = { x = gx, y = gy, w = math.max(0, vx - 2 - gx), h = self.valH }
                self.paramTips[i] = tip
                self.lockedSliderRect = { x = gx, y = gy + self.valH, w = cw, h = math.max(0, self.paramRowH - self.valH) }
                self.lockedSliderTip = tip
            else
                local draftV = C.paramOf(self.zone, p.key)
                local curV = C.currentParam(self.zone, p.key)
                local changed = draftV ~= nil and curV ~= nil and math.abs(draftV - curV) > 1e-6
                local origText = changed and T("ShareBase", U.num(curV * p.scale) .. "%", nil, nil, nil) or nil
                local origW = origText and tm:MeasureStringX(UIFont.Small, origText) or 0
                local lblRight = vx - 6
                local drewOrig = false
                if origText and (lblRight - origW - 6 - gx) >= 32 then
                    U.textRight(self, origText, lblRight, textY, "textFaint", UIFont.Small)
                    lblRight = lblRight - origW - 6
                    drewOrig = true
                end
                local availLbl = math.max(0, lblRight - gx)
                local fitLbl = U.fit(label, availLbl, UIFont.Small)
                U.text(self, fitLbl, gx, textY, "textMuted", UIFont.Small)
                self.paramRects[i] = { x = gx, y = gy, w = math.max(0, vx - 2 - gx), h = self.valH }
                if fitLbl ~= label or (changed and not drewOrig) then
                    local curStr = curV ~= nil and (U.num(curV * p.scale) .. "%") or "-"
                    local drfStr = draftV ~= nil and (U.num(draftV * p.scale) .. "%") or "-"
                    self.paramTips[i] = changed and (label .. ": " .. curStr .. " -> " .. drfStr) or (label .. ": " .. drfStr)
                end
            end
        end
    end

    -- 沙盒估計行：塞車區顯示機率固定說明；Parking／Quality／Service／Mod 組顯示估計（空區改抽不顯示錯誤估算）；純 Story 隱藏
    local estY = self.estY + math.floor((self.estH - FH) / 2)
    local estW = math.max(0, self.moreBtn:getX() - ix - 8)
    local bz = C.data and C.data.base and C.data.base.zones[self.zone]
    if fixedRate then
        local fullNote = T("ZoneTrafficRateFixed", nil, nil, nil, nil)
        U.text(self, U.fit(fullNote, estW, UIFont.Small), ix, estY, "textMuted", UIFont.Small)
        self.estRect = { x = ix, y = self.estY, w = estW, h = self.estH }
        self.estTip = T("ZoneTrafficRateFixedTip", nil, nil, nil, nil)
    elseif not isStoryOnlyZone(self.zone, bz) then
        local rate = SandboxVars and SandboxVars.CarSpawnRate or 4
        local rateLabel = getTextOrNull("Sandbox_CarSpawnRate_option" .. tostring(rate)) or tostring(rate)
        local state = rate == 1 and "none" or C.spawnEstimateState(self.zone)
        if state == "redirect" then
            local fullEst = T("ZoneSandboxEstRedirect", rateLabel, nil, nil, nil)
            U.text(self, U.fit(fullEst, estW, UIFont.Small), ix, estY, "textMuted", UIFont.Small)
            self.estRect = { x = ix, y = self.estY, w = estW, h = self.estH }
            self.estTip = T("ZoneSandboxEstRedirectTip", nil, nil, nil, nil)
        else
            local est = state == "none" and 0
                or math.floor(M.stallChance(C.paramOf(self.zone, "spawnRate"), rate) * 100 + 0.5)
            local fullEst = T("ZoneSandboxEst", rateLabel, tostring(est) .. "%", nil, nil)
            local fitEst = U.fit(fullEst, estW, UIFont.Small)
            U.text(self, fitEst, ix, estY, "textMuted", UIFont.Small)
            self.estRect = { x = ix, y = self.estY, w = estW, h = self.estH }
            self.estTip = fitEst ~= fullEst and fullEst or nil
        end
    else
        self.estRect = nil
        self.estTip = nil
    end
end

-- 來源組成：灰階分段長條＋下方來源 pill（選中用琥珀，最多 2 列＋「還有 N 個來源」）。
-- srcRects 順序維持先長條段（r.y == self.barY）再 pill（r.y ~= self.barY），供點擊與 E2E 定位。
function Tab:drawComposition(tm, FH)
    local cx, cw = self.compX, self.compW
    local total, bySource, _, count = self:zoneShares(self.zone)
    local title = T("Composition", nil, nil, nil, nil)
    local tw = tm:MeasureStringX(UIFont.Small, title)
    U.text(self, U.fit(title, cw, UIFont.Small), cx, self.topY, "text", UIFont.Small)
    local hintAvail = cw - tw - 10
    if hintAvail > 48 then
        U.textRight(self, U.fit(T("LegendHint", nil, nil, nil, nil), hintAvail, UIFont.Small),
            cx + cw, self.topY, "textMuted", UIFont.Small)
    end

    U.fill(self, cx, self.barY, cw, self.barH, { r = 1, g = 1, b = 1, a = 0.05 }, "pill")
    self.srcRects = {}
    self.compRect = { x = cx, y = self.barY, w = cw, h = self.legendY + self.legendH - self.barY }
    if total <= 0 then
        U.text(self, U.fit(T("ZoneEmpty", nil, nil, nil, nil), math.max(0, cw - 16), UIFont.Small),
            cx + 8, self.barY + math.floor((self.barH - FH) / 2), "textMuted", UIFont.Small)
        self.srcTip = nil
        return
    end

    local srcs = M.sortedKeys(bySource)
    M.sortSafe(srcs, function(a, b) return bySource[a] > bySource[b] end)
    local tip = {}
    local x = cx
    for i, src in ipairs(srcs) do
        local w = math.floor(cw * bySource[src] / total)
        if i == #srcs then w = cx + cw - x end
        local g = SHADE[math.min(i, #SHADE)]
        U.fill(self, x, self.barY, w, self.barH, { r = g, g = g, b = g, a = 1 }, "rect")
        local pctStr = U.pct(bySource[src] / total * 100)
        local segLabel = U.packName(src) .. " " .. pctStr
        if w > tm:MeasureStringX(UIFont.Small, segLabel) + 14 then
            U.text(self, segLabel, x + 7, self.barY + math.floor((self.barH - FH) / 2), "text", UIFont.Small)
        end
        self.srcRects[#self.srcRects + 1] = { x = x, y = self.barY, w = w, h = self.barH, src = src }
        tip[#tip + 1] = T("LegendLine", U.packName(src), pctStr, tostring(count[src]), nil)
        x = x + w
    end

    -- 來源 pill：選中用琥珀框字＋selected 底，未選用中性框；最多 self.pillRows 列（正常 2 列、compact 1 列）
    local mx, my = self:getMouseX(), self:getMouseY()
    local over = self:isMouseOver()
    local moreW = tm:MeasureStringX(UIFont.Small, T("LegendMore", "99", nil, nil, nil)) + 8
    local pillGapX = 6
    local maxLines = self.pillRows or 2
    local lx, line, placed = cx, 1, 0
    for i, src in ipairs(srcs) do
        local pctStr = U.pct(bySource[src] / total * 100)
        local rawLbl = T("ZoneSourcePill", U.packName(src), pctStr, tostring(count[src]), nil)
        local reserve = (i < #srcs and line == maxLines) and moreW or 0
        local maxPw = math.max(40, cw - (lx == cx and reserve or 0))
        local lbl = U.fit(rawLbl, math.max(0, maxPw - 18), UIFont.Small)
        local pw = math.min(maxPw, tm:MeasureStringX(UIFont.Small, lbl) + 18)
        if lx > cx and lx + pw + reserve > cx + cw then
            if line >= maxLines then break end
            line, lx = line + 1, cx
            reserve = (i < #srcs and line == maxLines) and moreW or 0
            maxPw = math.max(40, cw - reserve)
            lbl = U.fit(rawLbl, math.max(0, maxPw - 18), UIFont.Small)
            pw = math.min(maxPw, tm:MeasureStringX(UIFont.Small, lbl) + 18)
        end
        if line == maxLines and i < #srcs and lx > cx and lx + pw + moreW > cx + cw then break end
        local ly = self.legendY + (line - 1) * (self.pillH + self.pillGapY)
        local rect = { x = lx, y = ly, w = pw, h = self.pillH, src = src }
        local active = self:isSourceSelected(src)
        local hover = over and inside(rect, mx, my)
        if active then
            U.fill(self, lx, ly, pw, self.pillH, "selected", "pill")
            U.border(self, lx, ly, pw, self.pillH, "accent", "pill")
            U.text(self, lbl, lx + 9, ly + math.floor((self.pillH - FH) / 2), "accent", UIFont.Small)
        else
            U.fill(self, lx, ly, pw, self.pillH, hover and "hover" or "well", "pill")
            U.border(self, lx, ly, pw, self.pillH, "border", "pill")
            U.text(self, lbl, lx + 9, ly + math.floor((self.pillH - FH) / 2), hover and "text" or "textMuted", UIFont.Small)
        end
        self.srcRects[#self.srcRects + 1] = rect
        lx = lx + pw + pillGapX
        placed = i
    end
    if placed < #srcs then
        local myY = self.legendY + (line - 1) * (self.pillH + self.pillGapY) + math.floor((self.pillH - FH) / 2)
        U.text(self, T("LegendMore", tostring(#srcs - placed), nil, nil, nil), lx, myY, "textMuted", UIFont.Small)
    end
    tip[#tip + 1] = T("LegendHint", nil, nil, nil, nil)
    self.srcTip = table.concat(tip, " <LINE> ")
end

function Tab:render()
    if not (C.data and self.zone) then return end
    local FH = U.fontH(UIFont.Small)
    local ix, iw = self.ix, self.iw
    local tm = getTextManager()

    self:drawHeader(ix, tm, FH)
    self:drawSpawnSettings(ix, tm, FH)
    self:drawComposition(tm, FH)

    -- 上下半分隔線與「車款與權重」說明行
    U.fill(self, ix, self.divY, iw, 1, { r = 1, g = 1, b = 1, a = 0.12 }, "rect")
    if not self.compact then
        local secTitle = T("ZoneVehiclesTitle", nil, nil, nil, nil)
        local stw = tm:MeasureStringX(UIFont.Small, secTitle)
        U.text(self, secTitle, ix, self.secY, "text", UIFont.Small)
        local noteX = ix + stw + 10
        local noteW = math.max(0, ix + iw - noteX)
        local fullNote = T("ZoneShareNote", nil, nil, nil, nil)
        local fitNote = U.fit(fullNote, noteW, UIFont.Small)
        U.text(self, fitNote, noteX, self.secY, "textMuted", UIFont.Small)
        self.noteRect = { x = noteX, y = self.secY, w = noteW, h = FH + 4 }
        self.noteTip = fitNote ~= fullNote and fullNote or nil
    else
        self.noteRect = nil
        self.noteTip = nil
    end

    -- 已選計數（右對齊於清除鈕左側，窄寬截斷避免蓋到表內搜尋框）
    local selText = T("SelectedCount", tostring(self.sel:count()), nil, nil, nil)
    U.textRight(self, U.fit(selText, self.selTextAvail or self.iw, UIFont.Small),
        self.selTextRight, self.selTextY, "textMuted", UIFont.Small)

    -- 表頭列（不排序、灰字；欄座標對齊表格內容寬度）
    local innerW = self.table:getWidth() - (self.table.vscroll and self.table.vscroll:isVisible() and 14 or 0)
    local c = self:tableCols(innerW)
    local hh = W.header(self, ix - 4, self.headerY, iw + 8, {
        { text = T("ZoneColVehicle", nil, nil, nil, nil), x = c.vehX, w = c.vehW, align = "left" },
        { text = T("ColSource", nil, nil, nil, nil), x = c.srcX, w = c.srcW, align = "left" },
        { text = T("ZoneColWeight", nil, nil, nil, nil), x = c.wtX, w = c.wtW, align = "right" },
        { text = T("ZoneColEffWeight", nil, nil, nil, nil), x = c.effX, w = c.effW, align = "right" },
        { text = T("ZoneColShare", nil, nil, nil, nil), x = c.shareX, w = c.shareW, align = "right" },
    })
    W.checkbox(self, ix - 4 + 12, self.headerY + math.floor((hh - 16) / 2), self.sel:state(self.shown or self.order))

    if #self.table.items == 0 then
        local msg = (self.vehQuery or "") ~= "" and T("ZoneNoMatch", nil, nil, nil, nil) or T("ZoneEmpty", nil, nil, nil, nil)
        U.text(self, U.fit(msg, iw - 16, UIFont.Small), ix + 8, self.table:getY() + 10, "textMuted", UIFont.Small)
    end
end

function Tab.drawZoneRow(list, y, item)
    local d = item.item
    local fh = U.fontH(UIFont.Small)
    if d.header then
        U.text(list, item.text, 10, y + math.floor((list.itemheight - fh) / 2) + 2, "textFaint", UIFont.Small)
        return y + list.itemheight
    end
    local sel = d.zone == list.tab.zone
    local w = W.rowBg(list, y, item, sel)
    local n = 0
    local eff = C.effective()
    if eff and eff[d.zone] then
        for _ in pairs(eff[d.zone].vehicles) do n = n + 1 end
    end
    local tm = getTextManager()
    local countText = T("ZoneModelCount", tostring(n), nil, nil, nil)
    local right = w - 12 - tm:MeasureStringX(UIFont.Small, countText)
    U.textRight(list, countText, w - 12, y + math.floor((list.itemheight - fh) / 2), "textMuted", UIFont.Small)
    -- 已修改：中性色徽章＋文字（設計文件 5.1 第 3 條），不用琥珀色塊
    if C.changedZones()[d.zone] then
        local bw = tm:MeasureStringX(UIFont.Small, T("Changed", nil, nil, nil, nil)) + 16
        right = right - 8 - bw
        W.badge(list, T("Changed", nil, nil, nil, nil), right, y + math.floor((list.itemheight - W.badgeH()) / 2), "textMuted", nil)
    end
    U.text(list, U.fit(U.zoneLabel(d.zone), math.max(0, right - 28), UIFont.Small),
        20, y + math.floor((list.itemheight - fh) / 2), sel and "accent" or "text", UIFont.Small)
    return y + list.itemheight
end

local function formatEffWeight(effVal, sm, vm)
    local base = U.num(effVal)
    if sm == 1 and vm == 1 then return base end
    if sm ~= 1 and vm == 1 then return T("ZoneEffSrcMult", base, "x" .. U.num(sm), nil, nil) end
    if sm == 1 and vm ~= 1 then return T("ZoneEffVehMult", base, "x" .. U.num(vm), nil, nil) end
    return T("ZoneEffBothMult", base, "x" .. U.num(sm * vm), nil, nil)
end

function Tab.drawVehicleRow(list, y, item)
    -- 同車輛清單：W.list 換掉了原版跳過畫面外列的 doDrawItem，自己跳
    if y + list:getYScroll() + list.itemheight <= 0 or y + list:getYScroll() >= list.height then return y + list.itemheight end
    local tab = list.tab
    local full = item.item.full
    local v = C.data.catalog[full]
    local fh = U.fontH(UIFont.Small)
    local tm = getTextManager()
    local on = tab.sel:has(full)
    local w = W.rowBg(list, y, item, on)
    local rh = list.itemheight
    local mid = y + math.floor((rh - fh) / 2)
    W.checkbox(list, 12, y + math.floor((rh - 16) / 2), on)

    local total, _, per = tab:zoneShares(tab.zone)
    local effVal = per[full]
    local c = tab:tableCols(w)

    -- 欄 1：車款／腳本名（新偵測 badge 接在車名後；極端 compact 時只畫單行車名）
    local nameY = tab.compactRow and mid or (y + 5)
    local newW = v.new and (tm:MeasureStringX(UIFont.Small, T("BadgeNew", nil, nil, nil, nil)) + 36) or 0
    local fitName = U.fit(v.display, math.max(0, c.vehW - (v.new and (newW + 6) or 0)), UIFont.Small)
    U.text(list, fitName, c.vehX, nameY, effVal and "text" or "textFaint", UIFont.Small)
    if v.new then
        local bx = c.vehX + tm:MeasureStringX(UIFont.Small, fitName) + 6
        if bx + 24 <= c.vehX + c.vehW then
            W.badge(list, T("BadgeNew", nil, nil, nil, nil), bx, nameY + math.floor((fh - W.badgeH()) / 2), "textMuted", "tag")
        end
    end
    if not tab.compactRow then
        U.text(list, U.fit(full, c.vehW, UIFont.Small), c.vehX, y + fh + 7, "textMuted", UIFont.Small)
    end

    -- 欄 2：來源
    U.text(list, U.fit(U.packName(v.source), c.srcW, UIFont.Small), c.srcX, mid, "textMuted", UIFont.Small)

    -- 欄 3：區域權重
    local weight = C.weightOf(tab.zone, full)
    U.textRight(list, U.fit(U.num(weight), c.wtW, UIFont.Small), c.wtX + c.wtW, mid,
        effVal and "text" or "textFaint", UIFont.Small)

    -- 欄 4：有效權重（不在生效清單時顯示「已移出／已停用」中性色 badge）
    if not effVal then
        local mark = C.isEnabled(full) and T("MarkRemoved", nil, nil, nil, nil) or T("MarkDisabled", nil, nil, nil, nil)
        local bw = tm:MeasureStringX(UIFont.Small, mark) + 16
        local bx = math.max(c.effX, c.effX + c.effW - bw)
        W.badge(list, mark, bx, y + math.floor((rh - W.badgeH()) / 2), "textMuted", nil)
    else
        local sm = C.multOf("sources", v.source)
        local vm = C.multOf("vehicles", full)
        local effStr = formatEffWeight(effVal, sm, vm)
        U.textRight(list, U.fit(effStr, c.effW, UIFont.Small), c.effX + c.effW, mid, "text", UIFont.Small)
    end

    -- 欄 5：占比（目前灰字 -> 草稿白字；沒變只顯示草稿白字；原版占比放列提示）
    local draftPct = effVal and total > 0 and effVal / total * 100 or 0
    local curPct = C.currentShare(tab.zone, full) * 100
    local draftStr, curStr = U.pct(draftPct), U.pct(curPct)
    local shareRight = c.shareX + c.shareW
    local draftFit = U.fit(draftStr, c.shareW, UIFont.Small)
    U.textRight(list, draftFit, shareRight, mid, "text", UIFont.Small)
    if curStr ~= draftStr then
        local draftW = tm:MeasureStringX(UIFont.Small, draftFit)
        local fromStr = T("ZoneShareFrom", curStr, nil, nil, nil)
        -- AngelCodeFont.getWidth(xadvance=false) 對尾端空白只加 charDef.width=0（AngelCodeFont.java:302-306），手動補間距
        local gapW = 5
        local fromAvail = c.shareW - draftW - gapW
        if fromAvail > 16 then
            U.textRight(list, U.fit(fromStr, fromAvail, UIFont.Small), shareRight - draftW - gapW, mid, "textMuted", UIFont.Small)
        end
    end

    -- 列尾箭頭：在「車輛」分頁開啟
    if not W.icon(list, "chevronRight", w - 26, y + math.floor((rh - 16) / 2), 16, "textMuted") then
        U.textRight(list, ">", w - 12, mid, "textMuted", UIFont.Small)
    end
    return y + rh
end
