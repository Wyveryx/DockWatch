-- Reports are captured and reviewed locally.
local ADDON, ns = ...
if ns.DISABLED then return end

local DW = ns.DW
local reportFrame


local function value(v)
  if DW.secret(v) or type(v)~="string" and type(v)~="number" then return "unavailable" end
  return tostring(v):gsub("|c%x%x%x%x%x%x%x%x",""):gsub("|r",""):gsub("[%c]"," ")
end

local function number(v, format)
  if DW.secret(v) or type(v)~="number" or v~=v or math.abs(v)>1e11 then return "unavailable" end
  return string.format(format or "%.0f",v)
end

local function read(fn,...)
  if type(fn)~="function" then return end
  local ok,a,b,c,d=pcall(fn,...)
  if ok then return a,b,c,d end
end

local function flag(v)
  if DW.secret(v) or type(v)~="boolean" then return "unavailable" end
  return v and "on" or "off"
end

local function option(v, allowed)
  if DW.secret(v) or type(v)~="string" then return "unavailable" end
  return allowed[v] and v or "unavailable"
end

local activity={window={},sharing={}}
local gameErrors, whisperWarnings, lastAction = {}, {}, nil
local recentTrace, traceStart = {}, 1
local ordinaryCounts, externalCalls, restrictedCount = {}, 0, 0
local rejectCounts, heldReports, heldOrder = {}, {}, {}
local comparableWindow, contextWindow = 1, 2

function DW:RecordSharingTrace(kind, detail, competing, whisper, category)
  local now = GetTime()
  local event = {at=now, label=kind, detail=detail, competing=competing, whisper=whisper, category=category}
  recentTrace[#recentTrace+1] = event
  while recentTrace[traceStart].at < now - contextWindow do traceStart = traceStart + 1 end
  if traceStart > 64 then
    local retained = {}
    for i = traceStart, #recentTrace do retained[#retained+1] = recentTrace[i] end
    recentTrace, traceStart = retained, 1
  end
  for i = #whisperWarnings, 1, -1 do
    local warning = whisperWarnings[i]
    if now - warning.at > contextWindow then break end
    warning.timeline[#warning.timeline+1] = event
  end
  return event
end

function DW:RecordExternalChannelCall(api, channel, target)
  local owner = "external caller"
  if debugstack then
    local ok, stack = pcall(debugstack, 2, 12, 0)
    if ok and not self.secret(stack) and type(stack) == "string" then
      for path in stack:gsub("\\", "/"):gmatch("(Interface/[^%c%[%]\"']-%.lua)") do
        if not path:find("/DockWatchPublicDiscovery.lua", 1, true) and not path:find("/DockWatchBugReport.lua", 1, true) then
          owner = path:sub(1,120)
          break
        end
      end
    end
  end
  externalCalls = externalCalls + 1
  self:RecordSharingTrace(api, owner .. " | " .. value(channel):sub(1,80)
    .. (not self.secret(target) and target ~= nil and " > " .. value(target):sub(1,30) or ""), nil, nil, "external")
end

function DW:RecordChatRestricted()
  restrictedCount = restrictedCount + 1
  self:RecordSharingTrace("CHAT_MSG_RESTRICTED")
end

function DW:BeginReportAction(label, whisper)
  lastAction = self:RecordSharingTrace(label, nil, true, whisper)
  lastAction.result = "pending"
  return lastAction
end

function DW:FinishReportAction(action, ok, result)
  action.result = not ok and "Lua error" or DW.secret(result) and "unavailable"
    or (result==nil or type(result)=="number" or type(result)=="boolean") and tostring(result) or "API call returned"
end

local function warningContext(now)
  local timeline, whispers, competitors = {}, 0, {}
  for i = traceStart, #recentTrace do
    local item = recentTrace[i]
    local age = now - item.at
    if age <= contextWindow then timeline[#timeline+1] = item end
    if age <= comparableWindow and item.competing then
      if item.whisper then whispers = whispers + 1
      else competitors[#competitors+1] = item.label end
    end
  end
  if whispers == 0 then return timeline, "no whisper attempt within 1 s" end
  if #competitors > 0 then return timeline, "ambiguous: " .. table.concat(competitors, ", ") end
  if whispers > 1 then return timeline, "ambiguous: multiple whisper attempts" end
  return timeline, nil
end

function DW:RecordScheduleDecision(reason, transport, route, observation, witness)
  if reason ~= "accepted" then
    local label = ("%s | %s | %s"):format(reason, value(transport), value(route):sub(1, 120))
    local count = rejectCounts[label]
    if not count then
      count = {total=0, repeats=0, distinct=0, corroborated=0, laterAccepted=0}
      rejectCounts[label] = count
    end
    count.total = count.total + 1
    if not observation then return end
    local held = heldReports[observation]
    if not held then
      if #heldOrder >= 512 then heldReports[table.remove(heldOrder, 1)] = nil end
      held = {witnesses={}, labels={}}
      heldReports[observation] = held
      heldOrder[#heldOrder+1] = observation
    end
    if held.labels[label] then count.repeats = count.repeats + 1
    else
      held.labels[label] = count
      count.distinct = count.distinct + 1
    end
    local key = self:WhisperTargetKey(witness)
    if key and not held.witnesses[key] then
      if next(held.witnesses) then count.corroborated = count.corroborated + 1 end
      held.witnesses[key] = true
    end
  else
    local held = heldReports[observation]
    if held and not held.accepted then
      held.accepted = true
      local key = self:WhisperTargetKey(witness)
      for _, count in pairs(held.labels) do
        count.laterAccepted = count.laterAccepted + 1
        if key and not held.witnesses[key] then count.corroborated = count.corroborated + 1 end
      end
    end
  end
end

local function rejectLines(lines)
  local labels = {}
  for label in pairs(rejectCounts) do labels[#labels+1] = label end
  if #labels == 0 then return end
  table.sort(labels)
  lines[#lines+1] = "Schedule rejections by reason | transport | route (corroboration tracks the last 512 held observations)"
  for _, label in ipairs(labels) do
    local count = rejectCounts[label]
    lines[#lines+1] = ("%s | %d packets | tracked observations %d | repeats %d | additional witnesses %d | later accepted %d"):format(
      label, count.total, count.distinct, count.repeats, count.corroborated, count.laterAccepted)
  end
end

function DW:RecordReportError(event, message, id)
  if event=="UI_ERROR_MESSAGE" and not self.secret(id) and id==543 then
    local now=GetTime()
    local timeline, reason=warningContext(now)
    local backedOff,interval
    if not reason then
      backedOff,interval=self:ApplyWhisperBackoff(now)
      reason=backedOff and "one uncontested whisper" or "whisper already attributed or unavailable"
    end
    local inside,kind=read(IsInInstance)
    whisperWarnings[#whisperWarnings+1]={at=now, event=event, id="543", message=value(message):sub(1,240),
      action=lastAction, inside=flag(inside), instanceType=value(kind), backedOff=backedOff, interval=interval,
      reason=reason, timeline=timeline, screenAt=self.sharingScreenAt, worldAt=self.channelWorldAt,
      loading=self.channelLoading}
    return
  end
  if self.secret(message) or type(message)~="string" or message=="" then return end
  local function matches(global)
    return not self.secret(global) and type(global) == "string" and message == global
  end
  local throttle = matches(ERR_GENERIC_THROTTLE) or matches(ERR_CHAT_THROTTLED)
  if event=="CHAT_MSG_SYSTEM" and not throttle and not matches(ERR_CHAT_RESTRICTED_TRIAL)
    and message~="You're doing that too fast." and message~="You are sending messages too fast." then return end
  local code = number(id)
  local errorName
  if event == "UI_ERROR_MESSAGE" and not self.secret(id) and type(id) == "number" then
    errorName = read(GetGameMessageInfo,id)
  end
  local known = not self.secret(errorName) and (errorName == "ERR_GENERIC_THROTTLE"
    or errorName == "ERR_CHAT_THROTTLED" or errorName == "ERR_CHAT_RESTRICTED_TRIAL")
  local detailed = event == "CHAT_MSG_SYSTEM" or known or throttle or matches(ERR_CHAT_RESTRICTED_TRIAL)
  if not detailed then
    ordinaryCounts[code] = (ordinaryCounts[code] or 0) + 1
    self:RecordSharingTrace("UI error " .. code, value(message):sub(1,80), nil, nil, "ordinary")
    return
  end
  gameErrors[#gameErrors+1]={at=GetTime(),event=event,id=code,message=value(message):sub(1,240),action=lastAction}
  if #gameErrors>24 then table.remove(gameErrors,1) end
end

function DW:RecordBetaEvent(category,label,detail)
  local entries=activity[category]
  if not entries then return end
  local now=GetTime()
  label,detail=value(label),detail and value(detail)
  local last=entries[#entries]
  if last and last.label==label and last.detail==detail and now-last.at<5 then
    last.count=last.count+1
    return
  end
  if #entries==12 then table.remove(entries,1) end
  entries[#entries+1]={at=now,label=label,detail=detail,count=1}
end

local function location()
  local zone,subzone=read(GetZoneText),read(GetSubZoneText)
  local map=C_Map and read(C_Map.GetBestMapForUnit,"player")
  local x,y,_,instance=read(UnitPosition,"player")
  zone=value(zone)
  if not DW.secret(subzone) and type(subzone)=="string" and subzone~="" then zone=zone.." / "..value(subzone) end
  return zone.." | map "..number(map).." | instance "..number(instance)
    .." | position "..number(x,"%.1f")..", "..number(y,"%.1f")
end

local latest,shown
function DW:RememberBetaWindow(count,rows,mode,now)
  local visible=count>0
  if visible~=shown then
    self:RecordBetaEvent("window",visible and "Countdown opened" or "Countdown hidden",visible and mode or nil)
    shown=visible
  end
  if not shown then return end
  local displayed,signature={},{mode}
  for _,row in ipairs(rows) do
    if not row.outsideWindowRange and not row.hideFromWindow then
      displayed[#displayed+1]=row
      signature[#signature+1]=table.concat({row.key or row.to or "",row.from or "",row.laneIndex or 0,row.windowReason or mode},"/")
    end
  end
  if #displayed==0 then mode="window positioning preview" end
  local key,at=table.concat(signature,";"),GetTime()
  if not latest or latest.key~=key then self:RecordBetaEvent("window","Display mode",mode) end
  local details={}
  for _,row in ipairs(displayed) do
    local r,from,lane=row.route,row.from,row.laneIndex
    local dock=type(r)=="table" and r.docks and r.docks[from]
    local summary=value(dock and self:DisplayName(r,from) or from or "unknown dock").." -> "..value(row.to or "unknown destination")
    local why=row.windowReason or mode
    if row.windowDistance then
      why=why..": "..number(row.windowDistance,"%.1f").." yd to dock"
        ..(row.windowOnly and "" or " (limit "..number(row.windowRadius).." yd)")
    end
    details[#details+1]="Shown: "..value(row.text)
    details[#details+1]=summary.." | "..why..(lane and " | track "..lane or "")
    if dock then
      local clock=lane and self:TramTrack(r,lane) or r
      local info=self:DepartureInfo(clock,from,now)
      local source="No confirmed observation"
      if info.source=="built_in" then source="built-in estimate"
      elseif info.source=="derived" and info.confirmedAt then source="Estimated from an observation at another stop"
      elseif info.source=="seen" and info.confirmedAt then
        source=info.ownConfirmed and "Using own observation" or "Using saved/shared observation"
        if info.approximate then source=source.." | approximate" end
      end
      if row.nextT then source=source.." | departs in "..number(row.nextT-now).." s" end
      if info.confirmedAt and (info.source=="seen" or info.source=="derived") then
        source=source.." | observation age "..number(now-info.confirmedAt).." s"
      end
      details[#details+1]=source
    end
  end
  latest={key=key,at=at,serverTime=now,mode=mode,location=location(),details=details}
end

local function settingsLines(lines, db)
  local minimap, mapList = db.minimap or {}, db.mapList or {}
  lines[#lines+1]="Settings snapshot"
  lines[#lines+1]="Sharing: "..flag(db.share).." | connection messages: "..flag(db.channelConnectionMessages)
    .." | channel observation mode: "..flag(DW.channelObservationOnly == true).." | debug chat: "..flag(db.debug)
  lines[#lines+1]="Countdown window: "..flag(db.showWindow).." | tram tracks: "..flag(db.showTrack)
    .." | faction: "..option(db.factionShow,{mine=true,Alliance=true,Horde=true,all=true})
    .." | hide learning: "..flag(db.hideLearning).." | familiar names: "..flag(db.familiarNames)
  lines[#lines+1]="Arrival timers: window "..flag(db.etaWindow).." | minimap "..flag(db.etaMinimap)
    .." | flight timers: "..flag(db.flightTimers)
    .." | flight display: "..option(db.flightDisplay,{window=true,bar=true,quartz=true})
  lines[#lines+1]="Alerts: "..flag(db.alert).." | lead time: "..number(db.alertSecs).." s"
    .." | sound: "..option(db.alertSound,{voices=true,custom=true,blizzard=true})
  lines[#lines+1]="Map: dock timers "..flag(db.dockPins).." | moving icons "..flag(db.pins)
    .." | routes "..flag(db.routeLines).." | timer box "..flag(mapList.show)
    .." | transport tooltips "..flag(db.showTooltip).." | simple tooltips "..flag(db.simpleTooltips)
  lines[#lines+1]="Minimap: icon "..flag(minimap.show).." | all routes away from stop "..flag(minimap.allRoutes == true)
    .." | limit routes to current map "..flag(minimap.thisMap ~= false)
    .." | dock timer mode "..option(minimap.countdownMode or (minimap.favoriteOnly and "tracked" or "all"),
      {all=true,tracked=true,none=true})
end

local errors={[1]="invalid prefix",[2]="invalid message",[3]="addon throttle",[4]="invalid chat type",
  [5]="not in group",[6]="target required",[7]="invalid channel",[8]="channel throttle",[9]="general error",
  [10]="not in guild",[11]="chat lockdown",[12]="target offline"}
local function shareLines(lines)
  local state,slot=DW:GetSharingStatus()
  local maxSlots=Constants and Constants.ChatFrameConstants and Constants.ChatFrameConstants.MaxChatChannels
  local count=C_ChatInfo and read(C_ChatInfo.GetNumActiveChannels)
  lines[#lines+1]="Discovery: "..value(state).." | slot "..number(slot).." | channels "..number(count).."/"..number(maxSlots)
  if DW.BetaBridgeStatus then
    local primary,backup,phase,primaryName,backupName,selected,cooldown=DW:BetaBridgeStatus()
    lines[#lines+1]="Primary: "..value(primary)..(primaryName and " ("..value(primaryName)..")" or "")
      .." | backup: "..value(backup)..(backupName and " ("..value(backupName)..")" or "").." | "..value(phase)
    lines[#lines+1]="Selected discovery channel: "..(selected and value(selected) or "unselected")
      .." | join cooldown: "..number(cooldown).." s"
  end
  if DW.PublicDiscoveryNames and DW.PublicRosterStatus then
    local channels = DW:PublicDiscoveryNames()
    if DW.PublicWeeklyChannelCounts then
      local used,listed,counted = DW:PublicWeeklyChannelCounts()
      lines[#lines+1]="DockWatch slots: "..number(used).."/2 active | weekly names in channel list: "..number(listed)
      lines[#lines+1]="  Counted channels: "..(#counted>0 and table.concat(counted,", ") or "none")
    end
    if #channels == 0 then
      lines[#lines+1]="Weekly sharing channels: waiting for server time and faction"
    end
    for _, channel in ipairs(channels) do
      local membership, slot, state, eligible, attempts, request = DW:PublicRosterStatus(channel)
      lines[#lines+1]=channel..": "..value(membership).." | slot "..number(slot).." | roster "..value(state)
        .." | eligible "..number(eligible).." | requests "..number(attempts).." | "..value(request)
      local cooldown=DW.PublicRosterCooldown and DW:PublicRosterCooldown(channel)
      if cooldown then lines[#lines]=lines[#lines].." | next request in "..cooldown.." s" end
      local joins, losses = DW:PublicChannelHistory(channel)
      for _, join in ipairs(joins) do
        local membership = join.unreadableAtTimeout and " | membership unavailable at timeout"
          or (join.unreadable and " | unreadable seen" or "")
        lines[#lines+1]=("  Join %.2f | %s | API %s | notice %s +%s | active +%s | roster +%s | %s%s"):format(
          join.at, join.trigger, value(join.result), join.notice or "-", number(join.noticeAt,"%.2f"),
          number(join.active,"%.2f"), number(join.roster,"%.2f"), join.outcome or "pending",
          membership..(join.worldChanged and " | world transition" or ""))
      end
      for _, loss in ipairs(losses) do lines[#lines+1]="  Loss "..loss end
      local snap = read(DW.ChannelSnapshot,DW,channel)
      if snap then
        local ruleset
        if not DW.secret(slot) and type(slot) == "number" and slot > 0 and C_ChatInfo then
          ruleset = read(C_ChatInfo.GetChannelRuleset, slot)
        end
        lines[#lines+1]="  List "..number(snap.listSlot).." disabled "..flag(snap.disabled)
          .." | display "..number(snap.displaySlot).." active "..flag(snap.active)
          .." | resolved "..number(snap.resolvedSlot).." | ruleset "..number(ruleset)
      end
      local selection = DW.PublicRosterSelection and DW:PublicRosterSelection(channel)
      if selection then lines[#lines+1]="  Roster selection: "..selection end
      local wait = DW.PublicJoinWait and DW:PublicJoinWait(channel)
      if wait then lines[#lines+1]="  Join status: "..wait end
    end
    local trace = DW.PublicRosterSelectionTrace and DW:PublicRosterSelectionTrace()
    if trace and #trace > 0 then
      lines[#lines+1]="Recent roster selections (last 4):"
      for i=math.max(1,#trace-3),#trace do lines[#lines+1]="  "..trace[i] end
    end
  elseif DW.BetaRosterStatus then
    local roster,members,status=DW:BetaRosterStatus()
    lines[#lines+1]="Roster: "..value(roster).." | eligible "..number(members)..(status and " | "..value(status) or "")
  end
  if DW.devChannelMoveStatus then
    lines[#lines+1]="Coordinated failover: "..value(DW.devChannelMoveStatus)
  end
  local watch=DW.devBackupWatch
  if watch then
    local function captured(at)
      return at and (number(DW.Now()-at).." s ago") or "not recorded"
    end
    lines[#lines+1]="Backup roster watch: "..(DW:ActiveDevBackupWatch() and "active" or "finished")
      .." | checked "..captured(watch.checkedAt).." | eligible peer seen "..captured(watch.seenAt)
    lines[#lines+1]="Backup whisper watch: request "..captured(watch.requestAt)
      .." | reply "..captured(watch.replyAt).." | schedule accepted "..captured(watch.acceptedAt)
  end
  if DW.PublicWeeklyLeaveReport then
    local leaves, limit = DW:PublicWeeklyLeaveReport()
    for _, leave in ipairs(leaves) do
      lines[#lines+1]="Weekly channel leave: "..value(leave.name).." | attempts "..#leave.attempts.."/"..limit
        .." | "..value(leave.result)
      if leave.nextAt and leave.nextAt > GetTime() then
        lines[#lines]=lines[#lines].." | next check in "..number(math.ceil(leave.nextAt-GetTime())).." s"
      end
      for i, attempt in ipairs(leave.attempts) do
        lines[#lines+1]="  #"..i.." by "..value(attempt.method).." | "..value(attempt.result)
          ..(attempt.notice and " | "..value(attempt.notice) or "")
          .." | "..number(GetTime()-attempt.at,"%.1f").." s ago"
      end
    end
  end
  if DW.ChannelOrderReport then
    local swaps, limit, refusals, stopped = DW:ChannelOrderReport()
    lines[#lines+1]="Channel reorder swaps this session: "..#swaps.."/"..limit.." | refusals: "..refusals
      ..(stopped and " | stopped: "..value(stopped) or "")
    for _, attempt in ipairs(swaps) do
      lines[#lines+1]="  "..value(attempt.channel).." | slot "..number(attempt.from).." -> "..number(attempt.to)
        .." | observed slot "..number(attempt.observed).." | "..value(attempt.result)
        .." | membership "..value(attempt.membership)
        .." | "..number(GetTime()-attempt.at,"%.1f").." s ago"
    end
  end
  lines[#lines+1]="Join attempts this session: "..number(DW.channelJoinCount or 0)
    .." | attempt pending: "..flag((DW.PublicJoinPending and DW:PublicJoinPending()) or DW.joinAttempt ~= nil)
  lines[#lines+1]="Join checks: readiness "..flag(read(DW.ChannelJoinSettled,DW,GetTime()))
    .." | at channel limit "..flag(read(DW.DevChannelAtCapacity,DW))
    .." | messaging lockdown "..flag(C_ChatInfo and read(C_ChatInfo.InChatMessagingLockdown))
  lines[#lines+1]="Known-peer fallback queries this session: "..number(DW.knownPeerQueries or 0)
  lines[#lines+1]="WoW outgoing addon restriction flag: "..flag(C_ChatInfo and read(C_ChatInfo.AreOutgoingAddonChatMessagesRestricted))
  local join=DW.channelJoinDiag
  if join and join.joinStarted then
    lines[#lines+1]="Last discovery join: "..value(join.result).." | "..number((join.finished or GetTime())-join.joinStarted).." s"
  end
  local inGuild, inGroup=read(IsInGuild),read(IsInGroup)
  lines[#lines+1]="Sharing counters this session | in guild: "..flag(inGuild)
  local s=DW.shareTransportSession or {}
  local distributions=s.byDistribution or {}
  local membership={GUILD=inGuild==true, PARTY=inGroup==true, RAID=inGroup==true}
  for _,dist in ipairs({"WHISPER","GUILD","PARTY","RAID","INSTANCE_CHAT","CHANNEL","OTHER"}) do
    local counts=distributions[dist] or {}
    local show=distributions[dist]~=nil or dist=="WHISPER"
    if membership[dist]~=nil then
      show=membership[dist]
      if not show then
        for _,count in pairs(counts) do
          if (tonumber(count) or 0)~=0 then show=true; break end
        end
      end
    end
    if show then
      lines[#lines+1]=(dist=="WHISPER" and "Whispers" or dist)..": queued requests "..(tonumber(counts.discoveryQuery) or 0)
        .." | API sent "..(tonumber(counts.sent) or 0).." | accepted "..(tonumber(counts.accepted) or 0)
        .." | rejected "..(tonumber(counts.rejected) or 0).." | duplicates "..(tonumber(counts.duplicate) or 0)
        .." | failed "..(tonumber(counts.failed) or 0)
        ..((tonumber(counts.peer) or 0)>0 and " | peer packets "..counts.peer or "")
    end
  end
  if DW.peerTest then
    local test=DW.peerTest
    lines[#lines+1]="Peer test in progress: packets "..number(test.packets)
      .." | accepted "..number(test.accepted).." | snapshots "..number(test.snapshots or 0)
  end
  if s.lastAcceptedPacketAt then
    lines[#lines+1]="Last packet accepted: "..number(GetTime()-s.lastAcceptedPacketAt).." s ago"
      .." | Departure in that packet: "..number(DW.Now()-s.lastAcceptedObservation).." s old"
  end
  if s.lastFailure then lines[#lines+1]="Last send failure: "..(errors[tonumber(s.lastFailure)] or "other API failure") end
end

local function activityLines(lines, category, heading)
  local recent=activity[category]
  if #recent==0 then return end
  lines[#lines+1]=""
  lines[#lines+1]=heading.." (newest first)"
  for i=#recent,math.max(1,#recent-5),-1 do
    local e=recent[i]
    lines[#lines+1]=number(GetTime()-e.at).." s ago | "..e.label..(e.detail and ": "..e.detail or "")
      ..(e.count>1 and " (x"..e.count..")" or "")
  end
end

function DW:BuildBetaReport()
  local version,build,_,interface=read(GetBuildInfo)
  local now=self.Now()
  local realm=value(read(GetRealmName))
  if realm=="" then realm="unavailable" end
  local lines={
    "DockWatch "..value(self.VERSION).." | "..ADDON.." | diagnostics 7",
    "WoW "..value(version).." ("..value(build)..") | Interface "..number(interface),
    "Realm: "..realm.." | server timestamp: "..number(now),
    "Current location: "..location(),
    "Last known restart timestamp: "..number(self.db.restartAt),
    "","What happened? (optional)","","Countdown snapshot",
  }
  if latest then
    lines[#lines+1]=(shown and "Countdown visible" or "Last visible countdown").." | "..latest.mode
      .." | captured "..number(GetTime()-latest.at).." s ago at "..number(latest.serverTime)
    lines[#lines+1]="Location at display: "..latest.location
    for _,item in ipairs(latest.details) do lines[#lines+1]=item end
  else
    lines[#lines+1]="No countdown displayed in this session."
  end
  local detected = self.lastPositionFlight
  if detected then
    lines[#lines+1]="Flight detected by position: "..value(detected.from).." to "..value(detected.to)
      .." | server timestamp: "..number(detected.at)
  end
  lines[#lines+1]=""
  lines[#lines+1]="Sharing snapshot"
  shareLines(lines)
  rejectLines(lines)
  lines[#lines+1]="Unreadable channel notices omitted: "..(self.omittedChannelNotices or 0)
  local interval,burst,attempts,relays=self:WhisperPacingSnapshot()
  local session=self.shareTransportSession
  local whispers=session and session.byDistribution.WHISPER or {}
  lines[#lines+1]=("Whisper pacing: interval %d s | burst allowance left %d | attempts in last 60 s %d (relay %d/15) | expired in queue %d")
    :format(interval,burst,attempts,relays,whispers.queueExpired or 0)
  local splitResult=self.SplitWhisperReport and self:SplitWhisperReport()
  if splitResult then lines[#lines+1]=splitResult end
  local backupResult=self.BackupDiscoveryReport and self:BackupDiscoveryReport()
  if backupResult then lines[#lines+1]=backupResult end
  local backupAccept=self.BackupScheduleAcceptanceReport and self:BackupScheduleAcceptanceReport()
  if backupAccept then lines[#lines+1]=backupAccept end
  lines[#lines+1]=""
  settingsLines(lines,self.db)
  activityLines(lines,"window","Countdown activity")
  activityLines(lines,"sharing","Sharing activity")
  local function errorLine(entry)
    local action=entry.action
    local context=action and math.abs(entry.at-action.at)<=2 and (" | last DockWatch action: %s | %.2f s earlier | API result: %s")
      :format(action.label,entry.at-action.at,action.result) or ""
    return ("%.3f s | %s%s | %s%s"):format(entry.at,entry.event,
      entry.id~="unavailable" and " "..entry.id or "",entry.message,context)
  end
  local ordinary = {}
  for id,count in pairs(ordinaryCounts) do ordinary[#ordinary+1] = id.."="..count end
  table.sort(ordinary)
  if #ordinary>0 then lines[#lines+1]="Other UI errors by ID: "..table.concat(ordinary,", ") end
  if restrictedCount>0 then lines[#lines+1]="CHAT_MSG_RESTRICTED count: "..restrictedCount end
  if #gameErrors>0 then
    lines[#lines+1]=""
    lines[#lines+1]="Recent sharing and throttle errors (client clock)"
    for _,entry in ipairs(gameErrors) do lines[#lines+1]=errorLine(entry) end
  end
  lines[#lines+1]=""
  lines[#lines+1]=("All error 543 warnings this session: %d (client clock, oldest first)"):format(#whisperWarnings)
  local shownExternal, externalCount = {}, 0
  for _,entry in ipairs(whisperWarnings) do
    lines[#lines+1]=errorLine(entry).." | in instance: "..entry.inside.." | instance type: "..entry.instanceType
      ..(entry.backedOff and (" | whisper backoff: %d s"):format(entry.interval) or " | whisper backoff: no")
      .." | "..entry.reason
    lines[#lines+1]=("  Load context | screen exit: %s s ago | entered world: %s s ago | loading: %s"):format(
      entry.screenAt and number(entry.at-entry.screenAt, "%.3f") or "unknown",
      entry.worldAt and number(entry.at-entry.worldAt, "%.3f") or "unknown", flag(entry.loading))
    local ordinaryShown, uiCount = 0, 0
    for _, item in ipairs(entry.timeline) do
      if item.label == "CHANNEL_UI_UPDATE" then uiCount = uiCount + 1
      elseif item.category ~= "ordinary" or ordinaryShown < 2 then
        if item.category == "ordinary" then ordinaryShown = ordinaryShown+1 end
        if item.category == "external" and not shownExternal[item] then
          shownExternal[item], externalCount = true, externalCount+1
        end
        lines[#lines+1]=("  %+0.3f s | %s%s%s"):format(item.at-entry.at, item.label,
          item.detail and " | "..item.detail or "", item.result and " | API result: "..item.result or "")
      end
    end
    if uiCount>0 then lines[#lines+1]="  CHANNEL_UI_UPDATE events within 2 s: "..uiCount end
  end
  if externalCalls>0 then lines[#lines+1]="Other channel calls outside 543 windows: "..(externalCalls-externalCount) end
  return table.concat(lines,"\n")
end


local function reportTemplate()
  return DW:BuildBetaReport()
end

local function createReportFrame()
  if reportFrame then return reportFrame end

  local frame = CreateFrame("Frame", "DockWatchBugReportFrame", UIParent, "BackdropTemplate")
  frame:SetSize(540, 480)
  frame:SetPoint("CENTER")
  frame:SetFrameStrata("FULLSCREEN")
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 32,
    insets = { left = 11, right = 12, top = 12, bottom = 11 },
  })
  frame:SetBackdropColor(0.04, 0.035, 0.025, 0.97)
  frame:SetScript("OnMouseDown", function(self, button)
    if button == "LeftButton" then self:StartMoving() end
  end)
  frame:SetScript("OnMouseUp", function(self, button)
    if button == "LeftButton" then self:StopMovingOrSizing() end
  end)

  local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", 24, -22)
  title:SetText("DockWatch Bug Report")

  local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", -8, -8)

  local privacy = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  privacy:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -10)
  privacy:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -26, -52)
  privacy:SetJustifyH("LEFT")
  privacy:SetText("Includes DockWatch settings, recent activity, and your in-game location. Review before copying. DockWatch sends nothing.")

  local box = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  box:SetPoint("TOPLEFT", frame, "TOPLEFT", 25, -105)
  box:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -49, 116)
  local edit = CreateFrame("EditBox", nil, box)
  edit:SetMultiLine(true)
  edit:SetAutoFocus(false)
  edit:SetFontObject(ChatFontNormal)
  edit:SetWidth(445)
  edit:SetHeight(300)
  edit:SetScript("OnEscapePressed", function() frame:Hide() end)
  edit:SetScript("OnTextChanged", function(self)
    self:SetHeight(math.max(300, self:GetNumLines() * 16 + 20))
    box:UpdateScrollChildRect()
  end)
  box:SetScrollChild(edit)

  local channel = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  channel:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 25, 90)
  channel:SetText("DockWatch Discord Bug Report channel:")

  local invite = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
  invite:SetSize(280, 24)
  invite:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 30, 61)
  invite:SetAutoFocus(false)
  invite:SetText("https://discord.gg/2zMBzU29JT")
  invite:SetCursorPosition(0)
  invite:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)

  local copyInvite = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  copyInvite:SetSize(120, 24)
  copyInvite:SetPoint("LEFT", invite, "RIGHT", 12, 0)
  copyInvite:SetText("Select invite")
  copyInvite:SetScript("OnClick", function() invite:SetFocus() invite:HighlightText() end)

  local hint = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  hint:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 25, 43)
  hint:SetText("Review your report before posting.")

  local selectAll = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  selectAll:SetSize(110, 24)
  selectAll:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 25, 15)
  selectAll:SetText("Select all")
  selectAll:SetScript("OnClick", function() edit:SetFocus() edit:HighlightText() end)
  local copyHelp=frame:CreateFontString(nil,"OVERLAY","GameFontHighlightSmall")
  copyHelp:SetPoint("LEFT",selectAll,"RIGHT",8,0)
  copyHelp:SetText("Press Ctrl+C to copy")

  local reset = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  reset:SetSize(110, 24)
  reset:SetPoint("RIGHT", frame, "RIGHT", -25, 0)
  reset:SetPoint("BOTTOM", selectAll, "BOTTOM", 0, 0)
  reset:SetText("Reset edits")
  reset:SetScript("OnClick", function() edit:SetText(frame.snapshot or reportTemplate()) edit:SetFocus() end)

  frame.edit = edit
  frame:Hide()
  reportFrame = frame
  return frame
end

local descriptionPopup, descriptionDraft

local function cleanDescription(text)
  if DW.secret(text) or type(text) ~= "string" then return end
  text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
  if #text <= 2000 then return text end
  local last = 2000
  local nextByte = text:byte(last+1)
  while nextByte and nextByte >= 128 and nextByte < 192 do
    last = last-1
    nextByte = text:byte(last+1)
  end
  return text:sub(1,last), true
end

local function showReport(snapshot, description)
  local frame = createReportFrame()
  description = cleanDescription(description) or ""
  frame.snapshot = snapshot:gsub("\nWhat happened%? %(optional%)\n\n", function()
    return "\nWhat happened? (optional)\n" .. description .. "\n\n"
  end, 1)
  descriptionDraft = nil
  frame.edit:SetText(frame.snapshot)
  frame:Show()
  frame:Raise()
  frame.edit:SetFocus()
  frame.edit:HighlightText()
end

local function createDescriptionPopup()
  if descriptionPopup then return descriptionPopup end
  local frame = CreateFrame("Frame", "DockWatchReportDescription", UIParent, "BackdropTemplate")
  frame:SetSize(420, 185)
  frame:SetPoint("CENTER")
  frame:SetFrameStrata("FULLSCREEN_DIALOG")
  frame:EnableMouse(true)
  frame:SetClampedToScreen(true)
  frame:SetBackdrop({bgFile="Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile="Interface\\Tooltips\\UI-Tooltip-Border", edgeSize=14, insets={left=4,right=4,top=4,bottom=4}})
  frame:SetBackdropColor(0.06,0.05,0.04,0.98)
  local title = frame:CreateFontString(nil,"OVERLAY","GameFontNormalLarge")
  title:SetPoint("TOPLEFT",16,-14)
  title:SetText(ns.L["What happened? (optional)"])
  local close = CreateFrame("Button",nil,frame,"UIPanelCloseButton")
  close:SetPoint("TOPRIGHT",-5,-5)

  local scroll = CreateFrame("ScrollFrame",nil,frame,"UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT",16,-42)
  scroll:SetPoint("BOTTOMRIGHT",-35,61)
  local edit = CreateFrame("EditBox",nil,scroll)
  edit:SetMultiLine(true)
  edit:SetAutoFocus(false)
  edit:SetFontObject(ChatFontNormal)
  edit:SetTextColor(1,1,1)
  edit:SetWidth(369)
  edit:SetHeight(58)
  scroll:SetScrollChild(edit)
  edit:SetPoint("TOPLEFT",scroll,"TOPLEFT",0,0)
  edit:EnableMouse(true)
  edit:SetTextInsets(3,3,3,3)

  -- Use the edit box's real insertion position, with a visible marker even
  -- when the client's native caret is missing or too thin at this UI scale.
  local caret = edit:CreateTexture(nil,"OVERLAY",nil,7)
  caret:SetColorTexture(1,1,1,1)
  caret:SetSize(2,14)
  caret:SetPoint("TOPLEFT",edit,"TOPLEFT",3,-3)
  caret:Hide()
  local elapsed, cursorTop, cursorHeight = 0, 3, 14
  local followCursor, caretActive = false, false
  local function positionCaret(self,x,y,height)
    cursorTop, cursorHeight = math.max(3,-y), math.max(1,height)
    caret:ClearAllPoints()
    caret:SetPoint("TOPLEFT",self,"TOPLEFT",math.max(3,x),-cursorTop)
    caret:SetHeight(cursorHeight)
    followCursor = true
  end
  edit:SetScript("OnCursorChanged",function(self,x,y,_,height)
    if DW.secret(x) or DW.secret(y) or DW.secret(height)
      or type(x)~="number" or type(y)~="number" or type(height)~="number" then return end
    positionCaret(self,x,y,height)
  end)
  local function showCaret()
    if caretActive then return end
    elapsed, followCursor, caretActive = 0, true, true
    caret:Show()
  end
  local function hideCaret()
    caretActive = false
    caret:Hide()
  end
  edit:SetScript("OnEditFocusGained",showCaret)
  edit:SetScript("OnEditFocusLost",hideCaret)
  local function updateCaret(_,dt)
    if not caretActive then return end
    if followCursor then
      local offset, viewport = scroll:GetVerticalScroll(), scroll:GetHeight()
      local nextOffset = math.min(offset,cursorTop)
      nextOffset = math.max(nextOffset,cursorTop+cursorHeight-viewport)
      nextOffset = math.min(nextOffset,scroll:GetVerticalScrollRange())
      if offset ~= nextOffset then scroll:SetVerticalScroll(nextOffset) end
      followCursor = false
    end
    elapsed = (elapsed + dt) % 1
    caret:SetShown(elapsed < 0.5)
  end
  frame:SetScript("OnShow",function(self)
    showCaret()
    self:SetScript("OnUpdate",updateCaret)
  end)
  local feedback = frame:CreateFontString(nil,"OVERLAY","GameFontHighlightSmall")
  feedback:SetPoint("TOPLEFT",scroll,"BOTTOMLEFT",0,-6)

  local dontAsk = CreateFrame("CheckButton",nil,frame,"UICheckButtonTemplate")
  dontAsk:SetPoint("BOTTOMLEFT",12,10)
  local label = frame:CreateFontString(nil,"OVERLAY","GameFontHighlight")
  label:SetPoint("LEFT",dontAsk,"RIGHT",1,0)
  label:SetText(ns.L["Don't ask again"])
  local continue = CreateFrame("Button",nil,frame,"UIPanelButtonTemplate")
  continue:SetSize(100,24)
  continue:SetPoint("BOTTOMRIGHT",-16,13)
  continue:SetText(ns.L["Continue"])
  local function finish(skipDescription)
    local snapshot = frame.reportSnapshot
    if not snapshot then return end
    local description = not skipDescription and (cleanDescription(read(edit.GetText,edit)) or descriptionDraft)
    if dontAsk:GetChecked() then DW.db.askReportDescription = false end
    frame:Hide()
    showReport(snapshot, description or "")
  end

  edit:SetScript("OnTextChanged",function(self)
    local raw = read(self.GetText,self)
    local text, clipped = cleanDescription(raw)
    if text == nil then return end
    descriptionDraft = text
    if text ~= raw then
      self:SetText(text)
      if clipped then feedback:SetText(ns.L["Description limited to 2,000 bytes."]) end
    else
      feedback:SetText("")
    end
    self:SetHeight(math.max(58,self:GetNumLines()*16+8))
    scroll:UpdateScrollChildRect()
    if text=="" then positionCaret(self,3,-3,14) end
  end)
  edit:SetScript("OnEnterPressed",function()
    if IsShiftKeyDown and IsShiftKeyDown() then edit:Insert("\n") else finish() end
  end)
  edit:SetScript("OnEscapePressed",function() finish(true) end)
  close:SetScript("OnClick",function() finish(true) end)
  frame:SetScript("OnHide",function(self)
    self:SetScript("OnUpdate",nil)
    hideCaret()
    frame.reportSnapshot = nil
    edit:ClearFocus()
  end)
  continue:SetScript("OnClick",function() finish() end)
  frame.edit, frame.dontAsk = edit, dontAsk
  descriptionPopup = frame
  frame:Hide()
  return frame
end

function DW:OpenBugReport(_, supplied)
  local description = cleanDescription(supplied)
  if descriptionPopup and descriptionPopup:IsShown() then descriptionPopup:Hide() end
  local snapshot = reportTemplate()
  if description or self.db.askReportDescription == false then
    showReport(snapshot, description)
    return
  end
  if reportFrame then reportFrame:Hide() end
  local frame = createDescriptionPopup()
  frame.reportSnapshot = snapshot
  frame.dontAsk:SetChecked(false)
  local draft = cleanDescription(descriptionDraft) or ""
  frame.edit:SetText(draft)
  frame:Show()
  frame:Raise()
  frame.edit:SetCursorPosition(#draft)
  frame.edit:SetFocus()
  if C_Timer and C_Timer.After then
    C_Timer.After(0,function()
      if frame:IsShown() and frame.reportSnapshot == snapshot and not frame.edit:HasFocus() then
        frame.edit:SetFocus()
      end
    end)
  end
end
