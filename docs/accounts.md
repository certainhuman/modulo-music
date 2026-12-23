# Accounts and privacy

Under `/api/v1`, setup and sign-in are public. Other endpoints require
an active session. The web app, `/health`, [public links and embeds](sharing.md)
are separate. See the [API](api.md) for request fields and errors.

## Roles

The first account is an administrator. Create it on a trusted network
before making the server public. Setup closes after the first account.

All accounts can browse the catalog, search, play music, import data,
request audio and share music. Administrators also manage accounts,
configure sources, start library scans and manage everyone's public
links. See [Administration](server.md#administration).

## Account changes

| Action | Effect |
|---|---|
| Create | Administrators set the username, password and initial role. New accounts see albums scanned from user-supplied files. |
| Rename | Administrators can rename any account, including their own. Sessions, data and account picture stay the same. |
| Change role | An administrator can grant or remove another account's administrator access. An indefinite share link requires its creator to remain an administrator. |
| Disable | Ends all sessions and revokes public links. Re-enabling restores access to saved data. Revoked links stay revoked. Sign-in with the correct password returns 403 `account_disabled` while disabled. |
| Change own password | Requires the current password. Other sessions end. |
| Reset another account's password | Administrators can set a new password without the old one. All sessions end. The administrator can then sign in as that person and see their private data. |
| Delete | Removes the account and its personal data. Shared catalog records and audio still in use by other accounts remain. |

An administrator cannot delete, disable or demote their own account.
The database checks the acting administrator's authority at write time.
Concurrent changes cannot remove the last administrator or reopen setup.

## Who can see your data

| Data | Visibility in Modulo |
|---|---|
| Account names | All signed-in users can list names to choose recipients. |
| Library, favorites, play history and statistics | Your account. Sharing music grants no access to your other data. |
| Playlists and collections | Owners and people with access, as described below. |
| Account role, disabled status, creation date, signed-in device count and last activity | Administrators. |
| Failed audio requests | Administrators see the title, artist, time and error, including failures for streamed or favorited songs. The report omits the requester. Pending fetches appear as counts. |
| Public link records | The creator and administrators can see the item and usage counts, change expiration or revoke access. Administrators can see the creator's name. |
| Public link contents | Anyone with the URL can access the linked music and download available files. |

These are app permissions. The machine operator controls the database
and its backups. Grant administrator access only to people you trust.

## Sharing playlists

Playlist names are unique within an account regardless of case. The owner
controls the name, deletion and permission list. **Can listen** permits
playback and saving an independent copy. **Can change** also permits
adding, removing and moving songs. Recipients can leave a shared playlist.

Anyone who can view a playlist can issue a [public link](sharing.md),
including a listener. The link follows edits and requires the creator to
retain access. A signed-in user who [follows a playlist from a link](catalog.md#adding-a-share-link)
retains that access when the link expires. The owner can remove them.

## Sharing collections

The owner sets a default of no access, listen or change for everyone and
can override it per account, including denying access. Only the owner can
rename, delete or change permissions. Recipients can leave.

A playlist added by its owner becomes playable and copyable by everyone
with collection access. This grants no editing rights to the playlist.
The grant lasts while the playlist is in the collection and its owner can
still see the collection. Adding another person's playlist grants no new
access to it.

## Listening records

The server records time, duration, ending, UTC offset, source, album,
party role and device information when available. Skips carry less detail.
Local plays can affect aggregate popularity and recommendations. Personal
statistics and year summaries are available only to the signed-in account.
A playlist saved from a year has ordinary playlist permissions.

## Imports

Imported listening can shape the account's own Home recommendations.
The app parses exports locally and sends selected lists and listening
records, including song identifiers and names, timestamps, durations and
device types when available. It omits the original archive, source account
name and listening IP addresses. Removing an import deletes its history.
The items it added to the library remain. See [Listening stats](listening.md)
and [retention](persistence.md).

## Sessions and sign-in limits

The server stores Argon2id password hashes and SHA-256 token hashes.
Installed clients send `Authorization: Bearer <token>`. The
[web app](server.md#web-app) uses a cookie. A session ends on sign-out,
revocation or deletion, or after 180 days without activity.

Five failures for one username from an IP address, or 20 across usernames
from that address, trigger a delay. Further failures double the delay up
to 15 minutes. During the delay even a correct password receives 429
`too_many_attempts` and `Retry-After` before password verification.
Checking a current password during a change uses the same limits. A
different IP can still sign in. Counts expire an hour after the last
failure or on server restart.
