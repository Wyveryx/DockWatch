-- DockWatch world map layer: a pin at each dock with a countdown, and a
-- moving pin for each transport that's underway. Draws its own frames on
-- top of the map canvas instead of using Blizzard's pin system.

local ADDON, ns = ...
if ns.DISABLED then return end
local DW = ns.DW
local L = ns.L
local HolidayIcons = ns.HolidayIcons
local DOCK_ICON = "Interface\\Icons\\INV_Misc_PocketWatch_01"
local TRAM_ICON = "Interface\\Icons\\INV_Misc_Spyglass_02" -- the Deeprun Tram
local MEDIA = "Interface\\AddOns\\" .. ADDON .. "\\Media\\" -- follows the folder (DockWatchDev too)
local SHIP_ICON = MEDIA .. "Alliance_Ship_Icon"
local ZEPP_ICON = MEDIA .. "Horde_Zeppelin_Icon"
local DOCK_SIZE, BOAT_SIZE, TRAM_SIZE = 22, 36, 20

local canvas, overlay, driver, overlayBaseLevel
local active, spare = {}, {}
local pinGeneration = 0
local pinBuild, pinBuildIndex
local lastMap, elapsed = nil, 0

-- What kind of map a map ID is, and which world it's part of (cached).
local mapKinds = {}
local ZONE = (Enum and Enum.UIMapType and Enum.UIMapType.Zone) or 3

-- OpenMap keeps Blizzard's canvas but lets it show the whole stitched world.
-- Its API returns positions in that canvas's coordinate space, including
-- points beyond the host map's 0..1 rectangle.  Keep this path completely
-- conditional so installing OpenMap does not alter any other map.
local function openMapStitched()
  return OpenMapAPI and OpenMapAPI.IsStitched and OpenMapAPI.IsStitched()
end

local function openMapProject(i, x, y)
  if not openMapStitched() or not OpenMapAPI.CanvasFromWorldPos then return end
  return OpenMapAPI.CanvasFromWorldPos(i, x, y)
end

-- At the whole-world view the overlay is compact; it grows smoothly as the
-- player zooms in. Window sizing also applies to ordinary World Maps.
local function mapVisualScale()
  local windowScale = 1
  if DW.db and DW.db.mapPinAutoScale ~= false and overlay then
    local width = overlay:GetWidth()
    if width and width > 0 then
      windowScale = math.max(0.65, math.min(1, width / 1000))
    end
  end
  if not openMapStitched() or not OpenMapAPI.GetView then return windowScale end
  local _, _, zoom = OpenMapAPI.GetView()
  if not zoom or zoom <= 0 then return windowScale end
  local log2 = math.log(zoom) / math.log(2)
  return windowScale * math.max(0.72, math.min(1.25, 0.72 + 0.14 * log2))
end

-- User marker scales compose with OpenMap's zoom-dependent visual scale.
-- Icon sizing is independent of countdown text; fan-out uses map scale.
local function pinVisualScale(p, mapScale)
  local scale = mapScale or mapVisualScale()
  if HolidayIcons:AppliesTo(p.timerVehicle) then
    return HolidayIcons:DockSize(scale) / p.baseSize
  end
  if p.timerVehicle then
    return DW:DockTimerScale(scale, p.timerVehicle == "tram")
  end
  if HolidayIcons:UsesSleigh(p.movingVehicle) then
    return HolidayIcons:SleighSize(scale) / p.baseSize
  end
  return DW:TransportIconScale(scale, not p.movingVehicle)
end
local function mapKind(mapID)
  local m = mapKinds[mapID]
  if not m then
    m = {}
    local info = C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
    m.kind = info and info.mapType
    if C_Map.GetWorldPosFromMapPos and CreateVector2D then
      local ok, inst = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(0.5, 0.5))
      if ok and type(inst) == "number" then m.inst = inst end
    end
    mapKinds[mapID] = m
  end
  return m
end

-- Boats and zeppelins only belong on world, continent and zone maps. Some
-- dungeon maps (e.g. Forever's newer ones) answer for positions out in the
-- world, which put every dock in the game on top of the dungeon.
local WORLD = (Enum and Enum.UIMapType and Enum.UIMapType.World) or 1

-- One world-position vector, reused for every lookup (the map asks for
-- positions many times a second; a new one each time is a lot of garbage).
local vec
local function worldVec(x, y)
  if vec and vec.SetXY then vec:SetXY(x, y) else vec = CreateVector2D(x, y) end
  return vec
end

local function rawPos(i, x, y, mapID)
  local ok, _, pos = pcall(C_Map.GetMapPosFromWorldPos, i, worldVec(x, y), mapID)
  if ok and pos then
    local mx, my = pos:GetXY()
    if mx and mx >= 0 and mx <= 1 and my >= 0 and my <= 1 then return mx, my end
  end
end

-- A continent or zone map covers one world only. If docks from two worlds
-- (say Kalimdor and the Eastern Kingdoms) both land on it, the map isn't
-- real for our purposes, whatever kind it says it is. Rechecked whenever the
-- map changes or a route is learned.
local spanStamp = 0
local function spansWorlds(mapID, m)
  if m.spanStamp ~= spanStamp then
    local seen, n = {}, 0
    for _, r in pairs(DW.db and DW.db.routes or {}) do
      for _, d in pairs(r.docks) do
        if d.i and not seen[d.i] and not DW:IsMultiInstance(d.i) and rawPos(d.i, d.x, d.y, mapID) then
          seen[d.i], n = true, n + 1
        end
      end
    end
    m.spans, m.spanStamp = n > 1, spanStamp
  end
  return m.spans
end

-- Inside a dungeon, raid or battleground, nothing goes on the world map:
-- whatever map WoW opens to in there (the dungeon's own, its floors, or the
-- zone or continent outside) isn't a place you can catch a boat from. The
-- Deeprun Tram isn't a dungeon, but check its instance anyway.
local function inDungeon()
  local inside, kind = IsInInstance()
  if not inside or kind == "none" then return false end
  local _, _, _, inst = UnitPosition("player")
  if inst and not DW.secret(inst) and DW:IsMultiInstance(inst) then return false end
  return true
end

local function mapAllowed(i, mapID)
  if inDungeon() then return false end
  if DW:IsMultiInstance(i) then return true end -- the tram has its own map
  local m = mapKind(mapID)
  if m.inst and m.inst ~= i and (m.kind or ZONE) > WORLD then
    return false -- a continent, zone or dungeon map of another world
  end
  if not m.kind or m.kind > ZONE then return false end -- dungeon, micro, orphan or unknown map
  if m.kind > WORLD and spansWorlds(mapID, m) then return false end
  return true
end

local function project(i, x, y, mapID)
  if openMapStitched() then return openMapProject(i, x, y) end
  if not mapAllowed(i, mapID) then return end
  return rawPos(i, x, y, mapID)
end

-- OpenMap positions may legitimately lie outside 0..1; translate one into
-- the scroll container and keep it only when the player can currently see it.
-- On every other map, project() already means "on this map".
local function visibleProject(i, x, y, mapID)
  local mx, my = project(i, x, y, mapID)
  if not mx or not openMapStitched() then return mx, my end
  if not (canvas and overlay) then return end
  local W, H = canvas:GetWidth(), canvas:GetHeight()
  local cl, ct = canvas:GetLeft(), canvas:GetTop()
  local ol, ot = overlay:GetLeft(), overlay:GetTop()
  local ce, oe = canvas:GetEffectiveScale(), overlay:GetEffectiveScale()
  local ow, oh = overlay:GetWidth(), overlay:GetHeight()
  if not (W and W > 0 and H and cl and ct and ol and ot and ce and oe and oe > 0 and ow and oh) then return end
  local k = ce / oe
  local px, py = (cl + mx * W) * k - ol, (ct - my * H) * k - ot
  if px >= 0 and px <= ow and -py >= 0 and -py <= oh then return mx, my end
end

-- Entrance markers are map positions, not docks inside instance 369.
-- Stitched maps keep a host map ID while displaying other city maps too.
local function tramEntrancePos(entrance, mapID)
  if inDungeon() then return end
  if openMapStitched() and OpenMapAPI.WorldFromMap and OpenMapAPI.MapFromWorld then
    local u, v = OpenMapAPI.WorldFromMap(entrance.mapID, entrance.x, entrance.y)
    if u then return OpenMapAPI.MapFromWorld(mapID, u, v) end
    return
  end
  if mapID == entrance.mapID then return entrance.x, entrance.y end
  local m = mapKind(mapID)
  if not m.kind or m.kind > ZONE then return end
  if C_Map.GetMapRectOnMap then
    local ok, left, right, top, bottom = pcall(C_Map.GetMapRectOnMap, entrance.mapID, mapID)
    if ok and left and right and top and bottom and right > left and bottom > top then
      local x, y = left + entrance.x * (right - left), top + entrance.y * (bottom - top)
      if x >= 0 and x <= 1 and y >= 0 and y <= 1 then return x, y end
    end
  end
end

local function nextArrival(r, dock, now) return DW:NextArrival(r, dock, now) end

-- defined with the route lines further down
local boatMapPos, boatMapOK, worldMapOf
local DEFAULT_WAIT = 60 -- seconds a boat sits at the dock, if not learned yet

---------------------------------------------------------------------------
-- tooltip
---------------------------------------------------------------------------
-- The detailed lines for a dock: what its clock pin shows, and what
-- map-addon icons (MapUtils, HandyNotes...) show for each route from there.
-- Entries: { l = left, r = right, grey = bool } or { line = text, c = 0-1 grey }.
function DW:TipRows(r, from, now)
  local out = {}
  if not r.tramTrack and self.TramEnds(r) and self.db.showTrack ~= false then
    for _, clock in ipairs(self:StatusLines(r, from, now)) do
      out[#out+1]={line=clock.lane,c=1}
      local rail=self:TramTrack(r,clock.laneIndex)
      for _,row in ipairs(self:TipRows(rail,from,now)) do out[#out+1]=row end
    end
    return out
  end
  local simple = DW.db.simpleTooltips == true
  local to = DW:DisplayName(r, DW:Other(r, from))
  local function row(l, rt, grey) out[#out + 1] = { l = l, r = rt, grey = grey } end
  local function line(t, c) out[#out + 1] = { line = t, c = c or 1 } end
  local info = DW:DepartureInfo(r, from, now)
  local nextT, last = info.departsAt, info.confirmedAt
  local function timeText(seconds)
    return (info.approximate and "~" or "") .. DW.fmt(seconds)
  end
  if nextT then
    row(L["Departs in"], timeText(nextT - now))
    local lane = not r.tramTrack and not simple and DW.db.showTrack ~= false and DW:LaneAt(r, from, nextT)
    if lane then row(L["Track"], lane) end
    local tripRoute = info.tramTrack and DW:TramTrack(r, info.tramTrack) or r
    if tripRoute.dur[from] then
      row(L["Arrives at %s in"]:format(to), timeText(nextT + tripRoute.dur[from] - now))
    end
  elseif simple then
    row(L["Departs in"], "?")
  elseif last then
    line(L["last left %s ago"]:format(DW.fmtAgo(now - last)))
  else
    line(L["No departures seen from here yet"])
  end
  local arr = nextArrival(r, from, now)
  local arrival = DW:ArrivalInfo(r, from, now)
  if arr then row(L["Next arrival here in"],
    (arrival and arrival.departure.approximate and "~" or "") .. DW.fmt(arr - now)) end
  if simple then return out end
  if r.dur[from] then row(L["Trip time"], DW.fmt(r.dur[from]), true) end
  if r.period then
    row(L["Loop time"], DW.fmt(r.period), true)
  else
    line(L["Loop time unknown: needs another sighting"], 0.7)
  end
  if last then
    local age = now - last
    local elapsed = DW.fmtAgo(age)
    if age < 3600 and not DW.TramEnds(r) then
      elapsed = L["%dm"]:format(math.max(0, math.floor(age / 60)))
    end
    row(info.approximate and L["Last observation"] or L["Last confirmed"], L["%s ago"]:format(elapsed), true)
  end
  return out
end

-- add TipRows entries to a tooltip
local function addTipRows(tt, rows)
  for _, e in ipairs(rows) do
    if e.line then
      tt:AddLine(e.line, e.c, e.c, e.c)
    else
      local c = e.grey and 0.7 or 1
      tt:AddDoubleLine(e.l, e.r, c, c, c, c, c, c)
    end
  end
end

local function hasEstimatedTime(rows)
  for _, row in ipairs(rows) do
    if (row.r or row.line or ""):find("~%d") then return true end
  end
  return false
end

local function addEstimateHelp(tt)
  tt:AddLine(L["~ means estimated. Ride this route to confirm it."], 0.7, 0.7, 0.7, true)
end

local function showTip(pin)
  local r, from = pin.route, pin.from
  if pin.kind == "tramEntrance" then
    GameTooltip:SetOwner(pin, "ANCHOR_RIGHT")
    local entrance = pin.entrance
    GameTooltip:AddLine(L["Deeprun Tram"] .. " - " .. L[entrance.city])
    r, from = DW:TramEntranceRoute(entrance)
    if r and from then
      GameTooltip:AddLine(L["%s to %s"]:format(DW:DisplayName(r, from), DW:DisplayName(r, DW:Other(r, from))))
      local rows = DW:TipRows(r, from, DW.Now())
      addTipRows(GameTooltip, rows)
      if hasEstimatedTime(rows) then addEstimateHelp(GameTooltip) end
    else
      GameTooltip:AddLine(L["No departures seen from here yet"], 0.7, 0.7, 0.7)
    end
    if not DW.db.simpleTooltips then
      GameTooltip:AddLine(L["Times are departures from the platform inside the tram instance."], 0.7, 0.7, 0.7, true)
    end
    GameTooltip:Show()
    return
  end
  if not (r and from) then return end
  local fromName, to = DW:DisplayName(r, from), DW:DisplayName(r, DW:Other(r, from))
  local now = DW.Now()
  GameTooltip:SetOwner(pin, "ANCHOR_RIGHT")

  local estimated = pin.shownApproximate and pin.shownS and pin.shownS >= 0
  if pin.kind == "dock" then
    GameTooltip:AddLine(L["%s to %s"]:format(fromName, to))
    local rows = DW:TipRows(r, from, now)
    addTipRows(GameTooltip, rows)
    estimated = estimated or hasEstimatedTime(rows)
  elseif pin.docked then
    GameTooltip:AddLine(L["Docked at %s"]:format(fromName))
    GameTooltip:AddDoubleLine(L["Departs for %s in"]:format(to), DW.fmt(pin.docked - now), 1, 1, 1, 1, 1, 1)
  else
    GameTooltip:AddLine(L["Heading to %s"]:format(to))
    local e = DW:TransitElapsed(r, from, now)
    if e and r.dur[from] then
      local c = 1
      GameTooltip:AddDoubleLine(L["Arrives in"], DW.fmt(r.dur[from] - e), c, c, c, c, c, c)
    end
  end
  if pin.kind == "dock" and not DW.db.simpleTooltips then
    local tracked = pin.favoriteId and DW.db.favoriteDirection == pin.favoriteId
    GameTooltip:AddLine(tracked and "Click to stop tracking" or "Click to track this route", 0.25, 0.85, 1)
  end
  if estimated then addEstimateHelp(GameTooltip) end
  GameTooltip:Show()
end

---------------------------------------------------------------------------
-- pins
---------------------------------------------------------------------------
local function pinDirectionId(r, from)
  local rec = DW:APIIdentityForRoute(r)
  if not rec then return end
  for _, dir in ipairs(rec.directions or {}) do
    if dir.dock == from then return dir.id end
  end
end

-- Only the tracked dock needs the favorite texture. Pooled pins retain
-- any texture they already have so switching favorites remains cheap.
local function setFavoriteGlow(p, tracked)
  if tracked and not p.glow then
    p.glow = p:CreateTexture(nil, "OVERLAY", nil, 2)
    p.glow:SetAtlas("PetJournal-FavoritesIcon")
    p.glow:SetDesaturated(true)
    p.glow:SetVertexColor(0.05, 0.8, 1, 1)
    local size = 18 * (p.glowScale or 1)
    p.glow:SetSize(size, size)
    p.glow:SetPoint("CENTER", p, "TOPRIGHT", 2, 2)
  end
  if p.glow then p.glow:SetShown(tracked and true or false) end
end

local function refreshFavoritePins()
  for _, p in ipairs(active) do
    local tracked = p.kind == "dock" and p.favoriteId and DW.db.favoriteDirection == p.favoriteId
    setFavoriteGlow(p, tracked)
  end
end

-- Compare the actual settings so pooled and newly created vehicle pins always
-- pick up the selected font, even when no options-change revision was recorded.
function DW:MapCountdownSize(moving, seasonal)
  local normalKey = moving and "mapMovingCountdownSize" or "mapDockCountdownSize"
  local holidayKey = moving and "holidaySleighCountdownSize" or "holidayDockCountdownSize"
  local key = seasonal and holidayKey or normalKey
  local db = self.db
  local size = tonumber(db[key]) or tonumber(db[normalKey]) or tonumber(db.mapLabelFontSize) or 13
  return math.floor(math.max(8, math.min(24, size)) + 0.5), key
end

function DW:StyleMapCountdown(pin)
  local settings = self.db
  local holiday = HolidayIcons:AppliesTo(pin.timerVehicle) or HolidayIcons:UsesSleigh(pin.movingVehicle)
  local size = self:MapCountdownSize(not pin.timerVehicle, holiday)
  if pin.countdownFont ~= settings.mapLabelFont
      or pin.countdownSize ~= size
      or pin.countdownOutline ~= settings.mapLabelOutline then
    self:StyleWindowText(pin.label, "mapLabel", nil, size)
    pin.countdownFont = settings.mapLabelFont
    pin.countdownSize = size
    pin.countdownOutline = settings.mapLabelOutline
  end
end

local function styleMovingIcon(p)
  local texture, rotation = p.normalTexture, 0
  if HolidayIcons:UsesSleigh(p.movingVehicle) then
    texture, rotation, p.sleighLeft = HolidayIcons:SleighDirection(p.travelDX, p.travelDY, p.sleighLeft)
  elseif p.travelDX then
    rotation = math.atan2(-p.travelDY, p.travelDX) + math.pi / 2
  end
  if p.appliedTexture ~= texture then
    p.appliedTexture, p.appliedRotation = texture, nil
    if p.normalTrim then p.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92) else p.icon:SetTexCoord(0, 1, 0, 1) end
    if not p.icon:SetTexture(texture) then p.icon:SetColorTexture(0.2, 0.8, 1) end
    if p.dockTimerOutline then for _, outline in ipairs(p.dockTimerOutline) do outline:Hide() end end
  end
  if p.icon.SetRotation and p.appliedRotation ~= rotation then
    p.icon:SetRotation(rotation)
    p.appliedRotation = rotation
  end
end

local function stylePinIcon(p, size)
  if not p.timerVehicle then return styleMovingIcon(p) end
  local style = HolidayIcons:AppliesTo(p.timerVehicle) and HolidayIcons.style or DW:DockTimerStyle(p.timerVehicle)
  DW:StyleDockTimerIcon(p, p.icon, style, size)
end

local function setMovingHeading(p, dx, dy)
  p.travelDX, p.travelDY = dx, dy
  styleMovingIcon(p)
end

local function stylePinSize(p, visual)
  local size = (p.baseSize or DOCK_SIZE) * visual
  if p:GetWidth() ~= size then
    p:SetSize(size, size)
  end
  if p.kind == "dock" and p.glowScale ~= visual then
    p.glowScale = visual
    if p.glow then p.glow:SetSize(18 * visual, 18 * visual) end
  end
  stylePinIcon(p, size)
  -- Each icon and its countdown are one visual marker.
  DW:StyleMapCountdown(p)
end

local function getPin()
  local p = table.remove(spare)
  if not p then
    p = CreateFrame("Frame", nil, overlay)
    p.isDockWatch = true -- our own pin: the map-addon tooltip hook leaves it alone
    p:EnableMouse(true)
    if p.SetMouseClickEnabled then p:SetMouseClickEnabled(false) end -- clicks go to the map
    p.label = p:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    p.label:SetPoint("TOP", p, "BOTTOM", 0, -1)
    p:SetScript("OnEnter", showTip)
    p:SetScript("OnLeave", GameTooltip_Hide)
    p:SetScript("OnMouseUp", function(self, button)
      if button ~= "LeftButton" or self.kind ~= "dock" or not self.favoriteId then return end
      if DW.db.favoriteDirection == self.favoriteId then
        DW.db.favoriteDirection = false
      else
        DW.db.favoriteDirection = self.favoriteId
      end
      refreshFavoritePins()
      if DW.UpdateMinimap then DW:UpdateMinimap(DW.minimapRows) end
      if DW.UpdateLDB then DW:UpdateLDB() end
      if GameTooltip:GetOwner() == self then showTip(self) end
    end)
  end
  if p.tramCanvas then
    p:SetParent(overlay)
    p:SetScale(1)
    p.tramCanvas, p.tramCanvasScale = nil, nil
  end
  p.pinAnchor = nil
  p:SetFrameLevel(overlay:GetFrameLevel() + 10)
  return p
end

-- What a pin looks like: the clock at docks; for something underway, what
-- it really is for built-in routes (Valanaar's Horde boat is a ship), else
-- the zeppelin on Horde routes and the ship on Alliance and neutral ones;
-- the old spyglass for the Deeprun Tram. Stock icons get their border trimmed.
local function pinLook(kind, r)
  if kind == "dock" then return DOCK_ICON, DOCK_SIZE, true end
  local d = r.docks[r.a]
  if d and DW:IsMultiInstance(d.i) then return TRAM_ICON, TRAM_SIZE, true end
  local e = DW:Builtin(r)
  if e and e.vehicle == "ship" then return SHIP_ICON, BOAT_SIZE, false, "ship" end
  if e and e.vehicle == "zeppelin" then return ZEPP_ICON, BOAT_SIZE, false, "zeppelin" end
  if DW:RouteFaction(r) == "Horde" then return ZEPP_ICON, BOAT_SIZE, false, "zeppelin" end
  return SHIP_ICON, BOAT_SIZE, false, "ship"
end

-- set a pin's countdown; the text is only rebuilt when the second shown
-- changes (this runs ten times a second)
local function setLabel(p, secs, gold, approximate)
  local s = secs and math.max(0, math.floor(secs + 0.5)) or -1
  if p.shownS ~= s or p.shownApproximate ~= approximate then
    p.shownS, p.shownApproximate = s, approximate
    p.label:SetText(secs and ((approximate and "~" or "") .. DW.fmt(secs)) or "?")
  end
  if p.shownGold ~= gold then
    p.shownGold = gold
    if gold then p.label:SetTextColor(1, 0.82, 0) else p.label:SetTextColor(1, 1, 1) end
  end
end

local function addPin(kind, r, from, entrance, mapScale)
  local p = getPin()
  p.kind, p.route, p.from, p.entrance = kind, r, from, entrance
  p.tipSecond = nil
  p.dockTimerAppearance = nil
  local stationary = kind == "dock" or kind == "tramEntrance"
  if stationary then
    if not p.stationaryIcon then
      p.stationaryIcon = p:CreateTexture(nil, "ARTWORK", nil, 1)
      p.stationaryIcon:SetAllPoints()
    end
    p.icon = p.stationaryIcon
    if p.vehicleIcon then p.vehicleIcon:Hide() end
  else
    if not p.vehicleIcon then
      p.vehicleIcon = p:CreateTexture(nil, "ARTWORK", nil, 1)
      p.vehicleIcon:SetAllPoints()
    end
    if p.stationaryIcon then p.stationaryIcon:Hide() end
    p.icon = p.vehicleIcon
    if p.icon.SetRotation then p.icon:SetRotation(0) end
  end
  p.icon:Show()
  p.favoriteId = kind == "dock" and pinDirectionId(r, from) or nil
  if p.SetMouseClickEnabled then p:SetMouseClickEnabled(kind == "dock") end
  -- dock clocks above boats and zeppelins (which sit above the route lines),
  -- so a boat waiting at its dock never covers the clock or its tooltip.
  -- Set from the overlay's level every time, so it never creeps upward.
  if kind == "dock" then p:SetFrameLevel(overlay:GetFrameLevel() + 12) end
  p.timerVehicle, p.movingVehicle, p.appliedTexture = nil, nil, nil
  p.travelDX, p.travelDY, p.sleighLeft, p.appliedRotation = nil, nil, nil, nil
  if stationary then
    p.timerVehicle, p.baseSize = entrance and "tram" or DW:DockTimerVehicle(r), DOCK_SIZE
  else
    p.normalTexture, p.baseSize, p.normalTrim, p.movingVehicle = pinLook(kind, r)
  end
  local visual = pinVisualScale(p, mapScale)
  DW:StyleMapCountdown(p)
  local size = p.baseSize * visual
  p:SetSize(size, size)
  p.shownS, p.shownGold = nil, nil
  p.label:SetTextColor(1, 1, 1)
  p.label:Show() -- (a reused pin may have had its countdown hidden)
  stylePinIcon(p, size)
  if entrance then p.label:Hide() end
  if kind == "dock" then p.glowScale = visual end
  if p.glow then p.glow:SetSize(18 * visual, 18 * visual) end
  setFavoriteGlow(p, p.favoriteId and DW.db.favoriteDirection == p.favoriteId)
  active[#active + 1] = p
end

-- Keep cold frame creation within a small slice of each visible frame.
-- Subsequent layout changes reuse the pool through the normal rebuild.
local PIN_BATCH_LIMIT, PIN_BATCH_MS = 8, 1.5

local function buildPinBatch(mapScale)
  local clock = debugprofilestop
  local started = clock and clock()
  local limit = math.min(#pinBuild, pinBuildIndex + PIN_BATCH_LIMIT - 1)
  for i = pinBuildIndex, limit do
    local item = pinBuild[i]
    addPin(item.kind, item.route, item.from, item.entrance, mapScale)
    pinBuildIndex = i + 1
    if started and clock() - started >= PIN_BATCH_MS then break end
  end
  if pinBuildIndex > #pinBuild then pinBuild, pinBuildIndex = nil, nil end
end

local function rebuild(mapScale, stage)
  pinGeneration = pinGeneration + 1
  pinBuild, pinBuildIndex = nil, nil
  for i = #active, 1, -1 do
    local p = active[i]
    p:Hide()
    if p.ptr then p.ptr:Hide() end
    p.route, p.from = nil, nil
    p.favoriteId = nil
    if p.glow then p.glow:Hide() end
    spare[#spare + 1] = p
    active[i] = nil
  end
  if not DW.db or (not DW.db.pins and not DW.db.dockPins) then return end
  local queued = stage and {} or nil
  local function add(kind, route, from, entrance)
    if queued then queued[#queued + 1] = { kind = kind, route = route, from = from, entrance = entrance }
    else addPin(kind, route, from, entrance, mapScale) end
  end
  local now = DW.Now()
  for _, r in pairs(DW.db.routes) do
    if not DW:ShowForFaction(r) then
      -- the other faction's route: no pins
    else
    if DW.db.dockPins then
      for name in pairs(r.docks) do
        -- A clock with no departure to count down conveys only "?" and can
        -- multiply across newly learned or reset routes. Learning remains
        -- visible in the route lists; put the map clock back as soon as a
        -- usable schedule is learned (AddDeparture refreshes the map).
        if DW:LeavesFrom(r, name) and DW:NextDeparture(r, name, now) then
          add("dock", r, name)
        end
      end
    end
    -- your own recorded paths, plus built-in ones for routes you haven't ridden
    local seen = {}
    if DW.db.pins then
    for from in pairs(r.paths) do seen[from] = true add("ship", r, from) end
    for _, from in ipairs({ r.a, r.b }) do
      if not seen[from] and DW:GetPath(r, from) then add("ship", r, from) end
    end
    end
    end
  end
  if DW.db.dockPins and DW:ShowTramEntrances() then
    for _, entrance in ipairs(DW:TramEntrances()) do add("tramEntrance", nil, nil, entrance) end
  end
  if queued and #queued > 0 then pinBuild, pinBuildIndex = queued, 1 end
end

-- Clocks for docks a few steps apart land on top of each other on the world
-- and continent maps (Tirisfal's two towers, Menethil's two piers...). There
-- they're fanned out in a small ring, each with a thin line pointing back to
-- its real dock. Zone maps are big enough for most docks, so there only
-- clocks that really overlap (Grom'gol's two zeppelins) are fanned out, and
-- every other clock stays exactly on its dock.
local FAN_NEAR = 26 -- pixels: closer than this counts as overlapping
local fanVis, fanCl, fanSeen = {}, {}, {}
-- Which dock clocks are on the map this update (route -> dock -> update
-- number). A boat waiting at its dock shows the same departure time as that
-- dock's clock right above it, so while the clock is showing, the boat's own
-- gold countdown is hidden; it comes back the moment the boat sets off.
local clockSeen, clockStamp = setmetatable({}, { __mode = "k" }), 0
local function pointer(p)
  if not p.ptr and overlay.CreateLine then
    p.ptr = overlay:CreateLine(nil, "ARTWORK")
    p.ptr:SetThickness(1.5)
    p.ptr:SetColorTexture(1, 0.95, 0.75, 0.85)
  end
  return p.ptr
end
local function fanOrder(a, b)
  if a.fanA and b.fanA and a.fanA ~= b.fanA then return a.fanA < b.fanA end
  if (a.fanA ~= nil) ~= (b.fanA ~= nil) then return a.fanA ~= nil end
  return (a.fanKey or "") < (b.fanKey or "")
end
-- pixels: how close two placed clocks may be (room for a clock and the
-- countdown under it)
local FAN_MIN = 38
-- zone: on a zone map, a clock that overlaps nothing never moves (it only
-- holds its place while others are nudged away from it)
local function positionPin(p, anchor, x, y)
  if p.pinAnchor == anchor and p.pinX == x and p.pinY == y then return end
  p.pinAnchor, p.pinX, p.pinY = anchor, x, y
  local stats = DW.mapCPUCapture
  local started = stats and debugprofilestop()
  p:ClearAllPoints()
  p:SetPoint("CENTER", anchor, "TOPLEFT", x, y)
  if stats then DW:RecordMapCPU(stats, "pinAnchors", debugprofilestop() - started) end
end

local fanLayout, fanLayoutZone, fanLayoutAnchor, fanLayoutGeneration = {}, nil, nil, nil
local function fanOut(zone, anchor)
  local n = #fanVis
  local same = fanLayoutZone == zone and fanLayoutAnchor == anchor
    and fanLayoutGeneration == pinGeneration and #fanLayout == n
  for i = 1, n do
    local p = fanVis[i]
    local item = fanLayout[i]
    if not item then
      item = {}
      fanLayout[i] = item
    end
    if item.pin ~= p or item.x ~= p.tx or item.y ~= p.ty or item.key ~= p.fanKey then
      item.pin, item.x, item.y, item.key = p, p.tx, p.ty, p.fanKey
      same = false
    end
  end
  for i = #fanLayout, n + 1, -1 do fanLayout[i] = nil end
  if same then return end
  fanLayoutZone, fanLayoutAnchor, fanLayoutGeneration = zone, anchor, pinGeneration
  for i = 1, n do
    fanSeen[i] = false
    local p = fanVis[i]
    p.fx, p.fy = p.tx, p.ty
  end
  for i = 1, n do
    if not fanSeen[i] then
      -- everything within reach of this clock (and of those, and so on)
      for k = #fanCl, 1, -1 do fanCl[k] = nil end
      fanCl[1], fanSeen[i] = fanVis[i], true
      local grew = true
      while grew do
        grew = false
        for j = 1, n do
          if not fanSeen[j] then
            local q = fanVis[j]
            for _, c in ipairs(fanCl) do
              local dx, dy = q.tx - c.tx, q.ty - c.ty
              if dx * dx + dy * dy < FAN_NEAR * FAN_NEAR then
                fanCl[#fanCl + 1], fanSeen[j], grew = q, true, true
                break
              end
            end
          end
        end
      end
      local m = #fanCl
      for _, p in ipairs(fanCl) do p.fanFixed = zone and m == 1 end
      if m > 1 then
        local cx, cy = 0, 0
        for _, p in ipairs(fanCl) do cx, cy = cx + p.tx, cy + p.ty end
        cx, cy = cx / m, cy / m
        -- keep each one on its own side where the docks are apart; the same
        -- order every time where they're on the same spot
        for _, p in ipairs(fanCl) do
          local dx, dy = p.tx - cx, p.ty - cy
          p.fanA = (dx * dx + dy * dy > 1) and math.atan2(dy, dx) or nil
        end
        table.sort(fanCl, fanOrder)
        local R = math.max(30, m * 15)
        local start = fanCl[1].fanA or (math.pi / 2)
        for idx, p in ipairs(fanCl) do
          local a = start + (idx - 1) * 2 * math.pi / m
          p.fx, p.fy = cx + R * math.cos(a), cy + R * math.sin(a)
        end
      end
    end
  end
  -- neighbouring groups can still bump into each other: nudge apart
  for _ = 1, 4 do
    local moved = false
    for i = 1, n do
      local a = fanVis[i]
      for j = i + 1, n do
        local b = fanVis[j]
        local dx, dy = b.fx - a.fx, b.fy - a.fy
        local d2 = dx * dx + dy * dy
        if d2 < FAN_MIN * FAN_MIN and not (a.fanFixed and b.fanFixed) then
          local d = math.sqrt(d2)
          if d < 0.01 then dx, dy, d = 1, 0, 1 end
          -- split the push, or give all of it to the one that may move
          local push = FAN_MIN - d
          moved = true
          local pa = b.fanFixed and push or (a.fanFixed and 0 or push / 2)
          local pb = a.fanFixed and push or (b.fanFixed and 0 or push / 2)
          a.fx, a.fy = a.fx - dx / d * pa, a.fy - dy / d * pa
          b.fx, b.fy = b.fx + dx / d * pb, b.fy + dy / d * pb
        end
      end
    end
    if not moved then break end
  end
  for i = 1, n do
    local p = fanVis[i]
    positionPin(p, anchor, p.fx, p.fy)
    local dx, dy = p.fx - p.tx, p.fy - p.ty
    if dx * dx + dy * dy > 16 then
      local l = pointer(p)
      if l then
        l:SetStartPoint("TOPLEFT", anchor, p.fx, p.fy)
        l:SetEndPoint("TOPLEFT", anchor, p.tx, p.ty - 24) -- the dock itself
        l:Show()
      end
    elseif p.ptr then
      p.ptr:Hide()
    end
  end
end

-- Reuse departure calculations between scheduled map ticks. The camera
-- still projects markers each frame, using the live clock for motion and
-- countdowns. Crossing a departure requires a new answer immediately.
local mapDepartures = {}
local lastMarkerTime
local function mapDepartureInfo(self, route, from, now)
  local directions = mapDepartures[route]
  if not directions then
    directions = {}
    mapDepartures[route] = directions
  end
  local result = directions[from]
  if not result or (result.departsAt and result.departsAt < now)
    or (result.validUntil and result.validUntil < now) then
    local stats = self.mapCPUCapture
    local started = stats and debugprofilestop()
    result = self:DepartureInfo(route, from, now)
    if stats then self:RecordMapCPU(stats, "departureCalc", debugprofilestop() - started) end
    directions[from] = result
  end
  return result
end

local function mapNextDeparture(self, route, from, now)
  local info = mapDepartureInfo(self, route, from, now)
  return info.departsAt, info.legacyLast, info.period
end

local function update(refreshDepartures)
  local now = DW.Now()
  if refreshDepartures or (lastMarkerTime and now < lastMarkerTime) then
    wipe(mapDepartures)
  end
  lastMarkerTime = now
  local mapID = WorldMapFrame:GetMapID()
  local stitched = openMapStitched()
  local W, H = canvas:GetWidth(), canvas:GetHeight()
  local cl, ct = canvas:GetLeft(), canvas:GetTop()
  local ol, ot = overlay:GetLeft(), overlay:GetTop()
  local ce, oe = canvas:GetEffectiveScale(), overlay:GetEffectiveScale()
  if not (mapID and W and W > 0 and cl and ct and ol and ot and ce and oe and oe > 0) then return end
  local k = ce / oe -- canvas units -> overlay units
  local ow, oh = overlay:GetWidth(), overlay:GetHeight()
  clockStamp = clockStamp + 1
  local okMap = boatMapOK(mapID)
  local mk = mapKind(mapID).kind
  local fan = mk ~= nil and mk <= ZONE -- world, continent and zone maps (see fanOut)
  for k = #fanVis, 1, -1 do fanVis[k] = nil end

  for _, p in ipairs(active) do
    local r, from = p.route, p.from
    local x, y
    if p.kind == "tramEntrance" then
      x, y = tramEntrancePos(p.entrance, mapID)
      p.label:Hide()
      if GameTooltip:GetOwner() == p and p.tipSecond ~= math.floor(now) then
        p.tipSecond = math.floor(now)
        showTip(p)
      end
    elseif p.kind == "dock" then
      local d = r.docks[from]
      if d then x, y = project(d.i, d.x, d.y, mapID) end
      if x then
        local info = mapDepartureInfo(DW, r, from, now)
        setLabel(p, info.departsAt and (info.departsAt - now), false, info.approximate)
      end
    else
      local e = DW:TransitElapsed(r, from, now, mapNextDeparture)
      local multi = r.docks[r.a] and DW:IsMultiInstance(r.docks[r.a].i)
      p.docked = false
      -- not underway: is it sitting at this dock, about to leave?
      if not e and not multi and DW.db.boatsAlways ~= false then
        local nextT = mapNextDeparture(DW, r, from, now)
        local w = (r.wait and r.wait[from]) or DEFAULT_WAIT
        if nextT and nextT - now <= w + 1 then e, p.docked = 0, nextT end
      end
      if e and multi then
        local i, px, py = DW:PathPos(r, from, e)
        if i then x, y = project(i, px, py, mapID) end
        if x then setLabel(p, (r.dur[from] or e) - e, false, mapDepartureInfo(DW, r, from, now).approximate) end
      elseif e and okMap then
        local path = DW:GetPath(r, from)
        if path then x, y = boatMapPos(path, e, mapID) end
        if x and not openMapStitched() and (x < 0 or x > 1 or y < 0 or y > 1) then x = nil end -- sailed off this map
        if x then
          if p.docked then
            setLabel(p, p.docked - now, true, mapDepartureInfo(DW, r, from, now).approximate) -- gold: time until it leaves
          else
            setLabel(p, (r.dur[from] or e) - e, false, mapDepartureInfo(DW, r, from, now).approximate) -- white: time until it arrives
          end
          -- Project the route heading into the map's own pixel coordinates.
          local ahead = path[#path][1]
          local e1, e2 = e, math.min(e + 1.5, ahead)
          if e2 - e1 < 0.5 then e1 = math.max(0, e2 - 1.5) end
          local x1, y1 = boatMapPos(path, e1, mapID)
          local x2, y2 = boatMapPos(path, e2, mapID)
          if x1 and x2 and p.icon.SetRotation then
            local dx, dy = (x2 - x1) * W, (y2 - y1) * H
            if dx * dx + dy * dy > 0.25 then
              setMovingHeading(p, dx, dy)
            end
          end
        end
      end
    end

    local px, py, canvasX, canvasY
    if x then
      local lift = p.kind == "dock" and 24 or 0
      canvasX, canvasY = x * W * k, -y * H * k + lift
      px, py = cl * k - ol + canvasX, ct * k - ot + canvasY
      if px < 0 or px > ow or -py < 0 or -py > oh then px = nil end
    end
    if px and fan and p.kind == "dock" then
      -- placed below, once we know which clocks overlap
      p.tx, p.ty, p.fanKey = canvasX, canvasY, tostring(p.from)
      fanVis[#fanVis + 1] = p
      p:Show()
    elseif px then
      if p.kind == "tramEntrance" and stitched then
        -- Match native map pins: the canvas owns the marker. Counter its
        -- scale so the marker keeps the size chosen by DockWatch.
        if p.tramCanvas ~= canvas then
          p:SetParent(canvas)
          p:SetFrameLevel(overlay:GetFrameLevel() + 10)
          p.tramCanvas = canvas
          p.pinAnchor = nil
        end
        local scale = 1 / k
        if p.tramCanvasScale ~= scale then
          p:SetScale(scale)
          p.tramCanvasScale = scale
          p.pinAnchor = nil
        end
      end
      positionPin(p, canvas, canvasX, canvasY)
      p:Show()
      if p.ptr then p.ptr:Hide() end
    else
      p:Hide()
      if p.ptr then p.ptr:Hide() end
    end
    if px and p.kind == "dock" then
      local s = clockSeen[r] or {}
      clockSeen[r] = s
      s[from] = clockStamp
    end
  end
  -- a boat waiting at a dock whose clock is showing: no second countdown.
  -- (Docked = the same "about to leave" state that colours it gold; once
  -- it's underway its arrival time shows again, wherever it is.)
  for _, p in ipairs(active) do
    if p.kind ~= "dock" and p.kind ~= "tramEntrance" then
      local s = p.docked and clockSeen[p.route]
      p.label:SetShown(not (s and s[p.from] == clockStamp))
    end
  end
  local stats = DW.mapCPUCapture
  if stats then
    local started = debugprofilestop()
    fanOut(mk == ZONE, canvas)
    DW:RecordMapCPU(stats, "dockLayout", debugprofilestop() - started)
  else
    fanOut(mk == ZONE, canvas)
  end
end

---------------------------------------------------------------------------
-- route lines: the track each boat and zeppelin takes, in the colour of the
-- faction it serves. On the world map a line runs the whole way, across
-- the sea between continents; on continent and zone maps it runs off the
-- edge of the map toward wherever it's going.
---------------------------------------------------------------------------
local LINE_COLORS = {
  Horde = { 0.90, 0.16, 0.12 },
  Alliance = { 0.25, 0.55, 1.00 },
  both = { 1.00, 0.88, 0.10 }, -- neutral (and anything not known yet)
}
local LINE_W, SHADOW_W = 2, 4
local JUMP_YDS, JUMP_SPEED = 1000, 100 -- a jump this far, this fast, isn't sailed

local lineFrame
local lineSegs = {} -- { x1, y1, x2, y2, color } in 0-1 map coordinates
local lines, shadows, linesShown = {}, {}, 0
local lineStates = {}
local lineKey -- set once the lines are placed; cleared to force a redraw
local drawKey = {} -- the map size and position they were placed for

worldMapOf = function(mapID)
  local m = mapKind(mapID)
  if m.world == nil then
    m.world = false
    local id, guard = mapID, 0
    while id and guard < 10 do
      local info = C_Map.GetMapInfo and C_Map.GetMapInfo(id)
      if not info then break end
      if info.mapType == WORLD then m.world = id break end
      id, guard = info.parentMapID, guard + 1
    end
    if not m.world then m.world = 947 end
  end
  return m.world
end

-- where a world position falls on a map, even off its edges
local function anyPos(i, x, y, mapID)
  local ok, _, pos = pcall(C_Map.GetMapPosFromWorldPos, i, worldVec(x, y), mapID)
  if ok and pos then
    local mx, my = pos:GetXY()
    if mx and my then return mx, my end
  end
end

-- a continent or zone map's rectangle on the world map (cached)
local function rectOnWorld(mapID, worldID)
  local m = mapKind(mapID)
  if m.rect == nil then
    m.rect = false
    if C_Map.GetMapRectOnMap then
      local ok, l, r, t, b = pcall(C_Map.GetMapRectOnMap, mapID, worldID)
      if ok and l and r and t and b and r > l and b > t then m.rect = { l, r, t, b } end
    end
    if not m.rect and C_Map.GetWorldPosFromMapPos then
      -- work it out from the map's own corners
      local c = {}
      for n, uv in ipairs({ { 0, 0 }, { 1, 1 } }) do
        local ok, inst, wp = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(uv[1], uv[2]))
        if ok and type(inst) == "number" and wp then
          local wx, wy = wp:GetXY()
          local mx, my = anyPos(inst, wx, wy, worldID)
          if mx then c[n] = { mx, my } end
        end
      end
      if c[1] and c[2] and c[2][1] ~= c[1][1] and c[2][2] ~= c[1][2] then
        m.rect = { c[1][1], c[2][1], c[1][2], c[2][2] }
      end
    end
  end
  return m.rect or nil
end

-- a path point on this map: directly if it's on this map's world, else by
-- way of the world map (for the far end of a trip to another continent)
local function pointOn(q, mapID, m, worldID)
  if openMapStitched() then return openMapProject(q[2], q[3], q[4]) end
  if m.kind == WORLD or not m.inst or q[2] == m.inst then
    local x, y = anyPos(q[2], q[3], q[4], mapID)
    if x then return x, y end
    if m.kind == WORLD then return end
  end
  local rect = rectOnWorld(mapID, worldID)
  if not rect then return end
  local wx, wy = anyPos(q[2], q[3], q[4], worldID)
  if not wx then return end
  return (wx - rect[1]) / (rect[2] - rect[1]), (wy - rect[3]) / (rect[4] - rect[3])
end

-- Every point of a path on this map, worked out once per path and map
-- (paths never change; a new recording is a new path). false = not on it.
local projCache = setmetatable({}, { __mode = "k" })
local function projected(path, mapID, m, worldID)
  local c = projCache[path]
  local stitched = openMapStitched() and true or false
  if not (c and c.map == mapID and c.stitched == stitched) then
    c = c or { xs = {}, ys = {} }
    c.map, c.stitched = mapID, stitched
    local xs, ys = c.xs, c.ys
    for n, q in ipairs(path) do
      local x, y = pointOn(q, mapID, m, worldID)
      xs[n], ys[n] = x or false, y or false
    end
    for n = #path + 1, #xs do xs[n], ys[n] = nil, nil end
    projCache[path] = c
  end
  return c.xs, c.ys
end

-- the part of a segment inside the map (0-1 both ways), or nil
local function clipEdge(p, q, lo, hi)
  if p == 0 then
    if q < 0 then return end
  else
    local t = q / p
    if p < 0 then
      if t > hi then return end
      if t > lo then lo = t end
    else
      if t < lo then return end
      if t < hi then hi = t end
    end
  end
  return lo, hi
end

local function clip(x1, y1, x2, y2)
  local dx, dy = x2 - x1, y2 - y1
  local lo, hi = clipEdge(-dx, x1, 0, 1)
  if not lo then return end
  lo, hi = clipEdge(dx, 1 - x1, lo, hi)
  if not lo then return end
  lo, hi = clipEdge(-dy, y1, lo, hi)
  if not lo then return end
  lo, hi = clipEdge(dy, 1 - y1, lo, hi)
  if not lo then return end
  return x1 + lo * dx, y1 + lo * dy, x1 + hi * dx, y1 + hi * dy
end

local function addPath(path, color, mapID, m, worldID)
  local px, py, prev
  local xs, ys = projected(path, mapID, m, worldID)
  for n, q in ipairs(path) do
    local x, y = xs[n] or nil, ys[n] or nil
    -- a long jump within one world (Forever's Grom'gol zeppelin) isn't the
    -- way it really flies: leave a gap rather than a line across the land
    if x and prev and q[2] == prev[2] then
      local dd = math.sqrt((q[3] - prev[3]) ^ 2 + (q[4] - prev[4]) ^ 2)
      if dd > JUMP_YDS and dd / math.max(0.1, q[1] - prev[1]) > JUMP_SPEED then px = nil end
    end
    if x and px then
      -- OpenMap deliberately returns points outside the host map's 0..1
      -- rectangle; its scroll container clips them to the visible viewport.
      -- Blizzard maps still use the original normalized-map clipping.
      local a, b, c, d
      if openMapStitched() then a, b, c, d = px, py, x, y else a, b, c, d = clip(px, py, x, y) end
      if a then lineSegs[#lineSegs + 1] = { a, b, c, d, color } end
    end
    px, py, prev = x, y, q
  end
end

-- which of the faction colours a route gets, and whether it shows at all
-- with the "Routes for" setting
local function lineShows(fac)
  local want = DW.db.factionShow or "mine"
  if want == "all" or fac == nil or fac == "both" then return true end
  if want == "mine" then want = DW:MyFaction() end
  if not (want == "Horde" or want == "Alliance") then return true end
  return fac == want
end

-- world, continent and zone maps only, and not from inside a dungeon
boatMapOK = function(mapID)
  if not mapID or inDungeon() then return false end
  if openMapStitched() then return true end
  local m = mapKind(mapID)
  if not m.kind or m.kind > ZONE then return false end
  if m.kind > WORLD and spansWorlds(mapID, m) then return false end
  return true
end

local function isJump(a, b)
  if a[2] ~= b[2] then return false end
  local dd = math.sqrt((b[3] - a[3]) ^ 2 + (b[4] - a[4]) ^ 2)
  return dd > JUMP_YDS and dd / math.max(0.1, b[1] - a[1]) > JUMP_SPEED
end

-- Where a boat `e` seconds into `path` is on this map (0-1, or beyond the
-- edges when it's off this map). Through a loading-screen crossing it keeps
-- moving along the crossing line; through a jump within one world it waits
-- where it vanished until it reappears.
boatMapPos = function(path, e, mapID)
  local n = #path
  if n < 1 then return end
  local xs, ys = projected(path, mapID, mapKind(mapID), worldMapOf(mapID))
  if e <= path[1][1] then return xs[1] or nil, ys[1] or nil end
  for i = 2, n do
    local b = path[i]
    if e <= b[1] then
      local a = path[i - 1]
      local ax, ay = xs[i - 1] or nil, ys[i - 1] or nil
      if isJump(a, b) then return ax, ay end
      local bx, by = xs[i] or nil, ys[i] or nil
      if not (ax and bx) then
        if a[2] == b[2] then return end
        if e - a[1] < b[1] - e then return ax, ay end -- whichever end this map has
        return bx, by
      end
      local f = (e - a[1]) / math.max(0.01, b[1] - a[1])
      return ax + (bx - ax) * f, ay + (by - ay) * f
    end
  end
  return xs[n] or nil, ys[n] or nil
end

-- Which way(s) of a route to draw right now. With "only the way each boat
-- is heading" on: the direction it's sailing, else the one it leaves on next
-- (for a boat on a circuit, only while it waits at this route's dock, since
-- the rest of the time it's out on another leg). Returns a set of dock ids it
-- leaves from, or nil when nothing is known (then one direction is drawn).
local function headingNow(r, now)
  local out, any = {}, false
  for _, from in ipairs({ r.a, r.b }) do
    if DW:TransitElapsed(r, from, now) then out[from], any = true, true end
  end
  if any then return out end
  local best, bestT
  for _, from in ipairs({ r.a, r.b }) do
    local t = DW:NextDeparture(r, from, now)
    if t and (not bestT or t < bestT) then best, bestT = from, t end
  end
  if not best then return nil end
  if r.noDep and next(r.noDep) then
    local w = (r.wait and r.wait[best]) or DEFAULT_WAIT
    if bestT - now > w + 1 then return out end -- out on another leg
  end
  out[best] = true
  return out
end

-- the paths to draw, and a short signature so they're only rebuilt when the
-- choice changes
local function chooseLines()
  local list, sig = {}, {}
  if not (DW.db and DW.db.routeLines ~= false) then return list, "" end
  local onlyNow = DW.db.lineDirOnly ~= false
  local now = DW.Now()
  -- which of your routes each built-in one is (one with a schedule first)
  local mine = {}
  for _, r in pairs(DW.db.routes) do
    local e, aIsA = DW:Builtin(r)
    if e and (not mine[e] or (r.period and not mine[e].r.period)) then mine[e] = { r = r, aIsA = aIsA } end
  end
  local function add(path, c, tag)
    if path and #path >= 2 then list[#list + 1] = { path, c } sig[#sig + 1] = tag end
  end
  for n, e in ipairs(DW.BUILTIN_PATHS or {}) do
    if lineShows(e.fac) then
      local c = LINE_COLORS[e.fac] or LINE_COLORS.both
      local mr = mine[e]
      local dirs = onlyNow and mr and headingNow(mr.r, now)
      if not onlyNow then
        add(e.ab, c, n .. "ab") add(e.ba, c, n .. "ba")
      elseif dirs then
        for from in pairs(dirs) do
          local key = ((from == mr.r.a) == mr.aIsA) and "ab" or "ba"
          add(e[key] or e[key == "ab" and "ba" or "ab"], c, n .. key)
        end
      else
        add(e.ab or e.ba, c, n .. "x") -- no schedule yet: one way
      end
    end
  end
  for key, r in pairs(DW.db.routes) do
    local d = r.docks[r.a]
    if d and not DW:IsMultiInstance(d.i) and not DW:Builtin(r) and DW:ShowForFaction(r) then
      local c = LINE_COLORS[DW:RouteFaction(r) or "both"] or LINE_COLORS.both
      local dirs = onlyNow and headingNow(r, now)
      if onlyNow and not dirs then
        add(r.paths[r.a] or r.paths[r.b], c, key .. "x") -- no schedule yet: one way
      else
        for _, from in ipairs({ r.a, r.b }) do
          if not onlyNow or dirs[from] then add(r.paths[from], c, key .. from) end
        end
      end
    end
  end
  return list, table.concat(sig, ",")
end

local lineSig
local function rebuildLines(list, sig)
  wipe(lineSegs)
  lineKey = nil
  if not list then list, sig = chooseLines() end
  lineSig = sig
  local mapID = WorldMapFrame:GetMapID()
  if not boatMapOK(mapID) then return end
  local m = mapKind(mapID)
  local worldID = worldMapOf(mapID)
  for _, it in ipairs(list) do addPath(it[1], it[2], mapID, m, worldID) end
end

-- a boat set off or docked: redraw if that changes which lines show
local function checkLines()
  local list, sig = chooseLines()
  if sig ~= lineSig then rebuildLines(list, sig) end
end

local function newLine(layer, w)
  local l = lineFrame:CreateLine(nil, layer)
  l:SetThickness(w)
  return l
end

-- put the lines where the map is now (only redone when it moves or zooms)
local function drawLines(mapScale)
  if not (lineFrame and lineFrame.CreateLine) or (#lineSegs == 0 and linesShown == 0) then return end
  local alpha = math.max(0, math.min(1, tonumber(DW.db and DW.db.lineAlpha) or 0.9))
  local visual = mapScale or mapVisualScale()
  local W, H = canvas:GetWidth(), canvas:GetHeight()
  local cl, ct = canvas:GetLeft(), canvas:GetTop()
  local ol, ot = overlay:GetLeft(), overlay:GetTop()
  local ce, oe = canvas:GetEffectiveScale(), overlay:GetEffectiveScale()
  if not (W and W > 0 and H and cl and ct and ol and ot and ce and oe and oe > 0) then return end
  local stitched = openMapStitched()
  local k = ce / oe
  -- Standard-map paths are already clipped to the map rectangle. The viewport
  -- clips the overlay, while the native canvas carries its line endpoints.
  if not stitched then cl, ct, ol, ot = 0, 0, 0, 0 end
  local kp = drawKey
  if lineKey and kp[1] == #lineSegs and kp[2] == W and kp[3] == H and kp[4] == cl and kp[5] == ct
     and kp[6] == ol and kp[7] == ot and kp[8] == ce and kp[9] == oe and kp[10] == alpha
     and kp[11] == visual and kp[12] == stitched then return end
  kp[1], kp[2], kp[3], kp[4], kp[5], kp[6], kp[7], kp[8], kp[9], kp[10], kp[11], kp[12] =
    #lineSegs, W, H, cl, ct, ol, ot, ce, oe, alpha, visual, stitched
  lineKey = true
  local ow, oh = lineFrame:GetWidth(), lineFrame:GetHeight()
  local ox, oy = ol - cl * k, ot - ct * k
  local shadowWidth, lineWidth = SHADOW_W * visual, LINE_W * visual
  for n, sg in ipairs(lineSegs) do
    local x1, y1 = sg[1] * W * k, -sg[2] * H * k
    local x2, y2 = sg[3] * W * k, -sg[4] * H * k
    local visible = not stitched
    if stitched and ow and ow > 0 and oh and oh > 0 then
      local vx1, vy1 = x1 - ox, oy - y1
      local vx2, vy2 = x2 - ox, oy - y2
      if vx1 >= 0 and vx1 <= ow and vy1 >= 0 and vy1 <= oh
          and vx2 >= 0 and vx2 <= ow and vy2 >= 0 and vy2 <= oh then
        visible = true
      else
        -- Clip before handing potentially unbounded stitched coordinates to
        -- the native line renderer.
        local a, b, c, d = clip(vx1 / ow, vy1 / oh, vx2 / ow, vy2 / oh)
        if a then
          visible = true
          x1, y1, x2, y2 = a * ow + ox, -b * oh + oy, c * ow + ox, -d * oh + oy
        end
      end
    end
    local state = lineStates[n]
    local sh, l = shadows[n], lines[n]
    if visible then
      if not state then
        sh = newLine("BORDER", shadowWidth)
        l = newLine("ARTWORK", lineWidth)
        state = { visual = visual }
        shadows[n], lines[n], lineStates[n] = sh, l, state
      end
      if state.visual ~= visual then
        sh:SetThickness(shadowWidth)
        l:SetThickness(lineWidth)
        state.visual = visual
      end
      local c = sg[5]
      if state.alpha ~= alpha then sh:SetColorTexture(0, 0, 0, alpha * 0.5) end
      if state.color ~= c or state.alpha ~= alpha then
        l:SetColorTexture(c[1], c[2], c[3], alpha)
        state.color, state.alpha = c, alpha
      end
      if state.canvas ~= canvas or state.x1 ~= x1 or state.y1 ~= y1 then
        sh:SetStartPoint("TOPLEFT", canvas, x1, y1)
        l:SetStartPoint("TOPLEFT", canvas, x1, y1)
        state.x1, state.y1 = x1, y1
      end
      if state.canvas ~= canvas or state.x2 ~= x2 or state.y2 ~= y2 then
        sh:SetEndPoint("TOPLEFT", canvas, x2, y2)
        l:SetEndPoint("TOPLEFT", canvas, x2, y2)
        state.x2, state.y2 = x2, y2
      end
      state.canvas = canvas
      if not state.visible then
        sh:Show()
        l:Show()
        state.visible = true
      end
    elseif state and state.visible then
      sh:Hide()
      l:Hide()
      state.visible = false
    end
  end
  for n = #lineSegs + 1, linesShown do
    local state = lineStates[n]
    if state and state.visible then
      lines[n]:Hide()
      shadows[n]:Hide()
      state.visible = false
    end
  end
  linesShown = #lineSegs
end

---------------------------------------------------------------------------
-- add DockWatch info to transport icons from map addons (Leatrix Maps etc.)
---------------------------------------------------------------------------
local HN_TEMPLATE = "HandyNotesWorldMapPinTemplate"

local adding, added = false, false
local lastDbg
local live -- { text, first line index, count } of our lines in the open tooltip

-- where a tooltip's owner (a HandyNotes icon) sits, as a 0-1 map position
local function ownerMapPos(owner)
  if not (owner and owner.GetCenter and canvas) then return end
  local ox, oy = owner:GetCenter()
  local cl, ct = canvas:GetLeft(), canvas:GetTop()
  local W, H = canvas:GetWidth(), canvas:GetHeight()
  local ce, oe = canvas:GetEffectiveScale(), owner:GetEffectiveScale()
  if not (ox and oy and cl and ct and W and W > 0 and H > 0 and ce and ce > 0) then return end
  local k = oe / ce
  return (ox * k - cl) / W, (ct - oy * k) / H
end

-- Which routes does this tooltip belong to? Docks right under the icon win
-- (works in any language); the destination named in the text narrows it
-- down when two piers are close together, e.g. Menethil's two boats.
-- is this tooltip coming from an icon on the minimap (e.g. HandyNotes)?
-- Blizzard's protected ("forbidden") frames, e.g. some nameplates and
-- secure UI: addons may not touch them at all, not even to ask for their
-- parent. IsForbidden() is the one thing that's always allowed.
local function forbidden(f)
  if not f then return false end
  local ok, v = pcall(function() return f.IsForbidden and f:IsForbidden() end)
  return not ok or v and true or false
end

local function onMinimap(owner)
  local f, n = owner, 0
  while f and n < 6 do
    if forbidden(f) then return false end
    if f == Minimap then return true end
    f = f.GetParent and f:GetParent()
    n = n + 1
  end
  return false
end

local SITE = 150 -- yards: docks this close together are one site (a tower, a harbor)

-- Where in the world is an icon on the minimap? Offset from the minimap's
-- centre, scaled by its zoom (yards per pixel), turned with it if rotating.
-- World coords: first value grows to the north, second to the west.
local function minimapIconWorld(owner, p1, p2)
  if not (owner and owner.GetCenter and Minimap) then return end
  local ox, oy = owner:GetCenter()
  local mx, my = Minimap:GetCenter()
  local mw = Minimap:GetWidth()
  if not (ox and mx and mw and mw > 0) then return end
  local radius = C_Minimap and C_Minimap.GetViewRadius and C_Minimap.GetViewRadius()
  if not radius or DW.secret(radius) then return end
  local k = owner:GetEffectiveScale() / Minimap:GetEffectiveScale()
  local ypp = radius / (mw / 2)                    -- yards per pixel
  local dx, dy = (ox * k - mx) * ypp, (oy * k - my) * ypp
  local f = 0
  if GetCVar and GetCVar("rotateMinimap") == "1" then
    f = GetPlayerFacing and GetPlayerFacing()
    if not f or DW.secret(f) then return end
  end
  local north = dy * math.cos(f) + dx * math.sin(f)
  local west = dy * math.sin(f) - dx * math.cos(f)
  return p1 + north, p2 + west
end

-- Minimap icons: routes leaving from the dock nearest the icon. If the icon's
-- position can't be worked out, the destination named in the tooltip picks
-- the route, else the dock closest to you.
local function minimapRows(text, owner)
  local p1, p2, _, inst = UnitPosition("player")
  if DW.secret(p1) or DW.secret(p2) or DW.secret(inst) or not p1 then return {} end
  local radius = 300
  if C_Minimap and C_Minimap.GetViewRadius then
    local v = C_Minimap.GetViewRadius()
    if v and not DW.secret(v) then radius = v end
  end
  radius = radius + 60
  local ix, iy = minimapIconWorld(owner, p1, p2)
  local now = DW.Now()
  local cand, bestIcon, bestYou = {}, nil, nil
  for _, r in pairs(DW.db.routes) do
    for _, from in ipairs({ r.a, r.b }) do
      local d = r.docks[from]
      if d and d.i == inst then
        local dd = math.sqrt((d.x - p1) ^ 2 + (d.y - p2) ^ 2)
        if dd <= radius then
          local to = DW:DisplayName(r, DW:Other(r, from))
          local items = {}
          local il = DW:IconLines(r, from, now)
          if #il > 0 then items[1] = { r = r, from = from, to = to, t = il[1].nextT or math.huge } end
          local c = { items = items, to = to,
                      says = text:find(to, 1, true) ~= nil, you = dd, x = d.x, y = d.y }
          if ix then c.icon = math.sqrt((d.x - ix) ^ 2 + (d.y - iy) ^ 2) end
          cand[#cand + 1] = c
          if c.icon and (not bestIcon or c.icon < bestIcon) then bestIcon = c.icon end
          if not bestYou or dd < bestYou then bestYou = dd end
        end
      end
    end
  end
  if DW.db.debug and ix then
    print(("DockWatch: minimap icon at %.0f, %.0f; nearest dock %.0f yds"):format(ix, iy, bestIcon or -1))
  end
  -- find the dock under the icon (or, failing that, the one named in the
  -- tooltip, or the one nearest you), then show every route at that site
  local anchor
  for _, c in ipairs(cand) do
    if c.icon and c.icon == bestIcon and bestIcon < 120 then anchor = c end
  end
  if not anchor then for _, c in ipairs(cand) do if c.says then anchor = c break end end end
  if not anchor then for _, c in ipairs(cand) do if c.you == bestYou then anchor = c end end end
  local pick = {}
  if anchor then
    for _, c in ipairs(cand) do
      if math.sqrt((c.x - anchor.x) ^ 2 + (c.y - anchor.y) ^ 2) <= SITE then pick[#pick + 1] = c end
    end
  end
  local rows, dests = {}, {}
  table.sort(pick, function(x, y) return x.to < y.to end)
  for _, c in ipairs(pick) do
    for _, it in ipairs(c.items) do rows[#rows + 1] = it end
    dests[#dests + 1] = c.to
  end
  return rows, dests
end

-- The tram's platforms are inside the Deeprun Tram, so they aren't on the
-- Ironforge or Stormwind maps and can't be found by position. Its icons say
-- where they go instead ("Tram to Tinker Town, Ironforge"): the trams leaving
-- the OTHER end toward that name are the ones this icon is about.
-- The icon also has to be on that end's own city map (or, for minimap icons,
-- you have to be in that city), so a boat icon elsewhere that happens to name
-- Stormwind doesn't pick up tram times.
local function multiNamedRows(text, here)
  local now, rows, dests = DW.Now(), {}, {}
  if not here or here == "" then return rows, dests end
  for _, r in pairs(DW.db.routes) do
    for _, from in ipairs({ r.a, r.b }) do
      local d = r.docks[from]
      if DW:IsMultiDock(d) then
        local to, me = DW:DisplayName(r, DW:Other(r, from)), DW:DisplayName(r, from)
        if to ~= "?" and me ~= "?" and text:find(to, 1, true) and here:find(me, 1, true) then
          local il = DW:IconLines(r, from, now)
          if #il > 0 then rows[#rows + 1] = { r = r, from = from, to = to, t = il[1].nextT or math.huge } end
          dests[#dests + 1] = to
        end
      end
    end
  end
  return rows, dests
end

local NEAR = 0.03
local function tooltipRows(text, owner)
  if onMinimap(owner) then
    local rows, dests = minimapRows(text, owner)
    if #rows == 0 then return multiNamedRows(text, GetRealZoneText and GetRealZoneText() or GetZoneText()) end
    return rows, dests
  end
  local mapID = WorldMapFrame:GetMapID()
  local now = DW.Now()
  local nx, ny = ownerMapPos(owner)
  local near, nearNamed, named = {}, {}, {}
  for _, r in pairs(DW.db.routes) do
    for _, from in ipairs({ r.a, r.b }) do
      local d = r.docks[from]
      local x, y
      if d and mapID then x, y = project(d.i, d.x, d.y, mapID) end
      if x then
        local to = DW:DisplayName(r, DW:Other(r, from))
        local row = L["To %s: "]:format(to)
        local says = text:find(to, 1, true) ~= nil
        if nx and math.abs(x - nx) < NEAR and math.abs(y - ny) < NEAR then
          near[#near + 1] = { row = row, says = says, dd = math.sqrt((x - nx) ^ 2 + (y - ny) ^ 2), d = d }
        end
        if says then named[#named + 1] = { row = row, d = d } end
      end
    end
  end
  -- the dock closest to the icon (else one the tooltip names), then every
  -- route leaving from that site
  local anchor
  for _, c in ipairs(near) do if not anchor or c.dd < anchor.dd then anchor = c end end
  anchor = anchor or named[1]
  local rows, dests = {}, {}
  if anchor then
    local ad = anchor.d
    for _, r in pairs(DW.db.routes) do
      for _, from in ipairs({ r.a, r.b }) do
        local d = r.docks[from]
        if d and d.i == ad.i and math.sqrt((d.x - ad.x) ^ 2 + (d.y - ad.y) ^ 2) <= SITE then
          local to = DW:DisplayName(r, DW:Other(r, from))
          local il = DW:IconLines(r, from, now)
          if #il > 0 then rows[#rows + 1] = { r = r, from = from, to = to, t = il[1].nextT or math.huge } end
          dests[#dests + 1] = to
        end
      end
    end
  end
  -- by destination, then soonest departure first
  table.sort(rows, function(x, y)
    if x.to ~= y.to then return x.to < y.to end
    return x.t < y.t
  end)
  if #rows == 0 then
    local info = mapID and C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
    return multiNamedRows(text, info and info.name)
  end
  return rows, dests
end

-- What a map-addon icon gets: for each route leaving there, the same lines
-- as DockWatch's own clock pin, under a "From to To" heading.
local function itemEntries(items)
  local now, out = DW.Now(), {}
  for _, it in ipairs(items) do
    out[#out + 1] = { line = L["%s to %s"]:format(DW:DisplayName(it.r, it.from), it.to), head = true }
    for _, e in ipairs(DW:TipRows(it.r, it.from, now)) do out[#out + 1] = e end
  end
  return out
end

-- a fingerprint of the tooltip's layout, so the live refresh only rewrites
-- text in place when every line is still the same kind of line
local function layoutOf(entries)
  local t = {}
  for i, e in ipairs(entries) do t[i] = e.line and (e.head and "h" or "l") or ("d" .. tostring(e.l)) end
  return table.concat(t, "|")
end

-- Only transport icons get DockWatch times: the tooltip has to mention a
-- destination DockWatch knows, or a word for a boat/zeppelin in one of the
-- supported languages. (A flight master standing by the dock doesn't.)
local TRANSPORT_WORDS = {
  "boat", "ship", "zeppelin", "airship", "ferry", "turtle", "tram",          -- en
  "schiff", "boot", "fähre", "luftschiff", "schildkröte",                    -- de
  "bateau", "navire", "dirigeable", "tortue",                                -- fr
  "barco", "barca", "zepelín", "zepelin", "tortuga",                        -- es
  "navio", "zepelim", "dirigível", "tartaruga",                             -- pt
  "nave", "dirigibile",                                                      -- it
  "корабл", "Корабл", "дирижабл", "Дирижабл", "судно", "Судно", "черепах", "Черепах", -- ru
  "배", "비행선", "선박", "거북",                                              -- ko
  "船", "飞艇", "飛艇", "海龟", "海龜",                                        -- zh
}

-- What picture does a map icon show? (texture file id/path or atlas name of
-- the icon and its direct children) Used to recognise transport icons whose
-- tooltip is just a place name, e.g. MapUtils' "Grom'gol Base Camp".
local function iconImages(owner)
  local out = {}
  local function add(region)
    if region and region.IsObjectType and region:IsObjectType("Texture") then
      local atlas = region.GetAtlas and region:GetAtlas()
      local tex = region.GetTexture and region:GetTexture()
      local v = atlas or tex
      if v and not DW.secret(v) then out[#out + 1] = tostring(v) end
    end
  end
  local function scan(f, depth)
    if not f or depth > 2 then return end
    if f.GetRegions then for _, r in ipairs({ f:GetRegions() }) do add(r) end end
    if f.GetChildren then for _, c in ipairs({ f:GetChildren() }) do scan(c, depth + 1) end end
  end
  pcall(scan, owner, 0)
  return out
end
-- for /dw debug: the first few, kept to one readable line (a big map
-- frame can have hundreds of textures under it)
local DBG_IMAGES, DBG_LEN = 6, 200
local function short(t, n)
  if #t <= n then return t end
  return t:sub(1, n) .. "..."
end
DW.IconImages = function(owner)
  local t = iconImages(owner)
  if #t == 0 then return "(none found)" end
  local out = {}
  for i = 1, math.min(#t, DBG_IMAGES) do out[i] = t[i] end
  local s = table.concat(out, ", ")
  if #t > DBG_IMAGES then s = s .. (" (+%d more)"):format(#t - DBG_IMAGES) end
  return short(s, DBG_LEN)
end

local function hasTransportWord(text)
  local low = text:lower()
  for _, w in ipairs(TRANSPORT_WORDS) do
    if w:find("^[%a]+$") then
      -- whole word only, so "boot" doesn't match "Booty Bay"
      if low:find("%f[%a]" .. w .. "%f[%A]") then return true end
    elseif low:find(w, 1, true) or text:find(w, 1, true) then
      return true
    end
  end
  return false
end

-- Blizzard's own icons for boat/zeppelin connections (the flight map uses
-- "TaxiNode_Continent_Horde/Alliance/Neutral" for them); plain flight
-- masters use other images. Checked on the icon's picture, not its label.
local TRANSPORT_IMAGES = { "taxinode_continent", "boat", "zeppelin", "ship", "transport" }

local function hasTransportImage(images)
  for _, v in ipairs(images or {}) do
    local low = tostring(v):lower()
    for _, w in ipairs(TRANSPORT_IMAGES) do
      if low:find(w, 1, true) then return true end
    end
  end
  return false
end

-- a transport tooltip: its icon is a transport picture, it has a transport
-- word, or it names where a boat from this dock GOES (not the dock itself:
-- "Ratchet, The Barrens" is the flight master standing at Ratchet's dock)
local function looksLikeTransport(text, dests, images)
  if hasTransportImage(images) then return true end
  if hasTransportWord(text) then return true end
  for _, n in ipairs(dests or {}) do
    if n ~= "?" and text:find(n, 1, true) then return true end
  end
  return false
end

local function onWorldMap(owner)
  if not (WorldMapFrame and WorldMapFrame:IsShown()) then return false end
  local f = owner
  for _ = 1, 16 do
    if not f or forbidden(f) then return false end
    if f == WorldMapFrame then return true end
    f = f.GetParent and f:GetParent()
  end
  return false
end

local function onTooltipShow(tt)
  if adding or added or not DW.db or not DW.db.showTooltip then return end
  if forbidden(tt) then return end
  local owner = tt:GetOwner()
  -- a tooltip for one of Blizzard's protected frames: not ours to read
  if forbidden(owner) then return end
  local mini = onMinimap(owner)
  if not mini and not onWorldMap(owner) then return end
  if owner and (owner.isDockWatch or owner:GetName() == "DockWatchMinimapButton") then return end -- our own frames
  local first = _G[tt:GetName() .. "TextLeft1"]
  local text = first and first:GetText()
  -- Forever can make tooltip text secret while execution is tainted. The
  -- value may be retrieved, but even comparing it with "" is forbidden;
  -- reject it before every comparison, search, log and saved live reference.
  if DW.secret(text) or not text or text == "" then return end

  if DW.db.debug and text ~= lastDbg then
    lastDbg = text
    local oname = owner and ((owner.GetDebugName and owner:GetDebugName()) or owner:GetName()) or "none"
    print(("DockWatch: map tooltip '%s' owner=%s template=%s"):format(
      short(text, 60), short(tostring(oname), 80), tostring(owner and owner.pinTemplate)))
    print("DockWatch: icon image: " .. DW.IconImages(owner))
  end

  local rows, dests = tooltipRows(text, owner)
  if not looksLikeTransport(text, dests, iconImages(owner)) then rows = {} end
  if DW.db.debug then
    print(("DockWatch: matched %d route(s)"):format(#rows))
  end
  if #rows == 0 then return end
  local entries = itemEntries(rows)
  adding = true
  tt:AddLine(" ")
  tt:AddLine("DockWatch", 0.2, 0.8, 1)
  live = { text = text, owner = owner, first = tt:NumLines() + 1, layout = layoutOf(entries) }
  for _, e in ipairs(entries) do
    if e.head then
      tt:AddLine(e.line, 1, 0.82, 0)
    else
      addTipRows(tt, { e })
    end
  end
  if hasEstimatedTime(entries) then
    addEstimateHelp(tt)
    live.estimateLine = tt:NumLines()
  end
  added = true -- don't add again until the tooltip is cleared
  tt:Show()
  adding = false
end

-- rewrite our lines in place so the countdown ticks while you hover
local function refreshTooltip()
  if not (live and added and GameTooltip:IsShown()) then return end
  if forbidden(live.owner) then return end
  local entries = itemEntries((tooltipRows(live.text, live.owner)))
  if layoutOf(entries) ~= live.layout then return end
  for i, e in ipairs(entries) do
    local n = live.first + i - 1
    local left, right = _G["GameTooltipTextLeft" .. n], _G["GameTooltipTextRight" .. n]
    if e.line then
      if left then left:SetText(e.line) end
    else
      if left then left:SetText(e.l) end
      if right then right:SetText(e.r) end
    end
  end
  local wantsEstimate = hasEstimatedTime(entries)
  if live.estimateLine then
    local line = _G["GameTooltipTextLeft" .. live.estimateLine]
    if line then line:SetText(wantsEstimate and L["~ means estimated. Ride this route to confirm it."] or "") end
  elseif wantsEstimate then
    addEstimateHelp(GameTooltip)
    live.estimateLine = GameTooltip:NumLines()
  end
  adding = true
  GameTooltip:Show() -- resize if a line got wider
  adding = false
end

DW.RefreshTooltip = refreshTooltip

local tooltipHooked = false
local function hookHandyNotes()
  if tooltipHooked then return end
  tooltipHooked = true
  -- fires on every Show() call, even when the tooltip is already visible
  hooksecurefunc(GameTooltip, "Show", onTooltipShow)
  GameTooltip:HookScript("OnTooltipCleared", function() added, live = false, nil end)
  GameTooltip:HookScript("OnHide", function() added, live = false, nil end)
end
DW.HookTooltips = hookHandyNotes

---------------------------------------------------------------------------
-- timer list box on the map
---------------------------------------------------------------------------
local box, boxLines, boxElapsed = nil, {}, 1
local mapOptionsPending

DW.MAPLIST_POS = {
  top         = { "TOP", "TOP", 0, -8 },
  topleft     = { "TOPLEFT", "TOPLEFT", 8, -8 },
  topright    = { "TOPRIGHT", "TOPRIGHT", -8, -8 },
  bottom      = { "BOTTOM", "BOTTOM", 0, 8 },
  bottomleft  = { "BOTTOMLEFT", "BOTTOMLEFT", 8, 8 },
  bottomright = { "BOTTOMRIGHT", "BOTTOMRIGHT", -8, 8 },
}

-- The box is anchored to the map itself, so it follows the map when it's
-- resized or maximized. A dragged position is saved as a fraction of the
-- map's size, so it stays in the same relative spot at any map size.
function DW:PlaceMapList()
  if not box then return end
  local c = DW.db.mapList
  local ow, oh = overlay:GetWidth(), overlay:GetHeight()
  local sc = 1
  if c.scale ~= false and ow and ow > 0 then
    sc = math.max(0.75, math.min(1.3, ow / 1000))
  end
  box:SetScale(sc)
  box:ClearAllPoints()
  if c.pos == "custom" and c.fx and c.fy and ow and ow > 0 then
    box:SetPoint("TOPLEFT", overlay, "TOPLEFT", c.fx * ow / sc, -c.fy * oh / sc)
  else
    if c.pos == "custom" then c.pos = "top" end
    local a = DW.MAPLIST_POS[c.pos or "top"] or DW.MAPLIST_POS.top
    box:SetPoint(a[1], overlay, a[2], a[3] / sc, a[4] / sc)
  end
  boxElapsed = 1 -- redraw right away
end

function DW:ApplyWorldMapSettings()
  self.dirty = true
  mapOptionsPending = true
end

local function collectBoxRows(countOnly, mapID, wholeWorld)
  mapID = mapID or WorldMapFrame:GetMapID()
  local now = DW.Now()
  local rows
  if not countOnly then rows = {} end
  local count = 0
  if mapID then
    local visible = wholeWorld and rawPos or visibleProject
    for _, r in pairs(DW.db.routes) do
      for _, from in ipairs({ r.a, r.b }) do
        local d = r.docks[from]
        if d and visible(d.i, d.x, d.y, mapID) then
          local lines = DW:ListLines(r, from, now, DW:DisplayName(r, DW:Other(r, from)))
          count = count + #lines
          if not countOnly and #lines > 0 then
            local name = DW:DisplayName(r, from)
            for _, ln in ipairs(lines) do
              rows[#rows + 1] = { name = name, t = ln.nextT or ln.arr or math.huge,
                                  text = L["At %s: "]:format(name) .. ln.text }
            end
          end
        end
      end
    end
  end
  if countOnly then return count end
  table.sort(rows, function(x, y)
    if x.name ~= y.name then return x.name < y.name end
    return x.t < y.t
  end)
  return rows
end

local function limitedBoxRows(rows, limit)
  if #rows <= limit then return rows end
  local soon = {}
  for i, row in ipairs(rows) do soon[i] = row end
  table.sort(soon, function(x, y) return x.t < y.t end)
  for i = #soon, limit + 1, -1 do soon[i] = nil end
  table.sort(soon, function(x,y)
    if x.name ~= y.name then return x.name < y.name end
    return x.t < y.t
  end)
  return soon
end

local function boxFaction()
  local faction = DW.db.factionShow or "mine"
  if faction == "mine" then faction = DW:MyFaction() or "all" end
  return (faction == "Horde" and (FACTION_HORDE or L["Horde"]))
    or (faction == "Alliance" and (FACTION_ALLIANCE or L["Alliance"])) or L["Both factions"]
end

function DW:MapTimerBoxPreview()
  local settings = self.db.mapList
  if settings.show == false then return end
  local isOpen = WorldMapFrame and WorldMapFrame:IsShown()
  local mapID = isOpen and WorldMapFrame:GetMapID() or 947
  local who = boxFaction()
  if settings.collapsed ~= false then
    local count = collectBoxRows(true,mapID,not isOpen)
    if count > 0 then
      return "DockWatch |cff999999("..who..", "..L["%d routes, click to show"]:format(count)..")|r", {}
    end
    return
  end
  local rows = collectBoxRows(false,mapID,not isOpen)
  if #rows==0 then return end
  local shown = limitedBoxRows(rows,settings.maxLines or 8)
  local text = {}
  for i,row in ipairs(shown) do text[i]=row.text end
  if #rows>#shown then text[#text+1]=L["+%d more (hover to see all)"]:format(#rows-#shown) end
  return "DockWatch |cff999999("..who..")|r",text
end

local function buildBox()
  box = CreateFrame("Frame", nil, overlay, "BackdropTemplate")
  box.isDockWatch = true
  box:SetFrameLevel(overlay:GetFrameLevel() + 50)
  box:SetBackdrop({
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 },
  })
  box:SetBackdropColor(0, 0, 0, 0.75)
  box:SetMovable(true)
  box:EnableMouse(true)
  box:SetScript("OnMouseDown", function(f, button)
    if button ~= "LeftButton" then return end
    f.downX, f.downY = GetCursorPosition()
    if not DW.db.locked then
      f.moving = true
      f:StartMoving()
    end
  end)
  box:SetScript("OnMouseUp", function(f, button)
    if button == "MiddleButton" then
      -- cycle whose routes it shows: Alliance -> Horde -> both
      local cur = DW.db.factionShow or "mine"
      if cur == "mine" then cur = DW:MyFaction() or "all" end
      local nxt = { Alliance = "Horde", Horde = "all", all = "Alliance" }
      DW.db.factionShow = nxt[cur] or "Alliance"
      DW:ApplySettings()
      if GameTooltip:GetOwner() == f then f:GetScript("OnEnter")(f) end
      return
    end
    if button ~= "LeftButton" then return end
    local cx, cy = GetCursorPosition()
    local click = f.downX and (math.abs(cx - f.downX) + math.abs(cy - f.downY)) < 5
    if click then
      -- a click, not a drag: fold or unfold, and leave it where it was
      if f.moving then f.moving = false f:StopMovingOrSizing() end
      DW.db.mapList.collapsed = not DW.db.mapList.collapsed
      DW:PlaceMapList()
      if GameTooltip:GetOwner() == f then GameTooltip:Hide() end
      return
    end
    if not f.moving then return end
    f.moving = false
    f:StopMovingOrSizing()
    local c = DW.db.mapList
    local sc = f:GetScale()
    local ow, oh = overlay:GetWidth(), overlay:GetHeight()
    if ow > 0 and oh > 0 then
      c.pos = "custom"
      c.fx = (f:GetLeft() * sc - overlay:GetLeft()) / ow
      c.fy = (overlay:GetTop() - f:GetTop() * sc) / oh
      c.x, c.y = nil, nil
    end
    DW:PlaceMapList()
  end)
  box.title = box:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  box.title:SetPoint("TOPLEFT", 8, -7)
  box.title:SetText("DockWatch")
  box.more = box:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  box.more:SetJustifyH("LEFT")
  -- hover: every line, including the ones the line limit leaves out
  box:SetScript("OnEnter", function(f)
    GameTooltip:SetOwner(f, "ANCHOR_NONE")
    GameTooltip:SetPoint("TOPLEFT", f, "TOPRIGHT", 4, 0)
    local folded = DW.db.mapList.collapsed
    -- if the box is hiding lines (folded, or past the line limit), list them all
    local estimated
    if folded then
      local rows = collectBoxRows()
      if #rows > 0 then
        GameTooltip:AddLine("DockWatch")
        for _, row in ipairs(rows) do
          GameTooltip:AddLine(row.text, 1, 1, 1)
          estimated = estimated or row.text:find("~%d")
        end
        GameTooltip:AddLine(" ")
      end
    elseif f.all and #f.all > 0 and f.hidden and f.hidden > 0 then
      GameTooltip:AddLine("DockWatch")
      for _, t in ipairs(f.all) do
        GameTooltip:AddLine(t, 1, 1, 1)
        estimated = estimated or t:find("~%d")
      end
      GameTooltip:AddLine(" ")
    elseif f.all then
      for _, t in ipairs(f.all) do
        if t:find("~%d") then estimated = true break end
      end
    end
    if estimated then addEstimateHelp(GameTooltip) end
    GameTooltip:AddLine(folded and L["Click to expand"] or L["Click to minimize"], 0.6, 0.6, 0.6)
    GameTooltip:AddLine(L["Middle-click: Alliance, Horde or both"], 0.6, 0.6, 0.6)
    if not DW.db.locked then GameTooltip:AddLine(L["Drag to move"], 0.6, 0.6, 0.6) end
    GameTooltip:Show()
  end)
  box:SetScript("OnLeave", GameTooltip_Hide)
  if DW.db.mapList.show == nil then DW.db.mapList.show = true end
  if DW.db.mapList.scale == nil then DW.db.mapList.scale = true end
  if DW.db.mapList.collapsed == nil then DW.db.mapList.collapsed = true end -- starts minimized
  overlay:SetScript("OnSizeChanged", function() DW:PlaceMapList() end)
  DW:PlaceMapList()
end

local function boxLine(i)
  if not boxLines[i] then
    local fs = box:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    fs:SetPoint("TOPLEFT", 8, -7 - 16 * i)
    fs:SetJustifyH("LEFT")
    boxLines[i] = fs
  end
  return boxLines[i]
end

local function updateBox()
  if not DW.db.mapList.show then box:Hide() return end
  box:SetBackdropColor(0, 0, 0, math.max(0, math.min(1, tonumber(DW.db.mapWindowAlpha) or 0.75)))
  local lineHeight = DW:StyleWindowText(box.title, "mapWindow") + 4
  local who = boxFaction()
  if DW.db.mapList.collapsed then
    local count = collectBoxRows(true)
    for _, line in ipairs(boxLines) do if line:IsShown() then line:Hide() end end
    if box.more:IsShown() then box.more:Hide() end
    box.all, box.hidden = nil, count
    if count == 0 then box:Hide() return end
    box.title:SetText("DockWatch |cff999999(" .. who .. ", " .. L["%d routes, click to show"]:format(count) .. ")|r")
    box:SetSize(math.max(160, box.title:GetStringWidth() + 16), 10 + lineHeight)
    box:Show()
    return
  end
  DW:StyleWindowText(box.more, "mapWindow")
  local rows = collectBoxRows()
  box.all = {}
  for i, row in ipairs(rows) do box.all[i] = row.text end

  -- line limit: keep the soonest departures, then show them in the usual order
  local max = DW.db.mapList.maxLines or 8
  local shown = limitedBoxRows(rows,max)
  for i, row in ipairs(shown) do
    local fs = boxLine(i)
    DW:StyleWindowText(fs, "mapWindow")
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", 8, -7 - lineHeight * i)
    fs:SetText(row.text)
    fs:Show()
  end
  for i = #shown + 1, #boxLines do boxLines[i]:Hide() end

  local hidden = #rows - #shown
  box.hidden = hidden
  if #rows == 0 then box:Hide() return end
  box.title:SetText("DockWatch |cff999999(" .. who .. ")|r")
  local h = 10 + lineHeight * (#shown + 1)
  if hidden > 0 then
    box.more:ClearAllPoints()
    box.more:SetPoint("TOPLEFT", 8, -7 - lineHeight * (#shown + 1))
    box.more:SetText(L["+%d more (hover to see all)"]:format(hidden))
    box.more:Show()
    h = h + lineHeight
  else
    box.more:Hide()
  end
  local w = math.max(160, box.title:GetStringWidth() + 16)
  for i = 1, #shown do w = math.max(w, boxLines[i]:GetStringWidth() + 16) end
  if box.more:IsShown() then w = math.max(w, box.more:GetStringWidth() + 16) end
  box:SetSize(w, h)
  box:Show()
end

---------------------------------------------------------------------------
-- setup
---------------------------------------------------------------------------
-- This runs in the Dev package only, during an explicitly started capture.
local function profileMapWork(stats, name, work, ...)
  local started = debugprofilestop()
  work(...)
  DW:RecordMapCPU(stats, name, debugprofilestop() - started)
end

local function keepSlowMapFrame(stats, sections, context, total, elapsed)
  local over = stats.mapFramesOver
  if total > 1 then over[1] = over[1] + 1 end
  if total > 5 then over[5] = over[5] + 1 end
  if total > 10 then over[10] = over[10] + 1 end
  local slow = stats.slowMapFrames
  local worst = slow[8]
  if worst and total <= worst.totalMs then return end
  local snapshot = { totalMs = total, clientFrameMs = elapsed * 1000,
    offsetSeconds = GetTime() - stats.startedAt, sections = {} }
  for key, value in pairs(context) do snapshot[key] = value end
  for name, value in pairs(sections) do snapshot.sections[name] = value end
  local index = #slow + 1
  while index > 1 and slow[index - 1].totalMs < total do index = index - 1 end
  table.insert(slow, index, snapshot)
  if #slow > 8 then table.remove(slow, 9) end
end

local function init()
  if driver or not WorldMapFrame then return end
  canvas = WorldMapFrame:GetCanvas()
  local sc = WorldMapFrame.ScrollContainer or canvas:GetParent()
  overlay = CreateFrame("Frame", nil, sc)
  overlay:SetAllPoints(sc)
  overlayBaseLevel = sc:GetFrameLevel() + 2000
  overlay:SetFrameLevel(overlayBaseLevel)
  overlay:SetClipsChildren(true)
  -- route lines sit under the pins (pins are at overlay level + 10)
  lineFrame = CreateFrame("Frame", nil, overlay)
  lineFrame:SetAllPoints(overlay)
  lineFrame:SetFrameLevel(overlay:GetFrameLevel() + 5)
  -- child of the map, so this only runs while the map is open
  driver = CreateFrame("Frame", nil, WorldMapFrame)
  local wasStitched = openMapStitched() and true or false
  local lastU, lastV, lastZoom, lastWidth, lastHeight, lastLeft, lastTop, lastScale
  local lastOverlayWidth, lastOverlayHeight, lastOverlayLeft, lastOverlayTop, lastOverlayScale
  local lastStyledScale
  local linesPending
  local sections, context = {}, {}
  local opened = true
  driver:SetScript("OnHide", function() opened = true end)
  local function updateMap(dt)
    elapsed = elapsed + dt
    local stitched = openMapStitched() and true or false
    local timed = elapsed >= 0.1
    -- Blizzard maps retain DockWatch's original 10 Hz update. OpenMap's
    -- animated canvas needs the visual layer on each frame that it moves.
    if not stitched and not timed and not linesPending and not pinBuild then return end
    if timed then elapsed = 0 end
    if mapOptionsPending then
      mapOptionsPending = nil
      DW:PlaceMapList()
    end
    local mapID = WorldMapFrame:GetMapID()
    local viewChanged = true
    if stitched then
      local u, v, zoom
      if OpenMapAPI.GetView then u, v, zoom = OpenMapAPI.GetView() end
      local width, height = canvas:GetWidth(), canvas:GetHeight()
      local left, top, scale = canvas:GetLeft(), canvas:GetTop(), canvas:GetEffectiveScale()
      local ow, oh = overlay:GetWidth(), overlay:GetHeight()
      local ol, ot, os = overlay:GetLeft(), overlay:GetTop(), overlay:GetEffectiveScale()
      viewChanged = u ~= lastU or v ~= lastV or zoom ~= lastZoom
        or width ~= lastWidth or height ~= lastHeight or left ~= lastLeft or top ~= lastTop or scale ~= lastScale
        or ow ~= lastOverlayWidth or oh ~= lastOverlayHeight or ol ~= lastOverlayLeft or ot ~= lastOverlayTop or os ~= lastOverlayScale
      lastU, lastV, lastZoom = u, v, zoom
      lastWidth, lastHeight, lastLeft, lastTop, lastScale = width, height, left, top, scale
      lastOverlayWidth, lastOverlayHeight, lastOverlayLeft, lastOverlayTop, lastOverlayScale = ow, oh, ol, ot, os
    end
    local overlayLevel = overlayBaseLevel
    if stitched and OpenMapAPI.ArtTopLevel then
      local top = OpenMapAPI.ArtTopLevel()
      if top then overlayLevel = math.min(9950, math.max(overlayLevel, top + 20)) end
    end
    local levelChanged = overlay:GetFrameLevel() ~= overlayLevel
    local mapChanged = mapID ~= lastMap or stitched ~= wasStitched
    -- A stitched-to-stitched host switch changes projection, not the pin list.
    local rebuildPins = DW.dirty or (mapChanged and (not stitched or not wasStitched or lastMap == nil or DW.mapCPUBaseline))
    local rebuildNeeded = rebuildPins or mapChanged
    -- The same 10 Hz cadence used by the standard map is enough when the
    -- stitched view is stationary. Camera motion still updates every frame.
    local stats = DW.mapCPUCapture
    if stats then
      if stitched and viewChanged then stats.viewChanges = stats.viewChanges + 1 end
      context.mapID, context.stitched = mapID, stitched
      context.viewChanged, context.mapChanged = viewChanged, mapChanged
      context.rebuiltPins, context.opened = rebuildPins and true or false, opened
    end
    if stitched and not timed and not viewChanged and not levelChanged and not rebuildNeeded and not linesPending and not pinBuild and not DW.mapCPUBaseline then return end
    local refreshDepartures = timed or rebuildNeeded or opened
    opened = false
    if levelChanged then
      overlay:SetFrameLevel(overlayLevel)
      lineFrame:SetFrameLevel(overlayLevel + 5)
      if box then box:SetFrameLevel(overlayLevel + 50) end
      for _, p in ipairs(active) do
        p:SetFrameLevel(overlayLevel + (p.kind == "dock" and 12 or 10))
      end
    end
    local mapScale = mapVisualScale()
    local stagePins = rebuildPins and (lastMap == nil or pinBuild ~= nil)
    local deferInitialLines = lastMap == nil and rebuildPins and DW.db and DW.db.routeLines ~= false
    local wasLinesPending = linesPending
    if rebuildNeeded then
      DW.dirty, lastMap = false, mapID
      wasStitched = stitched
      spanStamp = spanStamp + 1
      if rebuildPins then
        if stats then profileMapWork(stats, "rebuildPins", rebuild, mapScale, stagePins)
        else rebuild(mapScale, stagePins) end
      end
    end
    if rebuildNeeded or linesPending then
      linesPending = deferInitialLines
      if not linesPending then
        if stats then profileMapWork(stats, "rebuildLines", rebuildLines) else rebuildLines() end
      end
    end
    -- Let the initial line frame run on its own before continuing the pool.
    if pinBuild and not wasLinesPending then
      if stats then profileMapWork(stats, "pinBatch", buildPinBatch, mapScale)
      else buildPinBatch(mapScale) end
    end
    if timed or rebuildNeeded or mapScale ~= lastStyledScale or DW.mapCPUBaseline then
      lastStyledScale = mapScale
      local styleStarted = stats and debugprofilestop()
      for _, p in ipairs(active) do
        local visual = pinVisualScale(p, mapScale)
        stylePinSize(p, visual)
        if p.ptr and p.pointerScale ~= mapScale then
          p.pointerScale = mapScale
          p.ptr:SetThickness(1.5 * mapScale)
        end
      end
      if stats then DW:RecordMapCPU(stats, "styles", debugprofilestop() - styleStarted) end
    end
    if stats then
      profileMapWork(stats, "markers", update, refreshDepartures)
      if not linesPending then profileMapWork(stats, "lines", drawLines, mapScale) end
    else
      update(refreshDepartures)
      if not linesPending then drawLines(mapScale) end
    end
    if timed then
      hookHandyNotes()
      boxElapsed = boxElapsed + 0.1
      if boxElapsed >= 1 then
        boxElapsed = 0
        -- has a boat set off or docked? (once a second is plenty)
        if not linesPending and DW.db and DW.db.lineDirOnly ~= false then
          if stats then profileMapWork(stats, "checkLines", checkLines) else checkLines() end
        end
        if stats then
          profileMapWork(stats, "mapList", updateBox)
          profileMapWork(stats, "tooltip", refreshTooltip)
        else
          updateBox()
          refreshTooltip()
        end
      end
    end
  end
  driver:SetScript("OnUpdate", function(_, dt)
    local stats = DW.mapCPUCapture
    if stats then
      wipe(sections)
      wipe(context)
      stats.frameSections = sections
      local started = debugprofilestop()
      updateMap(dt)
      local total = debugprofilestop() - started
      stats.frameSections = nil
      DW:RecordMapCPU(stats, "mapDriver", total)
      context.activePins = #active
      keepSlowMapFrame(stats, sections, context, total, dt)
    else
      updateMap(dt)
    end
  end)
  buildBox()
end

function DW:SetupMap()
  if WorldMapFrame then
    init()
  elseif EventUtil and EventUtil.ContinueOnAddOnLoaded then
    EventUtil.ContinueOnAddOnLoaded("Blizzard_WorldMap", init)
  end
end

function DW:RefreshDockTimerSizes()
  local scale = mapVisualScale()
  for _, pin in ipairs(active) do
    if pin.kind == "dock" or pin.kind == "tramEntrance" then
      stylePinSize(pin, pinVisualScale(pin, scale))
    end
  end
end

function DW:RefreshHolidayMapPins()
  local scale = mapVisualScale()
  for _, pin in ipairs(active) do stylePinSize(pin, pinVisualScale(pin, scale)) end
end

function DW:RefreshMap()
  for _, pin in ipairs(active) do
    self:StyleMapCountdown(pin)
  end
  DW.dirty = true
end

-- Read-only live diagnostic: includes schedules learned since the last reload.
function DW:DockTimerReport(query)
  query = (query or ""):lower()
  local found = 0
  for id, route in pairs(self.db.routes or {}) do
    local names = self:DisplayName(route, route.a) .. " | " .. self:DisplayName(route, route.b)
    if query == "" or (names .. " | " .. id):lower():find(query, 1, true) then
      found = found + 1
      local pins, visible = 0, 0
      for _, pin in ipairs(active) do
        if pin.kind == "dock" and pin.route == route then
          pins = pins + 1
          if pin:IsVisible() then visible = visible + 1 end
        end
      end
      print("DockWatch: " .. names)
      print(("  route %s; %d timer pins, %d visible"):format(id, pins, visible))
      for _, from in ipairs({route.a, route.b}) do
        local path = self:GetPath(route, from)
        local departure = self:NextDeparture(route, from, self.Now())
        print(("  %s: next %s; path points %d"):format(self:DisplayName(route, from),
          departure and self.fmt(math.max(0, departure - self.Now())) or "unknown", path and #path or 0))
      end
    end
  end
  if found == 0 then print("DockWatch: no matching routes") end
end
