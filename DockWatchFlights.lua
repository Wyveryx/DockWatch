-- Flight-master timers. Route geometry is shipped separately in
-- DockWatchFlightData.lua; this file only reads the live taxi route, times the
-- flight, and learns a shared base speed after an ordinary landing.

local ADDON, ns = ...
if ns.DISABLED then return end
local DW, L = ns.DW, ns.L
local IS_DEV = DW.IS_DEV == true
local DEFAULT_SPEED = 30.4
local CLOCK_ICON = "Interface\\Icons\\INV_Misc_PocketWatch_01"
local pending, flight, events, hooked, flightBar
local quartzFlight, quartzBar, restoreToken
local positionProgress, positionElapsed, flightDiagnostic
local inWorld = true
local previousTaxi, positionTaxi
local MAX_SAVED_AGE = 24 * 60 * 60
local MAX_DIAGNOSTICS = 400
local LANDING_RADIUS = 80
local POSITION_START_RADIUS = 70
local POSITION_ROUTE_RADIUS = 32
local POSITION_MATCH_SECONDS = 8

-- These nodes can be missing from the ordinary flight map. The IDs and
-- directions are in the shipped waypoint data.
local DIRECT_TAXI_NODES = {
  [22] = { name = "Thunder Bluff", faction = "Horde" },
  [27] = { name = "Rut'theran Village", faction = "Alliance" },
  [62] = { name = "Nighthaven", faction = "Alliance" },
  [63] = { name = "Nighthaven", faction = "Horde" },
  [84] = { name = "Plaguewood Tower", faction = "Neutral" },
  [85] = { name = "Northpass Tower", faction = "Neutral" },
  [86] = { name = "Eastwall Tower", faction = "Neutral" },
  [87] = { name = "Crown Guard Tower", faction = "Neutral" },
}

local function enabled()
  return DW.db and DW.db.flightTimers == true
end

local function announcementsEnabled()
  return DW.db and DW.db.flightAnnounce == true
end

local function speed()
  return (DW.db and tonumber(DW.db.flightSpeed)) or DEFAULT_SPEED
end

local function elapsed()
  if not flight then return 0 end
  if flight.startedAt then return math.max(0, DW.Now() - flight.startedAt) end
  return flight.started and math.max(0, GetTime() - flight.started) or 0
end

local function shortNodeName(name)
  return type(name) == "string" and (name:match("^%s*([^,]+)") or name) or "?"
end

local function saveFlight()
  if not (DW.db and flight) then return end
  local now = DW.Now()
  DW.db.activeFlight = {
    version = 1,
    fromNodeId = flight.fromNodeId, toNodeId = flight.toNodeId,
    fromName = flight.fromName, toName = flight.toName,
    yards = flight.yards, duration = flight.duration,
    legs = flight.legs,
    speedMultiplier = flight.speedMultiplier,
    effectiveSpeed = flight.effectiveSpeed,
    speedVerified = flight.speedVerified == true,
    startedAt = flight.startedAt,
    elapsedAtSave = elapsed(), savedAt = now,
    early = flight.early == true,
    paused = flight.paused == true,
    destination = flight.destination,
    announcement = flight.announcement,
  }
end

local function clearSavedFlight()
  if DW.db then DW.db.activeFlight = nil end
end

local function checkpointFlight()
  local saved = DW.db and DW.db.activeFlight
  if not (flight and saved) then return end
  saved.elapsedAtSave = elapsed()
  saved.savedAt = DW.Now()
  saved.paused = flight.paused == true
  saved.duration = flight.duration
  saved.speedMultiplier = flight.speedMultiplier
  saved.effectiveSpeed = flight.effectiveSpeed
  saved.speedVerified = flight.speedVerified == true
end

local function quartzModules()
  -- Quartz does not publish a flight-timer extension API. Keep this optional,
  -- version-coupled compatibility probe fully contained so API drift cannot
  -- escape into the flight-timing core.
  local ok, qflight, player = pcall(function()
    -- LibStub is a callable table in normal installations, not a Lua function.
    if not LibStub then return end
    local ace = LibStub("AceAddon-3.0", true)
    local quartz = ace and ace:GetAddon("Quartz3", true)
    if not quartz then return end
    local flightModule = quartz:GetModule("Flight", true)
    local playerModule = quartz:GetModule("Player", true)
    if not (flightModule and playerModule and playerModule.Bar) then return end
    if flightModule.IsEnabled and not flightModule:IsEnabled() then return end
    if playerModule.IsEnabled and not playerModule:IsEnabled() then return end
    return flightModule, playerModule
  end)
  if ok then return qflight, player end
end

local function stopQuartz()
  if not quartzFlight then return end
  local bar = quartzBar
  if bar then
    pcall(function()
      bar.casting, bar.channeling, bar.fadeOut = nil, nil, nil
      bar:Hide()
    end)
  end
  quartzFlight, quartzBar = nil, nil
end

function DW:CanUseQuartzFlightBar()
  if flight and flight.quartzFallback then return false end
  local module = quartzModules()
  return module ~= nil and type(module.BeginFlight) == "function"
end

local function flightDisplaySnapshot()
  if not flight then return end
  local passed = elapsed()
  return {
    token = flight,
    duration = flight.duration,
    elapsed = passed,
    remaining = flight.duration and math.max(0, flight.duration - passed) or nil,
    fromName = flight.fromName,
    toName = flight.toName,
  }
end

local function startQuartz(snapshot)
  if not (snapshot and snapshot.duration and snapshot.remaining > 0) then return false end
  local qflight, player = quartzModules()
  if not (qflight and type(qflight.BeginFlight) == "function") then return false end
  local origin = shortNodeName(snapshot.fromName)
  local destination = shortNodeName(snapshot.toName)
  local descriptor = origin .. " to " .. destination
  -- Claim the candidate bar before starting it so a partial BeginFlight or
  -- follow-up field failure can always be cleaned up by stopQuartz().
  quartzFlight, quartzBar = snapshot.token, player.Bar
  local ok = pcall(function()
    qflight:BeginFlight(snapshot.duration, descriptor)
    -- Quartz normally treats BeginFlight as a brand-new trip. Backdate its
    -- start so a restored flight keeps both its original total and progress.
    player.Bar.startTime = GetTime() - snapshot.elapsed
    player.Bar.endTime = player.Bar.startTime + snapshot.duration
    if player.Bar.Icon then player.Bar.Icon:SetTexture(CLOCK_ICON) end
  end)
  if not ok then stopQuartz() end
  return ok
end

local function updateQuartz(snapshot)
  if not (snapshot and quartzFlight == snapshot.token and quartzBar) then return false end
  local ok = pcall(function()
    quartzBar.startTime = GetTime() - snapshot.elapsed
    quartzBar.endTime = quartzBar.startTime + snapshot.duration
  end)
  if not ok then stopQuartz() end
  return ok
end

local function restoreFlight(reloading)
  if flight or not (DW.db and DW.db.activeFlight) then return flight ~= nil end
  if not (enabled() or announcementsEnabled()) then clearSavedFlight() return false end
  local saved, now = DW.db.activeFlight, DW.Now()
  local age = type(saved.startedAt) == "number" and (now - saved.startedAt) or nil
  if saved.version ~= 1 or not age or age < -10 or age > MAX_SAVED_AGE then
    clearSavedFlight()
    return false
  end
  if not (UnitOnTaxi and UnitOnTaxi("player")) then return false end
  if not saved.legs and saved.fromNodeId and saved.toNodeId and DW.FLIGHT_PATH_LENGTHS then
    local key = saved.fromNodeId * 10000 + saved.toNodeId
    local yards = DW.FLIGHT_PATH_LENGTHS[key]
    if yards and yards == saved.yards then saved.legs = { { key = key, yards = yards } } end
  end
  -- A persisted checkpoint is authoritative when a saved flight is restored.
  -- Same-session /reload is verified; other interruption types remain pending.
  local hasCheckpoint = type(saved.elapsedAtSave) == "number"
  local passed = hasCheckpoint and math.max(0, saved.elapsedAtSave) or math.max(0, age)
  local positioned = positionElapsed and positionElapsed(saved)
  -- Preserve the last observed flight speed across a same-session reload so
  -- the restored ETA does not jump merely because live verification is still
  -- pending. Only canonical multipliers are trusted from SavedVariables; the
  -- sampler below can still correct a genuinely missing Frequent Flier bonus.
  local resumeMultiplier = tonumber(saved.speedMultiplier) == 1.2 and 1.2 or 1
  local resumeEffective = tonumber(saved.effectiveSpeed)
  if positioned and resumeEffective then
    local progress = positionProgress(saved)
    if progress then positioned = progress / resumeEffective end
  end
  if positioned then passed = positioned end
  flight = {
    fromNodeId = saved.fromNodeId, toNodeId = saved.toNodeId,
    fromName = saved.fromName, toName = saved.toName,
    yards = saved.yards, duration = saved.duration,
    legs = saved.legs,
    speedMultiplier = resumeMultiplier,
    effectiveSpeed = resumeEffective,
    -- A restored flight starts from the saved estimate, but live motion must
    -- verify it again after the world settles. verifyFlightSpeed deliberately
    -- never writes permanent calibration for restored/mixed-speed flights.
    speedVerified = false,
    preRestoreSpeedVerified = saved.speedVerified == true,
    startedAt = now - passed,
    started = GetTime() - passed,
    early = saved.early == true,
    destination = saved.destination,
    announcement = reloading and saved.announcement or nil,
    controlLostAt = GetTime(),
    sawTaxi = true,
    restored = true,
    paused = (not positioned and (saved.paused == true or hasCheckpoint)) or nil,
    positioned = positioned ~= nil,
  }
  if flight.yards and flight.effectiveSpeed then
    flight.duration = flight.yards / flight.effectiveSpeed
  end
  flightDiagnostic("restored", flight)
  DW:UpdateFlightBar()
  return true
end

local function scheduleRestore(reloading)
  if not (DW.db and DW.db.activeFlight) then return end
  local token = {}
  restoreToken = token
  local function attempt(n)
    if restoreToken ~= token or flight then return end
    if restoreFlight(reloading) then return end
    if n < 3 then
      C_Timer.After(n == 1 and 0.5 or 1.0, function() attempt(n + 1) end)
    elseif not (UnitOnTaxi and UnitOnTaxi("player")) then
      clearSavedFlight()
    end
  end
  C_Timer.After(0, function() attempt(1) end)
end

-- Match the player's current world position to the shipped Blizzard taxi
-- spline. This tells us how far the server actually moved the taxi while the
-- UI was unavailable, without guessing from wall-clock time.
positionProgress = function(saved, limit, x, y, z, instance)
  if not (UnitPosition and saved and saved.yards and saved.yards > 0
      and type(saved.legs) == "table" and DW.FLIGHT_PATH_POINTS) then return end
  if x == nil then x, y, z, instance = UnitPosition("player") end
  if not (x and y and z and instance) then return end
  -- This client currently reports z=0 on taxi routes even when DB2 altitude is
  -- nonzero. Use altitude when it is available; otherwise project X/Y onto
  -- checkpoints whose cumulative progress was still measured in full 3D.
  local useZ = z ~= 0
  local bestDistance, bestProgress, before = nil, nil, 0
  for _, leg in ipairs(saved.legs) do
    local points = DW.FLIGHT_PATH_POINTS[leg.key]
    if points then
      for n = 1, #points - 9, 5 do
        if limit and before + points[n + 4] > limit then break end
        if points[n] == instance and points[n + 5] == instance then
          local dx = points[n + 6] - points[n + 1]
          local dy = points[n + 7] - points[n + 2]
          local dz = points[n + 8] - points[n + 3]
          local length2 = dx * dx + dy * dy + (useZ and dz * dz or 0)
          local t = length2 > 0
            and ((x - points[n + 1]) * dx + (y - points[n + 2]) * dy
              + (useZ and (z - points[n + 3]) * dz or 0)) / length2 or 0
          t = math.max(0, math.min(1, t))
          local px = points[n + 1] + dx * t
          local py = points[n + 2] + dy * t
          local pz = points[n + 3] + dz * t
          local distance2 = (x - px) ^ 2 + (y - py) ^ 2
            + (useZ and (z - pz) ^ 2 or 0)
          if not bestDistance or distance2 < bestDistance then
            bestDistance = distance2
            bestProgress = before + points[n + 4] + (points[n + 9] - points[n + 4]) * t
          end
        end
      end
    end
    before = before + (tonumber(leg.yards) or 0)
  end
  -- Normal taxi positions lie almost exactly on the spline. Reject a wildly
  -- different coordinate system or stale route rather than applying it.
  if not bestDistance or bestDistance > 250 * 250 then return end
  return math.max(0, math.min(saved.yards, bestProgress)), math.sqrt(bestDistance)
end

positionElapsed = function(saved)
  local progress = positionProgress(saved)
  if not (progress and saved.duration) then return end
  local effective = tonumber(saved.effectiveSpeed)
  local passed = effective and (progress / effective)
    or (saved.duration * progress / saved.yards)
  return math.max(0, math.min(saved.duration, passed))
end

-- Persistent test-build telemetry. This deliberately records raw inputs and
-- decisions rather than trying to diagnose them in game. The bounded log is
-- written with DockWatchDevDB on logout/reload, so no chat capture is needed.
flightDiagnostic = function(event, subject, knownProgress, knownOffset)
  if not (IS_DEV and DW.db) then return end
  local item = subject or flight or pending or (DW.db and DW.db.activeFlight)
  local x, y, z, instance
  if UnitPosition then x, y, z, instance = UnitPosition("player") end
  local progress, offset = knownProgress, knownOffset
  if progress == nil and item then progress, offset = positionProgress(item) end
  local log = DW.db.flightDiagnostics
  if type(log) ~= "table" then log = {} DW.db.flightDiagnostics = log end
  log[#log + 1] = {
    event = event, serverTime = DW.Now(), uptime = GetTime(),
    onTaxi = UnitOnTaxi and UnitOnTaxi("player") == true or false,
    x = x, y = y, z = z, instance = instance,
    progress = progress, projectionOffset = offset,
    fromNodeId = item and item.fromNodeId, toNodeId = item and item.toNodeId,
    yards = item and item.yards, duration = item and item.duration,
    effectiveSpeed = item and item.effectiveSpeed,
    speedMultiplier = item and item.speedMultiplier,
    speedVerified = item and item.speedVerified == true or false,
    startedAt = item and item.startedAt,
    elapsed = item == flight and elapsed() or nil,
    elapsedAtSave = item and item.elapsedAtSave,
    savedAt = item and item.savedAt,
    paused = item and item.paused == true or false,
    restored = item and item.restored == true or false,
    positioned = item and item.positioned == true or false,
  }
  while #log > MAX_DIAGNOSTICS do table.remove(log, 1) end
end

local function frequentFlierSelected()
  if not (C_Traits and C_Traits.GetConfigIDByTreeID and C_Traits.GetNodeInfo) then return false end
  local ok, configID = pcall(C_Traits.GetConfigIDByTreeID, 1188)
  if not ok or not configID then return false end
  local got, node = pcall(C_Traits.GetNodeInfo, configID, 110300)
  return got and node and (node.activeRank or 0) > 0
end

-- Start with the selected talent's advertised bonus. Positional sampling below
-- verifies whether the client actually applies it and corrects either way.
local function speedMultiplier()
  return frequentFlierSelected() and 1.2 or 1
end

local function verifyFlightSpeed()
  if not (flight and flight.yards and flight.legs and not flight.speedVerified) then return end
  local progress = positionProgress(flight)
  if not progress then return end
  local now = GetTime()
  -- Sample after takeoff acceleration, then over a long enough span that
  -- checkpoint rounding cannot be mistaken for a 20% speed difference.
  if not flight.speedSampleAt then
    if progress >= 300 then
      flight.speedSampleAt, flight.speedSampleDistance = now, progress
    end
    return
  end
  local seconds = now - flight.speedSampleAt
  if seconds < 6 then return end
  local measured = (progress - flight.speedSampleDistance) / seconds
  local normal = speed()
  if measured < normal * 0.65 or measured > normal * 1.5 then
    flight.speedSampleAt, flight.speedSampleDistance = now, progress
    return
  end
  local normalError = math.abs(measured - normal)
  local fastError = math.abs(measured - normal * 1.2)
  local mult = fastError < normalError and 1.2 or 1
  flightDiagnostic("speed_verified_before", flight, progress)
  flight.speedMultiplier = mult
  flight.effectiveSpeed = measured
  flight.duration = flight.yards / flight.effectiveSpeed
  local passed = progress / flight.effectiveSpeed
  flight.startedAt = DW.Now() - passed
  flight.started = GetTime() - passed
  flight.speedVerified = true
  -- Only an uninterrupted flight is a clean calibration sample. A restored
  -- flight can legitimately resume without the Frequent Flier bonus and must
  -- not teach that mixed-speed trip back into the shared base speed.
  if not flight.restored then
    local learnedBase = measured / mult
    if learnedBase > normal * 0.75 and learnedBase < normal * 1.33 then
      DW.db.flightSpeed = normal + (learnedBase - normal) * 0.25
    end
  end
  flightDiagnostic("speed_verified_after", flight, progress)
  stopQuartz() -- restart with the verified total and current progress
end

local function routeInfo(slot, needDestination)
  if type(slot) ~= "number" then return end
  local hops = TaxiGetNodeSlot and GetNumRoutes and GetNumRoutes(slot) or 0
  if hops < 1 and not needDestination then return end
  local mapID = GetTaxiMapID and GetTaxiMapID()
  local nodes = mapID and C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and C_TaxiMap.GetAllTaxiNodes(mapID)
  local idBySlot, destinationNode = {}, nil
  for _, node in ipairs(nodes or {}) do
    idBySlot[node.slotIndex] = node.nodeID
    if node.slotIndex == slot then destinationNode = node end
  end
  local startSlot = hops > 0 and TaxiGetNodeSlot(slot, 1, true)
  local yards, complete, legs = 0, true, {}
  local fromID, toID, finalPath = idBySlot[startSlot], nil, nil
  for hop = 1, hops do
    local a = idBySlot[TaxiGetNodeSlot(slot, hop, true)]
    local b = idBySlot[TaxiGetNodeSlot(slot, hop, false)]
    local path = a and b and a * 10000 + b
    local distance = path and DW.FLIGHT_PATH_LENGTHS and DW.FLIGHT_PATH_LENGTHS[path]
    if distance then
      yards = yards + distance
      legs[#legs + 1] = { key = path, yards = distance }
    else
      complete = false
    end
    toID = b or toID
    finalPath = path
  end
  local fromName = startSlot and TaxiNodeName and TaxiNodeName(startSlot) or "?"
  local toName = TaxiNodeName and TaxiNodeName(slot) or (destinationNode and destinationNode.name) or "?"
  local mult = speedMultiplier()
  local duration = complete and yards > 0
    and yards / (speed() * mult) or nil
  local destination
  if needDestination then
    local points = finalPath and DW.FLIGHT_PATH_POINTS and DW.FLIGHT_PATH_POINTS[finalPath]
    if points and #points >= 5 then
      destination = { points[#points-4], points[#points-3], points[#points-2] }
    elseif destinationNode and destinationNode.position and C_Map and C_Map.GetWorldPosFromMapPos then
      local ok, instance, point = pcall(C_Map.GetWorldPosFromMapPos, mapID, destinationNode.position)
      if ok and type(instance) == "number" and point then
        local x, y = point:GetXY()
        destination = { instance, x, y }
      end
    end
  end
  return {
    fromNodeId = fromID, toNodeId = toID,
    fromName = fromName, toName = toName,
    yards = complete and yards or nil, legs = complete and legs or nil,
    duration = duration, speedMultiplier = mult,
    effectiveSpeed = duration and speed() * mult or nil, destination = destination,
  }
end

function DW:FlightEstimateForSlot(slot)
  return enabled() and routeInfo(slot) or nil
end

function DW:GetCurrentFlight()
  if not enabled() or not flight then return nil end
  local passed = elapsed()
  return {
    fromNodeId = flight.fromNodeId, toNodeId = flight.toNodeId,
    fromName = flight.fromName, toName = flight.toName,
    duration = flight.duration,
    elapsed = passed,
    arrivesAt = flight.duration and (flight.startedAt + flight.duration) or nil,
    arrivesIn = flight.duration and math.max(0, flight.duration - passed) or nil,
    approximate = true,
    speedMultiplier = flight.speedMultiplier,
  }
end

function DW:FlightAnnouncementPreview()
  if flight then
    local snapshot = flightDisplaySnapshot()
    return shortNodeName(snapshot.toName), snapshot.remaining
  end
  -- Stormwind to Booty Bay uses the same shipped length as the flight timer.
  local yards = self.FLIGHT_PATH_LENGTHS and self.FLIGHT_PATH_LENGTHS[20019]
  return L["Booty Bay"], yards and yards / (speed() * speedMultiplier()) or nil
end

local function displayFlightTime(seconds)
  if seconds and seconds > 0 then seconds = math.ceil(seconds) end
  return DW.fmt(seconds)
end
DW.FlightDisplayTime = displayFlightTime

function DW:FlightRow()
  if DW.db.flightDisplay == "bar" or DW.db.flightDisplay == "quartz" then return nil end
  local fl = self:GetCurrentFlight()
  if not fl then return nil end
  local text = fl.arrivesIn and L["Flying to %s, arriving in %s"]:format(
    fl.toName or "?", "|cffffffff" .. displayFlightTime(fl.arrivesIn) .. "|r")
    or L["Flying to %s (time unknown)"]:format(fl.toName or "?")
  return { text = text, to = fl.toName, arr = fl.arrivesAt, trip = fl.duration, flying = true }
end

local function createFlightBar()
  if flightBar then return flightBar end
  local bar = CreateFrame("StatusBar", "DockWatchFlightCastBar", UIParent, "BackdropTemplate")
  bar:SetSize(210, 24)
  local saved = DW.db and DW.db.flightBar
  if saved and saved[1] then
    bar:SetPoint(saved[1], UIParent, saved[2], saved[3], saved[4])
  else
    bar:SetPoint("CENTER", UIParent, "CENTER", 0, -165)
  end
  bar:SetFrameStrata("MEDIUM")
  bar:SetMovable(true)
  bar:SetClampedToScreen(true)
  bar:EnableMouse(true)
  bar:RegisterForDrag("LeftButton")
  bar:SetScript("OnDragStart", function(self)
    if not DW.db.locked then self:StartMoving() end
  end)
  bar:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local point, _, relativePoint, x, y = self:GetPoint()
    DW.db.flightBar = { point, relativePoint, x, y }
  end)
  bar:SetScript("OnEnter", function(self)
    if DW.db.locked then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine(L["Drag to move"], 0.7, 0.7, 0.7)
    GameTooltip:Show()
  end)
  bar:SetScript("OnLeave", function() GameTooltip:Hide() end)
  bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
  bar:SetStatusBarColor(0.2, 0.65, 1)
  bar:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8",
    edgeFile = "Interface\\Buttons\\WHITE8x8", edgeSize = 1 })
  bar:SetBackdropColor(0.03, 0.03, 0.03, 0.9)
  bar:SetBackdropBorderColor(0, 0, 0, 1)
  bar.bg = bar:CreateTexture(nil, "BACKGROUND")
  bar.bg:SetAllPoints()
  bar.bg:SetColorTexture(0.06, 0.06, 0.06, 0.9)
  bar.icon = bar:CreateTexture(nil, "ARTWORK")
  bar.icon:SetTexture(CLOCK_ICON)
  bar.icon:SetSize(24, 24)
  bar.icon:SetPoint("RIGHT", bar, "LEFT", -4, 0)
  bar.text = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  bar.text:SetPoint("LEFT", bar, "LEFT", 5, 0)
  bar.text:SetPoint("RIGHT", bar, "RIGHT", -45, 0)
  bar.text:SetJustifyH("LEFT")
  bar.time = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  bar.time:SetPoint("RIGHT", bar, "RIGHT", -5, 0)
  bar:Hide()
  flightBar = bar
  return bar
end

function DW:UpdateFlightBar()
  local display = DW.db and DW.db.flightDisplay or "window"
  local preview = DW.db and DW.db.positioning and display == "bar"
  if display == "quartz" and enabled() and flight then
    local snapshot = flightDisplaySnapshot()
    local _, quartzPlayer = quartzModules()
    local quartzReady = quartzPlayer ~= nil
    if quartzFlight == flight and not quartzReady then stopQuartz() end
    if quartzReady and (quartzFlight == flight or startQuartz(snapshot))
        and updateQuartz(snapshot) then
      flight.quartzFallback = nil
      -- DockWatch continually re-anchors the ETA from live spline progress.
      -- Keep Quartz on that same clock instead of leaving it on the one-time
      -- values supplied when the restored bar was first created.
      if flightBar then flightBar:Hide() end
      return
    end
    stopQuartz()
    flight.quartzFallback = true
    -- Quartz is absent, disabled or unavailable: use DockWatch's own bar.
    display = "bar"
  elseif quartzFlight then
    stopQuartz()
  end
  if display ~= "bar" or (not preview and (not enabled() or not flight)) then
    if flightBar then flightBar:Hide() end
    return
  end
  local bar = createFlightBar()
  local size = DW:StyleWindowText(bar.text, "flightWindow")
  DW:StyleWindowText(bar.time, "flightWindow")
  local alpha = math.max(0, math.min(1, tonumber(DW.db.flightWindowAlpha) or 0.9))
  bar:SetBackdropColor(0.03, 0.03, 0.03, alpha)
  bar.bg:SetColorTexture(0.06, 0.06, 0.06, alpha)
  local height = math.max(24, size + 10)
  bar:SetSize(math.max(210, size * 20), height)
  bar.icon:SetSize(height, height)
  bar.text:ClearAllPoints()
  bar.text:SetPoint("LEFT", bar, "LEFT", 5, 0)
  bar.text:SetPoint("RIGHT", bar, "RIGHT", -math.max(45, size * 5), 0)
  if preview and not flight then
    bar:SetMinMaxValues(0, 1)
    bar:SetValue(0.55)
    bar.text:SetText(L["Drag to position the flight timer"])
    bar.time:SetText("")
    bar:Show()
    return
  end
  local snapshot = flightDisplaySnapshot()
  bar.text:SetText(L["Flying to %s"]:format(snapshot.toName or "?"))
  if snapshot.duration then
    bar:SetMinMaxValues(0, snapshot.duration)
    bar:SetValue(math.min(snapshot.elapsed, snapshot.duration))
    bar.time:SetText(displayFlightTime(snapshot.remaining))
  else
    bar:SetMinMaxValues(0, 1)
    bar:SetValue(0)
    bar.time:SetText("?")
  end
  bar:Show()
end

local function alive()
  return not (UnitIsDeadOrGhost and UnitIsDeadOrGhost("player"))
end

local function flightAudienceAvailable(channel)
  if not (IsInGroup and IsInGroup()) then return false end
  if channel == "GUILD" then return IsInGuild and IsInGuild() end
  local raid = IsInRaid and IsInRaid()
  return channel == "RAID" and raid or channel == "PARTY" and not raid
end

local function sendFlightAnnouncement(state, seconds, landed)
  local solo = not (IsInGroup and IsInGroup())
  local localOnly = IS_DEV and (solo or state.localOnly)
  if localOnly or flightAudienceAvailable(state.channel) then
    local text = DW:FlightAnnouncementText(shortNodeName(flight.toName), seconds, landed, state.style)
    DW:SendTravelAnnouncement(text, state.channel, localOnly)
  end
end

local function observeTaxi()
  flight.sawTaxi = true
  local state = flight.announcement
  if not state or state.attempted or flight.early or not alive() or not announcementsEnabled() then return end
  state.attempted = true
  state.localOnly = IS_DEV and not (IsInGroup and IsInGroup()) or nil
  local snapshot = flightDisplaySnapshot()
  sendFlightAnnouncement(state, snapshot.remaining and math.ceil(snapshot.remaining), false)
  saveFlight()
end

local function landedAtDestination()
  local destination = flight.destination
  if not (inWorld and flight.sawTaxi and destination and UnitPosition and alive() and not flight.early) then return false end
  local x, y, _, instance = UnitPosition("player")
  if DW.secret(x) or DW.secret(y) or DW.secret(instance) then return false end
  return x and y and destination[2] and destination[3] and instance == destination[1]
    and (x-destination[2])^2 + (y-destination[3])^2 <= LANDING_RADIUS^2
end

local function finish(normal)
  local state = flight.announcement
  if normal and state and announcementsEnabled() and landedAtDestination() then
    sendFlightAnnouncement(state, nil, true)
  end
  flightDiagnostic(normal and "landed" or "finished_abnormally", flight)
  stopQuartz()
  flight = nil
  clearSavedFlight()
  DW:UpdateFlightBar()
end

local function beginFlight(info, started)
  local now = GetTime()
  flight = info
  flight.started, flight.startedAt = started, DW.Now() - (now - started)
  flight.controlLostAt = now
  if announcementsEnabled() and flight.toName and flight.toName ~= "?" then
    flight.announcement = { channel = DW:AnnouncementChannel(true), style = DW.db.flightAnnounceStyle or "friendly" }
  end
  saveFlight()
  flightDiagnostic("started", flight)
  if UnitOnTaxi("player") then observeTaxi() end
  DW:UpdateFlightBar()
end

local function taxiPosition()
  if not UnitPosition then return end
  local x, y, z, instance = UnitPosition("player")
  if DW.secret(x) or DW.secret(y) or DW.secret(instance)
      or type(x) ~= "number" or type(y) ~= "number" or type(instance) ~= "number" then return end
  if DW.secret(z) or type(z) ~= "number" then z = 0 end
  return x, y, z, instance
end

local function mapTaxiNodes()
  local nodes = {}
  if not (C_Map and C_Map.GetBestMapForUnit and C_TaxiMap and C_TaxiMap.GetTaxiNodesForMap) then return nodes end
  local map = C_Map.GetBestMapForUnit("player")
  for _ = 1, 6 do
    if DW.secret(map) or type(map) ~= "number" or map <= 0 then break end
    for _, node in ipairs(C_TaxiMap.GetTaxiNodesForMap(map) or {}) do
      if not DW.secret(node.nodeID) and type(node.nodeID) == "number" then nodes[node.nodeID] = node end
    end
    local parent = C_Map.GetMapInfo and C_Map.GetMapInfo(map)
    map = parent and parent.parentMapID
  end
  return nodes
end

local function taxiNodeName(nodes, id, faction)
  local special, node = DIRECT_TAXI_NODES[id], nodes[id]
  local team = special and special.faction
  if not team and node and not DW.secret(node.faction) then
    local teams = Enum and Enum.FlightPathFaction
    if teams then
      if node.faction == teams.Alliance then team = "Alliance"
      elseif node.faction == teams.Horde then team = "Horde"
      elseif node.faction == teams.Neutral then team = "Neutral" end
    end
  end
  if not team or (team ~= faction and team ~= "Neutral") then return end
  local name = node and node.name
  if not DW.secret(name) and type(name) == "string" and name ~= "" then return name end
  if special then return L[special.name] end
end

local function nearbyTaxiRoutes(x, y, instance)
  local faction = DW.MyFaction and DW:MyFaction()
  if faction ~= "Alliance" and faction ~= "Horde" then return {} end
  local routes, nodes = {}, nil
  for key, points in pairs(DW.FLIGHT_PATH_POINTS or {}) do
    if #points >= 10 and points[1] == instance
        and (x - points[2]) ^ 2 + (y - points[3]) ^ 2 <= POSITION_START_RADIUS ^ 2 then
      local origin, destination = math.floor(key / 10000), key % 10000
      local yards = DW.FLIGHT_PATH_LENGTHS and DW.FLIGHT_PATH_LENGTHS[key]
      if yards and yards > 0 and origin > 0 and destination > 0 then
        nodes = nodes or mapTaxiNodes()
        local fromName, toName = taxiNodeName(nodes, origin, faction), taxiNodeName(nodes, destination, faction)
        if fromName and toName then
          local mult = speedMultiplier()
          local effectiveSpeed = speed() * mult
          routes[#routes + 1] = {
            fromNodeId = origin, toNodeId = destination, fromName = fromName, toName = toName,
            yards = yards, legs = { { key = key, yards = yards } },
            duration = yards / effectiveSpeed, speedMultiplier = mult, effectiveSpeed = effectiveSpeed,
            destination = { points[#points - 4], points[#points - 3], points[#points - 2] },
          }
        end
      end
    end
  end
  return routes
end

local function startPositionTaxi(info, started)
  positionTaxi = nil
  DW.lastPositionFlight = { at = DW.Now(), from = info.fromName, to = info.toName }
  beginFlight(info, started)
end

local function detectPositionTaxi(onTaxi)
  local tookOff = previousTaxi == false and onTaxi
  previousTaxi = onTaxi
  if not onTaxi or flight or (pending and GetTime() - pending.clicked < 5)
      or not (enabled() or announcementsEnabled()) or DW.db.activeFlight or not alive() then
    positionTaxi = nil
    return
  end
  local now = GetTime()
  if tookOff then
    positionTaxi = { started = now, nextSample = now }
  end
  local scan = positionTaxi
  if not scan or now < scan.nextSample then return end
  local age = now - scan.started
  if age >= POSITION_MATCH_SECONDS then positionTaxi = nil return end
  scan.nextSample = now + 0.35
  local x, y, z, instance = taxiPosition()
  if not x then return end
  if not scan.routes then
    -- If the first position arrives late, we no longer know the launch point.
    if age > 1 then positionTaxi = nil return end
    scan.routes = nearbyTaxiRoutes(x, y, instance)
    if #scan.routes == 1 then startPositionTaxi(scan.routes[1], scan.started) end
    if #scan.routes == 0 then positionTaxi = nil end
    return
  end

  -- Only compare the departure section. A later crossing of two paths
  -- cannot make an unrelated destination look like it fits the launch.
  local limit = POSITION_START_RADIUS + age * 60
  for i = #scan.routes, 1, -1 do
    local route = scan.routes[i]
    local progress, distance = positionProgress(route, limit, x, y, z, instance)
    if not progress or distance > POSITION_ROUTE_RADIUS then
      table.remove(scan.routes, i)
    else
      route.matchProgress = progress
    end
  end
  if #scan.routes == 0 then positionTaxi = nil return end
  if #scan.routes == 1 then
    local route = scan.routes[1]
    if route.matchProgress >= 55 and scan.lastProgress and route.matchProgress > scan.lastProgress + 5 then
      startPositionTaxi(route, scan.started)
    elseif route.matchProgress >= 55 then
      scan.lastProgress = route.matchProgress
    end
  end
end

local function onEvent(_, event, _, reloading)
  if event == "PLAYER_CONTROL_LOST" then
    if pending and GetTime() - pending.clicked < 5 then
      beginFlight(pending, GetTime())
    end
    pending = nil
  elseif event == "PLAYER_CONTROL_GAINED" then
    if inWorld and flight and not UnitOnTaxi("player") then finish(true) end
  elseif event == "PLAYER_DEAD" then
    pending, positionTaxi, previousTaxi = nil, nil, nil
    if flight then finish(false) else clearSavedFlight() end
  elseif event == "PLAYER_LEAVING_WORLD" then
    -- Saved wall-clock state survives /reload, logout and loading screens.
    -- It is restored only if the player is still on a taxi after re-entry.
    pending, positionTaxi, previousTaxi = nil, nil, nil
    if flight then saveFlight() flightDiagnostic("leaving_world", flight) end
    if flight then flight.sawTaxi = nil end
    inWorld = false
    stopQuartz()
  elseif event == "PLAYER_ENTERING_WORLD" then
    inWorld = true
    previousTaxi, positionTaxi = nil, nil
    flightDiagnostic("entering_world", nil)
    scheduleRestore(reloading == true)
  elseif event == "TAXIMAP_OPENED" then
    C_Timer.After(0, function()
      -- Forever's Flight Map uses pooled map pins, not TaxiButton globals.
      -- Hook the pin mixin once after the load-on-demand Flight Map has loaded.
      if FlightMap_FlightPointPinMixin and not DW.flightPinTooltipHooked then
        hooksecurefunc(FlightMap_FlightPointPinMixin, "OnMouseEnter", function(pin)
          if not enabled() or pin.isMapLayerTransition or not GameTooltip:IsShown() then return end
          local slot = pin.taxiNodeData and pin.taxiNodeData.slotIndex
          local info = slot and routeInfo(slot)
          if info then
            GameTooltip:AddLine(info.duration
              and ("|T" .. CLOCK_ICON .. ":14:14:0:0|t " .. L["Flight time: %s"]:format(DW.fmt(info.duration)))
              or ("|T" .. CLOCK_ICON .. ":14:14:0:0|t " .. L["Flight time: unknown"]), 0.2, 0.8, 1)
            GameTooltip:Show()
          end
        end)
        DW.flightPinTooltipHooked = true
      end
      -- Keep the older taxi frame path for clients that still show it.
      for n = 1, (NumTaxiNodes and NumTaxiNodes() or 0) do
        local button = _G["TaxiButton" .. n]
        if button and not button.DockWatchFlightTip then
          button.DockWatchFlightTip = true
          button:HookScript("OnEnter", function(self)
            if not enabled() then return end
            local info = routeInfo(self:GetID())
            if info and GameTooltip and GameTooltip:IsShown() then
              GameTooltip:AddLine(info.duration
                and ("|T" .. CLOCK_ICON .. ":14:14:0:0|t " .. L["Flight time: %s"]:format(DW.fmt(info.duration)))
                or ("|T" .. CLOCK_ICON .. ":14:14:0:0|t " .. L["Flight time: unknown"]), 0.2, 0.8, 1)
              GameTooltip:Show()
            end
          end)
        end
      end
    end)
  end
end

local function takeTaxi(slot)
  if not (enabled() or announcementsEnabled()) then return end
  local info = routeInfo(slot, announcementsEnabled())
  if info then
    info.clicked = GetTime()
    pending = info
    flightDiagnostic("selected", info)
  end
end

function DW:SetupFlights()
  if hooked then return end
  -- Telemetry belongs only to test builds. Also scrub it here so a database
  -- copied forward into a release cannot retain old diagnostic samples.
  if DW.db and not IS_DEV then DW.db.flightDiagnostics = nil end
  if type(TakeTaxiNode) ~= "function" then return end
  -- Reset calibration from earlier endpoint-offset and restored mixed-speed
  -- models once. Cruising-speed samples now calibrate uninterrupted flights.
  if DW.db and DW.db.flightSpeedModel ~= 4 then
    DW.db.flightSpeed = DEFAULT_SPEED
    DW.db.flightSpeedModel = 4
    DW.db.flightSpeedNoTrait = nil
  end
  hooksecurefunc("TakeTaxiNode", takeTaxi)
  if type(TaxiRequestEarlyLanding) == "function" then
    hooksecurefunc("TaxiRequestEarlyLanding", function()
      if flight then flight.early = true saveFlight() end
    end)
  end
  events = CreateFrame("Frame")
  events:SetScript("OnEvent", onEvent)
  events:RegisterEvent("PLAYER_CONTROL_LOST")
  events:RegisterEvent("PLAYER_CONTROL_GAINED")
  events:RegisterEvent("PLAYER_DEAD")
  events:RegisterEvent("PLAYER_LEAVING_WORLD")
  events:RegisterEvent("PLAYER_ENTERING_WORLD")
  events:RegisterEvent("TAXIMAP_OPENED")
  local updater = CreateFrame("Frame")
  local since, diagnosticSince = 0, 0
  updater:SetScript("OnUpdate", function(_, elapsed)
    since = since + elapsed
    if IS_DEV then diagnosticSince = diagnosticSince + elapsed end
    if since >= 0.1 then
      since = 0
      if not inWorld then return end
      local riding = UnitOnTaxi("player")
      if DW.secret(riding) then return end
      detectPositionTaxi(riding == true)
      local onTaxi = flight and riding
      if onTaxi then observeTaxi() end
      if flight and flight.restored and not flight.positioned and DW.db and DW.db.activeFlight then
        local positioned = positionElapsed(DW.db.activeFlight)
        if positioned then
          flight.startedAt = DW.Now() - positioned
          flight.started = GetTime() - positioned
          flight.positioned, flight.paused = true, nil
          stopQuartz() -- restart it with the position-corrected progress
        end
      end
      if onTaxi then verifyFlightSpeed() end
      -- Re-anchor from live three-dimensional route progress instead of
      -- letting a one-time reconstructed start clock accumulate error.
      if flight and flight.effectiveSpeed then
        local progress = positionProgress(flight)
        if progress then
          local passed = progress / flight.effectiveSpeed
          flight.duration = flight.yards / flight.effectiveSpeed
          flight.startedAt = DW.Now() - passed
          flight.started = GetTime() - passed
        end
      end
      -- PLAYER_CONTROL_GAINED can arrive just before UnitOnTaxi turns false.
      -- Recheck after takeoff so a missed edge cannot leave a zeroed timer up.
      if flight and not onTaxi and (flight.sawTaxi or GetTime() - flight.controlLostAt > 2) then
        finish(true)
      else
        checkpointFlight()
        DW:UpdateFlightBar()
      end
      if IS_DEV and flight and diagnosticSince >= 1 then
        diagnosticSince = 0
        flightDiagnostic("sample", flight)
      elseif not flight then
        diagnosticSince = 0
      end
    end
  end)
  hooked = true
end

