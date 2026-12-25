local ADDON, ns = ...

-- Places learned in play: service windows, talk options, a guard's answers and titled NPCs teach
-- who stands where and what they offer, for the whole account. Each place is saved as one string.
local M = {}
ns.Seen = M

M.MAX, M.SAME, M.SPOTS, M.CELL, M.TWICE, M.ASKED, M.PASSED = 1000, 150, 4, 40, 1, 120, 500
M.WIDTH = 22    -- a record of the shipped list (tools/trainers/FORMAT.md)
M.stamp = 0     -- moves at every change of the store: Lookup's answers are made again (5.6)

local find, sub, match, gmatch, gsub, format = string.find, string.sub, string.match, string.gmatch, string.gsub, string.format
local floor, huge = math.floor, math.huge
local Env = ns.Env
-- From `Enum.PlayerInteractionType` to the kind it teaches. 67 and 68 are bank windows. 62 is left
-- out, because as a window type it is not the barber's chair.
local TAUGHT = { [5] = 5, [7] = 7, [8] = 8, [10] = 10, [17] = 17, [20] = 20, [21] = 21, [22] = 22, [23] = 23,
    [24] = 24, [67] = 8, [68] = 8 }
-- Kinds that need no NPC and are kept by their spot: a guild vault, a mailbox, a barber's chair.
local SPOT = { [10] = true, [17] = true, [62] = true }
local FIELDS = "%s;%d;%d;%d;%d;%d;%d;%d;%d;%d;%d;%s;%s"
-- `f`: the fields of the record read last: kinds, class, faction, landmass, x, y, uiMap, q (2 a
-- window, 1 a guard's answer, 0 a sighting), times seen, last seen, build, title, name.
local f, keys, classWord, named = {}, {}, false, false
local lastKind, lastT = false, -huge
-- `said`: the options of the open talk window, by `orderIndex` and by 1e6 + `gossipOptionID`.
-- `asked` and `before`: the last two chosen. `pMap` to `pY`: the point shown when `asked` was
-- chosen, so that only a new one counts as its answer.
local said, talker, asked, before, asker, askedT = {}, false, false, false, false, -huge
local pMap, pName, pX, pY, aMap = false, false, false, false, false
-- Creatures looked at this session that teach nothing, so that a second look costs nothing.
local passed, nPassed = {}, 0

local function Hidden(v) return issecretvalue(v) or v == nil end
local function Text(v) if not Hidden(v) and type(v) == "string" and v ~= "" then return (gsub(v, ";", ",")) end end
local function Int(v, lo, hi) return type(v) == "number" and not issecretvalue(v) and v % 1 == 0 and v >= lo and v <= hi end

-- Reads a saved string into `f`, which the next call overwrites.
local function Read(s)
    if type(s) ~= "string" then return false end
    local n, at = 0, 1
    repeat
        local e = find(s, ";", at, true)
        n = n + 1
        if n > 13 then return false end
        f[n] = sub(s, at, e and e - 1 or -1)
        at = e and e + 1
    until not at
    if n ~= 13 then return false end
    for i = 2, 11 do
        f[i] = tonumber(f[i])
        if not f[i] then return false end
    end
    return true
end
-- `Load` drops whatever `Valid` refuses, so a bad record must never replace a good one.
local Valid, vClasses, vMaps = nil, {}, {}
local function Write(store, key)
    local s = format(FIELDS, f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8], f[9], f[10], f[11], f[12], f[13])
    if Valid(key, s, vClasses, vMaps) then M.stamp, store[key] = M.stamp + 1, s end
end

local LEARNABLE = { [5] = true, [6] = true, [7] = true, [8] = true, [10] = true, [17] = true, [20] = true, [21] = true,
    [22] = true, [23] = true, [24] = true, [62] = true, [0] = true, [82] = true }
-- Keys: a creature's ID plus 1e7 for each further spot, "k:" and a cell for a place without an ID,
-- "g:" for a guard's answer. Kinds: 0 is a titled NPC and 82 a named place, "r" marks a merchant
-- who repairs and "p" a profession trainer.
local function Known(cache, fn, v)
    local ok = cache[v]
    if ok == nil then ok = fn(v) ~= nil; cache[v] = ok end
    return ok
end
function Valid(key, s, classes, maps)
    if not (Read(s) and (Int(key, 1, M.SPOTS * 1e7 - 1) or type(key) == "string" and find(key, "^[kg]:"))) then
        return false
    end
    for part in gmatch(f[1], "[^.]+") do
        local k, mark = match(part, "^(%d+)([rp]?)$")
        k = tonumber(k)
        if not (k and LEARNABLE[k] and (mark == "" or mark == "r" and k == 5 or mark == "p" and k == 7)) then return false end
    end
    return f[1] ~= "" and (f[2] == 0 or Int(f[2], 1, 31) and Known(classes, C_CreatureInfo.GetClassInfo, f[2]))
        and Int(f[3], 0, 2) and Int(f[4], 0, 1e5) and Env.HasCompanion(f[4]) and Int(f[5], -4e4, 4e4) and Int(f[6], -4e4, 4e4)
        and Int(f[7], 1, 1e6) and Known(maps, Env.MapName, f[7]) and Int(f[8], 0, 2) and Int(f[9], 1, 1e9) and Int(f[10], 0, 1e11)
        and Int(f[11], 0, 1e9)
end

-- A full store loses its oldest sighting first, then guards' answers, then windows.
local QT = "^[^;]*;[^;]*;[^;]*;[^;]*;[^;]*;[^;]*;[^;]*;(%d);[^;]*;(%d+);"
local function Evict(store)
    local low, old, key = huge, huge, nil
    for k, s in pairs(store) do
        local q, t = match(s, QT)
        q, t = tonumber(q), tonumber(t)
        if q and (q < low or q == low and t < old) then low, old, key = q, t, k end
    end
    if key ~= nil then store[key], M.stamp = nil, M.stamp + 1 end
end
local function Count(store)
    local n = 0
    for _ in pairs(store) do n = n + 1 end
    return n
end

function M.Load()
    local store, classes, maps = ns.Ledger.Seen(), {}, {}
    for key, s in pairs(store) do
        if not Valid(key, s, classes, maps) then store[key] = nil end
    end
    for _ = M.MAX + 1, Count(store) do Evict(store) end
    M.stamp = M.stamp + 1
end

-- Line 2 of an NPC's tooltip is its title only when line 3 is its level; else line 2 is the level.
-- This client does not type that line, so its text is compared with `TOOLTIP_UNIT_LEVEL` too.
local function Level(line, T, lead)
    local text = line and line.leftText
    if not line or Hidden(line.type) or Hidden(text) then return false end
    return line.type == T.UnitLevel or lead ~= "" and type(text) == "string" and sub(text, 1, #lead) == lead
end
local function Title(unit)
    local data = C_TooltipInfo.GetUnit(unit)
    local lines, T = data and data.lines, Enum.TooltipDataLineType
    local two, lead = type(lines) == "table" and lines[2], match(TOOLTIP_UNIT_LEVEL or "", "^[^%%]*")
    if not two or Hidden(two.type) or two.type ~= T.None then return end
    if not Level(two, T, lead) and Level(lines[3], T, lead) then return Text(two.leftText) end
end

-- The class whose name begins a word of the title: other languages go on from it ("Paladinlehrer", "Maître des paladins").
local function Class(title)
    if not classWord then
        classWord = {}
        for id = 1, 15 do
            local info = C_CreatureInfo.GetClassInfo(id)
            if info and Text(info.className) then classWord[id] = " " .. ns.Find.Fold(info.className) end
        end
    end
    local folded = title and " " .. ns.Find.Fold(title) .. " "
    for id, w in pairs(folded and classWord or {}) do
        if find(folded, w, 1, true) then return id end
    end
    return 0
end
-- Other services named in the title, such as ".20" for an innkeeper met at her goods.
local function Named(title, k)
    named = named or { 8, MINIMAP_TRACKING_BANKER, 20, MINIMAP_TRACKING_INNKEEPER, 21, MINIMAP_TRACKING_AUCTIONEER,
        22, MINIMAP_TRACKING_STABLEMASTER, 23, MINIMAP_TRACKING_BATTLEMASTER }
    local out, folded = "", " " .. ns.Find.Fold(title or "") .. " "
    for i = 1, 9, 2 do
        local w = named[i + 1]
        if named[i] ~= k and w and find(folded, " " .. ns.Find.Fold(w) .. " ", 1, true) then out = out .. "." .. named[i] end
    end
    return out
end

-- A kind seen again without its mark keeps the mark, because a talk window cannot tell it. Kind 0,
-- a titled NPC, goes once a service is known.
local function Join(old, new)
    local out, has = "", "." .. gsub(new, "%a", "") .. "."
    for part in gmatch(new, "[^.]+") do
        local k = match(part, "^%d+")
        out = out .. "." .. (part == k and match("." .. old .. ".", "%.(" .. k .. "%a?)%.") or part)
    end
    for part in gmatch(old, "[^.]+") do
        if part ~= "0" and not find(has, "." .. match(part, "^%d+") .. ".", 1, true) then out = out .. "." .. part end
    end
    return sub(out, 2)
end

-- A creature seen within `SAME` yards of one of its known spots updates that record. Else it takes
-- the first free of its `SPOTS` records, or the oldest. A place without an ID has its own `key`.
local function Store(kinds, id, key, name, title, m, x, y, uiMap, q, again)
    local store, fresh = ns.Ledger.Seen(), false
    if id then
        local near, free, oldest, oldT = M.SAME * M.SAME, nil, nil, huge
        for s = 0, M.SPOTS - 1 do
            local spot = id + 1e7 * s
            if Read(store[spot]) then
                local d = f[4] == m and (f[5] - x) ^ 2 + (f[6] - y) ^ 2 or huge
                if d <= near then near, key = d, spot end
                if f[10] < oldT then oldest, oldT = spot, f[10] end
            elseif not free then
                free = spot
            end
        end
        fresh = not key
        key = key or free or oldest
    end
    local faction, now = select(3, Env.Character()), Env.Now()
    if not fresh and Read(store[key]) then
        f[1], f[3], f[9] = Join(f[1], kinds), f[3] == faction and faction or 0, f[9] + (again and 0 or 1)
    else
        if store[key] == nil and Count(store) >= M.MAX then Evict(store) end
        f[1], f[2], f[3], f[9], f[12], f[13] = kinds, 0, faction, 1, "", ""
    end
    f[4], f[5], f[6], f[7], f[8], f[10] = m, floor(x + 0.5), floor(y + 0.5), uiMap, q, floor(now)
    f[11], f[12], f[13] = tonumber(match(Env.Build(), "(%d+)$")) or 0, title or f[12], name or f[13]
    if find("." .. f[1], ".7", 1, true) then f[2] = find("." .. f[1] .. ".", ".7p.", 1, true) and 0 or Class(f[12]) end
    Write(store, key)
end

local function Here()
    local env = Env.Read()
    if env.ok and not (env.instance or env.taxi or ns.Senses.carried) and env.uiMap then return env end
end
local function Cell(k, env) return format("k:%d:%d:%d:%d", k, env.landmass, floor(env.x / M.CELL), floor(env.y / M.CELL)) end
-- One window can send two events, as a trainer's does, which count as one observation.
local function Again(k, now)
    local again = k == lastKind and now - lastT < M.TWICE
    lastKind, lastT = k, now
    return again
end
-- The "npc" unit can also be a game object, such as a mailbox. A hidden ID is nil.
local function Creature() return not UnitIsGameObject("npc") and UnitExists("npc") and not UnitPlayerControlled("npc") end
local function Who(unit)
    local id = UnitCreatureID(unit)
    if Hidden(id) or not Int(id, 1, 1e7 - 1) then id = nil end
    return id, Text(UnitName(unit)), Title(unit)
end

-- `kind` is an interaction type, or with `direct` already a kind. A pet trainer's window opens on
-- the pet, anywhere, so it teaches no place.
function M.Window(kind, direct)
    local k = not Hidden(kind) and (direct and kind or TAUGHT[kind])
    local env = k and Here()
    if not env or k == 7 and C_Trainer.GetTrainerType() == Enum.TrainerType.Pet then return end
    local again, creature = Again(k, env.now), Creature()
    if not (creature or SPOT[k]) then return end
    local id, name, title
    if creature then id, name, title = Who("npc") end
    local mark = k == 5 and CanMerchantRepair() and "r" or k == 7 and IsTradeskillTrainer() and "p" or ""
    Store(k .. mark .. Named(title, k), id, not id and Cell(k, env), name, title, env.landmass, env.x, env.y, env.uiMap, 2, again)
end

-- The point that a guard's answer shows on the map: map, name, x, y.
local function Point()
    local map = C_Map.GetBestMapForUnit("player")
    for _ = 0, 4 do
        if Hidden(map) or not Int(map, 1, 1e6) then return end
        local id = C_GossipInfo.GetPoiForUiMapID(map)
        local info = not Hidden(id) and id and C_GossipInfo.GetPoiInfo(map, id)
        local pos, name = info and info.position, info and Text(info.name)
        if pos and name and not (Hidden(pos.x) or Hidden(pos.y)) then return map, name, pos.x, pos.y end
        local up = C_Map.GetMapInfo(map)
        map = up and up.parentMapID
    end
end

-- The client goes on showing the last answer's point for minutes. So only a point unlike the one at
-- the choice, on the same map and within `ASKED` seconds, is its answer.
function M.Guard()
    if not asked or Env.Now() - askedT > M.ASKED then asked = false return end
    local map, name, x, y = Point()
    if not map or map == pMap and name == pName and x == pX and y == pY then return end
    local at = C_Map.GetBestMapForUnit("player")
    if Hidden(at) or Hidden(aMap) or at ~= aMap then asked = false return end
    pMap, pName, pX, pY = map, name, x, y
    local text, other = asked, before
    asked, before = false, false
    local m, wx, wy = Env.MapToWorld(map, x, y)
    if not (m and Here()) then return end
    local k, prof = ns.Finder.Names(text)
    if not k and other then k, prof = ns.Finder.Names(other) end
    local kinds = (k or 82) .. (prof and "p" or "")
    local key = k == 7 and not prof and Class(text) > 0 and "7." .. Class(text) or kinds
    Store(kinds, nil, format("g:%d:%s:%s", map, key, name), name, text, m, wx, wy, map, 1)
end

-- An option's icon tells the service behind it, so an NPC is learned from its talk window alone.
-- The point is read when the window closes too, because it may be a guard's answer.
function M.Talk(closed)
    for k in pairs(said) do said[k] = nil end
    talker = false
    local creature = not closed and Creature()
    if creature then
        local kinds, icons = "", ns.Gazetteer.icons
        for _, o in ipairs(C_GossipInfo.GetOptions() or {}) do
            local text, icon, i, id = Text(o.name), o.overrideIconID or o.icon, o.orderIndex, o.gossipOptionID
            if text and Int(i, 0, 1e5) then said[i] = text end
            if text and Int(id, 0, 1e7) then said[1e6 + id] = text end
            local k = not Hidden(icon) and icons[icon]
            if k and not find(kinds .. ".", "." .. k .. ".", 1, true) then kinds = kinds .. "." .. k end
        end
        local id, name, title = Who("npc")
        talker = id or true
        local env, k = kinds ~= "" and Here(), tonumber(match(kinds, "%d+"))
        if env then Store(sub(kinds, 2), id, not id and Cell(k, env), name, title, env.landmass, env.x, env.y, env.uiMap, 2, Again(-k, env.now)) end
    end
    M.Guard()
end

-- The hook runs before the server answers, so the point read here is still the old one. `before` is
-- the question that led to this list of options, such as "Class Trainer".
function M.Chose(option, byIndex)
    local text = not Hidden(option) and type(option) == "number" and said[byIndex and option or 1e6 + option]
    if not text then return end
    local now, listed = Env.Now(), false
    for _, s in pairs(said) do listed = listed or s == asked end
    before = not listed and asked and talker == asker and now - askedT <= M.ASKED and asked
    asked, asker, askedT = text, talker, now
    pMap, pName, pX, pY = Point()
    aMap = C_Map.GetBestMapForUnit("player")
end

-- A friendly NPC with a title, or a service in its name, is noted at the player's own spot. Any
-- other is passed over for the session.
local function Pass(id)
    if nPassed >= M.PASSED then passed, nPassed = {}, 0 end
    passed[id], nPassed = true, nPassed + 1
end
function M.Sight(unit)
    local id = UnitCreatureID(unit)
    if Hidden(id) or passed[id] or not Int(id, 1, 1e7 - 1) then return end
    local store = ns.Ledger.Seen()
    if store[id] or store[id + 1e7] or store[id + 2e7] or store[id + 3e7] then return end
    local react = UnitReaction(unit, "player")
    if Hidden(react) then return elseif react < 4 or UnitPlayerControlled(unit) then return Pass(id) end
    local env = Here()
    if not env then return end
    local _, name, title = Who(unit)
    local k, prof = ns.Finder.Names(title)
    if not k then k, prof = ns.Finder.Names(name) end
    if not (k or title) then return Pass(id) end
    Store(k and k .. (prof and "p" or "") or "0", id, nil, name, title, env.landmass, env.x, env.y, env.uiMap, 0)
end

-- `fn` may pause its job, so the keys are taken first and each record is read just before the call.
function M.Each(fn)
    local store, n = ns.Ledger.Seen(), 0
    for k in pairs(store) do n = n + 1; keys[n] = k end
    for i = 1, n do
        local key = keys[i]
        keys[i] = nil
        if Read(store[key]) then
            local class, faction, m, x, y, uiMap, q = f[2], f[3], f[4], f[5], f[6], f[7], f[8]
            local title, name = f[12] ~= "" and f[12] or nil, f[13] ~= "" and f[13] or nil
            for part in gmatch(f[1], "[^.]+") do
                local kind, mark = match(part, "^(%d+)(%a?)$")
                kind = tonumber(kind)
                fn(kind == 0 and 80 or kind, kind == 7 and class or 0, mark, faction, m, x, y, uiMap, q, title, name)
            end
        end
    end
end

-- The shipped list's trainers and keepers of inns, banks and auction houses, as `Each` gives
-- records, with `q` -1. One whose own window has opened on that landmass is left out. `ty`: 0 a
-- keeper, whose kind is `what`, 1 a class trainer, 2 a profession trainer, 3 another trainer.
function M.Listed(fn, fmt, classes, skills)
    local R, U, C = ns.Trainers, ns.Bytes.U, ns.Bytes.C
    local s, store = R.entries, ns.Ledger.Seen()
    for o = 1, #s, M.WIDTH do
        local id, mt, what = U(s, o, 3), U(s, o + 3, 1), U(s, o + 16, 2)
        local m, ty, known = (mt - mt % 16) / 16, (mt - mt % 4) / 4 % 4, false
        for k = 0, M.SPOTS - 1 do
            known = known or Read(store[id + 1e7 * k]) and f[4] == m and f[8] > 0
                and find("." .. f[1] .. ".", "%." .. (ty == 0 and what or 7) .. "%a?%.") ~= nil
        end
        if not known then
            local named = ty == 1 and classes[what] or ty == 2 and skills[what]
            fn(ty == 0 and what or 7, ty == 1 and what or 0, ty == 2 and "p" or "", mt % 4, m, C(s, o + 4), C(s, o + 7), U(s, o + 13, 3), -1,
                ty > 0 and (named and format(fmt, named) or R.titles[U(s, o + 18, 2)] or "") or nil, R.names[U(s, o + 20, 2)], U(s, o + 10, 3))
        end
    end
end

-- Kinds, faction, landmass, x, y, uiMap, q, title and name. The last two are nil when empty.
function M.Record(key)
    if Read(ns.Ledger.Seen()[key]) then
        return f[1], f[3], f[4], f[5], f[6], f[7], f[8], f[12] ~= "" and f[12] or nil, f[13] ~= "" and f[13] or nil
    end
end

function M.Count()
    local n = 0
    for _, s in pairs(ns.Ledger.Seen()) do if Read(s) then n = n + 1 end end
    return n
end
