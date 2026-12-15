//! Adding from a link to one of this server's own shared pages: what the
//! link is to comes from the catalog, without reading any page, and goes
//! into the person's library or among their playlists.

use crate::support::{ADMIN_TOKEN, MusicFolder, Song, TestApp, send};
use axum::Router;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use modulo_server::AppState;
use serde_json::{Value, json};
use uuid::Uuid;
use wiremock::MockServer;

/// The token of the second person, sam, who is not an administrator: their
/// name, as `TestApp::signed_in` gives it.
const SAM: &str = "sam";
/// Where the app reaches the server.
const HOST: &str = "music.example.org";
/// A token no link on this server has.
const STRANGER: &str = "AAAAAAAAAAAAAAAAAAAAAAAA";

struct Setup {
    state: AppState,
    app: Router,
    album: Uuid,
    /// The album's songs, in order.
    tracks: Vec<Uuid>,
    _folder: MusicFolder,
    _musicbrainz: MockServer,
}

/// A music folder of one album, "Low Orbit" by Mara Vell, of two songs; an
/// administrator, and sam, who is not one. The server cannot read pages:
/// it has no yt-dlp.
async fn setup() -> Setup {
    let folder = MusicFolder::new();
    for (n, title) in [(1, "Ignition"), (2, "Halflight")] {
        folder.write_song(
            &format!("Mara Vell/Low Orbit/{n:02} {n}.wav"),
            Song {
                title: Some(title),
                artist: Some("Mara Vell"),
                album: Some("Low Orbit"),
                album_artist: Some("Mara Vell"),
                track: Some(n),
                ..Song::default()
            },
        );
    }
    let musicbrainz = MockServer::start().await;
    let TestApp { state, router, .. } = TestApp::on(&musicbrainz)
        .admin()
        .music(&folder)
        .build()
        .await;
    assert!(!state.links.can_read());
    state.local.as_ref().unwrap().scan().await.unwrap();
    // After the scan, so the album is not in sam's library.
    crate::support::signed_in(&state.db, "sam", false, SAM).await;
    let album: Uuid = sqlx::query_scalar("SELECT id FROM album WHERE title = 'Low Orbit'")
        .fetch_one(&state.db)
        .await
        .unwrap();
    let tracks: Vec<Uuid> =
        sqlx::query_scalar("SELECT track_id FROM album_track WHERE album_id = ? ORDER BY position")
            .bind(album)
            .fetch_all(&state.db)
            .await
            .unwrap();
    assert_eq!(tracks.len(), 2);
    Setup {
        app: router,
        state,
        album,
        tracks,
        _folder: folder,
        _musicbrainz: musicbrainz,
    }
}

impl Setup {
    /// Calls the API under `/api/v1` as whoever holds `token`.
    async fn call(
        &self,
        token: &str,
        method: Method,
        path: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        let mut request = Request::builder()
            .method(method)
            .uri(format!("/api/v1{path}"))
            .header(header::AUTHORIZATION, format!("Bearer {token}"))
            .header(header::HOST, HOST);
        let body = match body {
            Some(body) => {
                request = request.header(header::CONTENT_TYPE, "application/json");
                Body::from(body.to_string())
            }
            None => Body::empty(),
        };
        send(&self.app, request.body(body).unwrap()).await
    }

    /// Makes a link as whoever holds `token`; returns its ID and its
    /// address.
    async fn share(&self, token: &str, kind: &str, id: Uuid) -> (Uuid, String) {
        let (status, link) = self
            .call(
                token,
                Method::POST,
                "/share-links",
                Some(json!({ "kind": kind, "id": id })),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{link}");
        (
            link["id"].as_str().unwrap().parse().unwrap(),
            link["url"].as_str().unwrap().to_owned(),
        )
    }

    async fn preview(&self, token: &str, url: &str) -> (StatusCode, Value) {
        self.call(token, Method::POST, "/links/preview", Some(json!({ "url": url })))
            .await
    }

    async fn add(&self, token: &str, url: &str) -> (StatusCode, Value) {
        self.call(token, Method::POST, "/links", Some(json!({ "url": url })))
            .await
    }

    async fn add_playlist(&self, token: &str, url: &str) -> (StatusCode, Value) {
        self.call(
            token,
            Method::POST,
            "/links/playlist",
            Some(json!({ "url": url })),
        )
        .await
    }

    async fn library_albums(&self, token: &str) -> Vec<String> {
        let (status, albums) = self.call(token, Method::GET, "/me/albums", None).await;
        assert_eq!(status, StatusCode::OK);
        albums["items"]
            .as_array()
            .unwrap()
            .iter()
            .map(|album| album["id"].as_str().unwrap().to_owned())
            .collect()
    }

    /// A playlist of the administrator's, "Late drive", of the album's
    /// songs.
    async fn playlist(&self) -> Uuid {
        let (status, made) = self
            .call(
                ADMIN_TOKEN,
                Method::POST,
                "/playlists",
                Some(json!({ "name": "Late drive" })),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{made}");
        let id: Uuid = made["id"].as_str().unwrap().parse().unwrap();
        for track in &self.tracks {
            self.put_in(id, *track).await;
        }
        id
    }

    async fn put_in(&self, playlist: Uuid, track: Uuid) {
        let (status, body) = self
            .call(
                ADMIN_TOKEN,
                Method::POST,
                &format!("/playlists/{playlist}/tracks"),
                Some(json!({ "track_id": track })),
            )
            .await;
        assert!(status.is_success(), "{status} {body}");
    }
}

fn assert_refused(answer: (StatusCode, Value), status: StatusCode, message: &str) {
    assert_eq!(answer.0, status, "{}", answer.1);
    assert_eq!(answer.1["error"]["message"], message, "{}", answer.1);
}

#[tokio::test]
async fn an_album_shared_here_is_shown_and_added_without_reading_a_page() {
    let setup = setup().await;
    let (_, url) = setup.share(ADMIN_TOKEN, "album", setup.album).await;
    assert!(url.starts_with(&format!("http://{HOST}/s/")), "{url}");

    let (status, preview) = setup.preview(SAM, &url).await;
    assert_eq!(status, StatusCode::OK, "{preview}");
    assert_eq!(preview["url"], url);
    assert_eq!(preview["title"], "Low Orbit");
    assert_eq!(preview["artist"], "Mara Vell");
    assert_eq!(preview["kind"], "Album");
    assert_eq!(preview["tracks"][1]["title"], "Halflight");
    assert_eq!(preview["tracks"][1]["position"], 2);
    let shared = &preview["shared"];
    assert_eq!(shared["kind"], "album");
    assert_eq!(shared["id"], setup.album.to_string());
    assert_eq!(shared["album_id"], setup.album.to_string());
    assert_eq!(shared["covers"], json!([{ "album": setup.album }]));
    assert_eq!(shared["tracks"][0]["id"], setup.tracks[0].to_string());
    assert_eq!(shared["tracks"][0]["album"]["id"], setup.album.to_string());

    assert!(!setup.library_albums(SAM).await.contains(&setup.album.to_string()));
    let (status, added) = setup.add(SAM, &url).await;
    assert_eq!(status, StatusCode::OK, "{added}");
    assert_eq!(added["album_id"], setup.album.to_string());
    assert_eq!(added["tracks"].as_array().unwrap().len(), 2);
    assert_eq!(added["tracks"][0]["source"], "");
    assert!(setup.library_albums(SAM).await.contains(&setup.album.to_string()));

    // Twice is as once.
    let (status, _) = setup.add(SAM, &url).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(setup.library_albums(SAM).await.len(), 1);

    // Not a playlist.
    assert_refused(
        setup.add_playlist(SAM, &url).await,
        StatusCode::BAD_REQUEST,
        "That link is to an album: add it to your library instead.",
    );
}

#[tokio::test]
async fn a_link_at_the_public_address_is_this_servers() {
    let setup = setup().await;
    let (status, _) = setup
        .call(
            ADMIN_TOKEN,
            Method::PUT,
            "/admin/public-address",
            Some(json!({ "address": "https://share.example.net" })),
        )
        .await;
    assert!(status.is_success());
    let (_, url) = setup.share(ADMIN_TOKEN, "album", setup.album).await;
    assert!(url.starts_with("https://share.example.net/s/"), "{url}");
    let token = url.rsplit('/').next().unwrap();

    // As shared, as pasted with what a page adds, and at the address the
    // app reaches the server at.
    for url in [
        url.clone(),
        format!("  {url}?play=2  "),
        format!("http://{HOST}/s/{token}"),
    ] {
        let (status, preview) = setup.preview(SAM, &url).await;
        assert_eq!(status, StatusCode::OK, "{url}: {preview}");
        assert_eq!(preview["shared"]["id"], setup.album.to_string());
    }

    // Ended, at either address.
    for host in ["https://share.example.net", &format!("http://{HOST}")] {
        assert_refused(
            setup.preview(SAM, &format!("{host}/s/{STRANGER}")).await,
            StatusCode::CONFLICT,
            "This link has ended.",
        );
    }
}

#[tokio::test]
async fn another_servers_link_is_refused_as_such() {
    let setup = setup().await;
    let url = format!("https://modulo.elsewhere.example/s/{STRANGER}");
    for answer in [
        setup.preview(SAM, &url).await,
        setup.add(SAM, &url).await,
        setup.add_playlist(SAM, &url).await,
    ] {
        assert_eq!(answer.1["error"]["code"], "share_link_elsewhere");
        assert_refused(
            answer,
            StatusCode::CONFLICT,
            "That link is from another Modulo server.",
        );
    }
    // Anything else there is a site links cannot be read from.
    let (status, _) = setup
        .preview(SAM, "https://modulo.elsewhere.example/albums/1")
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn taken_back_run_out_and_emptied_links_have_ended() {
    let setup = setup().await;

    let (id, url) = setup.share(ADMIN_TOKEN, "album", setup.album).await;
    let (status, _) = setup
        .call(ADMIN_TOKEN, Method::DELETE, &format!("/share-links/{id}"), None)
        .await;
    assert!(status.is_success());
    for answer in [setup.preview(SAM, &url).await, setup.add(SAM, &url).await] {
        assert_eq!(answer.1["error"]["code"], "share_link_ended");
        assert_refused(answer, StatusCode::CONFLICT, "This link has ended.");
    }
    assert!(setup.library_albums(SAM).await.is_empty());

    let (id, url) = setup.share(ADMIN_TOKEN, "song", setup.tracks[0]).await;
    sqlx::query("UPDATE share_link SET expires_at = 1 WHERE id = ?")
        .bind(id)
        .execute(&setup.state.db)
        .await
        .unwrap();
    assert_refused(
        setup.preview(SAM, &url).await,
        StatusCode::CONFLICT,
        "This link has ended.",
    );

    // A playlist its owner deleted takes its links with it.
    let playlist = setup.playlist().await;
    let (_, url) = setup.share(ADMIN_TOKEN, "playlist", playlist).await;
    let (status, _) = setup
        .call(ADMIN_TOKEN, Method::DELETE, &format!("/playlists/{playlist}"), None)
        .await;
    assert!(status.is_success());
    assert_refused(
        setup.add_playlist(SAM, &url).await,
        StatusCode::CONFLICT,
        "This link has ended.",
    );
}

#[tokio::test]
async fn a_shared_song_adds_its_album() {
    let setup = setup().await;
    let (_, url) = setup.share(ADMIN_TOKEN, "song", setup.tracks[1]).await;

    let (status, preview) = setup.preview(SAM, &url).await;
    assert_eq!(status, StatusCode::OK, "{preview}");
    assert_eq!(preview["title"], "Halflight");
    assert_eq!(preview["artist"], "Mara Vell");
    assert_eq!(preview["kind"], "Song");
    assert_eq!(preview["tracks"].as_array().unwrap().len(), 1);
    let shared = &preview["shared"];
    assert_eq!(shared["kind"], "song");
    assert_eq!(shared["id"], setup.tracks[1].to_string());
    assert_eq!(shared["album_id"], setup.album.to_string());
    assert_eq!(shared["tracks"][0]["id"], setup.tracks[1].to_string());

    let (status, added) = setup.add(SAM, &url).await;
    assert_eq!(status, StatusCode::OK, "{added}");
    assert_eq!(added["album_id"], setup.album.to_string());
    assert_eq!(added["tracks"][0]["id"], setup.tracks[1].to_string());
    assert_eq!(setup.library_albums(SAM).await, [setup.album.to_string()]);

    assert_refused(
        setup.add_playlist(SAM, &url).await,
        StatusCode::BAD_REQUEST,
        "That link is to a song, not a playlist.",
    );

    // A song on no album has no album to add: it can still be a favorite.
    sqlx::query("DELETE FROM album_track WHERE track_id = ?")
        .bind(setup.tracks[1])
        .execute(&setup.state.db)
        .await
        .unwrap();
    let (status, preview) = setup.preview(SAM, &url).await;
    assert_eq!(status, StatusCode::OK, "{preview}");
    assert!(preview["shared"]["album_id"].is_null());
    assert_eq!(preview["shared"]["covers"], json!([]));
    assert_refused(
        setup.add(SAM, &url).await,
        StatusCode::BAD_REQUEST,
        "That song is on no album here: make it a favorite or put it in a playlist instead.",
    );
}

#[tokio::test]
async fn a_shared_playlist_is_followed_as_its_owner_changes_it() {
    let setup = setup().await;
    let playlist = setup.playlist().await;
    let (_, url) = setup.share(ADMIN_TOKEN, "playlist", playlist).await;

    let (status, preview) = setup.preview(SAM, &url).await;
    assert_eq!(status, StatusCode::OK, "{preview}");
    assert_eq!(preview["title"], "Late drive");
    assert_eq!(preview["artist"], "admin");
    assert_eq!(preview["kind"], "Playlist");
    let shared = &preview["shared"];
    assert_eq!(shared["kind"], "playlist");
    assert_eq!(shared["id"], playlist.to_string());
    assert!(shared["album_id"].is_null());
    assert_eq!(shared["covers"], json!([{ "album": setup.album }]));
    assert_eq!(shared["tracks"].as_array().unwrap().len(), 2);

    assert_refused(
        setup.add(SAM, &url).await,
        StatusCode::BAD_REQUEST,
        "That link is to a playlist: add it to your playlists instead.",
    );

    let (status, added) = setup.add_playlist(SAM, &url).await;
    assert_eq!(status, StatusCode::OK, "{added}");
    assert_eq!(added["playlist"]["id"], playlist.to_string());
    assert_eq!(added["playlist"]["is_owner"], false);
    assert_eq!(added["playlist"]["can_edit"], false);
    assert_eq!(added["playlist"]["owner"], "admin");
    assert_eq!(added["playlist"]["covers"], json!([{ "album": setup.album }]));
    assert_eq!(added["tracks"].as_array().unwrap().len(), 2);

    // Among sam's playlists, as one shared with them, which the owner sees.
    let (_, mine) = setup.call(SAM, Method::GET, "/playlists", None).await;
    let mine = mine["items"].as_array().unwrap();
    assert_eq!(mine.len(), 1);
    assert_eq!(mine[0]["id"], playlist.to_string());
    let (_, shares) = setup
        .call(
            ADMIN_TOKEN,
            Method::GET,
            &format!("/playlists/{playlist}/shares"),
            None,
        )
        .await;
    assert_eq!(shares["items"][0]["username"], "sam");
    assert_eq!(shares["items"][0]["can_edit"], false);

    // The owner's changes are sam's to see.
    setup.put_in(playlist, setup.tracks[0]).await;
    let (status, seen) = setup
        .call(SAM, Method::GET, &format!("/playlists/{playlist}"), None)
        .await;
    assert_eq!(status, StatusCode::OK, "{seen}");
    assert_eq!(seen["tracks"].as_array().unwrap().len(), 3);

    // Following again changes nothing, and sam still cannot change it.
    let (status, again) = setup.add_playlist(SAM, &url).await;
    assert_eq!(status, StatusCode::OK, "{again}");
    assert_eq!(again["playlist"]["can_edit"], false);
    let (_, shares) = setup
        .call(
            ADMIN_TOKEN,
            Method::GET,
            &format!("/playlists/{playlist}/shares"),
            None,
        )
        .await;
    assert_eq!(shares["items"].as_array().unwrap().len(), 1);
    let (status, _) = setup
        .call(
            SAM,
            Method::POST,
            &format!("/playlists/{playlist}/tracks"),
            Some(json!({ "track_id": setup.tracks[1] })),
        )
        .await;
    assert!(status.is_client_error());

    // It stays once the link is taken back: it is shared with sam now.
    let (_, links) = setup.call(ADMIN_TOKEN, Method::GET, "/share-links", None).await;
    let link = links["items"][0]["id"].as_str().unwrap().to_owned();
    setup
        .call(ADMIN_TOKEN, Method::DELETE, &format!("/share-links/{link}"), None)
        .await;
    let (status, _) = setup
        .call(SAM, Method::GET, &format!("/playlists/{playlist}"), None)
        .await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn ones_own_playlist_is_not_shared_with_oneself() {
    let setup = setup().await;
    let playlist = setup.playlist().await;
    let (_, url) = setup.share(ADMIN_TOKEN, "playlist", playlist).await;
    let (status, added) = setup.add_playlist(ADMIN_TOKEN, &url).await;
    assert_eq!(status, StatusCode::OK, "{added}");
    assert_eq!(added["playlist"]["is_owner"], true);
    assert_eq!(added["playlist"]["can_edit"], true);
    let (_, shares) = setup
        .call(
            ADMIN_TOKEN,
            Method::GET,
            &format!("/playlists/{playlist}/shares"),
            None,
        )
        .await;
    assert_eq!(shares["items"], json!([]));

    // Only to play: not put among anyone's.
    let (status, played) = setup
        .call(
            SAM,
            Method::POST,
            "/links/playlist",
            Some(json!({ "url": url, "save": false })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{played}");
    assert!(played["playlist"].is_null());
    assert_eq!(played["tracks"].as_array().unwrap().len(), 2);
    let (_, mine) = setup.call(SAM, Method::GET, "/playlists", None).await;
    assert_eq!(mine["items"], json!([]));
}
