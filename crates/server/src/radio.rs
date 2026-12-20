//! Radio: an endless run of songs like a song, an album, an artist or a
//! playlist, asked for a batch at a time as the queue runs low.
//!
//! The songs come from two places:
//!
//! - ListenBrainz's artist radio: songs by the seed's artists and by
//!   artists like them, by how much they are listened to. What each is, is
//!   asked of ListenBrainz too, in one request, so starting one asks
//!   MusicBrainz nothing. Only artists' and recordings' MusicBrainz IDs are
//!   sent.
//! - The person's own library: songs on albums in it, and favorites, by
//!   the same artists and artists like them.
//!
//! Nothing radio plays is added to anyone's library. A song not in the
//! catalog streams as an upcoming one, and joins the catalog as a song on
//! its own when it starts to play, as songs from a search do.

use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::AppState;
use crate::catalog::store;
use crate::collections::{self, ListedTrack};
use crate::listen::{self, Upcoming};
use crate::listenbrainz::{ListenBrainzApi, Mode, RadioRecording, RecordingMetadata};
use crate::locks::{lock, read, write};
use crate::musicbrainz::model::{
    Artist, ArtistCredit, Recording, RecordingRelease, RecordingReleaseGroup,
};
use crate::stream::StreamKey;
use crate::time::unix_ms;

/// Various Artists and [unknown]: credited on compilations and orphans,
/// and like nothing in particular.
const NOT_SEEDS: [Uuid; 2] = [
    Uuid::from_u128(0x89ad4ac3_39f7_470e_963a_56509c546377),
    Uuid::from_u128(0x125ec42a_7229_4250_afc5_e057484327fe),
];
/// How many of a seed's artists a station is built around.
const SEED_ARTISTS: usize = 3;
/// ListenBrainz picks the artists like an artist afresh each time it is
/// asked, so asking again brings other songs: an answer is used again for
/// this long, for batches asked in quick succession, and then asked for
/// anew.
const ANSWERS_FRESH_FOR: Duration = Duration::from_secs(10 * 60);
/// An older answer still serves while ListenBrainz cannot be reached.
const KEEP_ANSWERS_FOR: Duration = Duration::from_secs(6 * 60 * 60);
/// Answers kept at most, the oldest let go first.
const KEPT_ANSWERS: usize = 300;
/// A station that has queued this many songs' IDs, a song or two IDs each,
/// strays further: to artists less like the seed's, and to their less known
/// songs.
const FURTHER_AFTER: usize = 60;
/// Songs the person has played lately are not played again so soon.
const NOT_AGAIN_WITHIN_MS: i64 = 3 * 60 * 60 * 1000;
/// One song in this many comes from the person's own library.
const LIBRARY_EVERY: usize = 3;
/// Songs got ready to stream before they are reached.
const WARMED: usize = 2;
/// Recordings described per batch at most: two requests to ListenBrainz.
const DESCRIBED_AT_MOST: usize = 50;
/// Two recordings of one title by one artist, where an ISRC cannot tell,
/// are one recording when their lengths are this close: editions round
/// them differently.
const SAME_LENGTH_WITHIN_MS: u64 = 1000;
/// Recordings whose ISRCs are kept, at most, the oldest let go first.
const KEPT_ISRCS: usize = 5000;

/// What a station is built around.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Seed {
    /// A track in the catalog.
    Track { id: Uuid },
    /// A MusicBrainz recording, as a song from a search.
    Recording { id: Uuid },
    /// An album in the catalog.
    Album { id: Uuid },
    /// An artist, by their catalog ID or their MusicBrainz ID.
    Artist {
        #[serde(default)]
        id: Option<Uuid>,
        #[serde(default)]
        musicbrainz_id: Option<Uuid>,
    },
    /// A playlist of the person's own, or one shared with them.
    Playlist { id: Uuid },
    /// What was just played, oldest first, as catalog tracks or MusicBrainz
    /// recordings: for playing on once the queue is done.
    Recent { ids: Vec<Uuid> },
}

/// One song of a station.
#[derive(Debug, Clone, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum RadioItem {
    /// A track in the catalog.
    Track { track: ListedTrack },
    /// A song not in the catalog, streamed at `/listen/{recording}/stream`.
    Upcoming {
        #[serde(flatten)]
        upcoming: Upcoming,
        album: Option<RadioAlbum>,
    },
}

/// The album an upcoming song is from, as ListenBrainz has it.
#[derive(Debug, Clone, Serialize)]
pub struct RadioAlbum {
    /// MusicBrainz release group.
    pub musicbrainz_id: Uuid,
    pub title: String,
    /// The album's ID in the catalog, if it has been added already.
    pub catalog_id: Option<Uuid>,
}

#[derive(Debug, thiserror::Error)]
pub enum RadioError {
    #[error("no such playlist")]
    NoPlaylist,
    /// Nothing at all was found, and ListenBrainz could not be asked.
    #[error("{0}")]
    Unavailable(String),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
}

/// How far a station reaches, as ListenBrainz is asked: how many artists
/// like the seed's, how many songs each, and from how popular (percent of
/// each artist's own) up.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
struct Reach {
    mode: Mode,
    similar: u32,
    per_artist: u32,
    popularity: u32,
}

impl Reach {
    /// Artists most like the seed's, and the songs people know: not every
    /// live take and remix.
    const NEAR: Self = Self {
        mode: Mode::Medium,
        similar: 6,
        per_artist: 5,
        popularity: 60,
    };
    /// Further afield, and deeper into each artist's songs.
    const FAR: Self = Self {
        mode: Mode::Hard,
        similar: 10,
        per_artist: 6,
        popularity: 40,
    };

    /// For a station that has queued songs with `queued` IDs.
    fn after(queued: usize) -> Self {
        if queued >= FURTHER_AFTER {
            Self::FAR
        } else {
            Self::NEAR
        }
    }
}

type Answers = HashMap<(Uuid, Reach), (Vec<RadioRecording>, Instant)>;

/// Recordings' ISRCs, as ListenBrainz gave them: empty for one with none.
#[derive(Default)]
struct KeptIsrcs {
    by_recording: HashMap<Uuid, Vec<String>>,
    order: VecDeque<Uuid>,
}

/// Radio's memory of what ListenBrainz said.
pub struct Radio {
    /// Changed on the Administration page; `None` while it is off.
    api: RwLock<Option<Arc<ListenBrainzApi>>>,
    answers: Mutex<Answers>,
    fresh_for: Duration,
    isrcs: Mutex<KeptIsrcs>,
}

impl Radio {
    /// `api` is `None` where ListenBrainz is turned off: stations then draw
    /// on the library alone.
    pub fn new(api: Option<ListenBrainzApi>) -> Self {
        Self {
            api: RwLock::new(api.map(Arc::new)),
            answers: Mutex::new(HashMap::new()),
            fresh_for: ANSWERS_FRESH_FOR,
            isrcs: Mutex::new(KeptIsrcs::default()),
        }
    }

    /// Asks `api` from now on, or, with `None`, draws on the library alone.
    pub fn set_api(&self, api: Option<ListenBrainzApi>) {
        *write(&self.api) = api.map(Arc::new);
    }

    fn api(&self) -> Option<Arc<ListenBrainzApi>> {
        read(&self.api).clone()
    }

    /// Asks ListenBrainz anew once an answer is `fresh_for` old: for tests.
    #[cfg(any(test, feature = "test-support"))]
    pub fn answers_fresh_for(mut self, fresh_for: Duration) -> Self {
        self.fresh_for = fresh_for;
        self
    }

    /// What ListenBrainz said within `within`.
    fn kept(&self, key: (Uuid, Reach), within: Duration) -> Option<Vec<RadioRecording>> {
        let answers = lock(&self.answers);
        answers
            .get(&key)
            .filter(|(_, at)| at.elapsed() < within)
            .map(|(songs, _)| songs.clone())
    }

    fn keep(&self, key: (Uuid, Reach), songs: &[RadioRecording]) {
        let mut answers = lock(&self.answers);
        if answers.len() >= KEPT_ANSWERS {
            let oldest = answers
                .iter()
                .min_by_key(|(_, (_, at))| *at)
                .map(|(artist, _)| *artist);
            if let Some(oldest) = oldest {
                answers.remove(&oldest);
            }
        }
        answers.insert(key, (songs.to_vec(), Instant::now()));
    }

    /// Songs by `artist` and artists like them, as ListenBrainz says now,
    /// or said a moment ago; or, if it cannot be asked, as it said within
    /// the last few hours. `None` if there is nothing to go by.
    ///
    /// An answer kept is asked for anew when most of its songs are in
    /// `exclude` already, as when someone skips through a station quickly.
    async fn songs_like(
        &self,
        artist: Uuid,
        reach: Reach,
        exclude: &HashSet<Uuid>,
    ) -> Option<Vec<RadioRecording>> {
        let key = (artist, reach);
        if let Some(fresh) = self.kept(key, self.fresh_for) {
            let unheard = fresh
                .iter()
                .filter(|song| !exclude.contains(&song.recording_mbid))
                .count();
            if unheard * 2 >= fresh.len() {
                return Some(fresh);
            }
        }
        let Some(api) = self.api() else {
            return self.kept(key, KEEP_ANSWERS_FOR);
        };
        match api
            .artist_radio(
                artist,
                reach.mode,
                reach.similar,
                reach.per_artist,
                reach.popularity,
            )
            .await
        {
            Ok(songs) => {
                self.keep(key, &songs);
                Some(songs)
            }
            Err(error) => {
                tracing::info!(%error, %artist, "could not ask ListenBrainz for radio");
                self.kept(key, KEEP_ANSWERS_FOR)
            }
        }
    }

    async fn describe(&self, recordings: &[Uuid]) -> HashMap<Uuid, RecordingMetadata> {
        let Some(api) = self.api() else {
            return HashMap::new();
        };
        if recordings.is_empty() {
            return HashMap::new();
        }
        match api.recording_metadata(recordings).await {
            Ok(described) => {
                self.keep_isrcs(described.iter().map(|(id, metadata)| {
                    (*id, metadata.recording.isrcs.clone().unwrap_or_default())
                }));
                described
            }
            Err(error) => {
                tracing::info!(%error, "could not ask ListenBrainz what radio's songs are");
                HashMap::new()
            }
        }
    }

    fn keep_isrcs(&self, isrcs: impl IntoIterator<Item = (Uuid, Vec<String>)>) {
        let mut kept = lock(&self.isrcs);
        for (recording, isrcs) in isrcs {
            if kept.by_recording.insert(recording, isrcs).is_none() {
                kept.order.push_back(recording);
            }
        }
        while kept.order.len() > KEPT_ISRCS {
            if let Some(oldest) = kept.order.pop_front() {
                kept.by_recording.remove(&oldest);
            }
        }
    }

    /// The ISRCs of `recordings`: as kept, or asked of ListenBrainz in one
    /// request for every 25 not kept. Left out where ListenBrainz cannot be
    /// asked; empty for those it knows none of.
    async fn isrcs(&self, recordings: &[Uuid]) -> HashMap<Uuid, Vec<String>> {
        let mut known = HashMap::new();
        let mut unknown = Vec::new();
        {
            let kept = lock(&self.isrcs);
            for recording in recordings {
                match kept.by_recording.get(recording) {
                    Some(isrcs) => {
                        known.insert(*recording, isrcs.clone());
                    }
                    None => unknown.push(*recording),
                }
            }
        }
        let Some(api) = self.api() else {
            return known;
        };
        if unknown.is_empty() {
            return known;
        }
        match api.recording_metadata(&unknown).await {
            Ok(described) => {
                let found: Vec<(Uuid, Vec<String>)> = unknown
                    .iter()
                    .map(|recording| {
                        let isrcs = described
                            .get(recording)
                            .and_then(|metadata| metadata.recording.isrcs.clone())
                            .unwrap_or_default();
                        (*recording, isrcs)
                    })
                    .collect();
                self.keep_isrcs(found.iter().cloned());
                known.extend(found);
            }
            Err(error) => {
                tracing::info!(%error, "could not ask ListenBrainz for radio songs' ISRCs");
            }
        }
        known
    }
}

/// An artist a station is built around.
#[derive(Debug, Clone)]
struct SeedArtist {
    catalog_id: Option<Uuid>,
    musicbrainz_id: Option<Uuid>,
    weight: f64,
}

/// A song that may go in a batch.
#[derive(Debug, Clone)]
struct Candidate {
    choice: Choice,
    /// Whose it is: the artist's MusicBrainz ID, or catalog ID without one.
    artist: Uuid,
    song: Song,
}

/// A song as radio tells one from another: see [`Song::same_as`].
#[derive(Debug, Clone, Default)]
struct Song {
    /// The catalog track, if it is one.
    track: Option<Uuid>,
    /// The MusicBrainz recording, if known.
    recording: Option<Uuid>,
    /// As it is shown.
    title: String,
    /// Its artists' MusicBrainz IDs, or catalog IDs for those without one.
    artists: Vec<Uuid>,
    length_ms: Option<u64>,
}

impl Song {
    fn of_recording(recording: &Recording) -> Self {
        Self {
            track: None,
            recording: Some(recording.id),
            title: recording.title.clone(),
            artists: recording
                .artist_credit
                .iter()
                .map(|credit| credit.artist.id)
                .collect(),
            length_ms: recording.length,
        }
    }

    /// The title as titles are compared.
    fn title_key(&self) -> String {
        self.title.trim().to_lowercase()
    }

    /// Whether `self` and `other` are one song: the same track or
    /// recording; or, with the same title, recordings with an ISRC in
    /// common. Where one has no ISRC, as a file from the music folder, the
    /// same title, an artist in common and lengths within a second. So one
    /// recording credited under another of its artist's names, or issued
    /// again as another recording, is one song; but two songs of one name,
    /// or a live take of one, are two.
    fn same_as(&self, other: &Song, isrcs: &HashMap<Uuid, Vec<String>>) -> bool {
        if (self.track.is_some() && self.track == other.track)
            || (self.recording.is_some() && self.recording == other.recording)
        {
            return true;
        }
        if self.title_key() != other.title_key() {
            return false;
        }
        let isrcs_of = |song: &Song| {
            song.recording
                .and_then(|recording| isrcs.get(&recording))
                .filter(|isrcs| !isrcs.is_empty())
        };
        if let (Some(mine), Some(theirs)) = (isrcs_of(self), isrcs_of(other)) {
            return mine.iter().any(|isrc| theirs.contains(isrc));
        }
        self.artists
            .iter()
            .any(|artist| other.artists.contains(artist))
            && self
                .length_ms
                .zip(other.length_ms)
                .is_some_and(|(mine, theirs)| mine.abs_diff(theirs) <= SAME_LENGTH_WITHIN_MS)
    }
}

/// Songs queued, played or chosen already, by title, with the ISRCs of
/// those that may be one song.
#[derive(Debug, Default)]
struct Heard {
    by_title: HashMap<String, Vec<Song>>,
    isrcs: HashMap<Uuid, Vec<String>>,
}

impl Heard {
    fn new(songs: Vec<Song>, isrcs: HashMap<Uuid, Vec<String>>) -> Self {
        let mut heard = Self {
            by_title: HashMap::new(),
            isrcs,
        };
        for song in songs {
            heard.add(song);
        }
        heard
    }

    fn add(&mut self, song: Song) {
        self.by_title
            .entry(song.title_key())
            .or_default()
            .push(song);
    }

    fn has(&self, song: &Song) -> bool {
        self.by_title
            .get(&song.title_key())
            .is_some_and(|songs| songs.iter().any(|other| other.same_as(song, &self.isrcs)))
    }
}

/// The recordings whose ISRCs tell whether songs are one: those of a title
/// that more than one song has, at least one of them a candidate. Songs
/// of different titles are not compared, so most batches need none.
fn needing_isrcs<'a>(heard: &'a [Song], candidates: impl Iterator<Item = &'a Song>) -> Vec<Uuid> {
    #[derive(Default)]
    struct OfTitle {
        songs: HashSet<Uuid>,
        candidate: bool,
        recordings: HashSet<Uuid>,
    }
    let mut titles: HashMap<String, OfTitle> = HashMap::new();
    let all = heard
        .iter()
        .map(|song| (song, false))
        .chain(candidates.map(|song| (song, true)));
    for (song, candidate) in all {
        let Some(id) = song.track.or(song.recording) else {
            continue;
        };
        let of_title = titles.entry(song.title_key()).or_default();
        of_title.songs.insert(id);
        of_title.candidate |= candidate;
        of_title.recordings.extend(song.recording);
    }
    let mut wanted: Vec<Uuid> = titles
        .into_values()
        .filter(|of_title| of_title.candidate && of_title.songs.len() > 1)
        .flat_map(|of_title| of_title.recordings)
        .collect();
    wanted.sort();
    wanted.dedup();
    wanted
}

#[derive(Debug, Clone)]
enum Choice {
    Track(Uuid),
    Recording(Recording, Option<RadioAlbum>),
}

/// The next `count` songs of the station `seed` for `account`, leaving out
/// `exclude` (catalog tracks or MusicBrainz recordings already queued or
/// played) and what the account played in the last few hours, on any
/// recording.
pub async fn batch(
    state: &AppState,
    account: Uuid,
    seed: &Seed,
    exclude: &HashSet<Uuid>,
    count: usize,
) -> Result<Vec<RadioItem>, RadioError> {
    let radio = &state.radio;
    let db = &state.db;
    let seeds = seed_artists(state, account, seed).await?;
    let streaming = state.streams.can_stream();

    // The longer the station has played, the further it reaches: what the
    // app leaves out is what it has queued, a song or two IDs each.
    let reach = Reach::after(exclude.len());
    let mut exclude = exclude.clone();
    exclude.extend(played_lately(db, account).await?);
    match seed {
        Seed::Track { id } | Seed::Recording { id } => {
            exclude.insert(*id);
        }
        Seed::Recent { ids } => exclude.extend(ids),
        _ => {}
    }
    // The same songs on other recordings, or credited otherwise, too.
    let heard = songs_of(state, &exclude).await?;

    // ListenBrainz's songs, by artist, most listened to first.
    // Asked all at once: someone is waiting for the station to start.
    let artists: Vec<Uuid> = seeds
        .iter()
        .filter_map(|seed| seed.musicbrainz_id)
        .collect();
    let asked = !artists.is_empty();
    let left_out = &exclude;
    let ask = |at: usize| {
        let artist = artists.get(at).copied();
        async move {
            match artist {
                Some(artist) => Some(radio.songs_like(artist, reach, left_out).await),
                None => None,
            }
        }
    };
    let (first, second, third) = tokio::join!(ask(0), ask(1), ask(2));
    let mut failed = false;
    let mut by_artist: Vec<(Uuid, Vec<RadioRecording>)> = Vec::new();
    for answer in [first, second, third].into_iter().flatten() {
        let Some(songs) = answer else {
            failed = true;
            continue;
        };
        for song in songs {
            match by_artist
                .iter_mut()
                .find(|(whose, _)| *whose == song.similar_artist_mbid)
            {
                Some((_, list)) => list.push(song),
                None => by_artist.push((song.similar_artist_mbid, vec![song])),
            }
        }
    }
    let listenbrainz_failed = radio.api().is_none() || (asked && failed);
    let mut shuffler = Shuffler::new();
    for (_, songs) in &mut by_artist {
        songs.sort_by_key(|song| std::cmp::Reverse(song.total_listen_count));
        songs.dedup_by_key(|song| song.recording_mbid);
        // The best known first, but not always in the same order.
        shuffler.nudge(songs);
    }
    // The seed's own artists first, then the others in no set order.
    let seeded = |artist: &Uuid| {
        seeds
            .iter()
            .any(|seed| seed.musicbrainz_id == Some(*artist))
    };
    by_artist.sort_by_key(|(artist, _)| !seeded(artist));
    let own = by_artist
        .iter()
        .filter(|(artist, _)| seeded(artist))
        .count();
    shuffler.shuffle(&mut by_artist[own..]);

    let all: Vec<Uuid> = by_artist
        .iter()
        .flat_map(|(_, songs)| songs.iter().map(|song| song.recording_mbid))
        .filter(|recording| !exclude.contains(recording))
        .collect();
    let in_catalog = store::tracks_by_recording(db, &all).await?;

    // Those not in the catalog need saying what they are: from what
    // searches and earlier batches found, or from ListenBrainz.
    let mut recordings: HashMap<Uuid, Recording> = HashMap::new();
    let mut to_describe = Vec::new();
    if streaming {
        for recording in round_robin(&by_artist, |song| song.recording_mbid) {
            if exclude.contains(&recording) || in_catalog.contains_key(&recording) {
                continue;
            }
            match state.listening.recording(recording) {
                Some(found) => {
                    recordings.insert(recording, found);
                }
                None if to_describe.len() < DESCRIBED_AT_MOST => to_describe.push(recording),
                None => {}
            }
        }
    }
    let described = radio.describe(&to_describe).await;
    let mut release_groups = Vec::new();
    for (id, metadata) in &described {
        if let Some(recording) = recording_from(*id, metadata) {
            if let Some(group) = metadata.release.as_ref().and_then(|r| r.release_group_mbid) {
                release_groups.push(group);
            }
            recordings.insert(*id, recording);
        }
    }
    state.listening.remember(
        recordings
            .values()
            .filter(|r| described.contains_key(&r.id)),
    );
    let albums = store::albums_by_musicbrainz_id(db, &release_groups).await?;

    // ListenBrainz's songs as candidates, in the order they came.
    let catalog_tracks: Vec<Uuid> = in_catalog.values().copied().collect();
    let playable = playable_tracks(db, &catalog_tracks, streaming).await?;
    let mut from_listenbrainz: Vec<VecDeque<Candidate>> = Vec::new();
    for (artist, songs) in &by_artist {
        let mut queue = VecDeque::new();
        for song in songs {
            if exclude.contains(&song.recording_mbid) {
                continue;
            }
            if let Some(track) = in_catalog.get(&song.recording_mbid) {
                if exclude.contains(track) {
                    continue;
                }
                let Some(song) = playable.get(track) else {
                    continue;
                };
                if is_another_take(&song.title, None) {
                    continue;
                }
                queue.push_back(Candidate {
                    choice: Choice::Track(*track),
                    artist: *artist,
                    song: song.clone(),
                });
            } else if let Some(recording) = recordings.get(&song.recording_mbid) {
                let release = recording.releases.first();
                if is_another_take(&recording.title, release.map(|r| r.title.as_str())) {
                    continue;
                }
                let album = release.and_then(|release| {
                    let group = release.release_group.as_ref()?;
                    Some(RadioAlbum {
                        musicbrainz_id: group.id,
                        title: release.title.clone(),
                        catalog_id: albums.get(&group.id).copied(),
                    })
                });
                queue.push_back(Candidate {
                    choice: Choice::Recording(recording.clone(), album),
                    artist: *artist,
                    song: Song::of_recording(recording),
                });
            }
        }
        if !queue.is_empty() {
            from_listenbrainz.push(queue);
        }
    }

    // The library's songs by the same artists and artists like them.
    let mut artist_mbids: Vec<Uuid> = seeds.iter().filter_map(|s| s.musicbrainz_id).collect();
    artist_mbids.extend(by_artist.iter().map(|(artist, _)| *artist));
    artist_mbids.extend(similar_known(db, &artist_mbids).await?);
    let mut catalog_artists: Vec<Uuid> = seeds.iter().filter_map(|s| s.catalog_id).collect();
    catalog_artists.extend(catalog_artists_of(db, &artist_mbids).await?);
    let mut from_library = library_songs(db, account, &catalog_artists, streaming).await?;
    from_library.retain(|candidate| match &candidate.choice {
        Choice::Track(track) => !exclude.contains(track),
        Choice::Recording(..) => true,
    });
    shuffler.shuffle(&mut from_library);
    let mut library_by_artist: Vec<VecDeque<Candidate>> = Vec::new();
    for candidate in from_library {
        match library_by_artist
            .iter_mut()
            .find(|queue| queue.front().is_some_and(|c| c.artist == candidate.artist))
        {
            Some(queue) => queue.push_back(candidate),
            None => library_by_artist.push(VecDeque::from([candidate])),
        }
    }

    // Songs of one title may be one song: their ISRCs tell.
    let candidates = from_listenbrainz
        .iter()
        .chain(&library_by_artist)
        .flatten()
        .map(|candidate| &candidate.song);
    let isrcs = radio.isrcs(&needing_isrcs(&heard, candidates)).await;
    let heard = Heard::new(heard, isrcs);

    let artists = from_listenbrainz.len() + library_by_artist.len();
    let per_artist = count.div_ceil(artists.max(1)).max(2);
    let chosen = mix(
        from_listenbrainz,
        library_by_artist,
        heard,
        count,
        per_artist,
    );
    if chosen.is_empty() && listenbrainz_failed && !seeds.is_empty() && radio.api().is_some() {
        return Err(RadioError::Unavailable(
            "ListenBrainz, which radio asks for songs, could not be reached just now.".to_owned(),
        ));
    }

    // As the API shows them.
    let tracks: Vec<Uuid> = chosen
        .iter()
        .filter_map(|candidate| match &candidate.choice {
            Choice::Track(id) => Some(*id),
            Choice::Recording(..) => None,
        })
        .collect();
    let mut listed = collections::listed(db, &tracks).await?;
    let mut warmed = 0;
    let mut items = Vec::with_capacity(chosen.len());
    for candidate in chosen {
        match candidate.choice {
            Choice::Track(id) => {
                if let Some(track) = listed.remove(&id) {
                    items.push(RadioItem::Track { track });
                }
            }
            Choice::Recording(recording, album) => {
                if warmed < WARMED {
                    state.streams.warm(
                        StreamKey::Recording(recording.id),
                        listen::wanted(&recording, album.as_ref().map(|a| a.title.as_str())),
                    );
                    warmed += 1;
                }
                items.push(RadioItem::Upcoming {
                    upcoming: Upcoming::of(&recording),
                    album,
                });
            }
        }
    }
    Ok(items)
}

/// Takes songs in turn from `listenbrainz` and, one in [`LIBRARY_EVERY`],
/// from `library`, each a list per artist taken in turn: never the same
/// artist twice running, at most `per_artist` of each, each song once, and
/// none of `heard` (songs queued or played already).
fn mix(
    mut listenbrainz: Vec<VecDeque<Candidate>>,
    mut library: Vec<VecDeque<Candidate>>,
    heard: Heard,
    count: usize,
    per_artist: usize,
) -> Vec<Candidate> {
    let mut chosen: Vec<Candidate> = Vec::new();
    let mut songs = heard;
    let mut tally: HashMap<Uuid, usize> = HashMap::new();
    let mut turns = [0usize; 2];
    while chosen.len() < count {
        let library_turn = chosen.len() % LIBRARY_EVERY == LIBRARY_EVERY - 1;
        let order: [usize; 2] = if library_turn { [1, 0] } else { [0, 1] };
        let last = chosen.last().map(|candidate| candidate.artist);
        let mut found = None;
        for source in order {
            let queues = if source == 0 {
                &mut listenbrainz
            } else {
                &mut library
            };
            if let Some(candidate) =
                take(queues, &mut turns[source], last, &tally, per_artist, &songs)
            {
                found = Some(candidate);
                break;
            }
        }
        let Some(candidate) = found else {
            break;
        };
        songs.add(candidate.song.clone());
        *tally.entry(candidate.artist).or_default() += 1;
        chosen.push(candidate);
    }
    chosen
}

/// The next song from `queues`, one artist's list after another starting
/// at `turn`, that is not by `last`, not over `per_artist`, and not one of
/// `songs`. Songs that can never be taken are dropped on the way.
fn take(
    queues: &mut Vec<VecDeque<Candidate>>,
    turn: &mut usize,
    last: Option<Uuid>,
    tally: &HashMap<Uuid, usize>,
    per_artist: usize,
    songs: &Heard,
) -> Option<Candidate> {
    for _ in 0..queues.len() {
        if queues.is_empty() {
            return None;
        }
        let at = *turn % queues.len();
        *turn = at + 1;
        let queue = &mut queues[at];
        while queue.front().is_some_and(|c| songs.has(&c.song)) {
            queue.pop_front();
        }
        let Some(front) = queue.front() else {
            continue;
        };
        if tally.get(&front.artist).copied().unwrap_or(0) >= per_artist {
            queue.clear();
            continue;
        }
        if Some(front.artist) == last {
            continue;
        }
        return queue.pop_front();
    }
    queues.retain(|queue| !queue.is_empty());
    None
}

/// The artists a station for `seed` is built around, most weighty first.
async fn seed_artists(
    state: &AppState,
    account: Uuid,
    seed: &Seed,
) -> Result<Vec<SeedArtist>, RadioError> {
    let db = &state.db;
    let mut weighed: Vec<SeedArtist> = Vec::new();
    let mut add = |catalog_id: Option<Uuid>, musicbrainz_id: Option<Uuid>, weight: f64| {
        if musicbrainz_id.is_some_and(|id| NOT_SEEDS.contains(&id)) {
            return;
        }
        let same = |other: &SeedArtist| {
            (musicbrainz_id.is_some() && other.musicbrainz_id == musicbrainz_id)
                || (catalog_id.is_some() && other.catalog_id == catalog_id)
        };
        match weighed.iter_mut().find(|other| same(other)) {
            Some(known) => {
                known.weight += weight;
                known.catalog_id = known.catalog_id.or(catalog_id);
                known.musicbrainz_id = known.musicbrainz_id.or(musicbrainz_id);
            }
            None => weighed.push(SeedArtist {
                catalog_id,
                musicbrainz_id,
                weight,
            }),
        }
    };

    let tracks: Vec<(Uuid, f64)> = match seed {
        Seed::Track { id } => vec![(*id, 1.0)],
        Seed::Album { id } => album_tracks(db, *id).await?,
        Seed::Playlist { id } => {
            let playlist = collections::playlist(db, account, *id)
                .await?
                .ok_or(RadioError::NoPlaylist)?;
            playlist
                .tracks
                .iter()
                .map(|entry| (entry.track.track.id, 1.0))
                .collect()
        }
        Seed::Artist { .. } | Seed::Recording { .. } | Seed::Recent { .. } => Vec::new(),
    };
    for (track, artist, musicbrainz_id, position) in track_artists(db, &tracks).await? {
        let weight = tracks
            .iter()
            .find(|(id, _)| *id == track)
            .map_or(1.0, |(_, weight)| *weight);
        add(
            Some(artist),
            musicbrainz_id,
            if position == 0 { weight } else { weight / 2.0 },
        );
    }

    match seed {
        Seed::Artist { id, musicbrainz_id } => {
            let musicbrainz_id = match (musicbrainz_id, id) {
                (Some(mbid), _) => Some(*mbid),
                (None, Some(id)) => artist_mbid(db, *id).await?,
                (None, None) => None,
            };
            add(*id, musicbrainz_id, 1.0);
        }
        Seed::Recording { id } => {
            recording_artists(state, *id, 1.0, &mut add).await?;
        }
        Seed::Recent { ids } => {
            // The latest count most.
            for (at, id) in ids.iter().enumerate() {
                let weight = (at + 1) as f64;
                if store::track_exists(db, *id).await? {
                    for (_, artist, mbid, position) in track_artists(db, &[(*id, weight)]).await? {
                        add(
                            Some(artist),
                            mbid,
                            if position == 0 { weight } else { weight / 2.0 },
                        );
                    }
                } else {
                    recording_artists(state, *id, weight, &mut add).await?;
                }
            }
        }
        _ => {}
    }

    // An artist known only from the music folder is matched by name to one
    // MusicBrainz knows, if the catalog has one.
    for artist in &mut weighed {
        if artist.musicbrainz_id.is_none()
            && let Some(id) = artist.catalog_id
        {
            artist.musicbrainz_id = namesake_mbid(db, id).await?;
        }
    }
    weighed.sort_by(|a, b| b.weight.total_cmp(&a.weight));
    weighed.truncate(SEED_ARTISTS);
    Ok(weighed)
}

/// The artists of a MusicBrainz recording: from the catalog, from what a
/// search found, or from ListenBrainz.
async fn recording_artists(
    state: &AppState,
    recording: Uuid,
    weight: f64,
    add: &mut impl FnMut(Option<Uuid>, Option<Uuid>, f64),
) -> Result<(), RadioError> {
    if let Some(track) = store::track_id_by_recording(&state.db, recording).await? {
        for (_, artist, mbid, position) in track_artists(&state.db, &[(track, weight)]).await? {
            add(
                Some(artist),
                mbid,
                if position == 0 { weight } else { weight / 2.0 },
            );
        }
        return Ok(());
    }
    let credits: Vec<Uuid> = match state.listening.recording(recording) {
        Some(found) => found.artist_credit.iter().map(|c| c.artist.id).collect(),
        None => state
            .radio
            .describe(&[recording])
            .await
            .get(&recording)
            .map(|metadata| {
                metadata
                    .artist
                    .artists
                    .iter()
                    .map(|artist| artist.artist_mbid)
                    .collect()
            })
            .unwrap_or_default(),
    };
    for (position, artist) in credits.into_iter().enumerate() {
        add(
            None,
            Some(artist),
            if position == 0 { weight } else { weight / 2.0 },
        );
    }
    Ok(())
}

/// A recording as MusicBrainz would describe it, from what ListenBrainz
/// says: with its artists marked as known only in part, so adding it to
/// the catalog spoils nothing known about them.
fn recording_from(id: Uuid, metadata: &RecordingMetadata) -> Option<Recording> {
    let title = metadata.recording.name.trim();
    if title.is_empty() || metadata.artist.artists.is_empty() {
        return None;
    }
    let artist_credit = metadata
        .artist
        .artists
        .iter()
        .map(|artist| ArtistCredit {
            name: artist.name.clone(),
            joinphrase: artist.join_phrase.clone(),
            artist: Artist {
                id: artist.artist_mbid,
                name: artist.name.clone(),
                sort_name: artist.name.clone(),
                disambiguation: None,
                kind: None,
                country: None,
                score: None,
                provisional: true,
            },
        })
        .collect();
    let release = metadata.release.as_ref().filter(|r| !r.name.is_empty());
    Some(Recording {
        id,
        title: title.to_owned(),
        length: metadata.recording.length.filter(|length| *length > 0),
        artist_credit,
        first_release_date: release.and_then(|r| r.year).map(|year| year.to_string()),
        releases: release
            .map(|release| {
                vec![RecordingRelease {
                    title: release.name.clone(),
                    status: None,
                    date: release.year.map(|year| year.to_string()),
                    release_group: release.release_group_mbid.map(|id| RecordingReleaseGroup {
                        id,
                        title: Some(release.name.clone()),
                        primary_type: None,
                        secondary_types: None,
                    }),
                }]
            })
            .unwrap_or_default(),
        score: None,
    })
}

/// Whether a song is another take of one: live, remixed, a demo, and the
/// like, as its title or its release says. Radio plays the songs as known.
fn is_another_take(title: &str, release: Option<&str>) -> bool {
    const MARKS: [&str; 15] = [
        "live",
        "remix",
        "mix",
        "demo",
        "edit",
        "version",
        "instrumental",
        "karaoke",
        "acapella",
        "a cappella",
        "session",
        "rehearsal",
        "bootleg",
        "take",
        "dub",
    ];
    let title = title.to_lowercase();
    // Marks count in brackets, or after a dash: "Song (live)", "Song - Live".
    let bracketed = title
        .char_indices()
        .filter(|(_, c)| matches!(c, '(' | '[' | '<'))
        .map(|(at, _)| &title[at..])
        .chain(title.split_once(" - ").map(|(_, after)| after));
    for part in bracketed {
        let words: Vec<&str> = part
            .split(|c: char| !c.is_alphanumeric())
            .filter(|word| !word.is_empty())
            .collect();
        if MARKS.iter().any(|mark| {
            let mark: Vec<&str> = mark.split(' ').collect();
            words
                .windows(mark.len())
                .any(|window| window == mark.as_slice())
        }) {
            return true;
        }
    }
    // A release named for a date is a recording of a concert, as
    // "2010-09-26: Anoeta, San Sebastián".
    release.is_some_and(|release| {
        let bytes = release.as_bytes();
        bytes.len() >= 10
            && bytes[..4].iter().all(u8::is_ascii_digit)
            && bytes[4] == b'-'
            && bytes[7] == b'-'
    })
}

/// The songs `ids` are: catalog tracks, or MusicBrainz recordings in the
/// catalog or found by searches and earlier batches.
async fn songs_of(state: &AppState, ids: &HashSet<Uuid>) -> sqlx::Result<Vec<Song>> {
    let ids: Vec<Uuid> = ids.iter().copied().collect();
    let in_catalog = store::tracks_by_recording(&state.db, &ids).await?;
    let mut tracks = ids.clone();
    tracks.extend(in_catalog.values());
    let mut songs: Vec<Song> = track_songs(&state.db, &tracks)
        .await?
        .into_values()
        .collect();
    let known: HashSet<Uuid> = songs.iter().filter_map(|song| song.track).collect();
    for id in ids {
        if known.contains(&id) || in_catalog.contains_key(&id) {
            continue;
        }
        if let Some(recording) = state.listening.recording(id) {
            songs.push(Song::of_recording(&recording));
        }
    }
    Ok(songs)
}

/// The items of each list in turn: the first of each, then the second...
fn round_robin<T, K>(lists: &[(Uuid, Vec<T>)], key: impl Fn(&T) -> K) -> Vec<K> {
    let longest = lists.iter().map(|(_, list)| list.len()).max().unwrap_or(0);
    (0..longest)
        .flat_map(|at| lists.iter().filter_map(move |(_, list)| list.get(at)))
        .map(key)
        .collect()
}

// --- What the catalog knows --------------------------------------------------

/// Tracks the account played in the last few hours, and their recordings.
async fn played_lately(db: &SqlitePool, account: Uuid) -> sqlx::Result<Vec<Uuid>> {
    let since = unix_ms() - NOT_AGAIN_WITHIN_MS;
    let rows: Vec<(Uuid, Option<Uuid>)> = sqlx::query_as(
        "SELECT DISTINCT p.track_id, t.mb_recording_id FROM play p
         JOIN track t ON t.id = p.track_id
         WHERE p.account_id = ? AND p.played_at >= ?",
    )
    .bind(account)
    .bind(since)
    .fetch_all(db)
    .await?;
    Ok(rows
        .into_iter()
        .flat_map(|(track, recording)| std::iter::once(track).chain(recording))
        .collect())
}

/// An album's tracks, each weighing the same.
async fn album_tracks(db: &SqlitePool, album: Uuid) -> sqlx::Result<Vec<(Uuid, f64)>> {
    let ids: Vec<Uuid> = sqlx::query_scalar("SELECT track_id FROM album_track WHERE album_id = ?")
        .bind(album)
        .fetch_all(db)
        .await?;
    Ok(ids.into_iter().map(|id| (id, 1.0)).collect())
}

/// Each credited artist of `tracks`: the track, the artist's catalog and
/// MusicBrainz IDs, and their place in the credit.
async fn track_artists(
    db: &SqlitePool,
    tracks: &[(Uuid, f64)],
) -> sqlx::Result<Vec<(Uuid, Uuid, Option<Uuid>, i64)>> {
    if tracks.is_empty() {
        return Ok(Vec::new());
    }
    let mut query = sqlx::QueryBuilder::new(
        "SELECT c.track_id, a.id, a.mb_artist_id, c.position FROM track_artist c
         JOIN artist a ON a.id = c.artist_id WHERE c.track_id IN (",
    );
    let mut ids = query.separated(", ");
    for (id, _) in tracks {
        ids.push_bind(*id);
    }
    query.push(")");
    query.build_query_as().fetch_all(db).await
}

async fn artist_mbid(db: &SqlitePool, artist: Uuid) -> sqlx::Result<Option<Uuid>> {
    Ok(
        sqlx::query_scalar("SELECT mb_artist_id FROM artist WHERE id = ?")
            .bind(artist)
            .fetch_optional(db)
            .await?
            .flatten(),
    )
}

/// The MusicBrainz ID of an artist of the same name as `artist`, for one
/// known only from the music folder.
async fn namesake_mbid(db: &SqlitePool, artist: Uuid) -> sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar(
        "SELECT other.mb_artist_id FROM artist this
         JOIN artist other ON other.name = this.name COLLATE NOCASE
         WHERE this.id = ? AND other.mb_artist_id IS NOT NULL
         LIMIT 1",
    )
    .bind(artist)
    .fetch_optional(db)
    .await
}

/// Artists like `artists`, as recommendations last learned from
/// ListenBrainz.
async fn similar_known(db: &SqlitePool, artists: &[Uuid]) -> sqlx::Result<Vec<Uuid>> {
    if artists.is_empty() {
        return Ok(Vec::new());
    }
    let mut query = sqlx::QueryBuilder::new(
        "SELECT DISTINCT similar_mbid FROM similar_artist WHERE artist_mbid IN (",
    );
    let mut ids = query.separated(", ");
    for id in artists {
        ids.push_bind(*id);
    }
    query.push(")");
    query.build_query_scalar().fetch_all(db).await
}

/// The catalog IDs of the artists with these MusicBrainz IDs.
async fn catalog_artists_of(db: &SqlitePool, artists: &[Uuid]) -> sqlx::Result<Vec<Uuid>> {
    if artists.is_empty() {
        return Ok(Vec::new());
    }
    let mut query = sqlx::QueryBuilder::new("SELECT id FROM artist WHERE mb_artist_id IN (");
    let mut ids = query.separated(", ");
    for id in artists {
        ids.push_bind(*id);
    }
    query.push(")");
    query.build_query_scalar().fetch_all(db).await
}

/// Which of `tracks` can be played, each as the song it is: those with
/// audio, and, where the server can stream, those with a MusicBrainz
/// recording to stream by.
async fn playable_tracks(
    db: &SqlitePool,
    tracks: &[Uuid],
    streaming: bool,
) -> sqlx::Result<HashMap<Uuid, Song>> {
    if tracks.is_empty() {
        return Ok(HashMap::new());
    }
    let mut query = sqlx::QueryBuilder::new(
        "SELECT t.id FROM track t
         WHERE (EXISTS (SELECT 1 FROM rendition r WHERE r.track_id = t.id) OR (",
    );
    query.push_bind(streaming);
    query.push(" AND t.mb_recording_id IS NOT NULL)) AND t.id IN (");
    let mut ids = query.separated(", ");
    for id in tracks {
        ids.push_bind(*id);
    }
    query.push(")");
    let playable: Vec<Uuid> = query.build_query_scalar().fetch_all(db).await?;
    track_songs(db, &playable).await
}

/// Each of `tracks` the catalog has, as the song it is.
async fn track_songs(db: &SqlitePool, tracks: &[Uuid]) -> sqlx::Result<HashMap<Uuid, Song>> {
    if tracks.is_empty() {
        return Ok(HashMap::new());
    }
    let mut query = sqlx::QueryBuilder::new(
        "SELECT t.id, t.mb_recording_id, t.title, t.duration_ms,
                COALESCE(a.mb_artist_id, a.id)
         FROM track t
         LEFT JOIN track_artist c ON c.track_id = t.id
         LEFT JOIN artist a ON a.id = c.artist_id
         WHERE t.id IN (",
    );
    let mut ids = query.separated(", ");
    for id in tracks {
        ids.push_bind(*id);
    }
    query.push(")");
    type Row = (Uuid, Option<Uuid>, String, Option<i64>, Option<Uuid>);
    let rows: Vec<Row> = query.build_query_as().fetch_all(db).await?;
    let mut songs: HashMap<Uuid, Song> = HashMap::new();
    for (track, recording, title, length_ms, artist) in rows {
        let song = songs.entry(track).or_insert_with(|| Song {
            track: Some(track),
            recording,
            title,
            artists: Vec::new(),
            length_ms: length_ms.and_then(|ms| u64::try_from(ms).ok()),
        });
        song.artists.extend(artist);
    }
    Ok(songs)
}

/// The account's own songs by `artists` (catalog IDs): on albums in their
/// library, or among their favorites, and playable. Only the account's
/// own, so a station never shows what someone else listens to.
async fn library_songs(
    db: &SqlitePool,
    account: Uuid,
    artists: &[Uuid],
    streaming: bool,
) -> sqlx::Result<Vec<Candidate>> {
    if artists.is_empty() {
        return Ok(Vec::new());
    }
    let mut query = sqlx::QueryBuilder::new(
        "SELECT t.id, COALESCE(a.mb_artist_id, a.id)
         FROM track t
         JOIN track_artist c ON c.track_id = t.id AND c.position = 0
         JOIN artist a ON a.id = c.artist_id
         WHERE (EXISTS (SELECT 1 FROM album_track at
                        JOIN library_album l ON l.album_id = at.album_id
                        WHERE at.track_id = t.id AND l.account_id = ",
    );
    query.push_bind(account);
    query.push(
        ") OR EXISTS (SELECT 1 FROM favorite_track f
                      WHERE f.track_id = t.id AND f.account_id = ",
    );
    query.push_bind(account);
    query.push(")) AND (EXISTS (SELECT 1 FROM rendition r WHERE r.track_id = t.id) OR (");
    query.push_bind(streaming);
    query.push(" AND t.mb_recording_id IS NOT NULL)) AND c.artist_id IN (");
    let mut ids = query.separated(", ");
    for id in artists {
        ids.push_bind(*id);
    }
    query.push(")");
    let rows: Vec<(Uuid, Uuid)> = query.build_query_as().fetch_all(db).await?;
    let tracks: Vec<Uuid> = rows.iter().map(|(track, _)| *track).collect();
    let mut songs = track_songs(db, &tracks).await?;
    Ok(rows
        .into_iter()
        .filter_map(|(id, artist)| {
            let song = songs.remove(&id)?;
            (!is_another_take(&song.title, None)).then_some(Candidate {
                choice: Choice::Track(id),
                artist,
                song,
            })
        })
        .collect())
}

/// Shuffles cheaply, seeded from the system's randomness, so each batch of
/// a station comes out differently.
struct Shuffler(u64);

impl Shuffler {
    fn new() -> Self {
        let mut seed = [0u8; 8];
        if getrandom::fill(&mut seed).is_err() {
            seed = unix_ms().to_le_bytes();
        }
        Self(u64::from_le_bytes(seed) | 1)
    }

    fn next(&mut self) -> u64 {
        // xorshift64*
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        self.0.wrapping_mul(0x2545_f491_4f6c_dd1d)
    }

    fn below(&mut self, bound: usize) -> usize {
        (self.next() % bound as u64) as usize
    }

    fn shuffle<T>(&mut self, items: &mut [T]) {
        for at in (1..items.len()).rev() {
            let other = self.below(at + 1);
            items.swap(at, other);
        }
    }

    /// Swaps some neighbors: mostly in order, never the same order.
    fn nudge<T>(&mut self, items: &mut [T]) {
        for at in 1..items.len() {
            if self.below(3) == 0 {
                items.swap(at - 1, at);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn other_takes_are_told_by_their_titles_and_releases() {
        for title in [
            "Bone Machine (live From Red Rocks Amphitheatre)",
            "Pyramid Song (Zeds Dead remix)",
            "Fitter Happier < Finished Mix Without Segue >",
            "Creep - Acoustic Version",
            "Song [Demo]",
        ] {
            assert!(is_another_take(title, None), "{title}");
        }
        for title in [
            "High and Dry",
            "Live Forever",
            "The Remixer's Lament",
            "Bitter Sweet Symphony",
            "Everything In Its Right Place",
        ] {
            assert!(!is_another_take(title, None), "{title}");
        }
        assert!(is_another_take(
            "Mysterious Ways",
            Some("2010-09-26: Anoeta 2010")
        ));
        assert!(!is_another_take("Mysterious Ways", Some("Achtung Baby")));
    }

    /// A recording `id` of `title` by `artist`, `length_ms` long.
    fn recording(id: u128, title: &str, artist: u128, length_ms: u64) -> Song {
        Song {
            track: None,
            recording: Some(Uuid::from_u128(id)),
            title: title.to_owned(),
            artists: vec![Uuid::from_u128(artist)],
            length_ms: Some(length_ms),
        }
    }

    fn candidate_of(artist: u128, song: Song) -> Candidate {
        Candidate {
            choice: Choice::Track(song.track.unwrap_or_else(Uuid::now_v7)),
            artist: Uuid::from_u128(artist),
            song,
        }
    }

    /// A track of its own, by no one known.
    fn candidate(artist: u128, title: &str) -> Candidate {
        let song = Song {
            track: Some(Uuid::now_v7()),
            title: title.to_owned(),
            ..Song::default()
        };
        candidate_of(artist, song)
    }

    fn titles(chosen: &[Candidate]) -> Vec<&str> {
        chosen.iter().map(|c| c.song.title.as_str()).collect()
    }

    #[test]
    fn a_mix_takes_turns_and_keeps_artists_apart() {
        let listenbrainz = vec![
            VecDeque::from([candidate(1, "a1"), candidate(1, "a2"), candidate(1, "a3")]),
            VecDeque::from([candidate(2, "b1"), candidate(2, "b2")]),
        ];
        let library = vec![VecDeque::from([candidate(3, "c1"), candidate(3, "c2")])];
        let chosen = mix(listenbrainz, library, Heard::default(), 10, 2);
        let artists: Vec<u128> = chosen.iter().map(|c| c.artist.as_u128()).collect();
        // Every third from the library.
        assert_eq!(artists[2], 3);
        // Never the same artist twice running, and at most two of each.
        assert!(
            artists.windows(2).all(|pair| pair[0] != pair[1]),
            "{artists:?}"
        );
        for artist in [1, 2, 3] {
            assert!(artists.iter().filter(|a| **a == artist).count() <= 2);
        }
    }

    #[test]
    fn the_same_song_is_played_once() {
        let listenbrainz = vec![
            VecDeque::from([candidate_of(1, recording(10, "Song", 1, 200_000))]),
            VecDeque::from([
                candidate_of(2, recording(10, "Song", 1, 200_000)),
                candidate(2, "Other"),
            ]),
        ];
        let chosen = mix(listenbrainz, Vec::new(), Heard::default(), 10, 2);
        assert_eq!(titles(&chosen), ["Song", "Other"]);
    }

    #[test]
    fn a_song_heard_already_is_not_played_again() {
        let listenbrainz = vec![
            VecDeque::from([
                candidate_of(1, recording(11, "Song", 1, 200_400)),
                candidate(1, "Next"),
            ]),
            VecDeque::from([candidate(2, "Other")]),
        ];
        let heard = Heard::new(vec![recording(10, "Song", 1, 200_000)], HashMap::new());
        let chosen = mix(listenbrainz, Vec::new(), heard, 10, 2);
        assert_eq!(titles(&chosen), ["Next", "Other"]);
    }

    #[test]
    fn one_song_is_told_by_its_recording_its_isrc_or_its_length() {
        const LOST_SKY: u128 = 100;
        let isrcs = HashMap::from([
            (Uuid::from_u128(1), vec!["GB2LD1700406".to_owned()]),
            (Uuid::from_u128(2), vec!["GB2LD1700406".to_owned()]),
            (Uuid::from_u128(3), vec!["XX0000000001".to_owned()]),
            (Uuid::from_u128(4), Vec::new()),
        ]);
        let lost = recording(1, "Lost", LOST_SKY, 157_192);
        // The same recording, whatever else.
        assert!(lost.same_as(&recording(1, "Lost (2021)", 0, 0), &isrcs));
        // One ISRC: one song, whoever is credited and however long.
        assert!(lost.same_as(&recording(2, "lost ", 7, 150_000), &isrcs));
        // Other ISRCs: two songs, however alike.
        assert!(!lost.same_as(&recording(3, "Lost", LOST_SKY, 157_192), &isrcs));
        // Without an ISRC on one side: an artist in common and the length.
        assert!(lost.same_as(&recording(4, "Lost", LOST_SKY, 157_500), &isrcs));
        let file = Song {
            track: Some(Uuid::from_u128(50)),
            recording: None,
            title: "Lost".to_owned(),
            artists: vec![Uuid::from_u128(7), Uuid::from_u128(LOST_SKY)],
            length_ms: Some(157_900),
        };
        assert!(lost.same_as(&file, &isrcs));
        for other in [
            Song {
                length_ms: Some(159_500),
                ..file.clone()
            },
            Song {
                length_ms: None,
                ..file.clone()
            },
            Song {
                artists: vec![Uuid::from_u128(7)],
                ..file.clone()
            },
            Song {
                title: "Found".to_owned(),
                ..file.clone()
            },
        ] {
            assert!(!lost.same_as(&other, &isrcs), "{other:?}");
        }
    }

    #[test]
    fn isrcs_are_wanted_only_where_a_title_comes_twice() {
        let heard = [recording(1, "Lost", 1, 157_192), recording(2, "Home", 1, 1)];
        let track = Song {
            track: Some(Uuid::from_u128(9)),
            recording: Some(Uuid::from_u128(8)),
            title: "Intro".to_owned(),
            ..Song::default()
        };
        let candidates = [
            recording(3, "lost", 2, 157_191),
            recording(4, "Elsewhere", 1, 1),
            // The same track from ListenBrainz and from the library.
            track.clone(),
            track,
            // Two songs of one name in one batch.
            recording(5, "Dreams", 1, 1),
            recording(6, "Dreams", 2, 1),
        ];
        let wanted = needing_isrcs(&heard, candidates.iter());
        let ids: Vec<u128> = wanted.iter().map(|id| id.as_u128()).collect();
        assert_eq!(ids, [1, 3, 5, 6]);
    }
}
