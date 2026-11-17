//! Telling torrents apart by their info hash, which is how qBittorrent names
//! them: the SHA-1 of the bencoded `info` dictionary in a `.torrent` file, or
//! the `btih` in a magnet link.

use sha1::{Digest, Sha1};

/// The info hash of a `.torrent` file, as 40 lower-case hex digits. `None`
/// if the file is not a torrent.
pub fn info_hash(torrent: &[u8]) -> Option<String> {
    let (start, end) = info_span(torrent)?;
    let digest = Sha1::digest(&torrent[start..end]);
    Some(hex(&digest))
}

/// The info hash in a magnet link, as 40 lower-case hex digits.
pub fn magnet_hash(magnet: &str) -> Option<String> {
    let query = magnet.strip_prefix("magnet:?")?;
    query.split('&').find_map(|pair| {
        let (key, value) = pair.split_once('=')?;
        if key != "xt" {
            return None;
        }
        let hash = value.strip_prefix("urn:btih:")?;
        match hash.len() {
            40 if hash.bytes().all(|byte| byte.is_ascii_hexdigit()) => {
                Some(hash.to_ascii_lowercase())
            }
            32 => base32(hash).map(|bytes| hex(&bytes)),
            _ => None,
        }
    })
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

/// Decodes the 32-character base32 form of a 20-byte hash.
fn base32(text: &str) -> Option<Vec<u8>> {
    let mut bits: u64 = 0;
    let mut count = 0;
    let mut bytes = Vec::with_capacity(20);
    for character in text.bytes() {
        let value = match character.to_ascii_uppercase() {
            letter @ b'A'..=b'Z' => letter - b'A',
            digit @ b'2'..=b'7' => digit - b'2' + 26,
            _ => return None,
        };
        bits = (bits << 5) | u64::from(value);
        count += 5;
        if count >= 8 {
            count -= 8;
            bytes.push((bits >> count) as u8);
            bits &= (1 << count) - 1;
        }
    }
    (bytes.len() == 20).then_some(bytes)
}

/// Where the value of the top-level `info` key starts and ends.
fn info_span(data: &[u8]) -> Option<(usize, usize)> {
    if data.first() != Some(&b'd') {
        return None;
    }
    let mut at = 1;
    while data.get(at)? != &b'e' {
        let (key, after_key) = string(data, at)?;
        let value_end = skip(data, after_key, 0)?;
        if key == b"info" {
            return Some((after_key, value_end));
        }
        at = value_end;
    }
    None
}

/// A bencoded string at `at`: its bytes and where it ends.
fn string(data: &[u8], at: usize) -> Option<(&[u8], usize)> {
    let colon = at + data.get(at..)?.iter().position(|&byte| byte == b':')?;
    let length: usize = std::str::from_utf8(&data[at..colon]).ok()?.parse().ok()?;
    let start = colon + 1;
    let end = start.checked_add(length)?;
    Some((data.get(start..end)?, end))
}

/// Where the bencoded value at `at` ends.
fn skip(data: &[u8], at: usize, depth: usize) -> Option<usize> {
    // Nothing legitimate nests this deep; a crafted file must not exhaust
    // the stack.
    if depth > 64 {
        return None;
    }
    match data.get(at)? {
        b'i' => Some(at + data.get(at..)?.iter().position(|&byte| byte == b'e')? + 1),
        b'l' | b'd' => {
            let mut next = at + 1;
            while data.get(next)? != &b'e' {
                next = skip(data, next, depth + 1)?;
            }
            Some(next + 1)
        }
        b'0'..=b'9' => string(data, at).map(|(_, end)| end),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_hash_is_of_the_info_dictionary_alone() {
        let info = b"d6:lengthi12e4:name8:song.mp312:piece lengthi16384e6:pieces0:e";
        let mut torrent = b"d8:announce14:http://tracker4:info".to_vec();
        torrent.extend_from_slice(info);
        torrent.extend_from_slice(b"7:comment5:hello");
        torrent.push(b'e');

        assert_eq!(info_hash(&torrent), Some(hex(&Sha1::digest(info))));
        assert_eq!(info_hash(b"not a torrent"), None);
        assert_eq!(info_hash(b"d4:info"), None);
    }

    #[test]
    fn magnets_give_their_hash_in_either_form() {
        let hex_form = "magnet:?xt=urn:btih:C12FE1C06BBA254A9DC9F519B335AA7C1367A88A&dn=Album";
        assert_eq!(
            magnet_hash(hex_form).as_deref(),
            Some("c12fe1c06bba254a9dc9f519b335aa7c1367a88a")
        );
        // The same hash in base32.
        let base32_form = "magnet:?dn=Album&xt=urn:btih:YEX6DQDLXISUVHOJ6UM3GNNKPQJWPKEK";
        assert_eq!(
            magnet_hash(base32_form).as_deref(),
            Some("c12fe1c06bba254a9dc9f519b335aa7c1367a88a")
        );
        assert_eq!(magnet_hash("https://example.org/a.torrent"), None);
    }
}
