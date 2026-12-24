local _, ns = ...
if ns.DISABLED then return end
local DW = ns.DW

-- Public discovery contract: Monday 00:00 UTC, counted from 1970-01-05.
-- Keep the prefix, epoch, minimum five decimal digits and final slot digit.
local EPOCH = 345600
local PERIOD = DW.IS_DEV and 600 or 604800
local prefix = DW.IS_DEV and "DockWatchDev" or "DockWatch"
local retiredChannels = {"DockWatchData", "DockWatchAlliance", "DockWatchHorde", "DWD1A", "DWD2A", "DWD1H", "DWD2H"}
local states, pending, leaving = {}, nil, nil
local confirmedAt, nextAfterLeave, rosterHeld
local JOIN_TIMEOUT, RETRY_DELAY, SECOND_DELAY = 30, 1800, 10
local LEGACY_LEAVE_LIMIT = 3
-- The initial leave stays immediate. These are the intervals to wait for
-- confirmation after the first, second and final request.
local weeklyLeaveWaits = {30, 120, 600}
local weeklyLeaveHistory = {}
local leaveConfirmed = {YOU_LEFT=true, NOT_MEMBER=true, NOT_IN_CHANNEL=true}
local temporaryWaits = {20, 40, 80}
local permanentRefusal = {BANNED=true, BANNED_NOTICE=true, WRONG_PASSWORD=true}
local quietRefusal = {NOT_ALLOWED_IN_CHANNEL=true, INVALID_NAME=true}
local quietDeparture = {YOU_LEFT=true, NOT_ALLOWED_IN_CHANNEL=true, INVALID_NAME=true, NOT_MEMBER=true, NOT_IN_CHANNEL=true}

function DW:PublicDiscoveryNames()
  local clock = GetServerTime and GetServerTime()
  local faction = UnitFactionGroup and UnitFactionGroup("player")
  if self.secret(clock) or type(clock) ~= "number" or not (clock >= EPOCH and clock < math.huge)
    or self.secret(faction) or (faction ~= "Alliance" and faction ~= "Horde") then return {} end
  local name = prefix .. faction:sub(1, 1) .. ("%05d"):format(math.floor((clock - EPOCH) / PERIOD))
  return {name .. "1", name .. "2"}
end

function DW:PublicDiscoveryPrimary()
  return self:PublicDiscoveryNames()[1]
end

local function characterKey(self)
  local character = UnitGUID and UnitGUID("player")
  if not self.secret(character) and type(character) == "string" then return character end
end

local function savedRefusals(self, create)
  local key = characterKey(self)
  if not key or not self.db then return end
  local db = self.db
  if type(db.discoveryRefusals) ~= "table" then
    if not create then return end
    db.discoveryRefusals = {}
  end
  if create and type(db.discoveryRefusals[key]) ~= "table" then db.discoveryRefusals[key] = {} end
  local entries = db.discoveryRefusals[key]
  if type(entries) == "table" then return entries end
end

function DW:ResetPublicJoinRefusals()
  local key = characterKey(self)
  if key and type(self.db.discoveryRefusals) == "table" then self.db.discoveryRefusals[key] = nil end
  self.db.discoveryRefusalPause = nil
end

local function currentRefusals(self, names)
  local db = self.db
  local entries = savedRefusals(self, type(db.discoveryRefusalPause) == "table")
  if not entries then return end
  if type(db.discoveryRefusalPause) == "table" then
    for _, name in ipairs(names) do
      if db.discoveryRefusalPause[name] and not entries[name] then entries[name] = {count=5, retryAt=0} end
    end
    db.discoveryRefusalPause = nil
  end
  for name in pairs(entries) do
    if name ~= names[1] and name ~= names[2] then entries[name] = nil end
  end
end

local function ownedChannels(self)
  local character = characterKey(self)
  if not character or not self.db then return end
  local db = self.db
  if type(db.discoveryOwned) ~= "table" then db.discoveryOwned = {} end
  if type(db.discoveryOwned[character]) ~= "table" then db.discoveryOwned[character] = {} end
  return db.discoveryOwned[character]
end

local function stateFor(name)
  if not states[name] then states[name] = {} end
  return states[name]
end

local function readinessWait(self, now)
  if (ChannelFrame and ChannelFrame.IsShown and ChannelFrame:IsShown())
    or (ChatUserList and ChatUserList.IsShown and ChatUserList:IsShown()) then
    return "waiting for the Channels window to close"
  end
  if self.channelRejoinPending then return "waiting for the manual rejoin to finish" end
  if self.rosterRequest and self.rosterRequest.active then return "waiting for a roster read to finish" end
  if not self:ChannelJoinSettled(now) then return "waiting for the game to allow channel changes" end
end

local function weeklyPrefix(name)
  if type(name) ~= "string" then return false end
  return name:lower():match("^(dockwatch)[ah]%d%d%d%d%d%d*[12]$")
    or name:lower():match("^(dockwatchdev)[ah]%d%d%d%d%d%d*[12]$")
end

local ownPrefix = prefix:lower()
local function isWeeklyChannel(name)
  return weeklyPrefix(name)==ownPrefix
end

local function weeklyChannels(self, list)
  local channels, seen = {}, {}
  local function include(name, inList)
    if self.secret(name) then return end
    local build = weeklyPrefix(name)
    if not build then return end
    local key = name:lower()
    if seen[key] then return end
    seen[key] = true
    channels[#channels+1] = {name=name, build=build, inList=inList}
  end
  for i = 2, #list, 3 do include(list[i],true) end
  if GetNumDisplayChannels and GetChannelDisplayInfo then
    local ok,total = pcall(GetNumDisplayChannels)
    if ok and not self.secret(total) and type(total)=="number" then
      for row = 1, math.min(total,100) do
        local good,name,header = pcall(GetChannelDisplayInfo,row)
        if good and not self.secret(header) and not header then include(name,false) end
      end
    end
  end
  return channels
end

local function weeklyChannelCounts(self, list)
  local counted, listed, total = {}, 0, 0
  for _, channel in ipairs(weeklyChannels(self,list)) do
    local active = self:ChannelMembership(channel.name)
    if active then total = total + 1 end
    if channel.build==ownPrefix then
      if channel.inList then listed = listed + 1 end
      if active then counted[#counted+1] = channel.name end
    end
  end
  table.sort(counted)
  return #counted,listed,counted,total
end

function DW:PublicWeeklyChannelCounts()
  return weeklyChannelCounts(self, self:ReadChannelList() or {})
end

local function freeSlot(self)
  local limit = Constants and Constants.ChatFrameConstants and Constants.ChatFrameConstants.MaxChatChannels
    or MAX_WOW_CHAT_CHANNELS or 10
  if not GetChannelList then return false, nil, limit end
  local list = self:ReadChannelList()
  if not list then return false, nil, limit end
  local active, _, _, count = weeklyChannelCounts(self,list)
  for i = 2, #list, 3 do
    local name = list[i]
    if self.secret(name) or (type(name)=="string" and not weeklyPrefix(name)) then count=count+1 end
  end
  return count < limit, count, limit, active
end

-- Only DockWatch-owned channels are carried through a rollover. Manual
-- memberships still count toward capacity and are never removed by it.
function DW:DiscoveryRosterNames(includeOwned)
  local names = self:PublicDiscoveryNames()
  local owned = ownedChannels(self)
  for name in pairs(owned or {}) do
    if isWeeklyChannel(name) and name ~= names[1] and name ~= names[2] and (includeOwned or self:ChannelMembership(name)) then
      names[#names+1] = name
    end
  end
  return names
end

local function noticeName(self, display, base)
  local value = base
  if self.secret(value) or type(value) ~= "string" or value == "" then value = display end
  if not self.secret(value) and type(value) == "string" then
    return (value:gsub("^%d+%.%s*", "")):lower()
  end
end

local function beginLeave(self, name, now, useSlot, knownListed)
  local active, slot, reason, listedDisabled = self:ChannelMembership(name)
  if active == nil or reason == "disabled" or (not active and listedDisabled) then return end
  if slot == 0 then
    if not knownListed then return end
    useSlot = false
  end
  local api = useSlot and LeaveChannelByLocalID or LeaveChannelByName
  if not api then return end
  local state = stateFor(knownListed and name:lower() or name)
  state.quietLeaveUntil = now + JOIN_TIMEOUT
  local ok, result = self:ChannelCall("leave " .. name, api, useSlot and slot or name)
  return true, ok, result
end

local function tryRetiredLeave(self, name, active, now, knownListed)
  local state = stateFor(knownListed and name:lower() or name)
  local attempts = state.leaveAttempts or 0
  if attempts >= LEGACY_LEAVE_LIMIT or now < (state.nextLeaveAt or now) then return end
  local useSlot = LeaveChannelByLocalID and (not LeaveChannelByName
    or attempts == 0 and not active or attempts > 0 and not state.usedSlot)
  if not beginLeave(self, name, now, useSlot, knownListed) then return end
  state.leaveAttempts, state.usedSlot = attempts + 1, useSlot
  state.nextLeaveAt = now + (attempts == 0 and 5 or JOIN_TIMEOUT)
  return true
end

local function retireLegacy(self, now, owned)
  local character = characterKey(self)
  if not character then return end
  local db = self.db
  if type(db.discoveryLegacyRetired) ~= "table" then db.discoveryLegacyRetired = {} end
  if type(db.discoveryRetiredChannels) ~= "table" then db.discoveryRetiredChannels = {} end
  if type(db.discoveryRetiredChannels[character]) ~= "table" then db.discoveryRetiredChannels[character] = {} end
  local retired = db.discoveryRetiredChannels[character]
  if db.discoveryLegacyRetired[character] then retired.DockWatchData = true end
  for _, name in ipairs(retiredChannels) do
    owned[name] = nil
    if not retired[name] then
      local active, slot = self:ChannelMembership(name)
      if active == false and slot == 0 then
        retired[name] = true
        if name == "DockWatchData" then
          db.discoveryLegacyRetired[character] = true
          if type(db.discoveryLegacyChecked) == "table" then db.discoveryLegacyChecked[character] = nil end
          if type(db.discoveryDeclinedLegacy) == "table" then db.discoveryDeclinedLegacy[character] = nil end
        end
      elseif active ~= nil and tryRetiredLeave(self, name, active, now) then
        return name
      end
    end
  end
  if not self.IS_DEV then
    local loaded = (C_AddOns and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
    local devLoaded = loaded and loaded("DockWatchDev")
    if loaded and not self.secret(devLoaded) and not devLoaded then
      local list = self:ReadChannelList() or {}
      for _, channel in ipairs(weeklyChannels(self,list)) do
        if channel.build=="dockwatchdev" then
          local active = self:ChannelMembership(channel.name)
          if tryRetiredLeave(self,channel.name,active,now,true) then return channel.name end
        end
      end
    end
  end
end

local function currentInstance()
  if not UnitPosition then return end
  local _,_,_,instance = UnitPosition("player")
  if not DW.secret(instance) and type(instance)=="number" then return instance end
end

local function joinOutcome(self, outcome, now)
  if not pending then return end
  local entry = pending.entry
  entry.outcome = outcome
  if outcome == "notice" or outcome == "poll" then
    entry.active = now - entry.at
  end
end

local function recordLoss(self, name, state, reason)
  if not state.activeSlot then return end
  local at = GetTime()
  local zone = type(GetZoneText) == "function" and GetZoneText()
  if self.secret(zone) or type(zone) ~= "string" then zone = "unavailable" end
  local instance
  if IsInInstance then
    local _, kind = IsInInstance()
    instance = kind
  end
  if self.secret(instance) or type(instance) ~= "string" then instance = "unavailable" end
  local swaps = self.ChannelOrderReport and self:ChannelOrderReport()
  local swap
  for i = #(swaps or {}), 1, -1 do
    if swaps[i].channel == name then swap = swaps[i]; break end
  end
  local load = self.channelLoading and "loading" or self.sharingScreenAt
    and ("load +%.1fs"):format(at-self.sharingScreenAt) or "load unknown"
  local swapText = swap and ("swap %d>%d %.1fs earlier"):format(swap.from, swap.to, at-swap.at) or "no swap"
  state.losses = state.losses or {}
  if #state.losses == 3 then table.remove(state.losses,1) end
  state.losses[#state.losses+1] = ("%.3f | %s (%s) | %s | last active slot %d | %s | %s"):format(
    at, zone, instance, load, state.activeSlot, swapText, reason or "membership lost, reason unavailable")
  state.activeSlot = nil
  if self.ForgetPublicRoster then self:ForgetPublicRoster(name, true) end
end

function DW:RecordPublicRosterReady(name, at)
  local state = states[name]
  for i = #(state and state.joins or {}), 1, -1 do
    local entry = state.joins[i]
    if entry.active then
      entry.roster = entry.roster or at-entry.at
      return
    end
    if entry.outcome then return end
  end
end

function DW:PublicChannelHistory(name)
  local state = states[name]
  return state and state.joins or {}, state and state.losses or {}
end

local function scheduleRetry(state, now, reason, name)
  state.temporary = math.min((state.temporary or 0) + 1, #temporaryWaits + 1)
  local wait = temporaryWaits[state.temporary] or RETRY_DELAY
  state.notice, state.retryAt = reason, now + wait
  if reason == "NOT_ALLOWED_IN_CHANNEL" then
    local entries = savedRefusals(DW, true)
    local previous = entries and entries[name]
    local count = math.min(5, (type(previous) == "table" and tonumber(previous.count) or 0) + 1)
    wait = temporaryWaits[count] or RETRY_DELAY
    state.retryAt = now + wait
    local serverNow = DW.Now()
    if DW.secret(serverNow) or type(serverNow) ~= "number" then
      serverNow = pending.serverAt and pending.serverAt + now - state.at
    end
    if entries then entries[name] = {count=count, retryAt=serverNow and serverNow + wait} end
  end
  return wait
end

local function confirm(self, name, now, slot, source)
  local state = stateFor(name)
  if slot and state.activeSlot ~= slot then
    if self.ForgetPublicRoster then self:ForgetPublicRoster(name) end
    state.activeSlot = slot
    if not self.channelReordering then self:ScheduleChannelHide() end
  end
  confirmedAt = confirmedAt or now
  state.temporary, state.retryAt, state.blocked, state.fullCount, state.fullLimit = nil, nil, nil, nil, nil
  local entries = savedRefusals(self)
  if entries then entries[name] = nil end
  if pending and pending.name == name then
    joinOutcome(self, source or "poll", now)
    state.notice = state.notice or "membership confirmed"
    pending = nil
    self.channelMutationAt = now
  end
end

local function settlePending(self, now)
  if not pending then return end
  local active,slot = self:ChannelMembership(pending.name)
  local instance = currentInstance()
  if pending.instance and instance and pending.instance ~= instance then pending.entry.worldChanged = true end
  if active == nil then pending.entry.unreadable = true end
  if active then
    confirm(self, pending.name, now, slot)
  elseif now >= pending.endsAt then
    pending.entry.unreadableAtTimeout = active == nil
    joinOutcome(self, "timeout", now)
    scheduleRetry(stateFor(pending.name), now, "confirmation timed out")
    pending = nil
  end
end

local function savedLeaves(self)
  if type(self.db.discoveryLeaving) ~= "table" then self.db.discoveryLeaving = {} end
  return self.db.discoveryLeaving, characterKey(self)
end

local function rememberLeave(saved, character, name)
  saved[character] = name
  leaving = {name=name, attempts={}}
  weeklyLeaveHistory[#weeklyLeaveHistory + 1] = leaving
  if #weeklyLeaveHistory > 4 then table.remove(weeklyLeaveHistory, 1) end
end

local function finishLeave(self, now, owned, result)
  local saved, character = savedLeaves(self)
  local name = leaving.name
  owned[name], saved[character] = nil, nil
  leaving.result, leaving.nextAt = result, nil
  leaving = nil
  nextAfterLeave = now + 2
  self.channelMutationAt = now
  if self.ForgetPublicRoster then self:ForgetPublicRoster(name) end
end

local function tryWeeklyLeave(self, now, slot)
  local job = leaving
  local n = #job.attempts + 1
  local useSlot = LeaveChannelByLocalID and (not LeaveChannelByName or n == 2)
  local attempt = {at=now, slot=slot, method=useSlot and "slot" or "name"}
  job.attempts[n], job.nextAt = attempt, now + weeklyLeaveWaits[n]
  job.result = n == #weeklyLeaveWaits and "final attempt sent; try again next login if still joined"
    or "awaiting leave confirmation"
  local called, ok, result = beginLeave(self, job.name, now, useSlot)
  attempt.result = not called and "leave API unavailable"
    or not ok and "Lua error"
    or not self.secret(result) and type(result) == "number" and "API returned " .. tostring(result)
    or "API call returned"
end

local function startLeave(self, name, now)
  if not (LeaveChannelByName or LeaveChannelByLocalID) then return end
  local active, slot = self:ChannelMembership(name)
  if not active then return end
  local saved, character = savedLeaves(self)
  rememberLeave(saved, character, name)
  tryWeeklyLeave(self, now, slot)
  return true
end

local function settleLeave(self, now, owned)
  local saved, character = savedLeaves(self)
  local savedName = saved[character]
  if not leaving and savedName then
    if isWeeklyChannel(savedName) and owned[savedName] then
      rememberLeave(saved, character, savedName)
    else
      saved[character] = nil
    end
  end
  if not leaving then return true end
  local active, slot = self:ChannelMembership(leaving.name)
  if active == nil then return false end
  if not active then
    finishLeave(self, now, owned, "left (no longer joined)")
    return true
  end
  if not leaving.nextAt or now >= leaving.nextAt then
    if #leaving.attempts >= #weeklyLeaveWaits then
      leaving.result, leaving.nextAt = "still joined; try again next login", nil
    elseif LeaveChannelByName or LeaveChannelByLocalID then
      tryWeeklyLeave(self, now, slot)
    else
      leaving.result = "leave API unavailable; try again next login"
    end
  end
  return not leaving
end

local function weeklyLeaveStatus(now)
  if not leaving then return end
  local result = leaving.result or "waiting for the previous channel to leave"
  if leaving.nextAt and now < leaving.nextAt then
    return result .. (" | next check in %d s"):format(math.ceil(leaving.nextAt - now))
  end
  return result
end

function DW:PublicWeeklyLeaveReport()
  return weeklyLeaveHistory, #weeklyLeaveWaits
end

function DW:PublicJoinPending()
  return pending ~= nil
end

function DW:PublicRosterMutationPending()
  -- Keep reading the working roster while a refused leave backs off.
  local attempt = leaving and leaving.attempts[#leaving.attempts]
  return pending ~= nil or (attempt and GetTime() - attempt.at < 10) or false
end

function DW:PreparePublicDiscovery()
  if self.InstallRosterSelectionTrace then self:InstallRosterSelectionTrace() end
  if not hooksecurefunc then return end
  for _, api in ipairs({"JoinPermanentChannel", "JoinTemporaryChannel"}) do
    if type(_G[api]) == "function" then
      hooksecurefunc(api, function(name)
        if pending and not self.channelActiveOperation and self:IsSharingChannelName(name, pending.name) then
          pending.externalJoin = true
          local owned = ownedChannels(self)
          if owned and not pending.wasOwned then owned[pending.name] = nil end
        end
      end)
    end
  end
  for _, api in ipairs({"JoinPermanentChannel", "JoinTemporaryChannel", "JoinChannelByName",
    "LeaveChannelByName", "LeaveChannelByLocalID"}) do
    if type(_G[api]) == "function" then
      pcall(hooksecurefunc, api, function(channel)
        if not self.channelActiveOperation and self.RecordExternalChannelCall then
          self:RecordExternalChannelCall(api, channel)
        end
      end)
    end
  end
  if C_ChatInfo and type(C_ChatInfo.SwapChatChannelsByChannelIndex) == "function" then
    pcall(hooksecurefunc, C_ChatInfo, "SwapChatChannelsByChannelIndex", function(from, to)
      if not self.channelActiveOperation and self.RecordExternalChannelCall then
        self:RecordExternalChannelCall("SwapChatChannelsByChannelIndex", from, to)
      end
    end)
  end
end

function DW:StopPublicDiscovery()
  local now = GetTime()
  if readinessWait(self, now) then return end
  local owned = ownedChannels(self)
  if not owned then return end
  settlePending(self, now)
  if not settleLeave(self, now, owned) or pending or retireLegacy(self, now, owned) then return end
  for name in pairs(owned) do
    if isWeeklyChannel(name) then
      local active = self:ChannelMembership(name)
      if active == false then owned[name] = nil end
      if active and startLeave(self, name, now) then return end
    end
  end
end

local function nextAttempt(self, name, now, force, willLeave, manual)
  local state = stateFor(name)
  local reason = readinessWait(self, now)
  if reason then return nil, reason end
  if state.blocked then return nil, state.blocked .. " (blocked for this session)" end
  local names = self:PublicDiscoveryNames()
  if names[1] then currentRefusals(self, names) end
  local entries = savedRefusals(self)
  local refusal = entries and entries[name]
  local paused = type(refusal) == "table" and (tonumber(refusal.count) or 0) >= 5
  if paused and not (force or manual) then return nil, "channel refused five joins; paused until login" end
  if leaving then return nil, weeklyLeaveStatus(now) end
  if pending then
    return nil, pending.name == name and "waiting for join confirmation" or "waiting for the other join to finish"
  end
  if not willLeave then
    local hasSlot, count, limit, active = freeSlot(self)
    if not hasSlot or (state.fullCount and count >= state.fullCount and limit <= state.fullLimit) then
      return nil, "waiting for a free WoW channel slot"
    end
    if active >= 2 then return nil, "waiting for a free DockWatch slot" end
  end
  local when = now
  if not (force or paused and manual) then
    when = math.max(now, state.retryAt or 0)
    local serverNow = self.Now()
    local retryAt = type(refusal) == "table" and tonumber(refusal.retryAt)
    if retryAt and not self.secret(serverNow) and type(serverNow) == "number" then
      when = math.max(when, now + retryAt - serverNow)
    end
  end
  if nextAfterLeave then when = math.max(when, nextAfterLeave) end
  if confirmedAt and not willLeave then when = math.max(when, confirmedAt + SECOND_DELAY) end
  if when > now then return nil, ("next attempt in %d s"):format(math.ceil(when - now)) end
  return true
end

function DW:PublicRejoinAllowed(name)
  if self.channelObservationOnly then return nil, "channel observation mode is on" end
  local now = GetTime()
  local reason = readinessWait(self, now)
  if reason then return nil, reason end
  settlePending(self, now)
  local active = self:ChannelMembership(name)
  if active == nil then return nil, "channel membership unavailable" end
  return nextAttempt(self, name, now, false, active, true)
end

local function startJoin(self, name, now, owned, trigger)
  local state = stateFor(name)
  local entry = {at=now, trigger=trigger or "periodic"}
  state.joins = state.joins or {}
  if #state.joins == 3 then table.remove(state.joins,1) end
  state.joins[#state.joins+1] = entry
  local serverAt = self.Now()
  if self.secret(serverAt) or type(serverAt) ~= "number" then serverAt = nil end
  pending = {name=name, endsAt=now + JOIN_TIMEOUT, wasOwned=owned[name],
    instance=currentInstance(), serverAt=serverAt, entry=entry}
  owned[name] = true -- Survive a reload while the client is still confirming.
  state.notice, state.at, state.retryAt = nil, now, nil
  state.fullCount, state.fullLimit = nil, nil
  if self.ForgetPublicRoster then self:ForgetPublicRoster(name) end
  self.channelJoinCount = (self.channelJoinCount or 0) + 1
  local ok, result = self:ChannelCall("JoinTemporaryChannel " .. name, JoinTemporaryChannel, name)
  state.result = ok and not self.secret(result) and type(result) == "number" and tostring(result)
    or (ok and "no numeric result" or "Lua error")
  entry.result = state.result
  if ok then return true, "requested " .. name .. "; waiting for confirmation" end
  joinOutcome(self, "Lua error", now)
  pending = nil
  local wait = scheduleRetry(state, now, "Lua error")
  return false, ("%s join failed; next automatic attempt in %d s"):format(name, wait)
end

local function staleMemberships(self, names, owned)
  local stale = {}
  for name in pairs(owned) do
    if isWeeklyChannel(name) and name ~= names[1] and name ~= names[2] then
      local active, _, reason = self:ChannelMembership(name)
      if active then stale[#stale+1] = name
      elseif reason=="absent" and (not pending or pending.name ~= name) then
        owned[name], states[name] = nil, nil
        if self.ForgetPublicRoster then self:ForgetPublicRoster(name) end
      end
    end
  end
  table.sort(stale)
  return stale
end

function DW:UpdatePublicDiscovery(force, target, trigger)
  rosterHeld = nil
  if not self.db or not self.db.share then self:StopPublicDiscovery(); return nil, "sharing is off" end
  if self.channelObservationOnly then return nil, "channel observation mode is on" end
  local now = GetTime()
  local reason = readinessWait(self, now)
  if reason then return nil, reason end
  settlePending(self, now)
  local owned = ownedChannels(self)
  if not owned then return nil, "waiting for character identity" end
  if not settleLeave(self, now, owned) then return nil, weeklyLeaveStatus(now) end
  if not pending then
    local retired = retireLegacy(self, now, owned)
    if retired then return nil, "leaving retired channel " .. retired end
  end
  local names = self:PublicDiscoveryNames()
  if not names[1] then return nil, "waiting for server time and faction" end
  currentRefusals(self, names)
  if target and target ~= names[1] and target ~= names[2] then return nil, "channel week changed; retry again" end
  if not JoinTemporaryChannel then return nil, "join API unavailable" end
  local stale = staleMemberships(self, names, owned)
  local active, unavailable = 0, false
  for _, name in ipairs(names) do
    local state = stateFor(name)
    local joined,slot = self:ChannelMembership(name)
    if joined then
      confirm(self, name, now, slot)
      active = active + 1
    elseif joined == false then
      recordLoss(self, name, state)
    else
      unavailable = true
    end
  end
  if unavailable then return nil, "channel membership unavailable" end
  if active == 0 then confirmedAt = nil end
  if pending then return nil, "waiting for the current join to finish" end

  -- A free second slot lets us establish a replacement without dropping a
  -- lone working roster. Otherwise free exactly one slot, keeping a survivor.
  local hasSlot, used
  if #stale>0 and active==0 then
    local available, _, _, slots = freeSlot(self)
    hasSlot,used=available,slots
  end
  if #stale > 0 and (active > 0 or not hasSlot or (used or 0) >= 2) then
    local readable = self.PublicRosterReadable
    local newReadable = readable and (self:PublicRosterReadable(names[1]) or self:PublicRosterReadable(names[2]))
    local old = stale[1]
    if #stale >= 2 and active == 0 then
      if not self:ChannelMembership(stale[2]) or (readable and self:PublicRosterReadable(old)
        and not self:PublicRosterReadable(stale[2])) then old = stale[2] end
    elseif not newReadable and self:ChannelMembership(old) then
      rosterHeld = old
      return nil, "keeping the previous roster until a replacement is readable"
    end
    if startLeave(self, old, now) then
      return nil, "waiting for the previous channel to leave"
    end
  end

  local skipped
  for _, name in ipairs(target and {target} or names) do
    if self:ChannelMembership(name) == false then
      local allowed, reason = nextAttempt(self, name, now, force, nil, target ~= nil)
      if allowed then return startJoin(self, name, now, owned, trigger or (force and "manual retry") or (target and "manual rejoin")) end
      skipped = skipped or name .. ": " .. reason
    end
  end
  return nil, skipped or "already joined"
end

function DW:SchedulePublicZoneRetry()
  local token = {}
  self.publicZoneRetry = token
  C_Timer.After(3.1,function()
    if self.publicZoneRetry==token and self.db and self.db.share then self.JoinChannel(nil, nil, "world entry") end
  end)
end

function DW:PublicJoinWait(name)
  if not self.db or not self.db.share or self:ChannelMembership(name) then return end
  if self.channelObservationOnly then return "channel observation mode is on" end
  if not JoinTemporaryChannel then return "join API unavailable" end
  local _, reason = nextAttempt(self, name, GetTime(), false)
  if rosterHeld and self:ChannelMembership(rosterHeld) and (not reason
    or reason == "waiting for a free WoW channel slot" or reason == "waiting for a free DockWatch slot") then
    return "keeping the previous roster until a replacement is readable"
  end
  return reason
end

function DW:QuietJoinNotice(_, _, notice, _, _, display, _, _, _, _, base, _, lineID)
  if self.secret(notice) or type(notice) ~= "string" then return false end
  if not quietRefusal[notice] and not quietDeparture[notice] then return false end
  local name = noticeName(self, display, base)
  if not name then return false end
  local now = GetTime()
  if pending and quietRefusal[notice] and name == pending.name:lower()
    and not pending.externalJoin and now < pending.endsAt then return true end
  for channel, state in pairs(states) do
    if channel:lower() == name then
      return (quietDeparture[notice] and state.quietLeaveUntil and now <= state.quietLeaveUntil)
        or (state.quietAt == now and state.quietNotice == notice
          and not self.secret(lineID) and state.quietLine == lineID) or false
    end
  end
  return false
end

function DW:PublicDiscoveryNotice(notice, display, base, slot, lineID)
  if self.secret(notice) or type(notice) ~= "string" then return end
  local key = noticeName(self, display, base)
  if leaving then
    local attempt = leaving.attempts[#leaving.attempts]
    local now = GetTime()
    local named = key and key ~= ""
    local bySlot = not named and attempt and attempt.method == "slot"
      and not self.secret(slot) and slot == attempt.slot and now - attempt.at <= JOIN_TIMEOUT
    if (named and key == leaving.name:lower()) or bySlot then
      if attempt and (quietDeparture[notice] or permanentRefusal[notice]) then
        attempt.notice = notice
      end
      if leaveConfirmed[notice] then
        local owned = ownedChannels(self)
        if owned then
          finishLeave(self, now, owned, "left (" .. notice .. ")")
          return
        end
      end
    end
  end
  if not key then return end
  -- A swap request hides the channel only after its new slot is verified.
  if notice == "YOU_JOINED" or (notice == "YOU_CHANGED" and not self.channelReordering) then
    for _, channel in ipairs(self:DiscoveryRosterNames()) do
      if channel:lower()==key then self:ScheduleChannelHide(); break end
    end
  end
  if notice == "YOU_LEFT" or notice == "YOU_KICKED" or notice == "BANNED_NOTICE" then
    for name, state in pairs(states) do
      if name:lower() == key then
        if state.quietLeaveUntil and GetTime() <= state.quietLeaveUntil then self.channelMutationAt = GetTime() end
        recordLoss(self, name, state, notice)
        break
      end
    end
  end
  if notice == "YOU_LEFT" then
    local owned = ownedChannels(self)
    for name in pairs(owned or {}) do
      if name:lower() == key and (not leaving or leaving.name ~= name) then
        owned[name] = nil
        if self.ForgetPublicRoster then self:ForgetPublicRoster(name) end
        break
      end
    end
  end
  if not pending or key ~= pending.name:lower() then
    -- A poll may confirm membership before WoW delivers the join notice.
    if notice == "YOU_JOINED" or notice == "YOU_CHANGED" then
      for name, state in pairs(states) do
        local entries = state.joins
        local entry = entries and entries[#entries]
        if name:lower() == key and state.activeSlot and entry and entry.outcome == "poll" and not entry.noticeAt then
          local elapsed = GetTime() - entry.at
          if elapsed <= JOIN_TIMEOUT then entry.noticeAt, entry.notice = elapsed, notice end
          break
        end
      end
    end
    return
  end
  local name, now = pending.name, GetTime()
  if notice == "NOT_ALLOWED_IN_CHANNEL" and (now > pending.endsAt or pending.externalJoin) then return end
  local state = stateFor(name)
  pending.entry.noticeAt = pending.entry.noticeAt or now-pending.entry.at
  pending.entry.notice = pending.entry.notice or notice
  if notice == "YOU_JOINED" or notice == "YOU_CHANGED" then
    state.notice = notice
    local active,slot = self:ChannelMembership(name)
    if active then confirm(self, name, now, slot, "notice") end
  elseif permanentRefusal[notice] or quietRefusal[notice] or notice == "TOO_MANY_CHANNELS" then
    if permanentRefusal[notice] then
      state.blocked = notice
    elseif notice == "TOO_MANY_CHANNELS" then
      local _, count, limit = freeSlot(self)
      state.fullCount, state.fullLimit = count, limit
    else
      if not pending.externalJoin and now < pending.endsAt and not self.secret(lineID) then
        state.quietAt, state.quietNotice, state.quietLine = now, notice, lineID
      end
      scheduleRetry(state, now, notice, name)
    end
    joinOutcome(self, "refusal", now)
    state.notice = notice
    if self.RecordBetaEvent then self:RecordBetaEvent("sharing", name .. " join refused", notice) end
    pending = nil
  end
end

function DW:PublicJoinReport(channel)
  local state = states[channel]
  if not state or not state.at then return end
  return ("API %s | %s | %.0f s ago"):format(state.result or "not returned",
    state.notice or "awaiting confirmation", GetTime() - state.at)
end

function DW:PublicDiscoveryStatus()
  for _, name in ipairs(self:DiscoveryRosterNames()) do
    local active, slot = self:ChannelMembership(name)
    if active then return "joined", slot end
  end
  if pending or leaving then return "joining" end
end
