-- Internal identity map used by DockWatch's public API.
-- IDs are language-neutral. Built-in IDs are permanent; learned IDs are
-- deterministic within one profile until a learned route is reset or merged.

local ADDON, ns = ...
if ns.DISABLED then return end
local DW = ns.DW

local function tramIdentity(r)
  local T = DW.TRAM_PATHS
  local da, db = r and r.docks and r.docks[r.a], r and r.docks and r.docks[r.b]
  if not (T and da and db and da.i == T.a[1] and db.i == T.b[1]) then return end
  local aIsA = math.abs(da.y - T.a[3]) <= math.abs(da.y - T.b[3])
  return T, aIsA
end

local function builtinIdentity(r)
  local e, aIsA = DW:Builtin(r)
  if e then return e, aIsA end
  return tramIdentity(r)
end

local function learnedBase(r)
  local a, b = tostring(r.a), tostring(r.b)
  if b < a then a, b = b, a end
  return "learned:" .. a .. "~" .. b
end

local function addRecord(map, rec)
  map.routes[#map.routes + 1] = rec
  map.routeById[rec.id] = rec
  for _, ep in ipairs(rec.endpoints) do
    map.endpoints[#map.endpoints + 1] = ep
    map.endpointById[ep.id] = ep
    map.endpointsByPlace[ep.place] = map.endpointsByPlace[ep.place] or {}
    map.endpointsByPlace[ep.place][#map.endpointsByPlace[ep.place] + 1] = ep
  end
  for _, dir in ipairs(rec.directions) do
    map.directions[#map.directions + 1] = dir
    map.directionById[dir.id] = dir
  end
end

local function record(r, key, id, stable, e, aIsA)
  local a, b, placeA, placeB
  if e then
    a = aIsA and r.a or r.b
    b = aIsA and r.b or r.a
    placeA, placeB = e.places[1], e.places[2]
  else
    a, b = r.a, r.b
    placeA, placeB = tostring(a), tostring(b)
  end
  local epA = { id = id .. ":a", routeId = id, side = "a", place = placeA, dock = a }
  local epB = { id = id .. ":b", routeId = id, side = "b", place = placeB, dock = b }
  return {
    id = id, stable = stable, route = r, key = key, definition = e,
    endpoints = { epA, epB },
    directions = {
      { id = id .. ":ab", routeId = id, from = epA, to = epB, dock = a },
      { id = id .. ":ba", routeId = id, from = epB, to = epA, dock = b },
    },
  }
end

function DW:BuildAPIIdentity()
  local map = {
    routes = {}, routeById = {}, endpoints = {}, endpointById = {},
    endpointsByPlace = {}, directions = {}, directionById = {},
  }
  if not (self.db and self.db.routes) then return map end

  local keys = {}
  for key in pairs(self.db.routes) do keys[#keys + 1] = key end
  table.sort(keys)

  -- Built-in duplicates represent the same public route. The first full saved
  -- key wins deterministically; normal login repair should already have merged
  -- any such copies.
  local usedBuiltin, learned = {}, {}
  for _, key in ipairs(keys) do
    local r = self.db.routes[key]
    local e, aIsA = builtinIdentity(r)
    if e and not usedBuiltin[e.id] then
      usedBuiltin[e.id] = true
      addRecord(map, record(r, key, e.id, true, e, aIsA))
    elseif not e then
      learned[#learned + 1] = { route = r, key = key, base = learnedBase(r) }
    end
  end

  local counts = {}
  for _, item in ipairs(learned) do
    counts[item.base] = (counts[item.base] or 0) + 1
    local n = counts[item.base]
    local id = item.base .. (n > 1 and ("#" .. n) or "")
    addRecord(map, record(item.route, item.key, id, false))
  end

  table.sort(map.routes, function(a, b) return a.id < b.id end)
  table.sort(map.endpoints, function(a, b) return a.id < b.id end)
  table.sort(map.directions, function(a, b) return a.id < b.id end)
  for _, list in pairs(map.endpointsByPlace) do
    table.sort(list, function(a, b) return a.id < b.id end)
  end
  return map
end

function DW:APIIdentityForRoute(r)
  if not r then return end
  for _, rec in ipairs(self:BuildAPIIdentity().routes) do
    if rec.route == r then return rec end
  end
end
