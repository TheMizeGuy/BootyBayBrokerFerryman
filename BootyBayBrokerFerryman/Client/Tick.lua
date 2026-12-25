local ADDON, ns = ...

-- What one look at the player, a tick, does in each state of the trip.
local M = {}
ns.Tick = M

M.running = false       -- Senses is being fed: its facts use the tick's read

local sqrt, max, floor, huge = math.sqrt, math.max, math.floor, math.huge
local Env, Ledger, Lead, Driver, Side = ns.Env, ns.Ledger, ns.Lead, ns.Driver, ns.Side
local snap = Lead.snap
local EPS, FLIGHT_REACH = 0.001, 100
local FM, CASTS = { [1] = true }, { hearth = true, spell = true }
local THROUGH = { tram = true, portal = true, hearth = true, spell = true }
local COOL, LANDED, OPEN = 2, 3, 60     -- seconds: longer than a global cooldown; a cast's landing is known; a mage's portal stays
local fastRan, offT, offFar, offId, offAt, airTicks, second = false, false, false, 0, 0, 0, 0    -- offId, offAt: no trip is kept
local coolT = false             -- since when the cast leg at hand has read not ready

local function Figures(env)
    Lead.Figures(env)
    Lead.Mark("tick")
end

local NEAR, KEEP, PLATFORM = 60, 90, { [3] = true }
local view = {}
local function Timetable(v, now, c)
    view.source, view.expires = nil, nil
    local tt = Ledger.Timetable(v, now, view, snap.options.planner and snap.options.arrivalTimes and c or nil)
    if tt and tt.source and now >= tt.expires then
        view.source, view.expires = nil, nil
        return Ledger.Timetable(v, now, view) or false
    end
    return tt or false
end
local function Departure(tt, off, now)
    return ns.Clock.Next(tt, off, now - (tt.tier == "about" and math.min(tt.u, ns.Clock.MISS) or tt.u))
end
-- Seconds until the vessel next arrives or leaves, which of the two, and where the time comes from.
-- `depart` is a departure already being counted down to. An estimate whose doubt is half the stay
-- or more cannot tell whether the vessel is in, so it gives only the departure.
local function Due(v, c, now, tt, depart)
    if not tt then return Ledger.Knowledge().vessels[v].period, "every", false end
    local about = tt.tier == "about"
    local left = (depart or Departure(tt, ns.Net.Offset(v, c), now)) - now
    local stay = select(2, ns.Net.Call(v, c))
    if left > stay and not (about and tt.u >= stay / 2) then return left - stay, about and "aboutArrives" or "arrives", tt.source or false end
    return max(0, left), about and "aboutLeaves" or "leaves", tt.source or false
end

-- The docks near the player: listed within `NEAR` yards, and kept until `KEEP`.
local place = { kind = "stop", anchor = 0, landmass = 0, x = 0, y = 0 }
function M.Docks(env)
    local docks, Net, know, Senses, n, was = snap.docks, ns.Net, Ledger.Knowledge(), ns.Senses, 0, snap.docks.n
    local v1, c1, v2, c2 = was > 0 and docks[1].v, was > 0 and docks[1].c, was > 1 and docks[2].v, was > 1 and docks[2].c
    local faction = select(3, Env.Character())
    local can = env.ok and not (env.dead or env.taxi or env.instance and env.landmass ~= Net.TramMap or Senses.carried or Driver.loading)
    for v = 1, can and Net.VesselCount or 0 do
        local kv, _, air, _, _, calls, est = know.vessels[v], Net.Vessel(v)
        for c = 1, kv.runs ~= "no" and select(2, Net.Service(v)) % (2 * faction) >= faction and calls or 0 do
            local a = Net.Call(v, c)
            local m, x, y = Net.Anchor(a)
            local r = (v == v1 and c == c1 or v == v2 and c == c2) and KEEP or NEAR
            if n < 2 and m == env.landmass and (x - env.x) ^ 2 + (y - env.y) ^ 2 <= r * r then
                n = n + 1
                local e = docks[n] or {}
                if n > was or e.v ~= v or e.c ~= c then
                    place.anchor = Net.Call(v, c % calls + 1)
                    place.landmass, place.x, place.y = Net.Anchor(place.anchor)
                    e.kind, e.name, e.v, e.c, e.a, e.est = air and "zeppelin" or "boat", Env.PlaceName(place), v, c, a, est
                    Lead.Mark("state")
                end
                docks[n] = e
                e.count, e.what, e.source = Due(v, c, env.now, Timetable(v, env.now, air and c or nil))
            end
        end
    end
    -- On the tram's map the nearer platform is listed, but only at the player's own pace: from a
    -- moving train it would soon be wrong. With no time passed (`dt` 0) the list stays.
    if can and n == 0 and env.landmass == Net.TramMap and (env.dt > 0 and env.moved <= 1.5 * max(know.vLand, know.vSwim,
        env.run or 0) * env.dt or env.dt == 0 and was == 1 and docks[1].kind == "tram") then
        local eA, eB, pA = Net.TramStops()
        local a, e = Net.Nearest(env.landmass, env.x, env.y, PLATFORM, huge), docks[1] or {}
        if was ~= 1 or e.a ~= a then
            place.anchor = a == pA and eB or eA
            place.landmass, place.x, place.y = Net.Anchor(place.anchor)
            e.kind, e.name, e.v, e.c, e.a, e.est = "tram", Env.PlaceName(place), 0, 0, a, false
            Lead.Mark("state")
        end
        docks[1], e.count, e.what, e.source, n = e, Net.TramPeriod() / 2, "every", false, 1
    end
    if n ~= was then Lead.Mark("state") end
    docks.n = n
    return n
end
function M.Dock(env)    -- the event entry: with no trip, a dock, a timed flight, a ride under way or the tram starts the watch
    if Driver.ready and snap.state == "idle" and not Lead.watching
        and (snap.flyTo or M.Docks(env) > 0 or ns.Senses.carried or env.ok and env.landmass == ns.Net.TramMap) then
        Lead.Watch(true)
    end
end

-- Where and when the flight lands, or the boat, zeppelin or train arrives. `over`: the ride has
-- ended, even if no event said so. `from` and `ago`: the platform it left and the seconds since.
local flyAt, tramTo, tramAt = false, false, 0     -- the train under way (R4): its far door, and when it left
function M.Fly(env, over, from, ago)
    local f, Net, know, leg, r = not over and env.taxi and Ledger.Flight(), ns.Net, Ledger.Knowledge(), snap.leg, not over and Ledger.Ride()
    local eA, eB, pA, pB = Net.TramStops()
    if from then        -- the far end of the platform left, a trip's own ride and the way back alike
        tramTo = from == pA and eB or from == pB and eA
        tramAt = env.now - (ago or 0)
    end
    tramTo = not over and ns.Senses.carried and tramTo
    local to = f and (f.to or snap.state == "riding" and leg.kind == "flight" and leg.to.anchor)
    local ch, yards = to and know.chains[f.from * 1024 + to], 0
    for i = 1, ch and #ch - 1 or 0 do     -- priced as Net prices a chain read from the window (16.6)
        local y = Net.FlightYards(ch[i], ch[i + 1])
        yards = y and yards and yards + (i > 1 and max(y - Net.JoinYards(ch[i - 1], ch[i], ch[i + 1]), 1) or y)
    end
    flyAt = ch and yards and f.t + yards / know.vFly + (#ch - 2) * know.hopFlight or false
    local kind = to and "flight"
    if not f and r then     -- a deck under way: at rest at its next call after the table's ride
        to, flyAt = (Net.Call(r.v, r.to)), r.start + Net.Ride(r.v, r.call)
        kind = select(2, Net.Vessel(r.v)) and "zeppelin" or "boat"
    elseif not f and tramTo then
        to, flyAt, kind = tramTo, tramAt + Net.TramRide(), "tram"
    end
    if to then place.anchor, place.landmass, place.x, place.y = to, Net.Anchor(to) end
    snap.flyTo, snap.flyKind = to and Env.PlaceName(place) or false, kind
    snap.flyLeft = flyAt and max(0, flyAt - env.now)
    Lead.Mark("state")
    M.Dock(env)
end

-- Right after a loading screen the position can be wrong. It counts once the player rests, or once
-- two reads fit the player's speed, so that one who runs on is led again too.
local function Settled(env)
    if env.still >= 0.5 then return true end
    local know, was = Ledger.Knowledge(), Driver.was
    return was.ok and was.landmass == env.landmass and not env.jump and (env.speed or 0) > 0
        and env.moved <= 1.5 * max(know.vLand, know.vSwim) * env.dt
end

-- A player who got there their own way has arrived too. The level has to match.
local function Arrived(env)
    local G = ns.Ground
    -- The client's `CORPSE_IN_RANGE` ends the run to a body. Only for a body in an instance (`ref`
    -- above 0) does the run end at the entrance, as a trip there does.
    if snap.dest.kind == "stop" or Lead.Corpse() and snap.dest.ref == 0 then return false end
    local goal, trip = Lead.Request().goal, snap.trip
    -- `trip.moved`: no walk leads to the goal, so the trip ends with its last step, on any level.
    local at = trip.moved and trip.legs[trip.n].to or goal
    if not Lead.Near(env, at, snap.options.arriveYards) then return false end
    if at ~= goal or goal.n == 0 then return true end
    for i = 1, (ns.Request.Regions(env)) do
        for j = 1, goal.all or goal.n do
            if ns.Request.Ground(G.Near, goal.landmass, G.found[i], goal[j]) then return true end
        end
    end
    return false
end

-- The member is found by name, because a change of the group moves the indexes. When they are gone,
-- the destination stays where they were last seen.
local function PartyMoved()
    local dest = snap.dest
    if dest.kind ~= "party" then return false end
    local who, m, x, y = Env.Party(dest.ref)
    for i = 1, dest.who and who ~= dest.who and 4 or 0 do
        who, m, x, y = Env.Party(i)
        if who == dest.who then
            dest.ref = i
            break
        end
        m = nil
    end
    local near = m == dest.landmass and (x - dest.x) ^ 2 + (y - dest.y) ^ 2 < Driver.PARTY_MOVE ^ 2
    if not m or near then return false end
    local uiMap, mx, my = ns.Request.Point("party", dest.ref)
    if not uiMap then return false end
    dest.uiMap, dest.mx, dest.my, dest.landmass, dest.x, dest.y = uiMap, mx, my, m, x, y
    return true
end

-- Whether the data has the player indoors too: only then does a plan from here use the doors.
local function Inside(env)
    local R, G = ns.Request, ns.Ground
    return G.Has(env.landmass) and R.Regions(env) > 0 and R.Ground(G.Indoors, env.landmass, G.found[1]) == true
end

local TICK = {}
function TICK.planning() end
function TICK.idle(env)     -- the dock watch's: it ends when nothing is listed, timed in the air, carried or loading
    local keep = M.Docks(env) > 0 or snap.flyTo or ns.Senses.carried or Driver.loading
        or env.ok and env.landmass == ns.Net.TramMap       -- a train not yet sensed moves fast (W11)
    if keep then Lead.Mark("tick") else Lead.Watch(false) end
end
function TICK.walking(env)
    local trip, leg = snap.trip, snap.leg
    if offId ~= trip.id or offAt ~= trip.at then offT, offId, offAt = false, trip.id, trip.at end
    if Arrived(env) then return (Lead.Corpse() and Driver.Ended or Lead.Clear)(true) end
    if env.jump or env.landmass ~= leg.from.landmass then return Driver.Replan(env, true) end
    local last = trip.at == trip.n and snap.dest.kind ~= "stop"
    local progress = ns.Trip.Advance(trip, env.x, env.y)
    if not last and (progress == 2 or not leg.trail and Lead.Near(env, leg.to, ns.Trip.EndReach(trip, trip.at))) then
        return Lead.Next(env)
    end
    -- Off the way for `OFF_SECONDS`: the trip leads on until a new one from here replaces it.
    -- Indoors the limit is closer, but only for a player at rest whom the data has indoors too. The
    -- fast tick keeps running to time it.
    offFar = trip.off > Driver.OFF_YARDS
    if (offFar or env.indoors and env.still > 0 and trip.off > Driver.OFF_INDOORS)
        and not (snap.broken or Driver.stale or Side.Held(env.now))
        and not (last and trip.swim) and (leg.trail or ns.Ground.Has(env.landmass)) then
        offT = offT or env.now
        if offFar then Lead.Fast(true) end
        if env.now - offT >= Driver.OFF_SECONDS - EPS then
            local inside = offFar or Inside(env)
            offT = not inside and ns.Request.busy and offT      -- a look cut short is read on (Lead's read need)
            if inside then
                Driver.Replan(env, false, "off")
                if snap.trip ~= trip or snap.state ~= "walking" then return end
            end
        end
    else
        offT = false
    end
    -- `doubt`: the plan was unsure which level the start was on. Following the trail settles it.
    local s = trip.doubt and trip.at == 1 and Lead.Request().start
    if s and trip.off <= Driver.OFF_YARDS and (env.x - s.x) ^ 2 + (env.y - s.y) ^ 2 > ns.Request.HISTORY_YARDS ^ 2 then
        trip.doubt = false
    end
    if snap.dest.source == "guide" then M.Docks(env) end
    Figures(env)
end
-- A change of layer can void a zeppelin's known times after the plan, so check the legs ahead.
function M.Ahead(trip, now)
    local vessels = Ledger.Knowledge().vessels
    if trip.airClocks == vessels then return end
    trip.airClocks = vessels
    for i = trip.at + 1, trip.n do
        local leg = trip.legs[i]
        if leg.kind == "zeppelin" and not leg.begun then
            local current = vessels[leg.vessel].tt
            if leg.tt and not current then
                leg.recheck = true
                Lead.Timetable(false, nil, nil, leg)
            elseif leg.recheck and current then
                local tt, at = Ledger.Timetable(leg.vessel, now), max(now, leg.depart - leg.wait)
                local u = tt and ns.Clock.UAt(tt, at)
                leg.recheck = nil
                if u then Lead.Timetable(tt, leg.depart, at, leg, u) end
            end
        end
    end
end
-- Two phases a whole lap apart mean the same timetable and keep the departure being counted down. A
-- different one starts from the next sailing.
function M.Pier(env)
    local leg, now, Clock = snap.leg, env.now, ns.Clock
    local v, c, was = leg.vessel, leg.call, leg.tt
    local air = leg.kind == "zeppelin"
    local tt = Timetable(v, now, air and c or nil)
    if Lead.noShow and not tt then return end
    Lead.noShow = false
    local same = tt and was and tt.source and was.source and tt.period == was.period
        and math.abs((tt.phase - was.phase + tt.period / 2) % tt.period - tt.period / 2) <= EPS
    if same and now > leg.depart + tt.u + Clock.MISS then
        ns.ArrivalTimes.Miss(v, c, tt, now)
        tt, same = Timetable(v, now, c), false
    end
    local moved = not same and ((tt and tt.phase or false) ~= (was and was.phase or false)
        or tt and was and tt.source ~= was.source or tt and air and not snap.countWhat)
    if moved or tt and was and (tt.tier ~= was.tier or tt.source ~= was.source or tt.expires ~= was.expires or tt.period ~= was.period) then
        local depart = leg.depart
        if tt and moved then depart = air and Departure(tt, leg.off, now) or Clock.Next(tt, leg.off, now + tt.u) end
        if tt == view then view = {} end    -- the active leg keeps this view
        Lead.Timetable(tt, depart, now)
        ns.Trip.Retime(snap.trip, now, env.x, env.y, Lead.Cost())
    elseif same and tt.u ~= leg.u then
        was.u, was.at = tt.u, now
        leg.seconds, leg.u = leg.seconds - leg.u + tt.u, tt.u
        leg.arrive = leg.depart + leg.seconds
    end
    local depart = leg.depart
    if tt and not air then depart = Clock.Next(tt, leg.off, now - (leg.u + Clock.MISS))
    elseif tt and not tt.source and now > depart + leg.u + Clock.MISS then depart = Clock.Next(tt, leg.off, now + leg.u) end
    snap.count, snap.countWhat, snap.countSource = Due(v, c, now, tt, depart)
end

function TICK.waiting(env)
    local leg, w, Clock = snap.leg, Lead.wait, ns.Clock
    local kind, gone = leg.kind, 0
    snap.waited = env.now - w.at
    if w.landmass and env.ok then
        gone = env.landmass == w.landmass and sqrt((env.x - w.x) ^ 2 + (env.y - w.y) ^ 2) or huge
    end
    gone = Side.Gone(env, gone)
    if Lead.openFlights then
        if gone > Driver.DECLINE_YARDS then return Driver.Back() end
        return Figures(env)
    end
    -- However the player got there, the ride is taken: a lift or portal may give no other sign.
    if gone > ns.Trip.PASS and Lead.Near(env, leg.to, Driver.RIDE_REACH) then return Lead.Next(env) end
    if gone > Driver.DECLINE_YARDS then
        return Driver.Without(env, kind, 0)
    elseif leg.vessel > 0 then
        local period = Lead.Request().know.vessels[leg.vessel].period
        if not Lead.noShow or kind == "zeppelin" then M.Pier(env) end
        if leg.tt and not leg.tt.source and env.now > leg.depart + leg.u + Clock.MISS then
            if leg.tt.tier == "about" then Ledger.Missed(leg.ref, true) end
            Driver.Replan(env, false)
        end
        if not (leg.tt or Lead.noShow) and snap.waited > period * (1 + Clock.SIGMA_DEFAULT) then
            Lead.noShow, snap.count, snap.countWhat, snap.countSource = true, false, false, false
            if leg.tag == "phase" or leg.tag == "phaseEst" then leg.tag = leg.tag == "phaseEst" and "timetable" end -- "every N min" no longer holds
            Lead.Mark("notice")
        end
    elseif CASTS[kind] and not env.combat then
        coolT = not Env.CastReady(ns.Net.Spell(ns.Net.SpellByID(leg.ref))) and (coolT or env.now)
        if coolT and env.now - coolT >= COOL then
            coolT = false
            Driver.Replan(env, true)
        end
    end
    if snap.state == "waiting" then Figures(env) end
end
-- How long the ride at hand may read as not arrived. A cast lands at once, but a mage's portal waits for
-- the player to go through. A tram or portal may still be under way.
local function Patience(env, leg)
    if not CASTS[leg.kind] then return Driver.RIDE_LOST end
    local portal = ns.Net.Spell(ns.Net.SpellByID(leg.ref)).dest == 3
    return portal and Lead.Near(env, leg.from, Driver.RIDE_REACH) and OPEN or LANDED
end
function TICK.riding(env)
    local trip, leg, kind = snap.trip, snap.leg, snap.leg.kind
    if kind == "flight" then
        airTicks = env.taxi and 0 or airTicks + 1
        if airTicks >= 2 and env.still >= 0.5 then
            airTicks = 0
            M.Fly(env, true)
            return Driver.Row("landed", env, ns.Net.Nearest(env.landmass, env.x, env.y, FM, FLIGHT_REACH) or 0)
        end
    elseif THROUGH[kind] and not Driver.loading and env.ok and not ns.Senses.carried
        and (env.still >= 0.5 or kind ~= "tram" and Settled(env)) then
        if Lead.Near(env, leg.to, Driver.RIDE_REACH) then return Lead.Next(env) end
        if env.now - Driver.rideT >= Patience(env, leg) and ns.Ground.Has(env.landmass) then return Driver.Relocate(env) end
    elseif Driver.ashore.leg == leg and env.ok and not ns.Senses.carried then
        -- Set down at another stop: plan again once they walk off or a whole lap has passed.
        local a, period = Driver.ashore, Lead.Request().know.vessels[leg.vessel].period
        if not Lead.Near(env, a, Driver.RIDE_REACH) or env.now - a.at > period then return Driver.Relocate(env) end
    end
    if floor(env.now) ~= second then
        -- `Trip.Retime` would start a tram or portal ride again, so the times are moved here.
        local late = env.now - leg.arrive
        for i = trip.at, late > 0 and trip.n or 0 do
            local l = trip.legs[i]
            l.depart, l.arrive = i > trip.at and l.depart + late or l.depart, l.arrive + late
        end
        if late > 0 then trip.arrive = trip.arrive + late end
        second, snap.left = floor(env.now), trip.arrive - env.now
        Lead.Mark("tick")
    end
end
function TICK.suspended(env)
    local r = Driver.retry
    if snap.reason == "tram" then M.Docks(env) end      -- waiting to leave the tram: its platform is shown (W11)
    if env.taxi and not ns.Senses.held then
        if snap.reason ~= "air" then Lead.State("suspended", "air") end
        return
    end
    if Driver.loading or not env.ok or env.instance or ns.Senses.carried or not Settled(env) then return end
    local far = env.landmass ~= r.landmass or (env.x - r.x) ^ 2 + (env.y - r.y) ^ 2 >= Driver.RETRY_YARDS ^ 2
    if far or env.now - r.at >= Driver.RETRY_SECONDS - EPS then Driver.Resume(env) end
end

function M.Rows(env)
    local state = snap.state
    if snap.flyKind == "tram" and not (env.ok and env.landmass == ns.Net.TramMap) then M.Fly(env, true) end
    -- A landing can come without its event. On the trip's own flight `TICK.riding` looks for it.
    if snap.flyKind == "flight" and state ~= "riding" and env.ok and not env.taxi and env.still >= 0.5 then M.Fly(env, true) end
    if snap.flyTo and flyAt then snap.flyLeft = max(0, flyAt - env.now); Lead.Mark("tick") end
    if state ~= "walking" then offT = false end
    if state ~= "waiting" then coolT = false end
    if state == "idle" and Lead.watching then return TICK.idle(env) end
    if state == "idle" or state == "dead" or state == "failed" then return end
    if env.dead and not (env.ghost and Lead.Corpse()) then return Driver.Dead(env) end
    if Lead.Corpse() and not env.dead then return Driver.Back() end     -- alive, and no event told it
    if state == "suspended" then return TICK.suspended(env) end
    if state ~= "riding" then
        if env.instance or not env.ok then return Driver.Suspend(env, env.instance and "instance" or "lost") end
        if Driver.due and Driver.stale == "off" and Side.Held(env.now) then Driver.due, Driver.stale = false, false end
        if PartyMoved() then
            if state == "planning" then return Driver.Relocate(env) end
            Driver.Replan(env, false, true)
        elseif Driver.due and state ~= "planning" then
            Driver.Replan(env, false)
        end
        if snap.state ~= state then return end
    end
    TICK[state](env)
end

-- One position read serves the whole tick. The slow ticker skips a second the fast one ran in.
local function Run(isFast)
    if isFast then
        fastRan = true
    elseif fastRan then
        fastRan = false
        return
    end
    local env, know, was = Env.Read(), Ledger.Knowledge(), Driver.was
    Ledger.Tick(env)
    ns.TravelSamples.Tick(env)
    ns.ArrivalTimes.Update(env)
    M.running = true
    ns.Senses.Feed(env, max(know.vLand, know.vSwim))
    M.running = false
    if env.moved > 0.5 and not env.taxi then
        Lead.Fast(true)
    elseif isFast and (env.taxi or env.still >= Driver.FAST_STOP) and not (offT and offFar) then
        Lead.Fast(false)
    end
    Side.Tick(env)
    ns.Request.share = ns.Ground.BOUND      -- one bound for all of a tick's looks (16.7)
    M.Rows(env)
    was.ok, was.landmass, was.x, was.y = env.ok, env.landmass, env.x, env.y
    Lead.Chores(env)
    ns.Request.share = false
    Lead.Flush()
end
-- Both are cleared even after an error, or later facts would pass for the tick's own and later
-- looks would find their share spent.
function M.Run(isFast)
    local ok, err = pcall(Run, isFast)
    M.running, ns.Request.share = false, false
    if not ok then error(err, 0) end
end
Lead.Wire(M.Run)
