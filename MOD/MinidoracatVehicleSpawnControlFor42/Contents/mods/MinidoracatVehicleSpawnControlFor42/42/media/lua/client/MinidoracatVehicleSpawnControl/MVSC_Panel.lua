-- 「車輛生成控制」主視窗：自繪外殼（MVSC_Window）＋分頁列＋五個視圖＋底部狀態列。
require "ISUI/ISPanel"
require "ISUI/ISScrollingListBox"
require "MinidoracatVehicleSpawnControl/MVSC_Widgets"
require "MinidoracatVehicleSpawnControl/MVSC_Review"
require "MinidoracatVehicleSpawnControl/MVSC_VehicleTab"
require "MinidoracatVehicleSpawnControl/MVSC_ZoneTab"
require "MinidoracatVehicleSpawnControl/MVSC_RespawnTab"

local M = MinidoracatVehicleSpawnControl
local C, U, W = M.Client, M.UI, M.W
local Review = MVSC_Review
local T = U.T
local PAD = W.PAD
local IN = 12
local CONFIG_FOLDER = "Zomboid/" .. M.STORAGE_ROOT .. "MinidoracatVehicleSpawnControl/"
local LEGACY_FOLDER = "Zomboid/Lua/MinidoracatVehicleSpawnControl/"

-- config.json 目前有什麼問題（一句話，沒問題回 nil）：開服後還沒有設定生效、讀不到、改壞了被拒收
local function configProblem(st)
    if st.fallback then return T("ConfigFallback", nil, nil, nil, nil) end
    if st.unreadable then return T("FileUnreadable", "config.json", nil, nil, nil) end
    if st.ok == false then return T("SyncFailed", nil, nil, nil, nil) end
    return nil
end

-- 第一條錯誤；JSON 與數值錯誤只寫行號或欄位，補上檔名
local function firstError(st)
    local e = (st.errors or {})[1]
    if not e then return nil end
    e = string.sub(e, 1, 200) -- 可能帶著設定檔裡的長名稱，底部列每幀都要量寬
    return string.find(e, ".json", 1, true) and e or "config.json: " .. e
end

-- ---------------------------------------------------------------- 設定檔同步
MVSC_SyncView = ISPanel:derive("MVSC_SyncView")
local Sync = MVSC_SyncView

local SYNC_CARDS = {
    { file = "catalog.json", title = "SyncCardCatalogTitle", desc = "SyncCardCatalogDesc" },
    { file = "config.json", title = "SyncCardConfigTitle", desc = "SyncCardConfigDesc" },
    { file = "status.json", title = "SyncCardStatusTitle", desc = "SyncCardStatusDesc" },
}
local SYNC_FILTERS = {
    { id = "all", key = "SyncFilterAll" },
    { id = "error", key = "SyncFilterError" },
    { id = "warning", key = "SyncFilterWarning" },
    { id = "new", key = "SyncFilterNew" },
}

function Sync:new(x, y, w, h)
    local o = ISPanel:new(x, y, w, h)
    setmetatable(o, self)
    self.__index = self
    o.background = false
    o.filter = "all"
    o.counts = { all = 0, error = 0, warning = 0, new = 0 }
    return o
end

-- 左卡由上往下累加並依高度自動切換 compact（compact 時三張說明卡改單行、說明進 W.tip）
function Sync:calcLeftLayout(compact, leftW)
    local fh = U.fontH(UIFont.Small)
    local fm = U.fontH(UIFont.Medium)
    local ch = W.ctrlH()
    local tm = getTextManager()
    local pad = compact and 8 or IN
    local gap = compact and 4 or 8
    local cardGap = compact and 3 or 6
    local iw = leftW - pad * 2
    local L = { compact = compact, pad = pad, iw = iw, leftW = leftW, cards = {} }

    local y = pad
    local reloadText = T("SyncReload", nil, nil, nil, nil)
    local reloadW = math.min(math.floor(iw * 0.48), math.max(100, tm:MeasureStringX(UIFont.Small, reloadText) + 38))
    L.reloadX = leftW - pad - reloadW
    L.reloadY = y
    L.reloadW = reloadW
    L.headY = y
    y = y + math.max(fm, ch) + (compact and 3 or 4)
    L.detailY = y
    y = y + fh + gap

    if not compact then
        L.extHeadY = y
        y = y + fh + 4
    end
    local cardH = compact and (fh + 10) or (fh * 2 + 16)
    for i, c in ipairs(SYNC_CARDS) do
        L.cards[i] = { x = pad, y = y, w = iw, h = cardH, file = c.file, titleKey = c.title, descKey = c.desc }
        y = y + cardH + (i < #SYNC_CARDS and cardGap or gap)
    end

    local folderLbl = T("SyncFolderLabel", nil, nil, nil, nil)
    if compact then
        local lw = math.min(math.floor(iw * 0.32), tm:MeasureStringX(UIFont.Small, folderLbl) + 8)
        L.folderLabelY = y + math.floor((ch - fh) / 2)
        L.folderLabelW = lw
        L.folderBox = { x = pad + lw + 6, y = y, w = math.max(80, iw - lw - 6), h = ch }
        y = y + ch + gap
    else
        L.folderLabelY = y
        L.folderLabelW = iw
        y = y + fh + 4
        L.folderBox = { x = pad, y = y, w = iw, h = ch }
        y = y + ch + gap
    end

    local pauseText = T("SyncPauseEmptyNote", nil, nil, nil, nil)
    L.pauseFull = pauseText
    L.pauseY = y
    if compact then
        L.pauseLines = { pauseText }
        y = y + fh + gap
    else
        local wrapped = U.wrap(pauseText, math.max(60, iw - 24), UIFont.Small)
        if #wrapped > 2 then wrapped = { wrapped[1], wrapped[2] } end
        L.pauseLines = #wrapped > 0 and wrapped or { pauseText }
        y = y + #L.pauseLines * (fh + 2) + gap
    end

    if not compact then
        L.newHeadY = y
        y = y + fh + 4
    end
    local polLbl = T("NewPolicy", nil, nil, nil, nil)
    local keepTxt = T("NewKeep", nil, nil, nil, nil)
    local disTxt = T("NewDisable", nil, nil, nil, nil)
    local maxOptW = math.max(tm:MeasureStringX(UIFont.Small, keepTxt), tm:MeasureStringX(UIFont.Small, disTxt))
    local lblW = tm:MeasureStringX(UIFont.Small, polLbl)
    L.policyLabelFull = polLbl
    L.menuW = math.min(iw, math.max(180, maxOptW + 48))
    if lblW + 12 + maxOptW + 48 <= iw then
        local ddW = maxOptW + 48
        L.policyLabelY = y + math.floor((ch - fh) / 2)
        L.policyLabelW = iw - ddW - 10
        L.ddX, L.ddY, L.ddW = leftW - pad - ddW, y, ddW
        y = y + ch + (compact and 3 or 6)
    elseif not compact then
        L.policyLabelY = y
        L.policyLabelW = iw
        y = y + fh + 4
        L.ddX, L.ddY, L.ddW = pad, y, iw
        y = y + ch + 6
    else
        local lw = math.min(lblW, math.floor(iw * 0.42))
        local ddW = math.max(100, iw - lw - 8)
        L.policyLabelY = y + math.floor((ch - fh) / 2)
        L.policyLabelW = lw
        L.ddX, L.ddY, L.ddW = leftW - pad - ddW, y, ddW
        y = y + ch + 3
    end

    L.policyNoteFull = T("SyncNewPolicyNote", nil, nil, nil, nil)
    L.policyNoteY = y
    L.totalH = y + fh + pad
    -- 極端窄高（例 720p 字級 5）：把政策底註收進下拉選單 tooltip，避免超出卡片底緣
    if compact and L.totalH > self.height then
        L.hidePolicyNote = true
        L.totalH = y + pad
    end
    return L
end

function Sync:createChildren()
    local fh = U.fontH(UIFont.Small)
    local ch = W.ctrlH()
    local leftW = math.floor((self.width - PAD) * 0.44)
    local rightX = leftW + PAD
    local rightW = self.width - rightX
    local L = self:calcLeftLayout(false, leftW)
    if L.totalH > self.height then L = self:calcLeftLayout(true, leftW) end
    self.L = L
    self.compact = L.compact

    local rPad = L.compact and 8 or IN
    local R = { x = rightX, w = rightW, pad = rPad, iw = rightW - rPad * 2 }
    R.headY = rPad
    R.chipY = rPad + fh + 8
    R.listY = R.chipY + ch + 8
    R.footY = self.height - rPad - fh
    R.listH = math.max((fh + 12) * 2, R.footY - R.listY - 6)
    self.R = R

    self.reloadBtn = W.button(self, L.reloadX, L.reloadY, L.reloadW, ch, T("SyncReload", nil, nil, nil, nil),
        self, Sync.onReload, "secondary", "reload")
    self.policyDd = W.dropdown(self, L.ddX, L.ddY, L.ddW, ch, {
        items = {
            { T("NewKeep", nil, nil, nil, nil), "keep" },
            { T("NewDisable", nil, nil, nil, nil), "disable" },
        },
        get = function() return C.draft and C.draft.newVehicles or "keep" end,
        target = self,
        onChange = Sync.onPolicyChange,
        menuWidth = L.menuW,
        hint = L.hidePolicyNote and L.policyNoteFull or nil,
    })

    self.filterBtns = {}
    for i, f in ipairs(SYNC_FILTERS) do
        local b = W.button(self, rightX + rPad, R.chipY, 80, ch, T(f.key, "0", nil, nil, nil), self, Sync.onFilter, "chip", nil)
        b.filterId = f.id
        b.filterKey = f.key
        b.active = f.id == self.filter
        self.filterBtns[i] = b
    end

    local rowH = math.max(fh + 14, 28)
    self.lines = W.list(self, rightX + rPad - 4, R.listY, R.iw + 8, R.listH, rowH, Sync.drawLine, nil, nil)
    self.lines.syncView = self
    self.lines.onMouseDown = Sync.onLineMouseDown
    self.lines.onMouseDoubleClick = Sync.onLineDoubleClick
    self:syncChips()
    self:refresh()
end

function Sync:syncChips()
    local R = self.R
    if not R then return end
    local tm = getTextManager()
    local gap = 6
    local widths, total = {}, 0
    for i, b in ipairs(self.filterBtns) do
        local cnt = self.counts[b.filterId] or 0
        local title = T(b.filterKey, tostring(cnt), nil, nil, nil)
        b:setTitle(title)
        b.active = b.filterId == self.filter
        local bw = math.max(56, tm:MeasureStringX(UIFont.Small, title) + 22)
        widths[i] = bw
        total = total + bw + (i > 1 and gap or 0)
    end
    local scale = total > R.iw and (R.iw - gap * (#self.filterBtns - 1)) / math.max(1, total - gap * (#self.filterBtns - 1)) or 1
    local x = R.x + R.pad
    for i, b in ipairs(self.filterBtns) do
        local bw = math.max(40, math.floor(widths[i] * scale))
        b:setX(x)
        b:setWidth(bw)
        x = x + bw + gap
    end
end

function Sync:rebuildLines()
    if not C.data then return end
    local st = C.data.status or {}
    local errs = {}
    if st.unreadable then errs[1] = T("FileUnreadable", "config.json", nil, nil, nil) end
    for _, e in ipairs(st.errors or {}) do errs[#errs + 1] = e end
    local warns = st.warnings or {}
    local news = st.newVehicles or {}
    self.counts = { all = #errs + #warns + #news, error = #errs, warning = #warns, new = #news }
    self:syncChips()

    local f = self.filter
    self.lines:clear()
    if f == "all" or f == "error" then
        for _, e in ipairs(errs) do
            self.lines:addItem(e, { kind = "error" }, e)
        end
    end
    if f == "all" or f == "warning" then
        for _, w in ipairs(warns) do
            -- 設定檔不見後建了預設：伺服器寫的是英文，這裡換成玩家語言並用警告色
            local rebuilt = st.rebuilt and w == st.rebuilt.text
            if rebuilt then
                w = st.rebuilt.restore and T("SyncRebuiltRestore", tostring(st.rebuilt.restore), nil, nil, nil)
                    or T("SyncRebuilt", nil, nil, nil, nil)
            end
            self.lines:addItem(w, { kind = "warning", token = rebuilt and "warning" or nil }, w)
        end
    end
    if f == "all" or f == "new" then
        for _, s in ipairs(news) do
            local v = C.data.catalog[s]
            local name = v and v.display or s
            self.lines:addItem(s, { kind = "new", full = s, name = name }, name .. " <LINE> " .. s)
        end
    end
end

function Sync:refresh()
    if not C.data then return end
    self:rebuildLines()
end

function Sync:onFilter(button)
    if button and button.filterId and button.filterId ~= self.filter then
        self.filter = button.filterId
        self:rebuildLines()
    end
end

function Sync:onPolicyChange(value)
    if C.draft then C.setNewVehicles(value) end
end

function Sync:onReload()
    if not (C.applying or C.loading) then C.request() end
end

function Sync:openVehicle(full)
    local p = self.panel or MVSC_Panel.instance
    if p and full then p:showVehicle(full) end
end

function Sync:prerender()
    self.reloadBtn:setUsable(not (C.applying or C.loading))
    W.card(self, 0, 0, self.L.leftW, self.height)
    W.card(self, self.R.x, 0, self.R.w, self.height)
end

function Sync:render()
    if not C.data then return end
    local L, R = self.L, self.R
    local fh = U.fontH(UIFont.Small)
    local fm = U.fontH(UIFont.Medium)
    local tm = getTextManager()
    local st = C.data.status or {}
    local failed = st.ok == false
    local mx, my = self:getMouseX(), self:getMouseY()
    local overSelf = self:isMouseOver()
    local tip = nil

    -- 左卡：狀態標題與目前修訂行
    local x = L.pad
    local headText, headToken, headIcon = configProblem(st), "errorText", "close"
    if not headText then
        headText = T(st.rebuilt and "SyncRebuilt" or "SyncOk", nil, nil, nil, nil)
        headToken, headIcon = st.rebuilt and "warning" or "text", st.rebuilt and "warning" or "clipboardCheck"
    end
    if W.icon(self, headIcon, x, L.headY + math.floor((math.max(fm, W.ctrlH()) - 20) / 2), 20, headToken) then
        x = x + 26
    end
    local headMaxW = math.max(40, L.reloadX - x - 8)
    local headFit = U.fit(headText, headMaxW, UIFont.Medium)
    U.text(self, headFit, x, L.headY + math.floor((math.max(fm, W.ctrlH()) - fm) / 2), headToken, UIFont.Medium)
    if overSelf and headFit ~= headText and mx >= L.pad and mx < L.reloadX and my >= L.headY and my < L.headY + math.max(fm, W.ctrlH()) then
        tip = headText
    end

    local src, at = st.source, st.checkedAt
    if not failed then src, at = C.revisionOrigin() end
    local detailText = st.fallback and firstError(st)
        or T("SyncCurrentRev", tostring(st.revision or C.data.revision), U.sourceLabel(src), U.ago(at), nil)
    local detailFit = U.fit(detailText, L.iw, UIFont.Small)
    U.text(self, detailFit, L.pad, L.detailY, "textMuted", UIFont.Small)
    if overSelf and detailFit ~= detailText and mx >= L.pad and mx < L.leftW - L.pad and my >= L.detailY and my < L.detailY + fh then
        tip = detailText
    end

    -- 三張說明卡（catalog.json／config.json／status.json）
    if L.extHeadY then
        U.text(self, U.fit(T("SyncExternalHead", nil, nil, nil, nil), L.iw, UIFont.Small), L.pad, L.extHeadY, "textMuted", UIFont.Small)
    end
    for _, c in ipairs(L.cards) do
        W.card(self, c.x, c.y, c.w, c.h)
        local title = T(c.titleKey, nil, nil, nil, nil)
        local desc = T(c.descKey, nil, nil, nil, nil)
        local fw = tm:MeasureStringX(UIFont.Small, c.file)
        local availTitle = math.max(40, c.w - 20 - fw - 10)
        local tFit = U.fit(title, availTitle, UIFont.Small)
        if L.compact then
            local ty = c.y + math.floor((c.h - fh) / 2)
            U.text(self, tFit, c.x + 10, ty, "text", UIFont.Small)
            U.textRight(self, c.file, c.x + c.w - 10, ty, "textMuted", UIFont.Small)
            if overSelf and mx >= c.x and mx < c.x + c.w and my >= c.y and my < c.y + c.h then
                tip = title .. " (" .. c.file .. ") <LINE> " .. desc
            end
        else
            U.text(self, tFit, c.x + 10, c.y + 7, "text", UIFont.Small)
            U.textRight(self, c.file, c.x + c.w - 10, c.y + 7, "text", UIFont.Small)
            local dFit = U.fit(desc, c.w - 20, UIFont.Small)
            U.text(self, dFit, c.x + 10, c.y + 7 + fh + 3, "textMuted", UIFont.Small)
            if overSelf and (tFit ~= title or dFit ~= desc) and mx >= c.x and mx < c.x + c.w and my >= c.y and my < c.y + c.h then
                tip = title .. " (" .. c.file .. ") <LINE> " .. desc
            end
        end
    end

    -- 資料夾路徑框（唯讀文字）
    local fb = L.folderBox
    U.text(self, U.fit(T("SyncFolderLabel", nil, nil, nil, nil), L.folderLabelW, UIFont.Small), L.pad, L.folderLabelY, "textMuted", UIFont.Small)
    U.fill(self, fb.x, fb.y, fb.w, fb.h, "well", nil)
    U.border(self, fb.x, fb.y, fb.w, fb.h, "border", nil)
    local pathFit = U.fit(CONFIG_FOLDER, math.max(20, fb.w - 16), UIFont.Small)
    U.text(self, pathFit, fb.x + 8, fb.y + math.floor((fb.h - fh) / 2), "text", UIFont.Small)
    if overSelf and pathFit ~= CONFIG_FOLDER and mx >= fb.x and mx < fb.x + fb.w and my >= fb.y and my < fb.y + fb.h then
        tip = CONFIG_FOLDER
    end

    -- PauseEmpty 提示行
    local px = L.pad
    if W.icon(self, "pause", px, L.pauseY + math.floor((fh - 16) / 2), 16, "textMuted") then px = px + 22 end
    local pw = L.leftW - L.pad - px
    local py = L.pauseY
    for _, ln in ipairs(L.pauseLines) do
        local fit = U.fit(ln, pw, UIFont.Small)
        U.text(self, fit, px, py, "textMuted", UIFont.Small)
        py = py + fh + 2
    end
    if overSelf and (L.compact or #L.pauseLines >= 2) and mx >= L.pad and mx < L.leftW - L.pad and my >= L.pauseY and my < py then
        if L.compact or tm:MeasureStringX(UIFont.Small, L.pauseFull) > pw * 2 then tip = L.pauseFull end
    end

    -- 新安裝 MOD 的車政策
    if L.newHeadY then
        U.text(self, U.fit(T("SyncNewVehiclesHead", nil, nil, nil, nil), L.iw, UIFont.Small), L.pad, L.newHeadY, "textMuted", UIFont.Small)
    end
    local polFit = U.fit(L.policyLabelFull, L.policyLabelW, UIFont.Small)
    U.text(self, polFit, L.pad, L.policyLabelY, "text", UIFont.Small)
    if overSelf and polFit ~= L.policyLabelFull and mx >= L.pad and mx < L.pad + L.policyLabelW and my >= L.policyLabelY and my < L.policyLabelY + fh then
        tip = L.policyLabelFull
    end
    if not L.hidePolicyNote then
        local pnFit = U.fit(L.policyNoteFull, L.iw, UIFont.Small)
        U.text(self, pnFit, L.pad, L.policyNoteY, "textMuted", UIFont.Small)
        if overSelf and pnFit ~= L.policyNoteFull and mx >= L.pad and mx < L.leftW - L.pad and my >= L.policyNoteY and my < L.policyNoteY + fh then
            tip = L.policyNoteFull
        end
    end

    -- 右卡：檢查結果標題、清單外框、空訊息與底註
    U.text(self, U.fit(T("SyncCheckResults", nil, nil, nil, nil), R.iw, UIFont.Small), R.x + R.pad, R.headY, "text", UIFont.Small)
    U.border(self, R.x + R.pad - 4, R.listY, R.iw + 8, R.listH, { r = 1, g = 1, b = 1, a = 0.08 }, "rect")
    if #self.lines.items == 0 then
        local emptyKey = self.counts.all == 0 and "SyncNothing" or "SyncFilterEmpty"
        U.text(self, U.fit(T(emptyKey, nil, nil, nil, nil), R.iw - 12, UIFont.Small), R.x + R.pad + 6, R.listY + 8, "textFaint", UIFont.Small)
    end
    local footText = T("SyncFooterNote", nil, nil, nil, nil)
    local footFit = U.fit(footText, R.iw, UIFont.Small)
    U.text(self, footFit, R.x + R.pad, R.footY, "textMuted", UIFont.Small)
    if overSelf and footFit ~= footText and mx >= R.x + R.pad and mx < R.x + R.w - R.pad and my >= R.footY and my < R.footY + fh then
        tip = footText
    end

    if tip or self.mvscTip then W.tip(self, tip) end
end

local function syncOpenMetrics()
    local text = T("SyncOpenInVehicles", nil, nil, nil, nil)
    local tw = getTextManager():MeasureStringX(UIFont.Small, text)
    return text, tw, tw + 18
end

function Sync.drawLine(list, y, item)
    local d = item.item
    local w = W.rowBg(list, y, item, false)
    local fh = U.fontH(UIFont.Small)
    local h = list.itemheight
    local mid = y + math.floor((h - W.badgeH()) / 2)
    local ty = y + math.floor((h - fh) / 2)
    local token = d.kind == "error" and "errorText" or d.token or "textMuted"
    local icon = d.kind == "warning" and "warning" or (d.kind == "new" and "tag" or nil)
    local label = d.kind == "error" and T("LineError", nil, nil, nil, nil)
        or (d.kind == "warning" and T("LineWarning", nil, nil, nil, nil) or T("BadgeNew", nil, nil, nil, nil))
    local bw = W.badge(list, label, 10, mid, token, icon)
    local tx = 18 + bw
    if d.kind == "new" then
        local openTxt, openTw, openW = syncOpenMetrics()
        local openX = w - 10 - openW
        local mx = list:getMouseX()
        local overOpen = list.mouseoverselected == item.index and mx >= openX - 4 and mx <= w - 4
        local openToken = overOpen and "text" or "textMuted"
        U.text(list, openTxt, openX, ty, openToken, UIFont.Small)
        local ix = openX + openTw + 4
        if not W.icon(list, "chevronRight", ix, y + math.floor((h - 12) / 2), 12, openToken) then
            U.text(list, ">", ix + 2, ty, openToken, UIFont.Small)
        end
        local avail = math.max(20, openX - tx - 10)
        local tm = getTextManager()
        local nw = tm:MeasureStringX(UIFont.Small, d.name)
        if nw + 12 + 60 <= avail then
            U.text(list, d.name, tx, ty, "text", UIFont.Small)
            U.text(list, U.fit(d.full, avail - nw - 10, UIFont.Small), tx + nw + 10, ty, "textMuted", UIFont.Small)
        else
            U.text(list, U.fit(d.name, avail, UIFont.Small), tx, ty, "text", UIFont.Small)
        end
    else
        U.text(list, U.fit(item.text, math.max(20, w - tx - 12), UIFont.Small), tx, ty, d.token or "text", UIFont.Small)
    end
    U.fill(list, 4, y + h - 1, math.max(0, w - 8), 1, { r = 1, g = 1, b = 1, a = 0.05 }, "rect")
    return y + h
end

function Sync.onLineMouseDown(list, x, y)
    if list:isMouseOverScrollBar() then return false end
    local row = list:rowAt(x, y)
    local entry = row > 0 and list.items[row]
    if not (entry and entry.item and entry.item.kind == "new") then return true end
    local sb = (list.vscroll and list.vscroll:isVisible()) and 14 or 0
    local w = list:getWidth() - sb
    local _, _, openW = syncOpenMetrics()
    local openX = w - 10 - openW
    if x >= openX - 4 and x <= w - 4 and list.syncView then
        list.syncView:openVehicle(entry.item.full)
    end
    return true
end

function Sync.onLineDoubleClick(list, x, y)
    if list:isMouseOverScrollBar() then return false end
    local row = list:rowAt(x, y)
    local entry = row > 0 and list.items[row]
    if entry and entry.item and entry.item.kind == "new" and list.syncView then
        list.syncView:openVehicle(entry.item.full)
    end
    return true
end

-- ---------------------------------------------------------------- 變更紀錄
MVSC_HistoryView = ISPanel:derive("MVSC_HistoryView")
local Hist = MVSC_HistoryView

function Hist:new(x, y, w, h)
    local o = ISPanel:new(x, y, w, h)
    setmetatable(o, self)
    self.__index = self
    o.background = false
    return o
end

-- 伺服器在快照帶回 S.BACKUP_SLOTS；沒收到時退回 10
function Hist:backupSlots()
    local n = C.data and C.data.backupSlots
    if n and n > 0 then return math.floor(n) end
    return 10
end

-- 目前生效那版的紀錄。修訂倒退過會有同號的舊紀錄，只有清單最後一筆才可能是；還沒有設定生效時都不是
function Hist:isActive(e)
    local h = C.data and C.data.history or {}
    return e ~= nil and e == h[#h] and e.revision == C.data.revision and not (C.data.status or {}).fallback
end

-- 能不能還原由伺服器判斷：不能的那幾筆不帶 slot（S.historyView）
function Hist:hasBackup(e)
    return e ~= nil and e.slot ~= nil and not self:isActive(e)
end

-- 還原之前先處理既有編輯，送出後才改的則保留。
function Hist:canRestore(e)
    return self:hasBackup(e) and not C.hasChanges() and not C.applying and not C.loading and not C.stale
end

function Hist:createChildren()
    local fh = U.fontH(UIFont.Small)
    local ch = W.ctrlH()
    local topH = fh + 10
    local bodyY = topH
    local bodyH = self.height - bodyY
    local leftW = math.floor((self.width - PAD) * 0.42)
    local rightX = leftW + PAD
    local rightW = self.width - rightX
    local hdrH = W.headerH()

    local listH = bodyH - hdrH - 3
    local rowH3 = fh * 3 + 22
    local compactList = listH < rowH3 * 2
    local rowH = compactList and (fh * 2 + 16) or rowH3

    self.L = {
        topH = topH, bodyY = bodyY, bodyH = bodyH,
        leftW = leftW, rightX = rightX, rightW = rightW, hdrH = hdrH,
        compactList = compactList,
        rHeadY = bodyY + IN,
        rSubY = bodyY + IN + math.max(fh, ch) + 6,
        rTableHdrY = bodyY + IN + math.max(fh, ch) + 6 + fh + 8,
        rFootY = bodyY + bodyH - IN - fh,
    }
    self.L.rListY = self.L.rTableHdrY + hdrH
    self.L.rListH = math.max((fh + 12) * 2, self.L.rFootY - self.L.rListY - 8)
    self.L.compactDetail = self.L.rListH < (fh * 2 + 12) * 2

    self.list = W.list(self, 2, bodyY + hdrH + 1, leftW - 4, math.max(rowH, listH), rowH, Hist.drawRow, nil, nil)
    self.list.histView = self
    self.list.onMouseDown = function(list, x, y)
        if list:isMouseOverScrollBar() then return false end
        local row = list:rowAt(x, y)
        if row > 0 then
            list.selected = row
            if list.histView then list.histView:rebuildDetail() end
        end
        return true
    end

    self.restoreBtn = W.button(self, rightX + rightW - IN - 200, self.L.rHeadY, 200, ch,
        T("Restore", nil, nil, nil, nil), self, Hist.onRestore, "secondary", "reload")
    self.detailList = W.list(self, rightX + IN, self.L.rListY, rightW - IN * 2, self.L.rListH,
        fh + 12, Review.drawChangeRow, nil, nil)
    self:refresh()
end

function Hist:refresh()
    if not C.data then return end
    local prev = self:selectedEntry()
    self.list:clear()
    local h = C.data.history or {}
    local pick = 1
    for i = #h, 1, -1 do
        local e = h[i]
        self.list:addItem(tostring(e.revision), e)
        if prev and e.revision == prev.revision and e.at == prev.at then pick = #self.list.items end
    end
    self.list.selected = #self.list.items > 0 and pick or 0
    self._detailData = nil
    self._detailEntry = nil
    self:rebuildDetail()
end

function Hist:selectedEntry()
    local row = self.list.items[self.list.selected]
    return row and row.item
end

-- 每筆紀錄的文字只算一次（每幀都要畫；E2E 直接呼叫 MVSC_HistoryView.lines(e)）
function Hist.lines(e)
    if not e.mvscLines then
        local lines = {}
        if not e.changes then
            lines[1] = T("HistoryNoDetail", nil, nil, nil, nil)
        elseif #e.changes == 0 then
            lines[1] = T("HistoryNoChange", nil, nil, nil, nil)
        else
            for _, c in ipairs(e.changes) do lines[#lines + 1] = U.describeChange(c) end
        end
        e.mvscLines = lines
        local n = e.changeCount or 0
        e.mvscSummary = e.changes and (n > 1 and T("SummaryN", lines[1], tostring(n), nil, nil) or lines[1]) or nil
    end
    return e.mvscLines
end

function Hist:rebuildDetail()
    local e = self:selectedEntry()
    self._detailEntry = e
    self._detailData = C.data
    local tableW = self.L.rightW - IN * 2
    local labels = {
        item = T("ColChangeItemShort", nil, nil, nil, nil),
        before = T("ColBefore", nil, nil, nil, nil),
        after = T("ColAfter", nil, nil, nil, nil),
    }
    if not e then
        self.detailCols = Review.layoutCols(tableW, {}, labels, false)
        Review.fillList(self.detailList, {}, 0, self.detailCols, nil, nil)
        return
    end
    local emptyText = nil
    local moreCount = 0
    local changes = e.changes
    if not changes then
        emptyText = T("HistoryNoDetail", nil, nil, nil, nil)
        changes = {}
    elseif #changes == 0 then
        emptyText = T("HistoryNoChange", nil, nil, nil, nil)
    else
        local total = e.changeCount or #changes
        if total > #changes then moreCount = total - #changes end
    end
    local rows, totalH = Review.buildRows(changes, {
        compact = self.L.compactDetail, showUndo = false, moreCount = moreCount, emptyText = emptyText,
    })
    self.detailCols = Review.layoutCols(tableW, rows, labels, false)
    Review.fillList(self.detailList, rows, totalH, self.detailCols, nil, nil)
end

function Hist:syncRestoreBtn(e)
    local L = self.L
    local title = e and T("RestoreRevBtn", tostring(e.revision), nil, nil, nil) or T("Restore", nil, nil, nil, nil)
    local tm = getTextManager()
    local maxW = math.floor((L.rightW - IN * 2) * 0.52)
    local bw = math.min(maxW, math.max(120, tm:MeasureStringX(UIFont.Small, title) + 38))
    self.restoreBtn:setTitle(title)
    self.restoreBtn:setWidth(bw)
    self.restoreBtn:setX(L.rightX + L.rightW - IN - bw)
    self.restoreBtn:setUsable(self:canRestore(e))
end

function Hist:onRestore()
    local e = self:selectedEntry()
    if not self:canRestore(e) then return end
    -- 對話框不擋面板：開著時又改了東西，按確認要說明為什麼沒還原
    local base = C.data.revision
    W.dialog({ title = T("Restore", nil, nil, nil, nil), message = T("ConfirmRestore", tostring(e.revision), nil, nil, nil),
        confirm = T("Restore", nil, nil, nil, nil),
        onConfirm = function()
            if C.hasChanges() then
                if MVSC_Panel.instance then MVSC_Panel.instance:say(T("RestoreNeedsClean", nil, nil, nil, nil), 8000, true) end
                return
            end
            if C.stale or C.data.revision ~= base then
                self.panel:say(T("RestoreStale", nil, nil, nil, nil), 8000, true)
                if C.stale and not C.loading then C.request() end
                return
            end
            if C.loading or C.applying then
                self.panel:say(T("RestoreBusy", nil, nil, nil, nil), 8000, true)
                return
            end
            C.restore(e.revision)
        end })
end

function Hist:prerender()
    local L = self.L
    W.card(self, 0, L.bodyY, L.leftW, L.bodyH)
    W.card(self, L.rightX, L.bodyY, L.rightW, L.bodyH)
    local e = self:selectedEntry()
    if e ~= self._detailEntry or C.data ~= self._detailData then
        self:rebuildDetail()
    end
    self:syncRestoreBtn(e)
end

function Hist:render()
    if not C.data then return end
    local L = self.L
    local fh = U.fontH(UIFont.Small)
    local tm = getTextManager()
    local mx, my = self:getMouseX(), self:getMouseY()
    local overSelf = self:isMouseOver()
    local tip = nil

    -- 頂部一行：目前使用修訂＋備份上限與說明
    local fallback = (C.data.status or {}).fallback
    local curText = fallback and T("ConfigFallback", nil, nil, nil, nil) or T("HistoryCurrentRev", tostring(C.data.revision), nil, nil, nil)
    local curFit = U.fit(curText, self.width - 60, UIFont.Small)
    local curW = tm:MeasureStringX(UIFont.Small, curFit)
    U.text(self, curFit, 2, 2, fallback and "errorText" or "text", UIFont.Small)
    if overSelf and curFit ~= curText and my >= 0 and my < L.topH and mx < 2 + curW then tip = curText end
    local noteText = T("HistoryTopNote", tostring(self:backupSlots()), nil, nil, nil)
    local noteX = curW + 14
    local noteFit = U.fit(noteText, math.max(40, self.width - noteX - 4), UIFont.Small)
    U.text(self, noteFit, noteX, 2, "textMuted", UIFont.Small)
    if overSelf and noteFit ~= noteText and my >= 0 and my < L.topH and mx >= noteX then tip = noteText end

    -- 左卡標頭
    W.header(self, 1, L.bodyY + 1, L.leftW - 2, {
        { text = T("HistoryListTitle", nil, nil, nil, nil), x = 10, w = L.leftW - 20, align = "left" },
    })

    -- 右卡標題、說明行、共用變更表表頭與底註
    local e = self:selectedEntry()
    local rx = L.rightX + IN
    local riw = L.rightW - IN * 2
    if e then
        local titleText
        if e.changes then
            titleText = T("HistoryDetailCount", tostring(e.revision), tostring(e.changeCount or #e.changes), nil, nil)
        else
            titleText = T("HistoryDetail", tostring(e.revision), nil, nil, nil)
        end
        local titleMaxW = math.max(40, self.restoreBtn:getX() - rx - 10)
        local titleFit = U.fit(titleText, titleMaxW, UIFont.Small)
        U.text(self, titleFit, rx, L.rHeadY + math.floor((W.ctrlH() - fh) / 2), "text", UIFont.Small)
        if overSelf and titleFit ~= titleText and mx >= rx and mx < self.restoreBtn:getX() and my >= L.rHeadY and my < L.rHeadY + W.ctrlH() then
            tip = titleText
        end
    end

    local subText = T("HistoryDetailNote", nil, nil, nil, nil)
    local subFit = U.fit(subText, riw, UIFont.Small)
    U.text(self, subFit, rx, L.rSubY, "textMuted", UIFont.Small)
    if overSelf and subFit ~= subText and mx >= rx and mx < rx + riw and my >= L.rSubY and my < L.rSubY + fh then
        tip = subText
    end

    if self.detailCols then
        Review.drawHeader(self, rx, L.rTableHdrY, riw, self.detailCols)
        U.border(self, rx, L.rTableHdrY, riw, L.hdrH + self.detailList.height, { r = 1, g = 1, b = 1, a = 0.10 }, "rect")
    end

    local footText, footToken = T("RestoreNeedsClean", nil, nil, nil, nil), "textMuted"
    if e and e.lost then
        footText, footToken = T("HistoryLost", nil, nil, nil, nil), "text"
    elseif C.hasChanges() then
        footToken = "text"
    elseif e and not self:isActive(e) and not self:hasBackup(e) then
        footText = T("HistoryBackupExpired", tostring(self:backupSlots()), nil, nil, nil)
    end
    local fx = rx
    if W.icon(self, "warning", fx, L.rFootY + math.floor((fh - 16) / 2), 16, footToken) then fx = fx + 22 end
    local footFit = U.fit(footText, math.max(20, L.rightX + L.rightW - IN - fx), UIFont.Small)
    U.text(self, footFit, fx, L.rFootY, footToken, UIFont.Small)
    if overSelf and footFit ~= footText and mx >= rx and mx < rx + riw and my >= L.rFootY and my < L.rFootY + fh then
        tip = footText
    end

    if tip or self.mvscTip then W.tip(self, tip) end
end

function Hist.drawRow(list, y, item)
    local e = item.item
    local hist = list.histView
    local h = list.itemheight
    local w = W.rowBg(list, y, item, list.selected == item.index, h)
    local fh = U.fontH(UIFont.Small)
    local tm = getTextManager()
    local compact = hist and hist.L and hist.L.compactList
    local padY = compact and 6 or 7
    local x = 12

    -- 第 1 行：修訂 #N ＋ 右上 badge（「目前使用」／「可還原」／「少了還原點」）
    local badgeText, badgeToken = nil, "textMuted"
    if hist and hist:isActive(e) then
        badgeText = T("HistoryBadgeCurrent", nil, nil, nil, nil)
    elseif hist and hist:hasBackup(e) then
        badgeText = T("HistoryBadgeRestorable", nil, nil, nil, nil)
    elseif e.lost then
        badgeText, badgeToken = T("HistoryBadgeLost", nil, nil, nil, nil), "warning"
    end
    local rightLimit = w - 10
    if badgeText then
        local bw = tm:MeasureStringX(UIFont.Small, badgeText) + 16
        local bx = w - 10 - bw
        W.badge(list, badgeText, bx, y + padY + math.floor((fh - W.badgeH()) / 2), badgeToken, nil)
        rightLimit = bx - 8
    end
    local revText = T("RevisionNum", tostring(e.revision), nil, nil, nil)
    U.text(list, U.fit(revText, math.max(20, rightLimit - x), UIFont.Small), x, y + padY, "text", UIFont.Small)

    -- 第 2 行：來源｜操作者｜時間
    local who = (e.user and e.user ~= "") and e.user or "-"
    local meta = T("HistoryMetaLine", U.sourceLabel(e.source), who, U.ago(e.at), nil)
    U.text(list, U.fit(meta, math.max(20, w - x - 12), UIFont.Small), x, y + padY + fh + 3, "textMuted", UIFont.Small)

    -- 第 3 行（非 compact）：摘要
    if not compact then
        local lines = Hist.lines(e)
        local summary = e.mvscSummary or lines[1] or ""
        local tok = (e.changes and e.changes[1]) and "text" or "textMuted"
        U.text(list, U.fit(summary, math.max(20, w - x - 12), UIFont.Small), x, y + padY + (fh + 3) * 2, tok, UIFont.Small)
    end
    U.fill(list, 6, y + h - 1, math.max(0, w - 12), 1, { r = 1, g = 1, b = 1, a = 0.06 }, "rect")
    return y + h
end

-- ---------------------------------------------------------------- 主視窗
MVSC_Panel = MVSC_Window:derive("MVSC_Panel")
local P = MVSC_Panel

function P:new()
    local sw, sh = getCore():getScreenWidth(), getCore():getScreenHeight()
    -- 依字級等比放大：自動字級在 1440p 以上會變大（Core.java:2840-2863），固定尺寸會把按鈕與說明截斷
    local k = math.max(1, U.fontH(UIFont.Small) / 16)
    local w = math.min(sw - 40, math.floor(1280 * k))
    local h = math.min(sh - 40, math.floor(780 * k))
    local o = MVSC_Window.new(self, math.floor((sw - w) / 2), math.floor((sh - h) / 2), w, h, T("Title", nil, nil, nil, nil))
    o.badge = T("AdminBadge", nil, nil, nil, nil)
    return o
end

function P:createChildren()
    MVSC_Window.createChildren(self)
    local fh = U.fontH(UIFont.Small)
    local ch = W.ctrlH()
    local tabsH = fh + 22
    self.tabs = W.tabs(self, 16, self.headerH, self.width - 32, tabsH, {
        { title = T("TabVehicles", nil, nil, nil, nil), icon = "steeringwheel" },
        { title = T("TabZones", nil, nil, nil, nil), icon = "layers" },
        { title = T("TabRespawn", nil, nil, nil, nil), icon = "carSedan" },
        { title = T("TabSync", nil, nil, nil, nil), icon = "document" },
        { title = T("TabHistory", nil, nil, nil, nil), icon = "clipboardCheck" },
    }, self, P.onTab)
    self.barH = ch + 24
    local vy = self.headerH + tabsH + PAD
    local vw, vh = self.width - 32, self.height - vy - self.barH
    self.vehicleTab = MVSC_VehicleTab:new(16, vy, vw, vh)
    self.zoneTab = MVSC_ZoneTab:new(16, vy, vw, vh)
    self.respawnTab = MVSC_RespawnTab:new(16, vy, vw, vh)
    self.syncView = MVSC_SyncView:new(16, vy, vw, vh)
    self.historyView = MVSC_HistoryView:new(16, vy, vw, vh)
    self.zoneTab.panel = self
    self.syncView.panel = self
    self.historyView.panel = self
    self.views = { self.vehicleTab, self.zoneTab, self.respawnTab, self.syncView, self.historyView }
    for i, v in ipairs(self.views) do
        v:initialise()
        self:addChild(v)
        v:setVisible(i == 1)
    end

    local by = self.height - self.barH + math.floor((self.barH - ch) / 2)
    self.applyBtn = W.button(self, self.width - 16 - 200, by, 200, ch, T("ReviewApply", nil, nil, nil, nil), self, P.onChanges, "primary", nil)
    self.discardBtn = W.button(self, self.width - 16 - 340 - PAD, by, 140, ch, T("Discard", nil, nil, nil, nil), self, P.onDiscard, "secondary", nil)
    self:layoutBar(0)

    -- 載入失敗畫面的按鈕；單人的 C.request() 當場就回呼，要先建好
    local retry = T("SyncReload", nil, nil, nil, nil)
    local rw = math.max(140, getTextManager():MeasureStringX(UIFont.Small, retry) + 38)
    self.retryBtn = W.button(self, math.floor((self.width - rw) / 2), 0, rw, ch, retry, self, P.onRetry, "secondary", "reload")
    self.retryBtn:setVisible(false)

    self.listener = function(event, args) self:onEvent(event, args) end
    C.on(self.listener)
    if C.data then self:onEvent("loaded", nil) end
    C.request()
end

function P:updateSyncBadge()
    local st = C.data and C.data.status or nil
    local n = st and (#(st.errors or {}) + #(st.warnings or {}) + #(st.newVehicles or {}) + (st.unreadable and 1 or 0)) or 0
    if self.tabs and self.tabs.items and self.tabs.items[4] then
        self.tabs.items[4].badge = n
    end
end

function P:layoutBar(n)
    local tm = getTextManager()
    local applyTitle = n > 0 and T("ReviewApplyCount", tostring(n), nil, nil, nil) or T("ReviewApply", nil, nil, nil, nil)
    local discardTitle = T("Discard", nil, nil, nil, nil)
    local aw = math.max(130, tm:MeasureStringX(UIFont.Small, applyTitle) + 32)
    local dw = math.max(100, tm:MeasureStringX(UIFont.Small, discardTitle) + 28)
    local maxRight = math.max(240, math.floor((self.width - 32) * 0.62))
    if aw + dw + PAD > maxRight then
        local ratio = (maxRight - PAD) / (aw + dw)
        aw = math.max(100, math.floor(aw * ratio))
        dw = math.max(80, maxRight - PAD - aw)
    end
    local ax = self.width - 16 - aw
    local dx = ax - PAD - dw
    self.applyBtn:setTitle(applyTitle)
    self.applyBtn:setX(ax)
    self.applyBtn:setWidth(aw)
    self.discardBtn:setTitle(discardTitle)
    self.discardBtn:setX(dx)
    self.discardBtn:setWidth(dw)
    self._barN = n
end

-- 一次都沒載入成功時分頁全是空的：收起來，中間只留原因與重新整理鈕
function P:layoutViews()
    local ready = self.loadError == nil
    self.tabs:setVisible(ready)
    for i, v in ipairs(self.views) do v:setVisible(ready and i == self.tabs.active) end
    self.retryBtn:setVisible(not ready)
end

function P:onTab(index)
    self:layoutViews()
    if index == 2 then self.zoneTab:rebuildTable() end
end

function P:onRetry()
    if not C.loading then C.request() end
end

-- 伺服器停著不動的原因（S.loadProblem 的 code）→ 翻譯鍵，%1 是檔名
local PROBLEM_TEXT = { damaged = "FileDamaged", unreadable = "FileUnreadable", missing = "FileMissing",
    changed = "FileChanged", migrate = "FileMigrate" }

function P:showLoadError(text, problem)
    local small, medium = UIFont.Small, UIFont.Medium
    local lines, h = {}, 0
    local function add(s, token, font)
        for _, ln in ipairs(U.wrap(s, self.width - 120, font)) do
            lines[#lines + 1] = { text = ln, token = token, font = font, y = h }
            h = h + U.fontH(font) + 6
        end
    end
    add(text, "text", medium)
    if problem then
        if problem.detail then add(tostring(problem.detail), "text", small) end
        add(T("SyncFolderLabel", nil, nil, nil, nil) .. ": " .. (problem.old and LEGACY_FOLDER or CONFIG_FOLDER), "textMuted", small)
        add(T("LoadRetry", nil, nil, nil, nil), "textMuted", small)
    end
    local top = math.floor((self.height - h - 10 - W.ctrlH()) / 2)
    self.loadError = { text = text, lines = lines, top = top }
    self.retryBtn:setY(top + h + 10)
    self:layoutViews()
end

function P:showVehicle(full)
    self.tabs.active = 1
    self:onTab(1)
    self.vehicleTab:select(full)
end

function P:showTab(index)
    self.tabs.active = index
    self:onTab(index)
end

-- 底部狀態列的暫時提示；bad 用錯誤色與叉號
function P:say(text, ms, bad)
    self.flash, self.flashUntil, self.flashBad = text, getTimestampMs() + ms, bad == true
end

function P:openReview()
    if not C.data or #C.changes() == 0 then return end
    if self.review then
        self.review:refresh()
        return
    end
    local r = MVSC_Review:new(self)
    self.review = r
    r:initialise()
    r:addToUIManager()
    r:setAlwaysOnTop(true)
end

-- 生成到身邊失敗的原因（N.handlers.spawn、R.spawnNear）→ 翻譯鍵；其餘（unknown、rejected）用 SpawnFailed
local SPAWN_TEXT = { noroom = "SpawnNoRoom", upstairs = "SpawnUpstairs", settling = "SpawnSettling",
    denied = "SpawnDenied", command = "CommandFailed" }
local APPLY_TEXT = { save = "SaveFailed", size = "ConfigTooLarge", timeout = "ApplyTimeout", invalidFile = "ConfigInvalid",
    unreadable = "FileUnreadable", backup = "HistoryLost" }

function P:onEvent(event, args)
    if event == "loaded" then
        if self.loadError then
            self.loadError, self.flash = nil, nil
            self:layoutViews()
        end
        if self.review then self.review.applyBtn.pressed = false end
        self.vehicleTab:refresh()
        self.zoneTab:refresh()
        self.respawnTab:refresh()
        self.syncView:refresh()
        self.historyView:refresh()
        self:updateSyncBadge()
        if self.review then self.review:refresh() end
        if self.pendingReview then
            self.pendingReview = nil
            if #C.changes() > 0 then
                self:openReview()
            else
                self:say(T("ReviewNoChangesLeft", nil, nil, nil, nil), 6000, false)
            end
        end
        -- 放在開框之後：等快照才開的確認框，開的當下快照可能已經落後（stale 時框還沒開、沒重送）
        self:catchUpReview()
    elseif event == "draft" then
        self.vehicleTab:onDraft()
        self.zoneTab:onDraft()
        if self.review then self.review:refresh() end
    elseif event == "loadDropped" then
        self:catchUpReview()
    elseif event == "status" then
        self.syncView:refresh()
        if args.history then self.historyView:refresh() end
        self:updateSyncBadge()
    elseif event == "stale" then
        -- 確認框的「目前」欄要是伺服器現值：重新載入（保留編輯），載入中確認框停用套用。
        -- 已在載入就不重送（兩次請求的回覆會交錯），載入完還落後時由 loaded 再要一次
        if self.review and not (C.applying or C.loading) then C.request() end
        if self.review then self.review:refresh() end
    elseif event == "applyResult" then
        if args.stale then
            if args.cmd == "restore" then
                self:say(T("RestoreStale", nil, nil, nil, nil), 8000, true)
                if not C.loading then C.request() end
            elseif self.review then
                self.review:onStaleRejected()
            elseif C.data and C.latest and C.data.revision ~= C.latest then
                self.pendingReview = true
                C.request()
            else
                self:openReview()
            end
        elseif not args.ok then
            if self.review then self.review:onCancel() end
            local key = args.reason ~= "backup" and args.status and args.status.recoveryPending and "SaveRecovery" or APPLY_TEXT[args.reason]
            local msg = args.reason and T(key or "CommandFailed", "config.json", nil, nil, nil)
            W.dialog({ title = T(msg and "Title" or "ApplyFailed", nil, nil, nil, nil), message = msg or "", lines = args.errors, cancel = false })
        else
            if self.review then self.review:onCancel() end
            self:onEvent("loaded", nil)
            self:say(T("Applied", tostring(args.revision), nil, nil, nil), 6000, false)
        end
    elseif event == "denied" or event == "loadFailed" then
        local problem = args.problem
        local key = event == "denied" and "Denied" or problem and PROBLEM_TEXT[problem.code] or "LoadFailed"
        local text = T(key, problem and problem.file, nil, nil, nil)
        if args.cmd ~= "spawn" then
            self.pendingReview = nil
            if self.review then self.review:onCancel() end
            if not C.data then self:showLoadError(text, problem) end
        end
        self:say(text, 8000, true)
    elseif event == "spawnResult" then
        local v = args.ok and C.data and C.data.catalog[args.full]
        if args.ok then self:say(T("SpawnDone", v and v.display or tostring(args.full), nil, nil, nil), 8000, false)
        else self:say(T(SPAWN_TEXT[args.reason] or "SpawnFailed", tostring(args.radius), nil, nil, nil), 8000, true) end
    end
end

-- 確認框開著時載入結束（含丟掉較舊的快照）：載入期間又有人套用（stale 時已在載入就不重送），
-- 手上的快照仍落後就再要一次，「目前」欄才會是伺服器現值
function P:catchUpReview()
    if self.review and C.latest and C.data and C.data.revision < C.latest and not (C.applying or C.loading) then C.request() end
end

-- 維持「直接送出」語意（E2E 直接呼叫 panel:onApply()，確認框送 panel:onApply(shownRev)）
function P:onApply(...)
    local seen = ...
    if C.hasChanges() then C.apply(seen) end
end

-- 放棄會丟掉所有未套用的編輯且無法復原，先確認（WCAG 3.3.4）；沒有編輯、只是落後時直接重新載入
function P:onDiscard()
    local n = #C.changes()
    local panel = self
    if n == 0 then
        if C.stale then C.discard() end
        return
    end
    W.dialog({ title = T("Discard", nil, nil, nil, nil), message = T("ConfirmDiscard", tostring(n), nil, nil, nil),
        confirm = T("Discard", nil, nil, nil, nil), danger = true,
        onConfirm = function()
            if panel.review then panel.review:onCancel() end
            C.discard()
            panel.vehicleTab:rebuildZones()
            panel.zoneTab:rebuildTable()
        end })
end

-- 主按鈕：沒有過期直接開確認框；草稿過期時先重新載入快照（保留編輯），快照到後再開確認框
function P:onChanges()
    if C.applying or C.loading or not C.data or #C.changes() == 0 then return end
    if self.review then
        self.review:refresh()
        return
    end
    if C.stale ~= nil then
        self.pendingReview = true
        C.request()
        return
    end
    self:openReview()
end

function P:prerender()
    MVSC_Window.prerender(self)
    C.checkTimeout()
    self:updateSyncBadge()
    local n = #C.changes()
    if self._barN ~= n then self:layoutBar(n) end
    self.applyBtn:setUsable(n > 0 and C.data ~= nil and not C.applying and not C.loading and not self.pendingReview)
    self.discardBtn:setUsable((n > 0 or C.stale ~= nil) and not C.applying)
    self.retryBtn:setUsable(not C.loading)
    -- 底部狀態列：分隔線＋狀態圖示＋文字
    local by = self.height - self.barH
    U.fill(self, 1, by, self.width - 2, 1, { r = 1, g = 1, b = 1, a = 0.08 }, "rect")
    local fh = U.fontH(UIFont.Small)
    local y = by + math.floor((self.barH - fh) / 2)
    local text, token, icon
    if self.flash and getTimestampMs() < self.flashUntil then
        text, token, icon = self.flash, self.flashBad and "errorText" or "text", self.flashBad and "close" or "clipboardCheck"
    elseif C.loading then text, token, icon = T("Loading", nil, nil, nil, nil), "textMuted", "reload"
    elseif not C.data then text, token, icon = self.loadError and self.loadError.text or T("LoadFailed", nil, nil, nil, nil), "errorText", "close"
    elseif C.stale then text, token, icon = T("StaleNotice", tostring(C.stale), nil, nil, nil), "text", "reload"
    else
        local st = C.data.status or {}
        if configProblem(st) then
            token, icon = "errorText", "close"
            if st.fallback or st.unreadable then text = configProblem(st)
            else text = T("BarFileError", tostring(C.data.revision), U.sourceLabel(st.source), U.ago(st.checkedAt), nil) end -- 描述那次失敗的檢查
            local err = st.ok == false and firstError(st)
            if err then text = text .. " | " .. err end
        elseif st.rebuilt then text, token, icon = T("SyncRebuilt", nil, nil, nil, nil), "warning", "warning"
        else
            local src, at = C.revisionOrigin()
            text, token, icon = T("BarSynced", tostring(C.data.revision), U.sourceLabel(src), U.ago(at), nil), "textMuted", "clipboardCheck"
        end
    end
    local x = 18
    if W.icon(self, icon, x, by + math.floor((self.barH - 16) / 2), 16, token) then x = x + 24 end
    local rightEdge = self.discardBtn:getX()
    if n == 0 and C.data and not C.loading and not C.stale then
        local noChg = T("NoPendingChanges", nil, nil, nil, nil)
        local ncw = getTextManager():MeasureStringX(UIFont.Small, noChg)
        if rightEdge - x - ncw - 32 >= 180 then
            rightEdge = rightEdge - ncw - 14
            U.text(self, noChg, rightEdge, y, "textMuted", UIFont.Small)
        end
    end
    U.text(self, U.fit(text, math.max(20, rightEdge - x - 16), UIFont.Small), x, y, token, UIFont.Small)
end

function P:render()
    if C.data then return end
    local tm = getTextManager()
    if self.loadError then
        for _, ln in ipairs(self.loadError.lines) do
            U.text(self, ln.text, math.floor((self.width - tm:MeasureStringX(ln.font, ln.text)) / 2), self.loadError.top + ln.y, ln.token, ln.font)
        end
        return
    end
    local msg = U.fit(T(C.loading and "Loading" or "LoadFailed", nil, nil, nil, nil), self.width - 40, UIFont.Medium)
    U.text(self, msg, math.floor((self.width - tm:MeasureStringX(UIFont.Medium, msg)) / 2),
        math.floor(self.height / 2), "textMuted", UIFont.Medium)
end

function P:close()
    self.pendingReview = nil
    W.closePopups()
    if self.review then self.review:onCancel() end
    C.off(self.listener)
    self:removeFromUIManager()
    if MVSC_Panel.instance == self then MVSC_Panel.instance = nil end
end

function MVSC_Panel.toggle()
    if MVSC_Panel.instance then
        MVSC_Panel.instance:close()
        return
    end
    local p = MVSC_Panel:new()
    p:initialise()
    p:addToUIManager()
    MVSC_Panel.instance = p
end
