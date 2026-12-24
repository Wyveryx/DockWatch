local ADDON, ns = ...
if ns.DISABLED then return end
local DW = ns.DW
local Seasonal = ns.Seasonal
local WinterVeil = {}
ns.WinterVeil = WinterVeil

local CLIP_SECONDS = 6.07
local DEFAULT_VOLUME = 0.15
local MEDIA = "Interface\\AddOns\\" .. ADDON .. "\\Seasonal\\"
local playFile = PlaySoundFile or (C_Sound and C_Sound.PlaySoundFile)
local stopSound = StopSound or (C_Sound and C_Sound.StopSound)
local inWorld, flightStartedAt, nextFlightClipAt, flightSound, sampleSound

function WinterVeil:GetVolume()
  local volume = tonumber(DW.db.winterVeilVolume)
  if not volume or volume ~= volume then volume = DEFAULT_VOLUME end
  return math.max(0, math.min(20, math.floor(volume * 20 + 0.5))) / 20
end

function WinterVeil:GetPlaybackSeconds()
  local seconds = DW.db.winterVeilPlaybackSeconds
  if seconds == 15 or seconds == 30 or seconds == 60 then return seconds end
  return 0
end

local function stopBells(sound)
  if sound and stopSound then pcall(stopSound, sound.handle) end
end

local function silenceFlight()
  stopBells(flightSound)
  flightSound, nextFlightClipAt = nil, nil
end

local function stopFlight()
  silenceFlight()
  flightStartedAt = nil
end

local function playBells(volume, now)
  -- Each file is mastered at its slider level so the game mixer is untouched.
  local file = MEDIA .. ("Bells-%02d.ogg"):format(math.floor(volume * 20 + 0.5))
  local ok, played, soundHandle = pcall(playFile, file, "SFX")
  if ok and not DW.secret(played) and played and not DW.secret(soundHandle) and soundHandle then
    return { handle = soundHandle, volume = volume, endsAt = now + CLIP_SECONDS }
  end
end

local function stopSample()
  stopBells(sampleSound)
  sampleSound = nil
end

local function applySoundVolume(sound, volume, now)
  if sound and sound.volume ~= volume and now < sound.endsAt then
    -- WoW cannot retune a sound file that is already playing.
    stopBells(sound)
    return playBells(volume, now)
  end
  return sound
end

function WinterVeil:PlaySample()
  if not (inWorld and DW.db and Seasonal:GetSeason() == "winterVeil" and playFile and stopSound) then return end
  local volume = self:GetVolume()
  stopSample()
  if volume > 0 then sampleSound = playBells(volume, GetTime()) end
end

function WinterVeil.Update()
  local self = WinterVeil
  local active = Seasonal:GetSeason() == "winterVeil"
  local now = GetTime()
  local volume = DW.db and self:GetVolume() or 0
  if not active or volume == 0 then
    stopSample()
  else
    sampleSound = applySoundVolume(sampleSound, volume, now)
  end
  local dead, riding
  if active and inWorld and DW.db then
    dead = UnitIsDeadOrGhost and UnitIsDeadOrGhost("player")
    if not DW.secret(dead) and not dead then
      riding = UnitOnTaxi and UnitOnTaxi("player")
    end
  end
  local flying = not DW.secret(riding) and riding == true
  ns.WinterVeilSnow.Update(flying, not DW.secret(dead) and dead == true)
  if not (flying and playFile and stopSound) then
    stopFlight()
    return
  end
  flightStartedAt = flightStartedAt or now
  local duration = self:GetPlaybackSeconds()
  if not DW.db.winterVeilBells or volume == 0 or (duration > 0 and now - flightStartedAt >= duration) then
    silenceFlight()
    return
  end
  if nextFlightClipAt and now < nextFlightClipAt then
    local adjusted = applySoundVolume(flightSound, volume, now)
    if adjusted and adjusted ~= flightSound then nextFlightClipAt = adjusted.endsAt end
    flightSound = adjusted
    return
  end
  stopBells(flightSound)
  flightSound = playBells(volume, now)
  nextFlightClipAt = now + CLIP_SECONDS
end

local events = CreateFrame("Frame")
local elapsed = 0
local function update(frame, delta)
  elapsed = elapsed + delta
  if elapsed < (flightSound and 0.05 or 0.20) then return end
  elapsed = 0
  WinterVeil.Update()
end

events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PLAYER_LEAVING_WORLD")
events:RegisterEvent("PLAYER_LOGOUT")
events:RegisterEvent("PLAYER_DEAD")
events:SetScript("OnEvent", function(frame, event)
  if event == "PLAYER_ENTERING_WORLD" then
    inWorld, elapsed = true, 0
    WinterVeil.Update()
    frame:SetScript("OnUpdate", update)
  elseif event == "PLAYER_DEAD" then
    ns.WinterVeilSnow.Update(false, true)
    stopFlight()
  else
    inWorld = nil
    frame:SetScript("OnUpdate", nil)
    ns.WinterVeilSnow.Update(false, true)
    ns.WinterVeilSnow.Reset()
    stopFlight()
    stopSample()
  end
end)
