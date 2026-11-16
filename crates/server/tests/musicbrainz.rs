//! The MusicBrainz client against responses recorded from the real service.

mod common;

use common::{ALBUM, RECORDING, UNKNOWN, client, not_found, recorded};
use modulo_server::musicbrainz::Error;
use modulo_server::musicbrainz::model::display_credit;
use uuid::Uuid;
use wiremock::matchers::{header, method, path, query_param};
use wiremock::{Mock, MockServer, ResponseTemplate};

fn id(text: &str) -> Uuid {
    text.parse().unwrap()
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
        .and(query_param("query", "ok computer"))
        .respond_with(recorded("search_albums.json"))
        .mount(&server)
        .await;

    let albums = client(&server)
        .search_albums("ok computer", 2)
        .await
        .unwrap();

    assert_eq!(albums.len(), 2);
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
        .search_tracks("paranoid android", 2)
        .await
        .unwrap();

    assert_eq!(tracks.len(), 2);
    assert_eq!(tracks[0].id, id(RECORDING));
    assert_eq!(
        display_credit(&tracks[0].artist_credit),
        "Valcke, Van Laethem & Wampers"
    );
    assert_eq!(tracks[0].length, None);
    assert_eq!(tracks[0].releases[0].title, "Psychoasis");
    assert_eq!(tracks[1].length, Some(364_720));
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
async fn a_persistently_busy_service_gives_up_after_three_attempts() {
    let server = MockServer::start().await;
    Mock::given(path(format!("/ws/2/recording/{RECORDING}")))
        .respond_with(ResponseTemplate::new(503))
        .expect(3)
        .mount(&server)
        .await;

    let error = client(&server).recording(id(RECORDING)).await.unwrap_err();

    assert!(matches!(error, Error::Busy), "{error:?}");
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
