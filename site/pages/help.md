# Help

## Connecting

??? question "The app can't reach the server"
    - Use the address with its port: `http://192.168.1.20:4650`.
    - Check the server is up: `docker compose ps` says `healthy`, and
      `http://<server>:4650/health` answers in a browser.
    - A firewall on the server's machine may block port 4650.
    - From outside your home, the plain address won't work: see
      [Reach it from outside](start/outside.md).

??? question "My iPhone can't reach a server at home"
    iOS asks once whether Modulo may find devices on your local network.
    If you said no, turn it on in **Settings** → **Privacy & Security** →
    **Local Network** → **Modulo**.

??? question "Everyone gets “too many attempts” at once"
    Behind a reverse proxy or a Cloudflare Tunnel, every visit seems to come
    from the proxy, so one person's wrong passwords slow everyone down. Set
    `MODULO_TRUSTED_PROXIES` to the proxy's address: see
    [Reach it from outside](start/outside.md).

??? question "Share links point at the wrong address"
    Set **Administration** → **Public address** to the address people use
    from outside, such as `https://music.example.com`.

## Playing

??? question "Songs I search for won't play"
    YouTube changes often, and an old yt-dlp stops working. Update it:

    ```bash
    docker compose exec server yt-dlp -U
    ```

    **Administration** → **Needs attention** says when yt-dlp is missing or
    YouTube Music is turning the server away for a while. If yt-dlp says it
    needs a JavaScript runtime, [build the image
    yourself](start/server.md#build-it-yourself) with Deno:

    ```bash
    docker compose build --build-arg DENO=on && docker compose up -d
    ```

??? question "Search is slow"
    MusicBrainz lets each server ask once a second, and a search takes a few
    questions. Set a contact in **Administration** → **Contact**, or
    MusicBrainz may slow Modulo down further. If you run your own
    MusicBrainz mirror, point **Metadata sources** at it.

??? question "Music doesn't move to my phone"
    Android puts Modulo to sleep soon after it leaves the screen, unless it
    has music of its own there, paused or playing. Open Modulo on the phone,
    or play something there first.

??? question "A browser tab doesn't start playing when I move music to it"
    Browsers only play sound in a tab you've clicked since it loaded. Click
    anywhere in it once.

??? question "The volume jumps between songs"
    Turn on **Even out volume** in Settings. New songs are measured in the
    background, so the first play of a song may be a little off.

## My music

??? question "My music folder's files don't show"
    - Press **Administration** → **Library** → **Scan now**. It lists files
      it couldn't read.
    - The server's user (`MODULO_UID`) must be able to read the folder.
    - Files are grouped by their tags. Untagged files show by file name,
      under "Unknown Artist". [MusicBrainz Picard](https://picard.musicbrainz.org)
      tags them well.

??? question "The server says “permission denied” on `/data`"
    The folder mounted at `/data` must belong to the user the server runs
    as: `1000:1000` unless you set `MODULO_UID` and `MODULO_GID`, or
    `568:568` on TrueNAS. Create the folder before starting the server: one
    Docker creates belongs to root.

??? question "The server is using a lot of disk"
    Songs streamed but not saved are kept up to 20 GB, pictures up to 2 GB.
    Lower them in **Administration** → **Cache**. **Administration** →
    **Storage** shows what takes what.

## Accounts

??? question "I forgot my password"
    Ask an administrator to reset it in **Administration** → **Accounts**.
    Make a second administrator early, so the two of you can reset each
    other.

??? question "How do others sign up?"
    They don't: an administrator adds their account. See
    [Accounts](server/accounts.md).

## The apps

??? question "macOS says Modulo can't be opened"
    It isn't signed by a developer Apple knows. See
    [Install the apps](start/apps.md) for how to open it anyway.

??? question "Modulo on my iPhone won't open"
    With a free Apple ID, SideStore must refresh it every 7 days. Open
    SideStore and press **Refresh All**. Nothing is lost.

??? question "The Linux app won't start"
    It needs libmpv: `sudo apt install libmpv-dev mpv`. Start it from a
    terminal to see what's missing.

## Something else

Report a problem, or ask, on
[GitHub](https://github.com/certainhuman/modulo-music/issues). For the
Windows or Linux app, a [log](start/apps.md#keeping-a-log) helps.
