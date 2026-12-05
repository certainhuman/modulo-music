//! Torrents as a source of audio: Prowlarr (<https://prowlarr.com>) searches
//! the indexers it is set up with, and qBittorrent downloads.
//!
//! A torrent is usually a whole album, so Prowlarr is asked for the album
//! the track is from. The server adds the chosen torrent to qBittorrent
//! (under the category `modulo`), has it download only the track's file,
//! and copies that out of qBittorrent's downloads folder once complete. The
//! torrent stays in qBittorrent, to seed under qBittorrent's own rules. When
//! another track of the same album is wanted later, the same torrent has
//! that file turned on rather than being added again.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use reqwest::header::LOCATION;
use reqwest::{StatusCode, Url, redirect};
use serde::{Deserialize, Serialize};
use tokio::time::Instant;

use super::downloaded::{arrived, audio_kind, copy_into, last_part};
use super::progress::{Patience, Report, Transfer};
use super::qbittorrent::{QBittorrent, Torrent, TorrentFile, TorrentInfo};
use super::torrent::{info_hash, magnet_hash};
use super::{BoxFuture, Candidate, Lane, Quality, Source, SourceError, Wanted, adds_a_take, words};
use crate::names;

/// The provider key of audio fetched through torrents.
pub const PROVIDER: &str = "torrent";

const REQUEST_TIMEOUT: Duration = Duration::from_secs(60);
/// Newznab's Audio category, which Prowlarr searches with its subcategories.
const AUDIO: &str = "3000";
/// Results looked at for one search.
const MOST_RESULTS: &str = "100";
/// How long a torrent may go with nothing of it arriving, unless the
/// administrator says otherwise.
pub const DEFAULT_TIME_LIMIT: Duration = Duration::from_secs(3 * 60 * 60);
/// How many torrents download at once, unless the administrator says
/// otherwise. They share qBittorrent's VPN with what it seeds.
pub const DEFAULT_DOWNLOADS_AT_ONCE: usize = 2;
/// The most torrents downloaded at once, whatever the administrator says.
pub const MOST_DOWNLOADS_AT_ONCE: usize = 10;
/// How many times qBittorrent is asked for a torrent it was just given
/// before it counts as refused: a minute at the usual 5 s apart.
const LOOKS_FOR_A_NEW_TORRENT: u32 = 12;
/// How long what a search found is used again for the same search. The
/// tracks of an album upgraded together all search for the album.
const SEARCH_KEPT: Duration = Duration::from_secs(10 * 60);

/// How often qBittorrent is asked how things are going.
#[derive(Debug, Clone, Copy)]
pub struct Polling(pub Duration);

impl Default for Polling {
    fn default() -> Self {
        Self(Duration::from_secs(5))
    }
}

pub struct Prowlarr {
    http: reqwest::Client,
    base: Url,
    api_key: String,
    qbittorrent: QBittorrent,
    downloads: PathBuf,
    time_limit: Duration,
    downloads_at_once: usize,
    polling: Polling,
    /// What searches found lately, by what was searched for.
    searched: Mutex<HashMap<String, (Instant, Vec<Found>)>>,
    /// Held while a torrent is added and its file picked, by info hash, so
    /// that two tracks of one torrent do not turn each other's files off.
    setting_up: Mutex<HashMap<String, Arc<tokio::sync::Mutex<()>>>>,
}

/// What a candidate's ID holds: how to get the torrent, and the track to
/// take from it.
#[derive(Debug, Clone, Serialize, Deserialize)]
struct Release {
    download_url: Option<String>,
    magnet_url: Option<String>,
    info_hash: Option<String>,
    track: String,
}

pub struct Settings<'a> {
    pub prowlarr_url: &'a str,
    pub prowlarr_api_key: &'a str,
    pub qbittorrent_url: &'a str,
    pub qbittorrent_username: &'a str,
    pub qbittorrent_password: &'a str,
    pub downloads: PathBuf,
    pub time_limit: Option<Duration>,
}

impl Prowlarr {
    pub fn new(settings: Settings<'_>) -> Result<Self, String> {
        let base = Url::parse(&format!("{}/", settings.prowlarr_url.trim_end_matches('/')))
            .map_err(|_| "The address of Prowlarr is not valid.".to_owned())?;
        let http = reqwest::Client::builder()
            .timeout(REQUEST_TIMEOUT)
            // A download link may lead to a magnet link, which is to be
            // read, not followed.
            .redirect(redirect::Policy::none())
            .build()
            .map_err(|error| error.to_string())?;
        Ok(Self {
            http,
            base,
            api_key: settings.prowlarr_api_key.to_owned(),
            qbittorrent: QBittorrent::new(
                settings.qbittorrent_url,
                settings.qbittorrent_username,
                settings.qbittorrent_password,
            )?,
            downloads: settings.downloads,
            time_limit: settings.time_limit.unwrap_or(DEFAULT_TIME_LIMIT),
            downloads_at_once: DEFAULT_DOWNLOADS_AT_ONCE,
            polling: Polling::default(),
            searched: Mutex::default(),
            setting_up: Mutex::default(),
        })
    }

    pub fn with_polling(mut self, polling: Polling) -> Self {
        self.polling = polling;
        self
    }

    /// How many torrents download at once, as the administrator says.
    pub fn downloading_at_once(mut self, at_once: usize) -> Self {
        self.downloads_at_once = at_once.clamp(1, MOST_DOWNLOADS_AT_ONCE);
        self
    }

    fn prowlarr(&self, path: &str) -> reqwest::RequestBuilder {
        let url = self.base.join(path).unwrap_or_else(|_| self.base.clone());
        self.http.get(url).header("X-Api-Key", &self.api_key)
    }

    /// What a search finds, from the last few minutes' searches if one was
    /// the same.
    async fn search_again(&self, text: &str) -> Result<Vec<Found>, SourceError> {
        let lately = self
            .searched
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(text)
            .filter(|(at, _)| at.elapsed() < SEARCH_KEPT)
            .map(|(_, found)| found.clone());
        if let Some(found) = lately {
            return Ok(found);
        }
        let found = self.search(text).await?;
        let mut searched = self
            .searched
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        searched.retain(|_, (at, _)| at.elapsed() < SEARCH_KEPT);
        searched.insert(text.to_owned(), (Instant::now(), found.clone()));
        Ok(found)
    }

    async fn search(&self, text: &str) -> Result<Vec<Found>, SourceError> {
        let response = self
            .prowlarr("api/v1/search")
            .query(&[
                ("query", text),
                ("type", "search"),
                ("categories", AUDIO),
                ("limit", MOST_RESULTS),
            ])
            .send()
            .await
            .map_err(prowlarr_unreachable)?;
        prowlarr_status(&response)?;
        response.json().await.map_err(|_| {
            SourceError("Prowlarr answered in a way the server did not understand.".into())
        })
    }

    /// The torrent a release stands for: its info hash, and what to give
    /// qBittorrent to add it.
    async fn torrent(&self, release: &Release) -> Result<(String, Torrent), SourceError> {
        if let Some(magnet) = &release.magnet_url
            && let Some(hash) = magnet_hash(magnet)
        {
            return Ok((hash, Torrent::Magnet(magnet.clone())));
        }
        let url = release
            .download_url
            .as_deref()
            .ok_or_else(|| SourceError("The release has no way to download it.".into()))?;
        let response = self
            .http
            .get(url)
            .send()
            .await
            .map_err(prowlarr_unreachable)?;
        if response.status().is_redirection() {
            let magnet = response
                .headers()
                .get(LOCATION)
                .and_then(|value| value.to_str().ok())
                .filter(|location| location.starts_with("magnet:"))
                .ok_or_else(|| SourceError("The release's link leads nowhere useful.".into()))?;
            let hash = magnet_hash(magnet)
                .ok_or_else(|| SourceError("The release's magnet link is not valid.".into()))?;
            return Ok((hash, Torrent::Magnet(magnet.to_owned())));
        }
        prowlarr_status(&response)?;
        let bytes = response
            .bytes()
            .await
            .map_err(prowlarr_unreachable)?
            .to_vec();
        let hash = info_hash(&bytes)
            .ok_or_else(|| SourceError("What the release's link gave is not a torrent.".into()))?;
        Ok((hash, Torrent::File(bytes)))
    }

    fn setting_up(&self, hash: &str) -> Arc<tokio::sync::Mutex<()>> {
        let mut setting_up = self
            .setting_up
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        // Torrents nobody is setting up just now need no lock kept.
        setting_up.retain(|_, held| Arc::strong_count(held) > 1);
        Arc::clone(setting_up.entry(hash.to_owned()).or_default())
    }

    async fn download(
        &self,
        release: &Release,
        into: &Path,
        report: &Report,
    ) -> Result<PathBuf, SourceError> {
        // Given up on once nothing of the torrent has arrived for a while:
        // its other files arriving keep this one waiting its turn.
        let mut patience = Patience::new(self.time_limit);
        report.gives_up_at(patience.gives_up_at());
        report.say(Transfer::Starting);
        let (hash, torrent) = self.torrent(release).await?;
        let qbittorrent = &self.qbittorrent;
        let (index, wanted) = {
            // Tracks of one album often come for the same torrent at once:
            // one adds it and picks its file before the next looks.
            let setting_up = self.setting_up(&hash);
            let _held = setting_up.lock().await;
            let new = qbittorrent.torrent(&hash).await?.is_none();
            if new {
                qbittorrent.add(&torrent).await?;
            }

            // A magnet link has no file list until qBittorrent has fetched it,
            // and a torrent just added may not be there for a moment.
            let mut looks = 0;
            let files = loop {
                looks += 1;
                match qbittorrent.files(&hash).await? {
                    Some(files) if !files.is_empty() => break files,
                    Some(_) => report.say(Transfer::Metadata),
                    None if new && looks < LOOKS_FOR_A_NEW_TORRENT => {}
                    None if new => {
                        return Err(SourceError(
                            "qBittorrent said it would add the torrent, but has not.".into(),
                        ));
                    }
                    None => {
                        return Err(SourceError(
                            "The torrent was removed from qBittorrent.".into(),
                        ));
                    }
                }
                if patience.run_out() {
                    return Err(SourceError(
                        "qBittorrent could not find out what the torrent holds in time.".into(),
                    ));
                }
                tokio::time::sleep(self.polling.0).await;
            };
            let wanted = pick_file(&files, &release.track)
                .ok_or_else(|| {
                    SourceError("The torrent has no file that looks like this track.".into())
                })?
                .clone();
            let index = wanted.index.unwrap_or_default();
            if new {
                // Only this track: the rest of the album stays unfetched until
                // it is wanted too.
                let others: Vec<usize> = files
                    .iter()
                    .filter_map(|file| file.index)
                    .filter(|&other| other != index)
                    .collect();
                qbittorrent.set_priority(&hash, &others, 0).await?;
            }
            if wanted.priority == 0 || new {
                qbittorrent.set_priority(&hash, &[index], 1).await?;
            }
            qbittorrent.start(&hash).await?;
            (index, wanted)
        };

        loop {
            let files = qbittorrent
                .files(&hash)
                .await?
                .ok_or_else(|| SourceError("The torrent was removed from qBittorrent.".into()))?;
            let mut more = false;
            for (place, file) in files.iter().enumerate() {
                let part = file.index.unwrap_or(place).to_string();
                more |= patience.arrived(&part, done_bytes(file));
            }
            if more {
                report.gives_up_at(patience.gives_up_at());
            }
            let file = files
                .iter()
                .find(|file| file.index == Some(index))
                .ok_or_else(|| SourceError("The torrent's file went missing.".into()))?;
            if file.progress >= 1.0 {
                break;
            }
            let info = qbittorrent.torrent(&hash).await?;
            if let Some(info) = &info
                && matches!(info.state.as_str(), "error" | "missingFiles")
            {
                return Err(SourceError(format!(
                    "qBittorrent has a problem with the torrent ({}); it is left there.",
                    info.state
                )));
            }
            say_where(report, info.as_ref(), file);
            if patience.run_out() {
                return Err(SourceError(
                    "Nothing of the torrent arrived for too long; it is left in qBittorrent."
                        .into(),
                ));
            }
            tokio::time::sleep(self.polling.0).await;
        }

        let found = arrived(
            self.downloads.clone(),
            vec![PathBuf::from(&wanted.name)],
            last_part(&wanted.name).to_owned(),
            Some(wanted.size),
            self.polling.0,
        )
        .await
        .ok_or_else(|| {
            SourceError(
                "qBittorrent says the file is complete, but it is not in its downloads folder \
                 as the server sees it."
                    .into(),
            )
        })?;
        copy_into(&found, into).await.map_err(|error| {
            SourceError(format!("The downloaded file could not be copied: {error}."))
        })
    }
}

impl Source for Prowlarr {
    fn key(&self) -> &'static str {
        PROVIDER
    }

    fn name(&self) -> &'static str {
        "Prowlarr"
    }

    fn lane(&self) -> Lane {
        Lane::Upgrade
    }

    fn check(&self) -> BoxFuture<'_, Result<String, SourceError>> {
        Box::pin(async {
            let response = self
                .prowlarr("api/v1/system/status")
                .send()
                .await
                .map_err(prowlarr_unreachable)?;
            prowlarr_status(&response)?;
            let status: Status = response.json().await.unwrap_or_default();
            let qbittorrent = self.qbittorrent.version().await?;
            if !self.downloads.is_dir() {
                return Err(SourceError(format!(
                    "Prowlarr and qBittorrent answer, but qBittorrent's downloads folder is not \
                     at {} as the server sees it.",
                    self.downloads.display()
                )));
            }
            Ok(format!(
                "Prowlarr {} and qBittorrent {qbittorrent} answer.",
                status.version.unwrap_or_default()
            ))
        })
    }

    fn find<'a>(
        &'a self,
        wanted: &'a Wanted,
    ) -> BoxFuture<'a, Result<Vec<Candidate>, SourceError>> {
        Box::pin(async move {
            let what = wanted.album.as_deref().unwrap_or(&wanted.title);
            let found = self
                .search_again(&format!("{} {what}", wanted.artist))
                .await?;
            let mut candidates: Vec<(Rank, Candidate)> = found
                .into_iter()
                .filter(|release| release.protocol.eq_ignore_ascii_case("torrent"))
                .filter(|release| release.seeders.is_none_or(|seeders| seeders > 0))
                .filter(|release| !album_image(&release.title))
                // "Album (Instrumentals) [FLAC]" is not where the song is.
                .filter(|release| !adds_a_take(wanted, &release.title))
                .filter_map(|release| candidate(release, &wanted.title))
                .collect();
            candidates.sort_by(|(a, _), (b, _)| b.cmp(a));
            Ok(candidates
                .into_iter()
                .map(|(_, candidate)| candidate)
                .collect())
        })
    }

    fn fetch<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async move { self.fetch_reporting(candidate, into, &Report::none()).await })
    }

    fn fetch_reporting<'a>(
        &'a self,
        candidate: &'a Candidate,
        into: &'a Path,
        report: &'a Report,
    ) -> BoxFuture<'a, Result<PathBuf, SourceError>> {
        Box::pin(async move {
            let release: Release = serde_json::from_str(&candidate.id)
                .map_err(|_| SourceError("That is not a release from Prowlarr.".into()))?;
            self.download(&release, into, report).await
        })
    }

    /// The torrent: its files download side by side.
    fn batch_key(&self, candidate: &Candidate) -> Option<String> {
        let release: Release = serde_json::from_str(&candidate.id).ok()?;
        release
            .magnet_url
            .as_deref()
            .and_then(magnet_hash)
            .or_else(|| release.info_hash.map(|hash| hash.to_lowercase()))
            .or(release.download_url)
    }

    /// Has qBittorrent stop downloading the track's file. The torrent stays,
    /// with whatever else was wanted of it.
    fn cancel<'a>(&'a self, candidate: &'a Candidate) -> BoxFuture<'a, ()> {
        Box::pin(async move {
            let Ok(release) = serde_json::from_str::<Release>(&candidate.id) else {
                return;
            };
            let hash = match release.magnet_url.as_deref().and_then(magnet_hash) {
                Some(hash) => hash,
                None => match self.torrent(&release).await {
                    Ok((hash, _)) => hash,
                    Err(_) => return,
                },
            };
            let Ok(Some(files)) = self.qbittorrent.files(&hash).await else {
                return;
            };
            if let Some(file) = pick_file(&files, &release.track)
                && file.progress < 1.0
                && let Some(index) = file.index
            {
                let _ = self.qbittorrent.set_priority(&hash, &[index], 0).await;
            }
        })
    }

    fn time_limit(&self) -> Option<Duration> {
        Some(self.time_limit)
    }

    fn downloads_at_once(&self) -> usize {
        self.downloads_at_once
    }
}

/// Tells `report` where qBittorrent says the track's file stands.
/// How much of `file` has arrived.
fn done_bytes(file: &TorrentFile) -> u64 {
    (file.progress.clamp(0.0, 1.0) * file.size as f64) as u64
}

fn say_where(report: &Report, torrent: Option<&TorrentInfo>, file: &TorrentFile) {
    let done_bytes = done_bytes(file);
    report.say(match torrent.map_or("", |torrent| torrent.state.as_str()) {
        "metaDL" | "forcedMetaDL" => Transfer::Metadata,
        "stalledDL" => Transfer::Stalled {
            done_bytes: Some(done_bytes),
            total_bytes: Some(file.size),
        },
        "queuedDL" => Transfer::Queued {
            place: None,
            remote: false,
        },
        "checkingDL" | "checkingResumeData" | "allocating" | "moving" | "pausedDL"
        | "stoppedDL" => Transfer::Starting,
        _ => Transfer::Downloading {
            done_bytes,
            total_bytes: Some(file.size),
            bytes_per_second: torrent
                .map(|torrent| torrent.dlspeed)
                .filter(|speed| *speed > 0),
            peers: torrent.and_then(|torrent| torrent.num_seeds),
        },
    });
}

type Rank = (bool, u32, u32, u32, u32);

/// Whether a release's title says it is the album as one image with a cue
/// sheet, "FLAC (image+.cue)": one file for the whole album, with no track's
/// file to take from it.
fn album_image(title: &str) -> bool {
    let title = title.to_lowercase();
    (title.contains("image") || title.contains("img")) && title.contains("cue")
}

fn candidate(found: Found, track: &str) -> Option<(Rank, Candidate)> {
    let quality = guess_quality(&found.title)?;
    let seeders = found.seeders.unwrap_or(0);
    let rank = (
        quality.lossless,
        quality.bit_depth.unwrap_or(0),
        quality.sample_rate_hz.unwrap_or(0),
        quality.bitrate_kbps.unwrap_or(0),
        seeders,
    );
    let id = serde_json::to_string(&Release {
        download_url: found.download_url,
        magnet_url: found.magnet_url,
        info_hash: found.info_hash,
        track: track.to_owned(),
    })
    .ok()?;
    let indexer = found.indexer.unwrap_or_else(|| "an indexer".to_owned());
    Some((
        rank,
        Candidate {
            id,
            title: found.title,
            // A whole album: its length says nothing about the track's.
            duration_ms: None,
            quality: Some(quality),
            size_bytes: found.size,
            detail: Some(format!("{indexer}, {seeders} seeding")),
        },
    ))
}

/// What a release's title says about its audio, as torrents conventionally
/// name themselves: "Artist - Album (1997) [FLAC 24-96]", "... [MP3 320]".
/// `None` when it says nothing recognizable, which is taken to mean it is
/// not music.
pub fn guess_quality(title: &str) -> Option<Quality> {
    let lower = title.to_lowercase();
    let tokens: Vec<String> = words(&lower).collect();
    let has = |word: &str| tokens.iter().any(|token| token == word);
    let joined = lower.replace([' ', '_', '-'], "");

    let (codec, lossless) = if has("flac") {
        ("flac", true)
    } else if has("alac") {
        ("alac", true)
    } else if has("wav") {
        ("wav", true)
    } else if has("mp3") || has("v0") || has("320") || has("v2") {
        ("mp3", false)
    } else if has("aac") || has("m4a") {
        ("aac", false)
    } else if has("opus") {
        ("opus", false)
    } else if has("ogg") || has("vorbis") {
        ("vorbis", false)
    } else {
        return None;
    };
    let bit_depth = if joined.contains("24bit") || has("24") && lossless {
        Some(24)
    } else if lossless {
        Some(16)
    } else {
        None
    };
    let sample_rate_hz = [
        ("192", 192_000),
        ("176", 176_400),
        ("96", 96_000),
        ("88", 88_200),
        ("48", 48_000),
        ("44", 44_100),
    ]
    .into_iter()
    .find(|(digits, _)| has(digits) || joined.contains(&format!("{digits}khz")))
    .map(|(_, rate)| rate)
    .filter(|_| lossless)
    .or(lossless.then_some(44_100));
    let bitrate_kbps = if lossless {
        None
    } else if has("320") {
        Some(320)
    } else if has("v0") {
        Some(245)
    } else if has("256") {
        Some(256)
    } else if has("v2") {
        Some(190)
    } else {
        None
    };
    Some(Quality {
        codec: codec.to_owned(),
        lossless,
        bitrate_kbps,
        sample_rate_hz,
        bit_depth,
    })
}

/// The file in a torrent that is the track: an audio file whose name has
/// every word of the track's title. Among several, first one whose path
/// names the same takes as the track ("Instrumentals/01 Song.flac" is not
/// "Song"), then lossless, then the shortest name, which has the fewest
/// words besides.
fn pick_file<'a>(files: &'a [TorrentFile], track: &str) -> Option<&'a TorrentFile> {
    let wanted: Vec<String> = words(track).collect();
    let takes = names::stripped_takes(track);
    files
        .iter()
        .filter(|file| {
            let name = last_part(&file.name);
            let is_audio = Path::new(name)
                .extension()
                .and_then(|extension| extension.to_str())
                .and_then(audio_kind)
                .is_some();
            let theirs: Vec<String> = words(name).collect();
            is_audio && !wanted.is_empty() && wanted.iter().all(|word| theirs.contains(word))
        })
        .min_by_key(|file| {
            let name = last_part(&file.name);
            let lossless = Path::new(name)
                .extension()
                .and_then(|extension| extension.to_str())
                .and_then(audio_kind)
                .is_some_and(|(_, lossless)| lossless);
            let other_take = names::stripped_takes(&file.name) != takes;
            (other_take, !lossless, name.len())
        })
}

fn prowlarr_unreachable(error: reqwest::Error) -> SourceError {
    SourceError(if error.is_timeout() {
        "Prowlarr did not answer in time.".to_owned()
    } else {
        "Prowlarr could not be reached.".to_owned()
    })
}

fn prowlarr_status(response: &reqwest::Response) -> Result<(), SourceError> {
    match response.status() {
        status if status.is_success() => Ok(()),
        StatusCode::UNAUTHORIZED | StatusCode::FORBIDDEN => Err(SourceError(
            "Prowlarr turned the server away: check the API key.".into(),
        )),
        status => Err(SourceError(format!(
            "Prowlarr answered with HTTP {}.",
            status.as_u16()
        ))),
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Found {
    title: String,
    size: Option<u64>,
    indexer: Option<String>,
    seeders: Option<u32>,
    #[serde(default)]
    protocol: String,
    download_url: Option<String>,
    magnet_url: Option<String>,
    info_hash: Option<String>,
}

#[derive(Debug, Default, Deserialize)]
struct Status {
    version: Option<String>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn release_titles_say_what_the_audio_is() {
        let flac = guess_quality("Radiohead - OK Computer (1997) [FLAC 24-96]").unwrap();
        assert_eq!(
            (
                flac.codec.as_str(),
                flac.lossless,
                flac.bit_depth,
                flac.sample_rate_hz
            ),
            ("flac", true, Some(24), Some(96_000))
        );
        let cd = guess_quality("Radiohead - OK Computer [FLAC]").unwrap();
        assert_eq!((cd.bit_depth, cd.sample_rate_hz), (Some(16), Some(44_100)));
        let mp3 = guess_quality("Radiohead - OK Computer (1997) [MP3 320]").unwrap();
        assert_eq!((mp3.codec.as_str(), mp3.bitrate_kbps), ("mp3", Some(320)));
        let v0 = guess_quality("Radiohead - OK Computer V0").unwrap();
        assert_eq!(v0.bitrate_kbps, Some(245));
        assert_eq!(
            guess_quality("Radiohead - OK Computer (1997) [Blu-ray]"),
            None
        );
    }

    #[test]
    fn an_album_as_one_image_with_a_cue_sheet_is_told_by_its_title() {
        for title in [
            "Child of Light (by Coeur de Pirate) [DTC053] - 2014, FLAC (image+.cue), lossless",
            "Radiohead - OK Computer [FLAC Image + Cue]",
            "Radiohead - OK Computer (img+cue)",
        ] {
            assert!(album_image(title), "{title}");
        }
        for title in [
            "Radiohead - OK Computer (1997) [FLAC 24-96]",
            "Radiohead - OK Computer (tracks+.cue) FLAC",
        ] {
            assert!(!album_image(title), "{title}");
        }
    }

    fn file(index: usize, name: &str) -> TorrentFile {
        TorrentFile {
            index: Some(index),
            name: name.to_owned(),
            size: 1,
            progress: 0.0,
            priority: 1,
        }
    }

    #[test]
    fn the_tracks_file_is_picked_from_the_album() {
        let files = [
            file(0, "OK Computer/01 Airbag.flac"),
            file(1, "OK Computer/02 Paranoid Android.flac"),
            file(2, "OK Computer/02 Paranoid Android (live).flac"),
            file(3, "OK Computer/cover.jpg"),
            file(4, "OK Computer/Paranoid Android.log"),
        ];
        assert_eq!(
            pick_file(&files, "Paranoid Android").unwrap().index,
            Some(1)
        );
        assert!(pick_file(&files, "Karma Police").is_none());
    }

    #[test]
    fn the_song_is_picked_over_its_instrumental_on_another_disc() {
        let files = [
            file(
                0,
                "Black Hole Superette (Deluxe)/CD2 Instrumentals/01 Secret Knock.flac",
            ),
            file(1, "Black Hole Superette (Deluxe)/CD1/01 Secret Knock.mp3"),
            file(2, "Black Hole Superette (Deluxe)/CD1/02 Checkers.flac"),
            file(
                3,
                "Black Hole Superette (Deluxe)/CD2 Instrumentals/02 Checkers (Instrumental).flac",
            ),
        ];
        // A lossless instrumental does not outrank the song in a lossy file,
        assert_eq!(pick_file(&files, "Secret Knock").unwrap().index, Some(1));
        // nor a shorter name.
        assert_eq!(pick_file(&files, "Checkers").unwrap().index, Some(2));
        // The instrumental is picked when that is the track.
        assert_eq!(
            pick_file(&files, "Checkers (instrumental)").unwrap().index,
            Some(3)
        );
    }
}
