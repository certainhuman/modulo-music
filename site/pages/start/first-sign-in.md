# First sign-in

A new server has no accounts. The first one you make is its
**administrator**, who runs the server from the app.

!!! warning "Do this first"
    Until an account exists, anyone who can reach the server can claim it.
    Create yours before the server is reachable from the internet.

<div class="shots" markdown>
![The sign-in page on a phone, for a server with no accounts: Create the first account](../images/first-account-phone.webp){ loading=lazy }
</div>

1. Open the server's address in a browser, `http://<your server>:4650`, or
   open one of the [apps](apps.md) and enter it under **Server address**.
2. Modulo asks you to **Create the first account**. Choose a username and
   a password.
3. You're in. The library starts with whatever is in your music folder.

## Next steps

- **Set a contact.** MusicBrainz, where Modulo looks music up, asks every
  server for a way to reach whoever runs it. Open the account menu (the
  round button with your initial) → **Administration** → **Contact**, and
  enter an email or web address. Without one, MusicBrainz may slow Modulo
  down.
- **Add people.** In **Administration** → **Accounts**, add an account for
  each person. Each gets their own library, favorites and playlists.
  [Accounts](../server/accounts.md) says who can see what.
- **Check the sources.** **Administration** → **Audio sources**
  lists where Modulo gets music. YouTube Music is on from the start;
  [Soulseek and torrents](../music/better-audio.md) can be added.

!!! tip "The app warns about plain HTTP"
    Signing in to a plain `http://` address that isn't on your own network
    sends your password unencrypted. The app says so. To sign in from
    outside, [add HTTPS](outside.md).
