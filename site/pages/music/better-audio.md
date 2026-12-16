# Better audio

An administrator can enable Soulseek or Prowlarr with qBittorrent under
**Administration → Audio sources**. Both start disabled. Once configured,
anyone on the server can request an upgrade.

Check that you have permission to download and share the music.
Your download client may share files with other people.

## Request an upgrade

Open a song's menu and select **Find better audio**. On a phone, press
and hold the song. Use the album menu to request every track at once.
You can close the app while the server works.

Modulo compares format, resolution, bitrate and duration. An automatic
upgrade may still be lossy. If no copy qualifies, your current audio stays
in place. A successful upgrade changes the server copy for everyone.

!!! warning "Which files can change"
    Modulo can delete an older copy it saved, even in your
    [music folder](music-folder.md). It leaves files you supplied alone.

## Check progress

Select your account picture and choose **Upgrades** to see pending requests
and results from the past week. Open a song to see transfer progress or
why the upgrade failed. **Stop** cancels a request and **Look again**
starts a new search.

**Copies → Use** selects a specific file and overrides the normal quality
and duration checks. Check the recording and length before choosing it.

## Set up upgrade sources (administrators)

The server needs read access to each client's completed downloads. Use
paths and service addresses reachable from the Modulo container. Recreate
the container after changing volume mounts. Use service names for
containers on the same Docker network. Inside Modulo's container,
`localhost` refers to Modulo itself.

**Check** saves changes before testing them. After a successful check,
return to **Audio sources** and switch the provider on. Drag to reorder
providers.

### Soulseek

1. Run [slskd](https://github.com/slskd/slskd) with a Soulseek account.
   Configure its shared files and create an API key under
   `web.authentication.api_keys` with `role: ReadWrite`.
2. Add a read-only mount under the existing `services.server.volumes`
   list. Replace the host path with slskd's completed downloads folder.

    ```yaml
    - /srv/slskd/downloads:/downloads/slskd:ro
    ```

3. In **Administration → Audio sources → Soulseek**, enter slskd's address
   (for example `http://slskd:5030`), API key and the path Modulo sees
   (`/downloads/slskd`). Select **Check**.

Modulo copies the selected file. Manage the original download and
sharing rules in slskd.

### Prowlarr and qBittorrent

[Prowlarr](https://prowlarr.com) finds torrents, and
[qBittorrent](https://www.qbittorrent.org) downloads them.

1. Mount qBittorrent's downloads folder into Modulo's container,
   read-only, as for slskd.
2. In **Administration** → **Audio sources** → **Prowlarr**, enter
   Prowlarr's address and API key, qBittorrent's Web UI address, username
   and password, and the downloads path Modulo sees. Select **Check**.

Modulo selects files from torrents in the `modulo` category. qBittorrent
keeps the downloads and applies its seeding rules. Set a ratio or time
limit there if needed.
