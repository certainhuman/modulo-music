//! What the tests share: a server made as the real one is, stand-ins for
//! the services it asks, requests to its API, music folders, and waiting
//! for what happens in the background.

mod app;
mod http;
mod music;
mod musicbrainz;
mod wait;

pub use app::{ADMIN_TOKEN, ADMIN_USERNAME, TestApp, account, sign_in, signed_in, state};
pub use http::{call, code, get, post, send, send_raw, send_raw_as_is};
pub use music::{MusicFolder, REFERENCE_AMPLITUDE, Song, audio_fixture};
pub use musicbrainz::{
    ALBUM, ALBUM_EDITION, RECORDING, UNKNOWN, client, fixture, metadata_defaults, mount_album,
    mount_recording, not_found, recorded,
};
pub use wait::{PATIENCE, until};
