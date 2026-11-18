//! Pictures embedded in audio files, such as an album's front cover.

use std::path::Path;

use lofty::file::TaggedFileExt as _;
use lofty::picture::PictureType;

use crate::file::ReadError;

/// A picture taken from an audio file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EmbeddedPicture {
    /// Its media type, such as `image/jpeg`.
    pub mime_type: &'static str,
    pub data: Vec<u8>,
}

/// The front cover embedded in the file at `path`, or failing that the
/// first picture in it. `None` for a file with no picture, or none in a
/// format worth showing.
pub fn front_cover(path: impl AsRef<Path>) -> Result<Option<EmbeddedPicture>, ReadError> {
    let path = path.as_ref();
    let file = lofty::read_from_path(path).map_err(|error| ReadError {
        path: path.to_owned(),
        source: Box::new(error),
    })?;
    let pictures: Vec<_> = file.tags().iter().flat_map(|tag| tag.pictures()).collect();
    let chosen = pictures
        .iter()
        .find(|picture| picture.pic_type() == PictureType::CoverFront)
        .or_else(|| pictures.first());
    Ok(chosen.and_then(|picture| {
        let data = picture.data();
        Some(EmbeddedPicture {
            mime_type: image_type(data)?,
            data: data.to_vec(),
        })
    }))
}

/// The media type of image bytes, by their first bytes: only the kinds
/// every platform can show.
pub fn image_type(data: &[u8]) -> Option<&'static str> {
    if data.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some("image/jpeg")
    } else if data.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("image/png")
    } else if data.len() >= 12 && &data[0..4] == b"RIFF" && &data[8..12] == b"WEBP" {
        Some("image/webp")
    } else if data.starts_with(b"GIF87a") || data.starts_with(b"GIF89a") {
        Some("image/gif")
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn image_kinds_are_told_by_their_first_bytes() {
        assert_eq!(image_type(&[0xFF, 0xD8, 0xFF, 0xE0]), Some("image/jpeg"));
        assert_eq!(image_type(b"\x89PNG\r\n\x1a\n...."), Some("image/png"));
        assert_eq!(image_type(b"RIFF\0\0\0\0WEBPVP8 "), Some("image/webp"));
        assert_eq!(image_type(b"GIF89a"), Some("image/gif"));
        assert_eq!(image_type(b"<html>"), None);
        assert_eq!(image_type(&[]), None);
    }

    #[test]
    fn a_file_without_pictures_has_no_cover() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/audio/plain.mp3");
        assert_eq!(front_cover(&path).unwrap(), None);
    }
}
