//! Favourites and playlists through the HTTP API, for two people on one
//! server whose catalog holds OK Computer.

mod common;

use axum::Router;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use common::{ADMIN_TOKEN, ALBUM, mount_album, send_raw_as_is};
use modulo_server::{AppState, api, auth};
use serde_json::{Value, json};
use uuid::Uuid;
use wiremock::MockServer;

/// The token of the second person, who is not an administrator.
const SAM: &str = "sams-token";
const UNKNOWN: &str = "00000000-0000-4000-8000-000000000000";

struct Setup {
    app: Router,
    state: AppState,
    album: Value,
    sam_id: Uuid,
    _musicbrainz: MockServer,
}

async fn setup() -> Setup {
    let musicbrainz = MockServer::start().await;
    mount_album(&musicbrainz).await;
    let state = common::state(&musicbrainz).await;
    let sam = auth::store::create_user(&state.db, "sam", "!", false)
        .await
        .unwrap();
    auth::store::create_session(&state.db, sam.id, &auth::hash_token(SAM), "sam's phone")
        .await
        .unwrap();

    let app = api::router(state.clone());
    let mut setup = Setup {
        app,
        state,
        album: Value::Null,
        sam_id: sam.id,
        _musicbrainz: musicbrainz,
    };
    let (status, album) = setup
        .call(
            Method::POST,
            "/catalog/albums",
            ADMIN_TOKEN,
            Some(json!({ "musicbrainz_id": ALBUM })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{album}");
    setup.album = album;
    setup
}

impl Setup {
    /// Sends a request under `/api/v1` as whoever holds `token`; nobody, if
    /// it is empty.
    async fn call(
        &self,
        method: Method,
        path: &str,
        token: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        let mut request = Request::builder()
            .method(method)
            .uri(format!("/api/v1{path}"));
        if !token.is_empty() {
            request = request.header(header::AUTHORIZATION, format!("Bearer {token}"));
        }
        let request = match body {
            Some(body) => request
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(body.to_string())),
            None => request.body(Body::empty()),
        }
        .unwrap();
        let (status, _, bytes) = send_raw_as_is(&self.app, request).await;
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }

    async fn get(&self, path: &str, token: &str) -> Value {
        let (status, body) = self.call(Method::GET, path, token, None).await;
        assert_eq!(status, StatusCode::OK, "GET {path}: {body}");
        body
    }

    /// The ID of the album's track at `position`, counted from one.
    fn track(&self, position: usize) -> &str {
        self.album["tracks"][position - 1]["id"].as_str().unwrap()
    }

    async fn favourite(&self, position: usize, token: &str) {
        let path = format!("/favourites/{}", self.track(position));
        let (status, body) = self.call(Method::PUT, &path, token, None).await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    }

    /// Makes a playlist for whoever holds `token` and returns its ID.
    async fn playlist(&self, name: &str, token: &str) -> String {
        let (status, body) = self
            .call(
                Method::POST,
                "/playlists",
                token,
                Some(json!({ "name": name })),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["id"].as_str().unwrap().to_owned()
    }

    /// Adds the album's tracks at these positions to the admin's playlist.
    async fn fill(&self, playlist: &str, positions: &[usize]) {
        for position in positions {
            let (status, body) = self
                .call(
                    Method::POST,
                    &format!("/playlists/{playlist}/tracks"),
                    ADMIN_TOKEN,
                    Some(json!({ "track_id": self.track(*position) })),
                )
                .await;
            assert_eq!(status, StatusCode::OK, "{body}");
        }
    }

    /// The titles in the admin's playlist, in order.
    async fn titles(&self, playlist: &str) -> Vec<String> {
        titles(
            &self
                .get(&format!("/playlists/{playlist}"), ADMIN_TOKEN)
                .await["tracks"],
        )
    }

    /// The ID of the entry at `index`, from zero, in the admin's playlist.
    async fn entry(&self, playlist: &str, index: usize) -> String {
        let detail = self
            .get(&format!("/playlists/{playlist}"), ADMIN_TOKEN)
            .await;
        detail["tracks"][index]["entry_id"]
            .as_str()
            .unwrap()
            .to_owned()
    }

    async fn move_entry(&self, playlist: &str, entry: &str, position: usize) -> StatusCode {
        self.call(
            Method::POST,
            &format!("/playlists/{playlist}/tracks/{entry}/move"),
            ADMIN_TOKEN,
            Some(json!({ "position": position })),
        )
        .await
        .0
    }
}

/// Puts an album into the catalog, released on `date` if given, and
/// returns its ID.
async fn add_album(setup: &Setup, title: &str, date: Option<&str>) -> Uuid {
    let id = Uuid::now_v7();
    sqlx::query(
        "INSERT INTO album (id, title, kind, first_release_date) VALUES (?, ?, 'Album', ?)",
    )
    .bind(id)
    .bind(title)
    .bind(date)
    .execute(&setup.state.db)
    .await
    .unwrap();
    id
}

/// Puts a track into the catalog, last on each of `albums`, and returns its
/// ID.
async fn add_track(setup: &Setup, title: &str, albums: &[Uuid]) -> Uuid {
    let id = Uuid::now_v7();
    sqlx::query("INSERT INTO track (id, title) VALUES (?, ?)")
        .bind(id)
        .bind(title)
        .execute(&setup.state.db)
        .await
        .unwrap();
    for album in albums {
        sqlx::query(
            "INSERT INTO album_track (album_id, disc, position, track_id)
             VALUES (?1, 1, (SELECT COUNT(*) + 1 FROM album_track WHERE album_id = ?1), ?2)",
        )
        .bind(album)
        .bind(id)
        .execute(&setup.state.db)
        .await
        .unwrap();
    }
    id
}

/// Puts a song on no album of the catalog into it, from the album
/// MusicBrainz knows as `release_group`, and returns its ID.
async fn add_lone_track(setup: &Setup, title: &str, release_group: Uuid) -> Uuid {
    let id = add_track(setup, title, &[]).await;
    sqlx::query(
        "INSERT INTO track_release_group (track_id, mb_release_group_id, title) VALUES (?, ?, ?)",
    )
    .bind(id)
    .bind(release_group)
    .bind("Some album")
    .execute(&setup.state.db)
    .await
    .unwrap();
    id
}

/// The playlist named `name` as the admin's playlists list it.
async fn listed(setup: &Setup, name: &str) -> Value {
    let listed = setup.get("/playlists", ADMIN_TOKEN).await;
    listed["items"]
        .as_array()
        .unwrap()
        .iter()
        .find(|playlist| playlist["name"] == name)
        .unwrap()
        .clone()
}

fn titles(tracks: &Value) -> Vec<String> {
    tracks
        .as_array()
        .unwrap()
        .iter()
        .map(|track| track["title"].as_str().unwrap().to_owned())
        .collect()
}

#[tokio::test]
async fn favourites_are_listed_newest_first_with_their_album() {
    let setup = setup().await;
    assert_eq!(
        setup.get("/favourites", ADMIN_TOKEN).await,
        json!({ "items": [] })
    );

    setup.favourite(2, ADMIN_TOKEN).await;
    setup.favourite(6, ADMIN_TOKEN).await;

    let favourites = setup.get("/favourites", ADMIN_TOKEN).await;
    assert_eq!(
        titles(&favourites["items"]),
        ["Karma Police", "Paranoid Android"]
    );
    let karma_police = &favourites["items"][0];
    assert_eq!(karma_police["id"], setup.track(6));
    assert_eq!(karma_police["artists"][0]["name"], "Radiohead");
    assert_eq!(karma_police["renditions"], json!([]));
    assert_eq!(
        karma_police["duration_ms"],
        setup.album["tracks"][5]["duration_ms"]
    );
    assert_eq!(
        karma_police["album"],
        json!({ "id": setup.album["id"], "title": "OK Computer" })
    );
}

#[tokio::test]
async fn making_a_favourite_twice_or_unmaking_it_twice_changes_nothing_more() {
    let setup = setup().await;
    setup.favourite(2, ADMIN_TOKEN).await;
    setup.favourite(6, ADMIN_TOKEN).await;

    // Already a favourite: it stays where it was in the list.
    setup.favourite(2, ADMIN_TOKEN).await;
    let favourites = setup.get("/favourites", ADMIN_TOKEN).await;
    assert_eq!(
        titles(&favourites["items"]),
        ["Karma Police", "Paranoid Android"]
    );

    let path = format!("/favourites/{}", setup.track(6));
    for _ in 0..2 {
        let (status, _) = setup.call(Method::DELETE, &path, ADMIN_TOKEN, None).await;
        assert_eq!(status, StatusCode::NO_CONTENT);
    }
    let favourites = setup.get("/favourites", ADMIN_TOKEN).await;
    assert_eq!(titles(&favourites["items"]), ["Paranoid Android"]);
}

#[tokio::test]
async fn a_track_the_catalog_does_not_have_cannot_be_a_favourite() {
    let setup = setup().await;

    let (status, body) = setup
        .call(
            Method::PUT,
            &format!("/favourites/{UNKNOWN}"),
            ADMIN_TOKEN,
            None,
        )
        .await;

    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(body["error"]["code"], "not_found");
    assert_eq!(
        setup.get("/favourites", ADMIN_TOKEN).await["items"],
        json!([])
    );
}

#[tokio::test]
async fn each_person_has_their_own_favourites() {
    let setup = setup().await;
    setup.favourite(2, ADMIN_TOKEN).await;
    setup.favourite(1, SAM).await;
    setup.favourite(2, SAM).await;

    let (admins, sams) = (
        setup.get("/favourites", ADMIN_TOKEN).await,
        setup.get("/favourites", SAM).await,
    );
    assert_eq!(titles(&admins["items"]), ["Paranoid Android"]);
    assert_eq!(titles(&sams["items"]), ["Paranoid Android", "Airbag"]);

    // One person changing their mind leaves the other's alone.
    let path = format!("/favourites/{}", setup.track(2));
    setup.call(Method::DELETE, &path, SAM, None).await;
    assert_eq!(
        titles(&setup.get("/favourites", ADMIN_TOKEN).await["items"]),
        ["Paranoid Android"]
    );
    assert_eq!(
        titles(&setup.get("/favourites", SAM).await["items"]),
        ["Airbag"]
    );
}

#[tokio::test]
async fn playlists_are_made_named_and_listed_by_name() {
    let setup = setup().await;
    assert_eq!(
        setup.get("/playlists", ADMIN_TOKEN).await,
        json!({ "items": [] })
    );

    let (status, running) = setup
        .call(
            Method::POST,
            "/playlists",
            ADMIN_TOKEN,
            Some(json!({ "name": "  running  " })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{running}");
    // The name is kept as typed, without the space around it.
    assert_eq!(running["name"], "running");
    assert_eq!(running["track_count"], 0);
    setup.playlist("Zzz", ADMIN_TOKEN).await;
    setup.playlist("Dinner", ADMIN_TOKEN).await;

    let listed = setup.get("/playlists", ADMIN_TOKEN).await;
    let names: Vec<&str> = listed["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|playlist| playlist["name"].as_str().unwrap())
        .collect();
    // Without regard to case.
    assert_eq!(names, ["Dinner", "running", "Zzz"]);
}

#[tokio::test]
async fn a_playlist_needs_a_name_of_its_own() {
    let setup = setup().await;
    setup.playlist("Running", ADMIN_TOKEN).await;
    let create = |name: String| {
        setup.call(
            Method::POST,
            "/playlists",
            ADMIN_TOKEN,
            Some(json!({ "name": name })),
        )
    };

    let (status, body) = create("RUNNING".to_owned()).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(body["error"]["code"], "playlist_exists");

    let (status, body) = create("   ".to_owned()).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"]["message"], "a playlist needs a name");

    let (status, _) = create("x".repeat(201)).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let (status, _) = create("x".repeat(200)).await;
    assert_eq!(status, StatusCode::OK);

    // Somebody else may use the same name.
    setup.playlist("Running", SAM).await;
}

#[tokio::test]
async fn tracks_are_added_at_the_end_and_can_be_in_a_playlist_twice() {
    let setup = setup().await;
    let playlist = setup.playlist("Mix", ADMIN_TOKEN).await;

    let (status, after) = setup
        .call(
            Method::POST,
            &format!("/playlists/{playlist}/tracks"),
            ADMIN_TOKEN,
            Some(json!({ "track_id": setup.track(6) })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{after}");
    assert_eq!(
        after,
        json!({
            "id": playlist, "name": "Mix", "track_count": 1,
            "owner": "admin", "is_owner": true, "can_edit": true,
            "covers": [{ "album": setup.album["id"] }]
        })
    );
    setup.fill(&playlist, &[1, 6]).await;

    let detail = setup
        .get(&format!("/playlists/{playlist}"), ADMIN_TOKEN)
        .await;
    assert_eq!(detail["name"], "Mix");
    assert_eq!(detail["track_count"], 3);
    assert_eq!(
        titles(&detail["tracks"]),
        ["Karma Police", "Airbag", "Karma Police"]
    );
    // The same track twice, at two places of their own.
    let (first, last) = (&detail["tracks"][0], &detail["tracks"][2]);
    assert_eq!(first["id"], last["id"]);
    assert_ne!(first["entry_id"], last["entry_id"]);
    assert_eq!(first["album"]["title"], "OK Computer");
    assert_eq!(first["artists"][0]["name"], "Radiohead");
    assert_eq!(
        setup.get("/playlists", ADMIN_TOKEN).await["items"][0]["track_count"],
        3
    );
}

#[tokio::test]
async fn playlists_are_listed_with_the_covers_of_their_first_albums() {
    let setup = setup().await;
    let ok_computer = setup.album["id"].clone();
    let release_group = Uuid::now_v7();
    let later = add_album(&setup, "Later", Some("2010")).await;
    let earlier = add_album(&setup, "Earlier", Some("2000")).await;
    let undated = add_album(&setup, "Undated", None).await;
    let fifth = add_album(&setup, "Fifth", Some("1990")).await;
    let tracks = [
        add_track(&setup, "On no album", &[]).await,
        add_lone_track(&setup, "Heard on the radio", release_group).await,
        // On two albums: pictured as its row is, by the earlier.
        add_track(&setup, "On both", &[later, earlier]).await,
        add_track(&setup, "Undated song", &[undated]).await,
        add_track(&setup, "Fifth song", &[fifth]).await,
    ];
    let mix = setup.playlist("Mix", ADMIN_TOKEN).await;
    setup.playlist("Empty", ADMIN_TOKEN).await;
    // Two tracks of one album, which is pictured once.
    setup.fill(&mix, &[1, 2]).await;
    for track in tracks {
        let (status, after) = setup
            .call(
                Method::POST,
                &format!("/playlists/{mix}/tracks"),
                ADMIN_TOKEN,
                Some(json!({ "track_id": track })),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{after}");
    }

    // The first four albums, each once, in playing order: the track on no
    // album passed over, and the fifth album left out.
    let covers = json!([
        { "album": ok_computer },
        { "release_group": release_group },
        { "album": earlier },
        { "album": undated },
    ]);
    assert_eq!(listed(&setup, "Mix").await["covers"], covers);
    assert_eq!(listed(&setup, "Empty").await["covers"], json!([]));

    // The playlist says the same of itself, and its tracks show them.
    let detail = setup.get(&format!("/playlists/{mix}"), ADMIN_TOKEN).await;
    assert_eq!(detail["covers"], covers);
    let mut shown: Vec<Value> = Vec::new();
    for track in detail["tracks"].as_array().unwrap() {
        let cover = match (&track["album"], &track["release_group"]) {
            (Value::Object(album), _) => json!({ "album": album["id"] }),
            (_, Value::Object(group)) => json!({ "release_group": group["musicbrainz_id"] }),
            _ => continue,
        };
        if !shown.contains(&cover) && shown.len() < 4 {
            shown.push(cover);
        }
    }
    assert_eq!(Value::Array(shown), covers);

    // Moved to the top, the fifth album's song brings its cover in first.
    let entry = setup.entry(&mix, 6).await;
    assert_eq!(
        setup.move_entry(&mix, &entry, 0).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        listed(&setup, "Mix").await["covers"],
        json!([
            { "album": fifth },
            { "album": ok_computer },
            { "release_group": release_group },
            { "album": earlier },
        ])
    );

    // Its copy and those it is shared with see them too.
    let (status, copy) = setup
        .call(
            Method::POST,
            &format!("/playlists/{mix}/copy"),
            ADMIN_TOKEN,
            Some(json!({ "name": "Copy" })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{copy}");
    assert_eq!(copy["covers"], listed(&setup, "Mix").await["covers"]);
    let (status, body) = setup
        .call(
            Method::PUT,
            &format!("/playlists/{mix}/shares/{}", setup.sam_id),
            ADMIN_TOKEN,
            Some(json!({ "can_edit": false })),
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    let sams = setup.get("/playlists", SAM).await;
    assert_eq!(
        sams["items"][0]["covers"],
        listed(&setup, "Mix").await["covers"]
    );
}

#[tokio::test]
async fn one_place_in_a_playlist_can_be_removed() {
    let setup = setup().await;
    let playlist = setup.playlist("Mix", ADMIN_TOKEN).await;
    setup.fill(&playlist, &[6, 1, 6]).await;
    let first = setup.entry(&playlist, 0).await;
    let path = format!("/playlists/{playlist}/tracks/{first}");

    let (status, _) = setup.call(Method::DELETE, &path, ADMIN_TOKEN, None).await;

    assert_eq!(status, StatusCode::NO_CONTENT);
    // The track's other place in the playlist is untouched.
    assert_eq!(setup.titles(&playlist).await, ["Airbag", "Karma Police"]);
    // It is gone, so removing it again finds nothing.
    let (status, _) = setup.call(Method::DELETE, &path, ADMIN_TOKEN, None).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn entries_can_be_moved_anywhere_in_a_playlist() {
    let setup = setup().await;
    let playlist = setup.playlist("Mix", ADMIN_TOKEN).await;
    setup.fill(&playlist, &[1, 2, 3, 4]).await;
    let order = || setup.titles(&playlist);
    assert_eq!(
        order().await,
        [
            "Airbag",
            "Paranoid Android",
            "Subterranean Homesick Alien",
            "Exit Music (for a Film)"
        ]
    );

    // Last to first.
    let exit_music = setup.entry(&playlist, 3).await;
    assert_eq!(
        setup.move_entry(&playlist, &exit_music, 0).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        order().await,
        [
            "Exit Music (for a Film)",
            "Airbag",
            "Paranoid Android",
            "Subterranean Homesick Alien"
        ]
    );

    // Down by one, and past the end, which means the end.
    let airbag = setup.entry(&playlist, 1).await;
    setup.move_entry(&playlist, &airbag, 2).await;
    assert_eq!(
        order().await,
        [
            "Exit Music (for a Film)",
            "Paranoid Android",
            "Airbag",
            "Subterranean Homesick Alien"
        ]
    );
    setup.move_entry(&playlist, &exit_music, 99).await;
    assert_eq!(
        order().await,
        [
            "Paranoid Android",
            "Airbag",
            "Subterranean Homesick Alien",
            "Exit Music (for a Film)"
        ]
    );

    // After a removal has left a gap, and with a track added since.
    let airbag_path = format!("/playlists/{playlist}/tracks/{airbag}");
    setup
        .call(Method::DELETE, &airbag_path, ADMIN_TOKEN, None)
        .await;
    setup.fill(&playlist, &[6]).await;
    let karma_police = setup.entry(&playlist, 3).await;
    setup.move_entry(&playlist, &karma_police, 1).await;
    assert_eq!(
        order().await,
        [
            "Paranoid Android",
            "Karma Police",
            "Subterranean Homesick Alien",
            "Exit Music (for a Film)"
        ]
    );

    // What was removed cannot be moved.
    assert_eq!(
        setup.move_entry(&playlist, &airbag, 0).await,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn a_playlist_can_be_renamed_but_not_to_another_ones_name() {
    let setup = setup().await;
    let playlist = setup.playlist("Mix", ADMIN_TOKEN).await;
    setup.playlist("Dinner", ADMIN_TOKEN).await;
    setup.fill(&playlist, &[1]).await;
    let path = format!("/playlists/{playlist}");
    let rename = |name: &'static str| {
        setup.call(
            Method::PATCH,
            &path,
            ADMIN_TOKEN,
            Some(json!({ "name": name })),
        )
    };

    let (status, renamed) = rename(" Morning ").await;
    assert_eq!(status, StatusCode::OK, "{renamed}");
    assert_eq!(
        renamed,
        json!({
            "id": playlist, "name": "Morning", "track_count": 1,
            "owner": "admin", "is_owner": true, "can_edit": true,
            "covers": [{ "album": setup.album["id"] }]
        })
    );

    // Changing only the case of its own name is allowed.
    let (status, renamed) = rename("MORNING").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(renamed["name"], "MORNING");

    let (status, body) = rename("dinner").await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(body["error"]["code"], "playlist_exists");
    let (status, _) = rename("").await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(
        setup
            .get(&format!("/playlists/{playlist}"), ADMIN_TOKEN)
            .await["name"],
        "MORNING"
    );
}

#[tokio::test]
async fn deleting_a_playlist_takes_its_entries_and_nothing_else() {
    let setup = setup().await;
    let playlist = setup.playlist("Mix", ADMIN_TOKEN).await;
    let other = setup.playlist("Other", ADMIN_TOKEN).await;
    setup.fill(&playlist, &[1, 2]).await;
    setup.fill(&other, &[1]).await;
    let path = format!("/playlists/{playlist}");

    let (status, _) = setup.call(Method::DELETE, &path, ADMIN_TOKEN, None).await;

    assert_eq!(status, StatusCode::NO_CONTENT);
    let (status, _) = setup.call(Method::GET, &path, ADMIN_TOKEN, None).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    let (status, _) = setup.call(Method::DELETE, &path, ADMIN_TOKEN, None).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert_eq!(setup.titles(&other).await, ["Airbag"]);
    let entries: u32 = sqlx::query_scalar("SELECT COUNT(*) FROM playlist_entry")
        .fetch_one(&setup.state.db)
        .await
        .unwrap();
    assert_eq!(entries, 1);
    // The tracks themselves are still in the catalog.
    let (status, _) = setup
        .call(
            Method::GET,
            &format!("/catalog/tracks/{}", setup.track(1)),
            ADMIN_TOKEN,
            None,
        )
        .await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn things_that_do_not_exist_are_not_found() {
    let setup = setup().await;
    let playlist = setup.playlist("Mix", ADMIN_TOKEN).await;
    let track = setup.track(1);

    let cases = [
        (Method::GET, format!("/playlists/{UNKNOWN}"), None),
        (
            Method::PATCH,
            format!("/playlists/{UNKNOWN}"),
            Some(json!({ "name": "x" })),
        ),
        (Method::DELETE, format!("/playlists/{UNKNOWN}"), None),
        (
            Method::POST,
            format!("/playlists/{UNKNOWN}/tracks"),
            Some(json!({ "track_id": track })),
        ),
        (
            Method::POST,
            format!("/playlists/{playlist}/tracks"),
            Some(json!({ "track_id": UNKNOWN })),
        ),
        (
            Method::DELETE,
            format!("/playlists/{playlist}/tracks/{UNKNOWN}"),
            None,
        ),
        (
            Method::POST,
            format!("/playlists/{playlist}/tracks/{UNKNOWN}/move"),
            Some(json!({ "position": 0 })),
        ),
    ];
    for (method, path, body) in cases {
        let (status, answer) = setup.call(method.clone(), &path, ADMIN_TOKEN, body).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{method} {path}: {answer}");
    }
    assert_eq!(setup.titles(&playlist).await, Vec::<String>::new());
}

#[tokio::test]
async fn nobody_can_see_or_change_somebody_elses_playlist() {
    let setup = setup().await;
    let playlist = setup.playlist("Private", ADMIN_TOKEN).await;
    setup.fill(&playlist, &[1, 2]).await;
    let entry = setup.entry(&playlist, 0).await;

    // To Sam it is as if the playlist did not exist.
    assert_eq!(setup.get("/playlists", SAM).await, json!({ "items": [] }));
    let attempts = [
        (Method::GET, format!("/playlists/{playlist}"), None),
        (
            Method::PATCH,
            format!("/playlists/{playlist}"),
            Some(json!({ "name": "Mine now" })),
        ),
        (Method::DELETE, format!("/playlists/{playlist}"), None),
        (
            Method::POST,
            format!("/playlists/{playlist}/tracks"),
            Some(json!({ "track_id": setup.track(3) })),
        ),
        (
            Method::DELETE,
            format!("/playlists/{playlist}/tracks/{entry}"),
            None,
        ),
        (
            Method::POST,
            format!("/playlists/{playlist}/tracks/{entry}/move"),
            Some(json!({ "position": 1 })),
        ),
    ];
    for (method, path, body) in attempts {
        let (status, answer) = setup.call(method.clone(), &path, SAM, body).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{method} {path}: {answer}");
    }

    // And it is exactly as its owner left it.
    let detail = setup
        .get(&format!("/playlists/{playlist}"), ADMIN_TOKEN)
        .await;
    assert_eq!(detail["name"], "Private");
    assert_eq!(titles(&detail["tracks"]), ["Airbag", "Paranoid Android"]);
}

#[tokio::test]
async fn deleting_an_account_takes_its_favourites_and_playlists() {
    let setup = setup().await;
    setup.favourite(1, SAM).await;
    let sams = setup.playlist("Sam's", SAM).await;
    let (status, _) = setup
        .call(
            Method::POST,
            &format!("/playlists/{sams}/tracks"),
            SAM,
            Some(json!({ "track_id": setup.track(1) })),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    setup.favourite(2, ADMIN_TOKEN).await;
    let admins = setup.playlist("Admin's", ADMIN_TOKEN).await;
    setup.fill(&admins, &[2]).await;

    let (status, _) = setup
        .call(
            Method::DELETE,
            &format!("/users/{}", setup.sam_id),
            ADMIN_TOKEN,
            None,
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    let count = |table: &'static str| {
        let db = setup.state.db.clone();
        async move {
            let sql = match table {
                "favourite_track" => "SELECT COUNT(*) FROM favourite_track",
                "playlist" => "SELECT COUNT(*) FROM playlist",
                _ => "SELECT COUNT(*) FROM playlist_entry",
            };
            sqlx::query_scalar::<_, u32>(sql)
                .fetch_one(&db)
                .await
                .unwrap()
        }
    };
    // Only the administrator's are left.
    assert_eq!(count("favourite_track").await, 1);
    assert_eq!(count("playlist").await, 1);
    assert_eq!(count("playlist_entry").await, 1);
    assert_eq!(setup.titles(&admins).await, ["Paranoid Android"]);
}

#[tokio::test]
async fn none_of_it_is_open_to_people_who_are_not_signed_in() {
    let setup = setup().await;
    let playlist = setup.playlist("Mix", ADMIN_TOKEN).await;
    let track = setup.track(1);

    let requests = [
        (Method::GET, "/favourites".to_owned()),
        (Method::PUT, format!("/favourites/{track}")),
        (Method::DELETE, format!("/favourites/{track}")),
        (Method::GET, "/playlists".to_owned()),
        (Method::POST, "/playlists".to_owned()),
        (Method::GET, format!("/playlists/{playlist}")),
        (Method::PATCH, format!("/playlists/{playlist}")),
        (Method::DELETE, format!("/playlists/{playlist}")),
        (Method::POST, format!("/playlists/{playlist}/tracks")),
    ];
    for (method, path) in requests {
        for token in ["", "not-a-token"] {
            let body = Some(json!({ "name": "x", "track_id": track }));
            let (status, _) = setup.call(method.clone(), &path, token, body).await;
            assert_eq!(
                status,
                StatusCode::UNAUTHORIZED,
                "{method} {path} as {token:?}"
            );
        }
    }
    assert_eq!(
        setup
            .get(&format!("/playlists/{playlist}"), ADMIN_TOKEN)
            .await["name"],
        "Mix"
    );
}
