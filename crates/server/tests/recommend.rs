//! Recommendations.

mod common;

use std::sync::Arc;

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use common::{get, send};
use modulo_server::discover::{Discovery, Round};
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
    let state = common::state(&musicbrainz).await;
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

    async fn sections_for(&self, token: &str) -> Vec<Value> {
        let request = Request::get("/api/v1/recommendations")
            .header(header::AUTHORIZATION, format!("Bearer {token}"))
            .body(Body::empty())
            .unwrap();
        let (status, body) = send(&self.app, request).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["sections"].as_array().unwrap().clone()
    }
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
async fn more_albums_by_the_artists_you_play_that_you_have_not_played() {
    let server = server().await;
    let db = &server.state.db;
    let radiohead = artist(db, "Radiohead", Some(RADIOHEAD)).await;
    let (_, airbag) = album(db, radiohead, "OK Computer", "1997").await;
    let (kid_a, _) = album(db, radiohead, "Kid A", "2000").await;
    played(db, server.admin, airbag).await;

    let sections = server.sections().await;

    assert_eq!(sections[0]["kind"], "your_artists");
    assert_eq!(sections[0]["title"], "More from artists you play");
    assert_eq!(titles(&sections[0]), ["Kid A"]);
    let kid_a_json = &sections[0]["albums"][0];
    assert_eq!(kid_a_json["catalog_id"], kid_a.to_string());
    assert_eq!(kid_a_json["artist"], "Radiohead");
    assert_eq!(kid_a_json["year"], "2000");
    assert_eq!(kid_a_json["playable"], true);
}

#[tokio::test]
async fn favourites_count_too() {
    let server = server().await;
    let db = &server.state.db;
    let radiohead = artist(db, "Radiohead", None).await;
    let (_, airbag) = album(db, radiohead, "OK Computer", "1997").await;
    album(db, radiohead, "Kid A", "2000").await;
    modulo_server::collections::add_favourite(db, server.admin, airbag)
        .await
        .unwrap();

    let sections = server.sections().await;

    // A favourite never played still says the artist is liked; its album
    // has not been played, so it is suggested too.
    assert_eq!(titles(&sections[0]), ["Kid A", "OK Computer"]);
}

#[tokio::test]
async fn what_others_play_shows_only_once_two_of_them_have() {
    let server = server().await;
    let db = &server.state.db;
    let band = artist(db, "Someone", None).await;
    let (_, track) = album(db, band, "Their Album", "2001").await;
    let sam = account(db, "sam").await;
    played(db, sam, track).await;

    assert!(
        server.sections().await.is_empty(),
        "one listener could be named"
    );

    let kim = account(db, "kim").await;
    played(db, kim, track).await;
    let sections = server.sections().await;
    assert_eq!(sections[0]["kind"], "others_playing");
    assert_eq!(titles(&sections[0]), ["Their Album"]);

    // Not suggested to those who play it already.
    auth::store::create_session(db, sam, &auth::hash_token("sam"), "x")
        .await
        .unwrap();
    let for_sam = server.sections_for("sam").await;
    assert!(
        for_sam
            .iter()
            .all(|section| section["kind"] != "others_playing")
    );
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
    assert_eq!(sections.len(), 1);
    assert_eq!(sections[0]["kind"], "your_artists");
}
