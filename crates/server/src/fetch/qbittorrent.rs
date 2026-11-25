//! qBittorrent's Web API (version 2), as much of it as fetching one file of a
//! torrent needs.

use std::time::Duration;

use reqwest::header::{COOKIE, REFERER, SET_COOKIE};
use reqwest::{RequestBuilder, Response, StatusCode, Url};
use serde::Deserialize;
use tokio::sync::Mutex;

use super::SourceError;

const REQUEST_TIMEOUT: Duration = Duration::from_secs(20);

/// The category torrents the server adds are put in, so people can tell
/// them apart in qBittorrent and give them seeding rules of their own.
pub const CATEGORY: &str = "modulo";

pub struct QBittorrent {
    http: reqwest::Client,
    base: Url,
    username: String,
    password: String,
    /// The session cookie, once signed in.
    session: Mutex<Option<String>>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct TorrentInfo {
    pub hash: String,
    pub name: String,
    /// Such as `downloading`, `stalledDL`, `metaDL`, `queuedDL`.
    #[serde(default)]
    pub state: String,
    /// Bytes a second, for the whole torrent.
    #[serde(default)]
    pub dlspeed: u64,
    /// Seeds connected.
    #[serde(default)]
    pub num_seeds: Option<u32>,
}

#[derive(Debug, Clone, Deserialize)]
pub struct TorrentFile {
    /// Its place among the torrent's files, which `filePrio` takes.
    pub index: Option<usize>,
    /// Its path within the torrent, with forward slashes.
    pub name: String,
    pub size: u64,
    /// From 0 to 1.
    pub progress: f64,
    /// 0 is "do not download".
    pub priority: u8,
}

/// What to give qBittorrent to add a torrent.
pub enum Torrent {
    Magnet(String),
    File(Vec<u8>),
}

impl QBittorrent {
    pub fn new(base: &str, username: &str, password: &str) -> Result<Self, String> {
        let base = Url::parse(&format!("{}/", base.trim_end_matches('/')))
            .map_err(|_| "The address of qBittorrent is not valid.".to_owned())?;
        let http = reqwest::Client::builder()
            .timeout(REQUEST_TIMEOUT)
            .build()
            .map_err(|error| error.to_string())?;
        Ok(Self {
            http,
            base,
            username: username.to_owned(),
            password: password.to_owned(),
            session: Mutex::new(None),
        })
    }

    fn url(&self, path: &str) -> Url {
        self.base.join(path).unwrap_or_else(|_| self.base.clone())
    }

    async fn sign_in(&self) -> Result<String, SourceError> {
        let response = self
            .http
            .post(self.url("api/v2/auth/login"))
            // qBittorrent refuses requests that do not come from its own
            // pages unless they say where they are from.
            .header(REFERER, self.base.as_str())
            .form(&[("username", &self.username), ("password", &self.password)])
            .send()
            .await
            .map_err(unreachable)?;
        if response.status() == StatusCode::FORBIDDEN {
            return Err(SourceError(
                "qBittorrent has turned the server's address away after too many failed \
                 sign-ins. It lets it in again after a while."
                    .into(),
            ));
        }
        let cookie = response
            .headers()
            .get_all(SET_COOKIE)
            .iter()
            .filter_map(|value| value.to_str().ok())
            .find_map(|value| session_cookie(value).map(str::to_owned));
        let text = response.text().await.unwrap_or_default();
        match cookie {
            Some(cookie) if text.trim() != "Fails." => Ok(cookie),
            _ => Err(SourceError(
                "qBittorrent turned the server away: check the username and password.".into(),
            )),
        }
    }

    /// Sends a request as signed in, signing in again once if the session
    /// has expired.
    async fn send(
        &self,
        build: impl Fn(&reqwest::Client) -> RequestBuilder,
    ) -> Result<Response, SourceError> {
        for attempt in 0..2 {
            let cookie = {
                let mut session = self.session.lock().await;
                if session.is_none() || attempt > 0 {
                    *session = Some(self.sign_in().await?);
                }
                session.clone().unwrap_or_default()
            };
            let response = build(&self.http)
                .header(COOKIE, &cookie)
                .header(REFERER, self.base.as_str())
                .send()
                .await
                .map_err(unreachable)?;
            if response.status() != StatusCode::FORBIDDEN {
                return Ok(response);
            }
        }
        Err(SourceError(
            "qBittorrent keeps turning the server away.".into(),
        ))
    }

    async fn json<T: serde::de::DeserializeOwned>(response: Response) -> Result<T, SourceError> {
        if !response.status().is_success() {
            return Err(SourceError(format!(
                "qBittorrent answered with HTTP {}.",
                response.status().as_u16()
            )));
        }
        response.json().await.map_err(|_| {
            SourceError("qBittorrent answered in a way the server did not understand.".into())
        })
    }

    pub async fn version(&self) -> Result<String, SourceError> {
        let url = self.url("api/v2/app/version");
        let response = self.send(|http| http.get(url.clone())).await?;
        if !response.status().is_success() {
            return Err(SourceError(format!(
                "qBittorrent answered with HTTP {}.",
                response.status().as_u16()
            )));
        }
        Ok(response.text().await.unwrap_or_default().trim().to_owned())
    }

    /// The torrent with this info hash, if qBittorrent has it.
    pub async fn torrent(&self, hash: &str) -> Result<Option<TorrentInfo>, SourceError> {
        let url = self.url("api/v2/torrents/info");
        let response = self
            .send(|http| http.get(url.clone()).query(&[("hashes", hash)]))
            .await?;
        let torrents: Vec<TorrentInfo> = Self::json(response).await?;
        Ok(torrents
            .into_iter()
            .find(|torrent| torrent.hash.eq_ignore_ascii_case(hash)))
    }

    /// Adds a torrent so that none of it downloads until its files are
    /// chosen and it is started: a torrent file stopped ("stopped" to
    /// qBittorrent 5, "paused" before), a magnet link to stop once it has
    /// fetched what the torrent holds (qBittorrent 4.5 on; before, it starts
    /// downloading all of it until its files are chosen). qBittorrent takes
    /// it a moment after saying it will.
    pub async fn add(&self, torrent: &Torrent) -> Result<(), SourceError> {
        let url = self.url("api/v2/torrents/add");
        let response = match torrent {
            Torrent::Magnet(magnet) => {
                self.send(|http| {
                    http.post(url.clone()).form(&[
                        ("urls", magnet.as_str()),
                        ("category", CATEGORY),
                        ("stopCondition", "MetadataReceived"),
                    ])
                })
                .await?
            }
            Torrent::File(bytes) => {
                self.send(|http| {
                    let file = reqwest::multipart::Part::bytes(bytes.clone())
                        .file_name("release.torrent")
                        .mime_str("application/x-bittorrent")
                        .expect("a fixed media type is valid");
                    let form = reqwest::multipart::Form::new()
                        .part("torrents", file)
                        .text("category", CATEGORY)
                        .text("stopped", "true")
                        .text("paused", "true");
                    http.post(url.clone()).multipart(form)
                })
                .await?
            }
        };
        if response.status().is_success() {
            Ok(())
        } else {
            Err(SourceError(format!(
                "qBittorrent would not add the torrent (HTTP {}).",
                response.status().as_u16()
            )))
        }
    }

    /// The torrent's files: empty until qBittorrent has its metadata, and
    /// `None` if it has no torrent of that hash, as for a moment after it
    /// was added.
    pub async fn files(&self, hash: &str) -> Result<Option<Vec<TorrentFile>>, SourceError> {
        let url = self.url("api/v2/torrents/files");
        let response = self
            .send(|http| http.get(url.clone()).query(&[("hash", hash)]))
            .await?;
        if response.status() == StatusCode::NOT_FOUND {
            return Ok(None);
        }
        let mut files: Vec<TorrentFile> = Self::json(response).await?;
        for (position, file) in files.iter_mut().enumerate() {
            file.index.get_or_insert(position);
        }
        Ok(Some(files))
    }

    /// Sets which of a torrent's files are downloaded: priority 0 is none.
    pub async fn set_priority(
        &self,
        hash: &str,
        indexes: &[usize],
        priority: u8,
    ) -> Result<(), SourceError> {
        if indexes.is_empty() {
            return Ok(());
        }
        let ids = indexes
            .iter()
            .map(usize::to_string)
            .collect::<Vec<_>>()
            .join("|");
        let url = self.url("api/v2/torrents/filePrio");
        let priority = priority.to_string();
        let response = self
            .send(|http| {
                http.post(url.clone()).form(&[
                    ("hash", hash),
                    ("id", ids.as_str()),
                    ("priority", priority.as_str()),
                ])
            })
            .await?;
        if response.status().is_success() {
            Ok(())
        } else {
            Err(SourceError(format!(
                "qBittorrent would not choose which files to download (HTTP {}).",
                response.status().as_u16()
            )))
        }
    }

    /// Lets a torrent download. qBittorrent 5 calls this "start" and earlier
    /// versions "resume"; whichever is not there answers 404.
    pub async fn start(&self, hash: &str) -> Result<(), SourceError> {
        for path in ["api/v2/torrents/start", "api/v2/torrents/resume"] {
            let url = self.url(path);
            let response = self
                .send(|http| http.post(url.clone()).form(&[("hashes", hash)]))
                .await?;
            if response.status().is_success() {
                return Ok(());
            }
        }
        Err(SourceError(
            "qBittorrent would not start the torrent.".into(),
        ))
    }
}

/// The session cookie in a `Set-Cookie` header, as the `name=value` to send
/// back. qBittorrent called it `SID`; newer versions (5.3 among them) call it
/// `QBT_SID_` followed by more, so that two of them on one machine keep
/// their sessions apart.
fn session_cookie(header: &str) -> Option<&str> {
    let pair = header.split(';').next()?.trim();
    let (name, value) = pair.split_once('=')?;
    let session = name == "SID" || name.starts_with("QBT_SID_");
    (session && !value.is_empty()).then_some(pair)
}

fn unreachable(error: reqwest::Error) -> SourceError {
    SourceError(if error.is_timeout() {
        "qBittorrent did not answer in time.".to_owned()
    } else {
        "qBittorrent could not be reached.".to_owned()
    })
}
