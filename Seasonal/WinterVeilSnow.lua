local ADDON, ns = ...
if ns.DISABLED then return end

local DW = ns.DW
local Snow = {}
ns.WinterVeilSnow = Snow
local layer = CreateFrame("Frame", nil, UIParent)
layer:SetAllPoints()
layer:SetFrameStrata("FULLSCREEN_DIALOG")
layer:SetFrameLevel(100)
layer:EnableMouse(false)
layer:Hide()

local flakes = {}
local rotateTexture
local intensity, fadeFrom, fadeElapsed, snowing = 0, 0, 0, false
local fullTurn = 2 * math.pi

local function resetPosition(flake, height, enterFromTop)
  flake.x = math.random()
  if enterFromTop then
    flake.y = height + flake.size / 2 + math.random() * 90
  else
    flake.y = math.random() * height
  end
end

local function prepareFlakes()
  if #flakes == 0 then
    rotateTexture = ns.WinterVeilDecor.GetTextureRotation(layer)
    for _ = 1, 40 do
      local style = math.random(10) <= 7 and math.random(2) or math.random(3, 4)
      local size = math.random(8, 28)
      local image = layer:CreateTexture(nil, "OVERLAY")
      image:SetTexture("Interface\\AddOns\\" .. ADDON .. "\\Seasonal\\Snowflakes.tga")
      image:SetTexCoord((style - 1) / 4, style / 4, 0, 1)
      image:SetSize(size, size)
      image:SetAlpha(0.5 + math.random() * 0.4)
      flakes[#flakes + 1] = {
        image = image, size = size, speed = 30 + (size - 8) * 2.5,
        sway = 6 + math.random() * 12, phase = math.random() * fullTurn,
        swaySpeed = 0.6 + math.random() * 0.7,
        angle = math.random() * fullTurn,
        spin = style >= 3 and (math.random() < 0.5 and -1 or 1) * (0.15 + math.random() * 0.4),
      }
    end
  end
  local height = layer:GetHeight()
  for _, flake in ipairs(flakes) do resetPosition(flake, height, false) end
end

function Snow.Reset()
  intensity, snowing = 0, false
  layer:SetScript("OnUpdate", nil)
  layer:Hide()
end

local function update(_, delta)
  local duration = snowing and 1 or 2
  if fadeElapsed < duration then
    fadeElapsed = math.min(duration, fadeElapsed + delta)
    local target = snowing and 1 or 0
    intensity = fadeFrom + (target - fadeFrom) * (fadeElapsed / duration)
    if not snowing and fadeElapsed == duration then
      Snow.Reset()
      return
    end
    layer:SetAlpha(intensity)
  end
  local width, height = layer:GetSize()
  for _, flake in ipairs(flakes) do
    flake.y = flake.y - flake.speed * delta
    if flake.y < -flake.size / 2 then resetPosition(flake, height, true) end
    flake.phase = (flake.phase + flake.swaySpeed * delta) % fullTurn
    local x = flake.x * width + math.sin(flake.phase) * flake.sway
    flake.image:ClearAllPoints()
    flake.image:SetPoint("CENTER", layer, "BOTTOMLEFT", x, flake.y)
    if rotateTexture and flake.spin then
      flake.angle = (flake.angle + flake.spin * delta) % fullTurn
      rotateTexture(flake.image, flake.size, flake.size, flake.angle, math.cos(flake.angle), math.sin(flake.angle))
    end
  end
end

function Snow.Update(flying)
  local wanted = flying and DW.db and DW.db.winterVeilSnow ~= false or false
  if snowing == wanted then return end
  snowing = wanted
  fadeFrom, fadeElapsed = intensity, 0
  if wanted and not layer:IsShown() then
    prepareFlakes()
    layer:SetAlpha(0)
    layer:SetScript("OnUpdate", update)
    layer:Show()
  end
end
