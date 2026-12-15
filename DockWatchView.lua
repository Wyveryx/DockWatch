-- Pure display helpers shared by DockWatch's minimap tooltip and LDB object.
-- Route and time data comes only from DockWatchAPI snapshots. The second input
-- is a copied set of display preferences, never DockWatch's saved-data table.

local ADDON, ns = ...
if ns.DISABLED then return end
local DW, L = ns.DW, ns.L
local View = {}
DW.View = View
function View.EndpointName(endpoint, prefs)
  if DW.EndpointDisplayName then return DW:EndpointDisplayName(endpoint, prefs and prefs.familiarNames) end
  return endpoint and endpoint.name or "?"
end
local TRACKED = "|A:PetJournal-FavoritesIcon:12:12|a"

local function line(text, shade)
  shade = shade or 1
  return { text = text, r = shade, g = shade, b = shade }
end

local function timed(seconds, approximate)
  return "|cffffffff" .. (approximate and "~" or "") .. DW.fmt(math.max(0, seconds)) .. "|r"
end

local function timedFlight(seconds, approximate)
  local value = math.max(0, seconds)
  local text = DW.FlightDisplayTime and DW.FlightDisplayTime(value) or DW.fmt(value)
  return "|cffffffff" .. (approximate and "~" or "") .. text .. "|r"
end

local function indexes(routes)
  local byRoute, endpoint, direction = {}, {}, {}
  for _, route in ipairs(routes) do
    byRoute[route.id] = route
    for _, ep in ipairs(route.endpoints) do endpoint[ep.id] = ep end
    for _, dir in ipairs(route.directions) do direction[dir.id] = dir end
  end
  return byRoute, endpoint, direction
end

local function statusText(api, ep, dir, dest, dep)
  local now = api.Now()
  local arrivalAt = dep.departsAt and dir.wait and (dep.departsAt - dir.wait) or nil
  local tag = dep.laneName and (" |cffaaaaaa(" .. dep.laneName .. ")|r") or ""
  if dep.departsAt then
    local left = dep.departsAt - now
    if arrivalAt and arrivalAt > now and arrivalAt < dep.departsAt then
      return L["arrives %s, departs for %s %s"]:format(
        timed(arrivalAt - now, dep.approximate), dest, timed(left, dep.approximate)) .. tag,
        dep.departsAt
    end
    return L["departs for %s in %s"]:format(dest, timed(left, dep.approximate)) .. tag,
      dep.departsAt
  end
  if dep.confirmedAt then
    return L["last left %s ago (learning)"]:format(DW.fmtAgo(now - dep.confirmedAt))
  end
  return L["learning (ride it once more)"]
end

local function directionLines(api, ep, dir, dest, prefs)
  if not dir.departs then return {} end
  local deps = api.GetDepartures(dir.id, (prefs.showTrack ~= false and dir.lanes or 1)) or {}
  local out, lanes = {}, {}
  for _, dep in ipairs(deps) do
    local lane = prefs.showTrack ~= false and dep.lane or 0
    if not lanes[lane or 0] then
      lanes[lane or 0] = true
      local text, t = statusText(api, ep, dir, dest, dep)
      out[#out + 1] = { text = text, nextT = t, trip = dir.trip }
    end
  end
  table.sort(out, function(a, b) return (a.nextT or math.huge) < (b.nextT or math.huge) end)
  return out
end

local function factionVisible(route, prefs, context)
  local wanted = prefs.factionShow or "mine"
  if wanted == "mine" then wanted = context.faction or "all" end
  return wanted == "all" or route.faction == "both" or route.faction == wanted
end

local function favoriteLines(api, prefs, endpoints, directions)
  local id = prefs.favoriteDirection
  local dir = id and directions[id]
  if not dir then return end
  local ep, dest = endpoints[dir.from], endpoints[dir.to]
  if not ep then return end
  local out = {}
  for _, row in ipairs(directionLines(api, ep, dir, View.EndpointName(dest, prefs), prefs)) do
    out[#out + 1] = line(TRACKED .. " " .. L["At %s: "]:format(View.EndpointName(ep, prefs))
      .. row.text)
    if row.trip then out[#out + 1] = line("    " .. L["trip takes %s"]:format(DW.fmt(row.trip)), 0.7) end
  end
  return #out > 0 and out or nil
end

function View.MinimapLines(api, prefs)
  local flight = api.GetCurrentFlight and api.GetCurrentFlight()
  if flight then
    return { line(flight.arrivesIn and L["Flying to %s, arriving in %s"]:format(
      flight.toName or "?", timedFlight(flight.arrivesIn, flight.approximate))
      or L["Flying to %s (time unknown)"]:format(flight.toName or "?")) }
  end
  local routes, err = api.GetRoutes()
  if not routes then return {}, err end
  local context = api.GetPlayerContext()
  local byRoute, endpoints, directions = indexes(routes)
  local out = {}

  if context.riding and #context.atEndpoints == 0 then
    local ride = api.GetCurrentRide()
    if ride and prefs.etaMinimap ~= false and ride.arrivesIn then
      local to = endpoints[ride.to]
      out[#out + 1] = line(L["Arriving at %s in %s"]:format(
        View.EndpointName(to, prefs), "|cffffffff" .. DW.fmt(ride.arrivesIn) .. "|r"))
      return out
    end
    out[#out + 1] = line(prefs.etaMinimap ~= false and L["Aboard: this route isn't known yet."]
      or L["Arrival countdown is off (see options: While aboard)."], 0.7)
    return out
  end


  local favorite = favoriteLines(api, prefs, endpoints, directions)
  if favorite then return favorite end

  if #context.atEndpoints > 0 then
    for _, endpointId in ipairs(context.atEndpoints) do
      local ep = endpoints[endpointId]
      local route = ep and byRoute[ep.routeId]
      if route then
        for _, dir in ipairs(route.directions) do
          if dir.from == endpointId then
            local dest = endpoints[dir.to]
            for _, row in ipairs(directionLines(api, ep, dir, View.EndpointName(dest, prefs), prefs)) do
              out[#out + 1] = line(L["To %s: "]:format(View.EndpointName(dest, prefs)) .. row.text)
              if row.trip then out[#out + 1] = line("    " .. L["trip takes %s"]:format(DW.fmt(row.trip)), 0.7) end
            end
          end
        end
      end
    end
    if #out > 0 then return out end
  end

  if not prefs.allRoutes then return { line(L["Not at a known dock."], 0.7) } end

  local listed = {}
  for _, route in ipairs(routes) do
    if factionVisible(route, prefs, context) then
      for _, dir in ipairs(route.directions) do
        local ep, dest = endpoints[dir.from], endpoints[dir.to]
        local sameMap = not prefs.thisMap or not context.instanceId
          or (ep and ep.position and ep.position.instanceId == context.instanceId)
        if sameMap and ep then
          for _, row in ipairs(directionLines(api, ep, dir, View.EndpointName(dest, prefs), prefs)) do
            if prefs.hideLearning == false or row.nextT then
              listed[#listed + 1] = { name = View.EndpointName(ep, prefs), t = row.nextT or math.huge,
                text = L["At %s: "]:format(View.EndpointName(ep, prefs)) .. row.text }
            end
          end
        end
      end
    end
  end
  table.sort(listed, function(a, b) return a.name == b.name and a.t < b.t or a.name < b.name end)
  if #listed == 0 then
    out[#out + 1] = line(#routes > 0 and L["No known routes where you are."]
      or L["No routes yet. Ride a boat to teach it one."], 0.7)
  end
  for n = 1, math.min(#listed, 14) do out[#out + 1] = line(listed[n].text) end
  return out
end

function View.FactionLine(api, prefs)
  local context = api.GetPlayerContext()
  local fs = prefs.factionShow or "mine"
  if fs == "mine" then fs = context and context.faction or "all" end
  local who = (fs == "Horde" and (FACTION_HORDE or L["Horde"]))
    or (fs == "Alliance" and (FACTION_ALLIANCE or L["Alliance"])) or L["Both factions"]
  return line(L["Middle-click: Alliance, Horde or both"] .. " |cffffffff(" .. who .. ")|r", 0.6)
end
