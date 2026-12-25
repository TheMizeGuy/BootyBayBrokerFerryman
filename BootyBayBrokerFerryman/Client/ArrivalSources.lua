local ADDON, ns = ...

local M = {}
ns.ArrivalSources = M

-- Zeppelin times from other installed timetable addons. `dir` and `side` are indexed by Ferryman's
-- call, 1 or 2, because each addon orders the ends of a route in its own way.
local AB, BA, A, B = { ":ab", ":ba" }, { ":ba", ":ab" }, { "a", "b" }, { "b", "a" }
local ROUTES = {
    [285] = { dock = "gromgol-durotar", dir = AB, service = "zeppelin-orgrimmar-gromgol", side = B },
    [301] = { dock = "gromgol-tirisfal", dir = AB, service = "zeppelin-undercity-gromgol", side = B },
    [302] = { dock = "tirisfal-durotar", dir = BA, service = "zeppelin-orgrimmar-undercity", side = A },
    [11398] = { dock = "dalaran-valanaar", dir = AB, service = "airship-zephras-dalaran", side = B },
    [11457] = { dock = "valanaar-skywatcher", dir = BA, service = "airship-zephras-mulgore", side = B },
}
local Secret, abs = issecretvalue, math.abs
local CLOCK, PERIOD, LIMIT = 2, 2.5, 1e10
local function Same(x, want) return not Secret(x) and x == want end
local function Between(x, lo, hi) return not Secret(x) and type(x) == "number" and x >= lo and x <= hi end
local function Field(t, key)
    if not Secret(t) and type(t) == "table" then
        local x = rawget(t, key)
        if not Secret(x) then return x end
    end
end
local function Method(t, key)
    local f = Field(t, key)
    if type(f) == "function" then return f end
end

local function Departure(row, id, clock)
    local source = Field(row, "source")
    if (source ~= "seen" and source ~= "derived") or Field(row, "state") ~= "scheduled"
        or Field(row, "directionId") ~= id or Field(row, "approximate") ~= false then return end
    local at, wait, seen = Field(row, "departsAt"), Field(row, "departsIn"), Field(row, "confirmedAt")
    if Between(at, clock, LIMIT) and Between(wait, 0, 7200) and abs(at - clock - wait) <= CLOCK
        and Between(seen, 0, clock) and seen > 0 then return at, seen, source end
end

-- Two departures show the period this provider projects with. Its times are on its own clock.
local function DockWatch(row, c, now)
    if Secret(DockWatchAPI) or type(DockWatchAPI) ~= "table" then return end
    local api = DockWatchAPI
    local version, ready = Method(api, "GetAPIVersion"), Method(api, "IsReady")
    local departures, time = Method(api, "GetDepartures"), Method(api, "Now")
    if not (version and ready and departures and time and Same(version(), 1) and Same(ready(), true)) then return end
    local id = row.dock .. row.dir[c]
    local list = departures(id, 2)
    local clock = time()
    if not Between(clock, 0, LIMIT) then return end
    local first, seen, source = Departure(Field(list, 1), id, clock)
    local second, other, origin = Departure(Field(list, 2), id, clock)
    if first and second and seen == other and source == origin then
        return first - clock, now - (clock - seen), second - first, clock, seen
    end
end

local function Voyager(row, c, now, path, stay)
    if Secret(VoyagerForeverAPI) then return end
    local api = VoyagerForeverAPI
    if api == nil then
        if Secret(ForeverTransitAPI) or type(ForeverTransitAPI) ~= "table" then return end
        api = ForeverTransitAPI
    elseif type(VoyagerForeverAPI) ~= "table" then return end
    local version = Method(api, "GetAPIVersion")
    local arrival, state = Method(api, "GetNextArrival"), Method(api, "GetRouteState")
    if not (version and arrival and state and Same(version(api), 1)) then return end
    local arr, dep, timed, tier, id, age = arrival(api, row.service, row.side[c])
    if not (Same(timed, true) and Same(id, "path-" .. path) and Between(tier, 1, 3) and tier % 1 == 0
        and Between(arr, 0, 3600) and Between(dep, arr, 3600) and Between(age, 0, 7200)) then return end
    if dep - arr > stay + CLOCK or (arr > 0 and dep - arr < stay - CLOCK) then return end
    local route = state(api, id)
    if Field(route, "routeId") ~= id or Field(route, "kind") ~= row.service:match("^[^-]+")
        or Field(route, "trustTier") ~= tier or Field(route, "verified") ~= true then return end
    local ms, seen, elapsed = Field(route, "periodMs"), Field(route, "seenAt"), Field(route, "ageSec")
    if Between(ms, 1, 3600000) and Between(seen, 0, now) and Between(elapsed, 0, 7200)
        and abs(now - seen - age) <= CLOCK and abs(now - seen - elapsed) <= CLOCK then
        local period = ms / 1000
        -- The countdown is in whole seconds, so just after a departure it can exceed the period.
        if dep <= period + 0.5 then return math.min(dep, period), seen, period end
    end
end

-- A provider's time counts only when its period is within `PERIOD` seconds of the shipped one: a
-- projected departure alone does not show that both follow the same schedule.
local function Offer(name, emit, base, now, P, history, ok, dep, seen, period, clock, stamp)
    if ok and Between(period, P - PERIOD, P + PERIOD) and Between(dep, 0, period)
        and Between(seen, now - 2 * P, now) and seen > 0 then
        if history and clock then
            -- The provider's clock has to advance as ours does. An unchanged confirmation keeps its
            -- first time, so that polling never makes an old observation look fresh.
            if history.clock then
                if clock <= history.clock or stamp < history.stamp then return end
                if abs((clock - history.clock) - (now - history.at)) > CLOCK then
                    -- After its clock has jumped, only a newer confirmation starts this again.
                    if stamp > history.stamp then
                        history.clock, history.stamp, history.at, history.seen = clock, stamp, now, seen
                    end
                    return
                end
                if stamp == history.stamp then seen = history.seen end
            end
            history.clock, history.stamp, history.at, history.seen = clock, stamp, now, seen
            if seen <= now - 2 * P then return end
        end
        emit(name, base + dep, seen, CLOCK + 2 * abs(P - period))
    end
end

function M.Collect(v, c, now, emit, history)
    local N = ns.Net
    if not (Secret and N.VesselCount and Between(v, 1, N.VesselCount) and v % 1 == 0 and (Same(c, 1) or Same(c, 2))
        and Between(now, 0, LIMIT) and now > 0 and not Secret(emit) and type(emit) == "function") then return end
    local path, air, _, _, calls = N.Vessel(v)
    local row = ROUTES[path]
    if not (row and air and calls == 2) then return end
    local service, _, P = N.Service(v)
    if service == "no" then return end
    local base, stay = now - N.Offset(v, c), select(2, N.Call(v, c))
    Offer("DockWatch", emit, base, now, P, history, pcall(DockWatch, row, c, now))
    Offer("Voyager", emit, base, now, P, nil, pcall(Voyager, row, c, now, path, stay))
end
