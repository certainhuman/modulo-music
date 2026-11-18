//! Track metadata as stored in a file's tags.

use std::path::Path;
use std::time::Duration;

use lofty::config::WriteOptions;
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

/// What [`write_tags`] puts into a file: the catalog's own account of a
/// track, so that the file says what it is wherever it ends up.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct TagsToWrite {
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub track_number: Option<u32>,
    pub disc_number: Option<u32>,
    /// As MusicBrainz gives it: YYYY, YYYY-MM or YYYY-MM-DD.
    pub date: Option<String>,
    pub musicbrainz: MusicBrainzIds,
}

#[derive(Debug, thiserror::Error)]
#[error("could not write tags to {}: {source}", path.display())]
pub struct WriteError {
    pub path: std::path::PathBuf,
    #[source]
    pub source: Box<dyn std::error::Error + Send + Sync>,
}

/// Writes `tags` into the file at `path`, in the file's own kind of tag,
/// over whatever those fields held. Other fields are left as they were.
pub fn write_tags(path: impl AsRef<Path>, tags: &TagsToWrite) -> Result<(), WriteError> {
    let path = path.as_ref();
    write(path, tags).map_err(|source| WriteError {
        path: path.to_owned(),
        source,
    })
}

fn write(path: &Path, tags: &TagsToWrite) -> Result<(), Box<dyn std::error::Error + Send + Sync>> {
    let mut file = lofty::read_from_path(path)?;
    let kind = file.primary_tag_type();
    if file.tag(kind).is_none() {
        file.insert_tag(Tag::new(kind));
    }
    let tag = file.tag_mut(kind).ok_or("the file has no room for tags")?;

    tag.set_title(tags.title.clone());
    tag.set_artist(tags.artist.clone());
    let text = |tag: &mut Tag, key: ItemKey, value: Option<String>| match value {
        Some(value) => {
            tag.insert_text(key, value);
        }
        None => tag.remove_key(key),
    };
    text(tag, ItemKey::AlbumTitle, tags.album.clone());
    text(tag, ItemKey::AlbumArtist, tags.album_artist.clone());
    text(tag, ItemKey::RecordingDate, tags.date.clone());
    match tags.track_number {
        Some(number) => tag.set_track(number),
        None => tag.remove_track(),
    }
    match tags.disc_number {
        Some(number) => tag.set_disk(number),
        None => tag.remove_disk(),
    }
    let ids = &tags.musicbrainz;
    let id = |id: Option<Uuid>| id.map(|id| id.to_string());
    text(tag, ItemKey::MusicBrainzRecordingId, id(ids.recording));
    text(
        tag,
        ItemKey::MusicBrainzReleaseGroupId,
        id(ids.release_group),
    );
    text(tag, ItemKey::MusicBrainzArtistId, id(ids.artist));
    text(
        tag,
        ItemKey::MusicBrainzReleaseArtistId,
        id(ids.album_artist),
    );

    file.save_to_path(path, WriteOptions::default())?;
    Ok(())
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

    fn written() -> TagsToWrite {
        TagsToWrite {
            title: "Airbag".to_owned(),
            artist: "Radiohead".to_owned(),
            album: Some("OK Computer".to_owned()),
            album_artist: Some("Radiohead".to_owned()),
            track_number: Some(1),
            disc_number: Some(1),
            date: Some("1997-05-21".to_owned()),
            musicbrainz: MusicBrainzIds {
                recording: Some(Uuid::from_u128(1)),
                release_group: Some(Uuid::from_u128(2)),
                artist: Some(Uuid::from_u128(3)),
                album_artist: Some(Uuid::from_u128(3)),
            },
        }
    }

    #[test]
    fn written_tags_read_back_over_what_was_there() {
        let mut tag = Tag::new(TagType::Id3v2);
        tag.set_title("Airbag (Official Audio)".to_owned());
        tag.set_artist("RadioheadVEVO".to_owned());
        tag.set_track(9);
        let (_dir, path) = wav_with_tag(&tag);

        write_tags(&path, &written()).unwrap();

        assert_eq!(
            read_tags(&path).unwrap(),
            TrackTags {
                title: Some("Airbag".to_owned()),
                artist: Some("Radiohead".to_owned()),
                album: Some("OK Computer".to_owned()),
                album_artist: Some("Radiohead".to_owned()),
                track_number: Some(1),
                disc_number: Some(1),
                musicbrainz: written().musicbrainz,
                duration: Duration::from_secs(1),
            }
        );
    }

    #[test]
    fn tags_are_written_into_an_untagged_opus_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("song.opus");
        std::fs::copy(
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/audio/opus.opus"),
            &path,
        )
        .unwrap();
        let mut tags = written();
        tags.album = None;
        tags.track_number = None;

        write_tags(&path, &tags).unwrap();

        let read = read_tags(&path).unwrap();
        assert_eq!(read.title.as_deref(), Some("Airbag"));
        assert_eq!(read.album, None);
        assert_eq!(read.track_number, None);
        assert_eq!(read.musicbrainz, tags.musicbrainz);
        assert!(read.duration > Duration::ZERO);
    }

    #[test]
    fn missing_file_reports_its_path() {
        let error = read_tags("does/not/exist.flac").unwrap_err();
        assert_eq!(error.path, std::path::PathBuf::from("does/not/exist.flac"));
    }
}
