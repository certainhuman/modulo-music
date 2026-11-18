//! Lyrics stored in audio files' tags.

use std::path::Path;

use lofty::file::TaggedFileExt as _;
use lofty::tag::ItemKey;

use crate::file::ReadError;

/// The lyrics in the tags of the file at `path`, as they are written: plain
/// text, or LRC with a time on each line. `None` for a file without any.
pub fn embedded_lyrics(path: impl AsRef<Path>) -> Result<Option<String>, ReadError> {
    let path = path.as_ref();
    let file = lofty::read_from_path(path).map_err(|error| ReadError {
        path: path.to_owned(),
        source: Box::new(error),
    })?;
    // `Lyrics` may hold either kind; `UnsyncLyrics` (ID3's USLT among
    // them) only plain text.
    Ok(file
        .tags()
        .iter()
        .flat_map(|tag| {
            [ItemKey::Lyrics, ItemKey::UnsyncLyrics]
                .into_iter()
                .filter_map(|key| tag.get_string(key))
        })
        .map(str::trim)
        .find(|text| !text.is_empty())
        .map(str::to_owned))
}

#[cfg(test)]
mod tests {
    use lofty::config::WriteOptions;
    use lofty::tag::{Tag, TagExt, TagType};

    use super::*;

    fn fixture(name: &str) -> std::path::PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/audio")
            .join(name)
    }

    #[test]
    fn a_file_without_lyrics_has_none() {
        let path = fixture("picard.flac");
        assert_eq!(embedded_lyrics(&path).unwrap(), None);
    }

    #[test]
    fn lyrics_written_into_a_file_are_read_back() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("song.flac");
        std::fs::copy(fixture("picard.flac"), &path).unwrap();
        let mut tag = Tag::new(TagType::VorbisComments);
        tag.insert_text(
            ItemKey::Lyrics,
            "[00:01.00]First line\n[00:02.50]Second".to_owned(),
        );
        tag.save_to_path(&path, WriteOptions::default()).unwrap();

        assert_eq!(
            embedded_lyrics(&path).unwrap().as_deref(),
            Some("[00:01.00]First line\n[00:02.50]Second")
        );
    }
}
