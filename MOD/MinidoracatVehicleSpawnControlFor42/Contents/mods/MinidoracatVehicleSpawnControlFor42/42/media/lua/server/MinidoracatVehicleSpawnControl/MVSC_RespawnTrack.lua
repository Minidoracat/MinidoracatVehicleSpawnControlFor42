-- MinidoracatVehicleSpawnControl 補車：玩家足跡（現實時間）。伺服器與單人跑；MP 客戶端在檔頭就返回。
--   每秒讀一次每位玩家的座標，把附近 NEAR 格內的 64×64 格（伺服器一次載入的 cell）記成現在的時間。時間取 getTimestamp()
--   （系統時鐘的秒數，LuaManager.java:9223-9225）：關服、PauseEmpty 暫停的時間照算，和日長設定無關。
--   每格三個時間：last＝最後一次有人、start＝這次來訪開始、prev＝這次來訪前最後一次有人；超過 GAP 秒沒人靠近就算來訪結束。
--   補車只問 quietBefore：「這次有人來之前，這一格空了多久」。單人的區塊要玩家走近才載入，那時這格已記成現在，所以不能只看 last。
--   只記有車位的格（T.lots，MVSC_Respawn 建好停車區索引時給），記了就一直留著：空多久都要認得出「有人去過」。原版 65,040 格裡只有
--   約 2,400 格有車位，所以檔案大小由停車場數量決定，不會越長越大。
--   紀錄只寫權威端 M.STORAGE_ROOT 下的 MinidoracatVehicleSpawnControl/respawn/<世界名>/tracker-a|b.txt（兩份輪流寫，檔頭檔尾帶代數，
--   寫到一半當機就讀另一份）。不放全域 ModData：任何登入的玩家都能要走整張全域表（GlobalModDataRequestPacket.java:15,32、
--   GlobalModData.java:171-205），這份紀錄等於全服玩家的行蹤。全域 ModData 只放隨機的世界識別碼，用來認出同名的另一個世界
--   （同一 cachedir 共用、不跟存檔回溯）。
if isClient() then return end
require "MinidoracatVehicleSpawnControl/MVSC_Server"

local M = MinidoracatVehicleSpawnControl
local S = M.Server
local T = {}
M.RespawnTrack = T

T.CELL = 64          -- 伺服器一次載入 64×64 格
T.NEAR = 88          -- 客戶端載入範圍最大約 ±87 格（GameServer.java:2836 把範圍夾在 12–20 個區塊寬）
T.GAP = 600          -- 秒：超過這麼久沒人靠近，這次來訪就算結束
T.MOVE = 16          -- 玩家移動這麼多格才重記
T.REMARK = 60        -- 秒：站著不動也每這麼久重記一次
T.SAVE_EVERY = 300   -- 秒
T.MODDATA = "MinidoracatVehicleSpawnControl_Respawn"
local HEADER = "# MinidoracatVehicleSpawnControl respawn tracker v1"

T.cells, T.refilled, T.marked = {}, {}, {}
T.lots = {}          -- [64×64 格鍵] = 真值：這一格有車位
T.lotsPartial = false -- 真＝有停車區沒能登記進索引，不在 T.lots 的格也可能有車位：已有的紀錄照記、不丟
T.pending = false    -- 真＝有補過的紀錄還沒寫進檔案
T.enabledAt = nil    -- 秒；nil＝沒在記（關閉中）
T.gen = 0

-- 足跡範圍可能跨過原點。拆鍵用 floor 的餘數；舊 Kahlua 的 % 對負數是負餘數。
function T.key(x, y) return x * 65536 + y end

function T.players()
    local out = {}
    if isServer() then
        if not T.serverStarted then return out end -- 開服前 getOnlinePlayers 會 NPE（GameServer.java:3585）
        local list = getOnlinePlayers()
        for i = 0, list:size() - 1 do out[#out + 1] = list:get(i) end
    else
        for i = 0, getNumActivePlayers() - 1 do
            local p = getSpecificPlayer(i)
            if p then out[#out + 1] = p end
        end
    end
    return out
end

local function touch(key, now)
    local c = T.cells[key]
    if not c then
        T.cells[key] = { last = now, start = now } -- 開啟後第一次有人來：沒有 prev
        return
    end
    if now - c.last > T.GAP then c.prev, c.start = c.last, now end -- 新的一次來訪
    c.last = now
end

function T.markAround(x, y, now)
    local C, R = T.CELL, T.NEAR
    for gx = math.floor((x - R) / C), math.floor((x + R) / C) do
        for gy = math.floor((y - R) / C), math.floor((y + R) / C) do
            local key = T.key(gx, gy)
            if T.lots[key] or (T.lotsPartial and T.cells[key]) then touch(key, now) end
        end
    end
end

-- 每秒一次：玩家移動 MOVE 格以上或滿 REMARK 秒才重記，每次最多 16 格
function T.tick(now)
    if not T.enabledAt then return end
    for _, p in ipairs(T.players()) do
        local id = isServer() and p:getUsername() or p:getPlayerNum()
        local x, y = p:getX(), p:getY()
        local m = T.marked[id]
        if not m or now - m.at >= T.REMARK or math.max(math.abs(x - m.x), math.abs(y - m.y)) >= T.MOVE then
            T.markAround(x, y, now)
            T.marked[id] = { x = x, y = y, at = now }
        end
    end
end

-- 這次有人來之前，這一格最後一次有人的時間；0＝沒有紀錄
local function seenBefore(c, now)
    if not c then return 0 end
    if now - c.last <= T.GAP then return c.prev or 0 end
    return c.last
end

-- 這一格在「這次有人來」之前空了幾秒。fromEnable＝開啟後（或重新開啟後）還沒有紀錄，只能從開啟那刻算；
-- 補過（或引擎剛生過車）的區塊從那刻重新計時，同一次來訪不會補第二次。
-- visited＝這次來訪之前有人來過；只看足跡，沒人去過的區塊評估過也會記成補過，不能當成有人去過
function T.quietBefore(cellKey, chunkKey, now)
    local c = T.cells[cellKey]
    local here = c ~= nil and now - c.last <= T.GAP
    local visitStart = here and c.start or now
    local seen = seenBefore(c, now)
    local before = math.max(seen, T.refilled[chunkKey] or 0)
    local fromEnable = before < T.enabledAt
    if fromEnable then before = T.enabledAt end
    return visitStart - before, fromEnable, seen > 0
end

-- 10 秒內存檔：專用伺服器關服不觸發 OnSave，等到下一次輪存前就重啟的話，這次補車會被忘掉、下次有人來又補一次
function T.markRefilled(chunkKey, now)
    T.refilled[chunkKey] = now
    T.savedAt = math.min(T.savedAt or 0, now - T.SAVE_EVERY + 10)
    T.pending = true
end

function T.count()
    local n = 0
    for _ in pairs(T.cells) do n = n + 1 end
    return n
end

-- ---------------------------------------------------------------- 開關
-- 關閉期間沒有紀錄：關閉就清空，再開啟時從頭記（enabledAt＝開啟的時間）
function T.setEnabled(on, now)
    if on and not T.enabledAt then
        T.enabledAt = now
        local born = {}
        for key in pairs(T.refilled) do born[key] = now end -- 只會有單人進場那批剛生成的區塊（關著進場就清空了）
        T.cells, T.refilled, T.marked = {}, born, {}
        T.save(now)
    elseif not on then
        T.cells, T.refilled, T.marked = {}, {}, {}
        if not T.enabledAt then return end
        T.enabledAt = nil
        T.save(now)
    end
end

-- ---------------------------------------------------------------- 存檔
local function parse(text)
    if not text then return nil end
    local lines = {}
    for line in string.gmatch(text, "[^\n]+") do lines[#lines + 1] = line end
    if lines[1] ~= HEADER or #lines < 3 then return nil end
    local head = lines[2]
    local gen, world, enabled, age = string.match(head, "^gen=(%d+) world=(%S+) enabledAt=(%d+) savedAt=%d+ worldAge=([%d%.]+)$")
    if not gen or not tonumber(age) or lines[#lines] ~= "end gen=" .. gen then return nil end
    local d = { gen = tonumber(gen), world = world, enabledAt = tonumber(enabled),
        worldAge = tonumber(age), cells = {}, refilled = {}, cellCount = 0, refillCount = 0 }
    local function savedKey(x, y)
        local n = tonumber(y)
        if n < 0 then n = n + 65536 end
        return T.key(tonumber(x), n)
    end
    for i = 3, #lines - 1 do
        local line = lines[i]
        local cx, cy, last, start, prev = string.match(line, "^c (%-?%d+) (%-?%d+) (%d+) (%d+) (%d+)$")
        if cx then
            local c = { last = tonumber(last), start = tonumber(start) }
            if tonumber(prev) > 0 then c.prev = tonumber(prev) end
            d.cells[savedKey(cx, cy)] = c
            d.cellCount = d.cellCount + 1
        else
            local wx, wy, at = string.match(line, "^r (%-?%d+) (%-?%d+) (%d+)$")
            if not wx then return nil end
            d.refilled[savedKey(wx, wy)] = tonumber(at)
            d.refillCount = d.refillCount + 1
        end
    end
    return d
end

local function worldAge()
    return getGameTime():getWorldAgeHours()
end

function T.save(now)
    if not T.dir then return end
    T.savedAt = now
    local nextGen = T.gen + 1
    local gen = string.format("%.0f", nextGen)
    local lines = { HEADER, "gen=" .. gen .. " world=" .. T.worldId .. string.format(" enabledAt=%.0f savedAt=%.0f worldAge=%.2f",
        T.enabledAt or 0, now, worldAge()) }
    local drop = {}
    for key, c in pairs(T.cells) do
        if not T.lots[key] and not T.lotsPartial then drop[#drop + 1] = key -- 舊版記的沒有車位的格
        else
            local x = math.floor(key / 65536)
            lines[#lines + 1] = string.format("c %.0f %.0f %.0f %.0f %.0f", x, key - x * 65536, c.last, c.start, c.prev or 0)
        end
    end
    for _, key in ipairs(drop) do T.cells[key] = nil end
    drop = {}
    for key, at in pairs(T.refilled) do
        local x = math.floor(key / 65536)
        local y = key - x * 65536
        -- 之後又有人來過、走了：quietBefore 只會看更晚的足跡，這筆用不到了。不能照門檻丟：同一次來訪待得比門檻久時還要靠它擋第二次
        if at <= seenBefore(T.cells[T.key(math.floor(x / 8), math.floor(y / 8))], now) then drop[#drop + 1] = key
        else
            lines[#lines + 1] = string.format("r %.0f %.0f %.0f", x, y, at)
        end
    end
    for _, key in ipairs(drop) do T.refilled[key] = nil end
    drop = {}
    for id, m in pairs(T.marked) do
        if now - m.at > 3600 then drop[#drop + 1] = id end
    end
    for _, id in ipairs(drop) do T.marked[id] = nil end
    local footer = "end gen=" .. gen
    lines[#lines + 1] = footer
    lines[#lines + 1] = ""
    local path = T.dir .. (nextGen % 2 == 0 and "tracker-a.txt" or "tracker-b.txt")
    local text = table.concat(lines, "\n")
    if S.writeText(path, text) and S.verifyFooter(path, #text - #footer - 1, footer) then
        T.gen, T.pending = nextGen, false
    else
        print(M.LOG .. "respawn: failed to verify " .. path .. "; keeping previous generation")
    end
end

-- 第一個 tick 才做（世界時間與全域 ModData 都已載入）：認世界、讀兩份紀錄中較新且完整的那份
function T.init()
    if T.dir then return end
    local world = tostring(getWorld():getWorld() or "world")
    local dir = "MinidoracatVehicleSpawnControl/respawn/" .. string.gsub(world, "[^%w%-_]", "_") .. "/"
    local paths = { dir .. "tracker-a.txt", dir .. "tracker-b.txt" }
    local files, fromOld = S.readGroup(dir, paths, nil)
    if not files then return end
    local best, file
    for _, path in ipairs(paths) do
        local d = parse(files[path])
        if d and (not best or d.gen > best.gen) then best, file = d, string.sub(path, #dir + 1) end
    end
    if not best and (files[paths[1]] or files[paths[2]]) then
        print(M.LOG .. "respawn: no complete tracker in " .. dir .. "; tracking suspended")
        return
    end
    if fromOld and not S.copyLegacy(dir, paths, files, fromOld) then return end
    T.dir = dir
    local md = ModData.getOrCreate(T.MODDATA)
    if type(md.worldId) ~= "string" then md.worldId = string.format("%.0f-%d", getTimestampMs(), ZombRand(1000000)) end
    T.worldId = md.worldId
    if not best then return end
    T.gen = best.gen
    if best.world ~= T.worldId then
        print(M.LOG .. "respawn: tracker file " .. file .. " belongs to another world with the same name, starting fresh")
        return
    end
    if best.enabledAt == 0 then return end -- 存檔時是關閉的
    -- 世界在沒有記錄的情況下跑過（MOD 拿掉一陣子又裝回）：那段時間的足跡不知道，從頭記。
    -- 容許兩次存檔間隔換成遊戲時間再加 1 小時（正常重開服時最後一次存檔到關服之間也會走一點遊戲時間）
    local slack = T.SAVE_EVERY * 2 / 60 * 24 / getGameTime():getMinutesPerDay() + 1
    local gap = worldAge() - best.worldAge
    if gap > slack then
        print(M.LOG .. string.format("respawn: world ran %.1f game hours without tracking, starting fresh", gap))
        return
    end
    for key, at in pairs(T.refilled) do best.refilled[key] = at end -- 單人進場那批新區塊比讀檔早
    T.enabledAt, T.cells, T.refilled = best.enabledAt, best.cells, best.refilled
    print(M.LOG .. "respawn: tracker loaded " .. best.cellCount .. " cells, " .. best.refillCount .. " refilled chunks ("
        .. file .. ", gen " .. best.gen .. ")")
end

Events.OnServerStarted.Add(function() T.serverStarted = true end)
