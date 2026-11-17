//! What sources that download through another program (slskd, qBittorrent)
//! have in common: telling what a file is from its name, and taking a
//! finished file from that program's downloads folder.
//!
//! The other program says where it put a file, and the server only believes
//! it within the folder the administrator named, and only for a file whose
//! name and size are as expected. Whatever is taken must then be audio that
//! `modulo-core` can read, or it is thrown away.

use std::io;
use std::path::{Component, Path, PathBuf};

use walkdir::WalkDir;

use super::Quality;

/// How deep in the downloads folder a finished file is looked for when it
/// is not where it was expected.
const SEARCH_DEPTH: usize = 6;

/// The codec, and whether it is lossless, for an audio file's extension.
/// `None` for anything that is not audio the server can play.
pub fn audio_kind(extension: &str) -> Option<(&'static str, bool)> {
    Some(match extension.to_ascii_lowercase().as_str() {
        "flac" => ("flac", true),
        "wav" => ("wav", true),
        "aif" | "aiff" => ("aiff", true),
        "ape" => ("ape", true),
        "wv" => ("wavpack", true),
        "alac" => ("alac", true),
        "mp3" => ("mp3", false),
        // An .m4a file can hold ALAC as well as AAC; the file itself says
        // which once it has arrived.
        "m4a" | "aac" | "mp4" => ("aac", false),
        "ogg" | "oga" => ("vorbis", false),
        "opus" => ("opus", false),
        "mpc" => ("musepack", false),
        _ => return None,
    })
}

/// What a file's name and what its source says suggest about its quality.
pub fn quality_of(
    file_name: &str,
    bitrate_kbps: Option<u32>,
    sample_rate_hz: Option<u32>,
    bit_depth: Option<u32>,
) -> Option<Quality> {
    let extension = Path::new(file_name).extension()?.to_str()?;
    let (codec, lossless) = audio_kind(extension)?;
    Some(Quality {
        codec: codec.to_owned(),
        lossless,
        bitrate_kbps: bitrate_kbps.filter(|&rate| rate > 0),
        sample_rate_hz: sample_rate_hz.filter(|&rate| rate > 0),
        bit_depth: bit_depth.filter(|&depth| depth > 0),
    })
}

/// The last part of a path written with either kind of slash, as Soulseek
/// peers on Windows and elsewhere both do.
pub fn last_part(path: &str) -> &str {
    path.rsplit(['/', '\\']).next().unwrap_or(path)
}

/// A file name that is safe to look for or create: no folders, no `..`.
fn plain_name(name: &str) -> Option<&str> {
    let mut components = Path::new(name).components();
    match (components.next(), components.next()) {
        (Some(Component::Normal(_)), None) => Some(name),
        _ => None,
    }
}

/// Finds a finished download named `name` of `size` bytes in `folder`:
/// first at each of `expected` (paths relative to the folder), then
/// anywhere a few levels down. Never outside the folder.
pub fn find_finished(
    folder: &Path,
    expected: &[PathBuf],
    name: &str,
    size: Option<u64>,
) -> Option<PathBuf> {
    let name = plain_name(name)?;
    let fits = |path: &Path| {
        path.file_name().and_then(|file| file.to_str()) == Some(name)
            && std::fs::metadata(path).is_ok_and(|metadata| {
                metadata.is_file() && size.is_none_or(|size| metadata.len() == size)
            })
    };
    for relative in expected {
        let stays_inside = relative
            .components()
            .all(|component| matches!(component, Component::Normal(_)));
        let path = folder.join(relative);
        if stays_inside && fits(&path) {
            return Some(path);
        }
    }
    WalkDir::new(folder)
        .max_depth(SEARCH_DEPTH)
        .follow_links(false)
        .into_iter()
        .filter_map(Result::ok)
        .map(|entry| entry.into_path())
        .find(|path| fits(path))
}

/// Copies a finished download into the work folder `into`, under its own
/// name, leaving the original for the other program to go on sharing.
pub async fn copy_into(file: &Path, into: &Path) -> io::Result<PathBuf> {
    let name = file
        .file_name()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "no file name"))?;
    let destination = into.join(name);
    tokio::fs::copy(file, &destination).await?;
    Ok(destination)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn audio_is_told_by_its_extension() {
        assert_eq!(audio_kind("FLAC"), Some(("flac", true)));
        assert_eq!(audio_kind("mp3"), Some(("mp3", false)));
        assert_eq!(audio_kind("jpg"), None);
        assert_eq!(audio_kind("cue"), None);
        let quality = quality_of("01 Song.flac", Some(0), Some(96_000), Some(24)).unwrap();
        assert!(quality.lossless);
        assert_eq!(quality.bitrate_kbps, None);
        assert_eq!(quality.bit_depth, Some(24));
    }

    #[test]
    fn both_kinds_of_slash_separate_folders() {
        assert_eq!(last_part(r"@@abc\Music\Album\01 Song.flac"), "01 Song.flac");
        assert_eq!(last_part("Music/Album/02 Song.mp3"), "02 Song.mp3");
    }

    #[test]
    fn a_finished_file_is_found_where_expected_or_nearby() {
        let folder = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(folder.path().join("Album")).unwrap();
        std::fs::write(folder.path().join("Album/01 Song.flac"), b"12345").unwrap();
        std::fs::create_dir_all(folder.path().join("elsewhere/deeper")).unwrap();
        std::fs::write(folder.path().join("elsewhere/deeper/02 Song.flac"), b"123").unwrap();

        let expected = [PathBuf::from("Album/01 Song.flac")];
        assert_eq!(
            find_finished(folder.path(), &expected, "01 Song.flac", Some(5)),
            Some(folder.path().join("Album/01 Song.flac"))
        );
        // Not where it was expected, but there all the same.
        assert!(find_finished(folder.path(), &[], "02 Song.flac", Some(3)).is_some());
        // The wrong size is not the file.
        assert_eq!(
            find_finished(folder.path(), &expected, "01 Song.flac", Some(9)),
            None
        );
    }

    #[test]
    fn nothing_outside_the_folder_is_taken() {
        let outer = tempfile::tempdir().unwrap();
        let folder = outer.path().join("downloads");
        std::fs::create_dir_all(&folder).unwrap();
        std::fs::write(outer.path().join("secret.flac"), b"x").unwrap();

        let escape = [PathBuf::from("../secret.flac")];
        assert_eq!(find_finished(&folder, &escape, "secret.flac", None), None);
        assert_eq!(find_finished(&folder, &[], "../secret.flac", None), None);
    }
}
