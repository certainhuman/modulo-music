//! An album's own picture made to fit the size asked for, as the Cover Art
//! Archive's thumbnails are: averaged down, so that thin lines survive as
//! fainter ones rather than vanishing, and cropped to its centre square
//! when the rest is bars of one plain colour, as the thumbnail of a video
//! made from an album cover often is.

use std::io::Cursor;
use std::ops::Range;

use image::codecs::jpeg::JpegEncoder;
use image::codecs::png::PngEncoder;
use image::imageops::FilterType;
use image::metadata::Orientation;
use image::{
    DynamicImage, ExtendedColorType, GenericImageView, ImageDecoder, ImageEncoder, ImageFormat,
    ImageReader,
};

/// How far into the bars lossy compression smears the picture beside
/// them, in pixels: colour kept at half resolution, in blocks of 16, does
/// up to about this far. That much of each bar is not judged.
const BAR_SMEAR: u32 = 16;
/// How far apart two pixels of a plain bar can be, in any channel.
const BAR_SPREAD: u8 = 8;
/// High enough that thin lines stay crisp. Colour is kept at full
/// resolution too.
const JPEG_QUALITY: u8 = 90;

/// A picture made smaller.
pub(super) struct Resized {
    pub data: Vec<u8>,
    pub mime_type: &'static str,
}

/// The picture in `data` made to fit inside a square `px` wide, or `None`
/// when it is best sent as it is: it fits already and has no bars to crop,
/// or it is a kind that may move.
pub(super) fn fit(data: &[u8], px: u32) -> Result<Option<Resized>, String> {
    let reader = || {
        ImageReader::new(Cursor::new(data))
            .with_guessed_format()
            .map_err(|error| error.to_string())
    };
    match reader()?.format() {
        Some(ImageFormat::Jpeg | ImageFormat::Png | ImageFormat::WebP) => {}
        _ => return Ok(None),
    }
    let (width, height) = reader()?
        .into_dimensions()
        .map_err(|error| error.to_string())?;
    if width.max(height) <= px && bar_width(width, height).is_none() {
        return Ok(None);
    }

    let mut decoder = reader()?
        .into_decoder()
        .map_err(|error| error.to_string())?;
    let orientation = decoder.orientation().unwrap_or(Orientation::NoTransforms);
    // Only a profile for RGB still fits once the picture is RGB.
    let profile = decoder
        .icc_profile()
        .ok()
        .flatten()
        .filter(|profile| profile.get(16..20) == Some(b"RGB "));
    let mut image = DynamicImage::from_decoder(decoder).map_err(|error| error.to_string())?;
    image.apply_orientation(orientation);

    let square = centre_square(&image);
    if let Some((x, y, side)) = square {
        image = image.crop_imm(x, y, side, side);
    }
    if image.width().max(image.height()) > px {
        image = image.resize(px, px, FilterType::Lanczos3);
    } else if square.is_none() {
        return Ok(None);
    }
    encode(&image, profile).map(Some)
}

/// How wide the bars beside a centred square would be, if wide enough to
/// tell whether they are plain.
fn bar_width(width: u32, height: u32) -> Option<u32> {
    let bar = (width.max(height) - width.min(height)) / 2;
    (bar > BAR_SMEAR).then_some(bar)
}

/// Where the centre square of `image` is, as left, top and side, when what
/// is beside it along its longer side is two plain bars.
fn centre_square(image: &DynamicImage) -> Option<(u32, u32, u32)> {
    let (width, height) = image.dimensions();
    let start = bar_width(width, height)?;
    let side = width.min(height);
    let long = width.max(height);
    let bars = [0..start - BAR_SMEAR, start + side + BAR_SMEAR..long];
    let wide = width > height;
    let plain = bars.into_iter().all(|bar| {
        if wide {
            is_plain(image, bar, 0..height)
        } else {
            is_plain(image, 0..width, bar)
        }
    });
    match (plain, wide) {
        (false, _) => None,
        (true, true) => Some((start, 0, side)),
        (true, false) => Some((0, start, side)),
    }
}

/// Whether the pixels of `image` in columns `xs` and rows `ys` are all
/// about one colour.
fn is_plain(image: &DynamicImage, xs: Range<u32>, ys: Range<u32>) -> bool {
    let mut lowest = [u8::MAX; 4];
    let mut highest = [u8::MIN; 4];
    for y in ys {
        for x in xs.clone() {
            let pixel = image.get_pixel(x, y).0;
            for ((value, low), high) in pixel.iter().zip(&mut lowest).zip(&mut highest) {
                *low = (*low).min(*value);
                *high = (*high).max(*value);
                if *high - *low > BAR_SPREAD {
                    return false;
                }
            }
        }
    }
    true
}

/// `image` as a JPEG, or as a PNG where some of it can be seen through.
fn encode(image: &DynamicImage, profile: Option<Vec<u8>>) -> Result<Resized, String> {
    let mut data = Vec::new();
    let see_through =
        image.color().has_alpha() && image.pixels().any(|(_, _, pixel)| pixel.0[3] < u8::MAX);
    let mime_type = if see_through {
        let pixels = image.to_rgba8();
        let mut encoder = PngEncoder::new(&mut data);
        if let Some(profile) = profile {
            // Without its profile, the colours are only a little off.
            let _ = encoder.set_icc_profile(profile);
        }
        encoder
            .write_image(
                &pixels,
                pixels.width(),
                pixels.height(),
                ExtendedColorType::Rgba8,
            )
            .map_err(|error| error.to_string())?;
        "image/png"
    } else {
        let pixels = image.to_rgb8();
        let mut encoder = JpegEncoder::new_with_quality(&mut data, JPEG_QUALITY);
        if let Some(profile) = profile {
            let _ = encoder.set_icc_profile(profile);
        }
        encoder
            .write_image(
                &pixels,
                pixels.width(),
                pixels.height(),
                ExtendedColorType::Rgb8,
            )
            .map_err(|error| error.to_string())?;
        "image/jpeg"
    };
    Ok(Resized { data, mime_type })
}

#[cfg(test)]
mod tests {
    use image::{Rgb, RgbImage, Rgba, RgbaImage};

    use super::*;

    const GREY: Rgb<u8> = Rgb([90, 90, 90]);
    const RED: Rgb<u8> = Rgb([200, 30, 40]);

    fn jpeg(image: &RgbImage) -> Vec<u8> {
        let mut data = Vec::new();
        JpegEncoder::new_with_quality(&mut data, 80)
            .write_image(
                image,
                image.width(),
                image.height(),
                ExtendedColorType::Rgb8,
            )
            .unwrap();
        data
    }

    fn png(image: &RgbaImage) -> Vec<u8> {
        let mut data = Vec::new();
        PngEncoder::new(&mut data)
            .write_image(
                image,
                image.width(),
                image.height(),
                ExtendedColorType::Rgba8,
            )
            .unwrap();
        data
    }

    fn decoded(resized: &Resized) -> DynamicImage {
        image::load_from_memory(&resized.data).unwrap()
    }

    /// A video's thumbnail made of a square cover between grey bars: the
    /// cover red, crossed by a white line.
    fn pillarboxed(width: u32, height: u32) -> RgbImage {
        let left = (width - height) / 2;
        RgbImage::from_fn(width, height, |x, y| {
            if x < left || x >= left + height {
                GREY
            } else if y == height / 2 {
                Rgb([255, 255, 255])
            } else {
                RED
            }
        })
    }

    #[test]
    fn a_picture_that_fits_is_sent_as_it_is() {
        let small = jpeg(&RgbImage::from_pixel(200, 200, RED));

        assert!(fit(&small, 250).unwrap().is_none());
    }

    #[test]
    fn a_large_picture_is_averaged_down_so_thin_lines_survive() {
        // White, with a black line one pixel wide every 40.
        let lines = RgbImage::from_fn(1000, 1000, |x, _| {
            if x % 40 == 13 {
                Rgb([0, 0, 0])
            } else {
                Rgb([255, 255, 255])
            }
        });

        let resized = fit(&jpeg(&lines), 250).unwrap().unwrap();

        assert_eq!(resized.mime_type, "image/jpeg");
        let image = decoded(&resized).to_luma8();
        assert_eq!(image.dimensions(), (250, 250));
        // Each line is a grey one now, where taking one pixel in four
        // would have dropped three lines in four, and left the rest black.
        for line in 0..25 {
            let centre = (line * 40 + 13) as f32 / 4.0;
            let darkest = (centre as u32 - 2..centre as u32 + 3)
                .map(|x| image.get_pixel(x, 125).0[0])
                .min()
                .unwrap();
            assert!((100..235).contains(&darkest), "line {line}: {darkest}");
        }
    }

    #[test]
    fn a_tall_picture_fits_inside_the_square_too() {
        let tall = jpeg(&RgbImage::from_fn(400, 1000, |_, y| {
            Rgb([(y / 4) as u8, 100, 100])
        }));

        let image = decoded(&fit(&tall, 250).unwrap().unwrap());

        assert_eq!(image.dimensions(), (100, 250));
    }

    #[test]
    fn plain_bars_beside_a_square_are_cropped_off() {
        let resized = fit(&jpeg(&pillarboxed(1280, 720)), 500).unwrap().unwrap();

        let image = decoded(&resized).to_rgb8();
        assert_eq!(image.dimensions(), (500, 500));
        // Red from edge to edge: no grey left at the sides.
        for x in [0, 499] {
            let [red, green, _] = image.get_pixel(x, 100).0;
            assert!(
                red > 150 && green < 80,
                "{x}: {:?}",
                image.get_pixel(x, 100)
            );
        }
    }

    #[test]
    fn a_picture_with_bars_is_cropped_even_when_it_is_small_enough() {
        let resized = fit(&jpeg(&pillarboxed(640, 360)), 500).unwrap().unwrap();

        assert_eq!(decoded(&resized).dimensions(), (360, 360));
    }

    #[test]
    fn sides_that_are_not_plain_are_kept() {
        // The same, with a darker stripe down the grey on the left.
        let mut thumbnail = pillarboxed(1280, 720);
        for y in 0..720 {
            thumbnail.put_pixel(100, y, Rgb([60, 60, 60]));
        }

        let image = decoded(&fit(&jpeg(&thumbnail), 500).unwrap().unwrap());

        assert_eq!(image.dimensions(), (500, 281));
    }

    #[test]
    fn a_picture_with_bars_too_narrow_to_judge_is_only_made_smaller() {
        let nearly_square = jpeg(&RgbImage::from_pixel(1020, 1000, GREY));

        let image = decoded(&fit(&nearly_square, 500).unwrap().unwrap());

        assert_eq!(image.dimensions(), (500, 490));
    }

    #[test]
    fn a_picture_that_can_be_seen_through_stays_a_png() {
        let mut ring = RgbaImage::from_pixel(600, 600, Rgba([0, 0, 0, 0]));
        for x in 200..400 {
            for y in 200..400 {
                ring.put_pixel(x, y, Rgba([10, 200, 10, 255]));
            }
        }

        let resized = fit(&png(&ring), 250).unwrap().unwrap();

        assert_eq!(resized.mime_type, "image/png");
        let image = decoded(&resized).to_rgba8();
        assert_eq!(image.dimensions(), (250, 250));
        assert_eq!(image.get_pixel(0, 0).0[3], 0);
        assert_eq!(image.get_pixel(125, 125).0, [10, 200, 10, 255]);
    }

    #[test]
    fn an_opaque_png_becomes_a_jpeg() {
        let opaque = png(&RgbaImage::from_pixel(600, 600, Rgba([10, 200, 10, 255])));

        assert_eq!(fit(&opaque, 250).unwrap().unwrap().mime_type, "image/jpeg");
    }

    #[test]
    fn a_picture_that_may_move_is_sent_as_it_is() {
        assert!(fit(b"GIF89a and the rest", 250).unwrap().is_none());
    }

    #[test]
    fn what_is_not_a_picture_cannot_be_made_smaller() {
        assert!(fit(b"\xFF\xD8\xFF\xE0 a cover", 250).is_err());
    }
}
