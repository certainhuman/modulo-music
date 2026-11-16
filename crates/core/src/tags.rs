//! Track metadata as stored in a file's tags.

use std::path::Path;
use std::time::Duration;

use lofty::file::{AudioFile as _, TaggedFile, TaggedFileExt as _};
use lofty::tag::{Accessor as _, ItemKey, Tag};
use uuid::Uuid;

use crate::file::{ReadError, read_audio_file};

/// The metadata Modulo keeps for a track, independent of the file's tag format.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct TrackTags {
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    pub musicbrainz: MusicBrainzIds,
    pub duration: Duration,
}

/// MusicBrainz identifiers written by taggers such as Picard.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct MusicBrainzIds {
    pub recording: Option<Uuid>,
    pub release_group: Option<Uuid>,
    /// Only set when the track is credited to exactly one artist.
    pub artist: Option<Uuid>,
    /// Only set when the album is credited to exactly one artist.
    pub album_artist: Option<Uuid>,
}

/// Reads the tags and duration of the audio file at `path`.
///
/// A file with no tags at all is not an error: every tag field is empty and
/// only `duration` is filled in.
pub fn read_tags(path: impl AsRef<Path>) -> Result<TrackTags, ReadError> {
    read_audio_file(path).map(|file| file.tags)
}

impl TrackTags {
    pub(crate) fn from_file(file: &TaggedFile) -> Self {
        let duration = file.properties().duration();
        let Some(tag) = file.primary_tag().or_else(|| file.first_tag()) else {
            return Self {
                duration,
                ..Self::default()
            };
        };

        Self {
            title: tag.title().and_then(non_blank),
            artist: tag.artist().and_then(non_blank),
            album: tag.album().and_then(non_blank),
            album_artist: tag.get_string(ItemKey::AlbumArtist).and_then(non_blank),
            track_number: tag.track(),
            disc_number: tag.disk(),
            musicbrainz: MusicBrainzIds {
                recording: single_id(tag, ItemKey::MusicBrainzRecordingId),
                release_group: single_id(tag, ItemKey::MusicBrainzReleaseGroupId),
                artist: single_id(tag, ItemKey::MusicBrainzArtistId),
                album_artist: single_id(tag, ItemKey::MusicBrainzReleaseArtistId),
            },
            duration,
        }
    }
}

/// Taggers sometimes write whitespace-only values; those mean "no value".
fn non_blank(text: impl AsRef<str>) -> Option<String> {
    let text = text.as_ref().trim();
    (!text.is_empty()).then(|| text.to_owned())
}

/// The ID under `key`, if the tag holds exactly one and it is well formed.
///
/// A collaboration has several artist IDs. One ID cannot stand for the whole
/// credit, so such tags yield none.
fn single_id(tag: &Tag, key: ItemKey) -> Option<Uuid> {
    let mut values = tag.get_strings(key);
    let only = values.next()?;
    if values.next().is_some() {
        return None;
    }
    only.trim().parse().ok()
}

#[cfg(test)]
mod tests {
    use lofty::config::WriteOptions;
    use lofty::tag::{TagExt as _, TagItem, TagType};

    use super::*;

    /// One second of 8 kHz, 8-bit, mono PCM silence in a WAV container.
    fn silent_wav() -> Vec<u8> {
        const SAMPLE_RATE: u32 = 8_000;
        let data = vec![0x80u8; SAMPLE_RATE as usize];

        let mut wav = Vec::new();
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&(36 + data.len() as u32).to_le_bytes());
        wav.extend_from_slice(b"WAVE");
        wav.extend_from_slice(b"fmt ");
        wav.extend_from_slice(&16u32.to_le_bytes()); // fmt chunk size
        wav.extend_from_slice(&1u16.to_le_bytes()); // PCM
        wav.extend_from_slice(&1u16.to_le_bytes()); // channels
        wav.extend_from_slice(&SAMPLE_RATE.to_le_bytes());
        wav.extend_from_slice(&SAMPLE_RATE.to_le_bytes()); // byte rate
        wav.extend_from_slice(&1u16.to_le_bytes()); // block align
        wav.extend_from_slice(&8u16.to_le_bytes()); // bits per sample
        wav.extend_from_slice(b"data");
        wav.extend_from_slice(&(data.len() as u32).to_le_bytes());
        wav.extend_from_slice(&data);
        wav
    }

    fn wav_with_tag(tag: &Tag) -> (tempfile::TempDir, std::path::PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("tagged.wav");
        std::fs::write(&path, silent_wav()).unwrap();
        tag.save_to_path(&path, WriteOptions::default()).unwrap();
        (dir, path)
    }

    #[test]
    fn reads_back_tags_written_to_a_file() {
        let mut tag = Tag::new(TagType::Id3v2);
        tag.set_title("Night Drive".to_owned());
        tag.set_artist("The Placeholders".to_owned());
        tag.set_album("Fixtures".to_owned());
        tag.set_track(7);
        tag.set_disk(2);
        let (_dir, path) = wav_with_tag(&tag);

        assert_eq!(
            read_tags(&path).unwrap(),
            TrackTags {
                title: Some("Night Drive".to_owned()),
                artist: Some("The Placeholders".to_owned()),
                album: Some("Fixtures".to_owned()),
                track_number: Some(7),
                disc_number: Some(2),
                duration: Duration::from_secs(1),
                ..TrackTags::default()
            }
        );
    }

    #[test]
    fn untagged_file_has_duration_but_no_tags() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("untagged.wav");
        std::fs::write(&path, silent_wav()).unwrap();

        assert_eq!(
            read_tags(&path).unwrap(),
            TrackTags {
                duration: Duration::from_secs(1),
                ..TrackTags::default()
            }
        );
    }

    #[test]
    fn blank_tag_values_count_as_missing() {
        let mut tag = Tag::new(TagType::Id3v2);
        tag.set_title("   ".to_owned());
        tag.set_artist("Someone".to_owned());
        let (_dir, path) = wav_with_tag(&tag);

        let tags = read_tags(&path).unwrap();

        assert_eq!(tags.title, None);
        assert_eq!(tags.artist.as_deref(), Some("Someone"));
    }

    #[test]
    fn several_artist_ids_yield_none_and_malformed_ids_are_ignored() {
        let id = |n: u128| Uuid::from_u128(n).to_string();
        let mut tag = Tag::new(TagType::Id3v2);
        tag.push(TagItem::new(
            ItemKey::MusicBrainzArtistId,
            lofty::tag::ItemValue::Text(id(1)),
        ));
        tag.push(TagItem::new(
            ItemKey::MusicBrainzArtistId,
            lofty::tag::ItemValue::Text(id(2)),
        ));
        tag.insert_text(ItemKey::MusicBrainzReleaseArtistId, id(3));
        tag.insert_text(ItemKey::MusicBrainzReleaseGroupId, "not-an-id".to_owned());
        let (_dir, path) = wav_with_tag(&tag);

        let ids = read_tags(&path).unwrap().musicbrainz;

        assert_eq!(ids.artist, None);
        assert_eq!(ids.album_artist, Some(Uuid::from_u128(3)));
        assert_eq!(ids.release_group, None);
    }

    #[test]
    fn missing_file_reports_its_path() {
        let error = read_tags("does/not/exist.flac").unwrap_err();
        assert_eq!(error.path, std::path::PathBuf::from("does/not/exist.flac"));
    }
}
