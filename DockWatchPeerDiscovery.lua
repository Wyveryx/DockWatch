-- Channel membership is retained for roster discovery; broadcasts are disabled.
-- A bounded roster sample uses the 1.4.1-compatible whisper query/reply protocol.
local ADDON, ns = ...
if ns.DISABLED then return end
local DW = ns.DW
DW.DISCOVERY_REVISION = "roster-scheduler-4"
local timer, verified = nil, false
local rosterState, rosterCount = "not checked", 0
local requestsByChannel, samplesByChannel, statesByChannel = {}, {}, {}
local selectionTrace = {}
local traceInstalled
local lastSelected, lastSelectAt, selectingRequest
local firstRoster = 1
local rosterTurnUntil
local ROSTER_TURN_HOLD = 4
local ROSTER_READ_LIMIT = 10

local function number(v)
  return not DW.secret(v) and type(v) == "number" and v >= 0 and v < 100000
end

local function rosterTurnAvailable(now)
  local heldUntil = _G.VoidRosterTurnUntil
  return DW.secret(heldUntil) or type(heldUntil) ~= "number"
    or heldUntil == rosterTurnUntil or heldUntil <= now
end

local function selectRosterRow(action, row)
  DW:SampleRosterSelection("before DockWatch call")
  -- Other roster readers use this same GetTime-based deadline.
  rosterTurnUntil = GetTime() + ROSTER_TURN_HOLD
  _G.VoidRosterTurnUntil = rosterTurnUntil
  lastSelectAt = GetTime()
  DW.inDockWatchRosterSelection=true
  local ok=DW:ChannelCall("SetSelectedDisplayChannel " .. action .. " " .. row, SetSelectedDisplayChannel, row)
  DW.inDockWatchRosterSelection=nil
  return ok
end

local function findRosterRow(channel, slot)
  local ok, total = pcall(GetNumDisplayChannels)
  if not ok or not number(total) then return nil, nil, "roster unavailable" end
  for row = 1, math.min(total, 100) do
    local good, name, header, _, channelSlot, population, active = pcall(GetChannelDisplayInfo, row)
    if good and not DW.secret(header) and not header and not DW.secret(channelSlot)
      and channelSlot == slot and DW:IsSharingChannelName(name, channel) then
      if not DW.secret(active) and active == true then return row, population end
      return nil, nil, "display membership unavailable"
    end
  end
end

-- Read a bounded sample; a populated roster containing only ourselves is
-- still a completed roster response, even though it has no eligible peers.
function DW:ReadDiscoveryMembers(display,count,probe)
  local members,seen,cached={}, {}, 0
  if not number(count) or count<1 then return members,cached end
  count=math.floor(count)
  local ownGUID=UnitGUID and UnitGUID("player")
  local guids, own = {}, nil
  local start=math.random(1,count)
  for offset=0,math.min(count,200)-1 do
    local index=((start-1+offset)%count)+1
    local good,name,_,_,guid=pcall(C_ChatInfo.GetChannelRosterInfo,display,index)
    if not good or self.secret(name) then return nil, nil, "roster members unavailable" end
    if type(name)=="string" and name~="" then
      cached=cached+1
      if self.IS_DEV and not self.secret(guid) and type(guid)=="string" then
        guids[#guids+1]=guid
        if not self.secret(ownGUID) and guid==ownGUID then own=guid end
      end
      local ours=not self.secret(guid) and not self.secret(ownGUID) and ownGUID and guid==ownGUID
      if not ours and not seen[name] and self:CanQueryPeer(name) then
        members[#members+1],seen[name]=name,true
      end
    end
  end
  if self.IS_DEV and not self.PublicDiscoveryNames and not probe then
    self.devBridgeRoster=#guids==count and own and {guids=guids,own=own,seen=GetTime()} or nil
  end
  return members,cached
end

function DW:DevBridgeTurn()
  local r=self.devBridgeRoster
  if not r or #r.guids<2 or GetTime()-r.seen>15 then return end
  local round=math.floor(self.Now()/60)
  local function score(guid)
    local h=0
    for i=1,#guid do h=(h*33+guid:byte(i))%32749 end
    return (h*(round%1024+31)*104729)%2147483647
  end
  local ours,rank=score(r.own),1
  for _,guid in ipairs(r.guids) do
    local value=score(guid)
    if value<ours or value==ours and guid<r.own then
      rank=rank+1
      if rank>2 then return end
    end
  end
  return round,rank
end

-- Request the roster without opening a window.
function DW:ActiveDevBackupWatch()
  local watch=self.devBackupWatch
  if watch and self.Now()<watch.endsAt and self.BetaBridgeStatus
    and select(3,self:BetaBridgeStatus())=="using backup" then return watch end
end

function DW:StartDevBackupWatch()
  if not (self.db and self.db.share and self.channelReady and self.BetaBridgeStatus
    and select(3,self:BetaBridgeStatus())=="using backup" and self:ChannelMembership()) then return false end
  local now=self.Now()
  self.devBackupWatch={startedAt=now,endsAt=now+300,peers={}}
  return true
end

local function selectedRow()
  if not GetSelectedDisplayChannel then return nil,"unavailable" end
  local valid,current=pcall(GetSelectedDisplayChannel)
  if not valid or DW.secret(current) then return nil,"unavailable" end
  if current==nil then return 0,"none" end
  if type(current)=="number" then return current,tostring(current) end
  return nil,"unavailable"
end

local function trace(text)
  selectionTrace[#selectionTrace+1]=("%.3f s | %s"):format(GetTime(),text)
end

function DW:SampleRosterSelection(source)
  local _, observed=selectedRow()
  if observed~=lastSelected then
    trace(("selection observed %s -> %s | %s"):format(lastSelected or "unknown",observed,source))
    lastSelected=observed
  end
end

function DW:InstallRosterSelectionTrace()
  if traceInstalled or not hooksecurefunc or type(SetSelectedDisplayChannel) ~= "function" then return end
  hooksecurefunc("SetSelectedDisplayChannel", function(row)
    lastSelectAt = GetTime()
    local before=lastSelected or "unknown"
    local _, after=selectedRow()
    local safeRow = not self.secret(row) and type(row) == "number"
    local name, slot = "unavailable", "unavailable"
    if safeRow and row > 0 then
      local ok, value, _, _, liveSlot, _, active = pcall(GetChannelDisplayInfo, row)
      if ok and number(liveSlot) then slot = tostring(liveSlot) end
      if ok and not self.secret(active) then slot = slot .. " | active " .. tostring(active) end
      if ok and not self.secret(value) and type(value) == "string" then name = value:gsub("[%c]", " "):sub(1, 80) end
    end
    local caller = "unknown"
    if debugstack then
      local ok, stack = pcall(debugstack, 2, 10, 0)
      if ok and not self.secret(stack) and type(stack) == "string" then
        for line in stack:gsub("\\", "/"):gmatch("[^\r\n]+") do
          local file = line:match("(Interface/[^%c%[%]\"']-%.lua)")
          if file and not file:find("/DockWatchPeerDiscovery.lua", 1, true) then
            caller = file:sub(1, 160)
            break
          end
        end
      end
    end
    if self.RecordSharingTrace then
      self:RecordSharingTrace("channel select", ("%s | row %s | %s | slot %s | %s -> %s"):format(
        selectingRequest and "DockWatch request #" .. selectingRequest or caller,
        safeRow and tostring(row) or "unavailable", name, slot, before, after), not self.inDockWatchRosterSelection)
    end
    trace(("row %s | %s | %s | selected before %s%s | after %s"):format(
      safeRow and tostring(row) or "unavailable", name, caller, before,
      self.inDockWatchRosterSelection and "" or " (last observed)", after))
    lastSelected=after
  end)
  traceInstalled = true
  self:SampleRosterSelection("tracking started")
end

function DW:PublicRosterSelectionTrace()
  return selectionTrace
end

local REFRESH_INTERVAL = 150
local STAGGER = REFRESH_INTERVAL / 2
local SAMPLE_LIFETIME = REFRESH_INTERVAL * 2
local refreshAt, deferredAt, diagnosticFor = {}, {}, {}
local scheduler, lastRefresh, rosterNames, reconcileAt = nil, nil, {}, nil
local requestNumber = 0

local function markRefreshLost(channel)
  if lastRefresh and lastRefresh.channel == channel then
    lastRefresh.lost = true
  end
end

local function rosterTrace(kind, detail, operation)
  if DW.RecordSharingTrace then DW:RecordSharingTrace(kind, detail, operation) end
end

local function rosterHold(self, now)
  if self.channelObservationOnly then return "observation mode" end
  if self:SharingLoadHold(now) > 0 then return "loading screen hold" end
  if (ChannelFrame and ChannelFrame.IsShown and ChannelFrame:IsShown())
    or (ChatUserList and ChatUserList.IsShown and ChatUserList:IsShown()) then return "Channels UI visible" end
  if InCombatLockdown and InCombatLockdown() then return "combat" end
  if self.channelReordering or self.channelRejoinPending
    or (self.PublicRosterMutationPending and self:PublicRosterMutationPending())
    or (self.channelMutationAt and now - self.channelMutationAt < 10) then return "channel change settling" end
  if lastSelectAt and now - lastSelectAt < ROSTER_TURN_HOLD then return "recent channel select" end
  if not rosterTurnAvailable(now) then return "another addon's roster turn" end
end

local function recordDeferral(channel, reason, now)
  local deferred = deferredAt[channel]
  if reason then
    if not deferred then
      deferred = {at=now}
      deferredAt[channel] = deferred
    end
    if deferred.reason ~= reason then
      deferred.reason = reason
      rosterTrace("roster deferred", channel .. " | " .. reason)
    end
  elseif deferred then
    rosterTrace("roster deferral ended", ("%s | %.2f s | %s"):format(channel, now-deferred.at, deferred.reason))
    deferredAt[channel] = nil
  end
  local s = statesByChannel[channel] or {}
  statesByChannel[channel] = s
  s.deferred, s.deferredFor = reason, deferredAt[channel] and now-deferredAt[channel].at
end

local function confirmedRow(self, channel)
  local snap = self:ChannelSnapshot(channel)
  if snap.unknown or self.secret(snap.active) or self.secret(snap.disabled) or self.secret(snap.listSlot) then
    return nil, nil, nil, "membership unavailable"
  end
  if snap.active ~= true then return nil, nil, nil, "membership unconfirmed" end
  if not number(snap.displaySlot) or snap.displaySlot == 0
    or (snap.listSlot and snap.listSlot ~= snap.displaySlot) then
    return nil, nil, nil, "display identity unavailable"
  end
  local row, count, reason = findRosterRow(channel, snap.displaySlot)
  if not row then return nil, nil, nil, reason or "display row unavailable" end
  if self.secret(count) or (count ~= nil and not number(count)) then return nil, nil, nil, "roster population unavailable" end
  return row, snap.displaySlot, count
end

local function rosterStatus(channel, message, eligible)
  local state = statesByChannel[channel] or {}
  statesByChannel[channel] = state
  state.state, state.eligible = message, eligible or 0
end

local function saveSample(self, channel, slot, members)
  local sample = {members=members, at=self.Now(), slot=slot}
  samplesByChannel[channel] = sample
  if self.RecordPublicRosterReady then self:RecordPublicRosterReady(channel, GetTime()) end
  self.discoveryRosterCache = sample
  rosterStatus(channel, #members > 0 and "roster readable" or "no eligible cached members", #members)
end

local function finishRequest(request, status)
  request.active, request.status = false, status
  if request.diagnostic then print("DockWatch roster check:", status) end
  rosterTrace("roster request finished", ("#%d %s | %s"):format(request.id, request.channel, status))
end

local function issueSelect(self, request, row, slot, action, now)
  request.requestedRow, request.slot = row, slot
  request.selectedAt = now
  rosterTrace("roster select", ("#%d %s | %s | row %d | slot %d | confirmed"):format(
    request.id, action, request.channel, row, slot))
  selectingRequest = request.id
  local selected = selectRosterRow(action, row)
  selectingRequest = nil
  local _, observed = selectedRow()
  request.selectedAfter = observed
  if not selected then finishRequest(request, "request failed") end
end

local function sampleRow(self, channel, row, slot, count, trigger)
  if not row then return false end
  rosterTrace("roster read", ("%s | %s | row %d | slot %d | population %s"):format(
    channel, trigger, row, slot, number(count) and tostring(count) or "unavailable"))
  local members, cached, reason = self:ReadDiscoveryMembers(row, count)
  rosterTrace("roster read result", ("%s | %s"):format(channel, reason or tostring(cached) .. " visible members"))
  if reason then return nil, reason end
  if cached > 0 then
    saveSample(self, channel, slot, members)
    return true
  end
  return false
end

local function continueRequest(self, request, now, trigger)
  local channel = request.channel
  local hold = rosterHold(self, now)
  if hold then recordDeferral(channel, hold, now) end
  if now - request.started > ROSTER_READ_LIMIT then
    finishRequest(request, "timed out waiting for members")
    return
  end
  if hold then return end

  rosterTrace("roster lookup", ("#%d %s | %s"):format(request.id, channel, trigger), true)
  local row, slot, count, unavailable = confirmedRow(self, channel)
  if unavailable and unavailable ~= "membership unconfirmed" then
    recordDeferral(channel, unavailable, now)
    return
  end
  if not slot or slot ~= request.slot then
    if slot then refreshAt[channel] = nil end
    samplesByChannel[channel] = nil
    markRefreshLost(channel)
    finishRequest(request, "channel membership lost or slot changed")
    return
  end
  local current, observed = selectedRow()
  request.selectedFirstPoll = request.selectedFirstPoll or observed
  local readable, reason = sampleRow(self, channel, row, slot, count, ("request #%d / %s"):format(request.id, trigger))
  if reason then
    recordDeferral(channel, reason, now)
  else
    recordDeferral(channel, nil, now)
    if readable then
      finishRequest(request, "members received")
    elseif row and current ~= row and current ~= nil and request.reselections < 3 then
      request.reselections = request.reselections + 1
      issueSelect(self, request, row, slot, "retry", now)
    end
  end
end

-- The scheduler is the only caller that reads or selects a roster. Events
-- can wake an in-flight request but do not start another refresh.
function DW:RequestRosterReconciliation()
  reconcileAt = reconcileAt or GetTime() + 4
  if not scheduler and not self.rosterReconcileWake then
    self.rosterReconcileWake = true
    C_Timer.After(4, function()
      DW.rosterReconcileWake = nil
      DW:RunRosterScheduler("reconciliation")
    end)
  end
end

function DW:RunRosterScheduler(trigger)
  if not self.db or self.channelObservationOnly or not self.PublicDiscoveryNames then return end
  local now = GetTime()
  if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then
    self.rosterWasRestricted = true
  elseif self.rosterWasRestricted then
    self.rosterWasRestricted = nil
    reconcileAt = math.max(reconcileAt or 0, now + 4)
  end
  local request = self.rosterRequest
  if reconcileAt and now >= reconcileAt and self:SharingLoadHold(now) == 0
    and not (request and request.active) and self:ChannelJoinSettled(now) then
    reconcileAt = nil
    rosterTrace("roster reconciliation", "readable membership check queued after restriction")
    self.JoinChannel()
  end
  if not self.db.share then return end
  if request and request.active then
    continueRequest(self, request, now, trigger)
    return
  end
  if trigger ~= "scheduler" then return end

  local names = self:DiscoveryRosterNames(true)
  rosterNames = names
  local hold = rosterHold(self, now)
  for _, channel in ipairs(names) do
    local urgent = diagnosticFor[channel]
    if now >= (refreshAt[channel] or 0) then
      local reason = hold
      -- A lost roster should not delay the first sample of a surviving one.
      if not reason and not urgent and lastRefresh and lastRefresh.channel ~= channel
        and (not lastRefresh.lost or samplesByChannel[channel])
        and now - lastRefresh.at < STAGGER then reason = "staggered refresh" end
      if reason then recordDeferral(channel, reason, now)
      else
        rosterTrace("roster lookup", channel .. " | " .. (urgent and "diagnostic" or trigger), true)
        local row, slot, count, unavailable = confirmedRow(self, channel)
        if unavailable and unavailable ~= "membership unconfirmed" then
          refreshAt[channel] = now + 5
          recordDeferral(channel, unavailable, now)
        elseif not row then
          recordDeferral(channel, nil, now)
          refreshAt[channel] = now + REFRESH_INTERVAL
          diagnosticFor[channel], samplesByChannel[channel] = nil, nil
          rosterStatus(channel, "membership unconfirmed")
        else
          local previous = samplesByChannel[channel]
          if previous and previous.slot ~= slot then samplesByChannel[channel] = nil end
          local readable, reason
          if not urgent then readable, reason = sampleRow(self, channel, row, slot, count, trigger) end
          if reason then
            refreshAt[channel] = now + 5
            recordDeferral(channel, reason, now)
          else
            recordDeferral(channel, nil, now)
            lastRefresh = {channel=channel, at=now}
            refreshAt[channel], diagnosticFor[channel] = now + REFRESH_INTERVAL, nil
            if not readable and GetSelectedDisplayChannel and SetSelectedDisplayChannel then
              requestNumber = requestNumber + 1
              local previousRequest = requestsByChannel[channel]
              request = {id=requestNumber, active=true, started=now,
                channel=channel, status="waiting for members", diagnostic=urgent, reselections=0,
                attempts=(previousRequest and previousRequest.attempts or 0)+1}
              self.rosterRequest, requestsByChannel[channel] = request, request
              issueSelect(self, request, row, slot, "roster", now)
            end
            return
          end
        end
      end
    end
  end
end

-- This snapshot never consults live channel APIs, including on a cache miss.
function DW:DiscoveryRoster()
  local now = self.Now()
  local members, seen = {}, {}
  local start = firstRoster <= #rosterNames and firstRoster or 1
  for offset = 0, #rosterNames - 1 do
    local channel = rosterNames[(start + offset - 1) % #rosterNames + 1]
    local sample = samplesByChannel[channel]
    if sample and now - sample.at < SAMPLE_LIFETIME then
      for _, name in ipairs(sample.members) do
        local key = self:WhisperTargetKey(name) or name:lower()
        if not seen[key] and self:CanQueryPeer(name) then
          members[#members+1], seen[key] = name, true
        end
      end
    end
  end
  return members
end

function DW:TestDiscoveryRoster()
  if not (self.db and self.db.share) then print("DockWatch roster check: enable sharing first");return end
  local channel = self.PublicDiscoveryPrimary and self:PublicDiscoveryPrimary()
  if not channel then return end
  diagnosticFor[channel], refreshAt[channel] = true, nil
  print("DockWatch roster check: queued for the roster scheduler")
end

function DW:DiscoveryWhisperConfirmed()
  if self.db and self.db.share and timer then verified = true end
end

function DW:DevQueryCachedPeer()
  if not self.IS_DEV or not (self.db and self.db.share) or self.devCachedPeerTried
    or not self:ChannelJoinSettled(GetTime()) then return end
  local faction=UnitFactionGroup and UnitFactionGroup("player")
  if not faction then return end
  self.devCachedPeerTried=true
  local now,best,newest=self.Now(),nil,0
  for name,p in pairs(self.db.peers or {}) do
    local seen=type(p)=="table" and p.reachedAt
    if type(seen)=="number" and seen>newest and seen<=now and now-seen<=1800
      and p.fac==faction and self:CanQueryPeer(name) then best,newest=name,seen end
  end
  if best then
    self.devQueriedCachedPeer=best
    self:PeerDiscoveryTick({best})
  end
end

function DW:PeerDiscoveryTick(cached)
  rosterTrace("peer discovery tick", "query budget checked before snapshot")
  if self:SharingLoadHold(GetTime()) > 0 then return end
  if not cached and not self.PublicDiscoveryNames and self.BackupDiscoveryScanning
    and self:BackupDiscoveryScanning() then return end
  local db = self.db
  if not (db and db.share) then return end
  -- The general restriction flag does not establish whether a targeted whisper can be sent.
  if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown
    and C_ChatInfo.InChatMessagingLockdown() then return end
  local now = self.Now()
  db.discoveryAsked = type(db.discoveryAsked) == "table" and db.discoveryAsked or {}
  local asked = db.discoveryAsked
  -- Retain only recent contact cooldowns and never store the whole roster.
  local recent = {}
  for name, at in pairs(asked) do
    if type(at) ~= "number" or now - at > 86400 then asked[name] = nil
    else recent[#recent + 1] = { name = name, at = at } end
  end
  table.sort(recent, function(a, b) return a.at > b.at end)
  for i = 101, #recent do asked[recent[i].name] = nil end
  local budget = db.discoveryBudget
  if type(budget) ~= "table" or type(budget.since) ~= "number" or now - budget.since >= 600 then
    budget = { since = now, count = 0 }
    db.discoveryBudget = budget
  end
  if (tonumber(budget.count) or 0) >= 3 or now - (tonumber(db.discoveryLastQuery) or 0) < 20 then return end
  local members = cached or self:DiscoveryRoster()
  local fallback
  local lastFallback = tonumber(db.discoveryFallbackAt)
  if not cached and #members == 0 and not self.channelObservationOnly
    and (not lastFallback or lastFallback > now or now - lastFallback >= 600) then
    local recentTargets = {}
    for _, entry in ipairs(recent) do
      local key = self:WhisperTargetKey(entry.name)
      if key and now - entry.at <= 600 then recentTargets[key] = true end
    end
    fallback = self:KnownDiscoveryPeer(now, recentTargets)
    if fallback then members = {fallback} end
  end
  local watch=self:ActiveDevBackupWatch()
  if watch then
    watch.checkedAt=now
    if #members>0 then watch.seenAt=now end
  end
  for _, name in ipairs(members) do
    if (not asked[name] or now - asked[name] > 600) and self:RequestPeerSchedule(name, nil, fallback ~= nil) then
      if not asked[name] and #recent >= 100 then asked[recent[100].name] = nil end
      firstRoster = firstRoster == 1 and 2 or 1
      asked[name], db.discoveryLastQuery = now, now
      budget.count = (tonumber(budget.count) or 0) + 1
      if fallback then
        db.discoveryFallbackAt = now
        self.knownPeerQueries = (self.knownPeerQueries or 0) + 1
        if self.RecordBetaEvent then self:RecordBetaEvent("sharing", "Schedule request queued from known peer history", "WHISPER") end
      end
      if watch then self:RecordDevBackupWhisper("requestAt",name) end
      return name
    end
  end
end

function DW:PublicRosterReadable(channel)
  local sample = samplesByChannel[channel]
  return sample and self.Now() - sample.at < SAMPLE_LIFETIME
end

function DW:ForgetPublicRoster(channel, membershipLost)
  local request = requestsByChannel[channel]
  if request and request.active then finishRequest(request, "membership reset") end
  if membershipLost then markRefreshLost(channel) end
  if samplesByChannel[channel] == self.discoveryRosterCache then self.discoveryRosterCache = nil end
  requestsByChannel[channel], samplesByChannel[channel], statesByChannel[channel] = nil, nil, nil
  refreshAt[channel], deferredAt[channel], diagnosticFor[channel] = nil, nil, nil
end

function DW:StartPeerDiscovery()
  if timer or not (self.db and self.db.share) then return end
  verified = false
  self:InstallRosterSelectionTrace()
  scheduler = C_Timer.NewTicker(1, function() DW:RunRosterScheduler("scheduler") end)
  timer = C_Timer.NewTicker(self.IS_DEV and 5 or 20, function() DW:PeerDiscoveryTick() end)
  self:PeerDiscoveryTick()
end

function DW:StopPeerDiscovery()
  self.devBridgeRoster=nil
  if self.rosterRequest and self.rosterRequest.active then finishRequest(self.rosterRequest, "cancelled") end
  self.discoveryRosterCache,self.rosterRequest,lastRefresh=nil,nil,nil
  rosterNames = {}
  wipe(requestsByChannel)
  wipe(samplesByChannel)
  wipe(statesByChannel)
  wipe(refreshAt)
  wipe(deferredAt)
  wipe(diagnosticFor)
  if scheduler then scheduler:Cancel(); scheduler=nil end
  if timer then timer:Cancel(); timer=nil end
  verified = false
end

function DW:PublicRosterStatus(channel)
  local active, slot, membership = self:ChannelMembership(channel)
  local snapshot = statesByChannel[channel]
  local request = requestsByChannel[channel]
  local status = request and request.status or "not requested"
  if snapshot and snapshot.deferred then
    status = ("%s | deferred %.1f s: %s"):format(status, snapshot.deferredFor, snapshot.deferred)
  end
  return membership, slot, snapshot and snapshot.state or (active and "not checked" or "membership inactive"),
    active and snapshot and snapshot.eligible or 0, request and request.attempts or 0, status
end

function DW:PublicRosterCooldown(channel)
  local remaining = (refreshAt[channel] or 0) - GetTime()
  if remaining>0 then return math.ceil(remaining) end
end

function DW:PublicRosterSelection(channel)
  local request = requestsByChannel[channel]
  if not request or not request.requestedRow then return end
  return ("requested row %d | selected after request %s | selected at first poll %s"):format(
    request.requestedRow, request.selectedAfter or "unavailable", request.selectedFirstPoll or "pending")
end

function DW:BetaRosterStatus()
  return rosterState,rosterCount,self.rosterRequest and self.rosterRequest.status
end

function DW:PrintPeerDiscovery()
  if self.PublicDiscoveryNames then
    print("DockWatch discovery:", "peer whisper reply seen:", tostring(verified),
      "queries this window:", self.db.discoveryBudget and self.db.discoveryBudget.count or 0)
    for _, channel in ipairs(self:PublicDiscoveryNames()) do
      local membership, slot, state, eligible, attempts, request = self:PublicRosterStatus(channel)
      print(channel .. ":", membership, "slot:", slot, "roster:", state,
        "eligible:", eligible, "roster requests:", attempts, request)
    end
    return
  end
  print("DockWatch discovery:", "peer whisper reply seen:", tostring(verified),
    "roster:", rosterState, "eligible sampled members:", rosterCount,
    "queries this window:", self.db.discoveryBudget and self.db.discoveryBudget.count or 0,
    "revision:", self.DISCOVERY_REVISION, "roster requests:", self.rosterRequest and self.rosterRequest.attempts or 0,
    self.rosterRequest and self.rosterRequest.status or (rosterCount>0 and "not needed" or "not requested"))
end

-- Explicit, single-peer diagnostic; roster fallback contacts only one member.
function DW:ForcePeerTest(name)
  if not (self.db and self.db.share) then print("DockWatch peer test: enable sharing first") return end
  if self.peerTest and self.Now() - self.peerTest.at < 60 then
    print("DockWatch peer test: already running; wait for its result") return
  end
  name = (name or ""):match("^%s*(.-)%s*$")
  local function eligible(peer)
    local last = math.max((self.db.peerTestAsked or {})[peer] or 0, (self.db.discoveryAsked or {})[peer] or 0)
    return self:CanQueryPeer(peer) and (last == 0 or self.Now() - last >= 600)
  end
  if name == "" then
    local latest = -math.huge
    for peer, info in pairs(self.db.peers or {}) do
      if info.ver == "1.4.1" and (info.seen or 0) > latest and eligible(peer) then
        name, latest = peer, info.seen or 0
      end
    end
  end
  if name == "" then
    local candidates = {}
    for _, peer in ipairs(self:DiscoveryRoster()) do
      if eligible(peer) then candidates[#candidates + 1] = peer end
    end
    if #candidates > 0 then
      name = candidates[math.random(#candidates)]
      print("DockWatch peer test: selected one random channel member; their version is not yet confirmed")
    end
  end
  if name == "" then
    print("DockWatch peer test: no candidate available; roster:", rosterState, "eligible before cooldown:", rosterCount)
    print("DockWatch peer test: retry /dw peertest without reloading once the roster is readable; no request was sent") return
  end
  if not self:CanQueryPeer(name) then print("DockWatch peer test: that peer is unavailable or ineligible") return end
  self.db.peerTestAsked = self.db.peerTestAsked or {}
  local last = math.max(self.db.peerTestAsked[name] or 0, (self.db.discoveryAsked or {})[name] or 0)
  if last > 0 and self.Now() - last < 600 then
    print("DockWatch peer test: this peer was already tested within ten minutes; their reply cooldown may suppress another response") return
  end
  self.db.peerTestAsked = { [name] = self.Now() }
  self.db.discoveryAsked = self.db.discoveryAsked or {}
  self.db.discoveryAsked[name] = self.Now()
  local test = { name = name, at = self.Now(), packets = 0, accepted = 0 }
  self.peerTest = test
  self:RequestPeerSchedule(name, self.IS_DEV)
  print("DockWatch peer test: queued immediate request to", name, "known version:", self.db.peers and self.db.peers[name] and self.db.peers[name].ver or "unknown")
  C_Timer.After(60, function()
    if DW.peerTest ~= test then return end
    print("DockWatch peer test: finished; whisper packets:", test.packets, "accepted observations:", test.accepted,
      "reported version:", test.version or "not received", "timing snapshots:", test.snapshots or 0)
    if test.packets == 0 then print("DockWatch peer test: no reply; offline, cooldown, no shareable data or delivery failure remain possible") end
    DW.peerTest = nil
  end)
end

function DW:PeerTestPacket(sender, version, distribution, accepted)
  local test = self.peerTest
  if not test or distribution ~= "WHISPER" or self.Now() - test.at > 60 then return end
  local function normal(name) return (name or ""):gsub("%-.*$", ""):lower() end
  if normal(sender) ~= normal(test.name) then return end
  if accepted then test.accepted = test.accepted + 1
  else test.packets = test.packets + 1 end
  test.version = version or test.version
  print("DockWatch peer test:", accepted and "OBSERVATION ACCEPTED from" or "packet received from", sender,
    "reported version:", version or "unknown", "via WHISPER")
end

-- S is a diagnostic timing snapshot, not a D observation. Keep original
-- timestamps and never promote a shipped seed or old sample to confirmation.

function DW:SendTimingSnapshots(target)
  local peer = self.db.peers and self.db.peers[target]
  if not peer or peer.ver ~= self.VERSION then return end
  local function value(v)
    if type(v) ~= "number" or v ~= v or math.abs(v) > 100000000000 then return "" end
    return string.format("%.3f", v):gsub("%.?0+$", "")
  end
  for _, r in pairs(self.db.routes) do
    for _, from in ipairs({r.a, r.b}) do
      local to = self:Other(r, from)
      local a, b = r.docks[from], r.docks[to]
      if a and b then
        local lane = r.lane and r.lane[from] or {}
        local deps = r.deps[from] or {}
        local fields = { "S", self.VERSION }
        for _, v in ipairs({a.i,a.x,a.y,b.i,b.x,b.y}) do fields[#fields+1]=value(v) end
        local function add(v) fields[#fields+1]=value(v) end
        add(r.seed and r.seed[from]); add(r.period); add(r.dur[from])
        add(r.wait and r.wait[from]); add(r.anchor and r.anchor[from])
        add(lane.n); add(lane.t); add(deps[#deps]); add(r.resetAt); add(self.db.restartAt)
        self:QueueTimingSnapshot(table.concat(fields,";"), target)
      end
    end
  end
end

function DW:ReceiveTimingSnapshot(sender, fields)
  if fields[2] ~= self.VERSION or #fields ~= 18 then return end
  local values = {}
  for i=3,18 do
    if fields[i] ~= "" then
      local v=tonumber(fields[i])
      if not v or v~=v or math.abs(v)>100000000000 then return end
      values[i]=v
    end
  end
  for i=3,8 do if not values[i] then return end end
  for _,i in ipairs({3,6}) do if values[i]<0 or values[i]>=100000 then return end end
  for _,i in ipairs({4,5,7,8}) do if math.abs(values[i])>20000 then return end end
  if values[10] and (values[10]<=0 or values[10]>86400) then return end
  if values[14] and values[14]~=1 and values[14]~=2 then return end
  self.timingSnapshots = self.timingSnapshots or {}
  local key=sender .. ";" .. table.concat(fields,";",3,8)
  local count=0
  for _ in pairs(self.timingSnapshots) do count=count+1 end
  if count>=200 and not self.timingSnapshots[key] then return end
  self.timingSnapshots[key]={ sender=sender, version=fields[2], values=values, receivedAt=self.Now() }
  self:RecordShareTransport("timingSnapshot", "WHISPER")
  local test=self.peerTest
  if test and sender==test.name then
    test.snapshots=(test.snapshots or 0)+1
    print("DockWatch timing snapshot:", sender, "baseline:", values[9] or "none", "interval:", values[10] or "none",
      "journey:", values[11] or "none", "wait:", values[12] or "none", "track:", values[14] or "none",
      "track time:", values[15] or "none", "last observed:", values[16] or "none")
  end
end
