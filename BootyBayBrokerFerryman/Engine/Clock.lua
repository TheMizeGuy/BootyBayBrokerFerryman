local ADDON, ns = ...

-- Timetable arithmetic, in seconds of server time. `phase` is the moment of one departure, `sigma`
-- the error of the period in seconds a lap. A timetable holds what the player's rides showed. A
-- `prior` is what the shipped data claims, ignored once `tt.wide` names its period.
local M = {}
ns.Clock = M

M.PHASE_U0 = 3
M.MISS = 15
M.SIGMA_TABLE = 0.005
M.SIGMA_DEFAULT = 0.15
M.STRIKES = 2
-- For a shipped period that is itself an estimate. It has to exceed `MISS - PHASE_U0`, or a single
-- ride would already give a countdown to the second.
M.SIGMA_ESTIMATED = 15
-- False shows a vessel with only an estimated timetable as untimed, instead of "about".
M.ESTIMATES = true
-- Seconds after the last ride for which a prior that no ride has confirmed still gives an estimate.
M.UNSURE = 86400

local floor, huge, abs, max = math.floor, math.huge, math.abs, math.max

local function Finite(v)
    return type(v) == "number" and v == v and v ~= huge and v ~= -huge
end

function M.New(period, sigma, build)
    return { period = period, phase = false, sigma = sigma * period, seen = 0, count = 0, build = build }
end

function M.Valid(tt)
    if type(tt) ~= "table" then
        return false
    end
    local p, c, s = tt.period, tt.count, tt.strikes
    return Finite(p) and p >= 30 and p <= 3600 and Finite(tt.sigma) and tt.sigma > 0
        and Finite(c) and c >= 0 and c == floor(c) and Finite(tt.seen) and type(tt.build) == "string"
        and (tt.phase == false or Finite(tt.phase)) and (s == nil or Finite(s) and s >= 0 and s == floor(s))
        and (tt.wide == nil or Finite(tt.wide)) and (tt.off == nil or tt.off == true) and (tt.sure == nil or Finite(tt.sure))
end

-- The `sigma` to start with, until rides refine it.
function M.Start(period, prior) return max(M.SIGMA_TABLE * period, prior and prior.sigma or 0) end

function M.Best(tt, prior)
    if prior and tt.wide ~= prior.period and prior.sigma < tt.sigma then return prior.period, prior.sigma end
    return tt.period, tt.sigma
end
local Best = M.Best

-- What may be shown now, or false. "count" is good for a countdown: this build's rides alone,
-- within `MISS` seconds a lap ahead. "about" is an estimate good to a quarter of the period, and
-- may rest on the prior. `u` is the uncertainty in seconds.
function M.View(tt, now, build, prior, out)
    if not tt.phase then return false end
    local age, p, sigma, tier = max(0, now - tt.seen), tt.period, tt.sigma, "count"
    if not (tt.build == build and M.PHASE_U0 + sigma * (age / p + 1) <= math.min(M.MISS, p / 4)) then
        local trusted = prior and not tt.strikes and (tt.sure == prior.period or age <= M.UNSURE)
        p, sigma = Best(tt, trusted and prior or nil)
        tier = M.ESTIMATES and "about"
    end
    local u = M.PHASE_U0 + sigma * age / p
    if not tier or u + sigma > p / 4 then return false end
    out = out or {}
    out.period, out.phase, out.u, out.tier, out.sigma, out.at = p, tt.phase, u, tier, sigma, now
    return out
end

-- The uncertainty at `t`, which grows by `sigma` a lap. False past a quarter of the period.
function M.UAt(view, t, u0)
    local u = (u0 or view.u) + (view.at and view.sigma or 0) * max(0, t - (view.at or t)) / view.period
    return u <= view.period / 4 and u
end

-- The first departure at or after `t`. The two corrections absorb the rounding of the division.
function M.Next(tt, off, t)
    local p = tt.period
    local base = tt.phase + off
    local d = base + math.ceil((t - base) / p) * p
    if d < t then
        d = d + p
    elseif d - p >= t then
        d = d - p
    end
    return d
end

local Next = M.Next

function M.Arrive(tt, off, ride, u, t)
    return Next(tt, off, t + u) + ride + u
end

-- Takes in a departure that a ride showed. Only a ride whose laps the rides alone can count refines
-- the period. One that needed the prior for that, or came from another build or too many laps
-- later, moves only the phase. One that contradicts starts again from the shipped period, and
-- `STRIKES` of those that the prior had counted put the prior out of use.
function M.Observe(tt, dep, now, build, prior, shipped, lo, hi)
    local was, u0 = tt.build, M.PHASE_U0
    tt.build = build
    if not tt.phase then tt.phase, tt.seen, tt.count = dep, now, 1 return "first", 0, 0 end
    local p, sigma = Best(tt, prior)
    local laps = floor((dep - tt.phase) / p + 0.5)
    local miss, spread, period = dep - (tt.phase + laps * p), sigma * laps + 2 * u0, (dep - tt.phase) / laps
    local fits, own = abs(miss) <= max(M.MISS, spread), tt.sigma * laps + 2 * u0 <= tt.period / 4
    if laps <= 0 or was ~= build or spread > p / 4 or fits and not own then
        if laps > 0 and was == build and spread <= p / 4 and fits and abs(miss) <= spread then tt.strikes, tt.sure = nil, prior and prior.period end
        tt.phase, tt.seen = dep, now
        if laps <= 0 then return "refined", 0, 0 end
        return "anchored", laps, miss
    end
    local better = 2 * u0 / laps < tt.sigma
    if fits and not (better and (period < (lo or 0) or period > (hi or period))) then
        if better then tt.period, tt.sigma = period, 2 * u0 / laps end
        tt.phase, tt.seen, tt.count = dep, now, tt.count + 1
        return "refined", laps, miss
    end
    shipped = shipped or tt.period
    tt.phase, tt.seen, tt.count = dep, now, 1
    if sigma ~= tt.sigma then tt.strikes, tt.sure = (tt.strikes or 0) + 1, nil end
    tt.period, tt.sigma = shipped, M.Start(shipped, prior)
    if prior and (tt.strikes or 0) >= M.STRIKES then tt.wide, tt.strikes = prior.period, nil end
    return "reset", laps, miss
end
