//! What each person has listened to.

use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::collections::{ListedTrack, listed};

/// Plays accepted in one request, and as many skips. An app that was
/// offline a long time sends what it saved in several.
pub const MOST_PER_REQUEST: usize = 500;

/// How far ahead of the server's clock a play may claim to be, to allow for
/// a device whose clock is a little fast.
const FUTURE_SLACK_MS: i64 = 24 * 60 * 60 * 1000;

/// The furthest a clock is set from UTC, in minutes, with room to spare:
/// anything beyond is not an offset.
const WIDEST_OFFSET_MIN: i64 = 18 * 60;

/// How much of a play's `source` is kept, and of its `source_id`, in
/// characters.
const SOURCE_LENGTH: usize = 20;
const SOURCE_ID_LENGTH: usize = 200;

/// One play, as the app reports it: once when it counts, and again when
/// the song ends or is left, with the same track and `played_at`, which
/// [`record_from`] folds into the first. Only the first three are needed;
/// an older app sends no more.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub struct Play {
    pub track_id: Uuid,
    /// Unix milliseconds, when listening began.
    pub played_at: i64,
    /// How much of the track has been heard.
    pub listened_ms: i64,
    /// The device's offset from UTC then, in minutes, east positive.
    #[serde(default)]
    pub utc_offset_min: Option<i64>,
    /// `finished`, `skipped` or `stopped`, once it has ended.
    #[serde(default)]
    pub ended: Option<String>,
    /// What it was played from: `album`, `playlist`, `radio` and so on.
    #[serde(default)]
    pub source: Option<String>,
    /// Which one: the playlist's ID, the artist's, the link.
    #[serde(default)]
    pub source_id: Option<String>,
    /// The album it was played as part of.
    #[serde(default)]
    pub album_id: Option<String>,
    /// `host` or `member`, if it played in a listen party.
    #[serde(default)]
    pub party: Option<String>,
}

/// A song left before it counted as played, as the app reports it.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
pub struct Skip {
    pub track_id: Uuid,
    /// Unix milliseconds, when the song began.
    pub started_at: i64,
    /// How much of it was heard.
    pub listened_ms: i64,
    #[serde(default)]
    pub utc_offset_min: Option<i64>,
    #[serde(default)]
    pub source: Option<String>,
    #[serde(default)]
    pub source_id: Option<String>,
}

/// What became of a request's plays and skips.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
pub struct Recorded {
    /// Plays newly recorded: not counting ones already known, or of tracks
    /// that are gone.
    pub recorded: u32,
    /// Plays already recorded that this request said more about.
    pub updated: u32,
    /// Skips newly recorded.
    pub skips: u32,
}

#[derive(Debug, thiserror::Error)]
pub enum PlayError {
    #[error("at most {MOST_PER_REQUEST} plays, and as many skips, can be sent at once")]
    TooMany,
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// Records plays that no device is named for. Returns how many were newly
/// recorded. See [`record_from`].
pub async fn record(db: &SqlitePool, account: Uuid, plays: &[Play]) -> Result<u32, PlayError> {
    Ok(record_from(db, account, None, plays, &[]).await?.recorded)
}

/// Records plays and skips sent by the device signed in as `session`, whose
/// name and kind are written on each new play.
///
/// A play already recorded is not recorded again, but what this report adds
/// is kept: `listened_ms` if it is more, how it `ended`, and anything else
/// the row lacks. So the app can report a play when it counts and again
/// when the song is over.
///
/// Left out, each on its own, with the rest recorded: plays and skips of
/// tracks the catalog no longer has, and ones that cannot be, dated more
/// than a day ahead or lasting less than nothing. A device with a wrong
/// clock, long offline, must not lose everything else it saved to one of
/// those. What a newer app says that this server does not know (another
/// way to end, an album it lacks) is dropped from the play, not the play.
pub async fn record_from(
    db: &SqlitePool,
    account: Uuid,
    session: Option<Uuid>,
    plays: &[Play],
    skips: &[Skip],
) -> Result<Recorded, PlayError> {
    if plays.len() > MOST_PER_REQUEST || skips.len() > MOST_PER_REQUEST {
        return Err(PlayError::TooMany);
    }
    let latest = unix_now_ms() + FUTURE_SLACK_MS;
    let possible = |at: i64, listened_ms: i64| listened_ms >= 0 && (0..=latest).contains(&at);
    let (device_name, platform) = match session {
        Some(session) => device(db, session).await?,
        None => (None, None),
    };

    let mut tx = db.begin().await?;
    let mut recorded = Recorded::default();
    for play in plays {
        if !possible(play.played_at, play.listened_ms) {
            continue;
        }
        let utc_offset_min = offset(play.utc_offset_min);
        let ended = one_of(play.ended.as_deref(), &["finished", "skipped", "stopped"]);
        let source = cut(play.source.as_deref(), SOURCE_LENGTH);
        let source_id = cut(play.source_id.as_deref(), SOURCE_ID_LENGTH);
        let album_id = play.album_id.as_deref().and_then(|id| Uuid::parse_str(id).ok());
        let party = one_of(play.party.as_deref(), &["host", "member"]);
        let inserted = sqlx::query(
            "INSERT OR IGNORE INTO play
                 (id, account_id, track_id, played_at, listened_ms, utc_offset_min, ended,
                  source, source_id, album_id, party, platform, device_name)
             SELECT ?, ?, id, ?, ?, ?, ?, ?, ?, (SELECT id FROM album WHERE id = ?), ?, ?, ?
             FROM track WHERE id = ?",
        )
        .bind(Uuid::now_v7())
        .bind(account)
        .bind(play.played_at)
        .bind(play.listened_ms)
        .bind(utc_offset_min)
        .bind(ended)
        .bind(&source)
        .bind(&source_id)
        .bind(album_id)
        .bind(party)
        .bind(&platform)
        .bind(&device_name)
        .bind(play.track_id)
        .execute(&mut *tx)
        .await?;
        if inserted.rows_affected() > 0 {
            recorded.recorded += 1;
            continue;
        }
        // Known already, or of a track that is gone, which this changes
        // nothing for. The last condition leaves alone a play this report
        // says nothing new of, so the same report twice counts once.
        let updated = sqlx::query(
            "UPDATE play
             SET listened_ms = MAX(listened_ms, ?1),
                 ended = COALESCE(?2, ended),
                 utc_offset_min = COALESCE(utc_offset_min, ?3),
                 source = COALESCE(source, ?4),
                 source_id = COALESCE(source_id, ?5),
                 album_id = COALESCE(album_id, (SELECT id FROM album WHERE id = ?6)),
                 party = COALESCE(party, ?7),
                 platform = COALESCE(platform, ?8),
                 device_name = COALESCE(device_name, ?9)
             WHERE account_id = ?10 AND track_id = ?11 AND played_at = ?12
               AND (listened_ms < ?1
                    OR (?2 IS NOT NULL AND ended IS NOT ?2)
                    OR (utc_offset_min IS NULL AND ?3 IS NOT NULL)
                    OR (source IS NULL AND ?4 IS NOT NULL)
                    OR (source_id IS NULL AND ?5 IS NOT NULL)
                    OR (album_id IS NULL AND EXISTS (SELECT 1 FROM album WHERE id = ?6))
                    OR (party IS NULL AND ?7 IS NOT NULL))",
        )
        .bind(play.listened_ms)
        .bind(ended)
        .bind(utc_offset_min)
        .bind(&source)
        .bind(&source_id)
        .bind(album_id)
        .bind(party)
        .bind(&platform)
        .bind(&device_name)
        .bind(account)
        .bind(play.track_id)
        .bind(play.played_at)
        .execute(&mut *tx)
        .await?;
        recorded.updated += updated.rows_affected() as u32;
    }
    for skip in skips {
        if !possible(skip.started_at, skip.listened_ms) {
            continue;
        }
        let inserted = sqlx::query(
            "INSERT OR IGNORE INTO skip
                 (id, account_id, track_id, started_at, listened_ms, utc_offset_min,
                  source, source_id)
             SELECT ?, ?, id, ?, ?, ?, ?, ? FROM track WHERE id = ?",
        )
        .bind(Uuid::now_v7())
        .bind(account)
        .bind(skip.started_at)
        .bind(skip.listened_ms)
        .bind(offset(skip.utc_offset_min))
        .bind(cut(skip.source.as_deref(), SOURCE_LENGTH))
        .bind(cut(skip.source_id.as_deref(), SOURCE_ID_LENGTH))
        .bind(skip.track_id)
        .execute(&mut *tx)
        .await?;
        recorded.skips += inserted.rows_affected() as u32;
    }
    tx.commit().await?;
    Ok(recorded)
}

/// What the device signed in as `session` is called, and what kind it last
/// said it is, if it has said.
async fn device(db: &SqlitePool, session: Uuid) -> sqlx::Result<(Option<String>, Option<String>)> {
    let found: Option<(String, Option<String>)> = sqlx::query_as(
        "SELECT s.device_name, p.platform
         FROM session s LEFT JOIN playback_state p ON p.session_id = s.id
         WHERE s.id = ?",
    )
    .bind(session)
    .fetch_optional(db)
    .await?;
    Ok(found.map_or((None, None), |(name, platform)| (Some(name), platform)))
}

/// `given` if it is one of `known`: what else an app might say is not kept.
pub(crate) fn one_of<'a>(given: Option<&str>, known: &[&'a str]) -> Option<&'a str> {
    known.iter().copied().find(|known| Some(*known) == given)
}

/// `given` without the space around it, cut to `length` characters; nothing
/// if that leaves nothing.
pub(crate) fn cut(given: Option<&str>, length: usize) -> Option<String> {
    let cut: String = given?.trim().chars().take(length).collect();
    (!cut.is_empty()).then_some(cut)
}

/// `given` if a clock could be set that far from UTC.
pub(crate) fn offset(given: Option<i64>) -> Option<i64> {
    given.filter(|minutes| (-WIDEST_OFFSET_MIN..=WIDEST_OFFSET_MIN).contains(minutes))
}

/// A play, with the track as favorites and playlists show one.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct RecentPlay {
    #[serde(flatten)]
    pub track: ListedTrack,
    pub played_at: i64,
}

/// The account's most recent plays, newest first.
pub async fn recent(db: &SqlitePool, account: Uuid, limit: u32) -> sqlx::Result<Vec<RecentPlay>> {
    let rows: Vec<(Uuid, i64)> = sqlx::query_as(
        "SELECT track_id, played_at FROM play
         WHERE account_id = ?
         ORDER BY played_at DESC, id DESC
         LIMIT ?",
    )
    .bind(account)
    .bind(limit)
    .fetch_all(db)
    .await?;
    let ids: Vec<Uuid> = rows.iter().map(|(id, _)| *id).collect();
    let tracks = listed(db, &ids).await?;
    Ok(rows
        .into_iter()
        .filter_map(|(id, played_at)| {
            Some(RecentPlay {
                track: tracks.get(&id)?.clone(),
                played_at,
            })
        })
        .collect())
}

fn unix_now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as i64)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_known_words_are_kept() {
        let ended = ["finished", "skipped", "stopped"];
        assert_eq!(one_of(Some("skipped"), &ended), Some("skipped"));
        assert_eq!(one_of(Some("paused"), &ended), None);
        assert_eq!(one_of(None, &ended), None);
    }

    #[test]
    fn text_is_trimmed_and_cut() {
        assert_eq!(cut(Some("  album "), 20).as_deref(), Some("album"));
        assert_eq!(cut(Some("é".repeat(30).as_str()), 20), Some("é".repeat(20)));
        assert_eq!(cut(Some("   "), 20), None);
        assert_eq!(cut(None, 20), None);
    }

    #[test]
    fn offsets_no_clock_has_are_not_kept() {
        assert_eq!(offset(Some(-480)), Some(-480));
        assert_eq!(offset(Some(14 * 60)), Some(14 * 60));
        assert_eq!(offset(Some(100_000)), None);
        assert_eq!(offset(None), None);
    }
}
