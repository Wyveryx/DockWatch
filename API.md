# DockWatch API v1

DockWatch exposes a read-only global named `DockWatchAPI`. It is intended for
display addons, data-broker integrations and other addons that want schedule
information without reading DockWatch's saved settings or internal tables.

The API is available as soon as DockWatch's files load. Call `IsReady()` before
requesting data, or register for `READY`. Returned tables are fresh snapshots;
changing them never changes DockWatch.

```lua
local API = DockWatchAPI
if API and API.IsReady() then
  local routes = API.GetRoutes()
end
```

## Errors and time values

Functions that cannot complete return `nil, code`. Codes in v1 are:

- `not_ready` — DockWatch has not finished logging in.
- `bad_argument` — an argument has the wrong type or allowed range.
- `unknown_id` — a well-formed ID is not known.

An empty successful search returns `{}`. A successful query can contain nil
fields when DockWatch has not learned that value yet.

Absolute times such as `departsAt`, `arrivesAt` and `confirmedAt` use the same
clock as `DockWatchAPI.Now()`. Relative values such as `departsIn` and
`arrivesIn` are seconds.

## Identity

Built-in route, endpoint and direction IDs are stable API identities. Names are
localized display text and must not be used as identity. Learned routes can
also be returned, but their generated IDs are not a cross-version promise.

- A route joins two endpoints and contains two directions.
- An endpoint is one route's dock at one place.
- A direction travels from one endpoint to the other.
- A place is a language-neutral location key used to find related endpoints.

The `stable` field is true for built-in routes and their endpoints.

## Capability and lifecycle

### `GetAPIVersion()`

Returns `1`.

### `IsReady()`

Returns whether schedule queries are ready.

### `Now()`

Returns DockWatch's current timestamp.

### `HasFeature(name)`

Returns true for these v1 feature names: `routes`, `departures`, `arrivals`,
`currentRide`, `currentFlight`, `playerContext`, and `callbacks`.

## Route queries

### `GetRoutes()`

Returns every route snapshot.

### `GetRoute(routeId)`

Returns one route snapshot.

### `GetDocks(place)`

Returns endpoint snapshots. Omit `place` for all endpoints, or supply a
language-neutral place key to filter them.

### `GetDirection(directionId)`

Returns one direction snapshot.

### `GetRouteBetween(a, b)`

Returns matching direction snapshots from `a` to `b`. Each argument may be an
endpoint ID or a place key.

## Schedule queries

### `GetNextDeparture(directionId)`

Returns the next departure snapshot for a direction.

### `GetDepartures(directionId, count)`

Returns up to `count` departure snapshots. `count` defaults to 3 and must be an
integer from 1 through 10.

### `GetNextArrival(endpointId)`

Returns the next arrival snapshot at an endpoint.

Schedule snapshots can include:

- `state`, `reason`, and `source` — schedule availability and provenance.
- `approximate` — true for fallback schedules or observations more than 48 hours old.
- `ownConfirmed` and `confirmedAt` — confirmation information.
- `lane` and `laneName` — the tram track or other lane, when applicable.
- `underway` — true when the arriving vehicle is already in transit.

## Player queries

### `GetCurrentRide()`

Returns the current ride snapshot, or nil when the player is not aboard a
recognized route. It includes route/direction IDs, endpoint IDs and arrival
time when known.

### `GetCurrentFlight()`

Returns the current flight snapshot, or nil when flight timers are disabled or
the player is not on a tracked taxi flight. It can include:

- `fromNodeId` and `toNodeId` — Blizzard taxi-node IDs.
- `fromName` and `toName` — localized display names.
- `duration` and `elapsed` — total and elapsed seconds.
- `arrivesAt` and `arrivesIn` — an absolute `Now()` timestamp and relative
  seconds remaining.
- `approximate` — currently true because flight times are estimates.
- `speedMultiplier` — the live taxi-speed multiplier when known.

### `GetPlayerContext()`

Returns:

- `atEndpoints` — endpoint IDs at the player's current dock.
- `riding` — whether DockWatch considers the player aboard.
- `flying` — whether DockWatch currently tracks a taxi flight.
- `faction` — the player's faction token.
- `locale` — the game locale.
- `instanceId` — the current map instance when it is safe and available.

## Callbacks

```lua
local owner = {}
DockWatchAPI.RegisterCallback(owner, "DEPARTURE_SOON", function(event, payload)
  print(payload.directionId, payload.departsIn)
end)

-- Later:
DockWatchAPI.UnregisterCallback(owner, "DEPARTURE_SOON")
-- or DockWatchAPI.UnregisterAll(owner)
```

`RegisterCallback(owner, event, fn)` keeps one callback per owner per event;
registering it again replaces the function. Callbacks are queued and protected,
so one consumer's error does not stop DockWatch or other consumers. Registering
for `READY` after startup still queues a `READY` callback.

Events in v1:

- `READY` — `{ apiVersion }`
- `DEPARTURE_SOON` — departure snapshot, once at 60 seconds or less
- `DEPARTED` — the corresponding departure snapshot after it leaves
- `ROUTE_UPDATED` — `{ routeId, change, route }`; change is `added`, `changed`
  or `removed`, and `route` is absent for removal
- `RIDE_STARTED` — current ride snapshot
- `RIDE_ENDED` — the ride snapshot that ended
- `RESTART_UPDATED` — `{ at, expected }` for changed restart information

Consumers should treat unknown fields and future event names as compatible
extensions, and should use `GetAPIVersion()` or `HasFeature()` rather than the
DockWatch addon version when checking capabilities.
