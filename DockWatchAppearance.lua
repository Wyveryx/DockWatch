-- Shared stationary marker appearance for map pins, menu thumbnails and previews.
local ADDON, ns = ...
if ns.DISABLED then return end
local DW, L = ns.DW, ns.L

function DW:UsesTranslatedLabels()
  local locale = ns.TextFitLocale or (GetLocale and GetLocale()) or "enUS"
  return locale ~= "enUS" and locale ~= "enGB"
end

local shortPlaces = {
  ["feathermoon-stronghold"] = "Feathermoon",
  ["forgotten-coast"] = "Forgotten Coast",
  ["skywatcher-plateau"] = "Skywatcher",
  ["Feathermoon Stronghold"] = "Feathermoon",
  ["The Forgotten Coast"] = "Forgotten Coast",
  ["Skywatcher Plateau"] = "Skywatcher",
  ["Stranglethorn Vale"] = "Stranglethorn",
}

function DW:ShortPlaceLabel(text, place)
  local key = shortPlaces[place] or shortPlaces[text]
  return self:UsesTranslatedLabels() and key and L[key] or text
end

-- Fit only constrained text in translated layouts. Keep the frame geometry,
-- and let the caller retain the original string for the tooltip.
function DW:FitTranslatedLabel(label, text, width, minimum, fitEnglish)
  label:SetText(text)
  if (not fitEnglish and not self:UsesTranslatedLabels()) or not width or width <= 0 then return text end
  local face, size, flags = label:GetFont()
  local measure = label.GetUnboundedStringWidth or label.GetStringWidth
  if not face or not size or not measure then return text end
  local nominal = label.dwSize or label.dwFitSize or size
  label.dwFitSize = nominal
  if size ~= nominal then label:SetFont(face, nominal, flags) end
  for smaller = nominal - 1, minimum, -1 do
    if measure(label) <= width then break end
    label:SetFont(face, smaller, flags)
  end
  if measure(label) <= width then return text end
  local at = #text
  while at > 0 do
    while at > 0 and text:byte(at) >= 128 and text:byte(at) < 192 do at = at - 1 end
    at = at - 1
    label:SetText(text:sub(1, at) .. "…")
    if measure(label) <= width then break end
  end
  return label:GetText()
end

local media = 'Interface\\AddOns\\' .. ADDON .. '\\Media\\IconCompare\\'
DW.DOCK_TIMER_STYLES = {
  {id='watch', name='Pocket watch', texture='Interface\\Icons\\INV_Misc_PocketWatch_01', trim=true},
  {id='wheel', name="Ship's wheel", file='image1_64.tga', outline=true},
  {id='preserver', name='Life preserver', file='image2_64.tga'},
  {id='anchor', name='Anchor', file='image4_32.tga', outline=true},
  {id='wheelBrown', name="Ship's wheel (brown)", file='image6_32.tga', outline=true},
  {id='preserverBright', name='Life preserver (bright)', file='image7_32.tga', outline=true},
  {id='skullRed', name='Skull and crossbones (red)', file='image8_64.tga', outline=true, filter='TRILINEAR'},
  {id='anchorGold', name='Anchor (gold)', file='image9_32.tga', outline=true},
  {id='wheelWood', name="Ship's wheel (weathered)", file='image10_32.tga', outline=true},
  {id='preserverWeathered', name='Life preserver (weathered)', file='image11_32.tga', outline=true},
  {id='skullBone', name='Skull and crossbones (bone)', file='image12_64.tga', outline=true},
  {id='anchorSteel', name='Anchor (steel)', file='image13_64.tga', outline=true},
  {id='balloon', name='Hot air balloon', file='image16_32.tga', vehicle='zeppelin'},
  {id='windsock', name='Wind sock', file='image17_32.tga', outline=true, vehicle='zeppelin'},
  {id='airship', name='Zeppelin', file='image18_64.tga', outline=true, vehicle='zeppelin'},
}
-- Exact asset paths selected by the owner in /dwicontest.
local byID = {}
for _, style in ipairs(DW.DOCK_TIMER_STYLES) do
  style.texture = style.texture or media .. style.file
  byID[style.id] = style
end
DW.TRAM_TIMER_STYLE = {id='tram', texture='Interface\\AddOns\\' .. ADDON .. '\\Media\\DockTimers\\Tram.tga', outline=true}
function DW:DockTimerStyle(vehicle)
  if vehicle == 'tram' then return self.TRAM_TIMER_STYLE end
  local key = vehicle == 'zeppelin' and 'zeppelinDockIcon' or 'boatDockIcon'
  return byID[self.db and self.db[key]] or byID.watch
end
function DW:DockTimerVehicle(route)
  if route and self.TramEnds and self.TramEnds(route) then return 'tram' end
  local built = route and self:Builtin(route)
  if built and built.vehicle then return built.vehicle end
  return route and self:RouteFaction(route) == 'Horde' and 'zeppelin' or 'ship'
end
function DW:DockTimerScale(mapScale, isTram)
  local manual = math.max(isTram and 1 or 14 / 22,
    math.min(1.5, tonumber(self.db and self.db.dockPinScale) or 1))
  return math.max(1, mapScale or 1) * manual
end

function DW:TransportIconScale(mapScale, isTram)
  local manual = math.max(isTram and 0.5 or 14 / 36,
    math.min(1.5, tonumber(self.db and self.db.transportIconScale) or 1))
  return (mapScale or 1) * manual
end
function DW:ApplyDockTimerTexture(texture, style)
  local filter = style.filter or 'LINEAR'
  -- Match the working contest loader; rebinding avoids retained sampler state.
  if texture.dwTimerFilter ~= filter then texture:SetTexture(nil) end
  texture:SetTexture(style.texture, 'CLAMP', 'CLAMP', filter)
  texture.dwTimerFilter = filter
  if style.trim then
    texture:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  elseif texture.dwTimerTrim then
    texture:SetTexCoord(0, 1, 0, 1)
  end
  texture.dwTimerTrim = style.trim == true
  -- Keep stationary artwork free of rotation state, just like the contest.
  if texture.SetSnapToPixelGrid then texture:SetSnapToPixelGrid(false) end
  if texture.SetTexelSnappingBias then texture:SetTexelSnappingBias(0) end
end
function DW:StyleDockTimerIcon(holder, icon, style, size)
  holder.dockTimerOutline = holder.dockTimerOutline or {}
  local _, screenHeight
  if GetPhysicalScreenSize then _, screenHeight = GetPhysicalScreenSize() end
  local effective = holder:GetEffectiveScale()
  local step = screenHeight and screenHeight > 0 and effective > 0 and 768 / screenHeight / effective or 1
  local cache = holder.dockTimerAppearance
  if cache and cache.style == style and cache.size == size and cache.step == step then return end
  holder.dockTimerAppearance = {style=style, size=size, step=step}
  self:ApplyDockTimerTexture(icon, style)
  icon:SetVertexColor(1, 1, 1, 1)
  for n = 1, 8 do
    local t = holder.dockTimerOutline[n]
    if style.outline and not t then
      t = holder:CreateTexture(nil, 'ARTWORK', nil, -1)
      if t.SetSnapToPixelGrid then t:SetSnapToPixelGrid(false) end
      if t.SetTexelSnappingBias then t:SetTexelSnappingBias(0) end
      holder.dockTimerOutline[n] = t
    end
    if t then
      if style.outline then
        self:ApplyDockTimerTexture(t, style)
        t:SetVertexColor(0, 0, 0, 1)
        local angle = (n - 1) * math.pi / 4
        t:ClearAllPoints()
        t:SetPoint('CENTER', icon, 'CENTER', math.floor(math.cos(angle) + 0.5) * step, math.floor(math.sin(angle) + 0.5) * step)
        t:SetSize(size, size)
      end
      t:SetShown(style.outline == true)
    end
  end
end
-- Entrance positions are city-map coordinates, not platform coordinates inside 369.
function DW:TramEntrances()
  local toc = GetBuildInfo and select(4, GetBuildInfo()) or 0
  local forever = toc >= 16000 and toc < 20000
  return {
    {mapID=1453, x=forever and 0.6901 or 0.616, y=forever and 0.3071 or 0.107, city='Stormwind', endpoint='stormwind'},
    {mapID=1455, x=0.76676, y=0.51133, city='Ironforge', endpoint='ironforge'},
  }
end
function DW:TramEntranceRoute(entrance)
  for _, route in pairs(self.db.routes or {}) do
    local ironforge, stormwind = self.TramEnds(route)
    if ironforge and self:ShowForFaction(route) then
      return route, entrance.endpoint == 'ironforge' and ironforge or stormwind
    end
  end
end

function DW:ShowTramEntrances()
  local want = self.db.factionShow or 'mine'
  if want == 'mine' then want = self:MyFaction() end
  return want ~= 'Horde'
end
