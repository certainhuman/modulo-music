//! Where a fetched track goes when it is saved into the music folder, and
//! the tags it is given there: the catalog's own account of it, so that the
//! file says what it is to the scan, and to any other player that reads the
//! folder.

use modulo_core::tags::{MusicBrainzIds, TagsToWrite};
use sqlx::SqlitePool;
use uuid::Uuid;

/// A name is cut to this many characters, well inside what file systems
/// allow even with the rest of the path.
const LONGEST_NAME: usize = 120;

/// What the catalog says about a track, as far as filing it goes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Filing {
    pub title: String,
    pub artist: Credit,
    pub recording: Option<Uuid>,
    pub album: Option<FiledAlbum>,
}

/// An artist credit as written, such as "Simon & Garfunkel", and the
/// artist's MusicBrainz ID when the credit names exactly one.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Credit {
    pub name: String,
    pub only_id: Option<Uuid>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FiledAlbum {
    pub title: String,
    pub artist: Credit,
    pub release_group: Option<Uuid>,
    /// As MusicBrainz gives it: YYYY, YYYY-MM or YYYY-MM-DD.
    pub date: Option<String>,
    pub disc: u32,
    /// How many discs the album has.
    pub discs: u32,
    pub position: u32,
}

/// The track's filing, or `None` if it is not in the catalog.
///
/// A track can be on several albums. It is filed under one that someone has
/// in their library, else a studio album over a single or compilation, else
/// the earliest.
pub async fn filing_of(db: &SqlitePool, track: Uuid) -> sqlx::Result<Option<Filing>> {
    let Some((title, recording)): Option<(String, Option<Uuid>)> =
        sqlx::query_as("SELECT title, mb_recording_id FROM track WHERE id = ?")
            .bind(track)
            .fetch_optional(db)
            .await?
    else {
        return Ok(None);
    };
    let artist = credit(
        sqlx::query_as(
            "SELECT ta.credited_name, ta.join_phrase, ar.mb_artist_id
             FROM track_artist ta JOIN artist ar ON ar.id = ta.artist_id
             WHERE ta.track_id = ? ORDER BY ta.position",
        )
        .bind(track)
        .fetch_all(db)
        .await?,
    );

    type AlbumRow = (Uuid, String, Option<Uuid>, Option<String>, i64, i64, i64);
    let album: Option<AlbumRow> = sqlx::query_as(
        "SELECT a.id, a.title, a.mb_release_group_id, a.first_release_date, at.disc,
                at.position,
                (SELECT MAX(other.disc) FROM album_track other WHERE other.album_id = a.id)
         FROM album_track at JOIN album a ON a.id = at.album_id
         WHERE at.track_id = ?
         ORDER BY EXISTS (SELECT 1 FROM library_album la WHERE la.album_id = a.id) DESC,
                  COALESCE(a.kind = 'Album', 0) DESC,
                  a.first_release_date IS NULL, a.first_release_date, a.id
         LIMIT 1",
    )
    .bind(track)
    .fetch_optional(db)
    .await?;
    let album = match album {
        Some((id, title, release_group, date, disc, position, discs)) => {
            let artist = credit(
                sqlx::query_as(
                    "SELECT aa.credited_name, aa.join_phrase, ar.mb_artist_id
                     FROM album_artist aa JOIN artist ar ON ar.id = aa.artist_id
                     WHERE aa.album_id = ? ORDER BY aa.position",
                )
                .bind(id)
                .fetch_all(db)
                .await?,
            );
            let number = |n: i64| u32::try_from(n).unwrap_or(0);
            Some(FiledAlbum {
                title,
                artist,
                release_group,
                date,
                disc: number(disc),
                discs: number(discs),
                position: number(position),
            })
        }
        None => None,
    };

    Ok(Some(Filing {
        title,
        artist,
        recording,
        album,
    }))
}

fn credit(rows: Vec<(String, String, Option<Uuid>)>) -> Credit {
    let name = rows
        .iter()
        .flat_map(|(name, join, _)| [name.as_str(), join.as_str()])
        .collect::<String>()
        .trim()
        .to_owned();
    let only_id = match rows.as_slice() {
        [(_, _, id)] => *id,
        _ => None,
    };
    Credit { name, only_id }
}

impl Filing {
    /// The file's path in the music folder, with forward slashes:
    /// `Artist/Album/01 Title.opus`, `Artist/Album/2-01 Title.opus` on an
    /// album of several discs, or `Artist/Title.opus` for a track on no
    /// album.
    pub fn path(&self, extension: &str) -> String {
        let title = safe_name(&self.title, "Untitled");
        match &self.album {
            Some(album) => {
                let disc = if album.discs > 1 {
                    format!("{}-", album.disc)
                } else {
                    String::new()
                };
                format!(
                    "{}/{}/{disc}{:02} {title}.{extension}",
                    safe_name(&album.artist.name, "Unknown Artist"),
                    safe_name(&album.title, "Unknown Album"),
                    album.position,
                )
            }
            None => format!(
                "{}/{title}.{extension}",
                safe_name(&self.artist.name, "Unknown Artist")
            ),
        }
    }

    pub fn tags(&self) -> TagsToWrite {
        let album = self.album.as_ref();
        TagsToWrite {
            title: self.title.clone(),
            artist: self.artist.name.clone(),
            album: album.map(|album| album.title.clone()),
            album_artist: album.map(|album| album.artist.name.clone()),
            track_number: album.map(|album| album.position),
            disc_number: album.map(|album| album.disc),
            date: album.and_then(|album| album.date.clone()),
            musicbrainz: MusicBrainzIds {
                recording: self.recording,
                release_group: album.and_then(|album| album.release_group),
                artist: self.artist.only_id,
                album_artist: album.and_then(|album| album.artist.only_id),
            },
        }
    }
}

/// `text` as one file or folder name that every common file system takes:
/// without the characters Windows forbids, not hidden, not ending in a dot
/// or space, and not one of the names Windows keeps for devices.
fn safe_name(text: &str, fallback: &str) -> String {
    let replaced: String = text
        .chars()
        .map(|c| match c {
            '<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*' => '_',
            c if c.is_control() => '_',
            c => c,
        })
        .take(LONGEST_NAME)
        .collect();
    let name = replaced
        .trim()
        .trim_start_matches('.')
        .trim_end_matches(['.', ' '])
        .trim();
    if name.is_empty() {
        return fallback.to_owned();
    }
    let stem = name
        .split('.')
        .next()
        .unwrap_or_default()
        .to_ascii_uppercase();
    let reserved = matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
        || (stem.len() == 4
            && (stem.starts_with("COM") || stem.starts_with("LPT"))
            && stem.as_bytes()[3].is_ascii_digit());
    if reserved {
        format!("{name}_")
    } else {
        name.to_owned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn credit(name: &str) -> Credit {
        Credit {
            name: name.to_owned(),
            only_id: None,
        }
    }

    fn on_album(discs: u32) -> Filing {
        Filing {
            title: "Airbag".to_owned(),
            artist: credit("Radiohead"),
            recording: None,
            album: Some(FiledAlbum {
                title: "OK Computer".to_owned(),
                artist: credit("Radiohead"),
                release_group: None,
                date: Some("1997-05-21".to_owned()),
                disc: discs,
                discs,
                position: 1,
            }),
        }
    }

    #[test]
    fn a_track_is_filed_under_its_album_artist_and_album() {
        assert_eq!(
            on_album(1).path("opus"),
            "Radiohead/OK Computer/01 Airbag.opus"
        );
        assert_eq!(
            on_album(2).path("flac"),
            "Radiohead/OK Computer/2-01 Airbag.flac"
        );
        let single = Filing {
            album: None,
            ..on_album(1)
        };
        assert_eq!(single.path("m4a"), "Radiohead/Airbag.m4a");
    }

    #[test]
    fn names_are_made_safe_for_every_file_system() {
        assert_eq!(safe_name("AC/DC", "x"), "AC_DC");
        assert_eq!(
            safe_name("What? Why: \"Now\" <*>", "x"),
            "What_ Why_ _Now_ ___"
        );
        assert_eq!(
            safe_name("...And Justice for All...", "x"),
            "And Justice for All"
        );
        assert_eq!(safe_name("  ", "Unknown Artist"), "Unknown Artist");
        assert_eq!(safe_name("Con", "x"), "Con_");
        assert_eq!(safe_name("com1.live", "x"), "com1.live_");
        assert_eq!(safe_name("Common", "x"), "Common");
        assert_eq!(safe_name("tab\there", "x"), "tab_here");
        assert_eq!(safe_name(&"a".repeat(300), "x").len(), LONGEST_NAME);
    }

    #[test]
    fn tags_carry_the_catalog_s_account_of_the_track() {
        let mut filing = on_album(1);
        filing.recording = Some(Uuid::from_u128(1));
        filing.artist.only_id = Some(Uuid::from_u128(2));
        let tags = filing.tags();
        assert_eq!(tags.title, "Airbag");
        assert_eq!(tags.album.as_deref(), Some("OK Computer"));
        assert_eq!(tags.track_number, Some(1));
        assert_eq!(tags.date.as_deref(), Some("1997-05-21"));
        assert_eq!(tags.musicbrainz.recording, Some(Uuid::from_u128(1)));
        assert_eq!(tags.musicbrainz.artist, Some(Uuid::from_u128(2)));
        assert_eq!(tags.musicbrainz.album_artist, None);
    }
}
