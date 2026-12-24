local ADDON, ns = ...
if ns.DISABLED then return end

local DW, Seasonal = ns.DW, ns.Seasonal
local NewYear = {}
ns.NewYear = NewYear

local MEDIA = "Interface\\AddOns\\" .. ADDON .. "\\Seasonal\\"
local playFile = PlaySoundFile or (C_Sound and C_Sound.PlaySoundFile)
local stopSound = StopSound or (C_Sound and C_Sound.StopSound)
local soundDuration = 6.227
local gold, blue, red = {255, 200, 80}, {110, 190, 255}, {255, 70, 60}
local bursts = {
  {0.00, gold}, {1.15, blue}, {1.60, red},
  {2.60, gold}, {3.55, blue}, {4.00, red},
}
local banner
local midnightGrace = 60
local midnightEligible, midnightChecked = false, false
local overlay = CreateFrame("Frame", nil, UIParent)
overlay:SetAllPoints()
overlay:SetFrameStrata("TOOLTIP")
overlay:SetFrameLevel(100)
overlay:EnableMouse(false)
local pool = {}
local started, nextBurst, soundHandle, lastX, lastY, wasOnTaxi, midnightShowing

function NewYear.RefreshBanner()
  if not banner then return end
  banner:SetShown(Seasonal:GetSeason() == "newYear" and DW.db and DW.db.newYearBanner ~= false)
end

function NewYear.Attach(frame)
  local layer = CreateFrame("Frame", nil, frame)
  layer:SetAllPoints(frame)
  -- The window's dropdowns can reach 61 levels above the settings frame.
  layer:SetFrameLevel(frame:GetFrameLevel() + 70)
  layer:EnableMouse(false)
  banner = layer:CreateTexture(nil, "OVERLAY")
  banner:SetTexture(MEDIA .. "NewYearBanner.tga")
  banner:SetSize(793, 793 / 8)
  banner:SetPoint("CENTER", frame, "TOP", 0, 34)
  frame:HookScript("OnShow", NewYear.RefreshBanner)
  NewYear.RefreshBanner()
end

function NewYear.StopShow()
  if soundHandle and stopSound then pcall(stopSound, soundHandle) end
  started, nextBurst, soundHandle, lastX, lastY, midnightShowing = nil, nil, nil, nil, nil, nil
  for _, image in ipairs(pool) do image.burstAt = nil; image:Hide() end
end

function NewYear.CheckSeason()
  if started and Seasonal:GetSeason() ~= "newYear" then NewYear.StopShow() end
end

local function spriteFrame(image, frame)
  local left, top = (frame % 4) / 4, math.floor(frame / 4) / 4
  image:SetTexCoord(left, left + 0.25, top, top + 0.25)
end

local function launchBurst(age, at, tint)
  local image
  for _, candidate in ipairs(pool) do
    if not candidate.burstAt then image = candidate; break end
  end
  if not image then
    image = overlay:CreateTexture(nil, "OVERLAY")
    image:SetTexture(MEDIA .. "DockWatch_Firework.tga")
    image:SetBlendMode("ADD")
    pool[#pool + 1] = image
  end
  local width, height = overlay:GetSize()
  local size = math.min(256, width / 2, height / 3)
  local half = size / 2
  local minX, maxX = half, width - half
  local minY, maxY = height / 3 + half, height - half
  local x, y
  for _ = 1, 12 do
    x = minX + math.random() * (maxX - minX)
    y = minY + math.random() * (maxY - minY)
    if not lastX or math.abs(x - lastX) >= size or math.abs(y - lastY) >= size then break end
  end
  if lastX and math.abs(x - lastX) < size and math.abs(y - lastY) < size then
    x = lastX < width / 2 and maxX or minX
  end
  lastX, lastY = x, y
  image.burstAt = at
  image:ClearAllPoints()
  image:SetPoint("CENTER", overlay, "BOTTOMLEFT", x, y)
  image:SetSize(size, size)
  image:SetVertexColor(tint[1] / 255, tint[2] / 255, tint[3] / 255)
  spriteFrame(image, math.floor((age - at) * 16))
  image:Show()
end

local function animate(age)
  for _, image in ipairs(pool) do
    if image.burstAt then
      local frame = math.floor((age - image.burstAt) * 16)
      if frame >= 16 then image.burstAt = nil; image:Hide()
      else spriteFrame(image, frame) end
    end
  end
  while bursts[nextBurst] and age >= bursts[nextBurst][1] do
    local at, tint = unpack(bursts[nextBurst])
    if age - at < 1 then launchBurst(age, at, tint) end
    nextBurst = nextBurst + 1
  end
  if age >= soundDuration then
    soundHandle = nil
    NewYear.StopShow()
  end
end

local function playShow(atMidnight)
  if Seasonal:GetSeason() ~= "newYear" or not DW.db then return end
  local showBursts = DW.db.newYearFireworks ~= false
  local playAudio = playFile and DW.db.newYearFireworksSound ~= false
  if not showBursts and not (atMidnight and playAudio) then return end
  NewYear.StopShow()
  midnightShowing = atMidnight
  started, nextBurst = GetTime(), showBursts and 1 or #bursts + 1
  if playAudio then
    local ok, played, handle = pcall(playFile, MEDIA .. "DockWatch_Fireworks.ogg", "SFX")
    if ok and not DW.secret(played) and played and not DW.secret(handle) then soundHandle = handle end
  end
  animate(0)
end

function NewYear.PlayShow()
  playShow(false)
end

-- Called only while in the world. A prior in-world sample also covers zoning
-- across midnight because the watcher pauses while the loading screen is up.
function NewYear.TakeMidnightCrossing()
  if midnightChecked then return false end
  local offset = Seasonal:SecondsFromNewYear(time())
  if offset < 0 then
    midnightEligible = true
    return false
  end
  midnightChecked = true
  return midnightEligible and offset <= midnightGrace
end

local function onTaxi()
  local riding = UnitOnTaxi and UnitOnTaxi("player")
  if not DW.secret(riding) then return riding == true end
end

local function update()
  local crossedMidnight = NewYear.TakeMidnightCrossing()
  local riding = onTaxi()
  local tookOff = riding and wasOnTaxi == false
  if riding ~= nil then wasOnTaxi = riding end
  if Seasonal:GetSeason() ~= "newYear" then
    if started then NewYear.StopShow() end
    return
  end
  if crossedMidnight then
    playShow(true)
  elseif tookOff and not midnightShowing then
    NewYear.PlayShow()
  end
  if started then animate(GetTime() - started) end
end

local taxiWatcher = CreateFrame("Frame")
taxiWatcher:RegisterEvent("PLAYER_ENTERING_WORLD")
taxiWatcher:RegisterEvent("PLAYER_LEAVING_WORLD")
taxiWatcher:RegisterEvent("PLAYER_LOGOUT")
taxiWatcher:SetScript("OnEvent", function(frame, event, _, isReloadingUi)
  local db = DW.db
  if event == "PLAYER_ENTERING_WORLD" then
    -- Only a UI reload may resume a pre-midnight observation from the old UI.
    if db and db.newYearReloadPending then
      if isReloadingUi then midnightEligible = true end
      db.newYearReloadPending = nil
    end
    wasOnTaxi = onTaxi()
    update()
    frame:SetScript("OnUpdate", update)
  else
    if event == "PLAYER_LOGOUT" and db then
      db.newYearReloadPending = midnightEligible and not midnightChecked
        and Seasonal:SecondsFromNewYear(time()) < 0 or nil
    end
    wasOnTaxi = nil
    frame:SetScript("OnUpdate", nil)
    NewYear.StopShow()
  end
end)
