-- DockWatch settings.
--
-- A standalone window (DockWatchConfigFrame) and a small launcher in the
-- game's Options > AddOns list.
--
-- Presentation only. Every control reads and writes the same saved settings
-- the previous options panel used, and afterwards calls the same helpers it
-- called (DW:ApplySettings, DW:ApplyWorldMapSettings, DW:SetSharing, ...).
-- Live departures come from the read-only DockWatchAPI. Nothing in this file
-- calculates schedules, places map pins, decides when alerts fire or talks to
-- other players.
--
-- Everything is drawn from flat textures (SetColorTexture), 1px WHITE8x8
-- backdrops, FontStrings, Lines and DockWatch's own Media textures.

local ADDON, ns = ...
if ns.DISABLED then return end
local DW, L = ns.DW, ns.L
local Seasonal = ns.Seasonal

local NAME = "DockWatch"
local FRAME_NAME = "DockWatchConfigFrame"
local W8 = "Interface\\Buttons\\WHITE8x8"
local MEDIA = "Interface\\AddOns\\" .. ADDON .. "\\Media\\"
local WATCH = "Interface\\Icons\\INV_Misc_PocketWatch_01"
local ICON_SHIP = MEDIA .. "Alliance_Ship_Icon"
local ICON_ZEPPELIN = MEDIA .. "Horde_Zeppelin_Icon"
local ICON_TRAM = MEDIA .. "DockTimers\\Tram"
local FRAME_W, FRAME_H = 1140, 700
local TITLE_H, STRIP_H, NAV_W, STAGE_W = 40, 50, 210, 370
local CARD_W = STAGE_W - 24
local CANVAS_W = CARD_W - 12

---------------------------------------------------------------------------
-- palette: Harbor Slate & Weathered Brass
---------------------------------------------------------------------------
local function hex(h)
  return { tonumber(h:sub(1, 2), 16) / 255, tonumber(h:sub(3, 4), 16) / 255, tonumber(h:sub(5, 6), 16) / 255, 1 }
end
local C = {
  ground = hex("0E141B"), panel = hex("16202B"), card = hex("1C2835"), tile = hex("0B1117"),
  rule = hex("2A3A4C"), brass = hex("B8924A"), brassHi = hex("E0BE76"), brassLo = hex("6E5830"),
  text = hex("E6E1D6"), muted = hex("8C99A8"), danger = hex("B5483A"),
}
local function rgb(c, a) return c[1], c[2], c[3], a or c[4] end

local Config = { page = "display", query = "" }
ns.Config = Config

---------------------------------------------------------------------------
-- primitives
---------------------------------------------------------------------------
local EDGE = { bgFile = W8, edgeFile = W8, edgeSize = 1 }

local function skin(f, bg, edge)
  f:SetBackdrop(EDGE)
  f:SetBackdropColor(rgb(bg))
  f:SetBackdropBorderColor(rgb(edge or C.rule))
end

local function box(kind, parent, bg, edge, name)
  local f = CreateFrame(kind, name, parent, "BackdropTemplate")
  if bg then skin(f, bg, edge) end
  return f
end

local function solid(parent, color, layer, alpha)
  local t = parent:CreateTexture(nil, layer or "BACKGROUND")
  t:SetColorTexture(rgb(color, alpha))
  return t
end

-- every menu FontString is kept here so the Menu font choice can re-font them
local fontStrings = {}

local function defaultFont()
  return STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
end

local function menuFontPath()
  local v = DW.db and DW.db.menuFont
  if type(v) == "string" and v:sub(1, 4) == "lsm:" then
    local lsm = LibStub and LibStub("LibSharedMedia-3.0", true)
    local path = lsm and lsm:Fetch("font", v:sub(5), true)
    if path then return path end
  elseif type(v) == "string" and v ~= "" and v ~= "default" then
    return v
  end
  return defaultFont()
end

local function applyFont(fs)
  fs:SetFont(menuFontPath(), fs.dwSize, fs.dwFlags or "")
  if not fs:GetFont() then fs:SetFont(defaultFont(), fs.dwSize, fs.dwFlags or "") end
end

local function label(parent, size, color, layer)
  local fs = parent:CreateFontString(nil, layer or "OVERLAY")
  fs.dwSize = size
  applyFont(fs)
  fs:SetTextColor(rgb(color or C.text))
  fs:SetJustifyH("LEFT")
  fs:SetShadowColor(0, 0, 0, 0.8)
  fs:SetShadowOffset(1, -1)
  fontStrings[#fontStrings + 1] = fs
  return fs
end

local function wrap(fs, width)
  fs:SetWidth(math.max(40, width))
  if fs.SetWordWrap then fs:SetWordWrap(true) end
  local h = fs:GetStringHeight() or 0
  return h > 0 and h or (fs.dwSize or 12) + 2
end

local function showSettingsTooltip(owner)
  local column = Config.scroll
  local left, right = column:GetLeft(), column:GetRight()
  if not (left and right) then return end

  local tooltip = GameTooltip
  local scale = tooltip:GetEffectiveScale()
  local columnScale = column:GetEffectiveScale() / scale
  left, right = left * columnScale + 4, right * columnScale - 4
  if right <= left then return end

  tooltip:Show()
  local width = tooltip:GetWidth()
  if width > right - left then
    width = right - left
    tooltip:SetWidth(width)
  end

  local cursorX, cursorY = GetCursorPosition()
  local x = math.max(left, math.min(cursorX / scale + 10, right - width))
  local y = cursorY / scale - 8
  local ownerLeft, ownerRight, ownerBottom = owner:GetLeft(), owner:GetRight(), owner:GetBottom()
  local ownerScale = owner:GetEffectiveScale() / scale
  -- A full-width settings row can extend below the pointer. Clear it
  -- vertically if the tooltip would overlap it horizontally.
  if ownerLeft and ownerRight and ownerBottom
      and x < ownerRight * ownerScale and x + width > ownerLeft * ownerScale then
    y = math.min(y, ownerBottom * ownerScale - 6)
  end
  tooltip:ClearAllPoints()
  tooltip:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
end

-- hover help: the option's name, then what it does (GameTooltip)
local function tip(f, title, body)
  if not body then return end
  f:HookScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_NONE")
    GameTooltip:SetText(title, 1, 0.82, 0, 1, true)
    if self.fullChoice then GameTooltip:AddLine(self.fullChoice, 1, 1, 1, true) end
    if body ~= "" then GameTooltip:AddLine(body, 1, 1, 1, true) end
    showSettingsTooltip(self)
  end)
  f:HookScript("OnLeave", GameTooltip_Hide)
end

local function setEnabled(b, on)
  if on then b:Enable() else b:Disable() end
end

-- a flat button: solid fill, 1px edge, brass edge on hover
local function flatButton(parent, text, width, height, size, fixedEdge)
  local b = box("Button", parent, C.card, fixedEdge or C.rule)
  b:SetSize(width, height or 24)
  b.text = label(b, size or 12, C.text)
  b.text:SetPoint("CENTER")
  b.text:SetJustifyH("CENTER")
  b.text:SetText(text)
  b:SetScript("OnEnter", function(self)
    if not fixedEdge and self:IsEnabled() then self:SetBackdropBorderColor(rgb(self.danger and C.danger or C.brass)) end
  end)
  b:SetScript("OnLeave", function(self)
    if self.restyle then self.restyle() elseif not fixedEdge then self:SetBackdropBorderColor(rgb(self.danger and C.danger or C.rule)) end
  end)
  b:SetScript("OnDisable", function(self) self:SetAlpha(0.45) end)
  b:SetScript("OnEnable", function(self) self:SetAlpha(1) end)
  return b
end

function ns.CreateGoldButton(parent, text, width, height)
  local button = flatButton(parent, text, width, height, 12, C.brassLo)
  button:SetFontString(button.text)
  local pressed = solid(button, C.tile, "ARTWORK")
  pressed:SetPoint("TOPLEFT", 1, -1)
  pressed:SetPoint("BOTTOMRIGHT", -1, 1)
  button:SetPushedTexture(pressed)
  return button
end

function ns.CreateArrivalButton(parent)
  return ns.CreateGoldButton(parent, "", 220, 23)
end

function ns.ApplyGoldBorder(frame)
  frame:SetBackdropBorderColor(rgb(C.brassLo))
end

-- the dropdown arrow: four 1px rows, 7/5/3/1 pixels wide
local function caret(parent, up)
  local holder = CreateFrame("Frame", nil, parent)
  holder:SetSize(7, 4)
  for i, width in ipairs({ 7, 5, 3, 1 }) do
    local t = solid(holder, C.brassHi, "OVERLAY")
    t:SetSize(width, 1)
    t:SetPoint("TOP", 0, up and i - 4 or 1 - i)
  end
  return holder
end

---------------------------------------------------------------------------
-- shared dropdown list (one list frame for every dropdown)
---------------------------------------------------------------------------
local popup, blocker
local POP_ROWS, POP_ROW_H = 12, 22

local function closePopup()
  if popup then
    popup:Hide()
    blocker:Hide()
    popup.owner = nil
  end
end

local function popupRow(i)
  local row = popup.rows[i]
  if row then return row end
  row = CreateFrame("Button", nil, popup)
  row:SetHeight(POP_ROW_H)
  row:SetPoint("TOPLEFT", 1, -1 - (i - 1) * POP_ROW_H)
  row:SetPoint("TOPRIGHT", -1, -1 - (i - 1) * POP_ROW_H)
  row.hl = solid(row, C.card, "BACKGROUND")
  row.hl:SetAllPoints()
  row.hl:Hide()
  row.radio = box("Frame", row, C.tile, C.brassLo)
  row.radio:SetSize(9, 9)
  row.radio:SetPoint("LEFT", 8, 0)
  row.text = label(row, 12, C.text)
  row.text:SetPoint("LEFT", row.radio, "RIGHT", 8, 0)
  row.text:SetPoint("RIGHT", -6, 0)
  if row.text.SetWordWrap then row.text:SetWordWrap(false) end
  row:SetScript("OnEnter", function(self)
    self.hl:Show()
    if self.fullChoice then
      GameTooltip:SetOwner(self, "ANCHOR_NONE")
      GameTooltip:SetText(self.fullChoice, 1, 1, 1, 1, true)
      showSettingsTooltip(self)
    end
  end)
  row:SetScript("OnLeave", function(self) self.hl:Hide() GameTooltip_Hide() end)
  row:SetScript("OnClick", function(self)
    local pick, value = popup.pick, self.value
    closePopup()
    pick(value)
  end)
  popup.rows[i] = row
  return row
end

local function fillPopup()
  for i = 1, POP_ROWS do
    local choice = popup.choices[i + popup.offset]
    local row = popupRow(i)
    if choice then
      local on = tostring(choice[1]) == tostring(popup.current)
      row.value = choice[1]
      local shown = DW:FitTranslatedLabel(row.text, choice[2], popup:GetWidth() - 33, 10, choice.fitEnglish)
      row.fullChoice = shown ~= choice[2] and choice[2] or nil
      row.text:SetTextColor(rgb(on and C.brassHi or C.text))
      row.radio:SetBackdropColor(rgb(on and C.brassHi or C.tile))
      row.radio:SetBackdropBorderColor(rgb(on and C.brassHi or C.brassLo))
      row:Show()
    else
      row:Hide()
    end
  end
end

local function openPopup(owner, choices, current, pick)
  if popup and popup.owner == owner and popup:IsShown() then closePopup() return end
  local base = Config.frame:GetFrameLevel()
  if not popup then
    blocker = CreateFrame("Button", nil, Config.frame)
    blocker:SetAllPoints(Config.frame)
    blocker:SetFrameLevel(base + 60)
    blocker:SetScript("OnClick", closePopup)
    popup = box("Frame", Config.frame, C.ground, C.brass)
    popup:SetFrameLevel(base + 61)
    popup.rows = {}
    popup:EnableMouse(true)
    popup:EnableMouseWheel(true)
    popup:SetClampedToScreen(true)
    popup:SetScript("OnMouseWheel", function(self, delta)
      local most = math.max(0, #self.choices - POP_ROWS)
      self.offset = math.max(0, math.min(most, self.offset - delta))
      fillPopup()
    end)
  end
  popup.owner, popup.choices, popup.current, popup.pick, popup.offset = owner, choices, current, pick, 0
  for i, choice in ipairs(choices) do
    if tostring(choice[1]) == tostring(current) and i > POP_ROWS then
      popup.offset = math.min(i - 1, #choices - POP_ROWS)
    end
  end
  popup:ClearAllPoints()
  popup:SetPoint("TOPLEFT", owner, "BOTTOMLEFT", 0, -2)
  popup:SetWidth(math.max(owner:GetWidth() or 160, 160))
  popup:SetHeight(math.min(#choices, POP_ROWS) * POP_ROW_H + 2)
  fillPopup()
  blocker:Show()
  popup:Show()
end

local function dropButton(parent, width, choices, get, onPick)
  local b = box("Button", parent, C.tile, C.rule)
  b:SetSize(width, 24)
  b.text = label(b, 12, C.text)
  b.text:SetPoint("LEFT", 8, 0)
  b.text:SetPoint("RIGHT", -20, 0)
  if b.text.SetWordWrap then b.text:SetWordWrap(false) end
  caret(b):SetPoint("RIGHT", -8, -1)
  function b.refresh()
    local current, shown, fitEnglish = get(), ""
    for _, choice in ipairs(choices()) do
      if tostring(choice[1]) == tostring(current) then shown, fitEnglish = choice[2], choice.fitEnglish end
    end
    local fitted = DW:FitTranslatedLabel(b.text, shown, b:GetWidth() - 28, 10, fitEnglish)
    b.fullChoice = fitted ~= shown and shown or nil
  end
  b:SetScript("OnClick", function(self)
    openPopup(self, choices(), get(), function(v) onPick(v) self.refresh() end)
  end)
  b:SetScript("OnEnter", function(self)
    self:SetBackdropBorderColor(rgb(C.brass))
    if self.fullChoice then
      GameTooltip:SetOwner(self, "ANCHOR_NONE")
      GameTooltip:SetText(self.fullChoice, 1, 1, 1, 1, true)
      showSettingsTooltip(self)
    end
  end)
  b:SetScript("OnLeave", function(self)
    self:SetBackdropBorderColor(rgb(C.rule))
    if self.fullChoice then GameTooltip_Hide() end
  end)
  b:SetScript("OnDisable", function(self) self:SetAlpha(0.45) end)
  b:SetScript("OnEnable", function(self) self:SetAlpha(1) end)
  b.refresh()
  return b
end

---------------------------------------------------------------------------
-- settings list: items placed top to bottom; long labels wrap
---------------------------------------------------------------------------
local items, sections = {}, {}
local buildPage, buildSection

local function addItem(it)
  it.page, it.section = buildPage, buildSection
  it.search = (it.search or ""):lower()
  items[#items + 1] = it
  if buildSection then table.insert(buildSection.children, it) end
  return it
end

local function X(indent) return 24 + (indent or 0) * 24 end

local PAGES = {
  { key = "display", name = L["Display"], sub = L["Windows, minimap and flight timers"], icon = WATCH, trim = true },
  { key = "map", name = L["World Map"], sub = L["Timer box, map icons and Dock Timers"], icon = ICON_SHIP },
  { key = "travel", name = L["Travel & Alerts"], sub = L["Aboard, announcements and departure warnings"], icon = ICON_ZEPPELIN },
  { key = "support", name = L["Sharing & Support"], sub = L["Sharing and troubleshooting"], icon = ICON_TRAM },
}
if Seasonal then
  PAGES[#PAGES + 1] = { key = "seasonal", name = L["Seasonal"], trim = true }
end
local function seasonalPage()
  if Seasonal:GetSeason() == "newYear" then
    return "Interface\\Icons\\Spell_Nature_AbolishMagic", L["New Year banner and takeoff fireworks"]
  elseif Seasonal:GetSeason() == "winterVeil" then
    return "Interface\\Icons\\INV_Holiday_Christmas_Present_01", L["Winter Veil artwork and flight bells"]
  end
  return "Interface\\Icons\\Spell_Nature_AbolishMagic", ""
end
local function pageInfo(key)
  for _, p in ipairs(PAGES) do if p.key == key then return p end end
  return PAGES[1]
end

local function section(title, previewKey)
  local content = Config.content
  local fs = label(content, 12, C.brassHi)
  local tag = label(content, 11, C.muted)
  tag:SetJustifyH("RIGHT")
  local rule = solid(content, C.brassLo, "ARTWORK")
  rule:SetHeight(1)
  local sec = { title = title, children = {}, page = buildPage, search = title:lower() }
  buildSection = nil
  sec.item = addItem({ frames = { fs, tag, rule }, header = true, previewKey = previewKey, place = function(y, W)
    y = y - 10
    fs:SetText(title:upper())
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    tag:SetText(Config.query ~= "" and pageInfo(sec.page).name or "")
    tag:ClearAllPoints()
    tag:SetPoint("TOPRIGHT", content, "TOPLEFT", W - 24, y)
    local textW = math.min(fs:GetStringWidth() or 80, W - 120)
    local tagW = (tag:GetText() or "") ~= "" and ((tag:GetStringWidth() or 0) + 10) or 0
    rule:ClearAllPoints()
    rule:SetPoint("TOPLEFT", content, "TOPLEFT", 24 + textW + 10, y - 7)
    rule:SetPoint("TOPRIGHT", content, "TOPLEFT", W - 24 - tagW, y - 7)
    return y - 26
  end })
  sec.item.section = sec
  sections[#sections + 1] = sec
  buildSection = sec
  return sec
end

local function note(text, indent)
  local fs = label(Config.content, 12, C.muted)
  fs:SetText(text)
  return addItem({ frames = { fs }, search = text, place = function(y, W)
    local x = X(indent)
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", Config.content, "TOPLEFT", x, y)
    return y - wrap(fs, W - x - 24) - 8
  end })
end

local function status(getText, indent)
  local fs = label(Config.content, 12, C.text)
  local it
  it = addItem({ frames = { fs }, refresh = function()
    local s = getText()
    fs:SetText(s)
    it.search = s:lower()
  end, place = function(y, W)
    local x = X(indent)
    fs:ClearAllPoints()
    fs:SetPoint("TOPLEFT", Config.content, "TOPLEFT", x, y)
    return y - wrap(fs, W - x - 24) - 6
  end })
  it.refresh()
  return it
end

local function checkbox(text, indent, get, set, tipText, apply, dep)
  local b = CreateFrame("CheckButton", nil, Config.content)
  local square = box("Frame", b, C.tile, C.brassLo)
  square:SetSize(16, 16)
  square:SetPoint("TOPLEFT", 0, -2)
  local mark = solid(square, C.brassHi, "OVERLAY")
  mark:SetSize(8, 8)
  mark:SetPoint("CENTER")
  local fs = label(b, 13, C.text)
  fs:SetPoint("TOPLEFT", square, "TOPRIGHT", 9, -1)
  fs:SetText(text)
  local function refresh()
    local on = get() and true or false
    b:SetChecked(on)
    mark:SetShown(on)
    square:SetBackdropBorderColor(rgb(on and C.brassHi or C.brassLo))
  end
  b:SetScript("OnClick", function()
    set(not (get() and true or false))
    if apply then apply() else DW:ApplySettings() end
    Config.Refresh()
  end)
  b:SetScript("OnEnter", function() square:SetBackdropBorderColor(rgb(C.brass)) end)
  b:SetScript("OnLeave", refresh)
  tip(b, text, tipText)
  refresh()
  return addItem({ frames = { b }, refresh = refresh, dep = dep, search = text .. " " .. (tipText or ""),
    enable = function(on) setEnabled(b, on) end,
    place = function(y, W)
      local x = X(indent)
      b:ClearAllPoints()
      b:SetPoint("TOPLEFT", Config.content, "TOPLEFT", x, y)
      local h = math.max(20, wrap(fs, W - x - 24 - 25) + 4)
      b:SetSize(W - x - 24, h)
      return y - h - 6
    end })
end

-- percent slider, same value handling as the previous panel's percentSlider
local function slider(text, indent, get, set, tipText, minP, maxP, default, pixelBase, dep, apply, playSample)
  local holder = CreateFrame("Frame", nil, Config.content)
  local cap = label(holder, 13, C.text)
  cap:SetPoint("TOPLEFT")
  cap:SetText(text)
  local value = label(holder, 13, C.brassHi)
  value:SetPoint("TOPRIGHT")
  value:SetJustifyH("RIGHT")
  local s = CreateFrame("Slider", nil, holder)
  s:SetOrientation("HORIZONTAL")
  s:SetHeight(20)
  s:SetPoint("TOPLEFT", 0, -20)
  s:SetMinMaxValues(minP, maxP)
  local step = pixelBase and 100 / pixelBase or 5
  s:SetValueStep(step)
  if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
  s:EnableMouseWheel(true)
  local track = solid(s, C.rule, "BACKGROUND")
  track:SetHeight(5)
  track:SetPoint("LEFT")
  track:SetPoint("RIGHT")
  local fill = solid(s, C.brassLo, "BORDER")
  fill:SetHeight(5)
  fill:SetPoint("LEFT")
  local thumb = s:CreateTexture(nil, "OVERLAY")
  thumb:SetColorTexture(rgb(C.brass))
  thumb:SetSize(12, 20)
  s:SetThumbTexture(thumb)
  local changing
  local function show(v)
    value:SetText(pixelBase and ("%d px"):format(math.floor(pixelBase * v / 100 + 0.5))
      or ("%d%%"):format(math.floor(v + 0.5)))
    fill:SetWidth(math.max(1, (v - minP) / (maxP - minP) * (s:GetWidth() or 0)))
  end
  s:SetScript("OnValueChanged", function(_, v)
    show(v)
    if changing then return end
    set(pixelBase and math.floor(pixelBase * v / 100 + 0.5) / pixelBase or math.floor(v + 0.5) / 100)
    if apply then apply() else Config.pendingSliderApply = true end
  end)
  s:SetScript("OnMouseWheel", function(self, delta)
    if self.IsEnabled and not self:IsEnabled() then return end
    self:SetValue(math.max(minP, math.min(maxP, (self:GetValue() or default * 100) + delta * step)))
  end)
  s:SetScript("OnEnter", function() thumb:SetColorTexture(rgb(C.brassHi)) end)
  s:SetScript("OnLeave", function() thumb:SetColorTexture(rgb(C.brass)) end)
  tip(s, text, tipText)
  local sample
  if playSample then
    sample = flatButton(holder, L["Play Sample"], 112, 22, 12)
    sample:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", 0, 1)
    sample:SetScript("OnClick", playSample)
    tip(sample, L["Play Sample"], L["Play one chime at the selected volume."])
  end
  local function refresh()
    changing = true
    local v = math.max(minP, math.min(maxP, (tonumber(get()) or default) * 100))
    s:SetValue(v)
    show(v)
    changing = false
  end
  refresh()
  return addItem({ frames = { holder }, refresh = refresh, dep = dep, search = text .. " " .. (tipText or ""),
    enable = function(on) setEnabled(s, on) end,
    place = function(y, W)
      local x = X(indent)
      local width = W - x - 24
      holder:ClearAllPoints()
      holder:SetPoint("TOPLEFT", Config.content, "TOPLEFT", x, y)
      holder:SetSize(width, 42)
      s:SetWidth(sample and math.max(1, width - 122) or width)
      show(s:GetValue() or minP)
      return y - 50
    end })
end

local function dropdown(text, indent, width, choices, get, set, tipText, dep)
  local holder = CreateFrame("Frame", nil, Config.content)
  local cap = label(holder, 13, C.text)
  cap:SetText(text)
  local b = dropButton(holder, width, choices, get, function(v)
    set(v)
    DW:ApplySettings()
    Config.Refresh()
  end)
  tip(b, text, tipText)
  return addItem({ frames = { holder }, refresh = b.refresh, dep = dep, search = text .. " " .. (tipText or ""),
    enable = function(on) setEnabled(b, on) end,
    place = function(y, W)
      local x = X(indent)
      local avail = W - x - 24
      holder:ClearAllPoints()
      holder:SetPoint("TOPLEFT", Config.content, "TOPLEFT", x, y)
      cap:ClearAllPoints()
      b:ClearAllPoints()
      if avail >= 160 + width then
        cap:SetPoint("TOPLEFT", 0, -5)
        local h = wrap(cap, 150)
        b:SetWidth(width)
        b.refresh()
        b:SetPoint("TOPLEFT", 160, 0)
        local height = math.max(26, h + 8)
        holder:SetSize(avail, height)
        return y - height - 6
      end
      cap:SetPoint("TOPLEFT", 0, 0)
      local h = wrap(cap, avail)
      b:SetWidth(math.min(width, avail))
      b.refresh()
      b:SetPoint("TOPLEFT", 0, -h - 4)
      holder:SetSize(avail, h + 30)
      return y - h - 36
    end })
end

-- a short list of choices shown as a row of joined buttons
local function segmented(text, indent, choices, get, set, tipText, dep)
  local holder = CreateFrame("Frame", nil, Config.content)
  local cap = label(holder, 13, C.text)
  cap:SetText(text)
  local buttons = {}
  local function restyle()
    local current = get()
    for _, b in ipairs(buttons) do
      local on = tostring(b.value) == tostring(current)
      b:SetBackdropColor(rgb(on and C.card or C.tile))
      b:SetBackdropBorderColor(rgb(on and C.brassHi or C.rule))
      b.text:SetTextColor(rgb(on and C.brassHi or C.muted))
      b:SetFrameLevel(holder:GetFrameLevel() + (on and 3 or 1))
    end
  end
  for _, choice in ipairs(choices) do
    local b = flatButton(holder, choice[2], 60, 24, 12)
    b.value = choice[1]
    b.choiceText = choice[2]
    b.restyle = restyle
    b:SetWidth(math.max(56, (b.text:GetStringWidth() or 40) + 26))
    b:SetScript("OnClick", function(self)
      set(self.value)
      DW:ApplySettings()
      Config.Refresh()
    end)
    tip(b, choice[3] and choice[2] or text, choice[3] or tipText)
    buttons[#buttons + 1] = b
  end
  restyle()
  return addItem({ frames = { holder }, refresh = restyle, dep = dep, search = text .. " " .. (tipText or ""),
    enable = function(on) for _, b in ipairs(buttons) do setEnabled(b, on) end end,
    place = function(y, W)
      local x = X(indent)
      local avail = W - x - 24
      local total = 0
      for _, b in ipairs(buttons) do
        if DW:UsesTranslatedLabels() then
          applyFont(b.text)
          b.text:SetText(b.choiceText)
        end
        b:SetWidth(math.max(56, (b.text:GetStringWidth() or 40) + 26))
        total = total + b:GetWidth() - 1
      end
      if DW:UsesTranslatedLabels() and total > avail then
        local minimum = #buttons * 55
        local share = math.max(0, (avail - minimum) / (total - minimum))
        for _, b in ipairs(buttons) do
          local width = 56 + (b:GetWidth() - 56) * share
          b:SetWidth(width)
          local shown = DW:FitTranslatedLabel(b.text, b.choiceText, width - 26, 10)
          b.fullChoice = shown ~= b.choiceText and b.choiceText or nil
        end
        total = math.max(minimum, avail)
      else
        for _, b in ipairs(buttons) do b.fullChoice = nil end
      end
      holder:ClearAllPoints()
      holder:SetPoint("TOPLEFT", Config.content, "TOPLEFT", x, y)
      cap:ClearAllPoints()
      local left, top, height
      if avail >= 160 + total then
        cap:SetPoint("TOPLEFT", 0, -5)
        height = math.max(26, wrap(cap, 150) + 8)
        left, top = 160, 0
      else
        cap:SetPoint("TOPLEFT", 0, 0)
        local h = wrap(cap, avail)
        left, top, height = 0, -h - 4, h + 30
      end
      for _, b in ipairs(buttons) do
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", left, top)
        left = left + b:GetWidth() - 1
      end
      holder:SetSize(avail, height)
      return y - height - 6
    end })
end

-- inline icon grid replacing the dock icon dropdowns
local function iconGrid(text, indent, vehicle, key, tipText, dep)
  local holder = CreateFrame("Frame", nil, Config.content)
  local cap = label(holder, 13, C.text)
  cap:SetPoint("TOPLEFT")
  cap:SetText(text)
  local current = label(holder, 13, C.brassHi)
  current:SetPoint("LEFT", cap, "RIGHT", 8, 0)
  local hover = CreateFrame("Frame", nil, holder)
  hover:SetAllPoints(cap)
  hover:EnableMouse(true)
  tip(hover, text, tipText)
  local tiles = {}
  for _, style in ipairs(DW.DOCK_TIMER_STYLES) do
    if not style.vehicle or style.vehicle == (vehicle == "ship" and "ship" or "zeppelin") then
      local b = box("Button", holder, C.tile, C.rule)
      b:SetSize(40, 40)
      b.style = style
      -- the picker always outlines its icons so dark artwork stands out; the
      -- map keeps each style's own outline setting
      b.look = { id = style.id, texture = style.texture, trim = style.trim, filter = style.filter, outline = true }
      b.active = {}
      for _, side in ipairs({ "TOP", "BOTTOM", "LEFT", "RIGHT" }) do
        local t = solid(b, C.brassHi, "OVERLAY")
        if side == "TOP" or side == "BOTTOM" then
          t:SetHeight(2)
          t:SetPoint(side .. "LEFT")
          t:SetPoint(side .. "RIGHT")
        else
          t:SetWidth(2)
          t:SetPoint("TOP" .. side)
          t:SetPoint("BOTTOM" .. side)
        end
        b.active[#b.active + 1] = t
      end
      b.holder = CreateFrame("Frame", nil, b)
      b.holder:SetSize(26, 26)
      b.holder:SetPoint("CENTER")
      b.icon = b.holder:CreateTexture(nil, "ARTWORK", nil, 1)
      b.icon:SetAllPoints()
      b:SetScript("OnClick", function(self)
        DW.db[key] = self.style.id
        DW:ApplySettings()
        Config.Refresh()
      end)
      b:SetScript("OnEnter", function(self)
        self:SetBackdropBorderColor(rgb(C.brass))
        GameTooltip:SetOwner(self, "ANCHOR_NONE")
        GameTooltip:SetText(L[self.style.name], 1, 0.82, 0, 1, true)
        showSettingsTooltip(self)
      end)
      b:SetScript("OnLeave", function(self)
        self:SetBackdropBorderColor(rgb(C.rule))
        GameTooltip_Hide()
      end)
      b:SetScript("OnDisable", function(self) self:SetAlpha(0.45) end)
      b:SetScript("OnEnable", function(self) self:SetAlpha(1) end)
      tiles[#tiles + 1] = b
    end
  end
  local function refresh()
    local selected = DW:DockTimerStyle(vehicle)
    current:SetText(L[selected.name])
    for _, b in ipairs(tiles) do
      for _, t in ipairs(b.active) do t:SetShown(b.style.id == selected.id) end
      DW:StyleDockTimerIcon(b.holder, b.icon, b.look, 26)
    end
  end
  refresh()
  return addItem({ frames = { holder }, refresh = refresh, dep = dep, search = text .. " " .. (tipText or ""),
    enable = function(on) for _, b in ipairs(tiles) do setEnabled(b, on) end end,
    place = function(y, W)
      local x = X(indent)
      local avail = W - x - 24
      local cols = math.max(1, math.floor((avail + 5) / 45))
      for i, b in ipairs(tiles) do
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", holder, "TOPLEFT", ((i - 1) % cols) * 45, -22 - math.floor((i - 1) / cols) * 45)
      end
      local height = 22 + math.ceil(#tiles / cols) * 45
      holder:ClearAllPoints()
      holder:SetPoint("TOPLEFT", Config.content, "TOPLEFT", x, y)
      holder:SetSize(avail, height)
      return y - height - 6
    end })
end

local function stepper(indent, getText, onMinus, onPlus, tipTitle, tipText, dep)
  local holder = CreateFrame("Frame", nil, Config.content)
  local minus = flatButton(holder, "-", 24, 24, 14)
  local plus = flatButton(holder, "+", 24, 24, 14)
  minus:SetPoint("TOPLEFT")
  plus:SetPoint("LEFT", minus, "RIGHT", 6, 0)
  local fs = label(holder, 13, C.text)
  fs:SetPoint("LEFT", plus, "RIGHT", 10, 0)
  minus:SetScript("OnClick", function() onMinus() Config.Refresh() end)
  plus:SetScript("OnClick", function() onPlus() Config.Refresh() end)
  tip(minus, tipTitle, tipText)
  tip(plus, tipTitle, tipText)
  local function refresh() fs:SetText(getText()) end
  refresh()
  return addItem({ frames = { holder }, refresh = refresh, dep = dep, search = getText() .. " " .. (tipText or ""),
    enable = function(on) setEnabled(minus, on) setEnabled(plus, on) end,
    place = function(y, W)
      local x = X(indent)
      holder:ClearAllPoints()
      holder:SetPoint("TOPLEFT", Config.content, "TOPLEFT", x, y)
      holder:SetSize(W - x - 24, 26)
      return y - 32
    end })
end

local function buttonItem(text, width, indent, onClick, tipText, danger, enabled)
  local b = flatButton(Config.content, text, width, 26, 13)
  if danger then
    b.danger = true
    b:SetBackdropBorderColor(rgb(C.danger))
  end
  b:SetScript("OnClick", onClick)
  tip(b, text, tipText)
  return addItem({ frames = { b }, search = text .. " " .. (tipText or ""),
    refresh = enabled and function() setEnabled(b, enabled()) end,
    place = function(y)
      b:ClearAllPoints()
      b:SetPoint("TOPLEFT", Config.content, "TOPLEFT", X(indent), y)
      return y - 34
    end })
end

---------------------------------------------------------------------------
-- the settings themselves (same keys and follow-up calls as before)
---------------------------------------------------------------------------
local POSITIONS = {
  { "top", "Top" }, { "topright", "Top right" }, { "bottomright", "Bottom right" },
  { "bottom", "Bottom" }, { "bottomleft", "Bottom left" }, { "topleft", "Top left" },
}

local function applyMapSettings()
  DW:ApplyWorldMapSettings()
  Config.RefreshPreviews()
end

local function mapCountdownSize(text, indent, moving, seasonal, enabled)
  local _, key = DW:MapCountdownSize(moving, seasonal)
  slider(text, indent,
    function() return DW:MapCountdownSize(moving, seasonal) / 100 end,
    function(v) DW.db[key] = math.floor(v * 100 + 0.5) end,
    L["Changes the countdown text size independently of the icon."], 8, 24, 0.13, 100, enabled,
    function()
      DW:RefreshMap()
      Config.RefreshPreviews()
    end)
end

local function appearance(prefix, alpha, noteText)
  local db = DW.db
  if alpha then
    slider(L["Background opacity"], 0,
      function() return db[prefix .. "Alpha"] end, function(v) db[prefix .. "Alpha"] = v end,
      L["Changes only this display background. Text stays fully opaque. At 0% the border remains visible."], 0, 100, alpha)
  end
  dropdown(L["Font:"], 0, 220, function() return DW:WindowFontChoices(prefix) end,
    function() return db[prefix .. "Font"] or "default" end, function(v) db[prefix .. "Font"] = v end,
    L["Choose a font for this display."])
  dropdown(L["Font size:"], 0, 220, function()
    local choices = {}
    for size = 10, 24 do choices[#choices + 1] = { size, tostring(size) } end
    return choices
  end, function() return db[prefix .. "FontSize"] or (prefix == "mapLabel" and 13 or prefix == "minimapLabel" and 11 or 12) end,
    function(v) db[prefix .. "FontSize"] = v end,
    L["Changes this display text size and adjusts its spacing to match."])
  segmented(L["Outline:"], 0, { { "", L["None"] }, { "OUTLINE", L["Thin"] }, { "THICKOUTLINE", L["Thick"] } },
    function() return db[prefix .. "Outline"] or "OUTLINE" end, function(v) db[prefix .. "Outline"] = v end,
    L["An outline and dark shadow help text stay readable over scenery. Thin is recommended."])
  if noteText then note(noteText) end
end

local function favoriteText()
  local db = DW.db
  local favorite = db.favoriteDirection
  if not favorite or not (DockWatchAPI and DockWatchAPI.IsReady and DockWatchAPI.IsReady()) then
    return L["Tracked route: none"]
  end
  local routes = DockWatchAPI.GetRoutes()
  if not routes then return L["Tracked route: none"] end
  local names = {}
  for _, route in ipairs(routes) do
    for _, endpoint in ipairs(route.endpoints or {}) do names[endpoint.id] = endpoint.name end
  end
  for _, route in ipairs(routes) do
    for _, direction in ipairs(route.directions or {}) do
      if direction.id == favorite then
        return L["Tracked route: %s to %s"]:format(names[direction.from] or "?", names[direction.to] or "?")
      end
    end
  end
  return L["Tracked route: none"]
end

local function sharingText(state)
  state = state or DW:GetSharingStatus()
  if state == "off" then return L["Sharing: off"] end
  if state == "joining" or state == "confirming" then return L["Sharing: connecting…"] end
  if state ~= "joined" then return L["Sharing: not connected"] end
  local players = #DW:DiscoveryRoster(true)
  if players == 0 then return L["Sharing: on, no players found yet"] end
  return ns.FormatPlural(players, L["Sharing: on, %d player found"],
    L["Sharing: on, %d players found"], L["Sharing: on, %d players found (few)"])
end

local function rosterStatusText(index)
  if not DW.db.share then return L["off"] end
  local channel = DW:PublicDiscoveryNames()[index]
  if not channel then return L["Waiting for channel"] end
  local active = DW:ChannelMembership(channel)
  if active == nil then return L["Checking membership"] end
  if not active then return L["Unavailable"] end
  return DW:PublicRosterReadable(channel) and L["Readable"] or L["Waiting for roster"]
end

local function savedPeerStatusText()
  if not DW.db.share then return L["Saved peers: off"] end
  if DW:KnownDiscoveryPeer(DW.Now(), {}) then return L["Saved peers available"] end
  return L["No eligible saved peers"]
end

local acceptedTransports = {
  WHISPER = L["Whisper"], GUILD = L["Guild"], PARTY = L["Party"],
  RAID = L["Raid"], INSTANCE_CHAT = L["Instance group"],
}

local function lastAcceptedScheduleText()
  local stats = DW.shareTransportSession
  if not (stats and stats.lastAcceptedPacketAt) then
    return L["No schedules accepted this session"]
  end
  local age = math.max(0, math.floor(GetTime() - stats.lastAcceptedPacketAt))
  local elapsed
  if age < 60 then
    elapsed = L["%d s ago"]:format(age)
  elseif age < 3600 then
    elapsed = L["%d min ago"]:format(math.floor(age / 60))
  else
    elapsed = L["%d h ago"]:format(math.floor(age / 3600))
  end
  if stats.lastAcceptedFromSavedPeer then
    return L["Last schedule accepted: %s (after saved-peer fallback)"]:format(elapsed)
  end
  local transport = acceptedTransports[stats.lastAcceptedDistribution]
  if transport then return L["Last schedule accepted: %s (%s)"]:format(elapsed, transport) end
  return L["Last schedule accepted: %s"]:format(elapsed)
end

local function announcementSettings(isFlight, indent)
  local db = DW.db
  local channel = isFlight and "flightAnnounceChannel" or "dockAnnounceChannel"
  local style = isFlight and "flightAnnounceStyle" or "dockAnnounceStyle"
  dropdown(isFlight and L["Flight announcement channel"] or L["Boat announcement channel"], indent, 125,
    function() return DW:AnnouncementChannelChoices(isFlight) end,
    function() return DW:AnnouncementChannel(isFlight) end, function(v) db[channel] = v end,
    isFlight and L["Flight messages post only while you are in a group and can use the chosen channel."]
      or L["Choose where the button posts the boat arrival time."])
  dropdown(isFlight and L["Flight message style"] or L["Boat message style"], indent, 125,
    function() return { {"friendly", L["Friendly"]}, {"short", L["Short"]} } end,
    function() return db[style] or "friendly" end, function(v) db[style] = v end,
    L["Choose Friendly or Short wording for these announcements."])
end

local function buildSettings()
  local db = DW.db

  buildPage = "display"
  section(L["General"])
  note(L["Boat, zeppelin, and tram schedules. Ride routes to help DockWatch confirm their timing; DockWatch users share what they learn."])
  checkbox(L["Use zone names (Darkshore instead of Auberdine)"], 0,
    function() return db.familiarNames == true end, function(v) db.familiarNames = v end,
    L["Uses familiar names such as Darkshore, Menethil, and Undercity in transport displays. Route data and timers are unchanged."])

  section(L["At transport stops"])
  checkbox(L["Show the floating countdown window"], 0,
    function() return db.showWindow end, function(v) db.showWindow = v end,
    L["Shows the DockWatch Floating Window. At a stop it shows the next arrival and departure. While aboard it can show the arrival or flight countdown. Unlock the Floating Window to drag it."])
  checkbox(L["Show the minimap icon"], 0,
    function() return db.minimap.show end, function(v) db.minimap.show = v end,
    L["A pocket watch on the edge of the Minimap. At a transport stop it shows the next departure underneath. Hover it for times, click it for these options, or drag it to move it."])
  checkbox(L["Minimap icon lists all routes when away from a transport stop"], 1,
    function() return db.minimap.allRoutes end, function(v) db.minimap.allRoutes = v end,
    L["When you're away from a transport stop, hovering the Minimap icon lists known routes instead of only saying that no transport stop is nearby."],
    nil, function() return db.minimap.show end)
  checkbox(L["Away from transport stops: only list routes for this map"], 2,
    function() return db.minimap.thisMap ~= false end, function(v) db.minimap.thisMap = v end,
    L["When the away-from-stop route list is enabled, limits it to routes leaving from your current continent. Inside the Deeprun Tram, only the tram is listed."],
    nil, function() return db.minimap.show and db.minimap.allRoutes end)
  checkbox(L["Show which track the next tram departs from"], 0,
    function() return db.showTrack ~= false end, function(v) db.showTrack = v end,
    L["Deeprun Tram only: show separate timers for the Portal Side Track and Far Side Track."])

  section(L["Floating window appearance"], "window")
  note(L["The small window that shows the next departure while you're near a dock."])
  checkbox(L["Unlock and position the DockWatch Floating Window"], 0,
    function() return db.positioning == true end, function(v)
      db.positioning = v
      db.locked = not v
    end,
    L["Drag the DockWatch Floating Window where you want it, then lock it again."])

  checkbox(L["Show 'Report this' button"], 0,
    function() return db.showReportButton ~= false end, function(v) db.showReportButton = v end)
  appearance("window", 0.7)
  section(L["Minimap countdown"], "minimapLabel")
  note(L["The time shown under DockWatch's button on your minimap."])
  appearance("minimapLabel", nil,
    L["Applies to the countdown beneath DockWatch's minimap button. Tooltip fonts follow the game UI."])
  segmented(L["Show:"], 0, {{"all", L["All"]}, {"tracked", L["Tracked"]}, {"none", L["None"]}},
    function() return db.minimap.countdownMode or (db.minimap.favoriteOnly and "tracked" or "all") end,
    function(v) db.minimap.countdownMode = v end,
    L["Tracked shows only the tracked dock's timer. None hides all dock timers under the icon. Flight timers and the hover tooltip stay the same."],
    function() return db.minimap.show end)
  section(L["Flight Timers & Display"], "flightWindow")
  note(L["The countdown that shows while you're on a flight path."])
  checkbox(L["Show flight timers"], 0,
    function() return db.flightTimers == true end, function(v) db.flightTimers = v end,
    L["Adds estimated times to Flight Map tooltips and enables the selected in-flight countdown. Eligible uninterrupted flights can improve future estimates."])
  dropdown(L["Flight timer display:"], 1, 240, function()
    return {
      { "window", L["DockWatch floating window"] },
      { "bar", L["DockWatch timer bar (Blizzard style)"] },
      { "quartz", L["Quartz cast bar (requires Quartz Addon)"], fitEnglish = true },
    }
  end, function() return db.flightDisplay or "window" end, function(v) db.flightDisplay = v end,
    L["Choose DockWatch's floating window, its Blizzard-style bar, or best-effort Quartz integration. The floating-window choice requires both floating-window options to be enabled. If compatible Quartz modules are unavailable, disabled, or fail, DockWatch uses its own bar."],
    function() return db.flightTimers == true end)
  appearance("flightWindow", 0.9,
    L["These controls affect DockWatch's own flight bar, including the Quartz fallback. Configure Quartz fonts in Quartz."])

  buildPage = "map"
  section(L["World Map"])
  checkbox(L["Show times in transport icon tooltips from map addons (e.g. Leatrix Maps)"], 0,
    function() return db.showTooltip end, function(v) db.showTooltip = v end,
    L["Adds DockWatch countdowns to the boat, zeppelin, and tram icons that map addons such as Leatrix Maps, HandyNotes, and MapUtils put on the World Map and Minimap."])
  note(L["Adds DockWatch times to transport tooltips from addons like Leatrix Maps."], 1)
  checkbox(L["Hide extra tooltip details"], 0,
    function() return db.simpleTooltips == true end, function(v) db.simpleTooltips = v end,
    L["Shows route names and arrival/departure countdowns, including arrival ETA while traveling. Hides confirmation history, trip and loop times, and extra help text. Applies to Dock Timers, tram entrances, and DockWatch details on other map addons' transport icons."])

  section(L["Dock Timers"], "dock")
  note(L["The clock icons at each dock on the World Map."])
  local dockOn = function() return db.dockPins end
  checkbox(L["Show Dock Timers at transport stops"], 0,
    function() return db.dockPins end, function(v) db.dockPins = v end,
    L["Shows departure timers at boat and zeppelin stops and fixed tram icons at the Stormwind and Ironforge entrances. Hover a tram icon for platform departure times."], applyMapSettings)
  iconGrid(L["Boat dock icon:"], 1, "ship", "boatDockIcon",
    L["Changes the stationary timer icon at every boat stop. Moving boats keep their existing icons."], dockOn)
  iconGrid(L["Zeppelin dock icon:"], 1, "zeppelin", "zeppelinDockIcon",
    L["Changes the stationary timer icon at every zeppelin stop. Moving zeppelins keep their existing icons."], dockOn)
  slider(L["Dock Timer size"], 1,
    function() return db.dockPinScale * 0.22 end, function(v)
      db.dockPinScale = v / 0.22
      DW:RefreshDockTimerSizes()
    end,
    L["Sets the normal boat and zeppelin Dock Timer icon size. Tram entrances keep their normal minimum size."],
    14, 33, 0.22, 100, dockOn)
  mapCountdownSize(L["Dock countdown text size"], 1, false, false, dockOn)
  note(L["Tram entrance icons always use the tram image. Their times appear only on hover."], 1)
  status(function()
    local text = favoriteText()
    if text == L["Tracked route: none"] then
      return text .. "\n" .. L["Click any Dock Timer on the World Map to track that route."]
    end
    return text
  end, 1)
  buttonItem(L["Stop tracking route"], 190, 1, function()
    db.favoriteDirection = false
    DW:ApplySettings()
    Config.Refresh()
  end, L["Stops tracking the route selected from a Dock Timer on the World Map."], nil,
    function() return db.favoriteDirection and true or false end)

  section(L["Boats, zeppelins and trams"], "moving")
  note(L["The moving boat and zeppelin icons on the World Map."])
  checkbox(L["Show moving transport icons"], 0,
    function() return db.pins end, function(v) db.pins = v end,
    L["Shows an icon for each boat, zeppelin or tram that's underway, moving along the route DockWatch recorded, with time to arrival."], applyMapSettings)
  checkbox(L["Show docked boats and zeppelins"], 1,
    function() return db.boatsAlways ~= false end, function(v) db.boatsAlways = v end,
    L["Also shows each boat and zeppelin while it waits at a transport stop, with the time until it departs in gold. Underway, the time until it arrives is in white."],
    applyMapSettings, function() return db.pins end)
  slider(L["Transport icon size"], 1,
    function() return db.transportIconScale * 0.36 end, function(v) db.transportIconScale = v / 0.36 end,
    L["Sizes moving boat and zeppelin icons in pixels on a full-size World Map. Moving trams keep their existing minimum."],
    14, 54, 0.36, 100, function() return db.pins end)
  mapCountdownSize(L["Transport countdown text size"], 1, true, false, function() return db.pins end)

  section(L["Route lines"])
  note(L["The colored lines showing where each boat and zeppelin travels."])
  local linesOn = function() return db.routeLines ~= false end
  checkbox(L["Show route lines"], 0,
    function() return db.routeLines ~= false end, function(v) db.routeLines = v end,
    L["Draws the track each boat and zeppelin takes: red for Horde, blue for Alliance, and yellow for neutral. The World Map shows whole routes; continent and zone maps show them running off the edge toward where they're going."], applyMapSettings)
  slider(L["Route line opacity"], 1,
    function() return db.lineAlpha end, function(v) db.lineAlpha = v end,
    L["Changes how transparent route lines are on the World Map. Drag the slider or hover it and use the mouse wheel."],
    0, 100, 0.9, nil, linesOn)
  checkbox(L["Only draw the direction each transport is heading"], 1,
    function() return db.lineDirOnly ~= false end, function(v) db.lineDirOnly = v end,
    L["Draws only the direction each transport is traveling now, or will take when it departs. Clear this option to see both directions of every route."],
    applyMapSettings, linesOn)

  section(L["Timer box"])
  note(L["The list of routes and times at the top of the World Map."])
  local boxOn = function() return db.mapList.show end
  checkbox(L["Show the timer box on the map"], 0,
    function() return db.mapList.show end, function(v) db.mapList.show = v end,
    L["A box on the World Map listing matching known routes for the map you're viewing, with available arrival and departure countdowns."], applyMapSettings)
  dropdown(L["Box position:"], 1, 200, function()
    local choices = {}
    for _, position in ipairs(POSITIONS) do choices[#choices + 1] = { position[1], L[position[2]] } end
    choices[#choices + 1] = { "custom", L["Where you dragged it"] }
    return choices
  end, function() return db.mapList.pos or "top" end, function(v) db.mapList.pos = v end,
    L["Where the timer box sits on the map. Choose a preset, or drag the box on the map to put it anywhere."], boxOn)
  note(L["Drag the box on the map to save a custom position."], 1)
  local linesTip = L["How many lines the timer box shows at most. The soonest departures are kept; hover the box to see the rest."]
  stepper(1, function() return L["Show up to %d lines in the timer box"]:format(db.mapList.maxLines or 8) end,
    function() db.mapList.maxLines = math.max(3, (db.mapList.maxLines or 8) - 1) DW:ApplySettings() end,
    function() db.mapList.maxLines = math.min(30, (db.mapList.maxLines or 8) + 1) DW:ApplySettings() end,
    L["Timer box lines"], linesTip, boxOn)
  note(L["Click the box on the map to fold it; hover it to see every line."], 1)
  dropdown(L["Routes for:"], 0, 220, function()
    local _, mine = DW:MyFaction()
    return {
      { "mine", mine and L["Your faction (%s)"]:format(mine) or L["Your faction"] },
      { "Horde", FACTION_HORDE or L["Horde"] },
      { "Alliance", FACTION_ALLIANCE or L["Alliance"] },
      { "all", L["Both factions"] },
    }
  end, function() return db.factionShow or "mine" end, function(v) db.factionShow = v end,
    L["Which faction's routes the map box, map pins, and the Minimap list show. Neutral routes like Booty Bay to Ratchet always show. DockWatch learns a route's faction from who rides it, so a route nobody has ridden lately still shows."])
  checkbox(L["Hide routes without a confirmed time yet"], 0,
    function() return db.hideLearning ~= false end, function(v) db.hideLearning = v end,
    L["Leaves routes without a schedule yet (\"learning\") out of the map box and the Minimap list. You still see them at a transport stop."])
  checkbox(L["Resize the timer box with the map"], 0,
    function() return db.mapList.scale ~= false end, function(v) db.mapList.scale = v end,
    L["Makes the timer box grow and shrink along with the World Map window."], applyMapSettings, boxOn)

  section(L["Map icon scaling"])
  checkbox(L["Resize map icons with the map"], 0,
    function() return db.mapPinAutoScale ~= false end, function(v) db.mapPinAutoScale = v end,
    L["Resizes icons with the World Map. Dock Timer icons keep their selected minimum size. Countdown text uses its own size."], applyMapSettings)

  section(L["World Map timer box appearance"], "mapWindow")
  appearance("mapWindow", 0.75)
  section(L["Map boat, zeppelin and clock text appearance"], "mapLabel")
  appearance("mapLabel", nil,
    L["Choose the shared font and outline for map countdowns, and a default text size for markers without a separate size set."])

  buildPage = "travel"
  section(L["While aboard"], "eta")
  note(L["These choices affect only aboard countdowns. At a transport stop, each enabled display still shows the next arrival and departure."])
  checkbox(L["Floating window: countdown to reaching your destination"], 0,
    function() return db.etaWindow end, function(v) db.etaWindow = v end,
    L["While you're riding, the floating window counts down to your arrival."])
  checkbox(L["Minimap icon: countdown to reaching your destination"], 0,
    function() return db.etaMinimap end, function(v) db.etaMinimap = v end,
    L["While you're riding, the Minimap icon and its tooltip count down to your arrival."])

  if DW.UpdateDockAnnounce then
    section(L["Dock and Flight Announcements"], "boatChat")
    local announceOn = function() return db.dockAnnounce == true end
    checkbox(L["Show boat arrival announcement buttons"], 0,
      announceOn, function(v) db.dockAnnounce = v end,
      L["Show announcement buttons at the dock and for your next arrival while aboard a moving boat."])
    announcementSettings(false, 1)
    checkbox(L["Lock boat announcement buttons"], 1,
      function() return db.dockAnnounceLocked ~= false end, function(v) DW:SetDockAnnounceLocked(v) end,
      L["Untick to move the buttons with Shift+drag."], nil, announceOn)
    local flightAnnouncement = checkbox(L["Auto-announce flight ETA and landing"], 0,
      function() return db.flightAnnounce == true end, function(v) db.flightAnnounce = v end,
      L["Post at takeoff and on landing in the selected channel while grouped."])
    flightAnnouncement.previewKey = "flightChat"
    announcementSettings(true, 1)
  end

  section(L["Departure warning"], "alert")
  local alertOn = function() return db.alert end
  checkbox(L["Warn me before the transport departs"], 0,
    function() return db.alert end, function(v) db.alert = v end,
    L["While you're at a transport stop, plays the selected warning for a known upcoming departure."])
  segmented(L["Departure sound:"], 1, {
      { "voices", L["Voices"] },
      { "custom", L["Your own sound file"], L["Place a file named boat.ogg in DockWatch's Sounds folder."] },
      { "blizzard", L["Blizzard sound"] },
    }, function() return db.alertSound or "voices" end, function(v) db.alertSound = v end,
    L["Voices use a matching route and tram-track announcement when available. Custom uses Sounds\\boat.ogg. Missing or failed Voice and Custom audio falls back to Blizzard's sound. Custom and Blizzard modes also show a Raid Warning banner."],
    alertOn)
  note(L["Voice announcements use the selected warning time and do not show a Raid Warning banner."], 1)
  local secTip = L["Choose how many seconds before departure the warning goes off (10 to 30)."]
  stepper(1, function() return L["Warn %d seconds before it departs"]:format(db.alertSecs) end,
    function() db.alertSecs = math.max(10, db.alertSecs - 5) end,
    function() db.alertSecs = math.min(30, db.alertSecs + 5) end,
    L["Warn me before the transport departs"], secTip, alertOn)

  buildPage = "support"
  section(L["Sharing"], "network")
  checkbox(L["Share schedules with other DockWatch users"], 0,
    function() return db.share end, function(v) DW:SetSharing(v) end,
    L["Sends schedules through whispers, guild, and group. Turning sharing off leaves discovery channels DockWatch joined. Channels you joined yourself stay open."] .. "\n\n" .. L["3.0.0 and 1.8.6 still share in guilds and groups. Update to share with everyone."])
  checkbox(L["Show a chat message when sharing connects"], 1,
    function() return db.channelConnectionMessages end, function(v) db.channelConnectionMessages = v end,
    L["Prints one message in chat when DockWatch confirms a connection to its sharing channel. Off by default. Turning this off only hides the message; schedule sharing still works. Channel membership does not confirm that other players received your schedules. No sound or on-screen alert is played."])

  section(L["Sharing status"])
  status(function() return L["Primary roster: %s"]:format(rosterStatusText(1)) end)
  status(function() return L["Backup roster: %s"]:format(rosterStatusText(2)) end)
  status(savedPeerStatusText)
  status(lastAcceptedScheduleText)

  section(L["Troubleshooting"])
  if DW.SetupRateLimitWarningFilter then
    checkbox(L["Hide 'You're doing that too fast' on-screen"], 0,
      function() return db.hideRateLimitWarning == true end,
      function(v) db.hideRateLimitWarning = v end,
      nil, function() DW:SetupRateLimitWarningFilter() end)
    note(L["This only hides the red message. The cause is still being worked on."], 1)
  end
  status(function() return L["DockWatch version: %s"]:format(DW.VERSION or "?") end)
  status(function() return L["Built-in data version: %s"]:format(DW.BUILTIN_VERSION or "?") end)
  status(sharingText)
  status(function()
    if not db.restartAt then return L["Last server restart noticed: none"] end
    local when = date("%Y-%m-%d %H:%M", db.restartAt)
    if db.restartAt > DW.Now() then return L["Server restart expected at: %s"]:format(when) end
    return L["Last server restart noticed: %s"]:format(when)
  end)
  status(function()
    local n = type(db.shareDiag) == "table" and type(db.shareDiag.log) == "table" and #db.shareDiag.log or 0
    return L["Troubleshooting log entries: %d"]:format(n)
  end)
  checkbox(L["Debug messages in chat (for bug reports only)"], 0,
    function() return db.debug end, function(v) db.debug = v end,
    L["Prints a lot of technical messages in chat. Only turn this on if asked to while troubleshooting. You'll need a way to copy chat. For most problems, use Report a Bug instead."])

  section("Bug Report")
  note("Copy your countdown, sharing state, and settings into one report.")
  checkbox(L["Ask for a description before opening a bug report"], 0,
    function() return db.askReportDescription ~= false end, function(v) db.askReportDescription = v end)
  buttonItem("Report a Bug",210,0,function() DW:OpenBugReport() end)

  if Seasonal then
    buildPage = "seasonal"
    section(L["Winter Veil"]).season = "winterVeil"
    local function applySeasonal() Seasonal:Update() end
    checkbox(L["Winter Veil frame artwork"], 0,
      function() return db.winterVeilArtwork ~= false end, function(v) db.winterVeilArtwork = v end,
      L["Decorate the settings window for Winter Veil."], applySeasonal)
    checkbox(L["Sleigh bells on flights"], 0,
      function() return db.winterVeilBells == true end, function(v) db.winterVeilBells = v end,
      L["Play sleigh bells during taxi flights."], applySeasonal)
    slider(L["Bells volume"], 0, function() return ns.WinterVeil:GetVolume() end,
      function(v) db.winterVeilVolume = v end,
      L["Adjust only the sleigh bells. A playing chime restarts at the new volume."],
      0, 100, 0.15, nil, nil, function() Seasonal:Update() end, function() ns.WinterVeil:PlaySample() end)
    segmented(L["Play bells for"], 0,
      { { 15, L["15 sec"] }, { 30, L["30 sec"] }, { 60, L["1 min"] }, { 0, L["Continuous"] } },
      function() return ns.WinterVeil:GetPlaybackSeconds() end,
      function(v) db.winterVeilPlaybackSeconds = v; Seasonal:Update() end,
      L["Play bells from takeoff for the selected time, up to landing."])

    checkbox(L["Snow while flying"], 0,
      function() return db.winterVeilSnow ~= false end, function(v) db.winterVeilSnow = v end,
      nil, applySeasonal)

    section(L["New Year"]).season = "newYear"
    checkbox(L["Show New Year banner"], 0,
      function() return db.newYearBanner ~= false end, function(v) db.newYearBanner = v end,
      nil, ns.NewYear.RefreshBanner)
    checkbox(L["Fireworks when taking off"], 0,
      function() return db.newYearFireworks ~= false end, function(v) db.newYearFireworks = v end,
      nil, function() if db.newYearFireworks == false then ns.NewYear.StopShow() end end)
    checkbox(L["Fireworks sound"], 0,
      function() return db.newYearFireworksSound ~= false end, function(v) db.newYearFireworksSound = v end,
      nil, function() if db.newYearFireworksSound == false then ns.NewYear.StopShow() end end)

    if ns.HolidayIcons then
      section(L["Holiday map icons"], "holidayDock").available = function() return Seasonal:IsHolidayIconWindow() end
      local function refreshHolidayIcons()
        DW:RefreshHolidayMapPins()
        Config.RefreshPreviews()
      end
      checkbox(L["Show holiday map icons"], 0,
        function() return db.holidayMapIcons ~= false end, function(v) db.holidayMapIcons = v end,
        L["From December 25 through January 1, a standalone Santa hat replaces boat and zeppelin Dock Timer icons."],
        refreshHolidayIcons)
      local icons = ns.HolidayIcons
      local function hatsOn() return db.holidayMapIcons ~= false end
      slider(L["Santa hat size at docks"], 0,
        function() return icons:DockSize() / 100 end,
        function(v) db.holidayDockSize = math.floor(v * 100 + 0.5) end,
        L["Sizes only the Santa hat at boat and zeppelin stops."], 14, 33, 0.22, 100, hatsOn, refreshHolidayIcons)
      mapCountdownSize(L["Santa hat countdown text size"], 0, false, true, hatsOn)
      buttonItem(L["Reset holiday map icons"], 230, 0, function()
        db.holidayMapIcons, db.holidayDockSize, db.holidayDockCountdownSize = nil, nil, nil
        refreshHolidayIcons()
        Config.Refresh()
      end)
      section(L["Holiday moving transports"], "holidayMoving").available = function() return Seasonal:IsHolidayIconWindow() end
      local function sleighOn() return db.holidaySleighIcons ~= false end
      checkbox(L["Show Santa's sleigh on moving transports"], 0,
        sleighOn, function(v) db.holidaySleighIcons = v end,
        L["From December 25 through January 1, Santa's sleigh replaces moving boat and zeppelin icons and follows their direction."],
        refreshHolidayIcons)
      slider(L["Santa's sleigh size"], 0,
        function() return icons:SleighSize() / 100 end,
        function(v) db.holidaySleighSize = math.floor(v * 100 + 0.5) end,
        L["Sizes only the holiday sleigh on moving boats and zeppelins."], 14, 54, 0.36, 100, sleighOn, refreshHolidayIcons)
      mapCountdownSize(L["Sleigh countdown text size"], 0, true, true, sleighOn)
      buttonItem(L["Reset holiday moving transports"], 250, 0, function()
        db.holidaySleighIcons, db.holidaySleighSize, db.holidaySleighCountdownSize = nil, nil, nil
        refreshHolidayIcons()
        Config.Refresh()
      end)
    end

  end
  buildSection = nil
end

---------------------------------------------------------------------------
-- live previews (right-hand stage)
---------------------------------------------------------------------------
local cards = {}
local smallMap = false
local PAGE_PREVIEWS = {
  display = { "window", "minimapLabel", "flightWindow" },
  map = { "dock", "moving", "mapWindow", "mapLabel" },
  travel = { "boatChat", "flightChat", "eta", "alert" },
  support = { "network" },
  seasonal = { "holidayDock", "holidayMoving" },
}

local function card(kind, caption, side)
  local c = box(kind == "network" and "Frame" or "Button", Config.stageChild, C.card, C.brassLo)
  if kind ~= "network" then
    c:RegisterForClicks("LeftButtonUp")
    c:SetScript("OnClick", function() Config.GoToPreviewSettings(kind) end)
    c:SetScript("OnEnter", function(self) self:SetBackdropBorderColor(rgb(C.brassHi)) end)
    c:SetScript("OnLeave", function(self) self:SetBackdropBorderColor(rgb(C.brassLo)) end)
    tip(c, caption, L["Click to go to these settings"])
  else
    c:EnableMouse(false)
  end
  c:SetWidth(CARD_W)
  local bar = solid(c, C.brassLo, "BORDER")
  bar:SetHeight(1)
  bar:SetPoint("TOPLEFT", 1, -22)
  bar:SetPoint("TOPRIGHT", -1, -22)
  c.cap = label(c, 12, C.brassHi)
  c.cap:SetPoint("TOPLEFT", 8, -5)
  c.cap:SetText(caption)
  c.side = label(c, 11, C.muted)
  c.side:SetPoint("TOPRIGHT", -8, -6)
  c.side:SetJustifyH("RIGHT")
  c.side:SetText(side or L["in-game sample"])
  cards[kind] = c
  return c
end

local function announcementCard(isFlight)
  local c = card(isFlight and "flightChat" or "boatChat",
    isFlight and L["Flight chat preview"] or L["Boat chat preview"], "")
  c.cap:SetWidth(CARD_W - 124)
  c.cap:SetJustifyH("LEFT")
  c.side:SetWidth(96)
  local samples = { label(c, 13, C.text), label(c, 13, C.text) }
  local function colors()
    local r, g, b = DW:AnnouncementChatColor(DW:AnnouncementChannel(isFlight))
    for _, fs in ipairs(samples) do fs:SetTextColor(r, g, b) end
  end
  local elapsed = 0
  c:SetScript("OnUpdate", function(_, seconds)
    elapsed = elapsed + seconds
    if elapsed < 0.5 then return end
    elapsed = 0
    colors()
  end)
  function c.refresh()
    c.side:SetText(DW:AnnouncementChannelName(DW:AnnouncementChannel(isFlight)))
    if isFlight then
      local destination, seconds = DW:FlightAnnouncementPreview()
      samples[1]:SetText(DW:FlightAnnouncementText(destination, seconds))
      samples[2]:SetText(DW:FlightAnnouncementText(destination, nil, true))
    else
      local destination, seconds, wait = DW:BoatAnnouncementPreview()
      samples[1]:SetText(DW:BoatAnnouncementText(destination, seconds, true))
      samples[2]:SetText(DW:BoatAnnouncementText(destination, wait, false, true))
    end
    local y = 30
    for _, fs in ipairs(samples) do
      fs:ClearAllPoints()
      fs:SetPoint("TOPLEFT", c, "TOPLEFT", 8, -y)
      y = y + wrap(fs, CARD_W - 16) + 5
    end
    colors()
    c:SetHeight(y + 4)
  end
end

-- the contrasting green/gray canvas the previous panel used (12 x 2 tiles)
local function checker(parent, w, h)
  local cv = CreateFrame("Frame", nil, parent)
  if cv.SetClipsChildren then cv:SetClipsChildren(true) end
  cv.tiles = {}
  for row = 0, 1 do
    for col = 0, 11 do
      local t = cv:CreateTexture(nil, "BACKGROUND")
      local shade = (row + col) % 2 == 0 and 0.32 or 0.62
      t:SetColorTexture(shade * 0.8, shade, shade * 0.85, 1)
      cv.tiles[#cv.tiles + 1] = { t = t, row = row, col = col }
    end
  end
  function cv.resize(height)
    cv:SetSize(w, height)
    for _, e in ipairs(cv.tiles) do
      e.t:ClearAllPoints()
      e.t:SetPoint("TOPLEFT", cv, "TOPLEFT", e.col * w / 12, -e.row * height / 2)
      e.t:SetSize(w / 12 + 0.5, height / 2)
    end
  end
  cv.resize(h)
  return cv
end

local function footNote(c, anchor)
  local fs = label(c, 11, C.muted)
  fs:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -6)
  fs:SetWidth(CANVAS_W)
  if fs.SetWordWrap then fs:SetWordWrap(true) end
  return fs
end

-- dock timers and moving transports, as in the previous mapAppearancePreview
local function mapPinCard(kind)
  local holidayDock, holidayMoving = kind == "holidayDock", kind == "holidayMoving"
  local seasonal = holidayDock or holidayMoving
  local moving = kind == "moving" or holidayMoving
  local c = card(kind, holidayDock and L["Holiday Dock Timers"] or holidayMoving and L["Holiday moving transports"]
    or moving and L["Moving transports and route lines"] or L["Dock Timers"])
  if seasonal then c.available = function() return Seasonal:IsHolidayIconWindow() end end
  local height = moving and 150 or 120
  local cv = checker(c, CANVAS_W, height)
  cv:SetPoint("TOPLEFT", 6, -28)
  local rows = {}
  if moving then
    for i, color in ipairs({ { 1, 0.2, 0.2 }, { 0.2, 0.5, 1 }, { 1, 0.85, 0.2 } }) do
      local line = cv:CreateTexture(nil, "ARTWORK")
      line:SetColorTexture(color[1], color[2], color[3], 1)
      line:SetHeight(2)
      line:SetPoint("TOPLEFT", cv, "TOPLEFT", 12, -116 - i * 7)
      line:SetWidth(CANVAS_W - 24)
      rows[i] = line
    end
  end
  local specs = moving and {
    { texture = ICON_SHIP, movingVehicle = "ship", headingX = 1, caption = L["Moving boat"] },
    { texture = ICON_ZEPPELIN, movingVehicle = "zeppelin", headingX = -1, caption = L["Moving zeppelin"] },
  } or {
    { vehicle = "ship", caption = L["Boat dock timer"] },
    { vehicle = "zeppelin", caption = L["Zeppelin dock timer"] },
  }
  if kind == "dock" then specs[#specs + 1] = { vehicle = "tram", caption = L["Tram entrance"] } end
  local samples = {}
  for i, spec in ipairs(specs) do
    local holder = CreateFrame("Frame", nil, cv)
    local icon = holder:CreateTexture(nil, "ARTWORK", nil, 1)
    icon:SetAllPoints()
    if spec.texture then icon:SetTexture(spec.texture) end
    local text = holder:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    text:SetText("1:23")
    text:SetPoint("TOP", icon, "BOTTOM", 0, -2)
    text.dwTextFitWidth = CANVAS_W / #specs - 8
    text:SetShown(spec.vehicle ~= "tram")
    local caption = cv:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    caption:SetText(spec.caption)
    local cx = CANVAS_W * (i - 0.5) / #specs
    holder:SetPoint("CENTER", cv, "TOPLEFT", cx, -62)
    caption:SetPoint("TOP", cv, "TOPLEFT", cx, -8)
    caption:SetWidth(CANVAS_W / #specs - 8)
    samples[i] = { holder = holder, icon = icon, text = text, spec = spec }
  end
  local toggle
  if not moving then
    toggle = flatButton(c, L["Preview smaller World Map"], CANVAS_W, 22, 12)
    toggle:SetPoint("TOPLEFT", cv, "BOTTOMLEFT", 0, -6)
    toggle:SetScript("OnClick", function()
      smallMap = not smallMap
      Config.RefreshPreviews()
    end)
    tip(toggle, L["Preview smaller World Map"], L["Preview only: simulates a smaller map."])
  end
  c:SetHeight(28 + height + (toggle and 34 or 6))
  function c.refresh()
    local db = DW.db
    local mapScale = smallMap and db.mapPinAutoScale ~= false and 0.65 or 1
    for _, sample in ipairs(samples) do
      local vehicle = sample.spec.vehicle
      local holiday = holidayDock and ns.HolidayIcons:AppliesTo(vehicle)
      local sleigh = holidayMoving and ns.HolidayIcons:UsesSleigh(sample.spec.movingVehicle)
      local scale = holiday and ns.HolidayIcons:DockSize(mapScale) / 22
        or sleigh and ns.HolidayIcons:SleighSize(mapScale) / 36
        or vehicle and DW:DockTimerScale(mapScale, vehicle == "tram") or DW:TransportIconScale(mapScale)
      local size = (vehicle and 22 or 36) * scale
      sample.holder:SetSize(size, size)
      if vehicle then
        DW:StyleDockTimerIcon(sample.holder, sample.icon,
          holiday and ns.HolidayIcons.style or DW:DockTimerStyle(vehicle), size)
      elseif holidayMoving then
        local texture, tilt = sample.spec.texture, 0
        if sleigh then texture, tilt = ns.HolidayIcons:SleighDirection(sample.spec.headingX, 0) end
        sample.icon:SetTexture(texture)
        if sample.icon.SetRotation then sample.icon:SetRotation(tilt) end
      end
      local countdownSize = DW:MapCountdownSize(not vehicle, holiday or sleigh)
      DW:StyleWindowText(sample.text, "mapLabel", nil, countdownSize)
      sample.holder:SetAlpha((vehicle and db.dockPins == false or not vehicle and db.pins == false) and 0.35 or 1)
    end
    for _, line in ipairs(rows) do
      line:SetAlpha(db.routeLines == false and 0 or math.max(0, math.min(1, tonumber(db.lineAlpha) or 0.9)))
    end
    if toggle then toggle.text:SetText(smallMap and L["Preview full-size World Map"] or L["Preview smaller World Map"]) end
  end
  return c
end

-- one display sample (window, timer box, map/minimap text, flight bar), as in
-- the previous appearanceControls preview
local function displaySample(cv, prefix, alpha, isBar, isLabel)
  local db = DW.db
  local sample = CreateFrame(isBar and "StatusBar" or "Frame", nil, cv, "BackdropTemplate")
  sample:SetPoint("TOPLEFT", 10, -10)
  if alpha then
    local thinBorder = isBar or prefix == "window"
    sample:SetBackdrop({
      bgFile = isBar and W8 or "Interface\\Tooltips\\UI-Tooltip-Background",
      edgeFile = thinBorder and W8 or "Interface\\Tooltips\\UI-Tooltip-Border",
      edgeSize = thinBorder and 1 or 12,
      insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    if prefix == "window" then
      ns.ApplyGoldBorder(sample)
      local report = ns.CreateGoldButton(sample, "Report this", 82, 20)
      report:SetPoint("TOPRIGHT", -5, -3)
      report:EnableMouse(false)
      sample.reportButton = report
    end
  end
  if isBar then
    sample:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    sample:SetStatusBarColor(0.2, 0.65, 1)
    sample:SetMinMaxValues(0, 1)
    sample:SetValue(0.55)
    sample:SetBackdropBorderColor(0, 0, 0, 1)
  end
  local heading = sample:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  local countdown = sample:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  local clock = sample:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  local icon = sample:CreateTexture(nil, "ARTWORK")
  icon:SetTexture(WATCH)
  icon:SetSize(28, 28)
  heading:SetText("DockWatch")
  clock:SetText("1:23")
  sample.countdown = countdown
  function sample.refresh(text, wrapCountdown)
    countdown:SetText(text or (isBar and L["Flying to %s"]:format("Stormwind") or L["Next departure: %s"]:format("1:23")))
    local size = DW:StyleWindowText(countdown, prefix)
    DW:StyleWindowText(heading, prefix)
    DW:StyleWindowText(clock, prefix)
    heading:ClearAllPoints()
    countdown:ClearAllPoints()
    clock:ClearAllPoints()
    icon:ClearAllPoints()
    heading:SetShown(not isBar and not isLabel)
    clock:SetShown(isBar)
    icon:SetShown(isLabel)
    local height
    if isLabel then
      icon:SetPoint("TOPLEFT", 8, -4)
      countdown:SetText(text or "1:23")
      countdown:SetPoint("TOP", icon, "BOTTOM", 0, -2)
      height = 44 + size
    elseif isBar then
      countdown:SetPoint("LEFT", 5, 0)
      countdown:SetJustifyH("LEFT")
      clock:SetPoint("RIGHT", -5, 0)
      height = math.max(24, size + 10)
    else
      heading:SetPoint("TOPLEFT", 8, -7)
      countdown:SetPoint("TOPLEFT", 8, -11 - size)
      local buttonShown = sample.reportButton and db.showReportButton ~= false
      if sample.reportButton then sample.reportButton:SetShown(buttonShown or false) end
      height = 18 + math.max(size + 4, buttonShown and 18 or 0) * 2
    end
    if alpha then
      local opacity = math.max(0, math.min(1, tonumber(db[prefix .. "Alpha"]) or alpha))
      sample:SetBackdropColor(0, 0, 0, opacity)
    end
    local measure = countdown.GetUnboundedStringWidth or countdown.GetStringWidth
    local textWidth = (wrapCountdown or isBar) and measure(countdown) or countdown:GetStringWidth()
    local titlePadding = sample.reportButton and db.showReportButton ~= false and 96 or 16
    local natural = isLabel and 110 or math.max(sample.reportButton and 140 or 210,
      (textWidth or 0) + (isBar and 100 or 16), (heading:GetStringWidth() or 0) + titlePadding)
    sample:SetWidth(math.min(CANVAS_W - 20, natural))
    if isBar then
      local available = sample:GetWidth() - (clock:GetStringWidth() or 0) - 18
      height = math.max(height, wrap(countdown, available) + 10)
    elseif wrapCountdown then
      height = height + math.max(0, wrap(countdown, sample:GetWidth() - 16) - size - 4)
    end
    sample:SetHeight(height)
    return height
  end
  return sample
end

local function minimapSampleText()
  local db = DW.db
  local mode = db.minimap.countdownMode or (db.minimap.favoriteOnly and "tracked" or "all")
  if mode == "none" or (mode == "tracked" and not db.favoriteDirection) then return "" end
  return DW.MinimapPreviewText and DW:MinimapPreviewText() or "1:23"
end

local function displayCard(kind, caption, prefix, alpha)
  local c = card(kind, caption)
  local cv = checker(c, CANVAS_W, 60)
  cv:SetPoint("TOPLEFT", 6, -28)
  local sample = displaySample(cv, prefix, alpha, false, not alpha)
  function c.refresh()
    local h = sample.refresh(prefix == "minimapLabel" and minimapSampleText() or nil)
    cv.resize(h + 20)
    c:SetHeight(28 + h + 20 + 6)
  end
  return c
end

local function etaCard()
  local c = card("eta", L["While aboard"])
  local cv = checker(c, CANVAS_W, 80)
  cv:SetPoint("TOPLEFT", 6, -28)
  local window = displaySample(cv, "window", 0.7, false, false)
  local mini = displaySample(cv, "minimapLabel", nil, false, true)
  mini:ClearAllPoints()
  mini:SetPoint("TOPRIGHT", -10, -10)
  local foot = footNote(c, cv)
  function c.refresh()
    local db = DW.db
    local h1 = window.refresh(db.etaWindow and L["Arriving at %s in %s"]:format("Auberdine", "1:23")
      or L["Next departure: %s"]:format("1:23"))
    local h2 = mini.refresh(minimapSampleText())
    window:SetShown(db.showWindow and true or false)
    mini:SetShown(db.minimap.show and true or false)
    if mini:GetWidth() then
      window:SetWidth(math.min(window:GetWidth(), CANVAS_W - 140))
      local countdown = window.countdown
      countdown.dwFitSize = nil -- StyleWindowText just restored the selected size.
      DW:FitTranslatedLabel(countdown, countdown:GetText(), window:GetWidth() - 16, 10)
    end
    local h = math.max(h1, h2) + 20
    cv.resize(h)
    local parts = {}
    if not db.showWindow then parts[#parts + 1] = L["The floating window is turned off."] end
    if not db.minimap.show then parts[#parts + 1] = L["The minimap icon is turned off."] end
    if not db.etaMinimap and db.minimap.show then parts[#parts + 1] = L["The minimap icon shows departures, not your arrival."] end
    foot:SetText(table.concat(parts, " "))
    local fh = #parts > 0 and (wrap(foot, CANVAS_W) + 8) or 0
    c:SetHeight(28 + h + 6 + fh)
  end
  return c
end

local function flightCard()
  local c = card("flightWindow", L["Flight timers"])
  local cv = checker(c, CANVAS_W, 60)
  cv:SetPoint("TOPLEFT", 6, -28)
  local window = displaySample(cv, "window", 0.7, false, false)
  local bar = displaySample(cv, "flightWindow", 0.9, true, false)
  local foot = footNote(c, cv)
  function c.refresh()
    local db = DW.db
    local on = db.flightTimers == true
    local mode = db.flightDisplay or "window"
    local showWindow = on and mode == "window"
    window:SetShown(showWindow)
    bar:SetShown(on and not showWindow)
    cv:SetShown(on)
    local h, text = 1, ""
    if not on then
      text = L["Flight timers are off. Turn on Show flight timers to use this display."]
    elseif showWindow then
      h = window.refresh(L["Flying to %s, arriving in %s"]:format(L["Stormwind"], "1:23"), true) + 20
    else
      h = bar.refresh(L["Flying to %s"]:format(L["Stormwind"])) + 20
      if mode == "quartz" then
        text = L["Shown when Quartz isn't available. Quartz styles its own bar."]
      end
    end
    cv.resize(h)
    foot:SetText(text)
    local fh = text ~= "" and (wrap(foot, CANVAS_W) + 8) or 0
    c:SetHeight(28 + h + 6 + fh)
  end
  return c
end

-- voice preview: plays a sample without touching the departure warning itself
local function previewVoiceFile()
  local strip = Config.stripChoice
  local route = strip and strip.raw
  if route and DW.DepartureVoice then
    local file = DW:DepartureVoice(route, strip.dock, strip.lane)
    if file then return file end
  end
  local voices = DW.DEPARTURE_VOICES and DW.DEPARTURE_VOICES["stormwind-mistsedge"]
  return voices and voices.a and voices.a[1]
end

local function playSample()
  local mode = DW.db.alertSound or "voices"
  local played
  if mode == "voices" then
    local file = previewVoiceFile()
    if file then
      local ok, result = pcall(PlaySoundFile, file, "Master")
      played = ok and result and true or false
    end
  elseif mode == "custom" then
    local ok, result = pcall(PlaySoundFile, "Interface\\AddOns\\" .. ADDON .. "\\Sounds\\boat.ogg", "Master")
    played = ok and result and true or false
  end
  if not played and SOUNDKIT then pcall(PlaySound, SOUNDKIT.RAID_WARNING, "Master") end
end

local function alertCard()
  local c = card("alert", L["Departure warning"])
  local cv = checker(c, CANVAS_W, 70)
  cv:SetPoint("TOPLEFT", 6, -28)
  local banner = cv:CreateFontString(nil, "OVERLAY")
  banner:SetFont(defaultFont(), 15, "THICKOUTLINE")
  banner:SetPoint("CENTER", 0, 4)
  banner:SetJustifyH("CENTER")
  banner:SetWidth(CANVAS_W - 12)
  local play = flatButton(c, L["Play sample"], 120, 22, 12)
  play:SetPoint("TOPLEFT", cv, "BOTTOMLEFT", 0, -6)
  play:SetScript("OnClick", playSample)
  tip(play, L["Play sample"], L["Plays the selected departure sound once so you can hear it. This is only a preview; it does not change when the real warning plays."])
  local foot = label(c, 11, C.muted)
  foot:SetPoint("LEFT", play, "RIGHT", 10, 0)
  foot:SetWidth(CANVAS_W - 130)
  c:SetHeight(28 + 70 + 34)
  function c.refresh()
    local db = DW.db
    local mode = db.alertSound or "voices"
    local secs = db.alertSecs or 30
    local dest = Config.stripChoice and Config.stripChoice.to or "Auberdine"
    if not db.alert then
      banner:SetTextColor(0.7, 0.7, 0.7)
      banner:SetText(L["Departure warning is off"])
      foot:SetText("")
    elseif mode == "voices" then
      banner:SetTextColor(1, 1, 1)
      banner:SetText(L["Voice announcement"])
      foot:SetText(L["%d seconds before departure; no banner"]:format(secs))
    else
      local info = ChatTypeInfo and ChatTypeInfo["RAID_WARNING"]
      banner:SetTextColor(info and info.r or 1, info and info.g or 0.28, info and info.b or 0)
      banner:SetText(L["Ride to %s departs in %d seconds!"]:format(dest, secs))
      foot:SetText(mode == "custom" and L["Sounds\\boat.ogg + Raid Warning banner"] or L["Blizzard sound + Raid Warning banner"])
    end
    setEnabled(play, db.alert and true or false)
  end
  return c
end

-- the radial picture of DockWatch users this character has heard from
local PEER_NODES = 24
local function networkCard()
  local c = card("network", L["Sharing network"], L["live"])
  local cv = CreateFrame("Frame", nil, c)
  cv:SetSize(CANVAS_W, 230)
  cv:SetPoint("TOPLEFT", 6, -28)
  local bg = solid(cv, C.tile, "BACKGROUND")
  bg:SetAllPoints()
  local cx, cy = CANVAS_W / 2, 115
  local lines, nodes = {}, {}
  for i = 1, PEER_NODES do
    if cv.CreateLine then
      local line = cv:CreateLine(nil, "BORDER")
      line:SetThickness(1)
      line:SetColorTexture(rgb(C.rule))
      lines[i] = line
    end
    local node = CreateFrame("Frame", nil, cv)
    node:SetSize(8, 8)
    node.tex = solid(node, C.text, "ARTWORK")
    node.tex:SetAllPoints()
    node:EnableMouse(true)
    node:SetScript("OnEnter", function(self)
      if not self.peer then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT", 4, 0)
      GameTooltip:SetText(self.peer.name, 1, 0.82, 0, 1, true)
      if self.peer.ver then GameTooltip:AddLine("DockWatch " .. self.peer.ver, 1, 1, 1, true) end
      GameTooltip:AddLine(L["Heard from %s ago"]:format(DW.fmtAgo(self.peer.age)), 0.8, 0.8, 0.8, true)
      GameTooltip:Show()
    end)
    node:SetScript("OnLeave", GameTooltip_Hide)
    nodes[i] = node
  end
  local me = CreateFrame("Frame", nil, cv)
  me:SetSize(12, 12)
  me:SetPoint("CENTER", cv, "TOPLEFT", cx, -cy)
  solid(me, C.brassHi, "OVERLAY"):SetAllPoints()
  local meText = label(cv, 11, C.muted)
  meText:SetPoint("TOP", me, "BOTTOM", 0, -3)
  meText:SetText(L["You"])
  local off = label(cv, 12, C.muted)
  off:SetPoint("CENTER", 0, 30)
  local stats = {}
  for i = 1, 4 do
    local row = CreateFrame("Frame", nil, c)
    row:SetSize(CANVAS_W, 20)
    row:SetPoint("TOPLEFT", cv, "BOTTOMLEFT", 0, -2 - (i - 1) * 21)
    local rule = solid(row, C.rule, "BORDER")
    rule:SetHeight(1)
    rule:SetPoint("TOPLEFT")
    rule:SetPoint("TOPRIGHT")
    row.k = label(row, 11, C.muted)
    row.k:SetPoint("LEFT", 4, -1)
    row.v = label(row, 11, C.text)
    row.v:SetPoint("RIGHT", -4, -1)
    row.v:SetJustifyH("RIGHT")
    stats[i] = row
  end
  c:SetHeight(28 + 230 + 4 * 21 + 8)
  local pulse, updateClock = 0, 0
  c:SetScript("OnUpdate", function(_, elapsed)
    pulse = pulse + elapsed
    updateClock = updateClock + elapsed
    if updateClock < 0.25 then return end
    updateClock = 0
    local a = 0.55 + 0.45 * math.abs(math.sin(pulse * 2))
    for _, node in ipairs(nodes) do
      if node.recent then node.tex:SetAlpha(a) else node.tex:SetAlpha(1) end
    end
  end)
  function c.refresh()
    local db = DW.db
    local now = GetServerTime and GetServerTime() or time() -- peers are stamped with server time
    local peers, lastHour = {}, 0
    for name, p in pairs(db.peers or {}) do
      if type(p) == "table" and type(p.seen) == "number" then
        local age = math.max(0, now - p.seen)
        peers[#peers + 1] = { name = name, ver = p.ver, age = age }
        if age < 3600 then lastHour = lastHour + 1 end
      end
    end
    table.sort(peers, function(a, b) return a.age < b.age end)
    local shown = db.share and math.min(#peers, PEER_NODES) or 0
    for i = 1, PEER_NODES do
      local node, line = nodes[i], lines[i]
      local peer = i <= shown and peers[i] or nil
      node.peer = peer
      if peer then
        local angle = (i - 1) / shown * 2 * math.pi - math.pi / 2
        local radius = (i % 2 == 0) and 78 or 96
        local x, y = cx + math.cos(angle) * radius * 1.45, cy + math.sin(angle) * radius
        node:ClearAllPoints()
        node:SetPoint("CENTER", cv, "TOPLEFT", x, -y)
        node.recent = peer.age < 600
        node.tex:SetColorTexture(rgb(peer.age < 3600 and C.text or C.muted))
        node:Show()
        if line then
          line:SetStartPoint("TOPLEFT", cv, cx, -cy)
          line:SetEndPoint("TOPLEFT", cv, x, -y)
          line:SetColorTexture(rgb(node.recent and C.brassLo or C.rule))
          line:Show()
        end
      else
        node.recent = nil
        node:Hide()
        if line then line:Hide() end
      end
    end
    me:SetShown(db.share and true or false)
    meText:SetShown(db.share and true or false)
    off:SetText(db.share and (#peers == 0 and L["No DockWatch users heard from yet"] or "") or L["Sharing is off"])
    stats[1].k:SetText(sharingText())
    stats[1].v:SetText("")
    stats[2].k:SetText(L["DockWatch users heard from (14 days)"])
    stats[2].v:SetText(tostring(#peers))
    stats[3].k:SetText(L["Heard from in the last hour"])
    stats[3].v:SetText(tostring(lastHour))
    stats[4].k:SetText(L["Connection messages in chat"])
    stats[4].v:SetText(db.channelConnectionMessages and L["on"] or L["off"])
  end
  return c
end

function Config.RefreshPreviews()
  if not (Config.frame and Config.frame:IsShown()) then return end
  local keys = {}
  if Config.query == "" then
    keys = PAGE_PREVIEWS[Config.page] or {}
  else
    local seen = {}
    for _, sec in ipairs(sections) do
      if sec.item.vis then
        for _, k in ipairs(PAGE_PREVIEWS[sec.page] or {}) do
          if not seen[k] then seen[k] = true keys[#keys + 1] = k end
        end
      end
    end
  end
  for _, c in pairs(cards) do c:Hide() end
  local y = -12
  for _, k in ipairs(keys) do
    local c = cards[k]
    if c and (not c.available or c.available()) then
      c.refresh()
      c:ClearAllPoints()
      c:SetPoint("TOPLEFT", Config.stageChild, "TOPLEFT", 12, y)
      c:Show()
      y = y - c:GetHeight() - 12
    end
  end
  Config.stageChild:SetHeight(-y)
  local range = math.max(0, -y - Config.stageScroll:GetHeight())
  Config.stageScroll.range = range
  Config.stageScroll:SetVerticalScroll(math.min(Config.stageScroll:GetVerticalScroll() or 0, range))
end

---------------------------------------------------------------------------
-- live departure strip (read-only DockWatchAPI)
---------------------------------------------------------------------------
local STRIP = { "ship", "zeppelin", "tram" }
local STRIP_VEHICLES = {
  ship = { title = L["Boat"], icon = ICON_SHIP },
  zeppelin = { title = L["Zeppelin"], icon = ICON_ZEPPELIN },
  tram = { title = L["Deeprun Tram"], icon = ICON_TRAM },
}

local function displayedFaction(context)
  local wanted = DW.db.factionShow or "mine"
  if wanted == "mine" then wanted = context.faction or "all" end
  return wanted
end

local function stripSelections()
  local db = DW.db
  if type(db.headerDepartures) ~= "table" then db.headerDepartures = {} end
  return db.headerDepartures
end

local function pickDepartures()
  local api = DockWatchAPI
  if not (api and api.IsReady and api.IsReady()) then return end
  local routes = api.GetRoutes()
  if not routes then return end
  local context = api.GetPlayerContext() or {}
  local identity = DW.BuildAPIIdentity and DW:BuildAPIIdentity()
  local db = DW.db
  local endpoints, at, best, hidden, choices, visibleVehicle = {}, {}, {}, {}, {}, {}
  local wanted = displayedFaction(context)
  local selected, pinned = stripSelections(), {}
  for i = 1, #STRIP do
    if type(selected[i]) == "string" then pinned[selected[i]] = true end
  end
  for _, route in ipairs(routes) do
    for _, ep in ipairs(route.endpoints or {}) do endpoints[ep.id] = ep end
  end
  for _, id in ipairs(context.atEndpoints or {}) do at[id] = true end
  for _, route in ipairs(routes) do
    local record = identity and identity.routeById and identity.routeById[route.id]
    local vehicle = route.vehicle
    if not vehicle and record and DW.DockTimerVehicle then vehicle = DW:DockTimerVehicle(record.route) end
    if not STRIP_VEHICLES[vehicle] then vehicle = "ship" end
    local visible = wanted == "all" or route.faction == "both" or route.faction == wanted
    for _, dir in ipairs(route.directions or {}) do
      if dir.departs then
        if visible then visibleVehicle[vehicle] = true else hidden[vehicle] = route.faction end
        local pick = { dir = dir, vehicle = vehicle, raw = record and record.route }
        choices[dir.id] = pick
        if visible or pinned[dir.id] then
          pick.dep = api.GetNextDeparture(dir.id)
          local rdir = identity and identity.directionById and identity.directionById[dir.id]
          pick.dock = rdir and rdir.dock
        end
        if visible and pick.dep and pick.dep.departsAt then
          -- Tracked direction first, then the current dock, then the soonest.
          pick.prio = (db.favoriteDirection == dir.id) and 0 or (at[dir.from] and 1) or 2
          local current = best[vehicle]
          if not current or pick.prio < current.prio
            or (pick.prio == current.prio and pick.dep.departsAt < current.dep.departsAt) then
            best[vehicle] = pick
          end
        end
      end
    end
  end
  for vehicle in pairs(visibleVehicle) do hidden[vehicle] = nil end
  return best, endpoints, api.Now(), hidden, choices, wanted
end

local function setStripRoute(col, source, destination, prefs, lane, laneIndex)
  local from = DW.View.EndpointName(source, prefs)
  local to = DW.View.EndpointName(destination, prefs)
  local full = L["%s to %s"]:format(from, to) .. (lane and (" - " .. lane) or "")
  if DW:UsesTranslatedLabels() then
    local shortFrom = DW:ShortPlaceLabel(from, source and source.place)
    local shortTo = DW:ShortPlaceLabel(to, destination and destination.place)
    local shortLane = lane and (laneIndex == 1 and L["Portal side"] or L["Far side"])
    local compact = shortFrom .. " - " .. shortTo .. (shortLane and (" - " .. shortLane) or "")
    local shown = DW:FitTranslatedLabel(col.route, compact, col.route:GetWidth(), 10)
    col.fullRoute = shown ~= full and full or nil
  else
    col.route:SetText(full)
  end
  return to
end

local function updateStrip()
  local db = DW.db
  local selected = stripSelections()
  local best, endpoints, now, hidden, choices, wanted = pickDepartures()
  local prefs = { familiarNames = db.familiarNames }
  local previewVehicle
  Config.stripChoice = nil
  for i, col in ipairs(Config.strip) do
    local manual = type(selected[i]) == "string"
    col.manual = manual
    local pick
    if manual then
      pick = choices and choices[selected[i]]
    else
      pick = best and best[STRIP[i]]
    end
    local vehicle = pick and pick.vehicle or STRIP[i]
    local spec = STRIP_VEHICLES[vehicle]
    local tracked = pick and db.favoriteDirection == pick.dir.id
    col.icon:SetTexture(spec.icon)
    col.directionId, col.fullRoute = pick and pick.dir.id, nil
    if col.filterHelp then applyFont(col.route) end
    col.filterHelp = nil
    local mode
    if tracked then mode = L["TRACKED"]
    elseif not manual then mode = L["AUTO"] end
    col.kind:SetText(spec.title:upper() .. (mode and ("  -  " .. mode) or ""))
    col.kind:SetTextColor(rgb(tracked and C.brassHi or C.muted))
    col.route:SetTextColor(rgb(C.muted))
    col.time:SetText("")
    if pick then
      local dep = pick.dep
      local lane = dep and db.showTrack ~= false and dep.laneName
      local to = setStripRoute(col, endpoints[pick.dir.from], endpoints[pick.dir.to], prefs, lane, dep and dep.lane)
      if dep and dep.departsAt then
        local left = math.max(0, dep.departsAt - now)
        local warn = db.alert and left <= (db.alertSecs or 30)
        col.time:SetText((dep.approximate and "~" or "") .. DW.fmt(left))
        col.route:SetTextColor(rgb(warn and C.brassHi or C.text))
        col.time:SetTextColor(rgb(warn and C.brassHi or C.text))
        if not previewVehicle or (vehicle == "ship" and previewVehicle ~= "ship") then
          Config.stripChoice = { raw = pick.raw, dock = pick.dock, lane = dep.lane, to = to }
          previewVehicle = vehicle
        end
      else
        col.time:SetText("—")
      end
    elseif manual then
      col.route:SetText(L["Saved departure unavailable"])
    elseif hidden and hidden[vehicle] and (wanted == "Horde" or wanted == "Alliance") then
      local title = wanted == "Horde" and L["Not shown with Horde-only routes"] or L["Not shown with Alliance-only routes"]
      local faction = hidden[vehicle]
      local help = faction == "Alliance" and L["%s is an Alliance route. To show it, change Routes for under World Map."]
        or faction == "Horde" and L["%s is a Horde route. To show it, change Routes for under World Map."]
        or L["To show more routes, change Routes for under World Map."]
      col.filterHelp = help:format(spec.title)
      local shown = DW:FitTranslatedLabel(col.route, title, col.route:GetWidth(), 10, true)
      col.fullRoute = shown ~= title and title or nil
    else
      col.route:SetText(L["No known departure right now"])
    end
  end
end

local function cycleStrip(slot, step)
  local _, endpoints, _, _, choices = pickDepartures()
  if not choices then return end
  local selected = stripSelections()
  local prefs = { familiarNames = DW.db.familiarNames }
  local ordered, labels = {}, {}
  for id, pick in pairs(choices) do
    local from = DW.View.EndpointName(endpoints[pick.dir.from], prefs)
    local to = DW.View.EndpointName(endpoints[pick.dir.to], prefs)
    labels[id] = L["%s to %s"]:format(from, to):lower()
    ordered[#ordered + 1] = id
  end
  table.sort(ordered, function(a, b)
    if labels[a] == labels[b] then return a < b end
    return labels[a] < labels[b]
  end)
  local current = 0 -- index zero represents Auto
  for i, id in ipairs(ordered) do
    if id == selected[slot] then current = i break end
  end
  selected[slot] = ordered[(current + step) % (#ordered + 1)]
  updateStrip()
end

-- the same favorite the World Map's Dock Timer click sets
local function trackDirection(id)
  if not id then return end
  local db = DW.db
  if db.favoriteDirection == id then db.favoriteDirection = false else db.favoriteDirection = id end
  DW:ApplySettings()
  if DW.UpdateMinimap then DW:UpdateMinimap(DW.minimapRows) end
  if DW.UpdateLDB then DW:UpdateLDB() end
  updateStrip()
  Config.Refresh()
end

---------------------------------------------------------------------------
-- window
---------------------------------------------------------------------------
local navButtons = {}

local function updateNav()
  for key, b in pairs(navButtons) do
    if key == "seasonal" then
      local icon, subtitle = seasonalPage()
      b.icon:SetTexture(icon)
      b.subtitle:SetText(subtitle)
      b:SetShown(Seasonal:IsPageAvailable())
    end
    local on = Config.query == "" and key == Config.page
    b.indicator:SetShown(on)
    b:SetBackdropBorderColor(rgb(on and C.brass or C.rule))
    b.title:SetTextColor(rgb(on and C.brassHi or C.text))
  end
  local db = DW.db
  local state = DW:GetSharingStatus()
  Config.navShare.square:SetColorTexture(rgb(state == "joined" and C.brassHi or C.muted))
  Config.navShare.text:SetText(sharingText(state))
  local unlocked = db.positioning == true
  Config.navLock.square:SetColorTexture(rgb(unlocked and C.danger or C.rule))
  Config.navLock.text:SetText(unlocked and L["Floating Window unlocked"] or L["Floating Window locked"])
end

function Config.layout()
  local f = Config.frame
  if not f then return end
  local season = Seasonal and Seasonal:GetSeason()
  local seasonalAvailable = Seasonal and Seasonal:IsPageAvailable()
  if Config.page == "seasonal" and not seasonalAvailable then Config.page = "display" end
  local function sectionAvailable(sec)
    if sec.available and not sec.available() then return false end
    return sec.page ~= "seasonal" or (seasonalAvailable and (not sec.season or sec.season == season))
  end
  local content, scroll = Config.content, Config.scroll
  local W = scroll:GetWidth()
  if not W or W < 100 then W = FRAME_W - NAV_W - STAGE_W - 12 end
  content:SetWidth(W)
  local q = Config.query
  for _, it in ipairs(items) do it.vis = false end
  if q == "" then
    for _, it in ipairs(items) do it.vis = it.page == Config.page and sectionAvailable(it.section or it) end
  else
    for _, sec in ipairs(sections) do
      if sectionAvailable(sec) then
        local hit = sec.search:find(q, 1, true)
        local any = false
        for _, child in ipairs(sec.children) do
          if hit or (child.search ~= "" and child.search:find(q, 1, true)) then
            child.vis = true
            any = true
          end
        end
        sec.item.vis = any
      end
    end
  end
  local page = pageInfo(Config.page)
  local subtitle = page.sub
  if page.key == "seasonal" then subtitle = select(2, seasonalPage()) end
  Config.pageTitle:SetText(q == "" and page.name or L["Search results"])
  Config.pageSub:SetText(q == "" and subtitle or L["Settings matching \"%s\" on every page"]:format(q))
  Config.pageTitle:ClearAllPoints()
  Config.pageTitle:SetPoint("TOPLEFT", content, "TOPLEFT", 24, -18)
  Config.pageSub:ClearAllPoints()
  Config.pageSub:SetPoint("TOPLEFT", Config.pageTitle, "BOTTOMLEFT", 0, -4)
  local y = -18 - 22 - 4 - 16 - 6
  local any = false
  for _, it in ipairs(items) do
    for _, fr in ipairs(it.frames) do fr:SetShown(it.vis) end
    if it.vis then
      any = true
      it.top = -y
      y = it.place(y, W)
      it.height = -y - it.top
      if it.dep then
        local on = it.dep() and true or false
        for _, fr in ipairs(it.frames) do fr:SetAlpha(on and 1 or 0.4) end
        if it.enable then it.enable(on) end
      end
    end
  end
  Config.noMatch:SetShown(not any)
  Config.noMatch:ClearAllPoints()
  Config.noMatch:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y - 6)
  Config.contentHeight = -y + 24
  content:SetHeight(Config.contentHeight)
  local range = math.max(0, Config.contentHeight - (scroll:GetHeight() or 0))
  Config.scrollBar:SetMinMaxValues(0, range)
  Config.scrollBar:SetShown(range > 0)
  if (Config.scrollBar:GetValue() or 0) > range then Config.scrollBar:SetValue(range) end
  updateNav()
end

function Config.Refresh()
  if not Config.frame then return end
  for _, it in ipairs(items) do if it.refresh then it.refresh() end end
  Config.layout()
  Config.RefreshPreviews()
end

function Config.ApplyMenuFont()
  for _, fs in ipairs(fontStrings) do applyFont(fs) end
  if Config.search then
    Config.search:SetFont(menuFontPath(), 12, "")
  end
  Config.Refresh()
end

local function selectPage(key)
  if Config.previewHighlight then Config.previewHighlight:Hide() end
  Config.page = key
  if Config.query ~= "" then
    Config.query = ""
    Config.search:SetText("")
  end
  closePopup()
  Config.scrollBar:SetValue(0)
  Config.stageScroll:SetVerticalScroll(0)
  Config.Refresh()
end

function Config.GoToPreviewSettings(kind)
  for _, item in ipairs(items) do
    if item.previewKey == kind then
      GameTooltip_Hide()
      selectPage(item.page)
      local _, range = Config.scrollBar:GetMinMaxValues()
      Config.scrollBar:SetValue(math.max(0, math.min(range, item.top - 8)))
      local highlight = Config.previewHighlight
      if not highlight then
        highlight = solid(Config.content, C.brassHi, "BACKGROUND", 0.24)
        Config.previewHighlight = highlight
      end
      highlight:ClearAllPoints()
      highlight:SetPoint("TOPLEFT", Config.content, "TOPLEFT", 18, -item.top)
      highlight:SetPoint("BOTTOMRIGHT", Config.content, "TOPRIGHT", -18, -item.top - item.height)
      highlight:Show()
      local ticket = {}
      highlight.ticket = ticket
      C_Timer.After(1.5, function()
        if highlight.ticket == ticket then highlight:Hide() end
      end)
      return
    end
  end
end

local function buildTitleBar(f)
  local bar = box("Frame", f, C.panel, C.panel)
  bar:SetPoint("TOPLEFT", 1, -1)
  bar:SetPoint("TOPRIGHT", -1, -1)
  bar:SetHeight(TITLE_H)
  local rule = solid(bar, C.brassLo, "BORDER")
  rule:SetHeight(1)
  rule:SetPoint("BOTTOMLEFT")
  rule:SetPoint("BOTTOMRIGHT")
  bar:EnableMouse(true)
  bar:RegisterForDrag("LeftButton")
  bar:SetScript("OnDragStart", function() f:StartMoving() end)
  bar:SetScript("OnDragStop", function()
    f:StopMovingOrSizing()
    local point, _, relativePoint, x, y = f:GetPoint()
    DW.db.configWindowPos = { point, relativePoint, x, y }
  end)

  local icon = bar:CreateTexture(nil, "ARTWORK")
  icon:SetTexture(WATCH)
  icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  icon:SetSize(26, 26)
  icon:SetPoint("LEFT", 10, 0)
  local title = label(bar, 16, C.brassHi)
  title:SetPoint("LEFT", icon, "RIGHT", 9, 0)
  title:SetText(NAME)
  local badge = box("Frame", bar, C.tile, C.rule)
  local version = label(badge, 11, C.muted)
  version:SetPoint("CENTER")
  version:SetText("v" .. tostring(DW.VERSION or "?"))
  badge:SetSize((version:GetStringWidth() or 40) + 14, 20)
  badge:SetPoint("LEFT", title, "RIGHT", 10, 0)

  local close = flatButton(bar, "X", 26, 26, 13)
  close:SetBackdropColor(rgb(C.tile))
  close:SetPoint("RIGHT", -8, 0)
  close:SetScript("OnClick", function() f:Hide() end)
  close:SetScript("OnEnter", function(self) self:SetBackdropColor(rgb(C.danger)) self:SetBackdropBorderColor(rgb(C.danger)) end)
  close:SetScript("OnLeave", function(self) self:SetBackdropColor(rgb(C.tile)) self:SetBackdropBorderColor(rgb(C.rule)) end)

  local search = CreateFrame("EditBox", nil, bar, "BackdropTemplate")
  skin(search, C.tile, C.rule)
  search:SetSize(230, 26)
  search:SetPoint("RIGHT", close, "LEFT", -8, 0)
  search:SetAutoFocus(false)
  search:SetFont(menuFontPath(), 12, "")
  search:SetTextColor(rgb(C.text))
  search:SetTextInsets(8, 28, 0, 0)
  local clearSearch = flatButton(search, "X", 20, 20, 11)
  clearSearch:SetPoint("RIGHT", -3, 0)
  clearSearch:Hide()
  clearSearch:SetScript("OnClick", function()
    GameTooltip_Hide()
    search:SetText("")
    search:SetFocus()
  end)
  tip(clearSearch, L["Clear search"], "")
  local placeholder = label(search, 12, C.muted)
  placeholder:SetPoint("LEFT", 8, 0)
  placeholder:SetText(L["Search settings..."])
  search:SetScript("OnTextChanged", function(self)
    local raw = self:GetText() or ""
    local text = raw:lower():gsub("^%s+", ""):gsub("%s+$", "")
    clearSearch:SetShown(raw ~= "")
    placeholder:SetShown(raw == "" and not self:HasFocus())
    if text ~= Config.query then
      Config.query = text
      closePopup()
      Config.scrollBar:SetValue(0)
      Config.Refresh()
    end
  end)
  search:SetScript("OnEditFocusGained", function(self) placeholder:Hide() self:SetBackdropBorderColor(rgb(C.brass)) end)
  search:SetScript("OnEditFocusLost", function(self)
    placeholder:SetShown((self:GetText() or "") == "")
    self:SetBackdropBorderColor(rgb(C.rule))
  end)
  search:SetScript("OnEscapePressed", function(self) self:SetText("") self:ClearFocus() end)
  search:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  Config.search = search

  local fontButton = dropButton(bar, 150, function() return DW:WindowFontChoices("menu") end,
    function() return DW.db.menuFont or "default" end,
    function(v) DW.db.menuFont = v Config.ApplyMenuFont() end)
  fontButton:SetPoint("RIGHT", search, "LEFT", -12, 0)
  tip(fontButton, L["Menu font"], L["Changes the font used throughout this settings window. SharedMedia fonts are included when available. The live previews keep their own font settings."])
  local fontLabel = label(bar, 11, C.muted)
  fontLabel:SetPoint("RIGHT", fontButton, "LEFT", -8, 0)
  fontLabel:SetText(L["Menu font"])
  Config.fontButton = fontButton
  return icon
end

local function buildStrip(f)
  local strip = box("Frame", f, C.panel, C.panel)
  strip:SetPoint("TOPLEFT", 1, -1 - TITLE_H)
  strip:SetPoint("TOPRIGHT", -1, -1 - TITLE_H)
  strip:SetHeight(STRIP_H)
  local rule = solid(strip, C.rule, "BORDER")
  rule:SetHeight(1)
  rule:SetPoint("BOTTOMLEFT")
  rule:SetPoint("BOTTOMRIGHT")
  local colW = (FRAME_W - 2) / 3
  Config.strip = {}
  for i, vehicle in ipairs(STRIP) do
    local slot = i
    local col = CreateFrame("Button", nil, strip)
    col:SetSize(colW, STRIP_H - 1)
    col:SetPoint("TOPLEFT", (i - 1) * colW, 0)
    col.hl = solid(col, C.card, "BACKGROUND")
    col.hl:SetAllPoints()
    col.hl:Hide()
    if i < #STRIP then
      local sep = solid(col, C.rule, "BORDER")
      sep:SetWidth(1)
      sep:SetPoint("TOPRIGHT")
      sep:SetPoint("BOTTOMRIGHT")
    end
    local icon = col:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(STRIP_VEHICLES[vehicle].icon)
    col.icon = icon
    icon:SetSize(28, 28)
    icon:SetPoint("LEFT", 12, 0)
    col.time = label(col, 18, C.text)
    col.time:SetPoint("RIGHT", -43, 0)
    col.time:SetJustifyH("RIGHT")
    col.kind = label(col, 10, C.muted)
    col.kind:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, 1)
    col.route = label(col, 13, C.text)
    col.route:SetPoint("BOTTOMLEFT", icon, "BOTTOMRIGHT", 10, 0)
    col.route:SetPoint("RIGHT", col, "RIGHT", -105, 0)
    if col.route.SetWordWrap then col.route:SetWordWrap(false) end
    local previous = flatButton(col, "", 26, 20)
    previous:SetPoint("TOPRIGHT", -8, -4)
    caret(previous, true):SetPoint("CENTER")
    col.previous = previous
    previous:SetScript("OnClick", function() cycleStrip(slot, -1) end)
    tip(previous, L["Show the previous route"], "")
    local following = flatButton(col, "", 26, 20)
    following:SetPoint("BOTTOMRIGHT", -8, 4)
    caret(following):SetPoint("CENTER")
    col.following = following
    following:SetScript("OnClick", function() cycleStrip(slot, 1) end)
    tip(following, L["Show the next route"], "")
    col:SetScript("OnEnter", function(self)
      self.hl:Show()
      GameTooltip:SetOwner(self, "ANCHOR_NONE")
      if self.filterHelp then
        GameTooltip:SetText(self.fullRoute or self.route:GetText(), 1, 0.82, 0, 1, true)
        GameTooltip:AddLine(self.filterHelp, 1, 1, 1, true)
      else
        GameTooltip:SetText(L["Track this departure"], 1, 0.82, 0, 1, true)
        if self.fullRoute then GameTooltip:AddLine(self.fullRoute, 1, 1, 1, true) end
        GameTooltip:AddLine(L["Click to track this direction, the same as clicking its Dock Timer on the World Map. Click again to stop tracking."], 1, 1, 1, true)
      end
      if self.manual then
        GameTooltip:AddLine(L["Use either arrow until %s appears to return to automatic selection."]:format(L["AUTO"]), 1, 1, 1, true)
      else
        GameTooltip:AddLine(L["Automatically picks your tracked route, then a departure from your dock, then the soonest departure. Use the arrows to pick a different one."], 1, 1, 1, true)
      end
      if (self.time:GetText() or ""):find("~%d") then
        GameTooltip:AddLine(L["~ means estimated. Ride this route to confirm it."], 0.7, 0.7, 0.7, true)
      end
      showSettingsTooltip(self)
    end)
    col:SetScript("OnLeave", function(self) self.hl:Hide() GameTooltip_Hide() end)
    col:SetScript("OnClick", function(self) trackDirection(self.directionId) end)
    Config.strip[i] = col
  end
end

local function statusButton(parent, y)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(NAV_W - 20, 18)
  b:SetPoint("BOTTOMLEFT", 12, y)
  b.square = solid(b, C.muted, "ARTWORK")
  b.square:SetSize(7, 7)
  b.square:SetPoint("LEFT")
  b.text = label(b, 11, C.muted)
  b.text:SetPoint("LEFT", b.square, "RIGHT", 7, 0)
  b.text:SetPoint("RIGHT")
  return b
end

local function buildNav(f)
  local nav = box("Frame", f, C.panel, C.panel)
  nav:SetPoint("TOPLEFT", 1, -1 - TITLE_H - STRIP_H)
  nav:SetPoint("BOTTOMLEFT", 1, 1)
  nav:SetWidth(NAV_W)
  local rule = solid(nav, C.rule, "BORDER")
  rule:SetWidth(1)
  rule:SetPoint("TOPRIGHT")
  rule:SetPoint("BOTTOMRIGHT")
  for i, page in ipairs(PAGES) do
    local b = box("Button", nav, C.card, C.rule)
    b:SetSize(NAV_W - 20, 54)
    b:SetPoint("TOPLEFT", 10, -12 - (i - 1) * 62)
    b.indicator = solid(b, C.brassHi, "OVERLAY")
    b.indicator:SetWidth(3)
    b.indicator:SetPoint("TOPLEFT", 1, -1)
    b.indicator:SetPoint("BOTTOMLEFT", 1, 1)
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(page.icon)
    b.icon = icon
    if page.trim then icon:SetTexCoord(0.08, 0.92, 0.08, 0.92) end
    icon:SetSize(28, 28)
    icon:SetPoint("LEFT", 12, 0)
    b.title = label(b, 13, C.text)
    b.title:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, 1)
    b.title:SetText(page.name)
    local sub = label(b, 10, C.muted)
    sub:SetPoint("TOPLEFT", b.title, "BOTTOMLEFT", 0, -3)
    sub:SetPoint("RIGHT", -6, 0)
    sub:SetText(page.sub or "")
    b.subtitle = sub
    b:SetScript("OnClick", function() selectPage(page.key) end)
    b:SetScript("OnEnter", function(self) self:SetBackdropBorderColor(rgb(C.brassHi)) end)
    b:SetScript("OnLeave", function() updateNav() end)
    navButtons[page.key] = b
  end
  local divider = solid(nav, C.rule, "BORDER")
  divider:SetHeight(1)
  divider:SetPoint("BOTTOMLEFT", 10, 54)
  divider:SetPoint("BOTTOMRIGHT", -10, 54)
  Config.navShare = statusButton(nav, 30)
  Config.navShare:SetScript("OnClick", function() selectPage("support") end)
  Config.navShare:SetScript("OnEnter", function(self)
    local state = DW:GetSharingStatus()
    GameTooltip:SetOwner(self, "ANCHOR_NONE")
    GameTooltip:SetText(sharingText(state), 1, 0.82, 0, 1, true)
    if state ~= "off" then
      local joined = 0
      for _, channel in ipairs(DW:PublicDiscoveryNames()) do
        if DW:ChannelMembership(channel) then joined = joined + 1 end
      end
      local detail = joined == 2 and L["Both sharing channels are joined."]
        or joined == 1 and L["One sharing channel is joined."]
        or L["Neither sharing channel is joined yet."]
      GameTooltip:AddLine(detail, 1, 1, 1, true)
    end
    GameTooltip:AddLine(L["Opens Sharing & Support."], 1, 1, 1, true)
    showSettingsTooltip(self)
  end)
  Config.navShare:SetScript("OnLeave", GameTooltip_Hide)
  Config.navLock = statusButton(nav, 10)
  Config.navLock:SetScript("OnClick", function()
    local db = DW.db
    local v = not (db.positioning == true)
    db.positioning = v
    db.locked = not v
    DW:ApplySettings()
    Config.Refresh()
  end)
  tip(Config.navLock, L["Unlock and position the DockWatch Floating Window"],
    L["Drag the DockWatch Floating Window where you want it, then lock it again."])
end

local function buildCenter(f)
  local holder = CreateFrame("Frame", nil, f)
  holder:SetPoint("TOPLEFT", 1 + NAV_W, -1 - TITLE_H - STRIP_H)
  holder:SetPoint("BOTTOMRIGHT", -1 - STAGE_W, 1)
  local bg = solid(holder, C.ground, "BACKGROUND")
  bg:SetAllPoints()
  local scroll = CreateFrame("ScrollFrame", nil, holder)
  scroll:SetPoint("TOPLEFT")
  scroll:SetPoint("BOTTOMRIGHT", -12, 0)
  local content = CreateFrame("Frame", nil, scroll)
  content:SetSize(FRAME_W - NAV_W - STAGE_W - 14, 800)
  scroll:SetScrollChild(content)
  local bar = CreateFrame("Slider", nil, holder)
  bar:SetOrientation("VERTICAL")
  bar:SetPoint("TOPRIGHT", -2, -6)
  bar:SetPoint("BOTTOMRIGHT", -2, 6)
  bar:SetWidth(8)
  local track = solid(bar, C.tile, "BACKGROUND")
  track:SetAllPoints()
  local thumb = bar:CreateTexture(nil, "OVERLAY")
  thumb:SetColorTexture(rgb(C.brassLo))
  thumb:SetSize(8, 48)
  bar:SetThumbTexture(thumb)
  bar:SetValueStep(1)
  bar:SetMinMaxValues(0, 0)
  bar:SetValue(0)
  bar:SetScript("OnValueChanged", function(_, v) scroll:SetVerticalScroll(v) end)
  scroll:EnableMouseWheel(true)
  scroll:SetScript("OnMouseWheel", function(_, delta)
    local lo, hi = bar:GetMinMaxValues()
    bar:SetValue(math.max(lo or 0, math.min(hi or 0, (bar:GetValue() or 0) - delta * 48)))
  end)
  Config.scroll, Config.content, Config.scrollBar = scroll, content, bar
  Config.pageTitle = label(content, 19, C.text)
  Config.pageSub = label(content, 12, C.muted)
  Config.noMatch = label(content, 12, C.muted)
  Config.noMatch:SetText(L["No settings match."])
end

local function buildStage(f)
  local stage = box("Frame", f, C.panel, C.panel)
  stage:SetPoint("TOPRIGHT", -1, -1 - TITLE_H - STRIP_H)
  stage:SetPoint("BOTTOMRIGHT", -1, 1)
  stage:SetWidth(STAGE_W)
  local rule = solid(stage, C.rule, "BORDER")
  rule:SetWidth(1)
  rule:SetPoint("TOPLEFT")
  rule:SetPoint("BOTTOMLEFT")
  local head = label(stage, 12, C.brassHi)
  head:SetPoint("TOPLEFT", 14, -12)
  head:SetText(L["LIVE PREVIEW"])
  local sub = label(stage, 11, C.muted)
  sub:SetPoint("TOPRIGHT", -14, -13)
  sub:SetJustifyH("RIGHT")
  sub:SetText(L["Click a preview to jump to its settings"])
  local hr = solid(stage, C.rule, "BORDER")
  hr:SetHeight(1)
  hr:SetPoint("TOPLEFT", 1, -34)
  hr:SetPoint("TOPRIGHT", 0, -34)
  local scroll = CreateFrame("ScrollFrame", nil, stage)
  scroll:SetPoint("TOPLEFT", 1, -35)
  scroll:SetPoint("BOTTOMRIGHT", 0, 1)
  local child = CreateFrame("Frame", nil, scroll)
  child:SetSize(STAGE_W - 1, 600)
  scroll:SetScrollChild(child)
  scroll:EnableMouseWheel(true)
  scroll:SetScript("OnMouseWheel", function(self, delta)
    local range = self.range or 0
    self:SetVerticalScroll(math.max(0, math.min(range, (self:GetVerticalScroll() or 0) - delta * 40)))
  end)
  Config.stageScroll, Config.stageChild = scroll, child
  if DW.UpdateDockAnnounce then
    announcementCard(false)
    announcementCard(true)
  end
  mapPinCard("dock")
  mapPinCard("moving")
  if ns.HolidayIcons then
    mapPinCard("holidayDock")
    mapPinCard("holidayMoving")
  end
  displayCard("mapWindow", L["World Map timer box"], "mapWindow", 0.75)
  displayCard("mapLabel", L["Map boat, zeppelin and clock text"], "mapLabel")
  displayCard("window", L["Floating window"], "window", 0.7)
  displayCard("minimapLabel", L["Minimap countdown text"], "minimapLabel")
  flightCard()
  etaCard()
  alertCard()
  networkCard()
end

local function build()
  local f = box("Frame", UIParent, C.ground, C.brass, FRAME_NAME)
  f:SetSize(FRAME_W, FRAME_H)
  local pos = DW.db.configWindowPos
  if type(pos) == "table" and pos[1] then
    f:SetPoint(pos[1], UIParent, pos[2] or pos[1], tonumber(pos[3]) or 0, tonumber(pos[4]) or 0)
  else
    f:SetPoint("CENTER")
  end
  f:SetFrameStrata("DIALOG")
  f:SetToplevel(true)
  f:SetMovable(true)
  f:SetClampedToScreen(true)
  f:EnableMouse(true)
  f:Hide()
  Config.frame = f
  if UISpecialFrames then table.insert(UISpecialFrames, FRAME_NAME) end -- Escape closes it

  local clock = buildTitleBar(f)
  buildStrip(f)
  buildNav(f)
  buildCenter(f)
  buildStage(f)
  buildSettings()
  if Seasonal then
    ns.WinterVeilDecor.Attach(f, clock, TITLE_H)
    ns.NewYear.Attach(f)
    Seasonal:SetRefreshCallback(Config.Refresh)
  end

  local function applyPendingSlider()
    if not Config.pendingSliderApply then return end
    Config.pendingSliderApply = false
    DW:ApplySettings()
  end
  local stripClock, statusClock, sliderClock = 1, 0, 0
  f:SetScript("OnUpdate", function(_, elapsed)
    stripClock = stripClock + elapsed
    statusClock = statusClock + elapsed
    sliderClock = sliderClock + elapsed
    if sliderClock >= 0.25 then
      sliderClock = 0
      applyPendingSlider()
    end
    if stripClock >= 1 then
      stripClock = 0
      updateStrip()
      local minimap = cards.minimapLabel
      if minimap and minimap:IsShown() then minimap.refresh() end
    end
    if statusClock >= 2 then
      statusClock = 0
      for _, it in ipairs(items) do if it.refresh and it.vis then it.refresh() end end
      updateNav()
      if cards.network and cards.network:IsShown() then cards.network.refresh() end
    end
  end)
  f:SetScript("OnShow", function()
    updateStrip()
    Config.Refresh()
    if C_Timer then C_Timer.After(0, function() Config.Refresh() end) end -- again once fonts have measured
  end)
  f:SetScript("OnHide", function()
    applyPendingSlider()
    closePopup()
    Config.search:ClearFocus()
    Config.search:SetText("")
  end)
  if hooksecurefunc then
    hooksecurefunc(DW, "ApplySettings", function() Config.RefreshPreviews() end)
  end
end

function Config.Show()
  if not DW.db then return end
  if not Config.frame then build() end
  -- the game's Settings window would sit on top; close it first
  if SettingsPanel and SettingsPanel:IsShown() and HideUIPanel then pcall(HideUIPanel, SettingsPanel) end
  Config.frame:Show()
  Config.frame:Raise()
end

---------------------------------------------------------------------------
-- launcher in Options > AddOns, and the entry points DockWatch calls
---------------------------------------------------------------------------
StaticPopupDialogs["DOCKWATCH_RESET"] = {
  text = L["This will erase learned route times and revert to baseline times, which may be inaccurate until DockWatch learns new route times. Continue?"],
  button1 = YES, button2 = NO,
  OnAccept = function() DW:ResetSchedules() DW:ApplySettings() end,
  timeout = 0, whileDead = true, hideOnEscape = true,
}

local root, category

function DW:SetupOptions()
  if root then return end
  root = CreateFrame("Frame")
  root.name = NAME
  local panel = box("Frame", root, C.ground, C.brass)
  panel:SetPoint("TOPLEFT", 16, -16)
  panel:SetSize(560, 230)
  local icon = panel:CreateTexture(nil, "ARTWORK")
  icon:SetTexture(WATCH)
  icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  icon:SetSize(52, 52)
  icon:SetPoint("TOPLEFT", 20, -20)
  local title = label(panel, 20, C.brassHi)
  title:SetPoint("TOPLEFT", icon, "TOPRIGHT", 14, -4)
  title:SetText(NAME)
  local version = label(panel, 12, C.muted)
  version:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
  version:SetText(L["Version %s"]:format(tostring(DW.VERSION or "?")))
  local rule = solid(panel, C.brassLo, "BORDER")
  rule:SetHeight(1)
  rule:SetPoint("TOPLEFT", 20, -86)
  rule:SetPoint("TOPRIGHT", -20, -86)
  local desc = label(panel, 13, C.text)
  desc:SetPoint("TOPLEFT", 20, -100)
  desc:SetWidth(520)
  desc:SetText(L["Boat, zeppelin, and tram schedules. Settings open in their own window, with room for live previews of every display."])
  local open = flatButton(panel, L["Open DockWatch Settings"], 220, 32, 14)
  open:SetBackdropBorderColor(rgb(C.brass))
  open.text:SetTextColor(rgb(C.brassHi))
  open:SetPoint("TOPLEFT", 20, -146)
  open:SetScript("OnClick", function() Config.Show() end)
  open:SetScript("OnLeave", function(self) self:SetBackdropBorderColor(rgb(C.brass)) end)
  local slash = label(panel, 12, C.muted)
  slash:SetPoint("TOPLEFT", open, "BOTTOMLEFT", 0, -12)
  slash:SetWidth(520)
  slash:SetText(L["Also opens with /dw options, /dockwatch options, or by clicking the minimap pocket watch."])

  if Settings and Settings.RegisterCanvasLayoutCategory then
    category = Settings.RegisterCanvasLayoutCategory(root, NAME)
    Settings.RegisterAddOnCategory(category)
  elseif InterfaceOptions_AddCategory then
    InterfaceOptions_AddCategory(root)
  end
end

function DW:OptionsHeight() return Config.contentHeight or 0 end -- for testing

-- /dw options and the minimap button always open the settings window.
function DW:OpenOptions()
  Config.Show()
end

function DW:ToggleOptions()
  local frame = Config.frame
  if frame and frame:IsShown() then
    frame:Hide()
  else
    self:OpenOptions()
  end
end
