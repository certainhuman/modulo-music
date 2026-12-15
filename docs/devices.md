# Devices and listen parties

Every device signed in to an account can see and control the others, and
devices of different accounts can listen together in step.

## Playing on other devices

Every device signed in as you tells the server what it plays, and hears what
your other devices play. **Devices** is by the volume in the player bar, at
the foot of the full player on a phone (and on the mini player while the
music is elsewhere), and in the account menu. The devices are part of the
player, and nothing opens over it to show them: in a window they are a panel
beside the page, like Up next and Lyrics, or the column of the full-screen
player where the window is too narrow for the one beside the page; on a phone
they show in the full player, in the cover's place, at its foot where a thumb
reaches them, and the mini player's button opens the player on them. What is
chosen happens with the devices still there, which shows it happening.

They are a room: this device at the foot, and the others in an arc around
it, by name, so that none moves as it goes out of touch or wakes. Each is a
round with its icon and its name under it, and on its shoulder the cover of
what it has (playing, paused, or last played), with bars over it while it
plays. A word under the name says what else there is to say: "Moving
here…", "Asleep", "Gone", "Can't reach it", or "Remote" under this device
while it controls another. Past five others the arc becomes a grid, those
playing first, then those ready, and those away folded into one row
("Away · 3") that shows them when tapped; on a phone it runs upward from
this device, those playing lowest. The device the player controls is joined
to this one by a line whose dashes flow while it plays, and which breaks,
in red, where it is out of touch.

- **Tap a device to control it.** The player becomes its remote. Tapping
  this device stops controlling the other, leaving its music there. Tapped
  again, the one controlled shows its volume under the room; one asleep or
  gone says why it can't be controlled, or what it last played and when.
- **Drag a cover from one device to another to move the music there**, from
  where it is, this device included. The music plays on where it was until
  it has played for a second on the other device, and only then pauses
  there; the other device starts at the very moment of the song heard where
  it was, and keeps in step with it until then, so nothing is heard twice or
  missed. If it never does, as on a phone that is asleep or a browser page
  not clicked since it loaded, nothing stops, and a message says why. While
  it is on its way, an arc goes round the device it goes to, with a **×**
  that calls it off. Called off, it is paused where it was sent, and again
  if it starts there late, as an older app can once it wakes. A move takes
  the whole queue, where it is and whether it plays, in place of what the
  other device had.
- **Right-click or hold a device for its menu**, which names what each
  choice does: on another device, **Play "Song" here** (from where it
  stopped, for one that is off), **Play "Song" on it** (or **on it
  instead**, over what it plays), and **Control**, or **Stop controlling**
  for the one controlled; on this one, **Play "Song" here** or, for music
  paused there, **Bring "Song" here**, and **Stop controlling**; on one
  that is off, **Remove until it's back**; and **Cancel moving** while
  music is on its way.

Under the room is what to do ("Click a device to control it, or drag a
song onto it."; on a phone, "Tap a device to control it, or drag the song
to it"), or, while another device is controlled, its volume, and "Music you
play will play on studio-pc." while it has nothing to play. Without the
server it says "Your other devices show up when the server is reachable.",
and with no other device, "Sign in to Modulo on another device to see it
here."

**Dropping music on a device.** In a window, a song, several songs picked
together, an album, a playlist or a shortcut can be picked up from the
library, Search, Home or a collection. While it is dragged, the player bar
holds where it can go, the devices among them, and the room's devices take
it too. Dropped on a device, it plays there from its first song with
audio, in place of what that device plays, and the player says so where it
names what plays ("Started on studio-pc"), with **Undo**. With Shift held,
it is added to the end of that device's queue instead. What the player has,
dragged onto a device, moves there.

While the app controls another device, the player shows what that device
plays, at the moment heard there (its seek bar and time, the lyrics and the
visualizer all go by when that device said it was where), and everything
in it acts there: play and pause, next and previous,
seeking, the volume, the queue, shuffle and repeat. So does playing an
album, a playlist, a song or radio, or putting something next. Each shows
at once, and is put back, saying why, if the device cannot do it. The
volume is the device's too, since a phone's volume buttons are for the
phone: it is under the room, and so is this device's own when it is
tapped there and not at full, so that a phone turned down from another
device can be turned back up.

Where the music is, the player says in place of who made what plays, in
the accent, and pressed, it shows the devices: "Playing on studio-pc",
"Paused on studio-pc", "Controlling studio-pc" while it has nothing,
"Moving to studio-pc…" or "Moving to this device…", "Waiting for
studio-pc…" while it is slow to answer, and "Started from Galaxy S24" when
another device started what plays here. In the player bar, with nothing
playing here, it says what another device plays ("Galaxy S24 is playing
Lucky"), and leads to the devices to carry on with it. A phone with nothing
in its player has no mini player; a card in its place shows what another
device plays, or has paused ("Paused on Galaxy S24: Lucky"), and leads to
the devices. The **Devices** button says it too: in a window it becomes the
name of the device the music plays on, in the accent, going round while the
music moves; on a phone, where there is no room for a name, the button is
lit and marked at its corner. Pointed at, it says it in words, and so it is
told to assistive technology; with the music here, it names the other
devices playing, and how many more are ready or away.

If the device controlled drops out, the app waits for it: "Reconnecting to
studio-pc…", and after half a minute "Can't reach studio-pc", in red, with
**Stop controlling** beside it. Until you stop controlling it, or the app is
started again, nothing meant for that device plays on this one instead.

What another device asks of this one is done here without changing which
device its own player controls, except that music starting on it brings its
player back, saying so.

Devices play on their own: two can play at once, and nothing stops one
because another starts. Only moving playback pauses the device it moves
from. A device is named when it signs in, after the computer, the phone
(the name in its settings, or its maker and model), or in a browser, after
the browser; **Device name**, under This device in Settings, renames it. A
phone signed in with an earlier version of the app, as "localhost
(android)", takes its own name the next time it connects.

Some limits:

- On Android, music can move to a phone with its screen off or another
  app in front while Modulo has music of its own there, paused or
  playing, which its notification keeps going. With none, Android puts
  Modulo to sleep soon after it leaves the screen, and the room says so,
  as for a phone's browser below: keeping it awake would take a
  notification of its own, always there. Swiped away from the recent
  apps, it stops, and the phone shows as offline a minute or so later. A
  command that reaches a phone more than 15 seconds late, as it wakes, is
  not done; a long queue on a slow connection is allowed longer.
- A phone's browser puts Modulo to sleep once it is out of sight, and
  nothing can keep it awake. The room says so ("Asleep", and tapped,
  "Asleep: open Modulo on it to play there"), and sends it nothing it
  could not start until it is opened again; what it had can still play
  here. An app on a computer plays minimized as it does in sight, and so
  does a browser tab in the background once it has been clicked since it
  loaded.
- Of a very long queue, devices tell each other of the part around what
  plays, up to 2000 tracks or about 900 KB, and moving it moves that part.
- Devices with older versions of the app work with newer ones, without
  what is new: they do not answer commands, so moving to one waits on
  what it says it plays. With an older server, commands are not dated, so
  late ones are done.

This needs the server. Offline, the room shows only this device and
whichever it was controlling, and nothing is tried until the server is
back. The server keeps what each device last played, even through a
restart, until the device signs out. A device that is off, such as an old
one signed in again under another name, can be taken out of the room with
**Remove until it's back** in its menu. It stays signed in, and is back
once it connects.

## Listen parties

A **listen party** is devices of others on the server listening to what
one device plays, in step. It has its own button, by **Devices** in the
full player (on a phone, at its foot), and in the player bar where there
is room for it beside the volume or while this device is in a party; the
account menu leads to it too. It shows as the devices do, in the panel
beside the page or in the player (in a window, in its column), and
nothing opens over it. The button and the tab are the one place the
player shows the party: lit while this device keeps up with one, and
marked with how many listen to the one it hosts; pointed at, the button
says whose party it is.

**Start** makes this device the host of a party with a code of six
letters and digits, shown in two threes ("K7Q 4MD") with a button that
copies it. Whoever is given the code types it in under **Listen
together**, in either case, and joins. In place, under **Everyone can**,
the host chooses what those listening may do: **Listen** ("Only you change
the music"), **Add songs** ("They can add to the queue") or **Control**
("They can skip, pause and change the queue"), and sees who listens, and
whose device is away. **End**
ends it for everyone, and while anyone listens it asks to be pressed
again ("End for 2?").

The host can also **Share** a link to the party, which is copied as it is
made: whoever opens it listens along in a browser, without an account, and
sees what plays and what plays next, but can change nothing (see [Share
links](sharing.md)). The party's panel says how many listen by it, copies it
again, and **Stop** takes it back. It ends with the party.

Joined, this device plays what the host plays: the same queue and track,
the same moment of it, playing or paused as the host is; on each device
the seek bar, the lyrics and the visualizer keep to what is heard there,
the delay of its own audio output allowed for. Each device
compares its clock with the server's every few seconds, the host says
exactly when its sound was where it was, and the others keep within a
millisecond or so of it: a little out, a device plays up to a hundredth
faster or slower until it is in step, which isn't heard as a jump; further
out, as after the host seeks or skips, it seeks to where the host will be
once the seek is done. Joining, or the host playing on after a pause, it
starts there too. The web app does the same, as nearly as the browser says
when its sound comes out: in Chrome, within a millisecond. An app from
before keeps within a second. Songs the host adds come in without stopping
what plays. Someone coming lights up the host's button
for a moment, and is counted on it.

What a listener does to the player goes to the host's device as far as
the host allows. With **Listen**, nothing does: previous, next, shuffle,
repeat and the seek bar look it, and pressing one lights up the party's
button for a moment, which says "sam controls the music". Pausing pauses
only this device, which sits the party out until played again, when it
catches up; meanwhile the button is not lit, and the party's panel says
so. With **Add songs**, Play next and Add to queue go to the host too.
With **Control**, everything does but the volume, which is always each
device's own. **Leave** stops following; what plays plays on. Joining on
another of your devices moves you there.

A party lasts until its host ends it, signs out, or has been away for a
minute, and its code with it; the server does not keep parties through a
restart. It needs the server, and those listening need audio the server
can stream.

## The connection

Each app keeps one WebSocket open to the server,
`GET /api/v1/devices/connect`. A browser signed in by cookie may open it only
from a page of this server.

- **Devices.** An app says on it what it plays, hears what your other
  devices play, and passes commands between them. The server dates each
  command (`sent_at`), and its welcome gives the server's time (`now`), both
  in Unix milliseconds. A frame may be up to 1 MiB, and a queue up to 2000
  tracks.
- **Asleep.** An app out of sight where nothing keeps it awake sends
  `{"type": "asleep", "asleep": true}`, and `false` once back. Each new
  connection starts awake.
- **Clocks.** `clock {t}` is answered `clock {t, now, now_us}`, to compare
  clocks, `now_us` being `now` to the microsecond.
- **Starting and joining a party.** A device starts one with
  `party_start {mode}` (`host`, `add` or `everyone`, which the app calls
  Listen, Add songs and Control: what those listening may do), and as its
  host sends `party_mode {mode}` and `party_end`. Any device on the server
  joins one with `party_join {code}` (its six letters and digits, in either
  case, spaces and dashes left out) and leaves with `party_leave`. The
  welcome carries the device's `party`.
- **What the server sends.** `party` (the party: its `code`, host, mode,
  those listening as `people`, and what the host plays) to the host and
  those listening whenever it changes; `party_state` to those listening
  whenever the host says what it plays (its `position_at` is when, by the
  server's clock, and `position_at_us` the same to the microsecond, from an
  app that can tell; a device controlling another shows how far in it is by
  them too); `party_ended {reason}`; and `party_refused {reason}`
  (`no_party` for a code no party has).
- **Commands.** A listener's commands reach the host's device as far as the
  mode allows (`command_failed` `not_allowed` otherwise); the host's
  answers reach them back.
- **Links.** The host sends `party_share` to give the party a link and
  `party_unshare` to take it back (`not_host` from anyone else). The party the
  host is sent then has `link` (`{url, guests}`, `guests` being how many
  listen by it); what those listening are sent never has. The link's page and
  its own WebSocket are in [sharing.md](sharing.md#listen-party-links).

Parties are kept in memory only.
