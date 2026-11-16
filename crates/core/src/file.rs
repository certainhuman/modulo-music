//! Reading everything Modulo needs from an audio file in one pass: its tags
//! and how its audio is encoded.

use std::path::{Path, PathBuf};

use lofty::config::ParseOptions;
use lofty::file::{AudioFile as _, FileType, TaggedFile, TaggedFileExt as _};
use lofty::mp4::{Mp4Codec, Mp4File};
use lofty::probe::Probe;

use crate::tags::TrackTags;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioFile {
    pub tags: TrackTags,
    pub format: AudioFormat,
}

/// How a file's audio is encoded. Fields the format does not define, or that
/// the file does not state, are `None`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AudioFormat {
    pub codec: Codec,
    pub bitrate_kbps: Option<u32>,
    pub sample_rate_hz: Option<u32>,
    pub bit_depth: Option<u8>,
    pub channels: Option<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Codec {
    Flac,
    Alac,
    Wav,
    Aiff,
    Ape,
    WavPack,
    Mp3,
    Aac,
    Opus,
    Vorbis,
    Musepack,
    Speex,
    /// A container Modulo can read whose codec it does not recognise.
    Unknown,
}

impl Codec {
    /// Stable lower-case name, used in the database and the API.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Flac => "flac",
            Self::Alac => "alac",
            Self::Wav => "wav",
            Self::Aiff => "aiff",
            Self::Ape => "ape",
            Self::WavPack => "wavpack",
            Self::Mp3 => "mp3",
            Self::Aac => "aac",
            Self::Opus => "opus",
            Self::Vorbis => "vorbis",
            Self::Musepack => "musepack",
            Self::Speex => "speex",
            Self::Unknown => "unknown",
        }
    }

    /// Whether decoding gives back exactly the audio that was encoded.
    ///
    /// WAV and AIFF are treated as lossless because they almost always hold
    /// plain PCM, and WavPack because its lossy hybrid mode is rare.
    pub fn is_lossless(self) -> bool {
        matches!(
            self,
            Self::Flac | Self::Alac | Self::Wav | Self::Aiff | Self::Ape | Self::WavPack
        )
    }
}

#[derive(Debug, thiserror::Error)]
#[error("could not read {}: {source}", path.display())]
pub struct ReadError {
    pub path: PathBuf,
    #[source]
    pub source: Box<dyn std::error::Error + Send + Sync>,
}

/// Reads the tags and audio format of the file at `path`.
///
/// A file with no tags at all is not an error: every tag field is empty and
/// only the duration and format are filled in.
pub fn read_audio_file(path: impl AsRef<Path>) -> Result<AudioFile, ReadError> {
    let path = path.as_ref();
    read(path).map_err(|source| ReadError {
        path: path.to_owned(),
        source,
    })
}

fn read(path: &Path) -> Result<AudioFile, Box<dyn std::error::Error + Send + Sync>> {
    let probe = Probe::open(path)?.guess_file_type()?;

    // MP4 is a container: only its own reader says which codec is inside,
    // and that decides whether an `.m4a` file is lossy AAC or lossless ALAC.
    let (file, mp4_codec): (TaggedFile, Option<Mp4Codec>) =
        if probe.file_type() == Some(FileType::Mp4) {
            let mut reader = probe.into_inner();
            let mp4 = Mp4File::read_from(&mut reader, ParseOptions::new())?;
            let codec = mp4.properties().codec();
            (mp4.into(), codec)
        } else {
            (probe.read()?, None)
        };

    let codec = match (file.file_type(), mp4_codec) {
        (FileType::Flac, _) | (FileType::Mp4, Some(Mp4Codec::FLAC)) => Codec::Flac,
        (FileType::Mp4, Some(Mp4Codec::ALAC)) => Codec::Alac,
        (FileType::Mp4, Some(Mp4Codec::AAC)) | (FileType::Aac, _) => Codec::Aac,
        (FileType::Mpeg, _) | (FileType::Mp4, Some(Mp4Codec::MP3)) => Codec::Mp3,
        (FileType::Wav, _) => Codec::Wav,
        (FileType::Aiff, _) => Codec::Aiff,
        (FileType::Ape, _) => Codec::Ape,
        (FileType::WavPack, _) => Codec::WavPack,
        (FileType::Opus, _) => Codec::Opus,
        (FileType::Vorbis, _) => Codec::Vorbis,
        (FileType::Mpc, _) => Codec::Musepack,
        (FileType::Speex, _) => Codec::Speex,
        _ => Codec::Unknown,
    };

    let properties = file.properties();
    Ok(AudioFile {
        tags: TrackTags::from_file(&file),
        format: AudioFormat {
            codec,
            bitrate_kbps: properties.audio_bitrate(),
            sample_rate_hz: properties.sample_rate(),
            bit_depth: properties.bit_depth(),
            channels: properties.channels(),
        },
    })
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::*;
    use crate::tags::MusicBrainzIds;

    fn fixture(name: &str) -> AudioFile {
        let path = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/audio")
            .join(name);
        read_audio_file(path).unwrap()
    }

    #[test]
    fn flac_is_lossless_and_reports_its_resolution() {
        let format = fixture("picard.flac").format;
        assert_eq!(format.codec, Codec::Flac);
        assert!(format.codec.is_lossless());
        assert_eq!(format.sample_rate_hz, Some(44_100));
        assert_eq!(format.bit_depth, Some(16));
        assert_eq!(format.channels, Some(2));
    }

    #[test]
    fn mp3_is_lossy_and_reports_its_bitrate() {
        let format = fixture("plain.mp3").format;
        assert_eq!(format.codec, Codec::Mp3);
        assert!(!format.codec.is_lossless());
        // Encoded at 128 kbps. The bitrate is averaged over the stream, and in
        // a one-second file the encoder's padding frames skew that slightly.
        let bitrate = format.bitrate_kbps.unwrap();
        assert!((126..=132).contains(&bitrate), "{bitrate}");
        assert_eq!(format.sample_rate_hz, Some(44_100));
    }

    #[test]
    fn m4a_files_are_told_apart_by_the_codec_inside() {
        let aac = fixture("aac.m4a").format;
        assert_eq!(aac.codec, Codec::Aac);
        assert!(!aac.codec.is_lossless());

        let alac = fixture("alac.m4a").format;
        assert_eq!(alac.codec, Codec::Alac);
        assert!(alac.codec.is_lossless());
        assert_eq!(alac.bit_depth, Some(16));
    }

    #[test]
    fn opus_is_recognised() {
        let file = fixture("opus.opus");
        assert_eq!(file.format.codec, Codec::Opus);
        assert_eq!(file.tags.title.as_deref(), Some("Night Drive"));
    }

    #[test]
    fn picard_style_tags_are_read_in_full() {
        let radiohead = "a74b1b7f-71a5-4011-9441-d0b5e4122711".parse().ok();
        assert_eq!(
            fixture("picard.flac").tags,
            TrackTags {
                title: Some("Paranoid Android".to_owned()),
                artist: Some("Radiohead".to_owned()),
                album: Some("OK Computer".to_owned()),
                album_artist: Some("Radiohead".to_owned()),
                track_number: Some(2),
                disc_number: Some(1),
                musicbrainz: MusicBrainzIds {
                    recording: "9f9cf187-d6f9-437f-9d98-d59cdbd52757".parse().ok(),
                    release_group: "b1392450-e666-3926-a536-22c65f834433".parse().ok(),
                    artist: radiohead,
                    album_artist: radiohead,
                },
                duration: Duration::from_secs(1),
            }
        );
    }

    #[test]
    fn files_tagged_without_musicbrainz_have_no_ids() {
        let tags = fixture("plain.mp3").tags;
        assert_eq!(tags.title.as_deref(), Some("Night Drive"));
        assert_eq!(tags.artist.as_deref(), Some("The Placeholders"));
        assert_eq!(tags.album.as_deref(), Some("Fixtures"));
        assert_eq!(tags.album_artist, None);
        assert_eq!(tags.track_number, Some(3));
        assert_eq!(tags.disc_number, None);
        assert_eq!(tags.musicbrainz, MusicBrainzIds::default());
    }

    #[test]
    fn a_file_that_is_not_audio_is_an_error_naming_the_path() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("notes.txt");
        std::fs::write(&path, "not audio").unwrap();

        let error = read_audio_file(&path).unwrap_err();

        assert_eq!(error.path, path);
    }
}
