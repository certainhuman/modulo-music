//! Server configuration, read from `MODULO_*` environment variables.

use std::net::SocketAddr;
use std::path::PathBuf;

use crate::proxy::TrustedProxies;

/// Loopback only, so a fresh install is never exposed to the network by
/// accident.
const DEFAULT_BIND: &str = "127.0.0.1:4650";
const DEFAULT_DATA_DIR: &str = "data";
const DEFAULT_MUSICBRAINZ_URL: &str = "https://musicbrainz.org";
const DEFAULT_FFMPEG: &str = "ffmpeg";
const DEFAULT_LISTENBRAINZ_URL: &str = crate::listenbrainz::DEFAULT_URL;
const DEFAULT_LISTENBRAINZ_API_URL: &str = crate::listenbrainz::DEFAULT_API_URL;
pub(crate) const DEFAULT_LRCLIB_URL: &str = "https://lrclib.net/";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Config {
    /// `MODULO_BIND`: address the HTTP server listens on.
    pub bind: SocketAddr,
    /// `MODULO_DATA_DIR`: where the database lives.
    pub data_dir: PathBuf,
    /// Required for a running server. Tests of isolated components may omit it.
    pub music_dir: Option<PathBuf>,
    /// `MODULO_MUSICBRAINZ_URL`: MusicBrainz or a mirror of it.
    pub musicbrainz_url: String,
    /// `MODULO_CONTACT`: a URL or email address sent to MusicBrainz and
    /// the other services the server asks, in the User-Agent, as their
    /// guidelines ask of every client. One set on the Administration page
    /// is sent instead.
    pub contact: Option<String>,
    /// `MODULO_YTDLP`: the yt-dlp program, as a path or as a name to find on
    /// `PATH`. Audio is fetched from YouTube Music only when it is set.
    pub ytdlp: Option<PathBuf>,
    /// `MODULO_FFMPEG`: the ffmpeg program, as a path or as a name to find on
    /// `PATH`. Used to decode audio for loudness measurement when the server
    /// cannot decode it by itself, as for Opus. Defaults to `ffmpeg`.
    pub ffmpeg: PathBuf,
    /// `MODULO_TRUSTED_PROXIES`: reverse proxies, as addresses or CIDR
    /// ranges separated by commas, whose `X-Forwarded-For` header says who
    /// a request comes from. Empty unless set.
    pub trusted_proxies: TrustedProxies,
    /// `MODULO_LISTENBRAINZ_URL`: where artists like a given one are asked
    /// for. `off` asks nobody.
    pub listenbrainz_url: Option<String>,
    /// `MODULO_LISTENBRAINZ_API_URL`: where radio is asked for: songs by an
    /// artist and by artists like them. `off` asks nobody, and radio draws
    /// on the library alone. Off too when `MODULO_LISTENBRAINZ_URL` is off
    /// and this is not set.
    pub listenbrainz_api_url: Option<String>,
    /// `MODULO_YOUTUBE_DIRECT`: whether YouTube Music is asked directly
    /// before yt-dlp, which is much quicker. `off` asks only yt-dlp.
    pub youtube_direct: bool,
    /// `MODULO_LRCLIB_URL`: where lyrics are looked up. `off` looks up
    /// none; lyrics in the music folder are found all the same.
    pub lrclib_url: Option<String>,
    /// `MODULO_WEB_DIR`: the web app, as built by `flutter build web`, to
    /// serve at `/`. Not served unless set.
    pub web_dir: Option<PathBuf>,
    /// `MODULO_PUBLIC_URL`: the address the world reaches the server at,
    /// such as `https://music.example.org`, which share links are made
    /// with. One set on the Administration page is used instead. Where
    /// neither is set, a link is made with the address it was asked at.
    pub public_url: Option<String>,
}

#[derive(Debug, thiserror::Error)]
#[error("{name} is not valid ({value:?}): {reason}")]
pub struct ConfigError {
    name: &'static str,
    value: String,
    reason: String,
}

impl Config {
    pub fn from_env() -> Result<Self, ConfigError> {
        Self::from_lookup(|name| std::env::var(name).ok())
    }

    fn from_lookup(lookup: impl Fn(&str) -> Option<String>) -> Result<Self, ConfigError> {
        let get = |name: &str| {
            lookup(name)
                .map(|value| value.trim().to_owned())
                .filter(|value| !value.is_empty())
        };

        let bind = get("MODULO_BIND").unwrap_or_else(|| DEFAULT_BIND.to_owned());
        let bind = bind
            .parse()
            .map_err(|error: std::net::AddrParseError| ConfigError {
                name: "MODULO_BIND",
                value: bind.clone(),
                reason: error.to_string(),
            })?;

        let trusted_proxies = match get("MODULO_TRUSTED_PROXIES") {
            Some(text) => TrustedProxies::parse(&text).map_err(|reason| ConfigError {
                name: "MODULO_TRUSTED_PROXIES",
                value: text.clone(),
                reason,
            })?,
            None => TrustedProxies::default(),
        };

        let youtube_direct = match get("MODULO_YOUTUBE_DIRECT") {
            None => true,
            Some(on) if on.eq_ignore_ascii_case("on") => true,
            Some(off) if off.eq_ignore_ascii_case("off") => false,
            Some(other) => {
                return Err(ConfigError {
                    name: "MODULO_YOUTUBE_DIRECT",
                    value: other,
                    reason: "it is on or off".to_owned(),
                });
            }
        };

        let music_dir = get("MODULO_MUSIC_DIR").ok_or_else(|| ConfigError {
            name: "MODULO_MUSIC_DIR",
            value: String::new(),
            reason: "set it to a readable, writable music folder".to_owned(),
        })?;
        // Do not silently start writing into an existing scan-only library.
        if let Some(value) = get("MODULO_SAVE_TO_MUSIC_DIR")
            && !value.eq_ignore_ascii_case("on")
        {
            return Err(ConfigError {
                name: "MODULO_SAVE_TO_MUSIC_DIR",
                value,
                reason: "a writable music folder is required. Set MODULO_MUSIC_DIR to a writable folder and remove this setting".to_owned(),
            });
        }

        let listenbrainz_url = match get("MODULO_LISTENBRAINZ_URL") {
            Some(off) if off.eq_ignore_ascii_case("off") => None,
            Some(url) => Some(url),
            None => Some(DEFAULT_LISTENBRAINZ_URL.to_owned()),
        };

        let listenbrainz_api_url = match get("MODULO_LISTENBRAINZ_API_URL") {
            Some(off) if off.eq_ignore_ascii_case("off") => None,
            Some(url) => Some(url),
            // Whoever turned ListenBrainz off meant all of it.
            None if listenbrainz_url.is_none() => None,
            None => Some(DEFAULT_LISTENBRAINZ_API_URL.to_owned()),
        };

        let contact = match get("MODULO_CONTACT") {
            Some(text) => crate::contact::tidy(&text).map_err(|why| ConfigError {
                name: "MODULO_CONTACT",
                value: text.clone(),
                reason: format!("it {why}"),
            })?,
            None => None,
        };

        let public_url = match get("MODULO_PUBLIC_URL") {
            Some(text) => crate::share::address::tidy(&text).map_err(|why| ConfigError {
                name: "MODULO_PUBLIC_URL",
                value: text.clone(),
                reason: format!("it {why}"),
            })?,
            None => None,
        };

        let lrclib_url = match get("MODULO_LRCLIB_URL") {
            Some(off) if off.eq_ignore_ascii_case("off") => None,
            Some(url) => Some(url),
            None => Some(DEFAULT_LRCLIB_URL.to_owned()),
        };

        Ok(Self {
            bind,
            trusted_proxies,
            listenbrainz_url,
            listenbrainz_api_url,
            lrclib_url,
            youtube_direct,
            data_dir: get("MODULO_DATA_DIR")
                .unwrap_or_else(|| DEFAULT_DATA_DIR.to_owned())
                .into(),
            music_dir: Some(music_dir.into()),
            web_dir: get("MODULO_WEB_DIR").map(PathBuf::from),
            public_url,
            musicbrainz_url: get("MODULO_MUSICBRAINZ_URL")
                .unwrap_or_else(|| DEFAULT_MUSICBRAINZ_URL.to_owned()),
            contact,
            ytdlp: get("MODULO_YTDLP").map(PathBuf::from),
            ffmpeg: get("MODULO_FFMPEG")
                .unwrap_or_else(|| DEFAULT_FFMPEG.to_owned())
                .into(),
        })
    }

    /// Check actual access as the server user before opening the database.
    pub fn check_music_dir(&self) -> Result<(), ConfigError> {
        let folder = self.music_dir.as_ref().ok_or_else(|| ConfigError {
            name: "MODULO_MUSIC_DIR",
            value: String::new(),
            reason: "a music folder is required".to_owned(),
        })?;
        let invalid = |error: std::io::Error| ConfigError {
            name: "MODULO_MUSIC_DIR",
            value: folder.display().to_string(),
            reason: format!("the server needs read and write access to this folder ({error})"),
        };
        std::fs::read_dir(folder).map_err(invalid)?;
        tempfile::Builder::new()
            .prefix(".modulo-write-test-")
            .tempfile_in(folder)
            .and_then(|file| file.close())
            .map_err(invalid)
    }

    pub fn database_path(&self) -> PathBuf {
        self.data_dir.join("modulo.db")
    }

    /// Where audio the server fetches for itself is kept.
    pub fn audio_dir(&self) -> PathBuf {
        self.data_dir.join("audio")
    }

    /// Where pictures of albums and artists are kept.
    pub fn art_dir(&self) -> PathBuf {
        self.data_dir.join("art")
    }

    /// Where songs being streamed are kept while they are.
    pub fn streaming_dir(&self) -> PathBuf {
        self.data_dir.join("streaming")
    }

    /// Where songs converted to lower bitrates are kept while they are
    /// played.
    pub fn transcode_dir(&self) -> PathBuf {
        self.data_dir.join("transcodes")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config(vars: &[(&str, &str)]) -> Result<Config, ConfigError> {
        Config::from_lookup(|name| {
            vars.iter()
                .find(|(key, _)| *key == name)
                .map(|(_, value)| (*value).to_owned())
                .or_else(|| (name == "MODULO_MUSIC_DIR").then(|| "music".to_owned()))
        })
    }

    #[test]
    fn defaults_are_loopback_and_public_musicbrainz() {
        let config = config(&[]).unwrap();
        assert_eq!(config.bind, "127.0.0.1:4650".parse().unwrap());
        assert_eq!(
            config.database_path(),
            PathBuf::from("data").join("modulo.db")
        );
        assert_eq!(config.musicbrainz_url, "https://musicbrainz.org");
        assert_eq!(config.contact, None);
        assert_eq!(config.music_dir, Some(PathBuf::from("music")));
        assert_eq!(config.web_dir, None);
        assert_eq!(config.ytdlp, None);
        assert_eq!(config.ffmpeg, PathBuf::from("ffmpeg"));
        assert!(config.trusted_proxies.is_empty());
        assert_eq!(
            config.listenbrainz_url.as_deref(),
            Some("https://labs.api.listenbrainz.org")
        );
        assert_eq!(
            config.listenbrainz_api_url.as_deref(),
            Some("https://api.listenbrainz.org")
        );
        assert_eq!(config.audio_dir(), PathBuf::from("data").join("audio"));
        assert_eq!(config.lrclib_url.as_deref(), Some("https://lrclib.net/"));
    }

    #[test]
    fn radio_asks_listenbrainz_unless_it_is_turned_off() {
        let mirror = config(&[("MODULO_LISTENBRAINZ_API_URL", "http://lb.lan")]).unwrap();
        assert_eq!(
            mirror.listenbrainz_api_url.as_deref(),
            Some("http://lb.lan")
        );
        let off = config(&[("MODULO_LISTENBRAINZ_API_URL", "off")]).unwrap();
        assert_eq!(off.listenbrainz_api_url, None);
        assert!(off.listenbrainz_url.is_some());
        // Turning ListenBrainz off turns radio's use of it off too...
        let all_off = config(&[("MODULO_LISTENBRAINZ_URL", "Off")]).unwrap();
        assert_eq!(all_off.listenbrainz_api_url, None);
        // ...unless radio's is set by itself.
        let radio_only = config(&[
            ("MODULO_LISTENBRAINZ_URL", "off"),
            (
                "MODULO_LISTENBRAINZ_API_URL",
                "https://api.listenbrainz.org",
            ),
        ])
        .unwrap();
        assert_eq!(radio_only.listenbrainz_url, None);
        assert!(radio_only.listenbrainz_api_url.is_some());
    }

    #[test]
    fn lyrics_can_be_looked_up_elsewhere_or_not_at_all() {
        let mirror = config(&[("MODULO_LRCLIB_URL", "http://lrclib.lan/")]).unwrap();
        assert_eq!(mirror.lrclib_url.as_deref(), Some("http://lrclib.lan/"));
        let off = config(&[("MODULO_LRCLIB_URL", "OFF")]).unwrap();
        assert_eq!(off.lrclib_url, None);
    }

    #[test]
    fn yt_dlp_can_be_named_or_given_as_a_path() {
        let named = config(&[("MODULO_YTDLP", "yt-dlp")]).unwrap();
        assert_eq!(named.ytdlp, Some(PathBuf::from("yt-dlp")));
        let path = config(&[("MODULO_YTDLP", "/opt/yt-dlp/yt-dlp")]).unwrap();
        assert_eq!(path.ytdlp, Some(PathBuf::from("/opt/yt-dlp/yt-dlp")));
    }

    #[test]
    fn a_music_folder_can_be_set() {
        let config = config(&[("MODULO_MUSIC_DIR", "/srv/music")]).unwrap();
        assert_eq!(config.music_dir, Some(PathBuf::from("/srv/music")));
    }

    #[test]
    fn a_music_folder_is_required_even_for_legacy_configurations() {
        let missing = Config::from_lookup(|_| None).unwrap_err();
        assert_eq!(missing.name, "MODULO_MUSIC_DIR");
        assert!(config(&[("MODULO_MUSIC_DIR", "  ")]).is_err());
        assert!(config(&[("MODULO_SAVE_TO_MUSIC_DIR", "off")]).is_err());
        assert!(config(&[("MODULO_SAVE_TO_MUSIC_DIR", "ON")]).is_ok());
    }

    #[test]
    fn the_music_folder_must_exist_and_pass_an_access_check() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().to_str().unwrap();
        let config = config(&[("MODULO_MUSIC_DIR", path)]).unwrap();
        config.check_music_dir().unwrap();
        assert_eq!(std::fs::read_dir(path).unwrap().count(), 0);
        folder.close().unwrap();
        assert!(config.check_music_dir().is_err());
    }

    #[test]
    fn the_web_app_is_served_from_a_folder_when_one_is_set() {
        let set = config(&[("MODULO_WEB_DIR", "/usr/share/modulo/web")]).unwrap();
        assert_eq!(set.web_dir, Some(PathBuf::from("/usr/share/modulo/web")));
        let blank = config(&[("MODULO_WEB_DIR", " ")]).unwrap();
        assert_eq!(blank.web_dir, None);
    }

    #[test]
    fn the_public_address_is_an_origin_or_refused() {
        assert_eq!(config(&[]).unwrap().public_url, None);
        let set = config(&[("MODULO_PUBLIC_URL", "https://Music.Example.org/")]).unwrap();
        assert_eq!(set.public_url.as_deref(), Some("https://music.example.org"));
        assert!(config(&[("MODULO_PUBLIC_URL", "music.example.org")]).is_err());
        assert!(config(&[("MODULO_PUBLIC_URL", "https://music.example.org/sub")]).is_err());
    }

    #[test]
    fn youtube_music_is_asked_directly_unless_turned_off() {
        assert!(config(&[]).unwrap().youtube_direct);
        assert!(
            config(&[("MODULO_YOUTUBE_DIRECT", "on")])
                .unwrap()
                .youtube_direct
        );
        assert!(
            !config(&[("MODULO_YOUTUBE_DIRECT", "OFF")])
                .unwrap()
                .youtube_direct
        );
        let error = config(&[("MODULO_YOUTUBE_DIRECT", "maybe")]).unwrap_err();
        assert_eq!(
            error.to_string(),
            "MODULO_YOUTUBE_DIRECT is not valid (\"maybe\"): it is on or off"
        );
    }

    #[test]
    fn blank_values_fall_back_to_defaults() {
        let config = config(&[("MODULO_BIND", "  "), ("MODULO_CONTACT", "")]).unwrap();
        assert_eq!(config.bind, "127.0.0.1:4650".parse().unwrap());
        assert_eq!(config.contact, None);
    }

    #[test]
    fn trusted_proxies_are_a_list_of_ranges() {
        let trusting = config(&[("MODULO_TRUSTED_PROXIES", "127.0.0.1, 10.0.0.0/8")]).unwrap();
        assert!(
            trusting
                .trusted_proxies
                .contains("10.9.8.7".parse().unwrap())
        );
        let error = config(&[("MODULO_TRUSTED_PROXIES", "10.0.0.0/99")])
            .unwrap_err()
            .to_string();
        assert!(
            error.starts_with("MODULO_TRUSTED_PROXIES is not valid"),
            "{error}"
        );
    }

    #[test]
    fn invalid_bind_names_the_variable() {
        let error = config(&[("MODULO_BIND", "nonsense")]).unwrap_err();
        assert!(error.to_string().starts_with("MODULO_BIND is not valid"));
    }

    #[test]
    fn the_contact_is_checked_as_administration_checks_it() {
        assert_eq!(
            config(&[("MODULO_CONTACT", " https://example.org/modulo ")])
                .unwrap()
                .contact
                .as_deref(),
            Some("https://example.org/modulo")
        );
        let error = config(&[("MODULO_CONTACT", "ops@example.org\u{7}")]).unwrap_err();
        assert_eq!(
            error.to_string(),
            "MODULO_CONTACT is not valid (\"ops@example.org\\u{7}\"): \
             it cannot hold control characters"
        );
    }
}
