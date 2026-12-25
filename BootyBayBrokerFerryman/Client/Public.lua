local ADDON, ns = ...

-- The global `Ferryman`, which other addons call. Every argument is checked, the calls of a frame
-- are applied on the next one, and a trip that the player started is never replaced.
local M = {}
ns.Public = M

local Env, Driver, Lookup, Marks = ns.Env, ns.Driver, ns.Lookup, ns.Marks
local OWN = { hand = true, pin = true, corpse = true }     -- the player's, and the run to their body
-- No addon may call itself by these: also RestedXP's, followed, and a reserved name that no trip has.
local TAKEN = { hand = true, pin = true, corpse = true, guide = true, restore = true }
local LEADING = { walking = true, waiting = true, riding = true }
local pending, queued, listeners = false, false, {}
local last = {}         -- per source, the last call the Driver took: the same one again changes nothing
local trip, lastDest, lastId, lastState, lastAt = nil, false, 0, "idle", 0
-- For the side trail, the loop and the arrow, which share one timer: the call and the stop that
-- wait for the next frame, and the last call taken from each source.
local sideCall, sideStop, sideQueued, sideLast, WHOLE = false, false, false, {}, 2 ^ 31 - 1
-- `loopOn`: the call whose loop is drawn now.
local loopCall, loopStop, loopLast, loopOn = false, false, {}, false
-- `arrowWait` and `arrowSpare` take turns, so that a call made while a frame's calls are applied
-- does not change the one being read.
local arrowCall, arrowStop = false, false
local arrowWait, arrowSpare = { uiMap = 0, x = 0, y = 0, source = "" }, { uiMap = 0, x = 0, y = 0, source = "" }

-- A secret value raises in a compare, a sum or as a key, so every argument is tested for one first.
local Secret = issecretvalue
local function Hidden(a, b, c, d, e) return Secret(a) or Secret(b) or Secret(c) or Secret(d) or Secret(e) end

local function Frozen(t)
    return setmetatable({}, { __index = t, __metatable = false,
        __newindex = function() error("Ferryman: read-only", 2) end })
end
local function Mine()
    local dest = Driver.Snapshot().dest
    return dest and OWN[dest.source] or false
end

local function Same(a, uiMap, x, y, title)
    return a and a.uiMap == uiMap and a.x == x and a.y == y and a.title == title
end
-- Only the last call of a frame counts. The player may have started a trip since then, so `Mine` is
-- asked again.
local function Apply()
    local call = pending
    pending, queued = false, false
    if call.stop then
        last[call.source] = nil
        Driver.Stop(call.source)
    elseif not Mine() and not Same(last[call.source], call.uiMap, call.x, call.y, call.title) then
        local held = Driver.Snapshot().dest and Driver.Snapshot().dest.source     -- another source's trip replaced: its
        local ok, why = Driver.Go("point", 0, call.uiMap, call.x, call.y, call.title, call.source)
        if ok and held and held ~= call.source then last[held] = nil end           -- next Go is a fresh request (141)
        if ok or why ~= "E_NOPLACE" then last[call.source] = call end
    end
end
local function Queue(call)
    pending = call
    if not queued then
        queued = true
        Env.After(0, Apply)
    end
end

-- The map is a whole number that the client can take, and the source none of Ferryman's own.
-- Checked before any client call.
local function Theirs(uiMapID, source)
    return type(uiMapID) == "number" and uiMapID >= 1 and uiMapID <= WHOLE and uiMapID % 1 == 0
        and type(source) == "string" and source ~= "" and #source <= 32 and not TAKEN[source]
end

local function Go(uiMapID, x, y, title, source)
    if Hidden(uiMapID, x, y, title, source) then return false end
    local numbers = type(x) == "number" and type(y) == "number" and x >= 0 and x <= 1 and y >= 0 and y <= 1
    if not (numbers and Theirs(uiMapID, source)) then return false end
    if title ~= nil and not (type(title) == "string" and not title:find("[%z\1-\31\127|]")) then return false end
    title = title ~= "" and title and Driver.Title(title) or nil
    if Mine() then return false end
    -- The same call again is no new request: an addon may ask every frame, and a trip that has
    -- ended does not come back.
    if not (pending and pending.source == source) and Same(last[source], uiMapID, x, y, title) then return true end
    if not C_Map.GetMapInfo(uiMapID) or not Env.MapToWorld(uiMapID, x, y) then return false end
    Queue({ uiMap = uiMapID, x = x, y = y, title = title, source = source })
    return true
end
-- A trip of that source which a detour or the run to the body has set aside.
local function Aside(d, source)
    d = d and d.resume
    while d and d.source ~= source do d = d.resume end
    return d
end
local function Stop(source)
    if Secret(source) then return false end
    local dest = Driver.Snapshot().dest
    local theirs = (dest and dest.source == source) or (pending and not pending.stop and pending.source == source)
        or last[source] or Aside(dest, source)
    if type(source) ~= "string" or TAKEN[source] or not theirs then return false end
    Queue({ stop = true, source = source })
    return true
end

-- Called under `pcall`, because a secret value among the points raises. Counting the pairs against
-- `#p` finds holes and other keys.
local function Judge(p)
    local n, count = type(p) == "table" and #p or 0, 0
    if n < 6 or n > 4000 or n % 2 == 1 then return false end
    for k, v in pairs(p) do
        count = count + 1
        if not (type(k) == "number" and k % 1 == 0 and k >= 1 and k <= n and type(v) == "number" and v >= 0
            and v <= 1) then return false end
    end
    return count == n
end
local function Points(p) local ok, good = pcall(Judge, p); return ok and good end

-- A frame's stops are applied before its calls, so `SideStop` and then `Side` start the side trail
-- again. Each is applied on its own, so that an error in one leaves the rest.
local function LoopStop(source) if Driver.LoopStop(source) then loopOn = false end end
local function SideSet(call)
    if Same(sideLast[call.source], call.uiMap, call.x, call.y) then return end
    local ok, why = Driver.Side(call.uiMap, call.x, call.y, call.source)
    call.nodata = why == "nodata"
    if ok or why ~= "E_NOPLACE" then sideLast[call.source] = call end
end
local function LoopSet(call)
    if not Points(call.points) then return end      -- judged again: its caller may have changed it since
    local ok, why = Driver.Loop(call.uiMap, call.points, call.source)
    if ok then loopOn = call end
    if ok or why ~= "E_NOPLACE" then loopLast[call.source] = call end
end
-- A new arrow replaces the old one, so a stop of the same frame counts only when no new one was
-- taken. The arrow is never gone in between.
local function ArrowApply(stop, call)
    if not (call and Driver.Arrow(call.uiMap, call.x, call.y, call.source)) and stop then Driver.ArrowStop(stop) end
end
local function Guard(fn, a, b) local ok, err = pcall(fn, a, b); if not ok then geterrorhandler()(err) end end
local function SideApply()
    local stop, call, lstop, lcall, astop, acall = sideStop, sideCall, loopStop, loopCall, arrowStop, arrowCall
    sideStop, sideCall, loopStop, loopCall, arrowStop, arrowCall, sideQueued = false, false, false, false, false, false, false
    if acall then arrowWait, arrowSpare = arrowSpare, arrowWait end
    if stop then Guard(Driver.SideStop, stop) end
    if lstop then Guard(LoopStop, lstop) end
    if call then Guard(SideSet, call) end
    if lcall then Guard(LoopSet, lcall) end
    if astop or acall then Guard(ArrowApply, astop, acall) end
end
local function SideQueue() if not sideQueued then sideQueued = true; Env.After(0, SideApply) end end
local function Side(uiMapID, x, y, source)
    if Hidden(uiMapID, x, y, source) then return false end
    local numbers = type(x) == "number" and type(y) == "number" and x >= 0 and x <= 1 and y >= 0 and y <= 1
    if not (numbers and Theirs(uiMapID, source)) then return false end
    -- The same call again tells whether its side trail still stands. One refused because the
    -- walking data was not loaded is forgotten, and so tried again, once it is.
    local l = sideLast[source]
    if l and l.nodata and ns.Ground.Has(l.m) then sideLast[source], l = nil, nil end
    if Same(l, uiMapID, x, y) then
        if sideCall and sideCall.source == source then sideCall = false end
        local s = Driver.Snapshot().side
        return s and s.source == source and s.uiMap == uiMapID and s.mx == x and s.my == y or false
    end
    local m = C_Map.GetMapInfo(uiMapID) and Env.MapToWorld(uiMapID, x, y)
    if not m then return false end
    sideCall = { uiMap = uiMapID, x = x, y = y, source = source, m = m, nodata = false }
    SideQueue()
    return true
end
-- Ends that source's side trail and arrow, and with `loop` true also its loop, drawn or waiting.
local function SideStop(source, loop)
    if Hidden(source, loop) or type(source) ~= "string" or TAKEN[source] then return false end
    local snap, mine = Driver.Snapshot(), sideCall and sideCall.source == source
    local stands = snap.side and snap.side.source == source
    local aims, points = arrowCall and arrowCall.source == source, snap.arrow and snap.arrow.source == source
    local found = stands or mine or sideLast[source] or aims or points
    sideLast[source] = nil
    if mine then sideCall = false end
    if stands then sideStop = source; SideQueue() end
    if aims then arrowCall = false end
    if points then arrowStop = source; SideQueue() end
    if loop == true then
        local waits, held = loopCall and loopCall.source == source, snap.loop and snap.loop.source == source
        found = found or waits or held or loopLast[source]
        loopLast[source] = nil
        if waits then loopCall = false end
        if held then loopStop = source; SideQueue() end
    end
    return found and true or false
end
-- `points` holds map fractions x1, y1, x2, y2, and so on. The last point is joined to the first.
local function SideLoop(uiMapID, points, source)
    if Hidden(uiMapID, points, source) or not (Theirs(uiMapID, source) and type(points) == "table") then return false end
    -- The same table again is the same call, whatever it holds now. It tells whether its loop still
    -- stands.
    local w, l = loopCall and loopCall.source == source and loopCall, loopLast[source]
    if w and w.uiMap == uiMapID and w.points == points then return true end
    if l and l.uiMap == uiMapID and l.points == points then
        if w then loopCall = false end
        return Driver.Snapshot().loop and loopOn == l or false
    end
    if not (Driver.ready and Points(points) and C_Map.GetMapInfo(uiMapID) and Env.MapRect(uiMapID)) then return false end
    loopCall = { uiMap = uiMapID, points = points, source = source }
    SideQueue()
    return true
end
-- Aims the arrow straight at a map position while no trip leads. With the map, `x` and `y` all nil,
-- that source's arrow is taken away.
local function SideArrow(uiMapID, x, y, source)
    if Hidden(uiMapID, x, y, source) or type(source) ~= "string" or source == "" or #source > 32 or TAKEN[source] then return false end
    local a = Driver.Snapshot().arrow
    local stands, w = a and a.source == source, arrowCall and arrowCall.source == source and arrowCall
    if uiMapID == nil and x == nil and y == nil then
        if w then arrowCall = false end
        if stands then arrowStop = source; SideQueue() end
        return (stands or w) and true or false
    end
    local numbers = type(x) == "number" and type(y) == "number" and x >= 0 and x <= 1 and y >= 0 and y <= 1
    if not (numbers and Theirs(uiMapID, source)) then return false end
    if w and w.uiMap == uiMapID and w.x == x and w.y == y then return true end
    -- Its own point again is the last call of the frame, so any other that waits is dropped.
    if stands and arrowStop ~= source and a.uiMap == uiMapID and a.mx == x and a.my == y then
        arrowCall = false
        return true
    end
    if not (Driver.ready and C_Map.GetMapInfo(uiMapID) and Env.MapToWorld(uiMapID, x, y)) then return false end
    arrowWait.uiMap, arrowWait.x, arrowWait.y, arrowWait.source, arrowCall = uiMapID, x, y, source, arrowWait
    SideQueue()
    return true
end
local function SideSource()
    local snap = Driver.Snapshot()
    return snap.side and snap.side.source or nil, snap.loop and snap.loop.source or nil,
        snap.arrow and snap.arrow.source or nil
end

local function Planner() return Driver.ready and Driver.Snapshot().options.planner == true end
local function SetPlanner(on)
    if Secret(on) or type(on) ~= "boolean" or not Driver.ready then return false end
    return Driver.Snapshot().options.planner == on or Driver.SetOption("planner", on)
end

-- Names the walking data this version ships, loaded or not, so that another addon knows when to
-- build again what it made from it.
local function WalkingDigest(landmass)
    if Secret(landmass) or (landmass ~= 0 and landmass ~= 1) then return nil end
    return ns.WalkingDigest[landmass]
end

local function OnChange(fn)
    if type(fn) ~= "function" then return false end
    listeners[#listeners + 1] = fn
    return true
end

local function Copy(snap)
    local dest, t, steps = snap.dest, snap.trip, {}
    for i = 1, t and t.n or 0 do
        local leg = t.legs[i]
        steps[i] = Frozen({ kind = leg.kind, seconds = leg.wait + leg.seconds, name = leg.toName })
    end
    return Frozen({ title = dest.title, source = dest.source, uiMapID = dest.uiMap, x = dest.mx, y = dest.my,
        state = snap.state, arrival = t and LEADING[snap.state] and t.arrive or nil, step = t and t.at or 0,
        steps = steps })
end
function M.OnChange(snap)
    local t = snap.trip
    local id, at = t and t.id or 0, t and t.at or 0
    if snap.dest == lastDest and id == lastId and snap.state == lastState and at == lastAt then return end
    lastDest, lastId, lastState, lastAt = snap.dest, id, snap.state, at
    trip = snap.state ~= "idle" and Copy(snap) or nil
    for i = 1, #listeners do
        local ok, err = pcall(listeners[i])
        if not ok then geterrorhandler()(err) end
    end
end

-- The walking-data companions call this as they load, whoever loaded them. Only data with this
-- version's digest is taken, so that no other table keeps the right one out.
ns.WalkData = {}
local function WalkData(m, t)
    if Hidden(m, t) or m ~= 0 and m ~= 1 or type(t) ~= "table" or ns.WalkData[m] ~= nil then return end
    local d = rawget(t, "digest")
    if not Secret(d) and d == ns.WalkingDigest[m] then ns.WalkData[m] = t end
end
Ferryman = Frozen({ Go = Go, Stop = Stop, OnChange = OnChange, Trip = function() return trip end, WalkData = WalkData,
    Side = Side, SideStop = SideStop, SideLoop = SideLoop, SideSource = SideSource, SideArrow = SideArrow,
    Trainer = Lookup.Trainer, Creature = Lookup.Creature, Marks = Marks.Set, MarksStop = Marks.Stop, Planner = Planner,
    SetPlanner = SetPlanner, WalkingDigest = WalkingDigest })
Driver.Subscribe(M.OnChange)