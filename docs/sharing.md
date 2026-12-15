# Share links

Anyone signed in can make a link to a song, an album or a playlist from its
menu in the app. Whoever has the link can listen without an account, in any
browser, and download the songs: **Download** opens a menu of the song's own
file, an MP3 at 320 kbps and an Opus file at 192, each about as large as it
says, the smaller two tagged with the song's name, artist and album (the MP3
with its cover too) and made as they are sent. A link lasts a day, a week or
30 days; an administrator can also make one that does not end. On a desktop,
**Share link** opens these beside the menu; on a phone it makes a link lasting
a week. The Shared links page, from the account menu, lists your links,
changes how long each lasts, and takes them back: on a phone a link unfolds
where it is, and on a desktop it has a menu, from its "…", a click or a right
click, as the app's other rows do. Where the song playing has lyrics,
**Lyrics** shows them in place of the cover, the line sung now bright when
they are timed, and any line pressed plays the song from there; pressed again,
the cover is back. Every page names the app's icon, under `/s/_/` as all a
link needs is.

A link is `/s/` and 24 random characters: 144 bits, which cannot be guessed,
and of which the server keeps only a hash, so a copy of the database opens no
link. It opens that one song, album or playlist and nothing else: the page,
its pictures, its songs' audio (with `Range`, so seeking works) and nothing of
whose link it is. It stops working, for every request after, as soon as it
ends or is taken back, when its owner's account is disabled or deleted
(disabling takes the links back for good), when a link that does not end
belongs to someone who is no longer an administrator, and when a playlist's
owner can no longer see it. Every link that does not work shows the same page,
whatever the reason. Nothing under `/s/` may be kept by a cache on the way,
such as Cloudflare's, or indexed, and every address that asks is held to an
allowance: plenty for listening, and one guess at a link every half minute
after 20 that opened nothing. A link keeps what it shares, and its audio, as a
library does (see [persistence.md](persistence.md)). A playlist's link shows
the playlist as it is when opened.

## Routes

| Route | |
|---|---|
| `GET /s/{token}` | The page: a song's is its player; an album's or playlist's lists its songs above a player bar, with lock-screen controls. `?play=3` opens it with the third song ready. |
| `GET /s/{token}/embed` | A small player for other sites to frame, 152 pixels tall for a song and 352 for a list. Only this may be framed. |
| `GET /s/{token}/cover.jpg`, `/s/{token}/tracks/{track}/cover.jpg` | The cover, 1200 pixels, or 300 with `?size=small`, or 352 with `?size=card`, as wide as a Discord card; a playlist's is its first four albums' covers. |
| `GET /s/{token}/tracks/{track}/audio` | A song's audio, as `GET /catalog/tracks/{id}/stream` sends it with `?max_kbps=192`, whatever is asked: the server, not the visitor, holds shared songs to High (see [Lower bitrates](playback.md#lower-bitrates)). `?download=1` sends it as it is and names it "Artist - Title"; with `&format=mp3` (320 kbps, with the cover) or `&format=opus` (192 kbps), converted as it is sent, two at a time, and tagged with the catalog's title, artist and album. A format the server's ffmpeg cannot make (MP3 needs libmp3lame, Opus libopus) is 404; a song whose file is not on the server yet, 503. |
| `GET /s/{token}/tracks/{track}/download` | What Download's menu says of a song: `original` (`format`, such as FLAC, and `size_bytes`) and `formats`, those the server can make of it (none while its file is not on the server), each `format`, `label`, `kbps` and about how large, `size_bytes`. |
| `GET /s/{token}/tracks/{track}/lyrics` | A shared song's lyrics as `GET /catalog/tracks/{id}/lyrics` finds them: `lines` (each `{time_ms, text}`, with `words` where known) when they are timed, `plain`, and `instrumental`, but not where they came from. 404 for a song without; 503 while they cannot be looked up, which the page asks again after a while. |
| `GET /oembed?url=...` | oEmbed for a link of this server, as JSON only (anything else 501): a `rich` answer whose `html` frames the small player. `maxwidth` and `maxheight` are kept to. A party's link has a `link` answer: "Listen party" and the cover of what plays. |

## What other sites show

What other sites show comes from the page itself: Open Graph and Twitter's
tags, the cover's color as `theme-color`, and oEmbed. Discord draws a card
from a `discord:component-embed` the page carries: the name, who and from
where, and for a list its songs a row each, with each song's length on a
button that opens the page at that song; for a song, its cover, as wide as
the card, then Open player and Download. Discord reads only the first 3000
bytes, so a long list shows its first songs and how many more.

## Listen party links

A listen party's link (see [Listen parties](devices.md#listen-parties)) is a
link like these, kept only in memory with its party, and under the same
allowance. Its page says "Listen party" and what plays, and its card in
Discord the same; neither says whose party it is. The page keeps a live
connection, which gives it a key, and only with that key is any audio sent,
once **Listen** is pressed: the song playing, the one before it and the next
two, nothing else of the host's queue. It plays in step with the host as a
device in the party does (see [Listen parties](devices.md#listen-parties)),
comparing its clock with the server's over that connection: within a
millisecond or so, as near as the browser can tell. Beside **Listen**, how
loud: a slider and mute, kept in the browser for the next party. A phone has
none: its own buttons do it, and an iPhone lets no page set it. Up to 20
listen by one link at once; the 21st is told it is full. When the link ends,
whether the host takes it back or the party ends, pages open on it say so at
once and stop; one that could not hear it (the server restarted, say) finds
out as it connects again.

| Route | |
|---|---|
| `GET /s/{token}` | The party's page: what plays, large, and up next. |
| `GET /s/{token}/live` | A WebSocket. First `hello {key}`; then `live` whenever the host plays something else, pauses, seeks or goes away: `now` (the server's clock), `host_online`, `playing`, `position_ms` as of `position_at` (and `position_at_us`, to the microsecond, where the host's app says), and up to six `tracks` from the one playing, each `n` (its place in the queue), `id`, `title`, `artist`, `album`, `duration_ms`. `ended` when the party or its link does, then it closes with code 4000; `full` when 20 already listen (4002). Closed with 4001, it is to be opened again: whoever fell behind is let go. `clock {t}` sent to it is answered `clock {t, now, now_us}`, as on the devices' WebSocket, for the page to compare its clock with the server's; anything else sent to it is ignored. |
| `GET /s/{token}/now/audio?id={track}&g={key}` | A song of the party's as `GET /catalog/tracks/{id}/stream` sends it with `?max_kbps=192`, whatever is asked, with `Range`: 403 without a key, 404 for a song not playing now or next. |
| `GET /s/{token}/cover.jpg`, `/s/{token}/now/cover.jpg?id={track}` | The cover of what plays, or of a song playing or up next; `?size=small` as above. |
| `GET /s/{token}/now/lyrics?id={track}&g={key}` | The lyrics of a song playing or up next, as for a shared song: 403 without a key, 503 for a song not yet added. The page asks again after either, at once with a new key. |
