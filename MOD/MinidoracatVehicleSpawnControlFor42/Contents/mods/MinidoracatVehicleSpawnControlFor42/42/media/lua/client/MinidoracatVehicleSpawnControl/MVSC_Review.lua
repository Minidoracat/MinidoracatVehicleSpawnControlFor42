-- 共用變更表（確認框與變更紀錄頁共用）與套用確認框（MVSC_Review）。
require "ISUI/ISPanel"
require "ISUI/ISScrollingListBox"
require "MinidoracatVehicleSpawnControl/MVSC_Widgets"

local M = MinidoracatVehicleSpawnControl
local C, U, W = M.Client, M.UI, M.W
local T = U.T
local PAD = W.PAD

MVSC_Review = ISPanel:derive("MVSC_Review")
local Review = MVSC_Review

-- ---------------------------------------------------------------- 共用變更表
-- 依 U.CHANGE_GROUPS 分組並建構可變列高的列資料。
-- opts = { compact = bool, showUndo = bool, moreCount = number|nil, emptyText = string|nil }
function Review.buildRows(changes, opts)
    opts = opts or {}
    local fh = U.fontH(UIFont.Small)
    local ch = W.ctrlH()
    local groupH = fh + 8
    local singleH = opts.showUndo and math.max(fh + 14, ch) or (fh + 12)
    local doubleH = math.max(fh * 2 + 12, singleH)
    local buckets = {}
    for _, e in ipairs(changes or {}) do
        local cell = U.changeCells(e)
        local g = cell.group
        buckets[g] = buckets[g] or {}
        buckets[g][#buckets[g] + 1] = { raw = e, cell = cell }
    end
    local rows, totalH = {}, 0
    for _, gid in ipairs(U.CHANGE_GROUPS) do
        local list = buckets[gid]
        if list and #list > 0 then
            local gTitle = T("GroupCount", T("ChangeGroup_" .. gid, nil, nil, nil, nil), tostring(#list), nil, nil)
            rows[#rows + 1] = { kind = "group", group = gid, label = gTitle, h = groupH }
            totalH = totalH + groupH
            for _, it in ipairs(list) do
                local cell = it.cell
                local twoLine = cell.sub ~= nil and cell.sub ~= "" and not opts.compact
                local rh = twoLine and doubleH or singleH
                local tip = cell.title
                if cell.sub and cell.sub ~= "" then tip = tip .. " <LINE> " .. cell.sub end
                tip = tip .. " <LINE> " .. cell.a .. " -> " .. cell.b
                rows[#rows + 1] = { kind = "item", raw = it.raw, cell = cell, h = rh, compact = opts.compact == true, tip = tip }
                totalH = totalH + rh
            end
        end
    end
    if opts.moreCount and opts.moreCount > 0 then
        local mh = fh + 12
        rows[#rows + 1] = { kind = "more", label = T("HistoryMore", tostring(opts.moreCount), nil, nil, nil), h = mh }
        totalH = totalH + mh
    elseif #rows == 0 and opts.emptyText and opts.emptyText ~= "" then
        local nh = fh + 12
        rows[#rows + 1] = { kind = "note", label = opts.emptyText, h = nh }
        totalH = totalH + nh
    end
    return rows, totalH
end

-- 依表格寬度、表頭字寬與列值量測各欄起點與寬度（零寫死像素）。
-- labels = { item = "...", before = "...", after = "..." }
function Review.layoutCols(tableW, rows, labels, showUndo)
    local tm = getTextManager()
    local sbW = 14
    local innerW = math.max(180, tableW - sbW)
    local undoLabel = showUndo and T("Undo", nil, nil, nil, nil) or nil
    local undoBtnW = showUndo and math.max(48, tm:MeasureStringX(UIFont.Small, undoLabel) + 18) or 0
    local undoColW = showUndo and (undoBtnW + 12) or 0

    local aNeed = math.max(64, tm:MeasureStringX(UIFont.Small, labels.before or "") + 14)
    local bNeed = math.max(64, tm:MeasureStringX(UIFont.Small, labels.after or "") + 14)
    local defW = tm:MeasureStringX(UIFont.Small, T("ValueDefault", nil, nil, nil, nil)) + 14
    local remW = tm:MeasureStringX(UIFont.Small, T("ValueRemoved", nil, nil, nil, nil)) + 14
    aNeed = math.max(aNeed, defW, remW)
    bNeed = math.max(bNeed, defW, remW)
    for _, r in ipairs(rows or {}) do
        if r.kind == "item" and r.cell then
            aNeed = math.max(aNeed, tm:MeasureStringX(UIFont.Small, r.cell.a) + 14)
            bNeed = math.max(bNeed, tm:MeasureStringX(UIFont.Small, r.cell.b) + 14)
        end
    end
    local maxValW = math.max(72, math.floor((innerW - undoColW - 28) * 0.24))
    local aW = math.min(aNeed, maxValW)
    local bW = math.min(bNeed, maxValW)
    local itemX = 12
    local itemW = math.max(80, innerW - itemX - aW - bW - undoColW - 20)
    local aX = itemX + itemW + 8
    local bX = aX + aW + 8
    return {
        itemX = itemX, itemW = itemW,
        aX = aX, aW = aW,
        bX = bX, bW = bW,
        showUndo = showUndo == true,
        undoLabel = undoLabel, undoBtnW = undoBtnW,
        labels = labels,
    }
end

function Review.drawHeader(el, x, y, w, cols)
    return W.header(el, x, y, w, {
        { text = cols.labels.item, x = cols.itemX, w = cols.itemW, align = "left" },
        { text = cols.labels.before, x = cols.aX, w = cols.aW, align = "left" },
        { text = cols.labels.after, x = cols.bX, w = cols.bW, align = "left" },
    })
end

function Review.fillList(list, rows, totalH, cols, target, onUndo)
    local keepY = list:getYScroll()
    list.mvscCols = cols
    list.mvscTarget = target
    list.mvscOnUndo = onUndo
    list:clear()
    for _, r in ipairs(rows) do
        local text = r.kind == "item" and r.cell.title or r.label
        local row = list:addItem(text, r, r.tip)
        row.height = r.h
    end
    list:setScrollHeight(totalH)
    local maxScroll = math.max(0, totalH - list.height)
    local clamped = math.max(-maxScroll, math.min(0, keepY))
    list:setYScroll(clamped)
end

function Review.drawChangeRow(list, y, item)
    local d = item.item
    local fh = U.fontH(UIFont.Small)
    local h = d.h or list.itemheight
    local sb = (list.vscroll and list.vscroll:isVisible()) and 14 or 0
    local w = list:getWidth() - sb
    if d.kind == "group" then
        U.fill(list, 0, y, w, h, { r = 1, g = 1, b = 1, a = 0.04 }, "rect")
        U.fill(list, 0, y + h - 1, w, 1, { r = 1, g = 1, b = 1, a = 0.08 }, "rect")
        U.text(list, U.fit(d.label, math.max(0, w - 24), UIFont.Small), 12, y + math.floor((h - fh) / 2), "textMuted", UIFont.Small)
        return y + h
    end
    if d.kind == "more" or d.kind == "note" then
        U.text(list, U.fit(d.label, math.max(0, w - 24), UIFont.Small), 12, y + math.floor((h - fh) / 2), "textMuted", UIFont.Small)
        return y + h
    end
    w = W.rowBg(list, y, item, false, h)
    U.fill(list, 4, y + h - 1, math.max(0, w - 8), 1, { r = 1, g = 1, b = 1, a = 0.05 }, "rect")
    local cols = list.mvscCols
    if not cols then return y + h end
    local cell = d.cell
    local midY = y + math.floor((h - fh) / 2)
    if cell.sub and cell.sub ~= "" and not d.compact then
        local topY = y + math.max(3, math.floor((h - fh * 2 - 2) / 2))
        U.text(list, U.fit(cell.title, cols.itemW, UIFont.Small), cols.itemX, topY, "text", UIFont.Small)
        U.text(list, U.fit(cell.sub, cols.itemW, UIFont.Small), cols.itemX, topY + fh + 2, "textMuted", UIFont.Small)
    else
        local label = (cell.sub and cell.sub ~= "") and (cell.title .. " (" .. cell.sub .. ")") or cell.title
        U.text(list, U.fit(label, cols.itemW, UIFont.Small), cols.itemX, midY, "text", UIFont.Small)
    end
    -- 目前／修改前用灰字，草稿／修改後用白字（設計裁定：非操作值不用琥珀色）
    U.text(list, U.fit(cell.a, cols.aW, UIFont.Small), cols.aX, midY, "textMuted", UIFont.Small)
    U.text(list, U.fit(cell.b, cols.bW, UIFont.Small), cols.bX, midY, "text", UIFont.Small)
    if cols.showUndo then
        local bw = cols.undoBtnW
        local bh = math.min(h - 6, math.max(22, fh + 6))
        local bx = w - 8 - bw
        local by = y + math.floor((h - bh) / 2)
        local usable = not C.applying and not C.loading
        local mx = list:getMouseX()
        local overBtn = usable and list.mouseoverselected == item.index and mx >= bx and mx < bx + bw
        if overBtn then U.fill(list, bx, by, bw, bh, "hover", nil) end
        U.border(list, bx, by, bw, bh, overBtn and "border" or { r = 1, g = 1, b = 1, a = usable and 0.22 or 0.10 }, nil)
        local tw = getTextManager():MeasureStringX(UIFont.Small, cols.undoLabel)
        U.text(list, cols.undoLabel, bx + math.floor((bw - tw) / 2), by + math.floor((bh - fh) / 2),
            usable and (overBtn and "text" or "textMuted") or "textFaint", UIFont.Small)
    end
    return y + h
end

function Review.onChangeListMouseDown(list, x, y)
    if list:isMouseOverScrollBar() then return false end
    local cols = list.mvscCols
    if not (cols and cols.showUndo and list.mvscOnUndo) then return true end
    if C.applying or C.loading then return true end
    local row = list:rowAt(x, y)
    local entry = row > 0 and list.items[row]
    if not (entry and entry.item and entry.item.kind == "item") then return true end
    local sb = (list.vscroll and list.vscroll:isVisible()) and 14 or 0
    local w = list:getWidth() - sb
    local bx = w - 8 - cols.undoBtnW
    if x >= bx - 4 and x <= w - 4 then
        list.mvscOnUndo(list.mvscTarget, entry.item.raw)
    end
    return true
end

-- ---------------------------------------------------------------- 確認框
local function hasRespawnOff(changes)
    for _, e in ipairs(changes or {}) do
        if e.k == "respawn" and e.p == "enabled" and e.b == false then return true end
    end
    return false
end

function Review:new(panel)
    local fh = U.fontH(UIFont.Small)
    local sw, sh = getCore():getScreenWidth(), getCore():getScreenHeight()
    local k = math.max(1, fh / 16)
    local w = math.min(sw - 60, math.floor(820 * k))
    local h = math.min(sh - 60, math.floor(640 * k))
    local o = ISPanel:new(math.floor((sw - w) / 2), math.floor((sh - h) / 2), w, h)
    setmetatable(o, self)
    self.__index = self
    o.panel = panel
    o.background = false
    o.moveWithMouse = true
    o.shownRev = C.data and C.data.revision or nil
    o.isStale = C.stale ~= nil
    o.hasRespawnOff = false
    o.warnings = {}
    return o
end

function Review:createChildren()
    local fh = U.fontH(UIFont.Small)
    local fm = U.fontH(UIFont.Medium)
    local ch = W.ctrlH()
    local titleH = math.max(32, fm + 12)
    self.titleH = titleH
    local cbs = math.min(titleH - 6, math.max(24, ch - 4))
    self.closeBtn = W.button(self, self.width - cbs - 8, math.floor((titleH - cbs) / 2), cbs, cbs, "", self, Review.onCancel, "ghost", "close")
    self.list = W.list(self, 16, titleH + 80, self.width - 32, 200, fh + 14, Review.drawChangeRow, nil, nil)
    self.list.onMouseDown = Review.onChangeListMouseDown
    self.backBtn = W.button(self, 16, self.height - 16 - ch, 120, ch, T("ReviewBack", nil, nil, nil, nil), self, Review.onCancel, "secondary", nil)
    self.applyBtn = W.button(self, self.width - 16 - 160, self.height - 16 - ch, 160, ch, "", self, Review.onApply, "primary", nil)
    self:refresh()
end

-- 組裝警告條目（過期覆寫、關閉補車）；每條 { title, body }
function Review:buildWarnings(changes)
    local out = {}
    self.isStale = C.stale ~= nil
    self.hasRespawnOff = hasRespawnOff(changes)
    if self.isStale then
        local srv = tostring(C.latest or (C.data and C.data.revision) or 0)
        local body = C.loading and T("Loading", nil, nil, nil, nil) or T("ReviewStaleWarnBody", nil, nil, nil, nil)
        out[#out + 1] = { title = T("ReviewStaleWarnTitle", srv, nil, nil, nil), body = body }
    end
    if self.hasRespawnOff then
        out[#out + 1] = { title = T("ReviewRespawnOffTitle", nil, nil, nil, nil), body = T("ReviewRespawnOffBody", nil, nil, nil, nil) }
    end
    self.warnings = out
end

function Review:calcLayout(compact)
    local fh = U.fontH(UIFont.Small)
    local ch = W.ctrlH()
    local pad = compact and 12 or 16
    local gap = compact and 6 or 8
    local iw = self.width - pad * 2
    local L = { pad = pad, gap = gap, iw = iw, compact = compact }
    local y = self.titleH + pad
    L.revY = y; y = y + fh + gap
    local scopeText = T("ReviewScopeNote", nil, nil, nil, nil)
    if compact then
        L.scopeLines = { scopeText }
        L.scopeFull = scopeText
        L.scopeY = y; y = y + fh + gap
    else
        L.scopeLines = U.wrap(scopeText, iw, UIFont.Small)
        L.scopeFull = scopeText
        L.scopeY = y; y = y + math.max(1, #L.scopeLines) * (fh + 2) + gap
    end
    L.warnItems = {}
    if #self.warnings > 0 then
        local wx = pad
        local wy = y
        local textW = math.max(60, iw - 36)
        local innerY = wy + (compact and 6 or 8)
        local tipParts = {}
        for i, witem in ipairs(self.warnings) do
            if i > 1 then innerY = innerY + (compact and 4 or 6) end
            tipParts[#tipParts + 1] = witem.title .. " <LINE> " .. witem.body
            if compact then
                local combined = witem.title .. " " .. witem.body
                L.warnItems[#L.warnItems + 1] = { y = innerY, lines = { combined }, bodyLines = {} }
                innerY = innerY + fh + 2
            else
                local tl = U.wrap(witem.title, textW, UIFont.Small)
                local bl = U.wrap(witem.body, textW, UIFont.Small)
                L.warnItems[#L.warnItems + 1] = { y = innerY, lines = tl, bodyLines = bl }
                innerY = innerY + (#tl + #bl) * (fh + 2)
            end
        end
        local wh = (innerY - wy) + (compact and 6 or 8)
        L.warnBox = { x = wx, y = wy, w = iw, h = wh, tip = table.concat(tipParts, " <LINE> ") }
        y = wy + wh + gap
    end
    L.hdrY = y
    local hdrH = W.headerH()
    L.listY = y + hdrH
    local btnY = self.height - pad - ch
    L.btnY = btnY
    L.multText = T("ReviewMultNote", nil, nil, nil, nil)
    local multY = btnY - gap - fh
    L.multY = multY
    L.listH = multY - gap - L.listY
    -- 高度極端吃緊（例 720p 字級 5＋雙警告）時隱藏倍率註，優先保證表格至少留 2 列
    local minListH = (fh + 12) * 2
    if compact and L.listH < minListH then
        L.hideMult = true
        L.listH = btnY - gap - L.listY
    end
    return L
end

function Review:refresh()
    if not C.data then return end
    local changes = C.changes()
    self.changeCount = #changes
    if self.changeCount == 0 then
        self:onCancel()
        return
    end
    self:buildWarnings(changes)
    local fh = U.fontH(UIFont.Small)
    local minListH = (fh + 14) * 2
    local L = self:calcLayout(false)
    if L.listH < minListH then L = self:calcLayout(true) end
    self.L = L
    self.compact = L.compact

    local listX, listW, listH = L.pad, L.iw, math.max(fh + 12, L.listH)
    self.list:setX(listX)
    self.list:setWidth(listW)
    W.placeList(self.list, L.listY, listH)

    local rows, totalH = Review.buildRows(changes, { compact = L.compact, showUndo = true })
    self.cols = Review.layoutCols(listW, rows, {
        item = T("ColChangeItem", nil, nil, nil, nil),
        before = T("ColCurrent", nil, nil, nil, nil),
        after = T("ColDraft", nil, nil, nil, nil),
    }, true)
    Review.fillList(self.list, rows, totalH, self.cols, self, Review.onUndo)
    self:syncButtons()
    self._layoutKey = tostring(self.isStale) .. ":" .. tostring(self.hasRespawnOff) .. ":" .. tostring(C.loading ~= nil) .. ":" .. tostring(self.changeCount)
end

function Review:syncButtons()
    local L = self.L
    if not L then return end
    local tm = getTextManager()
    local n = self.changeCount or 0
    local isStale = C.stale ~= nil
    local backTitle = T("ReviewBack", nil, nil, nil, nil)
    local applyTitle = isStale and T("ReviewOverwriteBtn", nil, nil, nil, nil) or T("ReviewApplyBtn", tostring(n), nil, nil, nil)
    local backW = math.max(100, tm:MeasureStringX(UIFont.Small, backTitle) + 32)
    local applyW = math.max(120, tm:MeasureStringX(UIFont.Small, applyTitle) + 32)
    local avail = L.iw - PAD
    if backW + applyW > avail then
        local ratio = avail / (backW + applyW)
        backW = math.max(70, math.floor(backW * ratio))
        applyW = math.max(80, avail - backW)
    end
    local ax = self.width - L.pad - applyW
    local bx = ax - PAD - backW
    self.applyBtn:setTitle(applyTitle)
    self.applyBtn.style = isStale and "danger" or "primary"
    self.applyBtn:setX(ax)
    self.applyBtn:setY(L.btnY)
    self.applyBtn:setWidth(applyW)
    self.backBtn:setTitle(backTitle)
    self.backBtn:setX(bx)
    self.backBtn:setY(L.btnY)
    self.backBtn:setWidth(backW)

    local busy = C.applying == true
    local loading = C.loading ~= nil
    self.applyBtn:setUsable(n > 0 and C.data ~= nil and not busy and not loading)
    self.backBtn:setUsable(not busy)
    self.closeBtn:setUsable(not busy)
end

-- 逐項撤銷：撤銷到 0 項自動關框
function Review:onUndo(e)
    if C.applying or C.loading then return end
    if not e then return end
    C.revert(e)
    if #C.changes() == 0 then
        self:onCancel()
    else
        self:refresh()
    end
end

-- 套用鈕送出每幀畫出的伺服器修訂 shownRev；走 panel:onApply(shownRev)
function Review:onApply()
    if C.applying or C.loading or #C.changes() == 0 then return end
    if self.panel and self.panel.review == self then self.panel:onApply(self.shownRev) end
end

function Review:onCancel()
    if self.mvscTip then W.tip(self, nil) end
    self:removeFromUIManager()
    if self.panel and self.panel.review == self then self.panel.review = nil end
end

-- 伺服器回 stale：留在框內、重新載入快照（保留編輯）並更新警告
function Review:onStaleRejected()
    self:refresh()
    if not (self.panel and self.panel.review == self) then return end
    if C.data and C.latest and C.data.revision ~= C.latest then
        C.request()
        if self.panel and self.panel.review == self then self:refresh() end
    end
end

function Review:prerender()
    local rev = C.data and C.data.revision or nil
    -- 修訂換了就取消按住中的套用鈕：按下時看的是舊修訂，放開不能直接對新修訂送出（等於沒確認就覆寫）
    if rev ~= self.shownRev then self.applyBtn.pressed = false end
    self.shownRev = rev
    local n = #C.changes()
    if n == 0 and not C.applying then
        self:onCancel()
        return
    end
    local key = tostring(C.stale ~= nil) .. ":" .. tostring(hasRespawnOff(C.changes())) .. ":" .. tostring(C.loading ~= nil) .. ":" .. tostring(n)
    if key ~= self._layoutKey then
        self:refresh()
        if not (self.panel and self.panel.review == self) then return end
    else
        self:syncButtons()
    end
    -- 外框同 W.dialog（不透明深底＋細邊框）
    U.fill(self, 0, 0, self.width, self.height, { r = 0.09, g = 0.09, b = 0.10, a = 0.98 }, nil)
    U.border(self, 0, 0, self.width, self.height, { r = 1, g = 1, b = 1, a = 0.14 }, nil)
    -- 標題列
    U.fill(self, 1, 1, self.width - 2, self.titleH - 1, { r = 1, g = 1, b = 1, a = 0.06 }, "roundTop")
    U.fill(self, 1, self.titleH, self.width - 2, 1, { r = 1, g = 1, b = 1, a = 0.10 }, "rect")
    local fm = U.fontH(UIFont.Medium)
    local title = T("ReviewTitle", tostring(n), nil, nil, nil)
    U.text(self, U.fit(title, self.width - 64, UIFont.Medium), 16, math.floor((self.titleH - fm) / 2), "text", UIFont.Medium)
end

function Review:render()
    local L = self.L
    if not L then return end
    local fh = U.fontH(UIFont.Small)
    local mx, my = self:getMouseX(), self:getMouseY()
    local overSelf = self:isMouseOver()
    local tip = nil

    -- 1. 修訂行
    local draftRev = tostring(C.draftBase or (C.data and C.data.revision) or 0)
    local srvRev = tostring(self.shownRev or 0)
    local revText = T("ReviewRevLine", draftRev, srvRev, nil, nil)
    local revFit = U.fit(revText, L.iw, UIFont.Small)
    U.text(self, revFit, L.pad, L.revY, "textMuted", UIFont.Small)
    if overSelf and revFit ~= revText and my >= L.revY and my < L.revY + fh then tip = revText end

    -- 2. 說明行
    local sy = L.scopeY
    for _, line in ipairs(L.scopeLines) do
        local fit = L.compact and U.fit(line, L.iw, UIFont.Small) or line
        U.text(self, fit, L.pad, sy, "text", UIFont.Small)
        if overSelf and fit ~= line and my >= sy and my < sy + fh + 2 then tip = L.scopeFull end
        sy = sy + fh + 2
    end

    -- 3. 警告框（中性框＋warning 圖示，純說明無勾選框）
    if L.warnBox then
        local wb = L.warnBox
        U.fill(self, wb.x, wb.y, wb.w, wb.h, "well", nil)
        U.border(self, wb.x, wb.y, wb.w, wb.h, "border", nil)
        local ix, iy = wb.x + 10, wb.y + (L.compact and 6 or 8)
        if not W.icon(self, "warning", ix, iy + math.floor((fh - 16) / 2), 16, "text") then
            U.text(self, "!", ix + 5, iy, "text", UIFont.Small)
        end
        local tx = wb.x + 32
        local tw = wb.w - 40
        for _, wi in ipairs(L.warnItems) do
            local ly = wi.y
            for _, ln in ipairs(wi.lines) do
                U.text(self, L.compact and U.fit(ln, tw, UIFont.Small) or ln, tx, ly, "text", UIFont.Small)
                ly = ly + fh + 2
            end
            for _, ln in ipairs(wi.bodyLines) do
                U.text(self, ln, tx, ly, "textMuted", UIFont.Small)
                ly = ly + fh + 2
            end
        end
        if overSelf and L.compact and mx >= wb.x and mx < wb.x + wb.w and my >= wb.y and my < wb.y + wb.h then
            tip = wb.tip
        end
    end

    -- 4. 共用變更表表頭與外框
    if self.cols then
        Review.drawHeader(self, L.pad, L.hdrY, L.iw, self.cols)
        U.border(self, L.pad, L.hdrY, L.iw, (L.listY - L.hdrY) + self.list.height, { r = 1, g = 1, b = 1, a = 0.12 }, "rect")
    end

    -- 5. 倍率註
    if not L.hideMult then
        local mFit = U.fit(L.multText, L.iw, UIFont.Small)
        U.text(self, mFit, L.pad, L.multY, "textMuted", UIFont.Small)
        if overSelf and mFit ~= L.multText and my >= L.multY and my < L.multY + fh then tip = L.multText end
    end

    if tip or self.mvscTip then W.tip(self, tip) end
end
