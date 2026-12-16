local ADDON, ns = ...

local M = {}
ns.ArrivalTimes = M

local abs, max = math.abs, math.max
local POLL, SPREAD, LIMIT = 5, 8, 8
local stops, ridden, blocked, polls = {}, {}, {}, {}
local attached, registered, moving, away, cutoff, change = false, false, false, false, 0, 0
local window, reads = 0, 0
local realmData, changed, version
local shareAfter, sharedRide, interrupted = 0, false, false

local function Register()
    local result = C_ChatInfo.RegisterAddonMessagePrefix(ns.DockMessages.Prefix)
    return not issecretvalue(result) and (result == 0 or result == 1)
end

function M.Attach(realm, build, data, notify)
    realmData, changed, version = data, notify, build
    stops, ridden, blocked, polls = {}, {}, {}, {}
    moving, away, cutoff, change, window, reads = false, false, 0, 0, 0, 0
    shareAfter, sharedRide, interrupted = ns.Env.Now(), false, false
    ns.DockMessages.Attach(realm, build)
    local ok, ready = pcall(Register)
    attached, registered = true, ok and ready
end

local function Enabled()
    if not attached or moving or away then return false end
    local o = ns.Ledger.Options()
    return o.planner and o.arrivalTimes
end

-- Keep only the last discarded observation time for each source at this landing.
-- Walking into a zone says nothing about a rider we have yet to meet there.
local function Drop(s)
    local history = polls[s.key] or {}
    for name, seen in pairs(s.confirmed) do history[name] = seen end
    polls[s.key], stops[s.key] = history, nil
end

function M.Clear(fence)
    for _, s in pairs(stops) do Drop(s) end
    ns.DockMessages.Clear(true)
    if fence then cutoff = ns.Env.Now() end
end

function M.OptionChanged()
    M.Clear(false)
    shareAfter, sharedRide = ns.Env.Now(), false
end

-- Only a complete ride under one permission can supply an answer. A loading screen
-- on the crossing clears old reports but does not start a new permission.
function M.Boarded(depart)
    sharedRide = depart and depart > shareAfter and Enabled() and ns.Ledger.Options().shareTimes and depart or false
end

function M.Current(v)
    local path, air = ns.Net.Vessel(v)
    if not air then return true end
    local saved = realmData and realmData.phases[path]
    return not moving and not (saved and saved.offLayer) and (change == 0 or ridden[v] ~= nil)
end

-- Persist only the fact that the old phase cannot be used, without recording a layer or a transfer time.
function M.Save()
    if not realmData or not (moving or change > 0) then return end
    for path, tt in pairs(realmData.phases) do
        local v = ns.Net.VesselOfPath(path)
        if v and not M.Current(v) then tt.offLayer = true end
    end
end

function M.Transfer(pending, cancelled)
    M.Clear(true)
    moving, interrupted = pending, false
    if not pending and not cancelled then ridden, blocked, change = {}, {}, cutoff end
    if not realmData then return end
    for path in pairs(realmData.phases) do
        local v = ns.Net.VesselOfPath(path)
        if v and select(2, ns.Net.Vessel(v)) then changed("vessels") return end
    end
end
function M.World(leaving)
    if away and not leaving and moving then interrupted = true end
    away = leaving
    M.Clear(false)
end
function M.Check(unit)
    if not issecretvalue(unit) and unit == "player" then M.Clear(false) end
end
function M.Unit(unit)
    if not issecretvalue(unit) and unit == "player" then M.Transfer(false) end
end
function M.Rode(v, d, depart, landed)
    local shared = sharedRide == depart
    sharedRide = false
    if moving or not select(2, ns.Net.Vessel(v)) then return end
    if landed > change then
        ridden[v] = landed
        blocked[2 * v + 1], blocked[2 * v + 2] = nil, nil
        if shared and registered and Enabled() and depart > change then ns.DockMessages.Rode(v, d, depart, landed) end
    end
end

local function Stop(v, c)
    local key = v * 2 + c
    local s = stops[key]
    if not s then
        local _, _, p, _, _, prior = ns.Net.Service(v)
        s = { v = v, c = c, key = key, period = p, sigma = ns.Clock.Start(p, prior),
            peers = {}, sources = {}, confirmed = {} }
        stops[key] = s
    end
    return s
end

local function Returned()
    if interrupted and not away and not ns.Nearby.Suspended() then M.Transfer(false) end
end

function M.Update(env)
    Returned()
    if not next(stops) then return end
    if not Enabled() or env.dead or env.combat or env.taxi or not env.ok or ns.Senses.carried then
        M.Clear(false)
        return
    end
    for _, s in pairs(stops) do
        local m, x, y = ns.Net.Anchor((ns.Net.Call(s.v, s.c)))
        if m ~= env.landmass or (env.x - x) ^ 2 + (env.y - y) ^ 2 > ns.Nearby.REACH ^ 2 then Drop(s) end
    end
end

local function Store(list, who, phase, seen, uncertainty, ttl)
    local old = list[who]
    if seen <= cutoff or old and seen <= old.seen then return end
    list[who] = { phase = phase, seen = seen, expires = seen + ttl, u = max(ns.Clock.PHASE_U0, uncertainty) }
end
local function Receive(v, c, who, phase, seen, uncertainty)
    if seen <= cutoff then return end
    local s, n = Stop(v, c), 0
    for name, row in pairs(s.peers) do
        if row.expires <= seen then s.peers[name] = nil else n = n + 1 end
    end
    if n < LIMIT or s.peers[who] then Store(s.peers, who, phase, seen, uncertainty, s.period) end
end

function M.Message(prefix, text, channel, sender)
    if not registered or issecretvalue(prefix) or prefix ~= ns.DockMessages.Prefix or not Enabled() then return end
    local now = ns.Env.Now()
    if now - window >= 1 or now < window then window, reads = now, 0 end
    if reads >= LIMIT then return end
    reads = reads + 1
    ns.DockMessages.Read(text, channel, sender, now, Receive)
end

function M.Miss(v, c, tt, now)
    if not tt.source then return end
    local key = 2 * v + c
    blocked[key], stops[key] = now, nil
end

local function Poll(s, now)
    local key = s.key
    local history = polls[key] or {}
    if history.due and now < history.due then return end
    history.due, polls[key] = now + POLL, history
    if registered then ns.DockMessages.Visit(s.v, s.c, now) end
    local fresh = {}
    ns.ArrivalSources.Collect(s.v, s.c, now, function(provider, phase, seen, uncertainty)
        if seen <= cutoff or seen <= (history[provider] or 0) or seen < (s.confirmed[provider] or 0) then return end
        fresh[provider], s.confirmed[provider] = true, seen
        Store(s.sources, provider, phase, seen, uncertainty, 2 * s.period)
    end, history)
    for name in pairs(s.sources) do if not fresh[name] then s.sources[name] = nil end end
end

local function Gap(a, b, p)
    return abs((abs(a - b) + p / 2) % p - p / 2)
end

-- Use a real departure with the least total circular error. Even a chain of close neighbours can
-- contain incompatible ends. Do not resolve such a split by the number of reports on either side.
local function Resolve(s, list, direct, now, out)
    local p, best, score, spread = s.period, nil, math.huge, 0
    for who, row in pairs(list) do
        if now >= row.expires or now < row.seen or row.seen <= (blocked[s.key] or 0)
            or direct and not ns.Nearby.Witness(who, s.v, s.c) then list[who] = nil end
    end
    for _, row in pairs(list) do
        local sum = 0
        for _, other in pairs(list) do
            local gap = Gap(row.phase, other.phase, p)
            if gap > SPREAD then return false end
            spread, sum = max(gap, spread), sum + gap
        end
        if sum < score or sum == score and (row.seen > best.seen or row.seen == best.seen and row.phase < best.phase) then
            best, score = row, sum
        end
    end
    if not best then return nil end
    local u = best.u + spread + s.sigma * (now - best.seen) / p
    if not direct then u = max(8, u) end
    if u + s.sigma > p / 4 then return false end
    out = out or {}
    out.phase, out.period, out.at, out.u = best.phase, p, now, u
    out.tier, out.source, out.expires, out.sigma = "about", direct and "nearby" or "community", best.expires, s.sigma
    return out
end

function M.Timetable(v, now, out, c)
    Returned()
    if out then out.source, out.expires = nil, nil end
    local own = M.Current(v) and ns.Learn.Timetable(v, now, out)
    if not c or not select(2, ns.Net.Vessel(v)) then return own end
    if moving or away then return false end
    if not Enabled() then return own end
    if not ns.Nearby.At(v, c) then
        local previous = stops[2 * v + c]
        if previous then Drop(previous) end
        return own
    end
    local s = Stop(v, c)
    local saved = own and realmData and realmData.phases[(ns.Net.Vessel(v))]
    local recent = ridden[v] or saved and saved.build == version and not saved.off and saved.seen
    if own and recent and recent <= now and now - recent < s.period then return own end
    if not ns.Clock.ESTIMATES then return own end
    local direct = Resolve(s, s.peers, true, now, out)
    if direct ~= nil then return direct end
    Poll(s, now)
    if own then return own end
    return Resolve(s, s.sources, false, now, out) or false
end
