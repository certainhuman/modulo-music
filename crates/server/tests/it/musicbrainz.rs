//! The MusicBrainz client against responses recorded from the real service.

use std::time::Duration;

use crate::support::{ALBUM, RECORDING, UNKNOWN, client, not_found, recorded};
use modulo_server::musicbrainz::model::display_credit;
use modulo_server::musicbrainz::{Error, Matching, MusicBrainz, Pacing, in_background};
use serde_json::json;
use uuid::Uuid;
use wiremock::matchers::{header, method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

fn id(text: &str) -> Uuid {
    text.parse().unwrap()
}

/// What the client asks for "ok computer": each word in the title or the
/// artist, and an official release.
const OK_COMPUTER: &str = "(releasegroup:ok OR artist:ok) AND \
     (releasegroup:computer OR artist:computer) AND status:official";

/// A page of an album search holding albums numbered `first..first + length`,
/// out of `total` that matched.
fn album_page(total: u32, first: u32, length: u32) -> ResponseTemplate {
    let groups: Vec<_> = (first..first + length)
        .map(|number| json!({ "id": Uuid::from_u128(number.into()), "title": format!("Album {number}") }))
        .collect();
    ResponseTemplate::new(200).set_body_json(json!({
        "count": total,
        "offset": first,
        "release-groups": groups,
    }))
}

/// Mounts `answer` for the page of the "ok computer" search at `offset`,
/// which must be asked for exactly `times` times.
async fn mount_page(server: &MockServer, offset: u32, answer: ResponseTemplate, times: u64) {
    Mock::given(path("/ws/2/release-group"))
        .and(query_param("query", OK_COMPUTER))
        .and(query_param("offset", offset.to_string()))
        .respond_with(answer)
        .expect(times)
        .mount(server)
        .await;
}

#[tokio::test]
async fn artist_search_sends_a_json_query_and_identifies_itself() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/ws/2/artist"))
        .and(query_param("query", "radiohead"))
        .and(query_param("limit", "5"))
        .and(query_param("fmt", "json"))
        .and(header("user-agent", "modulo-tests"))
        .respond_with(recorded("search_artists.json"))
        .expect(1)
        .mount(&server)
        .await;

    let artists = client(&server)
        .search_artists("Radiohead", 5)
        .await
        .unwrap();

    assert_eq!(artists.len(), 2);
    assert_eq!(artists[0].id, id("a74b1b7f-71a5-4011-9441-d0b5e4122711"));
    assert_eq!(artists[0].name, "Radiohead");
    assert_eq!(artists[0].kind.as_deref(), Some("Group"));
    assert_eq!(artists[0].country.as_deref(), Some("GB"));
    assert_eq!(artists[0].score, Some(100));
    assert_eq!(artists[0].disambiguation, None);
    assert_eq!(artists[1].name, "On a Friday");
    assert_eq!(artists[1].country, None);
    assert!(artists[1].disambiguation.is_some());
}

#[tokio::test]
async fn album_search_returns_release_groups_with_their_credits() {
    let server = MockServer::start().await;
    Mock::given(path("/ws/2/release-group"))
        .and(query_param("query", OK_COMPUTER))
        .and(query_param("limit", "100"))
        .respond_with(recorded("search_albums.json"))
        .expect(1)
        .mount(&server)
        .await;

    let found = client(&server).search_albums("OK Computer").await.unwrap();

    assert_eq!(found.matching, Matching::EveryWord);
    // The recording says thousands matched: far too many to fetch.
    assert!(!found.complete);
    let albums = found.items;
    assert_eq!(albums.len(), 2);
    assert_eq!(albums[0].release_count, Some(1));
    assert_eq!(albums[1].release_count, Some(39));
    assert_eq!(
        display_credit(&albums[0].artist_credit),
        "Lemaitre & RebMoe"
    );
    assert_eq!(albums[0].primary_type.as_deref(), Some("Single"));
    assert_eq!(albums[1].id, id(ALBUM));
    assert_eq!(albums[1].title, "OK Computer");
    assert_eq!(albums[1].first_release_date.as_deref(), Some("1997-05-21"));
}

#[tokio::test]
async fn track_search_returns_recordings_with_or_without_a_length() {
    let server = MockServer::start().await;
    Mock::given(path("/ws/2/recording"))
        .respond_with(recorded("search_tracks.json"))
        .mount(&server)
        .await;

    let tracks = client(&server)
        .search_tracks("paranoid android")
        .await
        .unwrap()
        .items;

    assert_eq!(tracks.len(), 2);
    assert_eq!(tracks[0].id, id(RECORDING));
    assert_eq!(
        display_credit(&tracks[0].artist_credit),
        "Valcke, Van Laethem & Wampers"
    );
    assert_eq!(tracks[0].length, None);
    let release = &tracks[0].releases[0];
    assert_eq!(release.title, "Psychoasis");
    assert_eq!(release.status.as_deref(), Some("Official"));
    assert_eq!(release.date.as_deref(), Some("2001"));
    let group = release.release_group.as_ref().unwrap();
    assert_eq!(group.primary_type.as_deref(), Some("Album"));
    assert_eq!(
        group.secondary_types.as_deref(),
        Some(&["Compilation".to_owned()][..])
    );
    assert_eq!(tracks[1].length, Some(364_720));
}

#[tokio::test]
async fn a_search_with_few_enough_matches_is_fetched_whole() {
    let server = MockServer::start().await;
    mount_page(&server, 0, album_page(250, 0, 100), 1).await;
    mount_page(&server, 100, album_page(250, 100, 100), 1).await;
    mount_page(&server, 200, album_page(250, 200, 50), 1).await;

    let found = client(&server).search_albums("ok computer").await.unwrap();

    assert!(found.complete);
    assert_eq!(found.items.len(), 250);
    assert_eq!(found.items[249].title, "Album 249");
}

#[tokio::test]
async fn the_rest_of_a_search_is_asked_for_at_once() {
    // Each later page waits for its turn alone, not for the one before it
    // to arrive.
    let server = MockServer::start().await;
    let slow = Duration::from_millis(800);
    mount_page(&server, 0, album_page(250, 0, 100), 1).await;
    mount_page(&server, 100, album_page(250, 100, 100).set_delay(slow), 1).await;
    mount_page(&server, 200, album_page(250, 200, 50).set_delay(slow), 1).await;

    let started = std::time::Instant::now();
    let found = client(&server).search_albums("ok computer").await.unwrap();

    assert_eq!(found.items.len(), 250);
    assert!(started.elapsed() < slow * 2, "took {:?}", started.elapsed());
}

#[tokio::test]
async fn a_result_repeated_on_a_later_page_is_kept_once() {
    // MusicBrainz shuffles equal matches between requests, so the second
    // page can begin with what ended the first.
    let server = MockServer::start().await;
    mount_page(&server, 0, album_page(150, 0, 100), 1).await;
    mount_page(&server, 100, album_page(150, 98, 50), 1).await;

    let found = client(&server).search_albums("ok computer").await.unwrap();

    // Albums 0 to 147, with 98 and 99 once each.
    assert_eq!(found.items.len(), 148);
    let titles: Vec<&str> = found.items[97..101]
        .iter()
        .map(|album| album.title.as_str())
        .collect();
    assert_eq!(titles, ["Album 97", "Album 98", "Album 99", "Album 100"]);
    // Every page was fetched, which is all that can be asked.
    assert!(found.complete);
}

#[tokio::test]
async fn a_search_with_too_many_matches_stops_at_the_first_page() {
    let server = MockServer::start().await;
    mount_page(&server, 0, album_page(301, 0, 100), 1).await;
    mount_page(&server, 100, album_page(301, 100, 100), 0).await;

    let found = client(&server).search_albums("ok computer").await.unwrap();

    assert!(!found.complete);
    assert_eq!(found.items.len(), 100);
}

#[tokio::test]
async fn a_search_is_never_more_than_three_requests() {
    // A server that says 300 matched but hands them out ten at a time.
    let server = MockServer::start().await;
    mount_page(&server, 0, album_page(300, 0, 10), 1).await;
    mount_page(&server, 10, album_page(300, 10, 10), 1).await;
    mount_page(&server, 20, album_page(300, 20, 10), 1).await;
    mount_page(&server, 30, album_page(300, 30, 10), 0).await;

    let found = client(&server).search_albums("ok computer").await.unwrap();

    assert!(!found.complete);
    assert_eq!(found.items.len(), 30);
}

#[tokio::test]
async fn a_later_page_that_fails_leaves_what_was_already_found() {
    let server = MockServer::start().await;
    mount_page(&server, 0, album_page(150, 0, 100), 1).await;
    mount_page(&server, 100, ResponseTemplate::new(500), 1).await;

    let found = client(&server).search_albums("ok computer").await.unwrap();

    assert!(!found.complete);
    assert_eq!(found.items.len(), 100);
}

#[tokio::test]
async fn a_search_no_title_or_artist_satisfies_falls_back_to_loose_matching() {
    let server = MockServer::start().await;
    Mock::given(path("/ws/2/release-group"))
        .and(query_param(
            "query",
            "(releasegroup:ok OR artist:ok) AND \
             (releasegroup:computr OR artist:computr) AND status:official",
        ))
        .respond_with(album_page(0, 0, 0))
        .expect(1)
        .mount(&server)
        .await;
    Mock::given(path("/ws/2/release-group"))
        .and(query_param("query", "ok computr"))
        .and(query_param("limit", "100"))
        .respond_with(recorded("search_albums.json"))
        .expect(1)
        .mount(&server)
        .await;

    let found = client(&server).search_albums("OK Computr").await.unwrap();

    assert_eq!(found.matching, Matching::Loose);
    assert_eq!(found.items.len(), 2);
    assert_eq!(found.items[1].score, Some(100));
}

#[tokio::test]
async fn a_search_of_punctuation_alone_is_left_to_loose_matching() {
    let server = MockServer::start().await;
    Mock::given(path("/ws/2/release-group"))
        .and(query_param("query", r"\( \)"))
        .respond_with(album_page(1, 0, 1))
        .expect(1)
        .mount(&server)
        .await;

    let found = client(&server).search_albums("( )").await.unwrap();

    assert_eq!(found.matching, Matching::Loose);
    assert!(found.complete);
}

#[tokio::test]
async fn search_text_is_sent_as_plain_words_not_query_syntax() {
    let server = MockServer::start().await;
    Mock::given(path("/ws/2/artist"))
        .and(query_param("query", r"ac\/dc"))
        .respond_with(recorded("search_artists.json"))
        .expect(1)
        .mount(&server)
        .await;

    client(&server).search_artists("AC/DC", 5).await.unwrap();
}

#[tokio::test]
async fn an_unknown_id_is_reported_as_not_found() {
    let server = MockServer::start().await;
    Mock::given(path(format!("/ws/2/recording/{UNKNOWN}")))
        .respond_with(not_found())
        .mount(&server)
        .await;

    let error = client(&server).recording(id(UNKNOWN)).await.unwrap_err();

    assert!(matches!(error, Error::NotFound), "{error:?}");
}

#[tokio::test]
async fn a_busy_answer_is_retried_until_it_succeeds() {
    let server = MockServer::start().await;
    Mock::given(path(format!("/ws/2/recording/{RECORDING}")))
        .respond_with(ResponseTemplate::new(503))
        .up_to_n_times(2)
        .expect(2)
        .mount(&server)
        .await;
    Mock::given(path(format!("/ws/2/recording/{RECORDING}")))
        .respond_with(recorded("recording.json"))
        .expect(1)
        .mount(&server)
        .await;

    let recording = client(&server).recording(id(RECORDING)).await.unwrap();

    assert_eq!(recording.title, "Paranoid Android");
}

#[tokio::test]
async fn a_persistently_busy_service_gives_up_after_ten_attempts() {
    let server = MockServer::start().await;
    Mock::given(path(format!("/ws/2/recording/{RECORDING}")))
        .respond_with(ResponseTemplate::new(503))
        .expect(10)
        .mount(&server)
        .await;

    let error = client(&server).recording(id(RECORDING)).await.unwrap_err();

    assert!(matches!(error, Error::Busy), "{error:?}");
}

#[tokio::test]
async fn in_the_background_a_busy_service_is_given_up_on_after_five_attempts() {
    let server = MockServer::start().await;
    Mock::given(path(format!("/ws/2/recording/{RECORDING}")))
        .respond_with(ResponseTemplate::new(503))
        .expect(5)
        .mount(&server)
        .await;

    let client = client(&server);
    let error = in_background(client.recording(id(RECORDING)))
        .await
        .unwrap_err();

    assert!(matches!(error, Error::Busy), "{error:?}");
}

#[tokio::test]
async fn a_busy_answer_that_says_when_to_retry_is_taken_at_its_word() {
    // MusicBrainz sheds load with "503, Retry-After: 0". Left to its own
    // judgment this client would wait an hour.
    let server = MockServer::start().await;
    Mock::given(path(format!("/ws/2/recording/{RECORDING}")))
        .respond_with(ResponseTemplate::new(503).insert_header("Retry-After", "0"))
        .up_to_n_times(3)
        .expect(3)
        .mount(&server)
        .await;
    Mock::given(path(format!("/ws/2/recording/{RECORDING}")))
        .respond_with(recorded("recording.json"))
        .mount(&server)
        .await;
    let pacing = Pacing {
        min_interval: Duration::ZERO,
        busy_backoff: Duration::from_secs(3600),
    };
    let patient = MusicBrainz::new(&server.uri(), "modulo-tests", pacing).unwrap();

    let recording = tokio::time::timeout(Duration::from_secs(10), patient.recording(id(RECORDING)))
        .await
        .expect("the retries should not have waited")
        .unwrap();

    assert_eq!(recording.title, "Paranoid Android");
}

#[tokio::test]
async fn other_failures_are_not_retried() {
    let server = MockServer::start().await;
    Mock::given(path(format!("/ws/2/recording/{RECORDING}")))
        .respond_with(ResponseTemplate::new(500))
        .expect(1)
        .mount(&server)
        .await;

    let error = client(&server).recording(id(RECORDING)).await.unwrap_err();

    assert!(matches!(error, Error::Status(500)), "{error:?}");
}

#[tokio::test]
async fn an_unreadable_body_is_a_decode_error() {
    let server = MockServer::start().await;
    Mock::given(path(format!("/ws/2/recording/{RECORDING}")))
        .respond_with(ResponseTemplate::new(200).set_body_raw("<html>", "text/html"))
        .mount(&server)
        .await;

    let error = client(&server).recording(id(RECORDING)).await.unwrap_err();

    assert!(matches!(error, Error::Decode(_)), "{error:?}");
}
