//! The operating system's media controls, where the app drives them from
//! Rust. That is Windows only: Android, macOS and Linux go through the
//! audio_service plugin on the Dart side.

use flutter_rust_bridge::frb;

use crate::frb_generated::StreamSink;

/// A command from the operating system, such as a media key press.
pub enum MediaControl {
    Play,
    Pause,
    Next,
    Previous,
    Stop,
    Seek,
}

pub struct MediaControlEvent {
    pub control: MediaControl,
    /// Where to seek to. Only set for [`MediaControl::Seek`].
    pub position_ms: Option<i64>,
}

/// What the operating system should show as playing.
pub struct NowPlaying {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub playing: bool,
    pub has_next: bool,
    pub position_ms: i64,
    /// `None` while the length of the track is not known yet.
    pub duration_ms: Option<i64>,
    /// A picture file to show beside it, such as the album's cover.
    pub artwork_path: Option<String>,
}

/// Whether this platform's media controls are driven through this module.
#[frb(sync)]
pub fn media_controls_available() -> bool {
    cfg!(windows)
}

/// Registers with the operating system and streams the commands it sends.
/// Where [`media_controls_available`] is false, the stream stays silent.
pub fn media_controls_events(sink: StreamSink<MediaControlEvent>) -> anyhow::Result<()> {
    #[cfg(windows)]
    {
        // The sink is shared by handlers that Windows may call concurrently.
        let sink = std::sync::Mutex::new(sink);
        crate::windows_media::listen(move |event| {
            if let Ok(sink) = sink.lock() {
                // An error only means Dart stopped listening.
                let _ = sink.add(event);
            }
        })?;
    }
    #[cfg(not(windows))]
    drop(sink);
    Ok(())
}

/// Shows `now_playing` in the system's media controls, or withdraws them
/// when it is `None`.
pub fn media_controls_update(now_playing: Option<NowPlaying>) -> anyhow::Result<()> {
    #[cfg(windows)]
    crate::windows_media::update(now_playing.as_ref())?;
    #[cfg(not(windows))]
    drop(now_playing);
    Ok(())
}
