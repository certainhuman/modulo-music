use anyhow::Context;
use flutter_rust_bridge::frb;

/// Track metadata as seen from Dart.
///
/// Mirrors `modulo_core::tags::TrackTags`, with the duration flattened to
/// milliseconds so it maps onto a plain Dart `int`.
pub struct TrackTags {
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub track_number: Option<u32>,
    pub duration_ms: i64,
}

/// Version of the shared core the app was built against.
#[frb(sync)]
pub fn core_version() -> String {
    modulo_core::version().to_owned()
}

/// Reads the tags and duration of the audio file at `path`.
pub fn read_track_tags(path: String) -> anyhow::Result<TrackTags> {
    let tags = modulo_core::tags::read_tags(&path)?;
    let duration_ms = i64::try_from(tags.duration.as_millis())
        .with_context(|| format!("duration of {path} does not fit in 64 bits"))?;
    Ok(TrackTags {
        title: tags.title,
        artist: tags.artist,
        album: tags.album,
        track_number: tags.track_number,
        duration_ms,
    })
}

#[frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}
