# DockWatch

**Never miss the boat again.** DockWatch tracks every boat, zeppelin and Deeprun Tram in WoW: Forever, with optional flight timers. See when the next ride leaves, how long until you arrive, and where every transport is right now on your World Map.

No other addons needed. Install it and it works.

---

## ⚓ New in 3.0.0

3.0.0 is the biggest DockWatch update yet, and most of the addon has been rebuilt.

- **A brand-new settings window** with live previews. Change a setting and see the result right away, or click a preview to jump straight to its settings.
- **Pick your own dock icons** for boats and zeppelins, and size them to suit your map.
- **Announce boats and flights to your group** with one click, or let flights announce themselves.
- **More reliable sharing.** DockWatch moved to new, self-refreshing sharing channels and fixed the chat errors some players saw in 1.8.6.
- **Flight timers for "talk and go" flights**, such as the Moonglade druid flights and the Plaguewood tower rides.
- **A much better Report a Bug window**, so problems can be fixed faster.

Coming from 1.8.6? See **Upgrading from 1.8.6** below.

---

## Features

- **Countdowns at the dock.** A small floating window shows when the next boat, zeppelin or tram arrives and leaves.
- **Countdowns while aboard.** Once you're riding, DockWatch counts down to your arrival.
- **A live World Map.** Every route is drawn in its faction's color (red Horde, blue Alliance, yellow neutral). Boats and zeppelins move along their route with a countdown underneath, and Dock Timers show the next departure at every stop.
- **Track a route.** Click any Dock Timer on the World Map to keep that route front and center.
- **Minimap button.** Shows the next departure, with a countdown underneath. You can choose to show all routes, only your tracked route, or nothing.
- **Voiced departure warnings.** Get a heads-up 10 to 30 seconds before your ride leaves, voiced for each route. The Deeprun Tram even tells you which track it's leaving from. You can also pick a Blizzard sound or your own sound file.
- **Flight timers (optional).** See how long until you land, in DockWatch's window, its own flight bar, or on Quartz's cast bar if you use the Quartz addon.
- **Boat and flight announcements.** One click posts "The boat to Darkshore will leave in 1:01" to Say, Yell, Party or Guild. Flights can post your ETA and landing to your group automatically.
- **Shared schedules.** DockWatch users quietly share what they've seen, so everyone's times stay accurate across layers. You can turn sharing off at any time.
- **Works with your map addons.** Adds DockWatch times to transport tooltips from Leatrix Maps, HandyNotes, MapUtils and OpenMap.
- **Nine languages included.**

---

## Reading the times

- **1:23** means the time was confirmed recently.
- **~1:23** means it's an estimate. Hover any time with a `~` to see why. Ride the route and DockWatch confirms it for you and everyone you share with.
- **Learning** means DockWatch is still waiting for a fresh sighting, for example right after a server restart.

---

## Sharing

Sharing is on by default and works by itself. DockWatch finds other DockWatch users through two hidden chat channels for your faction, then trades schedules with them directly. Every shared time is checked before it can change your countdowns, and one wrong report can't overwrite a schedule that's already known.

The sharing channels change automatically each week, and DockWatch keeps them out of your chat windows. You can see how sharing is doing at the bottom of the settings window ("Sharing: on, 3 players found") and on the **Sharing & Support** page.

To turn sharing off, untick **Share schedules with other DockWatch users** on the Sharing & Support page.

---

## Upgrading from 1.8.6

- **Your settings and saved schedules carry over.** There's nothing to reset.
- **Sharing moves to new channels.** DockWatch leaves the old DockWatchData channel for you.
- **1.8.6 and 3.0.0 still share through guild and group**, but only 3.0.0 can find players on the new channels. Ask your friends to update!
- **Please close WoW before updating** so all the new icons and files load properly.

---

## Help and feedback

- **Found a problem?** Open DockWatch's settings, go to **Sharing & Support**, and click **Report a Bug**. Click **Select all**, press **Ctrl+C**, and paste it in the [DockWatch Bug Report channel](https://discord.gg/2zMBzU29JT). Nothing is ever sent automatically, so you can read it first.
- **There's also a "Report this" button** right on the floating window, for problems with a countdown you're looking at.
- **Suggestions and chat:** join the [DockWatch Discord](https://discord.gg/NYDA5BFzWq).
- **Translations:** native speakers, corrections are very welcome on Discord.

---

## Handy extras

- **Open settings:** click the minimap button, or type `/dw options`.
- **Your own warning sound:** put a file named `boat.ogg` in `Interface\AddOns\DockWatch\Sounds\`, fully restart the game, then choose **Your own sound file** under Departure warning.
- **Start completely over:** `/dw forget` erases all saved and shared schedules (it asks you to confirm first).

---

## Credits

Inspired by Nauticus, written from scratch for WoW: Forever. DockWatch and its bundled voices are released under the MIT License.

Addon authors: see API.md for the DockWatch API.
