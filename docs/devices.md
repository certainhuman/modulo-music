# Devices and listen parties

Every device signed in to an account can see and control the others, and
devices of different accounts can listen together in step.

## Playing on other devices

Every device signed in as you tells the server what it plays, and hears what
your other devices play. **Devices** is by the volume in the player bar, at
the foot of the full player on a phone (and on the mini player while it
controls another device), and in the account menu. The devices are part of the
player, and nothing opens over it to show them: in a window they are a panel
beside the page, like Up next and Lyrics, or the column of the full-screen
player where the window is too narrow for the one beside the page; on a phone
they show in the full player, in the cover's place, at its foot where a thumb
reaches them, and the mini player's button opens the player on them. What is
chosen happens with the list still there, which shows it happening.

Each device is a row: its name, and what it plays, with bars that move
while it does. This device is first, then the others that are on, by name,
then those that are off but have something to carry on with ("The Tourist ·
2 hours ago"). At the end of a row is what tapping it does, and beside
that, in a word or two, the other thing it offers, which says the rest
when pointed at.

- **Move to it**: tapping a device moves the music to it, from where it is,
  and the player becomes its remote. The music plays on where it was until it
  has played for a second on the other device, and only then pauses there; the
  other device starts at the very moment of the song heard where it was, and
  keeps in step with it until then, so nothing is heard twice or missed. If it
  never does, as on a phone that is asleep or a browser page not clicked since
  it loaded, nothing stops, and a message says why. While it is on its way,
  **Cancel** calls it off. Called off, it is paused where it was sent, and
  again if it starts there late, as an older app can once it wakes.
- **Control**: a device playing something of its own is only controlled
  when tapped, and nothing stops, on either. **Move to it**, beside that,
  is how to play over it on purpose. Paused music moves paused, and only
  onto a device with nothing of its own; otherwise that device is
  controlled.
- **Bring here**, on this device, brings the music back from where it has
  got to; **Switch back** leaves the music where it is.
- **Play here**, on another device, plays on here with what that one has,
  also one that is off. Listening on your phone, open Modulo on the
  computer and carry on: while nothing plays on it, the computer's player
  bar says what the phone is playing, under "Nothing playing", and that
  shows the devices. A phone with nothing in its player has no mini
  player; a card in its place shows what another device plays, or has
  paused, and where, and leads to the devices, which its player, with
  nothing in it, lists.

While the app controls another device, the player shows what that device
plays, at the moment heard there (its seek bar and time, the lyrics and the
visualizer all go by when that device said it was where), and everything
in it acts there: play and pause, next and previous,
seeking, the volume, the queue, shuffle and repeat. So does playing an
album, a playlist, a song or radio, or putting something next. Each shows
at once, and is put back, saying why, if the device cannot do it. Where
the music is, the player says only with its **Devices** button, never in
words of its own: lit while another device plays it, waiting while the
music moves or the device is reconnecting or slow to answer, and broken
off, in red, once it can't be reached. Pointed at, the button says it
("Playing on studio-pc", "Moving to studio-pc…", "Waiting for
studio-pc…"), and so it is told to assistive technology. The volume
is the device's too, since a phone's volume buttons are for the phone: on
a phone it is on the device's row in the list, as is the phone's own
whenever that is not full, so that a phone turned down from another device
can be turned back up.

If either device drops out, the app waits for it: "Reconnecting to
studio-pc…", and after half a minute "Can't reach studio-pc", on the
**Devices** button. Until you choose **Switch back** on this device in the
list, or the app is started again, nothing meant for that device plays on
this one instead.

A device being controlled says who by, in passing: "Galaxy S24 started playing
here". What another device asks of it is done there without changing which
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
  Modulo to sleep soon after it leaves the screen, and the list says so,
  as for a phone's browser below: keeping it awake would take a
  notification of its own, always there. Swiped away from the recent
  apps, it stops, and the phone shows as offline a minute or so later. A
  command that reaches a phone more than 15 seconds late, as it wakes, is
  not done; a long queue on a slow connection is allowed longer.
- A phone's browser puts Modulo to sleep once it is out of sight, and
  nothing can keep it awake. The list says so ("Asleep · open Modulo on
  it"), and sends it nothing it could not start until it is opened again;
  what it had can still play here. An app on a computer plays minimized
  as it does in sight, and so does a browser tab in the background once
  it has been clicked since it loaded.
- Of a very long queue, devices tell each other of the part around what
  plays, up to 2000 tracks or about 900 KB, and moving it moves that part.
- Devices with older versions of the app work with newer ones, without
  what is new: they do not answer commands, so moving to one waits on
  what it says it plays. With an older server, commands are not dated, so
  late ones are done.

This needs the server. Offline, the list shows only this device and
whichever it was controlling, and nothing is tried until the server is
back. The server keeps what each device last played, even through a
restart, until the device signs out. A device that is off, such as an old
one signed in again under another name, can be taken off the list with the
**×** at the end of its row. It stays signed in, and is listed again once
it connects.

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
together**, in either case, and joins. In place, the host chooses who
besides them may change the music (**Only me**, **Add songs** or
**Everyone**), and sees who listens, and whose device is away. **End**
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
the host allows. With **Only me**, nothing does: previous, next, shuffle,
repeat and the seek bar look it, and pressing one lights up the party's
button for a moment, which says "sam controls the music". Pausing pauses
only this device, which sits the party out until played again, when it
catches up; meanwhile the button is not lit, and the party's panel says
so. With **Add songs**, Play next and Add to queue go to the host too.
With **Everyone**, everything does but the volume, which is always each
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
  `party_start {mode}` (`host`, `add` or `everyone`: who besides the host
  may change the music), and as its host sends `party_mode {mode}` and
  `party_end`. Any device on the server joins one with `party_join {code}`
  (its six letters and digits, in either case, spaces and dashes left out)
  and leaves with `party_leave`. The welcome carries the device's `party`.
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
