local ADDON, ns = ...

local M = {}
ns.Trip = M

M.PASS = 12
M.LOOK = 16
M.BEND_AHEAD = 8
M.TURN = 0.7
M.END = 2
M.WINDOW = 3

local sqrt, min, max, huge = math.sqrt, math.min, math.max, math.huge
local RIDE, TAG = { "flight", "boat", "tram", "lift", "portal" }, { [3] = "tram", [4] = "lift" }

function M.Remount(cost, swim, land) return swim > 0 and max(0, min(cost.remount or 0, land * (1 / cost.vInside - 1 / cost.vLand))) or 0 end
-- `f` is the scale `Ground.Reached` raised the yards by. The time is that of the yards before, but
-- at least the straight line's at the faster of land and swim.
local function Walked(cost, land, inside, swim, risk, f)
    local real, r = ns.Ground.Price(cost, land, inside, swim, risk), M.Remount(cost, swim, land)
    return (f and f > 1 and max(real / f, (land + inside + swim) / max(cost.vLand, cost.vSwim)) or real) + r
end

local function Leg(kind, from, to, t)
    return {
        kind = kind, from = from, to = to, depart = t, arrive = t, wait = 0, seconds = 0, est = false, tag = false,
        ref = 0, item = 0, hops = false, vessel = 0, call = 0, period = false, tt = false, u = 0, off = 0,
        land = 0, inside = 0, swim = 0, risk = 0, trail = false, i = 1, toName = "", begun = false,
    }
end

local function Place(request, G, net, p)
    local at = p == G.START and request.start or p == G.GOAL and request.goal
    if at then
        -- A spot `Shore` moved an end to is a place of its own. `ends` holds the pieces the plan
        -- used there, so that a trail traced later is the walk that was timed.
        local kind = at.tx and "anchor" or p == G.START and "start" or "goal"
        return { kind = kind, anchor = at.anchor, landmass = at.landmass, x = at.x, y = at.y, ends = at }
    end
    local kind = p <= net.S and "stop" or p <= G.A and "anchor" or "landing"
    return { kind = kind, anchor = p <= G.A and p or 0, landmass = G.mass[p], x = G.x[p], y = G.y[p] }
end

-- The swim between `Shore`'s spot and the trip's real start or goal: a straight-line estimate.
local function Swim(request, G, net, p, t)
    local at, spot = p == G.START and request.start or request.goal, Place(request, G, net, p)
    local far = { kind = p == G.START and "start" or "goal", anchor = 0, landmass = at.landmass, x = at.tx, y = at.ty }
    local leg = Leg("walk", p == G.START and far or spot, p == G.START and spot or far, t)
    leg.swim, leg.est, leg.seconds, leg.arrive = at.swim, true, at.swim / request.cost.vSwim, t + at.swim / request.cost.vSwim
    leg.trail = { n = 2, x = { leg.from.x, leg.to.x }, y = { leg.from.y, leg.to.y }, z = { false, false }, far = { 0, at.swim } }
    return leg
end

-- The yards of move `i`'s walk, or nil while it is only a bound; then the search and the target of
-- its trail, and `f`.
local function Measure(request, G, route, i, fwd, bwd, ground)
    local p, q = route.place[i - 1], route.place[i]
    local s, id, _
    if p == G.START then
        s, id = fwd, q == G.GOAL and 0 or q
    elseif q ~= G.GOAL then
        if p <= G.A then
            return ground.Pair(G.mass[p], p, q, request.cost)
        end
        local rows = request.casts[G.ref[route.link[i - 1]]].landing.rows
        return rows[4 * q - 3], rows[4 * q - 2], rows[4 * q - 1], rows[4 * q]
    elseif p > G.A then
        local tail = route.tail
        return tail.real[p] and tail.land[p], tail.inside[p], tail.swim[p], tail.risk[p], nil, nil, tail.f and tail.f[p]
    else
        s, id = bwd, p
    end
    if not s then
        -- No search: still a bound when there is ground here, else the end stands at its anchor and
        -- the walk is 0.
        local at = p == G.START and request.start or request.goal
        if at.n > 0 and ground.Has(at.landmass) then return nil end
        return 0, 0, 0, 0
    end
    local land, inside, swim, risk, f
    _, _, land, inside, swim, risk, f = ground.Reached(s, id)
    return land, inside, swim, risk, s, id, f
end

-- `guess`: the shipped timetable is itself an estimate.
function M.VesselTag(likely, tt, guess)
    if likely then return "unconfirmed" end
    return not tt and (guess and "phaseEst" or "phase") or tt.tier == "about" and "estimate" or guess and "timetable" or false
end

function M.FromRoute(request, G, route, fwd, bwd, ground)
    local net, cost, t = request.net or ns.Net, request.cost, request.now
    local legs, n, riskSeconds, last = {}, 0, 0, false
    local st, gl = request.start, request.goal
    if st.swim and route.n > 0 and route.link[1] ~= 0 then     -- a cast first is cast in the water, before the swim
        t, st = t - st.swim / cost.vSwim, setmetatable({ x = st.tx, y = st.ty, tx = false, swim = false }, { __index = st })
        request = setmetatable({ start = st, now = t }, { __index = request })
    end
    if st.swim then
        last = Swim(request, G, net, G.START, t - st.swim / cost.vSwim)
        legs[1], n = last, 1
    end
    for i = 1, route.n do
        local p, q, k = route.place[i - 1], route.place[i], route.link[i]
        local leg
        if k == 0 then
            local land, inside, swim, risk, s, id, f = Measure(request, G, route, i, fwd, bwd, ground)
            leg = Leg("walk", Place(request, G, net, p), Place(request, G, net, q), t)
            if land then
                leg.land, leg.inside, leg.swim, leg.risk = land, inside, swim, risk
                leg.seconds, leg.f = Walked(cost, land, inside, swim, risk, f), f
                if s and land + inside + swim > 0 then
                    leg.trail = { n = 0, x = {}, y = {}, z = {}, far = {} }
                    ground.Trail(s, id, leg.trail)
                end
            else
                -- Not reached yet: the bound stands in, as land yards, so that Retime rescales it.
                leg.seconds, leg.est = route.pad[i] - route.pad[i - 1], true
                leg.land = leg.seconds * cost.vLand
            end
            leg.arrive = t + leg.seconds
            riskSeconds = riskSeconds + leg.risk / cost.vLand
            -- A goal that is the anchor the last ride arrived at needs no walk leg.
            if q == G.GOAL and i > 1 and request.goal.anchor == p and leg.seconds == 0 then
                leg = false
            end
        else
            local kind, ref = G.kind[k], G.ref[k]
            if kind ~= 6 and not (last and last.kind == "walk") then
                n = n + 1
                legs[n] = Leg("walk", Place(request, G, net, p), Place(request, G, net, p), t)
            end
            leg = Leg(RIDE[kind], Place(request, G, net, p), Place(request, G, net, q), t)
            leg.depart, leg.arrive, leg.est = net.Depart(G, k, t), net.Arrive(G, k, t), G.est[k]
            leg.wait, leg.seconds = leg.depart - t, leg.arrive - leg.depart
            if kind == 1 then
                leg.tag = leg.est and "flight" or false
                leg.ref, leg.hops = select(7, net.Stop(p)), {}
                if net.Chain(G, p, q, leg.hops) == 0 then
                    leg.hops[1], leg.hops[2] = p, q
                end
            elseif kind == 2 then
                local path, air, _, _, _, guess = net.Vessel(ref)
                leg.kind, leg.ref, leg.vessel, leg.call = air and "zeppelin" or "boat", path, ref, G.call[k]
                leg.period = request.know.vessels[ref].period
                local u = G.u[k]
                if net.UAt then u = net.UAt(G, k, t) end       -- the uncertainty reached at the pier
                leg.tt, leg.u, leg.off, leg.est = u and G.tt[k] or false, u or 0, G.off[k], leg.est or not u
                -- Untimed: the doubt is waited at the pier, so `Retime` finds the plan's arrival.
                if not u then leg.seconds = G.sec[k]; leg.depart = leg.arrive - leg.seconds; leg.wait = leg.depart - t end
                leg.tag = M.VesselTag(request.know.vessels[ref].runs == "likely", leg.tt, guess)
            elseif kind == 6 then
                local cast = request.casts[ref]
                leg.kind, leg.ref, leg.item = cast.kind, cast.spell, cast.item
                leg.tag = cast.landing.est and "landing" or false
            else     -- the tram and a lift say so where their measured row is an estimate (G.est)
                leg.ref, leg.tag = kind == 3 and 0 or ref, leg.est and TAG[kind] or false
                if kind == 3 and net.TramEndsEst then leg.tag = net.TramWalkEst and "tramBoth" or "tramEnds" end
            end
        end
        if leg then
            n, last, t = n + 1, leg, leg.arrive
            legs[n] = leg
        end
    end
    if gl.swim then
        n = n + 1
        legs[n] = Swim(request, G, net, G.GOAL, t)
        t = legs[n].arrive
    end
    return {     -- `proven` tells the tests which of a job's two trips they see; `Plan` sets `saves`
        id = 0, dest = false, planned = request.now - (st.swim or 0) / cost.vSwim, arrive = t,
        proven = route.proven, n = n, legs = legs, at = 1, riskSeconds = riskSeconds,
        saves = false, moved = gl.moved or false, swim = gl.swim or false, shore = st.swim or false,
        off = 0, bendX = 0, bendY = 0, ahead = 0, foot = 0,
        doubt = st.n > 1 and n > 0 and legs[1].kind == "walk",
    }
end

-- The request a plan that found no way goes on with, or nil. `wide`: with every piece both ends may
-- stand on. `start`: from the nearest ground a stop's walk reaches, after a swim there. Else: to
-- such ground near the goal, with the rest swum when that spot is water.
function M.Shore(request, ground, pause, start, wide)
    local st, gl, cost = request.start, request.goal, request.cost
    local all = wide and st.n < (st.all or 0) and setmetatable({ n = st.all }, { __index = st })
    local ends = wide and gl.n < (gl.all or 0) and setmetatable({ n = gl.all }, { __index = gl })
    if wide then return (all or ends) and setmetatable({ start = all or nil, goal = ends or nil }, { __index = request }) or nil end
    local at, own = start and st or gl, not start and st.landmass == gl.landmass and st
    if not start and gl.moved then return nil end
    local piece, x, y, yards, swum = ground.Shore(at.landmass, at.x, at.y, cost, pause, own)
    if not (piece and ground.Cut(at.landmass, at.n, at, pause)) or start and not swum and at.n > 0 then return nil end
    local spot = { landmass = at.landmass, x = x, y = y, n = 1, piece, anchor = 0, kind = at.kind, ref = at.ref, moved = true,
        swim = (swum or start) and yards, tx = at.x, ty = at.y }
    return setmetatable(start and { start = spot, now = request.now + yards / cost.vSwim } or { goal = spot }, { __index = request })
end

-- Must give the arrival `FromRoute` gives.
function M.Arrival(request, G, route, fwd, bwd, ground)
    local net, t = request.net or ns.Net, request.now - (route.link[1] ~= 0 and G.early or 0)
    for i = 1, route.n do
        local k = route.link[i]
        if k ~= 0 then
            t = net.Arrive(G, k, t)
        else
            local land, inside, swim, risk, _, _, f = Measure(request, G, route, i, fwd, bwd, ground)
            t = t + (land and Walked(request.cost, land, inside, swim, risk, f) or route.pad[i] - route.pad[i - 1])
        end
    end
    return t + (request.goal.swim or 0) / request.cost.vSwim
end

-- The places reached, as one linked list a landmass. The estimates are lower bounds, for sorting.
local firstArrival, nextArrival, arrivalTime = {}, {}, {}
local function Line(ax, ay, bx, by, v) return sqrt((ax - bx) * (ax - bx) + (ay - by) * (ay - by)) / v end
function M.Estimates(request, G, labels, out, pause)
    local st, pts, cost = request.start, request.points, request.cost
    local v, gx, gy = max(cost.vLand, cost.vSwim), G.x, G.y
    for m in pairs(firstArrival) do firstArrival[m] = nil end
    for p = G.W, 1, -1 do
        if G.alight[p] and labels[p] < huge then
            local m = G.mass[p]
            nextArrival[p], firstArrival[m], arrivalTime[p] = firstArrival[m], p, labels[p] - request.now
        end
    end
    for i = 1, pts.n do
        local m, x, y, least = pts.mass[i], pts.x[i], pts.y[i], huge
        if (st.n > 0 or st.anchor == 0) and m == st.landmass then least = Line(st.x, st.y, x, y, v) end
        local p = firstArrival[m]
        while p do
            local at = arrivalTime[p]
            if at < least then
                local dx, dy = gx[p] - x, gy[p] - y
                local value = at + sqrt(dx * dx + dy * dy) / v
                if value < least then least = value end
            end
            p = nextArrival[p]
        end
        out[i] = least < huge and least
        if i % 8 == 0 then pause() end
    end
    for i = pts.n + 1, #out do out[i] = nil end
    return out
end

-- `mode` true: the leg was entered now, so its wait starts now. "begun": its ride left now. `wait`,
-- `seconds` and `u` stay as planned, for a wait that begins again.
function M.Retime(trip, now, x, y, cost, mode)
    local legs, at, Clock = trip.legs, trip.at, ns.Clock
    local t = now
    for i = at, trip.n do
        local leg = legs[i]
        local ahead = i > at or mode == true
        if i == at and mode and leg.kind ~= "walk" then
            leg.begun = mode == "begun"
            if leg.begun then
                leg.depart, leg.arrive = now, now + leg.seconds - leg.u
            end
        end
        if i == at and leg.begun then
            -- a ride under way keeps its times
        elseif leg.kind == "walk" then
            local real, share, wp = Walked(cost, leg.land, leg.inside, leg.swim, leg.risk, leg.f), 1, leg.trail
            if i > at then
                leg.depart = t
            elseif wp and wp.far[wp.n] > 0 then
                local j, far = min(leg.i + 1, wp.n), wp.far
                local dx, dy = wp.x[j] - x, wp.y[j] - y
                share = min(1, (sqrt(dx * dx + dy * dy) + far[wp.n] - far[j]) / far[wp.n])
            end
            leg.seconds, leg.arrive = real, t + real * share
        elseif leg.tt then
            -- A missed departure from an outside report (`tt.source`) stays: only the tick at the
            -- pier replaces it.
            if ahead or not leg.tt.source and now > leg.depart + leg.u + Clock.MISS then
                leg.depart = Clock.Next(leg.tt, leg.off, t + leg.u)
                leg.wait, leg.arrive = leg.depart - t, leg.depart + leg.seconds
            end
        elseif ahead or leg.vessel > 0 then     -- an untimed vessel's wait does not count down
            leg.depart, leg.arrive = t + leg.wait, t + leg.wait + leg.seconds
        elseif now > leg.depart then
            leg.depart, leg.arrive = now, now + leg.seconds
        end
        t = leg.arrive
    end
    trip.arrive = t
end

-- Squared distance from (x, y) to the segment a-b, where along it (0 to 1) the nearest point lies, and the
-- squared yards from that point to b.
local function Away(ax, ay, bx, by, x, y)
    local dx, dy = bx - ax, by - ay
    local len = dx * dx + dy * dy
    local u = len > 0 and ((x - ax) * dx + (y - ay) * dy) / len or 1
    u = u < 0 and 0 or u > 1 and 1 or u
    dx, dy = ax + u * dx - x, ay + u * dy - y
    return dx * dx + dy * dy, u, (1 - u) * (1 - u) * len
end

-- The stretch the player is on, never one before `i`. The trail may pass beside or across itself,
-- so a later one takes over only when the way reaches it within `PASS` yards, the player has left
-- this one, or it is `PASS / 2` nearer. Where the way turns back a stretch is left early, so that
-- the arrow never aims at the turn from up close. Returns it, how far along it the player is (0 to
-- 1), and the squared distances to it and to the nearest one.
local function Segment(px, py, far, n, i, x, y)
    local pass, at, least, u, e = M.PASS * M.PASS, i, Away(px[i], py[i], px[i + 1], py[i + 1], x, y)
    local stay, off, foot = least <= pass and u < 1, least, far[i] + (far[i + 1] - far[i]) * u + M.PASS
    local near = stay and max(0, sqrt(least) - M.PASS / 2) ^ 2 or huge
    for k = i + 1, min(i + M.WINDOW, n - 1) do
        local d, v, w = Away(px[k], py[k], px[k + 1], py[k + 1], x, y)
        if d < off then off = d end
        if d < least and (d < near or far[k] <= foot) then
            at, least, u, e = k, d, v, w
        end
    end
    while at + 1 < n do
        local k = at + 1
        local back = (px[k] - px[at]) * (px[k + 1] - px[k]) + (py[k] - py[at]) * (py[k + 1] - py[k]) < 0
        local reach = back and M.BEND_AHEAD + sqrt(least) or M.END
        if e >= reach * reach then break end
        at = k
        least, u, e = Away(px[k], py[k], px[k + 1], py[k + 1], x, y)
    end
    if at > 1 then
        -- The player may walk back a stretch and still be on the trail.
        local b = Away(px[at - 1], py[at - 1], px[at], py[at], x, y)
        if least < off then off = least end; if b < off then off = b end
    end
    return at, u, least, off
end

function M.Advance(trip, x, y)
    local leg = trip.legs[trip.at]
    local wp = leg.trail
    if leg.kind ~= "walk" or not wp or wp.n < 2 then     -- a walk without a trail: off its straight line
        local a, b = leg.from, leg.to
        trip.off = leg.kind == "walk" and sqrt((Away(a.x, a.y, b.x, b.y, x, y))) or 0
        return 0
    end
    local px, py, far, n = wp.x, wp.y, wp.far, wp.n
    local i, u, d, off = Segment(px, py, far, n, n - 1 < leg.i and n - 1 or leg.i, x, y)      -- an index on the last point: its stretch
    local away = off > M.PASS * M.PASS     -- beside no stretch at hand: at the end, it was reached by a shortcut
    local changed = i ~= leg.i
    leg.i, d = i, sqrt(d)
    -- The aim lies `LOOK` yards along the way, and farther by as much as the player is off it. A
    -- bend sharper than `TURN` is looked past only from `BEND_AHEAD` before it, little by little,
    -- so that the arrow leans round it and cuts no corner from afar.
    local at, turn, bend = far[i] + (far[i + 1] - far[i]) * u, M.TURN, M.BEND_AHEAD + d
    local look, k = M.LOOK + d, i + 1
    local x0, y0, f0, x1, y1, f1 = px[i], py[i], far[i], px[k], py[k], far[k]
    while k < n and f1 - at < look do
        local x2, y2, f2 = px[k + 1], py[k + 1], far[k + 1]
        if (x1 - x0) * (x2 - x1) + (y1 - y0) * (y2 - y1) < turn * (f1 - f0) * (f2 - f1) then
            local s = f1 - at
            look = s >= bend and s or s + (look - s) * (1 - s / bend)
        end
        x0 = x1; y0 = y1; f0 = f1; x1 = x2; y1 = y2; f1 = f2; k = k + 1
    end
    local aim = at + look; if far[n] < aim then aim = far[n] end
    local len = f1 - f0
    local t = len > 0 and (aim - f0) / len or 1
    local bx, by = x0 + (x1 - x0) * t, y0 + (y1 - y0) * t
    local last = aim >= far[n] or i == n - 1
    trip.off, trip.bendX, trip.bendY, trip.ahead, trip.foot = sqrt(off), bx, by, far[n] - aim, far[n] - at
    -- A trail can pass near its own end. Being near it counts only with nothing else ahead, with
    -- little of the way left, or off the trail (after a shortcut).
    local reach = M.EndReach(trip, trip.at)
    if (last or away or trip.foot <= reach) and (px[n] - x) * (px[n] - x) + (py[n] - y) * (py[n] - y) <= reach * reach then
        return 2
    end
    return changed and 1 or 0
end

function M.SetTrail(trip, legIndex, wp)
    local leg = trip.legs[legIndex]
    leg.trail, leg.i = wp, 1
end

function M.RideAhead(trip)
    for i = trip.at, trip.n do
        local kind = trip.legs[i].kind
        if kind ~= "walk" and kind ~= "lift" then return true end
    end
    return false
end

function M.EndReach(trip, legIndex)
    local nxt = trip.legs[legIndex + 1]
    local kind = nxt and nxt.kind
    return kind == "flight" and 12 or (kind == "boat" or kind == "zeppelin") and 30 or 10
end
