-- DockWatch minimap icon: hover it for the same times the world map shows,
-- shows the next departure under it when you're at a dock, drag it around
-- the minimap edge, click it for options.

local ADDON, ns = ...
if ns.DISABLED then return end
local DW = ns.DW
local L = ns.L
local btn

local function place()
  local a = math.rad(DW.db.minimap.angle or 215)
  local r = (Minimap:GetWidth() / 2) + 6
  btn:ClearAllPoints()
  btn:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * r, math.sin(a) * r)
end

local function fillTooltip()
  GameTooltip:SetOwner(btn, "ANCHOR_LEFT")
  GameTooltip:AddLine("DockWatch")
  local prefs = {
    showTrack = DW.db.showTrack, etaMinimap = DW.db.etaMinimap,
    allRoutes = DW.db.minimap.allRoutes, thisMap = DW.db.minimap.thisMap ~= false,
    factionShow = DW.db.factionShow, hideLearning = DW.db.hideLearning,
    favoriteDirection = DW.db.favoriteDirection, familiarNames = DW.db.familiarNames,
  }
  local lines = DW.View.MinimapLines(DockWatchAPI, prefs)
  local estimated
  for _, row in ipairs(lines or {}) do
    GameTooltip:AddLine(row.text, row.r or 1, row.g or 1, row.b or 1)
    estimated = estimated or row.text:find("~%d")
  end
  if estimated then
    GameTooltip:AddLine(L["~ means estimated. Ride this route to confirm it."], 0.7, 0.7, 0.7, true)
  end
  GameTooltip:AddLine(" ")
  GameTooltip:AddLine(L["Click: options   Drag: move"], 0.6, 0.6, 0.6)
  local faction = DW.View.FactionLine(DockWatchAPI, prefs)
  GameTooltip:AddLine(faction.text, faction.r, faction.g, faction.b)
  GameTooltip:Show()
end

function DW:MinimapCountdownText(rows, ride, flight)
  if flight then return flight.arrivesIn and DW.FlightDisplayTime(flight.arrivesIn) or "" end
  local mode = self.db.minimap.countdownMode
  if mode == "none" then return "" end
  local trackedOnly = mode == "tracked" or (mode == nil and self.db.minimap.favoriteOnly)
  local tracked = self.db.favoriteDirection
  local dep = DockWatchAPI and tracked and (trackedOnly or not ride) and DockWatchAPI.GetNextDeparture(tracked)
  if trackedOnly or (dep and dep.departsAt) then
    return dep and dep.departsAt and DW.fmt(dep.departsIn) or ""
  end
  -- soonest departure from the dock you're at
  -- soonest departure; if none is known yet, the soonest arrival
  local now, soon, arr = DW.Now(), nil, nil
  for _, row in ipairs(rows or {}) do
    if row.nextT and (not soon or row.nextT < soon) then soon = row.nextT end
    if row.arr and row.arr > now and (not arr or row.arr < arr) then arr = row.arr end
  end
  local t = soon or arr
  return t and DW.fmt(t - now) or ""
end

function DW:MinimapPreviewText()
  local live = btn and btn.label:GetText() or self:MinimapCountdownText(nil, false)
  if live and live ~= "" then return live end
  local mode = self.db.minimap.countdownMode or (self.db.minimap.favoriteOnly and "tracked" or "all")
  if mode == "none" or (mode == "tracked" and not self.db.favoriteDirection) then return "" end
  return self.fmt(83)
end

function DW:UpdateMinimap(rows)
  if not btn then return end
  if not self.db.minimap.show then btn:Hide() return end
  btn:Show()
  self:StyleWindowText(btn.label, "minimapLabel")
  local flight = DockWatchAPI and DockWatchAPI.GetCurrentFlight and DockWatchAPI.GetCurrentFlight()
  local ride = not flight and DockWatchAPI and DockWatchAPI.GetCurrentRide and DockWatchAPI.GetCurrentRide()
  btn.label:SetText(self:MinimapCountdownText(rows, ride, flight))
  if GameTooltip:GetOwner() == btn and GameTooltip:IsShown() then fillTooltip() end
end

function DW:SetupMinimap()
  if btn or not Minimap then return end
  if self.db.minimap.show == nil then self.db.minimap.show = true end
  if self.db.minimap.thisMap == nil then self.db.minimap.thisMap = true end

  btn = CreateFrame("Button", "DockWatchMinimapButton", Minimap)
  btn:SetSize(31, 31)
  btn:SetFrameStrata("MEDIUM")
  btn:SetFrameLevel(Minimap:GetFrameLevel() + 8)

  local bg = btn:CreateTexture(nil, "BACKGROUND")
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetSize(20, 20)
  bg:SetPoint("CENTER")
  local icon = btn:CreateTexture(nil, "ARTWORK")
  icon:SetTexture("Interface\\Icons\\INV_Misc_PocketWatch_01")
  icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  icon:SetSize(18, 18)
  icon:SetPoint("CENTER")
  local border = btn:CreateTexture(nil, "OVERLAY")
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetSize(53, 53)
  border:SetPoint("TOPLEFT")
  btn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

  btn.label = btn:CreateFontString(nil, "OVERLAY")
  btn.label:SetFont((GameFontHighlight:GetFont()), 11, "OUTLINE")
  btn.label:SetPoint("TOP", btn, "BOTTOM", 0, 4)

  -- drag along the minimap edge; a click without dragging opens options
  btn:SetScript("OnMouseDown", function(self, button)
    if button ~= "LeftButton" then return end
    self.downX, self.downY = GetCursorPosition()
    self.dragging = false
    self:SetScript("OnUpdate", function(f)
      local cx, cy = GetCursorPosition()
      if not f.dragging and (math.abs(cx - f.downX) + math.abs(cy - f.downY)) > 6 then
        f.dragging = true
        GameTooltip:Hide()
      end
      if f.dragging then
        local s = Minimap:GetEffectiveScale()
        local mx, my = Minimap:GetCenter()
        DW.db.minimap.angle = math.deg(math.atan2(cy / s - my, cx / s - mx))
        place()
      end
    end)
  end)
  btn:SetScript("OnMouseUp", function(self, button)
    if button == "MiddleButton" then
      DW:CycleFactionDisplay()
      if GameTooltip:GetOwner() == self then fillTooltip() end
      return
    end
    if button ~= "LeftButton" then return end
    self:SetScript("OnUpdate", nil)
    if not self.dragging and DW.OpenOptions then DW:OpenOptions() end
    self.dragging = false
  end)
  btn:SetScript("OnEnter", fillTooltip)
  btn:SetScript("OnLeave", GameTooltip_Hide)

  place()
  self:UpdateMinimap()
end
