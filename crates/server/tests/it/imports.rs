//! Bringing in what a person played and kept on another service: their
//! plays there, kept apart from plays here, and their playlists, liked
//! songs, saved albums and followed artists, made once the songs they
//! name are found.

use std::sync::Arc;

use crate::support::{ALBUM, TestApp, get, mount_album, post, send};
use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use modulo_server::fetch::BoxFuture;
use modulo_server::fetch::youtube_music::Direct;
use modulo_server::fetch::ytdlp::{Output, RunError, Runner};
use modulo_server::imports::Importer;
use modulo_server::links::{LinkPreview, LinkTrack, Links};
use modulo_server::{AppState, api};
use serde_json::{Value, json};
use uuid::Uuid;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

/// Radiohead, as the album's fixture credits them.
const RADIOHEAD: &str = "a74b1b7f-71a5-4011-9441-d0b5e4122711";
const SOMEONE: &str = "11111111-1111-4111-8111-111111111111";

const KARMA_POLICE: &str = "20000000-0000-4000-8000-000000000001";
const KARMA_POLICE_LIVE: &str = "20000000-0000-4000-8000-000000000002";
const KARMA_POLICE_COVER: &str = "20000000-0000-4000-8000-000000000003";
const AIRBAG: &str = "20000000-0000-4000-8000-000000000004";
const LUCKY: &str = "20000000-0000-4000-8000-000000000005";

/// 2025-03-01 and a day later, in Unix milliseconds.
const MARCH_1: i64 = 1_740_787_200_000;
const MARCH_2: i64 = MARCH_1 + 24 * 60 * 60 * 1000;

struct Setup {
    app: Router,
    state: AppState,
    server: MockServer,
}

/// What was found of a song an import names: its title, whether it was
/// found, its recording, its artist, and the catalog's track for it.
type FoundSong = (String, String, Option<Uuid>, Option<Uuid>, Option<Uuid>);

async fn setup() -> Setup {
    let server = MockServer::start().await;
    let state = crate::support::state(&server).await;
    Setup {
        app: api::router(state.clone()),
        state,
        server,
    }
}

#[tokio::test]
async fn import_batches_wait_for_another_database_writer() {
    let dir = tempfile::tempdir().unwrap();
    let db = modulo_server::db::open(&dir.path().join("modulo.db"))
        .await
        .unwrap();
    let musicbrainz = MockServer::start().await;
    let s = TestApp::on(&musicbrainz)
        .database(db.clone())
        .admin()
        .build()
        .await;
    let id = start(&s.router, "youtube_music").await;

    // The background importer can write to the database while a new
    // batch is arriving. Both batch routes must wait for that writer.
    let mut writer = db.begin_with("BEGIN IMMEDIATE").await.unwrap();
    sqlx::query("UPDATE account_import SET created_at = created_at + 1")
        .execute(&mut *writer)
        .await
        .unwrap();
    let batches = async {
        tokio::join!(
            send_plays(&s.router, &id, vec![play("Song", "Artist", None, MARCH_1)],),
            send_lists(
                &s.router,
                &id,
                vec![piece(
                    "artists",
                    "artists",
                    None,
                    0,
                    vec![json!({ "artist": "Artist" })],
                )],
            ),
        )
    };
    tokio::pin!(batches);
    assert!(
        tokio::time::timeout(std::time::Duration::from_millis(100), &mut batches)
            .await
            .is_err(),
        "the batches should wait for the existing writer"
    );
    writer.commit().await.unwrap();

    let (plays, lists) = batches.await;
    assert_eq!(plays, (StatusCode::OK, json!({ "taken": 1 })));
    assert_eq!(lists, (StatusCode::OK, json!({ "taken": 1 })));
}

/// An ID that stands for `name`, the same each time.
fn id_of(name: &str) -> Uuid {
    let hash = name.bytes().fold(0xcbf2_9ce4_8422_2325_u128, |hash, byte| {
        (hash ^ u128::from(byte)).wrapping_mul(0x0100_0000_01b3)
    });
    Uuid::from_u128(hash)
}

/// A recording as a MusicBrainz search answers with one.
fn recording(id: &str, title: &str, artist: (&str, &str), album: &str, length: u64) -> Value {
    json!({
        "id": id,
        "score": 100,
        "title": title,
        "length": length,
        "artist-credit": [{
            "name": artist.1,
            "artist": { "id": artist.0, "name": artist.1, "sort-name": artist.1 },
        }],
        "first-release-date": "1997-05-21",
        "releases": [{
            "title": album,
            "status": "Official",
            "date": "1997-05-21",
            "release-group": {
                "id": id_of(album),
                "title": album,
                "primary-type": "Album",
            },
        }],
    })
}

/// Has MusicBrainz answer a search of `entity` whose query has `asked` in
/// it with `found`.
async fn mount_search(server: &MockServer, entity: &'static str, asked: &str, found: Value) {
    let asked = asked.to_owned();
    Mock::given(method("GET"))
        .and(move |request: &wiremock::Request| {
            request.url.path() == format!("/ws/2/{entity}")
                && request
                    .url
                    .query_pairs()
                    .any(|(key, value)| key == "query" && value.contains(&asked))
        })
        .respond_with(ResponseTemplate::new(200).set_body_json(found))
        .mount(server)
        .await;
}

async fn mount_recordings(server: &MockServer, title: &str, recordings: Vec<Value>) {
    let found = json!({ "count": recordings.len(), "offset": 0, "recordings": recordings });
    mount_search(
        server,
        "recording",
        &format!("recording:\"{title}\""),
        found,
    )
    .await;
}

/// What MusicBrainz has of Karma Police: Radiohead's, on OK Computer; a
/// live take of theirs; and somebody else's.
async fn mount_karma_police(server: &MockServer) {
    mount_recordings(
        server,
        "karma police",
        vec![
            recording(
                KARMA_POLICE_COVER,
                "Karma Police",
                (SOMEONE, "Easy Star All-Stars"),
                "Radiodread",
                290_000,
            ),
            recording(
                KARMA_POLICE_LIVE,
                "Karma Police (live)",
                (RADIOHEAD, "Radiohead"),
                "Live in Berlin",
                270_000,
            ),
            recording(
                KARMA_POLICE,
                "Karma Police",
                (RADIOHEAD, "Radiohead"),
                "OK Computer",
                264_000,
            ),
        ],
    )
    .await;
}

async fn mount_airbag(server: &MockServer) {
    mount_recordings(
        server,
        "airbag",
        vec![recording(
            AIRBAG,
            "Airbag",
            (RADIOHEAD, "Radiohead"),
            "OK Computer",
            284_000,
        )],
    )
    .await;
}

async fn start(app: &Router, service: &str) -> String {
    let (status, made) = post(app, "/api/v1/me/imports", json!({ "service": service })).await;
    assert_eq!(status, StatusCode::OK, "{made}");
    made["id"].as_str().unwrap().to_owned()
}

fn play(title: &str, artist: &str, album: Option<&str>, at: i64) -> Value {
    json!({
        "at": at,
        "listened_ms": 200_000,
        "ended": "finished",
        "utc_offset_min": 600,
        "platform": "Android OS",
        "title": title,
        "artist": artist,
        "album": album,
        "ext_id": null,
        "duration_ms": null,
    })
}

fn song(title: &str, artist: &str, album: Option<&str>, added_at: Option<i64>) -> Value {
    json!({ "title": title, "artist": artist, "album": album, "added_at": added_at })
}

fn piece(key: &str, kind: &str, name: Option<&str>, from: i64, items: Vec<Value>) -> Value {
    json!({ "key": key, "kind": kind, "name": name, "from": from, "items": items })
}

async fn send_plays(app: &Router, import: &str, plays: Vec<Value>) -> (StatusCode, Value) {
    post(
        app,
        &format!("/api/v1/me/imports/{import}/plays"),
        json!({ "plays": plays }),
    )
    .await
}

async fn send_lists(app: &Router, import: &str, lists: Vec<Value>) -> (StatusCode, Value) {
    post(
        app,
        &format!("/api/v1/me/imports/{import}/lists"),
        json!({ "lists": lists }),
    )
    .await
}

async fn finish(app: &Router, import: &str) -> StatusCode {
    let request = Request::post(format!("/api/v1/me/imports/{import}/finish"))
        .body(Body::empty())
        .unwrap();
    send(app, request).await.0
}

/// The import with this ID, as `GET /me/imports` lists it.
async fn import(app: &Router, id: &str) -> Value {
    let (status, all) = get(app, "/api/v1/me/imports").await;
    assert_eq!(status, StatusCode::OK, "{all}");
    all["items"]
        .as_array()
        .unwrap()
        .iter()
        .find(|import| import["id"] == id)
        .cloned()
        .unwrap_or_else(|| panic!("no import {id} in {all}"))
}

/// The titles of a playlist's songs, in order.
async fn titles_in(app: &Router, playlist: &str) -> Vec<String> {
    let (status, detail) = get(app, &format!("/api/v1/playlists/{playlist}")).await;
    assert_eq!(status, StatusCode::OK, "{detail}");
    detail["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|track| track["title"].as_str().unwrap().to_owned())
        .collect()
}

/// The names of the person's playlists, in the order they are listed.
async fn playlists(app: &Router) -> Vec<(String, String)> {
    let (_, all) = get(app, "/api/v1/playlists").await;
    all["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|playlist| {
            (
                playlist["name"].as_str().unwrap().to_owned(),
                playlist["id"].as_str().unwrap().to_owned(),
            )
        })
        .collect()
}

async fn count(state: &AppState, sql: &'static str) -> i64 {
    sqlx::query_scalar(sql).fetch_one(&state.db).await.unwrap()
}

#[tokio::test]
async fn a_play_is_kept_once_however_often_it_is_sent() {
    let s = setup().await;
    let first = start(&s.app, "spotify").await;
    let plays = vec![
        play("Karma Police", "Radiohead", Some("OK Computer"), MARCH_1),
        play("Airbag", "Radiohead", Some("OK Computer"), MARCH_2),
        // Names nothing, and cannot be: left out.
        play("", "", None, MARCH_2),
        play("Airbag", "Radiohead", Some("OK Computer"), -5),
    ];

    let (status, taken) = send_plays(&s.app, &first, plays.clone()).await;
    assert_eq!(status, StatusCode::OK, "{taken}");
    assert_eq!(taken, json!({ "taken": 2 }));
    let (_, again) = send_plays(&s.app, &first, plays.clone()).await;
    assert_eq!(again, json!({ "taken": 0 }));

    // Nor by another import of the same service; another service's export
    // is its own plays.
    let second = start(&s.app, "spotify").await;
    let (_, taken) = send_plays(&s.app, &second, plays.clone()).await;
    assert_eq!(taken, json!({ "taken": 0 }));
    let elsewhere = start(&s.app, "apple_music").await;
    let (_, taken) = send_plays(&s.app, &elsewhere, plays).await;
    assert_eq!(taken, json!({ "taken": 2 }));

    let (_, all) = get(&s.app, "/api/v1/me/imports").await;
    let ids: Vec<&str> = all["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|import| import["id"].as_str().unwrap())
        .collect();
    assert_eq!(ids, [&elsewhere, &second, &first], "newest first");
    let first = import(&s.app, &first).await;
    assert_eq!(first["service"], "spotify");
    assert_eq!(first["state"], "receiving");
    assert_eq!(first["plays"], 2);
    assert_eq!(first["first_play"], MARCH_1);
    assert_eq!(first["last_play"], MARCH_2);
    assert_eq!(
        first["songs"],
        json!({ "found": 0, "waiting": 2, "missing": 0 })
    );
    assert_eq!(import(&s.app, &second).await["plays"], 0);

    // What is kept of a play, and never in `play`.
    let kept: (
        i64,
        Option<i64>,
        Option<String>,
        Option<i64>,
        Option<String>,
    ) = sqlx::query_as(
        "SELECT played_at, listened_ms, ended, utc_offset_min, platform
         FROM imported_play ORDER BY played_at LIMIT 1",
    )
    .fetch_one(&s.state.db)
    .await
    .unwrap();
    assert_eq!(
        kept,
        (
            MARCH_1,
            Some(200_000),
            Some("finished".to_owned()),
            Some(600),
            Some("Android OS".to_owned())
        )
    );
    assert_eq!(count(&s.state, "SELECT COUNT(*) FROM play").await, 0);
}

#[tokio::test]
async fn a_song_only_plays_name_is_found_for_what_it_is_and_not_brought_in() {
    let s = setup().await;
    mount_karma_police(&s.server).await;
    let id = start(&s.app, "spotify").await;
    send_plays(
        &s.app,
        &id,
        vec![
            // An album MusicBrainz does not list it on: enough for a play.
            play(
                "Karma Police - Remastered",
                "Radiohead",
                Some("The Best Of"),
                MARCH_1,
            ),
            // The live take, named in other words.
            play(
                "Karma Police - Live at the Astoria",
                "Radiohead",
                None,
                MARCH_1 + 1,
            ),
            // Somebody nobody credits, and a song nobody has.
            play("Karma Police", "Pete Rivera", None, MARCH_1 + 2),
            play("No Such Song", "Radiohead", None, MARCH_1 + 3),
        ],
    )
    .await;
    assert_eq!(finish(&s.app, &id).await, StatusCode::NO_CONTENT);

    s.state.imports.work().await.unwrap();

    let found: Vec<FoundSong> = sqlx::query_as(
        "SELECT title, matched, mb_recording_id, mb_artist_id, track_id
         FROM imported_song ORDER BY rowid",
    )
    .fetch_all(&s.state.db)
    .await
    .unwrap();
    let id_of = |id: &str| Some(Uuid::parse_str(id).unwrap());
    assert_eq!(
        found,
        [
            (
                "Karma Police - Remastered".to_owned(),
                "yes".to_owned(),
                id_of(KARMA_POLICE),
                id_of(RADIOHEAD),
                None
            ),
            (
                "Karma Police - Live at the Astoria".to_owned(),
                "yes".to_owned(),
                id_of(KARMA_POLICE_LIVE),
                id_of(RADIOHEAD),
                None
            ),
            ("Karma Police".to_owned(), "no".to_owned(), None, None, None),
            ("No Such Song".to_owned(), "no".to_owned(), None, None, None),
        ]
    );
    // The catalog gained nothing by it.
    assert_eq!(count(&s.state, "SELECT COUNT(*) FROM track").await, 0);
    assert_eq!(count(&s.state, "SELECT COUNT(*) FROM artist").await, 0);
    // Each one found knows the album MusicBrainz has it on, for its cover,
    // though the catalog has no track of it.
    assert_eq!(
        count(
            &s.state,
            "SELECT COUNT(*) FROM imported_song
             WHERE matched = 'yes' AND mb_release_group_id IS NOT NULL AND album IS NOT NULL",
        )
        .await,
        2
    );
    assert_eq!(
        count(
            &s.state,
            "SELECT COUNT(*) FROM imported_song
             WHERE matched = 'no' AND mb_release_group_id IS NOT NULL",
        )
        .await,
        0
    );

    let import = import(&s.app, &id).await;
    assert_eq!(import["state"], "done");
    assert_eq!(
        import["songs"],
        json!({ "found": 2, "waiting": 0, "missing": 2 })
    );
    let (status, missing) = get(&s.app, &format!("/api/v1/me/imports/{id}/missing")).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        missing["items"],
        json!([
            { "title": "Karma Police", "artist": "Pete Rivera", "album": null },
            { "title": "No Such Song", "artist": "Radiohead", "album": null },
        ])
    );
}

#[tokio::test]
async fn a_playlist_is_made_whole_and_in_order_once_it_is_all_here() {
    let s = setup().await;
    mount_karma_police(&s.server).await;
    mount_airbag(&s.server).await;
    mount_recordings(
        &s.server,
        "lucky",
        vec![recording(
            LUCKY,
            "Lucky",
            (RADIOHEAD, "Radiohead"),
            "The Help Album",
            259_000,
        )],
    )
    .await;
    // The name is taken.
    post(&s.app, "/api/v1/playlists", json!({ "name": "road trip" })).await;
    let id = start(&s.app, "spotify").await;
    let (status, taken) = send_lists(
        &s.app,
        &id,
        vec![piece(
            "playlist:0",
            "playlist",
            Some("Road Trip"),
            0,
            vec![
                song("Airbag", "Radiohead", Some("OK Computer"), Some(MARCH_1)),
                // Another take than any MusicBrainz has by that name.
                song(
                    "Karma Police - Live in Tokyo",
                    "Radiohead",
                    Some("Live Stuff"),
                    None,
                ),
            ],
        )],
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{taken}");
    assert_eq!(taken, json!({ "taken": 2 }));
    // The rest of the list, in a later piece, and the first piece again.
    let (_, taken) = send_lists(
        &s.app,
        &id,
        vec![
            piece(
                "playlist:0",
                "playlist",
                Some("Road Trip"),
                2,
                vec![
                    // Not on the album named, as far as MusicBrainz says:
                    // not sure enough for a playlist.
                    song("Lucky", "Radiohead", Some("OK Computer"), None),
                    song(
                        "Karma Police",
                        "Radiohead",
                        Some("OK Computer (Deluxe Edition)"),
                        Some(MARCH_2),
                    ),
                ],
            ),
            piece(
                "playlist:0",
                "playlist",
                Some("Road Trip"),
                0,
                vec![song(
                    "Airbag",
                    "Radiohead",
                    Some("OK Computer"),
                    Some(MARCH_1),
                )],
            ),
        ],
    )
    .await;
    assert_eq!(taken, json!({ "taken": 2 }));

    // Neither matching nor creating the playlist starts while it may
    // still have more songs to come.
    s.state.imports.work().await.unwrap();
    assert_eq!(playlists(&s.app).await.len(), 1);
    let before = import(&s.app, &id).await;
    assert_eq!(before["state"], "receiving");
    assert_eq!(before["songs"]["waiting"], 4);
    assert_eq!(before["lists"][0]["waiting"], 4);
    assert_eq!(before["lists"][0]["made"], false);
    assert_eq!(before["lists"][0]["playlist_id"], Value::Null);

    assert_eq!(finish(&s.app, &id).await, StatusCode::NO_CONTENT);
    s.state.imports.work().await.unwrap();

    let made = playlists(&s.app).await;
    let (_, playlist) = made
        .iter()
        .find(|(name, _)| name == "Road Trip (2)")
        .unwrap_or_else(|| panic!("no Road Trip (2) among {made:?}"));
    assert_eq!(
        titles_in(&s.app, playlist).await,
        ["Airbag", "Karma Police"]
    );
    let added: Vec<i64> = sqlx::query_scalar(
        "SELECT e.added_at FROM playlist_entry e JOIN playlist p ON p.id = e.playlist_id
         WHERE p.name = 'Road Trip (2)' ORDER BY e.position",
    )
    .fetch_all(&s.state.db)
    .await
    .unwrap();
    assert_eq!(added, [MARCH_1 / 1000, MARCH_2 / 1000]);

    let after = import(&s.app, &id).await;
    assert_eq!(after["state"], "done");
    let list = &after["lists"][0];
    assert_eq!(list["kind"], "playlist");
    assert_eq!(list["name"], "Road Trip");
    assert_eq!(
        (
            &list["items"],
            &list["found"],
            &list["waiting"],
            &list["missing"]
        ),
        (&json!(4), &json!(2), &json!(0), &json!(2))
    );
    assert_eq!(list["made"], true);
    assert_eq!(list["playlist_id"], playlist.as_str());
    // The two left out are known for what they are, as a play of them
    // would be, though not surely enough to be put in a playlist; neither
    // was brought into the catalog.
    assert_eq!(
        after["songs"],
        json!({ "found": 4, "waiting": 0, "missing": 0 })
    );
    assert_eq!(count(&s.state, "SELECT COUNT(*) FROM track").await, 2);

    let list_id = list["id"].as_str().unwrap();
    let (_, missing) = get(
        &s.app,
        &format!("/api/v1/me/imports/{id}/missing?list={list_id}"),
    )
    .await;
    assert_eq!(
        missing["items"],
        json!([
            { "title": "Karma Police - Live in Tokyo", "artist": "Radiohead", "album": "Live Stuff" },
            { "title": "Lucky", "artist": "Radiohead", "album": "OK Computer" },
        ])
    );

    // Working again makes nothing again.
    s.state.imports.work().await.unwrap();
    assert_eq!(playlists(&s.app).await.len(), 2);
    assert_eq!(titles_in(&s.app, playlist).await.len(), 2);
}

#[tokio::test]
async fn liked_songs_become_favorites_with_nothing_queued_to_fetch() {
    let s = setup().await;
    mount_karma_police(&s.server).await;
    mount_airbag(&s.server).await;
    let id = start(&s.app, "spotify").await;
    send_lists(
        &s.app,
        &id,
        vec![piece(
            "liked",
            "liked",
            None,
            0,
            vec![
                song("Airbag", "Radiohead", Some("OK Computer"), Some(MARCH_1)),
                song("Karma Police", "Radiohead", Some("OK Computer"), None),
                song("No Such Song", "Radiohead", None, None),
            ],
        )],
    )
    .await;
    finish(&s.app, &id).await;

    s.state.imports.work().await.unwrap();

    let (_, favorites) = get(&s.app, "/api/v1/favorites").await;
    let mut titles: Vec<&str> = favorites["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|track| track["title"].as_str().unwrap())
        .collect();
    titles.sort_unstable();
    assert_eq!(titles, ["Airbag", "Karma Police"]);
    let liked: i64 = sqlx::query_scalar(
        "SELECT f.created_at FROM favorite_track f JOIN track t ON t.id = f.track_id
         WHERE t.title = 'Airbag'",
    )
    .fetch_one(&s.state.db)
    .await
    .unwrap();
    assert_eq!(liked, MARCH_1 / 1000);
    assert_eq!(count(&s.state, "SELECT COUNT(*) FROM fetch_job").await, 0);
    let import = import(&s.app, &id).await;
    let list = &import["lists"][0];
    assert_eq!(
        (
            &list["found"],
            &list["missing"],
            &list["made"],
            &list["playlist_id"]
        ),
        (&json!(2), &json!(1), &json!(true), &Value::Null)
    );
}

#[tokio::test]
async fn an_album_goes_into_the_library_and_only_artists_it_shows_are_followed() {
    let s = setup().await;
    mount_album(&s.server).await;
    mount_search(
        &s.server,
        "release-group",
        "releasegroup:\"ok computer\"",
        json!({
            "count": 2,
            "release-groups": [
                {
                    "id": "30000000-0000-4000-8000-000000000001",
                    "title": "OK Computer",
                    "primary-type": "Single",
                    "count": 40,
                    "artist-credit": [{
                        "name": "Radiohead",
                        "artist": { "id": RADIOHEAD, "name": "Radiohead", "sort-name": "Radiohead" },
                    }],
                },
                {
                    "id": ALBUM,
                    "title": "OK Computer",
                    "primary-type": "Album",
                    "count": 30,
                    "artist-credit": [{
                        "name": "Radiohead",
                        "artist": { "id": RADIOHEAD, "name": "Radiohead", "sort-name": "Radiohead" },
                    }],
                },
            ],
        }),
    )
    .await;
    let id = start(&s.app, "spotify").await;
    send_lists(
        &s.app,
        &id,
        vec![
            piece(
                "artists",
                "artists",
                None,
                0,
                vec![
                    json!({ "artist": "radiohead" }),
                    // A name alone is many artists'.
                    json!({ "artist": "Somebody Else" }),
                ],
            ),
            piece(
                "albums",
                "albums",
                None,
                0,
                vec![
                    json!({ "title": "OK Computer (Deluxe Edition)", "artist": "Radiohead" }),
                    json!({ "title": "No Such Album", "artist": "Radiohead" }),
                ],
            ),
        ],
    )
    .await;
    finish(&s.app, &id).await;

    s.state.imports.work().await.unwrap();

    let (_, albums) = get(&s.app, "/api/v1/me/albums").await;
    let titles: Vec<&str> = albums["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|album| album["title"].as_str().unwrap())
        .collect();
    assert_eq!(titles, ["OK Computer"]);
    let (_, artists) = get(&s.app, "/api/v1/me/artists").await;
    let followed: Vec<&str> = artists["items"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|artist| artist["following"] == true)
        .map(|artist| artist["name"].as_str().unwrap())
        .collect();
    assert_eq!(followed, ["Radiohead"]);

    let import = import(&s.app, &id).await;
    assert_eq!(import["state"], "done");
    let by_kind = |kind: &str| {
        import["lists"]
            .as_array()
            .unwrap()
            .iter()
            .find(|list| list["kind"] == kind)
            .cloned()
            .unwrap()
    };
    for kind in ["albums", "artists"] {
        let list = by_kind(kind);
        assert_eq!(
            (
                &list["items"],
                &list["found"],
                &list["missing"],
                &list["made"]
            ),
            (&json!(2), &json!(1), &json!(1), &json!(true)),
            "{kind}"
        );
    }
    let list = by_kind("artists");
    let (_, missing) = get(
        &s.app,
        &format!(
            "/api/v1/me/imports/{id}/missing?list={}",
            list["id"].as_str().unwrap()
        ),
    )
    .await;
    assert_eq!(
        missing["items"],
        json!([{ "title": null, "artist": "Somebody Else", "album": null }])
    );
}

#[tokio::test]
async fn youtube_history_uses_export_metadata_and_catalog_tracks_without_lookups() {
    let s = setup().await;
    let track = modulo_server::links::add_songs(
        &s.state.db,
        &LinkPreview {
            url: "https://music.youtube.com/watch?v=aaaaaaaaaaa".to_owned(),
            title: "Known Song".to_owned(),
            artist: "Known Artist".to_owned(),
            kind: "Single".to_owned(),
            year: None,
            picture: None,
            tracks: vec![LinkTrack {
                position: 1,
                title: "Known Song".to_owned(),
                artist: "Known Artist".to_owned(),
                duration_ms: Some(200_000),
                source: "aaaaaaaaaaa".to_owned(),
                picture: None,
            }],
            is_list: false,
        },
    )
    .await
    .unwrap()[0];

    let id = start(&s.app, "youtube_music").await;
    send_plays(
        &s.app,
        &id,
        vec![
            json!({ "at": MARCH_1, "ext_id": "aaaaaaaaaaa", "title": "Known Upload" }),
            json!({
                "at": MARCH_2, "ext_id": "bbbbbbbbbbb", "title": "Export Song",
                "artist": "Export Artist", "album": "Export Album",
            }),
        ],
    )
    .await;
    send_lists(
        &s.app,
        &id,
        vec![piece(
            "artists",
            "artists",
            None,
            0,
            vec![json!({ "artist": "Known Artist" })],
        )],
    )
    .await;
    s.state.imports.work().await.unwrap();
    let receiving = import(&s.app, &id).await;
    assert_eq!(receiving["state"], "receiving");
    assert_eq!(receiving["songs"]["waiting"], 2);
    finish(&s.app, &id).await;

    let links = Arc::new(Links::with(Some(Box::new(UnaskedYtDlp)), None));
    let importer = Importer::new(s.state.db.clone(), Arc::clone(&s.state.musicbrainz), links);
    importer.work().await.unwrap();

    let import = import(&s.app, &id).await;
    assert_eq!(import["state"], "done");
    assert_eq!(import["plays"], 2);
    assert_eq!(
        import["songs"],
        json!({ "found": 2, "waiting": 0, "missing": 0 })
    );
    assert_eq!(import["lists"][0]["found"], 1);

    let linked: Vec<(String, Option<Uuid>)> =
        sqlx::query_as("SELECT ext_id, track_id FROM imported_song ORDER BY ext_id")
            .fetch_all(&s.state.db)
            .await
            .unwrap();
    assert_eq!(
        linked,
        [
            ("aaaaaaaaaaa".to_owned(), Some(track)),
            ("bbbbbbbbbbb".to_owned(), None)
        ]
    );
    let track_count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM track")
        .fetch_one(&s.state.db)
        .await
        .unwrap();
    assert_eq!(track_count, 1);
    let asked = s.server.received_requests().await.unwrap();
    assert!(asked.is_empty(), "{asked:?}");
}

#[tokio::test]
async fn youtube_subscriptions_can_match_artists_from_earlier_listening_history() {
    let s = setup().await;
    let history = start(&s.app, "youtube_music").await;
    send_plays(
        &s.app,
        &history,
        vec![json!({
            "at": MARCH_1, "ext_id": "aaaaaaaaaaa", "title": "New Song",
            "artist": "New Artist - Topic",
        })],
    )
    .await;
    finish(&s.app, &history).await;
    s.state.imports.work().await.unwrap();

    let subscriptions = start(&s.app, "youtube_music").await;
    send_lists(
        &s.app,
        &subscriptions,
        vec![piece(
            "artists",
            "artists",
            None,
            0,
            vec![
                json!({ "artist": "New Artist Official" }),
                json!({ "artist": "Ordinary Channel" }),
            ],
        )],
    )
    .await;
    finish(&s.app, &subscriptions).await;
    s.state.imports.work().await.unwrap();

    let imported = import(&s.app, &subscriptions).await;
    assert_eq!(imported["state"], "done");
    assert_eq!(imported["lists"][0]["found"], 1);
    assert_eq!(imported["lists"][0]["missing"], 1);
    let (_, artists) = get(&s.app, "/api/v1/me/artists").await;
    let artists = artists["items"].as_array().unwrap();
    assert_eq!(artists.len(), 1);
    assert_eq!(artists[0]["name"], "New Artist");
    assert_eq!(artists[0]["following"], true);
    assert!(s.server.received_requests().await.unwrap().is_empty());
}

#[tokio::test]
async fn a_youtube_video_is_brought_in_as_itself_without_asking_musicbrainz() {
    let s = setup().await;
    // One the catalog has already, as a song from a link.
    let known = LinkPreview {
        url: "https://music.youtube.com/watch?v=aaaaaaaaaaa".to_owned(),
        title: "Known Song".to_owned(),
        artist: "Known Artist".to_owned(),
        kind: "Single".to_owned(),
        year: None,
        picture: None,
        tracks: vec![LinkTrack {
            position: 1,
            title: "Known Song".to_owned(),
            artist: "Known Artist".to_owned(),
            duration_ms: Some(200_000),
            source: "aaaaaaaaaaa".to_owned(),
            picture: None,
        }],
        is_list: false,
    };
    modulo_server::links::add_songs(&s.state.db, &known)
        .await
        .unwrap();

    let id = start(&s.app, "youtube_music").await;
    // The export's history names one of the playlist's videos.
    let mut watched = play("Song D (Official Video)", "Artist D - Topic", None, MARCH_1);
    watched["ext_id"] = json!("ddddddddddd");
    watched["listened_ms"] = Value::Null;
    send_plays(&s.app, &id, vec![watched]).await;
    send_lists(
        &s.app,
        &id,
        vec![
            piece(
                "playlist:mix",
                "playlist",
                Some("Mix"),
                0,
                vec![
                    json!({ "ext_id": "aaaaaaaaaaa" }),
                    json!({ "ext_id": "bbbbbbbbbbb" }),
                    // Named nowhere, and the server has no yt-dlp to read it.
                    json!({ "ext_id": "ccccccccccc" }),
                    json!({ "ext_id": "ddddddddddd" }),
                ],
            ),
            // Its library file names another.
            piece(
                "liked",
                "liked",
                None,
                0,
                vec![json!({
                    "ext_id": "bbbbbbbbbbb",
                    "title": "Song B",
                    "artist": "Artist B - Topic",
                    "album": "Album B",
                })],
            ),
        ],
    )
    .await;
    finish(&s.app, &id).await;

    s.state.imports.work().await.unwrap();

    let made = playlists(&s.app).await;
    let (_, playlist) = made.iter().find(|(name, _)| name == "Mix").unwrap();
    assert_eq!(
        titles_in(&s.app, playlist).await,
        ["Known Song", "Song B", "Song D"]
    );
    let sources: Vec<(String, String)> = sqlx::query_as(
        "SELECT t.title, s.source FROM track_source s JOIN track t ON t.id = s.track_id
         ORDER BY s.source",
    )
    .fetch_all(&s.state.db)
    .await
    .unwrap();
    assert_eq!(
        sources,
        [
            ("Known Song".to_owned(), "aaaaaaaaaaa".to_owned()),
            ("Song B".to_owned(), "bbbbbbbbbbb".to_owned()),
            ("Song D".to_owned(), "ddddddddddd".to_owned()),
        ]
    );
    let by: String = sqlx::query_scalar(
        "SELECT a.name FROM artist a JOIN track_artist ta ON ta.artist_id = a.id
         JOIN track t ON t.id = ta.track_id WHERE t.title = 'Song B'",
    )
    .fetch_one(&s.state.db)
    .await
    .unwrap();
    assert_eq!(by, "Artist B");

    let import = import(&s.app, &id).await;
    let list = import["lists"]
        .as_array()
        .unwrap()
        .iter()
        .find(|list| list["kind"] == "playlist")
        .unwrap();
    assert_eq!((&list["found"], &list["missing"]), (&json!(3), &json!(1)));
    let (_, missing) = get(
        &s.app,
        &format!(
            "/api/v1/me/imports/{id}/missing?list={}",
            list["id"].as_str().unwrap()
        ),
    )
    .await;
    assert_eq!(
        missing["items"],
        json!([{ "title": "ccccccccccc", "artist": null, "album": null }])
    );
    // MusicBrainz was asked nothing: each is the video itself.
    let asked = s.server.received_requests().await.unwrap();
    assert!(asked.is_empty(), "{asked:?}");
}

/// A yt-dlp that is there, and is never asked anything.
struct UnaskedYtDlp;

impl Runner for UnaskedYtDlp {
    fn run<'a>(
        &'a self,
        arguments: &'a [String],
        _limit: std::time::Duration,
    ) -> BoxFuture<'a, Result<Output, RunError>> {
        Box::pin(async move { panic!("yt-dlp was asked {arguments:?}") })
    }
}

#[tokio::test]
async fn a_lists_song_musicbrainz_lacks_is_brought_in_from_youtube_music() {
    let s = setup().await;
    // YouTube Music has DEMISE by bookworm, whatever is searched for.
    let answer = std::fs::read_to_string(
        std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("tests/fixtures/youtube_music/search_bookworm_songs.json"),
    )
    .unwrap();
    Mock::given(method("POST"))
        .and(path("/youtubei/v1/search"))
        .respond_with(ResponseTemplate::new(200).set_body_raw(answer, "application/json"))
        .mount(&s.server)
        .await;
    let host = reqwest::Url::parse(&s.server.uri()).unwrap();
    let links = Arc::new(Links::with(
        Some(Box::new(UnaskedYtDlp)),
        Some(Direct::with_hosts(host.clone(), host)),
    ));
    let importer = Importer::new(s.state.db.clone(), Arc::clone(&s.state.musicbrainz), links);

    let id = start(&s.app, "spotify").await;
    send_plays(
        &s.app,
        &id,
        vec![play("Caligari", "bookworm.", None, MARCH_1)],
    )
    .await;
    send_lists(
        &s.app,
        &id,
        vec![piece(
            "playlist:0",
            "playlist",
            Some("Finds"),
            0,
            vec![
                song("DEMISE", "bookworm", Some("A New Beginning"), None),
                // What it finds is somebody else's song of that name.
                song("DEMISE", "Somebody Else", None, None),
            ],
        )],
    )
    .await;
    finish(&s.app, &id).await;

    importer.work().await.unwrap();

    let made = playlists(&s.app).await;
    assert_eq!(titles_in(&s.app, &made[0].1).await, ["DEMISE"]);
    let sources: Vec<String> = sqlx::query_scalar("SELECT source FROM track_source")
        .fetch_all(&s.state.db)
        .await
        .unwrap();
    assert_eq!(sources, ["qj9kRCH6VY0"]);
    let import = import(&s.app, &id).await;
    let list = &import["lists"][0];
    assert_eq!((&list["found"], &list["missing"]), (&json!(1), &json!(1)));
    // A song only plays name is not looked for there: it would have to be
    // brought into the catalog to be known by it.
    assert_eq!(
        import["songs"],
        json!({ "found": 1, "waiting": 0, "missing": 2 })
    );
    assert_eq!(count(&s.state, "SELECT COUNT(*) FROM track").await, 1);
}

#[tokio::test]
async fn what_was_left_undone_is_gone_on_with_after_a_restart() {
    let s = setup().await;
    // MusicBrainz is too busy to answer, for as long as it is asked again.
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(503))
        .up_to_n_times(5)
        .with_priority(1)
        .mount(&s.server)
        .await;
    mount_airbag(&s.server).await;
    let id = start(&s.app, "spotify").await;
    send_lists(
        &s.app,
        &id,
        vec![piece(
            "playlist:0",
            "playlist",
            Some("Mornings"),
            0,
            vec![song("Airbag", "Radiohead", Some("OK Computer"), None)],
        )],
    )
    .await;
    finish(&s.app, &id).await;

    // It cannot go on, and says so; nothing is given up on.
    assert!(s.state.imports.work().await.is_err());
    assert!(playlists(&s.app).await.is_empty());
    let waiting = import(&s.app, &id).await;
    assert_eq!(waiting["state"], "matching");
    assert_eq!(waiting["lists"][0]["waiting"], 1);

    // The server starts again, with all it knows in its database.
    let restarted = TestApp::on(&s.server)
        .database(s.state.db.clone())
        .state()
        .await;
    restarted.imports.work().await.unwrap();

    let made = playlists(&s.app).await;
    assert_eq!(made.len(), 1);
    assert_eq!(made[0].0, "Mornings");
    assert_eq!(titles_in(&s.app, &made[0].1).await, ["Airbag"]);
    assert_eq!(import(&s.app, &id).await["state"], "done");
}

#[tokio::test]
async fn the_same_export_brought_in_twice_makes_nothing_twice() {
    let s = setup().await;
    mount_karma_police(&s.server).await;
    mount_airbag(&s.server).await;
    let bring_in = async |songs: Vec<Value>| {
        let id = start(&s.app, "spotify").await;
        send_plays(
            &s.app,
            &id,
            vec![play("Airbag", "Radiohead", Some("OK Computer"), MARCH_1)],
        )
        .await;
        send_lists(
            &s.app,
            &id,
            vec![
                piece("playlist:0", "playlist", Some("Mornings"), 0, songs.clone()),
                piece("liked", "liked", None, 0, songs),
            ],
        )
        .await;
        finish(&s.app, &id).await;
        s.state.imports.work().await.unwrap();
        id
    };
    let airbag = song("Airbag", "Radiohead", Some("OK Computer"), None);
    let karma_police = song("Karma Police", "Radiohead", Some("OK Computer"), None);

    let first = bring_in(vec![airbag.clone()]).await;
    // A later export of the same account: the playlist has grown.
    let second = bring_in(vec![airbag, karma_police]).await;

    let made = playlists(&s.app).await;
    assert_eq!(made.len(), 1, "{made:?}");
    assert_eq!(
        titles_in(&s.app, &made[0].1).await,
        ["Airbag", "Karma Police"]
    );
    assert_eq!(
        count(&s.state, "SELECT COUNT(*) FROM favorite_track").await,
        2
    );
    assert_eq!(
        count(&s.state, "SELECT COUNT(*) FROM imported_play").await,
        1
    );
    for id in [&first, &second] {
        let import = import(&s.app, id).await;
        assert_eq!(
            import["lists"][0]["playlist_id"],
            made[0].1.as_str(),
            "{import}"
        );
    }
}

#[tokio::test]
async fn removing_an_import_leaves_what_it_made() {
    let s = setup().await;
    mount_airbag(&s.server).await;
    let id = start(&s.app, "spotify").await;
    send_plays(
        &s.app,
        &id,
        vec![play("Airbag", "Radiohead", None, MARCH_1)],
    )
    .await;
    send_lists(
        &s.app,
        &id,
        vec![
            piece(
                "playlist:0",
                "playlist",
                Some("Mornings"),
                0,
                vec![song("Airbag", "Radiohead", Some("OK Computer"), None)],
            ),
            piece(
                "liked",
                "liked",
                None,
                0,
                vec![song("Airbag", "Radiohead", Some("OK Computer"), None)],
            ),
        ],
    )
    .await;
    finish(&s.app, &id).await;
    s.state.imports.work().await.unwrap();

    let request = Request::delete(format!("/api/v1/me/imports/{id}"))
        .body(Body::empty())
        .unwrap();
    let (status, _) = send(&s.app, request).await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    let (_, all) = get(&s.app, "/api/v1/me/imports").await;
    assert_eq!(all["items"], json!([]));
    for table in [
        "SELECT COUNT(*) FROM imported_play",
        "SELECT COUNT(*) FROM imported_song",
        "SELECT COUNT(*) FROM imported_list",
        "SELECT COUNT(*) FROM imported_list_item",
    ] {
        assert_eq!(count(&s.state, table).await, 0, "{table}");
    }
    // The playlist and the favorite are the person's own.
    let made = playlists(&s.app).await;
    assert_eq!(made.len(), 1);
    assert_eq!(titles_in(&s.app, &made[0].1).await, ["Airbag"]);
    assert_eq!(
        count(&s.state, "SELECT COUNT(*) FROM favorite_track").await,
        1
    );

    let request = Request::delete(format!("/api/v1/me/imports/{id}"))
        .body(Body::empty())
        .unwrap();
    assert_eq!(send(&s.app, request).await.0, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn nobody_sees_or_changes_anybody_elses_import() {
    let s = setup().await;
    let id = start(&s.app, "spotify").await;
    send_plays(
        &s.app,
        &id,
        vec![play("Airbag", "Radiohead", None, MARCH_1)],
    )
    .await;
    crate::support::signed_in(&s.state.db, "sam", false, "sam").await;
    let as_sam = |request: axum::http::request::Builder, body: Option<Value>| {
        let request = request.header(header::AUTHORIZATION, "Bearer sam");
        match body {
            Some(body) => request
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(body.to_string()))
                .unwrap(),
            None => request.body(Body::empty()).unwrap(),
        }
    };

    let (status, theirs) = send(&s.app, as_sam(Request::get("/api/v1/me/imports"), None)).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(theirs["items"], json!([]));

    let address = format!("/api/v1/me/imports/{id}");
    let plays = json!({ "plays": [play("Lucky", "Radiohead", None, MARCH_2)] });
    let lists = json!({ "lists": [piece("liked", "liked", None, 0, vec![])] });
    for request in [
        as_sam(Request::post(format!("{address}/plays")), Some(plays)),
        as_sam(Request::post(format!("{address}/lists")), Some(lists)),
        as_sam(Request::post(format!("{address}/finish")), None),
        as_sam(Request::get(format!("{address}/missing")), None),
        as_sam(Request::delete(&address), None),
    ] {
        let what = format!("{} {}", request.method(), request.uri());
        let (status, body) = send(&s.app, request).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{what}: {body}");
    }
    let mine = import(&s.app, &id).await;
    assert_eq!(
        (&mine["plays"], &mine["state"]),
        (&json!(1), &json!("receiving"))
    );

    // A list of another import is no list of this one.
    let (status, _) = get(
        &s.app,
        &format!("{address}/missing?list={}", Uuid::now_v7()),
    )
    .await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn what_cannot_be_taken_is_refused() {
    let s = setup().await;
    let (status, refused) = post(&s.app, "/api/v1/me/imports", json!({ "service": "tidal" })).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{refused}");

    let id = start(&s.app, "spotify").await;
    let too_many: Vec<Value> = (0..1001)
        .map(|n| play("Airbag", "Radiohead", None, MARCH_1 + n))
        .collect();
    let (status, _) = send_plays(&s.app, &id, too_many).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let (status, _) = send_lists(&s.app, &id, vec![piece("x", "podcasts", None, 0, vec![])]).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let many: Vec<Value> = (0..2001)
        .map(|n| song(&format!("Song {n}"), "Radiohead", None, None))
        .collect();
    let (status, _) = send_lists(&s.app, &id, vec![piece("liked", "liked", None, 0, many)]).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(import(&s.app, &id).await["plays"], 0);

    let unknown = Uuid::now_v7().to_string();
    let (status, _) = send_plays(&s.app, &unknown, vec![]).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(finish(&s.app, &unknown).await, StatusCode::NOT_FOUND);

    // Once it is all here, nothing more is taken for it.
    assert_eq!(finish(&s.app, &id).await, StatusCode::NO_CONTENT);
    assert_eq!(finish(&s.app, &id).await, StatusCode::NO_CONTENT);
    let (status, refused) = send_plays(
        &s.app,
        &id,
        vec![play("Airbag", "Radiohead", None, MARCH_1)],
    )
    .await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(refused["error"]["code"], "import_finished");
    let (status, refused) =
        send_lists(&s.app, &id, vec![piece("liked", "liked", None, 0, vec![])]).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(refused["error"]["code"], "import_finished");
}

#[tokio::test]
async fn the_server_says_it_takes_imports() {
    let s = setup().await;
    let (_, can) = get(&s.app, "/api/v1/capabilities").await;
    assert_eq!(can["imports"], true);
}
