//! Music folders with songs written into them for a test.

use std::path::{Path, PathBuf};

use lofty::config::WriteOptions;
use lofty::tag::{Accessor, ItemKey, Tag, TagExt, TagType};

/// A real audio file from `fixtures/audio` at the workspace root.
pub fn audio_fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../fixtures/audio")
        .join(name)
}

/// The tags to write into a generated test file. Unset fields are left out.
#[derive(Debug, Clone, Copy, Default)]
pub struct Song<'a> {
    pub title: Option<&'a str>,
    pub artist: Option<&'a str>,
    pub album: Option<&'a str>,
    pub album_artist: Option<&'a str>,
    pub track: Option<u32>,
    pub disc: Option<u32>,
    pub recording_mbid: Option<&'a str>,
    pub release_group_mbid: Option<&'a str>,
    pub artist_mbid: Option<&'a str>,
}

/// A temporary music folder.
pub struct MusicFolder {
    dir: tempfile::TempDir,
}

impl AsRef<Path> for MusicFolder {
    fn as_ref(&self) -> &Path {
        self.root()
    }
}

impl MusicFolder {
    pub fn new() -> Self {
        Self {
            dir: tempfile::tempdir().unwrap(),
        }
    }

    pub fn root(&self) -> &Path {
        self.dir.path()
    }

    pub fn path(&self, relative: &str) -> PathBuf {
        self.dir.path().join(relative)
    }

    pub fn write(&self, relative: &str, bytes: &[u8]) {
        let path = self.path(relative);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, bytes).unwrap();
    }

    pub fn copy_fixture(&self, fixture: &str, relative: &str) {
        self.write(relative, &std::fs::read(audio_fixture(fixture)).unwrap());
    }

    /// Writes a tenth of a second of silence as a WAV file carrying `song`'s
    /// tags. With no tags set, the file is left untagged.
    pub fn write_song(&self, relative: &str, song: Song<'_>) {
        self.write(relative, &silent_wav());

        let mut tag = Tag::new(TagType::Id3v2);
        if let Some(title) = song.title {
            tag.set_title(title.to_owned());
        }
        if let Some(artist) = song.artist {
            tag.set_artist(artist.to_owned());
        }
        if let Some(album) = song.album {
            tag.set_album(album.to_owned());
        }
        if let Some(track) = song.track {
            tag.set_track(track);
        }
        if let Some(disc) = song.disc {
            tag.set_disk(disc);
        }
        let extra = [
            (ItemKey::AlbumArtist, song.album_artist),
            (ItemKey::MusicBrainzRecordingId, song.recording_mbid),
            (ItemKey::MusicBrainzReleaseGroupId, song.release_group_mbid),
            (ItemKey::MusicBrainzArtistId, song.artist_mbid),
        ];
        for (key, value) in extra {
            if let Some(value) = value {
                tag.insert_text(key, value.to_owned());
            }
        }
        if !tag.is_empty() {
            tag.save_to_path(self.path(relative), WriteOptions::default())
                .unwrap();
        }
    }

    /// Writes `seconds` of a 1 kHz stereo tone peaking at `amplitude` (1.0
    /// is full scale) as an untagged 48 kHz, 16-bit WAV file. A peak of
    /// [`REFERENCE_AMPLITUDE`] measures -23 LUFS.
    pub fn write_tone(&self, relative: &str, amplitude: f64, seconds: f64) {
        const RATE: u32 = 48_000;
        let frames = (f64::from(RATE) * seconds) as usize;
        let mut data = Vec::with_capacity(frames * 4);
        for frame in 0..frames {
            let value =
                amplitude * (std::f64::consts::TAU * 1000.0 * frame as f64 / f64::from(RATE)).sin();
            let sample = (value * f64::from(i16::MAX)) as i16;
            data.extend_from_slice(&sample.to_le_bytes());
            data.extend_from_slice(&sample.to_le_bytes());
        }
        let mut wav = Vec::with_capacity(44 + data.len());
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&(36 + data.len() as u32).to_le_bytes());
        wav.extend_from_slice(b"WAVEfmt ");
        wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&1u16.to_le_bytes()); // PCM
        wav.extend_from_slice(&2u16.to_le_bytes()); // channels
        wav.extend_from_slice(&RATE.to_le_bytes());
        wav.extend_from_slice(&(RATE * 4).to_le_bytes()); // byte rate
        wav.extend_from_slice(&4u16.to_le_bytes()); // block align
        wav.extend_from_slice(&16u16.to_le_bytes()); // bits per sample
        wav.extend_from_slice(b"data");
        wav.extend_from_slice(&(data.len() as u32).to_le_bytes());
        wav.extend_from_slice(&data);
        self.write(relative, &wav);
    }

    pub fn remove(&self, relative: &str) {
        std::fs::remove_file(self.path(relative)).unwrap();
    }
}

/// The peak level of a tone that measures -23 LUFS: -23 dBFS.
pub const REFERENCE_AMPLITUDE: f64 = 0.070_794_578;

/// A tenth of a second of 8 kHz, 8-bit, mono PCM silence in a WAV container.
fn silent_wav() -> Vec<u8> {
    const SAMPLE_RATE: u32 = 8_000;
    let data = vec![0x80u8; SAMPLE_RATE as usize / 10];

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
