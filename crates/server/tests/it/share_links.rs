//! Share links: made by the signed in, opened by anyone with one, and
//! stopping for every reason a link should.

use crate::support::{ADMIN_TOKEN, MusicFolder, Song, TestApp, send, send_raw_as_is};
use axum::Router;
use axum::body::Body;
use axum::body::Bytes;
use axum::http::{HeaderMap, Method, Request, StatusCode, header};
use modulo_server::AppState;
use serde_json::{Value, json};
use uuid::Uuid;
use wiremock::MockServer;

/// The token of the second person, sam, who is not an administrator: their
/// name, as `TestApp::signed_in` gives it.
const SAM: &str = "sam";
const HOST: &str = "music.example.org";

struct Setup {
    state: AppState,
    app: Router,
    album: Uuid,
    /// The album's songs, in order.
    tracks: Vec<Uuid>,
    sam: Uuid,
    _folder: MusicFolder,
    _musicbrainz: MockServer,
}

/// A music folder of one album, "Low Orbit" by Mara Vell, of two songs; an
/// administrator, and sam, who is not one.
async fn setup() -> Setup {
    let folder = MusicFolder::new();
    for (n, title) in [(1, "Ignition"), (2, "Halflight <b>live</b>")] {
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
    state.local.as_ref().unwrap().scan().await.unwrap();
    // After the scan, so the album is not in sam's library.
    let sam = crate::support::signed_in(&state.db, "sam", false, SAM).await;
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
        sam,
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

    /// Makes a link as whoever holds `token`; returns its ID and its token.
    async fn share(&self, token: &str, kind: &str, id: Uuid, lasts: &str) -> (Uuid, String) {
        let (status, link) = self
            .call(
                token,
                Method::POST,
                "/share-links",
                Some(json!({ "kind": kind, "id": id, "lasts": lasts })),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{link}");
        let url = link["url"].as_str().unwrap();
        let token = url
            .strip_prefix(&format!("http://{HOST}/s/"))
            .unwrap_or_else(|| panic!("{url} is not made with the request's address"))
            .to_owned();
        (link["id"].as_str().unwrap().parse().unwrap(), token)
    }

    /// Asks for `path` as someone with no account would.
    async fn open(
        &self,
        path: &str,
        headers: &[(header::HeaderName, &str)],
    ) -> (StatusCode, HeaderMap, Bytes) {
        let mut request = Request::get(path).header(header::HOST, HOST);
        for (name, value) in headers {
            request = request.header(name, *value);
        }
        send_raw_as_is(&self.app, request.body(Body::empty()).unwrap()).await
    }

    async fn page(&self, token: &str) -> (StatusCode, String) {
        let (status, _, body) = self.open(&format!("/s/{token}"), &[]).await;
        (status, String::from_utf8(body.to_vec()).unwrap())
    }
}

fn card(html: &str) -> Value {
    let json = html
        .split(r#"<script id="discord:component-embed" type="application/json">"#)
        .nth(1)
        .and_then(|rest| rest.split("</script>").next())
        .expect("no card");
    assert!(json.len() <= 3000, "the card is {} bytes", json.len());
    serde_json::from_str(json).unwrap()
}

#[tokio::test]
async fn a_shared_songs_lyrics_come_by_its_link_and_its_page_has_the_apps_icon() {
    let s = setup().await;
    s._folder.write(
        "Mara Vell/Low Orbit/02 2.lrc",
        b"[00:01.00]Halflight, as sung\n[00:03.50]\n[00:04.00]and again\n",
    );
    let (id, token) = s.share(SAM, "song", s.tracks[1], "7d").await;
    let lyrics = |track: Uuid| format!("/s/{token}/tracks/{track}/lyrics");

    let (status, headers, body) = s.open(&lyrics(s.tracks[1]), &[]).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers[header::CACHE_CONTROL], "private, no-store");
    let found: Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(
        found["lines"][0],
        json!({ "time_ms": 1000, "text": "Halflight, as sung" })
    );
    assert_eq!(found["lines"][1]["text"], "", "a pause");
    assert_eq!(found["instrumental"], false);
    assert!(
        found.get("source").is_none(),
        "where they came from is not said"
    );
    // Only of what the link shares.
    assert_eq!(
        s.open(&lyrics(s.tracks[0]), &[]).await.0,
        StatusCode::NOT_FOUND
    );

    // The page asks for them, and for the app's icon, under /s/ as all of
    // a link is.
    let (_, html) = s.page(&token).await;
    assert!(html.contains(&lyrics(s.tracks[1])));
    assert!(html.contains(r#"id="lyrics-btn""#));
    assert!(html.contains(r#"<link rel="icon" type="image/svg+xml" href="/s/_/icon.svg">"#));
    let (status, headers, body) = s.open("/s/_/icon.svg", &[]).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers[header::CONTENT_TYPE], "image/svg+xml");
    assert!(body.starts_with(b"<svg"));
    for icon in ["/s/_/icon.png", "/s/_/touch-icon.png"] {
        let (status, headers, _) = s.open(icon, &[]).await;
        assert_eq!(status, StatusCode::OK, "{icon}");
        assert_eq!(headers[header::CONTENT_TYPE], "image/png");
    }

    // Taken back, no more.
    let (status, _) = s
        .call(SAM, Method::DELETE, &format!("/share-links/{id}"), None)
        .await;
    assert!(status.is_success());
    assert_eq!(
        s.open(&lyrics(s.tracks[1]), &[]).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test]
async fn a_song_link_opens_its_page_for_anyone() {
    let s = setup().await;
    let (_, token) = s.share(SAM, "song", s.tracks[1], "7d").await;
    assert_eq!(token.len(), 24);

    let (status, headers, body) = s.open(&format!("/s/{token}"), &[]).await;
    assert_eq!(status, StatusCode::OK);
    let html = String::from_utf8(body.to_vec()).unwrap();
    assert_eq!(headers[header::CONTENT_TYPE], "text/html; charset=utf-8");
    // Nothing of it is kept between here and whoever asked, or indexed.
    assert_eq!(headers[header::CACHE_CONTROL], "private, no-store");
    assert_eq!(headers["x-robots-tag"], "noindex, nofollow");
    assert_eq!(headers[header::REFERRER_POLICY], "no-referrer");
    let policy = headers[header::CONTENT_SECURITY_POLICY].to_str().unwrap();
    assert!(policy.contains("script-src 'self'") && policy.contains("frame-ancestors 'none'"));
    let nonce = policy
        .split("'nonce-")
        .nth(1)
        .unwrap()
        .split('\'')
        .next()
        .unwrap();
    assert!(html.contains(&format!(r#"<style nonce="{nonce}">"#)));

    // The song, as text, and what other sites read, at the asked address.
    assert!(html.contains("Halflight &lt;b&gt;live&lt;/b&gt;"));
    assert!(!html.contains("<b>live</b>"));
    assert!(html.contains(&format!(
        r#"<meta property="og:url" content="http://{HOST}/s/{token}">"#
    )));
    assert!(
        html.contains(r#"<meta property="og:title" content="Halflight &lt;b&gt;live&lt;/b&gt;">"#)
    );
    assert!(html.contains("application/json+oembed"));
    let card = card(&html);
    let parts = card["component"]["components"].as_array().unwrap();
    assert!(
        parts[0]["content"]
            .as_str()
            .unwrap()
            .starts_with("### [Halflight \\<b\\>live\\<")
    );
    assert!(
        parts
            .iter()
            .any(|part| part["components"][0]["label"] == "Open player")
    );
    // Whose link it is, is nobody's business.
    assert!(!html.replace(&token, "").contains("sam"));

    // Counted as opened by a person; not by a service reading it.
    s.open(
        &format!("/s/{token}"),
        &[(
            header::USER_AGENT,
            "Mozilla/5.0 (compatible; Discordbot/2.0)",
        )],
    )
    .await;
    let (_, mine) = s.call(SAM, Method::GET, "/share-links", None).await;
    assert_eq!(mine["items"][0]["opened_count"], 1);
}

#[tokio::test]
async fn a_shared_lossless_song_plays_at_high_whatever_asks_and_downloads_as_it_is() {
    let s = setup().await;
    // Three seconds of noise, which FLAC cannot make small.
    if !s.state.transcodes.usable().await {
        eprintln!("no ffmpeg with libopus on PATH, so this test checks nothing");
        return;
    }
    let made = std::process::Command::new("ffmpeg")
        .args(["-hide_banner", "-loglevel", "error", "-y"])
        .args(["-f", "lavfi", "-i", "anoisesrc=d=3:c=pink:r=44100:a=0.3"])
        .args(["-ac", "2", "-c:a", "flac"])
        .args([
            "-metadata",
            "title=Liftoff",
            "-metadata",
            "artist=Mara Vell",
        ])
        .args([
            "-metadata",
            "album=Low Orbit",
            "-metadata",
            "album_artist=Mara Vell",
        ])
        .args(["-metadata", "track=3"])
        .arg(s._folder.path("Mara Vell/Low Orbit/03 3.flac"))
        .status();
    assert!(made.unwrap().success());
    s.state.local.as_ref().unwrap().scan().await.unwrap();
    let track: Uuid = sqlx::query_scalar("SELECT id FROM track WHERE title = 'Liftoff'")
        .fetch_one(&s.state.db)
        .await
        .unwrap();
    let original = std::fs::read(s._folder.path("Mara Vell/Low Orbit/03 3.flac")).unwrap();
    let (_, token) = s.share(SAM, "song", track, "7d").await;
    let audio = format!("/s/{token}/tracks/{track}/audio");

    // Played, it is Opus at 192 kbps, without the page asking, and asking
    // for more changes nothing.
    for asked in ["", "?max_kbps=100000"] {
        let (status, headers, body) = s.open(&format!("{audio}{asked}"), &[]).await;
        assert_eq!(status, StatusCode::OK);
        assert_eq!(headers[header::CONTENT_TYPE], "audio/webm");
        assert!(!headers.contains_key("x-modulo-kbps"));
        assert!(
            body.len() * 3 < original.len(),
            "{} of {}",
            body.len(),
            original.len()
        );
    }

    // Saved, it is the file as it is.
    let (status, headers, body) = s.open(&format!("{audio}?download=1"), &[]).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers[header::CONTENT_TYPE], "audio/flac");
    assert_eq!(body, original);
}

#[tokio::test]
async fn a_shared_song_downloads_as_mp3_or_opus_named_and_tagged() {
    let s = setup().await;
    let formats = s
        .state
        .shares
        .downloads
        .formats(s.state.transcodes.ffmpeg())
        .await;
    if formats.len() < 2 {
        eprintln!("no ffmpeg with libmp3lame and libopus on PATH, so this test checks nothing");
        return;
    }
    let made = std::process::Command::new("ffmpeg")
        .args(["-hide_banner", "-loglevel", "error", "-y"])
        .args(["-f", "lavfi", "-i", "anoisesrc=d=3:c=pink:r=44100:a=0.3"])
        .args(["-ac", "2", "-c:a", "flac"])
        .args([
            "-metadata",
            "title=Not this",
            "-metadata",
            "artist=Mara Vell",
        ])
        .args(["-metadata", "album=Low Orbit", "-metadata", "track=3"])
        .arg(s._folder.path("Mara Vell/Low Orbit/03 3.flac"))
        .status();
    assert!(made.unwrap().success());
    s.state.local.as_ref().unwrap().scan().await.unwrap();
    let track: Uuid = sqlx::query_scalar("SELECT id FROM track WHERE title = 'Not this'")
        .fetch_one(&s.state.db)
        .await
        .unwrap();
    // The catalog's name, not the file's, is what downloads carry.
    sqlx::query("UPDATE track SET title = 'Liftoff' WHERE id = ?")
        .bind(track)
        .execute(&s.state.db)
        .await
        .unwrap();
    let original = std::fs::read(s._folder.path("Mara Vell/Low Orbit/03 3.flac")).unwrap();
    let (_, token) = s.share(SAM, "song", track, "7d").await;

    // What the menu says: the file's own format and size, and the two
    // smaller ones with about how large each is.
    let (status, _, body) = s
        .open(&format!("/s/{token}/tracks/{track}/download"), &[])
        .await;
    assert_eq!(status, StatusCode::OK);
    let said: Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(said["original"]["format"], "FLAC");
    assert_eq!(said["original"]["size_bytes"], original.len() as u64);
    assert_eq!(said["formats"][0]["format"], "mp3");
    assert_eq!(said["formats"][0]["kbps"], 320);
    let mp3_size = said["formats"][0]["size_bytes"].as_i64().unwrap();
    assert!((110_000..=130_000).contains(&mp3_size), "{mp3_size}");
    assert_eq!(said["formats"][1]["format"], "opus");

    let audio = format!("/s/{token}/tracks/{track}/audio?download=1");
    for (format, kind, name, starts) in [
        ("mp3", "audio/mpeg", "Mara Vell - Liftoff.mp3", &b"ID3"[..]),
        (
            "opus",
            "audio/ogg",
            "Mara Vell - Liftoff.opus",
            &b"OggS"[..],
        ),
    ] {
        let (status, headers, body) = s.open(&format!("{audio}&format={format}"), &[]).await;
        assert_eq!(status, StatusCode::OK, "{format}");
        assert_eq!(headers[header::CONTENT_TYPE], kind);
        let disposition = headers[header::CONTENT_DISPOSITION].to_str().unwrap();
        assert!(disposition.contains(name), "{disposition}");
        assert!(body.starts_with(starts), "{format}");
        assert!(body.len() * 2 < original.len(), "{format}: {}", body.len());
        let lower = body.to_ascii_lowercase();
        assert!(
            lower.windows(7).any(|part| part == b"liftoff"),
            "{format} is tagged with the catalog's title"
        );
    }

    // Any other format is the file as it is.
    let (_, headers, body) = s.open(&format!("{audio}&format=wav"), &[]).await;
    assert_eq!(headers[header::CONTENT_TYPE], "audio/flac");
    assert_eq!(body, original);
}

#[tokio::test]
async fn a_shared_song_streams_in_parts_and_downloads_by_name() {
    let s = setup().await;
    let (_, token) = s.share(SAM, "song", s.tracks[0], "7d").await;
    let audio = format!("/s/{token}/tracks/{}/audio", s.tracks[0]);

    let (status, headers, body) = s.open(&audio, &[(header::RANGE, "bytes=0-99")]).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(body.len(), 100);
    assert!(
        headers[header::CONTENT_RANGE]
            .to_str()
            .unwrap()
            .starts_with("bytes 0-99/")
    );
    assert!(!headers.contains_key("x-modulo-rendition"));
    assert_eq!(headers[header::CACHE_CONTROL], "private, no-store");

    let (status, headers, _) = s.open(&format!("{audio}?download=1"), &[]).await;
    assert_eq!(status, StatusCode::OK);
    let disposition = headers[header::CONTENT_DISPOSITION].to_str().unwrap();
    assert!(
        disposition.starts_with(r#"attachment; filename="Mara Vell - Ignition.wav""#),
        "{disposition}"
    );

    // The link opens its own song and nothing else.
    let other = format!("/s/{token}/tracks/{}/audio", s.tracks[1]);
    assert_eq!(s.open(&other, &[]).await.0, StatusCode::NOT_FOUND);
    let anything = format!("/s/{token}/tracks/{}/audio", Uuid::now_v7());
    assert_eq!(s.open(&anything, &[]).await.0, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn an_album_link_lists_its_songs_on_the_page_and_the_card() {
    let s = setup().await;
    let (_, token) = s.share(SAM, "album", s.album, "30d").await;
    let (status, html) = s.page(&token).await;
    assert_eq!(status, StatusCode::OK);
    assert!(html.contains(r#"<h1 class="title">Low Orbit</h1>"#));
    assert!(html.contains("Ignition"));
    assert_eq!(html.matches(r#"class="row""#).count(), 2);
    for track in &s.tracks {
        let audio = format!("/s/{token}/tracks/{track}/audio");
        assert!(html.contains(&audio));
        assert_eq!(
            s.open(&audio, &[(header::RANGE, "bytes=0-9")]).await.0,
            StatusCode::PARTIAL_CONTENT
        );
    }
    let card = card(&html);
    let rows: Vec<&Value> = card["component"]["components"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|part| part["accessory"]["type"] == 2)
        .collect();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0]["components"][0]["content"], "1. Ignition");
    assert_eq!(
        rows[1]["accessory"]["url"],
        format!("http://{HOST}/s/{token}?play=2")
    );

    // The player for other sites may be framed by them; the page may not.
    let (status, headers, _) = s.open(&format!("/s/{token}/embed"), &[]).await;
    assert_eq!(status, StatusCode::OK);
    assert!(
        headers[header::CONTENT_SECURITY_POLICY]
            .to_str()
            .unwrap()
            .contains("frame-ancestors *")
    );
}

#[tokio::test]
async fn oembed_answers_for_links_of_this_server_only() {
    let s = setup().await;
    let (_, token) = s.share(SAM, "album", s.album, "7d").await;
    let page = format!("http://{HOST}/s/{token}");

    let (status, headers, body) = s
        .open(
            &format!("/oembed?url={}&format=json&maxwidth=400", urlencode(&page)),
            &[],
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers[header::CONTENT_TYPE], "application/json");
    let answer: Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(answer["type"], "rich");
    assert_eq!(answer["version"], "1.0");
    assert_eq!(answer["width"], 400);
    assert_eq!(answer["author_name"], "Mara Vell");
    assert!(
        answer["html"]
            .as_str()
            .unwrap()
            .contains(&format!("{page}/embed"))
    );

    let xml = format!("/oembed?url={}&format=xml", urlencode(&page));
    assert_eq!(s.open(&xml, &[]).await.0, StatusCode::NOT_IMPLEMENTED);
    let elsewhere = format!(
        "/oembed?url={}",
        urlencode(&format!("https://elsewhere.example/s/{token}"))
    );
    assert_eq!(s.open(&elsewhere, &[]).await.0, StatusCode::NOT_FOUND);
    let unknown = format!(
        "/oembed?url={}",
        urlencode(&format!("http://{HOST}/s/{}", "x".repeat(24)))
    );
    assert_eq!(s.open(&unknown, &[]).await.0, StatusCode::NOT_FOUND);
}

fn unix_now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64
}

fn urlencode(text: &str) -> String {
    text.bytes()
        .map(|b| {
            if b.is_ascii_alphanumeric() {
                char::from(b).to_string()
            } else {
                format!("%{b:02X}")
            }
        })
        .collect()
}

/// Whether the link `token` still opens anything.
async fn works(s: &Setup, token: &str) -> bool {
    let (status, html) = s.page(token).await;
    match status {
        StatusCode::OK => true,
        StatusCode::NOT_FOUND => {
            // Every link that stopped says the same, whatever the reason.
            assert!(html.contains("This link has ended."));
            false
        }
        other => panic!("{other}: {html}"),
    }
}

#[tokio::test]
async fn a_link_stops_when_it_ends_or_is_taken_back() {
    let s = setup().await;
    let (_, ending) = s.share(SAM, "song", s.tracks[0], "1d").await;
    let (taken, taken_back) = s.share(SAM, "song", s.tracks[0], "7d").await;
    assert!(works(&s, &ending).await && works(&s, &taken_back).await);

    sqlx::query("UPDATE share_link SET expires_at = ? WHERE expires_at IS NOT NULL AND id <> ?")
        .bind(unix_now() - 1)
        .bind(taken)
        .execute(&s.state.db)
        .await
        .unwrap();
    assert!(!works(&s, &ending).await);
    let audio = format!("/s/{ending}/tracks/{}/audio", s.tracks[0]);
    assert_eq!(s.open(&audio, &[]).await.0, StatusCode::NOT_FOUND);

    let (status, _) = s
        .call(SAM, Method::DELETE, &format!("/share-links/{taken}"), None)
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert!(!works(&s, &taken_back).await);
}

#[tokio::test]
async fn a_link_stops_with_its_owners_account() {
    let s = setup().await;
    let (_, token) = s.share(SAM, "album", s.album, "7d").await;
    assert!(works(&s, &token).await);

    let (status, _) = s
        .call(
            ADMIN_TOKEN,
            Method::PATCH,
            &format!("/users/{}", s.sam),
            Some(json!({ "disabled": true })),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    assert!(!works(&s, &token).await);
    // And for good: enabling the account again does not bring it back.
    s.call(
        ADMIN_TOKEN,
        Method::PATCH,
        &format!("/users/{}", s.sam),
        Some(json!({ "disabled": false })),
    )
    .await;
    assert!(!works(&s, &token).await);

    // Deleting an account takes its links with it.
    crate::support::sign_in(&s.state.db, s.sam, "sam-again", "x").await;
    let (_, again) = s.share("sam-again", "song", s.tracks[0], "7d").await;
    assert!(works(&s, &again).await);
    let (status, _) = s
        .call(
            ADMIN_TOKEN,
            Method::DELETE,
            &format!("/users/{}", s.sam),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert!(!works(&s, &again).await);
}

#[tokio::test]
async fn only_administrators_make_links_that_never_end_and_only_while_they_are_one() {
    let s = setup().await;
    let (status, error) = s
        .call(
            SAM,
            Method::POST,
            "/share-links",
            Some(json!({ "kind": "song", "id": s.tracks[0], "lasts": "forever" })),
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{error}");

    let (id, token) = s.share(ADMIN_TOKEN, "song", s.tracks[0], "forever").await;
    let (_, mine) = s.call(ADMIN_TOKEN, Method::GET, "/share-links", None).await;
    assert_eq!(mine["items"][0]["id"], id.to_string());
    assert_eq!(mine["items"][0]["expires_at"], Value::Null);
    assert!(works(&s, &token).await);

    // An administrator no longer, their links that never end stop.
    let admin: Uuid = sqlx::query_scalar("SELECT id FROM account WHERE username = 'admin'")
        .fetch_one(&s.state.db)
        .await
        .unwrap();
    sqlx::query("UPDATE account SET is_admin = 0 WHERE id = ?")
        .bind(admin)
        .execute(&s.state.db)
        .await
        .unwrap();
    assert!(!works(&s, &token).await);
}

#[tokio::test]
async fn a_playlist_link_follows_the_playlist_and_stops_when_its_owner_cannot_see_it() {
    let s = setup().await;
    let (_, playlist) = s
        .call(
            ADMIN_TOKEN,
            Method::POST,
            "/playlists",
            Some(json!({ "name": "Late <drive>" })),
        )
        .await;
    let playlist = playlist["id"].as_str().unwrap().to_owned();
    s.call(
        ADMIN_TOKEN,
        Method::POST,
        &format!("/playlists/{playlist}/tracks"),
        Some(json!({ "track_id": s.tracks[0] })),
    )
    .await;
    let (status, _) = s
        .call(
            ADMIN_TOKEN,
            Method::PUT,
            &format!("/playlists/{playlist}/shares/{}", s.sam),
            Some(json!({ "can_edit": false })),
        )
        .await;
    assert!(status.is_success(), "{status}");

    // Shared with sam, who shares it on.
    let (_, token) = s
        .share(SAM, "playlist", playlist.parse().unwrap(), "7d")
        .await;
    let (_, html) = s.page(&token).await;
    assert!(html.contains("Late &lt;drive&gt;"));
    assert_eq!(html.matches(r#"class="row""#).count(), 1);
    // A song added is on the page too.
    s.call(
        ADMIN_TOKEN,
        Method::POST,
        &format!("/playlists/{playlist}/tracks"),
        Some(json!({ "track_id": s.tracks[1] })),
    )
    .await;
    let (_, html) = s.page(&token).await;
    assert_eq!(html.matches(r#"class="row""#).count(), 2);
    // Nobody else's playlist can be shared.
    let (status, _) = s
        .call(
            SAM,
            Method::POST,
            "/share-links",
            Some(json!({ "kind": "playlist", "id": Uuid::now_v7() })),
        )
        .await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    s.call(
        ADMIN_TOKEN,
        Method::DELETE,
        &format!("/playlists/{playlist}/shares/{}", s.sam),
        None,
    )
    .await;
    assert!(!works(&s, &token).await);
}

#[tokio::test]
async fn people_list_change_and_take_back_their_own_links_and_administrators_everyones() {
    let s = setup().await;
    let (sams, _) = s.share(SAM, "song", s.tracks[0], "7d").await;
    let (admins, _) = s.share(ADMIN_TOKEN, "album", s.album, "7d").await;

    let (_, mine) = s.call(SAM, Method::GET, "/share-links", None).await;
    let items = mine["items"].as_array().unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0]["title"], "Ignition");
    assert_eq!(items[0]["artist"], "Mara Vell");
    assert_eq!(items[0]["kind"], "song");
    assert!(items[0].get("url").is_none(), "the link is said only once");
    assert!(items[0].get("owner").is_none());

    let (status, _) = s
        .call(SAM, Method::GET, "/share-links?everyone=true", None)
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (_, everyone) = s
        .call(ADMIN_TOKEN, Method::GET, "/share-links?everyone=true", None)
        .await;
    let owners: Vec<&str> = everyone["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|link| link["owner"].as_str().unwrap())
        .collect();
    assert_eq!(owners, ["admin", "sam"]);

    // Someone else's link is not there for sam.
    let (status, _) = s
        .call(SAM, Method::DELETE, &format!("/share-links/{admins}"), None)
        .await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    let before = items[0]["expires_at"].as_i64().unwrap();
    let (status, changed) = s
        .call(
            SAM,
            Method::PATCH,
            &format!("/share-links/{sams}"),
            Some(json!({ "lasts": "1d" })),
        )
        .await;
    assert_eq!(status, StatusCode::OK, "{changed}");
    let after = changed["expires_at"].as_i64().unwrap();
    assert!(after < before && before - after > 5 * 86_400);
    let (status, _) = s
        .call(
            SAM,
            Method::PATCH,
            &format!("/share-links/{sams}"),
            Some(json!({ "lasts": "forever" })),
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);

    // An administrator may take back anyone's.
    let (status, _) = s
        .call(
            ADMIN_TOKEN,
            Method::DELETE,
            &format!("/share-links/{sams}"),
            None,
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let (_, mine) = s.call(SAM, Method::GET, "/share-links", None).await;
    assert_eq!(mine["items"], json!([]));
}

#[tokio::test]
async fn guessing_links_is_slowed_down() {
    let s = setup().await;
    let mut limited = None;
    for n in 0..40 {
        let token = format!("{n:0>24}");
        let (status, headers, _) = s.open(&format!("/s/{token}"), &[]).await;
        if status == StatusCode::TOO_MANY_REQUESTS {
            limited = Some((n, headers[header::RETRY_AFTER].to_str().unwrap().to_owned()));
            break;
        }
        assert_eq!(status, StatusCode::NOT_FOUND);
    }
    let (after, wait) = limited.expect("never slowed down");
    assert_eq!(after, 20);
    assert!(wait.parse::<u64>().unwrap() >= 1);
}

#[tokio::test]
async fn links_are_made_with_the_public_address_once_it_is_set() {
    let s = setup().await;
    let (status, error) = s
        .call(
            ADMIN_TOKEN,
            Method::PUT,
            "/admin/public-address",
            Some(json!({ "address": "music.example.org" })),
        )
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{error}");
    let (status, _) = s
        .call(
            SAM,
            Method::PUT,
            "/admin/public-address",
            Some(json!({ "address": "https://x.example" })),
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let (status, view) = s
        .call(
            ADMIN_TOKEN,
            Method::PUT,
            "/admin/public-address",
            Some(json!({ "address": "https://Tunes.Example.net/" })),
        )
        .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(view["in_use"], "https://tunes.example.net");

    let (_, link) = s
        .call(
            SAM,
            Method::POST,
            "/share-links",
            Some(json!({ "kind": "song", "id": s.tracks[0] })),
        )
        .await;
    let url = link["url"].as_str().unwrap();
    assert!(url.starts_with("https://tunes.example.net/s/"), "{url}");
    let token = url.rsplit('/').next().unwrap();
    let (_, html) = s.page(token).await;
    assert!(html.contains(r#"content="https://tunes.example.net/s/"#));
    // A week by default.
    let lasts = link["expires_at"].as_i64().unwrap() - link["created_at"].as_i64().unwrap();
    assert_eq!(lasts, 7 * 86_400);
}
