//! The local-files provider end to end: real audio files in a temporary
//! music folder are scanned, matched into the catalog and streamed back.

use crate::support::{ALBUM, MusicFolder, Song, UNKNOWN, get, mount_album, post, send_raw};
use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use modulo_server::local::{ScanError, ScanReport};
use modulo_server::{AppState, api};
use serde_json::{Value, json};
use wiremock::MockServer;

const RADIOHEAD: &str = "a74b1b7f-71a5-4011-9441-d0b5e4122711";
/// "Paranoid Android" as recorded on OK Computer, and as tagged in
/// `fixtures/audio/picard.flac`.
const PARANOID_ANDROID: &str = "9f9cf187-d6f9-437f-9d98-d59cdbd52757";

struct Harness {
    folder: MusicFolder,
    state: AppState,
    app: Router,
    _server: MockServer,
}

impl Harness {
    async fn new() -> Self {
        let server = MockServer::start().await;
        mount_album(&server).await;
        let folder = MusicFolder::new();
        let state = crate::support::TestApp::on(&server)
            .admin()
            .music(&folder)
            .state()
            .await;
        Self {
            app: api::router(state.clone()),
            folder,
            state,
            _server: server,
        }
    }

    async fn refresh(&self, album: &str) -> (StatusCode, Value) {
        post(
            &self.app,
            &format!("/api/v1/catalog/albums/{album}/refresh"),
            json!({}),
        )
        .await
    }

    async fn scan(&self) -> ScanReport {
        self.state.local.as_ref().unwrap().scan().await.unwrap()
    }

    async fn items(&self, kind: &str) -> Vec<Value> {
        let (status, body) = get(&self.app, &format!("/api/v1/catalog/{kind}")).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["items"].as_array().unwrap().clone()
    }

    /// The only album in the catalog, with its tracks.
    async fn only_album(&self) -> Value {
        let albums = self.items("albums").await;
        assert_eq!(albums.len(), 1, "{albums:?}");
        let id = albums[0]["id"].as_str().unwrap();
        get(&self.app, &format!("/api/v1/catalog/albums/{id}"))
            .await
            .1
    }

    async fn import_ok_computer(&self) -> Value {
        let body = json!({ "musicbrainz_id": ALBUM });
        let (status, album) = post(&self.app, "/api/v1/catalog/albums", body).await;
        assert_eq!(status, StatusCode::OK, "{album}");
        album
    }

    async fn stream(
        &self,
        track_id: &str,
        range: Option<&str>,
    ) -> (StatusCode, axum::http::HeaderMap, axum::body::Bytes) {
        // As players ask: audio is sent as it is all the same, so that its
        // byte ranges hold.
        let mut request = Request::get(format!("/api/v1/catalog/tracks/{track_id}/stream"))
            .header(header::ACCEPT_ENCODING, "gzip");
        if let Some(range) = range {
            request = request.header(header::RANGE, range);
        }
        send_raw(&self.app, request.body(Body::empty()).unwrap()).await
    }
}

fn titles(album: &Value) -> Vec<(u64, u64, &str)> {
    album["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| {
            (
                t["disc"].as_u64().unwrap(),
                t["position"].as_u64().unwrap(),
                t["title"].as_str().unwrap(),
            )
        })
        .collect()
}

fn codecs(track: &Value) -> Vec<&str> {
    track["renditions"]
        .as_array()
        .unwrap()
        .iter()
        .map(|r| r["codec"].as_str().unwrap())
        .collect()
}

const NIGHT_DRIVE: Song<'static> = Song {
    title: Some("Night Drive"),
    artist: Some("The Placeholders"),
    album: Some("Fixtures"),
    album_artist: None,
    track: Some(3),
    disc: None,
    recording_mbid: None,
    release_group_mbid: None,
    artist_mbid: None,
};

#[tokio::test]
async fn a_scanned_file_becomes_a_track_with_a_rendition() {
    let h = Harness::new().await;
    h.folder
        .copy_fixture("plain.mp3", "The Placeholders/Fixtures/03 Night Drive.mp3");

    let report = h.scan().await;

    assert_eq!((report.files, report.added, report.failed), (1, 1, 0));
    let album = h.only_album().await;
    assert_eq!(album["title"], "Fixtures");
    assert_eq!(album["musicbrainz_id"], Value::Null);
    assert_eq!(album["artists"][0]["name"], "The Placeholders");
    assert_eq!(titles(&album), [(1, 3, "Night Drive")]);

    let track = &album["tracks"][0];
    assert_eq!(track["artists"][0]["name"], "The Placeholders");
    assert!(track["duration_ms"].as_i64().unwrap() >= 1_000);
    let rendition = &track["renditions"][0];
    assert_eq!(rendition["provider"], "local");
    assert_eq!(rendition["codec"], "mp3");
    assert_eq!(rendition["lossless"], false);
    assert_eq!(rendition["sample_rate_hz"], 44_100);
    assert_eq!(rendition["channels"], 2);
    assert_eq!(rendition["size_bytes"], 17_263);
    // Where the file lives on the server is not for clients.
    assert!(rendition.get("provider_ref").is_none());
}

#[tokio::test]
async fn albums_a_scan_puts_in_libraries_are_told_to_every_device() {
    let h = Harness::new().await;
    let admin: uuid::Uuid = sqlx::query_scalar("SELECT id FROM account")
        .fetch_one(&h.state.db)
        .await
        .unwrap();
    let (_, mut phone) = h
        .state
        .devices
        .connect(admin, uuid::Uuid::now_v7(), "phone", None)
        .await
        .unwrap();
    h.folder
        .copy_fixture("plain.mp3", "The Placeholders/Fixtures/03 Night Drive.mp3");

    h.scan().await;

    let told = tokio::time::timeout(std::time::Duration::from_secs(5), phone.recv())
        .await
        .expect("told within 5 seconds");
    let Some(modulo_server::devices::Outgoing::Text(frame)) = told else {
        panic!("expected a frame, got {told:?}");
    };
    let frame: Value = serde_json::from_str(&frame).unwrap();
    assert_eq!(
        (&frame["type"], &frame["what"]),
        (&json!("changed"), &json!("library"))
    );
    // Nothing new, nothing told.
    h.scan().await;
    assert!(phone.try_recv().is_err());
}

#[tokio::test]
async fn a_second_scan_leaves_unchanged_files_alone() {
    let h = Harness::new().await;
    h.folder.copy_fixture("plain.mp3", "a.mp3");
    h.scan().await;
    let before = h.only_album().await;

    let report = h.scan().await;

    assert_eq!(
        (
            report.files,
            report.added,
            report.updated,
            report.unchanged,
            report.removed
        ),
        (1, 0, 0, 1, 0)
    );
    assert_eq!(h.only_album().await, before);
}

#[tokio::test]
async fn copies_of_a_track_in_several_formats_are_one_track_best_first() {
    let h = Harness::new().await;
    h.folder.copy_fixture("aac.m4a", "phone/night drive.m4a");
    h.folder
        .copy_fixture("plain.mp3", "old rips/night drive.mp3");
    h.folder
        .copy_fixture("alac.m4a", "lossless/night drive.m4a");

    let report = h.scan().await;

    assert_eq!(report.added, 3);
    let album = h.only_album().await;
    assert_eq!(titles(&album), [(1, 3, "Night Drive")]);
    assert_eq!(codecs(&album["tracks"][0]), ["alac", "mp3", "aac"]);
    assert_eq!(h.items("artists").await.len(), 1);
}

#[tokio::test]
async fn a_picard_tagged_file_attaches_to_the_album_imported_from_musicbrainz() {
    let h = Harness::new().await;
    let imported = h.import_ok_computer().await;
    h.folder.copy_fixture(
        "picard.flac",
        "Radiohead/OK Computer/02 Paranoid Android.flac",
    );

    h.scan().await;

    let album = h.only_album().await;
    assert_eq!(album["id"], imported["id"]);
    assert_eq!(album["tracks"].as_array().unwrap().len(), 12);
    assert_eq!(album["tracks"][1]["id"], imported["tracks"][1]["id"]);
    assert_eq!(codecs(&album["tracks"][1]), ["flac"]);
    assert_eq!(codecs(&album["tracks"][0]), [] as [&str; 0]);
    assert_eq!(h.items("artists").await.len(), 1);
}

#[tokio::test]
async fn an_album_scanned_first_is_completed_by_a_later_musicbrainz_import() {
    let h = Harness::new().await;
    h.folder
        .copy_fixture("picard.flac", "paranoid android.flac");
    h.scan().await;
    let scanned = h.only_album().await;
    assert_eq!(scanned["musicbrainz_id"], ALBUM);
    assert_eq!(titles(&scanned), [(1, 2, "Paranoid Android")]);
    assert_eq!(scanned["tracks"][0]["musicbrainz_id"], PARANOID_ANDROID);
    assert_eq!(h.items("artists").await[0]["musicbrainz_id"], RADIOHEAD);

    let imported = h.import_ok_computer().await;

    assert_eq!(imported["id"], scanned["id"]);
    assert_eq!(imported["tracks"].as_array().unwrap().len(), 12);
    assert_eq!(imported["tracks"][1]["id"], scanned["tracks"][0]["id"]);
    assert_eq!(codecs(&imported["tracks"][1]), ["flac"]);
    assert_eq!(h.items("artists").await.len(), 1);
}

#[tokio::test]
async fn files_without_ids_match_an_imported_album_by_name_and_position() {
    let h = Harness::new().await;
    let imported = h.import_ok_computer().await;
    let on_ok_computer = Song {
        artist: Some("radiohead"),
        album: Some("ok computer"),
        ..Song::default()
    };
    h.folder.write_song(
        "06.wav",
        Song {
            title: Some("KARMA POLICE"),
            track: Some(6),
            ..on_ok_computer
        },
    );
    // Same place on the album but another title: not the same track.
    h.folder.write_song(
        "06 demo.wav",
        Song {
            title: Some("Karma Police (demo)"),
            track: Some(6),
            ..on_ok_computer
        },
    );

    h.scan().await;

    let album = h.only_album().await;
    assert_eq!(album["id"], imported["id"]);
    let tracks = titles(&album);
    assert_eq!(tracks.len(), 13);
    assert_eq!(tracks[5], (1, 6, "Karma Police"));
    assert_eq!(codecs(&album["tracks"][5]), ["wav"]);
    // The unmatched file keeps its own entry, after the album's last track.
    assert_eq!(tracks[12], (1, 13, "Karma Police (demo)"));
    assert_eq!(h.items("artists").await.len(), 1);
}

#[tokio::test]
async fn equal_titles_at_different_places_stay_separate_tracks() {
    let h = Harness::new().await;
    let on_album = Song {
        title: Some("Interlude"),
        artist: Some("Someone"),
        album: Some("Record"),
        ..Song::default()
    };
    h.folder.write_song(
        "1.wav",
        Song {
            track: Some(1),
            ..on_album
        },
    );
    h.folder.write_song(
        "5.wav",
        Song {
            track: Some(5),
            ..on_album
        },
    );
    h.folder.write_song(
        "d2.wav",
        Song {
            track: Some(1),
            disc: Some(2),
            ..on_album
        },
    );

    h.scan().await;

    let album = h.only_album().await;
    assert_eq!(
        titles(&album),
        [
            (1, 1, "Interlude"),
            (1, 5, "Interlude"),
            (2, 1, "Interlude")
        ]
    );
    let ids: std::collections::HashSet<&str> = album["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| t["id"].as_str().unwrap())
        .collect();
    assert_eq!(ids.len(), 3);
}

#[tokio::test]
async fn an_album_title_shared_by_two_artists_is_two_albums() {
    let h = Harness::new().await;
    let greatest_hits = Song {
        title: Some("Song"),
        album: Some("Greatest Hits"),
        track: Some(1),
        ..Song::default()
    };
    h.folder.write_song(
        "a.wav",
        Song {
            artist: Some("First Band"),
            ..greatest_hits
        },
    );
    h.folder.write_song(
        "b.wav",
        Song {
            artist: Some("Second Band"),
            ..greatest_hits
        },
    );
    // A compilation: one album artist, different track artists.
    let compilation = Song {
        album: Some("Mixtape"),
        album_artist: Some("Various Artists"),
        ..Song::default()
    };
    h.folder.write_song(
        "c.wav",
        Song {
            title: Some("One"),
            artist: Some("First Band"),
            track: Some(1),
            ..compilation
        },
    );
    h.folder.write_song(
        "d.wav",
        Song {
            title: Some("Two"),
            artist: Some("Second Band"),
            track: Some(2),
            ..compilation
        },
    );

    h.scan().await;

    let albums: Vec<(String, String)> = h
        .items("albums")
        .await
        .iter()
        .map(|a| {
            (
                a["title"].as_str().unwrap().to_owned(),
                a["artists"][0]["name"].as_str().unwrap().to_owned(),
            )
        })
        .collect();
    assert_eq!(
        albums,
        [
            ("Greatest Hits".to_owned(), "First Band".to_owned()),
            ("Greatest Hits".to_owned(), "Second Band".to_owned()),
            ("Mixtape".to_owned(), "Various Artists".to_owned()),
        ]
    );
    assert_eq!(h.items("artists").await.len(), 3);
}

#[tokio::test]
async fn an_untagged_file_is_named_after_itself() {
    let h = Harness::new().await;
    h.folder.write_song("demos/My Song.wav", Song::default());
    h.folder.write_song("demos/Other Song.wav", Song::default());

    let report = h.scan().await;

    assert_eq!(report.added, 2);
    assert_eq!(h.items("albums").await, [] as [Value; 0]);
    let artists = h.items("artists").await;
    assert_eq!(artists.len(), 1);
    assert_eq!(artists[0]["name"], "Unknown Artist");
}

#[tokio::test]
async fn a_removed_file_takes_its_tag_only_entries_with_it() {
    let h = Harness::new().await;
    h.folder.write_song("song.wav", NIGHT_DRIVE);
    h.folder
        .copy_fixture("picard.flac", "paranoid android.flac");
    h.scan().await;
    assert_eq!(h.items("albums").await.len(), 2);

    h.folder.remove("song.wav");
    h.folder.remove("paranoid android.flac");
    let report = h.scan().await;

    assert_eq!((report.files, report.removed), (0, 2));
    // What only the tags vouched for is gone. What MusicBrainz knows stays in
    // the catalog, now without audio.
    let album = h.only_album().await;
    assert_eq!(album["title"], "OK Computer");
    assert_eq!(codecs(&album["tracks"][0]), [] as [&str; 0]);
    let artists = h.items("artists").await;
    assert_eq!(artists.len(), 1);
    assert_eq!(artists[0]["name"], "Radiohead");
}

#[tokio::test]
async fn retagging_a_file_moves_its_rendition() {
    let h = Harness::new().await;
    h.folder.write_song("song.wav", NIGHT_DRIVE);
    h.scan().await;

    h.folder.write_song(
        "song.wav",
        Song {
            title: Some("Night Drive (Extended Mix)"),
            ..NIGHT_DRIVE
        },
    );
    let report = h.scan().await;

    assert_eq!((report.added, report.updated, report.removed), (0, 1, 0));
    let album = h.only_album().await;
    assert_eq!(titles(&album), [(1, 3, "Night Drive (Extended Mix)")]);
    assert_eq!(codecs(&album["tracks"][0]), ["wav"]);
}

impl Harness {
    /// Makes the track a favorite, puts it in a playlist and records a
    /// play of it.
    async fn keep(&self, track_id: &str) {
        let request = Request::put(format!("/api/v1/favorites/{track_id}"))
            .body(Body::empty())
            .unwrap();
        let (status, _, _) = send_raw(&self.app, request).await;
        assert_eq!(status, StatusCode::NO_CONTENT);
        let (status, playlist) =
            post(&self.app, "/api/v1/playlists", json!({ "name": "Kept" })).await;
        assert_eq!(status, StatusCode::OK, "{playlist}");
        let id = playlist["id"].as_str().unwrap();
        let path = format!("/api/v1/playlists/{id}/tracks");
        let (status, body) = post(&self.app, &path, json!({ "track_id": track_id })).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        let play = json!({ "track_id": track_id, "played_at": 1_000, "listened_ms": 60_000 });
        let (status, body) = post(&self.app, "/api/v1/plays", json!({ "plays": [play] })).await;
        assert_eq!(status, StatusCode::OK, "{body}");
    }

    /// How many favorites, playlist entries and plays `track_id` has.
    async fn kept(&self, track_id: &str) -> (i64, i64, i64) {
        let id = uuid::Uuid::parse_str(track_id).unwrap();
        sqlx::query_as(
            "SELECT (SELECT COUNT(*) FROM favorite_track WHERE track_id = ?1),
                    (SELECT COUNT(*) FROM playlist_entry WHERE track_id = ?1),
                    (SELECT COUNT(*) FROM play WHERE track_id = ?1)",
        )
        .bind(id)
        .fetch_one(&self.state.db)
        .await
        .unwrap()
    }
}

#[tokio::test]
async fn correcting_a_files_tags_keeps_its_track_and_what_people_kept_of_it() {
    let h = Harness::new().await;
    h.folder.write_song("song.wav", NIGHT_DRIVE);
    h.scan().await;
    let album = h.only_album().await;
    let track_id = album["tracks"][0]["id"].as_str().unwrap().to_owned();
    h.keep(&track_id).await;

    // Written again as it was, as a tagger saving levels in it would.
    h.folder.write_song("song.wav", NIGHT_DRIVE);
    assert_eq!(h.scan().await.updated, 1);
    assert_eq!(h.only_album().await["tracks"][0]["id"], track_id.as_str());

    h.folder.write_song(
        "song.wav",
        Song {
            title: Some("Night Drive (Extended Mix)"),
            artist: Some("The Placeholders & Friends"),
            track: Some(4),
            ..NIGHT_DRIVE
        },
    );
    assert_eq!(h.scan().await.updated, 1);

    let album = h.only_album().await;
    assert_eq!(titles(&album), [(1, 4, "Night Drive (Extended Mix)")]);
    let track = &album["tracks"][0];
    assert_eq!(track["id"], track_id.as_str());
    assert_eq!(track["artists"][0]["name"], "The Placeholders & Friends");
    assert_eq!(codecs(track), ["wav"]);
    assert_eq!(h.kept(&track_id).await, (1, 1, 1));
    // The artist only the old tags named is gone.
    let artists = h.items("artists").await;
    assert_eq!(artists.len(), 1, "{artists:?}");

    // Off its album, it is still the same track.
    h.folder.write_song(
        "song.wav",
        Song {
            album: None,
            ..NIGHT_DRIVE
        },
    );
    h.scan().await;
    assert!(h.items("albums").await.is_empty());
    assert_eq!(h.kept(&track_id).await, (1, 1, 1));
}

#[tokio::test]
async fn retagging_a_file_as_a_musicbrainz_recording_brings_along_what_people_kept() {
    let h = Harness::new().await;
    let imported = h.import_ok_computer().await;
    let demo = Song {
        title: Some("Paranoid Android (demo)"),
        artist: Some("Radiohead"),
        album: Some("OK Computer"),
        ..Song::default()
    };
    h.folder.write_song("demo.wav", demo);
    h.scan().await;
    let album = h.only_album().await;
    assert_eq!(album["tracks"].as_array().unwrap().len(), 13);
    let demo_id = album["tracks"][12]["id"].as_str().unwrap().to_owned();
    h.keep(&demo_id).await;
    let skip = json!({ "track_id": demo_id, "started_at": 2_000, "listened_ms": 5_000 });
    let (status, body) = post(&h.app, "/api/v1/plays", json!({ "skips": [skip] })).await;
    assert_eq!(status, StatusCode::OK, "{body}");

    h.folder.write_song(
        "demo.wav",
        Song {
            title: Some("Paranoid Android"),
            recording_mbid: Some(PARANOID_ANDROID),
            ..demo
        },
    );
    h.scan().await;

    let album = h.only_album().await;
    assert_eq!(album["tracks"].as_array().unwrap().len(), 12);
    let paranoid_android = imported["tracks"][1]["id"].as_str().unwrap();
    assert_eq!(album["tracks"][1]["id"], paranoid_android);
    assert_eq!(codecs(&album["tracks"][1]), ["wav"]);
    assert_eq!(h.kept(paranoid_android).await, (1, 1, 1));
    assert_eq!(h.kept(&demo_id).await, (0, 0, 0));
    // A skip of it is of the other now, too.
    let skipped: Vec<String> =
        sqlx::query_scalar("SELECT lower(hex(track_id)) FROM skip")
            .fetch_all(&h.state.db)
            .await
            .unwrap();
    assert_eq!(skipped, [paranoid_android.replace('-', "")]);
}

#[tokio::test]
async fn unreadable_hidden_and_non_audio_files_do_not_stop_a_scan() {
    let h = Harness::new().await;
    h.folder.write_song("good.wav", NIGHT_DRIVE);
    h.folder.write("broken.mp3", b"this is not an mp3 file");
    h.folder.write("cover.jpg", b"not audio at all");
    h.folder.write("._good.wav", b"macOS resource fork");
    h.folder.write_song(".trash/deleted.wav", NIGHT_DRIVE);

    let report = h.scan().await;

    assert_eq!((report.files, report.added, report.failed), (2, 1, 1));
    assert_eq!(report.failures.len(), 1);
    assert_eq!(report.failures[0].path, "broken.mp3");
    assert_eq!(titles(&h.only_album().await), [(1, 3, "Night Drive")]);
}

#[tokio::test]
async fn an_unreachable_music_folder_fails_the_scan_and_keeps_what_was_known() {
    let h = Harness::new().await;
    h.folder.write_song("song.wav", NIGHT_DRIVE);
    h.scan().await;
    let library = h.state.local.as_ref().unwrap();

    std::fs::remove_dir_all(h.folder.root()).unwrap();
    let error = library.scan().await.unwrap_err();

    assert!(matches!(error, ScanError::Root { .. }), "{error:?}");
    assert_eq!(codecs(&h.only_album().await["tracks"][0]), ["wav"]);
    let status = library.status();
    assert!(!status.running);
    assert!(
        status
            .last_error
            .unwrap()
            .contains("could not read the music folder")
    );
    assert_eq!(status.last_scan.unwrap().added, 1);
}

#[tokio::test]
async fn a_track_streams_in_full_and_in_ranges() {
    let h = Harness::new().await;
    h.folder.copy_fixture("plain.mp3", "song.mp3");
    h.scan().await;
    let album = h.only_album().await;
    let track_id = album["tracks"][0]["id"].as_str().unwrap();
    let file = std::fs::read(crate::support::audio_fixture("plain.mp3")).unwrap();

    let (status, headers, body) = h.stream(track_id, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers[header::CONTENT_TYPE], "audio/mpeg");
    assert_eq!(headers[header::ACCEPT_RANGES], "bytes");
    assert_eq!(
        headers[header::CONTENT_LENGTH],
        file.len().to_string().as_str()
    );
    assert_eq!(body, file);

    let (status, headers, body) = h.stream(track_id, Some("bytes=100-199")).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        headers[header::CONTENT_RANGE],
        format!("bytes 100-199/{}", file.len()).as_str()
    );
    assert_eq!(body, file[100..200]);

    let (status, _, body) = h.stream(track_id, Some("bytes=17000-")).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(body, file[17_000..]);

    let (status, _, _) = h.stream(track_id, Some("bytes=999999-")).await;
    assert_eq!(status, StatusCode::RANGE_NOT_SATISFIABLE);
}

#[tokio::test]
async fn streaming_serves_the_best_rendition() {
    let h = Harness::new().await;
    h.folder.copy_fixture("plain.mp3", "night drive.mp3");
    h.folder.copy_fixture("alac.m4a", "night drive.m4a");
    h.scan().await;
    let album = h.only_album().await;
    let track_id = album["tracks"][0]["id"].as_str().unwrap();

    let (status, headers, body) = h.stream(track_id, None).await;

    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        body,
        std::fs::read(crate::support::audio_fixture("alac.m4a")).unwrap()
    );
    assert_eq!(headers[header::CONTENT_TYPE], "audio/mp4");
}

#[tokio::test]
async fn a_particular_rendition_can_be_streamed_and_each_stream_says_which() {
    let h = Harness::new().await;
    h.folder.copy_fixture("plain.mp3", "night drive.mp3");
    h.folder.copy_fixture("alac.m4a", "night drive.m4a");
    h.scan().await;
    let album = h.only_album().await;
    let track = &album["tracks"][0];
    let track_id = track["id"].as_str().unwrap();
    let best = track["renditions"][0]["id"].as_str().unwrap();
    let mp3 = track["renditions"][1]["id"].as_str().unwrap();
    let mp3_file = std::fs::read(crate::support::audio_fixture("plain.mp3")).unwrap();

    let (_, headers, _) = h.stream(track_id, None).await;
    assert_eq!(headers["x-modulo-rendition"], best);

    // Resuming a download of the lesser one, from where it stopped.
    let uri = format!("/api/v1/catalog/tracks/{track_id}/stream?rendition={mp3}");
    let request = Request::get(&uri)
        .header(header::RANGE, "bytes=1000-")
        .body(Body::empty())
        .unwrap();
    let (status, headers, body) = send_raw(&h.app, request).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(headers["x-modulo-rendition"], mp3);
    assert_eq!(body, mp3_file[1000..]);

    let gone = format!(
        "/api/v1/catalog/tracks/{track_id}/stream?rendition={}",
        crate::support::UNKNOWN
    );
    let (status, _, body) =
        send_raw(&h.app, Request::get(&gone).body(Body::empty()).unwrap()).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    let body: Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(body["error"]["message"], "no such rendition");
}

#[tokio::test]
async fn a_ceiling_sends_lossless_audio_converted_to_opus_in_ranges() {
    let h = Harness::new().await;
    if !h.state.transcodes.usable().await {
        eprintln!("no ffmpeg with libopus on PATH, so this test checks nothing");
        return;
    }
    // Three seconds of noise, which FLAC cannot make small.
    let made = std::process::Command::new("ffmpeg")
        .args(["-hide_banner", "-loglevel", "error", "-y"])
        .args(["-f", "lavfi", "-i", "anoisesrc=d=3:c=pink:r=44100:a=0.3"])
        .args(["-ac", "2", "-c:a", "flac"])
        .args([
            "-metadata",
            "title=Night Drive",
            "-metadata",
            "artist=The Placeholders",
        ])
        .args(["-metadata", "album=Fixtures", "-metadata", "track=3"])
        .arg(h.folder.path("night drive.flac"))
        .status()
        .unwrap();
    assert!(made.success());
    h.scan().await;
    let album = h.only_album().await;
    let track_id = album["tracks"][0]["id"].as_str().unwrap();
    let rendition = album["tracks"][0]["renditions"][0]["id"].as_str().unwrap();
    let ask = |query: &str, range: Option<&str>| {
        let mut request = Request::get(format!("/api/v1/catalog/tracks/{track_id}/stream{query}"));
        if let Some(range) = range {
            request = request.header(header::RANGE, range);
        }
        send_raw(&h.app, request.body(Body::empty()).unwrap())
    };

    let (status, headers, original) = ask("", None).await;
    assert_eq!(status, StatusCode::OK);
    assert!(!headers.contains_key("x-modulo-kbps"));

    let (status, headers, body) = ask("?max_kbps=192", None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(headers["x-modulo-rendition"], rendition);
    assert_eq!(headers[header::CONTENT_TYPE], "audio/webm");
    assert_eq!(headers["x-modulo-kbps"], "192");
    // A WebM file, far smaller than the FLAC.
    assert_eq!(body[..4], [0x1a, 0x45, 0xdf, 0xa3]);
    assert!(
        body.len() * 4 < original.len(),
        "{} of {}",
        body.len(),
        original.len()
    );

    // In parts, as a player seeking asks.
    let (status, headers, part) = ask("?max_kbps=192", Some("bytes=100-199")).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        headers[header::CONTENT_RANGE],
        format!("bytes 100-199/{}", body.len()).as_str()
    );
    assert_eq!(part, body[100..200]);

    // Low, for a slower connection, is another file; and the rendition
    // asked for by a player reading on is converted the same.
    let (_, headers, low) = ask(&format!("?max_kbps=100&rendition={rendition}"), None).await;
    assert_eq!(headers["x-modulo-kbps"], "96");
    assert_ne!(low, body);

    // A ceiling the FLAC is under sends it as it is.
    let (_, headers, same) = ask("?max_kbps=100000", None).await;
    assert!(!headers.contains_key("x-modulo-kbps"));
    assert_eq!(same, original);
}

#[tokio::test]
async fn tracks_without_audio_cannot_be_streamed() {
    let h = Harness::new().await;
    let imported = h.import_ok_computer().await;
    let no_audio = imported["tracks"][0]["id"].as_str().unwrap();
    h.folder.write_song("song.wav", NIGHT_DRIVE);
    h.scan().await;
    let albums = h.items("albums").await;
    let fixtures = albums.iter().find(|a| a["title"] == "Fixtures").unwrap();
    let album_id = fixtures["id"].as_str().unwrap();
    let (_, album) = get(&h.app, &format!("/api/v1/catalog/albums/{album_id}")).await;
    let vanished = album["tracks"][0]["id"].as_str().unwrap();

    let error_code = async |track_id: &str| {
        let (status, _, body) = h.stream(track_id, None).await;
        let body: Value = serde_json::from_slice(&body).unwrap();
        (status, body["error"]["code"].as_str().unwrap().to_owned())
    };

    // In the catalog, but nothing provides audio for it.
    assert_eq!(
        error_code(no_audio).await,
        (StatusCode::NOT_FOUND, "no_audio".to_owned())
    );
    // Not in the catalog at all.
    assert_eq!(
        error_code(UNKNOWN).await,
        (StatusCode::NOT_FOUND, "not_found".to_owned())
    );
    // Scanned, but the file was deleted before the next scan noticed.
    h.folder.remove("song.wav");
    assert_eq!(
        error_code(vanished).await,
        (StatusCode::NOT_FOUND, "no_audio".to_owned())
    );
}

#[tokio::test]
async fn a_scan_can_be_started_and_followed_over_http() {
    let h = Harness::new().await;
    h.folder.write_song("song.wav", NIGHT_DRIVE);

    let (status, body) = get(&h.app, "/api/v1/library/scan").await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        body,
        json!({ "running": false, "last_scan": null, "last_error": null })
    );

    let (status, _) = post(&h.app, "/api/v1/library/scan", json!({})).await;
    assert_eq!(status, StatusCode::ACCEPTED);

    let mut last = Value::Null;
    for _ in 0..250 {
        last = get(&h.app, "/api/v1/library/scan").await.1;
        if last["running"] == false && !last["last_scan"].is_null() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert_eq!(last["running"], false, "{last}");
    assert_eq!(last["last_scan"]["added"], 1, "{last}");
    assert_eq!(last["last_scan"]["failures"], json!([]));
    assert_eq!(h.items("albums").await.len(), 1);
}

#[tokio::test]
async fn scanning_needs_a_configured_music_folder() {
    let server = MockServer::start().await;
    let app = api::router(crate::support::state(&server).await);

    for (status, body) in [
        get(&app, "/api/v1/library/scan").await,
        post(&app, "/api/v1/library/scan", json!({})).await,
    ] {
        assert_eq!(status, StatusCode::CONFLICT);
        assert_eq!(body["error"]["code"], "local_files_disabled");
    }
}

#[tokio::test]
async fn refreshing_an_album_reads_its_files_again() {
    let h = Harness::new().await;
    let song = Song {
        title: Some("Old Name"),
        artist: Some("Someone"),
        album: Some("Home Recordings"),
        track: Some(1),
        ..Song::default()
    };
    h.folder.write_song("home/01.wav", song);
    h.scan().await;
    let album = h.only_album().await;
    let id = album["id"].as_str().unwrap();
    assert_eq!(album["tracks"][0]["title"], "Old Name");

    // Unchanged, it is left as it is: the same track, favorites and all.
    let (status, refreshed) = h.refresh(id).await;
    assert_eq!(status, StatusCode::OK, "{refreshed}");
    assert_eq!(refreshed["refreshed"], json!(["music_folder"]));
    assert_eq!(
        refreshed["album"]["tracks"][0]["id"],
        album["tracks"][0]["id"]
    );

    // Retagged since, which no scan has seen.
    h.folder.write_song(
        "home/01.wav",
        Song {
            title: Some("A Newer Name"),
            ..song
        },
    );
    let (status, refreshed) = h.refresh(id).await;

    assert_eq!(status, StatusCode::OK, "{refreshed}");
    assert_eq!(refreshed["album"]["tracks"][0]["title"], "A Newer Name");
    assert_eq!(h.only_album().await["tracks"].as_array().unwrap().len(), 1);
}

/// A song on an album MusicBrainz lacks, with no audio of its own and no
/// file in the music folder, as an album from YouTube Music or a link has.
async fn add_song_without_audio(
    db: &sqlx::SqlitePool,
    album: uuid::Uuid,
    position: i64,
    title: &str,
) -> uuid::Uuid {
    let id = uuid::Uuid::now_v7();
    sqlx::query("INSERT INTO track (id, title) VALUES (?, ?)")
        .bind(id)
        .bind(title)
        .execute(db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO album_track (album_id, disc, position, track_id) VALUES (?, 1, ?, ?)")
        .bind(album)
        .bind(position)
        .bind(id)
        .execute(db)
        .await
        .unwrap();
    id
}

#[tokio::test]
async fn a_scan_keeps_songs_that_stream_or_that_someone_kept() {
    let h = Harness::new().await;
    let db = &h.state.db;
    let admin: uuid::Uuid = sqlx::query_scalar("SELECT id FROM account")
        .fetch_one(db)
        .await
        .unwrap();
    let album = uuid::Uuid::now_v7();
    sqlx::query("INSERT INTO album (id, title) VALUES (?, 'Street Eclipse')")
        .bind(album)
        .execute(db)
        .await
        .unwrap();
    let streams = add_song_without_audio(db, album, 1, "Streams from YouTube Music").await;
    let favorite = add_song_without_audio(db, album, 2, "A favorite").await;
    let listed = add_song_without_audio(db, album, 3, "In a playlist").await;
    let played = add_song_without_audio(db, album, 4, "Played").await;
    let nothing = add_song_without_audio(db, album, 5, "Nothing at all").await;
    sqlx::query("INSERT INTO track_source (track_id, source) VALUES (?, '3zwknuj8erw')")
        .bind(streams)
        .execute(db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO favorite_track (account_id, track_id, created_at) VALUES (?, ?, 1)")
        .bind(admin)
        .bind(favorite)
        .execute(db)
        .await
        .unwrap();
    let playlist = uuid::Uuid::now_v7();
    sqlx::query("INSERT INTO playlist (id, account_id, name, created_at) VALUES (?, ?, 'Mix', 1)")
        .bind(playlist)
        .bind(admin)
        .execute(db)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO playlist_entry (id, playlist_id, track_id, position, added_at)
         VALUES (?, ?, ?, 1, 1)",
    )
    .bind(uuid::Uuid::now_v7())
    .bind(playlist)
    .bind(listed)
    .execute(db)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO play (id, account_id, track_id, played_at, listened_ms)
         VALUES (?, ?, ?, 1, 60000)",
    )
    .bind(uuid::Uuid::now_v7())
    .bind(admin)
    .bind(played)
    .execute(db)
    .await
    .unwrap();

    // As at every start, with no file to say anything of them.
    h.scan().await;

    let left: Vec<String> = sqlx::query_scalar(
        "SELECT t.title FROM album_track at JOIN track t ON t.id = at.track_id
         WHERE at.album_id = ? ORDER BY at.position",
    )
    .bind(album)
    .fetch_all(db)
    .await
    .unwrap();
    // Only the song nothing anchors goes; the album keeps the rest.
    assert_eq!(
        left,
        [
            "Streams from YouTube Music",
            "A favorite",
            "In a playlist",
            "Played"
        ]
    );
    let gone: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM track WHERE id = ?")
        .bind(nothing)
        .fetch_one(db)
        .await
        .unwrap();
    assert_eq!(gone, 0);
}
