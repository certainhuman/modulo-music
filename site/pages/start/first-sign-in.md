# Create the first administrator account

!!! warning "Set up the administrator before allowing public access"
    Anyone who can reach a new server can claim the first account.

1. Open `http://localhost:4650` on the server or use its network address
   from another device, for example `http://192.168.1.20:4650`.
   In an [installed app](apps.md), enter the **Server address** and select
   **Connect**.
2. Under **Create the first account**, enter a username and a password
   of at least eight characters. Confirm the password and select **Create account**.
3. Play a song from **Your library**. If you started with an empty folder,
   try [an online search](../music/youtube-music.md) or
   [add your files](../music/music-folder.md). If expected albums are
   missing, check **Administration → Library** for [scan errors](../help.md#my-music).

<div class="shots" markdown>
![The first account form asks for a username and password and makes this account the administrator](../images/first-account-phone.webp){ loading=lazy }
</div>

## Sign in to an existing server

If you see **Sign in**, the server already has an account. Enter the
username and password your administrator gave you.

If you expected a new installation, verify the address. Restrict access
while you check which data volume the server uses and who created the
first account.

## Configure the server

Select your account picture and open **Administration**.

- Modulo sends contact details to MusicBrainz and other
  [metadata services](../server/settings.md). MusicBrainz may slow requests
  without them. Under **Contact**, enter the operator's email or website.
- In **Accounts**, select **Add account** for each person. Read
  [who can see what](../server/accounts.md#who-sees-what) before granting
  administrator access. Consider a second trusted administrator so
  someone can reset your password if you forget it.
- **Audio sources** shows whether YouTube Music is available. You can also
  [configure sources for audio upgrades](../music/better-audio.md).

Plain HTTP sends your password without encryption. The app warns you when
it considers an HTTP address external. Set up [remote access](outside.md)
before signing in away from home.
