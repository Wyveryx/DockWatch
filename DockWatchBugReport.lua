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
local rejectCounts, heldReports, heldOrder = {}, {}, {}
local comparableWindow, contextWindow = 1, 2

function DW:RecordSharingTrace(kind, detail, competing, whisper)
  local now = GetTime()
  local event = {at=now, label=kind, detail=detail, competing=competing, whisper=whisper}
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
  if event=="CHAT_MSG_SYSTEM" and message~=ERR_GENERIC_THROTTLE and message~=ERR_CHAT_THROTTLED
    and message~="You're doing that too fast." and message~="You are sending messages too fast." then return end
  gameErrors[#gameErrors+1]={at=GetTime(),event=event,id=number(id),message=value(message):sub(1,240),action=lastAction}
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
      local source=info.approximate and "approximate" or "current"
      if info.source=="built_in" then source="built-in estimate"
      elseif info.ownConfirmed then source=source..", own observation"
      elseif info.confirmedAt then source=source..", saved/shared observation" end
      if info.source=="derived" then source=source.." | derived from another dock" end
      if row.nextT then source=source.." | departs in "..number(row.nextT-now).." s" end
      if info.confirmedAt then source=source.." | observation age "..number(now-info.confirmedAt).." s" end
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
      local result = DW:PublicJoinReport(channel)
      if result then lines[#lines+1]="  Last join: "..result end
      local snap = read(DW.ChannelSnapshot,DW,channel)
      if snap then
        lines[#lines+1]="  Channel API: list slot "..(snap.listName and number(snap.listSlot) or "missing")
          .." | disabled "..flag(snap.disabled)
          .." | display slot "..(snap.displayName and number(snap.displaySlot) or "missing")
          .." | display active "..flag(snap.active).." | resolved slot "..number(snap.resolvedSlot)
      end
      local selection = DW.PublicRosterSelection and DW:PublicRosterSelection(channel)
      if selection then lines[#lines+1]="  Roster selection: "..selection end
      local wait = DW.PublicJoinWait and DW:PublicJoinWait(channel)
      if wait then lines[#lines+1]="  Join status: "..wait end
    end
    local trace = DW.PublicRosterSelectionTrace and DW:PublicRosterSelectionTrace()
    if trace and #trace > 0 then
      lines[#lines+1]="Roster selections and reads this session (client clock, oldest first):"
      for _, call in ipairs(trace) do lines[#lines+1]="  "..call end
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
        .." | "..number(GetTime()-attempt.at,"%.1f").." s ago"
    end
  end
  lines[#lines+1]="Join attempts this session: "..number(DW.channelJoinCount or 0)
    .." | attempt pending: "..flag((DW.PublicJoinPending and DW:PublicJoinPending()) or DW.joinAttempt ~= nil)
  lines[#lines+1]="Join checks: readiness "..flag(read(DW.ChannelJoinSettled,DW,GetTime()))
    .." | at channel limit "..flag(read(DW.DevChannelAtCapacity,DW))
    .." | messaging lockdown "..flag(C_ChatInfo and read(C_ChatInfo.InChatMessagingLockdown))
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
  if tonumber(s.lastAcceptedObservation) then
    lines[#lines+1]="Last accepted observation age: "..number(DW.Now()-tonumber(s.lastAcceptedObservation)).." s"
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
    "DockWatch "..value(self.VERSION).." | "..ADDON.." | diagnostics 6",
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
    local context=action and (" | last DockWatch action: %s | %.2f s earlier | API result: %s")
      :format(action.label,entry.at-action.at,action.result) or " | no DockWatch action recorded"
    return ("%.3f s | %s%s | %s%s"):format(entry.at,entry.event,
      entry.id~="unavailable" and " "..entry.id or "",entry.message,context)
  end
  if #gameErrors>0 then
    lines[#lines+1]=""
    lines[#lines+1]="Recent game errors and throttle notices (client clock, oldest first)"
    for _,entry in ipairs(gameErrors) do lines[#lines+1]=errorLine(entry) end
  end
  lines[#lines+1]=""
  lines[#lines+1]=("All error 543 warnings this session: %d (client clock, oldest first)"):format(#whisperWarnings)
  for _,entry in ipairs(whisperWarnings) do
    lines[#lines+1]=errorLine(entry).." | in instance: "..entry.inside.." | instance type: "..entry.instanceType
      ..(entry.backedOff and (" | whisper backoff: %d s"):format(entry.interval) or " | whisper backoff: no")
      .." | "..entry.reason
    lines[#lines+1]=("  Load context | screen exit: %s s ago | entered world: %s s ago | loading: %s"):format(
      entry.screenAt and number(entry.at-entry.screenAt, "%.3f") or "unknown",
      entry.worldAt and number(entry.at-entry.worldAt, "%.3f") or "unknown", flag(entry.loading))
    for _, item in ipairs(entry.timeline) do
      lines[#lines+1]=("  %+0.3f s | %s%s%s"):format(item.at-entry.at, item.label,
        item.detail and " | "..item.detail or "", item.result and " | API result: "..item.result or "")
    end
  end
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

function DW:OpenBugReport()
  local frame=createReportFrame()
  frame.snapshot=reportTemplate()
  frame.edit:SetText(frame.snapshot)
  frame:Show()
  frame:Raise()
  frame.edit:SetFocus()
  frame.edit:HighlightText()
end
