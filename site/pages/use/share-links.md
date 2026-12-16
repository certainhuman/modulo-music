# Share links

Anyone with a public song, album or playlist link can listen and download
available files without an account. Playlist links include later changes.
If you want to give specific accounts access, see
[playlist permissions](playlists.md#share-a-playlist).

## Create a link

1. Choose **Share link** from a song, album or playlist menu.
2. On desktop, choose one day, one week or 30 days. Administrators can
   also create links without an expiration date. On a phone the default
   is one week.
3. Modulo copies the URL. Paste it where you want to share it. Save the
   URL now if you plan to send it again. The server stores only its hash.

Anyone who can view a playlist can create a public link to it. If the
creator loses access to the playlist, their link stops working.

## What recipients see

The page includes a player, cover art, available lyrics and the songs in
the album or playlist. **Download** offers the original file and any
available conversions to MP3 (320 kbps) or Opus (192 kbps).

The page omits the creator's account name. Titles, covers and other
details can still reveal personal information or appear in chat previews.

When signed in to the same server, paste the link into **Search** to
save an album, favorite a song or follow a playlist. Following a playlist
gives ongoing listening access, even after the link expires. The owner can
remove that access and the listener can leave.

## Change or revoke a link

Open **Shared links** from your account menu. Change the expiration or
revoke the link. Revocation stops new requests. People keep files they
already downloaded. Administrators can switch from **Mine** to **Everyone**
to see link owners and manage all links.

## If the link only works at home

Modulo uses the request address when no public address is set. Configure
[remote access](../start/outside.md), set **Administration → Public address**
or `MODULO_PUBLIC_URL` to the address recipients can reach, and create
a new link.

[Listen party links](parties.md#invite-guests-without-accounts) allow
guests to listen while the party is live.
