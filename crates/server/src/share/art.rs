//! Pictures of shared things: a cover as a JPEG, which every site that shows
//! a preview reads; a playlist's covers four to a square; and the colors a
//! page and a card take from a cover.

use std::collections::HashMap;
use std::io::Cursor;
use std::sync::Mutex;

use image::imageops::FilterType;
use image::{DynamicImage, ImageFormat, RgbImage};

use super::Cover;
use crate::art::{Art, Size};

/// The colors a page and a card take from a cover, as CSS hex colors.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Colors {
    /// The top of a page, behind the cover: dark enough for white text.
    pub tint: String,
    /// The play button and what is playing: light enough for dark text.
    pub accent: String,
    /// The edge of a card in Discord and the browser's color: between.
    pub card: String,
}

impl Colors {
    /// Modulo's own, for something with no cover.
    pub fn plain() -> Self {
        Self {
            tint: "#2b2416".to_owned(),
            accent: "#f2b544".to_owned(),
            card: "#f2b544".to_owned(),
        }
    }

    /// The card's color as Discord takes it: a number.
    pub fn card_number(&self) -> u32 {
        u32::from_str_radix(self.card.trim_start_matches('#'), 16).unwrap_or(0xf2b544)
    }
}

/// The colors of a cover: its most colorful hue, weighted away from what is
/// nearly black, white or grey, at lightnesses that read well.
pub fn colors_of(image: &DynamicImage) -> Colors {
    let small = image.thumbnail_exact(24, 24).to_rgb8();
    let (mut r, mut g, mut b, mut weight) = (0.0, 0.0, 0.0, 0.0);
    for pixel in small.pixels() {
        let [pr, pg, pb] = pixel.0.map(|c| f64::from(c) / 255.0);
        let (_, s, l) = hsl(pr, pg, pb);
        let w = s * (1.0 - (l - 0.5).abs() * 1.6) + 0.02;
        r += pr * w;
        g += pg * w;
        b += pb * w;
        weight += w;
    }
    let (h, s, _) = hsl(r / weight, g / weight, b / weight);
    Colors {
        tint: hex(h, s.min(0.55), 0.19),
        accent: hex(h, s.max(0.6), 0.70),
        card: hex(h, s.max(0.6), 0.62),
    }
}

/// Hue in degrees, saturation and lightness, from RGB in 0..=1.
fn hsl(r: f64, g: f64, b: f64) -> (f64, f64, f64) {
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let l = (max + min) / 2.0;
    if (max - min).abs() < f64::EPSILON {
        return (0.0, 0.0, l);
    }
    let d = max - min;
    let s = if l > 0.5 {
        d / (2.0 - max - min)
    } else {
        d / (max + min)
    };
    let h = if max == r {
        (g - b) / d + if g < b { 6.0 } else { 0.0 }
    } else if max == g {
        (b - r) / d + 2.0
    } else {
        (r - g) / d + 4.0
    };
    (h * 60.0, s, l)
}

fn hex(h: f64, s: f64, l: f64) -> String {
    let channel = |n: f64| {
        let k = (n + h / 30.0) % 12.0;
        let a = s * l.min(1.0 - l);
        let value = l - a * (k - 3.0).min(9.0 - k).clamp(-1.0, 1.0);
        (value * 255.0).round().clamp(0.0, 255.0) as u8
    };
    format!(
        "#{:02x}{:02x}{:02x}",
        channel(0.0),
        channel(8.0),
        channel(4.0)
    )
}

/// `image` as a square JPEG `size` wide.
pub fn jpeg(image: &DynamicImage, size: u32) -> Vec<u8> {
    let square = if image.width() == size && image.height() == size {
        image.clone()
    } else {
        image.resize_to_fill(size, size, FilterType::Lanczos3)
    };
    let mut out = Cursor::new(Vec::new());
    // Encoding to memory fails only when the encoder cannot take the
    // picture at all, which RGB never is.
    let _ = DynamicImage::ImageRgb8(square.to_rgb8()).write_to(&mut out, ImageFormat::Jpeg);
    out.into_inner()
}

/// The picture of `cover`, decoded; a mosaic put together.
pub async fn load(art: &Art, cover: &Cover, size: Size) -> Option<DynamicImage> {
    match cover {
        Cover::None => None,
        Cover::Album(_) | Cover::ReleaseGroup(_) => one(art, cover, size).await,
        Cover::Mosaic(covers) => {
            let mut tiles = Vec::new();
            for cover in covers.iter().take(4) {
                if let Some(tile) = one(art, cover, Size::Medium).await {
                    tiles.push(tile);
                }
            }
            match tiles.len() {
                0 => None,
                1..=3 => tiles.into_iter().next(),
                _ => Some(
                    tokio::task::spawn_blocking(move || mosaic(&tiles))
                        .await
                        .ok()?,
                ),
            }
        }
    }
}

async fn one(art: &Art, cover: &Cover, size: Size) -> Option<DynamicImage> {
    let picture = match cover {
        Cover::Album(id) => art.album(*id, size).await,
        Cover::ReleaseGroup(id) => art.release_group(*id, size).await,
        Cover::Mosaic(_) | Cover::None => return None,
    };
    let picture = match picture {
        Ok(Some(picture)) => picture,
        Ok(None) => return None,
        Err(error) => {
            tracing::debug!(%error, "no cover for a share link");
            return None;
        }
    };
    tokio::task::spawn_blocking(move || image::open(&picture.path).ok())
        .await
        .ok()
        .flatten()
}

/// Four covers, two to a side.
fn mosaic(tiles: &[DynamicImage]) -> DynamicImage {
    const TILE: u32 = 500;
    let mut out = RgbImage::new(TILE * 2, TILE * 2);
    for (i, tile) in tiles.iter().take(4).enumerate() {
        let tile = tile
            .resize_to_fill(TILE, TILE, FilterType::Lanczos3)
            .to_rgb8();
        let (x, y) = ((i as u32 % 2) * TILE, (i as u32 / 2) * TILE);
        image::imageops::replace(&mut out, &tile, i64::from(x), i64::from(y));
    }
    DynamicImage::ImageRgb8(out)
}

/// Colors already worked out, by cover, so a page does not decode its
/// cover each time it is opened; `None` for a cover with no picture.
#[derive(Default)]
pub struct ColorCache(Mutex<HashMap<Cover, Option<Colors>>>);

/// Covers whose colors are remembered at most.
const MOST_COLORS: usize = 2_000;

impl ColorCache {
    pub fn get(&self, cover: &Cover) -> Option<Option<Colors>> {
        self.lock().get(cover).cloned()
    }

    pub fn put(&self, cover: Cover, colors: Option<Colors>) {
        let mut cache = self.lock();
        if cache.len() >= MOST_COLORS {
            cache.clear();
        }
        cache.insert(cover, colors);
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<Cover, Option<Colors>>> {
        self.0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{GenericImageView, Rgb};

    #[test]
    fn a_cover_gives_its_hue_at_readable_lightness() {
        // Mostly a strong blue, with black and white about.
        let mut img = RgbImage::from_pixel(60, 60, Rgb([20, 60, 220]));
        for x in 0..20 {
            for y in 0..60 {
                img.put_pixel(x, y, Rgb([0, 0, 0]));
                img.put_pixel(59 - x, y, Rgb([255, 255, 255]));
            }
        }
        let colors = colors_of(&DynamicImage::ImageRgb8(img));
        let rgb = |hex: &str| {
            let n = u32::from_str_radix(&hex[1..], 16).unwrap();
            ((n >> 16) as u8, (n >> 8) as u8, n as u8)
        };
        let (r, g, b) = rgb(&colors.accent);
        assert!(b > r && b > g, "accent {} is not blue", colors.accent);
        let (r, g, b) = rgb(&colors.tint);
        assert!(
            r < 80 && g < 80 && b < 120,
            "tint {} is not dark",
            colors.tint
        );
    }

    #[test]
    fn a_grey_cover_still_gives_colors() {
        let colors = colors_of(&DynamicImage::ImageRgb8(RgbImage::from_pixel(
            8,
            8,
            Rgb([128, 128, 128]),
        )));
        assert!(colors.card.starts_with('#') && colors.card.len() == 7);
    }

    #[test]
    fn covers_come_out_as_square_jpegs() {
        let img = DynamicImage::ImageRgb8(RgbImage::from_pixel(300, 200, Rgb([10, 200, 30])));
        let bytes = jpeg(&img, 100);
        let back = image::load_from_memory(&bytes).unwrap();
        assert_eq!(back.dimensions(), (100, 100));
        assert_eq!(&bytes[..3], &[0xff, 0xd8, 0xff]);
    }
}
