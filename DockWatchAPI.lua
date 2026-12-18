-- DockWatch public read-only API, version 1.
-- See API.md. Every returned table is a fresh snapshot.

local ADDON, ns = ...
if ns.DISABLED then return end
local DW = ns.DW
local API, ready = {}, false
local API_VERSION = 1
_G.DockWatchAPI = API
local eventNames = {
  READY = true, DEPARTURE_SOON = true, DEPARTED = true, ROUTE_UPDATED = true,
  RIDE_STARTED = true, RIDE_ENDED = true, RESTART_UPDATED = true,
}
local listeners, queue, eventTicker = {}, {}, nil
local watchedDepartures, soonSent = {}, {}
local routeFingerprints, lastRide, lastRestart

local function copy(value, seen)
  if type(value) ~= "table" then return value end
  seen = seen or {}
  if seen[value] then return seen[value] end
  local out = {}
  seen[value] = out
  for k, v in pairs(value) do out[copy(k, seen)] = copy(v, seen) end
  return out
end

local function hasListeners(event)
  return listeners[event] and #listeners[event] > 0
end

local function enqueue(event, payload, only)
  queue[#queue + 1] = { event = event, payload = copy(payload), only = only }
end

local function deliver()
  local pending = queue
  queue = {}
  for _, item in ipairs(pending) do
    local group = listeners[item.event] or {}
    for _, listener in ipairs(group) do
      if not item.only or item.only == listener then
        xpcall(function()
          listener.fn(item.event, copy(item.payload))
        end, geterrorhandler())
      end
    end
  end
end

local function encode(value)
  local kind = type(value)
  if kind ~= "table" then return kind .. ":" .. tostring(value) end
  local keys, out = {}, {}
  for key in pairs(value) do keys[#keys + 1] = key end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  for _, key in ipairs(keys) do out[#out + 1] = encode(key) .. "=" .. encode(value[key]) end
  return "{" .. table.concat(out, ",") .. "}"
end

local function notReady()
  if not ready then return true end
end

local function badString(value)
  return type(value) ~= "string" or value == ""
end

local function endpointObject(ep)
  local d = ep.route.route.docks[ep.dock]
  return {
    id = ep.id, routeId = ep.routeId, place = ep.place,
    name = DW:Name(ep.route.route, ep.dock),
    position = d and { instanceId = d.i, x = d.x, y = d.y } or nil,
    stable = ep.route.stable,
  }
end

local function scheduleFields(info)
  return {
    state = info.state, reason = info.reason, source = info.source,
    approximate = info.approximate and true or false,
    ownConfirmed = info.ownConfirmed and true or false,
    confirmedAt = info.confirmedAt,
  }
end

local function directionObject(dir, now)
  local rec, r = dir.record, dir.record.route
  local info = DW:DepartureInfo(r, dir.dock, now or DW.Now())
  local period = info.period or r.period
  local out = {
    id = dir.id, routeId = rec.id,
    from = dir.from.id, to = dir.to.id,
    departs = DW:LeavesFrom(r, dir.dock),
    trip = r.dur and r.dur[dir.dock] or nil,
    wait = r.wait and r.wait[dir.dock] or nil,
    period = period,
    lanes = DW:IsMultiDock(r.docks[dir.dock]) and 2 or 1,
    phase = info.departsAt and period
      and math.floor(((info.departsAt % period) * 10) + 0.5) / 10 or nil,
  }
  local s = scheduleFields(info)
  for k, v in pairs(s) do out[k] = v end
  return out
end

local function routeObject(rec, now)
  local r, a, b = rec.route, rec.endpoints[1], rec.endpoints[2]
  local endpoints = { endpointObject(a), endpointObject(b) }
  for n, ep in ipairs(rec.endpoints) do
    local ai = DW:ArrivalInfo(r, ep.dock, now or DW.Now())
    local incoming = ai and DW:APIIdentityForRoute(ai.route)
    if incoming then
      for _, dir in ipairs(incoming.directions) do
        if dir.dock == ai.from then endpoints[n].incomingDirectionId = dir.id break end
      end
    end
  end
  return {
    id = rec.id, stable = rec.stable,
    name = DW:Name(r, a.dock) .. " - " .. DW:Name(r, b.dock),
    vehicle = rec.definition and (rec.definition.vehicle or "tram") or nil,
    faction = DW:RouteFaction(r),
    endpoints = endpoints,
    directions = { directionObject(rec.directions[1], now), directionObject(rec.directions[2], now) },
  }
end

local function departureObject(dir, departsAt, now, info)
  local r = dir.record.route
  now = now or DW.Now()
  info = info or DW:DepartureInfo(r, dir.dock, now)
  local t = departsAt or info.departsAt
  local out = {
    directionId = dir.id, endpointId = dir.from.id,
    departsAt = t, departsIn = t and math.max(0, t - now) or nil,
    lane = t and DW:LaneIndexAt(r, dir.dock, t) or nil,
    laneName = t and DW:LaneAt(r, dir.dock, t) or nil,
  }
  local s = scheduleFields(info)
  for k, v in pairs(s) do out[k] = v end
  return out
end

local function apiMap()
  local map = DW:BuildAPIIdentity()
  for _, rec in ipairs(map.routes) do
    for _, ep in ipairs(rec.endpoints) do ep.route = rec end
    for _, dir in ipairs(rec.directions) do dir.record = rec end
  end
  return map
end

local function sideMatches(map, value, ep)
  if map.endpointById[value] then return ep.id == value end
  return ep.place == value
end

function API.GetAPIVersion() return API_VERSION end
function API.IsReady() return ready end
function API.Now() return DW.Now() end
function API.HasFeature(name)
  if type(name) ~= "string" then return false end
  return name == "routes" or name == "departures" or name == "arrivals"
    or name == "currentRide" or name == "currentFlight"
    or name == "playerContext" or name == "callbacks"
end

function API.GetRoutes()
  if notReady() then return nil, "not_ready" end
  local now, out = DW.Now(), {}
  for _, rec in ipairs(apiMap().routes) do out[#out + 1] = routeObject(rec, now) end
  return out
end

function API.GetRoute(routeId)
  if notReady() then return nil, "not_ready" end
  if badString(routeId) then return nil, "bad_argument" end
  local rec = apiMap().routeById[routeId]
  if not rec then return nil, "unknown_id" end
  for _, ep in ipairs(rec.endpoints) do ep.route = rec end
  for _, dir in ipairs(rec.directions) do dir.record = rec end
  return routeObject(rec, DW.Now())
end

function API.GetDocks(place)
  if notReady() then return nil, "not_ready" end
  if place ~= nil and badString(place) then return nil, "bad_argument" end
  local map, out = apiMap(), {}
  local list = place and map.endpointsByPlace[place] or map.endpoints
  if place and not list then return {} end
  for _, ep in ipairs(list) do out[#out + 1] = endpointObject(ep) end
  return out
end

function API.GetDirection(directionId)
  if notReady() then return nil, "not_ready" end
  if badString(directionId) then return nil, "bad_argument" end
  local dir = apiMap().directionById[directionId]
  if not dir then return nil, "unknown_id" end
  return directionObject(dir, DW.Now())
end

function API.GetRouteBetween(a, b)
  if notReady() then return nil, "not_ready" end
  if badString(a) or badString(b) then return nil, "bad_argument" end
  local map, out = apiMap(), {}
  if not (map.endpointById[a] or map.endpointsByPlace[a])
     or not (map.endpointById[b] or map.endpointsByPlace[b]) then return nil, "unknown_id" end
  for _, dir in ipairs(map.directions) do
    if sideMatches(map, a, dir.from) and sideMatches(map, b, dir.to) then
      out[#out + 1] = directionObject(dir, DW.Now())
    end
  end
  return out
end

function API.GetNextDeparture(directionId)
  if notReady() then return nil, "not_ready" end
  if badString(directionId) then return nil, "bad_argument" end
  local dir = apiMap().directionById[directionId]
  if not dir then return nil, "unknown_id" end
  return departureObject(dir, nil, DW.Now())
end

function API.GetDepartures(directionId, count)
  if notReady() then return nil, "not_ready" end
  if badString(directionId) or (count ~= nil and (type(count) ~= "number" or count % 1 ~= 0 or count < 1 or count > 10)) then
    return nil, "bad_argument"
  end
  local dir = apiMap().directionById[directionId]
  if not dir then return nil, "unknown_id" end
  local now, info, out = DW.Now(), DW:DepartureInfo(dir.record.route, dir.dock, DW.Now()), {}
  count = count or 3
  if not info.departsAt then return { departureObject(dir, nil, now, info) } end
  local period = info.period or dir.record.route.period
  for n = 0, count - 1 do
    out[#out + 1] = departureObject(dir, info.departsAt + n * period, now, info)
  end
  return out
end

function API.GetNextArrival(endpointId)
  if notReady() then return nil, "not_ready" end
  if badString(endpointId) then return nil, "bad_argument" end
  local map = apiMap()
  local ep = map.endpointById[endpointId]
  if not ep then return nil, "unknown_id" end
  local now = DW.Now()
  local ai = DW:ArrivalInfo(ep.route.route, ep.dock, now)
  if not ai then
    return { endpointId = endpointId, state = "unavailable", reason = "trip_unknown",
      approximate = false, ownConfirmed = false, underway = false }
  end
  local producer = DW:APIIdentityForRoute(ai.route)
  local via
  if producer then
    for _, dir in ipairs(producer.directions) do if dir.dock == ai.from then via = dir break end end
  end
  local dep = ai.departure or {}
  local out = {
    endpointId = endpointId, viaDirectionId = via and via.id or nil,
    arrivesAt = ai.arrivesAt,
    arrivesIn = ai.arrivesAt and math.max(0, ai.arrivesAt - now) or nil,
    underway = ai.underway and true or false,
    lane = via and dep.departsAt and DW:LaneIndexAt(ai.route, ai.from, dep.departsAt) or nil,
  }
  local s = scheduleFields(dep)
  for k, v in pairs(s) do out[k] = v end
  return out
end

function API.GetCurrentRide()
  if notReady() then return nil, "not_ready" end
  local row = DW:RideRows()[1]
  if not row then return nil end
  local r = DW.db.routes[row.key]
  local rec = DW:APIIdentityForRoute(r)
  if not rec then return nil end
  local dir
  for _, d in ipairs(rec.directions) do if d.dock == row.from then dir = d break end end
  local now = DW.Now()
  return {
    routeId = rec.id, directionId = dir and dir.id or nil,
    from = dir and dir.from.id or nil, to = dir and dir.to.id or nil,
    arrivesAt = row.arr, arrivesIn = row.arr and math.max(0, row.arr - now) or nil,
  }
end

function API.GetCurrentFlight()
  if notReady() then return nil, "not_ready" end
  local fl = DW.GetCurrentFlight and DW:GetCurrentFlight()
  return fl and copy(fl) or nil
end

function API.GetPlayerContext()
  if notReady() then return nil, "not_ready" end
  local map, at, seen = apiMap(), {}, {}
  for _, row in ipairs(DW:NearbyRows(true)) do
    local rec = DW:APIIdentityForRoute(DW.db.routes[row.key])
    if rec then
      for _, ep in ipairs(rec.endpoints) do
        if ep.dock == row.from and not seen[ep.id] then seen[ep.id], at[#at + 1] = true, ep.id end
      end
    end
  end
  table.sort(at)
  local _, _, _, instanceId = UnitPosition("player")
  if DW.secret(instanceId) then instanceId = nil end
  return { atEndpoints = at, riding = DW:IsRiding(), flying = DW.GetCurrentFlight and DW:GetCurrentFlight() ~= nil,
    faction = DW:MyFaction(),
    locale = GetLocale(), instanceId = instanceId }
end

function API.RegisterCallback(owner, event, fn)
  if notReady() then return nil, "not_ready" end
  if owner == nil or not eventNames[event] or type(fn) ~= "function" then return nil, "bad_argument" end
  listeners[event] = listeners[event] or {}
  local found
  for _, listener in ipairs(listeners[event]) do
    if listener.owner == owner then listener.fn, found = fn, listener break end
  end
  if not found then
    found = { owner = owner, fn = fn }
    listeners[event][#listeners[event] + 1] = found
  end
  if event == "READY" then enqueue("READY", { apiVersion = API_VERSION }, found) end
  if event == "ROUTE_UPDATED" and not next(routeFingerprints or {}) then
    routeFingerprints = {}
    for _, route in ipairs(API.GetRoutes()) do routeFingerprints[route.id] = encode(route) end
  end
  return true
end

function API.UnregisterCallback(owner, event)
  if owner == nil or not eventNames[event] then return nil, "bad_argument" end
  local group = listeners[event]
  if group then
    for n = #group, 1, -1 do if group[n].owner == owner then table.remove(group, n) end end
  end
  return true
end

function API.UnregisterAll(owner)
  if owner == nil then return nil, "bad_argument" end
  for _, group in pairs(listeners) do
    for n = #group, 1, -1 do if group[n].owner == owner then table.remove(group, n) end end
  end
  return true
end

local function scanDepartures()
  if not (hasListeners("DEPARTURE_SOON") or hasListeners("DEPARTED")) then return end
  local now, map = DW.Now(), apiMap()
  local active = {}
  for _, dir in ipairs(map.directions) do
    local info = DW:DepartureInfo(dir.record.route, dir.dock, now)
    if info.state == "scheduled" and info.departsAt then
      local dep = departureObject(dir, nil, now, info)
      local lane = dep.lane or 0
      local key = dir.id .. "|" .. lane .. "|" .. ("%.1f"):format(dep.departsAt)
      active[key] = true
      watchedDepartures[key] = watchedDepartures[key] or copy(dep)
      if dep.departsIn <= 60 and dep.departsIn > 0 and not soonSent[key] then
        soonSent[key] = true
        enqueue("DEPARTURE_SOON", dep)
      end
    end
  end
  for key, dep in pairs(watchedDepartures) do
    if not active[key] and dep.departsAt <= now + 1 then
      dep.departsIn = math.min(0, dep.departsAt - now)
      enqueue("DEPARTED", dep)
      watchedDepartures[key], soonSent[key] = nil, nil
    elseif dep.departsAt < now - 5 then
      watchedDepartures[key], soonSent[key] = nil, nil
    end
  end
end

local function scanRoutes()
  if not hasListeners("ROUTE_UPDATED") then return end
  local current = {}
  for _, route in ipairs(API.GetRoutes()) do
    local fingerprint = encode(route)
    current[route.id] = fingerprint
    if not routeFingerprints[route.id] then
      enqueue("ROUTE_UPDATED", { routeId = route.id, change = "added", route = route })
    elseif routeFingerprints[route.id] ~= fingerprint then
      enqueue("ROUTE_UPDATED", { routeId = route.id, change = "changed", route = route })
    end
  end
  for id in pairs(routeFingerprints) do
    if not current[id] then enqueue("ROUTE_UPDATED", { routeId = id, change = "removed" }) end
  end
  routeFingerprints = current
end

local function scanRide()
  if not (hasListeners("RIDE_STARTED") or hasListeners("RIDE_ENDED")) then return end
  local ride = API.GetCurrentRide()
  local oldId, newId = lastRide and lastRide.directionId, ride and ride.directionId
  if not lastRide and ride then enqueue("RIDE_STARTED", ride)
  elseif lastRide and not ride then enqueue("RIDE_ENDED", lastRide)
  elseif lastRide and ride and oldId ~= newId then
    enqueue("RIDE_ENDED", lastRide)
    enqueue("RIDE_STARTED", ride)
  end
  lastRide = ride and copy(ride) or nil
end

local function scanRestart()
  if not hasListeners("RESTART_UPDATED") then return end
  local at = DW.db and DW.db.restartAt
  if lastRestart ~= nil and at ~= lastRestart then
    enqueue("RESTART_UPDATED", { at = at, expected = at and at > DW.Now() or false })
  end
  lastRestart = at
end

local function eventTick()
  deliver()
  if not ready then return end
  scanDepartures()
  scanRoutes()
  scanRide()
  scanRestart()
end

function DW:APISetReady()
  if ready then return end
  ready = true
  lastRestart = self.db and self.db.restartAt
  if not eventTicker then eventTicker = C_Timer.NewTicker(1, eventTick) end
  enqueue("READY", { apiVersion = API_VERSION })
end
