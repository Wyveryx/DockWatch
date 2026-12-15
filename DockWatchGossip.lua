-- Bounded automatic propagation of accepted observations only.
local ADDON, ns = ...
if ns.DISABLED then return end
local DW = ns.DW
local jobs, ticker = {}, nil
local function normal(name) return (name or ""):gsub("%-.*$", ""):lower() end
local function parse(message)
  local f = { strsplit(";", message) }
  if f[1] ~= "D" or #f < 17 then return end
  local at = tonumber(f[8])
  if not at then return end
  -- Stable across sender versions, random echo tags and relay hops.
  return f, (table.concat(f, ";", 2, 8) .. (f[2]=="369" and ";" .. (f[13] or "") or "")), at
end
local function packet(f, origin, hop, evidence)
  local fields = {}
  for i=1,17 do fields[i]=f[i] or "" end
  fields[15]=DW.VERSION -- packet version identifies this sender, not the original rider
  fields[18],fields[19],fields[20],fields[21]="G1",origin,tostring(hop),evidence or f[21] or "F"
  if f[22]=="M" or f[22]=="S" or f[23]=="M" or f[23]=="S" then
    fields[22]=(f[22]=="M" or f[22]=="S") and f[22] or ""
    fields[23]=(f[23]=="M" or f[23]=="S") and f[23] or ""
  end
  local text=table.concat(fields,";")
  -- Preserve all schedule values; optional localized labels can be omitted.
  if #text+7>255 then fields[11],fields[12]="","";text=table.concat(fields,";") end
  if #text+7>255 then return end
  return text
end
function DW:PrepareGossipOrigin(message)
  local f=parse(message)
  local own=self:OwnPeerName()
  if not f or not own or #own>100 then return message end
  return packet(f,own,0) or message
end
function DW:RememberGossip(r,from,message,sender,own)
  local f,_,at=parse(message)
  if not f then return end
  local origin,hop=sender,0
  if f[18]=="G1" then origin,hop=f[19],tonumber(f[20]) end
  if own then origin,hop=self:OwnPeerName(),0 end
  if type(origin)~="string" or origin=="" or #origin>100 or not hop or hop<0 or hop>4 or hop%1~=0 then return end
  r.gossip=r.gossip or {};r.gossip[from]={at=at,origin=origin,hop=hop,evidence=f[21] or "F"}
end
function DW:PrepareGossipBroadcast(r,from,message,advanceHop)
  local f,_,at=parse(message)
  local g=r.gossip and r.gossip[from]
  if f and g and math.abs(g.at-at)<0.11 then
    if advanceHop then
      if g.hop>=4 then return end
      return packet(f,g.origin,g.hop+1,g.evidence)
    end
    return packet(f,g.origin,g.hop,g.evidence) or message
  end
  return message
end
function DW:StopGossip()
  jobs={}
  if ticker then ticker:Cancel();ticker=nil end
end
function DW:GossipTick()
  local db=self.db
  if not (db and db.share) then self:StopGossip();return end
  local now=self.Now()
  local budget=db.gossipBudget
  if type(budget)~="table" or type(budget.since)~="number" or now-budget.since>=60 then
    budget={since=now,count=0};db.gossipBudget=budget
  end
  local remaining=math.max(0,30-(tonumber(budget.count) or 0))
  if self.RecordSharingTrace then self:RecordSharingTrace("relay tick", ("%d pending"):format(#jobs)) end
  local roster
  for index=#jobs,1,-1 do
    local job=jobs[index]
    if now-job.created>=300 or now-job.at>86400 or job.count>=6 then table.remove(jobs,index)
    elseif remaining>0 then
      local candidates,seen={},{}
      local function add(name, reachable)
        local n=normal(name)
        if not seen[n] and not job.exclude[n] and self:CanQueryPeer(name) then
          seen[n]=true;candidates[#candidates+1]={name=name,roll=math.random() * (reachable and 0.7 or 1)}
        end
      end
      local active = {}
      for name, peer in pairs(db.peers or {}) do
        if now - (peer.seen or 0) < 600 then
          active[normal(name)] = { name = name, reachable = peer.reachedAt and now - peer.reachedAt < 600 }
        end
      end
      roster = roster or self:DiscoveryRoster()
      for _, name in ipairs(roster) do
        local peer = active[normal(name)]
        if peer then add(peer.name, peer.reachable) end
      end
      table.sort(candidates,function(a,b)
        if a.priority~=b.priority then return a.priority<b.priority end
        return a.roll<b.roll
      end)
      while #candidates>0 and job.count<6 and remaining>0 do
        local name=table.remove(candidates,1).name
        if self:QueueGossipPacket(job.message,name,job.own) then
          job.exclude[normal(name)]=true
          job.count=job.count+1;remaining=remaining-1;budget.count=budget.count+1
          self:RecordShareTransport("gossipForward","WHISPER")
          if db.debug then print("DockWatch relay: queued observation to", name, "origin:",job.origin,"hop:",job.hop) end
        end
      end
      if job.count>=6 then table.remove(jobs,index) end
    end
  end
  if #jobs==0 and ticker then ticker:Cancel();ticker=nil end
end
function DW:GossipObservation(message,sender,own)
  if not (self.db and self.db.share) then return end
  local f,key,at=parse(message)
  local now=self.Now()
  if not f or at>now+20 or now-at>86400 then return end
  local origin,hop=sender,0
  if f[18]=="G1" then
    origin,hop=f[19],tonumber(f[20])
    if type(origin)~="string" or origin=="" or #origin>100 or not hop or hop<0 or hop%1~=0 or hop>4 then return end
  end
  if own then origin=self:OwnPeerName();hop=0 end
  if not origin or normal(origin)==normal(self:OwnPeerName()) and not own then return end
  local db=self.db
  db.gossipSeen=type(db.gossipSeen)=="table" and db.gossipSeen or {}
  local seen=db.gossipSeen
  -- Prune and cap persisted duplicate history, including across /reload.
  local count,oldest,oldAt=0,nil,math.huge
  for k,t in pairs(seen) do
    if type(t)~="number" or now-t>86400 then seen[k]=nil
    else count=count+1;if t<oldAt then oldest,oldAt=k,t end end
  end
  if seen[key] then self:RecordShareTransport("gossipDuplicate","WHISPER");return end
  if count>=500 then self:RecordShareTransport("gossipLimited","WHISPER");return end
  seen[key]=now
  if hop>=4 then self:RecordShareTransport("gossipHopStop","WHISPER");return end
  if #jobs>=64 then self:RecordShareTransport("gossipLimited","WHISPER");return end
  local text=packet(f,origin,hop+1)
  if not text then self:RecordShareTransport("gossipLimited","WHISPER");return end
  local exclude={[normal(origin)]=true,[normal(sender)]=true,[normal(self:OwnPeerName())]=true}
  local index=#jobs+1
  if not own then
    while index>1 and jobs[index-1].own do index=index-1 end
  end
  table.insert(jobs,index,{message=text,at=at,created=now,exclude=exclude,count=0,origin=origin,hop=hop+1,own=own})
  if not ticker then ticker=C_Timer.NewTicker(10,function() DW:GossipTick() end) end
  self:GossipTick()
end
function DW:PrintGossip()
  print("DockWatch relay:","forwarded total:", self:ShareTransportStats().gossipForward or 0, "pending observations:",#jobs,"queued this minute:",self.db.gossipBudget and self.db.gossipBudget.count or 0,
    "limits: 6 recipients/observation, 30 forwards/minute, 4 hops")
end
