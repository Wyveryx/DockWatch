local ADDON, ns = ...
if ns.DISABLED then return end

local DW = ns.DW
local HolidayIcons = {}
ns.HolidayIcons = HolidayIcons

local media = "Interface\\AddOns\\" .. ADDON .. "\\Seasonal\\"
HolidayIcons.style = {texture = media .. "HolidaySantaHat.tga"}
HolidayIcons.sleighTexture = media .. "HolidaySleigh.tga"
local sleighLeftTexture = media .. "HolidaySleighLeft.tga"
function HolidayIcons:SleighDirection(dx, dy, left)
  if not dx then return self.sleighTexture, 0, false end
  -- The reindeer is at +X in the right-facing art and -X in its mirror.
  -- Aim that axis along the same projected route vector as the ship. Retain
  -- the previous mirror on a vertical heading, where either sprite aligns.
  if dx ~= 0 then left = dx < 0 end
  local angle = math.atan2(left and dy or -dy, math.abs(dx))
  return left and sleighLeftTexture or self.sleighTexture, angle, left == true
end

function HolidayIcons:IsEnabled()
  return DW.db and DW.db.holidayMapIcons ~= false and ns.Seasonal:IsHolidayIconWindow()
end

function HolidayIcons:AppliesTo(vehicle)
  return (vehicle == "ship" or vehicle == "zeppelin") and self:IsEnabled()
end

function HolidayIcons:UsesSleigh(vehicle)
  return (vehicle == "ship" or vehicle == "zeppelin") and DW.db
    and DW.db.holidaySleighIcons ~= false and ns.Seasonal:IsHolidayIconWindow()
end

function HolidayIcons:DockSize(mapScale)
  local size = math.max(14, math.min(33, tonumber(DW.db.holidayDockSize) or 22))
  return size * math.max(1, mapScale or 1)
end

function HolidayIcons:SleighSize(mapScale)
  local size = math.max(14, math.min(54, tonumber(DW.db.holidaySleighSize) or 36))
  return size * (mapScale or 1)
end
