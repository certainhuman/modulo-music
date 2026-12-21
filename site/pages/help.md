# Help

## Connecting

??? question "The app can't reach the server"
    1. Run `docker compose ps` on the host. Look for `healthy`. If startup
       failed, check `docker compose logs`.
    2. On the host, open `http://localhost:4650/health`. Look for
       `"status":"ok"`. Use your configured port if you changed it.
    3. From the affected device, try the server's network address,
       for example `http://192.168.1.20:4650/health`. If only this test
       fails, check the address, port mapping and firewall.
    4. For a proxy or VPN, test its address and follow the
       [remote access checks](start/outside.md#test-remote-access).

??? question "The server asks for a writable music folder"
    Check that `/music` is mounted and the server user can read and write
    there. Mount [read-only collections](music/music-folder.md#read-only-access)
    in subfolders of `/music`.

??? question "My iPhone can't reach a server at home"
    Enable **Settings → Privacy & Security → Local Network → Modulo** on
    the phone.

??? question "Everyone gets “too many attempts”"
    A proxy can make all sign-ins appear to come from one address.
    [Verify the proxy address](start/outside.md#verify-the-proxy-address)
    before changing `MODULO_TRUSTED_PROXIES`.

??? question "The web player works but Devices or parties don't"
    Check that your proxy forwards WebSocket connections. See the
    [nginx example](start/outside.md#nginx). Open Modulo on both devices
    and check that they can reach the same server.

??? question "Share links use the wrong address"
    Set **Administration → Public address** to the URL recipients can
    reach, then create a new link. See [remote access](start/outside.md).

## Playing

??? question "Songs from Search won't play"
    Try a local song and another search result. A single result may have
    no matching audio. If many online songs fail, check
    [YouTube Music and yt-dlp](music/youtube-music.md#keeping-yt-dlp-current).

??? question "Search is slow"
    One search may need several MusicBrainz requests. Modulo normally
    spaces them a second apart. When MusicBrainz is busy, it turns many
    away and each is asked again, so a search can take ten seconds or more.
    Set **Administration → Contact**. If you run a MusicBrainz mirror,
    configure it under **Metadata sources**.

??? question "Playback won't move to my phone or browser"
    Open Modulo on the destination phone and try again. If a browser
    blocks playback, interact with the destination tab first.
    See [Devices](use/devices.md).

??? question "A download is waiting"
    Open **Settings → This device**. Check your download limit and
    **Download only on Wi-Fi**. If the server has no audio yet, check the
    album for a pending or failed fetch. See [Offline](use/offline.md).

??? question "The volume jumps between songs"
    Enable **Settings → Playback → Even out volume**. Modulo measures new
    files in the background, so the first play may sound different.

## My music

??? question "My files don't appear"
    Choose **Administration → Library → Scan now** and check for unreadable
    files. Verify the folder mounted at `/music` and the server user's read
    permissions. Check [file types and tags](music/music-folder.md) if only
    some albums are missing.

??? question "The server reports permission denied on /data"
    The server needs write access to the folder mounted at `/data`.
    Check the user and group IDs, normally `1000:1000` or `568:568` in
    the TrueNAS example. Create host folders before starting the container.

??? question "The server is running out of disk space"
    Open **Administration → Storage**. If temporary audio or artwork is
    taking too much space, lower the limits under **Cache**.
    [Storage and retention](server/storage.md) explains what cleanup skips.

## Accounts

??? question "I forgot my password"
    Ask another administrator to use **Administration → Accounts → Reset
    password**. This signs you out everywhere. The in-app reset requires
    another administrator.

??? question "How do I sign up?"
    Ask the person who runs the server to [create an account](server/accounts.md)
    and give you the server address.

## The apps

??? question "macOS won't open Modulo"
    Review the first-launch instructions under [Install the apps](start/apps.md).

??? question "Modulo won't open on my iPhone"
    If the app signature expired, open SideStore, select **Refresh All**
    and reopen Modulo.

??? question "The Linux app won't start"
    Start it from a terminal to see which libraries are missing. On Debian
    or Ubuntu, install libmpv with `sudo apt install libmpv-dev mpv`.

## Report a problem

Include the app and server versions, platform, steps to reproduce and
exact error in your [GitHub issue](https://github.com/certainhuman/modulo-music/issues).
On Windows or Linux you can include a [log excerpt](start/apps.md#keeping-a-log).
Remove private paths, addresses, links and credentials before posting.
