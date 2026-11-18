//! The server's own audio folder: files it fetched for itself, as opposed to
//! the music folder it is pointed at and never writes to.

use std::io;
use std::path::{Component, Path, PathBuf};

use uuid::Uuid;

use crate::local::LocalLibrary;

/// Where work in progress is kept, inside the audio folder so that a finished
/// file can be moved into place without copying it across drives.
const INCOMING: &str = ".incoming";

/// The path a stored reference points at under `root`, or `None` if the
/// reference would lead outside it.
///
/// References are relative paths with forward slashes, such as
/// `Artist/Album/01 Song.flac`. They come from the database, and a database
/// is not a thing to trust with the whole disk.
pub fn path_under(root: &Path, reference: &str) -> Option<PathBuf> {
    let relative = Path::new(reference);
    let stays_inside = relative
        .components()
        .all(|component| matches!(component, Component::Normal(_)));
    (stays_inside && !reference.is_empty()).then(|| root.join(relative))
}

/// The file of a rendition: in the music folder for the `local` provider,
/// in the server's own audio folder for every other. `None` if the reference
/// would lead outside its folder, or the music folder is not configured.
pub fn rendition_file(
    local: Option<&LocalLibrary>,
    audio: &AudioStore,
    provider: &str,
    provider_ref: &str,
) -> Option<PathBuf> {
    if provider == crate::local::PROVIDER {
        local.and_then(|library| library.path_of(provider_ref))
    } else {
        audio.path_of(provider_ref)
    }
}

/// The file's extension in lower case, if it is a short run of letters and
/// digits: one to give the file under a name of the server's choosing.
pub fn usable_extension(file: &Path) -> Option<String> {
    file.extension()
        .and_then(|extension| extension.to_str())
        .filter(|extension| {
            !extension.is_empty()
                && extension.len() <= 8
                && extension.chars().all(|c| c.is_ascii_alphanumeric())
        })
        .map(str::to_ascii_lowercase)
}

pub struct AudioStore {
    root: PathBuf,
}

impl AudioStore {
    pub fn new(root: PathBuf) -> Self {
        Self { root }
    }

    /// The file a reference returned by [`Self::adopt`] points at.
    pub fn path_of(&self, reference: &str) -> Option<PathBuf> {
        path_under(&self.root, reference)
    }

    /// Makes an empty folder to fetch a file into, named after `job`. Remove
    /// it with [`Self::discard_work_folder`] when the job is over.
    pub async fn work_folder(&self, job: Uuid) -> io::Result<PathBuf> {
        let folder = self.root.join(INCOMING).join(job.to_string());
        // Left over from a fetch that was cut short.
        match tokio::fs::remove_dir_all(&folder).await {
            Err(error) if error.kind() != io::ErrorKind::NotFound => return Err(error),
            _ => {}
        }
        tokio::fs::create_dir_all(&folder).await?;
        Ok(folder)
    }

    pub async fn discard_work_folder(&self, job: Uuid) {
        let folder = self.root.join(INCOMING).join(job.to_string());
        if let Err(error) = tokio::fs::remove_dir_all(&folder).await
            && error.kind() != io::ErrorKind::NotFound
        {
            tracing::warn!(folder = %folder.display(), %error, "could not clear a work folder");
        }
    }

    /// Moves a finished file into the store, in the folder of the provider it
    /// came from, and returns the reference to record for it.
    ///
    /// The file gets a new name. Names from outside are not to be trusted to
    /// be unique or even valid: YouTube's IDs differ only by case, which
    /// Windows and macOS do not tell apart.
    pub async fn adopt(&self, file: &Path, provider: &str) -> io::Result<String> {
        let extension = usable_extension(file).ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::InvalidInput,
                "the file has no usable extension",
            )
        })?;
        let reference = format!("{provider}/{}.{extension}", Uuid::now_v7());
        let destination = path_under(&self.root, &reference).ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::InvalidInput,
                "the provider's name is not a folder name",
            )
        })?;
        if let Some(folder) = destination.parent() {
            tokio::fs::create_dir_all(folder).await?;
        }
        tokio::fs::rename(file, &destination).await?;
        Ok(reference)
    }
}

impl AudioStore {
    /// Deletes a stored file, as when what it held is no longer wanted.
    pub async fn remove(&self, reference: &str) {
        let Some(path) = self.path_of(reference) else {
            return;
        };
        if let Err(error) = tokio::fs::remove_file(&path).await
            && error.kind() != io::ErrorKind::NotFound
        {
            tracing::warn!(file = %path.display(), %error, "could not delete a stored file");
        }
    }

    /// Deletes every stored file that is not among `kept`, leaving work in
    /// progress alone. Returns how many were deleted.
    ///
    /// Fetched audio whose track left the catalog loses its rendition along
    /// with the track, but not its file; this is what clears those away.
    pub async fn sweep(&self, kept: &std::collections::HashSet<String>) -> usize {
        let root = self.root.clone();
        let kept = kept.clone();
        tokio::task::spawn_blocking(move || {
            let mut deleted = 0;
            for entry in walkdir::WalkDir::new(&root)
                .min_depth(2)
                .max_depth(2)
                .into_iter()
                .filter_map(Result::ok)
                .filter(|entry| entry.file_type().is_file())
            {
                let Ok(relative) = entry.path().strip_prefix(&root) else {
                    continue;
                };
                let reference = relative
                    .components()
                    .map(|component| component.as_os_str().to_string_lossy())
                    .collect::<Vec<_>>()
                    .join("/");
                if reference.starts_with(INCOMING) || kept.contains(&reference) {
                    continue;
                }
                match std::fs::remove_file(entry.path()) {
                    Ok(()) => deleted += 1,
                    Err(error) => tracing::warn!(
                        file = %entry.path().display(), %error, "could not delete a stray file"
                    ),
                }
            }
            deleted
        })
        .await
        .unwrap_or(0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn references_cannot_point_outside_their_folder() {
        let root = Path::new("music");

        assert_eq!(
            path_under(root, "Artist/Album/01 Song.flac"),
            Some(root.join("Artist/Album/01 Song.flac"))
        );
        assert_eq!(path_under(root, "../secrets.txt"), None);
        assert_eq!(path_under(root, "Artist/../../secrets.txt"), None);
        assert_eq!(path_under(root, "/etc/passwd"), None);
        assert_eq!(path_under(root, ""), None);
    }

    #[tokio::test]
    async fn a_fetched_file_is_moved_in_under_a_new_name() {
        let folder = tempfile::tempdir().unwrap();
        let store = AudioStore::new(folder.path().join("audio"));
        let job = Uuid::now_v7();
        let work = store.work_folder(job).await.unwrap();
        let fetched = work.join("AbCdEfGhIjK.OPUS");
        tokio::fs::write(&fetched, b"sound").await.unwrap();

        let reference = store.adopt(&fetched, "youtube").await.unwrap();

        assert!(reference.starts_with("youtube/"), "{reference}");
        assert!(reference.ends_with(".opus"), "{reference}");
        assert!(!reference.contains("AbCdEfGhIjK"), "{reference}");
        let stored = store.path_of(&reference).unwrap();
        assert_eq!(tokio::fs::read(&stored).await.unwrap(), b"sound");
        assert!(!fetched.exists());

        store.discard_work_folder(job).await;
        assert!(!work.exists());
        // Discarding what is already gone is not an error.
        store.discard_work_folder(job).await;
    }

    #[tokio::test]
    async fn a_work_folder_starts_empty_even_after_an_interrupted_fetch() {
        let folder = tempfile::tempdir().unwrap();
        let store = AudioStore::new(folder.path().to_owned());
        let job = Uuid::now_v7();
        let work = store.work_folder(job).await.unwrap();
        tokio::fs::write(work.join("half.part"), b"...")
            .await
            .unwrap();

        let again = store.work_folder(job).await.unwrap();

        assert_eq!(again, work);
        assert_eq!(std::fs::read_dir(&again).unwrap().count(), 0);
    }

    #[tokio::test]
    async fn files_nothing_refers_to_are_swept_away() {
        let folder = tempfile::tempdir().unwrap();
        let store = AudioStore::new(folder.path().to_owned());
        for name in [
            "youtube/kept.opus",
            "youtube/stray.opus",
            "soulseek/stray.flac",
        ] {
            let path = folder.path().join(name);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, b"x").unwrap();
        }
        let work = store.work_folder(Uuid::now_v7()).await.unwrap();
        std::fs::write(work.join("half.part"), b"x").unwrap();

        let kept = ["youtube/kept.opus".to_owned()].into_iter().collect();
        assert_eq!(store.sweep(&kept).await, 2);

        assert!(folder.path().join("youtube/kept.opus").exists());
        assert!(!folder.path().join("youtube/stray.opus").exists());
        assert!(!folder.path().join("soulseek/stray.flac").exists());
        // Work in progress is left alone.
        assert!(work.join("half.part").exists());
    }

    #[tokio::test]
    async fn a_file_without_a_plain_extension_is_refused() {
        let folder = tempfile::tempdir().unwrap();
        let store = AudioStore::new(folder.path().to_owned());
        for name in ["noextension", "odd.ex t", "long.extensionname"] {
            let file = folder.path().join(name);
            tokio::fs::write(&file, b"x").await.unwrap();
            assert!(store.adopt(&file, "youtube").await.is_err(), "{name}");
        }
    }
}
