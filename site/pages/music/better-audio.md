# Better audio

Ask for better audio for a song or an album, and Modulo looks for a
better copy, lossless where it can, and swaps it in when it finds one. It
looks through **Soulseek** and **Prowlarr with qBittorrent**, which an
administrator sets up in **Administration** → **Audio sources**.
Both are off until then.

!!! warning "What you fetch is your responsibility"
    Check that you're allowed to download the music you ask for, where you
    live. Soulseek and torrents also share what you download with others.

## Asking for it

- **A song:** its menu (hold it, on a phone) → **Find better audio**.
- **An album:** its menu → **Find better audio**, for every song.

The song's row shows how it's going: an hourglass while it waits, a
magnifier while it searches, a ring that fills as it downloads, and a
sparkle once better audio has arrived. Point at the mark for words.

**Upgrades**, in the account menu, lists every upgrade you asked for.
Press one to see where it is, **Stop** it, **Look again**, or pick another
copy from **Copies** with **Use**.

Modulo only keeps a copy that's really better (lossless before lossy, then
higher resolution, then bitrate) and as long as the song. If none is, the
song plays as before. The old copy it fetched is deleted; files in your
music folder never are.

Downloads can take minutes or hours: people on Soulseek send one file at a
time, and torrents need seeders. You can close the app meanwhile.

## Soulseek

Modulo uses Soulseek through [slskd](https://github.com/slskd/slskd), which
you run beside it, signed in with its own Soulseek account and sharing its
own files, as the network expects.

1. Run slskd, and give it an API key in its configuration
   (`web.authentication.api_keys`, with `role: ReadWrite`).
2. Mount slskd's downloads folder into Modulo's container, read-only:

    ```yaml
        volumes:
          - /srv/slskd/downloads:/downloads/slskd:ro
    ```

3. In **Administration** → **Audio sources** → **Soulseek**, enter
   slskd's address (such as `http://slskd:5030`), the API key, and the
   downloads folder as Modulo sees it (`/downloads/slskd`). **Check** it,
   then **Save**.

Modulo copies what it needs; slskd keeps its file and shares it on.

## Prowlarr and qBittorrent

[Prowlarr](https://prowlarr.com) finds torrents, and
[qBittorrent](https://www.qbittorrent.org) downloads them.

1. Mount qBittorrent's downloads folder into Modulo's container,
   read-only, as for slskd.
2. In **Administration** → **Audio sources** → **Prowlarr**, enter
   Prowlarr's address and API key, qBittorrent's Web UI address, username
   and password, and its downloads folder as Modulo sees it. **Check** it,
   then **Save**.

Modulo adds torrents under the category `modulo`, downloading only the
files it wants. They keep seeding under qBittorrent's rules: give the
`modulo` category a ratio or time limit there if they shouldn't seed for
ever.

## Order

Drag the sources in **Administration** → **Audio sources** into the order
they're asked in.
