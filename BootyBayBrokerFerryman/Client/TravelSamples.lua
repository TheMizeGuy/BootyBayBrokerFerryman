local ADDON, ns = ...

-- Times the rides that the player took from start to end. The desktop app can share them, without
-- `seq`, `n` and `at`.
local M = {}
ns.TravelSamples = M

local floor = math.floor
local BUILD, LIMIT, MAX_SEQ, WEEK = "1.60.1.71427", 48, 2147483647, 604800
local db, net, game, direct, source, choice, choseT, flight = false, false, false, {}, false, false, 0, false
local restM, restX, restY, restT, deck, dropped, loading = false, 0, 0, 0, false, false, false

local function Int(x, lo, hi)
    return type(x) == "number" and x >= lo and x <= hi and x == floor(x)
end
local function Valid(kind, from, to, seconds, phase)
    if not (Int(from, 1, 65535) and Int(to, 1, 65535)) then return false end
    if kind == "vessel" then
        local v = net.VesselOfPath(from)
        return v and net.Service(v) == "yes" and to <= select(5, net.Vessel(v))
            and Int(seconds, 10, 600) and Int(phase, 0, 63)
    end
    if phase ~= nil then return false end
    if kind == "flight" then
        local a, b = net.StopOfNode(from), net.StopOfNode(to)
        return a and b and a ~= b and net.FlightYards(a, b) and Int(seconds, 1, 1800)
    end
    return kind == "tram" and from + to == 3 and Int(seconds, 15, 140)
end

function M.Window()
    for slot in pairs(direct) do direct[slot] = nil end
    source, choice = false, false
end
-- The direct flights that the open flight window offers, by slot. Only these are timed.
function M.Direct(slot, from, to)
    if db then source, direct[slot] = net.StopOfNode(from), net.StopOfNode(to) end
end
local function Cancel()
    M.Window()
    flight, restM, deck, dropped = false, false, false, false
end
function M.Count() return db and db.travel and #db.travel.rows or 0 end
function M.Forget()
    local n = M.Count()
    Cancel()
    if n > 0 then db.travel.rows = {} end
    return n
end

-- Every game build records, and each row names its own; the desktop app decides which it shares.
-- `seq` outlives the rows, because the app skips numbers up to the last one it has taken.
function M.Attach(saved, build, network)
    Cancel()
    net, loading = network or ns.Net, false
    local g = tonumber(tostring(build):match("^%d+%.%d+%.%d+%.(%d+)$"))
    db = Int(g, 1, MAX_SEQ) and net.build == BUILD and saved or false
    game = db and g or false
    local old = saved.travel
    saved.travel = nil
    if not (type(old) == "table" and old.v == 1 and Int(old.seq, 1, MAX_SEQ)) then return end
    local rows, prev, at = {}, 0, 0
    saved.travel = { v = 1, seq = old.seq, rows = rows }
    if not db or type(old.rows) ~= "table" or #old.rows > LIMIT then return end
    local now = floor(ns.Env.Now())
    for i = 1, #old.rows do
        local r = old.rows[i]
        if type(r) == "table" and r.build == game and Int(r.n, prev + 1, old.seq)
            and Int(r.at, now - WEEK, now) and r.at > at and Valid(r.kind, r.from, r.to, r.seconds, r.phase) then
            prev, at = r.n, r.at
            rows[#rows + 1] = { n = r.n, at = r.at, build = game, kind = r.kind, from = r.from, to = r.to,
                seconds = r.seconds, phase = r.phase }
        end
    end
end

local function Record(kind, from, to, start, finish, phase)
    local at, seconds = floor(start), floor(finish - start + 0.5)
    if not (Int(at, 1, 9999999999) and Valid(kind, from, to, seconds, phase)) then return end
    local log = db.travel or { v = 1, seq = 0, rows = {} }
    local rows = log.rows
    if log.seq == MAX_SEQ or (#rows > 0 and rows[#rows].at >= at) then return end
    while #rows >= LIMIT or (rows[1] and rows[1].at < finish - WEEK) do table.remove(rows, 1) end
    db.travel, log.seq = log, log.seq + 1
    rows[#rows + 1] = { n = log.seq, at = at, build = game, kind = kind, from = from, to = to, seconds = seconds, phase = phase }
end

local function Near(a, m, x, y, radius)
    local am, ax, ay = net.Anchor(a)
    return m == am and (x - ax) ^ 2 + (y - ay) ^ 2 <= radius ^ 2
end
local function Board(env, a, ago)
    if not (restM == env.landmass and env.ok and env.speed == 0 and ago and ago > 0 and env.now - restT <= 25) then return end
    local _, _, sw, iron = net.TramStops()
    local tram = a == sw and 1 or a == iron and 2
    if not Near(a, restM, restX, restY, tram and 300 or 40) then return end
    return { a = a, start = env.now - ago, tram = tram, far = a == sw and iron or sw, tick = env.now }
end

function M.Note(fact, env, a, b, bonus)
    if not db then return end
    dropped = false
    if fact == "login" or fact == "logout" or fact == "cast" or fact == "summon" or fact == "died" then
        Cancel()
    elseif fact == "loadStart" then
        loading, flight, restM, choice = true, false, false, false
        if deck and deck.tram then deck = false end
    elseif fact == "loadEnd" then
        loading = false
        if a or b then Cancel() end
    elseif fact == "chose" then
        choice, choseT = direct[a], env.now
    elseif fact == "tookOff" then
        flight = bonus == 0 and source == a and choice and env.now >= choseT and env.now - choseT <= 5
            and { from = a, to = choice, t = env.now }
        M.Window()
        deck, restM = false, false
    elseif fact == "spells" then
        flight = false
    elseif fact == "carried" then
        deck, restM, flight = Board(env, a, b), false, false
    elseif fact == "dropped" and deck then
        local d = deck
        deck = false
        if not env.ok or env.dead or env.taxi or env.speed ~= 0 or env.still < 1 then return end
        if d.tram then
            if d.last and env.now - d.last <= 3 and Near(d.far, env.landmass, env.x, env.y, 300) then
                Record("tram", d.tram, 3 - d.tram, d.start, d.last)
            end
        else
            dropped = d
        end
    end
end

function M.Tick(env)
    if not db or loading then return end
    if not env.ok or env.dead or env.taxi or env.speed ~= 0 then
        deck, restM = false, false
    elseif deck then
        if deck.tram and (env.jump or env.landmass ~= net.TramMap or env.now - deck.tick > 1.5) then deck = false return end
        deck.tick = env.now
        if env.moved >= 0.5 then deck.last = env.now end
    elseif env.still >= 0.5 and env.moved < 0.05 then
        restM, restX, restY, restT = env.landmass, env.x, env.y, env.now
    end
end

-- Recorded even when it disagrees with the timetable, because that shows a changed schedule.
function M.Vessel(ride, env, endT)
    local d = dropped
    dropped = false
    if not d or not d.last or d.last ~= ride.endT or d.start ~= ride.start or ride.walked
        or endT > env.now or endT < ride.endT then return end
    local v, c = ride.v, ride.call
    local path, _, _, _, calls = net.Vessel(v)
    if d.a ~= net.Call(v, c) or ride.to ~= c % calls + 1
        or not Near(net.Call(v, ride.to), env.landmass, env.x, env.y, 100) then return end
    local period = select(3, net.Service(v))
    Record("vessel", path, c, d.start, endT, floor(64 * (d.start % period) / period))
end

function M.Flight(f, env, anchor, bonus)
    local leg = flight
    flight = false
    if not leg or f.loads ~= 0 or bonus ~= 0 or env.dead or not env.ok or leg.t ~= f.t
        or leg.from ~= f.from or leg.to ~= f.to or anchor ~= f.to then return end
    Record("flight", select(7, net.Stop(f.from)), select(7, net.Stop(anchor)), f.t, env.now)
end
