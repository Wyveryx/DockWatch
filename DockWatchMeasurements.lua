local _, ns = ...
if ns.DISABLED then return end
local DW = ns.DW

local ranges = { T = {30, 1200}, W = {5, 300}, L = {60, 1800} }
local lifetime = 86400
local votes = {}
local loopSamples = {}
local fitLaps, holdTolerance, peerTolerance = 3, 0.25, 0.05

local function roundLoop(value)
  return math.floor(value * 1000 + 0.5) / 1000
end

-- The final departure validates the fit and is excluded from its numerator.
function DW:FitMeasuredBoatLoop(started, fitted, held, laps, reference, validationLaps)
  validationLaps = validationLaps or 1
  if not (started and fitted and held and laps and reference)
      or laps < fitLaps or laps > 300 or laps ~= math.floor(laps)
      or validationLaps < 1 or validationLaps > 300 or validationLaps ~= math.floor(validationLaps)
      or not (started > 0 and fitted > started and held > fitted and held < math.huge) then return end
  local period = roundLoop((fitted - started) / laps)
  if period < 60 or period > 1800 or math.abs(period - reference) > 0.02 * reference
      or math.abs(held - fitted - validationLaps * period) > holdTolerance then return end
  return period
end

local function round(value)
  return math.floor(value * 10 + 0.5) / 10
end

local function riderKey(name)
  if type(name) ~= "string" or #name > 60 or name:find(";", 1, true) then return end
  local key = name:gsub("%-.*$", ""):gsub("%s+", ""):lower()
  if key ~= "" then return key end
end

local function token(entry, side, kind)
  if entry.circuitIndex then
    if kind == "L" then return "baradin-circuit:L" end
    if kind == "W" then return "baradin-circuit:W:" .. entry.places[side == "a" and 1 or 2] end
  end
  return entry.id .. ":" .. kind .. (kind == "L" and "" or ":" .. side)
end

local function keyFor(r, dock, kind)
  local entry, aIsA = DW:Builtin(r)
  if not entry then return end
  local side = ((dock == r.a) == aIsA) and "a" or "b"
  return token(entry, side, kind), entry, side
end

function DW:MeasurementValue(r, dock, kind)
  local key = keyFor(r, dock, kind)
  local records = self.db and self.db.boatMeasurements
  local metric = key and records and records[key]
  if metric and metric.own then return metric.own.value, "own", metric.own.ended end
  if kind == "L" and r.localPeriod then return r.localPeriod, "own", r.localPeriodAt end
  if kind == "L" and r.circuitPeriod then
    return r.circuitPeriod, "own", r.circuitPeriodAt
  end
  if metric and metric.peer and (kind ~= "L" or metric.peer.laps) then
    return metric.peer.value, "peer", metric.peer.ended
  end
end

local function metricFor(key)
  local db = DW.db
  db.boatMeasurements = db.boatMeasurements or {}
  local metric = db.boatMeasurements[key] or {}
  db.boatMeasurements[key] = metric
  return metric
end

local function valid(kind, value, started, ended, now)
  local range = ranges[kind]
  return range and value and started and ended and value >= range[1] and value <= range[2]
    and ended <= now + 30 and ended >= now - lifetime
    and math.abs(ended - started - value) <= 0.15
end

function DW:LearnMeasuredBoatLoop(r, dock, stamp, entry)
  local key, _, side = keyFor(r, dock, "L")
  -- A circuit shares its result, but every fit uses one physical endpoint.
  local sampleKey = entry.id .. ":" .. side
  local samples = loopSamples[sampleKey]
  local last = samples and samples[#samples]
  if last and stamp <= last + 5 then return end
  local reference = entry.base.loop
  local restart = self.db.restartAt
  if not last or math.abs(stamp - last - reference) > 0.02 * reference
      or (restart and last < restart and stamp >= restart) then
    samples = {}
    loopSamples[sampleKey] = samples
  end
  samples[#samples + 1] = stamp
  if #samples > fitLaps + 2 then table.remove(samples, 1) end
  if #samples < fitLaps + 2 then return end
  local started, fitted = samples[1], samples[fitLaps + 1]
  local period = self:FitMeasuredBoatLoop(started, fitted, stamp, fitLaps, reference)
  if not period then return end
  for i = 2, fitLaps do
    if math.abs(samples[i] - started - (i - 1) * period) > holdTolerance then return end
  end
  local metric = metricFor(key)
  if metric.own and stamp <= metric.own.ended + 1 then return end
  metric.own = {value=period, started=started, ended=stamp, fitted=fitted, laps=fitLaps}
  r.localPeriod, r.localPeriodAt = period, stamp
  r.circuitPeriod = nil
  r.phaseGuard = r.phaseGuard or {}
  r.phaseGuard[dock] = stamp
  self:RefreshMeasuredTiming(entry)
  loopSamples[sampleKey] = {stamp}
  local rider = self:OwnPeerName()
  if riderKey(rider) then
    self:SendBoatMeasurement(table.concat({"M", "2", entry.id, side, "L",
      ("%.3f"):format(period), ("%.3f"):format(started), ("%.3f"):format(fitted),
      ("%d"):format(fitLaps), ("%.3f"):format(stamp), "1", rider}, ";"))
  end
end

function DW:RecordBoatMeasurement(r, dock, kind, started, ended, checkpoint, loading, reload)
  local key, entry, side = keyFor(r, dock, kind)
  if not key or kind == "L" then return end
  started, ended = round(started), round(ended)
  local value = round(ended - started)
  if not valid(kind, value, started, ended, self.Now()) then return end
  local metric = metricFor(key)
  if metric.own and ended <= metric.own.ended + 1 then return end
  metric.own = {value=value, started=started, ended=ended,
                checkpoint=checkpoint, loading=loading, reload=reload}
  self:RefreshMeasuredTiming(entry)
  local rider = self:OwnPeerName()
  if riderKey(rider) then
    self:SendBoatMeasurement(table.concat({"M", "1", entry.id, side, kind,
      ("%.1f"):format(value), ("%.1f"):format(started), ("%.1f"):format(ended),
      checkpoint and "1" or "0", loading and "1" or "0", reload and "1" or "0", rider}, ";"))
  end
  return true
end

function DW:ReceiveBoatMeasurement(f, sender)
  if #f ~= 12 or not self.db.share then return end
  local witness = riderKey(f[12])
  if not witness or witness ~= riderKey(sender) then return end
  local side, kind = f[4], f[5]
  if side ~= "a" and side ~= "b" then return end
  local isLoop = kind == "L"
  if (isLoop and f[2] ~= "2") or (not isLoop and f[2] ~= "1") then return end
  local now = self.Now()
  local value, started, ended = tonumber(f[6]), tonumber(f[7]), tonumber(f[8])
  local laps, fitted, validationLaps
  if isLoop then
    fitted, laps, ended = ended, tonumber(f[9]), tonumber(f[10])
    validationLaps = tonumber(f[11])
    if not validationLaps then return end
  else
    for i = 9, 11 do if f[i] ~= "0" and f[i] ~= "1" then return end end
    if not valid(kind, value, started, ended, now) then return end
  end
  local entry
  for _, candidate in ipairs(self.BUILTIN_PATHS) do
    if candidate.id == f[3] then entry = candidate break end
  end
  if not entry or (kind == "T" and not entry.base[side == "a" and "ab" or "ba"]) then return end
  if isLoop then
    local period = self:FitMeasuredBoatLoop(started, fitted, ended, laps, entry.base.loop, validationLaps)
    local restart = self.db.restartAt
    if not period or not value or not (math.abs(period - value) <= 0.00051)
        or started < now - lifetime or ended > now + 30
        or (restart and started < restart) then return end
    value = period
  end
  local key = token(entry, side, kind)
  local metric = self.db.boatMeasurements and self.db.boatMeasurements[key]
  local peer = metric and metric.peer
  if isLoop and peer and not peer.laps then peer = nil end
  if (metric and metric.own) or (peer and ended <= peer.ended + 1) then return end
  if kind == "L" then
    for _, route in pairs(self.db.routes) do
      local known = self:Builtin(route)
      if (known == entry or (known and known.circuitIndex and entry.circuitIndex))
          and (route.localPeriod or route.circuitPeriod) then return end
    end
  end
  local cutoff = peer and peer.ended + 1 or 0
  local pending = votes[key] or {}
  votes[key] = pending
  local previous, oldest = pending[witness], nil
  if previous and ended <= previous.ended + 1 then return end
  local match, count = nil, 0
  for name, report in pairs(pending) do
    if now - report.ended > lifetime or report.ended <= cutoff then
      pending[name] = nil
    else
      count = count + 1
      if not oldest or report.ended < pending[oldest].ended then oldest = name end
      if name ~= witness and math.abs(report.started - started) > 2
          and math.abs(report.ended - ended) > 2
          and (not isLoop or report.ended + 2 < started or ended + 2 < report.started)
          and (not isLoop or not self.db.restartAt or report.started >= self.db.restartAt)
          and math.abs(report.value - value) <= (isLoop and peerTolerance or 1) + 0.000001
          and (not match or report.ended > match.ended) then
        match = report
      end
    end
  end
  if match then
    local average = (match.value + value) / 2
    metricFor(key).peer = {value=isLoop and roundLoop(average) or round(average),
                           ended=math.max(match.ended, ended), laps=laps}
    votes[key] = nil
    self:RefreshMeasuredTiming(entry)
    return true
  end
  if count >= 6 and not previous and oldest then pending[oldest] = nil end
  pending[witness] = {value=value, started=started, ended=ended}
end

-- The dock wait ends at the next verified departure.
-- The arriving trip and continuity at the dock identify the service.
function DW:MeasureBoatDeparture(rd, previous)
  if not previous or previous.dock ~= rd.fromId then return end
  local incoming = self.db.routes[previous.key]
  local entry = incoming and self:Builtin(incoming)
  if not entry then return end
  local wait = rd.start - previous.t
  if wait < 5 or wait > 300 then return end
  self:RecordBoatMeasurement(incoming, previous.dock, "W", previous.t, rd.start,
                             previous.checkpoint, previous.waitLoad, previous.reloaded)
end

function DW:FinishBoatMeasurements(r, from, rd, trip)
  local _, entry, side = keyFor(r, from, "T")
  if not entry then return end
  local matched = r.pathEvidence and r.pathEvidence[from]
  matched = matched ~= nil and math.abs(matched - rd.start) <= 5
  local loaded = rd.measurementLoad or rd.crossed
  local recorded = self:RecordBoatMeasurement(r, from, "T", rd.start, rd.start + trip, matched, loaded, false)
  if recorded and rd.boatArrivalAt and ns.DevTests and ns.DevTests.RecordCleanBoatTrip then
    ns.DevTests.RecordCleanBoatTrip(entry.id, side, round(trip))
  end
  return {checkpoint=matched}
end

-- This specific recorded crossing has an independently observed arrival.
-- Identify the old record by its timestamps as well as its duration.
function DW:RepairLateGromgolTrip()
  local all = self.db.boatMeasurements
  local metric = all and all["gromgol-tirisfal:T:a"]
  local own = metric and metric.own
  if not own or own.value ~= 127.8 or own.started ~= 1795618664.4
      or own.ended ~= 1795618792.2 then return end
  own.value, own.ended = 118.3, 1795618782.7
  for _, route in pairs(self.db.routes) do
    local entry, aIsA = self:Builtin(route)
    if entry and entry.id == "gromgol-tirisfal" then
      local from = aIsA and route.a or route.b
      local samples = route.trips and route.trips[from]
      if samples then
        for index = #samples, 1, -1 do
          if round(samples[index]) == 127.8 then
            samples[index] = 118.3
            break
          end
        end
      end
    end
  end
end

function DW:MeasuredScheduleValue(entry, side, kind)
  local all = self.db and self.db.boatMeasurements
  local metric = all and all[token(entry, side, kind)]
  local selected = metric and (metric.own or (kind ~= "L" or (metric.peer and metric.peer.laps)) and metric.peer)
  return selected and selected.value
end

function DW:MeasuredCircuitOffset(entry)
  local offset = 0
  for _, leg in ipairs(self.BARADIN_CIRCUIT) do
    if leg.id == entry.id then return offset end
    for _, other in ipairs(self.BUILTIN_PATHS) do
      if other.id == leg.id then
        local from, to = leg.direction:sub(1,1), leg.direction:sub(2,2)
        offset = offset + (self:MeasuredScheduleValue(other, from, "T") or other.base[leg.direction])
          + (self:MeasuredScheduleValue(other, to, "W") or other.base["w" .. to])
        break
      end
    end
  end
end

function DW:ClearBoatMeasurements(r)
  local entry = self:Builtin(r)
  if entry then
    loopSamples[entry.id .. ":a"], loopSamples[entry.id .. ":b"] = nil, nil
  end
  for _, dock in ipairs({r.a,r.b}) do
    for _, kind in ipairs({"T","W","L"}) do
      local key = keyFor(r, dock, kind)
      if key then
        votes[key] = nil
        if self.db.boatMeasurements then self.db.boatMeasurements[key] = nil end
      end
    end
  end
end
