# HTTP API

Use `/api/v1` as the base path, for example `http://127.0.0.1:4650/api/v1`.
The public health check (`GET /health`) reports server and core versions
at the site root. [Public share pages](sharing.md) also use separate routes.

Send JSON bodies with `Content-Type: application/json`. Unless a route is
public, include `Authorization: Bearer <token>` or use a [browser session](server.md#web-app).
IDs are UUIDs unless otherwise specified. Catalog IDs and MusicBrainz IDs
identify different records. When present, `artist` preserves the printed credit.
Each entry in `artists` includes the credited `name`, following `join_phrase`
and available `musicbrainz_id`. Catalog credits also include `artist_id`.

API errors have a machine-readable code and a message. For example, a
request without a valid session can return HTTP 401.

```json
{"error":{"code":"unauthorized","message":"sign in to use this server"}}
```

An unknown route returns 404 `not_found`. A 409 indicates a conflict such
as `username_taken`. On 429, wait for `Retry-After` before retrying. A 503
can identify a temporary upstream failure, such as `musicbrainz_busy` after
the server retries a busy MusicBrainz service up to nine times.

## Authentication and capabilities

`GET /setup` is public and returns a boolean `needs_setup`. When true,
`POST /setup` creates the first administrator and signs them in. This works
only once. For an existing account use `POST /auth/sign-in`. Both public
POST routes accept the same body.

```json
{"username":"listener","password":"example-only","device_name":"Kitchen"}
```

| Field | Type | Use |
|---|---|---|
| `username`, `password` | string | Required credentials |
| `device_name` | string | Optional device label |
| `cookie` | boolean | Optional, defaults to false |

Use your own credentials. A new password needs at least eight characters.
The response contains `user` and `token`. With `"cookie":true`, the server
sets a session cookie and returns only `user`. Send `X-Modulo-Client: web`
when requesting a cookie and on state changes authenticated by cookie.

| Request | Result |
|---|---|
| `GET /auth/me` | Returns the current account. |
| `POST /auth/sign-out` | Ends this session. |
| `POST /auth/password` | Changes your password. Send strings `current_password` and `new_password`. |
| `GET /capabilities` | Returns feature flags. Check these before using optional features. |

`streaming` and `upgrades` describe audio sources. `song_pages` enables
`GET /me/songs/page` and `top_songs` adds `order=plays`. `play_details`
covers play updates, extra fields and skips. `imports`, `listening` and
`years` cover imports, listening summaries (including `heard`) and annual reviews.
`changes` means the devices WebSocket tells each device of
[library changes](devices.md#library-changes) made elsewhere, and of those
it missed.

## Devices

| Request | Result |
|---|---|
| `GET /devices` | Lists online devices and devices with saved playback state. `this_device` identifies the caller. |
| `PUT /devices/this` | Renames this device. Send `{"name":"Kitchen"}`. |
| `GET /devices/connect` | Opens the [WebSocket](devices.md#the-connection) for playback state, commands, parties and library changes. |
| `DELETE /devices/{id}` | Forgets an offline device's state and ends its party. The session stays valid. Returns 409 `device_online` for an online device or 404 for another account's device. |

Each device includes `id`, `name`, `platform`, `online` and `updated_ms_ago`.
`asleep` appears when an online device cannot start remote playback.
`state` includes the queue, index, `position_ms`, `playing` and any playback
error. Removal sends `device_removed` with reason `removed`.

## Account administration

These routes require an administrator. Account records include `id`,
`username`, `is_admin`, `disabled`, `created_at`, `last_seen_at` (accurate
to about five minutes) and `devices` (signed-in device count).

| Request | Effect |
|---|---|
| `GET /users` | Lists accounts. |
| `POST /users` | Creates an account. Send strings `username` and `password` and optional boolean `is_admin` (default false). |
| `PATCH /users/{id}` | Updates either or both booleans `is_admin` and `disabled`. Disabling ends all sessions. Returns the updated record or 409 `cannot_change_self`. |
| `PUT /users/{id}/username` | Trims and updates `username`, including your own. Keeps sessions. Returns the updated record or 409 `username_taken` for a case-insensitive match. |
| `POST /users/{id}/password` | Sets `new_password` and signs the user out everywhere. Returns 409 `cannot_reset_self` for your account. |
| `DELETE /users/{id}` | Deletes the account. Returns 409 `cannot_delete_self` for your account. |

## Server administration

All `/admin` routes require an administrator. See [Administration](server.md#administration).

### Status and storage

| Request | Result |
|---|---|
| `GET /admin/status` | Returns `server_version`, `core_version`, `uptime_seconds`, `library` counts (albums, tracks, tracks with audio), `scan`, `loudness`, `queues` and `youtube_music`. Suitable for polling every few seconds. |
| `GET /admin/tools` | Runs yt-dlp and ffmpeg. Returns `checked_at` and each tool's version and state (`ready`, `not_set`, `not_found` or `failed`). Cached for five minutes. Use `?refresh=true` to retest. |
| `GET /admin/storage` | Reports `database_bytes`, `fetched_bytes` (including `cached_audio_bytes`), `pictures_bytes`, `streaming_bytes` and `music_bytes` from the last scan (nullable). Cached for a minute. Use `?refresh=true` to recount. |
| `GET /admin/failures` | Returns up to 20 unresolved fetch and upgrade failures. Each item has `kind`, `title`, nullable `artist`, redacted `error` and `failed_at`. Requester names are omitted. |
| `GET /admin/limits` | Returns `stream_keep_hours` (6), `popular_keep_days` (30), `stream_budget_gb` (20) and `picture_budget_gb` (2). Parentheses give defaults. |
| `PUT /admin/limits` | Send all four integers. Allowed ranges are 1–168 hours, 1–365 days and 1–2,000 GB per budget. Returns the saved limits and schedules [cleanup](persistence.md). |

`queues.fill` and `queues.upgrade` report `waiting` and `running` counts.
`youtube_music` reports `enabled` and separate `streams` and `searches`
results (null without direct requests). Each has `resting_seconds` and
`state` (`untried`, `answering`, `unreachable`, `refusing` or `resting`).
Storage also lists `disks` with `holds`, `free_bytes`, `total_bytes` and
`low` (under 5 GiB free).

### Addresses and sources

| Request | Effect |
|---|---|
| `GET /admin/contact` | Returns the saved `value`, `environment` fallback, effective `in_use`, `from` (`administration`, `environment` or null) and outgoing `user_agent`. |
| `PUT /admin/contact` | Requires `contact`. The trimmed string allows up to 200 characters and no control characters. |
| `GET /admin/public-address` | Returns `value`, `environment` and `in_use` for share links. |
| `PUT /admin/public-address` | Send `{"address":"https://music.example.org"}`. Use the origin only. |
| `GET /admin/sources` | Lists audio sources with `enabled`, `available`, `unavailable_reason`, `lane` (`fill` or `upgrade`) and settings. Secrets expose only `is_set`. |
| `PUT /admin/sources/{key}` | Send `enabled`, `settings` or both. Settings map keys to strings or null. Omitted settings stay unchanged. |
| `PUT /admin/sources/order` | Send `keys` as an array containing each source key once. |
| `POST /admin/sources/{key}/check` | Tests the current configuration and returns `ok` and `message`. |
| `GET /admin/metadata` | Lists services in order with `key`, `name`, `purpose`, `about`, `optional`, `enabled`, `address` and `fields` with defaults in `fallback`. Wikimedia has a fixed endpoint and a null address. |
| `PUT /admin/metadata/{key}` | Same shape as audio settings. Supports HTTP(S) `url` where configurable and MusicBrainz `per_second` (integer ≥1). Public MusicBrainz stays limited to one request per second. Disabling it returns 400. |
| `POST /admin/metadata/{key}/check` | Tests a service even if disabled. Returns `ok` and `message`. |

Contact and address updates return the effective configuration. An empty
string or null restores the environment fallback. Changes persist in the
database and apply without a restart.

## Metadata and links

### Search and previews

For [search](catalog.md#search), pass a URL-encoded `q`. MusicBrainz
searches accept `limit` (default 20, maximum 100).

| Request | Result |
|---|---|
| `GET /metadata/artists?q=` | Matching MusicBrainz artists. |
| `GET /metadata/artists/{id}` | Artist details (`kind`, `country`, `begin`, `end`), `catalog_id`, `following`, up to 300 `releases` newest first and up to ten `popular` tracks on this server. Release groups include `kind`, `secondary_kinds` and any catalog ID. Cached for an hour. |
| `GET /metadata/albums?q=` | Ranked release groups with any `catalog_id`, plus up to eight additional `youtube_music_albums` with `link`, `title`, `artist`, `kind`, `year` and `picture`. |
| `GET /metadata/albums/{id}` | Previews the edition that import would select. Returns `catalog_id` if present and ordered `tracks` with recording `musicbrainz_id`, `disc` and `position`. Prepares the first stream. |
| `GET /metadata/tracks?q=` | Ranked recordings with the `album` to import and any catalog `track_id`. Up to eight extra `youtube_music` results include `video_id`, `title`, `artist`, `album`, `album_link`, `duration_ms`, `official`, `picture`, `track_id` and `catalog_album_id`. |
| `GET /metadata/playlists?q=` | YouTube Music `items` and `partial`. Items include `link`, `title`, `owner`, `featured`, `songs`, `views` and `picture`. Returns 409 `youtube_music_off` or 503 `youtube_music_unavailable` if disabled or unreachable. |

### Import from a link

`POST /links/preview` reads a page without saving it. Use the URL from a
search result or a [supported link](catalog.md#adding-from-a-link).

```json
{"url":"https://music.youtube.com/watch?v=VIDEO_ID"}
```

The response includes `url`, `title`, `artist`, `kind`, `year`, `picture`
and `tracks`. Each track has `position`, `title`, `artist`, `duration_ms`,
`source` and any individual picture. The server reuses a preview for ten
minutes. Errors include 400 for an unsupported site, 409 `links_unavailable`
without yt-dlp and 503 `link_unreadable` when retrieval fails.

- `POST /links` takes `url` and optional boolean `library` (default true).
  Returns `album_id` and `tracks` with a source video ID or URL. Set
  `library` to false to add only to the catalog.
- `POST /links/playlist` takes `url` and optional boolean `save` (default
  true). Returns `playlist` (null if unsaved) and `tracks` in page order,
  including duplicates. External playlists become a new playlist you own.

[Same-server share links](catalog.md#adding-a-share-link) bypass yt-dlp.
The preview adds `shared` with `kind`, `id`, `album_id`, `covers` and
`tracks`. A 409 can mean `share_link_ended`, `share_link_elsewhere` or
`share_link_party`. Use `/links` for an album or a song with an album
(empty track sources). Use `/links/playlist` to follow the original
playlist. Mismatched types and songs without an album return 400.

### Pictures

| Request | Result |
|---|---|
| `GET /art/remote?url=` | Proxies a YouTube, YouTube Music, Bandcamp or SoundCloud picture. Other hosts return 404 `no_art`. |
| `GET /art/release-groups/{id}?size=` | Release group cover, size 250, 500 (default) or 1200. Returns 404 `no_art` if missing or 503 `art_unavailable` on retrieval failure. |
| `GET /catalog/albums/{id}/art?size=` | Same sizes for a catalog cover from a release group, edition, local file or external page. |
| `GET /art/artists/{id}?size=` | Artist photo (250, 500 or 960 pixels). Decode the percent-encoded `X-Modulo-Credit` for attribution. |

## Catalog

Album and artist lists take `offset` (default 0) and `limit` (default 100,
maximum 500). Use catalog IDs in paths. Imports take a UUID string in
`musicbrainz_id`. Reimporting updates the existing record.

| Request | Effect |
|---|---|
| `GET /catalog/albums` | Lists albums. |
| `GET /catalog/albums/{id}` | Returns an album with its tracks. |
| `POST /catalog/albums` | Imports a release group and adds the album to your library. |
| `POST /catalog/albums/{id}/refresh` | [Rereads the original source](catalog.md#refreshing-an-album). Returns `album`, `refreshed`, `problems` and `added`. |
| `GET /catalog/artists` | Lists artists. |
| `GET /catalog/artists/{id}` | Returns an artist with their albums. |
| `GET /catalog/artists/{id}/youtube-music` | Uses the artist's YouTube tracks to find their page. Returns `catalog_id`, `name`, `page`, `picture`, `following`, `releases` and `popular`. Without a match, `page` is null and `releases` is empty. Cached for an hour. Direct request failures return 503 `youtube_music_unavailable`. |
| `GET /catalog/tracks/{id}` | Returns the track and its renditions (audio files). |
| `POST /catalog/tracks` | Imports one recording. |
| `POST /library/scan` | Starts a background music folder scan. Administrator only. |
| `GET /library/scan` | Reports scan activity, last result and unreadable files. Administrator only. |
| `GET /library/loudness` | Reports measured, waiting and failed rendition counts. `levels` gives corresponding counts for frequency analysis, including outdated results in the waiting count. |

### Tracks and renditions

A catalog track has `id`, `title`, `artists`, nullable `musicbrainz_id`
and `duration_ms`, and a `renditions` array ordered by quality. An empty
array means no stored file. The track may still support online playback.
A listed track adds a nullable `album` and can include `release_group`
for a standalone song.

Each rendition has its own `id`, `provider`, `codec`, `lossless` flag and
`levels` readiness flag. Technical fields can be null — `bitrate_kbps`,
`sample_rate_hz`, `bit_depth`, `channels`, `duration_ms`, `size_bytes`,
`loudness_lufs` and `true_peak_dbtp`. Use the rendition ID to select a
specific file for streaming or level data.

### Fetches

| Request | Effect |
|---|---|
| `POST /catalog/albums/{id}/fetch` | Queues tracks without audio. |
| `GET /catalog/albums/{id}/fetch` | Returns `available` and queued, running or failed tracks with errors and `finished_at`. |
| `POST /playlists/{id}/fetch` | Queues missing audio for an accessible playlist. Returns 404 if inaccessible. |
| `GET /playlists/{id}/fetch` | Returns fetch status in playlist order. |

### Upgrades

| Request | Effect |
|---|---|
| `POST /catalog/tracks/{id}/upgrade` | Starts a background search. Returns 409 `upgrades_disabled` without an upgrade source. |
| `GET /catalog/tracks/{id}/upgrade` | Returns `current` audio, latest request details and ranked `offers` with `better` and `chosen` flags. |
| `POST /catalog/tracks/{id}/upgrade/choose` | Send the offer's `source` and opaque `id`. Manual selection bypasses quality and duration checks. Returns 409 `upgrade_in_progress` while busy. |
| `POST /catalog/tracks/{id}/upgrade/stop` | Requester or administrator only (otherwise 403 `not_allowed`). Cancels pending work or stops retrieval, waits up to five seconds and returns status. Repeating is safe. |
| `GET /catalog/albums/{id}/upgrade` | Reports track states, errors, stages and completion times. |
| `POST /catalog/albums/{id}/upgrade` | Requests upgrades for the album's tracks. |
| `GET /upgrades` | Lists your pending and active upgrades and those completed in the past seven days. Returns `available` and up to 100 tracks, latest request per track, newest first. |

Each `upgrade` reports `state` (`queued`, `running`, `done`, `failed` or
`stopped`), `error`, [stage](sources.md#upgrades), `can_stop`, `requested_at`
and `finished_at` (Unix seconds), `replaced` quality and `tried`. Each
rejected copy includes `source`, `source_name`, `title`, `quality`,
`size_bytes`, `detail` and `reason`. Stopped jobs do not appear as failures.

## Playback

### Streams

`GET /catalog/tracks/{id}/stream` returns the best rendition. Select a
specific file with `?rendition=<id>` (404 if missing). Stored files support
`Range` and identify the file in `X-Modulo-Rendition`. An online stream
for a track without audio sets `X-Modulo-Streamed: true` and can fail
with 503 `stream_failed`. See [streaming](playback.md#streaming) for
range limits.

All stream routes accept `max_kbps`. Eligible files convert to Opus
(`audio/webm`) at 96 kbps below 192, otherwise 192 kbps.
`X-Modulo-Kbps` reports the target. See [conversion and fallback](playback.md#lower-bitrates).

| Request | Effect |
|---|---|
| `POST /listen` | Send a recording's `musicbrainz_id`. Returns its catalog track, creating a standalone song if needed. |
| `GET /listen/{recording}/stream` | Resolves the recording as above and streams it. |
| `GET /listen/{recording}/ready` | Tests availability and prepares an online stream without importing. Returns 204, 503 `stream_failed` or 404 `no_audio`. |
| `GET /listen/{recording}/next?album=` | Pass the release group ID. Returns subsequent songs in `items` with `musicbrainz_id`, `title`, `artist`, `artists` and `duration_ms`. |
| `POST /listen/link` | Send `page` (preview URL) and `source` (one preview track). Resolves only that track. Returns 400 if absent from the page. |
| `GET /listen/link/stream?page=&source=` | Resolves and streams one song from a link. |

### Lyrics

`GET /catalog/tracks/{id}/lyrics` returns `plain` text, `instrumental`,
`source` (`file`, `tags` or `lrclib`) and timed `lines` when available.
Each line has `time_ms` and `text` (empty during pauses). Optional `words`
use the same fields and concatenate to the line text. Errors include
404 `no_lyrics` and 503 `lyrics_unavailable`.

### Levels

`GET /catalog/tracks/{id}/levels` selects the best rendition, a specific
`?rendition=<id>` or an online stream. Check the version in the binary
header. Multibyte values use little-endian order.

| Byte offset | Type | Meaning |
|---|---|---|
| 0 | 4 ASCII bytes | `MLVL` |
| 4 | u8 | Version |
| 5 | u8 | Bands per frame |
| 6 | u16 | Frame length in milliseconds |
| 8 | u32 | Frame count |
| 12 | u8 array | Frames in time order, lowest band first (40 Hz to 16 kHz) |

- Default format 1 (`application/octet-stream`) has 16 bands every 50 ms.
  Each band spans its own floor (0) to its track peak (255). Frame *k*
  centers on (*k* + 0.5) times the frame length.
- `?format=2` (`application/vnd.modulo.levels`) has 32 bands every 20 ms.
  Each value represents a frame peak. A full-scale sine gives 255, with
  each step down worth 0.375 dB. After the first frame, add each byte to
  the previous value for that band modulo 256. Supports HTTP compression.

`X-Modulo-Rendition` or `X-Modulo-Levels-Source` identifies the source.
Complete responses support `ETag` and 304. Older analysis can yield
format 1. Requesting format 2 prioritizes reanalysis. A 404 with
`levels_pending` means retry later, while `no_levels` indicates failure.

For an incomplete download, `?partial=true` allows 200 with the available
frames, `X-Modulo-Levels-Partial: true`, `Cache-Control: no-store` and no
`ETag`. Poll again for the rest. See [analysis](playback.md#loudness-and-levels).

### Recommendations and radio

`GET /recommendations` returns nonempty `sections` with `kind`, `title`
and `albums`. Kinds include `jump_back_in`, `new_releases`, `your_artists`,
`similar_artists` and `artists_to_try`. The last adds
`artists` with `musicbrainz_id`, `name` and `catalog_id`. Albums include
available catalog and MusicBrainz IDs and the release date for new releases.
In `jump_back_in`, albums include `last_played` in Unix milliseconds.
When YouTube playback is available, its optional `songs` array includes
imported songs without a catalog album, with `video_id`, `title`,
`artist`, `last_played`, and nullable `album`, `duration_ms` and `track_id`.

`POST /radio` requests a batch without adding songs to your library.
`count` defaults to 25 (1–50). Optional `exclude` accepts up to 500
catalog track or MusicBrainz recording UUIDs; other recordings of
[the same songs](catalog.md#radio), by ISRC or by title, artist and
length, are left out too.

```json
{"seed":{"kind":"track","id":"12345678-1234-4123-8123-123456789abc"},"count":10,"exclude":[]}
```

| `seed.kind` | Other seed fields |
|---|---|
| `track`, `album`, `playlist` | Catalog track, album or accessible playlist `id` |
| `recording` | MusicBrainz recording `id` |
| `artist` | Catalog `id` or `musicbrainz_id` |
| `recent` | Array `ids` of track or recording UUIDs, oldest first |

Each response item in `items` has `kind`. A `track` item contains `track`.
An `upcoming` item includes recording fields directly and a nullable
`album` with `musicbrainz_id`, `title` and optional `catalog_id`.
Append `?radio=true` to the track or recording stream URL for radio
playback. Invalid limits return 400, an unavailable playlist returns 404
and radio service failure returns 503 `radio_unavailable`.

## Personal library

| Request | Effect |
|---|---|
| `GET /me/albums` | All saved albums, newest first, with `added_at` in Unix seconds. |
| `PUT /me/albums/{id}` | Saves a catalog album. |
| `DELETE /me/albums/{id}` | Removes it from your library. See [retention](persistence.md). |
| `GET /me/songs` | All tracks from saved albums, newest album first, in album order, with `added_at` and library `version`. |
| `GET /me/songs/page` | Returns a filtered page as described below. |
| `GET /me/artists` | Credited and followed artists by name with album counts and `following`. |
| `PUT /me/artists/{id}` | Follows a catalog artist. |
| `DELETE /me/artists/{id}` | Unfollows the artist. |
| `POST /me/artists` | Send `musicbrainz_id` to import if needed and follow. Returns catalog `id`. |
| `GET /favorites` | Favorite tracks and albums they appear on, newest favorite first. |
| `PUT /favorites/{track_id}` | Marks a favorite. |
| `DELETE /favorites/{track_id}` | Removes the favorite. |
| `GET /me/pins` | Returns ordered sidebar pins. Before the first edit this is `{"items":[{"kind":"favorites"}]}`. |
| `PUT /me/pins` | Replaces the list in order. Keeps the first occurrence of each pin. Send `{"items":[]}` to clear it. Returns 204, 400 above 500 distinct pins or 404 for a missing target. |

Pins with `kind` of `album`, `artist`, `playlist` or `collection` require a
UUID `id`. The `favorites` pin has no ID.

Song pages accept `offset` and `limit` (default 100, maximum 500). Every
word in `q` must match title, artist or album, ignoring case. `order`
accepts `added` (default), `title`, `artist`, `album` (ignore leading
“The ”) or `plays`. The last includes imported plays, sorts ties by
most recent play and lists unplayed songs in added order. Responses
include `items`, `offset`, `total` matches, `library_total` before filtering
and `version`. Refetch pages when library changes invalidate their offsets.

## Listening

### Record and update a play

`POST /plays` accepts up to 500 `plays` and 500 `skips`. Either array can
be omitted. Use Unix milliseconds for `played_at` and `started_at`.
Report a play when it [counts](listening.md), then send the same track
and start time again with the final duration and ending.

```json
{"plays":[{"track_id":"12345678-1234-4123-8123-123456789abc","played_at":1760000000000,"listened_ms":90000}]}
```

```json
{"plays":[{"track_id":"12345678-1234-4123-8123-123456789abc","played_at":1760000000000,"listened_ms":180000,"ended":"finished"}]}
```

A retry fills missing details and keeps the longest duration. The response
counts new plays (`recorded`), enriched plays (`updated`) and new `skips`.
The server skips missing tracks, negative durations and timestamps more
than a day ahead. It ignores unrecognized details.

| Field | Meaning |
|---|---|
| `track_id`, `listened_ms` | Track UUID and listening duration in milliseconds. Skips use `started_at` in place of `played_at`. |
| `utc_offset_min` | Optional signed minutes east of UTC at playback. |
| `source`, `source_id` | Optional origin (`album`, `playlist`, `collection`, `favorites`, `artist`, `link` or `radio`) and associated ID. |
| `ended`, `album_id`, `party` | Optional play details only. Ending is `finished`, `skipped` or `stopped`. Party role is `host` or `member`. The server also records the reporting device's name and type. |

### History and summaries

| Request | Result |
|---|---|
| `GET /plays/recent` | Latest plays with albums, newest first. `limit` defaults to 50, maximum 500. |
| `GET /catalog/tracks/{id}/heard` | `plays`, `first_played` and `last_played` including imports. Times are Unix milliseconds or null if unplayed. Unknown tracks return 404. |
| `GET /catalog/albums/{id}/heard` | Same totals plus played `tracks` with `track_id` and `plays` in album order. |
| `GET /catalog/artists/{id}/heard` | Same totals for credited songs plus `top` five tracks with counts, empty until five distinct songs qualify. |
| `GET /me/listening` | `window=4w` (default) gives 28 daily bars. `6m` gives 26 weekly bars ending today. Other values return 400. |
| `GET /me/listening/days/{day}` | Use `YYYY-MM-DD` and `days=1` (default) or `7`. Returns `from`, `days`, `listened_ms`, `estimated`, `plays` and up to six top `albums`. Invalid dates or intervals return 400. |

For summaries and years, `utc_offset_min` (default 0) defines today and
dates plays without an offset. The summary includes `window`, inclusive
`from` and `to` dates, `listened_ms`, `estimated`, distinct `songs` and
`artists` and `bars`. Each bar has `from`, `days`, `listened_ms`, `plays`
and a nullable top `album`.

Each ranking has up to ten entries by `plays`. `songs_top` includes
`title`, `artist`, nullable `track` and recording ID `recording`.
`artists_top` includes `name`, `artist_id` and `musicbrainz_id`.
`albums_top` includes `title`, `artist`, `album_id` and `release_group`.
Missing identifiers are null.

### Annual reviews

`GET /me/years` lists eligible years newest first with `year` and `seen`.
`GET /me/years/{year}` returns 404 until December 1 local time or if the
year has fewer than 20 plays. The [review](listening.md#listening-statistics)
runs from the previous December through November.

| Field | Contents |
|---|---|
| `year`, `total` | Review year and `listened_ms`, `estimated`, `plays`, `songs`, `artists`, active `days` and `days_in_year`. |
| `calendar`, `streak` | One digit per day from 0 (silent) to 4 (busiest). Longest run with `days`, `from` and `to` if at least three days. |
| `top_song` | `song`, `first_played`, monthly counts in `months` starting in December and `peak_month` (January = 1). |
| `songs`, `artists`, `albums`, `top_album_through` | Up to five per ranking, artists with `listened_ms`, plus complete plays of the top album. |
| `months`, `clock`, `weekdays` | Twelve pairs of `listened_ms` and `album`, plays by local start hour and listening time by weekday starting Monday. |
| `biggest_day` | `day`, `listened_ms`, `plays`, `first` and `last` with title and time, up to three `albums` and `blocks` with `from_min`, `to_min` and `album`. Minutes can exceed 1440 past midnight. |
| `new` | First-time artist and song counts, `stuck` (top new artist, first play and monthly counts) and up to four more in `also`. Requires earlier history. |
| `how` | `sources` and `platforms` with percentage shares of known plays, plus `party_ms`. Platforms are phone, computer, tablet, web and other. |
| `playlist` | `songs`, `duration_ms` and nullable `playlist_id`. |

Fields such as `streak`, `top_song`, `top_album_through`, `biggest_day`,
`new`, `new.stuck` and `how` can be null when history is insufficient.

- `PUT /me/years/{year}/seen` marks the review opened (204). An unfinished year returns 404.
- `POST /me/years/{year}/playlist` returns `playlist` for an eligible year or 404.
  It saves up to 50 top catalog songs in order of first play that year.
  Repeated requests return the existing playlist until deleted.

## Imports

Use the [export reader](listening.md#bringing-in-from-another-service)
to prepare records. Keep each request under 2 MB.

1. `POST /me/imports` with `{"service":"spotify"}`. Save the returned `id`.
   Other valid services are `apple_music` and `youtube_music`. Unknown values return 400.
2. `POST /me/imports/{id}/plays` with batches such as
   `{"plays":[{"at":1760000000000,"title":"East Road","artist":"Example Band","listened_ms":95000}]}`.
   Send at most 1,000 plays per request.
3. `POST /me/imports/{id}/lists` with up to 2,000 items across all pieces.
   For example, `{"lists":[{"key":"p1","kind":"playlist","name":"Morning","from":0,"items":[{"title":"East Road","artist":"Example Band"}]}]}`.
   Reuse the key and advance `from` for later pieces. Skip either batch type if empty.
4. `POST /me/imports/{id}/finish` returns 204. Repeating it is safe.
   This starts background matching. Later batches return 409
   `import_finished`. Uploads left unfinished for a day are matched
   using the records already received.
5. Poll `GET /me/imports` for the ID. State progresses from `receiving`
   through `matching` to `done`. Processing can finish with unmatched songs.
6. `GET /me/imports/{id}/missing` returns unmatched titles, artists and albums.
   Add `?list=<list-id>` for one list in order. `limit` defaults to 200,
   maximum 1,000. An ID can stand in for a missing title.

| Record | Fields |
|---|---|
| Play | Required integer `at` in Unix milliseconds. Optional `listened_ms`, `utc_offset_min`, `ended`, `platform` and song fields. |
| Song | Nullable strings `title`, `artist`, `album`, `ext_id` (e.g. Spotify URI or YouTube ID) and integer `duration_ms`. |
| List piece | String `key` and `kind` (`playlist`, `liked`, `albums` or `artists`), optional `name`, zero-based `from` and `items`. Invalid kinds return 400. |
| List item | Song fields and optional `added_at` in Unix milliseconds. Albums use title and artist, artists use artist alone and YouTube Music songs can use only `ext_id`. |

Both batch routes return `taken`, the number of new items. Repeated
pieces and duplicate plays (same service, song and start time, even
across imports) do not count twice. Unidentified plays are skipped.

The import list is newest first. Each entry has `id`, `service`, `created_at`,
`state`, `plays`, `first_play`, `last_play`, `songs` and `lists`. Song counts
are `found`, `waiting` and `missing`. Each list also has those counts, `id`,
`kind`, `name`, `items`, nullable `playlist_id` and `made`. `made` is true
once the server finishes processing that list.

YouTube Music history songs with a video ID and title can count as
`found` using the export metadata alone. Playlist and liked items count
as `found` when they have a catalog track. YouTube subscriptions can
match artist names from previously imported YouTube Music history.

`DELETE /me/imports/{id}` removes the import record and its plays (204).
Created playlists, favorites, saved albums and follows remain.

## Playlists

| Request | Effect |
|---|---|
| `GET /playlists` | Lists yours by name, then shared playlists. |
| `POST /playlists` | Creates one with a string `name`. A duplicate returns 409 `playlist_exists`. |
| `GET /playlists/{id}` | Returns ordered tracks with `entry_id` for each occurrence. |
| `PATCH /playlists/{id}` | Owner changes `name`. |
| `DELETE /playlists/{id}` | Owner deletes the playlist. |
| `POST /playlists/{id}/copy` | Copies a visible playlist into your account. Optional `name`. |
| `POST /playlists/{id}/tracks` | Appends a `track_id`. |
| `DELETE /playlists/{id}/tracks/{entry_id}` | Removes one occurrence. |
| `POST /playlists/{id}/tracks/{entry_id}/move` | Moves one occurrence to zero-based `position`. |

Owners and editors can change the track list. For example, send the same
`track_id` twice to append a song twice. Fetch the playlist again. Both
rows in `tracks` share the same `id` (the track), but each has a distinct
`entry_id`. Use the second row's `entry_id` to remove only the repeat.

Playlist records include `owner`, `is_owner`, `can_edit` and `covers`.
Covers use the first four distinct albums in play order, each with an
`album` catalog ID or a MusicBrainz `release_group` ID.

### Account access

| Request | Effect |
|---|---|
| `GET /accounts` | Lists other enabled accounts with `id` and `username`. |
| `GET /playlists/{id}/shares` | Owner lists recipients. |
| `PUT /playlists/{id}/shares/{account_id}` | Owner grants access with `{"can_edit":false}` for listening or true for editing. |
| `DELETE /playlists/{id}/shares/{account_id}` | Owner removes a recipient, or a recipient leaves. Unauthorized changes return 403 `not_allowed`. |

## Collections

| Request | Effect |
|---|---|
| `GET /collections` | Lists your collections by name, then shared ones. |
| `POST /collections` | Creates a collection with `name`. A duplicate returns 409 `collection_exists`. |
| `GET /collections/{id}` | Returns visible `items` in order. Each has `id`, `added_at` and either `album` or `playlist`. |
| `PATCH /collections/{id}` | Owner changes `name`, `everyone` or both. |
| `DELETE /collections/{id}` | Owner deletes the collection. Albums and playlists remain. |
| `POST /collections/{id}/items` | Appends an `album_id` or `playlist_id` and returns item `id`. Re-adding keeps the position. |
| `DELETE /collections/{id}/items/{item_id}` | Removes one item. |
| `POST /collections/{id}/items/{item_id}/move` | Moves an item to zero-based `index` among all items. |
| `GET /collections/{id}/shares` | Owner reads `everyone` and `people` with `account_id`, `username` and `level`. |
| `PUT /collections/{id}/shares/{account_id}` | Owner sets an override. Recipients can set their own to `none` to leave. |
| `DELETE /collections/{id}/shares/{account_id}` | Owner restores the default for this account. |

For example, PATCH with `{"everyone":"listen"}`, then PUT an account
override with `{"level":"change"}` to allow one editor. An explicit `none`
denies access. Editing items requires change permission. See
[collection access](accounts.md#sharing-collections) for playlist grants.

Records include `id`, `name`, `owner`, `is_owner`, `can_edit`, `everyone`
and `people` (count of non-deny overrides). `album_count`, `playlist_count`,
`album_ids`, `playlist_ids` and up to four `covers` reflect visible items.
A playlist visible only through a collection has `through_collection: true`.
Open it by ID. It has no individual share to delete.

## Public links

`POST /share-links` takes `kind` (`song`, `album` or `playlist`), an
accessible item's `id` and optional `lasts` (`1d`, `7d` by default, `30d`
or administrator-only `forever`). Unauthorized indefinite links return 403
`not_allowed`. Any playlist listener can create a link. Save the returned
`url` immediately. The server stores only a hash of the secret.

| Request | Effect |
|---|---|
| `GET /share-links` | Lists your active links newest first. Administrators can use `?everyone=true` to include all creators and `owner`. |
| `PATCH /share-links/{id}` | Sets `lasts` from now. Creator or administrator only. Other accounts receive 404. |
| `DELETE /share-links/{id}` | Creator or administrator revokes the link immediately. |

Each item includes `id`, `kind`, `item_id`, `title`, `artist`, `album_id`,
`release_group_id`, `created_at`, `expires_at`, `opened_count` and
`last_opened_at`. Link times use Unix seconds. Indefinite links have null
`expires_at`. See [public routes and downloads](sharing.md).
