# Accounts and administrators

Everyone on the server has their own account: their own library, favorites,
playlists and listening history. The music behind them is shared.

## Adding people

There's no sign-up page. An administrator adds each account in
**Administration** → **Accounts**, and tells the person their username and
password. They can change the password in Settings.

From the menu beside each account, an administrator can:

- make them an **administrator**, or no longer;
- **disable** the account, which signs it out everywhere and keeps
  everything for when it's enabled again;
- **reset the password**, for someone who forgot theirs;
- **delete** the account, and everything that's only theirs.

There's always at least one administrator: nobody can demote, disable or
delete themselves.

## Who sees what

| | Who sees it |
|---|---|
| Your library, favorites, playlists and plays | You, and anyone you share a playlist or collection with. |
| Your statistics and years | You alone. |
| Shared playlists and collections | Those you share them with. |
| Account names | Everyone on the server, to share with. |
| Songs that failed to fetch or upgrade | Administrators, by title and artist, never by who. |

!!! warning "Trust your administrators"
    An administrator who resets your password can sign in as you, and see
    everything of yours. Only make administrators of people you'd trust
    with that.

Administrators also see each account's name, role, when it was made, and
how many devices are signed in.

## Passwords

- Passwords are stored only as hashes.
- Changing your password signs you out on your other devices.
- After 5 wrong passwords for one username, or 20 for any, from one
  address, each new try waits longer, up to 15 minutes. Accounts are never
  locked, so a stranger guessing can't lock you out.

## Signed in

A device stays signed in until it signs out, its account is disabled or
deleted, or the password changes. A device unused for 180 days is signed
out.
