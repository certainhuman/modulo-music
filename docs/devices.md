# Devices and listen parties

## Playing on other devices

Devices signed in to the same account can play independently. Open
**Devices** in the account menu, full player or player bar. The selected
device is the one the player controls.

| Action | Playback and queue | How to stop or reverse it |
|---|---|---|
| Select another device | Controls that device's playback, volume, queue, shuffle and repeat. New music and radio start there. | Select this device or **Stop controlling**. The other device keeps playing. |
| Drag a cover to another device | Transfers the current position, playing or paused state and queue, replacing the destination queue. | **Cancel moving** stops a pending transfer. |
| Drop music from a desktop page onto a device | Starts at the first playable song and replaces the destination queue. | Select **Undo**. |
| Hold Shift while dropping music | Appends to the destination queue. | Remove the added entries in **Up next**. |

Right-click or press and hold a device for its playback and transfer
actions. The remote volume slider adjusts that device. A phone's hardware
buttons still adjust the phone. The app estimates the remote position
from playback reports to update lyrics, the visualizer and the seek bar.
If a remote action fails, the app rolls back its local display.

### Transfers and disconnections

During a move, the source continues until the destination has played for
one second. The players try to align their positions during the overlap.
If playback never starts, the source continues. Canceling pauses the
destination, including a late start. Older clients may lack command
acknowledgments, so the sender can use playback reports to check progress.

A large queue transfers only the window around the current track, up
to 2,000 tracks or about 900 KiB. The receiving device replaces its
previous queue with that window.

If the remote device disconnects, the player tries to reconnect. After
30 seconds it offers **Stop controlling**. Commands intended for the
remote device don't start local playback. When offline, the app can
still show the previously controlled device.

**Settings → This device → Device name** changes the default computer,
phone or browser name. The server retains the last playback state across
restarts while the session exists. **Remove until it's back** forgets an
offline device's state and hides it until it reconnects. This leaves the
session active.

### Platform limits

- Android can receive playback in the background while the media
  notification is active for playing or paused music. Otherwise Android
  may suspend Modulo. With the screen off and nothing playing, outside a
  listen party, the app disconnects so the phone can sleep, as the
  server's pings would wake it every 25 seconds. Other devices then show
  it as offline with what it last played, which they can still play
  themselves. It reconnects when the screen comes on or music plays, from
  the notification say. Swiping the app away while paused stops it; while
  playing, it plays on. The app drops commands delayed more than 15
  seconds, allowing extra time for large queues.
- A background mobile browser can appear **Asleep**. Open the tab to
  receive playback. A desktop browser may also require interaction first.
- Desktop apps can play while minimized. All remote actions require a
  connection to the server.

## Library changes

A change to favorites, the library's albums or followed artists, a
playlist, a collection or the sidebar pins shows on the account's other
devices within a moment, without reopening anything. A playlist or
collection change also reaches everyone else who can see it: those it is
shared with, and for a playlist its owner put in a collection, those who
can see the collection. Losing access counts as a change, so a playlist
that is unshared or deleted leaves their lists too. The device that made
the change isn't told.

Each device asks the server again only for what changed, and only where
it shows it. Changes arriving within 300 ms are gathered into one request.
Additions from an import are told every 10 seconds while it runs, and
albums a music-folder scan adds are told to every account.

A device that was disconnected, such as an Android phone at rest or an
app offline, catches up as it reconnects. The server keeps the last 1,000
changes in memory. A device further behind, or one reconnecting after the
server restarted, asks again for everything it shows, as on coming back
online.

## Listen parties

Choose **Listen party → Start**. The host gives other signed-in users a
six-character code. Joining from a second device on the same account
moves participation to that device.

| Everyone can | Protocol mode | Listener controls |
|---|---|---|
| Listen | `host` | Pause locally and resume to catch up. |
| Add songs | `add` | Also send Play next and Add to queue to the host. |
| Control | `everyone` | Change playback and the queue for everyone, including pausing. |

Volume is always local. **Leave** stops following the host without
stopping the song. **Share** creates a [guest link](sharing.md#listen-party-links)
for browser listeners. **Stop** revokes that link. **End** ends the party
for everyone and asks for confirmation if anyone is listening.

The server holds parties in memory. A party ends when the host ends it,
signs out, disconnects for a minute or the server restarts. Each participant
needs audio the server can stream.

Clients estimate their clock offset from the server and account for output
delay when comparing playback positions. They compare clocks every 5
seconds in a party and once a minute otherwise. Small differences trigger a speed
adjustment of up to 1%. Larger differences, such as a host seek, trigger a
seek to the projected host position. Timing depends on network and output
latency and the precision of each player's reports.

## The connection

Each client opens one WebSocket at `GET /api/v1/devices/connect`.
Cookie-authenticated browser connections must originate from this server.
Frames are JSON with a `type` field. The maximum frame size is 1 MiB and
the maximum queue length is 2,000 tracks.

### Client messages

| Type | Fields and purpose |
|---|---|
| `hello` | Send first, within 10 seconds, with `platform`. Optional `changes_since` gives the last `at` this device was told of [library changes](#library-changes). |
| `state` | Publish playback `state`, including queue, index and position. |
| `asleep` | Set `asleep` to true when the device cannot accept playback, false when ready. New connections start awake. |
| `command` | Send an `action` to device UUID `to`. Use `id` to correlate a failure. The server adds `sent_at` in Unix milliseconds. |
| `clock` | Send `t` to compare local and server clocks. |
| `party_start`, `party_mode` | Set `mode` to one of the values above. Only the host changes the mode. |
| `party_join` | Supply `code`. Case, spaces and dashes are ignored. |
| `party_leave`, `party_end` | Leave the party or end it as host. |
| `party_share`, `party_unshare` | Create or revoke the host's guest link. |

For example, the client sends a clock sample.

```json
{"type":"clock","t":1700000000000}
```

The server echoes `t` and reports Unix time in milliseconds and microseconds.

```json
{"type":"clock","t":1700000000000,"now":1700000000020,"now_us":1700000000020123}
```

The welcome's `changes` gives `at`, an opaque mark of the latest library
change. When `hello` sent `changes_since`, it also lists each change the
device missed once, in `missed`, or sets `everything` when the server
can't say.

```json
{"at":"19b3f2a7c10.42","missed":[{"what":"favorites"},{"what":"playlist","id":"01a2…"}]}
```

### Server messages

| Type | Contents |
|---|---|
| `welcome` | `device_id`, `devices`, `now` in Unix milliseconds, `party` and `changes`. |
| `changed` | A [library change](#library-changes): `what` is `favorites`, `library`, `pins`, `playlist` or `collection`, with `id` for the last two, and `at` marks it. |
| `command`, `command_failed` | Forwarded command or failure with `id` and `reason`. A command outside the listener's permissions fails with `not_allowed`. |
| `device_removed` | A removed offline device has `reason` set to `removed`. |
| `party` | Current `code`, host, `mode`, listeners in `people` and host playback. Only the host sees `link` with `url` and `guests`. |
| `party_state` | Updated host position. `position_at` uses server milliseconds and `position_at_us`, when available, uses microseconds. |
| `party_ended`, `party_refused` | A `reason` such as `no_party` for an unknown code or `not_host` for a host-only action. |
