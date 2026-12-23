//! Recommendations.

use std::sync::Arc;

use crate::support::get;
use axum::Router;
use axum::http::StatusCode;
use modulo_server::discover::{Discovery, Round};
use modulo_server::imports::{self, PlayIn};
use modulo_server::listenbrainz::ListenBrainz;
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use sqlx::SqlitePool;
use uuid::Uuid;
use wiremock::matchers::{method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

const RADIOHEAD: &str = "a74b1b7f-71a5-4011-9441-d0b5e4122711";
const NIRVANA: &str = "5b11f4ce-a62d-471e-81fc-a69a8278c7da";
const MUSE: &str = "9c9f1380-2516-4fc9-a3e6-f9f61941d090";

struct Server {
    app: Router,
    state: AppState,
    musicbrainz: MockServer,
    /// The administrator, whom the plain HTTP helpers sign in as.
    admin: Uuid,
}

async fn server() -> Server {
    let musicbrainz = MockServer::start().await;
    let state = crate::support::state(&musicbrainz).await;
    let admin: Uuid = sqlx::query_scalar("SELECT id FROM account WHERE username = 'admin'")
        .fetch_one(&state.db)
        .await
        .unwrap();
    Server {
        app: api::router(state.clone()),
        state,
        musicbrainz,
        admin,
    }
}

/// Puts an artist in the catalog and returns its ID.
async fn artist(db: &SqlitePool, name: &str, mbid: Option<&str>) -> Uuid {
    let id = Uuid::now_v7();
    sqlx::query("INSERT INTO artist (id, mb_artist_id, name, sort_name) VALUES (?, ?, ?, ?)")
        .bind(id)
        .bind(mbid.map(|mbid| Uuid::parse_str(mbid).unwrap()))
        .bind(name)
        .bind(name)
        .execute(db)
        .await
        .unwrap();
    id
}

/// Puts an album of one track by `artist` in the catalog, with audio, and
/// returns the album's and the track's IDs.
async fn album(db: &SqlitePool, artist: Uuid, title: &str, year: &str) -> (Uuid, Uuid) {
    let (album, track) = (Uuid::now_v7(), Uuid::now_v7());
    sqlx::query(
        "INSERT INTO album (id, title, kind, first_release_date) VALUES (?, ?, 'Album', ?)",
    )
    .bind(album)
    .bind(title)
    .bind(year)
    .execute(db)
    .await
    .unwrap();
    sqlx::query("INSERT INTO track (id, title) VALUES (?, ?)")
        .bind(track)
        .bind(format!("{title}, track one"))
        .execute(db)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO album_artist (album_id, position, artist_id, credited_name, join_phrase)
         SELECT ?, 0, id, name, '' FROM artist WHERE id = ?",
    )
    .bind(album)
    .bind(artist)
    .execute(db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO track_artist (track_id, position, artist_id, credited_name, join_phrase)
         SELECT ?, 0, id, name, '' FROM artist WHERE id = ?",
    )
    .bind(track)
    .bind(artist)
    .execute(db)
    .await
    .unwrap();
    sqlx::query("INSERT INTO album_track (album_id, disc, position, track_id) VALUES (?, 1, 1, ?)")
        .bind(album)
        .bind(track)
        .execute(db)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO rendition (id, track_id, provider, provider_ref, codec, lossless)
         VALUES (?, ?, 'local', ?, 'flac', 1)",
    )
    .bind(Uuid::now_v7())
    .bind(track)
    .bind(format!("{title}.flac"))
    .execute(db)
    .await
    .unwrap();
    (album, track)
}

async fn account(db: &SqlitePool, name: &str) -> Uuid {
    auth::store::create_user(db, name, "!", false)
        .await
        .unwrap()
        .id
}

async fn played(db: &SqlitePool, account: Uuid, track: Uuid) {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;
    modulo_server::plays::record(
        db,
        account,
        &[modulo_server::plays::Play {
            track_id: track,
            played_at: now - 3_600_000,
            listened_ms: 120_000,
            ..Default::default()
        }],
    )
    .await
    .unwrap();
}

impl Server {
    async fn sections(&self) -> Vec<Value> {
        let (status, body) = get(&self.app, "/api/v1/recommendations").await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["sections"].as_array().unwrap().clone()
    }
}

/// The section of `kind`, which must be there.
fn section<'a>(sections: &'a [Value], kind: &str) -> &'a Value {
    sections
        .iter()
        .find(|section| section["kind"] == kind)
        .unwrap_or_else(|| panic!("no {kind} among {sections:?}"))
}

fn kinds(sections: &[Value]) -> Vec<&str> {
    sections
        .iter()
        .map(|section| section["kind"].as_str().unwrap())
        .collect()
}

fn titles(section: &Value) -> Vec<&str> {
    section["albums"]
        .as_array()
        .unwrap()
        .iter()
        .map(|album| album["title"].as_str().unwrap())
        .collect()
}

#[tokio::test]
async fn nothing_played_nothing_recommended() {
    let server = server().await;
    assert!(server.sections().await.is_empty());
}

#[tokio::test]
async fn imported_plays_supply_personal_album_recommendations() {
    let server = server().await;
    let db = &server.state.db;
    let radiohead = artist(db, "Radiohead", Some(RADIOHEAD)).await;
    let (_, track) = album(db, radiohead, "OK Computer", "1997").await;
    album(db, radiohead, "Kid A", "2000").await;
    let id = imports::create(db, server.admin, "youtube_music")
        .await
        .unwrap()
        .unwrap();
    imports::take_plays(
        db,
        server.admin,
        id,
        &[PlayIn {
            at: modulo_server::time::unix_ms() - 3600_000,
            title: Some("OK Computer, track one".to_owned()),
            artist: Some("Radiohead".to_owned()),
            ext_id: Some("abcdefghijk".to_owned()),
            ..PlayIn::default()
        }],
    )
    .await
    .unwrap();
    sqlx::query("UPDATE imported_song SET track_id = ?")
        .bind(track)
        .execute(db)
        .await
        .unwrap();
    assert!(server.sections().await.is_empty());
    imports::finish(db, server.admin, id).await.unwrap();

    let sections = server.sections().await;
    assert_eq!(titles(section(&sections, "jump_back_in")), ["OK Computer"]);
    assert_eq!(titles(section(&sections, "your_artists")), ["Kid A"]);
    let other = account(db, "someone else").await;
    let other_home = modulo_server::discover::recommend(db, other, true)
        .await
        .unwrap();
    assert!(other_home.sections.is_empty());
}

#[tokio::test]
async fn youtube_history_offers_replayable_videos_without_catalog_tracks() {
    let musicbrainz = MockServer::start().await;
    let server = crate::support::TestApp::on(&musicbrainz)
        .admin()
        .ytdlp(Some("yt-dlp".into()))
        .build()
        .await;
    let db = &server.state.db;
    let admin: Uuid = sqlx::query_scalar("SELECT id FROM account WHERE username = 'admin'")
        .fetch_one(db)
        .await
        .unwrap();
    let now = modulo_server::time::unix_ms();
    let watched = |id: &str, title: &str, ago: i64| PlayIn {
        at: now - ago,
        title: Some(title.to_owned()),
        ext_id: Some(id.to_owned()),
        ..PlayIn::default()
    };
    let id = imports::create(db, admin, "youtube_music")
        .await
        .unwrap()
        .unwrap();
    imports::take_plays(
        db,
        admin,
        id,
        &[
            watched("aaaaaaaaaaa", "Once", 1000),
            watched("bbbbbbbbbbb", "Twice", 2000),
            watched("bbbbbbbbbbb", "Twice", 3000),
        ],
    )
    .await
    .unwrap();
    imports::finish(db, admin, id).await.unwrap();

    let (status, home) = get(&server.router, "/api/v1/recommendations").await;
    assert_eq!(status, StatusCode::OK, "{home}");
    let sections = home["sections"].as_array().unwrap();
    let jump = section(sections, "jump_back_in");
    assert_eq!(jump["albums"], json!([]));
    let songs = jump["songs"].as_array().unwrap();
    assert_eq!(songs.len(), 2);
    assert_eq!(songs[0]["video_id"], "aaaaaaaaaaa");
    assert_eq!(songs[0]["title"], "Once");
    assert_eq!(songs[0]["last_played"], now - 1000);
    assert_eq!(songs[0]["track_id"], Value::Null);
    assert_eq!(songs[1]["title"], "Twice");

    // Once the catalog gains the song through its source, Home offers
    // its album in the same place and uses the earlier imported plays.
    let artist = artist(db, "A musician", None).await;
    let (_, track) = album(db, artist, "Once", "2026").await;
    sqlx::query("INSERT INTO track_source (track_id, source) VALUES (?, 'aaaaaaaaaaa')")
        .bind(track)
        .execute(db)
        .await
        .unwrap();
    let (status, home) = get(&server.router, "/api/v1/recommendations").await;
    assert_eq!(status, StatusCode::OK, "{home}");
    let jump = section(home["sections"].as_array().unwrap(), "jump_back_in");
    assert_eq!(titles(jump), ["Once"]);
    assert_eq!(jump["albums"][0]["last_played"], now - 1000);
    assert_eq!(jump["songs"].as_array().unwrap().len(), 1);
    assert_eq!(jump["songs"][0]["title"], "Twice");

    let other = account(db, "someone else").await;
    assert!(
        modulo_server::discover::recommend(db, other, true)
            .await
            .unwrap()
            .sections
            .is_empty()
    );
    assert!(musicbrainz.received_requests().await.unwrap().is_empty());
}

#[tokio::test]
async fn more_albums_by_the_artists_you_play_that_you_have_not_played() {
    let server = server().await;
    let db = &server.state.db;
    let radiohead = artist(db, "Radiohead", Some(RADIOHEAD)).await;
    let (_, airbag) = album(db, radiohead, "OK Computer", "1997").await;
    let (kid_a, _) = album(db, radiohead, "Kid A", "2000").await;
    played(db, server.admin, airbag).await;

    let sections = server.sections().await;

    let yours = section(&sections, "your_artists");
    assert_eq!(yours["title"], "More from artists you play");
    assert_eq!(titles(yours), ["Kid A"]);
    let kid_a_json = &yours["albums"][0];
    assert_eq!(kid_a_json["catalog_id"], kid_a.to_string());
    assert_eq!(kid_a_json["artist"], "Radiohead");
    assert_eq!(kid_a_json["year"], "2000");
    assert_eq!(kid_a_json["playable"], true);
}

#[tokio::test]
async fn favorites_count_too() {
    let server = server().await;
    let db = &server.state.db;
    let radiohead = artist(db, "Radiohead", None).await;
    let (_, airbag) = album(db, radiohead, "OK Computer", "1997").await;
    album(db, radiohead, "Kid A", "2000").await;
    modulo_server::collections::add_favorite(db, server.admin, airbag)
        .await
        .unwrap();

    let sections = server.sections().await;

    // A favorite never played still says the artist is liked; its album
    // has not been played, so it is suggested too.
    assert_eq!(titles(&sections[0]), ["Kid A", "OK Computer"]);
}

#[tokio::test]
async fn what_others_play_is_never_suggested() {
    let server = server().await;
    let db = &server.state.db;
    let band = artist(db, "Someone", None).await;
    let (_, track) = album(db, band, "Their Album", "2001").await;
    for name in ["sam", "kim", "lee"] {
        let other = account(db, name).await;
        played(db, other, track).await;
    }

    // Each account's listening is its own: however many others play an
    // album, it tells nobody else anything.
    assert!(server.sections().await.is_empty());
}

async fn mount_listenbrainz(server: &MockServer, ok: bool) {
    let response = if ok {
        ResponseTemplate::new(200).set_body_raw(
            std::fs::read_to_string(
                std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                    .join("tests/fixtures/listenbrainz/similar_artists_radiohead.json"),
            )
            .unwrap(),
            "application/json",
        )
    } else {
        ResponseTemplate::new(500)
    };
    Mock::given(method("GET"))
        .and(path("/similar-artists/json"))
        .and(query_param("artist_mbids", RADIOHEAD))
        .respond_with(response)
        .mount(server)
        .await;
}

async fn mount_albums_of(musicbrainz: &MockServer, artist: &str, albums: Value) {
    Mock::given(method("GET"))
        .and(path("/ws/2/release-group"))
        .and(query_param(
            "query",
            format!("arid:{artist} AND primarytype:album AND status:official").as_str(),
        ))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "count": albums.as_array().unwrap().len(),
            "release-groups": albums
        })))
        .mount(musicbrainz)
        .await;
}

#[tokio::test]
async fn artists_like_yours_are_suggested_with_their_best_known_albums() {
    let server = server().await;
    let db = &server.state.db;
    let radiohead = artist(db, "Radiohead", Some(RADIOHEAD)).await;
    let (_, airbag) = album(db, radiohead, "OK Computer", "1997").await;
    played(db, server.admin, airbag).await;
    // Muse is in the catalog already; Nirvana is not.
    let muse = artist(db, "Muse", Some(MUSE)).await;
    let (absolution, _) = album(db, muse, "Absolution", "2003").await;

    let listenbrainz = MockServer::start().await;
    mount_listenbrainz(&listenbrainz, true).await;
    mount_albums_of(
        &server.musicbrainz,
        NIRVANA,
        json!([
            { "id": "1b022e01-4da6-387b-8658-8678046e4cef", "title": "Nevermind",
              "primary-type": "Album", "first-release-date": "1991-09-24",
              "count": 150, "secondary-types": [] },
            { "id": "2b022e01-4da6-387b-8658-8678046e4cef", "title": "MTV Unplugged in New York",
              "primary-type": "Album", "first-release-date": "1994-11-01",
              "count": 90, "secondary-types": ["Live"] },
            { "id": "3b022e01-4da6-387b-8658-8678046e4cef", "title": "In Utero",
              "primary-type": "Album", "first-release-date": "1993-09-13",
              "count": 120, "secondary-types": [] }
        ]),
    )
    .await;
    // Everyone else in the fixture has no albums MusicBrainz knows of.
    Mock::given(method("GET"))
        .and(path("/ws/2/release-group"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "count": 0, "release-groups": []
        })))
        .with_priority(10)
        .mount(&server.musicbrainz)
        .await;
    let discovery = Discovery::new(
        db.clone(),
        Arc::clone(&server.state.musicbrainz),
        Some(ListenBrainz::new(&listenbrainz.uri(), "modulo-tests").unwrap()),
    );

    let round = discovery.run_round().await.unwrap();
    assert_eq!(round.similar, 1);
    assert!(round.albums >= 1, "{round:?}");

    let sections = server.sections().await;
    let like = sections
        .iter()
        .find(|section| section["kind"] == "similar_artists")
        .expect("a section of similar artists");
    assert_eq!(like["title"], "Artists like Radiohead");
    let albums = like["albums"].as_array().unwrap();
    // Nirvana's best-known studio albums, not their live one.
    assert_eq!(albums[0]["title"], "Nevermind");
    assert_eq!(albums[0]["artist"], "Nirvana");
    assert_eq!(albums[0]["catalog_id"], Value::Null);
    assert_eq!(
        albums[0]["musicbrainz_id"],
        "1b022e01-4da6-387b-8658-8678046e4cef"
    );
    assert_eq!(albums[1]["title"], "In Utero");
    // Muse, from the catalog.
    let absolution_json = albums
        .iter()
        .find(|album| album["title"] == "Absolution")
        .unwrap();
    assert_eq!(absolution_json["catalog_id"], absolution.to_string());

    // Kept for a week: nothing more to ask for now.
    assert_eq!(discovery.run_round().await.unwrap(), Round::default());
}

#[tokio::test]
async fn without_listenbrainz_the_rest_still_works() {
    let server = server().await;
    let db = &server.state.db;
    let radiohead = artist(db, "Radiohead", Some(RADIOHEAD)).await;
    let (_, airbag) = album(db, radiohead, "OK Computer", "1997").await;
    album(db, radiohead, "Kid A", "2000").await;
    played(db, server.admin, airbag).await;
    let listenbrainz = MockServer::start().await;
    mount_listenbrainz(&listenbrainz, false).await;
    let discovery = Discovery::new(
        db.clone(),
        Arc::clone(&server.state.musicbrainz),
        Some(ListenBrainz::new(&listenbrainz.uri(), "modulo-tests").unwrap()),
    );

    let round = discovery.run_round().await.unwrap();

    assert_eq!(round.failed, 1);
    let sections = server.sections().await;
    assert_eq!(kinds(&sections), ["jump_back_in", "your_artists"]);
}

#[tokio::test]
async fn albums_played_lately_are_there_to_jump_back_into() {
    let server = server().await;
    let db = &server.state.db;
    let radiohead = artist(db, "Radiohead", None).await;
    let (_, airbag) = album(db, radiohead, "OK Computer", "1997").await;
    let (_, idioteque) = album(db, radiohead, "Kid A", "2000").await;
    played(db, server.admin, airbag).await;
    // Later.
    modulo_server::plays::record(
        db,
        server.admin,
        &[modulo_server::plays::Play {
            track_id: idioteque,
            played_at: std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_millis() as i64
                - 60_000,
            listened_ms: 120_000,
            ..Default::default()
        }],
    )
    .await
    .unwrap();

    let sections = server.sections().await;

    assert_eq!(sections[0]["kind"], "jump_back_in");
    assert_eq!(sections[0]["title"], "Jump back in");
    assert_eq!(titles(&sections[0]), ["Kid A", "OK Computer"]);
}

fn days_ago(days: u64) -> String {
    modulo_server::discover::date_of(
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            - std::time::Duration::from_secs(days * 86_400),
    )
}

#[tokio::test]
async fn what_followed_artists_released_lately_is_new() {
    let server = server().await;
    let db = &server.state.db;
    let radiohead = artist(db, "Radiohead", Some(RADIOHEAD)).await;
    modulo_server::library::follow(db, server.admin, radiohead)
        .await
        .unwrap();
    let release = |id: &str, title: &str, date: &str| {
        json!({ "id": id, "title": title, "primary-type": "Single",
                "first-release-date": date, "secondary-types": [] })
    };
    Mock::given(method("GET"))
        .and(path("/ws/2/release-group"))
        .and(query_param("artist", RADIOHEAD))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "release-group-count": 4,
            "release-groups": [
                release("11111111-0000-4000-8000-000000000001", "Last Week", &days_ago(7)),
                release("11111111-0000-4000-8000-000000000002", "Half a Year Ago", &days_ago(180)),
                release("11111111-0000-4000-8000-000000000003", "Some Time This Year", &days_ago(5)[..4]),
                release("11111111-0000-4000-8000-000000000004", "Long Ago", "2001-06-04"),
            ],
        })))
        .expect(1)
        .mount(&server.musicbrainz)
        .await;
    let discovery = Discovery::new(db.clone(), Arc::clone(&server.state.musicbrainz), None);

    let round = discovery.run_round().await.unwrap();
    assert_eq!(round.releases, 1);

    let sections = server.sections().await;
    let new = section(&sections, "new_releases");
    assert_eq!(new["title"], "New from artists you follow");
    assert_eq!(titles(new), ["Last Week"]);
    assert_eq!(new["albums"][0]["artist"], "Radiohead");
    assert_eq!(new["albums"][0]["released"], days_ago(7));
    assert_eq!(
        new["albums"][0]["musicbrainz_id"],
        "11111111-0000-4000-8000-000000000001"
    );
    // Only half a year's back is kept, and it is asked for once a day.
    let kept: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM artist_release")
        .fetch_one(db)
        .await
        .unwrap();
    assert_eq!(kept, 3);
    assert_eq!(discovery.run_round().await.unwrap().releases, 0);
}

#[tokio::test]
async fn artists_like_yours_are_suggested_unless_in_your_library() {
    let server = server().await;
    let db = &server.state.db;
    let radiohead = artist(db, "Radiohead", Some(RADIOHEAD)).await;
    let (_, airbag) = album(db, radiohead, "OK Computer", "1997").await;
    played(db, server.admin, airbag).await;
    let muse = artist(db, "Muse", Some(MUSE)).await;
    let (absolution, _) = album(db, muse, "Absolution", "2003").await;
    modulo_server::library::add_album(db, server.admin, absolution)
        .await
        .unwrap();
    let listenbrainz = MockServer::start().await;
    mount_listenbrainz(&listenbrainz, true).await;
    Mock::given(method("GET"))
        .and(path("/ws/2/release-group"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "count": 0, "release-groups": []
        })))
        .mount(&server.musicbrainz)
        .await;
    Discovery::new(
        db.clone(),
        Arc::clone(&server.state.musicbrainz),
        Some(ListenBrainz::new(&listenbrainz.uri(), "modulo-tests").unwrap()),
    )
    .run_round()
    .await
    .unwrap();

    let sections = server.sections().await;

    let to_try = section(&sections, "artists_to_try");
    assert_eq!(to_try["title"], "Artists you might like");
    assert_eq!(to_try["albums"], json!([]));
    let names: Vec<&str> = to_try["artists"]
        .as_array()
        .unwrap()
        .iter()
        .map(|artist| artist["name"].as_str().unwrap())
        .collect();
    assert_eq!(
        names,
        [
            "Nirvana",
            "Red Hot Chili Peppers",
            "Coldplay",
            "The Smashing Pumpkins",
            "The Beatles"
        ]
    );
    assert_eq!(to_try["artists"][0]["musicbrainz_id"], NIRVANA);
    assert_eq!(to_try["artists"][0]["catalog_id"], Value::Null);
}
