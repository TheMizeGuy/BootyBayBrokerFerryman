local ADDON, ns = ...

-- What other addons ask to be shown beside the trip, never as a part of it: a side trail (a walk to
-- one nearby point), a loop and an arrow.
local M = {}
ns.Side = M

M.REACH, M.FAR, M.STRAY, M.AGAIN, M.GAIN, M.HOLD, M.WALK, M.STALE = 300, 400, 15, 2, 2, 10, 3, 600

local sqrt, min, max, huge = math.sqrt, math.min, math.max, math.huge
local Env, Lead, Request = ns.Env, ns.Lead, ns.Request
local snap = Lead.snap
local walk = { kind = "walk", trail = false, i = 1 }
-- The session's one record, shaped like a trip of one leg, so that `Trip.Advance` can follow it.
local side = { source = "", uiMap = 0, mx = 0, my = 0, landmass = 0, x = 0, y = 0, rev = 0, walk = walk, at = 1, n = 1,
    legs = { walk }, foot = 0, off = 0, ahead = 0, bendX = 0, bendY = 0, held = false }
-- The trail on screen and the one a job writes. They swap when it is done, so that a cancelled job
-- never leaves half a trail.
local shown, spare = { n = 0, x = {}, y = {}, z = {}, far = {} }, { n = 0, x = {}, y = {}, z = {}, far = {} }
local point = { kind = "point", ref = 0, source = "", landmass = 0, x = 0, y = 0 }
local cost = { vLand = 7, vInside = 7, vSwim = 4.72, factor = 1, faction = 1, level = 1 }
local gen, want, askedAt, setAt, least, gained = 0, false, 0, 0, false, false     -- least: the foot at the last gain
local holdTo, holdM, atM, atX, atY, atT = 0, false, false, 0, 0, 0    -- after an arrival: the hold's end; where and when

local function Seen()
    local o = snap.options
    return o.miniTrail or o.mapTrail or false
end

-- `arrived`: the trip's rules go on waiting while the player stays at the point, up to `HOLD`
-- seconds. `finishing`: the side job ends it itself and is not cancelled. Any other end cancels
-- that job last, once nothing here can start it again.
local function End(arrived, finishing)
    if not snap.side then return end
    local now = Env.now.now
    want, walk.trail, side.held, least, gained, gen = false, false, false, false, false, gen + 1
    snap.side, side.rev = false, side.rev + 1
    holdTo = arrived and Seen() and now + M.HOLD or 0
    if holdTo > 0 then holdM, atM, atX, atY, atT = side.landmass, side.landmass, side.x, side.y, now end
    Lead.Mark("tick")
    if snap.state == "idle" and not Lead.watching then Lead.Watch(false) end
    if not finishing then Lead.Quit(M.OnSide, true) end
end
M.End = End
-- The wait after an arrival is for a player who gathers there, so leaving the point ends it.
local function Stay(env)
    if holdTo > 0 and not (env.ok and env.landmass == holdM
        and (env.x - atX) ^ 2 + (env.y - atY) ^ 2 <= M.STRAY * M.STRAY) then holdTo = 0 end
end

-- While true, the player follows the side trail: being off the trip's way, or away from where it
-- waits, does not count.
function M.Held(now) return snap.side and side.held or now < holdTo end
-- How many yards the player has gone from where the trip waits. Following the side trail does not
-- count, nor does walking back from its point: after an arrival it is measured from the line
-- between the two places.
function M.Gone(env, gone)
    local decline, w = ns.Driver.DECLINE_YARDS, Lead.wait
    if env.ok and gone <= decline then atM = false end
    if gone < huge and M.Held(env.now) then return min(gone, decline) end
    if atM and env.ok and atM == env.landmass and atM == w.landmass and atT >= w.at then
        local vx, vy, px, py = atX - w.x, atY - w.y, env.x - w.x, env.y - w.y
        local l2 = vx * vx + vy * vy
        local u = l2 > 0 and max(0, min(1, (px * vx + py * vy) / l2)) or 0
        return min(gone, sqrt((px - u * vx) ^ 2 + (py - u * vy) ^ 2))
    end
    return gone
end

-- Nothing is drawn until the walk follows the ground, because a straight line could cross a cliff.
local function Run(job, pause, emit)
    local G, wp, m = ns.Ground, job.wp, job.m
    Request.pause = pause
    local start = Request.Start(job.env)
    local goal = start and start.landmass == m and start.n > 0 and Request.Goal(point)
    Request.pause = false
    local found = goal and goal.n > 0
        and G.Route(m, start.x, start.y, start, point.x, point.y, goal, cost, wp, pause, M.WALK * M.REACH / ns.Net.BASE_RUN) ~= nil
    if found and wp.raw then G.Detail(m, wp, nil, pause) end
    emit("trail", found or false)
end
function M.OnSide(what, found, job)
    if what ~= "trail" or job.gen ~= gen then return end
    if not found then return End(false, true) end
    -- `foot` is the whole length until a read follows the walk. `least` starts anew, because a walk
    -- from here can be longer than the last one.
    walk.trail, walk.i, spare, shown, side.foot = job.wp, 1, shown, job.wp, job.wp.far[job.wp.n]
    want, askedAt, side.rev, least = false, Env.now.now, side.rev + 1, false
    local env = Env.now
    -- A very short walk is over as it comes.
    if env.ok and env.landmass == side.landmass and ns.Trip.Advance(side, env.x, env.y) == 2 then return End(true, true) end
    Lead.Mark("tick")
end
Lead.Need(function(env)
    if not (snap.side and want) or ns.Driver.loading then return false end
    return Lead.Chore("side", Run, { env = env, gen = gen, wp = spare, m = side.landmass }, M.OnSide)
end)

-- Runs at every tick, so it makes no `Ground` call and no garbage. A gain is `GAIN` yards less to
-- go than at the last one; the first reading only sets the mark.
local function Follow(env)
    local dx, dy = env.x - side.x, env.y - side.y
    if Request.Away(env) or env.dead or ns.Driver.loading or env.landmass ~= side.landmass
        or dx * dx + dy * dy > M.FAR * M.FAR or env.now - (gained or setAt) >= M.STALE then return End() end
    if not walk.trail then return end
    if ns.Trip.Advance(side, env.x, env.y) == 2 then return End(true) end
    if not least then least = side.foot
    elseif side.foot <= least - M.GAIN then least, gained = side.foot, env.now end
    side.held = gained and env.now - gained <= M.HOLD and Seen() or false
    if side.off > M.STRAY and not want and env.now - askedAt >= M.AGAIN then want, askedAt = true, env.now end
    Lead.Mark("tick")
end
-- A fault here ends the side trail and never the trip's tick.
function M.Tick(env)
    Stay(env)
    if not snap.side then return end
    local ok, err = pcall(Follow, env)
    if not ok then
        geterrorhandler()(err)
        End()
    end
end
local ENDS = { loadStart = true, tookOff = true, carried = true, died = true }
function M.Fact(fact, on)
    -- A zoom moves the loop's dots, and after a loading screen the loop and the arrow may lie on
    -- another landmass, so both are drawn again.
    local dots, o = snap.loop and snap.options.miniTrail, snap.options
    if fact == "minimap" and dots or fact == "loadEnd" and (dots or snap.arrow and o.arrow) then Lead.Mark("tick") end
    if not snap.side then return end
    if ENDS[fact] then return End() end
    if fact == "minimap" then Lead.Mark("tick") elseif fact == "moved" and on then Lead.Fast(true) end
end

-- `Driver.Side`. A point that is refused leaves the standing one alone. The same source's point
-- within a yard of it is the same call.
function M.Set(uiMap, mx, my, source)
    local Driver = ns.Driver
    if not Driver.ready then return false, "E_NOPLACE" end
    local m, x, y
    uiMap, mx, my, m, x, y = Request.Point("point", 0, uiMap, mx, my)
    if not uiMap then return false, mx end
    if snap.side and side.source == source and m == side.landmass and (x - side.x) ^ 2 + (y - side.y) ^ 2 <= 1 then
        side.uiMap, side.mx, side.my = uiMap, mx, my
        return true
    end
    local env = Env.Read()
    if env.jump and snap.trip then ns.Tick.Rows(env) end      -- the jump this read took from the tick
    Stay(env)
    local dx, dy = env.x - x, env.y - y
    local why = (Request.Away(env) or env.dead or Driver.loading or env.landmass ~= m
        or dx * dx + dy * dy > M.REACH * M.REACH) and "away" or not ns.Ground.Has(m) and "nodata"
    if not why then
        local Net = ns.Net
        side.source, side.uiMap, side.mx, side.my, side.landmass, side.x, side.y = source, uiMap, mx, my, m, x, y
        walk.trail, walk.i, side.held, side.rev, snap.side = false, 1, false, side.rev + 1, side
        point.landmass, point.x, point.y = m, x, y
        cost.vLand, cost.vInside, cost.vSwim = Net.BASE_RUN, Net.BASE_RUN, Net.BASE_SWIM
        cost.faction, cost.level = select(3, Env.Character())
        want, askedAt, setAt, least, gained, gen = true, env.now, env.now, false, false, gen + 1
        Lead.Watch(Lead.watching)
        Lead.Quit(M.OnSide, true)     -- the walk of a point replaced
        Lead.Chores(env)
        Lead.Mark("tick")
    end
    Lead.Flush()
    if why then return false, why end
    return true
end
function M.Clear(source)
    if not (snap.side and side.source == source) then return false end
    End()
    Lead.Chores(Env.now)
    Lead.Flush()
    return true
end

-- The loop: one closed way, drawn whole and never followed. Nothing that ends the trip or the side
-- trail ends it.
local loop = { source = "", uiMap = 0, landmass = 0, n = 0, x = {}, y = {}, rev = 0 }
local function Publish(record, key, on)
    record.rev, snap[key] = record.rev + 1, on and record
    Lead.Mark("tick")
    Lead.Flush()
end
-- `pts` holds map fractions x1, y1, x2, y2, and so on, which `Public` has checked.
function M.Loop(uiMap, pts, source)
    if not ns.Driver.ready then return false, "E_NOPLACE" end
    local m, top, left, bottom, right = Env.MapRect(uiMap)
    if not m then return false, "E_NOWORLD" end
    local x, y, n = loop.x, loop.y, #pts / 2
    for i = 1, n do x[i], y[i] = top + (bottom - top) * pts[2 * i], left + (right - left) * pts[2 * i - 1] end
    for i = n + 1, loop.n do x[i], y[i] = nil, nil end
    loop.source, loop.uiMap, loop.landmass, loop.n = source, uiMap, m, n
    Publish(loop, "loop", true)
    return true
end
function M.LoopStop(source)
    if not (snap.loop and loop.source == source) then return false end
    loop.n, loop.x, loop.y = 0, {}, {}
    Publish(loop, "loop", false)
    return true
end

-- The arrow: one point to aim at, straight, while no trip leads. Nothing that ends the trip, the
-- side trail or the loop ends it.
local arrow = { source = "", uiMap = 0, mx = 0, my = 0, landmass = 0, x = 0, y = 0, rev = 0 }
function M.Arrow(uiMap, mx, my, source)
    if not ns.Driver.ready then return false, "E_NOPLACE" end
    local m, x, y
    uiMap, mx, my, m, x, y = Request.Point("point", 0, uiMap, mx, my)
    if not uiMap then return false, mx end
    arrow.source, arrow.uiMap, arrow.mx, arrow.my, arrow.landmass, arrow.x, arrow.y = source, uiMap, mx, my, m, x, y
    Publish(arrow, "arrow", true)
    return true
end
function M.ArrowStop(source)
    if not (snap.arrow and arrow.source == source) then return false end
    Publish(arrow, "arrow", false)
    return true
end
