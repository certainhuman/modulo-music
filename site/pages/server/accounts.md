# Accounts and administrators

Everyone uses the same music catalog. Each account has its own library,
favorites, playlists and listening history.

## Add or change an account

After [first-time setup](../start/first-sign-in.md), only administrators
can create accounts. Open **Administration → Accounts → Add account**.
Give the person their username and temporary password privately. They
can change their password under **Settings → Account**.

Use the menu beside an account to manage it.

| Action | Effect |
|---|---|
| Rename | The person uses the new username at the next sign-in. Existing sessions stay active. You can rename your own account. |
| Grant or remove administrator access | Changes who can manage accounts, settings and sources. |
| Disable | Signs the person out everywhere and revokes their public links. Re-enabling restores access to their library but leaves the links revoked. |
| Reset password | Sets a new password and signs the person out on every device. |
| Delete | Removes the account and its personal data. Other accounts keep their libraries. |

You can't demote, disable or delete yourself.

!!! warning "Who can reset a password"
    An administrator who resets someone's password can sign in as that
    person and see their private data.

## Who sees what

| Information | Who can see it in Modulo |
|---|---|
| Your library, favorites, history and statistics | Your account. Plays can contribute to server-wide rankings. |
| Playlists and collections | Owners and people with access, including through a collection or a public playlist link. Other library contents stay private. |
| Account names | Everyone on the server, so they can choose whom to share with. |
| Role, creation date, signed-in device count and last activity | Administrators. |
| Failed fetches and upgrades | Administrators see the song, artist and error. The report omits who requested it. |
| Public links | Anyone with a link can open it. Administrators can see who created each link and can change or revoke it. |

Even someone with **Can listen** access to a playlist can create a
[public link](../use/share-links.md). See [playlist and collection permissions](../use/playlists.md).

## Passwords and sessions

The server stores password hashes. Changing your own password signs you
out on other devices. A session expires after 180 days of inactivity.

From one IP address, five failed attempts for one username or 20 across
usernames trigger a delay. Repeated failures increase the delay up to
15 minutes. You can still sign in from another address.
