# Accounts and privacy

Who can do what on a server, what is kept of each person, and who can see it.

Everything except the health check, first-time setup and signing in needs an
account.

- **First run.** A new server has no accounts. The first person to open the
  app against it is asked to create one, and that account is the
  administrator. Do this before putting the server on a network: until it is
  done, anyone who can reach the server can claim it.
- **Signing in** returns a token, which the client sends with every request
  as `Authorization: Bearer <token>`. Tokens last until the device signs out,
  the account is deleted or disabled, or its password is changed on another
  device or reset. A web browser is given its token in a cookie instead; see
  [Web app](server.md#web-app).
- **Administrators** run the server from Administration in the app (see
  [Administration](server.md#administration)): they add and delete accounts,
  make others administrators or no longer, disable accounts, reset passwords,
  set up the sources of audio and start scans of the music folder. Everyone
  else can browse, search, import, ask for audio to be fetched, and play.
- **There is always an administrator.** Nobody can delete, demote or disable
  the account they are signed in with. Adding an account, or changing,
  deleting or resetting the password of another, only takes effect if
  whoever does it is still an administrator at that moment. So two
  administrators removing each other at once leave one of them, first-time
  setup never opens again, and one who has just been removed cannot finish
  making themselves a new account.
- **A disabled account** is signed out everywhere and cannot sign in: with
  the right password it is answered `403` with the code `account_disabled`,
  with a wrong one as any other wrong password is. Nothing of its own is
  deleted, and all of it is there again when an administrator enables it.
- **A reset password** is for someone who has forgotten theirs: the account
  is signed out everywhere. **An administrator who resets someone's password
  can then sign in as that person and see their private library,
  favorites, playlists and plays**, so make administrators only of people
  you would trust with that. Your own password is changed only with the
  current one.
- **What is stored.** Passwords are stored only as Argon2id hashes, and
  tokens only as SHA-256 hashes.
- **What is whose.** The catalog and its audio are shared by everyone on the
  server. Each account has its own library over it: the albums saved and the
  artists followed. The music folder's albums are in everyone's, new accounts
  included; anyone can take them out of their own. Libraries, favorites,
  playlists and what you have played belong to one account: nobody else can
  see or change them unless you share a playlist with them, with two
  exceptions for administrators. One who resets your password can sign in as
  you and see all of them, and administrators see which songs failed to fetch,
  which can include one you streamed or favorited (see below). They go when
  the account is deleted. A playlist's name is unique within its account,
  whatever its case.
- **What is kept of what you play.** For each song you play: which, when,
  for how long, and whether it ran to its end, was skipped or was stopped;
  how far your clock was from UTC, so the hour is yours; what you played
  it from (an album, a playlist, radio and so on) and as part of which
  album; whether it played in a listen party; and the name and kind of
  the device that played it. A song left before it counts as played is
  kept as a skip, with when, for how long and from what. All of it is
  yours alone, as your plays are, and goes with the account.
- **What is kept of what you bring in.** From another service's export (see
  [Bringing in from another
  service](listening.md#bringing-in-from-another-service)) the app sends the
  server only the plays and the lists in it: for a play, the song's title,
  artist and album as the export names them, the service's own ID for the
  song, when it was played, for how long, how it ended, the offset from UTC
  and the kind of device, as far as the export says; for a list, its name and
  the songs, albums or artists in it. The file itself never reaches the
  server, and nothing else in it does: not the addresses it was listened from,
  not the account's name there. Imported plays are yours alone, as plays here
  are, shown to no administrator, and go with the import when you remove it,
  or with the account.
- **What is told of what you play.** How often you have played a song, an
  album or an artist, what your last weeks held, and the look back at a year
  (see [Listening statistics](listening.md#listening-statistics)) are worked
  out from your plays, here and brought in, and answered only to you: no other
  account can ask for them, and no administrator is shown them. Of all that
  only a year's summary is kept, once the year has been over two weeks, with
  whether you have opened it and which playlist you made of it. It goes with
  the account. The playlist is yours like any other, seen by nobody unless you
  share it.
- **What administrators see of people:** each account's name, role, when it
  was made, how many devices are signed in to it and when one was last
  heard from. **They also see which songs failed to fetch or upgrade, by
  title and artist, with why and when. That can include something someone
  streamed or favorited**, as the server fetches a copy of those, **though
  never who.** Songs waiting to be fetched are only counted, since one is
  queued as soon as it streams, and the server's log is not shown.
- **Sharing playlists.** A playlist's owner can share it with others on the
  server, each either to listen to or also to change its tracks (add,
  remove, move). Only the owner can rename or delete it, or change whom it
  is shared with; administrators are no exception. Someone it is shared
  with can stop seeing it, and can save a copy of their own. Anyone signed
  in can list the other accounts' usernames, to share with them.
- **Sharing collections.** A collection's owner chooses what everyone on
  the server may do with it (nothing, listen, or also change what is in
  it), and anyone's own level over that, including keeping one person out.
  Only the owner renames or deletes it, or says who may do what. **A
  playlist its owner puts in a collection can be played by everyone who
  can see the collection** (not changed; they can save a copy), for as long
  as it is in there and its owner can see the collection too. A playlist
  put in by anyone else shows only to those it is shared with otherwise,
  so nobody can pass someone else's playlist on. Someone a collection is
  shared with can stop seeing it.

- **Wrong passwords.** After 5 wrong passwords for one username from one
  address, or 20 for any usernames from one address, each further attempt
  has to wait twice as long as the one before, up to 15 minutes. Until then
  it is answered `429` with the code `too_many_attempts` and a `Retry-After`
  header, without the password being checked, even if it is right. Checking
  the current password when changing it counts the same way. Accounts are
  never locked: guessing from one address does not stop the owner signing
  in from another. The counts are forgotten an hour after the last wrong
  password, and when the server restarts.
