//! What housekeeping lets go of, and what it keeps (docs/persistence.md),
//! against a database filled by hand, at times set by the test.

mod common;

use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use axum::http::StatusCode;
use common::{get, send};
use modulo_server::AppState;
use modulo_server::housekeeping::Report;
use modulo_server::limits::{Limits, Settings};
use modulo_server::storage::AudioStore;
use serde_json::json;
use sqlx::SqlitePool;
use uuid::{NoContext, Timestamp, Uuid};
use wiremock::MockServer;

const HOUR: Duration = Duration::from_secs(60 * 60);
const DAY: Duration = Duration::from_secs(24 * 60 * 60);

struct Setup {
    state: AppState,
    app: axum::Router,
    audio: tempfile::TempDir,
    /// When the test takes it to be now.
    now: SystemTime,
    _server: MockServer,
}

async fn setup() -> Setup {
    setup_with(Settings::default()).await
}

async fn setup_with(settings: Settings) -> Setup {
    let server = MockServer::start().await;
    let mut state = common::state(&server).await;
    let audio = tempfile::tempdir().unwrap();
    state.audio = Arc::new(AudioStore::new(audio.path().to_owned()));
    state.limits = Arc::new(Limits::with(state.db.clone(), settings));
    common::rehouse(&mut state);
    Setup {
        app: modulo_server::api::router(state.clone()),
        state,
        audio,
        now: SystemTime::now() + 10 * DAY,
        _server: server,
    }
}

/// An ID made at `at`, as the catalog's are, so its age reads off it.
fn made_at(at: SystemTime) -> Uuid {
    let since = at.duration_since(UNIX_EPOCH).unwrap();
    Uuid::new_v7(Timestamp::from_unix(
        NoContext,
        since.as_secs(),
        since.subsec_nanos(),
    ))
}

fn millis(at: SystemTime) -> i64 {
    at.duration_since(UNIX_EPOCH).unwrap().as_millis() as i64
}

fn seconds(at: SystemTime) -> i64 {
    at.duration_since(UNIX_EPOCH).unwrap().as_secs() as i64
}

impl Setup {
    fn db(&self) -> &SqlitePool {
        &self.state.db
    }

    /// Long before now: no entry is spared for being new.
    fn long_ago(&self) -> SystemTime {
        self.now - 5 * DAY
    }

    async fn admin(&self) -> Uuid {
        sqlx::query_scalar("SELECT id FROM account")
            .fetch_one(self.db())
            .await
            .unwrap()
    }

    /// An album of `songs` songs, made at `at`, and the songs' IDs.
    async fn album(&self, title: &str, songs: usize, at: SystemTime) -> (Uuid, Vec<Uuid>) {
        let album = made_at(at);
        sqlx::query("INSERT INTO album (id, title) VALUES (?, ?)")
            .bind(album)
            .bind(title)
            .execute(self.db())
            .await
            .unwrap();
        let mut tracks = Vec::new();
        for position in 1..=songs {
            let track = made_at(at);
            sqlx::query("INSERT INTO track (id, title) VALUES (?, ?)")
                .bind(track)
                .bind(format!("{title} {position}"))
                .execute(self.db())
                .await
                .unwrap();
            sqlx::query(
                "INSERT INTO album_track (album_id, disc, position, track_id) VALUES (?, 1, ?, ?)",
            )
            .bind(album)
            .bind(position as i64)
            .bind(track)
            .execute(self.db())
            .await
            .unwrap();
            tracks.push(track);
        }
        (album, tracks)
    }

    async fn add_to_library(&self, album: Uuid) {
        sqlx::query("INSERT INTO library_album (account_id, album_id, added_at) VALUES (?, ?, 1)")
            .bind(self.admin().await)
            .bind(album)
            .execute(self.db())
            .await
            .unwrap();
    }

    async fn played(&self, track: Uuid, at: SystemTime) {
        sqlx::query(
            "INSERT INTO play (id, account_id, track_id, played_at, listened_ms)
             VALUES (?, ?, ?, ?, 60000)",
        )
        .bind(Uuid::now_v7())
        .bind(self.admin().await)
        .bind(track)
        .bind(millis(at))
        .execute(self.db())
        .await
        .unwrap();
    }

    async fn favorite(&self, track: Uuid) {
        sqlx::query(
            "INSERT INTO favorite_track (account_id, track_id, created_at) VALUES (?, ?, 1)",
        )
        .bind(self.admin().await)
        .bind(track)
        .execute(self.db())
        .await
        .unwrap();
    }

    /// Audio of `track` kept in the store, said to be `size` bytes, stored at
    /// `at`; returns its reference.
    async fn kept_audio(&self, track: Uuid, size: i64, at: SystemTime) -> String {
        let reference = format!("youtube/{}.opus", Uuid::now_v7());
        let path = self.audio.path().join(&reference);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, b"audio").unwrap();
        sqlx::query(
            "INSERT INTO rendition (id, track_id, provider, provider_ref, codec, lossless, size_bytes)
             VALUES (?, ?, 'youtube', ?, 'opus', 0, ?)",
        )
        .bind(made_at(at))
        .bind(track)
        .bind(&reference)
        .bind(size)
        .execute(self.db())
        .await
        .unwrap();
        reference
    }

    async fn count(&self, sql: &'static str) -> i64 {
        sqlx::query_scalar(sql).fetch_one(self.db()).await.unwrap()
    }

    async fn exists(&self, table: &'static str, id: Uuid) -> bool {
        let sql = match table {
            "album" => "SELECT EXISTS (SELECT 1 FROM album WHERE id = ?)",
            "track" => "SELECT EXISTS (SELECT 1 FROM track WHERE id = ?)",
            _ => "SELECT EXISTS (SELECT 1 FROM rendition WHERE id = ?)",
        };
        sqlx::query_scalar(sql)
            .bind(id)
            .fetch_one(self.db())
            .await
            .unwrap()
    }

    async fn run(&self) -> Report {
        self.state.housekeeping.run(self.now).await.unwrap()
    }

    async fn run_at(&self, at: SystemTime) -> Report {
        self.state.housekeeping.run(at).await.unwrap()
    }
}

#[tokio::test]
async fn an_album_nobody_keeps_or_played_goes_whole() {
    let s = setup().await;
    let (unsaved, _) = s.album("Unsaved", 3, s.long_ago()).await;
    let (saved, saved_songs) = s.album("Saved", 2, s.long_ago()).await;
    s.add_to_library(saved).await;

    let report = s.run().await;

    assert_eq!((report.albums, report.tracks), (1, 3), "{report:?}");
    assert!(!s.exists("album", unsaved).await);
    assert!(s.exists("album", saved).await);
    assert!(s.exists("track", saved_songs[0]).await);
}

#[tokio::test]
async fn a_song_played_keeps_its_whole_album() {
    let s = setup().await;
    let (album, songs) = s.album("Street Eclipse", 40, s.long_ago()).await;
    s.played(songs[2], s.long_ago()).await;

    s.run().await;

    assert!(s.exists("album", album).await);
    assert_eq!(s.count("SELECT COUNT(*) FROM album_track").await, 40);
}

#[tokio::test]
async fn a_song_only_skipped_goes_and_its_skips_with_it() {
    let s = setup().await;
    let (album, songs) = s.album("Skipped Past", 2, s.long_ago()).await;
    sqlx::query(
        "INSERT INTO skip (id, account_id, track_id, started_at, listened_ms)
         VALUES (?, ?, ?, 1000, 4000)",
    )
    .bind(Uuid::now_v7())
    .bind(s.admin().await)
    .bind(songs[0])
    .execute(s.db())
    .await
    .unwrap();

    s.run().await;

    assert!(!s.exists("album", album).await);
    assert!(!s.exists("track", songs[0]).await);
    assert_eq!(s.count("SELECT COUNT(*) FROM skip").await, 0);
}

#[tokio::test]
async fn a_song_an_imported_list_waits_on_stays_until_the_list_is_made() {
    let s = setup().await;
    let (_, songs) = s.album("Brought In", 1, s.long_ago()).await;
    let (_, played_elsewhere) = s.album("Played Elsewhere", 1, s.long_ago()).await;
    let admin = s.admin().await;
    let import = Uuid::now_v7();
    sqlx::query(
        "INSERT INTO account_import (id, account_id, service, state, created_at)
         VALUES (?, ?, 'spotify', 'matching', 1)",
    )
    .bind(import)
    .bind(admin)
    .execute(s.db())
    .await
    .unwrap();
    let mut imported = Vec::new();
    for (key, track) in [("a", songs[0]), ("b", played_elsewhere[0])] {
        let song = Uuid::now_v7();
        sqlx::query(
            "INSERT INTO imported_song (id, account_id, service, key, title, track_id, matched)
             VALUES (?, ?, 'spotify', ?, 'Song', ?, 'yes')",
        )
        .bind(song)
        .bind(admin)
        .bind(key)
        .bind(track)
        .execute(s.db())
        .await
        .unwrap();
        imported.push(song);
    }
    // One is on a playlist that is still to be made; the other was only
    // played, somewhere else.
    let list = Uuid::now_v7();
    sqlx::query(
        "INSERT INTO imported_list (id, import_id, account_id, key, kind, name)
         VALUES (?, ?, ?, 'playlist:0', 'playlist', 'Mornings')",
    )
    .bind(list)
    .bind(import)
    .bind(admin)
    .execute(s.db())
    .await
    .unwrap();
    sqlx::query("INSERT INTO imported_list_item (list_id, position, song_id) VALUES (?, 0, ?)")
        .bind(list)
        .bind(imported[0])
        .execute(s.db())
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO imported_play (id, import_id, account_id, song_id, played_at)
         VALUES (?, ?, ?, ?, 1000)",
    )
    .bind(Uuid::now_v7())
    .bind(import)
    .bind(admin)
    .bind(imported[1])
    .execute(s.db())
    .await
    .unwrap();

    s.run().await;

    assert!(s.exists("track", songs[0]).await);
    // A play somewhere else holds nothing here, and its record outlasts
    // the song.
    assert!(!s.exists("track", played_elsewhere[0]).await);
    assert_eq!(s.count("SELECT COUNT(*) FROM imported_play").await, 1);

    // Made, with nothing of the person's holding the song, it goes.
    sqlx::query("UPDATE imported_list SET made_at = 2 WHERE id = ?")
        .bind(list)
        .execute(s.db())
        .await
        .unwrap();
    s.run().await;
    assert!(!s.exists("track", songs[0]).await);
}

#[tokio::test]
async fn songs_favorited_or_in_a_playlist_keep_their_albums() {
    let s = setup().await;
    let (with_favorite, songs) = s.album("Favorite", 2, s.long_ago()).await;
    s.favorite(songs[1]).await;
    let (in_playlist, listed) = s.album("Listed", 2, s.long_ago()).await;
    let playlist = Uuid::now_v7();
    sqlx::query("INSERT INTO playlist (id, account_id, name, created_at) VALUES (?, ?, 'Mix', 1)")
        .bind(playlist)
        .bind(s.admin().await)
        .execute(s.db())
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO playlist_entry (id, playlist_id, track_id, position, added_at)
         VALUES (?, ?, ?, 1, 1)",
    )
    .bind(Uuid::now_v7())
    .bind(playlist)
    .bind(listed[0])
    .execute(s.db())
    .await
    .unwrap();

    let report = s.run().await;

    assert!(report.is_empty(), "{report:?}");
    assert!(s.exists("album", with_favorite).await);
    assert!(s.exists("album", in_playlist).await);
}

#[tokio::test]
async fn a_song_some_device_has_queued_keeps_its_album() {
    let s = setup().await;
    let (album, songs) = s.album("Queued", 2, s.long_ago()).await;
    let session: Uuid = sqlx::query_scalar("SELECT id FROM session")
        .fetch_one(s.db())
        .await
        .unwrap();
    let queue = json!([
        { "track": { "id": "recording:abc", "title": "Not yet added" } },
        { "track": { "id": songs[1].to_string(), "title": "Queued 2" } },
    ]);
    sqlx::query("INSERT INTO playback_queue (session_id, queue) VALUES (?, ?)")
        .bind(session)
        .bind(queue.to_string())
        .execute(s.db())
        .await
        .unwrap();

    s.run().await;

    assert!(s.exists("album", album).await);
}

#[tokio::test]
async fn what_was_just_added_waits_an_hour() {
    let s = setup().await;
    let (album, _) = s.album("Just played", 1, s.now - HOUR / 2).await;

    s.run().await;
    assert!(s.exists("album", album).await);

    s.run_at(s.now + 2 * HOUR).await;
    assert!(!s.exists("album", album).await);
}

#[tokio::test]
async fn songs_with_files_in_the_music_folder_stay() {
    let s = setup().await;
    let (album, songs) = s.album("From the folder", 1, s.long_ago()).await;
    sqlx::query(
        "INSERT INTO rendition (id, track_id, provider, provider_ref, codec, lossless)
         VALUES (?, ?, 'local', 'Artist/Album/01.flac', 'flac', 1)",
    )
    .bind(Uuid::now_v7())
    .bind(songs[0])
    .execute(s.db())
    .await
    .unwrap();

    s.run().await;

    assert!(s.exists("album", album).await);
    assert_eq!(
        s.count("SELECT COUNT(*) FROM rendition WHERE provider = 'local'")
            .await,
        1
    );
}

#[tokio::test]
async fn an_artist_nothing_credits_and_nobody_follows_goes() {
    let s = setup().await;
    let (gone, followed) = (made_at(s.long_ago()), made_at(s.long_ago()));
    for (id, name) in [(gone, "Gone"), (followed, "Followed")] {
        sqlx::query("INSERT INTO artist (id, name, sort_name) VALUES (?, ?, ?)")
            .bind(id)
            .bind(name)
            .bind(name)
            .execute(s.db())
            .await
            .unwrap();
    }
    sqlx::query("INSERT INTO library_artist (account_id, artist_id, added_at) VALUES (?, ?, 1)")
        .bind(s.admin().await)
        .bind(followed)
        .execute(s.db())
        .await
        .unwrap();

    let report = s.run().await;

    assert_eq!(report.artists, 1, "{report:?}");
    assert_eq!(
        s.count("SELECT COUNT(*) FROM artist WHERE name = 'Followed'")
            .await,
        1
    );
}

#[tokio::test]
async fn streamed_audio_nobody_keeps_goes_hours_after_it_last_played() {
    let s = setup().await;
    let (_, songs) = s.album("Streamed", 3, s.long_ago()).await;
    // Played once, seven hours ago: past the six hours.
    s.played(songs[0], s.now - 7 * HOUR).await;
    let stale = s.kept_audio(songs[0], 5_000_000, s.long_ago()).await;
    // Played an hour ago.
    s.played(songs[1], s.now - HOUR).await;
    let fresh = s.kept_audio(songs[1], 5_000_000, s.long_ago()).await;
    // Played three times this month, last seven hours ago: often played.
    for days in [20, 9, 0] {
        s.played(songs[2], s.now - days * DAY - 7 * HOUR).await;
    }
    let often = s.kept_audio(songs[2], 5_000_000, s.long_ago()).await;

    let report = s.run().await;

    assert_eq!(
        (report.audio_files, report.audio_bytes),
        (1, 5_000_000),
        "{report:?}"
    );
    assert!(!s.audio.path().join(&stale).exists());
    assert!(s.audio.path().join(&fresh).exists());
    assert!(s.audio.path().join(&often).exists());
    // The songs themselves stay: they were played.
    assert_eq!(s.count("SELECT COUNT(*) FROM track").await, 3);

    // Often played, it goes thirty days after its last play.
    let report = s.run_at(s.now + 31 * DAY).await;
    assert_eq!(report.audio_files, 2, "{report:?}");
    assert!(!s.audio.path().join(&often).exists());
}

#[tokio::test]
async fn audio_someone_keeps_never_goes() {
    let s = setup().await;
    let (album, songs) = s.album("Saved", 1, s.long_ago()).await;
    s.add_to_library(album).await;
    s.played(songs[0], s.long_ago()).await;
    let kept = s.kept_audio(songs[0], 5_000_000, s.long_ago()).await;

    let report = s.run_at(s.now + 400 * DAY).await;

    assert_eq!(report.audio_files, 0, "{report:?}");
    assert!(s.audio.path().join(&kept).exists());
}

#[tokio::test]
async fn an_album_in_a_collection_is_kept_with_its_audio() {
    let s = setup().await;
    let (album, songs) = s.album("Collected", 2, s.long_ago()).await;
    let kept = s.kept_audio(songs[0], 5_000_000, s.long_ago()).await;
    let collection = Uuid::now_v7();
    sqlx::query(
        "INSERT INTO collection (id, account_id, name, created_at) VALUES (?, ?, 'Trip', 1)",
    )
    .bind(collection)
    .bind(s.admin().await)
    .execute(s.db())
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO collection_item (id, collection_id, album_id, position, added_at)
         VALUES (?, ?, ?, 0, 1)",
    )
    .bind(Uuid::now_v7())
    .bind(collection)
    .bind(album)
    .execute(s.db())
    .await
    .unwrap();

    let report = s.run_at(s.now + 400 * DAY).await;

    assert_eq!(
        (report.albums, report.tracks, report.audio_files),
        (0, 0, 0),
        "{report:?}"
    );
    assert!(s.exists("album", album).await);
    assert!(s.audio.path().join(&kept).exists());
}

#[tokio::test]
async fn past_its_room_streamed_audio_goes_longest_unplayed_first() {
    let s = setup_with(Settings {
        stream_budget_gb: 1,
        ..Settings::default()
    })
    .await;
    let (_, songs) = s.album("Big", 3, s.long_ago()).await;
    let gib = 1024 * 1024 * 1024 / 2;
    let mut kept = Vec::new();
    for (song, hours_ago) in songs.iter().zip([3u32, 1, 2]) {
        s.played(*song, s.now - hours_ago * HOUR).await;
        kept.push(s.kept_audio(*song, gib, s.long_ago()).await);
    }

    let report = s.run().await;

    // Room for two halves of a gigabyte: the one unplayed longest goes.
    assert_eq!(report.audio_files, 1, "{report:?}");
    assert!(!s.audio.path().join(&kept[0]).exists());
    assert!(s.audio.path().join(&kept[1]).exists());
    assert!(s.audio.path().join(&kept[2]).exists());
}

#[tokio::test]
async fn long_ended_jobs_and_long_unused_sign_ins_go() {
    let s = setup().await;
    let (album, songs) = s.album("Fetched", 1, s.long_ago()).await;
    s.add_to_library(album).await;
    for (state, ended_days_ago) in [("failed", 40u32), ("done", 5), ("queued", 0)] {
        sqlx::query(
            "INSERT INTO fetch_job (id, track_id, state, created_at, finished_at)
             VALUES (?, ?, ?, 1, ?)",
        )
        .bind(Uuid::now_v7())
        .bind(songs[0])
        .bind(state)
        .bind((state != "queued").then(|| seconds(s.now - ended_days_ago * DAY)))
        .execute(s.db())
        .await
        .unwrap();
    }
    sqlx::query(
        "INSERT INTO session (id, account_id, token_hash, device_name, created_at, last_used_at)
         VALUES (?, ?, X'00', 'Old phone', 1, ?)",
    )
    .bind(Uuid::now_v7())
    .bind(s.admin().await)
    .bind(seconds(s.now - 200 * DAY))
    .execute(s.db())
    .await
    .unwrap();

    let report = s.run().await;

    assert_eq!((report.jobs, report.sessions), (1, 1), "{report:?}");
    assert_eq!(s.count("SELECT COUNT(*) FROM fetch_job").await, 2);
    // The test's own sign-in is in use.
    assert_eq!(s.count("SELECT COUNT(*) FROM session").await, 1);
}

#[tokio::test]
async fn an_administrator_sets_the_limits() {
    let s = setup().await;

    let (status, limits) = get(&s.app, "/api/v1/admin/limits").await;
    assert_eq!(status, StatusCode::OK, "{limits}");
    assert_eq!(
        limits,
        json!({
            "stream_keep_hours": 6, "popular_keep_days": 30,
            "stream_budget_gb": 20, "picture_budget_gb": 2
        })
    );

    let changed = json!({
        "stream_keep_hours": 12, "popular_keep_days": 60,
        "stream_budget_gb": 50, "picture_budget_gb": 5
    });
    let (status, body) = send(
        &s.app,
        axum::http::Request::put("/api/v1/admin/limits")
            .header("content-type", "application/json")
            .body(axum::body::Body::from(changed.to_string()))
            .unwrap(),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(get(&s.app, "/api/v1/admin/limits").await.1, changed);
    // Kept, so a restart keeps them.
    let reloaded = Limits::load(s.db().clone()).await.unwrap();
    assert_eq!(reloaded.get().stream_keep_hours, 12);

    let (status, body) = send(
        &s.app,
        axum::http::Request::put("/api/v1/admin/limits")
            .header("content-type", "application/json")
            .body(axum::body::Body::from(
                json!({
                    "stream_keep_hours": 0, "popular_keep_days": 60,
                    "stream_budget_gb": 50, "picture_budget_gb": 5
                })
                .to_string(),
            ))
            .unwrap(),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
}

#[tokio::test]
async fn an_album_taken_out_of_the_library_goes_unless_played() {
    let s = setup().await;
    let (album, _) = s.album("Tried", 2, s.long_ago()).await;
    s.add_to_library(album).await;

    let (status, _) = send(
        &s.app,
        axum::http::Request::delete(format!("/api/v1/me/albums/{album}"))
            .body(axum::body::Body::empty())
            .unwrap(),
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    s.run().await;

    assert!(!s.exists("album", album).await);
}

/// Pictures kept in a folder of their own, each `size` bytes, as kept at
/// `fetched_at` (seconds): (kind, key) pairs.
async fn kept_pictures(
    s: &mut Setup,
    folder: &std::path::Path,
    pictures: &[(&'static str, Uuid, i64)],
    size: usize,
) {
    let server = MockServer::start().await;
    s.state.art = Arc::new(modulo_server::art::Art::new(
        s.state.db.clone(),
        folder.to_owned(),
        "modulo-server tests",
        Arc::new(common::client(&server)),
        None,
        common::art_services(&server),
    ));
    common::rehouse(&mut s.state);
    for (kind, key, fetched_at) in pictures {
        let file = format!("{kind}/{key}-500.jpg");
        std::fs::create_dir_all(folder.join(kind)).unwrap();
        std::fs::write(folder.join(&file), vec![0u8; size]).unwrap();
        sqlx::query(
            "INSERT INTO artwork (kind, key, size, file, mime_type, fetched_at)
             VALUES (?, ?, 500, ?, 'image/jpeg', ?)",
        )
        .bind(kind)
        .bind(key)
        .bind(&file)
        .bind(fetched_at)
        .execute(s.db())
        .await
        .unwrap();
    }
}

#[tokio::test]
async fn past_their_room_pictures_nothing_saved_needs_go_least_used_first() {
    let mut s = setup_with(Settings {
        picture_budget_gb: 1,
        ..Settings::default()
    })
    .await;
    let (saved, _) = s.album("Saved", 1, s.long_ago()).await;
    s.add_to_library(saved).await;
    let (old, new) = (Uuid::now_v7(), Uuid::now_v7());
    let folder = tempfile::tempdir().unwrap();
    kept_pictures(
        &mut s,
        folder.path(),
        &[
            ("album", saved, 1),
            ("release_group", old, 100),
            ("release_group", new, 200),
        ],
        16,
    )
    .await;

    // Under the room, all stay.
    let report = s.run().await;
    assert_eq!(report.pictures, 0, "{report:?}");

    // With room for one cached picture, the one used last stays, and the
    // saved album's whatever its size.
    let (removed, _) = s.state.art.trim(16).await.unwrap();
    assert_eq!(removed, 1);
    assert!(
        folder
            .path()
            .join(format!("album/{saved}-500.jpg"))
            .exists()
    );
    assert!(
        folder
            .path()
            .join(format!("release_group/{new}-500.jpg"))
            .exists()
    );
    assert!(
        !folder
            .path()
            .join(format!("release_group/{old}-500.jpg"))
            .exists()
    );
}

#[tokio::test]
async fn what_share_links_hold_stays_while_they_last() {
    let s = setup().await;
    let (shared_album, shared_tracks) = s.album("Shared", 2, s.long_ago()).await;
    let (lone_album, lone_tracks) = s.album("Lone", 1, s.long_ago()).await;
    let (ended_album, _) = s.album("Ended", 1, s.long_ago()).await;
    let (unshared_album, _) = s.album("Unshared", 1, s.long_ago()).await;
    s.kept_audio(shared_tracks[0], 100, s.long_ago()).await;
    let admin = modulo_server::auth::User {
        id: s.admin().await,
        username: "admin".to_owned(),
        is_admin: true,
    };
    use modulo_server::share::{Kind, Lasts, create};
    // Links last from now; housekeeping runs ten days on, past a day.
    let real_now = seconds(SystemTime::now());
    create(
        s.db(),
        &admin,
        Kind::Album,
        shared_album,
        Lasts::Month,
        real_now,
    )
    .await
    .unwrap();
    create(
        s.db(),
        &admin,
        Kind::Song,
        lone_tracks[0],
        Lasts::Month,
        real_now,
    )
    .await
    .unwrap();
    create(
        s.db(),
        &admin,
        Kind::Album,
        ended_album,
        Lasts::Day,
        real_now,
    )
    .await
    .unwrap();

    let report = s.run().await;
    assert_eq!(report.share_links, 1, "the ended link goes");
    for album in [shared_album, lone_album] {
        assert!(s.exists("album", album).await);
    }
    for track in shared_tracks.iter().chain(&lone_tracks) {
        assert!(s.exists("track", *track).await);
    }
    // A shared song's audio is kept like a saved one's, not let go as a cache.
    assert_eq!(s.count("SELECT COUNT(*) FROM rendition").await, 1);
    assert!(!s.exists("album", ended_album).await);
    assert!(!s.exists("album", unshared_album).await);
}
