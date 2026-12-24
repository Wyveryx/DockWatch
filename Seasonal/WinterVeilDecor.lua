local ADDON, ns = ...
if ns.DISABLED then return end
local DW = ns.DW
local Decor = {}
ns.WinterVeilDecor = Decor

local MEDIA = "Interface\\AddOns\\" .. ADDON .. "\\Seasonal\\"
-- Zero-based alpha bounds, with exclusive right and bottom edges.
local HAT = { 5, 5, 248, 209 }
local SIDE = { 2, 70, 109, 441 }
local CAP = { 56, 70, 79, 104 }
local RIBBON = { 45, 104, 77, 131 }
local BELLS = { 2, 131, 109, 337 }
local TAIL = { 45, 362, 81, 441 }
local BELL_CENTER_ROW = 263
local defaults = {
  hat = { x = -15, y = -18, scale = 1.6, angle = -17 },
  left = { x = 0, y = -11, scale = 0.95, angle = 0 },
  right = { x = 0, y = -11, scale = 1, angle = 0 },
}
local root, icon, titleHeight, hat, layers, horizontal
local rotationMode
local vertices = { UPPER_LEFT_VERTEX or 1, LOWER_LEFT_VERTEX or 2,
  UPPER_RIGHT_VERTEX or 3, LOWER_RIGHT_VERTEX or 4 }

local function passiveLayer(parent)
  local layer = CreateFrame("Frame", nil, parent)
  layer:SetAllPoints(parent)
  layer:SetFrameLevel(parent:GetFrameLevel() + 2)
  layer:EnableMouse(false)
  return layer
end

local function texture(layer, file)
  local image = layer:CreateTexture(nil, "OVERLAY")
  image:SetTexture(MEDIA .. file)
  return image
end

local function crop(image, w, h, x0, y0, x1, y1, width, flipX, flipY)
  local left, right = x0 / w, x1 / w
  local top, bottom = y0 / h, y1 / h
  if flipX then left, right = right, left end
  if flipY then top, bottom = bottom, top end
  image:SetTexCoord(left, right, top, bottom)
  local height = width * (y1 - y0) / (x1 - x0)
  image:SetSize(width, height)
  return height
end

local function verifyRotation(layer)
  local probe = texture(layer, "SantaHat.tga")
  probe:Hide()
  probe:SetSize(52, 44)
  probe:SetTexCoord(5 / 256, 248 / 256, 5 / 256, 209 / 256)
  local vertexOK = false
  if probe.SetVertexOffset and probe.GetVertexOffset then
    local ok, x, y = pcall(function()
      probe:SetVertexOffset(vertices[1], 2, 3)
      return probe:GetVertexOffset(vertices[1])
    end)
    vertexOK = ok and x == 2 and y == 3
  end
  local nativeOK = false
  if probe.SetRotation and probe.GetRotation and probe.GetTexCoord then
    nativeOK = pcall(function()
      local original = { probe:GetTexCoord() }
      assert(#original == 8)
      probe:SetRotation(math.rad(-15))
      assert(math.abs(probe:GetRotation() - math.rad(-15)) < 0.001)
      local rotated = { probe:GetTexCoord() }
      for i = 1, 8 do assert(original[i] == rotated[i]) end
    end)
  end
  rotationMode = vertexOK and "vertices" or (nativeOK and "native" or "none")
  probe:SetTexture(nil)
end

local function rotated(x, y, cosine, sine)
  return x * cosine + y * sine, y * cosine - x * sine
end

local function rotateTexture(image, width, height, angle, cosine, sine)
  if rotationMode == "vertices" then
    local halfW, halfH = width / 2, height / 2
    for index, vertex in ipairs(vertices) do
      local x = index < 3 and -halfW or halfW
      local y = index % 2 == 1 and halfH or -halfH
      local rx, ry = rotated(x, y, cosine, sine)
      image:SetVertexOffset(vertex, rx - x, ry - y)
    end
  elseif rotationMode == "native" then
    image:SetRotation(-angle)
  end
end

function Decor.GetTextureRotation(layer)
  if not rotationMode then verifyRotation(layer) end
  if rotationMode ~= "none" then return rotateTexture end
end

local function layoutHat()
  local p = defaults.hat
  local x0, y0, x1, y1 = unpack(HAT)
  local width = (titleHeight + 4) * p.scale * (x1 - x0) / (y1 - y0)
  local height = crop(hat, 256, 256, x0, y0, x1, y1, width)
  local angle = math.rad(p.angle)
  hat:ClearAllPoints()
  hat:SetPoint("CENTER", icon, "TOP", p.x, p.y + height / 2)
  rotateTexture(hat, width, height, angle, math.cos(angle), math.sin(angle))
end

local function layoutSide(name)
  local p, side = defaults[name], layers[name]
  local right = name == "right"
  local edge = right and "RIGHT" or "LEFT"
  local halfHeight = math.max(0, root:GetHeight() / 2 - 12 - math.abs(p.y))
  local above = BELL_CENTER_ROW - SIDE[2]
  local below = BELLS[4] - BELL_CENTER_ROW + (RIBBON[4] - RIBBON[2]) + (TAIL[4] - TAIL[2])
  local factor = math.min(p.scale * 0.52, halfHeight / math.max(above, below))
  local width = (SIDE[3] - SIDE[1]) * factor
  local angle = rotationMode == "none" and 0 or math.rad(p.angle)
  local cosine, sine = math.cos(angle), math.sin(angle)
  -- Keep the rotated ornament outside the frame even at the extremes of the angle slider.
  local extent = width / 2 * cosine + halfHeight * math.abs(sine)
  local centerX = p.x + (right and extent or -extent)
  local y, count = halfHeight, 0

  local function slice(box, lastRow, flipY, firstRow)
    count = count + 1
    local image = side.images[count]
    if not image then
      image = texture(side.frame, "SleighBellSide.tga")
      if image.SetSnapToPixelGrid then image:SetSnapToPixelGrid(false) end
      side.images[count] = image
    end
    local x0, y0, x1 = unpack(box)
    y0 = firstRow or y0
    local sliceWidth = (x1 - x0) * factor
    local sliceHeight = crop(image, 128, 512, x0, y0, x1, lastRow, sliceWidth, right, flipY)
    local x = ((x0 + x1) - (SIDE[1] + SIDE[3])) * factor / 2
    local rx, ry = rotated(right and -x or x, y - sliceHeight / 2, cosine, sine)
    image:ClearAllPoints()
    image:SetPoint("CENTER", root, edge, centerX + rx, p.y + ry)
    rotateTexture(image, sliceWidth, sliceHeight, angle, cosine, sine)
    image:Show()
    y = y - sliceHeight
  end

  local function fillRibbon(extra, reverse)
    local start, finish = RIBBON[2], RIBBON[4]
    local pairRows = 2 * (finish - start)
    local pairs = math.floor(extra / pairRows)
    for _ = 1, pairs do
      slice(RIBBON, finish, reverse)
      slice(RIBBON, finish, not reverse)
    end
    local partial = (extra - pairs * pairRows) / 2
    if partial > 0.001 then
      local first = reverse and finish - partial or start
      local last = reverse and finish or start + partial
      slice(RIBBON, last, reverse, first)
      slice(RIBBON, last, not reverse, first)
    end
    slice(RIBBON, finish, reverse)
  end

  if factor > 0 then
    local sourceHalf = halfHeight / factor
    slice(CAP, CAP[4], false)
    fillRibbon(math.max(0, sourceHalf - above), false)
    slice(BELLS, BELLS[4], false)
    -- Start at the narrow end below the bells, then finish at the wide end by the tail.
    fillRibbon(math.max(0, sourceHalf - below), true)
    slice(TAIL, TAIL[4], false)
  end
  for index = count + 1, #side.images do side.images[index]:Hide() end
end

function Decor.Refresh()
  if not root then return end
  local visible = DW.db and DW.db.winterVeilArtwork ~= false
    and ns.Seasonal:GetSeason() == "winterVeil"
  for _, garland in ipairs(horizontal) do garland:SetShown(visible) end
  layers.hat:SetShown(visible)
  layers.left.frame:SetShown(visible)
  layers.right.frame:SetShown(visible)
end

function Decor.Attach(frame, clock, barHeight)
  root, icon, titleHeight = frame, clock, barHeight
  -- Keep the existing top and bottom garland geometry.
  local top = texture(root, "Garland.tga")
  top:SetSize(630, 70)
  top:SetPoint("CENTER", root, "TOP", 0, 17)
  local bottom = texture(root, "Garland.tga")
  bottom:SetSize(380, 44)
  bottom:SetPoint("CENTER", root, "BOTTOM", 0, -12)
  horizontal = { top, bottom }
  -- A texture cannot itself parent a frame. Anchor the hat to the clock texture.
  layers = {
    hat = passiveLayer(icon:GetParent()),
    left = { frame = passiveLayer(root), images = {} },
    right = { frame = passiveLayer(root), images = {} },
  }
  hat = texture(layers.hat, "SantaHat.tga")
  Decor.GetTextureRotation(layers.hat)
  layoutHat()
  layoutSide("left")
  layoutSide("right")
  root:HookScript("OnSizeChanged", function()
    layoutSide("left")
    layoutSide("right")
  end)
  root:HookScript("OnShow", Decor.Refresh)
  Decor.Refresh()
end

