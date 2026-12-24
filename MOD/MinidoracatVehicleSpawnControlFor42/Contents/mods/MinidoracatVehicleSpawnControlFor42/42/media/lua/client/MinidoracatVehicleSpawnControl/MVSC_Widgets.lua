-- MinidoracatVehicleSpawnControl 現代化元件：全部畫在 MinidoracatUIFor42 的 Theme／Skin／Icons 上
-- （圓角 6px、pill、琥珀強調、單色圖示）。框架缺席時退回同值直角，功能不少一塊。
-- 與 Economy 的 ECWidgets 同一做法（元件由 consumer 自有）；第三個 MOD 需要時再提升進框架。
require "ISUI/ISPanel"
require "ISUI/ISButton"
require "ISUI/ISTextEntryBox"
require "ISUI/ISToolTip"
require "MinidoracatVehicleSpawnControl/MVSC_UI"

local M = MinidoracatVehicleSpawnControl
local U = M.UI
local W = {}
M.W = W

local FW = MinidoracatUI and MinidoracatUI.v1
local FW_OK = FW ~= nil and FW.API_MAJOR == 1
local ICONS = FW_OK and FW.API_REVISION and FW.API_REVISION >= 2 and FW.Icons or nil
local SKIN = FW_OK and FW.API_REVISION and FW.API_REVISION >= 3 and FW.Skin or nil

W.PAD = 10
W.RADIUS_H = 28 -- 標準控制項高度

function W.icon(el, name, x, y, size, token)
    if not ICONS then return false end
    local c = type(token) == "table" and token or U.COL[token or "text"]
    return ICONS.draw(el, name, x, y, size or 16, c)
end

function W.ctrlH()
    return math.max(W.RADIUS_H, U.fontH() + 12)
end

-- 卡片：well 底＋細邊框（圓角）
function W.card(el, x, y, w, h)
    U.fill(el, x, y, w, h, "well")
    U.border(el, x, y, w, h, { r = 1, g = 1, b = 1, a = 0.08 })
end

function W.badgeH()
    return math.max(20, U.fontH(UIFont.Small) + 4)
end

-- 徽章：pill 形小標籤，一律「圖示或符號＋文字」，不只靠顏色；icon 可省略
function W.badge(el, text, x, y, token, icon)
    local tw = getTextManager():MeasureStringX(UIFont.Small, text)
    local iw = (icon and ICONS) and 16 or 0
    local h = W.badgeH()
    local c = U.COL[token or "textMuted"]
    U.fill(el, x, y, tw + 16 + iw, h, { r = c.r, g = c.g, b = c.b, a = 0.14 }, "pill")
    U.border(el, x, y, tw + 16 + iw, h, { r = c.r, g = c.g, b = c.b, a = 0.55 }, "pill")
    if iw > 0 then W.icon(el, icon, x + 7, y + math.floor((h - 12) / 2), 12, token or "textMuted") end
    U.text(el, text, x + 8 + iw, y + math.floor((h - U.fontH(UIFont.Small)) / 2), token or "textMuted", UIFont.Small)
    return tw + 16 + iw
end

-- 提示框不超出畫面：原版換行寬＝maxLineWidth × 字高／15，不看畫面寬（ISToolTip.lua:193-195），大字級配小視窗時長句右邊會被切掉。
-- 呼叫前 description 要是原文；斷好的結果在文字、寬度、字型沒變時重用
local function fitTip(t, limit)
    local font = ISToolTip.GetFont()
    local w = getCore():getScreenWidth() - 40
    t.maxLineWidth = math.min(limit, w * 15 / U.fontH(font))
    if t.mvscText ~= t.description or t.mvscWidth ~= w or t.mvscFont ~= font then
        t.mvscText, t.mvscWidth, t.mvscFont = t.description, w, font
        t.mvscBroken = U.breakWords(t.description, w, font)
    end
    t.description = t.mvscBroken
end

-- ---------------------------------------------------------------- 按鈕
-- style: "primary"（琥珀填色，每個視圖一顆）｜"secondary"（well＋框）｜"ghost"（無框，懸停出底）｜"danger"（紅框紅字，只給破壞性操作）
--        "value"（數值框：well 底＋細框）｜"chip"（pill 形，active 用琥珀框字）
-- 選用參數（...）依序為 icon、trailIcon：前端與尾端圖示名（也可事後直接設 btn.trailIcon）。
-- 用 ... 接而不寫成固定參數：vararg 函式剩下的固定參數 Kahlua 不補 nil，少傳會收到殘值（pz-family-docs pitfalls.md）
MVSC_Button = ISButton:derive("MVSC_Button")
local Button = MVSC_Button

function W.button(parent, x, y, w, h, title, target, fn, style, ...)
    local icon, trailIcon = ...
    local b = Button:new(x, y, w, h, title, target, fn)
    -- 原版 ISButton:new 在字比寬度長時自己撐寬（ISButton.lua:493-494），並排的按鈕就會互相蓋住；
    -- 維持呼叫端給的寬度，render 截字並用滑鼠提示顯示全文
    b.width = w
    b.style = style or "secondary"
    b.iconName = icon
    b.trailIcon = trailIcon
    b:initialise()
    b:instantiate()
    parent:addChild(b)
    return b
end

function Button:prerender() end

function Button:render()
    local w, h = self.width, self.height
    local hover = self.enable and self:isMouseOver()
    local s = self.style
    local textToken = "text"
    if not self.enable then
        local shape = s == "chip" and "pill" or nil
        U.fill(self, 0, 0, w, h, { r = 1, g = 1, b = 1, a = 0.03 }, shape)
        U.border(self, 0, 0, w, h, { r = 1, g = 1, b = 1, a = 0.10 }, shape)
        textToken = "textFaint"
    elseif s == "primary" then
        local a = U.COL.accent
        local k = self.pressed and 0.85 or (hover and 1.1 or 1)
        U.fill(self, 0, 0, w, h, { r = math.min(1, a.r * k), g = math.min(1, a.g * k), b = math.min(1, a.b * k), a = 1 }, nil)
        textToken = "onAccent"
    elseif s == "danger" then
        local e = U.COL.errorText
        if hover then U.fill(self, 0, 0, w, h, { r = e.r, g = e.g, b = e.b, a = 0.12 }, nil) end
        U.border(self, 0, 0, w, h, e, nil)
        textToken = "errorText"
    elseif s == "ghost" then
        if hover or self.active then U.fill(self, 0, 0, w, h, self.active and "selected" or "hover", nil) end
        textToken = self.active and "text" or "textMuted"
    elseif s == "value" then
        -- 數值框（步進器中間、滑桿旁）：well 底＋細框，點下去可輸入
        U.fill(self, 0, 0, w, h, "well", nil)
        if hover then U.fill(self, 0, 0, w, h, "hover", nil) end
        U.border(self, 0, 0, w, h, self.active and "accent" or "border", nil)
    elseif s == "chip" then
        -- pill 形篩選／快捷鈕；active 用琥珀框與字
        if self.active then
            U.fill(self, 0, 0, w, h, "selected", "pill")
            U.border(self, 0, 0, w, h, "accent", "pill")
            textToken = "accent"
        else
            if hover then U.fill(self, 0, 0, w, h, "hover", "pill") end
            U.border(self, 0, 0, w, h, "border", "pill")
            textToken = hover and "text" or "textMuted"
        end
    else
        U.fill(self, 0, 0, w, h, hover and { r = 1, g = 1, b = 1, a = 0.10 } or { r = 1, g = 1, b = 1, a = 0.05 }, nil)
        U.border(self, 0, 0, w, h, self.active and "accent" or { r = 1, g = 1, b = 1, a = 0.16 }, nil)
    end
    local title = self.title or ""
    local tm = getTextManager()
    local tw = tm:MeasureStringX(UIFont.Small, title)
    local iconSize = 16
    local hasIcon = self.iconName and ICONS
    local hasTrail = self.trailIcon ~= nil
    local fh = U.fontH(UIFont.Small)
    local fit = title
    if hasTrail then
        local trailW = (ICONS and iconSize or 10) + 6
        local x = 10
        if hasIcon then
            W.icon(self, self.iconName, x, math.floor((h - iconSize) / 2), iconSize, textToken)
            x = x + iconSize + (tw > 0 and 6 or 0)
        end
        if tw > 0 then
            local avail = math.max(0, w - x - 10 - trailW)
            fit = U.fit(title, avail, UIFont.Small)
            U.text(self, fit, x, math.floor((h - fh) / 2), textToken, UIFont.Small)
        end
        local trailToken = self.enable and (s == "primary" and "onAccent" or (s == "danger" and "errorText" or (hover and "text" or "textMuted"))) or "textFaint"
        if not W.icon(self, self.trailIcon, w - 10 - iconSize, math.floor((h - iconSize) / 2), iconSize, trailToken) then
            local fb = self.trailIcon == "chevronDown" and "v"
                or (self.trailIcon == "chevronRight" and ">" or (self.trailIcon == "chevronLeft" and "<" or nil))
            if fb then U.textRight(self, fb, w - 10, math.floor((h - fh) / 2), trailToken, UIFont.Small) end
        end
    else
        local avail = math.max(0, w - 12 - (hasIcon and (iconSize + 6) or 0))
        if tw > 0 then fit = U.fit(title, avail, UIFont.Small) end
        local fitW = fit == title and tw or (tw > 0 and tm:MeasureStringX(UIFont.Small, fit) or 0)
        local total = fitW + (hasIcon and (iconSize + (fitW > 0 and 6 or 0)) or 0)
        local x = math.floor((w - total) / 2)
        if hasIcon then
            W.icon(self, self.iconName, x, math.floor((h - iconSize) / 2), iconSize, textToken)
            x = x + iconSize + (fitW > 0 and 6 or 0)
        end
        if tw > 0 then
            U.text(self, fit, x, math.floor((h - fh) / 2), textToken, UIFont.Small)
        end
    end
    if tw > 0 then
        -- 被截斷時用原版按鈕提示顯示全文（ISButton.lua:316-343），呼叫端的 hint 這時看不到；沒截斷才顯示 hint
        self.tooltip = fit ~= title and title or self.hint
    else
        self.tooltip = self.hint
    end
    self:updateTooltip()
end

function Button:updateTooltip()
    ISButton.updateTooltip(self)
    local t = self.tooltipUI
    if t and t:getIsVisible() then fitTip(t, t.maxLineWidth) end
end

-- 停用時取消按住中的按壓：原版放開時才檢查 enable（ISButton.lua:42-53），停用期間按下、恢復後放開仍會觸發
function Button:setUsable(on)
    if not on or not self.enable then self.pressed = false end
    self.enable = on
end

-- ---------------------------------------------------------------- 分頁列
-- 文字＋圖示，選中分頁下緣琥珀色 3px 底線
MVSC_Tabs = ISPanel:derive("MVSC_Tabs")
local Tabs = MVSC_Tabs

function W.tabs(parent, x, y, w, h, items, target, onSelect)
    local t = Tabs:new(x, y, w, h)
    t.items, t.target, t.onSelect, t.active = items, target, onSelect, 1
    t.background = false
    t:initialise()
    t:instantiate()
    parent:addChild(t)
    return t
end

-- it.badge 為大於 0 的數字時畫中性色 pill 數字徽章；layout 與 render 共用尺寸計算
local function tabBadgeMetrics(it, fh)
    local n = tonumber(it.badge)
    if not n or n <= 0 then return 0, 0, nil end
    local txt = tostring(math.floor(n))
    local bh = math.max(20, fh + 2)
    local bw = math.max(bh, getTextManager():MeasureStringX(UIFont.Small, txt) + 12)
    return bw, bh, txt
end

function Tabs:layout()
    local x = 0
    local fh = U.fontH(UIFont.Small)
    local tm = getTextManager()
    self.rects = {}
    for i, it in ipairs(self.items) do
        local bw = tabBadgeMetrics(it, fh)
        local tw = tm:MeasureStringX(UIFont.Small, it.title) + (it.icon and 22 or 0) + (bw > 0 and (bw + 6) or 0) + 28
        self.rects[i] = { x = x, w = tw }
        x = x + tw + 4
    end
end

function Tabs:onMouseDown(x)
    self:layout()
    for i, r in ipairs(self.rects) do
        if x >= r.x and x < r.x + r.w then
            self.active = i
            if self.onSelect then self.onSelect(self.target, i, self.items[i]) end
            return true
        end
    end
    return true
end

function Tabs:render()
    self:layout()
    local h = self.height
    local fh = U.fontH(UIFont.Small)
    local tm = getTextManager()
    U.fill(self, 0, h - 1, self.width, 1, { r = 1, g = 1, b = 1, a = 0.08 }, "rect")
    local mx, my = self:getMouseX(), self:getMouseY()
    for i, r in ipairs(self.rects) do
        local it = self.items[i]
        local on = i == self.active
        local hover = my >= 0 and my < h and mx >= r.x and mx < r.x + r.w
        if hover and not on then U.fill(self, r.x, 2, r.w, h - 6, "hover", nil) end
        local token = on and "text" or "textMuted"
        local x = r.x + 14
        if it.icon then
            W.icon(self, it.icon, x, math.floor((h - 16) / 2) - 1, 16, on and "accent" or "textMuted")
            x = x + 22
        end
        U.text(self, it.title, x, math.floor((h - fh) / 2) - 1, token, UIFont.Small)
        local bw, bh, btxt = tabBadgeMetrics(it, fh)
        if bw > 0 then
            local bx = x + tm:MeasureStringX(UIFont.Small, it.title) + 6
            local by = math.floor((h - bh) / 2) - 1
            U.fill(self, bx, by, bw, bh, "selected", "pill")
            U.border(self, bx, by, bw, bh, "border", "pill")
            local btw = tm:MeasureStringX(UIFont.Small, btxt)
            U.text(self, btxt, bx + math.floor((bw - btw) / 2), by + math.floor((bh - fh) / 2), token, UIFont.Small)
        end
        if on then U.fill(self, r.x + 8, h - 3, r.w - 16, 3, "accent", "rect") end
    end
end

-- ---------------------------------------------------------------- 滑桿（Skin.slider 畫、這裡管拖曳）
MVSC_Slider = ISPanel:derive("MVSC_Slider")
local Slider = MVSC_Slider

function W.slider(parent, x, y, w, h, min, max, step, target, onChange)
    local s = Slider:new(x, y, w, h)
    s.min, s.max, s.step, s.value = min, max, step or 1, min
    s.target, s.onChange = target, onChange
    s.background = false
    s:initialise()
    s:instantiate()
    parent:addChild(s)
    return s
end

function Slider:setRange(min, max, step) self.min, self.max, self.step = min, max, step or self.step end

function Slider:setValue(v)
    self.value = math.max(self.min, math.min(self.max, v or self.min))
end

function Slider:valueAt(x)
    local r = math.max(0, math.min(1, (x - 6) / math.max(1, self.width - 12)))
    local v = self.min + (self.max - self.min) * r
    v = math.floor(v / self.step + 0.5) * self.step
    return math.max(self.min, math.min(self.max, v))
end

-- 不能叫 update：ISUIElement:update() 每幀由引擎無參數呼叫（E2E panel-mp 實踩，每幀報錯）
function Slider:dragTo(x)
    if self.disabled then return end
    local v = self:valueAt(x)
    if v ~= self.value then
        self.value = v
        if self.onChange then self.onChange(self.target, v, self) end
    end
end

function Slider:onMouseDown(x)
    self.dragInside = not self.disabled
    if self.dragInside then self:dragTo(x) end
    return true
end
function Slider:onMouseMove() if self.dragInside then self:dragTo(self:getMouseX()) end return true end
function Slider:onMouseMoveOutside() if self.dragInside then self:dragTo(self:getMouseX()) end return true end
function Slider:onMouseUp() self.dragInside = false; return true end
function Slider:onMouseUpOutside() self.dragInside = false; return true end

function Slider:render()
    if self.disabled then
        self:drawRect(6, math.floor(self.height / 2) - 2, self.width - 12, 4, 0.08, 1, 1, 1)
        return
    end
    local ratio = (self.value - self.min) / math.max(0.0001, self.max - self.min)
    local a = U.COL.accent
    local colors = { track = { r = 1, g = 1, b = 1, a = 0.12 }, fill = { r = a.r, g = a.g, b = a.b, a = 1 },
        knob = { r = 1, g = 1, b = 1, a = 1 }, border = { r = 0, g = 0, b = 0, a = 0 } }
    local drawn = SKIN and SKIN.slider(self, 6, 0, self.width - 12, self.height, ratio, colors)
    if not drawn then
        local y = math.floor(self.height / 2) - 2
        self:drawRect(6, y, self.width - 12, 4, 0.12, 1, 1, 1)
        self:drawRect(6, y, math.floor((self.width - 12) * ratio), 4, 1, a.r, a.g, a.b)
    end
end

-- ---------------------------------------------------------------- 勾選框（在清單列裡直接畫）
-- on：true／false／"some"（表頭三態：部分選取畫橫線）
function W.checkbox(el, x, y, on)
    local s = 16
    if on == "some" then
        U.fill(el, x, y, s, s, "accent")
        U.fill(el, x + 4, y + 7, 8, 2, "onAccent", "rect")
    elseif on then
        U.fill(el, x, y, s, s, "accent")
        U.fill(el, x + 4, y + 7, 3, 3, "onAccent", "rect")
        U.fill(el, x + 6, y + 9, 3, 3, "onAccent", "rect")
        U.fill(el, x + 8, y + 7, 3, 3, "onAccent", "rect")
        U.fill(el, x + 10, y + 5, 3, 3, "onAccent", "rect")
    else
        U.border(el, x, y, s, s, { r = 1, g = 1, b = 1, a = 0.35 })
    end
end

-- 勾選列：勾選框＋文字，整列可點
MVSC_Check = ISPanel:derive("MVSC_Check")
local Check = MVSC_Check

function W.check(parent, x, y, w, label, target, onChange)
    local c = Check:new(x, y, w, math.max(22, U.fontH() + 6))
    c.label, c.target, c.onChange, c.checked = label, target, onChange, false
    c.background = false
    c:initialise()
    c:instantiate()
    parent:addChild(c)
    return c
end

function Check:onMouseDown()
    self.checked = not self.checked
    if self.onChange then self.onChange(self.target, self.checked, self) end
    return true
end

function Check:render()
    if self:isMouseOver() then U.fill(self, 0, 0, self.width, self.height, "hover", nil) end
    W.checkbox(self, 4, math.floor((self.height - 16) / 2), self.checked)
    U.text(self, U.fit(self.label or "", self.width - 32, UIFont.Small), 28, math.floor((self.height - U.fontH(UIFont.Small)) / 2), "text", UIFont.Small)
end

-- ---------------------------------------------------------------- 切換開關（SKIN.toggle 畫；缺框架退回方框）
MVSC_Toggle = ISPanel:derive("MVSC_Toggle")
local Toggle = MVSC_Toggle
local TOGGLE_W = 36

-- 選用參數（...）：label（右側文字）, w（總寬）, h（總高，預設 W.ctrlH()）
function W.toggle(parent, x, y, on, target, onChange, ...)
    local label, w, h = ...
    h = h or W.ctrlH()
    if not w then
        w = (label and label ~= "") and (TOGGLE_W + 8 + getTextManager():MeasureStringX(UIFont.Small, label) + 4) or TOGGLE_W
    end
    local t = Toggle:new(x, y, w, h)
    t.on = on == true
    t.enable = true
    t.label = label
    t.target, t.onChange = target, onChange
    t.background = false
    -- 建構時一次組好（每幀不配置）；全部取自 U.COL token
    t._toggleColors = { off = U.COL.well, on = U.COL.accent, knob = U.COL.text, border = U.COL.border }
    t:initialise()
    t:instantiate()
    parent:addChild(t)
    return t
end

function Toggle:setUsable(usable) self.enable = usable == true end
function Toggle:setOn(on) self.on = on == true end
function Toggle:setLabel(text) self.label = text end

function Toggle:onMouseDown()
    if not self.enable then return true end
    self.on = not self.on
    if self.onChange then self.onChange(self.target, self.on, self) end
    return true
end

function Toggle:render()
    local w, h = self.width, self.height
    local enabled = self.enable
    local hover = enabled and self:isMouseOver()
    if hover then U.fill(self, 0, 0, w, h, "hover", nil) end
    local alpha = enabled and 1 or 0.45
    local drawn = SKIN and SKIN.toggle and SKIN.toggle(self, 0, 0, TOGGLE_W, h, self.on == true, self._toggleColors, alpha)
    if not drawn then
        -- 框架缺席、版本不足或幾何過小時退回方框；開啟用琥珀填色
        local s = math.min(16, h)
        local bx = math.floor((TOGGLE_W - s) / 2)
        local by = math.floor((h - s) / 2)
        local bc = U.COL.border
        self:drawRectBorder(bx, by, s, s, (bc.a or 1) * alpha, bc.r, bc.g, bc.b)
        if self.on then
            local ac = U.COL.accent
            self:drawRect(bx + 3, by + 3, s - 6, s - 6, (ac.a or 1) * alpha, ac.r, ac.g, ac.b)
        end
    end
    if self.label and self.label ~= "" then
        local fh = U.fontH(UIFont.Small)
        U.text(self, U.fit(self.label, math.max(0, w - TOGGLE_W - 8), UIFont.Small), TOGGLE_W + 8,
            math.floor((h - fh) / 2), enabled and "text" or "textFaint", UIFont.Small)
    end
    if self.hint or self.mvscTip then
        W.tip(self, hover and self.hint or nil)
    end
end

-- ---------------------------------------------------------------- 搜尋框：圓角底＋放大鏡圖示＋提示字
MVSC_Search = ISPanel:derive("MVSC_Search")
local Search = MVSC_Search

function W.search(parent, x, y, w, h, placeholder)
    local s = Search:new(x, y, w, h)
    s.placeholder = placeholder
    s.background = false
    s:initialise()
    s:instantiate()
    parent:addChild(s)
    return s
end

function Search:createChildren()
    local fh = U.fontH()
    self.entry = ISTextEntryBox:new("", 30, math.floor((self.height - fh - 6) / 2), self.width - 38, fh + 6)
    self.entry:initialise()
    self.entry:instantiate()
    self.entry.backgroundColor = { r = 0, g = 0, b = 0, a = 0 }
    self.entry.borderColor = { r = 0, g = 0, b = 0, a = 0 }
    self:addChild(self.entry)
end

function Search:getText() return self.entry:getText() end

function Search:prerender()
    local focused = self.entry:isFocused()
    U.fill(self, 0, 0, self.width, self.height, { r = 1, g = 1, b = 1, a = 0.05 })
    U.border(self, 0, 0, self.width, self.height, focused and "accent" or { r = 1, g = 1, b = 1, a = 0.14 })
    if not W.icon(self, "search", 9, math.floor((self.height - 16) / 2), 16, "textMuted") then
        U.text(self, "?", 11, math.floor((self.height - U.fontH()) / 2), "textMuted")
    end
    if self.entry:getText() == "" and not focused then
        local ph = U.fit(self.placeholder or "", math.max(0, self.width - 42), UIFont.Small)
        U.text(self, ph, 36, math.floor((self.height - U.fontH(UIFont.Small)) / 2), "textFaint", UIFont.Small)
    end
end

-- ---------------------------------------------------------------- 清單：原版 ISScrollingListBox 去框、列用圓角選取底
function W.list(parent, x, y, w, h, rowH, drawFn, target, onClick)
    local l = ISScrollingListBox:new(x, y, w, h)
    l:initialise()
    l:instantiate()
    l.itemheight = rowH
    l.drawBorder = false
    l.backgroundColor = { r = 0, g = 0, b = 0, a = 0 }
    -- 原版的畫面外略過在 doDrawItem 內；自繪時也要回傳實際列高，半列仍要畫。
    l.doDrawItem = function(list, y, item)
        local top = y + list:getYScroll()
        if top >= list.height or top + item.height <= 0 then return y + item.height end
        return drawFn(list, y, item)
    end
    l.updateTooltip = function(list)
        ISScrollingListBox.updateTooltip(list)
        local t = list.tooltipUI
        if t and t:getIsVisible() then fitTip(t, 1000) end
    end
    if target then l:setOnMouseDownFunction(target, onClick) end
    parent:addChild(l)
    return l
end

-- 列底：選中＝selected 圓角底＋左側琥珀 3px；懸停＝hover。選用第 5 參數（...）可指定可變列高
function W.rowBg(list, y, item, selected, ...)
    local w = list:getWidth() - (list.vscroll and list.vscroll:isVisible() and 14 or 0)
    local h = (...) or (item and item.height) or list.itemheight
    if selected then
        U.fill(list, 4, y + 2, w - 8, h - 4, "selected", nil)
        U.fill(list, 4, y + 6, 3, math.max(0, h - 12), "accent", "rect")
    elseif list.mouseoverselected == item.index then
        U.fill(list, 4, y + 2, w - 8, h - 4, "hover", nil)
    end
    return w
end

-- 表頭列高：createChildren 排版預留空間與 W.header 繪製共用
function W.headerH()
    return U.fontH(UIFont.Small) + 10
end

-- 表頭列（五張表共用）：well 底＋灰字，不排序、不畫箭頭。回傳列高。
-- cols = { { text = "欄名", x = 相對表頭左緣偏移, w = 欄寬(選用), align = "left"|"right"|"center" }, ... }
-- 也接受陣列簡寫 { text, x, w, align }
function W.header(el, x, y, w, cols)
    local fh = U.fontH(UIFont.Small)
    local h = W.headerH()
    U.fill(el, x, y, w, h, "well", "rect")
    U.fill(el, x, y + h - 1, w, 1, "selected", "rect")
    local ty = y + math.floor((h - fh) / 2)
    local tm = getTextManager()
    for _, col in ipairs(cols or {}) do
        local text = col.text or col[1]
        if text and text ~= "" then
            local cx = col.x or col[2] or 0
            local cw = col.w or col[3]
            local align = col.align or col[4] or "left"
            if align == "right" then
                if cw then
                    U.textRight(el, U.fit(text, math.max(0, cw), UIFont.Small), x + cx + cw, ty, "textMuted", UIFont.Small)
                else
                    U.textRight(el, text, x + cx, ty, "textMuted", UIFont.Small)
                end
            elseif align == "center" then
                local avail = math.max(0, cw or (w - cx))
                local fit = U.fit(text, avail, UIFont.Small)
                local tw = tm:MeasureStringX(UIFont.Small, fit)
                U.text(el, fit, x + cx + math.floor((avail - tw) / 2), ty, "textMuted", UIFont.Small)
            else
                local avail = math.max(0, cw or (w - cx - 6))
                U.text(el, U.fit(text, avail, UIFont.Small), x + cx, ty, "textMuted", UIFont.Small)
            end
        end
    end
    return h
end

-- ---------------------------------------------------------------- 對話框（確認／輸入數字／訊息清單）
MVSC_Dialog = ISPanel:derive("MVSC_Dialog")
local Dialog = MVSC_Dialog

-- 這些視窗直接掛在 UIManager，不是面板的子元件。
local popups = {}
function W.closePopups()
    for popup in pairs(popups) do popup:dismiss("panel") end
end

-- opts = { title, message, lines = {...}, input = "預設值", confirm = "按鈕字", danger = bool, cancel = "按鈕字"|false, onConfirm = fn(value) }
-- 依字級縮放；清單型對話框加寬到最長一行（上限螢幕寬減 80），大字級時才不會每行被截斷
function W.dialog(opts)
    local fh = U.fontH()
    local tm = getTextManager()
    local w = math.floor(460 * math.max(1, fh / 16))
    for _, l in ipairs(opts.lines or {}) do w = math.max(w, tm:MeasureStringX(UIFont.Small, l) + 60) end
    -- 兩顆按鈕同寬、寬度跟著譯文；對話框至少要放得下兩顆，不然取消鈕會跑到框外（法文「停用此車（所有區域）」實機）
    local bw = math.floor(140 * math.max(1, fh / 16))
    bw = math.max(bw, tm:MeasureStringX(UIFont.Small, opts.confirm or U.T("Ok")) + 32)
    if opts.cancel ~= false then bw = math.max(bw, tm:MeasureStringX(UIFont.Small, opts.cancel or U.T("Cancel")) + 32) end
    w = math.max(w, opts.cancel ~= false and bw * 2 + 50 or bw + 40)
    w = math.min(w, getCore():getScreenWidth() - 80)
    local msgY = 16 + U.fontH(UIFont.Medium) + 12
    local lines = {}
    for _, l in ipairs(U.wrap(opts.message or "", w - 40)) do lines[#lines + 1] = l end
    local listH = opts.lines and math.min(#opts.lines, 12) * (fh + 4) + 12 or 0
    local bh = W.ctrlH()
    local h = msgY + #lines * (fh + 4) + listH + (opts.input and (bh + 16) or 0) + bh + 32
    local d = Dialog:new(math.floor((getCore():getScreenWidth() - w) / 2), math.floor((getCore():getScreenHeight() - h) / 2), w, h)
    d.opts, d.msgLines, d.msgY, d.bw = opts, lines, msgY, bw
    d.backgroundColor = { r = 0, g = 0, b = 0, a = 0 }
    d.moveWithMouse = true
    popups[d] = true
    d:initialise()
    d:addToUIManager()
    d:setAlwaysOnTop(true)
    return d
end

function Dialog:createChildren()
    local o = self.opts
    local fh = U.fontH()
    local bh = W.ctrlH()
    local y = self.height - bh - 16
    if o.input then
        self.entry = ISTextEntryBox:new(tostring(o.input), 20, y - bh - 12, self.width - 40, bh)
        self.entry:initialise()
        self.entry:instantiate()
        self.entry:setOnlyNumbers(true)
        self:addChild(self.entry)
        -- 開啟就能直接輸入：聚焦並全選預設值，Enter 確定、Esc 取消（ISTextEntryBox.lua:16,146,278）
        local dialog = self
        self.entry:focus()
        self.entry:selectAll()
        self.entry.onCommandEntered = function() dialog:onConfirm() end
        self.entry.onOtherKey = function(_, key) if key == Keyboard.KEY_ESCAPE then dialog:onCancel() end end
    end
    local confirm, cancel = o.confirm or U.T("Ok"), o.cancel or U.T("Cancel")
    local bw = self.bw
    local x = self.width - 20 - bw
    W.button(self, x, y, bw, bh, confirm, self, Dialog.onConfirm, o.danger and "danger" or "primary")
    if o.cancel ~= false then
        W.button(self, x - bw - 10, y, bw, bh, cancel, self, Dialog.onCancel, "secondary")
    end
    self.listY = self.msgY + #self.msgLines * (fh + 4)
end

function Dialog:dismiss()
    if not popups[self] then return end
    popups[self] = nil
    if self.entry and self.entry:isFocused() then self.entry:unfocus() end
    self:removeFromUIManager()
end

function Dialog:onConfirm()
    if not popups[self] then return end
    local v = self.entry and self.entry:getText() or nil
    self:dismiss()
    if self.opts.onConfirm then self.opts.onConfirm(v) end
end

function Dialog:onCancel() self:dismiss() end

function Dialog:prerender()
    U.fill(self, 0, 0, self.width, self.height, { r = 0.09, g = 0.09, b = 0.10, a = 0.98 })
    U.border(self, 0, 0, self.width, self.height, { r = 1, g = 1, b = 1, a = 0.14 })
    local fh = U.fontH()
    U.text(self, self.opts.title or "", 20, 16, "text", UIFont.Medium)
    local y = self.msgY
    for _, l in ipairs(self.msgLines) do
        U.text(self, l, 20, y, "textMuted")
        y = y + fh + 4
    end
    if self.opts.lines then
        local n = math.min(#self.opts.lines, 12)
        W.card(self, 20, y + 4, self.width - 40, n * (fh + 4) + 8)
        for i = 1, n do
            U.text(self, U.fit(self.opts.lines[i], self.width - 60), 30, y + 8 + (i - 1) * (fh + 4), "text")
        end
    end
end

-- ---------------------------------------------------------------- 彈出選單（取代原版右鍵選單：分組、可捲動、選用搜尋框）
MVSC_Picker = ISPanel:derive("MVSC_Picker")
local Picker = MVSC_Picker

local function normalizePickerGroups(groups)
    local out = {}
    for _, g in ipairs(groups or {}) do
        local items = {}
        for _, it in ipairs(g.items or {}) do
            local label = it[1]
            if label == nil then label = it.label end
            local value = it[2]
            if value == nil then value = it.value end
            local sub = it[3]
            if sub == nil then sub = it.sub end
            items[#items + 1] = { label = tostring(label or ""), value = value, sub = sub and tostring(sub) or nil }
        end
        out[#out + 1] = { title = g.title, items = items }
    end
    return out
end

local function filterPickerRows(groups, query, fh, hideEmpty)
    local q = string.lower(query or "")
    local rows, totalH = {}, 0
    for _, g in ipairs(groups) do
        local matched = {}
        for _, it in ipairs(g.items) do
            if q == ""
                or string.find(string.lower(it.label), q, 1, true)
                or (it.sub and string.find(string.lower(it.sub), q, 1, true))
                or (type(it.value) == "string" and string.find(string.lower(it.value), q, 1, true)) then
                matched[#matched + 1] = it
            end
        end
        if #matched > 0 or (q == "" and not hideEmpty) then
            local hasHeader = g.title ~= nil and g.title ~= ""
            if hasHeader then
                local hh = fh + 10
                rows[#rows + 1] = { header = g.title, h = hh }
                totalH = totalH + hh
            end
            for _, it in ipairs(matched) do
                local rh = (it.sub and it.sub ~= "") and (fh * 2 + 12) or (fh + 10)
                rows[#rows + 1] = { label = it.label, value = it.value, sub = it.sub, indented = hasHeader, h = rh }
                totalH = totalH + rh
            end
        end
    end
    return rows, totalH
end

-- groups = { { title = "..." (可省略), items = { { label, value, sub? } } } }
-- 選用第 6 參數（...）為 opts = { width = number, search = bool|string, maxHeight = number, selected = value, anchorTop = y, onClose = fn(picker) }
function W.picker(x, y, groups, target, onPick, ...)
    local opts = ...
    opts = type(opts) == "table" and opts or nil
    local fh = U.fontH(UIFont.Small)
    local norm = normalizePickerGroups(groups)
    local hasSearch = opts ~= nil and opts.search ~= nil and opts.search ~= false
    local rows, totalH = filterPickerRows(norm, "", fh, hasSearch)
    local w = (opts and opts.width) or 300
    local topH = hasSearch and (W.ctrlH() + 6) or 0
    local maxH = (opts and opts.maxHeight) or 420
    local contentH = hasSearch and math.max(totalH, (fh + 10) * 3) or totalH
    local h = math.min(topH + contentH + 16, maxH)
    local sw, sh = getCore():getScreenWidth(), getCore():getScreenHeight()
    local px = math.max(10, math.min(x, sw - w - 10))
    local py = y
    if py + h > sh - 10 then
        if opts and opts.anchorTop and opts.anchorTop - h - 4 >= 10 then
            py = opts.anchorTop - h - 4
        else
            py = math.max(10, sh - h - 10)
        end
    end
    local p = Picker:new(px, py, w, h)
    p.groups, p.rows, p.target, p.onPick = norm, rows, target, onPick
    p.searchHint = hasSearch and opts.search or nil
    if opts then p.selectedValue = opts.selected end
    p.anchor = opts and opts.anchor or nil
    p.onClose = opts and opts.onClose or nil
    p.query = ""
    p.background = false
    popups[p] = true
    p:initialise()
    p:addToUIManager()
    p:setAlwaysOnTop(true)
    return p
end

function Picker:createChildren()
    local fh = U.fontH(UIFont.Small)
    local listY = 8
    if self.searchHint ~= nil then
        local ch = W.ctrlH()
        local ph = type(self.searchHint) == "string" and self.searchHint or ""
        self.search = W.search(self, 6, 8, self.width - 12, ch, ph)
        local picker = self
        self.search.entry.onOtherKey = function(_, key)
            if key == Keyboard.KEY_ESCAPE then picker:dismiss("escape") end
        end
        ISTextEntryBox.focus(self.search.entry)
        listY = 8 + ch + 6
    end
    self.list = W.list(self, 6, listY, self.width - 12, math.max(fh + 10, self.height - listY - 8), fh + 10,
        Picker.drawRow, self, Picker.onRow)
    self.list.picker = self
    self:applyFilter()
end

function Picker:applyFilter()
    local fh = U.fontH(UIFont.Small)
    local hideEmpty = self.search ~= nil
    local rows, totalH = filterPickerRows(self.groups, self.query, fh, hideEmpty)
    self.rows = rows
    self.list:clear()
    for _, r in ipairs(rows) do
        local row = self.list:addItem(r.header or r.label, r)
        row.height = r.h
    end
    self.list:setScrollHeight(totalH)
    self.list:setYScroll(0)
end

function Picker:dismiss(...)
    local reason = ...
    if not popups[self] then return end
    popups[self] = nil
    -- 移除 UI 不會釋放文字焦點（Esc 關閉不經過滑鼠的 UnfocusActiveTextEntryBox），否則遊戲按鍵仍被已移除的搜尋框攔走
    if self.search and self.search.entry and self.search.entry:isFocused() then self.search.entry:unfocus() end
    self:removeFromUIManager()
    if self.onClose then
        local fn = self.onClose
        self.onClose = nil
        fn(self, reason)
    end
end

function Picker:onRow(r)
    if not popups[self] or r.header then return end
    self:dismiss("pick")
    if self.onPick then self.onPick(self.target, r.value) end
end

function Picker.drawRow(list, y, item)
    local r = item.item
    local fh = U.fontH(UIFont.Small)
    local h = r.h or list.itemheight
    if r.header then
        local fitH = U.fit(r.header, math.max(0, list:getWidth() - 24), UIFont.Small)
        item.tooltip = fitH ~= r.header and r.header or nil -- 原版清單滑過顯示 item.tooltip（ISScrollingListBox.lua:415-416）
        U.text(list, fitH, 10, y + math.floor((h - fh) / 2), "textMuted", UIFont.Small)
        return y + h
    end
    local sel = list.picker ~= nil and list.picker.selectedValue ~= nil and r.value == list.picker.selectedValue
    local w = W.rowBg(list, y, item, sel, h)
    local tx = r.indented and 22 or 12
    local avail = math.max(0, w - tx - 14)
    local fitL = U.fit(r.label, avail, UIFont.Small)
    if r.sub and r.sub ~= "" then
        local fitS = U.fit(r.sub, avail, UIFont.Small)
        if fitL ~= r.label or fitS ~= r.sub then
            item.tooltip = item.tooltip or (r.label .. " <LINE> " .. r.sub) -- 列的文字在篩選重建前不變，串一次就好
        else
            item.tooltip = nil
        end
        U.text(list, fitL, tx, y + 4, sel and "accent" or "text", UIFont.Small)
        U.text(list, fitS, tx, y + fh + 6, "textMuted", UIFont.Small)
    else
        item.tooltip = fitL ~= r.label and r.label or nil
        U.text(list, fitL, tx, y + math.floor((h - fh) / 2), sel and "accent" or "text", UIFont.Small)
    end
    return y + h
end

function Picker:prerender()
    if self.anchor and self.anchor.isReallyVisible and not self.anchor:isReallyVisible() then
        self:dismiss("anchor")
        return
    end
    if self.search then
        -- 中文輸入法組字送出不觸發 onTextChange（家族 pitfalls UI 段）：每幀比對文字
        local q = self.search:getText()
        if q ~= self.query then
            self.query = q
            self:applyFilter()
        end
    end
    if SKIN and SKIN.solidFill then
        SKIN.solidFill(self, 0, 0, self.width, self.height, U.COL.surface, nil)
    else
        -- 退回時疊畫兩層 surface，避免浮層文字被後方表格透字干擾
        U.fill(self, 0, 0, self.width, self.height, "surface", nil)
        U.fill(self, 0, 0, self.width, self.height, "surface", nil)
    end
    U.border(self, 0, 0, self.width, self.height, "border", nil)
end

-- 點到外面就關。UIElement.java:1079-1104：子元件（搜尋框、清單）消費點擊時也會以內部座標呼叫父層 onMouseDownOutside，
-- 必須先排除落在自身範圍內的座標，否則點擊搜尋框會立刻把彈出選單關掉
function Picker:onMouseDownOutside(x, y)
    if x ~= nil and y ~= nil and x >= 0 and x < self.width and y >= 0 and y < self.height then return end
    self:dismiss("outside")
end

-- ---------------------------------------------------------------- 下拉選單（secondary 按鈕＋尾端箭頭，按下開 W.picker）
MVSC_Dropdown = MVSC_Button:derive("MVSC_Dropdown")
local Dropdown = MVSC_Dropdown

-- opts = { items = { { label, value, sub? } } | groups = { { title?, items } } | fn() -> groups,
--          value = 初始值, get = fn() -> 目前值（選用，每幀同步）, placeholder = "...",
--          target = 回呼物件, onChange = fn(target, value, dropdown),
--          search = bool|string, menuWidth = number, maxHeight = number, hint = string }
function W.dropdown(parent, x, y, w, h, opts)
    opts = opts or {}
    local d = Dropdown:new(x, y, w, h, "", nil, nil)
    d.width = w
    d.style = "secondary"
    d.trailIcon = "chevronDown"
    d.opts = opts
    d.target = d
    d.onclick = Dropdown.openMenu
    d.hint = opts.hint
    if opts.get then d.value = opts.get() else d.value = opts.value end
    d._synced = true
    d._shownVal = d.value
    d:setTitle(d:findLabel(d.value))
    d:initialise()
    d:instantiate()
    parent:addChild(d)
    return d
end

local function dropdownGroups(opts)
    if type(opts.groups) == "function" then return opts.groups() or {} end
    if opts.groups then return opts.groups end
    return { { items = opts.items or {} } }
end

function Dropdown:findLabel(value)
    local groups = dropdownGroups(self.opts)
    for _, g in ipairs(groups) do
        for _, it in ipairs(g.items or {}) do
            local iv = it[2]
            if iv == nil then iv = it.value end
            if iv == value then
                local lbl = it[1]
                if lbl == nil then lbl = it.label end
                return tostring(lbl or "")
            end
        end
    end
    return self.opts.placeholder or ""
end

function Dropdown:getValue()
    if self.opts.get then return self.opts.get() end
    return self.value
end

function Dropdown:setValue(value)
    self.value = value
    self._shownVal = value
    self._synced = true
    self:setTitle(self:findLabel(value))
end

function Dropdown:setItems(items)
    self.opts.items = items
    self.opts.groups = nil
    self:setTitle(self:findLabel(self:getValue()))
end

function Dropdown:setGroups(groups)
    self.opts.groups = groups
    self:setTitle(self:findLabel(self:getValue()))
end

function Dropdown:prerender()
    if self.opts.get then
        local v = self.opts.get()
        if not self._synced or v ~= self._shownVal then
            self.value = v
            self._shownVal = v
            self._synced = true
            self:setTitle(self:findLabel(v))
        end
    end
end

function Dropdown:onMouseUpOutside(x, y)
    self.pressed = false
    self._skipNextOpen = false
end

function Dropdown:openMenu()
    if self._skipNextOpen then
        self._skipNextOpen = false
        return
    end
    if self.activePicker then
        self.activePicker:dismiss("reopen")
    end
    local o = self.opts
    local dd = self
    local groups = dropdownGroups(o)
    local p
    p = W.picker(self:getAbsoluteX(), self:getAbsoluteY() + self.height + 4, groups, self, Dropdown.onPicked, {
        width = o.menuWidth or self.width,
        search = o.search,
        maxHeight = o.maxHeight,
        selected = self:getValue(),
        anchorTop = self:getAbsoluteY(),
        anchor = self,
        onClose = function(_, reason)
            if dd.activePicker == p then
                -- 點在按鈕本身而觸發 picker 關閉時，跳過緊接著的 mouseUp 重開
                if reason == "outside" then
                    local mx, my = getMouseX(), getMouseY()
                    local ax, ay = dd:getAbsoluteX(), dd:getAbsoluteY()
                    if mx >= ax and mx < ax + dd.width and my >= ay and my < ay + dd.height then
                        dd._skipNextOpen = true
                    end
                end
                dd.activePicker = nil
                dd.active = false
            end
        end,
    })
    self.activePicker = p
    self.active = true
end

function Dropdown:onPicked(value)
    self._skipNextOpen = false
    self:setValue(value)
    if self.opts.onChange then self.opts.onChange(self.opts.target, value, self) end
end

-- ---------------------------------------------------------------- 視窗外殼：圓角 surface、自繪標題列、可拖曳
MVSC_Window = ISPanel:derive("MVSC_Window")
local Window = MVSC_Window

function Window:new(x, y, w, h, title)
    local o = ISPanel:new(x, y, w, h)
    setmetatable(o, self)
    self.__index = self
    o.title = title
    o.background = false
    o.moveWithMouse = true
    o.headerH = math.max(48, U.fontH(UIFont.Medium) + 18)
    return o
end

function Window:createChildren()
    local cy = math.floor((self.headerH - 28) / 2)
    self.closeBtn = W.button(self, self.width - 44, cy, 32, 28, "", self, self.close, "ghost", "close")
end

function Window:prerender()
    U.fill(self, 0, 0, self.width, self.height, { r = 0.075, g = 0.075, b = 0.085, a = 0.97 })
    U.border(self, 0, 0, self.width, self.height, { r = 1, g = 1, b = 1, a = 0.12 })
    local x = 18
    if W.icon(self, "steeringwheel", x, math.floor((self.headerH - 20) / 2), 20, "text") then x = x + 30 end
    U.text(self, self.title or "", x, math.floor((self.headerH - U.fontH(UIFont.Medium)) / 2), "text", UIFont.Medium)
    if self.badge then
        local bh = W.badgeH()
        local by = math.floor((self.headerH - bh) / 2)
        local bw = getTextManager():MeasureStringX(UIFont.Small, self.badge) + 16 + (ICONS and 22 or 0)
        local bx = self.width - 60 - bw
        U.fill(self, bx, by, bw, bh, { r = 1, g = 1, b = 1, a = 0.06 }, "pill")
        local tx = bx + 8
        if W.icon(self, "shieldCheck", tx, by + math.floor((bh - 16) / 2), 16, "textMuted") then tx = tx + 22 end
        U.text(self, self.badge, tx, by + math.floor((bh - U.fontH(UIFont.Small)) / 2), "textMuted", UIFont.Small)
    end
end

function Window:close()
    self:removeFromUIManager()
end

-- ---------------------------------------------------------------- 清單多選（兩個分頁共用）
-- 點一下＝只選這列；Ctrl（或勾選框）＝加入／取消；Shift＝從錨點選到這列（Ctrl＋Shift 為追加範圍）。
-- 與原版 SeamEditorUI_TileList.lua:17-30 同一套修飾鍵語意。keys 是目前清單的可見順序。
local Sel = {}
Sel.__index = Sel

function W.selection()
    return setmetatable({ set = {}, anchor = nil }, Sel)
end

function Sel:has(k) return self.set[k] == true end

function Sel:count()
    local n = 0
    for _ in pairs(self.set) do n = n + 1 end
    return n
end

function Sel:keys()
    local out = {}
    for k in pairs(self.set) do out[#out + 1] = k end
    return M.sortSafe(out)
end

function Sel:clear()
    self.set, self.anchor = {}, nil
end

function Sel:only(k)
    self.set, self.anchor = { [k] = true }, k
end

function Sel:click(keys, i, toggle)
    local k = keys[i]
    if not k then return end
    local anchorAt
    if self.anchor then
        for j, x in ipairs(keys) do
            if x == self.anchor then anchorAt = j end
        end
    end
    if isShiftKeyDown() and anchorAt then
        if not isCtrlKeyDown() then self.set = {} end
        for j = math.min(anchorAt, i), math.max(anchorAt, i) do self.set[keys[j]] = true end
        return
    end
    if toggle or isCtrlKeyDown() then
        self.set[k] = (not self.set[k]) or nil
    else
        self.set = { [k] = true }
    end
    self.anchor = k
end

-- 表頭勾選框：全部已選就全取消，否則全選
function Sel:toggleAll(keys)
    local all = self:state(keys) == true
    for _, k in ipairs(keys) do self.set[k] = (not all) or nil end
end

-- keys 裡的選取狀態：false／"some"／true（給 W.checkbox 畫三態）
function Sel:state(keys)
    local n = 0
    for _, k in ipairs(keys) do
        if self.set[k] then n = n + 1 end
    end
    if n == 0 then return false end
    return n == #keys or "some"
end

-- 只保留 keys 內的選取（清單內容換了之後用）
function Sel:retain(keys)
    local keep = {}
    for _, k in ipairs(keys) do
        if self.set[k] then keep[k] = true end
    end
    self.set = keep
end

-- ---------------------------------------------------------------- 數字步進器：[－] 數值 [＋]，點數值可直接輸入
-- opts = { get = fn() → 數值或 nil（混合）, set = fn(v), step = fn(v, dir) → 新值, format = fn(v) → 文字,
--          title = 對話框標題, prompt = 對話框說明, tip = 滑過數值時的提示（選用，預設用 title） }
MVSC_Stepper = ISPanel:derive("MVSC_Stepper")
local Stepper = MVSC_Stepper

function W.stepper(parent, x, y, w, h, opts)
    local s = Stepper:new(x, y, w, h)
    s.opts = opts
    s.background = false
    s:initialise()
    s:instantiate()
    parent:addChild(s)
    return s
end

function Stepper:createChildren()
    local h = self.height
    self.minus = W.button(self, 0, 0, h, h, "-", self, Stepper.onStep, "secondary")
    self.minus.dir = -1
    self.plus = W.button(self, self.width - h, 0, h, h, "+", self, Stepper.onStep, "secondary")
    self.plus.dir = 1
    self.value = W.button(self, h + 4, 0, self.width - h * 2 - 8, h, "", self, Stepper.onInput, "value")
end

function Stepper:onStep(button)
    local v = self.opts.get()
    self.opts.set(self.opts.step(v, button.dir))
end

function Stepper:onInput()
    local o = self.opts
    local v = o.get()
    local init = v and U.numInput(v) or "1"
    W.dialog({ title = o.title, message = o.prompt, input = init, confirm = U.T("Ok"),
        onConfirm = function(text)
            if v and text == init then return end -- 沒改就不寫，免得設定檔裡更細的小數被輸入框的位數截掉
            local n = tonumber(text)
            if n and n >= 0 then o.set(n) end
        end })
end

function Stepper:prerender()
    local v = self.opts.get()
    self.value:setTitle(self.opts.format(v))
    self.value.hint = self.opts.tip or self.opts.title
end

-- ---------------------------------------------------------------- 自繪區域的提示框（原版 ISToolTip；擁有者隱藏時自己收起，ISToolTip.lua:58）
function W.tip(owner, text)
    local t = owner.mvscTip
    if text then
        if not t then
            t = ISToolTip:new()
            t:initialise()
            t:setOwner(owner)
            t:setAlwaysOnTop(true)
            -- 新建的 Java 元件預設可見（ISUIElement:getIsVisible 會先 instantiate，ISUIElement.lua:676-681）：
            -- 不先關掉，下面就不會 addToUIManager，第一次滑過時提示不出現
            t:setVisible(false)
            owner.mvscTip = t
        end
        if not t:getIsVisible() then
            t:addToUIManager()
            t:setVisible(true)
        end
        t.description = text
        fitTip(t, 1000)
        t:setDesiredPosition(getMouseX(), getMouseY() + 24)
    elseif t and t:getIsVisible() then
        t:setVisible(false)
        t:removeFromUIManager()
    end
end

-- 執行中改清單位置與高度：原版捲軸建立時 anchorBottom=true，setHeight 只標記 resizeDirty，
-- 若直接改 vscroll:setHeight(h)，下一幀 Java onResize 會把 dify 再加一次讓捲軸高度加倍（UIElement.java:1407-1409,1662-1666）；
-- 這裡先呼叫 javaObject:onResize() 結清 dify，再精準對齊捲軸座標與高度
function W.placeList(list, y, h)
    list:setY(y)
    list:setHeight(h)
    if list.javaObject then list.javaObject:onResize() end
    if list.vscroll then
        list.vscroll:setY(0)
        list.vscroll:setHeight(h)
        list.vscroll:setX(list.width - list.vscroll.width)
    end
end
