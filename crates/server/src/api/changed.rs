//! Telling devices of a change made through the API to what people keep:
//! each account that can see it, on every device but the one that made it
//! (see `crate::devices::changes`).

use uuid::Uuid;

use crate::AppState;
use crate::auth::CurrentSession;
use crate::devices::Change;
use crate::{collections, groups};

/// Tells the account's other devices of a change to what it alone sees:
/// its favorites, library or pins, or a playlist or collection only it has.
pub(super) fn own(state: &AppState, session: &CurrentSession, change: Change) {
    state
        .devices
        .changed([session.user.id], Some(session.id), change);
}

/// Those who can see the playlist now. Should that not be found, the
/// asker's own account at least.
pub(super) async fn playlist_audience(
    state: &AppState,
    session: &CurrentSession,
    id: Uuid,
) -> Vec<Uuid> {
    collections::audience(&state.db, id)
        .await
        .unwrap_or_else(|error| {
            tracing::warn!(%error, "could not tell who sees a playlist");
            vec![session.user.id]
        })
}

/// Tells everyone who can see the playlist now, and `also` (as those who
/// could before), that it changed.
pub(super) async fn playlist(
    state: &AppState,
    session: &CurrentSession,
    id: Uuid,
    also: Vec<Uuid>,
) {
    let mut accounts = playlist_audience(state, session, id).await;
    accounts.extend(also);
    state
        .devices
        .changed(accounts, Some(session.id), Change::Playlist(id));
}

/// Those who can see the collection now, or the asker's own account.
pub(super) async fn collection_audience(
    state: &AppState,
    session: &CurrentSession,
    id: Uuid,
) -> Vec<Uuid> {
    groups::audience(&state.db, id)
        .await
        .unwrap_or_else(|error| {
            tracing::warn!(%error, "could not tell who sees a collection");
            vec![session.user.id]
        })
}

/// Tells everyone who can see the collection now, and `also`, that it
/// changed.
pub(super) async fn collection(
    state: &AppState,
    session: &CurrentSession,
    id: Uuid,
    also: Vec<Uuid>,
) {
    let mut accounts = collection_audience(state, session, id).await;
    accounts.extend(also);
    state
        .devices
        .changed(accounts, Some(session.id), Change::Collection(id));
}

/// The playlists and collections `account` owns, each with whoever can see
/// it: what others are told of when the account goes or is renamed, as they
/// show its name as their owner's.
pub(super) async fn owned_by(state: &AppState, account: Uuid) -> Vec<(Change, Vec<Uuid>)> {
    let owned = async {
        let playlists: Vec<Uuid> =
            sqlx::query_scalar("SELECT id FROM playlist WHERE account_id = ?")
                .bind(account)
                .fetch_all(&state.db)
                .await?;
        let collections: Vec<Uuid> =
            sqlx::query_scalar("SELECT id FROM collection WHERE account_id = ?")
                .bind(account)
                .fetch_all(&state.db)
                .await?;
        let mut owned = Vec::with_capacity(playlists.len() + collections.len());
        for id in playlists {
            owned.push((
                Change::Playlist(id),
                collections::audience(&state.db, id).await?,
            ));
        }
        for id in collections {
            owned.push((
                Change::Collection(id),
                groups::audience(&state.db, id).await?,
            ));
        }
        sqlx::Result::Ok(owned)
    };
    owned.await.unwrap_or_else(|error: sqlx::Error| {
        tracing::warn!(%error, "could not tell who sees an account's playlists");
        Vec::new()
    })
}

/// Tells each of [`owned_by`]'s, but `account`'s own devices.
pub(super) fn tell_others(state: &AppState, account: Uuid, owned: Vec<(Change, Vec<Uuid>)>) {
    for (change, audience) in owned {
        let others = audience.into_iter().filter(|seer| *seer != account);
        state.devices.changed(others, None, change);
    }
}
