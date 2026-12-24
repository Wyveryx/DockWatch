-- Optional LibDataBroker display. DockWatch embeds no libraries: when an
-- installed display addon supplies LDB, this object is registered with it.

local ADDON, ns = ...
if ns.DISABLED then return end
local DW, L = ns.DW, ns.L
local object
local TRACKED = "|A:PetJournal-FavoritesIcon:12:12|a"

local function preferences()
  local db = DW.db
  return {
    showTrack = db.showTrack, etaMinimap = db.etaMinimap,
    allRoutes = db.minimap.allRoutes, thisMap = db.minimap.thisMap ~= false,
    factionShow = db.factionShow, hideLearning = db.hideLearning,
    favoriteDirection = db.favoriteDirection, familiarNames = db.familiarNames,
  }
end

local function endpointName(route, ep, prefs)
  return DW.View.EndpointName(ep and { place = ep.place, name = DW:Name(route, ep.dock) }, prefs)
end

local function countdown(info, now)
  return (info.approximate and "~" or "") .. DW.fmt(math.max(0, info.departsAt - now))
end

local function brokerText()
  if not DockWatchAPI.IsReady() then return "DockWatch" end
  local flight = DockWatchAPI.GetCurrentFlight and DockWatchAPI.GetCurrentFlight()
  if flight then
    return flight.arrivesIn and L["Flying to %s, arriving in %s"]:format(
      flight.toName or "?", DW.FlightDisplayTime(flight.arrivesIn))
      or L["Flying to %s (time unknown)"]:format(flight.toName or "?")
  end
  local prefs = preferences()
  local map = DW:BuildAPIIdentity()
  local ride = DockWatchAPI.GetCurrentRide()
  if ride then
    local dest = map.endpointById[ride.to]
    if ride.arrivesIn then
      local record = dest and map.routeById[dest.routeId]
      return L["Arriving at %s in %s"]:format(endpointName(record and record.route, dest, prefs), DW.fmt(ride.arrivesIn))
    end
    return "DockWatch"
  end

  local favorite = map.directionById[prefs.favoriteDirection]
  local now = DW.Now()
  if favorite then
    local route = map.routeById[favorite.routeId].route
    local info = DW:DepartureInfo(route, favorite.dock, now)
    if info.departsAt then
      return TRACKED .. " " .. L["At %s: "]:format(endpointName(route, favorite.from, prefs))
        .. L["departs for %s in %s"]:format(endpointName(route, favorite.to, prefs), countdown(info, now))
    end
  end

  local x, y, _, instance = UnitPosition("player")
  if DW.secret(x) or DW.secret(y) or DW.secret(instance) or not (x and y and instance) then
    return L["Not close to a dock"]
  end
  local zone = GetZoneText()
  if DW.secret(zone) then zone = nil end
  local wanted = prefs.factionShow or "mine"
  if wanted == "mine" then wanted = DW:MyFaction() or "all" end
  local best, bestRoute, bestDir, bestDistance, bestTime
  for _, rec in ipairs(map.routes) do
    local r = rec.route
    local faction = DW:RouteFaction(r)
    if wanted == "all" or faction == "both" or faction == wanted then
      for _, dir in ipairs(rec.directions) do
        local dock = r.docks[dir.dock]
        -- The marked Menethil approach is about 186 yards from this berth.
        local range = dir.id == "baradin-theramore:ab" and 186 or nil
        local distance = DW:NearbyDockDistance(dock, x, y, instance, zone, range)
        if distance and (not bestDistance or distance <= bestDistance) and DW:LeavesFrom(r, dir.dock) then
          local info = DW:DepartureInfo(r, dir.dock, now)
          local time = info.departsAt or math.huge
          if not bestDistance or distance < bestDistance or time < bestTime then
            best, bestRoute, bestDir, bestDistance, bestTime = info, r, dir, distance, time
          end
        end
      end
    end
  end
  if not best then return L["Not close to a dock"] end
  local dest = endpointName(bestRoute, bestDir.to, prefs)
  if not best.departsAt then return L["To %s: "]:format(dest) .. L["learning (ride it once more)"] end
  return L["departs for %s in %s"]:format(dest, countdown(best, now))
end

local function fillTooltip(tt)
  tt:AddLine("DockWatch")
  local lines = DW.View.MinimapLines(DockWatchAPI, preferences())
  local estimated = object and object.text and object.text:find("~%d")
  for _, row in ipairs(lines or {}) do
    tt:AddLine(row.text, row.r or 1, row.g or 1, row.b or 1)
    estimated = estimated or row.text:find("~%d")
  end
  if estimated then
    tt:AddLine(L["~ means estimated. Ride this route to confirm it."], 0.7, 0.7, 0.7, true)
  end
  tt:AddLine(" ")
  tt:AddLine(L["Click: options"], 0.6, 0.6, 0.6)
  local faction = DW.View.FactionLine(DockWatchAPI, preferences())
  tt:AddLine(faction.text, faction.r, faction.g, faction.b)
end

function DW:SetupLDB()
  if object or not _G.LibStub then return end
  local ok, ldb = pcall(_G.LibStub, "LibDataBroker-1.1", true)
  if not ok or not ldb then return end
  object = ldb:NewDataObject("DockWatch", {
    type = "data source",
    icon = "Interface\\Icons\\INV_Misc_PocketWatch_01",
    text = "DockWatch",
    OnTooltipShow = fillTooltip,
    OnClick = function(_, button)
      if button == "LeftButton" and DW.ToggleOptions then DW:ToggleOptions() end
      if button == "MiddleButton" then DW:CycleFactionDisplay() end
    end,
  })
  self:UpdateLDB()
end

function DW:UpdateLDB()
  if not object then return end
  local text = brokerText()
  if object.text ~= text then object.text = text end
end

-- Some displays load their embedded LibDataBroker after DockWatch. Retry as
-- later addons load so the integration remains optional and load-order safe.
local retry = CreateFrame("Frame")
retry:RegisterEvent("ADDON_LOADED")
retry:SetScript("OnEvent", function(self)
  DW:SetupLDB()
  if object then self:UnregisterAllEvents() end
end)
