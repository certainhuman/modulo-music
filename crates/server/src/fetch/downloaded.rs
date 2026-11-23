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
use std::time::{Duration, SystemTime};

use walkdir::WalkDir;

use super::Quality;

/// How deep in the downloads folder a finished file is looked for when it
/// is not where it was expected.
const SEARCH_DEPTH: usize = 6;

/// How many times a finished download is looked for, at the source's own
/// interval, before it counts as missing: two minutes at slskd's 3 s. slskd
/// says a download succeeded before it moves the file out of its incomplete
/// folder, which is a copy when the two are separate mounts (two seconds for
/// a 44 MB file on the NAS); qBittorrent can move or rename a finished file
/// too.
const ARRIVAL_LOOKS: u32 = 40;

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

/// Waits for a download its program calls finished to arrive whole: found
/// as [`find_finished`] finds it, and of the same size and modification time
/// on two looks `every` apart, so that a file still being written is not
/// taken. `None` when it has not after [`ARRIVAL_LOOKS`] looks.
pub async fn arrived(
    folder: PathBuf,
    expected: Vec<PathBuf>,
    name: String,
    size: Option<u64>,
    every: Duration,
) -> Option<PathBuf> {
    let mut last: Option<(PathBuf, u64, Option<SystemTime>)> = None;
    for look in 1..=ARRIVAL_LOOKS {
        let (folder, expected, name) = (folder.clone(), expected.clone(), name.clone());
        let seen = tokio::task::spawn_blocking(move || {
            let path = find_finished(&folder, &expected, &name, size)?;
            let metadata = std::fs::metadata(&path).ok()?;
            Some((path, metadata.len(), metadata.modified().ok()))
        })
        .await
        .ok()
        .flatten();
        if seen.is_some() && seen == last {
            return seen.map(|(path, ..)| path);
        }
        last = seen;
        if look < ARRIVAL_LOOKS {
            tokio::time::sleep(every).await;
        }
    }
    None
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

    /// Writes `bytes` of a file at `path` a little later, as slskd moving a
    /// finished download does: first part of it, then the whole.
    fn arriving(path: PathBuf, bytes: usize) {
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(40));
            std::fs::write(&path, vec![1u8; bytes / 2]).unwrap();
            std::thread::sleep(Duration::from_millis(60));
            std::fs::write(&path, vec![1u8; bytes]).unwrap();
        });
    }

    #[tokio::test]
    async fn a_finished_file_is_waited_for_until_it_is_whole() {
        let folder = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(folder.path().join("Album")).unwrap();
        let path = folder.path().join("Album/01 Song.flac");
        arriving(path.clone(), 4000);

        let found = arrived(
            folder.path().to_owned(),
            vec![PathBuf::from("Album/01 Song.flac")],
            "01 Song.flac".into(),
            Some(4000),
            Duration::from_millis(10),
        )
        .await;

        assert_eq!(found, Some(path.clone()));
        assert_eq!(std::fs::metadata(&path).unwrap().len(), 4000);
    }

    #[tokio::test]
    async fn a_file_that_never_arrives_whole_is_given_up_on() {
        let folder = tempfile::tempdir().unwrap();
        std::fs::write(folder.path().join("01 Song.flac"), b"123").unwrap();

        let found = arrived(
            folder.path().to_owned(),
            vec![],
            "01 Song.flac".into(),
            Some(5),
            Duration::from_millis(1),
        )
        .await;

        assert_eq!(found, None);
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
