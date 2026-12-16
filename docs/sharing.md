# Share links

## Creating and managing links

A signed-in listener can create a public link to any accessible song,
album or playlist. The link creator and playlist owner can be different
people. Anyone with the URL can play music and download available files
without signing in. A playlist link reflects edits when reopened.

**Share link** offers one, seven or 30 days on desktop. Phone links
default to seven days. Administrators can choose **Forever**. In the
account menu, **Shared links** lists active links. Administrators can
switch from **Mine** to **Everyone** to see creators, change expiration
or revoke links. The [API](api.md#public-links) returns the full URL only
at creation.

## Access checks

Each `/s/` token contains 24 random characters (144 bits). The server
stores a hash. Every request checks the token and the requested item.
Expired, revoked and inaccessible links show the same unavailable page.

- Disabling or deleting the creator revokes links. Re-enabling the
  account does not restore them. Indefinite links require the creator
  to remain an administrator.
- Playlist links require the creator to retain access. A signed-in
  user who [follows the playlist](catalog.md#adding-a-share-link) keeps
  that access after expiration until they leave or the owner removes it.
  Revocation cannot recall files already downloaded.
- An active link [protects the shared audio](persistence.md). Responses
  under `/s/` instruct intermediaries to avoid caching and indexing.
  Requests are rate limited by address. After 20 misses, the allowance
  for unsuccessful lookups replenishes by one every 30 seconds.

## Routes

| Request | Result |
|---|---|
| `GET /s/_/{file}` | Static assets for public players. |
| `GET /s/{token}` | Player or track list. `?play=3` selects the third song. |
| `GET /s/{token}/embed` | Embeddable player, 152 pixels high for a song or 352 for a list. Only this player allows framing. |
| `GET /s/{token}/cover.jpg` and `GET /s/{token}/tracks/{track}/cover.jpg` | Cover at 1200 pixels, 300 for `?size=small` or 352 for `?size=card`. Playlist covers use the first four albums. |
| `GET /s/{token}/tracks/{track}/audio` | Playback with the server's High target (`max_kbps=192`). [Conversion exceptions](playback.md#lower-bitrates) apply. |
| `GET /s/{token}/tracks/{track}/download` | Reports `original` format and byte size plus possible `formats` with labels, bitrate and estimated `size_bytes`. |
| `GET /s/{token}/tracks/{track}/lyrics` | Timed lines and available words, plain text or instrumental status. Omits source. Missing lyrics return 404, temporary failures 503. |
| `GET /oembed?url=...` | JSON for same-server links. Returns a rich player within `maxwidth` and `maxheight`, or a link and cover for a party. Other formats return 501. |

## Downloads

Append `?download=1` to the **audio** route for the original file.
Add `&format=mp3` for 320 kbps MP3 with cover (libmp3lame) or
`&format=opus` for 192 kbps Opus (libopus). The server converts up to two
files concurrently and adds title, artist and album tags. An unavailable
encoder returns 404. A missing source file returns 503.

## Previews

Pages include Open Graph, Twitter and oEmbed metadata. Discord may show
a cover, controls or a shortened track list. Sending a link to another
service can give its preview generator access to the shared content.

## Listen party links

[Party links](devices.md#listen-parties) live in memory and expire when
revoked, when the party ends or when the server restarts. **Stop** removes
guest access. **End** closes the party for everyone. Each link supports
20 simultaneous listeners.

`GET /s/{token}` opens the guest page. `GET /s/{token}/live` establishes
a WebSocket. The initial `hello` supplies a key for media requests.
Guests select **Listen** to start. Volume stays local.

- `live` reports `now`, `host_online`, `playing`, `position_ms`,
  `position_at` and available `position_at_us`. Up to six `tracks` starting
  with the current song provide queue position `n`, `id`, `title`,
  `artist`, `album` and `duration_ms`.
- `clock` echoes `t` with `now` and `now_us`. The player adjusts timing
  using this offset. Network delay and output latency can affect sync.
- Close code 4000 follows `ended`, 4002 follows `full` and 4001 tells a
  lagging guest to reconnect for a new key.

The playable window covers the previous song, the current song and the
next two. The displayed queue can be longer.

| Request | Result |
|---|---|
| `GET /s/{token}/now/audio?id={track}&g={key}` | High playback target with range support. Missing key returns 403, out-of-window track 404. |
| `GET /s/{token}/cover.jpg` and `GET /s/{token}/now/cover.jpg?id={track}` | Current or requested cover. Supports `?size=small`. |
| `GET /s/{token}/now/lyrics?id={track}&g={key}` | Missing key returns 403. A pending track returns 503. Retry after obtaining a new key or waiting for the track. |
