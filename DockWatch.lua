-- DockWatch: learns boat/zeppelin schedules by watching you ride them,
-- shares them with other DockWatch users, and shows countdowns on the
-- world map and in a small window when you're standing at a dock.

local ADDON, ns = ...
if ns.DISABLED then return end
local DW = ns.DW or {}
ns.DW = DW
local L = ns.L
DockWatch = DW

local getMeta     = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
local VERSION     = (getMeta and getMeta(ADDON, "Version")) or "0.0.0"
local BASE_VER    = VERSION:match("^(%d+%.%d+%.%d+)") or VERSION
local IS_DEV      = VERSION:find("%-dev$") ~= nil
DW.VERSION, DW.IS_DEV = VERSION, IS_DEV

-- Development clients use a separate message prefix and hidden channel, so
-- test schedules cannot enter the release network in either direction.
local PREFIX      = IS_DEV and "DockWatch2Dev" or "DockWatch2" -- v2: position-based docks
local CHANNEL     = ""
local peerChannelPassword
local TOL         = 5              -- seconds of slop when matching schedules
local STAYED_R    = 30             -- yards you can walk on deck and still be "aboard"
local MIN_P       = 60             -- shortest believable loop time
local MAX_P       = 1800           -- longest believable loop time
local MIN_TRIP    = 30             -- ignore "rides" shorter than this
local MIN_DIST    = 200            -- ...or that moved you less than this (yards)
DW.MIN_NEW_ROUTE_DIST = 500        -- unknown shorter rides are lifts/platforms, not transport routes
local DOCK_R      = 60             -- yards: sightings this close are the same dock
local STILL_SECS  = 3              -- must stand still this long before a ride counts
local NEAR_DOCK   = 150            -- default nearby dock range in yards
-- paths follow the addon's folder, so a test copy (DockWatchDev) finds its own files
local SOUND_FILE  = "Interface\\AddOns\\" .. ADDON .. "\\Sounds\\boat.ogg"
-- Places where more than one vehicle shares the same two stops, by instance.
-- Deeprun Tram: two trams on parallel tracks ~50 yards apart, leaving their
-- opposite ends at the same moment, so each platform gets a tram every half
-- loop. Both tracks count as one dock per end (wider radius); the schedule
-- is learned per platform, and a single tram's loop is `cars` times that.
-- `ends` names the two stops by position, since the zone text is the same
-- at both ends ("Deeprun Tram"). axis = which UnitPosition value runs along
-- the track; Ironforge's platform is near 8 on it, Stormwind's ~2500 yards on.
local MULTI = {
  [369] = { cars = 2, dockR = 200,
            ends = { axis = 2, { at = 8, name = "Ironforge" }, { at = 2500, name = "Stormwind" } },
            -- the two tracks, across the line (the other UnitPosition value)
            lanes = { axis = 1, { at = 5, name = "Portal Side Track" }, { at = -46, name = "Far Side Track" } } },
}
-- which track (lane index) a position on a multi-vehicle line is on
local function laneOf(i, p1, p2)
  local ln = MULTI[i] and MULTI[i].lanes
  if not ln then return end
  local v = (ln.axis == 1) and p1 or p2
  local best, bestD
  for n, l in ipairs(ln) do
    local dd = math.abs(v - l.at)
    if not bestD or dd < bestD then best, bestD = n, dd end
  end
  return best
end
-- the name of whichever end of a multi-vehicle line a dock is at
local function endName(d)
  local m = d and MULTI[d.i]
  local e = m and m.ends
  if not e then return end
  local v = (e.axis == 1) and d.x or d.y
  local best
  for _, stop in ipairs(e) do
    if not best or math.abs(v - stop.at) < math.abs(v - best.at) then best = stop end
  end
  return L[best.name]
end
-- Is a position close enough to one of a multi-vehicle line's terminal
-- platforms to count as a completed arrival?
local function atMultiEnd(i, p1, p2)
  local m = MULTI[i]
  local ends = m and m.ends
  if not (ends and p1 and p2) then return false end
  local v = (ends.axis == 1) and p1 or p2
  for _, stop in ipairs(ends) do
    if math.abs(v - stop.at) <= m.dockR then return true end
  end
  return false
end
local function dockRadius(i) return (MULTI[i] and MULTI[i].dockR) or DOCK_R end
-- is this dock on a multi-vehicle line (one that isn't on the city maps)?
function DW:IsMultiDock(d) return d and MULTI[d.i] ~= nil end
function DW:IsMultiInstance(i) return MULTI[i] ~= nil end

local function cars(r)
  if r.tramTrack then return 1 end
  for _, d in pairs(r.docks) do
    if MULTI[d.i] then return MULTI[d.i].cars end
  end
  return 1
end
DW.Cars = cars

local defaults = {
  routes = {}, frame = {},
  alert = true, alertSecs = 30, alertSound = "voices",
  share = true, channelConnectionMessages = false, locked = false, positioning = false, debug = false,
  pins = true, dockPins = true, mapList = {}, minimap = {},
  showWindow = true, showTooltip = true, showTrack = true,
  dockAnnounce = false, dockAnnounceChannel = "SAY", dockAnnounceLocked = true,
  dockAnnounceStyle = "friendly",
  simpleTooltips = false,
  familiarNames = false,                  -- display labels only; canonical names stay intact
  hideLearning = true, factionShow = "mine", -- "mine", "Horde", "Alliance" or "all"
  etaWindow = true, etaMinimap = true,     -- arrival countdown while riding
  routeLines = true,                       -- route lines on the world map
  mapLabelFont = "default", mapLabelFontSize = 13, mapLabelOutline = "OUTLINE",
  minimapLabelFont = "default", minimapLabelFontSize = 11, minimapLabelOutline = "OUTLINE",
  mapWindowAlpha = 0.75, mapWindowFont = "default", mapWindowFontSize = 12, mapWindowOutline = "OUTLINE",
  flightWindowAlpha = 0.9, flightWindowFont = "default", flightWindowFontSize = 12, flightWindowOutline = "OUTLINE",
  windowAlpha = 0.7, windowFont = "default", windowFontSize = 12, windowOutline = "OUTLINE",
  lineAlpha = 0.9,                         -- route-line opacity
  transportIconScale = 1,                 -- moving boat, zeppelin and tram icon size
  dockPinScale = 1,                       -- stationary dock timer size (14px minimum)
  boatDockIcon = "watch",
  zeppelinDockIcon = "watch",
  flightTimers = false,                    -- optional flight-map and in-flight timers
  flightAnnounce = false, flightAnnounceChannel = "PARTY", flightAnnounceStyle = "friendly",
  flightDisplay = "window",                -- "window", native-style "bar", or "quartz"
  boatsAlways = true,                      -- show boats waiting at the dock too
  lineDirOnly = true,                      -- only the line each boat is on now
  favoriteDirection = false,               -- one direction tracked from a map clock pin
}

local db, myName, myFaction
local prev, ride
local evRun, evFirst = 0, nil
local stillSince -- last time you (or something carrying you) moved
local lastHeard = {}

---------------------------------------------------------------------------
-- helpers
---------------------------------------------------------------------------
local function msg(...) print("|cff33ccffDockWatch:|r", ...) end
local function dbg(...) if db and db.debug then msg(...) end end

local function fmt(s)
  if not s then return "?" end
  s = math.max(0, math.floor(s + 0.5))
  return string.format("%d:%02d", math.floor(s / 60), s % 60)
end
DW.fmt = fmt

-- how long ago something happened, spelled out so it can't be mistaken for
-- a countdown or for hours: "45s", "6m 17s", "5h 12m", past two days "3d 4h"
local function fmtAgo(s)
  if not s then return "?" end
  s = math.max(0, math.floor(s + 0.5))
  if s < 60 then return L["%ds"]:format(s) end
  if s < 3600 then return L["%dm %ds"]:format(math.floor(s / 60), s % 60) end
  local m = math.floor(s / 60)
  if m < 2880 then return L["%dh %dm"]:format(math.floor(m / 60), m % 60) end
  return L["%dd %dh"]:format(math.floor(m / 1440), math.floor(m / 60) % 24)
end
DW.fmtAgo = fmtAgo

local function r1(v) return math.floor(v * 10 + 0.5) / 10 end

-- Server time with sub-second precision: GetServerTime() only ticks whole
-- seconds, so note the exact moment it rolls over and extend with GetTime().
local clockOffset, lastSec
local clockFrame = CreateFrame("Frame")
clockFrame:SetScript("OnUpdate", function()
  local st = GetServerTime()
  if st ~= lastSec then
    if lastSec then clockOffset = st - GetTime() end
    lastSec = st
  end
end)
function DW.Now()
  if clockOffset then return GetTime() + clockOffset end
  return GetServerTime()
end

-- Test builds keep a raw log of every measurement (trip times, dock waits,
-- departures and mid-route fixes) in the saved data, for checking baseline
-- times. Release builds don't.
local MLOG_MAX = 400
local replaying -- set while saved departures are replayed into a merged route
local function mlog(kind, r, from, v, src, extra)
  if not (IS_DEV and db) then return end
  if replaying then src = "merge" end
  db.mlog = db.mlog or {}
  local e = { t = r1(DW.Now()), k = kind, a = r and r.a, b = r and r.b, f = from,
              v = v and r1(v), s = src }
  if extra then for k2, v2 in pairs(extra) do e[k2] = v2 end end
  local log = db.mlog
  log[#log + 1] = e
  while #log > MLOG_MAX do table.remove(log, 1) end
end

-- Test builds also log what might tell us the server restarted: NPC ID
-- numbers once per zone per session, shutdown warnings and restarts noted.
local RLOG_MAX = 150
local function rlog(e)
  if not (IS_DEV and db) then return end
  db.restartLog = db.restartLog or {}
  e.t = e.t or r1(DW.Now())
  local log = db.restartLog
  log[#log + 1] = e
  while #log > RLOG_MAX do table.remove(log, 1) end
end

local STALE = 45 * 60 -- conflict handling
local DISPLAY_STALE = 48 * 60 * 60 -- age at which observed countdowns show "~"

-- In combat the game hands addons "secret" values that can't be compared.
local function secret(v) return issecretvalue ~= nil and issecretvalue(v) end
DW.secret = secret

local function dist(a1, a2, b1, b2)
  local d1, d2 = a1 - b1, a2 - b2
  return math.sqrt(d1 * d1 + d2 * d2)
end

local function placeName()
  local s = GetSubZoneText()
  if not s or s == "" then s = GetZoneText() end
  return s or ""
end

---------------------------------------------------------------------------
-- routes and schedule math
---------------------------------------------------------------------------
local function routeKey(x, y)
  if x < y then return x .. "|" .. y, x, y end
  return y .. "|" .. x, y, x
end

function DW:GetRoute(from, to, create)
  local key, a, b = routeKey(from, to)
  local r = db.routes[key]
  if not r and create then
    r = { a = a, b = b, deps = {}, dur = {}, docks = {}, paths = {} }
    db.routes[key] = r
  end
  return r, key
end

function DW:Other(r, id)
  if id == r.a then return r.b end
  return r.a
end

-- Docks are identified by where they are, not by name, so players on
-- different languages (and HandyNotes) all agree on which dock is which.
-- A dock's id is local to each player; shared data carries coordinates.
local function findDock(routes, i, x, y)
  local best, bestD
  for _, r in pairs(routes) do
    for id, d in pairs(r.docks) do
      if d.i == i then
        local dd = dist(d.x, d.y, x, y)
        if dd <= dockRadius(i) and (not bestD or dd < bestD) then best, bestD = id, dd end
      end
    end
  end
  return best
end

local function newDockId(i, x, y)
  return ("%d:%d:%d"):format(i, math.floor(x), math.floor(y))
end

-- An existing route whose two ends are near these two spots. A big ship's
-- deck is long, so where you stood can be well over DOCK_R from where
-- someone else stood on an earlier ride; matching both ends together keeps
-- that one route without merging separate piers that go different places.
local ROUTE_R = 150 -- yards
-- Docks known up front, by position (works in every game language), and
-- the faction each serves. A route's faction comes from its docks: Horde or
-- Alliance if either end is, neutral if both ends are neutral. A dock listed
-- without a faction, or not listed at all, gets it from who rides it. Every
-- dock here also catches off-pier sightings (SNAP_R below), so it can't be
-- saved twice.
local KNOWN_R = 150 -- yards
local KNOWN = {
  -- Horde zeppelin towers
  { 1, 1340, -4647, "Horde" },     -- Durotar (Orgrimmar)
  { 0, 2055, 266, "Horde" },       -- Tirisfal Glades (Undercity)
  { 0, -12434, 215, "Horde" },     -- Grom'gol Base Camp
  -- neutral
  { 0, -14271, 581, "both" },      -- Booty Bay
  { 1, -949, -3748, "both" },      -- Ratchet
  -- Alliance
  { 0, -8625, 1295, "Alliance" },  -- Stormwind Harbor
  { 1, 6560, 883, "Alliance" },    -- Auberdine (Mist's Edge)
  { 1, 8545, 1029, "Alliance" },   -- Rut'theran Village
  { 0, -3701, -569, "Alliance" },  -- Menethil Harbor (Baradin Bay)
  { 1, 6422, 818, "Alliance" },    -- Auberdine pier to Menethil (The Long Wash)
  { 0, -1090, -550, "Alliance" },  -- Southshore (Western Strand)
  { 0, -3900, -591, "Alliance" },  -- Menethil Harbor, pier to Theramore (Baradin Bay)
  { 1, -4018, -4747, "Alliance" }, -- Theramore Isle
  { 369, -15, 7, "Alliance" },     -- Deeprun Tram, Ironforge end
  { 369, -15, 2491, "Alliance" },  -- Deeprun Tram, Stormwind end
  -- Valanaar (Forever): a neutral boat to Dalaran from one pier, a Horde
  -- boat to Skywatcher Plateau from the other
  { 0, 517, 426, "both" },         -- Dalaran
  { 2991, 1842, 577, "both" },     -- Valanaar, pier for Dalaran
  { 2991, 1941, 1001, "Horde" },   -- Valanaar, pier for Skywatcher Plateau
  { 1, -794, 347, "Horde" },       -- Skywatcher Plateau
  -- neutral goblin boat (Forever)
  { 0, -8191, -5723, "both" },     -- Powderfuse Port
  { 1, -6939, -4950, "both" },     -- Steamwheedle Port
  -- Feralas ferry: reports from opposite ends of the deck at Feathermoon
  -- differ by ~203 yards. Keep this local; do not widen ROUTE_R globally.
  { 1, -4350, 2440, "Alliance" },  -- The Forgotten Coast
  { 1, -4300, 3274, "Alliance" },  -- Feathermoon Stronghold
}
-- Positions emitted by older clients that are not the actual pier, but are
-- unambiguously an existing known dock. Keep these narrow and explicit rather
-- than making every dock's matching radius large enough to merge nearby piers.
-- The first three fields are the reported spot; the fourth is KNOWN's dock.
DW.KNOWN_ALIASES = {
  { 1, 6741, 196, 7 },              -- old "Darkshore" end of Mist's Edge <-> Rut'theran
}
-- Off-pier sightings: a report from someone who hopped off early (or got
-- counted as arrived while the boat was still coming in) can land a few
-- hundred yards from the pier. Anything this close to a known dock counts
-- as that dock when matching routes, so it can't start a duplicate route.
local SNAP_R = 500 -- yards
-- the nearest known dock to a spot (index into KNOWN, and how far)
local function knownIdx(i, x, y)
  local best, bestD
  for n, k in ipairs(KNOWN) do
    if k[1] == i then
      local dd = dist(k[2], k[3], x, y)
      if dd <= SNAP_R and (not bestD or dd < bestD) then best, bestD = n, dd end
    end
  end
  for _, a in ipairs(DW.KNOWN_ALIASES) do
    if a[1] == i then
      local dd = dist(a[2], a[3], x, y)
      if dd <= KNOWN_R and (not bestD or dd < bestD) then best, bestD = a[4], dd end
    end
  end
  return best, bestD
end
-- are these two spots the same dock for route matching?
local function sameSpot(i1, x1, y1, i2, x2, y2)
  if i1 ~= i2 then return false end
  if dist(x1, y1, x2, y2) <= ROUTE_R then return true end
  local k = knownIdx(i1, x1, y1)
  return k ~= nil and k == knownIdx(i2, x2, y2)
end

local function findRoute(i1, x1, y1, i2, x2, y2)
  local bestA, bestB, bestD
  for _, r in pairs(db.routes) do
    for _, pair in ipairs({ { r.a, r.b }, { r.b, r.a } }) do
      local da, dbk = r.docks[pair[1]], r.docks[pair[2]]
      if da and dbk and da.i == i1 and dbk.i == i2 then
        local d1, d2 = dist(da.x, da.y, x1, y1), dist(dbk.x, dbk.y, x2, y2)
        if sameSpot(da.i, da.x, da.y, i1, x1, y1) and sameSpot(dbk.i, dbk.x, dbk.y, i2, x2, y2)
           and (not bestD or d1 + d2 < bestD) then
          bestA, bestB, bestD = pair[1], pair[2], d1 + d2
        end
      end
    end
  end
  -- not found by position: a sighting anywhere on the piers of a built-in
  -- route is that route, whoever recorded it and in whatever language
  if not bestA and DW.BuiltinRouteFor then return DW.BuiltinRouteFor(i1, x1, y1, i2, x2, y2) end
  return bestA, bestB
end

function DW:DockId(i, x, y)
  return findDock(db.routes, i, x, y) or newDockId(i, x, y)
end

-- Which writing system a name is in, from its UTF-8 bytes: Chinese
-- characters, Korean, Cyrillic, or Latin (accented letters included).
local function scriptOf(s)
  if s:find("[\228-\233]") then return "zh" end
  if s:find("[\234-\237]") then return "ko" end
  if s:find("[\208-\211]") then return "ru" end
  return "latin"
end
local MY_SCRIPT = ({ zhCN = "zh", zhTW = "zh", koKR = "ko", ruRU = "ru" })[GetLocale()] or "latin"
-- a name in a script your game can't be using (shared by a player on
-- another language's client), e.g. Chinese on an English client
local function foreign(s) return s ~= nil and s ~= "" and scriptOf(s) ~= MY_SCRIPT end
DW.ForeignName = foreign

-- the zone a dock is in, in your game's language
local CONTINENTS = { 1414, 1415, 12, 13 }
local function zoneName(d)
  if not (C_Map and C_Map.GetMapInfoAtPosition and CreateVector2D) then return end
  for _, m in ipairs(CONTINENTS) do
    local ok, _, pos = pcall(C_Map.GetMapPosFromWorldPos, d.i, CreateVector2D(d.x, d.y), m)
    local mx, my
    if ok and pos then mx, my = pos:GetXY() end
    if mx and mx >= 0 and mx <= 1 and my >= 0 and my <= 1 then
      local ok2, info = pcall(C_Map.GetMapInfoAtPosition, m, mx, my)
      if ok2 and info and info.mapID ~= m and info.name and info.name ~= "" then return info.name end
      return
    end
  end
end

-- display name for a dock, in this order:
--   1. on English clients, a built-in route's English name (whichever spot
--      on the pier or language the route was learned from)
--   2. a name in your game's language: your own client's (from your rides)
--      or one shared by a player on the same language (noted since 1.3.0)
--   3. the same dock, or one at the same spot, named in your language on
--      another route
--   4. the zone it's in, in your game's language
--   5. a name saved by an older version, which didn't note the language: it
--      may be another language written in your alphabet ("Nebelrand"), so
--      it's only used when nothing else is known
-- A name in another alphabet is never shown.
local EN_CLIENT = (GetLocale() or ""):sub(1, 2) == "en"
local MY_LOC = GetLocale() or ""
local function ownLang(d)
  return d and d.name and d.name ~= "" and d.loc == MY_LOC and d.name or nil
end
local function legacyName(d)
  return d and d.name and d.name ~= "" and d.loc == nil and not foreign(d.name) and d.name or nil
end
DW.OwnLangName = ownLang

-- Steps 3-5 for one dock. Cached for a while, since tooltips ask every frame.
local altCache = setmetatable({}, { __mode = "k" })
local function nativeName(d, id)
  local c = altCache[d]
  local now = GetTime()
  if c and now - c.t < 30 then return c.name end
  local found, old
  for _, o in pairs(db.routes) do
    for oid, od in pairs(o.docks) do
      if oid == id or sameSpot(od.i, od.x, od.y, d.i, d.x, d.y) then
        found = ownLang(od)
        if found then break end
        old = old or legacyName(od)
      end
    end
    if found then break end
  end
  found = found or zoneName(d) or old
  altCache[d] = { name = found, t = now }
  return found
end

function DW:Name(r, id)
  local d = r.docks[id]
  local en = endName(d)
  if en then return en end
  -- built-in routes on English clients: always the same English names,
  -- whatever spot on the pier or language the route was learned from
  if EN_CLIENT and (id == r.a or id == r.b) and DW.BUILTIN_PATHS then
    local e, aIsA = self:Builtin(r)
    if e and e.names then return e.names[((id == r.a) == aIsA) and 1 or 2] end
  end
  local own = ownLang(d)
  if own then return own end
  if d then return nativeName(d, id) or "?" end
  -- (no such dock on this route: the same dock on another one)
  for _, o in pairs(db.routes) do
    local od = o.docks[id]
    if od then return endName(od) or nativeName(od, id) or "?" end
  end
  return "?"
end

-- Presentation aliases only. Name(), saved docks, API names and peer data
-- retain their canonical identities regardless of this setting.
do
  local aliases = {
    ["Mist's Edge"] = "Darkshore",
    ["The Long Wash"] = "Darkshore",
    ["Baradin Bay"] = "Menethil",
    ["Western Strand"] = "Southshore",
    ["Theramore Isle"] = "Theramore",
    ["Grom'gol Base Camp"] = "Stranglethorn Vale",
    ["Rut'theran Village"] = "Rut'theran",
    ["Steamwheedle Port"] = "Tanaris",
    ["Tirisfal Glades"] = "Undercity",
    ["Durotar"] = "Orgrimmar",
    ["Stormwind Harbor"] = "Stormwind",
  }
  function DW:EndpointDisplayName(endpoint, familiar)
    if not endpoint then return "?" end
    if endpoint.place == "western-strand" then return L["Southshore"] end
    if familiar then
      for _, route in ipairs(self.BUILTIN_PATHS or {}) do
        for side, place in ipairs(route.places or {}) do
          if place == endpoint.place then
            local canonical = route.names and route.names[side]
            if canonical and aliases[canonical] then return L[aliases[canonical]] end
          end
        end
      end
      if aliases[endpoint.name] then return L[aliases[endpoint.name]] end
    end
    return endpoint.name or "?"
  end
  function DW:DisplayName(r, id)
    if id == r.a or id == r.b then
      local e, aIsA = self:Builtin(r)
      local side = ((id == r.a) == aIsA) and 1 or 2
      if e and e.circuitIndex and e.places[side] == "western-strand" then return L["Southshore"] end
      local canonical = e and e.names and e.names[side]
      if db and db.familiarNames and canonical and aliases[canonical] then return L[aliases[canonical]] end
    end
    return self:Name(r, id)
  end
end

local function fits(d, c)
  local n = math.floor(d / c + 0.5)
  return n >= 1 and math.abs(d - n * c) <= TOL, n
end

-- Loop time you'd expect from what we've measured directly:
-- trip there + wait there + trip back + wait back (per vehicle; divided by
-- the number of vehicles, since that's how often one leaves each dock).
local function expected(r)
  local da, dbk = r.dur[r.a], r.dur[r.b]
  local w = r.wait or {}
  local wa, wb = w[r.a], w[r.b]
  if not (da and dbk and (wa or wb)) then return nil end
  return (da + dbk + (wa or wb) + (wb or wa)) / cars(r)
end
DW.Expected = expected

-- Does loop time `c` make physical sense? Using the latest departure in each
-- direction plus both trip times, work out how long the boat would sit at
-- each dock. Real dock stops are short; a wrong loop implies a huge one.
-- Returns nil when there isn't enough data to judge.
local MAX_WAIT = 180
local function plausible(r, c)
  local la, lb = r.deps[r.a], r.deps[r.b]
  local da, dbk = r.dur[r.a], r.dur[r.b]
  if not (la and lb and #la > 0 and #lb > 0 and da and dbk) then return nil end
  local wb = (lb[#lb] - la[#la] - da) % c   -- wait at b before leaving b
  if wb > c - TOL then wb = wb - c end
  local wa = c * cars(r) - da - dbk - wb    -- wait at a before leaving a
  return wb >= -TOL and wb <= MAX_WAIT and wa >= -TOL and wa <= MAX_WAIT
end
DW.Plausible = plausible

-- What loop time to expect when choosing between several that fit equally
-- well. Measured trips + waits when we have them; otherwise the trips plus a
-- typical one-minute stop at each end (boats and zeppelins dock for about a
-- minute); with nothing measured at all, a typical 4-minute loop. Returns the
-- loop and whether it was measured (true) or only guessed (false).
local TYPICAL_STOP, TYPICAL_LOOP = 60, 240
local function guessLoop(r)
  local exp = expected(r)
  if exp then return exp, true end
  local da, dbk = r.dur[r.a], r.dur[r.b]
  if da or dbk then
    return ((da or dbk) + (dbk or da) + 2 * TYPICAL_STOP) / cars(r), false
  end
  return TYPICAL_LOOP / cars(r), false
end

-- Loop time = the period that every gap between departures from the same
-- dock is (nearly) a whole multiple of. When several fit, prefer the one
-- closest to the expected loop (see guessLoop). Seeing only every 5th boat
-- makes 5x the real loop fit too, so "the largest that fits" is wrong.
local function estimate(r)
  local diffs = {}
  for _, list in pairs(r.deps) do
    for i = 1, #list do
      for j = i + 1, #list do
        local d = math.abs(list[j] - list[i])
        if d > TOL then diffs[#diffs + 1] = d end
      end
    end
  end
  local exp = expected(r)
  if #diffs == 0 then
    if exp and not r.period then r.period = exp end -- provisional
    return true
  end
  local guess, measured = guessLoop(r)

  -- Verified circuits can have only one measured leg, making guessLoop
  -- much shorter than the real circuit. Validate their known period directly
  -- instead of letting that incomplete guess force a full search per packet.
  local builtin = DW.Builtin and DW:Builtin(r)
  local baseline = builtin and builtin.base and builtin.base.loop
  if baseline then
    local c = r.period
    if not c or math.abs(c - baseline) > 0.02 * baseline then c = baseline end
    local ok = true
    for _, e in ipairs(diffs) do
      if not fits(e, c) then ok = false break end
    end
    if ok then r.period = c return true end
  end

  -- Keep the current loop if every gap still fits and it's near what we'd
  -- expect (within 20% of measured trips + waits, or 50% of a guess).
  -- (on lines with several vehicles always re-check: seeing just one of
  -- them makes a whole multiple of the real interval fit too)
  if r.period and cars(r) == 1
     and math.abs(r.period - guess) <= (measured and 0.2 or 0.5) * guess
     and plausible(r, r.period) ~= false then
    local ok = true
    for _, e in ipairs(diffs) do
      if not fits(e, r.period) then ok = false break end
    end
    if ok then return true end
  end

  -- a loop can't be shorter than the trip there plus the trip back
  -- (shared between vehicles when several run the route)
  local minLoop = math.max(MIN_P, ((r.dur[r.a] or 0) + (r.dur[r.b] or 0)) / cars(r))

  -- Only a candidate fitting EVERY gap can be accepted. Reject on the first
  -- mismatch, and don't rescore candidates that cannot beat an accepted one.
  -- Short gaps reject aliases cheaply; keep diffs unchanged for the final fit.
  local checks = {}
  for i, d in ipairs(diffs) do checks[i] = d end
  table.sort(checks)
  local bestC, bestOk
  local seen = {}
  for _, d in ipairs(diffs) do
    for k = 1, 30 do
      local c = d / k
      if c < minLoop then break end
      if c <= MAX_P and not seen[c] then
        seen[c] = true
        local ok = plausible(r, c) ~= false
        local better
        if not bestC then
          better = true
        else
          if ok ~= bestOk then
            better = ok
          elseif cars(r) > 1 then
            -- several vehicles: if you only saw one of them, its loop fits
            -- too; the platform interval is the shortest that fits
            better = c < bestC
          else
            better = math.abs(c - guess) < math.abs(bestC - guess)
          end
        end
        if better then
          local allFit = true
          for _, e in ipairs(checks) do
            if not fits(e, c) then allFit = false break end
          end
          if allFit then bestC, bestOk = c, ok end
        end
      end
    end
  end
  if not bestC then return false end

  local sd, sn = 0, 0
  for _, e in ipairs(diffs) do
    local _, n = fits(e, bestC)
    sd, sn = sd + e, sn + n
  end
  r.period = sd / sn
  return true
end

-- Fit the loop time across every sighting (not just the latest) and work out
-- a best-estimate "anchor" departure for each dock. Averages out timing noise,
-- so more sightings = less drift.
local function fitAnchors(r, allowVerifiedFit)
  r.anchor = {}
  local T = r.period
  if not T then return end
  local sxx, sxy, groups = 0, 0, {}
  for from, list in pairs(r.deps) do
    if #list > 0 then
      local t0, ns = list[1], {}
      for i, t in ipairs(list) do ns[i] = math.floor((t - t0) / T + 0.5) end
      groups[from] = ns
      if #list >= 2 then
        local nm, tm = 0, 0
        for i, t in ipairs(list) do nm, tm = nm + ns[i], tm + t end
        nm, tm = nm / #list, tm / #list
        for i, t in ipairs(list) do
          sxx = sxx + (ns[i] - nm) ^ 2
          sxy = sxy + (ns[i] - nm) * (t - tm)
        end
      end
    end
  end
  if sxx > 0 then
    local fitT = sxy / sxx
    -- Verified intervals are constants; observations only determine phase.
    local verified = DW:VerifiedTiming(r)
    if (allowVerifiedFit or not verified) and math.abs(fitT - T) <= TOL then T = fitT r.period = fitT end
  end
  for from, ns in pairs(groups) do
    local list, sum = r.deps[from], 0
    for i, t in ipairs(list) do sum = sum + (t - ns[i] * T) end
    r.anchor[from] = sum / #list
  end
end

-- Verified times remain authoritative. Ordinary observations adjust phase,
-- while measured samples remain evidence for investigating baseline changes.
-- Keep measured evidence separate from verified schedule constants.
function DW:VerifiedTiming(r, from)
  if not (r and r.docks) then return end
  for _,id in ipairs({r.a,r.b}) do
    local d=r.docks[id]
    if not (d and type(d.x)=="number" and type(d.y)=="number") then return end
  end
  local e, aIsA = self:Builtin(r)
  local b = e and e.base
  if b then
    local atA = (from == r.a) == aIsA
    return b.loop, b[atA and "ab" or "ba"], b[atA and "wa" or "wb"]
  end
  local ia = self.TramEnds and self.TramEnds(r)
  if ia then
    b = self:TramTimingBase(r)
    return b.interval * (r.tramTrack and 2 or 1), b[from == ia and "ab" or "ba"], b[from == ia and "wa" or "wb"]
  end
end

-- Remote measurements can confirm a protected phase within observation
-- tolerance; they cannot walk it away one small adjustment at a time.
-- Direct local carried-motion/path evidence establishes a corrected phase.
function DW:RememberOwnBoatDeparture(r, from, t)
  local entry = self:Builtin(r)
  if not entry or not entry.base or not entry.base.loop then return end
  if r.peerRideAnchor then r.peerRideAnchor[from] = nil end
  if self.LearnMeasuredBoatLoop then self:LearnMeasuredBoatLoop(r, from, t, entry) end
end

function DW:ProtectedPhase(r, from)
  local guard = r.phaseGuard
  local function own(id)
    local t = type(guard) == "table" and guard[id]
    if type(t) == "number" and t == t and t > -math.huge and t < math.huge
        and not (db.restartAt and DW.Now() >= db.restartAt and t < db.restartAt) then return t end
  end
  local t = own(from)
  if t then return t end
  if r.tramTrack then
    local seed = self:TramSeedLane(r, from)
    return seed and seed.t
  end
  local other = self:Other(r, from)
  local _, trip = self:VerifiedTiming(r, other)
  local _, _, wait = self:VerifiedTiming(r, from)
  t = own(other)
  if t and trip and wait then return t + trip + wait end
  local tram = self.TramSeedLane and self:TramSeedLane(r, from)
  if tram then return tram.t end

end

local function applyBase(r)
  local e, aIsA = DW:Builtin(r)
  local b = e and e.base
  if not b then return false end
  local period = r.localPeriod or r.circuitPeriod
  if type(period) ~= "number" or not b.loop or not (math.abs(period - b.loop) <= 0.02 * b.loop) then
    period = b.loop
  end
  local measured = DW.MeasurementValue and DW:MeasurementValue(r, r.a, "L")
  period = measured or period
  local changed = r.period ~= period
  for _, id in ipairs({r.a, r.b}) do
    local _, trip, wait = DW:VerifiedTiming(r, id)
    if DW.MeasurementValue then
      trip = DW:MeasurementValue(r, id, "T") or trip
      wait = DW:MeasurementValue(r, id, "W") or wait
    end
    if trip then r.dur[id] = trip end
    if wait then r.wait = r.wait or {} r.wait[id] = wait end
  end
  if period then r.period = period end
  return changed
end

function DW:RefreshMeasuredTiming(entry)
  for _, r in pairs(db.routes) do
    local known = self:Builtin(r)
    if known == entry or (entry.circuitIndex and known and known.circuitIndex) then
      if applyBase(r) then
        self:SanitizeVerifiedDepartures(r)
        fitAnchors(r)
      end
    end
  end
  if self.RefreshMap then self:RefreshMap() end
end

-- A restart warning takes effect only when its timestamp is reached.
function DW:TimingCutoff(r, now)
  local restart = db and db.restartAt
  return math.max(r.resetAt or 0, restart and restart <= now and restart or 0)
end

local rawEstimate = estimate
estimate = function(r)
  local verified = DW:VerifiedTiming(r)
  if verified then
    -- Validate evidence against the fixed interval before changing anchors.
    -- A baseline repair is not proof that an incompatible departure fits.
    r.period = verified
    applyBase(r)
    verified = r.period
    if DW.ApplyTramBase then DW:ApplyTramBase(r, false) end
    local cutoff = DW:TimingCutoff(r, DW.Now())
    for _, list in pairs(r.deps) do
      for i = #list, 1, -1 do
        if list[i] < cutoff then break end
        for j = i + 1, #list do
          local gap = list[j] - list[i]
          if gap > TOL and not fits(gap, verified) then return false end
        end
      end
    end
    fitAnchors(r)
    return true
  end
  local ok = rawEstimate(r)
  if ok then fitAnchors(r) end
  if applyBase(r) then fitAnchors(r) ok = true end
  if DW.ApplyTramBase then
    local _, changed = DW:ApplyTramBase(r, false)
    if changed then fitAnchors(r) ok = true end
  end
  return ok
end

-- Your own recent sighting of this route, if you've confirmed it yourself
-- within STALE of `t` (and the schedule hasn't been reset since).
local function ownFresh(r, t)
  local newest
  for x, ot in pairs(r.own or {}) do
    local list = r.deps[x]
    if list then
      for _, v in ipairs(list) do
        if math.abs(v - ot) <= TOL and (not newest or ot > newest) then newest = ot end
      end
    end
  end
  return newest and t - newest <= STALE
end

-- does departure `t` from `from` agree with the held-aside time? (a restart
-- shifts when the boats run, not how long their loop is)
local function agreesWithHeld(r, from, t)
  local h = r.held
  if not (h and h.from == from and r.period) then return false end
  local d = math.abs(t - h.t)
  if d <= TOL then return true end
  local n = math.floor(d / r.period + 0.5)
  return n >= 1 and math.abs(d - n * r.period) <= TOL
end

local releasing -- set while a held-aside time is being let in (see CheckHeld)
-- set while a departure worked out aboard (the point check) is added: that
-- comes from matching your position to a path, not from watching the boat
-- leave, so it's never taken as proof the server restarted
local fromFix

-- Repair legacy phase evidence against the protected interval. Keep the
-- newest observation and only a mutually consistent cluster; preserve lane
-- references and archive rejected timestamps for diagnosis (bounded history).
function DW:SanitizeVerifiedDepartures(r)
  if not self:VerifiedTiming(r) then return end
  r.phaseRepair = r.phaseRepair or {}
  local cutoff = self:TimingCutoff(r, DW.Now())
  for from, list in pairs(r.deps) do
    local keep, rejected = {}, {}
    for i = #list, 1, -1 do
      local t, compatible = list[i], true
      local reference = self:ProtectedPhase(r, from)
      if t >= cutoff then
        if reference then
          local n=math.floor((t-reference)/r.period+0.5)
          if math.abs(t-reference-n*r.period)>TOL then compatible=false end
        end
        for _, k in ipairs(keep) do
          local gap = math.abs(t - k)
          if gap > TOL and not fits(gap, r.period) then compatible = false break end
        end
      end
      if compatible then table.insert(keep, 1, t) else table.insert(rejected, 1, t) end
    end
    if #rejected > 0 then
      r.deps[from] = keep
      r.phaseRepair[from] = { at = DW.Now(), rejected = rejected }
      if r.own and r.own[from] then
        local found
        for _,t in ipairs(keep) do if math.abs(t-r.own[from]) <= TOL then found=true end end
        if not found then r.own[from]=nil end
      end
    end
  end
end

-- At load: every route with a baseline gets it. When the built-in times in
-- DockWatchPaths.lua change (DW.BUILTIN_VERSION), any fine-tuning starts over
-- from the new verified trip and wait times. An update that doesn't touch
-- them keeps what was learned. (Older builds stamped the addon version too,
-- so moving to this one resets once.)
function DW:ApplyBaselines()
  local stamp = "b/" .. tostring(DW.BUILTIN_VERSION)
  local reset = db.baseVer ~= stamp
  -- (said a few seconds after login: some chat addons rebuild the chat
  -- window after addons load and drop anything printed before that)
  if reset then DW.baseResetNote = true end
  for _, r in pairs(db.routes) do
    local e = self:Builtin(r)
    if e and e.base then
      if reset then r.period, r.dur, r.wait, r.trips = nil, {}, nil, nil end
      applyBase(r)
      self:SanitizeVerifiedDepartures(r)
      fitAnchors(r)
    elseif self.ApplyTramBase and self:ApplyTramBase(r, reset) then
      self:SanitizeVerifiedDepartures(r)
      fitAnchors(r)
    end
  end
  db.baseVer = stamp
end

-- The Deeprun Tram's verified times (TRAM_PATHS in DockWatchPaths.lua):
-- which of a tram route's docks is the Ironforge end (a) and which the
-- Stormwind end (b).
local function tramEnds(r)
  local T = DW.TRAM_PATHS
  if not (r and r.docks) then return end
  local da, dbk = r.docks[r.a], r.docks[r.b]
  if not (T and da and dbk and MULTI[da.i] and da.i == T.a[1] and dbk.i == T.a[1]) then return end
  local ax = MULTI[da.i].ends.axis
  local function v(d) return ax == 1 and d.x or d.y end
  local ta, tb = ax == 1 and T.a[2] or T.a[3], ax == 1 and T.b[2] or T.b[3]
  local va, vb = v(da), v(dbk)
  local daAtA, dbAtA = math.abs(va - ta) < math.abs(va - tb), math.abs(vb - ta) < math.abs(vb - tb)
  -- Both docks must be at opposite ends of the tunnel. Without this, an old
  -- same-platform/cross-track false route can masquerade as the shipped tram.
  if daAtA == dbAtA then return end
  local endR = MULTI[da.i].dockR
  if daAtA then
    if math.abs(va - ta) > endR or math.abs(vb - tb) > endR then return end
    return r.a, r.b
  end
  if math.abs(vb - ta) > endR or math.abs(va - tb) > endR then return end
  return r.b, r.a
end
DW.TramEnds = tramEnds

-- The shared dock geometry owns two independent schedules. The legacy
-- combined schedule is retained as history; only a paired own reference
-- can be migrated onto an identified physical rail.
function DW:TramTrack(r, lane)
  if lane ~= 1 and lane ~= 2 then return end
  local ia, ib = tramEnds(r)
  if not ia then return end
  if r.tramTrack then return r.tramTrack == lane and r or nil end
  local T = self.TRAM_PATHS
  local seed = T.trackSeed[lane]
  r.railSchedules = r.railSchedules or {}
  local track = r.railSchedules[lane]
  if track then
    if track.seedRevision ~= T.trackSeedRevision then
      self:ApplyTramBase(track,false)
      track.seed = { [ia] = seed.a, [ib] = seed.b }
      track.seedRevision = T.trackSeedRevision
    end
    return track
  end
  track = {a=r.a,b=r.b,docks=r.docks,dur={},wait={},deps={},paths={},tramTrack=lane}
  self:ApplyTramBase(track,false)
  track.seedRevision = T.trackSeedRevision
  track.seed = { [ia] = seed.a, [ib] = seed.b }
  for _, dock in ipairs({ ia, ib }) do
    local saved=r.lane and r.lane[dock]
    local own=r.own and r.own[dock]
    if saved and saved.n==lane and type(own)=="number" and math.abs(saved.t-own)<0.11
       and r.pathEvidence and r.pathEvidence[dock]==own then
      track.deps[dock]={own}
      track.own=track.own or {}; track.own[dock]=own
      track.phaseGuard=track.phaseGuard or {}; track.phaseGuard[dock]=own
      track.pathEvidence=track.pathEvidence or {}; track.pathEvidence[dock]=own
    end
  end
  r.railSchedules[lane]=track
  return track
end
function DW:TramWireTrackX(r, from, rail)
  local ironforge, stormwind = self.TramEnds(r)
  local lane = ironforge and self.TRAM_PATHS.lanes[rail]
  if not lane or (from ~= ironforge and from ~= stormwind) then return end
  return (from == ironforge and lane.ab or lane.ba)[1][3]
end

function DW:TramTimingBase(r)
  local paths=self.TRAM_PATHS
  return paths.trackBase[r.tramTrack] or paths.base
end

function DW:ApplyTramBase(r, reset)
  local ia, ib = tramEnds(r)
  if not ia then return false end
  local b = self:TramTimingBase(r)
  if reset then r.dur, r.wait, r.trips = {}, nil, nil end
  -- Walking/jitter after arrival can extend a recorded ride. The tram's
  -- verified journey must not become that platform movement's duration.
  for _, item in ipairs({ { ia, b.ab }, { ib, b.ba } }) do
    local id, baseline = item[1], item[2]
    r.dur[id] = baseline
    local samples = r.trips and r.trips[id]
    if samples then
      for n = #samples, 1, -1 do
        if math.abs(samples[n] - baseline) > TOL then table.remove(samples, n) end
      end
    end
  end
  r.wait = r.wait or {}
  r.wait[ia] = b.wa
  r.wait[ib] = b.wb
  local changed = false
  local period = b.interval * (r.tramTrack and 2 or 1)
  if r.period ~= period or reset then
    r.period, changed = period, true
  end
  return true, changed
end

-- Keep the preceding active evidence separate from the replacement fit.
function DW:ArchivePhase(r, reason)
  if not next(r.deps) then return end
  r.phaseHistory = r.phaseHistory or {}
  local deps = {}
  for dock, list in pairs(r.deps) do
    deps[dock] = {}
    for i, at in ipairs(list) do deps[dock][i] = at end
  end
  local history = r.phaseHistory
  history[#history + 1] = { deps = deps, period = r.period, reason = reason, savedAt = DW.Now() }
  if #history > 8 then table.remove(history, 1) end
end

function DW:AddDeparture(r, from, t, remote, sender)
  -- A delayed peer packet must not revive a phase invalidated globally.
  if remote and db.restartAt and DW.Now() >= db.restartAt and t < db.restartAt then return false end
  if remote and not replaying then
    local period, reference = r.period or self:VerifiedTiming(r), self:ProtectedPhase(r, from)
    if period and reference then
      local n = math.floor((t-reference)/period+0.5)
      if math.abs(t-reference-n*period)>TOL then
        return false, "outside_protected_phase"
      end
    end
  end
  -- After a restart reset, shared times from before it belong to the old
  -- schedule. Without this they'd slip into the far dock's empty list.
  -- (one loop of slack: the far dock's boat can leave a bit before ours)
  if remote and r.resetAt and t < r.resetAt - (r.period or 600) then return false end
  -- a direction a known circuit boat never goes (see CIRCUITS)
  if DW:CircuitNoDep(r, from) then return false end
  -- newest departure we knew before this one, to tell if the schedule was stale
  local before = 0
  for _, l in pairs(r.deps) do
    for _, v in ipairs(l) do if v > before then before = v end end
  end
  r.deps[from] = r.deps[from] or {}
  local list = r.deps[from]
  local verified = self:VerifiedTiming(r)
  local cutoff = verified and self:TimingCutoff(r, DW.Now()) or 0
  for i, v in ipairs(list) do
    if (v >= cutoff or t < cutoff) and math.abs(v - t) <= TOL then
      -- A validated local start can replace a peer estimate of this crossing.
      if not (verified and not remote and not replaying and t >= cutoff
          and (not r.own or r.own[from] ~= v or v < cutoff)) then
        return false, "dup"
      end
      table.remove(list, i)
      break
    end
  end
  table.insert(list, t)
  table.sort(list)
  while #list > 20 do table.remove(list, 1) end

  if not estimate(r) then
    -- merging a copy (see foldRoute): its times that don't fit are dropped,
    -- never allowed to reset the schedule (another player's copy of a route
    -- can be a few seconds off)
    if replaying then
      for i, v in ipairs(list) do
        if v == t then table.remove(list, i) break end
      end
      estimate(r)
      return false, "misfit"
    end
    local newest = 0
    for _, l in pairs(r.deps) do
      for _, v in ipairs(l) do if v > newest then newest = v end end
    end
    -- a held-aside time from someone else that's gone stale is dropped
    if r.held and t - r.held.t > 2 * STALE then r.held = nil end
    -- Someone else's time that doesn't fit a schedule you confirmed yourself
    -- recently: hold it aside instead of wiping yours. It takes over if a
    -- second player (or your own sighting) agrees with it, or once your own
    -- sighting is more than STALE old.
    local backed = agreesWithHeld(r, from, t) and (not remote or
      (r.held.sender ~= sender and math.abs(t - r.held.t) > TOL))
    if remote and t >= newest and not backed and not releasing and before > 0 and t - before <= STALE then
      for i, v in ipairs(list) do
        if v == t then table.remove(list, i) break end
      end
      estimate(r)
      if agreesWithHeld(r, from, t) then
        -- the same player again: keep their newest time, say nothing new
        if t > r.held.t then r.held.t = t end
      else
        r.held = { from = from, t = t, sender = sender }
        dbg("held aside a time from", sender or "?", "for", DW:Name(r, r.a), "<->", DW:Name(r, r.b),
          "(doesn't fit your own recent sighting; waiting for a second report)")
      end
      return false
    end
    if t >= newest then
      -- Doesn't fit the old schedule and it's the newest info we have:
      -- almost certainly a server restart reset the boats.
      -- how far off it was from the nearest departure the old schedule expected
      local off
      if r.period then
        local pred = DW:NextDeparture(r, from, t - r.period / 2)
        if pred then off = t - pred end
      end
      dbg("schedule reset for", DW:Name(r, r.a), "<->", DW:Name(r, r.b),
        "(a departure didn't fit the old schedule"
        .. (off and (": " .. (off < 0 and "-" or "+") .. fmt(math.abs(off)) .. " from the expected time") or "") .. ")")
      DW:ArchivePhase(r, "timing correction")
      r.deps = {}
      r.lane = nil -- which-track references belong to the old schedule
      r.deps[from] = { t }
      r.resetAt = t
      if backed then
        -- the held-aside time was right after all: it's part of the new schedule
        if math.abs(r.held.t - t) > TOL then
          table.insert(r.deps[from], r.held.t)
          table.sort(r.deps[from])
          r.resetAt = math.min(t, r.held.t)
        end
        dbg("a second report agrees with the time held aside: using it")
      end
      r.held = nil
      fitAnchors(r)
      -- One sighting disagreeing with a recently confirmed schedule isn't
      -- shared until a second one backs it up (data from others was already
      -- confirmed). If the old schedule was stale anyway (no sighting for
      -- STALE), this is almost surely a restart: share it right away.
      local stale = t - before > STALE
      r.unconfirmed = (not remote and not stale and not backed) or nil
      if stale and not remote then dbg("old schedule was stale, sharing the new time right away") end
      return true
    else
      -- Old, conflicting info from someone else: drop it.
      for i, v in ipairs(list) do
        if v == t then table.remove(list, i) break end
      end
      estimate(r)
      return false
    end
  end
  r.unconfirmed = nil
  return true
end

-- log every departure that comes in, yours or shared, and whether it was used
-- (a shared time we already had isn't logged: everyone re-shares their
-- latest times, and those repeats would push real measurements out of the log)
do
  local rawAdd = DW.AddDeparture
  function DW:AddDeparture(r, from, t, remote, sender)
    local ok, why = rawAdd(self, r, from, t, remote, sender)
    if ok and not replaying and (not remote or (self:Builtin(r) and not self:ProtectedPhase(r, from))) then
      r.phaseGuard = type(r.phaseGuard) == "table" and r.phaseGuard or {}
      if not r.phaseGuard[from] or t >= r.phaseGuard[from] then r.phaseGuard[from] = t end
    end
    if ok and not remote and not replaying then
      local peer = r.peerRideAnchor and r.peerRideAnchor[from]
      if peer and (peer <= t or math.abs(peer - t) <= TOL) then r.peerRideAnchor[from] = nil end
    end
    if not (remote and why == "dup") then
      local ex = { ok = ok and 1 or 0 }
      -- (test builds) how long after the server started, within the loop:
      -- the same after every restart would mean boats start from fixed spots
      if db and db.bootAt and r.period and not remote then ex.boot = r1((t - db.bootAt) % r.period) end
      mlog("dep", r, from, t, remote and "share" or "own", ex)
    end
    return ok, why
  end
end

-- The server restarted at (about) `at`: times seen before then are from the
-- old schedule. Only ever moves later.
function DW:NoteRestart(at, why)
  if not (db and at) then return end
  if db.restartAt and at <= db.restartAt then return end
  db.restartPrev, db.restartAt = db.restartAt, at
  db.restartSeenAt = DW.Now()
  msg("Server restart warning seen at " .. date("%H:%M:%S", math.floor(db.restartSeenAt)))
  dbg("server restart noted (" .. why .. "): older countdowns are approximate until a fresh departure")
  rlog({ k = "restart", at = r1(at), why = why })
  if self.RefreshMap then self:RefreshMap() end
end

-- A shutdown warning in chat ("... shutdown in 15:00"): the restart comes
-- that long from now. Logged in test builds whatever it says, so we can see
-- what WoW Forever's warnings look like.
local function onSystemMessage(text)
  if type(text) ~= "string" or secret(text) then return end
  -- someone we whispered has logged off: noted here whether or not a chat
  -- addon lets our filter hide the message (see ourOffline)
  if DW.OurOffline and DW.OurOffline(text) then return end
  local low = text:lower()
  if not (low:find("shutdown", 1, true) or low:find("restart", 1, true) or low:find("reboot", 1, true)) then return end
  local secs
  local m, sx = low:match("(%d+):(%d%d)")
  if m then
    secs = tonumber(m) * 60 + tonumber(sx)
  else
    local mn = low:match("(%d+)%s*min")
    local sc = low:match("(%d+)%s*sec")
    if mn or sc then secs = (tonumber(mn) or 0) * 60 + (tonumber(sc) or 0) end
  end
  rlog({ k = "msg", text = text:sub(1, 160), secs = secs })
  if low:find("cancel", 1, true) then
    -- called off: forget a restart that hasn't happened yet
    if db.restartAt and db.restartAt > DW.Now() then
      if DW.ShareRestartNotice then DW:ShareRestartNotice("C", db.restartAt) end
      db.restartAt, db.restartPrev = db.restartPrev, nil
    end
    return
  end
  if secs and secs >= 0 and secs <= 7200 then
    local at = DW.Now() + secs
    local notice = DW.localRestartNotice
    if notice and math.abs(notice.at - at) <= 5 then return end
    if notice and notice.at > DW.Now() and DW.ShareRestartNotice then
      DW:ShareRestartNotice("C", notice.at)
    end
    DW:NoteRestart(at, "shutdown warning")
    if DW.ShareRestartNotice then DW:ShareRestartNotice("P", at) end
  end
end
DW.OnSystemMessage = onSystemMessage

-- Every route with a built-in loop and a shipped departure (DockWatchPaths
-- .lua) exists from the start, so its times show before anyone rides it.
-- A route you already have just gets the shipped departure kept with it.
function DW:SeedBuiltins()
  local en = (GetLocale() or ""):sub(1, 2) == "en"
  for _, e in ipairs(DW.BUILTIN_PATHS or {}) do
    local b, sd = e.base, e.seed
    if b and b.loop and sd and (sd.a or sd.b) then
      local r, aIsA
      for _, o in pairs(db.routes) do
        local oe, oa = self:Builtin(o)
        if oe == e and (not r or (o.period and not r.period)) then r, aIsA = o, oa end
      end
      if not r then
        local ida, idb = findRoute(e.a[1], e.a[2], e.a[3], e.b[1], e.b[2], e.b[3])
        if not ida then ida, idb = self:DockId(e.a[1], e.a[2], e.a[3]), self:DockId(e.b[1], e.b[2], e.b[3]) end
        if ida ~= idb then
          r = self:GetRoute(ida, idb, true)
          for n, pair in ipairs({ { ida, e.a }, { idb, e.b } }) do
            if not r.docks[pair[1]] then
              local q = pair[2]
              r.docks[pair[1]] = { i = q[1], x = q[2], y = q[3], name = en and e.names and e.names[n] or nil,
                                   loc = en and e.names and MY_LOC or nil }
            end
          end
          local be, ba = self:Builtin(r)
          if be == e then aIsA = ba else r = nil end -- (shouldn't happen)
        end
      end
      if r then
        -- (a seed saved by an older test build had another shape: replace it)
        if type(r.seed) ~= "table" or r.seed.t then r.seed = {} end
        for endK, st in pairs(sd) do
          local id = ((endK == "a") == aIsA) and r.a or r.b
          if not (r.seed[id] and r.seed[id] >= st) then r.seed[id] = st end
        end
        r.period = r.period or b.loop
        applyBase(r)
      end
    end
  end
  -- the Deeprun Tram (TRAM_PATHS)
  local T = DW.TRAM_PATHS
  if T and T.seed then
    local r
    for _, o in pairs(db.routes) do if tramEnds(o) then r = o break end end
    if not r then
      local ida, idb = self:DockId(T.a[1], T.a[2], T.a[3]), self:DockId(T.b[1], T.b[2], T.b[3])
      if ida ~= idb then
        r = self:GetRoute(ida, idb, true)
        r.docks[ida] = r.docks[ida] or { i = T.a[1], x = T.a[2], y = T.a[3] }
        r.docks[idb] = r.docks[idb] or { i = T.b[1], x = T.b[2], y = T.b[3] }
      end
    end
    local ia, ib
    if r then ia, ib = tramEnds(r) end
    if ia then
      if type(r.seed) ~= "table" or r.seed.t then r.seed = {} end
      if T.seed.a and not (r.seed[ia] and r.seed[ia] >= T.seed.a) then r.seed[ia] = T.seed.a end
      if T.seed.b and not (r.seed[ib] and r.seed[ib] >= T.seed.b) then r.seed[ib] = T.seed.b end
      self:ApplyTramBase(r, false)
    end
  end
end

-- A held time takes over only after the latest accepted observation (own
-- or peer) becomes stale; a held time that is itself too old is dropped.
function DW:RecentObservation(r, now)
  local newest
  for _,list in pairs(r.deps) do
    local t=list[#list]
    if t and (not newest or t>newest) then newest=t end
  end
  return newest and now-newest<=STALE
end

function DW:CheckHeld()
  if not db then return end
  local now = DW.Now()
  for key, r in pairs(db.routes) do
    local h = r.held
    if h and now - h.t > 2 * STALE then
      r.held = nil
    elseif h and not self:RecentObservation(r, now) then
      r.held = nil
      releasing = true
      local ok = self:AddDeparture(r, h.from, h.t, true, h.sender)
      releasing = false
      if ok then
        if self.RecordScheduleDecision then
          self:RecordScheduleDecision("accepted", nil, nil, ("%s | %s | %.3f"):format(key, h.from, h.t), h.sender)
        end
        dbg("your own sighting of", DW:Name(r, r.a), "<->", DW:Name(r, r.b),
          "is over 45 minutes old: using the time held aside")
        self:RefreshMap()
      end
    end
  end
end

local function base(r, from, list)
  -- A compatible legacy packet can enter the history without moving the
  -- departure that independent rides already confirmed.
  return (r.peerRideAnchor and r.peerRideAnchor[from])
    or (r.period and r.anchor and r.anchor[from]) or list[#list]
end

-- the newest departure seen on a route (either end), or its shipped one
local function newestTime(r)
  local newest = 0
  for _, l in pairs(r.deps) do if l[#l] and l[#l] > newest then newest = l[#l] end end
  if newest == 0 and r.seed then
    for _, t in pairs(r.seed) do if t > newest then newest = t end end
  end
  return newest
end

-- Known restart: when the server restarted after the newest time we have
-- for a route, learned departure anchors belong to the old schedule. Built-in
-- routes fall back to their shipped baseline; routes without one are learning.
-- (db.restartAt is set from a shutdown warning in chat, or from your own ride
-- when a route with a built-in loop suddenly runs at a different time.)
function DW.RestartUnconfirmed(r, now)
  local ra = db and db.restartAt
  return ra ~= nil and now >= ra and newestTime(r) < ra
end
local function restartHides() return false end
DW.RestartHides = restartHides

-- Paired shipped phase and track identity provide a complete fallback;
-- observations may correct phase without rewriting the timing constants.
-- Baseline identity is paired with its recorded departure, not learned
-- state. It remains available when a profile is new or observations reset.
function DW:TramSeedLane(r, from)
  local ia, ib = self.TramEnds(r)
  if not ia or (from ~= ia and from ~= ib) then return end
  local T = self.TRAM_PATHS
  local side = from == ia and "a" or "b"
  if r.tramTrack then return {t=T.trackSeed[r.tramTrack][side],n=r.tramTrack} end
  local t, n = T.seed and T.seed[side], T.seedLane and T.seedLane[side]
  if type(t) == "number" and (n == 1 or n == 2) and (not r.tramTrack or n == r.tramTrack) then return { t = t, n = n } end
end

local function seedBase(self, r, from, ignoreSeen)
  local sd = r.seed -- { [dock id] = departure time }
  if not (sd and r.period) then return end
  if r.tramTrack then
    local seed=self:TramSeedLane(r,from)
    return seed and seed.t
  end
  if not ignoreSeen then
    for _, l in pairs(r.deps) do if #l > 0 then return end end
  end
  if r.noDep and r.noDep[from] then return end
  local tram = self:TramSeedLane(r, from)
  if tram then return tram.t end
  if sd[from] then return sd[from] end
  local o = self:Other(r, from)
  local dur, w = r.dur[o], r.wait and r.wait[from]
  if sd[o] and dur and w then return sd[o] + dur + w end
end

-- One description of the departure calculation for both DockWatch and the
-- public API. Keeping the branches here prevents API consumers from getting a
-- subtly different answer from the map, minimap or alert code.
function DW:CircuitLeg(r, from)
  local entry, aIsA = self:Builtin(r)
  if entry and entry.circuitIndex
      and (((from == r.a) == aIsA) and "ab" or "ba") == entry.circuitDirection then
    return entry.circuitIndex, entry.circuitOffset
  end
end

-- Select an eligible departure at one actual origin. A validated ride can
-- establish the display phase without changing the reference used to grade peers.
function DW:ActiveDepartureEvidence(r, from, now, maxAge)
  local list = r.deps[from]
  if not (list and #list > 0) then return end
  local cutoff = self:TimingCutoff(r, now)
  if maxAge then cutoff = math.max(cutoff, now - maxAge) end
  local own = r.own and r.own[from]
  local peer = r.peerRideAnchor and r.peerRideAnchor[from]
  local reference = self:ProtectedPhase(r, from)
  local latest
  for i = #list, 1, -1 do
    local t = list[i]
    if t < cutoff then break end
    if t == own then return t, true end
    if t == peer then return t, false end
    local offset = reference and math.abs(t - reference)
    if not latest and (not offset or offset <= TOL or fits(offset, r.period)) then latest = t end
  end
  return latest, false
end

function DW:CircuitDeparture(r, from, now, maxAge)
  local _, offset = self:CircuitLeg(r, from)
  if not offset then return end
  local confirmed, own = self:ActiveDepartureEvidence(r, from, now, maxAge)
  local anchor, direct
  if confirmed then
    anchor, direct = confirmed - offset, true
  else
    for _, legRoute in pairs(db.routes) do
      for _, dock in ipairs({legRoute.a, legRoute.b}) do
        local _, legOffset = self:CircuitLeg(legRoute, dock)
        if legOffset and legRoute.period then
          local t, witnessed = self:ActiveDepartureEvidence(legRoute, dock, now, maxAge)
          if t and (not confirmed or t > confirmed) then
            anchor, confirmed, own = t - legOffset, t, witnessed
          end
        end
      end
    end
  end
  if not anchor then return end
  anchor = anchor + offset
  local nextT = anchor + math.ceil((now - anchor) / r.period) * r.period
  if nextT < now then nextT = nextT + r.period end
  return { state = "scheduled", source = direct and "seen" or "derived",
    departsAt = nextT, anchorAt = anchor, confirmedAt = confirmed,
    legacyLast = direct and confirmed or nil,
    validUntil = maxAge and confirmed + maxAge or nil,
    approximate = (not direct and not own) or now - confirmed > DISPLAY_STALE,
    ownConfirmed = own and now - confirmed <= STALE or false }
end

function DW:DepartureInfo(r, from, now)
  local entry = r.tramTrack and self.TRAM_PATHS or self:Builtin(r)
  local fallbackLoop = entry and entry.fallbackLoop
  local maxAge = fallbackLoop and DISPLAY_STALE or nil
  local circuit = r.period and self:CircuitDeparture(r, from, now, maxAge)
  if circuit then return circuit end
  if not r.tramTrack and self.TramEnds(r) then
    local one=self:DepartureInfo(self:TramTrack(r,1),from,now)
    local two=self:DepartureInfo(self:TramTrack(r,2),from,now)
    if two.departsAt and (not one.departsAt or two.departsAt<one.departsAt) then
      two.tramTrack = 2
      return two
    end
    one.tramTrack = 1
    return one
  end
  if r.period and self:VerifiedTiming(r) then
    if not self:LeavesFrom(r, from) then return {state="unavailable", reason="no_departure"} end
    local confirmed, own = self:ActiveDepartureEvidence(r, from, now, maxAge)
    local anchor, source = confirmed, "seen"
    if not anchor and not self:CircuitLeg(r, from) then
      local other = self:Other(r, from)
      local trip, wait = r.dur[other], r.wait and r.wait[from]
      if trip and wait and self:LeavesFrom(r, other) then
        confirmed, own = self:ActiveDepartureEvidence(r, other, now, maxAge)
        if confirmed then anchor, source = confirmed + trip + wait, "derived" end
      end
    end
    if not anchor then anchor, source = seedBase(self, r, from, true), "built_in" end
    if not anchor then return {state="learning", reason="departure_unknown"} end
    local estimateLoop = source == "built_in" and fallbackLoop or nil
    local period = estimateLoop or r.period
    local nextT = anchor + math.ceil((now - anchor) / period) * period
    if nextT < now then nextT = nextT + period end
    return { state = "scheduled", source = source, departsAt = nextT, period = estimateLoop,
      anchorAt = anchor, confirmedAt = confirmed, legacyLast = source == "seen" and confirmed or nil,
      validUntil = confirmed and maxAge and confirmed + maxAge or nil,
      approximate = (source ~= "seen" and not own) or now - confirmed > DISPLAY_STALE,
      ownConfirmed = own and now - confirmed <= STALE or false }
  end
  local list = r.deps[from]
  local last = list and list[#list]
  if not list or #list == 0 then
    -- A route-specific reset can clear one direction while an old departure
    -- remains at the other end. That old opposite-end sighting must not block
    -- this direction's shipped fallback; otherwise built-in map pins show '?'
    -- indefinitely despite having a baseline schedule.
    -- A reset's fresh opposite-end observation outranks historical seeds.
    local sb = seedBase(self, r, from, false)
    if sb then
      local nextT = sb + math.ceil((now - sb) / r.period) * r.period
      if nextT < now then nextT = nextT + r.period end
      return { state = "scheduled", source = "built_in", departsAt = nextT,
        anchorAt = sb, approximate = true, ownConfirmed = false }
    end
    if r.tramTrack then return {state="learning",reason="departure_unknown"} end
    -- Nothing seen leaving here (e.g. right after a schedule reset), but if
    -- we've seen it leave the other end and know the trip and the wait here,
    -- it's the same boat/tram: it leaves here trip + wait later.
    local o = self:Other(r, from)
    local lo, dur, w = r.deps[o], r.dur[o], r.wait and r.wait[from]
    if not (r.period and lo and #lo > 0 and dur and w) then
      return { state = "learning", reason = r.period and "departure_unknown" or "period_unknown" }
    end
    if r.noDep and r.noDep[from] then
      return { state = "unavailable", reason = "no_departure" }
    end
    local b = base(r, o, lo) + dur + w
    local nextT = b + math.ceil((now - b) / r.period) * r.period
    if nextT < now then nextT = nextT + r.period end
    local confirmed = lo[#lo]
    return { state = "scheduled", source = "derived", departsAt = nextT,
      anchorAt = b, approximate = DW.RestartUnconfirmed(r, now) or now - confirmed > DISPLAY_STALE,
      ownConfirmed = ownFresh(r, now) and true or false, confirmedAt = confirmed }
  end
  if not r.period then
    return { state = "learning", reason = "period_unknown", confirmedAt = last, legacyLast = last }
  end
  local b = base(r, from, list)
  local nextT = b + math.ceil((now - b) / r.period) * r.period
  if nextT < now then nextT = nextT + r.period end
  return { state = "scheduled", source = "seen", departsAt = nextT,
    anchorAt = b, approximate = DW.RestartUnconfirmed(r, now) or now - last > DISPLAY_STALE,
    ownConfirmed = ownFresh(r, now) and true or false, confirmedAt = last, legacyLast = last }
end

function DW:NextDeparture(r, from, now)
  local info = self:DepartureInfo(r, from, now)
  return info.departsAt, info.legacyLast, info.period
end

-- Seconds since the transport left `from`, if it's still underway.
function DW:TransitElapsed(r, from, now, nextDeparture)
  local list, dur = r.deps[from], r.dur[from]
  if not dur then return nil end
  nextDeparture = nextDeparture or self.NextDeparture
  if (self.TramEnds(r) or self:Builtin(r)) and r.period then
    -- Arrivals and departures must describe the same selected track phase,
    -- including fallback while unpaired evidence is held for recovery.
    local nextT, _, period = nextDeparture(self, r, from, now)
    if not nextT then return nil end
    period = period or r.period
    local e = (now - (nextT - period)) % period
    if e >= 0 and e <= dur then return e end
    return nil
  end
  if restartHides(r, now) or not (list and #list > 0) then
    -- never seen leaving here, but NextDeparture can work it out from the
    -- other end: the one before the next is the boat that's underway now
    local nextT = r.period and nextDeparture(self, r, from, now)
    if not nextT then return nil end
    local e = now - (nextT - r.period)
    if e >= 0 and e <= dur then return e end
    return nil
  end
  local e = now - base(r, from, list)
  if r.period then e = e % r.period end
  if e >= 0 and e <= dur then return e end
end

-- when the transport next pulls in at `dock`
local function rawArrivalInfo(self, r, dock, now)
  local from = self:Other(r, dock)
  local dur = r.dur[from]
  if not dur then return end
  local e = self:TransitElapsed(r, from, now)
  local dep = self:DepartureInfo(r, from, now)
  if e then
    dep.departsAt = now - e
    return { route = r, from = from, dock = dock, arrivesAt = now + (dur - e),
      underway = true, departure = dep }
  end
  if dep.departsAt then
    return { route = r, from = from, dock = dock, arrivesAt = dep.departsAt + dur,
      underway = false, departure = dep }
  end
  return { route = r, from = from, dock = dock, underway = false, departure = dep }
end

-- Boats that run a circuit (A -> B -> C -> A) instead of shuttling: the boat
-- that leaves `dock` on this route arrived on a different one (r.prevLeg),
-- so that's where the arrival time comes from.
function DW:ArrivalInfo(r, dock, now)
  if not r.tramTrack and self.TramEnds(r) then
    local one = rawArrivalInfo(self, self:TramTrack(r, 1), dock, now)
    local two = rawArrivalInfo(self, self:TramTrack(r, 2), dock, now)
    local arrival = one
    if two and two.arrivesAt and (not one or not one.arrivesAt or two.arrivesAt < one.arrivesAt) then
      arrival = two
    end
    if arrival then
      -- Keep the public route identity while retaining the track's prediction.
      arrival.route = r
    end
    return arrival
  end
  local pk = r.prevLeg and r.prevLeg[dock]
  local pr = pk and db.routes[pk]
  local d = r.docks[dock]
  if pr and d then
    -- the end of the incoming route that's at this dock
    local best, bestD
    for _, id in ipairs({ pr.a, pr.b }) do
      local pd = pr.docks[id]
      if pd and pd.i == d.i then
        local dd = dist(pd.x, pd.y, d.x, d.y)
        if not bestD or dd < bestD then best, bestD = id, dd end
      end
    end
    if best and bestD <= 150 then return rawArrivalInfo(self, pr, best, now) end
  end
  return rawArrivalInfo(self, r, dock, now)
end

function DW:NextArrival(r, dock, now)
  local info = self:ArrivalInfo(r, dock, now)
  return info and info.arrivesAt
end

-- does a boat actually leave `from` along this route? (not if it's a stop
-- on a circuit where the boat carries on somewhere else)
function DW:LeavesFrom(r, from)
  if self:CircuitNoDep(r, from) then return false end
  return not (r.noDep and r.noDep[from] and not (r.deps[from] and #r.deps[from] > 0))
end

-- Fixed rail identity. A route container has two separate departure clocks.
function DW:LaneIndexAt(r, from, t, observedOnly)
  if r.tramTrack then
    if observedOnly and not (r.deps[from] and #r.deps[from]>0) then return end
    return r.tramTrack
  end
  if not self.TramEnds(r) or type(t)~="number" then return end
  local result
  for lane=1,2 do
    local track=self:TramTrack(r,lane)
    if not observedOnly or (track.deps[from] and #track.deps[from]>0) then
      local info=self:DepartureInfo(track,from,t-TOL)
      if info.departsAt and math.abs(info.departsAt-t)<=TOL then
        if result then return end
        result=lane
      end
    end
  end
  return result
end

function DW:LaneAt(r, from, t)
  local idx = self:LaneIndexAt(r, from, t)
  if not idx then return end
  return L[MULTI[r.docks[from].i].lanes[idx].name]
end

-- The track ID is part of the schedule rather than a mutable reference.
function DW:SetLane(r, from, t, n)
  return r.tramTrack == n
end

-- one-line status for the ride leaving `name`; also returns next departure.
-- `dest` (optional) names where it's going, for lists that aren't "To X:".
-- When does the tram on track `L` reach `dock`, before it leaves again at
-- `dep`? (its latest departure from the other end on that track, plus the trip)
-- one-line status for the ride leaving `name`; also returns next departure
-- and arrival. `dest` (optional) names where it's going, for lists that
-- aren't "To X:". `laneIdx` (optional): only the tram on that track.
function DW:StatusText(r, name, now, dest, laneIdx)
  if laneIdx and not r.tramTrack and self.TramEnds(r) then
    return self:StatusText(self:TramTrack(r,laneIdx),name,now,dest)
  end
  local departure = self:DepartureInfo(r, name, now)
  if departure.tramTrack then
    return self:StatusText(self:TramTrack(r, departure.tramTrack), name, now, dest)
  end
  local nextT, last = departure.departsAt, departure.legacyLast
  local arr = self:NextArrival(r, name, now)
  local lane
  local idx = r.tramTrack or (nextT and self:LaneIndexAt(r,name,nextT))
  if idx and db.showTrack ~= false then lane=L[MULTI[r.docks[name].i].lanes[idx].name] end
  local stale = departure.approximate == true
  local function t(x) -- white time, "~" when it's been a while since a sighting
    return "|cffffffff" .. (stale and "~" or "") .. DW.fmt(x) .. "|r"
  end
  local tag = lane and (" |cffaaaaaa(" .. lane .. ")|r") or ""
  if nextT then
    local left = nextT - now
    if arr and arr > now and arr < nextT then
      if dest then
        return L["arrives %s, departs for %s %s"]:format(t(arr - now), dest, t(left)) .. tag, nextT, arr
      end
      return L["arrives %s, departs %s"]:format(t(arr - now), t(left)) .. tag, nextT, arr
    end
    if dest then return L["departs for %s in %s"]:format(dest, t(left)) .. tag, nextT, arr end
    return L["departs in %s"]:format(t(left)) .. tag, nextT, arr
  elseif arr and arr > now then
    return L["arrives in %s"]:format(t(arr - now)), nil, arr
  elseif last then
    return L["last left %s ago (learning)"]:format(fmtAgo(now - last))
  end
  return L["learning (ride it once more)"]
end

-- Status lines for the ride leaving `name`: one, or on the tram one per
-- track once DockWatch knows which is which, soonest first.
-- Each entry: { text = ..., nextT = ..., arr = ... }.
function DW:StatusLines(r, name, now, dest)
  if not self:LeavesFrom(r, name) then return {} end
  if not r.tramTrack and self.TramEnds(r) and db.showTrack ~= false then
    local rows={}
    for lane=1,2 do
      local track=self:TramTrack(r,lane)
      local tx,t,a=self:StatusText(track,name,now,dest)
      local label=L[MULTI[r.docks[name].i].lanes[lane].name]
      if not t then tx=tx.." ("..label..")" end
      rows[lane]={text=tx,nextT=t,arr=a,lane=label,laneIndex=lane}
    end
    table.sort(rows,function(x,y) return (x.nextT or math.huge)<(y.nextT or math.huge) end)
    return rows
  end
  if not r.tramTrack and self.TramEnds(r) then
    r = self:TramTrack(r, self:DepartureInfo(r, name, now).tramTrack)
  end
  local text, nextT, arr = self:StatusText(r, name, now, dest)
  local knownLane = r.tramTrack or (nextT and self:LaneIndexAt(r, name, nextT))
  return { { text=text,nextT=nextT,arr=arr,laneIndex=knownLane } }
end

---------------------------------------------------------------------------
-- which faction uses a route, learned from who rides it
---------------------------------------------------------------------------
-- r.fac counts rides seen per faction (your own, plus other DockWatch users'
-- own rides). A route is hidden from you only once the other faction clearly
-- uses it and yours doesn't: a lone rider from the wrong faction doesn't
-- make a zeppelin "Alliance", and routes nobody has tagged yet still show.
function DW:CountFaction(r, f)
  if f ~= "Horde" and f ~= "Alliance" then return end
  r.fac = r.fac or {}
  r.fac[f] = (r.fac[f] or 0) + 1
end

local function knownDock(d)
  if not d then return end
  for _, k in ipairs(KNOWN) do
    if k[1] == d.i and dist(k[2], k[3], d.x, d.y) <= KNOWN_R then return k[4] end
  end
end

-- Boats known to run a circuit instead of going back and forth: stops in
-- the order the boat visits them, by position (works in every game
-- language). Every DockWatch user knows these from the start, without
-- having to ride the whole loop and stay aboard.
local CIRCUITS = {
  -- Auberdine (The Long Wash) -> Menethil (Baradin Bay) -> Southshore (Western Strand)
  { { 1, 6422, 818 }, { 0, -3701, -569 }, { 0, -1090, -550 } },
}
local function nearStop(d, st)
  return d and d.i == st[1] and dist(d.x, d.y, st[2], st[3]) <= KNOWN_R
end

-- the route between two stops: route, key, and its dock ids at each stop
local function routeBetween(s1, s2)
  for key, r in pairs(db.routes) do
    for _, pair in ipairs({ { r.a, r.b }, { r.b, r.a } }) do
      if nearStop(r.docks[pair[1]], s1) and nearStop(r.docks[pair[2]], s2) then
        return r, key, pair[1], pair[2]
      end
    end
  end
end

-- Does this route's boat never leave `from` (it carries on along a known
-- circuit instead of going back)?
function DW:CircuitNoDep(r, from)
  local here, there = r.docks[from], r.docks[self:Other(r, from)]
  if not (here and there) then return false end
  for _, c in ipairs(CIRCUITS) do
    for k = 1, #c do
      -- the leg c[k] -> c[k+1] arrives at c[k+1] and carries on from there
      if nearStop(here, c[k % #c + 1]) and nearStop(there, c[k]) then return true end
    end
  end
  return false
end

-- Mark the known circuits on whatever routes exist for them, and drop any
-- departures recorded for a direction those boats never go.
function DW:ApplyCircuits()
  for _, c in ipairs(CIRCUITS) do
    local n = #c
    local period, learnedAt
    for k = 1, n do
      local leg = routeBetween(c[k], c[k % n + 1])
      local at = leg and leg.localPeriodAt
      if type(at) == "number" and type(leg.localPeriod) == "number"
          and (not learnedAt or at > learnedAt) then
        period, learnedAt = leg.localPeriod, at
      end
    end
    for k = 1, n do
      local r, key, depDock, arrDock = routeBetween(c[k], c[k % n + 1])
      if r then
        if period and r.period ~= period
            and not (self.MeasurementValue and select(2,self:MeasurementValue(r, depDock, "L")) == "own") then
          local baseline = self:VerifiedTiming(r)
          local departures = r.deps[depDock] or {}
          local latest = departures[#departures]
          local compatible = baseline and math.abs(period - baseline) <= 0.02 * baseline
          for _, t in ipairs(departures) do
            local gap = latest - t
            if gap > TOL and not fits(gap, period) then compatible = false break end
          end
          if compatible then
            r.circuitPeriod, r.period, r.circuitPeriodAt = period, period, learnedAt
            if latest then
              r.phaseGuard = r.phaseGuard or {}
              r.phaseGuard[depDock] = latest
            end
            fitAnchors(r)
          end
        end
        r.noDep = r.noDep or {}
        r.noDep[arrDock] = true
        if r.deps[arrDock] and #r.deps[arrDock] > 0 then
          r.deps[arrDock] = nil
          estimate(r)
          dbg("removed departures for a direction this boat never goes:",
            self:Name(r, arrDock), "->", self:Name(r, self:Other(r, arrDock)))
        end
        local nr, _, nDock = routeBetween(c[k % n + 1], c[(k + 1) % n + 1])
        if nr then
          nr.prevLeg = nr.prevLeg or {}
          nr.prevLeg[nDock] = key
        end
      end
    end
  end
end
-- "Horde", "Alliance", "both" or nil (not on the list)
function DW:KnownFaction(r)
  local fa, fb = knownDock(r.docks[r.a]), knownDock(r.docks[r.b])
  if fa and fa ~= "both" then return fa end
  if fb and fb ~= "both" then return fb end
  if fa == "both" and fb == "both" then return "both" end
end

-- The built-in route (DockWatchPaths.lua) this one is, if any, matched by
-- where its two docks are; and whether our r.a is the entry's a end.
local BUILTIN_R = 500 -- yards: piers and decks differ from player to player
local function nearDock(d, e)
  if not (d and e) or d.i ~= e[1] then return false end
  if dist(d.x, d.y, e[2], e[3]) <= BUILTIN_R then return true end
  local k = knownIdx(d.i, d.x, d.y)
  return k ~= nil and k == knownIdx(e[1], e[2], e[3])
end
local function findBuiltin(da, dbk)
  for _, e in ipairs(DW.BUILTIN_PATHS) do
    if nearDock(da, e.a) and nearDock(dbk, e.b) then return e, true end
    if nearDock(da, e.b) and nearDock(dbk, e.a) then return e, false end
  end
end
-- The saved route for the built-in route between these two spots (in that
-- order): its dock ids at each, or nil if there's no such built-in route
-- or you don't have it saved yet.
function DW.BuiltinRouteFor(i1, x1, y1, i2, x2, y2)
  if not DW.BUILTIN_PATHS then return end
  local e, aFirst = findBuiltin({ i = i1, x = x1, y = y1 }, { i = i2, x = x2, y = y2 })
  if not e then return end
  for _, r in pairs(db.routes) do
    local re, ra = DW:Builtin(r)
    if re == e then
      -- r.a is at e.a when ra; we want the dock at spot 1 first
      if ra == aFirst then return r.a, r.b end
      return r.b, r.a
    end
  end
end

-- The map asks this many times a second, so the answer is kept with the
-- route and only worked out again if one of its docks moves or changes.
local builtinCache = setmetatable({}, { __mode = "k" })
function DW:Builtin(r)
  if not (r and DW.BUILTIN_PATHS) then return end
  local da, dbk = r.docks[r.a], r.docks[r.b]
  if not (da and dbk) or MULTI[da.i] then return end
  local c = builtinCache[r]
  if not (c and c.da == da and c.dbk == dbk and c.ax == da.x and c.ay == da.y
          and c.bx == dbk.x and c.by == dbk.y) then
    local e, aIsA = findBuiltin(da, dbk)
    c = c or {}
    c.da, c.dbk, c.ax, c.ay, c.bx, c.by = da, dbk, da.x, da.y, dbk.x, dbk.y
    c.e, c.aIsA = e or false, aIsA
    builtinCache[r] = c
  end
  if c.e then return c.e, c.aIsA end
end

-- A "dock" out at sea along a known route: where the boat comes out of the
-- loading screen between continents (or goes into it). Older versions could
-- save a ride that began or ended there as a route of its own (e.g. "Booty
-- Bay to" a spot off the coast); those times are wrong and aren't kept.
local MIDSEA_R = 60 -- yards from a recorded path
-- how far a spot is from the segment p-q (same instance)
local function segDist(x, y, px, py, qx, qy)
  local dx, dy = qx - px, qy - py
  local len2 = dx * dx + dy * dy
  local f = len2 > 0 and math.max(0, math.min(1, ((x - px) * dx + (y - py) * dy) / len2)) or 0
  return dist(x, y, px + dx * f, py + dy * f)
end

-- Apply the extra approach geometry only to trips paired with the other berth.
-- A peer can report a schedule in either direction for the same false dock.
function DW:IsTransitEndpointPair(from, to)
  if not (from and to and self.BUILTIN_PATHS) then return false end
  for _, entry in ipairs(self.BUILTIN_PATHS) do
    local approach = entry.nonStopApproach
    if approach then
      local point, berth = from, to
      if point.i ~= approach[1][1] then point, berth = to, from end
      local p, q = approach[1], approach[2]
      if point.i == p[1] and nearDock(berth, entry.b)
         and segDist(point.x, point.y, p[2], p[3], q[2], q[3]) <= MIDSEA_R then
        return true
      end
    end
  end
  return false
end

local function midSea(i, x, y)
  if not (DW.BUILTIN_PATHS and i and x and y) or MULTI[i] or knownIdx(i, x, y) then return false end
  for _, e in ipairs(DW.BUILTIN_PATHS) do
    if not ((e.a[1] == i and dist(e.a[2], e.a[3], x, y) <= BUILTIN_R)
            or (e.b[1] == i and dist(e.b[2], e.b[3], x, y) <= BUILTIN_R)) then
      for _, p in ipairs({ e.ab or false, e.ba or false }) do
        if p then
          for n, q in ipairs(p) do
            if q[2] == i then
              if dist(q[3], q[4], x, y) <= MIDSEA_R then return true end
              -- anywhere along the way, not just at the recorded points
              -- (skipping jumps, like Forever's Grom'gol zeppelin hopping
              -- across the map without a loading screen)
              local nq = p[n + 1]
              if nq and nq[2] == i and dist(q[3], q[4], nq[3], nq[4]) <= 80 * math.max(0.5, nq[1] - q[1])
                 and segDist(x, y, q[3], q[4], nq[3], nq[4]) <= MIDSEA_R then return true end
            end
          end
        end
      end
    end
  end
  return false
end
DW.MidSea = midSea

-- A built-in route recorded both ways is a boat that shuttles back and
-- forth: never a circuit, whatever rides or other players suggest. (Two
-- zeppelins leave Tirisfal from towers a few steps apart; taking one in and
-- the other out isn't one zeppelin carrying on.)
local function twoWay(r)
  local e = r and DW:Builtin(r)
  return e and e.ab and e.ba and true or false
end
DW.TwoWay = twoWay

-- the built-in trip time from end `x` ("a" or "b") of entry e
local function baseTrip(e, x)
  local b = e.base
  if not b then return end
  if x == "a" then return b.ab end
  return b.ba
end

-- A "route" that starts at a built-in dock and takes exactly as long as that
-- dock's boat, but ends somewhere else entirely: the rider teleported or was
-- ported out on arrival (e.g. "Valanaar to Mage Quarter"). Not a real route.
local function teleportRoute(i1, x1, y1, i2, x2, y2, dur)
  if not DW.BUILTIN_PATHS then return false end
  local s1, s2 = { i = i1, x = x1, y = y1 }, { i = i2, x = x2, y = y2 }
  if findBuiltin(s1, s2) then return false end
  -- A Skyborne character can take the Stormwind portal after the Dalaran
  -- crossing. Permit both real Valanaar routes above, and reject unmatched
  -- Eastern Kingdoms endpoints even if portal/loading time skewed the ride.
  for _, e in ipairs(DW.BUILTIN_PATHS) do
    if e.id == "dalaran-valanaar" and
       ((i2 == e.a[1] and nearDock(s1, e.b)) or
        (i1 == e.a[1] and nearDock(s2, e.b))) then
      return true
    end
  end
  if not dur then return false end
  for _, e in ipairs(DW.BUILTIN_PATHS) do
    for _, x in ipairs({ "a", "b" }) do
      local here, there = e[x], e[x == "a" and "b" or "a"]
      local trip = baseTrip(e, x)
      if trip and nearDock(s1, here) and not nearDock(s2, there)
         and math.abs(dur - trip) <= TOL then
        return true
      end
    end
  end
  return false
end
DW.TeleportRoute = teleportRoute

-- Another player's trip time on a built-in route that's far off the real
-- one: they measure differently (an old version, or a ride that didn't end
-- at the dock), so their departure times can't be trusted either.
local function tripOff(i1, x1, y1, i2, x2, y2, dur, tolerance)
  if not (DW.BUILTIN_PATHS and dur) then return false end
  local e, aFirst = findBuiltin({ i = i1, x = x1, y = y1 }, { i = i2, x = x2, y = y2 })
  local trip = e and baseTrip(e, aFirst and "a" or "b")
  -- (also the known trip, for the debug line saying what was ignored)
  return trip ~= nil and math.abs(dur - trip) > (tolerance or 8), trip
end

-- Someone who leaves a boat or zeppelin before it docks (jumps or drops off
-- on the way in) ends their "ride" somewhere that isn't a dock, often a few
-- hundred yards out, past every dock-matching distance. Before 1.3.1 that
-- made a route of its own ("Durotar to ?"), a copy of the built-in one.
-- The end where they boarded is still a real dock and the time it left is
-- real; only the far end and the trip time are wrong. So: if one end is a
-- built-in route's dock and the other is a spot that route's recorded path
-- passes over (EXIT_R), shortly before the ride ended there (EXIT_FALL, time
-- to fall or drift down), it's that route. Matched by position and time
-- only, so it works the same in every game language.
do
  local EXIT_R = 150   -- yards from the recorded path
  local EXIT_FALL = 30 -- seconds from passing that spot to the ride ending
  -- Where path p passes near (i, x, y): whether any part of it comes within
  -- EXIT_R, and the closest pass that also fits a ride lasting `dur`
  -- (its time along the path and distance).
  local function pathPass(p, i, x, y, dur)
    local near, bestT, bestD
    local function consider(d, tq)
      if d > EXIT_R then return end
      near = true
      local lag = dur - tq
      if lag >= 0 and lag <= EXIT_FALL and (not bestD or d < bestD) then bestT, bestD = tq, d end
    end
    for n, q in ipairs(p) do
      if q[2] == i then
        consider(dist(q[3], q[4], x, y), q[1])
        -- anywhere between recorded points too, except across a jump (as
        -- in midSea: Forever's Grom'gol zeppelin hops across the map)
        local nq = p[n + 1]
        if nq and nq[2] == i and dist(q[3], q[4], nq[3], nq[4]) <= 80 * math.max(0.5, nq[1] - q[1]) then
          local dx, dy = nq[3] - q[3], nq[4] - q[4]
          local len2 = dx * dx + dy * dy
          local f = len2 > 0 and math.max(0, math.min(1, ((x - q[3]) * dx + (y - q[4]) * dy) / len2)) or 0
          consider(dist(x, y, q[3] + dx * f, q[4] + dy * f), q[1] + f * (nq[1] - q[1]))
        end
      end
    end
    return near, bestT, bestD
  end
  -- A ride (or a shared one) from (fi, fx, fy) that ended at (ti, tx, ty)
  -- after `dur` seconds, which matched no saved route by its two ends:
  --   "repair", { e = entry, side = "a"/"b" (the end it left from), at = path time }
  --     it's that built-in route, left early
  --   "ambiguous"  more than one built-in route fits: don't guess
  --   "offtime"    the far end is under a built-in route's path from this
  --                dock, but at a time that doesn't fit a ride: not trusted
  --   nil          nothing to do with a built-in route: a new route as before
  -- Only paths recorded in the direction travelled are used.
  local function earlyExit(fi, fx, fy, ti, tx, ty, dur)
    if not (DW.BUILTIN_PATHS and dur and fi and ti) or MULTI[fi] or MULTI[ti] then return end
    -- a far end at (or near) any dock is a ride between two docks, not
    -- someone getting off on the way: left as it was before 1.3.1
    if knownIdx(ti, tx, ty) then return end
    local from, to = { i = fi, x = fx, y = fy }, { i = ti, x = tx, y = ty }
    for _, e in ipairs(DW.BUILTIN_PATHS) do
      if nearDock(to, e.a) or nearDock(to, e.b) then return end
    end
    local fits, near = {}, false
    for _, e in ipairs(DW.BUILTIN_PATHS) do
      for _, side in ipairs({ "a", "b" }) do
        local p = (side == "a") and e.ab or e.ba
        if p and nearDock(from, e[side]) then
          local isNear, at = pathPass(p, ti, tx, ty, dur)
          if at then
            fits[#fits + 1] = { e = e, side = side, at = at }
          elseif isNear then
            near = true
          end
        end
      end
    end
    if #fits == 1 then return "repair", fits[1] end
    if #fits > 1 then return "ambiguous" end
    if near then return "offtime" end
  end
  -- The saved route for built-in entry e, and its dock ids at end `side` (the
  -- one left from) and at the other end. Prefers one with a schedule, like
  -- SeedBuiltins.
  local function savedBuiltin(e, side)
    local best, bestKey, bestA
    for key, r in pairs(db.routes) do
      local re, ra = DW:Builtin(r)
      if re == e and (not best or (r.period and not best.period)) then best, bestKey, bestA = r, key, ra end
    end
    if not best then return end
    local fromId = ((side == "a") == bestA) and best.a or best.b
    return best, bestKey, fromId, DW:Other(best, fromId)
  end
  -- is departure t from `from` on r already known (within TOL)?
  local function knownDep(r, from, t)
    for _, v in ipairs(r.deps[from] or {}) do
      if math.abs(v - t) <= TOL then return true end
    end
    return false
  end
  DW.EarlyExit, DW.SavedBuiltin, DW.KnownDep = earlyExit, savedBuiltin, knownDep
end

-- a recorded path run backwards (for a direction nobody recorded)
local function reversed(p)
  local T, out = p[#p][1], {}
  for n = #p, 1, -1 do
    local q = p[n]
    out[#out + 1] = { T - q[1], q[2], q[3], q[4] }
  end
  return out
end

-- The path a boat leaving `from` on route r takes: your own recording if
-- you've ridden it that way, else the built-in one (backwards if only the
-- other direction was recorded).
function DW:GetPath(r, from)
  if r.tramTrack then
    local a=self.TramEnds(r)
    return self.TRAM_PATHS.lanes[r.tramTrack][from==a and "ab" or "ba"]
  end
  local own = r.paths and r.paths[from]
  if own and #own >= 2 then return own end
  if from ~= r.a and from ~= r.b then return own end
  local e, aIsA = self:Builtin(r)
  if not e then return own end
  local fromA = (from == r.a) == aIsA -- leaving the entry's a end?
  local key, other = fromA and "ab" or "ba", fromA and "ba" or "ab"
  if e[key] then return e[key] end
  if e[other] then
    e.rev = e.rev or {}
    e.rev[key] = e.rev[key] or reversed(e[other])
    return e.rev[key]
  end
  return own
end

-- "Horde", "Alliance", "both" (neutral) or nil: from the known docks, the
-- built-in list, or who's been seen riding it
function DW:RouteFaction(r)
  local known = self:KnownFaction(r)
  if known then return known end
  local e = self:Builtin(r)
  if e then return e.fac end
  if r.fac then
    local h, a = r.fac.Horde or 0, r.fac.Alliance or 0
    if h >= 2 and h > a * 4 then return "Horde" end
    if a >= 2 and a > h * 4 then return "Alliance" end
  end
end

-- Should this route show, given the "Routes for" setting? Hidden only once
-- the other faction clearly uses it and the chosen one doesn't.
function DW:ShowForFaction(r)
  local want = db.factionShow or "mine"
  if want == "all" then return true end
  if want == "mine" then want = myFaction end
  if not (want == "Horde" or want == "Alliance") then return true end
  local known = self:KnownFaction(r)
  if known then return known == "both" or known == want end
  if not r.fac then return true end
  local mine = r.fac[want] or 0
  local other = r.fac[want == "Horde" and "Alliance" or "Horde"] or 0
  if other < 2 then return true end
  return mine >= 2 or mine * 5 >= mine + other
end

-- your own faction, localized, for the options button
function DW:MyFaction()
  return myFaction, UnitFactionGroup and select(2, UnitFactionGroup("player"))
end

function DW:CycleFactionDisplay()
  local cur = db.factionShow or "mine"
  if cur == "mine" then cur = self:MyFaction() or "all" end
  local nxt = { Alliance = "Horde", Horde = "all", all = "Alliance" }
  db.factionShow = nxt[cur] or "Alliance"
  self:ApplySettings()
end

-- Lines for map-addon icon tooltips: everything except "learning" lines
-- when that option is on (no faction filter: you hovered that very icon).
function DW:IconLines(r, from, now, dest)
  local out = {}
  for _, ln in ipairs(self:StatusLines(r, from, now, dest)) do
    if db.hideLearning == false or ln.nextT or ln.arr then out[#out + 1] = ln end
  end
  return out
end

-- Lines for overview lists (map box, minimap list), with the options
-- applied: nothing for the other faction's routes, nothing while learning.
function DW:ListLines(r, from, now, dest)
  if not self:ShowForFaction(r) then return {} end
  local out = {}
  for _, ln in ipairs(self:StatusLines(r, from, now, dest)) do
    if db.hideLearning == false or ln.nextT or ln.arr then out[#out + 1] = ln end
  end
  return out
end

function DW:PathPos(r, from, e)
  local p = self:GetPath(r, from)
  if not p or #p < 2 then return end
  if e <= p[1][1] then return p[1][2], p[1][3], p[1][4] end
  for i = 2, #p do
    local b = p[i]
    if e <= b[1] then
      local a = p[i - 1]
      if a[2] ~= b[2] then return b[2], b[3], b[4] end
      local f = (e - a[1]) / math.max(0.01, b[1] - a[1])
      return a[2], a[3] + (b[3] - a[3]) * f, a[4] + (b[4] - a[4]) * f
    end
  end
  local z = p[#p]
  return z[2], z[3], z[4]
end

function DW:SetDock(r, id, i, x, y, name)
  local d = r.docks[id]
  local keep
  if d and d.i == i and dist(d.x, d.y, x, y) >= dockRadius(i) * 2 / 3 then
    -- far off a known pier (hopped off early): don't drag the dock out there
    local k, kd = knownIdx(i, x, y)
    local ok, okd = knownIdx(d.i, d.x, d.y)
    keep = k ~= nil and ok == k and okd <= kd
  end
  if keep then
    -- leave the position as it is
  elseif d and d.i == i and dist(d.x, d.y, x, y) < dockRadius(i) * 2 / 3 then
    d.x, d.y = r1((d.x + x) / 2), r1((d.y + y) / 2)
  else
    d = { i = i, x = r1(x), y = r1(y), name = d and d.name, loc = d and d.loc }
    r.docks[id] = d
  end
  if name and name ~= "" then d.name, d.loc = name, MY_LOC end -- your own client's name wins
end

-- Trip time = the median of the last few rides, so one odd ride (or an odd
-- value carried over from older data) can't drag it off.
function DW:SetDur(r, from, trip)
  local ia = tramEnds(r)
  if ia then
    local baseline = self:TramTimingBase(r)[from == ia and "ab" or "ba"]
    if math.abs(trip - baseline) > TOL then return false end
  end
  r.trips = r.trips or {}
  local list = r.trips[from]
  if not list then
    list = {}
    r.trips[from] = list
  end
  list[#list + 1] = trip
  while #list > 5 do table.remove(list, 1) end
  -- a big change (a different route reusing the dock) starts over
  if math.abs(trip - (r.dur[from] or trip)) >= 20 then
    for i = #list - 1, 1, -1 do table.remove(list, i) end
  end
  local sorted = {}
  for i, v in ipairs(list) do sorted[i] = v end
  table.sort(sorted)
  local n = #sorted
  local _, baseline = self:VerifiedTiming(r, from)
  r.dur[from] = baseline or ((n % 2 == 1) and sorted[(n + 1) / 2] or (sorted[n / 2] + sorted[n / 2 + 1]) / 2)
  return true
end

-- Builds before 1.4.0 treated a shipped trip baseline as though it were the
-- first measured sample. Baselines are recovery data, not observations: once
-- a complete ride is measured, only measured rides should drive the running
-- duration. Remove that one synthetic sample without touching the permanent
-- baseline in DockWatchPaths.lua.
function DW:MigrateMeasuredTrips()
  if db.measuredTripsOnly then return 0 end
  local changed = 0
  for _, r in pairs(db.routes or {}) do
    local e, aIsA = self:Builtin(r)
    local b = e and e.base
    if b and r.trips then
      local ka, kb = aIsA and "ab" or "ba", aIsA and "ba" or "ab"
      for _, item in ipairs({ { r.a, b[ka] }, { r.b, b[kb] } }) do
        local from, baseline = item[1], item[2]
        local list = r.trips[from]
        if baseline and list and #list >= 2 then
          for i, sample in ipairs(list) do
            if math.abs(sample - baseline) < 0.05 then
              table.remove(list, i)
              local sorted = {}
              for j, v in ipairs(list) do sorted[j] = v end
              table.sort(sorted)
              local n = #sorted
              r.dur[from] = (n % 2 == 1) and sorted[(n + 1) / 2]
                or (sorted[n / 2] + sorted[n / 2 + 1]) / 2
              changed = changed + 1
              break
            end
          end
        end
      end
    end
  end
  db.measuredTripsOnly = true
  return changed
end

---------------------------------------------------------------------------
-- sharing
---------------------------------------------------------------------------
local queue, sending = {}, false
local whispered = {} -- name -> GetTime() we last whispered them (to hide "not online")
-- What we sent recently (text -> GetTime()). A message that comes back word
-- for word is our own echo, whatever form our name arrives in: on WoW
-- Forever the sender's name can come back differently from how the game
-- gives us our own (first and last name, a realm, no space...).
-- (Each also tells us how long the server took to deliver it: on WoW
-- Forever that has been anything from a few seconds to well over a minute,
-- depending on the server, so the timeouts below follow what's measured
-- instead of fixed numbers.)
local echo = { sent = {}, via = {}, lags = {} }
local ECHO_KEEP = 300 -- a message not back after this long counts as lost
-- (dist: "CHANNEL" or "GUILD", kept for the test-build delay log)
function echo.note(m, dist)
  local t = GetTime()
  for k, at in pairs(echo.sent) do
    if t - at > ECHO_KEEP then
      echo.sent[k] = nil
      echo.lost = (echo.lost or 0) + 1
      echo.log({ k = "lost", d = echo.via[k] })
      echo.via[k] = nil
    end
  end
  echo.sent[m] = t
  echo.via[m] = dist
end
-- one of ours came back: how long did it take?
function echo.mine(m)
  local at = echo.sent[m]
  if not at then return false end
  echo.sent[m] = nil
  local via = echo.via[m]
  echo.via[m] = nil
  local lag = GetTime() - at
  local before = echo.recent()
  local l = echo.lags
  l[#l + 1] = lag
  while #l > 8 do table.remove(l, 1) end
  echo.log({ k = "lag", s = r1(lag), d = via })
  if lag >= 30 and before < 30 then
    dbg(("messages are slow right now: about %ds to get through the server"):format(math.floor(lag + 0.5)))
  end
  return true
end
-- the longest of the last few delays (0 if none measured yet)
function echo.recent()
  local mx = 0
  for _, v in ipairs(echo.lags) do if v > mx then mx = v end end
  return mx
end
-- how long to wait for a reply that has to cross the server: at least
-- `min`, longer while the server is slow, never more than 10 minutes
function echo.window(min)
  return math.min(600, math.max(min, 3 * echo.recent()))
end
-- (test builds: each delay with where you were, to find out what makes the
-- server slow; and any of ours that never came back)
function echo.log(e)
  if not (IS_DEV and db) then return end
  db.lagLog = db.lagLog or {}
  e.t = r1(DW.Now())
  e.z = placeName()
  local log = db.lagLog
  log[#log + 1] = e
  while #log > 300 do table.remove(log, 1) end
end
DW.Echo = echo

-- Background sends and roster work share the same post-load quiet period.
function DW:SharingLoadHold(now)
  if self.channelLoading then return 1 end
  return math.max(0, 4 - (now - math.max(self.sharingScreenAt or -math.huge, self.channelWorldAt or -math.huge)))
end

-- Whisper pacing is session-only and counts native send attempts, including failures.
do
  local interval, tokens = 4, 2
  local refillAt, recoverAt, latest
  local attempts, relays = {}, {}
  local pumping = false

  local function refresh(now)
    if recoverAt and now >= recoverAt then
      local minutes = 1 + math.floor((now - recoverAt) / 60)
      interval = math.max(4, interval / 2 ^ math.min(minutes, 4))
      recoverAt = interval > 4 and recoverAt + minutes * 60 or nil
    end
    if refillAt and now >= refillAt + interval then
      local earned = math.floor((now - refillAt) / interval)
      tokens = math.min(2, tokens + earned)
      refillAt = tokens < 2 and refillAt + earned * interval or nil
    end
    for _, history in ipairs({attempts, relays}) do
      while history[1] and now - history[1] >= 60 do table.remove(history, 1) end
    end
  end

  function DW:WhisperPacingSnapshot()
    refresh(GetTime())
    return interval, tokens, #attempts, #relays
  end

  function DW:RecordWhisperAttempt(relay)
    local now = GetTime()
    refresh(now)
    latest = { at = now }
    attempts[#attempts + 1] = now
    if relay then relays[#relays + 1] = now end
    if tokens == 2 then refillAt = now end
    tokens = math.max(0, tokens - 1)
  end

  function DW:ApplyWhisperBackoff(now)
    if not latest or latest.warned or now < latest.at or now - latest.at > 1 then return false end
    refresh(now)
    latest.warned = true
    interval = math.min(64, interval * 2)
    tokens, refillAt, recoverAt = 0, now, now + 60
    return true, interval
  end

  function DW:PumpWhispers()
    if pumping then return end
    pumping = true
    local function drain()
      if not (db and db.share) then
        wipe(queue)
        pumping = false
        return
      end
      local queuedNow = DW.Now()
      for index = #queue, 1, -1 do
        local entry = queue[index]
        if entry.dist == "WHISPER" and queuedNow - entry.queuedAt > 300 then
          table.remove(queue, index)
          DW:DeliverySample("queueAge", entry.dist, queuedNow - entry.queuedAt)
          DW:RecordShareTransport("queueExpired", entry.dist)
        end
      end
      while true do
        refresh(GetTime())
        local pending, ready
        for index, entry in ipairs(queue) do
          if entry.dist == "WHISPER" then
            pending = true
            if tokens > 0 and (not entry.gossip or #relays < 15) then
              ready = index
              break
            end
          end
        end
        local hold = ready and DW:SharingLoadHold(GetTime()) or 0
        if hold > 0 then C_Timer.After(hold, drain); return end
        if not ready then
          if pending then C_Timer.After(1, drain)
          else pumping = false end
          return
        end
        local entry = table.remove(queue, ready)
        DW:DeliverySample("queueAge", entry.dist, math.max(0, queuedNow - entry.queuedAt))
        if entry.target then DW:SendSharePacket(entry, entry.target) end
      end
    end
    drain()
  end
end

local function pump()
  if not (db and db.share) then wipe(queue) sending = false return end
  local pause = (DW.shareSendPausedUntil or 0) - GetTime()
  if pause > 0 then C_Timer.After(pause, pump); return end
  local index
  for i, entry in ipairs(queue) do
    if entry.dist ~= "WHISPER" then index = i break end
  end
  if not index then sending = false return end
  if queue[index].dist == "GUILD" then
    local hold = DW:SharingLoadHold(GetTime())
    if hold > 0 then C_Timer.After(hold, pump); return end
  end
  local e = table.remove(queue, index)
  if e.queuedAt then DW:DeliverySample("queueAge", e.dist, math.max(0, DW.Now() - e.queuedAt)) end
  if e.queuedAt and DW.Now() - e.queuedAt > 300 then
    DW:RecordShareTransport("queueExpired", e.dist)
    C_Timer.After(1, pump)
    return
  end
  if e.dist == "CHANNEL" then
    local id = GetChannelName(CHANNEL)
    if not id or id == 0 then
      -- Wait for an actual channel slot, not cosmetic channel ordering.
      table.insert(queue, e) -- other transports must still get their turn
      if DW.JoinChannel then DW.JoinChannel() end
      C_Timer.After(0.75, pump)
      return
    else
      -- CHANNEL broadcasts disabled: keep membership for roster discovery only.
      -- Restore only if the client/server permits addon channel messages again.
      -- DW:SendSharePacket(e, id)
    end
  elseif e.dist == "GUILD" then
    if IsInGuild and IsInGuild() then
      DW:SendSharePacket(e)
    end
  elseif e.dist == "RAID" or e.dist == "PARTY" then
    -- (dropped here before 1.3.0, so update notices never reached the group;
    -- not noted as an echo: only channel and guild delays are measured)
    local inIt = (e.dist == "RAID") and (IsInRaid and IsInRaid()) or (e.dist == "PARTY" and IsInGroup and IsInGroup())
    if inIt then DW:SendSharePacket(e) end
  end
  C_Timer.After(1, pump)
end

-- Bounded transport counters: no message contents or new sender history.
-- Membership alone cannot tell us whether the data feed actually works.
function DW:ShareTransportStats()
  if type(db.shareTransport) ~= "table" or db.shareTransport.version ~= VERSION or db.shareTransport.schema ~= 2 then
    db.shareTransport = { version = VERSION, schema = 2, since = DW.Now(), byDistribution = {} }
  end
  return db.shareTransport
end

function DW:DeliverySample(kind, dist, value)
  if not self.deliverySession then
    local sessions = db.deliverySessions or {}
    db.deliverySessions = sessions
    self.deliverySession = { at = DW.Now(), channels = {}, oldestQueued = 0 }
    sessions[#sessions + 1] = self.deliverySession
    if #sessions > 8 then table.remove(sessions, 1) end
  end
  local entry = self.deliverySession
  if kind == "queueAge" then
    entry.oldestQueued = math.max(entry.oldestQueued, value)
    return
  end
  if dist ~= "GUILD" and dist ~= "WHISPER" and dist ~= "PARTY" and dist ~= "RAID" then return end
  local counters = entry.channels[dist] or {}
  entry.channels[dist] = counters
  counters[kind] = (counters[kind] or 0) + 1
end

-- Schedule packets have no request ID. Attribute a whisper only after an
-- acknowledged saved-peer query to that same sender, within its reply window.
function DW:SavedPeerReplyFrom(sender)
  local reply = self.savedPeerReply
  if reply and GetTime() >= reply.expiresAt then
    self.savedPeerReply = nil
    return
  end
  if reply and self:WhisperTargetKey(sender) == reply.key then return reply end
end

function DW:RecordShareTransport(kind, distribution, code, sender)
  self.shareTransportSession = self.shareTransportSession or { byDistribution = {} }
  for _, s in ipairs({self:ShareTransportStats(), self.shareTransportSession}) do
    s[kind] = (tonumber(s[kind]) or 0) + 1
    s.lastAt = DW.Now()
    local how = distribution
    if how ~= "CHANNEL" and how ~= "GUILD" and how ~= "WHISPER" and how ~= "PARTY"
       and how ~= "RAID" and how ~= "INSTANCE_CHAT" then how = "OTHER" end
    local counts = s.byDistribution[how] or {}
    counts[kind] = (tonumber(counts[kind]) or 0) + 1
    if kind == "selfEcho" and code == "matched" then
      counts.matchedEcho = (tonumber(counts.matchedEcho) or 0) + 1
    end
    s.byDistribution[how] = counts
    if kind == "peer" and distribution == "CHANNEL" then
      s.peerChannel = (tonumber(s.peerChannel) or 0) + 1
    end
    if kind == "accepted" then
      s.lastAcceptedObservation = code
      if s == self.shareTransportSession then
        s.lastAcceptedPacketAt = GetTime()
        s.lastAcceptedDistribution = how
        local reply = how == "WHISPER" and self:SavedPeerReplyFrom(sender)
        s.lastAcceptedFromSavedPeer = reply and reply.acknowledged or nil
      end
    end
    if kind == "failed" then
      s.lastFailure = tostring(code):sub(1, 120)
      s.lastFailureAt = DW.Now()
      s.lastFailureDistribution = distribution
    end
  end
  if self.RecordBetaEvent then
    if kind=="discoveryQuery" then self:RecordBetaEvent("sharing","Schedule request queued",distribution)
    elseif kind=="accepted" then self:RecordBetaEvent("sharing","Schedule accepted",distribution)
    end
  end
end

function DW:SendSharePacket(e, target)
  -- Defense for direct callers; channel membership/receiving remain enabled.
  if e.dist == "CHANNEL" then return false end
  if e.dist == "GUILD" and not (IsInGuild and IsInGuild()) then return false end
  -- The client API declares targeted-channel destinations as strings.
  if e.dist == "CHANNEL" and target ~= nil then target = tostring(target) end
  local splitProbe = IS_DEV and e.m:sub(1,4)=="W;1;" and self.AllowSplitWhisperSend
  if splitProbe and not self:AllowSplitWhisperSend(e.m) then return false end
  if e.dist == "WHISPER" and self:IsWhisperTargetOffline(target) then return false end
  local action = self.BeginReportAction and self:BeginReportAction("Send addon message " .. e.dist, e.dist == "WHISPER")
  if e.dist == "WHISPER" then
    whispered[target] = GetTime()
    self:RecordWhisperAttempt(e.gossip)
  end
  local ok, code = pcall(C_ChatInfo.SendAddonMessage, PREFIX, e.m, e.dist, target)
  if action then self:FinishReportAction(action, ok, code) end
  if splitProbe then self:NoteSplitWhisperSend(e.m,ok,code) end
  if ok and e.dist == "WHISPER" and not secret(code)
    and code == (Enum and Enum.SendAddonMessageResult and Enum.SendAddonMessageResult.TargetOffline or 12) then
    self:MarkWhisperTargetOffline(target)
  end
  if e.m:sub(1, 2) == "D;" then
    local result = ok and (code == nil or code == true or code == 0) and "sent"
      or ok and (code == 3 or code == 8) and "throttled" or "rejected"
    self:DeliverySample(result, e.dist)
  end
  if ok and (code == nil or code == true or code == 0) then
    self:RecordShareTransport("sent", e.dist)
    if e.dist == "WHISPER" and e.m:sub(1, 2) == "Q;" then
      local key = self:WhisperTargetKey(target)
      if e.savedPeerFallback and key then
        self.savedPeerReply = { key = key, expiresAt = GetTime() + echo.window(180) }
      elseif self.savedPeerReply and self.savedPeerReply.key == key then
        self.savedPeerReply = nil
      end
    end
    if e.dist == "CHANNEL" or e.dist == "GUILD" or e.trackEcho then echo.note(e.m, e.dist) end
    return true
  end
  self:RecordShareTransport("failed", e.dist, code)
  -- A whisper is attempted once. Keep the existing group and guild retry policy.
  if e.dist ~= "WHISPER" and ok and (code == 3 or code == 8) then
    local retries = e.retries or 0
    self.shareSendPausedUntil = GetTime() + 4 * 2 ^ math.min(retries, 2)
    if retries < 3 then
      e.retries = retries + 1
      self:RecordShareTransport("retried", e.dist)
      if #queue < 200 then table.insert(queue, 1, e)
      else self:RecordShareTransport("queueDropped", e.dist) end
    end
  end
  return false
end

function DW:RegisterSharingPrefix()
  local ok, code = pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX)
  local s = self:ShareTransportStats()
  s.prefixRegistered = ok and (code == nil or code == true or code == 0) or false
  s.prefixResult = tostring(code):sub(1, 120)
  return s.prefixRegistered
end

function DW:PrintSharingTransport(output)
  local report = output or msg
  local s = self:ShareTransportStats()
  report("network", VERSION, "channel slot:", tostring(GetChannelName(CHANNEL)), "ready:", tostring(self.channelReady == true))
  report(("sharing since %s: sent %d, failed %d, retries %d; peer packets %d (%d via channel), own echoes %d")
    :format(date("%H:%M", math.floor(s.since)), s.sent or 0, s.failed or 0, s.retried or 0,
      s.peer or 0, s.peerChannel or 0, s.selfEcho or 0))
  report("prefix registered:", tostring(s.prefixRegistered), "result:", s.prefixResult or "not recorded")
  report(("observations accepted %d, reports rejected %d, duplicates %d")
    :format(s.accepted or 0, s.rejected or 0, s.duplicate or 0))
  for _, how in ipairs({ "CHANNEL", "GUILD", "WHISPER" }) do
    local c = s.byDistribution[how] or {}
    report(("%s: sent %d, failed %d, peer packets %d, observations accepted %d, own echoes %d (%d matched sends)")
      :format(how, c.sent or 0, c.failed or 0, c.peer or 0, c.accepted or 0, c.selfEcho or 0, c.matchedEcho or 0))
  end
  report("sharing queue:", #queue, "/ 200; coalesced:", s.queueCoalesced or 0,
    "dropped:", s.queueDropped or 0, "expired:", s.queueExpired or 0)
  if s.lastFailure then report("last send failure:", s.lastFailureDistribution, s.lastFailure) end
end

-- queue a message: to your layer's channel (default), your guild, your
-- party or raid, or a whisper to one player
local function send(m, dist, target, trackEcho, gossip, fresh, savedPeerFallback)
  if not db.share then return false end
  dist = dist or "CHANNEL"
  if dist == "GUILD" and not (IsInGuild and IsInGuild()) then return false end
  if dist == "WHISPER" and DW:IsWhisperTargetOffline(target) then return false end
  -- Keep legacy broadcast call sites for a future transport reversal, but do
  -- not enqueue channel traffic or let it delay whisper/guild/group sharing.
  if dist == "CHANNEL" then return false end
  -- Coalesce before adding random echo tags. One queued identical request or
  -- observation per destination is enough; do not build redundant backlogs.
  for _, entry in ipairs(queue) do
    if entry.raw == m and entry.dist == dist and entry.target == target and entry.trackEcho == trackEcho then
      DW:RecordShareTransport("queueCoalesced", dist)
      return true
    end
  end
  if #queue >= 200 then
    -- Actual observations can displace optional timing diagnostics.
    if m:sub(1, 2) == "D;" then
      for index, entry in ipairs(queue) do
        if entry.m:sub(1, 2) == "S;" then
          table.remove(queue, index)
          DW:RecordShareTransport("queueDropped", entry.dist)
          break
        end
      end
    end
    if #queue >= 200 then DW:RecordShareTransport("queueDropped", dist); return false end
  end
  local raw = m
  -- Every query (Q) and departure (D) gets a random tag on the end, one per
  -- message sent. DockWatch recognises its own messages by their text (see
  -- echo), and without the tag two players could send exactly the same text:
  -- every Horde player on 1.3.0 asks "Q;1.3.0;Horde", and two players
  -- answering with the same built-in route and the same shared departure
  -- build the same D. One player's message was then taken for the other's
  -- own, and that player's times were ignored for a while. Older versions
  -- don't read past the fields they know, so they ignore the tag.
  -- (Kept inside send: the file is at Lua 5.1's limit of 200 top-level locals.)
  local k = m:sub(1, 2)
  if k == "Q;" or k == "D;" then
    m = m .. ";" .. ("%06x"):format(math.random(0, 0xFFFFFF))
  end
  if #m > 255 then DW:RecordShareTransport("failed", dist, "payload exceeds 255 bytes") return false end
  local position = #queue + 1
  if fresh then
    while position > 1 and not queue[position - 1].fresh do position = position - 1 end
  elseif not gossip then
    while position > 1 and queue[position - 1].gossip and not queue[position - 1].fresh do
      position = position - 1
    end
  end
  table.insert(queue, position, {m=m, raw=raw, dist=dist, target=target, trackEcho=trackEcho,
                                queuedAt=DW.Now(), gossip=gossip, fresh=fresh, savedPeerFallback=savedPeerFallback})
  if dist == "WHISPER" then DW:PumpWhispers()
  elseif not sending then sending = true pump() end
  return true
end

---------------------------------------------------------------------------
if IS_DEV then
  function DW:QueueSplitWhisper(payload,target)
    return self:CanQueryPeer(target) and send(payload,"WHISPER",target)
  end
end

function DW:QueueGossipPacket(payload, target, fresh)
  if not db.share or #queue >= 200 or #payload + 7 > 255 then return false end
  return send(payload, "WHISPER", target, nil, true, fresh)
end

-- sharing across layers
--
-- WoW Forever splits the world into layers, and a custom chat channel only
-- reaches players on your own layer. The boats run on the same clock on
-- every layer, though, so a time seen anywhere is good everywhere. To get it
-- across, DockWatch remembers other DockWatch users ("peers") and, for your
-- own fresh sightings, also whispers a few who aren't in your channel right
-- now (most likely on other layers) and tells your guild. Whoever gets it
-- passes it on to their own layer's channel. When you change layers,
-- DockWatch asks the new layer's channel for its times and shares yours.
---------------------------------------------------------------------------
local RELAY_TO       = 5          -- players to whisper per fresh sighting
local RELAY_GRACE    = 60         -- after joining the channel, listen this long
                                  -- (to learn who's on our layer) before whispering
local PEER_COOLDOWN  = 60         -- seconds between whispers to one player
local PEER_KEEP      = 14 * 86400 -- expire peers by last confirmed contact
local PEER_MAX       = 500
local OFFLINE_SKIP   = 30 * 60    -- don't whisper someone "not online" for this long
local RELAY_RECENT   = 10 * 60    -- only whisper players heard from this recently
local SAME_LAYER     = 10 * 60    -- heard in our channel this recently = same layer
local RESYNC_GAP     = 120        -- at most one layer-change resync this often

local heardInChannel = {} -- name -> { t = GetTime(), layer = layerEpoch }
local heardInGuild = {}   -- name -> true: guildmates get the guild message anyway
local layerEpoch, layerKey, lastResync = 0, nil, 0
local whisperReplyAt = {} -- name -> GetTime() we last answered their whispered request

-- "please share your times": version, and (from 1.2.0) faction, so others
-- don't try to whisper across factions
function DW.QueryMsg() return "Q;" .. VERSION .. ";" .. (myFaction or "") end

local function confirmedPeerAt(peer, now)
  if type(peer) ~= "table" then return end
  -- Older saves record receipt of a direct reply in reachedAt.
  local seen = peer.confirmedAt or peer.reachedAt
  if type(seen) == "number" and seen > 0 and seen <= now and now - seen < PEER_KEEP then
    return seen
  end
end

local function prunePeers(limit)
  if type(db.peers) ~= "table" then db.peers = {}; return end
  local now = DW.Now()
  if secret(now) or type(now) ~= "number" then return end
  local list = {}
  for name, peer in pairs(db.peers) do
    -- Keep older observation history for the Sharing view, but only direct
    -- replies from those saves qualify for automatic discovery fallback.
    local seen = type(peer) == "table" and (peer.confirmedAt or peer.seen)
    if type(name) ~= "string" or name == "" or type(seen) ~= "number"
      or not (seen > 0 and seen <= now and now - seen < PEER_KEEP) then
      db.peers[name] = nil
    else
      list[#list + 1] = { name = name, seen = seen }
    end
  end
  if #list <= (limit or PEER_MAX) then return end
  table.sort(list, function(a, b)
    if a.seen == b.seen then return a.name < b.name end
    return a.seen > b.seen
  end)
  for i = (limit or PEER_MAX) + 1, #list do db.peers[list[i].name] = nil end
end

local function notePeer(name, ver, dist, faction)
  if not (db and type(name) == "string" and name ~= "") then return end
  local now = DW.Now()
  if secret(now) or type(now) ~= "number" then return end
  db.peers = type(db.peers) == "table" and db.peers or {}
  local peer = db.peers[name]
  if type(peer) ~= "table" then
    prunePeers(PEER_MAX - 1)
    peer = {}
    db.peers[name] = peer
  end
  peer.seen, peer.confirmedAt = now, now
  if ver and ver ~= "" then peer.ver = ver end
  if faction == "Alliance" or faction == "Horde" then peer.fac = faction end
  if dist == "WHISPER" then peer.reachedAt = now end
  peer.off = nil
  DW:ClearWhisperTargetOffline(name)
  if dist == "CHANNEL" then heardInChannel[name] = { t = GetTime(), layer = layerEpoch } end
  if dist == "GUILD" then heardInGuild[name] = true end
end

function DW:KnownDiscoveryPeer(now, recentlyAsked, onlyKey)
  local best, latest
  for name, peer in pairs(db.peers or {}) do
    local seen = confirmedPeerAt(peer, now)
    if seen and (not latest or seen > latest or (seen == latest and name < best))
      and self:CanQueryPeer(name) then
      local key = self:WhisperTargetKey(name)
      if key and (not onlyKey or key == onlyKey) and not recentlyAsked[key] then
        best, latest = name, seen
      end
    end
  end
  return best
end

local function verAtLeast(v, a, b, c) -- is version v at least a.b.c?
  local x, y, z = (v or ""):match("^(%d+)%.(%d+)%.(%d+)%-dev$")
  if not x then x, y, z = (v or ""):match("^(%d+)%.(%d+)%.(%d+)$") end
  x, y, z = tonumber(x), tonumber(y), tonumber(z)
  if not x then return false end
  if x ~= a then return x > a end
  if y ~= b then return y > b end
  return z >= c
end

-- players most likely on another layer: heard from in the last few days, but
-- not in our channel lately; DockWatch 1.2.0+ first, then at random
local function relayTargets(n)
  local now, t, out = GetServerTime(), GetTime(), {}
  for name, p in pairs(db.peers or {}) do
    local hc = heardInChannel[name]
    local sameLayer = false
    local resting = whispered[name] and t - whispered[name] < PEER_COOLDOWN
    local offline = p.off and now - p.off < OFFLINE_SKIP
    local otherSide = p.fac and myFaction and p.fac ~= myFaction -- can't whisper them
    local guildmate = heardInGuild[name] and IsInGuild and IsInGuild()
    -- only players heard from in the last few minutes: anyone quieter may
    -- have logged off, and whispering them makes the game say so in chat
    if not sameLayer and not resting and not offline and not otherSide and not guildmate
       and now - (p.seen or 0) < RELAY_RECENT then
      out[#out + 1] = { name = name, roll = math.random(), new = verAtLeast(p.ver, 1, 2, 0) }
    end
  end
  -- 1.2.0+ first (they pass it on), otherwise a random pick each time, so
  -- relays spread over more people (and more layers) instead of always
  -- going to whoever we heard from last
  table.sort(out, function(x, y)
    if x.new ~= y.new then return x.new end
    return x.roll < y.roll
  end)
  local names = {}
  for i = 1, math.min(n, #out) do names[i] = out[i].name end
  return names
end

-- "No player named X is currently playing": the game's answer when
-- DockWatch whispers a player who has logged off. Players must never see it.
-- The name is read out of the message itself (any form: two-part names with
-- a space, with or without a realm, any capitalisation) and compared with
-- everyone DockWatch whispered in the last minute.
local notFoundPat
local function notFoundName(text)
  if type(text) ~= "string" or secret(text) then return end
  if not notFoundPat and ERR_CHAT_PLAYER_NOT_FOUND_S then
    local template = ERR_CHAT_PLAYER_NOT_FOUND_S
    local start, finish = template:find("%%[%d%$]*s")
    if start then
      local before = template:sub(1,start-1):gsub("([^%w])","%%%1")
      local after = template:sub(finish+1):gsub("([^%w])","%%%1")
      notFoundPat = "^" .. before .. "(.+)" .. after .. "$"
    end
  end
  return (notFoundPat and text:match(notFoundPat)) or text:match("^No player named '(.+)' is currently playing%.$")
end
local function normName(n)
  n = (Ambiguate and Ambiguate(n, "none")) or n
  return (n:gsub("%-.*$", ""):gsub("%s+", ""):lower())
end
function DW:WhisperTargetKey(name)
  if type(name) ~= "string" or secret(name) then return end
  local character, realm = name:match("^([^%-]+)%-?(.*)$")
  if not character then return end
  if realm == "" and GetNormalizedRealmName then
    local ours = GetNormalizedRealmName()
    if not secret(ours) and type(ours) == "string" then realm = ours end
  end
  return (character .. "-" .. realm):gsub("%s+",""):lower()
end

function DW:IsWhisperTargetOffline(target)
  local key = self:WhisperTargetKey(target)
  local at = self.offlineWhisperTargets and self.offlineWhisperTargets[key]
  local peer = db and db.peers and db.peers[target]
  at = at or (type(peer) == "table" and peer.off)
  return type(at) == "number" and self.Now() - at < OFFLINE_SKIP
end

function DW:MarkWhisperTargetOffline(target)
  local key = self:WhisperTargetKey(target)
  if not key then return end
  local now = self.Now()
  self.offlineWhisperTargets = self.offlineWhisperTargets or {}
  for peer,at in pairs(self.offlineWhisperTargets) do
    if now-at >= OFFLINE_SKIP then self.offlineWhisperTargets[peer] = nil end
  end
  self.offlineWhisperTargets[key] = now
  for name,peer in pairs(db and db.peers or {}) do
    if self:WhisperTargetKey(name) == key and type(peer) == "table" then peer.off = now end
  end
  for i=#queue,1,-1 do
    local packet = queue[i]
    if packet.dist == "WHISPER" and self:WhisperTargetKey(packet.target) == key then
      table.remove(queue,i)
      self:RecordShareTransport("offlineQueueDropped","WHISPER")
    end
  end
end

function DW:ClearWhisperTargetOffline(name)
  local key = self:WhisperTargetKey(name)
  if not key then return end
  if self.offlineWhisperTargets then self.offlineWhisperTargets[key] = nil end
  for peerName,peer in pairs(db and db.peers or {}) do
    if type(peer) == "table" and peer.off and self:WhisperTargetKey(peerName) == key then peer.off = nil end
  end
end

function DW:RecordDevBackupWhisper(field, name)
  local watch=self:ActiveDevBackupWatch()
  if not watch then return end
  local peer=normName(name)
  if field=="requestAt" then
    watch.peers[peer]=true
  elseif not watch.peers[peer] then
    return
  end
  watch[field]=DW.Now()
end

function DW:OwnPeerName()
  return echo.from or myName or (GetUnitName and GetUnitName("player", true))
end

function DW:SendBoatMeasurement(message)
  if not (db and db.share) then return end
  if IsInGuild and IsInGuild() then send(message, "GUILD") end
  if IsInRaid and IsInRaid() then send(message, "RAID")
  elseif IsInGroup and IsInGroup() then send(message, "PARTY") end
  for _, peer in ipairs(relayTargets(6)) do send(message, "WHISPER", peer) end
end

function DW:CanQueryPeer(name)
  if not (db and db.share) or type(name) ~= "string" or name == "" or #name > 100 then return false end
  if self:IsWhisperTargetOffline(name) then return false end
  local own = self:OwnPeerName()
  if own and normName(name) == normName(own) then return false end
  local p = db.peers and db.peers[name]
  if p and ((p.fac and myFaction and p.fac ~= myFaction)
    or (p.off and DW.Now() - p.off < OFFLINE_SKIP)) then return false end
  return true
end

function DW:RequestPeerSchedule(name, snapshots, savedPeerFallback)
  if not self:CanQueryPeer(name) then return false end
  local message = self.QueryMsg() .. (snapshots and ";SNAP" or "")
  if not send(message, "WHISPER", name, nil, nil, nil, savedPeerFallback) then return false end
  self:RecordShareTransport("discoveryQuery", "WHISPER")
  return true
end

function DW:ShareRestartNotice(action, at)
  local now = math.floor(DW.Now())
  if action == "P" then
    self.localRestartNotice = { at = at, id = now .. "-" .. math.random(100000, 999999) }
  end
  local notice = self.localRestartNotice
  if not notice then return end
  local packet = table.concat({"N", 1, action, notice.id, math.floor(notice.at), now, 0}, ";")
  if db.share then
    send(packet, "GUILD")
    for _, peer in ipairs(relayTargets(3)) do send(packet, "WHISPER", peer) end
  end
  if action == "C" then self.localRestartNotice = nil end
end

function DW:ReceiveRestartNotice(f, dist, sender)
  if (dist ~= "WHISPER" and dist ~= "GUILD") or f[2] ~= "1" then return end
  local action, id = f[3], f[4]
  local at, seen, hop = tonumber(f[5]), tonumber(f[6]), tonumber(f[7])
  local now = DW.Now()
  if (action ~= "P" and action ~= "C") or not id or #id > 24
     or not id:match("^%d+%-%d%d%d%d%d%d$")
     or not at or not seen or (hop ~= 0 and hop ~= 1)
     or seen < now - 600 or seen > now + 20 or at < seen - 20 or at > seen + 7200 then return end
  local notices = db.peerRestartNotices or {}
  db.peerRestartNotices = notices
  local count = 0
  for token, data in pairs(notices) do
    if data.expires <= now then notices[token] = nil else count = count + 1 end
  end
  local previous = notices[id]
  if action == "C" then
    if not previous or previous.canceled or previous.at ~= at or seen < previous.seen then return end
  elseif previous or count >= 16 then return end
  notices[id] = { at = at, seen = seen, canceled = action == "C", expires = math.max(at, seen) + 600 }
  msg((action == "C" and "Restart cancellation" or "Restart warning")
    .. " reported by another player at " .. date("%H:%M:%S", seen))
  if hop == 0 then
    local packet = table.concat({"N", 1, action, id, at, seen, 1}, ";")
    for _, peer in ipairs(relayTargets(3)) do
      if peer ~= sender then send(packet, "WHISPER", peer) end
    end
  end
end

-- is `text` the not-playing answer for someone DockWatch whispered? Marks
-- them offline (never whispered again until heard from) and says so.
local function ourOffline(text)
  local who = notFoundName(text)
  if not who then return false end
  local key, t, ours = DW:WhisperTargetKey(who), GetTime(), false
  if not key then return false end
  for name, at in pairs(whispered) do
    if t - at < echo.window(180) and DW:WhisperTargetKey(name) == key then ours = true end
  end
  if ours then
    DW:MarkWhisperTargetOffline(who)
  else
    for name, peer in pairs(db and db.peers or {}) do
      if type(peer) == "table" and DW:WhisperTargetKey(name) == key then
        DW:MarkWhisperTargetOffline(who)
        break
      end
    end
  end
  return ours
end
local function hideOffline(_, _, text)
  return ourOffline(text) and true or false
end
DW.HideOffline = hideOffline
DW.OurOffline = ourOffline

-- Attach the filter once everything has loaded, and check it's still there
-- on every loading screen: a chat addon that rebuilds the chat frames can
-- drop filters added earlier.
do
  local addedFilters = {}
  local function hideJoinRefusal(...)
    return DW:QuietJoinNotice(...)
  end
  local function ensureChatFilter(event, filter)
    local add = (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter) or ChatFrame_AddMessageEventFilter
    local get = (ChatFrameUtil and ChatFrameUtil.GetMessageEventFilters) or ChatFrame_GetMessageEventFilters
    if not add then return end
    if get then
      local ok, list = pcall(get, event)
      if ok and type(list) == "table" then
        for _, f in ipairs(list) do if f == filter then return end end
      end
    elseif addedFilters[event] then
      return
    end
    if pcall(add, event, filter) then addedFilters[event] = true end
  end
  function DW.EnsureFilter()
    ensureChatFilter("CHAT_MSG_SYSTEM", hideOffline)
    if DW.QuietJoinNotice then ensureChatFilter("CHAT_MSG_CHANNEL_NOTICE", hideJoinRefusal) end
  end
end

-- Share the latest departure from `from`. how: nil = your layer's channel;
-- "GUILD" / "WHISPER" (with target) = just there; "ORIGIN" = your own fresh
-- sighting: your channel, your guild, and a few players on other layers.
function DW:HasDevBridgeSchedule()
  local now = self.Now()
  local earliest = math.max(now - 21600, self.db.restartAt or 0)
  local function recent(route)
    if not route or route.unconfirmed or not self:VerifiedTiming(route) then return false end
    for from, departures in pairs(route.deps) do
      local latest = departures[#departures]
      if latest and latest >= earliest and latest <= now+5
        and route.dur[from] and self:LeavesFrom(route,from) then return true end
    end
    return false
  end
  for _, route in pairs(self.db.routes) do
    if self.TramEnds(route) then
      local rails=route.railSchedules
      if rails and (recent(rails[1]) or recent(rails[2])) then return true end
    elseif recent(route) then return true end
  end
  return false
end

function DW:NoteDevRideFaction(r,from,stamp)
  if not IS_DEV or not myFaction then return end
  r.rideFaction=r.rideFaction or {}
  r.rideFaction[from]={stamp=stamp,faction=myFaction}
end

function DW:Broadcast(r, from, how, target)
  if not r.tramTrack and self.TramEnds(r) then
    for lane=1,2 do self:Broadcast(self:TramTrack(r,lane),from,how,target) end
    return
  end
  if r.unconfirmed then return end
  local list = r.deps[from]
  if not list or #list == 0 then return end
  local latest = list[#list]
  if r.period and self:VerifiedTiming(r) then
    latest = self:ActiveDepartureEvidence(r, from, DW.Now())
    if not latest then return end
  elseif db.restartAt and DW.Now() >= db.restartAt and latest < db.restartAt then
    return
  end
  local period,reference=r.period,self:ProtectedPhase(r,from)
  if period and reference then
    local n=math.floor((latest-reference)/period+0.5)
    if math.abs(latest-reference-n*period)>TOL then return end
  end
  local to = self:Other(r, from)
  local fd, td = r.docks[from], r.docks[to]
  if not (fd and td and r.dur[from]) then return end
  local _, key = self:GetRoute(from, to)
  lastHeard[key .. (r.tramTrack and ":"..r.tramTrack or "") .. from] = DW.Now()
  local rideFaction=myFaction
  if IS_DEV then
    local origin=type(r.rideFaction)=="table" and r.rideFaction[from]
    rideFaction=type(origin)=="table" and origin.stamp==latest and origin.faction or nil
  end
  local function clean(n) return ((n or ""):gsub(";", ""):sub(1, 40)) end
  local m = table.concat({
    "D", fd.i, math.floor(fd.x), math.floor(fd.y),
    td.i, math.floor(td.x), math.floor(td.y),
    r1(latest), math.floor(r.dur[from] + 0.5),
    r.period and r1(r.period) or 0,
    -- (only names known to be in your game's language: one saved by an
    -- older version could be another language's, and would go out labelled
    -- with yours in field 17)
    clean(ownLang(fd)), clean(ownLang(td)),
    r.tramTrack or self:LaneIndexAt(r, from, latest) or "",
    -- 14th: the rider's faction, only for your own rides (not relayed ones)
    (r.own and r.own[from] and math.abs(r.own[from] - latest) <= TOL and rideFaction) or "",
    -- 15th: the sender's DockWatch version (older versions ignore it)
    VERSION,
    -- 16th: if this boat carries on from `to` instead of coming back, the
    -- stop it goes on to ("instance:x:y"), so others learn the circuit
    self:NextStopField(r, key, to),
    -- 17th: the game language the names are in (from 1.3.0; older versions
    -- send none, so their names are never used)
    MY_LOC, "", "", "",
    ((r.pathEvidence and r.pathEvidence[from] == latest) and "R")
      or (r.own and r.own[from] == latest and "D") or "F",
  }, ";")
  if DW.MeasurementValue and self:Builtin(r) then
    local trip = self:MeasurementValue(r, from, "T")
    local loop = self:MeasurementValue(r, from, "L")
    m = m .. ";" .. (trip and "M" or "S") .. ";" .. (loop and "M" or "S")
  end
  if IS_DEV and r.tramTrack and r.own and r.own[from] == latest then
    local x = self:TramWireTrackX(r, from, r.tramTrack)
    if x then m=m..(DW.MeasurementValue and self:Builtin(r) and ";" or ";;;").."TRX:"..tostring(x) end
  end
  if how == "GUILD" or how == "WHISPER" then
    if IS_DEV and how=="WHISPER" and self.PrepareGossipBroadcast and not (r.own and r.own[from]==latest) then
      m=self:PrepareGossipBroadcast(r,from,m,true)
      if not m then return end
    end
    send(m, how, target)
    return
  end
  if how == "ORIGIN" and self.PrepareGossipOrigin then
    m = self:PrepareGossipOrigin(m)
    if self.RememberGossip then self:RememberGossip(r, from, m, nil, true) end
  elseif self.PrepareGossipBroadcast then m = self:PrepareGossipBroadcast(r, from, m) end
  send(m)
  if how == "ORIGIN" then
    send(m, "GUILD", nil, nil, nil, true)
    DW:RelayOut(m)
  end
end

-- Whisper a fresh sighting to a few players on other layers. Right after
-- joining the channel we don't yet know who's on our own layer (anyone could
-- look "elsewhere"), so wait until we've listened for a minute.
function DW:RelayOut(m, tries)
  if self.GossipObservation then self:GossipObservation(m, nil, true); return end
  local at = DW.channelReadyAt
  local wait = at and (at + RELAY_GRACE - GetTime()) or 10
  tries = tries or 0
  -- (if the channel never comes up, stop waiting after a couple of minutes)
  if wait > 0 and tries < 12 then
    C_Timer.After(math.max(wait, 1), function() DW:RelayOut(m, tries + 1) end)
    return
  end
  local names = relayTargets(RELAY_TO)
  for _, n in ipairs(names) do send(m, "WHISPER", n) end
  if #names > 0 then dbg("also sent to " .. #names .. " DockWatch user(s) on other layers") end
end

-- Say which version we run to the guild and group a few seconds after login,
-- so anyone there on an older one hears about the update right away instead
-- of after the sharing channel is joined. Uses the "anyone have times?"
-- message older versions already understand.
function DW:AnnounceVersion()
  if not (db and db.share) then return end
  if IsInGuild and IsInGuild() then
    send(DW.QueryMsg(), "GUILD")
    DW.guildAskedAt = GetTime()
  end
  if IsInRaid and IsInRaid() then
    send(DW.QueryMsg(), "RAID")
  elseif IsInGroup and IsInGroup() then
    send(DW.QueryMsg(), "PARTY")
  end
end

-- Where the boat arriving at `to` on route `key` goes next, if it's a
-- circuit: "instance:x:y" of the next stop, else "".
function DW:NextStopField(r, key, to)
  if not (r.noDep and r.noDep[to]) then return "" end
  local td = r.docks[to]
  for _, s in pairs(db.routes) do
    for x, pk in pairs(s.prevLeg or {}) do
      local sd = s.docks[x]
      if pk == key and sd and td and sd.i == td.i and dist(sd.x, sd.y, td.x, td.y) <= ROUTE_R then
        local nd = s.docks[self:Other(s, x)]
        if nd then return ("%d:%d:%d"):format(nd.i, math.floor(nd.x), math.floor(nd.y)) end
      end
    end
  end
  return ""
end

-- Someone told us the boat arriving at `to` on route `key` carries on to the
-- stop in `field` ("instance:x:y"). Mark it, if we know that next route.
local function learnNextStop(r, key, to, field)
  if twoWay(r) then return end -- a boat that goes back and forth (see twoWay)
  local ni, nx, ny = (field or ""):match("^(%-?%d+):(%-?%d+):(%-?%d+)$")
  ni, nx, ny = tonumber(ni), tonumber(nx), tonumber(ny)
  local td = r.docks[to]
  if not (ni and td) or ni < 0 or ni >= 100000 or math.abs(nx) > 20000 or math.abs(ny) > 20000 then return end
  for sk, s in pairs(db.routes) do
    if sk ~= key then
      for _, pair in ipairs({ { s.a, s.b }, { s.b, s.a } }) do
        local here, there = s.docks[pair[1]], s.docks[pair[2]]
        if here and there and here.i == td.i and dist(here.x, here.y, td.x, td.y) <= ROUTE_R
           and there.i == ni and dist(there.x, there.y, nx, ny) <= ROUTE_R and not twoWay(s) then
          r.noDep = r.noDep or {}
          if not r.noDep[to] then
            r.noDep[to] = true
            dbg("learned from others: the boat to", DW:Name(r, to), "carries on to", DW:Name(s, pair[2]))
          end
          s.prevLeg = s.prevLeg or {}
          s.prevLeg[pair[1]] = key
          return
        end
      end
    end
  end
end

-- Share every route seen in the last day (skipping ones someone shared in
-- the last minute). how/target as for Broadcast; nil = your layer's channel.
function DW:ShareAll(how,target)
  if not (db and db.share) then return end
  local now=DW.Now()
  local function shareRoute(r,key)
    for from,list in pairs(r.deps) do
      if #list>0 and (how=="WHISPER" or (lastHeard[key..from] or 0)<now-60)
         and now-list[#list]<86400 then self:Broadcast(r,from,how,target) end
    end
  end
  for key,r in pairs(db.routes) do
    if self.TramEnds(r) then
      for lane=1,2 do shareRoute(self:TramTrack(r,lane),key..":"..lane) end
    else shareRoute(r,key) end
  end
end

-- Acknowledgement is separate from D observations: shipped seeds never
-- become fresh confirmations. Older clients ignore the unknown A packet.
function DW:ReplyWhisperSchedule(target, snapshots)
  if not (db and db.share) then return end
  local observed, baselines = 0, 0
  local now = DW.Now()
  for _, r in pairs(db.routes) do
    for _, stamp in pairs(r.seed or {}) do
      if type(stamp) == "number" then baselines = baselines + 1 end
    end
    if not r.unconfirmed then
      for from, list in pairs(r.deps or {}) do
        local to = self:Other(r, from)
        if #list > 0 and now - list[#list] < 86400 and r.docks[from] and r.docks[to] and r.dur[from] then
          observed = observed + 1
        end
      end
    end
  end
  send(table.concat({ "A", VERSION, observed, baselines }, ";"), "WHISPER", target)
  self:ShareAll("WHISPER", target)
  if IS_DEV and snapshots and self.SendTimingSnapshots then self:SendTimingSnapshots(target) end
end

-- You're on a new layer (or just arrived): ask its channel for times and
-- share yours. Also asks one player on another layer, to pull theirs in.
function DW:Resync(why)
  if not (db and db.share) or not self:ChannelMembership() then return end
  local t = GetTime()
  if t - lastResync < RESYNC_GAP then return end
  lastResync = t
  wipe(lastHeard) -- nobody on this layer has heard what we shared before
  dbg("new layer (" .. (why or "?") .. "): asking for times and sharing ours")
  send(DW.QueryMsg())
  local names = relayTargets(1)
  if names[1] then send(DW.QueryMsg(), "WHISPER", names[1]) end
  C_Timer.After(math.random(4, 10), function()
    if db and db.share then DW:ShareAll() end
  end)
end

-- Which layer are we on? NPC GUIDs look like
-- Creature-0-<server>-<instance>-<zoneUID>-<npc>-<spawn>. On WoW Forever the
-- server part is the same on every layer; the zoneUID is what differs (it's
-- also different for each zone, so only compare within the zone you're in).
-- Read from any NPC that turns up: nameplates, mouseover, target. A new
-- zoneUID has to come from two different NPCs before it counts, so one NPC
-- across a zone border can't fake a layer change.
local layerZone, pendingUID, pendingGUID
-- Server start time. The last part of an NPC's ID ends in the time it
-- spawned (server time, in seconds, modulo 2^23 = about 97 days). Every NPC
-- placed when the server starts shares one spawn time, so the earliest
-- moment that many NPCs spawned together is when the server last started.
-- In 1.3.0 this is only logged (test builds keep each route's offset from it
-- to see whether boats start from fixed spots after a restart); it isn't yet
-- trusted to mark routes "learning".
local SPAWN_MOD = 8388608 -- 2^23
local BOOT_MIN, BOOT_GAP, BOOT_SAMPLES = 5, 30, 20
local spawnTimes, spawnSeen = {}, {}
local function checkBoot()
  if #spawnTimes < BOOT_SAMPLES then return end
  local t = {}
  for i, v in ipairs(spawnTimes) do t[i] = v end
  table.sort(t)
  for i = 1, #t - BOOT_MIN + 1 do
    if t[i + BOOT_MIN - 1] - t[i] <= BOOT_GAP then
      local boot = t[i]
      if not db.bootAt or boot > db.bootAt + 300 then
        local first = db.bootAt == nil
        db.bootAt = boot
        rlog({ k = "boot", at = r1(boot), first = first or nil })
        -- Logged only (1.3.0): a group of mobs that respawned together, or a
        -- new layer starting up, can look just like a server start, so this
        -- never marks routes "learning". Restarts come from shutdown warnings
        -- and your own rides (see NoteRestart).
        dbg("possible server start at " .. date("%H:%M", math.floor(boot)) .. " (logged only)")
      end
      return
    end
  end
end
local function noteSpawn(guid, spawn)
  if spawnSeen[guid] then return end
  local v = tonumber(spawn or "", 16)
  if not v then return end
  spawnSeen[guid] = true
  -- (a couple of minutes of slack ahead of our clock: an NPC that has only
  -- just spawned mustn't come out 97 days in the past if our clock lags)
  local now = math.floor(DW.Now()) + 120
  spawnTimes[#spawnTimes + 1] = now - ((now - v % SPAWN_MOD) % SPAWN_MOD)
  if #spawnTimes > 400 then table.remove(spawnTimes, 1) end
  if #spawnTimes >= BOOT_SAMPLES and #spawnTimes % 5 == 0 then checkBoot() end
end

local guidLogged = {}
local function noteGUID() end
DW.NoteGUID = noteGUID

local TEST_A, TEST_B = "DockWatch Test A", "DockWatch Test B"

-- "1.2.10" -> 1, 2, 10; nil for anything that isn't a plain version number
local function parseVer(v)
  if type(v) ~= "string" or #v > 20 then return end
  local a, b, c = v:match("^(%d+)%.(%d+)%.(%d+)$")
  if a then return tonumber(a), tonumber(b), tonumber(c) end
end

local function newerVer(v, than)
  local a1, b1, c1 = parseVer(v)
  local a2, b2, c2 = parseVer(than)
  if not (a1 and a2) then return false end
  if a1 ~= a2 then return a1 > a2 end
  if b1 ~= b2 then return b1 > b2 end
  return c1 > c2
end

-- Tell the player once per session when another DockWatch user is running a
-- newer version (and again only if an even newer one turns up).
local toldVersion
local function checkVersion(v)
  if type(v) ~= "string" then return end
  -- test builds ("x.y.z-dev") are never announced: players only hear about
  -- releases
  if v:find("%-dev$") then return end
  -- a release: newer than ours, or the release of the test build we run
  if not (newerVer(v, BASE_VER) or (IS_DEV and v == BASE_VER)) then return end
  if toldVersion and not newerVer(v, toldVersion) then return end
  toldVersion = v
  msg(L["A newer version of DockWatch (%s) is available. You have %s. Update it from CurseForge."]:format(v, VERSION))
end

-- checks for numbers that came in from other players
local num = {}
function num.finite(v) return type(v) == "number" and v == v and v > -math.huge and v < math.huge end
function num.coord(v) return num.finite(v) and v >= -20000 and v <= 20000 end
function num.inst(v) return num.finite(v) and v >= 0 and v < 100000 and v == math.floor(v) end

-- Share diagnostics (1.3.1): which DockWatch version sent the shared times
-- this copy repaired, rejected or accepted, kept in the saved data so an
-- uploaded copy shows it. Never shared, and never used to decide anything:
-- every check above and below runs the same whatever version sent a time.
-- The version is the one in the message (field 15), which is the copy that
-- sent it to us: a player passing on someone else's sighting sends it with
-- their own version. 1.3.0 and later fill field 14 only for the sender's
-- own ride, so those can say so; older versions aren't relied on for it.
-- Bounded: the last DIAG_MAX notable events (repaired, rejected, held
-- aside), none older than DIAG_KEEP, and per-version counts for at most
-- DIAG_VERS versions heard from within DIAG_KEEP.
do
  local DIAG_MAX, DIAG_KEEP, DIAG_VERS = 25, 7 * 86400, 10
  local diag = {}
  -- "1.2.3", "1.3.1-dev", or "legacy/unknown" for a message without one
  function diag.ver(v)
    if type(v) == "string" and v ~= "" and #v <= 20 and v:find("^[%w%.%-]+$") then return v end
    return "legacy/unknown"
  end
  -- how it reached us: the sender's own ride (only trusted from 1.3.0 on)
  -- or "sent" (their own ride or one they're passing on)
  function diag.how(ver, fac)
    local a, b = (ver or ""):match("^(%d+)%.(%d+)%.%d+")
    a, b = tonumber(a), tonumber(b)
    local v130 = a and (a > 1 or (a == 1 and b >= 3))
    if v130 and (fac == "Horde" or fac == "Alliance") then return "own ride" end
    return "sent"
  end
  local function diagStore()
    if not db then return end
    if type(db.shareDiag) ~= "table" then db.shareDiag = {} end
    local s = db.shareDiag
    if type(s.log) ~= "table" then s.log = {} end
    if type(s.ver) ~= "table" then s.ver = {} end
    return s
  end
  -- drop events and versions older than DIAG_KEEP, and keep both within bounds
  function diag.prune()
    local s = diagStore()
    if not s then return end
    local now = GetServerTime()
    local keep = {}
    for _, line in ipairs(s.log) do
      local t = type(line) == "string" and tonumber(line:match("^(%d+)"))
      if t and now - t <= DIAG_KEEP then keep[#keep + 1] = line end
    end
    while #keep > DIAG_MAX do table.remove(keep, 1) end
    s.log = keep
    local vers = {}
    for v, c in pairs(s.ver) do
      if type(c) ~= "table" or now - (c.t or 0) > DIAG_KEEP then
        s.ver[v] = nil
      else
        vers[#vers + 1] = { v = v, t = c.t }
      end
    end
    if #vers > DIAG_VERS then
      table.sort(vers, function(x, y) return x.t > y.t end)
      for n = DIAG_VERS + 1, #vers do s.ver[vers[n].v] = nil end
    end
  end
  -- count one shared time from version `ver`: kind is "ok" (accepted), "rep"
  -- (repaired) or "rej" (rejected)
  function diag.count(ver, kind)
    local s = diagStore()
    if not s then return end
    local c = s.ver[ver]
    local new = type(c) ~= "table"
    if new then
      c = {}
      s.ver[ver] = c
    end
    c[kind] = (c[kind] or 0) + 1
    c.t = GetServerTime()
    if new then diag.prune() end -- (a version not seen lately: keep to DIAG_VERS)
  end
  -- spots as "instance:x:y", the same form as dock ids
  function diag.spot(i, x, y)
    if not (i and x and y) then return "?" end
    return ("%d:%d:%d"):format(i, math.floor(x), math.floor(y))
  end
  -- one line for the log: "<server time> <what> v=<version> (<how>) by=<sender> <detail>"
  function diag.event(what, ver, how, sender, detail)
    local s = diagStore()
    if not s then return end
    local who = (tostring(sender or "?"):gsub("[;\r\n]", "")):sub(1, 40)
    local body = (("%s v=%s (%s) by=%s %s"):format(what, ver, how, who, detail or "")):sub(1, 160)
    -- the same event again (copies keep re-sharing their latest times): keep
    -- just the newest, so repeats can't push everything else out
    for n = #s.log, 1, -1 do
      local line = s.log[n]
      if type(line) == "string" and line:gsub("^%d+ ", "", 1) == body then table.remove(s.log, n) end
    end
    s.log[#s.log + 1] = GetServerTime() .. " " .. body
    while #s.log > DIAG_MAX do table.remove(s.log, 1) end
  end
  -- never let a diagnostics problem get in the way of the times themselves
  function diag.safe(fn, ...)
    local ok = pcall(fn, ...)
    return ok
  end
  DW.ShareDiag = diag
end

-- Reports for a route this client has never seen are kept out of SavedVariables
-- until two different clients corroborate it. This is deliberately session-only:
-- an untrusted report must not become persistent merely because the UI reloads.
DW.pendingUnknown = {}
DW.pendingRouteChanges = {}
DW.UNKNOWN_KEEP = 15 * 60
DW.UNKNOWN_MAX = 50

function DW:CopyInbound(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for k, v in pairs(value) do out[k] = self:CopyInbound(v) end
  return out
end

function DW:CorroboratedUnknown(fi, fx, fy, ti, tx, ty, t, dur, per, sender)
  local now, who = GetTime(), normName(sender)
  for n = #self.pendingUnknown, 1, -1 do
    if now - self.pendingUnknown[n].at > self.UNKNOWN_KEEP then table.remove(self.pendingUnknown, n) end
  end
  for n, p in ipairs(self.pendingUnknown) do
    -- Direction matters: two sightings of opposite legs are not evidence for
    -- the same departure. Position matching uses the same generous dock rule
    -- as live route matching so different places on a large deck still agree.
    if sameSpot(p.fi, p.fx, p.fy, fi, fx, fy) and sameSpot(p.ti, p.tx, p.ty, ti, tx, ty) then
      p.at = now
      if p.sender == who then return false end
      if math.abs(p.t - t) <= TOL and math.abs(p.dur - dur) <= TOL
         and not (p.per and per and math.abs(p.per - per) > TOL) then
        table.remove(self.pendingUnknown, n)
        return true
      end
      self.pendingUnknown[n] = { at = now, sender = who, fi = fi, fx = fx, fy = fy,
        ti = ti, tx = tx, ty = ty, t = t, dur = dur, per = per }
      return false
    end
  end
  self.pendingUnknown[#self.pendingUnknown + 1] = { at = now, sender = who, fi = fi, fx = fx, fy = fy,
    ti = ti, tx = tx, ty = ty, t = t, dur = dur, per = per }
  while #self.pendingUnknown > self.UNKNOWN_MAX do table.remove(self.pendingUnknown, 1) end
  return false
end

-- Store only the conflicting observation. A later packet is checked against
-- the current route, so a queued report cannot overwrite intervening rides.
DW.pendingCorrections = {}
DW.boatRideCandidates = {}
-- Use the existing estimator on three earlier conflicting departures and
-- require it to predict a fourth before changing the active interval.
-- Keep an off-phase ride proposal apart from ordinary legacy packets.
-- Both witnesses must be distinct and confirm different crossings.
function DW:PrepareBoatPeerCorrection(r, key, from, t, witness, evidence)
  if self:CircuitNoDep(r, from) then return false end
  local period = r.period or self:VerifiedTiming(r)
  local now = DW.Now()
  local restart = db.restartAt and db.restartAt <= now and db.restartAt or 0
  local cutoff = math.max(restart, r.resetAt or 0)
  if t < cutoff then return false end

  local function agrees(a, b, tolerance, interval)
    local laps = math.floor((a - b) / interval + 0.5)
    return math.abs(a - b - laps * interval) <= tolerance
  end
  local reference = self:ProtectedPhase(r, from)
  local info = self:DepartureInfo(r, from, now)
  local phase = ((info.approximate or info.source == "derived") and reference) or info.anchorAt or reference
  -- With only a built-in estimate, validate against the same interval it displays.
  local phasePeriod = (not reference and info.source == "built_in" and info.period) or period
  local match = phase and agrees(t, phase, TOL, phasePeriod)
  local confirmed = info.confirmedAt and info.confirmedAt >= restart
  if evidence ~= "R" then
    return match and (restart == 0 or confirmed)
  end
  if match and (restart == 0 or confirmed) then return true end

  local identity = witness and normName(witness)
  if not identity or identity == "" then return false end
  local byDock = self.boatRideCandidates[key] or {}
  self.boatRideCandidates[key] = byDock
  local vote = byDock[from]
  if vote and (vote.restart ~= restart or vote.reset ~= r.resetAt or now - vote.t > 2 * STALE) then
    vote = nil
    byDock[from] = nil
  end
  if vote and agrees(t, vote.t, 1, period) then
    if vote.witness == identity or math.abs(t - vote.t) < period / 2 then return false end
    local first, last = math.min(t, vote.t), math.max(t, vote.t)
    if r.own and r.own[from] and first <= r.own[from] then return false end
    self:ArchivePhase(r, "independently corroborated ride correction")
    r.deps[from] = t == first and {last} or {first}
    if r.own then r.own[from] = nil end
    r.anchor, r.held, r.unconfirmed = nil, nil, nil
    r.phaseGuard = r.phaseGuard or {}
    r.phaseGuard[from] = last
    r.peerRideAnchor = r.peerRideAnchor or {}
    r.peerRideAnchor[from] = last
    byDock[from] = nil
    return true
  end
  if not vote or t > vote.t then
    byDock[from] = {t = t, witness = identity, restart = restart, reset = r.resetAt}
  end
  return false
end

function DW:PreparePeerCorrection(r, key, from, t, witness, lane, evidence)
  local weight = evidence == "R" and 3 or evidence == "F" and 0 or 1
  local period = r.period
  local verified = DW:VerifiedTiming(r)
  if not verified or not period or DW:CircuitNoDep(r, from) then return true end
  local now = DW.Now()
  local restart = db.restartAt and db.restartAt <= now and db.restartAt or 0
  local epoch = math.max(restart, r.resetAt or 0)
  if t < epoch then return false end
  local tram = DW.TramEnds(r)
  local newest = 0
  for _, list in pairs(r.deps) do newest = math.max(newest, list[#list] or 0) end
  local current = newest > 0
  local reference = current and DW:ProtectedPhase(r, from)
  if current and not reference then
    local list = r.deps[from]
    if list and #list > 0 then
      reference = base(r, from, list)
    else
      local other = DW:Other(r, from)
      local samples = r.deps[other]
      if samples and #samples > 0 and r.dur[other] and r.wait and r.wait[from] then
        reference = base(r, other, samples) + r.dur[other] + r.wait[from]
      end
    end
  end
  local function cycles(a, b)
    local n = math.floor((a - b) / period + 0.5)
    if math.abs(a - b - n * period) <= TOL then return n end
  end
  if IS_DEV and r.tramTrack and not current and restart == 0 and not r.resetAt then
    local seed = self:ProtectedPhase(r, from)
    return weight > 0 and seed and cycles(t, seed) ~= nil
  end
  if newest >= restart and ownFresh(r, now) and reference and not cycles(t, reference) then
    if evidence ~= "R" or not witness or t <= newest or (tram and lane ~= 1 and lane ~= 2) then return false end
    local slots = self.pendingCorrections[key] or {}
    self.pendingCorrections[key] = slots
    local prior = slots[from]
    if prior and prior.rideOverride and prior.epoch == epoch and now - prior.t <= 2 * STALE then
      local laps = cycles(t, prior.t)
      if laps and laps >= 1 and witness ~= prior.witness
         and math.abs(t - prior.t - laps * period) <= 1
         and (not tram or lane == prior.lane) then
        self:ArchivePhase(r, "independently corroborated ride correction")
        r.deps, r.anchor, r.lane, r.held = {[from] = {prior.t}}, nil, nil, nil
        r.own, r.unconfirmed, r.resetAt, r.phaseGuard = nil, nil, prior.t, {[from] = t}
        return true
      end
      if t <= prior.t + TOL then return false end
      if laps and witness == prior.witness then return false end
    end
    slots[from] = {from = from, t = t, witness = witness, lane = lane, epoch = epoch,
                   weight = weight, rideOverride = true}
    return false
  end
  if current and (r.period ~= period or not reference or cycles(t, reference)) then
    if restart == 0 or newest >= restart then return true end
    if weight == 0 then return false end
    local directions = self.pendingCorrections[key] or {}
    self.pendingCorrections[key] = directions
    local prior = directions[from]
    if prior and prior.restartConfirmation and prior.epoch == epoch then
      local laps = cycles(t, prior.t)
      if laps and laps >= 1 and prior.witness ~= witness then return true end
      if t <= prior.t + TOL or prior.witness == witness then return false end
    end
    directions[from] = {t = t, from = from, witness = witness, epoch = epoch, restartConfirmation = true}
    return false
  end
  if weight == 0 then return false end
  if tram and lane ~= 1 and lane ~= 2 then return false end
  if current then
    if t <= newest then return false end
    local slots = DW.pendingCorrections[key] or {}
    DW.pendingCorrections[key] = slots
    local held = slots[from]
    local other = self:Other(r, from)
    local opposite = slots[other]
    if opposite and not tram and self.TwoWay(r) and not r.isCircuit
       and not r.noDep and not r.prevLeg and r.wait then
      local outTrip, backTrip = r.dur[from], r.dur[other]
      local outWait, backWait = r.wait[from], r.wait[other]
      if outTrip and backTrip and outWait and backWait
         and math.abs(outTrip + backTrip + outWait + backWait - verified) <= 1
         and opposite.witness ~= witness and now - opposite.t <= 2 * STALE then
        local translated = opposite.t + backTrip + outWait
        local laps = cycles(t, translated)
        if laps and laps ~= 0 then
          dbg("opposite dock supports the candidate phase for", self:Name(r, from))
        end
      end
    end
    local n = held and held.from == from and held.epoch == epoch
      and held.newest == newest and now - held.t <= 2 * STALE
      and cycles(t, held.t)
    if not (n and n >= 1 and witness ~= held.witness and weight + (held.weight or 1) >= 2
        and (not tram or lane == held.lane)) then
      if not held or held.epoch ~= epoch
          or now - held.t > 2 * STALE or (t > held.t and not n) then
        slots[from] = {
          from = from, t = t, witness = witness, lane = lane,
          epoch = epoch, newest = newest, weight = weight,
        }
      end
      return false
    end
    DW:ArchivePhase(r, "shared phase correction")
    r.deps = {[from] = {held.t}}
    r.resetAt = held.t
  else
    DW:ArchivePhase(r, "post-restart observation")
    r.deps = {}
  end
  r.anchor, r.lane, r.own, r.held, r.unconfirmed = nil, nil, nil, nil, nil
  r.phaseGuard = {[from] = t}
  return true
end

local function onAddonMessage(prefix, text, dist, sender)
  local diag, spot, diagSafe = DW.ShareDiag, DW.ShareDiag.spot, DW.ShareDiag.safe
  local earlyExit, savedBuiltin, knownDep = DW.EarlyExit, DW.SavedBuiltin, DW.KnownDep
  if prefix ~= PREFIX or not sender then return end
  local f = { strsplit(";", text) }
  -- you: your exact name, or your name with a realm after it ("Name-Realm").
  -- (A name that only starts with yours, like "Redcorn Johnson" for
  -- "Redcorn John", is someone else.)
  local own = echo.mine(text)
  if own then echo.from = sender end -- how our own name arrives here
  local isSelf = own or sender == echo.from or (myName ~= nil and (sender == myName
    or sender:sub(1, #myName + 1) == myName .. "-"))
  DW:RecordShareTransport(isSelf and "selfEcho" or "peer", dist, own and "matched" or nil)
  -- "T" = a /dw selftest message: only the player who sent it accepts it
  if f[1] == "T" then
    if not (isSelf and DW.selftest) then return end
    DW.selftest.received = true
    DW.selftest.receivedAt = GetTime()
  elseif isSelf then
    return
  end

  -- Turning sharing off is a complete inbound privacy boundary: version
  -- notices, peers, routes and schedules are not learned. The local self-test
  -- remains available while sharing is off.
  if not db.share and f[1] ~= "T" then return end
  if f[1]=="W" then
    if IS_DEV and DW.ReceiveSplitWhisper then DW:ReceiveSplitWhisper(f,sender,dist) end
    return
  end
  if f[1]=="C" then
    if IS_DEV and not DW.UpdatePublicDiscovery and dist=="WHISPER" and #f==4 then
      if f[2]=="1" then DW:ReceiveDevChannelMove(sender,f[3],tonumber(f[4]))
      elseif f[2]=="2" then DW:ConfirmDevPeerMove(sender,f[3],tonumber(f[4])) end
    end
    return
  end
  if IS_DEV and DW.NoteDevChannelPeer and dist=="WHISPER" and f[1]=="Q" and f[2]==VERSION and myFaction and f[3]==myFaction then
    DW:NoteDevChannelPeer(sender)
  end
  if IS_DEV and dist=="WHISPER" and f[1]=="A" and type(f[2])=="string"
    and (f[2]:match("^%d+%.%d+%.%d+$") or f[2]:match("^%d+%.%d+%.%d+%-dev$")) then
    DW:ClearWhisperTargetOffline(sender)
    if f[2]==VERSION and DW.NoteDevChannelPeer then DW:NoteDevChannelPeer(sender) end
    if DW.devQueriedCachedPeer==sender then DW.devCachedPeerConfirmed=true end
    DW:RecordDevBackupWhisper("replyAt",sender)
    if DW.RecordBetaEvent then DW:RecordBetaEvent("sharing","Whisper acknowledgement",f[2]) end
  end
  if dist == "WHISPER" and f[1] == "A" and DW.DiscoveryWhisperConfirmed then
    local version = f[2]
    if type(version) == "string" and (version:match("^%d+%.%d+%.%d+$")
        or version:match("^%d+%.%d+%.%d+%-dev$")) then
      DW:DiscoveryWhisperConfirmed()
      if not IS_DEV and DW.RecordBetaEvent then DW:RecordBetaEvent("sharing","Whisper acknowledgement",version) end
    end
  end
  if f[1] == "M" then
    if DW.ReceiveBoatMeasurement and (dist == "GUILD" or dist == "WHISPER"
        or dist == "PARTY" or dist == "RAID") then DW:ReceiveBoatMeasurement(f, sender) end
    return
  end
  if f[1] == "N" then DW:ReceiveRestartNotice(f, dist, sender) return end
  if f[1] == "D" then DW:DeliverySample("received", dist) end
  if DW.PeerTestPacket then DW:PeerTestPacket(sender, f[1] == "D" and f[15] or f[2], dist, false) end
  if f[1] == "S" then
    if IS_DEV and dist == "WHISPER" and DW.ReceiveTimingSnapshot then DW:ReceiveTimingSnapshot(sender, f) end
    return
  end
  if f[1] == "A" then
    if dist == "WHISPER" and type(f[2]) == "string"
      and (f[2]:match("^%d+%.%d+%.%d+$") or f[2]:match("^%d+%.%d+%.%d+%-dev$")) then
      notePeer(sender, f[2], dist)
      local reply = DW:SavedPeerReplyFrom(sender)
      if reply then reply.acknowledged = true end
      if DW.peerTest and sender == DW.peerTest.name then
        print("DockWatch peer reply:", sender, "version:", f[2], "recent observation directions:",
          tonumber(f[3]) or "invalid", "built-in baseline directions:", tonumber(f[4]) or "invalid")
      end
    end
    return
  end
  if f[1] == "Q" then checkVersion(f[2]) elseif f[1] == "D" then checkVersion(f[15]) end
  if f[1] == "Q" then
    if not db.share then return end
    if type(f[2]) == "string"
      and (f[2]:match("^%d+%.%d+%.%d+$") or f[2]:match("^%d+%.%d+%.%d+%-dev$")) then
      notePeer(sender, f[2], dist, f[3])
    end
    if dist == "WHISPER" or dist == "PARTY" or dist == "RAID" then
      -- answer the requesting peer directly: answer just them
      local t = GetTime()
      if not whisperReplyAt[sender] or t - whisperReplyAt[sender] > 600 then
        whisperReplyAt[sender] = t
        C_Timer.After(math.random(2, 6), function() DW:ReplyWhisperSchedule(sender, f[4] == "SNAP") end)
      end
    elseif dist == "GUILD" then
      if not DW.guildReplyPending then
        DW.guildReplyPending = true
        C_Timer.After(math.random(3, 12), function()
          DW.guildReplyPending = false
          DW:ShareAll("GUILD")
        end)
      end
    elseif not DW.replyPending then
      DW.replyPending = true
      C_Timer.After(math.random(3, 12), function()
        DW.replyPending = false
        DW:ShareAll()
      end)
    end
  elseif f[1] == "D" or f[1] == "T" then
    local isTest = f[1] == "T"
    -- who sent it, for the share diagnostics and debug lines (see diag):
    -- never used to decide anything below
    local ver, how = diag.ver(f[15]), diag.how(f[15], f[14])
    local fi, fx, fy = tonumber(f[2]), tonumber(f[3]), tonumber(f[4])
    local ti, tx, ty = tonumber(f[5]), tonumber(f[6]), tonumber(f[7])
    local t, dur, per = tonumber(f[8]), tonumber(f[9]), tonumber(f[10])
    local fromName, toName = f[11] or "", f[12] or ""
    -- Relays preserve the observer; changing relay is not a new witness.
    local witness = sender
    if f[18] == "G1" and type(f[19]) == "string" and #f[19] > 0 and #f[19] <= 60 then witness = f[19] end
    local now = DW.Now()
    local reportRoute, reportObservation
    -- a shared time that isn't used: counted and logged (not /dw selftest's
    -- own message), and said in debug mode, with the version that sent it
    local function rejected(why, saySo)
      if isTest then return end
      DW:RecordShareTransport("rejected", dist)
      if DW.RecordBetaEvent then DW:RecordBetaEvent("sharing","Schedule rejected",why) end
      if DW.RecordScheduleDecision then
        DW:RecordScheduleDecision(why, dist, reportRoute or (fi and ti and ("%d > %d"):format(fi, ti)) or "unknown route",
          reportObservation, witness)
      end
      local detail = spot(fi, fx, fy) .. ">" .. spot(ti, tx, ty)
        .. (num.finite(dur) and (" trip " .. fmt(dur)) or "")
      diagSafe(diag.count, ver, "rej")
      diagSafe(diag.event, "rejected:" .. why, ver, how, sender, detail)
      if saySo ~= false then
        dbg(("ignored a time from %s (v%s, %s) for %s: %s"):format(sender or "?", ver, how, detail, why))
      end
    end
    if not (fi and fx and fy and ti and tx and ty and t and dur) then return rejected("malformed") end
    -- real numbers in a sane range only ("1e999", "nan" and the like, or a
    -- dock somewhere no map reaches, are a broken or made-up message)
    if not (num.inst(fi) and num.inst(ti) and num.coord(fx) and num.coord(fy) and num.coord(tx)
            and num.coord(ty) and num.finite(t) and num.finite(dur) and (per == nil or num.finite(per))) then
      fi, fx, fy, ti, tx, ty = nil, nil, nil, nil, nil, nil -- (not printed: may be junk)
      return rejected("malformed")
    end
    if #fromName > 60 or #toName > 60 then return rejected("malformed") end
    if t > now + 30 or t < now - 3 * 86400 then return rejected("time out of range") end
    if dur < MIN_TRIP or dur > 1200 then return rejected("trip out of range") end

    -- the tram never leaves its tunnel (older versions could share such routes)
    if (MULTI[fi] or MULTI[ti]) and fi ~= ti then return rejected("left the tram tunnel") end
    if MULTI[fi] and not DW.TramEnds({ a = "from", b = "to", docks = {
        from = { i = fi, x = fx, y = fy }, to = { i = ti, x = tx, y = ty } } }) then
      return rejected("tram report does not join opposite platforms")
    end
    if DW:IsTransitEndpointPair({ i = fi, x = fx, y = fy }, { i = ti, x = tx, y = ty }) then
      return rejected("endpoint on a known transport approach")
    end
    -- one end out at sea, where a boat leaves the loading screen (see midSea)
    if midSea(fi, fx, fy) or midSea(ti, tx, ty) then return rejected("one end out at sea") end
    -- a teleport out on arrival, or a trip far off the real one (see above)
    if teleportRoute(fi, fx, fy, ti, tx, ty, dur) then return rejected("ended away from the dock (teleport)") end
    -- Current clients can disagree with the shipped trip duration by well over
    -- eight seconds when a continent load finishes late.  Their departure
    -- timestamp is still useful and may be the very report that reveals a
    -- realm restart; rejecting it leaves alerts one full dock wait out of
    -- phase.  1.4.1 and later share this compatible protocol; keep the
    -- stricter guard for older senders and saved-data cleanup.
    local tripTolerance = 20 -- same loading-screen bound for every sender; phase is checked separately
    local off, knownTrip = tripOff(fi, fx, fy, ti, tx, ty, dur, tripTolerance)
    if off then
      if db.debug then
        local nm = { docks = {} } -- (names in your language, from your saved routes)
        dbg(("ignored a time from %s (v%s, %s) for %s to %s (its trip time %s is far off the known %s)"):format(
          sender or "?", ver, how, DW:Name(nm, DW:DockId(fi, fx, fy)), DW:Name(nm, DW:DockId(ti, tx, ty)),
          fmt(dur), fmt(knownTrip)))
      end
      return rejected("trip far off the known one", false)
    end
    local from, to = findRoute(fi, fx, fy, ti, tx, ty)
    local knownRoute = from ~= nil
    -- Tram reports do not cross loading screens. Boat compatibility's wider
    -- trip tolerance must not admit incomplete/extended tram rides.
    local tram = knownRoute and DW:GetRoute(from, to)
    local tramA = tram and DW.TramEnds(tram)
    if tramA then
      local track = DW:TramTrack(tram, tonumber(f[13]))
      local trip = DW:TramTimingBase(track or tram)[from == tramA and "ab" or "ba"]
      if math.abs(dur - trip) > TOL then return rejected("tram trip far off verified journey") end
    end
    if not from then
      local verdict = earlyExit(fi, fx, fy, ti, tx, ty, dur)
      if verdict then return rejected("partial ride without checkpoint validation") end
      -- The carried-motion detector also sees elevators and other moving
      -- platforms. They are short, remain in one world instance, and are not
      -- routes DockWatch already knows. Apply the same rule to peer reports so
      -- another client cannot repopulate the map with local platform movement.
      -- `dist` in this handler is the CHAT_MSG_ADDON distribution string, so
      -- calculate this one directly instead of shadowing the geometry helper.
      local dx, dy = fx - tx, fy - ty
      if fi == ti and not MULTI[fi] and math.sqrt(dx * dx + dy * dy) < DW.MIN_NEW_ROUTE_DIST then
        return rejected("short local platform movement")
      end
      from, to = DW:DockId(fi, fx, fy), DW:DockId(ti, tx, ty)
    end
    if from == to then return rejected("both ends the same dock") end
    -- A previously unknown route cannot be displayed safely without names in
    -- this client's language. Old protocol messages (and foreign-language
    -- messages) otherwise create permanent "? to ?" map entries. Known and
    -- built-in routes were matched above and still accept those reports.
    local sameLang = f[17] ~= nil and f[17] == MY_LOC
    if not knownRoute and (not sameLang or fromName == "" or toName == "") then
      return rejected("unnamed unknown route")
    end
    local existing, key = DW:GetRoute(from, to)
    reportRoute = (existing and (DW:Name(existing, from) .. " > " .. DW:Name(existing, to)) or (from .. " > " .. to))
    if fi == 369 then reportRoute = reportRoute .. " | track " .. tostring(tonumber(f[13]) or "unknown") end
    reportObservation = ("%s | %s | %.3f"):format(key, from, t)
    local tramParent = existing and DW.TramEnds(existing) and existing
    if IS_DEV and tramParent and f[24] and f[24]:sub(1,4) == "TRX:" then
      local x = DW:TramWireTrackX(tramParent, from, tonumber(f[13]))
      if not x or tonumber(f[24]:sub(5)) ~= x then return rejected("tram track coordinate mismatch") end
    end
    if tramParent then
      local rail = tonumber(f[13])
      existing = DW:TramTrack(tramParent,rail)
      if not existing then return rejected("tram report missing physical track") end
      key = key .. ":" .. rail
      reportObservation = ("%s | %s | %.3f"):format(key, from, t)
    end
    if not knownRoute and not isTest and not DW:CorroboratedUnknown(fi, fx, fy, ti, tx, ty, t, dur, per, sender) then
      return rejected("unknown route awaiting corroboration")
    end
    -- Work against a detached copy. Until AddDeparture accepts the report,
    -- neither SavedVariables nor live topology can observe any of its fields.
    local _, routeA, routeB = routeKey(from, to)
    local staged = not (existing and DW:VerifiedTiming(existing)) and DW.pendingRouteChanges[key]
    local r = staged and DW:CopyInbound(staged) or (existing and DW:CopyInbound(existing)
      or { a = routeA, b = routeB, deps = {}, dur = {}, docks = {}, paths = {} })
    -- only fill in what we don't know; never overwrite our own names/positions
    if not r.docks[from] then r.docks[from] = { i = fi, x = fx, y = fy } end
    if not r.docks[to] then r.docks[to] = { i = ti, x = tx, y = ty } end
    -- Names only from players in your game language (they say which, from
    -- 1.3.0), and never over your own: another language's name for a dock
    -- is never shown, even one written in your alphabet ("Nebelrand").
    local function setName(d, n)
      if sameLang and n ~= "" and ((d.name or "") == "" or d.loc ~= MY_LOC) then d.name, d.loc = n, MY_LOC end
    end
    setName(r.docks[from], fromName)
    setName(r.docks[to], toName)
    if not r.dur[from] then r.dur[from] = dur end
    if per and per >= MIN_P and per <= MAX_P and not r.period then r.period = per end
    local wasKnown = knownDep(r, from, t)
    local lane = tonumber(f[13])
    local prior = DW.pendingCorrections[key] and DW.pendingCorrections[key][from]
    local boat = DW.boatRideCandidates[key] and DW.boatRideCandidates[key][from]
    local held = r.held and r.held.from == from and r.held
    if not isTest and not wasKnown then
      local allowed
      if DW:Builtin(r) then
        allowed = DW:PrepareBoatPeerCorrection(r, key, from, t, witness, f[21])
      else
        allowed = DW:PreparePeerCorrection(r, key, from, t, witness, lane, f[21])
      end
      if not allowed then
        return rejected("timing correction awaiting corroboration")
      end
    end
    if DW:AddDeparture(r, from, t, true, witness) then
      if not isTest and f[21] == "R" and DW:VerifiedTiming(r) then
        r.peerRideAnchor = r.peerRideAnchor or {}
        if not r.peerRideAnchor[from] or t > r.peerRideAnchor[from] then r.peerRideAnchor[from] = t end
      end
      if DW.pendingCorrections[key] then DW.pendingCorrections[key][from] = nil end
      if not isTest then
          notePeer(sender, f[15], dist, f[14])
          DW:RecordShareTransport("accepted", dist, t, sender)
          if DW.RecordScheduleDecision then
            DW:RecordScheduleDecision("accepted", dist, reportRoute, reportObservation, witness)
            for _, stamp in ipairs(r.deps[from] or {}) do
              if stamp ~= t and ((prior and stamp == prior.t) or (boat and stamp == boat.t) or (held and stamp == held.t)) then
                DW:RecordScheduleDecision("accepted", dist, reportRoute, ("%s | %s | %.3f"):format(key, from, stamp), witness)
              end
            end
          end
          if dist=="WHISPER" then
            if IS_DEV then
              DW:RecordDevBackupWhisper("acceptedAt",sender)
              if DW.RecordBackupScheduleAcceptance then DW:RecordBackupScheduleAcceptance() end
            end
          end
          if DW.PeerTestPacket then DW:PeerTestPacket(sender, f[15], dist, true) end end
      DW.pendingRouteChanges[key] = nil
      if tramParent then tramParent.railSchedules[r.tramTrack]=r
      else db.routes[key]=r end
      lastHeard[key .. from] = now
      DW:ApplyCircuits()
      if not tramParent then learnNextStop(r, key, to, f[16]) end
      if not isTest then diagSafe(diag.count, ver, "ok") end
      DW:CountFaction(r, f[14])
      if isTest then
        DW.selftest.parsed = r.docks[from].name == TEST_A and r.docks[to].name == TEST_B
        return
      end
      dbg("got", DW:Name(r, from), "->", DW:Name(r, to), "from", sender, "(v" .. ver .. ")",
        dist ~= "CHANNEL" and ("(" .. tostring(dist):lower() .. ")") or "")
      -- came from another layer (whisper) or the guild: pass it on to
      -- everyone on our layer
      if DW.RememberGossip then DW:RememberGossip(r, from, text, sender) end
      if DW.GossipObservation then DW:GossipObservation(text, sender) end
      if dist == "WHISPER" or dist == "GUILD" then DW:Broadcast(r, from) end
      DW:RefreshMap()
    elseif not isTest and wasKnown then
      notePeer(sender, f[15], dist, f[14])
      DW:RecordShareTransport("duplicate", dist)
    elseif not isTest then
      DW:RecordShareTransport("rejected", dist)
      -- the existing schedule checks didn't use it: held aside, from
      -- before a restart, or a direction a circuit boat never goes
      local held = r.held and r.held.t == t
      if DW.RecordScheduleDecision then
        DW:RecordScheduleDecision(held and "held aside" or "not used (schedule checks)", dist, reportRoute, reportObservation, witness)
      end
      diagSafe(diag.count, ver, "rej")
      diagSafe(diag.event, held and "held aside" or "not used (schedule checks)", ver, how, sender,
        spot(fi, fx, fy) .. ">" .. spot(ti, tx, ty) .. " trip " .. fmt(dur))
      -- Preserve schedule corroboration only in memory. A second independent
      -- report can accept it, but a reload cannot turn rejected data into
      -- persistent route state.
      if held then DW.pendingRouteChanges[key] = r else DW.pendingRouteChanges[key] = nil end
    end
  end
end


-- The client can disagree across channel APIs: GetChannelList's disabled
-- flag may stay true while the Channels UI reports this exact channel active.
function DW:IsSharingChannelName(name, channel)
  if secret(name) or secret(channel) then return false end
  if channel == nil then channel = CHANNEL end
  return type(channel) == "string" and channel ~= "" and type(name) == "string" and name:lower() == channel:lower()
end

function DW:ReadChannelList()
  if not GetChannelList then return {} end
  local result = {pcall(GetChannelList)}
  if not result[1] then return end
  table.remove(result, 1)
  return result
end

-- Keep unreadable snapshots distinct from an observed absence.
function DW:ChannelSnapshot(channel)
  local snap = {slot=0}
  if secret(channel) or not GetChannelName then snap.unknown=true; return snap end
  local ok, resolvedSlot, resolved, instance, community = pcall(GetChannelName, channel or CHANNEL)
  if not ok or secret(resolvedSlot) or secret(resolved) or type(resolvedSlot) ~= "number" then
    snap.unknown=true
    return snap
  end
  snap.resolved, snap.resolvedSlot, snap.instance, snap.community = resolved, resolvedSlot, instance, community
  local list = self:ReadChannelList()
  if not list then snap.unknown=true; return snap end
  for i = 1, #list, 3 do
    local slot, name, disabled = list[i], list[i + 1], list[i + 2]
    if secret(name) then snap.unknown=true end
    if self:IsSharingChannelName(name, channel) then
      if secret(slot) or secret(disabled) or type(slot) ~= "number" or type(disabled) ~= "boolean" then
        snap.unknown=true
      else
        snap.listSlot, snap.listName, snap.disabled = slot, name, disabled
        if slot > 0 then snap.slot=slot end
      end
    end
  end
  if GetNumDisplayChannels and GetChannelDisplayInfo then
    local available, total = pcall(GetNumDisplayChannels)
    if not available or secret(total) or type(total) ~= "number" or total < 0 or total > 100 then
      snap.unknown=true
      return snap
    end
    for i = 1, total do
      local good, name, header, _, slot, count, active, category, kind = pcall(GetChannelDisplayInfo, i)
      if not good or secret(header) or secret(name) then snap.unknown=true
      elseif not header and self:IsSharingChannelName(name, channel) then
        if secret(slot) or secret(active) or type(slot) ~= "number" or type(active) ~= "boolean"
          or (snap.listSlot and snap.listSlot > 0 and slot > 0 and slot ~= snap.listSlot) then
          snap.unknown=true
        else
          snap.displaySlot, snap.displayName, snap.active, snap.population = slot, name, active, count
          if slot > 0 then snap.slot=slot end
          if active and slot <= 0 then snap.unknown=true end
          snap.category, snap.kind = category, kind
        end
      end
    end
    if snap.slot > 0 and not snap.displayName and snap.disabled ~= true then snap.unknown=true end
  elseif snap.slot == 0 and not GetChannelList and self:IsSharingChannelName(resolved, channel) then
    snap.slot=resolvedSlot
  end
  if snap.slot == 0 and resolvedSlot > 0 and snap.active ~= false and snap.disabled ~= true then snap.unknown=true end
  return snap
end

function DW:ChannelMembership(channel)
  local snap = self:ChannelSnapshot(channel)
  if snap.unknown then return nil, 0, "membership unavailable" end
  if snap.slot == 0 then
    return false, 0, (snap.listName or snap.displayName) and "listed without an active slot" or "absent", snap.disabled
  end
  if snap.active == true then
    return true, snap.slot, snap.disabled == true and "display active; list flag disagrees" or "display active"
  elseif snap.active == false then
    return false, snap.slot, "display inactive", snap.disabled
  elseif snap.disabled == true then
    return false, snap.slot, "disabled"
  end
  return true, snap.slot, snap.listName and "active" or "name resolved"
end

function DW:PrintChannelSnapshot()
  local s = self:ChannelSnapshot()
  msg("channel identity: requested=" .. CHANNEL .. "; resolved=" .. tostring(s.resolved)
    .. "; list name=" .. tostring(s.listName) .. "; instance=" .. tostring(s.instance))
  msg("channel flags: disabled=" .. tostring(s.disabled) .. "; display active=" .. tostring(s.active)
    .. "; category=" .. tostring(s.category) .. "; type=" .. tostring(s.kind)
    .. "; population=" .. tostring(s.population) .. "; community=" .. tostring(s.community))
end

function DW:ReportedChannelSlot()
  local ok, slot = pcall(GetChannelName, CHANNEL)
  return ok and not secret(slot) and type(slot) == "number" and slot or 0
end

-- Trace only DockWatch's own channel operations. Server notices do not carry
-- a request ID, so nearby asynchronous calls are candidates, not proven causes.
function DW:ChannelCall(label, fn, ...)
  local mutation = fn == JoinTemporaryChannel or fn == JoinPermanentChannel or fn == LeaveChannelByName
    or fn == LeaveChannelByLocalID or (C_ChatInfo and fn == C_ChatInfo.SwapChatChannelsByChannelIndex)
  if mutation then
    if self.rosterRequest and self.rosterRequest.active then return false, "waiting for a roster read to finish" end
    self.channelMutationAt = GetTime()
  end
  local d = self.channelJoinDiag
  if not d then
    d = { started = GetTime(), result = "no join attempt recorded", notices = {} }
    self.channelJoinDiag = d
  end
  d.operations = d.operations or {}
  local op = { label = label, at = GetTime(), slot = self:ReportedChannelSlot() }
  d.operations[#d.operations + 1] = op
  if #d.operations > 24 then table.remove(d.operations, 1) end
  local previous = self.channelActiveOperation
  self.channelActiveOperation = op
  local action = self.BeginReportAction and self:BeginReportAction(label)
  local ok, result, second = pcall(fn, ...)
  if action then self:FinishReportAction(action, ok, result) end
  self.channelActiveOperation = previous
  op.ok, op.result = ok, type(result) == "string" and result:sub(1, 400) or result
  if self.RecordBetaEvent and label~="hide channel in chat frames" then
    self:RecordBetaEvent("sharing",label,ok and "API call returned" or "Lua error")
  end
  return ok, result, second
end

local function hideChannel()
  if DW.channelObservationOnly or not (db and db.share) then return end
  local names = {}
  for _, name in ipairs(DW.DiscoveryRosterNames and DW:DiscoveryRosterNames() or {CHANNEL}) do
    if DW:ChannelMembership(name) then names[name:lower()] = true end
  end
  if not next(names) then return end
  for i = 1, (NUM_CHAT_WINDOWS or 10) do
    local cf = _G["ChatFrame" .. i]
    if cf then
      local rm = ChatFrame_RemoveChannel or (ChatFrameUtil and ChatFrameUtil.RemoveChannel) or cf.RemoveChannel
      if rm then
        local listed = GetChatWindowChannels and {pcall(GetChatWindowChannels, i)} or {}
        if not listed[1] then listed = cf.channelList or {} end
        local removals = {}
        for _, channel in pairs(listed) do
          if not secret(channel) and type(channel)=="string" and names[channel:lower()] then
            removals[channel:lower()] = channel
          end
        end
        for _, channel in pairs(removals) do DW:ChannelCall("hide channel in chat frames", rm, cf, channel) end
      end
    end
  end
end

function DW:ScheduleChannelHide()
  if self.channelHidePending or self.channelObservationOnly then return end
  self.channelHidePending = true
  C_Timer.After(0.5,function()
    self.channelHidePending = nil
    hideChannel()
  end)
end

-- Session-only join evidence. Record only notices naming our channel; unrelated
-- channel errors must never be presented as the cause of our failed join.
function DW:RecordChannelNotice(notice, channel, fullName, noticeSlot)
  if secret(notice) or type(notice) ~= "string" then return end
  self:RecordChannelReorderNotice(notice, channel, fullName, noticeSlot)
  if IS_DEV and not self.UpdatePublicDiscovery then self:DevBridgeNotice(notice, channel, fullName) end
  local function ours(value)
    if secret(value) or type(value) ~= "string" then return false end
    value = value:gsub("^%d+%.%s*", "")
    return self:IsSharingChannelName(value)
  end
  if not (ours(channel) or ours(fullName)) or type(notice) ~= "string" then return end
  local d = self.channelJoinDiag
  if not d then return end
  d.notices = d.notices or {}
  local now, nearby = GetTime(), {}
  local active = self.channelActiveOperation
  if active then
    nearby[1] = "during " .. active.label
  else
    for _, op in ipairs(d.operations or {}) do
      if now - op.at <= 3 then
        nearby[#nearby + 1] = op.label .. " " .. string.format("%.3f", now - op.at) .. "s earlier"
      end
    end
  end
  d.notices[#d.notices + 1] = { code = notice:sub(1, 80), after = now - d.started,
    slot = self:ReportedChannelSlot(),
    context = #nearby > 0 and table.concat(nearby, "; ") or "no DockWatch channel call within 3s" }
  if #d.notices > 12 then table.remove(d.notices, 1) end
  if notice == "NOT_ALLOWED_IN_CHANNEL" then
    if not IS_DEV then self.joinAttempt = nil end
    d.result = "server rejected channel operation: NOT_ALLOWED_IN_CHANNEL"
    d.finished = now
  end
  if IS_DEV and not self.UpdatePublicDiscovery then
    if self.RecordBetaEvent then self:RecordBetaEvent("sharing","Channel notice",notice) end
    if self.joinAttempt and not self:ChannelMembership() then self:DevChannelRefused(notice,self.joinAttempt) end
  end
end

function DW:PrintChannelDiagnostics()
  local state, slot = self:GetSharingStatus()
  local list = { GetChannelList() }
  local limit = Constants and Constants.ChatFrameConstants and Constants.ChatFrameConstants.MaxChatChannels
    or MAX_WOW_CHAT_CHANNELS
  msg("sharing channel: " .. state .. (slot and ("; slot " .. slot) or "")
    .. "; joined channels: " .. math.floor(#list / 3) .. "; client limit: " .. tostring(limit or "unknown"))
  self:PrintChannelSnapshot()
  msg("channel observation mode: " .. (self.channelObservationOnly and "on (no automatic reordering, hiding or roster selection)" or "off"))
  if GetRealmName then msg("realm: " .. tostring(GetRealmName()) .. "; normalized: " .. tostring(GetNormalizedRealmName and GetNormalizedRealmName() or "unknown")) end
  if GetBuildInfo then
    local version, build = GetBuildInfo()
    msg("client version: " .. tostring(version) .. "; build: " .. tostring(build))
  end
  msg("join attempts this session: " .. tostring(self.channelJoinCount or 0))
  if state == "confirming" and self.channelCandidateSince then
    msg("membership validation: " .. math.floor(GetTime() - self.channelCandidateSince) .. "/30s; connection alert withheld until stable")
  end
  if self.lastChannelJoinAt then
    local age = math.max(0, GetTime() - self.lastChannelJoinAt)
    local stamp = self.lastChannelJoinServerTime and date and date("%H:%M:%S", self.lastChannelJoinServerTime) or "unknown"
    msg("last attempt started: " .. stamp .. "; " .. math.floor(age) .. "s ago")
    if not db.share then
      msg("automatic retry: off (sharing disabled)")
    elseif state == "joined" then
      msg("automatic retry: not needed (connected)")
    elseif self.channelRejoinPending then
      msg("automatic retry: waiting for explicit rejoin operation")
    else
      msg("automatic retry: eligible in " .. math.ceil(math.max(0, 60 - age)) .. "s; checked every 15s; one join attempt at a time")
    end
  end
  local _, _, membershipDetail = self:ChannelMembership()
  if membershipDetail == "display active; list flag disagrees" then
    msg("Client flags disagree: Channels UI reports active; list disabled flag does not prove a failed join.")
  end
  local d = self.channelJoinDiag
  if not d then msg("No join attempt recorded this session.") return end
  if d.joinStarted then
    msg("last join: " .. d.result .. "; attempt duration: " .. math.floor((d.finished or GetTime()) - d.joinStarted) .. "s")
  else
    msg("No join API call recorded; diagnostic state: " .. d.result)
  end
  if d.callError then msg("join API error: " .. d.callError) end
  if d.apiReturn ~= nil then msg("join API return (not confirmation): " .. tostring(d.apiReturn)) end
  for _, entry in ipairs(d.notices or {}) do
    msg("channel notice +" .. string.format("%.3f", entry.after) .. "s: " .. entry.code
      .. "; membership slot at notice: " .. tostring(entry.slot or "unknown"))
    if entry.context then msg("notice context: " .. entry.context) end
  end
  if not d.notices or #d.notices == 0 then msg("No channel-specific server notice received; no rejection reason available.") end
  for _, op in ipairs(d.operations or {}) do
    msg("channel call +" .. string.format("%.3f", op.at - d.started) .. "s: " .. op.label
      .. "; slot before: " .. op.slot .. "; Lua call: " .. (op.ok and "ok" or "error")
      .. "; return: " .. tostring(op.result))
  end
  if d.operations and #d.operations > 0 then
    msg("Nearby calls are timing evidence; asynchronous server notices have no request ID.")
  end
end

function DW:PrintChannelHistory()
  local history = self.channelJoinHistory or {}
  msg("previous channel attempts retained: " .. #history .. "; current attempt is shown by /dw channel")
  for _, d in ipairs(history) do
    local stamp = d.serverStartedAt and date and date("%H:%M:%S", d.serverStartedAt) or "unknown"
    msg("attempt " .. tostring(d.number or "?") .. " at " .. stamp .. ": " .. tostring(d.result))
    for n = math.max(1, #(d.notices or {}) - 3), #(d.notices or {}) do
      local e = d.notices[n]
      msg("  +" .. string.format("%.3f", e.after) .. "s " .. e.code .. "; slot " .. tostring(e.slot) .. "; " .. tostring(e.context))
    end
  end
end

function DW:ChannelJoined(active)
  if self.channelRejoinPending then return false end
  if active == nil then active = self:ChannelMembership() end
  if active == nil then return false end
  if not (db and db.share) or not active then
    self.channelCandidateSince = nil
    if self.channelReady and self.channelJoinDiag then self.channelJoinDiag.result = "membership lost after confirmation" end
    self.channelReady, self.channelReadyAt = nil, nil
    return false
  end
  if not self.channelReady then
    self.channelCandidateSince = self.channelCandidateSince or GetTime()
    -- One transient active snapshot is insufficient. Observe for 30 seconds
    -- before announcing success or changing channel presentation.
    if GetTime() - self.channelCandidateSince < (IS_DEV and 3 or 30) then
      if not self.channelConfirmPending then
        self.channelConfirmPending = true
        C_Timer.After(1, function()
          DW.channelConfirmPending = nil
          DW:ChannelJoined()
        end)
      end
      return false
    end
  end
  -- Reordering is cosmetic and must not prevent a joined channel from
  -- asking peers for fresh schedules.
  DW:NormalizeChannelOrder()
  if self.channelJoinDiag and self.channelJoinDiag.joinStarted then
    if self.channelJoinDiag.result ~= "joined" then self.channelJoinDiag.finished = GetTime() end
    self.channelJoinDiag.result = "joined"
  end
  local wasReady = DW.channelReady
  DW.joinAttempt = nil
  if not wasReady then
    if not self.UpdatePublicDiscovery then self:ScheduleChannelHide() end
    send(DW.QueryMsg())
    lastResync = GetTime()
    DW.channelReady = true
    DW.channelReadyAt = DW.channelReadyAt or GetTime()
    if IS_DEV and not DW.UpdatePublicDiscovery then
      DW:DevConfirmChannelMove()
      if DW.StartDevBackupWatch then DW:StartDevBackupWatch() end
    end
    if db.channelConnectionMessages then
      msg(L["Connected to the %s sharing channel."]:format(CHANNEL))
    end
    if DW.StartPeerDiscovery then DW:StartPeerDiscovery() end
  end
  return true, wasReady and true or false
end

-- Keep built-in zone channels ahead of DockWatch. A Lua call returning
-- normally only confirms that a swap was requested, not that it happened.
local channelOrder = {
  attempts = {}, refusals = 0, limit = 4, spacing = 6, confirmAfter = 3,
  refusalCodes = {
    INVALID_NAME = true, NOT_ALLOWED_IN_CHANNEL = true, NOT_MEMBER = true,
    NOT_IN_CHANNEL = true, BANNED = true, BANNED_NOTICE = true,
    WRONG_PASSWORD = true, TOO_MANY_CHANNELS = true,
    NOT_MODERATOR = true, NOT_OWNER = true, THROTTLED = true,
  },
}

function DW:RecordChannelReorderNotice(notice, channel, fullName, slot)
  local attempt = channelOrder.pending
  if not attempt or attempt.refusal or GetTime() - attempt.at > channelOrder.confirmAfter
      or secret(notice) or not channelOrder.refusalCodes[notice] then return end
  local function clean(name)
    if not secret(name) and type(name) == "string" and name ~= "" then
      return name:gsub("^%d+%.%s*", ""):lower()
    end
  end
  local function matches(name)
    return name and (name == attempt.channel:lower() or name == attempt.target:lower()
      or name == attempt.targetFull:lower())
  end
  local base, full = clean(channel), clean(fullName)
  if base or full then
    if not (matches(base) or matches(full)) then return end
  elseif not secret(slot) and type(slot) == "number" and slot > 0
      and slot ~= attempt.from and slot ~= attempt.to then return end
  -- A nameless refusal has no request ID. Treat it as a safety stop without
  -- claiming the server identified this particular swap.
  attempt.refusal = notice
  attempt.result = (base or full) and "refused: " .. notice or "nearby unnamed refusal: " .. notice
  channelOrder.refusals = channelOrder.refusals + 1
  channelOrder.stopped = attempt.result
end

function DW:ChannelOrderReport()
  return channelOrder.attempts, channelOrder.limit, channelOrder.refusals, channelOrder.stopped
end

function DW:NormalizeChannelOrder()
  if not (db and db.share) or (IS_DEV and not self.UpdatePublicDiscovery) or self.channelObservationOnly then return end
  if channelOrder.stopped or #channelOrder.attempts >= channelOrder.limit then return end
  local now = GetTime()
  local last = channelOrder.attempts[#channelOrder.attempts]
  if last and now - last.at < channelOrder.spacing then return end
  if self.channelLoading or self.channelReordering or self.channelRejoinPending
      or (self.rosterRequest and self.rosterRequest.active)
      or (self.PublicRosterMutationPending and self:PublicRosterMutationPending())
      or (ChannelFrame and ChannelFrame.IsShown and ChannelFrame:IsShown())
      or (ChatUserList and ChatUserList.IsShown and ChatUserList:IsShown())
      or not self:ChannelJoinSettled(now) then return end
  local swap = C_ChatInfo and C_ChatInfo.SwapChatChannelsByChannelIndex
  local channelInfo = C_ChatInfo and C_ChatInfo.GetChannelInfoFromIdentifier
  if not (swap and channelInfo and GetChannelList) then return end

  local channel, from
  for _, name in ipairs(self.DiscoveryRosterNames and self:DiscoveryRosterNames() or {CHANNEL}) do
    local active, slot = self:ChannelMembership(name)
    if active and (not from or slot < from) then channel, from = name, slot end
  end
  if not from then return end
  local list, to, target, targetFull = self:ReadChannelList()
  if not list then return end
  for i = 1, #list, 3 do
    local slot, name = list[i], list[i + 1]
    if not secret(slot) and type(slot) == "number" and slot > from and (not to or slot < to)
        and not secret(name) and type(name) == "string" then
      local _, full = GetChannelName(name)
      local info = not secret(full) and type(full) == "string" and channelInfo(full)
      local zone = info and info.zoneChannelID
      if not secret(zone) and type(zone) == "number" and zone > 0 then
        to, target, targetFull = slot, name, full
      end
    end
  end
  if not to then return end

  local attempt = { at = now, channel = channel, from = from, to = to,
    target = target, targetFull = targetFull, result = "awaiting slot confirmation" }
  channelOrder.attempts[#channelOrder.attempts + 1] = attempt
  channelOrder.pending = attempt
  self.channelReordering = true
  local ok = self:ChannelCall("SwapChatChannelsByChannelIndex " .. from .. " -> " .. to, swap, from, to)
  if not ok and not attempt.refusal then
    attempt.result = "swap API failed"
    channelOrder.stopped = attempt.result
  end
  C_Timer.After(channelOrder.confirmAfter, function()
    local active, slot, membership = self:ChannelMembership(channel)
    attempt.observed, attempt.membership = slot, membership
    channelOrder.pending = nil
    self.channelReordering = nil
    if channelOrder.stopped then return end
    if not active or slot ~= to then
      attempt.result = slot == from and "slot did not change" or "requested slot not confirmed"
      channelOrder.stopped = attempt.result
      return
    end
    attempt.result = "moved"
    if self.ForgetPublicRoster then self:ForgetPublicRoster(channel) end
    self.channelChangedAt = GetTime()
    self:ScheduleChannelHide()
    if #channelOrder.attempts == channelOrder.limit then
      channelOrder.stopped = "session swap limit reached"
    else
      C_Timer.After(math.max(0, attempt.at + channelOrder.spacing - GetTime()), function()
        self:NormalizeChannelOrder()
      end)
    end
  end)
end

function DW:ChannelSettleDeadline()
  if self.channelWorldAt then
    return math.max(self.channelWorldAt, self.channelChangedAt or self.channelWorldAt) + 3
  end
end

function DW:ChannelJoinSettled(now)
  local deadline = self:ChannelSettleDeadline()
  if not deadline or now < deadline or self.channelLoading or self.channelReordering
    or (InCombatLockdown and InCombatLockdown()) then return false end
  if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then
    return false
  end
  local chat = Enum and Enum.AddOnRestrictionType and Enum.AddOnRestrictionType.Chat
  if chat and C_RestrictedActions then
    if C_RestrictedActions.GetAddOnRestrictionState and Enum.AddOnRestrictionState then
      return C_RestrictedActions.GetAddOnRestrictionState(chat) == Enum.AddOnRestrictionState.Inactive
    end
    if C_RestrictedActions.IsAddOnRestrictionActive then
      return not C_RestrictedActions.IsAddOnRestrictionActive(chat)
    end
  end
  return true
end

if IS_DEV and DW.SetupDevChannel then
  DW:SetupDevChannel(function(name, password)
    if DW.StopPeerDiscovery then DW:StopPeerDiscovery() end
    DW.rosterRequest, DW.devSoloRosterAt = nil, nil
    CHANNEL, peerChannelPassword = name, password
    DW.channelMissingSince, DW.channelJoinForced = nil, nil
    DW.channelReady, DW.channelReadyAt, DW.channelCandidateSince = nil, nil, nil
  end,function(kind,faction,at,target)
    return faction and send(table.concat({"C",kind,faction,at},";"),"WHISPER",target)
  end,function(target)
    DW:ShareAll("WHISPER",target)
  end)
end

function DW.JoinChannel(force, target, trigger)
  if DW.UpdatePublicDiscovery then
    CHANNEL = DW:PublicDiscoveryPrimary() or ""
    local requested, reason = DW:UpdatePublicDiscovery(force, target, trigger)
    if CHANNEL ~= "" and not DW:ChannelJoined() then DW:NormalizeChannelOrder() end
    return requested, reason
  end
  if not (db and db.share) or DW.joinAttempt or DW.channelRejoinPending then return end
  local now = GetTime()
  if not DW:ChannelJoinSettled(now) then
    DW.channelMissingSince, DW.channelJoinForced = nil, nil
    return
  end
  if IS_DEV and not DW:UpdateDevChannel() then return end
  if DW:ChannelMembership() then
    DW.channelMissingSince, DW.channelJoinForced = nil, nil
    DW:ChannelJoined()
    return
  end
  -- All recovery paths share the same absence checks. Manual retry may only
  -- bypass the cooldown, and only for the current observation window.
  if not IS_DEV and not force and not DW.channelJoinForced and DW.lastChannelJoinAt and now - DW.lastChannelJoinAt < 60 then return end
  if force then DW.channelJoinForced = true end
  if not DW.channelMissingSince then
    DW.channelMissingSince = now
    local observed = now
    C_Timer.After(3, function()
      if DW.channelMissingSince == observed then DW.JoinChannel() end
    end)
    return
  end
  if now - DW.channelMissingSince < 3 then return end
  DW.channelMissingSince, DW.channelJoinForced = nil, nil
  DW.lastChannelJoinAt = now
  if IS_DEV then DW:DevChannelAttempt(now) end
  DW.lastChannelJoinServerTime = GetServerTime and GetServerTime() or nil
  DW.channelJoinCount = (DW.channelJoinCount or 0) + 1
  DW.channelReady, DW.channelReadyAt = nil, nil
  DW.channelCandidateSince = nil
  DW.joinGeneration = (DW.joinGeneration or 0) + 1
  local generation = DW.joinGeneration
  DW.joinAttempt = generation
  if not (DW.channelJoinDiag and DW.channelJoinDiag.continueJoin) then
    if DW.channelJoinDiag and DW.channelJoinDiag.joinStarted then
      DW.channelJoinHistory = DW.channelJoinHistory or {}
      table.insert(DW.channelJoinHistory, DW.channelJoinDiag)
      if #DW.channelJoinHistory > 5 then table.remove(DW.channelJoinHistory, 1) end
    end
    DW.channelJoinDiag = { started = GetTime(), notices = {} }
  end
  DW.channelJoinDiag.number = DW.channelJoinCount
  DW.channelJoinDiag.serverStartedAt = DW.lastChannelJoinServerTime
  DW.channelJoinDiag.continueJoin = nil
  DW.channelJoinDiag.joinStarted = GetTime()
  DW.channelJoinDiag.finished = nil
  DW.channelJoinDiag.result = "pending"
  if IS_DEV and DW.devRefusePrimaryOnce then
    DW.devRefusePrimaryOnce = nil
    DW.channelJoinDiag.result = "simulated primary join refusal"
    DW.channelJoinDiag.finished = GetTime()
    if DW.RecordBetaEvent then DW:RecordBetaEvent("sharing", "Simulated primary join refusal", CHANNEL) end
    DW:DevChannelRefused("NOT_ALLOWED_IN_CHANNEL", generation)
    return
  end
  local ok, result = DW:ChannelCall("JoinTemporaryChannel", JoinTemporaryChannel, CHANNEL, peerChannelPassword)
  if ok then
    DW.channelJoinDiag.apiReturn = result
  else
    DW.channelJoinDiag.callError = tostring(result):sub(1, 400)
  end
  -- Channel joins can take much longer than a few seconds on a busy server.
  -- The channel notice normally completes this immediately; polling is the
  -- fallback for clients that omit it. Record a timeout after 30 seconds.
  local delays = { 3, 5, 7, 15 }
  local disabledSeen
  local function check(n)
    C_Timer.After(delays[n], function()
      if DW.joinAttempt ~= generation then return end
      if not db.share then DW.joinAttempt = nil return end
      if DW:ChannelJoined() then return end
      if IS_DEV then
        local snap=DW:ChannelSnapshot()
        local disabled=not secret(snap.disabled) and snap.disabled==true
          and not secret(snap.active) and snap.active==false
        if disabled and disabledSeen then
          DW:DevChannelRefused("DISABLED_SLOT",generation)
          return
        end
        disabledSeen=disabled
      end
      if n < #delays then check(n + 1) return end
      DW.joinAttempt = nil
      if DW.channelJoinDiag then
        DW.channelJoinDiag.result = "not confirmed after 30 seconds"
        DW.channelJoinDiag.finished = GetTime()
      end
      if IS_DEV then DW:DevQuietJoinExpired() end
      -- Discovery is optional. Keep evidence available on request without
      -- turning an unconfirmed channel state into a routine chat warning.
      dbg("peer discovery channel not confirmed; details: /dw channel")
    end)
  end
  check(1)
  C_Timer.After(3, function()
    if not db.share then return end
    -- the guild was already asked at login (AnnounceVersion), unless sharing
    -- was only just turned on
    if not (DW.guildAskedAt and GetTime() - DW.guildAskedAt < 120) then
      send(DW.QueryMsg(), "GUILD")
    end
    -- ask one player on another layer too, once we've listened long enough
    -- to know who's on ours
    C_Timer.After(RELAY_GRACE, function()
      if not (db and db.share) then return end
      local names = relayTargets(1)
      if names[1] then send(DW.QueryMsg(), "WHISPER", names[1]) end
    end)
  end)
end

-- Explicit diagnostic cycle: never claim a new join until departure is observed.
function DW:RejoinChannel(devTest)
  if not (db and db.share) then msg("sharing is off; enable it before rejoining") return end
  if self.channelRejoinPending or self.joinAttempt then msg("a channel operation is already pending") return end
  local publicTarget = self.UpdatePublicDiscovery and self:PublicDiscoveryPrimary()
  if self.UpdatePublicDiscovery and not publicTarget then msg("waiting for server time and faction") return end
  if publicTarget then
    local allowed, reason = self:PublicRejoinAllowed(publicTarget)
    if not allowed then msg(publicTarget .. ": " .. reason) return end
  end
  if devTest and (not IS_DEV or not self:DevChannelTestAvailable(devTest)) then
    msg(devTest ~= "primary" and "backup test needs the primary selected and the backup absent"
      or "primary recovery test needs the backup selected")
    return
  end
  local active = self:ChannelMembership()
  if active == nil then msg("rejoin test: membership unavailable"); return end
  if not active then
    if devTest then self:DevPrepareChannelTest(devTest) end
    msg("rejoin test: no active membership; requesting a fresh join without leaving a disabled entry")
    local _, reason = self.JoinChannel(not publicTarget, publicTarget)
    if publicTarget then msg(reason) end
    local d = self.channelJoinDiag
    C_Timer.After(31, function() if self.channelJoinDiag == d then self:PrintChannelDiagnostics() end end)
    return
  end
  if type(LeaveChannelByName) ~= "function" then msg("LeaveChannelByName API unavailable; no rejoin performed") return end
  if publicTarget and self.ForgetPublicRoster then
    self:ForgetPublicRoster(publicTarget)
    if self.rosterRequest and self.rosterRequest.active then
      msg("rejoin test: wait for the current roster read to finish")
      return
    end
  elseif self.StopPeerDiscovery then self:StopPeerDiscovery() end
  self.channelRejoinPending = true
  self.joinGeneration = (self.joinGeneration or 0) + 1
  local d = { started = GetTime(), result = "waiting for confirmed leave", notices = {} }
  self.channelJoinDiag = d
  self:ChannelCall("LeaveChannelByName", LeaveChannelByName, CHANNEL)
  msg("rejoin test: leave requested; waiting up to 5 seconds for membership to clear")
  local function check()
    if not self.channelRejoinPending or self.channelJoinDiag ~= d then return end
    if not db.share then self.channelRejoinPending = nil return end
    local joined = self:ChannelMembership()
    if joined == nil then C_Timer.After(0.5, check); return end
    if not joined then
      self.channelRejoinPending = nil
      self.channelReady, self.channelReadyAt = nil, nil
      d.continueJoin = true
      if devTest then self:DevPrepareChannelTest(devTest) end
      msg("rejoin test: leave confirmed; requesting a fresh join")
      local _, reason = self.JoinChannel(not publicTarget, publicTarget)
      if publicTarget then msg(reason) end
      C_Timer.After(31, function()
        if self.channelJoinDiag == d then self:PrintChannelDiagnostics() end
      end)
    elseif GetTime() - d.started >= 5 and not d.localLeaveTried
      and type(LeaveChannelByLocalID) == "function" then
      d.localLeaveTried = true
      local snap = self:ChannelSnapshot()
      if (type(snap.resolved) == "string" and snap.resolved:lower() == CHANNEL:lower())
        or (type(snap.listName) == "string" and snap.listName:lower() == CHANNEL:lower()) then
        msg("rejoin test: named leave did not clear membership; testing leave by verified local slot " .. snap.slot)
        self:ChannelCall("LeaveChannelByLocalID " .. snap.slot, LeaveChannelByLocalID, snap.slot)
      else
        msg("rejoin test: channel identity could not be verified; local-slot leave skipped")
      end
      C_Timer.After(0.5, check)
    elseif GetTime() - d.started >= (d.localLeaveTried and 10 or 5) then
      self.channelRejoinPending = nil
      d.result = "leave not confirmed; no new join attempted"
      msg("rejoin test: membership never cleared; the leave request did not complete")
      self:PrintChannelDiagnostics()
      if self.StartPeerDiscovery then self:StartPeerDiscovery() end
    else
      C_Timer.After(0.5, check)
    end
  end
  C_Timer.After(0.5, check)
end

function DW:SetSharing(enabled)
  db.share = enabled and true or false
  if db.share then
    DW.JoinChannel()
    if DW.StartPeerDiscovery then DW:StartPeerDiscovery() end
  else
    self.savedPeerReply = nil
    if DW.StopPeerDiscovery then DW:StopPeerDiscovery() end
    if DW.StopGossip then DW:StopGossip() end
    if DW.StopPublicDiscovery then DW:StopPublicDiscovery() end
    DW.joinGeneration = (DW.joinGeneration or 0) + 1
    DW.joinAttempt = nil
    DW.channelRejoinPending, DW.devRefusePrimaryOnce = nil, nil
    DW.channelMissingSince, DW.channelJoinForced = nil, nil
    DW.channelReady = nil
    DW.channelReadyAt = nil
    wipe(queue)
    wipe(self.pendingUnknown)
    wipe(self.pendingRouteChanges)
    wipe(self.pendingCorrections)
    wipe(self.boatRideCandidates)
  end
end

-- Small, read-only sharing status for the options troubleshooting section.
-- Keep the channel name private; callers only need the state and numbered
-- chat-channel slot reported by the game.
function DW:GetSharingStatus()
  local active, slot, detail = self:ChannelMembership()
  if not db or not db.share then return "off", slot and slot > 0 and slot or nil end
  if active then return self.channelReady and "joined" or "confirming", slot end
  if self.PublicDiscoveryStatus then
    local fallback, fallbackSlot = self:PublicDiscoveryStatus()
    if fallback then return fallback, fallbackSlot end
  end
  if DW.joinAttempt then return "joining", slot end
  return detail == "disabled" and "disabled" or "not_joined", slot
end

---------------------------------------------------------------------------
-- ride detection
---------------------------------------------------------------------------
local function dockName(id)
  return DW:Name({ docks = {} }, id)
end

local function finishRide()
  local diag, spot, diagSafe = DW.ShareDiag, DW.ShareDiag.spot, DW.ShareDiag.safe
  local earlyExit, savedBuiltin, knownDep = DW.EarlyExit, DW.SavedBuiltin, DW.KnownDep
  local rd = ride
  ride = nil
  if rd.ignored then
    -- a ride that didn't start from standing still: it showed a countdown,
    -- but its times can't be trusted, so nothing gets recorded
    dbg("ride ended (not recorded)")
    return
  end
  local trip = (rd.boatArrivalAt or rd.lastEv) - rd.t0
  local far = rd.crossed or dist(rd.p1, rd.p2, rd.e1, rd.e2) >= MIN_DIST
  -- name the destination from where you are now, docked, if you're still aboard
  local q1, q2, _, qi = UnitPosition("player")
  if not (secret(q1) or secret(q2) or secret(qi)) and q1 and qi == rd.ei
     and dist(q1, q2, rd.e1, rd.e2) < 30 then
    rd.to = placeName()
  end
  local fromId, toId = findRoute(rd.i, rd.p1, rd.p2, rd.ei, rd.e1, rd.e2)
  local matched = fromId ~= nil -- (a saved route, by both its ends)
  if not fromId then
    fromId, toId = DW:DockId(rd.i, rd.p1, rd.p2), DW:DockId(rd.ei, rd.e1, rd.e2)
  end
  if trip < MIN_TRIP or not far or fromId == toId then
    dbg("ignored movement", rd.from, "->", rd.to, fmt(trip))
    return
  end
  if not matched and rd.i == rd.ei and not MULTI[rd.i]
     and dist(rd.p1, rd.p2, rd.e1, rd.e2) < DW.MIN_NEW_ROUTE_DIST then
    dbg("short local platform movement: not recorded", rd.from, "->", rd.to)
    return
  end
  -- The tram never leaves its tunnel: a "ride" that starts or ends outside
  -- it is you walking off and through the portal (e.g. into Tinker Town)
  if (MULTI[rd.i] or MULTI[rd.ei]) and rd.i ~= rd.ei then
    dbg("ride left the tram's tunnel: not recorded", rd.from, "->", rd.to)
    return
  end
  if MULTI[rd.i] and not tramEnds({ a = "from", b = "to", docks = {
      from = { i = rd.i, x = rd.p1, y = rd.p2 },
      to = { i = rd.ei, x = rd.e1, y = rd.e2 } } }) then
    dbg("tram ride did not join opposite platforms: not recorded")
    return
  end
  if DW:IsTransitEndpointPair({ i = rd.i, x = rd.p1, y = rd.p2 }, { i = rd.ei, x = rd.e1, y = rd.e2 }) then
    dbg("ride started or ended on a known transport approach, not at a dock")
    return
  end
  if midSea(rd.i, rd.p1, rd.p2) or midSea(rd.ei, rd.e1, rd.e2) then
    dbg("ride started or ended out at sea, not at a dock: not recorded", rd.from, "->", rd.to)
    return
  end
  if teleportRoute(rd.i, rd.p1, rd.p2, rd.ei, rd.e1, rd.e2, trip) then
    dbg("ride ended away from the boat's dock (a portal or hearthstone?): not recorded", rd.from, "->", rd.to)
    return
  end
  -- Only the moving checkpoint matcher may confirm a partial ride.
  if not matched and earlyExit(rd.i, rd.p1, rd.p2, rd.ei, rd.e1, rd.e2, trip) then
    dbg("partial ride endpoint alone does not confirm a departure")
    return
  end
  if not MULTI[rd.i] and not rd.boatArrivalAt and not matched then
    dbg("trip not recorded: destination not confirmed")
    return
  end
  local r, key = DW:GetRoute(fromId, toId, true)
  local lane = laneOf(rd.i, rd.p1, rd.p2)
  if lane then
    if lane ~= laneOf(rd.ei,rd.e1,rd.e2) then return end
    r=DW:TramTrack(r,lane)
    if not r then return end
  end
  if not MULTI[rd.i] and not rd.boatArrivalAt then
    -- A uniquely matched route can retain its directly timed departure.
    -- Partial or ambiguous rides still need the independent aboard matcher.
    if matched and DW:LeavesFrom(r, fromId) and DW:AddDeparture(r, fromId, rd.start) then
      DW:CountFaction(r, myFaction)
      r.own = r.own or {}
      r.own[fromId] = rd.start
      DW:NoteDevRideFaction(r, fromId, rd.start)
      DW:RememberOwnBoatDeparture(r, fromId, rd.measurementStart or rd.start)
      DW:Broadcast(r, fromId, "ORIGIN")
      DW:RefreshMap()
    end
    dbg("trip not recorded: unclear boat arrival")
    return
  end
  if not DW:SetDur(r, fromId, trip) then
    dbg("tram ride duration disagrees with the verified trip: not recorded", fmt(trip))
    return
  end
  DW:SetDock(r, fromId, rd.i, rd.p1, rd.p2, rd.from)
  DW:SetDock(r, toId, rd.ei, rd.e1, rd.e2, rd.to)
  mlog("trip", r, fromId, trip, "own", { st = rd.start, ln = lane })
  rd.path[#rd.path + 1] = { r1(trip), rd.ei, r1(rd.e1), r1(rd.e2) }
  r.paths[fromId] = rd.path
  local added, why = DW:AddDeparture(r, fromId, rd.start)
  if IS_DEV and why == "dup" then dbg("duplicate departure confirmed at ride completion") end
  if added then
    DW:CountFaction(r, myFaction)
    r.own = r.own or {}
    r.own[fromId] = rd.start
    DW:NoteDevRideFaction(r, fromId, rd.start)
    DW:RememberOwnBoatDeparture(r, fromId, rd.measurementStart or rd.start)
  end
  local inR = rd.inLeg and db.routes[rd.inLeg.key]
  if inR then
    if rd.inLeg.key ~= key and (twoWay(r) or twoWay(inR)) then
      dbg("changed boats at " .. DW:Name(r, fromId) .. " (not a circuit: both run back and forth)")
    elseif rd.inLeg.key ~= key then
      -- came in on one route, left on another: a circuit
      inR.noDep = inR.noDep or {}
      inR.noDep[rd.inLeg.dock] = true
      r.prevLeg = r.prevLeg or {}
      r.prevLeg[fromId] = rd.inLeg.key
      dbg("this boat carries on from " .. DW:Name(r, fromId) .. " to " .. DW:Name(r, toId)
        .. " (a circuit, not back to " .. DW:Name(inR, DW:Other(inR, rd.inLeg.dock)) .. ")")
    elseif inR.noDep then
      inR.noDep[rd.inLeg.dock] = nil -- it does go back
    end
  end
  local measured
  if not lane and DW.FinishBoatMeasurements then measured = DW:FinishBoatMeasurements(r, fromId, rd, trip) end
  DW.lastArr = { key = key, dock = toId, t = rd.start + trip, i = rd.ei, x = rd.e1, y = rd.e2 }
  if measured then
    DW.lastArr.measurement = measured
    measured.key, measured.dock, measured.t = key, toId, rd.start + trip
  end
  if DW.DevCheckNote then DW.DevCheckNote("ride", r, fromId, lane) end
  dbg(L["recorded %s to %s (trip %s)"]:format(DW:Name(r, fromId), DW:Name(r, toId), fmt(trip))
    .. (lane and (" [" .. L[MULTI[rd.i].lanes[lane].name] .. "]") or ""))
  DW:ApplyCircuits()
  if added then DW:Broadcast(r, fromId, "ORIGIN") end
  DW:RefreshMap()
end

---------------------------------------------------------------------------
-- Aboard-anywhere fix: boats never change course, so a recorded path says
-- where the boat is every second after it leaves. Being carried along that
-- path at a matching pace tells us when it left, even if you boarded late,
-- logged in aboard or it's just after a restart. When your ride didn't
-- start from standing still at the dock (so it can't be timed itself), the
-- departure found this way is used and shared like any sighting of yours.
---------------------------------------------------------------------------
local FIX = {
  R = 25,          -- yards: each sample must be this close to the path
  N = 5,           -- separate moving samples needed...
  SPAN = 16,        -- ...spread over at least this many seconds
  AGREE = 1,       -- seconds: every sample must imply the same departure
  SPEED = 10,      -- yards/sec: only where it's well underway (not docking)
  KEEP = 40,       -- seconds of samples kept
}
local fixBuf, fixDone, fixLastEv, fixLastTry = {}, false, 0, 0
DW.fixAttempts = 0
local lastFix -- { key, from, D }: the trip the last fix was for

-- every point in the path's timeline (seconds after leaving) that a sample
-- could be at
local function pathTimes(path, s)
  local out, slow = {}, false
  for n = 2, #path do
    local a, b = path[n - 1], path[n]
    local dt = b[1] - a[1]
    if dt > 0 and a[2] == s.i and b[2] == s.i then
      local dx, dy = b[3] - a[3], b[4] - a[4]
      local L2 = dx * dx + dy * dy
      local len = math.sqrt(L2)
      local jump = len > 1000 and len / dt > 100 -- a "teleport", not sailing
      if not jump then
        local f = L2 > 0 and ((s.x - a[3]) * dx + (s.y - a[4]) * dy) / L2 or 0
        if f >= -0.05 and f <= 1.05 then
          f = math.max(0, math.min(1, f))
          if dist(a[3] + f * dx, a[4] + f * dy, s.x, s.y) <= FIX.R then
            if len / dt >= FIX.SPEED then
              out[#out + 1] = a[1] + f * dt
            else
              slow = true -- on the path, but where it's slow: no use for timing
            end
          end
        end
      end
    end
  end
  return out, slow
end

-- Fit one departure epoch to two observed pieces of a single directed path.
-- Neither a loading event nor the gap creates a position sample.
function DW.InterruptedFix(path, samples, boundary, offset, transfer, project)
  local span = project and FIX.SPAN or math.max(FIX.SPAN, math.min(28, path[#path][1] * 0.18))
  local spacing = span / (FIX.N - 1) - 0.5
  local rows, candidates, results = {}, {}, {}
  local available = {0,0}
  for _, sample in ipairs(samples) do
    local times = project and project(sample) or pathTimes(path, sample)
    if #times > 0 then
      local side = sample.t <= boundary and 1 or 2
      rows[#rows+1] = {t=sample.t, times=times, side=side, instance=sample.i}
      available[side] = available[side] + 1
      if side == 1 then
        for _, elapsed in ipairs(times) do candidates[#candidates+1] = sample.t-elapsed end
      end
    end
  end
  if available[1]<2 or available[2]<2 then return results end
  for _, departure in ipairs(candidates) do
    local support, estimates = {0,0}, {}
    local sides = {{},{}}
    local first, last
    local matched = {}
    for _, row in ipairs(rows) do
      local elapsed, residual
      for _, point in ipairs(row.times) do
        local error = math.abs(row.t-point-departure)
        if error <= FIX.AGREE and (not last or point > last) and (not residual or error < residual) then
          elapsed, residual = point, error
        end
      end
      if elapsed then
        support[row.side] = support[row.side]+1
        estimates[#estimates+1] = row.t-elapsed
        local side = sides[row.side]
        side[#side+1] = row.t-elapsed
        first, last = first or elapsed, elapsed
        matched[#matched+1] = {elapsed=elapsed,t=row.t,instance=row.instance}
      end
    end
    if first and last-first>=span
       and support[1]>=(project and available[1] or math.max(2,math.ceil(available[1]*0.7)))
       and support[2]>=(project and available[2] or math.max(2,math.ceil(available[2]*0.7))) then
      table.sort(estimates)
      table.sort(sides[1])
      table.sort(sides[2])
      local spread = estimates[#estimates]-estimates[1]
      local before = sides[1][math.ceil(#sides[1]/2)]
      local after = sides[2][math.ceil(#sides[2]/2)]
      if spread <= 2 * FIX.AGREE and math.abs(before-after)<=FIX.AGREE then
        local estimate = estimates[math.ceil(#estimates/2)]
        local function count(useLoading)
          local checkpoints, previous, used = 0, nil, false
          for i, point in ipairs(matched) do
            local prior = matched[i-1]
            if useLoading and not used and prior and prior.t < transfer and point.t > transfer
               and prior.instance~=point.instance and prior.elapsed<offset and point.elapsed>offset
               and previous and offset-previous>=spacing then
              checkpoints, previous, used = checkpoints+1, offset, true
            end
            if not previous or point.elapsed-previous>=spacing then
              checkpoints, previous = checkpoints+1, point.elapsed
            end
          end
          return checkpoints, used
        end
        local checkpoints = count(false)
        local loading = false
        if checkpoints<FIX.N and offset and transfer and math.abs(transfer-offset-estimate)<=FIX.AGREE then
          checkpoints, loading = count(true)
        end
        if checkpoints >= FIX.N and (not project or
            (estimate - estimates[1] <= FIX.AGREE and estimates[#estimates] - estimate <= FIX.AGREE)) then
          results[#results+1] = {D=estimate,spread=spread,loading=loading}
        end
      end
    end
  end
  return results
end

-- Preserve moving checkpoints before the dock stop separately from the
-- short rolling buffer. A stationary position creates no timing vote.
function DW:RememberSouthshoreStop(inst, x, y, now)
  if inst ~= 0 or not x or not y or dist(x, y, -1094, -552) > 90 then return end
  if self.southshoreStop and now - self.southshoreStop.at <= 90 then return end
  local last = fixBuf[#fixBuf]
  if fixDone or #fixBuf < 2 or not last or now - last.t > 5 or last.i ~= inst then return end
  local samples = {}
  for i, sample in ipairs(fixBuf) do samples[i] = sample end
  self.southshoreStop = { at = now, boundary = last.t, samples = samples }
end

function DW:SouthshoreFix(samples)
  local stop = self.southshoreStop
  if not stop or #samples < 2 then return end
  if DW.Now() - stop.at > 105 then self.southshoreStop = nil return end
  local before, after
  for _, entry in ipairs(self.BUILTIN_PATHS) do
    if entry.circuitIndex == 1 then before = entry end
    if entry.circuitIndex == 2 then after = entry end
  end
  local joined = {}
  for _, sample in ipairs(stop.samples) do joined[#joined + 1] = sample end
  for _, sample in ipairs(samples) do
    if sample.t > stop.boundary then joined[#joined + 1] = sample end
  end
  local function project(sample)
    local entry = sample.t <= stop.boundary and before or after
    local path = entry[entry.circuitDirection]
    local times = pathTimes(path, sample)
    local duration = self.MeasuredScheduleValue
      and self:MeasuredScheduleValue(entry, entry.circuitDirection:sub(1,1), "T") or entry.base[entry.circuitDirection]
    local scale = duration / path[#path][1]
    local offset = self.MeasuredCircuitOffset and self:MeasuredCircuitOffset(entry) or entry.circuitOffset
    for i, elapsed in ipairs(times) do times[i] = offset + elapsed * scale end
    return times
  end
  local matches = self.InterruptedFix(before.ba, joined, stop.boundary, nil, nil, project)
  if #matches == 0 then return end
  local best = matches[1]
  for _, candidate in ipairs(matches) do
    if math.abs(candidate.D - best.D) > FIX.AGREE then return end
    if candidate.spread < best.spread then best = candidate end
  end
  for key, r in pairs(db.routes) do
    for _, from in ipairs({ r.a, r.b }) do
      if self:CircuitLeg(r, from) == 1 then
        best.r, best.key, best.from, best.to = r, key, from, r.docks[self:Other(r, from)]
        return best
      end
    end
  end
end

local function tryFix()
  local n = #fixBuf
  local bridge = DW:SouthshoreFix(fixBuf)
  if n < FIX.N and not bridge then return end
  local found = {}
  -- the Deeprun Tram: the path for the track you're on (cars never switch)
  local lane = laneOf(fixBuf[1].i, fixBuf[1].x, fixBuf[1].y)
  if lane then
    for k = 2, n do
      if laneOf(fixBuf[k].i, fixBuf[k].x, fixBuf[k].y) ~= lane then return end
    end
  end
  local T = DW.TRAM_PATHS
  for key, r in pairs(db.routes) do
    local d0 = r.docks[r.a]
    local ia, ib
    if d0 and MULTI[d0.i] then
      ia, ib = tramEnds(r)
      if ia and lane then r=DW:TramTrack(r,lane) end
    end
    if n >= FIX.N and d0 and ((not MULTI[d0.i]) or (ia and lane and T and T.lanes[lane])) then
      for _, from in ipairs({ r.a, r.b }) do
        local path
        if ia then
          path = T.lanes[lane][from == ia and "ab" or "ba"]
        else
          local e, aIsA = DW:Builtin(r)
          if e then
            path = e[((from == r.a) == aIsA) and "ab" or "ba"]
          end
        end
        if path and #path >= 2 and DW.fixBoundary then
          local entry, aIsA = DW:Builtin(r)
          local direction = ((from == r.a) == aIsA) and "ab" or "ba"
          local offset = entry and entry.loading and entry.loading[direction]
          for _, candidate in ipairs(DW.InterruptedFix(path, fixBuf, DW.fixBoundary, offset, DW.fixTransfer)) do
            candidate.r, candidate.key, candidate.from = r, key, from
            candidate.to = r.docks[DW:Other(r, from)]
            found[#found+1] = candidate
          end
        elseif path and #path >= 2 then
          -- every sample must be on this path; the ones where the boat is
          -- slow (leaving or docking) are skipped for timing
          local cands, use, all = {}, {}, true
          for _, smp in ipairs(fixBuf) do
            local times, slow = pathTimes(path, smp)
            if #times > 0 then
              cands[#cands + 1], use[#use + 1] = times, smp
            elseif not slow then
              all = false break
            end
          end
          local span = math.max(FIX.SPAN, math.min(28, path[#path][1] * 0.18))
          if all and #use >= FIX.N and use[#use].t - use[1].t >= span then
            for _, e0 in ipairs(cands[1]) do
              local D0 = use[1].t - e0
              local ds, good = { D0 }, true
              local checkpoint, previous, lastMatched = 1, e0, e0
              for k = 2, #use do
                local best
                for _, e in ipairs(cands[k]) do
                  local D = use[k].t - e
                  if e >= lastMatched and math.abs(D - ds[#ds]) <= FIX.AGREE
                      and math.abs(D - D0) <= FIX.AGREE and (not best or math.abs(D - D0) < math.abs(best - D0)) then best = D end
                end
                if not best then good = false break end
                local elapsed = use[k].t - best
                if elapsed - previous >= span / (FIX.N - 1) - 0.5 then
                  checkpoint, previous = checkpoint + 1, elapsed
                end
                lastMatched = elapsed
                ds[#ds + 1] = best
              end
              if good and checkpoint >= FIX.N then
                table.sort(ds)
                found[#found + 1] = { r = r, key = key, from = from, D = ds[math.ceil(#ds / 2)],
                                      spread = ds[#ds] - ds[1], to = r.docks[DW:Other(r, from)] }
              end
            end
          end
        end
      end
    end
  end
  if bridge then
    for i = #found, 1, -1 do
      local match = found[i]
      local leg, offset = DW:CircuitLeg(match.r, match.from)
      if leg == 2 and math.abs(match.D - offset - bridge.D) <= FIX.AGREE then
        table.remove(found, i)
      end
    end
    found[#found + 1] = bridge
  end
  -- the same trip can turn up more than once (neighbouring path points, or
  -- the same route saved twice): merge those; anything else is ambiguous
  local groups = {}
  for _, c in ipairs(found) do
    local same
    for gi, g in ipairs(groups) do
      local t1, t2 = g.to, c.to
      if math.abs(g.D - c.D) <= 2 and t1 and t2 and t1.i == t2.i and dist(t1.x, t1.y, t2.x, t2.y) <= 500 then same = gi break end
    end
    if not same then
      groups[#groups + 1] = c
    elseif c.r.period and not groups[same].r.period then
      groups[same] = c -- keep the copy that has a schedule
    end
  end
  if #groups == 0 then return end
  -- the same trip again (e.g. picked up after a loading screen): once per trip
  if #groups == 1 and lastFix and lastFix.key == groups[1].key and lastFix.from == groups[1].from
     and math.abs(lastFix.D - groups[1].D) <= 5 then
    dbg("aboard-anywhere fix: same trip as before, not repeated")
    return
  end
  if #groups > 1 then
    dbg("aboard-anywhere fix: matches " .. #groups .. " routes, not used")
    mlog("fix", nil, nil, nil, "ambiguous", { m = #groups })
    return
  end
  local g = groups[1]
  local r, from = g.r, g.from
  local extra = { n = n, sp = r1(g.spread) }
  local text = ("aboard-anywhere fix: %s to %s left at %s (%d samples over %ds, spread %.1fs)"):format(
    DW:Name(r, from), DW:Name(r, DW:Other(r, from)), date("%H:%M:%S", math.floor(g.D + 0.5)),
    n, math.floor(fixBuf[n].t - fixBuf[1].t + 0.5), g.spread)
  -- how it compares with the real departure, if this ride caught it
  if ride and ride.fromId == from and ride.start and not ride.ignored then
    extra.dRide = r1(g.D - ride.start)
    text = text .. (" | your ride started %+.1fs from that"):format(-extra.dRide)
  end
  -- ...and with what the schedule predicted
  if r.period then
    local nt = DW:NextDeparture(r, from, g.D - r.period / 2)
    if nt then
      extra.dSched = r1(g.D - nt)
      text = text .. (" | schedule said %+.1fs"):format(-extra.dSched)
    end
  end
  mlog("fix", r, from, g.D, "fix", extra)
  dbg(text)
  -- A directly timed start adds a cross-check when one is available.
  local direct = ride and ride.fromId == from and not ride.ignored and ride.start
  if not direct or math.abs(direct - g.D) <= 2 + math.max(1, g.spread) then
    fromFix = true
    local departure = direct or g.D
    local added, why = DW:AddDeparture(r, from, departure)
    fromFix = nil
    local newest = r.deps[from] and r.deps[from][#r.deps[from]]
    local upgrade = why == "dup" and newest and math.abs(newest-departure) <= TOL
        and (not lane or not DW:LaneIndexAt(r,from,newest) or DW:LaneIndexAt(r,from,newest)==lane)
        and not (r.pathEvidence and r.pathEvidence[from] == newest)
    if IS_DEV and why == "dup" then dbg("duplicate departure confirmed by aboard checkpoints") end
    if upgrade then departure = newest end
    if added or upgrade then
      fixDone = true
      if g.loading then dbg("loading start contributed a checkpoint") end
      DW.fixBoundary, DW.fixTransfer, DW.southshoreStop = nil, nil, nil
      lastFix = { key = g.key, from = from, D = g.D }
      r.own = r.own or {}
      r.own[from] = departure
      DW:NoteDevRideFaction(r, from, departure)
      DW:RememberOwnBoatDeparture(r, from, direct and ride.measurementStart or departure)
      r.pathEvidence = r.pathEvidence or {}
      r.pathEvidence[from] = departure
      r.unconfirmed = nil
      dbg("used the departure found aboard, and shared it")
      DW:Broadcast(r, from, "ORIGIN")
      DW:RefreshMap()
    end
  end
  if DW.DevCheckNote then
    -- matched: within a second of your own ride's start, or (boarded late)
    -- within 3 seconds of what the schedule said
    local ok
    if extra.dRide then ok = math.abs(extra.dRide) <= 1
    elseif extra.dSched then ok = math.abs(extra.dSched) <= 3 end
    DW.DevCheckNote(ok == nil and "fix" or (ok and "fixOk" or "fixMiss"), r, from, laneOf(fixBuf[1].i, fixBuf[1].x, fixBuf[1].y))
  end
end

local function fixSample(inst, p1, p2)
  fixLastEv = GetTime()
  if fixDone then return end
  local t = DW.Now()
  local last = fixBuf[#fixBuf]
  if DW.fixSettles and GetTime() < DW.fixSettles then return end
  if last and inst ~= last.i and not DW.fixBoundary then
    DW.fixBoundary = last.t
    DW.fixSettles = GetTime() + 1
    return
  end
  if last and t - last.t < 0.8 then return end
  fixBuf[#fixBuf + 1] = { t = t, i = inst, x = p1, y = p2 }
  while #fixBuf > 64 or (#fixBuf > 0 and t - fixBuf[1].t > (DW.fixBoundary and 90 or FIX.KEEP)) do
    table.remove(fixBuf, 1)
  end
  if DW.fixAttempts < 15 and (t - fixBuf[1].t >= FIX.SPAN or (DW.southshoreStop and #fixBuf >= 2))
      and GetTime() - fixLastTry >= 3 then
    DW.fixAttempts = DW.fixAttempts + 1
    fixLastTry = GetTime()
    tryFix()
  end
end

-- off the boat, or it stopped: start over (a new leg is a new departure)
local function fixIdle(inst, x, y)
  if inst == 0 then DW:RememberSouthshoreStop(inst, x, y, DW.Now()) end
  if #fixBuf > 0 or fixDone then
    if GetTime() - fixLastEv > (DW.fixBoundary and 12 or 3) then
      wipe(fixBuf)
      fixDone, DW.fixBoundary, DW.fixTransfer, DW.fixAttempts = false, nil, nil, 0
    end
  end
end
DW.FixSample, DW.FixIdle = fixSample, fixIdle -- for testing

-- A dock stop must be still and close to the last passive endpoint.
-- A gap or disembarkation can close a ride but cannot supply an arrival.
function DW:FinishBoatStop(rd, now, inst, x, y, passive)
  if not rd.boatSeenAt or not rd.lastEv then return end
  if not passive then
    rd.boatQuietAt = nil
    if not rd.boatWalkedOff and inst == rd.ei
        and findRoute(rd.i, rd.p1, rd.p2, rd.ei, rd.e1, rd.e2) then
      rd.boatWalkedOff = true
    end
  elseif not rd.boatWalkedOff and not rd.boatGap and inst == rd.ei
      and dist(x, y, rd.e1, rd.e2) <= 1 then
    rd.boatQuietAt = rd.boatQuietAt or now
  else
    rd.boatQuietAt = nil
  end
  if now - rd.boatSeenAt < 5 then return end
  if rd.boatQuietAt and now - rd.boatQuietAt >= 4 then
    local from, to = findRoute(rd.i, rd.p1, rd.p2, rd.ei, rd.e1, rd.e2)
    local route = from and self:GetRoute(from, to)
    if route then
      local entry, aIsA = self:Builtin(route)
      local dock = route.docks[to]
      local di, dx, dy = dock.i, dock.x, dock.y
      local path
      if entry then
        local fromA = (from == route.a) == aIsA
        di, dx, dy = unpack(entry[fromA and "b" or "a"])
        path = entry[fromA and "ab" or "ba"]
      end
      local last = path and path[#path]
      -- Use the shipped berth/track for known routes. A learned line may
      -- contain the very walk-off this check is intended to reject.
      if (di == inst and dist(dx, dy, x, y) <= 40)
          or (last and last[2] == inst and dist(last[3], last[4], x, y) <= 40) then
        rd.boatArrivalAt = rd.lastEv
      end
    end
  end
  finishRide()
end

local function tick()
  local p1, p2, _, inst = UnitPosition("player")
  local now = GetTime()
  local speed = GetUnitSpeed("player")
  local taxi, veh, falling, flying = UnitOnTaxi("player"), UnitInVehicle("player"), IsFalling(), IsFlying()
  -- check for secrets first: even testing a secret value for nil can error
  if secret(p1) or secret(p2) or secret(inst) or secret(speed) or secret(taxi)
     or secret(veh) or secret(falling) or secret(flying)
     or (InCombatLockdown and InCombatLockdown()) or not p1 then
    -- loading screen or combat: pause, but don't let a ride time out over it
    -- (nor the aboard-anywhere fix: it's still the same trip afterwards)
    if ride and ride.boatSeenAt then
      ride.boatSeenAt, ride.boatQuietAt, ride.boatGap = now, nil, true
    elseif ride then
      ride.lastEv = now
    end
    if #fixBuf > 0 or fixDone then fixLastEv = now end
    prev, stillSince = nil, nil
    return
  end

  -- Unlike boats crossing continents, the tram itself never changes
  -- instances. The first safe sample outside its tunnel means the player has
  -- gone through an exit portal. Finish before the generic instance-change
  -- handling replaces the final in-tunnel position with city coordinates.
  if ride and MULTI[ride.i] and inst ~= ride.i then
    local rd = ride
    if rd.ei == rd.i and atMultiEnd(rd.ei, rd.e1, rd.e2) then
      finishRide()
    else
      ride = nil
      dbg("ride left the tram tunnel before reaching a platform: not recorded")
    end
    evRun, evFirst = 0, nil
  end

  local moving = speed > 0
  local blocked = taxi or veh or falling or flying
  local stop = DW.lastArr
  if stop and stop.measurement and (moving or blocked or inst ~= stop.i
      or dist(stop.x, stop.y, p1, p2) >= STAYED_R) then DW.lastArr = nil end

  -- "Evidence" = you moved while not moving yourself = something is carrying you.
  local ev = false
  local boat = not MULTI[inst] and not (ride and MULTI[ride.i])
  if prev and not blocked then
    if prev.i ~= inst or now - prev.t > 3 then
      -- Keep a boat ride across transfers without counting the jump as motion.
      if ride and boat then
        ride.boatSeenAt, ride.boatQuietAt, ride.boatGap = now, nil, true
      else
        ev = ride ~= nil -- loading screen / frozen ticks mid-voyage
      end
    elseif not moving and (not boat or prev.passive and not (ride and ride.boatWalkedOff)) then
      local d = dist(prev.p1, prev.p2, p1, p2)
      ev = d > 0.25 and d < 60
    end
  end

  if ev then
    -- remember where the movement began, but only call it a ride once it
    -- keeps going for 3 ticks in a row (docked boats jitter a little)
    evRun = evRun + 1
    if not evFirst then
      evFirst = { t = prev.t, i = prev.i, p1 = prev.p1, p2 = prev.p2, place = prev.place,
                  still = prev.t - (stillSince or prev.t) }
    end
    if not ride and evRun >= 3 and evFirst.still < STILL_SECS then
      -- moving without having stood still first: a /reload or login at sea,
      -- or jumping aboard as it left. The departure time would be wrong, so
      -- this ride isn't recorded; the arrival countdown still shows, worked
      -- out from the known schedule.
      local f = evFirst
      ride = { ignored = true, t0 = f.t, i = f.i, p1 = f.p1, p2 = f.p2, lastSample = now, path = {} }
      DW.lastArr = nil
      dbg("wasn't standing still before it moved: countdown only, not recorded")
    elseif not ride and evRun >= 3 then
      local f = evFirst
      ride = {
        t0 = f.t,
        start = r1(DW.Now() - (now - f.t)),
        from = f.place, i = f.i, p1 = f.p1, p2 = f.p2,
        path = { { 0, f.i, r1(f.p1), r1(f.p2) } },
        lastSample = now,
      }
      ride.fromId = DW:DockId(f.i, f.p1, f.p2)
      local lane = laneOf(f.i, f.p1, f.p2)
      if not lane and not MULTI[f.i] then ride.measurementStart = DW.Now() - (now - f.t) end
      dbg("transport movement started at " .. dockName(ride.fromId):gsub("^%?$", ride.from or "?")
        .. (lane and (" [" .. L[MULTI[f.i].lanes[lane].name] .. "]") or ""))
      -- stayed aboard through a stop? then we just measured the dock wait
      local la = DW.lastArr
      DW.lastArr = nil
      -- (only if you stayed put: walking to another boat at the same dock
      -- isn't staying aboard)
      if la and la.i == f.i and dist(la.x, la.y, f.p1, f.p2) < STAYED_R then
        if DW.MeasureBoatDeparture then DW:MeasureBoatDeparture(ride, la.measurement) end
        local w = ride.start - la.t
        local lr = not MULTI[f.i] and db.routes[la.key]
        -- a stop can't be longer than the loop minus both trips (catches a
        -- gap that spans more than one stop)
        local maxW = 300
        local da, dbk = lr and lr.dur[lr.a], lr and lr.dur[lr.b]
        if lr and lr.period and da and dbk then
          maxW = math.min(maxW, lr.period * cars(lr) - da - dbk + TOL)
        end
        local wln = laneOf(f.i, f.p1, f.p2)
        if w > maxW then
          -- too long for one stop: you got off and later caught a ride from
          -- about the same spot, so it isn't the same boat carrying on
          dbg("dock wait of " .. fmt(w) .. " is longer than a stop can be: not used")
          if lr then mlog("wait", lr, la.dock, w, "own", { ok = 0, why = "long", max = r1(maxW), ln = wln }) end
        else
          ride.inLeg = { key = la.key, dock = la.dock }
          if lr and w < 5 then mlog("wait", lr, la.dock, w, "own", { ok = 0, why = "short", ln = wln }) end
          if lr and w >= 5 then
            mlog("wait", lr, la.dock, w, "own", { ok = 1, ln = wln })
            if DW.DevCheckNote then DW.DevCheckNote("stay", lr, DW:Other(lr, la.dock), wln) end
            lr.wait = lr.wait or {}
            -- average with the last reading (like trip times) so it settles
            local o = lr.wait[la.dock]
            if o and math.abs(o - w) < 20 then w = (o + w) / 2 end
            lr.wait[la.dock] = w
            dbg("dock wait at", DW:Name(lr, la.dock), fmt(w))
            estimate(lr)
          end
        end
      end
    end
  else
    evRun, evFirst = 0, nil
  end

  if ev and ride then
    if boat then
      ride.boatSeenAt, ride.boatQuietAt, ride.boatGap = now, nil, nil
    end
    ride.lastEv = now
    ride.ei, ride.e1, ride.e2 = inst, p1, p2
    ride.to = placeName()
    if inst ~= ride.i then ride.crossed = true end
    if now - ride.lastSample >= 2 then
      ride.path[#ride.path + 1] = { r1(now - ride.t0), inst, r1(p1), r1(p2) }
      ride.lastSample = now
    end
  elseif ride and boat then
    DW:FinishBoatStop(ride, now, inst, p1, p2, not moving and not blocked)
  elseif ride then
    local idle = now - ride.lastEv
    if (not moving and idle > 8) or idle > 20 then
      local multi = MULTI[inst]
      local track = multi and laneOf(ride.i, ride.p1, ride.p2)
      local between = track and inst == ride.i and not atMultiEnd(inst,p1,p2)
        and math.abs(p1-multi.lanes[track].at) <= 20 and not blocked and now-ride.t0 < 105
      if not between then finishRide() end
    end
  end
  if ev and not blocked then fixSample(inst, p1, p2) else fixIdle(inst, p1, p2) end

  -- a one-tick wobble of a docked boat doesn't count as moving; sustained
  -- movement, walking, falling, etc. do
  if (ev and evRun >= 3) or moving or blocked or not stillSince then stillSince = now end

  prev = prev or {}
  prev.t, prev.i, prev.p1, prev.p2, prev.place = now, inst, p1, p2, placeName()
  prev.passive = not moving and not blocked
end

---------------------------------------------------------------------------
-- dock countdown window + alert
---------------------------------------------------------------------------
local frame, lines, alerted = nil, {}, {}

-- Font names, rather than library indices, remain stable across sessions.
local windowFonts = {
  { "default", "Default" }, { "Fonts\\FRIZQT__.TTF", "Friz Quadrata" },
  { "Fonts\\ARIALN.TTF", "Arial Narrow" }, { "Fonts\\MORPHEUS.TTF", "Morpheus" },
  { "Fonts\\skurri.ttf", "Skurri" },
}
local function sharedMedia()
  return LibStub and LibStub("LibSharedMedia-3.0", true)
end
function DW:WindowFontChoices(prefix)
  local choices = {}
  for _, entry in ipairs(windowFonts) do choices[#choices + 1] = { entry[1], L[entry[2]] } end
  local media = sharedMedia()
  if media then
    for _, name in ipairs(media:List("font")) do
      choices[#choices + 1] = { "lsm:" .. name, name }
    end
  end
  local selected = self.db[(prefix or "window") .. "Font"]
  if type(selected) == "string" and selected:sub(1, 4) == "lsm:" then
    local found
    for _, entry in ipairs(choices) do if entry[1] == selected then found = true end end
    if not found then choices[#choices + 1] = { selected, selected:sub(5) .. " (" .. L["unavailable"] .. ")" } end
  end
  return choices
end
function DW:StyleWindowText(fs, prefix, scale, sizeOverride)
  prefix = prefix or "window"
  local settings = self.db
  local path = GameFontHighlight:GetFont()
  local selected = settings[prefix .. "Font"]
  for _, entry in ipairs(windowFonts) do
    if entry[1] == selected and selected ~= "default" then path = selected end
  end
  if type(selected) == "string" and selected:sub(1, 4) == "lsm:" then
    local media = sharedMedia()
    path = (media and media:Fetch("font", selected:sub(5), true)) or path
  end
  local size = math.floor(math.max(10, math.min(24, tonumber(settings[prefix .. "FontSize"]) or 12)) + 0.5)
  local outline = settings[prefix .. "Outline"]
  if outline ~= "" and outline ~= "OUTLINE" and outline ~= "THICKOUTLINE" then outline = "OUTLINE" end
  size = (sizeOverride or size) * (scale or 1)
  if not fs:SetFont(path, size, outline) then fs:SetFont((GameFontHighlight:GetFont()), size, outline) end
  fs:SetAlpha(1)
  fs:SetShadowColor(0, 0, 0, 1)
  fs:SetShadowOffset(1, -1)
  return size
end
function DW:ApplyWindowAppearance()
  if not frame then return end
  frame:SetBackdropColor(0, 0, 0, math.max(0, math.min(1, tonumber(self.db.windowAlpha) or 0.7)))
  local size = self:StyleWindowText(frame.title)
  if frame.reportButton then frame.reportButton:SetShown(self.db.showReportButton ~= false) end
  frame.lineHeight = math.max(size+4,frame.reportButton and self.db.showReportButton ~= false and 18 or 0)
  for i, fs in ipairs(lines) do
    self:StyleWindowText(fs)
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", 8, -7 - frame.lineHeight * i)
  end
end

local function buildFrame()
  frame = CreateFrame("Frame", "DockWatchFrame", UIParent, "BackdropTemplate")
  frame:SetSize(200, 40)
  frame:SetBackdrop({
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Buttons\\WHITE8x8",
    edgeSize = 1, insets = { left = 3, right = 3, top = 3, bottom = 3 },
  })
  if ns.ApplyGoldBorder then ns.ApplyGoldBorder(frame) end
  frame:SetBackdropColor(0, 0, 0, 0.7)
  frame:SetFrameStrata("DIALOG") -- stay above the zone text / widgets up top
  frame:SetMovable(true)
  frame:SetClampedToScreen(true)
  frame:EnableMouse(true)
  frame:SetScript("OnMouseDown", function(f, button)
    if button == "LeftButton" and not db.locked then
      f.moving = true
      f:StartMoving()
    end
  end)
  frame:SetScript("OnMouseUp", function(f)
    if not f.moving then return end
    f.moving = false
    f:StopMovingOrSizing()
    local p, _, rp, x, y = f:GetPoint()
    db.frame = { p, rp, x, y }
  end)
  local fp = db.frame
  if fp and fp[1] then
    frame:SetPoint(fp[1], UIParent, fp[2], fp[3], fp[4])
  else
    frame:SetPoint("TOP", UIParent, "TOP", 0, -120)
  end
  frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  frame.title:SetPoint("TOPLEFT", 8, -7)
  frame.title:SetText("DockWatch")
  if DW.OpenBugReport then
    local report=ns.CreateGoldButton(frame,"Report this",82,20)
    report:SetPoint("TOPRIGHT",-5,-3)
    report:SetScript("OnClick",function() DW:OpenBugReport("window") end)
    report:HookScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:SetText(L["Opens a bug report about this countdown that you can copy and share. Nothing is sent automatically."], 1, 1, 1, 1, true)
      GameTooltip:AddLine(L["You can hide this button under %s."]:format(L["Display"] .. " → " .. L["Floating window appearance"]), 1, 1, 1, true)
      GameTooltip:Show()
    end)
    report:HookScript("OnLeave", GameTooltip_Hide)
    frame.reportButton=report
  end
  DW:ApplyWindowAppearance()
  frame:Hide()
end

local function line(i)
  if not lines[i] then
    local fs = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    DW:StyleWindowText(fs)
    fs:SetPoint("TOPLEFT", 8, -7 - frame.lineHeight * i)
    fs:SetJustifyH("LEFT")
    lines[i] = fs
  end
  return lines[i]
end

function DW:DepartureVoice(r, from, laneIndex, sample)
  local routeId, endpoint
  local ta, tb = tramEnds(r)
  if ta then
    routeId = DW.TRAM_PATHS and DW.TRAM_PATHS.id
    endpoint = from == ta and "a" or (from == tb and "b" or nil)
  else
    local built, aIsA = DW:Builtin(r)
    if built then
      routeId = built.id
      endpoint = ((from == r.a) == aIsA) and "a" or "b"
    end
  end
  local route = routeId and DW.DEPARTURE_VOICES and DW.DEPARTURE_VOICES[routeId]
  local choices = route and endpoint and route[endpoint]
  if routeId == "deeprun-tram" then choices = choices and choices[laneIndex] end
  if type(choices) ~= "table" or #choices == 0 then return end
  if sample then return choices[1] end
  self.voiceRotations = self.voiceRotations or {}
  local rotation = self.voiceRotations[choices]
  if not rotation then
    rotation = { remaining = {} }
    self.voiceRotations[choices] = rotation
  end
  local remaining = rotation.remaining
  if #remaining == 0 then
    for i, file in ipairs(choices) do remaining[i] = file end
    -- Keep the previous take out of the first draw of the next rotation.
    for i, file in ipairs(remaining) do
      if file == rotation.last then
        remaining[i], remaining[#remaining] = remaining[#remaining], file
        break
      end
    end
    local limit = #remaining > 1 and rotation.last and #remaining - 1 or #remaining
    rotation.last = table.remove(remaining, math.random(limit))
  else
    rotation.last = table.remove(remaining, math.random(#remaining))
  end
  return rotation.last
end

function DW:Alert(row, left, warningSecs)
  if not self:BoardingAlertAllowed(row.route, row.from, self.Now()) then return end
  local mode = db.alertSound or "voices"
  local played
  if mode == "voices" then
    local file = self:DepartureVoice(row.route, row.from, row.laneIndex)
    if file then
      local ok, result = pcall(PlaySoundFile, file, "Master")
      played = ok and result and true or false
    end
  elseif mode == "custom" then
    local ok, result = pcall(PlaySoundFile, SOUND_FILE, "Master")
    played = ok and result and true or false
  end
  if not played then pcall(PlaySound, SOUNDKIT.RAID_WARNING, "Master") end
  -- Say the selected threshold, not the countdown rounded at the moment we
  -- checked it (which could come out a second short).
  local secs = tonumber(warningSecs) or math.floor(left + 0.5)
  local text = L["Ride to %s departs in %d seconds!"]:format(row.alertTo or row.to, secs)
  if mode ~= "voices" and RaidNotice_AddMessage and RaidWarningFrame then
    pcall(RaidNotice_AddMessage, RaidWarningFrame, text, ChatTypeInfo["RAID_WARNING"])
  end
  msg(text)
end

function DW:BoardingAlertAllowed(r, from, now)
  if not r or not from then return false end
  return self:DepartureInfo(r, from, now).departsAt ~= nil
end

function DW:PrintTimingDiagnostics(filter)
  local now, found = self.Now(), 0
  filter = (filter or ""):lower()
  msg("timing report at " .. tostring(now) .. "; boarding alerts are available when there is a departure countdown")
  if GetRealmName then msg("realm: " .. tostring(GetRealmName())) end
  if GetBuildInfo then local v, b = GetBuildInfo(); msg("client: " .. tostring(v) .. "; build: " .. tostring(b)) end
  for key, r in pairs(db.routes) do
    local built = self:Builtin(r)
    local label = self:DisplayName(r, r.a) .. " <-> " .. self:DisplayName(r, r.b)
    if filter == "" or label:lower():find(filter, 1, true) or (built and built.id:lower():find(filter, 1, true)) then
      found = found + 1
      msg(label .. "; id=" .. tostring(built and built.id or key) .. "; loop=" .. tostring(r.period) .. "; unconfirmed=" .. tostring(r.unconfirmed == true))
      for _, from in ipairs({r.a, r.b}) do
        local info = self:DepartureInfo(r, from, now)
        local deps = r.deps[from] or {}
        msg("  from " .. self:DisplayName(r, from) .. "; source=" .. tostring(info.source or info.reason)
          .. (info.period and "; fallback loop=" .. tostring(info.period) or "")
          .. "; approximate=" .. tostring(info.approximate) .. "; next departure in=" .. tostring(info.departsAt and math.floor(info.departsAt - now))
          .. "s; observation age=" .. tostring(info.confirmedAt and math.floor(now - info.confirmedAt)) .. "s; sightings=" .. #deps
          .. "; boarding alert=" .. tostring(self:BoardingAlertAllowed(r, from, now)))
        local times = {}
        for n = math.max(1, #deps - 2), #deps do times[#times + 1] = tostring(deps[n]) end
        msg("  last departure timestamps: " .. (#times > 0 and table.concat(times, ", ") or "none; baseline only if source=built_in"))
      end
    end
  end
  if found == 0 then msg("No route matched: " .. filter) end
end

function DW:NearbyDockDistance(dock, x, y, instance, playerZone, range)
  if not dock or dock.i ~= instance then return end
  local distance = dist(dock.x, dock.y, x, y)
  if distance > (range or NEAR_DOCK) then return end
  if playerZone and playerZone ~= "" then
    -- Some instance docks cannot be projected onto a zone map.
    local dockZone = zoneName(dock)
    if dockZone and dockZone ~= playerZone then return end
  end
  return distance
end

-- routes leaving from any dock you're standing at
function DW:NearbyRows(evenAboard, checkWindowRange)
  local rows = {}
  local p1, p2, _, inst = UnitPosition("player")
  if secret(p1) or secret(p2) or secret(inst) or not p1 or (ride and not evenAboard) then return rows end
  -- The player marked (6421.3, 562.8) where the inn path meets the shared
  -- pier. The display area widens toward the three recorded berths.
  local darkshoreWindow = checkWindowRange and not evenAboard and inst == 1
    and p2 >= 562.5 and p2 <= 990 and p1 >= 6370 and p1 <= math.min(6630, 6460 + p2 - 562.5)
  -- Keep the flight master and both piers on the dock side of the keep
  -- wall. The cutoff follows the marked wall angle, near the player's
  -- Wetlands map position (8.98, 57.54).
  local menethilWindow = checkWindowRange and not evenAboard and inst == 0
    and p1 >= -3945 and p1 <= -3660 and p2 >= -810 and p2 <= -530
    and p2 >= -758 + (p1 + 3732) * (2 / 3)
  local expandedWindow = darkshoreWindow or menethilWindow
  local expanded
  local now = DW.Now()
  for key, r in pairs(db.routes) do
    for name, d in pairs(r.docks) do
      local distance=d.i==inst and dist(d.x,d.y,p1,p2)
      local nearby=distance and distance<=NEAR_DOCK
      if nearby or (expandedWindow and d.i == inst) then
        local outsideWindowRange, berthDistance
        local darkshoreDock, menethilDock
        if checkWindowRange and inst == 1 then
          local built, aIsA = self:Builtin(r)
          if built and built.id == "bootybay-ratchet" and name == (aIsA and r.b or r.a) then
            -- Use the recorded berth for the window and alerts. Older saved
            -- dock points can be inside town. The old Ratchet reference point
            -- is about 101 yards from the berth.
            berthDistance=dist(built.b[2],built.b[3],p1,p2)
            outsideWindowRange=berthDistance>90
          elseif built and not evenAboard then
            if built.id == "mistsedge-rutheran" then
              darkshoreDock = name == (aIsA and r.a or r.b)
            elseif built.id == "stormwind-mistsedge" or built.id == "baradin-longwash" then
              darkshoreDock = name == (aIsA and r.b or r.a)
            end
          end
        elseif menethilWindow then
          local built, aIsA = self:Builtin(r)
          if built then
            if built.id == "westernstrand-baradin" then
              menethilDock = name == (aIsA and r.b or r.a)
            elseif built.id == "baradin-theramore" then
              menethilDock = name == (aIsA and r.a or r.b)
            end
          end
        end
        if nearby or darkshoreDock or menethilDock then
          local to = self:DisplayName(r, self:Other(r, name))
          for _, ln in ipairs(self:StatusLines(r, name, now)) do
            expanded = expanded or not nearby
            rows[#rows + 1] = { text = L["To %s: "]:format(to) .. ln.text, key = key, route = r, from = name, to = to,
                                alertTo = ln.lane and (to .. " (" .. ln.lane .. ")") or to,
                                outsideWindowRange = outsideWindowRange,
                                hideFromWindow = darkshoreDock and not darkshoreWindow,
                                windowOnly = not nearby,
                                windowReason = nearby and "dock proximity" or menethilDock and "Menethil expanded area" or "Darkshore expanded area",
                                windowDistance = berthDistance or distance,
                                windowRadius = berthDistance and 90 or NEAR_DOCK,
                                laneIndex = ln.laneIndex, nextT = ln.nextT,
                                arr = ln.arr or self:NextArrival(r, name, now), trip = r.dur[name] }
          end
        end
      end
    end
  end
  -- by destination, then soonest departure first
  table.sort(rows, function(x, y)
    if x.to ~= y.to then return x.to < y.to end
    return (x.nextT or math.huge) < (y.nextT or math.huge)
  end)
  local minimap
  if expanded then
    minimap = {}
    for _, row in ipairs(rows) do
      if not row.windowOnly then minimap[#minimap + 1] = row end
    end
  end
  return rows, minimap
end

-- While aboard: which route is this, and how long until we arrive?
-- If several routes leave from the same dock (e.g. Tirisfal's two
-- zeppelins), pick the one whose recorded path we're closest to.
-- Aboard something we can't time ourselves (a ride that didn't start from
-- standing still): find the scheduled transport that should be where you are
-- right now, heading the way you're heading, and count down to its arrival.
local function scheduledRideRows(p1, p2, inst)
  local now, best = DW.Now(), nil
  local mx, my = p1 - ride.p1, p2 - ride.p2 -- how you've moved since it started
  local moved = math.sqrt(mx * mx + my * my) > 20
  for key, r in pairs(db.routes) do
    for _, from in ipairs({ r.a, r.b }) do
      local rail=laneOf(inst,p1,p2)
      local track=rail and DW:TramTrack(r,rail)
      local schedule=track or r
      local dur=schedule.dur[from]
      local path=track and DW.TRAM_PATHS.lanes[rail][from==DW.TramEnds(r) and "ab" or "ba"] or DW:GetPath(r,from)
      local e = dur and DW:TransitElapsed(schedule, from, now)
      if e and path and #path >= 2 then
        local i, px, py = DW:PathPos(schedule, from, e)
        if i == inst then
          local off = dist(px, py, p1, p2)
          local z = path[#path]
          local same = not moved or path[1][2] ~= z[2]
            or (mx * (z[3] - path[1][3]) + my * (z[4] - path[1][4])) > 0
          if off < 250 and same and (not best or off < best.off) then
            best = { r = r, key = key, from = from, off = off, left = dur - e, dur = dur }
          end
        end
      end
    end
  end
  if not best then return {} end
  local to = DW:DisplayName(best.r, DW:Other(best.r, best.from))
  return { { text = L["Arriving at %s in %s"]:format(to, "|cffffffff" .. fmt(math.max(0, best.left)) .. "|r"),
             arrived = best.left <= 0,
             key = best.key, from = best.from, to = to, arr = now + math.max(0, best.left), trip = best.dur, riding = true } }
end

function DW:IsRiding() return ride ~= nil end

function DW:IsUnderwayForAnnouncement()
  return ride ~= nil and not ride.boatQuietAt and not ride.boatWalkedOff and not ride.boatGap
end

local rawRideRows
function DW:RideRows()
  local rows = rawRideRows(self)
  -- on the tram: which track you're on
  local p1, p2, _, inst = UnitPosition("player")
  if db.showTrack ~= false and #rows > 0 and not (secret(p1) or secret(p2) or secret(inst)) and p1 then
    local lane = laneOf(inst, p1, p2)
    if lane then
      local tag = " |cffaaaaaa(" .. L[MULTI[inst].lanes[lane].name] .. ")|r"
      for _, row in ipairs(rows) do row.text = row.text .. tag end
    end
  end
  return rows
end

rawRideRows = function(self)
  local rows = {}
  if not ride then return rows end
  local p1, p2, _, inst = UnitPosition("player")
  local okPos = not (secret(p1) or secret(p2) or secret(inst)) and p1
  if ride.ignored or not ride.fromId then
    return okPos and scheduledRideRows(p1, p2, inst) or rows
  end
  local cands = {}
  for key, r in pairs(db.routes) do
    local rail=ride.p1 and laneOf(ride.i,ride.p1,ride.p2) or (okPos and laneOf(inst,p1,p2))
    local schedule=(rail and DW:TramTrack(r,rail)) or r
    local dur = schedule.docks[ride.fromId] and schedule.dur[ride.fromId]
    if dur then
      local best
      local path = DW:GetPath(schedule, ride.fromId)
      if okPos and path then
        for _, pt in ipairs(path) do
          if pt[2] == inst then
            local dd = dist(pt[3], pt[4], p1, p2)
            if not best or dd < best then best = dd end
          end
        end
      end
      cands[#cands + 1] = { r = r, key = key, dur = dur, off = best }
    end
  end
  -- keep only routes whose path we're actually on, when that can be told
  local onPath = {}
  for _, c in ipairs(cands) do
    if c.off and c.off < 150 then onPath[#onPath + 1] = c end
  end
  if #onPath > 1 then
    table.sort(onPath, function(x, y) return x.off < y.off end)
    if onPath[2].off - onPath[1].off > 60 then onPath = { onPath[1] } end
  end
  if #cands == 0 then return okPos and scheduledRideRows(p1, p2, inst) or rows end
  local use = (#onPath > 0) and onPath or cands
  local now, elapsed = DW.Now(), GetTime() - ride.t0
  for _, c in ipairs(use) do
    local to = self:DisplayName(c.r, self:Other(c.r, ride.fromId))
    local left = math.max(0, c.dur - elapsed)
    rows[#rows + 1] = { text = L["Arriving at %s in %s"]:format(to, "|cffffffff" .. fmt(left) .. "|r"),
                        key = c.key, from = ride.fromId, to = to, arr = now + left, trip = c.dur, riding = true,
                        arrived = left <= 0 }
  end
  table.sort(rows, function(x, y) return x.text < y.text end)
  return rows
end

local function perSecond()
  if not (db and frame) then return end
  local rows, nearbyMinimap, rideRows
  DW.ridingView = false
  local flightRow = DW.FlightRow and DW:FlightRow()
  if flightRow then
    rows = { flightRow }
    DW.ridingView = true
    DW.minimapRows = db.etaMinimap and rows or {}
    if not db.etaWindow then rows = {} end
  elseif ride then
    rideRows = DW:RideRows()
    rows = rideRows
    local arrived = #rows > 0
    for _, row in ipairs(rows) do if not row.arrived then arrived = false end end
    -- pulled in at the platform (or nothing to count down): show the
    -- platform's times, the same as when you're standing on it
    local platform = (arrived or #rows == 0) and DW:NearbyRows(true, true) or {}
    if #platform > 0 then
      rows = platform
      DW.minimapRows = rows
    else
      DW.ridingView = true
      DW.minimapRows = db.etaMinimap and rows or {}   -- what the minimap may show
      if not db.etaWindow then rows = {} end
    end
  else
    rows, nearbyMinimap = DW:NearbyRows(false, true)
    DW.minimapRows = nil
  end
  local now = DW.Now()

  for _, row in ipairs(rows) do
    if row.nextT and not row.outsideWindowRange and not row.windowOnly then
      local left = row.nextT - now
      local warningSecs = math.max(10, math.min(30, tonumber(db.alertSecs) or 30))
      local aid = row.key .. row.from .. math.floor(row.nextT / 20 + 0.5)
      if db.alert and left <= warningSecs and left > warningSecs - 3 and not alerted[aid]
        and DW:BoardingAlertAllowed(row.route, row.from, now) then
        alerted[aid] = true
        DW:Alert(row, left, warningSecs)
      end
    end
  end

  local n = 0
  if db.showWindow then
    for _, row in ipairs(rows) do
      if not row.outsideWindowRange and not row.hideFromWindow then
        n = n + 1
        local fs = line(n)
        fs:SetText(row.text)
        fs:Show()
      end
    end
    if n == 0 and db.positioning then
      n = 1
      local fs = line(1)
      fs:SetText(L["Drag to position the DockWatch Floating Window"])
      fs:Show()
    end
  end
  for i = n + 1, #lines do lines[i]:Hide() end
  if n > 0 then
    local w = math.max(140, frame.title:GetStringWidth() + (frame.reportButton and db.showReportButton ~= false and 96 or 16))
    for i = 1, n do w = math.max(w, lines[i]:GetStringWidth() + 16) end
    frame:SetSize(w, 10 + frame.lineHeight * (n + 1))
    frame:Show()
  else
    frame:Hide()
  end

  if DW.UpdateDockAnnounce then DW:UpdateDockAnnounce(rows, not flightRow and not ride, now, rideRows) end
  if DW.RememberBetaWindow then
    DW:RememberBetaWindow(n,rows,flightRow and "flight" or ride and "on a transport" or "dock",now)
  end
  if DW.UpdateMinimap then DW:UpdateMinimap(DW.minimapRows or nearbyMinimap or rows) end
  if DW.RefreshTooltip then DW.RefreshTooltip() end
  if DW.UpdateLDB then DW:UpdateLDB() end
end
DW.PerSecond = perSecond

-- called by the options panel after any change
function DW:ApplySettings()
  self:ApplyWindowAppearance()
  self.mapLabelStyle = (self.mapLabelStyle or 0) + 1
  if db.positioning then db.locked = false end
  self:RefreshMap()
  if self.PlaceMapList then self:PlaceMapList() end
  if self.UpdateFlightBar then self:UpdateFlightBar() end
  perSecond()
end

---------------------------------------------------------------------------
-- slash commands
---------------------------------------------------------------------------
---------------------------------------------------------------------------
-- /dw selftest: send a made-up route over the real sharing channel, receive
-- it back through the same code other players' messages use, then clean up.
---------------------------------------------------------------------------
local function removeTestRoutes()
  for k, r in pairs(db.routes) do
    local da, dbk = r.docks[r.a], r.docks[r.b]
    local a, b = da and da.name, dbk and dbk.name
    -- (also by place: instance 9999 is only ever the test route, and one
    -- left by an earlier test build may have no name)
    if a == TEST_A or a == TEST_B or b == TEST_A or b == TEST_B
       or (da and da.i == 9999) or (dbk and dbk.i == 9999) then db.routes[k] = nil end
  end
end

local function listRoutes()
  local now, any = DW.Now(), false
  for _, r in pairs(db.routes) do
    for _, from in ipairs({ r.a, r.b }) do
      local nextT, last = DW:NextDeparture(r, from, now)
      if DW:LeavesFrom(r, from) and (last or r.dur[from]) then
        any = true
        local s = L["%s to %s: "]:format(DW:DisplayName(r, from), DW:DisplayName(r, DW:Other(r, from)))
        if nextT then
          s = s .. L["departs in %s"]:format(fmt(nextT - now))
        elseif last then
          s = s .. L["last left %s ago"]:format(fmtAgo(now - last))
        else
          s = s .. L["no departures seen"]
        end
        if r.dur[from] then s = s .. L[", trip %s"]:format(fmt(r.dur[from])) end
        s = s .. (r.period and L[", loop %s"]:format(fmt(r.period)) or L[", loop unknown"])
        msg(s)
      end
    end
  end
  if not any then msg(L["no routes yet. Ride a boat or zeppelin and it will learn it."]) end
end

SLASH_DOCKWATCH1 = "/dw"
SLASH_DOCKWATCH2 = "/dockwatch"
SlashCmdList.DOCKWATCH = function(input)
  local cmd, rest = (input or ""):match("^%s*(%S*)%s*(.-)%s*$")
  cmd = (cmd or ""):lower()
  if cmd == "options" or cmd == "config" then
    if DW.OpenOptions then DW:OpenOptions() end
  elseif cmd == "timing" then
    DW:PrintTimingDiagnostics(rest)
  elseif cmd == "routes" or cmd == "list" then
    listRoutes()
  elseif cmd == "alert" then
    db.alert = not db.alert
    msg("departure alert", db.alert and "on" or "off")
  elseif cmd == "share" then
    DW:SetSharing(not db.share)
    msg("sharing", db.share and "on" or "off")
  elseif cmd == "lock" then
    db.locked = not db.locked
    db.positioning = false
    msg(db.locked and L["Floating Window locked"] or L["Floating Window unlocked"])
    DW:ApplySettings()
  elseif cmd == "debug" then
    db.debug = not db.debug
    msg("debug", db.debug and "on" or "off")
  elseif cmd == "pins" then
    db.pins = not db.pins
    msg("map pins", db.pins and "on" or "off")
    DW:RefreshMap()
  elseif cmd == "lines" then
    db.routeLines = not db.routeLines
    msg("route lines", db.routeLines and "on" or "off")
    DW:RefreshMap()
  elseif cmd == "dockcheck" then
    if DW.DockTimerReport then DW:DockTimerReport(rest) end
  elseif cmd == "dockpins" then
    db.dockPins = not db.dockPins
    msg("dock timers", db.dockPins and "on" or "off")
    DW:RefreshMap()
  elseif cmd == "maplist" then
    local arg = rest:lower():gsub("%s+", "")
    if arg == "on" or arg == "off" then
      db.mapList.show = (arg == "on")
      msg("map timer list", arg)
    elseif DW.MAPLIST_POS[arg] then
      db.mapList.pos, db.mapList.show = arg, true
      msg("map timer list moved to", arg)
    else
      msg("/dw maplist on | off | top | topleft | topright | bottom | bottomleft | bottomright")
      msg("or drag the list on the map to put it anywhere")
      return
    end
    DW:PlaceMapList()
  elseif cmd == "forget" then
    local want = rest:lower()
    if want == "" or (want == "confirm" and not DW.scheduleWipePending) then
      DW.scheduleWipePending = true
      msg(L["Type /dw forget confirm to erase all saved and shared schedules and start over."])
      return
    end
    if want == "confirm" then
      DW.scheduleWipePending = nil
      DW:ResetSchedules()
      DW:ApplySettings()
      msg(L["Saved and shared schedules erased. Built-in schedules were restored."])
      return
    end
    local n, builtins = DW:ResetSchedules(function(r)
      local names = (DW:Name(r, r.a) .. "|" .. DW:Name(r, r.b)):lower()
      return names:find(want, 1, true) ~= nil
    end)
    local line = ("reset %d route(s) matching '%s'"):format(n, rest)
    if builtins > 0 then line = line .. "; built-in routes were restored" end
    msg(line)
  elseif cmd == "rostercheck" then
    if DW.TestDiscoveryRoster then DW:TestDiscoveryRoster() end
  elseif IS_DEV and not DW.UpdatePublicDiscovery and cmd == "backupdiscovery" and DW.StartBackupDiscovery then
    DW:StartBackupDiscovery()
  elseif IS_DEV and cmd == "splitwhisper" and DW.StartSplitWhisper then
    DW:StartSplitWhisper(rest)
  elseif cmd == "peertest" then
    if DW.ForcePeerTest then DW:ForcePeerTest(rest) end
  elseif cmd == "version" then
    msg("addon:", ADDON, "loaded version:", VERSION,
      "current TOC:", tostring(getMeta and getMeta(ADDON, "Version")),
      "sharing rosters find peers; schedules travel by whisper, guild, or group")
  elseif cmd == "report" and DW.OpenBugReport then
    local description
    if not secret(rest) and type(rest) == "string" and rest ~= "" then description = rest end
    DW:OpenBugReport("command", description)
  elseif cmd == "channel" then
    if rest:lower() == "history" then
      DW:PrintChannelHistory()
      return
    elseif rest:lower() == "observe" then
      DW.channelObservationOnly = not DW.channelObservationOnly
      if DW.channelObservationOnly and DW.rosterRequest and DW.rosterRequest.cancel then DW.rosterRequest.cancel() end
      msg("channel observation mode " .. (DW.channelObservationOnly and "on; automatic channel reordering, hiding and roster selection paused until logout or reload" or "off"))
      DW:PrintChannelDiagnostics()
      return
    elseif IS_DEV and not DW.UpdatePublicDiscovery and rest:lower() == "watchbridge" then
      msg(DW:StartDevBackupWatch() and "backup watch started for five minutes; see /dw report afterward"
        or "backup watch needs an active backup channel and sharing enabled")
      return
    elseif IS_DEV and not DW.UpdatePublicDiscovery and rest:lower() == "testbridge" then
      local started, reason = DW:TestDevBridgeVisit()
      msg(started and "split-channel test: temporary backup visit requested; staying on the primary" or reason)
      return
    elseif IS_DEV and not DW.UpdatePublicDiscovery and rest:lower() == "splitbackup" then
      DW:RejoinChannel("splitbackup")
      return
    elseif IS_DEV and not DW.UpdatePublicDiscovery and rest:lower() == "testbackup" then
      DW:RejoinChannel("backup")
      return
    elseif IS_DEV and not DW.UpdatePublicDiscovery and rest:lower() == "testprimary" then
      DW:RejoinChannel("primary")
      return
    elseif rest:lower() == "rejoin" then
      DW:RejoinChannel()
      return
    elseif rest:lower() == "retry" then
      if db.share then
        if DW.joinAttempt then
          msg("a channel join is already pending")
        else
          local _, reason = DW.JoinChannel(true)
          if DW.UpdatePublicDiscovery then msg(reason) end
        end
      else
        msg("sharing is off; enable it before retrying")
      end
    end
    DW:PrintChannelDiagnostics()
  elseif cmd == "network" then
    DW:PrintSharingTransport()
    if DW.PrintPeerDiscovery then DW:PrintPeerDiscovery() end
    if DW.PrintGossip then DW:PrintGossip() end
  elseif cmd == "check" and DW.ToggleCheck then
    DW.ToggleCheck()
  elseif cmd == "reset" then
    DW:ConfirmScheduleWipe()
  else
    msg("/dw options | routes | channel [retry|rejoin] | network | peertest [name] | rostercheck | alert | share | lock | pins | lines | dockpins | maplist | debug | forget <place> | reset"
      .. (DW.ToggleCheck and " | check" or ""))
    msg(L["/dw forget - erase all saved and shared schedules and start completely over (confirmation required)."])
  end
end

---------------------------------------------------------------------------
-- one-time upgrade of routes saved by DockWatch 1.x/2.0 (keyed by name)
---------------------------------------------------------------------------
local function deepcopy(t)
  if type(t) ~= "table" then return t end
  local c = {}
  for k, v in pairs(t) do c[k] = deepcopy(v) end
  return c
end

local function migrateToDockIds()
  if (db.version or 1) >= 2 then return end
  -- Never replace the original recovery snapshot on a retry after a partial
  -- migration. routes/version are committed only after the conversion below.
  if type(db.backupBeforeDockIds) ~= "table" then db.backupBeforeDockIds = deepcopy(db.routes) end
  local new, moved = {}, 0
  local oldKeys = {}
  for key in pairs(db.routes) do oldKeys[#oldKeys + 1] = key end
  table.sort(oldKeys)
  for _, oldKey in ipairs(oldKeys) do
    local r = db.routes[oldKey]
    local ids, ok = {}, true
    for _, name in ipairs({ r.a, r.b }) do
      local d = r.docks and r.docks[name]
      if not d then ok = false break end
      ids[name] = findDock(new, d.i, d.x, d.y) or newDockId(d.i, d.x, d.y)
    end
    if ok and ids[r.a] ~= ids[r.b] then
      local key, a, b = routeKey(ids[r.a], ids[r.b])
      local nr = new[key] or { a = a, b = b, deps = {}, dur = {}, docks = {}, paths = {} }
      local function move(src, dst)
        local names = {}
        for name in pairs(src or {}) do names[#names + 1] = name end
        table.sort(names)
        for _, name in ipairs(names) do
          if ids[name] then
            local id, v = ids[name], src[name]
            if dst == nr.deps then
              dst[id] = dst[id] or {}
              for _, t in ipairs(v) do dst[id][#dst[id] + 1] = t end
              table.sort(dst[id])
              local unique = {}
              for _, t in ipairs(dst[id]) do
                if not unique[#unique] or math.abs(unique[#unique] - t) > TOL then unique[#unique + 1] = t end
              end
              while #unique > 20 do table.remove(unique, 1) end
              dst[id] = unique
            elseif dst[id] == nil then
              dst[id] = deepcopy(v)
            end
          end
        end
      end
      move(r.deps, nr.deps)
      move(r.dur, nr.dur)
      move(r.paths, nr.paths)
      if r.wait then nr.wait = nr.wait or {} move(r.wait, nr.wait) end
      local dockNames = {}
      for name in pairs(r.docks) do dockNames[#dockNames + 1] = name end
      table.sort(dockNames)
      for _, name in ipairs(dockNames) do
        local d, id = r.docks[name], ids[name]
        if id and not nr.docks[id] then nr.docks[id] = { i = d.i, x = d.x, y = d.y, name = name } end
      end
      nr.period = nr.period or r.period
      new[key] = nr
      moved = moved + 1
    end
  end
  db.routes = new
  db.version = 2
  if moved > 0 then msg(L["upgraded %d saved route(s) to the new dock format"]:format(moved)) end
end

---------------------------------------------------------------------------
-- Merge duplicate routes on multi-vehicle lines (the Deeprun Tram). Rides
-- recorded before 1.0.5 used a 60-yard dock radius, so the tram's two tracks
-- were saved as separate docks and separate routes. Fold every dock within
-- the line's radius into one, and replay the departures into one route.
---------------------------------------------------------------------------
-- Fold route `src` into route `dst`, given which of dst's docks each of
-- src's docks corresponds to.
local function foldRoute(dst, src, map)
  local deps = {}
  for id, v in pairs(src.dur) do
    local nid = map[id]
    if nid and not dst.dur[nid] then dst.dur[nid] = v end
  end
  for _, field in ipairs({ "wait", "paths", "trips", "own", "lane", "noDep", "prevLeg" }) do
    for id, v in pairs(src[field] or {}) do
      local nid = map[id]
      if nid then
        dst[field] = dst[field] or {}
        if dst[field][nid] == nil then dst[field][nid] = v end
      end
    end
  end
  -- a name in your game's language from the copy being merged away is kept
  -- if the route it merges into has none
  for id, d in pairs(src.docks) do
    local nd = map[id] and dst.docks[map[id]]
    if nd and not ownLang(nd) and ownLang(d) then nd.name, nd.loc = d.name, d.loc end
  end
  for f, n in pairs(src.fac or {}) do
    dst.fac = dst.fac or {}
    dst.fac[f] = (dst.fac[f] or 0) + n
  end
  for id, list in pairs(src.deps) do
    for _, t in ipairs(list) do if map[id] then deps[#deps + 1] = { from = map[id], t = t } end end
  end
  table.sort(deps, function(x, y) return x.t < y.t end)
  replaying = true
  for _, e in ipairs(deps) do DW:AddDeparture(dst, e.from, e.t) end
  replaying = false
end

-- The same route saved twice (e.g. standing at the bow on one ride and the
-- stern on another): merge them, keeping the one with more departures.
function DW:MergeDuplicates()
  local keys = {}
  for k in pairs(db.routes) do keys[#keys + 1] = k end
  table.sort(keys)
  local merged = 0
  for _, k1 in ipairs(keys) do
    local r1 = db.routes[k1]
    if r1 then
      for _, k2 in ipairs(keys) do
        local r2 = db.routes[k2]
        if r2 and k2 ~= k1 then
          local a2, b2 = r2.docks[r2.a], r2.docks[r2.b]
          if a2 and b2 then
            local x, y
            for _, pair in ipairs({ { r1.a, r1.b }, { r1.b, r1.a } }) do
              local da, dbk = r1.docks[pair[1]], r1.docks[pair[2]]
              if da and dbk and sameSpot(da.i, da.x, da.y, a2.i, a2.x, a2.y)
                 and sameSpot(dbk.i, dbk.x, dbk.y, b2.i, b2.x, b2.y) then
                x, y = pair[1], pair[2]
              end
            end
            -- or the same built-in route, whatever the docks' spots or names
            if not x then
              local e1, o1 = DW:Builtin(r1)
              local e2, o2 = DW:Builtin(r2)
              if e1 and e1 == e2 then
                if o1 == o2 then x, y = r1.a, r1.b else x, y = r1.b, r1.a end
              end
            end
            if x then
              local n1, n2 = 0, 0
              for _, l in pairs(r1.deps) do n1 = n1 + #l end
              for _, l in pairs(r2.deps) do n2 = n2 + #l end
              if n2 > n1 then
                -- keep the better-known one: fold r1 into r2 instead
                local map = { [x] = r2.a, [y] = r2.b }
                db.routes[k1] = nil
                foldRoute(r2, r1, map)
                merged = merged + 1
                break
              else
                db.routes[k2] = nil
                foldRoute(r1, r2, { [r2.a] = x, [r2.b] = y })
                merged = merged + 1
              end
            end
          end
        end
      end
    end
  end
  if merged > 0 then dbg(("merged %d route(s) that were saved twice"):format(merged)) end
end

-- Circuits from saved rides: a dock wait was measured at X on route R (you
-- stayed aboard there), R has no departures from X, and another route S has
-- a departure from X exactly when R's boat was due to leave X (arrival +
-- wait). Same boat, so it carries on along S rather than going back.
function DW:InferCircuits()
  local found = 0
  for kr, r in pairs(db.routes) do
    for x, w in pairs(twoWay(r) and {} or r.wait or {}) do
      local dx, y = r.docks[x], r.a == x and r.b or r.a
      if dx and not (r.deps[x] and #r.deps[x] > 0) and r.deps[y] and r.dur[y]
         and not (r.noDep and r.noDep[x]) then
        for ks, sr in pairs(db.routes) do
          if ks ~= kr then
            for _, sx in ipairs({ sr.a, sr.b }) do
              local sd = sr.docks[sx]
              if sd and sd.i == dx.i and dist(sd.x, sd.y, dx.x, dx.y) <= ROUTE_R and sr.deps[sx]
                 and not twoWay(sr) then
                local match = false
                for _, ts in ipairs(sr.deps[sx]) do
                  for _, tr in ipairs(r.deps[y]) do
                    if math.abs(ts - (tr + r.dur[y] + w)) <= 10 then match = true end
                  end
                end
                if match then
                  r.noDep = r.noDep or {}
                  r.noDep[x] = true
                  sr.prevLeg = sr.prevLeg or {}
                  sr.prevLeg[sx] = kr
                  found = found + 1
                end
              end
            end
          end
        end
      end
    end
  end
  if found > 0 then dbg(("found %d circuit stop(s) in saved rides"):format(found)) end
end

-- Recreate the shipped routes after schedules are removed. A known server
-- restart remains in force, so a restored baseline may correctly stay in
-- "learning" until a fresh departure is seen.
function DW:RestoreBuiltins()
  DW:SeedBuiltins()
  DW:InferCircuits()
  DW:ApplyCircuits()
  for _, r in pairs(db.routes) do estimate(r) end
  DW:RefreshMap()
end

-- Remove all routes, or only routes accepted by `filter`, then immediately
-- restore any shipped routes that were among them. Returns the number removed.
function DW:ConfirmScheduleWipe()
  StaticPopup_Show("DOCKWATCH_RESET")
end

function DW:ResetSchedules(filter)
  local removed, builtins, removedKeys, learnedNames = 0, 0, {}, {}
  for key, r in pairs(db.routes) do
    if not filter or filter(r, key) then
      -- Boats and zeppelins are matched through BUILTIN_PATHS. The Deeprun
      -- Tram has its own baseline table and matcher, but is just as built-in.
      if DW:Builtin(r) or DW.TramEnds(r) then
        builtins = builtins + 1
      else
        learnedNames[#learnedNames + 1] = DW:Name(r, r.a) .. " - " .. DW:Name(r, r.b)
      end
      if DW.ClearBoatMeasurements and DW:Builtin(r) then DW:ClearBoatMeasurements(r) end
      db.routes[key] = nil
      removedKeys[key] = true
      removed = removed + 1
    end
  end
  -- A learned circuit leg can refer to another route by key. Remove links to
  -- routes that were just forgotten; shipped circuit links are rebuilt below.
  for _, r in pairs(db.routes) do
    for dock, key in pairs(r.prevLeg or {}) do
      if removedKeys[key] then r.prevLeg[dock] = nil end
    end
    if r.prevLeg and not next(r.prevLeg) then r.prevLeg = nil end
  end
  DW:RestoreBuiltins()
  -- An in-progress ride stores the dock id it began with. Reseeding can choose
  -- a different saved id, so refresh it and discard any pre-reset arrival link.
  if ride then ride.fromId = DW:DockId(ride.i, ride.p1, ride.p2) end
  DW.lastArr = nil
  table.sort(learnedNames)
  return removed, builtins, learnedNames
end

-- Keep the slash-command's temporary values inside a function scope. The main
-- addon chunk is already close to WoW's hard limit of 200 local variables.
function DW:ResetAllSchedules()
  local removed, builtins, learnedNames = DW:ResetSchedules()
  local learned = removed - builtins
  msg(("reset %d built-in route(s) to defaults; removed %d learned route(s)"):format(builtins, learned))
  for _, name in ipairs(learnedNames) do msg("removed learned route: " .. name) end
end

function DW:MergeMulti()
  local canon, reps = {}, {}
  for _, r in pairs(db.routes) do
    for id, d in pairs(r.docks) do
      if MULTI[d.i] and not canon[id] then
        local found
        for _, c in ipairs(reps) do
          if c.i == d.i and dist(c.x, c.y, d.x, d.y) <= dockRadius(d.i) then found = c.id break end
        end
        if not found then reps[#reps + 1] = { i = d.i, x = d.x, y = d.y, id = id } found = id end
        canon[id] = found
      end
    end
  end
  -- routes with a dock that isn't its group's canonical one
  local moving = {}
  for key, r in pairs(db.routes) do
    if (canon[r.a] or r.a) ~= r.a or (canon[r.b] or r.b) ~= r.b then moving[#moving + 1] = key end
  end
  if #moving == 0 then return end
  local deps = {}
  for _, key in ipairs(moving) do
    local r = db.routes[key]
    db.routes[key] = nil
    local a, b = canon[r.a] or r.a, canon[r.b] or r.b
    if a ~= b then
      local nr = DW:GetRoute(a, b, true)
      for id, d in pairs(r.docks) do
        local nid = canon[id] or id
        if not nr.docks[nid] then nr.docks[nid] = { i = d.i, x = d.x, y = d.y, name = d.name, loc = d.loc } end
      end
      for id, v in pairs(r.dur) do
        local nid = canon[id] or id
        nr.dur[nid] = nr.dur[nid] and (nr.dur[nid] + v) / 2 or v
      end
      for id, v in pairs(r.wait or {}) do
        local nid = canon[id] or id
        nr.wait = nr.wait or {}
        nr.wait[nid] = nr.wait[nid] or v
      end
      for id, v in pairs(r.paths) do
        local nid = canon[id] or id
        nr.paths[nid] = nr.paths[nid] or v
      end
      for id, v in pairs(r.trips or {}) do
        local nid = canon[id] or id
        nr.trips = nr.trips or {}
        nr.trips[nid] = nr.trips[nid] or v
      end
      for id, list in pairs(r.deps) do
        for _, t in ipairs(list) do deps[#deps + 1] = { nr = nr, from = canon[id] or id, t = t } end
      end
    end
  end
  -- replay oldest first, so the usual checks sort out anything that conflicts
  table.sort(deps, function(x, y) return x.t < y.t end)
  replaying = true
  for _, e in ipairs(deps) do DW:AddDeparture(e.nr, e.from, e.t) end
  replaying = false
  dbg(("merged %d duplicate tram route(s)"):format(#moving))
end

---------------------------------------------------------------------------
-- startup
-- Routes saved by 1.3.0 or earlier from a ride that left a built-in
-- route's boat early (see earlyExit), e.g. "Durotar to ?" next to the real
-- Tirisfal Glades - Durotar zeppelin: its departures go to the real route,
-- the same way as merging two copies of a route (a time that doesn't fit the
-- real schedule is dropped and can never reset it), then the copy is
-- forgotten. The real route's docks, names, trip times, waits, loop and
-- built-in times aren't touched. A copy that fits more than one built-in
-- route, or both ways, is left as it is.
function DW.RepairEarlyExits()
  local diag, spot, diagSafe = DW.ShareDiag, DW.ShareDiag.spot, DW.ShareDiag.safe
  local earlyExit, savedBuiltin, knownDep = DW.EarlyExit, DW.SavedBuiltin, DW.KnownDep
  local keys = {}
  for k in pairs(db.routes) do keys[#keys + 1] = k end
  table.sort(keys)
  local fixed = 0
  for _, k in ipairs(keys) do
    local r = db.routes[k]
    local da, dbk = r and r.docks[r.a], r and r.docks[r.b]
    if da and dbk and not DW:Builtin(r) and not MULTI[da.i] and not MULTI[dbk.i] then
      local found, unsure = nil, false
      for _, x in ipairs({ r.a, r.b }) do
        local d, o = r.docks[x], r.docks[DW:Other(r, x)]
        local verdict, m = earlyExit(d.i, d.x, d.y, o.i, o.x, o.y, r.dur[x])
        if verdict == "repair" then
          if found then unsure = true end
          found = { x = x, m = m }
        elseif verdict then
          unsure = true
        end
      end
      if found and not unsure then
        local dst, _, dFrom = savedBuiltin(found.m.e, found.m.side)
        if dst and dst ~= r then
          local list, moved, dropped = r.deps[found.x] or {}, 0, 0
          local times = {}
          for _, t in ipairs(list) do times[#times + 1] = t end
          table.sort(times)
          replaying = true
          for _, t in ipairs(times) do
            if knownDep(dst, dFrom, t) then
              -- already there
            elseif DW:AddDeparture(dst, dFrom, t) then
              moved = moved + 1
            else
              dropped = dropped + 1
            end
          end
          replaying = false
          -- (departures from the other end, where the rider got off, were
          -- never a real dock's: they go with the copy)
          for id, l in pairs(r.deps) do
            if id ~= found.x then dropped = dropped + #l end
          end
          db.routes[k] = nil
          fixed = fixed + 1
          local o = r.docks[DW:Other(r, found.x)]
          local label = DW:Name(dst, dFrom) .. " -> " .. DW:Name(dst, DW:Other(dst, dFrom))
          diagSafe(diag.event, "login:repaired", VERSION, "saved copy", myName or "?",
            ("copy ending at %s => %s, %d departure(s) added, %d dropped"):format(
              diag.spot(o.i, o.x, o.y), label, moved, dropped))
          dbg(("repaired a copy of %s saved from a ride that left early (%d departure(s) added, %d dropped)")
            :format(label, moved, dropped))
        end
      end
    end
  end
  return fixed
end

---------------------------------------------------------------------------
local ef = CreateFrame("Frame")
ef:RegisterEvent("ADDON_LOADED")
ef:RegisterEvent("PLAYER_LOGIN")
ef:RegisterEvent("CHAT_MSG_ADDON")
ef:RegisterEvent("PLAYER_ENTERING_WORLD")
ef:RegisterEvent("PLAYER_REGEN_DISABLED")
ef:RegisterEvent("PLAYER_REGEN_ENABLED")
ef:RegisterEvent("ZONE_CHANGED_NEW_AREA")
-- for telling which layer you're on (see noteGUID)
ef:RegisterEvent("NAME_PLATE_UNIT_ADDED")
ef:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
ef:RegisterEvent("PLAYER_TARGET_CHANGED")
if C_RestrictedActions then pcall(ef.RegisterEvent, ef, "ADDON_RESTRICTION_STATE_CHANGED") end
ef:RegisterEvent("CHAT_MSG_CHANNEL_NOTICE")
ef:RegisterEvent("CHAT_MSG_CHANNEL_NOTICE_USER")
ef:RegisterEvent("CHANNEL_ROSTER_UPDATE")
ef:RegisterEvent("CHANNEL_UI_UPDATE")
if DW.PublicDiscoveryNames or C_ChatInfo then pcall(ef.RegisterEvent, ef, "CHAT_MSG_RESTRICTED") end
ef:RegisterEvent("PLAYER_LOGOUT")
ef:RegisterEvent("LOADING_SCREEN_ENABLED")
ef:RegisterEvent("LOADING_SCREEN_DISABLED")
ef:RegisterEvent("CHAT_MSG_SYSTEM") -- shutdown warnings (see onSystemMessage)
ef:RegisterEvent("UI_ERROR_MESSAGE")
ef:SetScript("OnEvent", function(_, event, ...)
  if event == "ADDON_LOADED" and ... == ADDON then
    -- Keep the test addon's data separate from the release addon. This lets
    -- both folders exist in the same install without a test run rewriting a
    -- player's release schedules, settings, or diagnostics.
    if ADDON == "DockWatchDev" then
      DockWatchDevDB = DockWatchDevDB or {}
      db = DockWatchDevDB
    else
      DockWatchDB = DockWatchDB or {}
      db = DockWatchDB
    end
    for k, v in pairs(defaults) do
      if db[k] == nil then db[k] = (type(v) == "table") and {} or v end
    end
    db.alertSecs = math.max(10, math.min(30, tonumber(db.alertSecs) or defaults.alertSecs))
    db.transportIconScale = math.max(14 / 36, math.min(1.5, tonumber(db.transportIconScale) or defaults.transportIconScale))
    db.dockPinScale = math.max(14 / 22, math.min(1.5, tonumber(db.dockPinScale) or defaults.dockPinScale))
    DW.db = db
    prunePeers()
    if DW.PreparePublicDiscovery then DW:PreparePublicDiscovery() end
    wipe(DW.pendingCorrections)
    wipe(DW.boatRideCandidates)
    -- Observation mode is a session diagnostic. Old saves never activate it.
    db.channelObservationOnly = nil
    -- 1.3.0 turns the dock clocks on for everyone, once (before, they were
    -- off unless you turned them on). The note that it's done stays saved,
    -- so if you turn them off after this, no later update turns them back on.
    if not db.clocksOn130 then db.dockPins, db.clocksOn130 = true, true end
    migrateToDockIds()
    -- Keep the complete record out of active schedules, including before login.
    for key, route in pairs(db.routes) do
      local docks = route.docks
      if docks and DW:IsTransitEndpointPair(docks[route.a], docks[route.b]) then
        db.rejectedApproachRoutes = db.rejectedApproachRoutes or {}
        local history = db.rejectedApproachRoutes[key] or {}
        history[#history + 1] = route
        db.rejectedApproachRoutes[key] = history
        db.routes[key] = nil
      end
    end
    -- Seed shipped schedules as soon as SavedVariables are available. Map and
    -- minimap integrations can ask for routes before PLAYER_LOGIN; waiting
    -- until then made a fresh profile look empty until its first /reload.
    DW:SeedBuiltins()
    if DW.RepairLateGromgolTrip then DW:RepairLateGromgolTrip() end
    DW:ApplyBaselines()
    local migratedTrips = DW:MigrateMeasuredTrips()
    if migratedTrips > 0 then dbg(("removed shipped baselines from %d measured trip sample set(s)"):format(migratedTrips)) end
    if db.myFactionOnly == false then db.factionShow = "all" end
    db.myFactionOnly = nil
    db.devNotice = nil -- (an option in earlier test builds)
  elseif event == "PLAYER_LOGIN" then
    -- the release and a test copy (DockWatchDev) must not run side by side
    local other = (ADDON == "DockWatch") and "DockWatchDev" or "DockWatch"
    local isLoaded = (C_AddOns and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
    if isLoaded and isLoaded(other) then
      msg(L["Both %s and %s are turned on. Turn one off in the AddOns list, then reload."]:format(ADDON, other))
    end
    -- Forever names come back as two values (first, last)
    local a, b = UnitName("player")
    myName = (b and b ~= "") and (a .. " " .. b) or a
    myFaction = UnitFactionGroup and UnitFactionGroup("player")
    -- routes that never got a schedule and haven't been seen for a day are
    -- most likely junk (a false sighting); let them go
    local now, gone = GetServerTime(), 0
    for k, r in pairs(db.routes) do
      if not r.period then
        local newest = 0
        for _, l in pairs(r.deps) do if l[#l] and l[#l] > newest then newest = l[#l] end end
        if now - newest > 86400 then db.routes[k] = nil gone = gone + 1 end
      end
    end
    if gone > 0 then dbg(("forgot %d route(s) that never got a schedule"):format(gone)) end
    -- Old sharing protocols could create a scheduled route with neither a
    -- saved stop name nor a locally recorded path. It can only render as '?', and
    -- cannot be distinguished from transport false positives. Canonical
    -- routes are retained because their built-in names and paths identify
    -- them independently.
    local unnamed = 0
    for k, r in pairs(db.routes) do
      local named, recorded = false, false
      for _, d in pairs(r.docks or {}) do
        if endName(d) or (type(d.name) == "string" and d.name ~= "" and d.name ~= "?") then
          named = true
          break
        end
      end
      for _, p in pairs(r.paths or {}) do if type(p) == "table" and #p > 0 then recorded = true break end end
      if not named and not recorded and not next(r.own or {})
         and not DW:Builtin(r) and not DW.TramEnds(r) then
        db.routes[k] = nil
        unnamed = unnamed + 1
      end
    end
    if unnamed > 0 then dbg(("forgot %d unidentified shared route(s)"):format(unnamed)) end
    -- Before the detector distinguished long-distance routes from local
    -- moving platforms, elevators could be saved as one-instance routes.
    -- A route wholly inside the tram instance is valid only when its docks
    -- match the two opposite tunnel ends; same-end/cross-track copies are junk.
    local platforms = 0
    for k, r in pairs(db.routes) do
      local da, dbk = r.docks[r.a], r.docks[r.b]
      local invalidTram = da and dbk and da.i == dbk.i and MULTI[da.i] and not DW.TramEnds(r)
      local shortPlatform = da and dbk and da.i == dbk.i and not MULTI[da.i]
        and dist(da.x, da.y, dbk.x, dbk.y) < DW.MIN_NEW_ROUTE_DIST
      if not DW:Builtin(r) and (invalidTram or shortPlatform) then
        db.routes[k] = nil
        platforms = platforms + 1
      end
    end
    if platforms > 0 then dbg(("forgot %d local moving-platform/tram false route(s)"):format(platforms)) end
    removeTestRoutes() -- a /dw selftest route left behind by an earlier test build
    -- a "tram" route with one end outside the tunnel was someone walking off
    -- through the portal, not a real ride (saved or shared before 1.2.0)
    local stray = 0
    for k, r in pairs(db.routes) do
      local da, dbk = r.docks[r.a], r.docks[r.b]
      if da and dbk and da.i ~= dbk.i and (MULTI[da.i] or MULTI[dbk.i]) then
        db.routes[k] = nil
        stray = stray + 1
      end
    end
    if stray > 0 then dbg(("forgot %d route(s) that left the tram's tunnel"):format(stray)) end
    -- a route with one end out at sea (see midSea) was never a real route
    local sea = 0
    for k, r in pairs(db.routes) do
      local da, dbk = r.docks[r.a], r.docks[r.b]
      if (da and midSea(da.i, da.x, da.y)) or (dbk and midSea(dbk.i, dbk.x, dbk.y)) then
        db.routes[k] = nil
        sea = sea + 1
      end
    end
    if sea > 0 then dbg(("forgot %d route(s) with one end out at sea"):format(sea)) end
    -- teleport "routes" (see teleportRoute)
    local tele = 0
    for k, r in pairs(db.routes) do
      for _, x in ipairs({ r.a, r.b }) do
        local da, dbk = r.docks[x], r.docks[x == r.a and r.b or r.a]
        if db.routes[k] and da and dbk and teleportRoute(da.i, da.x, da.y, dbk.i, dbk.x, dbk.y, r.dur[x]) then
          db.routes[k] = nil
          tele = tele + 1
        end
      end
    end
    if tele > 0 then dbg(("forgot %d route(s) that ended away from the boat's dock"):format(tele)) end
    -- A shared-only copy may now match a built-in through a legacy dock alias,
    -- yet carry the old client's incorrect trip length. Do not replay that
    -- departure into the canonical schedule while merging duplicates.
    local offtrip = 0
    for k, r in pairs(db.routes) do
      local locallyRecorded = next(r.own or {}) ~= nil
      if not locallyRecorded then
        for _, p in pairs(r.paths or {}) do
          if type(p) == "table" and #p > 0 then locallyRecorded = true break end
        end
      end
      if not locallyRecorded then
        for _, x in ipairs({ r.a, r.b }) do
          local da, dbk = r.docks[x], r.docks[x == r.a and r.b or r.a]
          if db.routes[k] and da and dbk and tripOff(da.i, da.x, da.y, dbk.i, dbk.x, dbk.y, r.dur[x]) then
            db.routes[k] = nil
            offtrip = offtrip + 1
          end
        end
      end
    end
    if offtrip > 0 then dbg(("forgot %d shared route copy/copies with an incorrect trip time"):format(offtrip)) end
    DW:MergeMulti()
    DW:MergeDuplicates()
    -- boats that shuttle back and forth were sometimes taken for a circuit
    -- (two zeppelins from neighbouring towers): undo that (see twoWay)
    local undone = 0
    for _, r in pairs(db.routes) do
      if (r.noDep or r.prevLeg) and twoWay(r) then
        r.noDep, r.prevLeg = nil, nil
        undone = undone + 1
      end
    end
    if undone > 0 then dbg(("%d route(s) no longer taken for a circuit"):format(undone)) end
    DW:SeedBuiltins()
    -- copies of built-in routes from rides that left early (1.3.1)
    DW.RepairEarlyExits()
    DW.ShareDiag.safe(DW.ShareDiag.prune)
    DW:InferCircuits()
    DW:ApplyCircuits()
    for _, r in pairs(db.routes) do estimate(r) end -- re-check saved loop times
    DW:RegisterSharingPrefix()
    buildFrame()
    C_Timer.NewTicker(0.5, tick)
    C_Timer.NewTicker(1, perSecond)
    C_Timer.After(15, DW.JoinChannel) -- late, so General/Trade keep their numbers
    C_Timer.After(5,function()
      DW:AnnounceVersion()
      if IS_DEV and not DW.UpdatePublicDiscovery and DW.DevQueryCachedPeer then DW:DevQueryCachedPeer() end
    end)
    if DW.baseResetNote then
      DW.baseResetNote = nil
      C_Timer.After(6, function() dbg("baselines refreshed from the built-in times") end)
    end
    C_Timer.NewTicker(600, function() prunePeers() end)
    C_Timer.NewTicker(30, function() DW:CheckHeld() end)
    C_Timer.NewTicker(IS_DEV and 5 or 15,function()
      if IS_DEV and not DW.UpdatePublicDiscovery and not db.share then DW:CleanDevBridge() end
      if not db.share then
        if DW.StopPublicDiscovery then DW:StopPublicDiscovery() end
        return
      end
      if not DW:ChannelJoinSettled(GetTime()) then return end
      if IS_DEV and not DW.UpdatePublicDiscovery then
        if DW.DevQueryCachedPeer then DW:DevQueryCachedPeer() end
        DW.JoinChannel()
        return
      end
      DW.JoinChannel()
    end)
    DW:SetupMap()
    if DW.HookTooltips then DW.HookTooltips() end
    if DW.SetupMinimap then DW:SetupMinimap() end
    if DW.SetupRateLimitWarningFilter then DW:SetupRateLimitWarningFilter() end
    if DW.SetupOptions then DW:SetupOptions() end
    if DW.SetupFlights then DW:SetupFlights() end
    if DW.SetupCheck then DW:SetupCheck() end
    DW.EnsureFilter()
    if DW.APISetReady then DW:APISetReady() end
    if DW.SetupLDB then DW:SetupLDB() end
    if DW.RunAPICheck then DW:RunAPICheck() end
    if DW.StartPeerDiscovery then DW:StartPeerDiscovery() end
  elseif event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" or event == "ZONE_CHANGED_NEW_AREA" then
    DW.channelChangedAt = GetTime()
    DW.channelMissingSince, DW.channelJoinForced = nil, nil
    if event == "ZONE_CHANGED_NEW_AREA" and DW.SchedulePublicZoneRetry then DW:SchedulePublicZoneRetry() end
  elseif event == "LOADING_SCREEN_ENABLED" then
    DW.channelLoading = true
    if DW.RecordSharingTrace then DW:RecordSharingTrace("loading screen started") end
    if DW.ClearPublicLeaveRequests then DW:ClearPublicLeaveRequests() end
    DW.channelMissingSince, DW.channelJoinForced = nil, nil
    if ride and not MULTI[ride.i] then ride.measurementLoad = true end
    local stop = DW.lastArr and DW.lastArr.measurement
    if stop then stop.waitLoad = true end
    if #fixBuf > 0 and not fixDone and GetTime()-fixLastEv <= 3 then
      DW.fixTransfer = DW.Now()
      DW.fixBoundary = DW.fixBoundary or DW.fixTransfer
    end
  elseif event == "LOADING_SCREEN_DISABLED" then
    DW.channelLoading = nil
    DW.sharingScreenAt = GetTime()
    if DW.RecordSharingTrace then DW:RecordSharingTrace("loading screen ended") end
    DW.channelChangedAt = GetTime()
    if DW.SchedulePublicZoneRetry then DW:SchedulePublicZoneRetry() end
    if DW.fixBoundary then
      fixLastEv = GetTime()
      DW.fixSettles = GetTime() + 1
    end
  elseif event == "PLAYER_LOGOUT" and db then
    prunePeers()
    local stop = DW.lastArr
    db.resumeBoatMeasurement = stop and stop.measurement and stop or nil
    db.resumeSouthshore = DW.southshoreStop
    db.resumeFix = not fixDone and #fixBuf > 0 and GetTime() - fixLastEv <= 3
      and {at = DW.Now(), samples = fixBuf, boundary = DW.fixBoundary, transfer = DW.fixTransfer} or nil
  elseif event == "PLAYER_ENTERING_WORLD" then
    local initial = ...
    if db and not secret(initial) and initial == true and DW.ResetPublicJoinRefusals then DW:ResetPublicJoinRefusals() end
    DW.channelWorldAt = GetTime()
    if DW.RecordSharingTrace then DW:RecordSharingTrace("entered world") end
    if DW.SchedulePublicZoneRetry then DW:SchedulePublicZoneRetry() end
    DW.channelMissingSince, DW.channelJoinForced = nil, nil
    if db then
      DW.EnsureFilter()
      local boat = db.resumeBoatMeasurement
      db.resumeBoatMeasurement = nil
      if boat and boat.measurement and type(boat.t) == "number"
          and DW.Now() >= boat.t and DW.Now() - boat.t <= 300 then
        boat.measurement.reloaded = true
        DW.lastArr = boat
      end
      local stop = db.resumeSouthshore
      db.resumeSouthshore = nil
      if type(stop) == "table" and type(stop.at) == "number" and type(stop.boundary) == "number"
          and DW.Now() >= stop.at and DW.Now() - stop.at <= 90
          and type(stop.samples) == "table" and #stop.samples <= 64 then
        DW.southshoreStop = stop
      end
      local resume = db.resumeFix
      db.resumeFix = nil
      if resume and #fixBuf == 0 and type(resume.at) == "number"
         and DW.Now() >= resume.at - 1 and DW.Now() - resume.at <= 60
         and type(resume.samples) == "table" and #resume.samples <= 64 then
        fixBuf = resume.samples
        DW.fixBoundary = resume.boundary or resume.at
        DW.fixTransfer = resume.transfer
        DW.fixSettles = GetTime() + 1
        fixLastEv = GetTime()
      end
    end
    -- a loading screen mid-voyage (crossing between continents) is part of the ride
    if ride then
      ride.lastEv = GetTime()
      ride.crossed = true
    end
    -- ...and so is any aboard-anywhere fix already made for it
    if #fixBuf > 0 or fixDone then fixLastEv = GetTime() end
  elseif event == "CHAT_MSG_ADDON" and db then
    onAddonMessage(...)
  elseif event == "CHAT_MSG_SYSTEM" and db then
    if DW.RecordReportError then DW:RecordReportError(event,(...)) end
    onSystemMessage((...))
  elseif event == "UI_ERROR_MESSAGE" and DW.RecordReportError then
    local id, message = ...
    DW:RecordReportError(event,message,id)
  elseif event == "NAME_PLATE_UNIT_ADDED" then
    -- Layer inference is disabled on Forever.
  elseif event == "UPDATE_MOUSEOVER_UNIT" then
    -- Layer inference is disabled on Forever.
  elseif event == "PLAYER_TARGET_CHANGED" then
    -- Layer inference is disabled on Forever.
  elseif event == "ADDON_RESTRICTION_STATE_CHANGED" and db then
    local restriction, state = ...
    local chat = Enum and Enum.AddOnRestrictionType and Enum.AddOnRestrictionType.Chat
    local inactive = Enum and Enum.AddOnRestrictionState and Enum.AddOnRestrictionState.Inactive
    if chat and inactive and not secret(restriction) and not secret(state) and restriction == chat then
      if state ~= inactive then DW.rosterWasRestricted = true
      elseif DW.RequestRosterReconciliation then DW:RequestRosterReconciliation() end
    end
  elseif (event == "CHAT_MSG_CHANNEL_NOTICE" or event == "CHAT_MSG_CHANNEL_NOTICE_USER") and db then
    local notice = ...
    if secret(notice) or type(notice) ~= "string" then
      DW.omittedChannelNotices = (DW.omittedChannelNotices or 0) + 1
      if DW.RecordSharingTrace then DW:RecordSharingTrace(event, "unreadable notice omitted", true) end
      if DW.RequestRosterReconciliation then DW:RequestRosterReconciliation() end
      return
    end
    local displayName = select(4, ...)
    local slot = select(8, ...)
    local baseName = select(9, ...)
    local lineID = select(11, ...)
    if secret(displayName) or type(displayName) ~= "string" then displayName = nil
    else displayName = displayName:gsub("^%d+%.%s*", "") end
    if secret(slot) then slot = nil end
    if secret(baseName) then baseName = nil end
    if secret(lineID) then lineID = nil end
    if DW.RecordSharingTrace and (notice=="YOU_JOINED" or notice=="YOU_LEFT"
      or notice=="YOU_CHANGED" or notice=="YOU_KICKED" or notice=="BANNED_NOTICE") then
      DW:RecordSharingTrace("channel membership " .. notice, baseName or displayName, true)
    end
    if DW.PublicDiscoveryNotice then
      DW:PublicDiscoveryNotice(notice, displayName, baseName, slot, lineID)
    end
    DW:RecordChannelNotice(notice, baseName, displayName, slot)
    if (DW:IsSharingChannelName(baseName) or DW:IsSharingChannelName(displayName))
       and (notice == "YOU_CHANGED" or notice == "YOU_JOINED") then
      DW.channelMissingSince, DW.channelJoinForced = nil, nil
      local joined, wasReady = DW:ChannelJoined()
      if joined and wasReady then
        layerEpoch = layerEpoch + 1
        C_Timer.After(3, function() DW:Resync("channel") end)
      end
    end
  elseif event == "CHANNEL_ROSTER_UPDATE" then
    if DW.RecordSharingTrace then
      local row, count = ...
      local request = DW.rosterRequest
      DW:RecordSharingTrace("CHANNEL_ROSTER_UPDATE", ("row %s | count %s | %s"):format(
        not secret(row) and type(row) == "number" and tostring(row) or "unavailable",
        not secret(count) and type(count) == "number" and tostring(count) or "unavailable",
        request and request.active and ("request #" .. request.id) or "no active request"), true)
    end
    if DW.RunRosterScheduler then DW:RunRosterScheduler("CHANNEL_ROSTER_UPDATE") end
  elseif event == "CHAT_MSG_RESTRICTED" and DW.RecordChatRestricted then
    DW:RecordChatRestricted()
  elseif event == "CHANNEL_UI_UPDATE" and db and db.share then
    DW:QueueChannelMembershipCheck()
  end
end)

-- Allow at most one pending check. Its deadline is set by the first event,
-- so a steady stream cannot indefinitely postpone the next observation.
function DW:QueueChannelMembershipCheck()
  local changed = GetTime()
  if self.RecordSharingTrace then self:RecordSharingTrace("CHANNEL_UI_UPDATE", nil, true) end
  self.channelChangedAt = changed
  self.channelMissingSince, self.channelJoinForced = nil, nil
  if self.channelUICheck then
    self.channelUICheck.events = self.channelUICheck.events + 1
    return
  end
  local check = {events=1, deadline=changed+2.5}
  self.channelUICheck = check
  local function run()
    local now = GetTime()
    local due = math.min(DW.channelChangedAt+0.5, check.deadline)
    if now < due then C_Timer.After(due-now, run); return end
    DW.channelUICheck = nil
    if not (db and db.share) then return end
    local joined, slot, reason = DW:ChannelMembership()
    if DW.RecordSharingTrace then
      DW:RecordSharingTrace("channel membership check", ("%d updates | slot %d | %s"):format(check.events, slot, reason), true)
    end
    local observed = DW.channelChangedAt
    if joined then
      DW:ChannelJoined(joined)
      DW:NormalizeChannelOrder()
    elseif joined == false and DW.channelReadyAt then
      local settledAt = DW:ChannelSettleDeadline()
      if not settledAt then return end
      C_Timer.After(math.max(0, settledAt - now), function()
        if db and db.share and not DW.channelUICheck and DW.channelChangedAt == observed
           and DW:ChannelJoinSettled(GetTime()) and DW:ChannelMembership() == false then
          DW.JoinChannel(nil, nil, "channel UI")
        end
      end)
    end
  end
  C_Timer.After(0.5, run)
end

function DW:QueueTimingSnapshot(payload, target) send(payload, "WHISPER", target) end

