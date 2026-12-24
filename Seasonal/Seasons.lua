local _, ns = ...
if ns.DISABLED then return end

local Seasonal = {}
ns.Seasonal = Seasonal

local function midnight(day)
  return time({ year = 2027, month = 1, day = day, hour = 0, min = 0, sec = 0 })
end

local newYearStarts, newYearEnds = midnight(1), midnight(3)
local previousSeason, previousHolidayWindow, onSeasonChanged
local dateAt, holidayWindow

function Seasonal:GetTime()
  return time()
end

function Seasonal:SecondsFromNewYear(now)
  return now - newYearStarts
end

function Seasonal:GetSeason()
  local now = self:GetTime()
  if now < newYearStarts then return "winterVeil" end
  if now < newYearEnds then return "newYear" end
end

function Seasonal:IsPageAvailable()
  return self:GetSeason() ~= nil or self:IsHolidayIconWindow()
end

function Seasonal:IsHolidayIconWindow()
  local now = self:GetTime()
  if now ~= dateAt then
    dateAt = now
    local today = date("*t", now)
    holidayWindow = (today.month == 12 and today.day >= 25) or (today.month == 1 and today.day == 1)
  end
  return holidayWindow
end

function Seasonal:SetRefreshCallback(callback)
  onSeasonChanged = callback
end

function Seasonal:RefreshArtwork()
  ns.WinterVeilDecor.Refresh()
  ns.NewYear.RefreshBanner()
end

function Seasonal:Update()
  ns.WinterVeil.Update()
  ns.NewYear.CheckSeason()
  self:RefreshArtwork()
  local season = self:GetSeason()
  local iconWindow = self:IsHolidayIconWindow()
  local iconWindowChanged = iconWindow ~= previousHolidayWindow
  if iconWindowChanged and ns.DW.RefreshHolidayMapPins then ns.DW:RefreshHolidayMapPins() end
  if season ~= previousSeason or iconWindowChanged then
    previousSeason, previousHolidayWindow = season, iconWindow
    if onSeasonChanged then onSeasonChanged() end
  end
end

local watcher = CreateFrame("Frame")
local elapsed = 0
watcher:SetScript("OnUpdate", function(_, delta)
  elapsed = elapsed + delta
  if elapsed < 0.10 then return end
  elapsed = 0
  if Seasonal:GetSeason() ~= previousSeason or Seasonal:IsHolidayIconWindow() ~= previousHolidayWindow then
    Seasonal:Update()
  end
end)
