//! A shared song downloaded as a smaller file than its own: MP3 at 320 kbps
//! or Opus at 192, converted as it is sent, named and tagged with its title,
//! artist and album, and an MP3 with its cover too (ffmpeg puts no picture
//! in the Ogg file Opus comes in). Each is offered only if the server's
//! ffmpeg can make it: MP3 needs libmp3lame, Opus libopus.

use std::path::Path;
use std::process::Stdio;
use std::sync::Arc;

use axum::body::{Body, Bytes};
use futures_util::{StreamExt, stream};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::process::Command;
use tokio::sync::{OnceCell, Semaphore};

/// A smaller file a shared song may be downloaded as.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Format {
    Mp3,
    Opus,
}

impl Format {
    pub const ALL: [Format; 2] = [Format::Mp3, Format::Opus];

    /// The format `?format=` names.
    pub fn asked(text: &str) -> Option<Self> {
        match text {
            "mp3" => Some(Self::Mp3),
            "opus" => Some(Self::Opus),
            _ => None,
        }
    }

    /// As `?format=` names it.
    pub fn name(self) -> &'static str {
        match self {
            Self::Mp3 => "mp3",
            Self::Opus => "opus",
        }
    }

    /// As a person reads it.
    pub fn label(self) -> &'static str {
        match self {
            Self::Mp3 => "MP3",
            Self::Opus => "Opus",
        }
    }

    pub fn kbps(self) -> u32 {
        match self {
            Self::Mp3 => 320,
            Self::Opus => 192,
        }
    }

    pub fn content_type(self) -> &'static str {
        match self {
            Self::Mp3 => "audio/mpeg",
            Self::Opus => "audio/ogg",
        }
    }

    fn encoder(self) -> &'static str {
        match self {
            Self::Mp3 => "libmp3lame",
            Self::Opus => "libopus",
        }
    }
}

/// What a download is tagged with.
pub struct Tags<'a> {
    pub title: &'a str,
    pub artist: &'a str,
    pub album: Option<&'a str>,
}

/// Songs converted for download at once; more wait their turn.
const AT_ONCE: usize = 2;
/// How much of a conversion is sent at a time.
const CHUNK: usize = 64 * 1024;

/// Converting shared songs for download.
pub struct Downloads {
    /// The encoders ffmpeg has, once asked.
    encoders: OnceCell<Vec<String>>,
    permits: Arc<Semaphore>,
}

impl Default for Downloads {
    fn default() -> Self {
        Self::new()
    }
}

impl Downloads {
    pub fn new() -> Self {
        Self {
            encoders: OnceCell::new(),
            permits: Arc::new(Semaphore::new(AT_ONCE)),
        }
    }

    /// The formats `ffmpeg` can make, asking it the first time.
    pub async fn formats(&self, ffmpeg: &Path) -> Vec<Format> {
        let encoders = self
            .encoders
            .get_or_init(|| async {
                match Command::new(ffmpeg)
                    .args(["-hide_banner", "-encoders"])
                    .kill_on_drop(true)
                    .output()
                    .await
                {
                    Ok(output) if output.status.success() => {
                        String::from_utf8_lossy(&output.stdout)
                            .lines()
                            .filter_map(|line| line.split_whitespace().nth(1).map(str::to_owned))
                            .collect()
                    }
                    _ => Vec::new(),
                }
            })
            .await;
        Format::ALL
            .into_iter()
            .filter(|format| encoders.iter().any(|name| name == format.encoder()))
            .collect()
    }

    /// `source` converted to `format` as it is sent: the body of the answer,
    /// or why it cannot be. `cover`, a JPEG, goes into an MP3. The first
    /// part is read before answering, so a file ffmpeg cannot read is an
    /// error rather than an empty download.
    pub async fn convert(
        &self,
        ffmpeg: &Path,
        format: Format,
        source: &Path,
        tags: &Tags<'_>,
        cover: Option<Arc<Vec<u8>>>,
    ) -> Result<Body, String> {
        let permit = Arc::clone(&self.permits)
            .acquire_owned()
            .await
            .map_err(|error| error.to_string())?;
        let cover = cover.filter(|_| format == Format::Mp3);
        let mut command = Command::new(ffmpeg);
        command
            .args(["-hide_banner", "-loglevel", "error", "-i"])
            .arg(source);
        if cover.is_some() {
            command.args(["-f", "jpeg_pipe", "-i", "pipe:0"]);
        }
        command.args(["-map", "0:a:0"]);
        if cover.is_some() {
            command.args([
                "-map",
                "1:v:0",
                "-c:v",
                "copy",
                "-disposition:v:0",
                "attached_pic",
            ]);
        }
        // Its own tags, whatever they were, give way to the catalog's.
        command.args(["-map_metadata", "-1", "-map_chapters", "-1"]);
        for (key, value) in [
            ("title", Some(tags.title)),
            ("artist", Some(tags.artist)),
            ("album", tags.album),
        ] {
            if let Some(value) = value.filter(|value| !value.is_empty()) {
                command.arg("-metadata").arg(format!("{key}={value}"));
            }
        }
        let kbps = format!("{}k", format.kbps());
        match format {
            Format::Mp3 => command.args([
                "-c:a",
                "libmp3lame",
                "-b:a",
                &kbps,
                "-id3v2_version",
                "3",
                "-f",
                "mp3",
            ]),
            Format::Opus => command.args([
                "-c:a", "libopus", "-b:a", &kbps, "-ar", "48000", "-f", "opus",
            ]),
        };
        command
            .arg("pipe:1")
            .stdin(if cover.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .kill_on_drop(true);
        let mut child = command
            .spawn()
            .map_err(|error| format!("ffmpeg did not run: {error}"))?;
        if let (Some(cover), Some(mut stdin)) = (cover, child.stdin.take()) {
            tokio::spawn(async move {
                let _ = stdin.write_all(&cover).await;
            });
        }
        let mut out = child
            .stdout
            .take()
            .ok_or_else(|| "ffmpeg gave no output".to_owned())?;
        let errors = child.stderr.take();
        let mut first = vec![0; CHUNK];
        let read = out
            .read(&mut first)
            .await
            .map_err(|error| error.to_string())?;
        if read == 0 {
            let mut said = String::new();
            if let Some(mut errors) = errors {
                let _ = errors.read_to_string(&mut said).await;
            }
            let _ = child.wait().await;
            return Err(format!("ffmpeg failed: {}", said.trim()));
        }
        first.truncate(read);
        // What it says meanwhile is read and let go, so it never waits on it.
        if let Some(mut errors) = errors {
            tokio::spawn(async move {
                let mut said = Vec::new();
                let _ = errors.read_to_end(&mut said).await;
            });
        }
        // The rest as ffmpeg makes it. A download given up on drops ffmpeg,
        // which ends it, and lets the next conversion begin.
        let rest = stream::unfold(Some((out, child, permit)), |held| async move {
            let (mut out, child, permit) = held?;
            let mut part = vec![0; CHUNK];
            match out.read(&mut part).await {
                Ok(0) => None,
                Ok(read) => {
                    part.truncate(read);
                    Some((Ok(Bytes::from(part)), Some((out, child, permit))))
                }
                Err(error) => Some((Err(error), None)),
            }
        });
        let whole =
            stream::once(async move { Ok::<_, std::io::Error>(Bytes::from(first)) }).chain(rest);
        Ok(Body::from_stream(whole))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formats_are_named_as_asked() {
        for format in Format::ALL {
            assert_eq!(Format::asked(format.name()), Some(format));
        }
        assert_eq!(Format::asked("flac"), None);
        assert_eq!(Format::Mp3.content_type(), "audio/mpeg");
        assert_eq!(Format::Opus.content_type(), "audio/ogg");
    }
}
