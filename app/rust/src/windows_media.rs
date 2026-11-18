//! Windows' System Media Transport Controls: the media flyout, the lock
//! screen and the keyboard's media keys.
//!
//! A desktop app has no window-less way to get transport controls of its own,
//! so this creates a `MediaPlayer` that never plays anything and uses the
//! controls that come with it. The player's own command handling is switched
//! off, which leaves the controls entirely under our direction.

use std::sync::{Arc, Mutex, PoisonError};

use windows::core::{Ref, Result, HSTRING};
use windows::Foundation::{TimeSpan, TypedEventHandler};
use windows::Media::Playback::MediaPlayer;
use windows::Media::{
    MediaPlaybackStatus, MediaPlaybackType, PlaybackPositionChangeRequestedEventArgs,
    SystemMediaTransportControls, SystemMediaTransportControlsButton as Button,
    SystemMediaTransportControlsButtonPressedEventArgs as ButtonPressedEventArgs,
    SystemMediaTransportControlsDisplayUpdater as DisplayUpdater,
    SystemMediaTransportControlsTimelineProperties,
};
use windows::Storage::StorageFile;
use windows::Storage::Streams::RandomAccessStreamReference;
use windows::Win32::System::WinRT::{RoInitialize, RO_INIT_MULTITHREADED};

use crate::api::media_controls::{MediaControl, MediaControlEvent, NowPlaying};

struct Session {
    /// Never used after setup, but the controls belong to it.
    _player: MediaPlayer,
    controls: SystemMediaTransportControls,
    /// The picture shown now, so that it is only read again when it changes.
    artwork: Option<String>,
}

static SESSION: Mutex<Option<Session>> = Mutex::new(None);

/// Windows Runtime objects can only be used on a thread that has joined an
/// apartment. Calls arrive on arbitrary worker threads, so each one joins.
/// Joining again, or after the thread chose otherwise, fails harmlessly.
fn join_apartment() {
    let _ = unsafe { RoInitialize(RO_INIT_MULTITHREADED) };
}

/// Windows measures time in 100-nanosecond ticks.
const TICKS_PER_MILLISECOND: i64 = 10_000;

fn ticks(milliseconds: i64) -> TimeSpan {
    TimeSpan {
        Duration: milliseconds.max(0) * TICKS_PER_MILLISECOND,
    }
}

/// Registers with Windows and calls `on_event` for every command it sends.
/// Calling it again replaces the earlier registration.
pub fn listen(on_event: impl Fn(MediaControlEvent) + Send + Sync + 'static) -> Result<()> {
    join_apartment();

    let player = MediaPlayer::new()?;
    player.CommandManager()?.SetIsEnabled(false)?;
    let controls = player.SystemMediaTransportControls()?;
    controls.SetIsPlayEnabled(true)?;
    controls.SetIsPauseEnabled(true)?;
    controls.SetIsStopEnabled(true)?;
    // "Previous" restarts the current track when there is none before it, so
    // it is always meaningful. "Next" follows the queue; see `update`.
    controls.SetIsPreviousEnabled(true)?;

    let on_event = Arc::new(on_event);
    let on_button = Arc::clone(&on_event);
    let button_pressed = move |_: Ref<_>, args: Ref<ButtonPressedEventArgs>| {
        let control = match args.ok()?.Button()? {
            Button::Play => MediaControl::Play,
            Button::Pause => MediaControl::Pause,
            Button::Next => MediaControl::Next,
            Button::Previous => MediaControl::Previous,
            Button::Stop => MediaControl::Stop,
            _ => return Ok(()),
        };
        on_button(MediaControlEvent {
            control,
            position_ms: None,
        });
        Ok(())
    };
    controls.ButtonPressed(&TypedEventHandler::new(button_pressed))?;

    let seek_requested = move |_: Ref<_>, args: Ref<PlaybackPositionChangeRequestedEventArgs>| {
        let requested = args.ok()?.RequestedPlaybackPosition()?;
        on_event(MediaControlEvent {
            control: MediaControl::Seek,
            position_ms: Some(requested.Duration / TICKS_PER_MILLISECOND),
        });
        Ok(())
    };
    controls.PlaybackPositionChangeRequested(&TypedEventHandler::new(seek_requested))?;

    let mut session = SESSION.lock().unwrap_or_else(PoisonError::into_inner);
    *session = Some(Session {
        _player: player,
        controls,
        artwork: None,
    });
    Ok(())
}

/// Shows the picture at `path` beside what is playing, or none. A picture
/// that cannot be read is left out: what is playing shows all the same.
fn show_artwork(display: &DisplayUpdater, path: Option<&str>) -> Result<()> {
    let reference = path.and_then(|path| {
        let file = StorageFile::GetFileFromPathAsync(&HSTRING::from(path))
            .and_then(|operation| operation.join())
            .ok()?;
        RandomAccessStreamReference::CreateFromFile(&file).ok()
    });
    display.SetThumbnail(reference.as_ref())
}

/// Shows `now_playing` in Windows' media controls, or withdraws them when
/// nothing is playing. Does nothing before [`listen`] has been called.
pub fn update(now_playing: Option<&NowPlaying>) -> Result<()> {
    join_apartment();

    let mut session = SESSION.lock().unwrap_or_else(PoisonError::into_inner);
    let Some(Session {
        controls, artwork, ..
    }) = session.as_mut()
    else {
        return Ok(());
    };
    let display = controls.DisplayUpdater()?;

    let Some(now_playing) = now_playing else {
        controls.SetPlaybackStatus(MediaPlaybackStatus::Closed)?;
        display.ClearAll()?;
        display.Update()?;
        *artwork = None;
        return controls.SetIsEnabled(false);
    };

    controls.SetIsEnabled(true)?;
    controls.SetIsNextEnabled(now_playing.has_next)?;

    display.SetType(MediaPlaybackType::Music)?;
    let music = display.MusicProperties()?;
    music.SetTitle(&HSTRING::from(now_playing.title.as_str()))?;
    music.SetArtist(&HSTRING::from(now_playing.artist.as_str()))?;
    music.SetAlbumTitle(&HSTRING::from(now_playing.album.as_str()))?;
    if *artwork != now_playing.artwork_path {
        show_artwork(&display, now_playing.artwork_path.as_deref())?;
        artwork.clone_from(&now_playing.artwork_path);
    }
    display.Update()?;

    controls.SetPlaybackStatus(if now_playing.playing {
        MediaPlaybackStatus::Playing
    } else {
        MediaPlaybackStatus::Paused
    })?;

    // With an unknown length the timeline is empty, and Windows shows none.
    let length = now_playing.duration_ms.unwrap_or(0);
    let timeline = SystemMediaTransportControlsTimelineProperties::new()?;
    timeline.SetStartTime(ticks(0))?;
    timeline.SetMinSeekTime(ticks(0))?;
    timeline.SetEndTime(ticks(length))?;
    timeline.SetMaxSeekTime(ticks(length))?;
    timeline.SetPosition(ticks(now_playing.position_ms.min(length)))?;
    controls.UpdateTimelineProperties(&timeline)
}
