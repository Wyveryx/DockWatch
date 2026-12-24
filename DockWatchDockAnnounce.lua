-- Travel announcements are separate from addon schedule sharing.
local _, ns = ...
if ns.DISABLED then return end
local DW, L = ns.DW, ns.L
local panel
local boatChannels = { "SAY", "YELL", "GUILD", "PARTY" }
local flightChannels = { "PARTY", "RAID", "GUILD" }

function DW:AnnouncementChannelName(channel)
  local names = { SAY=L["Say"], YELL=L["Yell"], GUILD=L["Guild"], PARTY=L["Party"], RAID=L["Raid"] }
  return names[channel]
end

function DW:AnnouncementChannelChoices(isFlight)
  local choices = {}
  for _, channel in ipairs(isFlight and flightChannels or boatChannels) do
    choices[#choices+1] = {channel, self:AnnouncementChannelName(channel)}
  end
  return choices
end

function DW:AnnouncementChannel(isFlight)
  local channels = isFlight and flightChannels or boatChannels
  local choice = self.db[isFlight and "flightAnnounceChannel" or "dockAnnounceChannel"]
  for _, channel in ipairs(channels) do
    if channel == choice then return choice end
  end
  return channels[1]
end

function DW:AnnouncementChatColor(channel)
  local color = ChatTypeInfo and ChatTypeInfo[channel]
  if color then return color.r, color.g, color.b end
  return 1, 1, 1
end

function DW:SendTravelAnnouncement(text, channel, localOnly)
  if localOnly then
    if DEFAULT_CHAT_FRAME then
      DEFAULT_CHAT_FRAME:AddMessage(text, self:AnnouncementChatColor(channel))
    else
      print(text)
    end
    return true
  end
  if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then
    return false, L["Chat is temporarily unavailable."]
  end
  local send = C_ChatInfo and C_ChatInfo.SendChatMessage or SendChatMessage
  if type(send) == "function" then
    local action = self.BeginReportAction and self:BeginReportAction("Send chat announcement " .. channel)
    local ok, result = pcall(send, text, channel)
    if action then self:FinishReportAction(action, ok, result) end
    if ok and result ~= false then return true end
  end
  return false, L["DockWatch could not send the announcement."]
end

function DW:BoatAnnouncementText(destination, seconds, approximate, departing)
  local short = self.db.dockAnnounceStyle == "short"
  local template
  if departing then
    if short then
      template = approximate and L["Boat to %s departs in about %s."] or L["Boat to %s departs in %s."]
    else
      template = approximate and L["The boat to %s should leave in about %s."] or L["The boat to %s will leave in %s."]
    end
  elseif short then
    template = approximate and L["Boat to %s arrives in about %s."] or L["Boat to %s arrives in %s."]
  else
    template = approximate and L["The boat to %s should be here in about %s."] or L["The boat to %s will be here in %s."]
  end
  return template:format(destination, self.fmt(seconds))
end

function DW:FlightAnnouncementText(destination, seconds, landed, style)
  local short = (style or self.db.flightAnnounceStyle) == "short"
  if landed then
    return (short and L["Landed in %s."] or L["Just landed in %s."]):format(destination)
  end
  if seconds then
    local template = short and L["Flight to %s, ETA %s."] or L["Flying to %s, should land in about %s."]
    return template:format(destination, self.fmt(seconds))
  end
  return L["Flying to %s."]:format(destination)
end

local function eligible(row)
  return row.route and not row.outsideWindowRange and not row.hideFromWindow
    and not row.windowOnly and DW:DockTimerVehicle(row.route) == "ship"
    and (row.nextT or row.arr)
end

local function boatLine(row, now)
  local departure = DW:DepartureInfo(row.route, row.from, now)
  local wait = row.route.wait and row.route.wait[row.from]
  if departure.departsAt and wait and wait > 0
    and now >= departure.departsAt - wait and now < departure.departsAt then
    return DW:BoatAnnouncementText(row.to, departure.departsAt-now, departure.approximate, true)
  end
  local arrival = DW:ArrivalInfo(row.route, row.from, now)
  if not arrival or not arrival.arrivesAt or arrival.arrivesAt < now then return end
  local approximate = departure.approximate or (arrival.departure and arrival.departure.approximate)
  return DW:BoatAnnouncementText(row.to, arrival.arrivesAt-now, approximate)
end

local function underwayRow(rows, now)
  if #rows ~= 1 or not DW:IsUnderwayForAnnouncement() then return end
  local row = rows[1]
  if not (row.riding and not row.arrived and row.arr and row.arr > now and row.to) then return end
  local route = DW.db.routes[row.key]
  if route and DW:DockTimerVehicle(route) == "ship" then return row end
end

function DW:BoatAnnouncementPreview()
  for _, route in ipairs(self.BUILTIN_PATHS or {}) do
    if route.id == "bootybay-ratchet" then return L["Ratchet"], route.base.ab, route.base.wa end
  end
  return L["Ratchet"]
end

local function sendAnnouncement(button)
  if button.arrivalDragged then return end
  if not DW.db.dockAnnounce or DW:FlightRow() then return end
  local now, text = DW.Now(), nil
  -- Recheck the route and the ETA at click time.
  if button.underway then
    local row = underwayRow(DW:RideRows(), now)
    if row and row.key == button.routeKey and row.from == button.from then
      local template = DW.db.dockAnnounceStyle == "short" and L["Boat to %s arrives in about %s."]
        or L["We're arriving at %s in about %s."]
      text = template:format(row.to, DW.fmt(row.arr - now))
    end
  elseif not DW:IsRiding() then
    for _, row in ipairs(DW:NearbyRows(false, true)) do
      if row.key == button.routeKey and row.from == button.from and eligible(row) then
        text = boatLine(row, now)
        break
      end
    end
  end
  if not text then return end
  local ch = DW:AnnouncementChannel(false)
  local errorText
  if ch == "GUILD" and not IsInGuild() then
    errorText = L["Join a guild to announce there."]
  elseif ch == "PARTY" and not IsInGroup() then
    errorText = L["Join a party to announce there."]
  else
    local _, failure = DW:SendTravelAnnouncement(text, ch)
    errorText = failure
  end
  if errorText then print("DockWatch:", errorText) end
end

local function buildPanel()
  panel = CreateFrame("Frame", "DockWatchDockAnnounceFrame", UIParent)
  panel:SetFrameStrata("DIALOG")
  panel:SetClampedToScreen(true)
  panel:SetMovable(true)
  panel.buttons = {}
  local point = DW.db.dockAnnouncePosition
  if type(point) == "table" and type(point[1]) == "string" and type(point[2]) == "string"
    and type(point[3]) == "number" and type(point[4]) == "number" then
    panel:SetPoint(point[1], UIParent, point[2], point[3], point[4])
  else
    panel:SetPoint("TOP", UIParent, "TOP", 220, -120)
  end
end

local function stopMoving()
  if not panel.dragging then return end
  panel.dragging = nil
  panel:StopMovingOrSizing()
  local p, _, rp, x, y = panel:GetPoint()
  DW.db.dockAnnouncePosition = {p, rp, x, y}
end

local function showArrivalTooltip(button)
  GameTooltip:SetOwner(button, "ANCHOR_BOTTOM")
  local channel = DW:AnnouncementChannelName(DW:AnnouncementChannel(false))
  GameTooltip:SetText(L["Click to announce the boat arrival in %s."]:format(channel), 1, 1, 1, 1, true)
  local moveHelp = DW.db.dockAnnounceLocked ~= false and L["Locked. Unlock in Travel & Alerts to move it."]
    or L["Unlocked: Shift+drag to move."]
  GameTooltip:AddLine(moveHelp, 1, 1, 1, true)
  if button.fullLabel then GameTooltip:AddLine(button.fullLabel, 1, 1, 1, true) end
  GameTooltip:Show()
end

function DW:SetDockAnnounceLocked(locked)
  self.db.dockAnnounceLocked = locked
  if not panel then return end
  if locked then stopMoving() end
  if GameTooltip:IsShown() then
    local owner = GameTooltip:GetOwner()
    for _, button in ipairs(panel.buttons) do
      if owner == button and button:IsVisible() then
        showArrivalTooltip(button)
        return
      end
    end
  end
end

function DW:SetArrivalButtonLabel(button, destination, place)
  local compact = self:ShortPlaceLabel(destination, place)
  local text = L["Announce %s"]:format(compact)
  button:SetText(text)
  local font = button:GetFontString()
  local shown = font and self:FitTranslatedLabel(font, text, button:GetWidth() - 16, 10) or text
  button.fullLabel = (compact ~= destination or shown ~= text) and L["Announce %s"]:format(destination) or nil
  return shown
end

local function makeButton(index)
  local b = ns.CreateArrivalButton(panel)
  b:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, 24*(1-index))
  b:RegisterForDrag("LeftButton")
  b:HookScript("OnMouseDown", function(self) self.arrivalDragged = nil end)
  b:SetScript("OnDragStart", function()
    b.arrivalDragged = true
    if DW.db.dockAnnounceLocked == false and IsShiftKeyDown and IsShiftKeyDown() then
      panel.dragging = true
      panel:StartMoving()
    end
  end)
  b:SetScript("OnDragStop", stopMoving)
  b:SetScript("OnClick", sendAnnouncement)
  b:HookScript("OnEnter", showArrivalTooltip)
  b:HookScript("OnLeave", function() GameTooltip:Hide() end)
  panel.buttons[index] = b
  return b
end

function DW:UpdateDockAnnounce(rows, atDock, now, rideRows)
  if panel and self.db.dockAnnounceLocked ~= false then stopMoving() end
  if not self.db.dockAnnounce then
    if panel then stopMoving(); panel:Hide() end
    return
  end
  local underway = rideRows and underwayRow(rideRows, now)
  local candidates = underway and { underway } or (atDock and rows or {})
  local count = 0
  for _, row in ipairs(candidates) do
    if underway or (eligible(row) and boatLine(row, now)) then
      if not panel then buildPanel() end
      count = count + 1
      local b = panel.buttons[count] or makeButton(count)
      b.routeKey, b.from, b.underway = row.key, row.from, row == underway
      local route = underway and self.db.routes[row.key] or row.route
      local entry, aligned = self:Builtin(route)
      local place
      if entry then
        local fromA = (row.from == route.a) == aligned
        place = entry.places[fromA and 2 or 1]
      end
      self:SetArrivalButtonLabel(b, row.to, place)
      b:Show()
    end
  end
  if not panel then return end
  for i=count+1,#panel.buttons do panel.buttons[i]:Hide() end
  if count > 0 then
    panel:SetSize(220, count*24)
    panel:Show()
  else
    stopMoving()
    panel:Hide()
  end
end
