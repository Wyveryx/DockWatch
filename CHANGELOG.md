# Changelog

## 3.2.5 — 12.25

### TL;DR - I shrank the icons. The boats still charge full fare.

- Boat and zeppelin icons can go down to 14 px, and your sizes stick after a reload.
- Countdown text has its own size now. Zooming the map or resizing the icons leaves the text alone.
- You can hide the red “You're doing that too fast” message. The option is off by default and only hides that message. We're still working on the cause.
- The new options are translated into every language DockWatch supports.
- A last-minute visit from a special someone is coming soon. Keep an eye on the docks.

## 3.1.5

### TL;DR - A few bug fixes and a suspicious amount of holiday cheer. The docks aren’t saying why.

- A little holiday cheer has made its way into DockWatch. I’ll leave the rest for you to find.
- Already on the boat? You can now use the announcement button to tell people when you’ll arrive.
- Left-click DockWatch in your broker display to open or close settings. Use the X to clear your search, or just close the window.
- Sharing & Support now shows whether DockWatch can read its player lists, whether it has any saved peers to ask, and when it last accepted a schedule.
- DockWatch recovers better when WoW drops a sharing channel or leaves a join hanging. If the player lists come up empty, it can ask someone it’s shared with before.
- Fixed a case where a valid boat departure could get stuck waiting for another report.
- Fixed bogus boat countdowns along the Savage Coast.

## 3.0.4 - 2026-12-18

### TL;DR - The tram got a better watch.

- Updated the built-in arrival and departure timers for both Deeprun Tram tracks and most boat and zeppelin routes. DockWatch uses these estimates when recent ride or shared timing is unavailable. Your saved rides keep their timing.

If WoW refuses to join a sharing channel or the channel disappears from the list, DockWatch may have trouble finding other players to share times with. I reproduced this with addons turned off and am looking into it.

## 3.0.3 - 2026-12-16

- Bug reports open with an optional “What happened?” box and a blinking cursor. Press Enter or click Continue to open the report, even if the box is empty. Shift+Enter adds a new line. Clicking X or pressing Escape opens the report without the description.
- Choose “Don’t ask again” to open reports directly. Turn the prompt back on under Sharing & Support → Bug Report. Use `/dw report <text>` to include a description and skip the prompt.
- To hide the floating timer’s “Report this” button, turn off “Show ‘Report this’ button” under Display → Floating window appearance. The window reclaims the space, and the button’s tooltip tells you where to find the setting.
- When WoW refuses a sharing-channel join, DockWatch retries after 20 seconds, 40 seconds, 80 seconds, and 30 minutes. If the last attempt is refused, automatic retries for that channel stop until your next login. The retry schedule survives zoning and `/reload`. New weekly channels start fresh.
- DockWatch skips player lists for greyed-out sharing channels and keeps those memberships in place. Sharing can still use a channel if WoW’s channel window confirms it’s active. Bursts of channel updates now run one membership check.
- Bug reports are shorter in Diagnostics 7. They show how long channel joins took, when membership was lost, and counts of ordinary errors. They also show other addons’ channel changes close to a “too fast” warning (543).
- Countdown details say whether a time uses your own observation or one that was saved or shared, was estimated from another stop, comes from the built-in schedule, or has no confirmed observation. Sharing reports now show when the last packet was accepted separately from the age of its departure, and count held observations that were later accepted.

## 3.0.2 - 2026-12-15

- DockWatch checks sharing-channel player lists less often and waits briefly after a loading screen before resuming background sharing.
- Fixed Lua errors that could occur when WoW hides chat details during restricted play.
- Bug reports now show more detail about “too fast” warnings and why shared times were held or rejected.
- Hover over a player dot in the sharing graph to see their details beside the dot. Clicking the graph no longer opens settings.

## 3.0.1 - 2026-12-15

DockWatch spaces out its hidden sharing messages to reduce 'You're doing that too fast' warnings.

## 3.0.0 - 2026-12-15

3.0.0 is the biggest DockWatch update yet. Most of the addon has been rebuilt, so this covers everything that changed since 1.8.6.

### Upgrading from 1.8.6

- Your settings and saved schedules carry over. There's nothing to reset.
- DockWatch leaves the old DockWatchData sharing channel and moves to new weekly channels (see Sharing below).
- 1.8.6 and 3.0.0 still share through guild and group. Only 3.0.0 can find players on the new channels, so update to share with everyone.
- Close WoW before installing the update so the new icons and files load properly.

### Settings

- Brand-new settings window with four pages: Display, World Map, Travel & Alerts, and Sharing & Support.
- Live previews on the right side of every page update as you change settings. Click a preview to jump straight to the settings that control it.
- A search box at the top finds any setting by name, and you can pick the menu font.
- The route strip across the top shows three routes at once. AUTO picks your tracked route first, then a departure from the dock you're at, then the soonest departure. Use the arrows to choose any route from either faction, or cycle back to AUTO.
- Each section now has a short line explaining what it controls, and hover tooltips appear right next to your cursor.
- The bottom of the window shows sharing status in plain words, like "Sharing: on, 3 players found". Hover it for details, or click it to open Sharing & Support.
- Clearer names throughout. For example, "Use zone names (Darkshore instead of Auberdine)", "Hide extra tooltip details", and "Show docked boats and zeppelins".
- Flight timer settings now live together under Display, in Flight Timers & Display.

### Countdowns

- The floating window has a thin gold border and a "Report this" button for reporting a problem with the countdown you're looking at.
- Hover any time with a `~` to see what it means: the time is an estimate, and riding the route confirms it.
- Riding a route now clears the `~` on your own countdown, even when DockWatch works out the time from the other dock on the loop.
- Map tooltips say "Last observation" instead of "Last confirmed" when a schedule is still an estimate, so the tooltip and the `~` always agree.
- The unlock option for moving the floating window is now in the floating window's own section and says "DockWatch Floating Window", so it's clear it doesn't move the settings window.

### World Map and minimap

- Choose your own Dock Timer icon for boat stops and zeppelin stops, from wheels, anchors, life preservers, skulls, a balloon, a windsock and more.
- The dock icons now use a different image format. This fixes icons showing as black or distorted squares on some computers.
- The Dock Timer size slider now works on the smaller, windowed World Map too. Before, it could have no effect there.
- Click any Dock Timer on the World Map to track that route. Tracked routes take priority in the route strip and on the minimap.
- New minimap countdown option: show All routes, only your Tracked route, or None. Flight timers always show either way.

### Announcements

- New boat announcement buttons at the dock. One click posts the boat's arrival, or how long until it leaves if it's already docked, to Say, Yell, Party or Guild. Lock the buttons, or unlock them and Shift+drag to move them.
- New optional auto-announce for flights. DockWatch posts your ETA at takeoff and lets your group know when you land, in Party, Raid or Guild. It only posts while you're grouped.
- Choose Friendly or Short wording for both. The settings preview shows each message in your chat channel's color.

### Departure warnings and voices

- More departure voice lines, including both directions of the Feathermoon ferry. DockWatch plays every line in a set before repeating one.
- The Deeprun Tram's voice tells you which track it's leaving from.
- The custom sound choice is now called "Your own sound file", with instructions in its tooltip.

### Flight timers

- Flights that start without the flight map are now timed too, such as the Moonglade druid flights to Rut'theran Village and Thunder Bluff, and the Plaguewood tower rides. DockWatch recognizes them from where you take off.
- The flight timer preview now matches your chosen display: DockWatch's window, DockWatch's bar, or Quartz's cast bar (if you use the Quartz addon).

### Sharing

- DockWatch no longer uses the DockWatchData channel. Some players were locked out of it by the server, which stopped them from receiving shared times.
- DockWatch now finds other players on two channels for your faction. The channel names change every week, so a problem with one channel never follows you for long.
- DockWatch never uses more than two chat channel slots, and it switches channels one at a time so sharing keeps working through the weekly change.
- Old channels are left for you. If the server won't let DockWatch leave one, it tries a few times, then again at your next login, without spamming the server.
- Fixed a bug where DockWatch could retry moving its channel every half second, forever, when the server refused. This caused the red "You're doing that too fast" error for some players, especially when grouping. Moves are now limited and stop at the first refusal.
- DockWatch hides its channels from your chat windows only when something changes, instead of every 15 seconds. This also removed a source of "too fast" errors.
- Reading the sharing channels' member lists is faster and copes with other addons that also read channel lists.
- DockWatch no longer counts old test channels as its own, which could stop it from joining on some characters.
- Fixed repeated schedule whispers after a player goes offline.
- DockWatch never tries to send guild messages when you're not in a guild, and slows down by itself if the game says it's sending too fast.
- Retries after a temporary channel refusal are quieter and better spaced, and DockWatch leaves its channels when you turn sharing off.
- Fixed cases where a fresh ride or a valid shared departure failed to update the countdown.

### Bug reports

- The Report a Bug window collects much more useful detail, including sharing status, channel activity, and game error messages with what DockWatch was doing at the time.
- "Select all" selects the whole report, then press Ctrl+C to copy. Nothing is ever sent automatically.
- The Forget all schedules button has been removed from settings so it can't be clicked by accident. To start completely over, type `/dw forget` and confirm.

### Translations

- Draft translations for all new settings, buttons, tooltips and messages in every included language, with correct singular and plural wording ("1 player found" vs "2 players found"). Native-speaker corrections are welcome on Discord.

## 1.8.6 - 2026-12-01

- Fixed a false boat route to Stormwind's Mage Quarter that could appear after someone took the portal from Dalaran. DockWatch removes the false route when you log in.
- The data broker shows a nearby dock when you're on foot, or “Not close to a dock” when you're farther away. A tracked route still takes priority.
- The floating countdown shows all three departures at the Darkshore pier entrance and both departures near the Menethil flight master. At Ratchet, the window and boarding warning stay closer to the pier.
- DockWatch does fewer countdown calculations while you pan or zoom the world map.

## 1.8.5

Dock markers, boats, zeppelins, and route lines follow the map as you drag it.
The data broker countdown uses less repeated work while it runs.

When the OpenMap world view is still, DockWatch updates its markers less often. Pins and route lines still follow the map while you pan or zoom.

Tram timers now keep a separate schedule for each physical track and show the matching platform name. A freshly confirmed ride can share its departure while you are still aboard. Timers may start off and correct themselves when someone rides or reports the route.


## 1.8.4 - 2026-11-20

- Fixed the Deeprun Tram’s Portal Side Track and Far Side Track names being swapped in countdowns and boarding announcements.

## 1.8.3 - 2026-11-20

I tightened the timing checks in 1.8.2 to stop bad reports from throwing timers off. I got that wrong. DockWatch could throw out good timing and then refuse the reports that would have put it right. Sorry if that left you waiting for a boat that had already gone.

- DockWatch can recover usable timing from your saved departures when you log in. There’s nothing to reset or import.
- Shared rides can correct the built-in estimate and help DockWatch learn how often a boat or zeppelin runs. One conflicting report or several copies of the same crossing won’t replace a working timer.
- A partial ride can confirm a departure when three timed positions agree. It won’t change the recorded trip length.
- The Deeprun Tram can correct its countdown and track order from a report that includes the track.
- Backup timers still show `~` right away. Timers learned from rides show it after 48 hours without a confirmation. Boarding voice alerts can play for estimates again.

## 1.8.2 - 2026-11-18

- Improved protection against incorrect timer information, including reports from older versions of DockWatch.
- Prevent repeated or inaccurate reports from gradually pushing timers off schedule. Riding a transport can still confirm a genuine timing change.
- Keep sharing working both ways with older versions, while checking incoming information before using it.
- Show both named Deeprun Tram timers at either instance entrance and when hovering over the Stormwind or Ironforge tram entrance icons on the map, including fresh installations and restart fallback.
- Automatically repair incorrect saved timing information and stop unfinished tram rides from creating false routes.
- Only play boarding alerts for recently confirmed schedules. Estimated times continue to show a `~`.
- Automatically find other DockWatch users for sharing. Optional channel troubleshooting settings remain off unless enabled.
- Remove the sharing-channel connection sound and on-screen alert. Add an optional chat connection message under Sharing & Support, with an explanatory tooltip. The checkbox is off by default and does not turn sharing on or off.

## 1.8.1 - 2026-11-16

- Fix incoming shared boat reports causing "script ran too long" errors when
  incomplete circuit measurements bypassed the existing schedule shortcut.
  Validate verified route periods directly, reject candidate periods on their
  first conflicting gap, and skip duplicate or lower-ranked candidates.

## 1.8.0 - 2026-11-14

### Dock Timer icons and previews

- Thanks to [**Twigglefritz**](https://www.curseforge.com/members/twigglefritz)
  for suggesting alternative icons for the transport-stop timers!
- Rename transport-stop clocks to Dock Timers and add separate icon choices
  for boat stops and zeppelin stops. The pocket watch remains the default.
- Offer nautical designs, including wheels, life preservers, anchors and
  skull-and-crossbones styles, plus balloon, windsock and zeppelin choices
  for zeppelin stops. Each style uses its tested texture, outline and filtering.
- Keep icon size adjustable from 22 to 33 pixels, with a 22-pixel minimum on
  smaller maps. Moving boat and zeppelin artwork remains unchanged.
- Add scrollable icon menus with transparent thumbnails and place each size
  control beside a compact checkered preview. Moving transports have their
  own preview.

### Tram entrance markers

- Add fixed tram icons at the Stormwind and Ironforge instance entrances,
  including parent-map and OpenMap stitched-map positioning.
- Show the corresponding platform's departure times on hover, including both
  tracks when available. Tram entrance artwork is fixed and uses the shared
  Dock Timer size setting.

### Tooltips and destination names

- Add an optional Simple transport tooltips setting for route names and
  arrival/departure countdowns without confirmation history, trip/loop times
  or extra help text. Keep arrival ETA while traveling and the estimate marker.
- Make the LibDataBroker display and its tooltip honor familiar destination
  names, including tracked routes and arrival ETA. Apply the same naming to
  the minimap tooltip without changing canonical API names or schedules.

### Saved route fixes

- Preserve named shared routes with valid timers even when no local path has
  been recorded; login cleanup previously mistook them for unidentified routes.
- Recognize the Forgotten Coast and Feathermoon ferry stops when merging
  duplicate reports from different positions on the boat. Keep unrelated docks
  separate. Route lines still require an available recorded path.

## 1.7.0 - 2026-11-10

### World Map sizing and previews

- Thanks to [**tcurse**](https://www.curseforge.com/members/tcurse) for
  suggesting smaller icons and countdowns in the non-maximized World Map!
- Automatically shrink transport-stop clocks, moving boat/zeppelin/tram icons,
  and their countdown text as the World Map gets smaller. Enabled by default;
  turn off "Resize map icons and countdowns with the map" for fixed sizing.
- Keep independent transport icon and stop clock size sliders for fine tuning
  across both map views.
- Add a combined live preview for clocks, boats, zeppelins, countdown text,
  and faction route line opacity, over the same checkered background used by
  the other appearance previews.
- Add a preview button to switch between full-size and smaller World Map
  simulations. The smaller sample uses 65% sizing and respects the automatic
  resize option and manual size settings without changing the real map.
- Move map settings into a dedicated World Map tab, grouped by timer box,
  transport icons, route lines, stop clocks, and text appearance.

## 1.6.0 - 2026-11-08

### Familiar destination names

- Thanks to [**GreatBrownNinja**](https://www.curseforge.com/members/greatbrownninja)
  for suggesting the familiar destination names option!

- Add an optional "Show familiar destination names" setting, off by default,
  for transport displays and the route list.
- Use Darkshore for Mist's Edge and The Long Wash, Menethil for Baradin Bay,
  Southshore for Western Strand, and Theramore for Theramore Isle.
- Also offer Stranglethorn Vale, Rut'theran, Tanaris, Undercity, Orgrimmar,
  and Stormwind in place of their corresponding stop labels.
- Keep Booty Bay, Ratchet, tram destinations, and unrecognized stops unchanged.
- Preserve canonical names, public API names, saved route data, schedules,
  and peer sharing.

## 1.5.0 - 2026-11-07

### Display appearance

- Add separate font, size and outline settings for the floating window, World
  Map timer box, DockWatch flight bar, map countdowns and minimap countdown.
- Add background opacity controls for the floating window, map timer box and
  flight bar while keeping text fully opaque.
- Include built-in font choices and optional SharedMedia fonts, with fallback
  to the game font when a selected font is unavailable.
- Add live previews inside Settings, including contrasting backgrounds and a
  sample flight bar, so the map does not need to be open while adjusting fonts.
- Make appearance section titles larger and adjust display spacing for the
  chosen font size. Map settings apply to boat, zeppelin and transport-stop
  clock countdowns, including reused map icons.
- Preserve existing schedule data and sharing behavior.

## 1.4.7 - 2026-11-06

### Channel sharing correction

- I missed disabling the channel-send feature properly in 1.4.6. Whisper
  discovery and relaying were added, but the old channel broadcasts remained
  active and could trigger repeated "That operation is not permitted in this
  channel" messages. That was my mistake; sorry for the chat spam.
- Disable all outgoing addon messages over DockWatchData while keeping channel
  membership and its user roster for automatic whisper discovery. Whisper,
  guild, party and raid sharing remain available.
- Disable channel sends in the legacy self-test and raw probe as well. Keep
  the channel-send code commented out so it can be restored if permitted again.

## 1.4.6 - 2026-11-05

### Transport schedules

- Fixed valid saved Deeprun Tram track references expiring after 200 departure
  intervals, which could collapse the two track countdowns into one. Recover
  track timing from the opposite platform when its reference is valid.
- Prevent extended movement around a tram platform from replacing verified
  journey times; repair invalid saved tram duration samples on load.
- Label approximate map countdowns explicitly and retain the actual age of
  the latest accepted observation. Built-in baselines do not count as new rides.
- Reject delayed observations from before a recorded server restart.

### Automatic sharing

- Keep DockWatchData channel broadcasts and add automatic addon-whisper
  discovery and forwarding. No party or manual sharing command is required.
- Request an empty channel roster automatically, wait for member data, and
  retain a short-lived sample. Retry with backoff while preserving user channel
  selection where possible and avoiding the visible Channels UI and combat.
- Forward newly accepted observations to up to five peers, prioritizing recently
  active relay-capable versions. Exclude the original observer, immediate sender,
  self and recipients already contacted; suppress duplicates across reloads.
- Limit automatic relays to 30 packets per minute per client, four hops and
  64 pending observations. Pending relays expire after five minutes; observations
  older than 24 hours, built-in baselines and diagnostic snapshots do not cascade.
- Keep schedule exchange compatible with 1.4.1-1.4.5. Those versions can send and
  receive observations but do not implement the new automatic forwarding protocol.
- Reply with version and available-data counts even when no recent observations
  are available. Detailed baseline/track timing snapshots are sent only for an
  explicit peer test between 1.4.6 clients, separately from confirmed observations.

### Traffic controls and diagnostics

- Pace the shared outgoing queue at one packet per second, cap it at 200 pending
  packets, coalesce identical queued messages per destination, and expire queued
  packets after five minutes. Observations can displace optional timing snapshots.
- Reject payloads over 255 bytes; retry explicit API throttle failures at most
  three times. Discovery contacts at most three peers per ten minutes, spaced
  twenty seconds apart; schedule replies have a ten-minute per-requester cooldown.
- Prevent missing/reordered channels from indefinitely blocking queued whispers.
- Added sharing diagnostics for troubleshooting transport delivery, discovery,
  observation acceptance and queue pressure. Self-test failures now distinguish
  missing delivery from untested decoding.

### Validation and limitations

- Live tests confirmed automatic roster initialization, whisper observation
  delivery and acceptance between two 1.4.6 clients, and onward relay attempts.
  Live 1.4.5 observations were also accepted; the user confirmed the tram display.
- Regression checks cover saved tram records, restart handling, packet validation,
  bidirectional exchanges with archived 1.4.1-1.4.5 code, delayed roster responses,
  relay loops/limits, queue overload, expiry and duplicate request coalescing.
- Global addon-channel delivery remains unconfirmed on the tested server. The
  channel is retained for broadcasts and peer discovery; whispers provide the
  verified alternative. Receipt by onward recipients and large-population traffic
  behavior have not been independently verified. API send acceptance is not
  proof of delivery, and source metadata can be lost through legacy clients.

## 1.4.5

- Removed the end-of-beta farewell popup from login.
- Added a manual Bug Report form under Sharing & Support. It fills in only
  DockWatch and client versions; players review and copy their own report to
  the DockWatch Discord Bug Report channel using its invite shown in the form.
- Audited map, taxi, chat-channel, and addon APIs against the available
  WoW Forever 1.60.1 client documentation for launch readiness.
- Restored flight-time tooltips on Forever's pooled Flight Map pins while
  keeping the older taxi-frame path for clients that use it.

## 1.4.4

- Added a **Transport icon size** option for moving boats, zeppelins, and
  trams on the World Map. Icons and their countdown text can be scaled
  together from 50% to 150% without changing transport-stop clock sizes.
- Added a separate **Transport-stop clock size** option for World Map clock
  pins and their countdown text, also ranging from 50% to 150%.

## 1.4.3

- Added a DockWatch thank-you message for the end of the WoW Forever beta.
  It appears automatically after login and includes a clearly explained,
  account-wide option to stop showing it on future logins.

## 1.4.2

- Shipped boat, zeppelin, and Deeprun Tram schedules are now available during
  initial addon loading, including on a fresh installation, instead of first
  appearing after a reload.
- Fixed Deeprun Tram baseline matching and cleanup so malformed same-platform
  routes cannot replace or hide the built-in Ironforge–Stormwind route.
- Made the private schedule-sharing channel tolerate slow joins, reconnect
  after an unexpected channel loss, and resynchronize correctly after sharing
  is turned off and back on.
- Prevented repeated channel-order correction from entering a leave/rejoin
  loop and spamming chat when the server keeps assigning the same channel slot.
- Hardened sharing shutdown so queued and delayed messages remain stopped,
  while stale join timers cannot interfere with a newer attempt.
- Added release-validation guards for the WoW Lua main-chunk local-variable
  limit, channel lifecycle call style, and channel reorder loop protection.
- Continued flight-timer recovery work for disconnects, logout, client exit,
  client restart, and realm/server restart cases.

## 1.4.1

This is a small hotfix for players whose normal chat-channel numbers changed
after installing DockWatch.

- Fixed DockWatch's private schedule-sharing channel occasionally taking `/1`
  during a slow login. This could move General and Trade to higher numbers,
  such as making Trade `/3` instead of `/2`. DockWatch now moves only its own
  channel behind Blizzard's built-in channels, preserving the familiar
  General and Trade numbers without disabling schedule sharing.
- Removed obsolete draft-localization entries left behind by the 1.4.0
  terminology pass.
- Added a fixed SHA-256 manifest for all bundled voice assets and made release
  validation verify every voice file against it.

## 1.4.0

- Licensed the bundled route-specific voice assets under the same MIT License
  as DockWatch.
- Changed transport-duration learning so shipped baselines remain permanent
  restart fallbacks but are no longer counted as measured rides. The first
  verified completed ride now becomes the active directional duration, and
  later completed rides use the median of recent real measurements. Existing
  saved sample lists are migrated once.
- Isolated development sharing from release sharing with a separate addon
  message prefix and hidden channel. Test schedules can no longer enter the
  release network, and release schedules cannot affect development tests.
- Revised options labels and tooltips to use transport-wide terminology for
  boats, zeppelins, and trams, and clarified World Map, Minimap, Flight Map,
  Quartz fallback, positioning, and Raid Warning behavior.
- Corrected Grom'gol to Durotar to use the male Goblin voice set. Durotar to
  Grom'gol remains the female Goblin voice set.
- Reorganized the options page into Display, Travel & Alerts, and Sharing &
  Support tabs. Vessel arrival countdowns, flight timers, and departure
  warnings are separate sections without changing existing flight or
  transport settings.
- Added route- and tram-track-specific departure voices as the default warning
  sound. One of three matching takes is chosen for each warning and plays
  without a raid-warning banner.
- Unified the warning time across Voices, Custom and Blizzard modes. It
  defaults to 30 seconds, can be adjusted from 10 to 30 seconds, and safely
  clamps older saved values above that range. User-facing warning text now
  says transport rather than boat so it also covers zeppelins and trams.
- Added explicit Voices, Custom boat.ogg, and Blizzard sound choices. Missing
  or failed voice playback falls back to Blizzard's sound.
- Custom and Blizzard sound modes retain the configurable warning time and
  raid-warning banner. Voice selection uses stable built-in route, direction,
  and tram-track identity rather than localized dock text.
- Flight timers now restore across a same-session `/reload` when the player is
  still on a taxi. Recovery after disconnects, logout, client exit, or realm
  maintenance remains unverified and is not yet promised.
- Restored flight timers now use built-in Blizzard taxi-path coordinates to
  recover the player's actual route progress after the UI reloads. All 314 directed
  taxi edges in the current build are included; no player route learning is
  required.
- Taxi geometry and cumulative distance now follow Blizzard's full 3D spline,
  including altitude. The live timer continually re-anchors to the player's
  route progress instead of free-running from a one-time reconstructed start.
- Frequent Flier is used for the initial estimate when selected, then verified
  against actual movement along the taxi spline. DockWatch automatically keeps
  or removes the 20% bonus, checkpoints the measured result, and resets
  speed calibration contaminated by earlier test builds once.
- A restored taxi initially keeps its saved Frequent Flier multiplier and
  measured speed, preventing the timer from jumping while live verification is
  pending. Sampling can still remove the bonus if resumed movement is normal.
- Restored timers keep the stable learned normal speed instead of replacing it
  with a biased early post-reload sample, and flight displays round remaining time up
  so they do not show zero while a fraction of a second remains.
- Quartz flight bars now stay synchronized with DockWatch's live route-position
  corrections instead of free-running from the first restored timestamp.
- Flight estimates now use the shipped taxi-spline distance and measured
  cruising speed directly. Testing showed the spline already represents the
  full flight and that the previous fixed 22-second endpoint allowance caused
  large timer jumps during speed verification and restoration.
- Restored flights always recheck their actual movement speed. If resumed taxi
  movement is normal despite a saved Frequent Flier bonus, sampling removes the
  bonus without contaminating future speed calibration.
- After a recognized realm restart, built-in transport routes immediately fall
  back to their approximate baseline schedules instead of displaying `?`.
- Built-in routes now also use that fallback after a one-direction schedule
  reset, instead of letting an old sighting at the opposite dock leave `?`
  clocks on the map.
- An older off-dock Darkshore report is recognized as the Mist's Edge dock, so
  its bad duplicate Rut'theran route is removed on login. Unidentified shared routes
  that can only display as `?` are no longer accepted or retained.
- Map clocks are hidden while a route is still learning instead of scattering
  `?` labels across the map; they reappear when a usable schedule is learned.
- The carried-motion detector no longer turns short same-instance elevators or
  moving platforms into transport routes. The same validation is applied to
  shared reports, and previously saved platform routes are removed on login.
- Added optional best-effort Quartz flight-bar compatibility. Quartz does not
  publish a flight-timer extension API; when the compatible module is absent,
  disabled or errors, DockWatch falls back to its own bar.
- Added a documented, read-only public API for routes, docks, departure and
  arrival times, current rides and player context. Stable built-in IDs and
  protected callbacks let other addons consume DockWatch without depending on
  its saved settings or internal tables.
- Added optional LibDataBroker support without embedding a library. Compatible
  displays can show the next departure or current arrival countdown, open
  DockWatch options, and cycle Alliance/Horde/both with middle-click.
- The minimap icon and data-broker display now share the same API-backed
  tooltip builder, including the active faction filter.
- Added a mouse-wheel-compatible route-line opacity slider. It changes only
  the map lines and preserves the previous 90% appearance by default.
- Added explicit Arrival/Departure wording to the compact data-broker
  countdown.

## 1.3.2

- Added a Troubleshooting section to the options page with the addon and
  built-in-data versions, live sharing-channel status and slot, the last
  detected server restart, and the number of recent diagnostic entries.
- Forgetting schedules now immediately restores DockWatch's shipped routes
  and starting times. This applies to the options button, `/dw reset`, and
  `/dw forget <place>`; learned routes fill back in through rides and sharing.
## 1.3.1

A fix for routes showing up twice:

- Leaving a boat or zeppelin before it docked (jumping or dropping off on
  the way in) could add a second copy of its route, with a `?` where its
  times should be. Since 1.3.0 came out, this showed up as an extra
  Tirisfal Glades to Durotar zeppelin. Now the time the boat departed still
  counts for the real route, while where the rider got off and how long
  they were aboard are ignored, so no second copy is saved or shared.
- If you already have one of these copies, it's removed when you log in.
  Its departure time moves to the real route if it fits that route's
  schedule; nothing else about the real route changes.
- These times still go through the same checks as any other shared time,
  so they help catch a server restart just like a normal sighting.
- When a sighting could belong to more than one route, DockWatch now
  ignores it instead of guessing.

For troubleshooting:

- DockWatch keeps a short record of shared times it repaired or turned
  down: the last 25, for up to 7 days, with the player who sent each one
  and their DockWatch version. It stays in your saved settings on your own
  computer, is never shared, and never decides which times are used. It
  helps track down problems like the one above.

## 1.3.0

The world map gets a new look:

- Route lines: every boat and zeppelin route is drawn on the map, red for
  Horde, blue for Alliance and yellow for neutral. Each route shows the
  line its boat is on right now, or the one it takes when it departs; most
  boats come back a different way, so the line switches with it. Untick
  "Only show the way each boat is heading now" to see both directions at
  once. The world map shows whole routes, including the crossing between
  continents; continent and zone maps show them running off the edge toward
  where they're going. You can turn them off in the options or with
  `/dw lines`.
- New icons: a zeppelin for zeppelins and a ship for boats, replacing the
  old spyglass. They turn to face the way they're going. The Deeprun Tram
  keeps its spyglass.
- Boats and zeppelins now also show while they wait at the dock, with the
  time until they depart in gold (the time until arrival stays white). Turn
  this off with "Show boats and zeppelins at all times" in the options. A
  dock's clock always stays on top of a boat waiting next to it, and the
  boat's own countdown steps aside while the clock shows it, so the numbers
  never pile up.
- The dock clocks (a clock at each dock with the time until its next
  departure) are now turned on for everyone, since much of this update is
  about them. If you'd rather not have them, untick "Show clock pins at
  docks" in the options or type `/dw dockpins`. Once you've turned them
  off, DockWatch won't turn them back on.
- On the world and continent maps, dock clocks that used to sit on top of
  each other (Tirisfal's two towers, Menethil's two piers, Auberdine's piers)
  now fan out around the spot, each with a thin line pointing to its dock.
  Zone maps do the same only where clocks really overlap (Grom'gol's two
  zeppelins); every other clock stays right on its dock.
- During the loading-screen crossing between continents, the icon keeps
  moving along the line instead of jumping ahead.

Schedules from the start:

- DockWatch now ships with the real track and verified times of every route:
  the trip, the wait at each dock and the whole loop, all checked in game.
  That covers Stormwind Harbor to Auberdine, Auberdine to Rut'theran
  Village, the Auberdine, Menethil and Southshore boat, Menethil to
  Theramore, Booty Bay to Ratchet, the three zeppelins between Undercity,
  Orgrimmar and Grom'gol, the Deeprun Tram (both tracks), and Forever's new
  routes: Dalaran to Valanaar, Valanaar to Skywatcher Plateau and Powderfuse
  Port to Steamwheedle Port.
- Every one of these shows a schedule the moment you install DockWatch,
  before you or anyone else has ridden it. Times marked with a `~` haven't
  been confirmed recently; the first sighting by any DockWatch user corrects
  them for everyone.
- Booty Bay to Ratchet runs on its real loop of about 5:51. With only a few
  sightings hours apart, it could show a loop of nearly half an hour.
- Times you learned with an earlier version start over from the verified
  ones, so an odd ride can't keep a schedule off.

Catching a boat midway:

- You no longer have to board at the dock for your ride to count. Wherever
  you are aboard (boarding late, logging in or reloading at sea), DockWatch
  matches where the boat is against its recorded track and works out when it
  departed, to within about a second, and shares it like any other sighting.
  This works on the Deeprun Tram too, on either track.

Server restarts:

- DockWatch now notices a server restart from the shutdown warnings in chat,
  and from your own ride when a boat departs at a different time than its
  verified schedule allows. Routes nobody has seen since the restart show
  "learning" until someone does, instead of times from before it.

Fixes:

- Since 1.2.0, some players saw "No player named '...' is currently playing"
  in chat. That was DockWatch passing boat times to a player on another
  layer who had just logged off; the message was meant to be hidden, but
  some chat setups lost that. It's now hidden however your chat is set up,
  even when the server is slow to send the message back, and DockWatch only
  passes times to players it heard from in the last few minutes, so it
  rarely happens at all.
- `/dw selftest` reported "message came back ... FAILED" whenever the server
  took more than a few seconds to deliver messages, which on WoW Forever is
  common. It now waits for the message (usually within 2 minutes, longer
  when the server has been slow), finishes as soon as it arrives, and says
  how long it took.
- The Undercity zeppelins to Grom'gol and to Orgrimmar could be taken for one
  zeppelin flying a circuit, after someone took one into Tirisfal and the
  other out. Undercity then showed no departures for either. That's fixed,
  and copies saved by earlier versions are repaired when you log in.
- One boat no longer turns into two routes when someone on another language's
  game client shares it, or recorded it from a different spot on the pier
  (for example "Nebelrand to Hafen von Stormwind" next to "Mist's Edge to
  Stormwind Harbor"). Copies already saved are merged back in when you log
  in. Dock names now come only from players using your game language; on
  English clients, the docks of the routes above always use their English
  names. A dock name saved by an earlier version, which may be in another
  language, is only used when nothing better is known (the zone's name comes
  first), and is never passed on to other players.
- Routes that start or end out at sea are gone, and so are "routes" from
  someone who ported out on arrival (for example "Valanaar to Mage Quarter").
  They're removed when you log in and ignored when someone shares one.
- Times shared by players whose trip time is far off the real one (usually
  an older version measuring it differently) no longer move a schedule.
- Boat times from a player whose name starts with yours (for example
  "Redcorn Johnson" when you're "Redcorn John") were ignored, as if they
  were your own. They're used now.
- Shared boat times with impossible numbers in them are ignored.
- Update notices were meant to reach your party or raid as well as your
  guild since 1.2.3, but only your guild ever got them. Your group gets them
  now too.

Also new:

- Times now say "departs" instead of "leaves" (for example "departs in
  2:10" and "Ride to Theramore Isle departs in 30 seconds!").
- Typing `/dw` on its own now lists DockWatch's commands instead of every
  route. The route list is now `/dw routes` (`/dw list` still works too).
- DockWatch uses much less memory while the world map is open.
- After an update, the trip and dock-wait times DockWatch has fine-tuned from
  your rides are kept, unless the update brings new verified times.

## 1.2.3

Sharing boat times across layers (added in 1.2.0) now works properly on
WoW Forever:

- DockWatch now notices when you change layers, so it asks your new layer
  for times and shares yours. In 1.2.0 this didn't trigger on Forever.
- Boat times you see reach players on other layers more reliably: DockWatch
  passes them to more players, spreads them around, and waits a minute after
  you log in so it knows who's already on your layer.

Also in this update:

- The Sounds folder is back. It was missing from 1.2.2, so if you use your
  own boat.ogg alert sound, put it back in `Interface\AddOns\DockWatch\Sounds\`
  and restart the game.
- The arrival time at a dock now shows while the boat is on its way there,
  even if nobody has seen it leave the other end yet. The moving ship icon
  for that trip shows again too.
- Update notices now reach your guild and group within a few seconds of
  logging in.
- The departure alert now always says the time you set (for example
  "30 seconds"), instead of sometimes saying a second less.

## 1.2.2

- Boat and zeppelin times no longer show on the world map while you're
  inside a dungeon, raid or battleground (for example the Stockade). 1.2.1
  only caught some dungeon maps. The minimap button still lists your times.
- Maps that claim to show more than one continent's docks at once (as some
  dungeon maps do) no longer get DockWatch pins, wherever you open them.

## 1.2.1

- Boat and zeppelin times no longer show up on dungeon maps. In some of
  WoW Forever's newer dungeons, every dock in the game appeared on the
  dungeon's map as clock pins and ship icons.
- One boat no longer turns into several routes when a time comes from
  someone who got off early, or who stood far down the deck. Anything within
  a few hundred yards of a known dock (Booty Bay, Ratchet, the zeppelin
  towers and the other main docks) now counts as that dock. Copies already
  saved are merged back into the real route when you log in.
- Dock names shared by players on another language's game client (for
  example Chinese names on an English client) now show in your own
  language: the name your game gives that dock, or the zone it's in.
  A dock's name also switches to your language as soon as anyone playing
  in your language shares it.

## 1.2.0

- Boat times now reach players on other layers. WoW Forever splits players
  into layers, and DockWatch's sharing channel only reaches your own layer.
  The boats run on the same clock on every layer, though, so a time seen on
  one layer is right on all of them. When you see a boat leave, DockWatch now
  also passes it to a few other DockWatch users on other layers and to your
  guild, and they pass it on to everyone on their layer.
- When you move to a new layer, DockWatch asks the DockWatch users there for
  their times and shares yours, instead of only doing that when you log in.
- If a time from another player doesn't match a schedule you saw yourself in
  the last 45 minutes, DockWatch now holds it aside instead of replacing your
  schedule with it. It's used if a second player reports the same thing, if
  you see a departure that matches it, or once your own sighting is over 45
  minutes old.
- Loop times are now right much sooner on a route DockWatch has only seen a
  few times. Before, it could settle on a loop several times too long (for
  example 22:47 for a boat that comes every 4:07), so arrival times were
  wrong until someone stayed aboard through a stop.
- Transport icons from map addons such as MapUtils now show the same details
  as DockWatch's own clock pins: when it departs, when it arrives on the
  other side, the next arrival, trip time, loop time and when it was last
  confirmed.
- Walking off the Deeprun Tram and through the portal no longer creates a
  made-up route (for example "To Tinker Town"). Any saved ones are removed.
- Fixed an error ("Attempt to access forbidden object from code tainted by an
  AddOn") when hovering some of Blizzard's protected frames.
- DockWatch now tells you if it can't join its sharing channel, which usually
  means you're in too many chat channels.

## 1.1.1

- After a server restart, the first DockWatch user to ride a boat now shares
  the new time right away, so everyone's times get corrected much sooner.
  Before, DockWatch waited for a second ride to confirm it, which could take
  hours. (It still waits for a second ride when the old times were recent.)
- After a server restart, DockWatch no longer lets other players' old,
  pre-restart times back in. Before, a route could end up half new and half
  old, and that mix got shared with everyone.
- DockWatch now tells you in chat when another player is using a newer
  version, so you know to update. Only versions from 1.1.1 on can be seen.
- The Auberdine -> Menethil -> Southshore boat is now known to run in a
  circle from the start. Before, only players who had ridden the whole loop
  knew that, so everyone else saw a boat from Menethil back to Auberdine (and
  from Southshore back to Menethil) that doesn't exist.
- When DockWatch learns that a boat runs in a circle, it now shares that with
  other DockWatch users instead of keeping it to itself.
- Getting off a boat and later catching a different one from about the same
  spot no longer makes DockWatch think the first boat carried on along the
  second route, which could throw that route's arrival times off.
- Hovering one of DockWatch's own clock pins no longer adds a second
  "DockWatch" section to its tooltip repeating the same times.
- "Ago" times are spelled out ("45s", "6m 17s", "24h 2m", "3d 4h") so they
  can't be mistaken for hours or for a countdown. Before, 24 hours read as
  "1442:26".
- The Sounds folder is back in the download, so there's a place to put your own
  boat.ogg departure alert sound. It was missing from 1.1.0.

## 1.1.0

This covers everything since 1.0.4-beta, including what was released as
1.0.5.

- Deeprun Tram support. Both trams are learned as one route, so each
  platform shows when the next tram leaves. Before, the two trams'
  departures contradicted each other and the schedule kept resetting.
- The tram's ends are named Ironforge and Stormwind (in your game language)
  instead of both being "Deeprun Tram".
- Tram times say which track the tram leaves from: Portal Side Track (nearest
  the entrance portal) or Far Side Track. Learned on your first tram ride and
  shared with other DockWatch users. Can be turned off in the options.
- Tram rides recorded with an older version (saved as two separate routes,
  one per track) are merged into one on login.
- Boarding just as a ride leaves (or after a /reload aboard) still shows the
  arrival countdown, worked out from the known schedule. As before, that ride
  isn't recorded, so its timing can't spoil the schedule.
- The minimap icon's route list can be limited to the continent you're on
  (on by default). Inside the Deeprun Tram it lists only the tram.
- While aboard a route DockWatch doesn't know yet, the minimap tooltip says
  so instead of listing every route.
- At the tram platforms (and on the map and minimap), each track gets its
  own line, soonest first, so you can see both trams at once instead of one
  line that flips between them. The departure warning says which track.
- Tram icons from map addons on the Ironforge and Stormwind maps (and
  minimaps) show the tram times too, e.g. "Tram to Tinker Town, Ironforge".
- While aboard the tram, the countdown also says which track you're on.
- Right after a schedule reset (a server restart, or a sighting that didn't
  fit), the far end's departures and tram tracks are worked out from the
  trip and dock wait instead of showing nothing until you ride from there.
- "Arrives in" no longer says "boat" (it showed on the tram).
- Riding just one of the trams back and forth no longer makes DockWatch think
  trams leave half as often (which also hid the arrival times).
- When your ride pulls in, the window and minimap switch straight to the
  platform's times instead of sitting at 0:00 (or briefly vanishing).
- Trip times use the middle value of the last few rides, so one odd ride
  can't skew arrival times.
- If the minimap arrival countdown is turned off, its tooltip says so while
  you're aboard instead of showing nothing.
- Dock waits are averaged across rides, and a "wait" longer than a stop can
  physically be (e.g. one that spans two stops) is ignored.
- The world map timer box is much shorter:
  - it only lists docks on the map you're looking at (before, a route with
    one end on the map listed both ends);
  - routes still learning are left out (option);
  - "Routes for:" picks whose routes it shows: your faction (default),
    Horde, Alliance or both. The classic zeppelins, Alliance boats, the
    Deeprun Tram and Booty Bay–Ratchet (neutral) are known by position, in
    any game language; other routes are learned from who rides them, shared
    between users, and show until then;
  - it shows at most 8 lines, keeping the soonest departures (adjustable);
    hover it to see the ones it left out;
  - it starts minimized; click it to expand, click again to minimize (the
    hover tip says which);
  - middle-click it to switch between Alliance, Horde and both factions'
    routes; the title shows which.
- Middle-click the minimap icon to do the same for its route list; its
  tooltip shows which faction's routes it's listing.
- The same filters apply to the minimap route list and the map pins.
  Map-addon icon tooltips leave out "learning" lines too.
- A route could get saved twice when you stood at different ends of a long
  ship's deck on different rides, showing two lines for the same boat. Rides
  are now matched to a route by both of its ends, and duplicates already
  saved are merged on login.
- Boats that run a circuit instead of going back and forth (like Auberdine
  -> Menethil -> Southshore -> Auberdine) are understood: stay aboard
  through a stop and DockWatch notices the boat carries on. Each dock then
  shows where the boat really goes next, with its arrival time, instead of
  a made-up trip back the way it came. Rides saved before this version are
  checked on login.
- Routes that never got a schedule and haven't been seen for a day are
  forgotten automatically (old false sightings).
- Every option has hover help explaining what it does, and its label can be
  clicked as well as the box.
- Debug messages name the dock a ride started from and, on the tram, the
  track; a schedule reset says how far off the departure was.

## 1.0.4-beta

- Transport icons are also recognised by their picture (Blizzard's boat and
  zeppelin connection icon), so MapUtils' minimap icons, whose tooltips only
  show a place name like "Orgrimmar", get DockWatch times again. Flight
  master icons still don't.
- Debug output now shows which image a hovered map icon uses.

## 1.0.2-beta

- Flight masters and other icons at a dock no longer pick up boat times just
  because their label names the dock (e.g. Leatrix Maps' "Ratchet, The
  Barrens"). A tooltip now has to mention a transport or where the boat goes.
- Transport words match whole words only ("Boot" no longer matches "Booty Bay").

## 1.0.1-beta

- Map icons that aren't transports (e.g. a flight master standing next to a
  dock, as marked by MapUtils or other map addons) no longer get DockWatch
  times in their tooltips. Works with HandyNotes, MapUtils and similar addons,
  in any supported language.

## 1.0.0-beta

First public release.

- Learns boat and zeppelin routes by riding them: dock locations, trip times,
  departure times and dock waits.
- Predicts schedules from the loop time, fitted across every sighting, with
  sanity checks (a loop can't be shorter than the round trip, and dock waits
  must be realistic).
- Handles loading screens between continents, server restarts, and combat
  (ride tracking pauses safely during combat).
- Ignores rides that don't start from standing still (e.g. a /reload at sea),
  so bad departure times never get recorded or shared.
- Shares schedules with other DockWatch users over a hidden channel. Docks are
  matched by location, so players on different game languages share with each
  other. A sighting that contradicts the known schedule stays local until a
  second sighting confirms it.
- World map: timer box (movable, resizes with the map), moving boat icons,
  optional dock pins.
- HandyNotes: live countdowns added to transport icon tooltips on the world
  map and the minimap.
- Minimap icon with next-departure countdown and a tooltip for the dock
  you're at, including trip times.
- Countdown window at the dock, arrival countdown while aboard, and a
  configurable departure warning with an optional custom sound.
- Options page under Options > AddOns, with scrolling and a layout that adapts
  to longer translations.
- Draft translations: deDE, frFR, esES/esMX, ptBR, itIT, ruRU, koKR, zhCN, zhTW.
- /dw selftest to check schedule sharing end to end.
